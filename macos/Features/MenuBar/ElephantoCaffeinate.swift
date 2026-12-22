import AppKit
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import SwiftUI

enum ElephantoAwakeMode: String, CaseIterable, Identifiable {
    case mac, display, disks

    var id: String { rawValue }
    var title: String {
        switch self {
        case .mac: "Mac only"
        case .display: "Keep display on"
        case .disks: "Keep disks awake"
        }
    }
    var detail: String {
        switch self {
        case .mac: "The display can still sleep."
        case .display: "The Mac and display stay awake."
        case .disks: "The Mac and disks stay awake. The display can still sleep."
        }
    }
    var activeModeCopy: (title: String, detail: String) {
        switch self {
        case .mac: ("Mac only stays awake", "The display can still sleep.")
        case .display: ("Mac and display stay awake", "The display stays on during idle time.")
        case .disks: ("Mac and disks stay awake", "The display can still sleep.")
        }
    }

    var assertions: [String] {
        switch self {
        case .mac: ["PreventUserIdleSystemSleep"]
        case .display: ["PreventUserIdleSystemSleep", "PreventUserIdleDisplaySleep"]
        case .disks: ["PreventUserIdleSystemSleep", "PreventDiskIdle"]
        }
    }
}

enum ElephantoAwakeUnit: String, CaseIterable, Identifiable {
    case minutes = "Minutes", hours = "Hours", days = "Days"
    var id: String { rawValue }
    var maximum: Int { ElephantoCaffeinate.longestDuration / seconds }
    var seconds: Int {
        switch self {
        case .minutes: 60
        case .hours: 3_600
        case .days: 86_400
        }
    }
}

@MainActor
final class ElephantoCaffeinate: ObservableObject {
    struct Session: Equatable {
        let id = UUID()
        let mode: ElephantoAwakeMode
        let pluggedInOnly: Bool
        let started: TimeInterval
        var deadline: TimeInterval?
    }
    enum Start: Equatable { case started, alreadyActive, invalidDuration, requiresAC, couldNotStart }

    struct PowerLease {
        let release: () -> Void
        let rearm: (TimeInterval) -> Bool
    }
    typealias PowerObserver = (@escaping () -> Void) -> (() -> Void)?

    @Published private(set) var session: Session?
    @Published private(set) var remaining: Int?
    @Published private(set) var notice: String?
    private(set) var finishedNaturally = false
    var finishedCheckmark: ElephantoCheckmarkCue?
    var menuVisible = false

    nonisolated static let longestDuration = 7 * 86_400
    private let now: () -> TimeInterval
    private let onAC: () -> Bool
    private let acquireLease: (ElephantoAwakeMode, Int?) -> PowerLease?
    private let observePower: PowerObserver?
    private let automaticTicks: Bool
    private var lease: PowerLease?
    private var clockTask: Task<Void, Never>?
    private var stopObservingPower: (() -> Void)?
    private var powerObservationID: UUID?
    private var wakeObservation: NSObjectProtocol?

    init(now: @escaping () -> TimeInterval = ElephantoCaffeinate.continuousSeconds,
         onAC: @escaping () -> Bool = ElephantoCaffeinate.isOnAC,
         acquire: ((ElephantoAwakeMode) -> (() -> Void)?)? = nil,
         automaticTicks: Bool = true,
         acquireLease: ((ElephantoAwakeMode, Int?) -> PowerLease?)? = nil,
         observePower: PowerObserver? = nil) {
        self.now = now
        self.onAC = onAC
        self.automaticTicks = automaticTicks
        if let acquireLease {
            self.acquireLease = acquireLease
        } else if let acquire {
            self.acquireLease = { mode, _ in acquire(mode).map { PowerLease(release: $0, rearm: { _ in true }) } }
        } else {
            self.acquireLease = ElephantoCaffeinate.acquirePower
        }
        self.observePower = observePower ?? (automaticTicks ? ElephantoCaffeinate.watchPower : nil)
    }

    deinit {
        clockTask?.cancel()
        stopObservingPower?()
        if let wakeObservation { NSWorkspace.shared.notificationCenter.removeObserver(wakeObservation) }
        lease?.release()
    }

    nonisolated static func duration(_ text: String, _ unit: ElephantoAwakeUnit) -> Int? {
        guard let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              value > 0, value <= longestDuration / unit.seconds else { return nil }
        return value * unit.seconds
    }

    // A rejected Days edit does not replace the last accepted number. Keep a
    // deliberately labeled Start action available for that value only.
    nonisolated static func startDuration(_ text: String, _ unit: ElephantoAwakeUnit,
                                         after issue: ElephantoTimerEditIssue?) -> Int? {
        guard issue == nil || (unit == .days && issue == .exceedsUnit) else { return nil }
        return duration(text, unit)
    }

