import Foundation
import CryptoKit
import Darwin
import IOKit.ps

/// Private job descriptions are not registered with macOS. Only the bundled
/// scheduler is a background service, regardless of the number of descriptions.
struct ManagedScheduleJob {
    static let serviceName = "com.elephanto.scheduler.plist"

    /// The editor uses Foundation weekdays (Sunday = 1); job descriptions use
    /// launchd weekdays (Sunday = 0). Keep creation and startup repair identical.
    static func archivalCalendarInterval(for config: BackupConfig, calendar: Calendar = .autoupdatingCurrent) -> [String: Int] {
        var interval = ["Hour": config.weeklyHour, "Minute": config.weeklyMinute]
        if config.archiveFrequency == "days" {
            let anchor = config.dailyStartDate?.timeIntervalSince1970 ?? 0
            interval["EveryDays"] = min(max(config.archiveEveryDays ?? 1, 1), 365)
            // Preserve the actual plan date, then interpret its calendar day in
            // the current time zone just as Starts and the calendar preview do.
            interval["AnchorTime"] = Int(min(max(anchor, -62135596800), 253402300799))
        } else if config.archiveFrequency == "monthly" {
            interval["Day"] = config.monthlyDay ?? 1
        } else {
            interval["Weekday"] = min(max(config.weeklyWeekday, 1), 7) - 1
        }
        return interval
    }
    let label: String
    let arguments: [String]
    let configURL: URL
    let outputURL: URL
    let errorURL: URL
    let interval: [String: Int]?
    let isLive: Bool
    let installedAt: Date

    private init(label: String, arguments: [String], configURL: URL,
                 outputURL: URL, errorURL: URL, interval: [String: Int]?,
                 isLive: Bool, installedAt: Date) {
        self.label = label
        self.arguments = arguments
        self.configURL = configURL
        self.outputURL = outputURL
        self.errorURL = errorURL
        self.interval = interval
        self.isLive = isLive
        self.installedAt = installedAt
    }

