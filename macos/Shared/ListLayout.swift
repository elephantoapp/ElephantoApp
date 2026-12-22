import SwiftUI
import AppKit
import Foundation

// Consistent card, row, divider, and control-column layout.

/// Opt-in section disclosure. Foreground controls keep their own actions.
struct ElephantoHeaderDisclosure {
    let label: String
    let value: String
    let help: String
    let action: () -> Void
    var shinyAccessory: Bool = false
}

// The stationary keyboard button already tracks the whole header, including presses.
// Share only that state with the passive pill, never its wide row's compactness.
private struct HeaderHoverRelay: View {
    @Environment(\.elephantoControlHover) private var hover
    @Binding var accessory: ElephantoControlHover

    var body: some View {
        Color.clear.contentShape(Rectangle())
            .onChange(of: hover) { value in
                accessory = .init(hovered: value?.hovered == true, pressed: value?.pressed == true)
            }
            .onDisappear { accessory = .init() }
    }
}

private struct ListHeaderDisclosure: ViewModifier {
    let disclosure: ElephantoHeaderDisclosure
    @State private var accessory = ElephantoControlHover()

    func body(content: Content) -> some View {
        content.environment(\.elephantoControlHover, accessory)
            .elephantoHeaderDisclosure(disclosure, accessory: $accessory)
    }
}

extension View {
    func elephantoHeaderDisclosure(_ disclosure: ElephantoHeaderDisclosure?) -> some View {
        elephantoHeaderDisclosure(disclosure, accessory: nil)
    }

    @ViewBuilder
    func elephantoListHeaderDisclosure(_ disclosure: ElephantoHeaderDisclosure?) -> some View {
        if let disclosure {
            modifier(ListHeaderDisclosure(disclosure: disclosure))
        } else {
            self
        }
    }

    fileprivate func elephantoHeaderDisclosure(_ disclosure: ElephantoHeaderDisclosure?,
                                               accessory: Binding<ElephantoControlHover>?) -> some View {
        background {
            if let disclosure {
                KeyboardButton(action: disclosure.action) {
                    if let accessory {
                        HeaderHoverRelay(accessory: accessory)
                    } else {
                        Color.clear.contentShape(Rectangle())
                    }
                }
                .customHoverHighlight(when: disclosure.shinyAccessory)
                .buttonStyle(.plain).elephantoKeyboardFocusable()
                .keyboardControlLabel(disclosure.label)
                .accessibilityValue(disclosure.value)
                .quickHelp(disclosure.help)
            }
        }
    }
}

/// The sidebar's first page row aligns with the first detail section below Search and the title.
enum ElephantoPageLayout {
    static let sectionSpacing: CGFloat = 12
    static let titleHeight: CGFloat = 38
    static func profileHeight(compact: Bool) -> CGFloat { compact ? 44 : 48 }

}

/// A common text hierarchy for headings, controls, and supporting descriptions.
enum ElephantoTypography {
    static let sectionTitle = Font.system(size: 15, weight: .semibold)
    static let rowTitle = Font.system(size: 13, weight: .medium)
    static let supporting = Font.system(size: 12)
    static let folderPath = Font.system(size: 12)
    static let help = Font.system(size: 11)
    static let value = Font.system(size: 13, weight: .medium)
}

/// Describes the plan's choice for future archives, independently of Keychain
/// availability or the protection of an archive that was already created.
struct ArchiveRefreshProtectionStatus: Equatable {
    let refreshEnabled: Bool
    let protectionEnabled: Bool

    init(refreshEnabled: Bool, keyID: String?) {
        self.refreshEnabled = refreshEnabled
        protectionEnabled = keyID != nil
    }

    init(configuration: BackupConfig?, destinationIsCurrent: Bool = true) {
        self.init(refreshEnabled: destinationIsCurrent && (configuration.map { $0.archivesEnabled } ?? false),
                  keyID: configuration?.archiveSecurityKeyID)
    }

    var symbolName: String? {
        guard refreshEnabled else { return nil }
        return protectionEnabled ? "lock.fill" : "lock.open.fill"
    }

    var accessibilityLabel: String {
        "Archive Protection \(protectionEnabled ? "on" : "off") for future archives"
    }

    var help: String {
        "\(accessibilityLabel). Existing archives keep their original protection."
    }
}

