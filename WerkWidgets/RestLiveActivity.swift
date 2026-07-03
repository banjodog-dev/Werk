import ActivityKit
import WidgetKit
import SwiftUI
import AppIntents

// Mirrors Theme.accent (the widget can't import the app's Theme). NOTE: the countdown uses this
// SOLID colour deliberately — `Text(timerInterval:)` only stays live/ticking with a solid fill; a
// gradient foregroundStyle freezes it to a static snapshot.
private let werkAccent = Color(red: 0.44, green: 0.86, blue: 0.51)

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
                        .foregroundStyle(werkAccent).frame(maxWidth: 64)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(context.attributes.exerciseName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if let next = context.state.nextSet {
                            Text("Next: \(next)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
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
                    .foregroundStyle(werkAccent).frame(maxWidth: 96)
            }
            if let next = state.nextSet {
                // Subtle "what's coming" line so the user can plan the next set without unlocking.
                Text("Next: \(next)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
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

/// The full rest interval, anchored at the original start (`end − total`). Using a fixed start —
/// rather than `now` — keeps the progress bar continuous when ±15s shifts the end date, instead of
/// snapping back to full on every adjustment. total ≥ 1 guarantees a valid (non-inverted) range.
private func range(_ state: RestActivityAttributes.ContentState) -> ClosedRange<Date> {
    let end = state.endDate
    let start = end.addingTimeInterval(-Double(max(1, state.total)))
    return start...end
}

private func countdown(_ state: RestActivityAttributes.ContentState) -> Text {
    Text(timerInterval: range(state), countsDown: true)
}
