import SwiftUI
import AppKit
import Foundation

// Appearance, sounds, notifications, hour format, and Permissions.

/// Reset only app preferences exposed by Settings/Help. Never clear a domain:
/// that also contains update trust, onboarding and notification receipts.
@MainActor
enum AppPreferencesReset {
    static var defaultValues: [String: Any] {
        [
            "appearanceMode": AppAppearance.defaultAppearance.rawValue,
            ElephantoAccentTheme.preferenceKey: ElephantoAccentTheme.blue.rawValue,
            ElephantoLiquidGlass.preferenceKey: ElephantoLiquidGlass.defaultChoice.rawValue,
            "hourFormat": "24",
            "controlSoundsEnabled": true,
            AppLaunchSound.enabledKey: true,
            "controlSoundName": ElephantoControlSound.sugarcane.rawValue,
            "automaticUpdatesEnabled": true,
            StorageMapPalette.preferenceKey: StorageMapPalette.default.rawValue,
            "hideExplorerPageMap": false,
            StorageMapDialSound.preferenceKey: true,
            DashboardPlanVisibility.showHiddenKey: false,
            DashboardCopiedDataVisibility.preferenceKey: DashboardCopiedDataVisibility.defaultEnabled,
            DuplicateFileTypeSelection.preferenceKey: DuplicateFileTypeSelection.all.rawValue
        ]
    }

    @discardableResult
    static func apply(confirmed: Bool, to defaults: UserDefaults = .standard) -> Bool {
        guard confirmed else { return false }
        for (key, value) in defaultValues { defaults.set(value, forKey: key) }
        return true
    }
}

/// Dashboard measurements start once per app session; subsequent scans are explicit.
struct DashboardStorageCacheRefreshPolicy: Equatable {
    enum Trigger { case entry, manual }

    func permitsCacheRefresh(_ trigger: Trigger, reviewOnly: Bool = false,
                             busy: Bool = false, confirmationPresented: Bool = false,
                             hasMeasurement: Bool = false) -> Bool {
        !confirmationPresented && (trigger == .manual || !hasMeasurement)
    }

    func permitsStorageRefresh(_ trigger: Trigger, reviewOnly: Bool = false,
                               preview: Bool = false, busy: Bool = false,
                               hasMeasurement: Bool = false) -> Bool {
        !reviewOnly && !preview && (trigger == .manual || !hasMeasurement)
    }
}

