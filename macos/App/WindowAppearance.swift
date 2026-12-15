import SwiftUI
import AppKit
import Foundation

// Native appearance, window separators, and tab-menu updates.

/// The scene and AppKit agree on the fixed-size window from its first layout.
struct ElephantoMainWindowContent: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            fixedContent(content)
                .windowFullScreenBehavior(.disabled)
                .windowResizeBehavior(.disabled)
        } else {
            fixedContent(content)
        }
    }

    private func fixedContent(_ content: Content) -> some View {
        content
            // Limit width declaratively without counting the native titlebar inset twice.
            // AppKit can trim the extra lane on a narrow screen.
            .frame(minWidth: ElephantoWindowMetrics.originalWidth,
                   idealWidth: ElephantoWindowMetrics.defaultWidth,
                   maxWidth: ElephantoWindowMetrics.defaultWidth)
            .background(ElephantoMainWindowSizing())
    }
}

/// Installed by the real Scene only; previews, snapshot fixtures and panels keep their own sizes.
struct ElephantoMainWindowSizing: NSViewRepresentable {
    static func owns(_ window: NSWindow) -> Bool {
        guard !(window is NSPanel), let content = window.contentView else { return false }
        func containsSizingView(_ view: NSView) -> Bool {
            view is WindowView || view.subviews.contains(where: containsSizingView)
        }
        return containsSizingView(content)
    }
    func makeNSView(context: Context) -> WindowView { WindowView() }
    func updateNSView(_ view: WindowView, context: Context) { view.scheduleAttachment() }
    static func dismantleNSView(_ view: WindowView, coordinator: Void) { view.policy?.detach() }

    final class WindowView: NSView {
        var policy: ElephantoWindowSizePolicy?
        private var attachmentScheduled = false

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(windowContextChanged),
                               name: NSWindow.didBecomeKeyNotification, object: nil)
            center.addObserver(self, selector: #selector(windowContextChanged),
                               name: NSWindow.didChangeScreenNotification, object: nil)
            center.addObserver(self, selector: #selector(windowContextChanged),
                               name: NSApplication.didBecomeActiveNotification, object: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        deinit { NotificationCenter.default.removeObserver(self) }

        @objc private func windowContextChanged(_ notification: Notification) {
            if let changedWindow = notification.object as? NSWindow, changedWindow !== window { return }
            // SwiftUI may finish replacing its delegate and native preferences after launch.
            scheduleAttachment()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleAttachment()
        }

        override func layout() {
            super.layout()
            // NSHostingView may apply its own size proposal after our first
            // attachment. Reassert the normal-window constraint after layout.
            scheduleAttachment()
        }

        func scheduleAttachment() {
            // SwiftUI finishes installing its window delegate and sizing preferences first.
            guard !attachmentScheduled else { return }
            attachmentScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.attachmentScheduled = false
                guard let window = self.window, !(window is NSPanel) else {
                    self.policy?.detach()
                    self.policy = nil
                    return
                }
                if self.policy?.window !== window {
                    self.policy?.detach()
                    self.policy = ElephantoWindowSizePolicy(window: window)
                }
                // onAppear can precede native window attachment. Apply chrome to
                // this actual Scene owner after attachment and activation/layout,
                // preserving transparency only while first-use artwork is present.
                if !FirstLaunchWindowStyle.reapply(in: window) {
                    FirstLaunchWindowStyle.applyNormal(to: window)
                }
                // Chrome changes can reset AppKit's native sizing preferences.
                // Reassert the policy after applying them, never before.
                self.policy?.attach()
            }
        }
    }
}

