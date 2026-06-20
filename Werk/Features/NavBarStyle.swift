import SwiftUI
import UIKit

/// Configures the native navigation bar so large titles are serif and filled with a muted
/// bottom-emanating gradient (the subtle nod), collapsing to a small centred inline title on
/// scroll. Transparent at the top, Liquid-Glass material once content scrolls under it.
enum NavBarStyle {
    static func apply() {
        let largeFont = serifFont(size: 34, weight: .regular)
        let inlineFont = serifFont(size: 17, weight: .semibold)
        let titleColor = UIColor(patternImage: gradientTitleImage())

        func configured(_ appearance: UINavigationBarAppearance) -> UINavigationBarAppearance {
            appearance.largeTitleTextAttributes = [.font: largeFont, .foregroundColor: titleColor]
            appearance.titleTextAttributes = [.font: inlineFont, .foregroundColor: UIColor.white]
            return appearance
        }

        let scrollEdge = UINavigationBarAppearance()
        scrollEdge.configureWithTransparentBackground()      // floating title on the dark bg at the top

        let standard = UINavigationBarAppearance()
        standard.configureWithDefaultBackground()            // Liquid-Glass material once scrolled

        UINavigationBar.appearance().scrollEdgeAppearance = configured(scrollEdge)
        UINavigationBar.appearance().standardAppearance = configured(standard)
        UINavigationBar.appearance().compactAppearance = configured(standard)
    }

    private static func serifFont(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        if let descriptor = base.fontDescriptor.withDesign(.serif) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return base
    }

    /// Light pastel-rainbow gradient (Apple-Intelligence style): light letters with iridescent
    /// hues shifting across them. Narrow width so even short titles show several hues; the hue
    /// loop is seamless so longer titles tile without a visible seam.
    private static func gradientTitleImage() -> UIImage {
        let size = CGSize(width: 220, height: 48)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let cg = ctx.cgContext
            let space = CGColorSpaceCreateDeviceRGB()

            // Horizontal pastel rainbow — light enough to read on black, loops back to the start.
            let hues = [
                UIColor(red: 0.94, green: 0.80, blue: 0.86, alpha: 1), // pink
                UIColor(red: 0.95, green: 0.91, blue: 0.79, alpha: 1), // cream gold
                UIColor(red: 0.81, green: 0.93, blue: 0.84, alpha: 1), // mint
                UIColor(red: 0.79, green: 0.88, blue: 0.96, alpha: 1), // sky
                UIColor(red: 0.86, green: 0.81, blue: 0.95, alpha: 1), // lavender
                UIColor(red: 0.94, green: 0.80, blue: 0.86, alpha: 1), // back to pink (seamless)
            ].map { $0.cgColor }
            if let horizontal = CGGradient(colorsSpace: space, colors: hues as CFArray, locations: nil) {
                cg.drawLinearGradient(horizontal,
                                      start: CGPoint(x: 0, y: size.height / 2),
                                      end: CGPoint(x: size.width, y: size.height / 2), options: [])
            }

            // A faint white sheen near the top keeps the letters bright without hiding the hues.
            let sheen = [UIColor.white.withAlphaComponent(0.35).cgColor,
                         UIColor.white.withAlphaComponent(0.0).cgColor]
            if let vertical = CGGradient(colorsSpace: space, colors: sheen as CFArray, locations: [0, 1]) {
                cg.drawLinearGradient(vertical,
                                      start: CGPoint(x: 0, y: 0),
                                      end: CGPoint(x: 0, y: size.height * 0.5), options: [])
            }
        }
    }
}
