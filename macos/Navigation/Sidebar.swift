import SwiftUI
import AppKit
import OpenDirectory
import Foundation

// Sidebar layout and selection, including the Help and Support link.

// Pass ordinary clicks and drags to SwiftUI. Only secondary clicks belong to
// this view, including the macOS Control-click equivalent.
private struct SidebarArrangeClick: NSViewRepresentable {
    let arrange: () -> Void

    final class Target: NSView {
        var arrange: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent,
                  event.type == .rightMouseDown ||
                    (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            else { return nil }
            return super.hitTest(point)
        }

        override func rightMouseDown(with event: NSEvent) { arrange?() }
        override func mouseDown(with event: NSEvent) { arrange?() }
        override func isAccessibilityElement() -> Bool { false }
    }

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ target: Target, context: Context) { target.arrange = arrange }
}

/// A badge-only reel, independent of SwiftUI's text transition and scene focus.
struct SyncHistoryBadgeDigits: View, Animatable {
    var value: Double
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    static func label(_ count: Int) -> String { count >= 100 ? "99+" : String(count) }

    var body: some View {
        let bounded = min(100, max(0, value))
        let lower = Int(bounded.rounded(.down))
        let upper = min(100, lower + 1)
        let fraction = CGFloat(bounded - Double(lower))
        let from = Array(Self.label(lower).reversed())
        let to = Array(Self.label(upper).reversed())
        let slots = fraction == 0 ? from.count : max(from.count, to.count)
        HStack(spacing: 0) {
            ForEach(Array((0..<slots).reversed()), id: \.self) { index in
                let old = index < from.count ? String(from[index]) : " "
                let next = index < to.count ? String(to[index]) : " "
                ZStack {
                    Text(old).offset(y: old == next ? 0 : -fraction * 12)
                    if old != next && fraction > 0 {
                        Text(next).offset(y: (1 - fraction) * 12)
                    }
                }
                .frame(width: 6, height: 12)
                .clipped()
            }
        }
        .font(.system(size: 9, weight: .bold)).monospacedDigit()
        .accessibilityHidden(true)
    }
}

struct SyncHistoryBadgeButton: View {
    let count: Int
    let foreground: Color
    let fill: Color
    let open: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.elephantoReduceMotionForPreview) private var previewReduceMotion

    var body: some View {
        let visibleCount = Double(min(count, 100))
        KeyboardButton(action: open) {
            HStack(spacing: 2) {
                Image(systemName: "bell.fill").font(.system(size: 8, weight: .semibold))
                SyncHistoryBadgeDigits(value: visibleCount)
                    .animation(reduceMotion || previewReduceMotion ? nil : .easeInOut(duration: 0.36),
                               value: visibleCount)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 5).frame(height: 18)
            .background(fill, in: Capsule())
            .overlay(Capsule().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2)
                .allowsHitTesting(false))
            .contentShape(Rectangle())
        }
        .customHoverHighlight()
        .accessibilityLabel("\(count) unread notifications")
        .buttonStyle(.plain)
        .elephantoClickableShape(cornerRadius: .infinity)
        .accessibilityHint("Opens Notifications")
        .accessibilityIdentifier("SyncHistoryProfileBadge")
    }
}

struct SyncHistoryBadgePop: ViewModifier {
    // A nil count is an unproven snapshot, not a measured zero.
    let count: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.elephantoReduceMotionForPreview) private var previewReduceMotion
    private var animate: Bool { !reduceMotion && !previewReduceMotion }
    @State private var previous: Int?
    @State private var scale: CGFloat = 1
    @State private var settle: Task<Void, Never>?

    static func shouldPop(from previous: Int?, to count: Int?) -> Bool {
        guard let previous, let count else { return false }
        return count > previous
    }

    func body(content: Content) -> some View {
        content
            .scaleEffect(animate ? scale : 1)
            .offset(y: animate ? (1 - scale) * 12 : 0)
            .onAppear { previous = count }
            .onChange(of: count) { next in
                let shouldPop = Self.shouldPop(from: previous, to: next)
                previous = next
                guard shouldPop, animate else {
                    if next == nil || next == 0 { reset() }
                    return
                }
                reset()
                withAnimation(.spring(response: 0.16, dampingFraction: 0.78)) { scale = 1.26 }
                settle = Task { @MainActor in
                    do { try await Task.sleep(nanoseconds: 120_000_000) }
                    catch { return }
                    guard !Task.isCancelled else { return }
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.56)) { scale = 1 }
                }
            }
            .onChange(of: animate) { enabled in
                if !enabled { reset() }
            }
            .onDisappear { reset() }
    }

    private func reset() {
        settle?.cancel()
        settle = nil
        var immediate = Transaction(animation: nil)
        immediate.disablesAnimations = true
        withTransaction(immediate) { scale = 1 }
    }
}

private enum SidebarQuickHelp {
    static let delay: TimeInterval = 0.2 // Profile controls keep their current delay.
    static func delay(iconOnly: Bool) -> TimeInterval { iconOnly ? 0 : 0.6 }
}

