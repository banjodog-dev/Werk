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

final class ProgrammeRotationTests: XCTestCase {
    private let catalog = ExerciseCatalog.shared

    private var input: TrainingInput {
        TrainingInput(goal: .hypertrophy, experience: .intermediate, daysPerWeek: 5,
                      sessionMinutes: 60, units: .kg, bodyweight: 80,
                      equipment: Set(Equipment.allCases), injuries: "", likes: "", dislikes: "")
    }

    func testRefreshAccessoriesRotatesIsolationButKeepsMainLift() throws {
        let lateralRaise = try XCTUnwrap(catalog.exercise(id: "db_lateral_raise"))
        var accessoryInput = input
        accessoryInput.exerciseRotation = .refreshAccessories
        accessoryInput.previousExerciseIDs = [lateralRaise.id]
        let freshAccessory = ProgrammeFactory.rotatedExercise(
            lateralRaise, role: .isolation, input: accessoryInput, catalog: catalog,
            usedInDay: [], weeklyUsage: [:])
        XCTAssertNotEqual(freshAccessory.id, lateralRaise.id)
        XCTAssertEqual(freshAccessory.primaryMuscle, lateralRaise.primaryMuscle)

        let bench = try XCTUnwrap(catalog.exercise(id: "bb_bench"))
        var mainLiftInput = input
        mainLiftInput.exerciseRotation = .refreshAccessories
        mainLiftInput.previousExerciseIDs = [bench.id]
        let familiarMainLift = ProgrammeFactory.rotatedExercise(
            bench, role: .primary, input: mainLiftInput, catalog: catalog,
            usedInDay: [], weeklyUsage: [:])
        XCTAssertEqual(familiarMainLift.id, bench.id)
    }

    func testMaximumVarietyRotatesMainLiftWhenEquivalentExists() throws {
        let bench = try XCTUnwrap(catalog.exercise(id: "bb_bench"))
        var variedInput = input
        variedInput.exerciseRotation = .maximumVariety
        variedInput.previousExerciseIDs = [bench.id]
        let replacement = ProgrammeFactory.rotatedExercise(
            bench, role: .primary, input: variedInput, catalog: catalog,
            usedInDay: [], weeklyUsage: [:])
        XCTAssertNotEqual(replacement.id, bench.id)
        XCTAssertEqual(replacement.primaryMuscle, bench.primaryMuscle)
        XCTAssertEqual(replacement.pattern, bench.pattern)
    }
}

