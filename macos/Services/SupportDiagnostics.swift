import Foundation

/// A single plain-text document is also the source of the rich clipboard formats.
/// Section names are fixed; journal messages and identifiers never become headings.
enum SupportReportLayout {
    static let title = "Elephanto support summary"
    static let headings: Set<String> = ["App", "Selected plan", "Archives", "Recent backup activity",
        "Earlier failures", "Latest recorded results", "Destination status", "Automatic backup service", "Missing diagnostic context", "Report limits", "Privacy"]
    struct Section: Sendable {
        let title: String
        let lines: [String]
    }
    static let privacy = Section(title: "Privacy", lines: [
        "Names, paths, file contents, raw logs, credentials and persistent identifiers are excluded.",
        "Destination numbers cover all plans in this report. Nothing is uploaded."
    ])
    static func text(sections: [Section], includeTitle: Bool = true) -> String {
        let blocks = sections.map { ([$0.title] + $0.lines).joined(separator: "\n") }
        return ((includeTitle ? [title, "Copying does not run repairs or upload data."] : []) + blocks).joined(separator: "\n\n")
    }
}

/// Allowlisted settings and technical outcomes. Private journal fields are never exported.
struct SupportDiagnostics {
    let version: String
    let build: String
    let systemVersion: String
    let state: BackupSyncState
    let mode: BackupSyncMode?
    let destinationCount: Int
    let archivesEnabled: Bool
    let frequency: String?
    let everyDays: Int
    let retention: Int
    let protectedArchives: Bool
    var issue: BackupFailureReason.Kind? = nil
    var allBackupsPaused = false
    var backupPauseNeedsAttention = false
    var publicVersionLabel: String? = nil

    private var stateLabel: String {
        switch state {
        case .notScheduled: "No schedule"
        case .scheduled: "Scheduled"
        case .active: "Active"
        case .paused: "Paused"
        case .accessRequired: "Folder access required"
        case .sourceUnavailable: "Source unavailable"
        case .destinationUnavailable: "Destination unavailable"
        case .failed: "Operation failed"
        case .recovering: "Recovering"
        case .backgroundStarting: "Background service starting"
        case .backgroundUnavailable: "Background service unavailable"
        case .stopped: "Stopped"
        }
    }
    var sections: [SupportReportLayout.Section] {
        let days = min(max(1, everyDays), 365)
        let cycle = frequency == "days" ? "Every \(days) calendar day\(days == 1 ? "" : "s")"
            : frequency == "monthly" ? "Monthly" : "Weekly"
        let retained = min(max(1, retention), frequency == "monthly" ? 2 : 8)
        let retentionLabel = "Keep up to \(retained) verified archive\(retained == 1 ? "" : "s") per destination"
        return [
            .init(title: "App", lines: [publicVersionLabel ?? "Version \(version)", "macOS: \(systemVersion)"]),
            .init(title: "Selected plan", lines: ["State: \(stateLabel) · Mode: \(mode?.title ?? "No selected plan")",
                "Issue category: \(issue?.rawValue.capitalized ?? "None recorded")",
                "Configured destinations: \(destinationCount) · Global backup control: \(backupPauseNeedsAttention ? "Needs attention; new work blocked" : allBackupsPaused ? "All backups paused" : "Enabled")"]),
            .init(title: "Archives", lines: ["Archive schedule: \(archivesEnabled ? cycle : "Off")",
                "Retention limit: \(archivesEnabled ? retentionLabel : "Not applicable")",
                "Archive protection setting: \(protectedArchives ? "Enabled" : "Off")",
                "Saved settings only. Folder access, existing archive counts and key availability are not verified."])
        ]
    }
    var text: String { SupportReportLayout.text(sections: sections + [SupportReportLayout.privacy]) }

}

