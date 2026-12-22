import SwiftUI
import AppKit
import Foundation
import QuartzCore

private struct ElephantoControlSoundOnActivationKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// App controls sound by default. A local opt-out retains explicit previews.
    var elephantoControlSoundOnActivation: Bool {
        get { self[ElephantoControlSoundOnActivationKey.self] }
        set { self[ElephantoControlSoundOnActivationKey.self] = newValue }
    }
}

/// Native value callbacks can arrive inside SwiftUI's AppKit update group.
/// Project pending input immediately, but publish the model on the next queue
/// turn. A render echo cannot enqueue another action; an external model edit wins.
@MainActor
private final class ElephantoDeferredControlBinding<Value: Equatable> {
    private struct Change { let value: Value; let transaction: Transaction }
    private let source: Binding<Value>
    private var changes: [Change] = []
    private var projection: (base: Value, desired: Value)?
    private var scheduled = false
    private var applying = false

    init(_ source: Binding<Value>) { self.source = source }
    var value: Value {
        let actual = source.wrappedValue
        if let projection, actual == projection.base { return projection.desired }
        return actual
    }
    func set(_ value: Value, transaction: Transaction) {
        guard !applying else { return }
        let actual = source.wrappedValue
        if let projection, actual != projection.base {
            changes.removeAll(); self.projection = nil
        }
        guard value != self.value else { return }
        if projection == nil { projection = (actual, value) }
        else { projection?.desired = value }
        changes.append(Change(value: value, transaction: transaction))
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { self.commit() }
    }
    private func commit() {
        scheduled = false
        guard let projection, source.wrappedValue == projection.base else {
            changes.removeAll(); self.projection = nil; return
        }
        let pending = changes; changes.removeAll()
        applying = true
        defer { applying = false; self.projection = nil }
        var expected = projection.base
        for change in pending {
            guard source.wrappedValue == expected else { return }
            self.projection?.base = expected
            ElephantoSoundPlayer.performControlActivation(afterAction: true) {
                source.transaction(change.transaction).wrappedValue = change.value
            }
            expected = change.value
        }
    }
}

extension Binding where Value: Equatable {
    /// Native pickers/steppers opt into deferred publication. Custom calendar
    /// actions retain synchronous validation and the incoming transaction.
    @MainActor func withControlSound(deferred: Bool = false) -> Binding<Value> {
        if deferred {
            let relay = ElephantoDeferredControlBinding(self)
            return Binding(get: { relay.value }, set: { value, transaction in
                relay.set(value, transaction: transaction)
            })
        }
        return Binding(get: { wrappedValue }, set: { value, transaction in
            guard value != wrappedValue else { return }
            ElephantoSoundPlayer.performControlActivation(afterAction: true) {
                self.transaction(transaction).wrappedValue = value
            }
        })
    }
}

private struct ElephantoMotionOverrideKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}
private struct ElephantoReduceMotionForPreviewKey: EnvironmentKey {
    static let defaultValue = false
}
extension EnvironmentValues {
    /// Previews can further reduce motion; they never bypass the system setting.
    var elephantoReduceMotionForPreview: Bool {
        get { self[ElephantoReduceMotionForPreviewKey.self] }
        set { self[ElephantoReduceMotionForPreviewKey.self] = newValue }
    }
}


private struct ElephantoStationaryIconFeedbackKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Scan/cleanup controls pulse in place without changing their action role.
    var elephantoStationaryIconFeedback: Bool {
        get { self[ElephantoStationaryIconFeedbackKey.self] }
        set { self[ElephantoStationaryIconFeedbackKey.self] = newValue }
    }
    /// Native animation fixtures opt in without changing system accessibility settings.
    var elephantoMotionOverride: Bool? {
        get { self[ElephantoMotionOverrideKey.self] }
        set { self[ElephantoMotionOverrideKey.self] = newValue }
    }
}

/// Short, local feedback only: never animate a scan's list or its measurements.
struct ElephantoMotion: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.elephantoReduceMotionForPreview) private var furtherReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isEnabled) private var controlsEnabled
    @Environment(\.elephantoMotionOverride) private var override

    // The launch context is fixed. Accessibility, scene and per-view
    // overrides are still evaluated for each interaction.
    private static let defaultEnabled = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil

    var enabled: Bool { feedbackEnabled(inVisibleMenu: false) }

    /// AppKit sheets can be key while their SwiftUI scene reports inactive.
    /// Only a scoped, visible/key native window in the active app may supply that
    /// missing context; accessibility and the app motion preference still win.
    static func nativeModalFeedbackAllowed(scoped: Bool, visible: Bool, key: Bool,
                                           appActive: Bool, covered: Bool) -> Bool {
        scoped && visible && key && appActive && !covered
    }

    func feedbackEnabled(inVisibleMenu: Bool, inActiveNativeModal: Bool = false) -> Bool {
        controlsEnabled && !reduceMotion && !furtherReduceMotion &&
            (inVisibleMenu || inActiveNativeModal || scenePhase == .active) &&
            (override ?? Self.defaultEnabled)
    }
    var feedback: Animation? { enabled ? .easeOut(duration: 0.16) : nil }

    // Caption width changes need the normal SwiftUI slide, not the quick icon feedback.
    // Keep the normal-paced slide bounded and monotonic, even on exit.
    // Spring overshoot can temporarily reverse the shrinking hit region.
    static func captionSlideAnimation(enabled: Bool) -> Animation? { enabled ? .easeInOut(duration: 0.40) : nil }
    var captionSlide: Animation? { Self.captionSlideAnimation(enabled: enabled) }
}

/// Only paint moves. Input, keyboard focus and popover anchors stay at rest.
struct ElephantoControlHoverPose: Equatable {
    let lift: CGFloat
    let tilt: Double

    init(hovered: Bool, pressed: Bool, enabled: Bool, motionEnabled: Bool) {
        let raised = hovered && !pressed && enabled && motionEnabled
        lift = raised ? 1.5 : 0
        tilt = raised ? 5 : 0
    }
}

struct ElephantoControlHover: Equatable {
    var hovered = false
    var pressed = false
    var compact = true
    var claimed = false
    var activeNativeModal = false

    func pose(enabled: Bool, motionEnabled: Bool, pressedByStyle: Bool) -> ElephantoControlHoverPose {
        .init(hovered: hovered && compact && !claimed, pressed: pressed || pressedByStyle,
              enabled: enabled, motionEnabled: motionEnabled)
    }
}

private struct ControlHoverKey: EnvironmentKey {
    static let defaultValue: ElephantoControlHover? = nil
}
private struct MenuHoverKey: EnvironmentKey {
    static let defaultValue = false
}
private struct NativeModalHoverScopeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var elephantoNativeModalHoverScope: Bool {
        get { self[NativeModalHoverScopeKey.self] }
        set { self[NativeModalHoverScopeKey.self] = newValue }
    }
    var elephantoMenuHover: Bool {
        get { self[MenuHoverKey.self] }
        set { self[MenuHoverKey.self] = newValue }
    }
    var elephantoControlHover: ElephantoControlHover? {
        get { self[ControlHoverKey.self] }
        set { self[ControlHoverKey.self] = newValue }
    }
}

private struct ElephantoControlFace: ViewModifier {
    @Environment(\.elephantoControlHover) private var hover
    @Environment(\.elephantoMenuHover) private var inMenu
    @Environment(\.elephantoNativeModalHoverScope) private var modalScope
    @Environment(\.isEnabled) private var enabled
    private var motion = ElephantoMotion()
    let pressed: Bool

    init(pressed: Bool) { self.pressed = pressed }

    @ViewBuilder func body(content: Content) -> some View {
        if let hover, !hover.claimed {
            let animated = motion.feedbackEnabled(inVisibleMenu: inMenu, inActiveNativeModal: hover.activeNativeModal)
            let pose = hover.pose(enabled: enabled, motionEnabled: animated, pressedByStyle: pressed)
            content
                // A bespoke button style owns its entire face. Its nested label must not lift again.
                .transformEnvironment(\.elephantoControlHover) { $0?.claimed = true }
                .overlay {
                    if modalScope && pose.lift > 0 && pose.tilt > 0 {
                        NativeLayoutMarker("native-modal-lift-tilt").allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .rotation3DEffect(.degrees(pose.tilt), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
                .offset(y: -pose.lift)
                .animation(animated ? .easeOut(duration: 0.16) : nil, value: pose)
        } else {
            content
        }
    }
}

extension View {
    func elephantoControlFace(pressed: Bool = false) -> some View {
        modifier(ElephantoControlFace(pressed: pressed))
    }

    /// Only an existing decoration moves. The field editor, drag target and focus ring stay stationary.
    func elephantoHoverAdornment(inMenu: Bool = false) -> some View {
        modifier(ElephantoHoverAdornment(inMenu: inMenu))
    }
    /// A wide row stays still and lends its pointer state to its action glyph.
    func elephantoRowAdornment() -> some View {
        elephantoControlFace().transformEnvironment(\.elephantoControlHover) { state in
            guard state?.compact == false else { return }
            state?.claimed = false
            state?.compact = true
        }
    }
}

private struct ElephantoHoverAdornment: ViewModifier {
    let inMenu: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hover = ElephantoControlHover()

    func body(content: Content) -> some View {
        content.elephantoControlFace()
            .environment(\.elephantoControlHover, hover)
            .environment(\.elephantoMenuHover, inMenu)
            .background(InputHoverAnchor(hover: $hover))
            .onChange(of: enabled) { if !$0 { hover = .init() } }
            .onDisappear { hover = .init() }
    }
}

private struct InputHoverAnchor: NSViewRepresentable {
    @Binding var hover: ElephantoControlHover
    final class Anchor: KeyboardOutlineView {
        override var pointerCursor: NSCursor? { nil }
    }
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        view.drawsPointerHighlight = false
        view.pointerHoverOwner = context.environment.elephantoPointerHoverOwner
        view.pointerFeedbackEnabled = context.environment.isEnabled
        let scoped = context.environment.elephantoNativeModalHoverScope
        view.clearsOnModalWindowLoss = scoped
        view.onPointerMotion = { [weak view] inside, pressed in
            let next = ElephantoControlHover(hovered: inside, pressed: pressed,
                activeNativeModal: view?.activeNativeModalFeedback(scoped: scoped) ?? false)
            if hover != next { hover = next }
        }
    }
}

/// A presentation-only cue, owned by the operation, not by the view hierarchy.
@MainActor
final class ElephantoCheckmarkCue {
    let id = UUID()
    private let issuedAt: TimeInterval
    private let expiresAfter: TimeInterval?
    private var consumed = false

    init(now: TimeInterval = ProcessInfo.processInfo.systemUptime, expiresAfter: TimeInterval? = 1) {
        issuedAt = now
        self.expiresAfter = expiresAfter
    }

    func consume(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard !consumed else { return false }
        consumed = true
        return expiresAfter.map { now >= issuedAt && now - issuedAt <= $0 } ?? true
    }
}

private struct ElephantoCheckmarkStroke: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.width * 0.26, y: rect.height * 0.51))
            path.addLine(to: CGPoint(x: rect.width * 0.43, y: rect.height * 0.68))
            path.addLine(to: CGPoint(x: rect.width * 0.74, y: rect.height * 0.36))
        }
    }
}

struct ElephantoCheckmarkProgress {
    let value: CGFloat
    private static let circleEnd: CGFloat = 0.53

    var circle: CGFloat { min(1, max(0, value / Self.circleEnd)) }
    var tick: CGFloat { min(1, max(0, (value - Self.circleEnd) / (1 - Self.circleEnd))) }
    // Values 1...2 are a separate confirmation pulse after the completed tick.
    var pulse: CGFloat { min(1, max(0, value - 1)) }
    var pulseOpacity: Double { Double(4 * pulse * (1 - pulse)) * 0.38 }
}

private enum ElephantoSuccessMotionTiming {
    static let drawSeconds = 0.45
    static let pulseSeconds = 0.22
}

private struct ElephantoCheckmarkDrawing: View, Animatable {
    let size: CGFloat
    let ink: Color
    let fill: Color?
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let phase = ElephantoCheckmarkProgress(value: progress)
        ZStack {
            if let fill {
                Circle().fill(fill).opacity(Double(min(1, phase.tick * 2)))
            }
            Circle()
                .inset(by: size * 0.05)
                .trim(from: 0, to: phase.circle)
                .stroke(fill ?? ink, style: StrokeStyle(lineWidth: size * 0.1, lineCap: .round))
                .rotationEffect(.degrees(-90))
            ElephantoCheckmarkStroke()
                .trim(from: 0, to: phase.tick)
                .stroke(ink, style: StrokeStyle(lineWidth: size * 0.105, lineCap: .round, lineJoin: .round))
            // A contained halo gives feedback without changing badge bounds,
            // getting clipped by native dialogs, or shifting the text.
            Circle().inset(by: size * 0.065)
                .strokeBorder(ink, lineWidth: size * 0.07)
                .scaleEffect(0.78 + phase.pulse * 0.22)
                .opacity(phase.pulseOpacity)
        }
    }
}

/// Stable glyph bounds; close the circle, then draw the tick without moving the label.
struct ElephantoDrawnCheckmark: View {
    let size: CGFloat
    let ink: Color
    var fill: Color? = nil
    var cue: ElephantoCheckmarkCue? = nil
    var inVisibleMenu = false
    @State private var fraction: CGFloat = 2
    @State private var armedID: UUID?
    private var motion = ElephantoMotion()

    private var canAnimate: Bool { motion.feedbackEnabled(inVisibleMenu: inVisibleMenu) }

    var body: some View {
        ElephantoCheckmarkDrawing(size: size, ink: ink, fill: fill,
            progress: canAnimate ? fraction : 2)
            .frame(width: size, height: size)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: canAnimate) { enabled in
                if !enabled { settle() }
            }
            // One lifecycle owns both first appearance and late cues on an
            // already-mounted badge. Replacement cancels its predecessor.
            .task(id: cue?.id) { [cue] in
                guard !Task.isCancelled else { return }
                guard let cue, cue.consume(), canAnimate else { settle(); return }
                let id = cue.id
                var arm = Transaction(animation: nil)
                arm.disablesAnimations = true
                withTransaction(arm) {
                    fraction = 0
                    armedID = id
                }
                // Commit a zero-length stroke before animating the reveal.
                do { try await Task.sleep(nanoseconds: 20_000_000) } catch { return }
                guard !Task.isCancelled, armedID == id, canAnimate else { return }
                var transaction = Transaction(animation: .easeInOut(duration: ElephantoSuccessMotionTiming.drawSeconds))
                transaction.disablesAnimations = false
                withTransaction(transaction) { fraction = 1 }
                do { try await Task.sleep(for: .seconds(ElephantoSuccessMotionTiming.drawSeconds)) }
                catch { return }
                guard !Task.isCancelled, armedID == id, canAnimate else { return }
                var pulse = Transaction(animation: .easeOut(duration: ElephantoSuccessMotionTiming.pulseSeconds))
                pulse.disablesAnimations = false
                withTransaction(pulse) { fraction = 2 }
            }
            .onDisappear { settle() }
    }

    private func settle() {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { fraction = 2; armedID = nil }
    }
}

/// Rolls only digits when a real value changes. This never schedules redraws
/// or animates the row, its selection, or its underlying data source.
private struct ElephantoOdometer: ViewModifier {
    let value: Double?
    let countsDown: Bool
    let localInStaticLayout: Bool
    private var motion = ElephantoMotion()

    private var shouldRoll: Bool { motion.enabled && value?.isFinite == true }

    private var transition: ContentTransition {
        guard shouldRoll, let value else { return .identity }
        if #available(macOS 14, *) { return .numericText(value: value) }
        return .numericText(countsDown: countsDown)
    }

    func body(content: Content) -> some View {
        content.monospacedDigit()
            .contentTransition(transition)
            .animation(shouldRoll ? .easeInOut(duration: 0.24) : nil, value: value)
            .transaction {
                if shouldRoll && localInStaticLayout { $0.disablesAnimations = false }
            }
    }
}

extension View {
    /// Opt in on live numeric labels, not on settings values, dates or list rows.
    func elephantoOdometer(_ value: Double?, countsDown: Bool = false, localInStaticLayout: Bool = false) -> some View {
        modifier(ElephantoOdometer(value: value, countsDown: countsDown, localInStaticLayout: localInStaticLayout))
    }
}

/// SF Symbols animate once per interaction; text and the button's hit target stay still.
private struct ElephantoButtonIconFeedback: ViewModifier {
    let enabled: Bool
    let destructive: Bool
    let trigger: Int

    @ViewBuilder func body(content: Content) -> some View {
        if enabled, #available(macOS 14, *) {
            if destructive {
                content.symbolEffect(.pulse, value: trigger)
            } else {
                content.symbolEffect(.bounce, value: trigger)
            }
        } else {
            content
        }
    }
}

private struct ElephantoParentIconHoverKey: EnvironmentKey {
    static let defaultValue = false
}
private struct ElephantoParentIconTriggerKey: EnvironmentKey {
    static let defaultValue = 0
}

private struct ElephantoParentSymbolFeedbackKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var elephantoParentIconHovered: Bool {
        get { self[ElephantoParentIconHoverKey.self] }
        set { self[ElephantoParentIconHoverKey.self] = newValue }
    }
    var elephantoParentIconTrigger: Int {
        get { self[ElephantoParentIconTriggerKey.self] }
        set { self[ElephantoParentIconTriggerKey.self] = newValue }
    }
    var elephantoParentSymbolFeedback: Bool {
        get { self[ElephantoParentSymbolFeedbackKey.self] }
        set { self[ElephantoParentSymbolFeedbackKey.self] = newValue }
    }
}

/// Shared gate for local symbol feedback. A parent control owns hover/activation
/// when present, so one interaction never starts two competing symbol effects.
enum ElephantoIconFeedbackPolicy {
    static func permits(allowed: Bool, enabled: Bool, motionEnabled: Bool,
                        parentFeedback: Bool) -> Bool {
        allowed && enabled && motionEnabled && !parentFeedback
    }
}

/// Standalone glyphs use the same brief bounce as Restore folder controls.
private struct ElephantoIconHoverFeedback: ViewModifier {
    var allowed: Bool
    private var motion = ElephantoMotion()
    @Environment(\.isEnabled) private var enabled
    @Environment(\.elephantoParentSymbolFeedback) private var parentFeedback
    @State private var trigger = 0

    private var animates: Bool {
        ElephantoIconFeedbackPolicy.permits(allowed: allowed, enabled: enabled,
            motionEnabled: motion.enabled, parentFeedback: parentFeedback)
    }

    func body(content: Content) -> some View {
        content.modifier(ElephantoButtonIconFeedback(
            enabled: animates,
            destructive: false, trigger: trigger))
            .onHover { inside in
                if inside && animates { trigger &+= 1 }
            }
    }
}

/// File/app artwork cannot use SF Symbol effects. Enlarge only the artwork on
/// hover; its surrounding row, label and hit frame keep their existing geometry.
private struct ElephantoArtworkHoverFeedback: ViewModifier {
    private var motion = ElephantoMotion()
    @Environment(\.isEnabled) private var enabled
    @Environment(\.elephantoParentIconHovered) private var controlHovered
    @Environment(\.elephantoParentIconTrigger) private var controlTrigger
    @State private var hovered = false
    @State private var activated = false

    private var highlighted: Bool { motion.enabled && enabled && (hovered || controlHovered || activated) }

    func body(content: Content) -> some View {
        content
            .scaleEffect(highlighted ? 1.05 : 1)
            .animation(motion.feedback, value: highlighted)
            .onHover { hovered = $0 }
            .task(id: controlTrigger) {
                activated = false
                guard controlTrigger > 0, motion.enabled, enabled else { return }
                activated = true
                do { try await Task.sleep(for: .milliseconds(160)) }
                catch { activated = false; return }
                activated = false
            }
    }
}

/// Keep protection badges and glyphs with their own operation animation independent.
/// One gentle pulse when a page opens; only the glyph moves, never its layout slot.
/// Cancelling a page task or enabling Reduce Motion returns immediately to rest.
private struct ElephantoIconEntrance: ViewModifier {
    private var motion = ElephantoMotion()
    @State private var lifted = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(motion.enabled && lifted ? 1.045 : 1)
            .animation(motion.enabled ? .easeInOut(duration: 0.18) : nil, value: lifted)
            .task(id: motion.enabled) {
                lifted = false
                guard motion.enabled else { return }
                lifted = true
                do { try await Task.sleep(for: .milliseconds(180)) }
                catch { lifted = false; return }
                lifted = false
            }
    }
}

private struct ElephantoStaticSymbols: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 14, *) { content.symbolEffectsRemoved() }
        else { content }
    }
}

/// Choice headings align with the content lane instead of the popover edge.
struct ElephantoPopoverHeading: View {
    let title: String
    var body: some View {
        Text(title).font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.primary).accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ElephantoIconLabel: View {
    let title: String
    let systemImage: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
            Text(title)
        }
    }
}

struct ElephantoBulkSelectionLabel: View {
    let selecting: Bool
    var body: some View {
        ElephantoIconLabel(title: selecting ? "Select All" : "Deselect All",
            systemImage: selecting ? "checkmark.square" : "minus.square")
    }
}

/// Shared folder/date picker styling, including the selected row in both themes.
struct ElephantoPickerChoiceRow<Content: View>: View {
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.colorScheme) private var scheme
    let selected: Bool
    var accentColor = Color.accentColor
    var minimumHeight: CGFloat = 44
    @ViewBuilder let content: Content

    private var selectionInk: Color { accentTheme == .lime ? accentTheme.foreground(for: scheme) : accentColor }
    private var selectionFill: Color { accentTheme == .lime ? accentTheme.fill(for: scheme) : accentColor }

    var body: some View {
        HStack(spacing: 12) {
            content.frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "checkmark")
                .elephantoStaticSymbols()
                .opacity(selected ? 1 : 0)
                .foregroundStyle(selectionInk)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: minimumHeight)
        .elephantoBalancedGlass(tint: selectionFill, radius: 9, surface: .badge)
        .background(selected ? selectionFill.opacity(0.13) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .stroke(selected ? selectionFill.opacity(0.34) : Color.clear, lineWidth: 1)
        }
        .contentShape(Rectangle())
        .elephantoClickableShape(cornerRadius: 9)
    }
}

/// Small hover response inside the fixed section tile, including the raster Tusks artwork.
struct ElephantoSectionGlyphFeedback: ViewModifier {
    private var motion = ElephantoMotion()
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(motion.enabled && hovered ? -5 : 0))
            .scaleEffect(motion.enabled && hovered ? 1.06 : 1)
            .animation(motion.feedback, value: motion.enabled && hovered)
            .onHover { hovered = $0 }
    }
}

extension View {
    func elephantoIconEntrance() -> some View {
        modifier(ElephantoIconEntrance())
    }
    func elephantoStaticSymbols() -> some View { modifier(ElephantoStaticSymbols()) }
    func elephantoArtworkHoverFeedback() -> some View {
        modifier(ElephantoArtworkHoverFeedback())
    }
    func elephantoIconHoverFeedback(allowed: Bool = true) -> some View {
        modifier(ElephantoIconHoverFeedback(allowed: allowed))
    }
    func elephantoFolderHoverFeedback(allowed: Bool = true) -> some View {
        elephantoIconHoverFeedback(allowed: allowed)
    }
}

/// Replace titles atomically so rapid page changes cannot overlap or blank the heading.
struct ElephantoPageTitle: View {
    let title: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // A page replacement must never fade its heading through a blank frame.
        Text(title)
            .foregroundStyle(scheme == .dark
                ? Color(red: 244 / 255, green: 247 / 255, blue: 1)
                : Color(red: 20 / 255, green: 36 / 255, blue: 61 / 255))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Dashboard-style page titles keep their supporting line at a consistent scale and gap.
struct ElephantoPageHeading: View {
    let title: String
    let subtitle: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                ElephantoPageTitle(title: title).font(.system(size: 25, weight: .bold))
                    .overlay(NativeLayoutMarker("elephanto-page-heading-title").allowsHitTesting(false))
                ElephantoPageSubtitle(text: subtitle)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 12)
    }
}

struct ElephantoPageSubtitle: View {
    let text: String
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Text(text).font(.system(size: 13))
            .foregroundStyle(scheme == .dark
                ? Color(red: 0.75, green: 0.83, blue: 0.94)
                : Color(red: 0.22, green: 0.31, blue: 0.43))
            .overlay(NativeLayoutMarker("elephanto-page-heading-subtitle").allowsHitTesting(false))
    }
}

/// Rotates the glyph inside the existing control's fixed hit target.
struct ElephantoDisclosureIcon: View {
    let expanded: Bool
    let pointsUpWhenExpanded: Bool
    private var motion = ElephantoMotion()

    init(expanded: Bool, pointsUpWhenExpanded: Bool = false) {
        self.expanded = expanded
        self.pointsUpWhenExpanded = pointsUpWhenExpanded
    }

    var body: some View {
        Image(systemName: pointsUpWhenExpanded ? "chevron.down" : "chevron.right")
            .rotationEffect(.degrees(expanded ? (pointsUpWhenExpanded ? 180 : 90) : 0))
            .animation(motion.feedback, value: expanded)
    }
}

private struct ElephantoContentFeedback<Value: Equatable>: ViewModifier {
    let value: Value
    private var motion = ElephantoMotion()

    func body(content: Content) -> some View {
        content.contentTransition(.opacity)
            .animation(motion.feedback, value: value)
    }
}

extension View {
    /// Apply to a label or glyph, rather than a list/container, to keep geometry stable.
    func elephantoContentFeedback<Value: Equatable>(value: Value) -> some View {
        modifier(ElephantoContentFeedback(value: value))
    }
}

/// A dot orbits a quiet center point. Core Animation owns the motion; no
/// per-frame SwiftUI updates, guessed percentage, focus target or spoke spinner.
struct ElephantoOrbitActivity: NSViewRepresentable {
    var accessibilityLabel: String? = nil
    private var motion = ElephantoMotion()

    final class OrbitView: NSView {
        let centerDot = CALayer(), orbit = CALayer(), satellite = CALayer()
        private var animated = false
        override init(frame: NSRect) {
            super.init(frame: frame)
            identifier = NSUserInterfaceItemIdentifier("elephanto-orbit-activity")
            wantsLayer = true
            layer?.addSublayer(centerDot); layer?.addSublayer(orbit)
            orbit.addSublayer(satellite)
            setAccessibilityElement(false)
            updateColors()
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var acceptsFirstResponder: Bool { false }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let size = max(0, min(bounds.width, bounds.height))
            let core = size * 0.18, dot = size * 0.30
            let radius = max(0, (size - dot) / 2)
            centerDot.frame = CGRect(x: bounds.midX - core / 2, y: bounds.midY - core / 2, width: core, height: core)
            centerDot.cornerRadius = core / 2
            orbit.frame = bounds
            satellite.frame = CGRect(x: bounds.midX + radius - dot / 2, y: bounds.midY - dot / 2, width: dot, height: dot)
            satellite.cornerRadius = dot / 2
            CATransaction.commit()
            updateAnimation()
        }
        private func updateColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let blue = dark ? NSColor(calibratedRed: 0.49, green: 0.72, blue: 1, alpha: 1)
                    : NSColor(calibratedRed: 0.13, green: 0.32, blue: 0.65, alpha: 1)
                CATransaction.begin(); CATransaction.setDisableActions(true)
                centerDot.backgroundColor = blue.withAlphaComponent(0.48).cgColor
                satellite.backgroundColor = blue.cgColor
                CATransaction.commit()
            }
        }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColors() }
        func configure(animated: Bool, label: String?) {
            self.animated = animated
            setAccessibilityElement(label != nil)
            setAccessibilityRole(label == nil ? .unknown : .progressIndicator)
            setAccessibilityLabel(label)
            updateColors(); updateAnimation()
        }
        private func updateAnimation() {
            guard animated, window != nil, !isHiddenOrHasHiddenAncestor, min(bounds.width, bounds.height) > 0 else { stop(); return }
            guard orbit.animation(forKey: "orbit-activity-rotation") == nil else { return }
            let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
            rotation.fromValue = 0; rotation.toValue = -2 * Double.pi
            rotation.duration = 1.15; rotation.repeatCount = .infinity
            rotation.timingFunction = CAMediaTimingFunction(name: .linear)
            orbit.add(rotation, forKey: "orbit-activity-rotation")
        }
        func stop() { orbit.removeAnimation(forKey: "orbit-activity-rotation") }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateAnimation() }
        override func viewDidHide() { super.viewDidHide(); stop() }
        override func viewDidUnhide() { super.viewDidUnhide(); updateAnimation() }
    }
    func makeNSView(context: Context) -> OrbitView { OrbitView(frame: .zero) }
    func updateNSView(_ view: OrbitView, context: Context) { view.configure(animated: motion.enabled, label: accessibilityLabel) }
    static func dismantleNSView(_ view: OrbitView, coordinator: ()) { view.stop() }
}

struct ElephantoOperationIndicator: View {
    var body: some View {
        ElephantoOrbitActivity().frame(width: 16, height: 16).accessibilityHidden(true)
    }
}

/// Preserve one label and a fixed icon slot while an existing action is working.
struct ElephantoWorkingActionLabel: View {
    let title: String
    let systemImage: String
    let working: Bool
    var titleFont: Font? = nil

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if working { ElephantoOperationIndicator() }
                else { Image(systemName: systemImage).accessibilityHidden(true) }
            }
            .frame(width: 16, height: 16)
            .transaction { $0.animation = nil }
            if let titleFont { Text(title).font(titleFont) }
            else { Text(title) }
        }
    }
}

/// Native bounds for layout diagnostics, without drawing or adding an accessibility stop.
/// Native artwork may stay visible while its controls are temporarily unavailable.
@MainActor
protocol KeyboardInteractionBoundary: AnyObject {
    var keyboardInteractionEnabled: Bool { get }
}

/// Native marker views are diagnostic only. Keep the same transparent,
/// noninteractive layout surface on normal launches without mounting an
/// AppKit view for every row, badge and heading.
struct NativeLayoutMarker: View {
    private static let recordsLayout: Bool = {
        let environment = ProcessInfo.processInfo.environment
        if let value = environment["ELEPHANTO_LAYOUT_MARKERS"] { return value == "1" }
        return environment["XCTestConfigurationFilePath"] != nil
            || environment["ELEPHANTO_BACKGROUND_QA"] == "1"
            || environment["ELEPHANTO_UI_TEST_HOME"] != nil
    }()

    let identifier: String
    init(_ identifier: String) { self.identifier = identifier }

