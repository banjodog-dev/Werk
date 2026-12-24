import XCTest
import SwiftData
@testable import Werk

@MainActor
final class ProgrammeInsightsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_785_865_200) // 4 Aug 2026, stable test clock

    private func makeProgramme(dayCount: Int = 2) -> Programme {
        let programme = Programme()
        programme.totalWeeks = 12
        programme.accumulationWeeks = 5
        programme.daysPerWeek = dayCount
        programme.startDate = Calendar.current.date(byAdding: .day, value: -14, to: now) ?? now

        programme.days = (0..<dayCount).map { index in
            let day = TrainingDay()
            day.dayIndex = index
            day.name = "Day \(index + 1)"
            day.programme = programme

            let prescription = ExercisePrescription()
            prescription.order = 0
            prescription.exerciseID = "exercise-\(index)"
            prescription.exerciseName = "Exercise \(index + 1)"
            prescription.repMin = 8
            prescription.currentRepTarget = 8
            prescription.blockStartLoad = 100
            prescription.currentLoad = 100
            prescription.loadIncrement = 2.5
            prescription.day = day
            day.prescriptions = [prescription]
            return day
        }
        return programme
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            TrainingProfile.self, Programme.self, TrainingDay.self,
            ExercisePrescription.self, WorkoutSession.self, SetLog.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [config])
    }

    private func session(programme: Programme, week: Int, dayIndex: Int,
                         complete: Bool = true, skipped: Bool = false,
                         dateOffsetDays: Int = 0, load: Double = 100,
                         prescribedReps: Int = 8, isPR: Bool = false) -> WorkoutSession {
        let workout = WorkoutSession()
        workout.programmeID = programme.uuid
        workout.week = week
        workout.blockNumber = Periodization.position(
            week: week,
            accumulationWeeks: programme.accumulationWeeks
        ).blockNumber
        workout.dayIndex = dayIndex
        workout.dayName = "Day \(dayIndex + 1)"
        workout.isComplete = complete
        workout.isSkipped = skipped
        workout.date = Calendar.current.date(byAdding: .day, value: dateOffsetDays, to: now) ?? now

        if complete, let prescription = programme.sortedDays
            .first(where: { $0.dayIndex == dayIndex })?.sortedPrescriptions.first {
            let log = SetLog()
            log.order = prescription.order
            log.exerciseID = prescription.exerciseID
            log.exerciseName = prescription.exerciseName
            log.prescribedLoad = load
            log.actualLoad = load
            log.prescribedReps = prescribedReps
            log.actualReps = prescribedReps
            log.completed = true
            log.isPR = isPR
            log.session = workout
            workout.setLogs = [log]
        }
        return workout
    }

    func testBlockAdherenceUsesUniqueResolvedSlotsAndOnlyCreditedTravel() {
        let programme = makeProgramme(dayCount: 4)
        let workout = session(programme: programme, week: 1, dayIndex: 0)
        let skip = session(programme: programme, week: 1, dayIndex: 1, complete: false, skipped: true)
        let travel = session(programme: programme, week: 1, dayIndex: 2)
        travel.isTravel = true
        let extra = session(programme: programme, week: 1, dayIndex: 3)
        extra.isTravel = true
        extra.countsTowardProgrammeWeek = false
        let bonus = session(programme: programme, week: 1, dayIndex: 3)
        bonus.isBonus = true
        XCTAssertNil(BlockAdherence(programme: programme, sessions: [extra, bonus]).fraction)
        let adherence = BlockAdherence(programme: programme, sessions: [workout, workout, skip, travel, extra, bonus])
        XCTAssertEqual(adherence.trained, 2)
        XCTAssertEqual(adherence.resolved, 3)
        XCTAssertEqual(adherence.fraction, 2.0 / 3.0)
    }

    func testOverviewUsesTheScheduledBlockAndExcludesHoldsAndOneOffsFromTarget() throws {
        let programme = makeProgramme(dayCount: 3)
        let days = programme.sortedDays
        let first = try XCTUnwrap(days[0].sortedPrescriptions.first)
        first.sets = 4
        days[1].sortedPrescriptions.first?.metricRaw = SetMetric.duration.rawValue
        days[2].sortedPrescriptions.first?.oneOff = true
        let sessions = days.map { session(programme: programme, week: 1, dayIndex: $0.dayIndex, dateOffsetDays: -9) }
        let recent = session(programme: programme, week: 2, dayIndex: 0, load: 110)
        let skipped = session(programme: programme, week: 2, dayIndex: 1, complete: false, skipped: true)
        let metrics = LogMetrics(programme: programme, sessions: sessions + [recent, skipped],
                                 experience: .intermediate, now: now)
        XCTAssertEqual(metrics.target, 4)
        XCTAssertEqual(metrics.weeks.last?.count, 1)
        XCTAssertEqual(metrics.adherence.slots.count, 18)
        XCTAssertEqual(Array(metrics.adherence.slots.prefix(6)), [.trained, .trained, .trained, .trained, .skipped, .remaining])
        XCTAssertEqual(metrics.adherence.fraction, 0.8)
        XCTAssertEqual(metrics.trend?.points.count, 2)
        XCTAssertTrue(metrics.headline.contains(first.exerciseName))
        XCTAssertTrue(metrics.headline.contains("10"))
    }

    func testOverviewDoesNotAwardReadinessForFutureOrRecoverySessions() {
        let programme = makeProgramme()
        let future = session(programme: programme, week: 1, dayIndex: 0, dateOffsetDays: 1)
        let activity = session(programme: programme, week: 1, dayIndex: 1)
        activity.recoveryActivity = "Walk"
        let metrics = LogMetrics(programme: programme, sessions: [activity, future], experience: .beginner, now: now)
        XCTAssertNil(metrics.readiness.score)
        XCTAssertNil(metrics.trend)
        XCTAssertTrue(metrics.muscles.isEmpty)
        XCTAssertEqual(metrics.adherence.resolved, 0)
        XCTAssertEqual(metrics.target, 0, "Opening week prescribes RIR 3")
    }

    func testOverviewRecoverySharesTheMuscleMapDecayAndExpiresAfterSevenDays() throws {
        let programme = makeProgramme()
        let workout = session(programme: programme, week: 1, dayIndex: 0)
        func metrics(hours: Double) -> LogMetrics {
            LogMetrics(programme: programme, sessions: [workout], experience: .intermediate,
                       now: now.addingTimeInterval(hours * 3600))
        }
        let initial = try XCTUnwrap(metrics(hours: 0).muscles.first)
        XCTAssertEqual(initial.muscle, .chest)
        let later = try XCTUnwrap(metrics(hours: 48).muscles.first)
        XCTAssertGreaterThan(later.fraction, initial.fraction)
        XCTAssertTrue(metrics(hours: 192).muscles.isEmpty)
    }

    func testLowerSessionLeavesPartialRecoveryInTheReadinessArc() throws {
        let programme = makeProgramme()
        let workout = session(programme: programme, week: 1, dayIndex: 0)
        workout.setLogs = [Muscle.calves, .glutes].flatMap { muscle in
            (0..<4).map { index in
                let log = SetLog()
                log.primaryMuscleRaw = muscle.rawValue
                log.setIndex = index
                log.actualReps = 10
                log.rir = 1
                log.completed = true
                return log
            }
        }
        let initial = LogMetrics(programme: programme, sessions: [workout], experience: .intermediate, now: now)
        let nextDay = LogMetrics(programme: programme, sessions: [workout], experience: .intermediate,
                                 now: now.addingTimeInterval(24 * 3600))
        XCTAssertEqual(initial.muscles.map(\.muscle), [.calves, .glutes])
        for muscle in initial.muscles {
            XCTAssertGreaterThan(muscle.fraction, 0.2)
            let later = try XCTUnwrap(nextDay.muscles.first { $0.muscle == muscle.muscle })
            XCTAssertGreaterThan(later.fraction, muscle.fraction)
            XCTAssertLessThan(later.fraction, 1)
        }
        XCTAssertGreaterThan(nextDay.readiness.recovery, initial.readiness.recovery)
        XCTAssertNotEqual(nextDay.readiness.status, "High load")
    }

    func testTrainingScoreRespondsToAllThreeInputsAndCapsExcessVolume() {
        func summary(_ adherence: Double, _ sets: Int, _ recovery: Double) -> TrainingReadiness {
            TrainingReadiness(adherence: adherence, hardSets: sets, target: 60,
                              recovery: [recovery], hasWorkouts: true)
        }
        XCTAssertEqual(summary(1, 60, 1).score, 100)
        XCTAssertEqual(summary(1, 60, 1).status, "Ready")
        XCTAssertEqual(summary(0.5, 60, 1).score, 80)
        XCTAssertEqual(summary(1, 30, 1).score, 85)
        XCTAssertEqual(summary(1, 60, 0.5).score, 85)
        XCTAssertEqual(summary(0.5, 30, 0.5).status, "Building")
        XCTAssertEqual(summary(1, 60, 0.1).status, "High load")
        XCTAssertEqual(summary(1, 100, 1).volume, 1)
        XCTAssertEqual(summary(1, 100, 1).status, "High load")
    }

    func testRecentTonnageUsesBothImplementsAndExcludesWarmupsHoldsAndUntickedRows() throws {
        let programme = makeProgramme()
        let workout = session(programme: programme, week: 1, dayIndex: 0, load: 25)
        let working = try XCTUnwrap(workout.sortedLogs.first)
        working.unitCount = 2
        for index in 0..<3 {
            let log = SetLog()
            log.isWarmup = index == 0
            log.metricRaw = index == 1 ? SetMetric.duration.rawValue : SetMetric.reps.rawValue
            log.completed = index != 2
            log.actualLoad = 50
            log.actualReps = 10
            workout.setLogs?.append(log)
        }
        XCTAssertEqual(LogMetrics.tonnage(workout), 400)
    }

    #if DEBUG
    func testDemoTimelineProducesMultipleWeeksAndPreservesActiveDuration() throws {
        let programme = makeProgramme(dayCount: 4)
        let workouts = (0..<6).map { index in
            session(programme: programme, week: index / 4 + 1, dayIndex: index % 4)
        }
        for workout in workouts { workout.durationSeconds = 2700 }
        DebugSeed.backdateDemo(workouts, programme: programme, now: now)
        XCTAssertEqual(programme.startDate, workouts[0].date)
        let metrics = LogMetrics(programme: programme, sessions: workouts, experience: .intermediate, now: now)
        XCTAssertEqual(metrics.weeks.map(\.count), [0, 0, 0, 2, 2, 2])
        let points = try XCTUnwrap(metrics.trend?.points)
        XCTAssertGreaterThan(try XCTUnwrap(points.last?.date), try XCTUnwrap(points.first?.date))
        for workout in workouts {
            XCTAssertEqual(workout.startedAt, workout.date)
            XCTAssertEqual(try XCTUnwrap(workout.endedAt).timeIntervalSince(workout.date), 2700)
        }
    }

    func testDemoWeekTwoStaysInsideCurrentWeekOnEveryWeekday() throws {
        let programme = makeProgramme(dayCount: 4)
        let workouts = (0..<6).map { index in
            session(programme: programme, week: index / 4 + 1, dayIndex: index % 4)
        }
        let calendar = Calendar(identifier: .gregorian)
        let monday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 21)))
        for day in 0..<7 {
            let clock = try XCTUnwrap(calendar.date(byAdding: .hour, value: day * 24 + 12, to: monday))
            DebugSeed.backdateDemo(workouts, programme: programme, now: clock)
            for workout in workouts where workout.week == 1 {
                XCTAssertLessThan(workout.date, monday)
            }
            for workout in workouts where workout.week == 2 {
                XCTAssertGreaterThanOrEqual(workout.date, monday)
                XCTAssertLessThanOrEqual(workout.date, clock)
            }
        }
    }
    #endif

    func testPartialFinalBlockAndContinuousPlans() {
        let programme = makeProgramme()
        programme.totalWeeks = 8
        let block = TrainingBlock(programme: programme, week: 7)
        XCTAssertEqual(block.weeks, 7...8)
        XCTAssertEqual(block.week, 1)
        for mode in ["essentials", "rebuild"] {
            programme.trainingModeRaw = mode
            let continuous = TrainingBlock(programme: programme, week: 7)
            XCTAssertEqual(continuous.weeks, 1...8)
            XCTAssertEqual(continuous.week, 7)
        }
    }

    func testWeeklyHardSetsUseMondaysAndExcludeWarmupsHoldsAndUnfinishedWork() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        calendar.firstWeekday = 1
        let monday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 8, day: 3)))
        let programme = makeProgramme()
        let previous = session(programme: programme, week: 1, dayIndex: 0)
        previous.date = monday.addingTimeInterval(-1)
        let workout = session(programme: programme, week: 1, dayIndex: 1)
        workout.date = monday
        for index in 0..<4 {
            let log = SetLog()
            log.actualReps = 8
            log.isWarmup = index == 0
            log.completed = index != 1
            if index == 2 { log.metricRaw = SetMetric.duration.rawValue }
            if index == 3 { log.rir = 3 }
            workout.setLogs?.append(log)
        }
        let weeks = WeeklyHardSets.series(in: [previous, workout], now: monday, calendar: calendar)
        XCTAssertEqual(weeks.last?.start, monday)
        XCTAssertEqual(weeks.map(\.count), [0, 0, 0, 0, 1, 1])
    }

    func testUnconfirmedRebuildEffortIsNotCountedAsHardWork() throws {
        let programme = makeProgramme()
        let workout = session(programme: programme, week: 1, dayIndex: 0)
        workout.isRebuild = true
        let log = try XCTUnwrap(workout.sortedLogs.first)
        log.rir = 2
        XCTAssertEqual(WeeklyHardSets.series(in: [workout], now: now).last?.count, 0)
        log.recoveryRIRConfirmed = true
        XCTAssertEqual(WeeklyHardSets.series(in: [workout], now: now).last?.count, 1)
    }

    func testWorkoutListDistinguishesTravelSkipsAndCompletionInFinalWeek() {
        let programme = makeProgramme(dayCount: 4)
        programme.totalWeeks = 1
        let skip = session(programme: programme, week: 1, dayIndex: 1, complete: false, skipped: true)
        let travel = session(programme: programme, week: 1, dayIndex: 2)
        travel.isTravel = true
        let extra = session(programme: programme, week: 1, dayIndex: 0)
        extra.isTravel = true
        extra.countsTowardProgrammeWeek = false
        let bonus = session(programme: programme, week: 1, dayIndex: 3)
        bonus.isBonus = true
        var sessions = [skip, travel, extra, bonus]
        let open = ProgrammeSchedule(programme: programme, sessions: sessions)
        XCTAssertEqual(open.status(for: 0), .next)
        XCTAssertEqual(open.status(for: 1), .skipped)
        XCTAssertEqual(open.status(for: 2), .travel)
        XCTAssertEqual(open.status(for: 3), .upcoming)
        for index in [0, 2, 3] {
            sessions.append(session(programme: programme, week: 1, dayIndex: index))
        }
        let finished = ProgrammeSchedule(programme: programme, sessions: sessions)
        XCTAssertTrue(finished.isComplete)
        XCTAssertNil(finished.nextDayIndex)
        XCTAssertEqual(finished.resolvedCount, 4)
        XCTAssertEqual(finished.status(for: 1), .skipped)
        XCTAssertEqual(finished.status(for: 2), .completed)
    }

    func testSnapshotFindsFirstUnresolvedSlotAndDoesNotCountDuplicates() {
        let programme = makeProgramme()
        var sessions = [
            session(programme: programme, week: 1, dayIndex: 0, dateOffsetDays: -12),
            session(programme: programme, week: 1, dayIndex: 1, dateOffsetDays: -10),
            session(programme: programme, week: 2, dayIndex: 0, dateOffsetDays: -7),
        ]
        sessions.append(session(programme: programme, week: 1, dayIndex: 0, dateOffsetDays: -11))

        let snapshot = ProgrammeInsights.snapshot(programme: programme, sessions: sessions, now: now)

        XCTAssertEqual(snapshot.currentWeek, 2)
        XCTAssertEqual(snapshot.currentDayIndex, 1)
        XCTAssertEqual(snapshot.currentBlock, 1)
        XCTAssertEqual(snapshot.resolvedSlots, 3, "duplicate sessions must resolve only one programme slot")
        XCTAssertEqual(snapshot.totalSlots, 24)
        XCTAssertEqual(snapshot.sessionsUntilDeload, 7)
        XCTAssertFalse(snapshot.isComplete)
    }

    func testSnapshotEntersSecondBlockAfterFirstDeload() {
        let programme = makeProgramme()
        var sessions: [WorkoutSession] = []
        for week in 1...6 {
            for day in 0..<2 {
                sessions.append(session(programme: programme, week: week, dayIndex: day,
                                        dateOffsetDays: -14 + (week * 2 + day)))
            }
        }

        let snapshot = ProgrammeInsights.snapshot(programme: programme, sessions: sessions, now: now)

        XCTAssertEqual(snapshot.currentWeek, 7)
        XCTAssertEqual(snapshot.currentBlock, 2)
        XCTAssertEqual(snapshot.resolvedSlots, 12)
        XCTAssertEqual(snapshot.sessionsUntilDeload, 10)
    }

    func testRecentAdaptationDetectsNextLoadIncrease() throws {
        let programme = makeProgramme(dayCount: 1)
        let prescription = try XCTUnwrap(programme.sortedDays.first?.sortedPrescriptions.first)
        prescription.currentLoad = 102.5
        prescription.currentRepTarget = 8
        let workout = session(programme: programme, week: 3, dayIndex: 0,
                              dateOffsetDays: -1, load: 100, prescribedReps: 12, isPR: true)

        let adaptation = try XCTUnwrap(
            ProgrammeInsights.recentAdaptations(programme: programme, sessions: [workout]).first
        )

        XCTAssertEqual(adaptation.kind, .load)
        XCTAssertEqual(adaptation.nextLoad, 102.5, accuracy: 0.001)
        XCTAssertTrue(adaptation.isPersonalRecord)
    }

    func testAssistanceReductionCountsAsAdvancing() throws {
        let programme = makeProgramme(dayCount: 1)
        let prescription = try XCTUnwrap(programme.sortedDays.first?.sortedPrescriptions.first)
        prescription.loadModeRaw = LoadMode.assisted.rawValue
        prescription.blockStartLoad = 20
        prescription.currentLoad = 17.5
        let workout = session(programme: programme, week: 1, dayIndex: 0,
                              dateOffsetDays: -2, load: 20)

        let snapshot = ProgrammeInsights.snapshot(programme: programme, sessions: [workout], now: now)

        XCTAssertEqual(snapshot.liftsAdvancedInBlock, 1,
                       "less assistance is harder and should read as programme progress")
        XCTAssertEqual(snapshot.liftsHeldInBlock, 0)
    }

    func testRecentAdaptationDistinguishesAutoregulatedBackoffFromHold() throws {
        let programme = makeProgramme(dayCount: 1)
        let prescription = try XCTUnwrap(programme.sortedDays.first?.sortedPrescriptions.first)
        prescription.currentLoad = 95
        let workout = session(programme: programme, week: 3, dayIndex: 0,
                              dateOffsetDays: -1, load: 100, prescribedReps: 8)

        let adaptation = try XCTUnwrap(
            ProgrammeInsights.recentAdaptations(programme: programme, sessions: [workout]).first
        )

        XCTAssertEqual(adaptation.kind, .backoff)
    }

    func testDashboardReaderHandlesSeveralWeeksOfSavedSetLogs() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let programme = makeProgramme(dayCount: 4)
        context.insert(programme)

        // Five complete weeks, with enough rows per workout to exercise relationship prefetching
        // rather than only the scalar scheduling path.
        for week in 1...5 {
            for dayIndex in 0..<4 {
                let workout = session(
                    programme: programme,
                    week: week,
                    dayIndex: dayIndex,
                    dateOffsetDays: -40 + week * 4 + dayIndex,
                    isPR: week == 5
                )
                let seed = try XCTUnwrap(workout.setLogs?.first)
                var logs = [seed]
                for setIndex in 1..<24 {
                    let log = SetLog()
                    log.order = 0
                    log.setIndex = setIndex
                    log.exerciseID = seed.exerciseID
                    log.exerciseName = seed.exerciseName
                    log.prescribedLoad = seed.prescribedLoad
                    log.actualLoad = seed.actualLoad
                    log.prescribedReps = seed.prescribedReps
                    log.actualReps = seed.actualReps
                    log.completed = true
                    log.session = workout
                    logs.append(log)
                }
                workout.setLogs = logs
                context.insert(workout)
            }
        }
        try context.save()

        let reader = ProgrammeDashboardReader(modelContainer: container)
        let started = ContinuousClock.now
        let dashboard = await reader.read(programmeID: programme.uuid, now: now)
        let elapsed = started.duration(to: .now)

        let unwrapped = try XCTUnwrap(dashboard)
        XCTAssertEqual(unwrapped.insight.currentWeek, 6)
        XCTAssertEqual(unwrapped.insight.resolvedSlots, 20)
        XCTAssertEqual(unwrapped.insight.personalRecordSetsInBlock, 4)
        XCTAssertLessThan(elapsed, .seconds(5), "a multi-week dashboard should be assembled in one prefetched pass")
    }
}
