import SwiftUI
import AppKit
import Foundation

// Inline folder details, recovery and guarded plan actions.

extension RemindersContentView {
    private var dashboardSnapshot: DashboardDataStore.Snapshot? {
        dashboardData.snapshot(for: controller.dashboardDataRequest)
    }

    private func dashboardHasPlanFailure(_ reason: BackupFailureReason, planID: String, isCurrent: Bool = true) -> Bool {
        guard reason.kind != .backupInProgress,
              !(reason.isAppWideServiceFailure && controller.dashboardBackgroundServiceFailure != nil) else { return false }
        // A current Source incident already has one actionable owner above the
        // table. Keep the inline fallback until that exact plan/path is covered.
        if isCurrent, reason.kind == .permission, let path = reason.path,
           dashboardSourceAccessGroups.contains(where: {
               $0.planIDs.contains(planID) && $0.id == BackupPaths.destinationIdentity(path)
           }) { return false }
        return true
    }

    // Keep the failing destination's recovery context when the user inspects
    // another destination's metrics. Use the overview while detailed archive
    // metadata is loading so every recovery action retains the correct target.
    private func dashboardFailureContext(states: [BackupController.DestinationBackupState], planID: String) -> (reason: BackupFailureReason, index: Int, state: BackupController.DestinationBackupState?)? {
        let index = states.indices.contains(dashboardSelectedDestinationIndex) ? dashboardSelectedDestinationIndex : 0
        let selected = states.indices.contains(index) ? states[index] : nil
        if controller.selectedScheduleID == planID, controller.syncState == .failed,
           let reason = controller.backupFailureReason,
           (reason.isScheduleControlsFailure || (reason.kind == .backgroundService && !reason.isAppWideServiceFailure)) {
            return (reason, index, selected)
        }
        if controller.selectedScheduleID == planID,
           (controller.syncState == .backgroundUnavailable || controller.syncState == .sourceUnavailable || states.isEmpty),
           let reason = controller.backupFailureReason, dashboardHasPlanFailure(reason, planID: planID) {
            return (reason, index, selected)
        }
        if let selected, let reason = selected.dashboardFailure,
           dashboardHasPlanFailure(reason, planID: planID, isCurrent: selected.isCurrent) {
            return (reason, index, selected)
        }
        if let entry = states.enumerated().first(where: { entry in
            entry.element.dashboardFailure.map {
                dashboardHasPlanFailure($0, planID: planID, isCurrent: entry.element.isCurrent)
            } == true
        }),
           let reason = entry.element.dashboardFailure {
            return (reason, entry.offset, entry.element)
        }
        return nil
    }

