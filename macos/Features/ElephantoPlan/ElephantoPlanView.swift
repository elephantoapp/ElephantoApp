import SwiftUI
import AppKit
import Foundation

// Elephanto Plan composition and editable source/destination rows.

extension RemindersContentView {
    /// Elephanto Plan contains backup configuration and status; preferences live on their own screen.
    @ViewBuilder
    var elephantoPlanContent: some View {
        if !controller.hasInstalledSchedule && !hasBegunNewPlan {
            emptyStateCard(
                illustration: "EmptyElephantoPlan",
                symbol: "square.and.pencil",
                message: "No Elephanto Plans yet",
                detail: "Create your first Elephanto Plan to choose folders and a schedule."
            )
        } else {
        VStack(alignment: .leading, spacing: 0) {
        compactPlanSetupRow
        PlanEditorPageTurn(isNew: controller.isNewElephantoPlan,
                           isPresentingAlert: controller.alertMessage != nil) {
            VStack(alignment: .leading, spacing: ElephantoPageLayout.sectionSpacing) {
                if controller.isNewElephantoPlan {
                    compactPlanCreationSteps
                } else {
                    compactPlanFolders
                    scheduleGroup
                    archivalGroup
                }
                actionBar
                    .background(NativeLayoutMarker("plan-editor-actions"))
                    .padding(.leading, controller.isNewElephantoPlan ? compactPlanRailInset : 0)
            }
        }
        .modifier(PlanWarningDelivery(event: controller.planWarningEvent))
        .onAppear { resetPlanSectionPresentation() }
        .task(id: selection == .elephantoPlan ? controller.newPlanExternalRequest : nil) {
            let visible = selection == .elephantoPlan
            controller.updateNewPlanExternalVisibility(visible)
            if visible { controller.refreshNewPlanExternalStorage() }
        }
        .onDisappear { controller.updateNewPlanExternalVisibility(false) }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            if selection == .elephantoPlan { controller.refreshNewPlanExternalStorage() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            if selection == .elephantoPlan { controller.refreshNewPlanExternalStorage() }
        }
        .onDisappear { clearPendingArchiveSelection() }
        .onChange(of: controller.selectedScheduleID) { _ in
            clearPendingArchiveSelection()
            resetPlanSectionPresentation()
        }
        .onChange(of: controller.isNewElephantoPlan) { _ in
            clearPendingArchiveSelection()
            resetPlanSectionPresentation()
        }
        .onChange(of: controller.refreshEnabled) { enabled in
            if !enabled { clearPendingArchiveSelection() }
            else if controller.planArchiveNotice?.isError == true && controller.hasUnsavedScheduleChanges {
                controller.signalPlanSettingsError()
            }
        }
        .onChange(of: controller.archiveStorageSelectionPending) { pending in
            if pending && controller.planArchiveNotice?.isError == true { controller.signalPlanSettingsError() }
        }
        .onChange(of: controller.dailyStopDate) { _ in
            if controller.planScheduleNotice?.isError == true && controller.hasUnsavedScheduleChanges {
                controller.signalPlanSettingsError()
            }
        }
        .onChange(of: controller.syncMode) { _ in
            if controller.newPlanArchiveSettingsRequired && controller.canEditPlanArchivalRefresh {
                planArchivalExpanded = true
            }
        }
        .onChange(of: controller.canEditPlanArchivalRefresh) { ready in
            guard controller.isNewElephantoPlan else { return }
            if !ready {
                planArchivalExpanded = false
                clearPendingArchiveSelection()
            } else if controller.newPlanArchiveSettingsRequired {
                planArchivalExpanded = true
            }
        }
        .onChange(of: controller.planSetupCompletion.foldersComplete) { complete in
            if controller.isNewElephantoPlan && !complete {
                planScheduleExpanded = false
                planArchivalExpanded = false
            }
        }
        }
        }
    }

    private func resetPlanSectionPresentation() {
        planTusksExpanded = true
        planScheduleExpanded = false
        planArchivalExpanded = false
    }

    private func clearPendingArchiveSelection() {
        if controller.archiveStorageSelectionPending { controller.archiveStorageSelectionPending = false }
    }

    private var compactPlanRailInset: CGFloat { 44 }

    private var compactPlanCreationSteps: some View {
        VStack(alignment: .leading, spacing: ElephantoPageLayout.sectionSpacing) {
            compactPlanCreationStep(1, title: "Tusks", expanded: $planTusksExpanded) { compactPlanFolders }
            compactPlanCreationStep(2, title: "Schedule Info", expanded: planSectionDisclosure($planScheduleExpanded, step: 2),
                disclosureEnabled: controller.canEditPlanScheduleInfo) { scheduleGroup }
            compactPlanCreationStep(3, title: "Archival Refresh", expanded: planSectionDisclosure($planArchivalExpanded, step: 3),
                disclosureEnabled: planArchivalRefresh.canExpand) { archivalGroup }
        }
        .padding(.top, ElephantoPageLayout.sectionSpacing)
    }

    /// Closing settings after opening them explicitly accepts their current values.
    /// Programmatic presentation resets write the underlying state directly.
    func planSectionDisclosure(_ expanded: Binding<Bool>, step: Int) -> Binding<Bool> {
        let available = { step == 3 ? self.planArchivalRefresh.canExpand : self.controller.canEditPlanScheduleInfo }
        return Binding(get: { available() && expanded.wrappedValue }, set: { next in
            guard available() else {
                expanded.wrappedValue = false
                return
            }
            if step == 2 && next && !expanded.wrappedValue {
                controller.openNewPlanScheduleInfoWhenReady { expanded.wrappedValue = true }
                return
            }
            if expanded.wrappedValue && !next && !(step == 3 && controller.newPlanArchiveSettingsRequired) {
                controller.recordPlanSetupReview(step: step)
            }
            expanded.wrappedValue = next
        })
    }

    /// Edits count as review; an unchanged native control update does not.
    func reviewedPlanSetting<Value: Equatable>(_ setting: Binding<Value>, step: Int) -> Binding<Value> {
        Binding(get: { setting.wrappedValue }, set: { next in
            let changed = setting.wrappedValue != next
            setting.wrappedValue = next
            if changed { controller.recordPlanSetupReview(step: step) }
        })
    }

    private func compactPlanCreationStep<Content: View>(_ number: Int, title: String,
        expanded: Binding<Bool>, disclosureEnabled: Bool = true,
        @ViewBuilder content: @escaping () -> Content) -> some View {
        PlanCreationStepRail(number: number, tint: appAccent, inset: compactPlanRailInset,
            title: title, completed: controller.planSetupProgress.isStepComplete(number),
            expanded: disclosureEnabled && expanded.wrappedValue,
            disclosureEnabled: disclosureEnabled,
            disabledHelp: number == 3 && controller.canEditPlanScheduleInfo
                ? (planArchivalRefresh.prerequisiteHint ?? "Enable Archival Refresh to show its settings")
                : "Choose source and destination folders in step 1 to enable \(title).",
            toggle: {
                guard disclosureEnabled else { return }
                playControlSound()
                expanded.wrappedValue.toggle()
            }, content: content)
    }