/// A passive indicator adds no keyboard stop to archive controls or status rows.
struct ArchiveRefreshProtectionIcon: View {
    let status: ArchiveRefreshProtectionStatus
    var hoverFeedback = true

    @ViewBuilder private func glyph(_ symbolName: String) -> some View {
        if hoverFeedback {
            Image(systemName: symbolName).elephantoIconHoverFeedback()
        } else {
            Image(systemName: symbolName).elephantoStaticSymbols()
        }
    }

    var body: some View {
        if let symbolName = status.symbolName {
            glyph(symbolName)
                .font(.system(size: 11, weight: .semibold))
                .fixedSize()
                .accessibilityLabel(status.accessibilityLabel)
                .quickHelp(status.help)
        }
    }
}

/// First-use pages share an opaque surface, so wallpaper/material appearance
/// cannot tint onboarding differently from one page or app profile to another.
struct ElephantoOnboardingSurface: ViewModifier {
    var radius: CGFloat = 18
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .elephantoBalancedGlass(tint: .blue, radius: radius, surface: .band)
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(LinearGradient(colors: scheme == .dark
                        ? [Color(red: 0.12, green: 0.135, blue: 0.18),
                           Color(red: 0.10, green: 0.115, blue: 0.155)]
                        : [.white, Color(red: 0.975, green: 0.982, blue: 0.995)],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(scheme == .dark ? Color.white.opacity(0.09)
                        : Color(red: 0.82, green: 0.86, blue: 0.93), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .background(NativeLayoutMarker("onboarding-surface"))
    }
}

/// The existing illustrated first-use card, shared by all empty app pages.
struct ElephantoOnboardingCard<Artwork: View, Action: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    @ViewBuilder var artwork: () -> Artwork
    @ViewBuilder var action: () -> Action
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 20) {
            artwork().frame(width: 170, height: 170).accessibilityHidden(true)
            ElephantoSectionDivider().frame(height: 170)
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: symbol).elephantoIconHoverFeedback().elephantoIconEntrance()
                    .font(.system(size: 21, weight: .regular))
                    .foregroundStyle(tint)
                    .frame(width: 44, height: 44)
                    .elephantoBalancedGlass(tint: tint, radius: 12, surface: .icon)
                    .background(tint.opacity(scheme == .dark ? 0.20 : 0.09),
                        in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                Text(title).font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail).foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)
                    // One- and two-line descriptions share the same action baseline.
                    // Longer copy can still grow naturally rather than truncate.
                    .frame(minHeight: 32, alignment: .topLeading)
                action()
            }
            .frame(minWidth: 280, maxWidth: .infinity, alignment: .leading)
        }
        .padding(24).frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ElephantoOnboardingSurface())
        .background(NativeLayoutMarker("onboarding-card"))
    }
}

struct ElephantoOnboardingArtwork: View {
    let name: String
    var body: some View {
        Image(name).resizable().interpolation(.high).scaledToFit()
            .elephantoIconEntrance().elephantoArtworkHoverFeedback()
            .background(NativeLayoutMarker("onboarding-artwork-" + name))
            .accessibilityHidden(true)
    }
}

extension RemindersContentView {
    var selectedArchiveRefreshProtection: ArchiveRefreshProtectionStatus {
        ArchiveRefreshProtectionStatus(configuration: controller.backupConfiguration(useSavedSchedule: true))
    }
}

/// Shared geometry keeps section headings aligned across custom and grouped cards.
enum ElephantoSectionMetrics {
    static let iconSize: CGFloat = 32
    static let headerHeight: CGFloat = 44
    static let headerVerticalInset: CGFloat = 6
    static let inset: CGFloat = 14
    static let titleFont = ElephantoTypography.sectionTitle
}

/// Shared geometry for the Plan setup and Sync mode choices.
enum ElephantoChoiceMetrics {
    static let spacing: CGFloat = 8
    static let createExtraInset: CGFloat = 5
    static let modifyWidth: CGFloat = 162
    static let createWidth = modifyWidth + 2 * createExtraInset
    static let width = createWidth + modifyWidth + spacing
    static let syncModeWidth: CGFloat = 365
    static let height: CGFloat = 32
    static let cornerRadius: CGFloat = 10
    static let textSize: CGFloat = 12
    static let horizontalPadding: CGFloat = 4
}

