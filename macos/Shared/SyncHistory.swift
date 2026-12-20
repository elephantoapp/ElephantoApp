import Foundation
import CryptoKit
import Darwin

/// Limits apply to each physical history/diagnostic file. They never touch backup
/// contents, archives, receipts, or preserved legacy-log backups.
struct ElephantoHistoryRetentionPolicy: Codable, Equatable, Sendable {
    var retentionDays: Int
    var maximumBytes: Int

    init(retentionDays: Int = 90, maximumBytes: Int = 20 * 1024 * 1024) {
        self.retentionDays = min(max(retentionDays, 1), 3650)
        self.maximumBytes = min(max(maximumBytes, 256 * 1024), 64 * 1024 * 1024)
    }

    // Existing history and diagnostic writers share the same pair of limits.
    // Keep their API names compatible without retaining independent settings.
    var historyDays: Int {
        get { retentionDays }
        set { retentionDays = min(max(newValue, 1), 3650) }
    }
    var diagnosticDays: Int {
        get { retentionDays }
        set { retentionDays = min(max(newValue, 1), 3650) }
    }
    var historyMaximumBytes: Int {
        get { maximumBytes }
        set { maximumBytes = min(max(newValue, 256 * 1024), 64 * 1024 * 1024) }
    }
    var diagnosticMaximumBytes: Int {
        get { maximumBytes }
        set { maximumBytes = min(max(newValue, 256 * 1024), 64 * 1024 * 1024) }
    }

    init(historyDays: Int, historyMaximumBytes: Int = 20 * 1024 * 1024,
         diagnosticDays: Int? = nil, diagnosticMaximumBytes: Int? = nil) {
        self.init(retentionDays: max(historyDays, diagnosticDays ?? historyDays),
            maximumBytes: max(historyMaximumBytes, diagnosticMaximumBytes ?? historyMaximumBytes))
    }
    init(historyMaximumBytes: Int) { self.init(maximumBytes: historyMaximumBytes) }

    private enum CodingKeys: String, CodingKey {
        case retentionDays, maximumBytes
        case historyDays, historyMaximumBytes, diagnosticDays, diagnosticMaximumBytes
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // A partially written new policy is invalid, rather than permission to
        // trim using fallback defaults. Legacy documents remain readable.
        let shared = values.contains(.retentionDays) || values.contains(.maximumBytes)
        let days: Int?
        let bytes: Int?
        if shared {
            days = try values.decode(Int.self, forKey: .retentionDays)
            bytes = try values.decode(Int.self, forKey: .maximumBytes)
        } else { days = nil; bytes = nil }
        let oldHistoryDays = try values.decodeIfPresent(Int.self, forKey: .historyDays)
        let oldDiagnosticDays = try values.decodeIfPresent(Int.self, forKey: .diagnosticDays)
        let oldHistoryBytes = try values.decodeIfPresent(Int.self, forKey: .historyMaximumBytes)
        let oldDiagnosticBytes = try values.decodeIfPresent(Int.self, forKey: .diagnosticMaximumBytes)
        // Partial legacy documents used defaults for each missing independent
        // field. Preserve those effective limits too when selecting the maximum.
        let dayValues = shared ? [days, oldHistoryDays, oldDiagnosticDays].compactMap { $0 }
            : [oldHistoryDays ?? 90, oldDiagnosticDays ?? 14]
        let byteValues = shared ? [bytes, oldHistoryBytes, oldDiagnosticBytes].compactMap { $0 }
            : [oldHistoryBytes ?? 20 * 1024 * 1024, oldDiagnosticBytes ?? 5 * 1024 * 1024]
        // Choosing the longer/larger saved limits avoids deleting additional
        // history merely because previously separate controls are now unified.
        self.init(retentionDays: dayValues.max() ?? 90, maximumBytes: byteValues.max() ?? 20 * 1024 * 1024)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(retentionDays, forKey: .retentionDays)
        try values.encode(maximumBytes, forKey: .maximumBytes)
    }

    static func file(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Elephanto/History/retention-policy.json")
    }
    static func loadValidated(home: URL) throws -> Self {
        guard let bytes = try SyncHistoryStorage.readIfPresent(file(home: home), maximumBytes: 64 * 1024) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: bytes)
    }
    static func load(home: URL) -> Self { (try? loadValidated(home: home)) ?? Self() }
    static func loadError(home: URL) -> String? {
        do { _ = try loadValidated(home: home); return nil }
        catch { return "History settings could not be read. Existing settings and history were left untouched." }
    }
    func save(home: URL) throws {
        // Re-normalize mutable fields supplied by preferences before persisting.
        let value = Self(retentionDays: retentionDays, maximumBytes: maximumBytes)
        let url = Self.file(home: home)
        try SyncHistoryStorage.validateAncestors(of: url)
        try ElephantoLogFile.withLock(at: url) {
            if let existing = try SyncHistoryStorage.readIfPresent(url, maximumBytes: 64 * 1024) {
                _ = try JSONDecoder().decode(Self.self, from: existing)
            }
            try ElephantoLogFile.write(String(decoding: JSONEncoder().encode(value), as: UTF8.self), to: url)
        }
    }

    static func home(for directory: URL) -> URL? {
        var ancestor = directory
        while ancestor.path != "/" {
            if ancestor.lastPathComponent == "Elephanto" {
                let parent = ancestor.deletingLastPathComponent()
                if ["Logs", "Application Support"].contains(parent.lastPathComponent),
                   parent.deletingLastPathComponent().lastPathComponent == "Library" {
                    return parent.deletingLastPathComponent().deletingLastPathComponent()
                }
            }
            ancestor.deleteLastPathComponent()
        }
        return nil
    }
    static func managedPolicy(for directory: URL) -> Self? {
        home(for: directory).flatMap { try? loadValidated(home: $0) }
    }
    func historyCutoff(now: Date) -> Date { now.addingTimeInterval(-Double(historyDays) * 86400) }
    func diagnosticCutoff(now: Date) -> Date { now.addingTimeInterval(-Double(diagnosticDays) * 86400) }

    struct Usage: Sendable {
        var historyBytes: Int64 = 0
        var diagnosticBytes: Int64 = 0
    }
    static func usage(home: URL) -> Usage {
        var value = Usage()
        for url in managedFiles(home: home) {
            let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            if url.pathExtension == "log", url.lastPathComponent != ElephantoActivityHistory.fileName {
                value.diagnosticBytes += max(bytes, 0)
            } else { value.historyBytes += max(bytes, 0) }
        }
        return value
    }

    /// Called after changing settings. Writers also enforce the same policy, so
    /// a background worker cannot grow a file again between Preferences visits.
    static func enforce(home: URL) throws {
        let policy = try loadValidated(home: home)
        for url in managedFiles(home: home) {
            switch url.lastPathComponent {
            case SyncHistoryStore.fileName: try SyncHistoryStore.enforce(at: url, policy: policy)
            case ElephantoPlanHistory.fileName: try ElephantoPlanHistory.enforceRetention(at: url, policy: policy)
            case ElephantoActivityHistory.fileName: try ElephantoActivityHistory.normalize(at: url)
            default:
                if url.pathExtension == "log" { try ElephantoDiagnosticLog.normalize(at: url) }
            }
        }
    }

    private static func managedFiles(home: URL) -> [URL] {
        let fm = FileManager.default
        let roots = [home.appendingPathComponent("Library/Logs/Elephanto"),
                     home.appendingPathComponent("Library/Application Support/Elephanto/History")]
        var result: [URL] = []
        for root in roots {
            guard (try? SyncHistoryStorage.validateAncestors(of: root.appendingPathComponent(".history-probe"))) != nil else { continue }
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]),
                      values.isSymbolicLink != true else { continue }
                if url.lastPathComponent.contains("_bkp") {
                    // Foundation already skips link targets. Calling this for a
                    // leaf can instead skip the next real sibling directory.
                    if values.isDirectory == true { enumerator.skipDescendants() }
                    continue
                }
                guard values.isRegularFile == true else { continue }
                if [SyncHistoryStore.fileName, ElephantoPlanHistory.fileName, ElephantoActivityHistory.fileName].contains(url.lastPathComponent)
                    || url.pathExtension == "log" { result.append(url) }
            }
        }
        return result
    }
}

enum SyncHistoryMode: String, Codable, Sendable {
    case live, snapshot, archive, unknown
    var title: String {
        switch self { case .live: "Live"; case .snapshot: "Snapshot"; case .archive: "Archive"; case .unknown: "Earlier activity" }
    }
    var icon: String {
        switch self {
        case .live: "antenna.radiowaves.left.and.right"
        case .snapshot: "camera"
        case .archive: "archivebox.fill"
        case .unknown: "clock.arrow.circlepath"
        }
    }
}

enum SyncHistoryStatus: String, Codable, Sendable {
    case succeeded, failed, deleted, skipped
    var title: String {
        switch self { case .succeeded: "Completed"; case .failed: "Error"; case .deleted: "Removed from mirror"; case .skipped: "Skipped" }
    }
    var icon: String {
        switch self { case .succeeded: "checkmark.circle.fill"; case .failed: "exclamationmark.triangle.fill"; case .deleted: "minus.circle"; case .skipped: "equal.circle" }
    }
}

struct SyncHistoryFile: Equatable, Sendable {
    let path: String
    let sizeBytes: Int64?
    let status: SyncHistoryStatus
    var detail = ""
    init(path: String, sizeBytes: Int64?, status: SyncHistoryStatus, detail: String = "") {
        self.path = path; self.sizeBytes = sizeBytes; self.status = status; self.detail = detail
    }
}

