import XCTest
import SwiftData
@testable import Werk

@MainActor
final class EssentialsBaselineTests: XCTestCase {
    private var input: TrainingInput {
        TrainingInput(goal: .hypertrophy, experience: .intermediate, daysPerWeek: 3,
                      sessionMinutes: 60, units: .kg, bodyweight: 80,
                      equipment: [.barbell, .dumbbell, .machine, .cable, .bodyweight, .pullupBar],
                      injuries: "", likes: "", dislikes: "", essentials: true)
    }

    private func context() throws -> ModelContext {
        let schema = Schema([TrainingProfile.self, Programme.self, TrainingDay.self,
                             ExercisePrescription.self, WorkoutSession.self, SetLog.self])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        return ModelContext(container)
    }

    private func plan(_ context: ModelContext) -> Programme {
        WorkoutService.upsertTrainingProfile(input, context: context)
        return WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
    }

    @discardableResult
    private func history(_ p: ExercisePrescription, programme: Programme, load: Double, date: Date,
                         context: ModelContext) -> WorkoutSession {
        let s = WorkoutSession()
        s.programmeID = programme.uuid; s.date = date; s.isComplete = true
        s.dayIndex = p.day?.dayIndex ?? 0
        context.insert(s)
        s.setLogs = (0..<3).map { index in
            let l = SetLog()
            l.order = p.order; l.setIndex = index; l.exerciseID = p.exerciseID; l.exerciseName = p.exerciseName
            l.actualLoad = load; l.actualReps = 8; l.completed = true; l.isPR = true; l.isLoadMilestone = true
            l.loadModeRaw = p.loadModeRaw; l.unitCount = p.unitCount; l.bodyweightAtTime = 80
            l.rir = 0; l.session = s
            context.insert(l)
            return l
        }
        return s
    }

    func testBothSchedulesKeepCoverageVolumeAndSteadyEffort() throws {
        for count in [3, 4] {
            var input = input; input.daysPerWeek = count
            let bp = ProgrammeFactory.make(input: input)
            XCTAssertEqual(bp.split, .fullBody)
            XCTAssertEqual(bp.days.count, count)
            XCTAssertEqual(Set(bp.days.map(\.name)).count, count)
            XCTAssertEqual(bp.days.flatMap(\.exercises).reduce(0) { $0 + $1.sets }, count == 3 ? 48 : 52)
            for day in bp.days {
                XCTAssertEqual(day.exercises.count, 6)
                let core = Array(day.exercises.prefix(4))
                XCTAssertTrue(core.contains { $0.primaryMuscle == .quads || $0.primaryMuscle == .hamstrings })
                XCTAssertTrue(core.contains { $0.primaryMuscle == .chest })
                XCTAssertTrue(core.contains { $0.primaryMuscle == .back || $0.primaryMuscle == .lats })
                XCTAssertTrue(day.exercises.allSatisfy { $0.specialSet == .none && $0.targetRIR == 2 })
            }
            let context = try context()
            let programme = WorkoutService.insert(bp, into: context)
            for week in 1...8 {
                let pos = programme.position(week: week)
                XCTAssertFalse(pos.isDeload)
                XCTAssertEqual(Periodization.targetRIR(at: pos), 2)
                let session = WorkoutService.build(day: programme.sortedDays[0], programme: programme, week: week, context: context)
                XCTAssertTrue(session.sortedLogs.filter { !$0.isWarmup }.allSatisfy { $0.prescribedRIR == 2 && $0.specialSet == .none })
            }
        }
    }

