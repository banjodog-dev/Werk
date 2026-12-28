import Foundation

enum WatchSessionState: Sendable {
    case idle, running, paused, ended

    var isActive: Bool { self == .running || self == .paused }

    func shouldStartSession(isFinishing: Bool, simulated: Bool, hasLiveSession: Bool,
                            setupInFlight: Bool, lastAttempt: Date?, now: Date, becameActive: Bool) -> Bool {
        guard isActive, !isFinishing, !simulated, !hasLiveSession, !setupInFlight else { return false }
        guard !becameActive, let lastAttempt else { return true }
        return now.timeIntervalSince(lastAttempt) >= 10
    }
}

/// Only property-list Data crosses WatchConnectivity. The version is part of the key so
/// an unknown payload (or a failed decode) can never be interpreted as an idle message.
protocol WatchTransfer: Codable, Equatable, Sendable {
    static var transferKey: String { get }
}

extension WatchTransfer {
    func toTransferDictionary() -> [String: Any] {
        guard let data = try? JSONEncoder().encode(self) else { return [:] }
        return [Self.transferKey: data]
    }

    init?(transferDictionary: [String: Any]) {
        guard let data = transferDictionary[Self.transferKey] as? Data,
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = value
    }
}

enum EffortScale {
    static func clamp(_ score: Int) -> Int { min(10, max(1, score)) }

    static func label(for score: Int) -> String {
        switch clamp(score) {
        case 1...3: "Easy"
        case 4...6: "Moderate"
        case 7...8: "Hard"
        default: "All Out"
        }
    }
}

struct WatchEffort: WatchTransfer {
    enum Device: String, Codable, Sendable { case phone, watch }

    static let transferKey = "werk.effort.v1"
    let sessionID: String
    let score: Int?   // nil is an explicit skip
    let origin: Device
}

/// The device that ends training asks the question. The device that saved the
/// workout owns the Health write, even when the answer arrives first.
struct EffortDecision: Equatable, Sendable {
    enum PhoneWrite { case none, local, relay, fallback }

    let finishedOn: WatchEffort.Device
    var answered = false
    var score: Int?

    func shouldPrompt(on device: WatchEffort.Device) -> Bool {
        !answered && finishedOn == device
    }

    func receiving(_ effort: WatchEffort, on device: WatchEffort.Device, sessionID: String) -> Self? {
        guard !answered, effort.sessionID == sessionID, effort.origin != device else { return nil }
        return Self(finishedOn: effort.origin, answered: true, score: effort.score.map(EffortScale.clamp))
    }

    func phoneWrite(watchRecorded: Bool, watchReachable: Bool) -> PhoneWrite {
        guard answered, score != nil else { return .none }
        guard watchRecorded else { return .local }
        guard finishedOn == .phone else { return .none } // Watch already handled its own answer
        return watchReachable ? .relay : .fallback
    }
}

struct WatchWorkoutSnapshot: WatchTransfer {
    static let transferKey = "werk.snapshot.v1"

    var sessionID: String
    var workoutName: String
    var startedAt: Date
    var isPaused: Bool
    var accumulatedPausedSeconds: TimeInterval
    var pausedAt: Date?
    var exerciseIndex: Int
    var totalExercises: Int
    var exerciseName: String
    var currentSetIndex: Int
    var totalSets: Int
    var targetWeightKg: Double?
    var targetReps: Int?
    var targetRIR: Int?
    var isTimedExercise: Bool
    var restEndDate: Date?
    var restTotalSeconds: Int?
    var updatedAt: Date

    // Stable across edits and exercise reordering. Delayed controls must still refer to
    // the row or countdown the wearer was looking at when they tapped.
    var setKey: String? = nil
    var restID: String? = nil

    private func clock(at now: Date) -> Date {
        isPaused ? min(now, pausedAt ?? updatedAt) : now
    }

    func elapsedSeconds(at now: Date) -> TimeInterval {
        max(0, clock(at: now).timeIntervalSince(startedAt) - accumulatedPausedSeconds)
    }

