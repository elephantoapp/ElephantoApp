import SwiftUI
import AppKit
import Foundation
import CoreText
import UniformTypeIdentifiers

private struct SavedPlansRetryLabel: View {
    let isLoading: Bool
    let animate: Bool

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if isLoading && animate {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                        let cycle = context.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: 0.9) / 0.9
                        Image(systemName: "arrow.clockwise")
                            .rotationEffect(.degrees(cycle * 360))
                    }
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
            Text(isLoading ? "Loading Plans…" : "Retry Loading Plans")
        }
    }
}

private struct SavedPlansErrorDetails: View {
    let errors: [String]
    @State private var isExpanded = false
    private var motion = ElephantoMotion()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            KeyboardButton {
                withAnimation(motion.enabled ? .easeInOut(duration: 0.22) : nil) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Text("Error Details").font(.callout.weight(.semibold))
                    Text("(\(errors.count))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ElephantoSecondaryText())
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 13)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .elephantoKeyboardFocusable().keyboardControlLabel("Error Details")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("saved-plans-error-details")

            if isExpanded {
                VStack(alignment: .leading, spacing: 9) {
                    Divider()
                    ForEach(errors.indices, id: \.self) { index in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(index + 1).")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .accessibilityHidden(true)
                            Text(errors[index])
                                .font(.caption)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityIdentifier("saved-plans-error-\(index + 1)")
                    }
                }
                .padding(.horizontal, 13)
                .padding(.bottom, 13)
                .multilineTextAlignment(.leading)
                .foregroundStyle(ElephantoSecondaryText())
                .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.primary.opacity(0.13))
                .allowsHitTesting(false)
        }
        .clipped()
    }
}

// Owns the single shared controller, navigation state, window layout, and alerts.

/// Active Elephanto interface: a grouped macOS sidebar plus a responsive detail canvas.
struct RemindersContentView: View {
    @AppStorage("hourFormat") var hourFormat = "24"
    @ObservedObject var updates = AppUpdateChecker.shared
    @StateObject var controller: BackupController
    @StateObject var dashboardData = DashboardDataStore()
    @StateObject var notificationData = SyncHistoryNotificationData()
    @StateObject var dashboardOverview = DashboardOverviewStore()
    @StateObject var dashboardCopiedData = DashboardCopiedDataStore(loader: { plans, now in
        DashboardCopiedDataReader.read(plans, now: now)
    })
    @State var dashboardShowsAllPlans = false
    @State var dashboardSort: DashboardSort = .name
    @State var dashboardSortAscending = true
    @State var dashboardFrozenOrder: [String]?
    @State var dashboardFilter: DashboardPhase?
    @State var dashboardExpansion: DashboardExpansion?
    @AppStorage(DashboardPlanPins.preferenceKey) var dashboardPinnedPlanIDs = "[]"
    @AppStorage(DashboardPlanVisibility.hiddenKey) var dashboardHiddenPlanIDs = "[]"
    // Revealing hidden plans is session authorization, never a persisted bypass.
    @State var dashboardShowHiddenElephantos = false
    @State var elephantoSecureVisibilityRequest: ElephantoSecureVisibilityRequest?
    @AppStorage(DashboardCopiedDataVisibility.preferenceKey) var showDataCopiedOnDashboard = DashboardCopiedDataVisibility.defaultEnabled
    @StateObject var searchController: ElephantoSearchController
    @StateObject var restoreBrowserModel: RestoreBrowserModel
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    private var savedPlansMotion = ElephantoMotion()
    @AppStorage(StorageMapPalette.preferenceKey) var storageMapPaletteName = StorageMapPalette.default.rawValue
    @AppStorage("hideExplorerPageMap") var hideExplorerPageMap = false
    @AppStorage(StorageMapDialSound.preferenceKey) var storageMapDialSoundEnabled = true
    @AppStorage("controlSoundsEnabled") var controlSoundsEnabled = true
    @AppStorage(AppLaunchSound.enabledKey) var launchSoundEnabled = AppLaunchSound.defaultEnabled
    @AppStorage("controlSoundName") var controlSoundName = ElephantoControlSound.sugarcane.rawValue
    @AppStorage("automaticUpdatesEnabled") var automaticUpdatesEnabled = true
    @AppStorage(ElephantoLiquidGlass.preferenceKey) var liquidGlassName = ElephantoLiquidGlass.defaultChoice.rawValue
    @AppStorage(ElephantoAccentTheme.preferenceKey) var accentThemeName = ElephantoAccentTheme.blue.rawValue
    @AppStorage("appearanceMode") var appearanceMode = AppAppearance.defaultAppearance.rawValue
    @AppStorage(ElephantoEULAAcceptance.receiptKey) var acceptedEULAReceipt = Data()
    @AppStorage(FirstLaunchWelcome.completedInstallationKey) var completedWelcomeInstallation = ""
    @AppStorage(FirstLaunchTour.completedVersionKey) var completedFirstLaunchTourVersion = 0
    @AppStorage(FirstLaunchTour.completedInstallationKey) var completedFirstLaunchTourInstallation = ""
    @AppStorage("hasCreatedElephantoPlan") var hasCreatedElephantoPlan = false
    @AppStorage("hasStartedExplorer") var hasStartedExplorer = false
    @AppStorage("sidebarUserName") var sidebarUserName = ""
    @AppStorage(SidebarNavigationOrder.preferenceKey) var sidebarNavigationOrder = ""
    @State var isReorderingSidebar = false
    @State var sidebarArrangeItem: RemindersSidebarItem?
    @State var sidebarDialFeedback = StorageMapDialFeedbackState()
    @State var sidebarDragOriginIndex: Int?
    @GestureState var sidebarDragGestureActive = false
    @ObservedObject private var menuRoute = ElephantoMenuRoute.shared
    @State var selection: RemindersSidebarItem = .dashboard
    @State var keyboardNavigationActive = false
    @State var focusedDetailControlID: UUID?
    @State var awaitingPageEntryTab = false
    @State var showingPauseScheduleOptions = false
    @State var showingDashboardPreviewPauseOptions = false
    @State var dashboardSelectedDestinationIndex = 0
    @State var dashboardDestinationDetailsRequest = UUID()
    @State var historySelectedDestinationIndex = 0
    @State var historyTimelineRequest: UUID?
    @State var notificationTimelineTarget: SyncHistoryActivityNavigation.Target?
    @State var pauseScheduleOption = PauseScheduleOption.defaultOption
    @State var pauseDurationCount = 1
    @State var pauseDurationUnit = SchedulePauseDurationUnit.days
    @State var detailScrollResetID = UUID()
    @State var lastViewportHeight: CGFloat = 0
    @State var showingFirstLaunchTour = false
    @State private var decliningFirstUse = false
    @State var showingHelpTour = false
    @State var showingSyncHistory = false
    @State var syncHistoryBadgeCount = 0
    @State var syncHistoryBadgeHasErrors = false
    @State var syncHistoryBadgeNamespace: SyncHistoryNotificationData.Namespace?
    @State var syncHistoryBadgeRefreshID = UUID()
    @State var isEditingSidebarUserName = false
    @State var sidebarUserNameDraft = ""
    @State var excludedFileExtensionDraft = ""
    @State var searchText = ""
    @State var searchLimitFeedback: UUID?
    @State var discoveredSearchRoots: (key: String, roots: ElephantoManagedSearchRoots)?
    @State var searchRootDiscoveryRevision = UUID()
    @State var searchLocation = ElephantoSearchLocation.elephanto
    @State var searchFileFilter = ElephantoSearchFileFilter()
    @State var searchSort = ElephantoSearchSort.relevance
    @State var searchSortDirection = ElephantoSearchSortDirection.ascending
    @State var selectedSearchResultID: String?
    @State var restoreSearchRequest: RestoreSearchRequest?
    @State var isSearchPresented = false
    @State var storageCacheTab: StorageCacheTab = .explorer
    @State var dashboardCacheReviewRequestID = 0
    @StateObject var explorerSession = StorageExplorerSession()
    @State var hasVisitedExplorer = false
    @State var cacheReviewPending = false
    @State var cacheReviewRequestID = 0
    @State var largeFilesExclusionSettingsRequest: UUID?
    @State var suppressSearchPresentation = false
    @State var isDismissingSearch = false
    @State var searchPresentationRevision = 0
    @State var hasBegunNewPlan = false
    @State var expandedPlanDestinationStatuses: Set<String> = []
    @State var planTusksExpanded = true
    @State var planScheduleExpanded = false
    @State var planArchivalExpanded = false
    @State var expandedCommonStatusRecoveries: Set<String> = []
    // An empty selection means All Activity; named filters can be combined.
    let activityGrouping = ElephantoHistoryGrouping.date
    @State var historyTimelineCache = HistoryTimelinePresentationCache()
    @StateObject var historyData: DashboardDataStore
    @State var activityFilters: Set<ElephantoActivityFilter> = []
    @State var expandedActivityDays: Set<Date> = []
    @State var visibleActivityEventCounts: [Date: Int] = [:]
    @State var expandedHistoryIncidents: Set<String> = []
    @State var visibleHistoryAttemptCounts: [String: Int] = [:]
    @State var isActivityTimelineExpanded = false
    @State var isHistoryScheduleExpanded = false
    @State var isConfigHistoryExpanded = false
    @State var isPreviousPathsExpanded = false
    @FocusState var isSidebarUserNameFocused: Bool
    @State var isSearchFocused = false
    @FocusState var focusedSidebarItem: RemindersSidebarItem?
    @FocusState var pageEntryFocused: Bool
    let requestNotificationAuthorization: () -> Void
    let requestApplicationTermination: () -> Void
    let firstLaunchAgreementOverride: Bool?
    let firstLaunchTourOverride: Bool?
    let sidebarUserNameOverride: String?
    let sidebarUserPortraitOverride: NSImage?
    let dashboardStoragePreview: (available: Int64, total: Int64)?

