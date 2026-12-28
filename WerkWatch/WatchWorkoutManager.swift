import Combine
import Foundation
import HealthKit

@MainActor
final class WatchWorkoutManager: NSObject, ObservableObject {
    @Published private(set) var state: WatchSessionState = .idle
    @Published private(set) var heartRateBPM: Double?
    @Published private(set) var activeCaloriesKcal: Double = 0
    @Published private(set) var elapsedSeconds: TimeInterval = 0
    @Published private(set) var errorMessage: String?
    @Published private(set) var isFinishing = false
    @Published private(set) var isRecording = false
    @Published private var setup: Task<Void, Never>?

    var expectsRecording: Bool { state.isActive && !simulated && !isFinishing && setup == nil }

    var onRecordingStarted: (() -> Void)?
    var onRecordingEnded: ((Bool) -> Void)?
    var onMetrics: ((Double?, Double) -> Void)?

    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private(set) var startedAt = Date()
    private(set) var pausedAt: Date?
    private(set) var pausedSeconds: TimeInterval = 0
    private var ticker: Task<Void, Never>?
    private var configuration: HKWorkoutConfiguration?
    private var lastSetupAttempt: Date?
    private var saveOnEnd = true
    private var finalising = false
    private var finishingID: String?
    private var recentWorkouts: [String: HKWorkout] = [:]

