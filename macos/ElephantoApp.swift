import SwiftUI
import AppKit
import Foundation
import UserNotifications
import Darwin

// Application entry point only. See ARCHITECTURE.md for the source map.

// MARK: - Application entry point

/// Gate the menu action itself as well as its advertised Command-F equivalent.
/// Preserve Return/menu clicks and accessibility activation without treating
/// an Option-F key event as a Search command.
@MainActor
enum ElephantoSearchCommand {
    @discardableResult
    static func perform() -> Bool { perform(event: NSApp.currentEvent) }

    @discardableResult
    static func perform(event: NSEvent?) -> Bool {
        if let event, event.type == .keyDown,
           event.keyCode == 3 || event.charactersIgnoringModifiers?.lowercased() == "f" {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard modifiers == .command else { return false }
        }
        ElephantoSoundPlayer.playSelected()
        NotificationCenter.default.post(name: .elephantoFocusSearch, object: nil)
        return true
    }
}

/// Website navigation follows the app's identity and channel. QA/Development
/// bundles can inherit Release metadata, so only the production identity and
/// production channel together may open the production website.
enum ElephantoHelpLinks {
    static func destinations(bundleIdentifier: String?, updateChannel: String?)
        -> (help: String, support: String, donate: String, policies: String, releases: String) {
        let production = bundleIdentifier == "com.harishchandu.elephanto"
            && updateChannel == "production"
        let base = production ? "https://elephantoapp.com" : "https://test.elephantoapp.com"
        return (base + "/support#topics", base + "/support", base + "/#donate", base + "/support#policies", base + "/release-notes")
    }

    private static var current: (help: String, support: String, donate: String, policies: String, releases: String) {
        destinations(bundleIdentifier: Bundle.main.bundleIdentifier,
            updateChannel: Bundle.main.object(forInfoDictionaryKey: "ElephantoUpdateChannel") as? String)
    }

    static var help: String { current.help }
    static var support: String { current.support }
    static var donate: String { current.donate }
    static var policies: String { current.policies }
    static var releases: String { current.releases }
}

/// AppKit otherwise appends CFBundleVersion as a second customer-facing number.
enum ElephantoAboutPanel {
    static func options(versionLabel: String) -> [NSApplication.AboutPanelOptionKey: Any] {
        [.applicationVersion: versionLabel, .version: ""]
    }
}

enum ElephantoWindowMetrics {
    /// Keep the original page canvas and reserve a stable lane beyond its right margin.
    static let originalWidth: CGFloat = 924
    static let scrollbarLaneWidth: CGFloat = 17
    static let defaultWidth = originalWidth + scrollbarLaneWidth

    static func fittedWidth(visibleWidth: CGFloat) -> CGFloat {
        min(defaultWidth, max(originalWidth, visibleWidth.rounded(.down)))
    }

    static let defaultHeight: CGFloat = 848
}

enum ElephantoCommandAccess {
    static func isEnabled(
        isolatedUITestHome: URL? = nil,
        eulaAccepted: Bool = false
    ) -> Bool {
        if isolatedUITestHome != nil { return true }
        return eulaAccepted
    }
}

enum PendingUpdatePresentationPolicy {
    static let dashboardSettleDuration: TimeInterval = 1

    static func remainingDashboardDelay(elapsed: TimeInterval) -> TimeInterval {
        max(0, dashboardSettleDuration - max(0, elapsed))
    }

    static func canPresent(welcomeCompleted: Bool, agreementAccepted: Bool,
                           tourRequired: Bool, dashboardVisible: Bool,
                           runningTests: Bool = false) -> Bool {
        !runningTests && welcomeCompleted && agreementAccepted && !tourRequired && dashboardVisible
    }
}

@main
struct ElephantoApp: App {
    @NSApplicationDelegateAdaptor(ElephantoAppDelegate.self) private var appDelegate
    @ObservedObject private var updates = AppUpdateChecker.shared
    @AppStorage("appearanceMode") private var appearanceMode = AppAppearance.defaultAppearance.rawValue
    @AppStorage(ElephantoEULAAcceptance.receiptKey) private var acceptedEULAReceipt = Data()