    init(selection: RemindersSidebarItem = .dashboard,
         schedules: [InstalledSchedule]? = nil,
         fullDiskAccessOverride: Bool? = nil,
         homeDirectoryOverride: URL? = nil,
         nowOverride: Date? = nil,
         firstLaunchAgreementOverride: Bool? = nil,
         firstLaunchTourOverride: Bool? = nil,
         sidebarUserNameOverride: String? = nil,
         sidebarUserPortraitOverride: NSImage? = nil,
         dashboardStoragePreview: (available: Int64, total: Int64)? = nil,
         dashboardDataOverride: DashboardDataStore? = nil,
         dashboardOverviewOverride: DashboardOverviewStore? = nil,
         historyDataOverride: DashboardDataStore? = nil,
         notificationDataOverride: SyncHistoryNotificationData? = nil,
         controllerOverride: BackupController? = nil,
         restoreBrowserModelOverride: RestoreBrowserModel? = nil,
         requestApplicationTermination: @escaping () -> Void = { NSApp.terminate(nil) },
         requestNotificationAuthorization: @escaping () -> Void = {
             if !QAProfiles.enabled { NotificationBridge.requestAuthorization() }
         }) {
        let hasExplicitFixture = selection != .dashboard || schedules != nil
            || fullDiskAccessOverride != nil || homeDirectoryOverride != nil
            || nowOverride != nil || firstLaunchAgreementOverride != nil
            || firstLaunchTourOverride != nil || sidebarUserNameOverride != nil || sidebarUserPortraitOverride != nil
            || dashboardStoragePreview != nil
            || controllerOverride != nil || restoreBrowserModelOverride != nil
            || notificationDataOverride != nil
        let isolatedHome = Self.isolatedLaunchHome(
            environment: ProcessInfo.processInfo.environment,
            hasExplicitFixture: hasExplicitFixture
        )
        self.requestNotificationAuthorization = requestNotificationAuthorization
        self.requestApplicationTermination = requestApplicationTermination
        self.firstLaunchAgreementOverride = isolatedHome == nil ? firstLaunchAgreementOverride : false
        self.firstLaunchTourOverride = isolatedHome == nil ? firstLaunchTourOverride : false
        self.sidebarUserNameOverride = isolatedHome == nil ? sidebarUserNameOverride : "UI Test"
        self.sidebarUserPortraitOverride = sidebarUserPortraitOverride
        self.dashboardStoragePreview = dashboardStoragePreview
        // The foreground menu demo also uses the passive Search controller.
        // Explicit indexed-file checks remain independent of that demo.
        let environment = ProcessInfo.processInfo.environment
        let passiveBackground = environment["ELEPHANTO_BACKGROUND_QA"] == "1"
            && environment["ELEPHANTO_INDEXED_SEARCH_QA_PATH"] == nil
            && environment["ELEPHANTO_INDEXED_RESTRICTED_QA_PATH"] == nil
        if passiveBackground || ElephantoStatusPresentation.current == .fixture,
           environment["XCTestConfigurationFilePath"] != nil,
           let home = Self.isolatedUITestHome(environment: environment) {
            _searchController = StateObject(wrappedValue:
                ElephantoSearchController(closeSearchHome: home, passiveFixture: true))
        } else {
            _searchController = StateObject(wrappedValue: ElephantoSearchController())
        }
        _dashboardData = StateObject(wrappedValue: dashboardDataOverride ?? DashboardDataStore())
        _notificationData = StateObject(wrappedValue: notificationDataOverride ?? SyncHistoryNotificationData())
        _dashboardOverview = StateObject(wrappedValue: dashboardOverviewOverride ?? DashboardOverviewStore())
        _historyData = StateObject(wrappedValue: historyDataOverride
            ?? DashboardDataStore(loader: { DashboardDataStore.readHistory($0) }))
        _selection = State(initialValue: selection.canonicalPage)
        _hasVisitedExplorer = State(initialValue: selection == .storageCache)
        _controller = StateObject(wrappedValue: controllerOverride ?? BackupController(
            schedules: isolatedHome == nil ? schedules : [],
            fullDiskAccessOverride: isolatedHome == nil ? fullDiskAccessOverride : false,
            homeDirectoryOverride: isolatedHome ?? homeDirectoryOverride,
            nowOverride: nowOverride
        ))
        _restoreBrowserModel = StateObject(wrappedValue: restoreBrowserModelOverride ?? RestoreBrowserModel(archiveNamespace: ArchiveKeychain.namespace(support: (isolatedHome ?? homeDirectoryOverride ?? BackupPaths.home).appendingPathComponent("Library/Application Support/Elephanto", isDirectory: true))))
    }

