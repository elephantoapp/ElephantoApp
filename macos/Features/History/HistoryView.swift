import SwiftUI
import AppKit
import Foundation

private struct HistoryFilteredActivityEmptyState: View {
    let tint: Color
    let clear: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(ElephantoReadableTint(tint))
                .frame(width: 34, height: 34)
                .background(tint.opacity(scheme == .dark ? 0.18 : 0.10),
                            in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            Text("No matching activity recorded")
                .font(.system(size: 13, weight: .semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            KeyboardButton("Clear Filter", systemImage: "xmark.circle", action: clear)
                .buttonStyle(ElephantoUtilityButtonStyle(textSize: 12))
                .elephantoKeyboardFocusable()
        }
        .background(NativeLayoutMarker("history-filtered-empty-content").allowsHitTesting(false))
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(tint.opacity(scheme == .dark ? 0.09 : 0.045),
                    in: RoundedRectangle(cornerRadius: 12))
        .elephantoBalancedGlass(tint: tint, radius: 12, surface: .row)
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(scheme == .dark ? 0.30 : 0.22))
                .allowsHitTesting(false).accessibilityHidden(true)
        }
        .background(NativeLayoutMarker("history-filtered-empty-card").allowsHitTesting(false))
    }
}

/// Each slot represents one retained archive; hover changes only its lighting.
/// A passive decoration adds no keyboard stop or backup action.
struct HistoryArchiveRetentionBar: View {
    let progress: CGFloat
    let tint: Color
    var segmentCount: Int = 1
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var enabled
    private var motion = ElephantoMotion()
    @State private var hovered = false

    var normalizedProgress: CGFloat { progress.isFinite ? min(max(progress, 0), 1) : 0 }
    private var highlighted: Bool { hovered && enabled && motion.enabled }

    var body: some View {
        GeometryReader { geometry in
            let slots = max(segmentCount, 1)
            let gap = min(CGFloat(4), max(geometry.size.width, 0) / CGFloat(slots * 2))
            let width = max(0, (geometry.size.width - gap * CGFloat(slots - 1)) / CGFloat(slots))
            HStack(spacing: gap) {
                ForEach(0..<slots, id: \.self) { index in
                    let fill = min(max(normalizedProgress * CGFloat(slots) - CGFloat(index), 0), 1)
                    Capsule()
                        .fill(Color.white.opacity(colorScheme == .dark ? 0.22 : 0.86))
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(tint)
                                .overlay {
                                    Capsule().fill(LinearGradient(colors: [.clear, .white.opacity(0.34), .clear],
                                        startPoint: .leading, endPoint: .trailing))
                                        .opacity(highlighted ? 1 : 0)
                                }
                                .frame(width: width * fill)
                                .shadow(color: tint.opacity(highlighted ? 0.35 : 0), radius: highlighted ? 3 : 0)
                        }
                        .overlay { Capsule().strokeBorder(tint.opacity(0.16), lineWidth: 0.5) }
                        .frame(width: width)
                }
            }
        }
        .frame(height: 6)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .animation(motion.feedback, value: highlighted)
        .accessibilityHidden(true)
    }
}

/// Read the same archive catalog as Restore, off the UI thread. Each filled
/// segment has one exact archive URL; empty retention slots remain decoration.
struct HistoryArchiveRetentionLinks: View {
    let plan: InstalledSchedule
    let baseLogs: URL
    let destinationTarget: String
    let retention: Int
    let tint: Color
    let revision: String
    let summary: String
    let isCurrent: Bool
    let isWorking: Bool
    let open: (URL) -> Void
    let runRetention: () -> Void
    private struct CatalogScope: Hashable {
        let planSignature: [String]
        let baseLogsPath: String
        let destinationTarget: String
    }
    private struct CatalogRequest: Hashable {
        let scope: CatalogScope
        let revision: String
    }
    @State private var catalog: (scope: CatalogScope, archives: [RestorePoint])?