    static func owns(label: String) -> Bool {
        if ["com.elephanto.daily", "com.elephanto.refresh"].contains(label) { return true }
        let prefix = "com.elephanto.schedule."
        guard label.hasPrefix(prefix) else { return false }
        let components = label.dropFirst(prefix.count).split(separator: ".")
        return components.count == 2 && (UUID(uuidString: String(components[0])) != nil || components[0] == "legacy")
            && ["daily", "refresh"].contains(String(components[1]))
    }

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let label = plist["Label"] as? String, Self.owns(label: label),
              url.lastPathComponent == label + ".plist",
              let args = plist["ProgramArguments"] as? [String], args.count >= 4,
              ["--live", "--daily", "--refresh", "--archive"].contains(args[1]),
              let out = plist["StandardOutPath"] as? String, out.hasPrefix("/"),
              let err = plist["StandardErrorPath"] as? String, err.hasPrefix("/") else { return nil }
        // Never execute the executable stored in a description, or accept arbitrary flags.
        let flags = Array(args.dropFirst(2))
        guard flags.count.isMultiple(of: 2) else { return nil }
        var values: [String: String] = [:]
        for index in stride(from: 0, to: flags.count, by: 2) {
            let key = flags[index], value = flags[index + 1]
            guard ["--config", "--runtime-control", "--activity-log", "--exclusions"].contains(key),
                  values[key] == nil, value.hasPrefix("/") else { return nil }
            values[key] = value
        }
        guard let config = values["--config"] else { return nil }
        let live = args[1] == "--live"
        let interval = plist["StartCalendarInterval"] as? [String: Int]
        if !live {
            guard let interval, let hour = interval["Hour"], (0...23).contains(hour),
                  let minute = interval["Minute"], (0...59).contains(minute),
                  Set(interval.keys).isSubset(of: ["Hour", "Minute", "Weekday", "Day", "EveryDays", "AnchorTime"]),
                  interval["Day"].map({ (1...31).contains($0) }) ?? true,
                  interval["Weekday"].map({ (0...7).contains($0) }) ?? true,
                  !(interval["Day"] != nil && interval["Weekday"] != nil),
                  Self.validDayInterval(interval) else { return nil }
        }
        self.label = label
        arguments = Array(args.dropFirst())
        configURL = URL(fileURLWithPath: config)
        outputURL = URL(fileURLWithPath: out)
        errorURL = URL(fileURLWithPath: err)
        self.interval = interval
        isLive = live
        installedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
    }

    /// Revision/path repairs do not reset the scheduling cursor or restart Live.
    var fingerprint: String {
        let intervalText = (interval ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
        return SHA256.hash(data: Data((arguments.joined(separator: "\0") + intervalText).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    func destinationVariant(labelSuffix: String, configURL: URL, logDirectory: URL,
                            runtimeControlURL: URL) -> ManagedScheduleJob {
        var replaced = arguments
        if let index = replaced.firstIndex(of: "--config"), replaced.indices.contains(index + 1) {
            replaced[index + 1] = configURL.path
        }
        if let index = replaced.firstIndex(of: "--activity-log"), replaced.indices.contains(index + 1) {
            replaced[index + 1] = ElephantoActivityHistory.file(in: logDirectory).path
        }
        if let index = replaced.firstIndex(of: "--runtime-control"), replaced.indices.contains(index + 1) {
            replaced[index + 1] = runtimeControlURL.path
        }
        return ManagedScheduleJob(
            label: label + ".destination." + labelSuffix,
            arguments: replaced,
            configURL: configURL,
            outputURL: logDirectory.appendingPathComponent(outputURL.lastPathComponent),
            errorURL: logDirectory.appendingPathComponent(errorURL.lastPathComponent),
            interval: interval,
            isLive: isLive,
            installedAt: installedAt
        )
    }

    func nextRun(after date: Date, calendar: Calendar = .autoupdatingCurrent) -> Date? {
        guard let interval else { return nil }
        return Self.nextIntervalRun(after: date, interval: interval, calendar: calendar)
    }

    static func nextIntervalRun(after date: Date, interval: [String: Int], calendar: Calendar) -> Date? {
        if let days = interval["EveryDays"], let encoded = interval["AnchorTime"],
           let anchor = dayAnchor(encoded, calendar: calendar) {
            return nextDayIntervalRun(after: date, every: days, anchor: anchor,
                hour: interval["Hour"] ?? 0, minute: interval["Minute"] ?? 0, calendar: calendar)
        }
        var parts = DateComponents()
        parts.hour = interval["Hour"]
        parts.minute = interval["Minute"]
        parts.second = 0
        parts.day = interval["Day"]
        if let weekday = interval["Weekday"] { parts.weekday = (weekday % 7) + 1 }
        if let day = parts.day {
            return Self.nextMonthlyRun(after: date, day: day, hour: parts.hour ?? 0,
                                       minute: parts.minute ?? 0, calendar: calendar)
        }
        return calendar.nextDate(after: date, matching: parts, matchingPolicy: .nextTime,
                                 repeatedTimePolicy: .first)
    }

    private static func dayAnchor(_ value: Int, calendar: Calendar) -> Date? {
        guard (-62135596800...253402300799).contains(value) else { return nil }
        return calendar.startOfDay(for: Date(timeIntervalSince1970: Double(value)))
    }

    private static func validDayInterval(_ interval: [String: Int]) -> Bool {
        guard interval["EveryDays"] != nil || interval["AnchorTime"] != nil else { return true }
        guard let days = interval["EveryDays"], (1...365).contains(days),
              let anchor = interval["AnchorTime"], dayAnchor(anchor, calendar: .autoupdatingCurrent) != nil,
              interval["Day"] == nil, interval["Weekday"] == nil else { return false }
        return true
    }

    /// Calendar-day arithmetic keeps the selected local time across DST and
    /// preserves the original cadence after sleep, pause, or scheduler restart.
    static func nextDayIntervalRun(after date: Date, every days: Int, anchor: Date,
                                    hour: Int, minute: Int, calendar: Calendar) -> Date? {
        guard (1...365).contains(days), (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        let start = calendar.startOfDay(for: anchor)
        let elapsed = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: date)).day ?? 0
        let occurrence = max(0, elapsed / days)
        for index in occurrence...(occurrence + 1) {
            guard let day = calendar.date(byAdding: .day, value: index * days, to: start),
                  let candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day,
                    matchingPolicy: .nextTime, repeatedTimePolicy: .first),
                  calendar.isDate(candidate, inSameDayAs: day) else { return nil }
            if candidate > date { return candidate }
        }
        return nil
    }

    /// Keep the selected day unchanged; shorter months use their final day.
    /// Shared with the next-run summary and calendar so all three agree.
    static func monthlyRunDay(_ selectedDay: Int, in month: Date, calendar: Calendar) -> Int? {
        guard (1...31).contains(selectedDay),
              let days = calendar.range(of: .day, in: .month, for: month) else { return nil }
        return min(selectedDay, days.count)
    }

    static func nextMonthlyRun(after date: Date, day: Int, hour: Int, minute: Int,
                               calendar: Calendar) -> Date? {
        guard (0...23).contains(hour), (0...59).contains(minute),
              let currentMonth = calendar.dateInterval(of: .month, for: date)?.start else { return nil }
        // The current month or the immediately following month always has a run.
        for offset in 0...1 {
            guard let month = calendar.date(byAdding: .month, value: offset, to: currentMonth),
                  let runDay = monthlyRunDay(day, in: month, calendar: calendar),
                  let runDate = calendar.date(byAdding: .day, value: runDay - 1, to: month),
                  let candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0,
                    of: runDate, matchingPolicy: .nextTime, repeatedTimePolicy: .first),
                  calendar.isDate(candidate, inSameDayAs: runDate) else { return nil }
            if candidate > date { return candidate }
        }
        return nil
    }

    /// Old registrations remain authoritative until their safe retirement succeeds.
    func isOwnedByLegacyAgent(in directory: URL, fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: directory.appendingPathComponent(label + ".plist").path)
    }
}

