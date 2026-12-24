import XCTest
import SwiftUI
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

    func testNewProgrammeWorkoutRIRMatchesDashboardAfterPreviousProgramme() throws {
        let context = try makeContext()
        let previous = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let previousSession = try XCTUnwrap(WorkoutService.session(
            for: previous, week: 2, dayIndex: 0, context: context))
        WorkoutService.start(previousSession, context: context)
        for log in previousSession.sortedLogs where !log.isWarmup {
            log.rir = 2
            log.completed = true
        }
        WorkoutService.complete(previousSession, programme: previous, context: context)

        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        WorkoutService.seedNewProgrammeLoadsFromHistory(programme, context: context)
        let plan = try XCTUnwrap(WorkoutService.weekPlan(for: programme, context: context))
        XCTAssertEqual(plan.week, 1)

        for day in programme.sortedDays {
            let workout = try XCTUnwrap(WorkoutService.session(
                for: programme, week: plan.week, dayIndex: day.dayIndex, context: context))
            let insight = ProgrammeInsights.snapshot(programme: programme, sessions: [workout])
            let target = Periodization.targetRIR(at: Periodization.position(
                week: insight.currentWeek, accumulationWeeks: programme.accumulationWeeks))
            XCTAssertEqual(target, 3)
            let rows = workout.sortedLogs.filter { !$0.isWarmup }
            XCTAssertFalse(rows.isEmpty)
            for row in rows {
                XCTAssertEqual(row.prescribedRIR, target, "\(day.name): \(row.exerciseName)")
                XCTAssertEqual(row.rir, target, "A new workout must not inherit the old recorded RIR")
            }
        }
    }

    func testStoredWeightedPullUpFalsePRIsRepairedChronologically() throws {
        let context = try makeContext()
        let programme = Programme()
        programme.uuid = "pr-repair"
        programme.unitsRaw = Units.kg.rawValue
        context.insert(programme)

        func session(date: Date, load: Double, bodyweight: Double, stampedPR: Bool) -> WorkoutSession {
            let session = WorkoutSession()
            session.date = date
            session.isComplete = true
            session.programmeID = programme.uuid
            context.insert(session)
            let log = SetLog()
            log.exerciseID = "pullup"
            log.exerciseName = "Pull-Up"
            log.actualLoad = load
            log.actualReps = 8
            log.rir = load == 6 ? 0 : 4.5
            log.loadModeRaw = LoadMode.added.rawValue
            log.bodyweightAtTime = bodyweight
            log.bodyweightFactor = 0.95
            log.completed = true
            log.countsForProgression = true
            log.isPR = stampedPR
            log.session = session
            session.setLogs = [log]
            context.insert(log)
            return session
        }

        _ = session(date: Date(timeIntervalSince1970: 1_000), load: 6,
                    bodyweight: 83, stampedPR: false)
        let current = session(date: Date(timeIntervalSince1970: 2_000), load: 5,
                              bodyweight: 90, stampedPR: true)
        try context.save()

        WorkoutService.repairStoredPersonalRecords(context: context)

        XCTAssertFalse(try XCTUnwrap(current.setLogs?.first).isPR)
    }

    /// A SwiftData+CloudKit duplication can leave two Programme records under one uuid, both active,
    /// with drifted state — the app then renders the stale copy on some launches (the Legs B glitch:
    /// a day reverting to its pre-swap exercise at frozen cold-start seeds). Dedup must collapse them,
    /// keeping the trained copy, and leave sessions (linked by the shared uuid string) resolvable.
    func testDeduplicateProgrammesKeepsTrainedCopyAndPreservesSessions() throws {
        let context = try makeContext()
        let real = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let uuid = real.uuid
        // Make the real copy clearly "trained": past cold-start, heavier loads.
        for day in real.sortedDays { for p in day.sortedPrescriptions { p.loadEstimated = false; p.currentLoad += 20 } }
        // A completed session against the shared uuid — must survive the dedup.
        let s = try XCTUnwrap(WorkoutService.session(for: real, week: 1, dayIndex: 0, context: context))
        WorkoutService.start(s, context: context)
        s.sortedLogs.first { !$0.isWarmup }?.completed = true

        // Fabricate the CloudKit-style duplicate: same uuid, active, but untrained cold-start seeds.
        let dup = Programme(); dup.uuid = uuid; dup.isActive = true; dup.title = real.title
        context.insert(dup)
        let day = TrainingDay(); day.dayIndex = 0; day.name = "Dup"; day.programme = dup; context.insert(day)
        let p = ExercisePrescription()
        p.exerciseID = "bb_bench"; p.exerciseName = "Bench"; p.loadEstimated = true; p.currentLoad = 0
        p.day = day; context.insert(p)
        dup.days = [day]
        try context.save()

        XCTAssertEqual((try context.fetch(FetchDescriptor<Programme>())).filter { $0.uuid == uuid }.count, 2)

        WorkoutService.deduplicateProgrammes(context: context)

        let remaining = (try context.fetch(FetchDescriptor<Programme>())).filter { $0.uuid == uuid }
        XCTAssertEqual(remaining.count, 1, "duplicate collapsed to a single programme")
        XCTAssertTrue(remaining[0].sortedDays.contains { $0.sortedPrescriptions.contains { !$0.loadEstimated } },
                      "the surviving copy is the trained one, not the cold-start duplicate")
        // The session still resolves against the surviving programme.
        let sessions = (try context.fetch(FetchDescriptor<WorkoutSession>())).filter { $0.programmeID == uuid }
        XCTAssertFalse(sessions.isEmpty, "sessions linked by the shared uuid survive the dedup")
    }

    /// A future-weeks swap onto a lift with no history is uncalibrated (`loadEstimated`). A stale
    /// CloudKit duplicate still holding the old, calibrated lift must not win and revert the swap.
    func testDeduplicateKeepsSwappedTemplateOverStaleTrainedCopy() throws {
        let context = try makeContext()
        let swapped = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let (_, p, to) = try swapSlot(in: swapped)
        let originalID = p.exerciseID
        try context.save()

        // Stale duplicate: same uuid, original calibrated lift, plus extra load so it ranks as more trained.
        let stale = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        stale.uuid = swapped.uuid
        for day in stale.sortedDays { for rx in day.sortedPrescriptions { rx.loadEstimated = false; rx.currentLoad += 20 } }
        for day in swapped.sortedDays { for rx in day.sortedPrescriptions { rx.loadEstimated = false } }

        WorkoutService.swap(prescription: p, to: to, scope: .futureWeeks, input: input,
                            session: nil, programme: swapped, context: context)
        p.loadEstimated = true   // new lift has no history
        try context.save()
        XCTAssertGreaterThan(swapped.templateRevision, stale.templateRevision)

        WorkoutService.deduplicateProgrammes(context: context)

        let remaining = (try context.fetch(FetchDescriptor<Programme>())).filter { $0.uuid == swapped.uuid }
        XCTAssertEqual(remaining.count, 1)
        let ids = remaining[0].sortedDays.flatMap { $0.sortedPrescriptions.map(\.exerciseID) }
        XCTAssertTrue(ids.contains(to.id), "the swapped exercise survives dedup")
        XCTAssertFalse(originalID == to.id)
    }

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
        WorkoutService.start(session, context: context)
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

    // MARK: - Future-weeks swap must stick (build 63 regression)

    /// A slot with a leg curl when the programme has one, else any isolation slot with an alternative.
    private func swapSlot(in programme: Programme) throws -> (day: TrainingDay, p: ExercisePrescription, to: ExerciseDef) {
        let catalog = ExerciseCatalog.shared
        for day in programme.sortedDays {
            for p in day.sortedPrescriptions where p.exerciseID.contains("leg_curl") {
                if let ext = catalog.exercise(id: "leg_extension"), ext.id != p.exerciseID { return (day, p, ext) }
            }
        }
        for day in programme.sortedDays {
            for p in day.sortedPrescriptions where catalog.exercise(id: p.exerciseID)?.pattern == .isolation {
                let taken = Set(day.sortedPrescriptions.map(\.exerciseID))
                if let alt = catalog.candidates(for: p.primaryMuscle, equipment: input.equipment)
                    .first(where: { !taken.contains($0.id) }) { return (day, p, alt) }
            }
        }
        throw XCTSkip("no swappable isolation slot in the generated programme")
    }

    private func finish(_ s: WorkoutSession, programme: Programme, context: ModelContext) {
        WorkoutService.start(s, context: context)
        for log in s.sortedLogs where !log.isWarmup { log.actualReps = log.prescribedReps; log.rir = 2; log.completed = true }
        WorkoutService.complete(s, programme: programme, context: context)
    }

    /// Everything RootView.task / WerkApp run at launch.
    private func runLaunchRepairs(_ programme: Programme, context: ModelContext) {
        WorkoutService.deduplicateProgrammes(context: context)
        WorkoutService.migrateLoadModel(programme, context: context)
        WorkoutService.resumeEstimatedLoadsFromHistory(programme, context: context)
        WorkoutService.repairOpenLegacyNewBlockSeedIfNeeded(programme, context: context,
                                                            defaults: UserDefaults(suiteName: "swap-\(UUID())")!)
        WorkoutService.normalizeDayCount(programme, context: context)
        WorkoutService.pruneOrphanedSessions(programme, context: context)
    }

    private func workingIDs(_ s: WorkoutSession, order: Int) -> Set<String> {
        Set(s.workingSets(forOrder: order).map(\.exerciseID))
    }

    func testFutureWeeksSwapSurvivesCompletionNextWeekBuildAndLaunchRepairs() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let (day, p, to) = try swapSlot(in: programme)
        let originalID = p.exerciseID
        let order = p.order

        let week1 = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: day.dayIndex, context: context))
        WorkoutService.swap(prescription: p, to: to, scope: .futureWeeks, input: input,
                            session: week1, programme: programme, context: context)
        try context.save()
        XCTAssertEqual(p.exerciseID, to.id)
        XCTAssertEqual(workingIDs(week1, order: order), [to.id])

        finish(week1, programme: programme, context: context)
        XCTAssertEqual(p.exerciseID, to.id, "completing the session must not rewrite the template")

        let week2 = try XCTUnwrap(WorkoutService.session(for: programme, week: 2, dayIndex: day.dayIndex, context: context))
        XCTAssertEqual(workingIDs(week2, order: order), [to.id])

        runLaunchRepairs(programme, context: context)

        let template = try XCTUnwrap(programme.sortedDays.first { $0.dayIndex == day.dayIndex }?
            .sortedPrescriptions.first { $0.order == order })
        XCTAssertEqual(template.exerciseID, to.id)
        XCTAssertNotEqual(template.exerciseID, originalID)
        let again = try XCTUnwrap(WorkoutService.session(for: programme, week: 2, dayIndex: day.dayIndex, context: context))
        XCTAssertEqual(workingIDs(again, order: order), [to.id])
    }

    func testFutureWeeksSwapUpdatesNextWeekSessionMaterialisedBeforeTheSwap() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let (day, p, to) = try swapSlot(in: programme)
        let order = p.order

        let week1 = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: day.dayIndex, context: context))
        let prebuiltWeek2 = try XCTUnwrap(WorkoutService.session(for: programme, week: 2, dayIndex: day.dayIndex, context: context))
        XCTAssertEqual(workingIDs(prebuiltWeek2, order: order), [p.exerciseID])

        WorkoutService.swap(prescription: p, to: to, scope: .futureWeeks, input: input,
                            session: week1, programme: programme, context: context)
        try context.save()
        XCTAssertEqual(workingIDs(prebuiltWeek2, order: order), [to.id], "already-built next week must follow the swap")

        finish(week1, programme: programme, context: context)
        runLaunchRepairs(programme, context: context)

        let week2 = try XCTUnwrap(WorkoutService.session(for: programme, week: 2, dayIndex: day.dayIndex, context: context))
        XCTAssertTrue(week2 === prebuiltWeek2)
        XCTAssertEqual(workingIDs(week2, order: order), [to.id])
        XCTAssertEqual(p.exerciseID, to.id)
    }

    func testFutureWeeksSwapFromLaterWeekAlsoUpdatesEarlierOpenSession() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let (day, p, to) = try swapSlot(in: programme)
        let order = p.order

        let earlier = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: day.dayIndex, context: context))
        let current = try XCTUnwrap(WorkoutService.session(for: programme, week: 2, dayIndex: day.dayIndex, context: context))
        WorkoutService.swap(prescription: p, to: to, scope: .futureWeeks, input: input,
                            session: current, programme: programme, context: context)
        XCTAssertEqual(workingIDs(current, order: order), [to.id])
        XCTAssertEqual(workingIDs(earlier, order: order), [to.id], "an open earlier-week slot must not resurface the old lift")
    }

    func testFutureWeeksSwapKeepsCompletedSetsInStartedSlot() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let (day, p, to) = try swapSlot(in: programme)
        let order = p.order
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: day.dayIndex, context: context))
        WorkoutService.start(session, context: context)
        let done = try XCTUnwrap(session.workingSets(forOrder: order).first)
        done.completed = true
        WorkoutService.swap(prescription: p, to: to, scope: .futureWeeks, input: input,
                            session: session, programme: programme, context: context)
        XCTAssertEqual(p.exerciseID, to.id)
        XCTAssertTrue(session.sortedLogs.contains { $0 === done }, "logged work is never discarded")
        let week2 = try XCTUnwrap(WorkoutService.session(for: programme, week: 2, dayIndex: day.dayIndex, context: context))
        XCTAssertEqual(workingIDs(week2, order: order), [to.id])
    }

    func testSwapBackToKnownExerciseResumesItsEarnedLoadAndRepStep() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let day = try XCTUnwrap(programme.sortedDays.first)
        let p = try XCTUnwrap(day.sortedPrescriptions.first { $0.role == .primary })
        // Mimic the currently-programmed custom/machine variant that is being replaced.
        p.exerciseID = "custom:machine_leg_press"
        p.exerciseName = "Machine Leg Press"

        // Exact Leg Press history from the prior week: the 200 kg load was demonstrated and the
        // 6-rep floor was cleared, so double progression should resume at 200 × 7 — never at the
        // generic ~170 kg cold-start estimate shown in the regression screenshot.
        let prior = WorkoutSession()
        prior.date = Date().addingTimeInterval(-7 * 24 * 60 * 60)
        prior.week = 3
        prior.blockNumber = 1
        prior.dayIndex = day.dayIndex
        prior.dayName = day.name
        prior.programmeID = programme.uuid
        prior.isComplete = true
        context.insert(prior)
        var priorRows: [SetLog] = []
        for (index, reps) in [6, 6, 8, 8].enumerated() {
            let log = SetLog()
            log.order = p.order
            log.setIndex = index
            log.exerciseID = "leg_press"
            log.exerciseName = "Leg Press"
            log.prescribedLoad = 200
            log.actualLoad = 200
            log.prescribedReps = 6
            log.actualReps = reps
            log.rir = 3
            log.completed = true
            log.countsForProgression = true
            log.loadModeRaw = LoadMode.total.rawValue
            log.metricRaw = SetMetric.reps.rawValue
            log.bodyweightAtTime = input.bodyweight
            log.session = prior
            context.insert(log)
            priorRows.append(log)
        }
        prior.setLogs = priorRows
        try context.save()

        let current = try XCTUnwrap(
            WorkoutService.session(for: programme, week: 4, dayIndex: day.dayIndex, context: context))
        let legPress = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "leg_press"))
        WorkoutService.swap(prescription: p, to: legPress, scope: .futureWeeks, input: input,
                            session: current, programme: programme, context: context)

        XCTAssertEqual(p.exerciseID, "leg_press")
        XCTAssertEqual(p.currentLoad, 200, accuracy: 0.001)
        XCTAssertEqual(p.currentRepTarget, 7)
        XCTAssertFalse(p.loadEstimated, "history-backed resume is demonstrated data, not an estimate")
        let currentRows = current.sortedLogs.filter {
            $0.order == p.order && !$0.isWarmup && $0.countsForProgression
        }
        XCTAssertFalse(currentRows.isEmpty)
        XCTAssertTrue(currentRows.allSatisfy { abs($0.actualLoad - 200) < 0.001 })
        XCTAssertTrue(currentRows.allSatisfy { $0.actualReps == 7 })

        // Also repair a swap already persisted by the old implementation. Starting the overall
        // timer is safe; the slot can still be rebuilt because none of its actual sets are complete.
        p.currentLoad = 170
        p.currentRepTarget = 6
        p.blockStartLoad = 170
        p.loadEstimated = true
        p.loadSource = .legacyUnknown
        current.startedAt = Date()
        for row in current.sortedLogs where row.order == p.order {
            row.prescribedLoad = 170
            row.actualLoad = 170
            if !row.isWarmup { row.prescribedReps = 6; row.actualReps = 6 }
        }
        XCTAssertGreaterThanOrEqual(WorkoutService.resumeEstimatedLoadsFromHistory(programme, context: context), 1)
        XCTAssertEqual(p.currentLoad, 200, accuracy: 0.001)
        XCTAssertEqual(p.currentRepTarget, 7)
        let repairedRows = current.sortedLogs.filter {
            $0.order == p.order && !$0.isWarmup && $0.countsForProgression
        }
        XCTAssertTrue(repairedRows.allSatisfy { abs($0.actualLoad - 200) < 0.001 })
        XCTAssertTrue(repairedRows.allSatisfy { $0.actualReps == 7 })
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

    // MARK: - Mid-session swap keeps logged sets (build 72 regression)

    /// Start a slot and log its first working set at a load no seeding would produce, so any leak of
    /// the replaced lift's numbers into the new lift is visible.
    private func logFirstSet(of order: Int, in session: WorkoutSession,
                             context: ModelContext) throws -> (row: SetLog, load: Double, remaining: Int) {
        WorkoutService.start(session, context: context)
        let row = try XCTUnwrap(session.workingSets(forOrder: order).first)
        let load = row.actualLoad + 100
        row.actualLoad = load
        row.actualReps = 9
        row.rir = 3
        row.completed = true
        return (row, load, WorkoutService.workingSetCount(forOrder: order, in: session) - 1)
    }

    /// Jordan's report: Seated Cable Row set 1 logged, then Future weeks → Chest Supported Dumbbell
    /// Row. The template changed but today's card stayed on the cable row, because the propagation
    /// skipped any slot holding completed work.
    func testMidSessionFutureWeeksSwapMovesRemainingSetsAndKeepsLoggedOnes() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let (day, p, to) = try swapSlot(in: programme)
        let originalID = p.exerciseID
        let order = p.order
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: day.dayIndex, context: context))
        let prebuiltWeek2 = try XCTUnwrap(WorkoutService.session(for: programme, week: 2, dayIndex: day.dayIndex, context: context))
        let (done, loggedLoad, remaining) = try logFirstSet(of: order, in: session, context: context)
        let loggedIndex = done.setIndex
        XCTAssertGreaterThan(remaining, 0)

        WorkoutService.swap(prescription: p, to: to, scope: .futureWeeks, input: input,
                            session: session, programme: programme, context: context)

        // Template follows the swap.
        XCTAssertEqual(p.exerciseID, to.id)
        XCTAssertEqual(p.exerciseName, to.name)

        // The logged set is untouched and still the original lift, first in the slot. It keeps its
        // index (a running rest timer is anchored to it); the new lift's rows follow it.
        let slot = session.sortedLogs.filter { $0.order == order }
        XCTAssertEqual(done.setIndex, loggedIndex)
        XCTAssertEqual(Set(slot.map(\.setIndex)).count, slot.count, "no two rows share an index")
        XCTAssertTrue(slot.filter { $0 !== done }.allSatisfy { $0.setIndex > loggedIndex })
        let working = session.workingSets(forOrder: order)
        XCTAssertTrue(working.first === done, "logged work is never discarded or reordered")
        XCTAssertEqual(done.exerciseID, originalID)
        XCTAssertTrue(done.completed)
        XCTAssertEqual(done.actualLoad, loggedLoad, accuracy: 0.001)
        XCTAssertEqual(done.actualReps, 9)

        // Every unlogged row — working sets and any warm-ups — is now the new lift, immediately.
        let rest = Array(working.dropFirst())
        XCTAssertEqual(WorkoutService.primarySetCount(in: rest), remaining, "the remaining set count carries over")
        XCTAssertTrue(rest.allSatisfy { $0.exerciseID == to.id && $0.exerciseName == to.name && !$0.completed })
        XCTAssertTrue(slot.filter { !$0.completed }.allSatisfy { $0.exerciseID == to.id })
        // Seeded for the new lift, not copied from the replaced lift's logged set.
        let straight = rest.filter { $0.countsForProgression && $0.specialSet != .backoff }
        XCTAssertFalse(straight.isEmpty)
        XCTAssertTrue(straight.allSatisfy { abs($0.actualLoad - p.currentLoad) < 0.001 })
        XCTAssertTrue(straight.allSatisfy { abs($0.actualLoad - loggedLoad) > 0.001 })

        // Already-built later weeks follow the swap too.
        XCTAssertEqual(workingIDs(prebuiltWeek2, order: order), [to.id])

        // Finishing the workout credits each lift with its own sets and never progresses the new
        // lift off the replaced lift's numbers.
        let newRows = rest.filter(\.countsForProgression).count
        for row in rest { row.actualReps = row.prescribedReps; row.rir = 2; row.completed = true }
        let summary = try XCTUnwrap(WorkoutService.complete(session, programme: programme, context: context))
        XCTAssertEqual(p.exerciseID, to.id, "completing the session must not undo the template swap")
        XCTAssertLessThan(p.currentLoad, loggedLoad, "the replaced lift's load must not seed the new lift")
        XCTAssertGreaterThanOrEqual(summary.setsCompleted, 1 + remaining)
        let histories = WorkoutService.exerciseHistories(for: programme, dayIndex: day.dayIndex, context: context)
        let original = try XCTUnwrap(histories[originalID])
        XCTAssertEqual(original.lastSets.count, 1)
        XCTAssertEqual(try XCTUnwrap(original.lastSets.first).load, loggedLoad, accuracy: 0.001)
        XCTAssertEqual(histories[to.id]?.lastSets.count, newRows)

        let week2 = try XCTUnwrap(WorkoutService.session(for: programme, week: 2, dayIndex: day.dayIndex, context: context))
        XCTAssertEqual(workingIDs(week2, order: order), [to.id])
    }

    func testMidSessionThisSessionSwapKeepsLoggedSetsAndLeavesTemplate() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let (day, p, to) = try swapSlot(in: programme)
        let originalID = p.exerciseID
        let originalLoad = p.currentLoad
        let originalRepTarget = p.currentRepTarget
        let revision = programme.templateRevision
        let order = p.order
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: day.dayIndex, context: context))
        let prebuiltWeek2 = try XCTUnwrap(WorkoutService.session(for: programme, week: 2, dayIndex: day.dayIndex, context: context))
        let (done, loggedLoad, remaining) = try logFirstSet(of: order, in: session, context: context)

        WorkoutService.swap(prescription: p, to: to, scope: .thisSession, input: input,
                            session: session, programme: programme, context: context)

        // The programme is untouched, including sessions already built for later weeks.
        XCTAssertEqual(p.exerciseID, originalID)
        XCTAssertEqual(p.currentLoad, originalLoad, accuracy: 0.001)
        XCTAssertEqual(programme.templateRevision, revision)
        XCTAssertEqual(workingIDs(prebuiltWeek2, order: order), [originalID])

        // Today: the logged set stays on the original lift, the rest move to the substitute.
        let working = session.workingSets(forOrder: order)
        XCTAssertTrue(working.first === done, "this-session swap must not wipe logged work")
        XCTAssertEqual(done.exerciseID, originalID)
        XCTAssertEqual(done.actualLoad, loggedLoad, accuracy: 0.001)
        let rest = Array(working.dropFirst())
        XCTAssertEqual(WorkoutService.primarySetCount(in: rest), remaining)
        XCTAssertTrue(rest.allSatisfy { $0.exerciseID == to.id && !$0.completed })

        // Completing neither progresses the original off a substitute's sets nor rewrites it.
        for row in rest { row.actualReps = row.prescribedReps; row.rir = 2; row.completed = true }
        WorkoutService.complete(session, programme: programme, context: context)
        XCTAssertEqual(p.exerciseID, originalID)
        XCTAssertEqual(p.currentLoad, originalLoad, accuracy: 0.001)
        XCTAssertEqual(p.currentRepTarget, originalRepTarget)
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
        WorkoutService.skip(session, programme: programme, context: context)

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

    func testUnsupportedBackupVersionLeavesExistingDataUntouched() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let data = try XCTUnwrap(BackupService.export(context: context))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["version"] = 999
        json["programmes"] = []
        let unsupported = try JSONSerialization.data(withJSONObject: json)
        XCTAssertThrowsError(try BackupService.restore(from: unsupported, context: context))
        XCTAssertEqual(try context.fetch(FetchDescriptor<Programme>()).first?.uuid, programme.uuid)
        XCTAssertFalse(programme.sortedDays.isEmpty)
    }

    func testBackupWithoutNewOptionalFieldsRemainsReadable() throws {
        let context = try makeContext()
        _ = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let data = try XCTUnwrap(BackupService.export(context: context))
        let newKeys: Set<String> = ["setupNotes", "note", "onDeckPreview", "designSourceRaw",
                                    "designNote", "designRationale", "designedAt"]
        func strip(_ value: Any) -> Any {
            if let object = value as? [String: Any] {
                return object.filter { !newKeys.contains($0.key) }.mapValues(strip)
            }
            if let array = value as? [Any] { return array.map(strip) }
            return value
        }
        let legacy = try JSONSerialization.data(withJSONObject: strip(JSONSerialization.jsonObject(with: data)))
        let restored = try makeContext()
        try BackupService.restore(from: legacy, context: restored)
        let programme = try XCTUnwrap(restored.fetch(FetchDescriptor<Programme>()).first)
        XCTAssertEqual(programme.sortedDays.count, 4)
        XCTAssertEqual(programme.sortedDays.first?.sortedPrescriptions.first?.setupNotes, "")
    }

    func testWeightLabelsPreserveQuarterKiloPrecision() {
        let quarter = 1.25.formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
        XCTAssertEqual(Format.load(1.25, units: .kg), "\(quarter) kg")
        XCTAssertEqual(Format.load(1.25, units: .kg, mode: .added), "+\(quarter) kg")
        XCTAssertEqual(Format.load(1.25, units: .kg, mode: .assisted), "−\(quarter) kg")
        XCTAssertEqual(Format.load(60, units: .kg), "60 kg")
    }

    func testBackupExportRestoreRoundTrip() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let profile = TrainingProfile(); profile.bodyweight = 82
        profile.exerciseRotation = .maximumVariety
        context.insert(profile)
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.start(session, context: context)
        for log in session.sortedLogs where !log.isWarmup { log.actualReps = 7; log.actualLoad = 60; log.completed = true }
        session.sortedLogs.first(where: { !$0.isWarmup })?.excludesProgrammeProgression = true
        WorkoutService.complete(session, programme: programme, context: context)
        session.setExerciseNote("Seat 4; comfortable range", forOrder: 0)
        session.onDeckPreview = "A little stronger today."
        programme.sortedDays.first?.sortedPrescriptions.first?.setupNotes = "Bench at 30 degrees"
        programme.designSourceRaw = DesignSource.unknown.rawValue
        programme.designNote = "Offline template"
        programme.designRationale = "Balanced upper/lower split"
        programme.designedAt = Date(timeIntervalSince1970: 1_700_000_000)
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
        XCTAssertEqual(sessions.first?.exerciseNote(forOrder: 0), "Seat 4; comfortable range")
        XCTAssertEqual(sessions.first?.onDeckPreview, "A little stronger today.")
        XCTAssertEqual(programmes.first?.sortedDays.first?.sortedPrescriptions.first?.setupNotes, "Bench at 30 degrees")
        XCTAssertEqual(programmes.first?.designNote, programme.designNote)
        XCTAssertEqual(programmes.first?.designRationale, programme.designRationale)
        XCTAssertEqual(programmes.first?.designedAt, programme.designedAt)
        XCTAssertTrue(sessions.first?.isComplete ?? false)
        XCTAssertFalse(sessions.first?.sortedLogs.isEmpty ?? true)
        XCTAssertTrue(sessions.first?.sortedLogs.contains(where: \.excludesProgrammeProgression) ?? false)
        XCTAssertEqual(try restored.fetch(FetchDescriptor<TrainingProfile>()).first?.bodyweight, 82)
        XCTAssertEqual(try restored.fetch(FetchDescriptor<TrainingProfile>()).first?.exerciseRotation,
                       .maximumVariety)
        XCTAssertEqual(programmes.first?.sortedDays.first?.sortedPrescriptions.first?.loadSource,
                       programme.sortedDays.first?.sortedPrescriptions.first?.loadSource)
    }

    func testNewProgrammeUsesConservativeHistorySeedWithoutAwardingProgression() throws {
        let context = try makeContext()
        WorkoutService.upsertTrainingProfile(input, context: context)

        var oldInput = input
        oldInput.daysPerWeek = 6
        let old = WorkoutService.insert(ProgrammeFactory.make(input: oldInput), into: context)

        var newInput = input
        newInput.goal = .fatLossRecomp
        newInput.daysPerWeek = 5
        let newProgramme = WorkoutService.insert(ProgrammeFactory.make(input: newInput), into: context)

        let oldIDs = Set(old.sortedDays.flatMap { $0.sortedPrescriptions.map(\.exerciseID) })
        let target = try XCTUnwrap(newProgramme.sortedDays.flatMap(\.sortedPrescriptions).first {
            oldIDs.contains($0.exerciseID) && $0.loadMode == .total && $0.metric == .reps
        })

        // The most recent session clearly owns 100 at high reps. The retired resume path would run
        // that through double progression and prescribe 100 + one increment in the new Week 1.
        let history = WorkoutSession()
        history.date = Date().addingTimeInterval(-86_400)
        history.week = 5
        history.blockNumber = 1
        history.dayIndex = 0
        history.dayName = "Previous programme"
        history.programmeID = old.uuid
        history.isComplete = true
        context.insert(history)
        var logs: [SetLog] = []
        for index in 0..<target.baseSets {
            let log = SetLog()
            log.order = 0
            log.setIndex = index
            log.exerciseID = target.exerciseID
            log.exerciseName = target.exerciseName
            log.prescribedLoad = 100
            log.actualLoad = 100
            log.prescribedReps = target.repMax
            log.actualReps = target.repMax + 5
            log.rir = 3
            log.completed = true
            log.countsForProgression = true
            log.loadModeRaw = target.loadModeRaw
            log.bodyweightAtTime = input.bodyweight
            log.bodyweightFactor = target.bodyweightFactor
            log.unitCount = target.unitCount
            log.metricRaw = SetMetric.reps.rawValue
            log.session = history
            context.insert(log)
            logs.append(log)
        }
        history.setLogs = logs
        try context.save()

        let coldStart = target.currentLoad
        XCTAssertEqual(WorkoutService.resumeEstimatedLoadsFromHistory(newProgramme, context: context), 0,
                       "a new cold-start row is not a legacy broken swap")
        XCTAssertEqual(target.currentLoad, coldStart, accuracy: 0.001)

        XCTAssertGreaterThanOrEqual(
            WorkoutService.seedNewProgrammeLoadsFromHistory(newProgramme, context: context), 1)
        XCTAssertEqual(target.currentLoad, 100, accuracy: 0.001,
                       "history may anchor Week 1, but must not add an unperformed increment")
        XCTAssertEqual(target.blockStartLoad, 100, accuracy: 0.001)
        XCTAssertEqual(target.currentRepTarget, target.repMin)
        XCTAssertEqual(target.currentRIR, 3, accuracy: 0.001)
        XCTAssertEqual(target.loadSource, .historySeed)
        XCTAssertFalse(target.loadEstimated)
    }

    func testNewestTrainingProfileWinsAndUpsertLeavesExactlyOne() throws {
        let context = try makeContext()
        let old = TrainingProfile()
        old.goal = .hypertrophy
        old.createdAt = Date(timeIntervalSince1970: 1_000)
        context.insert(old)
        let recent = TrainingProfile()
        recent.goal = .fatLossRecomp
        recent.daysPerWeek = 5
        recent.createdAt = Date(timeIntervalSince1970: 2_000)
        context.insert(recent)
        try context.save()

        WorkoutService.deduplicateTrainingProfiles(context: context)
        var profiles = try context.fetch(FetchDescriptor<TrainingProfile>())
        XCTAssertEqual(profiles.count, 1)
        XCTAssertEqual(profiles.first?.goal, .fatLossRecomp)
        XCTAssertEqual(profiles.first?.daysPerWeek, 5)

        var replacement = input
        replacement.goal = .strength
        replacement.daysPerWeek = 4
        replacement.exerciseRotation = .maximumVariety
        WorkoutService.upsertTrainingProfile(replacement, context: context)
        profiles = try context.fetch(FetchDescriptor<TrainingProfile>())
        XCTAssertEqual(profiles.count, 1)
        XCTAssertEqual(profiles.first?.goal, .strength)
        XCTAssertEqual(profiles.first?.daysPerWeek, 4)
        XCTAssertEqual(profiles.first?.exerciseRotation, .maximumVariety)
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
        WorkoutService.start(session, context: context)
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
        WorkoutService.start(s0, context: context)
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

    func testCannotCompleteUnstartedOrUnloggedSession() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let firstPx = programme.sortedDays[0].sortedPrescriptions[0]
        let loadBefore = firstPx.currentLoad

        // Never started → not completable, and completing is a no-op (no phantom progression).
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        XCTAssertFalse(WorkoutService.canComplete(session))
        XCTAssertNil(WorkoutService.complete(session, programme: programme, context: context))
        XCTAssertFalse(session.isComplete)

        // Started but nothing logged → still not completable.
        WorkoutService.start(session, context: context)
        XCTAssertFalse(WorkoutService.canComplete(session))

        // One logged working set → now completable, and progression runs.
        let firstWorking = try XCTUnwrap(session.sortedLogs.first { !$0.isWarmup })
        firstWorking.completed = true
        XCTAssertTrue(WorkoutService.canComplete(session))
        let summary = WorkoutService.complete(session, programme: programme, context: context)
        XCTAssertNotNil(summary)
        XCTAssertTrue(session.isComplete)
        XCTAssertGreaterThanOrEqual(firstPx.currentLoad, loadBefore)
    }

    func testWeekPlanRecommendsAndTracksCompletion() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)

        // Fresh programme: week 1, day 0 recommended, nothing resolved.
        let plan0 = try XCTUnwrap(WorkoutService.weekPlan(for: programme, context: context))
        XCTAssertEqual(plan0.week, 1)
        XCTAssertEqual(plan0.recommendedDayIndex, 0)
        XCTAssertEqual(plan0.days.count, 4)
        XCTAssertTrue(plan0.days.allSatisfy { !$0.resolvedThisWeek })
        XCTAssertTrue(plan0.days.allSatisfy { $0.lastCompleted == nil })

        // Train day 0 → it's marked done this week with a completion date, and day 1 is recommended.
        let s = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.start(s, context: context)
        for log in s.sortedLogs where !log.isWarmup { log.actualReps = log.prescribedReps; log.completed = true }
        WorkoutService.complete(s, programme: programme, context: context)

        let plan1 = try XCTUnwrap(WorkoutService.weekPlan(for: programme, context: context))
        XCTAssertEqual(plan1.recommendedDayIndex, 1)
        XCTAssertTrue(plan1.days[0].resolvedThisWeek)
        XCTAssertNotNil(plan1.days[0].lastCompleted)
        XCTAssertFalse(plan1.days[1].resolvedThisWeek)
    }

    func testPerHandDumbbellEffectiveLoadDoublesForBilateral() throws {
        // A bilateral dumbbell movement is logged per-hand; effective load (for e1RM/volume) is ×2.
        let dbBench = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "db_bench"))
        XCTAssertEqual(dbBench.unitCount, 2)
        let oneArmRow = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "db_row"))
        XCTAssertEqual(oneArmRow.unitCount, 1, "unilateral dumbbell movement uses a single implement")

        let log = SetLog()
        log.loadModeRaw = LoadMode.total.rawValue
        log.unitCount = 2
        log.actualLoad = 30          // 30 kg per hand
        XCTAssertEqual(log.effectiveLoad, 60, accuracy: 0.001, "two 30 kg dumbbells = 60 kg effective")
    }

    func testDropSetDescendsInLoadAndDoesNotBlockProgression() throws {
        let context = try makeContext()
        // Hypertrophy ⇒ isolation work is auto-assigned drop sets.
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)

        // Find a day with a loaded drop-set exercise and build it.
        var found: (dayIndex: Int, order: Int, load: Double)?
        for day in programme.sortedDays {
            // Very light prescriptions can sit at the smallest available plate increment, where a
            // 20% reduction rounds back to the same number and a physical drop is impossible.
            if let px = day.sortedPrescriptions.first(where: {
                guard $0.specialSet == .dropSet, $0.currentLoad > 0 else { return false }
                let firstDrop = WorkoutService.nextDropLoad($0.currentLoad, increment: $0.loadIncrement)
                return firstDrop >= $0.loadIncrement && firstDrop < $0.currentLoad
            }) {
                found = (day.dayIndex, px.order, px.currentLoad); break
            }
        }
        let target = try XCTUnwrap(found, "a hypertrophy programme should have a loaded drop-set isolation lift")
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: target.dayIndex, context: context))
        let px = try XCTUnwrap(programme.sortedDays[target.dayIndex].sortedPrescriptions.first { $0.order == target.order })

        let rows = session.sortedLogs.filter { $0.order == target.order && !$0.isWarmup }
        let dropRows = rows.filter { $0.specialSet == .dropSet }
        XCTAssertGreaterThanOrEqual(dropRows.count, 2, "drop set expands into a top set + at least one drop")

        // Exactly one counting top set at the working load; the rest are lighter, non-counting drops.
        let counting = dropRows.filter(\.countsForProgression)
        XCTAssertEqual(counting.count, 1)
        let topLoad = try XCTUnwrap(counting.first).actualLoad
        XCTAssertEqual(topLoad, target.load, accuracy: 0.001)
        let drops = dropRows.filter { !$0.countsForProgression }
        XCTAssertFalse(drops.isEmpty)
        XCTAssertTrue(drops.allSatisfy { $0.prescribedReps == 0 && $0.enteredReps == nil })
        XCTAssertEqual(counting.first?.actualReps, px.currentRepTarget)
        XCTAssertTrue(drops.allSatisfy { $0.actualLoad < target.load }, "drops are lighter than the top set")
        // Strictly descending.
        let loads = dropRows.map(\.actualLoad)
        XCTAssertEqual(loads, loads.sorted(by: >), "loads descend through the cluster")

        // Top set clears the ceiling; drops bottom out at low reps. Progression must still add load
        // (the lighter drops are excluded from the decision).
        WorkoutService.start(session, context: context)
        for row in rows where row.order == target.order {
            row.completed = true
            row.actualReps = row.countsForProgression ? px.repMax : 4
            row.rir = 1
        }
        WorkoutService.complete(session, programme: programme, context: context)
        XCTAssertGreaterThan(px.currentLoad, target.load, "cleared ceiling on the top set ⇒ load progresses despite low-rep drops")
    }

    func testStagedDropClusterStaysBlankAndDescendingAfterBaselineReset() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let day = try XCTUnwrap(programme.sortedDays.first)
        let p = try XCTUnwrap(day.sortedPrescriptions.first { $0.metric == .reps && $0.loadMode == .total })
        p.specialSetRaw = SpecialSet.dropSet.rawValue
        p.loadIncrement = 2.5
        p.currentLoad = 100
        let session = WorkoutService.build(day: day, programme: programme, week: 1, context: context)
        let drops = session.workingSets(forOrder: p.order).filter(\.isDropContinuation)
        XCTAssertEqual(drops.count, 2)
        let suggestions = BaselineService.preview(programme: programme, context: context).map { item in
            BaselineService.Suggestion(prescription: item.prescription, dayName: item.dayName,
                previousLoad: item.previousLoad, load: item.prescription === p ? 50 : item.load, reason: item.reason)
        }
        try BaselineService.apply(suggestions, programme: programme, context: context)
        XCTAssertEqual(drops.map(\.actualLoad), [40, 32.5])
        XCTAssertTrue(drops.allSatisfy { $0.needsDropReps && $0.prescribedReps == 0 })

        // Simulate an unstarted session staged by an older build.
        for row in drops {
            row.prescribedReps = 20
            row.actualReps = 20
        }
        WorkoutService.start(session, context: context)
        XCTAssertTrue(drops.allSatisfy { $0.needsDropReps && $0.prescribedReps == 0 })
    }

    func testConvertedDropRequiresRepsAndBlankSurvivesBackup() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let day = try XCTUnwrap(programme.sortedDays.first)
        let p = try XCTUnwrap(day.sortedPrescriptions.first { $0.metric == .reps && $0.loadMode == .total })
        p.specialSetRaw = SpecialSet.none.rawValue
        p.currentLoad = 50
        p.loadIncrement = 2.5
        p.repMax = 20
        let session = WorkoutService.build(day: day, programme: programme, week: 1, context: context)
        WorkoutService.start(session, context: context)
        WorkoutService.convertTechnique(order: p.order, to: .dropSet, in: session,
                                        programme: programme, context: context)
        WorkoutService.adjustReps(order: p.order, to: 10, in: session, context: context)
        let rows = session.workingSets(forOrder: p.order)
        let anchor = try XCTUnwrap(rows.last { $0.countsForProgression })
        XCTAssertEqual(anchor.actualReps, 10)
        let drops = rows.filter(\.isDropContinuation)
        XCTAssertEqual(drops.count, 2)
        let first = try XCTUnwrap(drops.first)
        let second = try XCTUnwrap(drops.last)
        XCTAssertTrue(drops.allSatisfy { $0.prescribedReps == 0 && $0.enteredReps == nil })
        XCTAssertFalse(first.toggleCompletion())
        XCTAssertFalse(first.completed)
        XCTAssertFalse(WorkoutService.canComplete(session))
        XCTAssertTrue(anchor.toggleCompletion())
        first.enteredReps = 6
        XCTAssertTrue(first.toggleCompletion())
        first.enteredReps = nil
        XCTAssertEqual(first.actualReps, 6, "clearing during an edit cannot zero completed work")
        XCTAssertFalse(second.toggleCompletion())
        XCTAssertEqual(second.e1RM, 0)
        XCTAssertEqual(second.recordE1RM, 0)
        let summary = try XCTUnwrap(WorkoutService.complete(session, programme: programme, context: context))
        XCTAssertEqual(summary.setsCompleted, 2)
        XCTAssertEqual(summary.totalVolume, anchor.effectiveLoad * 10 + first.effectiveLoad * 6, accuracy: 0.001)
        let history = try XCTUnwrap(WorkoutService.exerciseHistories(for: programme, context: context)[p.exerciseID])
        XCTAssertEqual(history.lastDrops, 1)
        XCTAssertEqual(history.lastSets.map(\.reps), [10])

        let data = try XCTUnwrap(BackupService.export(context: context))
        let restored = try makeContext()
        try BackupService.restore(from: data, context: restored)
        let saved = try XCTUnwrap(restored.fetch(FetchDescriptor<WorkoutSession>()).first)
        let savedDrops = saved.workingSets(forOrder: p.order).filter(\.isDropContinuation)
        XCTAssertEqual(savedDrops.map(\.actualReps), [6, 0])
        XCTAssertEqual(savedDrops.map(\.completed), [true, false])
        XCTAssertTrue(savedDrops.last?.needsDropReps == true)
    }

    func testDropSetCanBecomeRestPauseAfterTwoFullSetsWithoutLosingWork() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let day = try XCTUnwrap(programme.sortedDays.first)
        let px = try XCTUnwrap(day.sortedPrescriptions.first {
            $0.currentLoad >= max($0.loadIncrement * 2, 5)
        }, "need a loaded exercise that can form an intensity cluster")
        px.specialSetRaw = SpecialSet.dropSet.rawValue
        px.sets = 3
        px.baseSets = 3

        let session = try XCTUnwrap(
            WorkoutService.session(for: programme, week: 1, dayIndex: day.dayIndex, context: context))
        let before = session.sortedLogs.filter { $0.order == px.order && !$0.isWarmup }
        let fullSets = before.filter(\.countsForProgression)
        XCTAssertEqual(fullSets.count, 3)
        XCTAssertEqual(before.filter { $0.specialSet == .dropSet && !$0.countsForProgression }.count, 2)

        // Preserve concrete logged values, not just the fact that these rows were completed.
        for (index, row) in fullSets.prefix(2).enumerated() {
            row.completed = true
            row.actualLoad += Double(index) * px.loadIncrement
            row.actualReps += index
        }
        let completedSnapshot = fullSets.prefix(2).map { ($0.id, $0.actualLoad, $0.actualReps) }
        XCTAssertTrue(WorkoutService.canConvertTechnique(order: px.order, in: session),
                      "the picker should remain available while the third full set is unperformed")

        WorkoutService.convertTechnique(order: px.order, to: .restPause, in: session,
                                        programme: programme, context: context)

        XCTAssertEqual(px.specialSet, .restPause)
        let after = session.sortedLogs.filter { $0.order == px.order && !$0.isWarmup }
        for snapshot in completedSnapshot {
            let preserved = try XCTUnwrap(after.first { $0.id == snapshot.0 })
            XCTAssertTrue(preserved.completed)
            XCTAssertEqual(preserved.actualLoad, snapshot.1, accuracy: 0.001)
            XCTAssertEqual(preserved.actualReps, snapshot.2)
        }

        let restPauseRows = after.filter { $0.specialSet == .restPause }
        XCTAssertEqual(restPauseRows.filter(\.countsForProgression).count, 1,
                       "the final full-load anchor remains a normal Set")
        XCTAssertEqual(restPauseRows.filter { !$0.countsForProgression }.count, 2,
                       "only the two short continuation rows are labelled R-P")
        XCTAssertTrue(restPauseRows.filter { !$0.countsForProgression }.allSatisfy {
            $0.actualReps == max(3, px.repMin / 2) && $0.prescribedReps == $0.actualReps
        })
        XCTAssertEqual(after.filter(\.countsForProgression).count, 3,
                       "conversion must not change the number of full working sets")

        after.last { $0.countsForProgression }?.completed = true
        XCTAssertFalse(WorkoutService.canConvertTechnique(order: px.order, in: session),
                       "the picker locks once the final full set has been performed")
    }

    /// Turn a day's first slot into a zero-load straight-set lift in the given mode, as cold start
    /// leaves a Bulgarian split squat (`.added`, below one increment) or a pull-up (`.bodyweight`).
    private func makeZeroLoadSlot(_ mode: LoadMode, increment: Double, in programme: Programme) throws -> ExercisePrescription {
        let px = try XCTUnwrap(programme.sortedDays.first?.sortedPrescriptions.first)
        px.loadModeRaw = mode.rawValue
        px.metricRaw = SetMetric.reps.rawValue
        px.loadIncrement = increment
        px.currentLoad = 0
        px.blockStartLoad = 0
        px.loadEstimated = false
        px.specialSetRaw = SpecialSet.none.rawValue
        px.sets = 3
        px.baseSets = 3
        return px
    }

    func testZeroLoadAddedSetShowsBWButTakesALoad() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let px = try makeZeroLoadSlot(.added, increment: 2, in: programme)
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.start(session, context: context)
        let logs = session.sortedLogs.filter { $0.order == px.order }
        let rows = logs.filter { !$0.isWarmup }
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy { WorkoutService.showsBodyweightLabel($0) }, "BW at rest, not a raw 0")

        rows[0].actualLoad = 10
        WorkoutService.adoptAddedLoad(in: logs, from: rows[0], prescription: px,
                                      fallbackIncrement: programme.units.smallIncrement)
        WorkoutService.cascadeLoad(in: logs, from: rows[0], increment: px.loadIncrement)

        XCTAssertTrue(rows.allSatisfy { $0.actualLoad == 10 && $0.loadMode == .added })
        XCTAssertFalse(WorkoutService.showsBodyweightLabel(rows[0]), "a loaded row shows the weight field")
        XCTAssertEqual(Format.load(rows[0].actualLoad, units: .kg, mode: rows[0].loadMode), "+10 kg")
        XCTAssertEqual(px.loadIncrement, 2, "an .added slot keeps its own increment")

        rows[0].actualLoad = 0
        XCTAssertTrue(WorkoutService.showsBodyweightLabel(rows[0]), "clearing the load shows BW again")
    }

    func testAddingLoadToBodyweightSetSwitchesToAddedAndPersistsOnComplete() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let revision = programme.templateRevision
        let px = try makeZeroLoadSlot(.bodyweight, increment: 0, in: programme)
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.start(session, context: context)
        let logs = session.sortedLogs.filter { $0.order == px.order }
        let rows = logs.filter { !$0.isWarmup }
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy { $0.loadMode == .bodyweight && WorkoutService.showsBodyweightLabel($0) })

        rows[0].actualLoad = 10
        WorkoutService.adoptAddedLoad(in: logs, from: rows[0], prescription: px,
                                      fallbackIncrement: programme.units.smallIncrement)
        WorkoutService.cascadeLoad(in: logs, from: rows[0], increment: px.loadIncrement)

        XCTAssertEqual(px.loadMode, .added)
        XCTAssertEqual(px.loadIncrement, programme.units.smallIncrement, "a zero increment gets a usable step")
        XCTAssertTrue(rows.allSatisfy { $0.loadMode == .added && $0.actualLoad == 10 },
                      "the mid-session add carries to the later sets")
        XCTAssertEqual(Format.load(rows[2].actualLoad, units: .kg, mode: rows[2].loadMode), "+10 kg")

        for row in rows {
            row.completed = true
            row.actualReps = row.prescribedReps
            row.rir = px.currentRIR
        }
        WorkoutService.complete(session, programme: programme, context: context)

        XCTAssertEqual(px.loadMode, .added, "completion keeps the new mode")
        XCTAssertGreaterThanOrEqual(px.currentLoad, 10, "completion keeps the added load")
        XCTAssertEqual(programme.templateRevision, revision)
        XCTAssertGreaterThan(rows[0].e1RM, 0)

        let next = try XCTUnwrap(WorkoutService.session(for: programme, week: 2, dayIndex: 0, context: context))
        let nextRows = next.sortedLogs.filter { $0.order == px.order && !$0.isWarmup }
        XCTAssertFalse(nextRows.isEmpty)
        XCTAssertTrue(nextRows.allSatisfy { $0.loadMode == .added && $0.prescribedLoad >= 10 },
                      "next week prescribes the added load, not BW")
        XCTAssertFalse(WorkoutService.showsBodyweightLabel(try XCTUnwrap(nextRows.first)))
    }

    func testAMRAPFinisherConversionTagsOnlyLastSetAtBodyweightAndCarriesForward() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        XCTAssertFalse(programme.position(week: 2).isDeload)
        let px = try makeZeroLoadSlot(.added, increment: 2, in: programme)
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.start(session, context: context)
        let before = session.sortedLogs.filter { $0.order == px.order && !$0.isWarmup }
        XCTAssertEqual(before.count, 3)
        XCTAssertTrue(WorkoutService.canConvertTechnique(order: px.order, in: session))

        WorkoutService.convertTechnique(order: px.order, to: .amrapFinisher, in: session,
                                        programme: programme, context: context)

        XCTAssertEqual(px.specialSet, .amrapFinisher)
        let after = session.sortedLogs.filter { $0.order == px.order && !$0.isWarmup }
        XCTAssertEqual(after.map(\.id), before.map(\.id), "AMRAP adds no continuation rows")
        XCTAssertEqual(after.map(\.specialSet), [.none, .none, .amrapFinisher])
        XCTAssertTrue(after.allSatisfy(\.countsForProgression))
        XCTAssertEqual(try XCTUnwrap(after.last).actualLoad, 0, "works on a zero-load set")

        let later = try XCTUnwrap(WorkoutService.session(for: programme, week: 2, dayIndex: 0, context: context))
        let laterRows = later.sortedLogs.filter { $0.order == px.order && !$0.isWarmup }
        XCTAssertEqual(laterRows.last?.specialSet, .amrapFinisher, "future weeks keep the AMRAP last set")
        XCTAssertTrue(laterRows.dropLast().allSatisfy { $0.specialSet == .none })

        // And back to straight sets.
        WorkoutService.convertTechnique(order: px.order, to: .none, in: session,
                                        programme: programme, context: context)
        XCTAssertEqual(px.specialSet, .none)
        XCTAssertTrue(after.allSatisfy { $0.specialSet == .none })
    }

    func testDeletePastSessionRemovesItAndRewindsSchedule() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)

        let s = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.start(s, context: context)
        for log in s.sortedLogs where !log.isWarmup { log.actualReps = log.prescribedReps; log.completed = true }
        WorkoutService.complete(s, programme: programme, context: context)

        // Schedule advanced to day 1.
        XCTAssertEqual(WorkoutService.nextUp(for: programme, context: context).dayIndex, 1)
        let logCount = try context.fetch(FetchDescriptor<SetLog>()).count
        XCTAssertGreaterThan(logCount, 0)

        WorkoutService.delete(s, context: context)

        // Session and its logs are gone, and the sequence rewinds to day 0.
        XCTAssertEqual(try context.fetch(FetchDescriptor<WorkoutSession>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<SetLog>()).count, 0, "cascade removed the set logs")
        XCTAssertEqual(WorkoutService.nextUp(for: programme, context: context).dayIndex, 0)
    }

    func testProgressionFollowsOverriddenLoad() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let px = programme.sortedDays[0].sortedPrescriptions[0]
        px.loadEstimated = false        // exercise the engine path, not first-session calibration
        let prescribed = px.currentLoad
        let overridden = prescribed + 20

        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.start(session, context: context)
        for log in session.sortedLogs where log.order == px.order && !log.isWarmup {
            log.actualLoad = overridden            // lifted heavier than prescribed
            log.actualReps = px.repMin             // hit target (not ceiling) ⇒ add a rep, keep load
            log.rir = 2
            log.completed = true
        }
        WorkoutService.complete(session, programme: programme, context: context)

        XCTAssertEqual(px.currentLoad, overridden, accuracy: 0.001,
                       "progression carries the load actually lifted, not the prescribed estimate")
        XCTAssertGreaterThan(px.currentRepTarget, px.repMin, "hit target reps ⇒ rep target advances")
    }

    func testLoadModelMigrationBackfillsMetadataAndRecoversLoads() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)

        // Train day 0's first lift at an overridden load to create real history.
        let px = programme.sortedDays[0].sortedPrescriptions[0]
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.start(session, context: context)
        for log in session.sortedLogs where log.order == px.order && !log.isWarmup {
            log.actualLoad = 99; log.actualReps = log.prescribedReps; log.completed = true
        }
        WorkoutService.complete(session, programme: programme, context: context)

        // Simulate a pre-rework programme: clear the load-model metadata and the migrated flag.
        programme.loadModelMigrated = false
        for day in programme.sortedDays {
            for p in day.sortedPrescriptions {
                p.loadModeRaw = LoadMode.total.rawValue
                p.unitCount = 1; p.bodyweightFactor = 1; p.unilateral = false
            }
        }
        px.currentLoad = 12345   // garbage to prove recovery
        try context.save()

        WorkoutService.migrateLoadModel(programme, context: context)

        XCTAssertTrue(programme.loadModelMigrated)
        // Metadata matches the catalog for every lift.
        let catalog = ExerciseCatalog.shared
        for day in programme.sortedDays {
            for p in day.sortedPrescriptions {
                guard let def = catalog.exercise(id: p.exerciseID) else { continue }
                XCTAssertEqual(p.unitCount, def.unitCount)
                XCTAssertEqual(p.loadModeRaw, def.loadMode.rawValue)
            }
        }
        // The trained lift's load is recovered from what was actually logged.
        XCTAssertEqual(px.currentLoad, 99, accuracy: 0.001, "migration recovers the real logged load")
    }

    func testImplementCountNormalizationConvertsExistingEZBarLoadsToOneTotalWeight() throws {
        let context = try makeContext()
        let programme = Programme()
        programme.uuid = "ez-bar-normalization"
        context.insert(programme)

        let day = TrainingDay()
        day.programme = programme
        context.insert(day)
        programme.days = [day]

        let prescription = ExercisePrescription()
        prescription.exerciseID = "custom:ez-bar_curl"
        prescription.exerciseName = "EZ-Bar Curl"
        prescription.unitCount = 2
        prescription.currentLoad = 15
        prescription.blockStartLoad = 12.5
        prescription.day = day
        context.insert(prescription)
        day.prescriptions = [prescription]

        let session = WorkoutSession()
        session.programmeID = programme.uuid
        context.insert(session)
        let log = SetLog()
        log.exerciseID = prescription.exerciseID
        log.exerciseName = prescription.exerciseName
        log.unitCount = 2
        log.prescribedLoad = 15
        log.actualLoad = 17.5
        log.session = session
        context.insert(log)
        session.setLogs = [log]
        try context.save()

        WorkoutService.normalizeImplementCounts(programme, context: context)

        XCTAssertEqual(prescription.unitCount, 1)
        XCTAssertEqual(prescription.currentLoad, 30, accuracy: 0.001)
        XCTAssertEqual(prescription.blockStartLoad, 25, accuracy: 0.001)
        XCTAssertEqual(log.unitCount, 1)
        XCTAssertEqual(log.prescribedLoad, 30, accuracy: 0.001)
        XCTAssertEqual(log.actualLoad, 35, accuracy: 0.001)

        // The count mismatch is the migration marker, so a later launch cannot scale twice.
        WorkoutService.normalizeImplementCounts(programme, context: context)
        XCTAssertEqual(prescription.currentLoad, 30, accuracy: 0.001)
        XCTAssertEqual(log.actualLoad, 35, accuracy: 0.001)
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


@MainActor
final class ThemePreferenceTests: XCTestCase {
    func testEveryPaletteUsesTheSameTypographyAndLegibleColours() {
        let preferences = ThemePreferences.shared
        let original = preferences.selection
        let stored = UserDefaults.standard.object(forKey: ThemePreferences.storageKey)
        defer {
            preferences.selection = original
            UserDefaults.standard.set(stored, forKey: ThemePreferences.storageKey)
        }

        let header = Font.custom("Fraunces72pt-SemiBold", size: 32, relativeTo: .title)
        let number = Font.system(size: 30, weight: .light, design: .default).monospacedDigit()
        XCTAssertEqual(Set(AppTheme.allCases.map(\.rawValue)),
                       ["bento", "atelier", "classic", "slate", "spice", "prism"])
        for theme in AppTheme.allCases {
            preferences.selection = theme
            XCTAssertEqual(AppTheme(rawValue: theme.rawValue), theme)
            XCTAssertFalse(theme.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertEqual(Theme.headerFont(size: 32), header, theme.name)
            XCTAssertEqual(Theme.heroNumberFont(size: 30), number, theme.name)

            let palette = theme.palette
            XCTAssertEqual(Theme.colorScheme, theme == .atelier ? .light : .dark)
            XCTAssertEqual(Theme.accent, palette.accent)
            XCTAssertEqual(Theme.card, palette.card)
            XCTAssertEqual(Theme.record, palette.amber)
            XCTAssertNotEqual(palette.canvasTop, palette.background)
            XCTAssertNotEqual(palette.card, palette.background)
            XCTAssertGreaterThan(palette.glowOpacity, palette.glowFade)
            XCTAssertGreaterThan(palette.glowFade, 0)

            for surface in [Theme.background, Theme.card] {
                for colour in [Theme.ink, Theme.secondaryText, Theme.accent, Theme.steel, Theme.record, Theme.sage] {
                    XCTAssertGreaterThanOrEqual(contrast(colour, surface), 4.5,
                                                "\(theme.name) · \(colour) on \(surface)")
                }
            }
        }
    }

    private func contrast(_ first: Color, _ second: Color) -> Double {
        func luminance(_ colour: Color) -> Double {
            let rgb = colour.resolve(in: EnvironmentValues())
            return 0.2126 * Double(rgb.linearRed) + 0.7152 * Double(rgb.linearGreen) + 0.0722 * Double(rgb.linearBlue)
        }
        let a = luminance(first), b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    func testThemeSelectionPersistsAcrossInstances() throws {
        let suite = "ThemePreferenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ThemePreferences(defaults: defaults)
        XCTAssertEqual(preferences.selection, .bento)
        XCTAssertEqual(ThemePreferences.storageKey, "appearance.theme.v3")
        XCTAssertEqual(AppTheme.bento.name, "Bento")
        XCTAssertEqual(AppTheme.bento.colorScheme, .dark)
        for theme in AppTheme.allCases {
            preferences.selection = theme
            XCTAssertEqual(ThemePreferences(defaults: defaults).selection, theme)
        }
    }

    func testOldAndUnknownThemesFallBackToBento() throws {
        let suite = "ThemePreferenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("atelier", forKey: "appearance.theme.v2")
        XCTAssertEqual(ThemePreferences(defaults: defaults).selection, .bento)
        defaults.set("removed-theme", forKey: ThemePreferences.storageKey)
        XCTAssertEqual(ThemePreferences(defaults: defaults).selection, .bento)
        XCTAssertEqual(ThemePreferences(defaults: defaults, fallback: .classic).selection, .classic)
    }
}