    var body: some View {
        if Self.recordsLayout {
            NativeLayoutAnchor(identifier)
        } else {
            Color.clear.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct NativeLayoutAnchor: NSViewRepresentable {
    let identifier: String

    init(_ identifier: String) { self.identifier = identifier }

    final class MarkerView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }

    func makeNSView(context: Context) -> MarkerView {
        let view = MarkerView()
        view.identifier = NSUserInterfaceItemIdentifier(identifier)
        return view
    }

    func updateNSView(_ view: MarkerView, context: Context) {
        view.identifier = NSUserInterfaceItemIdentifier(identifier)
    }
}

/// Single-line names, extensions, hints and searches accept literal text.
/// AppKit's prose checking can synchronously
/// wait for Data Detectors when a field editor resigns focus. Disable it only while
/// editing a marked literal field; restore the shared editor for other text inputs.
struct LiteralTextCheckingPolicy: NSViewRepresentable {
    func makeNSView(context: Context) -> Marker {
        Marker()
    }
    func updateNSView(_ view: Marker, context: Context) {
        view.configureCurrentEditor()
    }

    final class Marker: NSView {
        private static var markers: [WeakMarker] = []
        private static var observer: NSObjectProtocol?
        private static weak var configuredEditor: NSTextView?
        private static var previousTypes: NSTextCheckingTypes?
        private struct WeakMarker { weak var view: Marker? }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Self.markers.removeAll { $0.view == nil || $0.view === self }
            if window != nil { Self.markers.append(WeakMarker(view: self)) }
            if Self.observer == nil {
                Self.observer = NotificationCenter.default.addObserver(
                    forName: NSTextView.didChangeSelectionNotification, object: nil, queue: .main
                ) { notification in
                    MainActor.assumeIsolated {
                        guard let editor = notification.object as? NSTextView else { return }
                        Self.configureCurrentEditor(editor)
                    }
                }
            }
            configureCurrentEditor()
        }
        func configureCurrentEditor() {
            guard let editor = window?.firstResponder as? NSTextView else { return }
            Self.configureCurrentEditor(editor)
        }
        private static func field(using editor: NSTextView) -> NSTextField? {
            if let field = editor.delegate as? NSTextField, field.currentEditor() === editor { return field }
            guard let content = editor.window?.contentView else { return nil }
            func field(in view: NSView) -> NSTextField? {
                if let input = view as? NSTextField, input.currentEditor() === editor { return input }
                for child in view.subviews { if let match = field(in: child) { return match } }
                return nil
            }
            return field(in: content)
        }
        private static func configureCurrentEditor(_ editor: NSTextView) {
            guard let input = field(using: editor) else { return }
            configure(editor, field: input)
        }
        private static func configure(_ editor: NSTextView, field: NSTextField) {
            markers.removeAll { $0.view == nil }
            let search = markers.contains { entry in
                guard let marker = entry.view, marker.window === field.window else { return false }
                return marker.convert(marker.bounds, to: nil).intersects(field.convert(field.bounds, to: nil))
            }
            if configuredEditor === editor && search {
                editor.enabledTextCheckingTypes = 0
                return
            }
            if let previous = configuredEditor, let types = previousTypes {
                previous.enabledTextCheckingTypes = types
            }
            configuredEditor = nil; previousTypes = nil
            guard search else { return }
            previousTypes = editor.enabledTextCheckingTypes
            configuredEditor = editor
            editor.enabledTextCheckingTypes = 0
        }
    }
}

extension View {
    func literalTextInput() -> some View {
        disableAutocorrection(true).background(LiteralTextCheckingPolicy())
    }
}

// Shared panel fill and border for the shipping interface.

/// Only decorative reflections vary. The underlying colors and hit targets
/// belong to their controls, including when a reflection is suppressed.
enum ElephantoLiquidGlass: String, CaseIterable, Identifiable, Sendable {
    case normal = "Normal"
    case soft = "Soft"
    case balanced = "Balanced"

    static let preferenceKey = "elephantoLiquidGlass"
    static let defaultChoice: Self = .soft
    static func resolved(_ value: String) -> Self { Self(rawValue: value) ?? defaultChoice }
    var id: String { rawValue }
    var intensity: Double {
        switch self {
        case .normal: return 0
        case .soft: return 0.5
        case .balanced: return 1
        }
    }

    // Light controls pick up a diffuse reflection in their own color. Keep
    // the lower edge free of a second shadow or a high-contrast bright rim.
    var lightTint: Double {
        switch self {
        case .normal: 0
        case .soft: 0.032
        case .balanced: 0.115
        }
    }
}

private struct ElephantoLiquidGlassKey: EnvironmentKey {
    static let defaultValue = ElephantoLiquidGlass.defaultChoice
}

extension EnvironmentValues {
    var elephantoLiquidGlass: ElephantoLiquidGlass {
        get { self[ElephantoLiquidGlassKey.self] }
        set { self[ElephantoLiquidGlassKey.self] = newValue }
    }
}

/// The app accent is a preference, not a destination or health-state color.
enum ElephantoAccentTheme: String, CaseIterable, Identifiable {
    case blue = "Blue"
    case lime = "Lime"
    var id: String { rawValue }
    static let preferenceKey = "elephantoAccentTheme"
    static func resolved(_ value: String) -> Self { Self(rawValue: value) ?? .blue }
    /// Raw swatches are retained for preference identity; controls use the
    /// appearance-aware methods below rather than treating a swatch as ink.
    var fill: Color {
        self == .blue ? ElephantoDestinationColor.primary
            : Color(red: 0.73, green: 0.92, blue: 0.24)
    }
    var onFill: Color {
        self == .blue ? .white : Color(red: 0.07, green: 0.10, blue: 0.14)
    }
    func fill(for scheme: ColorScheme) -> Color {
        fill
    }
    func onFill(for scheme: ColorScheme) -> Color {
        self == .lime && scheme == .light ? foreground(for: scheme) : onFill
    }
    func foreground(for scheme: ColorScheme) -> Color {
        self == .blue ? ElephantoReadableTint.color(fill, for: scheme)
            : scheme == .dark ? fill : .black
    }
    /// Native/plain/outline controls use ink, not the light-mode fill swatch.
    func controlTint(for scheme: ColorScheme) -> Color {
        self == .blue ? fill : foreground(for: scheme)
    }
    func border(for scheme: ColorScheme) -> Color {
        self == .lime && scheme == .light
            ? Color(red: 126.0 / 255, green: 146.0 / 255, blue: 85.0 / 255) : fill
    }
    /// Opted-in, filled blue actions need a separate edge color from their face.
    static let blueFilledHoverEdge = Color.white.opacity(0.88)
    func filledHoverBorder(for scheme: ColorScheme) -> Color {
        self == .blue ? Self.blueFilledHoverEdge : border(for: scheme)
    }
    func subtleSurface(for scheme: ColorScheme) -> Color {
        fill.opacity(scheme == .dark ? 0.13 : self == .lime ? 0.10 : 0.07)
    }
}

/// Soft light-mode fills retain a clear, shared edge without recoloring roles.
struct ElephantoAccentFillBorder: ViewModifier {
    var cornerRadius: CGFloat
    @Environment(\.elephantoAccentTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(theme.border(for: scheme).opacity(theme == .lime && scheme == .light ? 1 : 0), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}
private struct ElephantoAccentThemeKey: EnvironmentKey {
    static let defaultValue = ElephantoAccentTheme.blue
}
extension EnvironmentValues {
    var elephantoAccentTheme: ElephantoAccentTheme {
        get { self[ElephantoAccentThemeKey.self] }
        set { self[ElephantoAccentThemeKey.self] = newValue }
    }
}

struct ElephantoActionColors {
    let fill: Color
    let ink: Color

    static func disabledFill(for scheme: ColorScheme) -> Color {
        Color(white: scheme == .dark ? 0.22 : 0.90)
    }

    init(_ theme: ElephantoAccentTheme, scheme: ColorScheme, enabled: Bool) {
        fill = enabled ? theme.fill(for: scheme) : Self.disabledFill(for: scheme)
        ink = enabled ? theme.onFill(for: scheme) : ElephantoSecondaryText.color(for: scheme)
    }
}

/// Keep the accent surface and its ink together even in inactive windows.
/// Native prominent controls can lose their fill while retaining custom text colors.
struct ElephantoAccentProminentButtonStyle: ButtonStyle {
    var minimumWidth: CGFloat? = nil
    var verticalPadding: CGFloat = 4
    var shinyHoverMarker: String? = nil
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        let colors = ElephantoActionColors(theme, scheme: scheme, enabled: enabled)
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return configuration.label
            .environment(\.elephantoNeutralDarkActions, false)
            .labelStyle(.titleAndIcon)
            .font(.system(size: 13))
            .foregroundStyle(colors.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, verticalPadding)
            .frame(minWidth: minimumWidth, minHeight: 24)
            .background {
                shape.fill(colors.fill)
                    .overlay(ElephantoBalancedGlass(tint: colors.fill, radius: 6, surface: .badge, drawsOutline: false))
                    .brightness(enabled && configuration.isPressed ? -0.08 : 0)
                    .overlay {
                        if enabled && theme == .lime && scheme == .light {
                            shape.strokeBorder(theme.border(for: scheme), lineWidth: 1)
                        }
                    }
            }
            .preferenceActionShine(marker: shinyHoverMarker, tint: theme.filledHoverBorder(for: scheme), radius: 6)
            .contentShape(shape)
            .elephantoClickableShape(cornerRadius: 6)
    }
}

/// Supporting text remains distinct from headings without fading into light cards.
struct ElephantoSecondaryText: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        Self.color(for: environment.colorScheme)
    }

    static func color(for scheme: ColorScheme) -> Color {
        if scheme == .dark {
            return Color(red: 210.0 / 255, green: 220.0 / 255, blue: 232.0 / 255)
        }
        return Color(red: 70.0 / 255, green: 82.0 / 255, blue: 100.0 / 255)
    }
}

/// Foreground-only tint for small colored labels on the app's card surfaces.
/// Fills retain their original saturation; disabled opacity remains the caller's choice.
struct ElephantoReadableTint: ShapeStyle {
    let tint: Color
    init(_ tint: Color) { self.tint = tint }

    func resolve(in environment: EnvironmentValues) -> Color {
        Self.color(tint, for: environment.colorScheme)
    }

    static func color(_ tint: Color, for scheme: ColorScheme) -> Color {
        guard let rgb = NSColor(tint).usingColorSpace(.sRGB) else { return tint }
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        func encoded(_ value: CGFloat) -> Double {
            Double(value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055)
        }
        let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map(linear)
        let luminance = channels[0] * 0.2126 + channels[1] * 0.7152 + channels[2] * 0.0722
        // The dark floor leaves headroom for tinted/selected cards. Light text
        // keeps enough depth over white and softly tinted panels.
        let target: CGFloat = scheme == .dark ? 0.52 : 0.12
        if scheme == .dark && luminance >= target || scheme == .light && luminance <= target { return tint }
        let adjusted: [CGFloat]
        if scheme == .dark {
            let amount = (target - luminance) / max(0.001, 1 - luminance)
            adjusted = channels.map { $0 + (1 - $0) * amount }
        } else {
            adjusted = channels.map { $0 * target / max(0.001, luminance) }
        }
        return Color(.sRGB, red: encoded(adjusted[0]), green: encoded(adjusted[1]),
                     blue: encoded(adjusted[2]), opacity: Double(rgb.alphaComponent))
    }
}

/// Lift blue glyphs over dark tinted backgrounds. The supplied tint still owns
/// the surrounding surface, semantic roles and disabled control appearance.
struct ElephantoBlueIconInk: ShapeStyle {
    var tint: Color = .accentColor
    var customBlue = false

    func resolve(in environment: EnvironmentValues) -> Color {
        guard environment.colorScheme == .dark, environment.isEnabled else { return tint }
        // A fixed blue symbol stays blue when the user selects Lime.
        let fixedBlue = tint == .blue || tint == ElephantoDestinationColor.primary
        let themedBlue = environment.elephantoAccentTheme == .blue && (customBlue || tint == .accentColor)
        guard fixedBlue || themedBlue else { return tint }
        return ElephantoAccentTheme.blue.foreground(for: .dark)
    }
}

/// Action text uses the same readable dark appearance as native controls.
/// Keep the supplied accent for light appearance and for the surrounding surface.
struct ElephantoActionText: ShapeStyle {
    var tint: Color = .accentColor
    func resolve(in environment: EnvironmentValues) -> Color {
        environment.colorScheme == .dark ? .white : tint
    }
}

/// App-owned action ink, separate from semantic tints such as destructive red.
struct ElephantoAccentActionText: ShapeStyle {
    var fallback: Color = .accentColor
    func resolve(in environment: EnvironmentValues) -> Color {
        environment.elephantoAccentTheme == .lime
            ? environment.elephantoAccentTheme.foreground(for: environment.colorScheme)
            : environment.colorScheme == .dark ? .white : fallback
    }
}

/// Consistent surfaces for disclosure and bulk-selection actions.
struct ElephantoUtilityActionAppearance: ViewModifier {
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    var tint: Color = .accentColor
    var pressed = false
    var usesAppAccent = true
    var controlHeight: CGFloat? = nil
    var shinyHoverMarker: String? = nil
    private var motion = ElephantoMotion()

    func body(content: Content) -> some View {
        let themed = usesAppAccent && accentTheme == .lime
        let ink = themed ? accentTheme.foreground(for: scheme) : (scheme == .dark ? Color.white : tint)
        let surface = themed ? accentTheme.fill(for: scheme) : tint
        return content
            .foregroundStyle(ink.opacity(enabled ? 1 : 0.4))
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(height: controlHeight)
            .elephantoBalancedGlass(tint: surface, radius: 7)
            .background(themed && enabled && !pressed ? accentTheme.subtleSurface(for: scheme)
                : surface.opacity(enabled && pressed ? 0.18 : enabled ? (scheme == .dark ? 0.13 : 0.07) : 0.035),
                in: RoundedRectangle(cornerRadius: 7))
            .preferenceActionShine(marker: shinyHoverMarker, tint: themed ? accentTheme.border(for: scheme) : tint, radius: 7)
            .elephantoClickableShape(cornerRadius: 7)
            .animation(motion.feedback, value: enabled && pressed)
    }
}

struct ElephantoUtilityButtonStyle: ButtonStyle {
    var tint: Color = .accentColor
    var textSize: CGFloat? = nil
    var usesAppAccent = true
    var controlHeight: CGFloat? = nil
    var shinyHoverMarker: String? = nil

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        Group {
            if let textSize {
                configuration.label.font(.system(size: textSize, weight: .medium))
            } else {
                configuration.label
            }
        }
        .modifier(ElephantoUtilityActionAppearance(tint: configuration.role == .destructive ? .red : tint, pressed: configuration.isPressed,
                                                  usesAppAccent: usesAppAccent && configuration.role != .destructive,
                                                  controlHeight: controlHeight, shinyHoverMarker: shinyHoverMarker))
    }
}

/// Copy actions share the compact neutral dialog surface and bounded icon feedback.
struct ElephantoCopyActionLabel: View {
    let title: String
    var copied = false
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .elephantoIconHoverFeedback().accessibilityHidden(true)
            Text(title)
        }
    }
}

/// Compact dialog actions share a trailing, functional shortcut hint.
struct ElephantoDialogAction: View {
    @Environment(\.isEnabled) private var enabled
    enum Kind { case done, open, close, clear, cancel }
    let kind: Kind
    let action: () -> Void
    private let customTitle: String?
    init(kind: Kind, title: String? = nil, action: @escaping () -> Void) {
        self.kind = kind; self.customTitle = title; self.action = action
    }
    private var title: String {
        if let customTitle { return customTitle }
        switch kind { case .done: return "Done"; case .open: return "Open"
        case .close: return "Close"; case .clear: return "Clear"; case .cancel: return "Cancel" }
    }
    private var hint: String {
        switch kind { case .done, .open: return "↩"; case .close, .cancel: return "⎋"; case .clear: return "⌘⌫" }
    }
    private var key: KeyEquivalent {
        switch kind { case .done, .open: return .return; case .close, .cancel: return .escape; case .clear: return .delete }
    }
    var body: some View {
        KeyboardButton(action: action) {
            HStack(spacing: 8) {
                Text(title)
                Text(hint).font(.system(size: 11)).opacity(!enabled && kind == .cancel ? 1 : 0.72).accessibilityHidden(true)
            }
        }
        .accessibilityLabel(title)
        .buttonStyle(ElephantoDialogActionStyle(prominent: kind == .done || kind == .open))
        .keyboardShortcut(key, modifiers: kind == .clear ? .command : [])
        .elephantoKeyboardFocusable()
    }
}

/// Inline alert cards use the same native window controls as panel alerts.
/// Closing is a safe dismissal; minimize and zoom never affect the main window.
struct ElephantoInlineAlertWindowControls: NSViewRepresentable {
    let close: () -> Void
    final class Coordinator: NSObject {
        var close: () -> Void
        init(close: @escaping () -> Void) { self.close = close }
        @objc func closeAlert(_ sender: NSButton) { close() }
    }
    func makeCoordinator() -> Coordinator { Coordinator(close: close) }
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .init(x: 0, y: 0, width: 58, height: 14))
        let types: [(NSWindow.ButtonType, String, String)] = [
            (.closeButton, "close", "Close alert"),
            (.miniaturizeButton, "minimize", "Minimize unavailable"),
            (.zoomButton, "zoom", "Zoom unavailable")]
        for (index, entry) in types.enumerated() {
            guard let button = NSWindow.standardWindowButton(entry.0,
                for: [.titled, .closable, .miniaturizable, .resizable]) else { continue }
            button.frame = .init(x: CGFloat(index) * 22, y: 0, width: 14, height: 14)
            button.identifier = .init("inline-alert-window-" + entry.1)
            button.setAccessibilityLabel(entry.2)
            button.isHidden = false; button.isEnabled = index == 0 && context.environment.isEnabled
            button.keyEquivalent = ""
            if index == 0 {
                button.target = context.coordinator
                button.action = #selector(Coordinator.closeAlert(_:))
            }
            view.addSubview(button)
        }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.close = close
        view.appearance = NSAppearance(named: context.environment.colorScheme == .dark ? .darkAqua : .aqua)
        for button in view.subviews.compactMap({ $0 as? NSButton }) {
            button.isEnabled = button.identifier?.rawValue == "inline-alert-window-close" && context.environment.isEnabled
        }
    }
}

struct ElephantoDialogActionStyle: ButtonStyle {
    @Environment(\.elephantoAccentTheme) private var accentTheme
    let prominent: Bool
    var usesAccentedGlass = false
    var shinyHoverMarker: String? = nil
    @Environment(\.elephantoLiquidGlass) private var glass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        let colors = ElephantoActionColors(accentTheme, scheme: scheme, enabled: enabled)
        let usesPalette = prominent || !enabled
        let accentGlass = usesAccentedGlass && !usesPalette && !reduceTransparency && glass != .normal
        let base = scheme == .dark ? Color(white: 0.16) : Color.white
        let tint = accentTheme.fill(for: scheme)
        return configuration.label.font(.system(size: 11.5, weight: prominent ? .semibold : .regular))
            .transformEnvironment(\.elephantoNeutralDarkActions) { if usesPalette { $0 = false } }
            .foregroundStyle(usesPalette ? colors.ink : Color.primary)
            .padding(.horizontal, 11).frame(minWidth: 70, minHeight: 30)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(usesPalette ? colors.fill : base)
                    .overlay {
                        if accentGlass {
                            ElephantoRetryGlassShade(radius: 6)
                        }
                    }
                    .overlay(ElephantoBalancedGlass(tint: accentGlass ? tint : colors.fill, radius: 6,
                                                     surface: accentGlass ? .native : .badge, drawsOutline: false))
                    .padding(.vertical, 2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(prominent ? Color.clear : Color.primary.opacity(scheme == .dark ? 0.28 : 0.24), lineWidth: 1)
                    .padding(.vertical, 2)
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed && enabled ? 0.08 : 0))
                    .padding(.vertical, 2)
                    .allowsHitTesting(false)
            }
            .overlay {
                if shinyHoverMarker != nil && enabled && !configuration.isPressed {
                    Color.clear.preferenceActionShine(marker: shinyHoverMarker,
                        tint: prominent ? accentTheme.filledHoverBorder(for: scheme) : accentTheme.border(for: scheme),
                        radius: 6)
                        .padding(.vertical, 2)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .elephantoClickableShape(cornerRadius: 6, verticalInset: 2)
    }
}

/// Source and destination actions share type, height and a restrained frame.
struct ElephantoDestinationActionButtonStyle: ButtonStyle {
    static let labelSize: CGFloat = 12
    static let width: CGFloat = 104
    static let height: CGFloat = 22
    static let iconWidth: CGFloat = 28
    var iconOnly = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    private var motion = ElephantoMotion()

    func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        let tint = destructive
            ? (scheme == .dark ? Color(red: 1, green: 0.62, blue: 0.61)
                : Color(red: 0.71, green: 0.16, blue: 0.19))
            : (scheme == .dark ? Color(red: 0.88, green: 0.91, blue: 0.96)
                : Color(red: 0.12, green: 0.36, blue: 0.88))
        return configuration.label
            .font(.system(size: Self.labelSize, weight: .regular))
            .foregroundStyle(tint.opacity(enabled ? 1 : 0.4))
            .frame(width: iconOnly ? Self.iconWidth : Self.width,
                   height: Self.height)
            .elephantoBalancedGlass(tint: tint, radius: 7)
            .background((scheme == .dark ? Color(red: 0.10, green: 0.18, blue: 0.30) : Color.blue.opacity(0.035)),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tint.opacity(!enabled ? 0 : configuration.isPressed ? 0.12 : hovered ? 0.06 : 0))
                    .allowsHitTesting(false)
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(ElephantoCardBorder.color(for: scheme).opacity(enabled ? 1 : 0.4), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .elephantoClickableShape(cornerRadius: 7)
            .animation(motion.feedback, value: hovered && enabled)
            .animation(motion.feedback, value: configuration.isPressed && enabled)
            .onHover { hovered = $0 }
    }
}

/// Soft secondary actions for the Dashboard plan card.
struct DashboardPlanActionStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    private var motion = ElephantoMotion()
    func makeBody(configuration: Configuration) -> some View {
        let accent = Color.accentColor
        return configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(enabled ? (scheme == .dark ? Color.white : accent) : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: 32)
            .padding(.horizontal, 10)
            .elephantoBalancedGlass(tint: accent, radius: 9)
            .background(accent.opacity(enabled
                ? (configuration.isPressed ? 0.18 : (scheme == .dark ? 0.16 : 0.07)) : 0.035),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .elephantoClickableShape(cornerRadius: 9)
            .animation(motion.feedback, value: enabled && configuration.isPressed)
    }
}

/// Medium-contrast outer edges for Dashboard cards without changing their layout.
enum ElephantoCardBorder {
    static func color(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 64 / 255, green: 80 / 255, blue: 105 / 255)
            : Color(red: 198 / 255, green: 216 / 255, blue: 236 / 255)
    }
}

enum ElephantoControlMetrics {
    static let standardWidth: CGFloat = 112
    /// Named choices need space for the complete value, icon and disclosure glyph.
    static let namedChoiceWidth: CGFloat = 144
    static let standardHeight: CGFloat = 28
    // Keep normal label/value typography while using explicit compact geometry.
    static let standardControlSize: ControlSize = .regular
}

private struct KeyboardNavigationActiveKey: EnvironmentKey {
    static let defaultValue = false
}

private struct ScrollFocusedControlKey: EnvironmentKey {
    static let defaultValue: ((UUID) -> Void)? = nil
}

private struct DetailFocusChangedKey: EnvironmentKey {
    static let defaultValue: ((UUID, Bool) -> Void)? = nil
}

extension EnvironmentValues {
    var elephantoKeyboardNavigationActive: Bool {
        get { self[KeyboardNavigationActiveKey.self] }
        set { self[KeyboardNavigationActiveKey.self] = newValue }
    }

    var elephantoScrollFocusedControl: ((UUID) -> Void)? {
        get { self[ScrollFocusedControlKey.self] }
        set { self[ScrollFocusedControlKey.self] = newValue }
    }

    var elephantoDetailFocusChanged: ((UUID, Bool) -> Void)? {
        get { self[DetailFocusChangedKey.self] }
        set { self[DetailFocusChangedKey.self] = newValue }
    }

}

// A surface reports its own radius through the nearest control scope. Nested
// controls cannot accidentally lend their shape to a surrounding row.
private struct ClickableSurfaceScopeKey: EnvironmentKey { static let defaultValue: UUID? = nil }
private struct KeyboardOutlineTintKey: EnvironmentKey { static let defaultValue: Color? = nil }
extension EnvironmentValues {
    var keyboardOutlineTint: Color? {
        get { self[KeyboardOutlineTintKey.self] }
        set { self[KeyboardOutlineTintKey.self] = newValue }
    }
}
private struct ClickableCornerRadiusKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }
private struct OwnedClickablePreference: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}
private struct ClickableSurfaceGeometry: Equatable {
    let radius: CGFloat
    let verticalInset: CGFloat
}
private struct ClickableVerticalInsetKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }
private struct ClickableSurfacePreference: PreferenceKey {
    static let defaultValue: [UUID: ClickableSurfaceGeometry] = [:]
    static func reduce(value: inout [UUID: ClickableSurfaceGeometry], nextValue: () -> [UUID: ClickableSurfaceGeometry]) {
        value.merge(nextValue(), uniquingKeysWith: { _, newest in newest })
    }
}
private extension EnvironmentValues {
    var clickableSurfaceScope: UUID? {
        get { self[ClickableSurfaceScopeKey.self] }
        set { self[ClickableSurfaceScopeKey.self] = newValue }
    }
    var clickableVerticalInset: CGFloat? {
        get { self[ClickableVerticalInsetKey.self] }
        set { self[ClickableVerticalInsetKey.self] = newValue }
    }
    var clickableCornerRadius: CGFloat? {
        get { self[ClickableCornerRadiusKey.self] }
        set { self[ClickableCornerRadiusKey.self] = newValue }
    }
}
private struct ClickableSurface: ViewModifier {
    let radius: CGFloat
    let verticalInset: CGFloat
    @Environment(\.clickableSurfaceScope) private var scope
    func body(content: Content) -> some View {
        content.elephantoControlFace()
            .environment(\.clickableCornerRadius, radius)
            .environment(\.clickableVerticalInset, verticalInset)
            .preference(key: ClickableSurfacePreference.self,
                        value: scope.map { [$0: ClickableSurfaceGeometry(radius: radius, verticalInset: verticalInset)] } ?? [:])
    }
}
private final class ClickablePointerTarget {
    weak var view: KeyboardOutlineView?
}
private struct ClickableHandPointer: ViewModifier {
    var customFeedback = false
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View {
        content.onContinuousHover { phase in
            guard enabled, !customFeedback else { return }
            switch phase {
            case .active: NSCursor.pointingHand.set()
            case .ended:
                ElephantoPointerHoverRegistration.releaseHandAfterHover()
            }
        }
    }
}
private struct KeyboardMetadataLabel: ViewModifier {
    let name: String
    @Environment(\.clickableCornerRadius) private var inheritedRadius
    @Environment(\.clickableVerticalInset) private var inheritedVerticalInset
    @State private var scope = UUID()
    @State private var surfaceRadius: CGFloat?
    @State private var surfaceVerticalInset: CGFloat?
    @State private var hasOwnedTarget = false
    @State private var pointerTarget = ClickablePointerTarget()
    func body(content: Content) -> some View {
        content.environment(\.clickableSurfaceScope, scope)
            .overlay(KeyboardControlMetadata(name: name, cornerRadius: inheritedRadius ?? surfaceRadius ?? 7, verticalInset: inheritedVerticalInset ?? surfaceVerticalInset ?? 0, enabled: !hasOwnedTarget, pointerTarget: pointerTarget))
            .onPreferenceChange(ClickableSurfacePreference.self) { surfaceRadius = $0[scope]?.radius; surfaceVerticalInset = $0[scope]?.verticalInset }
            .onPreferenceChange(OwnedClickablePreference.self) { hasOwnedTarget = $0 }
            .onContinuousHover { phase in
                guard !hasOwnedTarget, let view = pointerTarget.view else { return }
                switch phase {
                case .active: view.pointerCursor?.set()
                case .ended:
                    ElephantoPointerHoverRegistration.releaseHandAfterHover()
                }
            }
    }
}

/// Keep Elephanto's additional Tab stops dormant until the first Tab or Shift-Tab.
extension View {
    /// Match the existing clickable background; infinity describes a capsule/circle.
    func elephantoClickableShape(cornerRadius: CGFloat, verticalInset: CGFloat = 0) -> some View {
        modifier(ClickableSurface(radius: cornerRadius, verticalInset: max(0, verticalInset)))
    }
    func keyboardControlLabel(_ label: String) -> some View {
        accessibilityLabel(label).environment(\.elephantoKeyboardLabel, label)
            .modifier(KeyboardMetadataLabel(name: label))
    }
    func keyboardNavigationScope(onEscape: @escaping () -> Void) -> some View {
        background(KeyboardNavigationIntentMonitor(onTab: { _, _, _ in },
            tabFocusOrigin: { (false, false) }, onEscape: onEscape,
            shouldReleaseKeyboardFocus: { true }, activateSidebarOnReturn: { false },
            shouldActivateOnReturn: { true }, handlesTransientWindow: true))
    }
    func elephantoKeyboardFocusable() -> some View {
        // Controls register their real view bounds and activation closures.
        self
    }
}

private struct KeyboardMenuDismissKey: EnvironmentKey { static let defaultValue: (() -> Void)? = nil }
private struct EditorPointerFillKey: EnvironmentKey { static let defaultValue = true }
private struct KeyboardLabelKey: EnvironmentKey { static let defaultValue: String? = nil }
private struct KeyboardRegionKey: EnvironmentKey { static let defaultValue = "content" }
private struct SidebarArrangingKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var elephantoSidebarArranging: Bool {
        get { self[SidebarArrangingKey.self] }
        set { self[SidebarArrangingKey.self] = newValue }
    }
    var editorPointerFill: Bool {
        get { self[EditorPointerFillKey.self] }
        set { self[EditorPointerFillKey.self] = newValue }
    }
    var elephantoKeyboardMenuDismiss: (() -> Void)? {
        get { self[KeyboardMenuDismissKey.self] }
        set { self[KeyboardMenuDismissKey.self] = newValue }
    }
    var elephantoKeyboardLabel: String? {
        get { self[KeyboardLabelKey.self] }
        set { self[KeyboardLabelKey.self] = newValue }
    }
    var elephantoKeyboardRegion: String {
        get { self[KeyboardRegionKey.self] }
        set { self[KeyboardRegionKey.self] = newValue }
    }
}

private struct ElephantoNeutralDarkActionsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var elephantoNeutralDarkActions: Bool {
        get { self[ElephantoNeutralDarkActionsKey.self] }
        set { self[ElephantoNeutralDarkActionsKey.self] = newValue }
    }
}

private struct ElephantoNeutralDarkActionLabel: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoNeutralDarkActions) private var neutralActions
    let destructive: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if scheme == .dark && neutralActions && !destructive {
            content.foregroundStyle(.primary)
        } else {
            content
        }
    }
}

/// Menu rows remain unfilled until pointer hover or keyboard focus.
struct ElephantoMenuActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? ElephantoReadableTint(.red) : ElephantoReadableTint(.primary))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .elephantoBalancedGlass(radius: 6, surface: .badge)
            .background(Color.accentColor.opacity(hovered || configuration.isPressed ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle()).opacity(enabled ? 1 : 0.42)
            .onHover { hovered = $0 && enabled }
            .elephantoClickableShape(cornerRadius: 6)
    }
}

/// Keep the original active control on Dashboard and in compact retry status.
/// A disabled native button can dim explicit label colors a second time.
struct ElephantoCancellationButtonStyle: PrimitiveButtonStyle {
    var secondary = false
    @Environment(\.isEnabled) private var enabled

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if !enabled {
            Button(configuration).buttonStyle(DisabledCancellationStyle(secondary: secondary))
        } else if secondary {
            Button(configuration).buttonStyle(ElephantoSecondaryButtonStyle())
        } else {
            Button(configuration).buttonStyle(.automatic).elephantoNativeControlGlass()
        }
    }

    private struct DisabledCancellationStyle: ButtonStyle {
        let secondary: Bool
        @Environment(\.colorScheme) private var scheme
        @Environment(\.elephantoAccentTheme) private var theme

        func makeBody(configuration: ButtonStyleConfiguration) -> some View {
            let darkSecondary = secondary && theme == .blue && scheme == .dark
            let utility = secondary && theme == .lime
            return configuration.label
                .environment(\.elephantoNeutralDarkActions, false)
                .labelStyle(.titleAndIcon)
                .font(.system(size: darkSecondary ? 12 : secondary ? 11 : 13))
                .foregroundStyle(ElephantoSecondaryText.color(for: scheme))
                .padding(.horizontal, utility ? 8 : secondary ? 10 : 12)
                .padding(.vertical, utility ? 5 : secondary ? 3 : 4)
                .background(ElephantoActionColors.disabledFill(for: scheme),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}

/// The named Preferences actions opt in without changing other secondary controls.
private extension View {
    @ViewBuilder func preferenceActionShine(marker: String?, tint: Color, radius: CGFloat) -> some View {
        if let marker {
            self.background(NativeLayoutMarker(marker + "-face"))
                .modifier(ElephantoNativeCompactHoverGlow(tint: tint, radius: radius, marker: marker))
        } else { self }
    }
}

/// Secondary native controls use this style so active-window tint is tested too.
struct ElephantoSecondaryButtonStyle: PrimitiveButtonStyle {
    var shinyHoverMarker: String? = nil
    @Environment(\.elephantoNativeModalHoverScope) private var modalScope
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoNeutralDarkActions) private var neutralActions

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if accentTheme == .lime {
            // Both appearances use the selected accent. The neutral navy
            // secondary surface below belongs only to the default Blue theme.
            Button(configuration).buttonStyle(ElephantoUtilityButtonStyle(shinyHoverMarker: shinyHoverMarker))
        } else if scheme == .dark && neutralActions {
            Button(configuration).buttonStyle(ElephantoDarkSecondaryButtonStyle(shinyHoverMarker: shinyHoverMarker))
        } else if modalScope {
            Button(configuration).buttonStyle(.bordered).elephantoNativeControlGlass()
                .preferenceActionShine(marker: shinyHoverMarker, tint: accentTheme.border(for: scheme), radius: 6)
                .elephantoControlFace()
        } else {
            Button(configuration).buttonStyle(.bordered).elephantoNativeControlGlass()
                .preferenceActionShine(marker: shinyHoverMarker, tint: accentTheme.border(for: scheme), radius: 6)
        }
    }
}

/// KeyboardMenu supplies its own foreground, so apply the header ink inside its label.
struct ElephantoHeaderMoreLabel: View {
    @Environment(\.elephantoAccentTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Image(systemName: "ellipsis")
            .foregroundStyle(ElephantoHeaderActionButtonStyle.ink(for: theme, scheme: scheme, enabled: enabled))
    }
}

/// Header actions keep one measured font and surface size in both appearances.
/// Only paint changes with the theme; native light-button defaults cannot shrink text.
struct ElephantoHeaderActionButtonStyle: ButtonStyle {
    var shinyHoverMarker: String? = nil
    @Environment(\.elephantoAccentTheme) private var accentTheme
    static let titleFont = Font.system(size: 12.5, weight: .regular)
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    fileprivate static func ink(for theme: ElephantoAccentTheme, scheme: ColorScheme, enabled: Bool) -> Color {
        if theme == .lime { return theme.foreground(for: scheme) }
        if scheme == .dark { return .white }
        return enabled ? theme.foreground(for: scheme) : .accentColor
    }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let fill = accentTheme == .lime && !configuration.isPressed ? accentTheme.subtleSurface(for: scheme)
            : (accentTheme == .lime ? accentTheme.fill(for: scheme) : Color.accentColor).opacity(configuration.isPressed ? 0.16 : scheme == .dark ? 0.10 : 0.045)
        let ink = Self.ink(for: accentTheme, scheme: scheme, enabled: enabled)
        let unavailable = !enabled && configuration.role != .destructive
        return configuration.label
            .font(.system(size: 13, weight: .regular))
            .transformEnvironment(\.elephantoNeutralDarkActions) { if unavailable { $0 = false } }
            .foregroundStyle(unavailable ? ElephantoSecondaryText.color(for: scheme) : ink)
            .padding(.horizontal, 10)
            .frame(height: 23)
            .elephantoBalancedGlass(tint: accentTheme.fill(for: scheme), radius: 7, surface: .band)
            .background(unavailable ? ElephantoActionColors.disabledFill(for: scheme) : fill, in: shape)
            .overlay {
                shape.strokeBorder(ElephantoCardBorder.color(for: scheme).opacity(0.8), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .preferenceActionShine(marker: shinyHoverMarker, tint: accentTheme.border(for: scheme), radius: 7)
            .opacity(enabled || unavailable ? 1 : 0.42)
            .contentShape(shape)
            .elephantoClickableShape(cornerRadius: 7)
    }
}

/// A navy surface gives secondary actions definition without competing with
/// prominent primary buttons. Native light controls keep their existing style.
private struct ElephantoDarkSecondaryButtonStyle: ButtonStyle {
    var shinyHoverMarker: String? = nil
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size

    private var verticalInset: CGFloat { size == .mini ? 2 : size == .small ? 3 : 5 }
    private var labelSize: CGFloat { size == .mini ? 11 : size == .small ? 12 : 13 }

    func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        return configuration.label
            .font(.system(size: labelSize, weight: .regular))
            .foregroundStyle(destructive
                ? Color(red: 1, green: 0.62, blue: 0.61)
                : Color(red: 0.88, green: 0.91, blue: 0.96))
            .padding(.horizontal, 10).padding(.vertical, verticalInset)
            .elephantoBalancedGlass(tint: destructive ? .red : .accentColor, radius: 7)
            .background(ElephantoDarkSecondarySurface(
                destructive: destructive, pressed: configuration.isPressed))
            .preferenceActionShine(marker: shinyHoverMarker, tint: destructive ? .red : accentTheme.border(for: scheme), radius: 7)
            .opacity(enabled ? 1 : 0.42)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .elephantoClickableShape(cornerRadius: 7)
    }
}

/// The same restrained action surface is used by full-size and compact recovery controls.
struct ElephantoDarkSecondarySurface: View {
    var destructive = false
    var pressed = false
    var cornerRadius: CGFloat = 7

    var body: some View {
        let top = destructive ? Color(red: 0.30, green: 0.13, blue: 0.17)
            : Color(red: 0.13, green: 0.24, blue: 0.41)
        let bottom = destructive ? Color(red: 0.23, green: 0.10, blue: 0.13)
            : Color(red: 0.09, green: 0.17, blue: 0.30)
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(LinearGradient(colors: [top, bottom],
                startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(Color.black.opacity(pressed ? 0.15 : 0),
                     in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Keep activation explicit. Do not inspect SwiftUI's private accessibility nodes
/// or synthesize mouse clicks to activate a control.
struct KeyboardButton<Label: View>: View {
    @State private var controlHover = ElephantoControlHover()
    private var ownsMotion = false
    private var nativeHandRecovery = false
    /// Resizing caption controls need native cursor restoration just like the rail.
    func maintainsHandCursorOnHover() -> Self {
        var copy = self; copy.nativeHandRecovery = true; return copy
    }
    /// Cards, radial artwork and animated groups already supply their own motion.
    func customHoverMotion() -> Self {
        var copy = self; copy.ownsMotion = true; return copy
    }
    private var sharedMotion: Bool { !ownsMotion && !usesCustomPointerFeedback && region != "sidebar" }
    private func updateControlHover(_ value: ElephantoControlHover) {
        guard controlHover != value else { return }
        controlHover = value
    }
    let role: ButtonRole?
    let action: () -> Void
    let label: Label
    var name: String = "Action"
    var keyboardAction: (() -> Void)?
    var explicitLabel = false
    private var usesCustomPointerFeedback = false
    private var customFeedbackShowsHandCursor = false
    private var drawsPointerHighlight = true
    private var usesDefaultPointerCursor = false
    private var highlightAspectRatio: CGFloat?
    private var customKeyboardFocus: (() -> Void)?
    private var horizontalMove: ((Int) -> Void)?
    @Environment(\.elephantoControlSoundOnActivation) private var soundOnActivation
    @Environment(\.elephantoKeyboardMenuDismiss) private var dismissMenu
    @Environment(\.isEnabled) private var enabled
    @Environment(\.clickableCornerRadius) private var inheritedRadius
    @Environment(\.clickableVerticalInset) private var inheritedVerticalInset
    @State private var surfaceScope = UUID()
    @State private var surfaceRadius: CGFloat?
    @State private var surfaceVerticalInset: CGFloat?
    @Environment(\.elephantoKeyboardRegion) private var region
    @Environment(\.elephantoKeyboardLabel) private var inheritedLabel
    @Environment(\.elephantoStationaryIconFeedback) private var stationaryIconFeedback
    private var motion = ElephantoMotion()
    @State private var iconFeedbackTrigger = 0
    @State private var iconHovered = false
    @State private var lastNavigationFeedbackAt: TimeInterval = 0

    init(role: ButtonRole? = nil, action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.role = role; self.action = action; self.label = label()
    }
    init(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) where Label == Text {
        self.role = role; self.action = action; self.label = Text(title); self.name = title
    }
    init(_ title: String, systemImage: String, action: @escaping () -> Void) where Label == SwiftUI.Label<Text, Image> {
        self.role = nil; self.action = action; self.label = SwiftUI.Label(title, systemImage: systemImage); self.name = title
    }
    func accessibilityLabel(_ title: String) -> Self {
        var copy = self; copy.name = title; copy.explicitLabel = true; return copy
    }
    /// Charts supply their own hover paint and focus; they can retain the shared hand cursor.
    func customPointerFeedback(showsHandCursor: Bool = false, onKeyboardFocus: (() -> Void)? = nil) -> Self {
        var copy = self; copy.usesCustomPointerFeedback = true
        copy.customFeedbackShowsHandCursor = showsHandCursor
        copy.customKeyboardFocus = onKeyboardFocus; return copy
    }
    /// A control with its own animated fill keeps the shared cursor and focus,
    /// but does not paint a second, instantaneous hover wash over that fill.
    func customHoverHighlight(when active: Bool = true) -> Self {
        var copy = self; copy.drawsPointerHighlight = !active; return copy
    }
    /// Let AppKit retain the default arrow without changing hover paint or keyboard focus.
    func keepsDefaultPointerCursor() -> Self {
        var copy = self; copy.usesDefaultPointerCursor = true; return copy
    }
    /// Fit just the hover paint to centered artwork, preserving the full cursor, click and focus bounds.
    func pointerHighlightAspectRatio(_ ratio: CGFloat?) -> Self {
        var copy = self; copy.highlightAspectRatio = ratio; return copy
    }
    func onHorizontalMove(_ action: @escaping (Int) -> Void) -> Self {
        var copy = self; copy.horizontalMove = action; return copy
    }
    func onKeyboardActivate(_ action: @escaping () -> Void) -> Self {
        var copy = self; copy.keyboardAction = action; return copy
    }
    private var iconMotionEnabled: Bool { enabled && region != "sidebar" && motion.enabled }
    private func perform(keyboard: Bool = false) {
        guard enabled else { return }
        if !keyboard, region == "sidebar" { ElephantoPointerHoverRegistration.restoreHandBeforeSelection() }
        ElephantoSoundPlayer.performControlActivation(automaticSound: soundOnActivation) {
            if motion.enabled { iconFeedbackTrigger &+= 1 }
            if keyboard { (keyboardAction ?? action)() } else { action() }
            dismissMenu?()
        }
    }
    private func performHorizontalMove(_ direction: Int) {
        guard enabled, let horizontalMove else { return }
        ElephantoSoundPlayer.performControlActivation(automaticSound: soundOnActivation) {
            horizontalMove(direction)
        }
    }
    private func navigationFeedback() {
        let now = ProcessInfo.processInfo.systemUptime
        guard enabled, motion.enabled, now - lastNavigationFeedbackAt >= 0.15 else { return }
        lastNavigationFeedbackAt = now; iconFeedbackTrigger &+= 1
    }
    private var feedbackLabel: some View {
        label.modifier(ElephantoNeutralDarkActionLabel(destructive: role == .destructive))
            .modifier(ElephantoButtonIconFeedback(enabled: iconMotionEnabled,
            destructive: role == .destructive || stationaryIconFeedback, trigger: iconFeedbackTrigger))
            .environment(\.elephantoParentSymbolFeedback, true)
            .environment(\.elephantoParentIconHovered, iconHovered)
            .environment(\.elephantoParentIconTrigger, iconFeedbackTrigger)
            .elephantoControlFace()
    }
    var body: some View {
        Group {
            if explicitLabel { Button(role: role, action: { perform() }) { feedbackLabel }.accessibilityLabel(name) }
            else { Button(role: role, action: { perform() }) { feedbackLabel } }
        }
        .environment(\.elephantoControlHover, sharedMotion ? (enabled ? controlHover : ElephantoControlHover()) : nil)
        .onChange(of: enabled) { if !$0 { controlHover = .init() } }
        .onDisappear { controlHover = .init() }
        .onHover { inside in
            iconHovered = inside && iconMotionEnabled
            if inside && iconMotionEnabled { navigationFeedback() }
        }
        .environment(\.clickableCornerRadius, nil)
        .environment(\.clickableSurfaceScope, surfaceScope)
        .onPreferenceChange(ClickableSurfacePreference.self) { surfaceRadius = $0[surfaceScope]?.radius; surfaceVerticalInset = $0[surfaceScope]?.verticalInset }
        .preference(key: OwnedClickablePreference.self, value: true)
        // The sidebar's native anchor owns its cursor. An outgoing SwiftUI
        // hover handler must not set the arrow over an adjacent button.
        .modifier(ClickableHandPointer(customFeedback: usesDefaultPointerCursor || region == "sidebar" || nativeHandRecovery
            || (usesCustomPointerFeedback && !customFeedbackShowsHandCursor)))
        .overlay(KeyboardControlAnchor(cornerRadius: inheritedRadius ?? surfaceRadius ?? 7, verticalInset: inheritedVerticalInset ?? surfaceVerticalInset ?? 0, name: inheritedLabel ?? name, region: region, enabled: enabled, usesCustomPointerFeedback: usesCustomPointerFeedback, drawsPointerHighlight: drawsPointerHighlight,
                                      usesDefaultPointerCursor: usesDefaultPointerCursor, nativeHandRecovery: nativeHandRecovery, highlightAspectRatio: highlightAspectRatio, horizontalMove: horizontalMove == nil ? nil : performHorizontalMove,
                                      onControlHover: sharedMotion ? updateControlHover : nil,
                                      onFocus: { navigationFeedback(); customKeyboardFocus?() },
                                      action: { perform(keyboard: true) }))
    }
}

/// Keyboard activation uses an app-owned choice popover. Its controls have
/// explicit actions, so navigation never depends on SwiftUI menu AX proxies.
// Nested choice windows belong to their presenting panel, even when AppKit
// does not expose that relationship through NSWindow.parent.
private struct ElephantoPopupOwnerKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}
extension EnvironmentValues {
    var elephantoPopupOwner: UUID? {
        get { self[ElephantoPopupOwnerKey.self] }
        set { self[ElephantoPopupOwnerKey.self] = newValue }
    }
}
@MainActor
enum ElephantoPopupOwnership {
    private final class Entry {
        weak var window: NSWindow?
        let owner: UUID
        init(window: NSWindow, owner: UUID) { self.window = window; self.owner = owner }
    }
    private static var entries: [Entry] = []
    static func register(_ window: NSWindow, owner: UUID) {
        entries.removeAll { $0.window == nil || $0.window === window }
        entries.append(Entry(window: window, owner: owner))
        if ProcessInfo.processInfo.environment["ELEPHANTO_BACKGROUND_QA"] == "1" {
            print("SearchPopupOwnerQA: registered window=\(window.windowNumber) owner=\(owner)")
        }
    }
    static func owns(_ window: NSWindow?, owner: UUID) -> Bool {
        entries.removeAll { $0.window == nil }
        return window != nil && entries.contains { $0.window === window && $0.owner == owner }
    }
    static func retire(owner: UUID) { entries.removeAll { $0.window == nil || $0.owner == owner } }
}
private struct ElephantoPopupOwnerMarker: NSViewRepresentable {
    let owner: UUID?
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {
        view.owner = owner; view.registerWindow()
    }
    final class Marker: NSView {
        var owner: UUID?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); registerWindow() }
        func registerWindow() {
            if let window, let owner { ElephantoPopupOwnership.register(window, owner: owner) }
        }
    }
}

extension View {
    /// Keep fixed-width native popovers aligned as the trigger label changes width.
    func leadingAlignedPopover<PopoverContent: View>(isPresented: Binding<Bool>, width: CGFloat,
        arrowEdge: Edge = .bottom, @ViewBuilder content: @escaping () -> PopoverContent) -> some View {
        background(alignment: .leading) {
            GeometryReader { geometry in
                // The anchor follows the trigger’s leading edge without enlarging its hit area.
                NativeLayoutAnchor("keyboard-menu-leading-popover-anchor")
                    .frame(width: width, height: geometry.size.height)
                    .popover(isPresented: isPresented, arrowEdge: arrowEdge, content: content)
            }
        }
    }
}

struct KeyboardMenu<Content: View, Label: View>: View {
    @State private var controlHover = ElephantoControlHover()
    private func updateControlHover(_ value: ElephantoControlHover) {
        if controlHover != value { controlHover = value }
    }
    private var usesCustomPointerFeedback = false
    private var drawsPointerHighlight = true
    private var customKeyboardFocus: (() -> Void)?
    let content: Content
    let label: Label
    let customLabel: Bool
    let arrowEdge: Edge
    let popoverWidth: CGFloat?
    let choiceSpacing: CGFloat
    let fitsContent: Bool
    let alignsScrollerToTrailingEdge: Bool
    let surfaceColor: Color?
    let alignPopoverToLeadingEdge: Bool
    let initialChoiceLabel: String?
    let independentLabelPresentation: Bool
    let secondaryTriggerStyle: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.elephantoAccentTheme) private var accentTheme
    private var motion = ElephantoMotion()
    @State private var iconFeedbackTrigger = 0
    @State private var iconHovered = false
    @State private var lastNavigationFeedbackAt: TimeInterval = 0
    @Environment(\.elephantoPopupOwner) private var popupOwner
    @State private var presented = false
    @Environment(\.elephantoControlSoundOnActivation) private var soundOnActivation
    @Environment(\.isEnabled) private var enabled
    @Environment(\.clickableCornerRadius) private var inheritedRadius
    @Environment(\.clickableVerticalInset) private var inheritedVerticalInset
    @State private var surfaceScope = UUID()
    @State private var surfaceRadius: CGFloat?
    @State private var surfaceVerticalInset: CGFloat?
    @Environment(\.elephantoKeyboardRegion) private var region
    @Environment(\.elephantoKeyboardLabel) private var name
    init(customLabel: Bool = false, arrowEdge: Edge = .bottom, popoverWidth: CGFloat? = nil,
         choiceSpacing: CGFloat = 8, fitsContent: Bool = false, surfaceColor: Color? = nil,
         alignPopoverToLeadingEdge: Bool = false, initialChoiceLabel: String? = nil,
         independentLabelPresentation: Bool = false, alignsScrollerToTrailingEdge: Bool = false,
         secondaryTriggerStyle: Bool = false,
         @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.content = content(); self.label = label(); self.customLabel = customLabel
        self.independentLabelPresentation = independentLabelPresentation
        self.secondaryTriggerStyle = secondaryTriggerStyle
        self.arrowEdge = arrowEdge
        self.popoverWidth = popoverWidth
        self.choiceSpacing = choiceSpacing
        self.fitsContent = fitsContent
        self.alignsScrollerToTrailingEdge = alignsScrollerToTrailingEdge
        self.surfaceColor = surfaceColor
        self.alignPopoverToLeadingEdge = alignPopoverToLeadingEdge
        self.initialChoiceLabel = initialChoiceLabel
    }
    /// Radial controls paint their actual sector on hover and keyboard focus.
    func customPointerFeedback(onKeyboardFocus: (() -> Void)? = nil) -> Self {
        var copy = self; copy.usesCustomPointerFeedback = true
        copy.customKeyboardFocus = onKeyboardFocus; return copy
    }
    private func open() {
        guard enabled else { return }
        ElephantoSoundPlayer.performControlActivation(automaticSound: soundOnActivation) {
            NotificationCenter.default.post(name: .elephantoDismissQuickHelp, object: nil)
            if motion.enabled { iconFeedbackTrigger &+= 1 }
            presented = true
        }
    }
    /// Grouped controls supply one full-surface hover fill while retaining native focus.
    func customHoverHighlight() -> Self {
        var copy = self; copy.drawsPointerHighlight = false; return copy
    }
    private func navigationFeedback() {
        let now = ProcessInfo.processInfo.systemUptime
        guard enabled, motion.enabled, now - lastNavigationFeedbackAt >= 0.15 else { return }
        lastNavigationFeedbackAt = now; iconFeedbackTrigger &+= 1
    }
    private var feedbackLabel: some View {
        label.modifier(ElephantoButtonIconFeedback(enabled: !independentLabelPresentation && enabled && motion.enabled,
            destructive: false, trigger: iconFeedbackTrigger))
            .environment(\.elephantoParentSymbolFeedback, true)
            .environment(\.elephantoParentIconHovered, iconHovered)
            .environment(\.elephantoParentIconTrigger, iconFeedbackTrigger)
            .elephantoControlFace()
    }
    var body: some View {
        if alignPopoverToLeadingEdge, let popoverWidth {
            trigger.leadingAlignedPopover(isPresented: $presented, width: popoverWidth, arrowEdge: arrowEdge) {
                menuContents
            }
        } else {
            trigger.popover(isPresented: $presented, arrowEdge: arrowEdge) {
                menuContents
            }
        }
    }
    private var trigger: some View {
        Group {
            // customLabel controls the bezel only. Both input paths always use
            // the same app-owned choices; never re-enter native Menu tracking.
            if customLabel && independentLabelPresentation {
                // Keep paint outside the native Button's disabled presentation.
                // The clear input button stays a real, named, disabled control.
                ZStack {
                    feedbackLabel.accessibilityHidden(true).allowsHitTesting(false)
                }
                .overlay {
                    Button { open() } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name ?? "Menu")
                    .disabled(!enabled)
                }
            } else if secondaryTriggerStyle {
                Button { open() } label: { feedbackLabel }
                    .buttonStyle(ElephantoSecondaryButtonStyle())
                    .controlSize(ElephantoControlMetrics.standardControlSize)
            } else if customLabel {
                Button { open() } label: { feedbackLabel }.buttonStyle(.plain)
            } else {
                Button { open() } label: { feedbackLabel.foregroundStyle(accentTheme == .lime
                    ? accentTheme.foreground(for: colorScheme)
                    : colorScheme == .dark ? .white : Color.accentColor) }
                    .elephantoNativeControlGlass()
            }
        }
            .environment(\.elephantoControlHover, usesCustomPointerFeedback ? nil : (enabled && !presented ? controlHover : ElephantoControlHover()))
            .onChange(of: enabled) { if !$0 { controlHover = .init() } }
            .onDisappear { controlHover = .init() }
            .onHover { inside in
                iconHovered = inside && enabled && motion.enabled
                if inside { navigationFeedback() }
            }
            .environment(\.clickableCornerRadius, nil)
        .environment(\.clickableSurfaceScope, surfaceScope)
            .onPreferenceChange(ClickableSurfacePreference.self) { surfaceRadius = $0[surfaceScope]?.radius; surfaceVerticalInset = $0[surfaceScope]?.verticalInset }
        .preference(key: OwnedClickablePreference.self, value: true)
        .modifier(ClickableHandPointer(customFeedback: usesCustomPointerFeedback))
            .overlay(KeyboardControlAnchor(cornerRadius: inheritedRadius ?? surfaceRadius ?? 7, verticalInset: inheritedVerticalInset ?? surfaceVerticalInset ?? 0, role: "AXMenuButton", name: name ?? "Menu", region: region, enabled: enabled, usesCustomPointerFeedback: usesCustomPointerFeedback, drawsPointerHighlight: drawsPointerHighlight,
                onControlHover: usesCustomPointerFeedback ? nil : updateControlHover,
                onFocus: { navigationFeedback(); customKeyboardFocus?() }) { open() })
    }
    private var menuBody: some View {
        VStack(alignment: .leading, spacing: choiceSpacing) { content }
            .buttonStyle(ElephantoSecondaryButtonStyle())
            .padding(fitsContent ? 8 : 12)
    }
    private var scrollableMenuBody: some View {
        ElephantoVerticalScrollView {
            menuBody.frame(maxWidth: alignsScrollerToTrailingEdge ? .infinity : nil, alignment: .leading)
        }
        // The popover width belongs to the viewport, not the inset document.
        // Otherwise an intrinsically narrow choice list pulls the native bar inward.
        .frame(width: alignsScrollerToTrailingEdge ? popoverWidth : nil)
    }
    private var menuContents: some View {
                Group {
                    if fitsContent {
                        ViewThatFits(in: .vertical) {
                            menuBody.fixedSize(horizontal: false, vertical: true)
                            scrollableMenuBody.frame(height: 320)
                        }
                        .frame(maxHeight: 320)
                        .fixedSize(horizontal: false, vertical: true)
                    } else {
                        scrollableMenuBody
                    }
                }
                .frame(minWidth: popoverWidth ?? 200, idealWidth: popoverWidth ?? 280,
                       maxWidth: popoverWidth, maxHeight: 320)
                .overlay {
                    if alignsScrollerToTrailingEdge {
                        NativeLayoutMarker("keyboard-menu-trailing-scroller-surface").allowsHitTesting(false)
                    }
                }
                .elephantoBalancedGlass(radius: 12, surface: .popover)
                .background(surfaceColor ?? .clear)
                .background(ElephantoPopupOwnerMarker(owner: popupOwner).frame(width: 0, height: 0))
                .environment(\.elephantoKeyboardRegion, "content")
                .environment(\.elephantoKeyboardLabel, nil)
                .environment(\.clickableCornerRadius, nil)
                .environment(\.elephantoKeyboardMenuDismiss, { presented = false })
                .background(KeyboardNavigationIntentMonitor(
                    onTab: { _, _, _ in }, tabFocusOrigin: { (false, false) },
                    onEscape: { presented = false }, shouldReleaseKeyboardFocus: { true },
                    activateSidebarOnReturn: { false }, shouldActivateOnReturn: { true },
                    handlesChoicePopover: true, initialChoiceLabel: initialChoiceLabel))
    }
}

/// Multi-selection uses the same persistent surface for mouse and keyboard.
struct KeyboardMultiSelectMenu<Selection: Equatable, Content: View, Label: View>: View {
    @Binding var selection: Selection
    let emptySelection: Selection
    let content: (Binding<Selection>) -> Content
    @State private var draft: Selection
    let label: Label
    @State private var presented = false

    init(selection: Binding<Selection>, emptySelection: Selection,
         @ViewBuilder content: @escaping (Binding<Selection>) -> Content,
         @ViewBuilder label: () -> Label) {
        _selection = selection
        _draft = State(initialValue: selection.wrappedValue)
        self.emptySelection = emptySelection
        self.content = content
        self.label = label()
    }

    private var choiceRows: some View {
        VStack(alignment: .leading, spacing: 10) { content($draft) }
            .toggleStyle(.checkbox)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        KeyboardButton {
            draft = selection
            presented = true
        } label: {
            HStack(spacing: 8) {
                label
                Image(systemName: "chevron.down").font(.caption)
            }
            .foregroundStyle(ElephantoActionText())
        }
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                ViewThatFits(in: .vertical) {
                    choiceRows.fixedSize(horizontal: false, vertical: true)
                    ElephantoVerticalScrollView { choiceRows }.frame(height: 300)
                }
                .frame(maxHeight: 300)
                .fixedSize(horizontal: false, vertical: true)
                .clipped()
                Divider()
                HStack {
                    ElephantoDialogAction(kind: .clear) { draft = emptySelection }
                    Spacer()
                    ElephantoDialogAction(kind: .done) { presented = false }
                }
                .buttonStyle(.bordered)
            }
            .padding(14)
            .frame(width: 280)
            .elephantoBalancedGlass(radius: 12, surface: .popover)
            .environment(\.elephantoKeyboardRegion, "content")
            .environment(\.elephantoKeyboardLabel, nil)
            .environment(\.elephantoKeyboardMenuDismiss, nil)
            .background(KeyboardNavigationIntentMonitor(
                onTab: { _, _, _ in }, tabFocusOrigin: { (false, false) },
                onEscape: { presented = false }, shouldReleaseKeyboardFocus: { true },
                activateSidebarOnReturn: { false }, shouldActivateOnReturn: { true },
                handlesChoicePopover: true))
        }
        .onChange(of: presented) { isPresented in
            // Keep the anchor and the underlying results stable while choosing.
            // Apply once for Done, Escape, or an outside click.
            guard !isPresented, selection != draft else { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { selection = draft }
        }
    }
}

