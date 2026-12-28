import Foundation
import XCTest
@testable import Werk

final class WatchWorkoutSyncTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 783_456_789.125)
    private let id = UUID().uuidString

    private func snapshot() -> WatchWorkoutSnapshot {
        WatchWorkoutSnapshot(sessionID: id, workoutName: "Upper A", startedAt: start, isPaused: false,
            accumulatedPausedSeconds: 0, pausedAt: nil, exerciseIndex: 1, totalExercises: 6,
            exerciseName: "Incline Dumbbell Press", currentSetIndex: 2, totalSets: 4, targetWeightKg: 32.5,
            targetReps: 8, targetRIR: 2, isTimedExercise: false, restEndDate: start.addingTimeInterval(240),
            restTotalSeconds: 120, updatedAt: start.addingTimeInterval(155), setKey: "1.1.press", restID: "rest")
    }

    private func checkTransfer<T: WatchTransfer>(_ value: T, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(T.self, from: data), value, file: file, line: line)
        let payload = value.toTransferDictionary()
        XCTAssertEqual(payload.count, 1, file: file, line: line)
        XCTAssertTrue(payload.values.first is Data, file: file, line: line)
        XCTAssertEqual(T(transferDictionary: payload), value, file: file, line: line)
        XCTAssertNil(T(transferDictionary: [T.transferKey: Data([0xff])]), file: file, line: line)
        XCTAssertNil(T(transferDictionary: ["unknown.v2": data]), file: file, line: line)
    }

    func testSnapshotTransfer() throws {
        var value = snapshot()
        try checkTransfer(value)
        value.isPaused = true
        value.pausedAt = value.updatedAt
        value.accumulatedPausedSeconds = 15.5
        value.targetWeightKg = nil
        value.targetRIR = nil
        value.isTimedExercise = true
        try checkTransfer(value)
        let clear = WatchWorkoutClear(sessionID: id, updatedAt: start, save: false)
        try checkTransfer(clear)
        XCTAssertNil(WatchWorkoutSnapshot(transferDictionary: clear.toTransferDictionary()))
    }

    func testActionTransfers() throws {
        let actions: [WatchWorkoutAction] = [
            .logSet(sessionID: id, weightKg: 32.5, reps: 8), .logSet(sessionID: id, weightKg: nil, reps: nil),
            .pause(sessionID: id), .resume(sessionID: id), .endWorkout(sessionID: id), .discardWorkout(sessionID: id),
            .selectExercise(sessionID: id, delta: -1), .selectExercise(sessionID: id, delta: 1),
            .addRest(sessionID: id), .skipRest(sessionID: id), .watchRecordingStarted(sessionID: id),
            .watchRecordingEnded(sessionID: id, savedToHealth: true),
            .watchRecordingEnded(sessionID: id, savedToHealth: false),
            .liveMetrics(sessionID: id, heartRateBPM: 142.25, activeCaloriesKcal: 218.75),
            .liveMetrics(sessionID: id, heartRateBPM: nil, activeCaloriesKcal: nil), .requestSync
        ]
        for action in actions {
            try checkTransfer(action)
            try checkTransfer(WatchCommand(action: action, setKey: "1.1.press", restID: "rest"))
            XCTAssertEqual(action.sessionID, action == .requestSync ? nil : id)
        }
    }

    func testDelayedControlsAreScopedToTheOriginalSetAndRest() {
        var value = snapshot()
        let log = WatchCommand(action: .logSet(sessionID: id, weightKg: 32.5, reps: 8), setKey: value.setKey)
        let skip = WatchCommand(action: .skipRest(sessionID: id), restID: value.restID)
        XCTAssertTrue(log.applies(to: value))
        XCTAssertTrue(skip.applies(to: value))
        value.setKey = "1.2.press"
        value.restID = "new-rest"
        XCTAssertFalse(log.applies(to: value))
        XCTAssertFalse(skip.applies(to: value))
        XCTAssertFalse(WatchCommand(action: .endWorkout(sessionID: "other")).applies(to: value))
    }

    func testElapsedTime() {
        var value = snapshot()
        let now = start.addingTimeInterval(180)
        XCTAssertEqual(value.elapsedSeconds(at: now), 180)
        XCTAssertEqual(value.elapsedSeconds(at: start.addingTimeInterval(-10)), 0)
        value.accumulatedPausedSeconds = 12.5
        XCTAssertEqual(value.elapsedSeconds(at: now), 167.5)
        value.isPaused = true
        value.pausedAt = start.addingTimeInterval(150)
        XCTAssertEqual(value.elapsedSeconds(at: now), 137.5)
        XCTAssertEqual(value.elapsedSeconds(at: now.addingTimeInterval(500)), 137.5)
    }

    func testRestDeadlineAndPause() {
        var value = snapshot()
        XCTAssertEqual(value.remainingRestSeconds(at: start), 120)
        XCTAssertEqual(value.remainingRestSeconds(at: value.updatedAt), 85)
        XCTAssertTrue(value.isResting(at: value.updatedAt))
        XCTAssertEqual(value.remainingRestSeconds(at: start.addingTimeInterval(239.9)), 1)
        for offset in [240.0, 241.0] {
            let date = start.addingTimeInterval(offset)
            XCTAssertEqual(value.remainingRestSeconds(at: date), 0)
            XCTAssertFalse(value.isResting(at: date))
        }
        value.isPaused = true
        value.pausedAt = value.updatedAt
        XCTAssertEqual(value.remainingRestSeconds(at: start.addingTimeInterval(300)), 85)
        value.restEndDate = nil
        XCTAssertFalse(value.isResting(at: value.updatedAt))
    }

    func testReconciliation() {
        let older = snapshot()
        var newer = older
        newer.updatedAt.addTimeInterval(0.1)
        newer.currentSetIndex += 1
        XCTAssertEqual(WatchStateReconciler.reconcile(current: older, incoming: newer), newer)
        XCTAssertEqual(WatchStateReconciler.reconcile(current: newer, incoming: older), newer)
        XCTAssertEqual(WatchStateReconciler.reconcile(current: newer, incoming: nil), newer)
        XCTAssertEqual(WatchStateReconciler.reconcile(current: nil, incoming: older), older)
        XCTAssertNil(WatchStateReconciler.reconcile(current: nil, incoming: nil))
    }

    func testSessionRetryRequiresAnActiveWorkoutAndNoPendingOrLiveSession() {
        func retry(_ state: WatchSessionState, finishing: Bool = false, simulated: Bool = false,
                   live: Bool = false, settingUp: Bool = false, age: TimeInterval? = nil,
                   becameActive: Bool = false) -> Bool {
            state.shouldStartSession(isFinishing: finishing, simulated: simulated, hasLiveSession: live,
                                     setupInFlight: settingUp, lastAttempt: age.map { start.addingTimeInterval(-$0) },
                                     now: start, becameActive: becameActive)
        }

        XCTAssertFalse(retry(.idle, becameActive: true))
        XCTAssertFalse(retry(.ended, becameActive: true))
        for state in [WatchSessionState.running, .paused] {
            XCTAssertTrue(retry(state))
            XCTAssertFalse(retry(state, age: 9.9))
            XCTAssertTrue(retry(state, age: 10))
            XCTAssertTrue(retry(state, age: 1, becameActive: true))
            XCTAssertFalse(retry(state, finishing: true, becameActive: true))
            XCTAssertFalse(retry(state, simulated: true, becameActive: true))
            XCTAssertFalse(retry(state, live: true, becameActive: true))
            XCTAssertFalse(retry(state, settingUp: true, becameActive: true))
        }
    }

    func testFreshSyncCanJoinAnOlderWorkoutWithoutAcceptingStaleContext() {
        var value = snapshot()
        let now = value.updatedAt.addingTimeInterval(121)
        XCTAssertFalse(value.isFresh(paired: false, now: now))
        XCTAssertTrue(value.isFresh(paired: true, now: now))
        value.updatedAt = now.addingTimeInterval(-120)
        XCTAssertFalse(value.isFresh(paired: false, now: now))
        value.updatedAt = now.addingTimeInterval(-119)
        XCTAssertTrue(value.isFresh(paired: false, now: now))
        value.updatedAt = now
        XCTAssertTrue(value.isFresh(paired: false, now: now))
    }

    func testRestAlertSuppression() {
        XCTAssertNil(NotificationManager.restAlertDelay(seconds: 85, watchHandlesRestAlerts: true))
        XCTAssertEqual(NotificationManager.restAlertDelay(seconds: 85, watchHandlesRestAlerts: false), 85)
        XCTAssertEqual(NotificationManager.restAlertDelay(seconds: 0, watchHandlesRestAlerts: false), 1)
    }

    func testRecordingRetryAndDelayedReports() throws {
        var history = WatchRecordingHistory()
        let initial = WatchCommand(action: .watchRecordingStarted(sessionID: id), recordingDate: start)
        let failed = WatchCommand(action: .watchRecordingEnded(sessionID: id, savedToHealth: false),
                                  recordingDate: start.addingTimeInterval(1))
        let retry = WatchCommand(action: initial.action, recordingDate: start.addingTimeInterval(12))
        let saved = WatchCommand(action: .watchRecordingEnded(sessionID: id, savedToHealth: true),
                                 recordingDate: start.addingTimeInterval(60))
        try checkTransfer(retry)
        XCTAssertTrue(history.apply(initial, currentSessionID: id))
        XCTAssertTrue(history.isRecording(sessionID: id))
        XCTAssertFalse(history.isRecording(sessionID: "other"))
        XCTAssertTrue(history.apply(failed, currentSessionID: id))
        XCTAssertFalse(history.isRecording(sessionID: id))
        XCTAssertFalse(history.recordedSessionIDs.contains(id))
        XCTAssertFalse(history.apply(initial, currentSessionID: id))
        XCTAssertFalse(history.apply(retry, currentSessionID: "other"))
        XCTAssertTrue(history.apply(retry, currentSessionID: id))
        XCTAssertFalse(history.apply(failed, currentSessionID: id))
        XCTAssertTrue(history.isRecording(sessionID: id))
        XCTAssertTrue(history.apply(saved, currentSessionID: nil))
        XCTAssertFalse(history.isRecording(sessionID: id))
        XCTAssertTrue(history.recordedSessionIDs.contains(id))
    }

    func testPhoneSaveDecision() {
        let session = UUID()
        XCTAssertTrue(HealthKitManager.shouldSkipPhoneSave(sessionID: session,
            watchRecordedSessionIDs: [session.uuidString], hasOverlappingExternalOrWatchWorkout: false))
        XCTAssertTrue(HealthKitManager.shouldSkipPhoneSave(sessionID: session,
            watchRecordedSessionIDs: [], hasOverlappingExternalOrWatchWorkout: true))
        XCTAssertFalse(HealthKitManager.shouldSkipPhoneSave(sessionID: session,
            watchRecordedSessionIDs: [UUID().uuidString], hasOverlappingExternalOrWatchWorkout: false))
    }
}