    func planSettingsGroup<Content: View>(title: String, symbol: String, tint: Color,
        summary: String, expanded: Binding<Bool>, disclosureEnabled: Bool = true,
        archive: Bool = false,
        headingHelp: String? = nil,
        headerAccessory: AnyView? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            PlanSettingsHeaderFeedback(expanded: expanded.wrappedValue) { headerHovered, feedbackTrigger in
                HStack(spacing: headerAccessory == nil ? 10 : 6) {
                    planSettingsHeading(title: title, symbol: symbol, tint: tint, summary: summary,
                        expanded: expanded.wrappedValue, showsSummary: disclosureEnabled, help: headingHelp,
                            headerHovered: headerHovered, feedbackTrigger: feedbackTrigger)
                    if let headerAccessory { headerAccessory }
                    if disclosureEnabled {
                        Image(systemName: expanded.wrappedValue ? "chevron.up" : "chevron.down")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(ElephantoReadableTint(tint))
                            .accessibilityHidden(true).allowsHitTesting(false)
                            .background(NativeLayoutMarker("plan-settings-chevron-" + title))
                    }
                }
                .padding(.horizontal, ElephantoSectionMetrics.inset)
                .frame(minHeight: ElephantoSectionMetrics.headerHeight)
                .background {
                    if disclosureEnabled {
                        // One disclosure target spans the header behind its visual content.
                        // The accessory remains an independent foreground control.
                        KeyboardButton {
                            playControlSound()
                            expanded.wrappedValue.toggle()
                        } label: {
                            Color.clear.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).elephantoKeyboardFocusable()
                        .keyboardControlLabel("\(expanded.wrappedValue ? "Collapse" : "Expand") " + title)
                        .accessibilityValue(summary + " · " + (expanded.wrappedValue ? "Expanded" : "Collapsed"))
                        .quickHelp("\(expanded.wrappedValue ? "Hide" : "Show") " + title + " settings")
                    }
                }
                .elephantoSectionHeaderBackground()
                .background(NativeLayoutMarker("plan-settings-header-" + title))
            }
            if let notice = archive ? controller.planArchiveNotice : controller.planScheduleNotice {
                let role = archive ? "archive" : "schedule"
                let reset = archive && !controller.refreshEnabled && notice.isError
                PlanWarningCard(notice: notice, id: "plan-warning-" + role, role: role,
                    actionLabel: reset ? .footer("Use default archive storage") : nil,
                    action: { controller.resetArchiveStorageFolders() })
                    .padding(.horizontal, ElephantoSectionMetrics.inset).padding(.vertical, 6)
            }
            if disclosureEnabled && expanded.wrappedValue {
                ElephantoSectionDivider()
                content()
            }
        }
        .controlSize(ElephantoControlMetrics.standardControlSize)
        .remindersPanel(fill: panelColor, border: borderColor)
        .background(NativeLayoutMarker("plan-settings-section-" + title))
    }

    private func planSettingsHeading(title: String, symbol: String, tint: Color, summary: String,
        expanded: Bool, showsSummary: Bool, help: String?, headerHovered: Bool, feedbackTrigger: Int) -> some View {
        HStack(spacing: 10) {
            ElephantoInformationSymbol(systemName: symbol)
                .modifier(PlanSetupIconFeedback(hovered: headerHovered, trigger: feedbackTrigger))
                .font(.system(size: 15, weight: .semibold))
                .elephantoIconTile(tint: tint, size: ElephantoSectionMetrics.iconSize)
                .accessibilityHidden(true)
                .background(NativeLayoutMarker("plan-settings-heading-icon-" + title))
                .allowsHitTesting(false)
            Text(title).font(ElephantoSectionMetrics.titleFont)
                .accessibilityAddTraits(.isHeader)
                .background(NativeLayoutMarker("section-title-" + title))
                .allowsHitTesting(false)
            if let help {
                ElephantoInfoHelp(text: help, label: "About " + title)
                    .background(NativeLayoutMarker("plan-settings-help-" + title))
            }
            Spacer(minLength: 8)
            if showsSummary && !expanded {
                Text(summary).font(ElephantoTypography.supporting).foregroundStyle(ElephantoSecondaryText())
                    .lineLimit(2).multilineTextAlignment(.trailing)
                    .allowsHitTesting(false)
            }
        }
        .frame(minHeight: ElephantoSectionMetrics.headerHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Selected compact editor

    private var compactPlanSetupRow: some View {
        HStack(spacing: 18) {
            compactPlanTitle
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .background(NativeLayoutMarker("compact-plan-title-region"))
            PlanModeSegments(controller: controller, hasBegunNewPlan: $hasBegunNewPlan)
                .fixedSize(horizontal: true, vertical: false)
                .background(NativeLayoutMarker("compact-plan-modes"))
        }
        .modifier(FolderPickerHeaderStyle(trailingInset: 0))
        .background(NativeLayoutMarker("compact-plan-setup"))
    }

    @ViewBuilder private var compactPlanTitle: some View {
        if controller.isNewElephantoPlan {
            HStack(spacing: 8) {
                Image(systemName: "folder.fill").font(.system(size: 20))
                    .foregroundStyle(accentTheme == .lime ? accentTheme.foreground(for: colorScheme)
                                     : ElephantoReadableTint.color(blue, for: colorScheme))
                    .elephantoFolderHoverFeedback().elephantoIconEntrance()
                    .frame(width: 20, height: 20).accessibilityHidden(true)
                Text(controller.source.isEmpty ? "New Elephanto" : URL(fileURLWithPath: controller.source).lastPathComponent)
                    .font(.system(size: 20, weight: .bold)).lineLimit(1).truncationMode(.middle)
                FolderFinderButton(tint: blue, action: controller.openSourceFolder)
                    .disabled(controller.source.isEmpty)
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 42, alignment: .leading)
        } else {
            ScheduleFolderSelector(controller: controller, allowedPlanIDs: presentationVisiblePlanIDs, accentColor: blue)
                .frame(minWidth: 0, maxWidth: .infinity)
        }
    }

    var compactPlanFolders: some View {
        let reason = controller.isNewElephantoPlan ? nil : controller.backupFailureReason
        let hasSecondary = controller.secondaryDestinationEnabled && !controller.secondaryTarget.isEmpty
        let recoveryDestination = CompactPlanStatusBinding.recoveryDestination(reason: reason,
            recordedDestination: controller.backupFailureDestinationTarget, accessEndpoint: controller.folderAccessEndpoint,
            source: controller.source, saved: controller.backupConfiguration(useSavedSchedule: true),
            displayedDestinations: hasSecondary ? [controller.displayedDestination, controller.secondaryTarget]
                : [controller.displayedDestination])
        let recoveryOwner = recoveryDestination ?? compactPlanSharedServiceRecoveryTarget
            ?? (reason?.isScheduleControlsFailure == true ? controller.displayedDestination : nil)
        let destinationAccessMessage = recoveryDestination.flatMap { destination -> String? in
            guard controller.folderAccessEndpoint == .destination, reason?.kind == .permission,
                  let message = controller.folderAccessMessage else { return nil }
            let typedTargetMatches = controller.backupFailureDestinationTarget.map {
                BackupPaths.destinationIdentity($0) == BackupPaths.destinationIdentity(destination)
            } ?? false
            guard typedTargetMatches || reason == .diagnostic(message, source: controller.source, target: destination) else { return nil }
            return message
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                TusksIcon(width: 28, height: 24)
                    .elephantoArtworkHoverFeedback().elephantoIconEntrance()
                    .frame(width: 34, height: 34)
                    .elephantoBalancedGlass(tint: blue, radius: 8, surface: .icon)
                    .background(blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
                    .background(NativeLayoutMarker("compact-plan-tusks-icon"))
                Text("Tusks").font(ElephantoSectionMetrics.titleFont)
                    .accessibilityAddTraits(.isHeader)
                    .background(NativeLayoutMarker("compact-plan-tusks-title"))
            }
            .padding(.horizontal, ElephantoSectionMetrics.inset)
            .padding(.vertical, ElephantoSectionMetrics.headerVerticalInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .elephantoSectionHeaderBackground()
            if !controller.isNewElephantoPlan || planTusksExpanded {
            ElephantoSectionDivider()
            compactPlanSource
            ElephantoSectionDivider()
            compactPlanDestination(secondary: false,
                recovery: recoveryOwner == controller.displayedDestination ? reason : nil,
                accessMessage: recoveryDestination == controller.displayedDestination ? destinationAccessMessage : nil)
            ElephantoSectionDivider()
            if hasSecondary {
                compactPlanDestination(secondary: true,
                    recovery: recoveryOwner == controller.secondaryTarget ? reason : nil,
                    accessMessage: recoveryDestination == controller.secondaryTarget ? destinationAccessMessage : nil)
            } else {
                compactPlanSecondarySetup
                if let issue = controller.planFolderConflict(secondary: true) {
                    PlanFolderWarning(issue: issue, secondary: true, controller: controller)
                        .padding(.horizontal, ElephantoSectionMetrics.inset)
                        .padding(.bottom, 6)
                }
            }
            ElephantoSectionDivider()
            compactPlanAccessNotice(destinationOwnsRecovery: recoveryOwner != nil,
                destinationOwnsAccessNotice: destinationAccessMessage != nil)
            }
        }
        .remindersPanel(fill: panelColor, border: borderColor)
        .background(NativeLayoutMarker("compact-plan-folders"))
        .padding(.top, controller.isNewElephantoPlan ? 0 : ElephantoPageLayout.sectionSpacing)
        .onAppear { expandedPlanDestinationStatuses.removeAll() }
        .onChange(of: controller.selectedScheduleID) { _ in expandedPlanDestinationStatuses.removeAll() }
        .onChange(of: controller.isNewElephantoPlan) { _ in expandedPlanDestinationStatuses.removeAll() }
        .task(id: controller.dashboardDataRequest) {
            if !controller.isNewElephantoPlan, let request = controller.dashboardDataRequest {
                await dashboardData.refresh(request)
            }
        }
    }

    /// App-wide service recovery lives in one saved status eye. Unsaved or
    /// missing folder anchors keep the exterior fallback rather than losing it.
    private var compactPlanSharedServiceRecoveryTarget: String? {
        guard !controller.isNewElephantoPlan,
              controller.backupFailureReason?.isAppWideServiceFailure == true,
              let saved = controller.backupConfiguration(useSavedSchedule: true) else { return nil }
        let targets = [controller.displayedDestination]
            + (controller.secondaryDestinationEnabled ? [controller.secondaryTarget] : [])
        return targets.first {
            !$0.isEmpty && CompactPlanStatusBinding.matchesSavedDestination(
                target: $0, source: controller.source, saved: saved)
        }
    }

    /// Source incidents have one shared owner, independent of destination eyes.
    /// An unsaved source edit cannot inherit another source's recovery controls.
    private var compactPlanSourceOwnsAccess: Bool { controller.savedSourceAccessIncident != nil }

    private var compactPlanSourceStatusKey: String {
        (controller.selectedScheduleID ?? "draft") + "|source-access|"
            + BackupPaths.destinationIdentity(controller.savedSourceAccessIncident?.sourcePath ?? controller.source)
    }

    private var compactPlanSource: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                compactPlanIcon("folder", tint: blue)
                VStack(alignment: .leading, spacing: controller.source.isEmpty ? (controller.isNewElephantoPlan ? 2 : 4) : 0) {
                    HStack(spacing: 6) {
                        Text("Source Folder").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(ElephantoActionText(tint: blue))
                            .background(NativeLayoutMarker("compact-plan-source-title"))
                        if compactPlanSourceOwnsAccess { compactPlanSourceStatusDisclosure }
                    }.frame(minHeight: 32)
                    compactPlanFolderPathRow(controller.source, secondary: nil, empty: "Choose a folder to back up")
                }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            if let issue = controller.planFolderConflict(secondary: nil) {
                PlanFolderWarning(issue: issue, secondary: nil, controller: controller)
            }
            if compactPlanSourceOwnsAccess,
               expandedPlanDestinationStatuses.contains(compactPlanSourceStatusKey),
               let incident = controller.savedSourceAccessIncident {
                ElephantoSectionDivider()
                SourceAccessRecoveryNotice(path: incident.sourcePath, diagnostic: incident.message,
                    hasUnsavedSource: BackupPaths.destinationIdentity(controller.source) != BackupPaths.destinationIdentity(incident.sourcePath),
                    feedback: controller.folderCheckFeedback(for: nil), actions: [
                        .init(id: "choose-source", title: "Choose again", icon: "folder.badge.plus",
                            keyboardLabel: "Choose Folder Again", help: "Choose the saved Source again without replacing your unsaved edits.",
                            enabled: !controller.isWorking,
                            perform: { playControlSound(); controller.chooseSavedSourceAccessAgain() }),
                        .init(id: "retryAccess", title: "Retry access", icon: "arrow.clockwise",
                            help: "Retry access to this saved Source.", enabled: !controller.isWorking,
                            isChecking: controller.folderCheckFeedback(for: nil)?.isChecking == true,
                            isRetry: true,
                            perform: { playControlSound(); controller.retryFolderAccess() }),
                        .init(id: "accessSettings", title: "Access settings", icon: "gearshape",
                            help: "Open macOS Files and Folders permissions.",
                            perform: { playControlSound(); controller.openFolderAccessSettings() })
                    ])
                    .background(NativeLayoutMarker("compact-plan-source-access-details"))
            }
        }
        .padding(.horizontal, ElephantoSectionMetrics.inset).padding(.vertical, 6)
        .background(NativeLayoutMarker("compact-plan-source"))
    }

    private var compactPlanSourceStatusDisclosure: some View {
        let expanded = expandedPlanDestinationStatuses.contains(compactPlanSourceStatusKey)
        let edited = controller.savedSourceAccessIncident.map {
            BackupPaths.destinationIdentity($0.sourcePath) != BackupPaths.destinationIdentity(controller.source)
        } ?? false
        let title = edited ? "Saved Source access required" : "Access required"
        return KeyboardButton {
            playControlSound()
            if expanded { expandedPlanDestinationStatuses.remove(compactPlanSourceStatusKey) }
            else { expandedPlanDestinationStatuses.insert(compactPlanSourceStatusKey) }
        } label: {
            HStack(spacing: 5) {
                PlanStatusDot(color: .orange, active: false)
                Text(title).font(.system(size: 11, weight: .semibold))
                Image(systemName: expanded ? "eye.slash" : "eye")
                    .font(.system(size: 12, weight: .semibold)).frame(width: 16).accessibilityHidden(true)
            }
            .foregroundStyle(ElephantoReadableTint(Color.orange))
            .padding(.horizontal, 8).frame(height: 27)
            .background(Color.orange.opacity(colorScheme == .dark ? 0.18 : 0.10), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.32), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .elephantoPlainGlassButton(radius: 8).elephantoKeyboardFocusable().fixedSize()
        .elephantoClickableShape(cornerRadius: 8)
        .keyboardControlLabel("\(expanded ? "Hide" : "Show") Source Folder access status")
        .accessibilityValue("\(title) · \(expanded ? "Expanded" : "Collapsed")")
        .quickHelp("\(expanded ? "Hide" : "Show") source access details")
        .background(NativeLayoutMarker("compact-plan-source-access-eye"))
    }

    private var compactPlanEditingDisabled: Bool {
        controller.isWorking || (controller.selectedScheduleIsStopped && !controller.isNewElephantoPlan)
    }

    private func compactPlanIcon(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 18, weight: .medium))
            .elephantoIconHoverFeedback().elephantoIconEntrance()
            .elephantoIconTile(tint: tint, size: 34).accessibilityHidden(true)
    }

    private func compactPlanPath(_ path: String, secondary: Bool?, empty: String) -> some View {
        let title = secondary.map { $0 ? "Secondary Elephanto" : "Primary Elephanto" } ?? "Source Folder"
        let roleID = secondary.map { $0 ? "secondary" : "primary" } ?? "source"
        let roleTint = secondary.map { $0 ? ElephantoDestinationColor.secondary(for: colorScheme)
            : ElephantoDestinationColor.primaryRole(for: colorScheme) }
            ?? ElephantoDestinationColor.source(for: colorScheme)
        return Group {
            if path.isEmpty && (secondary != nil || controller.isNewElephantoPlan) {
                Text(secondary == nil ? "\"Choose a folder to get started\"" : empty)
                    .font(ElephantoTypography.folderPath).fontWeight(.regular)
                    .foregroundStyle(ElephantoSecondaryText())
                    .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                    .background(NativeLayoutMarker(secondary == nil ? "new-plan-empty-source-placeholder"
                        : "plan-empty-backup-placeholder-" + roleID))
            } else {
            FinderFolderLink(path: path, title: title, tint: blue,
            displayText: path.isEmpty ? empty : nil,
            accessibilityLabelOverride: "Open \(title) in Finder",
            normalColor: .primary, fillsAvailableWidth: true, breadcrumbTint: roleTint) {
                if let secondary {
                    if secondary { controller.openSecondaryDestinationFolder() } else { controller.openDestinationFolder() }
                } else { controller.openSourceFolder() }
            }
            .contextMenu {
                Button { controller.openReferencedFolder(path: path, role: title) } label: {
                    Label("Open in Finder", systemImage: "folder")
                }.disabled(path.isEmpty)
                Button { copyPath(path, name: title) } label: { Label("Copy Path", systemImage: "doc.on.doc") }
                    .disabled(path.isEmpty)
                if let secondary, !path.isEmpty,
                   secondary || (!controller.isNewElephantoPlan && controller.secondaryDestinationEnabled && !controller.secondaryTarget.isEmpty) {
                    Divider()
                    Button(role: .destructive) {
                        compactPlanRemoveDestination(secondary: secondary)
                    } label: {
                        Text(secondary ? "Remove Secondary Elephanto" : "Remove Primary and promote Secondary")
                    }.disabled(compactPlanEditingDisabled)
                }
            }
            .accessibilityAction(named: "Copy Path") { copyPath(path, name: title) }
            .accessibilityAction(named: "Open in Finder") {
                controller.openReferencedFolder(path: path, role: title)
            }
            }
        }
            .modifier(PlanFolderPathSurface(showsBackground: true, horizontalInset: 8,
                backgroundMarker: "compact-plan-path-frame-" + roleID))
            .background(NativeLayoutMarker("compact-plan-path-surface-" + roleID))
            .frame(minWidth: 80, idealWidth: 240, maxWidth: .infinity, alignment: .leading)
    }

    private func compactPlanFolderPathRow(_ path: String, secondary: Bool?, empty: String) -> some View {
        HStack(spacing: 14) {
            compactPlanPath(path, secondary: secondary, empty: empty)
            compactPlanFolderActions(secondary: secondary)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(NativeLayoutMarker("compact-plan-path-row-" + (secondary.map { $0 ? "secondary" : "primary" } ?? "source")))
    }

    private func compactPlanFolderActions(secondary: Bool?) -> some View {
        let title = secondary.map { $0 ? "Secondary Elephanto" : "Primary Elephanto" } ?? "Source Folder"
        return HStack(spacing: 8) {
            Group {
                if let secondary,
                   secondary ? !controller.secondaryTarget.isEmpty
                       : (!controller.isNewElephantoPlan && controller.secondaryDestinationEnabled && !controller.secondaryTarget.isEmpty) {
                    CompactPlanDestinationRemovalButton(secondary: secondary) {
                        compactPlanRemoveDestination(secondary: secondary)
                    }.disabled(compactPlanEditingDisabled)
                } else { Color.clear.frame(height: 24).allowsHitTesting(false).accessibilityHidden(true) }
            }.frame(width: 24)
            PlanChooseFolderButton {
                playControlSound()
                if let secondary {
                    if secondary { controller.chooseSecondaryTarget() } else { controller.chooseTarget() }
                } else { controller.chooseSource() }
            }
            .keyboardControlLabel("Choose \(title)").quickHelp("Choose \(title)")
            .disabled(compactPlanEditingDisabled)
            .frame(width: 92, alignment: .trailing)
            .background(NativeLayoutMarker("compact-plan-choose-slot-" + (secondary.map { $0 ? "secondary" : "primary" } ?? "source")))
        }.fixedSize(horizontal: true, vertical: false)
    }

    private func compactPlanRemoveDestination(secondary: Bool) {
        guard !compactPlanEditingDisabled else { return }
        playControlSound()
        if secondary && controller.isNewElephantoPlan { controller.removeSecondaryDestination() }
        else { (secondary ? DestinationRemovalConfirmation.secondary : .primary).request(in: controller) }
    }

    private var compactPlanSecondarySetup: some View {
        HStack(spacing: 14) {
            ElephantoDestinationIcon(color: teal, secondary: true, tileSize: 34, symbolSize: 18)
                .elephantoIconEntrance()
            VStack(alignment: .leading, spacing: 4) {
                compactPlanDestinationHeading(secondary: true)
                Text("Keep a second copy of your backup on another drive or a writable network folder.")
                    .font(.system(size: 12)).foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            KeyboardButton {
                playControlSound()
                controller.chooseSecondaryTarget()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "externaldrive.badge.plus").accessibilityHidden(true)
                    Text("Set up secondary")
                }.font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accentTheme.onFill(for: colorScheme)).padding(.horizontal, 12).frame(height: 32)
                    .elephantoBalancedGlass(tint: appAccent, radius: 8, surface: .badge)
                    .background(appAccent, in: RoundedRectangle(cornerRadius: 8))
                    .modifier(ElephantoNativeCompactHoverGlow(tint: accentTheme.filledHoverBorder(for: colorScheme), radius: 8,
                        marker: "plan-secondary-setup-hover"))
                    .contentShape(RoundedRectangle(cornerRadius: 8))
            }
            .customHoverHighlight().buttonStyle(.plain).elephantoKeyboardFocusable()
            .elephantoClickableShape(cornerRadius: 8)
            .keyboardControlLabel("Set up Secondary Elephanto")
            .disabled(compactPlanEditingDisabled)
        }
        .padding(.horizontal, ElephantoSectionMetrics.inset).padding(.vertical, 15)
        .background(teal.opacity(colorScheme == .dark ? 0.035 : 0.018))
        .background(NativeLayoutMarker("compact-plan-secondary-setup"))
    }

    private func compactPlanDestination(secondary: Bool, recovery: BackupFailureReason?, accessMessage: String?) -> some View {
        let tint = secondary ? teal : primaryRoleColor
        let title = secondary ? "Secondary Elephanto" : "Primary Elephanto"
        let path = secondary ? controller.secondaryTarget : controller.displayedDestination
        let enabled = !secondary || controller.secondaryDestinationEnabled
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 14) {
                ElephantoDestinationIcon(color: tint, secondary: secondary, tileSize: 34, symbolSize: 18)
                    .elephantoIconEntrance()
                    .background(NativeLayoutMarker("compact-plan-identity-icon-\(secondary ? "secondary" : "primary")"))
                VStack(alignment: .leading, spacing: path.isEmpty ? 4 : 0) {
                    compactPlanDestinationTitle(secondary: secondary, recovery: recovery)
                        .frame(minHeight: 32)
                    if enabled {
                        compactPlanFolderPathRow(path, secondary: secondary,
                            empty: secondary ? "Choose a backup folder" : "\"Choose a primary backup folder\"")
                    }
                }
                .background(NativeLayoutMarker("compact-plan-identity-text-\(secondary ? "secondary" : "primary")"))
            }
            if enabled {
                if let issue = controller.planFolderConflict(secondary: secondary) {
                    PlanFolderWarning(issue: issue, secondary: secondary, controller: controller)
                } else {
                    compactPlanExternalReadiness(secondary: secondary, path: path)
                }
                if !controller.isNewElephantoPlan,
                   expandedPlanDestinationStatuses.contains(compactPlanStatusKey(secondary: secondary)) {
                    VStack(alignment: .leading, spacing: 9) {
                        ElephantoSectionDivider()
                            .background(NativeLayoutMarker("compact-plan-status-divider-\(secondary ? "secondary" : "primary")"))
                        VStack(alignment: .leading, spacing: 9) {
                            compactPlanDestinationStatus(target: path, secondary: secondary,
                                recovery: recovery, accessMessage: accessMessage)
                        }
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .elephantoBalancedGlass(tint: tint, radius: 8, surface: .badge)
                        .background(tint.opacity(colorScheme == .dark ? 0.13 : 0.055),
                            in: RoundedRectangle(cornerRadius: 8))
                        .background(NativeLayoutMarker("compact-plan-status-shade-\(secondary ? "secondary" : "primary")"))
                    }.padding(.leading, 48)
                }
            }
        }
        .padding(.horizontal, ElephantoSectionMetrics.inset).padding(.vertical, 6)
        .accessibilityElement(children: .contain).accessibilityLabel(title)
        .background(NativeLayoutMarker("compact-plan-destination-\(secondary ? "secondary" : "primary")"))
    }

    @ViewBuilder
    private func compactPlanExternalReadiness(secondary: Bool, path: String) -> some View {
        let row = controller.newPlanExternalRow(secondary: secondary)
        let checking = controller.newPlanExternalChecking && path.hasPrefix("/Volumes/")
            && controller.newPlanExternalRequest.destinations.contains { $0.role == (secondary ? 1 : 0) }
        if !controller.newPlanExternalChecking && controller.proposedFolderNeedsCreation(secondary: secondary) {
            Text("This folder is missing. Saving the plan will create it. Choose another folder if it moved.")
                .font(.system(size: 12)).foregroundStyle(ElephantoSecondaryText())
                .fixedSize(horizontal: false, vertical: true).padding(.leading, 48)
                .background(NativeLayoutMarker("plan-warning-create-" + (secondary ? "secondary" : "primary")))
        }
        if row != nil || checking {
            ExternalDestinationCheckRibbon(row: row, checking: controller.newPlanExternalChecking,
                secondary: secondary, siblings: controller.planStorageRows) {
                playControlSound(); controller.refreshNewPlanExternalStorage(forceSource: true)
            }.padding(.leading, 48).padding(.vertical, 5)
        }
    }

    private func compactPlanDestinationHeading(secondary: Bool) -> some View {
        HStack(spacing: 5) {
            Text(secondary ? "Secondary Elephanto" : "Primary Elephanto")
                .background(NativeLayoutMarker("compact-plan-destination-heading-\(secondary ? "secondary" : "primary")"))
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(ElephantoReadableTint(secondary ? teal : primaryRoleColor))
            .fixedSize(horizontal: true, vertical: false)
            if let row = controller.newPlanExternalRow(secondary: secondary), row.ready {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(green).accessibilityHidden(true)
                    .quickHelp(row.help)
                    .background(NativeLayoutMarker("new-plan-external-indicator-" + (secondary ? "secondary" : "primary")))
            }
            compactPlanFolderHelp(secondary: secondary)
        }
    }

    private func compactPlanDestinationTitle(secondary: Bool, recovery: BackupFailureReason?) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                compactPlanDestinationHeading(secondary: secondary)
                if secondary && !controller.secondaryDestinationEnabled {
                    Text(controller.secondaryTarget.isEmpty ? "Not set up yet" : "Not enabled")
                        .font(.system(size: 12)).foregroundStyle(ElephantoSecondaryText())
                }
            }
            if !controller.isNewElephantoPlan && (!secondary || controller.secondaryDestinationEnabled) {
                compactPlanStatusDisclosure(secondary: secondary, recovery: recovery)
            }
        }
    }

    private func compactPlanStatusKey(secondary: Bool) -> String {
        let path = secondary ? controller.secondaryTarget : controller.displayedDestination
        return (controller.selectedScheduleID ?? "draft") + "|" + BackupPaths.destinationIdentity(controller.source)
            + "|" + BackupPaths.destinationIdentity(path)
    }

    private func compactPlanStatusDisclosure(secondary: Bool, recovery: BackupFailureReason?) -> some View {
        let path = secondary ? controller.secondaryTarget : controller.displayedDestination
        let states = dashboardData.snapshot(for: controller.dashboardDataRequest)?.states ?? []
        let saved = controller.backupConfiguration(useSavedSchedule: true)
        let state = CompactPlanStatusBinding.state(target: path, source: controller.source, saved: saved, states: states)
        let presentation = state.map {
            SyncStatusPresentation.forDestination($0, planState: controller.syncState,
                syncMode: controller.selectedScheduleSyncMode,
                hasDestinationProblem: states.contains { $0.recoveryFailure != nil }, blue: blue, green: green)
        }
        let isSaved = CompactPlanStatusBinding.matchesSavedDestination(target: path, source: controller.source, saved: saved)
        let pendingRecovery = state?.recoveryFailure == nil ? recovery : nil
        let title = (pendingRecovery?.isAppWideServiceFailure == true ? presentation?.title : pendingRecovery?.title)
            ?? presentation?.title ?? (isSaved ? "Checking" : "Unsaved folder")
        let usesTheme = pendingRecovery == nil && presentation?.usesAppAccent == true
        let color = pendingRecovery.map { $0.kind == .backupInProgress ? blue : Color.orange }
            ?? (presentation?.usesAppAccent == true ? accentTheme.foreground(for: colorScheme) : presentation?.color) ?? blue
        let key = compactPlanStatusKey(secondary: secondary)
        let expanded = expandedPlanDestinationStatuses.contains(key)
        let role = secondary ? "Secondary Elephanto" : "Primary Elephanto"
        return KeyboardButton {
            playControlSound()
            if expanded { expandedPlanDestinationStatuses.remove(key) }
            else { expandedPlanDestinationStatuses.insert(key) }
        } label: {
            HStack(spacing: 4) {
                PlanStatusDot(color: color, active: pendingRecovery == nil && presentation?.animatesAsHealthy == true)
                Text(title).font(.system(size: 10.5, weight: .semibold))
                Image(systemName: expanded ? "eye.slash" : "eye")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 14)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(ElephantoReadableTint(color))
            .padding(.horizontal, 7).frame(height: 24)
            .background(usesTheme ? accentTheme.subtleSurface(for: colorScheme) : color.opacity(colorScheme == .dark ? 0.18 : 0.10),
                        in: Capsule())
            .overlay(Capsule().strokeBorder(usesTheme ? accentTheme.border(for: colorScheme).opacity(0.5) : color.opacity(0.32), lineWidth: 1))
            .contentShape(Capsule())
        }
        .elephantoPlainGlassButton(radius: 12).elephantoKeyboardFocusable().fixedSize()
        .elephantoClickableShape(cornerRadius: .infinity)
        .keyboardControlLabel("\(expanded ? "Hide" : "Show") \(role) status")
        .accessibilityValue("\(title) · \(expanded ? "Expanded" : "Collapsed")")
        .quickHelp("\(expanded ? "Hide" : "Show") sync details for \(role)")
    }

    @ViewBuilder private func compactPlanFolderHelp(secondary: Bool) -> some View {
        if secondary {
            ElephantoInfoHelp(text: "Use another drive or a writable network folder.",
                label: "About Secondary Elephanto folder")
        } else {
            ElephantoInfoHelp(text: "Choose a folder for this plan. To prefill a location for new plans, go to Settings → Advanced Settings.",
                label: "About Primary Elephanto folder")
        }
    }

    @ViewBuilder
    private func compactPlanDestinationStatus(target: String, secondary: Bool,
                                              recovery: BackupFailureReason?, accessMessage: String?) -> some View {
        let request = controller.dashboardDataRequest
        let states = dashboardData.snapshot(for: request)?.states ?? []
        let saved = controller.backupConfiguration(useSavedSchedule: true)
        let state = CompactPlanStatusBinding.state(target: target, source: controller.source, saved: saved, states: states)
        let candidateReason = state?.recoveryFailure ?? recovery
        // Source permission recovery has one plan-level owner. Destination
        // snapshots mirror that incident, but must not repeat its controls.
        let sourceOwnedByPlan = compactPlanSourceOwnsAccess && candidateReason?.kind == .permission
            && saved.map { candidateReason?.path.map(BackupPaths.destinationIdentity)
                == BackupPaths.destinationIdentity($0.source) } == true
        let reason = sourceOwnedByPlan
            ? state?.archiveFailureReason.flatMap { $0 == candidateReason ? nil : $0 }
            : candidateReason
        let recoveryTarget = state?.target ?? (recovery == nil ? nil : saved?.destinationTargets.first {
            BackupPaths.destinationIdentity($0) == BackupPaths.destinationIdentity(target)
        }) ?? target
        let folderCheck = sourceOwnedByPlan || (state == nil && recovery == nil)
            ? nil : controller.folderCheckFeedback(for: recoveryTarget)
        if let state {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    compactPlanMetrics(state: state, vertical: false)
                }
                VStack(alignment: .leading, spacing: 12) {
                    compactPlanMetrics(state: state, vertical: true)
                }
            }
        } else {
            Text(CompactPlanStatusBinding.matchesSavedDestination(target: target, source: controller.source, saved: saved)
                ? "Checking backup status…" : "Save this folder selection to see its status")
                .font(.system(size: 12)).foregroundStyle(ElephantoSecondaryText())
        }
        if let message = accessMessage {
            compactPlanFolderAccessNotice(message: message, target: recoveryTarget, secondary: secondary)
        }
        if reason?.isScheduleControlsFailure == true, let saved {
            HStack(spacing: 6) {
                Text("Saved plan Source:").fixedSize()
                FolderPathBreadcrumbLabel(path: saved.source, title: "Saved plan Source", tint: ElephantoDestinationColor.source(for: colorScheme))
            }.font(ElephantoTypography.supporting)
                .foregroundStyle(ElephantoSecondaryText())
        }
        if accessMessage == nil || reason != recovery {
            if let reason { BackupFailureNotice(reason: reason, displayedDestinationPath: recoveryTarget) }
            else if let state, controller.archivalStatus(for: state).needsNotice {
                ArchivalStatusNotice(status: controller.archivalStatus(for: state))
            }
            if reason != nil || (!sourceOwnedByPlan && state?.verification == "Needs attention") || folderCheck != nil {
                BackupRecoveryControls(actions: backupRecoveryActions(reason: reason),
                    isWorking: controller.isWorking,
                    folderCheck: (reason?.isAppWideServiceFailure == true || reason?.isScheduleControlsFailure == true) ? nil : folderCheck,
                    destinationLabel: (reason?.isAppWideServiceFailure == true || reason?.isScheduleControlsFailure == true) ? nil : (secondary ? "Secondary Elephanto" : "Primary Elephanto"),
                    identifierPrefix: "compactPlanRecovery-\(secondary ? "secondary" : "primary")-") { action in
                        performBackupRecovery(action, target: (reason?.isAppWideServiceFailure == true || reason?.isScheduleControlsFailure == true) ? nil : recoveryTarget)
                    }
            }
        }
        if let shared = recovery, (shared.isAppWideServiceFailure || shared.isScheduleControlsFailure), reason != shared {
            BackupFailureNotice(reason: shared)
            backupRecoveryControls(reason: shared, target: nil)
        }
    }

    @ViewBuilder
    private func compactPlanMetrics(state: BackupController.DestinationBackupState, vertical: Bool) -> some View {
        if controller.selectedScheduleSyncMode != .archiveOnly {
            compactPlanMetric(controller.selectedScheduleSyncMode == .live ? "Last Live Sync" : "Last Snapshot Sync",
                value: state.lastChangedSync.map { BackupTimeDisplay.dateTime($0, format: hourFormat) } ?? "Not recorded",
                symbol: controller.selectedScheduleSyncMode.icon)
            if !vertical { compactPlanMetricDivider }
        }
        compactPlanMetric("Last Archive", value: controller.selectedScheduleUsesArchives
            ? state.lastArchive.map { BackupTimeDisplay.dateTime($0, format: hourFormat) } ?? "Not recorded" : "Not enabled",
            symbol: "archivebox", protection: controller.selectedScheduleUsesArchives ? state.lastArchiveIsProtected : nil)
        if controller.selectedScheduleUsesArchives {
            if !vertical { compactPlanMetricDivider }
            compactPlanMetric("Next Archive Run", value: controller.nextArchiveRunSummary(for: state, hourFormat: hourFormat),
                symbol: "calendar.badge.clock", futureProtection: selectedArchiveRefreshProtection)
        }
    }

    private var compactPlanMetricDivider: some View {
        Rectangle().fill(borderColor).frame(width: 1, height: 32).accessibilityHidden(true)
    }

    private func compactPlanMetric(_ title: String, value: String, symbol: String, protection: Bool? = nil,
                                   futureProtection: ArchiveRefreshProtectionStatus? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).elephantoIconHoverFeedback().elephantoIconEntrance()
                .font(.system(size: 17)).foregroundStyle(ElephantoReadableTint(blue))
                .frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(title).font(.system(size: 11)).foregroundStyle(ElephantoSecondaryText())
                    if let protection {
                        Image(systemName: protection ? "lock.fill" : "lock.open")
                            .elephantoIconHoverFeedback().elephantoIconEntrance()
                            .font(.system(size: 11)).foregroundStyle(ElephantoReadableTint(protection ? .green : .orange))
                            .accessibilityLabel(protection ? "Last archive encrypted" : "Last archive not encrypted")
                    }
                    if let futureProtection { ArchiveRefreshProtectionIcon(status: futureProtection) }
                }
                Text(value).font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func compactPlanAccessNotice(destinationOwnsRecovery: Bool, destinationOwnsAccessNotice: Bool) -> some View {
        if !controller.isNewElephantoPlan {
            if let message = controller.folderAccessMessage {
                if !destinationOwnsAccessNotice && !compactPlanSourceOwnsAccess { compactPlanFolderAccessNotice(message: message).padding(12) }
            } else if !destinationOwnsRecovery, let reason = controller.backupFailureReason {
                VStack(alignment: .leading, spacing: 8) {
                    BackupFailureNotice(reason: reason)
                    backupRecoveryControls(reason: reason, target: controller.backupFailureDestinationTarget)
                }.padding(12)
            }
        }
    }

    private func compactPlanFolderAccessNotice(message: String, target: String? = nil, secondary: Bool = false) -> some View {
        FolderAccessNotice(title: controller.folderAccessTitle, message: message,
            chooseAgain: controller.folderAccessEndpoint == nil ? nil : {
                playControlSound()
                if secondary { controller.chooseSecondaryTarget() }
                else { controller.chooseDeniedFolderAgain() }
            }, retryAccess: {
                playControlSound(); controller.retryFolderAccess(target: target)
            }, openSettings: {
                playControlSound(); controller.openFolderAccessSettings()
            }, feedback: controller.folderCheckFeedback(for: target))
    }

}