enum ElephantoSidebarLayout {
    static let width: CGFloat = 96
    static let brandMarkSize: CGFloat = 48
    static func borderInset(compact: Bool) -> CGFloat {
        let original: CGFloat = compact ? 8 : 10
        return original + (width - 2 * original) * 0.025
    }
    // Preserve the navigation origin after removing the 44pt toggle and 14pt gap.
    static let reservedHeaderSpace: CGFloat = 58
    // Keep the logo in its slot; the latest layout moves navigation down one additional 54pt row.
    static let navigationRowOffset: CGFloat = 108
}

enum SidebarUserName {
    static let maximumLength = 15

    static func normalized(_ value: String, fallback: String = "User") -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? (fallbackName.isEmpty ? "User" : fallbackName) : trimmed
        return String(name.prefix(maximumLength))
    }

    static var systemDefault: String {
        let firstName = NSFullUserName().split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        return normalized(firstName, fallback: NSUserName())
    }

    static func savedValue(_ value: String, systemDefault: String = SidebarUserName.systemDefault) -> String {
        normalized(value, fallback: systemDefault)
    }

    static func editorWidth(for value: String, compact: Bool) -> CGFloat {
        let characterWidth: CGFloat = compact ? 9.5 : 10.5
        let minimum: CGFloat = compact ? 54 : 60
        let maximum: CGFloat = compact ? 144 : 168
        return min(maximum, max(minimum, CGFloat(max(value.count, 1)) * characterWidth + 14))
    }

    static func profileReservedWidth(compact: Bool) -> CGFloat {
        compact ? 204 : 228
    }
}

private struct SidebarUserNameShade: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.elephantoLiquidGlass) private var glass
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        if scheme == .dark && glass != .normal && enabled && !reduceTransparency && contrast != .increased {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(0.03))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Empty canvas clicks do not necessarily resign AppKit's field editor.
/// Observe only this editor's window and leave the original click untouched.
private struct SidebarUserNameOutsideClick: NSViewRepresentable {
    let commit: () -> Void

    func makeNSView(context: Context) -> Observer { Observer() }
    func updateNSView(_ view: Observer, context: Context) { view.commit = commit }
    static func dismantleNSView(_ view: Observer, coordinator: ()) { view.stop() }

    final class Observer: NSView {
        var commit: (() -> Void)?
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      !self.isHiddenOrHasHiddenAncestor,
                      self.bounds.width > 0, self.bounds.height > 0,
                      !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                self.commit?()
                return event
            }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// One account portrait source shared by the page header; injectable for disposable native QA.
@MainActor
final class MacAccountPortraitStore: ObservableObject {
    static let shared = MacAccountPortraitStore()
    @Published private(set) var portrait: NSImage?
    private let loader: @Sendable () async -> Data?
    private var loaded = false
    private var pending: Task<Data?, Never>?
    init(loader: @escaping @Sendable () async -> Data? = { await MacAccountPortraitStore.readAccountPhoto() }) { self.loader = loader }
    func loadIfNeeded() async -> NSImage? {
        if loaded { return portrait }
        if pending == nil {
            let read = loader
            pending = Task.detached(priority: .utility) { await read() }
        }
        let data = await pending?.value
        if !loaded {
            portrait = data.flatMap { NSImage(data: $0) }
            loaded = true // Also retain the fallback when the account has no photo.
            pending = nil
        }
        return portrait
    }
    nonisolated static func readAccountPhoto() async -> Data? {
        await Task.detached(priority: .utility) { () -> Data? in
            guard let node = try? ODNode(session: ODSession.default(), type: UInt32(kODNodeTypeAuthentication)),
                  let record = try? node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(),
                                                attributes: [kODAttributeTypeJPEGPhoto]),
                  let photos = try? record.values(forAttribute: kODAttributeTypeJPEGPhoto) else { return nil }
            return photos.first as? Data
        }.value
    }
}

struct MacAccountAvatarButton: View {
    let compact: Bool
    let useSystemPhoto: Bool
    var portraitOverride: NSImage? = nil
    @ObservedObject var photoStore = MacAccountPortraitStore.shared
    let action: () -> Void
    @State private var notificationsHovered = false
    @State private var notificationsHelpSuppressedUntilExit = false

    private func activateNotifications() {
        notificationsHelpSuppressedUntilExit = notificationsHovered
        NotificationCenter.default.post(name: .elephantoDismissQuickHelp, object: nil)
        action()
    }

