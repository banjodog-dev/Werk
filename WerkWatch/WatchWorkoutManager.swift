import Combine
import Foundation
import HealthKit

enum WatchSessionState: Sendable {
    case idle, running, paused, ended
}

@MainActor
final class WatchWorkoutManager: NSObject, ObservableObject {
    @Published private(set) var state: WatchSessionState = .idle
    @Published private(set) var heartRateBPM: Double?
    @Published private(set) var activeCaloriesKcal: Double = 0
    @Published private(set) var elapsedSeconds: TimeInterval = 0
    @Published private(set) var errorMessage: String?
    @Published private(set) var isFinishing = false

    var onRecordingStarted: (() -> Void)?
    var onRecordingEnded: ((Bool) -> Void)?
    var onMetrics: ((Double?, Double) -> Void)?
    private(set) var isRecording = false

    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var startedAt = Date()
    private var pausedAt: Date?
    private var pausedSeconds: TimeInterval = 0
    private var ticker: Task<Void, Never>?
    private var setup: Task<Void, Never>?
    private var saveOnEnd = true
    private var finalising = false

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
        do {
            try await store.requestAuthorization(toShare: [workout, heart, active],
                read: [workout, heart, active, HKQuantityType(.basalEnergyBurned)])
            guard store.authorizationStatus(for: workout) == .sharingAuthorized else {
                errorMessage = "Allow workout access in Health to save on Watch."
                return false
            }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func startWorkout(configuration: HKWorkoutConfiguration? = nil) {
        guard (state == .idle || state == .ended), !isFinishing else { return }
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
        guard !simulated else { return }
        let config = configuration ?? HKWorkoutConfiguration()
        if configuration == nil {
            config.activityType = .traditionalStrengthTraining
            config.locationType = .indoor
        }
        setup = Task { @MainActor in
            let authorised = await requestAuthorization()
            guard authorised, !isFinishing else { return }
            do {
                let session = try HKWorkoutSession(healthStore: store, configuration: config)
                let builder = session.associatedWorkoutBuilder()
                self.session = session
                self.builder = builder
                builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
                session.delegate = self
                builder.delegate = self
                session.startActivity(with: startedAt)
                try await builder.beginCollection(at: startedAt)
                try await builder.addMetadata(["WerkOrigin": "watchOSLive"])
                guard session === self.session else { return }
                if state == .paused { session.pause() }
                isRecording = true
                onRecordingStarted?()
            } catch {
                errorMessage = error.localizedDescription
                discardCollection()
            }
        }
    }

    private func startClock() {
        ticker?.cancel()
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

    func endWorkout(save: Bool = true) {
        guard state == .running || state == .paused, !isFinishing else { return }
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
                try await builder.endCollection(at: date)
                // A locked watch may withhold the returned sample even on success.
                _ = try await builder.finishWorkout()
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

    private func discardCollection() {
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
        session?.end()
        session = nil
        builder = nil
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
