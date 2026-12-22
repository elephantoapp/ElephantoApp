import SwiftUI
import Darwin
import AppKit
import QuickLook
import UniformTypeIdentifiers

enum RestoreColumnSizing {
    static func minimumFraction(contentWidth: CGFloat, headerWidth: CGFloat) -> Double {
        min(0.70, max(0.25, headerWidth / max(1, contentWidth)))
    }

    static func clamped(_ fraction: Double, minimum: Double = 0.25) -> Double {
        min(0.70, max(minimum, fraction.isFinite ? fraction : 0.45))
    }
}

/// A real drag surface, with a resize cursor and native keyboard/VoiceOver adjustment.
/// NSSlider participates in the existing page Tab order without opening a menu.
struct RestoreColumnDragHandle: NSViewRepresentable {
    @Binding var fraction: Double
    let contentWidth: CGFloat
    let minimumFraction: Double

    final class Handle: NSSlider {
        var onChange: (Double) -> Void = { _ in }
        var contentWidth: CGFloat = 1
        private var startX: CGFloat = 0
        private var startFraction = 0.45
        override func draw(_ dirtyRect: NSRect) {}
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            startX = event.locationInWindow.x; startFraction = doubleValue
        }
        override func mouseDragged(with event: NSEvent) {
            update(startFraction + Double((event.locationInWindow.x - startX) / max(1, contentWidth)))
        }
        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 123: update(doubleValue - 0.05)
            case 124: update(doubleValue + 0.05)
            case 36, 49: break
            default: super.keyDown(with: event)
            }
        }
        override func accessibilityPerformIncrement() -> Bool { update(doubleValue + 0.05); return true }
        override func accessibilityPerformDecrement() -> Bool { update(doubleValue - 0.05); return true }
        private func update(_ value: Double) {
            doubleValue = RestoreColumnSizing.clamped(value, minimum: minValue); onChange(doubleValue)
        }
    }
    func makeNSView(context: Context) -> Handle {
        let view = Handle()
        view.minValue = 0.25; view.maxValue = 0.70
        view.focusRingType = .none
        view.identifier = NSUserInterfaceItemIdentifier("Resize Folders and Files columns")
        view.setAccessibilityLabel("Resize Folders and Files columns")
        view.setAccessibilityHelp("Drag left or right, or use the Left and Right arrow keys.")
        return view
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Handle, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 22, height: proposal.height ?? 440)
    }
    func updateNSView(_ view: Handle, context: Context) {
        view.minValue = minimumFraction
        view.doubleValue = RestoreColumnSizing.clamped(fraction, minimum: minimumFraction)
        view.contentWidth = contentWidth
        view.onChange = { fraction = $0 }
    }
}

/// A quiet folder scan, with no perpetual spinner or layout changes between frames.
enum RestoreContentsMotion {
    static func allowsAnimation(reduceMotion: Bool, active: Bool) -> Bool {
        !reduceMotion && active
    }

    static func opacity(for dot: Int, elapsed: TimeInterval) -> Double {
        let phase = (max(0, elapsed).truncatingRemainder(dividingBy: 1.5) / 1.5)
        let distance = abs(phase - Double(dot) / 3)
        return 0.3 + 0.7 * max(0, 1 - min(distance, 1 - distance) * 3)
    }
}

struct RestoreContentsLoadingIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.elephantoMotionOverride) private var motionOverride
    @State private var startedAt = Date()
    var phaseOverride: TimeInterval? = nil
    // Fixtures can request a static frame, but cannot bypass macOS Reduce Motion.
    var forceReducedMotion = false

    private var animates: Bool {
        RestoreContentsMotion.allowsAnimation(reduceMotion: reduceMotion || forceReducedMotion, active: scenePhase == .active) &&
            (motionOverride ?? (ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil))
    }

    // Keep the animation's conditional Timeline tree behind one stable view type.
    // Restore can show its discovery state without preparing that tree in the page layout.
    var body: some View { AnyView(animationContent) }

    private var animationContent: some View {
        Group {
            if !animates {
                artwork(at: nil)
            } else if let phaseOverride {
                artwork(at: phaseOverride)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { timeline in
                    artwork(at: timeline.date.timeIntervalSince(startedAt))
                }
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
        .onAppear { startedAt = Date() }
        .onChange(of: animates) { enabled in if enabled { startedAt = Date() } }
    }

    private func artwork(at elapsed: TimeInterval?) -> some View {
        VStack(spacing: 2) {
            Image(systemName: "folder.fill").font(.system(size: 16))
            HStack(spacing: 3) {
                ForEach(0..<3) { dot in
                    Circle().frame(width: 3, height: 3)
                        .opacity(elapsed.map { RestoreContentsMotion.opacity(for: dot, elapsed: $0) } ?? 0.65)
                }
            }
        }
        .foregroundStyle(ElephantoReadableTint(Color.accentColor))
    }
}

enum RestoreFolderPalette {
    static func color(for path: String, scheme: ColorScheme) -> Color {
        guard !path.isEmpty else { return ElephantoDestinationColor.source(for: scheme) }
        // Use actual relative-path depth, independent of the capped visual
        // indentation. Siblings match; each deeper level changes accent.
        let depth = path.split(separator: "/").count
        let hues: [Double] = [0.76, 0.47, 0.08, 0.34, 0.92, 0.64]
        return Color(hue: hues[(depth - 1) % hues.count],
                     saturation: scheme == .dark ? 0.58 : 0.78,
                     brightness: scheme == .dark ? 0.94 : 0.72)
    }
}

struct RestoreSearchRequest: Equatable {
    let planID: String
    let relativePath: String
    let destinationTarget: String?
    let archivePath: String?
    let requestID: UUID

    init(planID: String, relativePath: String, destinationTarget: String? = nil,
         archivePath: String? = nil, requestID: UUID = UUID()) {
        self.planID = planID
        self.relativePath = relativePath
        self.destinationTarget = destinationTarget
        self.archivePath = archivePath
        self.requestID = requestID
    }
}

// Restore entry point. The empty state follows the Restore Center visual design.
extension RemindersContentView {
    func restoreContent(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 12) {
            if controller.hasInstalledSchedule || restoreBrowserModel.isExternalArchive {
                RestoreBrowseContent(controller: controller, model: restoreBrowserModel,
                                     plans: presentationVisibleSchedules,
                                     statusPresentation: syncStatusPresentation,
                                     searchRequest: restoreSearchRequest, compact: compact, blue: blue,
                                     panelColor: panelColor, borderColor: borderColor,
                                     playSound: playControlSound,
                                     editArchiveLocation: { controller.setNewElephantoPlan(false); selection = .elephantoPlan },
                                     runRetentionArchive: { runRetentionArchive(planID: $0, target: $1) },
                                     commonStatus: { states, destinationSelection in
                                         AnyView(commonStatusSection(states: states, destinationSelection: destinationSelection))
                                     })
            } else {
                emptyStateCard(
                    illustration: "EmptyRestoreRecovery",
                    symbol: "arrow.uturn.backward",
                    message: "No backups to restore yet",
                    detail: "Create an Elephanto plan to start backing up your files."
                )
                if let error = restoreBrowserModel.error {
                    ElephantoInlineNoticeMessage(message: error, severity: .failure)
                        .accessibilityIdentifier("restore-discovery-failure")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}

/// A separate control keeps Finder navigation independent of restore-point selection.
struct RestoreArchivePathLink: View {
    let url: URL
    var tint: Color = .accentColor
    var reveal: (URL) -> Void
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
            FinderFolderLink(path: url.path, title: "archive", tint: tint, displayText: url.lastPathComponent,
                accessibilityLabelOverride: "Show archive in Finder: " + url.path, font: .system(size: 11),
                revealsParentOnChevronHover: true, open: { reveal(url) })
        }
        .accessibilityIdentifier("restore-archive-path-" + url.path)
    }
}

/// A selected Elephanto keeps a centered illustration, slightly smaller than Build 112.
/// The first-use Restore screen retains the shared illustration card above.
private struct RestoreFilesEmptyState: View {
    let searching: Bool
    let tint: Color

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: searching ? "doc.text.magnifyingglass" : "doc")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 48, height: 48)
                .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(0.23)) }
                .accessibilityHidden(true)
            Text("No files found")
                .font(.system(size: 14, weight: .semibold))
        }
        .multilineTextAlignment(.center)
        .background(NativeLayoutMarker("restore-files-empty-content").allowsHitTesting(false))
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NativeLayoutMarker("restore-files-empty-bounds").allowsHitTesting(false))
        .allowsHitTesting(false)
    }
}

/// Neutral recovery surface that follows the selected Liquid Glass appearance.
struct ElephantoRecoveryGlass: View {
    var radius: CGFloat = 14
    var surface: ElephantoBalancedGlass.Surface = .panel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = scheme == .dark
        let solid = reduceTransparency || contrast == .increased
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(dark ? Color(red: 0.12, green: 0.15, blue: 0.20).opacity(solid ? 1 : 0.76)
                : Color(red: 0.95, green: 0.97, blue: 1).opacity(solid ? 1 : 0.81))
            ElephantoBalancedGlass(tint: .accentColor, radius: radius, surface: surface, drawsOutline: false)
            shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.58 : dark ? 0.16 : 0.14))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct RecoveryBadge: View {
    let symbol: String
    var side: CGFloat = 40
    var warning = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: side * 0.45, weight: .semibold))
            .foregroundStyle(warning ? ElephantoInlineNoticeSeverity.caution.ink(for: scheme)
                             : ElephantoReadableTint.color(.accentColor, for: scheme))
            .frame(width: side, height: side)
            .background((warning ? Color.orange : Color.accentColor).opacity(scheme == .dark ? 0.14 : 0.11),
                        in: RoundedRectangle(cornerRadius: side * 0.27))
            .elephantoBalancedGlass(tint: warning ? .orange : .accentColor, radius: side * 0.27, surface: .icon)
            .accessibilityHidden(true)
    }
}

/// A recovery state, not an empty result or a new operation.
struct ElephantoResultsRecoveryNotice: View {
    let title: String
    let detail: String
    let marker: String
    var centered = true
    var symbol = "exclamationmark.circle"
    var actionTitle: String? = nil
    var actionSymbol = "arrow.clockwise"
    var actionEnabled = true
    var action: (() -> Void)? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let layout = centered ? AnyLayout(VStackLayout(spacing: 8))
                              : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        layout {
            RecoveryBadge(symbol: symbol, side: centered ? 42 : 29)
            VStack(alignment: centered ? .center : .leading, spacing: 3) {
                Text(title).font(.system(size: centered ? 15 : 13, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(ElephantoSecondaryText())
            }
            .multilineTextAlignment(centered ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
            if let actionTitle, let action {
                KeyboardButton(actionTitle, systemImage: actionSymbol, action: action)
                    .elephantoRetryControlGlass()
                    .elephantoKeyboardFocusable()
                    .controlSize(.small)
                    .disabled(!actionEnabled)
                    .fixedSize()
            }
        }
        .padding(.horizontal, centered ? 18 : 10)
        .padding(.vertical, centered ? 16 : 8)
        .frame(maxWidth: centered ? 380 : .infinity)
        .background(ElephantoRecoveryGlass())
        .background(NativeLayoutMarker(marker).allowsHitTesting(false))
        .padding(.horizontal, centered ? 6 : 0)
        .frame(maxWidth: .infinity)
    }
}

private struct RestoreRecoveryBannerLayout: Layout {
    private let gap: CGFloat = 12
    private let indent: CGFloat = 42

    private func metrics(_ width: CGFloat, _ views: Subviews) -> (stacked: Bool, copy: CGSize, action: CGSize) {
        let action = views[1].sizeThatFits(.unspecified)
        let stacked = width - action.width - gap < 280
        let copyWidth = stacked ? width : max(0, width - action.width - gap)
        return (stacked, views[0].sizeThatFits(.init(width: copyWidth, height: nil)), action)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width ?? 510
        let (stacked, copy, action) = metrics(width, subviews)
        return CGSize(width: width,
            height: stacked ? copy.height + 8 + action.height : max(copy.height, action.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let (stacked, copy, action) = metrics(bounds.width, subviews)
        let copyWidth = stacked ? bounds.width : max(0, bounds.width - action.width - gap)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: stacked ? bounds.minY : bounds.midY - copy.height / 2),
                          proposal: .init(width: copyWidth, height: copy.height))
        let actionX = stacked ? bounds.minX + max(0, min(indent, bounds.width - action.width))
                              : bounds.maxX - action.width
        subviews[1].place(at: CGPoint(x: actionX,
                                    y: stacked ? bounds.minY + copy.height + 8 : bounds.midY - action.height / 2),
                          proposal: .init(width: action.width, height: action.height))
    }
}

struct RestoreContentsRecoveryBanner<Action: View>: View {
    let title: String
    let message: String
    let help: String
    @ViewBuilder var action: () -> Action

    private var bodyCopy: some View {
        HStack(alignment: .top, spacing: 9) {
            RecoveryBadge(symbol: "archivebox", side: 33)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)
                    .help(help)
                    .background(NativeLayoutMarker("restore-contents-warning-text-layout").allowsHitTesting(false))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var retry: some View {
        action().fixedSize()
            .background(NativeLayoutMarker("restore-contents-warning-retry-layout").allowsHitTesting(false))
    }

    var body: some View {
        RestoreRecoveryBannerLayout {
            bodyCopy
            retry
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ElephantoRecoveryGlass())
        .background(NativeLayoutMarker("restore-contents-warning-row-layout").allowsHitTesting(false))
    }
}

struct RestoreEmptyNotice: View {
    let title: String
    let detail: String?
    let actionTitle: String
    let actionIcon: String
    var actionAccessibilityLabel: String? = nil
    var restorePointsHelp: String? = nil
    var compact = false
    let action: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image("EmptyRestoreRecovery")
                .resizable().scaledToFit()
                .frame(width: compact ? 220 : 280, height: compact ? 175 : 210)
                .elephantoIconEntrance()
                .elephantoArtworkHoverFeedback()
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                HStack(spacing: 4) {
                    Text(title).font(.title2.weight(.bold))
                    if let restorePointsHelp {
                        ElephantoInfoHelp(text: restorePointsHelp, label: "About restore points")
                    }
                }
                if let detail {
                    Text(detail).font(.body).foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            KeyboardButton(actionTitle, systemImage: actionIcon, action: action)
                .buttonStyle(ElephantoSecondaryButtonStyle())
                .elephantoKeyboardFocusable()
                .keyboardControlLabel(actionAccessibilityLabel ?? actionTitle)
                .fixedSize(horizontal: true, vertical: false)
                .quickHelp(actionTitle == "Check Again" ? "Look again for a current backup and retained archives." : "Create a new Elephanto Plan.")
        }
        .frame(maxWidth: .infinity)
    }
}

/// Interaction colors follow Appearance; semantic destination and archive colors stay separate.
private struct RestoreInteractionPalette {
    let theme: ElephantoAccentTheme
    let scheme: ColorScheme
    let legacy: Color
    var ink: Color { theme == .blue ? legacy : theme.foreground(for: scheme) }
    var fill: Color { theme == .blue ? legacy : theme.fill(for: scheme) }
    var border: Color { theme == .blue ? legacy : theme.border(for: scheme) }
}

/// Destination choices refer to the parent of a new restore subfolder.
struct RestoreDestinationOptions: View {
    @ObservedObject var model: RestoreBrowserModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.elephantoAccentTheme) private var accentTheme
    let compact: Bool
    let tint: Color
    let playSound: () -> Void
    let chooseFolder: () -> Void
    private var choicePalette: RestoreInteractionPalette {
        .init(theme: accentTheme, scheme: colorScheme, legacy: tint)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 3) {
                destinationChoice("Default", symbol: "folder", selected: model.usesDefaultRestoreParent) {
                    playSound()
                    model.useDefaultRestoreParent()
                }
                .keyboardControlLabel("Use default restore folder")
                .quickHelp("Use Documents/Elephanto Restores for new restore subfolders.")
                destinationChoice("Choose…", symbol: "folder.badge.plus", selected: !model.usesDefaultRestoreParent) {
                    playSound()
                    chooseFolder()
                }
                .keyboardControlLabel("Choose another restore folder")
                .quickHelp("Choose a different parent folder. Cancel keeps the current destination.")
            }
            .padding(3)
            .elephantoBalancedGlass(radius: 9)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(tint.opacity(0.18)).allowsHitTesting(false))

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "folder.fill").foregroundStyle(ElephantoReadableTint(tint))
                    .accessibilityHidden(true)
                FolderPathBreadcrumbLabel(path: model.restoreParent.path, title: "Restore destination", tint: tint)
                    .font(compact ? .subheadline : .body)
                    .lineLimit(2).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .quickHelp(model.restoreParent.path)
            .accessibilityIdentifier("restore-destination-path")
            .overlay(NativeLayoutMarker("restore-destination-path-layout").allowsHitTesting(false))
            Text("Each restore creates a new subfolder here.")
                .font(.caption).foregroundStyle(ElephantoSecondaryText())
        }
        .disabled(model.isRestoring)
    }

    private func destinationChoice(_ title: String, symbol: String, selected: Bool,
                                   action: @escaping () -> Void) -> some View {
        KeyboardButton(action: action) {
            Label {
                Text(title)
                    .foregroundStyle(colorScheme == .light
                        ? ElephantoReadableTint.color(choicePalette.ink, for: .light)
                        : (selected ? ElephantoReadableTint.color(choicePalette.ink, for: .dark) : Color.primary))
            } icon: {
                Image(systemName: selected ? "checkmark" : symbol)
                    .foregroundStyle(ElephantoReadableTint(choicePalette.ink))
                    .elephantoRowAdornment()
            }
            .font(.subheadline.weight(selected ? .semibold : .regular))
                .frame(maxWidth: .infinity, minHeight: 26)
                .elephantoBalancedGlass(tint: choicePalette.fill, radius: 6, surface: .badge)
                .background(selected ? choicePalette.fill.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? choicePalette.border.opacity(0.28) : .clear))
                .modifier(ElephantoNativeCompactHoverGlow(tint: choicePalette.border, radius: 6,
                    marker: "restore-destination-hover-" + title))
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .customHoverHighlight().buttonStyle(.plain)
        .elephantoClickableShape(cornerRadius: 6)
        .elephantoKeyboardFocusable()
        .accessibilityValue(selected ? "Selected" : "Not selected")
    }
}

enum RestoreRetentionNotice {
    case verification(String)
    case overLimit(RestoreArchiveRetentionSummary)
}

struct RestoreArchiveRetentionSummary {
    let archiveCount: Int
    let candidateCount: Int
    let unverifiedEncryptedCount: Int
    var unverifiedArchiveCount: Int = 0
    let limit: Int

    static func overLimit(archives: [RestorePoint], limit: Int) -> Self? {
        // Multiple names may have different receipt states. Prefer the strongest
        // disposition for the payload, while leaving every URL available to open.
        var dispositions: [String: RestorePoint.RetentionDisposition] = [:]
        for archive in archives {
            let key = archive.archivePhysicalIdentity ?? archive.id
            let disposition = archive.retentionDisposition
            if dispositions[key].map({ $0.rawValue >= disposition.rawValue }) != true {
                dispositions[key] = disposition
            }
        }
        guard dispositions.count > limit else { return nil }
        return Self(archiveCount: dispositions.count,
            candidateCount: dispositions.values.filter { $0 == .candidate }.count,
            unverifiedEncryptedCount: dispositions.values.filter { $0 == .unverifiedEncrypted }.count,
            unverifiedArchiveCount: dispositions.values.filter { $0 == .unverifiedArchive }.count,
            limit: limit)
    }

    var canRunArchive: Bool { candidateCount > limit }
    var title: String { canRunArchive ? "Above the archive limit" : "Older archives kept" }
    var detail: String {
        if canRunArchive {
            return "Unverified older archives stay protected. Only verified expired archives can move to Trash after a successful archive run or verified unchanged check."
        }
        if unverifiedArchiveCount > 0 {
            return "Archives with unreadable or failed verification evidence stay protected and available to restore. They do not count toward verified retention."
        }
        if unverifiedEncryptedCount > 0 {
            return "Unverified encrypted archives stay outside the limit. Unlock each with its original password or a matching recovery key."
        }
        return "Archives from former locations remain available to restore. They do not count toward this destination’s retention limit."
    }
}

private struct RestoreArchiveRetentionCard<Action: View>: View {
    let summary: RestoreArchiveRetentionSummary
    @ViewBuilder let action: () -> Action
    private let iconWidth: CGFloat = 30
    private let iconSpacing: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: iconSpacing) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ElephantoReadableTint(.orange))
                    .frame(width: iconWidth, height: iconWidth)
                    .background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityHidden(true)

                Text(summary.title)
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                    .background(NativeLayoutMarker("restore-archive-retention-title"))

                action()
                    .fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("\(summary.archiveCount.formatted()) archives available · Limit \(summary.limit.formatted())")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ElephantoReadableTint(.orange))
                    .background(NativeLayoutMarker("restore-archive-retention-summary"))
                Text(summary.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(ElephantoSecondaryText())
                    .background(NativeLayoutMarker("restore-archive-retention-detail"))
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, iconWidth + iconSpacing)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .elephantoInlineNoticeSurface(.caution, radius: 10)
        .background(NativeLayoutMarker("restore-archive-retention-card"))
    }
}

private struct RestoreBrowseContent: View {
    @Environment(\.elephantoAccentTheme) private var accentTheme
    private var motion = ElephantoMotion()
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("hourFormat") private var hourFormat = "24"
    @ObservedObject var controller: BackupController
    @ObservedObject var model: RestoreBrowserModel
    let plans: [InstalledSchedule]
    let statusPresentation: SyncStatusPresentation
    let searchRequest: RestoreSearchRequest?
    let compact: Bool
    let blue: Color
    let panelColor: Color
    let borderColor: Color
    let playSound: () -> Void
    let editArchiveLocation: () -> Void
    let runRetentionArchive: (String, String) -> Void
    let commonStatus: ([BackupController.DestinationBackupState], Binding<Int>) -> AnyView
    private let pointRowInset: CGFloat = 3
    @State private var fileSearch = ""
    @State private var fileSearchDraft = ""
    @State private var fileSearchFocused = false
    @State private var fileSearchSubmission: ElephantoLocalSearchSubmission?
    @State private var fileSearchLimitFeedback: UUID?
    @State private var folderHeadingWidth: CGFloat = 0
    @AppStorage("restoreFolderColumnFraction") private var folderColumnFraction = 0.45
    private struct UnlockRequest: Identifiable {
        let pointID: String
        let envelope: ArchiveKeyEnvelope
        let namespace: String
        var id: String { pointID }
    }
    @State private var unlockRequest: UnlockRequest?
    @State private var requestedUnlockPointID: String?

    private var primaryRoleColor: Color { ElephantoDestinationColor.primaryRole(for: colorScheme) }
    private var secondaryRoleColor: Color { ElephantoDestinationColor.secondary(for: colorScheme) }
    private var controlPalette: RestoreInteractionPalette {
        .init(theme: accentTheme, scheme: colorScheme, legacy: blue)
    }
    private var resizePalette: RestoreInteractionPalette {
        .init(theme: accentTheme, scheme: colorScheme, legacy: .blue)
    }

    var body: some View {
        restorePresentation
    }

    private var restoreLifecycle: some View {
        restoreLayout
        .onAppear {
            model.reloadIfNeeded(plans: plans, preferredPlanID: controller.selectedScheduleID)
            if let searchRequest { model.focusSearchRequest(searchRequest) }
            else { model.refreshDestinationStates() }
            model.observeBackupState(completedRuns: controller.completedRuns, syncState: controller.syncState)
        }
        .onChange(of: RestoreBrowserModel.planSignature(plans)) { _ in
            model.reload(plans: plans)
        }
        .onChange(of: controller.selectedScheduleID) { id in
            if let id, plans.contains(where: { $0.id == id }), !model.isExternalArchive, model.selectedPlanID != id { model.selectPlan(id) }
        }
        .onChange(of: model.selectedPlanID) { id in
            if let id, controller.selectedScheduleID != id,
               !controller.selectSchedule(id: id), let previous = controller.selectedScheduleID,
               plans.contains(where: { $0.id == previous }) {
                model.selectPlan(previous)
            }
        }
        .onChange(of: searchRequest) { request in
            if let request { model.focusSearchRequest(request) }
        }
        .onChange(of: controller.completedRuns) { _ in
            model.observeBackupState(completedRuns: controller.completedRuns, syncState: controller.syncState)
        }
        .onChange(of: controller.syncState) { _ in
            model.observeBackupState(completedRuns: controller.completedRuns, syncState: controller.syncState)
        }
        .onChange(of: model.selectedPointID) { pointID in
            if requestedUnlockPointID != pointID { requestedUnlockPointID = nil }
        }
        .onChange(of: model.isLoading) { loading in
            if !loading { presentRequestedUnlockIfReady() }
        }
        .onDisappear {
            requestedUnlockPointID = nil
            model.dismissPreview()
            model.suspendSupplementalReads()
        }
    }

    private var restorePresentation: some View {
        restoreLifecycle
        .sheet(item: $unlockRequest) { request in
            // Carry the namespace with the sheet item: a separate State value
            // can still have its initial value when the first sheet is built.
            ArchiveUnlockSheet(envelope: request.envelope, namespace: request.namespace,
                trustedPaths: controller.archiveSecurity.trustedPaths) {
                guard model.currentPoint?.id == request.pointID else { return }
                model.reloadAfterUnlock(request.pointID)
            }
        }
        .quickLookPreview(Binding(
            get: { model.quickLookURL },
            set: { url in
                if let url { model.quickLookURL = url }
                else { model.dismissPreview() }
            }
        ))
        .elephantoAlert("Preview Unavailable", isPresented: Binding(
            get: { model.previewFailureMessage != nil },
            set: { if !$0 { model.previewFailureMessage = nil } }
        ), detail: model.previewFailureMessage ?? "The selected file could not be previewed.",
            badge: .failure, onPrimary: { playSound() })
        .elephantoAlert("Could Not Open Folder", isPresented: Binding(
            get: { model.folderOpenFailureMessage != nil },
            set: { if !$0 { model.folderOpenFailureMessage = nil } }
        ), detail: model.folderOpenFailureMessage ?? "The folder could not be opened in Finder.",
            badge: .failure, onPrimary: { playSound() })
        .elephantoAlert(model.restoredEntirePlan ? "Elephanto Restored" : "Files Restored", isPresented: Binding(
            get: { model.restoredFolder != nil },
            set: { if !$0 { model.restoredFolder = nil } }
        ), detail: "\(model.restoredFileCount) file\(model.restoredFileCount == 1 ? "" : "s") and \(model.restoredDirectoryCount) folder\(model.restoredDirectoryCount == 1 ? "" : "s") copied to \(model.restoredFolder?.path ?? "a new folder"). Existing files were left untouched.",
            primaryButtonTitle: "Open in Finder", secondaryButtonTitle: "Done",
            success: model.restoredFileCount > 0 || model.restoredDirectoryCount > 0, onPrimary: {
                playSound()
                if let folder = model.restoredFolder { NSWorkspace.shared.open(folder) }
            }, onSecondary: { playSound() })
        .overlay {
            if let failure = model.restoreFailure {
                Color.clear
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .elephantoAlert("Restore Failed", isPresented: Binding(
                        get: { model.restoreFailure?.id == failure.id },
                        set: { if !$0 { model.dismissRestoreFailure(id: failure.id) } }
                    ), detail: failure.message, primaryButtonTitle: failure.actionTitle,
                        secondaryButtonTitle: "Cancel", badge: .failure, onPrimary: {
                            guard model.restoreFailure?.id == failure.id else { return }
                            playSound(); model.performRestoreFailureAction()
                        }, onSecondary: { playSound() })
                    .id(failure.id)
            }
        }
    }

    private var restoreLayout: some View {
        // Resolve the destination scope once per render, including the menu
        // dividers. Each point used to filter all points again for its divider.
        let points = model.visiblePoints
        return VStack(alignment: .leading, spacing: ElephantoPageLayout.sectionSpacing) {
            controls(points: points)
            restoreBody(points: points)
        }
    }