    func testCompletionProgressesAtSteadyEffortAndMissingDayStaysNext() throws {
        let context = try context(), programme = plan(context)
        let day = programme.sortedDays[0]
        for p in day.sortedPrescriptions { p.loadEstimated = false; p.loadSource = .demonstrated }
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.start(session, context: context)
        for log in session.sortedLogs where !log.isWarmup { log.completed = true; log.actualReps = log.prescribedReps; log.rir = 2 }
        _ = WorkoutService.complete(session, programme: programme, context: context)
        XCTAssertTrue(day.sortedPrescriptions.allSatisfy { $0.currentRIR == 2 })
        XCTAssertEqual(WorkoutService.nextUp(for: programme, context: context).dayIndex, 1)
        let week = try XCTUnwrap(WorkoutService.weekPlan(for: programme, context: context))
        XCTAssertNil(WorkoutService.calendarCarryover(for: programme, plan: week, context: context, now: Date().addingTimeInterval(14 * 86400)))
    }

    func testLastHistoryPrefersProgrammeDayAndFallsBackAcrossDays() async throws {
        let context = try context(), programme = plan(context)
        let p = programme.sortedDays[0].sortedPrescriptions[1]
        let dayIndex = try XCTUnwrap(p.day).dayIndex
        let now = Date()
        let older = history(p, programme: programme, load: 40,
                            date: now.addingTimeInterval(-300), context: context)
        let sameDay = history(p, programme: programme, load: 50,
                              date: now.addingTimeInterval(-200), context: context)
        let otherDay = history(p, programme: programme, load: 60,
                               date: now.addingTimeInterval(-100), context: context)
        otherDay.dayIndex = dayIndex + 1
        let otherProgramme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let newest = history(p, programme: otherProgramme, load: 80, date: now, context: context)
        let unfinished = history(p, programme: programme, load: 100,
                                 date: now.addingTimeInterval(100), context: context)
        unfinished.isComplete = false
        try context.save()

        let reader = ExerciseHistoryReader(modelContainer: context.container)
        let live = WorkoutService.exerciseHistories(for: programme, dayIndex: dayIndex, context: context)
        let background = await reader.read(programmeID: programme.uuid, dayIndex: dayIndex)
        let global = try XCTUnwrap(WorkoutService.exerciseHistories(for: programme, context: context)[p.exerciseID])
        for histories in [live, background] {
            let last = try XCTUnwrap(histories[p.exerciseID])
            XCTAssertEqual(last.lastDate, sameDay.date)
            XCTAssertEqual(last.lastSets.map(\.load), [50, 50, 50])
            XCTAssertEqual(last.bestLoad, global.bestLoad)
            XCTAssertEqual(last.bestE1RM, global.bestE1RM)
            XCTAssertEqual(last.recordSets.count, global.recordSets.count)
        }
        XCTAssertEqual(global.lastDate, newest.date)

        // With no completed sets for this slot, retain the newest performance from any programme.
        for session in [older, sameDay] {
            for log in session.sortedLogs { log.completed = false }
        }
        try context.save()
        let fallback = WorkoutService.exerciseHistories(for: programme, dayIndex: dayIndex, context: context)
        let backgroundFallback = await reader.read(programmeID: programme.uuid, dayIndex: dayIndex)
        for histories in [fallback, backgroundFallback] {
            let last = try XCTUnwrap(histories[p.exerciseID])
            XCTAssertEqual(last.lastDate, newest.date)
            XCTAssertEqual(last.lastSets.map(\.load), [80, 80, 80])
        }
    }

