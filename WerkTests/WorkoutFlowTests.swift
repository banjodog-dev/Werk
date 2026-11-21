import XCTest
import SwiftData
@testable import Werk

@MainActor
final class WorkoutFlowTests: XCTestCase {
    private func session(exercises: Int = 3, sets: Int = 2) -> WorkoutSession {
        let session = WorkoutSession()
        session.startedAt = Date()
        session.setLogs = (0..<exercises).flatMap { order in
            (0..<sets).map { index in
                let row = SetLog()
                row.order = order; row.setIndex = index
                row.exerciseID = "exercise-\(order)"; row.exerciseName = "Lift \(order)"
                row.actualLoad = 40; row.prescribedLoad = 30
                row.actualReps = 10; row.prescribedReps = 8
                row.session = session
                return row
            }
        }
        return session
    }

    func testEveryCompletionPatternKeepsFocusThenMovesForwardAndWraps() {
        let s = session()
        let rows = s.sortedLogs
        // Every completed/unfinished combination across six sets, with every possible current lift.
        for mask in 0..<64 {
            for (index, row) in rows.enumerated() { row.completed = mask & (1 << index) != 0 }
            for focus in [nil, 0, 1, 2] as [Int?] {
                s.focusedExerciseOrder = focus
                let remaining = rows.filter { !$0.completed }
                let priority = focus.map { value in [value] + (0..<3).filter { $0 > value } + (0..<3).filter { $0 < value } } ?? [0, 1, 2]
                let expected = priority.lazy.compactMap { order in remaining.first { $0.order == order } }.first
                XCTAssertTrue(WorkoutFlow.nextSet(in: s) === expected, "Completion mask \(mask), focus \(String(describing: focus))")
            }
        }
    }

    func testJumpingAheadAndAlternatingExercisesFollowsLastPerformedLift() {
        let s = session()
        s.workingSets(forOrder: 2)[0].completed = true; s.focusedExerciseOrder = 2
        XCTAssertTrue(WorkoutFlow.nextSet(in: s) === s.workingSets(forOrder: 2)[1])
        s.workingSets(forOrder: 0)[0].completed = true; s.focusedExerciseOrder = 0
        XCTAssertTrue(WorkoutFlow.nextSet(in: s) === s.workingSets(forOrder: 0)[1])
        s.workingSets(forOrder: 2)[1].completed = true; s.focusedExerciseOrder = 2
        XCTAssertTrue(WorkoutFlow.nextSet(in: s) === s.workingSets(forOrder: 0)[1])
        s.workingSets(forOrder: 0)[1].completed = true
        XCTAssertEqual(WorkoutFlow.nextSet(in: s)?.order, 1)
    }

    func testOutOfOrderSetsContinueForwardWithinLiftBeforeReturningToMissedSets() {
        let s = session(exercises: 2, sets: 5)
        s.focusedExerciseOrder = 1; s.focusedSetIndex = 2
        let rows = s.workingSets(forOrder: 1)
        rows[2].completed = true
        rows[3].specialSetRaw = SpecialSet.dropSet.rawValue; rows[3].countsForProgression = false
        XCTAssertTrue(WorkoutFlow.nextSet(in: s) === rows[3])
        XCTAssertEqual(WorkoutFlow.restCue(after: rows[2], next: WorkoutFlow.nextSet(in: s)), .none)
        rows[3].completed = true; s.focusedSetIndex = 3
        XCTAssertTrue(WorkoutFlow.nextSet(in: s) === rows[4])
        rows[4].completed = true; s.focusedSetIndex = 4
        XCTAssertTrue(WorkoutFlow.nextSet(in: s) === rows[0])
        XCTAssertEqual(WorkoutFlow.restCue(after: rows[4], next: WorkoutFlow.nextSet(in: s)), .full)
    }

    func testWarmupsStoppedAndResolvedWorkoutsDoNotBecomeNextWorkingSet() {
        let s = session()
        s.focusedExerciseOrder = 1
        s.workingSets(forOrder: 1)[0].isWarmup = true
        XCTAssertEqual(WorkoutFlow.nextSet(in: s)?.setIndex, 1)
        s.isRebuild = true
        var recovery = s.recovery; recovery.stoppedOrders = [1, 2]; s.recovery = recovery
        XCTAssertEqual(WorkoutFlow.nextSet(in: s)?.order, 0)
        s.isComplete = true
        XCTAssertNil(WorkoutFlow.nextSet(in: s))
        s.isComplete = false; s.isSkipped = true
        XCTAssertNil(WorkoutFlow.nextSet(in: s))
    }

