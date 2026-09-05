import XCTest
import SwiftData
@testable import Werk

/// Regression cover for the "skipped day" bug. The scheduler must pick the next workout from the SET
/// of resolved (week, day) slots — not a raw count — so a duplicate completion, an extra travel
/// session, or training out of order can't shift the rotation forward and orphan a day.
@MainActor
final class SchedulingRegressionTests: XCTestCase {

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            TrainingProfile.self, Programme.self, TrainingDay.self,
            ExercisePrescription.self, WorkoutSession.self, SetLog.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        return ModelContext(container)
    }

    private let input = TrainingInput(
        goal: .hypertrophy, experience: .intermediate, daysPerWeek: 4, sessionMinutes: 60,
        units: .kg, bodyweight: 80, equipment: [.barbell, .dumbbell, .machine, .cable, .pullupBar],
        injuries: "", likes: "", dislikes: ""
    )

    /// Build → start → complete the session for a specific (week, day). Called twice for the same
    /// slot, it produces a duplicate resolved session (the real-world "I trained that day twice").
    @discardableResult
    private func completeDay(_ programme: Programme, week: Int, dayIndex: Int, context: ModelContext) -> Bool {
        guard let s = WorkoutService.session(for: programme, week: week, dayIndex: dayIndex, context: context) else { return false }
        WorkoutService.start(s, context: context)
        for log in s.sortedLogs where !log.isWarmup { log.actualReps = log.prescribedReps; log.completed = true }
        WorkoutService.complete(s, programme: programme, context: context)
        return true
    }

    func testDuplicateResolvedSessionDoesNotShiftSchedule() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let dayCount = programme.sortedDays.count
        XCTAssertGreaterThan(dayCount, 1)

        // Finish every day of week 1...
        for d in 0..<dayCount { completeDay(programme, week: 1, dayIndex: d, context: context) }
        // ...then complete day 1 a SECOND time — the duplicate that used to roll the count forward.
        completeDay(programme, week: 1, dayIndex: 1, context: context)

        let next = WorkoutService.nextUp(for: programme, context: context)
        XCTAssertEqual(next.week, 2)
        XCTAssertEqual(next.dayIndex, 0, "a duplicate week-1 completion must not shift week 2's start")

        let plan = try XCTUnwrap(WorkoutService.weekPlan(for: programme, context: context))
        XCTAssertEqual(plan.week, 2)
        XCTAssertEqual(plan.recommendedDayIndex, 0)
    }

    func testNextUpBackfillsTheMissingDayOfAPartlyDoneWeek() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let dayCount = programme.sortedDays.count
        let last = dayCount - 1

        // Week 1 complete; week 2 missing ONLY the last day (the user's actual situation with Legs B).
        for d in 0..<dayCount { completeDay(programme, week: 1, dayIndex: d, context: context) }
        for d in 0..<last { completeDay(programme, week: 2, dayIndex: d, context: context) }

        let plan = try XCTUnwrap(WorkoutService.weekPlan(for: programme, context: context))
        XCTAssertEqual(plan.week, 2)
        XCTAssertEqual(plan.recommendedDayIndex, last, "the one unfinished day of week 2 is served, not week 3")
    }

    func testSchedulerReachesEveryDayEvenWhenDaysPerWeekIsStale() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let dayCount = programme.sortedDays.count
        programme.daysPerWeek = dayCount - 1   // stale stored value must not affect the schedule

        var reached = Set<Int>()
        for _ in 0..<dayCount {
            let plan = try XCTUnwrap(WorkoutService.weekPlan(for: programme, context: context))
            reached.insert(plan.recommendedDayIndex)
            completeDay(programme, week: plan.week, dayIndex: plan.recommendedDayIndex, context: context)
        }
        XCTAssertEqual(reached, Set(0..<dayCount), "every training day is scheduled once per cycle — none orphaned")
    }

    /// A skip resolves the final accumulation slot without running the progression engine. The
    /// following session must still materialise as a real deload rather than merely changing its
    /// badge/RIR while retaining full-volume progression numbers.
    func testDeloadMaterializesAfterPriorSlotWasSkipped() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let day = try XCTUnwrap(programme.sortedDays.first)
        let p = try XCTUnwrap(day.sortedPrescriptions.first { $0.currentLoad > 0 })
        let baselineLoad = p.currentLoad
        let expectedLoad = ProgressionEngine.deloadLoad(
            currentLoad: baselineLoad, loadIncrement: p.loadIncrement, loadMode: p.loadMode)
        let expectedSets = max(1, Int((Double(p.baseSets) * 0.5).rounded()))

        let prior = try XCTUnwrap(WorkoutService.session(
            for: programme, week: programme.accumulationWeeks,
            dayIndex: day.dayIndex, context: context))
        WorkoutService.skip(prior, programme: programme, context: context)

        let deload = WorkoutService.build(
            day: day, programme: programme, week: programme.accumulationWeeks + 1, context: context)
        let rows = deload.workingSets(forOrder: p.order)

        XCTAssertEqual(rows.count, expectedSets, "deload volume comes from baseSets even without staged state")
        XCTAssertTrue(rows.allSatisfy { abs($0.prescribedLoad - expectedLoad) < 0.001 })
        XCTAssertTrue(rows.allSatisfy { $0.prescribedReps == p.repMin })
        XCTAssertTrue(rows.allSatisfy { abs($0.rir - 4.5) < 0.001 })
        XCTAssertTrue(rows.allSatisfy { $0.specialSet == .none }, "deload suppresses intensity techniques")
    }

    /// Completing a duplicate/backfilled older slot is legitimate history, but the standing
    /// prescription has already moved beyond it and must not be progressed a second time.
    func testOlderDuplicateCompletionCannotOverwriteNewerPrescriptionState() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let day = try XCTUnwrap(programme.sortedDays.first)
        let p = try XCTUnwrap(day.sortedPrescriptions.first)

        completeDay(programme, week: 1, dayIndex: day.dayIndex, context: context)
        completeDay(programme, week: 2, dayIndex: day.dayIndex, context: context)
        let snapshot = (load: p.currentLoad, reps: p.currentRepTarget, sets: p.sets,
                        rir: p.currentRIR, blockStart: p.blockStartLoad)

        completeDay(programme, week: 1, dayIndex: day.dayIndex, context: context)

        XCTAssertEqual(p.currentLoad, snapshot.load, accuracy: 0.001)
        XCTAssertEqual(p.currentRepTarget, snapshot.reps)
        XCTAssertEqual(p.sets, snapshot.sets)
        XCTAssertEqual(p.currentRIR, snapshot.rir, accuracy: 0.001)
        XCTAssertEqual(p.blockStartLoad, snapshot.blockStart, accuracy: 0.001)
    }

    func testMondayCarryoverOffersAnExplicitChoiceWithoutAutoSkipping() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let dayCount = programme.sortedDays.count
        let first = try XCTUnwrap(WorkoutService.session(
            for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.start(first, context: context)
        for row in first.sortedLogs where !row.isWarmup {
            row.actualReps = row.prescribedReps
            row.completed = true
        }
        WorkoutService.complete(first, programme: programme, context: context)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        func date(_ day: Int, hour: Int = 12) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 8, day: day, hour: hour))!
        }
        first.date = date(16) // Sunday; the next calendar week begins Monday 17 August.

        let plan = try XCTUnwrap(WorkoutService.weekPlan(for: programme, context: context))
        let carryover = try XCTUnwrap(WorkoutService.calendarCarryover(
            for: programme, plan: plan, context: context, now: date(18), calendar: calendar))

        XCTAssertEqual(carryover.week, 1)
        XCTAssertEqual(carryover.nextWeek, 2)
        XCTAssertEqual(carryover.remainingDayIndices.count, dayCount - 1)
        XCTAssertFalse(carryover.isDeload)
        XCTAssertFalse(first.isSkipped, "detecting Monday carryover never changes state by itself")

        // If the week only began after this Monday, there is nothing stale to ask about.
        first.date = date(17, hour: 10)
        XCTAssertNil(WorkoutService.calendarCarryover(
            for: programme, plan: plan, context: context, now: date(18), calendar: calendar))
    }

    func testFinishingCarriedDeloadSkipsRemainderAndStagesNewBlock() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let day = try XCTUnwrap(programme.sortedDays.first)
        let p = try XCTUnwrap(day.sortedPrescriptions.first { $0.loadMode == .total && $0.currentLoad > 0 })
        p.currentLoad = 90
        p.blockStartLoad = 100
        p.currentRepTarget = p.repMin
        p.currentRIR = 4.5
        p.sets = max(1, Int((Double(p.baseSets) * 0.5).rounded()))
        let expectedNewBlockLoad = p.blockStartLoad

        let skipped = WorkoutService.skipRemainingWeek(
            programme: programme, week: programme.accumulationWeeks + 1, context: context)

        XCTAssertEqual(skipped, programme.sortedDays.count)
        XCTAssertEqual(p.currentLoad, expectedNewBlockLoad, accuracy: 0.001)
        XCTAssertEqual(p.currentRepTarget, p.repMin)
        XCTAssertEqual(p.sets, p.baseSets)
        XCTAssertEqual(p.currentRIR, Periodization.targetRIR(at: Periodization.position(
            week: programme.accumulationWeeks + 2,
            accumulationWeeks: programme.accumulationWeeks)), accuracy: 0.001)
        let markers = (try? context.fetch(FetchDescriptor<WorkoutSession>())) ?? []
        XCTAssertEqual(markers.filter {
            $0.week == programme.accumulationWeeks + 1 && $0.isSkipped
        }.count, programme.sortedDays.count)
    }

    func testNewBlockUsesDemonstratedSecondWeekLoadInsteadOfAutomaticBump() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let day = try XCTUnwrap(programme.sortedDays.first)
        let p = try XCTUnwrap(day.sortedPrescriptions.first {
            $0.loadMode == .total && $0.metric == .reps && $0.unitCount == 1 && $0.currentLoad > 0
        })
        let demonstrated = p.blockStartLoad + p.loadIncrement

        let reference = WorkoutSession()
        reference.programmeID = programme.uuid
        reference.week = 2
        reference.dayIndex = day.dayIndex
        reference.isComplete = true
        context.insert(reference)

        let log = SetLog()
        log.order = p.order
        log.exerciseID = p.exerciseID
        log.exerciseName = p.exerciseName
        log.actualLoad = demonstrated
        log.actualReps = p.repMin
        log.rir = 3
        log.completed = true
        log.countsForProgression = true
        log.loadModeRaw = p.loadModeRaw
        log.bodyweightAtTime = input.bodyweight
        log.bodyweightFactor = p.bodyweightFactor
        log.unitCount = p.unitCount
        log.session = reference
        reference.setLogs = [log]
        context.insert(log)

        // Reproduce the end-of-deload state, then explicitly close the carried deload week.
        p.currentLoad = ProgressionEngine.deloadLoad(
            currentLoad: demonstrated, loadIncrement: p.loadIncrement, loadMode: p.loadMode)
        p.currentRepTarget = p.repMin
        p.currentRIR = 4.5
        p.sets = max(1, Int((Double(p.baseSets) * 0.5).rounded()))
        try context.save()

        _ = WorkoutService.skipRemainingWeek(
            programme: programme, week: programme.accumulationWeeks + 1, context: context)

        XCTAssertEqual(p.currentLoad, demonstrated, accuracy: 0.001,
                       "Week 7 should restart from demonstrated Week-2 work, not add a blanket percentage")
        XCTAssertEqual(p.blockStartLoad, demonstrated, accuracy: 0.001)
    }

    func testLaunchRepairCorrectsAlreadyStagedOpenWeekSevenAndRebuildsRows() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let day = try XCTUnwrap(programme.sortedDays.first)
        let p = try XCTUnwrap(day.sortedPrescriptions.first {
            $0.loadMode == .total && $0.metric == .reps && $0.unitCount == 1 && $0.currentLoad > 0
        })
        let demonstrated = p.blockStartLoad

        // Resolve Weeks 1–6 so the live schedule is already at Week 7. Week 2 carries the reference
        // performance for this slot; all other markers merely establish schedule position.
        for week in 1...programme.accumulationWeeks + 1 {
            for scheduledDay in programme.sortedDays {
                let marker = WorkoutSession()
                marker.programmeID = programme.uuid
                marker.week = week
                marker.dayIndex = scheduledDay.dayIndex
                marker.dayName = scheduledDay.name
                if week == 2 && scheduledDay.dayIndex == day.dayIndex {
                    marker.isComplete = true
                    let log = SetLog()
                    log.order = p.order
                    log.exerciseID = p.exerciseID
                    log.exerciseName = p.exerciseName
                    log.actualLoad = demonstrated
                    log.actualReps = p.repMin
                    log.rir = 3
                    log.completed = true
                    log.countsForProgression = true
                    log.loadModeRaw = p.loadModeRaw
                    log.bodyweightAtTime = input.bodyweight
                    log.bodyweightFactor = p.bodyweightFactor
                    log.unitCount = p.unitCount
                    log.session = marker
                    marker.setLogs = [log]
                    context.insert(log)
                } else {
                    marker.isSkipped = true
                }
                context.insert(marker)
            }
        }

        let legacyInflated = demonstrated + p.loadIncrement * 4
        p.currentLoad = legacyInflated
        p.blockStartLoad = legacyInflated
        p.currentRepTarget = p.repMin
        p.currentRIR = 3
        p.sets = p.baseSets
        let pending = WorkoutService.build(
            day: day, programme: programme, week: programme.accumulationWeeks + 2,
            context: context)
        XCTAssertTrue(pending.workingSets(forOrder: p.order).allSatisfy {
            abs($0.prescribedLoad - legacyInflated) < 0.001
        })

        let suiteName = "WerkTests.new-block-repair.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let repaired = WorkoutService.repairOpenLegacyNewBlockSeedIfNeeded(
            programme, context: context, defaults: defaults)

        XCTAssertGreaterThan(repaired, 0)
        XCTAssertEqual(p.currentLoad, demonstrated, accuracy: 0.001)
        XCTAssertEqual(p.blockStartLoad, demonstrated, accuracy: 0.001)
        XCTAssertTrue(pending.workingSets(forOrder: p.order).allSatisfy {
            abs($0.prescribedLoad - demonstrated) < 0.001
        }, "an untouched materialised Week-7 session should show the repaired load immediately")

        p.currentLoad = demonstrated + p.loadIncrement
        XCTAssertEqual(WorkoutService.repairOpenLegacyNewBlockSeedIfNeeded(
            programme, context: context, defaults: defaults), 0)
        XCTAssertEqual(p.currentLoad, demonstrated + p.loadIncrement, accuracy: 0.001,
                       "the one-time repair must never overwrite a later manual change")
    }

    func testPruneRemovesOrphanedInProgressForResolvedSlotsOnly() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)

        completeDay(programme, week: 1, dayIndex: 0, context: context)
        // An in-progress session for the already-resolved w1d0 slot → orphan, should be pruned.
        _ = WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context)
        // An in-progress session for an unresolved slot → legitimate, must survive.
        _ = WorkoutService.session(for: programme, week: 2, dayIndex: 0, context: context)

        WorkoutService.pruneOrphanedSessions(programme, context: context)

        let all = (try? context.fetch(FetchDescriptor<WorkoutSession>())) ?? []
        let inProgress = all.filter { !$0.isComplete && !$0.isSkipped }
        XCTAssertFalse(inProgress.contains { $0.week == 1 && $0.dayIndex == 0 }, "resolved-slot orphan pruned")
        XCTAssertTrue(inProgress.contains { $0.week == 2 && $0.dayIndex == 0 }, "unresolved-slot session kept")
    }

    func testFactoryStoresActualDayCount() {
        let bp = ProgrammeFactory.make(input: input)
        XCTAssertEqual(bp.daysPerWeek, bp.days.count)
    }
}
