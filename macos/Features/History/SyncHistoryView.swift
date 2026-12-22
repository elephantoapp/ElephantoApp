import SwiftUI
import AppKit
import Darwin

/// Journal changes are hints only. All counts still come from the existing
/// scoped, authoritative history refresh, with polling as a fallback.
final class SyncHistoryJournalObservation {
    private let urls: [URL]
    private let queue = DispatchQueue(label: "com.elephanto.notification-journals", qos: .utility)
    private var sources: [DispatchSourceFileSystemObject] = []
    private var timer: DispatchSourceTimer?
    let updates: AsyncStream<Void>
    private let signal: AsyncStream<Void>.Continuation

    init(urls: [URL], fallback: DispatchTimeInterval = .seconds(5)) {
        self.urls = urls
        (updates, signal) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        rearm()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + fallback, repeating: fallback)
        let signal = self.signal
        timer.setEventHandler { signal.yield() }
        self.timer = timer
        timer.resume()
        signal.yield()
    }

    static func journalURLs(directories: [URL], home: URL) -> [URL] {
        [SyncHistoryStore.globalControlFile(home: home)] + directories.flatMap { directory in
            let activity = ElephantoActivityHistory.file(in: directory)
            return [SyncHistoryStore.file(in: directory), activity,
                    ElephantoPlanHistory.file(in: ElephantoPlanHistory.root(for: activity))]
        }
    }

    func rearm() {
        sources.forEach { $0.cancel() }
        sources.removeAll()
        var seen = Set<URL>()
        let signal = self.signal
        // Parent vnodes catch creation and atomic replacement of the journals.
        for candidate in urls.flatMap({ [$0, $0.deletingLastPathComponent()] })
            where sources.count < 192 && seen.insert(candidate).inserted {
            let descriptor = open(candidate.path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                eventMask: [.write, .extend, .rename, .delete, .revoke], queue: queue)
            source.setEventHandler { signal.yield() }
            source.setCancelHandler { close(descriptor) }
            sources.append(source)
            source.resume()
        }
    }

    func cancel() {
        signal.finish()
        timer?.cancel()
        timer = nil
        sources.forEach { $0.cancel() }
        sources.removeAll()
    }

    deinit { cancel() }
}


/// Day visibility is presentation state; recorded entries remain available.
struct SyncHistoryDayExpansionState: Sendable {
    private var overrides: [Date: Bool] = [:]

    init() {}

    func isExpanded(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        overrides[calendar.startOfDay(for: date)] ?? calendar.isDate(date, inSameDayAs: now)
    }

    mutating func toggle(_ date: Date, now: Date = Date(), calendar: Calendar = .current) {
        overrides[calendar.startOfDay(for: date)] = !isExpanded(date, now: now, calendar: calendar)
    }

    mutating func reset() { overrides.removeAll(keepingCapacity: true) }
}

/// Resolve presentation navigation from the exact retained journal and current
/// destination. Display names never establish plan identity.
enum SyncHistoryActivityNavigation {
    struct Reference: Equatable, Sendable {
        let recordID: String
        let journalPath: String
        let destination: String
    }
    struct Plan: Equatable, Sendable {
        let scheduleID: String
        let journalPath: String
        let destinations: [String]
    }
    struct Target: Equatable, Sendable {
        let scheduleID: String
        let destinationIndex: Int
        let destination: String
    }
    static func target(for reference: Reference, plans: [Plan]) -> Target? {
        guard !reference.recordID.isEmpty, reference.journalPath.hasPrefix("/"),
              !reference.journalPath.contains("\0"), !reference.destination.isEmpty else { return nil }
        let matches: [Target] = plans.flatMap { plan -> [Target] in
            guard !plan.scheduleID.isEmpty, plan.journalPath == reference.journalPath else { return [] }
            return plan.destinations.enumerated().compactMap { index, destination in
                guard destination == reference.destination else { return nil }
                return Target(scheduleID: plan.scheduleID, destinationIndex: index, destination: destination)
            }
        }
        return matches.count == 1 ? matches[0] : nil
    }
}

/// App-owned interaction color is separate from event status and destination roles.
struct HistoryInteractionPalette {
    let theme: ElephantoAccentTheme
    let scheme: ColorScheme
    let legacy: Color
    var ink: Color { theme == .blue ? legacy : theme.foreground(for: scheme) }
    var fill: Color { theme == .blue ? legacy : theme.fill(for: scheme) }
    var border: Color { theme == .blue ? legacy : theme.border(for: scheme) }
}

