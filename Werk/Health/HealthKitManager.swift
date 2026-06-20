import Foundation
import HealthKit

/// Wraps HealthKit: request authorization, write completed workouts, read latest bodyweight.
/// All best-effort — failures are swallowed so Health never blocks training.
@MainActor
final class HealthKitManager: ObservableObject {
    static let shared = HealthKitManager()
    private let store = HKHealthStore()

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private var shareTypes: Set<HKSampleType> { [HKObjectType.workoutType()] }
    private var readTypes: Set<HKObjectType> {
        HKObjectType.quantityType(forIdentifier: .bodyMass).map { [$0] } ?? []
    }

    /// True once the user has allowed us to write workouts.
    var canShareWorkouts: Bool {
        isAvailable && store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        guard isAvailable else { return false }
        do {
            try await store.requestAuthorization(toShare: shareTypes, read: readTypes)
            return true
        } catch {
            return false
        }
    }

    /// Save a completed session as a strength-training workout (duration only — we don't estimate
    /// energy). No-op unless the workout timer was used and sharing is authorized.
    func save(session: WorkoutSession) async {
        guard canShareWorkouts, let start = session.startedAt, session.durationSeconds > 0 else { return }
        let end = start.addingTimeInterval(TimeInterval(session.durationSeconds))
        let config = HKWorkoutConfiguration()
        config.activityType = .traditionalStrengthTraining
        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
        do {
            try await builder.beginCollection(at: start)
            try await builder.endCollection(at: end)
            _ = try await builder.finishWorkout()
        } catch {
            // best-effort
        }
    }

    /// Most recent bodyweight from Health, in kilograms.
    func latestBodyweightKg() async -> Double? {
        guard isAvailable, let type = HKObjectType.quantityType(forIdentifier: .bodyMass) else { return nil }
        return await withCheckedContinuation { continuation in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
            let query = HKSampleQuery(sampleType: type, predicate: nil, limit: 1, sortDescriptors: [sort]) { _, samples, _ in
                let kg = (samples?.first as? HKQuantitySample)?.quantity.doubleValue(for: .gramUnit(with: .kilo))
                continuation.resume(returning: kg)
            }
            store.execute(query)
        }
    }
}
