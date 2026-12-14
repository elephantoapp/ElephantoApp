import Foundation
import Darwin

/// A private result for one controller-owned operation, kept beside its unique
/// temporary configuration. Only a successful worker publishes this result.
/// Activity keeps its existing four-column format and one completion per run.
struct ElephantoSyncResult: Codable, Sendable {
    enum ArchiveOutcome: String, Codable, Sendable, CaseIterable {
        case created, unchanged, notNeeded
    }
    let sourceChangesSynced: Bool
    let completedAt: Date
    /// Manual completion is owned by the controller. Carry the actual archival
    /// decision across that boundary so exit 0 never implies a new archive.
    /// Missing values preserve compatibility with older worker result files.
    let archiveOutcome: ArchiveOutcome?
    /// Bounded actual Live file evidence for controller-owned manual timelines.
    /// Older results and operations without per-file evidence leave this absent.
    let fileChangesDetail: String?
    /// Exact structured archive record for controller-owned retry completion.
    /// Older workers omit this; never manufacture a size when evidence is absent.
    let archiveHistoryRunID: String?
    let copyHistoryRunID: String?

    init(sourceChangesSynced: Bool, completedAt: Date, archiveOutcome: ArchiveOutcome? = nil,
         fileChangesDetail: String? = nil, archiveHistoryRunID: String? = nil, copyHistoryRunID: String? = nil) {
        self.sourceChangesSynced = sourceChangesSynced
        self.completedAt = completedAt
        self.archiveOutcome = archiveOutcome
        self.fileChangesDetail = fileChangesDetail
        self.archiveHistoryRunID = archiveHistoryRunID
        self.copyHistoryRunID = copyHistoryRunID
    }

    static let changedDetail = "Source changes were synced successfully."
    static let unchangedDetail = "Source and destination are in sync. No file changes were needed."

    static func completionDetail(_ description: String, changed: Bool) -> String {
        description + " " + (changed ? changedDetail : unchangedDetail)
    }
}

/// One durable plan event. The same readable `activity.log` powers the History page.
struct ElephantoActivityEvent: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case scheduleCreated
        case scheduleModified
        case archivalEnabled
        case archivalDisabled
        case skipScheduled
        case skipCancelled
        case schedulePaused
        case scheduleResumed
        case elephantoPaused
        case elephantoResumed
        case scheduleStopped
        case scheduleAutoStopped
        case scheduleReactivated
        case scheduleRemoved
        case manualBackupSucceeded
        case manualBackupCancelled
        case archiveRetryCancelled
        case dailySyncSucceeded
        case backupRefreshSucceeded
        case archiveUnchanged
        case archiveNotNeeded
        case automaticRunSkipped
        case automaticRunDelayed
        case automaticRunResumed
        case scheduleAutoResumed
        case sourceUnavailable
        case sourceRecovered
        case destinationUnavailable
        case destinationRecovered
        case sourceAccessDenied
        case sourceAccessRestored
        case destinationAccessDenied
        case destinationAccessRestored
        case backupFailed
        case backupRetryRequested
    }

    let date: Date
    let kind: Kind
    let title: String
    let detail: String
    var syncHistoryRunID: String? = nil
    var globalControlTransitionID: String? = nil

    /// Positive transfer evidence is independent of whether the operation was
    /// scheduled, manual, or an archive refresh. Legacy Live records remain valid.
    var recordsChangedSourceSync: Bool {
        guard [.dailySyncSucceeded, .manualBackupSucceeded, .backupRefreshSucceeded].contains(kind) else { return false }
        // File detail follows the completion sentence. Plan journals preserve
        // newlines; the legacy four-column format flattens them to spaces.
        // Stop at the explicit file-row label before checking completion proof,
        // so a filename cannot itself supply the success sentence.
        var summary = String(detail.components(separatedBy: "\\n").first?.components(separatedBy: .newlines).first ?? "")
        if let boundary = [" Mirrored: ", " Removed: ", " Failed: "]
            .compactMap({ summary.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) {
            summary = String(summary[..<boundary.lowerBound])
        }
        return summary == "Live changes were mirrored successfully."
            || summary == ElephantoSyncResult.changedDetail
            || summary.hasSuffix(" " + ElephantoSyncResult.changedDetail)
    }

    /// A completed archival decision can resolve an older archive-operation
    /// failure without claiming that a new restore point was created. Last
    /// archive metrics must continue to use backupRefreshSucceeded alone.
    var resolvesArchiveOperationFailure: Bool {
        [.backupRefreshSucceeded, .archiveUnchanged, .archiveNotNeeded].contains(kind)
    }

    var id: String {
        let legacy = "\(date.timeIntervalSince1970)|\(kind.rawValue)|\(title)|\(detail)"
        guard [.elephantoPaused, .elephantoResumed].contains(kind),
              let raw = globalControlTransitionID, let transition = UUID(uuidString: raw) else { return legacy }
        return legacy + "|global-transition:" + transition.uuidString.lowercased()
    }
}

enum ElephantoActivityFilter: String, CaseIterable, Identifiable {
    case all
    case successful
    case attention
    case errors
    case schedule
    case folderStatus

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All Activity"
        case .successful: "Successful"
        case .errors: "Errors"
        case .attention: "Needs Attention"
        case .schedule: "Schedule Changes"
        case .folderStatus: "Folder Status"
        }
    }

    var icon: String {
        switch self {
        case .all: "line.3.horizontal.decrease.circle"
        case .successful: "checkmark.circle"
        case .errors: "exclamationmark.octagon"
        case .attention: "exclamationmark.triangle"
        case .schedule: "calendar"
        case .folderStatus: "folder"
        }
    }

    func includes(_ kind: ElephantoActivityEvent.Kind) -> Bool {
        switch self {
        case .all:
            true
        case .successful:
            [.manualBackupSucceeded, .dailySyncSucceeded, .backupRefreshSucceeded, .archiveUnchanged, .archiveNotNeeded, .automaticRunResumed].contains(kind)
        case .errors:
            kind == .backupFailed
        case .attention:
            [.backupFailed, .sourceUnavailable, .destinationUnavailable, .sourceAccessDenied, .destinationAccessDenied,
             .automaticRunSkipped, .automaticRunDelayed, .schedulePaused, .scheduleStopped,
             .scheduleAutoStopped].contains(kind)
        case .schedule:
            [.scheduleCreated, .scheduleModified, .archivalEnabled, .archivalDisabled,
             .skipScheduled, .skipCancelled, .automaticRunSkipped, .automaticRunDelayed, .automaticRunResumed, .schedulePaused,
             .scheduleResumed, .scheduleStopped, .scheduleAutoStopped,
             .scheduleAutoResumed, .scheduleReactivated, .scheduleRemoved, .elephantoPaused, .elephantoResumed].contains(kind)
        case .folderStatus:
            [.sourceUnavailable, .sourceRecovered,
             .destinationUnavailable, .destinationRecovered, .sourceAccessDenied, .sourceAccessRestored,
             .destinationAccessDenied, .destinationAccessRestored].contains(kind)
        }
    }
}

/// Shared calendar boundaries keep Notifications and Activity Timeline consistent.
enum ElephantoHistoryGrouping: String, CaseIterable, Identifiable {
    case date = "Date", month = "Month", year = "Year"
    var id: String { rawValue }
    func start(of date: Date, calendar: Calendar = .current) -> Date {
        switch self {
        case .date: return calendar.startOfDay(for: date)
        case .month: return calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
        case .year: return calendar.dateInterval(of: .year, for: date)?.start ?? calendar.startOfDay(for: date)
        }
    }
    func title(for date: Date) -> String {
        switch self {
        case .date: return date.formatted(date: .long, time: .omitted)
        case .month: return date.formatted(.dateTime.month(.wide).year())
        case .year: return date.formatted(.dateTime.year())
        }
    }
}

enum ElephantoHistoryPresentation {
    struct ActivityDetailLine: Equatable {
        let original: String
        let display: String
    }

    /// Number only the visible labels of multiple mirrored paths in one event.
    /// Original lines remain authoritative for Finder links, identity, search,
    /// copying/export and journal reconciliation, including retained older runs.
    static func activityDetailLines(_ detail: String) -> [ActivityDetailLine] {
        let lines = detail.components(separatedBy: "\n")
        let prefix = "Mirrored: "
        let multiple = lines.filter { $0.hasPrefix(prefix) && $0.count > prefix.count }.count > 1
        var ordinal = 0
        return lines.map { line in
            guard multiple, line.hasPrefix(prefix), line.count > prefix.count else {
                return ActivityDetailLine(original: line, display: line)
            }
            ordinal += 1
            return ActivityDetailLine(original: line,
                display: "Mirrored \(ordinal): " + String(line.dropFirst(prefix.count)))
        }
    }

    /// One lane's pending archive may change blocking reason many times without
    /// starting another attempt. Show its latest hold, retaining every real
    /// availability transition, failure, and the original journal unchanged.
    static func compactArchiveHolds(_ events: [ElephantoActivityEvent]) -> [ElephantoActivityEvent] {
        var previousHold: Int?
        var superseded = Set<Int>()
        for index in events.indices.sorted(by: {
            if events[$0].date != events[$1].date { return events[$0].date < events[$1].date }
            // At one timestamp a retry/completion precedes its resulting hold.
            let left = events[$0].kind == .automaticRunDelayed ? 1 : 0
            let right = events[$1].kind == .automaticRunDelayed ? 1 : 0
            return left == right ? $0 < $1 : left < right
        }) {
            let event = events[index]
            if event.kind == .automaticRunDelayed, event.title == "Archival On Hold" {
                if let previousHold { superseded.insert(previousHold) }
                previousHold = index
                continue
            }
            switch event.kind {
            case .backupRefreshSucceeded, .archiveUnchanged, .archiveNotNeeded, .archiveRetryCancelled,
                 .backupRetryRequested, .scheduleCreated, .scheduleModified, .scheduleRemoved,
                 .scheduleStopped, .scheduleAutoStopped, .scheduleReactivated, .archivalDisabled:
                previousHold = nil
            case .automaticRunResumed where ["Archival Retrying", "Archival Resumed"].contains(event.title):
                previousHold = nil
            case .backupFailed where BackupFailureReason.operation(in: event.title) == .archive:
                previousHold = nil
            default: break
            }
        }
        return events.indices.filter { !superseded.contains($0) }.map { events[$0] }
    }

