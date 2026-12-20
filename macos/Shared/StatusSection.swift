import SwiftUI
import AppKit
import Foundation

// Shared status section used by Elephanto Plan, Schedule, History, and Restore.

struct ArchivalStatusNotice: View {
    let status: ArchivalStatusPresentation
    var body: some View {
        if status.needsNotice {
            VStack(alignment: .leading, spacing: 4) {
                Label(status.title, systemImage: status.phase == .failed ? "exclamationmark.triangle" : status.phase == .running ? "arrow.clockwise" : "pause.circle")
                    .font(.system(size: 12, weight: .semibold))
                Text(status.detail).font(.system(size: 11)).foregroundStyle(ElephantoSecondaryText()).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(status.phase == .failed ? Color.red : .orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background {
                if status.phase == .failed {
                    Color.clear.elephantoInlineNoticeSurface(.failure, radius: 8)
                } else if status.phase == .running {
                    RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.06))
                } else {
                    Color.clear.elephantoInlineNoticeSurface(.caution, radius: 8)
                }
            }
            .accessibilityElement(children: .combine).accessibilityIdentifier("archival-status-notice")
        }
    }
}

struct SourceAccessNoticeAction: Identifiable {
    let id: String
    let title: String
    let icon: String
    var keyboardLabel: String? = nil
    var help: String = ""
    var enabled = true
    var isChecking = false
    var isRetry = false
    let perform: () -> Void
}

struct SourceAccessFolderRow: View {
    let path: String
    var label: String? = "Saved Source"
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder").foregroundStyle(ElephantoReadableTint(.blue)).accessibilityHidden(true)
            if let label {
                Text(label + ":").font(.system(size: 12, weight: .semibold)).fixedSize()
            }
            FolderPathBreadcrumbLabel(path: path, title: label ?? "Source", tint: .blue)
                .font(.system(size: 11))
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).quickHelp(path)
        .accessibilityElement(children: .ignore).accessibilityLabel((label ?? "Source") + ": " + path)
    }
}

/// One warning surface and icon column for Source recovery on every route.
struct SourceAccessWarningSurface<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let embedded: Bool
    let content: Content

    init(embedded: Bool = false, @ViewBuilder content: () -> Content) {
        self.embedded = embedded
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: "lock.fill")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(ElephantoReadableTint(.orange))
                .frame(width: 34, height: 34)
                .background(Color.orange.opacity(colorScheme == .dark ? 0.18 : 0.12),
                    in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            content.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background {
            if embedded {
                // The containing status panel owns its outer clip and border.
                ElephantoInlineNoticeSeverity.caution.fill(for: colorScheme, solid: reduceTransparency || contrast == .increased)
                    .elephantoBalancedGlass(tint: .orange, surface: .band)
            } else {
                Color.clear.elephantoInlineNoticeSurface(.caution, radius: 12)
            }
        }
    }
}

/// Source-specific notice: the path and cause each have one owner. Full worker
/// diagnostics remain available through details without repeating them in the card.
struct SourceAccessRecoveryNotice: View {
    let path: String
    let diagnostic: String
    var hasUnsavedSource = false
    var feedback: BackupController.FolderCheckFeedback? = nil
    var embeddedInStatusPanel = false
    let actions: [SourceAccessNoticeAction]
    var body: some View {
        SourceAccessWarningSurface(embedded: embeddedInStatusPanel) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Text("Source access required").font(ElephantoTypography.rowTitle)
                    ElephantoInfoHelp(text: diagnostic + (feedback.map { "\n\n" + $0.message } ?? ""), label: "Source access details")
                }
                Text("Elephanto can’t read this Source. Allow access in macOS Settings, then retry.")
                    .font(ElephantoTypography.supporting).foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)
                SourceAccessFolderRow(path: path)
                if hasUnsavedSource {
                    Text("Your edited Source hasn’t been saved.").font(.system(size: 11))
                        .foregroundStyle(ElephantoSecondaryText()).fixedSize(horizontal: false, vertical: true)
                }
                SourceAccessActionLayout {
                    ForEach(actions) { action in
                        KeyboardButton(action: action.perform) {
                            HStack(spacing: 5) {
                                if action.isChecking { UpdateActivityIndicator().frame(width: 12, height: 12) }
                                else { Image(systemName: action.icon) }
                                Text(action.title).lineLimit(1)
                            }.fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(ElephantoUtilityButtonStyle(tint: .blue, controlHeight: 28))
                        .elephantoRetryControlGlass(when: action.isRetry && !action.isChecking, radius: 7)
                        .fixedSize(horizontal: true, vertical: false).disabled(!action.enabled)
                        .elephantoKeyboardFocusable().keyboardControlLabel(action.keyboardLabel ?? action.title)
                        .quickHelp(action.help)
                    }
                }
                if let feedback {
                    Text(feedback.message == "Access still blocked · Source folder. Allow access in macOS Settings, then retry."
                        ? "Source access is still blocked." : feedback.message)
                        .font(.system(size: 11)).foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityIdentifier("SourceAccessRecoveryNotice")
    }
}

/// Wrap intrinsic action sizes without stretching them across the warning.
struct SourceAccessActionLayout: Layout {
    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var result: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += height + 7; height = 0 }
            result.append(.init(origin: .init(x: x, y: y), size: size))
            x += size.width + 8; height = max(height, size.height)
        }
        return result
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rects = frames(width: proposal.width ?? .greatestFiniteMagnitude, subviews: subviews)
        return .init(width: proposal.width ?? (rects.map(\.maxX).max() ?? 0), height: rects.map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rects = frames(width: bounds.width, subviews: subviews)
        for index in rects.indices {
            subviews[index].place(at: .init(x: bounds.minX + rects[index].minX, y: bounds.minY + rects[index].minY),
                proposal: .init(rects[index].size))
        }
    }
}

struct BackupFailureNotice: View {
    let reason: BackupFailureReason
    var displayedDestinationPath: String? = nil
    var includesAttentionLabel = false
    @Environment(\.colorScheme) private var colorScheme