struct SyncHistorySizeSummary: Equatable, Sendable {
    let bytes: Int64?
    let context: String?
    var label: String {
        guard let bytes else { return "Not recorded" }
        if bytes == 0 { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

enum SyncHistoryRunSizeKind: String, Codable, Sendable {
    case recordedFiles, archiveFile
    var context: String {
        switch self { case .recordedFiles: "Recorded file sizes"; case .archiveFile: "Archive file" }
    }
}

enum SyncHistoryLiveOutcome: String, Codable, Sendable {
    case changes, unchangedCheck, recovery
}

enum SyncHistoryControlAction: String, Codable, Sendable {
    case paused, resumed, archiveOnHold, archiveRetrying, archiveStartedLate, archiveResumed
    case schedulePaused, scheduleResumed, scheduleStopped, skipScheduled, skipCancelled
    var title: String {
        switch self {
        case .paused: "Elephanto Paused"
        case .resumed: "Elephanto Resumed"
        case .archiveOnHold: "Archival On Hold"
        case .archiveRetrying: "Archival Retrying"
        case .archiveStartedLate: "Scheduled archive started late"
        case .archiveResumed: "Archival Resumed"
        case .schedulePaused: "Schedule Paused"
        case .scheduleResumed: "Schedule Resumed"
        case .scheduleStopped: "Elephanto Stopped"
        case .skipScheduled: "Skip Requested"
        case .skipCancelled: "Skip Cancelled"
        }
    }
    var icon: String {
        switch self {
        case .paused, .schedulePaused, .archiveOnHold: "pause.circle"
        case .resumed, .scheduleResumed: "play.circle"
        case .scheduleStopped: "stop.circle"
        case .skipScheduled: "forward.end.circle"
        case .skipCancelled: "arrow.uturn.backward.circle"
        case .archiveRetrying: "arrow.clockwise"
        case .archiveStartedLate: "clock.arrow.circlepath"
        case .archiveResumed: "play.circle"
        }
    }
    var statusTitle: String {
        switch self {
        case .paused, .schedulePaused: "Paused"
        case .resumed, .scheduleResumed: "Resumed"
        case .scheduleStopped: "Stopped"
        case .skipScheduled: "Skip requested"
        case .skipCancelled: "Skip cancelled"
        case .archiveOnHold: "On hold"
        case .archiveRetrying: "Retrying"
        case .archiveStartedLate: "Started late"
        case .archiveResumed: "Resumed"
        }
    }
    var contextTitle: String {
        switch self {
        case .paused, .resumed: "Global backup control"
        case .archiveOnHold, .archiveRetrying, .archiveStartedLate, .archiveResumed: "Archival"
        case .schedulePaused, .scheduleResumed, .scheduleStopped: "Schedule"
        case .skipScheduled, .skipCancelled: "Scheduled run"
        }
    }
}

/// Technical evidence contains only closed vocabulary and numeric metadata.
/// Never add localized messages, file names, paths or arbitrary error strings here.
struct SyncHistoryDiagnostic: Codable, Equatable, Sendable {
    enum Stage: String, Codable, Sendable {
        case preparation, accessPreflight, archiveComparison, archiveCreation
        case archiveVerification, archivePublication, transfer, retention, receipt
    }
    enum Cause: String, Codable, Sendable {
        case missingFolder, unavailableVolume, permission, storage, readOnly
        case network, inputOutput, fileBusy, backupInProgress, archiveLocked
        case archiveRetryNeeded, backgroundService, verificationFailed, other
    }
    enum ArchiveSafety: String, Codable, Sendable { case existingArchivesKept }
    enum Notice: String, Codable, Sendable {
        case sourceUnavailable, sourceRecovered, destinationUnavailable, destinationRecovered
        case sourceAccessDenied, sourceAccessRestored, destinationAccessDenied, destinationAccessRestored
        case unverifiedArchivesKept

        var needsAttention: Bool {
            switch self {
            case .sourceUnavailable, .destinationUnavailable, .sourceAccessDenied, .destinationAccessDenied,
                 .unverifiedArchivesKept: true
            default: false
            }
        }
        var title: String {
            switch self {
            case .sourceUnavailable: "Source Folder Unavailable"
            case .destinationUnavailable: "Destination Folder Unavailable"
            case .sourceRecovered: "Source Folder Recovered"
            case .destinationRecovered: "Destination Folder Recovered"
            case .sourceAccessDenied: "Source Access Required"
            case .destinationAccessDenied: "Destination Access Required"
            case .sourceAccessRestored: "Source Access Restored"
            case .destinationAccessRestored: "Destination Access Restored"
            case .unverifiedArchivesKept: "Unverified Older Archives Kept"
            }
        }
        var icon: String { needsAttention ? "exclamationmark.triangle.fill" : "checkmark.circle.fill" }
    }
    var stage: Stage?
    var cause: Cause?
    var processExitCode: Int32?
    var workerBuild: Int?
    var archiveSafety: ArchiveSafety?
    var notice: Notice?
    var unverifiedArchiveCount: Int?

    init(stage: Stage? = nil, cause: Cause? = nil, processExitCode: Int32? = nil,
         workerBuild: Int? = nil, archiveSafety: ArchiveSafety? = nil,
         notice: Notice? = nil, unverifiedArchiveCount: Int? = nil) {
        self.stage = stage; self.cause = cause; self.processExitCode = processExitCode
        self.workerBuild = workerBuild; self.archiveSafety = archiveSafety
        self.notice = notice; self.unverifiedArchiveCount = unverifiedArchiveCount.flatMap { $0 > 0 ? $0 : nil }
    }

    private enum CodingKeys: String, CodingKey { case stage, cause, processExitCode, workerBuild, archiveSafety, notice, unverifiedArchiveCount }
    // A newer worker's unknown diagnostic value must not hide the entire journal.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stage = try? c.decode(Stage.self, forKey: .stage)
        cause = try? c.decode(Cause.self, forKey: .cause)
        processExitCode = try? c.decode(Int32.self, forKey: .processExitCode)
        workerBuild = try? c.decode(Int.self, forKey: .workerBuild)
        archiveSafety = try? c.decode(ArchiveSafety.self, forKey: .archiveSafety)
        notice = try? c.decode(Notice.self, forKey: .notice)
        unverifiedArchiveCount = (try? c.decode(Int.self, forKey: .unverifiedArchiveCount)).flatMap { $0 > 0 ? $0 : nil }
    }
}

enum SyncHistorySkipReason: String, Codable, Sendable {
    case unchangedArchive, noSafetyArchiveNeeded, unknown
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unknown
    }
}

struct SyncHistoryRecord: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let runID: String
    let date: Date
    let planName: String
    let mode: SyncHistoryMode
    let destination: String
    let filePath: String?
    let sizeBytes: Int64?
    let status: SyncHistoryStatus
    let detail: String
    /// Present only when the writer captured a complete successful file-size
    /// aggregate. Earlier run summaries never infer totals from retained rows.
    var runSizeKind: SyncHistoryRunSizeKind? = nil
    var liveOutcome: SyncHistoryLiveOutcome? = nil
    var controlAction: SyncHistoryControlAction? = nil
    var diagnostic: SyncHistoryDiagnostic? = nil
    var skipReason: SyncHistorySkipReason? = nil
    var globalControlIdentity: String? = nil
    /// Proven original IDs are carried by the Notifications projection only.
    /// Journals are never rewritten to migrate old read/dismiss receipts.
    var notificationAliasIDs: [String]? = nil
    var isRunSummary: Bool { filePath == nil }
    /// Attention is independent of the transfer outcome. A protected extra
    /// archive or unavailable folder must never become a failed backup run.
    var notificationNeedsAttention: Bool { status == .failed || diagnostic?.notice?.needsAttention == true }
    var isFolderNotice: Bool { diagnostic?.notice.map { $0 != .unverifiedArchivesKept } ?? false }
    var notificationStatusTitle: String {
        if status == .failed { return status.title }
        if diagnostic?.notice == .unverifiedArchivesKept {
            return (isVerifiedUnchangedArchive ? "Verified" : status.title) + " · Warning"
        }
        if let notice = diagnostic?.notice { return notice.needsAttention ? "Warning" : "Recovered" }
        return isVerifiedUnchangedArchive ? "Verified" : status.title
    }
    var notificationIcon: String {
        diagnostic?.notice?.icon ?? (isVerifiedUnchangedArchive ? "checkmark.shield" : status.icon)
    }
    var notificationDetail: String {
        let explanation = ElephantoHistoryPresentation.removingRepeatedHeadline(detail, title: subject)
        guard diagnostic?.notice == .unverifiedArchivesKept,
              let count = diagnostic?.unverifiedArchiveCount else { return explanation }
        let notice = " Kept \(count) unverified older \(count == 1 ? "archive" : "archives") to protect existing copies. They do not count toward verified retention and may use additional storage."
        let existingNotice = notice.trimmingCharacters(in: .whitespaces)
        let alreadyExplained = explanation == existingNotice || explanation.hasSuffix(" " + existingNotice)
            || explanation.hasSuffix("\n" + existingNotice)
        return alreadyExplained ? explanation : explanation + notice
    }
    var isVerifiedUnchangedArchive: Bool {
        mode == .archive && isRunSummary && skipReason == .unchangedArchive && status == .skipped
    }
    var subject: String {
        if let controlAction { return controlAction.title }
        if let notice = diagnostic?.notice { return notice.title }
        if isVerifiedUnchangedArchive {
            return "Archive check complete"
        }
        return filePath ?? "\(mode.title) run"
    }
    var sizeSummary: SyncHistorySizeSummary {
        // Live and Snapshot mirror removals copy no file data. Use zero for
        // display only when no earlier size was captured; preserve raw evidence.
        // Archive retention, unknown modes and missing copied sizes stay unknown.
        if mode == .live || mode == .snapshot, status == .deleted,
           filePath?.isEmpty == false, sizeBytes == nil {
            return .init(bytes: 0, context: nil)
        }
        guard let bytes = sizeBytes, bytes >= 0, !isRunSummary || runSizeKind != nil else {
            return .init(bytes: nil, context: nil)
        }
        return .init(bytes: bytes, context: isRunSummary ? runSizeKind?.context : nil)
    }

    var destinationURL: URL? { Self.absoluteFileURL(destination) }
    var fileURL: URL? {
        // Archive rows currently record an artifact basename, not its archive
        // root. A destination-relative link would point at the wrong location.
        guard mode != .archive, status != .deleted, let filePath, !filePath.isEmpty,
              !filePath.hasPrefix("/"), !filePath.contains("\0"),
              URLComponents(string: filePath)?.scheme == nil,
              filePath.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              let destinationURL else { return nil }
        return destinationURL.appendingPathComponent(filePath, isDirectory: false)
    }
    private static func absoluteFileURL(_ path: String) -> URL? {
        guard path.hasPrefix("/"), !path.contains("\0"),
              !path.split(separator: "/", omittingEmptySubsequences: true).contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}

/// Presentation preferences never remove or rewrite authoritative history.
/// Hash keys keep paths out of this file and retain exact record/run identity.
enum SyncHistoryPresentationStore {
    /// Apply only after dismissal and search filtering. Source records and unread
    /// accounting stay intact; a summary-only query must still show its result.
    static func compactRows(_ records: [SyncHistoryRecord]) -> [SyncHistoryRecord] {
        struct Run: Hashable {
            let id: String
            let plan: String
            let destination: String
        }
        let fileRuns = Set(records.compactMap { record -> Run? in
            guard record.mode == .live, let path = record.filePath, !path.isEmpty,
                  record.status == .succeeded || record.status == .deleted else { return nil }
            return Run(id: record.runID, plan: record.planName, destination: record.destination)
        })
        return records.filter { record in
            guard record.isRunSummary, record.mode == .live, record.status == .succeeded,
                  record.liveOutcome != .recovery,
                  record.detail == "Live changes were mirrored successfully." else { return true }
            return !fileRuns.contains(Run(id: record.runID, plan: record.planName, destination: record.destination))
        }
    }

    struct UnreadSummary: Equatable, Sendable {
        var count = 0
        var hasErrors = false
    }
    struct State: Sendable, Equatable {
        fileprivate var dismissed: [String: Date] = [:]
        fileprivate var seen: [String: Date] = [:] // v1/v2 whole-run read receipts stay read.
        fileprivate var seenEntries: [String: Date] = [:]
        fileprivate var dismissedRuns: [String: DismissedRun] = [:]
        init() {}

