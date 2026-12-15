import SwiftUI
import AppKit
import Foundation

// Reusable hour/minute and AM/PM controls.

/// Native popup tracking has its own opening action, separate from choosing a
/// value. AppKit can route performClick through mouseDown; coalesce that opening.
private final class SoundPopUpButton: NSPopUpButton {
    var soundOnActivation = true
    private var openingDepth = 0
    private func beginOpening() {
        if openingDepth == 0 && soundOnActivation { ElephantoSoundPlayer.playSelected() }
        openingDepth += 1
    }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        beginOpening(); defer { openingDepth -= 1 }
        super.mouseDown(with: event)
    }
    override func performClick(_ sender: Any?) {
        guard isEnabled else { return }
        beginOpening(); defer { openingDepth -= 1 }
        super.performClick(sender)
    }
}

/// Explicit hour/minute controls keep AM/PM predictable regardless of macOS regional settings.
struct BackupTimePicker: View {
    @Binding var selection: Date
    var controlWidth: CGFloat? = nil
    var contentInset: CGFloat = 4
    var compactUnits: Bool = false
    var backgroundColor: Color? = nil
    @AppStorage("hourFormat") private var hourFormat = "24"
    @Environment(\.colorScheme) private var colorScheme
    private var hour: Int { Calendar.current.component(.hour, from: selection) }
    private var minute: Int { Calendar.current.component(.minute, from: selection) }

    var body: some View {
        HStack(spacing: 2) {
            timeUnitMenu(
                title: "Hour",
                value: hourFormat == "12" ? (hour % 12 == 0 ? 12 : hour % 12) : hour,
                values: hourFormat == "12" ? Array(1...12) : Array(0...23),
                width: compactUnits && hourFormat == "12" ? 44 : 52,
                label: { String(format: "%02d", $0) }
            ) { selectedHour in
                update(
                    hour: hourFormat == "12" ? selectedHour % 12 + (hour >= 12 ? 12 : 0) : selectedHour,
                    minute: minute
                )
            }
            Text(":")
                .foregroundStyle(ElephantoSecondaryText())
            timeUnitMenu(
                title: "Minute",
                value: minute,
                values: Array(0..<60),
                width: compactUnits && hourFormat == "12" ? 44 : 52,
                label: { String(format: "%02d", $0) }
            ) { selectedMinute in
                update(hour: hour, minute: selectedMinute)
            }
            if hourFormat == "12" {
                timeUnitMenu(
                    title: "AM or PM",
                    value: hour >= 12,
                    values: [false, true],
                    width: compactUnits ? 44 : 58,
                    label: { $0 ? "PM" : "AM" }
                ) { isPM in
                    update(hour: hour % 12 + (isPM ? 12 : 0), minute: minute)
                }
            }
        }
        .padding(.horizontal, contentInset)
        .frame(width: controlWidth, height: 30)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(backgroundColor ?? (colorScheme == .dark
                    ? Color.white.opacity(0.14)
                    : Color.black.opacity(0.085)))
                .accessibilityHidden(true)
        }
    }

    private func timeUnitMenu<Value: Hashable>(
        title: String,
        value: Value,
        values: [Value],
        width: CGFloat,
        label: @escaping (Value) -> String = { String(describing: $0) },
        onSelect: @escaping (Value) -> Void
    ) -> some View {
        NativeTimeUnitPicker(title: title, labels: values.map(label),
                             selectedIndex: values.firstIndex(of: value) ?? 0) { index in
            guard values.indices.contains(index) else { return }
            onSelect(values[index])
        }
        .frame(width: width, height: 26)
        .keyboardControlLabel(title)
        .quickHelp("Choose \(title.lowercased()).")
    }

    private func update(hour: Int, minute: Int) {
        if let value = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: selection) {
            selection = value
        }
    }
}

/// Blue retains the native popup. Lime uses the shared app-owned choice surface,
/// whose selection paint does not depend on the Mac's global accent setting.
private struct NativeTimeUnitPicker: View {
    let title: String
    let labels: [String]
    let selectedIndex: Int
    let onSelect: (Int) -> Void
    @Environment(\.elephantoAccentTheme) private var accentTheme

    var body: some View {
        if accentTheme == .blue {
            AppKitTimeUnitPicker(title: title, labels: labels, selectedIndex: selectedIndex, onSelect: onSelect).elephantoNativeControlGlass()
        } else {
            KeyboardValuePicker(title, selection: Binding(get: { selectedIndex }, set: onSelect),
                values: Array(labels.indices), labels: labels, isBordered: false)
                .accessibilityIdentifier("archive-time-" + title)
        }
    }
}

