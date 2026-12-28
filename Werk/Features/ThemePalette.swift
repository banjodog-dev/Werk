import SwiftUI

/// Only colours live here. The canvas, card and swatch renderers share the same geometry.
struct ThemePalette: Sendable {
    let colorScheme: ColorScheme
    let background, canvasTop, canvasMiddle, topGlow, bottomGlow: Color
    let card, elevated, actionFill, currentField: Color
    let glowOpacity, glowFade: Double
    let ink, secondaryText, edge: Color
    let accent, steel, amber, copper, sage, overload: Color
    let bodyFill, developing, ahead: Color

    // On paper the linework is ink, and the inset tint and internal glows are softer.
    var hairline: Color { edge.opacity(colorScheme == .light ? 0.15 : 0.09) }
    var actionStroke: Color { edge.opacity(colorScheme == .light ? 0.21 : 0.14) }
    var inset: Color { colorScheme == .light ? ink.opacity(0.22) : .black }

    static let bento = ThemePalette(
        colorScheme: .dark,
        background: Color(red: 0.035, green: 0.047, blue: 0.059),
        canvasTop: Color(red: 0.085, green: 0.145, blue: 0.185),
        canvasMiddle: Color(red: 0.050, green: 0.075, blue: 0.100),
        topGlow: Color(red: 0.14, green: 0.28, blue: 0.36).opacity(0.45),
        bottomGlow: Color(red: 0.34, green: 0.16, blue: 0.09).opacity(0.38),
        card: Color(red: 0.082, green: 0.098, blue: 0.118),
        elevated: Color(red: 0.102, green: 0.118, blue: 0.145),
        actionFill: Color(red: 0.086, green: 0.102, blue: 0.125),
        currentField: Color(red: 0.14, green: 0.11, blue: 0.10),
        glowOpacity: 0.24, glowFade: 0.08,
        ink: Color(red: 0.949, green: 0.941, blue: 0.922),
        secondaryText: Color(red: 0.557, green: 0.584, blue: 0.635),
        edge: .white,
        accent: Color(red: 0.910, green: 0.365, blue: 0.247),
        steel: Color(red: 0.42, green: 0.61, blue: 0.82),
        amber: Color(red: 0.85, green: 0.64, blue: 0.25),
        copper: Color(red: 0.84, green: 0.43, blue: 0.24),
        sage: Color(red: 0.357, green: 0.725, blue: 0.549),
        overload: Color(red: 0.910, green: 0.365, blue: 0.247),
        bodyFill: Color(red: 0.11, green: 0.125, blue: 0.135),
        developing: Color(red: 0.30, green: 0.48, blue: 0.94),
        ahead: Color(red: 0.68, green: 0.42, blue: 0.96)
    )

    static let atelier = ThemePalette(
        colorScheme: .light,
        background: rgb(0xF4EFE5), canvasTop: rgb(0xEFE5D4), canvasMiddle: rgb(0xF8F5EC),
        topGlow: rgb(0xFFE9CA).opacity(0.65), bottomGlow: rgb(0xD19573).opacity(0.18),
        card: rgb(0xFFFCF5), elevated: rgb(0xFFFDF9), actionFill: rgb(0xFAF6EE), currentField: rgb(0xFAE7DA),
        glowOpacity: 0.10, glowFade: 0.035,
        ink: rgb(0x211E1A), secondaryText: rgb(0x60564B), edge: rgb(0x3B2B1B),
        accent: rgb(0xAC331A), steel: rgb(0x305E74), amber: rgb(0x815007),
        copper: rgb(0x90401F), sage: rgb(0x2B654E), overload: rgb(0xAC331A),
        bodyFill: rgb(0xEAE2D5), developing: rgb(0x5371B0), ahead: rgb(0x744899)
    )

