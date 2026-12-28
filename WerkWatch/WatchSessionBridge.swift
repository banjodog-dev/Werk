import Combine
import Foundation
import HealthKit
import WatchConnectivity
import WatchKit

@MainActor
final class WatchSessionBridge: NSObject, ObservableObject {
    static let shared = WatchSessionBridge()
    let manager = WatchWorkoutManager()

    @Published private(set) var snapshot: WatchWorkoutSnapshot?
    @Published private(set) var reachable = false
    @Published private(set) var pairedWorkout = false
    @Published private(set) var waitingForSet = false
    private var connection: WCSession?
    private var pending: [any WatchTransfer] = []
    struct Finish {
        let sessionID: String
        let paired: Bool
        let decision: EffortDecision
    }
    @Published private(set) var effortPrompt: Finish?
    private var finishing: Finish?
    private var earlyEffort: WatchEffort?
    private var answeredIDs = Set<String>()
    private var lastUpdate = Date.distantPast
    private var lastMetrics = Date.distantPast
    private var recordingID: String?
    private var dismissedID: String?
    private var nextWorkout: WatchWorkoutSnapshot?
    private var restAlert: Task<Void, Never>?
    private var standalone = false
    private(set) var demo = false
    private(set) var initialPage = 0

    override init() {
        super.init()
        manager.onRecordingStarted = { [weak self] in self?.reportRecording() }
        manager.onRecordingEnded = { [weak self] saved in
            guard let self else { return }
            if let id = self.recordingID {
                self.recordingID = nil
                self.send(.watchRecordingEnded(sessionID: id, savedToHealth: saved))
            }
            guard self.manager.state == .ended else { return }
            self.showEffortIfNeeded()
            if let next = self.nextWorkout {
                self.nextWorkout = nil
                self.receive(next)
            }
        }
        manager.onMetrics = { [weak self] heart, energy in
            guard let self, self.reachable, let id = self.recordingID,
                  Date().timeIntervalSince(self.lastMetrics) >= 5 else { return }
            self.lastMetrics = Date()
            self.send(.liveMetrics(sessionID: id, heartRateBPM: heart, activeCaloriesKcal: energy))
        }
    }

    func activate() {
        guard !demo, connection == nil, WCSession.isSupported() else { return }
        let session = WCSession.default
        connection = session
        session.delegate = self
        session.activate()
    }

    private func connected() {
        guard let connection, connection.activationState == .activated else {
            reachable = false
            return
        }
        reachable = connection.isReachable
        let queue = pending
        pending.removeAll()
        for command in queue { deliver(command) }
        decode(connection.receivedApplicationContext)
        requestSyncIfReachable()
    }

    private func requestSyncIfReachable() {
        guard let connection, connection.activationState == .activated, connection.isReachable else { return }
        if let recordingID, manager.isRecording { send(.watchRecordingStarted(sessionID: recordingID)) }
        send(.requestSync)
    }

    func handleAppActive() {
        guard !demo else { return }
        requestSyncIfReachable()
        if snapshot != nil, !manager.isFinishing { manager.ensureSessionActive(becameActive: true) }
    }

    func recoverActiveSession() async {
        guard !demo else { return }
        await manager.recoverActiveSession()
        guard !manager.isFinishing else { return }
        if !manager.isRecording {
            // A snapshot received during recovery may still need a fresh session.
            if snapshot != nil { manager.ensureSessionActive(becameActive: true) }
        } else if pairedWorkout, let snapshot {
            if snapshot.isPaused { manager.pause() } else { manager.resume() }
        } else {
            // Leave the placeholder replaceable when the phone syncs the actual workout.
            showPlaceholder(startedAt: manager.startedAt, pausedAt: manager.pausedAt,
                            pausedSeconds: manager.pausedSeconds)
        }
        requestSyncIfReachable()
    }

    private func send(_ action: WatchWorkoutAction) {
        guard !demo, connection != nil else { return }
        var command = WatchCommand(action: action)
        switch action {
        case .logSet, .selectExercise: command.setKey = snapshot?.setKey
        case .skipRest, .addRest: command.restID = snapshot?.restID
        case .watchRecordingStarted, .watchRecordingEnded: command.recordingDate = Date()
        default: break
        }
        deliver(command)
    }

    private func deliver(_ command: any WatchTransfer) {
        guard let connection, connection.activationState == .activated else {
            pending.append(command)
            return
        }
        if connection.isReachable {
            connection.sendMessage(command.toTransferDictionary(), replyHandler: nil,
                                   errorHandler: Self.retry(command))
        } else { queue(command) }
    }

    // WCSession invokes its error handler off the main actor. Only the Sendable
    // command crosses the actor boundary, never the property-list dictionary.
    nonisolated private static func retry(_ command: any WatchTransfer) -> @Sendable (Error) -> Void {
        { _ in Task { @MainActor in shared.queue(command) } }
    }

