import Darwin
import Foundation
import CryptoKit
import CoreServices

private let liveCopyActivityEnvironment = "ELEPHANTO_LIVE_COPY_ACTIVITY"

// A transfer guardian owns its own kernel lock without relying on descriptor
// inheritance. It outlives the initiating worker when needed.
func runGuardedTransferIfRequested() {
  guard CommandLine.arguments.contains("--guarded-transfer") else { return }
  guard CommandLine.arguments.count >= 6, CommandLine.arguments[1] == "--guarded-transfer",
        let owner = WorkerAppLifetime.current, owner.exists,
        let path = ProcessInfo.processInfo.environment["ELEPHANTO_TRANSFER_CONFIG_PATH"]
            ?? ProcessInfo.processInfo.environment["ELEPHANTO_CONFIG_PATH"], path.hasPrefix("/"),
        !path.contains("\0")
  else { exit(78) }
  let config: BackupConfig
  do {
    let data = try ScheduleInstallationStore.configurationData(at: URL(fileURLWithPath: path))
    config = try JSONDecoder().decode(BackupConfig.self, from: data)
    try ArchiveQATrashIsolation.validateWorkerConfiguration(config)
    guard BackupSafety.pathsAreSafelySeparated(source: config.source, target: config.target) else {
      FileHandle.standardError.write(Data("Backup safety check rejected overlapping folders. No backup changes were made.\n".utf8))
      exit(78)
    }
  } catch {
    if ScheduleInstallationStore.isContention(error) {
      FileHandle.standardError.write(Data("Schedule controls are being updated. Automatic work will retry after the update finishes.\n".utf8))
      exit(75)
    }
    FileHandle.standardError.write(Data(("Backup safety check could not read the saved plan. No backup changes were made: " + error.localizedDescription + "\n").utf8))
    exit(78)
  }
  let arguments = CommandLine.arguments
  let directory = URL(fileURLWithPath: arguments[2])
  let guardURL = URL(fileURLWithPath: directory.path + ".transfer-guard")
  let fd = open(guardURL.path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
  guard fd >= 0 else { exit(75) }
  var info = stat()
  guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
        info.st_uid == geteuid(), info.st_nlink == 1,
        flock(fd, LOCK_EX | LOCK_NB) == 0 else { exit(75) }
  // A delayed child from an interrupted generation must never write after recovery.
  guard (try? String(contentsOf: directory.appendingPathComponent("generation"), encoding: .utf8)) == arguments[3],
        ["/usr/bin/tar", "/usr/bin/rsync"].contains(arguments[4]) else { exit(75) }
  let expectedLock = lockDirectory.appendingPathComponent("com.elephanto.worker.\(destinationIdentity(config.target)).lock")
  let ownsActivityGuard = config.isLive && UUID(uuidString: arguments[3]) != nil
    && directory.standardizedFileURL.path == expectedLock.standardizedFileURL.path
    && (try? ArchiveQATrashIsolation.validateWorkerWritePaths(guardURL)) != nil
  if ownsActivityGuard { _ = ftruncate(fd, 0) }
  let transfer = Process()
  transfer.executableURL = URL(fileURLWithPath: arguments[4])
  transfer.arguments = Array(arguments.dropFirst(5))
  transfer.standardInput = FileHandle.nullDevice
  do {
    guard owner.exists else { close(fd); exit(78) }
    if manualCancellationRequested() { close(fd); exit(130) }
    if globalPauseRequested() { close(fd); exit(131) }
    guard let destinationIdentity = BackupFolderIdentity.read(config.target) else { close(fd); exit(75) }
    let workingDirectoryIsDestination = BackupFolderIdentity.read(".") == destinationIdentity
    if arguments[4] == "/usr/bin/rsync", transfer.arguments?.contains(where: { $0 == "." || $0.hasPrefix("./") }) == true,
       !workingDirectoryIsDestination { close(fd); exit(75) }
    try transfer.run()
    if ownsActivityGuard && arguments[4] == "/usr/bin/rsync" && !arguments.dropFirst(5).contains("--dry-run")
       && ProcessInfo.processInfo.environment[liveCopyActivityEnvironment] == "1" && transfer.isRunning {
      writeWorkerActivity(BackupPaths.DestinationActivity.liveCopying.rawValue, generation: arguments[3], descriptor: fd)
    }
    // Foundation starts this owned child in its own process group on macOS.
    // Its rsync receiver shares that group and must stop before releasing the lock.
    let transferGroup = getpgid(transfer.processIdentifier)
    var destinationChanged = false
    var nextDestinationCheck = ProcessInfo.processInfo.systemUptime
    var cancellationStartedAt: TimeInterval?
    var ownerRemoved = false
    var globallyPaused = false
    var terminated = false
    var killed = false
    while transfer.isRunning {
      let uptime = ProcessInfo.processInfo.systemUptime
      if !destinationChanged && uptime >= nextDestinationCheck {
        nextDestinationCheck = uptime + 0.5
        if BackupFolderIdentity.read(config.target) != destinationIdentity
            || (workingDirectoryIsDestination && BackupFolderIdentity.read(".") != destinationIdentity) {
          destinationChanged = true
          // A removed/replaced mount is no longer a valid transfer endpoint.
          // Kill only this guardian's transfer group, including its local receiver.
          if transferGroup == transfer.processIdentifier {
            kill(-transferGroup, SIGKILL)
          } else {
            kill(transfer.processIdentifier, SIGKILL)
          }
        }
      }
      let pauseObserved = globalPauseRequested()
      if !owner.exists && !ownerRemoved {
        ownerRemoved = true
        cancellationStartedAt = ProcessInfo.processInfo.systemUptime
        transfer.terminate()
        terminated = true
      } else if cancellationStartedAt == nil && (manualCancellationRequested() || pauseObserved) {
        globallyPaused = pauseObserved
        cancellationStartedAt = ProcessInfo.processInfo.systemUptime
        transfer.interrupt()
      }
      if let startedAt = cancellationStartedAt {
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        if elapsed >= (ownerRemoved ? 0.25 : 4) && !killed {
          // Only the child created by this guardian can be stopped here. Keep
          // the destination lock until it is reaped, including a suspended child.
          kill(transfer.processIdentifier, SIGKILL)
          killed = true
        } else if elapsed >= 2 && !terminated {
          transfer.terminate()
          terminated = true
        }
      }
      Thread.sleep(forTimeInterval: 0.05)
    }
    transfer.waitUntilExit()
    if ownsActivityGuard { _ = ftruncate(fd, 0) }
    close(fd)
    exit(destinationChanged ? 75 : ownerRemoved ? 78 : globallyPaused ? 131
      : cancellationStartedAt != nil ? 130 : BackupProcessExitStatus.normalized(transfer))
  } catch { close(fd); exit(1) }
}

// MARK: - Worker overview

// ElephantoWorker is launched by launchd or the app's "Backup Now" action.
// Flow: load config, validate paths, acquire a lock, prepare the destination,
// run daily sync or archive-and-refresh, enforce retention, then notify the user.

/// Reject unsupported modes at every configuration decode, including Live reloads
/// and transfer guardians. Absent/null legacy values remain optional Snapshot.
enum WorkerBackupSyncMode: String, Codable {
  case live
  case snapshot
  case archiveOnly

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let value = try container.decode(String.self)
    guard let mode = value.lowercased() == "archiveonly" ? Self.archiveOnly : Self(rawValue: value.lowercased()) else {
      throw DecodingError.dataCorruptedError(in: container,
        debugDescription: "Unsupported Elephanto sync mode: \(value)")
    }
    self = mode
  }
}

/// Read-only copy of the JSON schema written by the main Elephanto application.
struct BackupConfig: Codable {
  let source: String
  let target: String
  let secondaryTarget: String?
  let dailyHour: Int
  let dailyMinute: Int
  let weeklyWeekday: Int
  let weeklyHour: Int
  let weeklyMinute: Int
  let archiveRetention: Int
  let refreshEnabled: Bool?
  let archiveFrequency: String?
  let monthlyDay: Int?
  let archiveEveryDays: Int?
  let notificationsEnabled: Bool?
  let requiresACPower: Bool?
  let dailyStartDate: Date?
  let dailyStopDate: Date?
  let syncMode: WorkerBackupSyncMode?
  let archiveSecurityKeyID: String?
  let archiveStorageFolder: String?
  let archiveStorageFolders: [String: String]?
  let archiveDestinations: [String: BackupArchiveLineage]?

  var isLive: Bool { syncMode == .live }
  var isArchiveOnly: Bool { syncMode == .archiveOnly }
  var modeName: String { isArchiveOnly ? "Elephanto Archive Only" : isLive ? "Elephanto Live" : "Elephanto Snapshot" }
  var archivesEnabled: Bool { isArchiveOnly || (refreshEnabled ?? true) }
}

/// Read-only copy of the global Advanced Settings exclusion schema.
struct BackupExclusionSettings: Codable {
  let selectedFolderPaths: [String]
  let fileExtensions: [String]
  let excludeHiddenFiles: Bool
  let excludeCacheFolders: Bool
  let maximumFileSizeBytes: Int64?

  static let disabled = BackupExclusionSettings(
    selectedFolderPaths: [], fileExtensions: [], excludeHiddenFiles: false,
    excludeCacheFolders: false, maximumFileSizeBytes: nil)

  init(selectedFolderPaths: [String], fileExtensions: [String],
       excludeHiddenFiles: Bool, excludeCacheFolders: Bool,
       maximumFileSizeBytes: Int64?) {
    self.selectedFolderPaths = selectedFolderPaths
    self.fileExtensions = fileExtensions
    self.excludeHiddenFiles = excludeHiddenFiles
    self.excludeCacheFolders = excludeCacheFolders
    self.maximumFileSizeBytes = maximumFileSizeBytes
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    selectedFolderPaths = try values.decodeIfPresent([String].self, forKey: .selectedFolderPaths) ?? []
    fileExtensions = try values.decodeIfPresent([String].self, forKey: .fileExtensions) ?? []
    excludeHiddenFiles = try values.decodeIfPresent(Bool.self, forKey: .excludeHiddenFiles) ?? false
    excludeCacheFolders = try values.decodeIfPresent(Bool.self, forKey: .excludeCacheFolders) ?? false
    maximumFileSizeBytes = try values.decodeIfPresent(Int64.self, forKey: .maximumFileSizeBytes)
  }
}

/// Mutable controls are read separately so installed jobs react without reinstalling LaunchAgents.
struct ScheduleRuntimeControl: Codable {
  var skipNextRun: Bool
  var isPaused: Bool
  var pausedUntil: Date?
  var permissionRetrySequence: Int
  var permissionDeniedSequence: Int?
  var syncCapacityWait: DestinationCapacityWait?
  var archiveCapacityWait: DestinationCapacityWait?
  var archiveVerificationWait: ArchiveVerificationWait?

  static let active = ScheduleRuntimeControl(skipNextRun: false, isPaused: false, pausedUntil: nil)

  init(skipNextRun: Bool, isPaused: Bool, pausedUntil: Date?,
       permissionRetrySequence: Int = 0, permissionDeniedSequence: Int? = nil) {
    self.skipNextRun = skipNextRun
    self.isPaused = isPaused
    self.pausedUntil = pausedUntil
    self.permissionRetrySequence = permissionRetrySequence
    self.permissionDeniedSequence = permissionDeniedSequence
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    skipNextRun = try values.decodeIfPresent(Bool.self, forKey: .skipNextRun) ?? false
    isPaused = try values.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
    pausedUntil = try values.decodeIfPresent(Date.self, forKey: .pausedUntil)
    permissionRetrySequence = try values.decodeIfPresent(Int.self, forKey: .permissionRetrySequence) ?? 0
    permissionDeniedSequence = try values.decodeIfPresent(Int.self, forKey: .permissionDeniedSequence)
    syncCapacityWait = try values.decodeIfPresent(DestinationCapacityWait.self, forKey: .syncCapacityWait)
    archiveCapacityWait = try values.decodeIfPresent(DestinationCapacityWait.self, forKey: .archiveCapacityWait)
    archiveVerificationWait = try values.decodeIfPresent(ArchiveVerificationWait.self, forKey: .archiveVerificationWait)
  }
}

// MARK: - Shared worker state and paths

let fm = FileManager.default
let home = ArchiveQATrashIsolation.requested ? BackupPaths.home : fm.homeDirectoryForCurrentUser
let workerArguments = Array(CommandLine.arguments.dropFirst())
func argumentValue(after option: String) -> String? {
  guard let index = workerArguments.firstIndex(of: option), workerArguments.indices.contains(index + 1)
  else { return nil }
  return workerArguments[index + 1]
}
func manualCancellationRequested() -> Bool {
  let path = argumentValue(after: "--manual-cancel-file")
    ?? ProcessInfo.processInfo.environment["ELEPHANTO_MANUAL_CANCEL_PATH"]
  return path.map { fm.fileExists(atPath: $0) } ?? false
}

func stopIfManualCancelled() {
  if manualCancellationRequested() {
    emitOutput("Manual backup cancelled.")
    releaseWorkerLock()
    exit(130)
  }
  if activeConfigForAccess != nil, globalPauseRequested() { stopForGlobalPause() }
}
func stopForGlobalPause() -> Never {
  emitOutput("Elephanto is paused in Settings. Backup work will resume when the app is resumed.")
  releaseWorkerLock()
  exit(globalPauseExitCode)
}
/// 131 is private guardian-to-parent evidence. A quick Resume cannot erase the
/// fact that this owned transfer was interrupted by Pause. It is never exposed
/// to the scheduler, which retains its pending occurrence on exit 75.
func stopIfTransferPaused(_ status: Int32) { if status == 131 { stopForGlobalPause() } }
// Tests and diagnostics may override config without changing production data.
let explicitConfigURL =
  ProcessInfo.processInfo.environment["ELEPHANTO_CONFIG_PATH"].map { URL(fileURLWithPath: $0) }
  ?? argumentValue(after: "--config").map { URL(fileURLWithPath: $0) }
let configURL = explicitConfigURL
  ?? home.appendingPathComponent("Library/Application Support/Elephanto/config.json")
let legacyConfigURL =
  ProcessInfo.processInfo.environment["ELEPHANTO_LEGACY_CONFIG_PATH"].map {
    URL(fileURLWithPath: $0)
  }
  ?? home.appendingPathComponent("Library/Application Support/BackupSync/config.json")
let backupExclusionsURL =
  ProcessInfo.processInfo.environment["ELEPHANTO_EXCLUSIONS_PATH"].map { URL(fileURLWithPath: $0) }
  ?? argumentValue(after: "--exclusions").map { URL(fileURLWithPath: $0) }
  ?? home.appendingPathComponent("Library/Application Support/Elephanto/backup-exclusions.json")
let globalControlURL = GlobalBackupControlStore.url(exclusionsURL: backupExclusionsURL)
var globalPauseExitCode: Int32 {
  if let inherited = ProcessInfo.processInfo.environment["ELEPHANTO_GLOBAL_PAUSE_EXIT_CODE"], let value = Int32(inherited),
     value == 75 || value == 130 { return value }
  return workerArguments.contains("--manual") || workerArguments.contains("--manual-retry") ? 130 : 75
}
func globalPauseRequested() -> Bool { !GlobalBackupControlStore.permitsBackupWork(at: globalControlURL) }
let runtimeControlOverride =
  ProcessInfo.processInfo.environment["ELEPHANTO_RUNTIME_CONTROL_PATH"].map { URL(fileURLWithPath: $0) }
  ?? argumentValue(after: "--runtime-control").map { URL(fileURLWithPath: $0) }
let activityLogURL = argumentValue(after: "--activity-log").map { URL(fileURLWithPath: $0) }
let permissionActivityLogURL = activityLogURL ?? argumentValue(after: "--permission-activity-log").map { URL(fileURLWithPath: $0) }
let syncResultURL = argumentValue(after: "--sync-result-file").map { URL(fileURLWithPath: $0) }
// A controller requesting a private result owns the manual completion event.
// Standalone workers retain the existing activity-log behavior.
let workerCompletionActivityLogURL = syncResultURL == nil ? permissionActivityLogURL : activityLogURL

func publishSyncResult(changed: Bool, completedAt: Date,
                       archiveOutcome: ElephantoSyncResult.ArchiveOutcome? = nil) {
  if let url = activeConfigurationURLForTransfer {
    do {
      _ = try updateRuntimeControl(at: runtimeControlURL(for: url)) {
        if archiveOutcome != nil {
          $0.archiveCapacityWait = nil
          $0.archiveVerificationWait = nil
        }
        $0.syncCapacityWait = nil
      }
    } catch {
      // Completed data stays intact, but a held destination is not recovered
      // until its durable controls have been updated successfully.
      fail("The backup data was kept, but recovery controls could not be saved. Automatic work may remain on hold. Review the error before retrying. " + error.localizedDescription)
    }
  }
  guard let syncResultURL else { return }
  do {
    let fileChangesDetail = activeConfigForAccess?.isLive == true
      ? SyncHistoryStore.liveTimelineDetail(files: successfulSyncFiles) : ""
    let result = ElephantoSyncResult(sourceChangesSynced: changed, completedAt: completedAt,
      archiveOutcome: archiveOutcome, fileChangesDetail: fileChangesDetail.isEmpty ? nil : fileChangesDetail,
      archiveHistoryRunID: archiveHistoryRunID, copyHistoryRunID: copyHistoryRunID)
    try JSONEncoder().encode(result).write(to: syncResultURL, options: .atomic)
  } catch {
    // The transfer succeeded. Missing evidence must not advance its sync date
    // or misreport a completed transfer as a failed backup.
    emitOutput("The backup completed, but its changed-sync result could not be saved: \(error.localizedDescription)")
  }
}
// NSTemporaryDirectory may ignore TMPDIR on macOS. Tests explicitly isolate their lock.
let isolatedLockDirectory = ProcessInfo.processInfo.environment["ELEPHANTO_LOCK_DIRECTORY"]
let lockDirectory = isolatedLockDirectory
  .map { URL(fileURLWithPath: $0, isDirectory: true) }
  ?? (ArchiveQATrashIsolation.requested ? home.appendingPathComponent("WorkerLocks", isDirectory: true)
    : URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true))
private var workerTemporaryDirectory: URL {
  ArchiveQATrashIsolation.requested ? lockDirectory : fm.temporaryDirectory
}
var lockURL = lockDirectory.appendingPathComponent("unassigned.lock")

// An isolated scheduler can start with no lock directory at all. Create it
// before either the Live monitor or a backup tries to open a lock file.
func prepareLockDirectory() throws {
  try ArchiveQATrashIsolation.validateWorkerWritePaths(lockDirectory)
  try fm.createDirectory(at: lockDirectory, withIntermediateDirectories: true,
                         attributes: [.posixPermissions: 0o700])
  let descriptor = open(lockDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
  guard descriptor >= 0 else { throw POSIXError(.EACCES) }
  defer { close(descriptor) }
  var info = stat()
  guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
        info.st_uid == geteuid() else { throw POSIXError(.EACCES) }
}
let diagnosticLogDirectory = argumentValue(after: "--diagnostic-log-directory")
  ?? ProcessInfo.processInfo.environment["ELEPHANTO_DIAGNOSTIC_LOG_DIRECTORY"]
  ?? argumentValue(after: "--activity-log").map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
  ?? argumentValue(after: "--permission-activity-log").map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }

