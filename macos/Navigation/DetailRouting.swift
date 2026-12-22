import SwiftUI
import AppKit
import Foundation

// Routes navigation destinations and renders responsive page headers.

/// The native scroller may take clip space or float above it. Reserve the
/// same outer lane in either case, without moving the sidebar or resizing cards.
struct ElephantoPageGeometry {
    let inset: CGFloat
    let extensionWidth: CGFloat
    let canvasWidth: CGFloat
    let documentWidth: CGFloat
    var contentWidth: CGFloat { max(0, canvasWidth - 2 * inset) }
    var trailingInset: CGFloat { max(0, inset + documentWidth - canvasWidth) }

    init(availableWidth: CGFloat, compact: Bool, scrollbarWidth: CGFloat = 0, limit: CGFloat = 1440) {
        let baseline = ElephantoWindowMetrics.originalWidth - ElephantoSidebarLayout.width
        inset = compact ? 20 : 34
        extensionWidth = min(ElephantoWindowMetrics.scrollbarLaneWidth,
                             max(0, availableWidth - baseline))
        canvasWidth = min(limit, max(0, availableWidth - extensionWidth))
        documentWidth = min(limit + extensionWidth, max(0, availableWidth - scrollbarWidth))
    }
}

/// Root controller notifications unrelated to storage must not rebuild a
/// retained Duplicates grid. The bindings belong to this same root for its
/// lifetime. SwiftUI still tracks tab, visibility and other environment changes.
private struct RetainedExplorerPage: View, Equatable {
    let cacheRoot: URL
    let projectPaths: [String]
    let session: StorageExplorerSession
    let dashboardRequest: Int
    let cleanupSavingsURL: URL
    let onboardingEligible: Bool
    let tab: Binding<StorageCacheTab>
    let hasStarted: Binding<Bool>

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session === rhs.session && lhs.cacheRoot == rhs.cacheRoot &&
            lhs.projectPaths == rhs.projectPaths && lhs.dashboardRequest == rhs.dashboardRequest &&
            lhs.cleanupSavingsURL == rhs.cleanupSavingsURL && lhs.onboardingEligible == rhs.onboardingEligible
    }

    var body: some View {
        StorageCachePage(cacheRoot: cacheRoot,
            projectRoots: projectPaths.map { URL(fileURLWithPath: $0, isDirectory: true) },
            tab: tab, session: session, dashboardCacheReviewRequestID: dashboardRequest,
            cleanupSavingsURL: cleanupSavingsURL, onboardingEligible: onboardingEligible,
            onWorkspaceStarted: { hasStarted.wrappedValue = true })
    }
}

private struct DetailScrollReset: Equatable {
    let page: RemindersSidebarItem
    let viewport: UUID
}

extension RemindersContentView {
    // MARK: Detail routing and header

    /// Stable Explorer identity: navigation hides its workspace rather than disposing it.
    func explorerDetail(compact: Bool, availableWidth: CGFloat) -> AnyView {
        let onboardingEligible = !hasCreatedElephantoPlan && !hasStartedExplorer
            && controller.installedSchedules.isEmpty
        let showsWelcome = onboardingEligible && !explorerSession.hasOpenedWorkspace
            && dashboardCacheReviewRequestID == 0
        let page = ElephantoPageGeometry(availableWidth: availableWidth, compact: compact,
                                         limit: showsWelcome ? 1180 : 1440)
        let extra = max(0, availableWidth - page.canvasWidth - page.extensionWidth)
        return AnyView(VStack(alignment: .leading, spacing: 12) {
                if selection == .storageCache { userProfilePlacement(compact: compact) }
                else { Color.clear.frame(height: compact ? 44 : 48) }
                StorageWorkspaceTitle()
                RetainedExplorerPage(cacheRoot: controller.personalCacheRoot,
                    projectPaths: controller.installedSchedules.map { $0.config.source },
                    session: explorerSession, dashboardRequest: dashboardCacheReviewRequestID,
                    cleanupSavingsURL: controller.cleanupSavingsURL, onboardingEligible: onboardingEligible,
                    tab: $storageCacheTab, hasStarted: $hasStartedExplorer)
                    .equatable()
                    .environment(\.openLargeFilesExclusionSettings, {
                        guard selection == .storageCache else { return }
                        largeFilesExclusionSettingsRequest = UUID()
                        selection = .preferences
                    })
                    .environment(\.storageFullDiskAccessGranted, controller.fullDiskAccessGranted ? true
                        : controller.fullDiskAccessDenied ? false : nil)
                    .task(id: selection == .storageCache) {
                        if selection == .storageCache { controller.refreshFullDiskAccessStatusInBackground(revalidate: true) }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        if selection == .storageCache { controller.refreshFullDiskAccessStatusInBackground(revalidate: true) }
                    }
            }
            .overlay(NativeLayoutMarker("detail-page-content-layout").allowsHitTesting(false))
            .padding(.horizontal, page.inset).padding(.top, detailTopInset).padding(.bottom, 16)
            .frame(maxWidth: page.canvasWidth, maxHeight: .infinity, alignment: .topLeading)
            .padding(.trailing, page.extensionWidth)
            .frame(maxWidth: .infinity, alignment: showsWelcome ? .top : .topLeading)
            .background(StorageWorkspaceBackground())
            .environment(\.storageWorkspacePageScrollInset,
                page.inset + page.extensionWidth + extra * (showsWelcome ? 0.5 : 1))
            .environment(\.elephantoDetailFocusChanged) { id, focused in
                if focused { focusedDetailControlID = id }
                else if focusedDetailControlID == id { focusedDetailControlID = nil }
            })
    }