final class StrengthBalanceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let profile = StrengthBalance.Profile(sex: .male, experience: .intermediate,
                                                  fallbackBodyweight: 80)

    private func exercise(id: String, name: String, pattern: MovementPattern,
                          primary: Muscle, secondary: [Muscle] = []) -> ExerciseDef {
        ExerciseDef(id: id, name: name, primaryMuscle: primary, secondaryMuscles: secondary,
                    equipment: [.barbell], pattern: pattern, unilateral: false,
                    loadIncrementKg: 2.5, loadMode: .total, bodyweightFactor: 1)
    }

    private func observation(id: String, name: String, daysAgo: Int, e1RM: Double,
                             primary: Muscle, secondary: [Muscle] = []) -> StrengthBalance.Observation {
        StrengthBalance.Observation(
            exerciseID: id, exerciseName: name,
            sessionDate: now.addingTimeInterval(-Double(daysAgo) * 86_400),
            e1RM: e1RM, bodyweight: 80, primaryMuscle: primary,
            secondaryMuscles: secondary
        )
    }

    func testDifferentExercisesNormalizeToTheSameScale() throws {
        // At 80 kg, the intermediate male standards are 1.10×BW for bench and 1.00×BW
        // for row. Their raw e1RMs differ, but each should land exactly at score 100.
        let bench = exercise(id: "bb_bench", name: "Bench Press", pattern: .horizontalPush,
                             primary: .chest, secondary: [.triceps, .frontDelts])
        let row = exercise(id: "barbell_row", name: "Barbell Row", pattern: .horizontalPull,
                           primary: .back, secondary: [.lats, .biceps])
        let observations = [
            observation(id: bench.id, name: bench.name, daysAgo: 21, e1RM: 88,
                        primary: .chest, secondary: bench.secondaryMuscles),
            observation(id: bench.id, name: bench.name, daysAgo: 14, e1RM: 88,
                        primary: .chest, secondary: bench.secondaryMuscles),
            observation(id: bench.id, name: bench.name, daysAgo: 7, e1RM: 88,
                        primary: .chest, secondary: bench.secondaryMuscles),
            observation(id: row.id, name: row.name, daysAgo: 21, e1RM: 80,
                        primary: .back, secondary: row.secondaryMuscles),
            observation(id: row.id, name: row.name, daysAgo: 14, e1RM: 80,
                        primary: .back, secondary: row.secondaryMuscles),
            observation(id: row.id, name: row.name, daysAgo: 7, e1RM: 80,
                        primary: .back, secondary: row.secondaryMuscles),
        ]

        let result = StrengthBalance.assess(observations: observations,
                                            definitions: [bench, row], profile: profile, now: now)
        XCTAssertEqual(try XCTUnwrap(result.patternScores[.horizontalPush]).points, 100)
        XCTAssertEqual(try XCTUnwrap(result.patternScores[.horizontalPull]).points, 100)
        let pair = try XCTUnwrap(result.pairs.first { $0.id == "horizontalPush-horizontalPull" })
        XCTAssertEqual(try XCTUnwrap(pair.gap), 0, accuracy: 0.0001)
        XCTAssertEqual(pair.confidence, .high)
        XCTAssertFalse(pair.isActionable)
    }

    func testRepeatedSetsDoNotInflateScoreOrSessionConfidence() throws {
        let bench = exercise(id: "bb_bench", name: "Bench Press", pattern: .horizontalPush,
                             primary: .chest)
        let sameWorkout = [88.0, 86.0, 84.0].map {
            observation(id: bench.id, name: bench.name, daysAgo: 7, e1RM: $0, primary: .chest)
        }

        let result = StrengthBalance.assess(observations: sameWorkout,
                                            definitions: [bench], profile: profile, now: now)
        let score = try XCTUnwrap(result.patternScores[.horizontalPush])
        XCTAssertEqual(score.points, 100)
        XCTAssertEqual(score.evidence.first?.sessionCount, 1)
        XCTAssertEqual(score.confidence, .low)
    }

    func testReliableFifteenPercentGapBecomesTrainingOpportunity() throws {
        let bench = exercise(id: "bb_bench", name: "Bench Press", pattern: .horizontalPush,
                             primary: .chest)
        let row = exercise(id: "barbell_row", name: "Barbell Row", pattern: .horizontalPull,
                           primary: .back)
        var observations: [StrengthBalance.Observation] = []
        for day in [21, 14, 7] {
            observations.append(observation(id: bench.id, name: bench.name, daysAgo: day,
                                            e1RM: 110, primary: .chest)) // 125% of standard
            observations.append(observation(id: row.id, name: row.name, daysAgo: day,
                                            e1RM: 80, primary: .back))   // 100% of standard
        }

        let result = StrengthBalance.assess(observations: observations,
                                            definitions: [bench, row], profile: profile, now: now)
        let pair = try XCTUnwrap(result.pairs.first { $0.id == "horizontalPush-horizontalPull" })
        XCTAssertEqual(try XCTUnwrap(pair.gap), 0.25, accuracy: 0.0001)
        XCTAssertEqual(pair.strongerPattern, .horizontalPush)
        XCTAssertEqual(pair.weakerPattern, .horizontalPull)
        XCTAssertTrue(pair.isActionable)
    }

    func testSecondaryMuscleEvidenceCarriesLowerConfidence() throws {
        let bench = exercise(id: "bb_bench", name: "Bench Press", pattern: .horizontalPush,
                             primary: .chest, secondary: [.triceps])
        let observations = [21, 14, 7].map {
            observation(id: bench.id, name: bench.name, daysAgo: $0, e1RM: 88,
                        primary: .chest, secondary: [.triceps])
        }
        let result = StrengthBalance.assess(observations: observations,
                                            definitions: [bench], profile: profile, now: now)

        XCTAssertEqual(try XCTUnwrap(result.muscleScores[.chest]).confidence, .high)
        XCTAssertEqual(try XCTUnwrap(result.muscleScores[.triceps]).confidence, .medium)
    }

    func testStaleAndUnresolvedExercisesDoNotCreateFalseBalanceScores() {
        let bench = exercise(id: "bb_bench", name: "Bench Press", pattern: .horizontalPush,
                             primary: .chest)
        let observations = [
            observation(id: bench.id, name: bench.name, daysAgo: 85, e1RM: 100, primary: .chest),
            observation(id: "custom:mystery", name: "Mystery Press", daysAgo: 7,
                        e1RM: 100, primary: .chest),
        ]
        let result = StrengthBalance.assess(observations: observations,
                                            definitions: [bench], profile: profile, now: now)

        XCTAssertFalse(result.hasData)
        XCTAssertEqual(result.ignoredExerciseNames, ["Mystery Press"])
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
                       sets: Int = 4, blockStart: Double = 100, targetRIR: Double = 0,
                       loadMode: LoadMode = .total,
                       newBlockSeed: Double? = nil) -> ExerciseProgressInput {
        let results = (0..<sets).map {
            WorkingSetResult(prescribedReps: target, actualReps: actual, load: load, rir: rir,
                             completed: $0 < sets)
        }
        return ExerciseProgressInput(repMin: repMin, repMax: repMax, prescribedSets: sets,
                                     currentLoad: load, currentRepTarget: target, loadIncrement: 2.5,
                                     rule: rule, results: results, blockStartLoad: blockStart,
                                     targetRIR: targetRIR, loadMode: loadMode,
                                     newBlockSeedLoad: newBlockSeed)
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

    /// Overshooting the prescription must not regress the next target: logging 14 when the card said
    /// 11 (range 10–15) should aim for 15 next week, not 12. Guards against building on the stale
    /// prescription instead of what was actually achieved.
    func testAddRepsBuildsOnAchievedNotStalePrescription() {
        let u = ProgressionEngine.advance(input(target: 11, repMin: 10, repMax: 15, actual: 14, rir: 2),
                                          completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .addReps)
        XCTAssertEqual(u.newRepTarget, 15)   // 14 achieved + 1, not 11 prescribed + 1
    }

    /// Same regression on a pure-bodyweight lift (Bulgarian split squat): repsOnly rule, load 0,
    /// logged 14 at a prescribed 11 within a 10–15 range → next target beats 14, not the card's 11.
    func testRepsOnlyBuildsOnAchievedReps() {
        let u = ProgressionEngine.advance(input(load: 0, target: 11, repMin: 10, repMax: 15,
                                                actual: 14, rir: 2, rule: .repsOnly),
                                          completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .addReps)
        XCTAssertEqual(u.newRepTarget, 15)
        XCTAssertEqual(u.newLoad, 0, accuracy: 0.001)   // bodyweight stays bodyweight
    }

    func testHoldWhenMissedButNotOverreached() {
        let u = ProgressionEngine.advance(input(target: 9, actual: 7, rir: 2),
                                          completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .hold)
        XCTAssertEqual(u.newLoad, 100, accuracy: 0.001)
        XCTAssertEqual(u.newRepTarget, 9)
    }

    func testUntickedPrefilledRowsCannotEarnProgression() {
        let done = WorkingSetResult(prescribedReps: 9, actualReps: 9, load: 100, rir: 2, completed: true)
        // Real set rows are prefilled with their targets even while unticked. Those values are not
        // performance and must not let one completed set progress a four-set prescription.
        let placeholder = WorkingSetResult(prescribedReps: 9, actualReps: 9, load: 100,
                                           rir: nil, completed: false)
        let i = ExerciseProgressInput(repMin: 8, repMax: 12, prescribedSets: 4, currentLoad: 100,
                                      currentRepTarget: 9, loadIncrement: 2.5,
                                      rule: .doubleProgression,
                                      results: [done, placeholder, placeholder, placeholder],
                                      blockStartLoad: 100)
        let u = ProgressionEngine.advance(i, completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .hold)
        XCTAssertEqual(u.newRepTarget, 9)
        XCTAssertEqual(u.newLoad, 100, accuracy: 0.001)
    }

    func testHitRepsFarBelowTargetRIRRepeatsInsteadOfProgressing() {
        let u = ProgressionEngine.advance(
            input(target: 9, actual: 9, rir: 1, targetRIR: 3),
            completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .hold)
        XCTAssertEqual(u.newRepTarget, 9)
    }

    func testHitRepsWithinOneRIROfTargetStillProgresses() {
        let u = ProgressionEngine.advance(
            input(target: 9, actual: 9, rir: 2, targetRIR: 3),
            completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .addReps)
        XCTAssertEqual(u.newRepTarget, 10)
    }

    func testMissingRepsAtZeroRIRUsesReachableBackoffPath() {
        let u = ProgressionEngine.advance(input(target: 9, actual: 7, rir: 0),
                                          completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .reduce)
        XCTAssertEqual(u.newLoad, 95, accuracy: 0.001)
    }

    func testAssistedProgressionRemovesRatherThanAddsAssistance() {
        let u = ProgressionEngine.advance(
            input(load: 20, target: 12, actual: 12, rir: 1, loadMode: .assisted),
            completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .addLoad)
        XCTAssertEqual(u.newLoad, 17.5, accuracy: 0.001)
        XCTAssertEqual(u.newRepTarget, 8)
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
        let u = ProgressionEngine.advance(input(load: 90, target: 8, actual: 8, rir: 2,
                                                blockStart: 100, newBlockSeed: 97.5),
                                          completedWeek: completed, nextWeek: next)
        XCTAssertEqual(u.action, .newBlock)
        XCTAssertEqual(u.newLoad, 97.5, accuracy: 0.001) // history-derived Week-2/capped seed
        XCTAssertEqual(u.newSets, 4)                     // full volume restored
        XCTAssertEqual(u.newRepTarget, 8)
    }

    func testNewBlockWithoutHistoryRepeatsPriorOpeningLoad() {
        let completed = Periodization.position(week: 6, accumulationWeeks: 5)
        let next = Periodization.position(week: 7, accumulationWeeks: 5)
        let u = ProgressionEngine.advance(
            input(load: 90, target: 8, actual: 8, rir: 2, blockStart: 100),
            completedWeek: completed, nextWeek: next)
        XCTAssertEqual(u.action, .newBlock)
        XCTAssertEqual(u.newLoad, 100, accuracy: 0.001)
    }

    func testRepsOnlyNeverAddsLoad() {
        let u = ProgressionEngine.advance(input(load: 0, target: 12, actual: 12, rir: 1, rule: .repsOnly),
                                          completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.newLoad, 0, accuracy: 0.001)
    }

    // MARK: - Top-set/backoff must not stall (the "completed, hit all targets, nothing moved" bug)

    /// A top-set/backoff scheme prescribes the TOP set at repMin (heavy, low-rep) and back-off sets at
    /// the rep target. The top set is marked `gatesProgression: false`, so hitting every back-off
    /// target must progress the lift — before the fix, the top set's repMin reps dragged `minReps`
    /// below the target and the engine held forever, exactly the reported symptom.
    func testTopSetBackoffProgressesOnBackoffTargets() {
        let top = WorkingSetResult(prescribedReps: 5, actualReps: 5, load: 100, rir: 2,
                                   completed: true, gatesProgression: false)
        let b1 = WorkingSetResult(prescribedReps: 6, actualReps: 6, load: 90, rir: 2, completed: true)
        let b2 = WorkingSetResult(prescribedReps: 6, actualReps: 6, load: 90, rir: 2, completed: true)
        let input = ExerciseProgressInput(repMin: 5, repMax: 8, prescribedSets: 3, currentLoad: 100,
                                          currentRepTarget: 6, loadIncrement: 2.5, rule: .doubleProgression,
                                          results: [top, b1, b2], blockStartLoad: 100)
        let u = ProgressionEngine.advance(input, completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .addReps)
        XCTAssertEqual(u.newRepTarget, 7)
    }

    /// Contrast/guard: with the SAME numbers but the top set counted in the gate (the pre-fix
    /// behaviour), the lift stalls — proving the `gatesProgression` flag is what unblocks it.
    func testTopSetCountedInGateWouldStall() {
        let top = WorkingSetResult(prescribedReps: 5, actualReps: 5, load: 100, rir: 2,
                                   completed: true, gatesProgression: true)
        let b1 = WorkingSetResult(prescribedReps: 6, actualReps: 6, load: 90, rir: 2, completed: true)
        let b2 = WorkingSetResult(prescribedReps: 6, actualReps: 6, load: 90, rir: 2, completed: true)
        let input = ExerciseProgressInput(repMin: 5, repMax: 8, prescribedSets: 3, currentLoad: 100,
                                          currentRepTarget: 6, loadIncrement: 2.5, rule: .doubleProgression,
                                          results: [top, b1, b2], blockStartLoad: 100)
        let u = ProgressionEngine.advance(input, completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .hold)
    }

    // MARK: - Timed holds progress in second-steps (repMin/repMax are SECONDS)

    /// A bodyweight plank: hold the target time → climb by a 5s step toward the ceiling, not +1s.
    func testTimedHoldProgressesInSecondSteps() {
        let held = WorkingSetResult(prescribedReps: 30, actualReps: 30, load: 0, rir: 2, completed: true)
        let input = ExerciseProgressInput(repMin: 20, repMax: 60, prescribedSets: 3, currentLoad: 0,
                                          currentRepTarget: 30, loadIncrement: 0, rule: .repsOnly,
                                          results: [held, held, held], blockStartLoad: 0, repStep: 5)
        let u = ProgressionEngine.advance(input, completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .addReps)
        XCTAssertEqual(u.newRepTarget, 35)   // 30s + a 5s step
        XCTAssertEqual(u.newLoad, 0, accuracy: 0.001)
    }

    /// A weighted plank held to the seconds ceiling adds load and resets the hold time — double
    /// progression, but on time then weight.
    func testWeightedHoldAddsLoadAtSecondsCeiling() {
        let held = WorkingSetResult(prescribedReps: 60, actualReps: 60, load: 10, rir: 1, completed: true)
        let input = ExerciseProgressInput(repMin: 20, repMax: 60, prescribedSets: 3, currentLoad: 10,
                                          currentRepTarget: 60, loadIncrement: 2.5, rule: .doubleProgression,
                                          results: [held, held, held], blockStartLoad: 10, repStep: 5)
        let u = ProgressionEngine.advance(input, completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .addLoad)
        XCTAssertEqual(u.newRepTarget, 20)   // reps reset to repMin seconds
        XCTAssertEqual(u.newLoad, 12.5, accuracy: 0.001)
    }

    /// Back-off sets clearing the top of the range add load (which lifts the top set too).
    func testTopSetBackoffAddsLoadWhenBackoffsClearCeiling() {
        let top = WorkingSetResult(prescribedReps: 5, actualReps: 5, load: 100, rir: 1,
                                   completed: true, gatesProgression: false)
        let b1 = WorkingSetResult(prescribedReps: 8, actualReps: 8, load: 90, rir: 1, completed: true)
        let b2 = WorkingSetResult(prescribedReps: 8, actualReps: 8, load: 90, rir: 1, completed: true)
        let input = ExerciseProgressInput(repMin: 5, repMax: 8, prescribedSets: 3, currentLoad: 100,
                                          currentRepTarget: 8, loadIncrement: 2.5, rule: .doubleProgression,
                                          results: [top, b1, b2], blockStartLoad: 100)
        let u = ProgressionEngine.advance(input, completedWeek: normalCompleted, nextWeek: normalNext)
        XCTAssertEqual(u.action, .addLoad)
        XCTAssertEqual(u.newLoad, 102.5, accuracy: 0.001)
    }
}

