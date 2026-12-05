import XCTest
import SwiftData
@testable import Werk

@MainActor
final class BonusFocusTests: XCTestCase {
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

    private func bonusDay(_ p: Programme) throws -> TrainingDay { try XCTUnwrap(p.allDays.first(where: \.isBonus)) }

    private func openBonuses(_ p: Programme, _ c: ModelContext) throws -> [WorkoutSession] {
        try c.fetch(FetchDescriptor<WorkoutSession>()).filter { $0.programmeID == p.uuid && $0.isBonus && !$0.isComplete }
    }

    private let calvesAndGlutes = BonusRequest(muscles: [.calves, .glutes])

    func testEmptyRequestBuildsTheStandardSixExerciseBonus() throws {
        let c = try context(), p = plan(c)
        let bonus = try XCTUnwrap(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c, request: BonusRequest()))
        XCTAssertEqual(bonus.dayName, "Bonus Full Body")
        XCTAssertEqual(try bonusDay(p).sortedPrescriptions.map(\.exerciseID),
                       EssentialsProgramme.bonus(input: input).exercises.map(\.exerciseID))
        XCTAssertEqual(try bonusDay(p).sortedPrescriptions.count, 6)
        XCTAssertTrue(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c) === bonus,
                      "No focus keeps returning the open standard bonus")
        XCTAssertTrue(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c,
                                                         request: BonusRequest(prompt: "   ")) === bonus)
    }

    func testCalvesAndGlutesRequestTrainsBothAsPrimary() throws {
        let c = try context(), p = plan(c)
        let before = p.sortedDays.flatMap(\.sortedPrescriptions).map(\.exerciseID)
        let bonus = try XCTUnwrap(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c, request: calvesAndGlutes))
        let rx = try bonusDay(p).sortedPrescriptions
        XCTAssertTrue(rx.contains { $0.primaryMuscle == .calves })
        XCTAssertTrue(rx.contains { $0.primaryMuscle == .glutes })
        XCTAssertTrue((2...6).contains(rx.count))
        XCTAssertEqual(Set(rx.map(\.exerciseID)).count, rx.count, "No duplicates")
        XCTAssertTrue(rx.allSatisfy { $0.specialSet == .none && $0.targetRIR == 3 })
        XCTAssertEqual(bonus.dayName, "Bonus: Glutes, Calves")
        XCTAssertTrue(bonus.sortedLogs.filter { !$0.isWarmup }.allSatisfy {
            $0.prescribedRIR == 3 && !$0.countsForProgression && $0.excludesProgrammeProgression
        })
        XCTAssertFalse(bonus.countsTowardProgrammeWeek)
        XCTAssertEqual(p.sortedDays.count, 3)
        XCTAssertEqual(p.sortedDays.flatMap(\.sortedPrescriptions).map(\.exerciseID), before, "A/B/C untouched")
    }

    func testFocusHonoursEquipment() throws {
        var cableOnly = input; cableOnly.equipment = [.cable]
        let cable = try XCTUnwrap(EssentialsProgramme.focusedBonus(calvesAndGlutes, input: cableOnly))
        XCTAssertTrue(cable.exercises.contains { $0.exerciseID == "glute_kickback" })
        XCTAssertFalse(cable.exercises.contains { $0.primaryMuscle == .calves }, "Calf raises need a machine")
        XCTAssertTrue(cable.exercises.allSatisfy {
            ExerciseCatalog.shared.exercise(id: $0.exerciseID)?.equipment.contains(.cable) == true
        })
        var machineOnly = input; machineOnly.equipment = [.machine]
        let machine = try XCTUnwrap(EssentialsProgramme.focusedBonus(calvesAndGlutes, input: machineOnly))
        XCTAssertTrue(machine.exercises.contains { $0.exerciseID == "glute_drive" })
        XCTAssertTrue(machine.exercises.contains { $0.primaryMuscle == .calves })
        XCTAssertFalse(machine.exercises.contains { $0.exerciseID == "hip_thrust" }, "Hip thrust needs a barbell")
    }

    func testAIPlanIsUsedOnlyWhenItCoversTheRequest() throws {
        let valid: [(exerciseID: String, role: ExerciseRole)] = [("seated_calf_raise", .isolation), ("glute_drive", .secondary)]
        let used = try XCTUnwrap(EssentialsProgramme.focusedBonus(calvesAndGlutes, input: input, plan: valid))
        XCTAssertEqual(used.exercises.map(\.exerciseID), ["glute_drive", "seated_calf_raise"], "Compound before isolation")

        let invalid: [(exerciseID: String, role: ExerciseRole)] = [("bb_bench", .primary), ("not_a_lift", .accessory), ("glute_drive", .secondary)]
        XCTAssertNil(EssentialsProgramme.validatedFocusPlan(invalid, muscles: calvesAndGlutes.muscles, input: input))
        let fallback = try XCTUnwrap(EssentialsProgramme.focusedBonus(calvesAndGlutes, input: input, plan: invalid))
        XCTAssertTrue(fallback.exercises.contains { $0.primaryMuscle == .calves })
        XCTAssertFalse(fallback.exercises.contains { $0.exerciseID == "bb_bench" })
    }

    func testNewFocusRebuildsTheDayAndReplacesAnUnstartedBonus() throws {
        let c = try context(), p = plan(c)
        let generic = try XCTUnwrap(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c))
        let focused = try XCTUnwrap(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c, request: calvesAndGlutes))
        XCTAssertFalse(focused === generic)
        XCTAssertEqual(try openBonuses(p, c).count, 1)
        XCTAssertFalse(try bonusDay(p).sortedPrescriptions.contains { $0.exerciseID == "leg_press" },
                       "Leftover generic movements are not reused")
        // Going back to no focus rebuilds the standard six rather than reusing the focused day.
        let back = try XCTUnwrap(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c))
        XCTAssertEqual(back.dayName, "Bonus Full Body")
        XCTAssertEqual(try bonusDay(p).sortedPrescriptions.map(\.exerciseID),
                       EssentialsProgramme.bonus(input: input).exercises.map(\.exerciseID))
        XCTAssertEqual(try openBonuses(p, c).count, 1)
    }

    func testStartedBonusIsNeverReplacedAndScheduledWorkBlocksAFocus() throws {
        let c = try context(), p = plan(c)
        let bonus = try XCTUnwrap(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c))
        WorkoutService.start(bonus, context: c)
        XCTAssertTrue(WorkoutService.startedBonus(for: p, context: c) === bonus)
        XCTAssertTrue(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c, request: calvesAndGlutes) === bonus)
        XCTAssertEqual(try bonusDay(p).sortedPrescriptions.count, 6)
        WorkoutService.cancel(bonus, context: c)

        let c2 = try context(), p2 = plan(c2)
        let session = try XCTUnwrap(WorkoutService.session(for: p2, week: 1, dayIndex: 0, context: c2))
        WorkoutService.start(session, context: c2)
        XCTAssertNil(WorkoutService.makeEssentialsBonus(programme: p2, input: input, context: c2, request: calvesAndGlutes))
        XCTAssertNil(WorkoutService.startedBonus(for: p2, context: c2))
    }

    func testPromptOnlyMapsObviousNamesElseFallsBackToStandard() throws {
        XCTAssertEqual(BonusRequest(prompt: "Some calf raises please").promptMuscles, [.calves])
        XCTAssertEqual(BonusRequest(prompt: "rear delts, lower back").promptMuscles, [.rearDelts, .lowerBack])
        let thrusts = try XCTUnwrap(EssentialsProgramme.focusedBonus(BonusRequest(prompt: "hip thrusts"), input: input))
        XCTAssertEqual(thrusts.exercises.first?.exerciseID, "hip_thrust")
        XCTAssertTrue(thrusts.exercises.allSatisfy { $0.primaryMuscle == .glutes || $0.secondaryMuscles.contains(.glutes) })

        XCTAssertNil(EssentialsProgramme.focusedBonus(BonusRequest(prompt: "something fun"), input: input))
        let c = try context(), p = plan(c)
        let bonus = try XCTUnwrap(WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c,
                                                                     request: BonusRequest(prompt: "something fun")))
        XCTAssertEqual(bonus.dayName, "Bonus Full Body")
        XCTAssertEqual(try bonusDay(p).sortedPrescriptions.count, 6)
    }

    func testUnderTrainedFlagsCalvesAndGlutesOnThreeDayPlan() throws {
        let c = try context(), p = plan(c)
        let primaries = Set(p.sortedDays.flatMap(\.sortedPrescriptions).map(\.primaryMuscle))
        let under = WorkoutService.underTrainedMuscles(in: p)
        XCTAssertTrue(under.contains(.calves))
        XCTAssertFalse(primaries.contains(.glutes), "Glutes are only secondary on squats and hinges")
        XCTAssertTrue(under.contains(.glutes))
        XCTAssertTrue(under.isDisjoint(with: primaries))
        // A bonus day never counts towards the flag.
        _ = WorkoutService.makeEssentialsBonus(programme: p, input: input, context: c, request: calvesAndGlutes)
        XCTAssertTrue(WorkoutService.underTrainedMuscles(in: p).contains(.calves))
    }
}