    var body: some View {
        let portrait = portraitOverride ?? (useSystemPhoto ? photoStore.portrait : nil)
        let size: CGFloat = compact ? 40 : 44
        KeyboardButton(action: activateNotifications) {
            Group {
                if let portrait { Image(nsImage: portrait).resizable().scaledToFill() }
                else { Image(systemName: "person.crop.circle.fill").resizable().scaledToFit().foregroundStyle(ElephantoSecondaryText()) }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .contentShape(Circle())
        }
        .background {
            if portrait != nil { NativeLayoutMarker(portraitOverride == nil ? "profile-portrait-loaded" : "profile-sample-portrait") }
        }
        .buttonStyle(.plain)
        .elephantoNativeControlGlass(radius: size / 2)
        .elephantoClickableShape(cornerRadius: .infinity)
        .quickHelp(notificationsHelpSuppressedUntilExit ? "" : "Notifications",
                   delay: QuickHelpTrackingNSView.presentationDelay, style: .sidebarNeutral)
        .accessibilityHint("Notifications")
        .onHover { inside in
            notificationsHovered = inside
            if !inside { notificationsHelpSuppressedUntilExit = false }
        }
        .onDisappear {
            notificationsHovered = false
            notificationsHelpSuppressedUntilExit = false
        }
        .keyboardControlLabel("Open Sync History")
        .task {
            guard useSystemPhoto else { return }
            _ = await photoStore.loadIfNeeded()
        }
    }
}

enum AutomaticUpdateLaunchPolicy {
    static func canCheck(
        automaticUpdatesEnabled: Bool,
        agreementIsAccepted: Bool,
        updateIsUnchecked: Bool,
        runningTests: Bool
    ) -> Bool {
        automaticUpdatesEnabled && agreementIsAccepted && updateIsUnchecked && !runningTests
    }
}

/// Both selection layers paint inside the existing navigation frames.
struct SidebarSelectionGlass: View {
    enum Layer { case row, tile }
    let item: RemindersSidebarItem
    let layer: Layer
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var dark: Bool { scheme == .dark }
    private var solid: Bool { reduceTransparency || contrast == .increased }
    private var base: Color { dark ? Color(red: 0.073, green: 0.099, blue: 0.14) : .white }
    @Environment(\.elephantoLiquidGlass) private var glass
    var hovered = false
    private var strength: Double { 0.68 * glass.intensity }

    private static func hue(for item: RemindersSidebarItem) -> Color {
        item == .storageCache ? Color(red: 0.18, green: 0.76, blue: 0.92) : item.color
    }

    static func glyph(for item: RemindersSidebarItem, scheme: ColorScheme) -> Color {
        guard scheme == .light else { return .white }
        let readable = ElephantoReadableTint.color(hue(for: item), for: .light)
        guard let rgb = NSColor(readable).usingColorSpace(.sRGB) else { return readable }
        // Mix 29% black without requiring the newer SwiftUI Color.mix API.
        return Color(.sRGB, red: Double(rgb.redComponent) * 0.71,
                     green: Double(rgb.greenComponent) * 0.71, blue: Double(rgb.blueComponent) * 0.71)
    }

    @ViewBuilder private var normalSelection: some View {
        switch layer {
        case .row:
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(item.color.opacity(dark ? 0.09 : 0.055))
                .overlay(alignment: .leading) {
                    Capsule().fill(item.color.opacity(dark ? 0.85 : 0.75))
                        .frame(width: 3, height: 24).padding(.leading, 3)
                }
        case .tile:
            let tile = RoundedRectangle(cornerRadius: 12, style: .continuous)
            let fill = hovered ? (dark ? 0.31 : 0.22) : (dark ? 0.25 : 0.16)
            let border = hovered ? (dark ? 0.70 : 0.58) : (dark ? 0.60 : 0.48)
            tile.fill(.ultraThinMaterial)
                .overlay { tile.fill(item.color.opacity(fill)) }
                .overlay { tile.strokeBorder(item.color.opacity(border), lineWidth: 1) }
        }
    }

    var body: some View {
        if glass == .normal && !solid { normalSelection }
        else { enhancedSelection }
    }

    @ViewBuilder private var enhancedSelection: some View {
        let hue = Self.hue(for: item)
        let shine = LinearGradient(colors: [.white.opacity(dark ? 0.55 : 1), .white.opacity(0.08),
            hue.opacity(0.30), .white.opacity(dark ? 0.32 : 0.86)], startPoint: .topLeading, endPoint: .bottomTrailing)
        let edge = Self.glyph(for: item, scheme: scheme)
        switch layer {
        case .row:
            let row = RoundedRectangle(cornerRadius: 11, style: .continuous)
            ZStack(alignment: .leading) {
                if solid { row.fill(base) }
                row.fill(hue.opacity((dark ? 0.09 : 0.055) + strength * (dark ? 0.27 : 0.20)))
                if solid {
                    row.strokeBorder(edge, lineWidth: 1.5)
                } else {
                    row.fill(LinearGradient(colors: [.white.opacity(strength * (dark ? 0.14 : 0.42)),
                        .clear, hue.opacity(strength * 0.14)], startPoint: .top, endPoint: .bottom))
                    row.strokeBorder(hue.opacity(strength * 0.44), lineWidth: 0.8)
                    row.inset(by: 0.7).strokeBorder(shine, lineWidth: 1.1).opacity(strength)
                }
                Capsule().fill(solid ? edge : hue.opacity(min(1, (dark ? 0.85 : 0.75) + 0.24 * strength)))
                    .frame(width: 3, height: 24).padding(.leading, 4)
            }
        case .tile:
            let tile = RoundedRectangle(cornerRadius: 12, style: .continuous)
            ZStack {
                tile.fill(base.opacity(dark || solid ? 1 : 0.6))
                tile.fill(hue.opacity(solid ? 0.22 : (dark ? 0.56 : 0.40)))
                if solid {
                    tile.strokeBorder(edge, lineWidth: 1.5)
                } else {
                    tile.fill(LinearGradient(stops: [
                        .init(color: .white.opacity((dark ? 0.45 : 0.87) * strength), location: 0),
                        .init(color: .white.opacity(0.08 * glass.intensity), location: 0.33),
                        .init(color: .clear, location: 0.52),
                        .init(color: hue.opacity(0.18 * glass.intensity), location: 0.86),
                        .init(color: .white.opacity(strength * 0.16), location: 1)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing))
                    tile.fill(RadialGradient(colors: [.white.opacity((dark ? 0.23 : 0.48) * strength), .clear],
                        center: UnitPoint(x: 0.63, y: 1.15), startRadius: 1, endRadius: 19))
                    tile.strokeBorder(hue.opacity(0.43 + strength * 0.36), lineWidth: 0.9)
                    tile.inset(by: 0.8).strokeBorder(shine, lineWidth: 0.8 + strength * 0.65)
                        .opacity(glass.intensity)
                }
            }
            .shadow(color: solid ? .clear : hue.opacity((dark ? 0.48 : 0.32) * strength),
                    radius: 2 + 4 * strength, y: 1 + strength)
        }
    }
}

/// Hover affects one row, not the app root or its retained storage workspace.
private struct SidebarRowHover<Content: View>: View {
    let reordering: Bool
    let entered: () -> Void
    let content: (Bool) -> Content
    @State private var hovered = false