    private var heading: Text {
        guard includesAttentionLabel else { return Text(reason.title) }
        let severity = Text("Needs attention").fontWeight(.medium)
            .foregroundColor(ElephantoSecondaryText.color(for: colorScheme))
        return Text("\(severity) · \(reason.title)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: includesAttentionLabel ? "exclamationmark.triangle.fill" : reason.icon)
                    .elephantoIconHoverFeedback()
                    .foregroundStyle(ElephantoInlineNoticeSeverity.failure.ink(for: colorScheme))
                    .accessibilityHidden(true)
                heading
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            Text(reason.kind == .backgroundService
                ? (reason.detail + " " + reason.recovery).split(whereSeparator: \.isNewline).joined(separator: " ")
                : reason.detail).font(ElephantoTypography.supporting)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            if let path = reason.path, path != displayedDestinationPath {
                HStack(spacing: 6) {
                    Text("Folder:").fixedSize()
                    FolderPathBreadcrumbLabel(path: path, tint: .orange)
                }.font(ElephantoTypography.supporting).foregroundStyle(ElephantoSecondaryText())
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            if reason.kind != .backgroundService {
                Text(reason.recovery).font(ElephantoTypography.supporting)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        // Accept the card's proposed width even for long diagnostic paths.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .elephantoInlineNoticeSurface(.failure, radius: 10)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("backupFailureReason")
    }
}

extension BackupRecoveryAction {
    var usesRetryGlass: Bool { self == .retryAccess || self == .retryBackup || self == .retryArchive }

    var hoverHelp: String {
        switch self {
        case .checkFolders: return "Check whether the saved source and destination folders are available again."
        case .modifyPlan: return "Open Elephanto Plan to choose or update the saved folders."
        case .retryBackup: return "Retry syncing this destination using the saved plan settings."
        case .retryArchive: return "Create a safety archive of this destination, then refresh it from the source."
        case .cancelArchiveRetry: return "Cancel the pending archive retry for this destination. Future scheduled archives continue."
        case .accessSettings: return "Open macOS privacy settings to allow access to protected folders."
        case .retryAccess: return "Check folder access again after changing macOS permissions."
        case .archiveSecurity: return "Open Preferences → Elephanto Secure to review archive protection settings."
        case .serviceSettings: return "Open macOS Login Items settings to allow Elephanto to run in the background."
        case .checkService: return "Check whether the background scheduling service is running."
        case .checkControls: return "Re-read this saved plan’s schedule controls without starting a backup."
        case .openLogs: return "Open the logs for this destination to review progress and errors."
        case .resume: return "Resume automatic runs for this paused Elephanto Plan."
        case .activate: return "Activate this stopped Elephanto Plan to allow automatic runs again."
        }
    }
}

/// Retention uses the normal confirmed archival path; viewing a warning never prunes.
struct ArchiveRetentionRunButton: View {
    let isWorking: Bool
    let run: () -> Void

    var body: some View {
        KeyboardButton("Run archive now", systemImage: "archivebox", action: run)
            .buttonStyle(ElephantoSecondaryButtonStyle())
            .elephantoKeyboardFocusable()
            .keyboardControlLabel("Run archive now to apply retention")
            .quickHelp("Create a new safety archive, then apply the saved retention limit. Existing copies are kept if archival fails; unverified older copies remain protected.")
            .disabled(isWorking)
    }
}

/// The same recovery actions are used beside current statuses and their details.
/// Historical failures remain records; their action opens the relevant logs.
struct BackupRecoveryControls: View {
    @Environment(\.colorScheme) private var scheme
    let actions: [BackupRecoveryAction]
    let isWorking: Bool
    var folderCheck: BackupController.FolderCheckFeedback? = nil
    var destinationLabel: String? = nil
    var identifierPrefix: String = "recovery-"
    let perform: (BackupRecoveryAction) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
        BackupRecoveryActionLayout {
            ForEach(actions, id: \.rawValue) { action in
                KeyboardButton { perform(action) } label: {
                    HStack(spacing: 4) {
                        if (action == .checkFolders || action == .retryAccess) && folderCheck?.isChecking == true {
                            UpdateActivityIndicator().frame(width: 13, height: 13).accessibilityHidden(true)
                        } else { Image(systemName: action.icon) }
                        Text((action == .checkFolders || action == .retryAccess) && folderCheck?.isChecking == true ? (folderCheck?.message ?? "Checking folders…") : action.title)
                    }
                    .font(.system(size: 11))
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(BackupRecoveryButtonStyle(usesRetryGlass: action.usesRetryGlass))
                .foregroundStyle((action == .checkFolders || action == .retryAccess) && folderCheck?.isChecking == true ? Color.primary : isWorking && action != .openLogs && action != .accessSettings && action != .serviceSettings ? Color.secondary : scheme == .dark ? Color(red: 0.88, green: 0.93, blue: 1) : Color(red: 0.13, green: 0.31, blue: 0.57))
                .elephantoKeyboardFocusable()
                .controlSize(.small)
                .disabled((isWorking && action != .openLogs && action != .accessSettings && action != .serviceSettings)
                    || ((action == .checkFolders || action == .retryAccess) && folderCheck?.isChecking == true))
                .keyboardControlLabel(((action == .checkFolders || action == .retryAccess) && folderCheck?.isChecking == true ? (folderCheck?.message ?? "Checking folders…") : action.title) + (destinationLabel.map { " for " + $0 } ?? ""))
                .accessibilityIdentifier(identifierPrefix + action.rawValue)
                .quickHelp(action.hoverHelp)
            }
        }
        if let folderCheck, !folderCheck.isChecking, actions.contains(folderCheck.action) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: folderCheck.hasUnavailableFolders ? "exclamationmark.circle" : folderCheck.action == .retryAccess ? "clock" : "checkmark.circle")
                    .accessibilityHidden(true)
                Text(folderCheck.message).fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption)
            .foregroundStyle(folderCheck.hasUnavailableFolders ? ElephantoInlineNoticeSeverity.caution.ink(for: scheme)
                : folderCheck.action == .retryAccess ? ElephantoSecondaryText.color(for: scheme) : .green)
            .background {
                if folderCheck.hasUnavailableFolders {
                    Color.clear.elephantoInlineNoticeSurface(.caution, radius: 4, horizontalPaintOutset: 2)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(folderCheck.message)
            .accessibilityIdentifier("folder-check-feedback")
        }
        }
    }
}

/// Preserve the busy label's contrast while the button remains disabled for
/// mouse, keyboard and accessibility activation. Other unavailable actions use
/// the explicit secondary foreground supplied by their recovery state.
private struct BackupRecoveryButtonStyle: ButtonStyle {
    let usesRetryGlass: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    private func surface(pressed: Bool) -> Color {
        if scheme == .dark {
            return pressed ? Color(red: 0.17, green: 0.20, blue: 0.26)
                : hovered && enabled ? Color(red: 0.25, green: 0.29, blue: 0.36)
                : Color(red: 0.20, green: 0.23, blue: 0.29)
        }
        return pressed ? Color(red: 0.88, green: 0.93, blue: 1)
            : hovered && enabled ? Color(red: 0.93, green: 0.96, blue: 1) : .white
    }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if !usesRetryGlass { ElephantoBalancedGlass(tint: .accentColor, radius: 6, surface: .row, drawsOutline: false) }
            }
            .background(surface(pressed: configuration.isPressed), in: RoundedRectangle(cornerRadius: 6))
            .elephantoRetryControlGlass(when: usesRetryGlass)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(
                scheme == .dark ? Color.white.opacity(0.14) : Color(red: 0.75, green: 0.82, blue: 0.92), lineWidth: 0.75)
                .allowsHitTesting(false))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .onHover { hovered = $0 && enabled }
    }
}

