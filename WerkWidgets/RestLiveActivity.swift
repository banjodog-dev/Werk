import ActivityKit
import WidgetKit
import SwiftUI
import AppIntents

// Mirrors Theme.accent (the widget can't import the app's Theme). NOTE: every live timer/date uses
// this SOLID colour deliberately — `Text(timerInterval:)` / `Text(_:style:.timer)` only stay live
// and ticking with a solid fill; a gradient foregroundStyle freezes them to a static snapshot.
private let werkAccent = Color(red: 0.44, green: 0.86, blue: 0.51)
/// Semantic secondary text: adapts to the system material in dark and light.
private let werkSecondary = Color.primary.opacity(0.65)

/// The workout Live Activity. One card spans the whole session:
/// a **working** card (day · elapsed clock · current exercise · "Set N of M") between sets, and a
/// **resting** overlay (live countdown · what's next · +30s / Skip) during a rest — decided by
/// `state.isResting`. When a rest ends on time the card briefly shows a green **Go** (`state.isGo`)
/// before returning to the working card. Pausing shows a frozen clock and a link back to the workout.
/// (The in-app rest bar keeps ±15s; the island, lock screen and Watch use +30s / Skip.)
/// `.supplementalActivityFamilies([.small])` opts the lock-screen view into
/// rendering on the **Apple Watch Smart Stack** too (no watch app needed); the view reads
/// `\.activityFamily` to draw a wrist-sized layout there.
struct RestLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RestActivityAttributes.self) { context in
            let state = displayState(for: context)
            WorkoutActivityView(state: state, attributes: context.attributes)
                .activitySystemActionForegroundColor(.primary)
                .widgetURL(URL(string: state.isResting ? "werk://rest" : "werk://today"))
        } dynamicIsland: { context in
            islandConfiguration(context)
        }
        .supplementalActivityFamilies([.small])
    }

    /// When a rest ends while the phone is locked the app is suspended and can't push the "Go" update,
    /// but the controller's `staleDate = restEnd` flips `isStale`. Show the "rest over" (Go)
    /// presentation then, instead of a frozen 0:00 with live-looking buttons.
    private func displayState(for context: ActivityViewContext<RestActivityAttributes>) -> RestActivityAttributes.ContentState {
        var state = context.state
        if context.isStale && state.isResting { state.enterGo(until: Date()) }
        return state
    }

    private func islandConfiguration(_ context: ActivityViewContext<RestActivityAttributes>) -> DynamicIsland {
        let state = displayState(for: context)
        let attributes = context.attributes
        return DynamicIsland {
            DynamicIslandExpandedRegion(.leading) {
                if state.isPaused {
                    Label("Paused", systemImage: "pause.fill").font(.caption).foregroundStyle(werkAccent)
                } else if state.isResting {
                    Text(state.exercise)
                        .font(.caption).foregroundStyle(.primary).lineLimit(1)
                } else if state.isGo {
                    if !state.exercise.isEmpty {
                        Text(state.exercise).font(.caption).foregroundStyle(.primary).lineLimit(1)
                    }
                } else {
                    Label(attributes.dayName.isEmpty ? "Workout" : attributes.dayName, systemImage: "dumbbell.fill")
                        .font(.caption).foregroundStyle(werkAccent).lineLimit(1)
                }
            }
            DynamicIslandExpandedRegion(.trailing) {
                if state.isPaused {
                    workoutClock(state, attributes).font(.title3.monospacedDigit().bold())
                        .lineLimit(1).minimumScaleFactor(0.7).multilineTextAlignment(.trailing)
                        .foregroundStyle(werkAccent).frame(width: 72, alignment: .trailing)
                } else if state.isResting {
                    restCountdown(state)
                        .font(.system(size: 34, weight: .bold).monospacedDigit())
                        .foregroundStyle(werkAccent).lineLimit(1).minimumScaleFactor(0.7)
                        .multilineTextAlignment(.trailing).frame(minWidth: 96, alignment: .trailing)
                } else if state.isGo {
                    Text("Go").font(.system(size: 34, weight: .bold)).foregroundStyle(werkAccent)
                } else {
                    workoutClock(state, attributes).font(.title3.monospacedDigit().bold())
                        .lineLimit(1).minimumScaleFactor(0.7).multilineTextAlignment(.trailing)
                        .foregroundStyle(werkAccent).frame(width: 72, alignment: .trailing)
                }
            }
            DynamicIslandExpandedRegion(.center) {
                if state.isPaused {
                    Text("Open Werk to resume").font(.caption).foregroundStyle(werkSecondary)
                } else if state.isResting {
                    if let line = nextSetLine(state, headline: state.exercise) {
                        Text(line).font(.caption).foregroundStyle(werkSecondary).lineLimit(1)
                    }
                } else if state.isGo {
                    if let line = nextSetLine(state, headline: state.exercise) {
                        Text(line).font(.caption).foregroundStyle(werkSecondary).lineLimit(1)
                    }
                } else {
                    VStack(spacing: 2) {
                        Text(state.exercise.isEmpty ? "Ready to finish" : state.exercise)
                            .font(.caption).foregroundStyle(werkSecondary).lineLimit(1)
                        if let setLabel = state.setLabel {
                            Text(setLabel).font(.caption2).foregroundStyle(werkSecondary).lineLimit(1)
                        }
                    }
                }
            }
            DynamicIslandExpandedRegion(.bottom) {
                if state.isResting {
                    VStack(spacing: 8) {
                        restBar(state)
                        restButtons(state)
                    }
                    .padding(.bottom, 4)
                }
            }
        } compactLeading: {
            if state.isPaused {
                Image(systemName: "pause.fill").foregroundStyle(werkAccent)
            } else if state.isGo {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(werkAccent)
            } else if state.isResting {
                restRing(state).frame(width: 22, height: 22)
            } else {
                Image(systemName: "dumbbell.fill").foregroundStyle(werkAccent)
            }
        } compactTrailing: {
            if state.isPaused {
                workoutClock(state, attributes).font(.caption.monospacedDigit().bold())
                    .foregroundStyle(werkAccent).lineLimit(1).minimumScaleFactor(0.7).frame(width: 56, alignment: .trailing)
            } else if state.isGo {
                Text("Go").font(.caption.bold()).foregroundStyle(werkAccent).lineLimit(1)
            } else if state.isResting {
                // Fixed width sized for "99:59" in bold monospaced digits, so it never truncates to "0:…".
                restCountdown(state).font(.system(.caption, design: .monospaced).bold())
                    .foregroundStyle(werkAccent).lineLimit(1).frame(width: 46, alignment: .trailing)
            } else {
                workoutClock(state, attributes).font(.caption.monospacedDigit().bold())
                    .foregroundStyle(werkAccent).lineLimit(1).minimumScaleFactor(0.7).frame(width: 56, alignment: .trailing)
            }
        } minimal: {
            if state.isPaused {
                Image(systemName: "pause.fill").foregroundStyle(werkAccent)
            } else if state.isGo {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(werkAccent)
            } else if state.isResting {
                restRing(state).frame(width: 17, height: 17)
            } else {
                Image(systemName: "dumbbell.fill").foregroundStyle(werkAccent)
            }
        }
        .widgetURL(URL(string: state.isResting ? "werk://rest" : "werk://today"))
    }
}

