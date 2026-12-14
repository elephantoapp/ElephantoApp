import SwiftUI
import AppKit
import Foundation

// Persisted appearance choices used by the window and Preferences.

// MARK: - Appearance selection

/// User-facing color-scheme preference persisted through AppStorage.
enum AppAppearance: String, CaseIterable, Identifiable {
    static let defaultAppearance: Self = .dark

    static func resolved(_ savedValue: String?) -> Self {
        savedValue.flatMap(Self.init(rawValue:)) ?? defaultAppearance
    }

    static let controlWidth: CGFloat = ElephantoControlMetrics.namedChoiceWidth

    case automatic
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var symbol: String {
        switch self {
        case .automatic: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        }
    }

}