    var body: some View {
        content(hovered && !reordering)
            .onHover { inside in
                guard !reordering, hovered != inside else { return }
                hovered = inside
                if inside { entered() }
            }
            .onChange(of: reordering) { _ in hovered = false }
    }
}

/// Play one small symbol-specific response when a navigation row is entered or focused.
/// The button frame stays still so pointer and keyboard hit targets do not move.
/// Keep the existing arranged outline, but enlarge only the tile being
/// physically dragged. The 44-point tile stays inside its fixed 50-point row.
struct SidebarArrangementDragScale: ViewModifier {
    let arranged: Bool
    let dragging: Bool
    private var motion = ElephantoMotion()
    static func factor(arranged: Bool, dragging: Bool, motionEnabled: Bool) -> CGFloat {
        guard arranged else { return 1 }
        return dragging && motionEnabled ? 1.12 : 1.06
    }
    func body(content: Content) -> some View {
        content
            .scaleEffect(Self.factor(arranged: arranged, dragging: dragging, motionEnabled: motion.enabled))
            .animation(motion.enabled ? .easeOut(duration: 0.12) : nil, value: dragging)
    }
}

private struct SidebarAnimatedIcon: View {
    let item: RemindersSidebarItem
    let compact: Bool
    let selected: Bool
    let hovered: Bool
    let allowAnimation: Bool
    @Environment(\.elephantoLiquidGlass) private var glass
    @Environment(\.colorScheme) private var colorScheme
    @State private var playing = false
    @State private var lastPlayedNavigationTrigger = 0
    @Environment(\.elephantoParentIconTrigger) private var navigationTrigger
    private var navigationMotion = ElephantoMotion()

    private var canAnimate: Bool { navigationMotion.enabled && allowAnimation }

    private var tileFillOpacity: Double {
        if hovered { return colorScheme == .dark ? 0.31 : 0.22 }
        return colorScheme == .dark ? 0.20 : 0.10
    }

    private var tileBorderOpacity: Double {
        if hovered { return colorScheme == .dark ? 0.70 : 0.58 }
        return colorScheme == .dark ? 0.34 : 0.18
    }

    private var motion: (angle: Double, x: CGFloat, y: CGFloat, scale: CGFloat) {
        guard canAnimate && playing else { return (0, 0, 0, 1) }
        switch item {
        case .dashboard: return (-9, 0, -2, 1.13)
        case .storageCache: return (0, 0, -2, 1.08)
        case .elephantoPlan: return (-5, 0, -3, 1.12)
        case .schedule: return (18, 0, 0, 1.08)
        case .history: return (-20, 0, 0, 1.08)
        case .restore: return (-7, -4, 0, 1.10)
        case .preferences: return (35, 0, 0, 1.08)
        case .help: return (0, 0, -3, 1.16)
        }
    }

    var body: some View {
        Image(systemName: item.systemImage)
            .font(.system(size: 21, weight: .semibold))
            .foregroundStyle(selected && glass != .normal ? SidebarSelectionGlass.glyph(for: item, scheme: colorScheme) :
                (selected || colorScheme == .dark ? ElephantoReadableTint.color(item.color, for: colorScheme) : item.color))
            .rotationEffect(.degrees(motion.angle))
            .offset(x: motion.x, y: motion.y)
            .scaleEffect(motion.scale)
            .frame(width: 44, height: 44)
            .background {
                if selected {
                    SidebarSelectionGlass(item: item, layer: .tile, hovered: hovered)
                        .background(NativeLayoutMarker("sidebar-selected-tile-" + item.rawValue))
                } else {
                    let tile = RoundedRectangle(cornerRadius: 12, style: .continuous)
                    tile.fill(.ultraThinMaterial)
                        .overlay { tile.fill(item.color.opacity(tileFillOpacity)) }
                        .overlay(ElephantoBalancedGlass(tint: item.color, radius: 12, surface: .badge, drawsOutline: false))
                        .overlay { tile.strokeBorder(item.color.opacity(tileBorderOpacity), lineWidth: 1) }
                }
            }
            .scaleEffect(hovered && canAnimate ? 1.07 : (selected && canAnimate ? 1.03 : 1))
            .shadow(color: hovered ? item.color.opacity(colorScheme == .dark ? 0.28 : 0.18) : .clear,
                    radius: 9, y: 2)
            .animation(canAnimate ? .spring(response: 0.30, dampingFraction: 0.72) : nil, value: selected)
            .animation(canAnimate ? .spring(response: 0.26, dampingFraction: 0.68) : nil, value: hovered)
            .task(id: "\(hovered)#\(canAnimate)#\(navigationTrigger)") {
                playing = false
                guard canAnimate,
                      hovered || navigationTrigger != lastPlayedNavigationTrigger else { return }
                lastPlayedNavigationTrigger = navigationTrigger
                withAnimation(.easeInOut(duration: 0.23)) { playing = true }
                do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.23)) { playing = false }
            }
            .accessibilityHidden(true)
    }
}