    private var appCommandsAreEnabled: Bool {
        ElephantoCommandAccess.isEnabled(
            isolatedUITestHome: RemindersContentView.isolatedUITestHome(
                environment: ProcessInfo.processInfo.environment
            ),
            eulaAccepted: ElephantoEULAAcceptance.isAccepted(acceptedEULAReceipt)
        )
    }

    init() {
        // Offscreen QA must never activate over the user's working application.
        // This mode is available only to an injected XCTest host.
        let environment = ProcessInfo.processInfo.environment
        if environment["XCTestConfigurationFilePath"] != nil,
           environment["ELEPHANTO_BACKGROUND_QA"] == "1" {
            NSApplication.shared.setActivationPolicy(.prohibited)
        }
        AppInstanceLifetime.enforceBeforeDispatch()
        if UpdateInstaller.runHelperIfRequested() {
            Darwin.exit(EXIT_SUCCESS)
        }
        // Prevent macOS from creating the tab overview and its empty plus placeholder.
        NSWindow.allowsAutomaticWindowTabbing = false
        DispatchQueue.main.async { removeWindowTabMenuItems() }
    }

    var body: some Scene {
        Window(QAProfiles.enabled ? "Elephanto QA" : DevelopmentSchedules.enabled ? "Elephanto Development" : "Elephanto", id: "main") {
            RemindersContentView()
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if (DevelopmentSchedules.enabled || QAProfiles.enabled)
                        && !(QAProfiles.enabled && Bundle.main.object(forInfoDictionaryKey: "ElephantoPresentationCapture") as? Bool == true) {
                        Text(QAProfiles.enabled ? "QA · Isolated test profile · Use disposable backup folders"
                             : "Development · Separate test plans · Use disposable backup folders")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                            .background(.regularMaterial)
                    }
                }
                .modifier(ElephantoMainWindowContent())
        }
            // Keep the app at the user's reference size, with fullscreen disabled.
            .defaultSize(width: ElephantoWindowMetrics.defaultWidth,
                         height: ElephantoWindowMetrics.defaultHeight)
            .defaultPosition(.center)
            .windowResizability(.contentSize)
            // Keep native window controls but hide the automatic movable window title.
            .windowToolbarStyle(.unified(showsTitle: false))
            // Apply this after the toolbar style so the app surface remains
            // extended behind the native traffic lights.
            .windowStyle(.hiddenTitleBar)
            .commands {
                CommandGroup(replacing: .appInfo) {
                    Button("About \(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Elephanto")") {
                        ElephantoSoundPlayer.playSelected()
                        NSApp.orderFrontStandardAboutPanel(options: ElephantoAboutPanel.options(versionLabel: updates.versionLabel))
                    }
                }
                CommandGroup(replacing: .systemServices) {}
                // Remove resizing commands for the fixed-size scene.
                CommandGroup(replacing: .windowSize) {}
                if DevelopmentSchedules.enabled {
                    CommandMenu("Development") {
                        #if ELEPHANTO_DEV_UPDATE_PREVIEW
                        Button("Preview Update Dialog…") {
                            updates.presentDevelopmentUpdatePreview()
                        }
                        .disabled(updates.isBusy || !appCommandsAreEnabled)
                        Divider()
                        #endif
                        Button("Open Development Data") {
                            ElephantoSoundPlayer.playSelected()
                            try? FileManager.default.createDirectory(at: BackupPaths.home, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(BackupPaths.home)
                        }
                    }
                }

                CommandGroup(after: .textEditing) {
                    Divider()
                    Button("Search Elephanto") {
                        ElephantoSearchCommand.perform()
                    }
                    .keyboardShortcut("f", modifiers: .command)
                    .disabled(!appCommandsAreEnabled)
                }

                CommandMenu("Appearance") {
                    ForEach(AppAppearance.allCases) { appearance in
                        Button {
                            ElephantoSoundPlayer.playSelected()
                            appearanceMode = appearance.rawValue
                        } label: {
                            HStack(spacing: 4) {
                                if appearanceMode == appearance.rawValue {
                                    Image(systemName: "checkmark")
                                        .frame(width: 16, height: 16)
                                } else {
                                    Color.clear.frame(width: 16, height: 16)
                                }
                                Image(systemName: appearance.symbol)
                                    .frame(width: 16, height: 16)
                                Text("  \(appearance.title)")
                            }
                        }
                        // Appearance is a reading/accessibility choice, available
                        // while reviewing the license before accepting app use.
                    }
                }

                CommandGroup(replacing: .help) {
                    Button {
                        ElephantoSoundPlayer.playSelected()
                        Task { await updates.checkAndPresent() }
                    } label: {
                        Label("Check for Updates…", systemImage: "arrow.down.circle.fill")
                            .labelStyle(.titleAndIcon)
                    }
                    .disabled(updates.isBusy || !appCommandsAreEnabled)
                    Divider()

                    Button {
                        ElephantoSoundPlayer.playSelected()
                        openWebPage(ElephantoHelpLinks.help)
                    } label: {
                        Label("Elephanto Support", systemImage: "book.fill")
                            .labelStyle(.titleAndIcon)
                    }
                    .keyboardShortcut("?", modifiers: .command)
                    .disabled(!appCommandsAreEnabled)

                    Button {
                        ElephantoSoundPlayer.playSelected()
                        openWebPage(ElephantoHelpLinks.releases)
                    } label: {
                        Label("Releases", systemImage: "doc.text")
                            .labelStyle(.titleAndIcon)
                    }
                    .disabled(!appCommandsAreEnabled)

                    Button {
                        ElephantoSoundPlayer.playSelected()
                        openWebPage(ElephantoHelpLinks.donate)
                    } label: {
                        Label("Donate", systemImage: "heart.fill")
                            .labelStyle(.titleAndIcon)
                    }
                    .disabled(!appCommandsAreEnabled)

                }
            }
    }

    private func openWebPage(_ address: String) {
        guard let url = URL(string: address) else { return }
        NSWorkspace.shared.open(url)
    }
}