/// Use the shared native hover callback; the gloss is a single paint layer
/// independent of the sliding accepted-mode selection.
private struct PlanModeHoverGlow: ViewModifier {
    let isNew: Bool
    let selected: Bool
    @Environment(\.elephantoControlHover) private var hover
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var theme

    func body(content: Content) -> some View {
        content.modifier(ElephantoCompactHoverGlow(active: hover?.hovered == true,
            tint: selected ? theme.filledHoverBorder(for: scheme) : StorageWorkspacePalette.explorerAccent(theme, scheme),
            radius: 7, marker: isNew ? "plan-mode-glow-new" : "plan-mode-glow-modify"))
    }
}

/// One moving highlight behind two stationary buttons. The accepted controller
/// mode is the only source of selection, including after an unsaved-edits prompt.
@MainActor
struct PlanModeSegments: View {
    @ObservedObject var controller: BackupController
    @Binding var hasBegunNewPlan: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var theme
    @Environment(\.layoutDirection) private var direction
    private var motion = ElephantoMotion()

    init(controller: BackupController, hasBegunNewPlan: Binding<Bool>) {
        self.controller = controller
        _hasBegunNewPlan = hasBegunNewPlan
    }

    private let spacing: CGFloat = 2
    private let height: CGFloat = 28
    private let shape = RoundedRectangle(cornerRadius: 7)
    private var selected: Bool { controller.isNewElephantoPlan }
    private var canGlide: Bool {
        motion.enabled && !controller.isWorking && controller.hasInstalledSchedule && controller.alertMessage == nil
    }
    private func width(_ isNew: Bool) -> CGFloat { isNew ? 110 : 132 }
    private func start(_ isNew: Bool) -> CGFloat { isNew ? width(false) + spacing : 0 }