extension BackupController {
    var supportDiagnostics: SupportDiagnostics {
        let selected = backupConfiguration(useSavedSchedule: true)
        return SupportDiagnostics(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown",
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unknown",
            systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            state: syncState, mode: selected?.resolvedSyncMode,
            destinationCount: selected.map { $0.secondaryTarget?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? 2 : 1 } ?? 0,
            archivesEnabled: selected?.archivesEnabled ?? false, frequency: selected?.archiveFrequency,
            everyDays: selected?.archiveEveryDays ?? 1, retention: selected?.archiveRetention ?? 0,
            protectedArchives: selected?.archivesEnabled == true && selected?.archiveSecurityKeyID != nil,
            issue: backupFailureReason?.kind, allBackupsPaused: allBackupsPaused,
            backupPauseNeedsAttention: globalBackupControlIssue != nil,
            publicVersionLabel: AppUpdateChecker.shared.versionLabel)
    }
}

/// The export schema deliberately has no free-form event message or persistent identifier.
/// Aliases are assigned anew for each report, solely to correlate attempts in that report.
enum SupportTechnicalEvents {
    static func destinationAliases(snapshot: SyncHistoryStore.Snapshot, currentTargets: [String] = []) -> [String: Int] {
        var result: [String: Int] = [:]
        var seen = Set<String>()
        let records = snapshot.records.filter { $0.isRunSummary && seen.insert($0.id).inserted }.sorted { $0.date > $1.date }.prefix(100)
        for target in currentTargets + records.map(\.destination) where result[target] == nil { result[target] = result.count + 1 }
        return result
    }
    private struct Lane: Hashable {
        let destination: String
        let mode: SyncHistoryMode
    }
    private struct FailureKey: Hashable {
        let lane: Lane
        let stage: String
        let cause: String
        let build: Int?
        let exit: Int32?
        let safety: String?
    }

    static func text(snapshot: SyncHistoryStore.Snapshot, now: Date = Date()) -> String {
        SupportReportLayout.text(sections: sections(snapshot: snapshot, now: now) + [SupportReportLayout.privacy], includeTitle: false)
    }

