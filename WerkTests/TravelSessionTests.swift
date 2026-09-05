import XCTest
import SwiftData
@testable import Werk

/// Guards the core promise of travel sessions: they're logged for credit but never corrupt the
/// progression model, and they're invisible to the re-entry clock.
@MainActor
final class TravelSessionTests: XCTestCase {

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

    private func loadSnapshot(_ programme: Programme) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: programme.sortedDays
            .flatMap { day in
                day.sortedPrescriptions.map {
                    ("\(day.dayIndex)#\($0.exerciseID)#\($0.order)", $0.currentLoad)
                }
            })
    }

    /// Logging a travel session — even with absurd loads — must not move a single prescribed load,
    /// and the one-off substitutes must be cleaned up so the template is untouched.
    func testTravelSessionNeverProgressesAnyLift() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let before = loadSnapshot(programme)
        let templateCounts = programme.sortedDays.map { $0.sortedPrescriptions.count }

        guard let travel = WorkoutService.makeTravelSession(
            programme: programme, week: 1, dayIndex: 0, equipment: input.equipment,
            focus: .mirrorDay, minutes: 60, input: input, context: context) else {
            return XCTFail("expected a travel session to be built")
        }
        XCTAssertTrue(travel.isTravel)
        XCTAssertFalse(travel.sortedLogs.isEmpty)
        XCTAssertTrue(travel.sortedLogs.allSatisfy { !$0.countsForProgression },
                      "every travel row is non-progressing")

        WorkoutService.start(travel, context: context)
        for log in travel.sortedLogs where !log.isWarmup {
            log.actualReps = log.prescribedReps
            log.actualLoad = 999          // deliberately huge: would force progression if it counted
            log.completed = true
        }
        XCTAssertNotNil(WorkoutService.complete(travel, programme: programme, context: context))
        XCTAssertTrue(travel.isComplete)

        XCTAssertEqual(loadSnapshot(programme), before, "no prescribed load may change")
        XCTAssertEqual(programme.sortedDays.map { $0.sortedPrescriptions.count }, templateCounts,
                       "one-off substitutes were cleared; template is intact")
    }

    /// A completed travel session covers the day in the week view, flagged distinctly (✈︎ not ✓).
    func testTravelSessionCoversDayWithTravelMarker() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)

        guard let travel = WorkoutService.makeTravelSession(
            programme: programme, week: 1, dayIndex: 0, equipment: input.equipment,
            focus: .mirrorDay, minutes: 60, input: input, context: context) else {
            return XCTFail("expected a travel session")
        }
        WorkoutService.start(travel, context: context)
        for log in travel.sortedLogs where !log.isWarmup { log.completed = true; log.actualReps = log.prescribedReps }
        WorkoutService.complete(travel, programme: programme, context: context,
                                travelDisposition: .programmeSlot)

        guard let plan = WorkoutService.weekPlan(for: programme, context: context),
              let day0 = plan.days.first(where: { $0.dayIndex == 0 }) else {
            return XCTFail("expected a week plan")
        }
        XCTAssertTrue(day0.resolvedThisWeek, "the day is covered")
        XCTAssertTrue(day0.resolvedByTravel, "covered only by travel → ✈︎ marker, not ✓")
    }

    /// Maintenance-only travel work is still completed history, but the scheduled programme day
    /// remains next up so the athlete can properly start/continue that training week later.
    func testMaintenanceOnlyTravelKeepsProgrammeSlotOpen() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let before = loadSnapshot(programme)

        let travel = try XCTUnwrap(WorkoutService.makeTravelSession(
            programme: programme, week: 1, dayIndex: 0, equipment: input.equipment,
            focus: .mirrorDay, minutes: 45, input: input, context: context))
        WorkoutService.start(travel, context: context)
        for log in travel.sortedLogs where !log.isWarmup {
            log.completed = true
            log.actualReps = log.prescribedReps
        }

        XCTAssertNotNil(WorkoutService.complete(
            travel, programme: programme, context: context,
            travelDisposition: .maintenanceOnly))
        XCTAssertTrue(travel.isComplete, "maintenance remains real history")
        XCTAssertFalse(travel.countsTowardProgrammeWeek)
        XCTAssertEqual(loadSnapshot(programme), before, "maintenance cannot stage progression")

        let next = WorkoutService.nextUp(for: programme, context: context)
        XCTAssertEqual(next.week, 1)
        XCTAssertEqual(next.dayIndex, 0)
        let plan = try XCTUnwrap(WorkoutService.weekPlan(for: programme, context: context))
        let day = try XCTUnwrap(plan.days.first { $0.dayIndex == 0 })
        XCTAssertFalse(day.resolvedThisWeek)
        XCTAssertFalse(day.resolvedByTravel)
    }

    /// A travel substitute for a lift the athlete already trains must use what they really lift.
    /// A generic cold-start estimate must neither turn it into a new PR nor drag it far below the
    /// demonstrated working load.
    func testTravelLoadMatchesLoggedWorkingLoad() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)

        // Do a real day-0 session so there's logged history to anchor the travel loads to.
        guard let real = WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context) else {
            return XCTFail("expected first session")
        }
        WorkoutService.start(real, context: context)
        for log in real.sortedLogs where !log.isWarmup { log.actualReps = log.prescribedReps; log.completed = true }
        WorkoutService.complete(real, programme: programme, context: context)

        // Heaviest logged working load per exercise (the per-hand displayed number).
        var logged: [String: Double] = [:]
        for log in real.sortedLogs where !log.isWarmup && log.countsForProgression && log.completed {
            logged[log.exerciseID] = max(logged[log.exerciseID] ?? 0, log.actualLoad)
        }

        guard WorkoutService.makeTravelSession(
            programme: programme, week: 1, dayIndex: 0, equipment: input.equipment,
            focus: .mirrorDay, minutes: 60, input: input, context: context) != nil else {
            return XCTFail("expected a travel session")
        }
        let oneOffs = (programme.sortedDays.first { $0.dayIndex == 0 }?.sortedPrescriptions ?? []).filter(\.oneOff)
        XCTAssertFalse(oneOffs.isEmpty)
        var overlapChecked = false
        for p in oneOffs {
            guard let cap = logged[p.exerciseID], cap > 0 else { continue }
            overlapChecked = true
            XCTAssertGreaterThan(p.currentLoad, 0)
            XCTAssertEqual(p.currentLoad, cap, accuracy: 0.001,
                "travel \(p.exerciseID) should reuse logged \(cap), not a generic cold-start load")
        }
        XCTAssertTrue(overlapChecked, "expected at least one travel lift to overlap the logged session")
    }

    /// Regression for the reported Push A travel workout: known isolation lifts were being clamped
    /// to the generic isolation standard (10 kg pec deck and 4 kg/hand lateral raises) despite much
    /// stronger exact-lift history appearing directly above the recommendation in the UI.
    func testTravelKnownIsolationLoadsAreNotClampedToColdStartStandard() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)

        let prior = WorkoutSession()
        prior.programmeID = programme.uuid
        prior.week = 1
        prior.dayIndex = 0
        prior.isComplete = true
        context.insert(prior)

        func loggedSet(_ exerciseID: String, load: Double) -> SetLog {
            let log = SetLog()
            log.exerciseID = exerciseID
            log.actualLoad = load
            log.actualReps = 12
            log.rir = 2
            log.completed = true
            log.countsForProgression = true
            log.session = prior
            context.insert(log)
            return log
        }
        prior.setLogs = [
            loggedSet("db_lateral_raise", load: 10),
            loggedSet("pec_deck", load: 57.5),
        ]
        try context.save()

        let plan: [(exerciseID: String, role: ExerciseRole)] = [
            ("db_lateral_raise", .isolation),
            ("pec_deck", .isolation),
        ]
        guard WorkoutService.makeTravelSession(
            programme: programme, week: 7, dayIndex: 0, equipment: input.equipment,
            focus: .mirrorDay, minutes: 60, input: input, context: context, plan: plan) != nil else {
            return XCTFail("expected a travel session")
        }

        let travel = Dictionary(uniqueKeysWithValues:
            (programme.sortedDays.first { $0.dayIndex == 0 }?.sortedPrescriptions ?? [])
                .filter(\.oneOff).map { ($0.exerciseID, $0.currentLoad) })
        XCTAssertEqual(try XCTUnwrap(travel["db_lateral_raise"]), 10, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(travel["pec_deck"]), 57.5, accuracy: 0.001)
    }

    /// A new hotel-gym substitute has no exact history, but the matching programmed slot still
    /// carries athlete-specific strength. Translate that signal across implement count instead of
    /// dropping all the way to the generic isolation seed (the reported skullcrusher was 5 kg/hand;
    /// the athlete comfortably used 30 kg on the single EZ bar).
    func testTravelNewSubstituteScalesFromMatchingProgrammedLift() throws {
        let context = try makeContext()
        let pushInput = TrainingInput(
            goal: input.goal, experience: input.experience, daysPerWeek: 5,
            sessionMinutes: input.sessionMinutes, units: input.units,
            bodyweight: input.bodyweight, equipment: input.equipment,
            injuries: input.injuries, likes: input.likes, dislikes: input.dislikes
        )
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: pushInput), into: context)
        let day = try XCTUnwrap(programme.sortedDays.first { $0.dayIndex == 0 })
        let source = try XCTUnwrap(day.sortedPrescriptions.first {
            $0.primaryMuscle == .triceps && $0.role == .isolation && $0.exerciseID != "skullcrusher"
        })
        source.currentLoad = 30
        source.currentRepTarget = 12
        source.currentRIR = 2
        try context.save()

        let plan: [(exerciseID: String, role: ExerciseRole)] = [("skullcrusher", .isolation)]
        guard WorkoutService.makeTravelSession(
            programme: programme, week: 7, dayIndex: 0, equipment: input.equipment,
            focus: .mirrorDay, minutes: 60, input: pushInput, context: context, plan: plan) != nil else {
            return XCTFail("expected a travel session")
        }

        let skullcrusher = try XCTUnwrap(day.sortedPrescriptions.first {
            $0.oneOff && $0.exerciseID == "skullcrusher"
        })
        XCTAssertEqual(skullcrusher.unitCount, 1)
        XCTAssertEqual(skullcrusher.currentLoad, 30, accuracy: 0.001)
    }

    /// Travel rest scales with each lift's role like the real programme — not a flat 60s for everything.
    func testTravelRestIsRoleBasedNotFlatSixty() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        guard WorkoutService.makeTravelSession(
            programme: programme, week: 1, dayIndex: 0, equipment: input.equipment,
            focus: .mirrorDay, minutes: 60, input: input, context: context) != nil else {
            return XCTFail("expected a travel session")
        }
        let oneOffs = (programme.sortedDays.first { $0.dayIndex == 0 }?.sortedPrescriptions ?? []).filter(\.oneOff)
        XCTAssertFalse(oneOffs.isEmpty)
        for p in oneOffs {
            let role = ExerciseRole(rawValue: p.roleRaw) ?? .accessory
            XCTAssertEqual(p.restSeconds, VolumeLandmarks.restSeconds(role: role, goal: input.goal),
                           "rest must come from the role table, not a flat 60")
            XCTAssertNotEqual(p.restSeconds, 60, "60s flat across the board was the bug")
        }
    }

    /// Re-entry measures the gap from the last *real* session. A recent travel session keeps the
    /// streak but must not suppress the lighter return after a long trip.
    func testReentryIgnoresTravelSessions() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)

        // A real session, then backdate it 20 days (the trip).
        guard let s0 = WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context) else {
            return XCTFail("expected first session")
        }
        WorkoutService.start(s0, context: context)
        for log in s0.sortedLogs where !log.isWarmup { log.actualReps = log.prescribedReps; log.completed = true }
        WorkoutService.complete(s0, programme: programme, context: context)
        s0.date = Date().addingTimeInterval(-20 * 86_400)
        try? context.save()

        // A travel session done "today" — keeps the streak, but isn't a real session.
        guard let travel = WorkoutService.makeTravelSession(
            programme: programme, week: 1, dayIndex: 1, equipment: input.equipment,
            focus: .mirrorDay, minutes: 60, input: input, context: context) else {
            return XCTFail("expected a travel session")
        }
        WorkoutService.start(travel, context: context)
        for log in travel.sortedLogs where !log.isWarmup { log.completed = true; log.actualReps = log.prescribedReps }
        WorkoutService.complete(travel, programme: programme, context: context)

        // Build the next real session — re-entry should fire off the 20-day-old real session.
        let primary = programme.sortedDays[0].sortedPrescriptions[0]
        let before = primary.currentLoad
        let next = WorkoutService.nextUp(for: programme, context: context)
        guard let s2 = WorkoutService.session(for: programme, week: next.week, dayIndex: next.dayIndex, context: context) else {
            return XCTFail("expected the next session")
        }
        XCTAssertTrue(s2.isReentry, "re-entry fires from the last real session, despite the recent travel one")
        XCTAssertLessThan(primary.currentLoad, before, "loads eased down for the return")
    }
}