enum ManagedScheduleDelayReason: String, Codable, Equatable {
    case destinationUnavailable
    case waitingForACPower
    case systemUnavailable
    case sourceUnavailable
    case archiveLocationUnavailable
    case archiveCapacity
    case archiveAccess
    case archiveVerification
    case planPaused

    var archiveDetail: String {
        switch self {
        case .destinationUnavailable: "Waiting for the backup destination to return."
        case .sourceUnavailable: "Waiting for the source folder to return."
        case .waitingForACPower: "Waiting for a power adapter."
        case .systemUnavailable: "The scheduled time passed while the Mac or scheduler was unavailable."
        case .archiveLocationUnavailable: "Waiting for the saved archive location or drive to return."
        case .archiveCapacity: "Waiting for enough space in the archive location."
        case .archiveAccess: "Waiting for readable source files and writable archive storage. Check permissions or a read-only drive."
        case .archiveVerification: "Archive verification needs attention. Automatic retries are stopped. Review the recorded error, then choose Retry archive."
        case .planPaused: "This Elephanto Plan is paused. Resume it to allow archival."
        }
    }
}

struct ManagedSchedulePendingRun: Codable, Equatable {
    let scheduledAt: Date
    var delayReason: ManagedScheduleDelayReason? = nil
    var hasAttempted: Bool? = nil
}

struct ManagedScheduleCursor: Codable {
    var fingerprint: String
    var checkedThrough: Date
    var pendingRun: ManagedSchedulePendingRun? = nil
    var lastManualArchiveRetryRequest: Date? = nil

    mutating func stageManualArchiveRetry(_ request: ArchiveRetryRequest, config: BackupConfig,
                                          completedResult: ManagedScheduleResult? = nil) {
        guard request.source == config.source, request.target == config.target,
              request.requestedAt > (lastManualArchiveRetryRequest ?? .distantPast) else { return }
        // A new request may arrive between a successful receipt and clearing
        // its old cursor. Do not coalesce new work into that completed attempt.
        if let pending = pendingRun, let result = completedResult,
           result.completes(fingerprint: fingerprint, scheduledAt: pending.scheduledAt, retryFailedArchive: true),
           request.requestedAt > (result.finishedAt ?? pending.scheduledAt) {
            pendingRun = nil
        }
        // Coalesce with an already pending scheduled occurrence. Remembering the
        // request makes success/cancellation durable across manager restarts.
        if pendingRun == nil {
            pendingRun = ManagedSchedulePendingRun(scheduledAt: request.requestedAt, hasAttempted: true)
        }
        lastManualArchiveRetryRequest = request.requestedAt
    }