extension RemindersContentView {
    // MARK: Sidebar

    /// Fixed icon navigation keeps the content canvas stable on every page.
    func sidebar(compact: Bool) -> some View {
        let panelVerticalInset: CGFloat = compact ? 7 : 8

        return VStack(alignment: .leading, spacing: 0) {
            sidebarIconRail()
        }
        .task(id: automaticUpdateTaskID) {
            let agreementIsAccepted = ElephantoEULAAcceptance.isAccepted(acceptedEULAReceipt)
            guard AutomaticUpdateLaunchPolicy.canCheck(
                automaticUpdatesEnabled: automaticUpdatesEnabled,
                agreementIsAccepted: agreementIsAccepted,
                updateIsUnchecked: updates.status == .unchecked,
                runningTests: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            ), updates.isConfiguredForUpdates else { return }
            await updates.checkAndPresent(onlyWhenUpdateAvailable: true)
        }
        .background {
            // Keep the same canvas color on both sides of the window. The rail
            // uses only a quiet edge; selected rows and icons retain their glass.
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(borderColor.opacity(colorScheme == .dark ? 0.38 : 0.56), lineWidth: 1)
                .background(NativeLayoutMarker("sidebar-border-frame"))
                .padding(.horizontal, ElephantoSidebarLayout.borderInset(compact: compact))
                // Use the same inset at both ends so the panel follows the outer
                // window frame evenly from the title bar through the footer.
                .padding(.vertical, panelVerticalInset)
                // The narrow rail must start below the native titlebar. Extending
                // its outline into that safe area draws behind the traffic lights.
                .ignoresSafeArea(.container, edges: [])
                .allowsHitTesting(false)
        }
        .background(Color.clear)
    }

