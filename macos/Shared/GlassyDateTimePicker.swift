import SwiftUI
import AppKit
import Foundation

// Calendar popover, date limits, and double-click confirmation.

/// Compact glass-styled date/time field with a spacious native calendar popover.
struct GlassyDateTimePicker: View {
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.colorScheme) private var accentScheme
    @Binding var selection: Date
    @AppStorage("hourFormat") private var hourFormat = "24"
    let title: String
    var minimumDate: Date?
    var maximumDate: Date?
    let controlWidth: CGFloat
    @State private var isPresented = false
    @State private var displayedMonth = Date()

    var body: some View {
        KeyboardButton {
            ElephantoSoundPlayer.playSelected()
            displayedMonth = selection
            isPresented.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "calendar")
                    .foregroundStyle(.blue)
                Text(BackupTimeDisplay.dateTime(selection, format: hourFormat))
                    .lineLimit(1)
                    .monospacedDigit()
                    .layoutPriority(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(ElephantoSecondaryText())
            }
            .padding(.horizontal, 11)
            .frame(width: controlWidth, height: 28)
            .elephantoBalancedGlass(radius: 9, surface: .control)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .consistentControlBorder(cornerRadius: 9)
        }
        .buttonStyle(.plain)
        .elephantoKeyboardFocusable()
        .keyboardControlLabel(title)
        .quickHelp("Choose \(title.lowercased()).")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.headline)
                calendarPicker
                ElephantoSectionDivider()
                HStack {
                    Label("Time", systemImage: "clock")
                    Spacer()
                    timePicker
                        .fixedSize()
                        .simultaneousGesture(TapGesture(count: 2).onEnded {
                            confirmSelection()
                        })
                }
            }
            .padding(16)
            .frame(width: 310)
            .elephantoBalancedGlass(radius: 12, surface: .badge)
            .keyboardNavigationScope { isPresented = false }
        }
    }

    private var calendarPicker: some View {
        let calendar = Calendar.current
        let month = calendar.dateInterval(of: .month, for: displayedMonth)!.start
        let offset = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        let count = calendar.range(of: .day, in: .month, for: month)!.count
        return VStack(spacing: 8) {
            HStack {
                Text(month.formatted(.dateTime.month(.wide).year())).font(.headline)
                    .onTapGesture(count: 2) {
                        // Keep the day where possible when confirming a browsed month/year.
                        let day = min(calendar.component(.day, from: selection), count)
                        let date = calendar.date(byAdding: .day, value: day - 1, to: month)!
                        guard dayIsAllowed(date) else { return }
                        ElephantoSoundPlayer.performControlActivation {
                            selectDay(date)
                            confirmSelection()
                        }
                    }
                Spacer()
                KeyboardButton { moveMonth(-1) } label: { Image(systemName: "chevron.left") }
                    .elephantoBalancedGlass(radius: 5)
                    .elephantoKeyboardFocusable()
                    .keyboardControlLabel("Previous month")
                    .quickHelp("Previous month")
                KeyboardButton {
                    ElephantoSoundPlayer.playSelected()
                    displayedMonth = selection
                } label: { Image(systemName: "calendar") }
                    .elephantoBalancedGlass(radius: 5)
                    .elephantoKeyboardFocusable()
                    .quickHelp("Show selected date")
                KeyboardButton { moveMonth(1) } label: { Image(systemName: "chevron.right") }
                    .elephantoBalancedGlass(radius: 5)
                    .elephantoKeyboardFocusable()
                    .keyboardControlLabel("Next month")
                    .quickHelp("Next month")
            }
            .buttonStyle(.borderless)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 4) {
                ForEach(0..<7, id: \.self) { index in
                    Text(calendar.shortStandaloneWeekdaySymbols[(index + calendar.firstWeekday - 1) % 7])
                        .font(.caption).foregroundStyle(ElephantoSecondaryText())
                }
                ForEach(0..<42, id: \.self) { cell in
                    let day = cell - offset + 1
                    if day > 0 && day <= count {
                        let date = calendar.date(byAdding: .day, value: day - 1, to: month)!
                        let selected = calendar.isDate(date, inSameDayAs: selection)
                        let allowed = dayIsAllowed(date)
                        KeyboardButton { selectDay(date) } label: {
                            Text("\(day)")
                                .font(.callout.weight(selected ? .semibold : .regular))
                                .frame(maxWidth: .infinity, minHeight: 28)
                                .foregroundStyle(!allowed ? Color.secondary.opacity(0.45) : (selected ? accentTheme.onFill(for: accentScheme) : Color.primary))
                                .elephantoBalancedGlass(tint: accentTheme.fill(for: accentScheme), radius: 7, surface: .badge)
                                .background(selected && allowed ? accentTheme.fill(for: accentScheme) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .elephantoKeyboardFocusable()
                        .disabled(!allowed)
                        .simultaneousGesture(TapGesture(count: 2).onEnded {
                            guard dayIsAllowed(date) else { return }
                            selectDay(date)
                            confirmSelection()
                        })
                        .keyboardControlLabel(date.formatted(date: .complete, time: .omitted))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    } else {
                        Color.clear.frame(height: 28)
                    }
                }
            }
        }
    }

    private func moveMonth(_ direction: Int) {
        ElephantoSoundPlayer.playSelected()
        if let month = Calendar.current.date(byAdding: .month, value: direction, to: displayedMonth) {
            displayedMonth = month
        }
    }

    /// Commit an active native time editor before returning to the compact date field.
    private func confirmSelection() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        DispatchQueue.main.async {
            isPresented = false
        }
    }

    private func dayIsAllowed(_ date: Date) -> Bool {
        let calendar = Calendar.current
        // Compare local calendar days so today remains selectable regardless of the current time.
        return date >= calendar.startOfDay(for: Date())
            && (minimumDate.map { date >= calendar.startOfDay(for: $0) } ?? true)
            && (maximumDate.map { date <= calendar.startOfDay(for: $0) } ?? true)
    }

    /// Preserve the selected time when choosing a day, then enforce optional date limits.
    private func selectDay(_ date: Date) {
        // Apply the same boundary to every selection route, including month/year double-clicks.
        guard dayIsAllowed(date) else { return }
        let calendar = Calendar.current
        let time = calendar.dateComponents([.hour, .minute], from: selection)
        var value = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: date) ?? date
        if let minimumDate { value = max(value, minimumDate) }
        if let maximumDate { value = min(value, maximumDate) }
        selection = value
    }

    private var timePicker: some View {
        BackupTimePicker(selection: Binding(get: { selection }, set: { date in
            var value = date
            if let minimumDate { value = max(value, minimumDate) }
            if let maximumDate { value = min(value, maximumDate) }
            selection = value
        }))
    }
}