// MARK: - Lock screen / Apple Watch Smart Stack

/// Chooses a phone (iOS lock screen, `.medium`) or wrist (Apple Watch Smart Stack, `.small`) layout,
/// each of which further splits into the resting, "Go" and working presentations.
private struct WorkoutActivityView: View {
    @Environment(\.activityFamily) private var family
    let state: RestActivityAttributes.ContentState
    let attributes: RestActivityAttributes

    var body: some View {
        switch family {
        case .small:
            if state.isResting { RestWatchView(state: state) }
            else if state.isGo { GoWatchView(state: state) }
            else { WorkingWatchView(state: state, attributes: attributes) }
        default:
            Group {
                if state.isResting { RestPanel(state: state, countdownSize: 40) }
                else if state.isGo { GoPanel(state: state, goSize: 40) }
                else { WorkingPhoneView(state: state, attributes: attributes) }
            }
            .padding(16) // one consistent inset on all four sides
        }
    }
}

/// Resting presentation for the iOS lock screen (the expanded island uses its own regions): exercise,
/// next-set line, big countdown, draining bar, +30s / Skip. Quiet typography, solid accent.
private struct RestPanel: View {
    let state: RestActivityAttributes.ContentState
    let countdownSize: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("NEXT UP").font(.caption2.bold()).tracking(1.2).foregroundStyle(werkAccent).lineLimit(1)
                    Text(state.exercise).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                    if let line = nextSetLine(state, headline: state.exercise) {
                        Text(line).font(.caption).foregroundStyle(werkSecondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                // Fixed trailing-aligned width sized for "99:59" so the timer never truncates or shifts.
                restCountdown(state)
                    .font(.system(size: countdownSize, weight: .bold).monospacedDigit())
                    .foregroundStyle(werkAccent).lineLimit(1).minimumScaleFactor(0.6)
                    .multilineTextAlignment(.trailing)
                    .frame(width: countdownSize * 2.9, alignment: .trailing)
            }
            restBar(state)
            restButtons(state).padding(.top, 4) // 8 spacing + 4 = 12 pt below the bar
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Lock-screen "Go" presentation (rest ended on time): big green Go, then what to do next. No rest buttons.
private struct GoPanel: View {
    let state: RestActivityAttributes.ContentState
    let goSize: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Go").font(.system(size: goSize, weight: .bold)).foregroundStyle(werkAccent)
            if !state.exercise.isEmpty {
                Text(state.exercise).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
            }
            if let line = nextSetLine(state, headline: state.exercise) {
                Text(line).font(.caption).foregroundStyle(werkSecondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                        .font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                }
                Spacer()
                workoutClock(state, attributes)
                    .font(.title3.monospacedDigit().bold()).foregroundStyle(werkAccent)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .multilineTextAlignment(.trailing).frame(width: 88, alignment: .trailing)
            }
            if state.isPaused {
                Text("Open Werk to resume").font(.caption).foregroundStyle(werkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let setLabel = state.setLabel {
                Text(setLabel).font(.caption).foregroundStyle(werkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Apple Watch Smart Stack resting overlay. The Smart Stack's expanded presentation adds a system
/// "Open on iPhone" footer, so vertical space is tight and a stacked progress bar + what's-next +
/// buttons clipped the controls. The countdown carries the time (no separate progress bar), and
/// `ViewThatFits` keeps the compact "Next:" line only when there's room — otherwise it drops to just
/// countdown + the interactive +30s / Skip buttons (a wrist tap relays the App Intent to the phone),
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
                watchButton(AdjustRestIntent(seconds: 30, restID: state.restID), "+30s", tint: werkAccent)
                watchButton(SkipRestIntent(restID: state.restID), "Skip", tint: .gray)
            }
            .controlSize(.small)
        }
    }
}

/// Apple Watch Smart Stack "Go" card: big green Go plus what's next. No controls, so it always fits.
private struct GoWatchView: View {
    let state: RestActivityAttributes.ContentState
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Go").font(.title2.bold()).foregroundStyle(werkAccent)
            if !state.exercise.isEmpty {
                Text(state.exercise).font(.headline).foregroundStyle(.white).lineLimit(1)
            }
            if let line = nextSetLine(state, headline: state.exercise) {
                Text(line).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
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
/// rather than `now` — keeps the progress bar continuous when +30s shifts the end date, instead of
/// snapping back to full on every adjustment. total ≥ 1 guarantees a valid (non-inverted) range.
private func restRange(_ s: RestActivityAttributes.ContentState) -> ClosedRange<Date> {
    let end = s.restEnd ?? Date()
    let start = end.addingTimeInterval(-Double(max(1, s.restTotal)))
    return start...end
}

/// `showsHours: false` so a rest reads "1:24", never "0:01:24".
private func restCountdown(_ s: RestActivityAttributes.ContentState) -> Text {
    Text(timerInterval: restRange(s), countsDown: true, showsHours: false)
}

/// Draining linear bar (solid accent; empty labels so no "0%" text).
private func restBar(_ s: RestActivityAttributes.ContentState) -> some View {
    ProgressView(timerInterval: restRange(s), countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }
        .tint(werkAccent)
        .scaleEffect(y: 0.7)
}

/// +30s / Skip pair shared by the lock screen and the expanded island.
@MainActor private func restButtons(_ s: RestActivityAttributes.ContentState) -> some View {
    HStack(spacing: 10) {
        lockButton(AdjustRestIntent(seconds: -15, restID: s.restID), "−15s",
                   textColor: werkAccent, fill: werkAccent.opacity(0.16))
        lockButton(AdjustRestIntent(seconds: 30, restID: s.restID), "+30s",
                   textColor: werkAccent, fill: werkAccent.opacity(0.16))
        lockButton(SkipRestIntent(restID: s.restID), "Skip",
                   textColor: Color.primary, fill: Color.primary.opacity(0.10))
        Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
}

/// Compact capsule button (~30 pt, content-sized, never stretched) for the lock screen and island.
private struct LockPillButtonStyle: ButtonStyle {
    let textColor: Color
    let fill: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.semibold))
            .foregroundStyle(textColor)
            .padding(.horizontal, 16)
            .frame(height: 30)
            .background(Capsule().fill(fill))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Capsule())
    }
}

/// Circular ring that drains over the rest period (solid accent; empty labels so no "0%" text).
private func restRing(_ s: RestActivityAttributes.ContentState) -> some View {
    ProgressView(timerInterval: restRange(s), countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }
        .progressViewStyle(.circular)
        .tint(werkAccent)
}

/// "Set 3 of 4 · 60 kg × 8". `nextSet` is preformatted by the app and may already start with the
/// exercise name ("Lat Pulldown · 42.5 kg × 10"); when that name is already shown as the headline,
/// drop it from the line rather than repeating it.
private func nextSetLine(_ s: RestActivityAttributes.ContentState, headline: String) -> String? {
    var next = s.nextSet?.trimmingCharacters(in: .whitespaces) ?? ""
    if !headline.isEmpty, next.hasPrefix(headline) {
        next = String(next.dropFirst(headline.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
    }
    let parts = [s.setLabel ?? "", next].filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

@MainActor private func lockButton<I: AppIntent>(_ intent: I, _ label: String, textColor: Color, fill: Color) -> some View {
    Button(intent: intent) {
        Text(label)
    }
    .buttonStyle(LockPillButtonStyle(textColor: textColor, fill: fill))
}

@MainActor private func watchButton<I: AppIntent>(_ intent: I, _ label: String, tint: Color) -> some View {
    Button(intent: intent) {
        Text(label).font(.caption2.weight(.semibold)).frame(maxWidth: .infinity)
    }
    .buttonStyle(.bordered)
    .tint(tint)
}
