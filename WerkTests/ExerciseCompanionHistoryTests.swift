import XCTest
@testable import Werk

final class ExerciseCompanionHistoryTests: XCTestCase {
    private func entry(_ id: String, session: String = "previous", day: Double = 1,
                       index: Int = 0, load: Double = 100, reps: Int = 5,
                       rir: Double = 0) -> ExerciseCompanionHistory.Entry {
        .init(id: id, sessionID: session, date: Date(timeIntervalSince1970: day * 86400),
              setIndex: index, load: load, effectiveLoad: load, reps: reps, rir: rir)
    }

    func testGroupsBySessionRatherThanDate() {
        let result = ExerciseCompanionHistory.summarize([
            entry("a"), entry("b", index: 1), entry("c", session: "other")
        ], excluding: "current")
        XCTAssertEqual(result.sessions.count, 2)
        XCTAssertEqual(Set(result.sessions.map(\.id)), ["previous", "other"])
    }

    func testBestUsesEstimatorAndEffectiveLoad() {
        var bodyweight = entry("bodyweight", load: 0)
        bodyweight = .init(id: bodyweight.id, sessionID: "older",
                          date: bodyweight.date, setIndex: 0, load: 0,
                          effectiveLoad: 150, reps: 5, rir: 2)
        let result = ExerciseCompanionHistory.summarize([
            entry("heavy", load: 110, reps: 1), entry("reps", load: 100, reps: 10), bodyweight
        ], excluding: "current")
        XCTAssertEqual(result.sessions.first { $0.id == "previous" }?.best.id, "reps")
        XCTAssertEqual(result.best?.id, "bodyweight")
        XCTAssertEqual(result.best!.e1RM, Estimators.e1RM(load: 150, reps: 5, rir: 2))
    }

    func testTiesPreferNewestThenSetIndexThenIDRegardlessOfInputOrder() {
        let entries = [entry("z", session: "older"),
                       entry("b", session: "new", day: 2, index: 1),
                       entry("a", session: "new", day: 2),
                       entry("c", session: "new", day: 2)]
        for input in [entries, Array(entries.reversed())] {
            let result = ExerciseCompanionHistory.summarize(input, excluding: "current")
            XCTAssertEqual(result.best?.id, "a")
            XCTAssertEqual(result.sessions.first?.best.id, "a")
        }
    }

    func testExcludesWarmupsIncompleteSessionsAndSetsCurrentSessionAndTimedHolds() {
        var warmup = entry("warmup", load: 500); warmup.isWarmup = true
        var incomplete = entry("incomplete", load: 500); incomplete.completed = false
        var open = entry("open", load: 500); open.sessionComplete = false
        var hold = entry("hold", load: 500); hold.isDuration = true
        let result = ExerciseCompanionHistory.summarize([
            warmup, incomplete, open, hold, entry("current", session: "current", load: 500),
            entry("valid")
        ], excluding: "current")
        XCTAssertEqual(result.sessions.count, 1)
        XCTAssertEqual(result.best?.id, "valid")
    }

    func testLimitsMostRecentWithoutLosingOverallBestAndChartsChronologically() {
        let entries = (1...8).map { day in
            entry("set\(day)", session: "session\(day)", day: Double(day), load: day == 1 ? 200 : 100)
        }
        let result = ExerciseCompanionHistory.summarize(entries, excluding: "current", limit: 5)
        XCTAssertEqual(result.sessions.map(\.id), ["session8", "session7", "session6", "session5", "session4"])
        XCTAssertEqual(result.chartPoints.map(\.id), Array(result.sessions.map(\.id).reversed()))
        XCTAssertEqual(result.best?.id, "set1")
        XCTAssertTrue(ExerciseCompanionHistory.summarize(entries, excluding: "current", limit: 0).sessions.isEmpty)
    }

    func testEmptyInput() {
        let result = ExerciseCompanionHistory.summarize([], excluding: "current")
        XCTAssertTrue(result.sessions.isEmpty)
        XCTAssertTrue(result.chartPoints.isEmpty)
        XCTAssertNil(result.best)
    }

    func testSameExerciseReloadRetainsAllDisplayedHistory() {
        let previous = ExerciseCompanionHistory.summarize([
            entry("a"), entry("b", session: "other", day: 2)
        ], excluding: "current")
        let retained = ExerciseCompanionHistory.historyForReload(
            previous, previousExerciseID: "squat", exerciseID: "squat")
        XCTAssertEqual(retained.best?.id, previous.best?.id)
        XCTAssertEqual(retained.sessions.map(\.id), previous.sessions.map(\.id))
        XCTAssertEqual(retained.chartPoints.map(\.id), previous.chartPoints.map(\.id))
    }

    func testChangedOrMissingExerciseClearsDisplayedHistory() {
        let previous = ExerciseCompanionHistory.summarize([entry("a")], excluding: "current")
        for key in ["press", ""] {
            let cleared = ExerciseCompanionHistory.historyForReload(
                previous, previousExerciseID: "squat", exerciseID: key)
            XCTAssertNil(cleared.best)
            XCTAssertTrue(cleared.sessions.isEmpty)
            XCTAssertTrue(cleared.chartPoints.isEmpty)
        }
        let initial = ExerciseCompanionHistory.historyForReload(
            previous, previousExerciseID: nil, exerciseID: "squat")
        XCTAssertNil(initial.best)
        XCTAssertTrue(initial.sessions.isEmpty)
    }
}
