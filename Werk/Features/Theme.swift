import SwiftUI

import Observation

enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case bento, atelier, classic, slate, spice, prism
    var id: String { rawValue }
    var name: String {
        switch self {
        case .bento: "Bento"
        case .atelier: "Atelier"
        case .classic: "Classic"
        case .slate: "Slate"
        case .spice: "Spice"
        case .prism: "Prism"
        }
    }
    var colorScheme: ColorScheme { self == .bento || self == .classic ? .dark : .light }
    var accent: Color {
        switch self {
        case .bento: Color(red: 0.910, green: 0.365, blue: 0.247)
        case .atelier: Color(red: 0.839, green: 0.271, blue: 0.153)
        case .classic: Color(red: 0.44, green: 0.86, blue: 0.51)
        case .slate: Color(red: 0.19, green: 0.35, blue: 0.51)
        case .spice: Color(red: 0.76, green: 0.22, blue: 0.10)
        case .prism: Color(red: 0.36, green: 0.24, blue: 0.67)
        }
    }
    var background: Color {
        switch self {
        case .bento: Color(red: 0.035, green: 0.047, blue: 0.059)
        case .atelier: Color(red: 0.961, green: 0.949, blue: 0.922)
        case .classic: Color(red: 0.035, green: 0.045, blue: 0.05)
        case .slate: Color(red: 0.97, green: 0.965, blue: 0.95)
        case .spice: Color(red: 0.99, green: 0.975, blue: 0.97)
        case .prism: Color(red: 0.95, green: 0.95, blue: 0.99)
        }
    }
    var text: Color {
        switch self {
        case .bento: Color(red: 0.949, green: 0.941, blue: 0.922)
        case .atelier: Color(red: 0.078, green: 0.078, blue: 0.075)
        case .classic: .white
        case .slate: Color(red: 0.16, green: 0.18, blue: 0.20)
        case .spice: Color(red: 0.29, green: 0.10, blue: 0.17)
        case .prism: Color(red: 0.16, green: 0.15, blue: 0.29)
        }
    }
    var secondaryText: Color {
        switch self {
        case .bento: Color(red: 0.557, green: 0.584, blue: 0.635)
        case .atelier: Color(red: 0.392, green: 0.380, blue: 0.353)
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
    static let storageKey = "appearance.theme.v3"
    @ObservationIgnored private let defaults: UserDefaults
    var selection: AppTheme {
        didSet { defaults.set(selection.rawValue, forKey: Self.storageKey) }
    }
    // Start the app on Bento even if a previous build saved a different theme.
    convenience init() {
        self.init(defaults: .standard, fallback: .bento)
    }

    init(defaults: UserDefaults, fallback: AppTheme = .bento) {
        self.defaults = defaults
        selection = AppTheme(rawValue: defaults.string(forKey: Self.storageKey) ?? "") ?? fallback
    }
}

/// Central design tokens, read from the persisted selection by SwiftUI's observation tracking.
@MainActor
enum Theme {
    static var selected: AppTheme { ThemePreferences.shared.selection }
    static var isBento: Bool { selected == .bento }
    static let steel = Color(red: 0.42, green: 0.61, blue: 0.82)
    static let amber = Color(red: 0.85, green: 0.64, blue: 0.25)
    static let copper = Color(red: 0.84, green: 0.43, blue: 0.24)
    static let sage = Color(red: 0.357, green: 0.725, blue: 0.549)
    static var elevated: Color { isBento ? Color(red: 0.102, green: 0.118, blue: 0.145) : card }
    static var actionFill: Color { isBento ? Color(red: 0.086, green: 0.102, blue: 0.125) : .clear }
    static var actionStroke: Color { isBento ? .white.opacity(0.14) : hairline }

    static func displayFont(size: CGFloat) -> Font {
        .system(size: size, weight: .bold, design: .default)
    }

    static func headerFont(size: CGFloat) -> Font {
        guard isBento else { return displayFont(size: size) }
        return .custom("Fraunces72pt-SemiBold", size: size, relativeTo: .title)
    }

    static var microLabelFont: Font { .system(size: 11, weight: .semibold) }
    static func heroNumberFont(size: CGFloat) -> Font {
        .system(size: size, weight: .light, design: .default).monospacedDigit()
    }

    static var isAtelier: Bool { selected == .atelier }
    static var colorScheme: ColorScheme { selected.colorScheme }
    static var accent: Color { selected.accent }
    static var record: Color {
        switch selected {
        case .bento: amber
        case .atelier: vermilion
        case .classic: .cyan
        default: Color(red: 0.55, green: 0.36, blue: 0.16)
        }
    }
    static var background: Color { selected.background }
    static var card: Color {
        switch selected {
        case .bento: Color(red: 0.082, green: 0.098, blue: 0.118)
        case .atelier: Color(red: 0.984, green: 0.976, blue: 0.961)
        case .classic: Color(red: 0.078, green: 0.088, blue: 0.093)
        default: .white
        }
    }
    static var cardSolid: Color { card }
    static var text: Color { selected.text }
    static var cardStroke: Color { isBento || isAtelier ? hairline : text.opacity(0.08) }
    static var rir: Color { accent }
    static var secondaryText: Color { selected.secondaryText }
    static var hairline: Color {
        if isBento { return .white.opacity(0.09) }
        return isAtelier ? Color(red: 0.788, green: 0.773, blue: 0.729) : text.opacity(0.12)
    }
    static var ink: Color { text }
    static var inkForeground: Color { isAtelier || colorScheme == .dark ? background : .white }
    static var vermilion: Color { accent }

    static var primaryFill: AnyShapeStyle { isBento || isAtelier ? AnyShapeStyle(ink) : accentFill }
    static var primaryForeground: Color { isAtelier ? inkForeground : background }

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

/// Keep the atmosphere behind scrolling content and native bars.
struct ThemeCanvas: View {
    var body: some View {
        Theme.background.overlay {
            if Theme.isBento {
                GeometryReader { proxy in
                    let radius = max(proxy.size.width, proxy.size.height)
                    LinearGradient(stops: [
                        .init(color: Color(red: 0.085, green: 0.145, blue: 0.185), location: 0),
                        .init(color: Color(red: 0.050, green: 0.075, blue: 0.100), location: 0.38),
                        .init(color: Theme.background, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                    RadialGradient(colors: [Color(red: 0.14, green: 0.28, blue: 0.36).opacity(0.45), .clear],
                                   center: .topLeading, startRadius: 0, endRadius: radius * 0.76)
                    RadialGradient(colors: [Color(red: 0.34, green: 0.16, blue: 0.09).opacity(0.38), .clear],
                                   center: .bottomTrailing, startRadius: 0, endRadius: radius * 0.67)
                }
            } else if Theme.selected == .prism {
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
    let cornerRadius: CGFloat?
    let outlined: Bool
    var glow: Color? = nil
    var glowAlignment: UnitPoint = .topLeading
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius ?? (Theme.isBento ? 18 : Theme.isAtelier ? 14 : 16))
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
        } else if Theme.isBento {
            content
                .background {
                    shape.fill(Theme.card.opacity(reduceTransparency ? 1 : 0.78))
                    if let glow {
                        GeometryReader { proxy in
                            shape.fill(RadialGradient(
                                colors: [glow.opacity(0.24), glow.opacity(0.08), .clear],
                                center: glowAlignment, startRadius: 0, endRadius: min(320, proxy.size.width)))
                        }
                    }
                }
                .overlay(shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.15), .white.opacity(0.07), .white.opacity(0.05)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
        } else {
            content
                .background(shape.fill(Theme.card))
                .overlay(shape.strokeBorder(outlined ? Theme.cardStroke : .clear,
                                            lineWidth: Theme.isAtelier ? 1 / displayScale : 1))
        }
    }
}

extension View {
    /// Opt into a module on Bento while leaving the other themes’ flat lists intact.
    @MainActor @ViewBuilder
    func bentoCard(glow: Color? = nil, alignment glowAlignment: UnitPoint = .topLeading,
                   cornerRadius: CGFloat = 18, enabled: Bool = true) -> some View {
        if Theme.isBento && enabled {
            modifier(WerkSurface(cornerRadius: cornerRadius, outlined: true, glow: glow,
                                 glowAlignment: glowAlignment))
        } else {
            self
        }
    }

    @MainActor
    func microLabel(_ colour: Color = Theme.secondaryText) -> some View {
        font(Theme.microLabelFont).textCase(.uppercase).tracking(1.1)
            .monospacedDigit().foregroundStyle(colour)
    }

    func werkCard(cornerRadius: CGFloat? = nil) -> some View {
        modifier(WerkSurface(cornerRadius: cornerRadius, outlined: true))
    }
    func werkSurface(cornerRadius: CGFloat = 14) -> some View {
        modifier(WerkSurface(cornerRadius: cornerRadius, outlined: false))
    }

    func werkGlassSurface(cornerRadius: CGFloat, interactive: Bool = false) -> some View {
        glassEffect(interactive ? .regular.interactive() : .regular,
                    in: RoundedRectangle(cornerRadius: cornerRadius))
    }

    func werkGlassPill(interactive: Bool = false) -> some View {
        glassEffect(interactive ? .regular.interactive() : .regular, in: Capsule())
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
    var dimsWhenDisabled = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, filled ? 13 : 0)
            .padding(.vertical, filled ? 8 : 0)
            .background(Theme.accent.opacity(filled ? 0.10 : 0), in: Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(!isEnabled && dimsWhenDisabled ? 0.45 : configuration.isPressed ? 0.78 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.78),
                       value: configuration.isPressed)
    }
}