extension RemindersContentView {
    /// App-wide execution state stays visible without changing any plan control.
    var globalBackupPauseNotice: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "pause.circle.fill")
                .font(.system(size: 24, weight: .medium)).foregroundStyle(.orange)
                .frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(controller.globalBackupControlIssue == nil ? "Elephanto paused" : "Backup controls need attention")
                    .font(ElephantoTypography.rowTitle)
                Text(controller.globalBackupControlIssue
                    ?? "Live, Snapshot and Archive Only are paused across all plans. Restore and storage review remain available.")
                    .font(ElephantoTypography.supporting).foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            GlobalBackupPauseControl(paused: true) {
                requestGlobalBackupPauseChange(paused: false)
            }.frame(width: 164)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(colorScheme == .dark ? 0.12 : 0.075), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.25), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("GlobalBackupPauseNotice")
    }

    func preferenceIcon(_ symbol: String, tint: Color = .primary) -> some View {
        Image(systemName: symbol).elephantoIconHoverFeedback()
            .elephantoIconEntrance()
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(ElephantoBlueIconInk(tint: tint))
            .elephantoIconTile(tint: tint, size: 30)
            .accessibilityHidden(true)
    }

    func preferenceRow<Control: View>(_ title: String, subtitle: String? = nil, icon: String,
                                             tint: Color, controlWidth: CGFloat? = ElephantoControlMetrics.standardWidth,
                                             @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            preferenceIcon(icon, tint: tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(ElephantoTypography.rowTitle).lineLimit(2)
                if let subtitle {
                    Text(subtitle)
                        .font(ElephantoTypography.supporting)
                        .foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 16)
            control().frame(width: controlWidth, alignment: .trailing)
        }
        .padding(.horizontal, ElephantoSectionMetrics.inset)
        .padding(.vertical, 8)
        .controlSize(ElephantoControlMetrics.standardControlSize)
    }

    var preferencesGroup: some View {
        listGroup(title: "General", systemImage: "gearshape.fill", color: RemindersSidebarItem.preferences.color) {
            preferenceRow("Appearance", icon: "paintbrush.fill", tint: .purple,
                          controlWidth: AppAppearance.controlWidth) { appearancePicker }
            listDivider
            preferenceRow("Hour Format", icon: "clock", tint: teal) {
                Picker("Hour Format", selection: $hourFormat.withControlSound(deferred: true)) {
                    Text("12HR").tag("12")
                    Text("24HR").tag("24")
                }
                .labelsHidden()
                .pickerStyle(.segmented).elephantoNativeControlGlass()
                .elephantoKeyboardFocusable()
                .controlSize(ElephantoControlMetrics.standardControlSize)
                .frame(width: ElephantoControlMetrics.standardWidth)
                .elephantoClickableShape(cornerRadius: 6)
                .keyboardControlLabel("Hour Format")
                .quickHelp("Choose 12-hour or 24-hour time display.")
                .onChange(of: hourFormat) { _ in
                    controller.refreshScheduleStatus()
                }
            }
            listDivider
            preferenceRow("Backup notifications", icon: "bell.fill",
                          tint: Color(red: 0.90, green: 0.25, blue: 0.48)) {
                KeyboardToggle("Backup notifications", isOn: $controller.notificationsEnabled)
                    .labelsHidden()
                    .toggleStyle(ElephantoLabeledSwitchStyle(accessibilityLabel: "Backup notifications"))
            }
            listDivider
            preferenceRow(
                "Opening sound",
                subtitle: "Play the welcome sound when Elephanto opens and Control sounds is enabled",
                icon: "waveform",
                tint: blue
            ) {
                KeyboardToggle("Opening sound", isOn: $launchSoundEnabled)
                    .labelsHidden()
                    .toggleStyle(ElephantoLabeledSwitchStyle(accessibilityLabel: "Opening sound"))
            }
            listDivider
            preferenceRow("Control sounds", icon: "speaker.wave.2.fill", tint: blue) {
                KeyboardToggle("Control sounds", isOn: $controlSoundsEnabled)
                    .labelsHidden()
                    .toggleStyle(ElephantoLabeledSwitchStyle(accessibilityLabel: "Control sounds"))
            }
            listDivider
            preferenceRow(
                "Interaction sound",
                subtitle: "Used for controls and successful actions",
                icon: "music.note",
                tint: .indigo,
                controlWidth: ElephantoControlMetrics.namedChoiceWidth
            ) {
                controlSoundPicker
            }

        }
        .background(NativeLayoutMarker("preferences-general-group-layout"))
        .onAppear { controller.refreshGlobalBackupControl() }
    }

    private var liquidGlassPicker: some View {
        KeyboardMenu(customLabel: true, popoverWidth: 190, choiceSpacing: 2) {
            ForEach(ElephantoLiquidGlass.allCases) { choice in
                KeyboardButton {
                    liquidGlassName = choice.rawValue
                    playControlSound()
                } label: {
                    ElephantoPickerChoiceRow(selected: liquidGlass == choice,
                                             accentColor: appControlTint, minimumHeight: 32) {
                        Text(choice.rawValue).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.buttonStyle(.plain).keyboardControlLabel("Use " + choice.rawValue + " Liquid Glass")
            }
        } label: {
            HStack(spacing: 7) {
                Text(liquidGlass.rawValue)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }.padding(.horizontal, 10).frame(height: ElephantoControlMetrics.standardHeight)
                .elephantoBalancedGlass(tint: appAccent, radius: 7, surface: .control)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).consistentControlBorder().keyboardControlLabel("Liquid Glass")
            .accessibilityValue(liquidGlass.rawValue)
    }

    var storageMapPreferencesGroup: some View {
        let settings = StorageMapColorSettings(name: storageMapPaletteName)
        let palette = settings.palette
        return listGroup(title: "Elephanto View", systemImage: "macwindow", color: teal) {
            preferenceRow("Accent color", subtitle: "Use Blue or Lime for controls and active badges.",
                icon: "paintpalette.fill", tint: appControlTint) {
                KeyboardMenu(customLabel: true, popoverWidth: 190, choiceSpacing: 2) {
                    ForEach(ElephantoAccentTheme.allCases) { choice in
                        KeyboardButton {
                            accentThemeName = choice.rawValue
                            playControlSound()
                        } label: {
                            ElephantoPickerChoiceRow(selected: accentTheme == choice,
                                accentColor: appControlTint, minimumHeight: 32) {
                                HStack(spacing: 8) {
                                    Circle().fill(choice.fill(for: colorScheme)).frame(width: 14, height: 14)
                                    Text(choice.rawValue).frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }.buttonStyle(.plain).keyboardControlLabel("Use " + choice.rawValue + " accent")
                    }
                } label: {
                    HStack(spacing: 7) {
                        Circle().fill(appAccent).frame(width: 14, height: 14)
                        Text(accentTheme.rawValue); Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }.padding(.horizontal, 10).frame(height: ElephantoControlMetrics.standardHeight)
                        .elephantoBalancedGlass(tint: appAccent, radius: 7, surface: .control)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).consistentControlBorder().keyboardControlLabel("Elephanto accent color")
            }
            listDivider
            preferenceRow("Liquid Glass", subtitle: "Adjust reflections on panels and controls.",
                icon: "drop.fill", tint: teal) {
                liquidGlassPicker
            }
            listDivider
            preferenceRow("Map color", subtitle: hideExplorerPageMap ? "Show the results map to change its color." : palette.summary, icon: "chart.pie.fill", tint: teal) {
                KeyboardMenu(customLabel: true, popoverWidth: 230, choiceSpacing: 2) {
                    ForEach(StorageMapPalette.allCases) { choice in
                        KeyboardButton {
                            guard !hideExplorerPageMap else { return }
                            storageMapPaletteName = choice.rawValue; playControlSound()
                        } label: {
                            ElephantoPickerChoiceRow(selected: palette == choice, accentColor: teal, minimumHeight: 32) {
                                HStack(spacing: 8) {
                                    Circle().fill(StorageMapColorSettings(name: choice.rawValue).swatch).frame(width: 14, height: 14)
                                    Text(choice.rawValue).frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }.buttonStyle(.plain).keyboardControlLabel("Use " + choice.rawValue + " map colors")
                    }
                } label: {
                    HStack(spacing: 7) {
                        Circle().fill(settings.swatch).frame(width: 14, height: 14)
                        Text(palette.rawValue); Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }.padding(.horizontal, 10).frame(height: ElephantoControlMetrics.standardHeight)
                        .elephantoBalancedGlass(radius: 7, surface: .control)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).consistentControlBorder().keyboardControlLabel("Storage map color")
                    .disabled(hideExplorerPageMap)
                    .opacity(hideExplorerPageMap ? 0.45 : 1)
                    .accessibilityHint(hideExplorerPageMap ? "Show the results map to change its color." : palette.summary)
            }
            listDivider
            preferenceRow("Hide Explorer Page Map", subtitle: "Hide the results map only. Showing it again rescans the selected folder.",
                icon: "rectangle.split.2x1", tint: teal) {
                KeyboardToggle("Hide Explorer Page Map", isOn: $hideExplorerPageMap).labelsHidden()
                    .toggleStyle(ElephantoLabeledSwitchStyle(accessibilityLabel: "Hide Explorer Page Map"))
                    .keyboardControlLabel("Hide Explorer Page Map")
            }
            listDivider
            preferenceRow("Map dial sound", subtitle: "Tick when crossing map segments, daily copied-data bars or sidebar icons, including while arranging icons. Requires Control sounds.",
                icon: "dial.medium.fill", tint: teal) {
                KeyboardToggle("Map dial sound", isOn: $storageMapDialSoundEnabled).labelsHidden()
                    .toggleStyle(ElephantoLabeledSwitchStyle(accessibilityLabel: "Map dial sound"))
                    .keyboardControlLabel("Map dial sound")
            }
            listDivider
            preferenceRow("Show Data copied on Dashboard",
                subtitle: "Show copy totals and daily bars on Dashboard.", icon: "chart.bar.fill", tint: blue) {
                KeyboardToggle("Show Data copied on Dashboard", isOn: $showDataCopiedOnDashboard)
                    .labelsHidden()
                    .toggleStyle(ElephantoLabeledSwitchStyle(accessibilityLabel: "Show Data copied on Dashboard"))
                    .keyboardControlLabel("Show Data copied on Dashboard")
            }
            .background(NativeLayoutMarker("preferences-show-copied-data-row"))
            listDivider
            preferenceRow("Show hidden Elephantos",
                subtitle: "Enter your Elephanto Secure password to show hidden Elephantos across Dashboard, Plan, History, Restore and Notifications for this app session. Backups and schedules stay unchanged.", icon: "eye.slash", tint: blue) {
                KeyboardToggle("Show hidden Elephantos", isOn: showHiddenElephantosBinding)
                    .labelsHidden().toggleStyle(ElephantoLabeledSwitchStyle(accessibilityLabel: "Show hidden Elephantos"))
                    .quickHelp("Requires your Elephanto Secure password each time you turn this on. Turning it off hides them again; backups and schedules keep running.")
            }
        }
        .background(NativeLayoutMarker("preferences-elephanto-view-group-layout"))
    }

    var permissionsGroup: some View {
        listGroup(title: "Permissions", systemImage: "lock.shield.fill", color: RemindersSidebarItem.preferences.color,
                  accessoryBesideTitle: true, headerAccessory: {
            ElephantoInfoHelp(text: Self.permissionsHelp, label: "About Permissions and Full Disk Access")
        }) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 12) {
                    preferenceIcon(controller.fullDiskAccessGranted ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
                                   tint: controller.fullDiskAccessGranted ? green : .orange)
                        .background(NativeLayoutMarker("preferences-permission-shield"))

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            Text("Full Disk Access")
                                .fontWeight(.semibold)
                            if controller.fullDiskAccessGranted {
                                Label("Granted", systemImage: "checkmark.circle.fill").elephantoIconHoverFeedback()
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(green)
                                    .keyboardControlLabel("Full Disk Access granted")
                                    .background(NativeLayoutMarker("preferences-permission-badge"))
                            } else {
                                let badge = RoundedRectangle(cornerRadius: 10.5, style: .circular)
                                Label(controller.fullDiskAccessDenied ? FullDiskAccessPresentation.deniedTitle : FullDiskAccessPresentation.unverifiedTitle, systemImage: "exclamationmark.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(ElephantoReadableTint(.orange))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.orange.opacity(0.13), in: badge)
                                    .overlay(badge.strokeBorder(Color.orange.opacity(0.28), lineWidth: 1))
                                    .fixedSize(horizontal: true, vertical: false)
                                    .background(NativeLayoutMarker("preferences-permission-badge"))
                            }
                        }
                        .background(NativeLayoutMarker("preferences-permission-heading"))
                        Text(controller.fullDiskAccessGranted
                             ? "Granted. Elephanto can access protected folders for complete backups."
                             : controller.fullDiskAccessDenied ? FullDiskAccessPresentation.deniedDetail : FullDiskAccessPresentation.unverifiedDetail)
                            .font(.caption)
                            .foregroundStyle(ElephantoSecondaryText())
                            .fixedSize(horizontal: false, vertical: true)
                            .background(NativeLayoutMarker("preferences-permission-detail"))
                    }.background(NativeLayoutMarker("preferences-permission-status"))

                    Spacer(minLength: 16)

                    KeyboardButton {
                        controller.refreshFullDiskAccessStatusInBackground(userInitiated: true)
                        playControlSound()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .frame(width: ElephantoControlMetrics.standardWidth)
                    .buttonStyle(ElephantoSecondaryButtonStyle())
                    .elephantoKeyboardFocusable()
                    .controlSize(ElephantoControlMetrics.standardControlSize)
                    .accessibilityValue(controller.fullDiskAccessRefreshInProgress ? "Refreshing" : "Ready")
                    .keyboardControlLabel("Refresh Full Disk Access status")
                    .quickHelp("Refresh Full Disk Access status.")
                    .background(NativeLayoutMarker("preferences-permission-refresh"))

                    KeyboardButton {
                        playControlSound()
                        controller.openPrivacySettings()
                    } label: {
                        Label("Open Settings", systemImage: "gearshape")
                            .fixedSize(horizontal: true, vertical: false)
                    }
                        .buttonStyle(ElephantoSecondaryButtonStyle())
                        .elephantoKeyboardFocusable()
                        .fixedSize(horizontal: true, vertical: false)
                        .keyboardControlLabel("Open Settings")
                        .controlSize(ElephantoControlMetrics.standardControlSize)
                        .quickHelp("Open macOS Privacy & Security settings.")
                        .background(NativeLayoutMarker("preferences-permission-settings"))
                }
                .background(NativeLayoutMarker("preferences-permission-main-row"))
                // Keep feedback space stable, outside the visible row's alignment.
                Text(controller.fullDiskAccessLastManualRefresh == nil ? " "
                     : controller.fullDiskAccessLastManualRefreshChanged ? "Status refreshed" : "Refreshed · No change")
                    .font(.caption).foregroundStyle(ElephantoSecondaryText())
                    .frame(height: 14, alignment: .leading)
                    .quickHelp(controller.fullDiskAccessLastManualRefresh.map { "Last checked " + $0.formatted(date: .abbreviated, time: .standard) } ?? "")
                    .accessibilityHidden(controller.fullDiskAccessLastManualRefresh == nil)
                    .accessibilityLabel(controller.fullDiskAccessLastManualRefreshChanged ? "Full Disk Access status refreshed" : "Full Disk Access: Refreshed · No change")
                    .background(NativeLayoutMarker("preferences-permission-feedback"))
                    .padding(.leading, 30 + 12)
            }
            .background(NativeLayoutMarker("preferences-permission-row"))
            .padding(.horizontal, ElephantoSectionMetrics.inset)
            .padding(.vertical, 7)
            .frame(minHeight: 44)
        }
    }

    static let permissionsHelp = """
    Full Disk Access lets Elephanto read protected folders macOS otherwise blocks, for backups and more complete storage and cache scans.

    You can still use accessible folders without it. You choose your backup destinations; Elephanto does not upload backup contents to us or collect in-app usage analytics.

    Storage Explorer and Cache Review only move selected eligible items to Trash after your confirmation. Put them back before Trash is emptied.

    You can revoke access at any time in System Settings.
    """

    var advancedSettingsGroup: some View {
        listGroup(title: "Advanced Settings", systemImage: "slider.horizontal.3",
                  color: Color(red: 0.93, green: 0.48, blue: 0.12),
                  accessoryBesideTitle: true, headerAccessory: {
            ElephantoInfoHelp(
                text: "Duplicates check file types controls future Explorer duplicate checks. Backup exclusions apply to future transfers for every Elephanto plan, including installed schedules. Each backup reads the current settings. Files already present in a destination or safety archive are kept.",
                label: "About Advanced Settings"
            )
        }) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    preferenceIcon(controller.backupAutomationIsBlocked ? "pause.circle.fill" : "play.circle.fill",
                                   tint: controller.backupAutomationIsBlocked ? .orange : green)
                        .background(NativeLayoutMarker("preferences-global-backup-icon"))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(controller.backupAutomationIsBlocked ? "Elephanto paused" : "Elephanto running")
                            .font(ElephantoTypography.rowTitle)
                            .accessibilityIdentifier("GlobalBackupPauseSettingsState")
                            .background(NativeLayoutMarker("preferences-global-backup-heading"))
                        Text(controller.backupAutomationIsBlocked
                            ? "All backup plans are paused. Current work stops safely; Restore and storage review remain available."
                            : "Backup work is enabled. Individually paused or stopped plans keep their settings.")
                            .font(ElephantoTypography.supporting)
                            .foregroundStyle(ElephantoSecondaryText())
                            .fixedSize(horizontal: false, vertical: true)
                            .background(NativeLayoutMarker("preferences-global-backup-description"))
                    }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    Spacer(minLength: 16)
                    GlobalBackupPauseControl(paused: controller.backupAutomationIsBlocked) {
                        requestGlobalBackupPauseChange(paused: !controller.backupAutomationIsBlocked)
                    }.frame(width: 164, alignment: .trailing)
                        .background(NativeLayoutMarker("preferences-global-backup-control"))
                }
                .padding(.horizontal, ElephantoSectionMetrics.inset).padding(.vertical, 8)
                .controlSize(ElephantoControlMetrics.standardControlSize)
                .animation(nil, value: controller.backupAutomationIsBlocked)
                .background(NativeLayoutMarker("preferences-global-backup-row"))
                if let issue = controller.globalBackupControlIssue {
                    Text(issue).font(ElephantoTypography.supporting).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, ElephantoSectionMetrics.inset).padding(.bottom, 8)
                }
                listDivider
                primaryBackupFolderPreferences
                listDivider
                HistoryRetentionPreferences(home: controller.historyHomeDirectory)
                listDivider
                DuplicateFileTypesPreferences()
                listDivider
                excludedFoldersPreference
                listDivider
                excludedExtensionsPreference
                listDivider

                preferenceRow(
                    "Hidden files",
                    subtitle: "Skip items whose names begin with a period",
                    icon: "eye.slash.fill",
                    tint: .indigo
                ) {
                    KeyboardToggle("Exclude hidden files", isOn: $controller.excludeHiddenFiles)
                        .labelsHidden()
                        .toggleStyle(ElephantoLabeledSwitchStyle(accessibilityLabel: "Exclude hidden files"))
                        .onChange(of: controller.excludeHiddenFiles) { _ in
                            controller.saveBackupExclusions()
                        }
                }

                listDivider
                preferenceRow(
                    "Cache folders",
                    subtitle: "Skip folders named Cache, Caches, or .cache",
                    icon: "shippingbox.fill",
                    tint: teal
                ) {
                    KeyboardToggle("Exclude cache folders", isOn: $controller.excludeCacheFolders)
                        .labelsHidden()
                        .toggleStyle(ElephantoLabeledSwitchStyle(accessibilityLabel: "Exclude cache folders"))
                        .onChange(of: controller.excludeCacheFolders) { _ in
                            controller.saveBackupExclusions()
                        }
                }

                listDivider
                preferenceRow(
                    "Large files",
                    subtitle: "Skip files larger than the selected size",
                    icon: "doc.badge.ellipsis",
                    tint: .pink,
                    controlWidth: 220
                ) {
                    HStack(spacing: 8) {
                        KeyboardToggle("Exclude large files", isOn: $controller.excludeFilesLargerThan)
                            .labelsHidden()
                            .toggleStyle(ElephantoLabeledSwitchStyle(accessibilityLabel: "Exclude large files"))
                            .onChange(of: controller.excludeFilesLargerThan) { _ in
                                controller.saveBackupExclusions()
                            }

                        TextField("Size", value: maximumFileSizeBinding, format: .number)
                            .literalTextInput()
                            .textFieldStyle(.roundedBorder).elephantoNativeControlGlass()
                            .controlSize(ElephantoControlMetrics.standardControlSize)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 66)
                            .disabled(!controller.excludeFilesLargerThan)
                            .keyboardControlLabel("Maximum included file size in megabytes")
                        Text("MB")
                            .foregroundStyle(controller.excludeFilesLargerThan ? .primary : .secondary)
                        Stepper("", value: maximumFileSizeBinding.withControlSound(deferred: true), in: 1...1_000_000, step: 50)
                            .labelsHidden()
                            .elephantoKeyboardFocusable()
                            .controlSize(ElephantoControlMetrics.standardControlSize).elephantoNativeControlGlass()
                            .disabled(!controller.excludeFilesLargerThan)
                    }
                }
                listDivider
                preferenceRow("Reset app preferences",
                    subtitle: "Restore appearance, sounds and view defaults. Plan settings are kept.",
                    icon: "slider.horizontal.3", tint: appControlTint, controlWidth: nil) {
                    KeyboardButton {
                        requestAppPreferencesReset()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.counterclockwise")
                                .accessibilityHidden(true)
                                .background(NativeLayoutMarker("preferences-reset-defaults-symbol"))
                            Text("Reset to Defaults").lineLimit(1)
                                .background(NativeLayoutMarker("preferences-reset-defaults-title"))
                        }
                        .font(.system(size: 13)).fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(ElephantoSecondaryButtonStyle())
                    .fixedSize(horizontal: true, vertical: false)
                    .background(NativeLayoutMarker("preferences-reset-defaults-action"))
                    .elephantoKeyboardFocusable()
                    .keyboardControlLabel("Reset app preferences to defaults")
                    .quickHelp("Review and confirm before resetting app preferences.")
                }

            }
        }
        .background(NativeLayoutMarker("preferences-advanced-group-layout"))
    }

    private var primaryBackupFolderPreferences: some View {
        VStack(alignment: .leading, spacing: 0) {
            preferenceRow("Default Backup Location",
                          subtitle: "Prefill new plans with a folder named after the source. Existing plans are unchanged.",
                          icon: "folder.badge.gearshape", tint: teal) {
                KeyboardToggle("Use Default for new backup plans", isOn: Binding(
                    get: { controller.primaryBackupFolderDefaults.enabled },
                    set: { controller.setPrimaryBackupDefaultEnabled($0) }))
                    .labelsHidden()
                    .toggleStyle(ElephantoLabeledSwitchStyle(accessibilityLabel: "Use Default for new backup plans"))
                    .fixedSize()
                    .background(NativeLayoutMarker("preferences-default-backup-switch"))
            }
            listDivider
                .background(NativeLayoutMarker("preferences-default-backup-divider"))
            preferenceRow("Backup location", subtitle: controller.primaryBackupBaseFolder,
                          icon: "externaldrive", tint: teal, controlWidth: nil) {
                HStack(spacing: 8) {
                    if controller.primaryBackupFolderDefaults.customFolder != nil {
                        KeyboardButton {
                            playControlSound()
                            controller.setPrimaryBackupDefaultFolder(nil)
                        } label: { Text("Reset Location") }
                        .buttonStyle(.bordered).elephantoKeyboardFocusable().elephantoNativeControlGlass()
                        .keyboardControlLabel("Reset default backup location")
                    }
                    KeyboardButton {
                        playControlSound()
                        controller.choosePrimaryBackupDefaultFolder()
                    } label: {
                        Label("Choose…", systemImage: "folder")
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(ElephantoSecondaryButtonStyle())
                    .fixedSize(horizontal: true, vertical: false)
                    .elephantoKeyboardFocusable()
                    .keyboardControlLabel("Choose default backup location")
                    .background(NativeLayoutMarker("preferences-default-backup-choose"))
                    .quickHelp("Choose where new plans suggest their primary backup folders.")
                    .frame(minWidth: ElephantoControlMetrics.standardWidth, alignment: .trailing)
                    .layoutPriority(1)
                }
            }
        }
        .background(NativeLayoutMarker("preferences-default-primary-backup-folder"))
    }

    private func requestAppPreferencesReset() {
        let confirmed = UpdateActionDialog.present(
            title: "Reset app preferences?",
            detail: "Restore the default appearance, accent, hour format, sounds, automatic update checks and view options? Plans, backups, exclusions, history limits, passwords, permissions, global pause, the default backup location and plan-specific notifications are kept.",
            primaryButtonTitle: "Reset to Defaults", secondaryButtonTitle: "Cancel",
            details: .init(badge: .information), defaultPrimary: false,
            icon: NSApp.applicationIconImage)
        AppPreferencesReset.apply(confirmed: confirmed)
        if confirmed {
            elephantoSecureVisibilityRequest = nil
            dashboardShowHiddenElephantos = false
        }
    }

    private func requestGlobalBackupPauseChange(paused shouldPause: Bool) {
        let confirmed = UpdateActionDialog.present(
            title: shouldPause ? "Pause Elephanto?" : "Resume Elephanto?",
            detail: shouldPause
                ? "Pause Live, Snapshot and Archive Only across all plans? Current work will stop at a safe boundary, and new backups will remain paused after restarting Elephanto. Restore and storage review will still be available."
                : "Allow automatic backups to run again across Elephanto? Individually paused or stopped plans keep their own settings.",
            primaryButtonTitle: shouldPause ? "Pause Elephanto" : "Resume Elephanto", secondaryButtonTitle: "Cancel",
            details: .init(badge: shouldPause ? .pause : .run), defaultPrimary: false,
            icon: NSApp.applicationIconImage)
        guard confirmed else { return }
        // Apply the reviewed choice, even if another state refresh ran while
        // the confirmation was open. Confirming Pause must never resume work.
        controller.setAllBackupsPaused(shouldPause)
        playControlSound()
    }

    private var maximumFileSizeBinding: Binding<Int> {
        Binding(
            get: { controller.maximumExcludedFileSizeMB },
            set: { value in
                controller.maximumExcludedFileSizeMB = min(max(1, value), 1_000_000)
                controller.saveBackupExclusions()
            }
        )
    }

    private var excludedFoldersPreference: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                preferenceIcon("folder.badge.minus", tint: blue)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("Selected Excluded Folders")
                            .font(ElephantoTypography.rowTitle)

                    }
                    Text("Only selected folders located inside a plan's source are skipped")
                        .font(ElephantoTypography.supporting)
                        .foregroundStyle(ElephantoSecondaryText())
                }
                Spacer(minLength: 12)
                KeyboardButton {
                    playControlSound()
                    controller.chooseExcludedFolders()
                } label: {
                    Label("Add Folders", systemImage: "plus")
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        .overlay(NativeLayoutMarker("preferences-add-folders-label").allowsHitTesting(false))
                }
                .frame(minWidth: ElephantoControlMetrics.standardWidth)
                .buttonStyle(ElephantoSecondaryButtonStyle())
                .fixedSize(horizontal: true, vertical: false).layoutPriority(1)
                .elephantoKeyboardFocusable()
                .keyboardControlLabel("Add Folders")
                .controlSize(ElephantoControlMetrics.standardControlSize)
                .quickHelp("Choose folders to exclude from every Elephanto backup.")
            }

            if controller.excludedFolderPaths.isEmpty {
                Text("No folders excluded")
                    .font(ElephantoTypography.supporting)
                    .foregroundStyle(ElephantoSecondaryText())
                    .padding(.leading, 42)
            } else {
                VStack(spacing: 6) {
                    ForEach(controller.excludedFolderPaths, id: \.self) { path in
                        HStack(spacing: 10) {
                            FileSystemIcon(name: URL(fileURLWithPath: path).lastPathComponent,
                                           fileURL: URL(fileURLWithPath: path),
                                           isDirectory: true, size: 17)
                            FolderPathBreadcrumbLabel(path: path)
                                .font(ElephantoTypography.supporting)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .quickHelp(path)
                            Spacer(minLength: 8)
                            KeyboardButton {
                                playControlSound()
                                controller.removeExcludedFolder(path)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .elephantoPlainGlassButton(radius: 8)
                            .elephantoKeyboardFocusable()
                            .foregroundStyle(ElephantoSecondaryText())
                            .keyboardControlLabel("Remove excluded folder \(path)")
                            .quickHelp("Remove this folder from backup exclusions.")
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .elephantoBalancedGlass(radius: 8, surface: .badge)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(.leading, 42)
            }
        }
        .padding(.horizontal, ElephantoSectionMetrics.inset)
        .padding(.vertical, 10)
    }

    private var excludedExtensionsPreference: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                preferenceIcon("doc.fill", tint: .purple)
                VStack(alignment: .leading, spacing: 3) {
                    Text("File extensions")
                        .font(ElephantoTypography.rowTitle)
                    Text("Examples: tmp, iso, mov")
                        .font(ElephantoTypography.supporting)
                        .foregroundStyle(ElephantoSecondaryText())
                }
                Spacer(minLength: 12)
                TextField("Extension", text: $excludedFileExtensionDraft)
                    .literalTextInput()
                    .textFieldStyle(.roundedBorder).elephantoNativeControlGlass()
                    .controlSize(ElephantoControlMetrics.standardControlSize)
                    .frame(width: ElephantoControlMetrics.standardWidth)
                    .onSubmit { addExcludedFileExtension() }
                KeyboardButton("Add", systemImage: "plus") { addExcludedFileExtension() }
                    .buttonStyle(ElephantoSecondaryButtonStyle())
                    .elephantoKeyboardFocusable()
                    .controlSize(ElephantoControlMetrics.standardControlSize)
                    .disabled(BackupExclusionSettings.normalizedFileExtension(excludedFileExtensionDraft) == nil)
                    .quickHelp("Add this file extension to backup exclusions.")
            }

            if controller.excludedFileExtensions.isEmpty {
                Text("No file extensions excluded")
                    .font(ElephantoTypography.supporting)
                    .foregroundStyle(ElephantoSecondaryText())
                    .padding(.leading, 42)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 72, maximum: 130), spacing: 8)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    ForEach(controller.excludedFileExtensions, id: \.self) { fileExtension in
                        HStack(spacing: 5) {
                            Text(".\(fileExtension)")
                            KeyboardButton {
                                playControlSound()
                                controller.removeExcludedFileExtension(fileExtension)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .elephantoPlainGlassButton(radius: 8)
                            .elephantoKeyboardFocusable()
                            .foregroundStyle(ElephantoSecondaryText())
                            .keyboardControlLabel("Remove .\(fileExtension) exclusion")
                            .quickHelp("Remove .\(fileExtension) from backup exclusions.")
                        }
                        .font(ElephantoTypography.supporting)
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .elephantoBalancedGlass(tint: brandPurple, radius: 14)
                        .background(brandPurple.opacity(0.10), in: Capsule())
                    }
                }
                .padding(.leading, 42)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, ElephantoSectionMetrics.inset)
        .padding(.vertical, 10)
    }

    private func addExcludedFileExtension() {
        guard controller.addExcludedFileExtension(excludedFileExtensionDraft) else { return }
        excludedFileExtensionDraft = ""
        playControlSound()
    }

    var appearancePicker: some View {
        let selected = AppAppearance.resolved(appearanceMode)
        return KeyboardMenu(customLabel: true, popoverWidth: 224, choiceSpacing: 4) {
            PreferenceAppearanceChoices(selected: selected, tint: blue) { appearance in
                playControlSound()
                selectAppearance(appearance)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: selected.symbol)
                    .frame(width: 16, height: 16)
                Text(selected.title)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ElephantoSecondaryText())
            }
            .padding(.horizontal, 10)
            .frame(width: AppAppearance.controlWidth,
                   height: ElephantoControlMetrics.standardHeight,
                   alignment: .leading)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .elephantoKeyboardFocusable()
        .elephantoBalancedGlass(radius: 7, surface: .control)
        .consistentControlBorder()
        .frame(width: AppAppearance.controlWidth, alignment: .trailing)
        .keyboardControlLabel("App appearance")
        .quickHelp("Choose the app appearance.")
    }

    var controlSoundPicker: some View {
        let selected = ElephantoControlSound.selected(fromStoredName: controlSoundName)
        return KeyboardMenu(customLabel: true, popoverWidth: 224, choiceSpacing: 4) {
            PreferenceSoundChoices(selected: selected, tint: blue) { sound in
                controlSoundName = sound.rawValue
                playControlSound()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "speaker.wave.2.fill")
                Text(selected.title)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ElephantoSecondaryText())
            }
            .padding(.horizontal, 10)
            .frame(width: ElephantoControlMetrics.namedChoiceWidth,
                   height: ElephantoControlMetrics.standardHeight,
                   alignment: .leading)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .elephantoKeyboardFocusable()
        .elephantoBalancedGlass(radius: 7, surface: .control)
        .consistentControlBorder()
        .disabled(!controlSoundsEnabled)
        .keyboardControlLabel("Interaction sound")
        .accessibilityValue(selected.title)
        .quickHelp("Choose the sound used for Elephanto controls.")
        .onAppear {
            if controlSoundName == ElephantoControlSound.legacyCrispyChipsName {
                controlSoundName = ElephantoControlSound.sugarcane.rawValue
            }
        }
    }

}