/// A contained account panel. Presentation preferences never remove recorded history.
private struct SyncHistorySectionFrames: PreferenceKey {
    static let defaultValue: [Bool: Anchor<CGRect>] = [:]
    static func reduce(value: inout [Bool: Anchor<CGRect>], nextValue: () -> [Bool: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

/// The section's paging transaction stays immediate. Only this passive fill
/// can animate across the measured and potentially unequal tab widths.
private struct SyncHistorySectionHighlight: View {
    let frame: CGRect
    let errors: Bool
    let tint: Color
    private var motion = ElephantoMotion()

    var body: some View {
        RoundedRectangle(cornerRadius: 9)
            .fill(tint)
            .background(NativeLayoutMarker("sync-history-section-selection").allowsHitTesting(false))
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
            .animation(motion.enabled ? .spring(response: 0.24, dampingFraction: 1) : nil, value: errors)
            .transaction { if motion.enabled { $0.disablesAnimations = false } }
            .id(motion.enabled)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct SyncHistoryView: View {
    let directories: [URL]
    let home: URL
    let maximumHeight: CGFloat
    private let notificationPageSize: Int
    let openPath: (URL) -> Void
    let onSeen: (() -> Void)?
    let onUnreadChange: ((SyncHistoryNotificationData.BadgePublication) -> Void)?
    let activityPlans: [SyncHistoryActivityNavigation.Plan]
    let onOpenActivity: ((SyncHistoryActivityNavigation.Reference) -> Bool)?
    let dismiss: () -> Void
    private let sharedNotificationData: SyncHistoryNotificationData?
    private let notificationContext: SyncHistoryNotificationData.Namespace
    @AppStorage("hourFormat") private var notificationHourFormat = "24"
    @StateObject private var localNotificationData = SyncHistoryNotificationData()
    private var notificationData: SyncHistoryNotificationData { sharedNotificationData ?? localNotificationData }
    private var notificationRequest: SyncHistoryNotificationData.Request {
        .init(namespace: notificationContext, limit: notificationPageSize,
              activityBefore: activityBefore, errorsBefore: errorsBefore,
              presentation: .capture(hourFormat: notificationHourFormat))
    }
    private struct NotificationRefreshKey: Equatable {
        let request: SyncHistoryNotificationData.Request
        let refreshID: UUID
    }
    @State private var snapshot = SyncHistoryStore.Snapshot()
    @State private var presentation = SyncHistoryPresentationStore.State()
    @State private var loading = true
    @State private var visibleCounts: [Date: Int] = [:]
    @State private var activityDayExpansion = SyncHistoryDayExpansionState()
    @State private var errorDayExpansion = SyncHistoryDayExpansionState()
    @State private var expansionDay = Calendar.current.startOfDay(for: Date())
    @State private var expansionCalendarKey = Prepared.currentCalendarKey
    @State private var expandedRepeats = Set<String>()
    @State private var repeatLimits: [String: Int] = [:]
    private let grouping = ElephantoHistoryGrouping.date
    @State private var section = Section.activity
    @State private var refreshID = UUID()
    @State private var activityBefore: SyncHistoryStore.NotificationCursor?
    @State private var errorsBefore: SyncHistoryStore.NotificationCursor?
    @State private var hiddenRecordIDs = Set<String>()
    @State private var dismissingRecordIDs = Set<String>()
    @State private var dismissingAll = false
    @State private var readingRecordIDs = Set<String>()
    @State private var readTask: Task<Void, Never>?
    private enum HeaderAction { case refresh, dismissAll(Section) }
    @State private var pendingHeaderAction: HeaderAction?
    @State private var presentationMutationID = UUID()
    @State private var presentationIssue: String?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.elephantoAccentTheme) private var accentTheme

    private var headerPalette: HistoryInteractionPalette {
        .init(theme: accentTheme, scheme: colorScheme, legacy: ElephantoDestinationColor.source(for: colorScheme))
    }
    private var morePalette: HistoryInteractionPalette {
        .init(theme: accentTheme, scheme: colorScheme, legacy: .blue)
    }

    @MainActor init(directories: [URL], home: URL, maximumHeight: CGFloat = 560, notificationPageSize: Int = 20_000,
         openPath: @escaping (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
         onSeen: (() -> Void)? = nil, activityPlans: [SyncHistoryActivityNavigation.Plan] = [],
         onOpenActivity: ((SyncHistoryActivityNavigation.Reference) -> Bool)? = nil,
         notificationData: SyncHistoryNotificationData? = nil,
         notificationContext: SyncHistoryNotificationData.Namespace? = nil,
         onUnreadChange: ((SyncHistoryNotificationData.BadgePublication) -> Void)? = nil,
         dismiss: @escaping () -> Void) {
        self.directories = directories; self.home = home; self.maximumHeight = maximumHeight
        self.notificationPageSize = max(1, min(notificationPageSize, 20_000))
        self.openPath = openPath; self.onSeen = onSeen; self.activityPlans = activityPlans
        self.onOpenActivity = onOpenActivity; self.dismiss = dismiss
        self.onUnreadChange = onUnreadChange
        self.sharedNotificationData = notificationData
        let context = notificationContext ?? .init(homePath: home.path,
            directoryPaths: directories.map { $0.path },
            plans: activityPlans.map { plan in
                .init(id: plan.scheduleID, source: "", journalPath: plan.journalPath,
                    destinations: plan.destinations.enumerated().map {
                        .init(role: $0.offset == 0 ? "Primary" : "Secondary", path: $0.element)
                    })
            })
        self.notificationContext = context
        if let cached = notificationData?.cached(.init(namespace: context,
            limit: max(1, min(notificationPageSize, 20_000)))), let state = cached.value.presentation,
            let prepared = cached.value.prepared {
            _snapshot = State(initialValue: cached.value.snapshot)
            _presentation = State(initialValue: state)
            _prepared = State(initialValue: prepared)
            _presentationIssue = State(initialValue: cached.issue)
            _loading = State(initialValue: false)
        }
    }

    private typealias Section = SyncHistoryStore.NotificationSection
    @State private var prepared = Prepared()
    struct Prepared: Sendable {
        var calendarKey = Self.currentCalendarKey
        static var currentCalendarKey: String {
            let calendar = Calendar.current
            return "\(calendar.identifier)|\(calendar.timeZone.identifier)|\(Locale.current.identifier)"
        }
        var errors: [SyncHistoryRecord] = []
        var activity: [SyncHistoryRecord] = []
        var errorRows: [SyncHistoryDisplayRow] = []
        var activityDays: [PreparedDay] = []
        var errorDays: [PreparedDay] = []
        init() {}
        init(snapshot: SyncHistoryStore.Snapshot, presentation: SyncHistoryPresentationStore.State, hidden: Set<String>) {
            let dismissible = presentation.visibleRecords(snapshot.records).filter { !hidden.contains($0.id) }
            // The repository compacts the complete visible journal before applying
            // the page cursor and retaining its exact unread membership.
            errors = dismissible.filter { $0.notificationNeedsAttention }
            activity = dismissible.filter { !$0.notificationNeedsAttention }
            errorRows = snapshot.notificationRows(errors)
            func days(_ records: [SyncHistoryRecord], _ rows: [SyncHistoryDisplayRow]) -> [PreparedDay] {
                let calendar = Calendar.current
                let records = Dictionary(grouping: records) { calendar.startOfDay(for: $0.date) }
                let rows = Dictionary(grouping: rows) { calendar.startOfDay(for: $0.record.date) }
                return records.keys.sorted(by: >).map { .init(id: $0, records: records[$0] ?? [], rows: rows[$0] ?? []) }
            }
            activityDays = days(activity, activity.map { .init(id: $0.id, records: [$0]) })
            errorDays = days(errors, errorRows)
        }
    }
    struct PreparedDay: Sendable {
        let id: Date
        let records: [SyncHistoryRecord]
        let rows: [SyncHistoryDisplayRow]
        let fileCount: Int
        let sizeLabel: String?
        let runCount: Int
        init(id: Date, records: [SyncHistoryRecord], rows: [SyncHistoryDisplayRow]) {
            self.id = id; self.records = records; self.rows = rows
            let files = records.filter { !$0.isRunSummary }
            fileCount = files.count; runCount = Set(records.map(\.runID)).count
            if files.isEmpty { sizeLabel = nil; return }
            var total: Int64 = 0, known = 0, overflow = false
            for file in files {
                guard let bytes = file.sizeSummary.bytes else { continue }
                known += 1
                let sum = total.addingReportingOverflow(bytes)
                overflow = overflow || sum.overflow
                if !overflow { total = sum.partialValue }
            }
            sizeLabel = known == 0 ? "Not recorded" : overflow || known != files.count ? "Size incomplete"
                : SyncHistorySizeSummary(bytes: total, context: nil).label
        }
    }
    private var errors: [SyncHistoryRecord] { prepared.errors }
    private var activity: [SyncHistoryRecord] { prepared.activity }
    private var shownRecords: [SyncHistoryRecord] { section == .activity ? activity : errors }
    private var errorRows: [SyncHistoryDisplayRow] { prepared.errorRows }
    private var preparedDays: [PreparedDay] { section == .activity ? prepared.activityDays : prepared.errorDays }
    private var sectionTitle: String { section == .activity ? "Sync activity" : "Errors & warnings" }
    private var sectionIDs: Set<String> { snapshot.notificationMembership[section] }
    private var dismissalBusy: Bool { dismissingAll || !dismissingRecordIDs.isEmpty }
    private var hasEarlier: Bool {
        section == .activity ? snapshot.notificationHasEarlierActivity : snapshot.notificationHasEarlierErrors
    }
    private var hasCursor: Bool { section == .activity ? activityBefore != nil : errorsBefore != nil }
    private var canDismissAll: Bool {
        !loading && !dismissingAll && presentationIssue == nil && snapshot.policyIssue == nil
            && snapshot.unreadableFiles == 0 && !sectionIDs.isEmpty && !shownRecords.isEmpty
    }
    // Match the main canvas and panel's navy hues without inheriting AppKit's
    // charcoal control backgrounds inside this contained dark surface.
    private var panelSurface: Color {
        colorScheme == .dark ? Color(red: 0.07, green: 0.10, blue: 0.14) : Color(nsColor: .controlBackgroundColor)
    }
    private var raisedSurface: Color {
        colorScheme == .dark ? Color(red: 0.09, green: 0.14, blue: 0.20) : Color(nsColor: .controlBackgroundColor)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            sections
            Divider()
            GeometryReader { viewport in
                // Keep an owned viewport even when empty so keyboard scrolling
                // stays inside the overlay instead of reaching the page behind.
                ScrollViewReader { proxy in
                    ElephantoVerticalScrollView {
                        if loading, snapshot.records.isEmpty {
                            HStack(spacing: 8) { ElephantoOperationIndicator(); Text("Loading Sync History…") }
                                .frame(maxWidth: .infinity, minHeight: max(0, viewport.size.height))
                        } else if shownRecords.isEmpty {
                            emptyState.frame(minHeight: max(0, viewport.size.height))
                        } else {
                            LazyVStack(alignment: .leading, spacing: 4, pinnedViews: [.sectionHeaders]) {
                                ForEach(dayGroups) { day in
                                    SwiftUI.Section {
                                        ForEach(day.visibleRows) { row in
                                            historyDisplayRow(row)
                                            if row.id != day.visibleRows.last?.id {
                                                Divider().frame(height: 1)
                                                    .background(NativeLayoutMarker("sync-history-row-divider-" + row.id))
                                                    .padding(.leading, rowInset + 32 + rowSpacing).padding(.trailing, rowInset)
                                                    .allowsHitTesting(false).accessibilityHidden(true)
                                            }
                                        }
                                        if dayIsExpanded(day.id), day.rows.count > day.visibleRows.count {
                                            showMore(day)
                                        }
                                    } header: { dayHeading(day) }
                                }
                                // Reach real content after paging or reopening,
                                // without chasing the lazy stack's height estimate.
                                Color.clear.frame(height: 1).id("sync-history-results-end")
                            }
                            .background(KeyboardScrollEndAnchor(homeAction: {
                                proxy.scrollTo("sync-history-results-start", anchor: .top)
                            }) {
                                proxy.scrollTo("sync-history-results-end", anchor: .bottom)
                            }.frame(width: 1, height: 1).allowsHitTesting(false))
                            .padding(.horizontal, 8).padding(.vertical, 10)
                            .id("sync-history-results-start")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(panelSurface)
            Divider()
            footer
        }
        .frame(maxWidth: .infinity).frame(height: max(1, maximumHeight))
        .background(panelSurface)
        .background(NativeLayoutMarker("sync-history-panel-layout"))
        .environment(\.elephantoKeyboardRegion, "content")
        .environment(\.elephantoControlSoundOnActivation, true)
        .environment(\.elephantoKeyboardLabel, nil)
        .background(KeyboardNavigationIntentMonitor(onTab: { _, _, _ in }, tabFocusOrigin: { (false, false) },
            onEscape: dismiss, shouldReleaseKeyboardFocus: { true }, activateSidebarOnReturn: { false },
            shouldActivateOnReturn: { true }, handlesTransientWindow: true))
        .onExitCommand(perform: dismiss)
        .task(id: NotificationRefreshKey(request: notificationRequest, refreshID: refreshID)) { await refreshHistory() }
        .onDisappear { pendingHeaderAction = nil }
        .accessibilityIdentifier("SyncHistoryPopup")
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 18, weight: .medium))
                .elephantoIconEntrance().elephantoIconHoverFeedback()
                .elephantoIconTile(tint: .teal, size: 36)
                .background(NativeLayoutMarker("sync-history-header-icon"))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Notifications").font(.system(size: 17, weight: .semibold))
                Text("Sync activity and backup alerts")
                    .font(.system(size: 12)).foregroundStyle(ElephantoSecondaryText()).lineLimit(2)
            }
            Spacer(minLength: 8)
            KeyboardButton { requestHeaderAction(.refresh) } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .medium))
                    .frame(width: 28, height: 28)
                    .elephantoBalancedGlass(tint: headerPalette.fill, radius: 7, surface: .control)
                    .background(headerPalette.fill.opacity(colorScheme == .dark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(RoundedRectangle(cornerRadius: 7))
            .elephantoClickableShape(cornerRadius: 7)
            }
            .buttonStyle(.plain).foregroundStyle(accentTheme == .lime ? AnyShapeStyle(headerPalette.ink) : AnyShapeStyle(ElephantoSecondaryText()))
            .elephantoKeyboardFocusable().keyboardControlLabel("Refresh Sync History")
            .disabled(dismissingAll).quickHelp("Read the latest recorded activity.")
            KeyboardButton(action: dismiss) {
                Image(systemName: "xmark").font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
                    .elephantoBalancedGlass(tint: headerPalette.fill, radius: 7, surface: .control)
                    .background(headerPalette.fill.opacity(colorScheme == .dark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(RoundedRectangle(cornerRadius: 7))
            .elephantoClickableShape(cornerRadius: 7)
            }
            .buttonStyle(.plain).foregroundStyle(accentTheme == .lime ? AnyShapeStyle(headerPalette.ink) : AnyShapeStyle(ElephantoSecondaryText()))
            .elephantoKeyboardFocusable().keyboardControlLabel("Close Sync History")
            .quickHelp("Close Notifications")
        }.padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 12)
            .elephantoBalancedGlass(tint: headerPalette.fill, surface: .band)
            .background(panelSurface)
    }

    private var sections: some View {
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                sectionButton(.activity, title: "Sync activity", count: snapshot.notificationUnreadActivity.count, recordedCount: activity.count, tint: .teal)
                sectionButton(.errors, title: "Errors & warnings", count: snapshot.notificationUnreadErrors.count, recordedCount: errorRows.count, tint: .orange)
            }
            .backgroundPreferenceValue(SyncHistorySectionFrames.self) { frames in
                GeometryReader { geometry in
                    let errors = section == .errors
                    if let anchor = frames[errors] {
                        let palette = HistoryInteractionPalette(theme: accentTheme, scheme: colorScheme,
                                                               legacy: errors ? .orange : .teal)
                        SyncHistorySectionHighlight(frame: geometry[anchor], errors: errors,
                            tint: palette.fill.opacity(colorScheme == .dark ? 0.20 : 0.12))
                    }
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
            .padding(4)
            .elephantoBalancedGlass(radius: 12)
            .background(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.055), lineWidth: 1))
            Spacer(minLength: 0)
            KeyboardButton { requestHeaderAction(.dismissAll(section)) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "xmark.circle").elephantoIconHoverFeedback().accessibilityHidden(true)
                    Text("Dismiss All")
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(canDismissAll ? dismissalTint : Color.secondary)
                .padding(.horizontal, 10).frame(height: 28)
                .elephantoBalancedGlass(tint: dismissalPalette.fill, radius: 14, surface: .badge)
                .background(dismissalPalette.fill.opacity(canDismissAll ? (colorScheme == .dark ? 0.14 : 0.08) : 0.035), in: Capsule())
                .overlay(Capsule().strokeBorder(dismissalPalette.border.opacity(canDismissAll ? 0.24 : 0.08), lineWidth: 1).allowsHitTesting(false))
                .elephantoClickableShape(cornerRadius: 14)
                .modifier(ElephantoNativeCompactHoverGlow(
                    tint: dismissalPalette.border, radius: 14, marker: "sync-history-dismiss-all-glow"))
            }
                .customHoverHighlight()
                .buttonStyle(.plain).elephantoKeyboardFocusable()
                .keyboardControlLabel("Dismiss all \(sectionTitle) entries")
                .accessibilityIdentifier("SyncHistoryDismissAll")
                .accessibilityValue(dismissingAll ? "Dismissing entries" : "\(sectionIDs.count) entries")
                .quickHelp("Hide all \(sectionTitle) entries across every page of this tab only. Recorded history and backups are kept.")
                .disabled(!canDismissAll)
                .background(NativeLayoutMarker("sync-history-dismiss-all-layout"))
        }.padding(.horizontal, 16).padding(.bottom, 12)
    }

    private var dismissalPalette: HistoryInteractionPalette {
        .init(theme: accentTheme, scheme: colorScheme,
              legacy: colorScheme == .dark ? Color(red: 0.46, green: 0.85, blue: 0.78)
                : Color(red: 0.03, green: 0.44, blue: 0.40))
    }
    private var dismissalTint: Color { dismissalPalette.ink }

    private func sectionButton(_ value: Section, title: String, count: Int, recordedCount: Int, tint: Color) -> some View {
        let palette = HistoryInteractionPalette(theme: accentTheme, scheme: colorScheme, legacy: tint)
        return KeyboardButton { selectSection(value) } label: {
            HStack(spacing: 7) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text("\(count)").elephantoOdometer(Double(count))
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(section == value ? tint.opacity(0.14) : Color.primary.opacity(0.05), in: Capsule())
            }
            .foregroundStyle(section == value && accentTheme == .lime ? palette.ink : Color.primary)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .elephantoBalancedGlass(tint: palette.fill, radius: 9, surface: .control)
            .modifier(ElephantoNativeCompactHoverGlow(
                tint: section == value ? accentTheme.filledHoverBorder(for: colorScheme) : palette.border,
                radius: 9, marker: value == .activity ? "sync-history-activity-glow" : "sync-history-errors-glow"))
            // Plain buttons otherwise leave gaps between text, badge and padding.
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .customHoverHighlight()
        .onHorizontalMove { direction in
            selectSection(direction > 0 ? .errors : .activity)
        }
        .buttonStyle(.plain).elephantoKeyboardFocusable()
        .elephantoClickableShape(cornerRadius: 9)
        .keyboardControlLabel(value == .activity ? "Show sync activity" : "Show Sync History errors")
        .accessibilityValue((section == value ? "Selected, " : "") + "\(count) unread, \(recordedCount) recorded entries")
        .anchorPreference(key: SyncHistorySectionFrames.self, value: .bounds) { [value == .errors: $0] }
        .background(NativeLayoutMarker(value == .errors ? "sync-history-section-errors" : "sync-history-section-activity").allowsHitTesting(false))
        .quickHelp("\(count) unread notifications. \(recordedCount) loaded entries remain available. Activate an entry’s left status icon to mark only that entry read. Opening, refreshing and browsing leave unread notifications unchanged.")
    }

    private func selectSection(_ value: Section) {
        guard section != value else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        // Publish one immediate update instead of clearing paging in onChange
        // after SwiftUI has already rendered the new section once.
        withTransaction(transaction) {
            visibleCounts = [:]; expandedRepeats = []; repeatLimits = [:]
            section = value
        }
    }

    private var historyNeedsAttention: Bool {
        presentationIssue != nil || snapshot.policyIssue != nil || snapshot.unreadableFiles > 0
    }

    private var emptyState: some View {
        let tint: Color = historyNeedsAttention ? .orange : section == .errors ? .green : .teal
        return VStack(spacing: 18) {
            Image(systemName: historyNeedsAttention ? "exclamationmark.triangle" : section == .errors ? "checkmark.shield" : "clock.arrow.circlepath")
                .font(.system(size: 29, weight: .medium)).foregroundStyle(tint)
                .frame(width: 72, height: 72)
                .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 22))
                .overlay(RoundedRectangle(cornerRadius: 22).stroke(tint.opacity(0.28), lineWidth: 1))
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(historyNeedsAttention ? "History needs attention" : section == .errors ? "No errors or warnings to show" : "No sync activity to show")
                    .font(.system(size: 20, weight: .bold)).foregroundStyle(.primary)
                Text(historyNeedsAttention ? "Some history could not be read. Review the details below; recorded history and backups were kept."
                    : section == .activity && !errors.isEmpty ? "Review Errors & warnings for backup issues. Recorded file changes and created archives appear here."
                    : section == .errors ? "Backup errors, unavailable folders and archive warnings appear here. Dismissed entries stay in recorded history."
                    : "Recorded file changes and created archives appear here. Routine checks with no changes are hidden.")
                    .font(.system(size: 12)).foregroundStyle(ElephantoSecondaryText())
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: 420)
        .background(NativeLayoutMarker("sync-history-empty-state-layout"))
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NativeLayoutMarker("sync-history-empty-region-layout"))
    }

    private func statusColor(_ status: SyncHistoryStatus) -> Color {
        switch status { case .failed: .orange; case .succeeded: .green; case .deleted: .purple; case .skipped: .blue }
    }

    private let sizeColumnWidth: CGFloat = 104
    private let dismissWidth: CGFloat = 24
    private let rowSpacing: CGFloat = 8
    private let rowInset: CGFloat = 12

    private struct DayGroup: Identifiable {
        let id: Date
        let records: [SyncHistoryRecord]
        let rows: [SyncHistoryDisplayRow]
        let visibleRows: [SyncHistoryDisplayRow]
        let summary: PreparedDay
    }

    private func dayIsExpanded(_ date: Date) -> Bool {
        (section == .activity ? activityDayExpansion : errorDayExpansion).isExpanded(date)
    }

    private func resetDayExpansionForCalendarChange() {
        let day = Calendar.current.startOfDay(for: Date())
        let key = Prepared.currentCalendarKey
        guard day != expansionDay || key != expansionCalendarKey else { return }
        expansionDay = day; expansionCalendarKey = key
        activityDayExpansion.reset(); errorDayExpansion.reset()
        visibleCounts = [:]; expandedRepeats = []; repeatLimits = [:]
    }

    private var dayGroups: [DayGroup] {
        preparedDays.map { day in
            DayGroup(id: day.id, records: day.records, rows: day.rows,
                visibleRows: !dayIsExpanded(day.id) ? [] : Array(day.rows.prefix(visibleCounts[day.id] ?? 30)), summary: day)
        }
    }

    private func dayHeading(_ day: DayGroup) -> some View {
        let summary = day.summary
        return KeyboardButton {
            if section == .activity { activityDayExpansion.toggle(day.id) }
            else { errorDayExpansion.toggle(day.id) }
        } label: {
            SyncHistoryDateHeader(date: day.id, fileCount: summary.fileCount,
            eventCount: day.records.count - summary.fileCount, sizeLabel: summary.sizeLabel,
            summaryMarker: AnyView(NativeLayoutMarker(day.id == preparedDays.first?.id
                ? "sync-history-size-column-heading" : "sync-history-day-summary-" + String(day.id.timeIntervalSince1970))),
            isExpanded: dayIsExpanded(day.id),
            eventSummary: section == .errors ? "\(day.rows.count) issue\(day.rows.count == 1 ? "" : "s") · \(summary.runCount) attempt\(summary.runCount == 1 ? "" : "s")" : nil,
            highlightsOnHover: true, usesNativeButtonHover: true)
        }.customHoverHighlight().buttonStyle(.plain).elephantoKeyboardFocusable()
            .keyboardControlLabel((!dayIsExpanded(day.id) ? "Expand" : "Collapse") + " Sync History for "
                + day.id.formatted(.dateTime.month(.wide).day().year()))
            .accessibilityValue(([!dayIsExpanded(day.id) ? "Collapsed" : "Expanded",
                summary.fileCount > 0 ? "\(summary.fileCount) file\(summary.fileCount == 1 ? "" : "s")" : nil,
                day.records.count > summary.fileCount ? "\(day.records.count - summary.fileCount) events" : nil,
                summary.sizeLabel] as [String?]).compactMap { $0 }.joined(separator: ", "))
            .background(panelSurface)
            .background(ElephantoRowSwipeExclusion())
    }

    private func showMore(_ day: DayGroup) -> some View {
        let remaining = day.rows.count - day.visibleRows.count
        return KeyboardButton { visibleCounts[day.id] = (visibleCounts[day.id] ?? 30) + 30 } label: {
            HStack {
                Image(systemName: "chevron.down.circle.fill")
                Text("Show \(min(30, remaining)) more").fontWeight(.semibold)
                Spacer()
                Text("\(day.visibleRows.count) of \(day.rows.count)").monospacedDigit()
                    .elephantoOdometer(Double(day.visibleRows.count))
            }.font(.system(size: 11)).padding(.horizontal, 12).padding(.vertical, 10)
                .elephantoBalancedGlass(tint: morePalette.fill, radius: 9, surface: .control)
                .background(morePalette.fill.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(morePalette.border.opacity(0.16)))
        }.buttonStyle(.plain).foregroundStyle(ElephantoReadableTint(morePalette.ink)).elephantoKeyboardFocusable()
            .keyboardControlLabel("Show more Sync History " + (section == .activity ? "activity" : "errors"))
            .accessibilityValue("\(remaining) remaining for " + day.id.formatted(date: .abbreviated, time: .omitted))
    }

    private func historyDisplayRow(_ row: SyncHistoryDisplayRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            historyRow(row.record, dismissalRecords: row.records)
            if row.records.count > 1 {
                KeyboardButton {
                    if !expandedRepeats.insert(row.id).inserted { expandedRepeats.remove(row.id) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expandedRepeats.contains(row.id) ? "chevron.up" : "chevron.down")
                        Text("\(row.records.count) attempts").fontWeight(.semibold)
                        Text("· " + (row.records.last ?? row.record).date.formatted(date: .omitted, time: .shortened)
                             + " – " + row.record.date.formatted(date: .omitted, time: .shortened))
                    }.font(.system(size: 11)).padding(.horizontal, 10).padding(.vertical, 7)
                        .background(Color.orange.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                }.elephantoPlainGlassButton(radius: 16).elephantoKeyboardFocusable()
                    .elephantoClickableShape(cornerRadius: .infinity)
                    .keyboardControlLabel((expandedRepeats.contains(row.id) ? "Hide" : "Show") + " repeated Sync History attempts " + row.id)
                    .accessibilityValue("\(row.records.count) attempts, " + (expandedRepeats.contains(row.id) ? "Expanded" : "Collapsed"))
                    .padding(.leading, 52).padding(.bottom, 6)
                if expandedRepeats.contains(row.id) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Recorded attempts").font(.system(size: 11, weight: .semibold))
                        ForEach(Array(row.records.prefix(repeatLimits[row.id] ?? 10))) { record in
                            HStack(alignment: .top, spacing: 8) {
                                notificationReadIcon(record, tint: statusColor(record.status), repeatedAttempt: true)
                                VStack(alignment: .leading, spacing: 3) {
                                Text(record.date.formatted(date: .abbreviated, time: .standard)).fontWeight(.medium)
                                if record.status == .failed {
                                    Text(ElephantoHistoryPresentation.failureDetail(record.detail, destination: record.destination))
                                        .textSelection(.enabled)
                                    Text("Technical details").fontWeight(.medium).padding(.top, 4)
                                }
                                Text(record.detail).textSelection(.enabled)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.font(.system(size: 10)).frame(maxWidth: .infinity, alignment: .leading)
                            Divider()
                        }
                        if row.records.count > (repeatLimits[row.id] ?? 10) {
                            HistoryMoreAttemptsButton(shown: repeatLimits[row.id] ?? 10, total: row.records.count,
                                controlLabel: "Show more Sync History attempts " + row.id) {
                                repeatLimits[row.id] = (repeatLimits[row.id] ?? 10) + 10
                            }
                        }
                    }.padding(12).background(Color.orange.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
                        .padding(.leading, 52).padding(.trailing, 12)
                }
            }
        }
    }

    private func modeColor(_ mode: SyncHistoryMode) -> Color {
        switch mode { case .live: .teal; case .snapshot: .purple; case .archive: .orange; case .unknown: .secondary }
    }

    private func compactArchiveVerification(_ record: SyncHistoryRecord) -> String? {
        guard record.mode == .archive, record.status == .succeeded,
              record.filePath?.isEmpty == false, record.detail == "Verified archive file" else { return nil }
        return record.detail
    }

    private func historySize(_ record: SyncHistoryRecord) -> some View {
        let size = record.sizeSummary
        let verification = compactArchiveVerification(record)
        return VStack(alignment: .trailing, spacing: 2) {
            Group {
                if record.controlAction != nil || record.isVerifiedUnchangedArchive || record.isFolderNotice {
                    Text("—").font(.system(size: 11)).foregroundStyle(ElephantoSecondaryText())
                } else if size.bytes != nil {
                    Text(size.label).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                } else {
                    Text(size.label).font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ElephantoSecondaryText())
                }
            }
            .monospacedDigit().fixedSize(horizontal: false, vertical: true)
            .frame(width: sizeColumnWidth, alignment: .trailing)
            .accessibilityElement(children: .ignore).accessibilityLabel(record.controlAction == nil && !record.isVerifiedUnchangedArchive && !record.isFolderNotice ? size.label : "Size not applicable")
            .accessibilityIdentifier("SyncHistorySize-" + record.id)
            .background(NativeLayoutMarker("sync-history-size-" + record.id))
            if let context = verification ?? size.context ?? (record.isRunSummary && record.controlAction == nil && !record.isVerifiedUnchangedArchive && !record.isFolderNotice ? "Run summary" : nil) {
                Text(context)
                    .font(.system(size: 9, weight: .medium)).foregroundStyle(ElephantoSecondaryText())
                    .multilineTextAlignment(.trailing).lineLimit(verification == nil ? 2 : 1)
            }
        }
        .frame(width: sizeColumnWidth, alignment: .trailing)
    }

    @ViewBuilder private func historySubject(_ record: SyncHistoryRecord) -> some View {
        if let url = record.fileURL {
            FinderFolderLink(path: url.path, title: "synced file", tint: .purple,
                displayText: record.subject, accessibilityLabelOverride: "Reveal synced file " + record.subject,
                font: .system(size: 13, weight: .semibold), normalColor: .primary,
                usesBreadcrumbs: false, open: { openPath(url) })
        } else {
            Text(record.subject).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled).quickHelp(record.subject)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func historyDestination(_ record: SyncHistoryRecord) -> some View {
        if let url = record.destinationURL {
            let role = snapshot.destinationRoles[record.id]
            let color = role == "Primary" ? ElephantoDestinationColor.primaryRole(for: colorScheme)
                : role == "Secondary" ? ElephantoDestinationColor.secondary(for: colorScheme) : Color.accentColor
            HStack(spacing: 5) {
                if let role { Text(role + " Elephanto").foregroundStyle(color).font(.system(size: 11, weight: .semibold)) }
                Image(systemName: "folder").font(.system(size: 10)).foregroundStyle(color).accessibilityHidden(true)
                FinderFolderLink(path: url.path, title: "destination", tint: color,
                    displayText: url.deletingLastPathComponent().lastPathComponent + " / " + url.lastPathComponent,
                    accessibilityLabelOverride: "Open destination " + record.destination,
                    font: .system(size: 11), open: { openPath(url) })
            }
        } else if !record.destination.isEmpty {
            Text(record.destination).font(.system(size: 11))
                .foregroundStyle(ElephantoSecondaryText()).lineLimit(1).truncationMode(.middle)
                .quickHelp(record.destination)
        }
    }

    private func activityReference(for record: SyncHistoryRecord) -> SyncHistoryActivityNavigation.Reference? {
        guard let origin = snapshot.recordOrigins[record.id], !origin.isEmpty else { return nil }
        return .init(recordID: record.id, journalPath: origin, destination: record.destination)
    }
    private func openActivityTimeline(_ record: SyncHistoryRecord) {
        guard let onOpenActivity, snapshot.records.contains(record),
              let reference = activityReference(for: record),
              SyncHistoryActivityNavigation.target(for: reference, plans: activityPlans) != nil else { return }
        _ = onOpenActivity(reference)
    }

    /// The status icon is the sole read action. Its meaning and visual status
    /// stay separate from read state, navigation, Finder links and dismissal.
    private func notificationReadIcon(_ record: SyncHistoryRecord, tint: Color,
                                      repeatedAttempt: Bool = false) -> some View {
        let status = record.controlAction?.title ?? record.notificationStatusTitle
        return KeyboardButton { activateEntry(record) } label: {
            Image(systemName: record.controlAction?.icon ?? record.notificationIcon)
                .font(.system(size: 14, weight: .semibold))
                .elephantoIconEntrance().elephantoIconHoverFeedback()
                .elephantoIconTile(tint: tint, size: 32)
                .overlay(alignment: .topTrailing) {
                    if !presentation.isRead(record) {
                        Circle().fill(Color.blue).frame(width: 7, height: 7).accessibilityHidden(true)
                    }
                }
        }.buttonStyle(.plain).elephantoKeyboardFocusable()
            .keyboardControlLabel((repeatedAttempt ? "Mark recorded attempt as read: " : "Mark notification as read: ") + record.subject)
            .accessibilityIdentifier((repeatedAttempt ? "RecordedAttemptReadIcon-" : "NotificationReadIcon-") + record.id)
            .background(NativeLayoutMarker((repeatedAttempt ? "recorded-attempt-read-icon-" : "notification-read-icon-") + record.id))
            .accessibilityValue(status + ", " + (presentation.isRead(record) ? "Read" : "Unread"))
            .quickHelp(status + ". " + (presentation.isRead(record)
                ? "This notification is already read." : "Mark only this notification as read."))
            .disabled(loading || presentationIssue != nil || dismissalBusy || readingRecordIDs.contains(record.id))
    }

    private func historyRow(_ record: SyncHistoryRecord, dismissalRecords: [SyncHistoryRecord]? = nil) -> some View {
        let tint: Color = switch record.controlAction {
        case .paused, .schedulePaused, .archiveOnHold, .skipScheduled: .orange
        case .scheduleStopped: .red
        case .archiveRetrying, .archiveStartedLate, .archiveResumed: .teal
        default: record.notificationNeedsAttention ? .orange : record.isVerifiedUnchangedArchive ? .green : statusColor(record.status)
        }
        let target = activityReference(for: record).flatMap { SyncHistoryActivityNavigation.target(for: $0, plans: activityPlans) }
        return ElephantoRowSwipeAction(id: "notification:" + record.id, actions: [
            .init(id: "timeline", title: "Open Activity Timeline", symbol: "list.bullet.rectangle.portrait.fill",
                enabled: onOpenActivity != nil && target != nil,
                help: target != nil ? "Open this Elephanto’s Activity Timeline on History."
                    : "This activity no longer matches one saved Elephanto and destination.",
                accessibilityLabel: "Open Activity Timeline for " + record.planName,
                action: { openActivityTimeline(record) }),
            .init(id: "primary", title: "Dismiss notification", symbol: "xmark",
                action: { dismissEntries(dismissalRecords ?? [record]) })
        ], enabled: !loading && presentationIssue == nil && !dismissalBusy,
            surface: panelSurface, allowsFullSwipe: true, fullSwipeActionID: "primary") {
        HStack(alignment: .center, spacing: rowSpacing) {
            notificationReadIcon(record, tint: tint)
            VStack(alignment: .leading, spacing: 3) {
                historySubject(record)
                HStack(spacing: 5) {
                    if record.controlAction == nil {
                    Text(record.notificationStatusTitle)
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.primary)
                        .padding(.horizontal, 5).padding(.vertical, 2).background(tint.opacity(0.10), in: Capsule())
                        .fixedSize()
                    Text("·").accessibilityHidden(true)
                    }
                    HStack(spacing: 4) {
                        if record.controlAction == nil {
                            Image(systemName: record.mode.icon).foregroundStyle(modeColor(record.mode))
                                .background(NativeLayoutMarker("sync-history-metadata-mode-" + record.id))
                                .accessibilityHidden(true)
                        }
                        Text(record.planName)
                    }
                    .font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                    .quickHelp(record.planName + " · " + (record.controlAction?.contextTitle ?? record.mode.title))
                    .accessibilityLabel(record.planName + ", " + (record.controlAction?.contextTitle ?? record.mode.title))
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    Text("·").accessibilityHidden(true)
                    Text(record.date.formatted(date: grouping == .date ? .omitted : .abbreviated, time: .shortened))
                        .font(.system(size: 11)).fixedSize()
                        .accessibilityLabel(record.date.formatted(date: .abbreviated, time: .shortened))
                }.foregroundStyle(ElephantoSecondaryText())
                if !record.detail.isEmpty && compactArchiveVerification(record) == nil {
                    let explanation = ElephantoHistoryPresentation.detail(
                        record.status == .failed
                            ? ElephantoHistoryPresentation.failureDetail(record.detail, destination: record.destination)
                            : record.notificationDetail,
                        title: record.status == .failed ? record.subject : "", destination: record.destination)
                    if !explanation.isEmpty {
                        // Blank paragraph separators would consume one of the preview's two lines.
                        let preview = explanation.split(whereSeparator: \.isNewline)
                            .filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n")
                        Text(preview).font(.system(size: 12)).foregroundStyle(ElephantoSecondaryText())
                            .lineLimit(2).textSelection(.enabled).quickHelp(explanation)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                historyDestination(record)
            }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            historySize(record)
            KeyboardButton { dismissEntries(dismissalRecords ?? [record]) } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ElephantoSecondaryText()).frame(width: dismissWidth, height: 28)
                    .contentShape(RoundedRectangle(cornerRadius: 7))
            .elephantoClickableShape(cornerRadius: 7)
            }
            .elephantoPlainGlassButton(radius: 7).elephantoKeyboardFocusable().keyboardControlLabel("Dismiss Sync History entry " + record.id)
            .quickHelp("Hide this entry from Sync History. Recorded history is retained.")
            .disabled(loading || presentationIssue != nil || dismissalBusy)
        }
        .padding(.horizontal, rowInset).padding(.vertical, 8)
        .background(NativeLayoutMarker("sync-history-row-" + record.id))
        .accessibilityElement(children: .contain).accessibilityIdentifier("SyncHistoryEntry-" + record.id)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if hasEarlier || hasCursor {
                HStack(spacing: 10) {
                    Text("Showing a page of retained \(section == .activity ? "activity" : "errors").")
                        .font(.system(size: 10)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if hasCursor {
                        KeyboardButton { changeNotificationPage(earlier: false) } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.up.to.line").elephantoIconHoverFeedback().accessibilityHidden(true)
                                Text("Newest")
                            }
                        }
                        .keyboardControlLabel("Show newest Sync History entries")
                        .quickHelp("Return this section to its newest retained entries.")
                    }
                    if hasEarlier {
                        KeyboardButton { changeNotificationPage(earlier: true) } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "clock.arrow.circlepath").elephantoIconHoverFeedback().accessibilityHidden(true)
                                Text("Earlier \(section == .activity ? "activity" : "errors")")
                            }
                        }
                        .keyboardControlLabel(section == .activity ? "Show earlier sync activity" : "Show earlier Sync History errors")
                        .quickHelp("Read the next page without changing retained history.")
                    }
                }
                .buttonStyle(NotificationPageButtonStyle())
                .disabled(loading || dismissalBusy)
                .background(NativeLayoutMarker("sync-history-page-controls"))
            }
            HStack(alignment: .center, spacing: 8) {
                ElephantoInfoIcon()
                    .font(.system(size: 12)).accessibilityHidden(true)
                    .overlay(NativeLayoutMarker("sync-history-footer-icon-layout").allowsHitTesting(false))
                Text("Sizes captured at sync time · Dismissing keeps history and backups.")
                    .font(.system(size: 11))
                    .fixedSize(horizontal: false, vertical: true)
                    .overlay(NativeLayoutMarker("sync-history-footer-copy-layout").allowsHitTesting(false))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Sizes are recorded at sync time. Not recorded means no historical size is available. Dismissing hides entries; recorded history and backups are kept.")
            .quickHelp("“Not recorded” means no historical size is available. Dismissing only hides entries here; recorded history and backups are kept.")
            if snapshot.omittedRecords > 0 { Text("Older entries may have expired or exceeded the retained history limit.") }
            if snapshot.policyIssue != nil || presentationIssue != nil || snapshot.unreadableFiles > 0 {
                let severity: ElephantoInlineNoticeSeverity = presentationIssue == nil ? .caution : .failure
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: severity.icon).foregroundStyle(severity.ink(for: colorScheme))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        if let policyIssue = snapshot.policyIssue { Text(policyIssue) }
                        if let presentationIssue { Text(presentationIssue) }
                        if snapshot.unreadableFiles > 0 {
                            Text("\(snapshot.unreadableFiles) history file(s) could not be read. Existing records were left untouched.")
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .elephantoInlineNoticeSurface(severity)
                .accessibilityIdentifier("sync-history-footer-notice")
            }
        }
        .font(.system(size: 10)).foregroundStyle(ElephantoSecondaryText())
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8)
        .elephantoBalancedGlass(surface: .badge)
        .background(raisedSurface.opacity(colorScheme == .dark ? 0.65 : 0.45))
        .background(NativeLayoutMarker("sync-history-footer-layout"))
    }

    private func activateEntry(_ record: SyncHistoryRecord) {
        guard !loading, presentationIssue == nil, !dismissalBusy,
              snapshot.records.contains(record), !presentation.isRead(record),
              readingRecordIDs.insert(record.id).inserted else { return }
        presentationMutationID = UUID()
        let data = notificationData, mutation = notificationData.beginMutation()
        let home = home, previousRead = readTask
        readTask = Task { @MainActor in
            // Preserve activation order even when two entries are clicked before
            // the first disk write returns. Older replies cannot overwrite newer reads.
            await previousRead?.value
            let result = await Task.detached(priority: .utility) { () -> (SyncHistoryPresentationStore.State?, String?) in
                do { return (try SyncHistoryPresentationStore.markSeen(records: [record], home: home), nil) }
                catch { return (nil, "This notification could not be marked read. " + error.localizedDescription) }
            }.value
            let badge = data.endReadMutation(mutation, record: record, saved: result.0)
            readingRecordIDs.remove(record.id)
            if let state = result.0 {
                if !presentation.isRead(record), state.isRead(record) {
                    removeUnreadEntry(record.id)
                }
                presentation = state
                if let badge { onUnreadChange?(badge) }
                onSeen?()
            }
            if let issue = result.1 { presentationIssue = issue }
            // Re-read full retained counts; no read acknowledgment is performed by refresh.
            presentationMutationID = UUID()
            refreshID = UUID()
        }
    }

    private func removeUnreadEntry(_ id: String) {
        if snapshot.notificationUnreadProof?.errors.remove(id) != nil {
            snapshot.notificationUnreadErrors.count -= 1
            snapshot.notificationUnreadErrors.hasErrors = snapshot.notificationUnreadErrors.count > 0
        } else if snapshot.notificationUnreadProof?.activity.remove(id) != nil {
            snapshot.notificationUnreadActivity.count -= 1
        }
    }

    private func refreshHistory() async {
        let observation = SyncHistoryJournalObservation(urls:
            SyncHistoryJournalObservation.journalURLs(directories: directories, home: home))
        defer { observation.cancel() }
        for await _ in observation.updates {
            guard !Task.isCancelled else { return }
            observation.rearm()
            resetDayExpansionForCalendarChange()
            let mutationID = presentationMutationID, request = notificationRequest
            if let result = await notificationData.refresh(request) {
                guard !Task.isCancelled else { return }
                let value = result.value, hidden = hiddenRecordIDs
                let previousSnapshot = snapshot, previousPresentation = presentation, previousPrepared = prepared
                let presentationResult = await Task.detached(priority: .utility) { () -> (Prepared?, Bool) in
                    let changed = value.snapshot != previousSnapshot || value.presentation != previousPresentation
                        || previousPrepared.calendarKey != Prepared.currentCalendarKey
                    var next = value.prepared
                    if let state = value.presentation,
                       !hidden.isEmpty || next?.calendarKey != Prepared.currentCalendarKey {
                        next = Prepared(snapshot: value.snapshot, presentation: state, hidden: hidden)
                    }
                    return (next, changed)
                }.value
                guard !Task.isCancelled else { return }
                if request == notificationRequest, notificationData.isCurrent(result),
                   mutationID == presentationMutationID, !dismissalBusy, readingRecordIDs.isEmpty {
                    // On a failed refresh the service supplies last-good data,
                    // while issue keeps the failure explicit and Dismiss disabled.
                    if presentationResult.1 { snapshot = value.snapshot }
                    if let state = value.presentation { presentation = state }
                    presentationIssue = result.issue
                    if presentationResult.1, let nextPrepared = presentationResult.0 { prepared = nextPrepared }
                    loading = false
                }
            }
        }
    }

    private func changeNotificationPage(earlier: Bool) {
        guard !loading, !dismissalBusy else { return }
        if section == .activity {
            activityBefore = earlier ? snapshot.notificationActivityCursor : nil
        } else {
            errorsBefore = earlier ? snapshot.notificationErrorCursor : nil
        }
        loading = true
        refreshID = UUID()
    }

    // An individual presentation-state write owns serialization, not the
    // header's visual state. Preserve the latest explicit header intent until
    // that write publishes its success or rollback, then revalidate it.
    private func requestHeaderAction(_ action: HeaderAction) {
        guard !dismissingAll else { return }
        if case .dismissAll(let target) = action, target != section || !canDismissAll { return }
        if !dismissingRecordIDs.isEmpty {
            pendingHeaderAction = action
            return
        }
        switch action {
        case .refresh: refreshID = UUID()
        case .dismissAll: dismissAllEntries()
        }
    }

    private func completePendingHeaderAction() {
        guard !dismissalBusy, let action = pendingHeaderAction else { return }
        pendingHeaderAction = nil
        requestHeaderAction(action)
    }

    private func dismissEntries(_ entries: [SyncHistoryRecord]) {
        guard !loading, presentationIssue == nil, !dismissalBusy else { return }
        let data = notificationData, mutation = notificationData.beginMutation()
        let ids = Set(entries.map(\.id))
        presentationMutationID = UUID()
        hiddenRecordIDs.formUnion(ids); dismissingRecordIDs.formUnion(ids)
        let home = home, snapshot = snapshot, previous = presentation, hidden = hiddenRecordIDs
        Task {
            let result = await Task.detached(priority: .utility) { () -> (SyncHistoryPresentationStore.State?, String?, Prepared) in
                do {
                    let state = try SyncHistoryPresentationStore.dismiss(recordIDs: ids, home: home, retaining: snapshot.records)
                    return (state, nil, Prepared(snapshot: snapshot, presentation: state, hidden: hidden))
                } catch {
                    return (nil, "This entry could not be dismissed. " + error.localizedDescription,
                        Prepared(snapshot: snapshot, presentation: previous, hidden: hidden.subtracting(ids)))
                }
            }.value
            let badge = data.endDismissMutation(mutation, recordIDs: ids, saved: result.0)
            dismissingRecordIDs.subtract(ids)
            prepared = result.2
            if let state = result.0 {
                for id in ids where state.isDismissed(recordID: id) {
                    self.snapshot.notificationMembership.errors.remove(id)
                    self.snapshot.notificationMembership.activity.remove(id)
                    removeUnreadEntry(id)
                }
                presentation = state
                if let badge { onUnreadChange?(badge) }
                refreshID = UUID()
                onSeen?()
            }
            if let issue = result.1 { hiddenRecordIDs.subtract(ids); presentationIssue = issue }
            completePendingHeaderAction()
        }
    }

    private func dismissAllEntries() {
        guard canDismissAll, !dismissalBusy else { return }
        let data = notificationData, mutation = notificationData.beginMutation()
        let target = section, ids = sectionIDs
        dismissingAll = true
        presentationMutationID = UUID()
        let home = home, snapshot = snapshot, hidden = hiddenRecordIDs, directories = directories
        let excludedJournals = Set(notificationContext.excludedJournalPaths)
        Task {
            let result = await Task.detached(priority: .utility) { () -> (SyncHistoryPresentationStore.State?, String?, Prepared?) in
                do {
                    let state = try SyncHistoryStore.dismissAllNotifications(in: directories, home: home, section: target,
                                                                          matching: ids, excludingJournalPaths: excludedJournals)
                    return (state, nil, Prepared(snapshot: snapshot, presentation: state, hidden: hidden))
                } catch { return (nil, "Entries could not be dismissed. Recorded history was kept. " + error.localizedDescription, nil) }
            }.value
            let badge = data.endDismissMutation(mutation, recordIDs: ids, saved: result.0)
            dismissingAll = false
            if let value = result.2 { prepared = value }
            if let state = result.0 {
                if let proof = self.snapshot.notificationUnreadProof {
                    for id in proof[target] where ids.contains(id) && state.isDismissed(recordID: id) {
                        removeUnreadEntry(id)
                    }
                }
                presentation = state
                if target == .activity { activityBefore = nil } else { errorsBefore = nil }
                if let badge { onUnreadChange?(badge) }
                refreshID = UUID(); onSeen?()
            }
            if let issue = result.1 { presentationIssue = issue }
        }
    }
}