private var diagnosticMode: String {
  if workerArguments.contains("--manual") { return "manual" }
  if workerArguments.contains("--live") || workerArguments.contains("--live-batch") { return "live" }
  if workerArguments.contains("--refresh") || workerArguments.contains("--weekly") { return "refresh" }
  if workerArguments.contains("--archive") { return "archive" }
  return "daily"
}

func emitOutput(_ message: String) {
  print(message)
  // The app records the single authoritative manual completion after the child exits.
  guard !(diagnosticMode == "manual" && message.contains("completed at ")) else { return }
  persistDiagnostic(message, isError: false)
}

func emitDiagnosticError(_ data: Data) {
  FileHandle.standardError.write(data)
  persistDiagnostic(String(decoding: data, as: UTF8.self), isError: true)
}

private func persistDiagnostic(_ message: String, isError: Bool) {
  guard let directory = diagnosticLogDirectory else { return }
  let url = URL(fileURLWithPath: directory).appendingPathComponent(diagnosticMode + (isError ? "-error.log" : ".log"))
  do { try ElephantoDiagnosticLog.prepend(message, to: url, unified: true) }
  catch { FileHandle.standardError.write(Data("Could not save diagnostic log: \(error.localizedDescription)\n".utf8)) }
}

func destinationIdentity(_ target: String) -> String {
  SHA256.hash(data: Data(canonicalPath(target).utf8)).map { String(format: "%02x", $0) }.joined()
}
var notificationsEnabled = false
var activeOperationName = "Scheduled Backup"
var activeConfigForAccess: BackupConfig?
var accessHoldsBeforeAttempt: [ProtectedFolderAccessStore.Block] = []
var latestToolFailureDiagnostic = ""
var successfulSyncFiles = [SyncHistoryFile]()
var observedSyncErrors = [SyncHistoryFile]()
var syncHistoryRecorded = false
var archiveHistoryRunID: String?
var copyHistoryRunID: String?
var technicalDiagnostic = SyncHistoryDiagnostic(stage: .preparation,
  workerBuild: (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init))
var folderRecoveryRecorded = false
func recordSyncHistory(status: SyncHistoryStatus, summary: String,
                       mode: SyncHistoryMode? = nil, includeFiles: Bool = false,
                       files suppliedFiles: [SyncHistoryFile]? = nil,
                       liveOutcome: SyncHistoryLiveOutcome? = nil, skipReason: SyncHistorySkipReason? = nil,
                       diagnostic suppliedDiagnostic: SyncHistoryDiagnostic? = nil, at date: Date = Date()) {
  guard !syncHistoryRecorded, let config = activeConfigForAccess,
        let directory = diagnosticLogDirectory else { return }
  let archive = config.isArchiveOnly || workerArguments.contains("--refresh") || workerArguments.contains("--weekly")
  let operationMode: SyncHistoryMode = mode ?? (archive ? .archive : config.isLive ? .live : .snapshot)
  do {
    let runID = UUID().uuidString
    let files = suppliedFiles ?? (status == .failed ? observedSyncErrors : includeFiles ? successfulSyncFiles : [])
    try SyncHistoryStore.recordRun(in: URL(fileURLWithPath: directory),
      planName: URL(fileURLWithPath: config.source).lastPathComponent,
      mode: operationMode, destination: config.target, status: status, summary: summary,
      files: files, date: date, runID: runID, liveOutcome: liveOutcome, diagnostic: suppliedDiagnostic ?? technicalDiagnostic, skipReason: skipReason)
    if status == .succeeded {
      if operationMode == .archive { archiveHistoryRunID = runID }
      else if !(operationMode == .live && liveOutcome == .unchangedCheck && files.isEmpty) {
        copyHistoryRunID = runID
      }
    }
    syncHistoryRecorded = true
  } catch {
    emitOutput("The operation result could not be added to Sync History: \(error.localizedDescription)")
  }
}
var syncCapacityRequirement: Int64?
var archiveCapacityRequirement: Int64?
var archiveCapacityURL: URL?
var activeConfigurationURLForTransfer: URL?
// Keep the directory for compatibility with older workers, but use a persistent
// kernel lock to distinguish an interrupted current worker from a live owner.
// Never unlink the guard file: doing so could create two independently locked inodes.
var ownsWorkerLock = false
var workerLockDescriptor: Int32 = -1
let workerLockMarker = "kernel-lock-v1"
var workerLockGeneration = ""

var workerLockHasActiveOwner = false
var archivePriorityDescriptor: Int32 = -1

// A waiting archive reserves the next turn without interrupting an active
// transfer. Live batches probe this separate kernel lock and coalesce changes.
func openArchivePriorityGuard() throws -> Int32 {
  let descriptor = open(lockURL.path + ".archive-priority", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
  guard descriptor >= 0 else { throw POSIXError(.EACCES) }
  var info = stat()
  guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
        info.st_uid == geteuid(), info.st_nlink == 1 else {
    close(descriptor)
    throw POSIXError(.EACCES)
  }
  return descriptor
}

func publishManualProgress(_ phase: String) {
  if let path = argumentValue(after: "--manual-progress-file") {
    let url = URL(fileURLWithPath: path)
    do {
      try ArchiveQATrashIsolation.validateWorkerWritePaths(url)
      try phase.write(to: url, atomically: true, encoding: .utf8)
    } catch { /* Progress is best effort and never permits an unsafe write. */ }
  }
  // Reuse the already-owned, validated guard inode. Never create another
  // activity file or acquire a second lock just for dashboard presentation.
  if ownsWorkerLock, workerLockDescriptor >= 0 {
    writeWorkerActivity(phase, generation: workerLockGeneration, descriptor: workerLockDescriptor)
  }
}

private func writeWorkerActivity(_ phase: String, generation: String, descriptor: Int32) {
  let message = "activity-v1:\(generation):\(phase)"
  guard message.utf8.count <= 64 else { return }
  let bytes = Array((message + String(repeating: " ", count: 64 - message.utf8.count)).utf8)
  _ = bytes.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, $0.count, 0) }
}

func acquireArchiveTurn() throws {
  let started = ProcessInfo.processInfo.systemUptime
  let descriptor = try openArchivePriorityGuard()
  var acquired = false
  defer { if !acquired { close(descriptor) } }
  var announced = false
  while true {
    stopIfManualCancelled()
    if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { break }
    guard errno == EWOULDBLOCK else { throw POSIXError(.EACCES) }
    if !announced {
      publishManualProgress("waiting")
      emitOutput("Archive waiting for the current backup to finish. The active transfer will not be interrupted.")
      announced = true
    }
    guard ProcessInfo.processInfo.systemUptime - started < 1800 else { throw POSIXError(.EBUSY) }
    Thread.sleep(forTimeInterval: 0.1)
  }
  archivePriorityDescriptor = descriptor
  acquired = true
  while true {
    stopIfManualCancelled()
    do { try acquireWorkerLock(); return }
    catch {
      // Unmarked legacy locks cannot be proved active. Leave them intact.
      guard (error as? POSIXError)?.code == .EBUSY, workerLockHasActiveOwner else { throw error }
      if !announced {
        publishManualProgress("waiting")
        emitOutput("Archive waiting for the current backup to finish. The active transfer will not be interrupted.")
        announced = true
      }
      guard ProcessInfo.processInfo.systemUptime - started < 1800 else { throw POSIXError(.EBUSY) }
      Thread.sleep(forTimeInterval: 0.1)
    }
  }
}

func acquireWorkerLock() throws {
  workerLockHasActiveOwner = false
  let guardPath = lockURL.path + ".guard"
  let descriptor = open(guardPath, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
  guard descriptor >= 0 else { throw POSIXError(.EACCES) }
  var acquired = false
  defer { if !acquired { close(descriptor) } }
  var info = stat()
  guard fstat(descriptor, &info) == 0,
        (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1 else {
    throw POSIXError(.EACCES)
  }
  guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
    workerLockHasActiveOwner = errno == EWOULDBLOCK
    throw POSIXError(workerLockHasActiveOwner ? .EBUSY : .EACCES)
  }
  let transferGuard = open(lockURL.path + ".transfer-guard", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
  guard transferGuard >= 0 else { throw POSIXError(.EACCES) }
  defer { close(transferGuard) }
  var transferInfo = stat()
  guard fstat(transferGuard, &transferInfo) == 0,
        (transferInfo.st_mode & S_IFMT) == S_IFREG, transferInfo.st_uid == geteuid(), transferInfo.st_nlink == 1 else { throw POSIXError(.EACCES) }
  guard flock(transferGuard, LOCK_EX | LOCK_NB) == 0 else {
    workerLockHasActiveOwner = errno == EWOULDBLOCK
    throw POSIXError(workerLockHasActiveOwner ? .EBUSY : .EACCES)
  }

  if fm.fileExists(atPath: lockURL.path) {
    let marker = lockURL.appendingPathComponent(workerLockMarker)
    let values = try lockURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard values.isDirectory == true, values.isSymbolicLink != true,
          (try? String(contentsOf: marker, encoding: .utf8)) == workerLockMarker else {
      // Unmarked locks may belong to an older running worker. Do not steal them.
      throw POSIXError(.EBUSY)
    }
    try fm.removeItem(at: lockURL)
  }
  // Publish the directory and marker together; a crash cannot publish an unmarked lock.
  let pending = lockDirectory.appendingPathComponent(".worker-lock-" + UUID().uuidString)
  try fm.createDirectory(at: pending, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: pending) }
  try workerLockMarker.write(to: pending.appendingPathComponent(workerLockMarker),
                            atomically: true, encoding: .utf8)
  workerLockGeneration = UUID().uuidString
  try workerLockGeneration.write(to: pending.appendingPathComponent("generation"),
                                 atomically: true, encoding: .utf8)
  try fm.moveItem(at: pending, to: lockURL)
  workerLockDescriptor = descriptor
  ownsWorkerLock = true
  acquired = true
}

var archiveOnlyFileListURL: URL?

func releaseWorkerLock() {
  if let stage = currentArchiveStage, let config = activeConfigForAccess {
    _ = removeOwnedArchiveStage(stage.url, config: config, currentIdentity: stage.identity)
    currentArchiveStage = nil
  }
  if let list = archiveOnlyFileListURL { try? fm.removeItem(at: list); archiveOnlyFileListURL = nil }
  if archivePriorityDescriptor >= 0 {
    close(archivePriorityDescriptor)
    archivePriorityDescriptor = -1
  }
  guard ownsWorkerLock else { return }
  try? fm.removeItem(at: lockURL)
  ownsWorkerLock = false
  // The independent transfer guardian retains its own lock until its child exits.
  close(workerLockDescriptor)
  workerLockDescriptor = -1
}

// Only transfer tools use the guardian; its independent lock survives worker death.
func inheritWorkerLock(_ task: Process, liveCopyPlanned: Bool = false) {
  guard workerLockDescriptor >= 0, let executable = task.executableURL?.path,
        ["/usr/bin/tar", "/usr/bin/rsync"].contains(executable) else { return }
  let arguments = task.arguments ?? []
  task.executableURL = Bundle.main.executableURL
  task.arguments = ["--guarded-transfer", lockURL.path, workerLockGeneration, executable] + arguments
  var environment = ProcessInfo.processInfo.environment
  environment["ELEPHANTO_TRANSFER_CONFIG_PATH"] = activeConfigurationURLForTransfer?.path
  environment["ELEPHANTO_GLOBAL_CONTROL_PATH"] = globalControlURL.path
  environment["ELEPHANTO_GLOBAL_PAUSE_EXIT_CODE"] = String(globalPauseExitCode)
  environment["ELEPHANTO_EXCLUSIONS_PATH"] = backupExclusionsURL.path
  environment[liveCopyActivityEnvironment] = liveCopyPlanned ? "1" : nil
  if let path = argumentValue(after: "--manual-cancel-file") {
    environment["ELEPHANTO_MANUAL_CANCEL_PATH"] = path
  }
  task.environment = environment
}

func runtimeControlURL(for activeConfigURL: URL) -> URL {
  runtimeControlOverride
    ?? activeConfigURL.deletingPathExtension().appendingPathExtension("runtime")
}

func loadRuntimeControl(from url: URL) -> ScheduleRuntimeControl {
  do {
    guard let data = try RuntimeControlStore.read(from: url) else { return .active }
    return try JSONDecoder().decode(ScheduleRuntimeControl.self, from: data)
  } catch {
    if RuntimeControlStore.isContention(error) {
      fail("Schedule controls are being updated. Automatic work will retry after the update finishes.",
           code: 75, recordActivity: false, notify: false)
    }
    let summary = error is DecodingError ? "Schedule control is invalid." : "Schedule controls could not be read."
    fail(summary + " Automatic work was not started. " + error.localizedDescription)
  }
}

@discardableResult
func updateRuntimeControl(at url: URL, modify: (inout ScheduleRuntimeControl) -> Void) throws -> ScheduleRuntimeControl {
  let data = try RuntimeControlStore.update(at: url) { data in
    var control = try data.map { try JSONDecoder().decode(ScheduleRuntimeControl.self, from: $0) } ?? .active
    modify(&control)
    return try JSONEncoder().encode(control)
  }
  return try JSONDecoder().decode(ScheduleRuntimeControl.self, from: data)
}

/// A passed stop date may be observed repeatedly by launchd. Keep one timeline entry until the
/// plan is modified or reactivated, while still allowing a later stop window to be recorded.
func recordAutomaticStopIfNeeded(for config: BackupConfig, at date: Date) {
  guard let activityLogURL else { return }
  let boundaryKinds: Set<ElephantoActivityEvent.Kind> = [
    .scheduleAutoStopped, .scheduleReactivated, .scheduleModified, .scheduleCreated,
  ]
  let modeName = config.modeName
  _ = try? ElephantoActivityHistory.appendIfLatestRelatedKind(
    ElephantoActivityEvent(
      date: date,
      kind: .scheduleAutoStopped,
      title: "\(modeName) Stop Date Reached",
      detail: "\(modeName) stopped automatically because its configured stop date was reached."
    ),
    to: activityLogURL, context: activeConfigForAccess.map(ElephantoLogContext.init(config:)),
    relatedKinds: boundaryKinds
  ) { $0 != .scheduleAutoStopped }
}

@discardableResult
func recordFolderAvailabilityIfNeeded(
  kind: ElephantoActivityEvent.Kind,
  title: String,
  detail: String
) -> Bool {
  guard let activityLogURL else { return false }
  let relatedKinds: Set<ElephantoActivityEvent.Kind>
  switch kind {
  case .sourceUnavailable, .sourceRecovered:
    relatedKinds = [.sourceUnavailable, .sourceRecovered]
  case .destinationUnavailable, .destinationRecovered:
    relatedKinds = [.destinationUnavailable, .destinationRecovered]
  default:
    return false
  }
  do {
    let recorded = try ElephantoActivityHistory.appendIfLatestRelatedKind(
      ElephantoActivityEvent(date: Date(), kind: kind, title: title, detail: detail),
      to: activityLogURL, context: activeConfigForAccess.map(ElephantoLogContext.init(config:)),
      relatedKinds: relatedKinds
    ) { latest in
      switch kind {
      case .sourceUnavailable, .destinationUnavailable:
        return latest != kind
      case .sourceRecovered:
        return latest == .sourceUnavailable
      case .destinationRecovered:
        return latest == .destinationUnavailable
      default:
        return false
      }
    }
    if recorded, kind == .sourceRecovered || kind == .destinationRecovered { folderRecoveryRecorded = true }
    return recorded
  } catch {
    return false
  }
}

// MARK: - Notifications and process helpers

/// Routes a notification through the Elephanto app so macOS uses its real app icon.
func postNotification(_ message: String, openURL: (String) -> Void = openNotificationURL) {
  // Backup Now already has a live UI that owns completion/failure feedback.
  // Its background worker callback could also route to another registered app copy.
  guard notificationsEnabled, !workerArguments.contains("--manual"), !workerArguments.contains("--manual-retry") else { return }
  // Step 1: Encode the message as a safe URL query item.
  var components = URLComponents()
  components.scheme = "elephanto"
  components.host = "notification"
  components.queryItems = [URLQueryItem(name: "message", value: message)]
  guard let callbackURL = components.url?.absoluteString else { return }
  openURL(callbackURL)
}

private func openNotificationURL(_ callbackURL: String) {
  // Background work must not reopen an app the user deliberately closed.
  WorkerNotificationRoute.deliverIfRunning(
    executableURL: Bundle.main.executableURL, callbackURL: callbackURL
  )
}

/// Writes a failure to stderr, optionally notifies the user, and terminates.
func fail(_ message: String, code: Int32 = 1, recordActivity: Bool = true,
          notify: Bool = true, diagnostics: String = "", underlyingError: Error? = nil) -> Never {
  stopIfManualCancelled()
  technicalDiagnostic.processExitCode = code
  var displayedMessage = message
  var notificationMessage = message
  var recordsFailedTransfer = recordActivity
  var operationWasBusy = false
  if let config = activeConfigForAccess {
    var evidence = message + "\n" + diagnostics
    if let underlyingError, BackupFailureReason.isStorageError(underlyingError) {
      evidence = "No space left on device.\n" + evidence
    }
    if BackupFailureReason.containsStorageError(evidence),
       let required = archiveCapacityRequirement, let url = archiveCapacityURL,
       let available = availableFreeSpace(at: url) {
      evidence = capacityFailureMessage(required: required, available: available, archive: true) + "\n" + evidence
    }
    if BackupFailureReason.containsStorageError(evidence) {
      let archive = config.isArchiveOnly || workerArguments.contains("--refresh") || workerArguments.contains("--weekly")
      let measured = archive ? archiveCapacityRequirement : syncCapacityRequirement
      let storage = archive ? archiveCapacityURL ?? BackupPaths.archiveWriteRoot(target: config.target, lineage: config.archiveDestinations?[config.target]) : URL(fileURLWithPath: config.target)
      let available = availableFreeSpace(at: storage) ?? 0
      let minimum = available > Int64.max - 1_048_576 ? Int64.max : available + 1_048_576
      persistCapacityWait(required: max(measured ?? 0, minimum), archive: archive, storageURL: storage)
    }
    // The guardian can encounter a save between preflight and a later tar or
    // rsync launch. Preserve its typed retryable cause through generic wrappers.
    // Other tool diagnostics remain real failures, including corrupt plans.
    let guardianWait = diagnostics.hasPrefix("Schedule controls are being updated.")
    let reason = BackupFailureReason.diagnostic(guardianWait ? diagnostics : evidence,
        source: config.source, target: config.target)
    if technicalDiagnostic.cause == nil {
      technicalDiagnostic.cause = SyncHistoryDiagnostic.Cause(rawValue: reason.kind.rawValue) ?? .other
    }
    if reason.kind == .backupInProgress { recordsFailedTransfer = false; operationWasBusy = true }
    if reason.kind != .other {
      displayedMessage = reason.title + ": " + reason.message
        + (reason.path.map { "\nFolder: " + $0 } ?? "")
    }
    else if !diagnostics.isEmpty { displayedMessage = message + "\n" + String(diagnostics.prefix(2048)) }
    let path = reason.path ?? config.target
    let parts = URL(fileURLWithPath: path).pathComponents
    let label = parts.count > 2 && parts[1] == "Volumes"
      ? parts[2] + " / " + URL(fileURLWithPath: path).lastPathComponent
      : URL(fileURLWithPath: path).lastPathComponent
    notificationMessage = reason.kind == .other ? displayedMessage
      : reason.title + " — " + label + "\n" + reason.message
  }
  if !operationWasBusy { recordSyncHistory(status: .failed, summary: displayedMessage) }
  var firstFailure = true
  if recordsFailedTransfer, let activityLogURL {
    firstFailure = (try? ElephantoActivityHistory.appendFailureIfChanged(
      ElephantoActivityEvent(
        date: Date(), kind: .backupFailed,
        title: "\(activeOperationName) Failed", detail: displayedMessage),
      to: activityLogURL, context: activeConfigForAccess.map(ElephantoLogContext.init(config:)))) ?? false
  }
  emitDiagnosticError(Data((displayedMessage + "\n").utf8))
  // exit() does not unwind Swift defer blocks. Release our lock explicitly on failure.
  releaseWorkerLock()
  if notify && firstFailure && !operationWasBusy { postNotification(notificationMessage) }
  exit(operationWasBusy ? 75 : code)
}

/// Permission transitions share the activity lock across app, monitor, and batches.
@discardableResult
func reportAccessDenied(_ denial: FolderAccess.Denial, diagnostics: String = "") -> Bool {
  let holdURL = ProtectedFolderAccessStore.url(globalControlURL: globalControlURL)
  var scope = denial.path
  if let root = ProtectedFolderAccessStore.protectedRoot(for: denial.path) {
    do { _ = try FileManager.default.contentsOfDirectory(atPath: root) }
    catch {
      if FolderAccess.isPermissionError(error) || FolderAccess.isInterruptedAccessError(error) { scope = root }
    }
  }
  do {
    let controlPath = runtimeControlURL(for: activeConfigurationURLForTransfer ?? configURL)
    let sequence = (try? RuntimeControlStore.read(from: controlPath))
      .flatMap { try? JSONDecoder().decode(ScheduleRuntimeControl.self, from: $0) }?.permissionRetrySequence
      ?? ScheduleRuntimeControl.active.permissionRetrySequence
    let first = try ProtectedFolderAccessStore.block(.init(scope: scope, path: denial.path,
      source: denial.endpoint == .source, title: denial.title,
      detail: denial.detail + (scope == denial.path ? "" : " All Elephantos using \(URL(fileURLWithPath: scope).lastPathComponent) are waiting for access."),
      savedAt: Date(), runtimeControlPath: controlPath.path, retrySequence: sequence), at: holdURL)
    if !first { return false }
  } catch {
    emitDiagnosticError(Data(("The folder access hold could not be saved: " + error.localizedDescription + "\n").utf8))
  }
  let recorded = permissionActivityLogURL.map { (try? FolderAccess.record(denial, restored: false, at: $0, context: activeConfigForAccess.map(ElephantoLogContext.init(config:)))) ?? false } ?? true
  if recorded {
    emitDiagnosticError(Data((denial.title + ": " + denial.detail + "\n" + diagnostics).utf8))
    postNotification(denial.title + ". " + denial.detail)
  }
  return true // A fresh explicit retry may fail again without another push notification.
}

func stopForAccessDenial(_ denial: FolderAccess.Denial, diagnostics: String = "") -> Never {
  stopIfManualCancelled()
  technicalDiagnostic.cause = .permission
  technicalDiagnostic.processExitCode = 77
  let first = reportAccessDenied(denial, diagnostics: diagnostics)
  if first {
    recordSyncHistory(status: .failed, summary: denial.title + ": " + denial.detail)
  }
  releaseWorkerLock()
  exit(first ? 77 : 75)
}

func reportAccessRestored(_ config: BackupConfig, sourceOnly: Bool = false) {
  // Success confirms this worker's access, not the foreground app's. Retain
  // unrelated/newer denials and clear only this attempt's original endpoint.
  let verified = accessHoldsBeforeAttempt.filter { block in
    guard !sourceOnly || block.source else { return false }
    let endpoint = block.source ? config.source : config.target
    if block.path == endpoint { return true }
    // A Desktop/Documents/Downloads-wide denial can originate in another
    // plan whose folder is now missing. Verify the shared root itself so that
    // unrelated missing-folder trouble cannot hold every healthy plan forever.
    guard block.scope != block.path, block.contains(endpoint) else { return false }
    return (try? FileManager.default.contentsOfDirectory(atPath: block.scope)) != nil
  }
  do {
    try ProtectedFolderAccessStore.clearVerified(verified,
      at: ProtectedFolderAccessStore.url(globalControlURL: globalControlURL))
  } catch {
    emitDiagnosticError(Data(("Verified folder access could not release its saved hold: " + error.localizedDescription + "\n").utf8))
    return
  }
  guard let log = permissionActivityLogURL else { return }
  for (path, endpoint) in [(config.source, FolderAccess.Endpoint.source), (config.target, .destination)] {
    if sourceOnly && endpoint != .source { continue }
    let denial = FolderAccess.Denial(path: path, endpoint: endpoint)
    if (try? FolderAccess.record(denial, restored: true, at: log, context: ElephantoLogContext(config: config))) == true {
      folderRecoveryRecorded = true
      emitOutput("\(endpoint == .source ? "Source" : "Destination") access restored at \(Date()).")
      postNotification("Folder access restored. Elephanto can continue its backups.")
    }
  }
}

/// Runs a system executable synchronously and forwards output to launchd logs.
func runProcess(_ executable: String, _ arguments: [String], discardOutput: Bool = false, reportFailure: Bool = true,
                standardInput: FileHandle? = nil, archiveOutput: FileHandle? = nil) -> Int32 {
  latestToolFailureDiagnostic = ""
  stopIfManualCancelled()
  let task = Process()
  task.executableURL = URL(fileURLWithPath: executable)
  task.arguments = arguments
  inheritWorkerLock(task)
  task.standardOutput = FileHandle.standardOutput
  task.standardError = FileHandle.standardError
  if let standardInput { task.standardInput = standardInput }
  if let archiveOutput { task.standardOutput = archiveOutput }
  let tool = URL(fileURLWithPath: executable).lastPathComponent
  let capture = tool != "ElephantoWorker" && (diagnosticLogDirectory != nil || ["rsync", "tar"].contains(tool))
  let temporary = workerTemporaryDirectory.appendingPathComponent("ElephantoDiagnostic-\(UUID().uuidString)")
  var outHandle: FileHandle?
  var errHandle: FileHandle?
  defer {
    try? outHandle?.close(); try? errHandle?.close()
    if capture { try? fm.removeItem(at: temporary) }
  }
  do {
    if capture {
      try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
      for name in ["output", "errors"] { fm.createFile(atPath: temporary.appendingPathComponent(name).path, contents: nil) }
      outHandle = try FileHandle(forWritingTo: temporary.appendingPathComponent("output"))
      errHandle = try FileHandle(forWritingTo: temporary.appendingPathComponent("errors"))
      task.standardOutput = archiveOutput ?? (discardOutput ? FileHandle.nullDevice : outHandle)
      task.standardError = errHandle
    }
    try task.run()
    task.waitUntilExit()
    stopIfTransferPaused(BackupProcessExitStatus.normalized(task))
    stopIfManualCancelled()
    if capture {
      let output = try Data(contentsOf: temporary.appendingPathComponent("output"))
      let errors = try Data(contentsOf: temporary.appendingPathComponent("errors"))
      let diagnostic = String(decoding: errors, as: UTF8.self)
      latestToolFailureDiagnostic = BackupProcessExitStatus.normalized(task) == 0 ? "" : diagnostic
      if reportFailure, BackupProcessExitStatus.normalized(task) != 0, let config = activeConfigForAccess,
         ["rsync", "tar"].contains(tool), FolderAccess.containsPermissionError(diagnostic),
         !BackupFailureReason.containsStorageError(diagnostic) {
        let endpoint: FolderAccess.Endpoint = tool == "tar" ? .destination : FolderAccess.endpoint(forRsyncDiagnostic: diagnostic, source: config.source, target: config.target)
        reportAccessDenied(FolderAccess.Denial(path: endpoint == .source ? config.source : config.target, endpoint: endpoint), diagnostics: diagnostic)
        return 77
      }
      if !output.isEmpty { emitOutput(String(decoding: output, as: UTF8.self)) }
      if reportFailure, !errors.isEmpty { emitDiagnosticError(errors) }
    }
    return BackupProcessExitStatus.normalized(task)
  } catch {
    latestToolFailureDiagnostic = "Could not run \(executable): \(error)"
    if reportFailure { emitDiagnosticError(Data((latestToolFailureDiagnostic + "\n").utf8)) }
    return 1
  }
}

/// Capture each attempt so a recovered safe-save race does not leave a stale error
/// in launchd's error log. Files avoid pipe-buffer deadlocks for large transfers.
private struct DestinationTrashSelection {
  let url: URL
  let info: stat
  let deleted: Bool
}

private func destinationTrashFailure(_ message: String) -> NSError {
  NSError(domain: "ElephantoDestinationTrash", code: 1,
    userInfo: [NSLocalizedDescriptionKey: message])
}

/// Select from rsync's read-only reconciliation, including excluded-file rules.
/// Empty directories are handled last; a new/unselected child prevents moving
/// its parent. No recursive removal is delegated to the transfer subprocess.
private func destinationTrashSelections(_ output: Data, root: URL) throws -> [DestinationTrashSelection] {
  var result: [String: DestinationTrashSelection] = [:]
  let deletionPrefix = Array("*deleting ".utf8)
  for line in output.split(separator: 10) {
    let deleted = line.starts(with: deletionPrefix)
    let name: [UInt8]
    var directoryRecord = false
    if deleted { name = Array(line.dropFirst(deletionPrefix.count)) }
    else {
      let fields = line.split(separator: 9, maxSplits: 2, omittingEmptySubsequences: false)
      guard fields.count == 3 else { continue }
      let item = Array(fields[0])
      guard item.count >= 2, [UInt8(60), 62, 99, 46].contains(item[0]) else { continue }
      directoryRecord = item[1] == 100
      name = Array(fields[2])
    }
    guard var relative = SyncHistoryStore.rsyncNameForMutation(name) else {
      throw destinationTrashFailure("A backup filename could not be decoded safely. No files were moved to Trash.")
    }
    if relative.hasPrefix("./") { relative.removeFirst(2) }
    while relative.hasSuffix("/") { relative.removeLast() }
    if relative.isEmpty || relative == "." { continue }
    let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
    guard !relative.hasPrefix("/"), !relative.utf8.contains(0),
          parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
      throw destinationTrashFailure("A backup path is unsafe. No files were moved to Trash.")
    }
    let url = root.appendingPathComponent(relative)
    var info = stat()
    if lstat(url.path, &info) != 0 {
      // Newly copied trees need not have destination parents yet. There is no
      // old payload to move; parent validation belongs to existing selections.
      guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      continue
    }
    // Never follow an intermediate link into an unrelated folder or source.
    var parent = root
    for component in parts.dropLast() {
      parent.appendPathComponent(String(component))
      var info = stat()
      guard lstat(parent.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
        throw destinationTrashFailure("A backup parent folder changed or became a link. Retry after reviewing the destination.")
      }
    }
    if directoryRecord && !deleted && info.st_mode & S_IFMT == S_IFDIR { continue }
    result[url.path] = DestinationTrashSelection(url: url, info: info, deleted: deleted)
  }
  return result.values.sorted {
    let a = $0.url.pathComponents.count, b = $1.url.pathComponents.count
    return a == b ? $0.url.path < $1.url.path : a > b
  }
}