/// Background callbacks belong to the application, not to a window-producing scene.
final class ElephantoAppDelegate: NSObject, NSApplicationDelegate {
    var deliverNotification: (URL) -> Void = NotificationBridge.deliver(from:)
    private var workerFeedbackObserver: NSObjectProtocol?
    private var dockWindowObservers: [NSObjectProtocol] = []

    /// Keep foreground operations alive without leaving a windowless app in the Dock.
    /// The scheduler has its own background-only executable and is unaffected.
    func updateDockPresence(hasUserWindows: Bool,
                            apply: (NSApplication.ActivationPolicy) -> Void) {
        apply(hasUserWindows ? .regular : .accessory)
    }

    private func observeDockWindows() {
        let environment = ProcessInfo.processInfo.environment
        guard !(environment["XCTestConfigurationFilePath"] != nil && environment["ELEPHANTO_BACKGROUND_QA"] == "1") else { return }
        guard dockWindowObservers.isEmpty else { return }
        let center = NotificationCenter.default
        dockWindowObservers.append(center.addObserver(forName: NSWindow.willCloseNotification,
                                                      object: nil, queue: .main) { [weak self] notice in
            guard let closing = notice.object as? NSWindow else { return }
            DispatchQueue.main.async {
                let hasWindows = NSApp.windows.contains {
                    $0 !== closing && !($0 is NSPanel) && ($0.isVisible || $0.isMiniaturized)
                }
                self?.updateDockPresence(hasUserWindows: hasWindows) { NSApp.setActivationPolicy($0) }
            }
        })
        dockWindowObservers.append(center.addObserver(forName: NSWindow.didBecomeMainNotification,
                                                      object: nil, queue: .main) { [weak self] notice in
            guard let window = notice.object as? NSWindow, !(window is NSPanel) else { return }
            self?.updateDockPresence(hasUserWindows: true) { NSApp.setActivationPolicy($0) }
        })
    }

    static func reopenActivationPolicy(environment: [String: String]) -> NSApplication.ActivationPolicy {
        if environment["XCTestConfigurationFilePath"] != nil, environment["ELEPHANTO_BACKGROUND_QA"] == "1" {
            return .prohibited
        }
        return .regular
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let policy = Self.reopenActivationPolicy(environment: ProcessInfo.processInfo.environment)
        sender.setActivationPolicy(policy)
        return policy == .regular
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Closing a window must not interrupt a foreground cleanup or manual
        // transfer. The window observer removes the otherwise misleading Dock item.
        false
    }