    /// Allows release-bundle UI and architecture checks to run without reading,
    /// repairing, or notifying for the signed-in user's installed schedules.
    static func isolatedUITestHome(environment: [String: String]) -> URL? {
        guard let path = environment["ELEPHANTO_UI_TEST_HOME"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              path.hasPrefix("/") else { return nil }
        // Preserve an explicit /private/tmp path: Foundation standardization
        // rewrites it to the /tmp symlink, which safe cache traversal rejects.
        var components: [Substring] = []
        for component in path.split(separator: "/") {
            if component == "." { continue }
            if component == ".." { _ = components.popLast() }
            else { components.append(component) }
        }
        return URL(fileURLWithPath: "/" + components.joined(separator: "/"), isDirectory: true)
    }

    /// Xcode starts the real app as a unit-test host. Keep that default window
    /// away from personal onboarding and schedules without overriding explicit
    /// snapshot fixtures supplied by individual tests.
    static func isolatedLaunchHome(environment: [String: String],
                                   hasExplicitFixture: Bool) -> URL? {
        guard !hasExplicitFixture else { return nil }
        if let home = isolatedUITestHome(environment: environment) { return home }
        guard environment["XCTestConfigurationFilePath"] != nil else { return nil }
        return FileManager.default.temporaryDirectory.appendingPathComponent(
            "ElephantoXCTestHost-\(ProcessInfo.processInfo.processIdentifier)",
            isDirectory: true
        )
    }

    @State var detailScrollbarWidth: CGFloat = 0
    let pageTopInset: CGFloat = 24

    // Align the sidebar outline with the visible capital letters of the page title,
    // rather than the invisible font space above them.
    var sidebarTopInset: CGFloat {
        let titleFont = NSFont.preferredFont(forTextStyle: .largeTitle)
        // The rendered title's top edge sits about one point above the nominal
        // cap-height position. Match that visible edge, including the card stroke.
        return pageTopInset + titleFont.ascender - titleFont.capHeight - 1
    }

    // Keep the entire header frame below the sidebar section's top edge.
    // This also holds when ViewThatFits selects the smaller title layout.
    var detailTopInset: CGFloat { max(pageTopInset, sidebarTopInset) }
    var liquidGlass: ElephantoLiquidGlass { .resolved(liquidGlassName) }
    var accentTheme: ElephantoAccentTheme { .resolved(accentThemeName) }
    var appAccent: Color { accentTheme.fill(for: colorScheme) }
    var appControlTint: Color { accentTheme.controlTint(for: colorScheme) }
    let blue = ElephantoDestinationColor.primary
    var primaryRoleColor: Color { ElephantoDestinationColor.primaryRole(for: colorScheme) }
    var teal: Color { ElephantoDestinationColor.secondary(for: colorScheme) }
    let green = Color(red: 0.12, green: 0.65, blue: 0.34)

    var brandPurple: Color {
        colorScheme == .dark
            ? Color(red: 0.62, green: 0.54, blue: 1.00)
            : Color(red: 0.43, green: 0.34, blue: 0.98)
    }

    // One continuous canvas keeps the sidebar, detail area, and titlebar aligned.
    var canvasColor: Color {
        colorScheme == .dark
            ? Color(red: 0.07, green: 0.10, blue: 0.14)
            : .white
    }

    var panelColor: Color {
        colorScheme == .dark
            ? Color(red: 0.13, green: 0.18, blue: 0.24).opacity(0.66)
            : .white
    }

    var borderColor: Color {
        ElephantoSectionBorder.color(for: colorScheme)
    }

    var shouldPresentFirstLaunchWelcome: Bool {
        guard firstLaunchAgreementOverride == nil else { return false }
        return FirstLaunchWelcome.shouldPresent(
            completedInstallation: completedWelcomeInstallation,
            currentInstallation: FirstLaunchWelcome.currentInstallationIdentifier()
        )
    }

    var currentInstallationIdentifier: String {
        FirstLaunchWelcome.currentInstallationIdentifier()
    }

    var shouldPresentFirstLaunchTour: Bool {
        if let firstLaunchTourOverride { return firstLaunchTourOverride }
        // Snapshot and focused UI tests opt out through the existing agreement override.
        guard firstLaunchAgreementOverride == nil else { return false }
        return FirstLaunchTour.shouldPresent(
            completedVersion: completedFirstLaunchTourVersion,
            completedInstallation: completedFirstLaunchTourInstallation,
            currentInstallation: currentInstallationIdentifier
        )
    }

    var shouldPresentEULA: Bool {
        // Existing explicit native fixtures bypass onboarding only; they never
        // persist an acceptance receipt into any preferences domain.
        if let firstLaunchAgreementOverride { return firstLaunchAgreementOverride }
        return !ElephantoEULAAcceptance.isAccepted(acceptedEULAReceipt)
    }

    var isFirstLaunchTourVisible: Bool {
        !shouldPresentFirstLaunchWelcome
            && !shouldPresentEULA
            && (showingFirstLaunchTour || shouldPresentFirstLaunchTour)
    }

    var isFirstLaunchFlowVisible: Bool {
        shouldPresentFirstLaunchWelcome
            || shouldPresentEULA
            || isFirstLaunchTourVisible
    }

    private var isFirstUseSheetVisible: Bool {
        !shouldPresentFirstLaunchWelcome
            && (shouldPresentEULA || isFirstLaunchTourVisible)
    }

    var body: some View {
        let badge = currentSyncHistoryBadge
        let badgeKey = NotificationBadgeTaskKey(context: badge.namespace,
            presentation: .capture(hourFormat: hourFormat), refreshID: syncHistoryBadgeRefreshID)
        GeometryReader { proxy in
            if shouldPresentFirstLaunchWelcome {
                FirstLaunchWelcomeView(
                    getStarted: continueFromFirstLaunchWelcome,
                    playOpeningSound: playFirstLaunchOpeningSound
                )
            } else {
                mainAppContent(in: proxy)
                    // Keep the native owner and its scrolling surface mounted.
                    // AppKit ends this sheet before returning wheel input to it,
                    // just as it does for the Help-launched Quick Tour.
                    .sheet(isPresented: Binding(
                        get: { isFirstUseSheetVisible && !decliningFirstUse },
                        set: { _ in } // Dismissal cannot bypass EULA acceptance.
                    ), onDismiss: firstUseSheetDidDismiss) {
                        firstUseSheet
                    }
                    .sheet(isPresented: $showingHelpTour, onDismiss: {
                        selection = .dashboard
                    }) {
                        FirstLaunchTourView(
                            finish: { showingHelpTour = false },
                            skip: { showingHelpTour = false }
                        )
                    }
                    .sheet(item: $elephantoSecureVisibilityRequest) { request in
                        ElephantoSecureVisibilitySheet(model: controller.archiveSecurity, request: request,
                            isCurrent: { elephantoSecureVisibilityRequest?.id == request.id },
                            onAuthorize: { finishSecureVisibility(request, envelope: $0) })
                    }
            }
        }
        .environment(\.elephantoKeyboardNavigationActive, keyboardNavigationActive)
        .background(
            KeyboardNavigationIntentMonitor { _, wasInSearch, _ in
                // Search is opened only by an explicit click or Command-F.
                if !keyboardNavigationActive {
                    keyboardNavigationActive = true
                }
            } tabFocusOrigin: {
                (
                    detail: keyboardNavigationActive && focusedSidebarItem == nil
                        && focusedDetailControlID != nil && !isSearchFocused && !pageEntryFocused,
                    search: isSearchFocused
                )
            } onEscape: {
                finishSidebarReordering()
                keyboardNavigationActive = false
                focusedDetailControlID = nil
                focusedSidebarItem = nil
                awaitingPageEntryTab = false
                pageEntryFocused = false
            } shouldReleaseKeyboardFocus: {
                keyboardNavigationActive
            } activateSidebarOnReturn: {
                guard !isReorderingSidebar else { return false }
                guard keyboardNavigationActive, let page = focusedSidebarItem else { return false }
                // Finish AppKit's key event before replacing the detail page.
                DispatchQueue.main.async {
                    playControlSound()
                    selection = page
                    focusedSidebarItem = nil
                    awaitingPageEntryTab = true
                }
                return true
            } shouldActivateOnReturn: {
                keyboardNavigationActive && !isSearchPresented && !pageEntryFocused
            }
            .searchPresentation { isSearchPresented }
            .frame(width: 0, height: 0)
        )
        .background {
            if shouldPresentFirstLaunchWelcome {
                WelcomeAnimatedBackground()
            } else {
                ElephantoAmbientCanvas().ignoresSafeArea()
            }
        }
        .environment(\.elephantoAccentTheme, accentTheme)
        .environment(\.elephantoLiquidGlass, liquidGlass)
        .accentColor(appControlTint)
        .tint(appControlTint)
        .frame(minWidth: ElephantoWindowMetrics.originalWidth, minHeight: 650)
        .ignoresSafeArea(
            .container,
            edges: shouldPresentFirstLaunchWelcome ? .all : []
        )
        // AppKit owns native window chrome, so appearance must be applied above SwiftUI.
        .onAppear {
            applyApplicationAppearance()
            applyMenuBarRoute()
            reconcilePlanPresentationSelection()
            if !controller.installedSchedules.isEmpty { hasCreatedElephantoPlan = true }
            showingFirstLaunchTour = !shouldPresentFirstLaunchWelcome
                    && !shouldPresentEULA
                && shouldPresentFirstLaunchTour
        }
        .task(id: controller.scheduleInstallationIssue != nil) {
            // Bounded recovery for a transient startup read. Explicit Retry
            // remains available if the original access/storage failure persists.
            guard controller.scheduleInstallationIssue != nil else { return }
            for delay in [1, 2, 4] {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard !Task.isCancelled, controller.scheduleInstallationIssue != nil else { return }
                await controller.recoverInstalledSchedules()
            }
        }
        .onChange(of: controller.installedSchedules.map(\.id)) { ids in
            if !ids.isEmpty { hasCreatedElephantoPlan = true }
            reconcilePlanPresentationSelection()
        }
        .onChange(of: presentationVisibilityKey) { _ in reconcilePlanPresentationSelection() }
        .onChange(of: controller.planSaveRecoveryRequest) { _ in
            hasBegunNewPlan = true
            selection = .elephantoPlan
        }
        .onReceive(controller.archiveSecurity.$settings.dropFirst()) { _ in
            // Password changes/reloaded settings cannot retain an earlier reveal.
            dashboardShowHiddenElephantos = false
        }
        .onChange(of: restoreBrowserModel.isRestoring) { _ in reconcilePlanPresentationSelection() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.refreshScheduleStatusForPresentation()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            searchRootDiscoveryRevision = UUID()
            if !controller.selectedPlanIsWorking { controller.refreshScheduleStatusForPresentation() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            searchRootDiscoveryRevision = UUID()
            if !controller.selectedPlanIsWorking { controller.refreshScheduleStatusForPresentation() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { notification in
            guard let window = notification.object as? NSWindow, !(window is NSPanel) else { return }
            _ = FirstLaunchWindowStyle.reapply(in: window)
            positionMainWindowControls(in: window)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { notification in
            guard let window = notification.object as? NSWindow else { return }
            positionMainWindowControls(in: window)
        }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in
            if !controller.selectedPlanIsWorking { controller.refreshScheduleStatusForPresentation() }
        }
        .onChange(of: menuRoute.revision) { _ in applyMenuBarRoute() }
        .onChange(of: selection) { page in
            if page == .storageCache { hasVisitedExplorer = true }
            if page != .history { historyTimelineRequest = nil; notificationTimelineTarget = nil }
            NotificationCenter.default.post(name: Notification.Name("ElephantoKeyboardPageChanged"), object: nil)
            NotificationCenter.default.post(name: .elephantoDismissQuickHelp, object: nil)
            showingPauseScheduleOptions = false
            showingDashboardPreviewPauseOptions = false
            reconcilePlanPresentationSelection()
            if page == .elephantoPlan {
                controller.refreshNewPlanStartDateIfNeeded()
            }
            if page == .schedule { selection = .history }
        }
        .onChange(of: controller.selectedScheduleID) { _ in
            reconcilePlanPresentationSelection()
            // A pause confirmation must never act on a different plan from the one that opened it.
            showingPauseScheduleOptions = false
            showingDashboardPreviewPauseOptions = false
            dashboardSelectedDestinationIndex = 0
            if let target = notificationTimelineTarget, notificationTimelineNavigationIsPending {
                historySelectedDestinationIndex = target.destinationIndex
            } else {
                historySelectedDestinationIndex = 0
                notificationTimelineTarget = nil
            }
        }
        .onChange(of: historyTimelineRequest) { request in
            if request == nil { notificationTimelineTarget = nil }
        }
        .onChange(of: appearanceMode) { _ in applyApplicationAppearance() }
        .onChange(of: colorScheme) { _ in
            // AppKit appearance notifications can arrive inside SwiftUI's layout pass.
            DispatchQueue.main.async { applyApplicationAppearance() }
        }
        // Worker callbacks are handled by ElephantoAppDelegate without creating a scene.
        .onAppear {
            ScheduleEditSession.shared.register(controller)
            if firstLaunchAgreementOverride == nil,
               !isFirstLaunchFlowVisible {
                requestNotificationAuthorization()
            }
        }
        .onChange(of: controller.alertMessage?.id) { alertID in
            guard let alertID, let alert = controller.alertMessage else { return }
            presentControllerAlert(alert, id: alertID)
        }
        .task(id: controller.dashboardDataRequest) {
            guard !isFirstLaunchFlowVisible, selectedPlanIsVisibleInPresentation,
                  let request = controller.dashboardDataRequest else { return }
            restoreBrowserModel.invalidatePrefetchedRestorePoints()
            // Warm only the selected plan. No archive contents are opened here.
            // The page can join the history read and retain its cached snapshot.
            if selection != .history { await historyData.refresh(request) }
            guard !Task.isCancelled, selection != .restore else { return }
            await restoreBrowserModel.prefetchRestorePoints(for: request.schedule)
        }
        .task(id: searchRootDiscoveryKey) {
            guard !searchController.passiveFixture else { return }
            let key = searchRootDiscoveryKey
            let schedules = controller.installedSchedules
            let visibleIDs = presentationVisiblePlanIDs
            let roots = await Task.detached(priority: .utility) {
                ElephantoSearchSupport.managedRoots(for: schedules, visibleIDs: visibleIDs)
            }.value
            guard !Task.isCancelled, key == searchRootDiscoveryKey else { return }
            discoveredSearchRoots = (key, roots)
            if isSearchPresented, searchLocation.kind == .elephanto { refreshSearchResults(immediate: true) }
        }
        .background(NativeLayoutMarker("notification-badge-count-\(badge.count)-attention-\(badge.hasErrors ? 1 : 0)")
            .frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true))
        .onChange(of: badge.namespace) { namespace in
            guard syncHistoryBadgeNamespace != namespace else { return }
            syncHistoryBadgeNamespace = nil
            syncHistoryBadgeCount = 0
            syncHistoryBadgeHasErrors = false
        }
        .task(id: badgeKey) {
            let observation = SyncHistoryJournalObservation(urls:
                SyncHistoryJournalObservation.journalURLs(directories: notificationScope.directories,
                                                           home: controller.historyHomeDirectory))
            defer { observation.cancel() }
            for await _ in observation.updates {
                guard !Task.isCancelled else { return }
                observation.rearm()
                let request = notificationBadgeRequest
                if let result = await notificationData.refresh(request) {
                    guard !Task.isCancelled else { return }
                    if notificationData.isCurrent(result), request == notificationBadgeRequest, result.issue == nil {
                        let snapshot = result.value.snapshot
                        syncHistoryBadgeCount = snapshot.notificationUnreadActivity.count + snapshot.notificationUnreadErrors.count
                        syncHistoryBadgeHasErrors = snapshot.notificationUnreadErrors.hasErrors
                        syncHistoryBadgeNamespace = request.namespace
                    }
                }
            }
        }
    }

    private func presentControllerAlert(_ alert: ElephantoAlert, id alertID: UUID) {
        switch alert.tone {
        case .success:
            playControlSound()
        case .failure, .none:
            break
        }
        DispatchQueue.main.async {
            if let existingPlan = alert.existingPlan {
                guard controller.alertMessage?.id == alertID else { return }
                let hidden = !isPlanVisibleInPresentation(id: existingPlan.scheduleID)
                let detail = alert.message + (hidden ? " This saved plan is hidden. Show hidden Elephantos to review it." : "")
                let choice = UpdateActionDialog.present(title: alert.title, detail: detail,
                    primaryButtonTitle: hidden ? "Show Hidden and Modify" : "Modify Existing", secondaryButtonTitle: "Close",
                    details: ElephantoAlertDetails.completion(for: alert), icon: NSApp.applicationIconImage)
                let stillCurrent = controller.alertMessage?.id == alertID
                if stillCurrent { controller.alertMessage = nil }
                if choice, stillCurrent {
                    let modify = {
                        if controller.modifyExistingPlan(for: alert) { selection = .elephantoPlan }
                    }
                    if hidden { requestShowingHiddenElephantos(afterReveal: modify) }
                    else { modify() }
                }
                return
            }
            let recovery = controller.recoveryRequest(for: alert)
            // A queued saved-plan access alert cannot migrate to another plan,
            // source or destination before its modal is shown.
            if alert.accessCheck != nil, alert.recovery != nil, recovery == nil {
                if controller.alertMessage?.id == alertID { controller.alertMessage = nil }
                return
            }
            let accessSettings = alert.accessCheck?.verificationInterrupted == true && alert.recovery == nil
            let choice = UpdateActionDialog.present(
                title: alert.title,
                detail: alert.message,
                primaryButtonTitle: recovery?.action.title ?? (accessSettings ? "Access settings" : (controller.isNewElephantoPlan ? "Close" : alert.dismissalTitle)),
                secondaryButtonTitle: recovery == nil && !accessSettings ? nil : "Close",
                details: ElephantoAlertDetails.completion(for: alert),
                icon: NSApp.applicationIconImage
            )
            if controller.alertMessage?.id == alertID {
                controller.alertMessage = nil
            }
            if choice, let recovery,
               controller.selectedScheduleID == recovery.scheduleID,
               controller.recoveryRequest(for: alert) == recovery {
                performBackupRecovery(recovery.action, target: recovery.target)
            } else if choice, accessSettings {
                playControlSound()
                controller.openFolderAccessSettings()
            }
        }
    }

    private func savedPlansRecoveryNotice(_ issue: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Saved plans could not be refreshed. The previously loaded plans are shown; saving is paused.")
                .foregroundStyle(ElephantoSecondaryText())
                .fixedSize(horizontal: false, vertical: true)
            savedPlansRetryButton
            SavedPlansErrorDetails(errors: [issue])
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .elephantoInlineNoticeSurface(.caution)
    }

    private var savedPlansRetryButton: some View {
        KeyboardButton { Task { await controller.recoverInstalledSchedules() } } label: {
            SavedPlansRetryLabel(
                isLoading: controller.isRecoveringInstalledSchedules,
                animate: savedPlansMotion.enabled
            )
                .animation(nil, value: controller.isRecoveringInstalledSchedules)
        }
        .elephantoRetryControlGlass()
        .elephantoKeyboardFocusable().keyboardControlLabel("Retry loading saved plans")
        .disabled(controller.isRecoveringInstalledSchedules)
    }

    private func savedPlansUnavailableContent(_ issue: String) -> some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(ElephantoInlineNoticeSeverity.failure.ink(for: colorScheme))
                        .frame(width: 48, height: 48)
                        .background(ElephantoInlineNoticeSeverity.failure.tint.opacity(0.13), in: Circle())
                        .elephantoIconEntrance()
                        .accessibilityHidden(true)

                    Text("Saved Plans are unavailable")
                        .font(.title.bold())
                        .accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(spacing: 8) {
                        Text("We couldn’t load your saved plans. Your files and schedules are unchanged.")
                        Text("Creating or saving plans is paused until they load.")
                            .font(.callout)
                    }
                    .foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)

                    savedPlansRetryButton
                        .buttonStyle(ElephantoAccentProminentButtonStyle(minimumWidth: 168, verticalPadding: 8))

                    SavedPlansErrorDetails(errors: [issue])
                }
                .multilineTextAlignment(.center)
                .padding(28)
                .frame(maxWidth: 486)
                .elephantoInlineNoticeSurface(.failure, radius: 20)
                .overlay(NativeLayoutMarker("saved-plans-recovery-card"))
                .padding(24)
                // Bias the center up in tall windows without pinning or clipping short ones.
                .padding(.bottom, min(96, max(0, (viewport.size.height - 440) * 0.27)))
                .frame(maxWidth: .infinity)
                .frame(minHeight: viewport.size.height)
            }
            .overlay(NativeLayoutMarker("saved-plans-recovery-viewport"))
        }
        .accessibilityIdentifier("SavedPlansUnavailable")
    }

    private func mainAppContent(in proxy: GeometryProxy) -> some View {
        // Keep the regular layout separate from the first-launch branches so
        // Swift can lower the large view body in universal Release builds.
        let compact = proxy.size.width < 1060
        let navigationWidth = ElephantoSidebarLayout.width
        let detailWidth = max(0, proxy.size.width - navigationWidth)
        return ZStack {
            HStack(spacing: 0) {
                AnyView(sidebar(compact: compact))
                    .environment(\.elephantoKeyboardRegion, "sidebar")
                    .frame(width: navigationWidth)

                ZStack(alignment: .topLeading) {
                    if hasVisitedExplorer || selection == .storageCache {
                        explorerDetail(compact: compact, availableWidth: detailWidth)
                            .environment(\.storageWorkspaceIsVisible, selection == .storageCache)
                            .opacity(selection == .storageCache ? 1 : 0)
                            .allowsHitTesting(selection == .storageCache)
                            .accessibilityHidden(selection != .storageCache)
                            .disabled(selection != .storageCache)
                    }
                    if selection.requiresSavedPlanRegistry,
                       let issue = controller.scheduleInstallationIssue, controller.installedSchedules.isEmpty {
                        savedPlansUnavailableContent(issue)
                    } else if selection != .storageCache {
                        detail(compact: compact, availableWidth: detailWidth)
                            .safeAreaInset(edge: .top, spacing: 0) {
                                if selection.requiresSavedPlanRegistry,
                                   let issue = controller.scheduleInstallationIssue {
                                    savedPlansRecoveryNotice(issue)
                                        .padding(.bottom, 8)
                                        .accessibilityIdentifier("SavedPlansRetainedRecovery")
                                }
                            }
                    }
                }
                    // Long status content cannot claim width belonging to the sidebar.
                    .frame(width: detailWidth)
                    .frame(maxHeight: .infinity)
            }
            .environment(\.elephantoQuickHelpEnabled, !showingSyncHistory)
            .disabled(showingSyncHistory)
            .allowsHitTesting(!showingSyncHistory)
            .accessibilityHidden(showingSyncHistory)
            if showingSyncHistory {
                syncHistoryOverlay(size: proxy.size)
                    .zIndex(10)
            }
        }
        .background {
            ElephantoAmbientCanvas()
                .ignoresSafeArea(.container, edges: .top)
        }
        .background(ScheduleCloseGuard())
        .contentShape(Rectangle())
        // A shorter window can preserve an old scroll offset beneath the title bar.
        // Reset only when height decreases so the first section remains correctly positioned.
        .onAppear { lastViewportHeight = proxy.size.height }
        .onChange(of: proxy.size.height) { newHeight in
            if lastViewportHeight > 0, newHeight < lastViewportHeight {
                detailScrollResetID = UUID()
            }
            lastViewportHeight = newHeight
        }
    }

    var searchRootDiscoveryKey: String {
        [searchRootDiscoveryRevision.uuidString, presentationVisibilityKey,
         controller.installedSchedules.map { $0.id + ":" + String(describing: $0.config) }.joined(separator: "|")]
            .joined(separator: "|")
    }

    /// Build one ordered presentation snapshot without constructing runtime
    /// controls and launch-agent URLs for every plan on every badge read.
    private var notificationScope: (namespace: SyncHistoryNotificationData.Namespace, directories: [URL]) {
        let hidden = DashboardPlanVisibility.ids(dashboardHiddenPlanIDs)
        let showHidden = dashboardShowHiddenElephantos
        // syncHistoryLogDirectories maps installedSchedules in provider order.
        let directories = controller.syncHistoryLogDirectories
        var plans: [SyncHistoryNotificationData.Plan] = []
        var excluded = Set<String>()
        for (schedule, directory) in zip(controller.installedSchedules, directories) {
            let journal = SyncHistoryStore.file(in: directory)
            guard ElephantoPlanPresentationVisibility.isVisible(id: schedule.id, hiddenIDs: hidden, showHidden: showHidden) else {
                excluded.insert(journal.resolvingSymlinksInPath().standardizedFileURL.path)
                continue
            }
            plans.append(.init(id: schedule.id, source: schedule.config.source, journalPath: journal.path,
                destinations: schedule.config.destinationTargets.enumerated().map {
                    .init(role: $0.offset == 0 ? "Primary" : "Secondary", path: $0.element)
                }))
        }
        // Resolve aliases only when a hidden journal can actually match.
        let visible = excluded.isEmpty ? directories : directories.filter {
            !excluded.contains(SyncHistoryStore.file(in: $0).resolvingSymlinksInPath().standardizedFileURL.path)
        }
        return (.init(homePath: controller.historyHomeDirectory.path, directoryPaths: visible.map(\.path),
                      plans: plans, excludedJournalPaths: excluded.sorted()), visible)
    }
    private var notificationNamespace: SyncHistoryNotificationData.Namespace { notificationScope.namespace }
    private var notificationBadgeRequest: SyncHistoryNotificationData.Request {
        .init(namespace: notificationNamespace, presentation: .capture(hourFormat: hourFormat))
    }
    // A failed refresh may retain counts only inside the namespace that proved
    // them. A context switch is unavailable, never the previous plan's count.
    var currentSyncHistoryBadge: (namespace: SyncHistoryNotificationData.Namespace, count: Int, hasErrors: Bool) {
        let namespace = notificationNamespace
        guard namespace == syncHistoryBadgeNamespace else { return (namespace, 0, false) }
        return (namespace, syncHistoryBadgeCount, syncHistoryBadgeHasErrors)
    }
    private struct NotificationBadgeTaskKey: Hashable {
        let context: SyncHistoryNotificationData.Namespace
        let presentation: SyncHistoryNotificationData.Presentation
        let refreshID: UUID
    }

    func openSyncHistory() {
        showingSyncHistory = true
        if isSearchPresented || isSearchFocused { dismissSearch(clearQuery: false) }
        isSidebarUserNameFocused = false
        isEditingSidebarUserName = false
        NotificationCenter.default.post(name: .elephantoDismissQuickHelp, object: nil)
        showingSyncHistory = true
    }

    func closeSyncHistory() {
        showingSyncHistory = false
        syncHistoryBadgeRefreshID = UUID()
        NotificationCenter.default.post(name: Notification.Name("ElephantoKeyboardPageChanged"), object: nil)
    }

    var notificationTimelineNavigationIsPending: Bool {
        guard let target = notificationTimelineTarget else { return false }
        return historyTimelineRequest != nil && target.scheduleID == controller.selectedScheduleID
    }
    private var notificationActivityPlans: [SyncHistoryActivityNavigation.Plan] {
        controller.dashboardInputs.filter { isPlanVisibleInPresentation(id: $0.request.schedule.id) }.map { input in
            .init(scheduleID: input.request.schedule.id,
                journalPath: SyncHistoryStore.file(in: input.request.logDirectory).path,
                destinations: input.request.schedule.config.destinationTargets)
        }
    }
    private func applyMenuBarRoute() {
        guard let destination = menuRoute.consume(), !isFirstLaunchFlowVisible else { return }
        switch destination {
        case .dashboard: selection = .dashboard
        case .createPlan:
            beginNewElephantoPlan(confirmUnsavedChanges: true, playsControlSound: false)
        case .explorer:
            storageCacheTab = .explorer
            selection = .storageCache
        case .settings: selection = .preferences
        }
    }

    private func openNotificationActivityTimeline(_ reference: SyncHistoryActivityNavigation.Reference) -> Bool {
        guard let target = SyncHistoryActivityNavigation.target(for: reference, plans: notificationActivityPlans),
              controller.selectSchedule(id: target.scheduleID) else { return false }
        // Saving unsaved edits can change the plan/destination during selection.
        guard let current = SyncHistoryActivityNavigation.target(for: reference, plans: notificationActivityPlans),
              current.scheduleID == target.scheduleID,
              controller.selectedScheduleID == current.scheduleID else { return false }
        notificationTimelineTarget = current
        historySelectedDestinationIndex = current.destinationIndex
        activityFilters = []
        isActivityTimelineExpanded = true
        historyTimelineRequest = UUID()
        selection = .history
        closeSyncHistory()
        return true
    }

    private func syncHistoryOverlay(size: CGSize) -> some View {
        let scope = notificationScope
        let topInset = min(76, max(16, size.height * 0.1))
        let height = min(560, max(1, size.height - topInset - 24))
        return ZStack(alignment: .topTrailing) {
            Color.black.opacity(colorScheme == .dark ? 0.30 : 0.13)
                .overlay(NativeLayoutMarker("sync-history-backdrop-layout").allowsHitTesting(false))
                .ignoresSafeArea(.container)
                .contentShape(Rectangle())
                .onTapGesture { ElephantoSoundPlayer.performControlActivation { closeSyncHistory() } }
                .accessibilityHidden(true)
            SyncHistoryView(directories: scope.directories,
                home: controller.historyHomeDirectory, maximumHeight: height,
                onSeen: { syncHistoryBadgeRefreshID = UUID() }, activityPlans: notificationActivityPlans,
                onOpenActivity: openNotificationActivityTimeline, notificationData: notificationData,
                notificationContext: scope.namespace, onUnreadChange: { publication in
                    guard publication.namespace == notificationNamespace,
                          notificationData.isCurrentBadge(publication) else { return }
                    syncHistoryBadgeCount = publication.count
                    syncHistoryBadgeHasErrors = publication.hasErrors
                    syncHistoryBadgeNamespace = publication.namespace
                }, dismiss: closeSyncHistory)
                .id(scope.namespace)
                .frame(width: min(560, max(0, size.width - 48)), height: height)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(blue.opacity(colorScheme == .dark ? 0.34 : 0.20), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.20), radius: 24, y: 10)
                .padding(.top, topInset).padding(.trailing, 24)
        }
        .frame(width: size.width, height: size.height)
        .accessibilityIdentifier("SyncHistoryOverlay")
    }

}