    /// The plan's summary, folder flow and controls share one inline card.
    func dashboardMergedTusks(input: DashboardInput, width: CGFloat) -> some View {
        let entry = dashboardOverview.observation(for: input)
        let states = (dashboardSnapshot?.states ?? entry?.snapshot.states ?? []).map {
            controller.presentingManualBackupState($0, forPlanID: input.request.schedule.id)
        }
        let selected = states.indices.contains(dashboardSelectedDestinationIndex) ? states[dashboardSelectedDestinationIndex] : states.first
        let failureContext = dashboardFailureContext(states: states, planID: input.request.schedule.id)
        let hasIssue = failureContext != nil
        let connectorWidth: CGFloat = input.request.schedule.config.resolvedSyncMode == .snapshot ? 100
            : input.request.schedule.config.resolvedSyncMode == .live ? 58 : 34
        let sourceColumnWidth = max(0, (width - connectorWidth - 24) * 0.42)
        return VStack(alignment: .leading, spacing: 12) {
            if let context = failureContext {
                dashboardRecoveryPanel(context.reason, index: context.index, state: context.state, states: states,
                    planID: input.request.schedule.id)
            } else if states.count == 1, let state = selected {
                dashboardTimingSummary(input, state: state, compact: false)
                .padding(.vertical, 14).padding(.horizontal, 16)
                .background(DashboardPalette(colorScheme: colorScheme).timingSurface)
                .background(NativeLayoutMarker("dashboard-timing-strip"))
                .padding(.horizontal, -16).padding(.top, -16)
            }

            if states.count == 1, let state = states.first, !hasIssue {
                HStack(alignment: .center, spacing: 12) {
                    dashboardSourceCard(compact: false, completedAt: states.flatMap { [$0.lastRun, $0.lastChangedSync] }.compactMap { $0 }.max()).frame(width: sourceColumnWidth)
                    dashboardPipeline(input, state: state, index: 0,
                        isCopyingLiveFiles: entry?.liveCopyingTargets.contains(state.target) == true)
                    dashboardDestinationCard(state, index: 0, showMetrics: false, input: input)
                }.fixedSize(horizontal: false, vertical: true)
            } else {
                dashboardSourceCard(compact: true, completedAt: states.flatMap { [$0.lastRun, $0.lastChangedSync] }.compactMap { $0 }.max())
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(states.enumerated()), id: \.element.id) { index, state in
                        VStack(spacing: 4) {
                            dashboardPipeline(input, state: state, index: index, vertical: true,
                                isCopyingLiveFiles: entry?.liveCopyingTargets.contains(state.target) == true)
                            dashboardDestinationCard(state, index: index, showMetrics: true, input: input)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }

            if let pauseSummary = controller.pauseSummary {
                Label(pauseSummary, systemImage: "pause.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(ElephantoReadableTint(.orange))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NativeLayoutMarker("dashboard-pause-summary"))
            }

            HStack(spacing: 8) {
                if states.count == 1, hasIssue, let state = selected {
                    Image(systemName: "clock").foregroundStyle(dashboardAccent)
                    Text(ElephantoDestinationLabel.nextRunTitle(state: state, index: dashboardSelectedDestinationIndex))
                        .font(.system(size: 11, weight: .semibold))
                    Spacer(minLength: 8)
                    Text("See issue above")
                        .font(.system(size: 11)).foregroundStyle(dashboardSecondaryText)
                } else {
                    DashboardScheduleSummary(config: input.request.schedule.config,
                        accent: dashboardAccent, secondary: dashboardSecondaryText,
                        calendarColumnMinimumWidth: states.count == 1 && !hasIssue
                            ? sourceColumnWidth + connectorWidth : nil) {
                        dashboardExpand(input, section: .calendar)
                    }
                }
            }.font(.system(size: 12)).padding(.vertical, 2)
            if controller.isWorking, controller.manualBackupScheduleID == input.request.schedule.id {
                HStack(spacing: 8) {
                    ElephantoOperationIndicator()
                    Text(controller.manualBackupProgressTitle).font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 8)
                    cancelManualBackupButton.buttonStyle(ElephantoCancellationButtonStyle())
                }
                Text(controller.manualBackupProgressDetail).font(.system(size: 12)).foregroundStyle(dashboardSecondaryText)
            }
            dashboardDetailActions
                .padding(12)
                    .elephantoBalancedGlass(tint: dashboardAccent)
                    .background(dashboardAccent.opacity(0.035))
                .padding(.horizontal, -16).padding(.bottom, -16)
        }
        .foregroundStyle(dashboardPrimaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativeLayoutMarker("dashboard-merged-tusks"))
    }

    private func dashboardPipeline(_ input: DashboardInput, state: BackupController.DestinationBackupState,
                                   index: Int, vertical: Bool = false, isCopyingLiveFiles: Bool) -> DashboardPipeline {
        let mode = input.request.schedule.config.resolvedSyncMode
        let nextRun = mode == .snapshot ? dashboardNextRunPresentation(input, state: state) : nil
        let hasScheduledSnapshotTime = if case .scheduled? = nextRun { true } else { false }
        return DashboardPipeline(phase: dashboardDestinationPhase(input, state: state),
            role: ElephantoDestinationLabel.title(index: index), vertical: vertical, mode: mode,
            snapshotSchedule: nextRun?.description(formatDate: dashboardCompactDate), isCopyingLiveFiles: isCopyingLiveFiles,
            hasScheduledSnapshotTime: hasScheduledSnapshotTime)
    }

    private func dashboardSourceCard(compact: Bool, completedAt: Date?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            DashboardFolderHeaderLayout {
                HStack(spacing: 8) {
                    dashboardFolderIcon("folder", tint: ElephantoDestinationColor.source(for: colorScheme))
                    Text("Source folder").font(.system(size: 12, weight: .semibold)).fixedSize()
                }
                HStack(spacing: 8) {
                    KeyboardButton("Modify", systemImage: "square.and.pencil") { performBackupRecovery(.modifyPlan) }
                        .customHoverHighlight()
                        .buttonStyle(DashboardDetailButtonStyle(tint: .indigo, prominent: true, height: 32,
                            shinyHoverMarker: "dashboard-source-modify-hover",
                            shinyHoverTint: ElephantoAccentTheme.blueFilledHoverEdge))
                        .elephantoKeyboardFocusable().keyboardControlLabel("Modify selected schedule in Elephanto Plan")
                        .quickHelp("Edit this Elephanto's folders and backup settings.")
                }
            }
            KeyboardButton { controller.openActiveBackupSource() } label: {
                dashboardFolderLocation(controller.activeBackupSource, emptyTitle: "No source selected", role: "Source",
                    tint: ElephantoDestinationColor.source(for: colorScheme))
            }.buttonStyle(.plain).elephantoKeyboardFocusable()
                .keyboardControlLabel("Open source folder in Finder").quickHelp(controller.activeBackupSource)
                .overlay(alignment: .topTrailing) {
                    dashboardFolderSize(controller.activeBackupSource, role: "Source", completedAt: completedAt).padding(.top, 3)
                }
        }.padding(14).frame(maxWidth: .infinity, minHeight: compact ? 88 : 116, maxHeight: .infinity, alignment: .topLeading)
            .elephantoBalancedGlass(radius: 10)
            .background(dashboardCardSurface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(dashboardDetailBorder))
            .background(NativeLayoutMarker("dashboard-source-card"))
    }

