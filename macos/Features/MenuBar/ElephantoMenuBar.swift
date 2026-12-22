import SwiftUI
import AppKit
import os

// MARK: - Menu bar

@MainActor
final class ElephantoMenuRoute: ObservableObject {
    enum Destination: Equatable { case dashboard, createPlan, explorer, settings }
    static let shared = ElephantoMenuRoute()
    @Published private(set) var revision = UUID()
    private var pending: Destination?
    func request(_ destination: Destination) { pending = destination; revision = UUID() }
    func consume() -> Destination? { defer { pending = nil }; return pending }

    static func navigate(_ destination: Destination, openMain: @escaping @MainActor () -> Void) {
        // Let the status item finish handling/dismissing this key event before
        // making the destination window key. Otherwise popover focus restoration
        // can supersede the synchronous key-window request.
        DispatchQueue.main.async {
            shared.request(destination)
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) {
                if window.isMiniaturized { window.deminiaturize(nil) }
                window.makeKeyAndOrderFront(nil)
            } else {
                openMain()
            }
        }
    }
}

enum ElephantoMenuShortcut: String {
    case dashboard = "1", createPlan = "2", explorer = "3", stopCaffeinate = "4", settings = ",", quit = "q"

    var glyph: String { "⌘" + rawValue.uppercased() }

    var destination: ElephantoMenuRoute.Destination? {
        switch self {
        case .dashboard: .dashboard
        case .createPlan: .createPlan
        case .explorer: .explorer
        case .settings: .settings
        case .stopCaffeinate, .quit: nil
        }
    }

    static func match(_ event: NSEvent) -> Self? {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command, .shift, .option, .control, .function]) == .command,
              let key = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        return Self(rawValue: key)
    }

    func isEnabled(allowed: Bool, cleanupActive: Bool, caffeinateActive: Bool = false) -> Bool {
        switch self {
        case .dashboard: return true
        case .createPlan, .explorer, .settings: return allowed
        case .stopCaffeinate: return caffeinateActive
        case .quit: return !cleanupActive
        }
    }
}

/// Window-style status items need an AppKit event route; their SwiftUI content
/// is not a normal command-owning window. No global key listener is installed.
struct ElephantoMenuShortcutCapture: NSViewRepresentable {
    var canStopCaffeinate: () -> Bool = { false }
    let activate: (ElephantoMenuShortcut) -> Void

    func makeNSView(context: Context) -> CaptureView {
        let view = CaptureView()
        view.activate = activate
        view.canStopCaffeinate = canStopCaffeinate
        return view
    }

    func updateNSView(_ view: CaptureView, context: Context) {
        view.activate = activate
        view.canStopCaffeinate = canStopCaffeinate
    }

    static func dismantleNSView(_ view: CaptureView, coordinator: ()) { view.detach() }

    /// AppKit can deliver a command equivalent to the regular app menu
    /// before the status panel's key monitor sees it. While the panel is
    /// actually visible, give both paths the same row feedback and gate.
    @MainActor static func handleAppCommand(_ shortcut: ElephantoMenuShortcut) -> Bool {
        guard let capture = CaptureView.attachedHome, capture.isVisibleHome,
              shortcut != .stopCaffeinate || capture.canStopCaffeinate(),
              let activate = capture.activate else { return false }
        activate(shortcut)
        return true
    }

    @MainActor static var hasVisibleHome: Bool { CaptureView.attachedHome?.isVisibleHome == true }

