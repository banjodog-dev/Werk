import Foundation
import SwiftUI
import UserNotifications
import AudioToolbox
#if canImport(UIKit)
import UIKit
#endif

/// Drives the between-sets rest countdown. Runs an in-app ticker for the foreground UI, mirrors the
/// countdown to a lock-screen / Dynamic Island Live Activity, and schedules a local notification so
/// the audible alert still fires if the phone is locked at the gym.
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

    @ObservationIgnored private var endDate: Date?
    @ObservationIgnored private var ticker: Timer?
    // Preformatted "what's next" preview for the Live Activity (e.g. "82.5 kg × 8"), held for the
    // life of the rest so ±15s adjustments can re-send it unchanged. Not observed — only the Live
    // Activity consumes it, never the in-app UI.
    @ObservationIgnored private var nextSet: String?

    func start(seconds: Int, exerciseName: String, nextSet: String? = nil) {
        guard seconds > 0 else { return }
        self.exerciseName = exerciseName
        self.nextSet = nextSet
        total = seconds
        let end = Date().addingTimeInterval(TimeInterval(seconds))
        endDate = end
        isActive = true
        tick()
        startTicker()
        NotificationManager.scheduleRestDone(after: seconds, exercise: exerciseName)
        Task { await RestActivityController.start(endDate: end, total: seconds, exercise: exerciseName, nextSet: nextSet) }
    }

    func add(_ delta: Int) {
        guard isActive, let end = endDate else { return }
        let newEnd = max(Date(), end.addingTimeInterval(TimeInterval(delta)))
        endDate = newEnd
        total = max(1, total + delta)
        let secondsLeft = Int(ceil(newEnd.timeIntervalSinceNow))
        NotificationManager.scheduleRestDone(after: max(1, secondsLeft), exercise: exerciseName)
        let updatedTotal = total
        let preview = nextSet   // carry the upcoming-set preview through the adjustment unchanged
        Task { await RestActivityController.update(endDate: newEnd, total: updatedTotal, nextSet: preview) }
        tick()
    }

    func skip() { finish(playAlert: false) }

    /// Reconcile with the Live Activity after the app returns to the foreground — the user may have
    /// hit ±15s or Skip on the lock screen while we were backgrounded (and the ticker was paused).
    func resync() {
        guard isActive else { return }
        guard let state = RestActivityController.liveState() else {
            // The activity was skipped/ended from the lock screen — stop quietly.
            finish(playAlert: false)
            return
        }
        if state.endDate <= Date() {
            // Rest already finished while we were backgrounded; the notification alerted at the time,
            // so just clean up without re-chiming.
            finish(playAlert: false)
        } else {
            endDate = state.endDate
            total = max(1, state.total)
            // The Activity is the source of truth after a lock-screen adjustment — adopt the preview
            // it carried through (the ±15s intent preserves it) so our copy stays in sync.
            nextSet = state.nextSet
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
            finish(playAlert: true)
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
        isActive = false
        // The scheduled notification only fires when backgrounded/locked; in the foreground we play
        // the cue directly the instant the countdown hits zero, so it's exactly on time.
        NotificationManager.cancel()
        Task { await RestActivityController.end() }
        if playAlert {
            AudioServicesPlaySystemSound(1322)   // short "complete" chime
            #if canImport(UIKit)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            #endif
        }
    }

    var progress: Double {
        guard total > 0 else { return 0 }
        return 1 - Double(remaining) / Double(total)
    }

    var label: String {
        let m = remaining / 60, s = remaining % 60
        return String(format: "%d:%02d", m, s)
    }
}