    private func dashboardFolderIcon(_ icon: String, tint: Color) -> some View {
        Image(systemName: icon).font(.system(size: 15, weight: .medium))
            .foregroundStyle(ElephantoReadableTint(tint))
            .frame(width: 30, height: 30)
            .elephantoBalancedGlass(tint: tint, radius: 8, surface: .icon)
            .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
    }

    private func dashboardFolderLocation(_ path: String, emptyTitle: String, role: String, tint: Color) -> some View {
        let name = path.isEmpty ? emptyTitle : URL(fileURLWithPath: path).lastPathComponent
        return VStack(alignment: .leading, spacing: 5) {
            Text(name.isEmpty ? path : name).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(dashboardPrimaryText).lineLimit(2).truncationMode(.middle)
                .background(NativeLayoutMarker("dashboard-folder-name-" + role))
                .padding(.trailing, 88)
            if !path.isEmpty {
                FinderPathText(path: path, emptyTitle: emptyTitle, title: role, tint: tint)
                    .font(ElephantoTypography.folderPath).foregroundStyle(dashboardSecondaryText)
                    .lineLimit(2).truncationMode(.middle)
            }
        }
        // The wide folder link keeps its input bounds fixed; animate its painted
        // title and breadcrumb only, leaving the independently overlaid size still.
        .elephantoRowAdornment()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dashboardDestinationCard(_ state: BackupController.DestinationBackupState, index: Int, showMetrics: Bool, input: DashboardInput) -> some View {
        let selected = dashboardSelectedDestinationIndex == index
        let role = ElephantoDestinationLabel.title(index: index)
        let tint = index == 0 ? ElephantoDestinationColor.primaryRole(for: colorScheme)
            : ElephantoDestinationColor.secondary(for: colorScheme)
        let failed = state.dashboardFailure != nil
        let recorded = state.lastRun != nil || state.lastArchive != nil
        let working = controller.manualBackupIsWorking(forPlanID: input.request.schedule.id, target: state.target)
        let health = failed ? "Needs attention" : working ? controller.manualBackupProgressTitle : recorded ? "Backup recorded" : "Awaiting first backup"
        let healthTint = failed ? Color.orange : working ? dashboardAccent : recorded ? Color.green : dashboardSecondaryText
        let heading = HStack(spacing: 8) {
            dashboardFolderIcon(index == 0 ? "externaldrive" : "externaldrive.badge.plus", tint: tint)
            Text(role).font(.system(size: 12, weight: .semibold)).foregroundStyle(dashboardPrimaryText)
        }.fixedSize(horizontal: true, vertical: false)
        let badge = Label(health, systemImage: failed ? "exclamationmark.triangle" : working ? "ellipsis.circle" : recorded ? "checkmark" : "clock")
            .font(.system(size: 9, weight: .semibold)).foregroundStyle(ElephantoReadableTint(healthTint))
            .padding(.horizontal, 6).padding(.vertical, 4)
            .elephantoBalancedGlass(tint: healthTint, radius: 12, surface: .badge)
            .background(healthTint.opacity(0.10), in: Capsule()).fixedSize()
        return VStack(alignment: .leading, spacing: 12) {
            DashboardFolderHeaderLayout {
                KeyboardButton {
                    playControlSound()
                    dashboardSelectedDestinationIndex = index
                } label: { heading }
                    .buttonStyle(.plain).elephantoKeyboardFocusable()
                    .keyboardControlLabel("Show " + role + " details")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityValue(health)
                if failed {
                    KeyboardButton {
                        playControlSound()
                        dashboardSelectedDestinationIndex = index
                    } label: { badge }
                        .buttonStyle(.plain).elephantoKeyboardFocusable()
                        .keyboardControlLabel("Review issue for " + role)
                        .accessibilityValue(selected ? "Selected" : "Not selected")
                        .quickHelp("Show this destination's issue and recovery actions.")
                } else { badge }
            }
            KeyboardButton { controller.openReferencedFolder(path: state.target, role: role) } label: {
                dashboardFolderLocation(state.target, emptyTitle: "No destination selected", role: role, tint: tint)
            }.buttonStyle(.plain).elephantoKeyboardFocusable()
                .keyboardControlLabel("Open " + role + " folder in Finder").quickHelp(state.target)
                .overlay(alignment: .topTrailing) {
                    dashboardFolderSize(state.target, role: role,
                        completedAt: [state.lastRun, state.lastChangedSync, state.lastArchive].compactMap { $0 }.max()).padding(.top, 3)
                }
            if showMetrics {
                Divider().overlay((failed ? Color.orange : tint).opacity(0.12))
                dashboardTimingSummary(input, state: state, compact: true)
            }

        }.padding(14).frame(maxWidth: .infinity, minHeight: 116, maxHeight: .infinity, alignment: .topLeading)
            .elephantoBalancedGlass(tint: failed ? .orange : tint, radius: 10, surface: .badge)
            .background((failed ? Color.orange : tint).opacity(colorScheme == .dark ? 0.07 : 0.045), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke((failed ? Color.orange : tint).opacity(0.22)))
            .background(NativeLayoutMarker("dashboard-destination-card-" + String(index)))
    }

    private var dashboardFolderSizeTint: Color {
        switch controller.selectedScheduleSyncMode {
        case .live: return dashboardAccent
        case .snapshot: return .purple
        case .archiveOnly: return .green
        }
    }

    private func dashboardFolderSize(_ path: String, role: String, completedAt: Date?) -> some View {
        BackupFolderSizeValue(path: path, completedAt: completedAt,
            tint: ElephantoReadableTint.color(dashboardFolderSizeTint, for: colorScheme),
            accessibilityPrefix: role + " folder size")
            .font(.system(size: 11, weight: .semibold)).monospacedDigit().fixedSize()
            .frame(width: 76, alignment: .trailing).allowsHitTesting(false)
            .background(NativeLayoutMarker("dashboard-folder-size-" + role))
            .quickHelp("Size of files in this folder. Unreadable folders show Unavailable.")
    }

    private func dashboardTimingSummary(_ input: DashboardInput,
                                        state: BackupController.DestinationBackupState, compact: Bool) -> some View {
        let entry = dashboardOverview.observation(for: input)
        let timing = DashboardDestinationTiming(state: state,
            mode: input.request.schedule.config.resolvedSyncMode,
            phase: dashboardDestinationPhase(input, state: state),
            isCopyingLiveFiles: entry?.liveCopyingTargets.contains(state.target) == true)
        return DashboardDestinationTimingView(timing: timing, compact: compact,
            primary: dashboardPrimaryText, secondary: dashboardSecondaryText, accent: dashboardAccent,
            formatDate: dashboardCompactDate)
    }

    private func dashboardRecoveryPanel(_ reason: BackupFailureReason, index: Int, state: BackupController.DestinationBackupState?, states: [BackupController.DestinationBackupState], planID: String) -> some View {
        let target = state?.target ?? controller.selectedScheduleDestination
        let issues = Array(states.enumerated()).filter { entry in
            entry.element.dashboardFailure.map {
                dashboardHasPlanFailure($0, planID: planID, isCurrent: entry.element.isCurrent)
            } == true
        }
        return VStack(alignment: .leading, spacing: 12) {
            if issues.count > 1 {
                HStack(spacing: 8) {
                    Text("Both destinations need attention")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(dashboardSecondaryText)
                    Spacer(minLength: 8)
                    ForEach(issues, id: \.element.id) { issue in
                        KeyboardButton {
                            playControlSound()
                            dashboardSelectedDestinationIndex = issue.offset
                        } label: {
                            Text(issue.offset == 0 ? "Primary" : "Secondary")
                        }.buttonStyle(DashboardDetailButtonStyle(tint: issue.offset == 0 ? blue : teal,
                            prominent: index == issue.offset, height: 28))
                            .elephantoKeyboardFocusable()
                            .keyboardControlLabel("Review " + ElephantoDestinationLabel.title(index: issue.offset) + " issue")
                            .accessibilityValue(index == issue.offset ? "Selected" : "Not selected")
                    }
                }
            }
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: reason.icon).font(.system(size: 23))
                    .foregroundStyle(ElephantoReadableTint(.orange)).frame(width: 38, height: 42)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(reason.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(ElephantoReadableTint(.orange))
                        if let state {
                            Text(ElephantoDestinationLabel.title(index: index))
                                .font(.system(size: 10, weight: .semibold)).foregroundStyle(ElephantoReadableTint(index == 0 ? ElephantoDestinationColor.primaryRole(for: colorScheme) : teal))
                                .padding(.horizontal, 7).padding(.vertical, 4).background(teal.opacity(0.12), in: Capsule())
                                .quickHelp(state.target)
                        }
                    }
                    Text(reason.detail).font(.system(size: 12)).foregroundStyle(dashboardSecondaryText)
                    Text(reason.kind == .storage && reason.title == "Not enough storage"
                        ? "Free up space here or choose another folder in Modify Elephanto, then retry \(reason.operation == .archive ? "the archive" : "the backup")."
                        : reason.recovery)
                        .font(.system(size: 12)).foregroundStyle(dashboardPrimaryText)
                }.fixedSize(horizontal: false, vertical: true)
            }
            BackupRecoveryActionLayout {
                ForEach(backupRecoveryActions(reason: reason, isCurrent: state?.isCurrent ?? true), id: \.rawValue) { action in
                    let feedback = controller.folderCheckFeedback(for: target)
                    let checking = (action == .checkFolders || action == .retryAccess) && feedback?.isChecking == true
                    KeyboardButton {
                        performBackupRecovery(action, target: target)
                    } label: {
                        HStack(spacing: 5) {
                            if checking { UpdateActivityIndicator().frame(width: 13, height: 13).accessibilityHidden(true) }
                            else { Image(systemName: action.icon) }
                            Text(checking ? (feedback?.message ?? "Checking folders…") : action.title)
                        }
                    }.buttonStyle(DashboardDetailButtonStyle(tint: Color(red: 0.68, green: 0.33, blue: 0.03), prominent: action == .retryBackup || action == .retryArchive, fillsWidth: true))
                        .elephantoRetryControlGlass(when: action.usesRetryGlass && !checking, radius: 8)
                        .background(NativeLayoutMarker("dashboard-recovery-action-" + action.rawValue))
                        .elephantoKeyboardFocusable().keyboardControlLabel(checking ? (feedback?.message ?? "Checking folders…") : action.title)
                        .quickHelp(action.hoverHelp)
                        .disabled(checking || (controller.isWorking && action != .openLogs && action != .accessSettings && action != .serviceSettings))
                }
            }
            if let feedback = controller.folderCheckFeedback(for: target), !feedback.isChecking,
               backupRecoveryActions(reason: reason, isCurrent: state?.isCurrent ?? true).contains(feedback.action) {
                Text(feedback.message).font(.system(size: 11)).foregroundStyle(dashboardSecondaryText)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(NativeLayoutMarker("dashboard-recovery-target-" + String(index)))
            .elephantoInlineNoticeSurface(.caution, radius: 10)
    }

