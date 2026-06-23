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
@MainActor
final class RestTimer: ObservableObject {
    @Published private(set) var remaining: Int = 0
    @Published private(set) var total: Int = 0
    @Published private(set) var isActive = false
    @Published private(set) var exerciseName = ""

    private var endDate: Date?
    private var ticker: Timer?

    func start(seconds: Int, exerciseName: String) {
        guard seconds > 0 else { return }
        self.exerciseName = exerciseName
        total = seconds
        let end = Date().addingTimeInterval(TimeInterval(seconds))
        endDate = end
        isActive = true
        tick()
        startTicker()
        NotificationManager.scheduleRestDone(after: seconds, exercise: exerciseName)
        Task { await RestActivityController.start(endDate: end, total: seconds, exercise: exerciseName) }
    }

    func add(_ delta: Int) {
        guard isActive, let end = endDate else { return }
        let newEnd = max(Date(), end.addingTimeInterval(TimeInterval(delta)))
        endDate = newEnd
        total = max(1, total + delta)
        let secondsLeft = Int(ceil(newEnd.timeIntervalSinceNow))
        NotificationManager.scheduleRestDone(after: max(1, secondsLeft), exercise: exerciseName)
        let updatedTotal = total
        Task { await RestActivityController.update(endDate: newEnd, total: updatedTotal) }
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
        } else {
            remaining = r
        }
    }

    private func finish(playAlert: Bool) {
        ticker?.invalidate(); ticker = nil
        endDate = nil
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