/// Preserve SwiftUI's native delegate and recover windows saved in the old fullscreen mode.
/// Unhandled selectors still reach the original delegate.
final class ElephantoWindowSizePolicy: NSObject, NSWindowDelegate {
    enum Mode { case normal, enteringFullScreen, fullScreen, exitingFullScreen }
    static let defaultSize = NSSize(width: ElephantoWindowMetrics.defaultWidth,
                                    height: ElephantoWindowMetrics.defaultHeight)
    private static let unrestrictedSize = NSSize(width: CGFloat(Float.greatestFiniteMagnitude),
                                                height: CGFloat(Float.greatestFiniteMagnitude))
    private(set) weak var window: NSWindow?
    private weak var forwardedDelegate: NSWindowDelegate?
    private(set) var mode: Mode
    private var requestedFullScreenExit = false

    init(window: NSWindow) {
        self.window = window
        mode = window.styleMask.contains(.fullScreen) ? .fullScreen : .normal
        super.init()
    }

    func attach() {
        guard let window else { return }
        if window.delegate !== self {
            forwardedDelegate = window.delegate
            window.delegate = self
        }
        var behavior = window.collectionBehavior
        behavior.subtract([.fullScreenAuxiliary, .fullScreenPrimary, .fullScreenAllowsTiling])
        behavior.formUnion([.fullScreenNone, .fullScreenDisallowsTiling])
        if window.collectionBehavior != behavior { window.collectionBehavior = behavior }
        // A fixed-size app has no zoom or fullscreen action, including native shortcuts.
        if mode == .normal && window.styleMask.contains(.resizable) { window.styleMask.remove(.resizable) }
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        exitUnexpectedFullScreenIfNeeded()
        window.minFullScreenContentSize = .zero
        window.maxFullScreenContentSize = Self.unrestrictedSize
        applyConstraints()
    }

    private func exitUnexpectedFullScreenIfNeeded() {
        guard mode == .fullScreen, !requestedFullScreenExit, let window else { return }
        requestedFullScreenExit = true
        DispatchQueue.main.async { [weak window] in
            if window?.styleMask.contains(.fullScreen) == true { window?.toggleFullScreen(nil) }
        }
    }

    func detach() {
        if let window, window.delegate === self { window.delegate = forwardedDelegate }
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (forwardedDelegate?.responds(to: selector) ?? false)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        if forwardedDelegate?.responds(to: selector) == true { return forwardedDelegate }
        return super.forwardingTarget(for: selector)
    }

    private func normalSize(for window: NSWindow) -> NSSize {
        guard let screen = window.screen else { return Self.defaultSize }
        return NSSize(width: ElephantoWindowMetrics.fittedWidth(visibleWidth: screen.visibleFrame.width),
                      height: Self.defaultSize.height)
    }

    private func applyConstraints() {
        guard let window else { return }
        let target = normalSize(for: window)
        let minimum = mode == .normal ? target : .zero
        let maximum = mode == .normal ? target : Self.unrestrictedSize
        let previous = window.frame
        if window.contentMinSize.width > maximum.width { window.contentMinSize = minimum }
        if window.contentMaxSize != maximum { window.contentMaxSize = maximum }
        if window.contentMinSize != minimum { window.contentMinSize = minimum }
        if mode == .normal {
            if window.styleMask.contains(.resizable) { window.styleMask.remove(.resizable) }
            window.standardWindowButton(.zoomButton)?.isEnabled = false
            let size = window.contentRect(forFrameRect: window.frame).size
            if size != target { window.setContentSize(target) }
            // Expand restored windows to the right. Move left only enough to keep
            // the new edge visible when the old window already touched the edge.
            if previous.width < window.frame.width, let screen = window.screen {
                let visible = screen.visibleFrame
                let x = max(visible.minX, min(previous.minX, visible.maxX - window.frame.width))
                if x != window.frame.minX { window.setFrameOrigin(NSPoint(x: x, y: window.frame.minY)) }
            }
        }
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard mode == .normal else {
            return forwardedDelegate?.windowWillResize?(sender, to: frameSize) ?? frameSize
        }
        return sender.frameRect(forContentRect: NSRect(origin: .zero, size: normalSize(for: sender))).size
    }

    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool { false }

