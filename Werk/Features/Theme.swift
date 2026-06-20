import SwiftUI

/// Central design tokens. Tweak here to retune the whole look.
enum Theme {
    /// Muted lime-green accent (solid) — used for system tints that require a Color.
    static let accent = Color(red: 0.70, green: 0.84, blue: 0.38)

    /// The accent as a muted green gradient (light at top, deeper at the bottom). Used for the
    /// prominent accent fills and text so they get the same soft "emanating" treatment as the
    /// title, while staying a single colour.
    static var accentGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.81, green: 0.92, blue: 0.53),
                Color(red: 0.47, green: 0.66, blue: 0.33),
            ],
            startPoint: .top, endPoint: .bottom
        )
    }
    /// Near-black app background.
    static let background = Color(red: 0.035, green: 0.045, blue: 0.05)
    /// Subtle elevated card fill + hairline stroke.
    static let card = Color.white.opacity(0.045)
    static let cardStroke = Color.white.opacity(0.075)
    /// Blue used for RIR.
    static let rir = Color(red: 0.36, green: 0.62, blue: 1.0)
    static let secondaryText = Color.white.opacity(0.55)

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
    /// Dark rounded card container with a hairline stroke.
    func werkCard(cornerRadius: CGFloat = 16) -> some View {
        background(Theme.card, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Theme.cardStroke, lineWidth: 1))
    }
}

extension Font {
    /// Serif display font.
    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}