    /// Routes the selected sidebar destination to its corresponding detail groups.
    func detail(compact: Bool, availableWidth: CGFloat) -> AnyView {
        if selection == .storageCache { return explorerDetail(compact: compact, availableWidth: availableWidth) }
        let page = ElephantoPageGeometry(availableWidth: availableWidth, compact: compact,
                                         scrollbarWidth: detailScrollbarWidth)
        return AnyView(ScrollViewReader { scrollProxy in
            ElephantoPageScrollView(extensionWidth: page.extensionWidth, changed: { gutter in
                if detailScrollbarWidth != gutter { detailScrollbarWidth = gutter }
            }) {
                VStack(alignment: .leading, spacing: ElephantoPageLayout.sectionSpacing) {
                    userProfilePlacement(compact: compact)
                    if selection == .dashboard { dashboardHeading }
                    else if selection == .restore {
                        ElephantoPageHeading(title: "Elephanto Restore",
                            subtitle: "Find exactly what you want to bring back.")
                    } else { detailHeader }
                    // Settings owns a persistent state row. Inserting a second
                    // notice above it moves the very control being clicked.
                    if controller.backupAutomationIsBlocked, selection != .preferences { globalBackupPauseNotice }
                    if selection == .dashboard, let reason = controller.dashboardBackgroundServiceFailure {
                        dashboardBackgroundServiceNotice(reason)
                    }

                    if selection == .dashboard { dashboardSourceAccessNotices }
                    routedPageContent(compact: compact, width: page.contentWidth)
                }
                .overlay(NativeLayoutMarker("detail-page-content-layout").allowsHitTesting(false))
                .padding(.leading, page.inset)
                .padding(.trailing, page.trailingInset)
                .padding(.top, detailTopInset)
                .padding(.bottom, 26)
                // Constrain long status and action rows to the visible clip.
                .frame(minWidth: 0, maxWidth: page.documentWidth, alignment: .topLeading)
                .frame(width: page.documentWidth, alignment: .topLeading)
                // SwiftUI otherwise adds a regular legacy scroller to the fixed
                // document minimum and pushes the smaller scroller outwards.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
                .environment(\.elephantoNeutralDarkActions,
                    [.elephantoPlan, .history, .schedule, .restore, .preferences, .help].contains(selection))
                .id("detail-page-top")
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: DetailScrollOffsetPreferenceKey.self,
                            value: geometry.frame(in: .named("ElephantoDetailScroll")).minY
                        )
                    }
                }
            }
            .frame(width: availableWidth, alignment: .leading)
            .clipped()
            .task(id: historyTimelineRequest) {
                guard let request = historyTimelineRequest, selection == .history else { return }
                await Task.yield()
                guard !Task.isCancelled, historyTimelineRequest == request, selection == .history else { return }
                scrollProxy.scrollTo("history-activity-timeline", anchor: .top)
                historyTimelineRequest = nil
            }
            .task(id: largeFilesExclusionSettingsRequest) {
                guard let request = largeFilesExclusionSettingsRequest, selection == .preferences else { return }
                await Task.yield()
                guard !Task.isCancelled, largeFilesExclusionSettingsRequest == request,
                      selection == .preferences else { return }
                scrollProxy.scrollTo(ExplorerLargeFilePreferences.exclusionsSectionID, anchor: .center)
                largeFilesExclusionSettingsRequest = nil
            }
            .onChange(of: dashboardDestinationDetailsRequest) { _ in
                guard selection.isDashboard else { return }
                DispatchQueue.main.async {
                    scrollProxy.scrollTo("dashboard-destination-details", anchor: .top)
                }
            }
            .environment(\.elephantoScrollFocusedControl) { id in
                scrollProxy.scrollTo(id)
            }
            .environment(\.elephantoDetailFocusChanged) { id, focused in
                if focused {
                    focusedDetailControlID = id
                } else if focusedDetailControlID == id {
                    focusedDetailControlID = nil
                }
            }
            .coordinateSpace(name: "ElephantoDetailScroll")
            .overlayPreferenceValue(DetailScrollOffsetPreferenceKey.self) { offset in
                if offset < -1 {
                    LinearGradient(
                        colors: [canvasColor.opacity(0.94), canvasColor.opacity(0.80), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: detailTopInset + 18)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            // Reset for the destination itself rather than publishing a second
            // root state change after each click. Height reductions still reset.
            .onChange(of: DetailScrollReset(page: selection, viewport: detailScrollResetID)) { _ in
                guard selection != .preferences || largeFilesExclusionSettingsRequest == nil else { return }
                withAnimation(.none) {
                    scrollProxy.scrollTo(selection == .history && historyTimelineRequest != nil
                        ? "history-activity-timeline" : "detail-page-top", anchor: .top)
                }
            }
            .onAppear {
                guard selection.isDashboard, !isFirstLaunchFlowVisible else { return }
                // Wait for SwiftUI to finish replacing the onboarding view before
                // presenting the update result over Dashboard.
                DispatchQueue.main.async {
                    guard selection.isDashboard, !isFirstLaunchFlowVisible else { return }
                    NotificationCenter.default.post(name: .elephantoDashboardReadyForUpdate, object: nil)
                }
            }
            .onDisappear {
                NotificationCenter.default.post(name: .elephantoDashboardHiddenForUpdate, object: nil)
            }
            .onChange(of: selection) { page in
                if page != .preferences { largeFilesExclusionSettingsRequest = nil }
                if page.isDashboard {
                    DispatchQueue.main.async {
                        guard selection.isDashboard, !isFirstLaunchFlowVisible else { return }
                        NotificationCenter.default.post(name: .elephantoDashboardReadyForUpdate, object: nil)
                    }
                } else {
                    if page != .restore { restoreSearchRequest = nil }
                    NotificationCenter.default.post(name: .elephantoDashboardHiddenForUpdate, object: nil)
                }
            }
            .onChange(of: restoreBrowserModel.selectedPointID) { _ in
                guard selection == .restore, let archivePath = restoreSearchRequest?.archivePath,
                      restoreBrowserModel.currentPoint?.url.standardizedFileURL.path == URL(fileURLWithPath: archivePath).standardizedFileURL.path else { return }
                DispatchQueue.main.async {
                    scrollProxy.scrollTo("restore-points-navigation", anchor: .top)
                }
            }
            .onChange(of: cacheReviewRequestID) { _ in
                Task { @MainActor in
                    await Task.yield()
                    withAnimation(.easeOut(duration: 0.2)) {
                        scrollProxy.scrollTo("dashboard-cache-review", anchor: .top)
                    }
                }
            }
        })
    }