struct KeyboardValuePicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let values: [Value]
    let labels: [String]
    let isBordered: Bool
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, selection: Binding<Value>, values: [Value], labels: [String], isBordered: Bool = true) {
        self.title = title; _selection = selection; self.values = values; self.labels = labels
        self.isBordered = isBordered
    }

    private var selectedChoiceLabel: String? {
        guard let index = values.firstIndex(of: selection), labels.indices.contains(index) else { return nil }
        return title + ": " + labels[index]
    }

    var body: some View {
        if accentTheme == .blue {
            NativeKeyboardValuePicker(title, selection: $selection, values: values, labels: labels, isBordered: isBordered).elephantoNativeControlGlass()
        } else {
            KeyboardMenu(customLabel: true, popoverWidth: 220, choiceSpacing: 2, fitsContent: true,
                initialChoiceLabel: selectedChoiceLabel) {
                ForEach(Array(values.indices), id: \.self) { index in
                    if labels.indices.contains(index) {
                        KeyboardButton {
                            guard enabled, selection != values[index] else { return }
                            selection = values[index]
                        } label: {
                            ElephantoPickerChoiceRow(selected: selection == values[index], minimumHeight: 30) {
                                Text(labels[index]).foregroundStyle(accentTheme.foreground(for: scheme))
                                    .font(.system(size: 13)).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain).elephantoKeyboardFocusable()
                        .keyboardControlLabel(title + ": " + labels[index])
                        .accessibilityValue(selection == values[index] ? "Selected" : "Not selected")
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(values.firstIndex(of: selection).flatMap { labels.indices.contains($0) ? labels[$0] : nil } ?? "")
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 13))
                .foregroundStyle(enabled ? accentTheme.foreground(for: scheme) : .secondary)
                .padding(.horizontal, isBordered ? 8 : 2).frame(minHeight: 26)
                .elephantoBalancedGlass(tint: accentTheme.fill(for: scheme), radius: 6, surface: .control)
                .background(isBordered ? accentTheme.subtleSurface(for: scheme) : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isBordered ? accentTheme.border(for: scheme).opacity(0.4) : .clear))
            }
            .keyboardControlLabel(title).accessibilityIdentifier(title)
        }
    }
}

/// Native popup buttons expose one keyboard target per time unit, including
/// the popup action and arrow-key menu selection, on every supported macOS.
private struct AppKitTimeUnitPicker: NSViewRepresentable {
    let title: String
    let labels: [String]
    let selectedIndex: Int
    let onSelect: (Int) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.elephantoControlSoundOnActivation) private var soundOnActivation

    func makeCoordinator() -> Coordinator { Coordinator(onSelect) }
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = SoundPopUpButton(frame: .zero, pullsDown: false)
        button.isBordered = false
        button.target = context.coordinator
        button.action = #selector(Coordinator.changed(_:))
        return button
    }
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.onSelect = onSelect
        context.coordinator.soundOnActivation = soundOnActivation
        (button as? SoundPopUpButton)?.soundOnActivation = soundOnActivation
        if button.itemTitles != labels {
            button.removeAllItems()
            button.addItems(withTitles: labels)
        }
        button.selectItem(at: selectedIndex)
        button.isEnabled = isEnabled
        button.setAccessibilityLabel(title)
        button.setAccessibilityIdentifier("archive-time-" + title)
    }
    @MainActor final class Coordinator: NSObject {
        var onSelect: (Int) -> Void
        var soundOnActivation = true
        init(_ onSelect: @escaping (Int) -> Void) { self.onSelect = onSelect }
        @objc func changed(_ sender: NSPopUpButton) {
            guard sender.isEnabled else { return }
            ElephantoSoundPlayer.performControlActivation(automaticSound: soundOnActivation, afterAction: true) {
                onSelect(sender.indexOfSelectedItem)
            }
        }
    }
}

/// Native popup menus provide complete Tab and arrow-key behavior independently
/// of the system setting for SwiftUI's menu-style Picker.
private struct NativeKeyboardValuePicker<Value: Hashable>: NSViewRepresentable {
    let title: String
    @Binding var selection: Value
    let values: [Value]
    let labels: [String]
    let isBordered: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.elephantoControlSoundOnActivation) private var soundOnActivation
    init(_ title: String, selection: Binding<Value>, values: [Value], labels: [String], isBordered: Bool = true) {
        self.title = title; _selection = selection; self.values = values; self.labels = labels
        self.isBordered = isBordered
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = SoundPopUpButton(frame: .zero, pullsDown: false)
        button.isBordered = isBordered
        button.target = context.coordinator
        button.action = #selector(Coordinator.changed(_:))
        return button
    }
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        (button as? SoundPopUpButton)?.soundOnActivation = soundOnActivation
        if button.itemTitles != labels { button.removeAllItems(); button.addItems(withTitles: labels) }
        button.selectItem(at: values.firstIndex(of: selection) ?? -1)
        button.isEnabled = enabled
        button.isBordered = isBordered
        button.setAccessibilityLabel(title)
        button.identifier = NSUserInterfaceItemIdentifier(title)
    }
    @MainActor final class Coordinator: NSObject {
        var parent: NativeKeyboardValuePicker
        init(_ parent: NativeKeyboardValuePicker) { self.parent = parent }
        @objc func changed(_ sender: NSPopUpButton) {
            guard sender.isEnabled, parent.values.indices.contains(sender.indexOfSelectedItem) else { return }
            let value = parent.values[sender.indexOfSelectedItem]
            guard parent.selection != value else { return }
            ElephantoSoundPlayer.performControlActivation(automaticSound: parent.soundOnActivation, afterAction: true) {
                parent.selection = value
            }
        }
    }
}