        func isDismissed(recordID: String) -> Bool {
            if !dismissed.isEmpty, dismissed[SyncHistoryPresentationStore.key(recordID)] != nil { return true }
            guard !dismissedRuns.isEmpty, let file = SyncHistoryPresentationStore.fileIdentifier(recordID) else { return false }
            return dismissedRuns[SyncHistoryPresentationStore.key(file.run)]?.contains(file.index) == true
        }
        func visibleRecords(_ records: [SyncHistoryRecord]) -> [SyncHistoryRecord] {
            // File operations and explicit archive decisions are visible.
            // Other run-only results remain in Activity Timeline. An unchanged
            // verified archive is a decision, never an invented file row.
            let visible = records.filter { record in
                if record.controlAction != nil || record.isVerifiedUnchangedArchive || record.diagnostic?.notice != nil { return true }
                if record.status == .failed { return true }
                guard let path = record.filePath, !path.isEmpty else { return false }
                return record.status == .succeeded || record.status == .deleted
            }
            guard !dismissed.isEmpty || !dismissedRuns.isEmpty else { return visible }
            var runKeys: [String: String] = [:]
            return visible.filter { record in
                if record.notificationAliasIDs?.contains(where: { isDismissed(recordID: $0) }) == true { return false }
                if !dismissed.isEmpty, dismissed[SyncHistoryPresentationStore.key(record.id)] != nil { return false }
                guard !dismissedRuns.isEmpty, let file = SyncHistoryPresentationStore.fileIdentifier(record.id) else { return true }
                let runKey = runKeys[file.run] ?? SyncHistoryPresentationStore.key(file.run)
                runKeys[file.run] = runKey
                return dismissedRuns[runKey]?.contains(file.index) != true
            }
        }
        func isRead(_ record: SyncHistoryRecord) -> Bool {
            if seenEntries[SyncHistoryPresentationStore.key(record.id)] != nil { return true }
            for alias in record.notificationAliasIDs ?? [] {
                let digest = SyncHistoryPresentationStore.key(alias)
                if seenEntries[digest] != nil || seen[digest].map({ record.date <= $0 }) == true { return true }
            }
            // Old documents recorded an acknowledgment time for a whole run.
            // Keep its historical entries read without extending that receipt
            // to later-dated arrivals. New activations never advance this cutoff.
            guard let acknowledgedAt = seen[SyncHistoryPresentationStore.key(record.runID)] else { return false }
            return record.date <= acknowledgedAt
        }
        func unreadSummary(in records: [SyncHistoryRecord]) -> UnreadSummary {
            var identifiers = Set<String>(), errors = false
            for record in SyncHistoryPresentationStore.compactRows(visibleRecords(records)) {
                guard !isRead(record), identifiers.insert(record.id).inserted else { continue }
                if record.notificationNeedsAttention { errors = true }
            }
            return UnreadSummary(count: identifiers.count, hasErrors: errors)
        }
        func unreadEntryCount(in records: [SyncHistoryRecord]) -> Int { unreadSummary(in: records).count }
        // Compatibility for existing callers; the unit is now individual entries.
        func unreadRunCount(in records: [SyncHistoryRecord]) -> Int { unreadEntryCount(in: records) }

    }
    struct DismissedRange: Codable, Sendable, Equatable {
        var first: Int
        var last: Int
    }
    struct DismissedRun: Codable, Sendable, Equatable {
        var ranges: [DismissedRange]
        var date: Date
        func contains(_ index: Int) -> Bool {
            // Ranges are sorted and disjoint; avoid walking every sparse file index.
            var low = 0, high = ranges.count
            while low < high {
                let mid = (low + high) / 2
                if ranges[mid].last < index { low = mid + 1 } else { high = mid }
            }
            return low < ranges.count && ranges[low].first <= index
        }
        mutating func include(_ additions: [DismissedRange], at date: Date) {
            let sorted = (ranges + additions).sorted { $0.first < $1.first }
            var merged: [DismissedRange] = []
            for range in sorted {
                if let prior = merged.last,
                   range.first <= prior.last || (prior.last < Int.max && range.first == prior.last + 1) {
                    merged[merged.count - 1].last = max(prior.last, range.last)
                } else { merged.append(range) }
            }
            ranges = merged; self.date = date
        }
    }
    /// Exact file-index ranges in a recorded run, never a date/run watermark.
    /// Gaps and later indexes remain visible; arbitrary legacy IDs stay exact hashes.
    struct DismissalSelection {
        var keys = Set<String>()
        var runs: [String: DismissedRun] = [:]
        mutating func include(_ records: [SyncHistoryRecord]) {
            var indexes: [String: [DismissedRange]] = [:]
            for record in State().visibleRecords(records) {
                if let file = SyncHistoryPresentationStore.fileIdentifier(record.id), file.run == record.runID {
                    indexes[file.run, default: []].append(.init(first: file.index, last: file.index))
                } else { keys.insert(SyncHistoryPresentationStore.key(record.id)) }
            }
            for (run, ranges) in indexes {
                let digest = SyncHistoryPresentationStore.key(run)
                var value = runs[digest] ?? DismissedRun(ranges: [], date: .distantPast)
                value.include(ranges, at: .distantPast); runs[digest] = value
            }
        }
    }
    private static func fileIdentifier(_ id: String) -> (run: String, index: Int)? {
        guard let separator = id.lastIndex(of: ":"), separator != id.startIndex,
              let index = Int(id[id.index(after: separator)...]), index > 0,
              String(index) == id[id.index(after: separator)...] else { return nil }
        return (String(id[..<separator]), index)
    }
    private struct Document: Codable {
        var version = 3
        var dismissed: [String: Date]
        var seen: [String: Date]
        var seenEntries: [String: Date]? = nil
        var dismissedRuns: [String: DismissedRun]?
    }
    static let maximumBytes = 8 * 1024 * 1024
    static let maximumIdentifiers = 40_000
    static func file(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Elephanto/History/presentation-state.json")
    }
    static func load(home: URL) throws -> State {
        let url = file(home: home)
        guard let data = try SyncHistoryStorage.readIfPresent(url, maximumBytes: maximumBytes) else { return State() }
        let document = try JSONDecoder().decode(Document.self, from: data)
        let runs = document.dismissedRuns ?? [:]
        let entries = document.seenEntries ?? [:]
        guard [1, 2, 3].contains(document.version), (document.version == 3 || entries.isEmpty),
              (document.version != 3 || document.seenEntries != nil), entries.count <= maximumIdentifiers, (document.version >= 2 || runs.isEmpty),
              (document.version == 1 || document.dismissedRuns != nil),
              document.dismissed.count <= maximumIdentifiers, document.seen.count <= maximumIdentifiers,
              runs.count <= maximumIdentifiers, runs.values.reduce(0, { $0 + $1.ranges.count }) <= maximumIdentifiers,
              runs.allSatisfy({ digest, run in
                  guard digest.utf8.count == 64, digest.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }),
                        run.date.timeIntervalSince1970.isFinite, !run.ranges.isEmpty else { return false }
                  var previous = 0
                  for range in run.ranges {
                      guard range.first > previous, range.first > 0, range.last >= range.first else { return false }
                      previous = range.last
                  }
                  return true
              }),
              (Array(document.dismissed) + Array(document.seen) + Array(entries)).allSatisfy({ entry in
                  entry.key.utf8.count == 64 && entry.key.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
                    && entry.value.timeIntervalSince1970.isFinite
              }) else { throw POSIXError(.EINVAL) }
        var state = State()
        state.dismissed = document.dismissed; state.seen = document.seen; state.seenEntries = entries; state.dismissedRuns = runs
        return state
    }
    @discardableResult
    static func dismiss(recordID: String, home: URL, retaining records: [SyncHistoryRecord]? = nil) throws -> State {
        guard !recordID.isEmpty else { throw POSIXError(.EINVAL) }
        return try update(home: home, retaining: records) { state, now in state.dismissed[key(recordID)] = now }
    }
    @discardableResult
    static func dismiss(recordIDs: Set<String>, home: URL, retaining records: [SyncHistoryRecord]) throws -> State {
        guard !recordIDs.isEmpty, !recordIDs.contains("") else { throw POSIXError(.EINVAL) }
        let requested = Set(recordIDs.map(key))
        return try update(home: home, retaining: records, requiredDismissedKeys: requested) { state, now in
            for id in requested { state.dismissed[id] = now }
        }
    }
    @discardableResult
    static func dismissAll(records: [SyncHistoryRecord], home: URL) throws -> State {
        var selection = DismissalSelection(); selection.include(records)
        return try dismiss(selection: selection, home: home, retaining: records)
    }
    @discardableResult
    static func dismiss(selection: DismissalSelection, home: URL, retaining records: [SyncHistoryRecord]? = nil) throws -> State {
        return try update(home: home, retaining: records, requiredDismissedKeys: selection.keys,
                          requiredRuns: selection.runs) { state, now in
            for digest in selection.keys { state.dismissed[digest] = now }
            for (digest, requested) in selection.runs {
                var run = state.dismissedRuns[digest] ?? DismissedRun(ranges: [], date: now)
                run.include(requested.ranges, at: now); state.dismissedRuns[digest] = run
            }
        }
    }
    @discardableResult
    static func markSeen(records: [SyncHistoryRecord], home: URL) throws -> State {
        let previous = try load(home: home)
        let requested = Set(records.filter { !previous.isRead($0) }.map { key($0.id) })
        // Unchanged, current markers need no write. Still run retention when
        // an existing marker expires, even when no new entries were seen.
        if requested.isEmpty {
            guard !previous.seen.isEmpty || !previous.seenEntries.isEmpty ||
                    !previous.dismissed.isEmpty || !previous.dismissedRuns.isEmpty else { return previous }
            let cutoff = try ElephantoHistoryRetentionPolicy.loadValidated(home: home).historyCutoff(now: Date())
            let needsPruning = previous.seen.values.contains { $0 < cutoff } ||
                previous.seenEntries.values.contains { $0 < cutoff } ||
                previous.dismissed.values.contains { $0 < cutoff } ||
                previous.dismissedRuns.values.contains { $0.date < cutoff }
            guard needsPruning else { return previous }
        }
        return try update(home: home, retaining: records, requiredSeenKeys: requested) { state, now in
            for digest in requested where state.seenEntries[digest] == nil { state.seenEntries[digest] = now }
        }
    }

    private static func key(_ value: String) -> String {
        // Avoid 64 Foundation formatter allocations per identifier during a
        // retained-history refresh. Keep the persisted SHA256 keys identical.
        let hex = Array("0123456789abcdef".utf8)
        return String(decoding: SHA256.hash(data: Data(value.utf8)).flatMap {
            [hex[Int($0 >> 4)], hex[Int($0 & 15)]]
        }, as: UTF8.self)
    }
    private static func update(home: URL, retaining records: [SyncHistoryRecord]?,
                               requiredDismissedKeys: Set<String> = [],
                               requiredSeenKeys: Set<String> = [],
                               requiredRuns: [String: DismissedRun] = [:],
                               change: (inout State, Date) -> Void) throws -> State {
        let url = file(home: home)
        try SyncHistoryStorage.validateAncestors(of: url)
        return try ElephantoLogFile.withLock(at: url) {
            var state = try load(home: home)
            let now = Date(), policy = try ElephantoHistoryRetentionPolicy.loadValidated(home: home)
            change(&state, now)
            let recordKeys = records.map { Set($0.flatMap { [key($0.id)] + ($0.notificationAliasIDs ?? []).map(key) }) } ?? []
            let runKeys = records.map { Set($0.flatMap { [key($0.runID)] + ($0.notificationAliasIDs ?? []).map(key) }) } ?? []
            let cutoff = policy.historyCutoff(now: now)
            let protectedDismissedKeys = requiredDismissedKeys.union(state.dismissed.compactMap {
                $0.value >= cutoff && recordKeys.contains($0.key) ? $0.key : nil
            })
            func ordered(_ entries: [String: Date], prioritizing retained: Set<String>) -> [(key: String, value: Date)] {
                entries.filter { $0.value >= cutoff }.sorted {
                    let left = retained.contains($0.key), right = retained.contains($1.key)
                    if left != right { return left }
                    if $0.value != $1.value { return $0.value > $1.value }
                    return $0.key < $1.key
                }.prefix(maximumIdentifiers).map { ($0.key, $0.value) }
            }
            // Prioritize the current retained snapshot when bounding state. Do
            // not interpret an empty/partial/corrupt journal read as proof that
            // previously dismissed entries or seen runs have been deleted.
            var dismissed = ordered(state.dismissed, prioritizing: recordKeys)
            var seen = ordered(state.seen, prioritizing: runKeys)
            var seenEntries = ordered(state.seenEntries, prioritizing: recordKeys.union(requiredSeenKeys))
            let protectedRunKeys = Set(requiredRuns.keys).union(state.dismissedRuns.compactMap {
                $0.value.date >= cutoff && runKeys.contains($0.key) ? $0.key : nil
            })
            var runs = state.dismissedRuns.filter { $0.value.date >= cutoff }.sorted {
                let left = protectedRunKeys.contains($0.key), right = protectedRunKeys.contains($1.key)
                if left != right { return left }
                if $0.value.date != $1.value.date { return $0.value.date > $1.value.date }
                return $0.key < $1.key
            }.prefix(maximumIdentifiers).map { ($0.key, $0.value) }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            func encoded() throws -> Data {
                state.dismissed = Dictionary(uniqueKeysWithValues: dismissed.map { ($0.key, $0.value) })
                state.seen = Dictionary(uniqueKeysWithValues: seen.map { ($0.key, $0.value) })
                state.seenEntries = Dictionary(uniqueKeysWithValues: seenEntries.map { ($0.key, $0.value) })
                state.dismissedRuns = Dictionary(uniqueKeysWithValues: runs)
                guard runs.reduce(0, { $0 + $1.1.ranges.count }) <= maximumIdentifiers else { throw POSIXError(.EFBIG) }
                return try encoder.encode(Document(dismissed: state.dismissed, seen: state.seen, seenEntries: state.seenEntries, dismissedRuns: state.dismissedRuns))
            }
            var data = try encoded()
            // One global presentation document is independent of each journal's
            // retention budget. Compact file ranges keep large syncs inexpensive.
            let budget = maximumBytes
            while data.count > budget {
                // A later refresh must not undo successful dismissals. Seen
                // markers are expendable before retained dismissal preferences.
                let removableEntries = seenEntries.reversed().prefix { !requiredSeenKeys.contains($0.key) }.count
                if removableEntries > 0 { seenEntries.removeLast(min(removableEntries, max(1, seenEntries.count / 8))) }
                else if !seen.isEmpty { seen.removeLast(max(1, seen.count / 8)) }
                else {
                    let removable = dismissed.reversed().prefix { !protectedDismissedKeys.contains($0.key) }.count
                    if removable > 0 { dismissed.removeLast(min(removable, max(1, dismissed.count / 8))) }
                    else {
                        let removableRuns = runs.reversed().prefix { !protectedRunKeys.contains($0.0) }.count
                        guard removableRuns > 0 else { throw POSIXError(.EFBIG) }
                        runs.removeLast(min(removableRuns, max(1, runs.count / 8)))
                    }
                }
                data = try encoded()
            }
            guard requiredSeenKeys.isSubset(of: Set(state.seenEntries.keys)) else { throw POSIXError(.EFBIG) }
            guard protectedDismissedKeys.isSubset(of: Set(state.dismissed.keys)) else { throw POSIXError(.EFBIG) }
            guard protectedRunKeys.isSubset(of: Set(state.dismissedRuns.keys)), requiredRuns.allSatisfy({ digest, requested in
                guard let saved = state.dismissedRuns[digest] else { return false }
                return requested.ranges.allSatisfy { range in saved.ranges.contains { $0.first <= range.first && $0.last >= range.last } }
            }) else { throw POSIXError(.EFBIG) }
            try ElephantoLogFile.write(String(decoding: data, as: UTF8.self), to: url)
            return state
        }
    }
}

/// A per-plan, cross-process journal. Every filename comes from a worker result;
/// legacy run events stay run events with unknown sizes. Nothing is inferred from
/// today's source folder or a destination's current contents.
enum SyncHistoryStore {
    static let fileName = "sync-history.jsonl"
    private struct Header: Codable { var version = 1; var startedAt: Date; var omittedRecords = 0 }
    private struct Document { var header: Header; var records: [SyncHistoryRecord] }
    struct DiagnosticReadIssue: Equatable, Sendable {
        enum Reason: String, Sendable { case sizeLimit, invalidJournal, accessOrSafety, readFailure, journalLimit }
        let journal: Int
        let reason: Reason
    }
    enum NotificationSection: Sendable { case activity, errors }
    struct NotificationMembership: Sendable, Equatable {
        var activity = Set<String>()
        var errors = Set<String>()

        mutating func insert(_ record: SyncHistoryRecord) -> Bool {
            if record.notificationNeedsAttention {
                return !activity.contains(record.id) && errors.insert(record.id).inserted
            }
            return !errors.contains(record.id) && activity.insert(record.id).inserted
        }

