import Foundation
import UserNotifications

/// Local-notification helpers for the rest timer. Lives in a shared file (compiled into the app and
/// the widget extension) so the lock-screen interactive intents can reschedule/cancel the same
/// notification the app schedules.
enum NotificationManager {
    static let restID = "werk.rest.timer"
    private static let watchAlertsKey = "werk.watchHandlesRestAlerts"

    static var watchHandlesRestAlerts: Bool {
        get { UserDefaults.standard.bool(forKey: watchAlertsKey) }
        set { UserDefaults.standard.set(newValue, forKey: watchAlertsKey) }
    }

    static func restAlertDelay(seconds: Int, watchHandlesRestAlerts: Bool) -> TimeInterval? {
        watchHandlesRestAlerts ? nil : TimeInterval(max(1, seconds))
    }

    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func scheduleRestDone(after seconds: Int, nextExercise: String, id: String = restID) {
        cancel(id: id)
        guard let delay = restAlertDelay(seconds: seconds, watchHandlesRestAlerts: watchHandlesRestAlerts) else { return }
        let content = UNMutableNotificationContent()
        content.title = "Rest complete"
        content.body = nextExercise.isEmpty
            ? "All available sets are finished. Review your workout when you're ready."
            : "\(nextExercise) — time for your next set."
        content.sound = .default
        // A rest timer is a textbook time-sensitive alert: this breaks through Focus modes and
        // Scheduled Summary so it actually chimes the moment rest ends, even with the phone locked.
        content.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    static func cancel(id: String = restID) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }
}
