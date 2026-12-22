import SwiftUI
import AppKit
import Foundation

// Shared Dashboard calendar presentation and activity model.

enum DashboardBackupDayStatus: String, Equatable, Hashable {
    case active
    case failed
    case skipped
    case delayed
    case resumed
    case noData
    case paused
    case stopped
    case reactivated
    case archived
    case scheduledBackup
    case scheduledArchive
    case mixed
}

/// Calendar cells summarize outcomes. File names and diagnostics belong to History.
enum DashboardCalendarStatusSummary {
    static func detail(for status: DashboardBackupDayStatus) -> String {
        switch status {
        case .active: "Backup is up to date."
        case .archived: "Archive completed successfully."
        case .failed: "Backup failed. View activity for details."
        case .skipped: "Backup was skipped."
        case .delayed: "Backup was delayed."
        case .resumed: "Backups resumed."
        case .reactivated: "Backup reactivated."
        case .paused: "Backups are paused."
        case .stopped: "This backup is stopped."
        case .noData: "No backup activity recorded."
        case .scheduledBackup: "Snapshot backup scheduled."
        case .scheduledArchive: "Archive scheduled."
        case .mixed: "Destinations have different statuses."
        }
    }
}

/// Archival state at the end of a selected calendar day (or now for today/future).
/// Explicit persisted transitions take precedence over today's settings. Before the
/// first available transition the setting is only a current fallback, never a
/// reconstructed historical fact. Conflicting same-time transitions stay unknown.
enum DashboardCalendarArchivalState: Equatable {
    case recorded(enabled: Bool, date: Date)
    case current(enabled: Bool)
    case unavailable

    var isEnabled: Bool? {
        switch self {
        case .recorded(let enabled, _), .current(let enabled): enabled
        case .unavailable: nil
        }
    }

    static func resolve(on day: Date, events: [ElephantoActivityEvent], currentEnabled: Bool?,
                        referenceDate: Date, calendar: Calendar = .current) -> Self {
        let dayEnd = calendar.dateInterval(of: .day, for: day)?.end
        let changes = events.filter { event in
            (event.kind == .archivalEnabled || event.kind == .archivalDisabled)
                && event.date <= referenceDate && dayEnd.map { event.date < $0 } == true
        }
        guard let latest = changes.map(\.date).max() else {
            return currentEnabled.map { .current(enabled: $0) } ?? .unavailable
        }
        let states = Set(changes.filter { $0.date == latest }.map { $0.kind == .archivalEnabled })
        guard states.count == 1, let enabled = states.first else { return .unavailable }
        return .recorded(enabled: enabled, date: latest)
    }
}

struct DashboardBackupDestinationDayStatus: Identifiable, Equatable {
    let id: String
    let label: String
    let status: DashboardBackupDayStatus
    let events: [ElephantoActivityEvent]
}

struct DashboardBackupCalendarDay: Identifiable, Equatable {
    let date: Date
    let isInDisplayedMonth: Bool
    let status: DashboardBackupDayStatus
    let event: ElephantoActivityEvent?
    var events: [ElephantoActivityEvent] = []
    var destinationStatuses: [DashboardBackupDestinationDayStatus] = []
    var presentationEvents: [ElephantoActivityEvent]? = nil
    var archiveVerifiedUnchanged = false

    var displayEvents: [ElephantoActivityEvent] { presentationEvents ?? events }

    var id: Date { date }
}

/// Count dates once across destinations and retry events. A successful day has
/// healthy states for every observed destination; mixed or inactive days are not successes.
struct DashboardCalendarLegendCounts: Equatable {
    let successfulDays: Int
    let trackedDays: Int
    let scheduled: Int
    let active: Int
    let archived: Int
    let failed: Int
    let paused: Int
    let stopped: Int

    var successPercentage: Int? {
        guard trackedDays > 0 else { return nil }
        return Int((Double(successfulDays) / Double(trackedDays) * 100).rounded())
    }

    init(days: [DashboardBackupCalendarDay], calendar: Calendar = .current, referenceDate: Date = Date()) {
        var active = Set<Date>(), archived = Set<Date>(), failed = Set<Date>()
        var paused = Set<Date>(), stopped = Set<Date>()
        var scheduled = Set<Date>()
        var statesByDate: [Date: Set<DashboardBackupDayStatus>] = [:]
        let today = calendar.startOfDay(for: referenceDate)
        let healthy: Set<DashboardBackupDayStatus> = [.active, .archived, .resumed, .reactivated]
        let issues: Set<DashboardBackupDayStatus> = [.failed, .skipped, .delayed, .paused, .stopped]
        for day in days {
            let date = calendar.startOfDay(for: day.date)
            let states = Set([day.status] + day.destinationStatuses.map(\.status))
            let hasArchive = states.contains(.archived)
                || day.displayEvents.contains { $0.kind == .backupRefreshSucceeded }
            if date <= today {
                let lanes = day.destinationStatuses.isEmpty ? [day.status] : day.destinationStatuses.map(\.status)
                statesByDate[date, default: []].formUnion(lanes)
                if issues.contains(day.status) { statesByDate[date, default: []].insert(day.status) }
            }
            if !states.isDisjoint(with: [.scheduledBackup, .scheduledArchive]) { scheduled.insert(date) }
            if hasArchive { archived.insert(date) }
            if hasArchive || !states.isDisjoint(with: [.active, .resumed, .reactivated]) { active.insert(date) }
            if states.contains(.failed) { failed.insert(date) }
            if states.contains(.paused) { paused.insert(date) }
            if states.contains(.stopped) { stopped.insert(date) }
        }
        self.active = active.count; self.archived = archived.count; self.failed = failed.count
        self.paused = paused.count; self.stopped = stopped.count
        let tracked = statesByDate.values.filter { !$0.isDisjoint(with: healthy.union(issues)) }
        self.trackedDays = tracked.count
        self.successfulDays = tracked.filter { $0.isSubset(of: healthy) }.count
        self.scheduled = scheduled.count
    }
}

/// A month-sized, Sunday-first view of the selected Elephanto's recorded backup activity.
struct DashboardBackupCalendarModel: Equatable {
    let monthStart: Date
    let days: [DashboardBackupCalendarDay]
    let activeCount: Int
    let failedCount: Int
    let skippedCount: Int

