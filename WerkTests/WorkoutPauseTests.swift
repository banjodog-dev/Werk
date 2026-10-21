import XCTest
import SwiftData
import HealthKit
@testable import Werk

@MainActor
final class WorkoutPauseTests: XCTestCase {
    private func makeContext() throws -> ModelContext {
        let schema = Schema([TrainingProfile.self, Programme.self, TrainingDay.self,
                             ExercisePrescription.self, WorkoutSession.self, SetLog.self])
        return ModelContext(try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ]))
    }

    private func session(in context: ModelContext, start: Date) -> WorkoutSession {
        let session = WorkoutSession()
        session.startedAt = start
        session.programmeID = "pause-test"
        session.dayIndex = 2
        let log = SetLog()
        log.exerciseName = "Row"; log.actualReps = 10; log.actualLoad = 40
        log.completed = true; log.session = session
        session.setLogs = [log]
        context.insert(session)
        return session
    }

    func testRepeatedPausesExcludeBreaksAndKeepWorkoutIdentityAndSets() throws {
        let context = try makeContext()
        let start = Date(timeIntervalSince1970: 1_000_000)
        let session = session(in: context, start: start)
        let id = WorkoutFlow.workoutID(for: session)
        WorkoutService.pause(session, context: context, now: start.addingTimeInterval(60))
        WorkoutService.pause(session, context: context, now: start.addingTimeInterval(90))
        XCTAssertEqual(session.elapsedSeconds(at: start.addingTimeInterval(600)), 60)
        WorkoutService.resume(session, context: context, now: start.addingTimeInterval(180))
        WorkoutService.resume(session, context: context, now: start.addingTimeInterval(200))
        XCTAssertEqual(session.pauseIntervals.count, 1)
        XCTAssertEqual(session.elapsedSeconds(at: start.addingTimeInterval(240)), 120)
        WorkoutService.pause(session, context: context, now: start.addingTimeInterval(240))
        WorkoutService.resume(session, context: context, now: start.addingTimeInterval(300))
        XCTAssertEqual(session.elapsedSeconds(at: start.addingTimeInterval(330)), 150)
        XCTAssertEqual(session.pauseIntervals.map(\.duration), [120, 60])
        XCTAssertEqual(WorkoutFlow.workoutID(for: session), id)
        XCTAssertTrue(session.sortedLogs[0].completed)
        XCTAssertEqual(session.sortedLogs[0].actualLoad, 40)
    }

    func testPauseAndResumeIgnoreUnstartedCompletedAndSkippedSessions() throws {
        let context = try makeContext()
        let session = WorkoutSession(); context.insert(session)
        WorkoutService.pause(session, context: context)
        WorkoutService.resume(session, context: context)
        XCTAssertNil(session.pausedAt); XCTAssertNil(session.startedAt)
        session.startedAt = Date()
        session.isComplete = true
        WorkoutService.pause(session, context: context)
        XCTAssertNil(session.pausedAt)
        session.isComplete = false; session.isSkipped = true
        WorkoutService.pause(session, context: context)
        XCTAssertNil(session.pausedAt)
        session.pausedAt = Date()
        WorkoutService.resume(session, context: context)
        XCTAssertNotNil(session.pausedAt)
        XCTAssertTrue(session.pauseIntervals.isEmpty)
    }

    func testFinishingWhilePausedRecordsActiveDurationForRegularTravelAndBonus() throws {
        for kind in ["regular", "travel", "bonus"] {
            let context = try makeContext()
            let programme = Programme(); programme.uuid = "pause-test"; context.insert(programme)
            let day = TrainingDay(); day.programme = programme; day.dayIndex = 2
            programme.days = [day]
            let start = Date().addingTimeInterval(-900)
            let session = session(in: context, start: start)
            session.isTravel = kind == "travel"; session.isBonus = kind == "bonus"
            WorkoutService.pause(session, context: context, now: start.addingTimeInterval(300))
            WorkoutService.resume(session, context: context, now: start.addingTimeInterval(420))
            WorkoutService.pause(session, context: context, now: start.addingTimeInterval(720))
            let summary = try XCTUnwrap(WorkoutService.complete(session, programme: programme, context: context))
            XCTAssertEqual(summary.durationSeconds, 600, kind)
            XCTAssertEqual(session.durationSeconds, 600, kind)
            XCTAssertTrue(session.isComplete); XCTAssertFalse(session.isPaused)
            XCTAssertNil(session.pausedAt)
            let end = try XCTUnwrap(session.endedAt)
            XCTAssertEqual(session.pauseIntervals.last?.end, end)
            XCTAssertEqual(session.elapsedSeconds(at: end.addingTimeInterval(1000)), 600)
            let events = HealthKitManager.pauseEvents(for: session)
            XCTAssertEqual(events.map(\.type), [.pause, .resume, .pause, .resume])
            XCTAssertEqual(events.last?.dateInterval.start, end)
            XCTAssertEqual(end.timeIntervalSince(start) - session.pauseIntervals.reduce(0) { $0 + $1.duration }, 600, accuracy: 0.01)
        }
    }

    func testPausedWorkoutSurvivesFreshContextAndOvernightResolution() throws {
        let context = try makeContext()
        let start = Date().addingTimeInterval(-86400)
        let session = session(in: context, start: start)
        WorkoutService.pause(session, context: context, now: start.addingTimeInterval(120))
        let reloaded = ModelContext(context.container)
        let restored = try XCTUnwrap(reloaded.fetch(FetchDescriptor<WorkoutSession>()).first)
        XCTAssertTrue(restored.isPaused)
        XCTAssertEqual(restored.elapsedSeconds(), 120)
        XCTAssertTrue(WorkoutFlow.resumableSession(in: [restored], programmeID: "pause-test", week: 1,
                                                 countdown: nil) === restored)
        WorkoutService.resume(restored, context: reloaded)
        XCTAssertTrue(WorkoutFlow.resumableSession(in: [restored], programmeID: "pause-test", week: 1,
                                                 countdown: nil) === restored)
        XCTAssertEqual(restored.elapsedSeconds(), 120)
    }

    func testBackupRetainsPausesAndOldBackupsDefaultToUnpaused() throws {
        let context = try makeContext()
        let start = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) - 600)
        let session = session(in: context, start: start)
        WorkoutService.pause(session, context: context, now: start.addingTimeInterval(60))
        WorkoutService.resume(session, context: context, now: start.addingTimeInterval(180))
        WorkoutService.pause(session, context: context, now: start.addingTimeInterval(240))
        let data = try XCTUnwrap(BackupService.export(context: context))
        try BackupService.restore(from: data, context: context)
        var restored = try XCTUnwrap(context.fetch(FetchDescriptor<WorkoutSession>()).first)
        XCTAssertTrue(restored.isPaused)
        XCTAssertEqual(restored.elapsedSeconds(), 120)
        XCTAssertEqual(restored.pauseIntervals.map(\.duration), [120])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var sessions = try XCTUnwrap(json["sessions"] as? [[String: Any]])
        for key in ["pausedAt", "endedAt", "pauseIntervalsJSON"] { sessions[0].removeValue(forKey: key) }
        json["sessions"] = sessions
        try BackupService.restore(from: JSONSerialization.data(withJSONObject: json), context: context)
        restored = try XCTUnwrap(context.fetch(FetchDescriptor<WorkoutSession>()).first)
        XCTAssertFalse(restored.isPaused); XCTAssertNil(restored.endedAt)
        XCTAssertTrue(restored.pauseIntervals.isEmpty)
        XCTAssertEqual(restored.elapsedTimerStart, start)
    }

    func testRestPauseSurvivesRelaunchWithoutAlertsAndResumesRemainingTime() throws {
        let previous = RestCountdownStore.current
        var starts = 0, alerts = 0, cancellations = 0
        let audio = RestTimer.Audio(begin: { starts += 1 }, finish: { alerts += 1 }, cancel: { cancellations += 1 })
        let timer = RestTimer(audio: audio)
        defer { timer.skip(); RestCountdownStore.save(previous) }
        let now = Date()
        var state = RestActivityAttributes.ContentState()
        state.beginRest(end: now.addingTimeInterval(80), total: 120, restExercise: "Row",
                        nextSet: "Row · 40 kg × 10", workingExercise: "Row", workingSetLabel: "Set 2 of 3")
        state.restID = "before-pause"; state.restOrder = 2; state.restSetIndex = 0
        RestCountdownStore.save(RestCountdown(workoutID: "pause-rest", state: state))
        timer.bind(to: "pause-rest")
        RestActivityController.updateClock(workoutID: "pause-rest", elapsedStart: now.addingTimeInterval(-300), pausedAt: now)
        let saved = try XCTUnwrap(RestCountdownStore.current)
        XCTAssertTrue(timer.isActive); XCTAssertTrue(timer.isPaused)
        XCTAssertEqual(timer.remaining, 80); XCTAssertEqual(timer.total, 120)
        XCTAssertGreaterThan(cancellations, 0)
        timer.tick(now: now.addingTimeInterval(500))
        timer.add(15)
        RestActivityController.adjustRest(by: 15, expectedID: "before-pause")
        RestActivityController.clearRest(expectedID: "before-pause")
        XCTAssertEqual(RestCountdownStore.current, saved)
        XCTAssertEqual(alerts, 0); XCTAssertEqual(timer.remaining, 80)

        let reloaded = RestTimer(audio: audio)
        reloaded.bind(to: "pause-rest")
        XCTAssertTrue(reloaded.isPaused); XCTAssertEqual(reloaded.remaining, 80)
        let audioStarts = starts
        RestActivityController.updateClock(workoutID: "pause-rest", elapsedStart: now.addingTimeInterval(200),
                                           pausedAt: nil, now: now.addingTimeInterval(500))
        XCTAssertFalse(reloaded.isPaused)
        XCTAssertGreaterThan(starts, audioStarts)
        XCTAssertEqual(RestCountdownStore.current?.state.restEnd, now.addingTimeInterval(580))
        XCTAssertEqual(RestCountdownStore.current?.state.restTotal, 120)
        XCTAssertEqual(RestCountdownStore.current?.state.restOrder, 2)
        reloaded.tick(now: now.addingTimeInterval(580.5))
        XCTAssertEqual(alerts, 1)
        XCTAssertFalse(timer.isActive); XCTAssertFalse(reloaded.isActive)
    }

    func testAlreadyExpiredRestIsNotRevivedByPausing() {
        let previous = RestCountdownStore.current
        defer { RestCountdownStore.save(previous) }
        let now = Date()
        var state = RestActivityAttributes.ContentState()
        state.restEnd = now.addingTimeInterval(-1); state.restID = "expired"
        RestCountdownStore.save(RestCountdown(workoutID: "expired-workout", state: state))
        RestActivityController.updateClock(workoutID: "expired-workout", elapsedStart: now.addingTimeInterval(-60), pausedAt: now)
        XCTAssertNil(RestCountdownStore.current)
    }

    func testPausedRestCanRestoreAfterItsOriginalDeadlinePasses() throws {
        let previous = RestCountdownStore.current
        let timer = RestTimer(audio: .init(begin: {}, finish: { XCTFail("A paused rest must stay silent") }, cancel: {}))
        defer { timer.skip(); RestCountdownStore.save(previous) }
        let now = Date()
        var state = RestActivityAttributes.ContentState()
        state.restEnd = now.addingTimeInterval(-60); state.restTotal = 120
        state.pausedAt = now.addingTimeInterval(-140); state.restID = "paused-overnight"
        RestCountdownStore.save(RestCountdown(workoutID: "paused-workout", state: state))
        timer.bind(to: "paused-workout")
        XCTAssertTrue(timer.isPaused); XCTAssertEqual(timer.remaining, 80)
        RestActivityController.updateClock(workoutID: "paused-workout", elapsedStart: now.addingTimeInterval(-300),
                                           pausedAt: nil, now: now)
        XCTAssertFalse(timer.isPaused)
        XCTAssertEqual(try XCTUnwrap(RestCountdownStore.current?.state.restEnd).timeIntervalSince(now), 80, accuracy: 0.01)
        XCTAssertEqual(timer.remaining, 80)
    }

    func testLiveActivityClockFreezesAndSupportsOldState() throws {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var state = RestActivityAttributes.ContentState()
        state.elapsedStart = start.addingTimeInterval(120)
        state.pausedAt = start.addingTimeInterval(300)
        XCTAssertEqual(state.elapsedSeconds(startedAt: start, now: start.addingTimeInterval(900)), 180)
        state.restEnd = start.addingTimeInterval(350)
        XCTAssertFalse(state.isResting)
        let old = Data(#"{"exercise":"Row","restTotal":0}"#.utf8)
        let restored = try JSONDecoder().decode(RestActivityAttributes.ContentState.self, from: old)
        XCTAssertFalse(restored.isPaused)
        XCTAssertEqual(restored.elapsedSeconds(startedAt: start, now: start.addingTimeInterval(90)), 90)
    }
}
