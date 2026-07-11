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