/// A quiet date card separates activity days without adding keyboard stops.
struct SyncHistoryDateHeader: View {
    let date: Date
    let fileCount: Int
    let eventCount: Int
    let sizeLabel: String?
    var summaryMarker = AnyView(EmptyView())
    // The surrounding Timeline button owns expansion; this is a passive affordance.
    var isExpanded: Bool? = nil
    var eventSummary: String? = nil
    var highlightsOnHover = false
    // Notifications uses its existing native button tracking area.
    // History preserves its SwiftUI hover route and the same painted shape.
    var usesNativeButtonHover = false
    @Environment(\.elephantoControlHover) private var buttonHover
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.elephantoAccentTheme) private var accentTheme

    private var dark: Bool { colorScheme == .dark }
    private var blue: Color { dark ? Color(red: 0.46, green: 0.68, blue: 1) : Color(red: 0.16, green: 0.39, blue: 0.88) }
    private var calendarPalette: HistoryInteractionPalette {
        .init(theme: accentTheme, scheme: colorScheme, legacy: blue)
    }
    private var purple: Color { dark ? Color(red: 0.76, green: 0.65, blue: 1) : Color(red: 0.46, green: 0.32, blue: 0.77) }
    private var teal: Color { dark ? Color(red: 0.38, green: 0.85, blue: 0.79) : Color(red: 0.04, green: 0.44, blue: 0.42) }
    private var title: String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide))
    }
    private var fullDate: String { date.formatted(.dateTime.month(.wide).day().year()) }
    private var summary: String {
        var parts: [String] = []
        if fileCount > 0 { parts.append("\(fileCount) file\(fileCount == 1 ? "" : "s")") }
        if eventCount > 0 { parts.append(eventSummary ?? "\(eventCount) event\(eventCount == 1 ? "" : "s")") }
        if let sizeLabel { parts.append(sizeLabel) }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                dateIdentity
                Spacer(minLength: 10)
                metrics
                expansionAffordance
            }
            VStack(alignment: .leading, spacing: 9) {
                dateIdentity
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    metrics
                    expansionAffordance
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .elephantoBalancedGlass(tint: calendarPalette.fill, radius: 13, surface: .band)
        .background {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(dark ? Color(red: 0.09, green: 0.14, blue: 0.21) : .white)
                .overlay {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(LinearGradient(colors: [calendarPalette.fill.opacity(dark ? 0.13 : 0.06), purple.opacity(0.035), .clear],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(LinearGradient(colors: [calendarPalette.border.opacity(0.25), purple.opacity(0.12), teal.opacity(0.14)],
                    startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(calendarPalette.fill.opacity(highlightsOnHover && enabled
                    && (usesNativeButtonHover ? buttonHover?.hovered == true : hovered) ? (dark ? 0.10 : 0.075) : 0))
                .allowsHitTesting(false)
        }
        .onHover { if !usesNativeButtonHover { hovered = $0 } }
        .shadow(color: calendarPalette.fill.opacity(dark ? 0.05 : 0.06), radius: 4, y: 2)
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title + ", " + fullDate + ", " + summary)
    }

    @ViewBuilder private var expansionAffordance: some View {
        if let isExpanded {
            HStack(spacing: 5) {
                Text(isExpanded ? "Hide" : "Show")
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(calendarPalette.ink)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(calendarPalette.fill.opacity(dark ? 0.16 : 0.08), in: Capsule())
            .fixedSize()
            .elephantoRowAdornment()
        } else {
            Color.clear.frame(width: 24, height: 1)
        }
    }

    private var dateIdentity: some View {
        HStack(spacing: 10) {
            VStack(spacing: 0) {
                Text(date.formatted(.dateTime.month(.abbreviated)).uppercased())
                    .font(.system(size: 8, weight: .heavy)).tracking(0.6)
                    .foregroundStyle(calendarPalette.ink).padding(.top, 4)
                Text(date.formatted(.dateTime.day(.twoDigits)))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .monospacedDigit().foregroundStyle(calendarPalette.ink)
            }
            .frame(width: 39, height: 42)
            .background(LinearGradient(colors: [calendarPalette.fill.opacity(dark ? 0.20 : 0.12), purple.opacity(0.06)],
                startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(calendarPalette.border.opacity(0.18), lineWidth: 1))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
                Text(fullDate).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var metrics: some View {
        HStack(spacing: 5) {
            if fileCount > 0 {
                badge("\(fileCount) file\(fileCount == 1 ? "" : "s")", icon: "doc.on.doc", color: calendarPalette.ink,
                      fill: calendarPalette.fill, border: calendarPalette.border)
            }
            if eventCount > 0 { badge(eventSummary ?? "\(eventCount) event\(eventCount == 1 ? "" : "s")", icon: "clock.arrow.circlepath", color: purple) }
            if let sizeLabel { badge(sizeLabel, icon: "externaldrive", color: teal) }
        }
        .fixedSize(horizontal: true, vertical: false)
        .background(summaryMarker)
    }

    private func badge(_ title: String, icon: String, color: Color, fill: Color? = nil, border: Color? = nil) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9, weight: .semibold))
            Text(title).font(.system(size: 10, weight: .semibold)).monospacedDigit()
        }
        .foregroundStyle(color)
        .padding(.horizontal, 7).padding(.vertical, 6)
        .background((fill ?? color).opacity(dark ? 0.13 : 0.065), in: Capsule())
        .overlay(Capsule().strokeBorder((border ?? color).opacity(dark ? 0.16 : 0.09), lineWidth: 0.7))
    }
}

/// Shared, bounded disclosure for both History and Notifications.
struct HistoryMoreAttemptsButton: View {
    let shown: Int
    let total: Int
    let controlLabel: String
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var accentTheme
    private var palette: HistoryInteractionPalette { .init(theme: accentTheme, scheme: scheme, legacy: .blue) }
    var body: some View {
        KeyboardButton(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.down.circle.fill")
                Text("Show \(min(10, total - shown)) more attempt\(min(10, total - shown) == 1 ? "" : "s")").fontWeight(.semibold)
                Spacer(minLength: 12)
                Text("\(min(shown, total)) of \(total)").monospacedDigit()
                    .elephantoOdometer(Double(min(shown, total)))
            }.font(.system(size: 11)).padding(.horizontal, 12).padding(.vertical, 11)
                .frame(maxWidth: .infinity)
                .elephantoBalancedGlass(tint: palette.fill, radius: 9, surface: .control)
                .background(palette.fill.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(palette.border.opacity(0.16)))
        }.buttonStyle(.plain).foregroundStyle(ElephantoReadableTint(palette.ink))
            .elephantoKeyboardFocusable().keyboardControlLabel(controlLabel)
            .accessibilityValue("\(total - shown) attempts remaining")
    }
}

private struct NotificationPageButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var accentTheme
    private var legacyTint: Color {
        scheme == .dark ? Color(red: 0.54, green: 0.71, blue: 1)
            : Color(red: 0.14, green: 0.36, blue: 0.77)
    }
    private var palette: HistoryInteractionPalette { .init(theme: accentTheme, scheme: scheme, legacy: legacyTint) }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 8).frame(height: 24)
            .elephantoBalancedGlass(tint: palette.fill, radius: 6)
            .background(palette.fill.opacity(configuration.isPressed ? 0.22 : scheme == .dark ? 0.14 : 0.08),
                in: RoundedRectangle(cornerRadius: 6))
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .elephantoClickableShape(cornerRadius: 6)
    }
}