    static func sections(snapshot: SyncHistoryStore.Snapshot, now: Date = Date(), aliases: [String: Int]? = nil) -> [SupportReportLayout.Section] {
        // Bound the report independently of the reader. Deduplicate journal aliases
        // without exporting identifiers or trusting any free-form journal strings.
        var seen = Set<String>()
        let summaries = snapshot.records.filter { $0.isRunSummary && seen.insert($0.id).inserted }
            .sorted { $0.date > $1.date }
        let records = Array(summaries.prefix(100))
        var destinations: [String: Int] = aliases ?? [:]
        for record in records where destinations[record.destination] == nil {
            destinations[record.destination] = destinations.count + 1
        }
        func laneText(_ lane: Lane) -> String {
            "Destination \(destinations[lane.destination] ?? 0) · \(lane.mode.title)"
        }
        func age(_ date: Date) -> String {
            let elapsed = now.timeIntervalSince(date)
            guard elapsed.isFinite, elapsed >= 0, elapsed < 315_576_000 else { return "time unavailable" }
            let minutes = Int(elapsed / 60)
            if minutes < 60 { return "\(minutes)m ago" }
            if minutes < 1440 { return "\(minutes / 60)h \(minutes % 60)m ago" }
            return "\(minutes / 1440)d \((minutes % 1440) / 60)h ago"
        }
        func validBuild(_ build: Int?) -> Int? {
            guard let build, (1...999_999_999).contains(build) else { return nil }
            return build
        }
        func validExit(_ code: Int32?) -> Int32? {
            guard let code, (0...255).contains(code) else { return nil }
            return code
        }
        let omitted = max(0, snapshot.omittedRecords).addingReportingOverflow(max(0, summaries.count - records.count))
        let failures = records.filter { $0.status == .failed }
        let successes = records.filter { $0.status == .succeeded }
        var overview = ["All plans · Recorded history, not a current health check."]
        if records.isEmpty { overview.append("No recorded run outcomes available.") }
        else { overview.append("\(records.count) outcomes · \(successes.count) succeeded · \(failures.count) failed · \(records.count - failures.count - successes.count) other") }
        var sections = [SupportReportLayout.Section(title: "Recent backup activity", lines: overview)]
        var failureLines: [String] = []

        var groups: [FailureKey: [SyncHistoryRecord]] = [:]
        var order: [FailureKey] = []
        for record in failures {
            let d = record.diagnostic
            let key = FailureKey(lane: Lane(destination: record.destination, mode: record.mode),
                stage: d?.stage?.rawValue ?? "not captured", cause: d?.cause?.rawValue ?? "not captured",
                build: validBuild(d?.workerBuild), exit: validExit(d?.processExitCode), safety: d?.archiveSafety?.rawValue)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(record)
        }
        if failures.isEmpty { failureLines.append("No failures in this sample.") }
        for key in order.prefix(8) {
            guard let attempts = groups[key], let latest = attempts.first, let earliest = attempts.last else { continue }
            var timing = "Last failure: \(age(latest.date))"
            if age(earliest.date) != age(latest.date) { timing += " · First: \(age(earliest.date))" }
            var details: [String] = []
            if let stage = latest.diagnostic?.stage { details.append("Stage: " + stageLabel(stage)) }
            if let cause = latest.diagnostic?.cause { details.append("Cause: " + causeLabel(cause)) }
            if let code = key.exit { details.append("Exit code \(code)") }
            if key.safety != nil { details.append("Existing archives kept") }
            // A successful control command, different destination or different
            // operation cannot establish recovery of a failed backup operation.
            let laterSuccess = successes.contains {
                $0.controlAction == nil && $0.destination == key.lane.destination && $0.mode == key.lane.mode
                    && $0.date > latest.date && $0.date <= now && latest.date <= now
            }
            failureLines.append("• \(laneText(key.lane)) — \(attempts.count) attempt\(attempts.count == 1 ? "" : "s"); \(laterSuccess ? "later success observed" : "no later success in this sample")")
            failureLines.append("  " + timing)
            if !details.isEmpty { failureLines.append("  " + details.joined(separator: " · ")) }
        }
        if order.count > 8 { failureLines.append("\(order.count - 8) additional failure groups omitted.") }
        var latestLines: [String] = []
        var lanes = Set<Lane>()
        let latest = records.filter { lanes.insert(Lane(destination: $0.destination, mode: $0.mode)).inserted }
        // Keep the same eight-operation limit, but group operations by destination
        // so Live and Archive results no longer look like separate backup folders.
        let visible = Array(latest.prefix(8))
        var destinationOrder: [String] = []
        for record in visible where !destinationOrder.contains(record.destination) { destinationOrder.append(record.destination) }
        for destination in destinationOrder {
            latestLines.append("• Destination \(destinations[destination] ?? 0)")
            for record in visible where record.destination == destination {
                var fields = ["\(record.mode.title): \(record.status.title)", age(record.date)]
                if record.status == .succeeded, record.controlAction == nil, let outcome = record.liveOutcome {
                    fields.append(outcome == .changes ? "files copied" : outcome == .unchangedCheck ? "no file changes" : "sync resumed")
                }
                if record.status == .skipped { fields.append("Reason: " + (skipLabel(record) ?? "Not captured")) }
                if let action = record.controlAction { fields.append("Control: " + action.title) }
                latestLines.append("  " + fields.joined(separator: " · "))
            }
        }
        if latest.count > 8 { latestLines.append("\(latest.count - 8) additional destination/operation summaries omitted.") }
        if !latestLines.isEmpty { sections.append(.init(title: "Latest recorded results", lines: latestLines)) }
        if !records.isEmpty { sections.append(.init(title: "Earlier failures", lines: failureLines)) }
        var limits = ["Reads up to 16 journals (2 MB each) and shows up to 100 outcomes."]
        let unreadable = max(0, snapshot.unreadableFiles)
        let omittedCount = omitted.overflow ? Int.max : omitted.partialValue
        if unreadable > 0 || omittedCount > 0 {
            limits.append("\(unreadable) journal\(unreadable == 1 ? "" : "s") unavailable or skipped · \(omittedCount) records omitted")
        }
        var missing: [String] = []
        for issue in snapshot.diagnosticReadIssues.prefix(8) {
            let explanation: String
            switch issue.reason {
            case .sizeLimit: explanation = "Exceeds the 2 MB report read limit; retained history was kept."
            case .invalidJournal: explanation = "Journal format could not be decoded."
            case .accessOrSafety: explanation = "Access or file-safety checks prevented reading."
            case .readFailure: explanation = "Journal could not be read."
            case .journalLimit: explanation = "Outside the 16-journal report limit."
            }
            missing.append("• Journal \(issue.journal): " + explanation)
        }
        let unknownReads = max(0, snapshot.unreadableFiles - snapshot.diagnosticReadIssues.count)
        if unknownReads > 0 { missing.append("• \(unknownReads) excluded journal(s) have no captured read-failure category.") }
        let gaps = [("stage", failures.filter { $0.diagnostic?.stage == nil }.count),
            ("cause", failures.filter { $0.diagnostic?.cause == nil }.count),
            ("exit code", failures.filter { validExit($0.diagnostic?.processExitCode) == nil }.count)].filter { $0.1 > 0 }
        if !gaps.isEmpty {
            missing.append("• Missing failure fields: " + gaps.map { "\($0.0): \($0.1)" }.joined(separator: " · "))
            missing.append("Some earlier failures have no captured cause. Their cause cannot be reconstructed from this report.")
        }
        let unknownSkips = records.filter { $0.status == .skipped && skipLabel($0) == nil }.count
        if unknownSkips > 0 { missing.append("• Skip reason not captured for \(unknownSkips) outcome(s).") }
        if !missing.isEmpty { sections.append(.init(title: "Missing diagnostic context", lines: missing)) }
        sections.append(.init(title: "Report limits", lines: limits))
        return sections
    }