struct KeyboardToggle<Label: View>: View {
    @Binding var isOn: Bool
    let label: Label
    var name: String = "Toggle"
    @Environment(\.elephantoControlSoundOnActivation) private var soundOnActivation
    @Environment(\.isEnabled) private var enabled
    @Environment(\.clickableCornerRadius) private var inheritedRadius
    @Environment(\.clickableVerticalInset) private var inheritedVerticalInset
    @State private var surfaceScope = UUID()
    @State private var surfaceRadius: CGFloat?
    @State private var surfaceVerticalInset: CGFloat?
    @Environment(\.elephantoKeyboardRegion) private var region
    @Environment(\.elephantoKeyboardLabel) private var inheritedLabel
    init(isOn: Binding<Bool>, @ViewBuilder label: () -> Label) { _isOn = isOn; self.label = label() }
    init(_ title: String, isOn: Binding<Bool>) where Label == Text {
        _isOn = isOn; label = Text(title); name = title
    }
    private var interactiveValue: Binding<Bool> {
        Binding(get: { isOn }, set: { value in
            guard enabled, value != isOn else { return }
            ElephantoSoundPlayer.performControlActivation(automaticSound: soundOnActivation, afterAction: true) { isOn = value }
        })
    }
    var body: some View {
        Toggle(isOn: interactiveValue) { label }
            .environment(\.clickableCornerRadius, nil)
        .environment(\.clickableSurfaceScope, surfaceScope)
            .onPreferenceChange(ClickableSurfacePreference.self) { surfaceRadius = $0[surfaceScope]?.radius; surfaceVerticalInset = $0[surfaceScope]?.verticalInset }
        .preference(key: OwnedClickablePreference.self, value: true)
        .modifier(ClickableHandPointer())
            .overlay(KeyboardControlAnchor(cornerRadius: inheritedRadius ?? surfaceRadius ?? 7, verticalInset: inheritedVerticalInset ?? surfaceVerticalInset ?? 0, name: inheritedLabel ?? name, region: region, enabled: enabled) { interactiveValue.wrappedValue.toggle() })
    }
}

/// An in-window overlay owns pointer feedback only within its painted body.
/// Its descendants share the token; unrelated controls retain their normal input.
private struct ElephantoPointerHoverOwnerKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}
extension EnvironmentValues {
    var elephantoPointerHoverOwner: UUID? {
        get { self[ElephantoPointerHoverOwnerKey.self] }
        set { self[ElephantoPointerHoverOwnerKey.self] = newValue }
    }
}

struct ElephantoPointerHoverSurface: NSViewRepresentable {
    let owner: UUID
    var cornerRadius: CGFloat = 0
    func makeNSView(context: Context) -> ElephantoPointerHoverSurfaceView {
        ElephantoPointerHoverSurfaceView()
    }
    func updateNSView(_ view: ElephantoPointerHoverSurfaceView, context: Context) {
        view.owner = owner; view.cornerRadius = cornerRadius
        ElephantoPointerHoverRegistration.surfaceChanged(view)
    }
    static func dismantleNSView(_ view: ElephantoPointerHoverSurfaceView, coordinator: ()) {
        ElephantoPointerHoverRegistration.removeSurface(view)
    }
}

final class ElephantoPointerHoverSurfaceView: NSView {
    var owner: UUID?
    var cornerRadius: CGFloat = 0
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ElephantoPointerHoverRegistration.surfaceChanged(self)
    }
    override func layout() {
        super.layout()
        ElephantoPointerHoverRegistration.surfaceChanged(self)
    }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        ElephantoPointerHoverRegistration.surfaceChanged(self)
    }
    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        ElephantoPointerHoverRegistration.surfaceChanged(self)
    }
    func containsPointer(_ point: NSPoint, in window: NSWindow) -> Bool {
        guard self.window === window, window.isVisible, owner != nil,
              !isHiddenOrHasHiddenAncestor, bounds.width > 0, bounds.height > 0 else { return false }
        // This is an intentional overflowing overlay. Its actual native bounds,
        // not the compact chart ancestor's visibleRect, define the painted body.
        let local = convert(point, from: nil)
        let radius = min(max(0, cornerRadius), min(bounds.width, bounds.height) / 2)
        return NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).contains(local)
    }
}

/// Reconcile only active hover targets. SwiftUI can replace a tracking area
/// before AppKit sends its exit, so the next app-local pointer event must also
/// clear any target the pointer has left. No polling or global event tap.
@MainActor
final class ElephantoPointerHoverRegistration {
    private weak var view: NSView?
    private let clear: () -> Void
    private let reconcilesBounds: Bool
    private var lastPointerPoint: NSPoint?
    private var owner: UUID?
    private static let surfaces = NSHashTable<ElephantoPointerHoverSurfaceView>.weakObjects()
    private static let active = NSHashTable<ElephantoPointerHoverRegistration>.weakObjects()
    private static var monitor: Any?
    private static var observers: [NSObjectProtocol] = []

    init(view: NSView, reconcilesBounds: Bool = true, clear: @escaping () -> Void) {
        self.view = view; self.reconcilesBounds = reconcilesBounds; self.clear = clear
    }
    /// Event handlers call this even when already hovered, so moving or growing
    /// an overlay can reconcile the latest real event point without mouse polling.
    func acceptsPointer(at point: NSPoint, owner: UUID?) -> Bool {
        lastPointerPoint = point; self.owner = owner
        guard let view, let window = view.window else { return false }
        return Self.permitsPointer(at: point, in: window, owner: owner)
    }
    static func isInsideSurface(at point: NSPoint, in window: NSWindow, owner: UUID) -> Bool {
        surfaces.allObjects.contains { $0.owner == owner && $0.containsPointer(point, in: window) }
    }
    private static func permitsPointer(at point: NSPoint, in window: NSWindow, owner: UUID?) -> Bool {
        !surfaces.allObjects.contains { surface in
            surface.owner != owner && surface.containsPointer(point, in: window)
        }
    }
    static func surfaceChanged(_ surface: ElephantoPointerHoverSurfaceView) {
        if surface.window != nil && surface.owner != nil { surfaces.add(surface) }
        else { surfaces.remove(surface) }
        // Also clear a row hovered before the popup appeared or expanded over it.
        for registration in active.allObjects {
            guard let view = registration.view, let window = view.window,
                  let point = registration.lastPointerPoint,
                  permitsPointer(at: point, in: window, owner: registration.owner) else {
                registration.clear(); continue
            }
        }
    }
    // A departing page can end its last hover while a stationary pointer
    // already belongs to the rail. Do not drop that hand during layout.
    private static var sidebarOwnsHand: Bool {
        active.allObjects.contains { ($0.view as? KeyboardOutlineView)?.ownsSidebarHand == true }
    }
    static func releaseHandAfterHover() {
        if NSCursor.current === NSCursor.pointingHand, !sidebarOwnsHand { NSCursor.arrow.set() }
    }
    static func restoreHandBeforeSelection() {
        if NSCursor.current === NSCursor.arrow, sidebarOwnsHand { NSCursor.pointingHand.set() }
    }
    static func removeSurface(_ surface: ElephantoPointerHoverSurfaceView) {
        surfaces.remove(surface)
    }
    func entered() {
        Self.active.add(self)
        guard Self.monitor == nil else { return }
        Self.monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged,
                                                                  .otherMouseDragged, .scrollWheel, .leftMouseDown, .leftMouseUp,
                                                                  .rightMouseDown, .otherMouseDown]) { event in
            MainActor.assumeIsolated {
                for registration in Self.active.allObjects {
                    // The transparent rail anchor cannot receive mouseDown itself.
                    // Observe ordinary presses without consuming the underlying button event.
                    if event.type == .leftMouseDown || event.type == .leftMouseUp || event.type == .leftMouseDragged ||
                        event.type == .rightMouseDown || event.type == .otherMouseDown {
                        if let anchor = registration.view as? KeyboardOutlineView {
                            if anchor.protectsSidebarClickCursor { anchor.trackSidebarPress(event) }
                            else { anchor.trackControlPress(event) }
                        }
                        if event.type != .leftMouseDragged { continue }
                    }
                    guard event.type != .scrollWheel || !registration.reconcilesBounds,
                          let view = registration.view, let window = view.window,
                          window === event.window, window.isVisible, !view.isHiddenOrHasHiddenAncestor,
                          (!registration.reconcilesBounds || view.visibleRect.contains(view.convert(event.locationInWindow, from: nil))),
                          registration.acceptsPointer(at: event.locationInWindow, owner: registration.owner) else {
                        registration.clear(); continue
                    }
                }
            }
            return event
        }
        for name in [NSApplication.didResignActiveNotification, NSWindow.willCloseNotification,
                     NSWindow.didResignKeyNotification, NSWindow.willBeginSheetNotification] {
            Self.observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                MainActor.assumeIsolated {
                    for registration in Self.active.allObjects {
                        if name == NSWindow.didResignKeyNotification || name == NSWindow.willBeginSheetNotification {
                            guard let anchor = registration.view as? KeyboardOutlineView,
                                  anchor.restoresCursorOnHover || anchor.clearsOnModalWindowLoss else { continue }
                        }
                        if name == NSApplication.didResignActiveNotification || registration.view?.window === (note.object as? NSWindow) {
                            registration.clear()
                        }
                    }
                }
            })
        }
    }
    func exited() {
        Self.active.remove(self)
        guard Self.active.allObjects.isEmpty else { return }
        if let monitor = Self.monitor { NSEvent.removeMonitor(monitor); Self.monitor = nil }
        Self.observers.forEach(NotificationCenter.default.removeObserver)
        Self.observers.removeAll()
    }
}

/// Pointer feedback shares the existing transparent keyboard overlay. It never
/// takes mouse events or becomes an additional accessibility/keyboard target.
enum ElephantoNativeSegmentGeometry {
    /// AppKit supplies actual per-segment frames, including fitted/unequal widths.
    /// Missing or ambiguous geometry must never become a whole-group hover fill.
    static func frames(in control: NSSegmentedControl) -> [NSRect] {
        guard let window = control.window else { return [] }
        let children = NSSelectorFromString("accessibilityChildren")
        guard control.responds(to: children),
              let elements = control.perform(children)?.takeUnretainedValue() as? [NSObject] else { return [] }
        var frames: [NSRect] = [], seen = Set<String>()
        var pending = elements, visited = Set<ObjectIdentifier>(), index = 0
        while index < pending.count, index < 128 {
            let element = pending[index]; index += 1
            guard visited.insert(ObjectIdentifier(element)).inserted else { continue }
            if element.responds(to: children), let nested = element.perform(children)?.takeUnretainedValue() as? [NSObject] {
                pending.append(contentsOf: nested)
            }
            let role = NSSelectorFromString("accessibilityRole")
            guard element.responds(to: role),
                  element.perform(role)?.takeUnretainedValue() as? String == NSAccessibility.Role.radioButton.rawValue else { continue }
            let selector = NSSelectorFromString("accessibilityFrame")
            guard element.responds(to: selector), let method = class_getInstanceMethod(type(of: element), selector) else { continue }
            typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
            let read = unsafeBitCast(method_getImplementation(method), to: Getter.self)
            let rect = control.convert(window.convertFromScreen(read(element, selector)), from: nil).intersection(control.bounds)
            guard !rect.isEmpty, rect.width < control.bounds.width, rect.width.isFinite, rect.height.isFinite,
                  seen.insert(NSStringFromRect(rect)).inserted else { continue }
            frames.append(rect)
        }
        return frames.count == control.segmentCount ? frames : []
    }
}

extension View {
    /// Animate accepted selections without replacing the native control's hit
    /// regions, keyboard target, radio-button accessibility or resting bezel.
    func elephantoNativeSelectionGlide(_ index: Int) -> some View {
        modifier(ElephantoNativeSelectionGlide(index: index))
    }
}

private struct ElephantoNativeSelectionGlide: ViewModifier {
    let index: Int
    private var motion = ElephantoMotion()

    func body(content: Content) -> some View {
        content.overlay {
            NativeSegmentGlideAccessory(index: index, animated: motion.enabled)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// The transient artwork covers only the real AppKit segment track, not the
/// picker's label or any focused field. No screenshots or credential data.
private struct NativeSegmentGlideAccessory: NSViewRepresentable {
    let index: Int
    let animated: Bool

    func makeNSView(context: Context) -> Artwork { Artwork(frame: .zero) }

    func updateNSView(_ view: Artwork, context: Context) {
        view.update(index: index, animated: animated)
    }

    final class Artwork: NSView {
        private var selection: Int?
        private var request = 0
        private let track = CALayer()
        private let pill = CALayer()
        private let selectedInk = CALayer()
        private let inkMask = CALayer()
        private let plainInk = CALayer()
        private let duration = 0.24

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            identifier = NSUserInterfaceItemIdentifier("native-segment-glide-accessory")
            track.name = "native-segment-glide-track"
            pill.name = "native-segment-glide-pill"
            track.isHidden = true
            track.masksToBounds = true
            layer?.addSublayer(track)
            track.addSublayer(pill)
            track.addSublayer(plainInk)
            track.addSublayer(selectedInk)
            selectedInk.mask = inkMask
            inkMask.backgroundColor = NSColor.white.cgColor
        }

        required init?(coder: NSCoder) { return nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { stop() }
        }

        override func setFrameSize(_ size: NSSize) {
            if frame.size != size { stop() }
            super.setFrameSize(size)
        }

        private func stop() {
            request &+= 1
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            track.isHidden = true
            pill.removeAllAnimations()
            inkMask.removeAllAnimations()
            CATransaction.commit()
        }

        func update(index: Int, animated: Bool) {
            let old = selection
            selection = index
            guard animated else { stop(); return }
            guard let old, old != index else { return }
            request &+= 1
            let token = request
            // Let AppKit publish the real selection before reading its geometry.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.request == token else { return }
                self.glide(from: old, to: index, token: token)
            }
        }

        private func nativeControl() -> NSSegmentedControl? {
            guard let root = window?.contentView, !bounds.isEmpty else { return nil }
            let owner = convert(bounds, to: root).insetBy(dx: -2, dy: -2)
            var matches: [NSSegmentedControl] = []
            func visit(_ view: NSView) {
                guard !view.isHidden, view.alphaValue > 0,
                      owner.intersects(view.convert(view.bounds, to: root)) else { return }
                if let control = view as? NSSegmentedControl,
                   owner.contains(control.convert(control.bounds, to: root)) {
                    matches.append(control)
                }
                for child in view.subviews { visit(child) }
            }
            visit(root)
            return matches.count == 1 ? matches[0] : nil
        }

        private func glide(from previous: Int, to next: Int, token: Int) {
            guard let control = nativeControl(), control.isEnabled,
                  control.trackingMode == .selectOne, control.selectedSegment == next else { stop(); return }
            // Resolve native geometry, including RTL and non-uniform segment widths.
            let segments = ElephantoNativeSegmentGeometry.frames(in: control)
                .sorted { control.userInterfaceLayoutDirection == .rightToLeft ? $0.midX > $1.midX : $0.midX < $1.midX }
            guard segments.indices.contains(previous), segments.indices.contains(next) else { stop(); return }
            let controlFrame = convert(control.bounds, from: control)
            guard !controlFrame.isEmpty else { stop(); return }
            func local(_ rect: CGRect) -> CGRect {
                convert(rect, from: control).offsetBy(dx: -controlFrame.minX, dy: -controlFrame.minY)
            }
            let radius: CGFloat = min(6, controlFrame.height / 2)
            let appearance = control.effectiveAppearance
            appearance.performAsCurrentDrawingAppearance {
                let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                let tint = (control.selectedSegmentBezelColor ?? .controlAccentColor).usingColorSpace(.sRGB)
                    ?? NSColor(srgbRed: 0.0, green: 0.40, blue: 0.84, alpha: 1)
                let selectedText = (tint.redComponent * 0.2126 + tint.greenComponent * 0.7152 + tint.blueComponent * 0.0722 > 0.62)
                    ? NSColor.black : NSColor.white
                let font = control.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize(for: control.controlSize))
                let scales = control.window?.backingScaleFactor ?? 2
                let start = track.isHidden || track.frame != controlFrame ? local(segments[previous]) : pill.presentation()?.frame ?? pill.frame
                let end = local(segments[next])
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                track.frame = controlFrame
                track.backgroundColor = (dark ? NSColor(white: 0.21, alpha: 1) : NSColor(white: 0.92, alpha: 1)).cgColor
                track.cornerRadius = radius
                track.borderWidth = 0.5
                track.borderColor = NSColor.separatorColor.cgColor
                plainInk.frame = track.bounds
                selectedInk.frame = track.bounds
                for (ink, color) in [(plainInk, NSColor.labelColor), (selectedInk, selectedText)] {
                    ink.sublayers = segments.enumerated().map { segment, rect in
                        let text = CATextLayer()
                        text.contentsScale = scales
                        text.string = NSAttributedString(string: control.label(forSegment: segment) ?? "", attributes: [
                            .font: font, .foregroundColor: color
                        ])
                        text.alignmentMode = .center
                        text.truncationMode = .end
                        let rect = local(rect)
                        let height = ceil(font.ascender - font.descender + font.leading)
                        text.frame = CGRect(x: rect.minX, y: floor(rect.midY - height / 2), width: rect.width, height: height)
                        return text
                    }
                }
                pill.backgroundColor = tint.cgColor
                pill.cornerRadius = radius
                inkMask.cornerRadius = radius
                animate(pill, from: start, to: end)
                animate(inkMask, from: start, to: end)
                track.isHidden = false
                CATransaction.commit()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
                guard let self, self.request == token else { return }
                self.stop()
            }
        }

        private func animate(_ layer: CALayer, from start: CGRect, to end: CGRect) {
            layer.frame = end
            // Same critically damped .24-second spring as the Plan pills.
            for (key, startValue, endValue) in [
                ("position", NSValue(point: CGPoint(x: start.midX, y: start.midY)), NSValue(point: CGPoint(x: end.midX, y: end.midY))),
                ("bounds", NSValue(rect: CGRect(origin: .zero, size: start.size)), NSValue(rect: CGRect(origin: .zero, size: end.size)))
            ] {
                let spring = CASpringAnimation(keyPath: key)
                spring.mass = 1
                spring.stiffness = pow(2 * .pi / duration, 2)
                spring.damping = 2 * sqrt(spring.stiffness)
                spring.duration = duration
                spring.fromValue = startValue
                spring.toValue = endValue
                layer.add(spring, forKey: key)
            }
        }
    }
}
class KeyboardOutlineView: NSView {
    var clearsOnModalWindowLoss = false
    func activeNativeModalFeedback(scoped: Bool) -> Bool {
        guard let window else { return false }
        return ElephantoMotion.nativeModalFeedbackAllowed(scoped: scoped, visible: window.isVisible,
            key: window.isKeyWindow, appActive: NSApp.isActive, covered: window.attachedSheet != nil)
    }
    var onPointerMotion: ((Bool, Bool) -> Void)?
    private var pointerPressed = false

    fileprivate func trackControlPress(_ event: NSEvent) {
        guard pointerInside, onPointerMotion != nil else { return }
        guard event.window === window, bounds.intersection(visibleRect).contains(convert(event.locationInWindow, from: nil)),
              event.type != .rightMouseDown, event.type != .otherMouseDown else {
            setPointerInside(false)
            return
        }
        let pressed = event.type != .leftMouseUp
        guard pointerPressed != pressed else { return }
        pointerPressed = pressed
        onPointerMotion?(true, pressed)
    }

    var outlineTint: NSColor? { didSet { if oldValue != outlineTint && showsKeyboardFocus { needsDisplay = true } } }
    var pointerHoverOwner: UUID? { didSet { if oldValue != pointerHoverOwner { setPointerInside(false) } } }
    var showsKeyboardFocus = false { didSet { needsDisplay = true } }
    var drawsKeyboardFocus = true { didSet { needsDisplay = true } }
    var drawsPointerHighlight = true { didSet { if oldValue != drawsPointerHighlight { needsDisplay = true } } }
    var pointerFeedbackEnabled = false {
        didSet {
            guard oldValue != pointerFeedbackEnabled else { return }
            if !pointerFeedbackEnabled { setPointerInside(false) }
            needsDisplay = true
            updateTrackingAreas()
            window?.invalidateCursorRects(for: self)
        }
    }
    var pointerCornerRadius: CGFloat = 7 { didSet { needsDisplay = true } }
    private var pointerInside = false
    private(set) var pointerLocation = NSPoint.zero
    // Paint may be inset from an unchanged target; focus and cursor bounds stay full size.
    var pointerVerticalInset: CGFloat = 0 { didSet { needsDisplay = true } }
    var pointerHighlightRect: NSRect { bounds.insetBy(dx: 0, dy: min(max(0, pointerVerticalInset), bounds.height / 2)) }
    private var pointerArea: NSTrackingArea?
    private var sidebarCursorCheckPending = false
    private var sidebarIdleObserver: CFRunLoopObserver?
    private var sidebarPressOrigin: NSPoint?
    private final var finishSidebarSelection: (@MainActor () -> Void)?
    deinit {
        if let sidebarIdleObserver { CFRunLoopObserverInvalidate(sidebarIdleObserver) }
    }
    private lazy var pointerRegistration = ElephantoPointerHoverRegistration(view: self) { [weak self] in self?.setPointerInside(false) }
    var pointerFeedbackIsAvailable: Bool { pointerFeedbackEnabled }
    var pointerCursor: NSCursor? { pointerFeedbackIsAvailable ? .pointingHand : nil }
    var restoresCursorOnHover: Bool { false }
    var protectsSidebarClickCursor: Bool { false }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        setPointerInside(false)
        updateTrackingAreas()
        needsDisplay = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea); self.pointerArea = nil }
        guard window != nil, pointerFeedbackEnabled, bounds.width > 1, bounds.height > 1 else { return }
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp]
        let target = restoresCursorOnHover ? bounds.intersection(visibleRect) : .zero
        if restoresCursorOnHover {
            guard !target.isEmpty else { return }
        } else { options.insert(.inVisibleRect) }
        let area = NSTrackingArea(rect: target, options: options, owner: self, userInfo: nil)
        addTrackingArea(area); pointerArea = area
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        let target = restoresCursorOnHover ? visibleRect.intersection(bounds) : visibleRect
        if let pointerCursor, !target.isEmpty { addCursorRect(target, cursor: pointerCursor) }
        // A layout pass can rebuild the rectangles before the next idle turn.
        if pointerInside, restoresCursorOnHover { restoreSidebarHandIfNeeded(onlyIfArrow: true) }
    }
    override func cursorUpdate(with event: NSEvent) {
        // Transparent overlays can lose cursor-rectangle precedence to the native
        // control below. Resolve the cursor in AppKit's dedicated update event.
        if restoresCursorOnHover {
            updatePointer(with: event)
            return
        }
        if let pointerCursor { pointerCursor.set() }
        else { super.cursorUpdate(with: event) }
    }
    override func mouseEntered(with event: NSEvent) {
        updatePointer(with: event)
    }
    override func mouseMoved(with event: NSEvent) {
        updatePointer(with: event)
        if pointerPressed && NSEvent.pressedMouseButtons == 0 {
            pointerPressed = false
            onPointerMotion?(pointerInside, false)
        }
        needsDisplay = true
    }
    private func updatePointer(with event: NSEvent) {
        pointerLocation = convert(event.locationInWindow, from: nil)
        // Non-clipping SwiftUI hosts can report the whole rail as visibleRect.
        // Reassert after cursor resets only inside the actual button.
        if restoresCursorOnHover {
            if NSEvent.pressedMouseButtons != 0 {
                if sidebarPressOrigin != nil { restoreSidebarHandIfNeeded(onlyIfArrow: true) }
                return
            }
            guard bounds.contains(pointerLocation), visibleRect.contains(pointerLocation),
                  !isHiddenOrHasHiddenAncestor, let window, event.window === window,
                  window.attachedSheet == nil else {
                setPointerInside(false)
                return
            }
        }
        setPointerInside(pointerFeedbackIsAvailable && pointerRegistration.acceptsPointer(at: event.locationInWindow, owner: pointerHoverOwner))
        if restoresCursorOnHover, pointerInside, let pointerCursor {
            pointerCursor.set()
            reconcileSidebarCursorAfterDispatch()
        }
    }
    // During page replacement AppKit can repeatedly reset the window's cursor
    // rectangles between drawing frames. Defer only for a real press on this
    // icon. Return ownership on exit/drag, or after the first layout settles.
    private func protectSidebarSelection() {
        guard finishSidebarSelection == nil, NSEvent.pressedMouseButtons == 1,
              let window, window.areCursorRectsEnabled, ownsSidebarHand,
              NSCursor.current === NSCursor.pointingHand || NSCursor.current === NSCursor.arrow else { return }
        var finished = false
        let finish: @MainActor () -> Void = { [weak self, weak window] in
            guard !finished else { return }
            finished = true
            self?.finishSidebarSelection = nil
            window?.enableCursorRects()
            self?.restoreSidebarHandIfNeeded(onlyIfArrow: true)
        }
        finishSidebarSelection = finish
        window.disableCursorRects()
        // A tracking loop can consume mouseUp. Keep the matching release alive
        // even if the anchor is removed, without retaining the window or view.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(800)) { finish() }
    }

    fileprivate func trackSidebarPress(_ event: NSEvent) {
        let wasPressed = sidebarPressOrigin != nil
        sidebarPressOrigin = nil
        guard pointerInside, event.window === window,
              bounds.intersection(visibleRect).contains(convert(event.locationInWindow, from: nil)) else {
            finishSidebarSelection?()
            return
        }
        if event.type == .leftMouseDown, !event.modifierFlags.contains(.control) {
            sidebarPressOrigin = event.locationInWindow
            protectSidebarSelection()
        } else if event.type != .leftMouseUp || !wasPressed {
            finishSidebarSelection?()
            return // Cancel on the first drag, including a drag within the same icon.
        }
        // Help dismissal and page selection can invalidate cursor rectangles in
        // either half of a click. Check again after AppKit dispatch, including tracking.
        restoreSidebarHandIfNeeded(onlyIfArrow: true)
        RunLoop.main.perform(inModes: [.default, .eventTracking]) { [weak self] in
            MainActor.assumeIsolated { self?.restoreSidebarHandIfNeeded(onlyIfArrow: true) }
        }
    }

    // Another hover exit or the immediate help panel can reset the hand later
    // in this event. Coalesce moves and verify the live target before restoring.
    private func reconcileSidebarCursorAfterDispatch() {
        guard !sidebarCursorCheckPending else { return }
        sidebarCursorCheckPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.sidebarCursorCheckPending = false
            self.restoreSidebarHandIfNeeded()
        }
    }

    // Layout or help presentation can reset the cursor several turns after
    // mouse movement stops. Observe only a hovered rail target in default mode.
    // This never wakes the loop, polls a timer, or runs during menu tracking.
    private func observeSidebarCursor() {
        guard sidebarIdleObserver == nil, restoresCursorOnHover, NSApp.isActive,
              let window, window.isVisible, window.isKeyWindow else { return }
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue,
                                                         true, CFIndex.max) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.restoreSidebarHandIfNeeded(onlyIfArrow: true)
            }
        }
        sidebarIdleObserver = observer
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .defaultMode)
    }

    private func restoreSidebarHandIfNeeded(onlyIfArrow: Bool = false) {
        guard pointerInside, (!onlyIfArrow && NSEvent.pressedMouseButtons == 0) || NSCursor.current === NSCursor.arrow,
              ownsSidebarHand, let pointerCursor else { return }
        pointerCursor.set()
    }
    fileprivate var ownsSidebarHand: Bool {
        guard pointerInside, restoresCursorOnHover else { return false }
        guard pointerFeedbackIsAvailable, NSApp.isActive,
              let window, window.isVisible, window.isKeyWindow,
              !isHiddenOrHasHiddenAncestor, window.attachedSheet == nil else {
            setPointerInside(false)
            return false
        }
        let screenPoint = NSEvent.mouseLocation
        let point = window.convertPoint(fromScreen: screenPoint)
        let buttons = NSEvent.pressedMouseButtons
        if buttons != 0 {
            // A native tracking loop can consume drag events before local monitors.
            guard buttons == 1, let origin = sidebarPressOrigin,
                  hypot(point.x - origin.x, point.y - origin.y) < 3 else { return false }
        }
        guard bounds.intersection(visibleRect).contains(convert(point, from: nil)),
              pointerRegistration.acceptsPointer(at: point, owner: pointerHoverOwner),
              NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == window.windowNumber else {
            setPointerInside(false)
            return false
        }
        return true
    }
    override func mouseExited(with event: NSEvent) {
        if event.window === window, ownsSidebarHand {
            // Rebuilding a tracking area can synthesize an exit even after mouse-up.
            if NSCursor.current === NSCursor.arrow { NSCursor.pointingHand.set() }
            return
        }
        setPointerInside(false)
    }
    private func setPointerInside(_ inside: Bool) {
        guard pointerInside != inside else { return }
        pointerInside = inside
        pointerPressed = inside && NSEvent.pressedMouseButtons != 0
        if onPointerMotion != nil {
            // SwiftUI can detach an anchor or disable it during an update.
            // Deliver the final edge only, never a stale exit during a layout pass.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pointerInside == inside else { return }
                self.onPointerMotion?(inside, self.pointerPressed)
            }
        }
        if inside {
            pointerRegistration.entered()
            if restoresCursorOnHover { observeSidebarCursor() }
        } else {
            sidebarPressOrigin = nil
            finishSidebarSelection?()
            if let sidebarIdleObserver {
                CFRunLoopObserverInvalidate(sidebarIdleObserver)
                self.sidebarIdleObserver = nil
            }
            pointerRegistration.exited()
        }
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let pointerRect = pointerHighlightRect.intersection(bounds)
        if pointerInside, pointerFeedbackIsAvailable, drawsPointerHighlight, pointerRect.width > 2, pointerRect.height > 2 {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let radius = min(max(0, pointerCornerRadius), min(pointerRect.width, pointerRect.height) / 2)
            let path = NSBezierPath(roundedRect: pointerRect, xRadius: radius, yRadius: radius)
            NSColor.controlAccentColor.withAlphaComponent(dark ? 0.16 : 0.09).setFill()
            path.fill()
        }
        guard showsKeyboardFocus && drawsKeyboardFocus else { return }
        (outlineTint ?? .keyboardFocusIndicatorColor).setStroke()
        // Match the actual control's capsule/rounded surface. Inset the stroke so
        // parent card clipping cannot trim its outer half or corners.
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let radius = min(max(0, pointerCornerRadius - 1), min(rect.width, rect.height) / 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        path.lineWidth = 2
        path.stroke()
    }
}