extension RemindersContentView {
    private var firstUseSheet: some View {
        Group {
            if shouldPresentEULA {
                ElephantoEULAAcceptanceView(accept: acceptEULA, decline: closeWithoutAcceptingAgreement)
                    .keyboardNavigationScope(onEscape: closeWithoutAcceptingAgreement)
            } else {
                tourPresentation
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background(FirstLaunchAccessCloseGuard(decline: closeWithoutAcceptingAgreement))
        .interactiveDismissDisabled(true)
    }

    private func firstUseSheetDidDismiss() {
        if decliningFirstUse {
            // SwiftUI's modal session must be fully released before requesting
            // termination. Never announce Dashboard readiness on a decline.
            DispatchQueue.main.async { terminateWithoutAcceptingAgreement() }
            return
        }
        guard !isFirstLaunchFlowVisible else { return }
        // Dashboard was already mounted behind the native sheet. Its onAppear
        // must not announce readiness until AppKit has actually ended the sheet.
        if selection.isDashboard {
            NotificationCenter.default.post(name: .elephantoDashboardReadyForUpdate, object: nil)
        }
        // Do not open another native permission prompt until the sheet has ended.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if !isFirstLaunchFlowVisible { requestNotificationAuthorization() }
        }
    }

    func continueFromFirstLaunchWelcome() {
        ElephantoSoundPlayer.stopLaunch()
        completedWelcomeInstallation = currentInstallationIdentifier
    }

    func acceptEULA(_ receipt: Data) {
        guard ElephantoEULAAcceptance.isAccepted(receipt) else { return }
        acceptedEULAReceipt = receipt
        ElephantoSoundPlayer.playSelected()
        finishEULATransitionIfReady()
    }

    private func finishEULATransitionIfReady() {
        guard !shouldPresentEULA else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .elephantoEULAAccepted, object: nil)
            if shouldPresentFirstLaunchTour {
                showingFirstLaunchTour = true
            }
        }
    }

    func closeWithoutAcceptingAgreement() {
        if isFirstUseSheetVisible {
            decliningFirstUse = true
        } else {
            terminateWithoutAcceptingAgreement()
        }
    }

    private func terminateWithoutAcceptingAgreement() {
        ScheduleEditSession.shared.allowNextTerminationWithoutConfirmation()
        requestApplicationTermination()
    }

    private var tourPresentation: some View {
        ZStack {
            WelcomeAnimatedBackground()
            FirstLaunchTourView(
                finish: completeFirstLaunchTour,
                skip: completeFirstLaunchTour
            )
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.24), radius: 28, y: 12)
        }
        .ignoresSafeArea()
    }

    func completeFirstLaunchTour() {
        completedFirstLaunchTourInstallation = currentInstallationIdentifier
        completedFirstLaunchTourVersion = FirstLaunchTour.currentVersion
        selection = .dashboard
        showingFirstLaunchTour = false
        // Let SwiftUI reveal Dashboard before presenting a result retained across restart.
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .elephantoFirstLaunchTourCompleted, object: nil)
        }
    }

    func playFirstLaunchOpeningSound() {
        NotificationCenter.default.post(name: .elephantoFirstLaunchWelcomePresented, object: nil)
        ElephantoSoundPlayer.playWelcomeOpeningCue()
    }
}