/// The icon moves inside a fixed layout slot; selection never changes control geometry.
enum ElephantoModeMotion {
    struct Frame: Equatable {
        let scale: CGFloat
        let opacity: Double
        let rotation: Double
    }

    static func frame(for mode: BackupSyncMode, elapsed: TimeInterval) -> Frame {
        let phase = max(0, elapsed)
        switch mode {
        case .live:
            let pulse = (1 - cos(phase * .pi * 2 / 1.6)) / 2
            return Frame(scale: CGFloat(1 + 0.12 * pulse), opacity: 1 - 0.45 * pulse, rotation: 0)
        case .archiveOnly:
            let pulse = (1 - cos(phase * .pi * 2 / 2.4)) / 2
            return Frame(scale: CGFloat(1 + 0.06 * pulse), opacity: 1 - 0.15 * pulse, rotation: 0)
        case .snapshot:
            // A quick clock tick, followed by a pause, distinguishes Snapshot
            // from Live's continuous pulse.
            let tick = phase.truncatingRemainder(dividingBy: 2.4)
            let rotation: Double
            switch tick {
            case ..<0.25: rotation = 0
            case ..<0.45: rotation = 24 * smoothStep((tick - 0.25) / 0.20)
            case ..<0.90: rotation = 24
            case ..<1.15: rotation = 24 * (1 - smoothStep((tick - 0.90) / 0.25))
            default: rotation = 0
            }
            return Frame(scale: 1, opacity: 1, rotation: rotation)
        }
    }

    private static func smoothStep(_ value: Double) -> Double {
        let clamped = min(max(value, 0), 1)
        return clamped * clamped * (3 - 2 * clamped)
    }
}

/// Shared motion for the native selector, Schedule value, and History mode icon.
struct ElephantoModeMotionIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.elephantoMotionOverride) private var motionOverride
    @State private var startedAt = Date()
    @State private var playing = false
    let mode: BackupSyncMode
    var repeats = false
    var phaseOverride: TimeInterval? = nil

    private var animates: Bool {
        !reduceMotion && scenePhase == .active &&
            (motionOverride ?? (ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil))
    }

    var body: some View {
        Group {
            if let phaseOverride {
                artwork(at: repeats && !animates ? 0 : phaseOverride)
            } else if animates && playing {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
                    artwork(at: timeline.date.timeIntervalSince(startedAt))
                }
            } else {
                artwork(at: 0)
            }
        }
        .accessibilityHidden(true)
        .task(id: mode.rawValue + (animates ? "#motion" : "#still") + (repeats ? "#loop" : "#once")) {
            playing = false
            guard animates, phaseOverride == nil else { return }
            startedAt = Date(); playing = true
            if repeats { return }
            do { try await Task.sleep(for: .milliseconds(1600)) }
            catch { return }
            guard !Task.isCancelled else { return }
            playing = false
        }
    }

    private func artwork(at elapsed: TimeInterval) -> some View {
        let frame = ElephantoModeMotion.frame(for: mode, elapsed: elapsed)
        let flash = (1 - cos(elapsed * .pi * 2 / 2.4)) / 2
        return Image(systemName: mode.icon)
            .elephantoIconHoverFeedback()
            .scaleEffect(repeats && mode == .snapshot ? 1 + 0.07 * flash : frame.scale)
            .opacity(repeats && mode == .snapshot ? 1 - 0.25 * flash : frame.opacity)
            .rotationEffect(.degrees(repeats && mode == .snapshot ? 0 : frame.rotation))
    }
}

