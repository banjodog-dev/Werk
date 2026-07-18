import SwiftUI

/// Central design tokens. Tweak here to retune the whole look.
enum Theme {
    /// Punchy green accent (solid) — used for system tints that require a Color. A clean vivid green
    /// pulled from the middle of the gradient below (no olive/yellow muddiness).
    static let accent = Color(red: 0.44, green: 0.86, blue: 0.51)

    /// The accent gradient: a bright lime up top travelling to a clean emerald at the bottom. The
    /// hue travel (not just light→dark) gives the "emanating" text/fills their punch without tipping
    /// into generic neon green.
    static var accentGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.82, green: 0.97, blue: 0.44),
                Color(red: 0.16, green: 0.74, blue: 0.52),
            ],
            startPoint: .top, endPoint: .bottom
        )
    }
    /// Electric-blue gradient for the PR badge — deliberately outside the green family so a record
    /// reads as its own event, not just another accent fill.
    static var prGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.45, green: 0.85, blue: 1.0),
                Color(red: 0.13, green: 0.45, blue: 1.0),
            ],
            startPoint: .top, endPoint: .bottom
        )
    }
    /// Near-black app background.
    static let background = Color(red: 0.035, green: 0.045, blue: 0.05)
    /// Subtle elevated card fill + hairline stroke.
    static let card = Color.white.opacity(0.045)
    static let cardStroke = Color.white.opacity(0.075)
    /// Opaque twin of `card` — the colour `card` composites to over `background`. Used where a row
    /// must be opaque (e.g. sliding over a swipe-to-delete action) yet read identical to a card.
    static let cardSolid = Color(red: 0.078, green: 0.088, blue: 0.093)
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