/// Uses the same native keyboard registration as the app's other Settings actions.
struct GlobalBackupPauseControl: View {
    let paused: Bool
    let action: () -> Void

    var body: some View {
        KeyboardButton(action: action) {
            Label(paused ? "Resume Elephanto" : "Pause Elephanto",
                  systemImage: paused ? "play.fill" : "pause.fill")
                .frame(width: 136)
        }
        .buttonStyle(ElephantoSecondaryButtonStyle())
        .fixedSize(horizontal: true, vertical: false)
        .elephantoKeyboardFocusable()
        .keyboardControlLabel(paused ? "Resume Elephanto" : "Pause Elephanto")
        .accessibilityValue(paused ? "Elephanto paused" : "Backups enabled")
        .quickHelp(paused
            ? "Allow backup work again. Individually paused or stopped plans stay paused or stopped."
            : "Stop backup work at a safe boundary and block new runs, including after restarting Elephanto.")
    }
}

/// Reads only app-owned history/log metadata. Measurements and trimming run off
/// the UI thread and never enumerate a user's source or backup destinations.
private struct HistoryRetentionPreferences: View {
    let home: URL
    @State private var policy = ElephantoHistoryRetentionPolicy()
    @State private var usage = ElephantoHistoryRetentionPolicy.Usage()
    @State private var isMeasuring = true
    @State private var issue: String?
    @State private var policyIssue: String?
    @State private var revision = 0
    private let dayChoices = [1, 7, 14, 30, 90, 180, 365, 730, 3650]
    private let sizeChoices = [1, 5, 10, 20, 50, 64]

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 14, weight: .medium))
                .foregroundStyle(ElephantoBlueIconInk(tint: .blue))
                .elephantoIconTile(tint: .blue, size: 30).accessibilityHidden(true)
                .background(NativeLayoutMarker("preferences-history-icon"))
            VStack(alignment: .leading, spacing: 5) {
                Text("History and diagnostic logs").font(ElephantoTypography.rowTitle)
                    .background(NativeLayoutMarker("preferences-history-heading"))
                VStack(alignment: .leading, spacing: 5) {
                if isMeasuring {
                    Text("Measuring local history and logs…")
                } else {
                    HStack(spacing: 6) {
                        Text("Stored:")
                        Text(ByteCountFormatter.string(fromByteCount: usage.historyBytes + usage.diagnosticBytes, countStyle: .file))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundStyle(ElephantoReadableTint(.blue))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.blue.opacity(0.10), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.blue.opacity(0.22), lineWidth: 1))
                        Text("· All Elephantos")
                    }
                    .accessibilityElement(children: .combine)
                    .background(NativeLayoutMarker("preferences-history-storage-ready"))
                }
                Text("Applies to history and logs. Backups and archives are kept.")
                if let issue { Text(issue).foregroundStyle(.orange) }
                if policyIssue != nil {
                    Text("Retention settings could not be read. Existing history is unchanged. Retention controls are unavailable until the saved settings can be read.")
                        .foregroundStyle(.orange)
                }
            }
            .font(ElephantoTypography.supporting)
            .foregroundStyle(ElephantoSecondaryText())
            .fixedSize(horizontal: false, vertical: true)
            }
            .background(NativeLayoutMarker("preferences-history-text"))
            Spacer(minLength: 16)
            HStack(spacing: 12) {
                retentionChoice(title: retentionDaysTitle(policy.retentionDays), accessibility: "History and diagnostic logs retention days", choices: dayChoices, selected: policy.retentionDays, choiceTitle: retentionDaysTitle, select: { value in save { $0.retentionDays = value } })
                retentionChoice(title: ByteCountFormatter.string(fromByteCount: Int64(policy.maximumBytes), countStyle: .memory), accessibility: "History and diagnostic logs maximum size per file", choices: sizeChoices, selected: policy.maximumBytes / (1024 * 1024), choiceTitle: { "\($0) MB" }, select: { value in save { $0.maximumBytes = value * 1024 * 1024 } })
            }.disabled(policyIssue != nil)
                .background(NativeLayoutMarker("preferences-history-controls"))
        }
        .quickHelp("One retention period covers Sync History, Activity Timeline and diagnostic logs for all Primary and Secondary Elephantos in this app profile. The size limit applies separately to each file. History includes filenames and stays on this Mac.")
        .padding(.horizontal, ElephantoSectionMetrics.inset)
        .padding(.vertical, 10)
        .task {
            policy = ElephantoHistoryRetentionPolicy.load(home: home)
            policyIssue = ElephantoHistoryRetentionPolicy.loadError(home: home)
            usage = await Task.detached(priority: .utility) { ElephantoHistoryRetentionPolicy.usage(home: home) }.value
            isMeasuring = false
        }
    }

    private func retentionDaysTitle(_ days: Int) -> String {
        "\(days) " + (days == 1 ? "day" : "days")
    }

    private func retentionChoice(title: String, accessibility: String, choices: [Int], selected: Int,
                                 choiceTitle: @escaping (Int) -> String, select: @escaping (Int) -> Void) -> some View {
        KeyboardMenu(popoverWidth: 130, choiceSpacing: 2, fitsContent: true) {
            ForEach(choices, id: \.self) { value in
                KeyboardButton { select(value) } label: {
                    ElephantoPickerChoiceRow(selected: selected == value, accentColor: .blue, minimumHeight: 26) {
                        Text(choiceTitle(value)).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 13))
                }
                .buttonStyle(.plain)
                .keyboardControlLabel(accessibility + ": " + choiceTitle(value))
            }
        } label: { Text(title).frame(width: 92) }
        .menuStyle(.button)
        .elephantoKeyboardFocusable()
        .keyboardControlLabel(accessibility)
        .quickHelp(accessibility.contains("size") ? "Maximum size for each history or diagnostic log file." : "How long to keep Sync History, Activity Timeline and diagnostic logs.")
        .accessibilityValue(title)
        .frame(width: 106)
    }

    private func save(_ change: (inout ElephantoHistoryRetentionPolicy) -> Void) {
            guard policyIssue == nil else { return }
            var updated = policy
            change(&updated)
            do {
                try updated.save(home: home)
                policy = updated
                issue = nil
                revision += 1
                let currentRevision = revision
                Task {
                    let result = await Task.detached(priority: .utility) {
                        do {
                            try ElephantoHistoryRetentionPolicy.enforce(home: home)
                            return (ElephantoHistoryRetentionPolicy.usage(home: home), nil as String?)
                        } catch { return (ElephantoHistoryRetentionPolicy.usage(home: home), "Some existing entries could not be trimmed. Limits remain saved for future writes.") }
                    }.value
                    guard currentRevision == revision else { return }
                    usage = result.0
                    issue = result.1
                    isMeasuring = false
                }
            } catch { issue = "Could not save retention settings. \(error.localizedDescription)" }
    }
}