        subscript(section: NotificationSection) -> Set<String> {
            section == .activity ? activity : errors
        }
    }
    /// Complete retained unread membership, before either section is paged.
    /// Nil means unknown/unavailable; an empty value is an authoritative zero.
    typealias NotificationUnreadProof = NotificationMembership
    struct Snapshot: Sendable, Equatable {
        var records: [SyncHistoryRecord] = []
        var destinationRoles: [String: String] = [:]
        var recordOrigins: [String: String] = [:]
        var omittedRecords = 0
        var notificationUnreadActivity = SyncHistoryPresentationStore.UnreadSummary()
        var notificationUnreadErrors = SyncHistoryPresentationStore.UnreadSummary()
        var notificationUnreadProof: NotificationUnreadProof? = nil
        // Read and unread entries captured before paging. Never dismiss a later arrival.
        var notificationMembership = NotificationMembership()
        var unreadableFiles = 0
        var policyIssue: String? = nil
        var diagnosticReadIssues: [DiagnosticReadIssue] = []
        var diagnosticCachedJournals = 0
        var diagnosticBytesRead = 0
        var notificationHasEarlierActivity = false
        var notificationHasEarlierErrors = false
        var notificationReadIssue: String? = nil
        var notificationErrorGroups: [String: String] = [:]
        var notificationActivityCursor: NotificationCursor? {
            records.last(where: { !$0.notificationNeedsAttention }).map(NotificationCursor.init)
        }
        var notificationErrorCursor: NotificationCursor? {
            records.last(where: { $0.notificationNeedsAttention }).map(NotificationCursor.init)
        }
        func notificationRows(_ visible: [SyncHistoryRecord]) -> [SyncHistoryDisplayRow] {
            guard !notificationErrorGroups.isEmpty else {
                return SyncHistoryPresentationStore.displayRows(visible, allRecords: records, origins: recordOrigins)
            }
            var rows: [SyncHistoryDisplayRow] = [], positions: [String: Int] = [:]
            for record in visible.sorted(by: { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }) {
                let group = notificationErrorGroups[record.id] ?? record.id
                if let position = positions[group] { rows[position].records.append(record) }
                else { positions[group] = rows.count; rows.append(.init(id: group, records: [record])) }
            }
            return rows
        }
    }

    struct NotificationCursor: Sendable, Equatable {
        let date: Date
        let isRunSummary: Bool
        let id: String
        init(_ record: SyncHistoryRecord) {
            date = record.date; isRunSummary = record.isRunSummary; id = record.id
        }
        func precedes(_ record: SyncHistoryRecord) -> Bool {
            if record.date != date { return record.date < date }
            if record.isRunSummary != isRunSummary { return isRunSummary }
            return record.id > id
        }
    }

    private struct NotificationWindow {
        let activityBefore: NotificationCursor?
        let errorsBefore: NotificationCursor?
        let presentation: SyncHistoryPresentationStore.State
    }

    static func file(in logDirectory: URL) -> URL {
        ElephantoPlanHistory.file(in: ElephantoPlanHistory.root(for: ElephantoActivityHistory.file(in: logDirectory)))
            .deletingLastPathComponent().appendingPathComponent(fileName)
    }

    private static func globalControlDirectory(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Elephanto/History/Global Backup Control", isDirectory: true)
    }

    static func globalControlFile(home: URL) -> URL { file(in: globalControlDirectory(home: home)) }

    private static func globalControlIdentity(_ event: ElephantoActivityEvent) -> String? {
        guard [.elephantoPaused, .elephantoResumed].contains(event.kind) else { return nil }
        if let raw = event.globalControlTransitionID, let transition = UUID(uuidString: raw) {
            return "transition:" + transition.uuidString.lowercased() + "|" + event.kind.rawValue
        }
        // Exact legacy event identity; nearby actions are never time-bucketed.
        return "legacy:" + event.id
    }

