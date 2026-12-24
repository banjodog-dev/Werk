import SwiftUI
import UIKit

/// Keep the canvas visible at the scroll edge and soften content behind a collapsed title.
@MainActor
enum NavBarStyle {
    static func apply() {
        func configureTitles(_ appearance: UINavigationBarAppearance) {
            appearance.largeTitleTextAttributes = [
                .font: UIFont.systemFont(ofSize: 34, weight: .bold),
                .foregroundColor: UIColor(Theme.ink)
            ]
            appearance.titleTextAttributes = [
                .font: UIFont.systemFont(ofSize: 17, weight: .semibold),
                .foregroundColor: UIColor(Theme.ink)
            ]
            if Theme.isBento {
                appearance.largeTitleTextAttributes[.kern] = -0.6
            } else if Theme.isAtelier {
                appearance.largeTitleTextAttributes[.kern] = -1.5
                appearance.titleTextAttributes[.kern] = -0.4
            }
        }
        let scrollEdge = UINavigationBarAppearance()
        scrollEdge.configureWithTransparentBackground()
        let standard = UINavigationBarAppearance()
        if Theme.isBento {
            standard.configureWithTransparentBackground()
            standard.shadowColor = .clear
            scrollEdge.shadowColor = .clear
        } else {
            standard.configureWithDefaultBackground()
        }
        if Theme.isAtelier {
            standard.backgroundColor = UIColor(Theme.background).withAlphaComponent(0.72)
            standard.shadowColor = .clear
        }
        func style(_ bar: UINavigationBar) {
            bar.scrollEdgeAppearance = scrollEdge
            bar.standardAppearance = standard
            bar.compactAppearance = standard
            bar.compactScrollEdgeAppearance = scrollEdge
        }
        configureTitles(scrollEdge)
        configureTitles(standard)
        style(UINavigationBar.appearance())
        // UIAppearance only affects newly attached bars; refresh already visible navigation too.
        func refresh(_ view: UIView) {
            if let bar = view as? UINavigationBar { style(bar) }
            for child in view.subviews { refresh(child) }
        }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows { refresh(window) }
        }
    }
}
