import HealthKit
import SwiftUI
import WatchKit

@MainActor
final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        WatchSessionBridge.shared.startFromPhone(workoutConfiguration)
    }
}

@main
struct WerkWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var delegate
    @ObservedObject private var bridge = WatchSessionBridge.shared

    init() {
        #if DEBUG
        let modes = ["--watch-demo-idle", "--watch-demo-active", "--watch-demo-rest", "--watch-demo-controls"]
        if let mode = ProcessInfo.processInfo.arguments.first(where: { modes.contains($0) }) {
            WatchSessionBridge.shared.configureDemo(mode)
            return
        }
        #endif
        WatchSessionBridge.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                Bento.background.ignoresSafeArea()
                if let snapshot = bridge.snapshot {
                    WatchWorkoutPagerView(bridge: bridge, snapshot: snapshot)
                } else {
                    WatchIdleView(bridge: bridge, manager: bridge.manager)
                }
            }
            .foregroundStyle(Bento.ink)
            .tint(Bento.accent)
        }
    }
}

enum Bento {
    static let background = Color(red: 0.035, green: 0.047, blue: 0.059)
    static let card = Color(red: 0.082, green: 0.098, blue: 0.118)
    static let elevated = Color(red: 0.102, green: 0.118, blue: 0.145)
    static let ink = Color(red: 0.949, green: 0.941, blue: 0.922)
    static let secondary = Color(red: 0.557, green: 0.584, blue: 0.635)
    static let accent = Color(red: 0.910, green: 0.365, blue: 0.247)
    static let sage = Color(red: 0.357, green: 0.725, blue: 0.549)
    static let amber = Color(red: 0.85, green: 0.64, blue: 0.25)
}

struct WatchButtonStyle: ButtonStyle {
    var colour: Color = Bento.elevated
    var height: CGFloat = 40
    var expands = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: expands ? .infinity : nil)
            .background(colour, in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.65 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

struct ConnectionPill: View {
    let connected: Bool
    var idle = false

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(connected ? Bento.sage : Bento.secondary).frame(width: 6, height: 6)
            Text(connected ? (idle ? "iPhone Connected" : "Synced with iPhone")
                           : (idle ? "Standalone" : "Standalone Watch"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(connected ? Bento.sage : Bento.secondary)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(Bento.card, in: Capsule())
    }
}

struct WatchPageSize {
    let height: CGFloat

    // Interpolate using the usable height after system insets, in points.
    func scaled(_ compact: CGFloat, _ large: CGFloat) -> CGFloat {
        let fraction = min(1, max(0, (height - 155) / 55))
        return compact + (large - compact) * fraction
    }

    var spacing: CGFloat { scaled(3, 7) }
    var actionHeight: CGFloat { scaled(46, 54) }
}

struct WatchPage<Content: View>: View {
    @ViewBuilder let content: (WatchPageSize) -> Content

    var body: some View {
        GeometryReader { geometry in
            let size = WatchPageSize(height: geometry.size.height)
            // Keep the exact height outside the fit test so overflow is still measurable.
            ViewThatFits(in: .vertical) {
                content(size)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                ScrollView {
                    content(size).frame(maxWidth: .infinity)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        }
        .padding(.horizontal, 5)
        .padding(.bottom, 3)
    }
}
