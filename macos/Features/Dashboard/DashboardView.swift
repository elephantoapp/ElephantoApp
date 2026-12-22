import SwiftUI
import Foundation
import AppKit
import Darwin

extension RemindersContentView {
    var dashboardSourceAccessGroups: [DashboardSourceAccessGroup] {
        let inputs = controller.dashboardInputs.filter {
            isPlanVisibleInPresentation(id: $0.request.schedule.id)
        }
        let states = Dictionary(uniqueKeysWithValues: inputs.map {
            ($0.request.schedule.id, dashboardOverview.observation(for: $0)?.snapshot.states ?? [])
        })
        return DashboardSourceAccessGroup.make(inputs: inputs, statesByPlanID: states,
            holds: controller.protectedFolderAccessHolds, selected: controller.savedSourceAccessIncident)
    }

    @ViewBuilder var dashboardSourceAccessNotices: some View {
        let groups = dashboardSourceAccessGroups
        if !groups.isEmpty {
            let count = Set(groups.flatMap(\.planIDs)).count
            let folders = groups.count == 1
                ? URL(fileURLWithPath: groups[0].sourcePath).lastPathComponent : "\(groups.count) Source folders"
            SourceAccessWarningSurface {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 7) {
                        Text("Source access required").font(ElephantoTypography.rowTitle)
                        ElephantoInfoHelp(text: groups.map { $0.sourcePath + "\n" + $0.diagnostic }.joined(separator: "\n\n"),
                            label: "Source access details")
                    }
                    Text("\(count) \(count == 1 ? "plan needs" : "plans need") access to \(folders). Review a plan, allow access in macOS Settings, then retry.")
                        .font(ElephantoTypography.supporting).foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 7) {
                            SourceAccessFolderRow(path: group.sourcePath, label: nil)
                            SourceAccessActionLayout {
                                ForEach(Array(zip(group.planIDs, group.planNames)), id: \.0) { id, name in
                                    KeyboardButton("Review " + name, systemImage: "eye") {
                                        guard !controller.isWorking, controller.selectSchedule(id: id) else { return }
                                        selection = .elephantoPlan
                                    }
                                    .buttonStyle(ElephantoUtilityButtonStyle(tint: .blue, controlHeight: 28))
                                    .fixedSize(horizontal: true, vertical: false)
                                    .elephantoKeyboardFocusable().keyboardControlLabel("Review source access for " + name)
                                    .quickHelp("Review the saved plan using " + group.sourcePath + ". Unsaved edits require confirmation before switching plans.")
                                }
                            }
                        }
                    }
                }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .contain).accessibilityIdentifier("DashboardSourceAccessNotice")
        }
    }

    func dashboardBackgroundServiceNotice(_ reason: BackupFailureReason) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 21, weight: .medium)).foregroundStyle(.orange)
                .frame(width: 38, height: 38)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text(reason.title).font(ElephantoTypography.rowTitle)
                    ElephantoInfoHelp(text: reason.detail + "\n\n" + reason.recovery,
                        label: "Background service details")
                }
                Text(dashboardServiceStatusCopy(reason)).font(ElephantoTypography.supporting)
                    .foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)
                    .background(NativeLayoutMarker("dashboard-service-status-copy"))
                DashboardServiceActionLayout {
                    ForEach([BackupRecoveryAction.serviceSettings, .checkService, .openLogs], id: \.rawValue) { action in
                        KeyboardButton(action.title, systemImage: action.icon) {
                            performBackupRecovery(action)
                        }
                        .buttonStyle(DashboardDetailButtonStyle(tint: action == .serviceSettings
                            ? Color(red: 0.66, green: 0.32, blue: 0.08) : .blue,
                            prominent: action == .serviceSettings,
                            tintedBackground: action != .serviceSettings, height: 32))
                        .elephantoKeyboardFocusable().keyboardControlLabel(action.title)
                        .quickHelp(action.hoverHelp)
                        .background(NativeLayoutMarker("dashboard-service-action-" + action.rawValue))
                    }
                }
                .padding(.top, 3)
            }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .elephantoInlineNoticeSurface(.caution, radius: 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("DashboardBackgroundServiceNotice")
    }

    private func dashboardServiceStatusCopy(_ reason: BackupFailureReason) -> String {
        let detail = reason.detail.split(whereSeparator: \.isNewline).joined(separator: " ")
        var cause = detail.components(separatedBy: ". ").first ?? detail
        if cause.count > 150 { cause = String(cause.prefix(147)) + "…" }
        if !cause.hasSuffix(".") && !cause.hasSuffix("…") { cause += "." }
        return cause + " Reopen Elephanto to retry, or allow it in Login Items if macOS asks."
    }
}

/// Groups only confirmed current Source failures. An equal path on a healthy
/// plan does not inherit another plan’s historical incident.
struct DashboardSourceAccessGroup: Identifiable, Equatable {
    let sourcePath: String
    let planIDs: [String]
    let planNames: [String]
    var diagnostic = ""
    var id: String { BackupPaths.destinationIdentity(sourcePath) }

    static func make(inputs: [DashboardInput], statesByPlanID: [String: [BackupController.DestinationBackupState]],
                     holds: [ProtectedFolderAccessStore.Block], selected: SavedSourceAccessIncident?) -> [Self] {
        var groups: [String: [(DashboardInput, String, String)]] = [:]
        for input in inputs {
            let schedule = input.request.schedule, path = schedule.config.source
            guard !path.isEmpty else { continue }
            let identity = BackupPaths.destinationIdentity(path)
            let currentReason = (statesByPlanID[schedule.id] ?? []).filter(\.isCurrent).flatMap {
                [$0.sourceAccessFailure, $0.failureReason].compactMap { $0 }
            }.first { $0.kind == .permission && $0.path.map(BackupPaths.destinationIdentity) == identity }
            let hold = holds.first { $0.source && $0.supersededByRetry != true && $0.contains(path) }
            let selectedFailure = selected.map {
                $0.planID == schedule.id && BackupPaths.destinationIdentity($0.sourcePath) == identity
            } ?? false
            guard currentReason != nil || hold != nil || selectedFailure else { continue }
            let diagnostic = selectedFailure ? (selected?.message ?? "") : (currentReason?.message ?? hold?.detail ?? "")
            groups[identity, default: []].append((input, path, diagnostic))
        }
        return groups.keys.sorted().compactMap { key in
            guard let entries = groups[key], let path = entries.first?.1 else { return nil }
            let unique = Dictionary(entries.map { ($0.0.request.schedule.id, $0.0) }, uniquingKeysWith: { first, _ in first })
            let ordered = unique.values.sorted { $0.request.schedule.id < $1.request.schedule.id }
            return Self(sourcePath: path, planIDs: ordered.map { $0.request.schedule.id }, planNames: ordered.map {
                let source = URL(fileURLWithPath: $0.request.schedule.config.source).lastPathComponent
                let destination = URL(fileURLWithPath: $0.request.schedule.config.target).lastPathComponent
                return ordered.count > 1 && !destination.isEmpty ? destination : source
            }, diagnostic: Set(entries.map { $0.2 }.filter { !$0.isEmpty }).sorted().joined(separator: "\n\n"))
        }
    }
}

/// Keep the primary action and its secondary actions together, wrapping complete
/// labels without distributing spare card width across the buttons.
private struct DashboardServiceActionLayout: Layout {
    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var result: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let secondaryWidth = sizes.dropFirst().reduce(0) { $0 + $1.width } + CGFloat(max(0, sizes.count - 2)) * 8
        for (index, size) in sizes.enumerated() {
            let keepSecondaryTogether = index == 1 && secondaryWidth <= width && x + secondaryWidth > width
            if x > 0 && (x + size.width > width || keepSecondaryTogether) { x = 0; y += rowHeight + 8; rowHeight = 0 }
            result.append(.init(origin: .init(x: x, y: y), size: size))
            x += size.width + 8; rowHeight = max(rowHeight, size.height)
        }
        return result
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rects = frames(width: proposal.width ?? .greatestFiniteMagnitude, subviews: subviews)
        return .init(width: proposal.width ?? (rects.map(\.maxX).max() ?? 0), height: rects.map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let measured = frames(width: bounds.width, subviews: subviews)
        for index in measured.indices {
            subviews[index].place(at: .init(x: bounds.minX + measured[index].minX, y: bounds.minY + measured[index].minY),
                proposal: .init(measured[index].size))
        }
    }
}

/// Presentation preferences only: pinning never changes a plan or its runtime.
enum DashboardPlanPins {
    static let preferenceKey = "dashboardPinnedPlanIDs"
    static func orderedIDs(in encoded: String) -> [String] {
        guard encoded.utf8.count <= 256 * 1024,
              let values = try? JSONDecoder().decode([String].self, from: Data(encoded.utf8)) else { return [] }
        var seen = Set<String>()
        return values.prefix(1000).filter { !$0.isEmpty && $0.utf8.count <= 512 && seen.insert($0).inserted }
    }
    static func ids(in encoded: String) -> Set<String> { Set(orderedIDs(in: encoded)) }
    private static func encode(_ values: [String]) -> String {
        (try? JSONEncoder().encode(values)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
    static func toggling(_ id: String, in encoded: String) -> String {
        guard !id.isEmpty, id.utf8.count <= 512 else { return encoded }
        var values = orderedIDs(in: encoded)
        if values.contains(id) { values.removeAll { $0 == id } }
        else if values.count < 1000 { values.append(id) }
        return encode(values)
    }
    static func ordering(_ order: [String], encoded: String) -> [String] {
        let pins = orderedIDs(in: encoded), available = Set(order), pinned = Set(pins)
        return pins.filter(available.contains) + order.filter { !pinned.contains($0) }
    }
}


/// A pinned plan keeps its status visible without adding another row control.
struct DashboardPinnedIndicator: View {
    let isPinned: Bool
    let planID: String
    let tint: Color
    var body: some View {
        if isPinned {
            Image(systemName: "pin.fill")
                .rotationEffect(.degrees(-30))
                .font(.system(size: 9.8, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 18, height: 14)
                .background(NativeLayoutMarker("dashboard-pinned-indicator-" + planID))
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// A future-archive marker, distinct from a standalone document or security lock.
struct DashboardNextArchiveProtectionIcon: View {
    let status: ArchiveRefreshProtectionStatus
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let badge = status.symbolName {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "archivebox.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 15, height: 13, alignment: .topLeading)
                Image(systemName: badge)
                    .font(.system(size: 5.5, weight: .bold))
                    .frame(width: 7, height: 8)
                    .background(DashboardPalette(colorScheme: colorScheme).cardSurface,
                                in: RoundedRectangle(cornerRadius: 2.0))
            }
            .frame(width: 15, height: 13).clipped().elephantoStaticSymbols()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(status.accessibilityLabel)
            .quickHelp(status.help)
        }
    }
}

/// Dashboard visibility only; saved plan/runtime files are never modified here.
enum DashboardPlanVisibility {
    static let hiddenKey = "dashboardHiddenPlanIDs"
    static let showHiddenKey = "dashboardShowHiddenElephantos"
    static func ids(_ encoded: String) -> Set<String> { DashboardPlanPins.ids(in: encoded) }
    static func encoding(_ ids: Set<String>) -> String {
        let values = ids.filter { !$0.isEmpty && $0.utf8.count <= 512 }.sorted().prefix(1000)
        return (try? JSONEncoder().encode(Array(values))).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
    /// Apply one explicit visibility intent synchronously; runtime state is unrelated.
    static func settingHidden(_ hidden: Bool, id: String, in encoded: String) -> String {
        guard !id.isEmpty, id.utf8.count <= 512 else { return encoded }
        var values = ids(encoded)
        if hidden {
            guard values.contains(id) || values.count < 1000 else { return encoded }
            values.insert(id)
        } else { values.remove(id) }
        return encoding(values)
    }
}

/// Recovery changes Dashboard presentation only; the saved plans remain intact.
struct DashboardHiddenPlansRecoveryRow: View {
    let count: Int
    let width: CGFloat
    let showHidden: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let horizontal = width >= 560
        let layout = horizontal
            ? AnyLayout(HStackLayout(alignment: .center, spacing: 12))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        layout {
            HStack(spacing: 12) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(ElephantoReadableTint(.blue)).frame(width: 24, height: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(count.formatted()) hidden \(count == 1 ? "Elephanto" : "Elephantos")")
                        .elephantoOdometer(Double(count))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DashboardPalette(colorScheme: colorScheme).primaryText)
                    Text(count == 1 ? "Your plan is still saved. Show it here to unhide it."
                        : "Your plans are still saved. Show them here to unhide them.")
                        .font(.system(size: 12)).foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            KeyboardButton(action: showHidden) {
                Label("Show hidden Elephantos", systemImage: "eye")
            }
            .buttonStyle(DashboardDetailButtonStyle(tint: .blue, tintedBackground: true))
            .elephantoKeyboardFocusable()
            .keyboardControlLabel("Show hidden Elephantos on Dashboard")
            .background(NativeLayoutMarker("dashboard-hidden-recovery-action"))
            .frame(maxWidth: horizontal ? nil : .infinity, alignment: .trailing)
        }
        .padding(.horizontal, DashboardTableMetrics.horizontalInset).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativeLayoutMarker("dashboard-hidden-plans-recovery"))
    }
}


enum DashboardPhase: String, CaseIterable, Identifiable, Hashable, Sendable {
    case running, watching, scheduled, attention, paused, stopped, checking
    var id: String { rawValue }
    var title: String {
        switch self {
        case .running: return "Running"
        case .watching: return "Watching"
        case .scheduled: return "Scheduled"
        case .attention: return "Needs attention"
        case .paused: return "Paused"
        case .stopped: return "Stopped"
        case .checking: return "Checking"
        }
    }
    var icon: String {
        switch self {
        case .running: return "arrow.triangle.2.circlepath"
        case .watching: return "checkmark.circle"
        case .scheduled: return "calendar"
        case .attention: return "exclamationmark.triangle"
        case .paused: return "pause.circle.fill"
        case .stopped: return "stop.circle"
        case .checking: return "ellipsis.circle"
        }
    }
    var color: Color {
        switch self {
        case .running, .checking: return .blue
        case .scheduled: return .purple
        case .watching: return .green
        case .attention: return .orange
        case .paused, .stopped: return .secondary
        }
    }

    var symbolColor: Color { self == .stopped ? .red : color }
}

/// Help explains the filter, not a claim that work exists when its badge is zero.
enum DashboardFilterHelp {
    static func text(phase: DashboardPhase?, count: Int, matchingPlans: Int) -> String {
        guard let phase else {
            return "Show all visible saved plans. \(count) \(count == 1 ? "plan" : "plans"), each listed once. A plan with destinations in different states can appear in more than one status filter."
        }
        let meaning: String
        switch phase {
        case .running:
            meaning = "Show destinations with a backup or archive in progress."
        case .watching:
            meaning = "Show Live destinations waiting for source changes, with no transfer running."
        case .scheduled:
            meaning = "Show destinations waiting for a scheduled start, backup or archive."
        case .attention:
            meaning = "Show destinations that need attention. Open the issue to see what needs fixing."
        case .paused:
            meaning = "Show destinations whose automatic backups are paused."
        case .checking:
            meaning = "Show destinations whose latest status is still being checked."
        case .stopped:
            meaning = "Show destinations whose automatic backups are stopped. Saved plans and backup history are kept."
        }
        return meaning + " \(count) backup \(count == 1 ? "destination" : "destinations") in \(matchingPlans) \(matchingPlans == 1 ? "plan" : "plans")."
    }
}

/// Animate only the glyph, inside its unchanged row slot. Watching breathes
/// gently; only Running rotates. A warning never resembles transfer progress.
struct DashboardAnimatedSymbol: View {
    let systemName: String
    let phase: DashboardPhase
    var folder = false
    var phaseOverride: TimeInterval? = nil
    @State private var startedAt = Date()
    @State private var hovered = false
    @State private var hoverTrigger = 0
    private var motion = ElephantoMotion()
    private var canPlay: Bool { motion.enabled && phase != .paused && phase != .stopped }
    private var lifted: Bool { folder && motion.enabled && hovered }

    var body: some View {
        Group {
            if let phaseOverride { artwork(at: canPlay ? phaseOverride : 0) }
            else if canPlay {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
                    artwork(at: timeline.date.timeIntervalSince(startedAt))
                }
            } else { artwork(at: 0) }
        }
        .background {
            if folder {
                // Native tracking stays active through the click-transparent
                // foreground. It never steals the summary row's mouse target.
                DashboardHoverTracking { inside in
                    hovered = inside
                    if inside && motion.enabled { hoverTrigger &+= 1 }
                }.frame(width: 32, height: 36)
            }
        }
        .accessibilityHidden(true)
    }

    private func artwork(at elapsed: TimeInterval) -> some View {
        let pulse = (1 - cos(elapsed * .pi * 2 / 2.8)) / 2
        return Image(systemName: systemName)
            .modifier(DashboardFolderBounce(enabled: folder && motion.enabled, trigger: hoverTrigger))
            .scaleEffect((1 + (folder ? 0.025 : 0.055) * pulse) * (lifted ? 1.12 : 1))
            .offset(y: lifted ? -1 : 0)
            .opacity(1 - (phase == .checking ? 0.4 : phase == .attention ? 0.22 : 0.12) * pulse)
            .rotationEffect(.degrees(folder ? (lifted ? -4 : 0) : phase == .running ? elapsed * 150 : 0))
            .animation(motion.feedback, value: hovered)
    }
}

private struct DashboardFolderBounce: ViewModifier {
    let enabled: Bool
    let trigger: Int
    @ViewBuilder func body(content: Content) -> some View {
        if enabled, #available(macOS 14, *) { content.symbolEffect(.bounce, value: trigger) }
        else { content }
    }
}

/// Decorative motion for an empty result, rather than backup-progress motion.
/// Paused/Checking empty states breathe too, while their real status rows keep
/// the independent motion rules above.
struct DashboardEmptySymbol: View {
    let systemName: String
    var phaseOverride: TimeInterval? = nil
    @State private var startedAt = Date()
    private var motion = ElephantoMotion()

    var body: some View {
        Group {
            if let phaseOverride { artwork(at: motion.enabled ? phaseOverride : 0) }
            else if motion.enabled {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
                    artwork(at: timeline.date.timeIntervalSince(startedAt))
                }
            } else { artwork(at: 0) }
        }.accessibilityHidden(true)
    }

    private func artwork(at elapsed: TimeInterval) -> some View {
        let pulse = (1 - cos(elapsed * .pi * 2 / 3.2)) / 2
        return Image(systemName: systemName)
            .scaleEffect(1 + 0.06 * pulse)
            .offset(y: -1.5 * pulse)
            .opacity(1 - 0.12 * pulse)
    }
}

private struct DashboardTimingBoundsKey: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] = []
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

