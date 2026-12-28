import SwiftUI
import SwiftData
import UserNotifications
import AVFoundation

/// Presents local alerts and routes recovery reminders to their workout's check-in.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async
    -> UNNotificationPresentationOptions {
        notification.request.identifier == NotificationManager.restID ? [] : [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let id = response.actionIdentifier == UNNotificationDefaultActionIdentifier
            ? RebuildReminder.routeID(userInfo: response.notification.request.content.userInfo) : nil
        let opensWorkout = response.actionIdentifier == UNNotificationDefaultActionIdentifier
            && response.notification.request.identifier == NotificationManager.restID
        // UIKit's cold-launch restoration must complete on the main thread. The async delegate
        // bridge can invoke its completion on a cooperative executor instead and crash at launch.
        Task { @MainActor in
            if let id { NotificationNavigation.shared.recoveryID = id }
            if opensWorkout { NotificationNavigation.shared.workoutRequest += 1 }
            completionHandler()
        }
    }
}

@main
struct WerkApp: App {
    let container: ModelContainer
    private let notificationDelegate = NotificationDelegate()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        LifecycleLog.start()
        UNUserNotificationCenter.current().delegate = notificationDelegate
        NavBarStyle.apply()

        // Keep the user's music/podcast playing while a muted how-to demo clip loops. iOS defaults an
        // app's audio session to .soloAmbient, which is NON-mixable: the instant an AVPlayer activates
        // the session — even for our audio-free clips — the system silences whatever else is playing.
        // .ambient is mixable, so background audio rides through. RestChime still overrides this to
        // .playback + .mixWithOthers for the rest chime (and re-asserts it on every rest start and
        // foreground resync), and .mixWithOthers keeps that mixable too, so nothing here ever ducks
        // the user's audio again.
        try? AVAudioSession.sharedInstance().setCategory(.ambient)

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

        // Collapse any duplicate active programme BEFORE the first view reads `activePrograms.first` —
        // a SwiftData + CloudKit duplication can leave two Programme records under one uuid with drifted
        // state, so the UI would nondeterministically render the stale copy (a day reverting to its
        // pre-swap exercise at frozen seeds). App.init runs on the main thread, so it's safe to touch
        // the main-actor context here; doing it now means the first render is already deterministic.
        MainActor.assumeIsolated {
            WorkoutService.deduplicateProgrammes(context: container.mainContext)
            WorkoutService.deduplicateTrainingProfiles(context: container.mainContext)
            WorkoutService.repairStoredPersonalRecordsIfNeeded(context: container.mainContext)
            RebuildService.refreshLegacyGuidance(context: container.mainContext)
            PhoneWorkoutSync.shared.connect(context: container.mainContext)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                // End any workout Live Activity that has outlived its hard time cap — a force-quit
                // orphan the app can no longer reach (ActivityKit has no background auto-dismiss
                // without push). Runs on launch and every foreground. NB: keyed on the WORKOUT cap,
                // not a rest end — an idle-between-sets card is a normal live state, not a stuck one.
                // Same cadence for the Health duplicate sweep: the watch workout usually syncs to the
                // phone after we've already saved ours, so launch/foreground is the earliest we can
                // spot the pair and drop our sensor-less copy.
                .task {
                    await RestActivityController.endIfExpired()
                    await HealthKitManager.shared.removeWorkoutsDuplicatedByOtherSources()
                    await WorkoutService.syncBodyweightFromHealth(context: container.mainContext)
                }
                .onChange(of: scenePhase) { old, phase in
                    LifecycleLog.log("scenePhase \(old) → \(phase)")
                    if phase == .active {
                        // A duplicate can re-arrive via CloudKit while the app is open; collapse it on
                        // foreground too (the most-trained survivor is stable, so the copy the UI holds
                        // is never the one removed).
                        WorkoutService.deduplicateProgrammes(context: container.mainContext)
                        Task {
                            await RestActivityController.endIfExpired()
                            await HealthKitManager.shared.removeWorkoutsDuplicatedByOtherSources()
                            // Keep bodyweight tracking Health: a foreground is the natural moment to pick
                            // up this morning's weigh-in before building/logging today's session.
                            await WorkoutService.syncBodyweightFromHealth(context: container.mainContext)
                        }
                    }
                }
        }
        .modelContainer(container)
    }
}