@MainActor
final class PersonalRecordTests: XCTestCase {
    private func prescription(mode: LoadMode = .total, increment: Double = 2.5) -> ExercisePrescription {
        let p = ExercisePrescription()
        p.exerciseID = mode == .added ? "pullup" : "pendlay_row"
        p.loadModeRaw = mode.rawValue
        p.loadIncrement = increment
        p.bodyweightFactor = 1
        p.unitCount = 1
        p.metricRaw = SetMetric.reps.rawValue
        p.currentRepTarget = 8
        return p
    }

    private func set(id: String, load: Double, reps: Int, rir: Double,
                     mode: LoadMode, index: Int = 0, bodyweight: Double = 80) -> SetLog {
        let log = SetLog()
        log.exerciseID = id
        log.actualLoad = load
        log.actualReps = reps
        log.rir = rir
        log.loadModeRaw = mode.rawValue
        log.bodyweightAtTime = bodyweight
        log.bodyweightFactor = 1
        log.setIndex = index
        log.completed = true
        log.countsForProgression = true
        return log
    }

    func testFirstWeightedPullUpIsLoadMilestoneButNotStrengthPR() {
        let baseline = Estimators.e1RM(load: 80, reps: 11, rir: 1)
        let weighted = set(id: "pullup", load: 2.5, reps: 8, rir: 0, mode: .added)
        XCTAssertLessThan(weighted.e1RM, baseline, "reproduces the high-rep-BW vs low-rep-weighted case")
        let status = WorkoutService.recordStatus(
            weighted, among: [weighted], bestHistoricalE1RM: baseline, bestHistoricalLoad: 0)
        XCTAssertFalse(status.isStrengthPR)
        XCTAssertTrue(status.isLoadMilestone,
                      "a never-before-used external load is retained as a distinct milestone")
    }