    func remainingRestSeconds(at now: Date) -> Int {
        guard let restEndDate else { return 0 }
        let seconds = ceil(restEndDate.timeIntervalSince(clock(at: now)))
        return Int(exactly: min(max(0, seconds), Double(restTotalSeconds ?? Int.max))) ?? 0
    }

    func isResting(at now: Date) -> Bool { remainingRestSeconds(at: now) > 0 }

    // Application context survives a relaunch. Only join a recently confirmed workout.
    func isFresh(paired: Bool, now: Date) -> Bool {
        paired || abs(updatedAt.timeIntervalSince(now)) < 120
    }
}

enum WatchWorkoutAction: WatchTransfer {
    static let transferKey = "werk.action.v1"

    case logSet(sessionID: String, weightKg: Double?, reps: Int?)
    case pause(sessionID: String)
    case resume(sessionID: String)
    case endWorkout(sessionID: String)
    case discardWorkout(sessionID: String)
    case selectExercise(sessionID: String, delta: Int)
    case addRest(sessionID: String)
    case skipRest(sessionID: String)
    case watchRecordingStarted(sessionID: String)
    case watchRecordingEnded(sessionID: String, savedToHealth: Bool)
    case liveMetrics(sessionID: String, heartRateBPM: Double?, activeCaloriesKcal: Double?)
    case requestSync

    var sessionID: String? {
        switch self {
        case .logSet(let id, _, _), .pause(let id), .resume(let id), .endWorkout(let id),
             .discardWorkout(let id), .selectExercise(let id, _), .addRest(let id), .skipRest(let id),
             .watchRecordingStarted(let id), .watchRecordingEnded(let id, _), .liveMetrics(let id, _, _):
            id
        case .requestSync: nil
        }
    }
}

/// Keep the same ID on a failed message's queued retry.
struct WatchCommand: WatchTransfer {
    static let transferKey = "werk.command.v1"
    var id = UUID()
    let action: WatchWorkoutAction
    var setKey: String?
    var restID: String?
    // Optional for compatibility with queued commands from older Watch builds.
    var recordingDate: Date?

    func applies(to snapshot: WatchWorkoutSnapshot) -> Bool {
        action.sessionID == snapshot.sessionID
            && (setKey == nil || setKey == snapshot.setKey)
            && (restID == nil || restID == snapshot.restID)
    }
}

/// A failed collection can restart for the same workout. Keep delayed reports from an
/// earlier attempt from changing who saves the workout or delivers rest alerts.
struct WatchRecordingHistory {
    private(set) var recordedSessionIDs = Set<String>()
    private var finished = Set<String>()
    private var lastUpdate: [String: Date] = [:]

    func isRecording(sessionID: String) -> Bool {
        recordedSessionIDs.contains(sessionID) && !finished.contains(sessionID)
    }

    mutating func apply(_ command: WatchCommand, currentSessionID: String?) -> Bool {
        guard let id = command.action.sessionID else { return false }
        if let previous = lastUpdate[id], (command.recordingDate ?? .distantPast) <= previous { return false }
        switch command.action {
        case .watchRecordingStarted:
            if finished.contains(id) {
                guard command.recordingDate != nil, currentSessionID == id, !recordedSessionIDs.contains(id)
                else { return false }
                finished.remove(id)
            }
            recordedSessionIDs.insert(id)
        case .watchRecordingEnded(_, let saved):
            finished.insert(id)
            if saved { recordedSessionIDs.insert(id) }
            else { recordedSessionIDs.remove(id) }
        default: return false
        }
        lastUpdate[id] = command.recordingDate
        return true
    }
}

struct WatchWorkoutClear: WatchTransfer {
    static let transferKey = "werk.clear.v1"
    let sessionID: String?
    let updatedAt: Date
    let save: Bool
}

enum WatchStateReconciler {
    static func reconcile(current: WatchWorkoutSnapshot?, incoming: WatchWorkoutSnapshot?) -> WatchWorkoutSnapshot? {
        guard let incoming else { return current }
        guard let current else { return incoming }
        return incoming.updatedAt > current.updatedAt ? incoming : current
    }
}
