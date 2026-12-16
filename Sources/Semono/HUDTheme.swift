import Foundation

/// The HUD uses separate text and metric palettes for each background.
enum HUDTheme: String, CaseIterable, Identifiable, Sendable {
    case dark
    case light

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .dark: "Dark"
        case .light: "Light"
        }
    }
}