/// Equal-width compact choices shared by mouse and keyboard popovers.
struct PreferenceAppearanceChoices: View {
    let selected: AppAppearance
    let tint: Color
    let select: (AppAppearance) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(AppAppearance.allCases) { appearance in
                KeyboardButton { select(appearance) } label: {
                    ElephantoPickerChoiceRow(selected: appearance == selected, accentColor: tint, minimumHeight: 32) {
                        HStack(spacing: 8) {
                            Image(systemName: appearance.symbol).foregroundStyle(tint).frame(width: 16)
                            Text(appearance.title).foregroundStyle(ElephantoActionText(tint: tint)).lineLimit(1)
                        }
                    }.frame(width: 200)
                }
                .buttonStyle(.plain)
                .keyboardControlLabel("Use " + appearance.title + " appearance")
                if appearance != AppAppearance.allCases.last { Divider().frame(width: 200) }
            }
        }
    }
}

struct PreferenceSoundChoices: View {
    let selected: ElephantoControlSound
    let tint: Color
    let select: (ElephantoControlSound) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(ElephantoControlSound.allCases) { sound in
                KeyboardButton { select(sound) } label: {
                    ElephantoPickerChoiceRow(selected: sound == selected, accentColor: tint, minimumHeight: 32) {
                        Text(sound.title).foregroundStyle(ElephantoActionText(tint: tint))
                    }.frame(width: 200)
                }
                .buttonStyle(.plain)
                .environment(\.elephantoControlSoundOnActivation, false)
                .keyboardControlLabel("Use " + sound.title + " sound")
                if sound != ElephantoControlSound.allCases.last { Divider().frame(width: 200) }
            }
        }
    }
}