enum FirstLaunchWelcome {
    static let completedInstallationKey = "completedFirstLaunchWelcomeInstallation"

    static func currentInstallationIdentifier(appURL: URL = Bundle.main.bundleURL) -> String {
        // The inode and creation date change when the bundle is replaced but
        // remain stable across ordinary quit/reopen cycles. Installation tools
        // may touch a bundle modification date, so it must not reopen Welcome.
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey, .creationDateKey]
        let values = try? appURL.resourceValues(forKeys: keys)
        let fileID = values?.fileResourceIdentifier.map(String.init(describing:)) ?? appURL.path
        let created = values?.creationDate?.timeIntervalSince1970 ?? 0
        return "\(fileID)|\(created)"
    }

    static func shouldPresent(completedInstallation: String, currentInstallation: String) -> Bool {
        completedInstallation.isEmpty
    }
}

struct FirstLaunchWelcomeView: View {
    let getStarted: () -> Void
    let playOpeningSound: () -> Void

    init(getStarted: @escaping () -> Void, playOpeningSound: @escaping () -> Void = {}) {
        self.getStarted = getStarted
        self.playOpeningSound = playOpeningSound
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Image("WelcomeClearStart")
                    .resizable()
                    .scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                welcomeContent
                    .frame(width: 310, alignment: .leading)
                    .overlay(NativeLayoutMarker("welcome-classic-layout").allowsHitTesting(false))
                    .padding(.leading, 46)
                    .padding(.top, max(0, proxy.size.height / 2 - 247))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(minWidth: ElephantoWindowMetrics.originalWidth,
               idealWidth: ElephantoWindowMetrics.defaultWidth,
               maxWidth: ElephantoWindowMetrics.defaultWidth)
        .frame(height: ElephantoWindowMetrics.defaultHeight)
        .ignoresSafeArea()
        .background(FirstLaunchWindowStyle())
        .background(FirstLaunchAccessCloseGuard())
        .onAppear {
            playOpeningSound()
        }
        .accessibilityElement(children: .contain)
    }

    private let ink = Color(red: 17 / 255, green: 31 / 255, blue: 57 / 255)
    private let secondaryInk = Color(red: 59 / 255, green: 80 / 255, blue: 109 / 255)
    private let accentInk = Color(red: 24 / 255, green: 89 / 255, blue: 198 / 255)

    private var welcomeContent: some View {
        // The Classic composition is anchored to the cream portion of the
        // full-window illustration. Text and controls remain native views.
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                WelcomeFloatingIcon(size: 46)
                Text("Elephanto")
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(ink)
            }
            .frame(height: 52)
            .overlay(NativeLayoutMarker("welcome-classic-brand").allowsHitTesting(false))

            Spacer().frame(height: 54)

            Text("Welcome to\nElephanto")
                .font(.system(size: 46, weight: .bold, design: .rounded))
                .foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: 110, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .overlay(NativeLayoutMarker("welcome-classic-heading").allowsHitTesting(false))

            Spacer().frame(height: 17)

            Text("Choose your folders. Set your schedule.\nStay in control.")
                .font(.system(size: 16))
                .foregroundStyle(secondaryInk)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: 50, alignment: .leading)
                .padding(.leading, 1)
                .overlay(NativeLayoutMarker("welcome-classic-intro").allowsHitTesting(false))

            Spacer().frame(height: 33)

            WelcomeShineButton {
                ElephantoSoundPlayer.playSelected()
                getStarted()
            }
            .keyboardShortcut(.defaultAction)
            .quickHelp("Continue to Elephanto setup.")

            Spacer().frame(height: 27)

            HStack(spacing: 10) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accentInk)
                    .frame(width: 13)
                    .accessibilityHidden(true)
                Text("Backups stay on the drives you choose.")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(height: 21)
            .padding(.leading, 1)
            .overlay(NativeLayoutMarker("welcome-classic-reassurance").allowsHitTesting(false))

            // Retain breathing room from the bottom of the artwork.
            Spacer().frame(height: 26)
        }
    }
}

/// The same neutral canvas sits behind the sidebar and every detail page.
struct ElephantoAmbientCanvas: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        (colorScheme == .dark
            ? Color(red: 0.07, green: 0.10, blue: 0.14)
            : Color.white)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct WelcomeAnimatedBackground: View {
    private var motion = ElephantoMotion()

    var body: some View {
        if motion.enabled {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                GeometryReader { proxy in
                    layers(
                        size: proxy.size,
                        phase: WelcomeMotionAnimation.backgroundPhase(
                            elapsed: timeline.date.timeIntervalSince(WelcomeMotionAnimation.epoch)
                        )
                    )
                }
            }
        } else {
            GeometryReader { proxy in
                layers(size: proxy.size, phase: 0.32)
            }
        }
    }

    private func layers(size: CGSize, phase: CGFloat) -> some View {
        let wave = sin(phase * .pi * 2)
        let travel = phase * 2 - 1
        return ZStack {
            LinearGradient(
                colors: [
                    Color(red: 1.00, green: 0.69, blue: 0.53),
                    Color(red: 0.61, green: 0.42, blue: 1.00),
                    Color(red: 0.18, green: 0.42, blue: 1.00),
                    Color(red: 0.07, green: 0.14, blue: 0.37)
                ],
                startPoint: UnitPoint(x: 0.03 + phase * 0.08, y: 0.10),
                endPoint: UnitPoint(x: 0.92, y: 0.88 - phase * 0.08)
            )

            Circle()
                .fill(Color(red: 0.70, green: 0.55, blue: 1.00).opacity(0.55))
                .frame(width: size.width * 0.72)
                .blur(radius: 80)
                .offset(x: size.width * (0.24 + wave * 0.07), y: -size.height * 0.32)

            Circle()
                .fill(Color(red: 0.10, green: 0.38, blue: 1.00).opacity(0.62))
                .frame(width: size.width * 0.66)
                .blur(radius: 90)
                .offset(x: -size.width * (0.34 - wave * 0.05), y: size.height * 0.30)

            welcomeLightStreak(size: size, opacity: 0.34)
                .offset(x: travel * size.width * 0.18, y: -size.height * 0.20)

            welcomeLightStreak(size: size, opacity: 0.20)
                .offset(x: -travel * size.width * 0.13, y: size.height * 0.17)

            Color.black.opacity(0.24)
        }
        .clipped()
        .ignoresSafeArea()
    }

    private func welcomeLightStreak(size: CGSize, opacity: Double) -> some View {
        RoundedRectangle(cornerRadius: 40, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [.clear, .white.opacity(opacity), Color.orange.opacity(opacity * 0.55), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .frame(width: size.width * 1.35, height: 76)
            .blur(radius: 15)
            .rotationEffect(.degrees(-16))
    }
}

private struct WelcomeFloatingIcon: View {
    private var motion = ElephantoMotion()
    @State private var animationStartedAt = Date()
    let size: CGFloat

    var body: some View {
        if motion.enabled {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                icon
                    .offset(y: WelcomeMotionAnimation.floatOffset(
                        elapsed: timeline.date.timeIntervalSince(animationStartedAt)
                    ) * 0.25)
            }
        } else {
            icon
        }
    }

    private var icon: some View {
        Image(ElephantoBranding.currentMarkAsset)
            .resizable()
            .scaledToFit()
            .padding(size * 0.07)
            .frame(width: size, height: size)
            .background(ElephantoBranding.tileGradient, in: RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                    .stroke(.white.opacity(0.72), lineWidth: 1)
            }
            .accessibilityHidden(true)
    }
}

enum ElephantoBranding {
    // Share the current vector with the sidebar instead of a cached application icon.
    static let currentMarkAsset = "SidebarBlueMark"
    static var tileGradient: LinearGradient {
        LinearGradient(colors: [Color(red: 0, green: 0.60, blue: 0.91),
            Color(red: 0, green: 0.42, blue: 0.77), Color(red: 0.025, green: 0.27, blue: 0.61)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

enum WelcomeMotionAnimation {
    static let epoch = Date()
    static let backgroundCycleDuration: TimeInterval = 10
    static let floatCycleDuration: TimeInterval = 4.5
    static let buttonSize = CGSize(width: 167, height: 45)

    static func magneticOffset(at point: CGPoint?, enabled: Bool) -> CGSize {
        guard enabled, let point, point.x.isFinite, point.y.isFinite else { return .zero }
        let x = 2 * point.x / buttonSize.width - 1
        let y = 2 * point.y / buttonSize.height - 1
        return CGSize(width: 6 * min(1, max(-1, x)), height: 2 * min(1, max(-1, y)))
    }

    static func backgroundPhase(elapsed: TimeInterval) -> CGFloat {
        CGFloat(max(0, elapsed).truncatingRemainder(dividingBy: backgroundCycleDuration) / backgroundCycleDuration)
    }

    static func floatOffset(elapsed: TimeInterval) -> CGFloat {
        let phase = max(0, elapsed).truncatingRemainder(dividingBy: floatCycleDuration) / floatCycleDuration
        return CGFloat(sin(phase * .pi * 2) * 8)
    }
}

/// Track in the stationary button's coordinates, never in the moving label's.
final class WelcomeMagnetTrackingView: NSView {
    var pointerChanged: ((CGPoint?) -> Void)?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pointerChanged?(bounds.contains(point) ? point : nil)
    }
    override func mouseExited(with event: NSEvent) { pointerChanged?(nil) }
}

private struct WelcomeMagnetTracker: NSViewRepresentable {
    let pointerChanged: (CGPoint?) -> Void

    func makeNSView(context: Context) -> WelcomeMagnetTrackingView {
        let view = WelcomeMagnetTrackingView()
        view.identifier = NSUserInterfaceItemIdentifier("welcome-get-started-magnet")
        view.addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .activeInActiveApp],
            owner: view, userInfo: nil))
        return view
    }