    private func choose(_ isNew: Bool) {
        guard !controller.isWorking, isNew || controller.hasInstalledSchedule else { return }
        controller.setNewElephantoPlan(isNew)
        if isNew && selected { hasBegunNewPlan = true }
    }

    // Scope the Dashboard spring to paint. Neither button, the editor nor the
    // controller action inherits the movement. Leading padding mirrors in RTL.
    private func glide<Paint: View>(_ paint: Paint) -> some View {
        paint.frame(width: width(selected), height: height)
            .padding(.leading, start(selected))
            .animation(canGlide ? .spring(response: 0.24, dampingFraction: 1) : nil, value: selected)
            .id(canGlide)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func label(_ isNew: Bool) -> some View {
        // Apply the same moving contrast to a single copy of each symbol and
        // title. Keep the label's original hover, entrance and keyboard effects.
        Color.primary.opacity(0.78)
            .frame(width: width(isNew), height: height)
            .overlay(alignment: .leading) {
                glide(shape.fill(theme.onFill(for: scheme)))
                    .frame(width: start(true) + width(true), alignment: .leading)
                    .padding(.leading, -start(isNew))
            }
            .mask {
                HStack(spacing: 5) {
                    Image(systemName: isNew ? "plus" : "square.and.pencil")
                        .elephantoIconHoverFeedback().elephantoIconEntrance().accessibilityHidden(true)
                    Text(isNew ? "Create new" : "Modify existing")
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.leading, isNew ? 0 : 4)
                .padding(.trailing, isNew ? 0 : 8)
            }
            .elephantoBalancedGlass(tint: theme.fill(for: scheme), radius: 7, surface: .control)
            .modifier(PlanModeHoverGlow(isNew: isNew, selected: selected == isNew))
            .contentShape(shape)
    }

    var body: some View {
        HStack(spacing: spacing) {
            ForEach([false, true], id: \.self) { isNew in
                KeyboardButton { choose(isNew) } label: { label(isNew) }
                    .customHoverHighlight()
                    .onHorizontalMove { delta in
                        let next = direction == .rightToLeft ? delta < 0 : delta > 0
                        if next != selected { choose(next) }
                    }
                    .buttonStyle(.plain).elephantoKeyboardFocusable()
                    .keyboardControlLabel(isNew ? "New Elephanto Plan" : "Modify Existing Elephanto")
                    .accessibilityValue(selected == isNew ? "Selected" : "Not selected")
                    .disabled(controller.isWorking || (!isNew && !controller.hasInstalledSchedule))
            }
        }
        .background(alignment: .leading) {
            glide(shape.fill(theme.fill(for: scheme))
                .overlay(shape.strokeBorder(theme.border(for: scheme), lineWidth: 1))
                .background(NativeLayoutMarker("compact-plan-mode-selection")))
        }
        .padding(3)
        .background(Color.primary.opacity(scheme == .dark ? 0.12 : 0.065), in: RoundedRectangle(cornerRadius: 10))
        .fixedSize()
    }
}

/// Lifecycle for the delayed page turn. Modal alerts consume a mode change and
/// invalidate work that was queued before their native modal loop started.
struct PlanEditorPageTurnState {
    private(set) var mode: Bool?
    private(set) var progress = 1.0
    private(set) var generation: UInt = 0

