import Foundation
import SwiftUI
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif

/// Drives the between-sets rest countdown. Runs an in-app ticker for the foreground UI, mirrors the
/// countdown to a lock-screen / Dynamic Island Live Activity, arms `RestChime`'s background audio
/// session so the done-chime sounds on time through AirPods even locked-and-silenced, and schedules
/// a local notification as the lock-screen banner and audible fallback.
///
/// `@Observable` (not ObservableObject) on purpose: the whole workout screen reads `isActive`, but
/// only the small rest bar reads `remaining`. Observation invalidates just the views that read the
/// property that changed, so the 0.5 s tick — which fires in `.common` mode, i.e. *during* scroll
/// tracking — repaints the bar alone instead of re-rendering every exercise card mid-scroll.
@MainActor
@Observable
final class RestTimer {
    private(set) var remaining: Int = 0
    private(set) var total: Int = 0
    private(set) var isActive = false
    private(set) var exerciseName = ""
    /// The exercise slot (`SetLog.order`) this rest belongs to, so tapping the in-app bar can scroll
    /// the list back to the exercise being rested for. nil for the DEBUG auto-rest seed.
    private(set) var exerciseOrder: Int?

    @ObservationIgnored private var endDate: Date?
    @ObservationIgnored private var ticker: Timer?
    // Preformatted "what's next" preview for the Live Activity (e.g. "82.5 kg × 8"), held for the
    // life of the rest so ±15s adjustments can re-send it unchanged. Not observed — only the Live
    // Activity consumes it, never the in-app UI.
    @ObservationIgnored private var nextSet: String?
    @ObservationIgnored private var nextExerciseName = ""
    // nonisolated(unsafe): deinit (which is nonisolated) must remove these observer tokens, and
    // NSObjectProtocol isn't Sendable. Safe here — written once in init, read only in deinit.
    @ObservationIgnored nonisolated(unsafe) private var intentObservers: [NSObjectProtocol] = []