    private func restoreBody(points: [RestorePoint]) -> some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 8) {
            if !model.destinationStates.isEmpty {
                restoreDestinationStatus
                    .background(NativeLayoutMarker("restore-destination-status-layout"))
            }
            if let error = model.error, !points.isEmpty, !model.showsProtectedArchivePanel {
                restoreContentsWarning(error)
            }
            if model.isDiscovering && !model.isRefreshingContents {
                HStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(blue).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Restore points").font(.headline)
                        Text("Reading saved restore points…")
                            .foregroundStyle(ElephantoSecondaryText())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .restorePanel(panelColor, borderColor, blue)
                .accessibilityIdentifier("restore-discovery-loading")
            } else if points.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    RestoreEmptyNotice(title: model.error == nil ? "No restore points available" : "Could not load restore points",
                        detail: model.error ?? (model.archiveStorageNotice == nil && model.previousArchiveLocationNotice == nil
                            ? "Complete a backup, then check again for restore points." : nil),
                        actionTitle: "Check Again", actionIcon: "arrow.clockwise", restorePointsHelp: restorePointsHelp, compact: compact) {
                            playSound()
                            model.reload(plans: plans)
                        }
                    if hasArchiveNotices {
                        Divider()
                        archiveNotices
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(compact ? 10 : 14)
                .restorePanel(panelColor, borderColor, blue)
                .accessibilityIdentifier("restore-empty-compact")
            } else {
                timeline(points: points)
                    .disabled(model.isDiscovering || model.isRefreshingContents || model.isRestoring)
                if model.isLoading && !model.isRefreshingContents && !model.showsProtectedArchivePanel {
                    HStack(spacing: 10) {
                        RestoreContentsLoadingIcon()
                        Text("Loading backup contents…")
                            .foregroundStyle(ElephantoSecondaryText())
                    }
                    .padding(.horizontal, 10)
                    .accessibilityIdentifier("restore-contents-loading")
                }
                if let presentation = model.protectedArchivePresentation {
                    protectedArchivePanel(presentation)
                } else {
                    browsePanels
                        .disabled(!model.canUseContents)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func restoreContentsWarning(_ error: String) -> some View {
        let revisionWarning = error == RestoreArchiveReadError.revisionChanged.localizedDescription
        let message = revisionWarning ? "Archive unavailable or changed. Reload and review before restoring." : error
        return RestoreContentsRecoveryBanner(
            title: model.currentPoint?.kind == .archive ? "Archive contents unavailable" : "Restore contents unavailable",
            message: message, help: error
        ) { retryContentsButton }
    }

    private var retryContentsButton: some View {
        KeyboardButton("Retry loading", systemImage: "arrow.clockwise") {
            playSound(); model.retryLoading()
        }
        .elephantoRetryControlGlass()
        .elephantoKeyboardFocusable().controlSize(.small)
        .disabled(model.isLoading || model.isDiscovering || model.isRestoring)
        .keyboardControlLabel("Retry loading restore contents")
    }

    private var browsePanelHeight: CGFloat { compact ? 360 : 440 }

    private var browsePanels: some View {
        GeometryReader { geometry in
            let spacing: CGFloat = compact ? 8 : 12
            let columnWidth = max(0, (geometry.size.width - spacing) / 3)
            let browserWidth = columnWidth * 2
            let browserContentWidth = max(0, browserWidth - 1)
            // Reserve the measured title and leaf, the clear button, panel insets,
            // and the spacing on either side of the header spacer.
            let minimumHeaderWidth = folderHeadingWidth + (compact ? 24 + 20 : 27 + 28) + 12
            let minimumFraction = RestoreColumnSizing.minimumFraction(contentWidth: browserContentWidth,
                                                                       headerWidth: minimumHeaderWidth)
            let folderWidth = browserContentWidth * RestoreColumnSizing.clamped(folderColumnFraction, minimum: minimumFraction)
            HStack(alignment: .top, spacing: spacing) {
                HStack(spacing: 0) {
                    folderPanel.frame(width: folderWidth)
                        .accessibilityIdentifier("restore-folders-panel")
                        .overlay(NativeLayoutMarker("restore-folders-panel-layout").allowsHitTesting(false))
                    Rectangle().fill(ElephantoCardBorder.color(for: colorScheme)).frame(width: 1)
                        .overlay {
                            RestoreColumnDragHandle(fraction: $folderColumnFraction, contentWidth: browserContentWidth,
                                                  minimumFraction: minimumFraction)
                                .frame(width: 22).frame(maxHeight: .infinity)
                                .overlay {
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 13, weight: .bold))
                                        .rotationEffect(.degrees(90))
                                        .foregroundStyle(ElephantoActionText(tint: resizePalette.ink))
                                        .frame(width: 16, height: 40)
                                        .background(.thinMaterial, in: Capsule())
                                        .overlay(Capsule().strokeBorder(resizePalette.border.opacity(colorScheme == .dark ? 0.30 : 0.20)))
                                        .elephantoHoverAdornment()
                                        .overlay(NativeLayoutMarker("restore-divider-grip-layout").allowsHitTesting(false))
                                        .accessibilityHidden(true)
                                        .allowsHitTesting(false)
                                }
                                .keyboardControlLabel("Resize Folders and Files columns")
                                .quickHelp("Drag left or right to resize. Use Tab, then Return and the Left or Right arrow keys to adjust.")
                        }
                        .overlay(NativeLayoutMarker("restore-browser-divider-layout").allowsHitTesting(false))
                    filesPanel.frame(width: browserContentWidth - folderWidth)
                        .accessibilityIdentifier("restore-files-panel")
                        .overlay(NativeLayoutMarker("restore-files-panel-layout").allowsHitTesting(false))
                }
                .frame(width: browserWidth, height: geometry.size.height, alignment: .top)
                .restorePanel(panelColor, borderColor, blue)
                .overlay(NativeLayoutMarker("restore-browser-panel-layout").allowsHitTesting(false))

                previewPanel
                    .frame(width: columnWidth, height: geometry.size.height, alignment: .top)
                    .restorePanel(panelColor, borderColor, blue)
                    .accessibilityIdentifier("restore-preview-panel")
                    .overlay(NativeLayoutMarker("restore-preview-panel-layout").allowsHitTesting(false))
            }
        }
        .frame(height: browsePanelHeight)
    }

    private func controls(points: [RestorePoint]) -> some View {
        HStack(spacing: compact ? 7 : 14) {
            HStack(spacing: 6) {
                // Mouse and keyboard must use the same choice surface. A native
                // SwiftUI Menu enters AppKit tracking instead of our responsive
                // popover and bypasses the keyboard-tested Restore interaction.
                KeyboardMenu(customLabel: true, arrowEdge: .bottom, popoverWidth: 360, choiceSpacing: 4,
                             alignPopoverToLeadingEdge: true) {
                    ElephantoPopoverHeading(title: "Available Elephantos")
                        .frame(width: 336, alignment: .leading)
                    ForEach(plans) { plan in
                        KeyboardButton {
                            playSound()
                            guard controller.selectSchedule(id: plan.id) else { return }
                            model.selectPlan(plan.id)
                        } label: {
                            ElephantoPickerChoiceRow(selected: model.selectedPlanID == plan.id) {
                                ScheduleFolderRow(path: plan.config.source)
                            }
                            .frame(width: 336)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(model.selectedPlanID == plan.id ? .isSelected : [])
                        .keyboardControlLabel("Browse " + URL(fileURLWithPath: plan.config.source).lastPathComponent)
                        if plan.id != plans.last?.id { Divider().frame(width: 336) }
                    }
                    Divider()
                    KeyboardButton {
                        playSound()
                        model.chooseArchiveFile()
                    } label: {
                        Label("Open Any Archive or Elephanto File", systemImage: "plus")
                            .foregroundStyle(ElephantoActionText())
                            .padding(.horizontal, 10)
                            .frame(width: 336, height: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .elephantoPlainGlassButton()
                    .keyboardControlLabel("Open Any Archive or Elephanto File")
                } label: {
                    FolderPickerTitle(name: model.planLabel, accentColor: blue)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .elephantoKeyboardFocusable()
                .menuIndicator(.hidden)
                .disabled(model.isRestoring)
                .keyboardControlLabel("Available Elephantos")
                .quickHelp(["Choose the Elephanto Plan whose backups you want to browse.", model.selectedPlan?.config.source]
                    .compactMap { $0 }.joined(separator: " "))
                if let point = model.currentPoint, point.isExternalArchive {
                    FolderFinderButton(label: "Show opened archive in Finder", tint: blue) {
                        model.revealArchiveInFinder(point)
                    }
                } else if let plan = model.selectedPlan {
                    FolderFinderButton(tint: blue) {
                        controller.openReferencedFolder(path: plan.config.source, role: "Source Folder")
                    }
                }
            }
            .padding(.vertical, 6)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                KeyboardMenu(customLabel: true, arrowEdge: .bottom, popoverWidth: 360, choiceSpacing: 4) {
                    ElephantoPopoverHeading(title: "Restore point")
                        .frame(width: 336, alignment: .leading)
                    ForEach(points) { point in
                        KeyboardButton {
                            guard point.id != model.selectedPointID else { return }
                            playSound()
                            model.selectPoint(point.id)
                        } label: {
                            ElephantoPickerChoiceRow(selected: model.selectedPointID == point.id, minimumHeight: 36) {
                                Label(point.label, systemImage: "calendar")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Color.primary)
                                    .lineLimit(2)
                            }
                            .frame(width: 336)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(model.selectedPointID == point.id ? .isSelected : [])
                        .keyboardControlLabel("Browse restore point " + point.label)
                        if point.id != points.last?.id { Divider().frame(width: 336) }
                    }
                } label: {
                    // The outer bezel, shine and moving face share one exact
                    // rounded rectangle; the three-point bezel inset is not a second button.
                    restoreMenuLabel(selectedPointTitle,
                                     icon: "calendar")
                        .padding(3)
                        .elephantoBalancedGlass(tint: blue, radius: 9)
                        .background(colorScheme == .dark ? Color(red: 0.12, green: 0.17, blue: 0.24) : blue.opacity(0.055),
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(ElephantoCardBorder.color(for: colorScheme), lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                        .background(NativeLayoutMarker("restore-point-bezel"))
                        .modifier(ElephantoNativeCompactHoverGlow(
                            tint: StorageWorkspacePalette.explorerAccent(accentTheme, colorScheme),
                            radius: 9, marker: "restore-point-glow"))
                        .elephantoClickableShape(cornerRadius: 9)
                }
                .customHoverHighlight()
                .menuStyle(.button)
                .buttonStyle(.plain)
                .elephantoKeyboardFocusable()
                .menuIndicator(.hidden)
                .disabled(points.isEmpty || model.isDiscovering || model.isRefreshingContents || model.isRestoring)
                .keyboardControlLabel("Restore point")
                .quickHelp("Choose the latest backup or one of the retained dated archives.")
            }
        }
        .modifier(FolderPickerHeaderStyle())
        .background(NativeLayoutMarker("restore-picker-toolbar"))
    }

    private var selectedPointTitle: String {
        guard let point = model.currentPoint else { return "Choose restore point" }
        let date = point.date.formatted(date: .abbreviated, time: .omitted)
        if point.isUnrecordedCurrent {
            guard point.date != .distantPast else { return "Existing backup files" }
            return "\(point.date.formatted(date: .abbreviated, time: .shortened)) · Existing files"
        }
        let currentKind = point.destinationLabel.map { "\(model.syncModeTitle) · \($0)" }
            ?? model.syncModeTitle
        let kind = point.kind == .archive ? point.kindLabel : currentKind
        return "\(date) · \(kind)"
    }

    private var restoreDestinationSelection: Binding<Int> {
        Binding(
            get: {
                let states = model.statusDestinationStates
                guard let selected = model.selectedDestinationTarget else { return 0 }
                return states.firstIndex {
                    URL(fileURLWithPath: $0.target).standardizedFileURL.path == URL(fileURLWithPath: selected).standardizedFileURL.path
                } ?? states.firstIndex { current in
                    model.destinationStates.contains { previous in
                        previous.target == selected &&
                        previous.role.contains("Secondary") == current.role.contains("Secondary")
                    }
                } ?? 0
            },
            set: { index in
                let states = model.statusDestinationStates
                guard states.indices.contains(index) else { return }
                model.selectDestination(states[index].target)
            }
        )
    }

    @ViewBuilder private var restoreDestinationStatus: some View {
        if !model.isExternalArchive {
            commonStatus(model.statusDestinationStates, restoreDestinationSelection)
                .disabled(model.isDiscovering || model.isRefreshingContents || model.isRestoring)
        } else {
            externalArchiveDestinationStatus
        }
    }

    private var externalArchiveDestinationStatus: some View {
        let accent = restoreDestinationSelection.wrappedValue == 0 ? primaryRoleColor : secondaryRoleColor
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.shield.fill").elephantoIconHoverFeedback()
                    .elephantoSectionIcon(tint: accent)
                Text("Elephantos Status")
                    .font(ElephantoSectionMetrics.titleFont)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, ElephantoSectionMetrics.inset)
            .frame(minHeight: ElephantoSectionMetrics.headerHeight)
            .elephantoSectionHeaderBackground()
            ElephantoSectionDivider()
            DestinationStatusSelectionRows(
                states: model.destinationStates,
                selection: restoreDestinationSelection,
                primaryColor: primaryRoleColor,
                secondaryColor: secondaryRoleColor,
                hourFormat: hourFormat,
                archivesEnabled: controller.selectedScheduleUsesArchives,
                compact: true,
                stacked: true,
                unifiedMetrics: true,
                syncMode: controller.selectedScheduleSyncMode,
                playSound: playSound,
                openFolder: { path, role in controller.openReferencedFolder(path: path, role: role) }
            )
            .disabled(model.isDiscovering || model.isRefreshingContents || model.isRestoring)
        }
        .restorePanel(panelColor, borderColor, blue)
    }

    private func restoreMenuLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).foregroundStyle(ElephantoReadableTint(blue))
            Text(title)
                .font(.system(size: compact ? 12 : 13, weight: .medium))
                .foregroundStyle(colorScheme == .dark ? Color(red: 0.83, green: 0.90, blue: 1)
                    : Color(red: 0.15, green: 0.25, blue: 0.41)).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(ElephantoSecondaryText())
        }
        .font(.system(size: compact ? 12 : 13))
        .padding(.horizontal, compact ? 9 : 12)
        .frame(minHeight: 30)
        .contentShape(Rectangle())
    }

    private var restorePointsHelp: String {
        var parts = [model.archiveStatus, model.archiveHelp]
        if !model.isExternalArchive, model.archiveRefreshProtection.refreshEnabled {
            parts.append(model.archiveRefreshProtection.help)
        }
        return parts.joined(separator: "\n\n")
    }

    private var hasArchiveNotices: Bool {
        model.archiveStorageNotice != nil || model.previousArchiveLocationNotice != nil || model.retentionNotice != nil
            || retentionArchiveProgressTitle != nil
    }

    private var retentionArchiveProgressTitle: String? {
        controller.manualArchiveProgressTitle(forPlanID: model.selectedPlanID, target: model.selectedDestinationTarget)
    }

    private var archiveNotices: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice = model.archiveStorageNotice {
                Label { Text(notice).foregroundStyle(ElephantoSecondaryText()) } icon: {
                    Image(systemName: "externaldrive.badge.exclamationmark").foregroundStyle(ElephantoReadableTint(.orange))
                }
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .elephantoInlineNoticeSurface(.caution)
                    .padding(.horizontal, 4)
            }
            if let notice = model.previousArchiveLocationNotice {
                Label { Text(notice).foregroundStyle(ElephantoSecondaryText()) } icon: {
                    Image(systemName: "externaldrive.badge.questionmark").foregroundStyle(ElephantoReadableTint(.orange))
                }
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .elephantoInlineNoticeSurface(.caution)
                    .padding(.horizontal, 4)
            }
            if let notice = model.retentionNotice {
                switch notice {
                case .verification(let message):
                    VStack(alignment: .leading, spacing: 8) {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 12))
                            .foregroundStyle(ElephantoReadableTint(.orange))
                            .fixedSize(horizontal: false, vertical: true)
                        retentionArchiveAction
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .elephantoInlineNoticeSurface(.caution)
                    .padding(.horizontal, 4)
                case .overLimit(let summary):
                    RestoreArchiveRetentionCard(summary: summary) {
                        retentionArchiveAction
                    }
                    .padding(.horizontal, pointRowInset)
                }
            } else if retentionArchiveProgressTitle != nil {
                retentionArchiveAction.padding(.horizontal, pointRowInset)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 7)
    }

    @ViewBuilder private var retentionArchiveAction: some View {
        if let progressTitle = retentionArchiveProgressTitle {
            HStack(spacing: 6) {
                ElephantoOperationIndicator()
                Text(progressTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ElephantoSecondaryText())
            }
            .accessibilityElement(children: .combine)
            .background(NativeLayoutMarker("restore-archive-retention-progress"))
        } else if model.canRunArchiveForRetention, let planID = model.selectedPlanID,
           let target = model.selectedDestinationTarget {
            ArchiveRetentionRunButton(isWorking: controller.isWorking || model.isLoading || model.isDiscovering
                                      || model.isRefreshingContents || model.isRestoring || model.isVerifyingLegacyArchives) {
                runRetentionArchive(planID, target)
            }
        }
    }

    private var clearSelectionButton: some View {
        KeyboardButton {
            playSound()
            model.clearSelection()
        } label: {
            Image(systemName: "xmark.circle")
                .font(.system(size: compact ? 15 : 17))
                .frame(width: compact ? 24 : 27, height: compact ? 24 : 27)
                .contentShape(Rectangle())
        }
        .elephantoPlainGlassButton()
        .elephantoKeyboardFocusable()
        .foregroundStyle(model.hasSelection ? controlPalette.ink : Color.secondary)
        .disabled(!model.hasSelection)
        .keyboardControlLabel("Clear selected restore files")
        .quickHelp("Clear all selected folders and files for this restore point.")
    }

    // Local to Restore: make supporting copy readable without changing shared page styles.
    private var supportingFont: Font { .system(size: compact ? 12 : 13) }

    private func browserColumn<Header: View, Content: View>(@ViewBuilder header: () -> Header,
                                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header()
                .padding(.horizontal, compact ? 10 : 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: compact ? 41 : 46)
                .elephantoSectionHeaderBackground()
            Rectangle().fill(ElephantoSectionBorder.color(for: colorScheme)).frame(height: 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7, content: content)
                .padding(compact ? 10 : 14)
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var folderPanel: some View {
        browserColumn {
            HStack(spacing: 4) {
                HStack(spacing: 4) {
                    sectionHeading("Folders", icon: "folder.fill")
                    ElephantoInfoHelp(text: "Select a folder to browse its files.", label: "About browsing folders")
                }
                .fixedSize(horizontal: true, vertical: false)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { folderHeadingWidth = $0 }
                Spacer(minLength: 4)
                clearSelectionButton
            }
        } content: {
            if let warning = model.treeReadWarning {
                ElephantoInlineNoticeMessage(message: warning, severity: .caution, font: .caption)
                    .accessibilityIdentifier("restore-folder-read-notice")
            }
            ElephantoVerticalScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    folderRow("", name: model.planLabel, depth: 0)
                    ForEach(model.visibleFolders) { folder in
                        folderRow(folder.path, name: folder.name, depth: min(folder.depth, 3))
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func folderRow(_ path: String, name: String, depth: Int) -> some View {
        let folderColor = RestoreFolderPalette.color(for: path, scheme: colorScheme)
        return HStack(spacing: compact ? 3 : 7) {
            if model.hasSubfolders(path) {
                KeyboardButton {
                    playSound()
                    model.toggleExpanded(path)
                } label: {
                    ElephantoDisclosureIcon(expanded: model.expandedPaths.contains(path))
                        .font(.caption.bold())
                        .frame(width: 12, height: 18)
                }
                .buttonStyle(ElephantoUtilityButtonStyle(tint: controlPalette.ink))
                .elephantoKeyboardFocusable()
                .keyboardControlLabel(model.expandedPaths.contains(path)
                                      ? "Collapse folders in \(name)" : "Expand folders in \(name)")
                .quickHelp(model.expandedPaths.contains(path)
                           ? "Collapse folders inside \(name)." : "Show folders inside \(name).")
            } else if depth > 0 {
                // Align child selections with their sibling disclosure buttons.
                // A root with no children has no disclosure column to reserve.
                Color.clear.frame(width: 28, height: 28)
                    .accessibilityHidden(true)
            }
            KeyboardButton {
                playSound()
                model.toggleFolderAndBrowse(path)
                clearRestoreFileSearch()
            } label: {
                selectionSymbol(model.isFullySelected(path) ? "checkmark.square.fill" : "square",
                                selected: model.isFullySelected(path), tint: blue)
                    .elephantoContentFeedback(value: model.isFullySelected(path))
            }
            .elephantoPlainGlassButton(radius: 3)
            .elephantoKeyboardFocusable()
            .keyboardControlLabel("Select \(name) for restore")
            .quickHelp("Select all backed-up files in \(name) for restore.")
            let browse = KeyboardButton {
                playSound()
                model.browseFolder(path)
                clearRestoreFileSearch()
            } label: {
                HStack(spacing: 5) {
                    // Render the folder glyph without querying an external
                    // backup disk for custom icons during disclosure changes.
                    FileSystemIcon(name: name, isDirectory: true, size: compact ? 16 : 19,
                                   directoryTint: folderColor)
                    Text(name)
                        .font(.system(size: compact ? 12 : 14))
                        .foregroundStyle(model.folderPath == path ? AnyShapeStyle(ElephantoReadableTint(folderColor)) : AnyShapeStyle(Color.primary))
                        .lineLimit(2)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipped()
            }
            .buttonStyle(.plain)
            .elephantoKeyboardFocusable()
            .keyboardControlLabel("Browse \(name)")
            .quickHelp("Browse files in \(name). Use the checkbox to select it for restore.")
            RestoreFolderFinderLane(
                spacing: compact ? 3 : 7, archive: model.currentPoint?.kind == .archive,
                compact: compact, name: name, tint: controlPalette.ink, isOpening: model.isOpeningFolder, browse: browse
            ) {
                playSound()
                model.openFolderInFinder(path)
            }
        }
        .overlay(NativeLayoutMarker("restore-folder-row-content").allowsHitTesting(false))
        .padding(.leading, CGFloat(depth) * (compact ? 7 : 14))
        .padding(.vertical, compact ? 5 : 7)
        .padding(.horizontal, compact ? 4 : 8)
        .background(model.folderPath == path ? (accentTheme == .blue ? folderColor : controlPalette.fill).opacity(0.09) : .clear,
                    in: RoundedRectangle(cornerRadius: 8))
    }

    private func showFileSearchLimitFeedback() { fileSearchLimitFeedback = UUID() }

    private func publishRestoreFileSearch(_ text: String, explicit: Bool = false) {
        guard let id = model.currentPoint?.id, model.canUseContents else { return }
        fileSearch = text
        fileSearchSubmission = ElephantoLocalSearchSubmission.updated(fileSearchSubmission,
            text: text, scope: String(describing: id), explicit: explicit)
        model.searchLiveBackup(text, delay: .zero)
    }

    private func clearRestoreFileSearch() {
        fileSearchDraft = ""
        fileSearch = ""
        fileSearchSubmission = nil
        model.searchLiveBackup("", delay: .zero)
    }

    private var restoreFileSearchFeedback: UUID? {
        guard fileSearchDraft == fileSearch, let submission = fileSearchSubmission,
              let id = model.currentPoint?.id, model.canUseContents else { return nil }
        let applied = model.usesPagedCurrent ? model.completedLiveSearchQuery ?? "" : fileSearch
        return submission.feedbackToken(draft: fileSearch, applied: applied, scope: String(describing: id),
                                        settledEmpty: !model.liveSearching && model.files(matching: fileSearch).isEmpty)
    }

    private var isSearchingFiles: Bool {
        !fileSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var restoreFileSearchPending: Bool {
        guard model.usesPagedCurrent, model.canUseContents else { return false }
        let draft = fileSearchDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let applied = fileSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.liveSearching || (draft != applied && (!draft.isEmpty || !applied.isEmpty))
    }

    private var restoreFilesAreSettledEmpty: Bool {
        guard model.currentPoint != nil, model.canUseContents, !model.livePageLoading,
              fileSearchDraft == fileSearch, !restoreFileSearchPending else { return false }
        if isSearchingFiles && model.usesPagedCurrent {
            // A bounded or failed lookup is not proof that no file matches.
            guard model.liveSearchCompletion == .complete else { return false }
        } else if !isSearchingFiles && model.liveHasMore {
            return false
        }
        return model.files(matching: fileSearch).isEmpty
    }

    private var restoreSearchNeedsNotice: Bool {
        model.usesPagedCurrent && model.canUseContents && isSearchingFiles
            && fileSearchDraft == fileSearch && !restoreFileSearchPending
            && model.liveSearchCompletion != .complete
    }

    private var restoreSearchHasPartialRows: Bool {
        restoreSearchNeedsNotice && !model.files(matching: fileSearch).isEmpty
    }

    @ViewBuilder private func restoreSearchRecovery(centered: Bool) -> some View {
        let interrupted = model.liveSearchCompletion == .interrupted
        let title = interrupted ? "Search didn’t finish" : "Search reached its limit"
        let detail = interrupted
            ? (restoreSearchHasPartialRows ? "Showing files found so far. Retry to check the rest."
                : "Some files couldn’t be checked. Retry to search this backup again.")
            : "Try a more specific name or path to narrow your search."
        ElephantoResultsRecoveryNotice(title: title, detail: detail,
            marker: "restore-search-recovery-notice", centered: centered, symbol: "doc.text.magnifyingglass",
            actionTitle: interrupted ? "Retry Search" : "Edit Search",
            actionSymbol: interrupted ? "arrow.clockwise" : "magnifyingglass") {
                if interrupted {
                    guard restoreSearchNeedsNotice else { return }
                    playSound()
                    model.searchLiveBackup(fileSearch, delay: .zero)
                } else {
                    fileSearchFocused = true
                }
            }
    }

    private var fileSizeColumnWidth: CGFloat { compact ? 63 : 76 }

    private var fileCountLabel: some View {
        let searching = isSearchingFiles
        let count = searching ? model.files(matching: fileSearch).count : model.currentFiles.count
        let suffix = searching ? (count == 1 ? "match" : "matches")
            : (count == 1 ? "file" : "files") + (model.usesPagedCurrent ? " on this page" : " in this folder")

        return HStack(spacing: 4) {
            Text(count.formatted())
                .font(.caption.weight(.semibold)).monospacedDigit()
                .elephantoOdometer(Double(count))
                .foregroundStyle(ElephantoReadableTint(blue))
                .padding(.horizontal, 5).frame(minHeight: 18)
                .background(blue.opacity(0.10), in: Capsule())
            Text(suffix)
                .font(.caption).foregroundStyle(ElephantoSecondaryText())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count.formatted()) \(suffix)")
    }

    private var filesPanel: some View {
        let contextPath = isSearchingFiles ? "" : model.folderPath
        let contextColor = RestoreFolderPalette.color(for: contextPath, scheme: colorScheme)
        return browserColumn {
            HStack(alignment: .center, spacing: 6) {
                sectionHeading("Files", icon: "doc.on.doc.fill")
                Spacer(minLength: 2)
                if model.hasSelection {
                    KeyboardButton {
                        playSound()
                        model.clearSelection()
                    } label: {
                        Label("Deselect", systemImage: "minus.square")
                    }
                    .buttonStyle(ElephantoHeaderActionButtonStyle())
                    .elephantoKeyboardFocusable()
                    .keyboardControlLabel("Clear selected restore files")
                    .disabled(model.isRestoring)
                    .quickHelp("Clear all selected folders and files.")
                }
            }
        } content: {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill").foregroundStyle(contextColor)
                    .accessibilityHidden(true)
                    .overlay(NativeLayoutMarker("restore-file-folder-icon-layout").allowsHitTesting(false))
                Text(isSearchingFiles ? model.planLabel : model.folderName)
                    .font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(ElephantoReadableTint(contextColor))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .quickHelp(isSearchingFiles ? model.planLabel : model.folderName)
                    .overlay(NativeLayoutMarker("restore-file-context-layout").allowsHitTesting(false))
                fileCountLabel
                    .fixedSize()
                    .overlay(NativeLayoutMarker("restore-file-count-layout").allowsHitTesting(false))
                    .opacity(restoreFileSearchPending || restoreSearchNeedsNotice ? 0 : 1)
                    .accessibilityHidden(restoreFileSearchPending || restoreSearchNeedsNotice)
            }
            HStack(spacing: 6) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ElephantoSecondaryText()).frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                        .elephantoHoverAdornment()
                        .overlay(NativeLayoutMarker("restore-file-search-icon-layout").allowsHitTesting(false))
                    ElephantoNativeSearchInput(text: $fileSearchDraft, isFocused: $fileSearchFocused,
                        compact: true, dark: colorScheme == .dark, onLimitRejected: showFileSearchLimitFeedback,
                        placeholder: "Search backed-up files or paths", accessibilityName: "Search backed-up files or paths",
                        pointSize: 12,
                        onEscape: {
                            if !fileSearchDraft.isEmpty || !fileSearch.isEmpty { clearRestoreFileSearch() }
                            else { fileSearchFocused = false }
                        }, onSubmit: { publishRestoreFileSearch(fileSearchDraft, explicit: true) })
                        .literalTextInput().frame(height: 20)
                        .accessibilityIdentifier("restore-file-search")
                        .onChange(of: fileSearchDraft) { _ in model.cancelLiveSearch() }
                        .onChange(of: model.currentPoint?.id) { _ in clearRestoreFileSearch() }
                        .onChange(of: model.canUseContents) { if !$0 { fileSearchSubmission = nil } }
                        .task(id: fileSearchDraft) {
                            let draft = fileSearchDraft
                            let point = model.currentPoint?.id
                            guard draft != fileSearch else { return }
                            do { try await Task.sleep(for: .milliseconds(ElephantoSearchTyping.milliseconds)) } catch { return }
                            guard !Task.isCancelled, draft == fileSearchDraft, point == model.currentPoint?.id else { return }
                            publishRestoreFileSearch(draft)
                        }
                        .quickHelp("Search every file in this backup or archive, including nested folders.")
                    ElephantoLocalSearchActions(hasQuery: !fileSearchDraft.isEmpty,
                        focus: { fileSearchFocused = true },
                        clear: { clearRestoreFileSearch(); fileSearchFocused = true })
                }
                .padding(.horizontal, 9).frame(minHeight: 30)
                .elephantoBalancedGlass(tint: blue, radius: 7, surface: .control)
                .background(blue.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(borderColor))
                .frame(maxWidth: .infinity)
                .overlay(NativeLayoutMarker("restore-file-search-toolbar-layout").allowsHitTesting(false))
                .modifier(ElephantoSearchNoResultsFeedback(token: restoreFileSearchFeedback, dwellMilliseconds: 350,
                    limitToken: model.canUseContents ? fileSearchLimitFeedback : nil, feedbackQuery: fileSearchDraft))
                if !isSearchingFiles && model.usesPagedCurrent && (model.livePageOffset > 0 || model.liveHasMore) {
                    KeyboardButton { model.previousLivePage() } label: {
                        Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold)).frame(width: 24, height: 24)
                    }
                    .elephantoPlainGlassButton().foregroundStyle(ElephantoReadableTint(Color.accentColor))
                    .disabled(model.isLoading || model.livePageLoading || model.livePageOffset == 0)
                    .keyboardControlLabel("Previous page of restore files")
                    .quickHelp("Previous page")
                    KeyboardButton { model.nextLivePage() } label: {
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).frame(width: 24, height: 24)
                    }
                    .elephantoPlainGlassButton().foregroundStyle(ElephantoReadableTint(Color.accentColor))
                    .disabled(model.isLoading || model.livePageLoading || !model.liveHasMore)
                    .keyboardControlLabel("Next page of restore files")
                    .quickHelp("Next page")
                }
            }
            if restoreSearchHasPartialRows {
                restoreSearchRecovery(centered: false)
            }
            HStack(spacing: 0) {
                sortHeading(.name)
                Rectangle().fill(borderColor).frame(width: 1, height: 14)
                    .accessibilityHidden(true)
                sortHeading(.size).frame(width: fileSizeColumnWidth)
            }
            .padding(2)
            .elephantoBalancedGlass(radius: 7)
            .background(Color.secondary.opacity(colorScheme == .dark ? 0.12 : 0.07),
                        in: RoundedRectangle(cornerRadius: 7))
            ElephantoVerticalScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(model.files(matching: fileSearch)) { file in
                        HStack(spacing: 6) {
                            KeyboardButton { playSound(); model.toggleSelection(file.path) } label: {
                                selectionSymbol(model.isSelectedFile(file.path) ? "checkmark.square.fill" : "square",
                                                selected: model.isSelectedFile(file.path), tint: blue)
                            }
                            .elephantoClickableShape(cornerRadius: 3)
                            .elephantoPlainGlassButton(radius: 3)
                            .elephantoKeyboardFocusable()
                            .quickHelp("Select \(file.name) for restore.")
                            KeyboardButton {
                                playSound()
                                model.browseFolder(file.parent)
                                model.previewPath = file.path
                                model.toggleSelection(file.path)
                            } label: {
                                HStack(spacing: 5) {
                                    FileSystemIcon(name: file.name, size: compact ? 16 : 19)
                                    VStack(alignment: .leading, spacing: 1) {
                                        ElephantoSearchTyping.highlighted(file.name, query: fileSearch)
                                            .font(.system(size: compact ? 12 : 14))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        if !fileSearch.isEmpty && !file.parent.isEmpty {
                                            FolderPathBreadcrumbLabel(path: file.parent, title: "Restore file parent", tint: restoreTypeTint, searchQuery: fileSearch)
                                                .font(supportingFont)
                                                .foregroundStyle(ElephantoSecondaryText())
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .elephantoClickableShape(cornerRadius: 7)
                            .buttonStyle(.plain)
                            .elephantoKeyboardFocusable()
                            .quickHelp("Select \(file.name) for restore and show its details.")
                            HStack(spacing: 2) {
                                RestoreRowSlideButton(
                                    symbol: "eye", font: .system(size: 13, weight: .medium),
                                    caption: "Quick Look", revealWidth: 74, marker: "restore-quick-look",
                                    tint: controlPalette.ink, label: "Preview \(file.name)",
                                    help: "Open a Quick Look preview of \(file.name) without changing its restore selection."
                                ) {
                                    playSound()
                                    model.showPreview(file)
                                }
                                .disabled(model.isPreparingPreview)
                                .zIndex(1)
                                Text(file.sizeLabel)
                                    .font(supportingFont).foregroundStyle(ElephantoSecondaryText())
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(8)
                        .background(model.isSelectedFile(file.path) ? controlPalette.fill.opacity(0.09) : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
            .accessibilityIdentifier("restore-files-scroll")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(restoreFileSearchPending ? 0 : 1)
            .disabled(restoreFileSearchPending)
            .allowsHitTesting(!restoreFileSearchPending)
            .accessibilityHidden(restoreFileSearchPending)
            .overlay {
                if restoreFileSearchPending {
                    ElephantoSearchProgress(tint: ElephantoReadableTint.color(blue, for: colorScheme),
                        titleColor: .primary, title: "Searching backed-up files…",
                        marker: "restore-search-pending", compact: true)
                        .allowsHitTesting(false)
                        .transition(.identity)
                } else if restoreSearchNeedsNotice && !restoreSearchHasPartialRows {
                    restoreSearchRecovery(centered: true)
                        .transition(.identity)
                } else if restoreFilesAreSettledEmpty {
                    RestoreFilesEmptyState(searching: isSearchingFiles,
                        tint: ElephantoReadableTint.color(blue, for: colorScheme))
                        .transition(.identity)
                }
            }
        }
    }

    private func sortHeading(_ column: RestoreFileSort.Column) -> some View {
        let active = model.fileSort?.column == column
        let ascending = model.fileSort?.ascending == true
        return KeyboardButton { model.sortFiles(by: column) } label: {
            HStack(spacing: 5) {
                Text(column.rawValue)
                    .font(.system(size: compact ? 11.5 : 12, weight: .semibold))
                Image(systemName: active ? (ascending ? "arrow.up" : "arrow.down") : "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(active ? AnyShapeStyle(ElephantoReadableTint(controlPalette.ink))
                                    : AnyShapeStyle(ElephantoSecondaryText()))
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 25, alignment: column == .name ? .leading : .trailing)
            .elephantoBalancedGlass(tint: controlPalette.fill, radius: 5, surface: .badge)
            .background(active ? controlPalette.fill.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain).elephantoClickableShape(cornerRadius: 5)
        .elephantoKeyboardFocusable()
        .keyboardControlLabel("Sort restore files by " + column.rawValue)
        .accessibilityValue(active ? (ascending ? "Ascending" : "Descending") : "Not sorted by this column")
        .quickHelp(active ? "Reverse the sort order." : "Sort files by " + column.rawValue.lowercased() + ".")
        .disabled(!model.canUseContents || model.livePageLoading)
    }

    private var previewPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeading("Preview & restore", icon: "arrow.uturn.backward")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, compact ? 10 : 14).padding(.vertical, 8)
                .elephantoSectionHeaderBackground()
            ElephantoSectionDivider()

            ElephantoVerticalScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    previewSelection
                    if model.isPreparingPreview {
                        HStack(spacing: 6) {
                            ElephantoOperationIndicator()
                            Text("Preparing preview…").font(supportingFont)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("restore-preview-working-status")
                    }
                    ElephantoSectionDivider()
                    Text("Restore destination").font(ElephantoTypography.rowTitle)
                    RestoreDestinationOptions(model: model, compact: compact, tint: blue, playSound: playSound) {
                        model.chooseRestoreParent()
                    }
                }
                .padding(compact ? 10 : 14)
            }

            ElephantoSectionDivider()
            previewActions
        }
    }

    @ViewBuilder
    private var previewSelection: some View {
        if model.usesPagedCurrent && model.selectedDirectoryCount > 0 {
            let title = model.isMeasuringSelection ? "Counting selected files…"
                : model.selectedFolderTotals != nil ? "\(model.selectedFileCount) file\(model.selectedFileCount == 1 ? "" : "s") selected"
                : "Selected folders"
            let detail = model.isMeasuringSelection ? "Including files in selected subfolders."
                : model.selectionMeasurementError != nil ? "File count and total size unavailable."
                : model.selectedFilesSizeLabel.map { "Total size: " + $0 }
            selectionSummary(title, detail: detail) {
                Image(systemName: model.isEntirePlanSelected ? "folder.fill" : "doc.on.doc.fill")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("restore-multi-selection-summary")
            .overlay(NativeLayoutMarker("restore-multi-selection-summary-layout").allowsHitTesting(false))
        } else if model.selectedFileCount > 1 || (model.selectedFileCount == 0 && model.isEntirePlanSelected) {
            let multiple = model.selectedFileCount > 1
            selectionSummary(
                multiple ? "\(model.selectedFileCount) files selected" : "Entire \(model.planLabel)",
                detail: multiple ? model.selectedFilesSizeLabel.map { "Total size: " + $0 } ?? "Total size unavailable"
                    : "They will be copied to one new folder."
            ) { Image(systemName: model.isEntirePlanSelected ? "folder.fill" : "doc.on.doc.fill") }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("restore-multi-selection-summary")
            .overlay(NativeLayoutMarker("restore-multi-selection-summary-layout").allowsHitTesting(false))
        } else if model.selectedDirectoryCount > 0 && model.selectedFileCount == 0 {
            let noun = model.usesPagedCurrent ? "folder" : "empty folder"
            selectionSummary("\(model.selectedDirectoryCount) \(noun)\(model.selectedDirectoryCount == 1 ? "" : "s") selected") {
                Image(systemName: "folder.fill")
            }
        } else if model.selectedFileCount == 1, let preview = model.displayedPreviewEntry {
            selectionSummary(preview.name, detail: preview.sizeLabel) {
                previewIconButton(for: preview, size: compact ? 24 : 30)
            }
        } else {
            selectionSummary("Select a file", detail: "Choose a file from the list to preview it.") {
                Image(systemName: "doc.text.magnifyingglass")
            }
        }
    }

    private func selectionSummary<Icon: View>(_ title: String, detail: String? = nil,
                                               @ViewBuilder icon: () -> Icon) -> some View {
        HStack(spacing: 9) {
            icon()
                .font(.title3)
                .foregroundStyle(ElephantoReadableTint(blue))
                .frame(width: compact ? 34 : 42, height: compact ? 34 : 42)
                .background(blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).lineLimit(2).truncationMode(.middle)
                if let detail {
                    Text(detail).font(supportingFont).foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var previewActions: some View {
        VStack(alignment: .leading, spacing: 6) {
            KeyboardButton {
                playSound()
                model.restoreSelected()
            } label: {
                ElephantoWorkingActionLabel(title: model.isRestoring ? "Restoring…" : model.restoreActionTitle,
                    systemImage: "arrow.uturn.backward", working: model.isRestoring)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 26)
            }
            .customHoverHighlight()
            .buttonStyle(ElephantoAccentProminentButtonStyle(shinyHoverMarker: "restore-selected-hover"))
            .elephantoKeyboardFocusable()
            .controlSize(.regular)
            .disabled(!model.hasSelection || model.isRestoring || model.isLoading || model.livePageLoading || model.error != nil)
            .quickHelp("Copy selected backed-up files into a new folder without replacing current files.")
            Label("Your current files stay untouched.", systemImage: "checkmark.shield")
                .font(.subheadline).foregroundStyle(ElephantoSecondaryText())
                .fixedSize(horizontal: false, vertical: true)
                .overlay(NativeLayoutMarker("restore-preview-safety-note-layout").allowsHitTesting(false))
        }
        .padding(compact ? 10 : 14)
    }

    private func iconURL(for path: String) -> URL? {
        guard let point = model.currentPoint, point.kind == .current else { return nil }
        return point.url.appendingPathComponent(path)
    }

    private func previewIconButton(for entry: RestoreEntry, size: CGFloat) -> some View {
        KeyboardButton {
            playSound()
            model.showPreview(entry)
        } label: {
            FileSystemIcon(name: entry.name, fileURL: iconURL(for: entry.path), size: size)
                .padding(3)
                .contentShape(Rectangle())
        }
        .elephantoPlainGlassButton()
        .elephantoKeyboardFocusable()
        .disabled(model.isPreparingPreview)
        .keyboardControlLabel("Preview \(entry.name)")
        .quickHelp("Open a Quick Look preview of \(entry.name) without changing its restore selection.")
    }

    // Selection is an interaction state, independent of either destination role.
    private var pointPalette: RestoreInteractionPalette {
        .init(theme: accentTheme, scheme: colorScheme, legacy: ElephantoDestinationColor.source(for: colorScheme))
    }
    private var restoreAccent: Color { pointPalette.ink }
    private var restoreTypeTint: Color {
        colorScheme == .dark ? Color(red: 0.73, green: 0.76, blue: 0.84)
            : Color(red: 0.31, green: 0.35, blue: 0.47)
    }
    private var headerPalette: RestoreInteractionPalette {
        .init(theme: accentTheme, scheme: colorScheme, legacy: RestorePointHeaderTint.color(for: colorScheme))
    }
    private var restoreNeutralBorder: Color { Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10) }

    private func timeline(points: [RestorePoint]) -> some View {
        let currentRestorePoints = points.filter { $0.kind != .archive }
        let archivedRestorePoints = points.filter { $0.kind == .archive }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath")
                    .elephantoIconHoverFeedback()
                    .font(.system(size: 15, weight: .semibold))
                    .elephantoIconTile(tint: restoreAccent, size: 32)
                    .accessibilityHidden(true)
                    .overlay(NativeLayoutMarker("restore-points-heading-icon").allowsHitTesting(false))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text("Restore points")
                            .font(ElephantoTypography.sectionTitle)
                            .accessibilityAddTraits(.isHeader)
                            .overlay(NativeLayoutMarker("restore-points-heading-title").allowsHitTesting(false))
                        ElephantoInfoHelp(text: restorePointsHelp, label: "About restore points")
                    }
                    Text("Choose a backup to browse and restore.")
                        .font(.system(size: 12))
                        .foregroundStyle(ElephantoSecondaryText())
                        .overlay(NativeLayoutMarker("restore-points-heading-detail").allowsHitTesting(false))
                }
                .overlay(NativeLayoutMarker("restore-points-heading-labels").allowsHitTesting(false))
                Spacer(minLength: 8)
                RestorePointHeaderActions(count: points.count, tint: headerPalette.ink,
                                          canChangeLocation: !model.isExternalArchive,
                                          fill: headerPalette.fill, border: headerPalette.border) {
                    playSound()
                    editArchiveLocation()
                }
            }
            .padding(.horizontal, compact ? 14 : 16)
            .padding(.vertical, compact ? 10 : 12)
            .elephantoSectionHeaderBackground()
            .overlay(NativeLayoutMarker("restore-points-header").allowsHitTesting(false))
            ElephantoSectionDivider()
                .overlay(NativeLayoutMarker("restore-points-divider").allowsHitTesting(false))
            VStack(alignment: .leading, spacing: 8) {
            ScrollViewReader { pointScroll in
            ElephantoVerticalScrollView {
                VStack(spacing: 6) {
                    if !currentRestorePoints.isEmpty {
                        RestorePointGroupHeader(mode: model.selectedPlan?.config.resolvedSyncMode ?? .snapshot,
                            archives: false, count: currentRestorePoints.count)
                        ForEach(currentRestorePoints) { restorePointRow($0).id($0.id) }
                    }
                    if !archivedRestorePoints.isEmpty {
                        if !currentRestorePoints.isEmpty {
                            ElephantoSectionDivider()
                                .background(NativeLayoutMarker("restore-points-group-divider"))
                        }
                        RestorePointGroupHeader(mode: model.selectedPlan?.config.resolvedSyncMode ?? .snapshot,
                            archives: true, count: archivedRestorePoints.count)
                        ForEach(archivedRestorePoints) { restorePointRow($0).id($0.id) }
                    }
                }
                .padding(pointRowInset)
            }
            .frame(maxHeight: compact ? 390 : 460)
            .onChange(of: model.selectedPointID) { id in
                guard searchRequest?.archivePath != nil, let id else { return }
                DispatchQueue.main.async { pointScroll.scrollTo(id, anchor: .center) }
            }
            .onAppear {
                guard searchRequest?.archivePath != nil, let id = model.selectedPointID else { return }
                DispatchQueue.main.async { pointScroll.scrollTo(id, anchor: .center) }
            }
            }
            if hasArchiveNotices { archiveNotices }
            }
            .padding(.horizontal, compact ? 14 : 16)
            .padding(.top, 8)
            .padding(.bottom, compact ? 12 : 14)
        }
        .frame(maxWidth: .infinity)
        .restorePanel(panelColor, restoreNeutralBorder, .clear)
        .overlay(NativeLayoutMarker("restore-points-panel").allowsHitTesting(false))
        .id("restore-points-navigation")
    }

    private func restorePointRow(_ point: RestorePoint) -> some View {
        let selected = model.selectedPointID == point.id
        let iconColor: Color = point.kind == .archive ? .orange : restoreAccent
        return VStack(alignment: .leading, spacing: 4) {
        KeyboardButton {
            if !selected { playSound(); model.selectPoint(point.id) }
        } label: {
            restorePointSummary(point, selected: selected, iconColor: iconColor)
        }
        .buttonStyle(.plain)
        .elephantoKeyboardFocusable()
        .keyboardControlLabel("Restore point " + point.label)
        .quickHelp(point.isEncrypted ? "Select this encrypted restore point. Unlock before searching or restoring files."
                   : "Select this restore point to browse its files.")
        .accessibilityValue(restorePointAccessibilityValue(point, selected: selected))
        .accessibilityIdentifier("restore-point-row-" + point.id)
        if point.kind == .archive {
            RestoreArchivePathLink(url: point.url, tint: restoreAccent) { _ in model.revealArchiveInFinder(point) }
                .padding(.leading, compact ? 66 : 70)
        }
        }
        .padding(.horizontal, compact ? 10 : 12)
        .padding(.vertical, compact ? 8 : 10)
            .elephantoBalancedGlass(tint: pointPalette.fill, radius: 16)
            .background(selected ? pointPalette.fill.opacity(colorScheme == .dark ? 0.08 : 0.055) : Color.primary.opacity(colorScheme == .dark ? 0.015 : 0), in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(selected ? pointPalette.border.opacity(0.8) : restoreNeutralBorder, lineWidth: selected ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(pointPalette.fill.opacity(selected ? 0.10 : 0), lineWidth: 5)
                    .allowsHitTesting(false)
            }
            .animation(motion.feedback, value: selected)
            .overlay(NativeLayoutMarker("restore-point-card-" + point.id).allowsHitTesting(false))
    }

    private func restorePointAccessibilityValue(_ point: RestorePoint, selected: Bool) -> String {
        [selected ? "Selected" : "Not selected", point.isEncrypted ? "Encrypted" : "Not encrypted",
         model.sizeLabel(for: point) ?? "Size unavailable", restorePointDetail(point)].joined(separator: ", ")
    }

    private func restorePointSummary(_ point: RestorePoint, selected: Bool, iconColor: Color) -> some View {
            HStack(spacing: compact ? 8 : 10) {
                selectionSymbol(selected ? "checkmark.circle.fill" : "circle", selected: selected,
                                tint: restoreAccent, unselectedTint: Color.secondary.opacity(0.55))
                    .font(.system(size: 18, weight: .regular))
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Image(systemName: point.icon(syncMode: model.selectedPlan?.config.syncMode ?? .snapshot))
                    .font(.system(size: 14, weight: .medium))
                    .elephantoIconTile(tint: iconColor, size: 32)
                    .accessibilityHidden(true)
                    .overlay(NativeLayoutMarker("restore-point-icon-" + point.id).allowsHitTesting(false))
                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            restorePointDate(point)
                            restorePointKindBadge(point)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            restorePointDate(point)
                            restorePointKindBadge(point)
                        }
                    }
                    Text(restorePointAttributedDetail(point))
                        .font(.system(size: 12))
                        .foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                        .overlay(NativeLayoutMarker("restore-point-detail-" + point.id).allowsHitTesting(false))
                }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 6) {
                    Text(model.sizeLabel(for: point) ?? "—")
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .overlay(NativeLayoutMarker("restore-point-size-" + point.id).allowsHitTesting(false))
                    Label(point.isEncrypted ? "Encrypted" : "Not encrypted",
                          systemImage: point.isEncrypted ? "lock.fill" : "lock.open")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(protectionTint(encrypted: point.isEncrypted))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(protectionTint(encrypted: point.isEncrypted).opacity(0.11),
                                    in: Capsule())
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .animation(motion.feedback, value: selected)
            .contentShape(Rectangle())
    }

    private func protectionTint(encrypted: Bool) -> Color {
        if encrypted {
            return colorScheme == .dark ? Color(red: 0.53, green: 0.84, blue: 0.61)
                : Color(red: 0.19, green: 0.42, blue: 0.26)
        }
        return colorScheme == .dark ? Color(red: 0.99, green: 0.70, blue: 0.38)
            : Color(red: 0.59, green: 0.31, blue: 0.10)
    }

    private func restorePointDate(_ point: RestorePoint) -> some View {
        Text(point.isExternalArchive ? point.url.lastPathComponent
             : point.isUnrecordedCurrent && point.date == .distantPast ? "Existing backup files"
             : point.date.formatted(date: .abbreviated, time: .omitted))
            .font(.system(size: 13, weight: .semibold))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func restorePointKindBadge(_ point: RestorePoint) -> some View {
        let tint = restoreTypeTint
        return Text(point.kindLabel.components(separatedBy: " · ").first ?? point.kindLabel)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(tint.opacity(0.11), in: Capsule())
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func selectionSymbol(_ name: String, selected: Bool, tint: Color,
                                               unselectedTint: Color = .secondary) -> some View {
        if selected && accentTheme == .lime {
            Image(systemName: name).symbolRenderingMode(.palette)
                .foregroundStyle(accentTheme.onFill(for: colorScheme), accentTheme.fill(for: colorScheme))
        } else {
            Image(systemName: name).foregroundStyle(selected ? tint : unselectedTint)
        }
    }

    private func restorePointAttributedDetail(_ point: RestorePoint) -> AttributedString {
        var detail = AttributedString(restorePointDetail(point))
        guard !point.isExternalArchive else { return detail }
        // The explicit role precedes the separator. Folder names can contain
        // either role word and must never choose their own destination color.
        let role = (point.destinationLabel ?? "Primary Elephanto").components(separatedBy: " · ").first ?? ""
        let tint: Color
        if ElephantoDestinationLabel.isSecondaryLabel(role) { tint = secondaryRoleColor }
        else if role == "Primary" || role.hasPrefix("Primary Elephanto")
            || role.hasPrefix("Former Primary") || role.hasPrefix("Last Primary") { tint = primaryRoleColor }
        else { return detail }
        if let range = detail.range(of: role) { detail[range].foregroundColor = tint }
        return detail
    }

    private func restorePointDetail(_ point: RestorePoint) -> String {
        let destination = point.destinationLabel
            ?? (point.isExternalArchive ? "Opened archive" : "Primary Elephanto") + " · " + point.rootName
        let completion = point.isUnrecordedCurrent
            ? " · no completed backup recorded" : ""
        let time = point.isExternalArchive || point.date == .distantPast
            ? "" : " · " + BackupTimeDisplay.time(point.date, format: hourFormat)
        return destination + completion + time
    }

    private func protectedArchivePanel(_ presentation: RestoreBrowserModel.ProtectedArchivePresentation) -> some View {
        let isLocked = presentation == .locked
        let marker: String
        let accessibilityID: String
        switch presentation {
        case .locked:
            marker = "restore-locked-card"
            accessibilityID = "restore-encrypted-locked"
        case .opening:
            marker = "restore-encrypted-opening"
            accessibilityID = marker
        case .unavailable:
            marker = "restore-encrypted-unavailable"
            accessibilityID = marker
        }
        return VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(selectedPointTitle).font(ElephantoTypography.rowTitle)
                    Text(model.currentPoint?.destinationLabel ?? model.planLabel)
                        .font(ElephantoTypography.supporting).foregroundStyle(ElephantoSecondaryText())
                }
                Spacer()
                if isLocked {
                    Label("Locked", systemImage: "lock").elephantoIconHoverFeedback()
                        .font(.callout.weight(.semibold)).foregroundStyle(ElephantoActionText(tint: blue))
                } else {
                    Text("Encrypted").font(.callout.weight(.semibold)).foregroundStyle(ElephantoSecondaryText())
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, compact ? 10 : 12)
            .frame(maxWidth: .infinity)
            .elephantoSectionHeaderBackground()
            .background(NativeLayoutMarker("restore-locked-header"))
            ElephantoSectionDivider()
                .background(NativeLayoutMarker("restore-locked-divider"))
            switch presentation {
            case .locked:
                VStack(spacing: 16) {
                    Image(systemName: "lock").elephantoIconHoverFeedback().font(.system(size: 32)).foregroundStyle(ElephantoReadableTint(blue))
                        .frame(width: 70, height: 70).background(blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                    Text("This archive is encrypted").font(.title2.weight(.semibold))
                    Text("Unlock to search, preview and select files. Use your archive password or recovery key.")
                        .multilineTextAlignment(.center).foregroundStyle(ElephantoSecondaryText())
                    RestoreUnlockArchiveAction {
                        requestedUnlockPointID = model.currentPoint?.id
                        presentRequestedUnlockIfReady()
                    }
                    .disabled(model.isRestoring || model.isDiscovering || (!model.isLoading && !model.isArchiveLocked))
                    Text("Archive details remain visible. File contents stay locked.")
                        .font(ElephantoTypography.supporting).foregroundStyle(ElephantoSecondaryText())
                }
                .padding(20)
            case .opening:
                HStack(spacing: 10) {
                    RestoreContentsLoadingIcon().accessibilityHidden(true)
                    Text("Opening archive…").foregroundStyle(ElephantoSecondaryText())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unavailable:
                VStack(spacing: 12) {
                    Label("Archive contents unavailable", systemImage: "exclamationmark.triangle")
                        .font(.headline)
                    if let error = model.error {
                        Text(error).foregroundStyle(ElephantoSecondaryText())
                            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }
                    retryContentsButton
                }
                .padding(20)
                .frame(maxWidth: .infinity)
                .background {
                    Color.clear.elephantoInlineNoticeSurface(.caution, radius: 8).padding(8)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: presentation == .opening ? browsePanelHeight : nil)
        .restorePanel(panelColor, borderColor, blue)
        .background(NativeLayoutMarker(marker))
        .accessibilityIdentifier(accessibilityID)
    }

    private func presentRequestedUnlockIfReady() {
        guard let id = requestedUnlockPointID, !model.isLoading else { return }
        requestedUnlockPointID = nil
        guard model.isArchiveLocked, let point = model.currentPoint, point.id == id else { return }
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try ArchiveCrypto.envelope(at: point.url) }
            }.value
            guard model.currentPoint?.id == id, model.isArchiveLocked else { return }
            do {
                unlockRequest = UnlockRequest(pointID: id, envelope: try result.get(),
                                              namespace: point.archiveKeyNamespace)
            } catch {
                model.error = error.localizedDescription
                model.isArchiveLocked = false
            }
        }
    }

    private func sectionHeading(_ title: String, icon: String, highlightedText: String? = nil,
                                prominent: Bool = false) -> some View {
        HStack(alignment: .center, spacing: compact ? 7 : 10) {
            Image(systemName: icon).elephantoIconHoverFeedback()
                .font(.system(size: compact ? 13 : 16, weight: .semibold))
                .elephantoIconTile(tint: blue, size: compact ? 25 : 30)
            Group {
                if let highlightedText {
                    Text(title).foregroundColor(.primary)
                    + Text(highlightedText).foregroundColor(colorScheme == .dark ? .white : blue)
                } else {
                    Text(title).foregroundColor(.primary)
                }
            }
            .font(prominent ? Font.title3.weight(.semibold)
                  : ElephantoTypography.sectionTitle)
            .lineLimit(2)
            .accessibilityAddTraits(.isHeader)
        }
    }
}

private extension View {
    func restorePanel(_ fill: Color, _ border: Color, _ accent: Color) -> some View {
        clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .elephantoBalancedGlass(tint: accent, radius: 14)
            .background {
                RestorePanelBackground(fill: fill)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: accent.opacity(0.055), radius: 12, x: 0, y: 5)
    }
}

/// Small blue header text needs a deeper light-mode tone over its soft fill.
/// Selection and destination-role colors keep their existing identities.
enum RestorePointHeaderTint {
    static func color(for scheme: ColorScheme) -> Color {
        scheme == .dark ? ElephantoDestinationColor.source(for: scheme)
            : Color(red: 0.10, green: 0.38, blue: 0.84)
    }
}

/// Passive restore-point counts share one compact height and icon/text alignment.
/// Passive section headings share the row mode symbol without adding keyboard stops.
struct RestorePointGroupHeader: View {
    let mode: BackupSyncMode
    let archives: Bool
    let count: Int
    private var marker: String { archives ? "archives" : "live" }
    private var title: String { archives ? "Archives" : mode == .live ? "Live" : mode == .snapshot ? "Snapshots" : "Previous backup" }
    private var symbol: String { archives ? "archivebox.fill" : mode == .archiveOnly ? "externaldrive" : mode.icon }
    private var tint: Color { archives ? .orange : mode == .live ? .teal : .blue }
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ElephantoReadableTint(tint))
                .frame(width: 24, height: 24)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
                .overlay(NativeLayoutMarker("restore-points-group-icon-" + marker).allowsHitTesting(false))
            Text(title).font(.system(size: 12, weight: .semibold))
            Spacer(minLength: 8)
            RestorePointCountBadge(count: count,
                suffix: (archives ? "archive" : "backup") + (count == 1 ? "" : "s"),
                symbol: symbol, tint: tint)
                .overlay(NativeLayoutMarker("restore-points-group-count-" + marker).allowsHitTesting(false))
        }
        .foregroundStyle(ElephantoSecondaryText())
        .padding(.horizontal, 3).padding(.top, 2)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        .overlay(NativeLayoutMarker("restore-points-group-" + marker).allowsHitTesting(false))
    }
}