    func testPendlayRowHeavierLoadAfterRepResetIsOnlyLoadMilestone() {
        let baseline = Estimators.e1RM(load: 65, reps: 8, rir: 0)
        let heavier = set(id: "pendlay_row", load: 67.5, reps: 6, rir: 0, mode: .total)
        XCTAssertLessThan(heavier.e1RM, baseline, "reproduces the load-up/reps-down double progression step")
        let status = WorkoutService.recordStatus(
            heavier, among: [heavier], bestHistoricalE1RM: baseline, bestHistoricalLoad: 65)
        XCTAssertFalse(status.isStrengthPR)
        XCTAssertTrue(status.isLoadMilestone)
    }

    /// Exact reported OHP case. RIR-adjusted capacity math makes 40 × 8 @ RIR 4 fractionally exceed
    /// 42.5 × 10 @ RIR 0, but no additional work was actually demonstrated, so it is not a PR.
    func testHighRIRLightSetDoesNotBeatStrongerDemonstratedPerformance() {
        let historical = Estimators.e1RM(load: 42.5, reps: 10, rir: 0)
        let current = set(id: "bb_ohp", load: 40, reps: 8, rir: 4, mode: .total)

        XCTAssertGreaterThan(current.e1RM, historical,
                             "reproduces the misleading RIR-adjusted edge that caused the badge")
        XCTAssertLessThan(current.recordE1RM, historical,
                          "record scoring must only credit the eight reps actually completed")
        XCTAssertFalse(WorkoutService.isPersonalRecord(
            current, among: [current], bestHistoricalE1RM: historical, bestHistoricalLoad: 42.5))

        // An in-progress row can carry the old verdict across a relaunch; history-load restamping
        // must actively remove it rather than only fixing sets completed after the update.
        current.isPR = true
        let session = WorkoutSession()
        current.session = session
        session.setLogs = [current]
        let history = WorkoutService.ExerciseHistory(
            lastSets: [.init(load: 42.5, reps: 10, rir: 0)], lastDrops: 0,
            lastDate: Date().addingTimeInterval(-86_400), bestE1RM: historical, bestLoad: 42.5)
        WorkoutService.restampPersonalRecords(in: session, histories: ["bb_ohp": history])
        XCTAssertFalse(current.isPR)
    }

    /// Exact weighted pull-up report: Health changed the snapshotted bodyweight from 83 to 90 kg.
    /// Total-resistance math says today's +5 × 8 is larger, but the visible performance is worse
    /// than the prior +6 × 8 and must not receive a badge.
    func testBodyweightChangeCannotManufactureWeightedPullUpPR() {
        let historical = set(id: "pullup", load: 6, reps: 8, rir: 0,
                             mode: .added, bodyweight: 83)
        historical.bodyweightFactor = 0.95
        let current = set(id: "pullup", load: 5, reps: 8, rir: 4.5,
                          mode: .added, bodyweight: 90)
        current.bodyweightFactor = 0.95
        let record = WorkoutService.ExerciseHistory.RecordSet(
            load: 6, reps: 8, loadMode: .added, bodyweightFactor: 0.95, unitCount: 1)

        XCTAssertGreaterThan(current.recordE1RM, historical.recordE1RM,
                             "reproduces the false total-resistance record")
        XCTAssertFalse(WorkoutService.isPersonalRecord(
            current, among: [current], bestHistoricalE1RM: historical.recordE1RM,
            bestHistoricalLoad: 6, historicalRecordSets: [record]))
    }

    func testLaterImprovementAtNewLoadEarnsAnotherLoadMilestoneWithoutStrengthPR() {
        // Exact reported case: the historical 90 × 11 @ RIR 1 remains the e1RM record, while 92.5
        // is a new external-load milestone. Set 1 earns it; an identical set 2 does not;
        // set 3's 10 reps improve performance at that new load and earn another milestone badge.
        let historicalE1RM = Estimators.e1RM(load: 90, reps: 11, rir: 1)
        let first = set(id: "romanian_deadlift", load: 92.5, reps: 8, rir: 0,
                        mode: .total, index: 0)
        let second = set(id: "romanian_deadlift", load: 92.5, reps: 8, rir: 0,
                         mode: .total, index: 1)
        let third = set(id: "romanian_deadlift", load: 92.5, reps: 10, rir: 0,
                        mode: .total, index: 2)

        XCTAssertGreaterThan(historicalE1RM, third.e1RM,
                             "this is a load milestone, not a new all-time estimated-1RM PR")
        let initial = WorkoutService.recordStatus(
            first, among: [first], bestHistoricalE1RM: historicalE1RM, bestHistoricalLoad: 90)
        XCTAssertFalse(initial.isStrengthPR)
        XCTAssertTrue(initial.isLoadMilestone)

        let completed = [first, second, third]
        let statuses = completed.map {
            WorkoutService.recordStatus($0, among: completed,
                                        bestHistoricalE1RM: historicalE1RM,
                                        bestHistoricalLoad: 90)
        }
        XCTAssertEqual(statuses.map(\.isStrengthPR), [false, false, false])
        XCTAssertEqual(statuses.map(\.isLoadMilestone), [true, false, true])
    }

    func testSequentialStrengthPBsEachKeepTheirBadge() {
        // Matches the reported back-squat behaviour: every chronological improvement above the
        // pre-workout record is a milestone. A later, better set must not erase the first badge;
        // an exact repeat of the current mark is not a new milestone.
        let historicalE1RM = Estimators.e1RM(load: 100, reps: 5, rir: 0)
        let first = set(id: "back_squat", load: 100, reps: 6, rir: 0,
                        mode: .total, index: 0)
        let second = set(id: "back_squat", load: 100, reps: 7, rir: 0,
                         mode: .total, index: 1)
        let repeatSet = set(id: "back_squat", load: 100, reps: 7, rir: 0,
                            mode: .total, index: 2)
        let completed = [first, second, repeatSet]

        XCTAssertTrue(WorkoutService.isPersonalRecord(
            first, among: completed, bestHistoricalE1RM: historicalE1RM, bestHistoricalLoad: 100))
        XCTAssertTrue(WorkoutService.isPersonalRecord(
            second, among: completed, bestHistoricalE1RM: historicalE1RM, bestHistoricalLoad: 100))
        XCTAssertFalse(WorkoutService.isPersonalRecord(
            repeatSet, among: completed, bestHistoricalE1RM: historicalE1RM, bestHistoricalLoad: 100))
    }

    func testPullUpHistoryOffersSeparateLoadAndE1RMTargets() throws {
        let p = prescription(mode: .added)
        let baseline = Estimators.e1RM(load: 80, reps: 11, rir: 1)

        let loadTarget = try XCTUnwrap(
            WorkoutService.nextLoadMilestone(bestHistoricalLoad: 0, prescription: p))
        XCTAssertEqual(loadTarget, 2.5, accuracy: 0.001)
        let strengthTarget = try XCTUnwrap(
            WorkoutService.loadToBeat(e1RM: baseline, reps: 8, prescription: p, bodyweight: 80))
        XCTAssertGreaterThan(strengthTarget, 2.5,
                             "the two targets should explain why today's +2.5 is a load milestone, not an e1RM PR")
    }