    private var dashboardDetailActions: some View {
        let order: [DashboardPreviewActionDescriptor.Kind] = [.runNow, .pause, .activate, .activity, .skip, .stop, .remove]
        let actions = DashboardPreviewActionDescriptor.make(controller: controller, controlUnavailable: scheduleControlUnavailable)
            .sorted { (order.firstIndex(of: $0.id) ?? 0) < (order.firstIndex(of: $1.id) ?? 0) }
        return BackupRecoveryActionLayout {
            ForEach(actions) { item in
                let tint = item.id == .stop ? Color.orange : item.activate ? green : item.destructive ? Color.red : dashboardAccent
                let button = KeyboardButton(role: item.destructive ? .destructive : nil) { performDashboardPreviewAction(item.id) } label: {
                    HStack(spacing: 6) {
                        if item.id == .runNow && controller.selectedPlanIsWorking { ElephantoOperationIndicator() }
                        else { Image(systemName: item.icon) }
                        Text(item.title)
                        if item.id == .skip { ArchiveRefreshProtectionIcon(status: selectedArchiveRefreshProtection) }
                    }
                }.customHoverHighlight()
                    .buttonStyle(DashboardDetailButtonStyle(tint: tint, prominent: item.prominent, fillsWidth: true,
                        tintedBackground: true, shinyHoverMarker: "dashboard-detail-hover-" + item.id.rawValue,
                        shinyHoverTint: item.id == .runNow && accentTheme == .blue
                            ? ElephantoAccentTheme.blueFilledHoverEdge : nil))
                    .background(NativeLayoutMarker("dashboard-detail-action-" + item.id.rawValue))
                    .elephantoKeyboardFocusable().keyboardControlLabel(item.accessibilityTitle).quickHelp(item.help).disabled(item.disabled)
                if item.id == .pause {
                    button.popover(isPresented: $showingDashboardPreviewPauseOptions, arrowEdge: .bottom) { pauseScheduleOptions }
                } else { button }
            }
        }
    }