private func moveDestinationSelectionsToTrash(_ selections: [DestinationTrashSelection], root: URL,
                                             validateDestination: () -> Void) throws -> [SyncHistoryFile] {
  guard let identity = BackupFolderIdentity.read(root.path) else {
    throw destinationTrashFailure("The backup destination is unavailable. No files were moved to Trash.")
  }
  var removed: [SyncHistoryFile] = []
  for selection in selections {
    stopIfManualCancelled()
    validateDestination()
    guard BackupFolderIdentity.read(root.path) == identity else {
      throw destinationTrashFailure("The backup destination changed before Trash could be used.")
    }
    var parent = selection.url.deletingLastPathComponent()
    while parent.path != root.path {
      var ancestor = stat()
      guard parent.path.hasPrefix(root.path + "/"), lstat(parent.path, &ancestor) == 0,
            ancestor.st_mode & S_IFMT == S_IFDIR else {
        throw destinationTrashFailure("A backup parent folder changed or became a link before Trash could be used.")
      }
      parent.deleteLastPathComponent()
    }
    var current = stat()
    guard lstat(selection.url.path, &current) == 0,
          current.st_dev == selection.info.st_dev, current.st_ino == selection.info.st_ino,
          current.st_mode == selection.info.st_mode else {
      throw destinationTrashFailure("A backup item changed before it could be moved to Trash. Existing data was preserved.")
    }
    if current.st_mode & S_IFMT == S_IFDIR {
      // Child removals may change directory timestamps, but never authorize
      // moving newly arrived or excluded children with their parent.
      guard try fm.contentsOfDirectory(atPath: selection.url.path).isEmpty else { continue }
    } else {
      guard current.st_size == selection.info.st_size,
            current.st_mtimespec.tv_sec == selection.info.st_mtimespec.tv_sec,
            current.st_mtimespec.tv_nsec == selection.info.st_mtimespec.tv_nsec else {
        throw destinationTrashFailure("A backup file changed before Trash could be used. Existing data was preserved.")
      }
    }
    do { _ = try ArchiveIntegrity.moveUserItemToTrash(selection.url) }
    catch {
      throw destinationTrashFailure("A backup item could not be moved to Trash. No permanent deletion was attempted. " + error.localizedDescription)
    }
    if selection.deleted {
      let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
      removed.append(SyncHistoryFile(path: String(selection.url.path.dropFirst(prefix.count)), sizeBytes: nil, status: .deleted))
    }
  }
  return removed
}

func runLiveRsync(_ arguments: [String], validateDestination: (() -> Void)? = nil) throws -> (status: Int32, changed: Bool, errors: Data, transferBytes: Int64) {
  stopIfManualCancelled()
  publishManualProgress("checking")
  let directory = workerTemporaryDirectory.appendingPathComponent("ElephantoLiveTransfer-\(UUID().uuidString)")
  try fm.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: directory) }
  let output = directory.appendingPathComponent("output")
  let errors = directory.appendingPathComponent("errors")
  fm.createFile(atPath: output.path, contents: nil)
  fm.createFile(atPath: errors.path, contents: nil)
  let outputHandle = try FileHandle(forWritingTo: output)
  let errorHandle = try FileHandle(forWritingTo: errors)
  defer { try? outputHandle.close(); try? errorHandle.close() }
  var transferArguments = arguments
  var removedFiles: [SyncHistoryFile] = []
  var replacementRecovery: (url: URL, identity: BackupFolderIdentity)?
  var liveCopyPlanned = false
  defer {
    // Only empty, identity-bound internal staging directories may be removed.
    // Any interrupted attempt containing user bytes remains recoverable.
    if let recovery = replacementRecovery,
       BackupFolderIdentity.read(recovery.url.path) == recovery.identity,
       (try? fm.contentsOfDirectory(atPath: recovery.url.path).isEmpty) == true {
      _ = rmdir(recovery.url.path)
    }
  }
  if !arguments.contains("--dry-run") {
    guard let config = activeConfigForAccess, let validateDestination else {
      throw destinationTrashFailure("Source and destination safety could not be checked. Backup stopped.")
    }
    validateDestination()
    let root = URL(fileURLWithPath: BackupSafety.canonicalPath(config.target))
    let plan = Process()
    plan.executableURL = URL(fileURLWithPath: "/usr/bin/rsync")
    plan.arguments = arguments + ["--dry-run", "--itemize-changes", "--out-format=%i\t%l\t%n"]
    inheritWorkerLock(plan)
    plan.standardOutput = outputHandle; plan.standardError = errorHandle
    try plan.run(); plan.waitUntilExit()
    let planStatus = BackupProcessExitStatus.normalized(plan)
    stopIfTransferPaused(planStatus); stopIfManualCancelled()
    guard planStatus == 0 else { return (planStatus, false, try Data(contentsOf: errors), 0) }
    let planned = try Data(contentsOf: output)
    let selections = try destinationTrashSelections(planned, root: root)
    // Trash does not free space. Charge the complete planned copy before moving
    // a prior backup, including metadata-only replacements that now need copying.
    var required: Int64 = 0
    for line in planned.split(separator: 10) {
      let fields = line.split(separator: 9, maxSplits: 2, omittingEmptySubsequences: false)
      guard fields.count == 3 else { continue }
      let item = Array(fields[0])
      guard item.count >= 2, item[1] == 102 else { continue }
      guard let bytes = Int64(String(decoding: fields[1], as: UTF8.self)), bytes >= 0,
            required <= Int64.max - bytes else { throw destinationTrashFailure("The backup copy size could not be checked safely.") }
      required += bytes
    }
    liveCopyPlanned = config.isLive && required > 0
    if required > 0 { ensureFreeSpace(at: root, required: required) }
    // Keep a unique same-device recovery folder for a file that changes between
    // planning and copying. Never put user payload into the ephemeral log folder.
    let recovery = root.deletingLastPathComponent().appendingPathComponent(".elephanto-recovered-" + UUID().uuidString, isDirectory: true)
    let plans: [BackupConfig]
    do {
      plans = try ScheduleInstallationStore.archiveProtectionPlans(support: backupExclusionsURL.deletingLastPathComponent()) + [config]
    } catch {
      // A save can start after the destination check and finish before the
      // caller's catch revalidates it. Keep this typed wait out of generic rsync
      // failures. No backup item or recovery folder has been changed yet.
      if ScheduleInstallationStore.isContention(error) {
        fail("Schedule controls are being updated. Automatic work will retry after the update finishes.",
          code: 75, recordActivity: false, notify: false)
      }
      throw error
    }
    guard BackupPaths.sourceConflict(destination: recovery.path, plans: plans) == nil,
          mkdir(recovery.path, 0o700) == 0, let recoveryIdentity = BackupFolderIdentity.read(recovery.path) else {
      throw destinationTrashFailure("A safe recovery folder could not be prepared. No backup files were moved to Trash.")
    }
    replacementRecovery = (recovery, recoveryIdentity)
    removedFiles = try moveDestinationSelectionsToTrash(selections, root: root, validateDestination: validateDestination)
    // Deletions are performed only through native Trash, never by rsync. -b
    // preserves an unexpected racing replacement rather than discarding bytes.
    transferArguments.removeAll { ["--delete", "--delete-before", "--delete-after", "--delete-during", "--delete-delay", "--del"].contains($0) }
    transferArguments += ["--backup", "--backup-dir=" + recovery.path]
    try outputHandle.truncate(atOffset: 0); try outputHandle.seek(toOffset: 0)
    try errorHandle.truncate(atOffset: 0); try errorHandle.seek(toOffset: 0)
    validateDestination()
  }
  let task = Process()
  task.executableURL = URL(fileURLWithPath: "/usr/bin/rsync")
  task.arguments = transferArguments + ["--itemize-changes", "--out-format=%i\t%l\t%n"]
  inheritWorkerLock(task, liveCopyPlanned: liveCopyPlanned)
  task.standardOutput = outputHandle
  task.standardError = errorHandle
  publishManualProgress(liveCopyPlanned ? "syncing" : "checking")
  try task.run()
  task.waitUntilExit()
  if let recovery = replacementRecovery,
     BackupFolderIdentity.read(recovery.url.path) == recovery.identity {
    if try fm.contentsOfDirectory(atPath: recovery.url.path).isEmpty { _ = rmdir(recovery.url.path) }
    else {
      do { _ = try ArchiveIntegrity.moveUserItemToTrash(recovery.url) }
      catch { throw destinationTrashFailure("Prior backup data was preserved at \(recovery.url.path), but could not be moved to Trash. No permanent deletion was attempted. " + error.localizedDescription) }
    }
  }
  stopIfTransferPaused(BackupProcessExitStatus.normalized(task))
  stopIfManualCancelled()
  // macOS rsync can mix literal UTF-8 bytes with octal escapes. Decode names
  // from the original bytes; lossy text is used only for ASCII itemize flags.
  let outputData = try Data(contentsOf: output)
  let text = String(decoding: outputData, as: UTF8.self)
  let changed = !removedFiles.isEmpty || text.split(separator: "\n").contains { line in
    // Ignore directory timestamps and metadata-only updates emitted by editors.
    // Track transfers, new directories/symlinks, and removals, including empty files.
    let item = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).first ?? line
    return item.hasPrefix(">f") || item.hasPrefix("<f") || item.hasPrefix("cL")
      || item.hasPrefix("*deleting") || item.contains("++++")
  }
  // A failed process may leave an incomplete output row. Preserve its actual
  // error and let the caller recheck destination identity before classifying it.
  let status = BackupProcessExitStatus.normalized(task)
  if status != 0 {
    let diagnostics = try Data(contentsOf: errors)
    if let config = activeConfigForAccess {
      observedSyncErrors = SyncHistoryStore.rsyncErrors(from: diagnostics, source: config.source, destination: config.target)
    }
    return (status, changed, diagnostics, 0)
  }
  observedSyncErrors = []
  var transferBytes: Int64 = 0
  for line in text.split(separator: "\n") where line.hasPrefix(">f") || line.hasPrefix("<f") {
    let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
    guard fields.count == 3, let bytes = Int64(fields[1]), bytes >= 0,
          transferBytes <= Int64.max - bytes else {
      throw NSError(domain: "ElephantoLiveTransfer", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Could not measure the pending Live transfer."])
    }
    transferBytes += bytes
  }
  if !arguments.contains("--dry-run") {
    successfulSyncFiles.append(contentsOf: removedFiles)
    successfulSyncFiles.append(contentsOf: SyncHistoryStore.rsyncFiles(from: outputData))
  }
  return (BackupProcessExitStatus.normalized(task), changed, try Data(contentsOf: errors), transferBytes)
}