    func updateNSView(_ view: WelcomeMagnetTrackingView, context: Context) {
        view.pointerChanged = pointerChanged
    }
}

private struct WelcomeShineButton: View {
    private var motion = ElephantoMotion()
    @State private var animationStartedAt = Date()
    @State private var pull = CGSize.zero
    let action: () -> Void

    var body: some View {
        let size = WelcomeMotionAnimation.buttonSize
        let enabled = motion.enabled
        KeyboardButton(action: action) {
            HStack(spacing: 8) {
                Text("Get Started")
                    .font(.system(size: 16, weight: .semibold))
                Spacer(minLength: 0)
                Image(systemName: "arrow.right")
                    .font(.system(size: 12, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(width: size.width, height: size.height)
            .background(
                LinearGradient(colors: [Color(red: 51 / 255, green: 121 / 255, blue: 234 / 255),
                    Color(red: 24 / 255, green: 89 / 255, blue: 198 / 255)],
                    startPoint: .top, endPoint: .bottom)
            )
                // An overlay receives the label's fixed proposal. A sibling
                // GeometryReader expands the label to the welcome section.
                .overlay {
                if motion.enabled {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                        GeometryReader { proxy in
                            LinearGradient(
                                colors: [.clear, .white.opacity(0.52), .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: max(28, proxy.size.width * 0.30))
                            .rotationEffect(.degrees(-16))
                            .offset(
                                x: WelcomeShineAnimation.position(
                                    elapsed: timeline.date.timeIntervalSince(animationStartedAt)
                                ) * proxy.size.width
                            )
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(NativeLayoutMarker("welcome-get-started-magnet-artwork").allowsHitTesting(false))
            .offset(enabled ? pull : .zero)
            .animation(enabled ? .spring(response: 0.25, dampingFraction: 1) : nil, value: pull)
            // Keep the click, keyboard and accessibility geometry independent of the artwork.
            .frame(width: size.width, height: size.height)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .keepsDefaultPointerCursor()
        .customHoverHighlight(when: enabled)
        .buttonStyle(.plain)
        .elephantoKeyboardFocusable()
        .keyboardControlLabel("Get Started")
        .overlay {
            WelcomeMagnetTracker { point in
                let next = WelcomeMotionAnimation.magneticOffset(at: point, enabled: enabled)
                if pull != next { pull = next }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onChange(of: enabled) { if !$0 { pull = .zero } }
        .onDisappear { pull = .zero }
        .onAppear {
            animationStartedAt = Date()
        }
    }
}

enum WelcomeShineAnimation {
    static let startPosition: CGFloat = -1.4
    static let endPosition: CGFloat = 1.4
    static let sweepDuration: TimeInterval = 1.25
    static let pauseDuration: TimeInterval = 0.65

    static func position(elapsed: TimeInterval) -> CGFloat {
        let cycleDuration = sweepDuration + pauseDuration
        let normalizedElapsed = max(0, elapsed).truncatingRemainder(dividingBy: cycleDuration)
        guard normalizedElapsed < sweepDuration else { return endPosition }
        let progress = normalizedElapsed / sweepDuration
        return startPosition + (endPosition - startPosition) * CGFloat(progress)
    }
}

/// Treats closing the first-use flow as declining it. The app terminates and
/// no acceptance state is written, so the agreement appears again next time.
private struct FirstLaunchAccessCloseGuard: NSViewRepresentable {
    var decline: () -> Void = {
        ScheduleEditSession.shared.allowNextTerminationWithoutConfirmation()
        NSApp.terminate(nil)
    }
    func makeCoordinator() -> Coordinator { Coordinator(decline: decline) }

    func makeNSView(context: Context) -> WindowObserverView {
        let view = WindowObserverView()
        view.windowChanged = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: WindowObserverView, context: Context) {
        context.coordinator.decline = decline
        context.coordinator.attach(to: nsView.window)
    }

    static func dismantleNSView(_ nsView: WindowObserverView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class WindowObserverView: NSView {
        var windowChanged: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowChanged?(window)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var decline: () -> Void
        init(decline: @escaping () -> Void) { self.decline = decline }
        private weak var window: NSWindow?
        private weak var originalTarget: AnyObject?
        private var originalAction: Selector?
        private var originalPreventsTermination = true

        func attach(to newWindow: NSWindow?) {
            guard newWindow !== window else { return }
            detach()
            guard let newWindow else { return }
            window = newWindow
            // AppKit otherwise rejects terminate before consulting the app
            // delegate while this first-use sheet is modal. Decline and Escape
            // must be able to quit without recording any acceptance.
            originalPreventsTermination = newWindow.preventsApplicationTerminationWhenModal
            newWindow.preventsApplicationTerminationWhenModal = false
            if let closeButton = newWindow.standardWindowButton(.closeButton) {
                originalTarget = closeButton.target
                originalAction = closeButton.action
                closeButton.target = self
                closeButton.action = #selector(closeRequested(_:))
            }
        }

        func detach() {
            if let window {
                window.preventsApplicationTerminationWhenModal = originalPreventsTermination
                if let closeButton = window.standardWindowButton(.closeButton), closeButton.target === self {
                    closeButton.target = originalTarget
                    closeButton.action = originalAction
                }
            }
            self.window = nil
            originalTarget = nil
            originalAction = nil
        }

        @objc private func closeRequested(_ sender: Any?) {
            decline()
        }
    }
}

struct AgreementScrollCompletionObserver: NSViewRepresentable {
    let didChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(didChange: didChange) }

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.didAttach = { [weak coordinator = context.coordinator] scrollView in
            coordinator?.attach(to: scrollView)
        }
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        context.coordinator.didChange = didChange
        nsView.reportScrollView()
    }

    static func dismantleNSView(_ nsView: ObserverView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class ObserverView: NSView {
        var didAttach: ((NSScrollView?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reportScrollView()
        }

        func reportScrollView() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.didAttach?(self.enclosingScrollView)
            }
        }
    }

    @MainActor
    final class Coordinator {
        var didChange: (Bool) -> Void
        private weak var scrollView: NSScrollView?
        private var boundsObserver: NSObjectProtocol?

        init(didChange: @escaping (Bool) -> Void) {
            self.didChange = didChange
        }

        func attach(to newScrollView: NSScrollView?) {
            guard newScrollView !== scrollView else {
                evaluate()
                return
            }
            detach()
            guard let newScrollView else { return }
            scrollView = newScrollView
            newScrollView.contentView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: newScrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.evaluate() }
            }
            evaluate()
        }

        func detach() {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
            boundsObserver = nil
            scrollView = nil
        }

        private func evaluate() {
            guard let scrollView, let documentView = scrollView.documentView else { return }
            let visibleMaxY = scrollView.contentView.bounds.maxY
            let contentMaxY = documentView.bounds.maxY
            didChange(AgreementScrollProgress.hasReachedBottom(
                visibleMaxY: visibleMaxY,
                contentMaxY: contentMaxY
            ))
        }
    }
}

enum AgreementScrollProgress {
    static func hasReachedBottom(
        visibleMaxY: CGFloat,
        contentMaxY: CGFloat,
        tolerance: CGFloat = 10
    ) -> Bool {
        visibleMaxY >= contentMaxY - tolerance
    }
}

enum AgreementPDFRenderer {
    enum RenderingError: LocalizedError {
        case unavailable

        var errorDescription: String? {
            "Elephanto could not create the agreement PDF."
        }
    }

    static func makePDF(text plainText: String, title: String) throws -> Data {
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output as CFMutableData) else {
            throw RenderingError.unavailable
        }

        var page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let metadata: [CFString: Any] = [
            kCGPDFContextTitle: title,
            kCGPDFContextCreator: "Elephanto"
        ]
        guard let context = CGContext(
            consumer: consumer,
            mediaBox: &page,
            metadata as CFDictionary
        ) else {
            throw RenderingError.unavailable
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 10
        let text = NSAttributedString(
            string: plainText,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.black,
                .paragraphStyle: paragraph
            ]
        )
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let contentRect = CGRect(x: 54, y: 54, width: 504, height: 684)
        var offset = 0

        while offset < text.length {
            context.beginPDFPage(nil)
            let path = CGPath(rect: contentRect, transform: nil)
            let frame = CTFramesetterCreateFrame(
                framesetter,
                CFRange(location: offset, length: 0),
                path,
                nil
            )
            CTFrameDraw(frame, context)
            let visibleRange = CTFrameGetVisibleStringRange(frame)
            context.endPDFPage()
            guard visibleRange.length > 0 else { throw RenderingError.unavailable }
            offset += visibleRange.length
        }

        context.closePDF()
        return output as Data
    }
}

enum FirstLaunchTour {
    static let currentVersion = 8
    static let completedVersionKey = "completedFirstLaunchTourVersion"
    static let completedInstallationKey = "completedFirstLaunchTourInstallation"

    static let steps = [
        FirstLaunchTourStep(
            title: "Build your Elephanto Plan",
            detail: "Choose Source, Primary and an optional Secondary copy. Live mirrors changes; Snapshot copies on a schedule; Archive Only keeps dated archives. Archival Refresh runs every N days, weekly or monthly.",
            systemImage: "arrow.triangle.2.circlepath",
            color: Color(red: 0.12, green: 0.43, blue: 0.91)
        ),
        FirstLaunchTourStep(
            title: "Dashboard at a glance",
            detail: "Filter plans by status. Swipe left for Modify, Pin or Unpin, and Hide or Unhide; hiding keeps backups running. Open Tusks or Calendar. Elephanto Now runs a plan; Pause Schedule pauses automatic runs.",
            systemImage: "square.grid.2x2.fill",
            color: Color(red: 0.12, green: 0.65, blue: 0.34), swipeDemo: .dashboard
        ),
        FirstLaunchTourStep(
            title: "See your Data copied",
            detail: "Data copied shows Live and Snapshot transfer totals. Each destination and repeated copy counts. Hover over the daily chart for totals and per-plan details. “At least” marks incomplete history.",
            systemImage: "chart.bar.xaxis",
            color: Color(red: 0.12, green: 0.65, blue: 0.34)
        ),
        FirstLaunchTourStep(
            title: "Explore your storage",
            detail: "Choose a Quick Location or Change folder, then scan. Click the map to highlight; double-click a folder to explore. Back goes up one level; Home resets the view.",
            systemImage: "chart.pie.fill",
            color: Color(red: 0.12, green: 0.43, blue: 0.91)
        ),
        FirstLaunchTourStep(
            title: "Review before you clear",
            detail: "In Cache Review, read warnings and mark folders Reviewed when required. Clear selected moves eligible contents to Trash; protected folders stay blocked. Files are recoverable until you empty Trash. Apps may recreate caches.",
            systemImage: "archivebox.fill",
            color: Color(red: 0.12, green: 0.65, blue: 0.34)
        ),
        FirstLaunchTourStep(
            title: "Protect with Elephanto Secure",
            detail: "Elephanto Secure protects hidden Elephantos and Archive Protection. Set a password before hiding; enter it to reveal. Save five recovery keys. Older archives keep their original password; lost credentials cannot be recovered.",
            systemImage: "lock.shield.fill",
            color: Color(red: 0.43, green: 0.34, blue: 0.98)
        ),
        FirstLaunchTourStep(
            title: "Follow your History",
            detail: "Review runs in Activity Timeline, destination status, retention and Elephanto Config History. In Notifications, swipe left to Open Activity Timeline or Dismiss for that Elephanto. Dismissing keeps recorded history.",
            systemImage: "clock.arrow.circlepath",
            color: Color(red: 0.87, green: 0.27, blue: 0.48), swipeDemo: .notifications
        ),
        FirstLaunchTourStep(
            title: "Bring files back with Restore",
            detail: "Choose a live backup or archive. Browse folders, sort by Name or Size, then preview and select files. Restore creates a new folder; your current files stay untouched.",
            systemImage: "arrow.uturn.backward",
            color: Color(red: 0.12, green: 0.43, blue: 0.91)
        ),
        FirstLaunchTourStep(
            title: "From your menu bar",
            detail: "Click the elephant in the menu bar to check free storage, open Dashboard or Storage Explorer, and review eligible caches before moving them to Trash. Caffeinate Mac keeps your Mac awake.",
            systemImage: "menubar.rectangle",
            color: Color(red: 0.12, green: 0.43, blue: 0.91)
        ),
        FirstLaunchTourStep(
            title: "Search and arrange",
            detail: "Press Command-F to search. Right-click a sidebar icon, drag it up or down, then click Done. Personalize sounds and appearance in Preferences. Open Tour in Help and Support replays this guide.",
            systemImage: "arrow.up.arrow.down",
            color: Color(red: 0.43, green: 0.34, blue: 0.98)
        )
    ]

    static func shouldPresent(
        completedVersion: Int,
        completedInstallation: String,
        currentInstallation: String
    ) -> Bool {
        completedVersion == 0
    }
}

struct FirstLaunchTourStep {
    let title: String
    let detail: String
    let systemImage: String
    let color: Color
    var swipeDemo: FirstLaunchTourSwipeDemo.Kind? = nil
}

/// A decorative animation with no timer or task surviving the visible tour.
struct FirstLaunchTourIcon: View {
    let step: FirstLaunchTourStep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    @State private var animationStart = Date()

    static func animationEnabled(reduceMotion: Bool, isVisible: Bool,
                                 sceneIsActive: Bool, runningTests: Bool) -> Bool {
        isVisible && sceneIsActive && !reduceMotion && !runningTests
    }

    private var shouldAnimate: Bool {
        Self.animationEnabled(
            reduceMotion: reduceMotion, isVisible: isVisible,
            sceneIsActive: scenePhase == .active,
            runningTests: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        )
    }

    var body: some View {
        Group {
            if shouldAnimate {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    artwork(phase: timeline.date.timeIntervalSince(animationStart) * 2.2)
                }
            } else {
                artwork(phase: 0)
            }
        }
        .frame(width: 88, height: 88)
        .accessibilityHidden(true)
        .onAppear { animationStart = Date(); isVisible = true }
        .onDisappear { isVisible = false }
        .onChange(of: shouldAnimate) { enabled in
            if enabled { animationStart = Date() }
        }
    }

    private func artwork(phase: Double) -> some View {
        let wave = sin(phase)
        let lift = 1 - cos(phase)
        let rotation: Double = switch step.systemImage {
        case "arrow.triangle.2.circlepath": wave * 16
        case "calendar": wave * 7
        case "clock.arrow.circlepath": wave * -12
        case "arrow.uturn.backward": wave * -8
        default: wave * 3
        }
        return ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(step.color.opacity(0.12))
            Image(systemName: step.systemImage)
                .font(.system(size: 39, weight: .semibold))
                .foregroundStyle(step.color)
                .rotationEffect(.degrees(rotation))
                .scaleEffect(step.systemImage == "square.grid.2x2.fill" ? 1 + lift * 0.035 : 1)
                .offset(x: step.systemImage == "magnifyingglass" ? wave * 4 : 0,
                        y: step.systemImage == "calendar" ? -lift * 2 : 0)
            Image(systemName: "sparkle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(step.color)
                .scaleEffect(1 + lift * 0.18)
                .opacity(0.55 + lift * 0.18)
                .offset(x: 30, y: -29)
        }
    }
}

/// Sample-only swipe artwork: it never invokes app actions or changes a plan.
struct FirstLaunchTourSwipeDemo: View {
    enum Kind: String {
        case dashboard, notifications
        var actions: [(title: String, symbol: String)] {
            switch self {
            case .dashboard:
                return [("Modify Elephanto", "square.and.pencil"), ("Pin to Dashboard", "pin"), ("Hide", "eye.slash")]
            case .notifications:
                return [("Open Activity Timeline", "list.bullet.rectangle.portrait.fill"), ("Dismiss notification", "xmark")]
            }
        }
        var title: String { self == .dashboard ? "Example Elephanto" : "Example notification" }
        var summary: String {
            self == .dashboard ? "Example: swipe left for Modify Elephanto, Pin or Unpin, and Hide or Unhide."
                : "Example: swipe left for Open Activity Timeline or Dismiss notification."
        }
    }
    let kind: Kind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    @State private var animationStart = Date()
    private var motionEligible: Bool {
        !reduceMotion && scenePhase == .active
            && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    }
    private var shouldAnimate: Bool {
        FirstLaunchTourIcon.animationEnabled(reduceMotion: reduceMotion, isVisible: isVisible,
            sceneIsActive: scenePhase == .active,
            runningTests: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil)
    }
    static func revealFraction(elapsed: TimeInterval, animated: Bool) -> CGFloat {
        guard animated else { return 1 }
        let phase = max(0, elapsed).truncatingRemainder(dividingBy: 5)
        func ease(_ value: Double) -> CGFloat { CGFloat(value * value * (3 - 2 * value)) }
        if phase < 1 { return 0 }
        if phase < 2 { return ease(phase - 1) }
        if phase < 4 { return 1 }
        return 1 - ease(phase - 4)
    }
    var body: some View {
        Group {
            if shouldAnimate {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    artwork(reveal: Self.revealFraction(elapsed: timeline.date.timeIntervalSince(animationStart), animated: true))
                }
            } else { artwork(reveal: motionEligible ? 0 : 1) }
        }
        .frame(width: 440, height: 88)
        .background(NativeLayoutMarker("tour-swipe-demo-" + kind.rawValue))
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore).accessibilityLabel(kind.summary)
        .onAppear { animationStart = Date(); isVisible = true }
        .onDisappear { isVisible = false }
        .onChange(of: shouldAnimate) { enabled in if enabled { animationStart = Date() } }
    }
    private func artwork(reveal: CGFloat) -> some View {
        VStack(spacing: 6) {
            ZStack(alignment: .trailing) {
                HStack(spacing: 0) {
                    ForEach(Array(kind.actions.enumerated()), id: \.offset) { index, action in
                        VStack(spacing: 3) {
                            Image(systemName: action.symbol).font(.system(size: 12, weight: .semibold))
                            Text(action.title).font(.system(size: 10)).multilineTextAlignment(.center)
                        }.foregroundStyle(.white).frame(width: 80, height: 62)
                            .background(NativeLayoutMarker("tour-swipe-action-" + kind.rawValue + "-" + String(index)))
                    }
                }
                HStack(spacing: 8) {
                    Image(systemName: kind == .dashboard ? "folder" : "bell")
                        .font(.system(size: 17)).foregroundStyle(Color.accentColor)
                    Text(kind.title).font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 0)
                }.padding(.horizontal, 12).frame(maxWidth: .infinity).frame(height: 62)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .offset(x: -CGFloat(kind.actions.count) * 80 * reveal)
            }
            .frame(height: 62)
            .background(LinearGradient(colors: [Color(red: 0.04, green: 0.28, blue: 0.72),
                                                Color(red: 0.03, green: 0.18, blue: 0.52)],
                                       startPoint: .leading, endPoint: .trailing))
            .compositingGroup()
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .background(NativeLayoutMarker("tour-swipe-demo-row-" + kind.rawValue))
            HStack(spacing: 8) {
                Image(systemName: "arrow.left").offset(x: (1 - reveal) * 12)
                    .frame(width: 28, alignment: .leading).clipped()
                    .background(NativeLayoutMarker("tour-swipe-arrow-slot-" + kind.rawValue))
                Text("Swipe left for options")
                    .background(NativeLayoutMarker("tour-swipe-caption-" + kind.rawValue))
            }.font(.system(size: 11)).foregroundStyle(ElephantoSecondaryText())
        }
    }
}

enum FirstLaunchTourLayout {
    static let width: CGFloat = 560
    static let height: CGFloat = 440
    static let titleHeight: CGFloat = 24
    static let descriptionHeight: CGFloat = 112
}

struct FirstLaunchTourView: View {
    @State private var selectedStep = 0
    let finish: () -> Void
    let skip: () -> Void

    private let steps = FirstLaunchTour.steps

    init(initialStep: Int = 0, finish: @escaping () -> Void, skip: @escaping () -> Void) {
        _selectedStep = State(initialValue: min(max(initialStep, 0), FirstLaunchTour.steps.count - 1))
        self.finish = finish
        self.skip = skip
    }

    var body: some View {
        let step = steps[selectedStep]
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 24, height: 24)
                            .background(NativeLayoutMarker("tour-header-icon"))
                            .accessibilityHidden(true)
                        Text("Quick Tour")
                            .font(.title2.weight(.bold))
                            .background(NativeLayoutMarker("tour-header-title"))
                    }
                    Text("Back up, explore, restore and personalize.")
                        .foregroundStyle(ElephantoSecondaryText())
                }
                Spacer()
                KeyboardButton("Skip Tour", systemImage: "forward.end") {
                    ElephantoSoundPlayer.playSelected()
                    skip()
                }
                    .customHoverHighlight()
                    .buttonStyle(ElephantoDialogActionStyle(prominent: false, shinyHoverMarker: "tour-skip-hover"))
                    .elephantoKeyboardFocusable()
                    .quickHelp("Close the tour. You can open it again from Help and Support.")
            }
            .padding(20)
            .elephantoBalancedGlass(tint: .blue, surface: .band)

            ElephantoSectionDivider()

            VStack(spacing: 12) {
                Group {
                    if let demo = step.swipeDemo { FirstLaunchTourSwipeDemo(kind: demo) }
                    else { FirstLaunchTourIcon(step: step) }
                }
                .id(selectedStep)
                .background(NativeLayoutMarker("tour-artwork-slot"))

                VStack(spacing: 7) {
                    Text(step.title)
                        .font(.title2.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .frame(height: FirstLaunchTourLayout.titleHeight)
                        .background(NativeLayoutMarker("tour-title-slot"))
                    Text(step.detail)
                        .font(.body)
                        .foregroundStyle(ElephantoSecondaryText())
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(NativeLayoutMarker("tour-description-text"))
                        .frame(maxWidth: .infinity)
                        .frame(height: FirstLaunchTourLayout.descriptionHeight, alignment: .top)
                        .background(NativeLayoutMarker("tour-description-slot"))
                }
                .frame(maxWidth: 440)

                HStack(spacing: 7) {
                    ForEach(steps.indices, id: \.self) { index in
                        Capsule()
                            .fill(index == selectedStep ? step.color : Color.secondary.opacity(0.24))
                            .frame(width: index == selectedStep ? 22 : 7, height: 7)
                            .overlay(ElephantoBalancedGlass(tint: step.color, radius: 3.5, surface: .band).clipShape(Capsule(style: .circular)))
                    }
                }
                .frame(height: 7)
                .background(NativeLayoutMarker("tour-progress-slot"))
                .accessibilityElement(children: .ignore)
                .keyboardControlLabel("Tour step \(selectedStep + 1) of \(steps.count)")
            }
            .animation(nil, value: selectedStep)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 20).padding(.vertical, 14)

            ElephantoSectionDivider()

            HStack {
                KeyboardButton("Back", systemImage: "chevron.left") {
                    ElephantoSoundPlayer.playSelected()
                    selectedStep = max(0, selectedStep - 1)
                }
                .customHoverHighlight()
                .buttonStyle(ElephantoDialogActionStyle(prominent: false, shinyHoverMarker: "tour-back-hover"))
                .elephantoKeyboardFocusable()
                .disabled(selectedStep == 0)

                Spacer()

                Text("\(selectedStep + 1) of \(steps.count)")
                    .font(.callout)
                    .foregroundStyle(ElephantoSecondaryText())

                Spacer()

                KeyboardButton(selectedStep == steps.count - 1 ? "Finish" : "Next", systemImage: selectedStep == steps.count - 1 ? "checkmark" : "chevron.right") {
                    ElephantoSoundPlayer.playSelected()
                    if selectedStep == steps.count - 1 {
                        finish()
                    } else {
                        selectedStep += 1
                    }
                }
                .customHoverHighlight()
                .buttonStyle(ElephantoDialogActionStyle(prominent: true, shinyHoverMarker: "tour-next-finish-hover"))
                .elephantoKeyboardFocusable()
                .keyboardShortcut(.defaultAction)
            }
            .padding(20)
            .elephantoBalancedGlass(tint: .blue)
        }
        .frame(width: FirstLaunchTourLayout.width, height: FirstLaunchTourLayout.height)
        .environment(\.elephantoNativeModalHoverScope, true)
        .accessibilityElement(children: .contain)
        .keyboardNavigationScope {
            ElephantoSoundPlayer.playSelected()
            skip()
        }
    }
}