private struct KeyboardControlMetadata: NSViewRepresentable {
    let name: String
    let cornerRadius: CGFloat
    var verticalInset: CGFloat = 0
    let enabled: Bool
    let pointerTarget: ClickablePointerTarget
    func makeNSView(context: Context) -> View {
        let view = View(); pointerTarget.view = view; return view
    }
    func updateNSView(_ view: View, context: Context) {
        pointerTarget.view = view
        view.name = name
        view.pointerHoverOwner = context.environment.elephantoPointerHoverOwner
        view.pointerCornerRadius = cornerRadius
        view.pointerVerticalInset = verticalInset
        view.identifier = NSUserInterfaceItemIdentifier("elephanto-clickable-" + name)
        view.pointerFeedbackEnabled = enabled && context.environment.isEnabled
        view.drawsPointerHighlight = context.environment.editorPointerFill
    }
    final class View: KeyboardOutlineView {
        var name = ""
        // Owned buttons/menu/toggle anchors handle their own feedback. Metadata
        // adds it only to native editors, date/time controls, sliders and choices.
        private weak var cachedControl: NSControl?
        private var cachedFrame = NSRect.zero
        private func supported(_ control: NSControl) -> Bool {
            control is NSPopUpButton || control is NSSlider || control is NSDatePicker
                || control is NSSegmentedControl || ((control as? NSTextField)?.isEditable == true)
        }
        private var nativeControl: NSControl? {
            guard let root = window?.contentView, pointerFeedbackEnabled else { return nil }
            let frame = convert(bounds, to: root)
            if let cachedControl, cachedControl.window === window, cachedFrame == frame { return cachedControl }
            // SwiftUI can return a hosting/hover view from hitTest rather than the
            // native popup below it. Match the actual native control by its bounds.
            var candidates: [(NSControl, CGFloat)] = []
            func visit(_ view: NSView) {
                guard !view.isHidden else { return }
                if let control = view as? NSControl, supported(control) {
                    let rect = control.convert(control.bounds, to: root)
                    if frame.contains(NSPoint(x: rect.midX, y: rect.midY)),
                       rect.insetBy(dx: -2, dy: -2).contains(NSPoint(x: frame.midX, y: frame.midY)) {
                        candidates.append((control, abs(rect.width - frame.width) + abs(rect.height - frame.height)))
                    }
                }
                for child in view.subviews { visit(child) }
            }
            visit(root)
            cachedControl = candidates.min { $0.1 < $1.1 }?.0
            cachedFrame = frame
            return cachedControl
        }
        override var pointerFeedbackIsAvailable: Bool {
            guard pointerFeedbackEnabled, let control = nativeControl, control.isEnabled else { return false }
            return control is NSPopUpButton || control is NSSlider || control is NSDatePicker
                || control is NSSegmentedControl || ((control as? NSTextField)?.isEditable == true)
        }
        override var pointerCursor: NSCursor? {
            guard pointerFeedbackIsAvailable else { return nil }
            return (nativeControl as? NSTextField)?.isEditable == true ? .iBeam : .pointingHand
        }
        override var pointerHighlightRect: NSRect {
            guard let segmented = nativeControl as? NSSegmentedControl else { return super.pointerHighlightRect }
            guard segmented.isEnabled else { return .zero }
            return ElephantoNativeSegmentGeometry.frames(in: segmented)
                .map { convert($0, from: segmented).intersection(bounds) }
                .first { $0.contains(pointerLocation) } ?? .zero
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }
}

struct KeyboardControlAnchor: NSViewRepresentable {
    var cornerRadius: CGFloat = 7
    var verticalInset: CGFloat = 0
    var role = "AXButton"
    let name: String
    let region: String
    let enabled: Bool
    var usesCustomPointerFeedback = false
    var drawsPointerHighlight = true
    var usesDefaultPointerCursor = false
    var nativeHandRecovery = false
    var highlightAspectRatio: CGFloat? = nil
    var horizontalMove: ((Int) -> Void)? = nil
    var onControlHover: ((ElephantoControlHover) -> Void)? = nil
    var onFocus: (() -> Void)? = nil
    let action: () -> Void
    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View, context: Context) {
        view.outlineTint = context.environment.keyboardOutlineTint.map { NSColor($0) }
        view.pointerHoverOwner = context.environment.elephantoPointerHoverOwner
        view.pointerCornerRadius = cornerRadius
        view.pointerVerticalInset = verticalInset
        view.role = role; view.name = name; view.region = region; view.enabled = enabled; view.action = action; view.onFocus = onFocus; view.horizontalMove = horizontalMove
        let modalScope = context.environment.elephantoNativeModalHoverScope
        view.clearsOnModalWindowLoss = modalScope
        if let onControlHover {
            view.onPointerMotion = { [weak view] inside, pressed in
                guard let view else { return }
                // Rows and cards retain their own icon or artwork feedback.
                let compact = view.bounds.height <= 56 && view.bounds.width <= 300
                onControlHover(.init(hovered: inside && view.enabled, pressed: pressed, compact: compact,
                                     activeNativeModal: view.activeNativeModalFeedback(scoped: modalScope)))
            }
        } else {
            view.onPointerMotion = nil
        }
        view.identifier = NSUserInterfaceItemIdentifier("elephanto-clickable-" + name)
        view.usesDefaultPointerCursor = usesDefaultPointerCursor
        view.nativeHandRecovery = nativeHandRecovery
        view.pointerFeedbackEnabled = enabled && !usesCustomPointerFeedback && !context.environment.elephantoSidebarArranging
        view.drawsPointerHighlight = drawsPointerHighlight
        view.highlightAspectRatio = highlightAspectRatio
        view.drawsKeyboardFocus = !usesCustomPointerFeedback
        view.preservesDistinctFocus = usesCustomPointerFeedback
    }
    class View: KeyboardOutlineView {
        var usesDefaultPointerCursor = false {
            didSet {
                if oldValue != usesDefaultPointerCursor { window?.invalidateCursorRects(for: self) }
            }
        }
        override var pointerCursor: NSCursor? {
            usesDefaultPointerCursor ? nil : super.pointerCursor
        }
        var highlightAspectRatio: CGFloat? {
            didSet { if oldValue != highlightAspectRatio { needsDisplay = true } }
        }
        override var pointerHighlightRect: NSRect {
            let rect = super.pointerHighlightRect
            guard let ratio = highlightAspectRatio, ratio > 0, ratio.isFinite else { return rect }
            let width = min(rect.width, rect.height * ratio)
            let height = min(rect.height, rect.width / ratio)
            return rect.insetBy(dx: (rect.width - width) / 2, dy: (rect.height - height) / 2)
        }
        var name = ""
        var role = "AXButton"
        var region = "content"
        var enabled = true
        var nativeHandRecovery = false {
            didSet {
                if nativeHandRecovery != oldValue {
                    updateTrackingAreas()
                    window?.invalidateCursorRects(for: self)
                }
            }
        }
        override var restoresCursorOnHover: Bool { (region == "sidebar" || nativeHandRecovery) && enabled && !usesDefaultPointerCursor }
        override var protectsSidebarClickCursor: Bool { region == "sidebar" && enabled }
        var preservesDistinctFocus = false
        var action: () -> Void = {}
        var onFocus: (() -> Void)?
        var horizontalMove: ((Int) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }
}

/// Popovers with their own row-selection model still receive parent-window keys.
/// Weak registrations avoid rescanning the SwiftUI hierarchy on every key event.
final class KeyboardLocalEventScope {
    private final class WeakEntry {
        weak var value: KeyboardLocalEventScope?
        init(_ value: KeyboardLocalEventScope) { self.value = value }
    }
    private static var entries: [WeakEntry] = []
    weak var view: NSView?
    private weak var presenter: NSWindow?
    init(view: NSView) {
        self.view = view
        presenter = NSApp.keyWindow ?? NSApp.mainWindow
        Self.entries.removeAll { $0.value == nil }
        Self.entries.append(WeakEntry(self))
    }
    func receives(_ event: NSEvent) -> Bool {
        guard let window = view?.window, window.isVisible,
              let source = event.window ?? NSApp.keyWindow ?? NSApp.mainWindow else { return false }
        return source === window || source === presenter || source === window.parent
    }
    static func owns(_ event: NSEvent) -> Bool {
        entries.contains { $0.value?.receives(event) == true }
    }
}

struct KeyboardNavigationIntentMonitor: NSViewRepresentable {
    let onTab: (_ wasInDetail: Bool, _ wasInSearch: Bool, _ reverse: Bool) -> Void
    let tabFocusOrigin: () -> (detail: Bool, search: Bool)
    let onEscape: () -> Void
    let shouldReleaseKeyboardFocus: () -> Bool
    let activateSidebarOnReturn: () -> Bool
    let shouldActivateOnReturn: () -> Bool
    var searchIsPresented: () -> Bool = { false }
    var handlesSearchPopover = false
    var handlesChoicePopover = false
    var handlesTransientWindow = false
    var initialChoiceLabel: String? = nil

    func searchPresentation(_ value: @escaping () -> Bool) -> Self {
        var copy = self; copy.searchIsPresented = value; return copy
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onTab: onTab, tabFocusOrigin: tabFocusOrigin,
                    onEscape: onEscape,
                    shouldReleaseKeyboardFocus: shouldReleaseKeyboardFocus,
                    activateSidebarOnReturn: activateSidebarOnReturn,
                    shouldActivateOnReturn: shouldActivateOnReturn)
    }

    func makeNSView(context: Context) -> NSView {
        let view = AttachmentView(frame: .zero)
        context.coordinator.searchIsPresented = searchIsPresented
        context.coordinator.handlesSearchPopover = handlesSearchPopover
        context.coordinator.handlesChoicePopover = handlesChoicePopover
        context.coordinator.handlesTransientWindow = handlesTransientWindow
        context.coordinator.initialChoiceLabel = initialChoiceLabel
        view.didAttach = { [weak coordinator = context.coordinator] window in
            coordinator?.focusInitialChoice(in: window)
        }
        context.coordinator.observedView = view
        context.coordinator.start()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.searchIsPresented = searchIsPresented
        context.coordinator.onTab = onTab
        context.coordinator.tabFocusOrigin = tabFocusOrigin
        context.coordinator.onEscape = onEscape
        context.coordinator.shouldReleaseKeyboardFocus = shouldReleaseKeyboardFocus
        context.coordinator.activateSidebarOnReturn = activateSidebarOnReturn
        context.coordinator.shouldActivateOnReturn = shouldActivateOnReturn
    }

    final class AttachmentView: NSView {
        var didAttach: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { didAttach?(window) }
        }
        override func layout() {
            super.layout()
            if let window { didAttach?(window) }
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        private final class WeakScope {
            weak var value: Coordinator?
            init(_ value: Coordinator) { self.value = value }
        }
        private static var scopes: [WeakScope] = []
        var onTab: (Bool, Bool, Bool) -> Void
        var tabFocusOrigin: () -> (detail: Bool, search: Bool)
        var onEscape: () -> Void
        var shouldReleaseKeyboardFocus: () -> Bool
        var activateSidebarOnReturn: () -> Bool
        var shouldActivateOnReturn: () -> Bool
        weak var observedView: NSView?
        private var monitor: Any?
        private var generation = 0
        private var endScrollGeneration = 0
        private var pendingEndScroll: DispatchWorkItem?
        private var focused: Control?
        private weak var outline: KeyboardOutlineView?
        private var ringWanted = false
        private var resumeClicked = false
        private var enterPage = false
        private var pendingTabs: [Bool] = []
        private var discovering = false
        private var observers: [NSObjectProtocol] = []
        private var suppressedKey: UInt16?
        var focusDiagnostic: String {
            guard let view = focused?.object as? NSView else { return "No focused view" }
            return "wanted=\(ringWanted), bounds=\(view.bounds), visible=\(view.visibleRect), frame=\(Self.frame(view)), clip=\(String(describing: view.enclosingScrollView?.contentView.bounds)), window=\(String(describing: view.window?.frame)), screenTop=\(NSScreen.screens.first?.frame.maxY ?? 0), ring=\(String(describing: focusRingFrame)), ringVisible=\(outline?.showsKeyboardFocus ?? false), hidden=\(view.isHiddenOrHasHiddenAncestor)"
        }
        static func focusedControl(in window: NSWindow) -> Control? {
            scopes.compactMap { $0.value }.first { $0.observedView?.window === window && !$0.handlesSearchPopover }?.focused
        }
        static func focusedSearchControl(presentedBy window: NSWindow) -> Control? {
            scopes.reversed().compactMap { $0.value }.first {
                $0.handlesSearchPopover && !$0.searchDismissed
                    && $0.observedView?.window?.isVisible == true
                    && ($0.presentingWindow === window || $0.observedView?.window?.parent === window)
            }?.focused
        }
        static func diagnostics(in window: NSWindow) -> String {
            scopes.compactMap { $0.value }.filter { $0.observedView?.window === window }.map { "focus=\($0.focusedControlLabel ?? "nil"), active=\($0.keyboardActive), \($0.focusDiagnostic)" }.joined(separator: "; ")
        }
        var focusedControlLabel: String? { focused?.label }
        var focusRingFrame: NSRect? {
            guard ringWanted, let focused, let view = focused.object as? NSView, view.window != nil else { return nil }
            guard view.visibleRect.insetBy(dx: -1, dy: -1).contains(view.bounds) else { return nil }
            return screenRect(Self.frame(view))
        }
        private var menuTracking = false
        private var keyboardActive = false
        var searchIsPresented: () -> Bool = { false }
        var handlesSearchPopover = false
        var handlesChoicePopover = false
        var handlesTransientWindow = false
        var initialChoiceLabel: String?
        private var didFocusInitialChoice = false
        private var discoveringInitialChoice = false
        private var receivesParentKeys = false
        private var searchDismissed = false
        private weak var presentingWindow: NSWindow?

        struct Control {
            let object: NSObject
            let label: String
            let role: String
            let frame: NSRect
            let actions: [String]
            var outline: NSView? = nil
            var isText: Bool { role == "AXTextField" || role == "AXTextArea" }
        }

        init(onTab: @escaping (Bool, Bool, Bool) -> Void,
             tabFocusOrigin: @escaping () -> (detail: Bool, search: Bool),
             onEscape: @escaping () -> Void,
             shouldReleaseKeyboardFocus: @escaping () -> Bool,
             activateSidebarOnReturn: @escaping () -> Bool,
             shouldActivateOnReturn: @escaping () -> Bool) {
            self.onTab = onTab
            self.tabFocusOrigin = tabFocusOrigin
            self.onEscape = onEscape
            self.shouldReleaseKeyboardFocus = shouldReleaseKeyboardFocus
            self.activateSidebarOnReturn = activateSidebarOnReturn
            self.shouldActivateOnReturn = shouldActivateOnReturn
        }

        private func isHeader(_ c: Control) -> Bool {
            c.label.hasPrefix("Search Elephanto") || c.label == "Open Sync History"
                || c.label.hasPrefix("Edit user name:")
        }
        private func isPage(_ c: Control) -> Bool { (c.object as? KeyboardControlAnchor.View)?.region != "sidebar" && !isHeader(c) && c.label != "Close Search" }

        func start() {
            guard monitor == nil else { return }
            Self.scopes.removeAll { $0.value == nil }
            Self.scopes.append(WeakScope(self))
            presentingWindow = NSApp.keyWindow ?? NSApp.mainWindow
            keyboardActive = handlesChoicePopover || handlesTransientWindow
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: .elephantoDismissSearchFocus, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.cancelPendingEndScroll()
                if self.handlesSearchPopover {
                    // A popover can remain visible during its closing animation.
                    // Retire its event scope immediately and cancel queued discovery.
                    self.generation += 1
                    self.pendingTabs.removeAll()
                    self.hideRing()
                    self.focused = nil
                    self.receivesParentKeys = false
                    self.searchDismissed = true
                }
                else { self.hideRing(); self.enterPage = self.focused == nil }
            })
            observers.append(center.addObserver(forName: Notification.Name("ElephantoKeyboardEnterSearch"), object: nil, queue: .main) { [weak self] note in
                guard let self else { return }
                self.cancelPendingEndScroll()
                guard self.handlesSearchPopover, let window = self.observedView?.window, window.isVisible else { return }
                if let source = note.object as? NSWindow, source !== self.presentingWindow && source !== window.parent { return }
                self.keyboardActive = true
                self.receivesParentKeys = true
                self.searchDismissed = false
                NSApp.mainWindow?.makeFirstResponder(nil)
                window.makeKey()
                self.pendingTabs.append(note.userInfo?["reverse"] as? Bool ?? false)
                self.advance(in: window)
            })
            observers.append(center.addObserver(forName: Notification.Name("ElephantoKeyboardPageChanged"), object: nil, queue: .main) { [weak self] _ in
                self?.cancelPendingEndScroll()
                self?.generation += 1
                self?.focused = nil
                self?.pendingTabs.removeAll()
                self?.enterPage = true
                self?.hideRing()
            })
            observers.append(center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                self?.cancelPendingEndScroll()
                self?.menuTracking = true
                self?.hideRing()
            })
            observers.append(center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in self?.menuTracking = false })
            for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
                observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    guard let self, let changed = note.object as? NSWindow,
                          changed === self.observedView?.window else { return }
                    self.cancelPendingEndScroll()
                })
            }
            for name in [NSView.boundsDidChangeNotification, NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
                observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    guard let self, let window = self.observedView?.window else { return }
                    if let changed = note.object as? NSWindow, changed !== window { return }
                    if let changed = note.object as? NSView,
                       let content = window.contentView, !changed.isDescendant(of: content) { return }
                    DispatchQueue.main.async { [weak self] in self?.refreshRing() }
                })
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
                guard let self else { return event }
                guard let window = self.observedView?.window,
                      let eventWindow = event.window ?? NSApp.keyWindow ?? NSApp.mainWindow else { return event }
                if self.handlesSearchPopover && self.searchDismissed { return event }
                let isKey = event.type == .keyDown || event.type == .keyUp
                // Input only supersedes this window's End intent. A wheel over
                // another nonactivating window must not cancel its settling.
                // Parent-routed keys still belong to the transient scope, even
                // when a native editor or a newer scope handles them below.
                let routesParentKeys = window.isVisible && isKey
                    && (self.handlesChoicePopover || self.handlesTransientWindow
                        || self.handlesSearchPopover)
                    && (eventWindow === self.presentingWindow || eventWindow === window.parent)
                if (eventWindow === window || routesParentKeys),
                   event.type == .keyDown || event.type == .leftMouseDown
                    || event.type == .rightMouseDown || event.type == .scrollWheel {
                    self.cancelPendingEndScroll()
                }
                if event.type == .keyDown, event.keyCode == 53, eventWindow === window || routesParentKeys {
                    ElephantoRowSwipeAnchor.Registry.shared.cancelInteractionsForEscape(in: eventWindow)
                }
                if !self.handlesSearchPopover && self.searchIsPresented(), eventWindow === window {
                    if event.type == .keyDown && event.keyCode == 53 {
                        NotificationCenter.default.post(name: .elephantoDismissSearchFocus, object: nil,
                                                        userInfo: ["escape": true])
                        return nil
                    }
                    if event.type == .leftMouseDown {
                        let hit = window.contentView?.hitTest(event.locationInWindow)
                        let editingSearch = SearchFieldClickObserverView.containsHeaderClick(event, in: window)
                            || (hit as? NSTextView)?.isFieldEditor == true
                            || (hit as? NSSearchField)?.accessibilityLabel() == "Search Elephanto"
                        if !editingSearch {
                            NotificationCenter.default.post(name: .elephantoDismissSearchFocus, object: nil)
                        }
                    }
                }
                if isKey, KeyboardLocalEventScope.owns(event) { return event }
                // Local event-monitor order is not a focus order. The newest
                // visible transient scope gets first refusal even if the parent
                // monitor is invoked first by AppKit.
                if isKey, let preferred = Self.scopes.reversed().compactMap({ $0.value }).first(where: { scope in
                    guard let observed = scope.observedView, let target = observed.window, target.isVisible, !observed.isHiddenOrHasHiddenAncestor else { return false }
                    if scope.handlesSearchPopover && scope.searchDismissed { return false }
                    let transient = scope.handlesChoicePopover || scope.handlesTransientWindow
                        || scope.handlesSearchPopover
                    return transient && (eventWindow === target || eventWindow === scope.presentingWindow
                        || eventWindow === target.parent)
                }), preferred !== self { return event }
                guard eventWindow === window || routesParentKeys,
                      !self.menuTracking else { return event }
                if event.type == .scrollWheel {
                    DispatchQueue.main.async { [weak self] in self?.refreshRing() }
                    return event
                }
                if event.type == .leftMouseDown || event.type == .rightMouseDown {
                    self.generation += 1
                    self.pendingTabs.removeAll()
                    self.hideRing()
                    let point = window.convertPoint(toScreen: event.locationInWindow)
                    self.discover(in: window) { [weak self] controls in
                        guard let self else { return }
                        let clicked = controls.filter { self.screenRect($0.frame).contains(point) }
                            .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
                        self.focused = clicked
                        self.enterPage = clicked.map { ($0.object as? KeyboardControlAnchor.View)?.region == "sidebar" } ?? false
                        self.resumeClicked = clicked.map { $0.label.contains("Finder") } ?? false
                    }
                    return event
                }
                if event.type == .keyUp {
                    if self.suppressedKey == event.keyCode { self.suppressedKey = nil; return nil }
                    return event
                }
                guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return event }
                guard event.keyCode == 48 || event.keyCode == 53 || self.keyboardActive else { return event }
                switch event.keyCode {
                case 48:
                    self.keyboardActive = true
                    let origin = self.tabFocusOrigin()
                    let reverse = event.modifierFlags.contains(.shift)
                    self.onTab(origin.detail, origin.search, reverse)
                    self.pendingTabs.append(reverse)
                    self.advance(in: window)
                    return nil
                case 36, 76, 49:
                    if window.firstResponder is NSTextView || window.firstResponder is NSTextField { return event }
                    if event.keyCode != 49,
                       (window.firstResponder as? NSSlider)?.identifier?.rawValue == "explorer-pane-divider" {
                        return event
                    }
                    guard let control = self.focused, !control.isText else { return event }
                    self.suppressedKey = event.keyCode
                    self.activate(control, in: window)
                    return nil
                case 123, 124:
                    if let anchor = self.focused?.object as? KeyboardControlAnchor.View,
                       let move = anchor.horizontalMove {
                        move(event.keyCode == 124 ? 1 : -1)
                        return nil
                    }
                    if let segmented = self.focused?.object as? NSSegmentedControl {
                        let delta = event.keyCode == 124 ? 1 : -1
                        segmented.selectedSegment = min(max(segmented.selectedSegment + delta, 0), segmented.segmentCount - 1)
                        segmented.sendAction(segmented.action, to: segmented.target)
                        return nil
                    }
                    return event
                case 125, 126:
                    if let stepper = self.focused?.object as? NSStepper {
                        stepper.doubleValue = min(max(stepper.doubleValue + (event.keyCode == 125 ? -stepper.increment : stepper.increment), stepper.minValue), stepper.maxValue)
                        stepper.sendAction(stepper.action, to: stepper.target)
                        return nil
                    }
                    if self.handlesChoicePopover || (self.handlesSearchPopover && !(window.firstResponder is NSTextView)) {
                        self.pendingTabs.append(event.keyCode == 126)
                        self.advance(in: window)
                        return nil
                    }
                    if window.firstResponder is NSTextView || window.firstResponder is NSTextField { return event }
                    if let control = self.focused,
                       (["Active backup", "Available Elephantos", "Schedule source folder", "Restore point"].contains(control.label)
                        || ["AXPopUpButton", "AXMenuButton", "AXComboBox"].contains(control.role)) {
                        self.activate(control, in: window)
                        return nil
                    }
                    return self.scroll(window, key: event.keyCode) ? nil : event
                case 115, 116, 119, 121:
                    if window.firstResponder is NSTextView || window.firstResponder is NSTextField { return event }
                    return self.scroll(window, key: event.keyCode) ? nil : event
                case 53:
                    self.keyboardActive = false
                    self.generation += 1
                    self.pendingTabs.removeAll()
                    self.focused = nil
                    // Escape explicitly leaves the current editor/control. The
                    // next Tab starts the page rather than adopting stale native focus.
                    self.enterPage = true
                    self.resumeClicked = false
                    self.hideRing()
                    self.onEscape()
                    return event
                default: return event
                }
            }
        }

        func discover(in window: NSWindow, completion: @escaping ([Control]) -> Void) {
            let token = generation
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.generation == token,
                      let content = window.contentView else { completion([]); return }
                var anchors: [KeyboardControlAnchor.View] = []
                var native: [NSControl] = []
                var metadata: [KeyboardControlMetadata.View] = []
                func visit(_ view: NSView) {
                    guard !view.isHidden else { return }
                    if let boundary = view as? KeyboardInteractionBoundary,
                       !MainActor.assumeIsolated({ boundary.keyboardInteractionEnabled }) { return }
                    if let marker = view as? KeyboardControlMetadata.View { metadata.append(marker) }
                    if let anchor = view as? KeyboardControlAnchor.View, anchor.enabled { anchors.append(anchor) }
                    else if let control = view as? NSControl, control.isEnabled,
                            (control is NSButton || control is NSTextField || control is NSSegmentedControl || control is NSStepper || control is NSSlider || control is NSDatePicker),
                            !(control is NSScroller), control.identifier?.rawValue != "ElephantoKeyboardDecoration", !(control is NSTextField && !(control as! NSTextField).isEditable) {
                        native.append(control)
                    }
                    for child in view.subviews { visit(child) }
                }
                visit(content)
                let candidates = anchors.filter { $0.bounds.width > 1 && $0.bounds.height > 1 && $0.name != "Elephanto, open Dashboard" }.map {
                    Control(object: $0, label: $0.name.isEmpty ? "Toggle" : $0.name, role: $0.role, frame: Self.frame($0), actions: ["AXPress"])
                }
                // A custom ToggleStyle can contain a registered button itself.
                // Keep one focus target, preferring its specific accessible name.
                var anchored: [Control] = []
                for candidate in candidates.sorted(by: { a, b in
                    let generic: Set<String> = ["Action", "Toggle", ""]
                    return !generic.contains(a.label) && generic.contains(b.label)
                }) {
                    // Chart sectors explicitly own distinct shapes, even when
                    // their rectangular centers coincide. Avoid the quadratic
                    // duplicate search for these already-distinct controls.
                    if (candidate.object as? KeyboardControlAnchor.View)?.preservesDistinctFocus == true {
                        anchored.append(candidate); continue
                    }
                    guard !anchored.contains(where: {
                        // Radial segments and their Back control can share a
                        // center while owning different actions and hit shapes.
                        ($0.object as? KeyboardControlAnchor.View)?.preservesDistinctFocus != true
                            && (candidate.object as? KeyboardControlAnchor.View)?.preservesDistinctFocus != true
                            && Self.sameScrollContext($0.object, candidate.object)
                            && abs($0.frame.midX - candidate.frame.midX) < 2
                            && abs($0.frame.midY - candidate.frame.midY) < 2
                    }) else { continue }
                    anchored.append(candidate)
                }
                let controls = native.compactMap { control -> Control? in
                    let frame = Self.frame(control)
                    guard frame.width > 1, frame.height > 1,
                          !anchored.contains(where: {
                              Self.sameScrollContext($0.object, control)
                                  && $0.frame.insetBy(dx: -2, dy: -2).contains(NSPoint(x: frame.midX, y: frame.midY))
                          }) else { return nil }
                    let metadataView = metadata.filter {
                        Self.sameScrollContext($0, control)
                            && Self.frame($0).contains(NSPoint(x: frame.midX, y: frame.midY))
                    }.min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
                    let label = [metadataView?.name, (control.identifier?.rawValue == "archive-time-Hour" ? "Hour" : control.identifier?.rawValue == "archive-time-Minute" ? "Minute" : control.identifier?.rawValue), (control as? NSTextField)?.placeholderString, (control as? NSButton)?.title].compactMap { $0 }.first { !$0.isEmpty } ?? "Control"
                    return Control(object: control, label: label, role: control is NSTextField ? "AXTextField" : control is NSPopUpButton ? "AXPopUpButton" : "AXButton", frame: frame, actions: ["AXPress"], outline: metadataView)
                }
                let ordered = (anchored + controls).map { ($0, Self.readingKey($0.object)) }
                    .sorted { $0.1.lexicographicallyPrecedes($1.1) }
                completion(ordered.map(\.0))
            }
        }

        private static func sameScrollContext(_ left: NSObject, _ right: NSObject) -> Bool {
            (left as? NSView)?.enclosingScrollView === (right as? NSView)?.enclosingScrollView
        }

        /// Treat a scroll document as one reading-order block. Clip offsets may
        /// change actual hit/focus frames, but must not reorder its controls.
        private static func readingKey(_ object: NSObject) -> [CGFloat] {
            guard let view = object as? NSView else { return [] }
            func key(_ rect: NSRect) -> [CGFloat] {
                [(rect.midY / 8).rounded(), rect.minX, rect.minY]
            }
            func documentKey(_ child: NSView, in document: NSView) -> [CGFloat] {
                let rect = document.convert(child.bounds, from: child)
                let top = document.isFlipped ? rect.minY - document.bounds.minY
                    : document.bounds.maxY - rect.maxY
                return key(NSRect(x: rect.minX - document.bounds.minX, y: top,
                                  width: rect.width, height: rect.height))
            }
            var levels: [NSScrollView] = []
            var scroll = view.enclosingScrollView
            while let current = scroll {
                levels.append(current)
                scroll = current.superview?.enclosingScrollView
            }
            guard let outer = levels.last else { return key(frame(view)) }
            var result = key(frame(outer.contentView))
            var document = outer.documentView
            for nested in levels.reversed().dropFirst() {
                if let parent = document { result += documentKey(nested.contentView, in: parent) }
                document = nested.documentView
            }
            if let document { result += documentKey(view, in: document) }
            return result
        }

        private static func frame(_ object: NSObject) -> NSRect {
            guard let view = object as? NSView, let window = view.window else { return .zero }
            let screen = window.convertToScreen(view.convert(view.bounds, to: nil))
            return NSRect(x: screen.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.maxY, width: screen.width, height: screen.height)
        }

        private func advance(in window: NSWindow) {
            guard !discovering, !pendingTabs.isEmpty else { return }
            discovering = true
            hideRing()
            discover(in: window) { [weak self, weak window] raw in
                guard let self, let window else { return }
                self.discovering = false
                guard !raw.isEmpty, !self.pendingTabs.isEmpty else { self.pendingTabs.removeAll(); return }
                let controls = raw.filter(self.isPage) + raw.filter { self.isHeader($0) && !$0.label.hasPrefix("Search Elephanto") && $0.label != "Close Search" } + raw.filter { ($0.object as? KeyboardControlAnchor.View)?.region == "sidebar" }
                var current = self.focused.flatMap { old in controls.firstIndex { $0.object === old.object } }
                // A plan mode's native view can be replaced during a layout
                // or disclosure update. Continue from its unique semantic
                // target instead of jumping back to the start of the page.
                if current == nil, !self.enterPage, let old = self.focused,
                   old.label.hasPrefix("plan-sync-mode-choice-") {
                    let matches = controls.indices.filter { controls[$0].label == old.label }
                    if matches.count == 1 { current = matches[0] }
                }
                // Native sheets can focus a text field before our first Tab. Continue
                // from that editor rather than selecting the first field a second time.
                if current == nil, !self.enterPage {
                    let responder = window.firstResponder
                    let editingField = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSObject : nil }
                    let native = editingField ?? responder as? NSControl
                    if let native { current = controls.firstIndex { $0.object === native } }
                }
                for reverse in self.pendingTabs {
                    if self.enterPage { current = nil; self.enterPage = false }
                    if self.resumeClicked, current != nil { self.resumeClicked = false; continue }
                    if let index = current {
                        current = (index + (reverse ? controls.count - 1 : 1)) % controls.count
                    } else {
                        current = reverse ? controls.count - 1 : 0
                    }
                }
                self.pendingTabs.removeAll()
                if let current { self.focus(controls[current], in: window) }
            }
        }

        // Only value pickers request this initial focus. Other menus retain their
        // existing entry behavior. Discovery includes offscreen non-lazy choices;
        // focus scrolls the selected row into view before subsequent arrow keys.
        func focusInitialChoice(in window: NSWindow) {
            guard handlesChoicePopover, !didFocusInitialChoice, !discoveringInitialChoice,
                  let initialChoiceLabel else { return }
            discoveringInitialChoice = true
            discover(in: window) { [weak self, weak window] controls in
                guard let self else { return }
                self.discoveringInitialChoice = false
                guard let window, !self.didFocusInitialChoice,
                      self.focused == nil,
                      let selected = controls.first(where: { $0.label == initialChoiceLabel }) else { return }
                self.didFocusInitialChoice = true
                self.focus(selected, in: window)
            }
        }

        func focus(_ control: Control, in window: NSWindow) {
            cancelPendingEndScroll()
            let changed = focused?.object !== control.object
            focused = control
            if changed, let anchor = control.object as? KeyboardControlAnchor.View, anchor.enabled { anchor.onFocus?() }
            ringWanted = true
            NotificationCenter.default.post(name: .elephantoKeyboardFocusChanged, object: window,
                userInfo: ["view": control.object])
            if let native = control.object as? NSControl { window.makeFirstResponder(native) }
            else { window.makeFirstResponder(nil) }
            scrollToControl(control, in: window)
            let token = generation
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token,
                      self.focused?.object === control.object else { return }
                self.refreshRing()
            }
        }

        func activate(_ control: Control, in window: NSWindow) {
            cancelPendingEndScroll()
            hideRing()
            if control.label.contains("Finder") { resumeClicked = true }
            enterPage = (control.object as? KeyboardControlAnchor.View)?.region == "sidebar" || control.label.hasPrefix("Modify selected")
            if enterPage { focused = nil }
            DispatchQueue.main.async { [weak window] in
                guard let view = control.object as? NSView, view.window === window else { return }
                if let anchor = view as? KeyboardControlAnchor.View {
                    if anchor.enabled { anchor.action() }
                } else if let popup = view as? NSPopUpButton { popup.performClick(nil) }
                else if let button = view as? NSButton { button.performClick(nil) }
                else if let segmented = view as? NSSegmentedControl {
                    segmented.selectedSegment = (segmented.selectedSegment + 1) % max(1, segmented.segmentCount)
                    segmented.sendAction(segmented.action, to: segmented.target)
                }
                else { window?.makeFirstResponder(view) }
            }
        }

        private func scrollToControl(_ control: Control, in window: NSWindow) {
            guard let view = control.object as? NSView, view.window === window else { return }
            var scroll = view.enclosingScrollView
            while let current = scroll {
                if let document = current.documentView {
                    let local = document.convert(view.bounds, from: view)
                    document.scrollToVisible(local.insetBy(dx: -4, dy: -8))
                }
                scroll = current.superview?.enclosingScrollView
            }
        }
        private func scrollViews(_ view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        private func scroll(_ window: NSWindow, key: UInt16) -> Bool {
            cancelPendingEndScroll()
            guard let content = window.contentView,
                  let scroll = scrollViews(content).filter({ candidate in
                      guard candidate.documentView != nil else { return false }
                      guard handlesTransientWindow else { return true }
                      // An in-window panel shares the host's scroll views. Its
                      // background monitor is a sibling of the panel content,
                      // so contain viewports by geometry rather than ancestry.
                      guard let scope = observedView, scope.window === window,
                            !scope.isHiddenOrHasHiddenAncestor,
                            !candidate.isHiddenOrHasHiddenAncestor else { return false }
                      let bounds = content.convert(scope.bounds, from: scope)
                      let viewport = content.convert(candidate.bounds, from: candidate)
                      return bounds.insetBy(dx: -1, dy: -1).contains(viewport)
                  }).max(by: { $0.bounds.width < $1.bounds.width }),
                  let document = scroll.documentView else { return false }
            if key == 115 || key == 119 {
                func endAnchor(in view: NSView) -> KeyboardScrollEndAnchor.View? {
                    if let anchor = view as? KeyboardScrollEndAnchor.View,
                       !anchor.isHiddenOrHasHiddenAncestor, anchor.enclosingScrollView === scroll { return anchor }
                    for child in view.subviews { if let anchor = endAnchor(in: child) { return anchor } }
                    return nil
                }
                if let anchor = endAnchor(in: document),
                   let action = key == 115 ? anchor.homeAction : anchor.action {
                    action()
                    // A preceding Home/Show More can leave a pending lazy-layout
                    // correction. Reapply the dedicated endpoint during a bounded
                    // realization window; never force full-list layout.
                    settleSemanticEnd(in: window, scroll: scroll, anchor: anchor,
                                      responder: window.firstResponder, token: endScrollGeneration, toStart: key == 115)
                    refreshRing(); return true
                }
            }
            let clip = scroll.contentView
            let maximum = max(0, document.bounds.height - clip.bounds.height)
            let delta: CGFloat = key == 125 ? 44 : key == 126 ? -44 : key == 121 ? clip.bounds.height * 0.8 : -clip.bounds.height * 0.8
            let y = key == 115 ? 0 : key == 119 ? maximum : min(max(clip.bounds.minY + delta, 0), maximum)
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
            scroll.reflectScrolledClipView(clip)
            refreshRing()
            if key == 119 {
                // Lazy stacks refine their document height after the initial
                // jump. Follow that same document briefly without moving focus.
                settleEndScroll(in: window, scroll: scroll, document: document,
                                responder: window.firstResponder, token: endScrollGeneration,
                                deadline: ProcessInfo.processInfo.systemUptime + 0.25,
                                previousMaximum: maximum)
            }
            return true
        }
        private func settleSemanticEnd(in window: NSWindow, scroll: NSScrollView,
                                       anchor: KeyboardScrollEndAnchor.View, responder: NSResponder?,
                                       token: Int, toStart: Bool = false, remaining: Int = 12) {
            let work = DispatchWorkItem { [weak self, weak window, weak scroll, weak anchor, weak responder] in
                guard let self, self.endScrollGeneration == token else { return }
                self.pendingEndScroll = nil
                guard let window, let scroll, let anchor, window.isVisible,
                      self.observedView?.window === window, scroll.window === window,
                      anchor.enclosingScrollView === scroll, !anchor.isHiddenOrHasHiddenAncestor,
                      window.firstResponder === responder else { return }
                if toStart { anchor.homeAction?() } else { anchor.action?() }
                self.refreshRing()
                if remaining > 1 {
                    self.settleSemanticEnd(in: window, scroll: scroll, anchor: anchor,
                        responder: responder, token: token, toStart: toStart, remaining: remaining - 1)
                }
            }
            pendingEndScroll = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: work)
        }
        private func cancelPendingEndScroll() {
            endScrollGeneration &+= 1
            pendingEndScroll?.cancel()
            pendingEndScroll = nil
        }
        private func settleEndScroll(in window: NSWindow, scroll: NSScrollView, document: NSView,
                                     responder: NSResponder?, token: Int, deadline: TimeInterval,
                                     previousMaximum: CGFloat, pass: Int = 1,
                                     stablePasses: Int = 0, hasSeenGeometryChange: Bool = false) {
            let work = DispatchWorkItem { [weak self, weak window, weak scroll, weak document, weak responder] in
                guard let self, self.endScrollGeneration == token else { return }
                self.pendingEndScroll = nil
                guard let window, let scroll, let document,
                      ProcessInfo.processInfo.systemUptime <= deadline,
                      self.observedView?.window === window, window.isVisible,
                      scroll.window === window, scroll.documentView === document,
                      !scroll.isHiddenOrHasHiddenAncestor,
                      window.firstResponder === responder else { return }
                let clip = scroll.contentView
                let maximum = max(0, document.bounds.height - clip.bounds.height)
                let geometryChanged = abs(maximum - previousMaximum) > 0.5
                let wasAtEnd = abs(clip.bounds.minY - maximum) <= 0.5
                if !wasAtEnd {
                    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: maximum))
                    scroll.reflectScrolledClipView(clip)
                    self.refreshRing()
                }
                let stable = !geometryChanged && wasAtEnd ? stablePasses + 1 : 0
                let sawChange = hasSeenGeometryChange || geometryChanged
                // Keep the first realization window open even if its height
                // update arrives a few frames late. No layout or discovery is forced.
                guard pass < 12, !(sawChange && pass >= 3 && stable >= 2) else { return }
                self.settleEndScroll(in: window, scroll: scroll, document: document,
                                     responder: responder, token: token, deadline: deadline,
                                     previousMaximum: maximum, pass: pass + 1,
                                     stablePasses: stable, hasSeenGeometryChange: sawChange)
            }
            pendingEndScroll = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: work)
        }
        private func screenRect(_ frame: NSRect) -> NSRect {
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            return NSRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
        }
        private func hideRing() {
            let wasVisible = ringWanted
            ringWanted = false
            outline?.showsKeyboardFocus = false
            if wasVisible, let window = observedView?.window {
                NotificationCenter.default.post(name: .elephantoKeyboardFocusChanged, object: window)
            }
        }
        private func refreshRing() {
            guard ringWanted, let control = focused, let view = control.object as? NSView,
                  let window = observedView?.window, view.window === window,
                  !view.isHiddenOrHasHiddenAncestor else { outline?.showsKeyboardFocus = false; return }
            let marker = (view as? KeyboardOutlineView) ?? (control.outline as? KeyboardOutlineView)
            if outline !== marker { outline?.showsKeyboardFocus = false; outline = marker }
            // Only a native segment that accepted focus owns its ring. Keep
            // the custom fallback when native focus is refused or disabled.
            let nativeSegmentRing = (view as? NSSegmentedControl).map {
                window.firstResponder === $0 && $0.focusRingType != NSFocusRingType.none
            } ?? false
            outline?.showsKeyboardFocus = !nativeSegmentRing
                && view.visibleRect.insetBy(dx: -1, dy: -1).contains(view.bounds)
        }
        func stop() {
            cancelPendingEndScroll()
            Self.scopes.removeAll { $0.value == nil || $0.value === self }
            hideRing()
            generation += 1
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            outline?.showsKeyboardFocus = false
            outline = nil
        }
        deinit { stop() }
    }
}