/// A trailing slash tells rsync to copy directory contents rather than the directory.
func withSlash(_ path: String) -> String { path.hasSuffix("/") ? path : path + "/" }

/// Resolves alternate spellings and symbolic links before safety comparisons.
func canonicalPath(_ path: String) -> String {
  URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
}

func availableFreeSpace(at url: URL) -> Int64? { BackupSafety.availableCapacity(at: url) }

func capacityFailureMessage(required: Int64, available: Int64, archive: Bool) -> String {
  let formatter = ByteCountFormatter()
  formatter.countStyle = .file
  return "Not enough free space\(archive ? " for the safety archive" : ""). Elephanto needs about \(formatter.string(fromByteCount: required)) but only \(formatter.string(fromByteCount: available)) is available on this destination."
}

func persistCapacityWait(required: Int64, archive: Bool, storageURL: URL? = nil) {
  guard let config = activeConfigForAccess, let url = activeConfigurationURLForTransfer else { return }
  let wait = DestinationCapacityWait(source: config.source, target: config.target, requiredBytes: required,
    storagePath: (archive ? BackupPaths.archiveWriteRoot(target: config.target, lineage: config.archiveDestinations?[config.target]) : storageURL ?? URL(fileURLWithPath: config.target)).path)
  do {
    _ = try updateRuntimeControl(at: runtimeControlURL(for: url)) {
      if archive { $0.archiveCapacityWait = wait } else { $0.syncCapacityWait = wait }
    }
  } catch { emitDiagnosticError(Data("Could not save destination capacity wait.\n".utf8)) }
}

func persistArchiveVerificationWait(_ config: BackupConfig, reason: String) {
  guard let activeConfigURL = activeConfigurationURLForTransfer else { return }
  let root = BackupPaths.archiveWriteRoot(target: config.target, lineage: config.archiveDestinations?[config.target])
  do {
    _ = try updateRuntimeControl(at: runtimeControlURL(for: activeConfigURL)) {
      $0.archiveVerificationWait = ArchiveVerificationWait(source: config.source, target: config.target,
        storagePath: root.path, keyID: config.archiveSecurityKeyID, reason: reason, savedAt: Date())
    }
  } catch {
    emitDiagnosticError(Data(("The archive verification hold could not be saved: " + error.localizedDescription + "\n").utf8))
  }
}

func waitingForCapacity(_ config: BackupConfig, control: ScheduleRuntimeControl, archive: Bool) -> Bool {
  let wait = archive ? control.archiveCapacityWait : control.syncCapacityWait
  guard let wait else { return false }
  let storage = archive ? BackupPaths.archiveWriteRoot(target: config.target, lineage: config.archiveDestinations?[config.target]) : URL(fileURLWithPath: config.target)
  let available = availableFreeSpace(at: storage)
  let waiting = wait.isWaiting(source: config.source, target: config.target, available: available, storagePath: storage.path)
  // A successful control read does not complete a backup. If an older reader
  // failed and the verified lane is still short of space, replace only that
  // stale control alarm with the actual current blocker, once. Retain history.
  if waiting, let activityLogURL,
     let latest = ElephantoActivityHistory.load(from: activityLogURL).first(where: {
       [.backupFailed, .dailySyncSucceeded, .manualBackupSucceeded, .backupRefreshSucceeded].contains($0.kind)
     }), latest.kind == .backupFailed,
     latest.detail.hasPrefix("Schedule control is invalid.") || latest.detail.hasPrefix("Schedule controls could not be read.") {
    let reason = BackupFailureReason.capacityWait(required: wait.requiredBytes, available: available,
                                                 target: config.target, archive: archive)
    let detail = reason.title + ": " + reason.message + "\nFolder: " + config.target
    let recorded = (try? ElephantoActivityHistory.appendFailureIfChanged(
      ElephantoActivityEvent(date: Date(), kind: .backupFailed,
        title: "\(activeOperationName) Waiting for Capacity", detail: detail),
      to: activityLogURL, context: ElephantoLogContext(config: config))) ?? false
    if recorded { emitDiagnosticError(Data((detail + "\n").utf8)) }
  }
  return waiting
}

/// Stops before backup when the destination volume reports insufficient capacity.
func ensureFreeSpace(at url: URL, required: Int64, archive: Bool = false) {
  if !archive { syncCapacityRequirement = required }
  guard let available = availableFreeSpace(at: url) else { return }
  guard available >= required else {
    persistCapacityWait(required: required, archive: archive, storageURL: url)
    fail(capacityFailureMessage(required: required, available: available, archive: archive))
  }
}

/// Missing settings preserve the legacy copy behavior; malformed settings stop the run safely.
func loadBackupExclusions() -> BackupExclusionSettings {
  guard fm.fileExists(atPath: backupExclusionsURL.path) else { return .disabled }
  do {
    return try JSONDecoder().decode(
      BackupExclusionSettings.self, from: Data(contentsOf: backupExclusionsURL))
  } catch {
    fail("Backup exclusion settings are invalid: \(error.localizedDescription)")
  }
}

/// Escapes wildcard characters so a Finder-selected folder is treated as a literal path.
func escapedRsyncFilterLiteral(_ value: String) -> String {
  var escaped = ""
  for character in value {
    if ["\\", "*", "?", "[", "]"].contains(character) { escaped.append("\\") }
    escaped.append(character)
  }
  return escaped
}

/// Builds a case-insensitive ASCII extension pattern supported by the system rsync.
func rsyncExtensionPattern(_ value: String) -> String? {
  let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    .trimmingCharacters(in: CharacterSet(charactersIn: "."))
    .lowercased()
  guard !trimmed.isEmpty, trimmed.count <= 20,
        trimmed.unicodeScalars.allSatisfy({
          CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
        }) else { return nil }

  let suffix = trimmed.map { character -> String in
    guard character.isASCII, character.isLetter else { return String(character) }
    return "[\(character.lowercased())\(character.uppercased())]"
  }.joined()
  return "*.\(suffix)"
}

/// Converts global exclusions into rsync arguments for the active source root.
func backupExclusionArguments(_ settings: BackupExclusionSettings, source: String) -> [String] {
  var patterns: [String] = []
  if settings.excludeHiddenFiles { patterns.append(".*") }
  if settings.excludeCacheFolders {
    patterns += ["Cache/", "Caches/", ".cache/"]
  }
  patterns += settings.fileExtensions.compactMap(rsyncExtensionPattern)

  let canonicalSource = canonicalPath(source)
  for folder in settings.selectedFolderPaths {
    let canonicalFolder = canonicalPath(folder)
    guard canonicalFolder.hasPrefix(canonicalSource + "/") else { continue }
    let relative = String(canonicalFolder.dropFirst(canonicalSource.count + 1))
    guard !relative.isEmpty else { continue }
    patterns.append("/\(escapedRsyncFilterLiteral(relative))/")
  }

  var arguments: [String] = []
  var seen = Set<String>()
  for pattern in patterns where seen.insert(pattern).inserted {
    arguments.append("--exclude=\(pattern)")
  }
  if let maximum = settings.maximumFileSizeBytes, maximum > 0 {
    arguments.append("--max-size=\(maximum)")
  }
  return arguments
}

/// Only tagged private staging directories can be reclaimed after a crash or
/// ejection. Completed archives and unrecognized folders are never candidates.
private struct ArchiveStageReceipt: Codable {
  let format: String
  let token: String
  let source: String
  let destinationKey: String
  let destination: BackupArchiveLineage.FolderIdentity?
  let parent: BackupArchiveLineage.FolderIdentity?
  let fileName: String
}
private var currentArchiveStage: (url: URL, identity: BackupFolderIdentity)?