    private func performDashboardPreviewAction(_ kind: DashboardPreviewActionDescriptor.Kind) {
        switch kind {
        case .runNow: runBackupAction()
        case .activity: openDashboardActivityTimeline()
        case .skip: toggleSkipNextRunAction()
        case .activate: activateScheduleAction()
        case .pause: dashboardPreviewPauseAction()
        case .stop: requestScheduleStop()
        case .remove: requestScheduleRemoval()
        }
    }

    func openDashboardActivityTimeline() {
        playControlSound()
        historySelectedDestinationIndex = dashboardSelectedDestinationIndex
        activityFilters = []
        isActivityTimelineExpanded = true
        selection = .history
        historyTimelineRequest = UUID()
    }

    private func dashboardPreviewPauseAction() {
        if controller.selectedScheduleIsPaused {
            pauseOrResumeScheduleAction()
        } else {
            playControlSound()
            pauseScheduleOption = .defaultOption
            pauseDurationCount = 1
            pauseDurationUnit = .days
            showingDashboardPreviewPauseOptions = true
        }
    }

}

struct DashboardPreviewFolderAccessNotice: View {
    let title: String
    let message: String
    let chooseAgain: (() -> Void)?
    let retryAccess: (() -> Void)?
    let openSettings: () -> Void
    var feedback: BackupController.FolderCheckFeedback? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: "lock.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
            Text("Allow Elephanto or ElephantoWorker in System Settings → Privacy & Security → Files and Folders, then retry access.")
                .font(.caption)
                .foregroundStyle(ElephantoSecondaryText())
                .fixedSize(horizontal: false, vertical: true)
                .quickHelp(message)
            HStack(spacing: 8) {
                if let chooseAgain {
                    KeyboardButton("Choose Folder Again", systemImage: "folder.badge.plus") {
                        chooseAgain()
                    }
                    .elephantoKeyboardFocusable()
                    .quickHelp("Choose the folder again using the macOS folder picker, then save the plan.")
                }
                KeyboardButton("Open Settings", systemImage: "gearshape") {
                    openSettings()
                }
                .elephantoKeyboardFocusable()
                .quickHelp("Open macOS Files and Folders permissions.")
            }
            .controlSize(.small)
            if let retryAccess {
                BackupRecoveryControls(actions: [.retryAccess], isWorking: false,
                    folderCheck: feedback) { _ in retryAccess() }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .elephantoInlineNoticeSurface(.caution, radius: 17)
    }
}