/// The supplied vector mark keeps its original leaf colors and transparent edge.
struct ElephantoInfoIcon: View {
    var size: CGFloat = 18
    var body: some View {
        Image("LeafInfo").renderingMode(.original).resizable().interpolation(.high)
            .scaledToFit().frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Conditional status rows retain their existing non-information symbols.
struct ElephantoInformationSymbol: View {
    let systemName: String
    @ViewBuilder var body: some View {
        if systemName == "info.circle" || systemName == "info.circle.fill" { ElephantoInfoIcon() }
        else { Image(systemName: systemName) }
    }
}

/// Consistent advice text and information-mark spacing wherever a page shows a tip.
struct ElephantoTip: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            ElephantoRecommendationBulb()
            Text(text)
                .font(ElephantoTypography.help)
                .foregroundStyle(ElephantoSecondaryText())
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Compact contextual guidance with the same pointer and keyboard routes as app menus.
struct ElephantoInfoHelp: View {
    let text: String
    let label: String

    var body: some View {
        // Let the native popover keep its shared translucent material.
        KeyboardMenu(customLabel: true, popoverWidth: 300) {
            Text(text).font(ElephantoTypography.help)
                .foregroundStyle(ElephantoSecondaryText())
                .fixedSize(horizontal: false, vertical: true)
        } label: {
            ElephantoInfoIcon(size: 16).frame(width: 24, height: 24)
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .elephantoKeyboardFocusable()
        .keyboardControlLabel(label)
        .quickHelp(text)
    }
}

/// A single softly glowing recommendation mark for plan and cleanup advice.
struct ElephantoRecommendationBulb: View {
    private var motion = ElephantoMotion()
    @State private var glowing = false

    var body: some View {
        ElephantoInfoIcon()
            .scaleEffect(motion.enabled && glowing ? 1.08 : 0.98)
            .shadow(color: .green.opacity(motion.enabled && glowing ? 0.32 : 0.06),
                    radius: motion.enabled && glowing ? 3 : 1)
        .accessibilityHidden(true)
        .task(id: motion.enabled) {
            glowing = false
            guard motion.enabled else { return }
            withAnimation(.easeInOut(duration: 0.45)) { glowing = true }
            do { try await Task.sleep(for: .milliseconds(450)) }
            catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.45)) { glowing = false }
        }
    }
}

/// One tile surface for passive section and row glyphs throughout the app.
/// Geometry varies by hierarchy; normal, subdued and solid states keep their meaning.
private struct ElephantoIconTileStyle: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let tint: Color
    let size: CGFloat
    let solid: Bool
    let subdued: Bool
    func body(content: Content) -> some View {
        content
            .foregroundStyle(solid ? Color.white : tint)
            .frame(width: size, height: size)
            .elephantoBalancedGlass(tint: tint, radius: size / 4, surface: solid || subdued ? .badge : .icon)
            .background(tint.opacity(solid ? 1 : (scheme == .dark ? 0.22 : 0.10) * (subdued ? 0.5 : 1)),
                in: RoundedRectangle(cornerRadius: size / 4, style: .continuous))
    }
}

extension View {
    func elephantoIconTile(tint: Color, size: CGFloat, solid: Bool = false, subdued: Bool = false) -> some View {
        modifier(ElephantoIconTileStyle(tint: tint, size: size, solid: solid, subdued: subdued))
    }
}

private struct ElephantoSectionIconStyle: ViewModifier {
    let tint: Color
    let solid: Bool

    func body(content: Content) -> some View {
        content
            .modifier(ElephantoSectionGlyphFeedback())
            .elephantoIconEntrance()
            .font(.system(size: 15, weight: .semibold))
            .elephantoIconTile(tint: tint, size: ElephantoSectionMetrics.iconSize, solid: solid)
            .accessibilityHidden(true)
    }
}

extension View {
    func elephantoSectionIcon(tint: Color, solid: Bool = false) -> some View {
        modifier(ElephantoSectionIconStyle(tint: tint, solid: solid))
    }
}