/// Measure complete button labels before wrapping; adaptive grid cells can truncate them.
struct BackupRecoveryActionLayout: Layout {
    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var result: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + 6
                rowHeight = 0
            }
            result.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + 6
            rowHeight = max(rowHeight, size.height)
        }
        return result
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .greatestFiniteMagnitude
        let rects = frames(width: width, subviews: subviews)
        return CGSize(width: proposal.width ?? (rects.map(\.maxX).max() ?? 0),
                      height: rects.map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let measured = frames(width: bounds.width, subviews: subviews)
        var start = 0
        while start < measured.count {
            var end = start + 1
            while end < measured.count && measured[end].minY == measured[start].minY { end += 1 }
            let extra = max(0, bounds.width - measured[end - 1].maxX) / CGFloat(end - start)
            var x = bounds.minX
            for index in start..<end {
                let size = CGSize(width: measured[index].width + extra, height: measured[index].height)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + measured[index].minY),
                                      proposal: ProposedViewSize(size))
                x += size.width + 6
            }
            start = end
        }
    }
}

extension RemindersContentView {
    func backupRecoveryActions(reason: BackupFailureReason?, isCurrent: Bool = true) -> [BackupRecoveryAction] {
        guard isCurrent else { return [.openLogs] }
        let actions = reason?.recoveryActions ?? [.checkFolders, .modifyPlan, .openLogs]
        return actions.map { action in
            guard action == .retryBackup || action == .retryArchive else { return action }
            if controller.selectedScheduleIsStopped { return .activate }
            if controller.selectedScheduleIsPaused { return .resume }
            if action == .retryArchive && !controller.selectedScheduleUsesArchives { return .modifyPlan }
            return action
        }
    }

    func backupRecoveryControls(reason: BackupFailureReason?, target: String? = nil, isCurrent: Bool = true) -> some View {
        BackupRecoveryControls(actions: backupRecoveryActions(reason: reason, isCurrent: isCurrent),
            isWorking: controller.isWorking, folderCheck: controller.folderCheckFeedback(for: target)) { action in
                performBackupRecovery(action, target: target)
            }
    }

    func runRetentionArchive(planID: String, target: String) {
        guard controller.selectedScheduleID == planID || controller.selectSchedule(id: planID) else { return }
        performBackupRecovery(.retryArchive, target: target, archiveActionTitle: "Run archive now", archiveBadge: .run)
    }

    func performBackupRecovery(_ action: BackupRecoveryAction, target: String? = nil,
                               archiveActionTitle: String = "Retry archive", archiveBadge: ElephantoAlertBadge = .recovery) {
        playControlSound()
        switch action {
        case .retryBackup:
            controller.retryBackup(for: target ?? controller.selectedScheduleDestination)
        case .retryArchive:
            let scheduleID = controller.selectedScheduleID
            let destination = target ?? controller.selectedScheduleDestination
            guard controller.manualBackupCanStart(), !controller.isWorking,
                  ScheduleConfirmationWindow.confirm(title: archiveActionTitle + "?",
                    message: "Create a safety archive of this destination, then refresh it using the saved source and retention settings.\n\nDestination: " + destination,
                    confirmTitle: archiveActionTitle, details: .init(badge: archiveBadge)),
                  controller.selectedScheduleID == scheduleID else { return }
            controller.retryArchive(for: destination)
        case .cancelArchiveRetry:
            let scheduleID = controller.selectedScheduleID
            let destination = target ?? controller.selectedScheduleDestination
            guard !controller.isWorking,
                  ScheduleConfirmationWindow.confirm(title: "Cancel this archive retry?",
                    message: "Dismiss the pending retry for this destination. No archive will be created and its files will not be refreshed by this action. Regular backups and future scheduled archives will continue.\n\nDestination: " + destination,
                    confirmTitle: "Cancel archive retry", details: .init(badge: .stop)),
                  controller.selectedScheduleID == scheduleID else { return }
            controller.cancelPendingArchiveRetry(for: destination)
        case .modifyPlan:
            if let id = controller.selectedScheduleID { controller.selectSchedule(id: id); selection = .elephantoPlan }
        case .checkFolders: controller.checkFolders(target: target)
        case .checkService: controller.refreshScheduleStatusForPresentation(forceServiceCheck: true)
        case .checkControls: controller.checkScheduleControls()
        case .accessSettings: controller.openFolderAccessSettings()
        case .retryAccess: controller.retryFolderAccess(target: target)
        case .archiveSecurity: selection = .preferences
        case .serviceSettings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") { NSWorkspace.shared.open(url) }
        case .openLogs: controller.openLogs(target: target)
        case .resume: pauseOrResumeScheduleAction()
        case .activate: activateScheduleAction()
        }
    }
}