    private var catalogScope: CatalogScope {
        .init(planSignature: RestoreBrowserModel.planSignature([plan]),
              baseLogsPath: baseLogs.path, destinationTarget: destinationTarget)
    }
    private var requestID: CatalogRequest {
        .init(scope: catalogScope, revision: revision)
    }
    private var archives: [RestorePoint] {
        catalog?.scope == catalogScope ? catalog?.archives ?? [] : []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            archiveLinks
            Text(summary).font(.body.weight(.medium)).foregroundStyle(.primary)
            if isCurrent, plan.config.archivesEnabled,
               let overage = RestoreArchiveRetentionSummary.overLimit(archives: archives, limit: retention) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(overage.detail)
                        .font(.callout)
                        .foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                    if overage.canRunArchive {
                        ArchiveRetentionRunButton(isWorking: isWorking, run: runRetention)
                    }
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .elephantoInlineNoticeSurface(.caution)
            }
        }
        .task(id: requestID) {
            let scope = catalogScope
            let plan = plan, logs = baseLogs, destination = destinationTarget
            let read = Task.detached(priority: .utility) { () -> [RestorePoint] in
                guard let found = try? RestoreBrowserModel.discoverRestorePoints(for: plan, baseLogs: logs),
                      !Task.isCancelled else { return [] }
                func key(_ path: String) -> String {
                    found.canonicalTargets[path] ?? URL(fileURLWithPath: path).standardizedFileURL.path
                }
                return found.points.filter { point in
                    guard point.kind == .archive, let target = point.destinationTarget else { return false }
                    return RestoreBrowserModel.matchesDestinationScope(target, selected: destination,
                        states: found.destinationStates, key: key)
                }
                    .sorted { $0.date == $1.date ? $0.url.path < $1.url.path : $0.date > $1.date }
            }
            let points = await withTaskCancellationHandler(operation: { await read.value }, onCancel: { read.cancel() })
            guard !Task.isCancelled else { return }
            catalog = (scope, points)
        }
    }

    private var archiveLinks: some View {
        HStack(spacing: 4) {
            ForEach(0..<max(1, max(retention, archives.count)), id: \.self) { index in
                if archives.indices.contains(index) {
                    let archive = archives[index]
                    KeyboardButton { open(archive.url) } label: {
                        HistoryArchiveRetentionBar(progress: 1, tint: tint)
                            .frame(maxWidth: .infinity)
                            .frame(height: 24)
                            .contentShape(Rectangle())
                            .modifier(FinderPathCursor(enabled: true))
                    }
                    .buttonStyle(.plain)
                    .elephantoKeyboardFocusable()
                    .keyboardControlLabel("Open archive " + archive.url.lastPathComponent + " in Restore")
                    .accessibilityValue(archive.date.formatted(date: .abbreviated, time: .shortened))
                    .quickHelp("Open this archive in Restore · " + archive.date.formatted(date: .abbreviated, time: .shortened) + "\n" + archive.url.path)
                    .frame(maxWidth: .infinity)
                } else {
                    HistoryArchiveRetentionBar(progress: 0, tint: tint)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

/// Recorded paths retain their semantic color and disclose the link on hover.
struct HistoryActivityPathLink: View {
    let text: AttributedString
    let url: URL
    let destination: Bool
    var tint: Color = .blue
    let open: () -> Void
    @State private var hovering = false

    private var heading: AttributedString {
        guard let colon = text.characters.firstIndex(of: ":") else { return text }
        return AttributedString(text[text.startIndex..<text.characters.index(after: colon)])
    }

    var body: some View {
        RestoreArchiveBreadcrumbLineHost(alignment: .leading) {
            KeyboardButton(action: open) {
                HStack(spacing: 5) {
                    Text(heading).fixedSize()
                    FolderPathBreadcrumbLabel(path: url.path, title: destination ? "Recorded destination" : "Recorded file",
                        tint: tint, expandsOnPathHover: true)
                }.underline(hovering)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentShape(Rectangle())
                    .onHover { hovering = $0 }
                    .modifier(FinderPathCursor(enabled: true))
            }
            .customHoverHighlight()
            .buttonStyle(.plain)
            .elephantoKeyboardFocusable()
            .keyboardControlLabel((destination ? "Open recorded destination " : "Reveal recorded file ") + url.path)
            .accessibilityValue(url.path)
            .quickHelp(url.path + " · " + (destination ? "Open in Finder" : "Reveal in Finder"))
        }
    }
}

/// A Config History reference looks like text until the pointer reaches its bounds.
struct HistoryConfigPathLink: View {
    let path: String
    let tint: Color
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        RestoreArchiveBreadcrumbLineHost(alignment: .leading) {
            KeyboardButton(action: open) {
                FolderPathBreadcrumbLabel(path: path, title: "Config History folder", tint: tint, expandsOnPathHover: true)
                    .font(.system(size: 12))
                    .foregroundStyle(hovering ? AnyShapeStyle(ElephantoReadableTint(tint)) : AnyShapeStyle(ElephantoSecondaryText()))
                    .underline(hovering, color: tint)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .truncationMode(.middle)
                    .contentShape(Rectangle())
                    .onHover { hovering = $0 }
                    .modifier(FinderPathCursor(enabled: true))
            }
            .customHoverHighlight()
            .buttonStyle(.plain)
            .elephantoKeyboardFocusable()
            .keyboardControlLabel("Open " + path + " in Finder")
            .accessibilityValue(path)
            .quickHelp(path + " · Open in Finder")
        }
    }
}

// Activity Timeline records events; Config History summarizes the selected plan.

extension RemindersContentView {
    @ViewBuilder
    var historyContent: some View {
        if controller.hasInstalledSchedule {
            let request = controller.dashboardDataRequest
            VStack(alignment: .leading, spacing: ElephantoPageLayout.sectionSpacing) {
            historyScheduleSwitcher
                .padding(.horizontal, historySectionHorizontalInset)
            destinationBackupStatesGroup
                .padding(.horizontal, historySectionHorizontalInset)
                .overlay(NativeLayoutMarker("history-status-section").allowsHitTesting(false))
            whereAndWhenGroup(collapsible: true, includesBackupRetention: true)
                .padding(.horizontal, historySectionHorizontalInset)
                .overlay(NativeLayoutMarker("history-where-when-section").allowsHitTesting(false))
            activityTimelineGroup
                .padding(.horizontal, historySectionHorizontalInset)
                .id("history-activity-timeline")
                .background(NativeLayoutMarker("history-activity-timeline"))
            elephantoHistoryGroup
                .padding(.horizontal, historySectionHorizontalInset)
            historyPreviousPathsGroup
                .padding(.horizontal, historySectionHorizontalInset)
            }
            .task(id: request) {
                if let request { await historyData.refresh(request) }
            }
        } else {
            emptyStateCard(illustration: "EmptyHistory", symbol: "clock.arrow.circlepath",
                           message: "No Elephantos created yet to display the history",
                           detail: "Create Elephantos from the Elephanto Plan section.")
        }
    }

    private var historyScheduleSwitcher: some View {
        HStack(spacing: 12) {
            ScheduleFolderSelector(controller: controller, allowedPlanIDs: presentationVisiblePlanIDs, accessibilityTitle: "Available Elephantos",
                                   accentColor: blue)
            KeyboardButton {
                guard let id = controller.selectedScheduleID else { return }
                playControlSound()
                guard controller.selectSchedule(id: id) else { return }
                selection = .elephantoPlan
            } label: {
                Label("Edit plan", systemImage: "square.and.pencil")
            }
            .customHoverHighlight()
            .buttonStyle(HistoryEditPlanGlowStyle(tint: blue))
            .fixedSize()
            .elephantoKeyboardFocusable()
            .disabled(controller.selectedScheduleID == nil || controller.isWorking)
            .keyboardControlLabel("Edit plan")
            .quickHelp("Edit the selected plan’s folders and schedule.")
        }
        .modifier(FolderPickerHeaderStyle())
    }

    var historySectionHorizontalInset: CGFloat { 0 }

    var historyInsetBackground: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.045)
            : .white
    }

    var historyBackupRetentionRows: some View {
            VStack(alignment: .leading, spacing: 6) {
                if controller.selectedScheduleSyncMode != .archiveOnly {
                historySummaryRow(label: controller.selectedSchedulePrimaryHistoryLabel,
                                  systemImage: controller.selectedScheduleSyncMode.icon,
                                  iconColor: historyBackupSizeColor,
                                  mode: controller.selectedScheduleSyncMode) {
                    BackupFolderSizeValue(path: historySelectedDestinationTarget,
                                          completedAt: historySelectedDestinationCompletionDate)
                }
                .padding(.horizontal, 12)
                .elephantoBalancedGlass(radius: 12)
                .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.025),
                            in: RoundedRectangle(cornerRadius: 12))
                }
                if controller.selectedScheduleUsesArchives {
                    VStack(alignment: .leading, spacing: 1) {
                        historySummaryRow(label: controller.selectedScheduleArchiveHistoryLabel,
                                          systemImage: "archivebox.fill",
                                          iconColor: historyRetentionColor,
                                          archiveProtection: historyArchiveRefreshProtection) {
                            Text(historySelectedDestinationState?.totalArchiveSize ?? controller.totalBackupArchiveSize)
                        }
                        historyArchiveRetention
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                    .background(historyRetentionColor.opacity(colorScheme == .dark ? 0.17 : 0.24),
                                in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(.vertical, 12)
            .background(NativeLayoutMarker("history-backup-retention-details"))
    }

    var historySnapshot: DashboardDataStore.Snapshot? {
        historyData.snapshot(for: controller.dashboardDataRequest)
    }

    // Retired destinations belong in Config History, including a removed role with no replacement.
    var historyPreviousDestinationStates: [BackupController.DestinationBackupState] {
        (historySnapshot?.states ?? []).filter { !$0.isCurrent }
    }

    var historyVisibleDestinationStates: [BackupController.DestinationBackupState] {
        (historySnapshot?.states ?? []).filter(\.isCurrent)
    }

    var historySelectedDestinationState: BackupController.DestinationBackupState? {
        let states = historyVisibleDestinationStates
        guard !states.isEmpty else { return nil }
        return states[historySelectedDestinationIndexInRange]
    }

    /// A retired destination keeps its archives but receives no future runs.
    var historyArchiveRefreshProtection: ArchiveRefreshProtectionStatus {
        ArchiveRefreshProtectionStatus(configuration: controller.backupConfiguration(useSavedSchedule: true),
            destinationIsCurrent: historySelectedDestinationState?.isCurrent != false)
    }

    var historySelectedDestinationIndexInRange: Int {
        min(max(historySelectedDestinationIndex, 0),
            max(historyVisibleDestinationStates.count - 1, 0))
    }

    var historySelectedDestinationTarget: String {
        historySelectedDestinationState?.target ?? controller.selectedScheduleDestination
    }

    var historySelectedDestinationCompletionDate: Date? {
        let state = historySelectedDestinationState
        return [state?.lastRun, state?.lastArchive].compactMap { $0 }.max()
    }

    var historySelectedDestinationRole: String {
        historyDestinationRole(index: historySelectedDestinationIndexInRange)
    }

    var historySelectedDestinationColor: Color {
        historyDestinationColor(index: historySelectedDestinationIndexInRange)
    }

    func historyDestinationRole(index: Int) -> String {
        let states = historyVisibleDestinationStates
        guard states.indices.contains(index) else { return ElephantoDestinationLabel.title(index: 0) }
        let state = states[index]
        return ElephantoDestinationLabel.title(role: state.role.isEmpty ? (index == 0 ? "Primary" : "Secondary") : state.role)
    }
    func historyDestinationColor(index: Int) -> Color {
        let states = historyVisibleDestinationStates
        let role = states.indices.contains(index) ? states[index].role : ""
        return ElephantoDestinationLabel.isSecondary(index: index, role: role) ? teal : primaryRoleColor
    }

    var destinationBackupStatesGroup: some View {
        commonStatusSection(states: historyVisibleDestinationStates,
                            destinationSelection: $historySelectedDestinationIndex)
    }

    private func destinationStateDate(_ date: Date?) -> String {
        date.map { BackupTimeDisplay.dateTime($0, format: hourFormat) } ?? "No run"
    }

    var historyBackupSizeColor: Color { historySelectedDestinationColor }
    var historyRetentionColor: Color { Color(red: 0.90, green: 0.55, blue: 0.12) }

    func historySummaryRow<Value: View>(label: String, systemImage: String, iconColor: Color,
                                        mode: BackupSyncMode? = nil,
                                        archiveProtection: ArchiveRefreshProtectionStatus? = nil,
                                        @ViewBuilder value: () -> Value) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Group {
                if let mode { ElephantoModeMotionIcon(mode: mode) }
                else { Image(systemName: systemImage).elephantoIconHoverFeedback() }
            }
                .font(.body.weight(.semibold))
                .foregroundStyle(iconColor)
                .frame(width: 20)
                .overlay(NativeLayoutMarker("history-backup-mode-icon-layout").allowsHitTesting(false))
                .accessibilityHidden(true)
            Text(label)
                .font(.body)
                .foregroundStyle(.primary)
                .fixedSize()
            if let archiveProtection {
                ArchiveRefreshProtectionIcon(status: archiveProtection, hoverFeedback: true)
                    .foregroundStyle(iconColor)
            }
            value()
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.60)
                .allowsTightening(true)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .clipped()
        }
        .frame(minHeight: 44)
    }

    var historyArchiveRetention: some View {
        let count = historySelectedDestinationState?.archiveCount ?? controller.retainedArchiveCount
        let saved = controller.installedSchedules.first { $0.id == controller.selectedScheduleID }?.config
        let retention = max(saved?.archiveRetention ?? controller.retention, 1)
        let frequency = saved.map { $0.archiveFrequency ?? "weekly" } ?? controller.archiveFrequency
        let interval = saved.map { $0.archiveEveryDays ?? 1 } ?? controller.archiveEveryDays
        let progress = CGFloat(min(max(count, 0), retention)) / CGFloat(retention)
        let summary = "\(count) of \(retention) kept · " + (frequency == "days"
            ? "every \(interval) day\(interval == 1 ? "" : "s")"
            : "\(frequency.lowercased()) retention")
        return VStack(alignment: .leading, spacing: 7) {
            if let plan = controller.installedSchedules.first(where: { $0.id == controller.selectedScheduleID }),
               let logs = controller.selectedScheduleLogsURL {
                let target = historySelectedDestinationTarget
                HistoryArchiveRetentionLinks(plan: plan, baseLogs: logs, destinationTarget: target,
                    retention: retention, tint: historyRetentionColor,
                    revision: "\(controller.completedRuns.first?.date.timeIntervalSince1970 ?? 0)|\(controller.completedRuns.last?.date.timeIntervalSince1970 ?? 0)|\(count)",
                    summary: summary, isCurrent: historySelectedDestinationState?.isCurrent == true,
                    isWorking: controller.isWorking) { archive in
                    playControlSound()
                    restoreSearchRequest = RestoreSearchRequest(planID: plan.id, relativePath: "",
                        destinationTarget: target, archivePath: archive.path)
                    selection = .restore
                } runRetention: {
                    runRetentionArchive(planID: plan.id, target: target)
                }
            } else {
                HistoryArchiveRetentionBar(progress: progress, tint: historyRetentionColor, segmentCount: retention)
                Text(summary).font(.body.weight(.medium)).foregroundStyle(.primary)
            }
        }
        .padding(.leading, 30)
    }

    var elephantoHistoryGroup: some View {
        listGroup(title: "\(historySelectedDestinationRole) Config History", systemImage: "clock.arrow.circlepath",
                  color: historySelectedDestinationColor,
                  headerDisclosure: .init(
                    label: isConfigHistoryExpanded ? "Minimize Config History" : "Expand Config History",
                    value: isConfigHistoryExpanded ? "Expanded" : "Collapsed",
                    help: isConfigHistoryExpanded ? "Hide the Config History rows." : "Show the Config History rows.",
                    action: { playControlSound(); isConfigHistoryExpanded.toggle() }, shinyAccessory: true),
                  headerAccessory: {
            HStack(spacing: 6) {
                Text(isConfigHistoryExpanded ? "Minimize" : "Expand")
                ElephantoDisclosureIcon(expanded: isConfigHistoryExpanded, pointsUpWhenExpanded: true)
            }
            .modifier(ElephantoUtilityActionAppearance(tint: blue, shinyHoverMarker: "history-config-disclosure-hover"))
            .allowsHitTesting(false).accessibilityHidden(true)
            .background(NativeLayoutMarker("history-config-disclosure-layout"))
        }) {
            if isConfigHistoryExpanded {
                VStack(spacing: 8) {
                    if controller.selectedScheduleUsesArchives {
                        historyTableRow(run: "Next \(historySelectedDestinationRole) \(controller.selectedScheduleArchiveHistoryLabel.lowercased())",
                                        detail: historyNextArchiveDetail,
                                        status: historyNextArchiveStatus, size: "—",
                                        when: historyNextArchiveWhen, color: historySelectedDestinationColor,
                                        archiveProtection: historyArchiveRefreshProtection)
                        historyTableRow(run: "Last \(historySelectedDestinationRole) \(controller.selectedScheduleArchiveHistoryLabel.lowercased())",
                                        detail: historyLastArchivePath,
                                        status: historyLastArchiveStatus,
                                        size: historySelectedDestinationState?.lastArchiveSize ?? controller.lastBackupArchiveSize,
                                        when: historyLastArchiveWhen,
                                        color: historySelectedDestinationColor)
                    }
                    historyTableRow(run: "\(historySelectedDestinationRole) backup folder",
                                    detail: historySelectedDestinationTarget,
                                    status: "Configured",
                                    sizeView: AnyView(BackupFolderSizeValue(path: historySelectedDestinationTarget,
                                        completedAt: historySelectedDestinationCompletionDate)),
                                    when: historyConfigurationWhen,
                                    color: historySelectedDestinationColor)
                    historyTableRow(run: "Schedule", detail: controller.selectedScheduleSource,
                                    status: controller.scheduleSummary, size: "—",
                                    when: historyConfigurationWhen,
                                    color: syncStatusPresentation.color)
                }
                .padding(ElephantoSectionMetrics.inset)
            }
        }
    }

    var historyLastArchivePath: String {
        guard controller.selectedScheduleUsesArchives else { return "Not enabled" }
        if let path = historySelectedDestinationState?.lastArchivePath { return path }
        return historySelectedDestinationState?.lastArchive == nil
            ? "No archive recorded" : "Archive location unavailable"
    }

    @ViewBuilder
    var historyPreviousPathsGroup: some View {
        if !historyPreviousDestinationStates.isEmpty {
            listGroup(title: "Previous Elephantos paths", systemImage: "clock.arrow.circlepath", color: blue,
                      headerDisclosure: .init(
                        label: isPreviousPathsExpanded ? "Minimize Previous Elephantos paths" : "Expand Previous Elephantos paths",
                        value: isPreviousPathsExpanded ? "Expanded" : "Collapsed",
                        help: "Show or hide former destinations with their original roles.",
                        action: { playControlSound(); isPreviousPathsExpanded.toggle() }, shinyAccessory: true),
                      headerAccessory: {
                HStack(spacing: 6) {
                    Text(isPreviousPathsExpanded ? "Minimize" : "Expand")
                    ElephantoDisclosureIcon(expanded: isPreviousPathsExpanded, pointsUpWhenExpanded: true)
                }
                .modifier(ElephantoUtilityActionAppearance(tint: blue, shinyHoverMarker: "history-previous-paths-disclosure-hover"))
                .allowsHitTesting(false).accessibilityHidden(true)
                .background(NativeLayoutMarker("history-previous-paths-disclosure-layout"))
            }) {
                if isPreviousPathsExpanded {
                    VStack(spacing: 8) {
                        ForEach(historyPreviousDestinationStates) { previous in
                            historyTableRow(run: "Previous Elephanto Backup Folder", detail: previous.target,
                                status: historyPreviousPathStatus(previous), size: "—", when: "—",
                                color: previous.role.contains("Secondary") ? teal : primaryRoleColor)
                        }
                    }
                    .padding(ElephantoSectionMetrics.inset)
                }
            }
        }
    }

    func historyPreviousPathStatus(_ previous: BackupController.DestinationBackupState) -> String {
        let role = previous.role.contains("Secondary") ? "Secondary" : "Primary"
        let date = previous.retiredAt.map { BackupTimeDisplay.dateTime($0, format: hourFormat) }
            ?? "Date not recorded"
        return "Last \(role) Elephanto [\(date)]"
    }

    var historyLastArchiveStatus: String {
        Self.lastArchiveStatus(
            archivesEnabled: controller.selectedScheduleUsesArchives,
            lastRunSummary: historySelectedDestinationState?.lastArchive == nil
                ? "No run recorded"
                : destinationStateDate(historySelectedDestinationState?.lastArchive)
        )
    }

    var historyLastArchiveWhen: String {
        guard controller.selectedScheduleUsesArchives,
              let date = historySelectedDestinationState?.lastArchive else { return "—" }
        return BackupTimeDisplay.dateTime(date, format: hourFormat)
    }

    var historyNextArchiveStatus: String {
        guard historySelectedDestinationState?.isCurrent != false else { return "Destination removed" }
        let presentation = controller.archivalStatus(for: historySelectedDestinationState)
        guard presentation.phase == .scheduled else { return presentation.title }
        // Readiness means the folders and controls are available. It does not
        // establish that an archival job or a future occurrence is installed.
        return Self.nextArchiveStatus(archivesEnabled: controller.selectedScheduleUsesArchives,
            isStopped: controller.selectedScheduleIsStopped, isPaused: controller.selectedScheduleIsPaused,
            nextArchiveDate: controller.selectedScheduleNextArchiveDate)
    }

    var historyNextArchiveDetail: String {
        guard historySelectedDestinationState?.isCurrent != false else { return "This destination is no longer active." }
        let presentation = controller.archivalStatus(for: historySelectedDestinationState)
        if presentation.phase == .scheduled {
            return controller.selectedScheduleNextArchiveDate == nil
                ? "No upcoming archive is scheduled."
                : "Scheduled for \(historySelectedDestinationRole)"
        }
        return presentation.detail.isEmpty ? "Configured for \(historySelectedDestinationRole)" : presentation.detail
    }

    static func lastArchiveStatus(archivesEnabled: Bool, lastRunSummary: String) -> String {
        guard archivesEnabled else { return "Not enabled" }
        return lastRunSummary == "No run recorded" ? "No run recorded" : "Completed"
    }

    static func nextArchiveStatus(archivesEnabled: Bool, isStopped: Bool,
                                  isPaused: Bool, nextArchiveDate: Date?) -> String {
        guard archivesEnabled else { return "Not enabled" }
        if isStopped { return "Stopped" }
        if isPaused && nextArchiveDate == nil { return "Paused" }
        return nextArchiveDate == nil ? "No run scheduled" : "Scheduled"
    }

    var historyNextArchiveWhen: String {
        guard historySelectedDestinationState?.isCurrent != false else { return "—" }
        guard let date = controller.selectedScheduleNextArchiveDate else { return "—" }
        return BackupTimeDisplay.dateTime(date, format: hourFormat)
    }

    var historyConfigurationWhen: String {
        if historySelectedDestinationState?.isCurrent == false,
           let lane = historySnapshot?.activities.first(where: { $0.id == historySelectedDestinationState?.id }) {
            return BackupTimeDisplay.dateTime(lane.introducedAt, format: hourFormat)
        }
        guard let date = controller.selectedScheduleConfigurationDate else { return "Not recorded" }
        return BackupTimeDisplay.dateTime(date, format: hourFormat)
    }

    var historyCopiedActivity: SyncHistoryCopiedActivity {
        historySnapshot?.copiedActivityByDestination[historySelectedDestinationState?.id ?? ""] ?? .init()
    }

    var activityTimelineGroup: some View {
        listGroup(
            title: "\(historySelectedDestinationRole) Activity Timeline",
            systemImage: "list.bullet.rectangle.portrait.fill",
            color: historySelectedDestinationColor,
            headerDisclosure: .init(
                label: isActivityTimelineExpanded ? "Minimize Activity Timeline" : "Expand Activity Timeline",
                value: isActivityTimelineExpanded ? "Expanded" : "Collapsed",
                help: isActivityTimelineExpanded ? "Hide the Activity Timeline." : "Show the Activity Timeline.",
                action: { playControlSound(); isActivityTimelineExpanded.toggle() }, shinyAccessory: true),
            headerAccessory: {
                HStack(spacing: 6) {
                    Text(isActivityTimelineExpanded ? "Minimize" : "Expand")
                    ElephantoDisclosureIcon(expanded: isActivityTimelineExpanded, pointsUpWhenExpanded: true)
                }
                .modifier(ElephantoUtilityActionAppearance(tint: blue, shinyHoverMarker: "history-activity-disclosure-hover"))
                .allowsHitTesting(false).accessibilityHidden(true)
                .background(NativeLayoutMarker("history-activity-disclosure-layout"))
            }
        ) {
            if isActivityTimelineExpanded {
                HStack {
                    Spacer(minLength: 0)
                    activityTimelineHeaderControls
                        .background(NativeLayoutMarker("history-activity-controls").allowsHitTesting(false))
                }
                .padding(.horizontal, ElephantoSectionMetrics.inset)
                .frame(minHeight: 44)
                .background(NativeLayoutMarker("history-activity-toolbar").allowsHitTesting(false))
                listDivider
                activityTimelineHeader
                if historySnapshot == nil {
                    Text("Reading saved activity…").foregroundStyle(ElephantoSecondaryText()).padding(16)
                } else if historyActivityEvents.isEmpty {
                    listDivider
                    HStack {
                        Text("No schedule actions recorded yet")
                            .foregroundStyle(ElephantoSecondaryText())
                        Spacer()
                    Text("New activity will appear here")
                            .font(.body)
                            .foregroundStyle(ElephantoSecondaryText())
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 54)
                } else if activityTimelineDays.isEmpty {
                    listDivider
                    HistoryFilteredActivityEmptyState(tint: historySelectedDestinationColor) {
                        playControlSound()
                        activityFilters.removeAll()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                } else {
                    ForEach(activityTimelineDays) { day in
                        activityTimelineDayGroup(day)
                    }
                }
            }
        }
        .onAppear {
            isActivityTimelineExpanded = historyTimelineRequest != nil
            isConfigHistoryExpanded = false
            isPreviousPathsExpanded = false
            expandedActivityDays.removeAll()
            visibleActivityEventCounts.removeAll()
            expandedHistoryIncidents.removeAll()
            visibleHistoryAttemptCounts.removeAll()
        }
        .onChange(of: controller.selectedScheduleID) { _ in
            activityFilters.removeAll()
            expandedActivityDays.removeAll()
            visibleActivityEventCounts.removeAll()
            expandedHistoryIncidents.removeAll()
            visibleHistoryAttemptCounts.removeAll()
            isActivityTimelineExpanded = notificationTimelineNavigationIsPending
            isConfigHistoryExpanded = false
            isPreviousPathsExpanded = false
        }
        .onChange(of: historySelectedDestinationIndex) { _ in
            activityFilters.removeAll()
            expandedActivityDays.removeAll()
            visibleActivityEventCounts.removeAll()
            expandedHistoryIncidents.removeAll()
            visibleHistoryAttemptCounts.removeAll()
        }
        .onChange(of: activityFilters) { _ in
            expandedActivityDays.removeAll()
            visibleActivityEventCounts.removeAll()
            expandedHistoryIncidents.removeAll()
            visibleHistoryAttemptCounts.removeAll()
        }
    }

    var activityTimelineDays: [ElephantoActivityDay] {
        historyTimelineCache.days(events: historyActivityEvents, filters: activityFilters, grouping: activityGrouping)
    }

    var historyActivityEvents: [ElephantoActivityEvent] {
        let key = "\(controller.selectedScheduleID ?? "")|\(controller.dashboardDataRevision)|\(historySelectedDestinationIndex)"
        return historyTimelineCache.events(key: key + "|\(historyData.generation)", fallback: []) {
        let lanes = historySnapshot?.activities ?? []
        guard let selected = lanes.first(where: { $0.id == historySelectedDestinationState?.id }) else {
            return []
        }
        // Current roles show their complete source-ID history across path changes.
        // A historical location remains available as a narrower filter.
        let secondary = selected.isSecondary
        let visibleLanes = selected.retiredAt == nil ? lanes.filter { $0.isSecondary == secondary } : [selected]
        var seen = Set<String>()
        return visibleLanes
            .flatMap { lane in lane.events.map { event in
                ElephantoHistoryPresentation.timelineEvent(event, destination: lane.eventDestinations[event.id] ?? lane.target)
            } }.filter { seen.insert($0.id).inserted }
            .sorted { $0.date > $1.date }
        }
    }

    var historyActivityPalette: HistoryInteractionPalette {
        .init(theme: accentTheme, scheme: colorScheme, legacy: blue)
    }

    var activityTimelineFilterMenu: some View {
        KeyboardMultiSelectMenu(selection: $activityFilters, emptySelection: []) { filters in
            KeyboardToggle(isOn: Binding(
                get: { filters.wrappedValue.isEmpty },
                set: { isOn in
                    guard isOn else { return }
                    filters.wrappedValue = Self.activityFilterSelection(
                        current: filters.wrappedValue,
                        requested: .all,
                        playSound: playControlSound
                    )
                }
            )) {
                Label(ElephantoActivityFilter.all.title, systemImage: ElephantoActivityFilter.all.icon)
            }
            .elephantoNativeControlGlass()
            .keyboardControlLabel(ElephantoActivityFilter.all.title)
            Divider()
            ForEach(ElephantoActivityFilter.allCases.filter { $0 != .all }) { filter in
                KeyboardToggle(isOn: Binding(
                    get: { filters.wrappedValue.contains(filter) },
                    set: { _ in
                        filters.wrappedValue = Self.activityFilterSelection(
                            current: filters.wrappedValue,
                            requested: filter,
                            playSound: playControlSound
                        )
                    }
                )) {
                    Label(filter.title, systemImage: filter.icon)
                }
                .elephantoNativeControlGlass()
                .keyboardControlLabel(filter.title)
            }
        } label: {
            Label(activityTimelineFilterTitle, systemImage: activityTimelineFilterIcon)
                .lineLimit(1)
                .foregroundStyle(ElephantoAccentActionText())
        }
        .menuStyle(.borderlessButton)
        .elephantoKeyboardFocusable()
        .fixedSize()
        .quickHelp("Filter Activity Timeline entries.")
        .keyboardControlLabel("Filter Activity Timeline")
    }

    var activityTimelineFilterTitle: String {
        if activityFilters.isEmpty { return ElephantoActivityFilter.all.title }
        if let onlyFilter = activityFilters.first, activityFilters.count == 1 { return onlyFilter.title }
        return "\(activityFilters.count) Filters"
    }

    var activityTimelineFilterIcon: String {
        if let onlyFilter = activityFilters.first, activityFilters.count == 1 { return onlyFilter.icon }
        return ElephantoActivityFilter.all.icon
    }

    var activityTimelineHeaderControls: some View {
        HStack(spacing: 10) {
            activityTimelineFilterMenu
            ElephantoSectionDivider()
                .frame(height: 16)
            KeyboardButton {
                expandedActivityDays = Self.activityDayExpansion(
                    visibleDates: activityTimelineDays.map(\.date),
                    expandedDates: expandedActivityDays,
                    expand: true,
                    playSound: playControlSound
                )
            } label: {
                ElephantoIconLabel(title: "Show All", systemImage: "plus.square")
            }
            .buttonStyle(ElephantoUtilityButtonStyle(tint: blue))
            .elephantoKeyboardFocusable()
            .fixedSize()
            .disabled(activityTimelineDays.isEmpty || activityTimelineAllDaysExpanded)
            .quickHelp("Expand every visible activity date.")
            .keyboardControlLabel("Show all activity dates")
            KeyboardButton {
                expandedActivityDays = Self.activityDayExpansion(
                    visibleDates: activityTimelineDays.map(\.date),
                    expandedDates: expandedActivityDays,
                    expand: false,
                    playSound: playControlSound
                )
            } label: {
                ElephantoIconLabel(title: "Hide All", systemImage: "minus.square")
            }
            .buttonStyle(ElephantoUtilityButtonStyle(tint: blue))
            .elephantoKeyboardFocusable()
            .fixedSize()
            .disabled(activityTimelineDays.isEmpty || !activityTimelineHasExpandedDays)
            .quickHelp("Collapse every visible activity date.")
            .keyboardControlLabel("Hide all activity dates")
        }
    }

    var activityTimelineHasExpandedDays: Bool {
        activityTimelineDays.contains { expandedActivityDays.contains($0.date) }
    }

    var activityTimelineAllDaysExpanded: Bool {
        !activityTimelineDays.isEmpty
            && activityTimelineDays.allSatisfy { expandedActivityDays.contains($0.date) }
    }

    static func activityDayExpansion(
        visibleDates: [Date],
        expandedDates: Set<Date>,
        expand: Bool,
        playSound: () -> Void = {}
    ) -> Set<Date> {
        playSound()
        let visible = Set(visibleDates)
        return expand ? expandedDates.union(visible) : expandedDates.subtracting(visible)
    }

    static func activityFilterSelection(
        current: Set<ElephantoActivityFilter>,
        requested: ElephantoActivityFilter,
        playSound: () -> Void
    ) -> Set<ElephantoActivityFilter> {
        if requested == .all {
            guard !current.isEmpty else { return current }
            playSound()
            return []
        }
        playSound()
        var selection = current
        if !selection.insert(requested).inserted {
            selection.remove(requested)
        }
        return selection
    }

    func activityTimelineDayGroup(_ day: ElephantoActivityDay) -> some View {
        let rows = historyTimelineCache.rows(for: day.date, days: activityTimelineDays, allEvents: historyActivityEvents)
        let failures = rows.filter { $0.event.kind == .backupFailed }
        let attempts = failures.reduce(0) { $0 + $1.events.count }
        let ordinary = rows.count - failures.count
        let summary = [failures.isEmpty ? nil : "\(failures.count) issue\(failures.count == 1 ? "" : "s") · \(attempts) attempt\(attempts == 1 ? "" : "s")",
                       ordinary == 0 ? nil : "\(ordinary) event\(ordinary == 1 ? "" : "s")"].compactMap { $0 }.joined(separator: " · ")
        return VStack(spacing: 0) {
            listDivider
            KeyboardButton {
                playControlSound()
                if expandedActivityDays.contains(day.date) {
                    expandedActivityDays.remove(day.date)
                } else {
                    expandedActivityDays.insert(day.date)
                }
            } label: {
                SyncHistoryDateHeader(date: day.date, fileCount: 0,
                    eventCount: day.events.count, sizeLabel: historyCopiedActivity.historyDayLabel(on: day.date, recordedActivity: day.events.contains(where: SyncHistoryCopiedActivity.isTransferEvent)),
                    isExpanded: expandedActivityDays.contains(day.date), eventSummary: summary,
                    highlightsOnHover: true)
                .contentShape(Rectangle())
            }
            .customHoverHighlight().buttonStyle(.plain)
            .elephantoKeyboardFocusable()
            .padding(.horizontal, 12).padding(.vertical, 5)
            .keyboardControlLabel(
                "\(day.date.formatted(date: .long, time: .omitted)), \(day.events.count) activities"
            )
            .accessibilityValue((expandedActivityDays.contains(day.date) ? "Expanded" : "Collapsed") + ", " +
                historyCopiedActivity.historyDayLabel(on: day.date,
                    recordedActivity: day.events.contains(where: SyncHistoryCopiedActivity.isTransferEvent)))
            .overlay(NativeLayoutMarker("history-activity-date-" + String(day.date.timeIntervalSince1970))
                .allowsHitTesting(false))

            if expandedActivityDays.contains(day.date) {
                let count = visibleActivityEventCounts[day.date] ?? 30
                ForEach(Array(rows.prefix(count))) { row in
                    listDivider
                    activityTimelineIncident(row)
                }
                if rows.count > count {
                    listDivider
                    KeyboardButton {
                        visibleActivityEventCounts[day.date] = count + 30
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "chevron.down.circle.fill")
                            Text("Show \(min(30, rows.count - count)) more events").fontWeight(.semibold)
                            Spacer()
                            Text("\(min(count, rows.count)) of \(rows.count)").monospacedDigit()
                                .elephantoOdometer(Double(min(count, rows.count)))
                        }.font(.system(size: 12)).padding(12)
                            .elephantoBalancedGlass(tint: historyActivityPalette.fill, radius: 9, surface: .control)
                            .background(historyActivityPalette.fill.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(.plain).foregroundStyle(ElephantoReadableTint(historyActivityPalette.ink))
                        .elephantoKeyboardFocusable()
                        .keyboardControlLabel("Show more activity events for " + day.date.formatted(date: .long, time: .omitted))
                        .padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
        }
    }

    func activityTimelineIncident(_ row: ElephantoActivityHistory.IncidentRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            activityTimelineRow(row.event)
            if row.events.count > 1 {
                KeyboardButton {
                    if !expandedHistoryIncidents.insert(row.id).inserted { expandedHistoryIncidents.remove(row.id) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expandedHistoryIncidents.contains(row.id) ? "chevron.up" : "chevron.down")
                            .elephantoRowAdornment()
                        Text("\(row.events.count) attempts").fontWeight(.semibold)
                        Text("· " + BackupTimeDisplay.time(row.events.last!.date, format: hourFormat)
                             + " – " + BackupTimeDisplay.time(row.event.date, format: hourFormat))
                    }.font(.system(size: 11)).padding(.horizontal, 10).padding(.vertical, 7)
                        .background(Color.orange.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                }.elephantoPlainGlassButton(radius: 16).elephantoKeyboardFocusable()
                    .elephantoClickableShape(cornerRadius: .infinity)
                    .keyboardControlLabel((expandedHistoryIncidents.contains(row.id) ? "Hide" : "Show") + " repeated History attempts " + row.id)
                    .accessibilityValue("\(row.events.count) attempts, " + (expandedHistoryIncidents.contains(row.id) ? "Expanded" : "Collapsed"))
                    .padding(.leading, 58).padding(.bottom, 8)
                if expandedHistoryIncidents.contains(row.id) {
                    let shown = visibleHistoryAttemptCounts[row.id] ?? 10
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Recorded attempts").font(.system(size: 11, weight: .semibold))
                        ForEach(Array(row.events.prefix(shown))) { event in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(event.date.formatted(date: .abbreviated, time: .standard)).fontWeight(.medium)
                                activityDetail(event).textSelection(.enabled)
                            }.font(.system(size: 11))
                            Divider()
                        }
                        if row.events.count > shown {
                            HistoryMoreAttemptsButton(shown: shown, total: row.events.count,
                                controlLabel: "Show more History attempts " + row.id) {
                                visibleHistoryAttemptCounts[row.id] = shown + 10
                            }
                        }
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
                        .padding(.leading, 58).padding(.trailing, 16).padding(.bottom, 10)
                }
            }
        }
    }

    var activityTimelineHeader: some View {
        HStack(spacing: 12) {
            Text("ACTION")
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Text("WHEN")
                Spacer(minLength: 8)
                Text("SIZE")
            }.frame(width: historyWhenColumnWidth, alignment: .trailing)
        }
        .font(.subheadline.weight(.bold))
        .foregroundStyle(ElephantoSecondaryText())
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 38)
        .elephantoBalancedGlass(surface: .band)
        .background { Rectangle().fill(historyInsetBackground) }
    }

    func activityTimelineRow(_ event: ElephantoActivityEvent) -> some View {
        HStack(alignment: .top, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle().fill(activityColor(for: event.kind).opacity(0.14))
                    Image(systemName: activitySymbol(for: event.kind)).elephantoIconHoverFeedback()
                        .font(.caption.weight(.bold))
                        .foregroundStyle(activityColor(for: event.kind))
                }
                .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(event.title).fontWeight(.semibold)
                    activityDetail(event)
                        .font(.body)
                        .foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                    if event.kind == .backupFailed {
                        KeyboardButton("Open logs", systemImage: "doc.text.magnifyingglass") {
                            playControlSound()
                            controller.openLogs(target: historySelectedDestinationState?.isCurrent == true
                                ? historySelectedDestinationTarget : nil)
                        }.elephantoKeyboardFocusable().controlSize(.small)
                            .keyboardControlLabel("Open logs for " + event.title)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .top, spacing: 12) {
                Text((activityGrouping == .date ? "" : event.date.formatted(.dateTime.month(.abbreviated).day()) + "\n") + BackupTimeDisplay.time(event.date, format: hourFormat))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if SyncHistoryCopiedActivity.isTransferEvent(event) {
                    let sizeLabel = (historyCopiedActivity.eventSizes[event.id] ?? .init()).label
                    Text(sizeLabel)
                        .accessibilityLabel((event.kind == .backupRefreshSucceeded ? "Archive size: " : "Copied size: ") + sizeLabel)
                        .fontWeight(.medium).multilineTextAlignment(.trailing)
                        .frame(width: 95, alignment: .trailing)
                        .quickHelp(event.kind == .backupRefreshSucceeded ? "Recorded archive file size. Archive bytes are separate from the daily copied total." : "Recorded bytes copied by this run. Missing historical sizes are not guessed.")
                        .background(NativeLayoutMarker("history-activity-size-" + event.id))
                }
            }
            .font(.body).foregroundStyle(ElephantoSecondaryText()).monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: historyWhenColumnWidth, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 62)
        .background(NativeLayoutMarker("history-activity-event-" + event.id))
    }

    @ViewBuilder
    func activityDetail(_ event: ElephantoActivityEvent) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(ElephantoHistoryPresentation.activityDetailLines(event.detail).enumerated()), id: \.offset) { _, line in
                if let url = ElephantoHistoryPresentation.activityPathURL(for: line.original, event: event) {
                    let destination = line.original.hasPrefix("Destination: ")
                    HistoryActivityPathLink(text: activityDetailText(line.original, display: line.display), url: url, destination: destination,
                        tint: destination ? historySelectedDestinationColor : blue) {
                        playControlSound()
                        controller.openActivityHistoryPath(url)
                    }
                } else {
                    Text(activityDetailText(line.original.isEmpty ? " " : line.original,
                        display: line.display.isEmpty ? " " : line.display))
                }
            }
        }
    }

    /// Keep recorded filenames and destinations distinct and readable.
    func activityDetailText(_ detail: String, display: String? = nil) -> AttributedString {
        let lines = detail.components(separatedBy: "\n")
        let displayed = (display ?? detail).components(separatedBy: "\n")
        var result = AttributedString()
        for (index, line) in lines.enumerated() {
            var part = AttributedString(index < displayed.count ? displayed[index] : line)
            if ["Mirrored: ", "Removed: ", "Failed: "].contains(where: line.hasPrefix) {
                part.foregroundColor = ElephantoReadableTint.color(blue, for: colorScheme)
                part.font = .body.weight(.medium)
            } else if line.hasPrefix("Destination: ") {
                part.foregroundColor = ElephantoReadableTint.color(historySelectedDestinationColor, for: colorScheme)
                part.font = .body.weight(.medium)
            }
            result += part
            if index < lines.count - 1 { result += AttributedString("\n") }
        }
        return result
    }

    func activitySymbol(for kind: ElephantoActivityEvent.Kind) -> String {
        switch kind {
        case .scheduleCreated: "calendar.badge.plus"
        case .scheduleModified: "calendar.badge.clock"
        case .archivalEnabled: "archivebox.fill"
        case .archivalDisabled: "archivebox"
        case .archiveUnchanged, .archiveNotNeeded: "equal.circle"
        case .skipScheduled, .automaticRunSkipped: "forward.end.fill"
        case .automaticRunDelayed: "clock.badge.exclamationmark"
        case .automaticRunResumed: "play.circle.fill"
        case .skipCancelled: "arrow.uturn.backward"
        case .schedulePaused, .elephantoPaused: "pause.fill"
        case .scheduleResumed, .scheduleAutoResumed, .elephantoResumed: "play.fill"
        case .scheduleStopped: "stop.fill"
        case .scheduleAutoStopped: "stop.circle.fill"
        case .scheduleReactivated: "play.circle.fill"
        case .scheduleRemoved: "trash.fill"
        case .sourceUnavailable: "folder.badge.questionmark"
        case .sourceRecovered: "arrow.clockwise"
        case .destinationUnavailable: "externaldrive.badge.questionmark"
        case .destinationRecovered: "arrow.clockwise"
        case .manualBackupSucceeded, .dailySyncSucceeded, .backupRefreshSucceeded: "checkmark"
        case .sourceAccessDenied, .destinationAccessDenied: "lock.fill"
        case .sourceAccessRestored, .destinationAccessRestored: "lock.open.fill"
        case .backupFailed: "exclamationmark"
        case .backupRetryRequested: "arrow.clockwise"
        case .manualBackupCancelled, .archiveRetryCancelled: "xmark.circle"
        }
    }

    func activityColor(for kind: ElephantoActivityEvent.Kind) -> Color {
        switch kind {
        case .scheduleStopped, .scheduleAutoStopped, .scheduleRemoved, .sourceUnavailable,
             .destinationUnavailable, .backupFailed: .red
        case .schedulePaused, .elephantoPaused, .skipScheduled, .automaticRunSkipped, .automaticRunDelayed, .archivalDisabled, .sourceAccessDenied, .destinationAccessDenied: .orange
        case .scheduleResumed, .elephantoResumed, .scheduleAutoResumed, .scheduleReactivated, .automaticRunResumed,
             .manualBackupSucceeded, .dailySyncSucceeded, .backupRefreshSucceeded,
             .archivalEnabled, .sourceRecovered, .destinationRecovered, .sourceAccessRestored, .destinationAccessRestored: .green
        case .scheduleCreated, .scheduleModified, .skipCancelled, .backupRetryRequested, .archiveUnchanged, .archiveNotNeeded: blue
        case .manualBackupCancelled, .archiveRetryCancelled: .secondary
        }
    }

    func historyTableRow(run: String, detail: String, status: String, size: String, when: String,
                         color: Color, archiveProtection: ArchiveRefreshProtectionStatus? = nil) -> some View {
        historyTableRow(run: run, detail: detail, status: status,
                        sizeView: AnyView(Text(size).foregroundStyle(.primary)), when: when,
                        color: color, showsSize: size != "—" && size != "No archive recorded",
                        archiveProtection: archiveProtection)
    }

    func historyTableRow(run: String, detail: String, status: String,
                         sizeView: AnyView, when: String, color: Color,
                         showsSize: Bool = true,
                         archiveProtection: ArchiveRefreshProtectionStatus? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            historyRunLabel(run: run, detail: detail, status: status, color: color,
                            archiveProtection: archiveProtection)
            if when != "—" || showsSize {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if when != "—" {
                        HStack(spacing: 5) {
                            Image(systemName: "clock").elephantoIconHoverFeedback()
                                .accessibilityHidden(true)
                            Text(when)
                        }
                        .foregroundStyle(ElephantoSecondaryText())
                    }
                    Spacer(minLength: 8)
                    if showsSize {
                        Text("Size").foregroundStyle(ElephantoSecondaryText())
                        sizeView.foregroundStyle(.primary)
                    }
                }
                .padding(.leading, 20)
            }
        }
        .font(.system(size: 12))
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .elephantoBalancedGlass(tint: color, radius: 11, surface: .badge)
        .background(color.opacity(colorScheme == .dark ? 0.11 : 0.055),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(color.opacity(0.16), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    func historyRunLabel(run: String, detail: String, status: String, color: Color,
                         archiveProtection: ArchiveRefreshProtectionStatus? = nil) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(run)
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)
                    if let archiveProtection {
                        ArchiveRefreshProtectionIcon(status: archiveProtection, hoverFeedback: true)
                            .foregroundStyle(ElephantoReadableTint(color))
                    }
                    Spacer(minLength: 12)
                    Text(status)
                        .fontWeight(.semibold)
                        .foregroundStyle(ElephantoReadableTint(color))
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if detail.hasPrefix("/") {
                    HistoryConfigPathLink(path: detail, tint: color) {
                        controller.openConfigHistoryPath(detail)
                    }
                } else {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(ElephantoSecondaryText())
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .truncationMode(.middle)
                        .quickHelp(detail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var historyWhenColumnWidth: CGFloat { 230 }

}

/// Scope feedback to opacity so changing card height never interpolates child positions.
private struct DestinationSelectionOpacity: ViewModifier {
    let opacity: Double
    private var motion = ElephantoMotion()
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.animation(motion.feedback) { view in view.opacity(opacity) }
        } else {
            content.opacity(opacity)
        }
    }
}