extension RemindersContentView {
    /// One first-plan affordance across empty pages; Explorer keeps its own Start action.
    func firstElephantoCreationAction(confirmUnsavedChanges: Bool = false) -> some View {
        KeyboardButton { beginNewElephantoPlan(confirmUnsavedChanges: confirmUnsavedChanges) } label: {
            Label("Create your first Elephanto", systemImage: "folder.badge.plus")
                .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 8)
        }
        .buttonStyle(DashboardDetailButtonStyle(tint: blue, prominent: true, height: 40))
        .elephantoKeyboardFocusable()
        .keyboardControlLabel("Create your first Elephanto")
        .quickHelp("Create a new Elephanto Plan.")
        .disabled(controller.isWorking)
        .background(NativeLayoutMarker("first-elephanto-create-action"))
    }

    /// Shared first-use card. Decorative artwork never competes with accessible instructions.
    func emptyStateCard(illustration: String, symbol: String,
                        message: String, detail: String) -> some View {
        ElephantoOnboardingCard(symbol: symbol, tint: selection.color,
            title: message, detail: detail) {
            ElephantoOnboardingArtwork(name: illustration)
        } action: {
            firstElephantoCreationAction()
        }
    }

    func beginNewElephantoPlan(confirmUnsavedChanges: Bool = false, playsControlSound: Bool = true) {
        if playsControlSound { playControlSound() }
        if confirmUnsavedChanges {
            guard controller.requestNewPlanDraft() else { return }
        } else { controller.beginNewPlanDraft() }
        hasBegunNewPlan = true
        selection = .elephantoPlan
    }

    // MARK: Reusable list layout

    /// Standard bordered section used for Folders, Schedule, Preferences, and History.
    func listGroup<Content: View>(
        title: String,
        systemImage: String,
        color: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        listGroup(title: title, color: color, icon: {
            ElephantoInformationSymbol(systemName: systemImage)
                .font(.callout.weight(.semibold))
        }) {
            content()
        }
    }

    func listGroup<HeaderAccessory: View, Content: View>(
        title: String,
        systemImage: String,
        color: Color,
        accessoryBesideTitle: Bool = false,
        headerDisclosure: ElephantoHeaderDisclosure? = nil,
        @ViewBuilder headerAccessory: () -> HeaderAccessory,
        @ViewBuilder content: () -> Content
    ) -> some View {
        listGroup(title: title, color: color, icon: {
            ElephantoInformationSymbol(systemName: systemImage)
                .font(.callout.weight(.semibold))
        }, accessoryBesideTitle: accessoryBesideTitle, headerDisclosure: headerDisclosure,
           headerAccessory: headerAccessory, content: content)
    }

    func listGroup<Icon: View, Content: View>(
        title: String,
        color: Color,
        @ViewBuilder icon: () -> Icon,
        @ViewBuilder content: () -> Content
    ) -> some View {
        listGroup(title: title, color: color, icon: icon,
                  headerAccessory: { EmptyView() }, content: content)
    }

    func listGroup<Icon: View, HeaderAccessory: View, Content: View>(
        title: String,
        color: Color,
        @ViewBuilder icon: () -> Icon,
        accessoryBesideTitle: Bool = false,
        headerDisclosure: ElephantoHeaderDisclosure? = nil,
        @ViewBuilder headerAccessory: () -> HeaderAccessory,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                icon().elephantoSectionIcon(tint: color)
                    .allowsHitTesting(headerDisclosure == nil)

                Text(title)
                    .font(ElephantoSectionMetrics.titleFont)
                    .background(NativeLayoutMarker("section-title-\(title)"))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                    .allowsHitTesting(headerDisclosure == nil)
                if !accessoryBesideTitle { Spacer() }
                if headerDisclosure != nil {
                    headerAccessory().elephantoRowAdornment()
                } else {
                    headerAccessory()
                }
                if accessoryBesideTitle { Spacer() }
            }
            .padding(.horizontal, ElephantoSectionMetrics.inset)
            .frame(minHeight: ElephantoSectionMetrics.headerHeight)
            .elephantoListHeaderDisclosure(headerDisclosure)
            .elephantoSectionHeaderBackground(tint: color)

            ElephantoSectionDivider()
            content()
        }
        .controlSize(ElephantoControlMetrics.standardControlSize)
        .remindersPanel(fill: panelColor, border: borderColor)
    }

    func booleanToggle(label: String, selection: Binding<Bool>) -> some View {
        KeyboardToggle("", isOn: Binding(
            get: { selection.wrappedValue },
            set: { value in
                selection.wrappedValue = value
                controlChanged()
            }
        ))
        .labelsHidden()
        .toggleStyle(ElephantoLabeledSwitchStyle(accessibilityLabel: label))
    }

    var listDivider: some View {
        ElephantoSectionDivider().padding(.leading, 0)
    }

}

/// A compact elephant face and tusks for Elephanto's source and destination sections.
struct TusksIcon: View {
    var width: CGFloat = 34
    var height: CGFloat = 28
    var body: some View {
        Image("TusksIcon")
            .resizable()
            .interpolation(.high)
            .renderingMode(.original)
            .scaledToFit()
            .frame(width: width, height: height)
            .accessibilityHidden(true)
    }
}