/// Recorded dates belong to this destination; status never manufactures a date.
struct DashboardDestinationTiming: Equatable {
    let lastSuccess: Date?
    let lastSync: Date?
    let lastArchive: Date?
    let lastArchiveIsProtected: Bool?
    let mode: BackupSyncMode
    let phase: DashboardPhase
    let isCopyingLiveFiles: Bool
    let isCurrent: Bool

    init(state: BackupController.DestinationBackupState, mode: BackupSyncMode,
         phase: DashboardPhase, isCopyingLiveFiles: Bool) {
        lastSuccess = [state.lastRun, state.lastArchive].compactMap { $0 }.max()
        lastSync = mode == .archiveOnly ? nil : state.lastChangedSync
        lastArchive = state.lastArchive
        lastArchiveIsProtected = state.lastArchiveIsProtected
        self.mode = mode; self.phase = phase; self.isCurrent = state.isCurrent
        self.isCopyingLiveFiles = isCopyingLiveFiles
    }
    var syncTitle: String { mode == .archiveOnly ? "Last sync" : mode.lastSyncTitle }
    var stateTitle: String { mode == .live ? "Live Sync" : mode.title }
    var stateDescription: String {
        guard isCurrent else { return "No longer configured" }
        if mode == .live, phase == .running, isCopyingLiveFiles { return "Syncing files" }
        if phase == .watching { return "Watching for changes" }
        return phase.title
    }
}