    mutating func settle(mode: Bool) {
        generation &+= 1
        self.mode = mode
        progress = 1
    }

    mutating func begin(mode: Bool, alertPending: Bool, motionEnabled: Bool) -> UInt? {
        let priorMode = self.mode
        settle(mode: mode)
        guard let priorMode, priorMode != mode, !alertPending, motionEnabled else { return nil }
        progress = 0
        return generation
    }

    mutating func finish(_ request: UInt) {
        guard request == generation else { return }
        progress = 1
    }

    func presentationProgress(alertPending: Bool, motionEnabled: Bool) -> Double {
        alertPending || !motionEnabled ? 1 : progress
    }
}

/// Turns the single live editor into view; never mounts a second editable form.
struct PlanEditorPageTurn<Content: View>: View {
    let isNew: Bool
    var isPresentingAlert = false
    @ViewBuilder let content: () -> Content
    @State private var turn = PlanEditorPageTurnState()
    private var motion = ElephantoMotion()

    private struct TransitionID: Equatable {
        let isNew: Bool
        let isPresentingAlert: Bool
        let motionEnabled: Bool
    }

    var body: some View {
        content()
            // Resolve identity in the rendering transaction, before the alert
            // presenter queues its native modal loop on the next main-queue turn.
            .modifier(PlanEditorPageTurnTransform(progress: turn.presentationProgress(
                alertPending: isPresentingAlert, motionEnabled: motion.enabled), towardNew: isNew))
            .transaction { transaction in
                if isPresentingAlert {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .background(NativeLayoutMarker("plan-editor-" + (isNew ? "new" : "existing")))
            .task(id: TransitionID(isNew: isNew, isPresentingAlert: isPresentingAlert,
                                   motionEnabled: motion.enabled)) {
                var request: UInt?
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) {
                    request = turn.begin(mode: isNew, alertPending: isPresentingAlert, motionEnabled: motion.enabled)
                }
                guard let request else { return }
                do { try await Task.sleep(nanoseconds: 16_000_000) } catch { return }
                guard !Task.isCancelled, motion.enabled else { return }
                withAnimation(.easeOut(duration: 0.22)) { turn.finish(request) }
            }
            .onChange(of: isPresentingAlert) { _ in
                // Consume both edges synchronously. Dismissing the modal must
                // not replay a mode change whose task was postponed by AppKit.
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { turn.settle(mode: isNew) }
            }
            .onChange(of: motion.enabled) { enabled in
                if !enabled {
                    var transaction = Transaction(); transaction.disablesAnimations = true
                    withTransaction(transaction) { turn.settle(mode: isNew) }
                }
            }
    }
}

struct PlanEditorPageTurnTransform: AnimatableModifier {
    var progress: Double
    let towardNew: Bool
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
    private var remaining: Double { 1 - min(1, max(0, progress.isFinite ? progress : 1)) }
    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees((towardNew ? -1 : 1) * 36 * remaining),
                axis: (x: 0, y: 1, z: 0), anchor: towardNew ? .leading : .trailing, perspective: 0.25)
            .scaleEffect(1 - 0.025 * remaining, anchor: towardNew ? .leading : .trailing)
            .offset(x: (towardNew ? -1 : 1) * 16 * remaining)
            .opacity(1 - 0.24 * remaining)
            .shadow(color: .black.opacity(0.16 * remaining), radius: 10 * remaining, x: 0, y: 4 * remaining)
    }
}