    final class CaptureView: NSView {
        fileprivate static weak var attachedHome: CaptureView?
        var activate: ((ElephantoMenuShortcut) -> Void)?
        var canStopCaffeinate: () -> Bool = { false }
        fileprivate var isVisibleHome: Bool {
            monitor != nil && window?.isVisible == true && !isHiddenOrHasHiddenAncestor
        }
        private var monitor: Any?
        private var scope: KeyboardLocalEventScope?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window else { return }
            scope = KeyboardLocalEventScope(view: self)
            Self.attachedHome = self
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.route(event)
            }
            // The menu may be mounted just before it is ordered on screen.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, self.monitor != nil,
                      window.isVisible, window.canBecomeKey, !window.isKeyWindow,
                      NSApp.isActive else { return }
                window.makeKey()
            }
        }

        func route(_ event: NSEvent) -> NSEvent? {
            guard isVisibleHome, scope?.receives(event) == true,
                  let shortcut = ElephantoMenuShortcut.match(event),
                  shortcut != .stopCaffeinate || canStopCaffeinate(),
                  let activate else { return event }
            if !event.isARepeat { activate(shortcut) }
            // Do not fall through to an app-level command when the menu's row
            // is gated (in particular Quit while a Trash operation is active).
            return nil
        }

        func detach() {
            if Self.attachedHome === self { Self.attachedHome = nil }
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            scope = nil
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

/// Manual cache operations in the window and popover share the same mutation lease.
@MainActor
final class ElephantoCacheMutation: ObservableObject {
    static let shared = ElephantoCacheMutation()
    static let menuDidClean = Notification.Name("ElephantoMenuDidCleanCache")
    static let reviewDidClean = Notification.Name("ElephantoReviewDidCleanCache")
    private var revisions: [String: UUID] = [:]
    @Published private(set) var active = false

    func revision(for root: URL) -> UUID? {
        revisions[root.standardizedFileURL.path]
    }

    func recordMove(at root: URL, fromMenu: Bool) {
        revisions[root.standardizedFileURL.path] = UUID()
        NotificationCenter.default.post(name: fromMenu ? Self.menuDidClean : Self.reviewDidClean, object: root)
    }
    func acquire() -> Bool {
        guard !active else { return false }
        active = true
        return true
    }
    func release() { active = false }
}

/// One startup-disk read supplies every number on the row.
struct ElephantoMenuStorageReading {
    let freeBytes: Int64
    let fractionFree: Double
    let freeCapacity: String
    let totalCapacity: String
    let percentFree: String
    let health: MacStorageHealth

    init?(_ snapshot: MacStorageSnapshot?, locale: Locale = .current) {
        guard let snapshot, snapshot.total > 0 else { return nil }
        func capacity(_ count: Int64) -> String {
            let unit: String
            let divisor: Double
            switch count {
            case 1_000_000_000_000_000...: (unit, divisor) = ("PB", 1_000_000_000_000_000)
            case 1_000_000_000_000...: (unit, divisor) = ("TB", 1_000_000_000_000)
            default: (unit, divisor) = ("GB", 1_000_000_000)
            }
            let value = Double(count) / divisor
            return "\(value.formatted(.number.precision(.fractionLength(2)).locale(locale))) \(unit)"
        }
        freeBytes = snapshot.free
        health = MacStorageHealth(available: freeBytes, total: snapshot.total)
        fractionFree = Double(snapshot.free) / Double(snapshot.total)
        freeCapacity = capacity(snapshot.free)
        totalCapacity = capacity(snapshot.total)
        percentFree = fractionFree.formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }

    var trackFraction: Double { min(max(fractionFree, 0), 1) }

    func displaysSameNumbers(as other: Self) -> Bool {
        freeCapacity == other.freeCapacity && totalCapacity == other.totalCapacity
            && percentFree == other.percentFree
    }
}

@MainActor
final class ElephantoMenuCache: ObservableObject {
    struct Notice: Equatable {
        enum Tone: Equatable { case success, caution, information }
        let text: String
        let tone: Tone
    }

    struct Preview: Sendable {
        let folders: [PersonalCacheFolder]
        let bytes: Int64
        let isPartial: Bool

        init(folders: [PersonalCacheFolder], isPartial: Bool = false) {
            self.folders = folders
            self.isPartial = isPartial
            bytes = PersonalCacheReviewAccounting.total(folders.map(\.bytes))
        }
        var categories: [(PersonalCacheCategory, Int64)] {
            PersonalCacheCategory.allCases.compactMap { category in
                let total = folders.filter { PersonalCacheCategory(folderName: $0.name) == category }
                    .reduce(Int64(0)) { $0 + $1.bytes }
                return total > 0 ? (category, total) : nil
            }
        }
    }

    @Published private(set) var storage: ElephantoMenuStorageReading?
    private(set) var freeCountsDown = false
    private(set) var percentCountsDown = false
    @Published private(set) var preview: Preview?
    private(set) var cacheSizeCountsDown = false
    @Published private(set) var cacheRefreshAfterCleanup = UUID()
    @Published private(set) var confirmation: Preview?
    @Published private(set) var inspecting = false
    @Published private(set) var lastCompletedScan: Date?
    var currentCacheMeasurementDate: Date? { preview == nil ? nil : lastCompletedScan }
    @Published private(set) var cleaning = false
    @Published private(set) var cleanupReceipt: Notice?
    @Published private(set) var scanNotice: Notice?
    private(set) var cleanupSuccessCheck: ElephantoCheckmarkCue?
    var isMenuVisible = false
    private static let previewFreshness: Duration = .seconds(300)
    // A cached display estimate is not authorization to use an older Trash review.
    private static let cleanupFreshness: Duration = .seconds(60)
    static let verificationFailure = Notice(text: "The cache couldn’t be verified. Nothing was moved.", tone: .caution)
    static let scanFailure = Notice(text: "Couldn’t check the cache. Use Refresh cache to try again.", tone: .caution)
    static let unavailable = Notice(text: "Cache locations couldn’t be checked. Check access, then use Refresh cache.", tone: .caution)
    static let partial = Notice(text: "Partial scan. Only the cache verified so far is included.", tone: .caution)
    static let changed = Notice(text: "Cache changed. Review the fresh results before moving anything.", tone: .caution)
    private let now: () -> ContinuousClock.Instant
    private var checkedAt: ContinuousClock.Instant?
    private var observedRevision: UUID?
    private var scanTask: Task<Void, Never>?
    private var scanID = UUID()
    private var pendingPostTrashScan: UUID?
    private var reviewAfterScan = false

    let isDemo: Bool

    init(isDemo: Bool = false, now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.isDemo = isDemo
        self.now = now
    }

    private static var home: URL {
        RemindersContentView.isolatedLaunchHome(environment: ProcessInfo.processInfo.environment, hasExplicitFixture: false)
            ?? (QAProfiles.enabled ? BackupPaths.home : FileManager.default.homeDirectoryForCurrentUser)
    }

    private static var cacheRoot: URL { home.appendingPathComponent("Library/Caches", isDirectory: true) }

    private func measurementIsFresh(within limit: Duration) -> Bool {
        guard let checkedAt else { return false }
        let age = checkedAt.duration(to: now())
        return age >= .zero && age < limit
    }

    /// A menu closed when another surface completed a move still rejects its
    /// earlier snapshot when it next opens or handles a queued command.
    @discardableResult private func reconcileExternalMove() -> Bool {
        let revision = ElephantoCacheMutation.shared.revision(for: Self.cacheRoot)
        guard observedRevision != revision else { return false }
        observedRevision = revision
        // A scan after a different mutation is not this operation's receipt.
        pendingPostTrashScan = nil
        discardScan()
        preview = nil
        checkedAt = nil
        return true
    }

    func reviewDidClean(_ root: URL) {
        guard root.standardizedFileURL == Self.cacheRoot.standardizedFileURL else { return }
        let wasConfirming = confirmation != nil
        if reconcileExternalMove(), wasConfirming { scanNotice = Self.changed }
        if isMenuVisible { cacheRefreshAfterCleanup = UUID() }
    }

    static func eligible(_ folders: [PersonalCacheFolder]) -> [PersonalCacheFolder] {
        folders.filter { $0.canClean && !$0.isManagedInspection && $0.inode != 0 && $0.device != 0 }
    }

    /// Scope, identity and the previously displayed estimate must stay bound to the same rows.
    /// The cleaner still performs the deep check before moving anything.
    nonisolated static func prepareConfirmedFolders(_ selection: [PersonalCacheFolder],
                                                    store: PersonalReviewStore) throws -> [PersonalCacheFolder]? {
        let checked = try store.preparingCleanupConfirmation(selection, remeasureContents: false)
        guard checked.blockedFolders.isEmpty, matches(selection, checked.folders) else { return nil }
        return checked.folders
    }

    static func cleanupNotice(_ result: PersonalCacheCleanResult) -> Notice {
        let detail: String
        let tone: Notice.Tone
        if result.canDrawCleanupSuccess {
            detail = "Cache moved to Trash. Empty Trash separately to free space."
            tone = .success
        } else if result.didMoveToTrash {
            detail = "Some cache moved to Trash. The cleanup results need review."
            tone = .caution
        } else if !result.problems.isEmpty || result.skippedFolders > 0 || result.incompleteFolders > 0 || result.savingsWarning != nil {
            detail = "No cache was moved. Some items could not be verified or moved."
            tone = .caution
        } else {
            detail = "No cache was moved to Trash."
            tone = .information
        }
        return Notice(text: [detail, result.savingsWarning].compactMap { $0 }.joined(separator: " "), tone: tone)
    }

    static func noticeAfterSuccessfulScan(_ notice: Notice?) -> Notice? {
        notice == scanFailure || notice == verificationFailure ? nil : notice
    }

    nonisolated static func matches(_ selected: [PersonalCacheFolder], _ refreshed: [PersonalCacheFolder]) -> Bool {
        guard selected.count == refreshed.count else { return false }
        let before = Dictionary(selected.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return before.count == selected.count && Set(refreshed.map(\.id)).count == selected.count
            && refreshed.allSatisfy { row in
                guard let old = before[row.id] else { return false }
                return row.canClean && !row.isManagedInspection
                    && old.inode == row.inode && old.device == row.device && old.bytes == row.bytes
                    && old.recipeIdentity == row.recipeIdentity
                    && old.appBundleIdentifier == row.appBundleIdentifier && old.location == row.location
            }
    }

    /// The storage row owns this task. Dismissing the popover cancels polling.
    /// Read only volume capacity, never scan files or trigger Cache Review here.
    func watchStorage() async {
        guard !isDemo else { return }
        while !Task.isCancelled {
            let worker = Task.detached(priority: .utility) { MacStorageSnapshot.load() }
            let sample = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            updateStorage(sample)
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }

    func updateStorage(_ sample: MacStorageSnapshot?) {
        guard let reading = ElephantoMenuStorageReading(sample) else {
            if storage != nil { storage = nil }
            return
        }
        if let previous = storage {
            let sameNumbers = reading.displaysSameNumbers(as: previous)
            guard !sameNumbers || reading.health != previous.health else { return }
            // A health boundary can change the color while rounded text stays put.
            if !sameNumbers {
                freeCountsDown = reading.freeBytes < previous.freeBytes
                percentCountsDown = reading.fractionFree < previous.fractionFree
            }
        } else {
            freeCountsDown = false
            percentCountsDown = false
        }
        storage = reading
    }

    /// The menu’s home view owns this slower read-only schedule. The storage
    /// gauge's two-second sampler must not trigger recursive cache scans.
    func watchEligibleCache(allowed: Bool) async {
        guard allowed, !isDemo else { return }
        while !Task.isCancelled {
            open(allowed: allowed)
            // Avoid waking every second while one slow refresh is still active.
            if let scanTask { await scanTask.value }
            guard !Task.isCancelled else { return }
            let age = checkedAt.map { max(.zero, $0.duration(to: now())) } ?? .zero
            let delay = max(.seconds(1), Self.previewFreshness - age)
            do { try await Task.sleep(for: delay) } catch { return }
        }
    }

    /// Kept for focused tests that inject a deliberately complete result.
    func acceptCacheScan(_ folders: [PersonalCacheFolder], completed: Date) {
        acceptCacheScan(PersonalCacheScan(folders: folders, rootFileBytes: 0, measurementComplete: true), completed: completed)
    }

    func acceptCacheScan(_ scan: PersonalCacheScan, completed: Date) {
        checkedAt = now()
        let requestedReview = reviewAfterScan
        reviewAfterScan = false
        guard !scan.isUnavailable else {
            preview = nil
            scanNotice = Self.unavailable
            return
        }
        let fresh = Preview(folders: Self.eligible(scan.folders), isPartial: !scan.measurementComplete)
        cacheSizeCountsDown = preview.map { fresh.bytes < $0.bytes } ?? false
        preview = fresh
        lastCompletedScan = completed
        scanNotice = fresh.isPartial ? Self.partial : nil
        if requestedReview, !fresh.folders.isEmpty, !cleaning, !ElephantoCacheMutation.shared.active {
            confirmation = fresh
        }
    }

    func open(allowed: Bool) {
        guard allowed else { close(); return }
        if isDemo {
            updateStorage(MacStorageSnapshot(available: 180_000_000_000, total: 512_000_000_000))
            acceptCacheScan([PersonalCacheFolder(name: "ExampleCache", inode: 1, device: 1,
                bytes: 48_000_000, issue: nil, isProtected: false, measurementComplete: true)], completed: Date())
            return
        }
        let wasConfirming = confirmation != nil
        if reconcileExternalMove(), wasConfirming { scanNotice = Self.changed }
        guard !cleaning, !inspecting, confirmation == nil, !ElephantoCacheMutation.shared.active,
              !measurementIsFresh(within: Self.previewFreshness) else { return }
        let store = PersonalReviewStore(root: Self.cacheRoot, allLocations: true)
        let id = UUID()
        scanID = id
        inspecting = true
        let revision = observedRevision
        let postTrashScan = pendingPostTrashScan
        // Keep the last amount in place so a fresh result can roll from it.
        // Ready to Crush queues review of the fresh result during the scan.
        scanTask = Task {
            let started = ProcessInfo.processInfo.systemUptime
            var scan = await DashboardCacheRefreshMemory.shared.joinActiveScan(root: store.root, allLocations: true)
            guard !Task.isCancelled, scanID == id else { return }
            if revision != ElephantoCacheMutation.shared.revision(for: store.root) {
                reconcileExternalMove()
                open(allowed: allowed)
                return
            }
            if scan == nil {
                let worker = Task.detached(priority: .utility) { try? store.scan() }
                scan = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            }
            guard !Task.isCancelled, scanID == id else { return }
            if revision != ElephantoCacheMutation.shared.revision(for: store.root) {
                reconcileExternalMove()
                open(allowed: allowed)
                return
            }
            scanTask = nil
            inspecting = false
            if let scan {
                acceptCacheScan(scan, completed: Date())
            } else {
                preview = nil
                checkedAt = now()
                reviewAfterScan = false
                scanNotice = Self.scanFailure
            }
            if let postTrashScan, pendingPostTrashScan == postTrashScan {
                pendingPostTrashScan = nil
                let phase: String
                if let scan {
                    phase = scan.isUnavailable ? "menuBarPostTrashScanUnavailable"
                        : scan.measurementComplete ? "menuBarPostTrashScanCompleted" : "menuBarPostTrashScanPartial"
                } else {
                    phase = "menuBarPostTrashScanFailed"
                }
                PersonalCacheCleanupMetrics.record(operation: postTrashScan, phase: phase,
                    timing: .init(preparationSeconds: 0, moveSeconds: 0,
                        refreshSeconds: max(0, ProcessInfo.processInfo.systemUptime - started)), selected: 0)
            }
        }
    }

    func retry(allowed: Bool) {
        guard allowed, !cleaning, !inspecting, confirmation == nil,
              !ElephantoCacheMutation.shared.active else { return }
        scanNotice = nil
        checkedAt = nil
        open(allowed: allowed)
    }

    func review(allowed: Bool) {
        guard allowed, !cleaning, !ElephantoCacheMutation.shared.active else { return }
        if reconcileExternalMove() {
            reviewAfterScan = true
            open(allowed: allowed)
            return
        }
        if inspecting {
            reviewAfterScan = true
            return
        }
        guard let preview, !preview.folders.isEmpty else { return }
        guard measurementIsFresh(within: Self.cleanupFreshness) else {
            reviewAfterScan = true
            retry(allowed: allowed)
            return
        }
        confirmation = preview
    }

    func cancel() {
        reviewAfterScan = false
        confirmation = nil
    }

    func hideMenuFeedback() {
        isMenuVisible = false
        cleanupSuccessCheck = nil
    }

    private func discardScan() {
        cancel()
        scanID = UUID()
        scanTask?.cancel()
        scanTask = nil
        inspecting = false
    }

    func close() {
        hideMenuFeedback()
        discardScan()
    }

    func confirm(allowed: Bool) {
        guard !isDemo, allowed, !cleaning, confirmation != nil else { return }
        guard !reconcileExternalMove(), measurementIsFresh(within: Self.cleanupFreshness), let selection = confirmation else {
            cancel()
            preview = nil
            checkedAt = nil
            scanNotice = Self.changed
            if isMenuVisible { open(allowed: allowed) }
            return
        }
        guard ElephantoCacheMutation.shared.acquire() else { return }
        confirmation = nil
        checkedAt = nil
        scanNotice = nil
        cleaning = true
        let home = Self.home
        let store = PersonalReviewStore(root: home.appendingPathComponent("Library/Caches", isDirectory: true),
                                       allLocations: true)
        let ledgerHome = RemindersContentView.isolatedLaunchHome(environment: ProcessInfo.processInfo.environment, hasExplicitFixture: false) ?? BackupPaths.home
        let operation = UUID()
        let confirmedAt = ProcessInfo.processInfo.systemUptime
        let moves = OSAllocatedUnfairLock(initialState: PersonalCacheCleanupMetrics.TrashMoves(confirmedAt: confirmedAt))
        Task {
            let work = await Task.detached(priority: .userInitiated) { () -> (PersonalCacheCleanResult?, TimeInterval, TimeInterval) in
                guard let checked = try? Self.prepareConfirmedFolders(selection.folders, store: store) else {
                    return (nil, ProcessInfo.processInfo.systemUptime - confirmedAt, 0)
                }
                let moveStartedAt = ProcessInfo.processInfo.systemUptime
                var result = PersonalCacheCleanupMetrics.$activeMoves.withValue(moves) {
                    store.clean(checked)
                }
                let movesFinishedAt = ProcessInfo.processInfo.systemUptime
                result.requestedBytes = selection.bytes
                do { try CacheCleanupSavingsLedger(url: CacheCleanupSavingsLedger.url(home: ledgerHome)).record(operation: operation, result: result) }
                catch { result.savingsWarning = "The cleanup receipt could not be saved." }
                return (result, moveStartedAt - confirmedAt, movesFinishedAt - moveStartedAt)
            }.value
            let (result, preparationSeconds, moveSeconds) = work
            cleanupSuccessCheck = isMenuVisible && result?.canDrawCleanupSuccess == true ? ElephantoCheckmarkCue() : nil
            if let result {
                if result.didMoveToTrash {
                    DashboardCacheRefreshMemory.shared.invalidateRelatedLocations(cacheRoot: store.root)
                    ElephantoCacheMutation.shared.recordMove(at: store.root, fromMenu: true)
                    observedRevision = ElephantoCacheMutation.shared.revision(for: store.root)
                    pendingPostTrashScan = operation
                }
                ElephantoSoundPlayer.playTrashMoved(didMove: result.didMoveToTrash)
                cleanupReceipt = Self.cleanupNotice(result)
            } else {
                scanNotice = Self.verificationFailure
            }
            preview = nil
            ElephantoCacheMutation.shared.release()
            cleaning = false
            // Start a fresh scan only when the home view still owns the task.
            cacheRefreshAfterCleanup = UUID()
            let elapsed = ProcessInfo.processInfo.systemUptime - confirmedAt
            PersonalCacheCleanupMetrics.record(operation: operation, phase: "menuBarResultPublished",
                timing: .init(preparationSeconds: preparationSeconds, moveSeconds: moveSeconds,
                    refreshSeconds: 0, confirmedElapsedSeconds: elapsed),
                selected: selection.folders.count, finished: result?.cleanedFolders ?? 0,
                skipped: result?.skippedFolders ?? 0, incomplete: result?.incompleteFolders ?? 0,
                movedBytes: result?.cleanedBytes ?? 0, moves: moves.withLock { $0 })
        }
    }
}

enum ElephantoMenuOutsideClick {
    /// AppKit coordinates put the menu bar above the visible content frame.
    static func isMenuBar(_ point: NSPoint, screen: NSRect, visible: NSRect) -> Bool {
        screen.contains(point) && visible.maxY < screen.maxY && point.y >= visible.maxY
    }

    static func shouldDismiss(point: NSPoint, menu: NSRect,
                              displays: [(frame: NSRect, visible: NSRect)]) -> Bool {
        !menu.contains(point) && displays.contains { isMenuBar(point, screen: $0.frame, visible: $0.visible) }
    }

    @MainActor
    static func closeWithoutAnimation(_ window: NSWindow) {
        let original = window.animationBehavior
        window.animationBehavior = .none
        defer { window.animationBehavior = original }
        window.close()
    }
}

/// Only the real menu-bar panel opts in. Mouse events are observed while it is
/// visible, never swallowed, logged, or used to inspect the clicked app.
private struct ElephantoMenuOutsideClickDismissal: NSViewRepresentable {
    let enabled: Bool

    final class Probe: NSView {
        var enabled = false { didSet { refresh() } }
        private var globalMonitor: Any?
        private var localMonitor: Any?
        private var visibility: NSObjectProtocol?
        private var closing: NSObjectProtocol?
        private weak var observedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            let center = NotificationCenter.default
            if let visibility { center.removeObserver(visibility) }
            if let closing { center.removeObserver(closing) }
            visibility = nil
            closing = nil
            observedWindow = window
            guard let window, window.identifier?.rawValue != "main" else { return }
            visibility = center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                           object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            closing = center.addObserver(forName: NSWindow.willCloseNotification,
                                        object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
            DispatchQueue.main.async { [weak self] in self?.refresh() }
        }

        private func refresh() {
            guard enabled, let observedWindow, observedWindow === window,
                  observedWindow.identifier?.rawValue != "main", observedWindow.isVisible else {
                stop()
                return
            }
            guard globalMonitor == nil && localMonitor == nil else { return }
            let mouse: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouse) { [weak self] event in
                self?.dismissForMenuBarClick(event, routingLocally: false)
            }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: mouse) { [weak self] event in
                // Non-window clicks can be delivered to the active application.
                // In-window clicks (including our icon) remain entirely native.
                if event.window == nil { self?.dismissForMenuBarClick(event, routingLocally: true) }
                return event
            }
        }

        private func dismissForMenuBarClick(_ event: NSEvent, routingLocally: Bool) {
            guard enabled, let target = observedWindow, target === window, target.isVisible else { return }
            let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
            let displays = NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) }
            guard ElephantoMenuOutsideClick.shouldDismiss(point: point, menu: target.frame, displays: displays) else { return }
            let close: @MainActor () -> Void = { [weak self, weak target] in
                guard let self, let target, self.enabled, self.window === target, target.isVisible else { return }
                self.stop()
                ElephantoMenuOutsideClick.closeWithoutAnimation(target)
            }
            if routingLocally {
                // Return the original event before closing for an in-app click.
                DispatchQueue.main.async(execute: close)
            } else {
                // Another app's event is already routed. Do not add another run-loop hop.
                close()
            }
        }

        func stop() {
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
            if let localMonitor { NSEvent.removeMonitor(localMonitor) }
            globalMonitor = nil
            localMonitor = nil
        }

        deinit {
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
            if let localMonitor { NSEvent.removeMonitor(localMonitor) }
            if let visibility { NotificationCenter.default.removeObserver(visibility) }
            if let closing { NotificationCenter.default.removeObserver(closing) }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.enabled = enabled }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.enabled = false }
}