    func testToBeatTargetStrictlyBeatsInsteadOfRoundingToATie() throws {
        let p = prescription(mode: .total)
        // This baseline is exactly the e1RM of a loadable 100 × 8. The target must advance to the
        // next plate step rather than ceil back to the tying 100.
        let baseline = Estimators.e1RM(load: 100, reps: 8, rir: 0)
        let target = try XCTUnwrap(
            WorkoutService.loadToBeat(e1RM: baseline, reps: 8, prescription: p, bodyweight: 80))
        XCTAssertEqual(target, 102.5, accuracy: 0.001)
        XCTAssertGreaterThan(Estimators.e1RM(load: target, reps: 8, rir: 0), baseline)
    }

    func testAssistedLoadPBUsesLessAssistance() throws {
        let p = prescription(mode: .assisted)
        let target = try XCTUnwrap(
            WorkoutService.nextLoadMilestone(bestHistoricalLoad: 20, prescription: p))
        XCTAssertEqual(target, 17.5, accuracy: 0.001)
        XCTAssertTrue(WorkoutService.isHarderLoad(17.5, than: 20, mode: .assisted))
    }
}

final class RestActivityStateTests: XCTestCase {
    func testRestExpiryRevealsNextExerciseInstalledAtRestStart() {
        var state = RestActivityAttributes.ContentState(
            exercise: "Pull-Up", setLabel: "Set 2 of 2")
        let end = Date().addingTimeInterval(150)

        state.beginRest(end: end, total: 150, restExercise: "Pull-Up",
                        nextSet: "Seated Cable Row · 60 kg × 10",
                        workingExercise: "Seated Cable Row",
                        workingSetLabel: "Set 1 of 2")
        XCTAssertTrue(state.isResting)
        XCTAssertEqual(state.exercise, "Seated Cable Row")
        XCTAssertEqual(state.setLabel, "Set 1 of 2")

        state.clearRest()
        XCTAssertFalse(state.isResting)
        XCTAssertEqual(state.exercise, "Seated Cable Row")
        XCTAssertEqual(state.setLabel, "Set 1 of 2")
        XCTAssertNil(state.nextSet)
    }
}

/// End-to-end: a lifter who crushes every working set should climb within each block, deload at
/// weeks 6 & 12, and restart a new block from the prior block's demonstrated Week-2 load.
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
            let blockStartWeek = (completed.blockNumber - 1) * (accumulation + 1) + 1
            let reference = next.blockNumber > completed.blockNumber
                ? loadByWeek[blockStartWeek + 1] : nil
            let input = ExerciseProgressInput(repMin: repMin, repMax: repMax, prescribedSets: 4,
                                              currentLoad: load, currentRepTarget: target,
                                              loadIncrement: increment, rule: .doubleProgression,
                                              results: results, blockStartLoad: blockStart,
                                              newBlockSeedLoad: reference)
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
        // Block 2 opens at Block 1's demonstrated Week-2 load, not an unconditional percentage bump.
        XCTAssertEqual(loadByWeek[7]!, loadByWeek[2]!, accuracy: 0.001)
        // Volume is halved on deload weeks and restored for the new block.
        XCTAssertEqual(setsByWeek[6], 2)
        XCTAssertEqual(setsByWeek[7], 4)
        XCTAssertEqual(setsByWeek[12], 2)
    }
}

// MARK: - Load model & cold-start estimator

final class LoadModeTests: XCTestCase {
    func testEffectiveLoadByMode() {
        XCTAssertEqual(LoadMode.total.effectiveLoad(displayed: 100, bodyweight: 80, factor: 1), 100, accuracy: 0.001)
        XCTAssertEqual(LoadMode.added.effectiveLoad(displayed: 35, bodyweight: 80, factor: 1), 115, accuracy: 0.001)
        XCTAssertEqual(LoadMode.assisted.effectiveLoad(displayed: 20, bodyweight: 80, factor: 1), 60, accuracy: 0.001)
        XCTAssertEqual(LoadMode.bodyweight.effectiveLoad(displayed: 0, bodyweight: 80, factor: 0.65), 52, accuracy: 0.001)
    }

    func testDisplayedRoundTripsEffective() {
        for mode in [LoadMode.total, .added, .assisted] {
            let displayed = 22.5
            let eff = mode.effectiveLoad(displayed: displayed, bodyweight: 78, factor: 0.95)
            let back = mode.displayed(forEffective: eff, bodyweight: 78, factor: 0.95)
            XCTAssertEqual(back, displayed, accuracy: 0.001, "round-trip failed for \(mode)")
        }
    }

    func testAssistedClampsAtFullBodyweight() {
        // Asking for more effective load than bodyweight ⇒ no assistance (can't go negative).
        XCTAssertEqual(LoadMode.assisted.effectiveLoad(displayed: 200, bodyweight: 80, factor: 1), 0, accuracy: 0.001)
    }
}

final class ColdStartEstimatorTests: XCTestCase {
    private func def(id: String, pattern: MovementPattern, mode: LoadMode, factor: Double, inc: Double) -> ExerciseDef {
        ExerciseDef(id: id, name: id, primaryMuscle: .chest, secondaryMuscles: [],
                    equipment: [], pattern: pattern, unilateral: false, loadIncrementKg: inc,
                    loadMode: mode, bodyweightFactor: factor)
    }

    private func input(_ exp: Experience, _ sex: BiologicalSex = .male, bw: Double = 80) -> TrainingInput {
        TrainingInput(goal: .hypertrophy, experience: exp, daysPerWeek: 4, sessionMinutes: 60,
                      units: .kg, bodyweight: bw, equipment: [], injuries: "", likes: "", dislikes: "", sex: sex)
    }

    private let bench = MovementPattern.horizontalPush

    /// The reported bug: a weighted dip must NOT be prescribed as +35 kg. Backed out via LoadMode it
    /// should be bodyweight or a modest "+X" for a hypertrophy rep range.
    func testWeightedDipIsModestNotPlusThirtyFive() {
        let dip = def(id: "dips", pattern: bench, mode: .added, factor: 0.95, inc: 2.5)
        let advanced = StrengthStandards.coldStartLoad(def: dip, repRange: (10, 15), input: input(.advanced))
        XCTAssertLessThan(advanced, 20, "weighted dip should be modest, got +\(advanced)")
        XCTAssertGreaterThanOrEqual(advanced, 0)
        // Even in a lower-rep accessory range it stays far below the buggy +35.
        let lowerRep = StrengthStandards.coldStartLoad(def: dip, repRange: (6, 10), input: input(.advanced))
        XCTAssertLessThan(lowerRep, 35)
    }

    /// %1RM mapping must apply: an "advanced" tag in a hypertrophy rep range must NOT produce a
    /// near-1RM load. Bench is computed for the top of the range and biased low.
    func testAdvancedBenchHeavierThanIntermediateButSubmaximal() {
        let benchDef = def(id: "bb_bench", pattern: bench, mode: .total, factor: 1, inc: 2.5)
        let adv = StrengthStandards.coldStartLoad(def: benchDef, repRange: (6, 8), input: input(.advanced))
        let int = StrengthStandards.coldStartLoad(def: benchDef, repRange: (6, 8), input: input(.intermediate))
        XCTAssertGreaterThan(adv, int)
        // Advanced 80 kg male: meaningfully heavy, but well under a ~120 kg 1RM (submaximal).
        XCTAssertGreaterThan(adv, 75)
        XCTAssertLessThan(adv, 110)
    }