/// One presentation policy for saved plan identities. It never changes a plan,
/// its runtime lifecycle, or its persisted hidden membership.
enum ElephantoPlanPresentationVisibility {
    static func isVisible(id: String, hiddenIDs: Set<String>, showHidden: Bool) -> Bool {
        showHidden || !hiddenIDs.contains(id)
    }
    static func visibleIDs(savedIDs: [String], hiddenIDs: Set<String>, showHidden: Bool) -> [String] {
        savedIDs.filter { isVisible(id: $0, hiddenIDs: hiddenIDs, showHidden: showHidden) }
    }
    static func allSavedPlansAreHidden(savedIDs: [String], hiddenIDs: Set<String>, showHidden: Bool) -> Bool {
        !savedIDs.isEmpty && visibleIDs(savedIDs: savedIDs, hiddenIDs: hiddenIDs, showHidden: showHidden).isEmpty
    }
    static func requiresSavedPlanRecovery(savedIDs: [String], selectedID: String?, hiddenIDs: Set<String>,
                                          showHidden: Bool, isNewDraft: Bool) -> Bool {
        guard !isNewDraft else { return false }
        if allSavedPlansAreHidden(savedIDs: savedIDs, hiddenIDs: hiddenIDs, showHidden: showHidden) { return true }
        guard let selectedID, savedIDs.contains(selectedID) else { return false }
        return !isVisible(id: selectedID, hiddenIDs: hiddenIDs, showHidden: showHidden)
    }
}