    static func skipLabel(_ record: SyncHistoryRecord) -> String? {
        switch record.skipReason {
        case .unchangedArchive: return "Existing verified archive still matches"
        case .noSafetyArchiveNeeded: return "No prior destination contents needed a safety archive"
        case .unknown: return nil
        case nil:
            // Recognize only the exact historical worker messages, never copy
            // free-form diagnostics or infer a reason from a generic skip.
            if record.mode == .archive, record.detail == "The last archive is verified and its contents still match. No new archive was created or rotated." {
                return "Existing verified archive still matches"
            }
            if record.mode == .archive, record.detail == "No prior destination contents needed a safety archive. No archive was created or rotated." {
                return "No prior destination contents needed a safety archive"
            }
            return nil
        }
    }

    static func stageLabel(_ value: SyncHistoryDiagnostic.Stage) -> String {
        switch value {
        case .preparation: "Preparation"
        case .accessPreflight: "Folder access"
        case .archiveComparison: "Archive comparison"
        case .archiveCreation: "Archive creation"
        case .archiveVerification: "Archive verification"
        case .archivePublication: "Archive publication"
        case .transfer: "File transfer"
        case .retention: "Archive retention"
        case .receipt: "Verification receipt"
        }
    }
    static func causeLabel(_ value: SyncHistoryDiagnostic.Cause) -> String {
        switch value {
        case .missingFolder: "Folder missing"
        case .unavailableVolume: "Drive unavailable"
        case .permission: "Permission denied"
        case .storage: "Storage"
        case .readOnly: "Read-only destination"
        case .network: "Network"
        case .inputOutput: "Read/write error"
        case .fileBusy: "File in use"
        case .backupInProgress: "Backup already running"
        case .archiveLocked: "Archive locked"
        case .archiveRetryNeeded: "Archive retry needed"
        case .backgroundService: "Background service"
        case .verificationFailed: "Verification failed"
        case .other: "Other recorded issue"
        }
    }

}