@discardableResult
private func removeOwnedArchiveStage(_ directory: URL, config: BackupConfig,
                                     currentIdentity: BackupFolderIdentity? = nil) -> Bool {
  do { try ArchiveQATrashIsolation.validateWorkerWritePaths(directory) }
  catch { return false }
  let prefix = ".elephanto-stage-"
  guard directory.lastPathComponent.hasPrefix(prefix),
        let token = UUID(uuidString: String(directory.lastPathComponent.dropFirst(prefix.count))) else { return false }
  let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
  guard fd >= 0 else { return false }
  defer { close(fd) }
  var info = stat()
  guard fstat(fd, &info) == 0, info.st_uid == geteuid(), (info.st_mode & 0o077) == 0 else { return false }
  let marker = openat(fd, ".owner.json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
  guard marker >= 0 else { return false }
  let handle = FileHandle(fileDescriptor: marker, closeOnDealloc: true)
  defer { try? handle.close() }
  var markerInfo = stat()
  guard fstat(marker, &markerInfo) == 0, markerInfo.st_mode & S_IFMT == S_IFREG,
        markerInfo.st_uid == geteuid(), markerInfo.st_nlink == 1, markerInfo.st_size > 0, markerInfo.st_size <= 8192,
        let data = try? handle.readToEnd(), let receipt = try? JSONDecoder().decode(ArchiveStageReceipt.self, from: data),
        receipt.format == "ElephantoArchiveStage/v1", UUID(uuidString: receipt.token) == token,
        receipt.source == canonicalPath(config.source), receipt.destinationKey == destinationIdentity(config.target),
        receipt.fileName.hasPrefix(".Elephanto_"), receipt.fileName.hasSuffix(".incomplete"),
        receipt.fileName == URL(fileURLWithPath: receipt.fileName).lastPathComponent else { return false }
  let isCurrent = currentIdentity.map { BackupFolderIdentity.read(directory.path) == $0 } ?? false
  let isRecovered = receipt.destination != nil && receipt.parent != nil
    && receipt.destination == BackupArchiveLineage.FolderIdentity.read(config.target)
    && receipt.parent == BackupArchiveLineage.FolderIdentity.read(directory.deletingLastPathComponent().path)
  guard isCurrent || isRecovered,
        let names = try? fm.contentsOfDirectory(atPath: directory.path),
        Set(names).isSubset(of: [".owner.json", receipt.fileName, receipt.fileName + ".verified.json"]) else { return false }
  let evidenceName = receipt.fileName + ".verified.json"
  if names.contains(evidenceName) {
    var evidence = stat()
    guard fstatat(fd, evidenceName, &evidence, AT_SYMLINK_NOFOLLOW) == 0,
          evidence.st_mode & S_IFMT == S_IFREG, evidence.st_uid == geteuid(), evidence.st_nlink == 1,
          unlinkat(fd, evidenceName, 0) == 0 else { return false }
  }
  if names.contains(receipt.fileName) {
    var payload = stat()
    guard fstatat(fd, receipt.fileName, &payload, AT_SYMLINK_NOFOLLOW) == 0,
          payload.st_mode & S_IFMT == S_IFREG, payload.st_uid == geteuid(), payload.st_nlink == 1,
          unlinkat(fd, receipt.fileName, 0) == 0 else { return false }
  }
  guard unlinkat(fd, ".owner.json", 0) == 0 else { return false }
  return rmdir(directory.path) == 0
}

private func prepareArchiveStage(parent: URL, fileName: String, config: BackupConfig) throws -> URL {
  let token = UUID().uuidString
  let directory = parent.appendingPathComponent(".elephanto-stage-" + token, isDirectory: true)
  try ArchiveQATrashIsolation.validateWorkerWritePaths(directory)
  guard mkdir(directory.path, 0o700) == 0, let identity = BackupFolderIdentity.read(directory.path) else {
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
  let receipt = ArchiveStageReceipt(format: "ElephantoArchiveStage/v1", token: token,
    source: canonicalPath(config.source), destinationKey: destinationIdentity(config.target),
    destination: BackupArchiveLineage.FolderIdentity.read(config.target),
    parent: BackupArchiveLineage.FolderIdentity.read(parent.path), fileName: fileName)
  let marker = open(directory.appendingPathComponent(".owner.json").path,
    O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
  guard marker >= 0 else { _ = rmdir(directory.path); throw POSIXError(.EACCES) }
  let handle = FileHandle(fileDescriptor: marker, closeOnDealloc: true)
  do {
    try handle.write(contentsOf: JSONEncoder().encode(receipt))
    try handle.synchronize(); try handle.close()
  } catch {
    try? handle.close(); try? fm.removeItem(at: directory.appendingPathComponent(".owner.json"))
    _ = rmdir(directory.path); throw error
  }
  currentArchiveStage = (directory, identity)
  return directory.appendingPathComponent(fileName)
}

private func removeInterruptedArchiveStages(config: BackupConfig) {
  for parent in BackupPaths.archiveDirectories(target: config.target, lineage: config.archiveDestinations?[config.target]) {
    guard BackupPaths.archiveRootIsAvailable(parent, target: config.target, lineage: config.archiveDestinations?[config.target]),
          let entries = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else { continue }
    for entry in entries where entry.lastPathComponent.hasPrefix(".elephanto-stage-") {
      if removeOwnedArchiveStage(entry, config: config) { emitOutput("Removed interrupted archive staging data after recovery.") }
    }
  }
}

/// Write a NUL-delimited, nonrecursive tar selection. Exclusions are applied
/// before traversal so omitted folders (including unreadable ones) are not read.
/// No staging mirror is created and source filenames never become tar options.
func writeArchiveOnlySelection(source: URL, settings: BackupExclusionSettings, to list: URL) throws -> Int64 {
  let fd = open(list.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
  guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  defer { try? output.close() }
  let root = canonicalPath(source.path)
  let selected = settings.selectedFolderPaths.map(canonicalPath).filter { $0.hasPrefix(root + "/") }
  let extensions = Set(settings.fileExtensions.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
  let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
    .fileSizeKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey]
  var required: Int64 = 100_000_000
  func add(_ bytes: Int64) { let sum = required.addingReportingOverflow(max(0, bytes)); required = sum.overflow ? .max : sum.partialValue }
  func append(_ relative: String) throws {
    try output.write(contentsOf: Data(("./" + source.lastPathComponent + relative).utf8))
    try output.write(contentsOf: Data([0])); add(1024)
  }
  try append("") // An empty source still produces a restorable directory.
  var enumerationError: Error?
  guard let entries = fm.enumerator(at: source, includingPropertiesForKeys: Array(keys), errorHandler: { _, error in
    enumerationError = error; return false
  }) else { throw CocoaError(.fileReadUnknown) }
  for case let entry as URL in entries {
    stopIfManualCancelled()
    let values = try entry.resourceValues(forKeys: keys)
    let directory = values.isDirectory == true && values.isSymbolicLink != true
    let name = entry.lastPathComponent
    // Foundation can return /var for an enumerated /private/var URL. Resolve
    // the parent only, keeping leaf symbolic links as links in the archive.
    let entryPath = canonicalPath(entry.deletingLastPathComponent().path) + "/" + name
    let excluded = name == ".DS_Store" || name == ".tmp.driveupload"
      || (settings.excludeHiddenFiles && name.hasPrefix("."))
      || (directory && settings.excludeCacheFolders && ["Cache", "Caches", ".cache"].contains(name))
      || selected.contains(where: { entryPath == $0 || entryPath.hasPrefix($0 + "/") })
      || (!directory && extensions.contains(entry.pathExtension.lowercased()))
      || (values.isRegularFile == true && values.isSymbolicLink != true
          && settings.maximumFileSizeBytes.map { $0 > 0 && Int64(values.fileSize ?? 0) > $0 } == true)
    if excluded { if directory { entries.skipDescendants() }; continue }
    guard directory || values.isRegularFile == true || values.isSymbolicLink == true else {
      throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSFilePathErrorKey: entry.path])
    }
    guard entryPath.hasPrefix(root + "/") else { throw CocoaError(.fileReadInvalidFileName) }
    try append(String(entryPath.dropFirst(root.count)))
    if values.isRegularFile == true && values.isSymbolicLink != true {
      add(max(Int64(values.fileSize ?? 0), Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)))
    }
  }
  if let enumerationError { throw enumerationError }
  return required
}

func archiveSelectionPaths(source: URL, list: URL) throws -> [String] {
  let prefix = "./" + source.lastPathComponent
  return try Data(contentsOf: list).split(separator: 0).map { row in
    guard let path = String(data: Data(row), encoding: .utf8),
          path == prefix || path.hasPrefix(prefix + "/") else { throw ArchiveContentIdentity.Failure.invalidState }
    return path == prefix ? "" : String(path.dropFirst(prefix.count + 1))
  }
}

// MARK: - Live source monitoring

/// FSEvents observes the entire source tree. Every burst is coalesced into one signed-worker
/// child run so Live shares the normal path checks, runtime controls, exclusions, and lock.
final class LiveSourceMonitor {
  private let source: String
  private let activeConfigURL: URL
  private let queue = DispatchQueue(label: "com.elephanto.live-monitor")
  private let stopped = DispatchSemaphore(value: 0)
  private var shutdownRequested = false
  private var stream: FSEventStreamRef?
  private var retryTimer: DispatchSourceTimer?
  private var pendingChangeSync: DispatchWorkItem?
  private var needsSync = true
  private var isSyncing = false
  private var changeGeneration = 0
  private var syncNotBefore: DispatchTime?
  private var failedSyncRetryNotBefore: DispatchTime?
  private var accessHoldReadIssue: String?
  private var permissionRetryGate = FolderAccessRetryGate()
  private var sourceWasUnavailable = false
  private var destinationWasUnavailable = false
  private var observedSourceIdentity: BackupFolderIdentity?
  private var observedDestinationIdentity: BackupFolderIdentity?
  private var nextReconciliation: DispatchTime?
  private let reconciliationInterval: TimeInterval
  private let changeQuietPeriod: TimeInterval

  init(source: String, activeConfigURL: URL) {
    self.source = source
    self.activeConfigURL = activeConfigURL
    let configuredQuietPeriod = ProcessInfo.processInfo.environment["ELEPHANTO_LIVE_QUIET_PERIOD"]
      .flatMap(TimeInterval.init)
    self.changeQuietPeriod = max(0.1, configuredQuietPeriod ?? 1.5)
    let interval = ProcessInfo.processInfo.environment["ELEPHANTO_LIVE_RECONCILE_INTERVAL"]
      .flatMap(TimeInterval.init) ?? 60
    self.reconciliationInterval = interval.isFinite ? max(1, interval) : 60
  }

  func run() {
    let monitorIdentity = SHA256.hash(data: Data(activeConfigURL.standardizedFileURL.path.utf8))
      .map { String(format: "%02x", $0) }.joined()
    let monitorLock = open(lockDirectory.appendingPathComponent(".elephanto-monitor.\(monitorIdentity).lock").path,
                           O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard monitorLock >= 0 else { fail("Could not open the Live monitor lock.") }
    guard flock(monitorLock, LOCK_EX | LOCK_NB) == 0 else { close(monitorLock); return }
    defer { close(monitorLock) }
    if ProcessInfo.processInfo.environment["ELEPHANTO_LIVE_ONCE"] == "1" {
      _ = syncIfNeeded()
      return
    }

    // Managed monitors drain a running batch on stop/update, preserving its lock
    // cleanup. They also exit if their scheduler dies, avoiding orphan watchers.
    var lifetimeTimer: DispatchSourceTimer?
    var terminationSource: DispatchSourceSignal?
    if ProcessInfo.processInfo.environment["ELEPHANTO_MANAGED_CHILD"] == "1" {
      let parent = getppid()
      signal(SIGTERM, SIG_IGN)
      let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
      termination.setEventHandler { [weak self] in
        self?.shutdownRequested = true
        self?.stopped.signal()
      }
      termination.resume()
      terminationSource = termination
      let lifetime = DispatchSource.makeTimerSource(queue: queue)
      lifetime.schedule(deadline: .now() + 0.5, repeating: 0.5)
      lifetime.setEventHandler { [weak self] in
        if parent == 1 || getppid() != parent {
          self?.shutdownRequested = true
          self?.stopped.signal()
        }
      }
      lifetime.resume()
      lifetimeTimer = lifetime
    }
    defer { lifetimeTimer?.cancel(); terminationSource?.cancel() }

    // Retry a coalesced change after a concurrent archival run and resume immediately after a pause.
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now(), repeating: 2)
    timer.setEventHandler { [weak self] in
      guard let self else { return }
      guard let config = self.loadCurrentConfig(), config.isLive else {
        self.stopped.signal()
        return
      }
      if let stop = config.dailyStopDate, Date() >= stop {
        self.stopped.signal()
        return
      }
      _ = self.syncIfNeeded()
    }
    retryTimer = timer
    timer.resume()
    stopped.wait()

    retryTimer?.cancel()
    pendingChangeSync?.cancel()
    if let stream {
      FSEventStreamStop(stream)
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
    }
  }

  private func startWatching() -> Bool {
    guard stream == nil else { return true }
    var context = FSEventStreamContext(
      version: 0,
      info: Unmanaged.passUnretained(self).toOpaque(),
      retain: nil,
      release: nil,
      copyDescription: nil
    )
    let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
      guard let info else { return }
      let monitor = Unmanaged<LiveSourceMonitor>.fromOpaque(info).takeUnretainedValue()
      monitor.sourceDidChange()
    }
    let flags = FSEventStreamCreateFlags(
      kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
    )
    stream = FSEventStreamCreate(
      kCFAllocatorDefault,
      callback,
      &context,
      [source] as CFArray,
      FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
      0.40,
      flags
    )
    guard let stream else {
      return false
    }

    FSEventStreamSetDispatchQueue(stream, queue)
    guard FSEventStreamStart(stream) else {
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      self.stream = nil
      return false
    }

    return true
  }

  /// Editors commonly emit several file-system events for one save (temporary writes,
  /// renames, metadata, and autosave). Wait for a short quiet period so the complete
  /// burst is mirrored and recorded as one meaningful Live activity.
  private func sourceDidChange() {
    needsSync = true
    changeGeneration += 1
    let generation = changeGeneration
    let deadline = DispatchTime.now() + changeQuietPeriod
    syncNotBefore = deadline
    pendingChangeSync?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.changeGeneration == generation else { return }
      self.syncNotBefore = nil
      _ = self.syncIfNeeded()
    }
    pendingChangeSync = work
    queue.asyncAfter(deadline: deadline, execute: work)
  }

  @discardableResult
  private func syncIfNeeded() -> Bool {
    guard !isSyncing, !shutdownRequested else { return true }
    guard let config = loadCurrentConfig(), config.isLive else {
      stopped.signal()
      return true
    }
    let now = Date()
    // Daily Sync Start Date schedules Snapshot runs. Live begins mirroring as soon as
    // its launch agent starts, including plans converted from a legacy Snapshot whose
    // next scheduled start is still in the future.
    if let stop = config.dailyStopDate, now >= stop {
      recordAutomaticStopIfNeeded(for: config, at: now)
      stopped.signal()
      return true
    }
    let controlURL = runtimeControlURL(for: activeConfigURL)
    var control = loadRuntimeControl(from: controlURL)
    do {
      accessHoldsBeforeAttempt = try ProtectedFolderAccessStore.read(
        at: ProtectedFolderAccessStore.url(globalControlURL: globalControlURL))
        .filter { block in [config.source, config.target].contains(where: block.contains) }
      if !accessHoldsBeforeAttempt.isEmpty {
        permissionRetryGate.block(sequence: control.permissionRetrySequence)
      }
      accessHoldReadIssue = nil
    } catch {
      let message = "Folder access holds could not be checked. Automatic work is waiting. " + error.localizedDescription
      if accessHoldReadIssue != message { emitDiagnosticError(Data((message + "\n").utf8)); accessHoldReadIssue = message }
      return true
    }
    if control.isPaused, let pausedUntil = control.pausedUntil, pausedUntil <= now {
      do {
        control = try updateRuntimeControl(at: controlURL) { latest in
          if latest.isPaused, let end = latest.pausedUntil, end <= now {
            latest.isPaused = false
            latest.pausedUntil = nil
          }
        }
      } catch {
        fail("Could not resume Elephanto Live: \(error.localizedDescription)")
      }
      if !control.isPaused, let activityLogURL {
        _ = try? ElephantoActivityHistory.appendIfLatestRelatedKind(
          ElephantoActivityEvent(
            date: now, kind: .scheduleAutoResumed,
            title: "Elephanto Live Resumed",
            detail: "The timed pause ended and Elephanto Live resumed."
          ),
          to: activityLogURL, context: activeConfigForAccess.map(ElephantoLogContext.init(config:)),
          relatedKinds: [.schedulePaused, .scheduleResumed,
                         .scheduleAutoResumed, .scheduleStopped]
        ) { $0 != .scheduleAutoResumed && $0 != .scheduleResumed }
      }
    }
    // A remembered denial is rechecked at most once per ten seconds, not on
    // every FSEvent/two-second tick. Restoring access needs no per-plan click.
    if control.permissionDeniedSequence == control.permissionRetrySequence {
      permissionRetryGate.block(sequence: control.permissionRetrySequence)
    }
    guard permissionRetryGate.shouldProbe(sequence: control.permissionRetrySequence) else { return true }
    for (path, endpoint) in [(config.source, FolderAccess.Endpoint.source), (config.target, .destination)] {
      if let denial = FolderAccess.denial(at: path, endpoint: endpoint) {
        reportAccessDenied(denial)
        needsSync = true
        permissionRetryGate.block(sequence: control.permissionRetrySequence)
        persistAccessBlocked(sequence: control.permissionRetrySequence, to: controlURL)
        return true
      }
    }
    if permissionRetryGate.wasBlocked {
      needsSync = true
      permissionRetryGate.clear()
      if let stream {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
      }
    }
    if control.permissionDeniedSequence != nil {
      _ = try? updateRuntimeControl(at: controlURL) { latest in
        if latest.permissionRetrySequence == control.permissionRetrySequence {
          latest.permissionDeniedSequence = nil
        }
      }
    }
    if stream == nil {
      _ = startWatching()
      // Poll until FSEvents can attach after access is granted.
      needsSync = true
    }
    // A disconnected or renamed endpoint should not launch a failing child every two seconds.
    // Record and notify only on availability transitions; the pending change stays dirty and
    // is retried when both saved folders are available again.
    var sourceIsDirectory: ObjCBool = false
    var targetIsDirectory: ObjCBool = false
    let sourceIsAvailable = FileManager.default.fileExists(
      atPath: config.source, isDirectory: &sourceIsDirectory
    ) && sourceIsDirectory.boolValue && BackupSafety.savedVolumeIsMounted(for: config.source)
    if !sourceIsAvailable {
      if !sourceWasUnavailable {
        sourceWasUnavailable = true
        if recordFolderAvailabilityIfNeeded(
          kind: .sourceUnavailable,
          title: "Source Folder Unavailable",
          detail: "The saved source folder could not be found. Elephanto Live paused without changing the destination."
        ) {
          postNotification(
            "Source unavailable: \(config.source). Reconnect the disk or network drive. If the folder moved, select its new location in Modify. Elephanto Live will check again automatically while the plan is active."
          )
        }
      }
      return true
    }
    if sourceWasUnavailable {
      sourceWasUnavailable = false
      failedSyncRetryNotBefore = nil
      needsSync = true
      if recordFolderAvailabilityIfNeeded(
        kind: .sourceRecovered,
        title: "Source Folder Recovered",
        detail: "The saved source folder became available again. Elephanto Live will check it before retrying; the backup is not yet complete."
      ) {
        postNotification("Source available again: \(config.source). Elephanto Live will check it before retrying; the backup is not yet complete.")
      }
    }
    let destinationIsAvailable = FileManager.default.fileExists(
      atPath: config.target, isDirectory: &targetIsDirectory
    ) && targetIsDirectory.boolValue && BackupSafety.savedVolumeIsMounted(for: config.target)
    if !destinationIsAvailable {
      if !destinationWasUnavailable {
        destinationWasUnavailable = true
        if recordFolderAvailabilityIfNeeded(
          kind: .destinationUnavailable,
          title: "Destination Folder Unavailable",
          detail: "The saved destination folder could not be found. Elephanto Live paused without recreating it."
        ) {
          postNotification(
            "Destination unavailable: \(config.target). Reconnect the disk or network drive. If the folder moved, select its new location in Modify. Elephanto Live will check again automatically while the plan is active."
          )
        }
      }
      return true
    }
    if destinationWasUnavailable {
      destinationWasUnavailable = false
      failedSyncRetryNotBefore = nil
      needsSync = true
      if recordFolderAvailabilityIfNeeded(
        kind: .destinationRecovered,
        title: "Destination Folder Recovered",
        detail: "The saved destination folder became available again. Elephanto Live will check it before retrying; the backup is not yet complete."
      ) {
        postNotification("Destination available again: \(config.target). Elephanto Live will check it before retrying; the backup is not yet complete.")
      }
    }

    // A volume can disappear and return between health checks. Compare directory
    // identities as well as availability so an idle monitor cannot miss replacement.
    let sourceIdentity = BackupFolderIdentity.read(config.source)
    let destinationIdentity = BackupFolderIdentity.read(config.target)
    if observedSourceIdentity != sourceIdentity || observedDestinationIdentity != destinationIdentity {
      if observedSourceIdentity != sourceIdentity, let stream {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        _ = startWatching()
      }
      observedSourceIdentity = sourceIdentity
      observedDestinationIdentity = destinationIdentity
      needsSync = true
      failedSyncRetryNotBefore = nil
    }
    // Remote changes and dropped events may never reach FSEvents. A bounded cadence
    // reuses the same guarded batch and checksum checks rather than trusting events alone.
    if let nextReconciliation, DispatchTime.now() >= nextReconciliation { needsSync = true }

    // Keep checking folder health while paused, but never launch a sync batch until resumed.
    if control.isPaused, control.pausedUntil == nil || control.pausedUntil! > now {
      // Source enumeration proves read access without copying or probing writes
      // into a paused destination. Destination-write recovery still waits for
      // the guarded worker operation; a readable root alone cannot prove it.
      reportAccessRestored(config, sourceOnly: true)
      return true
    }

    if globalPauseRequested() { return true }
    guard needsSync else { return true }
    if let syncNotBefore, DispatchTime.now() < syncNotBefore { return true }
    if let failedSyncRetryNotBefore, DispatchTime.now() < failedSyncRetryNotBefore { return true }

    // Poll only this destination's volume capacity. Do not acquire a backup lock,
    // launch rsync, or emit another failure while the known demand cannot fit.
    guard !waitingForCapacity(config, control: control, archive: false) else { return true }
    isSyncing = true
    defer { isSyncing = false }
    var arguments = workerArguments
    guard let index = arguments.firstIndex(of: "--live") else { return false }
    arguments[index] = "--live-batch"
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
    let status = runProcess(executable, arguments)
    if status == 0 {
      // Only publishSyncResult clears capacity waits: a child may have returned
      // without copying after observing a newer wait written by another attempt.
      needsSync = false
      nextReconciliation = .now() + reconciliationInterval
      syncNotBefore = nil
      failedSyncRetryNotBefore = nil
    } else if status == 77 {
      permissionRetryGate.block(sequence: control.permissionRetrySequence)
      persistAccessBlocked(sequence: control.permissionRetrySequence, to: controlURL)
    } else if status != 75 {
      // Persistent failures must not launch another batch every two seconds.
      // Recheck periodically so a freed or reconnected volume still recovers.
      failedSyncRetryNotBefore = .now() + 60
    }
    return status == 0
  }

  private func persistAccessBlocked(sequence: Int, to url: URL) {
    _ = try? updateRuntimeControl(at: url) { latest in
      if latest.permissionRetrySequence == sequence { latest.permissionDeniedSequence = sequence }
    }
  }

  private func recordActivity(
    kind: ElephantoActivityEvent.Kind,
    title: String,
    detail: String
  ) {
    guard let activityLogURL else { return }
    try? ElephantoActivityHistory.append(
      ElephantoActivityEvent(date: Date(), kind: kind, title: title, detail: detail),
      to: activityLogURL, context: loadCurrentConfig().map(ElephantoLogContext.init(config:))
    )
  }

  private func loadCurrentConfig() -> BackupConfig? {
    guard let data = try? ScheduleInstallationStore.configurationData(at: activeConfigURL) else { return nil }
    do {
      let config = try JSONDecoder().decode(BackupConfig.self, from: data)
      try ArchiveQATrashIsolation.validateWorkerConfiguration(config)
      return config
    } catch { return nil }
  }
}

// MARK: - Backup workflow

