import Foundation
import AppIntents
import ActivityKit

/// Interactive lock-screen / Dynamic Island controls. As `LiveActivityIntent`s these run in the
/// app's process, so they update the running Activity and reschedule the rest-done notification
/// directly — the app re-syncs its in-memory timer from the Activity when it next becomes active.
/// Compiled into both the app and the widget extension (the widget's buttons reference the types).

struct AdjustRestIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Adjust rest time" }

    @Parameter(title: "Seconds") var seconds: Int

    init() {}
    init(seconds: Int) { self.seconds = seconds }

    func perform() async throws -> some IntentResult {
        guard let activity = Activity<RestActivityAttributes>.activities.first else { return .result() }
        // Never let an adjustment push the end into the past; keep at least a second on the clock.
        let newEnd = max(Date().addingTimeInterval(1),
                         activity.content.state.endDate.addingTimeInterval(TimeInterval(seconds)))
        let newTotal = max(1, activity.content.state.total + seconds)
        // ±15s only shifts the clock — the upcoming set is unchanged, so carry the existing preview
        // through instead of dropping it (a rebuilt ContentState would otherwise blank the "Next:" line).
        let state = RestActivityAttributes.ContentState(endDate: newEnd, total: newTotal,
                                                        nextSet: activity.content.state.nextSet)
        await activity.update(ActivityContent(state: state, staleDate: newEnd))
        NotificationManager.scheduleRestDone(after: max(1, Int(newEnd.timeIntervalSinceNow)),
                                             exercise: activity.attributes.exerciseName)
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
        for activity in Activity<RestActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        NotificationManager.cancel()
        // Tell the in-process RestTimer so it stops the countdown and silences the armed chime.
        NotificationCenter.default.post(name: .werkRestSkippedFromActivity, object: nil)
        return .result()
    }
}