private enum DashboardTableMetrics {
    static let horizontalInset: CGFloat = 14
    static let columnSpacing: CGFloat = 26
    static let leadingIconSlots: [CGFloat] = [40, 23, 0, 0, 0]
}

enum DashboardCardFocusTreatment {
    static func radius(backgrounded: Bool, hovered: Bool, keyboardFocused: Bool,
                       reduceTransparency: Bool, increasedContrast: Bool) -> CGFloat {
        backgrounded && !hovered && !keyboardFocused && !reduceTransparency && !increasedContrast ? 10 : 0
    }
}

/// Apply the requested uniform standard blur to background cards.
/// Stable whole-card hover, selection and keyboard focus reveal the card.
struct DashboardCardFocus<Card: View>: View {
    let backgrounded: Bool
    let id: String
    let card: Card
    init(backgrounded: Bool, id: String, @ViewBuilder content: () -> Card) {
        self.backgrounded = backgrounded; self.id = id; self.card = content()
    }
    @State private var hovered = false
    @State private var keyboardFocused = false
    @Environment(\.isEnabled) private var controlsEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    private var motion = ElephantoMotion()
    private var radius: CGFloat {
        DashboardCardFocusTreatment.radius(backgrounded: backgrounded, hovered: hovered,
            keyboardFocused: keyboardFocused, reduceTransparency: reduceTransparency,
            increasedContrast: contrast == .increased)
    }

    var body: some View {
        card.blur(radius: radius)
            .animation(motion.feedback, value: radius)
            .background(DashboardCardFocusRegion(enabled: backgrounded && controlsEnabled && !reduceTransparency && contrast != .increased) { hover, focus in
                hovered = hover; keyboardFocused = focus
            }.accessibilityHidden(true)
                .background(NativeLayoutMarker("dashboard-focus-region-" + id)))
    }
}


private struct DashboardCardFocusRegion: NSViewRepresentable {
    let enabled: Bool
    let changed: (Bool, Bool) -> Void
    func makeNSView(context: Context) -> DashboardCardFocusView { DashboardCardFocusView() }
    func updateNSView(_ view: DashboardCardFocusView, context: Context) {
        view.changed = changed; view.pointerHoverOwner = context.environment.elephantoPointerHoverOwner
        view.setEnabled(enabled)
    }
    static func dismantleNSView(_ view: DashboardCardFocusView, coordinator: ()) { view.setEnabled(false) }
}

final class DashboardCardFocusView: NSView {
    var pointerHoverOwner: UUID? { didSet { if oldValue != pointerHoverOwner { clearPointerHover() } } }
    var changed: (Bool, Bool) -> Void = { _, _ in }
    private var enabled = false
    private var hovered = false
    private var keyboardFocused = false
    private var pending = false
    private var area: NSTrackingArea?
    private var observer: NSObjectProtocol?
    private var pendingExit: Task<Void, Never>?
    // Keep the existing delayed genuine exit; only foreground ownership clears immediately.
    private lazy var pointerRegistration = ElephantoPointerHoverRegistration(view: self, reconcilesBounds: false) { [weak self] in
        self?.clearPointerHover()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        if value {
            observer = NotificationCenter.default.addObserver(forName: .elephantoKeyboardFocusChanged,
                object: nil, queue: .main) { [weak self] note in
                    guard let self, let window = self.window, note.object as? NSWindow === window else { return }
                    let focused = note.userInfo?["view"] as? NSView
                    let inside = focused.map { $0.window === window
                        && self.bounds.contains(self.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), from: $0)) } ?? false
                    guard self.keyboardFocused != inside else { return }
                    self.keyboardFocused = inside; self.publish()
                }
        } else {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil; pendingExit?.cancel(); pendingExit = nil
            hovered = false; pointerRegistration.exited(); keyboardFocused = false; publish()
        }
        updateTrackingAreas()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if enabled && window != nil {
            // inVisibleRect follows layout itself. Replacing the area here can
            // manufacture exit/entry events while the blur changes rendering.
            if area == nil {
                let tracking = NSTrackingArea(rect: .zero,
                    options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved], owner: self, userInfo: nil)
                addTrackingArea(tracking); area = tracking
            }
        } else if let area {
            removeTrackingArea(area); self.area = nil
        }
    }
    override func mouseEntered(with event: NSEvent) { updatePointer(with: event) }
    override func mouseMoved(with event: NSEvent) { updatePointer(with: event) }
    private func updatePointer(with event: NSEvent) {
        guard enabled else { return }
        pendingExit?.cancel(); pendingExit = nil
        setHovered(pointerRegistration.acceptsPointer(at: event.locationInWindow, owner: pointerHoverOwner))
    }
    private func clearPointerHover() {
        pendingExit?.cancel(); pendingExit = nil
        setHovered(false)
    }
    override func mouseExited(with event: NSEvent) {
        guard enabled, hovered else { return }
        pendingExit?.cancel()
        pendingExit = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            guard let self, self.enabled, self.window != nil, !Task.isCancelled else { return }
            self.pendingExit = nil; self.setHovered(false)
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pendingExit?.cancel(); pendingExit = nil
        hovered = false; pointerRegistration.exited(); keyboardFocused = false; publish()
        updateTrackingAreas()
    }
    private func setHovered(_ value: Bool) {
        guard hovered != value else { return }
        hovered = value
        if value { pointerRegistration.entered() } else { pointerRegistration.exited() }
        publish()
    }
    private func publish() {
        guard !pending else { return }; pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }; self.pending = false
            self.changed(self.hovered, self.keyboardFocused)
        }
    }
    deinit {
        pendingExit?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}

private struct DashboardHoverTracking: NSViewRepresentable {
    let changed: (Bool) -> Void
    func makeNSView(context: Context) -> DashboardHoverView {
        let view = DashboardHoverView()
        view.changed = changed
        return view
    }
    func updateNSView(_ view: DashboardHoverView, context: Context) {
        view.changed = changed; view.pointerHoverOwner = context.environment.elephantoPointerHoverOwner
        view.setEnabled(context.environment.isEnabled)
    }
    static func dismantleNSView(_ view: DashboardHoverView, coordinator: ()) { view.setEnabled(false) }
}

private final class DashboardHoverView: NSView {
    var pointerHoverOwner: UUID? { didSet { if oldValue != pointerHoverOwner { setHovered(false) } } }
    var changed: (Bool) -> Void = { _ in }
    private var hoverArea: NSTrackingArea?
    private var hovered = false
    private var enabled = false
    private var pending = false
    private lazy var pointerRegistration = ElephantoPointerHoverRegistration(view: self) { [weak self] in self?.setHovered(false) }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow(); setHovered(false); updateTrackingAreas()
    }
    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        if !value { setHovered(false) }
        updateTrackingAreas()
    }
    private func setHovered(_ proposed: Bool) {
        let inside = proposed && enabled && window != nil
        guard hovered != inside else { return }
        hovered = inside
        if inside { pointerRegistration.entered() } else { pointerRegistration.exited() }
        // Environment changes arrive during a SwiftUI update; publish the latest
        // value after that update, coalescing any transient pointer boundary.
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }; self.pending = false
            self.changed(self.hovered)
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea); self.hoverArea = nil }
        guard enabled, window != nil, bounds.width > 1, bounds.height > 1 else { return }
        let area = NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area); hoverArea = area
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func mouseEntered(with event: NSEvent) { updatePointer(with: event) }
    override func mouseMoved(with event: NSEvent) { updatePointer(with: event) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    private func updatePointer(with event: NSEvent) {
        setHovered(pointerRegistration.acceptsPointer(at: event.locationInWindow, owner: pointerHoverOwner))
    }
}

/// Raster header artwork needs the same native hover delivery as Dashboard row
/// artwork. The transparent tracker adds no click or keyboard target.
private struct DashboardHeaderArtworkHover: ViewModifier {
    @State private var hovered = false
    @Environment(\.elephantoParentIconHovered) private var parentHovered

    func body(content: Content) -> some View {
        content
            .environment(\.elephantoParentIconHovered, parentHovered || hovered)
            .background { DashboardHoverTracking { hovered = $0 } }
    }
}

private struct DashboardRowHover: ViewModifier {
    let tint: Color
    let selected: Bool
    @State private var hovered = false
    @Environment(\.colorScheme) private var colorScheme
    private var motion = ElephantoMotion()

    init(tint: Color, selected: Bool = false) {
        self.tint = tint; self.selected = selected
    }

    func body(content: Content) -> some View {
        let opacity = selected ? (colorScheme == .dark ? 0.14 : 0.08)
            : hovered ? (colorScheme == .dark ? 0.14 : 0.075) : 0
        content
            .background {
                // One surface: selection wins over hover during row movement.
                tint.opacity(opacity)
                    .animation(hovered && !selected ? motion.feedback : nil, value: hovered)
                    // Expansion may animate layout, but never a second header wash.
                    .transaction { $0.animation = nil }
            }
            .background { DashboardHoverTracking { hovered = $0 } }
    }
}