    func testResetUsesTypicalPerformanceAndKeepsHistoryWithFreshRecords() async throws {
        let context = try context(), programme = plan(context)
        let p = programme.sortedDays[0].sortedPrescriptions[1]
        let now = Date()
        for (index, load) in [100.0, 100, 300].enumerated() {
            history(p, programme: programme, load: load, date: now.addingTimeInterval(Double(-index - 1) * 86400), context: context)
        }
        p.currentLoad = 140; p.blockStartLoad = 140
        try context.save()
        let preview = BaselineService.preview(programme: programme, context: context, now: now)
        let suggestion = try XCTUnwrap(preview.first { $0.prescription === p })
        XCTAssertGreaterThan(suggestion.load, 70)
        XCTAssertLessThanOrEqual(suggestion.load, 90)
        XCTAssertEqual(p.currentLoad, 140, "Preview must be read-only")
        try BaselineService.apply(preview, programme: programme, context: context, now: now)
        XCTAssertEqual(p.currentLoad, suggestion.load)
        XCTAssertEqual(p.blockStartLoad, suggestion.load)
        XCTAssertFalse(p.loadEstimated, "A calibration jump must not undo a deliberate reset")
        XCTAssertTrue(WorkoutService.exerciseHistories(for: programme, context: context).isEmpty)
        let full = WorkoutService.exerciseFullHistory(exerciseID: p.exerciseID, targetUnit: .kg, context: context)
        XCTAssertEqual(full.sessions.count, 3)
        XCTAssertEqual(full.bestE1RM, 0)
        XCTAssertNil(full.bestLoad)
        XCTAssertTrue(full.sessions.allSatisfy { !$0.holdsPR && !$0.holdsLoadMilestone })
        let reader = ExerciseHistoryReader(modelContainer: context.container)
        let fresh = await reader.read(programmeID: programme.uuid)
        XCTAssertTrue(fresh.isEmpty)
        let stored = try context.fetch(FetchDescriptor<SetLog>())
        XCTAssertEqual(stored.count, 9)
        XCTAssertEqual(stored.filter { $0.actualLoad == 300 }.count, 3)
        XCTAssertTrue(stored.allSatisfy { !$0.isPR && !$0.isLoadMilestone })
        history(p, programme: programme, load: suggestion.load, date: now.addingTimeInterval(60), context: context)
        try context.save()
        WorkoutService.repairStoredPersonalRecords(context: context)
        let current = try XCTUnwrap(WorkoutService.exerciseHistories(for: programme, context: context)[p.exerciseID])
        XCTAssertEqual(current.bestLoad, suggestion.load)
        XCTAssertEqual(WorkoutService.exerciseFullHistory(exerciseID: p.exerciseID, targetUnit: .kg, context: context).sessions.count, 4)
    }

    func testResetIsBlockedDuringWorkoutAndCancelDoesNotChangeState() throws {
        let context = try context(), programme = plan(context)
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        let before = programme.sortedDays[0].sortedPrescriptions[0].currentLoad
        let suggestions = BaselineService.preview(programme: programme, context: context)
        XCTAssertNil(BaselineService.resetDate(context: context))
        WorkoutService.start(session, context: context)
        XCTAssertThrowsError(try BaselineService.apply(suggestions, programme: programme, context: context))
        XCTAssertNil(BaselineService.resetDate(context: context))
        XCTAssertEqual(programme.sortedDays[0].sortedPrescriptions[0].currentLoad, before)
    }