    func testCueUsesActualSwappedMovementLoadUnitsAndTimedMetric() throws {
        let s = session(); let p = Programme()
        s.focusedExerciseOrder = 1
        let row = try XCTUnwrap(WorkoutFlow.nextSet(in: s))
        row.exerciseID = "db_bench"; row.exerciseName = "Dumbbell Bench Press"
        row.actualLoad = 14; row.prescribedLoad = 0; row.unitCount = 2
        var cue = WorkoutFlow.cue(in: s, programme: p, displayUnits: .kg)
        XCTAssertEqual(cue.exercise, "Dumbbell Bench Press")
        XCTAssertEqual(cue.setLabel, "Set 1 of 2")
        XCTAssertTrue(cue.preview?.contains("14 kg × 10 per hand") == true)
        cue = WorkoutFlow.cue(in: s, programme: p, displayUnits: .lb)
        XCTAssertTrue(cue.preview?.contains("lb") == true)
        XCTAssertFalse(cue.preview?.contains("kg") == true)
        row.loadModeRaw = LoadMode.assisted.rawValue; row.unitCount = 1
        XCTAssertTrue(WorkoutFlow.cue(in: s, programme: p, displayUnits: .kg).preview?.contains("−14 kg") == true)
        row.loadModeRaw = LoadMode.bodyweight.rawValue; row.metricRaw = SetMetric.duration.rawValue; row.actualReps = 45
        cue = WorkoutFlow.cue(in: s, programme: p, displayUnits: .kg)
        XCTAssertTrue(cue.preview?.contains("BW") == true)
        XCTAssertTrue(cue.preview?.contains(Format.hold(45)) == true)
        XCTAssertFalse(cue.preview?.contains("× 45") == true)
    }

    func testCueUpdatesAfterUndoEditsRemovedExercisesAndSetCountChanges() throws {
        let s = session(); let p = Programme()
        s.focusedExerciseOrder = 1
        let first = s.workingSets(forOrder: 1)[0]; first.completed = true
        var cue = WorkoutFlow.cue(in: s, programme: p, displayUnits: .kg)
        XCTAssertEqual(cue.setLabel, "Set 2 of 2")
        s.workingSets(forOrder: 1)[1].actualLoad = 55
        XCTAssertNotEqual(cue, WorkoutFlow.cue(in: s, programme: p, displayUnits: .kg))
        first.completed = false
        XCTAssertEqual(WorkoutFlow.cue(in: s, programme: p, displayUnits: .kg).setLabel, "Set 1 of 2")
        first.completed = true
        s.setLogs?.removeAll { $0.order == 1 }
        XCTAssertEqual(WorkoutFlow.nextSet(in: s)?.order, 2)
        let extra = SetLog(); extra.order = 2; extra.setIndex = 2; extra.session = s
        s.setLogs?.append(extra)
        cue = WorkoutFlow.cue(in: s, programme: p, displayUnits: .kg)
        XCTAssertEqual(cue.setLabel, "Set 1 of 3")
    }

    func testContinuationRestsAndLabelsFollowSelectedLiftNotEarlierUnfinishedWork() throws {
        let s = session(exercises: 2, sets: 3); let p = Programme()
        s.focusedExerciseOrder = 1
        let rows = s.workingSets(forOrder: 1)
        rows[0].completed = true
        for technique in [SpecialSet.dropSet, .myoReps, .restPause] {
            rows[1].specialSetRaw = technique.rawValue; rows[1].countsForProgression = false
            let next = WorkoutFlow.nextSet(in: s)
            XCTAssertTrue(next === rows[1])
            XCTAssertEqual(WorkoutFlow.restCue(after: rows[0], next: next), technique == .restPause ? .fixed(15) : .none)
            XCTAssertFalse(WorkoutFlow.cue(in: s, programme: p, displayUnits: .kg).setLabel?.hasPrefix("Set") == true)
            XCTAssertEqual(WorkoutFlow.restCue(after: rows[2], next: next), .full, "Going backwards must not trigger a continuation")
        }
        rows[1].completed = true
        XCTAssertEqual(WorkoutFlow.restCue(after: rows[1], next: WorkoutFlow.nextSet(in: s)), .full)
        XCTAssertEqual(WorkoutFlow.cue(in: s, programme: p, displayUnits: .kg).setLabel, "Set 2 of 2")
        s.isTravel = true; rows[1].completed = false
        XCTAssertEqual(WorkoutFlow.cue(in: s, programme: p, displayUnits: .kg).setLabel, "Set 2 of 3")
    }

    func testTickingLastRemainingSetFinishesWithoutRest() throws {
        let s = session()
        let rows = s.sortedLogs
        let warmup = rows[0]
        warmup.isWarmup = true
        let lastRemaining = rows[2]
        for row in rows where row !== warmup && row !== lastRemaining {
            row.completed = true
        }
        XCTAssertTrue(WorkoutFlow.nextSet(in: s) === lastRemaining)

        lastRemaining.completed = true
        XCTAssertFalse(warmup.completed)
        XCTAssertNil(WorkoutFlow.nextSet(in: s))
        XCTAssertEqual(WorkoutFlow.restCue(after: lastRemaining, next: nil), .finished)

        rows[4].completed = false
        let next = try XCTUnwrap(WorkoutFlow.nextSet(in: s))
        XCTAssertNotEqual(WorkoutFlow.restCue(after: lastRemaining, next: next), .finished)
    }

