import XCTest
import SwiftData
@testable import Werk

/// Exercises the full SwiftData loop: generate → materialise → build session → log → complete →
/// auto-progress, against an in-memory store.
@MainActor
final class IntegrationTests: XCTestCase {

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

    func testFactoryProducesBalancedProgramme() {
        let bp = ProgrammeFactory.make(input: input)
        XCTAssertEqual(bp.days.count, 4)
        XCTAssertTrue(bp.days.allSatisfy { !$0.exercises.isEmpty }, "every day has exercises")
        // 60-min session ⇒ ~5 exercises/day.
        XCTAssertTrue(bp.days.allSatisfy { (4...6).contains($0.exercises.count) })
        // Every prescription resolves to a real catalog id.
        let catalog = ExerciseCatalog.shared
        for day in bp.days {
            for ex in day.exercises { XCTAssertNotNil(catalog.exercise(id: ex.exerciseID)) }
        }
    }

    func testGenerateLogProgressLoop() throws {
        let context = try makeContext()
        let blueprint = ProgrammeFactory.make(input: input)
        let programme = WorkoutService.insert(blueprint, into: context)
        XCTAssertTrue(programme.isActive)
        XCTAssertEqual(programme.sortedDays.count, 4)

        // Week 1, day 0 is up first.
        let next = WorkoutService.nextUp(for: programme, context: context)
        XCTAssertEqual(next.week, 1)
        XCTAssertEqual(next.dayIndex, 0)

        guard let session = WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context) else {
            return XCTFail("could not build session")
        }
        XCTAssertFalse(session.sortedLogs.isEmpty)

        let firstPx = programme.sortedDays[0].sortedPrescriptions[0]
        XCTAssertEqual(firstPx.role, .primary)
        let startLoad = firstPx.currentLoad
        XCTAssertGreaterThan(startLoad, 0, "primary compound seeded with a starting load")

        // Crush every working set (well past the rep ceiling) → engine should add load.
        for log in session.sortedLogs where !log.isWarmup {
            log.actualReps = 30
            log.rir = 1
            log.completed = true
        }
        WorkoutService.complete(session, programme: programme, context: context)
        XCTAssertTrue(session.isComplete)
        XCTAssertGreaterThan(firstPx.currentLoad, startLoad, "load progressed after a strong session")
        XCTAssertEqual(firstPx.currentRepTarget, firstPx.repMin, "reps reset to floor after adding load")

        // Scheduling advances to the next day.
        let next2 = WorkoutService.nextUp(for: programme, context: context)
        XCTAssertEqual(next2.dayIndex, 1)
        XCTAssertEqual(next2.week, 1)
    }

    func testSwapReplacesExerciseInPrescriptionAndSession() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let p = programme.sortedDays[0].sortedPrescriptions[0]
        let originalID = p.exerciseID
        let alt = ExerciseCatalog.shared
            .candidates(for: p.primaryMuscle, equipment: input.equipment)
            .first { $0.id != originalID }
        let unwrapped = try XCTUnwrap(alt, "an alternative for the same muscle should exist")

        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.swap(prescription: p, to: unwrapped, input: input,
                            session: session, programme: programme, context: context)

        XCTAssertEqual(p.exerciseID, unwrapped.id)
        XCTAssertNotEqual(p.exerciseID, originalID)
        let working = session.sortedLogs.filter { $0.order == 0 && !$0.isWarmup }
        XCTAssertFalse(working.isEmpty)
        XCTAssertTrue(working.allSatisfy { $0.exerciseID == unwrapped.id }, "session rows now reference the swapped exercise")
    }

    func testDeloadBuildOmitsWarmups() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let day = programme.sortedDays[0]

        let normal = WorkoutService.build(day: day, programme: programme, week: 1, context: context)
        let deload = WorkoutService.build(day: day, programme: programme, week: 6, context: context)
        let normalWarmups = normal.sortedLogs.filter { $0.order == 0 && $0.isWarmup }.count
        let deloadWarmups = deload.sortedLogs.filter { $0.order == 0 && $0.isWarmup }.count
        XCTAssertGreaterThan(normalWarmups, 0, "compound primary gets warm-ups on a normal week")
        XCTAssertEqual(deloadWarmups, 0, "deload skips warm-ups")
    }
}