    // Erase each page at the routing boundary so Swift's native-window view
    // builder does not expand every page's underlying generic type.
    private func routedPageContent(compact: Bool, width: CGFloat) -> AnyView {
        if selection.isDashboard && controller.installedSchedules.isEmpty {
            return AnyView(elephantoWelcome)
        }
        let hiddenSavedContext = ElephantoPlanPresentationVisibility.requiresSavedPlanRecovery(
            savedIDs: controller.installedSchedules.map(\.id), selectedID: controller.selectedScheduleID,
            hiddenIDs: DashboardPlanVisibility.ids(dashboardHiddenPlanIDs), showHidden: dashboardShowHiddenElephantos,
            isNewDraft: selection == .elephantoPlan && controller.isNewElephantoPlan)
        let hiddenRestoreContext = selection == .restore && !restoreBrowserModel.isExternalArchive
            && restoreBrowserModel.selectedPlanID.map { !isPlanVisibleInPresentation(id: $0) } == true
        let planPage = [.elephantoPlan, .history, .schedule, .restore].contains(selection)
        let preservesExplicitNewDraft = selection == .elephantoPlan && controller.isNewElephantoPlan
        let preservesExternalArchive = selection == .restore && restoreBrowserModel.isExternalArchive
        if planPage, !preservesExplicitNewDraft, !preservesExternalArchive,
           hiddenSavedContext || hiddenRestoreContext {
            return AnyView(hiddenPlansRecoveryContent(width: width,
                allowsPlanSelection: !allSavedPlansAreHiddenInPresentation))
        }
        switch selection {
        case .dashboard:
            return AnyView(dashboardContent(width: width))
        case .storageCache: return AnyView(EmptyView())
        case .elephantoPlan:
            return AnyView(elephantoPlanContent.environment(\.elephantoDashboardDarkPanels, true))
        case .schedule: return AnyView(historyContent.environment(\.elephantoDashboardDarkPanels, true))
        case .history: return AnyView(historyContent.environment(\.elephantoDashboardDarkPanels, true))
        case .restore: return AnyView(restoreContent(compact: compact).environment(\.elephantoDashboardDarkPanels, true))
        case .help: return AnyView(helpAndSupportContent.environment(\.elephantoDashboardDarkPanels, true))
        case .preferences:
            return AnyView(VStack(alignment: .leading, spacing: ElephantoPageLayout.sectionSpacing) {
                preferencesGroup
                storageMapPreferencesGroup
                archivalSecurityPreferences
                advancedSettingsGroup
                permissionsGroup
            }.environment(\.elephantoDashboardDarkPanels, true))
        }
    }

