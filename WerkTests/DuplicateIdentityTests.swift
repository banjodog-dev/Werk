import XCTest
import SwiftData
@testable import Werk

@MainActor
final class DuplicateIdentityTests: XCTestCase {
    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            TrainingProfile.self, Programme.self, TrainingDay.self,
            ExercisePrescription.self, WorkoutSession.self, SetLog.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: [config]))
    }

    private func programme(uuid: String, revision: Int, in context: ModelContext) -> Programme {
        let p = Programme()
        p.uuid = uuid
        p.templateRevision = revision
        context.insert(p)
        return p
    }

    private func session(dayIndex: Int = 0, date: Date, sets: Int = 1, done: Int = 0,
                         in context: ModelContext) -> WorkoutSession {
        let s = WorkoutSession()
        s.programmeID = "prog"; s.week = 1; s.dayIndex = dayIndex; s.date = date
        context.insert(s)
        s.setLogs = (0..<sets).map { index in
            let row = SetLog()
            row.setIndex = index; row.completed = index < done
            row.session = s
            return row
        }
        return s
    }

    func testPreferredProgrammeMatchesSurvivorWithDifferentRanks() throws {
        let context = try makeContext()
        let a = programme(uuid: "x", revision: 1, in: context)
        let b = programme(uuid: "x", revision: 2, in: context)
        XCTAssertTrue(WorkoutService.preferredProgramme(in: [a, b]) === b)
        XCTAssertTrue(WorkoutService.preferredProgramme(in: [b, a]) === b)
        WorkoutService.deduplicateProgrammes(context: context)
        let left = try context.fetch(FetchDescriptor<Programme>())
        XCTAssertEqual(left.count, 1)
        XCTAssertTrue(left.first === b)
    }

    func testPreferredProgrammeMatchesSurvivorOnTie() throws {
        let context = try makeContext()
        let a = programme(uuid: "x", revision: 1, in: context)
        let b = programme(uuid: "x", revision: 1, in: context)
        try context.save()   // persistent IDs (not temporary ones) are what the tie-break sees on device
        let preferred = try XCTUnwrap(WorkoutService.preferredProgramme(in: [a, b]))
        XCTAssertTrue(preferred === WorkoutService.preferredProgramme(in: [b, a]))
        WorkoutService.deduplicateProgrammes(context: context)
        let left = try context.fetch(FetchDescriptor<Programme>())
        XCTAssertEqual(left.count, 1)
        XCTAssertTrue(left.first === preferred)
    }

    func testDeduplicateSessionsTieKeepsSmallestIdentifier() throws {
        let context = try makeContext()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let a = session(date: date, in: context)
        let b = session(date: date, in: context)
        try context.save()   // persistent IDs, as on device
        let expected = [a, b].min { String(describing: $0.persistentModelID) < String(describing: $1.persistentModelID) }!
        WorkoutService.deduplicateSessions(context: context)
        let left = try context.fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertEqual(left.count, 1)
        XCTAssertTrue(left.first === expected)
    }

    func testDeduplicateSessionsStillPrefersMoreCompletedSets() throws {
        let context = try makeContext()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        _ = session(date: date, sets: 2, done: 0, in: context)
        let more = session(date: date, sets: 2, done: 2, in: context)
        WorkoutService.deduplicateSessions(context: context)
        let left = try context.fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertEqual(left.count, 1)
        XCTAssertTrue(left.first === more)
    }

    func testStableSlotIDSharedByCopiesAndDiffersByDay() throws {
        let context = try makeContext()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let a = session(date: date, in: context)
        let b = session(date: date, in: context)
        let other = session(dayIndex: 1, date: date, in: context)
        XCTAssertEqual(a.stableSlotID, b.stableSlotID)
        XCTAssertNotEqual(a.stableSlotID, other.stableSlotID)
    }
}
