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
        center.removeDeliveredNotifications(withIdentifiers: [id])
        let content = UNMutableNotificationContent()
        content.title = "Rest complete"
        content.body = nextExercise.isEmpty
            ? "All available sets are finished. Review your workout when you're ready."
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
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }
}
