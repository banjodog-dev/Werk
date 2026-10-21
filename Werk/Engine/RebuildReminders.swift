import Foundation
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

/// A snapshot keeps notification work independent of the lifetime of SwiftData objects.
struct RebuildReminder: Equatable, Sendable {
    static let prefix = "werk.rebuild.recovery."
    static let payloadKey = "rebuildRecoveryID"
    let id: String
    let workoutName: String
    let completedAt: Date

    @MainActor
    init?(session: WorkoutSession, activeProgrammeIDs: Set<String>) {
        guard activeProgrammeIDs.contains(session.programmeID), session.isRebuild,
              session.isComplete, !session.isSkipped, !session.isTravel,
              session.recoveryActivity.isEmpty, session.recovery.nextDay == nil,
              let completedAt = session.recovery.completedAt else { return nil }
        self.completedAt = completedAt
        workoutName = session.dayName
        // Completion time is saved in recovery JSON, including through backup/restore and sync.
        // Duplicate copies of the same workout intentionally share one notification identifier.
        id = Self.prefix + "\(session.programmeID).\(session.week).\(session.dayIndex).\(Int64(completedAt.timeIntervalSince1970 * 1_000))"
    }

    func deliveryDate(calendar: Calendar = .current) -> Date? {
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: completedAt)) else { return nil }
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow)
    }

    func isDue(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        calendar.startOfDay(for: completedAt) < calendar.startOfDay(for: now)
    }

    func request(calendar: Calendar = .current) -> UNNotificationRequest? {
        guard let date = deliveryDate(calendar: calendar) else { return nil }
        let content = UNMutableNotificationContent()
        content.title = "How are you recovering?"
        content.body = "Your \(workoutName) recovery check-in is ready. See what your answers mean for your next workout."
        content.sound = .default
        content.userInfo = [Self.payloadKey: id]
        // Calendar components follow local time; these reminders do not break through Focus.
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return UNNotificationRequest(identifier: id, content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
    }

    static func routeID(userInfo: [AnyHashable: Any]) -> String? {
        guard let id = userInfo[payloadKey] as? String, id.hasPrefix(prefix) else { return nil }
        return id
    }
}

enum RebuildReminders {
    static let enabledKey = "rebuildRecoveryRemindersEnabled"

    struct Changes {
        let schedule: [RebuildReminder]
        let removePending: [String]
        let removeDelivered: [String]
    }

    static func changes(reminders: [RebuildReminder], enabled: Bool, pending: [String], delivered: [String],
                        now: Date = Date(), calendar: Calendar = .current) -> Changes {
        let wanted = enabled ? reminders : []
        let upcoming = wanted.filter { $0.deliveryDate(calendar: calendar).map { $0 > now } == true }
        let upcomingIDs = Set(upcoming.map(\.id))
        let outstandingIDs = Set(wanted.map(\.id))
        return Changes(schedule: upcoming,
            removePending: pending.filter { $0.hasPrefix(RebuildReminder.prefix) && !upcomingIDs.contains($0) },
            removeDelivered: delivered.filter { $0.hasPrefix(RebuildReminder.prefix) && !outstandingIDs.contains($0) })
    }

    @MainActor
    static func reconcile(_ reminders: [RebuildReminder], enabled: Bool, mayRequestPermission: Bool) async {
        let center = UNUserNotificationCenter.current()
        var status = await center.notificationSettings().authorizationStatus
        guard !Task.isCancelled else { return }
        // Ask in context after finishing strength training, never for an old backlog or cardio.
        if enabled, mayRequestPermission, status == .notDetermined,
           reminders.contains(where: { $0.deliveryDate().map { $0 > Date() } == true }) {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            status = await center.notificationSettings().authorizationStatus
        }
        let pending = await center.pendingNotificationRequests().map(\.identifier)
        let delivered = await center.deliveredNotifications().map { $0.request.identifier }
        guard !Task.isCancelled else { return }
        let allowed = [.authorized, .provisional, .ephemeral].contains(status)
        let changes = changes(reminders: reminders, enabled: enabled && allowed, pending: pending, delivered: delivered)
        apply(changes, center: center)
    }