    mutating func stageDueRun(for job: ManagedScheduleJob, now: Date,
                              calendar: Calendar = .autoupdatingCurrent) -> ManagedSchedulePendingRun? {
        if fingerprint != job.fingerprint {
            fingerprint = job.fingerprint
            checkedThrough = job.installedAt
            pendingRun = nil
        }
        guard now >= checkedThrough else { return pendingRun }
        if pendingRun == nil,
           let scheduledAt = job.nextRun(after: checkedThrough, calendar: calendar),
           scheduledAt <= now {
            pendingRun = ManagedSchedulePendingRun(scheduledAt: scheduledAt)
        }
        // Advance even while delayed so several missed intervals remain one pending run.
        checkedThrough = now
        return pendingRun
    }

    mutating func clearPendingRun() {
        pendingRun = nil
    }

    mutating func consumeDueRun(for job: ManagedScheduleJob, now: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        guard stageDueRun(for: job, now: now, calendar: calendar) != nil else { return false }
        clearPendingRun()
        return true
    }
}

/// Only an explicit new failure from a saved plan may request an automatic retry.
/// Historical journal failures and unsaved drafts never create background work.
struct ArchiveRetryRequest: Codable {
    let source: String
    let target: String
    let requestedAt: Date

    static func url(in logs: URL) -> URL { logs.appendingPathComponent("archive-retry-request.json") }

    static func read(in logs: URL) -> Self? {
        guard let data = try? RuntimeControlStore.read(from: url(in: logs)),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              value.requestedAt.timeIntervalSince1970.isFinite else { return nil }
        return value
    }

    func write(in logs: URL) throws {
        let data = try JSONEncoder().encode(self)
        _ = try RuntimeControlStore.update(at: Self.url(in: logs)) { _ in data }
    }
}

/// A finite run is consumed only after its worker's terminal outcome is durable.
/// Temporary exit 75 keeps the same occurrence pending, including across restart.
struct ManagedScheduleResult: Codable {
    let fingerprint: String
    let scheduledAt: Date
    let status: Int32
    var finishedAt: Date? = nil
    var attempt: Int? = nil
    var retryNotBefore: Date? = nil

    func completes(fingerprint: String, scheduledAt: Date, retryFailedArchive: Bool = false) -> Bool {
        self.fingerprint == fingerprint && self.scheduledAt == scheduledAt
            && (0...255).contains(status) && status != 75 && (!retryFailedArchive || status == 0)
    }

    static func retryDelay(attempt: Int) -> TimeInterval { min(1800, 30 * pow(2, Double(min(max(attempt - 1, 0), 6)))) }

    static func read(from url: URL) -> Self? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_uid == getuid(), info.st_nlink == 1, info.st_size > 0, info.st_size <= 4096,
              let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(Self.self, from: data),
              (0...255).contains(value.status), value.scheduledAt.timeIntervalSince1970.isFinite else { return nil }
        return value
    }
}

enum ManagedScheduleReadiness {
    static func onACPower() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() else { return true }
        return (source as String) == (kIOPSACPowerValue as String)
    }

    static func archivalDelay(config: BackupConfig, control: ScheduleRuntimeControl,
                              capacity: (URL) -> Int64? = BackupSafety.availableCapacity) -> ManagedScheduleDelayReason? {
        let root = BackupPaths.archiveWriteRoot(target: config.target, lineage: config.archiveDestinations?[config.target])
        if control.archiveVerificationWait?.matches(source: config.source, target: config.target,
            storagePath: root.path, keyID: config.archiveSecurityKeyID) == true { return .archiveVerification }
        let fm = FileManager.default
        var directory: ObjCBool = false
        guard BackupSafety.savedVolumeIsMounted(for: config.source),
              fm.fileExists(atPath: config.source, isDirectory: &directory), directory.boolValue else { return .sourceUnavailable }
        guard BackupPaths.archiveRootIsAvailable(root, target: config.target, lineage: config.archiveDestinations?[config.target]) else { return .archiveLocationUnavailable }
        var ancestor = root
        while !fm.fileExists(atPath: ancestor.path), ancestor.path != "/" { ancestor.deleteLastPathComponent() }
        guard fm.isReadableFile(atPath: config.source), fm.isReadableFile(atPath: ancestor.path),
              fm.isWritableFile(atPath: ancestor.path), fm.isExecutableFile(atPath: ancestor.path) else { return .archiveAccess }
        if let wait = control.archiveCapacityWait,
           wait.isWaiting(source: config.source, target: config.target, available: capacity(root), storagePath: root.path) { return .archiveCapacity }
        return nil
    }
    static func delayReason(config: BackupConfig, destinationAvailable: Bool,
                            onACPower: Bool) -> ManagedScheduleDelayReason? {
        if !destinationAvailable { return .destinationUnavailable }
        if config.requiresACPower ?? false, !onACPower { return .waitingForACPower }
        return nil
    }
}