/// Never attach saved history to an unsaved or different source/destination.
enum CompactPlanStatusBinding {
    static func recoveryDestination(reason: BackupFailureReason?, recordedDestination: String?,
        accessEndpoint: FolderAccess.Endpoint?, source: String, saved: BackupConfig?, displayedDestinations: [String]) -> String? {
        guard let reason, let saved, accessEndpoint != .source,
              !reason.isAppWideServiceFailure,
              reason.kind != .backgroundService || (reason.isRecordedServiceDiagnostic && recordedDestination != nil),
              let destination = recordedDestination ?? reason.path, !destination.isEmpty else { return nil }
        let sourceID = BackupPaths.destinationIdentity(saved.source)
        guard reason.path.map(BackupPaths.destinationIdentity) != sourceID else { return nil }
        let destinationID = BackupPaths.destinationIdentity(destination)
        let matches = displayedDestinations.filter {
            !$0.isEmpty && BackupPaths.destinationIdentity($0) == destinationID
                && matchesSavedDestination(target: $0, source: source, saved: saved)
        }
        return matches.count == 1 ? matches.first : nil
    }

    static func matchesSavedDestination(target: String, source: String, saved: BackupConfig?) -> Bool {
        guard let saved, !target.isEmpty,
              BackupPaths.destinationIdentity(source) == BackupPaths.destinationIdentity(saved.source) else { return false }
        return [saved.target, saved.secondaryTarget].compactMap { $0 }.contains {
            BackupPaths.destinationIdentity($0) == BackupPaths.destinationIdentity(target)
        }
    }

    static func state(target: String, source: String, saved: BackupConfig?,
                      states: [BackupController.DestinationBackupState]) -> BackupController.DestinationBackupState? {
        guard matchesSavedDestination(target: target, source: source, saved: saved) else { return nil }
        return states.first { $0.isCurrent && $0.id == BackupPaths.destinationIdentity(target) }
    }
}

struct PlanChooseFolderButton: View {
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        KeyboardButton(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "folder").accessibilityHidden(true)
                Text("Choose…")
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.leading, 11)
            .padding(.trailing, 9)
            .font(.system(size: 11, weight: .regular))
            .foregroundStyle(scheme == .dark
                ? ElephantoReadableTint.color(ElephantoDestinationColor.source(for: scheme), for: scheme)
                : ElephantoDestinationColor.source(for: scheme))
            .frame(height: 24)
            .elephantoBalancedGlass(tint: .blue, radius: 7)
            .background(Color.blue.opacity(scheme == .dark ? 0.13 : 0.055), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.blue.opacity(scheme == .dark ? 0.28 : 0.16)))
            .modifier(ElephantoNativeCompactHoverGlow(tint: ElephantoDestinationColor.source(for: scheme), radius: 7,
                marker: "plan-choose-folder-hover"))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .customHoverHighlight().buttonStyle(.plain).elephantoKeyboardFocusable().elephantoClickableShape(cornerRadius: 7)
    }
}

struct CompactPlanPathButtonStyle: ButtonStyle {
    let width: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 11))
            .foregroundStyle(ElephantoActionText(tint: configuration.role == .destructive ? .red : .blue))
            .opacity(enabled ? 1 : 0.4)
            .frame(width: width, height: 24)
            .elephantoBalancedGlass(radius: 6)
            .background((scheme == .dark ? Color.blue.opacity(0.1) : Color.blue.opacity(0.025)),
                in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(ElephantoCardBorder.color(for: scheme), lineWidth: 1))
            .brightness(configuration.isPressed ? -0.05 : 0)
            .elephantoClickableShape(cornerRadius: 6)
    }
}


/// Same icon-only control for both destination roles; the caller owns confirmation.
struct CompactPlanDestinationRemovalButton: View {
    let secondary: Bool
    let remove: () -> Void
    var body: some View {
        KeyboardButton(role: .destructive, action: remove) {
            Image(systemName: "trash").elephantoIconHoverFeedback()
        }
        .buttonStyle(CompactPlanPathButtonStyle(width: 24))
        .elephantoKeyboardFocusable()
        .keyboardControlLabel(secondary ? "Remove Secondary Elephanto" : "Remove Primary and promote Secondary")
        .quickHelp(secondary ? "Remove Secondary Elephanto from this plan. Backup files and archives are kept."
            : "Remove Primary Elephanto and promote Secondary. Backup files and archives are kept.")
    }
}


private struct PlanStatusDot: View {
    let color: Color
    let active: Bool
    private var motion = ElephantoMotion()

    var body: some View {
        Group {
            if active && motion.enabled {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let bright = Int(timeline.date.timeIntervalSinceReferenceDate).isMultiple(of: 2)
                    Circle().fill(color).opacity(bright ? 1 : 0.45)
                        .animation(.easeInOut(duration: 0.45), value: bright)
                }
            } else {
                Circle().fill(color)
            }
        }
        .frame(width: 6, height: 6)
        .accessibilityHidden(true)
    }
}