func runWorker() {
  stopIfManualCancelled()
  // Step 1: Load the current configuration, with a legacy fallback for upgrades.
  let activeConfigURL: URL
  let configData: Data
  do {
    configData = try ScheduleInstallationStore.configurationData(at: configURL)
    activeConfigURL = configURL
  } catch {
    if ScheduleInstallationStore.isContention(error) { releaseWorkerLock(); exit(75) }
    guard explicitConfigURL == nil, !fm.fileExists(atPath: configURL.path),
          let legacy = try? Data(contentsOf: legacyConfigURL) else {
      fail("Elephanto configuration is unavailable: " + error.localizedDescription)
    }
    activeConfigURL = legacyConfigURL
    configData = legacy
  }
  guard let config = try? JSONDecoder().decode(BackupConfig.self, from: configData) else {
    fail("Elephanto configuration is missing or invalid.")
  }
  do { try ArchiveQATrashIsolation.validateWorkerConfiguration(config) }
  catch { fail("The loaded QA configuration no longer belongs to its disposable fixture.", code: 78,
    recordActivity: false, notify: false) }
  activeConfigForAccess = config
  activeConfigurationURLForTransfer = activeConfigURL
  stopIfManualCancelled()
  let logDirectories = Set([diagnosticLogDirectory,
    permissionActivityLogURL?.deletingLastPathComponent().path].compactMap { $0 })
  for directory in logDirectories {
    do { try ElephantoLogContext.configure(config, in: URL(fileURLWithPath: directory)) }
    catch { FileHandle.standardError.write(Data("Could not label plan logs: \(error.localizedDescription)\n".utf8)) }
  }
  // Step 2: Enforce the date window for every automatic job; Backup Now stays available.
  let requestedMode = workerArguments.first(where: {
    ["--daily", "--refresh", "--weekly", "--manual", "--live", "--live-batch", "--archive"].contains($0)
  }) ?? "--daily"
  if config.isArchiveOnly {
    guard requestedMode == "--archive" || requestedMode == "--manual"
        || ((requestedMode == "--refresh" || requestedMode == "--weekly") && workerArguments.contains("--manual-retry")) else {
      emitOutput("Archive Only ignores obsolete Live, Snapshot, and refresh jobs. No files were copied.")
      return
    }
  } else if requestedMode == "--archive" { fail("Archive Only requires an Archive Only configuration.") }
  let mode = config.isArchiveOnly ? "--refresh" : requestedMode
  switch mode {
  case "--live", "--live-batch":
    activeOperationName = "Elephanto Live"
  case "--refresh", "--weekly":
    activeOperationName = config.isArchiveOnly ? config.modeName : config.modeName + " Archival"
  case "--manual":
    activeOperationName = "Elephanto Now (\(config.modeName))"
  default:
    activeOperationName = "Elephanto Snapshot"
  }
  notificationsEnabled = config.notificationsEnabled ?? true
  guard BackupSafety.pathsAreSafelySeparated(source: config.source, target: config.target) else {
    fail("Source and destination must be absolute, separate folders. The filesystem root, destination drive roots, and nested paths are not supported.")
  }
  // Apply profile-wide protection before destination creation or any archive
  // migration. A valid pair within this plan can still target another plan's
  // source. Repeat this check at each existing transfer/retention boundary.
  func checkSavedDataProtection() {
    do {
      let plans = try ScheduleInstallationStore.archiveProtectionPlans(
        support: backupExclusionsURL.deletingLastPathComponent()) + [config]
      let archiveOperation = mode == "--refresh" || mode == "--weekly"
      let mutationPaths = [config.target] + (archiveOperation ? BackupPaths.protectedArchiveRoots(in: config) : [])
      for path in mutationPaths {
        if let owner = BackupPaths.sourceConflict(destination: path, plans: plans) {
          fail("Backup or archive storage overlaps the saved source for ‘\(URL(fileURLWithPath: owner.source).lastPathComponent)’. Choose a separate destination and archive location. Backup stopped to preserve source data.")
        }
      }
      if let owner = BackupPaths.archiveConflict(destination: config.target, plans: plans) {
        fail("This destination overlaps saved archives for ‘\(URL(fileURLWithPath: owner.source).lastPathComponent)’. Choose a separate destination folder. Backup stopped to protect these archives.")
      }
    } catch {
      if ScheduleInstallationStore.isContention(error) {
        fail("Schedule update in progress: source and archive safety checks are waiting for the save to finish. No archive or backup changes were made.",
          code: 75, recordActivity: false, notify: false)
      }
      fail("Saved source and archive locations could not be checked. Backup stopped to protect source data and existing archives. " + error.localizedDescription)
    }
  }
  checkSavedDataProtection()
  if mode == "--refresh" || mode == "--weekly" {
    guard BackupPaths.archivesAreSeparatedFromSource(source: config.source, target: config.target,
        lineage: config.archiveDestinations?[config.target],
        destinations: [config.target] + (config.secondaryTarget.map { [$0] } ?? [])
          + (config.archiveDestinations.map { Array($0.keys) } ?? [])) else {
      fail("Archive storage overlaps the source or backup destination folder. Choose separate backup and archive locations. No archive or retention changes were made.")
    }
  }
  // A durable verification hold survives worker relaunches and does not block Live.
  // Explicit Retry archive bypasses it once; only verified completion clears it.
  if (mode == "--refresh" || mode == "--weekly"),
     requestedMode != "--manual", !workerArguments.contains("--manual-retry") {
    do {
      let url = runtimeControlURL(for: activeConfigURL)
      let control = try RuntimeControlStore.read(from: url).map { try JSONDecoder().decode(ScheduleRuntimeControl.self, from: $0) } ?? .active
      let root = BackupPaths.archiveWriteRoot(target: config.target, lineage: config.archiveDestinations?[config.target])
      if control.archiveVerificationWait?.matches(source: config.source, target: config.target,
          storagePath: root.path, keyID: config.archiveSecurityKeyID) == true { exit(75) }
    } catch { exit(75) }
  }
  do { try prepareLockDirectory() }
  catch { fail("Could not prepare the backup lock directory: \(error.localizedDescription)") }
  let isManualInvocation = requestedMode == "--manual" || workerArguments.contains("--manual-retry")
  guard !workerArguments.contains("--manual-retry") || mode == "--refresh" || mode == "--weekly" else {
    fail("Manual archival retry requires the archival operation.")
  }
  if !isManualInvocation && mode != "--live" {
    let now = Date()
    if mode != "--live-batch", let startDate = config.dailyStartDate, now < startDate {
      emitOutput("\(activeOperationName) did not start because its start date has not arrived.")
      return
    }
    if let stopDate = config.dailyStopDate, now >= stopDate {
      recordAutomaticStopIfNeeded(for: config, at: now)
      emitOutput("\(activeOperationName) did not run because the plan's optional stop date has passed.")
      return
    }
  }
  // Disabled refresh is a no-op, before taking a lock or touching the destination.
  if (mode == "--refresh" || mode == "--weekly"), !config.archivesEnabled {
    if isManualInvocation { fail("Archival is disabled in this saved plan.") }
      emitOutput("\(activeOperationName) is disabled.")
    return
  }
  if mode == "--live" {
    guard config.isLive else { fail("Elephanto Live requires a Live sync-mode configuration.") }
    LiveSourceMonitor(source: config.source, activeConfigURL: activeConfigURL).run()
    return
  }

  do {
    let holds = try ProtectedFolderAccessStore.read(
      at: ProtectedFolderAccessStore.url(globalControlURL: globalControlURL))
      .filter { block in [config.source, config.target].contains(where: block.contains) }
    if !holds.isEmpty {
      // Live's monitor already throttles attempts. Finite Snapshot/archive jobs
      // only reach here at their scheduled time or an explicit manual run.
      // Require real enumeration, retaining the incident through all later
      // write/checksum/safety checks. A successful transfer releases it below.
      for path in [config.source, config.target] {
        _ = try FileManager.default.contentsOfDirectory(atPath: path)
      }
      accessHoldsBeforeAttempt = holds
    }
  } catch { exit(75) }

  if !isManualInvocation {
    for (path, kind, title) in [
      (config.source, ElephantoActivityEvent.Kind.sourceUnavailable, "Source Folder Unavailable"),
      (config.target, .destinationUnavailable, "Destination Folder Unavailable")
    ] {
      guard BackupSafety.savedVolumeIsMounted(for: path) else {
        _ = recordFolderAvailabilityIfNeeded(kind: kind, title: title,
          detail: "The saved folder is unavailable. Waiting for its drive or folder to return.\nFolder: " + path)
        if (mode == "--refresh" || mode == "--weekly"),
           ProcessInfo.processInfo.environment["ELEPHANTO_MANAGED_CHILD"] == "1" { exit(75) }
        return
      }
    }
    let archive = mode == "--refresh" || mode == "--weekly"
    guard !waitingForCapacity(config, control: loadRuntimeControl(from: runtimeControlURL(for: activeConfigURL)),
                              archive: archive) else {
      if archive && ProcessInfo.processInfo.environment["ELEPHANTO_MANAGED_CHILD"] == "1" { exit(75) }
      return
    }
  }

  // Step 3: Lock before consuming Skip Next Run so overlapping agents cannot consume it twice.
  lockURL = lockDirectory.appendingPathComponent("com.elephanto.worker.\(destinationIdentity(config.target)).lock")
  do {
    if config.isLive, mode == "--refresh" || mode == "--weekly" {
      try acquireArchiveTurn()
    } else if mode == "--live-batch" {
      let priority = try openArchivePriorityGuard()
      defer { close(priority) }
      guard flock(priority, LOCK_SH | LOCK_NB) == 0 else {
        throw POSIXError(errno == EWOULDBLOCK ? .EBUSY : .EACCES)
      }
      try acquireWorkerLock()
    } else { try acquireWorkerLock() }
  } catch {
    if mode == "--live-batch", (error as? POSIXError)?.code == .EBUSY {
      // Archival owns the same destination lock. The Live parent will retry this coalesced batch.
      FileHandle.standardError.write(Data("Elephanto Live is waiting for another backup operation.\n".utf8))
      exit(75)
    }
    if (error as? POSIXError)?.code == .EBUSY {
      fail("Another backup operation is running for this destination." + ((mode == "--refresh" || mode == "--weekly") ? " Archive retry could not obtain its turn." : ""), code: 75)
    }
    fail("Could not acquire the backup lock at \(lockURL.path): \(error.localizedDescription)", code: 1)
  }
  ownsWorkerLock = true
  defer { releaseWorkerLock() }
  technicalDiagnostic.stage = .accessPreflight
  publishManualProgress("checking")

  // A queued automatic archive can wait past the plan's optional stop date.
  // Recheck after obtaining its turn, before touching backup contents.
  if !isManualInvocation, let stopDate = config.dailyStopDate, Date() >= stopDate {
    recordAutomaticStopIfNeeded(for: config, at: Date())
    emitOutput("\(activeOperationName) did not run because the plan's optional stop date has passed.")
    return
  }

  // Manual Elephanto Now runs stay available while automatic jobs are paused or skipped.
  if !isManualInvocation {
    let controlURL = runtimeControlURL(for: activeConfigURL)
    var control = loadRuntimeControl(from: controlURL)
    let currentDate = Date()
    if control.isPaused, let pausedUntil = control.pausedUntil, pausedUntil <= currentDate {
      do {
        control = try updateRuntimeControl(at: controlURL) { latest in
          if latest.isPaused, let end = latest.pausedUntil, end <= currentDate {
            latest.isPaused = false
            latest.pausedUntil = nil
          }
        }
      } catch {
        fail("Could not resume the scheduled backup: \(error.localizedDescription)")
      }
      if !control.isPaused, let activityLogURL {
        _ = try? ElephantoActivityHistory.appendIfLatestRelatedKind(
          ElephantoActivityEvent(
            date: currentDate, kind: .scheduleAutoResumed,
            title: "\(activeOperationName) Resumed",
            detail: "The timed pause ended and \(activeOperationName) resumed."
          ),
          to: activityLogURL, context: activeConfigForAccess.map(ElephantoLogContext.init(config:)),
          relatedKinds: [.schedulePaused, .scheduleResumed,
                         .scheduleAutoResumed, .scheduleStopped]
        ) { $0 != .scheduleAutoResumed && $0 != .scheduleResumed }
      }
    }
    if control.isPaused {
      if let pausedUntil = control.pausedUntil {
        emitOutput("\(activeOperationName) is paused until \(pausedUntil).")
      } else {
        emitOutput("\(activeOperationName) is paused until the user resumes it.")
      }
      if (mode == "--refresh" || mode == "--weekly"), ProcessInfo.processInfo.environment["ELEPHANTO_MANAGED_CHILD"] == "1" {
        releaseWorkerLock(); exit(75)
      }
      return
    }
    // Live source batches are never skipped. For Live plans, Skip Next applies
    // only to the separately scheduled archival job.
    let skipAppliesToThisRun = !config.isLive || mode == "--refresh" || mode == "--weekly"
    if control.skipNextRun, skipAppliesToThisRun {
      do {
        control = try updateRuntimeControl(at: controlURL) { latest in latest.skipNextRun = false }
      } catch {
        fail("Could not consume Skip Next Run: \(error.localizedDescription)")
      }
      emitOutput(config.isArchiveOnly ? "Archive Only skipped once at the user's request." : config.isLive
        ? "Elephanto Live archival skipped once at the user's request; Live mirroring remains active."
        : "Elephanto Snapshot scheduled run skipped once at the user's request.")
      if let activityLogURL = activityLogURL ?? permissionActivityLogURL {
        try? ElephantoActivityHistory.append(
          ElephantoActivityEvent(
            date: currentDate, kind: .automaticRunSkipped,
            title: config.isArchiveOnly ? "Elephanto Archive Only Skipped" : config.isLive ? "Elephanto Live Archive Skipped" : "Elephanto Snapshot Run Skipped",
            detail: config.isLive
              ? "The pending Skip Next Archive request was applied. Elephanto Live continued mirroring."
              : "The pending Skip Next request was applied."),
          to: activityLogURL, context: activeConfigForAccess.map(ElephantoLogContext.init(config:)))
      }
      postNotification(config.isLive
        ? "The next scheduled archive was skipped. Elephanto Live is still mirroring."
        : "The next scheduled backup was skipped as requested.")
      return
    }
  }

  // Incomplete protection setup stops refresh before creation, deletion or retention.
  var archiveProtection: ArchiveKeyEnvelope?
  if (mode == "--refresh" || mode == "--weekly"), let keyID = config.archiveSecurityKeyID {
    do {
      let support = backupExclusionsURL.deletingLastPathComponent()
      // Manual invocations carry the same profile used by Preferences. Do not
      // select the installed profile merely because its exclusions were inherited.
      let settingsURL = argumentValue(after: "--archive-settings").map { URL(fileURLWithPath: $0) }
        ?? support.appendingPathComponent("archive-security.json")
      let settings = try ArchiveSecuritySettings.read(at: settingsURL)
      guard let envelope = settings.envelopes.first(where: { $0.id == keyID }) else {
        throw ArchiveSecurityError.protectionSetupRequired
      }
      guard envelope.encryptionPublicKey != nil else { throw ArchiveSecurityError.protectionSetupRequired }
      archiveProtection = envelope
    } catch { fail("Elephanto Secure: \(error.localizedDescription)", code: 79) }
  }
  for (path, endpoint) in [(config.source, FolderAccess.Endpoint.source), (config.target, .destination)] {
    if let denial = FolderAccess.denial(at: path, endpoint: endpoint) {
      stopForAccessDenial(denial)
    }
  }

  // Step 4: Both saved folders must still exist. Recreating a renamed destination
  // at its old path would hide a broken Elephanto plan and write to the wrong place.
  var sourceIsDirectory: ObjCBool = false
  let sourceIsAvailable = fm.fileExists(
    atPath: config.source, isDirectory: &sourceIsDirectory
  ) && sourceIsDirectory.boolValue
  guard sourceIsAvailable else {
    let reason = BackupFailureReason.missingFolder(path: config.source, endpoint: .source)
    let firstUnavailable = recordFolderAvailabilityIfNeeded(
      kind: .sourceUnavailable,
      title: "Source Folder Unavailable",
      detail: reason.title + ": " + reason.message + "\nFolder: " + config.source
    )
    fail(reason.title + ": " + reason.message + "\nFolder: " + config.source, recordActivity: false,
         notify: firstUnavailable)
  }
  if recordFolderAvailabilityIfNeeded(
    kind: .sourceRecovered,
    title: "Source Folder Recovered",
    detail: "The saved source folder became available again. \(activeOperationName) can continue."
  ) {
    postNotification("The source folder is available again. \(activeOperationName) can continue.")
  }
  var targetIsDirectory: ObjCBool = false
  let destinationIsAvailable = fm.fileExists(
    atPath: config.target, isDirectory: &targetIsDirectory
  ) && targetIsDirectory.boolValue
  guard destinationIsAvailable else {
    let reason = BackupFailureReason.missingFolder(path: config.target, endpoint: .destination)
    let firstUnavailable = recordFolderAvailabilityIfNeeded(
      kind: .destinationUnavailable,
      title: "Destination Folder Unavailable",
      detail: reason.title + ": " + reason.message + "\nFolder: " + config.target
    )
    fail(reason.title + ": " + reason.message + "\nFolder: " + config.target, recordActivity: false,
         notify: firstUnavailable)
  }
  if recordFolderAvailabilityIfNeeded(
    kind: .destinationRecovered,
    title: "Destination Folder Recovered",
    detail: "The saved destination folder became available again. Checking it before backup; the backup is not yet complete."
  ) {
    postNotification("Destination available again: \(config.target). Checking it before backup; the backup is not yet complete.")
  }
  let canonicalTarget = canonicalPath(config.target)
  // Bind this worker to the existing destination directory inode before launching rsync.
  // If Finder renames or moves that folder during a transfer, `./` continues to reference
  // the same folder and rsync cannot recreate a second directory at the obsolete saved path.
  guard fm.changeCurrentDirectoryPath(canonicalTarget) else {
    let firstUnavailable = recordFolderAvailabilityIfNeeded(
      kind: .destinationUnavailable,
      title: "Destination Folder Unavailable",
      detail: "The saved destination folder became unavailable before \(activeOperationName) could start. The old path was not recreated."
    )
    fail("Destination folder became unavailable before \(activeOperationName) could start.",
         recordActivity: false, notify: firstUnavailable)
  }
  let boundTarget = "./"
  // A quick disconnect/remount can restore the saved path while the child still
  // holds the previous volume inode. Never retry against that stale working folder.
  let boundIdentity = BackupFolderIdentity.read(boundTarget)
  func checkBoundDestination() {
    checkSavedDataProtection()
    if mode == "--refresh" || mode == "--weekly" {
      guard BackupPaths.archivesAreSeparatedFromSource(source: config.source, target: config.target,
          lineage: config.archiveDestinations?[config.target],
          destinations: [config.target] + (config.secondaryTarget.map { [$0] } ?? []) + (config.archiveDestinations.map { Array($0.keys) } ?? [])) else {
        fail("Archive storage now overlaps the source or backup destination folder. Archival stopped before further archive or retention changes.")
      }
    }
    guard let boundIdentity, BackupFolderIdentity.read(config.target) == boundIdentity,
          BackupFolderIdentity.read(boundTarget) == boundIdentity else {
      if let denial = FolderAccess.denial(at: config.target, endpoint: .destination) {
        stopForAccessDenial(denial)
      }
      let firstUnavailable = recordFolderAvailabilityIfNeeded(
        kind: .destinationUnavailable, title: "Destination Folder Unavailable",
        detail: "The destination disconnected or changed during the backup. This attempt stopped without creating a new destination."
          + (config.isLive ? " Elephanto Live will check the saved folder again before retrying." : " Check the saved folder before retrying.")
      )
      fail("This destination is missing or changed during backup.",
           code: 75, recordActivity: false, notify: firstUnavailable)
    }
  }

  checkBoundDestination()

  // Step 5: Shared flags preserve metadata, partial transfers, and apply global exclusions.
  let exclusionSettings = loadBackupExclusions()
  let common = ["-a", "--partial", "--exclude=.DS_Store", "--exclude=.tmp.driveupload"]
    + backupExclusionArguments(exclusionSettings, source: config.source)
  if FolderAccess.denial(at: boundTarget, endpoint: .destination, checkWrite: true) != nil {
    stopForAccessDenial(FolderAccess.Denial(path: config.target, endpoint: .destination))
  }

  let archiveSource = URL(fileURLWithPath: config.isArchiveOnly ? canonicalPath(config.source) : canonicalTarget)
  let sourceIdentity = config.isArchiveOnly ? BackupFolderIdentity.read(archiveSource.path) : nil
  func checkArchiveSource() {
    if config.isArchiveOnly, sourceIdentity == nil || BackupFolderIdentity.read(archiveSource.path) != sourceIdentity {
      fail("The source folder moved or changed during archival. No completed archive was published.")
    }
  }
  var archiveOnlyRequired: Int64?
  if config.isArchiveOnly {
    checkArchiveSource()
    let list = lockDirectory.appendingPathComponent("archive-selection-" + UUID().uuidString)
    archiveOnlyFileListURL = list
    do { archiveOnlyRequired = try writeArchiveOnlySelection(source: archiveSource, settings: exclusionSettings, to: list) }
    catch {
      if FolderAccess.isPermissionError(error) { stopForAccessDenial(FolderAccess.Denial(path: config.source, endpoint: .source)) }
      fail("Could not select source contents for archival: \(error.localizedDescription)", underlyingError: error)
    }
  }

  if mode == "--refresh" || mode == "--weekly" {
    checkBoundDestination()
    removeInterruptedArchiveStages(config: config)
  }

  // Compare the actual tar input with this destination's last verified restore
  // point. A Primary receipt never suppresses a Secondary archive. Snapshot and
  // Live safety archives protect the existing destination tree; Archive Only
  // archives the exclusion-filtered source directly.
  let archiveLineage = config.archiveDestinations?[config.target]
  let archiveContentRoot = BackupPaths.archiveWriteRoot(target: config.target, lineage: archiveLineage)
  let archiveProtectionIdentity: String
  do { archiveProtectionIdentity = try ArchiveContentIdentity.protectionIdentity(archiveProtection) }
  catch { fail("Elephanto Secure: The current protection settings could not be identified. No archive or retention changes were made.") }
  // A plan's archive root can contain retired generations of the same saved
  // path. Neither that path nor identical source bytes authorizes reusing a
  // retired generation's restore point. The volume UUID survives remounts;
  // the directory inode distinguishes a replacement even for legacy configs.
  let archiveDestinationFolder = BackupArchiveLineage.FolderIdentity.read(boundTarget)
  let archiveDestinationIdentity = archiveDestinationFolder.map {
    [$0.volume, String($0.inode)].joined(separator: ":")
  } ?? "unavailable-stable-folder-identity"
  let archiveContentContext = [canonicalPath(config.source), canonicalTarget,
    config.syncMode?.rawValue ?? "snapshot", archiveProtectionIdentity,
    archiveLineage?.identity ?? "legacy", archiveDestinationIdentity].joined(separator: "\u{0}")
  // A completed artifact may avoid a new allocation. Otherwise refuse
  // insufficient capacity before fingerprinting potentially huge input files.
  func requireNewArchiveCapacity() {
    do {
      // An empty first-run destination does not need a safety archive.
      if try config.isArchiveOnly || !fm.contentsOfDirectory(atPath: boundTarget).isEmpty {
        let required = try archiveOnlyRequired ?? BackupSafety.requiredArchiveCapacity(
          at: URL(fileURLWithPath: canonicalTarget), checkCancellation: stopIfManualCancelled)
        let archiveRoot = BackupPaths.archiveWriteRoot(target: config.target, lineage: config.archiveDestinations?[config.target])
        guard BackupPaths.archiveRootIsAvailable(archiveRoot, target: config.target, lineage: config.archiveDestinations?[config.target]) else {
          fail("The saved archive device is unavailable. Reconnect it before retrying.")
        }
        archiveCapacityRequirement = required
        archiveCapacityURL = archiveRoot
        ensureFreeSpace(at: archiveRoot, required: required, archive: true)
      }
    } catch {
      if FolderAccess.isPermissionError(error) {
        stopForAccessDenial(FolderAccess.Denial(path: config.target, endpoint: .destination))
      }
      fail("Could not measure the destination before archival: \(error.localizedDescription)", underlyingError: error)
    }
  }
  var archiveSnapshot: ArchiveContentIdentity.Snapshot?
  var archiveUnchanged = false
  var reusedArchive: URL?
  var reusedArchiveProof: ArchiveIntegrity.Verification?
  if mode == "--refresh" || mode == "--weekly" {
    do {
      let hasInput = try config.isArchiveOnly || !fm.contentsOfDirectory(atPath: boundTarget).isEmpty
      if hasInput {
        guard BackupPaths.archiveRootIsAvailable(archiveContentRoot, target: config.target, lineage: config.archiveDestinations?[config.target]),
              config.isArchiveOnly || BackupSafety.pathsAreSafelySeparated(source: archiveSource.path, target: archiveContentRoot.path) else {
          fail("The archive storage location is unavailable or overlaps the tree being archived. No archive or retention changes were made.")
        }
        let selected: [String]?
        if let list = archiveOnlyFileListURL {
          selected = try archiveSelectionPaths(source: archiveSource, list: list)
        } else { selected = nil }
        let refreshSelection: (() throws -> [String])? = config.isArchiveOnly ? {
          let verificationList = lockDirectory.appendingPathComponent("archive-selection-check-" + UUID().uuidString)
          defer { try? fm.removeItem(at: verificationList) }
          _ = try writeArchiveOnlySelection(source: archiveSource, settings: exclusionSettings, to: verificationList)
          return try archiveSelectionPaths(source: archiveSource, list: verificationList)
        } : nil
        if isManualInvocation || archiveDestinationFolder == nil
            || !ArchiveContentIdentity.hasReusableArchiveCandidate(root: archiveContentRoot, context: archiveContentContext) {
          requireNewArchiveCapacity()
        }
        technicalDiagnostic.stage = .archiveComparison
        archiveSnapshot = try ArchiveContentIdentity.capture(root: archiveSource, relativePaths: selected,
          refreshedSelection: refreshSelection,
          checkCancellation: stopIfManualCancelled)
        checkArchiveSource(); checkBoundDestination()
        // Filesystems without a stable volume UUID may still create archives,
        // but cannot establish a safely reusable destination-generation key.
        if archiveDestinationFolder != nil, !isManualInvocation, let snapshot = archiveSnapshot {
          let reused = try ArchiveContentIdentity.unchangedVerifiedArchive(snapshot, root: archiveContentRoot,
            context: archiveContentContext, checkCancellation: stopIfManualCancelled)
          reusedArchive = reused?.archive; reusedArchiveProof = reused?.verification
          archiveUnchanged = reusedArchive != nil
        }
      }
    } catch {
      if FolderAccess.isPermissionError(error) {
        stopForAccessDenial(FolderAccess.Denial(path: archiveSource.path,
          endpoint: config.isArchiveOnly ? .source : .destination))
      }
      fail("Could not establish stable archive contents. No archive or retention changes were made: \(error.localizedDescription)", underlyingError: error)
    }
  }

  // Verified unchanged content needs no additional archive allocation.
  if (mode == "--refresh" || mode == "--weekly") && !archiveUnchanged {
    requireNewArchiveCapacity()
  }

  // Read-only rsync preflight uses the same exclusions and reads file checksums.
  // Catch nested access denial before copying, deleting, or making/rotating archives.
  technicalDiagnostic.stage = .accessPreflight
  var preflight: (status: Int32, changed: Bool, errors: Data, transferBytes: Int64) = (1, false, Data(), 0)
  let liveExclusions = config.isLive && (mode == "--live-batch" || mode == "--manual")
    ? ["--exclude=*.sb-????????-??????"] : []
  if config.isArchiveOnly { preflight = (0, false, Data(), 0) }
  for attempt in 0..<(config.isArchiveOnly ? 0 : 3) {
    stopIfManualCancelled()
    checkBoundDestination()
    do {
      preflight = try runLiveRsync(common + liveExclusions + ["--dry-run", "--checksum", withSlash(config.source), boundTarget])
    } catch { checkBoundDestination(); fail("Could not check folder access before backup: \(error.localizedDescription)") }
    let errors = String(decoding: preflight.errors, as: UTF8.self)
    checkBoundDestination()
    if FolderAccess.containsPermissionError(errors), !BackupFailureReason.containsStorageError(errors) {
      let endpoint: FolderAccess.Endpoint = FolderAccess.endpoint(forRsyncDiagnostic: errors, source: config.source, target: config.target)
      stopForAccessDenial(FolderAccess.Denial(path: endpoint == .source ? config.source : config.target, endpoint: endpoint), diagnostics: errors)
    }
    if preflight.status == 0 { break }
    guard LiveRsyncRecoveryPolicy.shouldRetry(status: preflight.status, diagnostics: errors,
        source: config.source, attempt: attempt) else { break }
    Thread.sleep(forTimeInterval: 0.5)
  }
  guard preflight.status == 0 else {
    let diagnostics = String(decoding: preflight.errors, as: UTF8.self)
    if preflight.status == 75,
       BackupFailureReason.diagnostic(diagnostics, source: config.source, target: config.target).kind == .backupInProgress {
      fail("Schedule controls are being updated. Automatic work will retry after the update finishes.",
           code: 75, recordActivity: false, notify: false, diagnostics: diagnostics)
    }
    if let blocked = FolderAccess.interruptedRootAccess(status: preflight.status,
        diagnostics: String(decoding: preflight.errors, as: UTF8.self), source: config.source, target: config.target) {
      stopForAccessDenial(blocked, diagnostics: String(decoding: preflight.errors, as: UTF8.self))
    }
    emitDiagnosticError(preflight.errors)
    fail(FolderAccess.preflightFailureMessage(status: preflight.status,
        diagnostics: String(decoding: preflight.errors, as: UTF8.self)),
        diagnostics: String(decoding: preflight.errors, as: UTF8.self))
  }
  if mode == "--refresh" || mode == "--weekly" {
    // Step 6A: Refresh first creates a safety archive, then mirrors deletions.
    // Preflight runs against the bound inode, but tar uses the saved pathname.
    // A moved/replaced pathname must never turn an enumeration error into an
    // empty first-run destination and allow an unarchived destructive mirror.
    func requireUnchangedArchiveDestination() {
      checkBoundDestination()
      var bound = stat()
      var saved = stat()
      guard stat(boundTarget, &bound) == 0, stat(canonicalTarget, &saved) == 0,
            (saved.st_mode & S_IFMT) == S_IFDIR,
            saved.st_dev == bound.st_dev, saved.st_ino == bound.st_ino else {
        fail("Destination folder moved or changed during archival. Backup refresh stopped before deleting files. Choose the destination again, then retry.")
      }
    }
    requireUnchangedArchiveDestination()
    // Only a successful read-only preflight may create a new archive root or
    // replace an attempt receipt. Failed validation preserves prior state.
    if archiveSnapshot != nil && !archiveUnchanged {
      do {
        guard BackupPaths.archiveRootIsAvailable(archiveContentRoot, target: config.target, lineage: archiveLineage) else {
          fail("The saved archive device is unavailable. No archive state was changed.")
        }
        try ArchiveQATrashIsolation.validateWorkerWritePaths(archiveContentRoot)
        try fm.createDirectory(at: archiveContentRoot, withIntermediateDirectories: true)
        requireUnchangedArchiveDestination()
        try ArchiveQATrashIsolation.validateWorkerWritePaths(archiveContentRoot)
        try ArchiveContentIdentity.beginAttempt(root: archiveContentRoot, context: archiveContentContext)
      } catch {
        if FolderAccess.isPermissionError(error) {
          stopForAccessDenial(FolderAccess.Denial(path: archiveContentRoot.path, endpoint: .destination))
        }
        fail("Could not establish archive state after preflight: \(error.localizedDescription)", underlyingError: error)
      }
    }
    let targetURL = archiveSource
    let parent = targetURL.deletingLastPathComponent()
    // Rename an owned legacy folder in place. Moving within this archive root
    // does not unpack or duplicate its potentially large contents.
    let legacyDir = BackupPaths.legacyArchiveDirectory(target: config.target)
    if let legacyValues = try? legacyDir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
       legacyValues.isDirectory == true, legacyValues.isSymbolicLink != true,
       let oldItems = try? fm.contentsOfDirectory(at: legacyDir,
        includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
       !oldItems.isEmpty,
       oldItems.allSatisfy({ item in
         guard item.lastPathComponent.hasPrefix("Elephanto_"), item.lastPathComponent.hasSuffix(".tar.gz"),
               let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
         return values.isRegularFile == true && values.isSymbolicLink != true
       }),
       let newest = oldItems.compactMap({ try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }).max() {
      let renamed = BackupPaths.datedArchiveDirectory(target: config.target,
        source: config.source, date: newest, lineage: config.archiveDestinations?[config.target])
      if config.archiveDestinations?[config.target] == nil, !fm.fileExists(atPath: renamed.path) {
        do {
          try ArchiveQATrashIsolation.validateWorkerWritePaths(legacyDir, renamed)
          try fm.moveItem(at: legacyDir, to: renamed)
        }
        catch { emitOutput("Older archives remain in their original folder: \(error.localizedDescription)") }
      }
    }
    // New archives use a source/date folder, with a short identity suffix for plan isolation.
    if let expected = config.archiveDestinations?[config.target]?.folder,
       BackupArchiveLineage.FolderIdentity.read(config.target) != expected {
      fail("The destination folder identity changed. Modify the Elephanto Plan to select this replacement before archiving.")
    }
    var createdArchive: URL?
    var preparedArchiveSuccess: ArchiveContentIdentity.PreparedSuccess?
    let archiveDate = Date()
    let archiveDir = BackupPaths.datedArchiveDirectory(target: config.target,
      source: config.source, date: archiveDate, lineage: config.archiveDestinations?[config.target])

    // Only a successfully enumerated empty destination can skip its archive.
    let contents: [String]
    do { contents = try fm.contentsOfDirectory(atPath: boundTarget) }
    catch {
      if FolderAccess.isPermissionError(error) {
        stopForAccessDenial(FolderAccess.Denial(path: config.target, endpoint: .destination))
      }
      fail("Could not read the destination before archival: \(error.localizedDescription)")
    }
    if (config.isArchiveOnly || !contents.isEmpty) && !archiveUnchanged {
      requireUnchangedArchiveDestination()
      checkArchiveSource()
      guard BackupPaths.archiveRootIsAvailable(archiveDir, target: config.target, lineage: config.archiveDestinations?[config.target]) else {
        fail("The archive location is unavailable on the destination device. No archive was written to another device.")
      }
      do {
        try ArchiveQATrashIsolation.validateWorkerWritePaths(archiveDir)
        try fm.createDirectory(at: archiveDir, withIntermediateDirectories: true)
      } catch {
        fail("Could not create the archive folder: \(error.localizedDescription)", underlyingError: error)
      }
      let required: Int64
      do {
        required = try archiveOnlyRequired ?? BackupSafety.requiredArchiveCapacity(at: targetURL, checkCancellation: stopIfManualCancelled)
      } catch { fail("Could not measure the destination before archival: \(error.localizedDescription)", underlyingError: error) }
      archiveCapacityRequirement = required
      archiveCapacityURL = archiveDir
      ensureFreeSpace(at: archiveDir, required: required, archive: true)
      let plainName = BackupPaths.archiveFileName(source: config.source,
        frequency: config.archiveFrequency ?? "weekly", date: archiveDate)
      let name = archiveProtection == nil ? plainName : plainName.replacingOccurrences(of: ".tar.gz", with: ".elephanto")
      let final = archiveDir.appendingPathComponent(name)
      let temporary: URL
      do { temporary = try prepareArchiveStage(parent: archiveDir, fileName: ".\(name).incomplete", config: config) }
      catch { fail("Could not prepare private archive staging: \(error.localizedDescription)", underlyingError: error) }
      // Rename the incomplete file only after tar succeeds, avoiding partial archives.
      requireUnchangedArchiveDestination()
      let tarStatus: Int32
      let created: ArchiveIntegrity.CreatedArchive
      var produced: ArchiveIntegrity.PayloadProof?
      do { created = try ArchiveIntegrity.CreatedArchive(at: temporary) }
      catch { fail("Could not create the private archive output: " + error.localizedDescription, underlyingError: error) }
      technicalDiagnostic.stage = .archiveCreation
      publishManualProgress("archiving")
      if let envelope = archiveProtection {
        do {
          let result = try createEncryptedArchive(created, parent: parent,
            folder: targetURL.lastPathComponent, envelope: envelope, fileList: archiveOnlyFileListURL)
          tarStatus = result.status; produced = result.proof
        } catch {
          try? fm.removeItem(at: temporary)
          persistArchiveVerificationWait(config, reason: error.localizedDescription)
          fail("Encrypted safety archive could not be completed: \(error.localizedDescription)", underlyingError: error)
        }
      } else {
        tarStatus = runProcess("/usr/bin/tar",
          ["-czf", "-", "-C", parent.path] + (archiveOnlyFileListURL.map {
            ["--no-recursion", "--null", "-T", $0.path]
          } ?? ["--", "./" + targetURL.lastPathComponent]), archiveOutput: created.output)
      }
      guard tarStatus == 0 else {
        try? fm.removeItem(at: temporary)
        if tarStatus == 77 {
          // runProcess already records the access incident and its notification.
          // Preserve this failed run in the structured journal before exiting,
          // without reporting that same permission transition a second time.
          technicalDiagnostic.cause = .permission
          technicalDiagnostic.processExitCode = 77
          recordSyncHistory(status: .failed,
            summary: "Archive creation failed because folder access was denied."
              + (latestToolFailureDiagnostic.isEmpty ? "" : "\n" + latestToolFailureDiagnostic))
          releaseWorkerLock(); exit(77)
        }
        fail("Archive creation failed.", diagnostics: latestToolFailureDiagnostic)
      }
      technicalDiagnostic.stage = .archiveVerification
      if archiveProtection == nil {
        do {
          produced = try created.verify(checkCancellation: stopIfManualCancelled) { input in
            guard runProcess("/usr/bin/tar", ["-tzf", "-"], discardOutput: true, standardInput: input) == 0 else {
              throw ArchiveSecurityError.invalidArchive
            }
          }
        } catch {
          try? fm.removeItem(at: temporary)
          persistArchiveVerificationWait(config, reason: "The new archive failed verification.")
          technicalDiagnostic.cause = .verificationFailed
          technicalDiagnostic.archiveSafety = .existingArchivesKept
          fail("The new archive failed verification. Existing archives were kept.")
        }
      }
      checkArchiveSource()
      checkBoundDestination()
      do { try archiveSnapshot?.requireSameContent(checkCancellation: stopIfManualCancelled) }
      catch {
        try? fm.removeItem(at: temporary)
        fail("Archive contents changed while they were being read. No completed archive was published; existing archives were kept.")
      }
      technicalDiagnostic.stage = .archivePublication
      do {
        guard let produced else { throw ArchiveSecurityError.invalidArchive }
        try ArchiveQATrashIsolation.validateWorkerWritePaths(temporary, final, archiveContentRoot)
        try ArchiveIntegrity.publishVerifiedArchive(from: temporary, to: final, produced: produced,
        checkCancellation: stopIfManualCancelled,
        diagnostic: { emitOutput("Archive integrity: " + $0) }, validateProof: { published, proof in
        guard let snapshot = archiveSnapshot else { throw ArchiveContentIdentity.Failure.invalidState }
        preparedArchiveSuccess = try ArchiveContentIdentity.prepareSuccess(snapshot, archive: published, root: archiveContentRoot,
          context: archiveContentContext, expected: proof, checkCancellation: stopIfManualCancelled)
      }) } catch {
        persistArchiveVerificationWait(config, reason: error.localizedDescription)
        fail("Archive verification or publication failed before backup refresh. Existing archives were kept. " + error.localizedDescription,
          underlyingError: error)
      }
      createdArchive = URL(fileURLWithPath: BackupSafety.canonicalPath(final.path))
    }

    // --delete makes a true mirror; the safety archive above protects removed files.
    requireUnchangedArchiveDestination()
    if archiveUnchanged, !config.isArchiveOnly {
      do { try archiveSnapshot?.requireSameContent(checkCancellation: stopIfManualCancelled) }
      catch {
        fail("The destination contents changed after the archive comparison. Safety refresh stopped before copying or deleting files; existing archives were kept.")
      }
    }
    technicalDiagnostic.stage = .transfer
    if !config.isArchiveOnly { publishManualProgress("refreshing") }
    let refreshResult: (status: Int32, changed: Bool, errors: Data, transferBytes: Int64)
    if config.isArchiveOnly { refreshResult = (0, false, Data(), 0) }
    else {
      do { refreshResult = try runLiveRsync(common + ["--delete", "--checksum", withSlash(config.source), boundTarget], validateDestination: checkBoundDestination) }
      catch { checkBoundDestination(); fail("Backup refresh could not run rsync: \(error.localizedDescription)") }
    }
    checkBoundDestination()
    guard refreshResult.status == 0 else {
      let errors = String(decoding: refreshResult.errors, as: UTF8.self)
      if FolderAccess.containsPermissionError(errors), !BackupFailureReason.containsStorageError(errors) {
        let endpoint = FolderAccess.endpoint(forRsyncDiagnostic: errors, source: config.source, target: config.target)
        stopForAccessDenial(FolderAccess.Denial(path: endpoint == .source ? config.source : config.target, endpoint: endpoint), diagnostics: errors)
      }
      fail("Backup refresh failed with rsync status \(refreshResult.status).", diagnostics: errors)
    }

    // Keep the exact newly created or verified unchanged restore point, including
    // after a clock change. Legacy authentication may make older files eligible
    // for retention; that alone must not allocate a duplicate archive.
    technicalDiagnostic.stage = .retention
    let retentionAnchor = (createdArchive ?? reusedArchive).map {
      URL(fileURLWithPath: BackupSafety.canonicalPath($0.path))
    }
    let archives = BackupPaths.archiveDirectories(target: config.target, lineage: config.archiveDestinations?[config.target])
      .flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
      .filter { item in
        guard ArchiveCrypto.isArchive(item) else { return false }
        var info = stat()
        return lstat(item.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
      }
      // Foundation can spell the same folder as /tmp or /private/tmp and retain
      // different URL directory hints. Compare one canonical URL representation.
      .map { URL(fileURLWithPath: BackupSafety.canonicalPath($0.path)) }
      .sorted {
        if $0 == retentionAnchor && $1 != retentionAnchor { return true }
        if $1 == retentionAnchor && $0 != retentionAnchor { return false }
        let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        return a > b
      }
    let retentionLimit = (config.archiveFrequency ?? "weekly") == "monthly" ? 2 : 8
    let retainedArchiveCount = min(max(1, config.archiveRetention), retentionLimit)
    var expiredArchivesRemoved = 0
    var unverifiedArchivesKept = 0
    if let retentionAnchor, createdArchive != nil || archives.count > retainedArchiveCount {
      guard archives.contains(retentionAnchor),
            let anchorProof = preparedArchiveSuccess?.verification ?? reusedArchiveProof,
            anchorProof.matches(at: retentionAnchor, checkCancellation: stopIfManualCancelled) else {
        fail("The verified archive became unavailable or changed. Existing archives were kept.")
      }
      var verifiedCount = 0
      var unverifiedCount = 0
      var verifiedIdentities = Set<String>()
      for old in archives {
        stopIfManualCancelled()
        let retentionRevision = ArchiveIntegrity.retentionRevision(at: old)
        guard let verified = ArchiveIntegrity.verifiedArchive(at: old, checkCancellation: stopIfManualCancelled,
          verifyLegacyPlain: { runProcess("/usr/bin/tar", ["-tzf", old.path], discardOutput: true, reportFailure: false) == 0 }) else {
          if old == retentionAnchor { fail("The retained archive changed after verification. Existing archives were kept.") }
          unverifiedCount += 1
          checkBoundDestination()
          ArchiveIntegrity.recordRetentionRejection(at: old, revision: retentionRevision)
          continue
        }
        let physicalIdentity = verified.stamp.physicalIdentity
        checkBoundDestination()
        ArchiveIntegrity.clearRetentionRejection(at: old)
        guard verifiedIdentities.insert(physicalIdentity).inserted else {
          // Extra names do not create extra recovery points or consume slots.
          // Preserve those names rather than deleting an unreviewed alias.
          continue
        }
        verifiedCount += 1
        guard verifiedCount > retainedArchiveCount else { continue }
        checkBoundDestination()
        guard anchorProof.matches(at: retentionAnchor, checkCancellation: stopIfManualCancelled) else {
          fail("The retained archive changed before cleanup. Remaining archives were kept.")
        }
        // The bytes and identity verified above must still be the expired file.
        // Changed/unknown files are preserved rather than consuming healthy slots.
        guard verified.matches(at: old, checkCancellation: stopIfManualCancelled) else { continue }
        do {
          try ArchiveIntegrity.moveExpiredArchiveToTrash(old, verification: verified,
            checkCancellation: stopIfManualCancelled)
        } catch {
          fail("Backup succeeded, but an expired archive could not be moved completely to Trash. No permanent deletion was attempted. " + error.localizedDescription,
            underlyingError: error)
        }
        expiredArchivesRemoved += 1
      }
      if unverifiedCount > 0 {
        unverifiedArchivesKept = unverifiedCount
        emitOutput("Kept \(unverifiedCount) older archive(s) whose integrity could not be verified. They do not count toward verified retention and may use additional storage.")
      }
      guard anchorProof.matches(at: retentionAnchor, checkCancellation: stopIfManualCancelled) else {
        fail("The retained archive changed during cleanup. Remaining archives were kept.")
      }
      if createdArchive != nil {
        technicalDiagnostic.stage = .receipt
        // Keep a new attempt pending through mirror and retention failures. An
        // already completed unchanged baseline needs no replacement receipt.
        do {
          checkBoundDestination()
          guard let preparedArchiveSuccess else { throw ArchiveContentIdentity.Failure.invalidState }
          try ArchiveQATrashIsolation.validateWorkerWritePaths(archiveContentRoot)
          try ArchiveContentIdentity.commit(preparedArchiveSuccess, checkCancellation: stopIfManualCancelled)
        } catch {
          persistArchiveVerificationWait(config, reason: error.localizedDescription)
          fail("The verified archive was kept, but its completed source-content receipt could not be saved. Automatic archival is on hold; review the error and choose Retry archive. " + error.localizedDescription)
        }
      }
    }
    // Also recover empty dated containers left by older worker versions. A
    // verified current restore point is required, even on an unchanged run.
    if let retentionAnchor,
       let anchorProof = preparedArchiveSuccess?.verification ?? reusedArchiveProof,
       anchorProof.matches(at: retentionAnchor, checkCancellation: stopIfManualCancelled) {
      checkBoundDestination()
      let removed = BackupPaths.removeEmptyDatedArchiveDirectories(target: config.target,
        lineage: config.archiveDestinations?[config.target], mayRemove: { directory in
          do { try ArchiveQATrashIsolation.validateWorkerWritePaths(directory); return true }
          catch { return false }
        }, checkCancellation: stopIfManualCancelled)
      if removed > 0 { emitOutput("Removed \(removed) empty dated archive \(removed == 1 ? "folder" : "folders").") }
    }
    reportAccessRestored(config)
    let completedAt = Date()
    let modeName = config.modeName
    let archiveSummary = archiveUnchanged
      ? "The existing archive is verified and unchanged. " + (expiredArchivesRemoved == 0
        ? "No new archive was needed."
        : "No new archive was created. Moved \(expiredArchivesRemoved) expired \(expiredArchivesRemoved == 1 ? "archive" : "archives") to Trash under the saved retention limit.")
      : createdArchive != nil ? "A new archive was created and verified."
        : "No prior destination contents needed a safety archive. No archive was created or rotated."
    // A warning describes the actual completed archival operation without
    // changing its success/unchanged outcome. Keep it off the separate Live
    // safety-refresh result and never publish it before final verification.
    var archiveDiagnostic = technicalDiagnostic
    if unverifiedArchivesKept > 0 {
      archiveDiagnostic.notice = .unverifiedArchivesKept
      archiveDiagnostic.unverifiedArchiveCount = unverifiedArchivesKept
    }
    emitOutput(archiveUnchanged ? "\(modeName) archival unchanged at \(completedAt). " + archiveSummary
      : createdArchive != nil ? "\(modeName) archival completed at \(completedAt)."
        : "\(modeName) safety archive not needed at \(completedAt). " + archiveSummary)
    recordSyncHistory(status: createdArchive == nil ? .skipped : .succeeded,
      summary: archiveSummary, mode: .archive,
      files: createdArchive.map { archive in
        [SyncHistoryFile(path: archive.lastPathComponent,
          // Publication already captured the verified artifact's byte length.
          // A second path-based metadata read must not lose that measurement.
          sizeBytes: preparedArchiveSuccess.map { $0.verification.stamp.size },
          status: .succeeded, detail: "Verified archive file")]
      } ?? [], skipReason: createdArchive == nil ? (archiveUnchanged ? .unchangedArchive : .noSafetyArchiveNeeded) : nil,
      diagnostic: archiveDiagnostic, at: completedAt)
    // Safety refresh can still copy/delete files after reusing an unchanged
    // archive. Preserve that distinct operation's actual file evidence.
    if !config.isArchiveOnly {
      syncHistoryRecorded = false
      recordSyncHistory(status: .succeeded, summary: "The destination safety refresh completed.",
        mode: config.isLive ? .live : .snapshot, includeFiles: true, at: completedAt)
    }
    publishSyncResult(changed: refreshResult.changed, completedAt: completedAt,
      archiveOutcome: createdArchive != nil ? .created : archiveUnchanged ? .unchanged : .notNeeded)
    // Scheduled archives own their completion event. Manual archive retries
    // use the permission-only log and the controller records their completion.
    // Falling back here would count one retry as two successful archives.
    if let activityLogURL {
      let archiveActivityDetail = config.isArchiveOnly || createdArchive == nil ? archiveSummary
        : ElephantoSyncResult.completionDetail(archiveSummary, changed: refreshResult.changed)
          + (config.isLive ? SyncHistoryStore.liveTimelineDetail(files: successfulSyncFiles) : "")
      try? ElephantoActivityHistory.append(
        ElephantoActivityEvent(
          date: completedAt, kind: archiveUnchanged ? .archiveUnchanged : createdArchive != nil ? .backupRefreshSucceeded : .archiveNotNeeded,
          title: archiveUnchanged ? "Archive check complete"
            : createdArchive != nil ? "\(modeName) Archival Succeeded" : "\(modeName) Safety Archive Not Needed",
          detail: archiveActivityDetail, syncHistoryRunID: archiveHistoryRunID),
        to: activityLogURL, context: activeConfigForAccess.map(ElephantoLogContext.init(config:)))
      if createdArchive == nil, !config.isArchiveOnly {
        try? ElephantoActivityHistory.append(ElephantoActivityEvent(
          date: completedAt, kind: .dailySyncSucceeded,
          title: "\(modeName) Safety Refresh Succeeded",
          detail: (refreshResult.changed ? config.isLive ? "Live changes were mirrored successfully." : ElephantoSyncResult.changedDetail
            : ElephantoSyncResult.unchangedDetail)
            + (config.isLive ? SyncHistoryStore.liveTimelineDetail(files: successfulSyncFiles) : ""),
          syncHistoryRunID: copyHistoryRunID),
          to: activityLogURL, context: activeConfigForAccess.map(ElephantoLogContext.init(config:)))
      }
    }
    if createdArchive != nil { postNotification("\(modeName) archival completed successfully.") }
    else if !config.isArchiveOnly, refreshResult.changed { postNotification("\(modeName) safety refresh completed successfully.") }
  } else if mode == "--live-batch" || (mode == "--manual" && config.isLive) {
    // Live is a one-way mirror. Excluded items remain protected by rsync filter semantics.
    // Charge for files that will actually transfer; deletion-only reconciliation
    // must still work on a nearly full destination. Do not credit pending deletions.
    let copyBytes = preflight.transferBytes
    let reserve: Int64 = copyBytes > 0 ? 1_048_576 : 0
    guard copyBytes <= Int64.max - reserve else { fail("The pending Live transfer is too large.") }
    syncCapacityRequirement = copyBytes + reserve
    ensureFreeSpace(at: URL(fileURLWithPath: config.target), required: copyBytes + reserve)
    // macOS safe-save staging names are not finished user documents. Keep this
    // pattern narrow: ordinary .tmp/.sb files and user-created hidden files still sync.
    let arguments = common + ["--exclude=*.sb-????????-??????", "--delete", "--checksum",
                              withSlash(config.source), boundTarget]
    technicalDiagnostic.stage = .transfer
    publishManualProgress("checking")
    var changed = false
    var result: (status: Int32, changed: Bool, errors: Data, transferBytes: Int64) = (1, false, Data(), 0)
    for attempt in 0..<3 {
      checkBoundDestination()
      do { result = try runLiveRsync(arguments, validateDestination: checkBoundDestination) }
      catch { checkBoundDestination(); fail("Elephanto Live could not run rsync: \(error.localizedDescription)") }
      changed = changed || result.changed
      checkBoundDestination()
      if result.status == 0 { break }
      // A file can disappear between enumeration and opening during atomic save.
      // Retry a bounded number of times; never turn a persistent partial transfer
      // or a permission error into a successful sync.
      guard LiveRsyncRecoveryPolicy.shouldRetry(status: result.status,
          diagnostics: String(decoding: result.errors, as: UTF8.self),
          source: config.source, attempt: attempt) else { break }
      Thread.sleep(forTimeInterval: 0.5)
    }
    guard result.status == 0 else {
      let errors = String(decoding: result.errors, as: UTF8.self)
      if FolderAccess.containsPermissionError(errors) {
        let endpoint: FolderAccess.Endpoint = FolderAccess.endpoint(forRsyncDiagnostic: errors, source: config.source, target: config.target)
        stopForAccessDenial(FolderAccess.Denial(path: endpoint == .source ? config.source : config.target, endpoint: endpoint), diagnostics: errors)
      }
      emitDiagnosticError(result.errors)
      fail("Elephanto Live failed with rsync status \(result.status).", diagnostics: errors)
    }
    reportAccessRestored(config)
    let completedAt = Date()
    guard changed else {
      // An outage may exist only in diagnostics. An unchanged successful sync
      // must clear that older backup failure too, but never clear an archive
      // failure merely because its drive returned. This runs after guarded rsync.
      let events = activityLogURL.map { ElephantoActivityHistory.load(from: $0) } ?? []
      let lastSuccess = events.filter {
        [.manualBackupSucceeded, .dailySyncSucceeded, .backupRefreshSucceeded].contains($0.kind)
      }.map(\.date).max()
      func unresolvedBackupFailure(date: Date, message: String) -> Bool {
        (lastSuccess.map { date > $0 } ?? true)
          && BackupFailureReason.operation(in: message) == .backup
          && BackupFailureReason.diagnostic(message, source: config.source, target: config.target).kind != .backupInProgress
      }
      let activityFailure = events.contains {
        $0.kind == .backupFailed && unresolvedBackupFailure(date: $0.date, message: $0.title)
      }
      let loggedFailure = diagnosticLogDirectory.map { directory in
        ["live-error.log", "daily-error.log", "manual-error.log"].contains { name in
          guard let record = ElephantoDiagnosticLog.recentRecord(
            at: URL(fileURLWithPath: directory).appendingPathComponent(name)) else { return false }
          return unresolvedBackupFailure(date: record.date, message: record.message)
        }
      } ?? false
      let recovering = activityFailure || loggedFailure || folderRecoveryRecorded
      recordSyncHistory(status: .succeeded,
        summary: recovering ? "Source and destination are in sync again. No file changes were needed."
          : "Source and destination match. No file changes were needed.",
        mode: .live, includeFiles: true, liveOutcome: recovering ? .recovery : .unchangedCheck, at: completedAt)
      publishSyncResult(changed: changed, completedAt: completedAt)
      if recovering || lastSuccess == nil, let activityLogURL = workerCompletionActivityLogURL {
        let recoveredAt = Date()
        emitOutput("Elephanto Live completed at \(recoveredAt).")
        try? ElephantoActivityHistory.append(ElephantoActivityEvent(
          date: recoveredAt, kind: .dailySyncSucceeded, title: recovering ? "Elephanto Live Recovered" : "Elephanto Live Verified",
          detail: recovering ? "Source and destination are in sync again. No file changes were needed."
            : "Source and destination match. No file changes were needed.", syncHistoryRunID: copyHistoryRunID),
          to: activityLogURL, context: activeConfigForAccess.map(ElephantoLogContext.init(config:)))
        postNotification(recovering ? "Elephanto Live recovered. Source and destination are in sync."
          : "Elephanto Live verified. Source and destination are in sync.")
      }
      return
    }
    recordSyncHistory(status: .succeeded, summary: "Live changes were mirrored successfully.",
      mode: .live, includeFiles: true, liveOutcome: .changes, at: completedAt)
    publishSyncResult(changed: changed, completedAt: completedAt)
    emitOutput("Elephanto Live completed at \(completedAt).")
    if let activityLogURL = workerCompletionActivityLogURL {
      try? ElephantoActivityHistory.append(
        ElephantoActivityEvent(
          date: completedAt, kind: .dailySyncSucceeded,
          title: "Elephanto Live Succeeded", detail: "Live changes were mirrored successfully."
            + SyncHistoryStore.liveTimelineDetail(files: successfulSyncFiles), syncHistoryRunID: copyHistoryRunID),
        to: activityLogURL, context: activeConfigForAccess.map(ElephantoLogContext.init(config:)))
    }
    postNotification("Elephanto Live mirrored the latest changes.")
  } else {
    // Step 5B: Daily mode is additive and never deletes destination files.
    technicalDiagnostic.stage = .transfer
    publishManualProgress("checking")
    ensureFreeSpace(at: URL(fileURLWithPath: config.target), required: 100_000_000)
    let result: (status: Int32, changed: Bool, errors: Data, transferBytes: Int64)
    do { result = try runLiveRsync(common + [withSlash(config.source), boundTarget], validateDestination: checkBoundDestination) }
    catch { fail("Elephanto Snapshot could not run rsync: \(error.localizedDescription)") }
    checkBoundDestination()
    guard result.status == 0 else {
      let errors = String(decoding: result.errors, as: UTF8.self)
      if FolderAccess.containsPermissionError(errors) {
        let endpoint = FolderAccess.endpoint(forRsyncDiagnostic: errors, source: config.source, target: config.target)
        stopForAccessDenial(FolderAccess.Denial(path: endpoint == .source ? config.source : config.target, endpoint: endpoint), diagnostics: errors)
      }
      fail("Elephanto Snapshot failed with rsync status \(result.status).", diagnostics: errors)
    }
    reportAccessRestored(config)
    let completedAt = Date()
    emitOutput("Elephanto Snapshot completed at \(completedAt).")
    recordSyncHistory(status: .succeeded,
      summary: result.changed ? "Snapshot files were copied successfully." : "Snapshot completed. No file changes were needed.",
      mode: .snapshot, includeFiles: true, at: completedAt)
    publishSyncResult(changed: result.changed, completedAt: completedAt)
    if let activityLogURL = workerCompletionActivityLogURL {
      try? ElephantoActivityHistory.append(
        ElephantoActivityEvent(
          date: completedAt, kind: .dailySyncSucceeded,
          title: "Elephanto Snapshot Succeeded",
          detail: result.changed ? ElephantoSyncResult.changedDetail : ElephantoSyncResult.unchangedDetail,
          syncHistoryRunID: copyHistoryRunID),
        to: activityLogURL, context: activeConfigForAccess.map(ElephantoLogContext.init(config:)))
    }
    postNotification("Elephanto Snapshot completed successfully.")
  }
}

/// Encrypt tar's stdout directly: no plaintext safety archive is written to disk.
/// Closing the pipe on failure lets tar exit; the guardian retains its lock until reaping it.
func createEncryptedArchive(_ created: ArchiveIntegrity.CreatedArchive, parent: URL, folder: String,
                            envelope: ArchiveKeyEnvelope, fileList: URL? = nil) throws -> (status: Int32, proof: ArchiveIntegrity.PayloadProof?) {
  let output = created.output
  let task = Process()
  task.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
  task.arguments = ["-czf", "-", "-C", parent.path] + (fileList.map {
    ["--no-recursion", "--null", "-T", $0.path]
  } ?? ["--", "./" + folder])
  inheritWorkerLock(task)
  let pipe = Pipe()
  task.standardOutput = pipe
  task.standardError = FileHandle.standardError
  try task.run()
  try? pipe.fileHandleForWriting.close()
  var observedGlobalPause = false
  do {
    let streamKey = try ArchiveCrypto.encryptAutomatically(input: pipe.fileHandleForReading, output: output,
      envelope: envelope, cancelled: {
        observedGlobalPause = observedGlobalPause || globalPauseRequested()
        return manualCancellationRequested() || observedGlobalPause
      })
    try? pipe.fileHandleForReading.close()
    task.waitUntilExit()
    stopIfTransferPaused(BackupProcessExitStatus.normalized(task))
    if observedGlobalPause { stopForGlobalPause() }
    guard task.terminationStatus == 0 else { return (task.terminationStatus, nil) }
    let proof = try created.verify(checkCancellation: stopIfManualCancelled) { input in
      try ArchiveCrypto.verifyProducedArchive(input, streamKey: streamKey)
    }
    return (0, proof)
  } catch {
    try? pipe.fileHandleForReading.close()
    task.waitUntilExit()
    stopIfTransferPaused(BackupProcessExitStatus.normalized(task))
    if observedGlobalPause { stopForGlobalPause() }
    throw error
  }
}