    func windowDidResize(_ notification: Notification) {
        forwardedDelegate?.windowDidResize?(notification)
        // Also cover system window arrangements and restored frames that bypass live resizing.
        // Defer writes so NSHostingView is never resized from within its current layout pass.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.delegate === self else { return }
            self.applyConstraints()
        }
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        mode = .enteringFullScreen
        applyConstraints()
        forwardedDelegate?.windowWillEnterFullScreen?(notification)
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        mode = .fullScreen
        forwardedDelegate?.windowDidEnterFullScreen?(notification)
        applyConstraints()
        exitUnexpectedFullScreenIfNeeded()
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        mode = .exitingFullScreen
        applyConstraints()
        forwardedDelegate?.windowWillExitFullScreen?(notification)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        mode = .normal
        requestedFullScreenExit = false
        forwardedDelegate?.windowDidExitFullScreen?(notification)
        applyConstraints()
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        mode = .normal
        forwardedDelegate?.windowDidFailToEnterFullScreen?(window)
        applyConstraints()
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        mode = .fullScreen
        forwardedDelegate?.windowDidFailToExitFullScreen?(window)
        applyConstraints()
    }
}

extension RemindersContentView {
    /// Updates the persisted preference and applies it immediately to SwiftUI and AppKit.
    func selectAppearance(_ appearance: AppAppearance) {
        appearanceMode = appearance.rawValue
        applyApplicationAppearance(for: appearance)
    }

    /// Applies the preference globally and main-window chrome only to scene windows.
    /// A nil AppKit appearance makes Automatic follow macOS now and after system changes.
    func applyApplicationAppearance(for requestedAppearance: AppAppearance? = nil) {
        let mode = requestedAppearance ?? AppAppearance.resolved(appearanceMode)
        let nativeAppearance: NSAppearance?

        switch mode {
        case .automatic:
            nativeAppearance = nil
        case .light:
            nativeAppearance = NSAppearance(named: .aqua)
        case .dark:
            nativeAppearance = NSAppearance(named: .darkAqua)
        }

        if NSApp.appearance?.name != nativeAppearance?.name {
            NSApp.appearance = nativeAppearance
        }
        // Transient panels inherit the application appearance. Applying normal
        // window chrome to them changes their material and can retire an editor
        // or a pending mouse action while a choice is being committed.
        let mainWindows = NSApp.windows.filter { ElephantoMainWindowSizing.owns($0) }
        mainWindows.forEach { window in
            if window.appearance?.name != nativeAppearance?.name {
                window.appearance = nativeAppearance
            }
            if window.tabbingMode != .disallowed { window.tabbingMode = .disallowed }
            if !FirstLaunchWindowStyle.reapply(in: window) {
                FirstLaunchWindowStyle.applyNormal(to: window)
            }
            if !(window is NSPanel) {
                positionMainWindowControls(in: window)
            }
        }
        DispatchQueue.main.async {
            NSApp.windows
                .filter { ElephantoMainWindowSizing.owns($0) }
                .forEach(positionMainWindowControls(in:))
            removeWindowTabMenuItems()
        }
    }

    /// Keeps the native traffic-light group comfortably inside the rounded sidebar panel.
    /// AppKit still owns the controls and all of their standard actions and states.
    func positionMainWindowControls(in window: NSWindow) {
        let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let buttons = buttonTypes.compactMap(window.standardWindowButton)
        guard buttons.count == buttonTypes.count, let container = buttons.first?.superview else { return }

        let compact = window.frame.width < 1_060
        let panelInset: CGFloat = compact ? 8 : 10
        let controlInset: CGFloat = 13
        let interButtonSpacing: CGFloat = 9
        var nextX = panelInset + controlInset

        for button in buttons {
            let centeredY = (container.bounds.height - button.frame.height) / 2
            let origin = NSPoint(x: nextX, y: max(centeredY - 7, 0))
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
            nextX += button.frame.width + interButtonSpacing
        }
    }

}