    /// Enqueue the whole replacement batch without suspending after the cancellation check.
    @MainActor
    private static func apply(_ changes: Changes, center: UNUserNotificationCenter) {
        center.removePendingNotificationRequests(withIdentifiers: changes.removePending)
        center.removeDeliveredNotifications(withIdentifiers: changes.removeDelivered)
        for reminder in changes.schedule {
            // Replacing the same identifier is idempotent and refreshes local time after travel.
            if let request = reminder.request() { center.add(request, withCompletionHandler: nil) }
        }
    }
}

/// Retains taps that arrive before SwiftUI has loaded the programme, including a cold launch.
@MainActor @Observable
final class NotificationNavigation {
    static let shared = NotificationNavigation()
    var recoveryID: String?
    var authorizationRevision = 0
    var workoutRequest = 0
}

struct RebuildReminderCoordinator: View {
    @Environment(\.scenePhase) private var scenePhase
    @Query(filter: #Predicate<Programme> { $0.isActive }) private var programmes: [Programme]
    @Query private var sessions: [WorkoutSession]
    @AppStorage(RebuildReminders.enabledKey) private var enabled = true
    @State private var route = NotificationNavigation.shared
    @State private var selected: Destination?

    private struct Destination: Identifiable {
        let id: String
        let session: WorkoutSession
        let programme: Programme
    }
    private struct Refresh: Equatable {
        let reminders: [RebuildReminder]
        let enabled: Bool
        let active: Bool
        let authorizationRevision: Int
    }
    private var reminders: [RebuildReminder] {
        let ids = Set(programmes.filter(\.isRebuild).map(\.uuid))
        return sessions.compactMap { RebuildReminder(session: $0, activeProgrammeIDs: ids) }.sorted { $0.id < $1.id }
    }

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .task(id: Refresh(reminders: reminders, enabled: enabled, active: scenePhase == .active,
                              authorizationRevision: route.authorizationRevision)) {
                if scenePhase == .active { openRecovery() }
                await RebuildReminders.reconcile(reminders, enabled: enabled, mayRequestPermission: scenePhase == .active)
            }
            .onChange(of: route.recoveryID, initial: true) { openRecovery() }
            .sheet(item: $selected) { destination in
                RebuildNextDayView(session: destination.session, programme: destination.programme)
            }
    }

    private func openRecovery() {
        guard let id = route.recoveryID else { return }
        defer { route.recoveryID = nil }
        guard let reminder = reminders.first(where: { $0.id == id }), reminder.isDue(),
              let session = sessions.first(where: {
                  RebuildReminder(session: $0, activeProgrammeIDs: Set(programmes.map(\.uuid)))?.id == id
              }), let programme = programmes.first(where: { $0.uuid == session.programmeID }) else { return }
        selected = Destination(id: id, session: session, programme: programme)
    }
}

struct RebuildReminderSettings: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(RebuildReminders.enabledKey) private var enabled = true
    @State private var status = UNAuthorizationStatus.notDetermined

    var body: some View {
        CardSection(title: "Rebuild recovery reminders") {
            Toggle("Remind me the next day", isOn: $enabled)
                .tint(Theme.accent)
            Text("One notification at 9am the day after a strength workout, if its recovery check-in is still unanswered. Tap it to open the check-in. No reminders for cardio or rest days, and no repeat nudges.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
            if enabled && status == .denied {
                Text("Notifications are off for Werk. Allow them in iOS Settings to receive recovery reminders.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                Button("Open notification settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            } else if enabled && status == .notDetermined {
                Button("Allow notifications") {
                    Task {
                        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                        status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                        NotificationNavigation.shared.authorizationRevision += 1
                    }
                }
            }
        }
        .task(id: scenePhase) {
            status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }
}
