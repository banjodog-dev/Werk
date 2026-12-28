import Combine
import Foundation
import HealthKit

/// Wraps HealthKit: request authorization, write completed workouts, read latest bodyweight.
/// All best-effort — failures are swallowed so Health never blocks training.
@MainActor
final class HealthKitManager: ObservableObject {
    static let shared = HealthKitManager()
    private let store = HKHealthStore()

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private var shareTypes: Set<HKSampleType> { [HKObjectType.workoutType(), HKQuantityType(.workoutEffortScore)] }
    private var readTypes: Set<HKObjectType> {
        // Workout read access lets us see watch-recorded workouts, so we can skip/remove our own
        // duplicate. Reading is silently unauthorised for older grants until the user re-runs the
        // permission sheet (Settings → Review Health access).
        var types: Set<HKObjectType> = [HKObjectType.workoutType(), HKQuantityType(.workoutEffortScore)]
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

    func launchWatchWorkout() async {
        guard isAvailable else { return }
        if store.authorizationStatus(for: HKObjectType.workoutType()) == .notDetermined {
            await requestAuthorization()
        }
        let config = HKWorkoutConfiguration()
        config.activityType = .traditionalStrengthTraining
        config.locationType = .indoor
        await withCheckedContinuation { continuation in
            store.startWatchApp(with: config) { _, _ in continuation.resume() }
        }
    }

    nonisolated static func shouldSkipPhoneSave(sessionID: UUID, watchRecordedSessionIDs: Set<String>,
                                                hasOverlappingExternalOrWatchWorkout: Bool) -> Bool {
        watchRecordedSessionIDs.contains(sessionID.uuidString) || hasOverlappingExternalOrWatchWorkout
    }

    // A Watch can acknowledge collection before its builder finishes. Keep the
    // phone fallback available until Health confirms the recording was saved.
    private var pendingSaves: [String: WorkoutSession] = [:]

    private enum EffortTarget {
        case phone(HKWorkout)
        case watch

        var watchRecorded: Bool {
            if case .watch = self { return true }
            return false
        }
    }
    private var effortTargets: [String: EffortTarget] = [:]

    private func remember(_ target: EffortTarget, for session: WorkoutSession) {
        guard let id = session.watchSessionID?.uuidString else { return }
        effortTargets[id] = target
        applyEffort(for: session)
        guard !session.effortAnswered else { return }
        Task {
            try? await Task.sleep(for: WorkoutEffortHealth.retention)
            effortTargets[id] = nil
        }
    }

    // Either the answer or the builder can arrive first. Consume the destination
    // synchronously, before any HealthKit suspension or connectivity callback.
    func applyEffort(for session: WorkoutSession) {
        guard session.effortAnswered, let id = session.watchSessionID?.uuidString,
              let target = effortTargets.removeValue(forKey: id), savesWorkouts,
              let score = session.effortScore else { return }
        let bridge = PhoneWatchBridge.shared
        let write = session.effortDecision.phoneWrite(watchRecorded: target.watchRecorded,
                                                      watchReachable: bridge.isWatchReachable)
        switch write {
        case .none: return
        case .local:
            guard case .phone(let workout) = target else { return }
            Task { await WorkoutEffortHealth.relate(score, to: workout, in: store) }
        case .relay, .fallback:
            guard let start = session.startedAt, let end = session.endedAt else { return }
            let effort = WatchEffort(sessionID: id, score: score, origin: .phone)
            if write == .relay {
                bridge.relayEffort(effort) { self.fallback(effort, start: start, end: end) }
            } else {
                fallback(effort, start: start, end: end)
            }
        }
    }

    private func fallback(_ effort: WatchEffort, start: Date, end: Date) {
        guard let score = effort.score else { return }
        Task {
            if let workout = await WorkoutEffortHealth.watchWorkout(sessionID: effort.sessionID, in: store),
               workout.startDate < end, workout.endDate > start {
                await WorkoutEffortHealth.relate(score, to: workout, in: store)
            } else {
                // The Watch may still be finishing or Health may not have synced yet.
                PhoneWatchBridge.shared.queueEffort(effort)
            }
        }
    }

    func recordingEnded(sessionID: String, saved: Bool) {
        let pending = pendingSaves.removeValue(forKey: sessionID)
        if saved {
            // A late report can supersede a duration-only save while the picker is open.
            if effortTargets[sessionID] != nil { effortTargets[sessionID] = .watch }
            return
        }
        guard let session = pending else { return }
        effortTargets[sessionID] = nil
        Task { await save(session: session) }
    }

    private func deferToWatch(_ session: WorkoutSession, id: UUID) {
        if PhoneWatchBridge.shared.isRecording(sessionID: id.uuidString) {
            pendingSaves[id.uuidString] = session
        }
        remember(.watch, for: session)
    }

    /// Save a completed session as a strength-training workout (duration only — we don't estimate
    /// energy). No-op unless the workout timer was used and sharing is authorized. Skipped when the
    /// user disabled it, or when another source (their watch) already recorded the same window —
    /// the watch version wins, it has real heart-rate/energy data.
    func save(session: WorkoutSession) async {
        guard savesWorkouts, let start = session.startedAt else { return }
        let bridge = PhoneWatchBridge.shared
        if let id = session.watchSessionID, bridge.didWatchRecord(sessionID: id.uuidString) {
            deferToWatch(session, id: id)
            return
        }
        guard canShareWorkouts, session.durationSeconds > 0 else { return }
        let end = session.endedAt ?? start.addingTimeInterval(TimeInterval(session.durationSeconds))
        let pauseEvents = Self.pauseEvents(for: session)
        let overlapping = await strengthWorkouts(overlapping: start, end)
        let hasOverlap = overlapping.contains { !$0.isPhoneDurationOnly && $0.startDate < end && $0.endDate > start }
        if let id = session.watchSessionID {
            guard !Self.shouldSkipPhoneSave(sessionID: id, watchRecordedSessionIDs: bridge.watchRecordedSessionIDs,
                                            hasOverlappingExternalOrWatchWorkout: hasOverlap) else {
                if bridge.didWatchRecord(sessionID: id.uuidString) {
                    deferToWatch(session, id: id)
                } else if overlapping.contains(where: {
                    $0.isWatchRecording && $0.metadata?[WorkoutEffortHealth.sessionKey] as? String == id.uuidString
                }) {
                    remember(.watch, for: session)
                }
                return
            }
        } else if hasOverlap { return }
        let config = HKWorkoutConfiguration()
        config.activityType = .traditionalStrengthTraining
        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
        do {
            try await builder.beginCollection(at: start)
            try await builder.addMetadata(["WerkOrigin": "iOSDurationOnly"])
            if !pauseEvents.isEmpty { try await builder.addWorkoutEvents(pauseEvents) }
            try await builder.endCollection(at: end)
            if let id = session.watchSessionID, bridge.didWatchRecord(sessionID: id.uuidString) {
                deferToWatch(session, id: id)
                builder.discardWorkout()
                return
            }
            if let workout = try await builder.finishWorkout() {
                if let id = session.watchSessionID, bridge.didWatchRecord(sessionID: id.uuidString) {
                    remember(.watch, for: session)
                } else {
                    remember(.phone(workout), for: session)
                }
            }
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
        let others = all.filter { $0.isWatchOrExternal }
        guard !others.isEmpty else { return }
        for mine in all where mine.isPhoneDurationOnly {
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
    var isWatchRecording: Bool {
        metadata?["WerkOrigin"] as? String == "watchOSLive"
            || device?.model?.localizedCaseInsensitiveContains("Watch") == true
            || sourceRevision.source.bundleIdentifier == "com.banjodog.werk.watchkitapp"
    }

    // Only delete positively identified phone writes. Older untagged Werk records
    // are ambiguous, so neither delete them nor use them to justify a deletion.
    var isPhoneDurationOnly: Bool {
        !isWatchRecording && sourceRevision.source.bundleIdentifier == Bundle.main.bundleIdentifier
            && metadata?["WerkOrigin"] as? String == "iOSDurationOnly"
    }

    var isWatchOrExternal: Bool {
        isWatchRecording || sourceRevision.source.bundleIdentifier != Bundle.main.bundleIdentifier
    }
}
