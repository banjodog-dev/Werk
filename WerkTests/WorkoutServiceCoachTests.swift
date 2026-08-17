import XCTest
import SwiftData
@testable import Werk

/// Coverage for the coach's live-session mutations (removeExercise / setSetCount / adjustLoad) and
/// the profile note append. The invariants under test: completed sets are never touched, `order`
/// (the join key to the prescription) is never renumbered, the template is left alone by live edits,
/// and drop clusters stay intact.
@MainActor
final class CoachMutationTests: XCTestCase {

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            TrainingProfile.self, Programme.self, TrainingDay.self,
            ExercisePrescription.self, WorkoutSession.self, SetLog.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        return ModelContext(container)
    }

    /// Adding a set to a TIMED hold must keep it timed. `cloneStraightSet` used to drop `metricRaw`,
    /// which silently turned an added plank row into a reps set — and `SetLog.e1RM` is gated on
    /// `.reps`, so the row then produced a bogus estimated 1RM and could be stamped as a PR.
    /// This is also the path the card's new "Sets" control uses, so it must hold for custom holds.
    func testAddingASetToATimedHoldKeepsItTimed() throws {
        let context = try makeContext()
        let (programme, session) = try startedSession(context)

        // Add a plank as a one-off, exactly as the Add-exercise sheet does.
        let plank = try XCTUnwrap(ExerciseCatalog.shared.named("plank"))
        XCTAssertEqual(plank.metric, .duration)
        WorkoutService.addOneOff(plank, role: .isolation, to: session, programme: programme,
                                 input: input, context: context)

        let order = try XCTUnwrap(session.sortedLogs.first { $0.exerciseID == plank.id }?.order)
        let before = WorkoutService.workingSetCount(forOrder: order, in: session)
        XCTAssertGreaterThan(before, 0)

        let after = WorkoutService.setSetCount(order: order, to: before + 1, in: session,
                                               programme: programme, context: context)
        XCTAssertEqual(after, before + 1)

        let rows = session.sortedLogs.filter { $0.order == order && !$0.isWarmup }
        for row in rows {
            XCTAssertEqual(row.metric, .duration, "an added hold row must stay timed")
            XCTAssertEqual(row.e1RM, 0, "a timed hold must never produce an e1RM")
            XCTAssertEqual(row.primaryMuscle, .abs, "muscle attribution must carry to cloned rows")
        }
    }

    /// The set count must never drop below work already logged.
    func testSetCountFloorIsTheAlreadyLoggedSets() throws {
        let context = try makeContext()
        let (programme, session) = try startedSession(context)
        let order = try XCTUnwrap(firstPlainLoadedOrder(session))

        let working = session.workingSets(forOrder: order).sorted { $0.setIndex < $1.setIndex }
        working[0].completed = true
        working[1].completed = true

        XCTAssertEqual(WorkoutService.minimumSetCount(forOrder: order, in: session), 2)
        let after = WorkoutService.setSetCount(order: order, to: 1, in: session,
                                               programme: programme, context: context)
        XCTAssertGreaterThanOrEqual(after, 2, "completed sets are never discarded")
    }

    // MARK: - Session-summary "keep this?" offers

    /// A session worked exactly as prescribed must produce NO offers — otherwise the summary nags
    /// after every single workout.
    func testUnchangedSessionOffersNothing() throws {
        let context = try makeContext()
        let (programme, session) = try startedSession(context)
        for log in session.sortedLogs where !log.isWarmup { log.completed = true }

        let summary = try XCTUnwrap(WorkoutService.complete(session, programme: programme, context: context))
        XCTAssertTrue(summary.adjustments.isEmpty,
                      "got: \(summary.adjustments.map(\.exerciseName))")
    }

    /// An unfinished slot is "ran out of time", not "re-specify my programme". Offering there would
    /// both nag and contradict the completion dialog's promise that unticked sets aren't logged.
    func testUnfinishedSlotDoesNotOfferASetChange() throws {
        let context = try makeContext()
        let (programme, session) = try startedSession(context)
        let order = try XCTUnwrap(firstPlainLoadedOrder(session))
        // Tick everything except one row of the target slot.
        for log in session.sortedLogs where !log.isWarmup { log.completed = true }
        let rows = session.workingSets(forOrder: order).sorted { $0.setIndex < $1.setIndex }
        rows.last?.completed = false

        let summary = try XCTUnwrap(WorkoutService.complete(session, programme: programme, context: context))
        XCTAssertFalse(summary.adjustments.contains { if case .setCount = $0 { return true } else { return false } })
    }

    /// Accepting must write `baseSets` — the engine reads it and a deload restores from it, so
    /// writing only `sets` would silently revert at the next deload.
    func testAcceptingASetCountWritesBaseSets() throws {
        let context = try makeContext()
        let (programme, session) = try startedSession(context)
        let order = try XCTUnwrap(firstPlainLoadedOrder(session))
        let originalBase = try XCTUnwrap(
            WorkoutService.prescription(forOrder: order, dayIndex: session.dayIndex, in: programme)?.baseSets)

        _ = WorkoutService.setSetCount(order: order, to: originalBase + 1, in: session,
                                       programme: programme, context: context)
        for log in session.sortedLogs where !log.isWarmup { log.completed = true }

        let summary = try XCTUnwrap(WorkoutService.complete(session, programme: programme, context: context))
        let offer = try XCTUnwrap(summary.adjustments.first { if case .setCount = $0 { return true } else { return false } })
        XCTAssertTrue(WorkoutService.apply(offer, programme: programme, context: context))

        let p = try XCTUnwrap(WorkoutService.prescription(forOrder: order, dayIndex: session.dayIndex, in: programme))
        XCTAssertEqual(p.baseSets, originalBase + 1, "baseSets must carry the change, or deload reverts it")
    }

    /// Promoting a one-off must seed from the load actually lifted, not the cold-start guess —
    /// one-offs are skipped by the progression loop, so `currentLoad` is still an estimate.
    func testPromotingAOneOffKeepsTheLoadActuallyLifted() throws {
        let context = try makeContext()
        let (programme, session) = try startedSession(context)
        let def = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "db_curl")
                                ?? ExerciseCatalog.shared.all.first { $0.loadMode == .total && $0.metric == .reps })
        WorkoutService.addOneOff(def, role: .isolation, to: session, programme: programme,
                                 input: input, context: context)
        let order = try XCTUnwrap(session.sortedLogs.first { $0.exerciseID == def.id }?.order)

        for log in session.sortedLogs where !log.isWarmup { log.completed = true }
        let lifted = 42.5
        for row in session.workingSets(forOrder: order) { row.actualLoad = lifted }

        let summary = try XCTUnwrap(WorkoutService.complete(session, programme: programme, context: context))
        let offer = try XCTUnwrap(summary.adjustments.first { if case .promoteOneOff = $0 { return true } else { return false } })
        XCTAssertTrue(WorkoutService.apply(offer, programme: programme, context: context))

        let day = try XCTUnwrap(programme.sortedDays.first { $0.dayIndex == session.dayIndex })
        let promoted = try XCTUnwrap(day.sortedPrescriptions.first { $0.exerciseID == def.id && !$0.oneOff })
        XCTAssertEqual(promoted.currentLoad, lifted, accuracy: 0.001)
        XCTAssertFalse(promoted.loadEstimated, "a demonstrated load is real data, not an estimate")
    }

    /// Applying the same promotion twice must not add a duplicate exercise to the day.
    func testPromotingTwiceDoesNotDuplicate() throws {
        let context = try makeContext()
        let (programme, session) = try startedSession(context)
        let def = try XCTUnwrap(ExerciseCatalog.shared.named("plank"))
        WorkoutService.addOneOff(def, role: .isolation, to: session, programme: programme,
                                 input: input, context: context)
        for log in session.sortedLogs where !log.isWarmup { log.completed = true }

        let summary = try XCTUnwrap(WorkoutService.complete(session, programme: programme, context: context))
        let offer = try XCTUnwrap(summary.adjustments.first { if case .promoteOneOff = $0 { return true } else { return false } })
        XCTAssertTrue(WorkoutService.apply(offer, programme: programme, context: context))
        XCTAssertFalse(WorkoutService.apply(offer, programme: programme, context: context),
                       "second apply must refuse rather than duplicate")

        let day = try XCTUnwrap(programme.sortedDays.first { $0.dayIndex == session.dayIndex })
        XCTAssertEqual(day.sortedPrescriptions.filter { $0.exerciseID == def.id && !$0.oneOff }.count, 1)
    }

    // MARK: - Coach template edits must not cancel a staged deload

    private func adjustSets(_ order: Int, _ sets: Int) -> ProposedAction {
        ProposedAction(kind: .adjust, title: "", detail: "", applyLabel: "", order: order,
                       toExerciseID: nil, newSets: sets, newLoad: nil, newReps: nil,
                       temporary: false, injuryText: nil,
                       scope: .futureWeeks)
    }

    /// `applyProgramme` runs AFTER `complete()`, which has already written next week's count into
    /// `p.sets` — and when the next week is a deload that value is deliberately halved. A coach
    /// "make it 5 sets" must update the template's `baseSets` without inflating the recovery week.
    func testCoachSetChangeDoesNotCancelAStagedDeload() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        // Last accumulation week: completing it stages the deload into `sets`.
        let lastBuild = programme.accumulationWeeks
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: lastBuild,
                                                          dayIndex: 0, context: context))
        WorkoutService.start(session, context: context)
        for log in session.sortedLogs where !log.isWarmup { log.completed = true }
        let order = try XCTUnwrap(firstPlainLoadedOrder(session))
        WorkoutService.complete(session, programme: programme, context: context)

        let p = try XCTUnwrap(WorkoutService.prescription(forOrder: order, dayIndex: 0, in: programme))
        let staged = p.sets
        XCTAssertTrue(Periodization.position(week: lastBuild + 1,
                                             accumulationWeeks: programme.accumulationWeeks).isDeload,
                      "precondition: the next week must be a deload")
        XCTAssertLessThan(staged, p.baseSets, "precondition: complete() staged a reduced deload count")

        _ = CoachActionDispatch.applyProgramme(adjustSets(order, 5), dayIndex: 0, programme: programme,
                                               profile: nil, input: input,
                                               nextIsDeload: true, context: context)

        XCTAssertEqual(p.baseSets, 5, "the template must take the change")
        XCTAssertEqual(p.sets, staged, "the staged deload volume must survive")
    }

    /// The ordinary case still writes through, so the change takes effect next session.
    func testCoachSetChangeAppliesWhenNextWeekIsNotADeload() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.start(session, context: context)
        for log in session.sortedLogs where !log.isWarmup { log.completed = true }
        let order = try XCTUnwrap(firstPlainLoadedOrder(session))
        WorkoutService.complete(session, programme: programme, context: context)

        _ = CoachActionDispatch.applyProgramme(adjustSets(order, 5), dayIndex: 0, programme: programme,
                                               profile: nil, input: input,
                                               nextIsDeload: false, context: context)

        let p = try XCTUnwrap(WorkoutService.prescription(forOrder: order, dayIndex: 0, in: programme))
        XCTAssertEqual(p.sets, 5)
        XCTAssertEqual(p.baseSets, 5)
    }

    private let input = TrainingInput(
        goal: .hypertrophy, experience: .intermediate, daysPerWeek: 4, sessionMinutes: 60,
        units: .kg, bodyweight: 80, equipment: [.barbell, .dumbbell, .machine, .cable, .pullupBar],
        injuries: "", likes: "", dislikes: ""
    )

    private func startedSession(_ context: ModelContext) throws -> (Programme, WorkoutSession) {
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.start(session, context: context)
        return (programme, session)
    }

    /// First slot whose working sets are plain straight sets at a real load — the clean case for
    /// set-count / load edits (no drop cluster or top-set technique to reason about).
    private func firstPlainLoadedOrder(_ session: WorkoutSession) -> Int? {
        let orders = Set(session.sortedLogs.map(\.order)).sorted()
        return orders.first { order in
            let working = session.workingSets(forOrder: order)
            return !working.isEmpty && working.allSatisfy { $0.specialSet == .none && $0.actualLoad > 0 }
        }
    }

    // MARK: removeExercise

    func testRemoveExerciseDropsIncompleteRowsButKeepsPrescriptionAndOtherSlots() throws {
        let context = try makeContext()
        let (programme, session) = try startedSession(context)
        let orders = Set(session.sortedLogs.map(\.order)).sorted()
        let target = try XCTUnwrap(orders.first)
        let other = try XCTUnwrap(orders.dropFirst().first)
        let otherBefore = session.sortedLogs.filter { $0.order == other }.map { $0.setIndex }

        WorkoutService.removeExercise(order: target, from: session, context: context)

        XCTAssertTrue(session.sortedLogs.filter { $0.order == target }.isEmpty,
                      "all (incomplete) rows for the skipped slot are gone")
        // The prescription for that slot survives (future weeks keep it).
        XCTAssertNotNil(WorkoutService.prescription(forOrder: target, dayIndex: session.dayIndex, in: programme))
        // Other slots are byte-for-byte undisturbed — order is never renumbered.
        XCTAssertEqual(session.sortedLogs.filter { $0.order == other }.map { $0.setIndex }, otherBefore)
    }

    func testRemoveExerciseKeepsCompletedRows() throws {
        let context = try makeContext()
        let (_, session) = try startedSession(context)
        let target = try XCTUnwrap(firstPlainLoadedOrder(session))
        let working = session.workingSets(forOrder: target)
        let keep = try XCTUnwrap(working.first)
        keep.actualReps = keep.prescribedReps
        keep.completed = true

        WorkoutService.removeExercise(order: target, from: session, context: context)

        let remaining = session.sortedLogs.filter { $0.order == target }
        XCTAssertEqual(remaining.count, 1, "only the completed set survives")
        XCTAssertTrue(remaining.first?.completed == true)
    }

    // MARK: setSetCount

    func testSetSetCountGrowAppendsPlainWorkingRows() throws {
        let context = try makeContext()
        let (programme, session) = try startedSession(context)
        let target = try XCTUnwrap(firstPlainLoadedOrder(session))
        let before = session.workingSets(forOrder: target).count

        WorkoutService.setSetCount(order: target, to: before + 2, in: session, programme: programme, context: context)

        let after = session.workingSets(forOrder: target)
        XCTAssertEqual(after.count, before + 2)
        XCTAssertTrue(after.allSatisfy { !$0.isWarmup })
        // New rows carry the working load, count for progression, and aren't pre-completed.
        let load = after.first!.actualLoad
        XCTAssertTrue(after.allSatisfy { $0.actualLoad == load && $0.countsForProgression })
        XCTAssertTrue(after.contains { !$0.completed })
        // setIndex stays contiguous within the slot.
        XCTAssertEqual(Set(session.sortedLogs.filter { $0.order == target }.map(\.setIndex)).count,
                       session.sortedLogs.filter { $0.order == target }.count)
    }

    func testSetSetCountShrinkRemovesTrailingIncompleteAndClampsToCompleted() throws {
        let context = try makeContext()
        let (programme, session) = try startedSession(context)
        let target = try XCTUnwrap(firstPlainLoadedOrder(session))
        var working = session.workingSets(forOrder: target)
        // Ensure at least 4 working sets to exercise the clamp.
        if working.count < 4 {
            WorkoutService.setSetCount(order: target, to: 4, in: session, programme: programme, context: context)
            working = session.workingSets(forOrder: target)
        }
        // Complete the first two.
        for row in working.prefix(2) { row.actualReps = row.prescribedReps; row.completed = true }

        WorkoutService.setSetCount(order: target, to: 3, in: session, programme: programme, context: context)
        XCTAssertEqual(session.workingSets(forOrder: target).count, 3)
        XCTAssertEqual(session.workingSets(forOrder: target).filter(\.completed).count, 2,
                       "completed sets are never removed")

        // Ask for 1 — must clamp to the 2 already logged.
        WorkoutService.setSetCount(order: target, to: 1, in: session, programme: programme, context: context)
        XCTAssertGreaterThanOrEqual(session.workingSets(forOrder: target).count, 2)
    }

    // MARK: adjustLoad

    /// A hotel/equipment adaptation is real training, but it is explicitly today-only: applying it
    /// must update all requested fields while completion leaves the normal programme untouched.
    func testTemporaryCoachAdjustmentChangesTodayWithoutLoweringProgramme() throws {
        let context = try makeContext()
        let (programme, session) = try startedSession(context)
        let order = try XCTUnwrap(firstPlainLoadedOrder(session))
        let p = try XCTUnwrap(
            WorkoutService.prescription(forOrder: order, dayIndex: session.dayIndex, in: programme))
        let originalLoad = p.currentLoad
        let originalRepTarget = p.currentRepTarget
        let originalSets = p.baseSets
        let cappedLoad = max(p.loadIncrement, originalLoad - p.loadIncrement * 2)
        let requestedSets = originalSets + 1

        let action = ProposedAction(
            kind: .adjust, title: "", detail: "", applyLabel: "", order: order,
            toExerciseID: nil, newSets: requestedSets, newLoad: cappedLoad, newReps: 15,
            temporary: true, injuryText: nil, scope: .thisSession)
        let receipt = CoachActionDispatch.applyLive(
            action, session: session, programme: programme, profile: nil,
            input: input, context: context)

        XCTAssertTrue(receipt.contains("today only"))
        let rows = session.workingSets(forOrder: order)
        XCTAssertEqual(WorkoutService.workingSetCount(forOrder: order, in: session), requestedSets)
        XCTAssertTrue(rows.allSatisfy(\.excludesProgrammeProgression))
        XCTAssertTrue(rows.filter { $0.countsForProgression }.allSatisfy { $0.prescribedReps == 15 })
        XCTAssertTrue(rows.filter { $0.countsForProgression }.allSatisfy {
            abs($0.actualLoad - Estimators.round(cappedLoad, to: p.loadIncrement)) < 0.001
        })
        XCTAssertTrue(CoachContext.liveState(session, units: programme.units)
            .contains("TEMPORARY EQUIPMENT ADJUSTMENT"))

        for row in session.sortedLogs where !row.isWarmup { row.completed = true }
        let summary = try XCTUnwrap(
            WorkoutService.complete(session, programme: programme, context: context))
        XCTAssertEqual(p.currentLoad, originalLoad, accuracy: 0.001)
        XCTAssertEqual(p.currentRepTarget, originalRepTarget)
        XCTAssertEqual(p.baseSets, originalSets)
        XCTAssertFalse(summary.adjustments.contains {
            if case .setCount = $0 { return true }
            return false
        })
    }

    /// Claude may emit one tool call per affected dumbbell movement. The chat must show every card;
    /// the old first-only fold silently threw the rest away and could reduce an invalid set to “Okay.”
    func testCoachRetainsEveryValidBulkAdjustmentAndNeverFallsBackToOkay() throws {
        let context = try makeContext()
        let (programme, session) = try startedSession(context)
        let orders = Array(Set(session.sortedLogs.filter { !$0.isWarmup }.map(\.order)).sorted().prefix(2))
        XCTAssertEqual(orders.count, 2)
        let coach = WorkoutCoach(programme: programme, profile: nil, session: session, input: input) { _ in "" }
        let calls = try orders.enumerated().map { index, order in
            let data = try JSONSerialization.data(withJSONObject: [
                "order": order,
                "exerciseName": "slot \(order)",
                "sets": 3,
                "load": 22,
                "reps": 12 + index,
                "temporary": true,
                "reason": "hotel dumbbell limit"
            ])
            return ToolCall(id: "tool-\(index)", name: "adjust_exercise", inputJSON: data)
        }

        coach.receive(text: "", calls: calls)
        XCTAssertEqual(coach.messages.last?.actions.count, 2)
        XCTAssertTrue(coach.messages.last?.text.contains("2 adjustments") == true)

        let invalid = ToolCall(
            id: "invalid", name: "adjust_exercise",
            inputJSON: Data(#"{"order":999,"exerciseName":"none","sets":3,"reason":"test"}"#.utf8))
        coach.receive(text: "", calls: [invalid])
        XCTAssertNotEqual(coach.messages.last?.text, "Okay.")
        XCTAssertTrue(coach.messages.last?.actions.isEmpty == true)
    }

    func testAdjustLoadFillsIncompleteWorkingSetsOnlyAndLeavesTemplateAlone() throws {
        let context = try makeContext()
        let (programme, session) = try startedSession(context)
        let target = try XCTUnwrap(firstPlainLoadedOrder(session))
        let p = try XCTUnwrap(WorkoutService.prescription(forOrder: target, dayIndex: session.dayIndex, in: programme))
        let templateLoad = p.currentLoad
        let working = session.workingSets(forOrder: target)
        let done = try XCTUnwrap(working.first)
        let originalLoad = done.actualLoad
        done.actualReps = done.prescribedReps
        done.completed = true

        let newLoad = originalLoad + 5
        WorkoutService.adjustLoad(order: target, to: newLoad, in: session, programme: programme, context: context)

        XCTAssertEqual(done.actualLoad, originalLoad, "completed set is untouched")
        let rounded = Estimators.round(newLoad, to: p.loadIncrement)
        for row in session.workingSets(forOrder: target) where !row.completed {
            XCTAssertEqual(row.actualLoad, rounded, accuracy: 0.001)
        }
        XCTAssertEqual(p.currentLoad, templateLoad, "the template is not touched by a live load edit")
    }

    // MARK: noteInjury

    func testNoteInjuryAppendsWithoutOverwriting() throws {
        let context = try makeContext()
        let profile = TrainingProfile()
        profile.injuries = "left knee"
        context.insert(profile)

        WorkoutService.noteInjury("right elbow tendinitis", profile: profile, context: context)
        XCTAssertTrue(profile.injuries.contains("left knee"))
        XCTAssertTrue(profile.injuries.contains("right elbow tendinitis"))

        // Dedup: adding the same note again is a no-op.
        let before = profile.injuries
        WorkoutService.noteInjury("right elbow tendinitis", profile: profile, context: context)
        XCTAssertEqual(profile.injuries, before)
    }

    func testNoteInjuryOnEmptyProfileHasNoLeadingSeparator() throws {
        let context = try makeContext()
        let profile = TrainingProfile()
        context.insert(profile)
        WorkoutService.noteInjury("left elbow", profile: profile, context: context)
        XCTAssertEqual(profile.injuries, "left elbow")
    }

    // MARK: top-set / backoff scheme (the strength-primary case the reviewer flagged)

    private func startedStrengthSession(_ context: ModelContext) throws -> (Programme, WorkoutSession) {
        let strength = TrainingInput(
            goal: .strength, experience: .intermediate, daysPerWeek: 4, sessionMinutes: 60,
            units: .kg, bodyweight: 80, equipment: [.barbell, .dumbbell, .machine, .cable, .pullupBar],
            injuries: "", likes: "", dislikes: "")
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: strength), into: context)
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context))
        WorkoutService.start(session, context: context)
        return (programme, session)
    }

    private func firstTopSetOrder(_ session: WorkoutSession) -> Int? {
        Set(session.sortedLogs.map(\.order)).sorted().first { order in
            session.workingSets(forOrder: order).contains { $0.specialSet == .topSetBackoff }
        }
    }

    func testSetSetCountGrowsTopSetBackoffSchemeAndKeepsTheTopSet() throws {
        let context = try makeContext()
        let (programme, session) = try startedStrengthSession(context)
        let target = try XCTUnwrap(firstTopSetOrder(session), "strength programme should have a top-set primary")
        let before = session.workingSets(forOrder: target).count

        let result = WorkoutService.setSetCount(order: target, to: before + 1, in: session, programme: programme, context: context)

        XCTAssertEqual(result, before + 1, "a top-set/backoff slot grows by adding a backoff set")
        XCTAssertEqual(session.workingSets(forOrder: target).count, before + 1)
        XCTAssertEqual(session.workingSets(forOrder: target).filter { $0.specialSet == .topSetBackoff }.count, 1,
                       "the single top set is preserved")
    }

    func testAdjustLoadKeepsBackoffLighterThanTopSet() throws {
        let context = try makeContext()
        let (programme, session) = try startedStrengthSession(context)
        let target = try XCTUnwrap(firstTopSetOrder(session))

        WorkoutService.adjustLoad(order: target, to: 120, in: session, programme: programme, context: context)

        let working = session.workingSets(forOrder: target)
        let top = try XCTUnwrap(working.first { $0.specialSet == .topSetBackoff })
        let backoffs = working.filter { $0.specialSet == .backoff }
        XCTAssertFalse(backoffs.isEmpty)
        for b in backoffs {
            XCTAssertLessThan(b.actualLoad, top.actualLoad, "backoff sets stay lighter than the top set")
        }
    }
}
