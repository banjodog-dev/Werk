import Foundation
import ActivityKit

/// App-side wrapper around the workout Live Activity (lock screen + Dynamic Island + Apple Watch
/// Smart Stack). ONE activity spans a whole workout: created at workout start, mutated as the lifter
/// moves between sets and rests, ended at workout finish. Safe no-ops when Live Activities are
/// disabled by the user. Shared with the widget's interactive intents.
///
/// **Serialization.** A single set completion fires two mutations in the same instant —
/// `updateWorking` (advance the working card to the next set) and `install` (overlay the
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
        (activity.content.state.elapsedStart ?? activity.attributes.startedAt)
            .addingTimeInterval(RestActivityAttributes.maxDuration)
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
    static func startIfNeeded(exercise: String, setLabel: String?, startedAt: Date, dayName: String, workoutID: String,
                              elapsedStart: Date? = nil, pausedAt: Date? = nil) {
        enqueue {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            // Already past the workout time-cap (e.g. an unfinished session reopened the next day)?
            // Don't birth a card the orphan sweep (`endIfExpired`) would immediately kill — which would
            // otherwise flicker: create-with-past-staleDate → grey → swept → recreated. Clear instead.
            guard pausedAt != nil || (elapsedStart ?? startedAt).addingTimeInterval(RestActivityAttributes.maxDuration) > Date() else {
                await endAll()
                return
            }
            if let activity = current {
                // Same workout (matched on its immutable start) ⇒ reconcile the working fields, keeping
                // any rest overlay. A DIFFERENT workout's leftover card must be ended first.
                if activity.attributes.workoutID == workoutID {
                    var s = activity.content.state
                    s.exercise = exercise
                    s.setLabel = setLabel
                    s.elapsedStart = elapsedStart
                    s.pausedAt = pausedAt
                    await activity.update(ActivityContent(state: s, staleDate: s.isPaused ? nil
                        : s.restEnd ?? (elapsedStart ?? startedAt).addingTimeInterval(RestActivityAttributes.maxDuration)))
                    return
                }
                await endAll()
            }
            let state = RestActivityAttributes.ContentState(exercise: exercise, setLabel: setLabel,
                                                             elapsedStart: elapsedStart, pausedAt: pausedAt)
            let attrs = RestActivityAttributes(startedAt: startedAt, dayName: dayName, workoutID: workoutID)
            let content = ActivityContent(state: state,
                                          staleDate: pausedAt == nil
                                            ? (elapsedStart ?? startedAt).addingTimeInterval(RestActivityAttributes.maxDuration) : nil)
            _ = try? Activity.request(attributes: attrs, content: content)
        }
    }

    /// Freeze a rest in place and silence its alert, or move its deadline forward on resume.
    /// The durable snapshot changes immediately, even when there is no Live Activity.
    static func updateClock(workoutID: String, elapsedStart: Date, pausedAt: Date?, now: Date = Date()) {
        if var countdown = RestCountdownStore.current, countdown.workoutID == workoutID {
            let previousID = countdown.id
            countdown.updateClock(elapsedStart: elapsedStart, pausedAt: pausedAt, now: now)
            if let end = countdown.state.restEnd, end > (pausedAt ?? now) {
                install(countdown, alert: false)
                return
            }
            clearRest(expectedID: previousID)
        }
        enqueue {
            guard let activity = current, activity.attributes.workoutID == workoutID else { return }
            var state = activity.content.state
            state.elapsedStart = elapsedStart
            state.pausedAt = pausedAt
            await activity.update(ActivityContent(state: state,
                staleDate: pausedAt == nil ? elapsedStart.addingTimeInterval(RestActivityAttributes.maxDuration) : nil))
        }
    }

    /// Refresh working content and any running countdown together, so edits/swaps cannot leave
    /// the notification or the rest overlay preview showing an old load or an old exercise.
    static func updateWorking(exercise: String, setLabel: String?, nextSet: String?, workoutID: String) {
        if var countdown = RestCountdownStore.current, countdown.workoutID == workoutID {
            countdown.state.exercise = exercise
            countdown.state.setLabel = setLabel
            countdown.state.nextSet = nextSet
            install(countdown, alert: false)
            return
        }
        enqueue {
            guard let activity = current, activity.attributes.workoutID == workoutID else { return }
            var s = activity.content.state
            s.exercise = exercise; s.setLabel = setLabel
            await activity.update(ActivityContent(state: s, staleDate: s.isPaused ? nil : s.restEnd ?? workoutStale(activity)))
        }
    }

    /// Change alert delivery without changing the countdown, its ID or the Live Activity.
    static func setWatchHandlesRestAlerts(_ recording: Bool) {
        guard recording != NotificationManager.watchHandlesRestAlerts else { return }
        NotificationManager.watchHandlesRestAlerts = recording
        if recording {
            NotificationManager.cancel()
        } else if let state = RestCountdownStore.current?.state, state.isResting,
                  let end = state.restEnd, end > Date() {
            NotificationManager.scheduleRestDone(after: Int(ceil(end.timeIntervalSinceNow)), nextExercise: state.exercise)
        }
    }

    /// All countdown writes (including Watch/lock-screen intents) enter through this same chain.
    /// The saved snapshot changes synchronously; asynchronous ActivityKit writes retain that order.
    static func install(_ countdown: RestCountdown, alert: Bool) {
        guard let end = countdown.state.restEnd, end > (countdown.state.pausedAt ?? Date()) else { return }
        if countdown.state.isPaused { NotificationManager.cancel() }
        else {
            NotificationManager.scheduleRestDone(after: max(1, Int(ceil(end.timeIntervalSinceNow))),
                                                 nextExercise: countdown.state.exercise)
        }
        goTask?.cancel(); goTask = nil
        enqueue {
            guard let activity = current, activity.attributes.workoutID == countdown.workoutID else { return }
            var state = countdown.state
            if state.elapsedStart == nil { state.elapsedStart = activity.content.state.elapsedStart }
            let content = ActivityContent(state: state, staleDate: state.isPaused ? nil : end, relevanceScore: 100)
            if alert && !state.isPaused && !NotificationManager.watchHandlesRestAlerts {
                let announcement = restStartedAlert(total: countdown.state.restTotal,
                    exercise: countdown.state.restExercise ?? "", nextSet: countdown.state.nextSet)
                await activity.update(content, alertConfiguration: announcement)
            } else { await activity.update(content) }
        }
        RestCountdownStore.save(countdown)
    }

    /// Pending "Go" dismissal. Cancelled when a new rest installs; it is also guarded by rest ID.
    private static var goTask: Task<Void, Never>?

    static func adjustRest(by seconds: Int, expectedID: String? = nil) {
        guard var countdown = RestCountdownStore.current,
              !countdown.state.isPaused,
              expectedID == nil || countdown.id == expectedID else { return }
        guard countdown.adjust(by: seconds) else { clearRest(expectedID: countdown.id); return }
        install(countdown, alert: false)
    }

    static func clearRest(expectedID: String? = nil, cancelNotification: Bool = true) {
        if let expectedID, RestCountdownStore.current?.id != expectedID { return }
        if cancelNotification { NotificationManager.cancel() }
        enqueue {
            guard let activity = current,
                  expectedID == nil || activity.content.state.restID == expectedID else { return }
            var s = activity.content.state
            s.clearRest()
            await activity.update(ActivityContent(state: s, staleDate: s.isPaused ? nil : workoutStale(activity)))
        }
        RestCountdownStore.save(nil)
    }

    /// A rest ended on time: show "Go" on the (still running) workout activity, then return to the
    /// working card after `goDuration`. The saved countdown clears immediately. Never ends the
    /// activity; skip and late restores use `clearRest` instead and stay silent.
    static func announceGo(expectedID: String?, cancelNotification: Bool = true) {
        guard let expectedID else { clearRest(cancelNotification: cancelNotification); return }
        if let saved = RestCountdownStore.current, saved.id != expectedID { return }
        if cancelNotification { NotificationManager.cancel() }
        goTask?.cancel()
        enqueue {
            guard let activity = current, activity.content.state.restID == expectedID else { return }
            var s = activity.content.state
            if s.isPaused {
                s.clearRest()
                await activity.update(ActivityContent(state: s, staleDate: nil))
                return
            }
            s.enterGo(until: Date().addingTimeInterval(RestActivityAttributes.ContentState.goDuration))
            await activity.update(ActivityContent(state: s, staleDate: workoutStale(activity)))
        }
        RestCountdownStore.save(nil)
        goTask = Task {
            try? await Task.sleep(for: .seconds(RestActivityAttributes.ContentState.goDuration))
            guard !Task.isCancelled else { return }
            endGo(expectedID: expectedID)
        }
    }

    /// Dismiss "Go" — only if the activity is still showing that same Go. A newer rest (different
    /// ID, no `goUntil`) is never touched.
    static func endGo(expectedID: String) {
        enqueue {
            guard let activity = current,
                  activity.content.state.goUntil != nil,
                  activity.content.state.restID == expectedID else { return }
            var s = activity.content.state
            s.clearGo()
            await activity.update(ActivityContent(state: s, staleDate: s.isPaused ? nil : workoutStale(activity)))
        }
    }

    /// End the whole workout activity (completion / cancel / skip / programme delete). Safe no-op when
    /// none is running.
    static func end() {
        clearRest()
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
        where !activity.content.state.isPaused && workoutStale(activity) <= now {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

}
