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
    var palette: ThemePalette {
        switch self {
        case .bento: .bento
        case .atelier: .atelier
        case .classic: .classic
        case .slate: .slate
        case .spice: .spice
        case .prism: .prism
        }
    }
    var colorScheme: ColorScheme { palette.colorScheme }
    var accent: Color { palette.accent }
    var background: Color { palette.background }
    var text: Color { palette.ink }
    var secondaryText: Color { palette.secondaryText }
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
    static var palette: ThemePalette { selected.palette }
    static var colorScheme: ColorScheme { selected.colorScheme }
    static var accent: Color { selected.accent }
    static var steel: Color { palette.steel }
    static var amber: Color { palette.amber }
    static var copper: Color { palette.copper }
    static var sage: Color { palette.sage }
    static var record: Color { amber }
    static var background: Color { selected.background }
    static var card: Color { palette.card }
    static var cardSolid: Color { card }
    static var elevated: Color { palette.elevated }
    static var actionFill: Color { palette.actionFill }
    static var actionStroke: Color { palette.actionStroke }
    static var hairline: Color { palette.hairline }
    static var cardStroke: Color { hairline }
    static var ink: Color { selected.text }
    static var text: Color { ink }
    static var secondaryText: Color { selected.secondaryText }
    static var inkForeground: Color { background }
    static var vermilion: Color { accent }
    static var rir: Color { accent }
    static var primaryFill: AnyShapeStyle { AnyShapeStyle(ink) }
    static var primaryForeground: Color { background }
    static var accentFill: AnyShapeStyle { AnyShapeStyle(accent) }

    static func displayFont(size: CGFloat) -> Font {
        .system(size: size, weight: .bold, design: .default)
    }

    static func headerFont(size: CGFloat) -> Font {
        .custom("Fraunces72pt-SemiBold", size: size, relativeTo: .title)
    }

    static var microLabelFont: Font { .system(size: 11, weight: .semibold) }
    static func heroNumberFont(size: CGFloat) -> Font {
        .system(size: size, weight: .light, design: .default).monospacedDigit()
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
        PaletteCanvas(palette: Theme.palette)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct PaletteCanvas: View {
    let palette: ThemePalette

    var body: some View {
        palette.background.overlay {
            GeometryReader { proxy in
                let radius = max(proxy.size.width, proxy.size.height)
                LinearGradient(stops: [
                    .init(color: palette.canvasTop, location: 0),
                    .init(color: palette.canvasMiddle, location: 0.38),
                    .init(color: palette.background, location: 1)
                ], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [palette.topGlow, .clear],
                               center: .topLeading, startRadius: 0, endRadius: radius * 0.76)
                RadialGradient(colors: [palette.bottomGlow, .clear],
                               center: .bottomTrailing, startRadius: 0, endRadius: radius * 0.67)
            }
        }
    }
}

private struct WerkSurface: ViewModifier {
    let palette: ThemePalette
    let cornerRadius: CGFloat
    var glow: Color? = nil
    var glowAlignment: UnitPoint = .topLeading
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        let edge = palette.edge
        content
            .background {
                shape.fill(palette.card.opacity(reduceTransparency ? 1 : 0.78))
                if let glow {
                    GeometryReader { proxy in
                        shape.fill(RadialGradient(
                            colors: [glow.opacity(palette.glowOpacity), glow.opacity(palette.glowFade), .clear],
                            center: glowAlignment, startRadius: 0, endRadius: min(320, proxy.size.width)))
                    }
                }
            }
            .overlay(shape.strokeBorder(
                LinearGradient(colors: [edge.opacity(0.15), edge.opacity(0.07), edge.opacity(0.05)],
                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
    }
}

struct ThemeSwatch: View {
    let palette: ThemePalette

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: 9)
        HStack(spacing: 4) {
            Circle().fill(palette.ink)
            Circle().fill(palette.accent)
            Circle().fill(palette.amber)
        }
        .frame(width: 35, height: 9)
        .padding(6)
        .modifier(WerkSurface(palette: palette, cornerRadius: 6, glow: palette.steel))
        .frame(width: 61, height: 35)
        .background { PaletteCanvas(palette: palette) }
        .clipShape(tile)
        .overlay(tile.strokeBorder(palette.hairline))
        .accessibilityHidden(true)
    }
}

extension View {
    @MainActor @ViewBuilder
    func bentoCard(glow: Color? = nil, alignment glowAlignment: UnitPoint = .topLeading,
                   cornerRadius: CGFloat = 18, enabled: Bool = true) -> some View {
        if enabled {
            modifier(WerkSurface(palette: Theme.palette, cornerRadius: cornerRadius, glow: glow,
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

    @MainActor
    func werkCard(cornerRadius: CGFloat = 18) -> some View {
        modifier(WerkSurface(palette: Theme.palette, cornerRadius: cornerRadius))
    }

    @MainActor
    func werkSurface(cornerRadius: CGFloat = 14) -> some View {
        werkCard(cornerRadius: cornerRadius)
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
