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