/// Shared by the root badge and its Notifications panel. A flight belongs to this
/// service, not to one view task: cancelling a waiter cannot spawn another blocked
/// flock reader. At most one underlying loader runs, including across namespaces.
@MainActor
final class SyncHistoryNotificationData: ObservableObject {
    struct Destination: Hashable, Sendable {
        let role: String
        let path: String
    }
    struct Plan: Hashable, Sendable {
        let id: String
        let source: String
        let journalPath: String
        let destinations: [Destination] // Primary/Secondary order is identity.
    }
    struct Namespace: Hashable, Sendable {
        let homePath: String
        let directoryPaths: [String] // Preserve the caller's order and aliases.
        let plans: [Plan] // Preserve plan IDs and ordering, even for reused paths.
        var excludedJournalPaths: [String] = [] // Hidden saved plans; part of cache/badge identity.
    }
    struct Request: Equatable, Sendable {
        let namespace: Namespace
        var limit = 20_000
        var activityBefore: SyncHistoryStore.NotificationCursor?
        var errorsBefore: SyncHistoryStore.NotificationCursor?
        var presentation = Presentation.capture(hourFormat: UserDefaults.standard.string(forKey: "hourFormat") ?? "24")
    }
    struct Presentation: Hashable, Sendable {
        let calendar: String
        let day: Date
        let timeZone: String
        let locale: String
        let hourFormat: String
        static func capture(hourFormat: String, now: Date = Date(), calendar: Calendar = .current,
                            locale: Locale = .current) -> Self {
            .init(calendar: String(describing: calendar.identifier), day: calendar.startOfDay(for: now),
                timeZone: calendar.timeZone.identifier, locale: locale.identifier, hourFormat: hourFormat)
        }
    }
    struct Value: Sendable {
        var snapshot: SyncHistoryStore.Snapshot
        var presentation: SyncHistoryPresentationStore.State?
        var issue: String?
        var prepared: SyncHistoryView.Prepared?
        var estimatedCacheCost = 0
        var estimatedUnreadProofCost = 0
        var completeUnreadProof = false
        var complete: Bool {
            issue == nil && presentation != nil && snapshot.policyIssue == nil
                && snapshot.notificationReadIssue == nil && snapshot.unreadableFiles == 0
        }
    }
    struct Result: Sendable {
        let request: Request
        let generation: UUID
        let value: Value
        let issue: String? // Includes current failure when value is last-good.
    }
    struct BadgePublication: Sendable {
        let namespace: Namespace
        let epoch: UUID
        let revision: UUID
        let activityCount: Int
        let errorCount: Int
        var count: Int { activityCount + errorCount }
        var hasErrors: Bool { errorCount > 0 }
    }
    private struct UnreadAggregate {
        let namespace: Namespace
        let proof: SyncHistoryStore.NotificationUnreadProof
        var acknowledged = Set<String>()
        var readActivity = 0
        var readErrors = 0
    }
    typealias Loader = @Sendable (Request) async -> Value
    private struct CacheEntry {
        let request: Request
        var value: Value
        var issue: String?
    }
    private struct Flight {
        let id: UUID
        let generation: UUID
        let request: Request
        let task: Task<Value, Never>
    }
    private let loader: Loader
    private let maximumPages: Int
    private var namespace: Namespace?
    private var generation = UUID()
    private var cache: [CacheEntry] = [] // LRU, MRU last; bounded count and cost.
    private var cacheCost = 0
    private let maximumCacheCost = 32 * 1024 * 1024
    private var flight: Flight?
    private var mutations = Set<UUID>()
    private var mutationNamespaces: [UUID: Namespace] = [:]
    private var unreadAggregate: UnreadAggregate?
    private var unreadAggregateCost = 0
    private var badgeRevision = UUID()