    private func queue(_ command: any WatchTransfer) {
        if let command = command as? WatchCommand {
            switch command.action {
            case .requestSync, .liveMetrics: return
            default: break
            }
        }
        guard let connection, connection.activationState == .activated else {
            pending.append(command)
            return
        }
        #if targetEnvironment(simulator)
        pending.append(command)
        #else
        connection.transferUserInfo(command.toTransferDictionary())
        #endif
    }

    private func reportRecording() {
        guard pairedWorkout, manager.isRecording, let id = snapshot?.sessionID, recordingID != id else { return }
        recordingID = id
        send(.watchRecordingStarted(sessionID: id))
    }

    func startStandalone() {
        guard snapshot == nil, !manager.isFinishing else { return }
        standalone = true
        start(configuration: nil)
    }

    func startFromPhone(_ configuration: HKWorkoutConfiguration) {
        guard !demo, !standalone else { return }
        activate()
        if !manager.isFinishing { start(configuration: configuration) }
        send(.requestSync)
    }

    private func start(configuration: HKWorkoutConfiguration?) {
        if snapshot == nil { showPlaceholder(startedAt: Date()) }
        #if DEBUG
        if demo { manager.showDemo(resting: false, fresh: true); return }
        #endif
        manager.startWorkout(configuration: configuration)
    }

    private func showPlaceholder(startedAt: Date, pausedAt: Date? = nil, pausedSeconds: TimeInterval = 0) {
        snapshot = WatchWorkoutSnapshot(sessionID: UUID().uuidString, workoutName: "Strength Workout",
            startedAt: startedAt, isPaused: pausedAt != nil, accumulatedPausedSeconds: pausedSeconds, pausedAt: pausedAt,
            exerciseIndex: 0, totalExercises: 1, exerciseName: "Strength Workout", currentSetIndex: 1,
            totalSets: 1, targetWeightKg: 0, targetReps: 8, targetRIR: nil, isTimedExercise: false,
            restEndDate: nil, restTotalSeconds: nil, updatedAt: Date())
    }

    private func receive(_ incoming: WatchWorkoutSnapshot) {
        guard !demo, !standalone, incoming.sessionID != dismissedID, incoming.updatedAt > lastUpdate,
              let next = WatchStateReconciler.reconcile(current: pairedWorkout ? snapshot : nil, incoming: incoming)
        else { return }
        guard next.isFresh(paired: pairedWorkout, now: Date()) else { return }
        // The phone can move to a new session before the previous builder has saved.
        // Keep their sensor samples and recording acknowledgements separate.
        if pairedWorkout && next.sessionID != snapshot?.sessionID { finish(save: true) }
        if manager.isFinishing {
            nextWorkout = WatchStateReconciler.reconcile(current: nextWorkout, incoming: next)
            return
        }
        lastUpdate = next.updatedAt
        pairedWorkout = true
        snapshot = next
        waitingForSet = false
        manager.startWorkout()
        if next.isPaused { manager.pause() } else { manager.resume() }
        reportRecording()
        scheduleRest()
    }

    private func receive(_ clear: WatchWorkoutClear) {
        guard !demo, !standalone, clear.updatedAt > lastUpdate else { return }
        lastUpdate = clear.updatedAt
        if let nextWorkout, nextWorkout.updatedAt <= clear.updatedAt { self.nextWorkout = nil }
        guard pairedWorkout, clear.sessionID == nil || clear.sessionID == snapshot?.sessionID else { return }
        finish(save: clear.save)
    }

    nonisolated private func decode(_ payload: [String: Any]) {
        if let state = WatchWorkoutSnapshot(transferDictionary: payload) {
            Task { @MainActor in self.receive(state) }
        } else if let clear = WatchWorkoutClear(transferDictionary: payload) {
            Task { @MainActor in self.receive(clear) }
        } else if let effort = WatchEffort(transferDictionary: payload) {
            Task { @MainActor in self.receive(effort) }
        }
    }

    func logSet(weight: Double?, reps: Int) {
        guard var state = snapshot, !state.isPaused, !waitingForSet, reps > 0 else { return }
        WKInterfaceDevice.current().play(.success)
        if pairedWorkout && !demo {
            waitingForSet = true
            send(.logSet(sessionID: state.sessionID, weightKg: weight, reps: reps))
            return
        }
        state.currentSetIndex += 1
        state.totalSets = max(state.totalSets, state.currentSetIndex)
        state.targetWeightKg = weight
        state.targetReps = reps
        state.restEndDate = Date().addingTimeInterval(120)
        state.restTotalSeconds = 120
        snapshot = state
        scheduleRest()
    }