    /// Only explicit recorded fields become Finder actions. Never infer a file
    /// from diagnostic prose, a removed name, or today's selected plan path.
    static func activityPathURL(for line: String, event: ElephantoActivityEvent) -> URL? {
        let prefix = "Destination: "
        guard let destinationLine = event.detail.components(separatedBy: "\n").last(where: { $0.hasPrefix(prefix) }) else { return nil }
        let destination = String(destinationLine.dropFirst(prefix.count))
        let record = SyncHistoryRecord(id: event.id, runID: event.id, date: event.date, planName: "",
            mode: .live, destination: destination, filePath: line.hasPrefix("Mirrored: ") ? String(line.dropFirst(10)) : nil,
            sizeBytes: nil, status: .succeeded, detail: "")
        if line == destinationLine { return record.destinationURL }
        guard [.dailySyncSucceeded, .manualBackupSucceeded, .backupRefreshSucceeded].contains(event.kind),
              line.hasPrefix("Mirrored: ") else { return nil }
        return record.fileURL
    }

    /// Explain known recorded causes without rewriting the original journal.
    /// A transient interrupted check is not evidence of denied permissions.
    static func failureDetail(_ original: String, destination: String = "") -> String {
        let reason = BackupFailureReason.diagnostic(original, source: "", target: destination)
        guard reason.kind != .other else {
            return original + "\nWhat to do: Open logs to review the recorded cause. If you need help, contact Help and Support with the error time and app version. Do not share a password or recovery key."
        }
        return reason.title + "\n" + reason.detail + "\nWhat to do: " + reason.recovery
    }

    /// Keep causes and recovery instructions; suppress only a repeated heading
    /// or the exact destination already rendered separately. Journals stay intact.
    static func removingRepeatedHeadline(_ original: String, title: String) -> String {
        guard !title.isEmpty else { return original }
        // Legacy importers can prefix an already headed diagnostic. Normalize
        // only consecutive exact copies of the visible heading at known boundaries.
        // Substring slicing avoids repeatedly copying a long retained diagnostic.
        var remaining = original[...]
        let prefixes = [" · ", ": ", "\r\n", "\n"].map { title + $0 }
        while true {
            if remaining == title { return "" }
            guard let prefix = prefixes.first(where: { remaining.hasPrefix($0) }) else {
                return String(remaining)
            }
            remaining.removeFirst(prefix.count)
        }
    }