/// Makes the first-install artwork continuous behind the native traffic lights.
struct FirstLaunchWindowStyle: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowStyleView {
        WindowStyleView()
    }

    func updateNSView(_ nsView: WindowStyleView, context: Context) {
        nsView.applyStyle()
    }

    static func dismantleNSView(_ nsView: WindowStyleView, coordinator: Void) {
        // SwiftUI may detach the representable before calling dismantle.
        // Restore its actual owner, never a guessed key or main window.
        nsView.restoreNormalStyle()
    }

    static func isActive(in window: NSWindow) -> Bool {
        guard let contentView = window.contentView else { return false }
        return findStyleView(in: contentView) != nil
    }

    @discardableResult
    static func reapply(in window: NSWindow) -> Bool {
        guard let contentView = window.contentView,
              let styleView = findStyleView(in: contentView) else { return false }
        styleView.applyStyle()
        return true
    }

    static func apply(to window: NSWindow) {
        applyFirstLaunchStyle(to: window)
    }

    static func applyNormal(to window: NSWindow) {
        // Keep full-size content beneath native traffic lights while painting
        // the same solid canvas behind the titlebar, so desktop windows cannot
        // show through if SwiftUI has not laid out that safe area yet.
        applyCommonChrome(to: window)
        let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let background: NSColor = dark
            ? NSColor(srgbRed: 0.07, green: 0.10, blue: 0.14, alpha: 1)
            : .white
        // These setters notify NSHostingView even when a value is unchanged.
        // Reapplying during a color-scheme update must not schedule another layout pass.
        if window.backgroundColor != background { window.backgroundColor = background }
        if !window.isOpaque { window.isOpaque = true }
        if let frame = window.contentView?.superview {
            if !frame.wantsLayer { frame.wantsLayer = true }
            if frame.layer?.backgroundColor != nil { frame.layer?.backgroundColor = nil }
        }
    }

    private static func applyCommonChrome(to window: NSWindow) {
        if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
        if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
        if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
        if window.titlebarSeparatorStyle != .none { window.titlebarSeparatorStyle = .none }
    }

    private static func applyFirstLaunchStyle(to window: NSWindow) {
        applyCommonChrome(to: window)
        // SwiftUI creates an empty unified toolbar for the scene. AppKit still
        // draws its lower boundary when that toolbar is merely hidden, so detach
        // it throughout first use. The scene defines no toolbar items, so it can
        // remain detached when returning from a Help-launched tour.
        if let toolbar = window.toolbar {
            toolbar.showsBaselineSeparator = false
            toolbar.isVisible = false
            window.toolbar = nil
        }
        // The scene uses SwiftUI's hidden-titlebar style, so its own surface
        // reaches behind the native controls. Keep AppKit transparent here to
        // avoid drawing a second horizontal background over that surface.
        if window.backgroundColor != .clear { window.backgroundColor = .clear }
        if window.isOpaque { window.isOpaque = false }
        if let themeFrame = window.contentView?.superview {
            if !themeFrame.wantsLayer { themeFrame.wantsLayer = true }
            if themeFrame.layer?.backgroundColor != NSColor.clear.cgColor {
                themeFrame.layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
    }

    private static func findStyleView(in view: NSView) -> WindowStyleView? {
        if let styleView = view as? WindowStyleView { return styleView }
        for child in view.subviews {
            if let styleView = findStyleView(in: child) { return styleView }
        }
        return nil
    }

    final class WindowStyleView: NSView {
        private weak var styledWindow: NSWindow?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let styledWindow, styledWindow !== newWindow { restoreNormalStyle() }
            super.viewWillMove(toWindow: newWindow)
        }

        func restoreNormalStyle() {
            guard let owner = styledWindow ?? window else { return }
            FirstLaunchWindowStyle.applyNormal(to: owner)
            styledWindow = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyStyle()
            DispatchQueue.main.async { [weak self] in self?.applyStyle() }
        }

        func applyStyle() {
            guard let window else { return }
            styledWindow = window
            FirstLaunchWindowStyle.applyFirstLaunchStyle(to: window)
        }
    }
}
