import Foundation
import UserNotifications

/// Local-notification helpers for the rest timer. Lives in a shared file (compiled into the app and
/// the widget extension) so the lock-screen interactive intents can reschedule/cancel the same
/// notification the app schedules.
enum NotificationManager {
    static let restID = "werk.rest.timer"

    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func scheduleRestDone(after seconds: Int, nextExercise: String, id: String = restID) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        let content = UNMutableNotificationContent()
        content.title = "Rest complete"
        content.body = nextExercise.isEmpty
            ? "Time for your next set."
            : "\(nextExercise) — time for your next set."
        content.sound = .default
        // A rest timer is a textbook time-sensitive alert: this breaks through Focus modes and
        // Scheduled Summary so it actually chimes the moment rest ends, even with the phone locked.
        content.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(max(1, seconds)), repeats: false)
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    static func cancel(id: String = restID) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
    }
}

/// In-process signals from the lock-screen Live Activity intents to the running `RestTimer`.
/// `LiveActivityIntent`s perform in the app's process, and during a rest the background audio
/// session keeps that process executing — so the timer can react immediately (re-arm or silence
/// the chime) rather than at the next foreground resync. Carried over NotificationCenter because
/// the intent types are also compiled into the widget target, which can't reference the app-only
/// timer directly.
extension Notification.Name {
    static let werkRestAdjustedFromActivity = Notification.Name("werk.rest.adjustedFromActivity")
    static let werkRestSkippedFromActivity = Notification.Name("werk.rest.skippedFromActivity")
}

enum RestIntentKey {
    static let endDate = "endDate"
    static let total = "total"
}