    init(maximumPages: Int = 8, loader: @escaping Loader = SyncHistoryNotificationData.read) {
        self.maximumPages = max(1, min(maximumPages, 8))
        self.loader = loader
    }

    /// Pure state access. The caller gets already prepared rows without a disk
    /// read or main-thread grouping pass. Never seed a different/invalidated key.
    func cached(_ request: Request) -> Result? {
        guard namespace == request.namespace, mutations.isEmpty,
              let index = cache.firstIndex(where: { $0.request == request }) else { return nil }
        let item = cache.remove(at: index)
        cache.append(item)
        return Result(request: request, generation: generation, value: item.value, issue: item.issue)
    }

    func isCurrent(_ result: Result) -> Bool {
        result.generation == generation && result.request.namespace == namespace && mutations.isEmpty
    }

    func isCurrentBadge(_ publication: BadgePublication) -> Bool {
        publication.namespace == namespace && publication.epoch == generation
            && publication.revision == badgeRevision && unreadAggregate != nil
    }

    /// A poll or explicit Refresh always requests fresh I/O; matching consumers
    /// join an existing flight. Neither action invalidates another consumer.
    func refresh(_ request: Request) async -> Result? {
        guard !Task.isCancelled else { return nil }
        select(request.namespace)
        while !Task.isCancelled {
            guard namespace == request.namespace, mutations.isEmpty else { return nil }
            if let existing = flight {
                let value = await existing.task.value
                finish(existing, value: value)
                guard !Task.isCancelled, namespace == request.namespace, mutations.isEmpty else { return nil }
                if existing.request == request, existing.generation == generation {
                    return result(for: request, value: value)
                }
                // An invalidated or other-page reader may be blocked in flock.
                // Drain it before starting this request; never cancel-and-fan-out.
                continue
            }
            let id = UUID(), epoch = generation, loader = loader
            let previous = cache.first(where: { $0.request == request })?.value
            let task = Task { await Self.prepare(await loader(request), previous: previous) }
            let current = Flight(id: id, generation: epoch, request: request, task: task)
            flight = current
            let value = await task.value
            finish(current, value: value)
            guard !Task.isCancelled, namespace == request.namespace, mutations.isEmpty else { return nil }
            guard epoch == generation else { continue }
            return result(for: request, value: value)
        }
        return nil
    }

