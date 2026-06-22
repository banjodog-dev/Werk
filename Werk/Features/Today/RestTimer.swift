import Foundation
import SwiftUI
import UserNotifications
import AudioToolbox
#if canImport(UIKit)
import UIKit
#endif

/// Drives the between-sets rest countdown. Runs an in-app ticker for the foreground UI and
/// schedules a local notification so the alert still fires if the phone is locked at the gym.
@MainActor
final class RestTimer: ObservableObject {
    @Published private(set) var remaining: Int = 0
    @Published private(set) var total: Int = 0
    @Published private(set) var isActive = false
    @Published private(set) var exerciseName = ""

    private var endDate: Date?
    private var ticker: Timer?
    private let notifID = "werk.rest.timer"

    func start(seconds: Int, exerciseName: String) {
        guard seconds > 0 else { return }
        self.exerciseName = exerciseName
        total = seconds
        endDate = Date().addingTimeInterval(TimeInterval(seconds))
        isActive = true
        tick()
        startTicker()
        NotificationManager.scheduleRestDone(after: seconds, exercise: exerciseName, id: notifID)
    }

    func add(_ delta: Int) {
        guard isActive, let end = endDate else { return }
        let newEnd = max(Date(), end.addingTimeInterval(TimeInterval(delta)))
        endDate = newEnd
        total = max(1, total + delta)
        let secondsLeft = Int(ceil(newEnd.timeIntervalSinceNow))
        NotificationManager.scheduleRestDone(after: max(1, secondsLeft), exercise: exerciseName, id: notifID)
        tick()
    }

    func skip() { finish(playAlert: false) }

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
        NotificationManager.cancel(id: notifID)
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

/// Local-notification helpers for the rest timer.
enum NotificationManager {
    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func scheduleRestDone(after seconds: Int, exercise: String, id: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        let content = UNMutableNotificationContent()
        content.title = "Rest complete"
        content.body = exercise.isEmpty ? "Time for your next set." : "\(exercise) — time for your next set."
        content.sound = .default   // audible cue for when the phone is locked/backgrounded at the gym
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(max(1, seconds)), repeats: false)
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    static func cancel(id: String) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
    }
}
