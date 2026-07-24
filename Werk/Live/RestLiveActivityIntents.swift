import Foundation
import AppIntents
import ActivityKit

/// Interactive rest controls on the lock screen / Dynamic Island / Apple Watch Smart Stack. As
/// `LiveActivityIntent`s these run in the app's process (a wrist tap is relayed to the paired
/// iPhone), so they mutate the running Activity and reschedule the rest-done notification directly —
/// the app re-syncs its in-memory timer from the Activity when it next becomes active. Compiled into
/// both the app and the widget extension (the widget's buttons reference the types).
///
/// The activity is workout-scoped, so these adjust/clear the REST OVERLAY on the single card; they
/// never end the activity (that happens only when the workout finishes). A rest is live iff
/// `ContentState.restEnd != nil`; skipping just clears the overlay back to the working card.
///
/// These mutate the Activity DIRECTLY rather than through `RestActivityController`'s serial chain —
/// they're compiled into the widget target too and can't reference the app-only controller. That
/// leaves one narrow, self-healing race: a tap landing in the ~½s window as a rest ticks to zero can
/// interleave with the automatic `endRest`, briefly leaving a phantom overlay (greyed by staleDate)
/// or dropping the ±15s until the next set's `enterRest`/`updateWorking` rewrites the state. Taps
/// clearly before expiry extend normally; taps clearly after read `restEnd == nil` and no-op.

struct AdjustRestIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Adjust rest time" }

    @Parameter(title: "Seconds") var seconds: Int

    init() {}
    init(seconds: Int) { self.seconds = seconds }

    func perform() async throws -> some IntentResult {
        guard let activity = Activity<RestActivityAttributes>.activities.first,
              let restEnd = activity.content.state.restEnd else { return .result() }
        // Never let an adjustment push the end into the past; keep at least a second on the clock.
        let newEnd = max(Date().addingTimeInterval(1), restEnd.addingTimeInterval(TimeInterval(seconds)))
        let newTotal = max(1, activity.content.state.restTotal + seconds)
        // Mutate a copy so the working fields, rest header and "Next:" preview all carry through
        // unchanged (a rebuilt ContentState would blank whatever it forgot to re-set).
        var state = activity.content.state
        state.restEnd = newEnd
        state.restTotal = newTotal
        await activity.update(ActivityContent(state: state, staleDate: newEnd))
        NotificationManager.scheduleRestDone(after: max(1, Int(newEnd.timeIntervalSinceNow)),
                                             exercise: state.restExercise ?? "")
        // Tell the in-process RestTimer so it re-arms the audible chime for the new end time.
        NotificationCenter.default.post(name: .werkRestAdjustedFromActivity, object: nil,
                                        userInfo: [RestIntentKey.endDate: newEnd,
                                                   RestIntentKey.total: newTotal])
        return .result()
    }
}

struct SkipRestIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Skip rest" }

    init() {}

    func perform() async throws -> some IntentResult {
        // Clear the rest overlay back to the working card — do NOT end the workout activity.
        if let activity = Activity<RestActivityAttributes>.activities.first {
            var state = activity.content.state
            state.restEnd = nil
            state.restTotal = 0
            state.restExercise = nil
            state.nextSet = nil
            let stale = activity.attributes.startedAt.addingTimeInterval(RestActivityAttributes.maxDuration)
            await activity.update(ActivityContent(state: state, staleDate: stale))
        }
        NotificationManager.cancel()
        // Tell the in-process RestTimer so it stops the countdown and silences the armed chime.
        NotificationCenter.default.post(name: .werkRestSkippedFromActivity, object: nil)
        return .result()
    }
}