/// A folder name and its Finder action share the width remaining after selection/disclosure.
private struct RestoreFolderFinderLane<Browse: View>: View {
    let spacing: CGFloat
    let archive: Bool
    let compact: Bool
    let name: String
    let tint: Color
    let isOpening: Bool
    let browse: Browse
    let action: () -> Void
    @State private var laneWidth: CGFloat = 0

    var body: some View {
        let roomy = laneWidth >= 218
        RestoreFolderBrowseLayout(spacing: spacing) {
            browse
            RestoreRowSlideButton(
                symbol: "binoculars.fill", font: .system(size: compact ? 11 : 12, weight: .semibold),
                caption: roomy ? (archive ? "Show in Finder" : "Open in Finder") : "Finder",
                revealWidth: roomy ? 96 : (laneWidth >= 70 ? 48 : 0),
                marker: "restore-finder", tint: tint,
                label: archive ? "Show selected archive in Finder" : "Open \(name) in Finder",
                help: archive
                    ? "Reveal the selected archive file in Finder. Browse its contents here without unpacking it."
                    : "Open \(name) in Finder without changing the restore selection.",
                action: action
            )
            .disabled(isOpening)
        }
        .frame(minWidth: 22, maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { laneWidth = $0 }
    }
}

/// The animated action borrows from the name, not the row height, checkbox, or adjoining column.
private struct RestoreFolderBrowseLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let offeredWidth = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let width = max(22, offeredWidth ?? (subviews[0].sizeThatFits(.unspecified).width + spacing + 22))
        let text = subviews[0].sizeThatFits(.init(width: max(0, width - spacing - 22), height: proposal.height))
        return CGSize(width: width, height: max(22, text.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let action = subviews[1].sizeThatFits(.unspecified)
        let availableNameWidth = max(0, bounds.width - spacing - action.width)
        let nameWidth = min(availableNameWidth, subviews[0].sizeThatFits(.unspecified).width)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: .init(width: nameWidth, height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
                          proposal: .init(width: action.width, height: action.height))
    }
}

/// The file eye previews; the folder binoculars open Finder. Only the slide is shared.
private struct RestoreRowSlideButton: View {
    let symbol: String
    let font: Font
    let caption: String
    let revealWidth: CGFloat
    let marker: String
    let tint: Color
    let label: String
    let help: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var theme
    @State private var expanded = false
    private var motion = ElephantoMotion()