/// Registration is the commit gate: no legacy job is retired before it succeeds.
enum ManagedScheduleMigration {
    static func activate(labels: [String], register: () throws -> Void,
                         retire: (String) throws -> Void) throws {
        guard labels.allSatisfy(ManagedScheduleJob.owns(label:)) else {
            throw NSError(domain: "Elephanto", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "An unrecognized schedule was excluded from migration."])
        }
        try register()
        for label in labels { try retire(label) }
    }
}

/// Local ad-hoc builds use one ordinary user agent; Apple-signed builds use
/// SMAppService. Neither route registers individual plan descriptions.
enum SharedSchedulerLaunch {
    static let label = "com.elephanto.scheduler"

    private final class UnregistrationResult: @unchecked Sendable {
        let ready = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var failure: Error?

        func complete(_ error: Error?) {
            lock.lock()
            failure = error
            lock.unlock()
            ready.signal()
        }

        func check() throws {
            lock.lock()
            defer { lock.unlock() }
            if let failure { throw failure }
        }
    }

    /// Apple's synchronous unregister returns before the old process is reaped.
    /// Its completion API runs on the default dispatch queue and guarantees that
    /// re-registration is safe only after completion. Never register on timeout.
    static func waitForUnregistration(
        timeout: TimeInterval = 10,
        start: (@escaping @Sendable (Error?) -> Void) -> Void
    ) throws {
        let result = UnregistrationResult()
        start { result.complete($0) }
        guard result.ready.wait(timeout: .now() + timeout) == .success else {
            throw failure("The previous background service has not finished stopping. Existing schedules were kept. Reopen Elephanto to retry.")
        }
        try result.check()
    }

    static func localPropertyList(worker: String, bundleIdentifier: String, revision: String,
                                  developmentHome: URL? = nil) -> [String: Any] {
        var arguments = [worker, "--manage-schedules"]
        var environment = ["ELEPHANTO_WORKER_REVISION": revision]
        if let home = developmentHome {
            let support = home.appendingPathComponent("Library/Application Support/Elephanto")
            arguments += ["--scheduler-root", support.path, "--legacy-agents", home.appendingPathComponent("Library/LaunchAgents").path]
            environment["ELEPHANTO_CONFIG_PATH"] = support.appendingPathComponent("config.json").path
            environment["ELEPHANTO_EXCLUSIONS_PATH"] = support.appendingPathComponent("backup-exclusions.json").path
            environment["ELEPHANTO_LOCK_DIRECTORY"] = home.appendingPathComponent("Locks").path
        }
        return ["Label": developmentHome == nil ? label : "com.elephanto.development.scheduler",
         "ProgramArguments": arguments,
         "RunAtLoad": true, "KeepAlive": true, "ThrottleInterval": 10,
         "ProcessType": "Background", "ExitTimeOut": 60,
         "AssociatedBundleIdentifiers": [bundleIdentifier],
         "EnvironmentVariables": environment]
    }

    static func isRunning(_ output: String) -> Bool {
        let fields = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return fields.contains("state = running") && fields.contains { line in
            guard line.hasPrefix("pid = "), let pid = Int(line.dropFirst(6)) else { return false }
            return pid > 0
        }
    }