/// Local Plan feedback owns one short animation rather than multiplying several
/// subpixel scales. Its layout slot, connector, labels and controls never move.
private struct PlanSetupIconFeedback: ViewModifier {
    let hovered: Bool
    let trigger: Int
    var restingScale: CGFloat = 1
    var tilts = true
    private var motion = ElephantoMotion()
    @State private var pulsing = false

    private var scale: CGFloat {
        guard motion.enabled else { return 1 }
        return pulsing ? 1.12 : hovered ? 1.06 : restingScale
    }
    private var angle: Double {
        guard motion.enabled, tilts else { return 0 }
        return pulsing ? -7 : hovered ? -3 : 0
    }
    private var feedbackKey: String { String(trigger) + (motion.enabled ? "#active" : "#still") }

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .rotationEffect(.degrees(angle))
            .animation(motion.feedback, value: scale)
            .animation(motion.feedback, value: angle)
            .task(id: feedbackKey) {
                pulsing = false
                guard motion.enabled else { return }
                pulsing = true
                do { try await Task.sleep(for: .milliseconds(220)) }
                catch { return }
                guard !Task.isCancelled else { return }
                pulsing = false
            }
    }
}

private struct PlanCreationStepRail<Content: View>: View {
    let number: Int
    let tint: Color
    let inset: CGFloat
    let title: String
    let completed: Bool
    let expanded: Bool
    let disclosureEnabled: Bool
    let disabledHelp: String
    let toggle: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovered = false

    var body: some View {
        content()
            .overlay(alignment: .topLeading) {
                GeometryReader { geometry in
                    if number < 3 {
                        Path { line in
                            line.move(to: CGPoint(x: 16, y: 43))
                            line.addLine(to: CGPoint(x: 16, y: geometry.size.height + ElephantoPageLayout.sectionSpacing + 1))
                        }.stroke(tint.opacity(0.30), lineWidth: 1)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    KeyboardButton(action: toggle) {
                        PlanCreationStepMarker(number: number, completed: completed, tint: tint, expanded: expanded, hovered: hovered)
                            .accessibilityHidden(true)
                    }
                    .buttonStyle(.plain).elephantoKeyboardFocusable()
                    .elephantoClickableShape(cornerRadius: .infinity)
                    .keyboardControlLabel("\(expanded ? "Collapse" : "Expand") \(title), step \(number)")
                    .accessibilityValue((completed ? "Complete. " : "Incomplete. ") + (expanded ? "Expanded" : "Collapsed"))
                    .quickHelp(disclosureEnabled ? "\(expanded ? "Hide" : "Show") \(title) settings" : disabledHelp)
                    .disabled(!disclosureEnabled)
                    .background(NativeLayoutMarker("create-plan-step-toggle-\(number)"))
                    .offset(y: 6)
                }
                .frame(width: 32).offset(x: -inset)
            }
            .padding(.leading, inset)
            .onHover { hovered = $0 }
            .background(NativeLayoutMarker("create-plan-step-\(number)"))
    }
}

private struct PlanCreationStepMarker: View {
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.colorScheme) private var colorScheme
    let number: Int
    let completed: Bool
    let tint: Color
    let expanded: Bool
    let hovered: Bool
    @State private var feedbackTrigger = 0

    var body: some View {
        Group {
            if completed { Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)) }
            else { Text("\(number)").font(.system(size: 14, weight: .semibold)) }
        }
            .foregroundStyle(accentTheme.onFill(for: colorScheme)).frame(width: 32, height: 32)
            .elephantoBalancedGlass(tint: tint, radius: 16, surface: .badge)
            .background(tint, in: Circle())
            .modifier(PlanSetupIconFeedback(hovered: hovered, trigger: feedbackTrigger,
                restingScale: expanded ? 1.045 : 1, tilts: false))
            .onChange(of: expanded) { _ in feedbackTrigger &+= 1 }
            .background(NativeLayoutMarker("create-plan-step-indicator-\(number)"))
    }
}

private struct PlanSettingsHeaderFeedback<Content: View>: View {
    let expanded: Bool
    @ViewBuilder let content: (Bool, Int) -> Content
    private var motion = ElephantoMotion()
    @State private var hovered = false
    @State private var trigger = 0

    var body: some View {
        content(motion.enabled && hovered, trigger)
            .onHover { hovered = $0 }
            .onChange(of: expanded) { _ in
                if motion.enabled { trigger &+= 1 }
            }
    }
}

private struct PlanWarningPulse: EnvironmentKey {
    static let defaultValue = 0
}

private extension EnvironmentValues {
    var planWarningPulse: Int {
        get { self[PlanWarningPulse.self] }
        set { self[PlanWarningPulse.self] = newValue }
    }
}

/// The parent delivers the pulse after the failing cards are mounted. This
/// makes the first insertion animate without replaying on a later reappearance.
private struct PlanWarningDelivery: ViewModifier {
    let event: UUID?
    @State private var pulse = 0

    func body(content: Content) -> some View {
        content.environment(\.planWarningPulse, pulse)
            .onChange(of: event) { next in
                guard next != nil else { return }
                ElephantoSoundPlayer.playInputRejection()
                pulse &+= 1
            }
    }
}

struct PlanWarningFeedback: ViewModifier {
    @MainActor static var debugShakeHook: ((String) -> Void)?
    let role: String
    let isError: Bool
    @Environment(\.planWarningPulse) private var pulse
    @State private var progress = 0.0
    private var motion = ElephantoMotion()

    init(role: String, isError: Bool = true) {
        self.role = role
        self.isError = isError
    }

    func body(content: Content) -> some View {
        content.modifier(SecureInputRejectionShake(progress: progress, enabled: isError && motion.enabled))
            .onChange(of: pulse) { _ in
                guard isError, motion.enabled else { return }
                Self.debugShakeHook?(role)
                withAnimation(SecureInputRejectionShake.animation) { progress += 1 }
            }
    }
}

/// Folder choices are corrected with the picker in the row above. Keep this
/// warning independent of the saved plan's runtime status disclosure.
private struct PlanFolderWarning: View {
    let issue: PlanFolderCheck.Issue
    let secondary: Bool?
    let controller: BackupController

    private var role: String {
        secondary.map { $0 ? "Secondary Elephanto" : "Primary Elephanto" } ?? "Source Folder"
    }
    private var message: (title: String, guidance: String) {
        switch issue {
        case .missing, .invalid:
            if secondary == nil { return ("Choose a source folder", "Select the folder you want to back up.") }
            return ("Choose a folder for " + role, "Select a destination to continue.")
        case .root:
            return ("Choose a folder inside the drive", "The drive itself cannot be used for " + role + ".")
        case .rejectedRoot:
            return ("Choose a folder inside the drive", "The drive itself was not selected. Choose a folder for " + role + ".")
        case .duplicate:
            return ("Schedule already exists", "Another plan uses this source and " + role + " folder. Review it or choose another destination.")
        case .savedSource:
            return (role + " overlaps a saved source", "Choose a backup folder outside all saved source folders.")
        case .savedDestination:
            return (role + " overlaps a saved destination", "Choose a separate folder that does not contain another backup or sit inside one.")
        case .archiveDestination:
            return (role + " overlaps archive storage", "Choose a destination outside current and previous archive locations.")
        case .access:
            return (role + " access required", "Allow access in System Settings or check sharing permissions, then check again.")
        case .unavailable:
            return (role + " unavailable", "Reconnect the drive or choose the folder again.")
        case .sameAsSource:
            return (role + " matches the source folder", "Choose a separate folder outside the source.")
        case .insideSource:
            return (role + " is inside the source folder", "Choose a destination outside the source folder.")
        case .containsSource:
            return (role + " contains the source folder", "Choose a destination that does not contain the source.")
        case .overlappingDestinations:
            return ("Primary and Secondary Elephanto overlap", "Choose two separate folders that do not contain each other.")
        }
    }

    var body: some View {
        let endpoint = secondary.map { $0 ? "secondary" : "primary" } ?? "source"
        let id = "new-plan-folder-conflict-" + endpoint
        let copy = message
        let actionLabel: PlanWarningCard.ActionLabel? = switch issue {
        case .duplicate: .footer("Review existing plan")
        case .unavailable, .access: .header("Check again")
        default: nil
        }
        PlanWarningCard(notice: .init(title: copy.title, guidance: copy.guidance),
            id: id, role: endpoint, actionLabel: actionLabel) {
            if case .duplicate(let id) = issue { controller.reviewDuplicatePlan(id) }
            else { controller.refreshNewPlanExternalStorage(forceSource: true) }
        }
        .padding(.leading, 48).padding(.vertical, 5)
    }
}

/// Keep recovery actions visually separate from the warning and its guidance.
private struct PlanWarningActionStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        let ink = dark ? ElephantoReadableTint.color(.orange, for: scheme)
            : Color(red: 114 / 255, green: 75 / 255, blue: 30 / 255)
        let border = dark ? ink.opacity(0.5) : Color(red: 219 / 255, green: 195 / 255, blue: 159 / 255)
        let surface = dark ? Color.white.opacity(0.06) : Color(white: 253 / 255)
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return configuration.label
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(ink)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .frame(minHeight: 32)
            .elephantoBalancedGlass(radius: 9, surface: .badge)
            .background(configuration.isPressed ? ink.opacity(0.15) : surface, in: shape)
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .contentShape(shape)
            .elephantoClickableShape(cornerRadius: 9)
    }
}

private struct PlanWarningAction: View {
    let title: String
    let retry: Bool
    let action: () -> Void

    var body: some View {
        KeyboardButton(action: action) {
            HStack(spacing: 7) {
                if retry { Image(systemName: "arrow.clockwise").accessibilityHidden(true) }
                Text(title)
            }
        }
        .buttonStyle(PlanWarningActionStyle())
        .elephantoRetryControlGlass(when: retry, radius: 9)
    }
}

