import SwiftUI
import SwiftData
import UserNotifications

/// Lets rest-timer notifications present as a banner + sound even while the app is foregrounded.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async
    -> UNNotificationPresentationOptions { [.banner, .sound] }
}

@main
struct WerkApp: App {
    let container: ModelContainer
    private let notificationDelegate = NotificationDelegate()

    init() {
        UNUserNotificationCenter.current().delegate = notificationDelegate
        NavBarStyle.apply()

        let schema = Schema([
            TrainingProfile.self,
            Programme.self,
            TrainingDay.self,
            ExercisePrescription.self,
            WorkoutSession.self,
            SetLog.self
        ])
        // Local store for now. To enable iCloud sync once an Apple Developer account + the
        // CloudKit entitlement are configured, swap to:
        //   ModelConfiguration(schema: schema, cloudKitDatabase: .automatic)
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            container = try ModelContainer(for: schema, configurations: [config])
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(container)
    }
}