    var body: some View {
        RestoreRowSlide(animatableData: enabled && expanded ? revealWidth : 0) { reveal in
            let accent = StorageWorkspacePalette.explorerAccent(theme, scheme)
            let emphasis = revealWidth > 0 ? min(reveal / 16, 1) : (enabled && expanded ? 1.0 : 0.0)
            return KeyboardButton(action: action) {
                HStack(spacing: 0) {
                    Image(systemName: symbol)
                        .font(font)
                        .frame(width: 22, height: 22)
                    ExplorerSlideCaption(text: caption, width: min(reveal, revealWidth), height: 22,
                                         marker: marker + "-label")
                }
                .foregroundStyle(emphasis > 0 ? AnyShapeStyle(accent) : AnyShapeStyle(ElephantoReadableTint(tint)))
                .background(accent.opacity(0.12 * emphasis), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(accent.opacity(0.55 * emphasis), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .background(StorageIntroHoverRegion(identifier: marker + "-hover", enabled: enabled, slidesCaption: true) {
                    expanded = $0 != nil
                })
                .contentShape(Capsule())
                .accessibilityHidden(true)
            }
            .customHoverHighlight()
            .buttonStyle(.plain)
            .elephantoClickableShape(cornerRadius: 5)
            .elephantoKeyboardFocusable()
            .keyboardControlLabel(label)
            .quickHelp(expanded && revealWidth > 0 ? "" : help)
            .environment(\.elephantoMotionOverride, false) // The slide replaces the button's symbol bounce.
        }
        .animation(enabled ? motion.captionSlide : nil, value: expanded)
        .onChange(of: enabled) { if !$0 { expanded = false } }
        .onDisappear { expanded = false }
    }
}

private struct RestoreRowSlide<Content: View>: View, Animatable {
    var animatableData: CGFloat
    let content: (CGFloat) -> Content

    var body: some View {
        content(max(0, animatableData)).transaction { $0.animation = nil }
    }
}

private struct RestorePointHeaderActions: View {
    let count: Int
    let tint: Color
    let canChangeLocation: Bool
    var fill: Color? = nil
    var border: Color? = nil
    let changeLocation: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            HStack(spacing: 5) {
                Text(count.formatted())
                    .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    .elephantoOdometer(Double(count))
                    .padding(.horizontal, 6).frame(minWidth: 22, minHeight: 20)
                    .foregroundStyle(ElephantoReadableTint(tint))
                    .background((fill ?? tint).opacity(0.10), in: Capsule())
                Text("available").font(.subheadline).foregroundStyle(ElephantoSecondaryText())
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(count.formatted()) available")
            .overlay(NativeLayoutMarker("restore-points-count").allowsHitTesting(false))

            if canChangeLocation {
                Rectangle().fill(Color.secondary.opacity(0.24)).frame(width: 1, height: 14)
                    .accessibilityHidden(true)
                KeyboardButton(action: changeLocation) {
                    Label("Change location", systemImage: "folder.badge.gearshape")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tint)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .elephantoBalancedGlass(tint: fill ?? tint, radius: 10, surface: .control)
                        .background((fill ?? tint).opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder((border ?? tint).opacity(0.16)))
                        .modifier(ElephantoNativeCompactHoverGlow(tint: border ?? tint, radius: 10,
                            marker: "restore-change-location-hover"))
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .customHoverHighlight().buttonStyle(.plain)
                .elephantoClickableShape(cornerRadius: 10)
                .elephantoKeyboardFocusable()
                .keyboardControlLabel("Edit archive location in Elephanto Plan")
                .overlay(NativeLayoutMarker("restore-points-change-location").allowsHitTesting(false))
                .quickHelp("Open this plan's archive location setting. Existing archives stay at their recorded paths.")
            }
        }
    }
}

struct RestorePointCountBadge: View {
    let count: Int
    var suffix = "available"
    var symbol = "checkmark.circle"
    let tint: Color
    @Environment(\.colorScheme) private var scheme

    init(count: Int, suffix: String = "available", symbol: String = "checkmark.circle", tint: Color) {
        self.count = count; self.suffix = suffix; self.symbol = symbol; self.tint = tint
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                .frame(width: 12, height: 12).accessibilityHidden(true)
            Text(count.formatted()).elephantoOdometer(Double(count))
                .font(.system(size: 11, weight: .semibold))
            Text(suffix).font(.system(size: 11, weight: .medium))
        }
        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 8).frame(height: 24)
        .foregroundStyle(ElephantoReadableTint(tint))
        .elephantoBalancedGlass(tint: tint, radius: 7, surface: .control)
        .background(tint.opacity(scheme == .dark ? 0.12 : 0.07), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(tint.opacity(0.22), lineWidth: 1).allowsHitTesting(false))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count.formatted()) \(suffix)")
    }
}

private struct RestorePanelBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoDashboardDarkPanels) private var dashboardDarkPanels
    let fill: Color

    var body: some View {
        if scheme == .dark && dashboardDarkPanels {
            ElephantoDashboardDarkPanelSurface()
        } else {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(fill)
        }
    }
}

struct RestorePoint: Identifiable, Sendable {
    enum Kind: Sendable, Equatable { case current, archive }
    /// A candidate is still subject to the worker's full independent verification.
    enum RetentionDisposition: Int, Sendable { case outsideRetention, unverifiedEncrypted, unverifiedArchive, candidate }
    let id: String
    let url: URL
    let rootName: String
    let date: Date
    let kind: Kind
    let kindLabel: String
    let byteCount: Int64?
    var isExternalArchive = false
    var hasRecordedCompletion = true
    var planCreatedAt: Date? = nil
    var destinationLabel: String? = nil
    var destinationTarget: String? = nil
    var retentionDisposition: RetentionDisposition = .candidate
    var archivePhysicalIdentity: String? = nil

    func icon(syncMode: BackupSyncMode) -> String {
        kind == .archive ? "archivebox" : syncMode.icon
    }

    var isEncrypted: Bool { kind == .archive && ArchiveCrypto.isEncrypted(url) }
    var archiveKeyNamespace: String = ArchiveKeychain.namespace(support: BackupPaths.support)

    var isUnrecordedCurrent: Bool { kind == .current && !hasRecordedCompletion }

    var label: String {
        if isExternalArchive { return url.lastPathComponent }
        if isUnrecordedCurrent {
            guard date != .distantPast else { return "Existing backup files" }
            return "\(date.formatted(date: .abbreviated, time: .shortened)) · Existing files"
        }
        return "\(date.formatted(date: .abbreviated, time: .shortened)) · \(kindLabel)"
    }
    var sizeLabel: String {
        guard let byteCount else { return "—" }
        if byteCount < 1_000 { return "\(byteCount) B" }
        return ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }
}

struct RestoreFileSort: Sendable, Equatable {
    enum Column: String, Sendable { case name = "Name", size = "Size" }
    let column: Column
    let ascending: Bool

    func precedes(_ lhs: RestoreEntry, _ rhs: RestoreEntry) -> Bool {
        if column == .size, lhs.byteCount != rhs.byteCount {
            guard let left = lhs.byteCount else { return false }
            guard let right = rhs.byteCount else { return true }
            return ascending ? left < right : left > right
        }
        let names = lhs.name.localizedStandardCompare(rhs.name)
        if names != .orderedSame {
            return column == .name && !ascending ? names == .orderedDescending : names == .orderedAscending
        }
        // Paths distinguish same-named search results, including natural-sort ties.
        return lhs.path.utf8.lexicographicallyPrecedes(rhs.path.utf8)
    }
}

struct RestoreEntry: Identifiable, Sendable {
    let path: String
    let rawArchivePath: String?
    let isDirectory: Bool
    let byteCount: Int64?
    var archivePermissions: Int? = nil
    var id: String { path }
    var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    var parent: String { path.split(separator: "/").dropLast().joined(separator: "/") }
    var depth: Int { path.split(separator: "/").count }
    var sizeLabel: String {
        guard let byteCount else { return "—" }
        if byteCount < 1_000 { return "\(byteCount) B" }
        return ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }
}

private enum RestoreArchiveReadError: LocalizedError {
    case revisionChanged

    var errorDescription: String? {
        "The archive is unavailable or has changed since it was opened. Reload it and review its contents before restoring."
    }
}

/// One accepted listing keeps the source inode alive until the browsing state
/// changes. Extraction opens its own matching reader so Quick Look and Restore
/// can never contend for a shared seek offset.
final class RestoreArchiveRevision: Sendable {
    private let url: URL
    fileprivate let listingInput: FileHandle
    private let stamp: ArchiveIntegrity.Stamp

    init(at url: URL) throws {
        self.url = url
        listingInput = try ArchiveCrypto.openRegularFile(url)
        guard let stamp = Self.descriptorStamp(listingInput), Self.pathStamp(url) == stamp else {
            throw RestoreArchiveReadError.revisionChanged
        }
        self.stamp = stamp
    }

    func matches(_ other: RestoreArchiveRevision) -> Bool {
        url == other.url && stamp == other.stamp
    }

    func openReader(at url: URL) throws -> FileHandle {
        guard url == self.url, let input = try? ArchiveCrypto.openRegularFile(url) else {
            throw RestoreArchiveReadError.revisionChanged
        }
        try validate(input)
        return input
    }

    func validate(_ input: FileHandle) throws {
        guard Self.descriptorStamp(input) == stamp, Self.pathStamp(url) == stamp else {
            throw RestoreArchiveReadError.revisionChanged
        }
    }

    private static func descriptorStamp(_ input: FileHandle) -> ArchiveIntegrity.Stamp? {
        var info = stat()
        guard fstat(input.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return ArchiveIntegrity.Stamp(info)
    }

    private static func pathStamp(_ url: URL) -> ArchiveIntegrity.Stamp? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return ArchiveIntegrity.Stamp(info)
    }
}

struct RestoreDiscovery {
    let points: [RestorePoint]
    let targets: [String]
    let canonicalTargets: [String: String]
    let destinationStates: [BackupController.DestinationBackupState]
    var unavailableArchiveTargets: Set<String> = []
    var unavailablePreviousArchiveTargets: Set<String> = []
}