    private static func globalControlRecordID(_ identity: String) -> String {
        "global-control:" + SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// One app-owned receipt also records transitions when no plans exist.
    /// Per-destination Activity remains an independent, unchanged audit trail.
    static func recordGlobalControl(_ event: ElephantoActivityEvent, home: URL) throws {
        guard let identity = globalControlIdentity(event) else { return }
        let url = globalControlFile(home: home)
        let policy = try ElephantoHistoryRetentionPolicy.loadValidated(home: home)
        try SyncHistoryStorage.validateAncestors(of: url)
        try ElephantoLogFile.withLock(at: url) {
            var document = try read(url) ?? Document(header: Header(startedAt: event.date), records: [])
            let id = globalControlRecordID(identity)
            guard !document.records.contains(where: { $0.id == id }) else { return }
            var record = SyncHistoryRecord(id: id, runID: id, date: event.date, planName: "Elephanto", mode: .unknown,
                destination: "", filePath: nil, sizeBytes: nil, status: .succeeded,
                detail: event.title + (event.detail.isEmpty ? "" : " · " + event.detail))
            record.controlAction = event.kind == .elephantoPaused ? .paused : .resumed
            record.globalControlIdentity = identity
            document.records.insert(record, at: 0)
            try write(document, at: url, policy: policy, now: Date())
        }
    }

    static func recordRun(in logDirectory: URL, planName: String, mode: SyncHistoryMode,
                          destination: String, status: SyncHistoryStatus, summary: String,
                          files: [SyncHistoryFile] = [], date: Date = Date(), runID: String = UUID().uuidString,
                          liveOutcome: SyncHistoryLiveOutcome? = nil,
                          diagnostic: SyncHistoryDiagnostic? = nil,
                          skipReason: SyncHistorySkipReason? = nil,
                          policy suppliedPolicy: ElephantoHistoryRetentionPolicy? = nil) throws {
        if mode == .live, status == .succeeded, liveOutcome == .unchangedCheck, files.isEmpty { return }
        let url = file(in: logDirectory)
        let policy: ElephantoHistoryRetentionPolicy
        if let suppliedPolicy { policy = suppliedPolicy }
        else if let home = ElephantoHistoryRetentionPolicy.home(for: logDirectory) { policy = try .loadValidated(home: home) }
        else { policy = .init() }
        try SyncHistoryStorage.validateAncestors(of: url)
        try ElephantoLogFile.withLock(at: url) {
            var document = try read(url) ?? Document(header: Header(startedAt: date), records: [])
            guard !document.records.contains(where: { $0.runID == runID }) else { return }
            let name = bounded(planName, bytes: 1024)
            let target = bounded(destination, bytes: 4096)
            var run = SyncHistoryRecord(id: runID, runID: runID, date: date, planName: name, mode: mode,
                destination: target, filePath: nil, sizeBytes: nil, status: status, detail: bounded(summary, bytes: 8192),
                liveOutcome: liveOutcome, diagnostic: diagnostic)
            run.skipReason = skipReason
            var additions = [run]
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var additionBytes = 256 + (try encoder.encode(run).count) + 1
            var omittedFiles = 0
            var full = false
            var seen = Set<String>()
            // Stable sequence keys preserve two distinct names, including names
            // that differ only by case on a case-sensitive source volume.
            for file in files where !file.path.isEmpty {
                if full { omittedFiles += 1; continue }
                guard seen.insert(file.path + "\0" + file.status.rawValue).inserted else { continue }
                let record = SyncHistoryRecord(id: runID + ":" + String(additions.count), runID: runID,
                    date: date, planName: name, mode: mode, destination: target,
                    filePath: bounded(file.path, bytes: 4096), sizeBytes: file.sizeBytes.map { max(0, $0) },
                    status: file.status, detail: bounded(file.detail, bytes: 4096))
                let size = try encoder.encode(record).count + 1
                guard additionBytes + size <= policy.historyMaximumBytes else {
                    full = true; omittedFiles += 1; continue
                }
                additionBytes += size; additions.append(record)
            }
            // `%l` is the recorded file length, not necessarily network bytes.
            // Measure the entire original result before retained filename rows
            // are trimmed. The journal cap cannot erase an already known total.
            // Mirror removals copy zero bytes; legacy/unknown evidence stays nil.
            if status == .succeeded,
               let bytes = completeSize(of: files, mode: mode) {
                run = SyncHistoryRecord(id: run.id, runID: run.runID, date: run.date, planName: run.planName,
                    mode: run.mode, destination: run.destination, filePath: nil, sizeBytes: bytes,
                    status: run.status, detail: run.detail,
                    runSizeKind: mode == .archive ? .archiveFile : .recordedFiles, liveOutcome: liveOutcome, diagnostic: diagnostic)
                additions[0] = run
            }
            document.header.omittedRecords = min(Int.max - omittedFiles, document.header.omittedRecords) + omittedFiles
            document.records = additions + document.records
            try write(document, at: url, policy: policy, now: Date())
        }
    }

    private static func completeSize(of files: [SyncHistoryFile], mode: SyncHistoryMode) -> Int64? {
        var seen = Set<String>(), total: Int64 = 0, recordedFile = false
        for file in files where !file.path.isEmpty {
            guard seen.insert(file.path + "\0" + file.status.rawValue).inserted else { continue }
            if file.status == .deleted {
                guard mode == .live || mode == .snapshot else { return nil }
                recordedFile = true
                continue
            }
            guard file.status == .succeeded, let bytes = file.sizeBytes, bytes >= 0 else { return nil }
            let (sum, overflow) = total.addingReportingOverflow(bytes)
            guard !overflow else { return nil }
            total = sum; recordedFile = true
        }
        return recordedFile ? total : nil
    }

    /// Hide only proven routine checks. Retained journals remain unchanged, and
    /// conflicting actual file evidence always wins over an unchanged marker.
    static func excludingRoutineLiveChecks(_ records: [SyncHistoryRecord]) -> [SyncHistoryRecord] {
        let fileRuns = Set(records.lazy.filter { !$0.isRunSummary }.map(\.runID))
        return records.filter { record in
            guard record.isRunSummary, record.mode == .live, record.status == .succeeded,
                  record.sizeBytes == nil, !fileRuns.contains(record.runID) else { return true }
            switch record.liveOutcome {
            case .changes, .recovery: return true
            case .unchangedCheck: return false
            case nil:
                return record.runSizeKind != nil
                    || record.detail != "Source and destination match. No file changes were needed."
            }
        }
    }

    /// Parse the exact rsync byte stream, before UTF-8 decoding. Older macOS
    /// rsync can escape just one byte of a Unicode filename and leaves literal
    /// tabs in `%n`. Deletion rows ignore the configured output format.
    static func rsyncFiles(from output: Data) -> [SyncHistoryFile] {
        var records: [SyncHistoryFile] = []
        let deletionPrefix = Array("*deleting ".utf8)
        for line in output.split(separator: 10, omittingEmptySubsequences: false) {
            if line.starts(with: deletionPrefix) {
                let path = decodeRsyncName(Array(line.dropFirst(deletionPrefix.count)))
                guard !path.isEmpty, !path.hasSuffix("/") else { continue }
                records.append(SyncHistoryFile(path: path, sizeBytes: nil, status: .deleted))
                continue
            }
            let fields = line.split(separator: 9, maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3 else { continue }
            let item = String(decoding: fields[0], as: UTF8.self)
            guard item.hasPrefix("<f") || item.hasPrefix(">f") || item.hasPrefix("cL"),
                  let size = Int64(String(decoding: fields[1], as: UTF8.self)), size >= 0 else { continue }
            let path = decodeRsyncName(Array(fields[2]))
            guard !path.isEmpty, path != ".", path != "./", !path.hasSuffix("/") else { continue }
            records.append(SyncHistoryFile(path: path, sizeBytes: size, status: .succeeded))
        }
        return records
    }

    /// A failed process supplies file rows only when rsync explicitly identifies
    /// the failed operation and path. Summary errors remain run-level.
    static func rsyncErrors(from output: Data, source: String, destination: String) -> [SyncHistoryFile] {
        let operations = ["send_files failed to open ", "mkstemp ", "open ", "unlink ", "link_stat ", "stat "]
        var seen = Set<String>()
        var result: [SyncHistoryFile] = []
        for raw in output.split(separator: 10) {
            let line = decodeRsyncName(Array(raw))
            // macOS openrsync names failed checksum reads without quotes. The
            // PID prefix, known operation suffix, and configured root together
            // distinguish a real path from a free-form error summary.
            if line.hasPrefix("rsync("), let prefix = line.range(of: "): error: ") {
                let pid = line[line.index(line.startIndex, offsetBy: 6)..<prefix.lowerBound]
                let payload = String(line[prefix.upperBound...])
                if !pid.isEmpty, pid.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                   let operation = payload.range(of: ": hash_file_by_path: ", options: .backwards),
                   !payload[operation.upperBound...].isEmpty {
                    let absolute = String(payload[..<operation.lowerBound])
                    for base in [source, destination] where !base.isEmpty {
                        let root = base.hasSuffix("/") ? base : base + "/"
                        guard absolute.hasPrefix(root) else { continue }
                        let path = String(absolute.dropFirst(root.count))
                        if !path.isEmpty, seen.insert(path).inserted {
                            result.append(SyncHistoryFile(path: path, sizeBytes: nil, status: .failed, detail: line))
                        }
                        break
                    }
                }
                continue
            }
            guard line.hasPrefix("rsync:") else { continue }
            for operation in operations {
                guard let start = line.range(of: operation + "\"") else { continue }
                let endings = ["\": ", "\" failed: "].compactMap { line.range(of: $0, options: .backwards) }
                guard let end = endings.max(by: { $0.lowerBound < $1.lowerBound }),
                      start.upperBound <= end.lowerBound else { continue }
                let explanation = String(line[end.upperBound...])
                guard !explanation.isEmpty else { continue }
                var path = String(line[start.upperBound..<end.lowerBound])
                guard !path.isEmpty else { continue }
                for base in [source, destination] where !base.isEmpty {
                    let prefix = base.hasSuffix("/") ? base : base + "/"
                    if path.hasPrefix(prefix) { path = String(path.dropFirst(prefix.count)); break }
                }
                guard !path.isEmpty, seen.insert(path).inserted else { break }
                result.append(SyncHistoryFile(path: path, sizeBytes: nil, status: .failed, detail: line))
                break
            }
        }
        return result
    }

    static func rsyncFiles(from output: String) -> [SyncHistoryFile] { rsyncFiles(from: Data(output.utf8)) }

    /// Destructive selections reject undecodable names instead of targeting a
    /// different filename through lossy UTF-8 replacement characters.
    static func rsyncNameForMutation(_ bytes: [UInt8]) -> String? {
        String(bytes: decodeRsyncNameBytes(bytes), encoding: .utf8)
    }

    private static func decodeRsyncName(_ bytes: [UInt8]) -> String {
        String(decoding: decodeRsyncNameBytes(bytes), as: UTF8.self)
    }

    private static func decodeRsyncNameBytes(_ bytes: [UInt8]) -> [UInt8] {
        var decoded: [UInt8] = []
        var index = 0
        while index < bytes.count {
            if index + 4 < bytes.count, bytes[index] == 92, bytes[index + 1] == 35,
               bytes[(index + 2)...(index + 4)].allSatisfy({ $0 >= 48 && $0 <= 55 }) {
                let value = Int(bytes[index + 2] - 48) * 64 + Int(bytes[index + 3] - 48) * 8 + Int(bytes[index + 4] - 48)
                if value <= 255 { decoded.append(UInt8(value)); index += 5; continue }
            }
            decoded.append(bytes[index]); index += 1
        }
        return decoded
    }

    static func liveTimelineDetail(files: [SyncHistoryFile], maximumFiles: Int = 12) -> String {
        let names = files.filter { !$0.path.isEmpty }
        guard !names.isEmpty else { return "" }
        let shown = names.prefix(max(1, maximumFiles))
        let lines = shown.map { file in
            (file.status == .deleted ? "Removed: " : file.status == .failed ? "Failed: " : "Mirrored: ") + file.path
        }
        return "\n" + lines.joined(separator: "\n")
            + (names.count > shown.count ? "\n\(names.count) file changes. Open Sync History for the retained file list." : "")
    }

    /// Bulk dismissal covers one section, including rows outside the current
    /// display pages. Read bounded pages into exact compact run/file selections,
    /// validate every page, then persist once. A partial/unreadable set cannot
    /// produce a partial success, and no date watermark can hide future events.
    static func dismissAllNotifications(in directories: [URL], home: URL, section: NotificationSection,
                                        matching ids: Set<String>? = nil, excludingJournalPaths: Set<String> = []) throws -> SyncHistoryPresentationStore.State {
        var selection = SyncHistoryPresentationStore.DismissalSelection()
        var before: NotificationCursor?
        let errors = section == .errors
        let now = Date()
        repeat {
            guard !Task.isCancelled else { throw CancellationError() }
            let snapshot = load(in: directories, home: home, limit: 100_000, now: now,
                notificationWindow: .init(activityBefore: errors ? nil : before, errorsBefore: errors ? before : nil,
                                          presentation: .init()),
                excludingJournalPaths: excludingJournalPaths)
            guard snapshot.unreadableFiles == 0, snapshot.policyIssue == nil else { throw POSIXError(.EIO) }
            selection.include(snapshot.records.filter {
                $0.notificationNeedsAttention == errors && (ids?.contains($0.id) ?? true)
            })
            let hasEarlier = errors ? snapshot.notificationHasEarlierErrors : snapshot.notificationHasEarlierActivity
            if !hasEarlier { break }
            guard let next = errors ? snapshot.notificationErrorCursor : snapshot.notificationActivityCursor,
                  next != before else { throw POSIXError(.EIO) }
            before = next
        } while true
        guard !Task.isCancelled else { throw CancellationError() }
        return try SyncHistoryPresentationStore.dismiss(selection: selection, home: home)
    }

    static func loadNotifications(in directories: [URL], home: URL, limit: Int = 20_000, now: Date = Date(),
                                  activityBefore: NotificationCursor? = nil, errorsBefore: NotificationCursor? = nil,
                                  excludingJournalPaths: Set<String> = []) -> Snapshot {
        let presentation: SyncHistoryPresentationStore.State
        var issue: String?
        do { presentation = try SyncHistoryPresentationStore.load(home: home) }
        catch { presentation = .init(); issue = "Notification display settings could not be read. " + error.localizedDescription }
        var snapshot = load(in: directories, home: home, limit: min(limit, 20_000), now: now,
            notificationWindow: .init(activityBefore: activityBefore, errorsBefore: errorsBefore, presentation: presentation),
            excludingJournalPaths: excludingJournalPaths)
        snapshot.notificationReadIssue = issue
        if issue != nil { snapshot.notificationUnreadProof = nil }
        return snapshot
    }

    static func load(in directories: [URL], home: URL? = nil, limit: Int = 20_000, now: Date = Date()) -> Snapshot {
        load(in: directories, home: home, limit: limit, now: now, notificationWindow: nil)
    }

    private static func load(in directories: [URL], home: URL?, limit: Int, now: Date,
                             notificationWindow: NotificationWindow?, excludingJournalPaths: Set<String> = []) -> Snapshot {
        var result = Snapshot()
        let excludedJournals = Set(excludingJournalPaths.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path })
        let globalJournalIdentity = home.map { globalControlFile(home: $0).resolvingSymlinksInPath().standardizedFileURL.path }
        let policy: ElephantoHistoryRetentionPolicy
        if let home {
            do { policy = try .loadValidated(home: home) }
            catch {
                // A broken policy must not silently hide previously retained
                // entries according to a guessed default retention setting.
                policy = .init(historyDays: 3650, historyMaximumBytes: 64 * 1024 * 1024)
                result.policyIssue = ElephantoHistoryRetentionPolicy.loadError(home: home)
            }
        } else { policy = .init() }
        var sources: [URL: Set<URL>] = [:]
        for directory in directories { sources[file(in: directory), default: []].insert(directory) }
        // Activity-only lanes can survive an older worker or a removed plan.
        // Discover both app-owned stores and reconcile their durable aliases.
        if let home {
            let roots = [home.appendingPathComponent("Library/Application Support/Elephanto/History"),
                         home.appendingPathComponent("Library/Logs/Elephanto")]
            for root in roots {
                guard (try? SyncHistoryStorage.validateAncestors(of: root.appendingPathComponent(".history-probe"))) != nil,
                      let enumerator = FileManager.default.enumerator(at: root,
                        includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey],
                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                for case let url as URL in enumerator {
                    guard !Task.isCancelled else { return result }
                    guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey]),
                          values.isSymbolicLink != true else { continue }
                    if url.lastPathComponent.contains("_bkp") {
                        if values.isDirectory == true { enumerator.skipDescendants() }
                        continue
                    }
                    guard values.isRegularFile == true,
                          [fileName, ElephantoPlanHistory.fileName, ElephantoActivityHistory.fileName].contains(url.lastPathComponent) else { continue }
                    let directory = url.deletingLastPathComponent()
                    sources[file(in: directory), default: []].insert(directory)
                }
            }
        }
        if let home {
            let globalURL = globalControlFile(home: home)
            if notificationWindow != nil { sources[globalURL, default: []].insert(globalControlDirectory(home: home)) }
            else { sources.removeValue(forKey: globalURL) }
        }
        let cap = max(1, min(limit, 100_000))
        var globalNotifications: [String: SyncHistoryRecord] = [:]
        var globalAliases: [String: Set<String>] = [:]
        var unreadProof = NotificationUnreadProof()
        for (url, lanes) in sources.sorted(by: { $0.key.path < $1.key.path }) {
            guard !Task.isCancelled else { return result }
            let journalIdentity = url.resolvingSymlinksInPath().standardizedFileURL.path
            let excludedPlanJournal = notificationWindow != nil && journalIdentity != globalJournalIdentity
                && excludedJournals.contains(journalIdentity)
            let document: Document?
            do { document = try read(url) }
            catch {
                // An excluded plan cannot invalidate proof for the eligible
                // namespace. A visible/global read failure remains authoritative.
                if excludedPlanJournal { continue }
                document = nil; result.unreadableFiles += 1
            }
            var structured = document?.records.filter { $0.date >= policy.historyCutoff(now: now) } ?? []
            if let document, !excludedPlanJournal {
                result.omittedRecords = saturatingCount(result.omittedRecords, adding: document.header.omittedRecords)
            }
            var activity: [SyncHistoryRecord] = []
            var recoveryDates: [String: [Date]] = [:]
            var importedJournals = Set<URL>(), importedActivity = Set<String>()
            for directory in lanes.sorted(by: { $0.path < $1.path }) {
                // A rejected structured path must not reach the legacy reader,
                // whose one-time import can create a plan journal. Verify the
                // lane itself before following context or Activity paths.
                do { try SyncHistoryStorage.validateAncestors(of: directory.appendingPathComponent(".history-probe")) }
                catch { if !excludedPlanJournal { result.unreadableFiles += 1 }; continue }
                let activityURL = ElephantoActivityHistory.file(in: directory)
                let context = ElephantoLogContext.load(in: directory)
                let planRoot = ElephantoPlanHistory.root(for: activityURL)
                let journal = ElephantoPlanHistory.file(in: planRoot)
                let legacy: [(ElephantoActivityEvent, String, String, String, String?)]
                if context != nil || FileManager.default.fileExists(atPath: journal.path) {
                    guard importedJournals.insert(journal).inserted else { continue }
                    do {
                        let entries = try ElephantoPlanHistory.records(in: planRoot)
                        let byDestination = Dictionary(grouping: entries, by: \.destination).mapValues { $0.sorted { $0.event.date < $1.event.date } }
                        for record in structured {
                            // Use the role recorded at the event time, never today's
                            // selected destination or a folder-name guess.
                            let history = byDestination[record.destination] ?? []
                            var low = 0, high = history.count
                            while low < high {
                                let mid = (low + high) / 2
                                if history[mid].event.date <= record.date { low = mid + 1 } else { high = mid }
                            }
                            let role = low > 0 ? history[low - 1].role : nil
                            if let role, ["Primary", "Secondary"].contains(role) { result.destinationRoles[record.id] = role }
                        }
                        legacy = entries.map {
                            ($0.event, URL(fileURLWithPath: $0.source).lastPathComponent, $0.destination, url.path, $0.role)
                        }
                    } catch { if !excludedPlanJournal { result.unreadableFiles += 1 }; continue }
                } else {
                    let origin = ElephantoActivityHistory.durableFile(for: activityURL) ?? activityURL
                    legacy = ElephantoActivityHistory.load(from: activityURL).map { ($0, "Earlier Elephanto", "", origin.path, nil) }
                }
                // Compact before dismissals/unread accounting so hiding the
                // current hold cannot resurrect an older update on refresh.
                // Each source journal, destination and recorded role is separate.
                let compactLegacy = Dictionary(grouping: legacy, by: { $0.3 + "\0" + $0.2 + "\0" + ($0.4 ?? "") })
                    .values.flatMap { lane in
                        let kept = Set(ElephantoHistoryPresentation.compactArchiveHolds(lane.map { $0.0 }).map(\.id))
                        return lane.filter { kept.contains($0.0.id) }
                    }
                for (event, plan, destination, origin, role) in compactLegacy where event.date >= policy.historyCutoff(now: now) {
                    if [.sourceRecovered, .destinationRecovered, .sourceAccessRestored, .destinationAccessRestored].contains(event.kind) {
                        recoveryDates[plan + "\0" + destination, default: []].append(event.date)
                    }
                    if event.kind == .dailySyncSucceeded, event.title == "Elephanto Live Verified",
                       event.detail == "Source and destination match. No file changes were needed." { continue }
                    guard let status = legacyStatus(event.kind) else { continue }
                    let mode: SyncHistoryMode = [.backupRefreshSucceeded, .archiveUnchanged, .archiveNotNeeded].contains(event.kind) ? .archive
                        : event.title.localizedCaseInsensitiveContains("archiv") ? .archive
                        : event.title.contains("Live") ? .live : event.title.contains("Snapshot") ? .snapshot : .unknown
                    let id = "legacy:" + origin + ":" + destination + ":" + event.id
                    guard importedActivity.insert(id).inserted else { continue }
                    var record = SyncHistoryRecord(id: id, runID: id, date: event.date,
                        planName: plan, mode: mode, destination: destination, filePath: nil, sizeBytes: nil,
                        status: status, detail: event.title + (event.detail.isEmpty ? "" : " · " + event.detail))
                    if let notice = SyncHistoryDiagnostic.Notice(rawValue: event.kind.rawValue) {
                        record.diagnostic = .init(notice: notice)
                    }
                    if notificationWindow != nil { record.globalControlIdentity = globalControlIdentity(event) }
                    if event.kind == .elephantoPaused { record.controlAction = .paused }
                    if event.kind == .elephantoResumed { record.controlAction = .resumed }
                    if event.kind == .schedulePaused { record.controlAction = .schedulePaused }
                    if event.kind == .scheduleResumed { record.controlAction = .scheduleResumed }
                    if event.kind == .scheduleStopped { record.controlAction = .scheduleStopped }
                    if event.kind == .skipScheduled { record.controlAction = .skipScheduled }
                    if event.kind == .skipCancelled { record.controlAction = .skipCancelled }
                    if event.kind == .automaticRunDelayed, event.title == "Scheduled archive started late" { record.controlAction = .archiveStartedLate }
                    if event.kind == .automaticRunResumed, event.title == "Archival Resumed" { record.controlAction = .archiveResumed }
                    if event.kind == .archiveUnchanged { record.skipReason = .unchangedArchive }
                    if event.kind == .automaticRunDelayed, event.title == "Archival On Hold" { record.controlAction = .archiveOnHold }
                    if event.kind == .automaticRunResumed, event.title == "Archival Retrying" { record.controlAction = .archiveRetrying }
                    if let role, ["Primary", "Secondary"].contains(role) { result.destinationRoles[record.id] = role }
                    activity.append(record)
                }
            }
            // Earlier writers did not distinguish quiet checks from the first
            // successful run after a recorded folder/access recovery. Consume
            // each positive recovery boundary with the first succeeding Live
            // run in that exact plan/destination, including changed runs.
            recoveryDates = recoveryDates.mapValues { $0.sorted() }
            var recoveryPositions: [String: Int] = [:]
            var completions: [(record: SyncHistoryRecord, index: Int?)] = structured.enumerated().compactMap { entry in
                let (index, record) = entry
                guard record.isRunSummary, record.mode == .live, record.status == .succeeded else { return nil }
                return (record, index)
            }
            // An actual Activity completion may predate structured recording.
            // It resolves the same boundary without promoting a later quiet poll.
            completions += activity.filter { $0.mode == .live && $0.status == .succeeded }.map { ($0, nil) }
            completions.sort { $0.record.date == $1.record.date ? $0.record.id < $1.record.id : $0.record.date < $1.record.date }
            for completion in completions {
                let key = completion.record.planName + "\0" + completion.record.destination
                guard let dates = recoveryDates[key] else { continue }
                var position = recoveryPositions[key, default: 0]
                var recovered = false
                while position < dates.count, dates[position] <= completion.record.date {
                    position += 1; recovered = true
                }
                recoveryPositions[key] = position
                if recovered, let index = completion.index, structured[index].liveOutcome == nil {
                    structured[index].liveOutcome = .recovery
                }
            }
            structured = excludingRoutineLiveChecks(structured)
            // Presence of a structured journal does not prove that every later
            // worker/controller result reached it. Suppress only matched runs.
            let unmatched = unmatchedActivity(activity, structured: structured)
            var sourceRecords = structured + unmatched
            if notificationWindow != nil {
                sourceRecords.removeAll { record in
                    guard record.controlAction == .paused || record.controlAction == .resumed,
                          let identity = record.globalControlIdentity else { return false }
                    let id = globalControlRecordID(identity)
                    globalAliases[id, default: []].insert(record.id)
                    if globalNotifications[id] == nil || record.id == id {
                        var canonical = SyncHistoryRecord(id: id, runID: id, date: record.date,
                            planName: "Elephanto", mode: .unknown, destination: "", filePath: nil,
                            sizeBytes: nil, status: record.status, detail: record.detail)
                        canonical.controlAction = record.controlAction
                        canonical.globalControlIdentity = identity
                        globalNotifications[id] = canonical
                    }
                    return true
                }
            }
            // Promote app-wide Pause/Resume aliases above before excluding a
            // hidden plan journal. Apply visibility before paging, unread proof
            // and bulk-dismiss selection, not as a post-count UI filter. Home
            // autodiscovery may rediscover this source, but cannot undo this gate.
            if excludedPlanJournal { sourceRecords.removeAll() }
            if let window = notificationWindow {
                // Keep recovery boundaries from the full journal when an error
                // page omits successful rows. Separate caps stop file traffic
                // from displacing undismissed failures in the other section.
                let failures = sourceRecords.filter { $0.notificationNeedsAttention }
                let origin = SHA256.hash(data: Data(url.path.utf8)).map { String(format: "%02x", $0) }.joined()
                for row in SyncHistoryPresentationStore.displayRows(failures, allRecords: sourceRecords) {
                    for record in row.records { result.notificationErrorGroups[record.id] = origin + ":" + row.id }
                }
                let allVisible = SyncHistoryPresentationStore.compactRows(window.presentation.visibleRecords(sourceRecords))
                    .filter { result.notificationMembership.insert($0) }
                let unread = allVisible.filter { !window.presentation.isRead($0) }
                for record in unread {
                    if record.notificationNeedsAttention { unreadProof.errors.insert(record.id) }
                    else { unreadProof.activity.insert(record.id) }
                }
                // Totals and membership use the same exact IDs and classifier.
                result.notificationUnreadActivity.count = unreadProof.activity.count
                result.notificationUnreadErrors.count = unreadProof.errors.count
                result.notificationUnreadErrors.hasErrors = !unreadProof.errors.isEmpty
                let visible = allVisible.filter { record in
                    let cursor = record.notificationNeedsAttention ? window.errorsBefore : window.activityBefore
                    return cursor?.precedes(record) ?? true
                }
                result.records += visible
                for record in visible { result.recordOrigins[record.id] = url.path }
                result.records.sort(by: newestFirst)
                let errors = result.records.filter { $0.notificationNeedsAttention }
                let activity = result.records.filter { !$0.notificationNeedsAttention }
                result.notificationHasEarlierErrors = result.notificationHasEarlierErrors || errors.count > cap
                result.notificationHasEarlierActivity = result.notificationHasEarlierActivity || activity.count > cap
                result.records = (Array(errors.prefix(cap)) + Array(activity.prefix(cap))).sorted(by: newestFirst)
                let kept = Set(result.records.map(\.id))
                result.recordOrigins = result.recordOrigins.filter { kept.contains($0.key) }
                result.notificationErrorGroups = result.notificationErrorGroups.filter { kept.contains($0.key) }
                continue
            }
            result.records += sourceRecords
            for record in sourceRecords { result.recordOrigins[record.id] = url.path }
            result.records.sort(by: newestFirst)
            if result.records.count > cap {
                result.omittedRecords = saturatingCount(result.omittedRecords, adding: result.records.count - cap)
                result.records = Array(result.records.prefix(cap))
            }
        }
        if let window = notificationWindow {
            let controls = globalNotifications.map { id, value in
                var record = value
                record.notificationAliasIDs = (globalAliases[id] ?? []).filter { $0 != id }.sorted()
                return record
            }
            let visibleControls = window.presentation.visibleRecords(controls).filter { result.notificationMembership.insert($0) }
            for record in visibleControls where !window.presentation.isRead(record) { unreadProof.activity.insert(record.id) }
            result.notificationUnreadActivity.count = unreadProof.activity.count
            result.records += visibleControls.filter { window.activityBefore?.precedes($0) ?? true }
            result.records.sort(by: newestFirst)
            let errors = result.records.filter { $0.notificationNeedsAttention }
            let activity = result.records.filter { !$0.notificationNeedsAttention }
            result.notificationHasEarlierActivity = result.notificationHasEarlierActivity || activity.count > cap
            result.records = (Array(errors.prefix(cap)) + Array(activity.prefix(cap))).sorted(by: newestFirst)
            let kept = Set(result.records.map(\.id))
            result.recordOrigins = result.recordOrigins.filter { kept.contains($0.key) }
            result.destinationRoles = result.destinationRoles.filter { kept.contains($0.key) }
        }
        if notificationWindow != nil, result.unreadableFiles == 0, result.policyIssue == nil, !Task.isCancelled {
            result.notificationUnreadProof = unreadProof
        }
        return result
    }

    private static func unmatchedActivity(_ activity: [SyncHistoryRecord], structured: [SyncHistoryRecord]) -> [SyncHistoryRecord] {
        struct Candidate {
            let activity: Int
            let runID: String
            let supportingRunID: String?
            let distance: TimeInterval
            let named: Bool
        }
        let summaries = structured.filter(\.isRunSummary).sorted { $0.date < $1.date }
        guard !summaries.isEmpty else { return activity }
        var fileEvidence: [String: Set<String>] = [:]
        for record in structured {
            if let path = record.filePath {
                fileEvidence[record.runID, default: []].insert(record.status.rawValue + "\0" + path)
            }
        }
        var candidates: [Candidate] = []
        // Independent completion timestamps differ slightly; a journal's first
        // timestamp is never a blanket cutoff. Bound reconciliation work too.
        let tolerance: TimeInterval = 1
        let maximumComparisons = 250_000
        var comparisons = 0
        for (index, event) in activity.enumerated() {
            // A global user action is not a worker completion, even when a
            // nearby run succeeded in this same destination within one second.
            guard event.controlAction == nil, event.diagnostic?.notice == nil else { continue }
            var named: [String] = []
            var detail = event.detail
            for label in ["Mirrored: ", "Removed: ", "Failed: "] {
                detail = detail.replacingOccurrences(of: " " + label, with: "\n" + label)
            }
            for line in detail.components(separatedBy: .newlines) {
                for (prefix, status) in [("Mirrored: ", SyncHistoryStatus.succeeded), ("Removed: ", .deleted), ("Failed: ", .failed)] {
                    if line.hasPrefix(prefix) { named.append(status.rawValue + "\0" + String(line.dropFirst(prefix.count))) }
                }
            }
            var lower = 0, upper = summaries.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if summaries[middle].date < event.date.addingTimeInterval(-tolerance) { lower = middle + 1 }
                else { upper = middle }
            }
            var mirror: SyncHistoryRecord?
            if event.mode == .archive, event.status == .succeeded, !named.isEmpty,
               event.detail.contains(ElephantoSyncResult.changedDetail) {
                // A created safety archive and its following mirror are two
                // structured operations but share one Activity completion. The
                // file names belong to the mirror, not the archive artifact.
                var index = lower
                while index < summaries.count, summaries[index].date <= event.date.addingTimeInterval(tolerance),
                      comparisons < maximumComparisons {
                    comparisons += 1
                    let possible = summaries[index]
                    if possible.mode == .live, possible.status == .succeeded,
                       possible.planName == event.planName, possible.destination == event.destination,
                       possible.detail == "The destination safety refresh completed.",
                       named.allSatisfy({ fileEvidence[possible.runID]?.contains($0) == true }),
                       mirror.map({ abs(possible.date.timeIntervalSince(event.date)) < abs($0.date.timeIntervalSince(event.date)) }) ?? true {
                        mirror = possible
                    }
                    index += 1
                }
            }
            var cursor = lower
            while cursor < summaries.count, summaries[cursor].date <= event.date.addingTimeInterval(tolerance),
                  comparisons < maximumComparisons {
                comparisons += 1
                let summary = summaries[cursor]
                if summary.planName == event.planName, summary.destination == event.destination,
                   summary.status == event.status, summary.mode == event.mode || event.mode == .unknown {
                    if named.allSatisfy({ fileEvidence[summary.runID]?.contains($0) == true }) {
                        candidates.append(Candidate(activity: index, runID: summary.runID, supportingRunID: nil,
                            distance: abs(summary.date.timeIntervalSince(event.date)), named: !named.isEmpty))
                    } else if summary.mode == .archive, summary.status == .succeeded,
                              summary.detail == "A new archive was created and verified.",
                              fileEvidence[summary.runID]?.isEmpty == false,
                              let mirror, mirror.date >= summary.date {
                        candidates.append(Candidate(activity: index, runID: summary.runID, supportingRunID: mirror.runID,
                            distance: max(abs(summary.date.timeIntervalSince(event.date)), abs(mirror.date.timeIntervalSince(event.date))), named: true))
                    }
                }
                cursor += 1
            }
            if comparisons == maximumComparisons { break }
        }
        candidates.sort {
            if $0.named != $1.named { return $0.named }
            if $0.distance != $1.distance { return $0.distance < $1.distance }
            if $0.activity != $1.activity { return $0.activity < $1.activity }
            return $0.runID < $1.runID
        }
        var matchedActivity = Set<Int>(), matchedRuns = Set<String>()
        for candidate in candidates where !matchedActivity.contains(candidate.activity) && !matchedRuns.contains(candidate.runID)
            && (candidate.supportingRunID.map({ !matchedRuns.contains($0) }) ?? true) {
            matchedActivity.insert(candidate.activity); matchedRuns.insert(candidate.runID)
            if let supporting = candidate.supportingRunID { matchedRuns.insert(supporting) }
        }
        return activity.enumerated().filter { !matchedActivity.contains($0.offset) }.map(\.element)
    }

    private static func saturatingCount(_ current: Int, adding count: Int) -> Int {
        guard count > 0 else { return current }
        return current > Int.max - count ? Int.max : current + count
    }

    private static func newestFirst(_ left: SyncHistoryRecord, _ right: SyncHistoryRecord) -> Bool {
        if left.date != right.date { return left.date > right.date }
        if left.isRunSummary != right.isRunSummary { return left.isRunSummary }
        return left.id < right.id
    }

    static func enforce(at url: URL, policy: ElephantoHistoryRetentionPolicy, now: Date = Date()) throws {
        try SyncHistoryStorage.validateAncestors(of: url)
        try ElephantoLogFile.withLock(at: url) {
            if let document = try read(url) { try write(document, at: url, policy: policy, now: now) }
        }
    }

    private static func legacyStatus(_ kind: ElephantoActivityEvent.Kind) -> SyncHistoryStatus? {
        switch kind {
        case .dailySyncSucceeded, .manualBackupSucceeded, .backupRefreshSucceeded, .elephantoPaused, .elephantoResumed, .automaticRunResumed,
             .schedulePaused, .scheduleResumed, .scheduleStopped, .skipScheduled, .skipCancelled: .succeeded
        case .backupFailed: .failed
        case .sourceRecovered, .destinationRecovered, .sourceAccessRestored, .destinationAccessRestored: .succeeded
        case .automaticRunSkipped, .automaticRunDelayed, .archiveUnchanged, .archiveNotNeeded,
             .sourceUnavailable, .destinationUnavailable, .sourceAccessDenied, .destinationAccessDenied: .skipped
        default: nil
        }
    }

    /// Dashboard copy accounting reads only the configured plan journal. Unlike
    /// general history loading, this never seeds/imports legacy logs or writes a
    /// lock, receipt, retention update or presentation preference.
    static func copiedSnapshot(in directory: URL, since: Date, through: Date,
                               limit: Int = 100_000) -> (snapshot: Snapshot, coverageStart: Date?) {
        var snapshot = Snapshot()
        let url = file(in: directory)
        let policy: ElephantoHistoryRetentionPolicy
        if let home = ElephantoHistoryRetentionPolicy.home(for: directory) {
            do { policy = try .loadValidated(home: home) }
            catch {
                snapshot.policyIssue = "History retention settings could not be read."
                policy = .init(retentionDays: 3650, maximumBytes: 64 * 1024 * 1024)
            }
        } else { policy = .init() }
        do {
            guard let document = try read(url, maximumBytes: 64 * 1024 * 1024) else { return (snapshot, nil) }
            let cutoff = max(since, policy.historyCutoff(now: through))
            let records = document.records.filter { $0.date >= cutoff && $0.date <= through }.sorted(by: newestFirst)
            let bounded = max(1, min(limit, 100_000))
            snapshot.records = Array(records.prefix(bounded))
            snapshot.omittedRecords = saturatingCount(document.header.omittedRecords,
                adding: max(0, records.count - bounded))
            snapshot.recordOrigins = Dictionary(snapshot.records.map { ($0.id, url.standardizedFileURL.path) },
                uniquingKeysWith: { first, _ in first })
            return (snapshot, max(document.header.startedAt, policy.historyCutoff(now: through)))
        } catch {
            snapshot.unreadableFiles = 1
            return (snapshot, nil)
        }
    }

    /// Read only known journals. Never imports legacy logs or repairs history.
    static func diagnosticSnapshot(in directories: [URL]) -> Snapshot {
        var result = Snapshot()
        let urls = Array(Set(directories.map { file(in: $0) }))
            .sorted { $0.path < $1.path }
        result.unreadableFiles = max(0, urls.count - 16)
        for index in 16..<max(16, min(urls.count, 24)) {
            result.diagnosticReadIssues.append(.init(journal: index + 1, reason: .journalLimit))
        }
        for (index, url) in urls.prefix(16).enumerated() {
            do {
                if let document = try diagnosticDocument(url, statistics: &result) {
                    result.records.append(contentsOf: document.records)
                    result.omittedRecords = min(Int.max - document.header.omittedRecords, result.omittedRecords)
                        + document.header.omittedRecords
                }
            } catch {
                result.unreadableFiles += 1
                let reason: DiagnosticReadIssue.Reason
                if let error = error as? POSIXError {
                    reason = error.code == .EFBIG ? .sizeLimit : error.code == .EACCES ? .accessOrSafety : error.code == .EINVAL ? .invalidJournal : .readFailure
                } else { reason = error is DecodingError ? .invalidJournal : .readFailure }
                result.diagnosticReadIssues.append(.init(journal: index + 1, reason: reason))
            }
        }
        var seen = Set<String>()
        result.records = result.records.sorted(by: newestFirst).filter { seen.insert($0.id).inserted }
        result.omittedRecords = min(Int.max - max(0, result.records.count - 100), result.omittedRecords)
            + max(0, result.records.count - 100)
        result.records = Array(result.records.prefix(100))
        return result
    }

    private final class CachedDiagnostic: NSObject {
        let revision: String
        let document: Document
        init(revision: String, document: Document) { self.revision = revision; self.document = document }
    }
    private final class DiagnosticCache: @unchecked Sendable {
        let entries = NSCache<NSURL, CachedDiagnostic>()
        init() { entries.countLimit = 16; entries.totalCostLimit = 32 * 1024 * 1024 }
    }
    private static let diagnosticCache = DiagnosticCache()
    private static func diagnosticStamp(_ url: URL) throws -> (revision: String, bytes: Int)? {
        try SyncHistoryStorage.validateAncestors(of: url)
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(.EIO)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1 else { throw POSIXError(.EACCES) }
        guard info.st_size >= 0 else { throw POSIXError(.EINVAL) }
        guard info.st_size <= 2 * 1024 * 1024 else { throw POSIXError(.EFBIG) }
        let revision = "\(info.st_dev)|\(info.st_ino)|\(info.st_size)|\(info.st_mode)|\(info.st_uid)|\(info.st_nlink)|\(info.st_mtimespec.tv_sec)|\(info.st_mtimespec.tv_nsec)|\(info.st_ctimespec.tv_sec)|\(info.st_ctimespec.tv_nsec)"
        return (revision, Int(info.st_size))
    }
    /// Cache only run summaries, never file lists. Revalidate identity, size,
    /// ownership, link count and both timestamps before every cache hit.
    private static func diagnosticDocument(_ url: URL, statistics: inout Snapshot) throws -> Document? {
        guard let before = try diagnosticStamp(url) else { return nil }
        if let cached = diagnosticCache.entries.object(forKey: url as NSURL), cached.revision == before.revision {
            statistics.diagnosticCachedJournals += 1
            return cached.document
        }
        guard var document = try read(url, maximumBytes: 2 * 1024 * 1024) else { return nil }
        statistics.diagnosticBytesRead += before.bytes
        guard try diagnosticStamp(url)?.revision == before.revision else { throw POSIXError(.EBUSY) }
        document.records = document.records.filter(\.isRunSummary)
        diagnosticCache.entries.setObject(CachedDiagnostic(revision: before.revision, document: document),
            forKey: url as NSURL, cost: before.bytes + document.records.count * 256)
        return document
    }

    private static func read(_ url: URL, maximumBytes: Int = 128 * 1024 * 1024) throws -> Document? {
        guard let bytes = try SyncHistoryStorage.readIfPresent(url, maximumBytes: maximumBytes) else { return nil }
        guard !bytes.isEmpty else { throw POSIXError(.EINVAL) }
        let lines = bytes.split(separator: 10)
        guard let first = lines.first else { throw POSIXError(.EINVAL) }
        let decoder = JSONDecoder()
        let header = try decoder.decode(Header.self, from: Data(first))
        guard header.version == 1, header.omittedRecords >= 0 else { throw POSIXError(.EINVAL) }
        let records = try lines.dropFirst().map { try decoder.decode(SyncHistoryRecord.self, from: Data($0)) }
        return Document(header: header, records: records)
    }

    private static func write(_ original: Document, at url: URL, policy: ElephantoHistoryRetentionPolicy, now: Date) throws {
        var document = original
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // Reserve enough header space even after the omission count grows.
        var count = 256
        var lines: [Data] = []
        var removed = 0
        for record in original.records.sorted(by: newestFirst) {
            guard record.date >= policy.historyCutoff(now: now) else { removed += 1; continue }
            let line = try encoder.encode(record)
            guard count + line.count + 1 <= policy.historyMaximumBytes else { removed += 1; continue }
            count += line.count + 1
            lines.append(line)
        }
        document.header.omittedRecords = min(Int.max - removed, document.header.omittedRecords) + removed
        var output = try encoder.encode(document.header)
        output.append(10)
        for line in lines { output.append(line); output.append(10) }
        try ElephantoLogFile.write(String(decoding: output, as: UTF8.self), to: url)
    }

    private static func bounded(_ value: String, bytes maximum: Int) -> String {
        guard value.utf8.count > maximum else { return value }
        var count = 0
        return String(value.prefix { character in
            let size = String(character).utf8.count
            guard count + size <= maximum - 3 else { return false }
            count += size; return true
        }) + "…"
    }
}