private struct DashboardTimingHeadingAnchors: PreferenceKey {
    static var defaultValue: [Int: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

/// Existing fields, fonts and responsive arrangement. Decoration never supplies
/// data, adds layout height, starts motion, or creates an input target.
struct DashboardDestinationTimingView: View {
    let timing: DashboardDestinationTiming
    let compact: Bool
    let primary: Color
    let secondary: Color
    let accent: Color
    let formatDate: (Date) -> String

    var body: some View {
        Group {
            if compact {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 10) { success; sync }
                        .backgroundPreferenceValue(DashboardTimingHeadingAnchors.self) { headings in
                            connection(headings: headings, available: [timing.lastSuccess != nil, timing.lastSync != nil])
                        }
                    HStack(alignment: .top, spacing: 10) { archive; currentState }
                        .backgroundPreferenceValue(DashboardTimingHeadingAnchors.self) { headings in
                            connection(headings: headings, available: [timing.lastArchive != nil, false], archiveIndex: 0, columnOffset: 2)
                        }
                }
            } else {
                HStack(alignment: .top, spacing: 12) { success; sync; archive; currentState }
                    .backgroundPreferenceValue(DashboardTimingHeadingAnchors.self) { headings in
                        connection(headings: headings, available: [timing.lastSuccess != nil, timing.lastSync != nil,
                            timing.lastArchive != nil, false], archiveIndex: 2)
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativeLayoutMarker("dashboard-destination-timing-summary"))
    }

    private var success: some View { metric("Last success", column: 0, value: timing.lastSuccess.map(formatDate) ?? "Not recorded") }
    private var sync: some View { metric(timing.syncTitle, column: 1, value: timing.lastSync.map(formatDate) ?? "Not recorded") }
    private var archive: some View {
        metric("Last Archive", column: 2, value: timing.lastArchive.map(formatDate) ?? "Not recorded", protection: timing.lastArchiveIsProtected)
    }
    private var currentState: some View { metric(timing.stateTitle, column: 3, value: timing.stateDescription) }

    private func metric(_ title: String, column: Int, value: String, protection: Bool? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(title.uppercased()).font(.system(size: 9, weight: .semibold)).foregroundStyle(secondary)
                    .background(NativeLayoutMarker("dashboard-timing-heading-" + String(column)))
                    .anchorPreference(key: DashboardTimingHeadingAnchors.self, value: .bounds) { [column: $0] }
                if let protection {
                    Image(systemName: protection ? "lock.fill" : "lock.open.fill")
                        .font(.system(size: 9)).foregroundStyle(ElephantoReadableTint(protection ? .green : .orange))
                        .accessibilityLabel(protection ? "Last archive encrypted" : "Last archive not encrypted")
                        .quickHelp(protection ? "This recorded archive is encrypted." : "This recorded archive is not encrypted.")
                        .overlay(NativeLayoutMarker("archive-protection-recorded-" + String(protection)).allowsHitTesting(false))
                }
            }
            Text(value).font(.system(size: 12, weight: .semibold)).foregroundStyle(primary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .background(NativeLayoutMarker("dashboard-metric-" + title))
    }

    private func connection(headings: [Int: Anchor<CGRect>], available: [Bool], archiveIndex: Int? = nil, columnOffset: Int = 0) -> some View {
        GeometryReader { geometry in
            // Use the existing top inset; decoration has no layout height.
            let y: CGFloat = -7
            Path { line in
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: geometry.size.width, y: y))
            }.stroke(secondary.opacity(0.25), lineWidth: 1)
            ForEach(available.indices, id: \.self) { index in
                if let heading = headings[columnOffset + index] {
                    let markerTint: Color = index == archiveIndex ? .orange : accent
                    ZStack {
                        Circle().strokeBorder(available[index] ? markerTint : .gray,
                            style: StrokeStyle(lineWidth: 1, dash: available[index] ? [] : [2, 2]))
                        if available[index] { Circle().fill(markerTint).padding(2) }
                    }
                        .frame(width: 7, height: 7)
                        .background(NativeLayoutMarker("dashboard-summary-dot-" + String(columnOffset + index)))
                        .position(x: geometry[heading].midX, y: y)
                }
            }
            NativeLayoutMarker("dashboard-summary-connection")
                .frame(width: geometry.size.width, height: 7)
                .position(x: geometry.size.width / 2, y: y)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Runtime gates and actions for the current Dashboard's expanded plan details.
@MainActor
struct DashboardPreviewActionDescriptor: Identifiable {
    enum Kind: String, Hashable {
        case runNow, activity, skip, activate, pause, stop, remove
    }

    let id: Kind
    let title: String
    let icon: String
    let accessibilityTitle: String
    let help: String
    let disabled: Bool
    let prominent: Bool
    let destructive: Bool
    let activate: Bool

    static func make(controller: BackupController, controlUnavailable: Bool) -> [Self] {
        var items: [Self] = [
            Self(id: .runNow, title: controller.selectedPlanIsWorking ? "Running…" : "Elephanto Now",
                 icon: "play.fill", accessibilityTitle: controller.selectedPlanIsWorking ? "Running" : "Elephanto Now",
                 help: controller.selectedPlanIsWorking ? "Elephanto is running." : "Run this Elephanto now.",
                 disabled: controller.isWorking || !controller.selectedScheduleCanRunManually,
                 prominent: true, destructive: false, activate: false),
            Self(id: .activity, title: "Activity Timeline", icon: "list.bullet.rectangle.portrait",
                 accessibilityTitle: "Activity Timeline", help: "Open this destination’s activity timeline in History.", disabled: false,
                 prominent: false, destructive: false, activate: false)
        ]

        if controller.selectedScheduleCanSkipNextRun && !controller.selectedScheduleIsStopped {
            let pending = controller.selectedScheduleHasPendingSkip
            let archiveOnly = controller.selectedScheduleSkipIsArchiveOnly
            items.append(Self(
                id: .skip,
                title: pending ? (archiveOnly ? "Cancel Archive Skip" : "Cancel Skip")
                    : (archiveOnly ? "Skip Archive" : "Skip Next Run"),
                icon: pending ? "arrow.uturn.backward" : "forward.end",
                accessibilityTitle: pending ? (archiveOnly ? "Cancel Skip Next Archive" : "Cancel Skip Next Run")
                    : (archiveOnly ? "Skip Next Archive" : "Skip Next Run"),
                help: pending ? (archiveOnly ? "Allow the next scheduled archive to proceed."
                    : "Allow the next automatic run to proceed.")
                    : (archiveOnly ? controller.selectedScheduleArchiveSkipMessage
                    : "Skip the next automatic Daily Sync or Backup Refresh run."),
                disabled: controlUnavailable || controller.selectedScheduleIsPaused,
                prominent: false, destructive: false, activate: false
            ))
        }

        if controller.selectedScheduleIsStopped {
            items.append(Self(id: .activate, title: "Activate Plan", icon: "play.circle.fill",
                              accessibilityTitle: "Activate Schedule",
                              help: "Restart automatic runs using this Elephanto's saved settings.",
                              disabled: controller.isWorking,
                              prominent: true, destructive: false, activate: true))
        } else {
            let paused = controller.selectedScheduleIsPaused
            items.append(Self(id: .pause, title: paused ? "Cancel Pause" : "Pause",
                              icon: paused ? "play.fill" : "pause.fill",
                              accessibilityTitle: paused ? "Cancel Pause" : "Pause Schedule",
                              help: paused ? "Resume automatic runs for this Elephanto."
                                  : "Pause automatic runs for this Elephanto.",
                              disabled: controlUnavailable, prominent: false,
                              destructive: false, activate: false))
            items.append(Self(id: .stop, title: "Stop Plan", icon: "stop.circle",
                              accessibilityTitle: "Stop Elephanto Plan",
                              help: "Stop automatic runs while keeping this Elephanto Plan and its backup history.",
                              disabled: controlUnavailable, prominent: false,
                              destructive: true, activate: false))
        }

        items.append(Self(id: .remove, title: "Remove", icon: "trash",
                          accessibilityTitle: "Remove Elephanto Scheduler",
                          help: "Remove this Elephanto scheduler and its saved schedule settings.",
                          disabled: false, prominent: false, destructive: true, activate: false))
        return items
    }
}

private struct FinderPathText: View {
    let path: String
    let emptyTitle: String
    var title = "Folder"
    var tint: Color? = nil
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Group {
            if path.isEmpty { Text(emptyTitle) }
            else { FolderPathBreadcrumbLabel(path: path, title: title, tint: tint ?? ElephantoDestinationColor.source(for: scheme)) }
        }
            .foregroundStyle(tint ?? ElephantoSecondaryText.color(for: scheme))
            .underline(hovering && !path.isEmpty)
            .onHover { hovering = $0 }
            .modifier(FinderPathCursor(enabled: !path.isEmpty))
    }
}

/// Display only: cadence and retention come from this row's saved plan.
struct DashboardScheduleSummary: View {
    let config: BackupConfig
    let accent: Color
    let secondary: Color
    // Match the source-card column plus its 34pt connector in the folder row.
    var calendarColumnMinimumWidth: CGFloat? = nil
    let viewCalendar: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var cycle: String {
        guard config.archivesEnabled else { return "Off" }
        switch config.archiveFrequency {
        case "days": return "Every " + BackupTimeDisplay.archiveDayInterval(config.archiveEveryDays ?? 1)
        case "monthly": return "Monthly"
        default: return "Weekly"
        }
    }

    var retention: String {
        guard config.archivesEnabled else { return "Not applicable" }
        let count = max(1, config.archiveRetention)
        let unit = config.archiveFrequency == "days" ? "archive" : config.archiveFrequency == "monthly" ? "month" : "week"
        return "Keep \(count) \(unit)\(count == 1 ? "" : "s")"
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 24) {
                calendarAction.fixedSize()
                    .frame(minWidth: calendarColumnMinimumWidth, alignment: .leading)
                archiveDetails
            }
            VStack(alignment: .leading, spacing: 8) {
                calendarAction
                archiveDetails
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12))
        .background(NativeLayoutMarker("dashboard-schedule-summary"))
    }