    static func detail(_ detail: String, title: String, destination: String = "") -> String {
        let text = removingRepeatedHeadline(detail, title: title)
        var seen = Set<String>()
        return text.components(separatedBy: "\n").filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !destination.isEmpty, trimmed == "Folder: " + destination { return false }
            return trimmed.isEmpty || seen.insert(trimmed).inserted
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct ElephantoActivityDay: Identifiable, Equatable {
    let date: Date
    let events: [ElephantoActivityEvent]

    var id: Date { date }
}

enum ElephantoActivityHistory {
    static let fileName = "activity.log"
    static let tableFileName = "activity-table.tsv"

    static func file(in logDirectory: URL) -> URL {
        logDirectory.appendingPathComponent(fileName)
    }

    /// A readable snapshot of the Timeline for Finder/Numbers. Keep activity.log
    /// unchanged so the ungrouped diagnostic events remain available.
    static func writeReadableTable(in logDirectory: URL) throws {
        if ElephantoPlanHistory.hasContext(file(in: logDirectory)) {
            let records = try ElephantoPlanHistory.records(in: ElephantoPlanHistory.root(for: file(in: logDirectory)))
            let rows = records.map { record in
                [timestampFormatter.string(from: record.event.date), record.event.title,
                 record.event.detail, record.role, record.source, record.destination].map(sanitize).joined(separator: "\t")
            }
            let text = (["WHEN\tACTION\tDETAIL\tDESTINATION ROLE\tSOURCE PATH\tDESTINATION PATH"] + rows).joined(separator: "\n") + "\n"
            let table = logDirectory.appendingPathComponent(tableFileName)
            try ElephantoLogFile.withLock(at: table) { try ElephantoLogFile.write(text, to: table) }
            return
        }
        let context = ElephantoLogContext.load(in: logDirectory)
        let columns = context.map { _ in "\tELEPHANTO (CURRENT)\tSOURCE FOLDER (CURRENT)\tDESTINATION FOLDER (CURRENT)\tSOURCE PATH (CURRENT)\tDESTINATION PATH (CURRENT)" } ?? ""
        let rows = loadTimeline(from: file(in: logDirectory)).map { event in
            ([timestampFormatter.string(from: event.date),
              sanitize(event.title), sanitize(event.detail)] + (context?.tableValues ?? []))
                .joined(separator: "\t")
        }
        let text = (["WHEN\tACTION\tDETAIL" + columns] + rows).joined(separator: "\n") + "\n"
        let tableURL = logDirectory.appendingPathComponent(tableFileName)
        try ElephantoLogFile.withLock(at: tableURL) {
            try ElephantoLogFile.write(text, to: tableURL)
        }
    }

    /// Persist complete activity records newest-first under a shared process lock.
    static func append(_ event: ElephantoActivityEvent, to logURL: URL, context: ElephantoLogContext? = nil) throws {
        if ElephantoPlanHistory.hasContext(logURL) {
            try ElephantoPlanHistory.append(event, to: logURL, context: context)
            try writeFolderDiagnostic(event, beside: logURL)
            return
        }
        try ElephantoLogFile.withLock(at: durableFile(for: logURL) ?? logURL) { try write(event, to: logURL) }
    }

    /// A Live monitor can retry a failed copy while a condition persists. Keep
    /// one failure and notification per incident, resetting after a successful
    /// backup or a recovered folder transition.
    @discardableResult
    static func appendFailureIfChanged(_ event: ElephantoActivityEvent, to logURL: URL, context: ElephantoLogContext? = nil) throws -> Bool {
        let boundaries: Set<ElephantoActivityEvent.Kind> = [.backupFailed, .dailySyncSucceeded,
            .backupRefreshSucceeded, .manualBackupSucceeded, .sourceRecovered, .destinationRecovered]
        let archiveFailure = BackupFailureReason.operation(in: event.title) == .archive
            && BackupFailureReason.diagnostic(event.detail, source: "", target: "").kind != .backupInProgress
        func shouldAppend(_ events: [ElephantoActivityEvent], legacy: Bool = false) -> Bool {
            // An unchanged/not-needed archive completes only its own operation.
            // It resets that failure incident without resolving an unrelated
            // copy failure or turning a rejected overlapping attempt into one.
            let latest = events.first { boundaries.contains($0.kind)
                || (archiveFailure && $0.resolvesArchiveOperationFailure) }
            // Legacy TSV flattens line breaks on write. Compare that same
            // representation, while structured journals retain literal paths.
            func fingerprint(_ detail: String) -> String {
                ElephantoFailureFingerprint.normalized(legacy ? sanitize(detail) : detail)
            }
            return latest?.kind != .backupFailed || latest?.title != event.title
                || latest.map { fingerprint($0.detail) } != fingerprint(event.detail)
        }
        if ElephantoPlanHistory.hasContext(logURL) {
            return try ElephantoPlanHistory.append(event, to: logURL, context: context) { shouldAppend($0) }
        }
        return try ElephantoLogFile.withLock(at: durableFile(for: logURL) ?? logURL) {
            guard shouldAppend(loadUnlocked(from: logURL), legacy: true) else { return false }
            try write(event, to: logURL)
            return true
        }
    }

    @discardableResult
    static func appendIfLatestRelatedKind(
        _ event: ElephantoActivityEvent, to logURL: URL, context: ElephantoLogContext? = nil,
        relatedKinds: Set<ElephantoActivityEvent.Kind>,
        shouldAppend: (ElephantoActivityEvent.Kind?) -> Bool
    ) throws -> Bool {
        if ElephantoPlanHistory.hasContext(logURL) {
            var latest: ElephantoActivityEvent?
            let appended = try ElephantoPlanHistory.append(event, to: logURL, context: context) { events in
                latest = events.first { relatedKinds.contains($0.kind) }
                return shouldAppend(latest?.kind)
            }
            if appended { try writeFolderDiagnostic(event, beside: logURL) }
            else if let latest, latest.kind == event.kind { try writeFolderDiagnostic(latest, beside: logURL) }
            return appended
        }
        return try ElephantoLogFile.withLock(at: durableFile(for: logURL) ?? logURL) {
            let latest = loadUnlocked(from: logURL).first { relatedKinds.contains($0.kind) }
            guard shouldAppend(latest?.kind) else {
                // Older builds could record a folder incident only in Activity.
                // Backfill its original dated diagnostic without a new activity.
                if let latest, latest.kind == event.kind { try writeFolderDiagnostic(latest, beside: logURL) }
                return false
            }
            try write(event, to: logURL)
            return true
        }
    }

    static func normalize(at logURL: URL) throws {
        if ElephantoPlanHistory.hasContext(logURL) {
            let events = try ElephantoPlanHistory.load(logURL)
            // Loading finishes the journal migration and releases its lock before
            // dated diagnostics are written to their separately locked channels.
            try writeFolderDiagnostics(events, beside: logURL)
            return
        }
        try ElephantoLogFile.withLock(at: durableFile(for: logURL) ?? logURL) {
            let original = try activityText(at: logURL)
            let text = orderedActivityText(original)
            try persist(text, at: logURL, preserveDate: true)
            try writeFolderDiagnostics(loadUnlocked(from: logURL), beside: logURL)
        }
    }

    /// Logs for a current role include older locations of that role. A journal-only
    /// migration can have no Activity mirror left to trigger legacy normalization.
    static func backfillPlanFolderDiagnostics(at logURL: URL) throws {
        guard let context = ElephantoLogContext.load(in: logURL.deletingLastPathComponent()) else { return }
        let root = ElephantoPlanHistory.root(for: logURL)
        let role = logURL.deletingLastPathComponent() == root ? "Primary" :
            (ElephantoDestinationHistory.load(in: root).first { $0.target == context.destination }?.originalRole ?? "Secondary")
        let journal = ElephantoPlanHistory.file(in: root)
        let diagnostics = logURL.deletingLastPathComponent().appendingPathComponent(ElephantoDiagnosticLog.fileName)
        let key = logURL.standardizedFileURL as NSURL
        func revision() -> String? {
            var parts = [context.source, context.destination, role]
            let destinations = root.appendingPathComponent("Destinations")
            let children: [URL]
            if FileManager.default.fileExists(atPath: destinations.path) {
                guard let entries = try? FileManager.default.contentsOfDirectory(at: destinations,
                    includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
                children = entries
            } else { children = [] }
            // Track every input consulted by legacy migration, including newly
            // created destination contexts and both Activity storage locations.
            var urls = [journal, diagnostics, destinations,
                root.appendingPathComponent("destination-history.json"),
                journal.deletingLastPathComponent().appendingPathComponent("destination-history.json")]
            for directory in [root] + children {
                let activity = ElephantoActivityHistory.file(in: directory)
                urls += [directory, directory.appendingPathComponent(".plan-context.json"), activity]
                if let durable = durableFile(for: activity) {
                    urls += [durable, durable.deletingLastPathComponent().appendingPathComponent(".plan-context.json")]
                }
            }
            var seen = Set<String>()
            for url in urls.filter({ seen.insert($0.path).inserted }).sorted(by: { $0.path < $1.path }) {
                var info = stat()
                if lstat(url.path, &info) != 0 {
                    guard errno == ENOENT || errno == ENOTDIR else { return nil }
                    parts.append(url.path + "|missing"); continue
                }
                let kind = info.st_mode & mode_t(S_IFMT)
                guard (kind == mode_t(S_IFREG) && info.st_nlink == 1) || kind == mode_t(S_IFDIR),
                      info.st_uid == geteuid() else { return nil }
                parts.append("\(url.path)|\(info.st_dev)|\(info.st_ino)|\(info.st_size)|\(info.st_mode)|\(info.st_mtimespec.tv_sec)|\(info.st_mtimespec.tv_nsec)|\(info.st_ctimespec.tv_sec)|\(info.st_ctimespec.tv_nsec)")
            }
            return parts.joined(separator: "\u{0}")
        }
        let before = revision()
        if let before, diagnosticBackfillCache.values.object(forKey: key) as String? == before { return }
        // Cache only after successful migration/replay and an unchanged revision.
        // Concurrent appends or external edits force the next call through again.
        let records = try ElephantoPlanHistory.records(in: root)
        // The journal lock is released before acquiring the diagnostic channel lock.
        try writeFolderDiagnostics(records.filter { $0.role == role }.map(\.event), beside: logURL)
        if let before, revision() == before {
            diagnosticBackfillCache.values.setObject(before as NSString, forKey: key)
        }
    }

    private final class DiagnosticBackfillCache: @unchecked Sendable {
        let values = NSCache<NSURL, NSString>()
        init() { values.countLimit = 32 }
    }
    private static let diagnosticBackfillCache = DiagnosticBackfillCache()

    private static func write(_ event: ElephantoActivityEvent, to logURL: URL) throws {
        let line = [timestampFormatter.string(from: event.date), event.kind.rawValue,
                    sanitize(event.title), sanitize(event.detail)].joined(separator: "\t") + "\n"
        let previous = orderedActivityText(try activityText(at: logURL))
        let text = orderedActivityText("# Newest first\n" + line + previous.replacingOccurrences(of: "# Newest first\n", with: ""))
        try persist(text, at: logURL)
        try writeFolderDiagnostic(event, beside: logURL)
    }

    /// Activity is user history, rather than disposable diagnostic output. Keep
    /// its durable copy outside Library/Logs, preserving each plan and lane.
    /// Arbitrary fixture/log paths remain local to their caller.
    static func durableFile(for logURL: URL) -> URL? {
        guard logURL.lastPathComponent == fileName else { return nil }
        // Foundation standardization can rewrite an existing physical
        // /private/tmp QA profile to the /tmp symlink alias. Preserve the
        // caller's injected profile spelling so safe history readers can keep
        // rejecting symbolic-link ancestors without rejecting our own files.
        var ancestor = logURL.deletingLastPathComponent()
        var relative = [fileName]
        while ancestor.path != "/" {
            if ancestor.lastPathComponent == "Elephanto",
               ancestor.deletingLastPathComponent().lastPathComponent == "Logs",
               ancestor.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Library" {
                let home = ancestor.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                return relative.reversed().reduce(
                    home.appendingPathComponent("Library/Application Support/Elephanto/History", isDirectory: true)
                ) { $0.appendingPathComponent($1) }
            }
            relative.append(ancestor.lastPathComponent)
            ancestor.deleteLastPathComponent()
        }
        return nil
    }

    private static func activityText(at logURL: URL) throws -> String {
        let readable = try ElephantoLogFile.read(logURL)
        guard let durable = durableFile(for: logURL) else { return readable }
        let saved = try ElephantoLogFile.read(durable)
        if saved.isEmpty { return readable }
        if readable.isEmpty { return saved }
        // Either copy can contain the last completed write after interruption.
        // Normalize independently so an incomplete tail cannot become a record.
        var seen = Set<String>()
        let lines = [orderedActivityText(saved), orderedActivityText(readable)]
            .flatMap { $0.components(separatedBy: "\n") }
            .filter { !$0.isEmpty && $0 != "# Newest first" && seen.insert($0).inserted }
        return "# Newest first\n" + lines.joined(separator: "\n") + "\n"
    }

    private static func persist(_ original: String, at logURL: URL, preserveDate: Bool = false) throws {
        let text = retainedActivityText(original, at: logURL)
        if let durable = durableFile(for: logURL), try ElephantoLogFile.read(durable) != text {
            // Publish durable history first; a failed/recreated diagnostic log
            // must not discard a successfully recorded event.
            try FileManager.default.createDirectory(at: durable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ElephantoLogFile.write(text, to: durable)
        }
        // The durable store is authoritative. Logs are disposable diagnostics,
        // not a second copy of the user's timeline.
        if durableFile(for: logURL) != nil { return }
        if try ElephantoLogFile.read(logURL) != text {
            try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ElephantoLogFile.write(text, to: logURL, preserveDate: preserveDate)
        }
    }

    private static func retainedActivityText(_ text: String, at url: URL, now: Date = Date()) -> String {
        guard let policy = ElephantoHistoryRetentionPolicy.managedPolicy(for: url.deletingLastPathComponent()) else { return text }
        let cutoff = policy.historyCutoff(now: now)
        let headerBytes = ElephantoLogContext.load(in: url.deletingLastPathComponent())
            .map { $0.addingHeader(to: "x").utf8.count - 1 } ?? 0
        var bytes = "# Newest first\n".utf8.count + headerBytes
        let lines = text.split(separator: "\n").filter { line in
            guard !line.hasPrefix("#"), let stamp = line.split(separator: "\t").first,
                  let date = timestampFormatter.date(from: String(stamp)), date >= cutoff else { return false }
            let count = line.utf8.count + 1
            guard bytes + count <= policy.historyMaximumBytes else { return false }
            bytes += count; return true
        }
        return lines.isEmpty ? "" : "# Newest first\n" + lines.joined(separator: "\n") + "\n"
    }

    private static func folderDiagnostic(_ event: ElephantoActivityEvent, beside activityURL: URL) -> ElephantoDiagnosticLog.Addition? {
        let name: String
        switch event.kind {
        case .sourceUnavailable, .destinationUnavailable: name = "folder-error.log"
        case .sourceRecovered, .destinationRecovered: name = "folder.log"
        default: return nil
        }
        return ElephantoDiagnosticLog.Addition(message: event.title + ": " + event.detail,
            url: activityURL.deletingLastPathComponent().appendingPathComponent(name), date: event.date,
            deduplicationKey: event.kind.rawValue + " " + timestampFormatter.string(from: event.date))
    }

    private static func writeFolderDiagnostic(_ event: ElephantoActivityEvent, beside activityURL: URL) throws {
        if let addition = folderDiagnostic(event, beside: activityURL) { try ElephantoDiagnosticLog.prepend([addition]) }
    }

    private static func writeFolderDiagnostics(_ events: [ElephantoActivityEvent], beside activityURL: URL) throws {
        try ElephantoDiagnosticLog.prepend(events.compactMap { folderDiagnostic($0, beside: activityURL) })
    }

    private static func orderedActivityText(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        // Preserve complete records and discard only an interrupted final write.
        if !text.hasSuffix("\n"), !lines.isEmpty { lines.removeLast() }
        let descending = text.hasPrefix("# Newest first\n")
        lines = lines.filter { !$0.isEmpty && $0 != "# Newest first" }
        let sorted = lines.enumerated().sorted {
            let left = timestampFormatter.date(from: String($0.element.split(separator: "\t").first ?? "")) ?? .distantPast
            let right = timestampFormatter.date(from: String($1.element.split(separator: "\t").first ?? "")) ?? .distantPast
            if left == right { return descending ? $0.offset < $1.offset : $0.offset > $1.offset }
            return left > right
        }.map(\.element)
        return sorted.isEmpty ? "" : "# Newest first\n" + sorted.joined(separator: "\n") + "\n"
    }

    static func load(from logURL: URL) -> [ElephantoActivityEvent] {
        if ElephantoPlanHistory.hasContext(logURL) {
            return (try? ElephantoPlanHistory.load(logURL)) ?? []
        }
        let durable = durableFile(for: logURL)
        guard FileManager.default.fileExists(atPath: logURL.path)
            || durable.map({ FileManager.default.fileExists(atPath: $0.path) }) == true else { return [] }
        if let durable, !FileManager.default.fileExists(atPath: durable.path) {
            // Seed pre-upgrade history on its first read, including paused plans
            // that may not generate another event before diagnostic cleanup.
            try? ElephantoLogFile.withLock(at: durable) {
                guard !FileManager.default.fileExists(atPath: durable.path) else { return }
                let previous = orderedActivityText(try ElephantoLogFile.read(logURL))
                if !previous.isEmpty { try ElephantoLogFile.write(previous, to: durable) }
            }
        }
        return (try? ElephantoLogFile.withLock(at: durable ?? logURL, exclusive: false) { loadUnlocked(from: logURL) }) ?? []
    }

    /// Copy Summary must not seed, migrate, prune or lock-create history.
    static func recordedEventsOnly(from logURL: URL) throws -> [ElephantoActivityEvent] {
        if ElephantoPlanHistory.hasContext(logURL),
           let events = try ElephantoPlanHistory.recordedEventsOnly(logURL) { return events }
        for candidate in [durableFile(for: logURL), logURL].compactMap({ $0 }) {
            if let bytes = try SyncHistoryStorage.readIfPresent(candidate, maximumBytes: 2 * 1024 * 1024) {
                guard let text = String(data: bytes, encoding: .utf8) else { throw POSIXError(.EINVAL) }
                return parseLegacyEvents(ElephantoLogContext.removingHeader(from: text))
            }
        }
        return []
    }

    fileprivate static func loadUnlocked(from logURL: URL) -> [ElephantoActivityEvent] {
        guard let text = try? activityText(at: logURL) else { return [] }
        return parseLegacyEvents(text)
    }

    /// Parse the exact bytes already checked by the legacy retirement caller.
    fileprivate static func parseLegacyEvents(_ text: String) -> [ElephantoActivityEvent] {
        var lines = text.split(separator: "\n")
        if !text.hasSuffix("\n"), !lines.isEmpty { lines.removeLast() }
        return lines.enumerated().compactMap { index, rawLine -> (Int, ElephantoActivityEvent)? in
            let fields = rawLine.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count == 4,
                  let date = timestampFormatter.date(from: String(fields[0])),
                  let kind = ElephantoActivityEvent.Kind(rawValue: String(fields[1])) else { return nil }
            return (index, ElephantoActivityEvent(
                date: date,
                kind: kind,
                title: String(fields[2]),
                detail: String(fields[3])
            ))
        }
        .sorted { lhs, rhs in
            lhs.1.date == rhs.1.date ? (text.hasPrefix("# Newest first\n") ? lhs.0 < rhs.0 : lhs.0 > rhs.0) : lhs.1.date > rhs.1.date
        }
        .map { $0.1 }
    }

    /// Presentation only: retain every raw event for diagnostics and worker state.
    /// A fixed one-minute span prevents continuous editing from hiding hours of activity.
    static func loadTimeline(from logURL: URL) -> [ElephantoActivityEvent] {
        timeline(load(from: logURL))
    }

    static func timeline(_ events: [ElephantoActivityEvent]) -> [ElephantoActivityEvent] {
        let events = ElephantoHistoryPresentation.compactArchiveHolds(events)
        var result: [ElephantoActivityEvent] = []
        var index = 0
        while index < events.count {
            let newest = events[index]
            var end = index + 1
            if newest.kind == .dailySyncSucceeded && newest.title == "Elephanto Live Succeeded" {
                while end < events.count {
                    let candidate = events[end]
                    guard candidate.kind == newest.kind,
                          candidate.title == newest.title,
                          candidate.detail == newest.detail,
                          newest.date.timeIntervalSince(candidate.date) < 60 else { break }
                    end += 1
                }
            }
            let count = end - index
            result.append(count == 1 ? newest : ElephantoActivityEvent(
                date: newest.date,
                kind: newest.kind,
                title: newest.title,
                detail: newest.detail
            ))
            index = end
        }
        return result
    }

    struct IncidentRow: Identifiable {
        var events: [ElephantoActivityEvent]
        var id: String { events.last!.id }
        var event: ElephantoActivityEvent { events.first! }
    }

    /// Group presentation only. Use the unfiltered stream so a hidden recovery
    /// still ends its incident, and keep recorded destinations independent.
    static func incidentRows(_ visible: [ElephantoActivityEvent],
                             allEvents: [ElephantoActivityEvent], calendar: Calendar = .current) -> [IncidentRow] {
        let visibleIDs = Set(visible.map(\.id))
        var rows: [IncidentRow] = []
        var active: [String: (fingerprint: String, index: Int)] = [:]
        for event in allEvents.sorted(by: { $0.date < $1.date }) {
            let destination = event.detail.components(separatedBy: "\n").last(where: { $0.hasPrefix("Destination: ") }) ?? ""
            let lane = "\(calendar.startOfDay(for: event.date).timeIntervalSince1970)|" + destination + "|"
            let operation = BackupFailureReason.operation(in: event.title).rawValue
            if event.kind == .backupFailed {
                let key = lane + operation
                let fingerprint = event.title + "|" + ElephantoFailureFingerprint.normalized(event.detail)
                if let current = active[key], current.fingerprint == fingerprint {
                    if visibleIDs.contains(event.id) { rows[current.index].events.append(event) }
                } else {
                    // Keep a placeholder for hidden events to preserve boundaries.
                    rows.append(IncidentRow(events: visibleIDs.contains(event.id) ? [event] : []))
                    active[key] = (fingerprint, rows.count - 1)
                }
            } else {
                if event.resolvesArchiveOperationFailure { active.removeValue(forKey: lane + "archive") }
                if [.dailySyncSucceeded, .manualBackupSucceeded].contains(event.kind) {
                    active.removeValue(forKey: lane + "backup")
                }
                if [.sourceRecovered, .destinationRecovered, .sourceAccessRestored, .destinationAccessRestored,
                    .scheduleModified, .scheduleStopped, .scheduleRemoved, .backupRetryRequested].contains(event.kind) {
                    active = active.filter { !$0.key.hasPrefix(lane) }
                }
                if visibleIDs.contains(event.id) { rows.append(IncidentRow(events: [event])) }
            }
        }
        // Build chronologically in O(n), then reverse each incident once. Inserting
        // at zero copied every earlier attempt for every repeated failure.
        return rows.filter { !$0.events.isEmpty }.map {
            IncidentRow(events: Array($0.events.reversed()))
        }.sorted { $0.event.date > $1.event.date }
    }

    static func groupTimeline(
        _ events: [ElephantoActivityEvent],
        filter: ElephantoActivityFilter,
        calendar: Calendar = .current
    ) -> [ElephantoActivityDay] {
        groupTimeline(events, filters: filter == .all ? [] : [filter], calendar: calendar)
    }

    static func groupTimeline(
        _ events: [ElephantoActivityEvent],
        filters: Set<ElephantoActivityFilter>,
        grouping: ElephantoHistoryGrouping = .date,
        calendar: Calendar = .current
    ) -> [ElephantoActivityDay] {
        let grouped = Dictionary(grouping: events.filter { event in
            filters.isEmpty || filters.contains { $0.includes(event.kind) }
        }) {
            grouping.start(of: $0.date, calendar: calendar)
        }
        return grouped.keys.sorted(by: >).map { date in
            ElephantoActivityDay(
                date: date,
                events: grouped[date, default: []].sorted { $0.date > $1.date }
            )
        }
    }

    private static func sanitize(_ value: String) -> String {
        value.replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

/// One authoritative journal per plan log root (the Elephanto ID). Destination
/// paths and roles are immutable event metadata; lane reads remain destination-scoped.
/// Legacy files are imported without deleting or overwriting their original bytes.
enum ElephantoPlanHistory {
    static let fileName = "plan-history.json"
    struct Record: Codable, Equatable {
        let source: String
        let destination: String
        let role: String
        let event: ElephantoActivityEvent
        var key: String { destination + "|" + event.id }
    }
    private struct Document: Codable {
        var version = 1
        var imported: [String] = []
        var records: [Record] = []
    }
    static func hasContext(_ log: URL) -> Bool {
        ElephantoLogContext.load(in: log.deletingLastPathComponent()) != nil
    }
    static func root(for log: URL) -> URL {
        let directory = log.deletingLastPathComponent()
        return directory.deletingLastPathComponent().lastPathComponent == "Destinations"
            ? directory.deletingLastPathComponent().deletingLastPathComponent() : directory
    }
    static func file(in root: URL) -> URL {
        (ElephantoActivityHistory.durableFile(for: ElephantoActivityHistory.file(in: root))
            ?? ElephantoActivityHistory.file(in: root)).deletingLastPathComponent().appendingPathComponent(fileName)
    }
    private final class CachedDocument: NSObject {
        let revision: String
        let document: Document
        let cost: Int
        let validatedPolicy: ElephantoHistoryRetentionPolicy?
        init(revision: String, document: Document, cost: Int, validatedPolicy: ElephantoHistoryRetentionPolicy? = nil) {
            self.revision = revision; self.document = document; self.cost = cost; self.validatedPolicy = validatedPolicy
        }
        func retentionIsCurrent(_ policy: ElephantoHistoryRetentionPolicy, now: Date) -> Bool {
            validatedPolicy == policy && (document.records.last.map { $0.event.date >= policy.historyCutoff(now: now) } ?? true)
        }
    }
    private final class JournalCache: @unchecked Sendable {
        let values = NSCache<NSURL, CachedDocument>()
        init() { values.countLimit = 32; values.totalCostLimit = 32 * 1024 * 1024 }
    }
    private static let journalCache = JournalCache()
    private static func revision(_ info: stat) -> String {
        "\(info.st_dev)|\(info.st_ino)|\(info.st_size)|\(info.st_mode)|\(info.st_uid)|\(info.st_nlink)|\(info.st_mtimespec.tv_sec)|\(info.st_mtimespec.tv_nsec)|\(info.st_ctimespec.tv_sec)|\(info.st_ctimespec.tv_nsec)"
    }
    private static func currentRevision(_ url: URL) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1 else { return nil }
        return revision(info)
    }
    private static func read(_ url: URL, useCache: Bool = true) throws -> Document {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            guard errno == ENOENT else { throw POSIXError(.EIO) }
            return Document()
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1 else { throw POSIXError(.EACCES) }
        // Managed journals are capped at 64 MiB. Allow legacy headroom, but
        // reject corrupt/oversized input before allocating or decoding its body.
        let maximumReadBytes = 128 * 1024 * 1024
        guard info.st_size >= 0, info.st_size <= maximumReadBytes else { throw POSIXError(.EFBIG) }
        let before = revision(info)
        if useCache, let cached = journalCache.values.object(forKey: url as NSURL), cached.revision == before { return cached.document }
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(.EACCES) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, revision(opened) == before else { throw POSIXError(.EBUSY) }
        var data = Data()
        while data.count <= maximumReadBytes {
            let chunk = try handle.read(upToCount: min(64 * 1024, maximumReadBytes + 1 - data.count)) ?? Data()
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        guard data.count <= maximumReadBytes else { throw POSIXError(.EFBIG) }
        var document = try JSONDecoder().decode(Document.self, from: data)
        document.records.sort { $0.event.date > $1.event.date }
        guard currentRevision(url) == before else { throw POSIXError(.EBUSY) }
        journalCache.values.setObject(CachedDocument(revision: before, document: document, cost: data.count), forKey: url as NSURL, cost: data.count)
        return document
    }
    private static func write(_ document: Document, at url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var document = document
        if let policy = ElephantoHistoryRetentionPolicy.managedPolicy(for: url.deletingLastPathComponent()) {
            document = try retained(document, policy: policy)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try encoder.encode(document)
        try data.write(to: url, options: .atomic)
        if let revision = currentRevision(url) {
            journalCache.values.setObject(CachedDocument(revision: revision, document: document, cost: data.count), forKey: url as NSURL, cost: data.count)
        }
    }
    private static func retained(_ original: Document, policy: ElephantoHistoryRetentionPolicy, now: Date = Date()) throws -> Document {
        var result = original
        result.records = []
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // Import markers are an optimization, not dated user events. Bound
        // those too so many retired destination locations cannot exceed the
        // physical file cap even after every event has expired. An omitted
        // marker only causes a safe re-import/deduplication of intact legacy logs.
        result.imported = []
        var markerBytes = 0
        for marker in original.imported {
            let size = try encoder.encode(marker).count + 1
            guard markerBytes + size <= policy.historyMaximumBytes / 4 else { continue }
            markerBytes += size; result.imported.append(marker)
        }
        var bytes = try encoder.encode(result).count
        for record in original.records.sorted(by: { $0.event.date > $1.event.date }) where record.event.date >= policy.historyCutoff(now: now) {
            let size = try encoder.encode(record).count + 1
            guard bytes + size <= policy.historyMaximumBytes else { continue }
            bytes += size; result.records.append(record)
        }
        return result
    }

    static func enforceRetention(at url: URL, policy: ElephantoHistoryRetentionPolicy) throws {
        try ElephantoLogFile.withLock(at: url) {
            let original = try read(url)
            let result = try retained(original, policy: policy)
            if result.records != original.records || result.imported != original.imported { try write(result, at: url) }
        }
    }

    private static func migrate(_ document: inout Document, root: URL) {
        let fm = FileManager.default
        let destinations = root.appendingPathComponent("Destinations")
        let history = ElephantoDestinationHistory.load(in: root)
        var seenDirectories = Set<String>()
        let directories = ([root] + ((try? fm.contentsOfDirectory(at: destinations,
            includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
            + history.map { BackupPaths.destinationLogs(base: root, target: $0.target, isPrimary: false) })
            .filter { seenDirectories.insert($0.path).inserted }
        let sourceContext = ElephantoLogContext.load(in: root)
        var keys: Set<String>?
        let originalCount = document.records.count
        for directory in directories {
            let key = directory.standardizedFileURL.path
            guard !document.imported.contains(key) else { continue }
            let known = history.first { BackupPaths.destinationLogs(base: root, target: $0.target, isPrimary: false) == directory }
            let fallback = known.flatMap { record in sourceContext.map { ElephantoLogContext(source: $0.source, destination: record.target) } }
            guard let context = ElephantoLogContext.load(in: directory) ?? fallback else { continue }
            // Import each legacy location once; later context edits must not relabel its bytes.
            if keys == nil { keys = Set(document.records.map(\.key)) }
            let role = directory == root ? "Primary" :
                (history.first { $0.target == context.destination }?.originalRole ?? "Secondary")
            let events = ElephantoActivityHistory.loadUnlocked(from: ElephantoActivityHistory.file(in: directory))
            for event in events {
                let record = Record(source: context.source, destination: context.destination, role: role, event: event)
                if keys!.insert(record.key).inserted { document.records.append(record) }
            }
            document.imported.append(key)
        }
        if document.records.count != originalCount { document.records.sort { $0.event.date > $1.event.date } }
    }
    static func records(in root: URL) throws -> [Record] {
        let url = file(in: root)
        return try ElephantoLogFile.withLock(at: url) {
            var document = try read(url)
            let cached = journalCache.values.object(forKey: url as NSURL)
            let sameRevision = cached.map { $0.revision == currentRevision(url) } ?? false
            let before = document.imported
            migrate(&document, root: root)
            let beforeRetention = document.records.count
            let policy = ElephantoHistoryRetentionPolicy.managedPolicy(for: root)
            if let policy, !(sameRevision && before == document.imported && cached?.retentionIsCurrent(policy, now: Date()) == true) {
                document = try retained(document, policy: policy)
            }
            if before != document.imported || beforeRetention != document.records.count {
                try write(document, at: url)
            } else if sameRevision, let cached, let policy {
                // The unchanged journal already passed the exact retention algorithm.
                // Reuse that proof until its oldest event expires or policy/revision changes.
                journalCache.values.setObject(CachedDocument(revision: cached.revision, document: document,
                    cost: cached.cost, validatedPolicy: policy), forKey: url as NSURL, cost: cached.cost)
            }
            return document.records
        }
    }
    /// Prove retirement against the physical, retained, whole-plan journal.
    /// Policy-excluded events remain recoverable in the byte-verified legacy
    /// backup; a missing eligible event must still prevent retirement.
    static func verifyRetainedLegacyImport(_ events: [ElephantoActivityEvent], at log: URL) throws {
        guard let context = ElephantoLogContext.load(in: log.deletingLastPathComponent()) else { throw POSIXError(.EIO) }
        let root = root(for: log)
        let url = file(in: root)
        try ElephantoLogFile.withLock(at: url) {
            // An absent journal is a valid initial read state, but cannot prove
            // retirement. Bypass cached documents for the persisted readback.
            guard currentRevision(url) != nil else { throw POSIXError(.EIO) }
            let saved = try read(url, useCache: false)
            guard saved.version == 1 else { throw POSIXError(.EIO) }
            var combined = saved
            let role = log.deletingLastPathComponent() == root ? "Primary" :
                (ElephantoDestinationHistory.load(in: root).first { $0.target == context.destination }?.originalRole ?? "Secondary")
            var byKey: [String: Record] = [:]
            for record in saved.records {
                guard byKey.updateValue(record, forKey: record.key) == nil else { throw POSIXError(.EIO) }
            }
            for event in events {
                let record = Record(source: context.source, destination: context.destination, role: role, event: event)
                if let existing = byKey[record.key] {
                    // The four-column legacy format cannot carry a typed run ID.
                    // Retain that enrichment and the original source/role, but
                    // reject a conflicting explicit ID or any changed legacy field.
                    var comparable = event
                    if comparable.syncHistoryRunID == nil { comparable.syncHistoryRunID = existing.event.syncHistoryRunID }
                    if comparable.globalControlTransitionID == nil { comparable.globalControlTransitionID = existing.event.globalControlTransitionID }
                    guard existing.event == comparable else { throw POSIXError(.EIO) }
                } else {
                    combined.records.append(record)
                    byKey[record.key] = record
                }
            }
            combined.records.sort { $0.event.date > $1.event.date }
            let expected: Document
            if let policy = ElephantoHistoryRetentionPolicy.managedPolicy(for: root) {
                expected = try retained(combined, policy: policy, now: Date())
            } else { expected = combined }
            // Full records from every destination and exact JSON/marker overhead
            // participate in the same retention algorithm used to persist history.
            guard expected.records == saved.records else { throw POSIXError(.EIO) }
        }
    }

    static func load(_ log: URL) throws -> [ElephantoActivityEvent] {
        guard let context = ElephantoLogContext.load(in: log.deletingLastPathComponent()) else { return [] }
        return try records(in: root(for: log)).filter { $0.destination == context.destination }.map(\.event)
    }
    static func recordedEventsOnly(_ log: URL) throws -> [ElephantoActivityEvent]? {
        guard let context = ElephantoLogContext.load(in: log.deletingLastPathComponent()) else { return nil }
        // Missing unified history may still have an unmigrated legacy journal.
        // A present empty document remains authoritative after retention.
        // Copy Summary has a tighter read bound than the normal history browser.
        guard let data = try SyncHistoryStorage.readIfPresent(file(in: root(for: log)),
            maximumBytes: 2 * 1024 * 1024) else { return nil }
        let document = try JSONDecoder().decode(Document.self, from: data)
        return document.records.filter { $0.destination == context.destination }
            .map(\.event).sorted { $0.date > $1.date }
    }
    @discardableResult
    static func append(_ event: ElephantoActivityEvent, to log: URL, context suppliedContext: ElephantoLogContext? = nil,
                       shouldAppend: ([ElephantoActivityEvent]) -> Bool = { _ in true }) throws -> Bool {
        guard let context = suppliedContext ?? ElephantoLogContext.load(in: log.deletingLastPathComponent()) else { return false }
        let root = root(for: log)
        let url = file(in: root)
        return try ElephantoLogFile.withLock(at: url) {
            var document = try read(url)
            let importedBefore = document.imported
            migrate(&document, root: root)
            let lane = document.records.filter { $0.destination == context.destination }.map(\.event)
            guard shouldAppend(lane) else {
                if document.imported != importedBefore { try write(document, at: url) }
                return false
            }
            let role = log.deletingLastPathComponent() == root ? "Primary" : "Secondary"
            let record = Record(source: context.source, destination: context.destination, role: role, event: event)
            guard !document.records.contains(where: { $0.key == record.key }) else {
                if document.imported != importedBefore { try write(document, at: url) }
                return false
            }
            document.records.insert(record, at: 0)
            document.records.sort { $0.event.date > $1.event.date }
            try write(document, at: url)
            return true
        }
    }
}

/// Current plan identity, separate from dated events so renaming a plan does not
/// rewrite historical event details. Shared by foreground and background writers.
struct ElephantoLogContext: Codable, Equatable {
    let source: String
    let destination: String
    private static let fileName = ".plan-context.json"
    private static let start = "# Elephanto current plan\n"
    private static let end = "# End Elephanto current plan\n"

    init(source: String, destination: String) {
        self.source = source
        self.destination = destination
    }

    init(config: BackupConfig) {
        source = config.source
        destination = config.target
    }

    private static func safe(_ text: String) -> String {
        text.replacingOccurrences(of: "\t", with: "\\t")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    var tableValues: [String] {
        let sourceName = URL(fileURLWithPath: source).standardizedFileURL.lastPathComponent
        let destinationName = URL(fileURLWithPath: destination).standardizedFileURL.lastPathComponent
        return [sourceName, sourceName, destinationName, source, destination].map(Self.safe)
    }

    private var header: String {
        let values = tableValues
        return Self.start + "# Elephanto: \(values[0])\n# Source Folder: \(values[1])\n# Destination Folder: \(values[2])\n# Source Path: \(values[3])\n# Destination Path: \(values[4])\n" + Self.end
    }

    static func load(in directory: URL) -> Self? {
        let durable = ElephantoActivityHistory.durableFile(for: ElephantoActivityHistory.file(in: directory))?
            .deletingLastPathComponent().appendingPathComponent(fileName)
        for file in [directory.appendingPathComponent(fileName)] + [durable].compactMap({ $0 }) {
            if let data = try? Data(contentsOf: file), let context = try? JSONDecoder().decode(Self.self, from: data) { return context }
        }
        return nil
    }

    /// Called with saved configuration before logging, including existing plans.
    /// Formatting must not make an old error look like a new failure.
    static func configure(_ config: BackupConfig, in directory: URL) throws {
        // Import under the old context before a saved destination changes.
        let activity = ElephantoActivityHistory.file(in: directory)
        let context = Self(config: config)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let previous = load(in: directory), previous != context {
            _ = try ElephantoPlanHistory.load(activity)
        }
        let url = directory.appendingPathComponent(fileName)
        let changed = try ElephantoLogFile.withLock(at: url) {
            if load(in: directory) != context {
                let data = try encoder.encode(context)
                try ElephantoLogFile.write(String(decoding: data, as: UTF8.self), to: url)
                return true
            }
            return false
        }
        if let durable = ElephantoActivityHistory.durableFile(for: activity)?.deletingLastPathComponent().appendingPathComponent(fileName) {
            try ElephantoLogFile.withLock(at: durable) {
                let data = try encoder.encode(context)
                if (try? Data(contentsOf: durable)) != data { try data.write(to: durable, options: .atomic) }
            }
        }
        try ElephantoDiagnosticLog.prepare(in: directory)
        guard changed else { return }
        // Label existing output only. A plan without diagnostics creates no empty
        // error files, and merely opening Logs never generates a TSV export.
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                where file.pathExtension == "log" && file.lastPathComponent != ElephantoActivityHistory.fileName {
                try ElephantoLogFile.withLock(at: file) {
                    let body = try ElephantoLogFile.read(file)
                    // Keep empty files untouched, including a just-opened legacy
                    // stdout destination: replacing it would orphan its writer.
                    guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    guard try String(contentsOf: file, encoding: .utf8) != context.addingHeader(to: body) else { return }
                    try ElephantoLogFile.write(body, to: file, preserveDate: true)
                }
        }
    }

    static func removingHeader(from text: String) -> String {
        let marker = "# Newest first\n"
        let ordered = text.hasPrefix(marker)
        let body = ordered ? String(text.dropFirst(marker.count)) : text
        guard body.hasPrefix(start), let range = body.range(of: end) else { return text }
        return (ordered ? marker : "") + body[range.upperBound...]
    }

    func addingHeader(to text: String) -> String {
        let body = Self.removingHeader(from: text)
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return body }
        let marker = "# Newest first\n"
        if body.hasPrefix(marker) {
            return marker + header + body.dropFirst(marker.count)
        }
        return header + body
    }
}

/// Keeps destination identity across edits. A removed destination remains available
/// to History and Calendar even when it is no longer part of the running plan.
struct ElephantoDestinationHistoryRecord: Codable, Equatable {
    struct Interval: Codable, Equatable {
        var start: Date
        var end: Date?

        func contains(_ date: Date) -> Bool { date >= start && date <= (end ?? .distantFuture) }
        func overlaps(day: Date, calendar: Calendar) -> Bool {
            day <= calendar.startOfDay(for: end ?? .distantFuture)
                && day >= calendar.startOfDay(for: start)
        }
    }

    let target: String
    let originalRole: String
    let introducedAt: Date
    var retiredAt: Date?
    var activeIntervals: [Interval]? = nil

    var id: String { BackupPaths.destinationIdentity(target) }
    var intervals: [Interval] { activeIntervals ?? [.init(start: introducedAt, end: retiredAt)] }
}

enum ElephantoDestinationHistory {
    private static let fileName = "destination-history.json"

    private static func durableFile(in base: URL) -> URL? {
        ElephantoActivityHistory.durableFile(for: ElephantoActivityHistory.file(in: base))?
            .deletingLastPathComponent().appendingPathComponent(fileName)
    }

    static func load(in base: URL) -> [ElephantoDestinationHistoryRecord] {
        let url = base.appendingPathComponent(fileName)
        func records(at file: URL) -> [ElephantoDestinationHistoryRecord]? {
            (try? Data(contentsOf: file)).flatMap {
                try? JSONDecoder().decode([ElephantoDestinationHistoryRecord].self, from: $0)
            }
        }
        if let durable = durableFile(in: base), let saved = records(at: durable) { return saved }
        guard let legacy = records(at: url) else { return [] }
        if let durable = durableFile(in: base) {
            try? ElephantoLogFile.withLock(at: durable) {
                // A save can complete while this reader is migrating old data.
                // Never replace its newer destination identities with that read.
                guard !FileManager.default.fileExists(atPath: durable.path) else { return }
                try JSONEncoder().encode(legacy).write(to: durable, options: .atomic)
            }
        }
        return legacy
    }

    static func save(existing: [String], proposed: [String], in base: URL,
                     at date: Date) throws {
        var records = load(in: base)
        let oldTargets = existing
        for (index, target) in oldTargets.enumerated() where !records.contains(where: { $0.id == BackupPaths.destinationIdentity(target) }) {
            let directory = BackupPaths.destinationLogs(base: base, target: target, isPrimary: index == 0)
            let recorded = ElephantoActivityHistory.load(from: ElephantoActivityHistory.file(in: directory))
                .map(\.date).min()
            let fileDate = (try? directory.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            records.append(.init(target: target, originalRole: index == 0 ? "Primary" : "Secondary",
                                 introducedAt: recorded ?? fileDate ?? date, retiredAt: nil))
        }
        let newIDs = Set(proposed.map(BackupPaths.destinationIdentity))
        for index in records.indices {
            var intervals = records[index].intervals
            if newIDs.contains(records[index].id) {
                if records[index].retiredAt != nil {
                    intervals.append(.init(start: date, end: nil))
                }
                records[index].retiredAt = nil
            } else if records[index].retiredAt == nil {
                if !intervals.isEmpty { intervals[intervals.count - 1].end = date }
                records[index].retiredAt = date
            }
            records[index].activeIntervals = intervals
        }
        for (index, target) in proposed.enumerated() where !records.contains(where: { $0.id == BackupPaths.destinationIdentity(target) }) {
            records.append(.init(target: target, originalRole: index == 0 ? "Primary" : "Secondary",
                                 introducedAt: date, retiredAt: nil))
        }
        let data = try JSONEncoder().encode(records)
        if let durable = durableFile(in: base) {
            try ElephantoLogFile.withLock(at: durable) {
                try data.write(to: durable, options: .atomic)
            }
        }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try data.write(to: base.appendingPathComponent(fileName), options: .atomic)
    }

    static func known(in base: URL, current: [String]) -> [ElephantoDestinationHistoryRecord] {
        var records = load(in: base)
        let destinationRoot = base.appendingPathComponent("Destinations", isDirectory: true)
        for directory in (try? FileManager.default.contentsOfDirectory(
            at: destinationRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? [] {
            guard let context = ElephantoLogContext.load(in: directory),
                  !records.contains(where: { $0.id == BackupPaths.destinationIdentity(context.destination) }) else { continue }
            let eventDates = ElephantoActivityHistory.load(from: ElephantoActivityHistory.file(in: directory))
                .map(\.date)
            let firstEvent = eventDates.min()
            let fileDate = (try? directory.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            records.append(.init(target: context.destination, originalRole: "Former",
                                 introducedAt: firstEvent ?? fileDate ?? .distantPast,
                                 retiredAt: current.contains(where: { BackupPaths.destinationIdentity($0) == BackupPaths.destinationIdentity(context.destination) })
                                    ? nil : (eventDates.max() ?? fileDate ?? Date())))
        }
        for (index, target) in current.enumerated() where !records.contains(where: { $0.id == BackupPaths.destinationIdentity(target) }) {
            let directory = BackupPaths.destinationLogs(base: base, target: target, isPrimary: index == 0)
            let firstEvent = ElephantoActivityHistory.load(from: ElephantoActivityHistory.file(in: directory))
                .map(\.date).min()
            let fileDate = (try? directory.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            records.append(.init(target: target, originalRole: index == 0 ? "Primary" : "Secondary",
                                 introducedAt: firstEvent ?? fileDate ?? .distantPast, retiredAt: nil))
        }
        return records
    }
}

/// A stable sidecar lock survives atomic replacement of the readable log file.
/// All current app/worker writers use it; readers see either complete version.
enum ElephantoLogFile {
    static func withLock<T>(at url: URL, exclusive: Bool = true, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lock = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".lock")
        let fd = Darwin.open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { Darwin.close(fd) }
        var lockInfo = stat()
        guard fstat(fd, &lockInfo) == 0, (lockInfo.st_mode & S_IFMT) == S_IFREG,
              lockInfo.st_uid == geteuid(), lockInfo.st_nlink == 1 else { throw POSIXError(.EACCES) }
        guard flock(fd, exclusive ? LOCK_EX : LOCK_SH) == 0 else { throw POSIXError(.EIO) }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    static func read(_ url: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        return ElephantoLogContext.removingHeader(from: try String(contentsOf: url, encoding: .utf8))
    }

    static func write(_ text: String, to url: URL, preserveDate: Bool = false) throws {
        let date = preserveDate ? (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate : nil
        let temporary = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + "." + UUID().uuidString + ".tmp")
        let fd = Darwin.open(temporary.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close(); try? FileManager.default.removeItem(at: temporary) }
        let output = url.pathExtension == "log"
            ? ElephantoLogContext.load(in: url.deletingLastPathComponent())?.addingHeader(to: text) ?? text
            : text
        try handle.write(contentsOf: Data(output.utf8))
        try handle.synchronize()
        try handle.close()
        guard Darwin.rename(temporary.path, url.path) == 0 else { throw POSIXError(.EIO) }
        if let date { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
    }
}

/// Newest records first; preserve the natural line order within each diagnostic.
enum ElephantoDiagnosticLog {
    static let fileName = "diagnostics.log"
    static let quietCheck = "Elephanto Live checked the source; no content changes."
    private static let prefix = "# Logged at "
    private struct Record {
        let date: Date?
        let text: String
        var channel: String? = nil
        var legacyModified: Date? = nil

        func matchesImportedIncident(_ other: Record) -> Bool {
            guard date == other.date, text == other.text, channel == other.channel else { return false }
            switch (legacyModified, other.legacyModified) {
            case let (left?, right?):
                // ISO log timestamps preserve milliseconds; the source filesystem
                // may retain finer precision when an interrupted import is retried.
                return abs(left.timeIntervalSince(right)) < 0.001
            case (nil, nil): return true
            default: return false
            }
        }
    }
    private final class CachedRecords: NSObject {
        let revision: String
        let records: [Record]
        init(revision: String, records: [Record]) { self.revision = revision; self.records = records }
    }
    // NSCache's operations are thread-safe; cached arrays are immutable. A worker's
    // atomic replacement changes the inode even when its timestamp is preserved.
    private final class RecordCache: @unchecked Sendable {
        let values = NSCache<NSURL, CachedRecords>()
        init() { values.countLimit = 32; values.totalCostLimit = 32 * 1024 * 1024 }
    }
    private static let recordCache = RecordCache()

    private static func revision(of url: URL) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1 else { return nil }
        return "\(info.st_dev)|\(info.st_ino)|\(info.st_size)|\(info.st_mtimespec.tv_sec)|\(info.st_mtimespec.tv_nsec)|\(info.st_mode)"
    }

    private static func storedRecords(at url: URL) throws -> [Record] {
        let before = revision(of: url)
        if let before, let cached = recordCache.values.object(forKey: url as NSURL), cached.revision == before { return cached.records }
        let text = try readStorage(url)
        let records = parse(text)
        if let before, revision(of: url) == before {
            recordCache.values.setObject(CachedRecords(revision: before, records: records), forKey: url as NSURL, cost: text.utf8.count)
        }
        return records
    }

    private static func readStorage(_ url: URL) throws -> String {
        guard url.lastPathComponent == fileName else { return try ElephantoLogFile.read(url) }
        var info = stat()
        if lstat(url.path, &info) != 0 {
            guard errno == ENOENT else { throw POSIXError(.EIO) }
            return ""
        }
        return ElephantoLogContext.removingHeader(from: String(decoding: try legacyBytes(at: url), as: UTF8.self))
    }

    /// Mode-specific URLs are logical channels, retained for old job descriptions
    /// and readers. Configured plans write one owner-only physical file per lane.
    static func storageURL(for url: URL) -> URL {
        let unified = url.deletingLastPathComponent().appendingPathComponent(fileName)
        guard (ElephantoLogContext.load(in: url.deletingLastPathComponent()) != nil || FileManager.default.fileExists(atPath: unified.path)),
              url.pathExtension == "log", url.lastPathComponent != ElephantoActivityHistory.fileName else { return url }
        return url.deletingLastPathComponent().appendingPathComponent(fileName)
    }

    static func text(at url: URL) throws -> String {
        let storage = storageURL(for: url)
        guard storage != url else { return try readStorage(url) }
        let records = try storedRecords(at: storage).filter { $0.channel == url.lastPathComponent }
        // Read unmigrated legacy output too, including older workers that recreate
        // a mode log. The next preparation safely imports that output.
        return render(records + parse(try legacyTextIfPresent(at: url)))
    }

    /// Publish imported records before retiring legacy files. Every original is
    /// copied and byte-verified in a timestamped backup first; interrupted imports
    /// are retryable. No user backup contents or durable history are removed.
    static func prepare(in directory: URL) throws {
        let fm = FileManager.default
        let storage = directory.appendingPathComponent(fileName)
        guard ElephantoLogContext.load(in: directory) != nil else { return }
        for file in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where file.pathExtension == "log" {
            var info = stat()
            guard lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  info.st_uid == geteuid(), info.st_nlink == 1 else { throw POSIXError(.EACCES) }
        }
        var backup: URL?
        try ElephantoLogFile.withLock(at: storage) {
            for old in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                where old.pathExtension == "log" && old.lastPathComponent != fileName
                    && old.lastPathComponent != ElephantoActivityHistory.fileName {
                try ElephantoLogFile.withLock(at: old) {
                    let bytes = try legacyBytes(at: old)
                    let modified = (try old.resourceValues(forKeys: [.contentModificationDateKey])).contentModificationDate
                    var oldInfo = stat()
                    guard lstat(old.path, &oldInfo) == 0 else { throw POSIXError(.EIO) }
                    var records = parse(try readStorage(storage))
                    var matched = Set<Int>()
                    for var incoming in parse(ElephantoLogContext.removingHeader(from: String(decoding: bytes, as: UTF8.self))) {
                        incoming.channel = old.lastPathComponent
                        incoming.legacyModified = incoming.date == nil ? modified : nil
                        if let index = records.indices.first(where: { !matched.contains($0)
                            && records[$0].matchesImportedIncident(incoming) }) { matched.insert(index) }
                        else { records.append(incoming); matched.insert(records.count - 1) }
                    }
                    let original = try readStorage(storage)
                    let merged = render(retainedRecords(records, at: storage))
                    if original != merged {
                        var previous = stat()
                        let hadPrevious = lstat(storage.path, &previous) == 0
                        let left = oldInfo.st_mtimespec, right = previous.st_mtimespec
                        let latest = hadPrevious && (right.tv_sec > left.tv_sec || (right.tv_sec == left.tv_sec && right.tv_nsec > left.tv_nsec)) ? right : left
                        try ElephantoLogFile.write(merged, to: storage)
                        var times = [hadPrevious ? previous.st_atimespec : oldInfo.st_atimespec, latest]
                        guard utimensat(AT_FDCWD, storage.path, &times, 0) == 0 else { throw POSIXError(.EIO) }
                    }
                    try preserveLegacy(old, bytes: bytes, in: directory, backup: &backup)
                }
            }
        }
        let activity = ElephantoActivityHistory.file(in: directory)
        try ElephantoActivityHistory.backfillPlanFolderDiagnostics(at: activity)
        if let durable = ElephantoActivityHistory.durableFile(for: activity), fm.fileExists(atPath: activity.path) {
            try ElephantoActivityHistory.normalize(at: activity)
            try ElephantoLogFile.withLock(at: durable) {
                let bytes = try legacyBytes(at: activity)
                let events = ElephantoActivityHistory.parseLegacyEvents(
                    ElephantoLogContext.removingHeader(from: String(decoding: bytes, as: UTF8.self)))
                if ElephantoPlanHistory.hasContext(activity) {
                    try ElephantoPlanHistory.verifyRetainedLegacyImport(events, at: activity)
                } else {
                    let saved = ElephantoActivityHistory.loadUnlocked(from: durable)
                    guard events.allSatisfy(saved.contains) else { throw POSIXError(.EIO) }
                }
                try preserveLegacy(activity, bytes: bytes, in: directory, backup: &backup)
            }
        }
        let table = directory.appendingPathComponent(ElephantoActivityHistory.tableFileName)
        if fm.fileExists(atPath: table.path) {
            try ElephantoLogFile.withLock(at: table) {
                try preserveLegacy(table, bytes: legacyBytes(at: table), in: directory, backup: &backup)
            }
        }
    }

    private static func legacyBytes(at url: URL) throws -> Data {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1 else { throw POSIXError(.EACCES) }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino,
              opened.st_nlink == 1, opened.st_uid == geteuid() else { throw POSIXError(.EACCES) }
        return try handle.readToEnd() ?? Data()
    }

    private static func legacyTextIfPresent(at url: URL) throws -> String {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            guard errno == ENOENT else { throw POSIXError(.EIO) }
            return ""
        }
        return ElephantoLogContext.removingHeader(from: String(decoding: try legacyBytes(at: url), as: UTF8.self))
    }

    private static func preserveLegacy(_ url: URL, bytes: Data, in directory: URL, backup: inout URL?) throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let fm = FileManager.default
        if backup == nil {
            let created = directory.appendingPathComponent("Legacy Logs_bkp_" + formatter.string(from: Date()) + "_" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: created, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            backup = created
        }
        guard let backup else { throw POSIXError(.EIO) }
        let copy = backup.appendingPathComponent(url.lastPathComponent)
        try fm.copyItem(at: url, to: copy)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
        guard try legacyBytes(at: copy) == bytes, try legacyBytes(at: url) == bytes else { throw POSIXError(.EIO) }
        try fm.removeItem(at: url)
    }

    /// Return the recent block for this operation, so a previous incident cannot
    /// explain a new failure. Share parsed records across repeated UI reads.
    static func recentMessages(at url: URL, since: Date? = nil) -> String? {
        recentRecord(at: url, since: since)?.message
    }

    static func recentRecord(at url: URL, since: Date? = nil,
        accepting: ((String) -> Bool)? = nil) -> (date: Date, message: String)? {
        let storage = storageURL(for: url)
        let records: [Record]
        if storage != url {
            guard let shared = try? storedRecords(at: storage), let legacy = try? legacyTextIfPresent(at: url) else { return nil }
            records = shared.filter { $0.channel == url.lastPathComponent } + parse(legacy)
        } else {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: 65_536) else { return nil }
            records = parse(ElephantoLogContext.removingHeader(from: String(decoding: data, as: UTF8.self)))
        }
        guard let newest = records.enumerated().lazy.filter({ accepting?($0.element.text) ?? true }).max(by: {
            // Imported legacy output retains its original modification date.
            // An older timestamped failure must not hide a newer legacy failure.
            let left = $0.element.date ?? $0.element.legacyModified ?? .distantPast
            let right = $1.element.date ?? $1.element.legacyModified ?? .distantPast
            return left == right ? $0.offset > $1.offset : left < right
        })?.element else { return nil }
        let changed = (try? storage.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let since {
            // Logged timestamps have millisecond precision; the filesystem date
            // still proves this log was changed by the current manual run.
            let cutoff = Date(timeIntervalSince1970: floor(since.timeIntervalSince1970 * 1000) / 1000)
            guard let date = newest.date, date >= cutoff, let changed, changed >= since else { return nil }
        }
        guard let date = newest.date ?? newest.legacyModified ?? changed else { return nil }
        // Tool output can put ENOSPC after thousands of ordinary file lines.
        // Keep that cause from this incident without including an older record.
        let limit = 4096
        var message = String(newest.text.prefix(limit))
        if newest.text.count > limit,
           let storageLine = newest.text.components(separatedBy: .newlines).first(where: BackupFailureReason.containsStorageError),
           !BackupFailureReason.containsStorageError(message) {
            let evidence = String(storageLine.prefix(1024))
            message = String(message.prefix(limit - evidence.count - 1)) + "\n" + evidence
        }
        return (date, message)
    }

    struct Addition {
        let message: String
        let url: URL
        let date: Date
        var deduplicationKey: String? = nil
        var unified = false
    }

    private static func safeMessage(_ message: String) -> String {
        cleaned(message).components(separatedBy: "\n").map { line in
            [prefix, "# Historical output — timestamp unavailable", "# Diagnostic channel: ",
             "# Original file modified at ", "# Folder activity: "].contains(where: line.hasPrefix) ? "\\" + line : line
        }.joined(separator: "\n")
    }

    static func prepend(_ message: String, to url: URL, at date: Date = Date(), deduplicationKey: String? = nil, unified: Bool = false) throws {
        try prepend([Addition(message: message, url: url, date: date, deduplicationKey: deduplicationKey, unified: unified)])
    }

    /// One lock/read/merge/write per physical channel. Backfilling N incidents
    /// never reparses or rewrites the growing log N times. Stable reversed input
    /// preserves the former prepend ordering for equal timestamps.
    static func prepend(_ additions: [Addition]) throws {
        var channels: [URL: URL] = [:]
        var grouped: [URL: [Addition]] = [:]
        for addition in additions {
            let storage: URL
            if addition.unified { storage = addition.url.deletingLastPathComponent().appendingPathComponent(fileName) }
            else if let cached = channels[addition.url] { storage = cached }
            else { storage = storageURL(for: addition.url); channels[addition.url] = storage }
            grouped[storage, default: []].append(addition)
        }
        for (storage, additions) in grouped {
            try ElephantoLogFile.withLock(at: storage) {
                let saved = try storedRecords(at: storage)
                var known = Set<String>()
                for record in saved {
                    for line in record.text.split(separator: "\n") where line.hasPrefix("# Folder activity: ") {
                        known.insert((record.channel ?? "") + "\0" + line)
                    }
                }
                var appended: [Record] = []
                for addition in additions {
                    let message = safeMessage(addition.message)
                    guard !message.isEmpty else { continue }
                    let channel = storage != addition.url ? addition.url.lastPathComponent : nil
                    let marker = addition.deduplicationKey.map { "# Folder activity: " + $0 }
                    if let marker, !known.insert((channel ?? "") + "\0" + marker).inserted { continue }
                    appended.append(Record(date: addition.date, text: marker.map { $0 + "\n" + message } ?? message, channel: channel))
                }
                guard !appended.isEmpty else { return }
                let merged = retainedRecords(orderedRecords(Array(appended.reversed()) + saved), at: storage)
                let text = render(merged)
                try ElephantoLogFile.write(text, to: storage)
                // The writer already owns the parsed records. Publish its exact
                // new revision so the next poll does not decode every timestamp
                // and allocate a second copy of the same large diagnostic log.
                if let revision = revision(of: storage) {
                    recordCache.values.setObject(CachedRecords(revision: revision, records: merged),
                        forKey: storage as NSURL, cost: text.utf8.count)
                }
            }
        }
    }

    static func normalize(at url: URL) throws {
        if storageURL(for: url) != url { try prepare(in: url.deletingLastPathComponent()); return }
        try ElephantoLogFile.withLock(at: url) {
            let original = try readStorage(url)
            let normalized = render(retainedRecords(parse(original), at: url))
            if original != normalized { try ElephantoLogFile.write(normalized, to: url, preserveDate: true) }
        }
    }

    private static func retainedRecords(_ records: [Record], at url: URL, now: Date = Date()) -> [Record] {
        guard let policy = ElephantoHistoryRetentionPolicy.managedPolicy(for: url.deletingLastPathComponent()) else { return records }
        let cutoff = policy.diagnosticCutoff(now: now)
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let headerBytes = ElephantoLogContext.load(in: url.deletingLastPathComponent())
            .map { $0.addingHeader(to: "x").utf8.count - 1 } ?? 0
        let maximum = max(0, policy.diagnosticMaximumBytes - headerBytes)
        var bytes = 0
        var retained: [Record] = []
        for var record in orderedRecords(records) {
            // Undated legacy text remains undated. Its original modification
            // date, when known, determines expiry without inventing event dates.
            if let date = record.date ?? record.legacyModified ?? modified, date < cutoff { continue }
            var size = render([record]).utf8.count
            if size > maximum {
                let marker = "\n[Diagnostic output truncated to the configured file-size limit.]\n… "
                let budget = max(0, maximum - 2048)
                let encoded = Data(record.text.utf8)
                // Keep the tail too: command-line tools often print the actual
                // failure after a long list of otherwise ordinary file output.
                let retainedText = String(decoding: encoded.prefix(budget / 2), as: UTF8.self)
                    + marker + String(decoding: encoded.suffix(budget / 2), as: UTF8.self)
                record = Record(date: record.date,
                    text: retainedText,
                    channel: record.channel, legacyModified: record.legacyModified)
                size = render([record]).utf8.count
            }
            guard bytes + size <= maximum else { continue }
            bytes += size; retained.append(record)
        }
        return retained
    }

    private static func cleaned(_ text: String) -> String {
        text.components(separatedBy: "\n").filter { $0 != quietCheck }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parse(_ text: String) -> [Record] {
        let text = cleaned(text)
        guard !text.isEmpty else { return [] }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let legacy = DateFormatter()
        legacy.locale = Locale(identifier: "en_US_POSIX")
        legacy.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        var records: [Record] = []
        var pending: [String] = []
        var date: Date?
        var channel: String?
        var legacyModified: Date?
        var headed = false
        func flush() {
            if !pending.isEmpty { records.append(Record(date: date, text: pending.joined(separator: "\n"), channel: channel, legacyModified: legacyModified)) }
            pending = []
        }
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix(prefix) {
                flush(); date = iso.date(from: String(line.dropFirst(prefix.count))); channel = nil; legacyModified = nil; headed = true
            } else if line == "# Historical output — timestamp unavailable" {
                flush(); date = nil; channel = nil; legacyModified = nil; headed = true
            } else if headed, pending.isEmpty, channel == nil, line.hasPrefix("# Diagnostic channel: ") {
                channel = String(line.dropFirst("# Diagnostic channel: ".count))
            } else if headed, pending.isEmpty, line.hasPrefix("# Original file modified at ") {
                legacyModified = iso.date(from: String(line.dropFirst("# Original file modified at ".count)))
            } else {
                pending.append(line)
                if !headed, let range = line.range(of: "completed at "), line.hasSuffix("."),
                   let completed = legacy.date(from: String(line[range.upperBound...].dropLast())) {
                    date = completed; flush(); date = nil
                }
            }
        }
        flush()
        return records
    }

    private static func orderedRecords(_ records: [Record]) -> [Record] {
        records.enumerated().sorted {
            let left = $0.element.date ?? $0.element.legacyModified ?? .distantPast
            let right = $1.element.date ?? $1.element.legacyModified ?? .distantPast
            return left == right ? $0.offset < $1.offset : left > right
        }.map(\.element)
    }

    private static func render(_ records: [Record]) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return orderedRecords(records).map { record in
            let header = record.date.map { prefix + iso.string(from: $0) }
                ?? "# Historical output — timestamp unavailable"
            let channel = record.channel.map { "# Diagnostic channel: " + $0 + "\n" } ?? ""
            let modified = record.legacyModified.map { "# Original file modified at " + iso.string(from: $0) + "\n" } ?? ""
            return header + "\n" + channel + modified + record.text + "\n"
        }.joined()
    }
}

/// Process IDs are diagnostic context, not a new failure cause. Keep the full
/// transcript on disk and ignore only the rsync process prefix for incident identity.
enum ElephantoFailureFingerprint {
    private static let rsyncPrefix = try? NSRegularExpression(pattern: #"\brsync\([0-9]+\)(?=:)"#)
    static func normalized(_ detail: String) -> String {
        let range = NSRange(detail.startIndex..<detail.endIndex, in: detail)
        return (rsyncPrefix?.stringByReplacingMatches(in: detail, range: range, withTemplate: "rsync") ?? detail)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}


extension ElephantoHistoryPresentation {
    /// History's display identity includes the recorded destination. Build it
    /// once the same way for visible rows and their captured-size index.
    static func timelineEvent(_ event: ElephantoActivityEvent, destination: String) -> ElephantoActivityEvent {
        ElephantoActivityEvent(date: event.date, kind: event.kind, title: event.title,
            detail: detail(event.detail, title: event.title, destination: destination) + "\nDestination: " + destination,
            syncHistoryRunID: event.syncHistoryRunID, globalControlTransitionID: event.globalControlTransitionID)
    }
}