    func togglePause() {
        guard var state = snapshot else { return }
        let now = Date()
        if state.isPaused {
            let duration = max(0, now.timeIntervalSince(state.pausedAt ?? now))
            state.accumulatedPausedSeconds += duration
            state.restEndDate = state.restEndDate?.addingTimeInterval(duration)
            state.pausedAt = nil
            manager.resume()
            if pairedWorkout { send(.resume(sessionID: state.sessionID)) }
        } else {
            state.pausedAt = now
            manager.pause()
            if pairedWorkout { send(.pause(sessionID: state.sessionID)) }
        }
        state.isPaused.toggle()
        snapshot = state
        scheduleRest()
    }

    func changeRest(skip: Bool) {
        guard var state = snapshot, !state.isPaused, state.isResting(at: Date()) else { return }
        if pairedWorkout { send(skip ? .skipRest(sessionID: state.sessionID) : .addRest(sessionID: state.sessionID)) }
        state.restEndDate = skip ? nil : state.restEndDate?.addingTimeInterval(15)
        state.restTotalSeconds = skip ? nil : (state.restTotalSeconds ?? 0) + 15
        snapshot = state
        scheduleRest()
    }

    private func scheduleRest() {
        restAlert?.cancel()
        guard let state = snapshot, !state.isPaused, let end = state.restEndDate, end > Date() else { return }
        restAlert = Task { @MainActor in
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
            guard !Task.isCancelled, self.snapshot?.restEndDate == end else { return }
            WKInterfaceDevice.current().play(.notification)
        }
    }

    func selectExercise(_ delta: Int) {
        guard let state = snapshot, pairedWorkout else { return }
        send(.selectExercise(sessionID: state.sessionID, delta: delta))
    }

    func end(save: Bool) {
        if let state = snapshot, pairedWorkout {
            send(save ? .endWorkout(sessionID: state.sessionID) : .discardWorkout(sessionID: state.sessionID))
        }
        finish(save: save, origin: .watch)
    }

    private func finish(save: Bool, origin: WatchEffort.Device = .phone) {
        guard let id = snapshot?.sessionID else { return }
        restAlert?.cancel()
        if pairedWorkout { dismissedID = id }
        finishing = save ? Finish(sessionID: id, paired: pairedWorkout,
                                  decision: EffortDecision(finishedOn: origin)) : nil
        if !save { earlyEffort = nil }
        manager.endWorkout(sessionID: id, save: save)
        snapshot = nil
        pairedWorkout = false
        standalone = false
        waitingForSet = false
    }

    // Called after finalisation, including the simulated finish with no HKWorkout.
    private func showEffortIfNeeded() {
        guard let finish = finishing else { return }
        finishing = nil
        if let effort = earlyEffort, effort.sessionID == finish.sessionID {
            earlyEffort = nil
            manager.applyEffort(effort)
        } else if finish.decision.shouldPrompt(on: .watch) {
            effortPrompt = finish
        }
    }

    func answerEffort(_ score: Int?) {
        guard let prompt = effortPrompt else { return }
        effortPrompt = nil
        answeredIDs.insert(prompt.sessionID)
        let effort = WatchEffort(sessionID: prompt.sessionID, score: score.map(EffortScale.clamp), origin: .watch)
        if !demo {
            manager.applyEffort(effort)
            if prompt.paired { deliver(effort) }
        }
    }

    private func receive(_ effort: WatchEffort) {
        guard !demo, effort.origin == .phone, answeredIDs.insert(effort.sessionID).inserted else { return }
        if effortPrompt?.sessionID == effort.sessionID { effortPrompt = nil }
        // Connectivity messages and the application-context clear can arrive in either order.
        if snapshot?.sessionID == effort.sessionID || finishing?.sessionID == effort.sessionID {
            earlyEffort = effort
        } else {
            manager.applyEffort(effort)
        }
    }

    #if DEBUG
    func configureDemo(_ argument: String) {
        demo = true
        guard argument != "--watch-demo-idle" else { return }
        let resting = argument == "--watch-demo-rest"
        initialPage = argument == "--watch-demo-controls" ? 1 : 0
        pairedWorkout = true
        reachable = true
        let now = Date()
        snapshot = WatchWorkoutSnapshot(sessionID: "demo", workoutName: "Upper A",
            startedAt: now.addingTimeInterval(-1458), isPaused: false, accumulatedPausedSeconds: 0,
            pausedAt: nil, exerciseIndex: 1, totalExercises: 6, exerciseName: "Incline Dumbbell Press",
            currentSetIndex: 2, totalSets: 4, targetWeightKg: 32.5, targetReps: 8, targetRIR: 2,
            isTimedExercise: false, restEndDate: resting ? now.addingTimeInterval(85) : nil,
            restTotalSeconds: resting ? 120 : nil, updatedAt: now)
        manager.showDemo(resting: resting)
        scheduleRest()
    }
    #endif
}

extension WatchSessionBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in self.connected() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.connected() }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        decode(applicationContext)
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        decode(message)
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        decode(userInfo)
    }
}