    /// Call synchronously before dispatching every read/dismiss preference write.
    /// Tokens support overlapping exact-entry actions and are completed once.
    func beginMutation() -> UUID {
        let token = UUID()
        mutations.insert(token)
        mutationNamespaces[token] = namespace
        invalidate()
        return token
    }

    /// Call after success OR rollback, before requesting fresh counts. A load
    /// started during a write cannot survive the completion boundary.
    func endMutation(_ token: UUID) {
        guard mutations.remove(token) != nil else { return }
        mutationNamespaces.removeValue(forKey: token)
        invalidate()
    }

    /// Publish a successful exact read from the newest full retained proof, not
    /// a blind subtraction from an older panel or root total. Current arrivals
    /// survive; already-read, dismissed and expired IDs cannot subtract again.
    func endReadMutation(_ token: UUID, record: SyncHistoryRecord,
                         saved: SyncHistoryPresentationStore.State?) -> BadgePublication? {
        guard mutations.contains(token) else { return nil }
        let originalNamespace = mutationNamespaces[token]
        endMutation(token)
        guard originalNamespace == namespace, let saved, saved.isRead(record),
              var aggregate = unreadAggregate, aggregate.namespace == namespace else { return nil }
        guard aggregate.proof.errors.contains(record.id) || aggregate.proof.activity.contains(record.id) else {
            return nil // No current membership proof: preserve known counts.
        }
        acknowledge([record.id], in: &aggregate)
        return badgePublication(aggregate)
    }

