import Foundation

// Persisted configuration, alert payloads, and backup state.

// MARK: - Persisted backup configuration

/// JSON-compatible settings shared by the SwiftUI app and ElephantoWorker.
/// Optional properties preserve compatibility with configuration files from older releases.
enum BackupSyncMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case live
    case snapshot
    case archiveOnly

    var id: String { rawValue }
    var title: String {
        switch self { case .live: "Live"; case .snapshot: "Snapshot"; case .archiveOnly: "Archive Only" }
    }
    var icon: String {
        switch self { case .live: "antenna.radiowaves.left.and.right"; case .snapshot: "camera"; case .archiveOnly: "archivebox.fill" }
    }
    var lastSyncTitle: String { self == .archiveOnly ? "Last archive" : self == .live ? "Last Live Sync" : "Last Snapshot Sync" }
    var description: String {
        switch self {
        case .live:
            return "Mirrors continuously between Source and your Destination Folders."
        case .snapshot:
            return "Runs on a schedule and keeps a history you can restore from."
        case .archiveOnly:
            return "Creates scheduled archives of Source. No Live mirroring or Snapshot copies; existing destination files stay unchanged."
        }
    }
}

struct BackupConfig: Codable, Equatable, Sendable {
    var source: String
    var target: String
    /// Optional second destination for the same source. Each destination runs and records state independently.
    var secondaryTarget: String? = nil
    var dailyHour: Int
    var dailyMinute: Int
    var weeklyWeekday: Int
    var weeklyHour: Int
    var weeklyMinute: Int
    var archiveRetention: Int
    var refreshEnabled: Bool?
    var archiveFrequency: String?
    var monthlyDay: Int?
    var notificationsEnabled: Bool?
    /// When enabled, finite scheduled operations wait until the Mac is using external power.
    var requiresACPower: Bool? = nil
    var dailyStartDate: Date?
    var dailyStopDate: Date?
    var useDefaultDestination: Bool?
    var customDestination: String?
    /// Missing on configurations created before Live was introduced.
    var syncMode: BackupSyncMode? = nil
    /// References the Preferences key envelope; nil preserves unencrypted legacy archives.
    var archiveSecurityKeyID: String? = nil
    var archiveDestinations: [String: BackupArchiveLineage]? = nil
    /// Calendar-day cadence for the Days archive cycle; absent legacy values mean one day.
    var archiveEveryDays: Int? = nil
    /// Future archive storage; existing lineage locations remain discoverable.
    var archiveStorageFolder: String? = nil
    /// Per-destination overrides; absent entries preserve the legacy shared folder.
    var archiveStorageFolders: [String: String]? = nil

    func customArchiveStorageFolder(for destination: String) -> String? {
        archiveStorageFolders?[destination] ?? archiveStorageFolder
    }

    var resolvedSyncMode: BackupSyncMode { syncMode ?? .snapshot }
    var isLive: Bool { resolvedSyncMode == .live }
    var isArchiveOnly: Bool { resolvedSyncMode == .archiveOnly }
    var archivesEnabled: Bool { isArchiveOnly || (refreshEnabled ?? true) }
    var hasSeparateArchivalJob: Bool { archivesEnabled && !isArchiveOnly }

    var destinationTargets: [String] {
        // Whitespace can be part of a Finder-selected folder's actual name.
        // Use trimming only to reject blank input, never to rewrite a path.
        let primary = target
        let hasPrimary = !primary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard let secondary = secondaryTarget,
              !secondary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              BackupSafety.canonicalPath(secondary) != BackupSafety.canonicalPath(primary) else {
            return hasPrimary ? [primary] : []
        }
        return hasPrimary ? [primary, secondary] : [secondary]
    }

    func configured(forDestination destination: String) -> BackupConfig {
        var copy = self
        copy.archiveStorageFolder = customArchiveStorageFolder(for: destination)
        copy.target = destination
        copy.secondaryTarget = nil
        copy.useDefaultDestination = false
        copy.customDestination = destination
        return copy
    }
}

/// Global exclusions applied to every manual and scheduled backup plan.
/// Defaults remain opt-in so upgrading cannot silently omit existing user data.
struct BackupExclusionSettings: Codable, Equatable {
    var selectedFolderPaths: [String]
    var fileExtensions: [String]
    var excludeHiddenFiles: Bool
    var excludeCacheFolders: Bool
    var maximumFileSizeBytes: Int64?

    static let disabled = BackupExclusionSettings(
        selectedFolderPaths: [],
        fileExtensions: [],
        excludeHiddenFiles: false,
        excludeCacheFolders: false,
        maximumFileSizeBytes: nil
    )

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

    static func normalizedFileExtension(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        guard !trimmed.isEmpty,
              trimmed.count <= 20,
              trimmed.unicodeScalars.allSatisfy({
                  CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
              }) else { return nil }
        return trimmed
    }
}

/// One independently installed backup plan shown in Schedule and Dashboard pickers.
struct InstalledSchedule: Identifiable, Equatable, Sendable {
    let id: String
    let config: BackupConfig
    let usesLegacyAgents: Bool
}

/// Per-plan controls read by the worker before every automatic run.
/// Keeping these outside BackupConfig lets an installed schedule react immediately.
struct ScheduleRuntimeControl: Codable, Equatable {
    var skipNextRun: Bool
    var isPaused: Bool
    var pausedUntil: Date?
    var permissionRetrySequence: Int
    var permissionDeniedSequence: Int?
    var syncCapacityWait: DestinationCapacityWait?
    var archiveCapacityWait: DestinationCapacityWait?
    var archiveVerificationWait: ArchiveVerificationWait?