/// A privacy-safe projection of the same recorded destination reasons used by
/// Dashboard. Names, paths, raw diagnostics and runtime identifiers stay internal.
enum SupportDestinationDiagnostics {
    struct State: Sendable {
        let target: String
        let failureReason: BackupFailureReason?
        let archiveFailureReason: BackupFailureReason?
        let readFailed: Bool
        var recoveryFailure: BackupFailureReason? { failureReason ?? archiveFailureReason }
    }
    struct Plan: Sendable {
        let number: Int
        let selected: Bool
        let states: [State]
    }
    static func read(_ input: DashboardInput, number: Int, selected: Bool) -> Plan {
        let request = input.request, config = input.request.schedule.config
        let targets = config.destinationTargets
        let events = targets.enumerated().map { index, target in
            Result { try ElephantoActivityHistory.recordedEventsOnly(from: ElephantoActivityHistory.file(in:
                BackupPaths.destinationLogs(base: request.logDirectory, target: target, isPrimary: index == 0))) }
        }
        let primary = events.first.flatMap { try? $0.get() } ?? []
        let sourceIncidents = primary.filter { [.sourceAccessDenied, .sourceAccessRestored, .sourceUnavailable, .sourceRecovered].contains($0.kind) }
        // Atomic owned-file reads only. The normal runtime-control reader takes
        // a writer lock and may create a lock file; a diagnostic export must not.
        let controls = request.identity.runtimeControlURLs.prefix(2).map { url in
            Result { try SyncHistoryStorage.readIfPresent(url, maximumBytes: 65_536).map { try JSONDecoder().decode(ScheduleRuntimeControl.self, from: $0) } }
        }
        let controlReadFailed = controls.contains { if case .failure = $0 { return true }; return false }
        let decodedControls: [ScheduleRuntimeControl?] = controls.map { (try? $0.get()) ?? nil }
        let states = targets.enumerated().map { index, target in
            let lane = (try? events[index].get()) ?? []
            let directory = BackupPaths.destinationLogs(base: request.logDirectory, target: target, isPrimary: index == 0)
            let scoped = config.configured(forDestination: target)
            let reason = BackupController.recordedFailureReason(config: scoped, logs: directory,
                events: (lane + (index == 0 ? [] : sourceIncidents)).sorted { $0.date > $1.date },
                automaticArchiveKeyIDs: request.identity.automaticArchiveKeyIDs, checkCurrentFolders: false)
            let control = decodedControls.indices.contains(index) ? decodedControls[index] : decodedControls.first ?? nil
            let archive = BackupController.archiveVerificationFailure(config: scoped, control: control)
                ?? BackupController.recordedFailureReason(config: scoped, logs: directory, events: lane,
                    automaticArchiveKeyIDs: request.identity.automaticArchiveKeyIDs, onlyArchive: true, checkCurrentFolders: false)
            let eventReadFailed: Bool
            if case .failure = events[index] { eventReadFailed = true } else { eventReadFailed = false }
            return State(target: target, failureReason: reason, archiveFailureReason: archive,
                readFailed: eventReadFailed || controlReadFailed)
        }
        return Plan(number: number, selected: selected, states: states)
    }
    static func section(plans: [Plan], aliases: [String: Int], history: SyncHistoryStore.Snapshot)
        -> (value: SupportReportLayout.Section, missingWorkerContext: Int) {
        var lines = ["Recorded destination state across saved plans; folder access is not re-tested."]
        var missing = 0, otherWithoutIssue = 0
        for plan in plans {
            let hasIssue = plan.states.contains { $0.recoveryFailure != nil || $0.readFailed }
            guard plan.selected || hasIssue else { otherWithoutIssue += plan.states.count; continue }
            for (index, state) in plan.states.enumerated() {
                lines.append("• Destination \(aliases[state.target] ?? 0) · \(index == 0 ? "Primary" : "Secondary") · \(plan.selected ? "Selected plan" : "Plan \(plan.number)")")
                if state.readFailed { lines.append("  Some destination evidence could not be read."); missing += 1 }
                var reasons: [BackupFailureReason] = []
                for reason in [state.failureReason, state.archiveFailureReason].compactMap({ $0 })
                    where !reasons.contains(where: { $0.kind == reason.kind && $0.operation == reason.operation }) { reasons.append(reason) }
                guard !reasons.isEmpty else {
                    if !state.readFailed { lines.append("  No issue in the recorded destination state.") }
                    continue
                }
                for reason in reasons {
                    // Only enum-backed categories and actions leave the process.
                    // Even a stored reason's title/detail may contain private data.
                    lines.append("  Technical category: \(reason.kind.rawValue) · Operation: \(reason.operation.rawValue)")
                    if reason.kind == .storage { lines.append("  Storage or quota limit reported; backup needs attention.") }
                    lines.append("  Available actions: " + reason.recoveryActions.map(\.title).joined(separator: " · "))
                    let candidate = history.records.filter {
                        $0.isRunSummary && $0.status == .failed && $0.destination == state.target
                            && (reason.operation == .archive ? $0.mode == .archive : $0.mode == .live || $0.mode == .snapshot)
                            && ($0.diagnostic?.cause?.rawValue == reason.kind.rawValue
                                || reason.kind == .archiveVerification && $0.diagnostic?.cause == .verificationFailed)
                    }.max { $0.date < $1.date }
                    if let diagnostic = candidate?.diagnostic {
                        var fields: [String] = []
                        if let stage = diagnostic.stage { fields.append("Stage: " + SupportTechnicalEvents.stageLabel(stage)) }
                        if let cause = diagnostic.cause { fields.append("Cause: " + SupportTechnicalEvents.causeLabel(cause)) }
                        if let code = diagnostic.processExitCode, (0...255).contains(code) { fields.append("Exit code \(code)") }
                        lines.append("  Latest matching failed outcome: " + fields.joined(separator: " · "))
                        if diagnostic.stage == nil || diagnostic.processExitCode == nil { missing += 1 }
                    } else { missing += 1 }
                }
            }
        }
        if otherWithoutIssue > 0 { lines.append("Other destinations without a recorded issue: \(otherWithoutIssue).") }
        if plans.isEmpty { lines.append("No saved destination state available.") }
        return (.init(title: "Destination status", lines: lines), missing)
    }
}