    /// Successful dismissal uses the same retained membership as read activation.
    /// A bulk dismissal acknowledges only IDs actually covered by the saved receipt,
    /// preserving arrivals outside that receipt and any unknown unread membership.
    func endDismissMutation(_ token: UUID, recordIDs: Set<String>? = nil,
                            saved: SyncHistoryPresentationStore.State?) -> BadgePublication? {
        guard mutations.contains(token) else { return nil }
        let originalNamespace = mutationNamespaces[token]
        endMutation(token)
        guard originalNamespace == namespace, let saved,
              var aggregate = unreadAggregate, aggregate.namespace == namespace else { return nil }
        let candidates = recordIDs ?? aggregate.proof.activity.union(aggregate.proof.errors)
        let dismissed = candidates.filter { saved.isDismissed(recordID: $0) }
        acknowledge(dismissed, in: &aggregate)
        return badgePublication(aggregate)
    }

    private func acknowledge(_ ids: Set<String>, in aggregate: inout UnreadAggregate) {
        var changed = false
        for id in ids where !aggregate.acknowledged.contains(id) {
            if aggregate.proof.errors.contains(id) { aggregate.readErrors += 1 }
            else if aggregate.proof.activity.contains(id) { aggregate.readActivity += 1 }
            else { continue }
            aggregate.acknowledged.insert(id)
            changed = true
        }
        if changed {
            unreadAggregate = aggregate
            badgeRevision = UUID()
        }
    }