struct DashboardInput: Equatable, Sendable {
    let request: DashboardDataStore.Request
    let runtimeURLs: [URL]
    let dailyJob: URL
    let archiveJob: URL
    var nextRunTitle: String {
        let config = request.schedule.config
        if config.resolvedSyncMode == .snapshot { return "Next backup run" }
        return config.isLive && config.refreshEnabled == false ? "Live sync" : "Next archive run"
    }
}

extension BackupController.DestinationBackupState {
    /// A retained contention diagnostic does not establish a current failure.
    var dashboardFailure: BackupFailureReason? {
        recoveryFailure.flatMap { $0.kind == .backupInProgress ? nil : $0 } ?? archiveFailureReason
    }
}

/// Keeps status copy distinct from a real scheduled date; protection belongs
/// only to a future archive date for this plan and current destination.
enum DashboardNextRunPresentation: Equatable, Sendable {
    case status(String)
    case scheduled(Date)

    func description(formatDate: (Date) -> String) -> String {
        switch self {
        case .status(let text): return text
        case .scheduled(let date): return formatDate(date)
        }
    }

    func archiveProtection(configuration: BackupConfig, destinationIsCurrent: Bool) -> ArchiveRefreshProtectionStatus? {
        guard case .scheduled = self, destinationIsCurrent,
              configuration.resolvedSyncMode != .snapshot, configuration.archivesEnabled else { return nil }
        return .init(configuration: configuration, destinationIsCurrent: destinationIsCurrent)
    }
}

struct DashboardObservation: Sendable {
    let input: DashboardInput
    let snapshot: DashboardDataStore.Snapshot
    let control: ScheduleRuntimeControl
    let issue: String?
    var busyTargets: Set<String>
    let dailyInstalled: Bool
    let archiveInstalled: Bool
    var transferringTargets: Set<String> = []
    var liveCopyingTargets: Set<String> = []

    var lastSuccess: Date? {
        snapshot.states.flatMap { [$0.lastRun, $0.lastArchive].compactMap { $0 } }.max()
    }

    func phase(at now: Date, globallyPaused: Bool = false, manuallyRunning: Bool = false,
               backgroundIssue: Bool = false, backgroundStarting: Bool = false) -> DashboardPhase {
        if manuallyRunning { return .running }
        let config = input.request.schedule.config
        if config.dailyStopDate.map({ $0 <= now }) == true { return .stopped }
        if issue != nil { return .attention }
        if globallyPaused || control.normalized(at: now).isPaused { return .paused }
        if backgroundIssue { return .attention }
        if snapshot.states.contains(where: { $0.dashboardFailure != nil }) { return .attention }
        if backgroundStarting { return .checking }
        if !dailyInstalled { return .attention }
        if !transferringTargets.isEmpty { return .running }
        if !busyTargets.isEmpty { return .checking }
        if config.dailyStartDate.map({ $0 > now }) == true { return .scheduled }
        return config.isLive ? .watching : .scheduled
    }

    /// Filters describe each destination, while All and sorting still operate
    /// on unique plans. Shared failures/pause/stop rules apply to every lane.
    func filterPhases(at now: Date, globallyPaused: Bool = false, manuallyRunning: Bool = false,
                      backgroundIssue: Bool = false, backgroundStarting: Bool = false) -> Set<DashboardPhase> {
        guard !snapshot.states.isEmpty else {
            return [phase(at: now, globallyPaused: globallyPaused, manuallyRunning: manuallyRunning,
                          backgroundIssue: backgroundIssue, backgroundStarting: backgroundStarting)]
        }
        var result = Set(snapshot.states.map {
            destinationObservation($0).phase(at: now, globallyPaused: globallyPaused,
                                             backgroundIssue: backgroundIssue, backgroundStarting: backgroundStarting)
        })
        if manuallyRunning { result.insert(.running) }
        return result
    }

    /// Scope recorded health, activity and dates to one destination. Shared
    /// source/runtime problems still apply to both copies of the same plan.
    func destinationObservation(_ state: BackupController.DestinationBackupState) -> DashboardObservation {
        .init(input: input, snapshot: .init(states: [state], activities: snapshot.activities.filter { $0.target == state.target }),
            control: control, issue: issue, busyTargets: busyTargets.intersection([state.target]),
            dailyInstalled: dailyInstalled, archiveInstalled: archiveInstalled,
            transferringTargets: transferringTargets.intersection([state.target]),
            liveCopyingTargets: liveCopyingTargets.intersection([state.target]))
    }

    @MainActor func upcoming(at now: Date) -> [(Date, String)] {
        let config = input.request.schedule.config
        let normalized = control.normalized(at: now)
        guard !normalized.isPaused || normalized.pausedUntil != nil else { return [] }
        let calendar = Calendar.current
        let start = config.dailyStartDate ?? calendar.date(bySettingHour: config.dailyHour,
            minute: config.dailyMinute, second: 0, of: now) ?? now
        return BackupController.upcomingScheduledRuns(after: normalized.pausedUntil ?? now,
            config: config, dailyStart: start, dailyStop: config.dailyStopDate,
            dailyInstalled: dailyInstalled, refreshInstalled: archiveInstalled, calendar: calendar)
    }

    @MainActor func nextRunPresentation(at now: Date, globallyPaused: Bool = false,
                                       backgroundIssue: Bool = false, backgroundStarting: Bool = false) -> DashboardNextRunPresentation {
        let phase = phase(at: now, globallyPaused: globallyPaused, backgroundIssue: backgroundIssue, backgroundStarting: backgroundStarting)
        if phase == .attention {
            let reason = snapshot.states.first?.dashboardFailure
            if reason?.kind == .storage { return .status("Waiting for space") }
            if reason?.kind == .missingFolder { return .status("Waiting for folder") }
            return .status("Needs attention")
        }
        if phase == .paused { return .status("Paused") }
        if phase == .stopped { return .status("Stopped") }
        if backgroundStarting { return .status("Updating background service…") }
        if control.skipNextRun {
            return .status(input.request.schedule.config.resolvedSyncMode == .snapshot ? "Next run skipped" : "Next archive skipped")
        }
        if let next = upcoming(at: now).first { return .scheduled(next.0) }
        return .status(phase == .watching ? "Watching for changes" : phase == .running ? "Running now" : "Not scheduled")
    }

    @MainActor func nextRunDescription(at now: Date, globallyPaused: Bool = false,
                                      backgroundIssue: Bool = false, backgroundStarting: Bool = false, formatDate: (Date) -> String) -> String {
        nextRunPresentation(at: now, globallyPaused: globallyPaused, backgroundIssue: backgroundIssue,
                            backgroundStarting: backgroundStarting).description(formatDate: formatDate)
    }
}