    static func weekStart(containing date: Date, calendar suppliedCalendar: Calendar = .current) -> Date {
        var calendar = suppliedCalendar
        calendar.firstWeekday = 1
        let day = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: 1 - calendar.component(.weekday, from: day), to: day)
            ?? day
    }

    /// Prepare activity once for a whole visible history range. Lifecycle state at
    /// a day boundary is a prefix lookup, rather than a fresh scan of the log.
    private struct LifecycleState {
        var paused = false
        var stopped = false
        var failed = false
        var failedArchive = false
        var sourceError = false
        var destinationError = false

        mutating func apply(_ event: ElephantoActivityEvent) {
            switch event.kind {
            case .schedulePaused: paused = true
            case .scheduleStopped, .scheduleAutoStopped, .scheduleRemoved: stopped = true
            case .scheduleReactivated: stopped = false; paused = false
            case .scheduleResumed, .scheduleAutoResumed: paused = false
            case .backupFailed:
                if DashboardBackupCalendarModel.status(for: event) == .failed {
                    failed = true
                    failedArchive = BackupFailureReason.operation(in: event.title) == .archive
                }
            case .manualBackupSucceeded, .dailySyncSucceeded, .backupRefreshSucceeded:
                // A completed backup proves both endpoints are available, including
                // after a saved destination was renamed or replaced.
                failed = false
                failedArchive = false
                sourceError = false
                destinationError = false
            case .archiveUnchanged, .archiveNotNeeded:
                // A verified archive decision resolves only an archive failure.
                // Copy failures need the separate successful mirror event.
                if failedArchive { failed = false; failedArchive = false }
                sourceError = false
                destinationError = false
            case .sourceUnavailable, .sourceAccessDenied: sourceError = true
            case .sourceRecovered, .sourceAccessRestored: sourceError = false
            case .destinationUnavailable, .destinationAccessDenied: destinationError = true
            case .destinationRecovered, .destinationAccessRestored: destinationError = false
            default: break
            }
        }
    }

    private struct ActivityIndex {
        let ordered: [ElephantoActivityEvent]
        let eventsByDay: [Date: [ElephantoActivityEvent]]
        let states: [LifecycleState]
        let lastLifecycle: ElephantoActivityEvent?

        init(events: [ElephantoActivityEvent], referenceDate: Date, calendar: Calendar) {
            ordered = events.filter { $0.date <= referenceDate }.sorted { $0.date < $1.date }
            eventsByDay = Dictionary(grouping: ordered) { calendar.startOfDay(for: $0.date) }
            var state = LifecycleState()
            states = ordered.map { event in state.apply(event); return state }
            lastLifecycle = ordered.last { [.scheduleStopped, .scheduleAutoStopped,
                .scheduleRemoved, .scheduleReactivated].contains($0.kind) }
        }

        func state(before boundary: Date) -> LifecycleState {
            var lower = 0, upper = ordered.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if ordered[middle].date < boundary { lower = middle + 1 }
                else { upper = middle }
            }
            return lower == 0 ? LifecycleState() : states[lower - 1]
        }
    }

    private struct PreparedActivity {
        struct Lane {
            let destination: BackupController.CalendarDestinationActivity
            let activity: ActivityIndex
        }
        let main: ActivityIndex
        let statusMain: ActivityIndex
        let lanes: [Lane]
        let destinationStart: Date?
        let invalidLateIDs: Set<String>

        init(events: [ElephantoActivityEvent], destinations: [BackupController.CalendarDestinationActivity],
             referenceDate: Date, calendar: Calendar) {
            var seenIDs = Set<String>()
            let merged = (events + destinations.flatMap(\.events)).filter { seenIDs.insert($0.id).inserted }
            main = ActivityIndex(events: merged, referenceDate: referenceDate, calendar: calendar)
            let validIDs = Set(destinations.flatMap { member in
                member.events.filter { event in member.retiredAt.map { event.date <= $0 } ?? true }.map(\.id)
            })
            let lateIDs = Set(destinations.flatMap { member in
                member.events.filter { event in member.retiredAt.map { event.date > $0 } ?? false }.map(\.id)
            }).subtracting(validIDs)
            invalidLateIDs = lateIDs
            statusMain = ActivityIndex(events: merged.filter { !lateIDs.contains($0.id) },
                referenceDate: referenceDate, calendar: calendar)
            // Paths are historical locations, not additional backup roles. A replaced
            // Primary and its predecessors occupy one Primary calendar lane.
            let groups = Dictionary(grouping: destinations) { $0.isSecondary ? "Secondary" : "Primary" }
            lanes = ["Primary", "Secondary"].compactMap { role in
                guard let members = groups[role], let current = members.first(where: { $0.retiredAt == nil }) ?? members.first else { return nil }
                var seen = Set<String>()
                let retiredAt = members.contains(where: { $0.retiredAt == nil }) ? nil : members.compactMap(\.retiredAt).max()
                // Late results from a retired worker remain in the main history,
                // but cannot extend the retired role's active calendar interval.
                let events = members.flatMap { member in
                    member.events.filter { event in member.retiredAt.map { event.date <= $0 } ?? true }
                }.filter { seen.insert($0.id).inserted }
                let destination = BackupController.CalendarDestinationActivity(
                    target: current.target, label: current.retiredAt == nil ? current.label : role + " Elephanto", events: events,
                    introducedAt: members.map(\.introducedAt).min() ?? .distantPast,
                    retiredAt: retiredAt,
                    activeIntervals: members.flatMap(\.intervals))
                return Lane(destination: destination,
                    activity: ActivityIndex(events: events, referenceDate: referenceDate, calendar: calendar))
            }
            destinationStart = destinations.map(\.introducedAt).filter { $0 != .distantPast }.min()
        }
    }

    /// Resolve each strip date through its own month model so weeks crossing a
    /// month boundary keep the same lifecycle and destination logic as the grid.
    static func weekDays(startingAt start: Date, events: [ElephantoActivityEvent],
                         calendar suppliedCalendar: Calendar = .current, config: BackupConfig? = nil,
                         referenceDate: Date = Date(), nextArchiveDate: Date? = nil,
                         skipNextArchive: Bool = false,
                         runtimeControl: ScheduleRuntimeControl? = nil,
                         destinations: [BackupController.CalendarDestinationActivity] = [],
                         weekCount: Int = 1) -> [DashboardBackupCalendarDay] {
        var calendar = suppliedCalendar
        calendar.firstWeekday = 1
        let start = weekStart(containing: start, calendar: calendar)
        let activity = PreparedActivity(events: events, destinations: destinations,
            referenceDate: referenceDate, calendar: calendar)
        var months: [Date: [Date: DashboardBackupCalendarDay]] = [:]
        return (0..<(7 * weekCount)).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: start),
                  let month = calendar.dateInterval(of: .month, for: date)?.start else { return nil }
            if months[month] == nil {
                let model = DashboardBackupCalendarModel(
                    activity: activity, month: month, calendar: calendar, config: config,
                    referenceDate: referenceDate, nextArchiveDate: nextArchiveDate,
                    skipNextArchive: skipNextArchive,
                    runtimeControl: runtimeControl
                )
                months[month] = Dictionary(uniqueKeysWithValues: model.days.map { ($0.date, $0) })
            }
            return months[month]?[calendar.startOfDay(for: date)]
        }
    }

    init(events: [ElephantoActivityEvent], month: Date, calendar suppliedCalendar: Calendar = .current,
         config: BackupConfig? = nil, referenceDate: Date = Date(), nextArchiveDate: Date? = nil,
         skipNextArchive: Bool = false,
         runtimeControl: ScheduleRuntimeControl? = nil,
         destinations: [BackupController.CalendarDestinationActivity] = []) {
        self.init(activity: PreparedActivity(events: events, destinations: destinations,
            referenceDate: referenceDate, calendar: suppliedCalendar), month: month,
            calendar: suppliedCalendar, config: config, referenceDate: referenceDate,
            nextArchiveDate: nextArchiveDate, skipNextArchive: skipNextArchive, runtimeControl: runtimeControl)
    }

    private init(activity: PreparedActivity, month: Date, calendar suppliedCalendar: Calendar,
                 config: BackupConfig?, referenceDate: Date, nextArchiveDate: Date?,
                 skipNextArchive: Bool, runtimeControl: ScheduleRuntimeControl?) {
        var calendar = suppliedCalendar
        calendar.firstWeekday = 1
        let normalizedMonth = calendar.dateInterval(of: .month, for: month)?.start
            ?? calendar.startOfDay(for: month)
        monthStart = normalizedMonth

        // The merged stream retains activity recorded before secondary lanes existed.
        let ordered = activity.statusMain.ordered
        let eventsByDay = activity.main.eventsByDay
        let destinationStart = activity.destinationStart
        let start = calendar.startOfDay(for: Self.startDate(
            events: ordered, config: config, referenceDate: referenceDate,
            destinationStart: destinationStart
        ))
        let lastLifecycle = activity.statusMain.lastLifecycle
        var end = referenceDate
        if let stop = config?.dailyStopDate { end = min(end, stop) }
        if let lastLifecycle, [.scheduleStopped, .scheduleAutoStopped, .scheduleRemoved].contains(lastLifecycle.kind) {
            end = min(end, lastLifecycle.date)
        }
        let endDay = calendar.startOfDay(for: end)
        let weekday = calendar.component(.weekday, from: normalizedMonth)
        let leadingDays = (weekday - calendar.firstWeekday + 7) % 7
        let gridStart = calendar.date(byAdding: .day, value: -leadingDays, to: normalizedMonth)
            ?? normalizedMonth
        let monthComponents = calendar.dateComponents([.year, .month], from: normalizedMonth)
        let dayRange = calendar.range(of: .day, in: .month, for: normalizedMonth) ?? 1..<2
        let requiredCells = leadingDays + dayRange.count
        let gridCellCount = Int(ceil(Double(requiredCells) / 7.0)) * 7
        let forecastDestinations = (config?.destinationTargets ?? []).enumerated().map { index, target in
            let current = activity.lanes.first { $0.destination.target == target && $0.destination.retiredAt == nil }
            return (id: current?.destination.id ?? BackupPaths.destinationIdentity(target),
                    label: current?.destination.label ?? (index == 0 ? "Primary Elephanto" : "Secondary Elephanto"))
        }
        days = (0..<gridCellCount).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: gridStart) else { return nil }
            let normalizedDate = calendar.startOfDay(for: date)
            let upcomingArchive = Self.isUpcomingArchive(
                on: normalizedDate, nextArchiveDate: nextArchiveDate,
                config: config, referenceDate: referenceDate, calendar: calendar
            )
            let recorded = eventsByDay[normalizedDate] ?? []
            let hasRecordedActivity = !recorded.isEmpty
            let future = normalizedDate > calendar.startOfDay(for: referenceDate)
            let stopped = lastLifecycle.map { [.scheduleStopped, .scheduleAutoStopped, .scheduleRemoved].contains($0.kind) } == true
            var forecast: DashboardBackupDayStatus?
            if future, normalizedDate >= start {
                if stopped || config?.dailyStopDate.map({ normalizedDate >= calendar.startOfDay(for: $0) && !upcomingArchive }) == true {
                    forecast = .stopped
                } else if let runtimeControl {
                    // Resolve a timed pause at the planned run time. For days without
                    // an archive, show whether the pause still covers their start.
                    let time = calendar.dateComponents([.hour, .minute], from: nextArchiveDate ?? normalizedDate)
                    let projected = upcomingArchive
                        ? calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: normalizedDate) ?? normalizedDate
                        : normalizedDate
                    if runtimeControl.normalized(at: projected).isPaused { forecast = .paused }
                }
            }
            let isInMonth = calendar.dateComponents([.year, .month], from: normalizedDate) == monthComponents
                && ((normalizedDate >= start && (normalizedDate <= endDay || upcomingArchive || forecast != nil)) || hasRecordedActivity)
            let nextDay = calendar.date(byAdding: .day, value: 1, to: normalizedDate) ?? normalizedDate
            let dayEvents = isInMonth ? recorded.filter { Self.status(for: $0) != nil } : []
            var status = Self.dayStatus(activity: activity.statusMain,
                                        dayEvents: dayEvents.filter { !activity.invalidLateIDs.contains($0.id) }, before: nextDay,
                                        config: config, upcomingArchive: upcomingArchive)
            // A request applies to one archive, not every projected weekly/monthly date
            // and not today's continuous Live mirroring. Cancellation/consumption is
            // authoritative in the persisted runtime control, not historical requests.
            if status == .scheduledArchive, (config?.isLive == true || config?.isArchiveOnly == true), skipNextArchive,
               let nextArchiveDate, calendar.isDate(normalizedDate, inSameDayAs: nextArchiveDate) {
                status = .skipped
            }
            if let forecast { status = forecast }
            var destinationStatuses = activity.lanes.compactMap { lane -> DashboardBackupDestinationDayStatus? in
                let destination = lane.destination
                let eventsByDay = lane.activity.eventsByDay
                guard normalizedDate <= calendar.startOfDay(for: referenceDate) else { return nil }
                if let retiredAt = destination.retiredAt, retiredAt <= referenceDate,
                   calendar.isDate(normalizedDate, inSameDayAs: referenceDate) {
                    return nil // Today reflects remaining configured roles; past dates retain the retired lane.
                }
                let recorded = eventsByDay[normalizedDate] ?? []
                let hasLaneActivity = !recorded.isEmpty
                guard hasLaneActivity || destination.intervals.contains(where: {
                    $0.overlaps(day: normalizedDate, calendar: calendar)
                }) else { return nil }
                let laneDayEvents = isInMonth ? recorded.filter { Self.status(for: $0) != nil } : []
                return DashboardBackupDestinationDayStatus(
                    id: destination.id,
                    label: destination.label,
                    status: Self.dayStatus(activity: lane.activity, dayEvents: laneDayEvents, before: nextDay,
                                           config: config, upcomingArchive: upcomingArchive && destination.retiredAt == nil),
                    events: laneDayEvents
                )
            }
            // Forecasts describe configured destinations, not completed activity.
            // Current configuration also supplies roles whose first event has not arrived.
            if future, isInMonth, config != nil,
               upcomingArchive || forecast != nil || status == .scheduledBackup {
                destinationStatuses = forecastDestinations.map { destination in
                    DashboardBackupDestinationDayStatus(id: destination.id, label: destination.label,
                                                        status: forecast ?? status, events: [])
                }
            }
            let retiredLaneExcluded = activity.lanes.contains { lane in
                guard let retired = lane.destination.retiredAt, retired <= referenceDate else { return false }
                return !destinationStatuses.contains { $0.id == lane.destination.id }
            }
            let combinedStatus = Self.combinedStatus(status, destinations: destinationStatuses,
                                                     retiredLaneExcluded: retiredLaneExcluded)
            let visibleIDs = Set(destinationStatuses.flatMap(\.events).map(\.id))
            let sourceKinds: Set<ElephantoActivityEvent.Kind> = [.scheduleCreated, .scheduleModified,
                .schedulePaused, .scheduleResumed, .scheduleAutoResumed, .scheduleStopped, .scheduleAutoStopped,
                .scheduleRemoved, .scheduleReactivated, .sourceUnavailable, .sourceRecovered,
                .sourceAccessDenied, .sourceAccessRestored]
            let presentationEvents = activity.lanes.isEmpty ? nil : dayEvents.filter {
                !activity.invalidLateIDs.contains($0.id) && (visibleIDs.contains($0.id) || sourceKinds.contains($0.kind))
            }
            return DashboardBackupCalendarDay(
                date: normalizedDate, isInDisplayedMonth: isInMonth,
                status: isInMonth ? combinedStatus : .noData, event: dayEvents.last, events: dayEvents,
                destinationStatuses: isInMonth ? destinationStatuses : [], presentationEvents: presentationEvents,
                archiveVerifiedUnchanged: isInMonth && recorded.contains { $0.kind == .archiveUnchanged }
            )
        }
        activeCount = days.filter { $0.isInDisplayedMonth && $0.status == .active }.count
        failedCount = days.filter { $0.isInDisplayedMonth && $0.status == .failed }.count
        skippedCount = days.filter { $0.isInDisplayedMonth && $0.status == .skipped }.count
    }

    static func startDate(events: [ElephantoActivityEvent], config: BackupConfig?,
                          referenceDate: Date, destinationStart: Date? = nil) -> Date {
        let creation = events.filter { $0.kind == .scheduleCreated }.map(\.date).min()
        let earliest = (events.map(\.date) + [destinationStart].compactMap { $0 }).min()
        // Saving a Live plan edit can move dailyStartDate to today. Its original
        // creation and previous active days still belong on the calendar.
        if config?.isLive == true { return creation ?? earliest ?? config?.dailyStartDate ?? referenceDate }
        // Reactivation replaces dailyStartDate with the new window. Retain the original history.
        if events.contains(where: { $0.kind == .scheduleReactivated }) {
            return creation ?? earliest ?? config?.dailyStartDate ?? referenceDate
        }
        return config?.dailyStartDate ?? creation ?? earliest ?? referenceDate
    }

    static func isUpcomingArchive(on day: Date, nextArchiveDate: Date?, config: BackupConfig?,
                                  referenceDate: Date, calendar: Calendar) -> Bool {
        guard let nextArchiveDate, nextArchiveDate > referenceDate,
              day >= calendar.startOfDay(for: nextArchiveDate) else {
            return false
        }
        let time = calendar.dateComponents([.hour, .minute], from: nextArchiveDate)
        let projected = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0,
                                      second: 0, of: day) ?? day
        guard config?.dailyStopDate.map({ projected < $0 }) ?? true else { return false }
        if let config, config.archiveFrequency == "days" {
            let anchor = config.dailyStartDate ?? Date(timeIntervalSince1970: 0)
            let elapsed = calendar.dateComponents([.day], from: calendar.startOfDay(for: anchor),
                to: calendar.startOfDay(for: day)).day ?? -1
            return elapsed >= 0 && elapsed % min(max(config.archiveEveryDays ?? 1, 1), 365) == 0
        }
        if config?.archiveFrequency == "monthly" {
            let selectedDay = config?.monthlyDay ?? 1
            return calendar.component(.day, from: day)
                == ManagedScheduleJob.monthlyRunDay(selectedDay, in: day, calendar: calendar)
        }
        return calendar.component(.weekday, from: day) == calendar.component(.weekday, from: nextArchiveDate)
    }

    static func isUpcomingSnapshot(on day: Date, config: BackupConfig?, referenceDate: Date,
                                   calendar: Calendar) -> Bool {
        guard let config, config.resolvedSyncMode == .snapshot,
              let run = calendar.date(bySettingHour: config.dailyHour, minute: config.dailyMinute,
                                      second: 0, of: day), run > referenceDate,
              config.dailyStartDate.map({ run >= $0 }) ?? true,
              config.dailyStopDate.map({ run < $0 }) ?? true else { return false }
        return true
    }

    private static func combinedStatus(_ status: DashboardBackupDayStatus,
                                       destinations: [DashboardBackupDestinationDayStatus],
                                       retiredLaneExcluded: Bool) -> DashboardBackupDayStatus {
        guard !destinations.isEmpty, status != .scheduledArchive else { return status }
        let laneStatuses = destinations.map(\.status)
        if laneStatuses.contains(.failed) { return .failed }
        if laneStatuses.contains(.stopped) { return .stopped }
        if laneStatuses.contains(.paused) { return .paused }
        if status == .failed, retiredLaneExcluded {
            // The merged history can include a failure from a retired role. A
            // healthy current lane must not inherit it, while any real lane
            // failure above remains authoritative.
            if laneStatuses.contains(.archived) { return .archived }
            if laneStatuses.contains(.active) { return .active }
            return laneStatuses.first ?? status
        }
        return status
    }

    /// Legacy rejected retries remain in History, but were never failed transfers.
    static func status(for event: ElephantoActivityEvent) -> DashboardBackupDayStatus? {
        if event.kind == .backupFailed,
           BackupFailureReason.isBackupInProgressDiagnostic(event.detail) {
            return nil
        }
        return status(for: event.kind)
    }

    static func status(for kind: ElephantoActivityEvent.Kind) -> DashboardBackupDayStatus? {
        switch kind {
        case .manualBackupSucceeded, .dailySyncSucceeded, .scheduleCreated,
             .scheduleResumed, .scheduleAutoResumed, .sourceRecovered, .sourceAccessRestored,
             .destinationRecovered, .destinationAccessRestored:
            return .active
        case .automaticRunDelayed: return .delayed
        case .automaticRunResumed: return .resumed
        case .backupRefreshSucceeded: return .archived
        case .schedulePaused: return .paused
        case .scheduleStopped, .scheduleAutoStopped, .scheduleRemoved: return .stopped
        case .scheduleReactivated: return .reactivated
        case .sourceUnavailable, .sourceAccessDenied, .destinationUnavailable, .destinationAccessDenied:
            return .failed
        case .backupFailed:
            return .failed
        case .automaticRunSkipped:
            return .skipped
        default:
            return nil
        }
    }

    private static func dayStatus(activity: ActivityIndex, dayEvents: [ElephantoActivityEvent],
                                  before nextDay: Date, config: BackupConfig?,
                                  upcomingArchive: Bool) -> DashboardBackupDayStatus {
        let state = activity.state(before: nextDay)
        var status: DashboardBackupDayStatus = config?.isLive == true ? .active : .noData
        if let last = dayEvents.last { status = Self.status(for: last) ?? status }
        if (state.failed && config?.isLive == true) || state.sourceError || state.destinationError { status = .failed }
        if state.paused { status = .paused }
        if state.stopped { status = .stopped }
        if upcomingArchive && !state.stopped { status = .scheduledArchive }
        return status
    }
}