enum ElephantoDestinationLabel {
    /// The folder name follows the separator and must never determine its role.
    static func isSecondaryLabel(_ label: String) -> Bool {
        let role = label.components(separatedBy: " · ").first ?? label
        return role == "Secondary" || role.hasPrefix("Secondary Elephanto")
            || role.hasPrefix("Former Secondary") || role.hasPrefix("Last Secondary")
    }

    static func isSecondary(index: Int, role: String = "") -> Bool {
        role.isEmpty ? index > 0 : role == "Secondary" || role == "Former Secondary" || role.hasPrefix("Last Secondary")
    }

    static func nextRunTitle(state: BackupController.DestinationBackupState?, index: Int) -> String {
        guard let state else { return "Next run" }
        return (state.role.isEmpty ? title(index: index) : title(role: state.role)) + " Next Run"
    }

    static func title(index: Int) -> String {
        index == 0 ? "Primary Elephanto" : "Secondary Elephanto"
    }

    static func title(role: String) -> String {
        switch role {
        case "Primary": return title(index: 0)
        case "Secondary": return title(index: 1)
        case "Former Primary": return "Former Primary Elephanto"
        case "Former Secondary": return "Former Secondary Elephanto"
        default: return role
        }
    }
}

/// Keep the schedule location visible without repeating the issue notice above it.
struct ElephantoNextRunIssueSummary: View {
    let title: String
    let tint: Color
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Spacer(minLength: 4)
            Text("See issue above")
                .font(.system(size: 13))
                .foregroundStyle(ElephantoSecondaryText())
                .fixedSize(horizontal: true, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .background(tint.opacity(colorScheme == .dark ? 0.09 : 0.055),
                    in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("elephanto-next-run-compact")
    }
}

/// Destination identity uses the same accent as its name and selection border.
struct ElephantoDestinationIcon: View {
    let color: Color
    var secondary = false
    var healthy = false
    var tileSize: CGFloat = 20
    var symbolSize: CGFloat = 12
    var subdued = false

    var body: some View {
        Image(systemName: "server.rack")
            .font(.system(size: symbolSize, weight: .semibold))
            .elephantoIconTile(tint: color, size: tileSize, subdued: subdued)
            .overlay(alignment: .topTrailing) {
                if secondary {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(color)
                        .background(.background, in: Circle())
                        .offset(x: 2, y: -2)
                }
            }
            .elephantoIconHoverFeedback()
            .elephantoStatusPulse(active: healthy, color: color)
            .accessibilityHidden(true)
    }
}

enum ElephantoDestinationColor {
    static let primary = Color(red: 0.12, green: 0.43, blue: 0.91)

    static func source(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.42, green: 0.68, blue: 1.00)
            : primary
    }

    static func primaryRole(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.73, green: 0.62, blue: 1.00)
            : Color(red: 0.43, green: 0.28, blue: 0.80)
    }

    static func secondary(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.25, green: 0.78, blue: 0.78)
            : Color(red: 0.00, green: 0.47, blue: 0.49)
    }
}

struct SyncStatusPresentation {
    let title: String
    let icon: String
    let color: Color
    let usesTintedBackground: Bool
    var animatesAsHealthy = false
    var usesAppAccent = false

    /// A combined plan failure must not label an unaffected destination as failed.
    static func forDestination(_ destination: BackupController.DestinationBackupState,
        planState: BackupSyncState, syncMode: BackupSyncMode,
        hasDestinationProblem: Bool, blue: Color, green: Color) -> Self {
        guard destination.isCurrent else {
            return Self(title: "Former destination", icon: "externaldrive",
                color: .secondary, usesTintedBackground: true)
        }
        if let reason = destination.recoveryFailure {
            if reason.kind == .backupInProgress {
                return Self(title: reason.title, icon: "arrow.triangle.2.circlepath",
                    color: blue, usesTintedBackground: true)
            }
            return Self(title: reason.title, icon: reason.icon, color: .orange, usesTintedBackground: true)
        }
        if destination.verification == "Needs attention" {
            return Self(title: "Needs Attention", icon: "exclamationmark.triangle.fill",
                color: .orange, usesTintedBackground: true)
        }
        switch planState {
        case .failed, .destinationUnavailable, .accessRequired, .recovering:
            guard hasDestinationProblem else {
                return make(state: planState, isNewPlan: false, syncMode: syncMode, blue: blue, green: green)
            }
            if destination.lastRun == nil && destination.lastArchive == nil {
                return Self(title: "Available · awaiting backup", icon: "clock",
                    color: .secondary, usesTintedBackground: false)
            }
            return make(state: .active, isNewPlan: false, syncMode: syncMode, blue: blue, green: green)
        default:
            return make(state: planState, isNewPlan: false, syncMode: syncMode, blue: blue, green: green)
        }
    }