    private func sidebarIconRail() -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                ForEach(SidebarNavigationOrder.items(saved: sidebarNavigationOrder)) { item in
                    reorderableSidebarRow(item)
                }
            }
            .padding(.horizontal, 12)
            .background(NativeLayoutMarker("sidebar-navigation-icons"))
            .padding(.top, sidebarTopInset + ElephantoSidebarLayout.reservedHeaderSpace
                     + ElephantoSidebarLayout.navigationRowOffset)

            Spacer(minLength: 20)

            sidebarSupportSection(compact: true, iconOnly: true)
                .offset(y: -10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.elephantoSidebarArranging, isReorderingSidebar)
        .onHover { inside in
            if !inside && !isReorderingSidebar { sidebarDialCrossed(nil) }
        }
        .onMoveCommand { direction in
            guard isReorderingSidebar, let item = focusedSidebarItem else { return }
            let items = SidebarNavigationOrder.items(saved: sidebarNavigationOrder)
            guard let index = items.firstIndex(of: item) else { return }
            let target = index + (direction == .up ? -1 : direction == .down ? 1 : 0)
            guard items.indices.contains(target) else { return }
            moveSidebarItem(item, to: items[target])
        }
        .onExitCommand { finishSidebarReordering() }
        .onChange(of: sidebarDragGestureActive) { active in
            guard !active, let item = sidebarArrangeItem else { return }
            // A button can cancel the simultaneous drag when the pointer crosses
            // another row. GestureState still resets, so always settle the drop.
            DispatchQueue.main.async {
                guard !sidebarDragGestureActive, sidebarArrangeItem == item else { return }
                sidebarDragEnded(item)
            }
        }
        .overlay(alignment: .top) {
            if isReorderingSidebar {
                VStack(spacing: 5) {
                    KeyboardButton {
                        finishSidebarReordering()
                    } label: {
                        Text("Done")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .elephantoBalancedGlass(radius: 13, surface: .control)
                            .background(.regularMaterial, in: Capsule())
                            .contentShape(Capsule())
                            .elephantoClickableShape(cornerRadius: .infinity)
                    }
                    .buttonStyle(.plain)
                    .elephantoKeyboardFocusable()
                    .keyboardControlLabel("Finish arranging sidebar")
                    .elephantoClickableShape(cornerRadius: .infinity)
                    if !sidebarDragGestureActive {
                        Text("Drag an icon up or down.")
                            .font(.caption)
                            .foregroundStyle(ElephantoReadableTint(blue))
                            .multilineTextAlignment(.center)
                            .frame(width: ElephantoSidebarLayout.width - 28)
                            .fixedSize(horizontal: false, vertical: true)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.top, sidebarTopInset + 82)
            }
        }
        .overlay(alignment: .top) {
            Image(ElephantoBranding.currentMarkAsset)
                .resizable().scaledToFit()
                .frame(width: ElephantoSidebarLayout.brandMarkSize, height: ElephantoSidebarLayout.brandMarkSize)
                .background(NativeLayoutMarker("sidebar-app-icon"))
                .frame(width: 48, height: 48)
                .background(ElephantoBranding.tileGradient,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.blue.opacity(colorScheme == .dark ? 0.45 : 0.24), lineWidth: 1))
                .frame(width: 50, height: 50)
                .padding(.top, sidebarTopInset + 6)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
        .background(NativeLayoutMarker("sidebar-fixed-rail"))
    }

    private func reorderableSidebarRow(_ item: RemindersSidebarItem) -> some View {
        sidebarRow(item, compact: true, iconOnly: true)
            .zIndex(sidebarArrangeItem == item ? 1 : 0)
            .accessibilityHint(isReorderingSidebar
                ? "Drag an icon up or down. Press Escape to finish."
                : "Right-click to arrange sidebar icons")
            .overlay { SidebarArrangeClick { beginSidebarReordering(item) } }
            .accessibilityAction(named: "Arrange sidebar icons") { beginSidebarReordering(item) }
            .highPriorityGesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .updating($sidebarDragGestureActive) { _, active, _ in active = true }
                    .onChanged { value in sidebarDragChanged(item, translation: value.translation.height) }
                    .onEnded { _ in sidebarDragEnded(item) },
                including: isReorderingSidebar ? .all : .subviews
            )
    }

    private func beginSidebarReordering(_ item: RemindersSidebarItem) {
        sidebarArrangeItem = item
        NotificationCenter.default.post(name: .elephantoDismissQuickHelp, object: nil)
        focusedSidebarItem = item
        isReorderingSidebar = true
        _ = sidebarDialFeedback.dragged(translation: 0, at: ProcessInfo.processInfo.systemUptime, enabled: false)
    }

    func finishSidebarReordering() {
        guard isReorderingSidebar else { return }
        focusedSidebarItem = nil
        isReorderingSidebar = false
        sidebarArrangeItem = nil
        sidebarDragOriginIndex = nil
        sidebarDialCrossed(nil)
    }

    private func sidebarDragChanged(_ item: RemindersSidebarItem, translation: CGFloat) {
        guard isReorderingSidebar else { return }
        if sidebarDragOriginIndex == nil {
            sidebarArrangeItem = item
            sidebarDragOriginIndex = SidebarNavigationOrder.items(saved: sidebarNavigationOrder)
                .firstIndex(of: item)
        }
        guard sidebarArrangeItem == item, let origin = sidebarDragOriginIndex else { return }
        if sidebarDialFeedback.dragged(translation: translation, at: ProcessInfo.processInfo.systemUptime,
                                       enabled: controlSoundsEnabled && storageMapDialSoundEnabled) {
            StorageMapDialSound.play()
        }
        let items = SidebarNavigationOrder.items(saved: sidebarNavigationOrder)
        let target = min(max(origin + Int((translation / 54).rounded()), 0), items.count - 1)
        if let current = items.firstIndex(of: item), current != target {
            // Reorder the original row at each crossed slot. Its neighboring
            // rows make room without drawing a second icon over the content.
            sidebarNavigationOrder = SidebarNavigationOrder.saved(
                SidebarNavigationOrder.moving(item, to: items[target], in: items)
            )
        }
    }

    private func sidebarDragEnded(_ item: RemindersSidebarItem) {
        if sidebarArrangeItem == item { finishSidebarReordering() }
    }

    private func moveSidebarItem(_ item: RemindersSidebarItem, to destination: RemindersSidebarItem) {
        let items = SidebarNavigationOrder.items(saved: sidebarNavigationOrder)
        let reordered = SidebarNavigationOrder.moving(item, to: destination, in: items)
        guard reordered != items, let current = items.firstIndex(of: item),
              let target = reordered.firstIndex(of: item) else { return }
        tickForSidebarMove(from: current, to: target)
        withAnimation(.easeInOut(duration: 0.2)) {
            sidebarNavigationOrder = SidebarNavigationOrder.saved(reordered)
        }
    }

    private func tickForSidebarMove(from current: Int, to target: Int) {
        // Seed the starting slot silently, including on the first drag event.
        _ = sidebarDialFeedback.crossed(String(current), at: ProcessInfo.processInfo.systemUptime, enabled: false)
        sidebarDialCrossed(String(target))
    }

    private func sidebarDialCrossed(_ target: String?) {
        if sidebarDialFeedback.crossed(target, at: ProcessInfo.processInfo.systemUptime,
                                      enabled: controlSoundsEnabled && storageMapDialSoundEnabled) {
            StorageMapDialSound.play()
        }
    }

    private var automaticUpdateTaskID: String {
        [
            automaticUpdatesEnabled ? "enabled" : "disabled",
            ElephantoEULAAcceptance.isAccepted(acceptedEULAReceipt) ? "eula-accepted" : "eula-required",
            currentInstallationIdentifier
        ].joined(separator: "|")
    }

    private func sidebarSupportSection(compact: Bool, iconOnly: Bool = false) -> some View {
        VStack(spacing: 0) {
            KeyboardButton {
                playControlSound()
                selection = .help
            } label: {
                sidebarRowLabel(.help, compact: compact, iconOnly: iconOnly)
            }
            .buttonStyle(.plain)
            .elephantoKeyboardFocusable()
            .keyboardControlLabel(RemindersSidebarItem.help.title)
            .sidebarNavigationHelp(isReorderingSidebar ? "" : RemindersSidebarItem.help.title, item: .help, iconOnly: iconOnly)
            .focused($focusedSidebarItem, equals: .help)
            // The badge has an independent action without claiming rail width.
            .overlay(alignment: .topTrailing) {
                if updates.hasIgnoredAvailableUpdate {
                    KeyboardButton {
                        Task { await updates.presentIgnoredUpdate() }
                    } label: {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: compact ? 17 : 19, weight: .semibold))
                            .foregroundStyle(blue)
                            .frame(width: compact ? 18 : 20, height: compact ? 18 : 20)
                            .contentShape(Rectangle())
                    }
                    .elephantoPlainGlassButton(radius: 10)
                    .elephantoKeyboardFocusable()
                    .sidebarNavigationHelp(isReorderingSidebar ? "" : updates.ignoredUpdateHelp, item: .help, iconOnly: iconOnly)
                    .keyboardControlLabel(updates.ignoredUpdateHelp)
                    .padding(.top, compact ? 3 : 5)
                }
            }
            .frame(height: iconOnly ? 50 : (compact ? 50 : 58))
            .background { if selection == .help { selectedSidebarGlass(.help) } }
            .contentShape(Rectangle())
        }
        .padding(.horizontal, iconOnly ? 13 : (compact ? 5 : 6))
        .padding(.top, compact ? 9 : 11)
        .padding(.bottom, compact ? 5 : 6)
        .overlay(alignment: .top) {
            ElephantoSectionDivider()
                .padding(.horizontal, compact ? 10 : 14)
                .allowsHitTesting(false)
        }
    }

    var displayedSidebarUserName: String {
        if let sidebarUserNameOverride {
            return SidebarUserName.normalized(sidebarUserNameOverride)
        }
        return SidebarUserName.normalized(sidebarUserName, fallback: SidebarUserName.systemDefault)
    }

    func userProfileHeader(compact: Bool) -> some View {
        return HStack(spacing: compact ? 10 : 11) {
            if isEditingSidebarUserName {
                TextField("Name", text: $sidebarUserNameDraft)
                    .literalTextInput()
                    .textFieldStyle(.plain)
                    .font(.system(size: compact ? 16 : 18, weight: .semibold, design: .rounded))
                    .frame(width: SidebarUserName.editorWidth(for: sidebarUserNameDraft, compact: compact))
                    .elephantoBalancedGlass(radius: 6, surface: .badge)
                    .focused($isSidebarUserNameFocused)
                    .onChange(of: isSidebarUserNameFocused) { isFocused in
                        if !isFocused, isEditingSidebarUserName {
                            saveSidebarUserName()
                        }
                    }
                    .onChange(of: sidebarUserNameDraft) { value in
                        if value.count > SidebarUserName.maximumLength {
                            sidebarUserNameDraft = String(value.prefix(SidebarUserName.maximumLength))
                        }
                    }
                    .onSubmit { saveSidebarUserName() }
                    .onExitCommand { cancelSidebarUserNameEdit() }
                    .background(SidebarUserNameOutsideClick(commit: saveSidebarUserName))
                    .keyboardControlLabel("User name, maximum 15 characters")
            } else {
                KeyboardButton(action: beginSidebarUserNameEdit) {
                    Text(displayedSidebarUserName)
                        .font(.system(size: compact ? 16 : 18, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: compact ? 144 : 168, alignment: .trailing)
                }
                .elephantoPlainGlassButton()
                .background(SidebarUserNameShade())
                .elephantoKeyboardFocusable()
                .quickHelp("Edit user name", delay: SidebarQuickHelp.delay, style: .sidebarNeutral)
                .keyboardControlLabel("Edit user name: \(displayedSidebarUserName)")
            }

            MacAccountAvatarButton(
                compact: compact, useSystemPhoto: sidebarUserNameOverride == nil && !QAProfiles.enabled,
                portraitOverride: sidebarUserPortraitOverride
            ) {
                playControlSound()
                openSyncHistory()
            }
            // Shift the portrait four points right within its existing footprint.
            // The badge stays anchored to the same trailing edge and hit region.
            .padding(.leading, 4)
            .padding(.trailing, 4)
            .background(NativeLayoutMarker("profile-portrait-badge-area").allowsHitTesting(false))
            .overlay(alignment: .topTrailing) {
                let badge = currentSyncHistoryBadge
                ZStack {
                    if badge.count > 0 {
                        SyncHistoryBadgeButton(count: badge.count,
                            foreground: badge.hasErrors ? .white : accentTheme.onFill(for: colorScheme),
                            fill: badge.hasErrors ? .red : appAccent) {
                                playControlSound()
                                openSyncHistory()
                            }
                            .offset(y: -4)
                    }
                }
                .modifier(SyncHistoryBadgePop(count: syncHistoryBadgeNamespace == badge.namespace ? badge.count : nil))
                .id(badge.namespace)
            }
        }
        .frame(height: ElephantoPageLayout.profileHeight(compact: compact))
        .fixedSize(horizontal: true, vertical: false)
        .contentShape(Rectangle())
    }

    func beginSidebarUserNameEdit() {
        playControlSound()
        sidebarUserNameDraft = displayedSidebarUserName
        isEditingSidebarUserName = true
        DispatchQueue.main.async {
            if isEditingSidebarUserName { isSidebarUserNameFocused = true }
        }
    }

    func cancelSidebarUserNameEdit() {
        guard isEditingSidebarUserName else { return }
        // Leave editing before clearing focus so the focus-loss save sees a cancellation.
        isEditingSidebarUserName = false
        sidebarUserNameDraft = displayedSidebarUserName
        isSidebarUserNameFocused = false
    }

    func saveSidebarUserName() {
        guard isEditingSidebarUserName else { return }
        playControlSound()
        sidebarUserName = SidebarUserName.savedValue(sidebarUserNameDraft)
        isEditingSidebarUserName = false
        isSidebarUserNameFocused = false
    }

    func sidebarRow(_ item: RemindersSidebarItem, compact: Bool,
                    iconOnly: Bool = false) -> some View {
        // A plain button gives full control over the selected-row background and icon color.
        KeyboardButton {
            guard !isReorderingSidebar else { return }
            playControlSound()
            selection = item
        } label: {
            sidebarRowLabel(item, compact: compact, iconOnly: iconOnly)
            .background { if selection == item { selectedSidebarGlass(item) } }
            .elephantoClickableShape(cornerRadius: 11)
            .contentShape(Rectangle())
        }
        .customHoverHighlight()
        .buttonStyle(.plain)
        .elephantoClickableShape(cornerRadius: 12)
        .elephantoKeyboardFocusable()
        .keyboardControlLabel(item.title)
        .sidebarNavigationHelp(isReorderingSidebar ? "" : item.title,
                               item: item, iconOnly: iconOnly)
        .focused($focusedSidebarItem, equals: item)
    }

    @ViewBuilder
    private func sidebarRowLabel(_ item: RemindersSidebarItem, compact: Bool,
                                 iconOnly: Bool = false) -> some View {
        SidebarRowHover(reordering: isReorderingSidebar, entered: {
            if iconOnly { sidebarDialCrossed(item.rawValue) }
        }) { hovered in
            sidebarRowContent(item, compact: compact, iconOnly: iconOnly, hovered: hovered)
        }
    }

    @ViewBuilder
    private func sidebarRowContent(_ item: RemindersSidebarItem, compact: Bool,
                                   iconOnly: Bool, hovered: Bool) -> some View {
        if iconOnly {
            SidebarAnimatedIcon(item: item, compact: true, selected: selection == item,
                                hovered: hovered,
                                allowAnimation: !isReorderingSidebar)
                .overlay {
                    if sidebarArrangeItem == item {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(item.color.opacity(colorScheme == .light ? 0.09 : 0.16))
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(colorScheme == .light
                                        ? ElephantoReadableTint.color(item.color, for: .light)
                                        : Color.primary.opacity(0.9), lineWidth: 2)
                            }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .modifier(SidebarArrangementDragScale(arranged: sidebarArrangeItem == item,
                    dragging: sidebarDragGestureActive && sidebarArrangeItem == item))
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .contentShape(Rectangle())
        } else {
            HStack(spacing: 13) {
                SidebarAnimatedIcon(item: item, compact: compact, selected: selection == item,
                                    hovered: hovered,
                                    allowAnimation: !isReorderingSidebar)

                Text(item.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(selection == item ? AnyShapeStyle(ElephantoReadableTint(blue)) : AnyShapeStyle(Color.primary))
                    .background(NativeLayoutMarker("contrast-sidebar-" + item.rawValue))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, compact ? 10 : 14)
            // Keep Build 100's icon/text origins and selected-row edges.
            .padding(.trailing, compact && item == .help ? 9 : (compact ? 10 : 14))
            .frame(maxWidth: .infinity)
            .frame(height: compact ? 50 : 58)
            .contentShape(Rectangle())
        }
    }

    private func selectedSidebarGlass(_ item: RemindersSidebarItem) -> some View {
        SidebarSelectionGlass(item: item, layer: .row)
            .background(NativeLayoutMarker("sidebar-selected-row-" + item.rawValue))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

}

private extension View {
    @ViewBuilder
    func sidebarNavigationHelp(_ text: String, item: RemindersSidebarItem, iconOnly: Bool) -> some View {
        if iconOnly {
            quickHelp(text, delay: SidebarQuickHelp.delay(iconOnly: true),
                      style: .sidebar(item), followsPointer: true)
        } else {
            accessibilityHint(Text(text))
        }
    }
}