/// Refuse symlinks, hard links, foreign files and unbounded/corrupt input instead
/// of silently replacing evidence. All normal writes use owner-only atomic files.
enum SyncHistoryStorage {
    static func validateAncestors(of url: URL) throws {
        var ancestor = url.deletingLastPathComponent()
        while ancestor.path != "/" {
            var info = stat()
            if lstat(ancestor.path, &info) == 0 {
                guard (info.st_mode & S_IFMT) == S_IFDIR else { throw POSIXError(.EACCES) }
            } else if errno != ENOENT { throw POSIXError(.EIO) }
            ancestor.deleteLastPathComponent()
        }
    }
    static func read(_ url: URL, maximumBytes: Int = 128 * 1024 * 1024) throws -> Data {
        try readIfPresent(url, maximumBytes: maximumBytes) ?? Data()
    }
    /// Nil means absent; an existing empty file remains actual data and must
    /// pass its format's decoder rather than silently becoming default settings.
    static func readIfPresent(_ url: URL, maximumBytes: Int = 128 * 1024 * 1024) throws -> Data? {
        try validateAncestors(of: url)
        let maximum = min(max(maximumBytes, 1), 128 * 1024 * 1024)
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw POSIXError(.EIO)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_size <= maximum else { throw POSIXError(.EACCES) }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino,
              opened.st_nlink == 1, opened.st_uid == geteuid() else { throw POSIXError(.EBUSY) }
        guard opened.st_size <= maximum else { throw POSIXError(.EACCES) }
        let data = try handle.read(upToCount: maximum + 1) ?? Data()
        guard data.count <= maximum else { throw POSIXError(.EFBIG) }
        return data
    }
}

