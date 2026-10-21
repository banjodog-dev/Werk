import ActivityKit
import WidgetKit
import SwiftUI
import AppIntents

// Mirrors Theme.accent (the widget can't import the app's Theme). NOTE: every live timer/date uses
// this SOLID colour deliberately — `Text(timerInterval:)` / `Text(_:style:.timer)` only stay live
// and ticking with a solid fill; a gradient foregroundStyle freezes them to a static snapshot.
private let werkAccent = Color(red: 0.44, green: 0.86, blue: 0.51)

/// The workout Live Activity. One card spans the whole session:
/// a **working** card (day · elapsed clock · current exercise · "Set N of M") between sets, and a
/// **resting** overlay (live countdown · what's next · ±15s / Skip) during a rest — decided by
/// `state.isResting`. Pausing shows a frozen clock and a link back to the workout.
/// `.supplementalActivityFamilies([.small])` opts the lock-screen view into
/// rendering on the **Apple Watch Smart Stack** too (no watch app needed); the view reads
/// `\.activityFamily` to draw a wrist-sized layout there.
struct RestLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RestActivityAttributes.self) { context in
            WorkoutActivityView(state: context.state, attributes: context.attributes)
                .activityBackgroundTint(Color.black.opacity(0.9))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(URL(string: context.state.isResting ? "werk://rest" : "werk://today"))
        } dynamicIsland: { context in
            islandConfiguration(context)
        }
        .supplementalActivityFamilies([.small])
    }

    private func islandConfiguration(_ context: ActivityViewContext<RestActivityAttributes>) -> DynamicIsland {
        let state = context.state
        let attributes = context.attributes
        return DynamicIsland {
            DynamicIslandExpandedRegion(.leading) {
                if state.isPaused {
                    Label("Paused", systemImage: "pause.fill").font(.caption).foregroundStyle(werkAccent)
                } else if state.isResting {
                    Label("Rest", systemImage: "timer").font(.caption).foregroundStyle(werkAccent)
                } else {
                    Label(attributes.dayName.isEmpty ? "Workout" : attributes.dayName, systemImage: "dumbbell.fill")
                        .font(.caption).foregroundStyle(werkAccent).lineLimit(1)
                }
            }
            DynamicIslandExpandedRegion(.trailing) {
                Group {
                    if state.isResting {
                        restCountdown(state).font(.title3.monospacedDigit().bold())
                    } else {
                        workoutClock(state, attributes).font(.title3.monospacedDigit().bold())
                            .multilineTextAlignment(.trailing)
                    }
                }
                .foregroundStyle(werkAccent).frame(maxWidth: 64)
            }
            DynamicIslandExpandedRegion(.center) {
                VStack(spacing: 2) {
                    if state.isPaused {
                        Text("Open Werk to resume").font(.caption).foregroundStyle(.secondary)
                    } else if state.isResting {
                        Text(state.restExercise ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if let next = state.nextSet {
                            Text("Next: \(next)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    } else {
                        Text(state.exercise.isEmpty ? "Ready to finish" : state.exercise)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if let setLabel = state.setLabel {
                            Text(setLabel).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
            DynamicIslandExpandedRegion(.bottom) {
                if state.isResting { islandControls(restID: state.restID) }
            }
        } compactLeading: {
            Image(systemName: state.isPaused ? "pause.fill" : state.isResting ? "timer" : "dumbbell.fill").foregroundStyle(werkAccent)
        } compactTrailing: {
            Group {
                if state.isResting {
                    restCountdown(state).monospacedDigit()
                } else {
                    workoutClock(state, attributes).monospacedDigit()
                }
            }
            .foregroundStyle(werkAccent).frame(maxWidth: 44)
        } minimal: {
            Image(systemName: state.isPaused ? "pause.fill" : state.isResting ? "timer" : "dumbbell.fill").foregroundStyle(werkAccent)
        }
        .widgetURL(URL(string: state.isResting ? "werk://rest" : "werk://today"))
    }
}

// MARK: - Lock screen / Apple Watch Smart Stack

/// Chooses a phone (iOS lock screen, `.medium`) or wrist (Apple Watch Smart Stack, `.small`) layout,
/// each of which further splits into the resting and working presentations.
private struct WorkoutActivityView: View {
    @Environment(\.activityFamily) private var family
    let state: RestActivityAttributes.ContentState
    let attributes: RestActivityAttributes

    var body: some View {
        switch family {
        case .small:
            if state.isResting { RestWatchView(state: state) }
            else { WorkingWatchView(state: state, attributes: attributes) }
        default:
            if state.isResting { RestPhoneView(state: state) }
            else { WorkingPhoneView(state: state, attributes: attributes) }
        }
    }
}

/// iOS lock-screen resting overlay: header, big countdown, what's-next, draining bar, ±15s / Skip.
private struct RestPhoneView: View {
    let state: RestActivityAttributes.ContentState
    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("REST").font(.caption2.bold()).tracking(1.5).foregroundStyle(werkAccent)
                    Text(state.restExercise ?? "").font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                }
                Spacer()
                restCountdown(state).font(.title.monospacedDigit().bold())
                    .foregroundStyle(werkAccent).frame(maxWidth: 96)
            }
            if let next = state.nextSet {
                Text("Next: \(next)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ProgressView(timerInterval: restRange(state), countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }
                .tint(werkAccent)
            HStack(spacing: 8) {
                lockButton(AdjustRestIntent(seconds: -15, restID: state.restID), "−15s", tint: werkAccent)
                lockButton(AdjustRestIntent(seconds: 15, restID: state.restID), "+15s", tint: werkAccent)
                lockButton(SkipRestIntent(restID: state.restID), "Skip", tint: .gray)
            }
        }
        .padding(14)
    }
}

/// iOS lock-screen working card (Lean): day + elapsed clock, current exercise, "Set N of M".
private struct WorkingPhoneView: View {
    let state: RestActivityAttributes.ContentState
    let attributes: RestActivityAttributes
    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(attributes.dayName.isEmpty ? "WORKOUT" : attributes.dayName.uppercased())
                        .font(.caption2.bold()).tracking(1.5).foregroundStyle(werkAccent).lineLimit(1)
                    Text(state.isPaused ? "Workout paused" : state.exercise.isEmpty ? "Ready to finish" : state.exercise)
                        .font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                }
                Spacer()
                workoutClock(state, attributes)
                    .font(.title3.monospacedDigit().bold()).foregroundStyle(werkAccent)
                    .multilineTextAlignment(.trailing).frame(maxWidth: 88)
            }
            if state.isPaused {
                Text("Open Werk to resume").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let setLabel = state.setLabel {
                Text(setLabel).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
    }
}

/// Apple Watch Smart Stack resting overlay. The Smart Stack's expanded presentation adds a system
/// "Open on iPhone" footer, so vertical space is tight and a stacked progress bar + what's-next +
/// buttons clipped the controls. The countdown carries the time (no separate progress bar), and
/// `ViewThatFits` keeps the compact "Next:" line only when there's room — otherwise it drops to just
/// countdown + the interactive ±15 / Skip buttons (a wrist tap relays the App Intent to the phone),
/// which always fit. Never clips the controls.
private struct RestWatchView: View {
    let state: RestActivityAttributes.ContentState
    var body: some View {
        ViewThatFits(in: .vertical) {
            layout(showNext: true)
            layout(showNext: false)
        }
    }

    @ViewBuilder private func layout(showNext: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("REST").font(.caption2.bold()).foregroundStyle(werkAccent)
                restCountdown(state).font(.title3.monospacedDigit().bold()).foregroundStyle(werkAccent)
                Spacer(minLength: 0)
            }
            if showNext, let next = state.nextSet {
                Text("Next: \(next)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(spacing: 4) {
                watchButton(AdjustRestIntent(seconds: -15, restID: state.restID), "−15", tint: werkAccent)
                watchButton(AdjustRestIntent(seconds: 15, restID: state.restID), "+15", tint: werkAccent)
                watchButton(SkipRestIntent(restID: state.restID), "Skip", tint: .gray)
            }
            .controlSize(.small)
        }
    }
}

/// Apple Watch Smart Stack working card — day + elapsed, exercise, "Set N of M".
private struct WorkingWatchView: View {
    let state: RestActivityAttributes.ContentState
    let attributes: RestActivityAttributes
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(attributes.dayName.isEmpty ? "Workout" : attributes.dayName)
                    .font(.caption2.weight(.semibold)).foregroundStyle(werkAccent).lineLimit(1)
                Spacer()
                workoutClock(state, attributes)
                    .font(.caption2.monospacedDigit()).foregroundStyle(werkAccent)
            }
            Text(state.isPaused ? "Workout paused" : state.exercise.isEmpty ? "Ready to finish" : state.exercise)
                .font(.headline).foregroundStyle(.white).lineLimit(1)
            if state.isPaused {
                Text("Open Werk to resume").font(.caption2).foregroundStyle(.secondary)
            } else if let setLabel = state.setLabel {
                Text(setLabel).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Shared helpers

private func workoutClock(_ state: RestActivityAttributes.ContentState, _ attributes: RestActivityAttributes) -> Text {
    if state.isPaused {
        let elapsed = state.elapsedSeconds(startedAt: attributes.startedAt)
        return Text(elapsed >= 3600
                    ? String(format: "%d:%02d:%02d", elapsed / 3600, (elapsed % 3600) / 60, elapsed % 60)
                    : String(format: "%d:%02d", elapsed / 60, elapsed % 60))
    }
    return Text(state.elapsedStart ?? attributes.startedAt, style: .timer)
}

/// The full rest interval, anchored at the original start (`end − total`). Using a fixed start —
/// rather than `now` — keeps the progress bar continuous when ±15s shifts the end date, instead of
/// snapping back to full on every adjustment. total ≥ 1 guarantees a valid (non-inverted) range.
private func restRange(_ s: RestActivityAttributes.ContentState) -> ClosedRange<Date> {
    let end = s.restEnd ?? Date()
    let start = end.addingTimeInterval(-Double(max(1, s.restTotal)))
    return start...end
}

private func restCountdown(_ s: RestActivityAttributes.ContentState) -> Text {
    Text(timerInterval: restRange(s), countsDown: true)
}

@MainActor private func lockButton<I: AppIntent>(_ intent: I, _ label: String, tint: Color) -> some View {
    Button(intent: intent) {
        Text(label).font(.caption.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 2)
    }
    .buttonStyle(.bordered)
    .tint(tint)
}

@MainActor private func watchButton<I: AppIntent>(_ intent: I, _ label: String, tint: Color) -> some View {
    Button(intent: intent) {
        Text(label).font(.caption2.weight(.semibold)).frame(maxWidth: .infinity)
    }
    .buttonStyle(.bordered)
    .tint(tint)
}

@MainActor private func islandControls(restID: String?) -> some View {
    HStack(spacing: 8) {
        islandAdjustButton(-15, label: "−15s", restID: restID)
        islandAdjustButton(15, label: "+15s", restID: restID)
        Button(intent: SkipRestIntent(restID: restID)) {
            Text("Skip").font(.caption.weight(.semibold)).frame(maxWidth: .infinity)
        }
        .tint(.secondary)
    }
    .buttonStyle(.bordered)
    .padding(.top, 4)
}

@MainActor private func islandAdjustButton(_ seconds: Int, label: String, restID: String?) -> some View {
    Button(intent: AdjustRestIntent(seconds: seconds, restID: restID)) {
        Text(label).font(.caption.weight(.semibold)).frame(maxWidth: .infinity)
    }
    .tint(werkAccent)
}