@MainActor
final class RestoreBrowserModel: ObservableObject {
    @Published var points: [RestorePoint] = []
    @Published var selectedPlanID: String?
    @Published var selectedPointID: String?
    @Published private(set) var selectedDestinationTarget: String?
    @Published var entries: [RestoreEntry] = [] {
        didSet { contentsIndex = nil; visibleFolderCache = nil; fileSearchCache = nil; fileBrowseCache = nil; folderSelectionDirty = true }
    }
    @Published private var currentPointSizeLabels: [String: String] = [:]
    @Published var folderPath = ""
    @Published var previewPath: String?
    @Published var selectedPaths: Set<String> = [] {
        didSet { folderSelectionDirty = true; measureSelectedFolders() }
    }
    @Published var selectedDirectoryPaths: Set<String> = [] {
        didSet { folderSelectionDirty = true; measureSelectedFolders() }
    }
    @Published var expandedPaths: Set<String> = [""] {
        didSet { visibleFolderCache = nil }
    }
    @Published private(set) var isDiscovering = false
    /// A same-plan refresh keeps its last displayed snapshot until replacement contents validate.
    @Published private(set) var isRefreshingContents = false
    @Published private(set) var destinationStates: [BackupController.DestinationBackupState] = []
    private var unavailableArchiveTargets: Set<String> = []
    private var unavailablePreviousArchiveTargets: Set<String> = []
    @Published var isLoading = false
    @Published var isRestoring = false
    @Published var error: String?
    @Published var isArchiveLocked = false
    // A missing lock error is not proof that the selected archive is readable.
    private var readableEncryptedPointID: String?
    @Published private(set) var isVerifyingLegacyArchives = false
    @Published private(set) var legacyVerificationFailure: String?
    @Published var restoredFolder: URL?
    @Published var restoredFileCount = 0
    @Published var restoredDirectoryCount = 0
    @Published var restoredEntirePlan = false
    enum RestoreFailureAction { case retryRestore, chooseFolder, reloadArchive }
    struct RestoreFailure: Identifiable {
        let id = UUID()
        let message: String
        let action: RestoreFailureAction
        var actionTitle: String {
            switch action {
            case .retryRestore: "Retry restore"
            case .chooseFolder: "Choose Folder Again"
            case .reloadArchive: "Reload Archive"
            }
        }
    }
    @Published private(set) var restoreFailure: RestoreFailure?
    var restoreFailureMessage: String? { restoreFailure?.message }
    var restoreFailureActionTitle: String { restoreFailure?.actionTitle ?? "Retry restore" }
    @Published var quickLookURL: URL?
    @Published var isPreparingPreview = false
    @Published var previewFailureMessage: String?
    @Published var isOpeningFolder = false
    @Published var folderOpenFailureMessage: String?
    static var defaultRestoreParent: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/Elephanto Restores", isDirectory: true)
    }
    var usesDefaultRestoreParent: Bool {
        restoreParent.standardizedFileURL == Self.defaultRestoreParent.standardizedFileURL
    }
    func useDefaultRestoreParent() { restoreParent = Self.defaultRestoreParent }
    @Published var restoreParent = RestoreBrowserModel.defaultRestoreParent {
        didSet {
            hasChosenRestoreParent = !usesDefaultRestoreParent
            chosenRestoreParentIdentity = hasChosenRestoreParent ? BackupFolderIdentity.read(restoreParent.path) : nil
        }
    }
    private var hasChosenRestoreParent = false
    private var chosenRestoreParentIdentity: BackupFolderIdentity?
    private var plans: [InstalledSchedule] = []
    private var hasLoadedPlans = false
    private var pendingSearchRelativePath: String?
    private var previewTemporaryDirectory: URL?
    private var previewLoadID = UUID()
    private var loadID = UUID()
    private var discoveryID = UUID()
    private var discoveryTask: Task<Void, Never>?
    private var prefetchID = UUID()
    private var prefetchedDiscovery: (signature: [String], value: RestoreDiscovery, readAt: TimeInterval)?
    private var quietContentsRefresh = false
    var showsRefreshProgress: Bool { isRefreshingContents && !quietContentsRefresh }

    private var legacyVerificationTask: Task<Void, Never>?
    private var legacyVerificationID = UUID()
    private var entryTask: Task<Void, Never>?
    private var cachedArchiveListings: [CachedArchiveListing] = []
    private var displayedArchiveRevision: RestoreArchiveRevision?
    private var currentSizeReads: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    private var attemptedCurrentSizes: Set<String> = []
    private var statusTask: Task<Void, Never>?
    private var statusID = UUID()
    private var canonicalTargets: [String: String] = [:]
    private var contentsIndex: ContentsIndex?
    private var visibleFolderCache: [RestoreEntry]?
    // Browsing and recursive search alternate during disclosure rendering.
    // Retain one bounded result for each so browsing cannot evict a warmed search.
    private var fileBrowseCache: (folder: String, query: String, entries: [RestoreEntry])?
    private var fileSearchCache: (folder: String, query: String, entries: [RestoreEntry])?
    @Published private(set) var fileSort: RestoreFileSort?
    private var pageBoundaries: [Int: RestoreEntry] = [:]
    private var pageFilePaths: Set<String>?
    private var folderSelectionDirty = true
    private var fullySelectedFolders: Set<String> = []
    private var selectedFileCache: [RestoreEntry] = []
    private var selectedFileSizeLabel: String?
    private var selectedDirectoryCacheCount = 0
    @Published private(set) var selectedFolderTotals: SelectionTotals?
    @Published private(set) var isMeasuringSelection = false
    @Published private(set) var selectionMeasurementError: String?
    private var selectionMeasurementTask: Task<Void, Never>?
    private var selectionMeasurementID = UUID()

    struct SelectionTotals: Sendable, Equatable {
        var fileCount = 0
        var byteCount: Int64 = 0
        var sizeLabel: String { ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file) }
    }

    /// Built with the listing off the main actor. Disclosure clicks only walk
    /// expanded branches; file panels and selection summaries reuse this index.
    struct ContentsIndex: Sendable {
        var byPath: [String: RestoreEntry] = [:]
        var files: [RestoreEntry] = []
        var filesByParent: [String: [RestoreEntry]] = [:]
        var foldersByParent: [String: [RestoreEntry]] = [:]
        var directories: Set<String> = []
        var folderItemCounts: [String: Int] = [:]
    }

    nonisolated static func indexContents(_ entries: [RestoreEntry]) -> ContentsIndex {
        var index = ContentsIndex()
        for entry in entries {
            index.byPath[entry.path] = entry
            let parent = entry.parent
            if entry.isDirectory {
                index.directories.insert(entry.path)
                index.foldersByParent[parent, default: []].append(entry)
            } else {
                index.files.append(entry)
                index.filesByParent[parent, default: []].append(entry)
            }
            var ancestor = entry.isDirectory ? entry.path : parent
            while true {
                index.folderItemCounts[ancestor, default: 0] += 1
                if ancestor.isEmpty { break }
                ancestor = Self.parentPath(ancestor)
            }
        }
        for parent in Array(index.filesByParent.keys) {
            index.filesByParent[parent]?.sort {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        for parent in Array(index.foldersByParent.keys) {
            index.foldersByParent[parent]?.sort {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        return index
    }
    private var consumedSearchRequestID: UUID?
    private var lastContentsReadAt: TimeInterval?
    private var pendingContentsRefresh = false
    private var pendingRefreshShowsProgress = false
    private var pendingPlansReload: [InstalledSchedule]?
    private var observedBackupState: (runs: [BackupController.CompletedBackupRun], state: BackupSyncState)?
    let archiveNamespace: String
    private let now: () -> TimeInterval
    private struct BrowseState: Sendable {
        let pointID: String?
        let files: Set<String>
        let directories: Set<String>
        let folder: String
        let preview: String?
        let expanded: Set<String>
        let exclusions: Set<String>
        let selectedEntries: [RestoreEntry]
    }
    private var pendingBrowseState: BrowseState?
    private let discover: @Sendable (InstalledSchedule, URL) throws -> RestoreDiscovery
    private let entryReader: @Sendable (RestorePoint) throws -> [RestoreEntry]
    private let usesDefaultEntryReader: Bool
    private let listDecryptedArchive: @Sendable (RestorePoint, FileHandle) throws -> [RestoreEntry]
    @Published private(set) var livePageLoading = false
    private var loadedLiveFolderPath: String?
    private var loadedTreeFolders: Set<String> = []
    @Published private var subfolderPresence: [String: Bool] = [:]
    private var attemptedSubfolderChecks: Set<String> = []
    private var pendingSubfolderChecks: Set<String> = []
    private var subfolderCheck: (id: UUID, path: String, task: Task<Void, Never>)?
    var isCheckingSubfolders: Bool { subfolderCheck != nil || !pendingSubfolderChecks.isEmpty }
    private var pendingTreeReads: Set<String> = []
    private var supplementalReadsAllowed = true
    private var treeReads: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    @Published private(set) var treeReadWarning: String?
    @Published private(set) var liveHasMore = false
    @Published private(set) var livePageOffset = 0
    @Published private(set) var liveSearching = false
    enum LiveSearchCompletion: Equatable, Sendable { case complete, bounded, interrupted }
    @Published private(set) var liveSearchCompletion: LiveSearchCompletion = .complete
    @Published private(set) var completedLiveSearchQuery: String?
    @Published private(set) var liveExcludedPaths: Set<String> = [] {
        didSet { folderSelectionDirty = true; measureSelectedFolders() }
    }
    private var liveSearchEntries: [RestoreEntry] = [] { didSet { fileSearchCache = nil; fileBrowseCache = nil } }
    private var liveSearchTask: Task<Void, Never>?
    private var liveSearchID = UUID()
    private var liveNextOffset = 0
    private var livePreviousOffsets: [Int] = []
    var usesPagedCurrent: Bool { usesDefaultEntryReader && currentPoint?.kind == .current }

    private let logDirectoryForPlan: (InstalledSchedule) -> URL
    private let accessHoldsURL: URL?

    init(archiveNamespace: String = ArchiveKeychain.namespace(support: BackupPaths.support),
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         accessHoldsURL: URL? = nil,
         logDirectoryForPlan: @escaping (InstalledSchedule) -> URL = { plan in
        plan.usesLegacyAgents ? BackupPaths.logs : BackupPaths.scheduleLogs(id: plan.id)
    }, discover: (@Sendable (InstalledSchedule, URL) throws -> RestoreDiscovery)? = nil, readEntries: (@Sendable (RestorePoint) throws -> [RestoreEntry])? = nil,
         listDecryptedArchive: (@Sendable (RestorePoint, FileHandle) throws -> [RestoreEntry])? = nil) {
        self.archiveNamespace = archiveNamespace
        self.now = now
        self.logDirectoryForPlan = logDirectoryForPlan
        self.accessHoldsURL = accessHoldsURL
        self.discover = discover ?? { plan, logs in
            try RestoreBrowserModel.discoverRestorePoints(for: plan, baseLogs: logs, accessHoldsURL: accessHoldsURL)
        }
        usesDefaultEntryReader = readEntries == nil
        entryReader = readEntries ?? { try RestoreBrowserModel.readEntries(from: $0) }
        self.listDecryptedArchive = listDecryptedArchive ?? { try RestoreBrowserModel.readArchiveEntries(from: $0, input: $1) }
    }

    var currentPoint: RestorePoint? { points.first { $0.id == selectedPointID } }
    var showsProtectedArchivePanel: Bool {
        if isArchiveLocked { return true }
        guard let point = currentPoint, point.isEncrypted else { return false }
        return readableEncryptedPointID != point.id
    }

    enum ProtectedArchivePresentation {
        case locked, opening, unavailable
    }

    var protectedArchivePresentation: ProtectedArchivePresentation? {
        guard showsProtectedArchivePanel else { return nil }
        // A session credential might belong to another archive. Only the
        // selected read can confirm access and release the file browser.
        if isLoading, let point = currentPoint,
           ArchiveKeychain.hasSessionCredentials(namespace: point.archiveKeyNamespace) {
            return .opening
        }
        return !isLoading && !isArchiveLocked && error != nil ? .unavailable : .locked
    }

    var canUseContents: Bool {
        !isLoading && !isDiscovering && !isRefreshingContents && !isRestoring && !showsProtectedArchivePanel && error == nil
    }
    var isExternalArchive: Bool { currentPoint?.isExternalArchive == true }

    func chooseArchiveFile() {
        guard !isRestoring else { return }
        let panel = NSOpenPanel()
        panel.title = "Open Archive File"
        panel.message = "Choose an .elephanto encrypted archive or a .tar.gz backup. No backup plan is needed."
        panel.prompt = "Open Archive"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["elephanto", "gz"].compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK, let url = panel.url { openArchive(at: url) }
    }

    func openArchive(at url: URL) {
        guard !isRestoring else { return }
        guard url.isFileURL, (ArchiveCrypto.isEncrypted(url) || url.lastPathComponent.lowercased().hasSuffix(".tar.gz")) else {
            error = "Choose an .elephanto archive or a .tar.gz backup. ZIP files are not supported."
            return
        }
        // Invalidate all outstanding plan reads before opening an independent file.
        // The existing contents reader performs validation and decryption off the main thread.
        startDiscovery("")
        selectedPlanID = nil
        let point = RestorePoint(id: "opened:" + UUID().uuidString, url: url,
            rootName: "", date: Date(), kind: .archive, kindLabel: "Opened archive",
            byteCount: nil, isExternalArchive: true, archiveKeyNamespace: archiveNamespace)
        points = [point]
        selectPoint(point.id)
    }
    var visiblePoints: [RestorePoint] {
        guard let selectedDestinationTarget else { return points }
        return points.filter {
            guard let target = $0.destinationTarget else { return true }
            return Self.matchesDestinationScope(target, selected: selectedDestinationTarget,
                states: destinationStates, key: destinationKey)
        }
    }

    var statusDestinationStates: [BackupController.DestinationBackupState] {
        destinationStates.filter(\.isCurrent)
    }

    nonisolated static func matchesDestinationScope(_ target: String, selected: String,
        states: [BackupController.DestinationBackupState], key: (String) -> String) -> Bool {
        if key(target) == key(selected) { return true }
        guard let current = states.first(where: { key($0.target) == key(selected) }), current.isCurrent,
              let previous = states.first(where: { key($0.target) == key(target) }), !previous.isCurrent else {
            return false
        }
        return current.role.contains("Secondary") == previous.role.contains("Secondary")
    }

    var currentDestinationLabel: String {
        currentPoint?.destinationLabel.map { " · \($0)" } ?? ""
    }

    func sizeLabel(for point: RestorePoint) -> String? {
        if point.kind == .archive { return point.byteCount.map { _ in point.sizeLabel } }
        return currentPointSizeLabels[point.id]
    }

    nonisolated private static func completeSizeLabel(for entries: [RestoreEntry]) -> String? {
        var total: Int64 = 0
        var hasFiles = false
        for file in entries where !file.isDirectory {
            hasFiles = true
            guard let size = file.byteCount else { return nil }
            let (sum, overflow) = total.addingReportingOverflow(size)
            guard !overflow else { return nil }
            total = sum
        }
        guard hasFiles else { return nil }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
    var selectedPlan: InstalledSchedule? { plans.first { $0.id == selectedPlanID } }
    /// Former destinations retain their archives but receive no future archival runs.
    var archiveRefreshProtection: ArchiveRefreshProtectionStatus {
        guard !isExternalArchive, let target = selectedDestinationTarget else {
            return ArchiveRefreshProtectionStatus(configuration: nil)
        }
        let selected = destinationKey(target)
        let isCurrent = destinationStates.first { destinationKey($0.target) == selected }?.isCurrent == true
        return ArchiveRefreshProtectionStatus(configuration: selectedPlan?.config,
            destinationIsCurrent: isCurrent)
    }
    var archivalEnabled: Bool { selectedPlan?.config.archivesEnabled ?? true }
    var syncModeTitle: String { selectedPlan?.config.resolvedSyncMode.title ?? "Snapshot" }
    var hasCurrentBackup: Bool { visiblePoints.contains { $0.kind == .current } }
    var archiveCount: Int { visiblePoints.filter { $0.kind == .archive }.count }
    private var archiveRetentionOverage: RestoreArchiveRetentionSummary? {
        guard !isExternalArchive, archivalEnabled, let config = selectedPlan?.config,
              let target = selectedDestinationTarget,
              [config.target, config.secondaryTarget].compactMap({ $0 }).contains(where: {
                  destinationKey($0) == destinationKey(target)
              }) else { return nil }
        return RestoreArchiveRetentionSummary.overLimit(archives: visiblePoints.filter { $0.kind == .archive },
            limit: max(1, config.archiveRetention))
    }
    var canRunArchiveForRetention: Bool { archiveRetentionOverage?.canRunArchive == true }
    var retentionNotice: RestoreRetentionNotice? {
        if isVerifyingLegacyArchives { return .verification("Verifying older encrypted archives…") }
        if let legacyVerificationFailure { return .verification(legacyVerificationFailure) }
        guard let overage = archiveRetentionOverage else { return nil }
        return .overLimit(overage)
    }
    var archiveStorageNotice: String? {
        guard !isExternalArchive, let plan = selectedPlan else { return nil }
        let target = selectedDestinationTarget ?? plan.config.target
        guard let folder = plan.config.customArchiveStorageFolder(for: target) else { return nil }
        guard unavailableArchiveTargets.contains(target) else { return nil }
        return "Archive location unavailable: \(folder). Reconnect its drive. Existing archive paths are kept."
    }
    var previousArchiveLocationNotice: String? {
        guard !isExternalArchive, let plan = selectedPlan else { return nil }
        let unavailable = unavailablePreviousArchiveTargets.contains(selectedDestinationTarget ?? plan.config.target)
        return unavailable ? "Reconnect the previous archive drive to browse any older copies. New archives use the current location." : nil
    }
    var archiveStatus: String {
        if archiveStorageNotice != nil { return "Some archive locations are unavailable · \(archiveCount) archive(s) currently accessible." }
        if isExternalArchive { return "Opened archive · Restore selected files into a new folder. The archive stays unchanged." }
        if selectedPlan?.config.isArchiveOnly == true {
            return archiveCount == 0
                ? "Archive Only · No source archive is available yet."
                : "Archive Only · Choose from \(archiveCount) retained source archive\(archiveCount == 1 ? "" : "s")."
        }
        if visiblePoints.contains(where: \.isUnrecordedCurrent) {
            let prefix = archivalEnabled ? "Archival enabled" : "Archival not selected"
            let archives = archiveCount == 0 ? "" : " · \(archiveCount) retained archive\(archiveCount == 1 ? "" : "s") available"
            return "\(prefix) · Existing files can be restored, but no completed \(syncModeTitle.lowercased()) backup is recorded for this Elephanto\(archives)."
        }
        if !archivalEnabled {
            if !hasCurrentBackup && archiveCount == 0 {
                return "Archival not selected · No \(syncModeTitle.lowercased()) backup is available yet."
            }
            if !hasCurrentBackup {
                return "Archival not selected · \(archiveCount) existing archive\(archiveCount == 1 ? " is" : "s are") still available; no latest \(syncModeTitle.lowercased()) backup."
            }
            return archiveCount == 0
                ? "Archival not selected · Only the latest \(syncModeTitle.lowercased()) backup can be restored."
                : "Archival not selected · Latest \(syncModeTitle.lowercased()) backup and \(archiveCount) existing archive\(archiveCount == 1 ? "" : "s") can be restored."
        }
        if !hasCurrentBackup && archiveCount == 0 {
            return "Archival enabled · No backup or retained archive is available yet."
        }
        if !hasCurrentBackup {
            return "Archival enabled · Choose from \(archiveCount) retained archive\(archiveCount == 1 ? "" : "s"); no latest \(syncModeTitle.lowercased()) backup."
        }
        return archiveCount == 0
            ? "Archival enabled · No retained archives yet; the latest \(syncModeTitle.lowercased()) backup is available."
            : "Archival enabled · Choose from \(archiveCount) dated archive\(archiveCount == 1 ? "" : "s") or the latest \(syncModeTitle.lowercased()) backup."
    }
    var archiveHelp: String {
        "Each archive is a separate restore point. Protected archives require their password or recovery key; older .tar.gz archives remain readable."
    }
    var currentFiles: [RestoreEntry] {
        let files = ensureContentsIndex().filesByParent[folderPath] ?? []
        guard usesPagedCurrent, let pageFilePaths else { return files }
        return files.filter { pageFilePaths.contains($0.path) }
    }

    func sortFiles(by column: RestoreFileSort.Column) {
        guard canUseContents, !livePageLoading else { return }
        fileSort = RestoreFileSort(column: column, ascending: fileSort?.column == column
            ? !(fileSort?.ascending ?? true) : column == .name)
        fileSearchCache = nil; fileBrowseCache = nil
        if usesPagedCurrent { loadLivePage(folderPath, offset: 0) }
    }

    func files(matching query: String) -> [RestoreEntry] {
        let trimmed = ElephantoSearchInputPolicy.bounded(query).trimmingCharacters(in: .whitespacesAndNewlines)
        let cached = trimmed.isEmpty ? fileBrowseCache : fileSearchCache
        if let cache = cached, cache.folder == folderPath, cache.query == trimmed { return cache.entries }
        let files: [RestoreEntry]
        if trimmed.isEmpty { files = currentFiles }
        else if usesPagedCurrent { files = liveSearchEntries }
        else { files = ensureContentsIndex().files.filter { $0.path.localizedStandardContains(trimmed) } }

        let ordered: [RestoreEntry]
        if let fileSort { ordered = files.sorted(by: fileSort.precedes) }
        else if !trimmed.isEmpty && !usesPagedCurrent { ordered = files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending } }
        else { ordered = files }
        if trimmed.isEmpty { fileBrowseCache = (folderPath, trimmed, ordered) }
        else { fileSearchCache = (folderPath, trimmed, ordered) }
        return ordered
    }
    var visibleFolders: [RestoreEntry] {
        if let visibleFolderCache { return visibleFolderCache }
        let index = ensureContentsIndex()
        var visible: [RestoreEntry] = []
        var pending = expandedPaths.contains("")
            ? Array((index.foldersByParent[""] ?? []).reversed()) : []
        while let folder = pending.popLast() {
            visible.append(folder)
            if expandedPaths.contains(folder.path) {
                pending.append(contentsOf: (index.foldersByParent[folder.path] ?? []).reversed())
            }
        }
        visibleFolderCache = visible
        return visible
    }
    var folderName: String {
        folderPath.split(separator: "/").last.map(String.init) ?? planLabel
    }
    var planLabel: String {
        if isExternalArchive { return currentPoint?.url.lastPathComponent ?? "Opened archive" }
        guard let plan = plans.first(where: { $0.id == selectedPlanID }) else { return "Backup" }
        return URL(fileURLWithPath: plan.config.source).lastPathComponent
    }
    var previewEntry: RestoreEntry? {
        guard let previewPath, let entry = ensureContentsIndex().byPath[previewPath],
              !entry.isDirectory else { return nil }
        return entry
    }
    var displayedPreviewEntry: RestoreEntry? {
        selectedFileCount == 1 ? selectedFiles.first : previewEntry
    }
    var isEntirePlanSelected: Bool {
        let index = ensureContentsIndex()
        if usesPagedCurrent { return selectedDirectoryPaths.contains("") && liveExcludedPaths.isEmpty }
        guard !entries.isEmpty else { return false }
        return selectedFileCount == index.files.count
            && selectedDirectoryCount == index.directories.count
            && (!index.files.isEmpty || selectedDirectoryPaths.contains(""))
    }
    var restoreActionTitle: String {
        if isEntirePlanSelected { return "Restore Entire Elephanto" }
        if usesPagedCurrent && !selectedDirectoryPaths.isEmpty { return "Restore Selected Folders" }
        if selectedFileCount > 1 { return "Restore \(selectedFileCount) Files" }
        if selectedFileCount == 0 && selectedDirectoryCount > 0 { return "Restore Selected Folders" }
        return "Restore Selected"
    }
    var selectedFiles: [RestoreEntry] {
        ensureSelectionIndex()
        return selectedFileCache
    }
    var selectedFilesSizeLabel: String? {
        if usesPagedCurrent, !selectedDirectoryPaths.isEmpty { return selectedFolderTotals?.sizeLabel }
        ensureSelectionIndex()
        return selectedFileSizeLabel
    }
    var selectedFileCount: Int {
        if usesPagedCurrent, !selectedDirectoryPaths.isEmpty { return selectedFolderTotals?.fileCount ?? 0 }
        ensureSelectionIndex()
        return selectedFileCache.count
    }
    var selectedDirectoryCount: Int {
        ensureSelectionIndex()
        return selectedDirectoryCacheCount
    }
    var hasSelection: Bool { selectedFileCount > 0 || selectedDirectoryCount > 0 }

    /// A paged listing is never a complete selection. Measure folder choices
    /// independently, off the main actor, without retaining a recursive file list.
    private func measureSelectedFolders() {
        selectionMeasurementTask?.cancel(); selectionMeasurementID = UUID()
        selectedFolderTotals = nil; selectionMeasurementError = nil
        guard usesPagedCurrent, !selectedDirectoryPaths.isEmpty,
              let point = currentPoint, !showsProtectedArchivePanel else {
            isMeasuringSelection = false; return
        }
        isMeasuringSelection = true
        let generation = selectionMeasurementID
        let paths = selectedPaths, folders = selectedDirectoryPaths, excluded = liveExcludedPaths
        selectionMeasurementTask = Task { [weak self] in
            // Coalesce the synchronous path/folder/exclusion edits of one click.
            await Task.yield()
            guard !Task.isCancelled, self?.selectionMeasurementID == generation else { return }
            let read = Task.detached(priority: .utility) {
                try Self.measureCurrentSelection(point, selectedPaths: paths, folders: folders, excluded: excluded)
            }
            let result = await withTaskCancellationHandler { await read.result } onCancel: { read.cancel() }
            guard !Task.isCancelled, let self, self.selectionMeasurementID == generation,
                  self.currentPoint?.id == point.id else { return }
            self.isMeasuringSelection = false
            switch result {
            case .success(let totals): self.selectedFolderTotals = totals
            case .failure(let error): self.selectionMeasurementError = error.localizedDescription
            }
        }
    }

    nonisolated static func measureCurrentSelection(_ point: RestorePoint, selectedPaths: Set<String>,
                                                    folders: Set<String>, excluded: Set<String>) throws -> SelectionTotals {
        guard point.kind == .current else { throw CocoaError(.fileReadInvalidFileName) }
        let root = point.url.resolvingSymlinksInPath()
        var totals = SelectionTotals()
        // Match streaming restore's closest explicit folder/exclusion rule.
        func included(_ path: String) -> Bool {
            var ancestor = path
            while true {
                if folders.contains(ancestor) { return true }
                if excluded.contains(ancestor) { return false }
                if ancestor.isEmpty { return false }
                ancestor = parentPath(ancestor)
            }
        }
        func countFile(_ url: URL) throws {
            try Task.checkCancellation()
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
            guard url.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else { throw CocoaError(.fileReadNoPermission) }
            guard info.isRegularFile == true else { return }
            guard let size = info.fileSize, size >= 0, totals.fileCount < Int.max else { throw CocoaError(.fileReadUnknown) }
            let (sum, overflow) = totals.byteCount.addingReportingOverflow(Int64(size))
            guard !overflow else { throw CocoaError(.fileReadTooLarge) }
            totals.fileCount += 1; totals.byteCount = sum
        }
        let roots = folders.filter { path in
            guard !path.isEmpty else { return true }
            var ancestor = parentPath(path)
            while true {
                if folders.contains(ancestor) { return false }
                if ancestor.isEmpty { return true }
                ancestor = parentPath(ancestor)
            }
        }
        for selected in roots.sorted() {
            // The bounded reader validates the root's permissions and rejects
            // aliases before the recursive measurement begins.
            _ = try readCurrentPage(from: point, folder: selected, limit: 1)
            let source = selected.isEmpty ? root : root.appendingPathComponent(selected)
            var failure: Error?
            guard let iterator = FileManager.default.enumerator(at: source,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [],
                errorHandler: { _, error in failure = error; return false }) else { throw CocoaError(.fileReadUnknown) }
            for case let url as URL in iterator {
                try Task.checkCancellation()
                let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                // DirectoryEnumerator does not descend into symlinks. Calling
                // skipDescendants here can skip a later real directory instead.
                if info.isSymbolicLink == true { continue }
                let canonical = url.resolvingSymlinksInPath()
                guard canonical.path.hasPrefix(root.path + "/") else { throw CocoaError(.fileReadNoPermission) }
                let relative = String(canonical.path.dropFirst(root.path.count + 1))
                guard safeRelativePath(relative) else { throw CocoaError(.fileReadInvalidFileName) }
                if included(relative) { try countFile(canonical) }
                else if info.isDirectory == true, !folders.contains(where: { $0.hasPrefix(relative + "/") }) {
                    iterator.skipDescendants()
                }
            }
            if let failure { throw failure }
        }
        // Explicit files inside excluded folders are restored separately too.
        // Files covered by a streamed root were already counted exactly once.
        for path in selectedPaths.subtracting(folders).sorted() where !included(path) && !excluded.contains(path) {
            guard safeRelativePath(path) else { throw CocoaError(.fileReadInvalidFileName) }
            try countFile(point.url.appendingPathComponent(path))
        }
        return totals
    }

    func isSelectedFile(_ path: String) -> Bool {
        if usesPagedCurrent {
            var ancestor = path
            while true {
                if selectedPaths.contains(ancestor) { return true }
                if liveExcludedPaths.contains(ancestor) { return false }
                if ancestor.isEmpty { return false }
                ancestor = Self.parentPath(ancestor)
            }
        }
        if selectedPaths.contains("") { return true }
        var ancestor = path
        while !ancestor.isEmpty {
            if selectedPaths.contains(ancestor) { return true }
            ancestor = Self.parentPath(ancestor)
        }
        return false
    }

    nonisolated private static func parentPath(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    private func ensureContentsIndex() -> ContentsIndex {
        if let contentsIndex { return contentsIndex }
        // Direct entry assignment is also used by fixtures. Production installs
        // the already-built index alongside its asynchronous listing result.
        let index = Self.indexContents(entries)
        contentsIndex = index
        return index
    }

    private func ensureSelectionIndex() {
        guard folderSelectionDirty else { return }
        let index = ensureContentsIndex()
        selectedFileCache = selectedPaths.isEmpty ? [] : index.files.filter { isSelectedFile($0.path) }
        selectedFileSizeLabel = Self.completeSizeLabel(for: selectedFileCache)
        selectedDirectoryCacheCount = usesPagedCurrent ? selectedDirectoryPaths.count : selectedDirectoryPaths.intersection(index.directories).count
        var selectedCounts: [String: Int] = [:]
        for entry in selectedFileCache {
            var ancestor = entry.parent
            while true {
                selectedCounts[ancestor, default: 0] += 1
                if ancestor.isEmpty { break }
                ancestor = Self.parentPath(ancestor)
            }
        }
        for path in selectedDirectoryPaths where index.directories.contains(path) {
            var ancestor = path
            while true {
                selectedCounts[ancestor, default: 0] += 1
                if ancestor.isEmpty { break }
                ancestor = Self.parentPath(ancestor)
            }
        }
        fullySelectedFolders = Set(index.folderItemCounts.compactMap { path, count in
            count > 0 && selectedCounts[path] == count ? path : nil
        })
        folderSelectionDirty = false
    }

    func isFullySelected(_ path: String) -> Bool {
        if usesPagedCurrent {
            return isSelectedFile(path) && !liveExcludedPaths.contains { path.isEmpty || $0.hasPrefix(path + "/") }
        }
        ensureSelectionIndex()
        return fullySelectedFolders.contains(path)
    }

    func hasSubfolders(_ path: String) -> Bool {
        if !(ensureContentsIndex().foldersByParent[path] ?? []).isEmpty { return true }
        return usesPagedCurrent && subfolderPresence[path] == true
    }

    func toggleExpanded(_ path: String) {
        guard canUseContents else { return }
        if expandedPaths.contains(path) {
            expandedPaths.remove(path)
            if usesPagedCurrent {
                func inside(_ candidate: String) -> Bool { path.isEmpty || candidate.hasPrefix(path + "/") }
                for key in Array(treeReads.keys) where key == path || inside(key) {
                    treeReads.removeValue(forKey: key)?.task.cancel()
                }
                // Collapsed branches release cached descendants while the
                // current file page and its ancestors remain in place.
                entries.removeAll { entry in
                    guard entry.isDirectory, inside(entry.path), entry.parent != path else { return false }
                    return entry.path != folderPath && !folderPath.hasPrefix(entry.path + "/") && entry.parent != folderPath
                }
                loadedTreeFolders = loadedTreeFolders.filter { $0 == path || $0 == folderPath || !inside($0) }
                pendingTreeReads = pendingTreeReads.filter { $0 != path && !inside($0) }
                drainPendingTreeReads()
            }
        } else {
            expandedPaths.insert(path)
            if usesPagedCurrent { loadTreeChildren(path); restoreExpandedTreeChildren() }
        }
    }

    func expandAncestors(of path: String) {
        expandedPaths.insert("")
        let components = path.split(separator: "/")
        guard !components.isEmpty else { return }
        for count in 1...components.count {
            expandedPaths.insert(components.prefix(count).joined(separator: "/"))
        }
    }

    func reload(plans: [InstalledSchedule]) {
        guard !isRestoring else {
            pendingPlansReload = plans
            return
        }
        pendingPlansReload = nil
        if isExternalArchive, let id = selectedPointID {
            self.plans = plans
            if !isRestoring { selectPoint(id) }
            return
        }
        let samePlans = hasLoadedPlans && Self.planSignature(self.plans) == Self.planSignature(plans)
        let displayedPlan = selectedPlanID
        hasLoadedPlans = true
        self.plans = plans
        let planID = plans.contains { $0.id == selectedPlanID } ? selectedPlanID : plans.first?.id
        selectedPlanID = planID
        if samePlans, let planID, displayedPlan == planID, currentPoint != nil {
            startDiscovery(planID, preservingBrowseState: true)
        } else {
            selectPlan(planID ?? "")
        }
    }

    func reloadIfNeeded(plans: [InstalledSchedule], preferredPlanID: String?) {
        supplementalReadsAllowed = true
        guard !isRestoring else {
            pendingPlansReload = plans
            return
        }
        if isExternalArchive { self.plans = plans; return }
        if !hasLoadedPlans || Self.planSignature(self.plans) != Self.planSignature(plans) {
            selectedPlanID = preferredPlanID
            reload(plans: plans)
        } else if let preferredPlanID, preferredPlanID != selectedPlanID {
            selectPlan(preferredPlanID)
        } else if !isLoading, now() - (lastContentsReadAt ?? -.infinity) >= 30 {
            refreshBackupContents(showProgress: false)
        }
        if !isLoading { loadUnselectedCurrentSizes(); checkVisibleSubfolders() }
    }

    /// Also compare on page entry: notifications are not delivered to a closed page.
    func observeBackupState(completedRuns: [BackupController.CompletedBackupRun], syncState: BackupSyncState) {
        let previous = observedBackupState
        observedBackupState = (completedRuns, syncState)
        guard let previous,
              previous.runs != completedRuns || previous.state != syncState else { return }
        refreshBackupContents(showProgress: false)
    }

    /// Backups can change contents without changing the plan configuration.
    /// Coalesce notifications during a scan or copy, then read once more afterward.
    func retryLoading() {
        guard !isLoading, !isDiscovering, !isRestoring else { return }
        if let point = currentPoint { loadPoint(point) }
        else if let id = selectedPlanID { startDiscovery(id, preservingBrowseState: true) }
    }

    func refreshBackupContents(showProgress: Bool = true) {
        guard let id = selectedPlanID else { return }
        if isLoading || isRestoring {
            pendingContentsRefresh = true
            pendingRefreshShowsProgress = pendingRefreshShowsProgress || showProgress
            return
        }
        startDiscovery(id, preservingBrowseState: true, quiet: !showProgress)
    }

    private func finishContentsRefresh() {
        if let plans = pendingPlansReload {
            pendingPlansReload = nil
            reload(plans: plans)
            return
        }
        if pendingContentsRefresh {
            pendingContentsRefresh = false
            let showProgress = pendingRefreshShowsProgress
            pendingRefreshShowsProgress = false
            refreshBackupContents(showProgress: showProgress)
        }
    }

    private func destinationKey(_ target: String) -> String {
        canonicalTargets[target] ?? URL(fileURLWithPath: target).standardizedFileURL.path
    }

    static func planSignature(_ plans: [InstalledSchedule]) -> [String] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return plans.map { $0.id + ":" + String($0.usesLegacyAgents) + ":" +
            ((try? encoder.encode($0.config))?.base64EncodedString() ?? "") }
    }

    /// Metadata only: no selection, file listing, unlock or Keychain mutation.
    /// Keep one short-lived entry; plan changes and explicit refreshes bypass it.
    func invalidatePrefetchedRestorePoints() { prefetchID = UUID(); prefetchedDiscovery = nil }

    func prefetchRestorePoints(for plan: InstalledSchedule) async {
        let signature = Self.planSignature([plan])
        let requestID = prefetchID
        if let cached = prefetchedDiscovery, cached.signature == signature, now() - cached.readAt < 30 { return }
        let logs = logDirectoryForPlan(plan), reader = discover
        let read = Task.detached(priority: .utility) { try? reader(plan, logs) }
        let found = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
        guard !Task.isCancelled, !read.isCancelled, prefetchID == requestID, let found else { return }
        prefetchedDiscovery = (signature, found, now())
    }

    func selectPlan(_ id: String) {
        guard !isRestoring else { return }
        startDiscovery(id, allowPrefetched: true)
    }

    private func startDiscovery(_ id: String, searchRequest: RestoreSearchRequest? = nil,
                                preservingBrowseState: Bool = false, quiet: Bool = false,
                                allowPrefetched: Bool = false) {
        quietContentsRefresh = quiet
        isRefreshingContents = preservingBrowseState && selectedPlanID == id && currentPoint != nil
            && plans.contains { $0.id == id }
        pendingBrowseState = isRefreshingContents
            ? BrowseState(pointID: selectedPointID, files: selectedPaths,
                          directories: selectedDirectoryPaths, folder: folderPath,
                          preview: previewPath, expanded: expandedPaths, exclusions: liveExcludedPaths,
                          selectedEntries: entries.filter { !$0.isDirectory && selectedPaths.contains($0.path) }) : nil
        pendingContentsRefresh = false
        pendingRefreshShowsProgress = false
        lastContentsReadAt = nil
        dismissPreview()
        discoveryTask?.cancel()
        legacyVerificationTask?.cancel(); legacyVerificationID = UUID()
        isVerifyingLegacyArchives = false
        if !preservingBrowseState || selectedPlanID != id { legacyVerificationFailure = nil }
        entryTask?.cancel()
        for read in currentSizeReads.values { read.task.cancel() }
        currentSizeReads.removeAll()
        attemptedCurrentSizes.removeAll()
        if !isRefreshingContents { currentPointSizeLabels.removeAll() }
        statusTask?.cancel()
        statusID = UUID()
        loadID = UUID() // An old contents load must not populate a newly selected plan.
        discoveryID = UUID()
        let requestID = discoveryID
        let previousPoint = selectedPlanID == id ? selectedPointID : nil
        if selectedPlanID != id { selectedDestinationTarget = nil }
        selectedPlanID = id
        if !isRefreshingContents {
            points = []
            destinationStates = []
            unavailableArchiveTargets = []
            unavailablePreviousArchiveTargets = []
            clearDisplayedContents()
        }
        pendingSearchRelativePath = searchRequest.flatMap { $0.relativePath.isEmpty ? nil : $0.relativePath }
        error = nil
        guard let plan = selectedPlan else {
            isDiscovering = false
            isLoading = false
            selectedDestinationTarget = nil
            return
        }
        isDiscovering = true
        isLoading = true
        if allowPrefetched, let cached = prefetchedDiscovery,
           cached.signature == Self.planSignature([plan]), now() - cached.readAt < 30 {
            prefetchedDiscovery = nil
            finishDiscovery(.success(cached.value), requestID: requestID,
                            previousPoint: previousPoint, searchRequest: searchRequest)
            return
        }
        prefetchedDiscovery = nil
        let logs = logDirectoryForPlan(plan)
        let reader = discover
        discoveryTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result { try reader(plan, logs) }
            guard !Task.isCancelled else { return }
            await self?.finishDiscovery(result, requestID: requestID,
                                        previousPoint: previousPoint, searchRequest: searchRequest)
        }
    }

    private func finishDiscovery(_ result: Result<RestoreDiscovery, Error>, requestID: UUID,
                                 previousPoint: String?, searchRequest: RestoreSearchRequest?) {
        guard discoveryID == requestID else { return }
        isDiscovering = false
        switch result {
        case .success(let found):
            func key(_ target: String) -> String {
                found.canonicalTargets[target] ?? URL(fileURLWithPath: target).standardizedFileURL.path
            }
            let requestedTarget = searchRequest?.destinationTarget ?? selectedDestinationTarget
            let matchedTarget = requestedTarget.flatMap { requested in
                found.targets.first { key($0) == key(requested) }
            }
            if searchRequest?.archivePath != nil, requestedTarget != nil, matchedTarget == nil {
                applyDiscovery(found, destination: nil)
                clearDisplayedContents()
                isRefreshingContents = false
                isLoading = false
                pendingBrowseState = nil
                error = "This archive's destination is no longer available. Choose another restore point."
                finishContentsRefresh()
                return
            }
            let target = matchedTarget ?? found.targets.first
            let available = found.points.map(namespacedPoint).filter { point in
                guard let target, let destination = point.destinationTarget else { return true }
                return Self.matchesDestinationScope(destination, selected: target,
                    states: found.destinationStates, key: key)
            }
            let preferred: String?
            if let archivePath = searchRequest?.archivePath {
                let requested = URL(fileURLWithPath: archivePath).standardizedFileURL
                guard let archive = available.first(where: { $0.kind == .archive && $0.url.standardizedFileURL == requested }) else {
                    applyDiscovery(found, destination: target)
                    clearDisplayedContents()
                    isRefreshingContents = false
                    isLoading = false
                    pendingBrowseState = nil
                    error = "This archive is no longer available. Choose another restore point."
                    finishContentsRefresh()
                    return
                }
                preferred = archive.id
            } else {
                preferred = searchRequest != nil
                    ? available.first(where: { $0.kind == .current })?.id
                    : previousPoint.flatMap { id in available.contains { $0.id == id } ? id : nil }
            }
            if let point = available.first(where: { $0.id == preferred }) ?? available.first {
                if isRefreshingContents {
                    // Publish discovery and its selected listing together; until then
                    // visible labels and entries still belong to the previous snapshot.
                    loadPoint(point, discovery: found, destination: target)
                } else {
                    applyDiscovery(found, destination: target)
                    selectPoint(point.id)
                }
            } else {
                applyDiscovery(found, destination: target)
                clearDisplayedContents()
                isRefreshingContents = false
                isLoading = false
                pendingBrowseState = nil
                lastContentsReadAt = now()
                finishContentsRefresh()
            }
        case .failure(let failure):
            isLoading = false
            isRefreshingContents = false
            error = "Could not find restore points: \(failure.localizedDescription)"
            selectedPaths = []
            selectedDirectoryPaths = []
            pendingBrowseState = nil
            finishContentsRefresh()
        }
    }

    private func namespacedPoint(_ point: RestorePoint) -> RestorePoint {
        var copy = point
        copy.archiveKeyNamespace = archiveNamespace
        return copy
    }

    private func applyDiscovery(_ found: RestoreDiscovery, destination: String?) {
        canonicalTargets = found.canonicalTargets
        points = found.points.map(namespacedPoint)
        destinationStates = found.destinationStates
        unavailableArchiveTargets = found.unavailableArchiveTargets
        unavailablePreviousArchiveTargets = found.unavailablePreviousArchiveTargets
        selectedDestinationTarget = destination
        currentPointSizeLabels.removeAll()
    }

    private func clearDisplayedContents() {
        livePageLoading = false; loadedLiveFolderPath = nil
        for read in treeReads.values { read.task.cancel() }
        treeReads.removeAll(); pendingTreeReads = []; loadedTreeFolders = []; treeReadWarning = nil
        subfolderCheck?.task.cancel(); subfolderCheck = nil
        pendingSubfolderChecks = []; attemptedSubfolderChecks = []; subfolderPresence = [:]
        liveSearchTask?.cancel(); liveSearchTask = nil; liveSearchID = UUID()
        liveSearchEntries = []; liveExcludedPaths = []; liveHasMore = false
        livePageOffset = 0; liveNextOffset = 0; livePreviousOffsets = []
        pageBoundaries = [:]; pageFilePaths = nil

        readableEncryptedPointID = nil
        displayedArchiveRevision = nil
        isArchiveLocked = false
        entries = []
        selectedPointID = nil
        selectedPaths = []
        selectedDirectoryPaths = []
        folderPath = ""
        previewPath = nil
        expandedPaths = [""]
    }

    /// Status scans are independent of the selected files and never run during rendering.
    func refreshDestinationStates() {
        guard !isLoading, !isRestoring, let plan = selectedPlan else { return }
        statusTask?.cancel()
        statusID = UUID()
        let requestID = statusID
        let logs = logDirectoryForPlan(plan)
        let accessHoldsURL = self.accessHoldsURL
        statusTask = Task.detached(priority: .utility) { [weak self] in
            let states = Self.readDestinationStates(for: plan, baseLogs: logs, accessHoldsURL: accessHoldsURL)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.statusID == requestID else { return }
                self.destinationStates = states
            }
        }
    }

    nonisolated private static func readDestinationStates(for plan: InstalledSchedule,
                                                          baseLogs: URL, accessHoldsURL: URL? = nil) -> [BackupController.DestinationBackupState] {
        BackupController.historyDestinationBackupStates(
            current: BackupController.destinationBackupStates(for: plan, base: baseLogs, accessHoldsURL: accessHoldsURL),
            activities: BackupController.calendarDestinationActivities(for: plan, base: baseLogs),
            archiveDestinations: plan.config.archiveDestinations
        )
    }

    nonisolated static func discoverRestorePoints(for plan: InstalledSchedule,
                                                  baseLogs: URL, accessHoldsURL: URL? = nil) throws -> RestoreDiscovery {
        let fm = FileManager.default
        var found: [RestorePoint] = []
        let recordedCreation = ElephantoActivityHistory.load(from: ElephantoActivityHistory.file(in: baseLogs))
            .last(where: { $0.kind == .scheduleCreated })?.date
        let createdAt = recordedCreation ?? Self.savedPlanDate(plan)
        let currentTargets = plan.config.destinationTargets
        let records = ElephantoDestinationHistory.known(in: baseLogs, current: currentTargets)
        let targets = currentTargets + records.map(\.target).filter { target in
            !currentTargets.contains { BackupPaths.destinationIdentity($0) == BackupPaths.destinationIdentity(target) }
        }
        let showsDestinationName = targets.count > 1
        for (index, destination) in targets.enumerated() {
            try Task.checkCancellation()
            let isCurrent = index < currentTargets.count
            let destinationRecord = records.first { $0.id == BackupPaths.destinationIdentity(destination) }
            let destinationStart = destinationRecord?.introducedAt == .distantPast
                ? nil : destinationRecord?.introducedAt
            let target = URL(fileURLWithPath: destination).standardizedFileURL
            let folderDate = (try? target.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]))
                .flatMap { $0.creationDate ?? $0.contentModificationDate }
            let rootName = target.lastPathComponent
            let recordedRole = destinationRecord?.originalRole
            let destinationLabel = isCurrent
                ? "\(ElephantoDestinationLabel.title(index: index)) · \(rootName)"
                : "\(ElephantoDestinationLabel.title(role: "Former \(recordedRole ?? "destination")")) · \(rootName)"
            let destinationSuffix = showsDestinationName ? " · \(destinationLabel)" : ""
            let logs = BackupPaths.destinationLogs(base: baseLogs, target: destination, isPrimary: index == 0)
            if !plan.config.isArchiveOnly,
               let children = try? fm.contentsOfDirectory(at: target, includingPropertiesForKeys: nil),
               !children.isEmpty {
                let completion = Self.currentBackupCompletionDate(
                    in: BackupController.completedBackupRuns(in: logs),
                    mode: plan.config.resolvedSyncMode
                )
                found.append(RestorePoint(id: "current:" + target.path, url: target,
                                          rootName: rootName,
                                          date: completion ?? createdAt ?? destinationStart ?? folderDate ?? .distantPast,
                                          kind: .current,
                                          kindLabel: completion == nil
                                            ? "Existing files · no completed backup recorded\(destinationSuffix)"
                                            : "Latest \(plan.config.resolvedSyncMode.title.lowercased()) backup\(destinationSuffix)",
                                          byteCount: nil, hasRecordedCompletion: completion != nil,
                                          planCreatedAt: createdAt ?? destinationStart,
                                          destinationLabel: showsDestinationName ? destinationLabel : nil,
                                          destinationTarget: destination))
            }
            let lineage = plan.config.archiveDestinations?[destination]
            let archiveDirectories = BackupPaths.archiveDirectories(target: destination, lineage: lineage, includeRetired: true)
            let activeDirectories = isCurrent
                ? (lineage?.retiredLocations?.isEmpty == false
                    ? BackupPaths.archiveDirectories(target: destination, lineage: lineage)
                    : archiveDirectories)
                : []
            let activeArchivePaths = Set(activeDirectories.map { BackupSafety.canonicalPath($0.path) })
            for archiveDirectory in archiveDirectories {
                try Task.checkCancellation()
                let isActiveDirectory = activeArchivePaths.contains(BackupSafety.canonicalPath(archiveDirectory.path))
                let archives = (try? fm.contentsOfDirectory(at: archiveDirectory,
                    includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                    options: [.skipsHiddenFiles])) ?? []
                for archive in archives where ArchiveCrypto.isArchive(archive) {
                    try Task.checkCancellation()
                    guard let values = try? archive.resourceValues(forKeys: [.contentModificationDateKey,
                                                                             .fileSizeKey, .isRegularFileKey,
                                                                             .isSymbolicLinkKey]),
                          values.isRegularFile == true, values.isSymbolicLink != true,
                          let date = values.contentModificationDate else { continue }
                    let name = archive.lastPathComponent.lowercased()
                    let cycle = name.hasPrefix("elephanto_monthly_") ? "Monthly"
                        : name.hasPrefix("elephanto_days_") ? "Days" : "Weekly"
                    let usableStamp = isActiveDirectory ? ArchiveIntegrity.usableRetentionStamp(at: archive) : nil
                    let retention: RestorePoint.RetentionDisposition
                    if !isActiveDirectory {
                        retention = .outsideRetention
                    } else if ArchiveCrypto.isEncrypted(archive) && ArchiveIntegrity.receiptIsMissing(for: archive) {
                        // A worker cannot verify an encrypted legacy copy without its receipt.
                        retention = .unverifiedEncrypted
                    } else if usableStamp == nil {
                        retention = .unverifiedArchive
                    } else {
                        retention = .candidate
                    }
                    found.append(RestorePoint(id: "archive:" + archive.path, url: archive,
                                              rootName: rootName, date: date, kind: .archive,
                                              kindLabel: "\(cycle) archive\(destinationSuffix)",
                                              byteCount: values.fileSize.map(Int64.init),
                                              destinationLabel: showsDestinationName ? destinationLabel : nil,
                                              destinationTarget: destination, retentionDisposition: retention,
                                              archivePhysicalIdentity: (usableStamp ?? ArchiveIntegrity.dataStamp(at: archive))?.physicalIdentity))
                }
            }
        }
        try Task.checkCancellation()
        var keys: [String: String] = [:]
        for target in targets {
            let canonical = BackupSafety.canonicalPath(target)
            keys[target] = canonical
            keys[URL(fileURLWithPath: target).standardizedFileURL.path] = canonical
        }
        // Renamed paths can discover the same archive through multiple bindings.
        var seenPointIDs = Set<String>()
        let unique = found.filter { seenPointIDs.insert($0.id).inserted }
        // Probe archive mounts and permissions in the discovery task, never in SwiftUI rendering.
        let currentUnavailable = Set(plan.config.destinationTargets.filter { target in
            let lineage = plan.config.archiveDestinations?[target]
            return !BackupPaths.archiveRootIsAvailable(BackupPaths.archiveWriteRoot(target: target, lineage: lineage), target: target, lineage: lineage)
        })
        let previousUnavailable = Set(plan.config.destinationTargets.filter { target in
            guard let lineage = plan.config.archiveDestinations?[target] else { return false }
            return lineage.locations.contains { $0.root != lineage.writeRoot && !BackupPaths.archiveLocationIsAvailable($0) }
        })
        return RestoreDiscovery(points: unique.sorted { $0.date > $1.date }, targets: targets,
                                canonicalTargets: keys,
                                destinationStates: readDestinationStates(for: plan, baseLogs: baseLogs, accessHoldsURL: accessHoldsURL),
                                unavailableArchiveTargets: currentUnavailable, unavailablePreviousArchiveTargets: previousUnavailable)
    }

    func selectDestination(_ target: String) {
        guard !isRefreshingContents, !isRestoring else { return }
        selectedDestinationTarget = target
        if isDiscovering { return }
        guard !visiblePoints.contains(where: { $0.id == selectedPointID }) else { return }
        if let first = visiblePoints.first { selectPoint(first.id) }
        else {
            entryTask?.cancel()
            loadID = UUID()
            clearDisplayedContents()
            isLoading = false
        }
    }

    nonisolated private static func savedPlanDate(_ plan: InstalledSchedule) -> Date? {
        let url: URL
        if plan.usesLegacyAgents {
            url = FileManager.default.fileExists(atPath: BackupPaths.config.path)
                ? BackupPaths.config : BackupPaths.legacyConfig
        } else {
            url = BackupPaths.scheduleConfig(id: plan.id)
        }
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return values?.creationDate ?? values?.contentModificationDate
    }

    nonisolated static func currentBackupCompletionDate(in runs: [BackupController.CompletedBackupRun],
                                                        mode: BackupSyncMode) -> Date? {
        guard mode != .archiveOnly else { return nil }
        let modeTitle = mode == .live ? "Elephanto Live" : "Elephanto Snapshot"
        return runs.filter { $0.title == "Elephanto Now" || $0.title == modeTitle }
            .map(\.date).max()
    }

    func selectPoint(_ id: String) {
        guard !isDiscovering, !isRefreshingContents, !isRestoring,
              let point = points.first(where: { $0.id == id }) else { return }
        loadPoint(point)
    }

    /// Unlock completion may race a background read; reuse its coalesced refresh
    /// rather than letting the busy selection guard discard the unlocked retry.
    func reloadAfterUnlock(_ id: String) {
        guard currentPoint?.id == id, !isRestoring else { return }
        if selectedPlanID != nil { refreshBackupContents(showProgress: false) }
        else { selectPoint(id) }
        verifyUnlockedLegacyArchives()
    }

    private func verifyUnlockedLegacyArchives() {
        guard !isVerifyingLegacyArchives, !isExternalArchive, let configuration = selectedPlan?.config else { return }
        // Limit metadata adoption to current owned retention groups. Former
        // destinations and externally opened archives remain browse-only.
        let legacy = points.filter { $0.kind == .archive && $0.isEncrypted }
            .map { ($0.url, $0.archiveKeyNamespace) }
        guard !legacy.isEmpty else { return }
        legacyVerificationTask?.cancel()
        legacyVerificationID = UUID()
        let request = legacyVerificationID
        isVerifyingLegacyArchives = true
        legacyVerificationTask = Task.detached(priority: .utility) { [weak self] in
            // Folder enumeration and authentication stay off the UI thread,
            // including when a destination is on a slow network device.
            let allowed = Set(configuration.destinationTargets.flatMap { target in
                BackupPaths.archiveDirectories(target: target, lineage: configuration.archiveDestinations?[target])
                    .map { BackupSafety.canonicalPath($0.path) }
            })
            var failures = 0
            var adoptedReceipt = false
            for (url, namespace) in legacy {
                guard !Task.isCancelled else { return }
                guard allowed.contains(BackupSafety.canonicalPath(url.deletingLastPathComponent().path)) else { continue }
                let wasMissing = ArchiveIntegrity.receiptIsMissing(for: url)
                do {
                    try ArchiveCrypto.verifyLegacyForRetention(url, namespace: namespace, cancelled: { Task.isCancelled })
                    if wasMissing && !ArchiveIntegrity.receiptIsMissing(for: url) { adoptedReceipt = true }
                }
                catch { failures += 1 }
            }
            guard !Task.isCancelled else { return }
            let failureCount = failures
            let shouldRefreshRetention = adoptedReceipt
            await MainActor.run { [weak self] in
                guard let self, self.legacyVerificationID == request else { return }
                self.isVerifyingLegacyArchives = false
                let kept = failureCount == 1 ? "1 older archive was kept" : "\(failureCount) older archives were kept"
                self.legacyVerificationFailure = failureCount == 0 ? nil
                    : "\(kept) because verification failed. Check the backup drive or unlock each archive with its original password or a matching recovery key."
                if shouldRefreshRetention { self.refreshBackupContents(showProgress: false) }
            }
        }
    }

    private struct PagedContents: Sendable {
        let entries: [RestoreEntry]
        let page: CurrentPage
        let folder: String
        let state: BrowseState?
        let sizeLabel: String?
    }

    private struct EncryptedArchiveListing: Sendable {
        let identity: ArchiveCrypto.SessionArchiveIdentity
        let entries: [RestoreEntry]
        let index: ContentsIndex
        let pathBytes: Int?
    }

    private struct CachedArchiveListing: Sendable {
        let url: URL
        let includesArchiveRoot: Bool
        let expiresAt: TimeInterval
        let listing: EncryptedArchiveListing

        func matches(_ point: RestorePoint) -> Bool {
            url == point.url && includesArchiveRoot == point.isExternalArchive
        }
    }

    private struct LoadedPoint: Sendable {
        let entries: [RestoreEntry]
        let index: ContentsIndex
        var live: PagedContents?
        var sizeLabel: String?
        var encryptedListing: EncryptedArchiveListing?
        var reusedUntil: TimeInterval?
        var archiveRevision: RestoreArchiveRevision?
    }

    // These limits apply to the whole in-memory cache, including older selections.
    private nonisolated static let archiveCacheMaxCount = 4
    private nonisolated static let archiveCacheMaxRows = 10_000
    private nonisolated static let archiveCacheMaxPathBytes = 2 * 1024 * 1024
    private nonisolated static let archiveCacheLifetime: TimeInterval = 15 * 60

    nonisolated private static func encryptedArchiveContents(_ point: RestorePoint, revision: RestoreArchiveRevision, cached: CachedArchiveListing?,
        list: (RestorePoint, FileHandle) throws -> [RestoreEntry]) throws -> LoadedPoint {
        let loaded = try ArchiveCrypto.withSessionArchive(point.url, namespace: point.archiveKeyNamespace,
            input: revision.listingInput) { identity, decrypt in
            if identity.canCacheListing, let cached, cached.listing.identity == identity {
                let listing = cached.listing
                return LoadedPoint(entries: listing.entries, index: listing.index,
                    encryptedListing: listing, reusedUntil: cached.expiresAt, archiveRevision: revision)
            }

            let input = try decrypt()
            defer { try? input.close() }
            let entries = try list(point, input)
            let index = Self.indexContents(entries)
            var cost: Int?
            if identity.canCacheListing, entries.count <= Self.archiveCacheMaxRows {
                let pathBytes = entries.reduce(0) { $0 + $1.path.utf8.count + ($1.rawArchivePath?.utf8.count ?? 0) }
                if pathBytes <= Self.archiveCacheMaxPathBytes { cost = pathBytes }
            }
            return LoadedPoint(entries: entries, index: index,
                encryptedListing: EncryptedArchiveListing(identity: identity, entries: entries, index: index, pathBytes: cost),
                archiveRevision: revision)
        }
        try revision.validate(revision.listingInput)
        return loaded
    }

    private func pruneArchiveListings() {
        let cutoff = now()
        cachedArchiveListings.removeAll { $0.expiresAt <= cutoff || !$0.listing.identity.isSessionCurrent }
    }

    private func rememberArchiveListing(_ listing: EncryptedArchiveListing, for point: RestorePoint, reusedUntil: TimeInterval?) {
        pruneArchiveListings()
        cachedArchiveListings.removeAll { $0.matches(point) }
        guard supplementalReadsAllowed, listing.pathBytes != nil else { return }
        cachedArchiveListings.append(CachedArchiveListing(url: point.url, includesArchiveRoot: point.isExternalArchive,
            expiresAt: reusedUntil ?? now() + Self.archiveCacheLifetime, listing: listing))
        while cachedArchiveListings.count > Self.archiveCacheMaxCount
            || cachedArchiveListings.reduce(0, { $0 + $1.listing.entries.count }) > Self.archiveCacheMaxRows
            || cachedArchiveListings.reduce(0, { $0 + ($1.listing.pathBytes ?? 0) }) > Self.archiveCacheMaxPathBytes {
            cachedArchiveListings.removeFirst()
        }
    }

    /// Revalidate only the explicit selection, never enumerate a selected folder.
    /// Missing entries are pruned; unreadable or unsafe paths fail the refresh.
    nonisolated private static func currentEntry(_ path: String, in point: RestorePoint) throws -> RestoreEntry? {
        guard path.isEmpty || safeRelativePath(path) else { return nil }
        var url = point.url
        let parts = path.split(separator: "/").map(String.init)
        for component in [""] + parts {
            if !component.isEmpty { url.appendPathComponent(component) }
            var info = stat()
            if lstat(url.path, &info) != 0 {
                if errno == ENOENT || errno == ENOTDIR { return nil }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let kind = info.st_mode & S_IFMT
            guard kind != S_IFLNK else { return nil }
            if component != parts.last || path.isEmpty { guard kind == S_IFDIR else { return nil } }
        }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey])
        guard values.isDirectory == true || values.isRegularFile == true else { return nil }
        return RestoreEntry(path: path, rawArchivePath: nil, isDirectory: values.isDirectory == true,
            byteCount: values.isDirectory == true ? nil : values.fileSize.map(Int64.init))
    }

    nonisolated private static func readPagedContents(_ point: RestorePoint, state: BrowseState?, autoBrowse: Bool, sort: RestoreFileSort?) throws -> PagedContents {
        let root = try readCurrentPage(from: point, folder: "")
        var folder = "", selected = Set<String>(), directories = Set<String>()
        var retained: [RestoreEntry] = [], preview: String?, expanded: Set<String> = [""]
        if let state {
            for path in state.files {
                try Task.checkCancellation()
                if let entry = try currentEntry(path, in: point) {
                    let expectedDirectory = path.isEmpty || state.directories.contains(path)
                    guard entry.isDirectory == expectedDirectory else { continue }
                    selected.insert(path)
                    if entry.isDirectory { directories.insert(path) }
                    else { retained.append(entry) }
                }
            }
            if let entry = try currentEntry(state.folder, in: point), entry.isDirectory { folder = state.folder }
            if let path = state.preview, let entry = try currentEntry(path, in: point), !entry.isDirectory {
                preview = path; retained.append(entry)
            }
            for path in state.expanded {
                if let entry = try currentEntry(path, in: point), entry.isDirectory { expanded.insert(path) }
            }
        } else if autoBrowse { folder = root.entries.first(where: \.isDirectory)?.path ?? "" }
        let page = folder.isEmpty && sort == nil ? root : try readCurrentPage(from: point, folder: folder, sort: sort)
        // Keep the tree ancestors and explicit selected files beside the current
        // bounded page. Publish all of them only after every read succeeds.
        var ancestor = folder
        while !ancestor.isEmpty {
            if let entry = try currentEntry(ancestor, in: point) { retained.append(entry) }
            expanded.insert(ancestor); ancestor = parentPath(ancestor)
        }
        let entries = Array(Dictionary((root.entries + page.entries + retained).map { ($0.path, $0) }, uniquingKeysWith: { _, latest in latest }).values)
        let completeRoot = !root.hasMore && !root.entries.contains(where: \.isDirectory)
        let label = completeRoot ? completeSizeLabel(for: root.entries) : nil
        let validated = state.map { original in
            BrowseState(pointID: original.pointID, files: selected, directories: directories,
                folder: folder, preview: preview, expanded: expanded,
                exclusions: original.exclusions.filter { safeRelativePath($0) }, selectedEntries: retained.filter { !$0.isDirectory })
        }
        return PagedContents(entries: entries, page: page, folder: folder, state: validated, sizeLabel: label)
    }

    private func loadPoint(_ point: RestorePoint, discovery: RestoreDiscovery? = nil, destination: String? = nil) {
        let id = point.id
        let preservesSnapshot = discovery != nil && isRefreshingContents
        let savedState = pendingBrowseState?.pointID == id ? pendingBrowseState : nil
        let autoBrowse = pendingSearchRelativePath == nil
        dismissPreview()
        if isLoading, let previous = currentPoint, previous.kind == .current { attemptedCurrentSizes.remove(previous.id) }
        entryTask?.cancel(); loadID = UUID()
        let currentLoadID = loadID, currentDiscoveryID = discoveryID
        if !preservesSnapshot { clearDisplayedContents(); selectedPointID = id }
        if point.kind == .current {
            currentSizeReads.removeValue(forKey: id)?.task.cancel()
            attemptedCurrentSizes.remove(id)
            if !preservesSnapshot { currentPointSizeLabels.removeValue(forKey: id) }
        }
        error = nil; isLoading = true
        pruneArchiveListings()
        let sort = fileSort, reader = entryReader, archiveReader = listDecryptedArchive
        let paged = usesDefaultEntryReader && point.kind == .current
        let realArchive = usesDefaultEntryReader && point.kind == .archive
        let encrypted = realArchive && point.isEncrypted
        let cachedArchive = encrypted ? cachedArchiveListings.first { $0.matches(point) } : nil
        entryTask = Task.detached(priority: .userInitiated) {
            let result = Result<LoadedPoint, Error> {
                try Task.checkCancellation()
                if realArchive {
                    let revision = try RestoreArchiveRevision(at: point.url)
                    if encrypted {
                        return try Self.encryptedArchiveContents(point, revision: revision, cached: cachedArchive, list: archiveReader)
                    }
                    let loaded = try Self.readArchiveEntries(from: point, input: revision.listingInput)
                    try revision.validate(revision.listingInput)
                    return LoadedPoint(entries: loaded, index: Self.indexContents(loaded), archiveRevision: revision)
                }
                let live = paged ? try Self.readPagedContents(point, state: savedState, autoBrowse: autoBrowse, sort: sort) : nil
                let loaded = try live?.entries ?? reader(point)
                let sizeLabel = point.kind == .current ? (live?.sizeLabel ?? (paged ? nil : Self.completeSizeLabel(for: loaded))) : nil
                return LoadedPoint(entries: loaded, index: Self.indexContents(loaded), live: live, sizeLabel: sizeLabel)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled, self.loadID == currentLoadID, self.discoveryID == currentDiscoveryID else { return }
                let authenticated = result.flatMap { loaded -> Result<LoadedPoint, Error> in
                    guard loaded.encryptedListing?.identity.isSessionCurrent != false else { return .failure(ArchiveSecurityError.locked) }
                    return .success(loaded)
                }
                switch authenticated {
                case .success(let loaded):
                    if let expiresAt = loaded.reusedUntil, expiresAt <= self.now() {
                        self.pruneArchiveListings()
                        self.loadPoint(point, discovery: discovery, destination: destination)
                        return
                    }
                    if let listing = loaded.encryptedListing {
                        self.rememberArchiveListing(listing, for: point, reusedUntil: loaded.reusedUntil)
                    }
                    let inheritsSelection = !realArchive || (loaded.archiveRevision.map {
                        self.displayedArchiveRevision?.matches($0) == true
                    } ?? false)
                    let index = loaded.index, live = loaded.live
                    if let discovery { self.applyDiscovery(discovery, destination: destination) }
                    self.clearDisplayedContents(); self.selectedPointID = id
                    self.displayedArchiveRevision = loaded.archiveRevision
                    self.readableEncryptedPointID = point.isEncrypted ? id : nil
                    self.entries = loaded.entries; self.contentsIndex = index
                    if point.kind == .current { self.currentPointSizeLabels[id] = loaded.sizeLabel }
                    if let live { self.recordPage(live.page, sort: sort) }
                    self.liveHasMore = live?.page.hasMore ?? false
                    self.liveNextOffset = live?.page.nextOffset ?? 0
                    self.folderPath = live?.folder ?? index.foldersByParent[""]?.first?.path ?? ""
                    self.loadedLiveFolderPath = live?.folder
                    // File pages are partial; folder-only reads establish tree children independently.
                    self.expandAncestors(of: self.folderPath)
                    self.previewPath = self.currentFiles.first?.path
                    if let state = live?.state ?? savedState {
                        if live != nil {
                            self.selectedPaths = state.files; self.selectedDirectoryPaths = state.directories
                            self.liveExcludedPaths = state.exclusions
                            self.previewPath = state.preview; self.expandedPaths = state.expanded
                        } else {
                            let files = Set(index.files.map(\.path)), directories = index.directories.union([""])
                            if inheritsSelection {
                                self.selectedPaths = state.files.intersection(files)
                                self.selectedDirectoryPaths = state.directories.intersection(directories)
                            }
                            self.folderPath = directories.contains(state.folder) ? state.folder : ""
                            self.previewPath = state.preview.flatMap { files.contains($0) ? $0 : nil }
                            self.expandedPaths = state.expanded.intersection(directories).union([""])
                        }
                    }
                    self.lastContentsReadAt = self.now(); self.isLoading = false; self.isRefreshingContents = false
                    self.measureSelectedFolders()
                    if let path = self.pendingSearchRelativePath {
                        self.pendingSearchRelativePath = nil; self.focusLoadedEntry(path)
                    }
                    self.loadUnselectedCurrentSizes()
                    self.restoreExpandedTreeChildren()
                    if point.isEncrypted { self.verifyUnlockedLegacyArchives() }
                case .failure(let failure):
                    self.displayedArchiveRevision = nil
                    if encrypted { self.cachedArchiveListings.removeAll { $0.matches(point) } }
                    let needsUnlock = (failure as? ArchiveSecurityError)?.needsUnlock ?? false
                    // Discovery reads public archive metadata independently of
                    // decryption. A locked selection must not hide newly created
                    // or deleted restore points behind the previous snapshot.
                    // Clear any previously unlocked files before publishing the
                    // refreshed locked selection, including a replacement point.
                    if needsUnlock, let discovery {
                        self.applyDiscovery(discovery, destination: destination)
                        self.clearDisplayedContents()
                        self.selectedPointID = id
                    }
                    if point.isEncrypted && self.currentPoint?.id == id {
                        self.readableEncryptedPointID = nil
                        self.entries = []
                    }
                    self.isArchiveLocked = needsUnlock
                    self.error = "Could not read this restore point: \(failure.localizedDescription)"
                    self.selectedPaths = []; self.selectedDirectoryPaths = []; self.liveExcludedPaths = []
                    self.currentPointSizeLabels[id] = nil
                    self.isLoading = false; self.isRefreshingContents = false
                }
                self.pendingBrowseState = nil; self.finishContentsRefresh()
            }
        }
        loadUnselectedCurrentSizes()
    }

    /// Constant-memory, cancellable measurement is independent of page loading.
    /// One destination at a time, capped by work/time; incomplete totals stay unknown.
    nonisolated private static func currentSizeLabel(_ point: RestorePoint) throws -> String? {
        guard let root = try currentEntry("", in: point), root.isDirectory else { return nil }
        var failure: Error?, total: Int64 = 0, count = 0, files = 0
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        guard let iterator = FileManager.default.enumerator(at: point.url,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey], options: [],
            errorHandler: { _, error in failure = error; return false }) else { return nil }
        for case let url as URL in iterator {
            try Task.checkCancellation(); count += 1
            guard count <= 200_000, ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            let size: Int64? = try autoreleasepool {
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard info.isSymbolicLink != true, info.isRegularFile == true else { return nil }
                guard let bytes = info.fileSize else { throw CocoaError(.fileReadUnknown) }
                return Int64(bytes)
            }
            if let size {
                let (sum, overflow) = total.addingReportingOverflow(size); guard !overflow else { return nil }
                total = sum; files += 1
            }
        }
        if let failure { throw failure }
        return files > 0 ? ByteCountFormatter.string(fromByteCount: total, countStyle: .file) : nil
    }

    private func loadUnselectedCurrentSizes() {
        guard supplementalReadsAllowed, currentSizeReads.isEmpty else { return }
        let generation = discoveryID
        for point in visiblePoints where point.kind == .current {
            guard currentPointSizeLabels[point.id] == nil, !attemptedCurrentSizes.contains(point.id) else { continue }
            if point.id == selectedPointID && isLoading { continue }
            attemptedCurrentSizes.insert(point.id)
            let requestID = UUID(), reader = entryReader, streaming = usesDefaultEntryReader
            let task = Task.detached(priority: .utility) { [weak self] in
                let label = try? (streaming ? Self.currentSizeLabel(point) : Self.completeSizeLabel(for: reader(point)))
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.discoveryID == generation, self.currentSizeReads[point.id]?.id == requestID else { return }
                    self.currentSizeReads.removeValue(forKey: point.id)
                    self.currentPointSizeLabels[point.id] = label; self.loadUnselectedCurrentSizes()
                }
            }
            currentSizeReads[point.id] = (requestID, task)
            break
        }
    }

    func suspendSupplementalReads() {
        cachedArchiveListings.removeAll()
        legacyVerificationTask?.cancel(); legacyVerificationID = UUID()
        isVerifyingLegacyArchives = false
        supplementalReadsAllowed = false
        attemptedCurrentSizes.subtract(currentSizeReads.keys)
        for read in currentSizeReads.values { read.task.cancel() }
        currentSizeReads.removeAll()
        for read in treeReads.values { read.task.cancel() }
        treeReads.removeAll(); pendingTreeReads = []; cancelLiveSearch()
        subfolderCheck?.task.cancel(); subfolderCheck = nil
        pendingSubfolderChecks = []
        attemptedSubfolderChecks = Set(subfolderPresence.keys)
    }

    private func restoreExpandedTreeChildren() {
        guard usesPagedCurrent, supplementalReadsAllowed else { return }
        if expandedPaths.contains("") { loadTreeChildren("") }
        for entry in visibleFolders where expandedPaths.contains(entry.path) { loadTreeChildren(entry.path) }
        checkVisibleSubfolders()
    }

    /// Unknown child state reserves alignment space, never a false disclosure.
    /// Inspect one immediate directory at a time off the main actor; failure
    /// remains a warning rather than proof that a directory is empty.
    private func checkVisibleSubfolders() {
        guard usesPagedCurrent, canUseContents, supplementalReadsAllowed else { return }
        for path in [""] + visibleFolders.map(\.path) where !attemptedSubfolderChecks.contains(path) {
            if !(ensureContentsIndex().foldersByParent[path] ?? []).isEmpty { continue }
            pendingSubfolderChecks.insert(path)
        }
        drainSubfolderChecks()
    }

    private func drainSubfolderChecks() {
        guard supplementalReadsAllowed, subfolderCheck == nil,
              let path = pendingSubfolderChecks.min(), let point = currentPoint else { return }
        pendingSubfolderChecks.remove(path); attemptedSubfolderChecks.insert(path)
        let id = UUID(), generation = discoveryID
        let task = Task.detached(priority: .utility) { [weak self] in
            let result = Result { try Self.readCurrentPage(from: point, folder: path, limit: 1, directoriesOnly: true) }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.discoveryID == generation, self.currentPoint?.id == point.id,
                      self.subfolderCheck?.id == id else { return }
                self.subfolderCheck = nil
                switch result {
                case .success(let page): self.subfolderPresence[path] = !page.entries.isEmpty
                case .failure(let error): self.treeReadWarning = "Could not check child folders in "
                    + (path.isEmpty ? self.planLabel : path) + ": " + error.localizedDescription + " Refresh to retry."
                }
                self.drainSubfolderChecks()
            }
        }
        subfolderCheck = (id, path, task)
    }

    private func drainPendingTreeReads() {
        while treeReads.isEmpty, let path = pendingTreeReads.min() {
            pendingTreeReads.remove(path)
            if expandedPaths.contains(path) { loadTreeChildren(path) }
        }
    }

    private func loadTreeChildren(_ path: String) {
        guard supplementalReadsAllowed, !loadedTreeFolders.contains(path), treeReads[path] == nil, let point = currentPoint else { return }
        guard treeReads.isEmpty else { pendingTreeReads.insert(path); return }
        let generation = discoveryID, requestID = UUID()
        let task = Task.detached(priority: .utility) { [weak self] in
            let result = Result { try Self.readCurrentPage(from: point, folder: path, directoriesOnly: true) }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.discoveryID == generation, self.currentPoint?.id == point.id,
                      self.treeReads[path]?.id == requestID else { return }
                self.treeReads.removeValue(forKey: path)
                switch result {
                case .success(let page):
                    self.loadedTreeFolders.insert(path); self.treeReadWarning = nil
                    self.entries = Array(Dictionary((self.entries + page.entries.filter(\.isDirectory)).map { ($0.path, $0) }, uniquingKeysWith: { _, latest in latest }).values)
                    self.restoreExpandedTreeChildren()
                case .failure(let failure):
                    self.expandedPaths.remove(path)
                    self.treeReadWarning = "Could not read folder: " + failure.localizedDescription
                }
                self.drainPendingTreeReads()
            }
        }
        treeReads[path] = (requestID, task)
    }

    func focusSearchRequest(_ request: RestoreSearchRequest) {
        guard !isRestoring, consumedSearchRequestID != request.requestID,
              plans.contains(where: { $0.id == request.planID }) else { return }
        consumedSearchRequestID = request.requestID
        startDiscovery(request.planID, searchRequest: request)
    }

    private func focusLoadedEntry(_ path: String) {
        guard let entry = entries.first(where: { $0.path == path }) else {
            if usesPagedCurrent, Self.safeRelativePath(path) {
                pendingSearchRelativePath = path
                // Search can target a parent outside the currently loaded immediate page.
                // The page reader validates that parent against the backup root.
                loadLivePage(Self.parentPath(path), offset: 0)
            }
            return
        }
        if entry.isDirectory {
            toggleSelection(entry.path)
            browseFolder(entry.path)
        } else {
            toggleSelection(entry.path)
            browseFolder(entry.parent)
            previewPath = entry.path
        }
    }

    func browseFolder(_ path: String) {
        guard canUseContents, path.isEmpty || ensureContentsIndex().directories.contains(path) else { return }
        if usesPagedCurrent {
            // Re-selecting the displayed folder is a local interaction, not another disk read.
            if loadedLiveFolderPath == path, !livePageLoading, pendingSearchRelativePath == nil { return }
            loadLivePage(path, offset: 0); return
        }
        folderPath = path
        expandAncestors(of: path)
        previewPath = currentFiles.first?.path
    }

    func nextLivePage() {
        guard usesPagedCurrent, canUseContents, liveHasMore else { return }
        livePreviousOffsets.append(livePageOffset)
        loadLivePage(folderPath, offset: liveNextOffset, preservesHistory: true)
    }
    func previousLivePage() {
        guard usesPagedCurrent, canUseContents, let offset = livePreviousOffsets.popLast() else { return }
        loadLivePage(folderPath, offset: offset, preservesHistory: true)
    }
    private func loadLivePage(_ path: String, offset: Int, preservesHistory: Bool = false) {
        guard let point = currentPoint, usesPagedCurrent else { return }
        entryTask?.cancel(); loadID = UUID()
        let generation = loadID
        let focusedPath = pendingSearchRelativePath
        pendingSearchRelativePath = nil
        let retained = entries.filter { entry in
            entry.isDirectory
                || (!entry.isDirectory && selectedPaths.contains(entry.path))
        }
        if !preservesHistory { livePreviousOffsets = []; pageBoundaries = [:] }
        let sort = fileSort, boundary = pageBoundaries[offset]
        livePageLoading = true; error = nil
        entryTask = Task.detached(priority: .userInitiated) {
            let result = Result { () -> (CurrentPage, [RestoreEntry], ContentsIndex) in
                let page = try Self.readCurrentPage(from: point, folder: path, offset: offset, sort: sort, after: boundary)
                var combined = Array(Dictionary((retained + page.entries).map { ($0.path, $0) }, uniquingKeysWith: { _, last in last }).values)
                if let focusedPath, !combined.contains(where: { $0.path == focusedPath }) {
                    guard Self.safeRelativePath(focusedPath) else { throw CocoaError(.fileReadInvalidFileName) }
                    let url = point.url.appendingPathComponent(focusedPath), root = point.url.resolvingSymlinksInPath().path
                    let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                    guard info.isSymbolicLink != true, info.isDirectory == true || info.isRegularFile == true,
                          url.resolvingSymlinksInPath().path.hasPrefix(root + "/") else { throw CocoaError(.fileReadNoPermission) }
                    combined.append(RestoreEntry(path: focusedPath, rawArchivePath: nil, isDirectory: info.isDirectory == true,
                        byteCount: info.isDirectory == true ? nil : info.fileSize.map(Int64.init)))
                }
                return (page, combined, Self.indexContents(combined))
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.loadID == generation, self.currentPoint?.id == point.id else { return }
                self.livePageLoading = false
                switch result {
                case .success(let (page, combined, index)):
                    self.loadedLiveFolderPath = path
                    if sort == nil { self.loadedTreeFolders.insert(path) }
                    self.entries = combined; self.contentsIndex = index
                    self.folderPath = path; self.expandAncestors(of: path)
                    if sort != nil, self.expandedPaths.contains(path) { self.loadTreeChildren(path) }
                    self.recordPage(page, sort: sort)
                    self.livePageOffset = offset; self.liveNextOffset = page.nextOffset; self.liveHasMore = page.hasMore
                    self.previewPath = self.currentFiles.first?.path
                    self.checkVisibleSubfolders()
                    if let focusedPath {
                        self.pageFilePaths?.insert(focusedPath)
                        self.fileSearchCache = nil; self.fileBrowseCache = nil
                        self.toggleSelection(focusedPath)
                        if index.byPath[focusedPath]?.isDirectory == true { self.browseFolder(focusedPath) }
                        else { self.previewPath = focusedPath }
                    }
                case .failure(let failure):
                    self.error = "Could not read this folder: " + failure.localizedDescription
                    self.selectedPaths = []; self.selectedDirectoryPaths = []; self.liveExcludedPaths = []
                }
            }
        }
    }
    private func recordPage(_ page: CurrentPage, sort: RestoreFileSort?) {
        // Selected files from other pages stay in the model, outside this listing.
        pageFilePaths = sort == nil ? nil : Set(page.entries.map(\.path))
        if sort != nil, page.hasMore { pageBoundaries[page.nextOffset] = page.entries.last }
        fileSearchCache = nil; fileBrowseCache = nil
    }

    func cancelLiveSearch() {
        liveSearchTask?.cancel(); liveSearchTask = nil; liveSearchID = UUID(); liveSearching = false
        liveSearchCompletion = .complete
        completedLiveSearchQuery = nil
    }
    func searchLiveBackup(_ query: String, delay: Duration = .milliseconds(ElephantoSearchTyping.milliseconds)) {
        guard usesPagedCurrent, let point = currentPoint else { return }
        liveSearchTask?.cancel(); liveSearchID = UUID(); liveSearchEntries = []
        liveSearchCompletion = .complete
        fileSearchCache = nil
        completedLiveSearchQuery = nil
        let text = ElephantoSearchInputPolicy.bounded(query).trimmingCharacters(in: .whitespacesAndNewlines), generation = liveSearchID
        guard !text.isEmpty else { liveSearching = false; return }
        liveSearching = true
        liveSearchTask = Task.detached(priority: .utility) {
            let result: LiveSearchResult
            do {
                try await Task.sleep(for: delay)
                result = try Self.searchCurrentBackup(point, query: text)
            } catch {
                guard !Task.isCancelled else { return }
                result = .init(entries: [], completion: .interrupted)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.liveSearchID == generation, self.currentPoint?.id == point.id else { return }
                self.liveSearchEntries = result.entries
                self.fileSearchCache = nil
                self.liveSearchCompletion = result.completion
                self.completedLiveSearchQuery = result.completion == .complete ? text : nil
                if !result.entries.isEmpty {
                    // Only matches checked within this restore point enter the browse index.
                    self.entries = Array(Dictionary((self.entries.filter { $0.isDirectory || $0.parent == self.folderPath || self.selectedPaths.contains($0.path) } + result.entries).map { ($0.path, $0) }, uniquingKeysWith: { _, last in last }).values)
                }
                self.liveSearching = false
            }
        }
    }

    struct CurrentPage: Sendable {
        let entries: [RestoreEntry]
        let nextOffset: Int
        let hasMore: Bool
    }
    nonisolated static func readCurrentPage(from point: RestorePoint, folder: String,
                                            offset: Int = 0, limit: Int = 200, directoriesOnly: Bool = false,
                                            sort: RestoreFileSort? = nil, after: RestoreEntry? = nil) throws -> CurrentPage {
        guard point.kind == .current, folder.isEmpty || safeRelativePath(folder), offset >= 0, limit > 0, limit <= 2_000 else { throw CocoaError(.fileReadInvalidFileName) }
        let root = point.url.resolvingSymlinksInPath(), location = folder.isEmpty ? point.url : point.url.appendingPathComponent(folder)
        let values = try location.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true,
              folder.isEmpty || location.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else { throw CocoaError(.fileReadNoPermission) }
        let descriptor = open(location.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw CocoaError(.fileReadNoPermission) }
        close(descriptor)
        var failure: Error?
        guard let iterator = FileManager.default.enumerator(at: location,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsSubdirectoryDescendants], errorHandler: { _, error in failure = error; return false }) else { throw CocoaError(.fileReadUnknown) }
        var visited = 0, eligible = 0, result: [RestoreEntry] = []
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while let url = iterator.nextObject() as? URL {
            try Task.checkCancellation()
            if directoriesOnly && (visited >= 200_000 || ProcessInfo.processInfo.systemUptime >= deadline) {
                throw CocoaError(.fileReadUnknown)
            }
            if sort == nil, visited < offset { visited += 1; continue }
            if sort == nil, result.count == limit { if let failure { throw failure }; return CurrentPage(entries: result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, nextOffset: visited, hasMore: true) }
            visited += 1
            let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isSymbolicLink != true, info.isDirectory == true || info.isRegularFile == true else { continue }
            if directoriesOnly && info.isDirectory != true { continue }
            let path = folder.isEmpty ? url.lastPathComponent : folder + "/" + url.lastPathComponent
            let entry = RestoreEntry(path: path, rawArchivePath: nil, isDirectory: info.isDirectory == true,
                byteCount: info.isDirectory == true ? nil : info.fileSize.map(Int64.init))
            if let sort {
                guard !entry.isDirectory, after.map({ sort.precedes($0, entry) }) ?? true else { continue }
                eligible += 1
                result.append(entry)
                // Scan this one directory, retaining at most two pages of candidates.
                if result.count == 2 * limit {
                    result.sort(by: sort.precedes)
                    result.removeLast(limit)
                }
            } else {
                result.append(entry)
            }
            if directoriesOnly && result.count == limit {
                return CurrentPage(entries: result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, nextOffset: visited, hasMore: true)
            }
        }
        if let failure { throw failure }
        if let sort {
            let page = Array(result.sorted(by: sort.precedes).prefix(limit))
            return CurrentPage(entries: page, nextOffset: offset + page.count, hasMore: eligible > limit)
        }
        return CurrentPage(entries: result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, nextOffset: visited, hasMore: false)
    }
    struct LiveSearchResult: Sendable {
        let entries: [RestoreEntry]
        let completion: LiveSearchCompletion
    }

    nonisolated static func searchCurrentBackup(_ point: RestorePoint, query: String) throws -> LiveSearchResult {
        let query = ElephantoSearchInputPolicy.bounded(query).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return LiveSearchResult(entries: [], completion: .complete) }
        _ = try readCurrentPage(from: point, folder: "", limit: 1)
        var failure: Error?, result: [RestoreEntry] = [], visited = 0
        let deadline = ProcessInfo.processInfo.systemUptime + 5, root = point.url.resolvingSymlinksInPath().path
        guard let iterator = FileManager.default.enumerator(at: point.url,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey], options: [],
            errorHandler: { _, error in failure = error; return false }) else { throw CocoaError(.fileReadUnknown) }
        for case let url as URL in iterator {
            try Task.checkCancellation(); visited += 1
            if result.count >= 2_000 || visited >= 200_000 || ProcessInfo.processInfo.systemUptime >= deadline { return LiveSearchResult(entries: result, completion: .bounded) }
            guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else {
                // Report an interrupted search, but keep only hits already validated above.
                return LiveSearchResult(entries: result, completion: .interrupted)
            }
            if info.isSymbolicLink == true { continue }
            guard info.isRegularFile == true else { continue }
            let canonical = url.resolvingSymlinksInPath().path
            guard canonical.hasPrefix(root + "/") else { continue }
            let path = String(canonical.dropFirst(root.count + 1))
            if path.localizedStandardContains(query) { result.append(RestoreEntry(path: path, rawArchivePath: nil, isDirectory: false, byteCount: info.fileSize.map(Int64.init))) }
        }
        return LiveSearchResult(entries: result, completion: failure == nil ? .complete : .interrupted)
    }

    func toggleFolderAndBrowse(_ path: String) {
        guard canUseContents else { return }
        // Selection must happen before an asynchronous page marks browsing busy.
        toggleSelection(path)
        browseFolder(path)
    }

    func revealArchiveInFinder(_ point: RestorePoint) {
        guard point.kind == .archive else { return }
        guard let values = try? point.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else {
            folderOpenFailureMessage = "This archive is no longer available at its recorded path. Reconnect its drive or refresh Restore points."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([point.url])
    }

    func openFolderInFinder(_ path: String) {
        guard canUseContents, !isOpeningFolder, let point = currentPoint,
              path.isEmpty || entries.contains(where: { $0.isDirectory && $0.path == path }) else { return }
        isOpeningFolder = true
        folderOpenFailureMessage = nil
        let folderEntries = entries
        let openingLoadID = loadID
        let openingDiscoveryID = discoveryID
        Task.detached(priority: .userInitiated) {
            let result = Result { try Self.prepareFolderForFinder(path, from: point, entries: folderEntries) }
            await MainActor.run {
                self.isOpeningFolder = false
                guard self.selectedPointID == point.id, self.loadID == openingLoadID,
                      self.discoveryID == openingDiscoveryID, self.canUseContents else {
                    if case .success(let prepared) = result,
                       let temporary = prepared.temporaryDirectory {
                        try? FileManager.default.removeItem(at: temporary)
                    }
                    return
                }
                switch result {
                case .success(let prepared):
                    if point.kind == .archive {
                        NSWorkspace.shared.activateFileViewerSelecting([prepared.url])
                    } else if !NSWorkspace.shared.open(prepared.url) {
                        if let temporary = prepared.temporaryDirectory {
                            try? FileManager.default.removeItem(at: temporary)
                        }
                        self.folderOpenFailureMessage = "Finder could not open this folder."
                    }
                case .failure(let failure):
                    self.folderOpenFailureMessage = failure.localizedDescription
                }
            }
        }
    }

    nonisolated static func prepareFolderForFinder(_ path: String, from point: RestorePoint,
                                                    entries: [RestoreEntry]) throws
        -> (url: URL, temporaryDirectory: URL?) {
        guard path.isEmpty || (safeRelativePath(path)
              && entries.contains(where: { $0.isDirectory && $0.path == path })) else {
            throw NSError(domain: "ElephantoRestore", code: 21,
                          userInfo: [NSLocalizedDescriptionKey: "The selected folder has an unsafe path."])
        }
        switch point.kind {
        case .current:
            let folder = path.isEmpty ? point.url : point.url.appendingPathComponent(path)
            let root = point.url.resolvingSymlinksInPath().path
            let resolved = folder.resolvingSymlinksInPath().path
            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard (path.isEmpty || resolved.hasPrefix(root + "/")),
                  values.isDirectory == true, values.isSymbolicLink != true else {
                throw NSError(domain: "ElephantoRestore", code: 22,
                              userInfo: [NSLocalizedDescriptionKey: "The backed-up folder is no longer safe to open."])
            }
            return (folder, nil)
        case .archive:
            let values = try point.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw NSError(domain: "ElephantoRestore", code: 23,
                              userInfo: [NSLocalizedDescriptionKey: "The selected archive is no longer available."])
            }
            return (point.url, nil)
        }
    }

    func toggleSelection(_ path: String) {
        guard canUseContents else { return }
        if usesPagedCurrent {
            let folder = path.isEmpty || entries.contains { $0.path == path && $0.isDirectory }
            if folder ? isFullySelected(path) : isSelectedFile(path) {
                selectedPaths = selectedPaths.filter { !path.isEmpty && $0 != path && !$0.hasPrefix(path + "/") }
                selectedDirectoryPaths = selectedDirectoryPaths.filter { !path.isEmpty && $0 != path && !$0.hasPrefix(path + "/") }
                liveExcludedPaths = liveExcludedPaths.filter { !path.isEmpty && $0 != path && !$0.hasPrefix(path + "/") }
                if !path.isEmpty { liveExcludedPaths.insert(path) }
            } else {
                liveExcludedPaths = liveExcludedPaths.filter { !path.isEmpty && $0 != path && !$0.hasPrefix(path + "/") }
                selectedPaths.insert(path)
                if folder { selectedDirectoryPaths.insert(path) }
            }
            folderSelectionDirty = true
            return
        }
        // Store explicit file choices so selecting a whole plan or folder still
        // lets someone deselect one child without an invisible parent override.
        let matching = entries.filter { !$0.isDirectory && (path.isEmpty ||
            $0.path == path || $0.path.hasPrefix(path + "/")) }.map(\.path)
        let isFolder = path.isEmpty || entries.contains { $0.isDirectory && $0.path == path }
        let matchingDirectories = isFolder ? Set(entries.filter {
            $0.isDirectory && (path.isEmpty || $0.path == path || $0.path.hasPrefix(path + "/"))
        }.map(\.path)).union([path]) : []
        guard !matching.isEmpty || !matchingDirectories.isEmpty else { return }
        let shouldDeselect = matching.allSatisfy { selectedPaths.contains($0) }
            && matchingDirectories.filter { !$0.isEmpty }
                .allSatisfy { selectedDirectoryPaths.contains($0) }
        if shouldDeselect {
            selectedPaths.subtract(matching)
            selectedDirectoryPaths.subtract(matchingDirectories)
        } else {
            selectedPaths.formUnion(matching)
            selectedDirectoryPaths.formUnion(matchingDirectories)
        }
        if selectedFileCount == 1 { previewPath = selectedFiles.first?.path }
    }

    func clearSelection() {
        guard canUseContents else { return }
        selectedPaths.removeAll()
        selectedDirectoryPaths.removeAll()
        liveExcludedPaths = []
    }

    func showPreview(_ entry: RestoreEntry) {
        guard canUseContents, !isPreparingPreview, !entry.isDirectory, let point = currentPoint,
              let entry = entries.first(where: { $0.path == entry.path && !$0.isDirectory }) else { return }
        let revision = displayedArchiveRevision
        guard point.kind != .archive || revision != nil else {
            let failure = RestoreArchiveReadError.revisionChanged
            invalidateArchiveContents(failure)
            previewFailureMessage = failure.localizedDescription
            return
        }
        dismissPreview()
        previewPath = entry.path
        folderPath = entry.parent
        expandAncestors(of: entry.parent)
        isPreparingPreview = true
        previewFailureMessage = nil
        let currentPreviewLoadID = previewLoadID
        Task.detached(priority: .userInitiated) {
            let result = Result { try Self.previewFile(entry, from: point, expectedArchive: revision) }
            await MainActor.run {
                guard self.previewLoadID == currentPreviewLoadID,
                      self.selectedPointID == point.id else {
                    if case .success(let prepared) = result,
                       let directory = prepared.temporaryDirectory {
                        try? FileManager.default.removeItem(at: directory)
                    }
                    return
                }
                self.isPreparingPreview = false
                switch result {
                case .success(let prepared):
                    self.previewTemporaryDirectory = prepared.temporaryDirectory
                    self.quickLookURL = prepared.url
                case .failure(let failure):
                    if let changed = failure as? RestoreArchiveReadError {
                        self.invalidateArchiveContents(changed)
                    }
                    self.previewFailureMessage = failure.localizedDescription
                }
            }
        }
    }

    func dismissPreview() {
        previewLoadID = UUID()
        isPreparingPreview = false
        quickLookURL = nil
        if let previewTemporaryDirectory {
            try? FileManager.default.removeItem(at: previewTemporaryDirectory)
            self.previewTemporaryDirectory = nil
        }
    }

    nonisolated static func previewFile(_ entry: RestoreEntry, from point: RestorePoint,
                                        expectedArchive: RestoreArchiveRevision? = nil)
        throws -> (url: URL, temporaryDirectory: URL?) {
        guard !entry.isDirectory, safeRelativePath(entry.path) else {
            throw NSError(domain: "ElephantoRestore", code: 19,
                          userInfo: [NSLocalizedDescriptionKey: "The selected file has an unsafe path."])
        }
        switch point.kind {
        case .current:
            let root = point.url.resolvingSymlinksInPath().path
            let file = point.url.appendingPathComponent(entry.path).standardizedFileURL
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard file.resolvingSymlinksInPath().path.hasPrefix(root + "/"),
                  values.isRegularFile == true, values.isSymbolicLink != true else {
                throw NSError(domain: "ElephantoRestore", code: 20,
                              userInfo: [NSLocalizedDescriptionKey: "The selected file is no longer safe to preview."])
            }
            return (file, nil)
        case .archive:
            let temporary = FileManager.default.temporaryDirectory
                .appendingPathComponent("Elephanto Preview " + UUID().uuidString, isDirectory: true)
            do {
                let folder = try copy(files: [entry], from: point, into: temporary, expectedArchive: expectedArchive)
                return (folder.appendingPathComponent(entry.path), temporary)
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                throw error
            }
        }
    }

    nonisolated private static func safeRelativePath(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/")
            && path.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private func invalidateArchiveContents(_ failure: RestoreArchiveReadError) {
        displayedArchiveRevision = nil
        selectedPaths = []
        selectedDirectoryPaths = []
        error = failure.localizedDescription
    }

    /// A changed archive always requires a fresh listing and an explicit new
    /// selection. Changed/unsafe parents keep the existing folder recovery.
    func recordRestoreFailure(_ failure: Error) {
        if let changed = failure as? RestoreArchiveReadError {
            invalidateArchiveContents(changed)
            restoreFailure = RestoreFailure(message: "No current files were replaced. \(changed.localizedDescription)",
                action: .reloadArchive)
            return
        }
        let error = failure as NSError
        let needsNewFolder = error.domain == "ElephantoRestore" && [25, 27].contains(error.code)
        restoreFailure = RestoreFailure(message: "No current files were replaced. \(failure.localizedDescription)",
            action: needsNewFolder ? .chooseFolder : .retryRestore)
    }

    func dismissRestoreFailure(id: UUID) {
        guard restoreFailure?.id == id else { return }
        restoreFailure = nil
    }

    func performRestoreFailureAction(chooseFolder: (() -> Void)? = nil, retryRestore: (() -> Void)? = nil) {
        guard let failure = restoreFailure else { return }
        dismissRestoreFailure(id: failure.id)
        switch failure.action {
        case .chooseFolder:
            if let chooseFolder { chooseFolder() } else { chooseRestoreParent() }
        case .retryRestore:
            if let retryRestore { retryRestore() } else { restoreSelected() }
        case .reloadArchive:
            retryLoading()
        }
    }

    func chooseRestoreParent() {
        let panel = NSOpenPanel()
        panel.title = "Choose a folder for restored files"
        panel.prompt = "Choose Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if FileManager.default.fileExists(atPath: restoreParent.path) {
            panel.directoryURL = restoreParent
        }
        if panel.runModal() == .OK, let chosen = panel.url { restoreParent = chosen }
    }

    func restoreSelected() {
        guard canUseContents, let point = currentPoint else { return }
        let files = selectedFiles
        guard hasSelection else { return }
        let revision = displayedArchiveRevision
        guard point.kind != .archive || revision != nil else {
            recordRestoreFailure(RestoreArchiveReadError.revisionChanged)
            return
        }
        let selectedCount = files.count
        let streamingFolders = usesPagedCurrent ? Array(selectedDirectoryPaths) : []
        let excluded = usesPagedCurrent ? liveExcludedPaths : []
        let entirePlan = isEntirePlanSelected
        let directories = entirePlan ? entries.filter(\.isDirectory) : entries.filter {
            $0.isDirectory && selectedDirectoryPaths.contains($0.path)
        }
        let parent = restoreParent
        let parentIdentity = chosenRestoreParentIdentity
        if hasChosenRestoreParent,
           parentIdentity == nil || BackupFolderIdentity.read(parent.path) != parentIdentity {
            restoreFailure = RestoreFailure(message: "The chosen restore folder is unavailable or has changed. Choose the folder again before restoring.",
                action: .chooseFolder)
            return
        }
        isRestoring = true
        error = nil
        restoreFailure = nil
        Task.detached(priority: .userInitiated) {
            let result = Result { () -> (URL, Int, Int) in
                var actualCount = selectedCount, actualDirectoryCount = directories.count
                let folder = try Self.copy(files: files, directories: directories, from: point, into: parent,
                    expectedParentIdentity: parentIdentity, expectedArchive: revision, streamingFolders: streamingFolders,
                    excludedPaths: excluded, copiedFileCount: { actualCount = $0 },
                    copiedDirectoryCount: { actualDirectoryCount = $0 })
                return (folder, actualCount, actualDirectoryCount)
            }
            await MainActor.run {
                self.isRestoring = false
                switch result {
                case .success(let (folder, actualCount, actualDirectoryCount)):
                    self.restoredFileCount = actualCount
                    self.restoredDirectoryCount = actualDirectoryCount
                    self.restoredEntirePlan = entirePlan
                    self.restoredFolder = folder
                case .failure(let failure):
                    self.recordRestoreFailure(failure)
                }
                self.finishContentsRefresh()
            }
        }
    }

    nonisolated static func readEntries(from point: RestorePoint) throws -> [RestoreEntry] {
        switch point.kind {
        case .current:
            let rootPath = point.url.resolvingSymlinksInPath().path
            // Validate the root as well as descendants. Foundation otherwise skips
            // unreadable subtrees and can return an apparently successful partial list.
            _ = try FileManager.default.contentsOfDirectory(at: point.url, includingPropertiesForKeys: nil)
            var enumerationFailure: Error?
            guard let enumerator = FileManager.default.enumerator(
                at: point.url,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [],
                errorHandler: { url, failure in
                    enumerationFailure = NSError(domain: "ElephantoRestore", code: 24,
                        userInfo: [NSLocalizedDescriptionKey:
                            "Could not read \(url.lastPathComponent). The backup listing is incomplete. \(failure.localizedDescription)",
                                   NSUnderlyingErrorKey: failure])
                    return false
                }
            ) else {
                throw NSError(domain: "ElephantoRestore", code: 24,
                              userInfo: [NSLocalizedDescriptionKey: "Could not read the backup folder."])
            }
            var result: [RestoreEntry] = []
            while let url = enumerator.nextObject() as? URL {
                try Task.checkCancellation()
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey,
                                                               .isSymbolicLinkKey, .fileSizeKey])
                if values.isSymbolicLink == true { continue }
                let childPath = url.resolvingSymlinksInPath().path
                guard values.isDirectory == true || values.isRegularFile == true,
                      childPath.hasPrefix(rootPath + "/") else { continue }
                let relative = String(childPath.dropFirst(rootPath.count + 1))
                result.append(RestoreEntry(path: relative, rawArchivePath: nil,
                                           isDirectory: values.isDirectory == true,
                                           byteCount: values.isDirectory == true ? nil : values.fileSize.map(Int64.init)))
                if result.count > 100_000 {
                    throw NSError(domain: "ElephantoRestore", code: 10,
                                  userInfo: [NSLocalizedDescriptionKey: "This backup contains too many items to browse at once."])
                }
            }
            if let enumerationFailure { throw enumerationFailure }
            return result
        case .archive:
            let revision = try RestoreArchiveRevision(at: point.url)
            let readable = try ArchiveCrypto.readableArchive(point.url, namespace: point.archiveKeyNamespace,
                input: revision.listingInput)
            defer { try? readable?.close() }
            let entries = try Self.readArchiveEntries(from: point, input: readable ?? revision.listingInput)
            try revision.validate(revision.listingInput)
            return entries
        }
    }

    nonisolated static func readArchiveEntries(from point: RestorePoint, input: FileHandle) throws -> [RestoreEntry] {
        let names = try tarOutput(["-tzf", "-"], archiveInput: input)
            .split(whereSeparator: \.isNewline).map(String.init)
        let details = try tarOutput(["-tvzf", "-"], archiveInput: input)
            .split(whereSeparator: \.isNewline).map(String.init)
        guard names.count == details.count else {
            throw NSError(domain: "ElephantoRestore", code: 11,
                          userInfo: [NSLocalizedDescriptionKey: "Archive listing is inconsistent."])
        }
        var result: [String: RestoreEntry] = [:]
        // A retained archive keeps the folder name recorded when it was made.
        // Resolve that root from validated members, not today's destination path.
        var archiveRoot: String?
        var members: [String: String] = [:] // normalized archive path -> displayed path
        var hardLinks: [String: String] = [:] // displayed path -> normalized target
        var materializedPathBytes = 0
        let processingDeadline = ProcessInfo.processInfo.systemUptime + 30
        func reservePath(_ path: String) throws {
            guard result[path] == nil else { return }
            let bytes = path.utf8.count
            guard result.count < 100_000, bytes <= 32 * 1024 * 1024 - materializedPathBytes else {
                throw NSError(domain: "ElephantoRestore", code: 10,
                              userInfo: [NSLocalizedDescriptionKey: "Archive paths exceed the safe browsing limit."])
            }
            materializedPathBytes += bytes
        }
        for (listedPath, detail) in zip(names, details) {
            let raw = try Self.decodeTarListedPath(listedPath)
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < processingDeadline else {
                throw NSError(domain: "ElephantoRestore", code: 20,
                              userInfo: [NSLocalizedDescriptionKey: "Archive paths took too long to process."])
            }
            guard let type = detail.first, type == "-" || type == "d" || type == "h" else { continue }
            let clean = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
            guard !clean.hasPrefix("/") else { continue }
            let memberComponents = clean.split(separator: "/", omittingEmptySubsequences: true)
            guard !memberComponents.isEmpty,
                  memberComponents.allSatisfy({ $0 != "." && $0 != ".." }) else { continue }
            let suffix: String
            if point.isExternalArchive {
                // Preserve the archive's own root folder; a fresh install has no
                // saved destination name to strip. Member paths are still validated below.
                suffix = clean
            } else {
                let root = String(memberComponents[0])
                if let archiveRoot, archiveRoot != root {
                    throw NSError(domain: "ElephantoRestore", code: 26,
                        userInfo: [NSLocalizedDescriptionKey: "The archive contains inconsistent backup root folders."])
                }
                archiveRoot = root
                guard memberComponents.count > 1 else { continue }
                suffix = memberComponents.dropFirst().joined(separator: "/")
            }
            let components = suffix.split(separator: "/", omittingEmptySubsequences: true)
            guard !components.isEmpty,
                  components.allSatisfy({ $0 != "." && $0 != ".." }) else { continue }
            guard components.count <= 256 else {
                throw NSError(domain: "ElephantoRestore", code: 23,
                              userInfo: [NSLocalizedDescriptionKey: "Archive folders are nested too deeply to browse safely."])
            }
            let relative = components.joined(separator: "/")
            for index in 1..<components.count {
                let parent = components.prefix(index).joined(separator: "/")
                if let existing = result[parent] {
                    guard existing.isDirectory else { throw CocoaError(.fileReadCorruptFile) }
                    // An explicit parent may already have its archived mode.
                    continue
                }
                try reservePath(parent)
                result[parent] = RestoreEntry(path: parent, rawArchivePath: nil,
                                              isDirectory: true, byteCount: nil)
            }
            let fields = detail.split(whereSeparator: \.isWhitespace)
            let size = type == "-" && fields.count > 4 ? Int64(fields[4]) : nil
            if let existing = result[relative], (!existing.isDirectory || type != "d") {
                throw NSError(domain: "ElephantoRestore", code: 16,
                              userInfo: [NSLocalizedDescriptionKey: "The archive contains duplicate file paths."])
            }
            try reservePath(relative)
            result[relative] = RestoreEntry(path: relative, rawArchivePath: raw,
                                            isDirectory: type == "d", byteCount: size, archivePermissions: Self.archivePermissions(in: detail))
            members[memberComponents.joined(separator: "/")] = relative
            if type == "h" {
                // Match the complete separately-listed name, including bsdtar's
                // escaping. Splitting on "link to" alone corrupts literal names.
                let marker = " " + listedPath + " link to "
                guard let range = detail.range(of: marker) else { throw CocoaError(.fileReadCorruptFile) }
                let target = try Self.decodeTarListedPath(String(detail[range.upperBound...]))
                let cleanTarget = target.hasPrefix("./") ? String(target.dropFirst(2)) : target
                let parts = cleanTarget.split(separator: "/", omittingEmptySubsequences: true)
                guard !cleanTarget.hasPrefix("/"), !parts.isEmpty, parts.count <= 256,
                      parts.allSatisfy({ $0 != "." && $0 != ".." }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                hardLinks[relative] = parts.joined(separator: "/")
            }
            if result.count > 100_000 {
                throw NSError(domain: "ElephantoRestore", code: 10,
                              userInfo: [NSLocalizedDescriptionKey: "This archive contains too many items to browse at once."])
            }
        }
        // A hard link is another ordinary filename, not a symbolic link to
        // follow on disk. Resolve only to validated regular archive members;
        // restore/preview their bytes into independent files at the original names.
        // Memoization bounds long chains, including forward references.
        var resolved: [String: RestoreEntry] = [:]
        for path in hardLinks.keys {
            var current = path, chain: [String] = [], seen = Set<String>()
            while resolved[current] == nil, let target = hardLinks[current] {
                try Task.checkCancellation()
                guard ProcessInfo.processInfo.systemUptime < processingDeadline,
                      seen.insert(current).inserted, let next = members[target] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                chain.append(current)
                current = next
            }
            guard let data = resolved[current] ?? result[current], !data.isDirectory,
                  data.rawArchivePath != nil, data.byteCount != nil else {
                throw CocoaError(.fileReadCorruptFile)
            }
            for alias in chain { resolved[alias] = data }
        }
        for (path, data) in resolved {
            result[path] = RestoreEntry(path: path, rawArchivePath: data.rawArchivePath,
                isDirectory: false, byteCount: data.byteCount, archivePermissions: data.archivePermissions)
        }
        return Array(result.values)
    }

    /// bsdtar uses an anchored glob even when the operand follows --.
    /// Escape every pattern metacharacter, including anchors and backslashes.
    nonisolated static func literalArchiveMemberPattern(_ raw: String) -> String {
        "^" + raw.map { "\\[]*?^$".contains($0) ? "\\" + String($0) : String($0) }.joined() + "$"
    }

    /// bsdtar's safe listing escapes backslashes/control bytes. Decode that
    /// representation before validation; the archive operand must use real bytes.
    nonisolated private static func decodeTarListedPath(_ value: String) throws -> String {
        let input = Array(value.utf8)
        var output: [UInt8] = [], index = 0
        let escapes: [UInt8: UInt8] = [92: 92, 97: 7, 98: 8, 102: 12, 110: 10, 114: 13, 116: 9, 118: 11]
        while index < input.count {
            guard input[index] == 92 else { output.append(input[index]); index += 1; continue }
            index += 1
            guard index < input.count else { throw CocoaError(.fileReadCorruptFile) }
            if let byte = escapes[input[index]] { output.append(byte); index += 1 }
            else if (48...55).contains(input[index]) {
                var byte = 0, digits = 0
                while index < input.count, digits < 3, (48...55).contains(input[index]) {
                    byte = byte * 8 + Int(input[index] - 48); index += 1; digits += 1
                }
                guard let decoded = UInt8(exactly: byte), decoded != 0 else { throw CocoaError(.fileReadCorruptFile) }
                output.append(decoded)
            } else { throw CocoaError(.fileReadCorruptFile) }
        }
        guard !output.contains(0), let result = String(bytes: output, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }

    nonisolated private static func archivePermissions(in detail: String) -> Int? {
        let mode = Array(detail.prefix(10))
        guard mode.count == 10 else { return nil }
        var bits = 0
        for (position, flag, bit) in [(1, Character("r"), 0o400), (2, Character("w"), 0o200),
            (4, Character("r"), 0o040), (5, Character("w"), 0o020),
            (7, Character("r"), 0o004), (8, Character("w"), 0o002)] where mode[position] == flag { bits |= bit }
        for (position, bit) in [(3, 0o100), (6, 0o010), (9, 0o001)] where [Character("x"), "s", "t"].contains(mode[position]) { bits |= bit }
        return bits
    }

    nonisolated static func tarOutput(_ arguments: [String], maximumBytes: Int = 32 * 1024 * 1024,
                                     maximumRecords: Int = 100_001, maximumRecordBytes: Int = 64 * 1024,
                                     timeout: TimeInterval = 30, archiveInput: FileHandle? = nil) throws -> String {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = arguments
        // A C/POSIX launch environment makes bsdtar escape Unicode names as
        // octal bytes. Listing and extraction must refer to the same member.
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "en_US.UTF-8"
        process.environment = environment
        if let archiveInput {
            try archiveInput.seek(toOffset: 0)
            process.standardInput = archiveInput
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let handle = pipe.fileHandleForReading
        let descriptor = handle.fileDescriptor
        let originalFlags = fcntl(descriptor, F_GETFL)
        guard originalFlags >= 0, fcntl(descriptor, F_SETFL, originalFlags | O_NONBLOCK) == 0 else {
            throw POSIXError(.EIO)
        }
        try AppInstanceLifetime.runOwnedProcess(process)
        try? pipe.fileHandleForWriting.close()
        defer {
            if process.isRunning {
                // Do not let a blocked decompressor survive a failed or timed-out listing.
                kill(process.processIdentifier, SIGKILL)
            }
            process.waitUntilExit()
            try? handle.close()
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var data = Data()
        var records = 0
        var recordBytes = 0
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw NSError(domain: "ElephantoRestore", code: 20,
                    userInfo: [NSLocalizedDescriptionKey: "Archive listing took too long. No files were restored."])
            }
            let count = read(descriptor, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                guard errno == EAGAIN || errno == EWOULDBLOCK else { throw POSIXError(.EIO) }
                Thread.sleep(forTimeInterval: 0.005)
                continue
            }
            guard count <= maximumBytes - data.count else {
                throw NSError(domain: "ElephantoRestore", code: 21,
                    userInfo: [NSLocalizedDescriptionKey: "Archive listing exceeds the safe size limit."])
            }
            for byte in buffer.prefix(count) {
                if byte == 10 {
                    records += 1
                    recordBytes = 0
                } else { recordBytes += 1 }
                guard records <= maximumRecords, recordBytes <= maximumRecordBytes else {
                    throw NSError(domain: "ElephantoRestore", code: 22,
                        userInfo: [NSLocalizedDescriptionKey: "Archive listing contains too many or oversized entries."])
                }
            }
            data.append(contentsOf: buffer.prefix(count))
        }
        guard records + (recordBytes > 0 ? 1 : 0) <= maximumRecords else {
            throw NSError(domain: "ElephantoRestore", code: 22,
                userInfo: [NSLocalizedDescriptionKey: "Archive listing contains too many entries."])
        }
        while process.isRunning {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw NSError(domain: "ElephantoRestore", code: 20,
                    userInfo: [NSLocalizedDescriptionKey: "Archive listing took too long. No files were restored."])
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "ElephantoRestore", code: 12,
                          userInfo: [NSLocalizedDescriptionKey: "The archive could not be read."])
        }
        return String(decoding: data, as: UTF8.self)
    }

    nonisolated static func copy(files: [RestoreEntry], directories: [RestoreEntry] = [], from point: RestorePoint,
                                 into parent: URL, expectedParentIdentity: BackupFolderIdentity? = nil,
                                 expectedArchive: RestoreArchiveRevision? = nil,
                                 streamingFolders: [String] = [], excludedPaths: Set<String> = [],
                                 copiedFileCount: ((Int) -> Void)? = nil,
                                 copiedDirectoryCount: ((Int) -> Void)? = nil,
                                 failedOutputTrash: (URL) throws -> Void = CacheTrashService.move) throws -> URL {
        func validateParent() throws {
            if let expectedParentIdentity, BackupFolderIdentity.read(parent.path) != expectedParentIdentity {
                throw NSError(domain: "ElephantoRestore", code: 25,
                    userInfo: [NSLocalizedDescriptionKey: "The chosen restore folder is unavailable or has changed. Choose it again."])
            }
            if point.kind == .current {
                // Apply the same boundary to files and folders, including a
                // missing child whose existing ancestor resolves through an alias.
                let source = BackupSafety.canonicalPath(point.url.path)
                let target = BackupSafety.canonicalPath(parent.path)
                let sourcePrefix = source.hasSuffix("/") ? source : source + "/"
                guard target != source, !target.hasPrefix(sourcePrefix) else {
                    throw NSError(domain: "ElephantoRestore", code: 27,
                        userInfo: [NSLocalizedDescriptionKey: "Choose a restore folder outside the source backup."])
                }
            }
        }
        try validateParent()
        let fm = FileManager.default
        if !streamingFolders.isEmpty {
            guard point.kind == .current else { throw CocoaError(.fileWriteInvalidFileName) }
        }
        let archiveRevision = point.kind == .archive
            ? try expectedArchive ?? RestoreArchiveRevision(at: point.url) : nil
        let input = try archiveRevision?.openReader(at: point.url)
        defer { try? input?.close() }
        func validateArchiveSource() throws {
            if let archiveRevision, let input { try archiveRevision.validate(input) }
        }
        let decrypted: FileHandle?
        do {
            decrypted = try input.flatMap { try ArchiveCrypto.readableArchive(point.url,
                namespace: point.archiveKeyNamespace, input: $0) }
        } catch {
            try validateArchiveSource()
            throw error
        }
        defer { try? decrypted?.close() }
        let readable = decrypted ?? input
        try validateArchiveSource()
        if expectedParentIdentity == nil {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        try validateParent()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        let base = "Elephanto Restore " + formatter.string(from: Date())
        var output = parent.appendingPathComponent(base, isDirectory: true)
        if fm.fileExists(atPath: output.path) {
            output = parent.appendingPathComponent(base + " " + UUID().uuidString.prefix(8),
                                                    isDirectory: true)
        }
        try fm.createDirectory(at: output, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let outputIdentity = BackupFolderIdentity.read(output.path)
        do {
            var copiedCount = 0, copiedDirectories = 0
            func included(_ path: String) -> Bool {
                var ancestor = path
                while true {
                    if streamingFolders.contains(ancestor) { return true }
                    if excludedPaths.contains(ancestor) { return false }
                    if ancestor.isEmpty { return false }
                    ancestor = Self.parentPath(ancestor)
                }
            }
            func copyLive(_ url: URL, relative: String) throws {
                try Task.checkCancellation(); try validateParent()
                guard safeRelativePath(relative) else { throw CocoaError(.fileReadInvalidFileName) }
                let root = point.url.resolvingSymlinksInPath().path
                let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
                guard info.isSymbolicLink != true, url.resolvingSymlinksInPath().path.hasPrefix(root + "/") else { throw CocoaError(.fileReadNoPermission) }
                let destination = output.appendingPathComponent(relative)
                if info.isDirectory == true {
                    if !fm.fileExists(atPath: destination.path) {
                        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                        copiedDirectories += 1
                    }
                } else if info.isRegularFile == true, !fm.fileExists(atPath: destination.path) {
                    try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.copyItem(at: url, to: destination); copiedCount += 1
                }
            }
            let streamingSet = Set(streamingFolders)
            let streamingRoots = streamingFolders.filter { path in
                guard !path.isEmpty else { return true }
                var ancestor = Self.parentPath(path)
                while true {
                    if streamingSet.contains(ancestor) { return false }
                    if ancestor.isEmpty { return true }
                    ancestor = Self.parentPath(ancestor)
                }
            }
            for selected in streamingRoots.sorted() {
                guard selected.isEmpty || safeRelativePath(selected) else { throw CocoaError(.fileReadInvalidFileName) }
                let canonicalRoot = point.url.resolvingSymlinksInPath()
                let source = selected.isEmpty ? canonicalRoot : canonicalRoot.appendingPathComponent(selected)
                let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let root = point.url.resolvingSymlinksInPath().path
                guard values.isDirectory == true, values.isSymbolicLink != true,
                      selected.isEmpty || source.resolvingSymlinksInPath().path.hasPrefix(root + "/") else { throw CocoaError(.fileReadNoPermission) }
                if !selected.isEmpty, included(selected) { try copyLive(source, relative: selected) }
                var failure: Error?
                guard let iterator = fm.enumerator(at: source, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [], errorHandler: { _, error in failure = error; return false }) else { throw CocoaError(.fileReadUnknown) }
                for case let url as URL in iterator {
                    try Task.checkCancellation()
                    let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                    if info.isSymbolicLink == true { continue }
                    let canonicalURL = url.resolvingSymlinksInPath()
                    guard canonicalURL.path.hasPrefix(root + "/") else { throw CocoaError(.fileReadNoPermission) }
                    let relative = String(canonicalURL.path.dropFirst(root.count + 1))
                    if included(relative) { try copyLive(canonicalURL, relative: relative) }
                    else if info.isDirectory == true, !streamingFolders.contains(where: { $0.hasPrefix(relative + "/") }) { iterator.skipDescendants() }
                }
                if let failure { throw failure }
            }
            for directory in directories where streamingFolders.isEmpty {
                try validateParent()
                guard safeRelativePath(directory.path) else {
                    throw NSError(domain: "ElephantoRestore", code: 18,
                                  userInfo: [NSLocalizedDescriptionKey: "A selected folder has an unsafe path."])
                }
                try fm.createDirectory(at: output.appendingPathComponent(directory.path),
                                       withIntermediateDirectories: true)
            }
            for file in files {
                if !streamingFolders.isEmpty, included(file.path) { continue }
                if !streamingFolders.isEmpty, excludedPaths.contains(file.path) { continue }
                try validateParent()
                guard safeRelativePath(file.path) else {
                    throw NSError(domain: "ElephantoRestore", code: 19,
                                  userInfo: [NSLocalizedDescriptionKey: "A selected file has an unsafe path."])
                }
                let destination = output.appendingPathComponent(file.path)
                try fm.createDirectory(at: destination.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                switch point.kind {
                case .current:
                    let source = point.url.appendingPathComponent(file.path).standardizedFileURL
                    let resolved = source.resolvingSymlinksInPath()
                    let root = point.url.resolvingSymlinksInPath()
                    let rootPath = root.path.hasSuffix("/")
                        ? String(root.path.dropLast()) : root.path
                    guard resolved.path.hasPrefix(rootPath + "/"),
                          (try source.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
                        throw NSError(domain: "ElephantoRestore", code: 13,
                                      userInfo: [NSLocalizedDescriptionKey: "A selected file is no longer safe to copy."])
                    }
                    try fm.copyItem(at: source, to: destination)
                case .archive:
                    try validateArchiveSource()
                    guard let readable else { throw RestoreArchiveReadError.revisionChanged }
                    guard let raw = file.rawArchivePath else { continue }
                    guard !fm.fileExists(atPath: destination.path),
                          fm.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]),
                          let handle = try? FileHandle(forWritingTo: destination) else {
                        throw NSError(domain: "ElephantoRestore", code: 14,
                                      userInfo: [NSLocalizedDescriptionKey: "Could not create the restored file."])
                    }
                    defer { try? handle.close() }
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                    process.arguments = ["-xOf", "-", "--", Self.literalArchiveMemberPattern(raw)]
                    var environment = ProcessInfo.processInfo.environment
                    environment["LC_ALL"] = "en_US.UTF-8"
                    process.environment = environment
                    try readable.seek(toOffset: 0)
                    process.standardInput = readable
                    process.standardOutput = handle
                    process.standardError = FileHandle.nullDevice
                    try AppInstanceLifetime.runOwnedProcess(process)
                    process.waitUntilExit()
                    try validateArchiveSource()
                    guard process.terminationStatus == 0 else {
                        throw NSError(domain: "ElephantoRestore", code: 15,
                                      userInfo: [NSLocalizedDescriptionKey: "An archive file could not be extracted."])
                    }
                    guard fchmod(handle.fileDescriptor, mode_t((file.archivePermissions ?? 0o600) & 0o777)) == 0 else {
                        throw POSIXError(.EACCES)
                    }
                    if let expected = file.byteCount,
                       let actual = (try fm.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value,
                       actual != expected {
                        throw NSError(domain: "ElephantoRestore", code: 17,
                                      userInfo: [NSLocalizedDescriptionKey: "A restored file did not match the archive's recorded size."])
                    }
                }
            }
            try validateParent()
            if point.kind == .archive {
                // Delay directory restrictions until every child has been written.
                let canonicalOutput = output.resolvingSymlinksInPath().path
                guard let outputIdentity, BackupFolderIdentity.read(canonicalOutput) == outputIdentity else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                for directory in directories.sorted(by: { $0.depth > $1.depth }) {
                    guard let permissions = directory.archivePermissions else { continue }
                    let url = output.appendingPathComponent(directory.path)
                    guard url.resolvingSymlinksInPath().path.hasPrefix(canonicalOutput + "/") else { throw CocoaError(.fileWriteNoPermission) }
                    let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard descriptor >= 0 else { throw POSIXError(.EACCES) }
                    let changed = fchmod(descriptor, mode_t(permissions & 0o777))
                    close(descriptor)
                    guard changed == 0 else { throw POSIXError(.EACCES) }
                }
            }
            try validateArchiveSource()
            copiedFileCount?(streamingFolders.isEmpty ? files.count : copiedCount + files.filter { !included($0.path) && !excludedPaths.contains($0.path) }.count)
            copiedDirectoryCount?(streamingFolders.isEmpty ? directories.count : copiedDirectories)
            return output
        } catch {
            // Do not clean up through a path that now names a replacement folder.
            if let outputIdentity, BackupFolderIdentity.read(output.path) == outputIdentity {
                // A failed restore can already contain recovered user files.
                // Keep those bytes recoverable; Trash failure leaves them here.
                try? failedOutputTrash(output)
            }
            throw error
        }
    }
}

/// The locked Restore card owns authorization; this button only draws and forwards the action.
struct RestoreUnlockArchiveAction: View {
    let action: () -> Void

    var body: some View {
        KeyboardButton("Unlock Archive", systemImage: "lock.open", action: action)
            .customHoverHighlight()
            .buttonStyle(ElephantoAccentProminentButtonStyle(shinyHoverMarker: "restore-unlock-archive-hover"))
            .elephantoKeyboardFocusable()
    }
}