    func testAllSetsFinishedHasNoInventedNextLift() {
        let s = session(); let p = Programme()
        s.sortedLogs.forEach { $0.completed = true }
        let cue = WorkoutFlow.cue(in: s, programme: p, displayUnits: .kg)
        XCTAssertNil(cue.order); XCTAssertNil(cue.preview); XCTAssertNil(cue.setLabel)
        XCTAssertEqual(cue.exercise, "")
    }

    func testScrollRestoresLastInteractionEvenAfterRestAndExerciseAreFinished() {
        let s = session()
        s.focusedExerciseOrder = 2; s.focusedSetIndex = 1
        s.workingSets(forOrder: 2).forEach { $0.completed = true }
        XCTAssertEqual(WorkoutFlow.nextSet(in: s)?.order, 0)
        XCTAssertEqual(WorkoutFlow.scrollExerciseOrder(in: s, availableOrders: [0, 1, 2]), 2)
        s.sortedLogs.forEach { $0.completed = true }
        XCTAssertEqual(WorkoutFlow.scrollExerciseOrder(in: s, availableOrders: [0, 1, 2]), 2)
        // Warm-up interactions restore the same exercise card.
        s.focusedSetIndex = 0; s.workingSets(forOrder: 2)[0].isWarmup = true
        XCTAssertEqual(WorkoutFlow.scrollExerciseOrder(in: s, availableOrders: [0, 1, 2]), 2)
    }

    func testScrollTargetHandlesRemovedSetsExercisesAndMissingPrescriptions() {
        let s = session()
        s.focusedExerciseOrder = 2; s.focusedSetIndex = 9
        XCTAssertEqual(WorkoutFlow.scrollExerciseOrder(in: s, availableOrders: [0, 1, 2]), 2)
        s.setLogs?.removeAll { $0.order == 2 }
        XCTAssertEqual(WorkoutFlow.scrollExerciseOrder(in: s, availableOrders: [0, 1]), 0)
        // A row with no rendered prescription must never become a dangling scroll target.
        s.focusedExerciseOrder = 0; s.focusedSetIndex = 0
        XCTAssertEqual(WorkoutFlow.scrollExerciseOrder(in: s, availableOrders: [1]), 1)
        XCTAssertNil(WorkoutFlow.scrollExerciseOrder(in: s, availableOrders: []))
    }

    func testScrollTargetDoesNotLeakBetweenWorkoutsOrScrollUnstartedResolvedSessions() {
        let a = session(); a.focusedExerciseOrder = 2; a.focusedSetIndex = 1
        let b = session()
        XCTAssertEqual(WorkoutFlow.scrollExerciseOrder(in: a, availableOrders: [0, 1, 2]), 2)
        XCTAssertEqual(WorkoutFlow.scrollExerciseOrder(in: b, availableOrders: [0, 1, 2]), 0)
        b.startedAt = nil
        XCTAssertNil(WorkoutFlow.scrollExerciseOrder(in: b, availableOrders: [0, 1, 2]))
        a.isComplete = true
        XCTAssertNil(WorkoutFlow.scrollExerciseOrder(in: a, availableOrders: [0, 1, 2]))
        a.isComplete = false; a.isSkipped = true
        XCTAssertNil(WorkoutFlow.scrollExerciseOrder(in: a, availableOrders: [0, 1, 2]))
    }