extension BackupController {
    func supportReport() async -> String {
        var settings = supportDiagnostics.sections
        if let state = supportBackgroundServiceState {
            settings.insert(.init(title: "Automatic backup service", lines: [
                "Scope: All plans · Stage: Service startup",
                state == "Updating" ? "State: Updating · Waiting for the previous service to stop; startup continues automatically."
                    : state == "Starting" ? "State: Starting · Scheduler startup is not yet confirmed."
                    : "State: Unavailable · Automatic backups need attention.",
                "This shared service state is separate from each destination's recorded backup issues."
            ]), at: min(2, settings.count))
        }
        let capturedInputs = dashboardInputs
        let directories = syncHistoryLogDirectories
        let selectedID = selectedScheduleID
        let inputs = Array((capturedInputs.filter { $0.request.schedule.id == selectedID }
            + capturedInputs.filter { $0.request.schedule.id != selectedID }).prefix(16))
        let result = await Task.detached(priority: .utility) {
            let history = SyncHistoryStore.diagnosticSnapshot(in: directories)
            let plans = inputs.enumerated().map { index, input in
                SupportDestinationDiagnostics.read(input, number: index + 1, selected: input.request.schedule.id == selectedID)
            }
            let aliases = SupportTechnicalEvents.destinationAliases(snapshot: history, currentTargets: plans.flatMap { $0.states.map(\.target) })
            let current = SupportDestinationDiagnostics.section(plans: plans, aliases: aliases, history: history)
            var technical = SupportTechnicalEvents.sections(snapshot: history, aliases: aliases)
            func addGap(_ line: String) {
                if let index = technical.firstIndex(where: { $0.title == "Missing diagnostic context" }) {
                    technical[index] = .init(title: technical[index].title, lines: [line] + technical[index].lines)
                } else { technical.insert(.init(title: "Missing diagnostic context", lines: [line]), at: 0) }
            }
            if capturedInputs.count > inputs.count {
                addGap("Destination status for \(capturedInputs.count - inputs.count) plans was outside the 16-plan report limit.")
            }
            if current.missingWorkerContext > 0 {
                addGap("• Destination technical evidence incomplete: \(current.missingWorkerContext) gap(s). Matching worker stage/exit code or evidence readback unavailable.")
            }
            return [current.value] + technical
        }.value
        var ordered = settings
        if let current = result.first { ordered.insert(current, at: min(2, ordered.count)) }
        ordered.append(contentsOf: result.dropFirst())
        ordered.append(SupportReportLayout.privacy)
        return SupportReportLayout.text(sections: ordered)
    }
}
