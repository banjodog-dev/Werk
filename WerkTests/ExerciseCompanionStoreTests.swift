import XCTest
import SwiftData
@testable import Werk

/// The companion pane fetch used to sort on `\SetLog.session?.date`, an optional relationship key
/// path, which traps in SwiftData (EXC_BREAKPOINT) the first time the pane mounts.
@MainActor
final class ExerciseCompanionStoreTests: XCTestCase {
    private func makeContext() throws -> ModelContext {
        let schema = Schema([TrainingProfile.self, Programme.self, TrainingDay.self,
                             ExercisePrescription.self, WorkoutSession.self, SetLog.self])
        return ModelContext(try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ]))
    }

    private let day: TimeInterval = 86_400

    @discardableResult
    private func addSession(_ context: ModelContext, programme: Programme, daysAgo: Double, complete: Bool,
                            exerciseID: String = "bb_bench", loads: [Double], warmup: Bool = false) -> WorkoutSession {
        let session = WorkoutSession()
        session.programmeID = programme.uuid
        session.date = Date(timeIntervalSince1970: 2_000_000_000 - daysAgo * day)
        session.startedAt = session.date
        session.isComplete = complete
        context.insert(session)
        for (index, load) in loads.enumerated() {
            let log = SetLog()
            log.exerciseID = exerciseID; log.exerciseName = "Bench"
            log.setIndex = index; log.actualLoad = load; log.actualReps = 8
            log.completed = true; log.isWarmup = warmup
            log.session = session
            context.insert(log)
        }
        return session
    }

    private func makeProgramme(_ context: ModelContext) -> Programme {
        let programme = Programme()
        context.insert(programme)
        return programme
    }

    func testLoadReturnsPastSetsNewestSessionFirstAndExcludesCurrent() async throws {
        let context = try makeContext()
        let programme = makeProgramme(context)
        addSession(context, programme: programme, daysAgo: 14, complete: true, loads: [60, 62.5])
        addSession(context, programme: programme, daysAgo: 7, complete: true, loads: [65, 67.5])
        addSession(context, programme: programme, daysAgo: 3, complete: true, loads: [100], warmup: true)
        addSession(context, programme: programme, daysAgo: 5, complete: false, loads: [70])   // abandoned
        let current = addSession(context, programme: programme, daysAgo: 0, complete: false, loads: [200, 200])
        try context.save()

        let entries = try await ExerciseCompanionStore.loadEntries(
            context: context, exerciseID: "bb_bench", excluding: current.persistentModelID,
            fallbackUnits: programme.units, displayUnits: programme.units)

        XCTAssertEqual(entries.map(\.load), [65, 67.5, 60, 62.5], "newest session first, then set index")
        XCTAssertEqual(entries.map(\.setIndex), [0, 1, 0, 1])
        XCTAssertFalse(entries.contains { $0.load >= 70 }, "current, in-progress and warm-up sets are excluded")

        let result = ExerciseCompanionHistory.summarize(
            entries, excluding: String(describing: current.persistentModelID))
        XCTAssertEqual(result.sessions.count, 2)
        XCTAssertEqual(result.best?.load, 67.5)
    }

    func testLoadScopesToTheExercise() async throws {
        let context = try makeContext()
        let programme = makeProgramme(context)
        addSession(context, programme: programme, daysAgo: 7, complete: true, exerciseID: "deadlift", loads: [140])
        let current = addSession(context, programme: programme, daysAgo: 0, complete: false, loads: [60])
        try context.save()
        let entries = try await ExerciseCompanionStore.loadEntries(
            context: context, exerciseID: "bb_bench", excluding: current.persistentModelID,
            fallbackUnits: programme.units, displayUnits: programme.units)
        XCTAssertTrue(entries.isEmpty)
    }

    func testLoadReadsEveryPageSoAllTimeBestIsFound() async throws {
        let context = try makeContext()
        let programme = makeProgramme(context)
        // Oldest session holds the heaviest set; with a page size of 4 it sits on a later page.
        addSession(context, programme: programme, daysAgo: 100, complete: true, loads: [120])
        for week in 1...6 {
            addSession(context, programme: programme, daysAgo: Double(week) * 7, complete: true, loads: [60, 60, 60])
        }
        let current = addSession(context, programme: programme, daysAgo: 0, complete: false, loads: [60])
        try context.save()
        let entries = try await ExerciseCompanionStore.loadEntries(
            context: context, exerciseID: "bb_bench", excluding: current.persistentModelID,
            fallbackUnits: programme.units, displayUnits: programme.units, pageSize: 4)
        XCTAssertEqual(entries.count, 19)
        XCTAssertEqual(Set(entries.map(\.id)).count, 19, "pages never repeat a set")
        XCTAssertEqual(entries.last?.load, 120, "oldest session sorts last")
        XCTAssertEqual(ExerciseCompanionHistory.summarize(entries, excluding: "none").best?.load, 120)
    }
}