    static func make(
        state: BackupSyncState,
        isNewPlan: Bool,
        syncMode: BackupSyncMode = .snapshot,
        unavailableDestinationRole: String? = nil,
        blue: Color,
        green: Color
    ) -> SyncStatusPresentation {
        if isNewPlan {
            return SyncStatusPresentation(
                title: "Not Scheduled", icon: "clock.badge.exclamationmark",
                color: .secondary, usesTintedBackground: false
            )
        }
        switch state {
        case .notScheduled:
            return SyncStatusPresentation(
                title: "Not Scheduled", icon: "clock.badge.exclamationmark",
                color: .secondary, usesTintedBackground: false
            )
        case .scheduled:
            return SyncStatusPresentation(
                title: "Active \(syncMode.title)", icon: "checkmark",
                color: green, usesTintedBackground: false, usesAppAccent: true
            )
        case .active:
            return SyncStatusPresentation(
                title: "Active \(syncMode.title)", icon: "checkmark",
                color: green, usesTintedBackground: false, animatesAsHealthy: true, usesAppAccent: true
            )
        case .paused:
            return SyncStatusPresentation(
                title: "Schedule Paused", icon: "pause.fill",
                color: .orange, usesTintedBackground: true
            )
        case .accessRequired:
            return SyncStatusPresentation(title: "Folder Access Required", icon: "lock.fill",
                color: .orange, usesTintedBackground: true)
        case .sourceUnavailable:
            return SyncStatusPresentation(
                title: "Source Unavailable", icon: "folder.badge.questionmark",
                color: .red, usesTintedBackground: true
            )
        case .destinationUnavailable:
            return SyncStatusPresentation(
                title: unavailableDestinationRole.map { "\(ElephantoDestinationLabel.title(role: $0)) Unavailable" } ?? "Destination Unavailable", icon: "externaldrive.badge.questionmark",
                color: .red, usesTintedBackground: true
            )
        case .failed:
            return SyncStatusPresentation(
                title: "Failed", icon: "xmark",
                color: .red, usesTintedBackground: false
            )
        case .recovering:
            return SyncStatusPresentation(title: "Backup recovery in progress",
                icon: "arrow.triangle.2.circlepath", color: blue, usesTintedBackground: true)
        case .backgroundStarting:
            return SyncStatusPresentation(
                title: "Starting Background Service…", icon: "hourglass",
                color: .secondary, usesTintedBackground: false
            )
        case .backgroundUnavailable:
            return SyncStatusPresentation(
                title: "Background Service Stopped", icon: "clock.badge.exclamationmark",
                color: .orange, usesTintedBackground: true
            )
        case .stopped:
            return SyncStatusPresentation(
                title: "Scheduled Stopped", icon: "stop.fill",
                color: .red, usesTintedBackground: true
            )
        }
    }
}

enum ElephantoStatusMotion {
    static func shouldAnimate(active: Bool, reduceMotion: Bool, runningTests: Bool) -> Bool {
        active && !reduceMotion && !runningTests
    }
}

private struct ElephantoStatusPulseModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.elephantoMotionOverride) private var motionOverride
    @State private var glowing = false
    let active: Bool
    let color: Color

    private var animates: Bool {
        ElephantoStatusMotion.shouldAnimate(
            active: active && scenePhase == .active,
            reduceMotion: reduceMotion || motionOverride == false,
            runningTests: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil && motionOverride != true
        )
    }

    func body(content: Content) -> some View {
        content
            .scaleEffect(animates && glowing ? 1.10 : 1)
            .shadow(color: color.opacity(animates ? (glowing ? 0.42 : 0.10) : 0),
                    radius: glowing ? 4 : 1)
            .task(id: animates) {
                glowing = false
                guard animates else { return }
                withAnimation(.easeInOut(duration: 0.45)) { glowing = true }
                do { try await Task.sleep(for: .milliseconds(450)) }
                catch { return }
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.45)) { glowing = false }
            }
    }
}

extension View {
    func elephantoStatusPulse(active: Bool, color: Color) -> some View {
        modifier(ElephantoStatusPulseModifier(active: active, color: color))
    }
}

struct SyncStatusBadge: View {
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.colorScheme) private var scheme
    let presentation: SyncStatusPresentation
    var showsIcon = true
    var emphasized = false
    @State private var isHovered = false
    private var motion = ElephantoMotion()

    private var badgeColor: Color { presentation.usesAppAccent ? accentTheme.foreground(for: scheme) : presentation.color }

    var body: some View {
        HStack(spacing: 7) {
            Text(presentation.title).foregroundStyle(presentation.usesAppAccent ? badgeColor : Color.primary)
            if showsIcon {
                Image(systemName: presentation.icon)
                    .foregroundStyle(badgeColor)
                    .elephantoStatusPulse(active: presentation.animatesAsHealthy,
                                          color: badgeColor)
                    .accessibilityHidden(true)
            }
        }
        .font(.system(size: 14, weight: .semibold))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, presentation.usesTintedBackground || emphasized ? 11 : 0)
        .padding(.vertical, presentation.usesTintedBackground || emphasized ? 6 : 0)
        .background {
            if scheme == .light && (presentation.usesTintedBackground || emphasized) {
                ElephantoBalancedGlass(tint: badgeColor, radius: 0, surface: .control, drawsOutline: false)
                    .clipShape(Capsule())
            }
        }
        .background(
            presentation.usesAppAccent && (presentation.usesTintedBackground || emphasized)
                ? accentTheme.subtleSurface(for: scheme)
                : badgeColor.opacity(presentation.usesTintedBackground || emphasized ? (isHovered ? 0.20 : 0.14) : 0),
            in: Capsule()
        )
        .scaleEffect(isHovered && motion.enabled ? 1.025 : 1)
        .animation(motion.feedback, value: isHovered)
        .contentTransition(.opacity)
        .animation(motion.feedback, value: presentation.title)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
    }
}

/// Long destination statuses must not squeeze the heading or its recovery label.
struct ElephantoStatusHeader<Actions: View>: View {
    let presentation: SyncStatusPresentation
    var syncMode: BackupSyncMode = .snapshot
    @ViewBuilder let actions: Actions

    private var heading: some View {
        HStack(spacing: 10) {
            Image(systemName: presentation.icon)
                .elephantoSectionIcon(tint: presentation.color, solid: true)
            Text(syncMode == .archiveOnly ? "Elephanto Archive Only" : "Elephantos Status")
                .font(ElephantoSectionMetrics.titleFont)
                .accessibilityAddTraits(.isHeader)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                heading
                Spacer(minLength: 10)
                actions.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 8) {
                heading
                actions.fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.vertical, 8)
        }
        .padding(.horizontal, ElephantoSectionMetrics.inset)
        .frame(minHeight: ElephantoSectionMetrics.headerHeight)
        .elephantoSectionHeaderBackground()
    }
}

extension RemindersContentView {
    /// Maps persisted schedule/run health to one consistent label, icon, and color.
    private var localControlsStatusPresentation: SyncStatusPresentation? {
        guard controller.backupFailureReason?.isScheduleControlsFailure == true,
              !(selection == .elephantoPlan && controller.isNewElephantoPlan) else { return nil }
        return .init(title: "Schedule controls need attention", icon: "slider.horizontal.3",
            color: .orange, usesTintedBackground: true)
    }

