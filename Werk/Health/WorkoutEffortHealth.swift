import Foundation
import HealthKit

@MainActor
enum WorkoutEffortHealth {
    static let sessionKey = "WerkSessionID"
    static let retention = Duration.seconds(15 * 60)

    static func relate(_ score: Int, to workout: HKWorkout, in store: HKHealthStore) async {
        let type = HKQuantityType(.workoutEffortScore)
        #if os(iOS)
        // Existing installations may already share workouts but have never seen
        // the new permission. Ask only after Save, independently of the builder.
        if store.authorizationStatus(for: type) == .notDetermined {
            try? await store.requestAuthorization(toShare: [type], read: [type])
        }
        #endif
        guard store.authorizationStatus(for: type) == .sharingAuthorized else { return }
        let quantity = HKQuantity(unit: .appleEffortScore(), doubleValue: Double(EffortScale.clamp(score)))
        // A retry after relaunch must identify the same rating on either device.
        let sample = HKQuantitySample(type: type, quantity: quantity, start: workout.startDate, end: workout.endDate,
                                      metadata: [HKMetadataKeySyncIdentifier: "werk.effort.\(workout.uuid.uuidString)",
                                                 HKMetadataKeySyncVersion: 1])
        _ = try? await store.relateWorkoutEffortSample(sample, with: workout, activity: nil)
    }

    /// A delayed transfer may outlive the builder or the app. Never infer identity
    /// from times alone, even when there's only one strength workout in the window.
    static func watchWorkout(sessionID: String, in store: HKHealthStore) async -> HKWorkout? {
        let predicate = HKQuery.predicateForObjects(withMetadataKey: sessionKey, allowedValues: [sessionID])
        let query = HKSampleQueryDescriptor(predicates: [.workout(predicate)], sortDescriptors: [], limit: 2)
        guard let matches = try? await query.result(for: store), matches.count == 1,
              let workout = matches.first, workout.workoutActivityType == .traditionalStrengthTraining,
              workout.metadata?["WerkOrigin"] as? String == "watchOSLive",
              workout.metadata?[sessionKey] as? String == sessionID else { return nil }
        return workout
    }
}