enum ElephantoSectionBorder {
    static func color(for colorScheme: ColorScheme) -> Color {
        ElephantoCardBorder.color(for: colorScheme)
    }
}

/// Paint the reflection between an opaque base and its content so labels, keyboard
/// focus, swipe actions and previews keep their original rendering and hit areas.
struct ElephantoBalancedGlass: View {
    enum Surface { case header, band, row, control, icon, badge, native, panel, popover }
    let tint: Color
    let radius: CGFloat
    let surface: Surface
    var drawsOutline = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var enabled
    @Environment(\.elephantoLiquidGlass) private var glass

    private var strength: Double {
        switch surface {
        case .header, .band, .control, .icon, .native: 0.68 * glass.intensity
        case .row, .panel: 0.42 * glass.intensity
        case .badge, .popover: 0.30 * glass.intensity
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        let dark = scheme == .dark
        ZStack {
            if contrast == .increased {
                if surface != .band && drawsOutline {
                    shape.strokeBorder(Color.primary.opacity(0.6), lineWidth: 1)
                }
            } else if enabled && !reduceTransparency && glass != .normal && surface == .native {
                // Keep native text, focus and the center of the bezel clear.
                shape.inset(by: 1).fill(LinearGradient(stops: [
                    .init(color: .white.opacity(strength * (dark ? 0.34 : 0.72)), location: 0),
                    .init(color: .clear, location: dark ? 0.14 : 0.24),
                    .init(color: .clear, location: dark ? 0.86 : 0.76),
                    .init(color: tint.opacity(dark ? strength * 0.18 : glass.lightTint * 0.55), location: 1)
                ], startPoint: .top, endPoint: .bottom))
            } else if enabled && !reduceTransparency && glass != .normal
                        && (dark || (surface != .panel && surface != .popover)) {
                if dark {
                    shape.fill(LinearGradient(stops: [
                        .init(color: .white.opacity(strength * 0.22), location: 0),
                        .init(color: .clear, location: 0.39),
                        .init(color: tint.opacity(strength * 0.14), location: 0.86),
                        .init(color: .white.opacity(strength * 0.06), location: 1)
                    ], startPoint: .top, endPoint: .bottom))
                } else {
                    // One continuous highlight per surface. Headers sit behind
                    // controls, so give them a lighter wash than a button.
                    let depth = glass.lightTint * (surface == .band ? 0.40 : surface == .badge ? 0.60 : 1)
                    shape.fill(LinearGradient(stops: [
                        .init(color: .white.opacity(strength * 0.78), location: 0),
                        .init(color: tint.opacity(depth * 0.24), location: 0.44),
                        .init(color: tint.opacity(depth), location: 1)
                    ], startPoint: UnitPoint(x: 0.47, y: 0), endPoint: UnitPoint(x: 0.53, y: 1)))
                }
                // Overview header bands already have a card outline and a separate divider.
                if drawsOutline && surface != .badge && surface != .icon && surface != .band {
                    shape.inset(by: 0.8).strokeBorder(LinearGradient(colors: [
                        .white.opacity(dark ? 0.48 : 1), .white.opacity(0.06),
                        tint.opacity(0.24), .white.opacity(dark ? 0.26 : 0.92)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                        .opacity(strength)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Keep plain actions at their intrinsic size. Apply before a spacer or
    /// frame that reserves empty space outside the actual button.
    func elephantoPlainGlassButton(radius: CGFloat = 6) -> some View {
        buttonStyle(.plain).elephantoBalancedGlass(radius: radius, surface: .control)
    }

    func elephantoInputGlass(radius: CGFloat = 6) -> some View {
        overlay(ElephantoBalancedGlass(tint: .accentColor, radius: radius, surface: .native, drawsOutline: false)
            .elephantoHoverAdornment())
    }

    func elephantoNativeControlGlass(radius: CGFloat = 6) -> some View {
        overlay(ElephantoBalancedGlass(tint: .accentColor, radius: radius, surface: .native, drawsOutline: false))
    }

    /// Shared surfaces already have borders. A second rim can detach at rounded ends.
    func elephantoBalancedGlass(tint: Color = .accentColor, radius: CGFloat = 0,
                                surface: ElephantoBalancedGlass.Surface = .row) -> some View {
        background(ElephantoBalancedGlass(tint: tint, radius: radius, surface: surface, drawsOutline: false))
    }
}

/// The actual accent wash used by Search Retry. Existing buttons keep their
/// current bezel, density, foreground, focus rings and hit targets.
private struct ElephantoRetryGlassShade: View {
    let radius: CGFloat
    var reflects = false
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.elephantoLiquidGlass) private var glass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if enabled && !reduceTransparency && glass != .normal {
            let tint = accentTheme.fill(for: scheme)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tint.opacity((scheme == .dark ? 0.14 : 0.10) * glass.intensity))
                .overlay {
                    if reflects {
                        ElephantoBalancedGlass(tint: tint, radius: radius, surface: .native, drawsOutline: false)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// Opt in only for an explicit retry/recheck. Paint inside the existing
    /// bezel; do not replace its style or add another visual/A11y frame.
    func elephantoRetryControlGlass(when retry: Bool = true, radius: CGFloat = 6) -> some View {
        overlay {
            if retry {
                ElephantoRetryGlassShade(radius: max(0, radius - 1), reflects: true)
                    .padding(1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Standalone notices carry their meaning independently of the app accent.
enum ElephantoInlineNoticeSeverity {
    case caution
    case failure

    var tint: Color { self == .caution ? .orange : .red }
    var icon: String { self == .caution ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill" }

    func ink(for scheme: ColorScheme) -> Color {
        switch (self, scheme == .dark) {
        case (.caution, true): return Color(red: 1, green: 0.79, blue: 0.39)
        case (.caution, false): return Color(red: 0.46, green: 0.25, blue: 0.05)
        case (.failure, true): return Color(red: 1, green: 0.65, blue: 0.65)
        case (.failure, false): return Color(red: 0.55, green: 0.13, blue: 0.17)
        }
    }

    func fill(for scheme: ColorScheme, solid: Bool) -> Color {
        if !solid { return tint.opacity(scheme == .dark ? 0.12 : 0.11) }
        switch (self, scheme == .dark) {
        case (.caution, true): return Color(red: 0.22, green: 0.17, blue: 0.10)
        case (.caution, false): return Color(red: 1, green: 0.95, blue: 0.88)
        case (.failure, true): return Color(red: 0.25, green: 0.13, blue: 0.16)
        case (.failure, false): return Color(red: 1, green: 0.92, blue: 0.93)
        }
    }
}

private struct ElephantoInlineNoticeDecoration: ViewModifier {
    let severity: ElephantoInlineNoticeSeverity
    let radius: CGFloat
    let horizontalPaintOutset: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return content.background {
            ZStack {
                shape.fill(severity.fill(for: scheme, solid: reduceTransparency || contrast == .increased))
                ElephantoBalancedGlass(tint: severity.tint, radius: radius, surface: .band, drawsOutline: false)
                shape.strokeBorder(contrast == .increased ? severity.ink(for: scheme)
                    : severity.tint.opacity(scheme == .dark ? 0.38 : 0.32), lineWidth: 1)
            }
            // In fixed validation lanes borrow horizontal paint only; do not
            // alter content size, hit targets, clipping or VoiceOver order.
            .padding(.horizontal, -horizontalPaintOutset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

extension View {
    func elephantoInlineNoticeSurface(_ severity: ElephantoInlineNoticeSeverity,
                                     radius: CGFloat = 9, horizontalPaintOutset: CGFloat = 0) -> some View {
        modifier(ElephantoInlineNoticeDecoration(severity: severity, radius: radius,
                                               horizontalPaintOutset: horizontalPaintOutset))
    }
}

/// A wrapping in-flow notice without a focus stop or reason-specific controls.
struct ElephantoInlineNoticeMessage: View {
    let message: String
    let severity: ElephantoInlineNoticeSeverity
    var font: Font = .callout
    var usesSeverityInk = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: severity.icon)
                .foregroundStyle(severity.ink(for: scheme))
                .accessibilityHidden(true)
            Text(message)
                .foregroundStyle(usesSeverityInk ? severity.ink(for: scheme) : ElephantoSecondaryText.color(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(font)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .elephantoInlineNoticeSurface(severity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message)
    }
}

/// Decorative header band; the owning panel supplies its rounded clipping.
private struct ElephantoSectionHeaderSurface: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        LinearGradient(colors: colorScheme == .dark ? [
            Color(red: 43 / 255, green: 57 / 255, blue: 78 / 255),
            Color(red: 36 / 255, green: 49 / 255, blue: 70 / 255)
        ] : [
            Color(red: 237 / 255, green: 243 / 255, blue: 250 / 255),
            Color(red: 245 / 255, green: 248 / 255, blue: 252 / 255)
        ], startPoint: .leading, endPoint: .trailing)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Paint only: inset headers may extend the band to their panel's edges.
    func elephantoSectionHeaderBackground(insets: EdgeInsets = EdgeInsets(), tint: Color = .accentColor) -> some View {
        background {
            ElephantoSectionHeaderSurface()
                .overlay(ElephantoBalancedGlass(tint: tint, radius: 0, surface: .band))
                .padding(EdgeInsets(top: -insets.top, leading: -insets.leading,
                                   bottom: -insets.bottom, trailing: -insets.trailing))
        }
    }
}

/// Neutral lines inside panels use the same palette as their outer borders.
struct ElephantoSectionDivider: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if colorScheme == .dark {
            Divider()
        } else {
            Divider()
                .overlay(ElephantoSectionBorder.color(for: colorScheme))
        }
    }
}

private struct ElephantoDashboardDarkPanelsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Selected pages opt into the dashboard surface in dark mode only.
    var elephantoDashboardDarkPanels: Bool {
        get { self[ElephantoDashboardDarkPanelsKey.self] }
        set { self[ElephantoDashboardDarkPanelsKey.self] = newValue }
    }
}

/// The same opaque surface and restrained gradient used by dashboard plan cards.
struct ElephantoDashboardDarkPanelSurface: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(DashboardPalette(colorScheme: .dark).cardSurface)
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LinearGradient(colors: [
                        Color(red: 0.49, green: 0.66, blue: 1).opacity(0.08),
                        Color(red: 0.49, green: 0.66, blue: 1).opacity(0.025)
                    ], startPoint: .leading, endPoint: .trailing))
            }
    }
}

private struct RemindersPanelSurface: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.elephantoDashboardDarkPanels) private var dashboardDarkPanels
    let fill: Color

    var body: some View {
        Group {
            if colorScheme == .dark && dashboardDarkPanels {
                ElephantoDashboardDarkPanelSurface()
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(colorScheme == .dark
                          ? Color(red: 0.09, green: 0.14, blue: 0.20)
                          : .white)
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(fill)
                    }
            }
        }
        .shadow(color: colorScheme == .dark
                ? .black.opacity(0.08)
                : .black.opacity(0.035), radius: 3, y: 1)
    }
}

private struct ElephantoAccentControlSurface: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.elephantoAccentTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background {
            if theme == .lime && scheme == .light {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(theme.subtleSurface(for: scheme))
            }
        }
    }
}

extension View {
    /// Shared neutral outline for interactive controls across every page.
    func consistentControlBorder(cornerRadius: CGFloat = 7) -> some View {
        modifier(ElephantoAccentControlSurface(cornerRadius: cornerRadius)).overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.28), lineWidth: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .elephantoClickableShape(cornerRadius: cornerRadius)
    }

    /// Active interface card style: adaptive fill, one-pixel separator, rounded corners.
    func remindersPanel(fill: Color, border: Color) -> some View {
        clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .elephantoBalancedGlass(radius: 14, surface: .panel)
            .background {
                RemindersPanelSurface(fill: fill)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(border, lineWidth: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    /// Shows app-owned help promptly instead of waiting for macOS's longer native tooltip delay.
    func quickHelp(_ text: String, delay: TimeInterval = QuickHelpTrackingNSView.presentationDelay,
                   style: QuickHelpVisualStyle = .standard, followsPointer: Bool = false) -> some View {
        modifier(QuickHelpModifier(text: text, delay: delay, style: style, followsPointer: followsPointer))
    }

    func measuredBarHelp(_ text: String, segment: MeasuredBarCallout, active: Bool) -> some View {
        modifier(MeasuredBarHelpModifier(text: text, segment: segment, active: active))
    }

    /// Share the compact action layout across SwiftUI alerts and confirmations.
    func elephantoAlert(
        _ title: @autoclosure @escaping () -> String,
        isPresented: Binding<Bool>,
        detail: @autoclosure @escaping () -> String,
        primaryButtonTitle: @autoclosure @escaping () -> String = "OK",
        secondaryButtonTitle: String? = nil,
        destructive: Bool = false,
        defaultPrimary: Bool = true,
        success: Bool = false,
        badge: ElephantoAlertBadge? = nil,
        applicationIcon: NSImage? = nil,
        owningWindowAnchor: ElephantoAlertWindowAnchor? = nil,
        onPrimary: @escaping () -> Void = {},
        onSecondary: @escaping () -> Void = {}
    ) -> some View {
        modifier(ElephantoAlertModifier(title: title, isPresented: isPresented, detail: detail,
            primaryButtonTitle: primaryButtonTitle, secondaryButtonTitle: secondaryButtonTitle,
            destructive: destructive, defaultPrimary: defaultPrimary, success: success, badge: badge, applicationIcon: applicationIcon, owningWindowAnchor: owningWindowAnchor,
            onPrimary: onPrimary, onSecondary: onSecondary))
    }
}

final class ElephantoAlertWindowAnchor: ObservableObject {
    weak var window: NSWindow?
}

struct ElephantoAlertWindowReader: NSViewRepresentable {
    let anchor: ElephantoAlertWindowAnchor
    final class Reader: NSView {
        weak var anchor: ElephantoAlertWindowAnchor?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); anchor?.window = window }
    }
    func makeNSView(context: Context) -> Reader { let view = Reader(); view.anchor = anchor; return view }
    func updateNSView(_ view: Reader, context: Context) { view.anchor = anchor; anchor.window = view.window }
}

/// Shared inline alert surface: no system material tint in Light appearance.
struct ElephantoInlineAlertSurface: View {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        Group {
            if scheme == .light {
                shape.fill(Color.white)
            } else {
                shape.fill(.regularMaterial)
                    .background(Color(red: 24 / 255, green: 27 / 255, blue: 33 / 255).opacity(0.85), in: shape)
            }
        }
        .overlay(ElephantoBalancedGlass(tint: .accentColor, radius: cornerRadius, surface: .popover, drawsOutline: false))
    }
}

private struct ElephantoAlertModifier: ViewModifier {
    let title: () -> String
    @Binding var isPresented: Bool
    let detail: () -> String
    let primaryButtonTitle: () -> String
    let secondaryButtonTitle: String?
    let destructive: Bool
    let defaultPrimary: Bool
    let success: Bool
    let badge: ElephantoAlertBadge?
    let applicationIcon: NSImage?
    let owningWindowAnchor: ElephantoAlertWindowAnchor?
    let onPrimary: () -> Void
    let onSecondary: () -> Void

    func body(content: Content) -> some View {
        content.onAppear { presentIfNeeded() }
            .onChange(of: isPresented) { presented in
                if presented { presentIfNeeded() }
            }
    }

    private func presentIfNeeded() {
        guard isPresented else { return }
        // Read state-dependent copy when the dialog actually opens. The onChange
        // callback may still hold the view from before its presentation state changed.
        DispatchQueue.main.async {
            guard isPresented else { return }
            let accepted = UpdateActionDialog.present(
                title: title(), detail: detail(), primaryButtonTitle: primaryButtonTitle(),
                secondaryButtonTitle: secondaryButtonTitle, destructive: destructive,
                details: badge.map { .init(badge: $0) } ?? (success && !destructive ? .success : nil), defaultPrimary: defaultPrimary,
                icon: applicationIcon ?? NSApp.applicationIconImage, owningWindow: owningWindowAnchor?.window)
            if accepted { onPrimary() } else { onSecondary() }
            isPresented = false
        }
    }
}

enum QuickHelpVisualStyle: Equatable {
    case standard
    case sidebar(RemindersSidebarItem)
    case sidebarNeutral
}

/// The same header, detail row and arrow as Data copied, anchored above a
/// horizontal segment. The tip follows the segment center, never the pointer.
struct MeasuredBarCallout: View, Equatable {
    let label: String
    let size: String
    let share: String
    let color: Color
    var segmentFrame: CGRect? = nil
    var pointer: CGFloat = 115
    var dark = false

    /// Only split shares emitted by StorageWorkspaceShare. Keep one text run
    /// for the value and qualifier, and one for the adjacent percent sign.
    static func darkPercentage(_ share: String) -> AttributedString? {
        guard share.hasSuffix("%") else { return nil }
        let number = String(share.dropLast())
        if number != "<1" {
            guard let value = Int(number), (0...100).contains(value), String(value) == number else { return nil }
        }
        var result = AttributedString(number)
        result.foregroundColor = Color.white
        var suffix = AttributedString("%")
        suffix.foregroundColor = Color(red: 0.35, green: 0.90, blue: 1)
        result.append(suffix)
        return result
    }

    var body: some View {
        let panel = dark ? Color(red: 0.065, green: 0.08, blue: 0.12) : .white
        let secondary = dark ? Color(white: 0.69) : ElephantoSecondaryText.color(for: .light)
        let edge = dark ? Color.clear : secondary.opacity(0.18)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if dark, let percentage = Self.darkPercentage(share) {
                    Text(percentage).font(.system(size: 11, weight: .semibold))
                        .accessibilityLabel(Text(share))
                } else {
                    Text(share).font(.system(size: 11)).foregroundStyle(secondary)
                }
                Spacer(minLength: 0)
                Text(size).font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(dark ? Color.white.opacity(0.035) : secondary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(label).font(.system(size: 11.5, weight: .medium)).lineLimit(2).truncationMode(.middle)
            }
        }
        .foregroundStyle(dark ? Color.white : Color.primary)
        .padding(12).frame(width: 230)
        .background(panel, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(edge))
        .overlay(alignment: .bottomLeading) {
            CopiedDataCalloutPointer().fill(panel)
                .overlay { CopiedDataCalloutPointer(closesPath: false).stroke(edge, lineWidth: 1) }
                .rotationEffect(.degrees(180)).frame(width: 14, height: 8)
                .offset(x: pointer - 7, y: 8)
        }
        .padding(.bottom, 8)
        .fixedSize(horizontal: true, vertical: true)
        .environment(\.colorScheme, dark ? .dark : .light)
    }
}

/// Position tips without covering the pointer, including displays with negative coordinates.
enum QuickHelpLayout {
    /// Profile controls prefer centered help above their own bounds. If there
    /// is no room above, try below; never fall back beside or over the owner.
    static func profileOrigin(size: NSSize, controlFrame: NSRect, visibleFrame: NSRect) -> NSPoint? {
        let safe = visibleFrame.insetBy(dx: 6, dy: 6)
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite,
              safe.width >= size.width, safe.height >= size.height else { return nil }
        let x = min(max(controlFrame.midX - size.width / 2, safe.minX), safe.maxX - size.width)
        let candidates = [NSPoint(x: x, y: controlFrame.maxY + 8),
                          NSPoint(x: x, y: controlFrame.minY - size.height - 8)]
        return candidates.first { origin in
            let frame = NSRect(origin: origin, size: size)
            return safe.contains(frame) && !frame.intersects(controlFrame)
        }
    }
    static func origin(size: NSSize, pointer: NSPoint, visibleFrame: NSRect,
                       controlFrame: NSRect? = nil, followsPointer: Bool = false) -> NSPoint {
        var origin = NSPoint(x: pointer.x + 12, y: pointer.y - size.height - 16)
        if !followsPointer, let controlFrame {
            origin = NSPoint(x: controlFrame.maxX + 8, y: controlFrame.midY - size.height / 2)
        } else if origin.y < visibleFrame.minY + 6 {
            origin.y = pointer.y + 18
        }
        guard visibleFrame.width > 0, visibleFrame.height > 0 else { return origin }
        if followsPointer, origin.x + size.width > visibleFrame.maxX - 6 {
            origin.x = pointer.x - size.width - 12
        }
        origin.x = min(max(origin.x, visibleFrame.minX + 6), max(visibleFrame.minX + 6, visibleFrame.maxX - size.width - 6))
        origin.y = min(max(origin.y, visibleFrame.minY + 6), max(visibleFrame.minY + 6, visibleFrame.maxY - size.height - 6))
        return origin
    }
}

private struct ElephantoQuickHelpEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// A retained underlying page may be disabled by an in-window modal.
    /// Native NSTrackingAreas otherwise continue observing its old hover rects.
    var elephantoQuickHelpEnabled: Bool {
        get { self[ElephantoQuickHelpEnabledKey.self] }
        set { self[ElephantoQuickHelpEnabledKey.self] = newValue }
    }
}

/// Expand paint behind the clipped strip. The original buttons, labels,
/// keyboard outlines and help anchors retain their exact measured widths.
struct MeasuredBarZoomKey: PreferenceKey {
    struct Source {
        let anchor: Anchor<CGRect>
        let localFrame: CGRect?
        let color: Color
    }
    static var defaultValue: Source? { nil }
    static func reduce(value: inout Source?, nextValue: () -> Source?) {
        if let next = nextValue() { value = next }
    }
}

struct MeasuredBarZoomModifier: ViewModifier {
    let scope: AnyHashable
    @State private var hoverSession = MeasuredBarHoverSession()
    private var motion = ElephantoMotion()
    static let nativeHighlightOpacity: CGFloat = 0.16
    static let segmentBrightness = 0.08

    static func expanded(_ frame: CGRect, width: CGFloat) -> CGRect {
        // Width encodes the measured share. Lift from the same baseline as
        // Data copied without painting over a separator or another target.
        let left = max(0, frame.minX)
        let right = min(width, frame.maxX)
        let height = frame.height * 1.12
        return CGRect(x: left, y: frame.maxY - height, width: max(0, right - left), height: height)
    }

    private struct Lift: View {
        let frame: CGRect
        let width: CGFloat
        let color: Color
        let native: Bool

        var body: some View {
            let paint = MeasuredBarZoomModifier.expanded(frame, width: width)
            let shape = RoundedRectangle(cornerRadius: 3)
            shape.fill(color)
                .overlay {
                    if native { shape.fill(Color.white.opacity(MeasuredBarZoomModifier.nativeHighlightOpacity)) }
                }
                .brightness(native ? 0 : MeasuredBarZoomModifier.segmentBrightness)
                .frame(width: paint.width, height: paint.height)
                .offset(x: paint.minX)
                .frame(width: width, height: paint.height, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .offset(y: paint.minY)
        }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.measuredBarHoverSession, hoverSession)
            .onHover { if !$0 { hoverSession.reset() } }
            .onChange(of: scope) { _ in hoverSession.reset() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                hoverSession.reset()
            }
            .onDisappear { hoverSession.reset() }
            .backgroundPreferenceValue(MeasuredBarZoomKey.self) { source in
            if motion.enabled, let source {
                GeometryReader { proxy in
                    let anchor = proxy[source.anchor]
                    let frame = source.localFrame?.offsetBy(dx: anchor.minX, dy: anchor.minY) ?? anchor
                    if !frame.isEmpty {
                        // Track the pointer without interpolating across unrelated colors.
                        Lift(frame: frame, width: proxy.size.width, color: source.color,
                             native: source.localFrame != nil)
                            .transaction { $0.animation = nil }
                    }
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

/// Filter brief crossings once per visit to the measured bar.
enum MeasuredBarHoverTiming {
    static let firstTooltipMilliseconds = 300
    static let calloutDelay = TimeInterval(firstTooltipMilliseconds) / 1_000
}

/// Each new color owns its own pending work, but inherits the bar's original
/// deadline so a sweep over narrow segments can't keep deferring the callout.
final class MeasuredBarHoverSession {
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var enteredAt: TimeInterval?
    private(set) var hasShown = false
    func begin() {
        if enteredAt == nil { enteredAt = uptime() }
    }
    func remainingDelay(_ delay: TimeInterval) -> TimeInterval {
        if hasShown { return 0 }
        guard let enteredAt else { return delay }
        return max(0, delay - max(0, uptime() - enteredAt))
    }
    func markShown() { hasShown = true }
    func reset() {
        enteredAt = nil
        hasShown = false
    }
}

private struct MeasuredBarHoverSessionKey: EnvironmentKey {
    static let defaultValue: MeasuredBarHoverSession? = nil
}

extension EnvironmentValues {
    var measuredBarHoverSession: MeasuredBarHoverSession? {
        get { self[MeasuredBarHoverSessionKey.self] }
        set { self[MeasuredBarHoverSessionKey.self] = newValue }
    }
}

private struct MeasuredBarHelpModifier: ViewModifier {
    @Environment(\.elephantoQuickHelpEnabled) private var helpEnabled
    @Environment(\.measuredBarHoverSession) private var hoverSession
    @Environment(\.isEnabled) private var enabled
    let text: String
    let segment: MeasuredBarCallout
    let active: Bool
    @State private var isHovered = false

    func body(content: Content) -> some View {
        let available = helpEnabled && active && enabled
        let highlighted = available && isHovered
        return content
            .brightness(highlighted ? MeasuredBarZoomModifier.segmentBrightness : 0)
            .anchorPreference(key: MeasuredBarZoomKey.self, value: .bounds) { anchor in
                highlighted ? .init(anchor: anchor, localFrame: nil, color: segment.color) : nil
            }
            .animation(nil, value: highlighted)
            .background {
                if available && !text.isEmpty {
                    QuickHelpTrackingView(text: text, delay: MeasuredBarHoverTiming.calloutDelay, style: .standard,
                                          isHovered: isHovered, followsPointer: false, segment: segment, measuredBarSession: hoverSession)
                }
            }
            .onHover { inside in
                if available && inside && !isHovered { StorageMapDialSound.play() }
                isHovered = available && inside
            }
            .onChange(of: available) { enabled in
                if !enabled { isHovered = false }
            }
            .accessibilityHint(Text(text))
    }
}

private struct QuickHelpModifier: ViewModifier {
    @Environment(\.elephantoQuickHelpEnabled) private var helpEnabled
    let text: String
    let delay: TimeInterval
    let style: QuickHelpVisualStyle
    let followsPointer: Bool
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background {
                if helpEnabled && !text.isEmpty {
                    QuickHelpTrackingView(text: text, delay: delay, style: style,
                                          isHovered: isHovered, followsPointer: followsPointer)
                }
            }
            .onHover { isHovered = helpEnabled && $0 }
            .onChange(of: helpEnabled) { enabled in
                if !enabled { isHovered = false }
            }
            .accessibilityHint(Text(text))
    }
}

private struct QuickHelpTrackingView: NSViewRepresentable {
    let text: String
    let delay: TimeInterval
    let style: QuickHelpVisualStyle
    let isHovered: Bool
    let followsPointer: Bool
    var segment: MeasuredBarCallout? = nil
    var measuredBarSession: MeasuredBarHoverSession? = nil

    func makeNSView(context: Context) -> QuickHelpTrackingNSView {
        QuickHelpTrackingNSView(text: text, delay: delay, style: style, followsPointer: followsPointer)
    }

    func updateNSView(_ nsView: QuickHelpTrackingNSView, context: Context) {
        nsView.measuredBarSession = measuredBarSession
        nsView.segment = segment
        nsView.helpText = text
        nsView.delay = delay
        nsView.style = style
        nsView.followsPointer = followsPointer
        nsView.setHovered(isHovered)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: QuickHelpTrackingNSView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: max(1, width), height: max(1, height))
    }

    static func dismantleNSView(_ nsView: QuickHelpTrackingNSView, coordinator: ()) {
        nsView.dismissHelp()
    }
}

final class QuickHelpTrackingNSView: NSView {
    static let presentationDelay: TimeInterval = 0.80
    var measuredBarSession: MeasuredBarHoverSession?
    var routedByMeasuredBar = false
    private var updatingMeasurement = false
    // The native host resolves both painted segments and unpainted separators.
    var matchesMeasuredTarget: ((NSPoint) -> Bool)?
    var reconcileMeasuredPointer: (() -> Void)?
    var segment: MeasuredBarCallout? {
        didSet { if !updatingMeasurement && oldValue != segment { restartHoveredHelp() } }
    }
    var segmentOnScreen: NSRect? {
        guard let segment, let window else { return nil }
        return window.convertToScreen(convert(segment.segmentFrame ?? bounds, to: nil))
    }

    var delay: TimeInterval {
        didSet { if delay != oldValue { restartHoveredHelp() } }
    }
    var style: QuickHelpVisualStyle {
        didSet { if style != oldValue { restartHoveredHelp() } }
    }
    var followsPointer: Bool {
        didSet {
            if followsPointer { window?.acceptsMouseMovedEvents = true }
            if followsPointer != oldValue { restartHoveredHelp() }
        }
    }
    // Native unit tests inject desktop state; real controls use the system pointer, activation, and visibility.
    var pointerLocationProvider: () -> NSPoint
    var applicationIsActiveProvider: () -> Bool
    var windowIsVisibleProvider: (NSWindow) -> Bool
    private var measuredPointerSample: NSPoint?
    private var measuredKeyboardTargetIsCurrent: (() -> Bool)?
    var isMeasuredKeyboardHelp: Bool { measuredKeyboardTargetIsCurrent != nil }
    var helpTargetIsCurrent: Bool {
        guard let focus = measuredKeyboardTargetIsCurrent else { return pointerIsInside }
        guard let window, applicationIsActiveProvider(), windowIsVisibleProvider(window),
              !isHiddenOrHasHiddenAncestor else { return false }
        return focus()
    }

    var pointerLocation: NSPoint { measuredPointerSample ?? pointerLocationProvider() }

    var helpText: String {
        didSet {
            guard !updatingMeasurement, helpText != oldValue else { return }
            dismissHelp()
            if isHovered {
                isHovered = false
                setHovered(true)
            }
        }
    }

    private var hoverArea: NSTrackingArea?
    private var pendingPresentation: DispatchWorkItem?
    private var isHovered = false
    var hasPendingPresentation: Bool { pendingPresentation != nil }
    var effectivePresentationDelay: TimeInterval { measuredBarSession?.remainingDelay(delay) ?? delay }

    init(text: String, delay: TimeInterval = QuickHelpTrackingNSView.presentationDelay,
         style: QuickHelpVisualStyle = .standard, followsPointer: Bool = false,
         pointerLocationProvider: @escaping () -> NSPoint = { NSEvent.mouseLocation },
         applicationIsActiveProvider: @escaping () -> Bool = { NSApp.isActive },
         windowIsVisibleProvider: @escaping (NSWindow) -> Bool = { $0.occlusionState.contains(.visible) }) {
        helpText = text
        self.delay = delay
        self.style = style
        self.followsPointer = followsPointer
        self.pointerLocationProvider = pointerLocationProvider
        self.applicationIsActiveProvider = applicationIsActiveProvider
        self.windowIsVisibleProvider = windowIsVisibleProvider
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea {
            removeTrackingArea(hoverArea)
            self.hoverArea = nil
        }
        // The native strip already owns tracking for all of its colors.
        guard !routedByMeasuredBar else { return }
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .activeAlways]
        let target = followsPointer ? bounds.intersection(visibleRect) : .zero
        if followsPointer {
            guard !target.isEmpty else { return }
        } else { options.insert(.inVisibleRect) }
        let area = NSTrackingArea(rect: target, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func mouseEntered(with event: NSEvent) {
        setHovered(true)
    }

    override func mouseMoved(with event: NSEvent) {
        guard pointerIsInside else { setHovered(false); return }
        setHovered(true)
        QuickHelpPresenter.shared.pointerMoved(from: self)
    }

    func resumeHelpAfterRowSwipe() {
        guard style == .standard, isHovered, pointerIsInside else { return }
        restartHoveredHelp()
    }

    private func restartHoveredHelp() {
        dismissHelp()
        guard isHovered else { return }
        isHovered = false
        setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false)
    }

    func setHovered(_ hovered: Bool) {
        if hovered && followsPointer && !pointerIsInside { return }
        guard isHovered != hovered else { return }
        isHovered = hovered
        guard hovered else {
            dismissHelp()
            return
        }
        cancelPendingHelp()
        guard QuickHelpPresenter.shared.prepare(for: self) else { return }
        measuredBarSession?.begin()
        let wait = effectivePresentationDelay
        if wait <= 0 {
            presentHelp()
            return
        }
        let workItem = DispatchWorkItem { [weak self] in
            self?.presentHelp()
        }
        pendingPresentation = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: workItem)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if followsPointer { window?.acceptsMouseMovedEvents = true }
        if window == nil {
            isHovered = false
            dismissHelp()
        }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil {
            isHovered = false
            dismissHelp()
        }
    }

    deinit {
        dismissHelp()
    }

    func dismissHelp() {
        cancelPendingHelp()
        QuickHelpPresenter.shared.cancelPending(ifOwnedBy: self)
        QuickHelpPresenter.shared.dismiss(ifOwnedBy: self)
    }

    func showMeasuredKeyboardHelp(_ value: MeasuredBarCallout?, text: String,
                                  targetIsCurrent: @escaping () -> Bool) {
        dismissHelp()
        isHovered = false
        updatingMeasurement = true
        segment = value
        helpText = text
        updatingMeasurement = false
        measuredKeyboardTargetIsCurrent = targetIsCurrent
        guard !text.isEmpty, helpTargetIsCurrent,
              QuickHelpPresenter.shared.prepare(for: self) else { return }
        let workItem = DispatchWorkItem { [weak self] in self?.presentHelp() }
        pendingPresentation = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    func endMeasuredKeyboardHelp() {
        guard isMeasuredKeyboardHelp else { return }
        measuredKeyboardTargetIsCurrent = nil
        dismissHelp()
    }

    func updateMeasuredHover(_ value: MeasuredBarCallout?, text: String, changedTarget: Bool, pointerOnScreen: NSPoint) {
        endMeasuredKeyboardHelp()
        guard changedTarget || value != segment || text != helpText || !isHovered else { return }
        // A moving pointer can cross several narrow colors during a single
        // refresh. Validate and place this transfer at the host's original hit.
        // Delayed presentation and the next event must read the live pointer.
        let previousSample = measuredPointerSample
        measuredPointerSample = pointerOnScreen
        defer { measuredPointerSample = previousSample }
        updatingMeasurement = true
        segment = value
        helpText = text
        updatingMeasurement = false
        if value != nil, QuickHelpPresenter.shared.refreshMeasurement(from: self) {
            isHovered = true
            return
        }
        setHovered(false)
        setHovered(true)
    }

    func refreshMeasuredPanel(_ panel: NSPanel, placement: (NSSize) -> NSPoint?) -> Bool {
        guard routedByMeasuredBar, pointerIsInside, let anchor = segmentOnScreen,
              let host = panel.contentView as? NSHostingView<MeasuredBarCallout>,
              var updated = segment else { return false }
        updated.dark = window?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        host.rootView = updated
        let size = host.fittingSize
        guard let origin = placement(size) else { return false }
        updated.pointer = min(max(anchor.midX - origin.x, 12), size.width - 12)
        host.rootView = updated
        panel.setFrame(NSRect(origin: origin, size: size), display: true, animate: false)
        return true
    }

    func cancelPendingHelp() {
        pendingPresentation?.cancel()
        pendingPresentation = nil
    }

    private func presentHelp() {
        pendingPresentation = nil
        guard helpTargetIsCurrent, !helpText.isEmpty else {
            if routedByMeasuredBar { isHovered = false }
            return
        }
        QuickHelpPresenter.shared.present(helpText, from: self)
    }

    private var pointerInBounds: NSPoint? {
        guard applicationIsActiveProvider(),
              let window,
              !isHiddenOrHasHiddenAncestor,
              windowIsVisibleProvider(window) else { return nil }
        let windowPoint = window.convertPoint(fromScreen: pointerLocation)
        let point = convert(windowPoint, from: nil)
        return bounds.contains(point) ? point : nil
    }

    var pointerIsInsideBar: Bool { routedByMeasuredBar && pointerInBounds != nil }

    var pointerIsInside: Bool {
        guard let point = pointerInBounds else { return false }
        // A delayed presentation must still belong to the current target.
        // The painted frame remains the anchor, not the hover boundary.
        if routedByMeasuredBar, let matchesMeasuredTarget { return matchesMeasuredTarget(point) }
        return segment?.segmentFrame?.contains(point) ?? true
    }
}

/// Owns the one visible help window so obsolete tooltips cannot accumulate.
@MainActor
private final class QuickHelpPresenter: NSObject {
    static let shared = QuickHelpPresenter()

    private weak var owner: QuickHelpTrackingNSView?
    private weak var pendingOwner: QuickHelpTrackingNSView?
    private var helpPanel: NSPanel?
    private var interactionMonitor: Any?
    private var localEventMonitor: Any?
    private var globalEventMonitor: Any?
    private var pointerCheckTimer: Timer?
    private var presentationMouseLocation: NSPoint?
    private var menuTrackingDepth = 0
    private final class SwipeSource {
        weak var source: NSView?
        weak var window: NSWindow?
        init(_ source: NSView, window: NSWindow) { self.source = source; self.window = window }
    }
    private final class DeferredSwipeHelp {
        weak var owner: QuickHelpTrackingNSView?
        init(_ owner: QuickHelpTrackingNSView) { self.owner = owner }
    }
    private var rowSwipeSources: [ObjectIdentifier: SwipeSource] = [:]
    private var deferredSwipeHelp: [DeferredSwipeHelp] = []

    private func rowSwipeSuppressesHelp(in window: NSWindow?) -> Bool {
        rowSwipeSources = rowSwipeSources.filter { $0.value.source != nil && $0.value.window != nil }
        guard let window else { return false }
        return rowSwipeSources.values.contains { $0.window === window }
    }
    private func deferHelpForRowSwipe(_ view: QuickHelpTrackingNSView) {
        guard view.style == .standard else { return }
        deferredSwipeHelp.removeAll { $0.owner == nil || $0.owner === view }
        deferredSwipeHelp.append(DeferredSwipeHelp(view))
        view.cancelPendingHelp()
    }
    /// Ephemeral, per-native-row ownership; never changes tooltip preferences.
    func setRowSwipeSuppressed(by source: NSView, in window: NSWindow?, active: Bool) {
        let key = ObjectIdentifier(source)
        let previousWindow = rowSwipeSources[key]?.window
        if active, let window {
            rowSwipeSources[key] = SwipeSource(source, window: window)
            if let pendingOwner, pendingOwner.style == .standard, pendingOwner.window === window {
                deferHelpForRowSwipe(pendingOwner); self.pendingOwner = nil
            }
            if let owner, owner.style == .standard, owner.window === window { deferHelpForRowSwipe(owner); dismiss() }
        } else { rowSwipeSources.removeValue(forKey: key) }
        if let previousWindow, !rowSwipeSuppressesHelp(in: previousWindow) {
            let resume = deferredSwipeHelp.compactMap(\.owner).filter { $0.window === previousWindow }
            deferredSwipeHelp.removeAll { $0.owner == nil || $0.owner?.window === previousWindow }
            for view in resume {
                DispatchQueue.main.async { [weak view] in view?.resumeHelpAfterRowSwipe() }
            }
        }
    }

    override private init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(dismissForContextChange),
                           name: .elephantoDismissQuickHelp, object: nil)
        center.addObserver(self, selector: #selector(dismissForContextChange),
                           name: NSApplication.didResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(dismissForContextChange),
                           name: NSWindow.didResignKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(dismissForContextChange),
                           name: NSWindow.didMiniaturizeNotification, object: nil)
        center.addObserver(self, selector: #selector(dismissForContextChange),
                           name: NSWindow.didResizeNotification, object: nil)
        center.addObserver(self, selector: #selector(dismissForContextChange),
                           name: NSWindow.didMoveNotification, object: nil)
        center.addObserver(self, selector: #selector(menuDidBeginTracking),
                           name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(menuDidEndTracking),
                           name: NSMenu.didEndTrackingNotification, object: nil)
        interactionMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown,
                       .scrollWheel, .keyDown]
        ) { [weak self] event in
            self?.cancelPendingAndDismiss()
            return event
        }
    }

    func prepare(for newOwner: QuickHelpTrackingNSView) -> Bool {
        guard newOwner.style != .standard || !rowSwipeSuppressesHelp(in: newOwner.window) else { deferHelpForRowSwipe(newOwner); return false }
        pendingOwner?.cancelPendingHelp()
        pendingOwner = nil
        dismiss()
        guard menuTrackingDepth == 0 else { return false }
        pendingOwner = newOwner
        return true
    }

    func present(_ text: String, from newOwner: QuickHelpTrackingNSView) {
        guard newOwner.style != .standard || !rowSwipeSuppressesHelp(in: newOwner.window) else { deferHelpForRowSwipe(newOwner); return }
        guard menuTrackingDepth == 0, pendingOwner === newOwner else { return }
        pendingOwner = nil
        dismiss()
        guard newOwner.helpTargetIsCurrent else { return }

        let content: NSView
        if var segment = newOwner.segment {
            segment.dark = newOwner.window?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let host = NSHostingView(rootView: segment)
            host.setFrameSize(host.fittingSize)
            guard let anchor = newOwner.segmentOnScreen, let origin = origin(for: newOwner, size: host.frame.size) else { return }
            segment.pointer = min(max(anchor.midX - origin.x, 12), host.frame.width - 12)
            host.rootView = segment
            content = host
        } else {
            content = QuickHelpContentView(text: text, style: newOwner.style,
                                           appearance: newOwner.window?.effectiveAppearance)
        }
        let panelSize = content.frame.size
        // If no unobscured screen placement exists, omit the tip instead of
        // covering the control whose action the user is trying to reach.
        guard let panelOrigin = origin(for: newOwner, size: panelSize) else { return }

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = content
        panel.appearance = newOwner.window?.effectiveAppearance
        panel.backgroundColor = NSColor.clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = true
        panel.ignoresMouseEvents = true
        // Menus must remain above help if a control opens one while hovered.
        panel.level = NSWindow.Level.floating
        panel.collectionBehavior = [
            NSWindow.CollectionBehavior.canJoinAllSpaces,
            NSWindow.CollectionBehavior.fullScreenAuxiliary,
            NSWindow.CollectionBehavior.transient
        ]

        panel.setFrameOrigin(panelOrigin)
        panel.orderFrontRegardless()
        helpPanel = panel
        owner = newOwner
        newOwner.measuredBarSession?.markShown()
        presentationMouseLocation = newOwner.pointerLocation
        installEventMonitor()
        pointerCheckTimer = Timer.scheduledTimer(
            timeInterval: newOwner.followsPointer ? 1.0 / 60 : 0.1,
            target: self,
            selector: #selector(checkPointer),
            userInfo: nil,
            repeats: true
        )
    }

    func refreshMeasurement(from view: QuickHelpTrackingNSView) -> Bool {
        guard owner === view, view.routedByMeasuredBar, view.pointerIsInside,
              menuTrackingDepth == 0, !rowSwipeSuppressesHelp(in: view.window),
              let panel = helpPanel, panel.isVisible else { return false }
        guard view.refreshMeasuredPanel(panel, placement: { origin(for: view, size: $0) }) else {
            dismiss()
            return false
        }
        presentationMouseLocation = view.pointerLocation
        return true
    }

    private func origin(for view: QuickHelpTrackingNSView, size: NSSize) -> NSPoint? {
        let pointer = view.pointerLocation
        let anchor = view.segmentOnScreen
        let screenPoint = view.isMeasuredKeyboardHelp ? anchor.map { NSPoint(x: $0.midX, y: $0.midY) } ?? pointer : pointer
        let visibleFrame = NSScreen.screens.first(where: { $0.frame.contains(screenPoint) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame ?? .zero
        if let anchor {
            guard let above = QuickHelpLayout.profileOrigin(size: size, controlFrame: anchor, visibleFrame: visibleFrame),
                  above.y >= anchor.maxY else { return nil }
            return above
        }
        let controlFrame: NSRect? = view.style != .standard ? view.window.map {
            $0.convertToScreen(view.convert(view.bounds, to: nil))
        } : nil
        if view.style == .sidebarNeutral, !view.followsPointer, let controlFrame {
            return QuickHelpLayout.profileOrigin(size: size, controlFrame: controlFrame, visibleFrame: visibleFrame)
        }
        return QuickHelpLayout.origin(size: size, pointer: pointer, visibleFrame: visibleFrame,
                                      controlFrame: controlFrame, followsPointer: view.followsPointer)
    }

    func pointerMoved(from view: QuickHelpTrackingNSView) {
        if owner === view {
            updatePointerPresentation()
        } else if view.followsPointer, pendingOwner !== view, view.pointerIsInside {
            // After a click, new pointer movement may show rail help again without leaving the button.
            if prepare(for: view) { present(view.helpText, from: view) }
        }
    }

    private func updatePointerPresentation() {
        // Physical pointer movement returns ownership to hover. Keyboard-only
        // navigation does not require the actual pointer to be over the bar.
        if owner?.isMeasuredKeyboardHelp == true {
            owner?.endMeasuredKeyboardHelp()
            return
        }
        // The monitor runs before mouseMoved. Leave the visible panel in place
        // while the strip transfers its content, including across separators.
        if owner?.pointerIsInsideBar == true { return }
        guard let owner, owner.pointerIsInside else { dismiss(); return }
        if owner.followsPointer, let helpPanel {
            guard let origin = origin(for: owner, size: helpPanel.frame.size) else { dismiss(); return }
            helpPanel.setFrameOrigin(origin)
        } else if owner.segment == nil && pointerMovedFromPresentation() {
            dismiss()
        }
    }

    func cancelPending(ifOwnedBy expectedOwner: QuickHelpTrackingNSView) {
        if pendingOwner === expectedOwner { pendingOwner = nil }
    }

    private func cancelPendingAndDismiss() {
        owner?.measuredBarSession?.reset()
        pendingOwner?.measuredBarSession?.reset()
        pendingOwner?.cancelPendingHelp()
        pendingOwner = nil
        dismiss()
    }

    func dismiss(ifOwnedBy expectedOwner: QuickHelpTrackingNSView? = nil) {
        if let expectedOwner, owner !== expectedOwner { return }
        pointerCheckTimer?.invalidate()
        pointerCheckTimer = nil
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
            self.globalEventMonitor = nil
        }
        helpPanel?.orderOut(nil)
        helpPanel = nil
        owner = nil
        presentationMouseLocation = nil
    }

    private func installEventMonitor() {
        localEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { [weak self] event in
            guard let self else { return event }
            if event.type == .mouseMoved {
                self.updatePointerPresentation()
            } else {
                self.dismiss()
            }
            return event
        }
        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { [weak self] event in
            if event.type == .mouseMoved { self?.updatePointerPresentation() }
            else { self?.dismiss() }
        }
    }

    private func pointerMovedFromPresentation() -> Bool {
        guard let presentationMouseLocation else { return true }
        let current = owner?.pointerLocation ?? NSEvent.mouseLocation
        return hypot(current.x - presentationMouseLocation.x, current.y - presentationMouseLocation.y) > 8
    }

    @objc private func checkPointer(_ timer: Timer) {
        if let owner, owner.isMeasuredKeyboardHelp {
            if !owner.helpTargetIsCurrent { owner.endMeasuredKeyboardHelp() }
            return
        }
        if let owner, owner.routedByMeasuredBar {
            // The host handles missed exits and disabled targets. Resampling
            // after it transfers the panel can reject the next valid color.
            guard !owner.pointerIsInside else { return }
            guard let reconcile = owner.reconcileMeasuredPointer else { dismiss(); return }
            reconcile()
        } else if owner?.pointerIsInside != true { dismiss() }
        else if owner?.followsPointer == true { updatePointerPresentation() }
    }

    @objc private func dismissForContextChange(_ notification: Notification) {
        // Moving or sizing the tooltip window itself must not immediately close it.
        if let window = notification.object as? NSWindow, window === helpPanel {
            return
        }
        cancelPendingAndDismiss()
    }

    @objc private func menuDidBeginTracking(_ notification: Notification) {
        menuTrackingDepth += 1
        cancelPendingAndDismiss()
    }

    @objc private func menuDidEndTracking(_ notification: Notification) {
        menuTrackingDepth = max(0, menuTrackingDepth - 1)
    }
}

/// A native wrapping label prevents long control descriptions from being shortened with an ellipsis.
final class QuickHelpContentView: NSVisualEffectView {
    private static let maximumTextWidth: CGFloat = 220
    private static let textCellInset: CGFloat = 4
    private var opaqueBackground: NSView?
    private var bodyLabel: NSTextField?
    private let usesCompactPalette: Bool
    private final class BodyLabel: NSTextField {
        override var allowsVibrancy: Bool { false }
    }

    init(text: String, style: QuickHelpVisualStyle = .standard, appearance: NSAppearance? = nil) {
        let isSidebarTip = style != .standard
        usesCompactPalette = !isSidebarTip
        // Left sidebar/profile tips retain their original type and padding.
        let font = NSFont.systemFont(ofSize: isSidebarTip ? 12 : 10,
                                     weight: isSidebarTip ? .semibold : .regular)
        let horizontalPadding: CGFloat = isSidebarTip ? 12 : 7
        let verticalPadding: CGFloat = isSidebarTip ? 8 : 4
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph
        ]
        let attributedText = NSAttributedString(string: text, attributes: attributes)
        // NSTextField reserves horizontal space inside its cell. Measure wrapping with
        // that usable width so a final word never disappears below a one-line frame.
        let naturalWidth = ceil(attributedText.size().width) + 6
        let textWidth = isSidebarTip ? min(240, max(36, naturalWidth))
            : Self.fittingWrappedWidth(attributedText, maximumWidth: Self.maximumTextWidth)
        let usableTextWidth = max(1, textWidth - Self.textCellInset)
        let textBounds = attributedText.boundingRect(
            with: NSSize(width: usableTextWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let labelHeight = max(14, ceil(textBounds.height) + 2)
        let size = NSSize(
            width: ceil(textWidth) + horizontalPadding * 2,
            height: max(20, labelHeight + verticalPadding * 2)
        )

        super.init(frame: NSRect(origin: .zero, size: size))
        if let appearance { self.appearance = appearance }
        material = .popover
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        let label: NSTextField
        let labelContainer: NSView
        if isSidebarTip {
            // Original f914 sidebar/profile material, icon hue and neutral style.
            layer?.cornerRadius = 11
            layer?.masksToBounds = true
            let fill: NSColor
            switch style {
            case .sidebar(let item):
                let iconColor = NSColor(item.color).usingColorSpace(.deviceRGB) ?? NSColor(item.color)
                fill = iconColor.blended(withFraction: 0.18, of: .black) ?? iconColor
            case .sidebarNeutral:
                fill = NSColor(srgbRed: 0.13, green: 0.14, blue: 0.17, alpha: 1)
            case .standard:
                fill = .clear
            }
            let bubble = NSView(frame: NSRect(origin: .zero, size: size))
            bubble.wantsLayer = true
            bubble.layer?.backgroundColor = fill.cgColor
            bubble.layer?.cornerRadius = 11
            addSubview(bubble)
            labelContainer = self
            label = NSTextField(wrappingLabelWithString: text)
            label.textColor = .white
        } else {
            layer?.cornerRadius = 6
            layer?.masksToBounds = true
            // Opaque selected palette avoids material/vibrancy text wash.
            let background = NSView(frame: NSRect(origin: .zero, size: size))
            background.wantsLayer = true
            background.layer?.cornerRadius = 6
            background.layer?.borderWidth = 1
            addSubview(background)
            opaqueBackground = background
            labelContainer = background
            label = BodyLabel(wrappingLabelWithString: text)
        }
        label.font = font
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.cell?.wraps = true
        label.cell?.isScrollable = false
        label.cell?.usesSingleLineMode = false
        label.frame = NSRect(
            x: horizontalPadding,
            y: verticalPadding,
            width: textWidth,
            height: labelHeight
        )
        labelContainer.addSubview(label)
        bodyLabel = label
        applySelectedPalette()
    }

    /// Native line-fragment used rectangles exclude the unused right-hand space
    /// of the 220pt wrapping container. Round up before remeasuring final height.
    private static func fittingWrappedWidth(_ text: NSAttributedString, maximumWidth: CGFloat) -> CGFloat {
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        let container = NSTextContainer(containerSize: NSSize(width: max(1, maximumWidth - textCellInset),
                                                               height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byWordWrapping
        container.maximumNumberOfLines = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        var longest: CGFloat = 0
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, used, _, _, _ in
            longest = max(longest, used.width)
        }
        return min(maximumWidth, max(textCellInset + 1, ceil(longest) + textCellInset))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applySelectedPalette()
    }

    private func applySelectedPalette() {
        guard usesCompactPalette else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fill = dark ? NSColor(srgbRed: 38.0 / 255.0, green: 59.0 / 255.0, blue: 86.0 / 255.0, alpha: 1)
                        : NSColor(srgbRed: 243.0 / 255.0, green: 248.0 / 255.0, blue: 1, alpha: 1)
        let text = dark ? NSColor(srgbRed: 242.0 / 255.0, green: 247.0 / 255.0, blue: 1, alpha: 1)
                        : NSColor(srgbRed: 22.0 / 255.0, green: 48.0 / 255.0, blue: 82.0 / 255.0, alpha: 1)
        let edge = dark ? NSColor(srgbRed: 101.0 / 255.0, green: 137.0 / 255.0, blue: 181.0 / 255.0, alpha: 1)
                        : NSColor(srgbRed: 195.0 / 255.0, green: 215.0 / 255.0, blue: 243.0 / 255.0, alpha: 1)
        opaqueBackground?.layer?.backgroundColor = fill.cgColor
        opaqueBackground?.layer?.borderColor = edge.cgColor
        bodyLabel?.textColor = text
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

extension Notification.Name {
    static let elephantoDismissQuickHelp = Notification.Name("ElephantoDismissQuickHelp")
    static let elephantoKeyboardFocusChanged = Notification.Name("ElephantoKeyboardFocusChanged")
}

/// Interpolate only the artwork. The button's label, value and hit area do not
/// participate in the animation, even if a second tap reverses the first.
private struct ElephantoSwitchTravel: View, Animatable {
    var progress: CGFloat
    let showsIndicators: Bool
    let indicatorColor: Color

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let p = min(1, max(0, progress))
        let squash = 4 * p * (1 - p)
        let diameter: CGFloat = showsIndicators ? 22 : 18
        let travel: CGFloat = showsIndicators ? 10 : 8
        ZStack {
            if showsIndicators {
                HStack {
                    Rectangle()
                        .fill(indicatorColor.opacity(0.95))
                        .frame(width: 2, height: 10 - 2 * squash)
                        .background(NativeLayoutMarker("switch-on-indicator"))
                        .opacity(Double(p))
                    Spacer()
                    Ellipse()
                        .stroke(Color.primary.opacity(0.28), lineWidth: 2)
                        .frame(width: 10 + squash, height: 10 - 2 * squash)
                        .background(NativeLayoutMarker("switch-off-indicator"))
                        .opacity(Double(1 - p))
                }
                .padding(.horizontal, 7)
            }
            Capsule(style: .circular)
                .fill(Color(nsColor: .controlBackgroundColor))
                .frame(width: diameter * (1 + 0.18 * squash), height: diameter * (1 - 0.12 * squash))
                .background(NativeLayoutMarker(showsIndicators ? "switch-thumb" : "named-switch-thumb"))
                .shadow(color: .black.opacity(0.16), radius: showsIndicators ? 1.5 : 1, y: 1)
                .offset(x: travel * (2 * p - 1))
        }
    }
}

private struct ElephantoSwitchArtwork: View {
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.colorScheme) private var scheme
    private var motion = ElephantoMotion()
    let isOn: Bool
    let showsIndicators: Bool

    var body: some View {
        let tint = accentTheme.fill(for: scheme)
        let animate = motion.enabled
        Capsule(style: .circular)
            .fill(isOn ? tint : Color.secondary.opacity(0.28))
            .overlay(ElephantoBalancedGlass(tint: tint, radius: showsIndicators ? 13 : 11, surface: .band)
                .clipShape(Capsule(style: .circular)))
            .overlay(Capsule(style: .circular).strokeBorder(Color.primary.opacity(showsIndicators ? 0.28 : 0.18)))
            .overlay {
                ElephantoSwitchTravel(progress: isOn ? 1 : 0, showsIndicators: showsIndicators,
                    indicatorColor: accentTheme.onFill(for: scheme))
                    .id(animate) // Drop in-flight motion immediately if the policy changes.
                    .animation(animate ? .easeInOut(duration: 0.22) : nil, value: isOn)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(width: showsIndicators ? 46 : 38, height: showsIndicators ? 26 : 22)
            .transaction { $0.animation = nil }
    }
}

/// A compact binary control keeps its visible name inside the clickable surface.
struct ElephantoNamedToggleStyle: ToggleStyle {
    @Environment(\.elephantoAccentTheme) private var accentTheme
    let accessibilityLabel: String
    var height: CGFloat = 32
    var cornerRadius: CGFloat = 9
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        KeyboardButton { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                configuration.label
                    .font(.system(size: 12, weight: .medium)).lineLimit(1)
                ElephantoSwitchArtwork(isOn: configuration.isOn, showsIndicators: false)
                    .accessibilityHidden(true)
            }
            .fixedSize().padding(.leading, 11).padding(.trailing, 6).frame(height: height)
            .foregroundStyle(Color.primary)
            .elephantoBalancedGlass(tint: accentTheme.fill(for: scheme), radius: cornerRadius)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(accentTheme.border(for: scheme).opacity(accentTheme == .lime && scheme == .light ? 0.65 : scheme == .dark ? 0.38 : 0.25))
                .allowsHitTesting(false))
            .elephantoClickableShape(cornerRadius: cornerRadius)
        }
        .buttonStyle(.plain).elephantoKeyboardFocusable()
        .disabled(!enabled).opacity(enabled ? 1 : 0.5)
        .keyboardControlLabel(accessibilityLabel)
        .elephantoClickableShape(cornerRadius: cornerRadius)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

/// A compact switch that keeps its state visible through both color and I/O symbols.
struct ElephantoLabeledSwitchStyle: ToggleStyle {
    let accessibilityLabel: String

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        KeyboardButton {
            configuration.isOn.toggle()
        } label: {
            ElephantoSwitchArtwork(isOn: configuration.isOn, showsIndicators: true)
                .contentShape(Capsule(style: .continuous))
                .elephantoClickableShape(cornerRadius: .infinity)
        }
        .buttonStyle(.plain)
        .elephantoKeyboardFocusable()
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.55)
        .keyboardControlLabel(accessibilityLabel)
        .elephantoClickableShape(cornerRadius: .infinity)
        .background {
            Color.clear.quickHelp(accessibilityLabel).accessibilityHidden(true)
        }
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}


/// A passive semantic End target lets a virtualized list reveal its final row
/// directly, without chasing the scroll view's estimated document height.
struct KeyboardScrollEndAnchor: NSViewRepresentable {
    let homeAction: (() -> Void)?
    let action: () -> Void
    init(homeAction: (() -> Void)? = nil, action: @escaping () -> Void) {
        self.homeAction = homeAction; self.action = action
    }
    final class View: NSView {
        var homeAction: (() -> Void)?
        var action: (() -> Void)?
        override var acceptsFirstResponder: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }
    func makeNSView(context: Context) -> View {
        let view = View(); view.homeAction = homeAction; view.action = action; return view
    }
    func updateNSView(_ view: View, context: Context) { view.homeAction = homeAction; view.action = action }
}

// MARK: - Scoped horizontal row actions

/// Precise gesture phases choose one axis once; momentum never commits an action.
struct ElephantoRowSwipeState {
    enum Phase: Equatable { case began, changed, ended, cancelled }
    enum Axis: Equatable { case undecided, horizontal, vertical }
    struct Update { let consumed: Bool; let offset: CGFloat; let commit: Bool }
    private(set) var axis = Axis.undecided
    private var x: CGFloat = 0
    private var y: CGFloat = 0
    private var base: CGFloat = 0
    private var reversed = false
    mutating func begin(offset: CGFloat) { self = Self(); base = offset }
    mutating func update(x dx: CGFloat, y dy: CGFloat, phase: Phase, width: CGFloat, actionWidth: CGFloat = 80, allowsFullSwipe: Bool = true) -> Update {
        if phase == .cancelled {
            let consumed = axis == .horizontal
            self = Self(); return .init(consumed: consumed, offset: 0, commit: false)
        }
        if axis == .horizontal && dx > 0 { reversed = true }
        x += dx; y += dy
        if axis == .undecided {
            if abs(y) >= 8 && abs(y) >= abs(x) { axis = .vertical }
            else if abs(x) >= 12 && abs(x) > abs(y) * 1.5 {
                axis = x < 0 || base < 0 ? .horizontal : .vertical
            }
        }
        guard axis == .horizontal else { return .init(consumed: false, offset: base, commit: false) }
        let offset = min(0, max(-max(160, actionWidth), base + x))
        guard phase == .ended else { return .init(consumed: true, offset: offset, commit: false) }
        let commit = allowsFullSwipe && x < 0 && !reversed && -offset >= min(160, max(96, width * 0.3))
        let resting: CGFloat = commit || (base < 0 && x > 12) ? 0 : offset <= -40 ? -actionWidth : 0
        self = Self()
        return .init(consumed: true, offset: resting, commit: commit)
    }
}

/// Each revealed action retains its own eligibility and explicit activation.
struct ElephantoRowSwipeItem: Identifiable {
    let id: String
    let title: String
    let symbol: String
    var enabled = true
    var help = ""
    var accessibilityLabel: String? = nil
    let action: () -> Void
    /// An explicit ID never falls back to a different action. Nil preserves
    /// the legacy first-action contract for existing callers.
    static func fullSwipeAction(in actions: [Self], id: String?) -> Self? {
        guard let id else { return actions.first }
        let matches = actions.filter { $0.id == id }
        return matches.count == 1 ? matches[0] : nil
    }
}

struct ElephantoRowSwipeAction<Content: View>: View {
    let id: String
    let actions: [ElephantoRowSwipeItem]
    let enabled: Bool
    let surface: Color
    let cornerRadius: CGFloat
    let allowsFullSwipe: Bool
    let fullSwipeActionID: String?
    let content: Content
    @Environment(\.isEnabled) private var controlsEnabled
    @State private var offset: CGFloat = 0
    @StateObject private var swipeHandle = ElephantoRowSwipeAnchor.Handle()
    private var motion = ElephantoMotion()
    private var actionWidth: CGFloat { CGFloat(max(1, actions.count)) * 80 }
    private var actionSurface: some View {
        LinearGradient(colors: [Color(red: 0.04, green: 0.28, blue: 0.72),
                                Color(red: 0.03, green: 0.18, blue: 0.52)],
                       startPoint: .leading, endPoint: .trailing)
    }
    init(id: String, title: String, symbol: String, enabled: Bool, surface: Color, cornerRadius: CGFloat = 0,
         action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.init(id: id, actions: [.init(id: "primary", title: title, symbol: symbol, action: action)],
            enabled: enabled, surface: surface, cornerRadius: cornerRadius, allowsFullSwipe: true, content: content)
    }
    init(id: String, actions: [ElephantoRowSwipeItem], enabled: Bool, surface: Color, cornerRadius: CGFloat = 0,
         allowsFullSwipe: Bool = false, fullSwipeActionID: String? = nil,
         @ViewBuilder content: () -> Content) {
        self.id = id; self.actions = actions; self.enabled = enabled; self.surface = surface
        self.cornerRadius = cornerRadius; self.allowsFullSwipe = allowsFullSwipe
        self.fullSwipeActionID = fullSwipeActionID; self.content = content()
    }
    var body: some View {
        ZStack(alignment: .trailing) {
            if offset < 0 {
                HStack(spacing: 0) {
                    ForEach(actions) { item in
                        KeyboardButton { perform(item) } label: {
                            VStack(spacing: 4) { Image(systemName: item.symbol); Text(item.title).font(.system(size: 11)) }
                                .multilineTextAlignment(.center)
                                .foregroundStyle(Color.white.opacity(enabled && controlsEnabled && item.enabled ? 1 : 0.45))
                                .frame(width: 80).frame(maxHeight: .infinity).contentShape(Rectangle())
                        }.elephantoPlainGlassButton(radius: 0).elephantoClickableShape(cornerRadius: 0).elephantoKeyboardFocusable()
                            .keyboardControlLabel(item.accessibilityLabel ?? item.title)
                            .disabled(!enabled || !controlsEnabled || !item.enabled)
                            .quickHelp(item.help)
                            .background(NativeLayoutMarker("row-swipe-action-" + id + "-" + item.id))
                    }
                }.frame(width: actionWidth)
            }
            content.background(offset < 0 ? surface : Color.clear).offset(x: offset)
        }
        .background {
            actionSurface.opacity(offset < 0 ? 1 : 0)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                .allowsHitTesting(false).accessibilityHidden(true)
                .background(NativeLayoutMarker("row-swipe-background-" + id))
        }
        .background(ElephantoRowSwipeAnchor(id: id, handle: swipeHandle, enabled: enabled && controlsEnabled,
            offset: offset, actionWidth: actionWidth, allowsFullSwipe: allowsFullSwipe,
            changed: { value in offset = value }, committed: {
                if allowsFullSwipe, let item = ElephantoRowSwipeItem.fullSwipeAction(in: actions, id: fullSwipeActionID) { perform(item) }
            }))
        .accessibilityActions {
            ForEach(actions) { item in
                Button(item.accessibilityLabel ?? item.title) { perform(item) }
                    .disabled(!enabled || !controlsEnabled || !item.enabled)
            }
        }
        .onChange(of: enabled && controlsEnabled) { value in if !value { offset = 0 } }
        .onExitCommand(perform: offset < 0 ? { swipeHandle.cancel(); offset = 0 } : nil)
        .onDisappear { offset = 0 }
    }
    private func perform(_ item: ElephantoRowSwipeItem) {
        guard enabled, controlsEnabled, item.enabled else { return }
        if let animation = motion.feedback { withAnimation(animation) { offset = 0 } }
        else { offset = 0 }
        item.action()
    }
}

/// Overlapping pinned headings are not clipping ancestors of the rows beneath
/// them. Register their actual visible native bounds as acquisition exclusions.
struct ElephantoRowSwipeExclusion: NSViewRepresentable {
    private static var anchors: [Weak] = []
    private final class Weak { weak var view: Anchor?; init(_ view: Anchor) { self.view = view } }
    final class Anchor: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            ElephantoRowSwipeExclusion.anchors.removeAll { $0.view == nil || $0.view === self }
            if window != nil { ElephantoRowSwipeExclusion.anchors.append(Weak(self)) }
        }
    }
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
    static func dismantleNSView(_ view: Anchor, coordinator: ()) {
        anchors.removeAll { $0.view == nil || $0.view === view }
    }
    static func contains(_ point: NSPoint, in window: NSWindow) -> Bool {
        anchors.removeAll { $0.view == nil }
        return anchors.compactMap(\.view).contains {
            $0.window === window && !$0.isHiddenOrHasHiddenAncestor
                && $0.bounds.intersection($0.visibleRect).contains($0.convert(point, from: nil))
        }
    }
}

private struct ElephantoRowSwipeAnchor: NSViewRepresentable {
    let id: String
    let handle: Handle
    let enabled: Bool
    let offset: CGFloat
    let actionWidth: CGFloat
    let allowsFullSwipe: Bool
    let changed: (CGFloat) -> Void
    let committed: () -> Void
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        if view.handle !== handle, view.handle?.view === view { view.handle?.view = nil }
        view.handle = handle; handle.view = view
        if view.rowID != id || !enabled || view.actionWidth != actionWidth || view.allowsFullSwipe != allowsFullSwipe {
            view.cancel(); Registry.shared.remove(view)
        }
        view.rowID = id; view.enabled = enabled; view.offset = offset
        view.updateHelpSuppression()
        view.identifier = NSUserInterfaceItemIdentifier("row-swipe-anchor-" + id)
        view.actionWidth = actionWidth; view.allowsFullSwipe = allowsFullSwipe
        view.changed = changed; view.committed = committed
        if view.window != nil && enabled { Registry.shared.add(view) }
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) {
        view.cancel(); Registry.shared.remove(view)
        if view.handle?.view === view { view.handle?.view = nil }
    }
    /// The owning SwiftUI row cancels its actual native anchor, never an ID lookup
    /// that could affect another row or window with the same model identifier.
    final class Handle: ObservableObject {
        weak var view: Anchor?
        func cancel() { if let view { Registry.shared.cancelInteractions(for: view) } }
    }
    final class Anchor: NSView {
        weak var handle: Handle?
        var rowID = ""
        var enabled = false
        var offset: CGFloat = 0
        var actionWidth: CGFloat = 80
        var allowsFullSwipe = true
        var changed: (CGFloat) -> Void = { _ in }
        var committed: () -> Void = {}
        var gesture = ElephantoRowSwipeState()
        var pointerClaimed = false
        func updateHelpSuppression() {
            QuickHelpPresenter.shared.setRowSwipeSuppressed(by: self, in: window,
                active: enabled && (pointerClaimed || gesture.axis == .horizontal))
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { cancel(); Registry.shared.remove(self) }
            else { Registry.shared.add(self) }
            updateHelpSuppression()
        }
        func cancel() {
            gesture = .init(); pointerClaimed = false
            let changedOffset = offset != 0
            offset = 0; updateHelpSuppression()
            guard changedOffset else { return }
            DispatchQueue.main.async { [weak self] in self?.changed(0) }
        }
    }
    /// Native arbitration delays a possible row click until horizontal intent is
    /// known. Failure releases the original click; recognition never synthesizes one.
    final class Pointer: NSGestureRecognizer {
        weak var owner: Registry?
        private weak var anchor: Anchor?
        private var commit: (() -> Void)?
        private var previous = NSPoint.zero
        private var claimed = false
        private var gesture = ElephantoRowSwipeState()
        init(owner: Registry) {
            self.owner = owner
            super.init(target: nil, action: nil)
            delaysPrimaryMouseButtonEvents = true
            allowedTouchTypes = []
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func mouseDown(with event: NSEvent) {
            super.mouseDown(with: event)
            guard let owner, let window = event.window, view?.window === window,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  !beginsOnNativeText(event),
                  let target = owner.target(for: event, in: window) else { state = .failed; return }
            owner.cancelWheel()
            owner.closeOtherRows(keeping: target)
            anchor = target; commit = target.committed; previous = event.locationInWindow
            gesture.begin(offset: target.offset)
        }
        override func mouseDragged(with event: NSEvent) {
            super.mouseDragged(with: event)
            guard let target = currentTarget(event) else { cancel(); return }
            let point = event.locationInWindow
            let result = gesture.update(x: point.x - previous.x, y: point.y - previous.y,
                phase: .changed, width: target.bounds.width, actionWidth: target.actionWidth,
                allowsFullSwipe: target.allowsFullSwipe)
            previous = point
            if gesture.axis == .vertical { clear(); state = .failed; return }
            guard result.consumed else { return }
            state = claimed ? .changed : .began; claimed = true; target.pointerClaimed = true
            target.offset = result.offset; target.updateHelpSuppression(); target.changed(result.offset)
        }
        override func mouseUp(with event: NSEvent) {
            super.mouseUp(with: event)
            guard claimed else { clear(); state = .failed; return }
            guard let target = currentTarget(event) else { cancel(); return }
            let point = event.locationInWindow
            let result = gesture.update(x: point.x - previous.x, y: point.y - previous.y,
                phase: .ended, width: target.bounds.width, actionWidth: target.actionWidth,
                allowsFullSwipe: target.allowsFullSwipe)
            let completion = commit
            clear(); state = .ended
            target.offset = result.offset; target.updateHelpSuppression(); target.changed(result.offset)
            if result.commit { completion?() }
        }
        override func keyDown(with event: NSEvent) {
            super.keyDown(with: event)
            if event.keyCode == 53 { cancel() }
        }
        override func flagsChanged(with event: NSEvent) {
            super.flagsChanged(with: event)
            if !event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty { cancel() }
        }
        override func reset() {
            super.reset()
            let target = claimed ? anchor : nil
            clear(); target?.cancel()
        }
        func cancel(ifTarget view: Anchor? = nil) {
            guard anchor != nil, view == nil || anchor === view else { return }
            let target = claimed ? anchor : nil
            let recognizing = claimed
            clear(); target?.cancel()
            if state == .possible { state = .failed }
            else if recognizing && (state == .began || state == .changed) { state = .cancelled }
        }
        private func beginsOnNativeText(_ event: NSEvent) -> Bool {
            guard let root = view else { return true }
            var hit = root.hitTest(root.convert(event.locationInWindow, from: nil))
            while let current = hit {
                // Keep native text selection/editing intact. Button clicks use
                // the recognizer's normal failure/delayed-delivery arbitration.
                if current is NSText { return true }
                if current === root { break }
                hit = current.superview
            }
            return false
        }
        private func currentTarget(_ event: NSEvent) -> Anchor? {
            guard let anchor, let window = event.window, view?.window === window,
                  anchor.enabled, anchor.window === window, !anchor.isHiddenOrHasHiddenAncestor,
                  !anchor.bounds.intersection(anchor.visibleRect).isEmpty,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return nil }
            return anchor
        }
        private func clear() {
            let target = anchor
            anchor = nil; commit = nil; claimed = false; gesture = .init()
            target?.pointerClaimed = false; target?.updateHelpSuppression()
        }
    }