/// Let the menu-bar window draw its native surface. This bridge changes only
/// the popover's appearance if the app is using another theme, not its material.
private struct ElephantoMenuWindowAppearance: NSViewRepresentable {
    let dark: Bool

    @MainActor static var systemUsesDarkAppearance: Bool {
        if ElephantoStatusPresentation.current == .fixture, let appearance = NSApp.appearance {
            return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        }
        let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)
        return (global?["AppleInterfaceStyle"] as? String)?.caseInsensitiveCompare("Dark") == .orderedSame
    }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyMenuWindowAppearance()
        }

        func applyMenuWindowAppearance() {
            guard let window, window.identifier?.rawValue != "main",
                  window.appearance?.name != appearance?.name else { return }
            window.appearance = appearance
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.applyMenuWindowAppearance()
    }
}

enum ElephantoMenuLayout {
    static let width: CGFloat = 260
    static let panelInset: CGFloat = 10
    static let storageInset: CGFloat = 10
    static let storageSpacing: CGFloat = 4
    static let freeFont: CGFloat = 17
    static let detailFont: CGFloat = 11
    static let storageMinimumScale: CGFloat = 0.78
    static let storageTrackHeight: CGFloat = 4
}

struct ElephantoMenuCacheEstimate: View {
    let amount: String
    let ink: Color
    let tint: Color
    let iconTint: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "trash").elephantoMenuGlyph()
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(iconTint)
                .accessibilityHidden(true)
            Text("Estimated size")
                .font(.callout.weight(.medium))
                .foregroundStyle(ink)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 6)
            Text(amount)
                .font(.system(size: 15, weight: .bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .layoutPriority(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(minHeight: 39)
        .background(tint, in: RoundedRectangle(cornerRadius: 9))
        .background(NativeLayoutMarker("elephanto-menu-confirm-estimate").allowsHitTesting(false))
        .accessibilityElement(children: .combine)
    }
}

struct ElephantoMenuCacheCategories: View {
    let categories: [(PersonalCacheCategory, Int64)]
    let tint: Color
    let eligibleInk: Color
    @ScaledMetric(relativeTo: .callout) private var rowHeight: CGFloat = 36
    static let visibleRowLimit = 3

    var body: some View {
        Group {
            if categories.count > Self.visibleRowLimit {
                ScrollView(.vertical) {
                    rows.padding(.trailing, 6)
                }
                .scrollIndicators(.visible)
                .frame(height: rowHeight * CGFloat(Self.visibleRowLimit))
                .accessibilityLabel("Cache categories")
                .accessibilityIdentifier("elephanto-menu-confirm-category-scroll")
            } else {
                rows
            }
        }
        .padding(.horizontal, 9)
        .background(tint, in: RoundedRectangle(cornerRadius: 9))
        .background(NativeLayoutMarker("elephanto-menu-confirm-categories").allowsHitTesting(false))
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(categories.indices, id: \.self) { index in
                let category = categories[index]
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill")
                        .elephantoMenuGlyph()
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color.white, eligibleInk)
                        .font(.system(size: 15, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(category.0.title)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Text(ByteCountFormatter.string(fromByteCount: category.1, countStyle: .file))
                        .fontWeight(.bold)
                        .monospacedDigit()
                        .fixedSize()
                }
                .font(.callout.weight(.semibold))
                .frame(height: rowHeight)
                .overlay(alignment: .top) {
                    if index > 0 { Divider().allowsHitTesting(false) }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct ElephantoMenuPanel: View {
    @ObservedObject var cache: ElephantoMenuCache
    @ObservedObject var caffeinate: ElephantoCaffeinate
    @State private var showCaffeinate = false
    @State private var panelPresented = false
    @ObservedObject private var mutation = ElephantoCacheMutation.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("sidebarUserName") private var sidebarUserName = ""
    @State private var systemDark = ElephantoMenuWindowAppearance.systemUsesDarkAppearance
    @State private var menuOpenedAt = Date()
    private struct ShortcutPress: Equatable {
        let id = UUID()
        let shortcut: ElephantoMenuShortcut
        let caffeinateSessionID: UUID?
    }

    @State private var pressedMenuShortcut: ShortcutPress?
    var dismissFromMenuBar = false
    var statusNavigation: ((ElephantoMenuRoute.Destination) -> Void)? = nil
    let allowed: Bool

    private var storageHeading: String {
        // Mirror the main window’s profile name, including the isolated QA alias.
        if QAProfiles.enabled { return "UI Test" }
        return SidebarUserName.normalized(sidebarUserName, fallback: SidebarUserName.systemDefault)
    }

    private var secondaryInk: Color {
        systemDark ? Color(red: 0.71, green: 0.81, blue: 0.94)
            : Color(red: 0.24, green: 0.37, blue: 0.54)
    }
    private var storageTint: Color {
        systemDark ? Color(red: 0.16, green: 0.19, blue: 0.29)
            : Color(red: 0.90, green: 0.94, blue: 1)
    }
    private var primaryButtonFill: Color {
        systemDark ? Color(red: 0.23, green: 0.30, blue: 0.70)
            : Color(red: 0.16, green: 0.30, blue: 0.68)
    }
    private var quietButtonFill: Color {
        Color.primary.opacity(systemDark ? 0.13 : 0.075)
    }

    var body: some View {
        Group {
            if let preview = cache.confirmation { confirmation(preview) }
            else if showCaffeinate {
                ElephantoCaffeinatePanel(awake: caffeinate, ink: secondaryInk, tint: storageTint) {
                    cache.isMenuVisible = true
                    showCaffeinate = false
                }
            } else { home }
        }
        .padding(ElephantoMenuLayout.panelInset)
        .frame(width: ElephantoMenuLayout.width)
        .background {
            ElephantoMenuWindowAppearance(dark: systemDark)
                .background {
                    if dismissFromMenuBar {
                        ElephantoMenuOutsideClickDismissal(enabled: panelPresented)
                    }
                }
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .environment(\.colorScheme, systemDark ? .dark : .light)
        .task(id: allowed) {
            systemDark = ElephantoMenuWindowAppearance.systemUsesDarkAppearance
            cache.open(allowed: allowed)
        }
        .onReceive(NotificationCenter.default.publisher(for: ElephantoCacheMutation.reviewDidClean)) { note in
            if let root = note.object as? URL { cache.reviewDidClean(root) }
        }
        .onChange(of: mutation.active) { active in
            // The window announces moves before finishing its receipt. Retry
            // only after its lease is released, and only on the visible home.
            if !active && !showCaffeinate && cache.isMenuVisible && !cache.cleaning {
                cache.open(allowed: allowed)
            }
        }
        .onAppear {
            panelPresented = true
            menuOpenedAt = Date()
            cache.isMenuVisible = true
            caffeinate.menuVisible = true
            caffeinate.refresh()
        }
        .onDisappear {
            panelPresented = false
            cache.close()
            caffeinate.menuVisible = false
            caffeinate.finishedCheckmark = nil
            showCaffeinate = false
        }
    }

    private var home: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text("Elephanto").font(.headline)
                Spacer(minLength: 8)
                ZStack(alignment: .trailing) {
                    if cache.inspecting {
                        HStack(spacing: 5) {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .controlSize(.small)
                                .tint(secondaryInk)
                                .accessibilityHidden(true)
                            Text("Scanning now")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(secondaryInk)
                        }
                        .help("Checking eligible cache")
                    } else if allowed {
                        // Snapshot the age per opening but make this slot the single
                        // manual refresh entry point, including first-scan failures.
                        let age = cache.currentCacheMeasurementDate.map {
                            ElephantoMenuScanAge.label(since: $0, now: menuOpenedAt)
                        }
                        Button { cache.retry(allowed: allowed) } label: {
                            ElephantoMenuRefreshLabel(ink: secondaryInk, tint: storageTint) {
                                Label {
                                    Text(age ?? "Refresh cache")
                                } icon: {
                                    Image(systemName: "arrow.clockwise").elephantoMenuGlyph(hover: true)
                                }
                                .font(.caption.weight(.medium))
                                .monospacedDigit()
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(cache.cleaning || mutation.active)
                        .accessibilityLabel("Refresh cache")
                        .accessibilityValue(age.map { "Last available cache scan: \($0)" } ?? "No current cache measurement")
                        .accessibilityIdentifier("elephanto-menu-refresh-cache")
                        .help("Refresh eligible cache")
                    }
                }
                .frame(height: 22)
                // Crossfade just the scan status; never animate the popover size.
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: cache.inspecting)
            }
            .padding(.horizontal, 4)
            storageCard
                .task { await cache.watchStorage() }
            Button { cache.review(allowed: allowed) } label: {
                HStack(spacing: 5) {
                    Label {
                        Text(cacheActionTitle).lineLimit(1).minimumScaleFactor(0.88)
                    } icon: {
                        Image(systemName: "trash").elephantoMenuGlyph(hover: true)
                    }
                    Spacer()
                    if let preview = cache.preview, allowed, !preview.isPartial || preview.bytes > 0 {
                        let amount = preview.isPartial ? "≥ " + bytes(preview.bytes)
                            : preview.bytes == 0 ? "0 KB" : bytes(preview.bytes)
                        Text(amount).font(.caption.bold()).monospacedDigit()
                            .modifier(ElephantoMenuDigitRoll(value: Double(preview.bytes),
                                countsDown: cache.cacheSizeCountsDown, enabled: !reduceMotion,
                                change: [amount]))
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(measuredEmpty ? secondaryInk.opacity(0.12) : .white.opacity(0.18),
                                        in: Capsule())
                    }
                }
                .font(.callout.weight(.semibold))
                .foregroundStyle(measuredEmpty ? secondaryInk : Color.white)
                .padding(.horizontal, 10)
                .frame(minHeight: 34)
                .background(measuredEmpty ? storageTint.opacity(0.65) : primaryButtonFill,
                            in: RoundedRectangle(cornerRadius: 9))
                // A scan is announced in the header; don't wash out the menu's
                // primary action while the last measured amount stays visible.
                .opacity(measuredEmpty || canReview || (allowed && cache.inspecting) ? 1 : 0.55)
            }
            .buttonStyle(ElephantoMenuReadyButtonStyle())
            .disabled(!canReview)
            .accessibilityIdentifier("elephanto-menu-ready")
            if cache.cleaning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Moving cache to Trash…")
                        .font(.caption).foregroundStyle(secondaryInk)
                }
            }
            if let receipt = cache.cleanupReceipt { noticeRow(receipt) }
            if let notice = cache.scanNotice {
                noticeRow(notice, id: "elephanto-menu-cache-scan-notice")
            }
            VStack(spacing: 1) {
                shortcutRow("Dashboard", "rectangle.grid.2x2", .dashboard, tint: menuIconTint(.dashboard))
                shortcutRow("Create New Plan", "folder.badge.plus", .createPlan, tint: menuIconTint(.createPlan))
                    .accessibilityIdentifier("elephanto-menu-create-plan")
                shortcutRow("Storage Explorer", "chart.pie", .explorer, tint: menuIconTint(.storage))
                row(caffeinate.session == nil ? "Caffeinate Mac" : "Caffeinate Mac · Active",
                    "cup.and.saucer", tint: menuIconTint(.dashboard), enabled: allowed, disclosure: true) {
                    cache.close()
                    showCaffeinate = true
                }
                .accessibilityIdentifier("elephanto-menu-caffeinate")
                if let session = caffeinate.session {
                    row("Stop Caffeinate", "stop.fill", ElephantoMenuShortcut.stopCaffeinate.glyph,
                        tint: menuIconTint(.quit)) {
                        stopCaffeinateFromMenu(sessionID: session.id)
                    }
                    .accessibilityHint("Lets your Mac follow its normal sleep settings again. Command 4.")
                    .accessibilityIdentifier("elephanto-menu-caffeinate-stop")
                }
                shortcutRow("Settings", "gearshape", .settings, tint: menuIconTint(.settings))
                Divider().padding(.vertical, 3)
                shortcutRow("Quit Elephanto", "power", .quit, tint: menuIconTint(.quit))
            }
        }
        .background {
            ElephantoMenuShortcutCapture(canStopCaffeinate: {
                caffeinate.session != nil
            }, activate: showShortcutFeedback)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .task(id: cache.cacheRefreshAfterCleanup) { await cache.watchEligibleCache(allowed: allowed) }
        .task(id: pressedMenuShortcut?.id) { [press = pressedMenuShortcut] in
            guard let press else { return }
            // Leave time for AppKit to paint the row before navigation gives
            // the main window focus. A new press moves the highlight at once.
            do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
            guard !Task.isCancelled, pressedMenuShortcut == press else { return }
            pressedMenuShortcut = nil
            guard ElephantoMenuShortcutCapture.hasVisibleHome,
                  cache.confirmation == nil, !showCaffeinate else { return }
            if press.shortcut == .stopCaffeinate {
                stopCaffeinateFromMenu(sessionID: press.caffeinateSessionID)
            } else {
                activateShortcut(press.shortcut)
            }
        }
        .onDisappear { pressedMenuShortcut = nil }
        .accessibilityIdentifier("elephanto-menu-home")
    }

    private var storageCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 6) {
                Label {
                    Text(storageHeading)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "internaldrive").elephantoMenuGlyph()
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(secondaryInk)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help("Mac storage")
                if let space = cache.storage {
                    Text("\(space.percentFree) free")
                        .modifier(ElephantoMenuDigitRoll(value: space.fractionFree,
                            countsDown: cache.percentCountsDown, enabled: !reduceMotion,
                            change: [space.percentFree]))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ElephantoReadableTint(space.health.color))
                        .monospacedDigit().fixedSize()
                        .accessibilityLabel("\(space.percentFree) free, \(space.health.label)")
                        .help("Mac storage: \(space.health.label)")
                }
            }
            if let space = cache.storage {
                (Text("\(space.freeCapacity) free").font(.system(size: ElephantoMenuLayout.freeFont, weight: .bold))
                    + Text(" of \(space.totalCapacity)")
                        .font(.system(size: ElephantoMenuLayout.detailFont, weight: .medium))
                        .foregroundColor(secondaryInk))
                    .modifier(ElephantoMenuDigitRoll(value: Double(space.freeBytes),
                        countsDown: cache.freeCountsDown, enabled: !reduceMotion,
                        change: [space.freeCapacity, space.totalCapacity]))
                    .lineLimit(1)
                    .minimumScaleFactor(ElephantoMenuLayout.storageMinimumScale)
                    .frame(maxWidth: .infinity, alignment: .leading)
                GeometryReader { geometry in
                    Capsule().fill(secondaryInk.opacity(systemDark ? 0.28 : 0.18))
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(ElephantoReadableTint(space.health.color))
                                .frame(width: geometry.size.width * space.trackFraction)
                        }
                        .clipShape(Capsule())
                }
                .frame(height: ElephantoMenuLayout.storageTrackHeight)
                .accessibilityHidden(true)
                .background(NativeLayoutMarker("elephanto-menu-storage-track").allowsHitTesting(false))
            } else {
                Text("Storage unavailable").font(.callout).foregroundStyle(secondaryInk)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(ElephantoMenuLayout.storageInset)
        .background(storageTint, in: RoundedRectangle(cornerRadius: 9))
    }

    private var measuredEmpty: Bool {
        allowed && !cache.cleaning && !cache.inspecting
            && cache.preview?.isPartial == false && cache.preview?.folders.isEmpty == true
    }

    private var cacheActionTitle: String {
        if measuredEmpty { return "No eligible cache" }
        if cache.preview?.isPartial == true { return canReview ? "Ready to Crush…" : "Incomplete cache scan" }
        if !canReview, cache.scanNotice == ElephantoMenuCache.unavailable { return "Cache unavailable" }
        return "Ready to Crush…"
    }

    private func noticeRow(_ notice: ElephantoMenuCache.Notice, id: String = "elephanto-menu-cleanup-result") -> some View {
        let icon: String
        let tint: Color
        switch notice.tone {
        case .success: icon = "checkmark.circle.fill"; tint = menuIconTint(.eligible)
        case .caution: icon = "exclamationmark.circle.fill"; tint = menuIconTint(.trash)
        case .information: icon = "info.circle"; tint = secondaryInk
        }
        return HStack(alignment: .top, spacing: 6) {
            if notice.tone == .success {
                ElephantoDrawnCheckmark(size: 11, ink: storageTint,
                    fill: ElephantoReadableTint.color(tint, for: systemDark ? .dark : .light),
                    cue: cache.cleanupSuccessCheck, inVisibleMenu: true)
            } else {
                Image(systemName: icon).elephantoMenuGlyph(cue: icon).font(.caption.weight(.semibold)).foregroundStyle(ElephantoReadableTint(tint))
                    .accessibilityHidden(true)
            }
            Text(notice.text).font(.caption).foregroundStyle(secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(7)
        .background {
            if notice.tone == .caution {
                Color.clear.elephantoInlineNoticeSurface(.caution, radius: 7)
            } else {
                RoundedRectangle(cornerRadius: 7).fill(storageTint.opacity(0.48))
            }
        }
        .accessibilityIdentifier(id)
    }

    private var canReview: Bool {
        allowed && !cache.cleaning && !mutation.active
            && (cache.inspecting || cache.preview?.folders.isEmpty == false)
    }

    private func confirmation(_ preview: ElephantoMenuCache.Preview) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Button { cache.cancel() } label: {
                    Image(systemName: "chevron.left").elephantoMenuGlyph(hover: true).font(.system(size: 13, weight: .semibold))
                        .frame(width: 30, height: 28)
                }
                .buttonStyle(ElephantoMenuPanelActionStyle(fill: quietButtonFill, ink: .primary))
                .accessibilityLabel("Back")
                Text("Ready to Crush").font(.headline)
            }
            Text("Move cache to Trash?")
                .font(.title3.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
            ElephantoMenuCacheEstimate(amount: bytes(preview.bytes), ink: secondaryInk, tint: storageTint,
                                     iconTint: menuIconTint(.trash))
            Text(preview.isPartial ? "Only verified cache below will move to Trash." : "Only eligible cache below will move to Trash.")
                .font(.callout)
                .foregroundStyle(secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            ElephantoMenuCacheCategories(categories: preview.categories, tint: storageTint,
                                         eligibleInk: menuIconTint(.eligible))
            Text("Space is freed after you empty Trash.")
                .font(.caption)
                .foregroundStyle(secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button { cache.cancel() } label: {
                    Text("Cancel").frame(maxWidth: .infinity, minHeight: 33)
                }
                .buttonStyle(ElephantoMenuPanelActionStyle(fill: quietButtonFill, ink: .primary))
                .keyboardShortcut(.cancelAction)
                Button { cache.confirm(allowed: allowed) } label: {
                    Text("Move to Trash").frame(maxWidth: .infinity, minHeight: 33)
                }
                .buttonStyle(ElephantoMenuPanelActionStyle(fill: primaryButtonFill, ink: .white))
                .disabled(!allowed || mutation.active || cache.isDemo)
                .accessibilityIdentifier("elephanto-menu-confirm-trash")
            }
            .background(NativeLayoutMarker("elephanto-menu-confirm-actions").allowsHitTesting(false))
        }
        .lineLimit(nil)
    }

    private enum MenuIconRole { case dashboard, createPlan, storage, settings, quit, trash, eligible }

    private func menuIconTint(_ role: MenuIconRole) -> Color {
        switch role {
        case .dashboard: systemDark ? Color(red: 0.47, green: 0.72, blue: 1) : Color(red: 0.15, green: 0.36, blue: 0.76)
        case .createPlan: systemDark ? Color(red: 0.47, green: 0.83, blue: 0.58) : Color(red: 0.15, green: 0.47, blue: 0.30)
        case .storage: systemDark ? Color(red: 0.30, green: 0.82, blue: 0.82) : Color(red: 0.00, green: 0.45, blue: 0.47)
        case .settings: systemDark ? Color(red: 0.76, green: 0.65, blue: 1) : Color(red: 0.44, green: 0.28, blue: 0.69)
        case .quit: systemDark ? Color(red: 1, green: 0.48, blue: 0.48) : Color(red: 0.73, green: 0.22, blue: 0.24)
        case .trash: systemDark ? Color(red: 1, green: 0.68, blue: 0.37) : Color(red: 0.66, green: 0.32, blue: 0.07)
        case .eligible: Color(red: 0.15, green: 0.47, blue: 0.30)
        }
    }

    private func shortcutRow(_ title: String, _ icon: String, _ shortcut: ElephantoMenuShortcut,
                             tint: Color) -> some View {
        row(title, icon, shortcut.glyph, tint: tint,
            enabled: shortcut.isEnabled(allowed: allowed, cleanupActive: mutation.active || cache.cleaning)) {
            activateShortcut(shortcut)
        }
        .accessibilityHint(shortcut.glyph)
    }

    private func showShortcutFeedback(_ shortcut: ElephantoMenuShortcut) {
        let sessionID = shortcut == .stopCaffeinate ? caffeinate.session?.id : nil
        guard shortcut.isEnabled(allowed: allowed, cleanupActive: mutation.active || cache.cleaning,
                                 caffeinateActive: sessionID != nil) else { return }
        pressedMenuShortcut = ShortcutPress(shortcut: shortcut, caffeinateSessionID: sessionID)
    }

    private func stopCaffeinateFromMenu(sessionID: UUID?) {
        guard let sessionID, !showCaffeinate, cache.confirmation == nil,
              ElephantoMenuShortcutCapture.hasVisibleHome, caffeinate.session?.id == sessionID else { return }
        caffeinate.stop()
    }

    private func activateShortcut(_ shortcut: ElephantoMenuShortcut) {
        guard shortcut != .stopCaffeinate, shortcut.isEnabled(allowed: allowed, cleanupActive: mutation.active || cache.cleaning) else { return }
        if let destination = shortcut.destination {
            navigate(destination)
        } else {
            NSApp.terminate(nil)
        }
    }

    private func row(_ title: String, _ icon: String, _ shortcut: String? = nil,
                     tint: Color, enabled: Bool = true, disclosure: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            pressedMenuShortcut = nil
            action()
        } label: {
            ElephantoMenuActionLabel(title: title, icon: icon, shortcut: shortcut,
                tint: tint, dark: systemDark, disclosure: disclosure,
                keyboardHighlight: pressedMenuShortcut.map { $0.shortcut.glyph == shortcut })
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func navigate(_ destination: ElephantoMenuRoute.Destination) {
        // Leaving the menu must not open a queued confirmation over the destination.
        cache.close()
        if let statusNavigation { statusNavigation(destination) }
        else { ElephantoMenuRoute.navigate(destination) { openWindow(id: "main") } }
    }

    private func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

}

/// Keep presentation independent of the disabled safety gate during scans.
private struct ElephantoMenuRefreshLabel<Content: View>: View {
    let ink: Color
    let tint: Color
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @State private var hovered = false

    var body: some View {
        content()
            .foregroundStyle(ink)
            .padding(.horizontal, 5).padding(.vertical, 3)
            .contentShape(Rectangle())
            .background(enabled && (hovered || focused) ? tint : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5))
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    }
}

private struct ElephantoMenuPanelActionStyle: ButtonStyle {
    @State private var hovered = false
    var fill: Color
    var ink: Color
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(ink)
            .background(fill, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(focused ? Color.accentColor : .clear, lineWidth: 1)
                .allowsHitTesting(false))
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.85 : 1)
            .elephantoControlFace(pressed: configuration.isPressed)
            .environment(\.elephantoControlHover, ElephantoControlHover(hovered: hovered && enabled))
            .environment(\.elephantoMenuHover, true)
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .onHover { hovered = enabled && $0 }
            .onChange(of: enabled) { if !$0 { hovered = false } }
            .onDisappear { hovered = false }
    }
}

