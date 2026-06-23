import ActivityKit
import WidgetKit
import SwiftUI
import AppIntents

// Mirrors Theme.accent / Theme.accentGradient (the widget can't import the app's Theme).
private let werkAccent = Color(red: 0.44, green: 0.86, blue: 0.51)
private let werkAccentGradient = LinearGradient(
    colors: [Color(red: 0.82, green: 0.97, blue: 0.44), Color(red: 0.16, green: 0.74, blue: 0.52)],
    startPoint: .top, endPoint: .bottom
)

/// Live Activity for the between-sets rest timer: a self-counting clock on the lock screen and in
/// the Dynamic Island, with ±15s / Skip controls that drive the app via LiveActivityIntents.
struct RestLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RestActivityAttributes.self) { context in
            RestLockScreenView(state: context.state, exercise: context.attributes.exerciseName)
                .activityBackgroundTint(Color.black.opacity(0.9))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("Rest", systemImage: "timer").font(.caption).foregroundStyle(werkAccent)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    countdown(context.state).font(.title3.monospacedDigit().bold())
                        .foregroundStyle(werkAccentGradient).frame(maxWidth: 64)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.exerciseName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    controls
                }
            } compactLeading: {
                Image(systemName: "timer").foregroundStyle(werkAccent)
            } compactTrailing: {
                countdown(context.state).monospacedDigit().foregroundStyle(werkAccent).frame(maxWidth: 44)
            } minimal: {
                Image(systemName: "timer").foregroundStyle(werkAccent)
            }
            .widgetURL(URL(string: "werk://rest"))
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            adjustButton(-15, label: "−15s")
            adjustButton(15, label: "+15s")
            Button(intent: SkipRestIntent()) {
                Text("Skip").font(.caption.weight(.semibold)).frame(maxWidth: .infinity)
            }
            .tint(.secondary)
        }
        .buttonStyle(.bordered)
        .padding(.top, 4)
    }

    private func adjustButton(_ seconds: Int, label: String) -> some View {
        Button(intent: AdjustRestIntent(seconds: seconds)) {
            Text(label).font(.caption.weight(.semibold)).frame(maxWidth: .infinity)
        }
        .tint(werkAccent)
    }
}

/// Lock-screen / banner presentation.
private struct RestLockScreenView: View {
    let state: RestActivityAttributes.ContentState
    let exercise: String

    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("REST").font(.caption2.bold()).tracking(1.5).foregroundStyle(werkAccent)
                    Text(exercise).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                }
                Spacer()
                countdown(state).font(.title.monospacedDigit().bold())
                    .foregroundStyle(werkAccentGradient).frame(maxWidth: 96)
            }
            ProgressView(timerInterval: range(state), countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }
                .tint(werkAccent)
            HStack(spacing: 8) {
                lockButton(AdjustRestIntent(seconds: -15), "−15s", tint: werkAccent)
                lockButton(AdjustRestIntent(seconds: 15), "+15s", tint: werkAccent)
                lockButton(SkipRestIntent(), "Skip", tint: .gray)
            }
        }
        .padding(14)
    }

    private func lockButton<I: AppIntent>(_ intent: I, _ label: String, tint: Color) -> some View {
        Button(intent: intent) {
            Text(label).font(.caption.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 2)
        }
        .buttonStyle(.bordered)
        .tint(tint)
    }
}

/// Shared timer-text helper, clamped so an already-elapsed end date can't form an inverted range.
private func range(_ state: RestActivityAttributes.ContentState) -> ClosedRange<Date> {
    let end = state.endDate
    return min(Date.now, end)...max(Date.now, end)
}

private func countdown(_ state: RestActivityAttributes.ContentState) -> Text {
    Text(timerInterval: range(state), countsDown: true)
}