    @discardableResult
    func start(mode: ElephantoAwakeMode, duration: Int?, pluggedInOnly: Bool) -> Start {
        guard session == nil else { return .alreadyActive }
        finishedNaturally = false
        finishedCheckmark = nil
        if let duration, !(1...Self.longestDuration).contains(duration) { return .invalidDuration }
        guard !pluggedInOnly || onAC() else {
            notice = "Connect to power to start this session."
            return .requiresAC
        }
        let start = now()
        guard let lease = acquireLease(mode, duration) else {
            notice = "macOS couldn’t start this keep-awake session."
            return .couldNotStart
        }
        self.lease = lease
        notice = nil
        remaining = duration
        session = Session(mode: mode, pluggedInOnly: pluggedInOnly, started: start,
                          deadline: duration.map { start + Double($0) })
        if pluggedInOnly, let observePower {
            let observationID = UUID()
            powerObservationID = observationID
            stopObservingPower = observePower { [weak self] in
                // This event means AC power was lost. A subsequent reconnect
                // must not resume this particular session.
                Task { @MainActor [weak self] in
                    guard let self, self.powerObservationID == observationID else { return }
                    self.finish("Caffeinate stopped when the Mac was unplugged.")
                }
            }
        }
        // A source can change while the reservation and observer are being installed.
        if pluggedInOnly, !onAC() {
            finish("Caffeinate stopped when the Mac was unplugged.")
            return .requiresAC
        }
        if automaticTicks {
            wakeObservation = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refresh() }
            }
            clockTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let delay = self?.tickDelay() else { return }
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    self?.refresh()
                }
            }
        }
        return .started
    }

    func stop() { finish(nil) }

    func extend15() {
        refresh()
        guard var session, let end = session.deadline, let lease else { return }
        let nextEnd = min(end + 900, session.started + Double(Self.longestDuration))
        guard nextEnd > end else { return }
        let rearmStarted = now()
        guard rearmStarted < end else { refresh(); return }
        let updated = lease.rearm(nextEnd - rearmStarted)
        // Re-arming the kernel lease cannot revive a timer that passed its
        // original boundary during the transaction. Release it immediately.
        if session.pluggedInOnly, !onAC() {
            finish("Caffeinate stopped when the Mac was unplugged.")
            return
        }
        if now() >= end {
            finish("Caffeinate timer finished.", completedNaturally: true)
            return
        }
        guard updated else {
            finish("macOS couldn’t extend this keep-awake session.")
            return
        }
        session.deadline = nextEnd
        self.session = session
        refresh()
    }

    func refresh() {
        guard let session else { return }
        if session.pluggedInOnly, !onAC() {
            finish("Caffeinate stopped when the Mac was unplugged.")
            return
        }
        if let end = session.deadline {
            let seconds = Int(ceil(end - now()))
            if seconds <= 0 { finish("Caffeinate timer finished.", completedNaturally: true) }
            else if seconds != remaining { remaining = seconds }
        }
    }

    var fraction: Double? {
        guard let session, let end = session.deadline, let remaining else { return nil }
        return min(1, max(0, Double(remaining) / max(1, end - session.started)))
    }

    var canExtend: Bool {
        guard let session, let deadline = session.deadline else { return false }
        return deadline < session.started + Double(Self.longestDuration)
    }

    var countdown: String {
        guard let seconds = remaining else { return "" }
        let hours = seconds / 3600
        let minutes = seconds / 60 % 60
        let tail = seconds % 60
        return hours == 0 ? String(format: "%02d:%02d", minutes, tail)
            : String(format: "%d:%02d:%02d", hours, minutes, tail)
    }

    var compactTime: String {
        guard let seconds = remaining else { return "" }
        let minutes = (seconds + 59) / 60
        if minutes >= 1440 { return "\(minutes / 1440)d \(minutes / 60 % 24)h" }
        if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
        return "\(minutes)m"
    }

    private func tickDelay() -> TimeInterval? {
        guard let session else { return nil }
        if let end = session.deadline {
            // Check exact expiry; the closed menu doesn’t need second-by-second UI updates.
            return max(0.05, min(menuVisible ? 1 : 5, end - now()))
        }
        return session.pluggedInOnly ? 5 : nil
    }

    private func finish(_ detail: String?, completedNaturally: Bool = false) {
        clockTask?.cancel()
        clockTask = nil
        powerObservationID = nil
        stopObservingPower?()
        stopObservingPower = nil
        if let wakeObservation { NSWorkspace.shared.notificationCenter.removeObserver(wakeObservation) }
        wakeObservation = nil
        lease?.release()
        lease = nil
        session = nil
        remaining = nil
        finishedNaturally = completedNaturally
        finishedCheckmark = completedNaturally && menuVisible ? ElephantoCheckmarkCue() : nil
        notice = detail
    }

    private nonisolated static func continuousSeconds() -> TimeInterval {
        let parts = origin.duration(to: .now).components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
    private nonisolated static let origin = ContinuousClock.now

    private nonisolated static func isOnAC() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == "AC Power"
    }

    private final class PowerChangeContext {
        let report: () -> Void
        init(_ report: @escaping () -> Void) { self.report = report }
    }

    private nonisolated static func watchPower(_ report: @escaping () -> Void) -> (() -> Void)? {
        let context = PowerChangeContext(report)
        guard let source = IOPSCreateLimitedPowerNotification({ pointer in
            guard let pointer else { return }
            let context = Unmanaged<PowerChangeContext>.fromOpaque(pointer).takeUnretainedValue()
            context.report()
        }, Unmanaged.passUnretained(context).toOpaque())?.takeRetainedValue() else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return {
            // Keep the callback context alive until the run loop source is invalidated.
            withExtendedLifetime(context) { CFRunLoopSourceInvalidate(source) }
        }
    }

    private nonisolated static func acquirePower(_ mode: ElephantoAwakeMode, _ duration: Int?) -> PowerLease? {
        var identifiers: [IOPMAssertionID] = []
        let name = "Elephanto Caffeinate Mac" as CFString
        // IOPMLib.h constants: TimeoutActionTurnOff keeps ownership until our
        // one release, even if power management expires the assertion first.
        let timeoutAction = "TimeoutActionTurnOff" as CFString
        let timeoutKey = "TimeoutSeconds" as CFString
        let timeoutStart = continuousSeconds()
        for assertion in mode.assertions {
            var id: IOPMAssertionID = 0
            let result: IOReturn
            if let duration {
                let remaining = Double(duration) - (continuousSeconds() - timeoutStart)
                guard remaining > 0 else {
                    for owned in identifiers { IOPMAssertionRelease(owned) }
                    return nil
                }
                result = IOPMAssertionCreateWithDescription(assertion as CFString, name, nil, nil, nil,
                    remaining, timeoutAction, &id)
            } else {
                result = IOPMAssertionCreateWithName(assertion as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn), name, &id)
            }
            guard result == kIOReturnSuccess else {
                for owned in identifiers { IOPMAssertionRelease(owned) }
                return nil
            }
            identifiers.append(id)
        }
        let owned = identifiers
        return PowerLease(release: { for id in owned { IOPMAssertionRelease(id) } }, rearm: { timeout in
            let begin = continuousSeconds()
            for id in owned {
                let remaining = timeout - (continuousSeconds() - begin)
                guard remaining > 0,
                      IOPMAssertionSetProperty(id, timeoutKey, NSNumber(value: remaining)) == kIOReturnSuccess
                else { return false }
            }
            return true
        })
    }
}