    func testScrollTargetSurvivesReopeningThePersistentStore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = Schema([WorkoutSession.self, SetLog.self])
        let configuration = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("workout.store"), cloudKitDatabase: .none)
        do {
            let container = try ModelContainer(for: schema, configurations: [configuration])
            let context = ModelContext(container)
            let s = session(); s.focusedExerciseOrder = 2; s.focusedSetIndex = 1
            s.workingSets(forOrder: 2).forEach { $0.completed = true }
            context.insert(s)
            try context.save()
        }
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let restored = try XCTUnwrap(context.fetch(FetchDescriptor<WorkoutSession>()).first)
        XCTAssertEqual(restored.focusedSetIndex, 1)
        XCTAssertEqual(WorkoutFlow.scrollExerciseOrder(in: restored, availableOrders: [0, 1, 2]), 2)
    }

    func testRelaunchResumesTheWorkoutOwningTheRestEvenOnANonRecommendedDay() throws {
        let a = session(); a.programmeID = "plan"; a.dayIndex = 0
        let c = session(); c.programmeID = "plan"; c.dayIndex = 2
        c.startedAt = Date().addingTimeInterval(-600); c.focusedExerciseOrder = 2
        var state = RestActivityAttributes.ContentState()
        state.restEnd = Date().addingTimeInterval(60)
        let countdown = RestCountdown(workoutID: try XCTUnwrap(WorkoutFlow.workoutID(for: c)), state: state)
        XCTAssertTrue(WorkoutFlow.resumableSession(in: [a, c], programmeID: "plan", week: 1, countdown: countdown) === c)
        c.isTravel = true
        XCTAssertTrue(WorkoutFlow.resumableSession(in: [a, c], programmeID: "plan", week: 1, countdown: countdown) === c)
        c.isComplete = true
        XCTAssertTrue(WorkoutFlow.resumableSession(in: [a, c], programmeID: "plan", week: 1, countdown: countdown) === a)
        XCTAssertNil(WorkoutFlow.resumableSession(in: [a, c], programmeID: "another-plan", week: 1, countdown: countdown))
        a.startedAt = Date().addingTimeInterval(-86400)
        XCTAssertNil(WorkoutFlow.resumableSession(in: [a, c], programmeID: "plan", week: 1, countdown: nil))
    }

    func testUndoOnlyInvalidatesTheRestWhoseSourceWasChanged() {
        let s = session(); let rows = s.workingSets(forOrder: 2)
        rows[0].completed = true; s.workingSets(forOrder: 0)[0].completed = true
        XCTAssertTrue(WorkoutFlow.hasRestSource(in: s, order: 2, index: 0, exercise: "Lift 2"))
        s.workingSets(forOrder: 0)[0].completed = false
        XCTAssertTrue(WorkoutFlow.hasRestSource(in: s, order: 2, index: 0, exercise: "Lift 2"))
        rows[0].completed = false
        XCTAssertFalse(WorkoutFlow.hasRestSource(in: s, order: 2, index: 0, exercise: "Lift 2"))
        rows[0].completed = true; rows[0].exerciseName = "Replacement"
        XCTAssertFalse(WorkoutFlow.hasRestSource(in: s, order: 2, index: 0, exercise: "Lift 2"))
        rows[0].exerciseName = "Lift 2"; s.isRebuild = true
        var recovery = s.recovery; recovery.stoppedOrders = [2]; s.recovery = recovery
        XCTAssertFalse(WorkoutFlow.hasRestSource(in: s, order: 2, index: 0, exercise: "Lift 2"))
    }

    func testFocusSurvivesBackupAndOlderBackupsDefaultToProgrammeOrder() throws {
        let schema = Schema([TrainingProfile.self, Programme.self, TrainingDay.self, ExercisePrescription.self, WorkoutSession.self, SetLog.self])
        let c = ModelContext(try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        let s = session(); s.focusedExerciseOrder = 2; s.focusedSetIndex = 1; c.insert(s); try c.save()
        let backup = try XCTUnwrap(BackupService.export(context: c))
        try BackupService.restore(from: backup, context: c)
        var restored = try XCTUnwrap(c.fetch(FetchDescriptor<WorkoutSession>()).first)
        XCTAssertEqual(restored.focusedExerciseOrder, 2)
        XCTAssertEqual(restored.focusedSetIndex, 1)
        XCTAssertEqual(WorkoutFlow.nextSet(in: restored)?.order, 2)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: backup) as? [String: Any])
        var sessions = try XCTUnwrap(json["sessions"] as? [[String: Any]])
        sessions[0].removeValue(forKey: "focusedExerciseOrder")
        sessions[0].removeValue(forKey: "focusedSetIndex"); json["sessions"] = sessions
        try BackupService.restore(from: JSONSerialization.data(withJSONObject: json), context: c)
        restored = try XCTUnwrap(c.fetch(FetchDescriptor<WorkoutSession>()).first)
        XCTAssertNil(restored.focusedExerciseOrder)
        XCTAssertEqual(WorkoutFlow.nextSet(in: restored)?.order, 0)
    }
}

@MainActor
final class RestCountdownTests: XCTestCase {
    private func snapshot(now: Date = Date(), seconds: Int = 120) -> RestCountdown {
        var state = RestActivityAttributes.ContentState()
        state.beginRest(end: now.addingTimeInterval(Double(seconds)), total: seconds,
            restExercise: "Lat Pulldown", nextSet: "Lat Pulldown · 42.5 kg × 10",
            workingExercise: "Lat Pulldown", workingSetLabel: "Set 2 of 2")
        state.restID = UUID().uuidString; state.restOrder = 3; state.restSetIndex = 0
        return RestCountdown(workoutID: "test-workout", state: state)
    }

    func testAdjustmentsPreserveStartAndLabelsAndCannotResurrectExpiredRest() throws {
        let now = Date(); var value = snapshot(now: now)
        let originalStart = try XCTUnwrap(value.state.restEnd).addingTimeInterval(-Double(value.state.restTotal))
        XCTAssertTrue(value.adjust(by: 15, now: now.addingTimeInterval(60)))
        XCTAssertEqual(value.state.restTotal, 135)
        XCTAssertEqual(try XCTUnwrap(value.state.restEnd).addingTimeInterval(-Double(value.state.restTotal)), originalStart)
        XCTAssertEqual(value.state.exercise, "Lat Pulldown")
        XCTAssertEqual(value.state.setLabel, "Set 2 of 2")
        XCTAssertTrue(value.adjust(by: -200, now: now.addingTimeInterval(70)))
        XCTAssertEqual(value.state.restEnd, now.addingTimeInterval(71))
        XCTAssertEqual(value.state.restTotal, 71)
        let expired = value
        XCTAssertFalse(value.adjust(by: 15, now: now.addingTimeInterval(72)))
        XCTAssertEqual(value, expired)
    }