    private func badgePublication(_ aggregate: UnreadAggregate) -> BadgePublication {
        BadgePublication(namespace: aggregate.namespace, epoch: generation, revision: badgeRevision,
            activityCount: aggregate.proof.activity.count - aggregate.readActivity,
            errorCount: aggregate.proof.errors.count - aggregate.readErrors)
    }

    private func select(_ requested: Namespace) {
        guard namespace != requested else { return }
        namespace = requested
        unreadAggregate = nil
        unreadAggregateCost = 0
        badgeRevision = UUID()
        invalidate()
        // Do not clear active mutation tokens: a previous view's writes can
        // still be draining. They conservatively delay rather than leak state.
    }

    private func invalidate() {
        generation = UUID()
        cache.removeAll(keepingCapacity: true)
        cacheCost = 0
        // Keep flight until its underlying read returns, even after invalidation.
    }

    private func finish(_ completed: Flight, value: Value) {
        guard flight?.id == completed.id else { return }
        flight = nil
        guard completed.generation == generation, completed.request.namespace == namespace,
              mutations.isEmpty else { return }
        if value.complete {
            if let proof = value.snapshot.notificationUnreadProof,
               value.completeUnreadProof,
               value.estimatedUnreadProofCost <= maximumCacheCost {
                unreadAggregate = .init(namespace: completed.request.namespace, proof: proof)
                unreadAggregateCost = value.estimatedUnreadProofCost
            } else {
                unreadAggregate = nil
                unreadAggregateCost = 0
            }
            badgeRevision = UUID()
            if let index = cache.firstIndex(where: { $0.request == completed.request }) {
                cacheCost -= cost(cache.remove(at: index).value)
            }
            let bytes = cost(value)
            guard bytes + unreadAggregateCost <= maximumCacheCost else {
                while cacheCost + unreadAggregateCost > maximumCacheCost, !cache.isEmpty {
                    cacheCost -= cost(cache.removeFirst().value)
                }
                return
            }
            cache.append(.init(request: completed.request, value: value, issue: nil))
            cacheCost += bytes
            while cache.count > maximumPages || cacheCost + unreadAggregateCost > maximumCacheCost {
                cacheCost -= cost(cache.removeFirst().value)
            }
        } else {
            unreadAggregate = nil
            unreadAggregateCost = 0
            badgeRevision = UUID()
            if let index = cache.firstIndex(where: { $0.request == completed.request }) {
                cache[index].issue = failure(value)
            }
        }
    }

    private func result(for request: Request, value: Value) -> Result {
        if !value.complete, let good = cache.first(where: { $0.request == request }) {
            return Result(request: request, generation: generation, value: good.value, issue: failure(value))
        }
        return Result(request: request, generation: generation, value: value, issue: failure(value))
    }

    private func failure(_ value: Value) -> String? {
        if value.complete { return nil }
        return value.issue ?? value.snapshot.notificationReadIssue ?? value.snapshot.policyIssue
            ?? "Some notification history could not be read. Previous entries and unread counts were kept."
    }

    /// Conservative retained payload estimate. Prepared arrays share immutable
    /// strings/records via COW; charge extra indexes and containers explicitly.
    private func cost(_ value: Value) -> Int {
        value.estimatedCacheCost
    }

    nonisolated private static func estimatedCost(_ value: Value) -> Int {
        let records = value.snapshot.records.reduce(0) { total, record in
            total + 1024 + record.id.utf8.count + record.runID.utf8.count
                + record.planName.utf8.count + record.destination.utf8.count
                + (record.filePath?.utf8.count ?? 0) + record.detail.utf8.count
                + (record.globalControlIdentity?.utf8.count ?? 0)
                + (record.notificationAliasIDs ?? []).reduce(0) { $0 + $1.utf8.count + 128 }
        }
        let membership = value.snapshot.notificationMembership
        let retainedIDs = membership.activity.reduce(0) { $0 + $1.utf8.count + 128 }
            + membership.errors.reduce(0) { $0 + $1.utf8.count + 128 }
        return records + retainedIDs + value.snapshot.recordOrigins.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count + 128 }
            + value.snapshot.destinationRoles.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count + 128 }
            + value.snapshot.notificationErrorGroups.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count + 128 }
            + SyncHistoryPresentationStore.maximumBytes // Bound each presentation payload conservatively.
            + value.estimatedUnreadProofCost
    }

    nonisolated private static func prepare(_ original: Value, previous: Value?) async -> Value {
        guard original.complete else { return original }
        return await Task.detached(priority: .utility) {
            var value = original
            if let proof = value.snapshot.notificationUnreadProof {
                value.completeUnreadProof = proof.activity.count == value.snapshot.notificationUnreadActivity.count
                    && proof.errors.count == value.snapshot.notificationUnreadErrors.count
                    && proof.activity.isDisjoint(with: proof.errors)
                // Reserve both the immutable proof and worst-case acknowledgment
                // IDs in the ledger; charge it separately from cached payloads.
                value.estimatedUnreadProofCost = (proof.activity.reduce(0) { $0 + $1.utf8.count + 128 }
                    + proof.errors.reduce(0) { $0 + $1.utf8.count + 128 }) * 2
            }
            if let previous, previous.snapshot == value.snapshot, previous.presentation == value.presentation,
               previous.prepared?.calendarKey == SyncHistoryView.Prepared.currentCalendarKey {
                value.prepared = previous.prepared
            } else if let state = value.presentation {
                value.prepared = SyncHistoryView.Prepared(snapshot: value.snapshot, presentation: state, hidden: [])
            }
            value.estimatedCacheCost = estimatedCost(value)
            return value
        }.value
    }

    @Sendable nonisolated private static func read(_ request: Request) async -> Value {
        await Task.detached(priority: .utility) {
            let home = URL(fileURLWithPath: request.namespace.homePath, isDirectory: true)
            let directories = request.namespace.directoryPaths.map { URL(fileURLWithPath: $0, isDirectory: true) }
            let snapshot = SyncHistoryStore.loadNotifications(in: directories, home: home,
                limit: request.limit, activityBefore: request.activityBefore, errorsBefore: request.errorsBefore,
                excludingJournalPaths: Set(request.namespace.excludedJournalPaths))
            do {
                let state = try SyncHistoryPresentationStore.load(home: home)
                return Value(snapshot: snapshot, presentation: state, issue: nil, prepared: nil)
            } catch {
                return Value(snapshot: snapshot, presentation: nil,
                    issue: "Sync History display settings could not be read. Dismiss is unavailable. " + error.localizedDescription,
                    prepared: nil)
            }
        }.value
    }
}