/// One destination row controls every destination-aware surface that follows it.
/// History and Dashboard share this view so their selection behavior cannot drift.
struct DestinationStatusSelectionRows: View {
    let states: [BackupController.DestinationBackupState]
    @Binding var selection: Int
    let primaryColor: Color
    let secondaryColor: Color
    let hourFormat: String
    var archivesEnabled = true
    var compact = false
    var stacked = false
    var subduedSurfaces = false
    var unifiedMetrics = false
    var includesAttentionInFailureNotice = false
    var horizontalInset: CGFloat = 11
    var bottomInset: CGFloat = 11
    var syncMode: BackupSyncMode = .snapshot
    var nextArchiveRun: ((BackupController.DestinationBackupState) -> String)? = nil
    var nextArchiveProtection: ArchiveRefreshProtectionStatus? = nil
    var playSound: () -> Void = {}
    var openFolder: ((String, String) -> Void)? = nil
    var detail: ((Int, BackupController.DestinationBackupState) -> AnyView)? = nil
    @Environment(\.colorScheme) private var colorScheme

    private var motion = ElephantoMotion()

    @ViewBuilder var body: some View {
        if stacked {
            VStack(spacing: 6) {
                ForEach(Array(states.enumerated()), id: \.element.id) { index, state in
                    destinationStackedRow(index: index, state: state)
                }
            }
            .padding(.top, 11)
            .padding(.bottom, bottomInset)
            .padding(.horizontal, horizontalInset)
        } else if compact && states.count > 1 && states.count <= 2 {
            HStack(spacing: 0) {
                ForEach(Array(states.enumerated()), id: \.element.id) { index, state in
                    if index > 0 {
                        Rectangle()
                            .fill(Color.primary.opacity(0.12))
                            .frame(width: 1)
                            .accessibilityHidden(true)
                    }
                    destinationColumn(index: index, state: state)
                }
            }
        } else {
            VStack(spacing: 0) {
                ForEach(Array(states.enumerated()), id: \.element.id) { index, state in
                    if index > 0 { ElephantoSectionDivider() }
                    destinationRow(index: index, state: state)
                }
            }
        }
    }