    func testOverheadPressScalesWithExperience() {
        let ohp = def(id: "bb_ohp", pattern: .verticalPush, mode: .total, factor: 1, inc: 2.5)
        let adv = StrengthStandards.coldStartLoad(def: ohp, repRange: (6, 8), input: input(.advanced))
        let beg = StrengthStandards.coldStartLoad(def: ohp, repRange: (6, 8), input: input(.beginner))
        XCTAssertGreaterThan(adv, beg)
        XCTAssertGreaterThan(adv, 0)
    }

    func testFemaleSeedsLighterThanMale() {
        let benchDef = def(id: "bb_bench", pattern: bench, mode: .total, factor: 1, inc: 2.5)
        let male = StrengthStandards.coldStartLoad(def: benchDef, repRange: (6, 8), input: input(.intermediate, .male))
        let female = StrengthStandards.coldStartLoad(def: benchDef, repRange: (6, 8), input: input(.intermediate, .female))
        XCTAssertLessThan(female, male)
        XCTAssertGreaterThan(female, 0)
    }

    func testAssistedPullupGivesAssistanceForWeakLifterAndNoneForStrong() {
        let assisted = def(id: "assisted_pullup", pattern: .verticalPull, mode: .assisted, factor: 0.95, inc: 2.5)
        // Beginner female ⇒ needs assistance (positive number removed from bodyweight).
        let weak = StrengthStandards.coldStartLoad(def: assisted, repRange: (8, 12), input: input(.beginner, .female, bw: 60))
        XCTAssertGreaterThan(weak, 0)
        // Strong advanced male ⇒ no assistance needed (clamped to 0 / full bodyweight).
        let strong = StrengthStandards.coldStartLoad(def: assisted, repRange: (8, 12), input: input(.advanced, .male))
        XCTAssertEqual(strong, 0, accuracy: 0.001)
    }

    func testPureBodyweightSeedsZero() {
        let plank = def(id: "plank", pattern: .isolation, mode: .bodyweight, factor: 0.6, inc: 0)
        XCTAssertEqual(StrengthStandards.coldStartLoad(def: plank, repRange: (10, 20), input: input(.intermediate)), 0)
    }

    /// A goblet squat is a SINGLE dumbbell held at the chest, not loaded like a back squat — its seed
    /// must land far below the barbell squat's. Regression for the "54 ea / 108 kg total" travel goblet.
    func testGobletSquatIsLightAndSingleImplement() throws {
        let goblet = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "goblet_squat"))
        let backSquat = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "back_squat"))
        XCTAssertEqual(goblet.unitCount, 1, "a goblet squat is one dumbbell held in both hands")
        let g = StrengthStandards.coldStartLoad(def: goblet, repRange: (12, 20), input: input(.intermediate))
        let bs = StrengthStandards.coldStartLoad(def: backSquat, repRange: (12, 20), input: input(.intermediate))
        XCTAssertGreaterThan(g, 0)
        XCTAssertLessThan(g, bs * 0.6, "goblet seed must sit well below a back squat, got \(g) vs \(bs)")
    }

    /// A one-arm dumbbell row trains one side with one implement, so its per-hand seed must be well
    /// below the two-arm barbell-row standard it maps to. Regression for the "68 kg one-arm row".
    func testOneArmRowSeedWellBelowBarbellRow() throws {
        let dbRow = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "db_row"))
        let bbRow = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "bb_row"))
        XCTAssertLessThanOrEqual(StrengthStandards.variantScale(for: dbRow), 0.5)
        let one = StrengthStandards.coldStartLoad(def: dbRow, repRange: (12, 20), input: input(.intermediate))
        let two = StrengthStandards.coldStartLoad(def: bbRow, repRange: (12, 20), input: input(.intermediate))
        XCTAssertGreaterThan(one, 0)
        XCTAssertLessThan(one, two, "one-arm row per hand must be lighter than a barbell row, got \(one) vs \(two)")
    }
}

// MARK: - In-session edit cascade

@MainActor
final class SetEditCascadeTests: XCTestCase {
    private func set(_ index: Int, load: Double, reps: Int = 5, warmup: Bool = false,
                     special: SpecialSet = .none, counts: Bool = true, completed: Bool = false) -> SetLog {
        let l = SetLog()
        l.setIndex = index; l.actualLoad = load; l.actualReps = reps
        l.isWarmup = warmup; l.specialSetRaw = special.rawValue
        l.countsForProgression = counts; l.completed = completed
        return l
    }

    func testEditingWeightFillsSetsBelowButNotWarmupsOrCompleted() {
        let w = set(0, load: 25, warmup: true)
        let s0 = set(1, load: 50), s1 = set(2, load: 50), s2 = set(3, load: 50)
        s1.completed = true   // already logged → must be preserved
        let sets = [w, s0, s1, s2]

        WorkoutService.cascadeLoad(in: sets, from: s0, increment: 2.5)

        XCTAssertEqual(w.actualLoad, 25, "warm-up untouched")
        XCTAssertEqual(s1.actualLoad, 50, "completed set preserved")
        XCTAssertEqual(s2.actualLoad, 50, accuracy: 0.001, "later incomplete set filled")
        // Now edit the top set to 60 with nothing completed below.
        s1.completed = false
        WorkoutService.cascadeLoad(in: sets, from: s0, increment: 2.5)
        s0.actualLoad = 60
        WorkoutService.cascadeLoad(in: sets, from: s0, increment: 2.5)
        XCTAssertEqual(s1.actualLoad, 60, accuracy: 0.001)
        XCTAssertEqual(s2.actualLoad, 60, accuracy: 0.001)
    }

    func testEditingTopSetRederivesDropLadder() {
        let top = set(1, load: 100, special: .dropSet, counts: true)
        let drop1 = set(2, load: 80, special: .dropSet, counts: false)
        let drop2 = set(3, load: 64, special: .dropSet, counts: false)
        let sets = [top, drop1, drop2]

        top.actualLoad = 120
        WorkoutService.cascadeLoad(in: sets, from: top, increment: 2.5)

        XCTAssertEqual(drop1.actualLoad, 95, accuracy: 0.001)  // round(120*0.8=96, 2.5)
        XCTAssertEqual(drop2.actualLoad, 75, accuracy: 0.001)  // round(95*0.8=76, 2.5)
    }

    func testRepsCascadeSkipsBothBlankAndEnteredDrops() {
        let s0 = set(1, load: 50, reps: 8)
        let s1 = set(2, load: 50, reps: 5)
        let drop = set(3, load: 40, reps: 0, special: .dropSet, counts: false)
        let entered = set(4, load: 32, reps: 7, special: .dropSet, counts: false)
        let sets = [s0, s1, drop, entered]

        s0.actualReps = 10
        WorkoutService.cascadeReps(in: sets, from: s0)

        XCTAssertEqual(s1.actualReps, 10, "reps fill down to normal working sets")
        XCTAssertNil(drop.enteredReps)
        XCTAssertEqual(entered.actualReps, 7)
    }