struct SyncHistoryDisplayRow: Identifiable, Sendable {
    let id: String
    var records: [SyncHistoryRecord]
    var record: SyncHistoryRecord { records[0] }
}

extension SyncHistoryPresentationStore {
    /// Group only repeated run-level errors in the same journal, lane and day.
    /// Real successes/control transitions and changed causes start a new incident.
    /// All original records remain available for inspection and dismissal.
    static func displayRows(_ visible: [SyncHistoryRecord], allRecords: [SyncHistoryRecord],
                            origins: [String: String] = [:], calendar: Calendar = .current) -> [SyncHistoryDisplayRow] {
        struct Lane: Hashable { let origin: String; let plan: String; let target: String; let mode: SyncHistoryMode }
        struct Incident: Hashable { let lane: Lane; let day: Date; let cause: String; let firstID: String }
        var active: [Lane: Incident] = [:], identities: [String: Incident] = [:]
        let ordered = allRecords.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
        for record in ordered {
            let lane = Lane(origin: origins[record.id] ?? "", plan: record.planName, target: record.destination, mode: record.mode)
            if record.status == .failed && record.isRunSummary {
                let day = calendar.startOfDay(for: record.date)
                let cause = ElephantoFailureFingerprint.normalized(record.detail)
                let previous = active[lane]
                let incident = previous.flatMap { $0.day == day && $0.cause == cause ? $0 : nil }
                    ?? Incident(lane: lane, day: day, cause: cause, firstID: record.id)
                active[lane] = incident; identities[record.id] = incident
            } else if record.status != .failed { active.removeValue(forKey: lane) }
        }
        var result: [SyncHistoryDisplayRow] = [], positions: [Incident: Int] = [:]
        for record in visible.sorted(by: { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }) {
            if let incident = identities[record.id] {
                if let index = positions[incident] { result[index].records.append(record) }
                else { positions[incident] = result.count; result.append(.init(id: incident.firstID, records: [record])) }
            } else { result.append(.init(id: record.id, records: [record])) }
        }
        return result
    }
}

/// Read-only transfer accounting for one plan journal. Archive artifact bytes
/// are not copied-file bytes. Presentation preferences never affect these totals.
struct SyncHistoryCopiedActivity: Sendable, Equatable {
    struct Size: Sendable, Equatable {
        var bytes: Int64? = nil
        var complete = false
        var label: String {
            guard let bytes else { return "Size not captured" }
            let value = bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            return complete ? value : bytes == 0 ? "Size not captured" : "At least " + value
        }
    }
    var days: [Date: Size] = [:]
    var eventSizes: [String: Size] = [:]
    var archiveDays: [Date: Size] = [:]
    func size(on date: Date, calendar: Calendar = .current) -> Size {
        days[calendar.startOfDay(for: date)] ?? Size()
    }

    func dayLabel(on date: Date, recordedActivity: Bool = false, calendar: Calendar = .current) -> String {
        guard let size = days[calendar.startOfDay(for: date)] else {
            return recordedActivity ? "Size not captured" : "No activity on this day"
        }
        return size.bytes == nil ? "Size not captured" : size.label
    }

