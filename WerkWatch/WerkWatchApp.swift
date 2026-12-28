import HealthKit
import SwiftUI
import UserNotifications
import WatchKit

@MainActor
final class WatchAppDelegate: NSObject, WKApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching() {
        UNUserNotificationCenter.current().delegate = self
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             willPresent notification: UNNotification) async
    -> UNNotificationPresentationOptions {
        let active = await MainActor.run { WKApplication.shared().applicationState == .active }
        return active ? [] : [.banner, .sound]
    }

    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        WatchSessionBridge.shared.startFromPhone(workoutConfiguration)
    }

    func handleActiveWorkoutRecovery() {
        Task { await WatchSessionBridge.shared.recoverActiveSession() }
    }
}

@main
struct WerkWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var delegate
    @ObservedObject private var bridge = WatchSessionBridge.shared
    @Environment(\.scenePhase) private var scenePhase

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
                if let prompt = bridge.effortPrompt {
                    WatchEffortView(answer: bridge.answerEffort)
                        .id(prompt.sessionID)
                } else if let snapshot = bridge.snapshot {
                    WatchWorkoutPagerView(bridge: bridge, snapshot: snapshot)
                } else {
                    WatchIdleView(bridge: bridge, manager: bridge.manager)
                }
            }
            // WatchPage reserves space for the clock and bottom curve on each screen.
            .ignoresSafeArea(.container, edges: .vertical)
            .foregroundStyle(Bento.ink)
            .tint(Bento.accent)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { bridge.handleAppActive() }
            }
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

    // Interpolate using the usable height below the clock, in points.
    func scaled(_ compact: CGFloat, _ large: CGFloat) -> CGFloat {
        let fraction = min(1, max(0, (height - 155) / 55))
        return compact + (large - compact) * fraction
    }

    var spacing: CGFloat { scaled(3, 5) }
    var actionHeight: CGFloat { scaled(46, 54) }
}

struct WatchPage<Content: View>: View {
    @ViewBuilder let content: (WatchPageSize) -> Content

    var body: some View {
        GeometryReader { geometry in
            // Reserve 44pt on a 257pt Ultra display, scaling down on smaller watches.
            let clockInset = max(36, (geometry.size.height * 0.17).rounded())
            let height = max(0, geometry.size.height - clockInset - 10)
            let width = geometry.size.width
            let size = WatchPageSize(height: height)
            let page = content(size)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            ViewThatFits(in: .vertical) {
                WatchPageLayout(viewport: CGSize(width: width, height: height)) {
                    page
                }
                ScrollView {
                    page.frame(width: width)
                }
            }
            .frame(width: width, height: height, alignment: .top)
            .padding(.top, clockInset)
        }
        .padding(.horizontal, 5)
    }
}

/// Report overflow to ViewThatFits, but always lay out the stack at the full viewport size.
private struct WatchPageLayout: Layout {
    let viewport: CGSize

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews[0].sizeThatFits(ProposedViewSize(width: viewport.width, height: nil))
        return CGSize(width: viewport.width, height: max(viewport.height, ideal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(viewport))
    }
}