private struct ElephantoMenuReadyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.86 : 1)
    }
}

private struct ElephantoMenuActionLabel: View {
    let title: String
    let icon: String
    let shortcut: String?
    let tint: Color
    let dark: Bool
    let disclosure: Bool
    let keyboardHighlight: Bool?
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var highlighted: Bool { enabled && (keyboardHighlight ?? (hovered || focused)) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .elephantoMenuGlyph(highlighted: highlighted)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(highlighted ? Color.white : tint)
                .frame(width: 18)
            Text(title)
                .foregroundStyle(highlighted ? Color.white : disclosure ? tint : dark ? Color.white : Color.black)
            Spacer()
            if let shortcut {
                ElephantoMenuShortcutGlyphs(shortcut: shortcut)
                    .foregroundStyle(highlighted ? Color.white : Color.secondary)
                    .accessibilityHidden(true)
            } else if disclosure {
                Image(systemName: "chevron.right")
                    .elephantoMenuGlyph(highlighted: highlighted)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(highlighted ? Color.white : tint)
                    .accessibilityHidden(true)
            }
        }
        .opacity(enabled ? 1 : 0.45)
        .padding(.vertical, 5).padding(.horizontal, 5)
        .contentShape(Rectangle())
        .background {
            if highlighted {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(red: 0.12, green: 0.35, blue: 0.84))
                    .background {
                        if keyboardHighlight == true, let shortcut {
                            NativeLayoutMarker("elephanto-menu-shortcut-highlight-" + shortcut)
                                .allowsHitTesting(false)
                        }
                    }
            }
        }
        .onHover { hovered = $0 }
        .animation(reduceMotion || keyboardHighlight != nil ? nil : .easeOut(duration: 0.12), value: highlighted)
    }
}

