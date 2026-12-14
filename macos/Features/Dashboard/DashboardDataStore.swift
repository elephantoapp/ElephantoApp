import SwiftUI
import AppKit
import Foundation
import os

// Shared cancellable destination and history presentation reads.

/// Keep destination disk discovery off the page-opening and rendering path.
/// Cached visits render immediately while a single background request refreshes them.
@MainActor
final class DashboardDataStore: ObservableObject {
    struct Request: Equatable, Sendable {
        struct Identity: Hashable, Sendable {
            let scheduleID: String
            let config: Data
            let logDirectory: URL
            let automaticArchiveKeyIDs: Set<String>
            let runtimeControlURLs: [URL]
            let accessHoldsURL: URL?
        }
        let identity: Identity
        let schedule: InstalledSchedule
        let logDirectory: URL
        let revision: UInt64
        init(schedule: InstalledSchedule, logDirectory: URL, revision: UInt64, automaticArchiveKeyIDs: Set<String> = [],
             runtimeControlURLs: [URL]? = nil, accessHoldsURL: URL? = nil) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            identity = Identity(scheduleID: schedule.id, config: (try? encoder.encode(schedule.config)) ?? Data(),
                                logDirectory: logDirectory.standardizedFileURL, automaticArchiveKeyIDs: automaticArchiveKeyIDs,
                                runtimeControlURLs: runtimeControlURLs ?? BackupController.defaultRuntimeControlURLs(for: schedule),
                                accessHoldsURL: accessHoldsURL)
            self.schedule = schedule
            self.logDirectory = logDirectory
            self.revision = revision
        }
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.identity == rhs.identity && lhs.revision == rhs.revision
        }
    }
    struct Snapshot: Sendable {
        let states: [BackupController.DestinationBackupState]
        let activities: [BackupController.CalendarDestinationActivity]
        var unavailableDestinationRole: String? = nil
        var copiedActivityByDestination: [String: SyncHistoryCopiedActivity] = [:]
    }
    private struct Entry {
        let snapshot: Snapshot
        let revision: UInt64
        let refreshedAt: TimeInterval
    }
    private struct Flight {
        let request: Request
        let id: UUID
        let task: Task<Snapshot, Never>
        private struct Consumers {
            var ids: Set<UUID> = []
            var retired = false
        }
        private let consumers = OSAllocatedUnfairLock(initialState: Consumers())
        func join(_ id: UUID) -> Bool {
            consumers.withLock { state in
                guard !state.retired, !task.isCancelled else { return false }
                state.ids.insert(id)
                return true
            }
        }
        @discardableResult func leave(_ id: UUID) -> Bool {
            let empty = consumers.withLock { state in
                state.ids.remove(id)
                if state.ids.isEmpty { state.retired = true }
                return state.ids.isEmpty
            }
            // Retirement is atomic with the final removal: a late arrival cannot
            // join between that decision and cancellation on another thread.
            if empty { task.cancel() }
            return empty
        }
    }
    @Published private var entries: [Request.Identity: Entry] = [:]
    @Published private(set) var generation: UInt64 = 0
    private var inFlight: Flight?
    private let loader: @Sendable (Request) async -> Snapshot
    private let now: () -> TimeInterval

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         loader: @escaping @Sendable (Request) async -> Snapshot = { DashboardDataStore.read($0) }) {
        self.now = now
        self.loader = loader
    }

    nonisolated static func read(_ request: Request, includeArchiveMetadata: Bool = true, runtimeControlURLs: [URL]? = nil) -> Snapshot {
        let targets = request.schedule.config.destinationTargets
        let unavailableTargets = Set(targets.filter { path in
            var directory: ObjCBool = false
            return !FileManager.default.fileExists(atPath: path, isDirectory: &directory) || !directory.boolValue
        })
        let unavailable = targets.enumerated().first { unavailableTargets.contains($0.element) }
            .map { $0.offset == 0 ? "Primary" : "Secondary" }
        var states = BackupController.destinationBackupStates(for: request.schedule,
            base: request.identity.logDirectory, automaticArchiveKeyIDs: request.identity.automaticArchiveKeyIDs,
            includeArchiveMetadata: includeArchiveMetadata, runtimeControlURLs: runtimeControlURLs ?? request.identity.runtimeControlURLs,
            accessHoldsURL: request.identity.accessHoldsURL)
        // Availability applies to every destination, even when its last backup
        // succeeded. A historical disk error must not hide a current outage.
        // Preserve explicit access denial: stat alone cannot disprove it.
        // Keep discovery transient; do not add a failure to History.
        for index in states.indices where unavailableTargets.contains(states[index].target)
            && states[index].failureReason?.kind != .permission {
            states[index].failureReason = .missingFolder(path: states[index].target, endpoint: .destination)
        }
        return Snapshot(states: states,
                        activities: BackupController.calendarDestinationActivities(for: request.schedule,
                            base: request.identity.logDirectory), unavailableDestinationRole: unavailable)
    }

    /// History includes retired destinations as well. Keep their archive and
    /// journal reads on the same utility lane as current-destination discovery.
    nonisolated static func readHistory(_ request: Request) -> Snapshot {
        let current = read(request)
        let runs = SyncHistoryStore.load(in: [request.logDirectory], limit: 100_000)
        let destinationIDs = Dictionary(uniqueKeysWithValues: Set(runs.records.map(\.destination)).map {
            ($0, BackupPaths.destinationIdentity($0))
        })
        let activities = historyActivities(current.activities, currentTargets: request.schedule.config.destinationTargets, runs: runs)
        return Snapshot(states: BackupController.historyDestinationBackupStates(
            current: current.states, activities: current.activities,
            archiveDestinations: request.schedule.config.archiveDestinations),
            activities: activities,
            unavailableDestinationRole: current.unavailableDestinationRole,
            copiedActivityByDestination: Dictionary(uniqueKeysWithValues: activities.map { lane in
                let currentLane = request.schedule.config.destinationTargets.contains { BackupPaths.destinationIdentity($0) == lane.id }
                let role = lane.isSecondary ? "Secondary" : "Primary"
                var scoped = runs
                scoped.records = runs.records.filter { record in
                    let sameTarget = destinationIDs[record.destination] == lane.id
                    if let recordedRole = runs.destinationRoles[record.id] {
                        return recordedRole == role && (currentLane || sameTarget)
                    }
                    return sameTarget
                }
                var eventTargets: [String: Set<String>] = [:]
                let displayedEvents = lane.events.map { event in
                    let target = lane.eventDestinations[event.id] ?? lane.target
                    let display = ElephantoHistoryPresentation.timelineEvent(event, destination: target)
                    eventTargets[display.id, default: []].insert(target)
                    return display
                }
                return (lane.id, SyncHistoryCopiedActivity(snapshot: scoped, events: displayedEvents, eventDestinations: eventTargets))
            }))
    }

    /// Notification deduplication keeps one incident in the activity journal.
    /// History must still show each durable failed run on the date it happened.
    /// This is a read-only projection; Calendar and destination status retain
    /// their existing event semantics and neither authoritative store is rewritten.
    nonisolated static func historyActivities(_ activities: [BackupController.CalendarDestinationActivity],
        currentTargets: [String], runs: SyncHistoryStore.Snapshot) -> [BackupController.CalendarDestinationActivity] {
        let failures = runs.records.filter { $0.isRunSummary && $0.status == .failed && !$0.id.hasPrefix("legacy:") }
        return activities.map { lane in
            let current = currentTargets.contains { BackupPaths.destinationIdentity($0) == lane.id }
            let role = lane.isSecondary ? "Secondary" : "Primary"
            var events = lane.events
            var destinations = lane.eventDestinations
            func key(_ destination: String, _ detail: String) -> String {
                BackupPaths.destinationIdentity(destination) + "\0" + ElephantoFailureFingerprint.normalized(detail)
            }
            let journalDates = Dictionary(grouping: lane.events.filter { $0.kind == .backupFailed },
                by: { key(lane.eventDestinations[$0.id] ?? lane.target, $0.detail) })
                .mapValues { $0.map(\.date).sorted() }
            var eventIDs = Set(events.map(\.id))
            for run in failures {
                // Unknown historical roles never leak into today's role timeline.
                // Retired lanes stay scoped to their exact destination.
                guard runs.destinationRoles[run.id] == role,
                      current || BackupPaths.destinationIdentity(run.destination) == lane.id else { continue }
                let dates = journalDates[key(run.destination, run.detail)] ?? []
                var low = 0, high = dates.count
                while low < high {
                    let mid = (low + high) / 2
                    if dates[mid] <= run.date.addingTimeInterval(-2) { low = mid + 1 } else { high = mid }
                }
                guard low == dates.count || abs(dates[low].timeIntervalSince(run.date)) >= 2 else { continue }
                let event = ElephantoActivityEvent(date: run.date, kind: .backupFailed,
                    title: "Elephanto " + run.mode.title + " Failed", detail: run.detail)
                guard eventIDs.insert(event.id).inserted else { continue }
                events.append(event); destinations[event.id] = run.destination
            }
            var result = BackupController.CalendarDestinationActivity(target: lane.target, label: lane.label,
                events: events.sorted { $0.date > $1.date }, introducedAt: lane.introducedAt,
                retiredAt: lane.retiredAt, activeIntervals: lane.activeIntervals)
            result.eventDestinations = destinations
            return result
        }
    }

    func snapshot(for request: Request?) -> Snapshot? {
        guard let request else { return nil }
        return entries[request.identity]?.snapshot
    }

    func refresh(_ request: Request) async {
        guard !Task.isCancelled else { return }
        if let entry = entries[request.identity], entry.revision == request.revision,
           now() - entry.refreshedAt < 30 { return }
        let consumer = UUID()
        let flight: Flight
        if let existing = inFlight, existing.request == request, existing.join(consumer) {
            flight = existing
        } else {
            inFlight?.task.cancel()
            let load = loader
            flight = Flight(request: request, id: UUID(), task: Task.detached(priority: .utility) {
                await load(request)
            })
            _ = flight.join(consumer)
            inFlight = flight
        }
        // A page owns its subscription, not every other page's shared disk read.
        defer {
            if flight.leave(consumer), inFlight?.id == flight.id { inFlight = nil }
        }
        let snapshot = await withTaskCancellationHandler { await flight.task.value } onCancel: {
            flight.leave(consumer)
        }
        // A slow previous plan or cancelled page must never publish over a newer request.
        guard !Task.isCancelled, !flight.task.isCancelled, inFlight?.id == flight.id else { return }
        entries[request.identity] = Entry(snapshot: snapshot, revision: request.revision, refreshedAt: now())
        generation &+= 1
        inFlight = nil
        if entries.count > 12, let oldest = entries.filter({ $0.key != request.identity })
            .min(by: { $0.value.refreshedAt < $1.value.refreshedAt })?.key {
            entries[oldest] = nil
        }
    }
}