/// Keep resolved history across selection and presentation changes. Every source
/// input participates in invalidation, including destination lifecycle updates.
final class DashboardInlineCalendarHistoryCache {
    struct Inputs: Equatable {
        let month: Date
        let calendar: Calendar
        let events: [ElephantoActivityEvent]
        let destinations: [BackupController.CalendarDestinationActivity]
        let config: Data?
        let referenceDate: Date
        let nextArchiveDate: Date?
        let skipNextArchive: Bool
        let runtimeControl: ScheduleRuntimeControl?
    }
    private var inputs: Inputs?
    private var days: [DashboardBackupCalendarDay] = []

    func value(for inputs: Inputs, resolve: () -> [DashboardBackupCalendarDay]) -> [DashboardBackupCalendarDay] {
        if self.inputs != inputs {
            days = resolve()
            self.inputs = inputs
        }
        return days
    }
}

struct DashboardBackupCalendarCard: View {
    let events: [ElephantoActivityEvent]
    let destinations: [BackupController.CalendarDestinationActivity]
    let config: BackupConfig?
    let nextArchiveDate: Date?
    let skipNextArchive: Bool
    let runtimeControl: ScheduleRuntimeControl?
    let referenceDate: Date
    let selectedElephantoName: String
    let panelColor: Color
    let borderColor: Color
    var reviewFailure: (() -> Void)? = nil
    let inline: Bool
    let inlineWidth: CGFloat
    let savingsContent: AnyView?
    let copiedHistoryRequest: DashboardDataStore.Request?
    @State private var copiedActivity = SyncHistoryCopiedActivity()
    @State private var copiedReadRequest: DashboardDataStore.Request?

