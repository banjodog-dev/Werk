import SwiftUI

struct WatchIdleView: View {
    @ObservedObject var bridge: WatchSessionBridge
    @ObservedObject var manager: WatchWorkoutManager
    @ScaledMetric(relativeTo: .caption) private var hintSize: CGFloat = 13

    var body: some View {
        WatchPage { size in
            VStack(spacing: size.spacing) {
                HStack(alignment: .lastTextBaseline, spacing: 2) {
                    Text("WERK")
                        .font(.system(size: size.scaled(28, 36), weight: .black, design: .rounded))
                        .tracking(2)
                    Circle().fill(Bento.accent).frame(width: 7, height: 7)
                }
                Spacer(minLength: 0)
                Button(action: bridge.startStandalone) {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill").font(.caption)
                        Text(manager.isFinishing ? "Finishing…" : "Start Workout")
                    }
                }
                .buttonStyle(WatchButtonStyle(colour: Bento.accent, height: size.scaled(48, 60)))
                .disabled(manager.isFinishing)
                Spacer(minLength: 0)
                Text(manager.errorMessage ?? "Or start on iPhone to launch automatically")
                    .font(.system(size: hintSize))
                    .foregroundStyle(manager.errorMessage == nil ? Bento.secondary : Bento.amber)
                    .multilineTextAlignment(.center)
                ConnectionPill(connected: bridge.reachable, idle: true)
            }
        }
    }
}
