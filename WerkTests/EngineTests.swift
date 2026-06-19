import XCTest
@testable import Werk

final class EstimatorTests: XCTestCase {
    func testE1RMIsAboveLoadAndReasonable() {
        let e = Estimators.e1RM(load: 100, reps: 5, rir: 0)
        XCTAssertGreaterThan(e, 100)
        XCTAssertLessThan(e, 130)   // ~5RM should map to ~112–116
    }

    func testE1RMAccountsForRIR() {
        let toFailure = Estimators.e1RM(load: 100, reps: 5, rir: 0)
        let withReserve = Estimators.e1RM(load: 100, reps: 5, rir: 2)
        XCTAssertGreaterThan(withReserve, toFailure)
    }

    func testRounding() {
        XCTAssertEqual(Estimators.round(101.2, to: 2.5), 100, accuracy: 0.001)   // nearest 2.5
        XCTAssertEqual(Estimators.round(104.0, to: 2.5), 105, accuracy: 0.001)
        XCTAssertEqual(Estimators.round(103.7, to: 2.5), 102.5, accuracy: 0.001) // rounds down — nearer
    }
}

final class PeriodizationTests: XCTestCase {
    func testAccumulationThenDeload() {
        let p1 = Periodization.position(week: 1, accumulationWeeks: 5)
        XCTAssertEqual(p1.blockNumber, 1)
        XCTAssertEqual(p1.accumulationWeek, 1)
        XCTAssertFalse(p1.isDeload)

        let p5 = Periodization.position(week: 5, accumulationWeeks: 5)
        XCTAssertEqual(p5.accumulationWeek, 5)
        XCTAssertFalse(p5.isDeload)

        let p6 = Periodization.position(week: 6, accumulationWeeks: 5)
        XCTAssertTrue(p6.isDeload)
        XCTAssertNil(p6.accumulationWeek)
        XCTAssertEqual(p6.blockNumber, 1)
    }

    func testNewBlockStartsAfterDeload() {
        let p7 = Periodization.position(week: 7, accumulationWeeks: 5)
        XCTAssertEqual(p7.blockNumber, 2)
        XCTAssertEqual(p7.weekInBlock, 1)
        XCTAssertEqual(p7.accumulationWeek, 1)
    }

    func testTargetRIRTightensAcrossBlock() {
        let early = Periodization.targetRIR(at: Periodization.position(week: 1, accumulationWeeks: 5))
        let late = Periodization.targetRIR(at: Periodization.position(week: 5, accumulationWeeks: 5))
        XCTAssertGreaterThan(early, late)
        XCTAssertEqual(Periodization.targetRIR(at: Periodization.position(week: 6, accumulationWeeks: 5)), 4.5)
    }
}

final class ProgressionEngineTests: XCTestCase {
    private func input(load: Double = 100, target: Int = 9, repMin: Int = 8, repMax: Int = 12,
                       actual: Int, rir: Double?, rule: ProgressionRule = .doubleProgression,
                       sets: Int = 4, blockStart: Double = 100) -> ExerciseProgressInput {
        let results = (0..<sets).map {
            WorkingSetResult(prescribedReps: target, actualReps: actual, load: load, rir: rir,
                             completed: $0 < sets)
        }
        return ExerciseProgressInput(repMin: repMin, repMax: repMax, prescribedSets: sets,
                                     currentLoad: load, currentRepTarget: target, loadIncrement: 2.5,
                                     rule: rule, results: results, blockStartLoad: blockStart)
    }

    private let normalCompleted = Periodization.position(week: 2, accumulationWeeks: 5)
    private let normalNext = Periodization.position(week: 3, accumulationWeeks: 5)

    func testAddLoadWhenCeilingCleared() {
        let u = ProgressionEngine.advance(input(target: 12, actual: 12, rir: 1),
                                          completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .addLoad)
        XCTAssertEqual(u.newLoad, 102.5, accuracy: 0.001)
        XCTAssertEqual(u.newRepTarget, 8)   // reps reset to repMin
    }

    func testAddRepsWhenHittingTargetBelowCeiling() {
        let u = ProgressionEngine.advance(input(target: 9, actual: 9, rir: 2),
                                          completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .addReps)
        XCTAssertEqual(u.newRepTarget, 10)
        XCTAssertEqual(u.newLoad, 100, accuracy: 0.001)
    }

