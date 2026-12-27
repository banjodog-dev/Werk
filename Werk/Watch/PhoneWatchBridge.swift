import Combine
import Foundation
import WatchConnectivity

@MainActor
final class PhoneWatchBridge: NSObject, ObservableObject {
    static let shared = PhoneWatchBridge()

    @Published private(set) var isWatchReachable = false
    @Published private(set) var liveHeartRateBPM: Double?
    @Published private(set) var liveActiveCaloriesKcal: Double?
    @Published private(set) var watchRecordedSessionIDs = Set<String>()
    var onAction: ((WatchWorkoutAction) -> Void)?

    private var connection: WCSession?
    private var snapshot: WatchWorkoutSnapshot?
    private var clear: WatchWorkoutClear?
    private var handled = [UUID]()
    private var finishedRecordings = Set<String>()

    func activate() {
        guard connection == nil, WCSession.isSupported() else { return }
        let session = WCSession.default
        connection = session
        session.delegate = self
        session.activate()
    }

    func didWatchRecord(sessionID: String) -> Bool {
        watchRecordedSessionIDs.contains(sessionID)
    }

    func isRecording(sessionID: String) -> Bool {
        didWatchRecord(sessionID: sessionID) && !finishedRecordings.contains(sessionID)
    }

    func startWatchWorkout(snapshot: WatchWorkoutSnapshot) {
        pushSnapshot(snapshot)
        Task { await HealthKitManager.shared.launchWatchWorkout() }
    }

    func pushSnapshot(_ snapshot: WatchWorkoutSnapshot?, save: Bool = true) {
        if self.snapshot?.sessionID != snapshot?.sessionID {
            liveHeartRateBPM = nil
            liveActiveCaloriesKcal = nil
        }
        if snapshot == nil {
            clear = WatchWorkoutClear(sessionID: self.snapshot?.sessionID, updatedAt: Date(), save: save)
        } else {
            clear = nil
        }
        self.snapshot = snapshot
        transmit()
    }

    private func transmit() {
        guard let connection, connection.activationState == .activated,
              connection.isPaired, connection.isWatchAppInstalled,
              let payload = snapshot?.toTransferDictionary() ?? clear?.toTransferDictionary(),
              !payload.isEmpty else { return }
        try? connection.updateApplicationContext(payload)
        if connection.isReachable { connection.sendMessage(payload, replyHandler: nil) }
    }

    private func refreshConnection() {
        guard let connection, connection.activationState == .activated else {
            isWatchReachable = false
            return
        }
        isWatchReachable = connection.isReachable
        // If the app relaunched before the Watch received a discard, retain that decision.
        if snapshot == nil, clear?.sessionID == nil,
           let previous = WatchWorkoutClear(transferDictionary: connection.applicationContext) {
            clear = previous
        }
        transmit()
    }

    private func receive(_ command: WatchCommand) {
        guard !handled.contains(command.id) else { return }
        handled.append(command.id)
        if handled.count > 128 { handled.removeFirst() }
        let action = command.action
        switch action {
        case .watchRecordingStarted(let id):
            guard !finishedRecordings.contains(id) else { return }
            watchRecordedSessionIDs.insert(id)
        case .watchRecordingEnded(let id, let saved):
            finishedRecordings.insert(id)
            if saved { watchRecordedSessionIDs.insert(id) }
            else { watchRecordedSessionIDs.remove(id) }
            HealthKitManager.shared.recordingEnded(sessionID: id, saved: saved)
        case .requestSync:
            if snapshot == nil { transmit() }
        case .liveMetrics(let id, let heart, let energy):
            guard snapshot?.sessionID == id else { return }
            liveHeartRateBPM = heart
            liveActiveCaloriesKcal = energy
            return
        default:
            guard let snapshot, command.applies(to: snapshot) else {
                transmit()
                return
            }
        }
        onAction?(action)
    }

    nonisolated private func decode(_ dictionary: [String: Any]) {
        guard let command = WatchCommand(transferDictionary: dictionary)
            ?? WatchWorkoutAction(transferDictionary: dictionary).map({ WatchCommand(action: $0) }) else { return }
        Task { @MainActor in self.receive(command) }
    }
}

extension PhoneWatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in self.refreshConnection() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.refreshConnection() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.refreshConnection() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor in self.isWatchReachable = false }
    }

    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        decode(message)
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        decode(userInfo)
    }
}