    func historyDayLabel(on date: Date, recordedActivity: Bool = false, calendar: Calendar = .current) -> String {
        let day = calendar.startOfDay(for: date)
        guard let archive = archiveDays[day] else { return dayLabel(on: date, recordedActivity: recordedActivity, calendar: calendar) }
        let archiveLabel = archive.bytes == nil ? "Archive size not captured" : archive.label + " archived"
        guard let copied = days[day] else { return archiveLabel }
        if copied.bytes == 0 && copied.complete { return archiveLabel }
        return (copied.bytes == nil ? "Copy size not captured" : copied.label + " copied") + " · " + archiveLabel
    }

    init() {}
    init(snapshot: SyncHistoryStore.Snapshot, events: [ElephantoActivityEvent] = [],
         eventDestinations: [String: Set<String>] = [:], calendar: Calendar = .current) {
        struct Run: Hashable {
            let origin: String
            let destination: String
            let runID: String
            let mode: SyncHistoryMode
            let day: Date
        }
        var seen = Set<String>()
        let records = snapshot.records.filter { seen.insert($0.id).inserted && !$0.id.hasPrefix("legacy:") && $0.controlAction == nil }
        let summaries = records.filter(\.isRunSummary)
        let byRunID = Dictionary(grouping: summaries, by: \.runID)
        let bySecond = Dictionary(grouping: summaries) { Int64($0.date.timeIntervalSince1970.rounded(.down)) }
        let targets = Set(records.map(\.destination))
        let unchangedEvents = Dictionary(grouping: events.filter(Self.confirmsNoFileChanges)) {
            Int64($0.date.timeIntervalSince1970.rounded(.down))
        }
        func confirmsEmptyRefresh(_ run: SyncHistoryRecord) -> Bool {
            guard run.mode != .archive, run.status == .succeeded || run.status == .failed else { return false }
            if run.status == .failed {
                let proof = ElephantoActivityEvent(date: run.date, kind: .backupFailed, title: "", detail: run.detail)
                if Self.confirmsNoFileChanges(proof) { return true }
            }
            let second = Int64(run.date.timeIntervalSince1970.rounded(.down))
            var matches = Set<String>()
            for offset in -1...1 {
                for event in unchangedEvents[second + Int64(offset)] ?? [] {
                    let sameTarget = eventDestinations[event.id]?.contains(run.destination)
                        ?? (targets.count == 1 && targets.contains(run.destination))
                    guard sameTarget, abs(event.date.timeIntervalSince(run.date)) <= 1,
                          (run.status == .failed) == (event.kind == .backupFailed) else { continue }
                    let eventSecond = Int64(event.date.timeIntervalSince1970.rounded(.down))
                    var nearbyRuns = Set<String>()
                    for candidateOffset in -1...1 {
                        for candidate in bySecond[eventSecond + Int64(candidateOffset)] ?? [] where candidate.mode != .archive {
                            if candidate.destination == run.destination && candidate.status == run.status
                                && abs(candidate.date.timeIntervalSince(event.date)) <= 1 { nearbyRuns.insert(candidate.runID) }
                        }
                    }
                    if nearbyRuns == [run.runID] { matches.insert(event.id) }
                }
            }
            return matches.count == 1
        }
        let coverageComplete = snapshot.omittedRecords == 0 && snapshot.unreadableFiles == 0 && snapshot.policyIssue == nil
        var measuredRuns: [Run: Size] = [:]
        let archiveRuns = Dictionary(grouping: records.filter { $0.mode == .archive }) {
            Run(origin: snapshot.recordOrigins[$0.id] ?? "", destination: $0.destination,
                runID: $0.runID, mode: $0.mode, day: calendar.startOfDay(for: $0.date))
        }
        for (key, rows) in archiveRuns where rows.contains(where: { $0.status == .succeeded }) {
            let summaries = rows.filter { $0.isRunSummary && $0.runSizeKind == .archiveFile && ($0.sizeBytes ?? -1) >= 0 }
            // Prefer the writer's artifact size; its file row is the same archive.
            var bytes = summaries.count == 1 ? summaries[0].sizeBytes : nil
            if summaries.isEmpty, coverageComplete, rows.allSatisfy({ $0.status == .succeeded }) {
                let files = rows.filter { !$0.isRunSummary }
                if files.count == 1, files[0].filePath?.isEmpty == false,
                   let recorded = files[0].sizeBytes, recorded >= 0 { bytes = recorded }
            }
            measuredRuns[key] = Size(bytes: bytes, complete: bytes != nil)
            var total = archiveDays[key.day] ?? Size(bytes: 0, complete: true)
            if let bytes {
                let (sum, overflow) = (total.bytes ?? 0).addingReportingOverflow(bytes)
                if overflow { total.complete = false } else { total.bytes = sum }
            } else { total.complete = false; if archiveDays[key.day] == nil { total.bytes = nil } }
            total.complete = total.complete && snapshot.omittedRecords == 0 && snapshot.unreadableFiles == 0 && snapshot.policyIssue == nil
            archiveDays[key.day] = total
        }
        let runs = Dictionary(grouping: records.filter { $0.mode != .archive }) {
            Run(origin: snapshot.recordOrigins[$0.id] ?? "", destination: $0.destination,
                runID: $0.runID, mode: $0.mode, day: calendar.startOfDay(for: $0.date))
        }
        for (key, rows) in runs {
            let summaries = rows.filter(\.isRunSummary)
            let files = rows.filter { !$0.isRunSummary }
            let captured = summaries.filter { $0.status == .succeeded && $0.runSizeKind == .recordedFiles && ($0.sizeBytes ?? -1) >= 0 }
            var amount: Int64 = 0
            var measured = false
            var complete = true
            if files.isEmpty, summaries.count == 1, confirmsEmptyRefresh(summaries[0]) {
                measured = true
            } else if captured.count == 1, let bytes = captured.first?.sizeBytes {
                amount = bytes; measured = true
            } else {
                var paths = Set<String>()
                for file in files where file.status == .succeeded || file.status == .deleted {
                    guard let path = file.filePath, !path.isEmpty, paths.insert(path).inserted else { continue }
                    if file.status == .deleted { measured = true; continue }
                    guard let bytes = file.sizeBytes, bytes >= 0 else { complete = false; continue }
                    let (sum, overflow) = amount.addingReportingOverflow(bytes)
                    if overflow { complete = false; continue }
                    amount = sum; measured = true
                }
                if summaries.contains(where: { $0.status == .failed })
                    || files.contains(where: { $0.status != .succeeded && $0.status != .deleted }) { complete = false }
                if files.isEmpty, summaries.contains(where: { ($0.liveOutcome == .unchangedCheck && $0.status == .succeeded) || confirmsEmptyRefresh($0) }) {
                    measured = true
                } else if files.isEmpty, summaries.contains(where: { $0.status != .skipped }) {
                    complete = false
                }
                if captured.count > 1 { complete = false }
            }
            measuredRuns[key] = Size(bytes: measured ? amount : nil,
                complete: measured && complete && coverageComplete && (key.mode == .live || key.mode == .snapshot))
            guard measured || !complete else { continue }
            var day = days[key.day] ?? Size(bytes: 0, complete: coverageComplete)
            if measured {
                let (sum, overflow) = (day.bytes ?? 0).addingReportingOverflow(amount)
                if overflow { day.complete = false }
                else { day.bytes = sum }
            } else if days[key.day] == nil { day.bytes = nil }
            day.complete = day.complete && complete && coverageComplete
            days[key.day] = day
        }

        // Older journals have no cross-store run identifier. Only an unambiguous
        // completion in the same scoped lane and second can supply event bytes.
        // Multiple nearby completions remain unknown, rather than guessed.
        var seenEvents = Set<String>()
        for event in events where Self.isTransferEvent(event) {
            guard seenEvents.insert(event.id).inserted else { continue }
            let second = Int64(event.date.timeIntervalSince1970.rounded(.down))
            let archive = event.kind == .backupRefreshSucceeded || BackupFailureReason.operation(in: event.title) == .archive
            var matches: [SyncHistoryRecord] = []
            var nearbyCount = 0
            let expectedStatus: SyncHistoryStatus = event.kind == .backupFailed ? .failed : .succeeded
            if let runID = event.syncHistoryRunID {
                // Explicit identity survives controller/worker wording and time
                // differences. An invalid ID must not fall back to a nearby run.
                matches = (byRunID[runID] ?? []).filter { run in
                    run.status == expectedStatus && (run.mode == .archive) == archive
                        && (eventDestinations[event.id]?.contains(run.destination) ?? (targets.count == 1))
                }
                nearbyCount = matches.count
            } else {
                for offset in -1...1 {
                    for run in bySecond[second + Int64(offset)] ?? [] {
                        guard abs(run.date.timeIntervalSince(event.date)) <= 1,
                              (run.mode == .archive) == archive, run.status == expectedStatus,
                              !run.detail.isEmpty else { continue }
                        if let targets = eventDestinations[event.id], !targets.contains(run.destination) { continue }
                        nearbyCount += 1
                        let legacyRetry = archive && event.title == "Archive Retry Succeeded"
                            && run.detail == "A new archive was created and verified."
                            && event.detail.hasPrefix("The safety archive was created and verified, and the destination refresh completed.")
                        // Read existing pre-identity records using only known producer
                        // pairs in one scoped second; ambiguous matches stay unknown.
                        let legacySnapshot = !archive && run.mode == .snapshot
                            && event.title == "Elephanto Snapshot Succeeded"
                            && run.detail == "Snapshot files were copied successfully."
                            && event.detail.hasPrefix(ElephantoSyncResult.changedDetail)
                        let legacyManual = !archive && event.kind == .manualBackupSucceeded
                            && event.title == "Elephanto Now Succeeded"
                            && ((run.mode == .live && run.detail == "Live changes were mirrored successfully."
                                && event.detail.hasPrefix("Elephanto Now completed successfully using Elephanto Live. " + ElephantoSyncResult.changedDetail))
                              || (run.mode == .snapshot && run.detail == "Snapshot files were copied successfully."
                                && event.detail.hasPrefix("Elephanto Now completed successfully using Elephanto Snapshot. " + ElephantoSyncResult.changedDetail)))
                        if legacyRetry || legacySnapshot || legacyManual || event.detail == run.detail
                            || event.detail.hasPrefix(run.detail + "\n") || event.detail.hasPrefix(run.detail + " ") { matches.append(run) }
                    }
                }
            }
            let expectedKind: SyncHistoryRunSizeKind = archive ? .archiveFile : .recordedFiles
            let zeroProof = Self.confirmsNoFileChanges(event)
            let day = calendar.startOfDay(for: event.date)
            if zeroProof, days[day] == nil { days[day] = Size(bytes: 0, complete: coverageComplete) }
            if !zeroProof && !archive && nearbyCount == 0 {
                var total = days[day] ?? Size()
                total.complete = false
                days[day] = total
            }
            if archive {
                if archiveDays[day] == nil { archiveDays[day] = Size() }
                else if nearbyCount == 0 { archiveDays[day]?.complete = false }
            }
            if matches.count == 1, let run = matches.first,
               run.runSizeKind == expectedKind, let bytes = run.sizeBytes, bytes >= 0 {
                eventSizes[event.id] = Size(bytes: bytes, complete: true)
            } else if matches.count == 1, let run = matches.first,
                      let measured = measuredRuns[Run(origin: snapshot.recordOrigins[run.id] ?? "",
                        destination: run.destination, runID: run.runID, mode: run.mode,
                        day: calendar.startOfDay(for: run.date))], measured.complete {
                // An older summary can lack its aggregate while all scoped file
                // measurements remain. Use only complete, unambiguous evidence.
                eventSizes[event.id] = measured
            } else if zeroProof && !archive {
                eventSizes[event.id] = Size(bytes: 0, complete: true)
            } else { eventSizes[event.id] = Size() }
        }
    }

    private static func confirmsNoFileChanges(_ event: ElephantoActivityEvent) -> Bool {
        guard [.dailySyncSucceeded, .manualBackupSucceeded, .backupRefreshSucceeded, .archiveUnchanged, .archiveNotNeeded, .backupFailed].contains(event.kind) else { return false }
        var summary = String(event.detail.components(separatedBy: "\\n").first?.components(separatedBy: .newlines).first ?? "")
        if let boundary = [" Mirrored: ", " Removed: ", " Failed: "].compactMap({ summary.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) {
            summary = String(summary[..<boundary.lowerBound])
        }
        if event.kind == .backupFailed {
            return summary.range(of: "^Folder access preflight failed with rsync status [0-9]+\\. No backup changes were made\\.$", options: .regularExpression) != nil
        }
        let recovered = "Source and destination are in sync again. No file changes were needed."
        return summary == ElephantoSyncResult.unchangedDetail || summary.hasSuffix(" " + ElephantoSyncResult.unchangedDetail)
            || summary == recovered || summary.hasSuffix(" " + recovered)
    }

    static func isTransferEvent(_ event: ElephantoActivityEvent) -> Bool {
        [.dailySyncSucceeded, .manualBackupSucceeded, .backupRefreshSucceeded, .backupFailed].contains(event.kind)
    }
}
