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
        // Workout read access lets us see watch-recorded workouts, so we can skip/remove our own
        // duplicate. Reading is silently unauthorised for older grants until the user re-runs the
        // permission sheet (Settings → Review Health access).
        var types: Set<HKObjectType> = [HKObjectType.workoutType()]
        if let mass = HKObjectType.quantityType(forIdentifier: .bodyMass) { types.insert(mass) }
        return types
    }

    /// True once the user has allowed us to write workouts.
    var canShareWorkouts: Bool {
        isAvailable && store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized
    }

    /// User preference: mirror completed sessions into Health at all. Defaults on; the Settings
    /// toggle exists for athletes whose watch always records the workout anyway.
    static let savesWorkoutsKey = "healthSavesWorkouts"
    var savesWorkouts: Bool {
        UserDefaults.standard.object(forKey: Self.savesWorkoutsKey) as? Bool ?? true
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
    /// energy). No-op unless the workout timer was used and sharing is authorized. Skipped when the
    /// user disabled it, or when another source (their watch) already recorded the same window —
    /// the watch version wins, it has real heart-rate/energy data.
    func save(session: WorkoutSession) async {
        guard savesWorkouts, canShareWorkouts,
              let start = session.startedAt, session.durationSeconds > 0 else { return }
        let end = session.endedAt ?? start.addingTimeInterval(TimeInterval(session.durationSeconds))
        let pauseEvents = Self.pauseEvents(for: session)
        let overlapping = await strengthWorkouts(overlapping: start, end)
        guard !overlapping.contains(where: { !$0.isFromThisApp }) else { return }
        let config = HKWorkoutConfiguration()
        config.activityType = .traditionalStrengthTraining
        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
        do {
            try await builder.beginCollection(at: start)
            if !pauseEvents.isEmpty { try await builder.addWorkoutEvents(pauseEvents) }
            try await builder.endCollection(at: end)
            _ = try await builder.finishWorkout()
        } catch {
            // best-effort
        }
    }

    static func pauseEvents(for session: WorkoutSession) -> [HKWorkoutEvent] {
        session.pauseIntervals.flatMap { interval in
            [HKWorkoutEvent(type: .pause, dateInterval: DateInterval(start: interval.start, duration: 0), metadata: nil),
             HKWorkoutEvent(type: .resume, dateInterval: DateInterval(start: interval.end, duration: 0), metadata: nil)]
        }
    }

    /// Delete Werk-written workouts that duplicate one from another source (usually the watch).
    /// The watch workout typically syncs to the phone only AFTER we've saved ours — it's often
    /// still running when the athlete taps Finish here — so the save-time check above can't catch
    /// it. Run on app activation; best-effort like everything else in this file.
    func removeWorkoutsDuplicatedByOtherSources() async {
        guard canShareWorkouts else { return }
        let now = Date()
        let all = await strengthWorkouts(overlapping: now.addingTimeInterval(-7 * 24 * 3600), now)
        let others = all.filter { !$0.isFromThisApp }
        guard !others.isEmpty else { return }
        for mine in all where mine.isFromThisApp {
            if others.contains(where: { $0.startDate < mine.endDate && $0.endDate > mine.startDate }) {
                try? await store.delete(mine)
            }
        }
    }

    /// Strength workouts whose time range overlaps [start, end]. Without workout read access this
    /// only ever returns our own writes (HealthKit hides the rest, no error) — the duplicate logic
    /// degrades to doing nothing rather than misfiring.
    private func strengthWorkouts(overlapping start: Date, _ end: Date) async -> [HKWorkout] {
        await withCheckedContinuation { continuation in
            let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
            let query = HKSampleQuery(sampleType: .workoutType(), predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, _ in
                let strength: Set<HKWorkoutActivityType> = [.traditionalStrengthTraining, .functionalStrengthTraining]
                let workouts = (samples as? [HKWorkout])?.filter { strength.contains($0.workoutActivityType) } ?? []
                continuation.resume(returning: workouts)
            }
            store.execute(query)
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

private extension HKWorkout {
    var isFromThisApp: Bool {
        sourceRevision.source.bundleIdentifier == Bundle.main.bundleIdentifier
    }
}
