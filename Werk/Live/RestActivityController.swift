import Foundation
import ActivityKit

/// App-side wrapper around the workout Live Activity (lock screen + Dynamic Island + Apple Watch
/// Smart Stack). ONE activity spans a whole workout: created at workout start, mutated as the lifter
/// moves between sets and rests, ended at workout finish. Safe no-ops when Live Activities are
/// disabled by the user. App target only.
///
/// **Serialization.** A single set completion fires two mutations in the same instant —
/// `updateWorking` (advance the working card to the next set) and `enterRest` (overlay the
/// countdown). Each op reads the activity's *current* ContentState and mutates a copy, so two
/// concurrent full-state writes would clobber one another. Every mutation is therefore funnelled
/// through a serial task chain: each op awaits the previous one before it reads state, so the
/// reads/writes are strictly ordered and any field an op doesn't touch is preserved.
///
/// The public API is `@MainActor` (so the SwiftUI/`RestTimer` callers reach it without ceremony and
/// the `chain` bookkeeping is race-free), but the enqueued work itself is `nonisolated` — ActivityKit's
/// `Activity.update`/`.end` are nonisolated async, and handing them a main-actor-isolated `Activity`
/// trips Swift 6's "sending" check, so the ops run off the main actor exactly as the old code did.
@MainActor
enum RestActivityController {
    /// Tail of the serial chain. Each enqueued op awaits this, then becomes the new tail.
    private static var chain: Task<Void, Never> = Task {}

    private static func enqueue(_ op: @escaping @Sendable () async -> Void) {
        let prev = chain
        chain = Task { await prev.value; await op() }
    }

    private nonisolated static var current: Activity<RestActivityAttributes>? {
        Activity<RestActivityAttributes>.activities.first
    }

    /// Workout-level stale bound — keeps the card fresh (not greyed) across idle-between-set stretches.
    private nonisolated static func workoutStale(_ activity: Activity<RestActivityAttributes>) -> Date {
        activity.attributes.startedAt.addingTimeInterval(RestActivityAttributes.maxDuration)
    }

    /// A normal local ActivityKit update refreshes the Smart Stack, but watchOS doesn't interrupt a
    /// foreground app to show it. An *alerting* update does: while Apple's Workout app is frontmost,
    /// watchOS presents Werk's compact Live Activity at the bottom of the display; pulling up or
    /// tapping it opens the full rest card. Rest start is the useful transition to surface — routine
    /// working-card reconciles stay silent, so scrolling/editing a workout never spams the wrist.
    private nonisolated static func restStartedAlert(total: Int, exercise: String, nextSet: String?) -> AlertConfiguration {
        let minutes = total / 60
        let seconds = total % 60
        let duration = String(format: "%d:%02d", minutes, seconds)
        let title: LocalizedStringResource = "Rest · \(duration)"
        let body: LocalizedStringResource
        if let nextSet, !nextSet.isEmpty {
            body = "Next: \(nextSet)"
        } else if !exercise.isEmpty {
            body = "\(exercise) complete"
        } else {
            body = "Get ready for your next set"
        }
        return AlertConfiguration(title: title, body: body, sound: .default)
    }

    /// Create the workout activity, or reconcile an existing one (relaunch / tab-return / foreground).
    /// Never duplicates, and never *adopts a stale card from a different workout* — an activity
    /// orphaned by a force-quit or a programme delete/regenerate carries immutable `startedAt`/`dayName`
    /// from the old session, so reconciling onto it would show the wrong header + elapsed clock.
    static func startIfNeeded(exercise: String, setLabel: String?, startedAt: Date, dayName: String) {
        enqueue {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            // Already past the workout time-cap (e.g. an unfinished session reopened the next day)?
            // Don't birth a card the orphan sweep (`endIfExpired`) would immediately kill — which would
            // otherwise flicker: create-with-past-staleDate → grey → swept → recreated. Clear instead.
            guard startedAt.addingTimeInterval(RestActivityAttributes.maxDuration) > Date() else {
                await endAll()
                return
            }
            if let activity = current {
                // Same workout (matched on its immutable start) ⇒ reconcile the working fields, keeping
                // any rest overlay. A DIFFERENT workout's leftover card must be ended first.
                if abs(activity.attributes.startedAt.timeIntervalSince(startedAt)) < 1 {
                    var s = activity.content.state
                    s.exercise = exercise
                    s.setLabel = setLabel
                    await activity.update(ActivityContent(state: s, staleDate: workoutStale(activity)))
                    return
                }
                await endAll()
            }
            let state = RestActivityAttributes.ContentState(exercise: exercise, setLabel: setLabel)
            let attrs = RestActivityAttributes(startedAt: startedAt, dayName: dayName)
            let content = ActivityContent(state: state,
                                          staleDate: startedAt.addingTimeInterval(RestActivityAttributes.maxDuration))
            _ = try? Activity.request(attributes: attrs, content: content)
        }
    }