    private func verificationLabel(_ text: String) -> some View {
        HStack(spacing: 5) {
            if text == "Needs attention" {
                Image(systemName: "exclamationmark.triangle.fill")
                    .elephantoIconHoverFeedback()
                    .accessibilityHidden(true)
            }
            Text(text)
        }
    }

    private func destinationStackedRow(index: Int, state: BackupController.DestinationBackupState) -> some View {
        let accent = ElephantoDestinationLabel.isSecondary(index: index, role: state.role) ? secondaryColor : primaryColor
        let selected = safeSelection == index
        let selectedFill = colorScheme == .dark ? (subduedSurfaces ? 0.09 : 0.13) : (subduedSurfaces ? 0.04 : 0.055)
        let unselectedFill = colorScheme == .dark ? (subduedSurfaces ? 0.035 : 0.05) : (subduedSurfaces ? 0.015 : 0.025)
        let title = destinationTitle(index: index, state: state)
        return VStack(alignment: .leading, spacing: 5) {
            KeyboardButton { select(index) } label: {
                HStack(spacing: 7) {
                    ElephantoDestinationIcon(color: accent, secondary: ElephantoDestinationLabel.isSecondary(index: index, role: state.role), healthy: state.showsHealthyPulse)
                    Text(title).font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(accent).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    ZStack {
                        Image(systemName: "circle")
                            .modifier(DestinationSelectionOpacity(opacity: selected ? 0 : 1))
                        Image(systemName: "checkmark.circle.fill")
                            .modifier(DestinationSelectionOpacity(opacity: selected ? 1 : 0))
                    }.font(.caption).foregroundStyle(accent)
                }
                .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).elephantoKeyboardFocusable()
            .accessibilityAddTraits(selected ? .isSelected : [])
            .keyboardControlLabel("Show " + title + " details")
            .quickHelp("Show the status, history, and activity for " + state.target + ".")

            VStack(alignment: .leading, spacing: 5) {
                if let openFolder {
                    FinderFolderLink(path: state.target, title: title, tint: accent) {
                        openFolder(state.target, title)
                    }
                } else {
                    FolderPathBreadcrumbLabel(path: state.target, title: title, tint: accent)
                        .font(.system(size: 12)).foregroundStyle(ElephantoSecondaryText())
                        .lineLimit(1).truncationMode(.middle).quickHelp(state.target)
                }
                if safeSelection == index {
                if unifiedMetrics {
                    ElephantoSectionDivider().padding(.vertical, 4)
                        .background(NativeLayoutMarker("destination-metrics-separator-" + state.id))
                }
                destinationMetrics(state: state, accent: accent)
                }
                let attentionInNotice = includesAttentionInFailureNotice && state.recoveryFailure != nil && state.verification == "Needs attention"
                if selected && !attentionInNotice && !state.verification.hasPrefix("Last successful backup") {
                    verificationLabel(state.verification).font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(state.verification == "Needs attention" ? Color.orange : accent)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true).quickHelp(state.verification)
                }
            }
            .padding(.leading, 27)
            if selected, let detail {
                detail(index, state)
                    .padding(.leading, 27)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: selected ? 76 : 64, alignment: .topLeading)
        .elephantoBalancedGlass(tint: accent, radius: 11)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(accent)
            .modifier(DestinationSelectionOpacity(opacity: selected ? selectedFill : unselectedFill)))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(accent, lineWidth: 1)
                .modifier(DestinationSelectionOpacity(opacity: selected
                    ? (subduedSurfaces ? 0.22 : 0.28) : (subduedSurfaces ? 0.08 : 0.12)))
                .allowsHitTesting(false)
        }
        .background(NativeLayoutMarker("destination-status-card-" + state.id))
    }

    private func destinationMetrics(state: BackupController.DestinationBackupState, accent: Color) -> some View {
        let count = (syncMode == .archiveOnly ? 0 : 1) + 1 + (archivesEnabled && nextArchiveRun != nil ? 1 : 0)
        return HStack(alignment: .top, spacing: 14) {
            if syncMode != .archiveOnly {
                compactMetric(syncMode == .live ? "Last Live Sync" : "Last Snapshot Sync",
                    value: state.lastChangedSync.map { displayDate($0) } ?? "Not recorded")
            }
            compactMetric("Last Archive", value: archiveDisplayDate(state.lastArchive),
                protection: archivesEnabled ? state.lastArchiveIsProtected : nil)
            if archivesEnabled, let nextArchiveRun {
                compactMetric("Next Archive Run", value: nextArchiveRun(state), futureProtection: nextArchiveProtection)
            }
        }
        .overlay {
            if unifiedMetrics && count > 1 {
                GeometryReader { geometry in
                    Path { path in
                        for index in 1..<count {
                            let x = (geometry.size.width + 14) * CGFloat(index) / CGFloat(count) - 7
                            path.move(to: CGPoint(x: x, y: 4))
                            path.addLine(to: CGPoint(x: x, y: max(4, geometry.size.height - 4)))
                        }
                    }.stroke(Color.blue.opacity(colorScheme == .dark ? 0.24 : 0.16), lineWidth: 1)
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .padding(unifiedMetrics ? 12 : 0)
        .background(unifiedMetrics ? accent.opacity(colorScheme == .dark ? 0.09 : 0.045) : .clear,
            in: RoundedRectangle(cornerRadius: 10))
        .background(NativeLayoutMarker(unifiedMetrics ? "destination-metrics-strip-" + state.id : "destination-metrics-cards-" + state.id))
    }

    private func destinationColumn(index: Int, state: BackupController.DestinationBackupState) -> some View {
        let accent = ElephantoDestinationLabel.isSecondary(index: index, role: state.role) ? secondaryColor : primaryColor
        return KeyboardButton { select(index) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    ElephantoDestinationIcon(color: accent, secondary: ElephantoDestinationLabel.isSecondary(index: index, role: state.role), healthy: state.showsHealthyPulse)
                    Text(destinationTitle(index: index, state: state))
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(accent)
                    Spacer(minLength: 0)
                    if safeSelection == index {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(accent)
                    }
                }
                FolderPathBreadcrumbLabel(path: state.target, title: destinationTitle(index: index, state: state), tint: accent)
                    .font(.caption2)
                    .foregroundStyle(ElephantoSecondaryText())
                    .lineLimit(1)
                    .truncationMode(.middle)
                if safeSelection == index {
                HStack(spacing: 10) {
                    if syncMode != .archiveOnly { compactMetric(syncMode == .live ? "Last Live Sync" : "Last Snapshot Sync", value: state.lastChangedSync.map { displayDate($0) } ?? "Not recorded") }
                    compactMetric("Archive", value: archiveDisplayDate(state.lastArchive), protection: archivesEnabled ? state.lastArchiveIsProtected : nil)
                    if archivesEnabled, let nextArchiveRun {
                        compactMetric("Next Archive Run", value: nextArchiveRun(state), futureProtection: nextArchiveProtection)
                    }
                }
                }
                verificationLabel(state.verification)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(state.verification == "Needs attention" ? Color.orange : accent)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .quickHelp(state.verification)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
            .elephantoBalancedGlass(tint: accent, surface: .badge)
            .background(destinationFill(accent: accent, selected: safeSelection == index))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .elephantoKeyboardFocusable()
        .accessibilityAddTraits(safeSelection == index ? .isSelected : [])
        .keyboardControlLabel("Show \(destinationTitle(index: index, state: state)) details")
        .accessibilityValue(safeSelection == index ? metricsAccessibilityValue(state) : "")
        .quickHelp("Show the status, history, and activity for \(state.target).")
    }

    private func destinationRow(index: Int, state: BackupController.DestinationBackupState) -> some View {
        let accent = ElephantoDestinationLabel.isSecondary(index: index, role: state.role) ? secondaryColor : primaryColor
        return KeyboardButton { select(index) } label: {
            HStack(alignment: .center, spacing: 12) {
                ElephantoDestinationIcon(color: accent, secondary: ElephantoDestinationLabel.isSecondary(index: index, role: state.role), healthy: state.showsHealthyPulse)
                VStack(alignment: .leading, spacing: 3) {
                    Text(destinationTitle(index: index, state: state))
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    FolderPathBreadcrumbLabel(path: state.target, title: destinationTitle(index: index, state: state), tint: accent)
                        .font(.caption)
                        .foregroundStyle(ElephantoSecondaryText())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if safeSelection == index {
                VStack(alignment: .trailing, spacing: 2) {
                    if syncMode != .archiveOnly { destinationMetric(syncMode == .live ? "Last Live Sync" : "Last Snapshot Sync", value: state.lastChangedSync.map { displayDate($0) } ?? "Not recorded") }
                    destinationMetric("Archive", value: archiveDisplayDate(state.lastArchive), protection: archivesEnabled ? state.lastArchiveIsProtected : nil)
                    if archivesEnabled, let nextArchiveRun {
                        compactMetric("Next Archive Run", value: nextArchiveRun(state), futureProtection: nextArchiveProtection)
                    }
                    verificationLabel(state.verification)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(state.verification == "Needs attention" ? Color.orange : accent)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .quickHelp(state.verification)
                }
                .frame(width: 215, alignment: .trailing)
                }
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
            .elephantoBalancedGlass(tint: accent, surface: .badge)
            .background(destinationFill(accent: accent, selected: safeSelection == index))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .elephantoKeyboardFocusable()
        .accessibilityAddTraits(safeSelection == index ? .isSelected : [])
        .keyboardControlLabel("Show \(destinationTitle(index: index, state: state)) details")
        .accessibilityValue(safeSelection == index ? metricsAccessibilityValue(state) : "")
        .quickHelp("Show the status, history, and activity for \(state.target).")
    }

    private func metricsAccessibilityValue(_ state: BackupController.DestinationBackupState) -> String {
        var values = ["Last Archive: \(archiveDisplayDate(state.lastArchive))"]
        if syncMode != .archiveOnly {
            values.insert("\(syncMode.lastSyncTitle): \(state.lastChangedSync.map { displayDate($0) } ?? "Not recorded")", at: 0)
        }
        if archivesEnabled, let nextArchiveRun { values.append("Next Archive Run: " + nextArchiveRun(state)) }
        return values.joined(separator: ". ")
    }

    private func select(_ index: Int) {
        guard selection != index else { return }
        playSound()
        withAnimation(motion.feedback) {
            selection = index
        }
    }

    private func destinationTitle(index: Int, state: BackupController.DestinationBackupState) -> String {
        let role = state.role.isEmpty ? (index == 0 ? "Primary" : "Secondary") : state.role
        let title = ElephantoDestinationLabel.title(role: role)
        return state.isCurrent ? title : "\(title) (removed)"
    }

    private func destinationFill(accent: Color, selected: Bool) -> Color {
        accent.opacity(selected
            ? (colorScheme == .dark ? 0.20 : 0.105)
            : (colorScheme == .dark ? 0.08 : 0.035))
    }

    private var safeSelection: Int {
        min(max(selection, 0), max(states.count - 1, 0))
    }

    private func displayDate(_ date: Date?) -> String {
        date.map { BackupTimeDisplay.dateTime($0, format: hourFormat) } ?? "No run"
    }

    private func archiveDisplayDate(_ date: Date?) -> String {
        archivesEnabled ? displayDate(date) : "Not enabled"
    }

    private func destinationMetric(_ label: String, value: String, protection: Bool? = nil) -> some View {
        compactMetric(label, value: value, protection: protection)
    }

    private func compactMetric(_ label: String, value: String, protection: Bool? = nil,
                               futureProtection: ArchiveRefreshProtectionStatus? = nil) -> some View {
        let next = label == "Next Archive Run"
        let archive = !next && label.lowercased().contains("archive")
        let tint: Color = archive && protection != true ? .orange : .blue
        let symbol = next ? "calendar.badge.clock" : archive ? "archivebox" : syncMode.icon
        let glyph = Image(systemName: symbol)
            .font(.system(size: unifiedMetrics ? 17 : 12, weight: .semibold))
            .foregroundStyle(ElephantoReadableTint(tint))
            .frame(width: unifiedMetrics ? 24 : 18, height: unifiedMetrics ? 24 : 18)
            .elephantoIconHoverFeedback().accessibilityHidden(true)
        let title = Text(archive ? "Last Archive" : label)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(ElephantoSecondaryText())
            .fixedSize(horizontal: false, vertical: true)
        let recordedValue = Text(value)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(.primary).monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
        let badge = Group {
            if archive, let protected = protection {
                Image(systemName: protected ? "lock.fill" : "lock.open")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ElephantoReadableTint(protected ? .green : .orange))
                    .elephantoIconHoverFeedback()
                    .accessibilityLabel(protected ? "Last archive encrypted" : "Last archive not encrypted")
                    .quickHelp(protected ? "The last archive is encrypted." : "The last archive is not encrypted.")
            }
            if next, let futureProtection {
                ArchiveRefreshProtectionIcon(status: futureProtection)
                    .foregroundStyle(ElephantoReadableTint(futureProtection.protectionEnabled ? .blue : .orange))
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 6) {
                glyph
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) { title; badge }
                    recordedValue
                }
            }.frame(minWidth: 128, maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) { glyph; badge }
                title.lineLimit(2).minimumScaleFactor(0.85)
                recordedValue
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(unifiedMetrics ? 0 : 7)
        .background(unifiedMetrics ? Color.clear : subduedSurfaces
                    ? (colorScheme == .dark ? Color.white.opacity(0.035) : Color.blue.opacity(0.025))
                    : tint.opacity(colorScheme == .dark ? 0.12 : 0.065),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityElement(children: .combine)
        .background(NativeLayoutMarker("destination-metric-" + (archive ? "Last Archive" : label)))
    }

}

struct BackupFolderSizeValue: View {
    let path: String
    var completedAt: Date? = nil
    var tint: Color? = nil
    var accessibilityPrefix: String? = nil
    var measure: @Sendable (URL) -> Int64? = { BackupFolderSizeCalculator.directorySize(at: $0) }
    @State private var measurement: (path: String, bytes: Int64?)?

    private struct MeasurementID: Hashable {
        let path: String
        let completedAt: Date?
    }

    private var result: BackupFolderSizeResult {
        guard !path.isEmpty else { return .unavailable }
        guard let measurement, measurement.path == path else { return .loading }
        return measurement.bytes.map(BackupFolderSizeResult.value) ?? .unavailable
    }

    var body: some View {
        let value = result
        let label = value.label
        Text(label)
            .elephantoOdometer(value.odometerValue)
            .foregroundStyle(tint ?? .primary)
            .accessibilityLabel((accessibilityPrefix.map { $0 + ": " } ?? "") + label)
            .lineLimit(1)
            .task(id: MeasurementID(path: path, completedAt: completedAt)) {
                // Keep a known size through remeasurement only for this folder.
                if let measurement, measurement.path != path || measurement.bytes == nil {
                    self.measurement = nil
                }
                guard !path.isEmpty else { return }
                let worker = Task.detached(priority: .utility) {
                    measure(URL(fileURLWithPath: path))
                }
                let size = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled else { return }
                measurement = (path, size)
            }
    }
}

private enum BackupFolderSizeResult {
    case loading
    case unavailable
    case value(Int64)

    var odometerValue: Double? {
        if case .value(let bytes) = self { return Double(bytes) }
        return nil
    }

    var label: String {
        switch self {
        case .loading: "Calculating…"
        case .unavailable: "Unavailable"
        case .value(let bytes): ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
    }
}

enum BackupFolderSizeCalculator {
    nonisolated static func directorySize(at root: URL) -> Int64? {
        guard !Task.isCancelled else { return nil }
        guard let rootValues = try? root.resourceValues(forKeys: [.isDirectoryKey]),
              rootValues.isDirectory == true else { return nil }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .totalFileSizeKey]
        var measurementFailed = false
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: { _, _ in
                measurementFailed = true
                return false
            }
        ) else { return nil }

        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard !Task.isCancelled else { return nil }
            guard let values = try? file.resourceValues(forKeys: keys),
                  let regularFile = values.isRegularFile else { return nil }
            guard regularFile else { continue }
            guard let bytes = values.totalFileSize ?? values.fileSize,
                  bytes >= 0, total <= Int64.max - Int64(bytes) else { return nil }
            total += Int64(bytes)
        }
        guard !Task.isCancelled, !measurementFailed else { return nil }
        return total
    }
}

struct FolderPickerHeaderStyle: ViewModifier {
    var trailingInset: CGFloat = 8

    func body(content: Content) -> some View {
        content
            .padding(.leading, 8)
            .padding(.trailing, trailingInset)
            .padding(.top, 4)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                ElephantoSectionDivider().padding(.leading, 8).padding(.trailing, trailingInset)
            }
    }
}

/// Scope the shine to the existing Edit plan utility button.
private struct HistoryEditPlanGlowStyle: ButtonStyle {
    let tint: Color
    @Environment(\.elephantoAccentTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        ElephantoUtilityButtonStyle(tint: tint, textSize: 13, controlHeight: 30).makeBody(configuration: configuration)
            .modifier(ElephantoNativeCompactHoverGlow(tint: theme == .lime ? theme.border(for: scheme) : tint,
                radius: 7, marker: "history-edit-plan-glow"))
    }
}

/// Match the adjacent Edit plan control in Lime. Menu entries and source
/// indicators elsewhere retain their own role colors.
struct FolderHeaderSurface: ViewModifier {
    let tint: Color
    let radius: CGFloat
    @Environment(\.elephantoAccentTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content
            .elephantoBalancedGlass(tint: theme == .lime ? theme.fill(for: scheme) : tint, radius: radius)
            .background(theme == .lime && enabled ? theme.subtleSurface(for: scheme) : .clear,
                        in: RoundedRectangle(cornerRadius: radius))
    }
}

struct FolderFinderButton: View {
    var label = "Open selected Elephanto folder in Finder"
    let tint: Color
    let action: () -> Void
    @Environment(\.elephantoAccentTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        KeyboardButton {
            ElephantoSoundPlayer.playSelected()
            action()
        } label: {
            Image(systemName: "binoculars.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme == .lime ? theme.foreground(for: scheme) : ElephantoReadableTint.color(tint, for: scheme))
                .frame(width: 24, height: 24)
                .modifier(FolderHeaderSurface(tint: tint, radius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .elephantoKeyboardFocusable()
        .keyboardControlLabel(label)
        .quickHelp(label)
    }
}

struct FolderPickerTitle: View {
    let name: String
    let accentColor: Color
    var titleStyle = AnyShapeStyle(Color.primary)
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.elephantoAccentTheme) private var theme

    private var folderInk: Color {
        if theme == .lime { return theme.foreground(for: colorScheme) }
        return colorScheme == .dark
            ? Color(.sRGB, red: 0.33, green: 0.70, blue: 1)
            : ElephantoReadableTint.color(accentColor, for: .light)
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder.fill")
                .font(.system(size: 20))
                .foregroundStyle(folderInk)
                .elephantoFolderHoverFeedback().elephantoIconEntrance()
                .frame(width: 20, height: 20).fixedSize().accessibilityHidden(true)
                .background(NativeLayoutMarker("compact-plan-name-icon"))
            Text(name)
                .font(.system(size: 20, weight: .bold)).foregroundStyle(titleStyle)
                .lineLimit(1).truncationMode(.middle)
                .background(NativeLayoutMarker("compact-plan-name"))
            Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme == .lime ? folderInk : ElephantoSecondaryText.color(for: colorScheme))
                .fixedSize().accessibilityHidden(true)
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 30)
        .modifier(FolderHeaderSurface(tint: accentColor, radius: 8))
        .contentShape(Rectangle())
        .elephantoClickableShape(cornerRadius: 8)
        .background(NativeLayoutMarker("compact-plan-picker"))
    }
}

/// Shared folder picker preserves the saved-plan selection flow across pages.
struct ScheduleFolderSelector: View {
    @ObservedObject var controller: BackupController
    var allowedPlanIDs: Set<String>? = nil
    var accessibilityTitle = "Schedule source folder"
    var accentColor = ElephantoDestinationColor.primary
    private let popoverWidth: CGFloat = 360
    private let popoverInset: CGFloat = 12
    private var visibleSchedules: [InstalledSchedule] {
        controller.installedSchedules.filter { allowedPlanIDs?.contains($0.id) ?? true }
    }
    private var selectedScheduleIsVisible: Bool {
        visibleSchedules.contains { $0.id == controller.selectedScheduleID }
    }
    private var selectedPlanStateLabel: String? {
        guard selectedScheduleIsVisible else { return nil }
        if controller.selectedScheduleIsStopped { return "Stopped" }
        if controller.selectedScheduleIsPaused { return "Paused" }
        return nil
    }
    private var planTitleStyle: AnyShapeStyle {
        guard selectedScheduleIsVisible else { return AnyShapeStyle(Color.primary) }
        if controller.selectedScheduleIsStopped { return AnyShapeStyle(ElephantoReadableTint(.red)) }
        if controller.selectedScheduleIsPaused { return AnyShapeStyle(ElephantoReadableTint(.orange)) }
        return AnyShapeStyle(Color.primary)
    }
    @State private var isPresented = false
    @State private var highlightedID: String?
    @State private var popoverKeyboardActive = false
    @State private var focusedScheduleID: String?

    var body: some View {
        HStack(spacing: 6) {
            KeyboardButton {
                ElephantoSoundPlayer.playSelected()
                dismissGlobalSearchFocus()
                isPresented.toggle()
            } label: {
                FolderPickerTitle(name: selectedScheduleIsVisible
                    ? URL(fileURLWithPath: controller.selectedScheduleSource).lastPathComponent : "Choose an Elephanto",
                                  accentColor: accentColor, titleStyle: planTitleStyle)
            }
            .buttonStyle(.plain)
            .elephantoKeyboardFocusable()
            .keyboardControlLabel(accessibilityTitle)
            .accessibilityValue(selectedScheduleIsVisible ? controller.selectedScheduleSource
                + (selectedPlanStateLabel.map { ", " + $0 } ?? "") : "No visible Elephanto selected")
            .quickHelp(selectedScheduleIsVisible ? "Choose an Elephanto. Current: \(controller.selectedScheduleSource)" : "Choose a visible Elephanto.")
            .leadingAlignedPopover(isPresented: $isPresented, width: popoverWidth) {
                elephantoPicker
            }

            if selectedScheduleIsVisible {
                FolderFinderButton(tint: accentColor, action: controller.openSelectedSource)
            }
        }
        .onChange(of: allowedPlanIDs) { _ in
            isPresented = false
            focusedScheduleID = nil
            highlightedID = selectedScheduleIsVisible ? controller.selectedScheduleID : visibleSchedules.first?.id
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
    }

    private var elephantoPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Available Elephantos")
                    .font(.headline)
                Text("Choose the Elephanto history to display.")
                    .font(.caption)
                    .foregroundStyle(ElephantoSecondaryText())
            }
            .padding(.horizontal, popoverInset + 10)

            ScrollViewReader { proxy in
                ElephantoVerticalScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(visibleSchedules) { schedule in
                            let selected = schedule.id == highlightedID
                            KeyboardButton {
                                selectSchedule(schedule.id)
                            } label: {
                                ElephantoPickerChoiceRow(selected: selected, accentColor: accentColor) {
                                    ScheduleFolderRow(path: schedule.config.source, accentColor: accentColor)
                                }
                            }
                            .buttonStyle(.plain)
                            .id(schedule.id)
                            .accessibilityAction(named: "Copy Path") {
                                copyFolderPath(schedule.config.source)
                            }
                            .accessibilityAction(named: "Open in Finder") {
                                controller.openReferencedFolder(path: schedule.config.source, role: "Source Folder")
                            }
                            .contextMenu {
                                KeyboardButton("Open in Finder", systemImage: "folder") {
                                    controller.openReferencedFolder(path: schedule.config.source, role: "Source Folder")
                                }
                                KeyboardButton("Copy Path", systemImage: "doc.on.doc") { copyFolderPath(schedule.config.source) }
                            }
                            .keyboardControlLabel(schedule.config.source)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .quickHelp(schedule.config.source)
                            if schedule.id != visibleSchedules.last?.id { Divider() }
                        }
                    }
                    .padding(.horizontal, popoverInset)
                }
                .frame(height: max(0, min(CGFloat(visibleSchedules.count) * 53 - 9, 265)))
                .onChange(of: highlightedID) { id in
                    if let id { proxy.scrollTo(id) }
                }
                .onChange(of: focusedScheduleID) { id in
                    if let id { highlightedID = id }
                }
                .onAppear {
                    popoverKeyboardActive = false
                    focusedScheduleID = nil
                    highlightedID = selectedScheduleIsVisible ? controller.selectedScheduleID : visibleSchedules.first?.id
                    if let id = highlightedID { proxy.scrollTo(id) }
                }
            }
        }
        .padding(.vertical, popoverInset)
        .frame(width: popoverWidth)
        .background(FolderPickerKeyboard { key in
            let ids = visibleSchedules.map(\.id)
            switch key {
            case 125, 126:
                guard !ids.isEmpty else { return true }
                let index = ids.firstIndex(of: highlightedID ?? "") ?? 0
                let nextID = ids[min(max(index + (key == 125 ? 1 : -1), 0), ids.count - 1)]
                DispatchQueue.main.async {
                    highlightedID = nextID
                    popoverKeyboardActive = true
                    focusedScheduleID = nextID
                }
            case 36, 76, 49:
                if let id = focusedScheduleID ?? highlightedID {
                    DispatchQueue.main.async { selectSchedule(id) }
                }
            case 53:
                DispatchQueue.main.async { isPresented = false }
            default: return false
            }
            return true
        } handleTab: { reverse in
            let ids = visibleSchedules.map(\.id)
            guard !ids.isEmpty else { return false }
            let id: String
            if !popoverKeyboardActive {
                id = reverse ? ids[ids.count - 1] : (highlightedID ?? ids[0])
            } else {
                let index = ids.firstIndex(of: focusedScheduleID ?? highlightedID ?? "") ?? 0
                id = ids[(index + (reverse ? ids.count - 1 : 1)) % ids.count]
            }
            DispatchQueue.main.async {
                popoverKeyboardActive = true
                highlightedID = id
                focusedScheduleID = id
            }
            return true
        })
    }

    private func copyFolderPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        ElephantoSoundPlayer.playSelected()
    }

    private func selectSchedule(_ id: String) {
        guard visibleSchedules.contains(where: { $0.id == id }), controller.selectSchedule(id: id) else { return }
        highlightedID = id
        ElephantoSoundPlayer.playSelected()
        // A later reopening starts a fresh keyboard traversal. Keeping the
        // previous row focus made Shift-Tab depend on which row closed the
        // prior presentation.
        popoverKeyboardActive = false
        focusedScheduleID = nil
        isPresented = false
        DispatchQueue.main.async { dismissGlobalSearchFocus() }
    }

    private func dismissGlobalSearchFocus() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        NotificationCenter.default.post(name: .elephantoDismissSearchFocus, object: nil)
    }
}

