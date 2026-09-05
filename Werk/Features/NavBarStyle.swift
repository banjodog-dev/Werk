import SwiftUI
import UIKit

/// Plain, high-contrast titles; native navigation behaviour stays unchanged.
@MainActor
enum NavBarStyle {
    static func apply() {
        func configured(_ appearance: UINavigationBarAppearance) -> UINavigationBarAppearance {
            appearance.largeTitleTextAttributes = [
                .font: UIFont.systemFont(ofSize: 34, weight: .bold),
                .foregroundColor: UIColor(Theme.text)
            ]
            appearance.titleTextAttributes = [
                .font: UIFont.systemFont(ofSize: 17, weight: .semibold),
                .foregroundColor: UIColor(Theme.text)
            ]
            return appearance
        }
        let scrollEdge = UINavigationBarAppearance()
        scrollEdge.configureWithTransparentBackground()
        let standard = UINavigationBarAppearance()
        standard.configureWithDefaultBackground()
        UINavigationBar.appearance().scrollEdgeAppearance = configured(scrollEdge)
        UINavigationBar.appearance().standardAppearance = configured(standard)
        UINavigationBar.appearance().compactAppearance = configured(standard)
        // UIAppearance only affects newly attached bars; refresh already visible navigation too.
        func refresh(_ view: UIView) {
            if let bar = view as? UINavigationBar {
                bar.scrollEdgeAppearance = configured(scrollEdge)
                bar.standardAppearance = configured(standard)
                bar.compactAppearance = configured(standard)
            }
            view.subviews.forEach(refresh)
        }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            scene.windows.forEach(refresh)
        }
    }
}
