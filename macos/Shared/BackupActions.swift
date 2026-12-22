import SwiftUI
import AppKit
import Foundation

// Shared action buttons, confirmations, copy-path feedback, and control sounds.

enum BackupSpaceAssessment {
    nonisolated static func requiredBytes(sourceBytes: Int64, archivesEnabled: Bool) -> Int64 {
        let positiveBytes = max(0, sourceBytes)
        let headroom = positiveBytes / 10
        let baseline = max(1_000_000_000, positiveBytes > Int64.max - headroom ? Int64.max : positiveBytes + headroom)
        return archivesEnabled ? min(baseline, Int64.max / 2) * 2 : baseline
    }

    nonisolated static func warnings(source: String, destinations: [String],
                                     archivesEnabled: Bool, measuredBytes: Int64? = nil) -> [String] {
        let required = (measuredBytes ?? BackupFolderSizeCalculator.directorySize(at: URL(fileURLWithPath: source)))
            .map { requiredBytes(sourceBytes: $0, archivesEnabled: archivesEnabled) }
        var warnings: [String] = []
        if required == nil {
            warnings.append("The source folder couldn't be fully measured. Required backup space is unknown. Check folder availability and permissions.")
        }
        for (index, path) in destinations.enumerated() {
            guard let required else { break }
            guard let available = BackupSafety.availableCapacity(at: URL(fileURLWithPath: path, isDirectory: true)),
                  available < required else { continue }
            let role = ElephantoDestinationLabel.title(index: index)
            warnings.append("\(role) has \(ByteCountFormatter.string(fromByteCount: available, countStyle: .file)) available; approximately \(ByteCountFormatter.string(fromByteCount: required, countStyle: .file)) may be needed\(archivesEnabled ? " including archive headroom" : "").")
        }
        let macURL = URL(fileURLWithPath: "/", isDirectory: true)
        if let values = try? macURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let available = values.volumeAvailableCapacityForImportantUsage,
           available < 2_000_000_000 {
            warnings.append("The Mac has only \(ByteCountFormatter.string(fromByteCount: available, countStyle: .file)) free for app data and logs.")
        }
        return warnings
    }
}

enum PauseScheduleOption: String, CaseIterable, Identifiable {
    case untilResumed = "Until I Resume"
    case duration = "Set Duration"

    var id: String { rawValue }
    static let defaultOption = PauseScheduleOption.untilResumed
}

struct InstalledScheduleStatusPresentation {
    let title: String
    let icon: String
    let color: Color
    let help: String
    var usesAppAccent = false

    static func make(isPaused: Bool, isStopped: Bool, green: Color) -> Self {
        if isStopped {
            return Self(
                title: "Schedule Stopped",
                icon: "stop.fill",
                color: .red,
                help: "This Elephanto schedule is stopped. Activate it to resume automatic runs."
            )
        }
        if isPaused {
            return Self(
                title: "Schedule Paused",
                icon: "pause.fill",
                color: .orange,
                help: "This Elephanto schedule is paused. Cancel the pause to resume automatic runs."
            )
        }
        return Self(
            title: "Schedule Installed",
            icon: "checkmark.circle.fill",
            color: green,
            help: "Your schedule is saved. Edit its settings to enable Save Changes.",
            usesAppAccent: true
        )
    }
}

struct InstalledScheduleStatusBadge: View {
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.colorScheme) private var scheme
    let presentation: InstalledScheduleStatusPresentation
    var completionCue: ElephantoCheckmarkCue? = nil
    @State private var isHovered = false
    private var motion = ElephantoMotion()

    var body: some View {
        HStack(spacing: 7) {
            Group {
                if presentation.usesAppAccent {
                    ElephantoDrawnCheckmark(size: 16, ink: accentTheme.onFill(for: scheme),
                        fill: accentTheme.fill(for: scheme), cue: completionCue)
                } else {
                    Image(systemName: presentation.icon).foregroundStyle(presentation.color)
                }
            }
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
                .background(NativeLayoutMarker("plan-action-status-glyph"))
            Text(presentation.usesAppAccent ? "Schedule installed" : presentation.title)
                .foregroundStyle(Color.primary)
        }
        .font(.system(size: 13, weight: .semibold))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .frame(minHeight: ElephantoControlMetrics.standardHeight)
        .background(NativeLayoutMarker("plan-action-installed-status"))
        .modifier(ElephantoCompactHoverGlow(active: isHovered,
            tint: presentation.usesAppAccent ? accentTheme.border(for: scheme) : presentation.color,
            radius: 7, marker: "plan-status-hover-glow"))
        .scaleEffect(isHovered && motion.enabled ? 1.025 : 1)
        .contentTransition(.opacity)
        .animation(motion.feedback, value: presentation.title)
        .animation(motion.feedback, value: isHovered)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .quickHelp(presentation.help)
    }
}