/// Read-only vnode hints trigger verified guard reads; event bytes never prove
/// activity. The parent directory also catches guard creation/replacement.
private final class DashboardActivityObservation {
    private let urls: [URL]
    private let changed: @Sendable () -> Void
    private let queue = DispatchQueue(label: "com.elephanto.dashboard-activity", qos: .utility)
    private var sources: [DispatchSourceFileSystemObject] = []
    init(urls: [URL], changed: @escaping @Sendable () -> Void) {
        self.urls = urls; self.changed = changed
        rearm()
    }
    func rearm() {
        cancel()
        var watched = Set<String>()
        for url in Set(urls) {
            var candidate = url
            var descriptor = open(candidate.path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
            while descriptor < 0, candidate.path != "/" {
                candidate.deleteLastPathComponent()
                descriptor = open(candidate.path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard descriptor >= 0 else { continue }
            guard watched.insert(candidate.path).inserted else { close(descriptor); continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                eventMask: [.write, .extend, .attrib, .rename, .delete, .revoke], queue: queue)
            source.setEventHandler(handler: changed)
            source.setCancelHandler { close(descriptor) }
            sources.append(source); source.resume()
        }
    }
    func cancel() { sources.forEach { $0.cancel() }; sources.removeAll() }
    deinit { cancel() }
}

/// A single cancellable utility read covers all saved plans without selecting them
/// or rewriting runtime controls. Rendering and filtering never enumerate the disk.
@MainActor final class DashboardOverviewStore: ObservableObject {
    @Published private(set) var observations: [String: DashboardObservation] = [:]
    private var generation = UUID()
    private let loader: @Sendable (DashboardInput, Date) async -> DashboardObservation
    private typealias Activity = (busy: Set<String>, transferring: Set<String>, liveCopying: Set<String>)
    private struct ActivityRecord { let input: DashboardInput; let value: Activity }
    private var observedActivity: [String: ActivityRecord] = [:]
    private var observedPlanIDs = Set<String>()
    private var activityRequests: [String: UUID] = [:]
    private var activityInputs: [String: DashboardInput] = [:]
    private var activityGeneration = UUID()

    init(loader: @escaping @Sendable (DashboardInput, Date) async -> DashboardObservation = {
        input, now in DashboardOverviewStore.read(input, at: now)
    }) { self.loader = loader }

    func observation(for input: DashboardInput) -> DashboardObservation? {
        guard let entry = observations[input.request.schedule.id],
              entry.input.request.identity == input.request.identity,
              entry.input.runtimeURLs == input.runtimeURLs,
              entry.input.dailyJob == input.dailyJob, entry.input.archiveJob == input.archiveJob else { return nil }
        return entry
    }

    func refresh(_ inputs: [DashboardInput], at now: Date) async {
        let token = UUID()
        generation = token
        activityInputs = Dictionary(inputs.map { ($0.request.schedule.id, $0) }, uniquingKeysWith: { _, latest in latest })
        observedActivity = observedActivity.filter { activityInputs[$0.key] == $0.value.input }
        activityRequests = activityRequests.filter { activityInputs[$0.key] != nil }
        observedPlanIDs.formIntersection(activityInputs.keys)
        let load = loader
        let task = Task.detached(priority: .utility) {
            var values: [String: DashboardObservation] = [:]
            for input in inputs {
                guard !Task.isCancelled else { break }
                values[input.request.schedule.id] = await load(input, now)
            }
            return values
        }
        let values = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled, generation == token else { return }
        var current = values
        // Full snapshots may have waited on another plan's history. They can
        // supply status, never a cached positive Live-copy motion interval.
        for id in current.keys { current[id]?.liveCopyingTargets = [] }
        for (id, record) in observedActivity where current[id]?.input == record.input {
            let activity = record.value
            current[id]?.busyTargets = activity.busy
            current[id]?.transferringTargets = activity.transferring
            current[id]?.liveCopyingTargets = activity.liveCopying
        }
        observations = current
    }

    func stopActivityObservation() {
        activityGeneration = UUID()
        for id in observedPlanIDs {
            observedActivity.removeValue(forKey: id)
            activityRequests.removeValue(forKey: id)
            observations[id]?.liveCopyingTargets = []
        }
        observedPlanIDs = []
    }

    /// Observe only the currently selected visible plan. Cancelled views cannot
    /// replay a cached positive Live phase when Dashboard is entered again.
    func observeActivity(_ inputs: [DashboardInput]) async {
        let token = UUID()
        activityGeneration = token
        let ids = Set(inputs.map { $0.request.schedule.id })
        for id in observedPlanIDs.union(ids) {
            observedActivity.removeValue(forKey: id)
            activityRequests.removeValue(forKey: id)
            observations[id]?.liveCopyingTargets = []
        }
        observedPlanIDs = ids
        guard !inputs.isEmpty else { return }
        var sink: AsyncStream<Void>.Continuation?
        let events = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { sink = $0 }
        guard let sink else { return }
        let observation = DashboardActivityObservation(urls: BackupPaths.destinationActivityObservationURLs(
            inputs.flatMap { $0.request.schedule.config.destinationTargets })) { sink.yield(()) }
        defer { observation.cancel(); sink.finish() }
        sink.yield(())
        for await _ in events {
            guard !Task.isCancelled, activityGeneration == token else { break }
            observation.rearm()
            await refreshActivity(inputs)
        }
        guard activityGeneration == token else { return }
        for id in ids {
            observedActivity.removeValue(forKey: id)
            activityRequests.removeValue(forKey: id)
            observations[id]?.liveCopyingTargets = []
        }
        observedPlanIDs = []
    }

    /// Refresh only transient guard metadata every two seconds. The expensive
    /// archive/history snapshot remains on its existing thirty-second cadence.
    func refreshActivity(_ inputs: [DashboardInput]) async {
        let epoch = activityGeneration
        let request = UUID()
        for input in inputs { activityRequests[input.request.schedule.id] = request }
        let task = Task.detached(priority: .utility) {
            inputs.map { ($0, Self.activity($0)) }
        }
        let values = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled, epoch == activityGeneration else { return }
        var updated = observations
        var changed = false
        for (input, observed) in values {
            let id = input.request.schedule.id
            guard activityRequests[id] == request, activityInputs[id] == input else { continue }
            var activity = observed
            if !observedPlanIDs.contains(id) { activity.liveCopying = [] }
            observedActivity[id] = .init(input: input, value: activity)
            guard var entry = observation(for: input), entry.input == input else { continue }
            if entry.busyTargets != activity.busy || entry.transferringTargets != activity.transferring
                || entry.liveCopyingTargets != activity.liveCopying {
                entry.busyTargets = activity.busy
                entry.transferringTargets = activity.transferring
                entry.liveCopyingTargets = activity.liveCopying
                updated[input.request.schedule.id] = entry
                changed = true
            }
        }
        if changed { observations = updated }
    }

    nonisolated private static func activity(_ input: DashboardInput) -> (
        busy: Set<String>, transferring: Set<String>, liveCopying: Set<String>
    ) {
        var busy: Set<String> = [], transferring: Set<String> = [], liveCopying: Set<String> = []
        for target in input.request.schedule.config.destinationTargets {
            if let phase = BackupPaths.destinationActivity(target) {
                busy.insert(target)
                if phase.isTransferring { transferring.insert(target) }
                if phase == .liveCopying { liveCopying.insert(target) }
            }
        }
        return (busy, transferring, liveCopying)
    }

    nonisolated static func read(_ input: DashboardInput, at now: Date) -> DashboardObservation {
        // The overview uses recorded status and dates. Do not let enumeration of
        // an external archive folder hold every plan in the loading state.
        let snapshot = DashboardDataStore.read(input.request, includeArchiveMetadata: false, runtimeControlURLs: input.runtimeURLs)
        var control = ScheduleRuntimeControl.active
        var issue: String?
        do {
            let payloads = try RuntimeControlStore.readAll(from: input.runtimeURLs)
            let decoder = JSONDecoder()
            let primary = try payloads.first.flatMap { $0 }.map { try decoder.decode(ScheduleRuntimeControl.self, from: $0) } ?? .active
            let controls = try payloads.map { try $0.map { try decoder.decode(ScheduleRuntimeControl.self, from: $0) } ?? primary }
                .map { $0.normalized(at: now) }
            control = controls.first ?? .active
            if controls.contains(where: { $0.isPaused != control.isPaused || ($0.isPaused && $0.pausedUntil != control.pausedUntil) }) {
                issue = "Pause settings differ between destinations"
            }
            control.skipNextRun = controls.contains(where: \.skipNextRun)
        } catch { issue = "Schedule controls could not be read safely" }
        var directory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: input.request.schedule.config.source, isDirectory: &directory) || !directory.boolValue {
            issue = "Source folder unavailable"
        }
        let activity = activity(input)
        return .init(input: input, snapshot: snapshot, control: control, issue: issue,
            busyTargets: activity.busy,
            dailyInstalled: FileManager.default.fileExists(atPath: input.dailyJob.path),
            archiveInstalled: FileManager.default.fileExists(atPath: input.archiveJob.path),
            transferringTargets: activity.transferring, liveCopyingTargets: activity.liveCopying)
    }
}

enum DashboardSort: Int, CaseIterable {
    case name, status, tusks, timing, calendar
    var title: String { ["Elephanto", "Status", "Tusks", "Last success / Next", "Calendar"][rawValue] }
    var icon: String { ["folder", "checkmark.circle", "externaldrive", "clock.arrow.circlepath", "calendar"][rawValue] }
}

struct DashboardExpansion: Equatable {
    enum Section { case tusks, calendar }
    let planID: String
    let section: Section

    func validated(planIDs: [String], selectedPlanID: String?) -> Self? {
        selectedPlanID == planID && planIDs.contains(planID) ? self : nil
    }
}

/// A destination-scoped route. The Live arrow follows the lane's active file copy;
/// accessibility and scene motion settings also control movement.
struct DashboardPipeline: View {
    let phase: DashboardPhase
    let role: String
    var vertical = false
    var mode: BackupSyncMode = .live
    var phaseOverride: TimeInterval? = nil
    var snapshotSchedule: String? = nil
    var isCopyingLiveFiles = false
    var hasScheduledSnapshotTime = false
    @State private var startedAt = Date()
    private var motion = ElephantoMotion()

    private var canPlay: Bool {
        motion.enabled && phase != .paused && phase != .stopped && phase != .attention
            && (mode != .snapshot || phase != .scheduled || hasScheduledSnapshotTime)
    }
    private var description: String {
        switch phase {
        case .watching: return "Watching for source changes; no transfer is running."
        case .scheduled: return mode == .snapshot ? "Waiting for the next snapshot backup." : "Waiting for the next archive run."
        case .attention: return "Connection needs attention. Review the issue before retrying."
        case .running: return "Backup is running."
        case .checking: return "Checking the destination."
        case .paused: return "Automatic backups are paused."
        case .stopped: return "Automatic backups are stopped."
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            connector
            if mode == .snapshot, let snapshotSchedule {
                VStack(spacing: 2) {
                    Text("Next Snapshot").font(.system(size: 10, weight: .semibold))
                    Text(snapshotSchedule).font(.system(size: 11, weight: .medium)).monospacedDigit()
                }
                .foregroundStyle(DashboardPalette(colorScheme: colorScheme).secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: mode == .snapshot && snapshotSchedule != nil ? 100 : mode == .live ? 58 : 34)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(role + " connection")
        .accessibilityValue(description + (mode == .snapshot ? snapshotSchedule.map { " Next Snapshot: " + $0 } ?? "" : ""))
        .quickHelp(description + (mode == .snapshot ? snapshotSchedule.map { " Next Snapshot: " + $0 } ?? "" : ""))
        .task(id: phase.rawValue + (canPlay ? "#motion" : "#still")) {
            guard canPlay, phaseOverride == nil else { return }
            startedAt = Date()
        }
    }

    @Environment(\.colorScheme) private var colorScheme

    private var connector: some View {
        Group {
            if let phaseOverride {
                decoratedArtwork(at: canPlay ? phaseOverride : 0)
            } else if canPlay {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
                    decoratedArtwork(at: timeline.date.timeIntervalSince(startedAt))
                }
            } else {
                decoratedArtwork(at: 0)
            }
        }
    }

    private func decoratedArtwork(at elapsed: TimeInterval) -> some View {
        HStack(spacing: 5) {
            if mode == .live {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ElephantoReadableTint(phase.color))
                    .opacity(elapsed > 0 ? 0.65 + 0.35 * (1 + sin(elapsed * .pi * 2 / 1.6)) / 2 : 1)
                    .frame(width: 19, height: 24)
            }
            let animatesRoute = mode != .live || (phase == .running && isCopyingLiveFiles)
            artwork(at: animatesRoute ? elapsed : 0)
        }
        .allowsHitTesting(false)
    }

    private func artwork(at elapsed: TimeInterval) -> some View {
        // The connector has a fixed footprint. Do not derive its drawing from
        // transient zero-size geometry during accessibility/layout probes.
        let point: (CGFloat) -> CGPoint = { value in
            vertical ? CGPoint(x: 12, y: 4 + value * 16)
                : CGPoint(x: 4 + value * 26, y: 12)
        }
        return Group {
            let failed = phase == .attention
            let progress = CGFloat(elapsed.truncatingRemainder(dividingBy: 0.9) / 0.9)
            let flowing = phase == .running || phase == .watching || failed
            ZStack {
                Path { path in
                    // Scheduled backups are a stationary node, not a transfer.
                    // Keep its camera/archive glyph clear of the connector rail.
                    if phase == .scheduled {
                        if !vertical {
                            path.move(to: point(0)); path.addLine(to: point(0.12))
                            path.move(to: point(0.98)); path.addLine(to: point(1))
                        }
                    } else {
                        path.move(to: point(0)); path.addLine(to: point(failed ? 0.38 : 0.92))
                    }
                }
                    .stroke(phase.color.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                if failed {
                    Path { path in path.move(to: point(0.72)); path.addLine(to: point(1)) }
                        .stroke(phase.color.opacity(0.25), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [2, 3]))
                }
                if elapsed > 0 && flowing {
                    Circle().fill(ElephantoReadableTint(phase.color)).frame(width: 4, height: 4)
                        .opacity(Double(sin(progress * .pi)))
                        .position(point(progress * (failed ? 0.30 : 0.78)))
                }
                if phase == .scheduled {
                    let opacity = if elapsed <= 0 { 0.18 }
                        else if mode == .snapshot { 0.18 + 0.08 * (1 - cos(elapsed * .pi * 2 / 1.6)) }
                        else { 0.14 + 0.10 * (1 + sin(elapsed * .pi / 1.1)) }
                    Circle().stroke(phase.color.opacity(opacity), lineWidth: 1)
                        .frame(width: 18, height: 18)
                        .scaleEffect(mode == .snapshot || elapsed <= 0 ? 1 : 0.92 + 0.08 * sin(elapsed * .pi / 1.1))
                        .position(point(0.56))
                    if mode != .snapshot && elapsed > 0 {
                        Circle().fill(ElephantoReadableTint(phase.color))
                            .frame(width: 3, height: 3)
                            .offset(y: -10)
                            .rotationEffect(.degrees(elapsed * 180))
                            .position(point(0.56))
                    }
                }
                Image(systemName: failed ? "exclamationmark.triangle.fill"
                    : phase == .paused ? "pause.circle.fill"
                    : phase == .stopped ? "stop.circle.fill"
                    : phase == .scheduled ? (mode == .snapshot ? "camera" : "archivebox")
                    : phase == .checking ? "ellipsis.circle"
                    : vertical ? "chevron.down" : "chevron.right")
                    .font(.system(size: failed || phase == .scheduled ? 10 : 8, weight: .semibold))
                    .foregroundStyle(ElephantoReadableTint(phase.symbolColor))
                    .scaleEffect((failed || phase == .checking) && elapsed > 0
                        ? 1 + 0.10 * sin(elapsed * .pi * 2 / 0.9) : 1)
                    .position(point(flowing && !failed ? 0.94 : 0.56))
            }
        }
        .frame(width: vertical ? 24 : 34, height: 24)
        .allowsHitTesting(false)
    }
}

private struct DashboardExpansionMotion: ViewModifier {
    let expansion: DashboardExpansion?
    private var motion = ElephantoMotion()
    func body(content: Content) -> some View {
        content.animation(motion.feedback, value: expansion)
    }
}

struct DashboardFolderHeaderLayout: Layout {
    private let gap: CGFloat = 8
    private func measured(_ subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = measured(subviews)
        let natural = sizes.reduce(0) { $0 + $1.width } + gap * CGFloat(max(0, sizes.count - 1))
        let width = proposal.width.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? natural
        let stacked = natural > width
        return CGSize(width: max(width, sizes.map(\.width).max() ?? 0),
            height: stacked ? sizes.reduce(0) { $0 + $1.height } + gap * CGFloat(max(0, sizes.count - 1)) : sizes.map(\.height).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = measured(subviews)
        let stacked = sizes.reduce(0) { $0 + $1.width } + gap * CGFloat(max(0, sizes.count - 1)) > bounds.width
        var y = bounds.minY
        for (index, subview) in subviews.enumerated() {
            let size = sizes[index]
            subview.place(at: CGPoint(x: index == 0 ? bounds.minX : bounds.maxX - size.width,
                y: stacked ? y : bounds.midY - size.height / 2), anchor: .topLeading, proposal: ProposedViewSize(size))
            if stacked { y += size.height + gap }
        }
    }
}

/// Keep the reflection inside the capsule so adjacent filters and the native
/// keyboard focus ring retain their original bounds.
struct DashboardFilterGlass: View {
    let tint: Color
    let accent: Color
    let selected: Bool
    let populated: Bool
    var badge = false
    @Environment(\.elephantoLiquidGlass) private var glass
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let dark = scheme == .dark
        let solid = reduceTransparency || contrast == .increased
        let active = enabled && (populated || selected)
        let strength = active ? (selected ? 0.68 : 0.32) * glass.intensity : 0
        let normal = glass == .normal && !solid
        let quiet = !populated && !selected
        let originalOpacity = badge ? (quiet ? 0.055 : 0.14) : (selected ? 0.20 : quiet ? 0.025 : 0.10)
        let base = dark ? Color(red: 0.073, green: 0.099, blue: 0.14) : Color.white
        let shape = Capsule()
        ZStack {
            if normal {
                shape.fill(tint.opacity(originalOpacity))
            } else {
                if solid || badge { shape.fill(base.opacity(solid ? 1 : (dark ? 0.66 : 0.76))) }
                shape.fill(tint.opacity((badge ? 0.055 : 0.025) + strength * (dark ? 0.33 : 0.25)))
            }
            if active && !solid && !normal {
                shape.fill(LinearGradient(stops: [
                    .init(color: .white.opacity(strength * (dark ? 0.35 : 0.82)), location: 0),
                    .init(color: .clear, location: 0.46),
                    .init(color: tint.opacity(strength * 0.12), location: 0.85),
                    .init(color: .white.opacity(strength * 0.15), location: 1)
                ], startPoint: .top, endPoint: .bottom))
                // The small count capsules keep the reflection without the
                // detached stroke fragments produced on near-square badges.
                if !badge {
                    shape.inset(by: 0.8).strokeBorder(LinearGradient(colors: [
                        .white.opacity(dark ? 0.55 : 1), .white.opacity(0.08),
                        tint.opacity(0.30), .white.opacity(dark ? 0.32 : 0.86)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.1)
                        .opacity(strength)
                }
            }
            if selected && !badge {
                shape.strokeBorder(accent.opacity(solid ? 1 : normal ? 0.65 : 0.72), lineWidth: solid ? 1.5 : 1)
            } else if active && !badge && !normal {
                shape.strokeBorder(solid ? Color.primary.opacity(0.6) : tint.opacity(strength * 0.68), lineWidth: 0.8)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct DashboardFilterLayout: Layout {
    static func frames(_ sizes: [CGSize], width: CGFloat?) -> [CGRect] {
        let minimumGap: CGFloat = 6
        let contentWidth = sizes.reduce(CGFloat.zero) { $0 + $1.width }
        let gaps = max(0, sizes.count - 1)
        let naturalWidth = contentWidth + CGFloat(gaps) * minimumGap
        let available = width.flatMap { $0.isFinite ? $0 : nil } ?? naturalWidth
        // If every pill fits on one row, use the extra width between pills.
        // Narrow windows retain the existing compact wrap (no stretched pills
        // or widely separated controls in an incomplete second row).
        let gap = gaps > 0 && naturalWidth <= available
            ? (available - contentWidth) / CGFloat(gaps) : minimumGap
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        return sizes.map { size in
            if x > 0 && x + size.width > available + 0.001 {
                x = 0; y += height + minimumGap; height = 0
            }
            let rect = CGRect(x: x, y: y, width: size.width, height: size.height)
            x += size.width + gap; height = max(height, size.height)
            return rect
        }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rects = Self.frames(subviews.map { $0.sizeThatFits(.unspecified) }, width: proposal.width)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? rects.map(\.maxX).max() ?? 0
        return .init(width: width, height: rects.map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rects = Self.frames(subviews.map { $0.sizeThatFits(.unspecified) }, width: bounds.width)
        for (view, rect) in zip(subviews, rects) {
            view.place(at: .init(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY), proposal: .init(rect.size))
        }
    }
}

struct DashboardDetailButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false
    let tint: Color
    var prominent = false
    var fillsWidth = false
    var tintedBackground = false
    var height: CGFloat? = nil
    var tableGlassTint: Color? = nil
    var shinyHoverMarker: String? = nil
    var shinyHoverTint: Color? = nil
    private var prominentText: Color {
        guard let color = NSColor(tint).usingColorSpace(.sRGB) else { return .black }
        func linear(_ value: CGFloat) -> CGFloat { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
        return luminance > 0.179 ? .black : .white
    }
    func makeBody(configuration: Configuration) -> some View {
        let inactiveSecondary = !enabled && !prominent && configuration.role != .destructive
        let color = inactiveSecondary ? ElephantoSecondaryText.color(for: colorScheme)
            : prominent ? prominentText : ElephantoReadableTint.color(tint, for: colorScheme)
        let fill = inactiveSecondary ? ElephantoActionColors.disabledFill(for: colorScheme)
            : prominent ? tint : tintedBackground ? tint.opacity(isHovered ? 0.16 : 0.09)
            : (colorScheme == .dark ? Color.white.opacity(isHovered ? 0.08 : 0.035) : Color.white)
        return configuration.label
            .font(.system(size: 11, weight: .semibold)).fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(height: height)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .foregroundStyle(color)
            .background {
                if let tableGlassTint {
                    ElephantoBalancedGlass(tint: tableGlassTint, radius: 8, surface: .control)
                } else {
                    ElephantoBalancedGlass(tint: tint, radius: 8, surface: prominent ? .badge : .row, drawsOutline: false)
                }
            }
            .background(fill, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(prominent ? .clear : tint.opacity(0.16)))
            .overlay {
                if let shinyHoverMarker {
                    Color.clear.modifier(ElephantoNativeCompactHoverGlow(tint: shinyHoverTint ?? tableGlassTint ?? tint,
                        radius: 8, marker: shinyHoverMarker)).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : inactiveSecondary ? 1 : 0.45)
            .elephantoClickableShape(cornerRadius: 8)
            .onHover { isHovered = $0 }
    }
}

/// One palette for the Dashboard table and its inline detail panels.
struct DashboardPalette {
    let colorScheme: ColorScheme
    var primaryText: Color { .primary }
    var secondaryText: Color {
        colorScheme == .dark ? Color(red: 0.75, green: 0.83, blue: 0.94) : Color(red: 0.22, green: 0.31, blue: 0.43)
    }
    var headerText: Color {
        colorScheme == .dark ? Color(red: 0.75, green: 0.83, blue: 0.96) : Color(red: 0.20, green: 0.32, blue: 0.49)
    }
    var headerSurface: Color {
        colorScheme == .dark ? Color(red: 0.10, green: 0.15, blue: 0.23) : Color(red: 0.93, green: 0.96, blue: 1)
    }
    var cardSurface: Color {
        colorScheme == .dark ? Color(red: 0.09, green: 0.11, blue: 0.15) : .white
    }
    var detailSurface: Color {
        colorScheme == .dark ? Color(red: 0.09, green: 0.11, blue: 0.15) : .white
    }
    var timingSurface: Color {
        colorScheme == .dark ? Color(red: 0.075, green: 0.14, blue: 0.16) : Color(red: 0.94, green: 0.98, blue: 0.97)
    }
    var detailBorder: Color {
        colorScheme == .dark ? Color(red: 0.18, green: 0.22, blue: 0.29) : Color(red: 0.87, green: 0.89, blue: 0.94)
    }
}

struct DashboardCreateButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.elephantoControlHover) private var nativeHover
    @State private var hovered = false
    let tint: Color
    private var motion = ElephantoMotion()

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 60)
            .background(ElephantoBalancedGlass(tint: tint, radius: 12, surface: .control))
            .background(LinearGradient(colors: [
                tint.opacity(hovered ? 0.15 : colorScheme == .dark ? 0.11 : 0.055),
                tint.opacity(colorScheme == .dark ? 0.035 : 0.015)
            ], startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .stroke(tint.opacity(0.24)))
            .modifier(ElephantoCompactHoverGlow(active: nativeHover?.hovered ?? hovered,
                tint: tint, radius: 12, marker: "dashboard-add-plan-glow"))
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed && motion.enabled ? 0.995 : 1)
            .animation(motion.feedback, value: hovered)
            .animation(motion.feedback, value: configuration.isPressed)
            .elephantoClickableShape(cornerRadius: 12)
            .onHover { hovered = $0 }
    }
}

extension RemindersContentView {
    private var dashboardPalette: DashboardPalette { .init(colorScheme: colorScheme) }
    var dashboardPrimaryText: Color { dashboardPalette.primaryText }
    var dashboardSecondaryText: Color { dashboardPalette.secondaryText }
    var dashboardCardSurface: Color { dashboardPalette.cardSurface }
    var dashboardDetailSurface: Color { dashboardPalette.detailSurface }
    var dashboardDetailBorder: Color { dashboardPalette.detailBorder }
    var dashboardAccent: Color {
        accentTheme.foreground(for: colorScheme)
    }

    @ViewBuilder func dashboardContent(width: CGFloat) -> some View {
        let inputs = controller.dashboardInputs
        let activityInputs = selection == .dashboard
            ? inputs.filter { $0.request.schedule.id == controller.selectedScheduleID } : []
        let listed = inputs.filter(dashboardRowIsVisible)
        let copiedInputs = inputs.filter { isPlanVisibleInPresentation(id: $0.request.schedule.id) }
        VStack(alignment: .leading, spacing: 12) {
            if showDataCopiedOnDashboard && (inputs.isEmpty || !copiedInputs.isEmpty) {
                DashboardCopiedDataContainer(plans: copiedInputs.map { DashboardCopiedData.Plan(request: $0.request) },
                    clock: { controller.presentationDate }, store: dashboardCopiedData)
            }
            dashboardFilters(listed)
            dashboardTable(listed, width: width)
            dashboardAddNewButton
            StorageReviewView(cacheRoot: controller.personalCacheRoot,
                userName: displayedSidebarUserName, overviewCards: true,
                openStoragePage: { tab in
                    explorerSession.hasOpenedWorkspace = true
                    if tab == .cache { dashboardCacheReviewRequestID += 1 }
                    storageCacheTab = tab; selection = .storageCache
                },
                storagePreview: dashboardStoragePreview,
                storageFoldersRoot: dashboardStoragePreview == nil
                    ? PersonalReviewLocation.home(relativeTo: controller.personalCacheRoot) : nil,
                projectRoots: dashboardStoragePreview == nil
                    ? controller.installedSchedules.map { URL(fileURLWithPath: $0.config.source) } : [],
                cleanupSavingsURL: controller.cleanupSavingsURL)
                .background(NativeLayoutMarker("dashboard-storage-cache-cards"))
            accessNotice
        }
        .frame(width: width, alignment: .leading)
        .foregroundStyle(dashboardPrimaryText)
        .task(id: inputs) { await dashboardOverview.refresh(inputs, at: controller.presentationDate) }
        .task(id: activityInputs) {
            await dashboardOverview.observeActivity(activityInputs)
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                await dashboardOverview.refreshActivity(controller.dashboardInputs)
            }
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                await dashboardOverview.refresh(controller.dashboardInputs, at: controller.presentationDate)
            }
        }
        .onAppear { dashboardReconcileFocus() }
        .onDisappear { dashboardOverview.stopActivityObservation() }
        .onChange(of: controller.selectedScheduleID) { _ in dashboardReconcileFocus() }
        .onChange(of: dashboardHiddenPlanIDs) { _ in dashboardReconcileFocus() }
        .onChange(of: dashboardShowHiddenElephantos) { _ in dashboardReconcileFocus() }
        .onChange(of: controller.installedSchedules.map(\.id)) { _ in dashboardReconcileFocus() }
    }

    private var dashboardActiveExpansion: DashboardExpansion? {
        dashboardExpansion?.validated(planIDs: controller.dashboardInputs.filter(dashboardRowIsVisible).map { $0.request.schedule.id },
                                      selectedPlanID: controller.selectedScheduleID)
    }

    private func dashboardReconcileFocus() {
        guard dashboardExpansion != nil, dashboardActiveExpansion == nil else { return }
        dashboardExpansion = nil
        dashboardFrozenOrder = nil
    }

    private func dashboardPresentedAccessHold(for input: DashboardInput, target: String? = nil) -> ProtectedFolderAccessStore.Block? {
        // Use the background reader's current mount observation; never enumerate
        // volumes synchronously from the rendered dashboard rows.
        let states = dashboardOverview.observation(for: input)?.snapshot.states ?? []
        if states.contains(where: { (target == nil || $0.target == target) && $0.failureReason?.kind == .unavailableVolume }) { return nil }
        return controller.protectedFolderAccessHold(for: input.request.schedule.config, target: target)
    }

    private func dashboardPhase(_ input: DashboardInput) -> DashboardPhase {
        if dashboardPresentedAccessHold(for: input) != nil { return .attention }
        if controller.manualBackupScheduleID == input.request.schedule.id && controller.isWorking {
            guard let entry = dashboardOverview.observation(for: input),
                  let target = controller.manualBackupDestinationTarget else { return .checking }
            let transferring = input.request.schedule.config.isLive
                ? entry.liveCopyingTargets.contains(target) : entry.transferringTargets.contains(target)
            return transferring ? .running : .checking
        }
        guard let entry = dashboardOverview.observation(for: input) else { return .checking }
        return entry.phase(at: controller.presentationDate, globallyPaused: controller.backupAutomationIsBlocked,
            manuallyRunning: controller.manualBackupScheduleID == input.request.schedule.id && controller.isWorking,
            backgroundIssue: controller.syncState == .backgroundUnavailable, backgroundStarting: controller.syncState == .backgroundStarting)
    }

    /// Count the same independent destination lanes shown in each plan card.
    /// Missing observations remain Checking until that destination is measured.
    private func dashboardDestinationPhases(_ input: DashboardInput) -> [DashboardPhase] {
        let targets = input.request.schedule.config.destinationTargets
        guard let entry = dashboardOverview.observation(for: input) else { return targets.map { _ in .checking } }
        return targets.map { target in
            if let state = entry.snapshot.states.first(where: { $0.target == target }) {
                return dashboardDestinationPhase(input, state: state)
            }
            return dashboardPresentedAccessHold(for: input, target: target) == nil ? .checking : .attention
        }
    }

    private func dashboardFilterPhases(_ input: DashboardInput) -> Set<DashboardPhase> {
        Set(dashboardDestinationPhases(input))
    }

    var dashboardHeading: some View {
        ElephantoPageHeading(title: "Elephanto Dashboard",
            subtitle: "Keep an eye on your backup plans, destinations, and recent activity.")
    }

    private var dashboardCreationTint: Color { Color(red: 0.40, green: 0.27, blue: 0.85) }

    private var dashboardAddNewButton: some View {
        KeyboardButton { beginNewElephantoPlan(confirmUnsavedChanges: true) } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white)
                    .elephantoIconHoverFeedback().elephantoIconEntrance()
                    .frame(width: 38, height: 38)
                    .background(ElephantoBalancedGlass(tint: dashboardCreationTint, radius: 10, surface: .icon))
                    .background(LinearGradient(colors: [dashboardCreationTint,
                        Color(red: 0.52, green: 0.36, blue: 0.91)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Add New Elephanto").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ElephantoReadableTint(dashboardCreationTint))
                    Text("Protect another folder with a new plan")
                        .font(.system(size: 11)).foregroundStyle(dashboardSecondaryText)
                }
                Spacer(minLength: 12)
                Image(systemName: "arrow.right")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(ElephantoBalancedGlass(tint: dashboardCreationTint, radius: 14, surface: .icon))
                    .background(dashboardCreationTint, in: Circle())
                    .elephantoIconHoverFeedback().accessibilityHidden(true)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .customHoverHighlight()
        .buttonStyle(DashboardCreateButtonStyle(tint: dashboardCreationTint))
        .elephantoKeyboardFocusable()
        .disabled(controller.isWorking)
        .keyboardControlLabel("Add New Elephanto below plans")
        .quickHelp("Create a new Elephanto Plan.")
        .background(NativeLayoutMarker("dashboard-add-new-bottom"))
    }

    private var dashboardDisplayedPhases: [DashboardPhase] {
        let base: [DashboardPhase] = [.running, .watching, .scheduled, .attention, .paused, .checking]
        let present = controller.dashboardInputs.filter(dashboardRowIsVisible).flatMap(dashboardFilterPhases)
        return base + [.stopped].filter { present.contains($0) }
    }

    private func dashboardFilters(_ inputs: [DashboardInput]) -> some View {
        let phases = inputs.map(dashboardDestinationPhases)
        return VStack(alignment: .leading, spacing: 6) {
            DashboardFilterLayout {
                dashboardFilterButton(title: "All", count: inputs.count, matchingPlans: inputs.count, phase: nil)
                ForEach(dashboardDisplayedPhases) { phase in
                    dashboardFilterButton(title: phase.title, count: phases.flatMap { $0 }.filter { $0 == phase }.count,
                        matchingPlans: phases.filter { $0.contains(phase) }.count, phase: phase)
                }
            }.padding(.vertical, 1)
        }.background(NativeLayoutMarker("dashboard-filters"))
    }

    private func dashboardFilterButton(title: String, count: Int, matchingPlans: Int, phase: DashboardPhase?) -> some View {
        let selected = dashboardFilter == phase
        let tint = phase?.color ?? (liquidGlass == .normal ? blue : accentTheme.fill(for: colorScheme))
        let selectedText: Color = colorScheme == .light ? .black : dashboardAccent
        let normalText: Color = colorScheme == .light ? .black : dashboardPrimaryText
        return KeyboardButton {
            playControlSound()
            dashboardExpansion = nil
            dashboardFrozenOrder = nil
            dashboardFilter = phase
            dashboardShowsAllPlans = false
        } label: {
            HStack(spacing: 5) {
                Image(systemName: phase?.icon ?? "square.grid.2x2.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ElephantoReadableTint(phase?.symbolColor ?? dashboardAccent))
                    .frame(width: 15).accessibilityHidden(true)
                    .background(NativeLayoutMarker("dashboard-filter-icon-" + title))
                Text(phase == .attention ? "Issues" : title).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ElephantoReadableTint(selected ? selectedText : normalText))
                    .background(NativeLayoutMarker("dashboard-filter-title-" + title))
                Text(String(count)).font(.system(size: 11, weight: .semibold))
                    .elephantoOdometer(Double(count))
                    .foregroundStyle(ElephantoReadableTint(selected ? selectedText : dashboardSecondaryText))
                    .background(NativeLayoutMarker("dashboard-filter-count-" + title))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background {
                        DashboardFilterGlass(tint: tint, accent: dashboardAccent, selected: selected,
                                             populated: count > 0, badge: true)
                    }
            }.fixedSize().padding(.horizontal, 8).padding(.vertical, 7)
                .background {
                    DashboardFilterGlass(tint: tint, accent: dashboardAccent, selected: selected, populated: count > 0)
                }
                .clipShape(Capsule())
                .modifier(ElephantoNativeCompactHoverGlow(tint: tint, radius: .infinity,
                    marker: "dashboard-filter-hover-" + title))
        }.customHoverHighlight().buttonStyle(.plain).elephantoKeyboardFocusable()
            .elephantoClickableShape(cornerRadius: .infinity)
            .keyboardControlLabel("Filter Dashboard: \(title) \(count)")
            .quickHelp(DashboardFilterHelp.text(phase: phase, count: count, matchingPlans: matchingPlans))
            .accessibilityValue(dashboardFilter == phase ? "Selected" : "Not selected")
            .background(NativeLayoutMarker("dashboard-filter-" + (phase?.rawValue ?? "all")))
    }

    private func dashboardSortedInputs(_ inputs: [DashboardInput]) -> [DashboardInput] {
        let ranks = Dictionary(uniqueKeysWithValues: DashboardPlanPins.orderedIDs(in: dashboardPinnedPlanIDs).enumerated().map { ($0.element, $0.offset) })
        return inputs.filter(dashboardRowIsVisible).filter { input in dashboardFilter.map { dashboardFilterPhases(input).contains($0) } ?? true }.sorted {
            let leftRank = ranks[$0.request.schedule.id], rightRank = ranks[$1.request.schedule.id]
            if leftRank != nil || rightRank != nil, leftRank != rightRank { return (leftRank ?? .max) < (rightRank ?? .max) }
            let result: Bool
            switch dashboardSort {
            case .name: result = dashboardName($0).localizedStandardCompare(dashboardName($1)) == .orderedAscending
            case .status: result = dashboardPhase($0).rawValue < dashboardPhase($1).rawValue
            case .tusks: result = $0.request.schedule.config.destinationTargets.count < $1.request.schedule.config.destinationTargets.count
            case .timing: result = (dashboardOverview.observation(for: $0)?.lastSuccess ?? .distantPast) < (dashboardOverview.observation(for: $1)?.lastSuccess ?? .distantPast)
            case .calendar: result = (dashboardOverview.observation(for: $0)?.upcoming(at: controller.presentationDate).first?.0 ?? .distantFuture) < (dashboardOverview.observation(for: $1)?.upcoming(at: controller.presentationDate).first?.0 ?? .distantFuture)
            }
            if dashboardSort == .name { return dashboardSortAscending ? result : dashboardName($0).localizedStandardCompare(dashboardName($1)) == .orderedDescending }
            // Tie-breaks keep rows stable when several plans share a status or date.
            let reverse: Bool
            switch dashboardSort {
            case .status: reverse = dashboardPhase($1).rawValue < dashboardPhase($0).rawValue
            case .tusks: reverse = $1.request.schedule.config.destinationTargets.count < $0.request.schedule.config.destinationTargets.count
            case .timing: reverse = (dashboardOverview.observation(for: $1)?.lastSuccess ?? .distantPast) < (dashboardOverview.observation(for: $0)?.lastSuccess ?? .distantPast)
            case .calendar: reverse = (dashboardOverview.observation(for: $1)?.upcoming(at: controller.presentationDate).first?.0 ?? .distantFuture) < (dashboardOverview.observation(for: $0)?.upcoming(at: controller.presentationDate).first?.0 ?? .distantFuture)
            case .name: reverse = false
            }
            return result == reverse ? dashboardName($0).localizedStandardCompare(dashboardName($1)) == .orderedAscending : dashboardSortAscending ? result : reverse
        }
    }

    private func dashboardTable(_ inputs: [DashboardInput], width: CGFloat) -> some View {
        let sorted = dashboardSortedInputs(inputs)
        let savedIDs = Set(controller.dashboardInputs.map { $0.request.schedule.id })
        let hiddenCount = savedIDs.intersection(DashboardPlanVisibility.ids(dashboardHiddenPlanIDs)).count
        // Validate during rendering as well as on entry: an unmounted Dashboard
        // cannot observe a removal, and its first returning frame must be sharp.
        let activeExpansion = dashboardActiveExpansion
        // Keep both order and membership steady during an inline inspection.
        // Status text/counts stay live; explicit sort/filter actions still apply.
        let retained = activeExpansion == nil ? nil : dashboardFrozenOrder
        let byID = Dictionary(uniqueKeysWithValues: inputs.map { ($0.request.schedule.id, $0) })
        let allVisible = retained.map { ids in
            ids.compactMap { byID[$0] } + sorted.filter { !ids.contains($0.request.schedule.id) }
        } ?? sorted
        let visible = dashboardShowsAllPlans ? allVisible : Array(allVisible.prefix(3))
        return VStack(spacing: 10) {
            HStack(spacing: DashboardTableMetrics.columnSpacing) {
                ForEach(DashboardSort.allCases, id: \.rawValue) { column in
                    let iconOverhang: CGFloat = column == .timing ? 23 : 0
                    KeyboardButton {
                        if dashboardSort == column { dashboardSortAscending.toggle() }
                        else { dashboardSort = column; dashboardSortAscending = true }
                        if activeExpansion != nil {
                            dashboardFrozenOrder = dashboardSortedInputs(inputs).map { $0.request.schedule.id }
                        }
                    } label: {
                        dashboardColumnHeading(column)
                        .foregroundStyle(colorScheme == .dark
                            ? Color(white: 0.94) : Color(white: 0.18))
                        .frame(width: dashboardColumn(column.rawValue, width: width) + iconOverhang, height: 32, alignment: .leading)
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                        .elephantoClickableShape(cornerRadius: 8)
                    }.buttonStyle(.plain).elephantoKeyboardFocusable()
                        .keyboardControlLabel("Sort Elephantos by " + column.title)
                        .accessibilityValue(dashboardSort == column ? (dashboardSortAscending ? "Ascending" : "Descending") : "Not sorted")
                        .quickHelp("Sort by " + column.title)
                        .padding(.leading, -iconOverhang)
                        .frame(width: dashboardColumn(column.rawValue, width: width), alignment: .leading)
                }
            }.padding(.horizontal, DashboardTableMetrics.horizontalInset).padding(.vertical, 6)
                .fixedSize(horizontal: false, vertical: true)
                .background(ElephantoBalancedGlass(tint: accentTheme.fill(for: colorScheme), radius: 12, surface: .header))
                .background(LinearGradient(colors: colorScheme == .dark
                    ? [Color(red: 0.12, green: 0.20, blue: 0.28), Color(red: 0.10, green: 0.16, blue: 0.23)]
                    : [Color(red: 0.985, green: 0.98, blue: 0.965), Color(red: 0.95, green: 0.947, blue: 0.927)],
                                           startPoint: colorScheme == .dark ? .topLeading : .top,
                                           endPoint: colorScheme == .dark ? .bottomTrailing : .bottom),
                            in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(dashboardAccent
                    .opacity(colorScheme == .dark ? 0.36 : 0.22), lineWidth: 0.7))
                .background(NativeLayoutMarker("dashboard-table-header"))
            if visible.isEmpty {
                if inputs.isEmpty, hiddenCount > 0, hiddenCount == savedIDs.count, !dashboardShowHiddenElephantos {
                    DashboardHiddenPlansRecoveryRow(count: hiddenCount, width: width) {
                        // Recovery must reveal the rows even if a phase filter was selected before hiding.
                        requestShowingHiddenElephantos { dashboardFilter = nil }
                    }
                } else { dashboardEmptyState(hasPlans: !inputs.isEmpty) }
            }
            ForEach(visible, id: \.request.schedule.id) { input in
                let hidden = dashboardPlanIsHidden(input)
                let pinned = DashboardPlanPins.ids(in: dashboardPinnedPlanIDs).contains(input.request.schedule.id)
                let expanded = activeExpansion?.planID == input.request.schedule.id
                let attention = dashboardFilterPhases(input).contains(.attention)
                DashboardCardFocus(backgrounded: selection == .dashboard && activeExpansion != nil && !expanded,
                    id: input.request.schedule.id) {
                VStack(spacing: 0) {
                    ElephantoRowSwipeAction(id: "dashboard:" + input.request.schedule.id,
                        actions: dashboardSwipeActions(input), enabled: selection == .dashboard && !showingSyncHistory,
                        surface: dashboardCardSurface, cornerRadius: 0, allowsFullSwipe: false) {
                        dashboardRow(input, width: width)
                            .background(ElephantoBalancedGlass(tint: attention ? .orange : accentTheme.fill(for: colorScheme),
                                                            radius: 12, surface: .row))
                    }
                    .contextMenu {
                        Button("Modify Elephanto") { dashboardModifyFromSwipe(input) }.disabled(controller.isWorking)
                        Button(pinned ? "Unpin from Dashboard" : "Pin to Dashboard") { dashboardTogglePin(input) }
                            .accessibilityLabel((pinned ? "Unpin " : "Pin ") + dashboardName(input)
                                + (pinned ? " from Dashboard" : " to Dashboard"))
                        Button(hidden ? "Unhide from Dashboard" : "Hide from Dashboard") {
                            dashboardSetHidden(!hidden, for: input)
                        }
                    }
                    if let expansion = activeExpansion, expanded,
                       controller.selectedScheduleID == expansion.planID {
                        Divider().overlay(dashboardDetailBorder)
                        dashboardExpanded(input, section: expansion.section, width: width)
                            .frame(width: width, alignment: .leading)
                            .transition(.opacity)
                    }
                }
                .background {
                    Group {
                        if attention && !expanded {
                            Color.orange.opacity(colorScheme == .dark ? 0.08 : 0.055)
                        } else {
                            dashboardCardSurface.overlay {
                                if !attention {
                                    LinearGradient(colors: [
                                        dashboardAccent.opacity(colorScheme == .dark ? 0.08 : 0.045),
                                        dashboardAccent.opacity(colorScheme == .dark ? 0.025 : 0.015)
                                    ], startPoint: .leading, endPoint: .trailing)
                                }
                            }
                        }
                    }.allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    if pinned {
                        RoundedRectangle(cornerRadius: 12).fill(dashboardAccent.opacity(colorScheme == .dark ? 0.07 : 0.045))
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(
                    expanded ? (attention ? Color.orange : dashboardAccent).opacity(colorScheme == .dark ? 0.8 : 0.65)
                        : attention ? Color.orange.opacity(0.36) : dashboardDetailBorder,
                    lineWidth: expanded ? 1.5 : 1))
                }
                .background(NativeLayoutMarker("dashboard-plan-card-" + input.request.schedule.id))
            }
            if allVisible.count > 3 {
                let remaining = allVisible.count - 3
                let label = dashboardShowsAllPlans ? "Show fewer plans"
                    : "Show \(remaining) more " + (remaining == 1 ? "plan" : "plans")
                KeyboardButton {
                    playControlSound()
                    if dashboardShowsAllPlans,
                       let expandedID = activeExpansion?.planID,
                       !allVisible.prefix(3).contains(where: { $0.request.schedule.id == expandedID }) {
                        dashboardExpansion = nil
                        dashboardFrozenOrder = nil
                    }
                    dashboardShowsAllPlans.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Text(label).font(.system(size: 12.5, weight: .semibold))
                        Image(systemName: dashboardShowsAllPlans ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold)).accessibilityHidden(true)
                    }
                    .foregroundStyle(dashboardAccent).frame(maxWidth: .infinity).padding(.vertical, 9)
                    .contentShape(RoundedRectangle(cornerRadius: 10))
                    .background(ElephantoBalancedGlass(tint: accentTheme.fill(for: colorScheme), radius: 10, surface: .control))
                    .background {
                        RoundedRectangle(cornerRadius: 10).fill(dashboardCardSurface)
                            .overlay(RoundedRectangle(cornerRadius: 10)
                                .fill(dashboardAccent.opacity(colorScheme == .dark ? 0.045 : 0.025)))
                    }
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(dashboardAccent.opacity(
                        colorScheme == .dark ? 0.28 : 0.19), lineWidth: 1))
                    .modifier(ElephantoNativeCompactHoverGlow(tint: dashboardAccent, radius: 10,
                        marker: "dashboard-more-plans-hover"))
                }
                .customHoverHighlight().buttonStyle(.plain).elephantoKeyboardFocusable()
                .keyboardControlLabel(label)
                .background(NativeLayoutMarker("dashboard-more-plans"))
            }
        }
        .frame(width: width, alignment: .leading)
        .background(NativeLayoutMarker("dashboard-table"))
        .modifier(DashboardExpansionMotion(expansion: activeExpansion))
    }

    /// Name uses a compact folder/title group; Status retains its row icon slot.
    /// Tusks starts inside its value column; timing uses the shared gutter.
    private func dashboardColumnHeading(_ column: DashboardSort) -> some View {
        let symbol = Group {
            if column == .name {
                Image(systemName: "folder.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ElephantoReadableTint(dashboardAccent))
                    .frame(width: 24, height: 24)
            } else if column == .tusks {
                TusksIcon(width: 17, height: 18)
                    .elephantoArtworkHoverFeedback()
            } else {
                Image(systemName: column.icon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ElephantoReadableTint(dashboardAccent))
            }
        }
            .frame(width: column == .name ? 24 : 17, height: column == .name ? 24 : 20)
            .accessibilityHidden(true)
            .background(NativeLayoutMarker("dashboard-heading-icon-" + String(column.rawValue)))
        let label = HStack(spacing: 6) {
            Text(column.title).font(.system(size: 12, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
                .background(NativeLayoutMarker("dashboard-heading-" + String(column.rawValue)))
            Image(systemName: dashboardSort == column ? (dashboardSortAscending ? "chevron.up" : "chevron.down") : "chevron.up.chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .frame(width: 10).accessibilityHidden(true)
        }
        return Group {
            if column == .name {
                HStack(spacing: 8) { symbol; label }
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if column == .calendar {
                HStack(spacing: 6) { symbol; label }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else if column == .tusks {
                HStack(spacing: 6) { symbol; label }
                    .background(NativeLayoutMarker("dashboard-heading-group-2"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 32)
                    .modifier(DashboardHeaderArtworkHover())
            } else if column == .timing {
                HStack(spacing: 6) { symbol; label }
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                label.padding(.leading, DashboardTableMetrics.leadingIconSlots[column.rawValue])
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .leading) {
                        symbol.offset(x: column == .tusks || column == .timing ? -23 : 0)
                    }
            }
        }
    }

    private func dashboardEmptyState(hasPlans: Bool) -> some View {
        let phase = hasPlans ? dashboardFilter : nil
        let tint = phase == .attention ? Color.green : dashboardAccent
        let title: String
        let detail: String
        switch phase {
        case .running:
            title = "No Elephantos are running"
            detail = "When a backup starts, its progress will appear here."
        case .watching:
            title = "No Elephantos are watching"
            detail = "Live plans appear here while watching for source changes."
        case .scheduled:
            title = "No scheduled Elephantos"
            detail = "Plans with automatic runs will appear here."
        case .attention:
            title = "Nothing needs attention"
            detail = "No plans are currently reporting an issue."
        case .paused:
            title = "No paused Elephantos"
            detail = "Plans appear here when you pause their automatic runs."
        case .stopped:
            title = "No stopped Elephantos"
            detail = "Plans appear here when their automatic runs are stopped."
        case .checking:
            title = "No checks in progress"
            detail = "Plans appear here while their folders are being checked."
        case nil:
            title = "Create your first Elephanto"
            detail = "Add a plan below to start protecting a folder."
        }
        return HStack(spacing: 16) {
            DashboardEmptySymbol(systemName: phase == .attention ? "checkmark.shield" : phase?.icon ?? "folder.badge.plus")
                .font(.system(size: 25, weight: .medium))
                .foregroundStyle(ElephantoReadableTint(tint))
                .frame(width: 54, height: 54)
                .background(NativeLayoutMarker("dashboard-empty-icon"))
                .background(tint.opacity(colorScheme == .dark ? 0.14 : 0.09),
                            in: RoundedRectangle(cornerRadius: 16))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(detail).font(.system(size: 11.5))
                    .foregroundStyle(dashboardSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if hasPlans {
                KeyboardButton {
                    playControlSound()
                    dashboardExpansion = nil
                    dashboardFrozenOrder = nil
                    dashboardFilter = nil
                } label: {
                    Label("Show all Elephantos", systemImage: "square.grid.2x2")
                        .font(.system(size: 11, weight: .semibold))
                        .fixedSize()
                }
                .buttonStyle(DashboardDetailButtonStyle(tint: dashboardAccent, height: 32))
                .elephantoKeyboardFocusable()
                .keyboardControlLabel("Show all Elephantos")
            }
        }
        .padding(22).frame(maxWidth: .infinity, minHeight: 110, alignment: .leading)
        .elephantoBalancedGlass(tint: tint, radius: 14, surface: .band)
        .background(LinearGradient(colors: [tint.opacity(colorScheme == .dark ? 0.09 : 0.045),
                                            tint.opacity(colorScheme == .dark ? 0.035 : 0.015)],
                                   startPoint: .leading, endPoint: .trailing),
                    in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(tint.opacity(colorScheme == .dark ? 0.22 : 0.14)))
        .accessibilityElement(children: .contain)
        .background(NativeLayoutMarker("dashboard-empty-state"))
    }

    var elephantoWelcome: some View {
        ElephantoOnboardingCard(symbol: "square.grid.2x2", tint: dashboardCreationTint,
            title: "Welcome to Elephanto",
            detail: "Keep the folders you care about backed up, your way.") {
            ElephantoOnboardingArtwork(name: "EmptyDashboardWelcome")
        } action: {
            firstElephantoCreationAction(confirmUnsavedChanges: true)
        }
        .foregroundStyle(dashboardPrimaryText)
        .frame(maxWidth: .infinity)
        .background(NativeLayoutMarker("elephanto-first-plan-welcome"))
    }

    private func dashboardColumn(_ index: Int, width: CGFloat) -> CGFloat {
        // Allocate the text widths first, then restore each row's icon slot.
        // Status and Tusks therefore have equal distances between value starts.
        let valueWidth = max(0, width - 2 * DashboardTableMetrics.horizontalInset
            - 4 * DashboardTableMetrics.columnSpacing - DashboardTableMetrics.leadingIconSlots.reduce(0, +))
        let actions = min(104, max(96, valueWidth * 0.14))
        if index == 4 { return actions }
        return max(0, valueWidth - actions) * ([0.225, 0.19, 0.19, 0.24][index] / 0.845)
            + DashboardTableMetrics.leadingIconSlots[index]
    }

    private func dashboardName(_ input: DashboardInput) -> String {
        let name = URL(fileURLWithPath: input.request.schedule.config.source).lastPathComponent
        return name.isEmpty ? "Elephanto" : name
    }

    private func dashboardRow(_ input: DashboardInput, width: CGFloat) -> some View {
        return HStack(alignment: .center, spacing: DashboardTableMetrics.columnSpacing) {
            dashboardPlanCell(input)
                .allowsHitTesting(false).frame(width: dashboardColumn(0, width: width), alignment: .leading)

                .background(NativeLayoutMarker("dashboard-cell-\(input.request.schedule.id)-0"))
            dashboardStatusCell(input).frame(width: dashboardColumn(1, width: width), alignment: .leading)
                .background(NativeLayoutMarker("dashboard-cell-\(input.request.schedule.id)-1"))
            dashboardTusksCell(input).background(NativeLayoutMarker("dashboard-tusks-content-" + input.request.schedule.id))
                .allowsHitTesting(false).frame(width: dashboardColumn(2, width: width), alignment: .leading)
                .background(NativeLayoutMarker("dashboard-cell-\(input.request.schedule.id)-2"))
            dashboardTimingCell(input)
                .allowsHitTesting(false).frame(width: dashboardColumn(3, width: width), alignment: .leading)
                .background(NativeLayoutMarker("dashboard-cell-\(input.request.schedule.id)-3"))
            dashboardCalendarCell(input).frame(width: dashboardColumn(4, width: width), alignment: .leading)
                .background(NativeLayoutMarker("dashboard-cell-\(input.request.schedule.id)-4"))
        }.padding(.horizontal, DashboardTableMetrics.horizontalInset).padding(.vertical, 15)
            .fixedSize(horizontal: false, vertical: true)
            .overlayPreferenceValue(DashboardTimingBoundsKey.self) { anchors in
                GeometryReader { geometry in
                    if (dashboardOverview.observation(for: input)?.snapshot.states.count ?? 0) > 1,
                       let trailing = anchors.map({ geometry[$0].maxX }).max() {
                        let leading = DashboardTableMetrics.horizontalInset + dashboardColumn(0, width: width)
                            + DashboardTableMetrics.columnSpacing
                        Rectangle().fill(dashboardDetailBorder)
                            .frame(width: max(0, trailing - leading), height: 1)
                            .background(NativeLayoutMarker("dashboard-destination-divider-" + input.request.schedule.id))
                            .offset(x: leading, y: 63)
                    }
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            .background {
                KeyboardButton { dashboardToggleRow(input) } label: {
                    Color.clear.contentShape(Rectangle())
                }.customHoverHighlight().buttonStyle(.plain).elephantoClickableShape(cornerRadius: 12).elephantoKeyboardFocusable()
                    .keyboardControlLabel("Show Tusks for " + dashboardName(input))
                    .accessibilityValue(dashboardExpansion?.planID == input.request.schedule.id ? "Expanded" : "Collapsed")
                    .quickHelp("Click this row to expand or collapse its details.")
            }
            .overlay(alignment: .topLeading) {
                DashboardPinnedIndicator(isPinned: DashboardPlanPins.ids(in: dashboardPinnedPlanIDs).contains(input.request.schedule.id),
                    planID: input.request.schedule.id, tint: dashboardAccent)
                    .padding(.leading, 3).padding(.top, 4)
            }
            .background(NativeLayoutMarker("dashboard-row-" + input.request.schedule.id))
            .modifier(DashboardRowHover(tint: dashboardFilterPhases(input).contains(.attention) ? .orange : dashboardAccent,
                selected: dashboardExpansion?.planID == input.request.schedule.id))
            .accessibilityElement(children: .contain)
    }

    private func dashboardPlanCell(_ input: DashboardInput) -> some View {
        let tint: Color = dashboardPhase(input) == .attention ? .orange : input.request.schedule.config.isArchiveOnly ? .green : blue
        return HStack(spacing: 8) {
                DashboardAnimatedSymbol(systemName: input.request.schedule.config.isArchiveOnly ? "lock" : "folder",
                    phase: dashboardPhase(input), folder: true)
                    .font(.system(size: 16)).foregroundStyle(ElephantoReadableTint(tint))
                    .frame(width: 32, height: 36)
                    .background(NativeLayoutMarker("dashboard-folder-icon-" + input.request.schedule.id))
                    .background(ElephantoBalancedGlass(tint: tint, radius: 8, surface: .icon))
                    .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 4) {
                    Text(dashboardName(input)).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                    if dashboardPlanIsHidden(input) {
                        Label("Hidden", systemImage: "eye.slash")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(ElephantoSecondaryText())
                            .accessibilityLabel("Hidden")
                            .background(NativeLayoutMarker("dashboard-hidden-status-" + input.request.schedule.id))
                    }
                    HStack(spacing: 4) {
                        ElephantoModeMotionIcon(mode: input.request.schedule.config.resolvedSyncMode, repeats: true)
                            .font(.system(size: 11, weight: .medium)).frame(width: 14, height: 14)
                            .background(NativeLayoutMarker("dashboard-mode-icon-" + input.request.schedule.id))
                        Text(input.request.schedule.config.isArchiveOnly ? "Archival" : input.request.schedule.config.resolvedSyncMode.title)
                    }.font(.system(size: 12)).foregroundStyle(ElephantoReadableTint(
                        input.request.schedule.config.resolvedSyncMode == .live ? blue :
                            input.request.schedule.config.isArchiveOnly ? .green : .purple))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dashboardModifyFromSwipe(_ input: DashboardInput) {
        guard !controller.isWorking, controller.selectSchedule(id: input.request.schedule.id) else { return }
        performBackupRecovery(.modifyPlan)
    }
    private func dashboardSwipeActions(_ input: DashboardInput) -> [ElephantoRowSwipeItem] {
        let hidden = dashboardPlanIsHidden(input)
        let pinned = DashboardPlanPins.ids(in: dashboardPinnedPlanIDs).contains(input.request.schedule.id)
        return [
            .init(id: "modify", title: "Modify Elephanto", symbol: "square.and.pencil", enabled: !controller.isWorking,
                help: "Edit this Elephanto’s folders and backup settings.",
                accessibilityLabel: "Modify Elephanto " + dashboardName(input), action: { dashboardModifyFromSwipe(input) }),
            .init(id: "pin", title: pinned ? "Unpin from Dashboard" : "Pin to Dashboard", symbol: pinned ? "pin.slash" : "pin",
                help: pinned ? "Remove this Elephanto’s Dashboard pin. Backups and schedules stay unchanged."
                    : "Keep this Elephanto at the top of Dashboard. Backups and schedules stay unchanged.",
                accessibilityLabel: (pinned ? "Unpin " : "Pin ") + dashboardName(input)
                    + (pinned ? " from Dashboard" : " to Dashboard"), action: { dashboardTogglePin(input) }),
            .init(id: "visibility", title: hidden ? "Unhide" : "Hide", symbol: hidden ? "eye" : "eye.slash",
                help: hidden ? "Show this Elephanto on Dashboard. Backup activity stays unchanged."
                    : "Hide this Elephanto from Dashboard. Backups and schedules keep running.",
                accessibilityLabel: (hidden ? "Unhide " : "Hide ") + dashboardName(input) + " on Dashboard",
                action: { dashboardSetHidden(!hidden, for: input) })
        ]
    }

    private func dashboardPlanIsHidden(_ input: DashboardInput) -> Bool {
        DashboardPlanVisibility.ids(dashboardHiddenPlanIDs).contains(input.request.schedule.id)
    }
    private func dashboardRowIsVisible(_ input: DashboardInput) -> Bool {
        dashboardShowHiddenElephantos || !dashboardPlanIsHidden(input)
    }
    private func dashboardSetHidden(_ hidden: Bool, for input: DashboardInput) {
        let id = input.request.schedule.id
        guard controller.dashboardInputs.contains(where: { $0.request.schedule.id == id }) else { return }
        requestPlanHidden(hidden, id: id)
        dashboardReconcileFocus()
    }

    private func dashboardTogglePin(_ input: DashboardInput) {
        playControlSound()
        dashboardApplyPins(DashboardPlanPins.toggling(input.request.schedule.id, in: dashboardPinnedPlanIDs))
    }

    private func dashboardApplyPins(_ encoded: String) {
        dashboardPinnedPlanIDs = encoded
        if let order = dashboardFrozenOrder { dashboardFrozenOrder = DashboardPlanPins.ordering(order, encoded: encoded) }
    }


    func dashboardDestinationPhase(_ input: DashboardInput, state: BackupController.DestinationBackupState) -> DashboardPhase {
        if dashboardPresentedAccessHold(for: input, target: state.target) != nil { return .attention }
        guard let entry = dashboardOverview.observation(for: input) else { return .checking }
        if controller.manualBackupIsWorking(forPlanID: input.request.schedule.id, target: state.target) {
            let transferring = input.request.schedule.config.isLive
                ? entry.liveCopyingTargets.contains(state.target) : entry.transferringTargets.contains(state.target)
            return transferring ? .running : .checking
        }
        return entry.destinationObservation(state).phase(at: controller.presentationDate,
            globallyPaused: controller.backupAutomationIsBlocked,
            backgroundIssue: controller.syncState == .backgroundUnavailable, backgroundStarting: controller.syncState == .backgroundStarting)
    }

    func dashboardNextRunPresentation(_ input: DashboardInput, state: BackupController.DestinationBackupState) -> DashboardNextRunPresentation {
        if dashboardPresentedAccessHold(for: input, target: state.target) != nil { return .status("Waiting for access") }
        guard let entry = dashboardOverview.observation(for: input) else { return .status("Checking…") }
        let shown = controller.presentingManualBackupState(state, forPlanID: input.request.schedule.id)
        if shown.recoveryFailure == nil,
           controller.manualBackupIsWorking(forPlanID: input.request.schedule.id, target: state.target) {
            return .status(controller.manualBackupProgressTitle)
        }
        return entry.destinationObservation(shown).nextRunPresentation(at: controller.presentationDate,
            globallyPaused: controller.backupAutomationIsBlocked,
            backgroundIssue: controller.syncState == .backgroundUnavailable, backgroundStarting: controller.syncState == .backgroundStarting)
    }

    private func dashboardStatusCell(_ input: DashboardInput) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let entry = dashboardOverview.observation(for: input) {
                ForEach(Array(entry.snapshot.states.enumerated()), id: \.element.id) { index, state in
                    let shown = controller.presentingManualBackupState(state, forPlanID: input.request.schedule.id)
                    let phase = dashboardDestinationPhase(input, state: shown)
                    let access = dashboardPresentedAccessHold(for: input, target: state.target)
                    if shown.dashboardFailure != nil || access != nil {
                        KeyboardButton { dashboardShowIssue(input, target: state.target) } label: {
                            dashboardDestinationStatus(shown, phase: phase, detailOverride: access?.title).contentShape(Rectangle())
                        }.elephantoPlainGlassButton(radius: 8).elephantoKeyboardFocusable()
                            .keyboardControlLabel("Review " + ElephantoDestinationLabel.title(index: index) + " error for " + dashboardName(input))
                            .quickHelp("Review this destination's issue without closing the plan.")
                    } else {
                        dashboardDestinationStatus(shown, phase: phase, detailOverride:
                            controller.manualBackupIsWorking(forPlanID: input.request.schedule.id, target: state.target)
                                ? controller.manualBackupProgressTitle : nil).allowsHitTesting(false)
                    }
                }
            } else {
                HStack(spacing: 6) { DashboardAnimatedSymbol(systemName: "ellipsis.circle", phase: .checking); Text("Checking") }
                    .font(.system(size: 11)).foregroundStyle(ElephantoReadableTint(.blue)).frame(height: 44)
            }
        }
    }

    private func dashboardDestinationStatus(_ state: BackupController.DestinationBackupState, phase: DashboardPhase, detailOverride: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 6) {
            DashboardAnimatedSymbol(systemName: phase.icon, phase: phase).font(.system(size: 15, weight: .medium))
                .foregroundStyle(ElephantoReadableTint(phase.symbolColor)).frame(width: 17)
                .background(NativeLayoutMarker("dashboard-status-icon-" + state.target))
            VStack(alignment: .leading, spacing: 3) {
                Text(phase.title).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ElephantoReadableTint(phase.color))
                Text(detailOverride ?? state.dashboardFailure?.title
                    ?? (phase == .watching ? "For source changes" : phase == .scheduled ? "Automatic runs on" : phase == .running ? "Backing up files" : phase.title))
                    .font(.system(size: 11)).foregroundStyle(dashboardSecondaryText).lineLimit(2)
            }
            .background(NativeLayoutMarker("dashboard-status-text-" + state.target))
        }.frame(maxWidth: .infinity, alignment: .leading).frame(height: 44, alignment: .leading)
    }

    private func dashboardShowIssue(_ input: DashboardInput, target: String) {
        let expansion = DashboardExpansion(planID: input.request.schedule.id, section: .tusks)
        if dashboardExpansion != expansion { dashboardExpand(input, section: .tusks) }
        else { playControlSound() }
        guard dashboardExpansion == expansion, controller.selectedScheduleID == expansion.planID,
              let index = input.request.schedule.config.destinationTargets.firstIndex(of: target) else { return }
        dashboardSelectedDestinationIndex = index
    }

    private func dashboardTusksCell(_ input: DashboardInput) -> some View {
        VStack(alignment: .leading, spacing: 8) {
                if let entry = dashboardOverview.observation(for: input) {
                    ForEach(Array(entry.snapshot.states.enumerated()), id: \.element.id) { index, state in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(index == 0 ? "PRIMARY" : "SECONDARY").font(.system(size: 8, weight: .semibold)).fixedSize()
                                .foregroundStyle(ElephantoReadableTint(index == 0 ? primaryRoleColor : teal))
                                .padding(.horizontal, 5).padding(.vertical, 3)
                                .background(ElephantoBalancedGlass(tint: index == 0 ? primaryRoleColor : teal, radius: 4, surface: .badge))
                                .background((index == 0 ? primaryRoleColor : teal).opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                            Text(URL(fileURLWithPath: state.target).lastPathComponent)
                                .font(.system(size: 11.5)).foregroundStyle(dashboardSecondaryText).lineLimit(1).truncationMode(.middle)
                                .quickHelp(state.target)
                        }.frame(height: 44, alignment: .leading)
                    }
                } else { Text("Checking Tusks…").font(.system(size: 10)).frame(height: 44) }
            }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dashboardTimingCell(_ input: DashboardInput) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let entry = dashboardOverview.observation(for: input) {
                ForEach(entry.snapshot.states) { state in
                    let lastSuccess = entry.destinationObservation(state).lastSuccess
                    let nextRun = dashboardNextRunPresentation(input, state: state)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(lastSuccess.map(dashboardSuccessDate) ?? "Not recorded")
                            .font(.system(size: 11, weight: .semibold)).lineLimit(1)
                            .quickHelp(lastSuccess.map { BackupTimeDisplay.dateTime($0, format: hourFormat) } ?? "No successful run recorded")
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(nextRun.description(formatDate: dashboardCompactDate))
                                .font(.system(size: 10.5)).foregroundStyle(dashboardSecondaryText).lineLimit(2)
                                .background(NativeLayoutMarker("dashboard-next-run-value-" + input.request.schedule.id + "-" + state.id))
                            if let protection = nextRun.archiveProtection(configuration: input.request.schedule.config,
                                                                          destinationIsCurrent: state.isCurrent) {
                                DashboardNextArchiveProtectionIcon(status: protection)
                                    .foregroundStyle(ElephantoReadableTint(protection.protectionEnabled ? .blue : .orange))
                                    .background(NativeLayoutMarker("dashboard-next-archive-protection-" + input.request.schedule.id + "-" + state.id + "-" + String(protection.protectionEnabled)))
                            }
                        }
                    }.frame(height: 44, alignment: .leading)
                        .anchorPreference(key: DashboardTimingBoundsKey.self, value: .bounds) { [$0] }
                        .background(NativeLayoutMarker("dashboard-timing-label-" + input.request.schedule.id + "-" + state.id))
                }
            } else { Text("Checking…").font(.system(size: 11)).frame(height: 44) }
        }
    }

    func dashboardCompactDate(_ date: Date) -> String {
        let day = Calendar.current.isDate(date, equalTo: controller.presentationDate, toGranularity: .year)
            ? date.formatted(.dateTime.month(.abbreviated).day())
            : date.formatted(.dateTime.month(.abbreviated).day().year())
        return day + " · " + BackupTimeDisplay.time(date, format: hourFormat)
    }

    private func dashboardSuccessDate(_ date: Date) -> String {
        let elapsed = controller.presentationDate.timeIntervalSince(date)
        if elapsed >= 0 && elapsed < 86_400 {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .short
            return formatter.localizedString(for: date, relativeTo: controller.presentationDate)
        }
        return dashboardCompactDate(date)
    }

    private func dashboardCalendarCell(_ input: DashboardInput) -> some View {
        let expanded = dashboardExpansion == DashboardExpansion(planID: input.request.schedule.id, section: .calendar)
        return VStack(alignment: .trailing, spacing: 6) {
            if dashboardPhase(input) == .attention {
                KeyboardButton { dashboardExpand(input, section: .tusks) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text("Review")
                    }
                }.buttonStyle(DashboardDetailButtonStyle(tint: Color(red: 0.66, green: 0.32, blue: 0.08), prominent: true, fillsWidth: true, height: 28))
                    .elephantoKeyboardFocusable().keyboardControlLabel("Review issue for " + dashboardName(input))
                    .background(NativeLayoutMarker("dashboard-review-" + input.request.schedule.id))
            }
            KeyboardButton { dashboardExpand(input, section: .calendar) } label: {
                HStack(spacing: 5) {
                    CalendarSavingsIcon(size: 12)
                    Text(expanded ? "Hide" : "View")
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .semibold))
                }
            }.customHoverHighlight()
                .buttonStyle(DashboardDetailButtonStyle(tint: dashboardPrimaryText, fillsWidth: true, height: 28,
                    tableGlassTint: accentTheme.fill(for: colorScheme), shinyHoverMarker: "dashboard-calendar-hover"))
                .elephantoKeyboardFocusable()
                .keyboardControlLabel((expanded ? "Hide" : "Show") + " calendar for " + dashboardName(input))
                .quickHelp((expanded ? "Hide" : "Show") + " calendar for " + dashboardName(input))
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .background(NativeLayoutMarker("dashboard-calendar-" + input.request.schedule.id))
        }.frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func dashboardToggleRow(_ input: DashboardInput) {
        if dashboardExpansion?.planID == input.request.schedule.id {
            playControlSound()
            dashboardExpansion = nil
            dashboardFrozenOrder = nil
        } else {
            dashboardExpand(input, section: .tusks)
        }
    }

    func dashboardExpand(_ input: DashboardInput, section: DashboardExpansion.Section) {
        let next = DashboardExpansion(planID: input.request.schedule.id, section: section)
        if dashboardExpansion == next { playControlSound(); dashboardExpansion = nil; dashboardFrozenOrder = nil; return }
        let order = dashboardFrozenOrder ?? dashboardSortedInputs(controller.dashboardInputs).map { $0.request.schedule.id }
        guard controller.selectSchedule(id: next.planID) else { return }
        dashboardFrozenOrder = order
        playControlSound()
        if section == .tusks {
            dashboardSelectedDestinationIndex = dashboardOverview.observation(for: input)?.snapshot.states.firstIndex {
                $0.dashboardFailure != nil || $0.verification == "Needs attention"
            } ?? 0
        }
        dashboardExpansion = next
    }

    @ViewBuilder private func dashboardExpanded(_ input: DashboardInput, section: DashboardExpansion.Section, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if section == .calendar {
                if let entry = dashboardOverview.observation(for: input) {
                    DashboardBackupCalendarCard(events: [], destinations: entry.snapshot.activities,
                        config: input.request.schedule.config,
                        nextArchiveDate: entry.upcoming(at: controller.presentationDate).first(where: { $0.1 == "Archival" })?.0,
                        skipNextArchive: entry.control.skipNextRun, runtimeControl: entry.control,
                        referenceDate: controller.presentationDate, selectedElephantoName: dashboardName(input),
                        panelColor: panelColor, borderColor: borderColor,
                        reviewFailure: { selection = .history }, inline: true, inlineWidth: max(0, width - 32),
                        savingsContent: AnyView(DashboardSavingsSection(
                            requests: RetainedSavingsReader.requests(controller.installedSchedules),
                            preferredID: input.request.schedule.id, ledgerURL: controller.cleanupSavingsURL,
                            revision: controller.dashboardInputs.map { item in
                                (dashboardOverview.observation(for: item)?.snapshot.states ?? []).map {
                                    String(describing: $0.lastChangedSync) + String(describing: $0.lastArchive)
                                }.joined(separator: ",")
                            }.joined(separator: ";"))), copiedHistoryRequest: input.request)
                        .id(input.request.schedule.id)
                } else { HStack(spacing: 8) { ElephantoOperationIndicator(); Text("Loading calendar…") } }
            } else {
                // Recovery belongs to this row's destination eye. The shared
                // editor's access message may describe a different selected plan.
                ForEach(dashboardOverview.observation(for: input)?.snapshot.states ?? []) { state in
                    if state.recoveryFailure?.recoveryActions.contains(.cancelArchiveRetry) == true {
                        KeyboardButton("Cancel archive retry", systemImage: "xmark.circle") {
                            performBackupRecovery(.cancelArchiveRetry, target: state.target)
                        }
                        .buttonStyle(ElephantoCancellationButtonStyle())
                        .elephantoKeyboardFocusable().disabled(controller.isWorking)
                        .keyboardControlLabel("Cancel archive retry for " + state.target)
                    }
                }
                dashboardMergedTusks(input: input, width: width - 32)
                    .task(id: controller.dashboardDataRequest) {
                        if let request = controller.dashboardDataRequest { await dashboardData.refresh(request) }
                    }
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(NativeLayoutMarker("dashboard-expanded"))
            .elephantoBalancedGlass(surface: .badge)
            .background { Rectangle().fill(dashboardDetailSurface) }
            .accessibilityElement(children: .contain)
    }
}