    func testHoldWhenMissedButNotOverreached() {
        let u = ProgressionEngine.advance(input(target: 9, actual: 7, rir: 2),
                                          completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .hold)
        XCTAssertEqual(u.newLoad, 100, accuracy: 0.001)
        XCTAssertEqual(u.newRepTarget, 9)
    }

    func testReduceWhenOverreached() {
        let u = ProgressionEngine.advance(input(target: 9, actual: 6, rir: -1),
                                          completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .reduce)
        XCTAssertEqual(u.newLoad, 95, accuracy: 0.001)
    }

    func testDeloadWeek() {
        let toDeload = Periodization.position(week: 6, accumulationWeeks: 5)
        let u = ProgressionEngine.advance(input(target: 12, actual: 12, rir: 1),
                                          completedWeek: Periodization.position(week: 5, accumulationWeeks: 5),
                                          nextWeek: toDeload)
        XCTAssertEqual(u.action, .deload)
        XCTAssertEqual(u.newLoad, 90, accuracy: 0.001)   // 100 * 0.9
        XCTAssertEqual(u.newSets, 2)                     // half of 4
    }

    func testNewBlockWaveRestart() {
        let completed = Periodization.position(week: 6, accumulationWeeks: 5)  // deload, block 1
        let next = Periodization.position(week: 7, accumulationWeeks: 5)       // block 2
        let u = ProgressionEngine.advance(input(load: 90, target: 8, actual: 8, rir: 2, blockStart: 100),
                                          completedWeek: completed, nextWeek: next)
        XCTAssertEqual(u.action, .newBlock)
        XCTAssertEqual(u.newLoad, 105, accuracy: 0.001)  // round(100 * 1.04, 2.5)
        XCTAssertEqual(u.newSets, 4)                     // full volume restored
        XCTAssertEqual(u.newRepTarget, 8)
    }

    func testRepsOnlyNeverAddsLoad() {
        let u = ProgressionEngine.advance(input(load: 0, target: 12, actual: 12, rir: 1, rule: .repsOnly),
                                          completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.newLoad, 0, accuracy: 0.001)
    }
}

/// End-to-end: a lifter who crushes every working set should climb within each block, deload at
/// weeks 6 & 12, and start block 2 above block 1 — a net-upward wave.
final class WaveSimulationTests: XCTestCase {
    func testTwelveWeekWaveTrendsUpward() {
        let accumulation = 5
        let repMin = 8, repMax = 12
        let increment = 2.5
        var load = 100.0
        var target = repMin
        var sets = 4
        var blockStart = load

        var loadByWeek: [Int: Double] = [1: load]
        var setsByWeek: [Int: Int] = [1: sets]

        for week in 1..<12 {
            let completed = Periodization.position(week: week, accumulationWeeks: accumulation)
            let next = Periodization.position(week: week + 1, accumulationWeeks: accumulation)
            // Athlete hits the ceiling every working set, 1 in reserve.
            let results = (0..<sets).map { _ in
                WorkingSetResult(prescribedReps: target, actualReps: repMax, load: load, rir: 1, completed: true)
            }
            let input = ExerciseProgressInput(repMin: repMin, repMax: repMax, prescribedSets: 4,
                                              currentLoad: load, currentRepTarget: target,
                                              loadIncrement: increment, rule: .doubleProgression,
                                              results: results, blockStartLoad: blockStart)
            let u = ProgressionEngine.advance(input, completedWeek: completed, nextWeek: next)
            load = u.newLoad
            target = u.newRepTarget
            sets = u.newSets
            if u.action == .newBlock { blockStart = u.newLoad }
            loadByWeek[week + 1] = load
            setsByWeek[week + 1] = sets
        }

        // Deloads are lighter than the build peak that precedes them.
        XCTAssertLessThan(loadByWeek[6]!, loadByWeek[5]!)
        XCTAssertLessThan(loadByWeek[12]!, loadByWeek[11]!)
        // Block 2 opens above block 1's opening load (the upward wave).
        XCTAssertGreaterThan(loadByWeek[7]!, loadByWeek[1]!)
        // Volume is halved on deload weeks and restored for the new block.
        XCTAssertEqual(setsByWeek[6], 2)
        XCTAssertEqual(setsByWeek[7], 4)
        XCTAssertEqual(setsByWeek[12], 2)
    }
}