    func testCachedWorkoutBackupAndFutureProgrammeKeepReset() throws {
        let context = try context(), programme = plan(context)
        let p = programme.sortedDays[0].sortedPrescriptions[1]
        let now = Date()
        history(p, programme: programme, load: 100, date: now.addingTimeInterval(-86400), context: context)
        p.currentLoad = 140
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 2, dayIndex: 0, context: context))
        session.sessionNotes = "Keep this note"
        let preview = BaselineService.preview(programme: programme, context: context, now: now)
        try BaselineService.apply(preview, programme: programme, context: context, now: now)
        XCTAssertEqual(session.sessionNotes, "Keep this note")
        XCTAssertEqual(session.workingSets(forOrder: p.order).first?.actualLoad, p.currentLoad)
        let data = try XCTUnwrap(BackupService.export(context: context))
        let restored = try self.context()
        try BackupService.restore(from: data, context: restored)
        let restoredProgramme = try XCTUnwrap(restored.fetch(FetchDescriptor<Programme>()).first)
        XCTAssertTrue(restoredProgramme.isEssentials)
        XCTAssertEqual(BaselineService.resetDate(context: restored)?.timeIntervalSince1970 ?? 0, now.timeIntervalSince1970, accuracy: 1)
        XCTAssertTrue(WorkoutService.exerciseHistories(for: restoredProgramme, context: restored).isEmpty)
        WorkoutService.upsertTrainingProfile(input, context: restored)
        let next = WorkoutService.insert(ProgrammeFactory.make(input: input), into: restored)
        WorkoutService.seedNewProgrammeLoadsFromHistory(next, context: restored)
        let nextBench = next.sortedDays[0].sortedPrescriptions[1]
        XCTAssertEqual(nextBench.loadSource, .resetEstimate)
        XCTAssertLessThanOrEqual(nextBench.currentLoad, 90)
        XCTAssertNotNil(next.baselineResetAt)
    }

    func testResetAssistanceAndDumbbellConventions() throws {
        let context = try context(), programme = plan(context)
        let p = programme.sortedDays[0].sortedPrescriptions[1]
        p.exerciseID = "assisted-test"; p.loadModeRaw = LoadMode.assisted.rawValue
        p.unitCount = 1; p.currentLoad = 20
        history(p, programme: programme, load: 20, date: Date().addingTimeInterval(-86400), context: context)
        let suggestion = try XCTUnwrap(BaselineService.preview(programme: programme, context: context).first { $0.prescription === p })
        XCTAssertGreaterThan(suggestion.load, 20, "An easier assisted target means more assistance")
        let db = programme.sortedDays[1].sortedPrescriptions[1]
        XCTAssertEqual(db.unitCount, 2)
        history(db, programme: programme, load: 30, date: Date().addingTimeInterval(-86400), context: context)
        let dbSuggestion = try XCTUnwrap(BaselineService.preview(programme: programme, context: context).first { $0.prescription === db })
        XCTAssertLessThan(dbSuggestion.load, 30)
        XCTAssertGreaterThan(dbSuggestion.load, 18)
        XCTAssertEqual(dbSuggestion.load.truncatingRemainder(dividingBy: db.loadIncrement), 0)
    }

    func testSwappingAfterResetCannotRestoreOldProgression() throws {
        let context = try context(), programme = plan(context)
        let p = programme.sortedDays[0].sortedPrescriptions[1]
        history(p, programme: programme, load: 100, date: Date().addingTimeInterval(-86400), context: context)
        let preview = BaselineService.preview(programme: programme, context: context)
        try BaselineService.apply(preview, programme: programme, context: context)
        let def = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: p.exerciseID))
        WorkoutService.swap(prescription: p, to: def, scope: .futureWeeks, input: input,
                            session: nil, programme: programme, context: context)
        XCTAssertEqual(p.loadSource, .resetEstimate)
        XCTAssertLessThanOrEqual(p.currentLoad, 90)
        XCTAssertEqual(p.baseSets, 3)
        XCTAssertEqual(p.specialSet, .none)
        XCTAssertEqual(p.currentRIR, 2)
    }

    func testResetNormalizesHistoricalUnitsAndRejectsChangedPreview() throws {
        let context = try context(), source = plan(context)
        source.unitsRaw = Units.lb.rawValue
        history(source.sortedDays[0].sortedPrescriptions[1], programme: source,
                load: 220.462, date: Date().addingTimeInterval(-86400), context: context)
        let target = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let p = target.sortedDays[0].sortedPrescriptions[1]
        let preview = BaselineService.preview(programme: target, context: context)
        let suggestion = try XCTUnwrap(preview.first { $0.prescription === p })
        XCTAssertLessThanOrEqual(suggestion.load, 90)
        XCTAssertGreaterThan(suggestion.load, 85)
        p.currentLoad += p.loadIncrement
        XCTAssertThrowsError(try BaselineService.apply(preview, programme: target, context: context))
        XCTAssertNil(BaselineService.resetDate(context: context))
    }

    func testGlobalNudgeIsReversibleRoundsLoadsAndReversesAssistance() throws {
        let context = try context(), programme = plan(context)
        let total = programme.sortedDays[0].sortedPrescriptions[0]
        let assisted = programme.sortedDays[0].sortedPrescriptions[1]
        let bodyweight = programme.sortedDays[0].sortedPrescriptions[2]
        total.loadIncrement = 2.5
        assisted.loadModeRaw = LoadMode.assisted.rawValue; assisted.loadIncrement = 2.5
        bodyweight.loadModeRaw = LoadMode.bodyweight.rawValue
        let suggestions = [(total, 100.0), (assisted, 20.0), (bodyweight, 0.0)].map { p, load in
            BaselineService.Suggestion(prescription: p, dayName: "A", previousLoad: p.currentLoad, load: load, reason: "Test")
        }
        let lighter = BaselineService.adjusted(suggestions, percent: -10, bodyweight: 80)
        let heavier = BaselineService.adjusted(suggestions, percent: 10, bodyweight: 80)
        XCTAssertEqual(lighter.map(\.load), [90, 25, 0])
        XCTAssertEqual(heavier.map(\.load), [110, 15, 0])
        XCTAssertEqual(BaselineService.adjusted(suggestions, percent: 0, bodyweight: 80).map(\.load), [100, 20, 0])
        XCTAssertEqual(total.currentLoad, suggestions[0].previousLoad, "Nudging the preview must not change stored targets")
        let preview = BaselineService.preview(programme: programme, context: context)
        let adjusted = BaselineService.adjusted(preview, percent: -15, bodyweight: 80)
        try BaselineService.apply(adjusted, programme: programme, context: context)
        for item in adjusted { XCTAssertEqual(item.prescription.currentLoad, item.load) }
    }

    func testBonusCompletesWithoutChangingRotationOrProgression() throws {
        let c = try context(), p = plan(c)
        let before = p.sortedDays.flatMap(\.sortedPrescriptions).map { [$0.currentLoad, Double($0.currentRepTarget), $0.currentRIR] }
        let nextBefore = WorkoutService.nextUp(for: p, context: c)
        let bonus = try XCTUnwrap(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c))
        XCTAssertTrue(bonus.isBonus)
        XCTAssertFalse(bonus.isTravel)
        XCTAssertEqual(p.sortedDays.count, 3)
        XCTAssertEqual(p.allDays.count, 4)
        WorkoutService.normalizeDayCount(p, context: c)
        XCTAssertEqual(p.daysPerWeek, 3)
        let rows = bonus.sortedLogs.filter { !$0.isWarmup }
        XCTAssertEqual(rows.count, 10)
        XCTAssertTrue(rows.allSatisfy { $0.prescribedRIR == 3 && !$0.countsForProgression && $0.excludesProgrammeProgression })
        WorkoutService.start(bonus, context: c)
        XCTAssertEqual(WorkoutFlow.cue(in: bonus, programme: p, displayUnits: .kg).setLabel, "Set 1 of 2")
        for log in rows { log.actualLoad = 999; log.completed = true }
        XCTAssertNotNil(WorkoutService.complete(bonus, programme: p, context: c))
        XCTAssertTrue(bonus.isComplete)
        XCTAssertFalse(bonus.countsTowardProgrammeWeek)
        XCTAssertEqual(p.sortedDays.flatMap(\.sortedPrescriptions).map { [$0.currentLoad, Double($0.currentRepTarget), $0.currentRIR] }, before)
        let after = WorkoutService.nextUp(for: p, context: c)
        XCTAssertEqual(after.week, nextBefore.week)
        XCTAssertEqual(after.dayIndex, nextBefore.dayIndex)
        let full = WorkoutService.exerciseFullHistory(exerciseID: rows[0].exerciseID, targetUnit: .kg, context: c)
        XCTAssertEqual(full.sessions.count, 1, "Bonus work remains visible in exercise history")
        let fresh = WorkoutService.insert(ProgrammeFactory.make(input: input), into: c)
        WorkoutService.seedNewProgrammeLoadsFromHistory(fresh, context: c)
        XCTAssertTrue(fresh.sortedDays.flatMap(\.sortedPrescriptions).allSatisfy { $0.currentLoad < 999 }, "Bonus records must not inflate automatic progression")
    }

    func testBonusBackupResumeAndCancellationKeepThreeDayProgramme() throws {
        let c = try context(), p = plan(c)
        let bonus = try XCTUnwrap(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c))
        XCTAssertTrue(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c) === bonus)
        WorkoutService.start(bonus, context: c)
        bonus.workingSets(forOrder: 0).first?.completed = true
        let restored = try context()
        try BackupService.restore(from: try XCTUnwrap(BackupService.export(context: c)), context: restored)
        let programme = try XCTUnwrap(restored.fetch(FetchDescriptor<Programme>()).first)
        let sessions = try restored.fetch(FetchDescriptor<WorkoutSession>())
        let resumed = try XCTUnwrap(WorkoutFlow.resumableSession(in: sessions, programmeID: programme.uuid, week: 1, countdown: nil))
        XCTAssertTrue(resumed.isBonus)
        XCTAssertTrue(WorkoutFlow.resumableSession(in: sessions, programmeID: programme.uuid, week: 2, countdown: nil) === resumed,
                      "A bonus can resume even when the scheduled rotation has moved on")
        XCTAssertEqual(programme.sortedDays.count, 3)
        XCTAssertEqual(programme.allDays.first(where: \.isBonus)?.sortedPrescriptions.count, 6)
        XCTAssertNotNil(WorkoutService.prescription(forOrder: 0, dayIndex: resumed.dayIndex, in: programme))
        WorkoutService.cancel(resumed, context: restored)
        XCTAssertEqual(WorkoutService.nextUp(for: programme, context: restored).dayIndex, 0)
        XCTAssertEqual(programme.sortedDays.flatMap(\.sortedPrescriptions).count, 18)
    }

    func testBonusHonoursResetAndSessionOnlySwapsStayNonProgressing() throws {
        let c = try context(), p = plan(c)
        let standing = p.sortedDays.flatMap(\.sortedPrescriptions)
        let legPress = try XCTUnwrap(standing.first { $0.exerciseID == "leg_press" })
        legPress.currentLoad = 50; legPress.loadEstimated = false
        let bonus = try XCTUnwrap(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c))
        XCTAssertLessThanOrEqual(try XCTUnwrap(bonus.workingSets(forOrder: 0).first).actualLoad, 50)
        let preview = BaselineService.preview(programme: p, context: c)
        let adjusted = BaselineService.adjusted(preview, percent: -10, bodyweight: 80)
        try BaselineService.apply(adjusted, programme: p, context: c)
        let bonusDay = try XCTUnwrap(p.allDays.first(where: \.isBonus))
        XCTAssertEqual(bonus.workingSets(forOrder: 0).first?.actualLoad, bonusDay.sortedPrescriptions[0].currentLoad)
        let def = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "db_bench"))
        WorkoutService.swap(prescription: bonusDay.sortedPrescriptions[1], to: def, scope: .thisSession,
                            input: input, session: bonus, programme: p, context: c)
        XCTAssertTrue(bonus.workingSets(forOrder: 1).allSatisfy { $0.prescribedRIR == 3 && !$0.countsForProgression && $0.excludesProgrammeProgression })
    }

    func testBonusDoesNotOverwriteStartedWorkoutAndOnlyThreeDayEssentialsOffersIt() throws {
        let c = try context(), p = plan(c)
        let session = try XCTUnwrap(WorkoutService.session(for: p, week: 1, dayIndex: 0, context: c))
        WorkoutService.start(session, context: c)
        session.workingSets(forOrder: 0).first?.completed = true
        XCTAssertNil(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c))
        XCTAssertTrue(session.workingSets(forOrder: 0).first?.completed == true)
        WorkoutService.cancel(session, context: c)
        var four = input; four.daysPerWeek = 4
        let fourDay = WorkoutService.insert(ProgrammeFactory.make(input: four), into: c)
        XCTAssertNil(WorkoutService.makeEssentialsBonus(programme: fourDay, input: four, context: c))
        var standard = input; standard.essentials = false
        let other = WorkoutService.insert(ProgrammeFactory.make(input: standard), into: c)
        XCTAssertNil(WorkoutService.makeEssentialsBonus(programme: other, input: standard, context: c))
    }

    func testBonusRemainsOptionalAfterFinalScheduledWorkout() throws {
        let c = try context(), p = plan(c)
        p.totalWeeks = 1
        _ = WorkoutService.skipRemainingWeek(programme: p, week: 1, context: c)
        XCTAssertNil(WorkoutService.weekPlan(for: p, context: c))
        let bonus = try XCTUnwrap(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c))
        WorkoutService.start(bonus, context: c)
        bonus.workingSets(forOrder: 0).first?.completed = true
        XCTAssertNotNil(WorkoutService.complete(bonus, programme: p, context: c))
        XCTAssertNil(WorkoutService.weekPlan(for: p, context: c))
        XCTAssertEqual(ProgrammeInsights.snapshot(programme: p, sessions: try c.fetch(FetchDescriptor<WorkoutSession>())).totalSlots, 3)
    }

    func testBonusKeepsItsOwnExerciseChoicesAndLearnedLoadsWithoutChangingBaseDays() throws {
        let c = try context(), p = plan(c)
        let bonus = try XCTUnwrap(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c))
        let day = try XCTUnwrap(p.allDays.first(where: \.isBonus))
        let slot = day.sortedPrescriptions[1]
        let def = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "incline_machine_press"))
        WorkoutService.swap(prescription: slot, to: def, scope: .futureWeeks, input: input, session: bonus, programme: p, context: c)
        slot.setupNotes = "Seat 4"
        WorkoutService.start(bonus, context: c)
        for row in bonus.workingSets(forOrder: 1) { row.actualLoad = 25; row.completed = true }
        _ = WorkoutService.complete(bonus, programme: p, context: c)
        let next = try XCTUnwrap(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c))
        XCTAssertEqual(next.workingSets(forOrder: 1).first?.exerciseID, def.id)
        XCTAssertEqual(next.workingSets(forOrder: 1).first?.actualLoad, 25)
        XCTAssertEqual(day.sortedPrescriptions[1].setupNotes, "Seat 4")
        XCTAssertEqual(p.sortedDays.count, 3)
    }

    func testSetupResetPreviewStaysDetachedAndConfirmationStartsWithReviewedLoads() throws {
        let c = try context(), old = plan(c)
        let bench = old.sortedDays[0].sortedPrescriptions[1]
        let now = Date()
        let past = history(bench, programme: old, load: 100, date: now.addingTimeInterval(-86400), context: c)
        try c.save()
        var setup = input
        setup.units = .lb; setup.bodyweight = 220; setup.experience = .advanced
        let draft = WorkoutService.draft(ProgrammeFactory.make(input: setup))
        draft.applyDesign(.fallback(reason: "Essentials"))
        let preview = BaselineService.preview(programme: draft, context: c, now: now, setupInput: setup)
        XCTAssertNil(draft.modelContext)
        XCTAssertEqual(preview.count, 18)
        XCTAssertTrue(old.isActive)
        XCTAssertEqual(try c.fetch(FetchDescriptor<Programme>()).count, 1)
        XCTAssertNil(BaselineService.resetDate(context: c))
        XCTAssertTrue(past.sortedLogs.allSatisfy(\.isPR))
        XCTAssertEqual(try c.fetch(FetchDescriptor<TrainingProfile>()).first?.units, .kg)
        let proposedBench = try XCTUnwrap(preview.first { $0.prescription.exerciseID == "bb_bench" })
        XCTAssertGreaterThan(proposedBench.load, 170, "Historical kg loads must be converted to the new programme's lb")
        XCTAssertLessThan(proposedBench.load, 205)
        let squat = try XCTUnwrap(preview.first { $0.prescription.exerciseID == "back_squat" })
        let def = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "back_squat"))
        XCTAssertEqual(squat.load, StrengthStandards.coldStartLoad(def: def, repRange: (squat.prescription.repMin, squat.prescription.repMax), input: setup),
                       "Missing history uses the new questionnaire, not the old saved profile")
        let adjusted = BaselineService.adjusted(preview, percent: -10, bodyweight: setup.bodyweight)
        try BaselineService.activateDraft(draft, suggestions: adjusted, input: setup, context: c, now: now)
        XCTAssertFalse(old.isActive)
        XCTAssertTrue(draft.isActive)
        XCTAssertEqual(try c.fetch(FetchDescriptor<Programme>()).filter(\.isActive).count, 1)
        XCTAssertEqual(draft.sortedDays.flatMap(\.sortedPrescriptions).count, 18)
        XCTAssertEqual(try c.fetch(FetchDescriptor<TrainingProfile>()).first?.units, .lb)
        XCTAssertNotNil(BaselineService.resetDate(context: c))
        XCTAssertTrue(past.isComplete)
        XCTAssertTrue(past.sortedLogs.allSatisfy { $0.actualLoad == 100 && !$0.isPR })
        for item in adjusted {
            XCTAssertEqual(item.prescription.currentLoad, item.load)
            XCTAssertEqual(item.prescription.loadSource, .resetEstimate)
        }
        let session = try XCTUnwrap(WorkoutService.session(for: draft, week: 1, dayIndex: 0, context: c))
        XCTAssertEqual(session.workingSets(forOrder: 1).first?.actualLoad, draft.sortedDays[0].sortedPrescriptions[1].currentLoad)
    }

    func testSetupResetRejectsOpenWorkoutOrIncompletePreviewWithoutArchivingAnything() throws {
        let c = try context(), old = plan(c)
        let draft = WorkoutService.draft(ProgrammeFactory.make(input: input))
        let preview = BaselineService.preview(programme: draft, context: c, setupInput: input)
        XCTAssertThrowsError(try BaselineService.activateDraft(draft, suggestions: Array(preview.dropLast()), input: input, context: c))
        XCTAssertTrue(old.isActive)
        XCTAssertEqual(try c.fetch(FetchDescriptor<Programme>()).count, 1)
        let open = try XCTUnwrap(WorkoutService.session(for: old, week: 1, dayIndex: 0, context: c))
        WorkoutService.start(open, context: c)
        XCTAssertThrowsError(try BaselineService.activateDraft(draft, suggestions: preview, input: input, context: c))
        XCTAssertNil(draft.modelContext)
        XCTAssertTrue(old.isActive)
        XCTAssertNil(BaselineService.resetDate(context: c))
        XCTAssertEqual(try c.fetch(FetchDescriptor<Programme>()).count, 1)
    }

    func testRebuildCanStartThroughTheSameReviewedResetFlow() throws {
        let c = try context()
        let draft = RebuildService.draft(input: input)
        XCTAssertTrue(draft.isRebuild)
        XCTAssertNil(draft.modelContext)
        XCTAssertTrue(draft.sortedDays.flatMap(\.sortedPrescriptions).allSatisfy { $0.baseSets == 2 && !$0.loadEstimated })
        XCTAssertFalse(draft.designNote.isEmpty)
        let preview = BaselineService.preview(programme: draft, context: c, setupInput: input)
        try BaselineService.activateDraft(draft, suggestions: preview, input: input, context: c)
        XCTAssertTrue(draft.isRebuild)
        XCTAssertNotNil(draft.baselineResetAt)
        XCTAssertEqual(try c.fetch(FetchDescriptor<Programme>()).count, 1)
    }
}