    private var detailPageTitle: String {
        switch selection {
        case .schedule: return "Elephanto History"
        case .history: return "Elephanto History"
        case .restore: return "Elephanto Restore"
        default: return selection.title
        }
    }

    private var detailPageSubtitle: String? {
        switch selection {
        case .elephantoPlan: return "Choose folders and configure your backup plan."
        case .schedule: return "Review your Elephanto plans, schedules and activity."
        case .history: return "Review backup activity and archive history."
        case .preferences: return "Customize Elephanto to suit your Mac."
        default: return nil
        }
    }

    var detailHeader: some View {
        // Keep page titles and their actions in one visual row at every supported
        // window width. The compact variant shortens labels without hiding actions.
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                regularDetailHeader
                compactDetailHeader
            }
            if let subtitle = detailPageSubtitle { ElephantoPageSubtitle(text: subtitle) }
        }
        .padding(.bottom, detailPageSubtitle == nil ? 0 : ElephantoPageLayout.sectionSpacing)
        .frame(maxWidth: .infinity, minHeight: ElephantoPageLayout.titleHeight, alignment: .leading)
    }

    var regularDetailHeader: some View {
        HStack(spacing: 12) {
            ElephantoPageTitle(title: detailPageTitle)
                .font(detailPageSubtitle == nil ? .largeTitle.weight(.bold) : .system(size: 25, weight: .bold))
                .overlay(NativeLayoutMarker("elephanto-page-heading-title").allowsHitTesting(false))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 20)

            if controller.hasInstalledSchedule && selectedPlanIsVisibleInPresentation
                && selection != .help && !selection.isDashboard && selection != .preferences && selection != .schedule && selection != .restore
                && (selection != .elephantoPlan || !controller.isNewElephantoPlan)
                && (selection != .history || controller.hasInstalledSchedule) {
                KeyboardButton { runBackupAction() } label: {
                    ElephantoWorkingActionLabel(title: controller.selectedPlanIsWorking ? "Running…" : "Elephanto Now",
                        systemImage: "play", working: controller.selectedPlanIsWorking, titleFont: ElephantoHeaderActionButtonStyle.titleFont)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .customHoverHighlight()
                .buttonStyle(ElephantoHeaderActionButtonStyle(shinyHoverMarker: "detail-header-now-hover"))
                .disabled(controller.isWorking || !controller.selectedScheduleCanRunManually)
                .elephantoKeyboardFocusable()
                .keyboardControlLabel(controller.selectedPlanIsWorking ? "Running" : "Elephanto Now")
                .quickHelp(controller.selectedPlanIsWorking ? "Elephanto is running." : "Run this Elephanto now.")
                .overlay(NativeLayoutMarker("detail-header-action-now").allowsHitTesting(false))

                if selection == .elephantoPlan && controller.selectedPlanIsWorking {
                    cancelManualBackupButton
                }

                KeyboardButton { openLogsAction() } label: {
                    ElephantoWorkingActionLabel(title: "Logs", systemImage: "doc.text.magnifyingglass", working: false, titleFont: ElephantoHeaderActionButtonStyle.titleFont)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .customHoverHighlight()
                .buttonStyle(ElephantoHeaderActionButtonStyle(shinyHoverMarker: "detail-header-logs-hover"))
                .elephantoKeyboardFocusable()
                .keyboardControlLabel("Logs")
                .quickHelp("Open Elephanto logs.")
                .overlay(NativeLayoutMarker("detail-header-action-logs").allowsHitTesting(false))

                detailActionsMenu
                    .frame(width: 32)
                    .overlay(NativeLayoutMarker("detail-header-action-more").allowsHitTesting(false))
            }

        }
        .buttonStyle(ElephantoHeaderActionButtonStyle())
        .controlSize(.small)
        .padding(.bottom, detailPageSubtitle == nil ? 4 : 0)
    }

    var compactDetailHeader: some View {
        HStack(spacing: 8) {
            ElephantoPageTitle(title: detailPageTitle)
                .font(detailPageSubtitle == nil ? .largeTitle.weight(.bold) : .system(size: 25, weight: .bold))
                .overlay(NativeLayoutMarker("elephanto-page-heading-title").allowsHitTesting(false))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .layoutPriority(1)

            Spacer(minLength: 8)

            if controller.hasInstalledSchedule && selectedPlanIsVisibleInPresentation
                && selection != .help && !selection.isDashboard && selection != .preferences && selection != .schedule && selection != .restore
                && (selection != .elephantoPlan || !controller.isNewElephantoPlan)
                && (selection != .history || controller.hasInstalledSchedule) {
                KeyboardButton { runBackupAction() } label: {
                    Label { Text(controller.selectedPlanIsWorking ? "Running" : "Now").font(ElephantoHeaderActionButtonStyle.titleFont) } icon: { Image(systemName: "play") }
                        .lineLimit(1)
                }
                .customHoverHighlight()
                .buttonStyle(ElephantoHeaderActionButtonStyle(shinyHoverMarker: "detail-header-now-hover"))
                .disabled(controller.isWorking || !controller.selectedScheduleCanRunManually)
                .elephantoKeyboardFocusable()
                .keyboardControlLabel(controller.selectedPlanIsWorking ? "Running" : "Elephanto Now")
                .quickHelp(controller.selectedPlanIsWorking ? "Elephanto is running." : "Run this Elephanto now.")

                if selection == .elephantoPlan && controller.selectedPlanIsWorking {
                    cancelManualBackupButton
                }

                KeyboardButton { openLogsAction() } label: {
                    Label { Text("Logs").font(ElephantoHeaderActionButtonStyle.titleFont) } icon: { Image(systemName: "doc.text.magnifyingglass") }
                        .lineLimit(1)
                }
                .customHoverHighlight()
                .buttonStyle(ElephantoHeaderActionButtonStyle(shinyHoverMarker: "detail-header-logs-hover"))
                .elephantoKeyboardFocusable()
                .keyboardControlLabel("Logs")
                .quickHelp("Open Elephanto logs.")

                detailActionsMenu
                    .frame(width: 30)
            }
        }
        .buttonStyle(ElephantoHeaderActionButtonStyle())
        .controlSize(.small)
        .padding(.bottom, detailPageSubtitle == nil ? 4 : 0)
    }

    func userProfilePlacement(compact: Bool) -> some View {
        searchHeader(compact: compact)
    }

    /// Keep the same actions in both header sizes.
    var detailActionsMenu: some View {
        KeyboardMenu {
            KeyboardButton(role: .destructive) { requestScheduleStop() } label: {
                Label("Stop Elephanto Plan", systemImage: "stop.circle")
            }
            .buttonStyle(ElephantoMenuActionStyle())
            .disabled(scheduleControlUnavailable)

            KeyboardButton(role: .destructive) { requestScheduleRemoval() } label: {
                Label("Remove Elephanto Scheduler", systemImage: "trash")
            }
            .buttonStyle(ElephantoMenuActionStyle())

            Divider()

            KeyboardButton {
                playControlSound()
                selection = .help
            } label: {
                Label("Help", systemImage: "questionmark.circle")
            }
            .buttonStyle(ElephantoMenuActionStyle())
        } label: {
            ElephantoHeaderMoreLabel()
        }
        .menuStyle(.borderlessButton)
        .elephantoKeyboardFocusable()
        .keyboardControlLabel("More actions")
        .quickHelp("More Elephanto controls")
    }

    // MARK: Screen composition

}