    static func holdsManagerLock(in jobs: URL) -> Bool {
        let descriptor = open(jobs.appendingPathComponent("scheduler.lock").path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
            _ = flock(descriptor, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }

    static func needsLocalReplacement(loaded: Bool, ownedBySM: Bool, configurationChanged: Bool, statusOutput: String) -> Bool {
        loaded && (ownedBySM || configurationChanged || !isRunning(statusOutput))
    }

    static func isStopping(_ output: String) -> Bool {
        output.split(separator: "\n").contains {
            $0.trimmingCharacters(in: .whitespaces) == "state = SIGTERMed"
        }
    }

    /// A command failure is unknown, never positive evidence of an unloaded job.
    static func waitForUnload(timeout: TimeInterval = 65, probe: () -> Bool?,
                              uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                              pause: (TimeInterval) -> Void = Thread.sleep(forTimeInterval:)) -> Bool {
        let deadline = uptime() + timeout
        while uptime() < deadline {
            if Task.isCancelled { return false }
            if probe() == true { return true }
            pause(0.1)
        }
        return false
    }

    /// Preserve a pending launch as a pending error instead of presenting a
    /// transient registered-but-not-running observation as a confirmed stop.
    static func startupFailure(status: Int32, output: String) -> NSError {
        let failedExit = output.split(separator: "\n").contains { line in
            let field = line.trimmingCharacters(in: .whitespaces)
            for prefix in ["last exit code = ", "last terminating signal = "] where field.hasPrefix(prefix) {
                let number = field.dropFirst(prefix.count).prefix { $0.isNumber || $0 == "-" }
                if let value = Int(number), value != 0 { return true }
            }
            return false
        }
        return failure("The background scheduler could not yet be verified.\n\n" + startupSummary(status: status, output: output),
                       code: status == 0 && !failedExit ? 2 : 1)
    }

    static func startupSummary(status: Int32, output: String) -> String {
        guard status == 0 else { return "macOS has no loaded Elephanto background service (status \(status))." }
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let fields = lines.filter { $0.hasPrefix("state = ") || $0.hasPrefix("last exit code = ") || $0.hasPrefix("last terminating signal = ") }
        return fields.isEmpty ? "macOS registered the service, but a running scheduler could not be verified." : fields.joined(separator: "\n")
    }

    static func isDisabled(_ output: String, label: String = SharedSchedulerLaunch.label) -> Bool {
        output.split(separator: "\n").contains {
            $0.trimmingCharacters(in: .whitespaces) == "\"\(label)\" => disabled"
                || $0.trimmingCharacters(in: .whitespaces) == "\"\(label)\" => true"
        }
    }

    /// Refuse to replace a denied service or retire a registration that did not
    /// actually unload. A successful bootstrap alone does not prove startup.
    static func activateLocal(needsReplacement: Bool, denied: Bool,
                              unload: () throws -> Void, isLoaded: () -> Bool,
                              install: () throws -> Void, waitForStartup: () -> Bool) throws {
        guard !denied else { throw failure("Enable Elephanto in System Settings → General → Login Items & Extensions → Allow in the Background, then reopen Elephanto.") }
        if needsReplacement {
            try unload()
            guard !isLoaded() else { throw failure("The previous background service has not stopped. Existing schedules were kept. Reopen Elephanto to retry.") }
        }
        if !isLoaded() { try install() }
        guard waitForStartup() else {
            throw failure("macOS registered the background service but it did not start. Automatic backups are not running. Folder permissions are a separate check.", code: 2)
        }
    }

    static func failure(_ message: String, code: Int = 1) -> NSError {
        NSError(domain: "ElephantoBackgroundService", code: code,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// Lateness is not a hold or evidence of a failed attempt. Emit only once the
/// scheduler has launched the occurrence; receipts must match this exact lane.
enum ManagedArchiveStartNotice {
    static func event(pending: ManagedSchedulePendingRun, fingerprint: String,
                      result: ManagedScheduleResult?, at now: Date) -> ElephantoActivityEvent? {
        if let result, result.fingerprint == fingerprint, result.scheduledAt == pending.scheduledAt,
           (1...255).contains(result.status), result.status != 75 {
            return .init(date: now, kind: .automaticRunResumed, title: "Archival Retrying",
                detail: "A previous attempt failed. Elephanto has started another attempt; completion is not yet confirmed.")
        }
        if let reason = pending.delayReason, reason != .systemUnavailable {
            return .init(date: now, kind: .automaticRunResumed, title: "Archival Resumed",
                detail: "The condition holding this archive has cleared. Elephanto has started the pending operation; completion is not yet confirmed.")
        }
        guard pending.delayReason == .systemUnavailable
            || (pending.hasAttempted != true && now.timeIntervalSince(pending.scheduledAt) > 5) else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = Calendar.current.isDate(pending.scheduledAt, inSameDayAs: now) ? "HH:mm" : "MMM d, yyyy 'at' HH:mm"
        return .init(date: now, kind: .automaticRunDelayed, title: "Scheduled archive started late",
            detail: "Scheduled for \(formatter.string(from: pending.scheduledAt)). Started at \(formatter.string(from: now)).")
    }
}