/// A dedicated scan scope, independent of backup exclusions and result filters.
private struct DuplicateFileTypesPreferences: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.elephantoPopupOwner) private var popupOwner
    @AppStorage(DuplicateFileTypeSelection.preferenceKey) private var rawValue = "all"
    @State private var presented = false
    @State private var draft = DuplicateFileTypeSelection.all
    @State private var customExpanded = false
    @State private var customRevealRequest: UInt64 = 0
    @State private var includeMode = true
    @State private var customIncludedDraft = ""
    @State private var customExcludedDraft = ""
    @State private var customIncludeIssue: String?
    @State private var customExcludeIssue: String?
    private var selection: DuplicateFileTypeSelection { .init(rawValue: rawValue) }
    private var allSelected: Bool { draft.selectedTypes.count == DuplicateCheckFileType.allCases.count }
    private var canResetToAll: Bool { draft != .all }
    private var summary: String {
        let selected = selection.selectedTypes.count
        let included = selection.customIncludedExtensions.count
        let excluded = selection.customExcludedExtensions.count
        if selected == DuplicateCheckFileType.allCases.count {
            return excluded == 0 ? "All file types" : "All except \(excluded)"
        }
        if selection.isEmpty { return excluded == 0 ? "Choose file types" : "Choose types · −\(excluded)" }
        let base: String
        if included > 0 {
            base = selected == 0 ? "\(included) custom types" : "\(selected) types + custom"
        } else if selected == 1, let type = selection.selectedTypes.first {
            base = excluded == 0 ? type.title + " only" : type.title
        } else {
            base = "\(selected) file types"
        }
        return excluded == 0 ? base : base + " · −\(excluded)"
    }
    private var ink: Color { accentTheme.foreground(for: scheme) }
    private var line: Color { ElephantoSectionBorder.color(for: scheme) }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.on.doc.fill").font(.system(size: 14, weight: .medium))
                .elephantoIconTile(tint: .cyan, size: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text("Duplicates check file types").font(ElephantoTypography.rowTitle)
                Text("Choose file types for duplicate checks. PDF alone checks only PDFs.")
                    .font(ElephantoTypography.supporting).foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            KeyboardButton {
                NotificationCenter.default.post(name: .elephantoDismissQuickHelp, object: nil)
                draft = selection
                resetCustomEditors()
                customExpanded = !selection.customIncludedExtensions.isEmpty || !selection.customExcludedExtensions.isEmpty
                presented = true
            } label: {
                HStack(spacing: 6) {
                    Text(summary).lineLimit(1).truncationMode(.tail)
                        .frame(width: 112, alignment: .leading)
                    Image(systemName: "chevron.down").font(.system(size: 9))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(ElephantoSecondaryButtonStyle())
            .controlSize(ElephantoControlMetrics.standardControlSize)
            .frame(minWidth: ElephantoControlMetrics.standardWidth)
            .elephantoKeyboardFocusable()
            .keyboardControlLabel("Choose duplicate check file types")
            .accessibilityValue(summary)
            .help(summary)
            .accessibilityIdentifier("preferences-duplicates-file-types")
            .popover(isPresented: $presented, arrowEdge: .bottom) { picker }
        }
        .padding(.horizontal, ElephantoSectionMetrics.inset).padding(.vertical, 10)
        .background(NativeLayoutMarker("preferences-duplicates-file-types-row"))
        .onChange(of: presented) { open in
            // Keep the parent page, trigger and popover anchor fixed while
            // choosing. Done, Escape and outside click each commit once.
            guard !open, rawValue != draft.rawValue else { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { rawValue = draft.rawValue }
        }
    }

    private var picker: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text("Duplicates check file types").font(.system(size: 13, weight: .bold))
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                ElephantoInfoHelp(text: "Applies to new checks and rescans of eligible regular files. App and document packages stay excluded. Backup exclusions are set separately. Custom includes add file types; custom exclusions override selected categories and includes. Enter one extension, such as pdf or tar.gz. Changes apply when this panel closes.", label: "About duplicate check file types")
                Spacer(minLength: 4)
                Text("\(draft.selectedTypes.count)/\(DuplicateCheckFileType.allCases.count) categories")
                    .font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(ink).padding(.horizontal, 7).padding(.vertical, 4)
                    .background(accentTheme.subtleSurface(for: scheme), in: Capsule())
                    .accessibilityIdentifier("preferences-duplicates-selected-count")
            }.padding(.horizontal, 14).frame(height: 42)
            divider
            HStack(spacing: 12) {
                KeyboardButton {
                    draft = draft.settingAllCategories(included: !allSelected)
                } label: {
                    HStack(spacing: 9) {
                        checkmark(selected: allSelected, mixed: !allSelected && !draft.selectedTypes.isEmpty)
                        Text("All file types").font(.system(size: 12, weight: .semibold))
                    }.contentShape(Rectangle())
                }.elephantoPlainGlassButton().elephantoKeyboardFocusable()
                    .keyboardControlLabel("Include all file types in duplicate checks")
                    .accessibilityValue(allSelected ? "Selected" : draft.selectedTypes.isEmpty ? "Not selected" : "Partially selected")
                    .accessibilityAddTraits(allSelected ? .isSelected : [])
                    .quickHelp("Select or clear the file-type categories while keeping custom include and exclude rules.")
                Spacer(minLength: 8)
                KeyboardButton("Reset to All") { draft = .all; resetCustomEditors() }
                    .elephantoPlainGlassButton().elephantoKeyboardFocusable()
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(ink)
                    .disabled(!canResetToAll).opacity(canResetToAll ? 1 : 0.42)
                    .keyboardControlLabel("Reset duplicate checks to all file types")
                    .quickHelp("Select every category and remove all custom include and exclude rules.")
                KeyboardButton("Clear") { clearSelectedFileTypes() }
                    .elephantoPlainGlassButton().elephantoKeyboardFocusable()
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(ElephantoSecondaryText())
                    .keyboardControlLabel("Clear duplicate check file types")
                    .quickHelp("Clear categories and custom includes. Custom exclusions are kept.")
            }.padding(.horizontal, 14).frame(height: 40)
            divider
            // Exactly one scroller: the header, All controls and footer stay put.
            ScrollViewReader { scrollProxy in
                ElephantoVerticalScrollView {
                    VStack(spacing: 0) {
                        ForEach(DuplicateCheckFileType.allCases) { type in
                            typeRow(type)
                            if type != DuplicateCheckFileType.allCases.last { divider }
                        }
                        divider
                        customFileTypes
                    }
                }.frame(height: 220)
                    .accessibilityIdentifier("preferences-duplicates-file-types-scroll")
                    .background(NativeLayoutMarker("preferences-duplicates-file-types-viewport").allowsHitTesting(false))
                    .onChange(of: customRevealRequest) { request in
                        guard customExpanded else { return }
                        // Only an explicit disclosure expansion queues one
                        // reveal after the expanded anchors join the layout.
                        DispatchQueue.main.async {
                            guard customExpanded, customRevealRequest == request else { return }
                            var transaction = Transaction(animation: nil)
                            transaction.disablesAnimations = true
                            withTransaction(transaction) {
                                scrollProxy.scrollTo("preferences-duplicates-custom-editor-end", anchor: .bottom)
                            }
                        }
                    }
            }
            divider
            HStack(spacing: 10) {
                Text("Choose at least one file type.").font(.system(size: 11))
                    .foregroundStyle(.orange).opacity(draft.isEmpty ? 1 : 0)
                    .accessibilityHidden(!draft.isEmpty)
                    .accessibilityIdentifier("preferences-duplicates-file-types-empty")
                Spacer(minLength: 8)
                KeyboardButton("Done") { presented = false }
                    .buttonStyle(ElephantoUtilityButtonStyle(textSize: 11.5))
                    .elephantoKeyboardFocusable().keyboardControlLabel("Done choosing duplicate check file types")
            }.frame(height: 26).padding(.horizontal, 14).padding(.vertical, 10)
        }
        .frame(width: 360)
        .elephantoBalancedGlass(radius: 14, surface: .panel)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .background(DuplicateFileTypesPopupOwnerMarker(owner: popupOwner).frame(width: 0, height: 0))
        .environment(\.elephantoKeyboardRegion, "content")
        .environment(\.elephantoKeyboardLabel, nil)
        .environment(\.elephantoKeyboardMenuDismiss, nil)
        .background(KeyboardNavigationIntentMonitor(
            onTab: { _, _, _ in }, tabFocusOrigin: { (false, false) },
            onEscape: { presented = false }, shouldReleaseKeyboardFocus: { true },
            activateSidebarOnReturn: { false }, shouldActivateOnReturn: { true },
            handlesChoicePopover: true))
        .accessibilityIdentifier("preferences-duplicates-file-types-picker")
    }

    private var customFileTypes: some View {
        VStack(alignment: .leading, spacing: 0) {
            KeyboardButton {
                customExpanded.toggle()
                customRevealRequest &+= 1
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: customExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold)).frame(width: 10)
                    Text("Custom file types").font(ElephantoTypography.rowTitle)
                    Spacer(minLength: 4)
                }.padding(.horizontal, 14).frame(height: 38).contentShape(Rectangle())
                .elephantoBalancedGlass(surface: .band)
            }.buttonStyle(.plain).elephantoKeyboardFocusable()
                .keyboardControlLabel("Custom duplicate file types")
                .accessibilityValue(customExpanded ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("preferences-duplicates-custom-disclosure")
            if customExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    DuplicateFileTypesModeControl(includeMode: $includeMode,
                        includedCount: draft.customIncludedExtensions.count,
                        excludedCount: draft.customExcludedExtensions.count).elephantoNativeControlGlass()
                    .frame(maxWidth: .infinity)
                    .keyboardControlLabel("Custom duplicate extension rule")
                    .accessibilityIdentifier("preferences-duplicates-custom-mode")
                    customExtensionSection(including: includeMode,
                        text: includeMode ? $customIncludedDraft : $customExcludedDraft,
                        issue: includeMode ? $customIncludeIssue : $customExcludeIssue)
                }.padding(.horizontal, 14).padding(.bottom, 12)
                    .background(NativeLayoutMarker("preferences-duplicates-custom-editor").allowsHitTesting(false))
                    .id("preferences-duplicates-custom-editor")
                Color.clear.frame(height: 1).id("preferences-duplicates-custom-editor-end")
            }
        }
    }

    private func customExtensionSection(including: Bool, text: Binding<String>, issue: Binding<String?>) -> some View {
        let values = (including ? draft.customIncludedExtensions : draft.customExcludedExtensions).sorted()
        let category = including ? "include" : "exclude"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TextField("pdf or tar.gz", text: text)
                    .literalTextInput().textFieldStyle(.plain)
                    .padding(.leading, 8).frame(minWidth: 0, maxWidth: .infinity)
                    .controlSize(ElephantoControlMetrics.standardControlSize)
                    .keyboardControlLabel(including ? "Custom included duplicate extension" : "Custom excluded duplicate extension")
                    .accessibilityIdentifier("preferences-duplicates-custom-" + category + "-field")
                    .onSubmit { addCustomExtension(including: including, text: text, issue: issue) }
                    .onChange(of: text.wrappedValue) { _ in issue.wrappedValue = nil }
                KeyboardButton("Add", systemImage: "plus") {
                    addCustomExtension(including: including, text: text, issue: issue)
                }.buttonStyle(ElephantoSecondaryButtonStyle())
                    .controlSize(ElephantoControlMetrics.standardControlSize).elephantoKeyboardFocusable()
                    .keyboardControlLabel(including ? "Add custom included duplicate extension" : "Add custom excluded duplicate extension")
                    .disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(3)
            .elephantoBalancedGlass(radius: 8)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(line).allowsHitTesting(false))
            .background(NativeLayoutMarker("preferences-duplicates-custom-entry-row").allowsHitTesting(false))
            if let message = issue.wrappedValue {
                Text(message).font(ElephantoTypography.supporting).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("preferences-duplicates-custom-" + category + "-error")
            }
            if !values.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 74, maximum: 140), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(values, id: \.self) { value in
                        HStack(spacing: 5) {
                            Text("." + value).lineLimit(1).truncationMode(.middle)
                                .help("." + value)
                            Spacer(minLength: 0)
                            KeyboardButton {
                                removeCustomExtension(value, including: including, issue: issue)
                            } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).elephantoKeyboardFocusable()
                                .foregroundStyle(ElephantoSecondaryText())
                                .keyboardControlLabel("Remove " + (including ? "included" : "excluded") + " ." + value + " duplicate extension")
                        }.font(ElephantoTypography.supporting)
                            .padding(.horizontal, 8).frame(height: 26)
                            .elephantoBalancedGlass(tint: accentTheme.fill(for: scheme), radius: 13)
                            .background(accentTheme.subtleSurface(for: scheme), in: Capsule())
                            .accessibilityIdentifier("preferences-duplicates-custom-" + category + "-" + value)
                    }
                }
            }
        }
    }

    private func addCustomExtension(including: Bool, text: Binding<String>, issue: Binding<String?>) {
        do {
            draft = try draft.settingCustomExtension(text.wrappedValue, in: including ? .include : .exclude, included: true)
            text.wrappedValue = ""
            issue.wrappedValue = nil
        } catch {
            issue.wrappedValue = error.localizedDescription
        }
    }

    private func removeCustomExtension(_ value: String, including: Bool, issue: Binding<String?>) {
        do {
            draft = try draft.settingCustomExtension(value, in: including ? .include : .exclude, included: false)
            issue.wrappedValue = nil
        } catch {
            issue.wrappedValue = error.localizedDescription
        }
    }

    private func clearSelectedFileTypes() {
        draft = draft.clearingIncludedFileTypes()
        resetCustomEditors()
    }

    private func resetCustomEditors() {
        customIncludedDraft = ""; customExcludedDraft = ""
        customIncludeIssue = nil; customExcludeIssue = nil
    }

    private var divider: some View { line.frame(height: 1).accessibilityHidden(true) }

    private func checkmark(selected: Bool, mixed: Bool = false) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4)
                .fill(selected || mixed ? accentTheme.fill(for: scheme) : Color.clear)
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(selected || mixed ? Color.clear : line, lineWidth: 1)
            if selected || mixed {
                Image(systemName: mixed ? "minus" : "checkmark").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(accentTheme.onFill(for: scheme))
            }
        }.frame(width: 18, height: 18).accessibilityHidden(true)
    }

    private func typeRow(_ type: DuplicateCheckFileType) -> some View {
        let selected = draft.contains(type)
        return KeyboardButton { draft = draft.setting(type, included: !selected) } label: {
            HStack(spacing: 10) {
                checkmark(selected: selected)
                Image(systemName: type.systemImage).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ElephantoSecondaryText())
                    .frame(width: 28, height: 28)
                    .elephantoBalancedGlass(tint: .indigo, radius: 9, surface: .icon)
                    .background(Color.indigo.opacity(scheme == .dark ? 0.18 : 0.09), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(type.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.primary)
                    Text(type.detail).font(.system(size: 11)).foregroundStyle(ElephantoSecondaryText())
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14).frame(height: 48)
            .elephantoBalancedGlass(tint: accentTheme.fill(for: scheme), surface: .badge)
            .background(selected ? accentTheme.subtleSurface(for: scheme).opacity(0.25) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).elephantoKeyboardFocusable()
        .keyboardControlLabel("Include " + type.title + " in duplicate checks")
        .accessibilityValue(selected ? "Selected" : "Not selected")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("preferences-duplicate-type-" + type.rawValue)
    }
}