    var syncStatusPresentation: SyncStatusPresentation {
        if let local = localControlsStatusPresentation { return local }
        return SyncStatusPresentation.make(
            state: controller.unavailableDestinationRole != nil &&
                (controller.syncState == .scheduled || controller.syncState == .active)
                ? .destinationUnavailable : controller.syncState,
            isNewPlan: selection == .elephantoPlan && controller.isNewElephantoPlan,
            syncMode: controller.selectedScheduleSyncMode,
            unavailableDestinationRole: controller.unavailableDestinationRole,
            blue: blue,
            green: green
        )
    }

    func statusValue(presentation: SyncStatusPresentation, showsFolderCheck: Bool = true, showsRetry: Bool = true, destinationTarget: String? = nil) -> some View {
        let activeTitle = controller.manualBackupProgressTitle(forPlanID: controller.selectedScheduleID, target: destinationTarget)
        let working = destinationTarget == nil ? controller.selectedPlanIsWorking : activeTitle != nil
        return HStack(spacing: 10) {
            SyncStatusBadge(presentation: presentation, showsIcon: false, emphasized: true)
            if (showsRetry && controller.canShowFailedRetry) || working,
               !(selection == .elephantoPlan && controller.isNewElephantoPlan) {
                KeyboardButton {
                    ElephantoSoundPlayer.playSelected()
                    if let destinationTarget { controller.retryBackup(for: destinationTarget) }
                    else { controller.retryFailedBackup() }
                } label: {
                    ElephantoWorkingActionLabel(title: working ? (activeTitle ?? controller.manualBackupProgressTitle) : "Retry",
                          systemImage: "arrow.clockwise", working: working)
                }
                .elephantoRetryControlGlass(when: !working)
                .elephantoKeyboardFocusable()
                .controlSize(.small)
                .disabled(controller.isWorking || !controller.selectedScheduleCanRunManually)
                .quickHelp("Retry a backup now using this Elephanto's saved folders and settings.")
                .accessibilityIdentifier("failedBackupRetry")
                if working {
                    cancelManualBackupButton
                        .buttonStyle(ElephantoCancellationButtonStyle(secondary: true))
                        .controlSize(.small)
                }
            }
            if showsFolderCheck && controller.canCheckUnavailableFolders {
                KeyboardButton {
                    ElephantoSoundPlayer.playSelected()
                    controller.checkUnavailableFoldersAgain()
                } label: {
                    Label("Check again", systemImage: "arrow.clockwise")
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .elephantoKeyboardFocusable()
                .controlSize(.small)
                .keyboardControlLabel("Check again")
                .quickHelp("Check whether the saved source and destinations are available again.")
                .accessibilityIdentifier("unavailableFolderCheckAgain")
            }
        }
    }

    private func commonRecoveryDisclosure(title: String, label: String, key: String) -> some View {
        let expanded = expandedCommonStatusRecoveries.contains(key)
        return KeyboardButton {
            playControlSound()
            if expanded { expandedCommonStatusRecoveries.remove(key) }
            else { expandedCommonStatusRecoveries.insert(key) }
        } label: {
            HStack(spacing: 7) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Image(systemName: expanded ? "eye.slash" : "eye")
                    .foregroundStyle(ElephantoReadableTint(.orange)).accessibilityHidden(true)
            }
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(Color.orange.opacity(colorScheme == .dark ? 0.18 : 0.10), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.32), lineWidth: 1))
        }
        .elephantoPlainGlassButton(radius: 8).elephantoKeyboardFocusable().fixedSize()
        .keyboardControlLabel("\(expanded ? "Hide" : "Show") " + label)
        .accessibilityValue(title + " · " + (expanded ? "Expanded" : "Collapsed"))
        .quickHelp("\(expanded ? "Hide" : "Show") " + label)
    }

    func commonStatusSection(states: [BackupController.DestinationBackupState],
                             destinationSelection: Binding<Int>) -> some View {
        let isNewPlan = selection == .elephantoPlan && controller.isNewElephantoPlan
        let visibleStates = isNewPlan ? [] : states.map {
            controller.presentingManualBackupState($0, forPlanID: controller.selectedScheduleID)
        }
        let selectedState = visibleStates.indices.contains(destinationSelection.wrappedValue)
            ? visibleStates[destinationSelection.wrappedValue] : visibleStates.first
        let savedSource = controller.backupConfiguration(useSavedSchedule: true)?.source
        func isSourceReason(_ reason: BackupFailureReason?) -> Bool {
            guard let reason, reason.kind == .permission, let path = reason.path, let savedSource else { return false }
            return BackupPaths.destinationIdentity(path) == BackupPaths.destinationIdentity(savedSource)
        }
        let sourceOwner: BackupFailureReason? = {
            guard !isNewPlan else { return nil }
            var reason = controller.savedSourceAccessIncident != nil && isSourceReason(controller.backupFailureReason)
                ? controller.backupFailureReason : nil
            if reason == nil {
                reason = visibleStates.filter(\.isCurrent).flatMap {
                    [$0.sourceAccessFailure, $0.failureReason, $0.archiveFailureReason].compactMap { $0 }
                }.first(where: { isSourceReason($0) })
            }
            // Source recovery is plan-scoped, independent of an archival lane.
            reason?.operation = .backup
            return reason
        }()
        let usesRecoveryEyes = selection == .history || selection == .restore
        let controlsOwner = usesRecoveryEyes && controller.backupFailureDestinationTarget == nil
            && controller.backupFailureReason?.isScheduleControlsFailure == true ? controller.backupFailureReason : nil
        let recoveryKey = selection.rawValue + "|" + (controller.selectedScheduleID ?? "none") + "|"
            + BackupPaths.destinationIdentity(sourceOwner?.path ?? savedSource ?? "")
        let sourceKey = recoveryKey + "|source"
        let sourceExpanded = !usesRecoveryEyes || expandedCommonStatusRecoveries.contains(sourceKey)
        func destinationReason(_ state: BackupController.DestinationBackupState) -> BackupFailureReason? {
            guard state.isCurrent, sourceOwner != nil || controlsOwner != nil else { return state.recoveryFailure }
            return [state.failureReason, state.archiveFailureReason].compactMap { $0 }
                .first(where: { !(sourceOwner != nil && isSourceReason($0)) && $0 != controlsOwner })
        }
        let activeTitle = controller.manualBackupProgressTitle(forPlanID: controller.selectedScheduleID, target: selectedState?.target)
        let presentation = activeTitle.map { _ in
            SyncStatusPresentation(title: controller.manualBackupStatusTitle,
                icon: "ellipsis.circle", color: blue, usesTintedBackground: true)
        } ?? localControlsStatusPresentation ?? selectedState.map {
            SyncStatusPresentation.forDestination($0, planState: controller.syncState,
                syncMode: controller.selectedScheduleSyncMode,
                hasDestinationProblem: visibleStates.contains { $0.recoveryFailure != nil }, blue: blue, green: green)
        } ?? syncStatusPresentation
        let planFailure = controller.backupFailureReason.flatMap { reason -> BackupFailureReason? in
            if sourceOwner != nil, isSourceReason(reason) { return nil }
            if reason == controlsOwner { return reason }
            guard !isNewPlan,
                  !controller.manualBackupOwnsStorageFailure(reason, forPlanID: controller.selectedScheduleID, target: reason.path ?? ""),
                  !visibleStates.contains(where: { state in
                      [state.failureReason, state.archiveFailureReason].compactMap { $0 }.contains { shown in
                          if shown == reason { return true }
                          guard shown.kind == .storage, reason.kind == .storage, shown.operation == reason.operation,
                                let shownPath = shown.path, let path = reason.path else { return false }
                          return URL(fileURLWithPath: shownPath).standardizedFileURL.path
                              == URL(fileURLWithPath: path).standardizedFileURL.path
                      }
                  }),
                  selectedState == nil || controller.backupFailureDestinationTarget == nil
                    || BackupPaths.destinationIdentity(selectedState?.target ?? "")
                        == BackupPaths.destinationIdentity(controller.backupFailureDestinationTarget ?? "") else { return nil }
            return reason
        }
        let folderRecoveryMessage = !isNewPlan && sourceOwner == nil && visibleStates.isEmpty
            ? controller.folderAccessMessage : nil
        let planRecoveryOwner = usesRecoveryEyes && folderRecoveryMessage == nil ? planFailure : nil
        let planRecoveryKey = recoveryKey + "|plan|" + (planRecoveryOwner.map {
            String(describing: $0.kind) + "|" + String(describing: $0.operation)
        } ?? "none")
        let folderRecoveryKey = recoveryKey + "|folder|" + (controller.folderAccessPath.map(BackupPaths.destinationIdentity) ?? "")
        let planRecoveryExpanded = !usesRecoveryEyes || expandedCommonStatusRecoveries.contains(planRecoveryKey)
        let folderRecoveryExpanded = !usesRecoveryEyes || expandedCommonStatusRecoveries.contains(folderRecoveryKey)
        let showsIssueNotice = !isNewPlan && (selectedState?.recoveryFailure != nil
            || controller.folderAccessMessage != nil || sourceOwner != nil || planFailure != nil)
        let combinesAttentionHeading = selection == .history || selection == .restore
        let showsNextRun = selection != .restore && selection != .history && selection != .schedule
        let pauseSummary = isNewPlan ? nil : controller.pauseSummary
        return VStack(spacing: 0) {
            ElephantoStatusHeader(presentation: presentation, syncMode: isNewPlan ? controller.syncMode : controller.selectedScheduleSyncMode) {
                if usesRecoveryEyes && (sourceOwner != nil || planRecoveryOwner != nil || folderRecoveryMessage != nil) {
                    VStack(alignment: .trailing, spacing: 8) {
                        HStack(spacing: 8) {
                            if sourceOwner != nil {
                                commonRecoveryDisclosure(title: "Source access required", label: "Source Folder access status", key: sourceKey)
                            }
                            if let reason = planRecoveryOwner {
                                commonRecoveryDisclosure(title: reason.title,
                                    label: reason.isScheduleControlsFailure ? "Schedule controls status" : "Elephanto recovery status",
                                    key: planRecoveryKey)
                            }
                            if folderRecoveryMessage != nil {
                                commonRecoveryDisclosure(title: controller.folderAccessTitle,
                                    label: "Folder access status", key: folderRecoveryKey)
                            }
                        }
                        if controller.selectedPlanIsWorking || activeTitle != nil {
                            statusValue(presentation: presentation, showsFolderCheck: false, showsRetry: false,
                                destinationTarget: nil)
                        }
                    }
                } else {
                    statusValue(presentation: presentation, showsFolderCheck: !isNewPlan && visibleStates.isEmpty,
                                showsRetry: !isNewPlan && localControlsStatusPresentation == nil
                                    && (visibleStates.isEmpty || selectedState?.recoveryFailure?.operation == .backup),
                                destinationTarget: selectedState?.target)
                }
            }

            ElephantoSectionDivider()
            if !visibleStates.isEmpty {
            DestinationStatusSelectionRows(
                states: visibleStates, selection: destinationSelection,
                primaryColor: primaryRoleColor, secondaryColor: teal,
                hourFormat: hourFormat, archivesEnabled: controller.selectedScheduleUsesArchives,
                compact: true, stacked: true, subduedSurfaces: selection == .history,
                unifiedMetrics: selection == .history || selection == .restore,
                includesAttentionInFailureNotice: combinesAttentionHeading,
                syncMode: controller.selectedScheduleSyncMode,
                nextArchiveRun: { controller.nextArchiveRunSummary(for: $0, hourFormat: hourFormat) },
                nextArchiveProtection: selectedArchiveRefreshProtection,
                playSound: playControlSound,
                openFolder: { path, role in controller.openReferencedFolder(path: path, role: role) },
                detail: { index, state in
                    let reason = destinationReason(state)
                    let sourceOnly = sourceOwner != nil && state.isCurrent && isSourceReason(state.recoveryFailure)
                        && reason == nil
                    let archival = controller.archivalStatus(for: state)
                    let duplicateControls = localControlsStatusPresentation != nil && archival.isScheduleControlsFailure
                        && state.archiveFailureReason == nil
                    return AnyView(VStack(alignment: .leading, spacing: 8) {
                        if let reason {
                            BackupFailureNotice(reason: reason, displayedDestinationPath: state.target,
                                includesAttentionLabel: combinesAttentionHeading && state.verification == "Needs attention")
                        } else if !duplicateControls { ArchivalStatusNotice(status: archival) }
                        if reason != nil || (!sourceOnly && !duplicateControls && state.verification == "Needs attention")
                            || (!sourceOnly && !duplicateControls && controller.folderCheckFeedback(for: state.target) != nil) {
                            BackupRecoveryControls(
                                actions: backupRecoveryActions(reason: reason, isCurrent: state.isCurrent),
                                isWorking: controller.isWorking,
                                folderCheck: controller.folderCheckFeedback(for: state.target),
                                destinationLabel: ElephantoDestinationLabel.title(index: index),
                                identifierPrefix: "scheduleDestinationRecovery-\(index)-") { action in
                                    performBackupRecovery(action, target: state.target)
                                }
                        }
                    })
                })
            }
            if let sourceOwner, sourceExpanded {
                if !visibleStates.isEmpty { ElephantoSectionDivider() }
                SourceAccessRecoveryNotice(path: sourceOwner.path ?? savedSource ?? "",
                    diagnostic: controller.savedSourceAccessIncident?.message ?? sourceOwner.message,
                    feedback: controller.folderCheckFeedback(for: nil),
                    embeddedInStatusPanel: true,
                    actions: sourceOwner.recoveryActions.map { action in
                        .init(id: action.rawValue, title: action.title, icon: action.icon, help: action.hoverHelp,
                            enabled: !controller.isWorking || action == .accessSettings || action == .openLogs,
                            isChecking: action == .retryAccess && controller.folderCheckFeedback(for: nil)?.isChecking == true,
                            isRetry: action.usesRetryGlass,
                            perform: { performBackupRecovery(action, target: nil) })
                    })
                .background(NativeLayoutMarker("common-source-access-recovery"))
            }
            if let message = folderRecoveryMessage, folderRecoveryExpanded {
                if !visibleStates.isEmpty { ElephantoSectionDivider() }
                FolderAccessNotice(title: controller.folderAccessTitle, message: message, chooseAgain: controller.folderAccessEndpoint == nil ? nil : {
                    ElephantoSoundPlayer.playSelected()
                    controller.chooseDeniedFolderAgain()
                }, retryAccess: {
                    ElephantoSoundPlayer.playSelected()
                    controller.retryFolderAccess()
                }, openSettings: {
                        ElephantoSoundPlayer.playSelected()
                        controller.openFolderAccessSettings()
                }, feedback: controller.folderCheckFeedback(for: nil))
                .padding(14)
            } else if let reason = planFailure, folderRecoveryMessage == nil, planRecoveryExpanded {
                if !visibleStates.isEmpty || sourceOwner != nil && sourceExpanded { ElephantoSectionDivider() }
                VStack(alignment: .leading, spacing: 8) {
                    BackupFailureNotice(reason: reason)
                    backupRecoveryControls(reason: reason, target: controller.backupFailureDestinationTarget)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(NativeLayoutMarker("common-plan-recovery"))
            }
            if showsNextRun || pauseSummary != nil || visibleStates.isEmpty {
                if !visibleStates.isEmpty || showsIssueNotice { ElephantoSectionDivider() }
                VStack(spacing: 8) {
                    if let pauseSummary {
                        statusDetailTile(title: "Pause", value: pauseSummary,
                                         symbol: "pause.fill", tint: .orange)
                    }
                    if showsNextRun {
                        let nextRunTitle = ElephantoDestinationLabel.nextRunTitle(state: selectedState,
                            index: visibleStates.indices.contains(destinationSelection.wrappedValue) ? destinationSelection.wrappedValue : 0)
                        if showsIssueNotice {
                            ElephantoNextRunIssueSummary(title: nextRunTitle, tint: blue)
                        } else {
                            statusDetailTile(title: nextRunTitle,
                                value: isNewPlan ? "Install a schedule to see the next run" : controller.nextRunSummary(for: selectedState),
                                symbol: "clock", tint: blue)
                        }
                    }
                    if visibleStates.isEmpty {
                        statusDetailTile(
                            title: (isNewPlan ? controller.syncMode : controller.selectedScheduleSyncMode) == .archiveOnly ? "Last archive" : (isNewPlan ? controller.syncMode : controller.selectedScheduleSyncMode).lastSyncTitle,
                            value: (isNewPlan ? controller.syncMode : controller.selectedScheduleSyncMode) == .archiveOnly ? "No completed archive recorded" : "No successful changes synced",
                            symbol: (isNewPlan ? controller.syncMode : controller.selectedScheduleSyncMode).icon,
                            tint: presentation.animatesAsHealthy ? green : blue
                        )
                    }
                }
                .padding(12)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .remindersPanel(fill: panelColor, border: borderColor)
        .onAppear { expandedCommonStatusRecoveries.removeAll() }
        .onChange(of: controller.selectedScheduleID) { _ in expandedCommonStatusRecoveries.removeAll() }
        .onChange(of: savedSource.map(BackupPaths.destinationIdentity) ?? "") { _ in
            expandedCommonStatusRecoveries.removeAll()
        }
        .onChange(of: selection) { _ in expandedCommonStatusRecoveries.removeAll() }
    }

    private func statusDetailTile(title: String, value: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).elephantoIconHoverFeedback()
                .font(.system(size: 16, weight: .medium))
                .elephantoIconTile(tint: tint, size: 34)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body).foregroundStyle(ElephantoSecondaryText())
                Text(value)
                    .font(.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(tint.opacity(colorScheme == .dark ? 0.09 : 0.045),
                    in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

}