/// A single monochrome template preserves the existing status item, including
/// its appearance when macOS changes menu bar contrast.
struct ElephantoCaffeinateStatusLabel: View {
    @ObservedObject var awake: ElephantoCaffeinate
    @AppStorage("elephantoCaffeinateShowTime") private var showTime = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder var body: some View {
        if awake.session == nil {
            Image("ElephantoMenuBarMark").elephantoMenuGlyph().accessibilityLabel("Elephanto")
        } else if showTime, let remaining = awake.remaining {
            let text = awake.compactTime
            HStack(spacing: 4) {
                Image(nsImage: Self.statusIcon(fraction: awake.fraction)).elephantoMenuGlyph().accessibilityHidden(true)
                Text(text)
                    .font(.system(size: 11, weight: .semibold)).monospacedDigit().fixedSize()
                    .modifier(ElephantoMenuDigitRoll(value: Double(remaining), countsDown: true,
                        enabled: !reduceMotion, change: [text]))
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Elephanto, Caffeinate active, \(text) remaining")
        } else {
            Image(nsImage: Self.statusIcon(fraction: awake.fraction)).elephantoMenuGlyph()
                .accessibilityLabel(awake.remaining == nil
                    ? "Elephanto, Caffeinate active until stopped"
                    : "Elephanto, Caffeinate active, \(awake.compactTime) remaining")
        }
    }

    @MainActor static func statusIcon(fraction: Double?) -> NSImage {
        let mark = NSImage(named: "ElephantoMenuBarMark")
        let image = NSImage(size: NSSize(width: 19, height: 19),
                           flipped: false) { _ in
            if let fraction {
                mark?.draw(in: NSRect(x: 4, y: 4, width: 11, height: 11))
                let center = NSPoint(x: 9.5, y: 9.5)
                let track = NSBezierPath(ovalIn: NSRect(x: 1.25, y: 1.25, width: 16.5, height: 16.5))
                track.lineWidth = 1
                NSColor.black.withAlphaComponent(0.25).setStroke()
                track.stroke()
                let ring = NSBezierPath()
                ring.appendArc(withCenter: center, radius: 8.25, startAngle: 90,
                               endAngle: 90 - 360 * fraction, clockwise: true)
                ring.lineWidth = 1.4
                ring.lineCapStyle = .round
                NSColor.black.setStroke()
                ring.stroke()
            } else {
                mark?.draw(in: NSRect(x: 0, y: 3.5, width: 15, height: 15))
                // A monochrome infinity badge denotes “Until I stop it.”
                // It remains distinct from the timed ring, even at menu-bar size.
                let badge = NSBezierPath()
                badge.move(to: NSPoint(x: 14.2, y: 3))
                badge.curve(to: NSPoint(x: 10, y: 3), controlPoint1: NSPoint(x: 11.9, y: 6.8),
                            controlPoint2: NSPoint(x: 10, y: 5.1))
                badge.curve(to: NSPoint(x: 14.2, y: 3), controlPoint1: NSPoint(x: 10, y: 0.9),
                            controlPoint2: NSPoint(x: 11.9, y: -0.8))
                badge.curve(to: NSPoint(x: 18.4, y: 3), controlPoint1: NSPoint(x: 16.5, y: 6.8),
                            controlPoint2: NSPoint(x: 18.4, y: 5.1))
                badge.curve(to: NSPoint(x: 14.2, y: 3), controlPoint1: NSPoint(x: 18.4, y: 0.9),
                            controlPoint2: NSPoint(x: 16.5, y: -0.8))
                badge.lineWidth = 1.15
                badge.lineCapStyle = .round
                NSColor.black.setStroke()
                badge.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// Fill and center the native menu's actual label, not just a painted surround.
struct ElephantoCaffeinateModePicker: View {
    @Binding var mode: ElephantoAwakeMode
    let accent: Color
    let tint: Color

    var body: some View {
        Menu {
            ForEach(ElephantoAwakeMode.allCases) { item in
                Button { mode = item } label: {
                    if mode == item { Label(item.title, systemImage: "checkmark") }
                    else { Text(item.title) }
                }
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: Self.icon(for: mode)).elephantoMenuGlyph(cue: Self.icon(for: mode), hover: true).accessibilityHidden(true)
                Text(mode.title).lineLimit(1)
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(accent)
            .frame(maxWidth: .infinity, minHeight: 34)
            .contentShape(Rectangle())
            .background(NativeLayoutMarker("elephanto-caffeinate-mode-label"))
        }
        .menuStyle(.borderlessButton)
        // The native Menu projects one label image and its title. Let AppKit draw the caret.
        .menuIndicator(.visible)
        .controlSize(.large)
        .frame(maxWidth: .infinity, minHeight: 34)
        .background(tint, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityIdentifier("elephanto-caffeinate-mode")
        .accessibilityLabel("What stays awake")
        .accessibilityValue(mode.title)
    }

    static func icon(for mode: ElephantoAwakeMode) -> String {
        switch mode {
        case .mac: "laptopcomputer"
        case .display: "display"
        case .disks: "externaldrive"
        }
    }
}

/// Brighter setup text over translucent Dark materials; leave Light and the running timer alone.
struct ElephantoCaffeinateSetupPalette {
    let scheme: ColorScheme
    let ink: Color
    let accent: Color

    var secondary: Color {
        scheme == .dark ? Color(red: 0.88, green: 0.93, blue: 1) : ink
    }

    var control: Color {
        scheme == .dark ? Color(red: 0.95, green: 0.98, blue: 1) : accent
    }
}

/// Reject the entire edit instead of turning a mixed or oversized paste into
/// a different valid timer. The seven-day limit remains enforced by duration().
enum ElephantoTimerEditIssue: Equatable {
    case digitsOnly, tooManyDigits, exceedsUnit

    func message(for unit: ElephantoAwakeUnit, retainedDays: Int? = nil) -> String {
        if self == .exceedsUnit, unit == .days, let retainedDays {
            let amount = retainedDays == 1 ? "1 day" : "\(retainedDays) days"
            return "Maximum 7 days. Still set to " + amount + "."
        }
        let range = "Enter 1–\(unit.maximum.formatted()) \(unit.rawValue.lowercased())."
        switch self {
        case .digitsOnly: return "Use digits only. " + range
        case .tooManyDigits, .exceedsUnit: return range
        }
    }
}

final class ElephantoTimerInputFormatter: Formatter {
    var onRejected: ((ElephantoTimerEditIssue) -> Void)?
    var unit: ElephantoAwakeUnit = .minutes

    static let maximumDigits = String(ElephantoCaffeinate.longestDuration / ElephantoAwakeUnit.minutes.seconds).count

    static func accepts(_ text: String) -> Bool {
        rejection(for: text) == nil
    }

    static func rejection(for text: String, unit: ElephantoAwakeUnit? = nil) -> ElephantoTimerEditIssue? {
        let bytes = text.utf8.prefix(maximumDigits + 1)
        if bytes.count > maximumDigits { return .tooManyDigits }
        if !bytes.allSatisfy({ (48...57).contains($0) }) { return .digitsOnly }
        if unit == .days, let amount = Int(text), amount > ElephantoAwakeUnit.days.maximum { return .exceedsUnit }
        return nil
    }

    override func string(for obj: Any?) -> String? { obj as? String }

    override func getObjectValue(_ obj: AutoreleasingUnsafeMutablePointer<AnyObject?>?,
                                 for string: String,
                                 errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        guard Self.rejection(for: string, unit: unit) == nil else { return false }
        obj?.pointee = string as NSString
        return true
    }

    override func isPartialStringValid(_ partialStringPtr: AutoreleasingUnsafeMutablePointer<NSString>,
        proposedSelectedRange: NSRangePointer?, originalString: String,
        originalSelectedRange: NSRange,
        errorDescription: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        guard let issue = Self.rejection(for: partialStringPtr.pointee as String, unit: unit) else { return true }
        // AppKit can ignore replacement pointers for a successful edit.
        // Reject unconditionally; the callback is presentation feedback only.
        proposedSelectedRange?.pointee = originalSelectedRange
        onRejected?(issue)
        return false
    }
}

private struct ElephantoTimerDurationField: NSViewRepresentable {
    @Binding var value: String
    @Binding var focused: Bool
    let unit: ElephantoAwakeUnit
    let onRejected: (ElephantoTimerEditIssue) -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var value: Binding<String>
        var focused: Binding<Bool>
        var onRejected: (ElephantoTimerEditIssue) -> Void
        init(_ value: Binding<String>, focused: Binding<Bool>, onRejected: @escaping (ElephantoTimerEditIssue) -> Void) {
            self.value = value
            self.focused = focused
            self.onRejected = onRejected
        }
        func controlTextDidBeginEditing(_ notification: Notification) { focused.wrappedValue = true }
        func controlTextDidEndEditing(_ notification: Notification) { focused.wrappedValue = false }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            let editor = field.currentEditor()
            let edit = editor?.string ?? field.stringValue
            let unit = (field.formatter as? ElephantoTimerInputFormatter)?.unit
            if let issue = ElephantoTimerInputFormatter.rejection(for: edit, unit: unit) {
                // Also protect the live field editor from an IME or another
                // editing route that arrives without formatter validation.
                let prior = value.wrappedValue
                if let editor {
                    let location = min(editor.selectedRange.location, prior.utf16.count)
                    editor.string = prior
                    editor.selectedRange = NSRange(location: location, length: 0)
                }
                field.stringValue = prior
                onRejected(issue)
                return
            }
            value.wrappedValue = edit
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator($value, focused: $focused, onRejected: onRejected)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.alignment = .center
        field.font = .monospacedSystemFont(ofSize: 14, weight: .semibold)
        field.textColor = .labelColor
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.focusRingType = .none
        let formatter = ElephantoTimerInputFormatter()
        formatter.unit = unit
        formatter.onRejected = { [weak coordinator = context.coordinator] issue in
            DispatchQueue.main.async { [weak coordinator] in coordinator?.onRejected(issue) }
        }
        field.formatter = formatter
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Timer duration")
        field.setAccessibilityIdentifier("elephanto-caffeinate-duration")
        field.stringValue = value
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.value = $value
        context.coordinator.focused = $focused
        context.coordinator.onRejected = onRejected
        (field.formatter as? ElephantoTimerInputFormatter)?.unit = unit
        guard field.stringValue != value else { return }
        field.stringValue = value
        if let editor = field.currentEditor(), editor.string != value {
            editor.string = value
            editor.selectedRange = NSRange(location: value.utf16.count, length: 0)
        }
    }
}

struct ElephantoCaffeinatePanel: View {
    @ObservedObject var awake: ElephantoCaffeinate
    let ink: Color
    let tint: Color
    let back: () -> Void
    @AppStorage("elephantoCaffeinateShowTime") private var showTime = false
    @State private var mode: ElephantoAwakeMode = .mac
    @State private var value = "45"
    @State private var unit: ElephantoAwakeUnit = .minutes
    @State private var timerFocused = false
    @State private var timerRejectedEdit: ElephantoTimerEditIssue?
    @State private var timerShake: Double = 0
    @State private var lastTimerCue: TimeInterval = -.infinity
    private var timerMotion = ElephantoMotion()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.layoutDirection) private var layoutDirection
    @AppStorage(ElephantoAccentTheme.preferenceKey) private var accentPreference = ElephantoAccentTheme.blue.rawValue
    @State private var optionsExpanded = false
    @AppStorage("elephantoCaffeinateOpenEndedACOnly") private var indefinitePluggedInOnly = true
    @AppStorage("elephantoCaffeinateTimedACOnly") private var pluggedInOnly = false
    @State private var confirmIndefinite = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Caffeinate Mac").font(.system(size: 14, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                        .padding(.trailing, 26)
                        .background(alignment: .leading) {
                            NativeLayoutMarker("elephanto-caffeinate-header-title")
                        }
                    if awake.session == nil {
                        Text("Keep your Mac awake for a set time.")
                            .font(.system(size: 11))
                            .foregroundStyle(setupPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .background(NativeLayoutMarker("elephanto-caffeinate-header-subtitle"))
                    }
                }
                .padding(.leading, 40)
                .padding(.top, 1)
                .frame(maxWidth: .infinity, minHeight: 29, alignment: .topLeading)

                KeyboardButton(action: back) {
                    Image(systemName: "chevron.left").elephantoMenuGlyph(hover: true)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .background(NativeLayoutMarker("elephanto-caffeinate-header-back-glyph"))
                        .frame(width: 32, height: 29)
                        .background(headerControlFill, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Back to Elephanto")
                .buttonStyle(.plain)

                Image(systemName: awake.session == nil ? "cup.and.saucer" : "cup.and.saucer.fill")
                    .elephantoMenuGlyph(cue: awake.session == nil ? "idle" : "active")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(linkInk)
                    .background(NativeLayoutMarker("elephanto-caffeinate-header-cup"))
                    .offset(y: -3)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            .background(NativeLayoutMarker("elephanto-caffeinate-header"))
            if let session = awake.session {
                active(session)
            } else {
                setup
            }
            if let notice = awake.notice {
                HStack(alignment: .top, spacing: 5) {
                    if awake.finishedNaturally {
                        ElephantoDrawnCheckmark(size: 12, ink: green, cue: awake.finishedCheckmark, inVisibleMenu: true)
                    }
                    Text(notice).font(.caption).foregroundStyle(ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .disabled(confirmIndefinite)
        .accessibilityHidden(confirmIndefinite)
        .blur(radius: confirmIndefinite && !reduceTransparency ? 4 : 0)
        .overlay {
            if confirmIndefinite {
                ZStack {
                    Rectangle().fill(.black.opacity(reduceTransparency ? 0.40 : (scheme == .dark ? 0.25 : 0.12)))
                        .padding(-ElephantoMenuLayout.panelInset)
                        .accessibilityHidden(true)
                    indefiniteConfirmation
                        .padding(.horizontal, 5)
                }
            }
        }
        .lineLimit(nil)
        .accessibilityIdentifier("elephanto-caffeinate")
        .environment(\.elephantoControlSoundOnActivation, false)
        .environment(\.elephantoMenuHover, true)
        .task { awake.refresh() }
    }

    /// The confirmation stays within the status popover instead of using an
    /// independently sized system alert. The underlying controls stay inert.
    private var indefiniteConfirmation: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "cup.and.saucer").elephantoMenuGlyph()
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(linkInk)
                    .frame(width: 22, height: 22)
                    .background(NativeLayoutMarker("elephanto-caffeinate-confirm-icon"))
                    .accessibilityHidden(true)
                Text("Keep your Mac awake?")
                    .font(.system(size: 13, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(indefinitePluggedInOnly
                 ? "Your Mac will stay awake until you stop Caffeinate or unplug it."
                 : "Your Mac will stay awake until you stop Caffeinate. This can drain your battery faster when unplugged.")
                .font(.system(size: 12))
                .foregroundStyle(setupPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                KeyboardButton(role: .cancel) { confirmIndefinite = false } label: {
                    confirmationAction("Cancel", fill: headerControlFill, ink: .primary)
                }
                .accessibilityLabel("Cancel")
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                KeyboardButton {
                    guard confirmIndefinite else { return }
                    confirmIndefinite = false
                    guard awake.session == nil else { return }
                    awake.start(mode: mode, duration: nil, pluggedInOnly: indefinitePluggedInOnly)
                } label: {
                    confirmationAction("Keep Awake", fill: actionFill, ink: theme.onFill(for: scheme))
                }
                .accessibilityLabel("Keep Awake")
                .buttonStyle(.plain)
            }
            .background(NativeLayoutMarker("elephanto-caffeinate-confirm-actions"))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 15)
                .fill(scheme == .dark ? Color(red: 0.17, green: 0.20, blue: 0.26) : Color(red: 0.97, green: 0.98, blue: 1))
                .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(hairline, lineWidth: 1))
                .shadow(color: .black.opacity(0.18), radius: 9, y: 4)
        }
        .onExitCommand { confirmIndefinite = false }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("elephanto-caffeinate-confirm-indefinite")
        .background(NativeLayoutMarker("elephanto-caffeinate-confirm-card"))
    }

    private func confirmationAction(_ label: String, fill: Color, ink: Color) -> some View {
        Text(label)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(ink)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(fill, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
    }

    private var accent: Color {
        scheme == .dark ? Color(red: 0.55, green: 0.73, blue: 1) : Color(red: 0.13, green: 0.32, blue: 0.70)
    }
    private var theme: ElephantoAccentTheme { .resolved(accentPreference) }
    private var setupAccent: Color {
        theme == .lime ? theme.border(for: scheme)
            : scheme == .dark ? Color(red: 0.42, green: 0.53, blue: 0.98) : accent
    }
    private var actionFill: Color {
        theme == .lime ? theme.fill(for: scheme)
            : scheme == .dark ? Color(red: 0.25, green: 0.31, blue: 0.73) : Color(red: 0.14, green: 0.33, blue: 0.75)
    }
    private var linkInk: Color {
        theme == .lime ? theme.foreground(for: scheme) : accent
    }
    private var setupSurface: Color {
        scheme == .dark ? Color(red: 0.17, green: 0.20, blue: 0.30) : tint
    }
    private var headerControlFill: Color {
        scheme == .dark ? Color.white.opacity(0.10) : tint
    }
    private var selectedUnitFill: Color {
        if theme == .lime { return theme.fill(for: scheme).opacity(scheme == .dark ? 0.26 : 0.24) }
        return scheme == .dark ? Color(red: 0.30, green: 0.35, blue: 0.52) : Color.white
    }
    private var green: Color {
        scheme == .dark ? Color(red: 0.57, green: 0.87, blue: 0.73) : Color(red: 0.12, green: 0.38, blue: 0.30)
    }
    private var red: Color {
        scheme == .dark ? Color(red: 1, green: 0.62, blue: 0.66) : Color(red: 0.67, green: 0.20, blue: 0.25)
    }
    private var hairline: Color { ink.opacity(0.25) }

    private var setupPalette: ElephantoCaffeinateSetupPalette {
        ElephantoCaffeinateSetupPalette(scheme: scheme, ink: ink, accent: accent)
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 11) {
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                sectionLabel("QUICK TIMERS", color: setupPalette.secondary)
                HStack(spacing: 6) {
                    preset("15 min", amount: "15", unit: .minutes)
                    preset("1 hr", amount: "1", unit: .hours)
                    preset("1 day", amount: "1", unit: .days)
                }
                .background(NativeLayoutMarker("elephanto-caffeinate-presets"))
            }
            VStack(alignment: .leading, spacing: 6) {
                sectionLabel("CUSTOM TIMER", color: setupPalette.secondary)
                HStack(spacing: 6) {
                    ElephantoTimerDurationField(value: Binding(get: { value }, set: { edited in
                        guard edited != value else { return }
                        timerRejectedEdit = nil
                        value = edited
                        if isOverTimerLimit { signalTimerRejection() }
                    }), focused: $timerFocused, unit: unit) { issue in
                        timerRejectedEdit = issue
                        signalTimerRejection()
                    }
                        .frame(height: 21)
                        .padding(.horizontal, 4)
                        .frame(width: 54, height: 34)
                        .clipped()
                        .background(headerControlFill.opacity(0.34), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(timerShowsBlockingWarning ? .orange : setupAccent,
                                          lineWidth: timerFocused || timerShowsBlockingWarning ? 1.5 : 1)
                            .elephantoHoverAdornment(inMenu: true)
                            .allowsHitTesting(false))
                        .overlay {
                            if value.isEmpty {
                                Text("0").font(.system(size: 14, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(setupPalette.secondary)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        .background(NativeLayoutMarker("elephanto-caffeinate-duration-field"))
                        .modifier(SecureInputRejectionShake(progress: timerShake, enabled: animateTimerFeedback))
                    unitSegments
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                sectionLabel("WHAT STAYS AWAKE", color: setupPalette.secondary)
                ElephantoCaffeinateModePicker(mode: $mode, accent: .primary, tint: setupSurface)
                    .background(NativeLayoutMarker("elephanto-caffeinate-mode-row"))
                Text(mode.detail).font(.caption).foregroundStyle(setupPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            KeyboardButton {
                guard let seconds = startSeconds else { return }
                awake.start(mode: mode, duration: seconds, pluggedInOnly: pluggedInOnly)
            } label: {
                Label(startTitle, systemImage: "play.fill")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(theme.onFill(for: scheme))
                    .frame(maxWidth: .infinity).frame(height: 36)
                    .background(actionFill, in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                    .opacity(startSeconds == nil ? 0.55 : 1)
            }
            .accessibilityLabel(startTitle)
            .buttonStyle(.plain)
            .disabled(startSeconds == nil)
            .accessibilityIdentifier("elephanto-caffeinate-start")
            .background(NativeLayoutMarker("elephanto-caffeinate-start-row"))
            if let issue = timerIssue {
                let retainedDays = unit == .days ? startSeconds.map { $0 / unit.seconds } : nil
                Label { Text(issue.message(for: unit, retainedDays: retainedDays)) } icon: {
                    Image(systemName: "exclamationmark.triangle").elephantoMenuGlyph()
                }
                    .font(.caption).foregroundStyle(setupPalette.secondary)
                    .elephantoInlineNoticeSurface(.caution, radius: 4, horizontalPaintOutset: 2)
                    .accessibilityIdentifier("elephanto-caffeinate-duration-warning")
            } else if startSeconds == nil {
                Text("Enter a duration from 1 minute to 7 days.")
                    .font(.caption).foregroundStyle(setupPalette.secondary)
            }
            HStack {
                KeyboardButton { confirmIndefinite = true } label: {
                    Text("Until I stop it…").font(.caption.weight(.semibold)).foregroundStyle(linkInk)
                        .frame(minHeight: 26)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Until I stop it…")
                .buttonStyle(.plain)
                Spacer(minLength: 4)
                KeyboardButton { optionsExpanded.toggle() } label: {
                    Label { Text("Options") } icon: {
                        Image(systemName: optionsExpanded ? "chevron.up" : "chevron.down")
                            .elephantoMenuGlyph(cue: optionsExpanded ? "expanded" : "collapsed", hover: true)
                    }
                        .font(.caption.weight(.medium)).foregroundStyle(setupPalette.secondary)
                        .frame(minHeight: 26)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Options")
                .buttonStyle(.plain)
                .accessibilityValue(optionsExpanded ? "Expanded" : "Collapsed")
            }
            .background(NativeLayoutMarker("elephanto-caffeinate-footer"))
            if optionsExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Timers only when plugged in", isOn: $pluggedInOnly)
                    Toggle("Open-ended only when plugged in", isOn: $indefinitePluggedInOnly)
                    Toggle("Show time in menu bar", isOn: $showTime)
                }.font(.caption)
                .background(NativeLayoutMarker("elephanto-caffeinate-options"))
            }
        }
    }

    private var unitSegments: some View {
        HStack(spacing: 1) {
            ForEach(ElephantoAwakeUnit.allCases) { option in
                KeyboardButton { selectTimerUnit(option) } label: {
                    let selected = unit == option
                    Text(option.rawValue).font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(selected ? Color.primary : setupPalette.secondary)
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(option.rawValue)
                .onHorizontalMove { changeUnit(by: $0) }
                .buttonStyle(.plain)
                .accessibilityAddTraits(unit == option ? .isSelected : [])
                .background(NativeLayoutMarker("elephanto-caffeinate-unit-\(option.rawValue)"))
            }
        }
        .background {
            GeometryReader { geometry in
                let width = max(0, (geometry.size.width - 2) / 3)
                let index = ElephantoAwakeUnit.allCases.firstIndex(of: unit) ?? 0
                let direction: CGFloat = layoutDirection == .rightToLeft ? -1 : 1
                RoundedRectangle(cornerRadius: 6)
                    .fill(selectedUnitFill)
                    .frame(width: width, height: geometry.size.height)
                    .background(NativeLayoutMarker("elephanto-caffeinate-unit-highlight"))
                    .offset(x: direction * CGFloat(index) * (width + 1))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .animation(animateTimerFeedback ? .interactiveSpring(response: 0.24, dampingFraction: 1) : nil, value: unit)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .padding(3)
        .background(setupSurface, in: RoundedRectangle(cornerRadius: 8))
        .onMoveCommand { move in
            if move == .left { changeUnit(by: -1) }
            if move == .right { changeUnit(by: 1) }
        }
        .background(NativeLayoutMarker("elephanto-caffeinate-segments"))
    }

    private func changeUnit(by step: Int) {
        let units = ElephantoAwakeUnit.allCases
        guard let index = units.firstIndex(of: unit) else { return }
        let next = index + (layoutDirection == .rightToLeft ? -step : step)
        guard units.indices.contains(next) else { return }
        selectTimerUnit(units[next])
    }

    private var animateTimerFeedback: Bool {
        timerMotion.feedbackEnabled(inVisibleMenu: awake.menuVisible)
    }

    private var isOverTimerLimit: Bool { (Int(value) ?? 0) > unit.maximum }

    private var timerIssue: ElephantoTimerEditIssue? {
        timerRejectedEdit ?? (isOverTimerLimit ? .exceedsUnit : nil)
    }

    private var startSeconds: Int? {
        ElephantoCaffeinate.startDuration(value, unit, after: timerIssue)
    }

    private var timerShowsBlockingWarning: Bool {
        timerIssue != nil && startSeconds == nil
    }

    private func selectTimerUnit(_ option: ElephantoAwakeUnit) {
        guard unit != option else { return }
        timerRejectedEdit = nil
        unit = option
        if isOverTimerLimit {
            if option == .days {
                // A duration in another unit must not become an invalid or
                // silently clamped number of days when the unit changes.
                value = ""
                timerRejectedEdit = .exceedsUnit
            }
            signalTimerRejection()
        }
    }

    private func signalTimerRejection() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastTimerCue >= 0.3 else { return }
        lastTimerCue = now
        ElephantoSoundPlayer.playInputRejection()
        guard animateTimerFeedback else { return }
        withAnimation(SecureInputRejectionShake.animation) { timerShake += 1 }
    }

    private func active(_ session: ElephantoCaffeinate.Session) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(session.deadline == nil ? "CAFFEINATE ACTIVE" : "TIMER RUNNING")
                        .font(.system(size: 9, weight: .semibold)).tracking(0.55)
                        .foregroundStyle(green)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(green.opacity(0.13), in: Capsule())
                    Spacer()
                    Image(systemName: "timer").elephantoMenuGlyph().foregroundStyle(green)
                }
                if let fraction = awake.fraction, let remaining = awake.remaining {
                    Text(awake.countdown)
                        .modifier(ElephantoMenuDigitRoll(value: Double(remaining), countsDown: true,
                            enabled: !reduceMotion, change: [awake.countdown]))
                        .font(.system(size: 31, weight: .semibold)).monospacedDigit()
                        .accessibilityLabel("\(awake.compactTime) remaining")
                    Text(endLabel(remaining)).font(.caption).foregroundStyle(ink)
                    GeometryReader { bounds in
                        Capsule().fill(accent.opacity(0.17)).overlay(alignment: .leading) {
                            Capsule().fill(accent).frame(width: bounds.size.width * fraction)
                        }
                    }
                    .frame(height: 5)
                    .accessibilityLabel("Caffeinate time remaining")
                    .accessibilityValue("\(awake.compactTime)")
                } else {
                    Text("Until you stop it").font(.title3.weight(.semibold))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(10).background(tint, in: RoundedRectangle(cornerRadius: 9))
            HStack(spacing: 7) {
                if session.deadline != nil {
                    secondaryButton("15 min", symbol: "plus", color: accent) { awake.extend15() }
                        .disabled(!awake.canExtend)
                        .opacity(awake.canExtend ? 1 : 0.5)
                }
                secondaryButton("Stop timer", symbol: "stop.fill", color: red) { awake.stop() }
            }
            .background(NativeLayoutMarker("elephanto-caffeinate-timer-controls"))
            activeModeFooter(session)
        }
    }

    private func activeModeFooter(_ session: ElephantoCaffeinate.Session) -> some View {
        let copy = session.mode.activeModeCopy
        let iconWidth: CGFloat = 22
        let spacing: CGFloat = 8
        let marker = "elephanto-caffeinate-active-mode"
        return VStack(alignment: .leading, spacing: 7) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: spacing) {
                    Image(systemName: ElephantoCaffeinateModePicker.icon(for: session.mode))
                        .elephantoMenuGlyph().font(.system(size: 16, weight: .medium))
                        .foregroundStyle(accent)
                        .frame(width: iconWidth)
                        .accessibilityHidden(true)
                        .background(NativeLayoutMarker(marker + "-icon"))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(copy.title).font(.callout.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .background(NativeLayoutMarker(marker + "-title-" + session.mode.rawValue))
                        Text(copy.detail).font(.caption).foregroundStyle(ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .background(NativeLayoutMarker(marker + "-copy"))
                }
                if session.pluggedInOnly {
                    Text("Plugged-in only. Stops when unplugged.")
                        .font(.caption).foregroundStyle(ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, iconWidth + spacing)
                        .background(NativeLayoutMarker(marker + "-ac-only"))
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(marker)

            Text("Normal sleep settings resume when Caffeinate stops.")
                .font(.caption).foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)
                .background(NativeLayoutMarker(marker + "-resume"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativeLayoutMarker(marker + "-footer"))
    }

    private func sectionLabel(_ value: String, color: Color? = nil) -> some View {
        Text(value).font(.system(size: 9.5, weight: .semibold)).tracking(1.05).foregroundStyle(color ?? ink)
            .accessibilityAddTraits(.isHeader)
    }

    private func preset(_ title: String, amount: String, unit: ElephantoAwakeUnit) -> some View {
        KeyboardButton { timerRejectedEdit = nil; value = amount; self.unit = unit } label: {
            Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.primary)
                .frame(maxWidth: .infinity).frame(height: 34)
                .background(setupSurface, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .buttonStyle(.plain)
        .background(NativeLayoutMarker("elephanto-caffeinate-preset-\(unit.rawValue)"))
    }

    private func secondaryButton(_ title: String, symbol: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label { Text(title) } icon: { Image(systemName: symbol).elephantoMenuGlyph(hover: true) }
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(color)
                .frame(maxWidth: .infinity).frame(height: 32)
                .background(tint.opacity(0.60), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(hairline, lineWidth: 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var startTitle: String {
        guard let seconds = startSeconds else { return "Start timer" }
        let singular: String
        switch unit {
        case .minutes: singular = "minute"
        case .hours: singular = "hour"
        case .days: singular = "day"
        }
        return "Start \(seconds / unit.seconds)-\(singular) timer"
    }

    private func endLabel(_ seconds: Int) -> String {
        let end = Date().addingTimeInterval(TimeInterval(seconds))
        let label = end.formatted(date: seconds >= 86400 ? .abbreviated : .omitted, time: .shortened)
        return "Remaining · Ends \(seconds >= 86400 ? "" : "at ")\(label)"
    }
}