struct PauseScheduleOptionsView: View {
    @Binding var option: PauseScheduleOption
    @Binding var durationCount: Int
    @Binding var durationUnit: SchedulePauseDurationUnit
    let pauseEndDate: (Int, SchedulePauseDurationUnit) -> Date?
    let hourFormat: String
    let accentColor: Color
    let onOptionChanged: () -> Void
    let onConfirm: (PauseScheduleOption, Int, SchedulePauseDurationUnit) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Pause Schedule")
                    .font(.system(size: 16, weight: .semibold))
                Text("Choose when scheduled runs should resume.")
                    .font(.system(size: 13))
                    .foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)
            }

            Picker("Pause option", selection: Binding(get: { option }, set: { value in
                guard option != value else { return }
                option = value; onOptionChanged()
            }).withControlSound(deferred: true)) {
                ForEach(PauseScheduleOption.allCases) { pauseOption in
                    Text(pauseOption.rawValue).tag(pauseOption)
                }
            }
            .pickerStyle(.segmented)
            .elephantoInputGlass()
            .elephantoClickableShape(cornerRadius: 6)
            .keyboardControlLabel("Pause option")
            .labelsHidden()
            .quickHelp("Choose whether the schedule resumes automatically or stays paused until you resume it.")

            Group {
                if option == .duration {
                    durationContent
                } else {
                    indefiniteContent
                }
            }
            // AppKit otherwise moves the popover when the conditional view changes height.
            .frame(height: 156, alignment: .top)

            Text("Elephanto Now is available again after the schedule resumes.")
                .font(.system(size: 12))
                .foregroundStyle(ElephantoSecondaryText())

            HStack {
                Spacer(minLength: 0)
                KeyboardButton {
                    onConfirm(option, durationCount, durationUnit)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "pause.fill").frame(width: 14)
                        Text(actionTitle)
                    }
                        .font(.system(size: 13))
                        .padding(.horizontal, 15)
                        .frame(height: 30)
                        .foregroundStyle(.white)
                        .elephantoBalancedGlass(tint: accentColor, radius: 6, surface: .badge)
                        .background(accentColor, in: RoundedRectangle(cornerRadius: 6))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .controlSize(ElephantoControlMetrics.standardControlSize)
                .keyboardShortcut(.defaultAction)
                .quickHelp(actionTitle)
                Spacer(minLength: 0)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onChange(of: durationUnit) { unit in
            durationCount = min(durationCount, unit.maximumCount)
        }
    }

    private var durationContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pause duration")
                .font(.subheadline.weight(.semibold))

            if let pauseEnd = pauseEndDate(durationCount, durationUnit) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(ElephantoReadableTint(accentColor))
                        .frame(width: 28)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(BackupTimeDisplay.dateTime(pauseEnd, format: hourFormat))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.primary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Resumes automatically")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(ElephantoSecondaryText())
                    }
                    .layoutPriority(1)
                }
                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                .accessibilityElement(children: .combine)
            }

            Divider().overlay(accentColor.opacity(0.12))

            HStack(spacing: 12) {
                Text("After")
                    .font(.system(size: 13))

                Stepper(value: $durationCount.withControlSound(deferred: true), in: 1...durationUnit.maximumCount) {
                    Text("\(durationCount)")
                        .monospacedDigit()
                        .frame(width: 24, alignment: .center)
                }
                .fixedSize().elephantoInputGlass()
                .accessibilityLabel("Pause duration count")
                .quickHelp("Choose how many \(durationUnit.title(for: durationCount).lowercased()) to pause.")

                KeyboardValuePicker("Duration", selection: $durationUnit,
                                    values: SchedulePauseDurationUnit.allCases,
                                    labels: SchedulePauseDurationUnit.allCases.map { $0.title(for: durationCount) })
                .fixedSize()
                .labelsHidden()
                .frame(width: 112)
                .quickHelp("Choose days or months.")

                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .elephantoBalancedGlass(tint: accentColor, radius: 10, surface: .badge)
        .background(accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private var indefiniteContent: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text("Paused until you resume")
                    .font(.subheadline.weight(.semibold))
                Text("Automatic runs stay paused with no end date.")
                    .font(.system(size: 12))
                    .foregroundStyle(ElephantoSecondaryText())
            }
        } icon: {
            Image(systemName: "infinity.circle.fill")
                .font(.title3)
                .foregroundStyle(accentColor)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .elephantoBalancedGlass(tint: accentColor, radius: 10, surface: .badge)
        .background(accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private var actionTitle: String {
        if option == .untilResumed {
            return "Pause Until I Resume"
        }
        return "Pause for \(durationCount) \(durationUnit.title(for: durationCount))"
    }
}

/// Local presentation for the Plan's existing guarded actions. Semantic stop
/// and removal colors remain independent of the chosen app accent.
struct PlanScheduleActionButtonStyle: ButtonStyle {
    enum Kind: Equatable { case outline, stop, remove, discard }
    let kind: Kind
    init(kind: Kind = .outline) {
        self.kind = kind
    }

    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    private var motion = ElephantoMotion()
    private var outlined: Bool { kind == .outline || kind == .stop }
    private var ink: Color {
        kind == .stop || kind == .remove
            ? ElephantoReadableTint.color(.red, for: scheme)
            : accentTheme.foreground(for: scheme)
    }
    private var outlineColor: Color { kind == .outline ? accentTheme.border(for: scheme) : ink }
    private var surface: Color {
        if kind == .stop { return Color.red.opacity(scheme == .dark ? 0.10 : 0.035) }
        if kind == .outline { return accentTheme.subtleSurface(for: scheme) }
        return .clear
    }
    func makeBody(configuration: Configuration) -> some View {
        let inactiveOutline = !enabled && kind == .outline
        return configuration.label
            .font(.system(size: 13, weight: .medium))
            .transformEnvironment(\.elephantoNeutralDarkActions) { if inactiveOutline { $0 = false } }
            .foregroundStyle(inactiveOutline ? ElephantoSecondaryText.color(for: scheme) : ink)
            .padding(.horizontal, outlined ? 10 : 4)
            .frame(height: ElephantoControlMetrics.standardHeight)
            .elephantoBalancedGlass(tint: ink, radius: 7)
            .background(inactiveOutline ? ElephantoActionColors.disabledFill(for: scheme) : surface, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(kind == .discard ? .interaction : [], RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(inactiveOutline ? ElephantoCardBorder.color(for: scheme)
                        : outlined ? outlineColor.opacity(configuration.isPressed ? 0.8 : 0.5) : .clear, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .modifier(ElephantoNativeCompactHoverGlow(tint: outlineColor, radius: 7,
                marker: "plan-schedule-action-glow"))
            .opacity(enabled || inactiveOutline ? 1 : 0.5)
            .scaleEffect(configuration.isPressed && enabled && motion.enabled ? 0.98 : 1)
            .animation(motion.feedback, value: configuration.isPressed)
            .elephantoControlFace(pressed: configuration.isPressed)
            .elephantoClickableShape(cornerRadius: 7)
    }
}

struct NewPlanFooterGuidance: View {
    let guidance: String
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.colorScheme) private var scheme

    nonisolated static func split(_ guidance: String) -> (step: String, detail: String)? {
        guard let separator = guidance.range(of: " · ") else { return nil }
        let step = String(guidance[..<separator.lowerBound])
        let detail = String(guidance[separator.upperBound...])
        guard ["Step 1 of 3", "Step 2 of 3", "Step 3 of 3"].contains(step),
              !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (step, detail)
    }

    var body: some View {
        Group {
            if let parts = Self.split(guidance) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(parts.step)
                        .fontWeight(.semibold)
                        .foregroundStyle(accentTheme.onFill(for: scheme))
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .background {
                            Capsule().fill(accentTheme.fill(for: scheme)).padding(.vertical, -2)
                        }
                    Text("· " + parts.detail)
                }
            } else {
                Text(guidance)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(ElephantoSecondaryText())
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(guidance))
        .accessibilityIdentifier("new-plan-completion-guidance")
    }
}

extension RemindersContentView {
    var cancelManualBackupButton: some View {
        KeyboardButton {
            ElephantoSoundPlayer.playSelected()
            controller.cancelManualBackup()
        } label: {
            Label(controller.isCancellingManualBackup ? "Cancelling…" : "Cancel", systemImage: "xmark.circle")
        }
        .elephantoKeyboardFocusable()
        .keyboardControlLabel(controller.manualBackupIsArchiveRetry ? "Cancel current archive retry" : "Cancel current manual backup")
        .disabled(!controller.canCancelManualBackup)
        .quickHelp(controller.manualBackupIsArchiveRetry ? "Stop this archive retry. Completed archives and transferred files are retained; automatic schedules are unchanged." : "Cancel this manual backup attempt. Files already transferred are retained; automatic schedules are unchanged.")
        .accessibilityIdentifier("cancelManualBackup")
    }

    var actionBar: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                installScheduleButton
                Spacer(minLength: 12)
                if controller.shouldShowDiscardScheduleAction {
                    discardScheduleChangesButton
                }
            }
            .background(NativeLayoutMarker("plan-action-top-row"))
            if controller.isNewElephantoPlan, let guidance = controller.newPlanFooterGuidance {
                NewPlanFooterGuidance(guidance: guidance)
            }
            if !controller.isNewElephantoPlan {
                ElephantoSectionDivider()
                    .background(NativeLayoutMarker("plan-action-row-divider"))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        if controller.selectedScheduleIsStopped {
                            activateScheduleButton
                        } else {
                            if controller.selectedScheduleCanSkipNextRun { skipNextRunButton }
                            pauseScheduleButton
                            stopScheduleButton
                        }
                        Spacer(minLength: 16)
                        scheduleRemovalDivider
                        removeScheduleButton
                    }
                    HStack(spacing: 10) {
                        if controller.selectedScheduleIsStopped {
                            compactActivateScheduleButton
                        } else {
                            if controller.selectedScheduleCanSkipNextRun { compactSkipNextRunButton }
                            compactPauseScheduleButton
                            compactStopScheduleButton
                        }
                        Spacer(minLength: 16)
                        scheduleRemovalDivider
                        compactRemoveScheduleButton
                    }
                }
                .background(NativeLayoutMarker("plan-action-bottom-row"))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(12)
        .controlSize(ElephantoControlMetrics.standardControlSize)
        .frame(minHeight: 52)
        .remindersPanel(fill: panelColor, border: borderColor)
        .background(NativeLayoutMarker("plan-action-panel"))
    }

    private var scheduleRemovalDivider: some View {
        Rectangle().fill(ElephantoCardBorder.color(for: colorScheme))
            .frame(width: 1, height: 18)
            .accessibilityHidden(true).allowsHitTesting(false)
            .background(NativeLayoutMarker("plan-action-remove-divider"))
    }

    var discardScheduleChangesButton: some View {
        KeyboardButton { discardScheduleChangesAction() } label: {
            Label("Discard Changes", systemImage: "arrow.uturn.backward")
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .customHoverHighlight()
        .buttonStyle(PlanScheduleActionButtonStyle(kind: .discard))
        .elephantoKeyboardFocusable()
        .disabled(!controller.canDiscardScheduleChanges)
        .background(NativeLayoutMarker("plan-action-discard"))
        .keyboardControlLabel("Discard Changes")
        .quickHelp(controller.isNewElephantoPlan ? "Clear the unsaved new Elephanto Plan." : "Restore the selected Elephanto Plan to its last saved settings.")
    }

    private var installedScheduleStatus: some View {
        let presentation = InstalledScheduleStatusPresentation.make(
            isPaused: controller.selectedScheduleIsPaused,
            isStopped: controller.selectedScheduleIsStopped,
            green: green
        )
        return InstalledScheduleStatusBadge(presentation: presentation,
            completionCue: controller.scheduleSavedCheck)
    }

    @ViewBuilder
    var installScheduleButton: some View {
        if !controller.isNewElephantoPlan && !controller.hasScheduleChanges {
            installedScheduleStatus
        } else {
            // Refresh can delete stale destination files, so installation requires confirmation.
            KeyboardButton { requestScheduleInstallation() } label: {
                Label(controller.scheduleActionTitle, systemImage: "calendar.badge.checkmark")
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .customHoverHighlight()
            .buttonStyle(ElephantoAccentProminentButtonStyle(verticalPadding: 6, shinyHoverMarker: "plan-prominent-action-glow"))
            .elephantoKeyboardFocusable()
            .keyboardControlLabel(controller.scheduleActionTitle)
            .disabled(!controller.canSubmitSchedule)
            .quickHelp(controller.isNewElephantoPlan
                  ? "Install this Elephanto schedule."
                  : "Save changes to this Elephanto schedule.")

        }
    }

    var skipNextRunButton: some View {
        let archiveOnly = controller.selectedScheduleSkipIsArchiveOnly
        return KeyboardButton { toggleSkipNextRunAction() } label: {
            Label(
                controller.selectedScheduleHasPendingSkip
                    ? (archiveOnly ? "Cancel Archive Skip" : "Cancel Skip")
                    : (archiveOnly ? "Skip Next Archive" : "Skip Next Run"),
                systemImage: controller.selectedScheduleHasPendingSkip ? "arrow.uturn.backward" : "forward.end"
            )
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
        .customHoverHighlight()
        .buttonStyle(PlanScheduleActionButtonStyle(kind: .outline))
        .elephantoKeyboardFocusable()
        .disabled(scheduleControlUnavailable || controller.selectedScheduleIsPaused)
        .keyboardControlLabel(controller.selectedScheduleHasPendingSkip
            ? (archiveOnly ? "Cancel Skip Next Archive" : "Cancel Skip Next Run")
            : (archiveOnly ? "Skip Next Archive" : "Skip Next Run"))
        .quickHelp(controller.selectedScheduleHasPendingSkip
              ? (archiveOnly ? "Allow the next scheduled archive to proceed." : "Allow the next automatic run to proceed.")
              : (archiveOnly ? controller.selectedScheduleArchiveSkipMessage : "Skip the next automatic Daily Sync or Backup Refresh run."))
    }

    var pauseScheduleButton: some View {
        KeyboardButton { pauseOrResumeScheduleAction() } label: {
            Label(
                controller.selectedScheduleIsPaused ? "Cancel Pause" : "Pause Schedule",
                systemImage: controller.selectedScheduleIsPaused ? "play.fill" : "pause.fill"
            )
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
        .customHoverHighlight()
        .buttonStyle(PlanScheduleActionButtonStyle(kind: .outline))
        .elephantoKeyboardFocusable()
        .disabled(scheduleControlUnavailable)
        .popover(isPresented: $showingPauseScheduleOptions, arrowEdge: .bottom) {
            pauseScheduleOptions
        }
        .keyboardControlLabel(controller.selectedScheduleIsPaused ? "Cancel Pause" : "Pause Schedule")
        .quickHelp(controller.selectedScheduleIsPaused
              ? "Resume automatic runs for this Elephanto."
              : "Pause automatic runs for this Elephanto.")
    }

    var activateScheduleButton: some View {
        KeyboardButton { activateScheduleAction() } label: {
            Label("Activate Schedule", systemImage: "play.circle.fill")
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .customHoverHighlight()
        .buttonStyle(ElephantoAccentProminentButtonStyle(shinyHoverMarker: "plan-prominent-action-glow"))
        .elephantoKeyboardFocusable()
        .disabled(controller.isWorking)
        .keyboardControlLabel("Activate Schedule")
        .quickHelp("Restart automatic runs using this Elephanto's saved settings.")
    }

    var removeScheduleButton: some View {
        KeyboardButton(role: .destructive) { requestScheduleRemoval() } label: {
            Label("Remove Elephanto Scheduler", systemImage: "trash")
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .customHoverHighlight()
        .buttonStyle(PlanScheduleActionButtonStyle(kind: .remove))
        .elephantoKeyboardFocusable()
        .keyboardControlLabel("Remove Elephanto Scheduler")
        .quickHelp("Remove this Elephanto scheduler and its saved schedule settings.")
    }

    var stopScheduleButton: some View {
        KeyboardButton(role: .destructive) { requestScheduleStop() } label: {
            Label("Stop Elephanto Plan", systemImage: "stop.circle")
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .customHoverHighlight()
        .buttonStyle(PlanScheduleActionButtonStyle(kind: .stop))
        .elephantoKeyboardFocusable()
        .disabled(scheduleControlUnavailable)
        .keyboardControlLabel("Stop Elephanto Plan")
        .quickHelp("Stop automatic runs while keeping this Elephanto Plan and its backup history.")
    }

    /// Short labels are used only when the full action labels cannot fit in one row.


    var compactSkipNextRunButton: some View {
        let archiveOnly = controller.selectedScheduleSkipIsArchiveOnly
        return KeyboardButton { toggleSkipNextRunAction() } label: {
            Label(
                controller.selectedScheduleHasPendingSkip
                    ? (archiveOnly ? "Cancel Archive Skip" : "Cancel Skip")
                    : (archiveOnly ? "Skip Archive" : "Skip Next"),
                systemImage: controller.selectedScheduleHasPendingSkip ? "arrow.uturn.backward" : "forward.end"
            )
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
        .customHoverHighlight()
        .buttonStyle(PlanScheduleActionButtonStyle(kind: .outline))
        .elephantoKeyboardFocusable()
        .disabled(scheduleControlUnavailable || controller.selectedScheduleIsPaused)
        .keyboardControlLabel(controller.selectedScheduleHasPendingSkip
            ? (archiveOnly ? "Cancel Skip Next Archive" : "Cancel Skip Next Run")
            : (archiveOnly ? "Skip Next Archive" : "Skip Next Run"))
        .quickHelp(controller.selectedScheduleHasPendingSkip
              ? (archiveOnly ? "Allow the next scheduled archive to proceed." : "Allow the next automatic run to proceed.")
              : (archiveOnly ? controller.selectedScheduleArchiveSkipMessage : "Skip the next automatic Daily Sync or Backup Refresh run."))
    }

    var compactPauseScheduleButton: some View {
        KeyboardButton { pauseOrResumeScheduleAction() } label: {
            Label(
                controller.selectedScheduleIsPaused ? "Cancel Pause" : "Pause",
                systemImage: controller.selectedScheduleIsPaused ? "play.fill" : "pause.fill"
            )
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
        .customHoverHighlight()
        .buttonStyle(PlanScheduleActionButtonStyle(kind: .outline))
        .elephantoKeyboardFocusable()
        .disabled(scheduleControlUnavailable)
        .keyboardControlLabel(controller.selectedScheduleIsPaused ? "Cancel Pause" : "Pause Schedule")
        .popover(isPresented: $showingPauseScheduleOptions, arrowEdge: .bottom) {
            pauseScheduleOptions
        }
        .quickHelp(controller.selectedScheduleIsPaused
              ? "Resume automatic runs for this Elephanto."
              : "Pause automatic runs for this Elephanto.")
    }

    var compactActivateScheduleButton: some View {
        KeyboardButton { activateScheduleAction() } label: {
            Label("Activate", systemImage: "play.circle.fill")
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .customHoverHighlight()
        .buttonStyle(ElephantoAccentProminentButtonStyle(shinyHoverMarker: "plan-prominent-action-glow"))
        .elephantoKeyboardFocusable()
        .disabled(controller.isWorking)
        .keyboardControlLabel("Activate Schedule")
        .quickHelp("Restart automatic runs using this Elephanto's saved settings.")
    }

    var pauseScheduleOptions: some View {
        PauseScheduleOptionsView(
            option: $pauseScheduleOption,
            durationCount: $pauseDurationCount,
            durationUnit: $pauseDurationUnit,
            pauseEndDate: { count, unit in
                controller.proposedPauseEndDate(count: count, unit: unit)
            },
            hourFormat: hourFormat,
            accentColor: blue,
            onOptionChanged: playControlSound
        ) { option, count, unit in
            playControlSound()
            showingPauseScheduleOptions = false
            showingDashboardPreviewPauseOptions = false
            guard let scheduleID = controller.selectedScheduleID else { return }
            let indefinite = option == .untilResumed
            let durationDescription = indefinite
                ? "until you resume it"
                : "for \(count) \(unit.title(for: count).lowercased())"
            DispatchQueue.main.async {
                guard controller.selectedScheduleID == scheduleID else { return }
                guard ScheduleConfirmationWindow.confirm(
                    title: "Pause Schedule?",
                    message: "Pause automatic Daily Sync and Backup Refresh runs \(durationDescription)? Elephanto Now will remain available.",
                    confirmTitle: "Pause Schedule", details: .init(badge: .pause)
                ) else { return }
                guard controller.selectedScheduleID == scheduleID else { return }
                controller.pauseSelectedSchedule(
                    indefinitely: indefinite,
                    count: count,
                    unit: unit
                )
            }
        }
        .keyboardNavigationScope {
            showingPauseScheduleOptions = false
            showingDashboardPreviewPauseOptions = false
        }
    }

    var compactRemoveScheduleButton: some View {
        KeyboardButton(role: .destructive) { requestScheduleRemoval() } label: {
            Label("Remove", systemImage: "trash")
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .customHoverHighlight()
        .buttonStyle(PlanScheduleActionButtonStyle(kind: .remove))
        .elephantoKeyboardFocusable()
        .keyboardControlLabel("Remove Elephanto Scheduler")
        .quickHelp("Remove this Elephanto scheduler and its saved schedule settings.")
    }

    var compactStopScheduleButton: some View {
        KeyboardButton(role: .destructive) { requestScheduleStop() } label: {
            Label("Stop", systemImage: "stop.circle")
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .customHoverHighlight()
        .buttonStyle(PlanScheduleActionButtonStyle(kind: .stop))
        .elephantoKeyboardFocusable()
        .disabled(scheduleControlUnavailable)
        .keyboardControlLabel("Stop Elephanto Plan")
        .quickHelp("Stop automatic runs while keeping this Elephanto Plan and its backup history.")
    }

    func playControlSound() {
        ElephantoSoundPlayer.playSelected()
    }

    /// Copies an Active Backups path and confirms the action through Dashboard status.
    func copyPath(_ path: String, name: String) {
        // Empty inactive plans must not put meaningless text on the pasteboard.
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(path, forType: .string)
        playControlSound()
        controller.status = "\(name) path copied."
    }

    // MARK: Action feedback

    func requestScheduleInstallation() {
        guard controller.canSubmitSchedule else { return }
        playControlSound()
        guard controller.validate(), controller.scheduleCanBeSaved() else { return }
        let isModification = !controller.isNewElephantoPlan
        let source = controller.source
        let selectedPlanID = controller.selectedScheduleID
        let destinations = [controller.target] +
            (controller.secondaryDestinationEnabled ? [controller.secondaryTarget] : [])
        let archivesEnabled = controller.refreshEnabled
        Task {
            let warnings = await Task.detached(priority: .utility) {
                BackupSpaceAssessment.warnings(source: source, destinations: destinations,
                                               archivesEnabled: archivesEnabled)
            }.value
            guard controller.canSubmitSchedule, controller.source == source,
                  controller.selectedScheduleID == selectedPlanID,
                  controller.refreshEnabled == archivesEnabled,
                  controller.target == destinations[0],
                  (controller.secondaryDestinationEnabled ? [controller.secondaryTarget] : [])
                    == Array(destinations.dropFirst()) else { return }
            let title = isModification ? "Save Schedule Changes?" : "Install Elephanto Schedule?"
            var message = isModification
                ? "Save the current settings for this Elephanto Plan?"
                : "Install this Elephanto Plan and enable its automatic schedule?"
            if archivesEnabled {
                message += " Backup Refresh creates an archive, then matches the destination to the source, including deleting destination-only files."
            }
            if !warnings.isEmpty {
                message += "\n\nStorage warning: " + warnings.joined(separator: " ")
            }
            guard ScheduleConfirmationWindow.confirm(
                title: title,
                message: message,
                confirmTitle: isModification ? "Save Changes" : "Install Schedule",
                details: .init(chips: isModification ? ["Source", "Destination", "Timing", "Schedule"] : [], badge: .save)
            ) else { return }
            installConfirmed()
        }
    }

    func installConfirmed() {
        controller.installSchedule()
    }

    func runBackupAction() {
        playControlSound()
        guard controller.manualBackupCanStart() else { return }
        guard ScheduleConfirmationWindow.confirm(
            title: "Run Elephanto Now?",
            message: "Start a manual backup for the selected Elephanto Plan now?",
            confirmTitle: "Run Elephanto Now", details: .init(badge: .run)
        ) else { return }
        controller.runBackupNow(useSavedSchedule: true)
    }

    func openLogsAction() {
        playControlSound()
        controller.openLogs()
    }

    var scheduleControlUnavailable: Bool {
        !controller.selectedScheduleControlIsAvailable
            || controller.isWorking
            || (selection == .elephantoPlan && controller.isNewElephantoPlan)
    }

    func toggleSkipNextRunAction() {
        playControlSound()
        let willCancel = controller.selectedScheduleHasPendingSkip
        let archiveOnly = controller.selectedScheduleSkipIsArchiveOnly
        guard ScheduleConfirmationWindow.confirm(
            title: willCancel
                ? (archiveOnly ? "Cancel Skip Next Archive?" : "Cancel Skip Next Run?")
                : (archiveOnly ? "Skip Next Archive?" : "Skip Next Scheduled Run?"),
            message: willCancel
                ? (archiveOnly ? "The next scheduled archive will proceed." : "The next automatic run will proceed at its scheduled time.")
                : (archiveOnly ? controller.selectedScheduleArchiveSkipMessage : "The next automatic Daily Sync or Backup Refresh run will be skipped once."),
            confirmTitle: willCancel ? "Cancel Skip" : (archiveOnly ? "Skip Archive" : "Skip Next Run"),
            details: .init(badge: willCancel ? .resume : .skip)
        ) else { return }
        controller.setSkipNextRun(!willCancel)
    }

    func pauseOrResumeScheduleAction() {
        playControlSound()
        if controller.selectedScheduleIsPaused {
            guard ScheduleConfirmationWindow.confirm(
                title: "Resume Schedule?",
                message: "Automatic Daily Sync and Backup Refresh runs will return to their normal schedule.",
                confirmTitle: "Resume Schedule", details: .init(badge: .resume)
            ) else { return }
            controller.resumeSelectedSchedule()
        } else {
            pauseScheduleOption = .defaultOption
            pauseDurationCount = 1
            pauseDurationUnit = .days
            showingPauseScheduleOptions = true
        }
    }

    func activateScheduleAction() {
        playControlSound()
        guard ScheduleConfirmationWindow.confirm(
            title: "Activate Elephanto Plan?",
            message: "Restart automatic runs using this Elephanto Plan's saved settings.",
            confirmTitle: "Activate Plan", details: .init(badge: .resume)
        ) else { return }
        controller.reactivateSelectedSchedule()
    }

    func requestScheduleStop() {
        guard controller.scheduleCanBeStopped(useSavedSchedule: selection != .elephantoPlan) else { return }
        playControlSound()
        guard ScheduleConfirmationWindow.confirm(
            title: "Stop Elephanto Plan?",
            message: "You can activate it again later.",
            confirmTitle: "Stop Elephanto Plan",
            destructive: true,
            details: .init(rows: [
                .init(title: "Will stop", detail: "Automatic Daily Sync and Backup Refresh runs", symbol: "pause"),
                .init(title: "Will be kept", detail: "Plan, backups, archives, settings and history", symbol: "checkmark")
            ], badge: .stop)
        ) else { return }
        stopConfirmed()
    }

    func stopConfirmed() {
        controller.stopSelectedSchedule(useSavedSchedule: selection != .elephantoPlan)
    }

    func requestScheduleRemoval() {
        guard controller.scheduleCanBeRemoved(useSavedSchedule: selection != .elephantoPlan) else { return }
        playControlSound()
        guard ScheduleConfirmationWindow.confirm(
            title: "Remove Elephanto Scheduler?",
            message: "Daily Sync and Backup Refresh will stop running automatically. Existing backups and archives on disk will not be deleted.",
            confirmTitle: "Remove Elephanto Scheduler",
            destructive: true, details: .init(badge: .remove)
        ) else { return }
        removeConfirmed()
    }

    func removeConfirmed() {
        controller.uninstallSchedule(useSavedSchedule: selection != .elephantoPlan)
    }

    func discardScheduleChangesAction() {
        guard controller.canDiscardScheduleChanges else { return }
        playControlSound()
        guard ScheduleConfirmationWindow.confirm(
            title: controller.isNewElephantoPlan ? "Discard New Plan Changes?" : "Discard Schedule Changes?",
            message: controller.isNewElephantoPlan
                ? "Clear this unsaved Elephanto Plan and return to the empty form? Existing plans and backups will stay unchanged."
                : "Restore this Elephanto Plan to its last saved source, destination, timing, and schedule settings?",
            confirmTitle: "Discard Changes",
            destructive: true, details: .init(badge: .discard)
        ) else { return }
        controller.discardScheduleChanges()
        if controller.isNewElephantoPlan {
            planTusksExpanded = true
            planScheduleExpanded = false
            planArchivalExpanded = false
        }
    }

    func controlChanged() {
        // Clear first responder so DatePicker/Picker focus rings do not remain stuck.
        DispatchQueue.main.async {
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }
}

enum DestinationRemovalConfirmation: CaseIterable {
    case primary, secondary

    var title: String {
        self == .primary ? "Remove Primary Elephanto?" : "Remove Secondary Elephanto?"
    }
    var confirmTitle: String { self == .primary ? "Remove Primary" : "Remove Secondary" }
    var message: String {
        let change = self == .primary
            ? "Secondary Elephanto will become Primary Elephanto."
            : "Primary Elephanto will keep its current destination."
        return change + " Existing backup files and archives are kept. Save Changes to apply this edit to the plan."
    }
    var details: ElephantoAlertDetails { .init(badge: .remove) }

    @MainActor
    static func present(_ removal: Self) -> Bool {
        UpdateActionDialog.present(title: removal.title, detail: removal.message,
            primaryButtonTitle: removal.confirmTitle, secondaryButtonTitle: "Cancel",
            compact: true, destructive: true, details: removal.details,
            defaultPrimary: false, icon: NSApp.applicationIconImage)
    }

    /// Confirmation edits the draft only. Recheck its identity after the modal loop.
    @MainActor @discardableResult
    func request(in controller: BackupController,
                 confirm: @MainActor (Self) -> Bool = DestinationRemovalConfirmation.present) -> Bool {
        guard !controller.isNewElephantoPlan, controller.secondaryDestinationEnabled,
              !controller.secondaryTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let planID = controller.selectedScheduleID
        let source = controller.source, primary = controller.target, secondary = controller.secondaryTarget
        guard confirm(self), controller.selectedScheduleID == planID,
              !controller.isNewElephantoPlan, controller.secondaryDestinationEnabled,
              controller.source == source, controller.target == primary,
              controller.secondaryTarget == secondary else { return false }
        switch self {
        case .primary: controller.removePrimaryAndPromoteSecondary()
        case .secondary: controller.removeSecondaryDestination()
        }
        return true
    }
}

enum ScheduleConfirmationWindow {
    @MainActor
    static func confirm(
        title: String,
        message: String,
        confirmTitle: String,
        destructive: Bool = false,
        details: ElephantoAlertDetails? = nil
    ) -> Bool {
        UpdateActionDialog.present(
            title: title,
            detail: message,
            primaryButtonTitle: confirmTitle,
            secondaryButtonTitle: "Cancel",
            destructive: destructive, details: details,
            icon: NSApp.applicationIconImage
        )
    }

    /// Proceed only after an explicit discard or a successful save.
    static func resolveUnsavedChanges(_ response: NSApplication.ModalResponse,
                                     save: () -> Bool, discard: () -> Void) -> Bool {
        switch response {
        case .alertFirstButtonReturn: return save()
        case .alertSecondButtonReturn: discard(); return true
        default: return false
        }
    }

    static let discardActionIdentifier = "elephanto-discard-changes"
    static let discardActionSymbol = "xmark.circle"
    static let saveActionIdentifier = "elephanto-save-plan-changes"

    @MainActor
    static func configureSaveButton(_ button: NSButton) {
        button.identifier = .init(saveActionIdentifier)
        button.image = NSImage(systemSymbolName: ElephantoAlertBadge.save.symbol, accessibilityDescription: "Save Changes")
        button.imagePosition = .imageLeading
    }

    @MainActor
    static func configureDiscardButton(_ button: NSButton) {
        button.identifier = .init(discardActionIdentifier)
        button.image = NSImage(systemSymbolName: discardActionSymbol, accessibilityDescription: "Discard Changes")
        button.imagePosition = .imageLeading
        button.hasDestructiveAction = true
    }

    @MainActor
    static func runCentered(_ alert: NSAlert) -> NSApplication.ModalResponse {
        UpdateActionDialog.presentResponse(
            title: alert.messageText,
            detail: alert.informativeText,
            primaryButtonTitle: alert.buttons.first?.title ?? "OK",
            secondaryButtonTitle: alert.buttons.count > 1 ? alert.buttons[1].title : nil,
            thirdButtonTitle: alert.buttons.count > 2 ? alert.buttons[2].title : nil,
            destructive: alert.buttons.first?.hasDestructiveAction ?? false,
            secondaryDestructive: alert.buttons.count > 1 && alert.buttons[1].hasDestructiveAction,
            details: .nativeAlert(alert),
            icon: alert.icon
        )
    }
}

/// Navigation callers need a synchronous decision. AppKit keeps Cancel and
/// window events live while the worker inspects the proposed folders.
@MainActor
final class ScheduleSaveCheck {
    typealias Result = (preflight: NewPlanExternalPreflight.Result, warnings: [String])
    typealias Work = @Sendable () -> Result

    private weak var panel: NSPanel?
    private var result: Result?

    func run(_ check: @escaping Work, present: (((NSPanel) -> Void) -> NSApplication.ModalResponse)? = nil) -> Result? {
        var worker: Task<Void, Never>?
        defer { panel = nil; worker?.cancel() }
        let start: (NSPanel) -> Void = { [self] panel in
            self.panel = panel
            worker = Task.detached(priority: .userInitiated) { [weak self] in
                let checked = check()
                guard !Task.isCancelled else { return }
                // A modal loop need not service the main dispatch queue.
                RunLoop.main.perform(inModes: [.modalPanel]) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, let panel = self.panel, NSApp.modalWindow === panel else { return }
                        self.result = checked
                        NSApp.stopModal(withCode: .OK)
                        // Completion is a run-loop block, not a mouse or key
                        // event. Unblock AppKit's outstanding nextEvent call.
                        if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: panel.windowNumber, context: nil, subtype: 0, data1: 0, data2: 0) {
                            NSApp.postEvent(wake, atStart: true)
                        }
                    }
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
        }
        let response = present?(start) ?? UpdateActionDialog.presentResponse(
            title: "Checking backup folders",
            detail: "Verifying folder access and available space before saving your plan.",
            primaryButtonTitle: "Cancel", details: .init(badge: .information),
            icon: NSApp.applicationIconImage, onPresentation: start)
        return response == .OK ? result : nil
    }
}

@MainActor
final class ScheduleEditSession {
    static let shared = ScheduleEditSession()
    private weak var controller: BackupController?
    private var skipsNextTerminationConfirmation = false

    func register(_ controller: BackupController) {
        self.controller = controller
    }

    func allowNextTerminationWithoutConfirmation() {
        skipsNextTerminationConfirmation = true
    }

    /// Returns true when the window or app may close.
    func confirmBeforeClosing(confirm: ((NSAlert) -> NSApplication.ModalResponse)? = nil) -> Bool {
        if skipsNextTerminationConfirmation {
            skipsNextTerminationConfirmation = false
            return true
        }
        guard let controller, controller.hasUnsavedScheduleChanges else { return true }
        // An empty new-plan form has no source to save. Hidden/default changes
        // must not turn first launch or final-plan removal into a close warning.
        if controller.isNewElephantoPlan,
           controller.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Save Changes Before Closing?"
        alert.informativeText = controller.refreshEnabled
            ? "This Elephanto Plan has unsaved changes. Save them before closing, discard them, or return to the app. Backup Refresh may remove destination files that are no longer in the source when it next runs."
            : "This Elephanto Plan has unsaved changes. Save them before closing, discard them, or return to the app."
        alert.addButton(withTitle: "Save Changes")
        alert.addButton(withTitle: "Discard Changes")
        alert.addButton(withTitle: "Cancel")
        ScheduleConfirmationWindow.configureSaveButton(alert.buttons[0])
        ScheduleConfirmationWindow.configureDiscardButton(alert.buttons[1])
        alert.buttons[2].keyEquivalent = "\u{1b}"

        return ScheduleConfirmationWindow.resolveUnsavedChanges(
            confirm?(alert) ?? ScheduleConfirmationWindow.runCentered(alert),
            save: { controller.saveBeforeLeavingPlan() },
            discard: { controller.discardScheduleChanges() })
    }
}

struct ScheduleCloseGuard: NSViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WindowObserverView {
        let view = WindowObserverView()
        view.windowChanged = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: WindowObserverView, context: Context) {
        context.coordinator.attach(to: nsView.window)
    }

    static func dismantleNSView(_ nsView: WindowObserverView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class WindowObserverView: NSView {
        var windowChanged: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowChanged?(window)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        private weak var window: NSWindow?
        private weak var originalTarget: AnyObject?
        private var originalAction: Selector?

        func attach(to newWindow: NSWindow?) {
            guard newWindow !== window else { return }
            detach()
            guard let newWindow, let closeButton = newWindow.standardWindowButton(.closeButton) else { return }
            window = newWindow
            originalTarget = closeButton.target
            originalAction = closeButton.action
            closeButton.target = self
            closeButton.action = #selector(closeRequested(_:))
        }

        func detach() {
            guard let window, let closeButton = window.standardWindowButton(.closeButton),
                  closeButton.target === self else {
                self.window = nil
                originalTarget = nil
                originalAction = nil
                return
            }
            closeButton.target = originalTarget
            closeButton.action = originalAction
            self.window = nil
            originalTarget = nil
            originalAction = nil
        }

        @objc private func closeRequested(_ sender: Any?) {
            guard ScheduleEditSession.shared.confirmBeforeClosing() else { return }
            window?.close()
        }
    }
}