private struct DetailScrollOffsetPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Only outer page scroll views opt in. The smaller AppKit scroller starts
/// at the same edge as before, with spare lane width outside it. Applying
/// SwiftUI controlSize to the scroll view would also shrink its descendants.
struct ElephantoPageScrollView<Content: View>: View {
    var extensionWidth: CGFloat = ElephantoWindowMetrics.scrollbarLaneWidth
    var changed: ((CGFloat) -> Void)? = nil
    @ViewBuilder let content: Content
    @State private var outside: CGFloat = 0

    var body: some View {
        ScrollView {
            content.background(DetailViewportWidthReader(
                extensionWidth: extensionWidth, isDetail: changed != nil
            ) { gutter, inset in
                if outside != inset { outside = inset }
                changed?(gutter + inset)
            })
        }
        .padding(.trailing, min(extensionWidth, outside))
    }
}

/// Nested lists, sheets and popovers keep their own frames and margins.
struct ElephantoVerticalScrollView<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            content.background(DetailViewportWidthReader(extensionWidth: 0, isDetail: false)
                .allowsHitTesting(false).accessibilityHidden(true))
        }
    }
}

extension NSScrollView {
    func sizeElephantoVerticalScroller() {
        guard let scroller = verticalScroller, scroller.controlSize != .small else { return }
        scroller.controlSize = .small
        tile()
    }
}