    /// One app-local wheel monitor and one native pointer recognizer per window.
    /// Weak row anchors and exact visible bounds scope both input paths.
    final class Registry {
        private final class Weak { weak var view: Anchor?; init(_ view: Anchor) { self.view = view } }
        static let shared = Registry()
        private var anchors: [Weak] = []
        private weak var active: Anchor?
        private var activeCommit: (() -> Void)?
        private var forwardedBegin = false
        private weak var cancelledWheelWindow: NSWindow?
        private var cancelledWheelForwardedBegin = false
        private var monitor: Any?
        private var pointers: [ObjectIdentifier: Pointer] = [:]
        func add(_ view: Anchor) {
            anchors.removeAll { $0.view == nil || $0.view === view }
            anchors.append(Weak(view))
            if view.enabled, let window = view.window, let root = window.contentView {
                let key = ObjectIdentifier(window)
                if pointers[key]?.view !== root {
                    if let old = pointers.removeValue(forKey: key) { old.cancel(); old.view?.removeGestureRecognizer(old) }
                    let pointer = Pointer(owner: self); pointers[key] = pointer
                    root.addGestureRecognizer(pointer)
                }
            }
            if monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    guard let self else { return event }
                    return self.handle(event)
                }
            }
        }
        func remove(_ view: Anchor) {
            if active === view { active = nil; activeCommit = nil; forwardedBegin = false }
            for pointer in pointers.values { pointer.cancel(ifTarget: view) }
            anchors.removeAll { $0.view == nil || $0.view === view }
            for (key, pointer) in Array(pointers) {
                if !anchors.compactMap(\.view).contains(where: { $0.enabled && $0.window === pointer.view?.window }) {
                    pointer.cancel(); pointer.view?.removeGestureRecognizer(pointer); pointers.removeValue(forKey: key)
                }
            }
            if anchors.isEmpty, let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        }
        func target(for event: NSEvent, in window: NSWindow) -> Anchor? {
            guard window.isVisible, !window.isMiniaturized,
                  !ElephantoRowSwipeExclusion.contains(event.locationInWindow, in: window) else { return nil }
            return anchors.reversed().compactMap(\.view).first { view in
                // Hosted visibleRect can span the enclosing scroll viewport.
                // Acquisition must also be inside this physical row's bounds.
                view.enabled && view.window === window && !view.isHiddenOrHasHiddenAncestor
                    && view.bounds.intersection(view.visibleRect).contains(view.convert(event.locationInWindow, from: nil))
            }
        }
        func closeOtherRows(keeping target: Anchor?) {
            for view in anchors.compactMap(\.view) where view !== target && view.offset != 0 { view.cancel() }
        }
        func cancelWheel() {
            active?.cancel(); active = nil; activeCommit = nil; forwardedBegin = false
        }
        func cancelInteractionsForEscape(in window: NSWindow) {
            let rows = anchors.compactMap(\.view).filter {
                $0.enabled && $0.window === window
                    && ($0.offset < 0 || $0.pointerClaimed || $0.gesture.axis == .horizontal)
            }
            for view in rows { cancelInteractions(for: view) }
        }
        func cancelInteractions(for view: Anchor) {
            if active === view {
                if view.gesture.axis == .horizontal {
                    cancelledWheelWindow = view.window
                    cancelledWheelForwardedBegin = forwardedBegin
                }
                active = nil; activeCommit = nil; forwardedBegin = false
            }
            if let window = view.window { pointers[ObjectIdentifier(window)]?.cancel(ifTarget: view) }
            view.cancel()
        }
        private func handle(_ event: NSEvent) -> NSEvent? {
            // An escaped, already-claimed horizontal stream cannot acquire or
            // commit again. Preserve only the original ancestor terminal cleanup.
            if event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty,
               let window = event.window, cancelledWheelWindow === window {
                if event.phase.contains(.began) {
                    cancelledWheelWindow = nil; cancelledWheelForwardedBegin = false
                } else if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                    let forward = cancelledWheelForwardedBegin
                    cancelledWheelWindow = nil; cancelledWheelForwardedBegin = false
                    return forward ? event : nil
                } else if event.phase.contains(.changed) { return nil }
            }
            guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  let window = event.window, window.isVisible, !window.isMiniaturized else {
                active?.cancel(); active = nil; activeCommit = nil; forwardedBegin = false; return event
            }
            if event.phase.contains(.began) {
                pointers[ObjectIdentifier(window)]?.cancel()
                cancelWheel()
                active = target(for: event, in: window)
                closeOtherRows(keeping: active)
                active?.gesture.begin(offset: active?.offset ?? 0)
                activeCommit = active?.committed
            }
            guard let view = active else { return event }
            guard view.enabled, view.window === window, !view.isHiddenOrHasHiddenAncestor,
                  !view.bounds.intersection(view.visibleRect).isEmpty else {
                view.cancel(); active = nil; activeCommit = nil; forwardedBegin = false; return event
            }
            let phase: ElephantoRowSwipeState.Phase
            if event.phase.contains(.cancelled) { phase = .cancelled }
            else if event.phase.contains(.ended) { phase = .ended }
            else if event.phase.contains(.began) { phase = .began }
            else if event.phase.contains(.changed) { phase = .changed }
            else { return event }
            // Normalize physical left independently of natural-scroll preference.
            let dx = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
            let result = view.gesture.update(x: dx, y: event.scrollingDeltaY, phase: phase, width: view.bounds.width, actionWidth: view.actionWidth, allowsFullSwipe: view.allowsFullSwipe)
            if result.consumed {
                view.offset = result.offset; view.updateHelpSuppression(); view.changed(result.offset)
            }
            if phase == .began { forwardedBegin = !result.consumed }
            let terminal = phase == .ended || phase == .cancelled
            // Balance an ancestor ScrollView's forwarded Begin with its original
            // terminal event. Claimed horizontal changes stay consumed.
            let forwardsCompletion = terminal && forwardedBegin
            let commit = activeCommit
            if terminal { active = nil; activeCommit = nil; forwardedBegin = false }
            if result.commit { commit?() }
            return result.consumed && !forwardsCompletion ? nil : event
        }
    }
}