/// The native control accepts the proposed width rather than retaining its
/// label-fitting intrinsic width. Dynamic segments split that width equally.
private struct DuplicateFileTypesModeControl: NSViewRepresentable {
    @Binding var includeMode: Bool
    let includedCount: Int
    let excludedCount: Int
    @Environment(\.isEnabled) private var enabled

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: ["", ""], trackingMode: .selectOne,
            target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        control.controlSize = .regular
        control.segmentDistribution = .fillEqually
        control.identifier = NSUserInterfaceItemIdentifier("preferences-duplicates-custom-mode")
        control.setAccessibilityLabel("Custom duplicate extension rule")
        return control
    }
    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        control.setLabel("Include (\(includedCount))", forSegment: 0)
        control.setLabel("Exclude (\(excludedCount))", forSegment: 1)
        control.selectedSegment = includeMode ? 0 : 1
        control.isEnabled = enabled
        control.selectedSegmentBezelColor = NSColor(context.environment.elephantoAccentTheme.fill(for: context.environment.colorScheme))
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        CGSize(width: max(0, proposal.width ?? nsView.intrinsicContentSize.width),
            height: nsView.intrinsicContentSize.height)
    }
    final class Coordinator: NSObject {
        var parent: DuplicateFileTypesModeControl
        init(_ parent: DuplicateFileTypesModeControl) { self.parent = parent }
        @objc func changed(_ control: NSSegmentedControl) {
            guard control.isEnabled, (0..<2).contains(control.selectedSegment) else { return }
            parent.includeMode = control.selectedSegment == 0
        }
    }
}

/// The shared marker is file-private in PanelStyle. Reuse its ownership registry
/// without changing shared menu presentation or introducing another scroller.
private struct DuplicateFileTypesPopupOwnerMarker: NSViewRepresentable {
    let owner: UUID?
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) { view.owner = owner; view.registerWindow() }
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