    func observeWorkerFeedback(ownerURL: URL = Bundle.main.bundleURL) {
        guard workerFeedbackObserver == nil else { return }
        workerFeedbackObserver = DistributedNotificationCenter.default().addObserver(
            forName: WorkerNotificationRoute.notificationName,
            object: ownerURL.resolvingSymlinksInPath().standardizedFileURL.path,
            queue: .main
        ) { [weak self] notification in
            guard let callback = notification.userInfo?["callback"] as? String,
                  let url = URL(string: callback),
                  url.scheme == "elephanto", url.host == "notification" else { return }
            self?.deliverNotification(url)
        }
    }

    deinit {
        dockWindowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        if let workerFeedbackObserver {
            DistributedNotificationCenter.default().removeObserver(workerFeedbackObserver)
        }
    }

    private var hasHandledLaunchSound = false
    private var hasRegisteredLaunchObservers = false
    private var dashboardVisibleForUpdate = false
    private var dashboardVisibleSinceUptime: TimeInterval?
    private var pendingInstallationResultTask: Task<Void, Never>?

    func applicationWillFinishLaunching(_ notification: Notification) {
        observeWorkerFeedback()
        registerLaunchObservers()
        let appURL = Bundle.main.bundleURL
        guard ElephantoLaunchLocation.isOnMountedVolume(appURL) else { return }

        let installed = ElephantoLaunchLocation.installedCopyExists(
            appName: appURL.lastPathComponent,
            applicationsDirectories: ElephantoLaunchLocation.applicationsDirectories
        )
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = installed ? "Elephanto is already installed" : "Install Elephanto in Applications"
        alert.informativeText = installed
            ? "Quit the installed copy, then drag this Elephanto.app onto Applications and choose Replace."
            : "Drag Elephanto.app onto the Applications folder before opening it."
        alert.addButton(withTitle: "OK")
        _ = ScheduleConfirmationWindow.runCentered(alert)
        NSApp.terminate(nil)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let environment = ProcessInfo.processInfo.environment
        if environment["XCTestConfigurationFilePath"] == nil { observeDockWindows() }
        guard environment["XCTestConfigurationFilePath"] == nil,
              RemindersContentView.isolatedUITestHome(environment: environment) == nil else {
            return
        }
        NotificationBridge.refreshPresentationAfterUpgrade(
            appURL: Bundle.main.bundleURL,
            releaseIdentifier: Bundle.main.releaseIdentifier,
            defaults: .standard
        ) { appURL in
            LSRegisterURL(appURL as CFURL, true)
        } removeDeliveredNotifications: {
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        }
        DispatchQueue.main.async {
            self.schedulePendingInstallationResultIfReady()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        playLaunchSoundIfReady()
    }

    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ScheduleEditSession.shared.confirmBeforeClosing() ? .terminateNow : .terminateCancel
    }