    init() {
        // Lock-screen intents run in this process, and while a rest is under way the background
        // audio session keeps the app executing — so mirror ±15s/Skip into the live timer the
        // moment they happen instead of waiting for the next foreground resync. Without this the
        // chime would still fire at the old end time (or fire at all after a lock-screen skip).
        intentObservers.append(NotificationCenter.default.addObserver(
            forName: .werkRestAdjustedFromActivity, object: nil, queue: .main) { [weak self] note in
                let end = note.userInfo?[RestIntentKey.endDate] as? Date
                let newTotal = note.userInfo?[RestIntentKey.total] as? Int
                MainActor.assumeIsolated {
                    guard let self, self.isActive, let end else { return }
                    self.endDate = end
                    if let newTotal { self.total = max(1, newTotal) }
                    self.tick()   // the ticker follows endDate, so the chime lands at the new zero
                }
            })
        intentObservers.append(NotificationCenter.default.addObserver(
            forName: .werkRestSkippedFromActivity, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isActive else { return }
                    self.finish(playAlert: false)
                }
            })
    }

    deinit {
        intentObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func start(seconds: Int, exerciseName: String, order: Int? = nil, nextSet: String? = nil,
               nextExercise: String = "", nextSetLabel: String? = nil) {
        guard seconds > 0 else { return }
        self.exerciseName = exerciseName
        self.exerciseOrder = order
        self.nextSet = nextSet
        self.nextExerciseName = nextExercise
        total = seconds
        let end = Date().addingTimeInterval(TimeInterval(seconds))
        endDate = end
        isActive = true
        tick()
        startTicker()
        NotificationManager.scheduleRestDone(after: seconds, nextExercise: nextExercise)
        RestChime.begin()
        // Overlay a rest on the workout-scoped Live Activity (created earlier at workout start). The
        // controller serializes this against the concurrent working-card update, so neither clobbers
        // the other.
        RestActivityController.enterRest(end: end, total: seconds, exercise: exerciseName,
                                         nextSet: nextSet, workingExercise: nextExercise,
                                         workingSetLabel: nextSetLabel)
    }

    func add(_ delta: Int) {
        guard isActive, let end = endDate else { return }
        let newEnd = max(Date(), end.addingTimeInterval(TimeInterval(delta)))
        endDate = newEnd
        total = max(1, total + delta)
        let secondsLeft = Int(ceil(newEnd.timeIntervalSinceNow))
        NotificationManager.scheduleRestDone(after: max(1, secondsLeft), nextExercise: nextExerciseName)
        // Shift the rest overlay; the controller preserves the header and the "Next:" preview.
        RestActivityController.adjustRest(end: newEnd, total: total)
        tick()
    }

    func skip() { finish(playAlert: false) }

    /// Reconcile with the Live Activity after the app returns to the foreground — the user may have
    /// hit ±15s or Skip on the lock screen while we were backgrounded (and the ticker was paused).
    func resync() {
        guard isActive, let localEnd = endDate else { return }
        guard let state = RestActivityController.liveState() else {
            // No Live Activity to reconcile against — but that is NOT evidence the rest was ended.
            // The activity is absent whenever Live Activities are disabled for the app (one is never
            // created — see the guard in RestActivityController.startIfNeeded), and briefly whenever
            // the serialized create op hasn't landed yet. The old code called finish() here, so any
            // incidental foreground blip during a rest (glancing a notification banner, half-opening
            // Control Centre, a quick lock/unlock) silently killed a still-running rest — chime and
            // all — for anyone with Live Activities off. Trust our own clock instead: finish only if
            // the rest genuinely elapsed while we were away; otherwise keep counting. A deliberate
            // lock-screen Skip is handled deterministically by the `.werkRestSkippedFromActivity`
            // observer in init, never inferred from a missing activity.
            if localEnd <= Date() {
                finish(playAlert: false)
            } else {
                RestChime.begin()   // revive the background audio for the remainder if iOS tore it down
                tick()
            }
            return
        }
        guard let restEnd = state.restEnd else {
            // The workout activity is live but carries NO rest overlay — a lock-screen / wrist Skip
            // cleared it while we were backgrounded (the .werkRestSkippedFromActivity observer would
            // have caught it had we been executing). Stop the local rest to match.
            finish(playAlert: false)
            return
        }
        if restEnd <= Date() {
            // Rest already finished while we were backgrounded; the notification alerted at the time,
            // so just clean up without re-chiming.
            finish(playAlert: false)
        } else {
            endDate = restEnd
            total = max(1, state.restTotal)
            // The Activity is the source of truth after a lock-screen adjustment — adopt the preview
            // it carried through (the ±15s intent preserves it) so our copy stays in sync.
            nextSet = state.nextSet
            // Re-arm the audio too: if iOS suspended us mid-rest (session torn down while we were
            // frozen), begin revives it for the remainder; if we ran throughout, it's a cheap no-op.
            RestChime.begin()
            tick()
        }
    }

    private func startTicker() {
        ticker?.invalidate()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // .common keeps the ticker firing during scroll/touch tracking — in .default mode it would
        // pause while you interact, which is what made the rest-done alert land seconds late.
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func tick() {
        guard let end = endDate else { return }
        let r = Int(ceil(end.timeIntervalSinceNow))
        if r <= 0 {
            remaining = 0
            // Lateness guard: if zero passed while we weren't running (iOS suspended us mid-rest —
            // the background audio didn't hold), the notification already alerted at the right
            // moment, so waking up must NOT re-chime. A live ticker lands within its 0.5 s cadence,
            // so anything beyond a couple of seconds means we're resuming, not counting down.
            finish(playAlert: end.timeIntervalSinceNow > -2)
        } else if r != remaining {
            // The half-second cadence keeps the countdown accurate, but the displayed value only
            // changes once a second — skip the no-op writes so the bar isn't invalidated for them.
            remaining = r
        }
    }

    private func finish(playAlert: Bool) {
        ticker?.invalidate(); ticker = nil
        endDate = nil
        nextSet = nil   // drop the preview so the next rest can't inherit a stale "what's next" line
        nextExerciseName = ""
        isActive = false
        // Clear the rest overlay — the workout activity itself lives on until the workout ends.
        RestActivityController.endRest()
        if playAlert {
            // The chime rides RestChime's playback session, so it sounds through AirPods on time
            // even locked-and-silenced (system sounds and notification sounds both obey the silent
            // switch, which is why the old path was mute at the gym).
            RestChime.finish()
            #if canImport(UIKit)
            let inForeground = UIApplication.shared.applicationState == .active
            if inForeground { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            #else
            let inForeground = true
            #endif
            // Foreground: the banner would be redundant next to the live UI — cancel it. Locked or
            // backgrounded: leave the scheduled notification to land as the lock-screen banner (and
            // as the audible fallback if the audio session died). Cancelling unconditionally here
            // was the old race: the app kept executing for a moment after the screen locked, hit
            // zero, cancelled the notification, and the "chime" it played instead was muted.
            if inForeground { NotificationManager.cancel() }
        } else {
            NotificationManager.cancel()
            RestChime.cancel()
        }
    }

    /// Fraction of the rest still to go (1 at the start, 0 at the end). The in-app bar binds to this
    /// so it DRAINS as the rest runs out — the same motion as the lock-screen Live Activity's
    /// `ProgressView(timerInterval:countsDown: true)`, and in step with the m:ss label counting down.
    /// (Previously this returned the ELAPSED fraction, so the in-app bar filled while the widget's
    /// drained — the two surfaces moved in opposite directions.)
    var remainingFraction: Double {
        guard total > 0 else { return 0 }
        return Double(remaining) / Double(total)
    }

    var label: String {
        let m = remaining / 60, s = remaining % 60
        return String(format: "%d:%02d", m, s)
    }
}