    private var simulated: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
        #endif
    }

    func requestAuthorization() async -> Bool {
        if simulated { return true }
        guard HKHealthStore.isHealthDataAvailable() else {
            errorMessage = "Health is unavailable on this Watch."
            return false
        }
        let workout = HKObjectType.workoutType()
        let heart = HKQuantityType(.heartRate)
        let active = HKQuantityType(.activeEnergyBurned)
        let effort = HKQuantityType(.workoutEffortScore)
        do {
            try await store.requestAuthorization(toShare: [workout, heart, active, effort],
                read: [workout, heart, active, effort, HKQuantityType(.basalEnergyBurned)])
            guard !Task.isCancelled else { return false }
            guard store.authorizationStatus(for: workout) == .sharingAuthorized else {
                errorMessage = "Allow workout access in Health to save on Watch."
                return false
            }
            errorMessage = nil
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            errorMessage = error.localizedDescription
            return false
        }
    }

    func startWorkout(configuration: HKWorkoutConfiguration? = nil) {
        guard !isFinishing else { return }
        if state.isActive {
            ensureSessionActive()
            return
        }
        heartRateBPM = nil
        activeCaloriesKcal = 0
        errorMessage = nil
        elapsedSeconds = 0
        pausedAt = nil
        pausedSeconds = 0
        startedAt = Date()
        state = .running
        saveOnEnd = true
        startClock()
        self.configuration = configuration
        lastSetupAttempt = nil
        ensureSessionActive()
    }

    func ensureSessionActive(becameActive: Bool = false) {
        let now = Date()
        let live = session.map { ![HKWorkoutSessionState.ended, .stopped, .notStarted].contains($0.state) } ?? false
        guard state.shouldStartSession(isFinishing: isFinishing, simulated: simulated, hasLiveSession: live,
                                       setupInFlight: setup != nil, lastAttempt: lastSetupAttempt,
                                       now: now, becameActive: becameActive) else { return }
        if session != nil { discardCollection() }
        lastSetupAttempt = now
        setup = Task { @MainActor in
            defer { if !Task.isCancelled { setup = nil } }
            guard !Task.isCancelled, await requestAuthorization(), !isFinishing else { return }
            do {
                let config = configuration ?? HKWorkoutConfiguration()
                if configuration == nil {
                    config.activityType = .traditionalStrengthTraining
                    config.locationType = .indoor
                }
                let session = try HKWorkoutSession(healthStore: store, configuration: config)
                let builder = attach(session)
                session.prepare()
                session.startActivity(with: startedAt)
                try await builder.beginCollection(at: startedAt)
                guard session === self.session, !finalising else { return }
                try await builder.addMetadata(["WerkOrigin": "watchOSLive"])
                guard session === self.session, !finalising else { return }
                if state == .paused { session.pause() }
                errorMessage = nil
                isRecording = true
                onRecordingStarted?()
            } catch {
                guard !Task.isCancelled, !finalising else { return }
                errorMessage = error.localizedDescription
                discardCollection()
            }
        }
    }

    private func attach(_ session: HKWorkoutSession) -> HKLiveWorkoutBuilder {
        let builder = session.associatedWorkoutBuilder()
        self.session = session
        self.builder = builder
        configuration = session.workoutConfiguration
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: session.workoutConfiguration)
        session.delegate = self
        builder.delegate = self
        return builder
    }

    func recoverActiveSession() async {
        guard !simulated, !isFinishing, session == nil else { return }
        // A phone snapshot can arrive during launch, even before HealthKit requests recovery.
        // Supersede pending authorisation and keep new starts behind the same setup guard.
        setup?.cancel()
        let recovery = Task { @MainActor in
            defer { if !Task.isCancelled { setup = nil } }
            guard let recovered = try? await store.recoverActiveWorkoutSession(), !Task.isCancelled else { return }
            let builder = attach(recovered)
            let now = Date()
            startedAt = recovered.startDate ?? now
            pausedSeconds = max(0, now.timeIntervalSince(startedAt) - builder.elapsedTime(at: now))
            pausedAt = recovered.state == .paused ? now : nil
            state = pausedAt == nil ? .running : .paused
            // A phone clear can arrive while recovery is suspended. Honour its save/discard choice.
            if !isFinishing { saveOnEnd = true }
            errorMessage = nil
            isRecording = true
            updateClock(at: now)
            if !isFinishing { startClock() }
            onRecordingStarted?()
        }
        setup = recovery
        await recovery.value
    }

    private func startClock() {
        ticker?.cancel()
        guard state == .running else { return }
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.updateClock(at: Date())
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func updateClock(at date: Date) {
        elapsedSeconds = max(0, (pausedAt ?? date).timeIntervalSince(startedAt) - pausedSeconds)
    }

    func pause() {
        guard state == .running, !isFinishing else { return }
        setPaused(true, at: Date())
        session?.pause()
    }

    func resume() {
        guard state == .paused, !isFinishing else { return }
        setPaused(false, at: Date())
        session?.resume()
    }

    private func setPaused(_ paused: Bool, at date: Date) {
        if paused && state == .running {
            pausedAt = date
            state = .paused
            ticker?.cancel()
        } else if !paused, state == .paused, let start = pausedAt {
            pausedSeconds += max(0, date.timeIntervalSince(start))
            pausedAt = nil
            state = .running
            startClock()
        }
        updateClock(at: date)
    }

    func endWorkout(sessionID: String, save: Bool) {
        guard state.isActive, !isFinishing else { return }
        finishingID = sessionID
        isFinishing = true
        saveOnEnd = save
        ticker?.cancel()
        let end = Date()
        updateClock(at: end)
        Task { @MainActor in
            await setup?.value
            guard isFinishing, !finalising else { return }
            if let session { session.stopActivity(with: end) }
            else { complete(saved: false) }
        }
    }

    private func finalise(at date: Date) async {
        guard !finalising, let builder else { return }
        finalising = true
        isFinishing = true
        ticker?.cancel()
        var saved = false
        if saveOnEnd {
            do {
                // The phone may only have paired after collection started.
                if let finishingID {
                    try? await builder.addMetadata([WorkoutEffortHealth.sessionKey: finishingID])
                }
                try await builder.endCollection(at: date)
                // A locked watch may withhold the returned sample even on success.
                if let workout = try await builder.finishWorkout(), let id = finishingID {
                    recentWorkouts[id] = workout
                    Task {
                        try? await Task.sleep(for: WorkoutEffortHealth.retention)
                        recentWorkouts[id] = nil
                    }
                }
                saved = true
            } catch {
                errorMessage = error.localizedDescription
                builder.discardWorkout()
            }
        } else {
            builder.discardWorkout()
        }
        complete(saved: saved)
    }

    func applyEffort(_ effort: WatchEffort) {
        let workout = recentWorkouts.removeValue(forKey: effort.sessionID)
        guard !simulated, let score = effort.score else { return }
        Task {
            if let workout {
                await WorkoutEffortHealth.relate(score, to: workout, in: store)
            } else if let synced = await WorkoutEffortHealth.watchWorkout(sessionID: effort.sessionID, in: store) {
                await WorkoutEffortHealth.relate(score, to: synced, in: store)
            }
        }
    }

    private func discardCollection() {
        setup?.cancel()
        setup = nil
        builder?.discardWorkout()
        builder = nil
        session?.end()
        session = nil
        if isRecording {
            isRecording = false
            onRecordingEnded?(false)
        }
    }

    private func complete(saved: Bool) {
        finishingID = nil
        session?.end()
        session = nil
        builder = nil
        setup?.cancel()
        setup = nil
        state = .ended
        isRecording = false
        finalising = false
        isFinishing = false
        onRecordingEnded?(saved)
    }

    private func readMetrics(from id: ObjectIdentifier) {
        guard let builder, ObjectIdentifier(builder) == id else { return }
        if let heart = builder.statistics(for: HKQuantityType(.heartRate))?.mostRecentQuantity() {
            heartRateBPM = heart.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        }
        if let energy = builder.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity() {
            activeCaloriesKcal = energy.doubleValue(for: .kilocalorie())
        }
        onMetrics?(heartRateBPM, activeCaloriesKcal)
    }

    #if DEBUG
    func showDemo(resting: Bool, fresh: Bool = false) {
        pausedAt = nil
        pausedSeconds = 0
        elapsedSeconds = fresh ? 0 : 1458
        startedAt = Date().addingTimeInterval(-elapsedSeconds)
        state = .running
        heartRateBPM = resting ? 136 : 142
        activeCaloriesKcal = fresh ? 0 : resting ? 224 : 218
        if fresh { startClock() }
    }
    #endif
}

extension WatchWorkoutManager: HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        let id = ObjectIdentifier(workoutSession)
        Task { @MainActor in
            guard let session = self.session, ObjectIdentifier(session) == id else { return }
            switch toState {
            case .paused: self.setPaused(true, at: date)
            case .running where fromState == .paused: self.setPaused(false, at: date)
            case .stopped, .ended: await self.finalise(at: date)
            default: break
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        let id = ObjectIdentifier(workoutSession)
        let message = error.localizedDescription
        Task { @MainActor in
            guard let session = self.session, ObjectIdentifier(session) == id, !self.finalising else { return }
            self.errorMessage = message
            self.discardCollection()
            if self.isFinishing { self.complete(saved: false) }
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let id = ObjectIdentifier(workoutBuilder)
        Task { @MainActor in self.readMetrics(from: id) }
    }
}