    @Environment(\.colorScheme) private var colorScheme
    @State private var displayedMonth: Date
    @State private var showingInlineHistory: Bool
    @State private var showingSavings = false
    @State private var inlineHistoryCache = DashboardInlineCalendarHistoryCache()
    @State private var showingAllStatuses = false
    @State private var selectedDate: Date
    private var motion = ElephantoMotion()

    private var calendar: Calendar {
        var value = Calendar.current
        value.firstWeekday = 1
        return value
    }

    init(events: [ElephantoActivityEvent], destinations: [BackupController.CalendarDestinationActivity] = [],
         config: BackupConfig? = nil, nextArchiveDate: Date? = nil, skipNextArchive: Bool = false,
         runtimeControl: ScheduleRuntimeControl? = nil,
         referenceDate: Date, selectedElephantoName: String,
         panelColor: Color, borderColor: Color, reviewFailure: (() -> Void)? = nil,
         initialHistory: Bool = false,
         initialMonth: Date? = nil, initialSelectedDate: Date? = nil, inline: Bool = true, inlineWidth: CGFloat = 0,
         savingsContent: AnyView? = nil, copiedHistoryRequest: DashboardDataStore.Request? = nil) {
        self.events = events
        self.destinations = destinations
        self.config = config
        self.nextArchiveDate = nextArchiveDate
        self.skipNextArchive = skipNextArchive
        self.runtimeControl = runtimeControl
        self.referenceDate = referenceDate
        self.selectedElephantoName = selectedElephantoName
        self.panelColor = panelColor
        self.borderColor = borderColor
        self.reviewFailure = reviewFailure
        self.inline = inline
        self.inlineWidth = inlineWidth
        self.savingsContent = savingsContent
        self.copiedHistoryRequest = copiedHistoryRequest
        let latestBackupDate = (events + destinations.flatMap(\.events))
            .filter { DashboardBackupCalendarModel.status(for: $0.kind) != nil }
            .map(\.date)
            .max()
            ?? referenceDate
        _showingInlineHistory = State(initialValue: initialHistory)
        _displayedMonth = State(initialValue: initialMonth ?? latestBackupDate)
        _selectedDate = State(initialValue: initialSelectedDate ?? latestBackupDate)
    }

    private var model: DashboardBackupCalendarModel {
        DashboardBackupCalendarModel(events: events, month: displayedMonth, calendar: calendar,
                                     config: config, referenceDate: referenceDate, nextArchiveDate: nextArchiveDate,
                                     skipNextArchive: skipNextArchive,
                                     runtimeControl: runtimeControl,
                                     destinations: destinations)
    }

    @ViewBuilder var body: some View {
        Group {
            overviewCalendarContent
        }
        .task(id: copiedHistoryRequest) {
            guard let request = copiedHistoryRequest else { return }
            let evidence = events + destinations.flatMap(\.events)
            var eventTargets: [String: Set<String>] = [:]
            for lane in destinations {
                for event in lane.events { eventTargets[event.id, default: []].insert(lane.eventDestinations[event.id] ?? lane.target) }
            }
            let scopedEventTargets = eventTargets
            let read = Task.detached(priority: .utility) {
                SyncHistoryCopiedActivity(snapshot: SyncHistoryStore.load(in: [request.logDirectory], limit: 100_000),
                    events: evidence, eventDestinations: scopedEventTargets)
            }
            let result = await withTaskCancellationHandler(operation: { await read.value }, onCancel: { read.cancel() })
            guard !Task.isCancelled else { return }
            copiedActivity = result
            copiedReadRequest = request
        }
    }



    /// Dashboard shares the table's typography, palette and compact surfaces.
    /// The activity model and date navigation remain shared with Dashboard.
    private var overviewPalette: DashboardPalette { .init(colorScheme: colorScheme) }