    func testOnlyAdjacentDropsOfTheSameMovementJoinTheCluster() {
        let plain = set(0, load: 50)
        let anchor = set(1, load: 50, special: .dropSet)
        let first = set(2, load: 40, special: .dropSet, counts: false)
        let second = set(3, load: 32, special: .dropSet, counts: false)
        XCTAssertFalse(anchor.continuesDropCluster(after: plain))
        XCTAssertTrue(first.continuesDropCluster(after: anchor))
        XCTAssertTrue(second.continuesDropCluster(after: first))
        XCTAssertFalse(plain.continuesDropCluster(after: second))
        XCTAssertFalse(anchor.continuesDropCluster(after: second))
        first.exerciseID = "swapped"
        XCTAssertFalse(second.continuesDropCluster(after: first))
    }

    func testEditingAWarmupOrReducedDropDoesNotCascade() {
        let w = set(0, load: 20, warmup: true)
        let s0 = set(1, load: 50), s1 = set(2, load: 50)
        let drop = set(3, load: 40, special: .dropSet, counts: false)
        let sets = [w, s0, s1, drop]

        w.actualLoad = 99
        WorkoutService.cascadeLoad(in: sets, from: w, increment: 2.5)
        XCTAssertEqual(s0.actualLoad, 50, "editing a warm-up doesn't cascade")

        drop.actualLoad = 5
        WorkoutService.cascadeLoad(in: sets, from: drop, increment: 2.5)
        XCTAssertEqual(s0.actualLoad, 50, "editing a reduced drop doesn't cascade")
        XCTAssertEqual(s1.actualLoad, 50)
    }
}

// MARK: - Muscle fatigue model

/// The heat map's credit math. The invariant under test throughout: a credit is a number of
/// *effective sets*, so it stays commensurate with the MEV/MAV/MRV landmarks — never tonnage.
final class MuscleFatigueTests: XCTestCase {

    private func credit(metric: SetMetric = .reps, mode: LoadMode = .total, reps: Int, rir: Double = 2,
                        load: Double = 100, bwBase: Double = 0) -> Double {
        MuscleFatigue.setCredit(metric: metric, loadMode: mode, reps: reps, rir: rir,
                                effectiveLoad: load, bodyweightBaseLoad: bwBase)
    }

    /// The compatibility anchor: a normal rep set at the app's default target RIR must still be
    /// worth exactly 1.0, or every existing user's map silently shifts on upgrade.
    func testNormalRepSetIsStillExactlyOneSet() {
        XCTAssertEqual(credit(reps: 8, rir: 2), 1.0, accuracy: 0.0001)
        XCTAssertEqual(credit(reps: 3, rir: 0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(credit(reps: 15, rir: 1), 1.0, accuracy: 0.0001)
    }

    func testSetsFurtherFromFailureCountLess() {
        XCTAssertEqual(credit(reps: 10, rir: 4), 0.8, accuracy: 0.0001)
        XCTAssertLessThan(credit(reps: 10, rir: 6), credit(reps: 10, rir: 4))
        // Floored — a sandbagged set is still work, and still costs recovery.
        XCTAssertEqual(credit(reps: 10, rir: 20), 0.5, accuracy: 0.0001)
    }

    func testZeroRepsEarnsNothing() {
        XCTAssertEqual(credit(reps: 0), 0, accuracy: 0.0001)
    }

    // MARK: Timed holds — the plank in the bug report

    func testBodyweightPlankScalesWithHoldTime() {
        // 80 kg athlete, plank factor 0.6 ⇒ 48 kg of resistance, unweighted.
        func plank(_ seconds: Int) -> Double {
            credit(metric: .duration, mode: .bodyweight, reps: seconds, load: 48, bwBase: 48)
        }
        XCTAssertEqual(plank(45), 1.0, accuracy: 0.0001)     // the reference hold == one set
        XCTAssertEqual(plank(60), 60.0 / 45.0, accuracy: 0.0001)
        XCTAssertLessThan(plank(30), plank(60))
        // Clamped at both ends so neither a token hold nor a five-minute grind distorts the map.
        XCTAssertEqual(plank(5), 0.3, accuracy: 0.0001)
        XCTAssertEqual(plank(300), 1.5, accuracy: 0.0001)
    }

    func testAPlankEarnsRealCreditRatherThanBeingDropped() {
        // The actual regression: a 60 s plank must produce a non-trivial abs credit.
        let c = credit(metric: .duration, mode: .bodyweight, reps: 60, load: 48, bwBase: 48)
        XCTAssertGreaterThan(c, 0.5)
    }

    func testWeightedHoldOutscoresBodyweightHold() {
        let bw = credit(metric: .duration, mode: .added, reps: 60, load: 48, bwBase: 48)
        let weighted = credit(metric: .duration, mode: .added, reps: 60, load: 68, bwBase: 48)
        XCTAssertGreaterThan(weighted, bw)
    }

    /// Regression: `.total` holds (a loaded farmer's carry) must NOT be scored against bodyweight.
    /// `bodyweightFactor` is an unused sentinel of 1 for `.total`, so a bodyweight-relative ratio
    /// made credit FALL as the carried weight rose.
    func testLoadedCarryCreditIsNeverReducedByAddingWeight() {
        func carry(_ load: Double) -> Double {
            credit(metric: .duration, mode: .total, reps: 45, load: load, bwBase: 80)
        }
        XCTAssertEqual(carry(20), carry(60), accuracy: 0.0001)
        for load in stride(from: 0.0, through: 240.0, by: 20.0) {
            XCTAssertGreaterThanOrEqual(carry(load + 20), carry(load),
                                        "credit must be non-decreasing in load at \(load)")
        }
    }

    /// A hold's RIR is stamped from the prescription and has no UI control, so it must not modulate
    /// credit — otherwise a travel hold (target RIR 1) outscores the same hold in a normal week.
    func testHoldCreditIgnoresPrescribedRIR() {
        let travel = credit(metric: .duration, mode: .bodyweight, reps: 45, rir: 1, load: 48, bwBase: 48)
        let normal = credit(metric: .duration, mode: .bodyweight, reps: 45, rir: 3, load: 48, bwBase: 48)
        XCTAssertEqual(travel, normal, accuracy: 0.0001)
    }

    // MARK: Degenerate inputs

    /// A `.bodyweight` row logged before bodyweight was snapshotted reports `effectiveLoad == 0`
    /// for want of data. It must still count — dropping it would delete real history from the map.
    func testPreSnapshotBodyweightRowStillCounts() {
        XCTAssertEqual(credit(mode: .bodyweight, reps: 10, load: 0, bwBase: 0), 1.0, accuracy: 0.0001)
    }

    /// An assisted movement whose assistance cancels bodyweight genuinely moved no resistance.
    func testFullyAssistedSetEarnsNothing() {
        XCTAssertEqual(credit(mode: .assisted, reps: 10, load: 0, bwBase: 80), 0, accuracy: 0.0001)
    }

    func testCreditIsBounded() {
        for metric in SetMetric.allCases {
            for mode in LoadMode.allCases {
                for reps in [0, 1, 8, 60, 300, 10_000] {
                    for rir in [0.0, 2, 5, 30] {
                        let c = MuscleFatigue.setCredit(metric: metric, loadMode: mode, reps: reps, rir: rir,
                                                        effectiveLoad: 500, bodyweightBaseLoad: 40)
                        XCTAssertTrue(c >= 0 && c <= MuscleFatigue.maxCredit,
                                      "\(metric)/\(mode)/\(reps)/\(rir) produced \(c)")
                    }
                }
            }
        }
    }

    // MARK: Banding

    /// Core MEV is 0 at intermediate, so any abs volume at all lands in (or above) the on-target
    /// ramp — which is why one plank is visible. Guards the division in the sub-MEV branch too.
    func testCoreBandsAreOrderedAndSafe() {
        for experience in Experience.allCases {
            for muscle in [Muscle.abs, .lowerBack] {
                let b = MuscleFatigue.bands(for: muscle, experience: experience)
                XCTAssertLessThanOrEqual(b.mev, b.mav)
                XCTAssertLessThan(b.mav, b.mrv)
                XCTAssertGreaterThan(b.mrv, 0)
            }
        }
        let abs = MuscleFatigue.bands(for: .abs, experience: .intermediate)
        XCTAssertEqual(abs.mev, 0, accuracy: 0.0001)
        // A single 60 s plank clears the on-target floor — the user must SEE something change.
        XCTAssertGreaterThan(60.0 / 45.0, abs.mev)
    }

    func testSharesWithinAGroupSumToOne() {
        for group in MuscleGroup.allCases {
            let total = Muscle.allCases.filter { $0.group == group }.map(MuscleFatigue.share).reduce(0, +)
            XCTAssertEqual(total, 1.0, accuracy: 0.01, "\(group) shares sum to \(total)")
        }
    }

    func testStimulusDecaysAsMusclesRecover() {
        XCTAssertEqual(MuscleFatigue.decay(ageHours: 0, group: .core), 1.0, accuracy: 0.0001)
        let halfLife = MuscleFatigue.recoveryHalfLifeHours(.core)
        XCTAssertEqual(MuscleFatigue.decay(ageHours: halfLife, group: .core), 0.5, accuracy: 0.0001)
        XCTAssertLessThan(MuscleFatigue.decay(ageHours: 96, group: .core),
                          MuscleFatigue.decay(ageHours: 96, group: .legs))   // core recovers faster
    }
}

// MARK: - Custom-exercise muscle attribution

final class CustomExerciseAttributionTests: XCTestCase {
    private let recommender = ExerciseRecommender()
    private let input = TrainingInput(goal: .hypertrophy, experience: .intermediate, daysPerWeek: 4,
                                      sessionMinutes: 60, units: .kg, bodyweight: 80, equipment: [],
                                      injuries: "", likes: "", dislikes: "")

    /// The root cause of the bug report: "plank" is a real library movement, so a typed "plank"
    /// must resolve to it rather than minting an attribution-less `custom:plank`.
    func testTypedCatalogNameResolvesToTheCatalogEntry() {
        let plank = ExerciseCatalog.shared.named("plank")
        XCTAssertEqual(plank?.id, "plank")
        XCTAssertEqual(plank?.primaryMuscle, .abs)
        XCTAssertEqual(plank?.metric, .duration)
        XCTAssertTrue(plank?.secondaryMuscles.contains(.lowerBack) ?? false)
        // Case, spacing and punctuation are all noise.
        XCTAssertEqual(ExerciseCatalog.shared.named("  Side-Plank ")?.id, "side_plank")
        XCTAssertEqual(ExerciseCatalog.shared.named("Farmer's Carry")?.id, "farmer_carry")
        XCTAssertNil(ExerciseCatalog.shared.named("interpretive dance"))
    }

    func testOfflineFallbackClassifiesAHoldWithItsFullMuscleSet() {
        let def = recommender.fallbackClassification(name: "front plank", input: input).draft
        XCTAssertEqual(def.metric, .duration)
        XCTAssertEqual(def.primaryMuscle, .abs)
        XCTAssertFalse(def.secondaryMuscles.isEmpty, "a hold must carry indirect volume too")
    }

    /// Regression: a bare "hang" substring used to capture dynamic movements and mis-file them as
    /// timed forearm holds — an attribution that is now durable, so it must not be wrong.
    func testDynamicMovementsAreNotMisreadAsTimedHolds() {
        for name in ["hanging leg raise", "hang clean", "farmer walk lunges"] {
            let def = recommender.fallbackClassification(name: name, input: input).draft
            XCTAssertNotEqual(def.metric, .duration, "\(name) is not a static hold")
        }
    }

    func testOfflineFallbackInheritsMusclesFromANearCatalogMatch() {
        // Previously any unrecognised name became a CHEST dumbbell accessory.
        let def = recommender.fallbackClassification(name: "goblet squat variation", input: input).draft
        XCTAssertEqual(def.primaryMuscle.group, .legs)
    }

    func testCarryIsLoadedNotBodyweight() {
        let def = recommender.fallbackClassification(name: "suitcase carry", input: input).draft
        XCTAssertEqual(def.metric, .duration)
        XCTAssertEqual(def.loadMode, .total)
        XCTAssertGreaterThan(def.loadIncrementKg, 0, "a carry's weight must be loggable")
    }

    func testEZBarIsOneTotalWeightNotPerHand() throws {
        let skullcrusher = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "skullcrusher"))
        XCTAssertEqual(skullcrusher.equipment.first, .barbell)
        XCTAssertEqual(skullcrusher.unitCount, 1,
                       "a primary EZ/barbell implement is one weight even when dumbbells are an alternative")

        let custom = recommender.fallbackClassification(name: "EZ-bar curl variation", input: input).draft
        XCTAssertEqual(custom.equipment.first, .barbell)
        XCTAssertEqual(custom.unitCount, 1, "a typed EZ-bar movement must never be logged per hand")
    }