    private func registerLaunchObservers() {
        guard !hasRegisteredLaunchObservers else { return }
        hasRegisteredLaunchObservers = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(firstLaunchWelcomePresented),
            name: .elephantoFirstLaunchWelcomePresented,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(eulaAccepted),
            name: .elephantoEULAAccepted,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(firstLaunchTourCompleted),
            name: .elephantoFirstLaunchTourCompleted,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(dashboardReadyForUpdate),
            name: .elephantoDashboardReadyForUpdate,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(dashboardHiddenForUpdate),
            name: .elephantoDashboardHiddenForUpdate,
            object: nil
        )
    }

    @MainActor
    @objc private func firstLaunchWelcomePresented(_ notification: Notification) {
        // The Welcome view owns playback so the cue starts with the visible artwork.
        // Mark this launch handled to prevent agreement/tour completion from replaying it.
        hasHandledLaunchSound = true
    }

    @MainActor
    @objc private func eulaAccepted(_ notification: Notification) {
        playLaunchSoundIfReady()
        schedulePendingInstallationResultIfReady()
    }

    @MainActor
    @objc private func firstLaunchTourCompleted(_ notification: Notification) {
        schedulePendingInstallationResultIfReady()
    }

    @MainActor
    @objc private func dashboardReadyForUpdate(_ notification: Notification) {
        if !dashboardVisibleForUpdate {
            dashboardVisibleSinceUptime = ProcessInfo.processInfo.systemUptime
        }
        dashboardVisibleForUpdate = true
        schedulePendingInstallationResultIfReady()
    }

    @MainActor
    @objc private func dashboardHiddenForUpdate(_ notification: Notification) {
        dashboardVisibleForUpdate = false
        dashboardVisibleSinceUptime = nil
        pendingInstallationResultTask?.cancel()
        pendingInstallationResultTask = nil
    }

    @MainActor
    private func schedulePendingInstallationResultIfReady() {
        guard dashboardVisibleForUpdate,
              UserDefaults.standard.string(forKey: UpdateInstaller.pendingResultKey) != nil else {
            return
        }
        pendingInstallationResultTask?.cancel()
        let uptime = ProcessInfo.processInfo.systemUptime
        let elapsed = uptime - (dashboardVisibleSinceUptime ?? uptime)
        let delay = PendingUpdatePresentationPolicy.remainingDashboardDelay(elapsed: elapsed)
        pendingInstallationResultTask = Task { @MainActor [weak self] in
            if delay > 0 {
                do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                catch { return }
            }
            guard !Task.isCancelled, let self else { return }
            self.pendingInstallationResultTask = nil
            self.presentPendingInstallationResultIfReady()
        }
    }

    @MainActor
    private func presentPendingInstallationResultIfReady() {
        let defaults = UserDefaults.standard
        let environment = ProcessInfo.processInfo.environment
        let runningTests = environment["XCTestConfigurationFilePath"] != nil
            || RemindersContentView.isolatedUITestHome(environment: environment) != nil
        let currentInstallation = FirstLaunchWelcome.currentInstallationIdentifier()
        let tourRequired = FirstLaunchTour.shouldPresent(
            completedVersion: defaults.integer(forKey: FirstLaunchTour.completedVersionKey),
            completedInstallation: defaults.string(
                forKey: FirstLaunchTour.completedInstallationKey
            ) ?? "",
            currentInstallation: currentInstallation
        )
        guard PendingUpdatePresentationPolicy.canPresent(
            welcomeCompleted: !FirstLaunchWelcome.shouldPresent(
                completedInstallation: defaults.string(
                    forKey: FirstLaunchWelcome.completedInstallationKey
                ) ?? "",
                currentInstallation: currentInstallation
            ),
            agreementAccepted: AppLaunchSound.agreementIsAccepted(defaults: defaults),
            tourRequired: tourRequired,
            dashboardVisible: dashboardVisibleForUpdate,
            runningTests: runningTests
        ) else { return }
        AppUpdateChecker.shared.presentPendingInstallationResult()
    }

    @MainActor
    private func playLaunchSoundIfReady() {
        guard !hasHandledLaunchSound else { return }
        let defaults = UserDefaults.standard
        guard AppLaunchSound.agreementIsAccepted(
            defaults: defaults
        ) else { return }
        hasHandledLaunchSound = true
        guard AppLaunchSound.shouldPlay(
            appURL: Bundle.main.bundleURL,
            defaults: defaults
        ) else { return }
        ElephantoSoundPlayer.playLaunch()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            deliverNotification(url)
        }
    }
}

private extension Bundle {
    var releaseIdentifier: String {
        let version = object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        return "\(version)-\(build)"
    }
}

enum ElephantoLaunchLocation {
    /// Only the stable installed release may own the user's automatic backups.
    /// Opening an Xcode product, DMG, Trash or retained backup copy must never
    /// redirect launchd to an executable that may disappear on the next cleanup.
    static func canManageBackgroundSchedules(
        appURL: URL,
        bundleIdentifier: String?,
        applicationsDirectories: [URL] = applicationsDirectories
    ) -> Bool {
        guard bundleIdentifier == "com.harishchandu.elephanto",
              appURL.pathExtension.lowercased() == "app" else { return false }
        let parent = appURL.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent()
        return applicationsDirectories.contains {
            $0.resolvingSymlinksInPath().standardizedFileURL.path == parent.path
        }
    }

    static var applicationsDirectories: [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]
    }

    static func isOnMountedVolume(_ appURL: URL) -> Bool {
        let path = appURL.resolvingSymlinksInPath().standardizedFileURL.path
        return path == "/Volumes" || path.hasPrefix("/Volumes/")
    }

    static func installedCopyExists(
        appName: String,
        applicationsDirectories: [URL],
        fileExists: (String) -> Bool = FileManager.default.fileExists(atPath:)
    ) -> Bool {
        applicationsDirectories.contains {
            fileExists($0.appendingPathComponent(appName, isDirectory: true).path)
        }
    }
}
