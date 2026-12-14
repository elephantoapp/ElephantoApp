import SwiftUI
import AppKit
import Foundation

// Sidebar destinations, labels, symbols, and colors.

// MARK: - Active Reminders-style interface

/// Sidebar destinations presented by the shipping RemindersContentView.
enum RemindersSidebarItem: String, CaseIterable, Identifiable {
    case dashboard
    case storageCache
    case elephantoPlan
    case schedule
    case history
    case restore
    case preferences
    case help

    // Keep the old raw destination as a compatibility alias; it is never a page
    // or sidebar entry. Saved links are canonicalized to History.
    static let allCases: [Self] = [.dashboard, .elephantoPlan, .storageCache, .history, .restore, .preferences, .help]
    var canonicalPage: Self {
        switch self { case .schedule: .history; default: self }
    }
    var canonicalNavigationPage: Self { canonicalPage }
    var id: String { rawValue }
    var isDashboard: Bool { self == .dashboard }
    var requiresSavedPlanRegistry: Bool {
        switch canonicalPage {
        case .storageCache, .preferences, .help: false
        default: true
        }
    }

    var title: String {
        switch self {
        case .dashboard: return "Dashboard"
        case .storageCache: return "Explorer"
        case .elephantoPlan: return "Elephanto Plan"
        case .schedule: return "Schedule"
        case .history: return "History"
        case .restore: return "Restore"
        case .help: return "Help and Support"
        case .preferences: return "Preferences"
        }
    }

    var systemImage: String {
        switch self {
        case .dashboard: return "square.grid.2x2"
        case .storageCache: return "chart.pie"
        case .elephantoPlan: return "externaldrive"
        case .schedule: return "clock"
        case .history: return "clock.arrow.circlepath"
        case .restore: return "arrow.uturn.backward"
        case .help: return "questionmark.circle"
        case .preferences: return "gearshape.fill"
        }
    }

    var color: Color {
        switch self {
        case .dashboard: return Color(red: 0.30, green: 0.32, blue: 0.82)
        case .storageCache: return .cyan
        case .elephantoPlan: return Color(red: 0.12, green: 0.43, blue: 0.91)
        case .schedule: return Color(red: 0.78, green: 0.47, blue: 0.05)
        case .history: return Color(red: 0.78, green: 0.22, blue: 0.43)
        case .restore: return Color(red: 0.15, green: 0.44, blue: 0.88)
        case .help: return .blue
        case .preferences: return Color(red: 0.55, green: 0.30, blue: 0.76)
        }
    }
}

/// Persist only the movable page icons. Help stays in the fixed footer.
enum SidebarNavigationOrder {
    static let preferenceKey = "sidebarNavigationOrder"
    static let defaultItems = RemindersSidebarItem.allCases.filter { $0 != .help }

    static func items(saved: String) -> [RemindersSidebarItem] {
        var result: [RemindersSidebarItem] = []
        for raw in saved.split(separator: ",") {
            guard let item = RemindersSidebarItem(rawValue: String(raw)),
                  defaultItems.contains(item), !result.contains(item) else { continue }
            result.append(item)
        }
        result.append(contentsOf: defaultItems.filter { !result.contains($0) })
        return result
    }

    static func moving(_ item: RemindersSidebarItem, to destination: RemindersSidebarItem,
                       in items: [RemindersSidebarItem]) -> [RemindersSidebarItem] {
        guard item != destination, items.contains(item),
              let index = items.firstIndex(of: destination) else { return items }
        var result = items.filter { $0 != item }
        result.insert(item, at: index)
        return result
    }

    static func saved(_ items: [RemindersSidebarItem]) -> String {
        items.map(\.rawValue).joined(separator: ",")
    }
}
