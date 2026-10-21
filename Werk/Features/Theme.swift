import SwiftUI

import Observation

enum AppTheme: String, CaseIterable, Identifiable {
    case classic, slate, spice, prism
    var id: String { rawValue }
    var name: String {
        switch self {
        case .classic: "Classic"
        case .slate: "Slate"
        case .spice: "Spice"
        case .prism: "Prism"
        }
    }
    var colorScheme: ColorScheme { self == .classic ? .dark : .light }
    var accent: Color {
        switch self {
        case .classic: Color(red: 0.44, green: 0.86, blue: 0.51)
        case .slate: Color(red: 0.19, green: 0.35, blue: 0.51)
        case .spice: Color(red: 0.76, green: 0.22, blue: 0.10)
        case .prism: Color(red: 0.36, green: 0.24, blue: 0.67)
        }
    }
    var background: Color {
        switch self {
        case .classic: Color(red: 0.035, green: 0.045, blue: 0.05)
        case .slate: Color(red: 0.97, green: 0.965, blue: 0.95)
        case .spice: Color(red: 0.99, green: 0.975, blue: 0.97)
        case .prism: Color(red: 0.95, green: 0.95, blue: 0.99)
        }
    }
    var text: Color {
        switch self {
        case .classic: .white
        case .slate: Color(red: 0.16, green: 0.18, blue: 0.20)
        case .spice: Color(red: 0.29, green: 0.10, blue: 0.17)
        case .prism: Color(red: 0.16, green: 0.15, blue: 0.29)
        }
    }
    var secondaryText: Color {
        switch self {
        case .classic: .white.opacity(0.55)
        case .slate: Color(red: 0.43, green: 0.45, blue: 0.46)
        case .spice: Color(red: 0.46, green: 0.37, blue: 0.39)
        case .prism: Color(red: 0.39, green: 0.38, blue: 0.49)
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

    static var accentFill: AnyShapeStyle {
        selected == .prism
            ? AnyShapeStyle(LinearGradient(colors: [accent, Color(red: 0.19, green: 0.37, blue: 0.57)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
            : AnyShapeStyle(accent)
    }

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

/// Stationary pools of colour show through Prism's translucent cards.
struct ThemeCanvas: View {
    var body: some View {
        ZStack {
            Theme.background
            if Theme.selected == .prism {
                GeometryReader { proxy in
                    RadialGradient(colors: [Color(red: 0.77, green: 0.68, blue: 0.98).opacity(0.65), .clear],
                                   center: .topLeading, startRadius: 0, endRadius: proxy.size.height * 0.72)
                    RadialGradient(colors: [Color(red: 0.60, green: 0.86, blue: 0.92).opacity(0.62), .clear],
                                   center: .trailing, startRadius: 0, endRadius: proxy.size.height * 0.6)
                    RadialGradient(colors: [Color(red: 0.98, green: 0.76, blue: 0.86).opacity(0.52), .clear],
                                   center: .bottomLeading, startRadius: 0, endRadius: proxy.size.height * 0.5)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct WerkSurface: ViewModifier {
    let cornerRadius: CGFloat
    let outlined: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        if Theme.selected == .prism && !reduceTransparency {
            content
                // The canvas is already a soft gradient. A translucent fill keeps its colour
                // without a live backdrop blur for every scrolling card. Keep shadows off the
                // content subtree too: large cards contain text, charts and native input fields.
                .background {
                    shape.fill(LinearGradient(colors: [.white.opacity(0.64), .white.opacity(0.44)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .overlay(shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0.25), Color.white.opacity(0.7)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
        } else {
            content.background(Theme.card, in: shape)
                .overlay(shape.strokeBorder(outlined ? Theme.cardStroke : .clear, lineWidth: 1))
        }
    }
}

extension View {
    func werkCard(cornerRadius: CGFloat = 16) -> some View {
        modifier(WerkSurface(cornerRadius: cornerRadius, outlined: true))
    }
    func werkSurface(cornerRadius: CGFloat = 14) -> some View {
        modifier(WerkSurface(cornerRadius: cornerRadius, outlined: false))
    }
}

extension Font {
    /// Clean system display typography shared by headings.
    static func display(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight == .regular ? .semibold : weight, design: .default)
    }
}


/// A short, interruptible press response. No idle animation or delayed action dispatch.
struct WerkPressStyle: ButtonStyle {
    var filled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, filled ? 13 : 0)
            .padding(.vertical, filled ? 8 : 0)
            .background(Theme.accent.opacity(filled ? 0.10 : 0), in: Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.78 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.78),
                       value: configuration.isPressed)
    }
}