/// Align the modifier and final key independently. A comma has a smaller
/// advance than a digit or Q, so trailing alignment alone shifts the ⌘ glyph.
private struct ElephantoMenuShortcutGlyphs: View {
    let shortcut: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text(String(shortcut.dropLast())).frame(width: 14)
            Text(String(shortcut.suffix(1))).frame(width: 10)
        }
        .font(.caption.weight(.semibold))
        .monospacedDigit()
    }
}

/// Presentation-only feedback for a mounted native menu/status glyph.
private struct ElephantoMenuGlyphMotion: ViewModifier {
    let cue: String
    let highlighted: Bool
    let hover: Bool
    private var motion = ElephantoMotion()
    @State private var pulse = false
    @State private var hovered = false

    private var enabled: Bool { motion.feedbackEnabled(inVisibleMenu: true) }
    private var lifted: Bool { enabled && (pulse || highlighted || (hover && hovered)) }
    private struct PulseKey: Hashable { let enabled: Bool; let cue: String }

    func body(content: Content) -> some View {
        content
            .scaleEffect(lifted ? 1.09 : 1)
            .animation(enabled ? .easeInOut(duration: 0.19) : nil, value: lifted)
            .onHover { if hover { hovered = $0 } }
            .task(id: PulseKey(enabled: enabled, cue: cue)) {
                pulse = false
                guard enabled else { return }
                pulse = true
                do { try await Task.sleep(for: .milliseconds(190)) } catch { return }
                guard !Task.isCancelled else { return }
                pulse = false
            }
    }
}

extension View {
    func elephantoMenuGlyph(cue: String = "", highlighted: Bool = false, hover: Bool = false) -> some View {
        modifier(ElephantoMenuGlyphMotion(cue: cue, highlighted: highlighted, hover: hover))
    }
}

enum ElephantoMenuScanAge {
    static func label(since completed: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(completed)))
        if seconds < 10 { return "Just now" }
        if seconds < 60 { return "\((seconds / 10) * 10)s ago" }
        if seconds < 3_600 { return "\(seconds / 60)m ago" }
        if seconds < 86_400 { return "\(seconds / 3_600)h ago" }
        return "\(seconds / 86_400)d ago"
    }
}

struct ElephantoMenuDigitRoll: ViewModifier {
    let value: Double
    let countsDown: Bool
    let enabled: Bool
    let change: [String]

    func body(content: Content) -> some View {
        content
            .contentTransition(transition)
            .animation(enabled ? .easeInOut(duration: 0.28) : nil, value: change)
    }

    private var transition: ContentTransition {
        guard enabled else { return .identity }
        if #available(macOS 14, *) { return .numericText(value: value) }
        return .numericText(countsDown: countsDown)
    }
}