    /// An unrecognisable name must NOT be silently attributed. The old code called it chest, and
    /// with the snapshot in place that guess would be painted on the athlete's body map forever.
    func testUnrecognisedNameAsksTheAthleteInsteadOfGuessing() {
        switch recommender.fallbackClassification(name: "zercher thruster complex", input: input) {
        case .needsMuscle:
            break   // expected
        case .classified(let def):
            XCTFail("silently attributed an unknown movement to \(def.primaryMuscle)")
        }
    }

    /// A name we DO recognise must never nag the athlete.
    func testRecognisedNamesDoNotAskTheAthlete() {
        for name in ["front plank", "suitcase carry", "goblet squat variation"] {
            if case .needsMuscle = recommender.fallbackClassification(name: name, input: input) {
                XCTFail("\(name) should have been classified without asking")
            }
        }
    }

    func testChosenMuscleIsAppliedToTheDraft() {
        guard case .needsMuscle(let draft) =
                recommender.fallbackClassification(name: "zercher thruster complex", input: input) else {
            return XCTFail("expected to be asked for a muscle")
        }
        let final = recommender.applying(primaryMuscle: .glutes, to: draft)
        XCTAssertEqual(final.primaryMuscle, .glutes)
        XCTAssertTrue(final.secondaryMuscles.isEmpty)
        XCTAssertEqual(final.name, draft.name)          // the rest of the scheme is preserved
        XCTAssertEqual(final.loadIncrementKg, draft.loadIncrementKg)
        XCTAssertEqual(final.metric, draft.metric)
    }

    func testMuscleListRoundTrips() {
        let muscles: [Muscle] = [.abs, .lowerBack, .glutes]
        XCTAssertEqual(Muscle.decodeList(Muscle.encodeList(muscles)), muscles)
        XCTAssertEqual(Muscle.decodeList([]), [])
        XCTAssertEqual(Muscle.decodeList(["abs", "not_a_muscle"]), [.abs])   // degrades, never throws
    }
}