    static let active = ScheduleRuntimeControl(
        skipNextRun: false,
        isPaused: false,
        pausedUntil: nil
    )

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

    func normalized(at date: Date) -> ScheduleRuntimeControl {
        guard isPaused, let pausedUntil, pausedUntil <= date else { return self }
        var resumed = self
        resumed.isPaused = false
        resumed.pausedUntil = nil
        return resumed
    }
}

enum SchedulePauseDurationUnit: String, CaseIterable, Identifiable {
    case days = "Days"
    case months = "Months"

    var id: String { rawValue }

    var maximumCount: Int { self == .days ? 365 : 24 }

    var calendarComponent: Calendar.Component { self == .days ? .day : .month }

    func title(for count: Int) -> String {
        let singular = self == .days ? "Day" : "Month"
        return count == 1 ? singular : "\(singular)s"
    }
}

/// A reusable in-app alert payload for completed actions and validation feedback.
enum ElephantoAlertTone {
    case success
    case failure
    case none
}

/// Display-only manual outcome facts captured after the worker returns. No
/// capacity probes or recovery decisions run while the dialog is rendered.
struct ManualBackupOutcomePresentation: Sendable {
    struct Destination: Sendable {
        let role: String
        let reason: BackupFailureReason
        let target: String
    }
    let destinations: [Destination]
    let completedCount: Int
    let attemptedCount: Int
    let archive: Bool
    let busy: Bool

    var heading: String {
        if busy { return "Backup is already running" }
        if completedCount > 0 { return "Some destinations need attention" }
        return archive ? "Archive couldn’t finish" : "Backup couldn’t finish"
    }
    var summary: String {
        if busy { return "Another operation is using the destination. Review its status before retrying." }
        if completedCount > 0 { return "\(completedCount) of \(attemptedCount) destinations completed. Review the remaining issues below." }
        if attemptedCount == 2 { return "Neither destination completed." }
        if attemptedCount > 2 { return "No destinations completed." }
        return archive ? "The archive operation did not complete." : "This destination did not complete."
    }
    var sharedNextStep: String? {
        guard let first = destinations.first?.reason.recovery, !first.isEmpty,
              destinations.allSatisfy({ $0.reason.recovery == first }) else { return nil }
        if destinations.count >= 2, destinations.allSatisfy({ Self.measuredCapacity(in: $0.reason) != nil }) {
            let operation = destinations.allSatisfy({ $0.reason.operation == .archive }) ? "archive" : "backup"
            return "Free up space on the affected destinations, or use Modify Elephanto to choose destinations with enough space. Then retry the " + operation + "."
        }
        return first
    }

    /// Recognize only the canonical worker sentence already retained by
    /// BackupFailureReason.diagnostic. Keep its formatted values verbatim;
    /// unmeasured or unfamiliar diagnostics retain the full original detail.
    static func measuredCapacity(in reason: BackupFailureReason) -> (required: String, available: String)? {
        let prefix = "Elephanto needs about ", middle = " but only "
        let suffix = " is available on this destination."
        guard reason.kind == .storage, reason.detail.hasPrefix(prefix), reason.detail.hasSuffix(suffix) else { return nil }
        let contents = String(reason.detail.dropFirst(prefix.count).dropLast(suffix.count))
        let values = contents.components(separatedBy: middle)
        guard values.count == 2, values.allSatisfy({ value in
            value.count <= 32 && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
        }) else { return nil }
        return (values[0], values[1])
    }
}

struct ExistingPlanAlertRecovery: Equatable {
    let scheduleID: String
    let sourcePath: String
    let destinationPaths: [String]
}

struct ElephantoAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var tone: ElephantoAlertTone = .failure
    var recovery: BackupRecoveryRequest? = nil
    var manualBackupOutcome: ManualBackupOutcomePresentation? = nil
    var accessCheck: FolderAccess.Denial? = nil
    var existingPlan: ExistingPlanAlertRecovery? = nil
    var dismissalTitle = "OK"
    // Visual outcome is separate from sound: scheduler removal stays silent.
    var completedSuccessfully = false
    var attentionRequired = false
    // Explicit visual state is independent of sound and completion success.
    var badge: ElephantoAlertBadge? = nil
    var drawsNativeSuccessBadge = true
    var hasSuccessfulOutcome: Bool { tone == .success || (tone == .none && completedSuccessfully) }
}

/// Persistent backup health shown by the Status card.
enum BackupSyncState: Equatable {
    case notScheduled
    case scheduled
    case active
    case paused
    case accessRequired
    case sourceUnavailable
    case destinationUnavailable
    case failed
    case recovering
    case backgroundStarting
    case backgroundUnavailable
    case stopped
}

/// Counts full archive copies without promising a compression ratio or free-space gain.
struct ArchiveStorageBudget {
    let mirrorCopies: Int
    let retainedArchives: Int
    let mode: BackupSyncMode
    init(mode: BackupSyncMode, retention: Int) {
        self.mode = mode
        mirrorCopies = mode == .archiveOnly ? 0 : 1
        retainedArchives = max(1, retention)
    }
    var retainedFullCopies: Int { mirrorCopies + retainedArchives }
    var peakFullCopies: Int { retainedFullCopies + 1 }
    var summary: String {
        let archives = "up to \(retainedArchives) full archive\(retainedArchives == 1 ? "" : "s")"
        let copies = mirrorCopies == 0 ? archives : archives + " alongside your Elephanto \(mode.title) backup"
        return "Storage: " + copies + ". Creating the next archive needs space for one more archive before the oldest is removed. Compression varies. The interval changes how often archives run, not how many are kept."
    }
}