    private var overviewCalendarContent: some View {
        let month = model
        let historyDays = calendarHistoryDays
        let displayedDays = showingInlineHistory ? historyDays : month.days.filter(\.isInDisplayedMonth)
        let counts = DashboardCalendarLegendCounts(days: displayedDays, calendar: calendar, referenceDate: referenceDate)
        let monthlyCounts = showingInlineHistory
            ? DashboardCalendarLegendCounts(days: month.days.filter(\.isInDisplayedMonth), calendar: calendar, referenceDate: referenceDate)
            : counts
        let day = (showingInlineHistory ? historyDays : month.days)
            .first { calendar.isDate($0.date, inSameDayAs: selectedDate) }
        let monthWidth = max(230, (inlineWidth - 14) * 0.60)
        let historySpacing: CGFloat = 2
        let historyCellSize = min(15, max(4, (monthWidth - 24 - 16 - 26 - 26 * historySpacing) / 26))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    CalendarSavingsIcon(size: 14)
                        .background(NativeLayoutMarker("dashboard-calendar-current-icon"))
                    (Text("Calendar").font(.system(size: 14, weight: .semibold))
                        .foregroundColor(overviewPalette.primaryText)
                     + Text(" · ").foregroundColor(overviewPalette.secondaryText)
                     + Text(selectedElephantoName).font(.system(size: 14, weight: .medium))
                        .foregroundColor(ElephantoReadableTint.color(calendarAccent, for: colorScheme)))
                        .lineLimit(2)
                }
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .elephantoBalancedGlass(tint: calendarAccent, radius: 10, surface: .band)
                    .background(LinearGradient(colors: [
                        calendarAccent.opacity(colorScheme == .dark ? 0.17 : 0.09),
                        calendarAccent.opacity(colorScheme == .dark ? 0.09 : 0.035)
                    ], startPoint: .leading, endPoint: .trailing),
                                in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .stroke(calendarAccent.opacity(colorScheme == .dark ? 0.30 : 0.18), lineWidth: 0.7))
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    .background(NativeLayoutMarker("dashboard-calendar-heading"))
                Spacer(minLength: 0)
                KeyboardButton {
                    if showingSavings { showingSavings = false; showingInlineHistory = true }
                    else { toggleInlineCalendarHistory() }
                } label: {
                    Label(showingInlineHistory && !showingSavings ? "Back to month" : "26-week history",
                          systemImage: showingInlineHistory && !showingSavings ? "calendar" : "chart.bar.xaxis")
                }.buttonStyle(DashboardDetailButtonStyle(tint: calendarAccent))
                    .elephantoKeyboardFocusable()
                    .keyboardControlLabel(showingInlineHistory && !showingSavings ? "Show monthly calendar" : "Expand Elephanto Calendar")
                    .accessibilityValue(showingInlineHistory && !showingSavings ? "26-week history" : "Month")
                if savingsContent != nil {
                    KeyboardButton {
                        if showingSavings { showingInlineHistory = false }
                        showingSavings.toggle()
                    } label: {
                        Label(showingSavings ? "Back to month" : "Savings", systemImage: showingSavings ? "calendar" : "dollarsign.circle")
                    }.onHorizontalMove { direction in
                        showingSavings = direction > 0
                        if direction < 0 { showingInlineHistory = true }
                    }
                    .buttonStyle(DashboardDetailButtonStyle(tint: showingSavings ? .green : calendarAccent))
                    .elephantoKeyboardFocusable().keyboardControlLabel(showingSavings ? "Show monthly calendar" : "Show calendar savings")
                    .accessibilityValue(showingSavings ? "Selected" : "Not selected")
                    .background(NativeLayoutMarker("dashboard-calendar-savings-tab"))
                }
            }
            if showingSavings, let savingsContent {
                savingsContent
                    .environment(\.dismissCalendarSavings, { showingSavings = false; showingInlineHistory = false })
                    .background(NativeLayoutMarker("dashboard-calendar-savings"))
            } else { HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 10) {
                    monthControls(monthStart: month.monthStart).frame(height: 36)
                        .background(NativeLayoutMarker("dashboard-calendar-controls"))
                    if showingInlineHistory {
                        // Keep the compact heatmap and its summary adjacent in the
                        // same stack. Do not size history through the monthly grid.
                        overviewHistoryPresentation(days: historyDays, cellSize: historyCellSize, spacing: historySpacing)
                            .keyboardNavigationScope { toggleInlineCalendarHistory() }
                            .transition(.identity)
                    } else {
                        VStack(spacing: 8) {
                            weekdayHeader
                            dayGrid(month: month).frame(height: 200)
                        }
                        .frame(height: 232, alignment: .top)
                        .transition(.identity)
                    }
                    overviewActivityMetrics(counts, monthly: monthlyCounts)
                    legend(counts: counts)
                }
                .padding(12).frame(width: monthWidth)
                .elephantoBalancedGlass(tint: calendarAccent, radius: 10)
                .background(overviewPalette.cardSurface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(overviewPalette.detailBorder))
                .background(NativeLayoutMarker(showingInlineHistory ? "dashboard-calendar-history" : "dashboard-calendar-month"))
                overviewCalendarDetails(day)
                    .padding(12).frame(maxWidth: .infinity, alignment: .topLeading)
                    .elephantoBalancedGlass(tint: calendarAccent, radius: 10)
                    .background(overviewPalette.cardSurface, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(overviewPalette.detailBorder))
                    .background(NativeLayoutMarker("dashboard-calendar-details"))
            } }
        }
        .foregroundStyle(overviewPalette.primaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toggleInlineCalendarHistory() {
        showingAllStatuses = false
        withAnimation(motion.enabled ? .easeOut(duration: 0.10) : nil) {
            if showingInlineHistory { displayedMonth = selectedDate }
            showingInlineHistory.toggle()
        }
    }

    private func overviewHistoryPresentation(days: [DashboardBackupCalendarDay], cellSize: CGFloat, spacing: CGFloat) -> some View {
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Backup activity").font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 4)
                if let first = days.first, let last = days.last {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar").accessibilityHidden(true)
                        Text((calendar.component(.year, from: first.date) == calendar.component(.year, from: last.date)
                         ? first.date.formatted(.dateTime.month(.abbreviated).day())
                         : first.date.formatted(.dateTime.month(.abbreviated).day().year())) + " – "
                         + last.date.formatted(.dateTime.month(.abbreviated).day().year()))
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(ElephantoReadableTint(calendarAccent))
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .elephantoBalancedGlass(tint: calendarAccent, radius: 7, surface: .badge)
                    .background(calendarAccent.opacity(colorScheme == .dark ? 0.14 : 0.07),
                                in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(calendarAccent.opacity(0.12), lineWidth: 0.5))
                    .accessibilityElement(children: .combine)
                    .background(NativeLayoutMarker("dashboard-calendar-history-range"))
                }
            }
            historyGrid(days: days, cellSize: cellSize, spacing: spacing, allWeekdays: true)
                .padding(8)
                .background(LinearGradient(colors: [calendarAccent.opacity(colorScheme == .dark ? 0.07 : 0.035),
                                                      calendarAccent.opacity(colorScheme == .dark ? 0.025 : 0.012)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(calendarAccent.opacity(0.09), lineWidth: 0.5))
        }
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .background(NativeLayoutMarker("dashboard-calendar-history-content"))
    }

    private func overviewActivityMetrics(_ counts: DashboardCalendarLegendCounts, monthly: DashboardCalendarLegendCounts) -> some View {
        HStack(spacing: 8) {
            overviewHistoryMetric("Month success", value: monthly.successPercentage.map { "\($0)%" } ?? "—",
                                  symbol: "checkmark.seal.fill", tint: calendarGreen)
                .quickHelp("\(monthly.successfulDays) of \(monthly.trackedDays) tracked days fully successful in \(displayedMonth.formatted(.dateTime.month(.wide).year())). All observed destinations must be working. Future and untracked dates are excluded.")
            overviewHistoryMetric("Archive days", value: String(counts.archived), symbol: "archivebox.fill", tint: calendarAccent)
                .quickHelp("Unique days with a completed archive in this calendar range.")
            overviewHistoryMetric("Scheduled days", value: String(counts.scheduled), symbol: "calendar.badge.clock", tint: .purple)
                .quickHelp("Unique days with a scheduled backup or archive in this calendar range.")
        }
        .background(NativeLayoutMarker("dashboard-calendar-summary"))
    }

    private func overviewHistoryMetric(_ title: String, value: String, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11))
                    .frame(width: 23, height: 23)
                    .background(tint.opacity(colorScheme == .dark ? 0.14 : 0.09), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                Text(value).font(.system(size: 20, weight: .semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.8)
            }.foregroundStyle(ElephantoReadableTint(tint))
            Text(title).font(.system(size: 9)).foregroundStyle(overviewPalette.secondaryText).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
        .elephantoBalancedGlass(tint: tint, radius: 9)
        .background(tint.opacity(colorScheme == .dark ? 0.08 : 0.035), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(tint.opacity(colorScheme == .dark ? 0.20 : 0.13), lineWidth: 0.5))
        .accessibilityElement(children: .combine)
    }

    private func overviewCalendarDetails(_ day: DashboardBackupCalendarDay?) -> some View {
        let archivalState = DashboardCalendarArchivalState.resolve(on: selectedDate,
            events: events + destinations.flatMap(\.events), currentEnabled: config?.archivesEnabled,
            referenceDate: referenceDate, calendar: calendar)
        return VStack(alignment: .leading, spacing: 12) {
            Text(selectedDate.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(overviewPalette.headerText)
            Divider()
            if let day, !day.destinationStatuses.isEmpty {
                ForEach(day.destinationStatuses) { destination in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 6) {
                            Image(systemName: "externaldrive.fill").font(.system(size: 12))
                                .foregroundStyle(ElephantoReadableTint(calendarDestinationColor(label: destination.label)))
                            Text(ElephantoDestinationLabel.isSecondaryLabel(destination.label) ? "Secondary Elephanto" : "Primary Elephanto")
                                .font(.system(size: 12, weight: .semibold)).lineLimit(2)
                        }
                        HStack(spacing: 6) {
                            Circle().fill(destinationBadgeColor(destination.status)).frame(width: 6, height: 6)
                            Text(destinationBadgeTitle(destination.status)).font(.system(size: 11, weight: .medium))
                                .foregroundStyle(ElephantoReadableTint(destinationBadgeColor(destination.status)))
                            if let last = destination.events.filter({ DashboardBackupCalendarModel.status(for: $0.kind) != nil }).map(\.date).max() {
                                Text("· " + last.formatted(date: .omitted, time: .shortened))
                                    .font(.system(size: 11)).foregroundStyle(overviewPalette.secondaryText)
                            }
                        }
                    }
                }
            } else {
                Text(selectedSummaryDetail(day)).font(.system(size: 12)).foregroundStyle(overviewPalette.secondaryText)
            }
            Divider()
            dailyCopiedSize(day: day)
            if archivalState.isEnabled == false || nextArchiveDate != nil {
                Divider()
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: config?.archiveSecurityKeyID != nil ? "lock.fill" : "archivebox")
                        .foregroundStyle(ElephantoReadableTint(calendarAccent))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(archivalState.isEnabled != false && skipNextArchive ? "Next archive skipped" : "Next archive")
                            .font(.system(size: 11)).foregroundStyle(overviewPalette.secondaryText)
                        if archivalState.isEnabled == false {
                            Text("Archival Not Enabled")
                                .font(.system(size: 12, weight: .semibold))
                                .background(NativeLayoutMarker("calendar-archival-not-enabled"))
                        } else if let nextArchiveDate {
                            Text(nextArchiveDate.formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 12, weight: .semibold))
                        }
                    }
                }.background(NativeLayoutMarker("calendar-next-archive"))
            }
            if day?.status == .failed, let reviewFailure {
                KeyboardButton("View activity", systemImage: "list.bullet") { reviewFailure() }
                    .buttonStyle(DashboardDetailButtonStyle(tint: calendarAccent)).elephantoKeyboardFocusable()
                    .keyboardControlLabel("View activity for failed calendar backup")
            }
        }
    }

    private func dailyCopiedSize(day: DashboardBackupCalendarDay?, compact: Bool = false) -> some View {
        let current = copiedReadRequest == copiedHistoryRequest
        let activity = current ? copiedActivity : .init()
        let hasRecordedSync = day?.displayEvents.contains(where: SyncHistoryCopiedActivity.isTransferEvent) ?? false
        let label = !current && copiedHistoryRequest != nil ? "Loading size…"
            : compact ? activity.historyDayLabel(on: selectedDate, recordedActivity: hasRecordedSync)
                : activity.dayLabel(on: selectedDate, recordedActivity: hasRecordedSync)
        let archive = activity.archiveDays[calendar.startOfDay(for: selectedDate)]
        return Group {
            if compact {
                Label(label, systemImage: "arrow.down.doc")
                    .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(overviewPalette.secondaryText)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "externaldrive.fill")
                            .foregroundStyle(ElephantoReadableTint(.blue)).accessibilityHidden(true)
                            .background(NativeLayoutMarker("calendar-data-backed-up-icon"))
                        Text("Data backed up")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(overviewPalette.secondaryText)
                    if activity.days[calendar.startOfDay(for: selectedDate)] == nil && archive == nil {
                        Text(label).font(.system(size: 12)).foregroundStyle(overviewPalette.secondaryText)
                    } else {
                        HStack(alignment: .top, spacing: 8) {
                            dailySizeTile("Files copied", value: label, icon: "doc.on.doc", tint: .blue,
                                marker: "calendar-copied-bytes-tile")
                            if let archive {
                                dailySizeTile("Archived", value: archive.bytes == nil ? "Not captured" : archive.label,
                                    icon: "archivebox", tint: .teal, marker: "calendar-archived-bytes-tile")
                            }
                        }.fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .quickHelp("Files copied shows recorded file-copy bytes for this plan on the selected day. Repeated copies count again. Archived shows the separate size of archives created that day. At least means some historical sizes are missing; absent evidence is never measured as zero.")
        .background(NativeLayoutMarker("calendar-daily-copied-size"))
    }

    private func dailySizeTile(_ title: String, value: String, icon: String, tint: Color, marker: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: icon)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(ElephantoReadableTint(tint))
            Text(value).font(.system(size: 15, weight: .semibold)).monospacedDigit()
                .foregroundStyle(overviewPalette.primaryText)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .topLeading)
        .padding(10)
        .elephantoBalancedGlass(tint: tint, radius: 9)
        .background(tint.opacity(colorScheme == .dark ? 0.09 : 0.055), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title + ": " + value)
        .background(NativeLayoutMarker(marker))
    }

    private var calendarHistoryDays: [DashboardBackupCalendarDay] {
        guard inline else { return resolveCalendarHistoryDays() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let inputs = DashboardInlineCalendarHistoryCache.Inputs(
            month: calendar.dateInterval(of: .month, for: displayedMonth)?.start ?? displayedMonth,
            calendar: calendar, events: events, destinations: destinations, config: try? encoder.encode(config),
            referenceDate: referenceDate, nextArchiveDate: nextArchiveDate,
            skipNextArchive: skipNextArchive, runtimeControl: runtimeControl)
        return inlineHistoryCache.value(for: inputs) { resolveCalendarHistoryDays() }
    }

    private func resolveCalendarHistoryDays() -> [DashboardBackupCalendarDay] {
        let end = calendar.dateInterval(of: .month, for: displayedMonth)?.end ?? displayedMonth
        let lastDay = calendar.date(byAdding: .day, value: -1, to: end) ?? end
        let endWeek = DashboardBackupCalendarModel.weekStart(containing: lastDay, calendar: calendar)
        let start = calendar.date(byAdding: .weekOfYear, value: -25, to: endWeek) ?? endWeek
        return DashboardBackupCalendarModel.weekDays(startingAt: start, events: events,
            calendar: calendar, config: config, referenceDate: referenceDate,
            nextArchiveDate: nextArchiveDate, skipNextArchive: skipNextArchive,
            runtimeControl: runtimeControl, destinations: destinations, weekCount: 26)
    }

    private func historyGrid(days: [DashboardBackupCalendarDay], cellSize: CGFloat = 15, spacing: CGFloat = 3,
                             allWeekdays: Bool = false) -> some View {
        let labels = calendarDayFormatters
        let start = planStartDate
        return HStack(alignment: .top, spacing: spacing) {
            VStack(spacing: spacing) {
                Color.clear.frame(height: 18)
                ForEach(0..<7, id: \.self) { weekday in
                    Text((allWeekdays ? ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
                        : ["", "Mon", "", "Wed", "", "Fri", ""])[weekday])
                        .font(.system(size: allWeekdays ? 9.5 : 9, weight: .medium)).foregroundStyle(ElephantoSecondaryText())
                        .frame(width: 26, height: cellSize, alignment: .leading)
                }
            }.accessibilityHidden(true)
            ForEach(0..<26, id: \.self) { week in
                let first = days[week * 7]
                VStack(spacing: spacing) {
                    let monthChanged = week == 0 || calendar.component(.month, from: first.date)
                        != calendar.component(.month, from: days[(week - 1) * 7].date)
                    Text(monthChanged ? first.date.formatted(.dateTime.month(.abbreviated)) : "")
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, allWeekdays && monthChanged ? 3 : 0)
                        .padding(.vertical, allWeekdays ? 2 : 0)
                        .background(allWeekdays && monthChanged ? calendarAccent.opacity(0.06) : .clear,
                                    in: RoundedRectangle(cornerRadius: 4))
                        .frame(width: cellSize, height: 18, alignment: .leading)
                        .accessibilityHidden(true)
                    // Keep native button/help anchors attached to fixed grid slots.
                    // Dates move between weeks when navigating, but controls need not be rebuilt.
                    ForEach(0..<7, id: \.self) { weekday in
                        let day = days[week * 7 + weekday]
                        let label = dayAccessibilityLabel(day, formatter: labels.date, start: start)
                        let selected = calendar.isDate(day.date, inSameDayAs: selectedDate)
                        let archived = day.displayEvents.contains { $0.kind == .backupRefreshSucceeded }
                            || day.destinationStatuses.contains { $0.status == .archived }
                        let tint = dayColor(archived ? .archived : day.status)
                        KeyboardButton { selectedDate = day.date } label: {
                            RoundedRectangle(cornerRadius: min(4, cellSize * 0.27))
                                .fill(allWeekdays ? AnyShapeStyle(LinearGradient(colors: day.status == .noData
                                    ? [calendarAccent.opacity(colorScheme == .dark ? 0.10 : 0.055),
                                       calendarAccent.opacity(colorScheme == .dark ? 0.05 : 0.025)]
                                    : [tint.opacity(0.88), tint.opacity(0.72)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing))
                                    : AnyShapeStyle(LinearGradient(colors: day.status == .noData
                                    ? [calendarNoData.opacity(0.13), calendarNoData.opacity(0.09)]
                                    : [tint.opacity(0.92), tint.opacity(0.72)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing)))
                                .overlay(ElephantoBalancedGlass(tint: tint, radius: min(4, cellSize * 0.27), surface: .badge, drawsOutline: false))
                                .overlay {
                                    RoundedRectangle(cornerRadius: min(4, cellSize * 0.27))
                                        .strokeBorder(selected ? calendarAccent : tint.opacity(day.status == .noData ? 0.06 : 0.20),
                                                      lineWidth: selected ? 2 : 0.5)
                                }
                                .shadow(color: selected && !allWeekdays ? calendarAccent.opacity(0.30) : .clear, radius: 3)
                                .overlay {
                                    if archived || day.status == .failed {
                                        Image(systemName: archived ? "archivebox" : "xmark")
                                            .font(.system(size: min(8, cellSize * 0.62), weight: .bold)).foregroundStyle(.white)
                                    }
                                }
                                .frame(width: cellSize, height: cellSize)
                        }
                        .buttonStyle(.plain).elephantoKeyboardFocusable()
                        .keyboardControlLabel(label)
                        .accessibilityIdentifier("dashboardCalendarHistoryDay-" + labels.identifier.string(from: day.date))
                        .quickHelp(label)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.bottom, 2)
        .accessibilityIdentifier("dashboardCalendarHistoryGrid")
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }



    private func monthControls(monthStart: Date) -> some View {
        HStack(spacing: 14) {
            calendarMonthButton(monthStart: monthStart, direction: -1, icon: "chevron.left", label: "Previous month")
            Spacer(minLength: 0)
            VStack(spacing: showingInlineHistory ? 3 : 0) {
                Text(monthTitle(monthStart))
                    .font(.system(size: 13, weight: .semibold, design: inline ? .default : .rounded))
                    .tracking(0.3)
                    .foregroundStyle(AnyShapeStyle(ElephantoReadableTint(calendarAccent)))
                    .lineLimit(1)
                    .padding(.horizontal, inline ? 12 : 0)
                    .padding(.vertical, inline ? 3 : 0)
                    .background(inline ? calendarAccent.opacity(colorScheme == .dark ? 0.14 : 0.06) : .clear,
                                in: Capsule())
                    .accessibilityAddTraits(.isHeader)
                if showingInlineHistory {
                    Text("26-WEEK VIEW")
                        .font(.system(size: 8, weight: .semibold)).tracking(1)
                        .foregroundStyle(ElephantoSecondaryText())
                }
            }
            Spacer(minLength: 0)
            calendarMonthButton(monthStart: monthStart, direction: 1, icon: "chevron.right", label: "Next month")
        }
    }





    private func calendarMonthButton(monthStart: Date, direction: Int, icon: String, label: String) -> some View {
        KeyboardButton {
            guard let month = calendar.date(byAdding: .month, value: direction, to: displayedMonth) else { return }
            displayedMonth = month
            let newMonth = DashboardBackupCalendarModel(
                events: events, month: month, calendar: calendar,
                config: config, referenceDate: referenceDate,
                nextArchiveDate: nextArchiveDate, skipNextArchive: skipNextArchive,
                runtimeControl: runtimeControl, destinations: destinations
            )
            selectedDate = newMonth.days.first { $0.status == .scheduledArchive || $0.status == .scheduledBackup }?.date
                ?? calendar.dateInterval(of: .month, for: month)?.start ?? month
        } label: {
            Image(systemName: icon)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 25, height: 25)
                .elephantoBalancedGlass(tint: calendarAccent, radius: 9, surface: .control)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
                .overlay {
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(ElephantoCardBorder.color(for: colorScheme), lineWidth: 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .elephantoKeyboardFocusable()
        .keyboardControlLabel(label)
        .accessibilityIdentifier(direction < 0 ? "dashboardCalendarPreviousMonth" : "dashboardCalendarNextMonth")
         .quickHelp(label)
        .disabled(!canNavigateMonth(direction, monthStart: monthStart))
    }

    private func canNavigateMonth(_ direction: Int, monthStart: Date) -> Bool {
        guard let candidate = calendar.date(byAdding: .month, value: direction, to: monthStart),
              let interval = calendar.dateInterval(of: .month, for: candidate) else { return false }
        return interval.end > planStartDate && interval.start <= calendarDisplayEndDate
    }

    private var calendarDisplayEndDate: Date {
        // Match month navigation: scheduled work remains browsable for one year,
        // bounded by the configured stop date and the latest lifecycle event.
        let hasFutureSchedule = nextArchiveDate != nil || config?.isLive == false
        let horizon = hasFutureSchedule
            ? calendar.date(byAdding: .year, value: 1, to: referenceDate) ?? referenceDate : referenceDate
        var end = min(config?.dailyStopDate ?? horizon, horizon)
        let allEvents = events + destinations.flatMap(\.events)
        let lifecycle = allEvents.filter {
            [.scheduleStopped, .scheduleAutoStopped, .scheduleRemoved, .scheduleReactivated].contains($0.kind)
        }.max { $0.date < $1.date }
        if let lifecycle, lifecycle.kind != .scheduleReactivated { end = min(end, lifecycle.date) }
        return end
    }

    private var weekdayHeader: some View {
        LazyVGrid(columns: calendarColumns, spacing: 0) {
            ForEach(["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"], id: \.self) { weekday in
                Text(weekday)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(ElephantoSecondaryText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity)
                    .frame(height: 24)
                    .overlay(NativeLayoutMarker("calendar-weekday-cell-" + weekday).allowsHitTesting(false))
            }
        }
        .accessibilityHidden(true)
        .frame(height: 24)
        .elephantoBalancedGlass(tint: calendarAccent, radius: 7, surface: .band)
        .background(colorScheme == .dark
                    ? Color(red: 31/255, green: 46/255, blue: 69/255)
                    : calendarAccent.opacity(0.055),
                    in: RoundedRectangle(cornerRadius: 7))
        .overlay(NativeLayoutMarker("calendar-weekday-strip").allowsHitTesting(false))
    }

    private func dayGrid(month: DashboardBackupCalendarModel, expanded: Bool = false) -> some View {
        let labels = calendarDayFormatters
        let start = planStartDate
        return DashboardCalendarMonthGrid(spacing: expanded || inline ? 5 : 3,
                                         horizontalSpacing: inline ? 7 : nil, minimumRowHeight: expanded ? 44 : 29) {
            ForEach(visibleDays(in: month)) { day in
                let label = dayAccessibilityLabel(day, formatter: labels.date, start: start)
                if calendar.isDate(day.date, equalTo: month.monthStart, toGranularity: .month) {
                    KeyboardButton { selectedDate = day.date } label: {
                        calendarDayCell(day, expanded: expanded)
                    }
                    .buttonStyle(.plain)
                    .elephantoKeyboardFocusable()
                    .keyboardControlLabel(label)
                    .accessibilityIdentifier("dashboardCalendarDay-\(labels.identifier.string(from: day.date))")
                    .quickHelp(label + " · " + selectedSummaryDetail(day))
                } else {
                    Color.clear.frame(minHeight: expanded ? 44 : 29)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func visibleDays(in month: DashboardBackupCalendarModel) -> [DashboardBackupCalendarDay] {
        guard let nextMonth = calendar.date(byAdding: .month, value: 1, to: month.monthStart) else {
            return month.days
        }
        // Keep leading blank cells for weekday alignment, but never show dates
        // from the previous or next month in this month's grid.
        return month.days.filter { $0.date < nextMonth }
    }

    private func calendarDayCell(_ day: DashboardBackupCalendarDay, expanded: Bool = false) -> some View {
        let selected = calendar.isDate(day.date, inSameDayAs: selectedDate)
        let today = calendar.isDate(day.date, inSameDayAs: referenceDate)
        // Keep the date and event glyph on one line: the archive must never be squeezed
        // into the tiny space below the number, even in a six-week month.
        let markerStatus: DashboardBackupDayStatus = day.displayEvents.contains { $0.kind == .backupRefreshSucceeded }
            || day.destinationStatuses.contains { $0.status == .archived } ? .archived : day.status
        return VStack(spacing: 2) {
            HStack(spacing: inline ? 2 : 3) {
                if inline {
                    Color.clear.frame(width: 11, height: 12).accessibilityHidden(true)
                }
                Text(String(format: "%02d", calendar.component(.day, from: day.date)))
                    .font(.system(size: expanded ? 16 : 13, weight: day.status == .noData ? .regular : .semibold, design: .rounded))
                    .monospacedDigit()
                    .fixedSize()
                    .frame(width: inline ? 20 : nil)
                if markerStatus != .noData && markerStatus != .active {
                    Image(systemName: daySymbol(markerStatus))
                        .font(.system(size: inline ? 10 : expanded ? 14 : 12, weight: .semibold))
                        .foregroundStyle(ElephantoReadableTint(dayColor(markerStatus)))
                        .frame(width: inline ? 11 : expanded ? 16 : 14, height: inline ? 12 : expanded ? 16 : 14)
                        .fixedSize()
                        .accessibilityHidden(true)
                        .quickHelp(statusTitle(markerStatus).capitalized)
                } else if inline {
                    Color.clear.frame(width: 11, height: 12).accessibilityHidden(true)
                }
            }
            HStack(spacing: 3) {
                if day.destinationStatuses.count > 1 {
                    ForEach(day.destinationStatuses) { destination in
                        Circle().fill(calendarDestinationColor(label: destination.label))
                            .frame(width: 5, height: 5)
                    }
                } else {
                    Circle().fill(dayColor(day.status))
                        .frame(width: 5, height: 5)
                        .opacity(day.status == .noData ? 0 : 1)
                }
            }
            .frame(height: 5)
            .accessibilityHidden(true)
        }
        .foregroundStyle(inline ? AnyShapeStyle(day.status == .noData ? overviewPalette.secondaryText : overviewPalette.primaryText)
            : day.isInDisplayedMonth ? AnyShapeStyle(ElephantoReadableTint(dayColor(day.status))) : AnyShapeStyle(ElephantoSecondaryText()))
        .frame(maxWidth: .infinity, minHeight: expanded ? 44 : 29, maxHeight: .infinity)
        .elephantoBalancedGlass(tint: calendarAccent, radius: 7, surface: .badge)
        .background {
            RoundedRectangle(cornerRadius: 7)
                .fill(selected ? calendarAccent.opacity(colorScheme == .dark ? 0.20 : 0.13)
                      : day.status == .noData ? (inline ? calendarAccent.opacity(0.02) : .clear) : dayColor(day.status).opacity(0.07))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .stroke(selected ? calendarAccent : today ? calendarAccent.opacity(0.35) : .clear,
                        lineWidth: selected ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
    }

    private func legend(expanded: Bool = false, counts: DashboardCalendarLegendCounts? = nil) -> some View {
        HStack(spacing: 4) {
            HStack(spacing: inline ? 3 : 8) {
                legendItem("Active", color: calendarGreen, count: counts?.active)
                legendItem("Failed", color: calendarRed, count: counts?.failed)
                legendItem("Paused", color: calendarGold, count: counts?.paused)
                legendItem("Stopped", color: .secondary, count: counts?.stopped)
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            KeyboardButton { showingAllStatuses = true } label: {
                Image(systemName: expanded || inline ? "list.bullet" : "arrow.up.left.and.arrow.down.right")
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ElephantoUtilityButtonStyle(tint: calendarAccent))
            .foregroundStyle(ElephantoReadableTint(calendarAccent))
            .elephantoKeyboardFocusable()
            .keyboardControlLabel("Show all calendar statuses")
            .quickHelp("Show all calendar statuses")
            .popover(isPresented: Binding(
                get: { showingAllStatuses },
                set: { showingAllStatuses = $0 }
            ), arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Calendar statuses").font(.headline)
                        Spacer()
                        ElephantoDialogAction(kind: .close) { showingAllStatuses = false }
                            .elephantoKeyboardFocusable()
                            .keyboardControlLabel("Close calendar statuses")
                    }
                    legendPopoverItem("Active", color: calendarGreen)
                    legendPopoverItem("Failed", color: calendarRed)
                    legendPopoverItem("Paused", color: calendarGold)
                    legendPopoverItem("Stopped", color: .secondary)
                    legendPopoverItem("Reactivated", color: calendarGreen)
                    legendPopoverItem("Completed archive", color: calendarGreen)
                    legendPopoverItem("Scheduled archive", color: calendarAccent)
                    legendPopoverItem("Skipped", color: calendarGold)
                    legendPopoverItem("No data", color: calendarNoData)
                }
                .padding(20)
                .frame(width: 280)
                .keyboardNavigationScope { showingAllStatuses = false }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(ElephantoSecondaryText())
        .padding(.top, inline ? 5 : 0)
        .overlay(alignment: .top) {
            if inline { overviewPalette.detailBorder.frame(height: 0.5).accessibilityHidden(true) }
        }
    }

    private func legendPopoverItem(_ title: String, color: Color) -> some View {
        CalendarStatusLegendRow(title: title, symbol: legendSymbol(title), color: color)
    }

    private func legendItem(_ title: String, color: Color, count: Int? = nil) -> some View {
        HStack(spacing: inline ? 3 : 5) {
            if inline {
                Image(systemName: legendSymbol(title)).font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(ElephantoReadableTint(color)).accessibilityHidden(true)
            } else {
                Circle().fill(color).frame(width: 7, height: 7)
            }
            Text(title).lineLimit(1).minimumScaleFactor(0.85)
            if let count {
                Text(String(count)).lineLimit(1).fixedSize().font(.system(size: 9.5, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(ElephantoReadableTint(color))
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(color.opacity(0.13), in: Capsule())
            }
        }
        .font(.system(size: inline ? 10.5 : 12, weight: inline ? .medium : .regular))
        .padding(.horizontal, inline ? 3 : 0).padding(.vertical, inline ? 5 : 0)
        .background(inline ? color.opacity(colorScheme == .dark ? 0.14 : 0.07) : .clear, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(count.map { title + ", " + String($0) + " days" } ?? title)
        .background(NativeLayoutMarker("calendar-legend-" + title))
    }

    private func legendSymbol(_ title: String) -> String {
        switch title {
        case "Active", "Reactivated": return "checkmark.circle.fill"
        case "Failed": return "exclamationmark.circle.fill"
        case "Paused": return "pause.circle.fill"
        case "Stopped": return "stop.circle.fill"
        case "Completed archive": return "archivebox.fill"
        case "Scheduled archive": return "calendar"
        case "Skipped": return "forward.end.fill"
        default: return "circle.dashed"
        }
    }





    private func destinationBadgeColor(_ status: DashboardBackupDayStatus) -> Color {
        switch status {
        case .active, .archived, .resumed, .reactivated:
            return colorScheme == .dark ? Color(red: 0.53, green: 0.84, blue: 0.61) : Color(red: 0.20, green: 0.44, blue: 0.27)
        case .failed:
            return colorScheme == .dark ? Color(red: 0.98, green: 0.65, blue: 0.59) : Color(red: 0.64, green: 0.20, blue: 0.15)
        case .skipped, .delayed, .paused:
            return colorScheme == .dark ? Color(red: 0.94, green: 0.77, blue: 0.46) : Color(red: 0.48, green: 0.31, blue: 0.10)
        default: return colorScheme == .dark ? Color.white.opacity(0.85) : Color.primary.opacity(0.75)
        }
    }

    private var calendarColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 24), spacing: inline ? 7 : 5), count: 7)
    }

    private var planStartDate: Date {
        let allEvents = events + destinations.flatMap(\.events)
        let destinationStart = destinations.map(\.introducedAt)
            .filter { $0 != .distantPast }.min()
        return calendar.startOfDay(for: DashboardBackupCalendarModel.startDate(
            events: allEvents, config: config, referenceDate: referenceDate,
            destinationStart: destinationStart
        ))
    }

    private func destinationBadgeTitle(_ status: DashboardBackupDayStatus) -> String {
        switch status {
        case .active: return config?.isArchiveOnly == true ? "Completed" : "Active"
        case .failed: return "Failed"
        case .skipped: return "Skipped"
        case .delayed: return "Delayed"
        case .resumed: return "Resumed"
        case .archived: return "Archived"
        case .scheduledArchive, .scheduledBackup: return "Scheduled"
        default: return statusTitle(status).capitalized
        }
    }

    private func destinationStatusTitle(_ status: DashboardBackupDayStatus) -> String {
        if status == .active {
            return config?.isArchiveOnly == true ? "Backup completed" : config?.isLive == true ? "Active Live" : "Active Snapshot"
        }
        return statusTitle(status).capitalized
    }

    private func monthTitle(_ monthStart: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        return formatter.string(from: monthStart)
    }

    private var calendarDayFormatters: (date: DateFormatter, identifier: DateFormatter) {
        let date = DateFormatter()
        date.calendar = calendar; date.locale = .current; date.dateStyle = .long
        let identifier = DateFormatter()
        identifier.calendar = calendar; identifier.locale = Locale(identifier: "en_US_POSIX")
        identifier.dateFormat = "yyyy-MM-dd"
        return (date, identifier)
    }

    private func dayAccessibilityLabel(_ day: DashboardBackupCalendarDay, formatter: DateFormatter, start: Date) -> String {
        let lanes = day.destinationStatuses.map {
            "\($0.label), \(destinationStatusTitle($0.status))"
        }.joined(separator: "; ")
        let date = formatter.string(from: day.date)
        if !day.isInDisplayedMonth, day.date < start {
            return "\(date), Elephanto not configured yet"
        }
        return "\(date), \(statusTitle(day.status))\(lanes.isEmpty ? "" : "; " + lanes)"
    }

    private func selectedSummaryDetail(_ day: DashboardBackupCalendarDay?) -> String {
        guard let day else { return "Select a date to review its backup status." }
        if !day.isInDisplayedMonth, day.date < planStartDate {
            return "This Elephanto plan did not exist on this day."
        }
        if isPendingArchiveSkip(day) {
            return "The next scheduled archive will be skipped at your request." + (config?.isLive == true ? " Elephanto Live continues mirroring source changes." : "")
        }
        if day.date > calendar.startOfDay(for: referenceDate), day.status == .paused {
            if let end = runtimeControl?.pausedUntil {
                return "Automatic backups and archives are paused until \(end.formatted(date: .abbreviated, time: .shortened))."
            }
            return "Automatic backups and archives remain paused until you resume this plan."
        }
        if day.date > calendar.startOfDay(for: referenceDate), day.status == .stopped {
            return config?.dailyStopDate.map { stop in
                stop > referenceDate ? "This plan is scheduled to stop on \(stop.formatted(date: .abbreviated, time: .shortened))."
                    : "This plan stopped on \(stop.formatted(date: .abbreviated, time: .shortened))."
            }
                ?? "This plan is stopped. Reactivate it to schedule future backups."
        }
        if day.status == .scheduledArchive, let nextArchiveDate {
            let frequency = config?.archiveFrequency == "monthly" ? "Monthly" : config?.archiveFrequency == "days" ? ((config?.archiveEveryDays ?? 1) == 1 ? "Daily" : "Every \(config?.archiveEveryDays ?? 1) days") : "Weekly"
            let time = calendar.dateComponents([.hour, .minute], from: nextArchiveDate)
            let projected = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0,
                                          second: 0, of: day.date) ?? day.date
            return "\(frequency) archive scheduled for \(projected.formatted(date: .abbreviated, time: .shortened))."
        }
        if day.status == .scheduledBackup, let config,
           let projected = calendar.date(bySettingHour: config.dailyHour, minute: config.dailyMinute,
                                         second: 0, of: day.date) {
            return "Snapshot backup scheduled for \(projected.formatted(date: .abbreviated, time: .shortened))."
        }
        let matchingLaneEvents = day.destinationStatuses
            .filter { $0.status == day.status }
            .flatMap(\.events)
            .filter { DashboardBackupCalendarModel.status(for: $0) == day.status }
        let matchingPlanEvents = day.displayEvents.filter {
            DashboardBackupCalendarModel.status(for: $0) == day.status
        }
        let relevantEvents = matchingLaneEvents + matchingPlanEvents
        guard !relevantEvents.isEmpty else {
            return day.status == .active ? "Elephanto Live was active on this day."
                : "\(statusTitle(day.status).capitalized) on this day."
        }
        return DashboardCalendarStatusSummary.detail(for: day.status)
    }

    private func isPendingArchiveSkip(_ day: DashboardBackupCalendarDay) -> Bool {
        day.status == .skipped && (config?.isLive == true || config?.isArchiveOnly == true) && skipNextArchive
            && nextArchiveDate.map { $0 > referenceDate && calendar.isDate(day.date, inSameDayAs: $0) } == true
    }

    private func statusTitle(_ status: DashboardBackupDayStatus) -> String {
        switch status {
        case .active: return "active backup"
        case .failed: return "failed backup"
        case .skipped: return "skipped backup"
        case .delayed: return "delayed backup"
        case .resumed: return "resumed backup"
        case .paused: return "paused"
        case .stopped: return "stopped"
        case .reactivated: return "reactivated"
        case .archived: return "archive completed"
        case .scheduledBackup: return "scheduled backup"
        case .scheduledArchive: return "scheduled archive"
        case .noData: return "no backup data"
        case .mixed: return "mixed destination status"
        }
    }

    private func daySymbol(_ status: DashboardBackupDayStatus) -> String {
        switch status {
        case .active: return "checkmark"
        case .failed: return "xmark"
        case .skipped: return "minus"
        case .delayed: return "clock.badge.exclamationmark"
        case .resumed: return "play.fill"
        case .paused: return "pause.fill"
        case .stopped: return "stop.fill"
        case .reactivated: return "arrow.clockwise"
        case .archived: return "archivebox.fill"
        case .scheduledBackup: return "clock"
        case .scheduledArchive: return "calendar.badge.clock"
        case .noData: return "circle"
        case .mixed: return "circle.lefthalf.filled"
        }
    }

    private func dayColor(_ status: DashboardBackupDayStatus) -> Color {
        switch status {
        case .active: return calendarGreen
        case .failed: return calendarRed
        case .skipped: return calendarGold
        case .delayed: return calendarGold
        case .resumed: return calendarGreen
        case .paused: return calendarGold
        case .stopped: return .secondary
        case .reactivated: return calendarGreen
        case .archived: return calendarGreen
        case .scheduledArchive, .scheduledBackup: return calendarAccent
        case .noData: return Color.primary.opacity(0.82)
        case .mixed: return calendarAccent
        }
    }

    private var calendarAccent: Color { ElephantoDestinationColor.primary }
    private var calendarRoleBlue: Color { ElephantoDestinationColor.primaryRole(for: colorScheme) }
    private var calendarTeal: Color { ElephantoDestinationColor.secondary(for: colorScheme) }
    private func calendarDestinationColor(label: String) -> Color {
        ElephantoDestinationLabel.isSecondaryLabel(label) ? calendarTeal : calendarRoleBlue
    }
    private var calendarGreen: Color { Color(red: 0.27, green: 0.59, blue: 0.36) }
    private var calendarRed: Color { Color(red: 0.72, green: 0.27, blue: 0.21) }
    private var calendarGold: Color { Color(red: 0.68, green: 0.45, blue: 0.17) }
    private var calendarNoData: Color { Color.primary.opacity(0.62) }
}



/// Distributes month rows through the available card height without stretching the page.
private struct DashboardCalendarMonthGrid: Layout {
    let spacing: CGFloat
    var horizontalSpacing: CGFloat? = nil
    let minimumRowHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = max(1, (subviews.count + 6) / 7)
        let minimumHeight = CGFloat(rows) * minimumRowHeight + CGFloat(rows - 1) * spacing
        return CGSize(width: proposal.width ?? 280, height: max(minimumHeight, proposal.height ?? minimumHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = max(1, (subviews.count + 6) / 7)
        let columnSpacing = horizontalSpacing ?? spacing
        let width = max(0, (bounds.width - 6 * columnSpacing) / 7)
        let height = max(minimumRowHeight, (bounds.height - CGFloat(rows - 1) * spacing) / CGFloat(rows))
        for (index, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + CGFloat(index % 7) * (width + columnSpacing),
                                   y: bounds.minY + CGFloat(index / 7) * (height + spacing)),
                       proposal: ProposedViewSize(width: width, height: height))
        }
    }
}



/// The popover legend is independent of the compact counted badges below the calendar.
struct CalendarStatusLegendRow: View {
    let title: String
    let symbol: String
    let color: Color
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(ElephantoReadableTint(color)).accessibilityHidden(true)
            Text(title).lineLimit(1)
        }
        .font(.system(size: 10.5, weight: .medium))
        .padding(.horizontal, 3).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .background(NativeLayoutMarker("calendar-popover-legend-" + title))
    }
}
