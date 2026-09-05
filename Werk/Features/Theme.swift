import SwiftUI

import Observation

enum AppTheme: String, CaseIterable, Identifiable {
    case classic, slate, spice
    var id: String { rawValue }
    var name: String {
        switch self {
        case .classic: "Classic"
        case .slate: "Slate"
        case .spice: "Spice"
        }
    }
    var colorScheme: ColorScheme { self == .classic ? .dark : .light }
    var accent: Color {
        switch self {
        case .classic: Color(red: 0.44, green: 0.86, blue: 0.51)
        case .slate: Color(red: 0.19, green: 0.35, blue: 0.51)
        case .spice: Color(red: 0.76, green: 0.22, blue: 0.10)
        }
    }
    var background: Color {
        switch self {
        case .classic: Color(red: 0.035, green: 0.045, blue: 0.05)
        case .slate: Color(red: 0.97, green: 0.965, blue: 0.95)
        case .spice: Color(red: 0.99, green: 0.975, blue: 0.97)
        }
    }
    var text: Color {
        switch self {
        case .classic: .white
        case .slate: Color(red: 0.16, green: 0.18, blue: 0.20)
        case .spice: Color(red: 0.29, green: 0.10, blue: 0.17)
        }
    }
    var secondaryText: Color {
        switch self {
        case .classic: .white.opacity(0.55)
        case .slate: Color(red: 0.43, green: 0.45, blue: 0.46)
        case .spice: Color(red: 0.46, green: 0.37, blue: 0.39)
        }
    }
}

/// Observation updates colour consumers in place, preserving workout and navigation state.
@MainActor @Observable
final class ThemePreferences {
    static let shared = ThemePreferences()
    static let storageKey = "appearance.theme"
    @ObservationIgnored private let defaults: UserDefaults
    var selection: AppTheme {
        didSet { defaults.set(selection.rawValue, forKey: Self.storageKey) }
    }
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        selection = AppTheme(rawValue: defaults.string(forKey: Self.storageKey) ?? "") ?? .classic
    }
}

/// Central design tokens, read from the persisted selection by SwiftUI's observation tracking.
@MainActor
enum Theme {
    static var selected: AppTheme { ThemePreferences.shared.selection }
    static var colorScheme: ColorScheme { selected.colorScheme }
    static var accent: Color { selected.accent }
    static var record: Color { selected == .classic ? .cyan : Color(red: 0.55, green: 0.36, blue: 0.16) }
    static var background: Color { selected.background }
    static var card: Color { selected == .classic ? Color(red: 0.078, green: 0.088, blue: 0.093) : .white }
    static var cardSolid: Color { card }
    static var text: Color { selected.text }
    static var cardStroke: Color { text.opacity(0.08) }
    static var rir: Color { accent }
    static var secondaryText: Color { selected.secondaryText }

    /// The subtle pride keyline — six-stripe flag, reads as a hairline unless you look closely.
    static var prideGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.89, green: 0.22, blue: 0.30),
                Color(red: 0.95, green: 0.56, blue: 0.20),
                Color(red: 0.96, green: 0.84, blue: 0.27),
                Color(red: 0.32, green: 0.78, blue: 0.46),
                Color(red: 0.26, green: 0.54, blue: 0.95),
                Color(red: 0.60, green: 0.35, blue: 0.86),
            ],
            startPoint: .leading, endPoint: .trailing
        )
    }
}

/// A thin pride-flag keyline — the subtle nod. Used once, at the top of the screen.
struct PrideKeyline: View {
    var height: CGFloat = 1.5
    var opacity: Double = 0.9
    var body: some View {
        Theme.prideGradient
            .frame(height: height)
            .opacity(opacity)
            .clipShape(Capsule())
    }
}

/// A thin single-colour gradient hairline (fades at the edges) — used for in-card dividers.
struct Keyline: View {
    var color: Color = Theme.accent
    var height: CGFloat = 1
    var maxOpacity: Double = 0.5
    var body: some View {
        LinearGradient(
            colors: [color.opacity(0), color.opacity(maxOpacity), color.opacity(0)],
            startPoint: .leading, endPoint: .trailing
        )
        .frame(height: height)
        .clipShape(Capsule())
    }
}

extension View {
    /// White card with a quiet boundary against the warm canvas.
    func werkCard(cornerRadius: CGFloat = 16) -> some View {
        background(Theme.card, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Theme.cardStroke, lineWidth: 1))
    }
}

extension Font {
    /// Clean system display typography shared by headings.
    static func display(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight == .regular ? .semibold : weight, design: .default)
    }
}