private struct PlanWarningCard: View {
    enum ActionLabel { case header(String), footer(String) }

    let notice: PlanSetupNotice
    let id: String
    let role: String
    let actionLabel: ActionLabel?
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    private func actionButton(_ label: String, retry: Bool = false) -> some View {
        PlanWarningAction(title: label, retry: retry, action: action)
            .keyboardControlLabel(label)
            .background(NativeLayoutMarker(id + "-action"))
    }

    var body: some View {
        let tint: Color = notice.isError ? .orange : .blue
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .foregroundStyle(ElephantoReadableTint(tint)).accessibilityHidden(true)
                Text(notice.title).fixedSize(horizontal: false, vertical: true)
                if case let .header(label)? = actionLabel {
                    Spacer(minLength: 0)
                    actionButton(label, retry: true).fixedSize()
                }
            }.font(.system(size: 13, weight: .semibold))
            Text(notice.guidance).font(.system(size: 12)).foregroundStyle(ElephantoSecondaryText())
                .fixedSize(horizontal: false, vertical: true)
            if case let .footer(label)? = actionLabel {
                actionButton(label).padding(.top, 4)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, actionLabel == nil ? 6 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .elephantoBalancedGlass(tint: tint, radius: 10, surface: .badge)
        .background(tint.opacity(scheme == .dark ? 0.10 : 0.065), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(tint.opacity(scheme == .dark ? 0.36 : 0.28), lineWidth: 1))
        .accessibilityElement(children: actionLabel == nil ? .combine : .contain)
        .accessibilityIdentifier(id)
        .background(NativeLayoutMarker(id))
        .modifier(PlanWarningFeedback(role: role, isError: notice.isError))
    }
}

/// Read-only presentation of the existing preflight evidence. This component
/// never probes a path, changes readiness or starts a check during layout.
struct ExternalDestinationCheckPresentation {
    enum State { case checking, ready, unavailable, unsupported, readOnly, access, estimate, capacity, space, failed }
    let row: NewPlanExternalPreflight.Row?
    let checking: Bool
    var siblings: [NewPlanExternalPreflight.Row] = []

    var state: State {
        guard !checking else { return .checking }
        guard let row, let volume = row.volume else { return .unavailable }
        if volume.kind == .external {
            guard !volume.uuid.isEmpty else { return .unavailable }
            guard NewPlanExternalPreflight.nativeFormats.contains(volume.format) else { return .unsupported }
        }
        guard !volume.readOnly else { return .readOnly }
        guard row.accessVerified else { return .access }
        guard row.required != nil else { return .estimate }
        guard volume.available != nil else { return .capacity }
        if needsMoreSpace { return .space }
        return row.ready ? .ready : .failed
    }
    private var needsMoreSpace: Bool {
        guard let row, let volume = row.volume, let required = row.required else { return false }
        if let free = volume.available, free < required { return true }
        let all = siblings.isEmpty ? [row] : siblings
        func exceeds(_ peers: [NewPlanExternalPreflight.Row], free: Int64?) -> Bool {
            guard let free else { return false }
            var total: Int64 = 0
            for peer in peers {
                guard let bytes = peer.required else { return false }
                let sum = total.addingReportingOverflow(bytes)
                guard !sum.overflow else { return false }
                total = sum.partialValue
            }
            return free < total
        }
        let sameVolume = all.filter { $0.volume?.volumeID == volume.volumeID }
        if exceeds(sameVolume, free: sameVolume.compactMap { $0.volume?.available }.min()) { return true }
        if volume.format == "apfs", let pool = row.pool {
            let samePool = all.filter { $0.volume?.format == "apfs" && $0.pool?.id == pool.id }
            if exceeds(samePool, free: samePool.compactMap { $0.pool?.free }.min()) { return true }
        }
        return false
    }
    var title: String {
        switch state {
        case .checking: "Checking destination…"
        case .ready: "Ready for the initial copy"
        case .unavailable: "Destination unavailable"
        case .unsupported: "Writable format needed"
        case .readOnly: "Destination is read-only"
        case .access: "Read/write access needed"
        case .estimate: row?.advisory == true ? "Backup size not verified" : "Initial-copy size not verified"
        case .capacity: "Available space not verified"
        case .space: row?.advisory == true ? "Space may be limited" : "More space needed"
        case .failed: "Destination check needed"
        }
    }
    var guidance: String? {
        switch state {
        case .checking: "Verifying format, access and initial-copy space…"
        case .ready: nil
        case .unavailable: "Reconnect the drive or change folder, then check again."
        case .unsupported: "Choose a drive with native macOS read/write support."
        case .readOnly: "Choose a writable drive or change folder to continue."
        case .access: "Allow access or change folder, then check again."
        case .estimate: "Check source access, then check again."
        case .capacity: "Check the drive connection, then check again."
        case .space: row?.advisory == true
            ? "Free up space or choose another folder. You can still save this plan."
            : "Free up space or change folder to continue."
        case .failed: "Check again or change folder to continue."
        }
    }
    var accessIsVerified: Bool { state == .ready || state == .space }
    var accessText: String {
        let format = row?.formatName ?? "External storage"
        if row?.advisory == true { return row?.volume?.kind == .network ? "Network storage" : "Internal storage" }
        if accessIsVerified { return format + " · Read & write" }
        if state == .readOnly { return format + " · Read-only" }
        return format
    }
    private func size(_ bytes: Int64) -> String {
        bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    var availableText: String { row?.volume?.available.map { size($0) + " available" } ?? "Available space not verified" }
    var neededText: String { row?.required.map { "~" + size($0) + " needed" } ?? "Initial copy not verified" }
}

/// One ribbon shared by Primary/Secondary and independently mountable native QA.
struct ExternalDestinationCheckRibbon: View {
    let row: NewPlanExternalPreflight.Row?
    let checking: Bool
    let secondary: Bool
    var siblings: [NewPlanExternalPreflight.Row] = []
    let onRetry: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    private var presentation: ExternalDestinationCheckPresentation { .init(row: row, checking: checking, siblings: siblings) }
    private var role: String { secondary ? "Secondary Elephanto" : "Primary Elephanto" }
    private var tone: Color { checking ? .blue : (presentation.state == .ready ? .green : .orange) }
    private var ink: Color { colorScheme == .dark ? .white : Color(red: 0.09, green: 0.12, blue: 0.19) }
    private var showsWarning: Bool { !checking && presentation.state != .ready }

    var body: some View {
        let insufficient = presentation.state == .space
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { heading; Spacer(minLength: 8); retry }
                VStack(alignment: .leading, spacing: 4) { heading; retry }
            }
            if !checking {
                let available = Text(presentation.availableText)
                    .fontWeight(insufficient ? .semibold : .medium)
                    .foregroundStyle(insufficient ? ElephantoReadableTint.color(.red, for: colorScheme) : ink)
                let needed = Text(presentation.neededText)
                    .fontWeight(insufficient ? .semibold : .medium)
                    .foregroundStyle(insufficient ? ElephantoReadableTint.color(.blue, for: colorScheme) : ink)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { access; separator; available; separator; needed }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 5) {
                        access
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { available; separator; needed }
                            VStack(alignment: .leading, spacing: 3) { available; needed }
                        }
                    }
                }
                .font(.system(size: 12, weight: .medium)).foregroundStyle(ink)
                .background(NativeLayoutMarker("new-plan-external-facts-" + (secondary ? "secondary" : "primary")))
            }
            if let guidance = presentation.guidance {
                Text(guidance).font(.system(size: 12))
                    .foregroundStyle(insufficient ? ElephantoSecondaryText.color(for: colorScheme)
                                     : ElephantoReadableTint.color(.blue, for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, showsWarning ? 8 : 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone.opacity(colorScheme == .dark ? 0.10 : 0.065), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(tone.opacity(colorScheme == .dark ? 0.36 : 0.28), lineWidth: 1))
        .accessibilityElement(children: .contain).accessibilityLabel(role + " storage check")
        .quickHelp(row?.help ?? "Checking current destination format, access and initial-copy capacity.")
        .background(NativeLayoutMarker((checking ? "new-plan-external-checking-" : "new-plan-external-check-") + (secondary ? "secondary" : "primary")))
        .modifier(PlanWarningFeedback(role: secondary ? "secondary" : "primary", isError: !checking && row?.ready != true && row?.advisory != true))
    }
    private var heading: some View {
        HStack(spacing: 8) {
            if checking { ProgressView().controlSize(.small).frame(width: 16, height: 16) }
            else {
                Image(systemName: presentation.state == .ready ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(ElephantoReadableTint(tone)).accessibilityHidden(true)
            }
            Text(presentation.title).foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)
        }.font(.system(size: 13, weight: .semibold))
    }
    private var retry: some View {
        Group {
            if showsWarning {
                PlanWarningAction(title: "Check again", retry: true, action: onRetry).fixedSize()
            } else {
                KeyboardButton(action: onRetry) {
                    Label("Check again", systemImage: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 8).frame(minHeight: 24)
                        .elephantoBalancedGlass(radius: 6)
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .elephantoClickableShape(cornerRadius: 6)
                .foregroundStyle(ElephantoReadableTint(.blue))
            }
        }
        .elephantoKeyboardFocusable()
        .keyboardControlLabel("Check " + role + " storage again")
        .disabled(checking)
        .background(NativeLayoutMarker("new-plan-external-retry-" + (secondary ? "secondary" : "primary")))
    }
    private var access: some View {
        HStack(spacing: 6) {
            if presentation.accessIsVerified {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(ElephantoReadableTint(.green)).accessibilityHidden(true)
            }
            Text(presentation.accessText)
        }
    }
    private var separator: some View { Rectangle().fill(tone.opacity(0.4)).frame(width: 1, height: 18).accessibilityHidden(true) }
}