/// Read the native scrollbar gutter independently of the document width on macOS 13+.
private struct DetailViewportWidthReader: NSViewRepresentable {
    let extensionWidth: CGFloat
    let isDetail: Bool
    var changed: ((CGFloat, CGFloat) -> Void)? = nil
    func makeNSView(context: Context) -> WidthView {
        let view = WidthView()
        let pageID = isDetail ? "detailViewportWidthReader" : "workspacePageViewportWidthReader"
        view.identifier = NSUserInterfaceItemIdentifier(changed == nil ? "verticalScrollerSizeReader" : pageID)
        return view
    }
    func updateNSView(_ view: WidthView, context: Context) {
        view.changed = changed
        view.extensionWidth = extensionWidth
        view.measureAfterLayout()
    }
    final class WidthView: NSView {
        var changed: ((CGFloat, CGFloat) -> Void)?
        var extensionWidth: CGFloat = 0
        private weak var clip: NSClipView?
        private var observers: [NSObjectProtocol] = []
        private var scheduled = false
        private var lastMeasurement: (gutter: CGFloat, inset: CGFloat)?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); measureAfterLayout() }
        override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); measureAfterLayout() }
        override func layout() { super.layout(); measureAfterLayout() }
        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
        func measureAfterLayout() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                var ancestor = self.superview
                while let view = ancestor, !(view is NSScrollView) { ancestor = view.superview }
                guard let scroll = ancestor as? NSScrollView else { return }
                scroll.sizeElephantoVerticalScroller()
                // Interior lists require no gutter measurement or scroll observers.
                guard self.changed != nil else { return }
                let clip = scroll.contentView
                if self.clip !== clip {
                    self.observers.forEach(NotificationCenter.default.removeObserver)
                    self.observers.removeAll()
                    self.clip = clip
                    clip.postsBoundsChangedNotifications = true
                    clip.postsFrameChangedNotifications = true
                    // A scrollbar changes the clip frame without scrolling its bounds.
                    for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
                        self.observers.append(NotificationCenter.default.addObserver(
                            forName: name, object: clip, queue: .main
                        ) { [weak self] _ in self?.measureAfterLayout() })
                    }
                }
                let gutter = max(0, scroll.bounds.width - clip.bounds.width)
                let width = NSScroller.scrollerWidth(for: .small, scrollerStyle: scroll.scrollerStyle)
                let inset = min(self.extensionWidth, max(0, ElephantoWindowMetrics.scrollbarLaneWidth - width))
                guard clip.bounds.width > 0, gutter <= 32,
                      self.lastMeasurement?.gutter != gutter || self.lastMeasurement?.inset != inset else { return }
                self.lastMeasurement = (gutter, inset)
                self.changed?(gutter, inset)
            }
        }
    }
}