extension RemindersContentView {
    func isPlanVisibleInPresentation(id: String) -> Bool {
        ElephantoPlanPresentationVisibility.isVisible(id: id,
            hiddenIDs: DashboardPlanVisibility.ids(dashboardHiddenPlanIDs), showHidden: dashboardShowHiddenElephantos)
    }
    var presentationVisibleSchedules: [InstalledSchedule] {
        controller.installedSchedules.filter { isPlanVisibleInPresentation(id: $0.id) }
    }
    var presentationVisiblePlanIDs: Set<String> { Set(presentationVisibleSchedules.map(\.id)) }
    var presentationHiddenPlanCount: Int {
        controller.installedSchedules.filter { !isPlanVisibleInPresentation(id: $0.id) }.count
    }
    var allSavedPlansAreHiddenInPresentation: Bool {
        ElephantoPlanPresentationVisibility.allSavedPlansAreHidden(savedIDs: controller.installedSchedules.map(\.id),
            hiddenIDs: DashboardPlanVisibility.ids(dashboardHiddenPlanIDs), showHidden: dashboardShowHiddenElephantos)
    }
    var selectedPlanIsVisibleInPresentation: Bool {
        guard let id = controller.selectedScheduleID else { return false }
        return presentationVisiblePlanIDs.contains(id)
    }
    var selectedSavedPlanIsHiddenInPresentation: Bool {
        guard let id = controller.selectedScheduleID,
              controller.installedSchedules.contains(where: { $0.id == id }) else { return false }
        return !isPlanVisibleInPresentation(id: id)
    }
    var presentationVisibilityKey: String {
        [dashboardHiddenPlanIDs, String(dashboardShowHiddenElephantos)]
            .joined(separator: "|") + "|" + controller.installedSchedules.map(\.id).joined(separator: "|")
    }
    /// Move a clean, idle presentation selection only. Unsaved edits remain in
    /// memory; the filtered selector keeps the ordinary Save/Discard/Cancel flow.
    func reconcilePlanPresentationSelection() {
        if !controller.isNewElephantoPlan, selectedSavedPlanIsHiddenInPresentation,
           !controller.hasUnsavedScheduleChanges, !controller.isWorking,
           let first = presentationVisibleSchedules.first {
            _ = controller.selectSchedule(id: first.id)
        }
        if selection == .restore, !restoreBrowserModel.isExternalArchive, !restoreBrowserModel.isRestoring,
           !controller.hasUnsavedScheduleChanges, !controller.isWorking, !presentationVisibleSchedules.isEmpty,
           let id = restoreBrowserModel.selectedPlanID, !isPlanVisibleInPresentation(id: id) {
            restoreBrowserModel.reload(plans: presentationVisibleSchedules)
        }
    }
    func hiddenPlansRecoveryContent(width: CGFloat, allowsPlanSelection: Bool) -> some View {
        VStack(alignment: .leading, spacing: ElephantoPageLayout.sectionSpacing) {
            HiddenElephantoPlansNotice(count: presentationHiddenPlanCount, width: width,
                newPlanEnabled: !controller.isWorking, showHidden: {
                    requestShowingHiddenElephantos()
                }, addNew: {
                    beginNewElephantoPlan(confirmUnsavedChanges: true)
                })
            if allowsPlanSelection, !presentationVisibleSchedules.isEmpty {
                ScheduleFolderSelector(controller: controller, allowedPlanIDs: presentationVisiblePlanIDs,
                    accessibilityTitle: "Available visible Elephantos", accentColor: appAccent)
                Text("Choose a visible Elephanto, or show hidden Elephantos to return to your previous selection. Unsaved changes are kept.")
                    .font(.system(size: 12)).foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativeLayoutMarker("hidden-plans-page-recovery"))
    }
}

/// Saved-plan pages share one contained recovery panel without altering visibility policy.
struct HiddenElephantoPlansNotice: View {
    let count: Int
    let width: CGFloat
    var newPlanEnabled = true
    let showHidden: () -> Void
    let addNew: () -> Void
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let horizontal = width >= 900
        let layout = horizontal ? AnyLayout(HStackLayout(alignment: .center, spacing: 20))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
        layout {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(accentTheme.foreground(for: scheme))
                    .frame(width: 46, height: 46)
                    .elephantoBalancedGlass(tint: accentTheme.fill(for: scheme), radius: 12, surface: .icon)
                    .background(accentTheme.subtleSurface(for: scheme), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                    .background(NativeLayoutMarker("hidden-plans-page-symbol"))
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(count.formatted()) hidden \(count == 1 ? "Elephanto" : "Elephantos")")
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.primary)
                        .background(NativeLayoutMarker("hidden-plans-page-title"))
                    Text(count == 1
                        ? "Your plan is still saved. Show it here, or add a new Elephanto."
                        : "Your plans are still saved. Show them here, or add a new Elephanto.")
                        .font(.system(size: 12)).foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxWidth: .infinity, alignment: .leading)
            actions
                .frame(maxWidth: horizontal ? nil : .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .elephantoBalancedGlass(tint: accentTheme.fill(for: scheme), radius: 13)
        .background {
            RoundedRectangle(cornerRadius: 13)
                .fill(scheme == .dark ? Color(red: 0.10, green: 0.13, blue: 0.18) : .white)
                .overlay(RoundedRectangle(cornerRadius: 13)
                    .strokeBorder(accentTheme.border(for: scheme).opacity(scheme == .dark ? 0.30 : 0.20)))
        }
        .background(NativeLayoutMarker("hidden-plans-page-notice"))
    }

    private var actions: some View {
        let narrow = width < 480
        let layout = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        return layout {
            KeyboardButton(action: showHidden) {
                Label("Show hidden Elephantos", systemImage: "eye")
                    .lineLimit(1).frame(maxWidth: narrow ? .infinity : nil)
            }
            .buttonStyle(HiddenPlansRecoveryActionStyle(primary: true)).elephantoKeyboardFocusable()
            .keyboardControlLabel("Show hidden Elephantos")
            .background(NativeLayoutMarker("hidden-plans-page-reveal-action"))
            KeyboardButton(action: addNew) {
                Label("Add New Elephanto", systemImage: "folder.badge.plus")
                    .lineLimit(1).frame(maxWidth: narrow ? .infinity : nil)
            }
            .buttonStyle(HiddenPlansRecoveryActionStyle(primary: false)).elephantoKeyboardFocusable()
            .keyboardControlLabel("Add New Elephanto")
            .disabled(!newPlanEnabled)
            .background(NativeLayoutMarker("hidden-plans-page-add-new-action"))
        }.background(NativeLayoutMarker("hidden-plans-page-actions"))
    }
}

private struct HiddenPlansRecoveryActionStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(primary ? accentTheme.onFill(for: scheme) : accentTheme.foreground(for: scheme))
            .padding(.horizontal, 12).frame(minHeight: 35)
            .elephantoBalancedGlass(tint: accentTheme.fill(for: scheme), radius: 8)
            .background(primary ? accentTheme.fill(for: scheme) : accentTheme.subtleSurface(for: scheme),
                in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(accentTheme.border(for: scheme).opacity(primary ? 0.70 : 0.28)))
            .brightness(configuration.isPressed ? -0.05 : 0)
            .opacity(enabled ? 1 : 0.42)
            .elephantoClickableShape(cornerRadius: 8)
    }
}