/// Use Restore's original folder symbol so KeyboardButton gives every page the
/// same one-shot bounce on hover or activation, without moving names or paths.
struct ScheduleFolderRow: View {
    let path: String
    var accentColor = ElephantoDestinationColor.primary
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.fill")
                .elephantoFolderHoverFeedback()
                .font(.system(size: 24))
                .foregroundStyle(ElephantoDestinationColor.source(for: colorScheme))
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.primary)
                Text(path)
                    .font(.caption)
                    .foregroundStyle(ElephantoSecondaryText())
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}

/// A popover-local responder supports keyboard navigation on macOS 13 as well.
private struct FolderPickerKeyboard: NSViewRepresentable {
    var handleKey: (UInt16) -> Bool
    var handleTab: (Bool) -> Bool

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.identifier = NSUserInterfaceItemIdentifier("ElephantoLocalKeyboard")
        view.handleKey = handleKey
        view.handleTab = handleTab
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.handleKey = handleKey
        view.handleTab = handleTab
    }

    final class KeyView: NSView {
        var handleKey: ((UInt16) -> Bool)?
        var handleTab: ((Bool) -> Bool)?
        private var monitor: Any?
        private var keyboardScope: KeyboardLocalEventScope?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            keyboardScope = nil
            guard window != nil else { return }
            keyboardScope = KeyboardLocalEventScope(view: self)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.keyboardScope?.receives(event) == true,
                      event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
                    return event
                }
                if event.keyCode == 48 {
                    return self.handleTab?(event.modifierFlags.contains(.shift)) == true ? nil : event
                }
                guard [125, 126, 36, 76, 49, 53].contains(event.keyCode) else { return event }
                return self.handleKey?(event.keyCode) == true ? nil : event
            }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
        override func keyDown(with event: NSEvent) {
            if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
               (event.keyCode == 48
                    ? handleTab?(event.modifierFlags.contains(.shift))
                    : handleKey?(event.keyCode)) == true { return }
            super.keyDown(with: event)
        }
    }
}