    /// Refresh the working-phase fields (current exercise / set label). Preserves any rest overlay.
    static func updateWorking(exercise: String, setLabel: String?) {
        enqueue {
            guard let activity = current else { return }
            var s = activity.content.state
            s.exercise = exercise
            s.setLabel = setLabel
            await activity.update(ActivityContent(state: s, staleDate: workoutStale(activity)))
        }
    }

    /// Begin a rest overlay (from `RestTimer.start`); preserves the working fields. This is an alerting
    /// update so watchOS shows Werk's compact card even while another app (normally Workout) owns the
    /// foreground. `staleDate` is the rest end so a rest that elapses while the app is suspended greys
    /// out — matching the old lock-screen behaviour — instead of showing a live-but-frozen 0:00.
    static func enterRest(end: Date, total: Int, exercise: String, nextSet: String?,
                          workingExercise: String, workingSetLabel: String?) {
        enqueue {
            guard let activity = current else { return }   // no workout card yet ⇒ nothing to overlay
            var s = activity.content.state
            s.beginRest(end: end, total: total, restExercise: exercise, nextSet: nextSet,
                        workingExercise: workingExercise, workingSetLabel: workingSetLabel)
            let alert = restStartedAlert(total: s.restTotal, exercise: exercise, nextSet: nextSet)
            await activity.update(ActivityContent(state: s, staleDate: end, relevanceScore: 100),
                                  alertConfiguration: alert)
        }
    }

    /// Shift the running rest (±15s); preserves working fields, the rest header, and the next-up preview.
    static func adjustRest(end: Date, total: Int) {
        enqueue {
            guard let activity = current, activity.content.state.isResting else { return }
            var s = activity.content.state
            s.restEnd = end
            s.restTotal = max(1, total)
            await activity.update(ActivityContent(state: s, staleDate: end))
        }
    }

    /// Clear the rest overlay → back to the working card (from `RestTimer.finish` / skip / tick-to-zero).
    static func endRest() {
        enqueue {
            guard let activity = current else { return }
            var s = activity.content.state
            s.clearRest()
            await activity.update(ActivityContent(state: s, staleDate: workoutStale(activity)))
        }
    }

    /// End the whole workout activity (completion / cancel / skip / programme delete). Safe no-op when
    /// none is running.
    static func end() {
        enqueue { await endAll() }
    }

    private nonisolated static func endAll() async {
        for activity in Activity<RestActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Launch / foreground sweep: end any workout activity past its hard time cap — the force-quit
    /// orphan cleanup. Replaces the old rest-scoped `endIfFinished`, which keyed on the rest end and
    /// would now kill a live, merely-idle-between-sets workout card. Not routed through the chain: it
    /// only touches activities older than the cap, i.e. never the current workout's fresh one.
    nonisolated static func endIfExpired() async {
        let now = Date()
        for activity in Activity<RestActivityAttributes>.activities
        where activity.attributes.startedAt.addingTimeInterval(RestActivityAttributes.maxDuration) <= now {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Live state of the running activity, for `RestTimer.resync`.
    static func liveState() -> RestActivityAttributes.ContentState? {
        current?.content.state
    }
}
