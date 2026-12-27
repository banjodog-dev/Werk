import SwiftUI

struct WatchIdleView: View {
    @ObservedObject var bridge: WatchSessionBridge
    @ObservedObject var manager: WatchWorkoutManager

    var body: some View {
        WatchPage {
            VStack(spacing: 10) {
                HStack(alignment: .lastTextBaseline, spacing: 2) {
                    Text("WERK")
                        .font(.system(size: 26, weight: .black, design: .rounded))
                        .tracking(2)
                    Circle().fill(Bento.accent).frame(width: 7, height: 7)
                }
                Button(action: bridge.startStandalone) {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill").font(.caption)
                        Text(manager.isFinishing ? "Finishing…" : "Start Workout")
                    }
                }
                .buttonStyle(WatchButtonStyle(colour: Bento.accent, height: 45))
                .disabled(manager.isFinishing)
                Text(manager.errorMessage ?? "Or start on iPhone to launch automatically")
                    .font(.system(size: 12))
                    .foregroundStyle(manager.errorMessage == nil ? Bento.secondary : Bento.amber)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                ConnectionPill(connected: bridge.reachable, idle: true)
            }
        }
    }
}