/// A view-owned memo: hover, disclosure and paging updates do not reread lane
/// history or normalize every failed attempt for every date header.
@MainActor final class HistoryTimelinePresentationCache {
    private var sourceKey: String?
    private var fallback: [ElephantoActivityEvent] = []
    private var source: [ElephantoActivityEvent] = []
    private var dayFilters: Set<ElephantoActivityFilter>?
    private var calendarKey = ""
    private var grouped: [ElephantoActivityDay] = []
    private var incidents: [Date: [ElephantoActivityHistory.IncidentRow]]?
    func events(key: String, fallback: [ElephantoActivityEvent], build: () -> [ElephantoActivityEvent]) -> [ElephantoActivityEvent] {
        if sourceKey != key || self.fallback != fallback {
            source = build(); sourceKey = key; self.fallback = fallback
            dayFilters = nil; incidents = nil
        }
        return source
    }
    func days(events: [ElephantoActivityEvent], filters: Set<ElephantoActivityFilter>, grouping: ElephantoHistoryGrouping) -> [ElephantoActivityDay] {
        let calendar = Calendar.current
        let key = "\(calendar.identifier)|\(calendar.timeZone.identifier)|\(grouping)"
        if dayFilters != filters || calendarKey != key {
            grouped = ElephantoActivityHistory.groupTimeline(events, filters: filters, grouping: grouping, calendar: calendar)
            dayFilters = filters; calendarKey = key; incidents = nil
        }
        return grouped
    }
    func rows(for date: Date, days: [ElephantoActivityDay], allEvents: [ElephantoActivityEvent]) -> [ElephantoActivityHistory.IncidentRow] {
        if incidents == nil {
            let rows = ElephantoActivityHistory.incidentRows(days.flatMap(\.events), allEvents: allEvents)
            incidents = Dictionary(grouping: rows) { Calendar.current.startOfDay(for: $0.event.date) }
        }
        return incidents?[date] ?? []
    }
}