    private var archiveDetails: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                detail("Cycle", value: cycle, icon: "repeat").fixedSize()
                Spacer(minLength: 24)
                detail("Retention Period", value: retention, icon: "square.stack").fixedSize()
            }
            VStack(spacing: 8) {
                detail("Cycle", value: cycle, icon: "repeat")
                    .frame(maxWidth: .infinity, alignment: .leading)
                detail("Retention Period", value: retention, icon: "square.stack")
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var calendarAction: some View {
        HStack(spacing: 8) {
            Image(systemName: "calendar").foregroundStyle(accent).accessibilityHidden(true)
            Text("Run schedule").foregroundStyle(secondary)
            KeyboardButton(action: viewCalendar) {
                Text("View calendar")
                    .modifier(ElephantoNativeCompactHoverGlow(tint: accent, radius: 6,
                        marker: "dashboard-view-plan-calendar-hover"))
            }
                .customHoverHighlight().elephantoPlainGlassButton().foregroundStyle(accent)
                .font(.system(size: 12, weight: .semibold))
                .elephantoKeyboardFocusable().keyboardControlLabel("View plan calendar")
        }
    }

    private func detail(_ title: String, value: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).elephantoIconHoverFeedback()
                .foregroundStyle(ScheduleIconPalette.color(for: icon, appearance: colorScheme))
                .accessibilityHidden(true)
            (Text(title + ": ").foregroundColor(secondary) + Text(value))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title + ": " + value)
        .background(NativeLayoutMarker("dashboard-schedule-" + title))
    }
}