    static let classic = ThemePalette(
        colorScheme: .dark,
        background: rgb(0x0D1010), canvasTop: rgb(0x202928), canvasMiddle: rgb(0x141919),
        topGlow: rgb(0x395B49).opacity(0.40), bottomGlow: rgb(0x53533C).opacity(0.30),
        card: rgb(0x1B201F), elevated: rgb(0x272F2C), actionFill: rgb(0x202724), currentField: rgb(0x193323),
        glowOpacity: 0.17, glowFade: 0.06,
        ink: rgb(0xF1F5EF), secondaryText: rgb(0xAFBBB3), edge: rgb(0xDAF5E4),
        accent: Color(red: 0.44, green: 0.86, blue: 0.51), steel: rgb(0x81BBD7), amber: rgb(0xEBBE64),
        copper: rgb(0xE7976C), sage: rgb(0x76D2AF), overload: rgb(0xFF8975),
        bodyFill: rgb(0x202724), developing: rgb(0x648FED), ahead: rgb(0xB08AF9)
    )

    static let slate = ThemePalette(
        colorScheme: .dark,
        background: rgb(0x0E151F), canvasTop: rgb(0x233247), canvasMiddle: rgb(0x152233),
        topGlow: rgb(0x46658D).opacity(0.42), bottomGlow: rgb(0x235868).opacity(0.36),
        card: rgb(0x192637), elevated: rgb(0x25364B), actionFill: rgb(0x1D2C40), currentField: rgb(0x21374F),
        glowOpacity: 0.17, glowFade: 0.06,
        ink: rgb(0xEFF5FC), secondaryText: rgb(0xB7C7D8), edge: rgb(0xD0E6FF),
        accent: rgb(0x8FBFFF), steel: rgb(0x7BCAD9), amber: rgb(0xF2C47A),
        copper: rgb(0xF3A788), sage: rgb(0x7AD8B5), overload: rgb(0xFF928F),
        bodyFill: rgb(0x1C2A3D), developing: rgb(0x678BEB), ahead: rgb(0xB89AF5)
    )

    static let spice = ThemePalette(
        colorScheme: .dark,
        background: rgb(0x180E15), canvasTop: rgb(0x391C2D), canvasMiddle: rgb(0x25131F),
        topGlow: rgb(0x89362E).opacity(0.36), bottomGlow: rgb(0x6C2553).opacity(0.39),
        card: rgb(0x2C1923), elevated: rgb(0x402331), actionFill: rgb(0x341D28), currentField: rgb(0x45221F),
        glowOpacity: 0.17, glowFade: 0.06,
        ink: rgb(0xFFF0E6), secondaryText: rgb(0xD4B4BB), edge: rgb(0xFFDACE),
        accent: rgb(0xFF8963), steel: rgb(0xA2BEE7), amber: rgb(0xF6BF61),
        copper: rgb(0xF59883), sage: rgb(0x9AD5AE), overload: rgb(0xFF806F),
        bodyFill: rgb(0x341E29), developing: rgb(0x778FE6), ahead: rgb(0xCD8EEC)
    )

    static let prism = ThemePalette(
        colorScheme: .dark,
        background: rgb(0x100D20), canvasTop: rgb(0x262148), canvasMiddle: rgb(0x191631),
        topGlow: rgb(0x5B44A3).opacity(0.42), bottomGlow: rgb(0x353D93).opacity(0.35),
        card: rgb(0x211D3B), elevated: rgb(0x30294F), actionFill: rgb(0x282245), currentField: rgb(0x36275B),
        glowOpacity: 0.17, glowFade: 0.06,
        ink: rgb(0xF5F1FF), secondaryText: rgb(0xC2B9DE), edge: rgb(0xE1D6FF),
        accent: rgb(0xBA9AFF), steel: rgb(0x8EBCFA), amber: rgb(0xEDC177),
        copper: rgb(0xEF9A91), sage: rgb(0x81D8C5), overload: rgb(0xFF889B),
        bodyFill: rgb(0x282243), developing: rgb(0x7289F4), ahead: rgb(0xCE94FF)
    )

    private static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 0xff) / 255,
              blue: Double(hex & 0xff) / 255)
    }
}