    func testMinus15ShortensRestAndKeepsAtLeastOneSecond() throws {
        let now = Date(); var value = snapshot(now: now)
        let end = try XCTUnwrap(value.state.restEnd)
        XCTAssertTrue(value.adjust(by: -15, now: now.addingTimeInterval(10)))
        XCTAssertEqual(value.state.restEnd, end.addingTimeInterval(-15))
        XCTAssertEqual(value.state.restTotal, 105)
        // 5 s left: -15 floors at 1 s remaining.
        var short = snapshot(now: now, seconds: 20)
        XCTAssertTrue(short.adjust(by: -15, now: now.addingTimeInterval(15)))
        XCTAssertEqual(short.state.restEnd, now.addingTimeInterval(16))
        // An expired rest is left untouched.
        var expired = snapshot(now: now, seconds: 20)
        let before = expired
        XCTAssertFalse(expired.adjust(by: -15, now: now.addingTimeInterval(25)))
        XCTAssertEqual(expired, before)
    }

    func testSnapshotRoundTripAndOldLiveActivityStateCompatibility() throws {
        let value = snapshot()
        XCTAssertEqual(try JSONDecoder().decode(RestCountdown.self, from: JSONEncoder().encode(value)), value)
        let old = Data(#"{"exercise":"Row","setLabel":"Set 2 of 3","restTotal":0}"#.utf8)
        let state = try JSONDecoder().decode(RestActivityAttributes.ContentState.self, from: old)
        XCTAssertNil(state.restID); XCTAssertNil(state.restOrder); XCTAssertNil(state.restEnd)
        XCTAssertEqual(state.exercise, "Row")
    }

    func testOldWidgetActionsCannotChangeOrClearANewRest() throws {
        let previous = RestCountdownStore.current
        defer { RestActivityController.clearRest(); RestCountdownStore.save(previous) }
        let current = snapshot()
        RestCountdownStore.save(current)
        RestActivityController.adjustRest(by: 15, expectedID: "old-rest")
        RestActivityController.clearRest(expectedID: "old-rest")
        XCTAssertEqual(RestCountdownStore.current, current)
        RestActivityController.adjustRest(by: 15, expectedID: current.id)
        XCTAssertEqual(RestCountdownStore.current?.state.restTotal, 135)
        XCTAssertEqual(RestCountdownStore.current?.state.exercise, current.state.exercise)
        RestActivityController.clearRest(expectedID: current.id)
        XCTAssertNil(RestCountdownStore.current)
    }

    func testTimerRestoresWithoutLiveActivityAndTracksEditsAndSkip() throws {
        let previous = RestCountdownStore.current
        let timer = RestTimer(audio: .init(begin: {}, finish: {}, cancel: {}))
        defer { timer.skip(); RestCountdownStore.save(previous) }
        let value = snapshot()
        RestCountdownStore.save(value)
        timer.bind(to: value.workoutID)
        XCTAssertTrue(timer.isActive)
        XCTAssertEqual(timer.exerciseName, "Lat Pulldown")
        XCTAssertEqual(timer.exerciseOrder, 3); XCTAssertEqual(timer.sourceSetIndex, 0)
        XCTAssertGreaterThan(timer.remaining, 115)
        RestActivityController.updateWorking(exercise: "Machine Row", setLabel: "Set 1 of 2",
            nextSet: "Machine Row · 50 kg × 8", workoutID: value.workoutID)
        XCTAssertEqual(timer.nextPreview, "Machine Row · 50 kg × 8")
        XCTAssertEqual(RestCountdownStore.current?.state.restEnd, value.state.restEnd, "Editing a target must not restart the countdown")
        timer.add(15)
        XCTAssertEqual(timer.total, 135)
        XCTAssertLessThanOrEqual(timer.remainingFraction, 1)
        timer.skip()
        XCTAssertFalse(timer.isActive); XCTAssertEqual(timer.remaining, 0)
        XCTAssertNil(RestCountdownStore.current)
    }

    func testRemainingFractionAtDateDecreasesSmoothlyAndClamps() {
        let previous = RestCountdownStore.current
        let timer = RestTimer(audio: .init(begin: {}, finish: {}, cancel: {}))
        defer { timer.skip(); RestCountdownStore.save(previous) }
        XCTAssertEqual(timer.remainingFraction(at: Date()), 0)
        timer.bind(to: "fraction-test")
        timer.start(seconds: 120, exerciseName: "Row")
        let now = Date()
        let earlier = timer.remainingFraction(at: now.addingTimeInterval(30))
        let later = timer.remainingFraction(at: now.addingTimeInterval(30.5))
        XCTAssertGreaterThan(earlier, later)
        XCTAssertEqual(earlier - later, 0.5 / 120, accuracy: 0.000001)
        XCTAssertGreaterThanOrEqual(later, 0)
        XCTAssertLessThanOrEqual(earlier, 1)
        XCTAssertEqual(timer.remainingFraction(at: now.addingTimeInterval(-300)), 1)
        XCTAssertEqual(timer.remainingFraction(at: now.addingTimeInterval(300)), 0)
    }

    func testSwitchingWorkoutAbandonsItsRestAndExpiredRestoreStaysSilent() {
        let previous = RestCountdownStore.current
        let timer = RestTimer(audio: .init(begin: {}, finish: {}, cancel: {}))
        defer { timer.skip(); RestCountdownStore.save(previous) }
        let value = snapshot()
        RestCountdownStore.save(value); timer.bind(to: value.workoutID)
        timer.bind(to: "different-workout")
        XCTAssertFalse(timer.isActive); XCTAssertNil(RestCountdownStore.current)
        let expired = snapshot(now: Date().addingTimeInterval(-300))
        RestCountdownStore.save(expired); timer.bind(to: expired.workoutID)
        XCTAssertFalse(timer.isActive); XCTAssertNil(RestCountdownStore.current)
    }

    func testNewSetReplacesOldRestAndZeroDurationClearsIt() {
        let previous = RestCountdownStore.current
        let timer = RestTimer(audio: .init(begin: {}, finish: {}, cancel: {}))
        defer { timer.skip(); RestCountdownStore.save(previous) }
        timer.bind(to: "new-workout")
        timer.start(seconds: 120, exerciseName: "Pulldown", order: 3, sourceSetIndex: 0)
        let oldID = RestCountdownStore.current?.id
        timer.start(seconds: 90, exerciseName: "Squat", order: 0, sourceSetIndex: 1, nextExercise: "Squat")
        XCTAssertNotEqual(RestCountdownStore.current?.id, oldID)
        XCTAssertEqual(timer.exerciseName, "Squat"); XCTAssertEqual(timer.exerciseOrder, 0)
        timer.start(seconds: 0, exerciseName: "Squat")
        XCTAssertFalse(timer.isActive); XCTAssertNil(RestCountdownStore.current)
    }

    func testExpiryChimesOnceAndLateWakeOrSkipDoesNotChime() throws {
        let previous = RestCountdownStore.current
        var alerts = 0
        let timer = RestTimer(audio: .init(begin: {}, finish: { alerts += 1 }, cancel: {}))
        defer { timer.skip(); RestCountdownStore.save(previous) }
        timer.bind(to: "timing-test")
        timer.start(seconds: 120, exerciseName: "Pulldown")
        let end = try XCTUnwrap(RestCountdownStore.current?.state.restEnd)
        timer.tick(now: end.addingTimeInterval(0.5))
        XCTAssertEqual(alerts, 1); XCTAssertFalse(timer.isActive)
        timer.tick(now: end.addingTimeInterval(1)); timer.resync()
        XCTAssertEqual(alerts, 1)
        timer.start(seconds: 120, exerciseName: "Row")
        let lateEnd = try XCTUnwrap(RestCountdownStore.current?.state.restEnd)
        timer.tick(now: lateEnd.addingTimeInterval(5))
        XCTAssertEqual(alerts, 1, "Returning after expiry must not replay the chime")
        timer.start(seconds: 120, exerciseName: "Squat"); timer.skip()
        XCTAssertEqual(alerts, 1)
    }

    func testGoStateInteractsWithRestingAndRoundTrips() throws {
        let now = Date()
        var state = snapshot(now: now).state
        XCTAssertTrue(state.isResting); XCTAssertFalse(state.isGo)
        let restID = state.restID
        state.enterGo(until: now.addingTimeInterval(RestActivityAttributes.ContentState.goDuration))
        XCTAssertTrue(state.isGo); XCTAssertFalse(state.isResting)
        XCTAssertNil(state.restEnd); XCTAssertEqual(state.restID, restID)
        XCTAssertEqual(state.nextSet, "Lat Pulldown · 42.5 kg × 10")
        XCTAssertEqual(try JSONDecoder().decode(RestActivityAttributes.ContentState.self,
                                                from: JSONEncoder().encode(state)), state)
        state.pausedAt = now
        XCTAssertFalse(state.isGo, "A paused workout shows the paused card, not Go")
        state.pausedAt = nil
        state.clearGo()
        XCTAssertFalse(state.isGo); XCTAssertFalse(state.isResting)
        XCTAssertNil(state.goUntil); XCTAssertNil(state.restID); XCTAssertNil(state.nextSet)
        XCTAssertEqual(state.exercise, "Lat Pulldown"); XCTAssertEqual(state.setLabel, "Set 2 of 2")
        var rest = snapshot(now: now).state
        rest.enterGo(until: now); rest.clearRest()
        XCTAssertNil(rest.goUntil, "clearRest also leaves Go")
        var reused = snapshot(now: now).state
        reused.enterGo(until: now)
        reused.beginRest(end: now.addingTimeInterval(60), total: 60, restExercise: "Squat",
                         nextSet: nil, workingExercise: "Squat", workingSetLabel: nil)
        XCTAssertTrue(reused.isResting); XCTAssertFalse(reused.isGo, "beginRest after enterGo clears Go")
    }

    func testOldStateWithoutGoFieldDecodesAsNotGo() throws {
        let old = Data(#"{"exercise":"Row","restTotal":0,"restID":"abc"}"#.utf8)
        let state = try JSONDecoder().decode(RestActivityAttributes.ContentState.self, from: old)
        XCTAssertNil(state.goUntil); XCTAssertFalse(state.isGo)
    }

    func testTimelyExpiryStopsTimerAndClearsStoreImmediatelyAndSkipNeverEntersGo() throws {
        let previous = RestCountdownStore.current
        var alerts = 0
        let timer = RestTimer(audio: .init(begin: {}, finish: { alerts += 1 }, cancel: {}))
        defer { timer.skip(); RestCountdownStore.save(previous) }
        timer.bind(to: "go-test")
        timer.start(seconds: 120, exerciseName: "Pulldown")
        let end = try XCTUnwrap(RestCountdownStore.current?.state.restEnd)
        timer.tick(now: end.addingTimeInterval(0.5))
        XCTAssertEqual(alerts, 1)
        XCTAssertFalse(timer.isActive); XCTAssertNil(RestCountdownStore.current)
        timer.start(seconds: 120, exerciseName: "Row")
        timer.skip()
        XCTAssertEqual(alerts, 1, "Skip is silent")
        XCTAssertFalse(timer.isActive); XCTAssertNil(RestCountdownStore.current)
        var skipped = snapshot().state
        skipped.clearRest()
        XCTAssertFalse(skipped.isGo, "clearRest (skip / late wake) never produces Go")
    }

    func testPendingGoDismissalCannotClearOrAdjustANewRest() throws {
        let previous = RestCountdownStore.current
        let timer = RestTimer(audio: .init(begin: {}, finish: {}, cancel: {}))
        defer { timer.skip(); RestCountdownStore.save(previous) }
        timer.bind(to: "go-guard")
        timer.start(seconds: 120, exerciseName: "Pulldown")
        let oldID = try XCTUnwrap(RestCountdownStore.current?.id)
        timer.start(seconds: 90, exerciseName: "Squat")   // replaces the first rest (and any Go)
        let newer = try XCTUnwrap(RestCountdownStore.current)
        XCTAssertNotEqual(newer.id, oldID)
        RestActivityController.endGo(expectedID: oldID)
        RestActivityController.announceGo(expectedID: oldID)   // stale Go for a superseded rest
        XCTAssertEqual(RestCountdownStore.current, newer)
        RestActivityController.adjustRest(by: 30, expectedID: oldID)   // stale island tap
        XCTAssertEqual(RestCountdownStore.current, newer)
    }

    func testAdjustByThirtyExtendsRest() throws {
        let now = Date(); var value = snapshot(now: now)
        XCTAssertTrue(value.adjust(by: 30, now: now.addingTimeInterval(10)))
        XCTAssertEqual(value.state.restTotal, 150)
        XCTAssertTrue(value.adjust(by: -15, now: now.addingTimeInterval(10)))
        XCTAssertEqual(value.state.restTotal, 135)
    }

    func testColdLaunchRestoresActiveExercise() {
        typealias P = WorkoutScrollRestorePolicy
        XCTAssertEqual(P.action(for: .appeared, hasSavedPosition: false, firstMountInProcess: true,
                                positionIntact: false), .restoreActiveExercise)
    }

    func testRemountReappliesSavedPositionInsteadOfJumpingToActiveExercise() {
        typealias P = WorkoutScrollRestorePolicy
        // Background return / scene recreation rebuilds the list at the top: put the user back.
        for event in [P.Event.appeared, .returnedFromBackground] {
            XCTAssertEqual(P.action(for: event, hasSavedPosition: true, firstMountInProcess: false,
                                    positionIntact: false), .reapplySavedPosition)
        }
    }

    func testNewProcessWithPersistedPositionReappliesItInsteadOfActiveExercise() {
        typealias P = WorkoutScrollRestorePolicy
        // First mount in a new process; the saved position came from disk.
        XCTAssertEqual(P.action(for: .appeared, hasSavedPosition: true, firstMountInProcess: true,
                                positionIntact: false), .reapplySavedPosition)
        XCTAssertEqual(P.action(for: .appeared, hasSavedPosition: false, firstMountInProcess: true,
                                positionIntact: false), .restoreActiveExercise)
    }

    func testMissingSavedOrderFallsBackToActiveExercise() {
        typealias P = WorkoutScrollRestorePolicy
        XCTAssertEqual(P.resolvedSavedOrder(3, availableOrders: [0, 1, 3]), 3)
        XCTAssertNil(P.resolvedSavedOrder(5, availableOrders: [0, 1, 3]))
        XCTAssertNil(P.resolvedSavedOrder(nil, availableOrders: [0, 1, 3]))
    }

    func testOnlyUserScrollingRecordsPosition() {
        typealias P = WorkoutScrollRestorePolicy
        XCTAssertFalse(P.shouldRecordPosition(userScrolled: false, state: .idle))
        XCTAssertTrue(P.shouldRecordPosition(userScrolled: true, state: .idle))
        XCTAssertFalse(P.shouldRecordPosition(userScrolled: true, state: .decelerating))
    }

    func testForegroundJumpDetection() {
        typealias P = WorkoutScrollRestorePolicy
        func jump(_ old: CGFloat = 900, _ new: CGFloat = 0, secs: TimeInterval = 1, user: Bool = false,
                  kb: Bool = false, n: Int = 0) -> Bool {
            P.isForegroundJump(oldOffset: old, newOffset: new, secondsSinceForeground: secs,
                               userInteracting: user, keyboardUp: kb, correctionsSoFar: n)
        }
        XCTAssertTrue(jump())
        XCTAssertTrue(jump(900, 500))
        XCTAssertFalse(jump(secs: 3.5))
        XCTAssertFalse(jump(kb: true))
        XCTAssertFalse(jump(user: true))
        XCTAssertFalse(jump(n: 3))
        XCTAssertFalse(jump(900, 800))   // small drift
        XCTAssertFalse(jump(100, 0))     // already near the top
    }

    func testListJumpDetection() {
        typealias P = WorkoutScrollRestorePolicy
        XCTAssertTrue(P.listJumped(current: 0, saved: 4, userScrolling: false))
        XCTAssertFalse(P.listJumped(current: 4, saved: 4, userScrolling: false))
        XCTAssertFalse(P.listJumped(current: 3, saved: 4, userScrolling: false))
        XCTAssertFalse(P.listJumped(current: 0, saved: 4, userScrolling: true))
        XCTAssertFalse(P.listJumped(current: nil, saved: 4, userScrolling: false))
    }

    private func scrollStore() -> PersistedScrollPositions {
        let suite = "WorkoutFlowTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return PersistedScrollPositions(defaults: defaults)
    }

    func testPersistedScrollPositionRoundTripIsolationAndClear() {
        let store = scrollStore()
        let now = Date()
        XCTAssertNil(store.position(for: "a", now: now))
        store.save(order: 3, for: "a", now: now)
        store.save(order: 5, for: "b", now: now)
        XCTAssertEqual(store.position(for: "a", now: now), 3)
        XCTAssertEqual(store.position(for: "b", now: now), 5)
        store.save(order: 4, for: "a", now: now)
        XCTAssertEqual(store.position(for: "a", now: now), 4)
        store.clear("a")
        XCTAssertNil(store.position(for: "a", now: now))
        XCTAssertEqual(store.position(for: "b", now: now), 5)
    }

    func testPersistedScrollPositionPrunesOldAndExcessEntries() {
        let store = scrollStore()
        let now = Date()
        store.save(order: 1, for: "old", now: now.addingTimeInterval(-40 * 3600))
        XCTAssertNil(store.position(for: "old", now: now))
        store.save(order: 2, for: "x", now: now)   // pruning drops "old" on write
        for i in 0..<6 { store.save(order: i, for: "w\(i)", now: now.addingTimeInterval(Double(i))) }
        let later = now.addingTimeInterval(10)
        XCTAssertNil(store.position(for: "w0", now: later))
        XCTAssertNil(store.position(for: "w1", now: later))
        XCTAssertEqual(store.position(for: "w5", now: later), 5)
        XCTAssertEqual(store.position(for: "w2", now: later), 2)
    }

    func testIntactPositionIsNeverMoved() {
        typealias P = WorkoutScrollRestorePolicy
        for event in [P.Event.appeared, .returnedFromBackground] {
            XCTAssertEqual(P.action(for: event, hasSavedPosition: true, firstMountInProcess: false,
                                    positionIntact: true), .skip)
        }
    }

    func testRemountWithNothingSavedDoesNotRelaunchRestore() {
        typealias P = WorkoutScrollRestorePolicy
        XCTAssertEqual(P.action(for: .appeared, hasSavedPosition: false, firstMountInProcess: false,
                                positionIntact: false), .skip)
        XCTAssertEqual(P.action(for: .returnedFromBackground, hasSavedPosition: false, firstMountInProcess: true,
                                positionIntact: false), .skip)
    }

    func testRestEndNeverScrolls() {
        typealias P = WorkoutScrollRestorePolicy
        for saved in [false, true] {
            for first in [false, true] {
                for intact in [false, true] {
                    XCTAssertEqual(P.action(for: .restEnded, hasSavedPosition: saved, firstMountInProcess: first,
                                            positionIntact: intact), .skip)
                }
            }
        }
    }

    func testScrollRestorePolicyDefersWhileUserIsScrolling() {
        typealias P = WorkoutScrollRestorePolicy
        XCTAssertEqual(P.decision(for: .idle), .restore)
        for busy in [P.ScrollState.interacting, .decelerating, .animating] {
            XCTAssertEqual(P.decision(for: busy), .deferUntilIdle)
        }
    }

    func testScrollRestorePinIsReleasedOnceWhenIdleAndNeverBefore() {
        typealias P = WorkoutScrollRestorePolicy
        XCTAssertFalse(P.shouldReleasePin(awaitingRelease: true, scroll: .animating))
        XCTAssertFalse(P.shouldReleasePin(awaitingRelease: true, scroll: .interacting))
        XCTAssertTrue(P.shouldReleasePin(awaitingRelease: true, scroll: .idle))
        // Once released the flag is cleared, so later idle transitions never re-pin.
        XCTAssertFalse(P.shouldReleasePin(awaitingRelease: false, scroll: .idle))
    }
}
