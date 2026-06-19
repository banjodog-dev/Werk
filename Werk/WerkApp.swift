import SwiftUI
import SwiftData

@main
struct WerkApp: App {
    let container: ModelContainer

    init() {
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
