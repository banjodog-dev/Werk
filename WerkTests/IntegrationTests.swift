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
        WorkoutService.swap(prescription: p, to: unwrapped, scope: .futureWeeks, input: input,
                            session: session, programme: programme, context: context)

        XCTAssertEqual(p.exerciseID, unwrapped.id)
        XCTAssertNotEqual(p.exerciseID, originalID)
        let working = session.sortedLogs.filter { $0.order == 0 && !$0.isWarmup }
        XCTAssertFalse(working.isEmpty)
        XCTAssertTrue(working.allSatisfy { $0.exerciseID == unwrapped.id }, "session rows now reference the swapped exercise")
    }

    func testSwapThisSessionLeavesPrescriptionUnchanged() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let p = programme.sortedDays[0].sortedPrescriptions[0]
        let originalID = p.exerciseID
        let alt = try XCTUnwrap(ExerciseCatalog.shared
            .candidates(for: p.primaryMuscle, equipment: input.equipment).first { $0.id != originalID })

        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.swap(prescription: p, to: alt, scope: .thisSession, input: input,
                            session: session, programme: programme, context: context)

        XCTAssertEqual(p.exerciseID, originalID, "this-session swap must not touch the programme template")
        let working = session.sortedLogs.filter { $0.order == 0 && !$0.isWarmup }
        XCTAssertTrue(working.allSatisfy { $0.exerciseID == alt.id }, "today's rows use the swapped exercise")
    }

    func testWarmupsCanBeDisabled() throws {
        let context = try makeContext()
        var noWarmups = input
        noWarmups.includeWarmups = false
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: noWarmups), into: context)
        XCTAssertFalse(programme.includeWarmups)
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        XCTAssertTrue(session.sortedLogs.allSatisfy { !$0.isWarmup }, "no warm-up rows when disabled")
    }

    func testSkipAdvancesSequenceWithoutProgressing() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let firstPx = programme.sortedDays[0].sortedPrescriptions[0]
        let loadBefore = firstPx.currentLoad

        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.skip(session, context: context)

        XCTAssertTrue(session.isSkipped)
        XCTAssertFalse(session.isComplete)
        XCTAssertEqual(firstPx.currentLoad, loadBefore, accuracy: 0.001, "skipped lifts must not progress")
        let next = WorkoutService.nextUp(for: programme, context: context)
        XCTAssertEqual(next.dayIndex, 1, "sequence advances past the skipped day")
        XCTAssertEqual(next.week, 1)
    }

    private func makeProfile(in context: ModelContext, minutes: Int = 60) -> TrainingProfile {
        let p = TrainingProfile()
        p.goal = input.goal; p.experience = input.experience; p.units = input.units
        p.daysPerWeek = input.daysPerWeek; p.sessionMinutes = minutes; p.bodyweight = input.bodyweight
        p.equipment = input.equipment
        context.insert(p)
        return p
    }

    func testConvertUnitsKgToLb() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let px = programme.sortedDays[0].sortedPrescriptions[0]
        let kg = px.currentLoad
        XCTAssertGreaterThan(kg, 0)
        let profile = makeProfile(in: context)

        ProgrammeEditor.convertUnits(programme: programme, to: .lb, profile: profile, context: context)

        XCTAssertEqual(programme.units, .lb)
        XCTAssertEqual(px.currentLoad, kg * 2.20462, accuracy: 3) // converted then rounded to lb increment
    }

    func testResizeSessionsAddsAndTrims() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let profile = makeProfile(in: context, minutes: 60)
        let day0 = programme.sortedDays[0]
        let before = day0.sortedPrescriptions.filter { !$0.oneOff }.count

        let up = ProgrammeEditor.resizeSessions(programme: programme, profile: profile, newMinutes: 120, context: context)
        XCTAssertFalse(up.added.isEmpty)
        XCTAssertGreaterThan(day0.sortedPrescriptions.filter { !$0.oneOff }.count, before)

        let down = ProgrammeEditor.resizeSessions(programme: programme, profile: profile, newMinutes: 45, context: context)
        XCTAssertFalse(down.removed.isEmpty)
        XCTAssertLessThanOrEqual(day0.sortedPrescriptions.filter { !$0.oneOff }.count,
                                 ProgrammeFactory.exerciseBudget(minutes: 45))
    }

    func testBackupExportRestoreRoundTrip() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let profile = TrainingProfile(); profile.bodyweight = 82; context.insert(profile)
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        for log in session.sortedLogs where !log.isWarmup { log.actualReps = 7; log.actualLoad = 60; log.completed = true }
        WorkoutService.complete(session, programme: programme, context: context)
        try context.save()

        let data = try XCTUnwrap(BackupService.export(context: context))

        // Restore into a fresh store and confirm the graph survived.
        let restored = try makeContext()
        try BackupService.restore(from: data, context: restored)

        let programmes = try restored.fetch(FetchDescriptor<Programme>())
        XCTAssertEqual(programmes.count, 1)
        XCTAssertEqual(programmes.first?.uuid, programme.uuid)
        XCTAssertEqual(programmes.first?.sortedDays.count, 4)
        XCTAssertGreaterThan(programmes.first?.sortedDays.first?.sortedPrescriptions.count ?? 0, 0)
        let sessions = try restored.fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertEqual(sessions.count, 1)
        XCTAssertTrue(sessions.first?.isComplete ?? false)
        XCTAssertFalse(sessions.first?.sortedLogs.isEmpty ?? true)
        XCTAssertEqual(try restored.fetch(FetchDescriptor<TrainingProfile>()).first?.bodyweight, 82)
    }

    func testAddOneOffExerciseIsSessionScopedAndClearedOnComplete() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        let day = programme.sortedDays[0]
        let baseTemplateCount = day.sortedPrescriptions.count
        let baseOrders = Set(session.sortedLogs.map(\.order))

        // A movement not already in the upper-body day.
        let def = try XCTUnwrap(ExerciseCatalog.shared.candidates(for: .calves, equipment: input.equipment).first)
        WorkoutService.addOneOff(def, role: .isolation, to: session, programme: programme, input: input, context: context)

        // Appears in this session, and on the day as a one-off (excluded from the template view).
        XCTAssertTrue(session.sortedLogs.contains { $0.exerciseID == def.id })
        XCTAssertGreaterThan(Set(session.sortedLogs.map(\.order)).count, baseOrders.count)
        XCTAssertTrue(day.sortedPrescriptions.contains { $0.oneOff })
        XCTAssertEqual(day.sortedPrescriptions.filter { !$0.oneOff }.count, baseTemplateCount)

        // Completing the session removes the one-off so it never persists or progresses.
        for log in session.sortedLogs where !log.isWarmup { log.actualReps = log.prescribedReps; log.completed = true }
        WorkoutService.complete(session, programme: programme, context: context)
        XCTAssertFalse(day.sortedPrescriptions.contains { $0.oneOff }, "one-off cleared on completion")
        XCTAssertEqual(day.sortedPrescriptions.count, baseTemplateCount)
    }

    func testCancelDiscardsSessionWithoutAdvancing() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let firstPx = programme.sortedDays[0].sortedPrescriptions[0]
        let loadBefore = firstPx.currentLoad

        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.start(session, context: context)
        WorkoutService.cancel(session, context: context)

        // Lifts untouched and the sequence did NOT advance — same workout is still up.
        XCTAssertEqual(firstPx.currentLoad, loadBefore, accuracy: 0.001)
        let next = WorkoutService.nextUp(for: programme, context: context)
        XCTAssertEqual(next.week, 1)
        XCTAssertEqual(next.dayIndex, 0)

        // A fresh, unstarted session can be built again for the same slot.
        let fresh = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        XCTAssertNil(fresh.startedAt)
        XCTAssertFalse(fresh.isComplete)
    }

    func testReentryReducesAllLoadsAfterLayoff() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)

        // Complete week 1 day 0, then backdate it 15 days to simulate a trip.
        let s0 = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        for log in s0.sortedLogs where !log.isWarmup { log.actualReps = log.prescribedReps; log.completed = true }
        WorkoutService.complete(s0, programme: programme, context: context)
        s0.date = Date().addingTimeInterval(-15 * 86_400)
        try context.save()

        let day1Primary = programme.sortedDays[1].sortedPrescriptions[0]
        let before = day1Primary.currentLoad

        let next = WorkoutService.nextUp(for: programme, context: context)
        let s1 = try XCTUnwrap(WorkoutService.session(for: programme, week: next.week, dayIndex: next.dayIndex, context: context))

        XCTAssertTrue(s1.isReentry)
        XCTAssertEqual(s1.reentryPercent, 10, "15 days off → ~10% lighter")
        XCTAssertLessThan(day1Primary.currentLoad, before, "all lifts reduced for re-entry")

        // Re-entry must not re-trigger on the very next build (same gap reference).
        let s1Again = try XCTUnwrap(WorkoutService.session(for: programme, week: next.week, dayIndex: next.dayIndex, context: context))
        XCTAssertEqual(s1Again.persistentModelID, s1.persistentModelID, "reuses the same session, no second reduction")
    }

    func testWorkoutTimerRecordsDurationOnCompletion() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))

        WorkoutService.start(session, context: context)
        XCTAssertNotNil(session.startedAt)
        // Simulate ~25 minutes elapsed.
        session.startedAt = Date().addingTimeInterval(-1500)
        try context.save()

        for log in session.sortedLogs where !log.isWarmup { log.actualReps = log.prescribedReps; log.completed = true }
        WorkoutService.complete(session, programme: programme, context: context)

        XCTAssertEqual(Double(session.durationSeconds), 1500, accuracy: 5, "duration captured from the start timer")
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
