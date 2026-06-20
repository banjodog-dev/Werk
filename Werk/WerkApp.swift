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
        // CloudKit makes the programme survive reinstalls and sync across devices — but it only
        // works where the container is provisioned (a real device built with the dev account).
        // On the simulator the CloudKit container isn't valid and SwiftData *aborts* (an NSException
        // we can't catch in Swift), so we use a local-only store there. Both write the same on-disk
        // store, so switching never loses data.
        func makeContainer(cloud: Bool) throws -> ModelContainer {
            let config = cloud
                ? ModelConfiguration(schema: schema, cloudKitDatabase: .automatic)
                : ModelConfiguration(schema: schema, cloudKitDatabase: .none)
            return try ModelContainer(for: schema, configurations: [config])
        }

        #if targetEnvironment(simulator)
        let wantsCloud = false
        #else
        let wantsCloud = true
        #endif

        do {
            container = try makeContainer(cloud: wantsCloud)
        } catch {
            // Last resort: local store, so a CloudKit hiccup never blocks launch or loses data.
            container = try! makeContainer(cloud: false)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(container)
    }
}
