import XCTest
import SwiftData
import UserNotifications
@testable import Werk

@MainActor
final class RebuildTests: XCTestCase {
    private let input = TrainingInput(goal: .hypertrophy, experience: .intermediate, daysPerWeek: 3,
        sessionMinutes: 55, units: .kg, bodyweight: 80, equipment: [.machine, .cable],
        injuries: "", likes: "", dislikes: "")

    private func context() throws -> ModelContext {
        let schema = Schema([TrainingProfile.self, Programme.self, TrainingDay.self,
                             ExercisePrescription.self, WorkoutSession.self, SetLog.self])
        return ModelContext(try ModelContainer(for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
    }

    private func feedback() -> RebuildRecovery {
        var r = RebuildRecovery()
        r.readiness = RebuildReadiness(); r.post = RebuildPostSession(); r.nextDay = RebuildNextDay()
        return r
    }

    private func result(pain: Int? = 0, rir: Double? = 4, completed: Bool = true, sharp: Bool = false) -> RebuildSetResult {
        .init(load: 100, reps: 12, rir: rir, targetRIR: 4, pain: pain, sharpPain: sharp, completed: completed)
    }

    private func advance(_ results: [RebuildSetResult], recovery: RebuildRecovery? = nil,
                         increment: Double = 2.5, week: Int = 3) -> PrescriptionUpdate {
        RebuildEngine.advance(load: 100, repTarget: 10, repMin: 8, repMax: 12, increment: increment,
            mode: .total, completedWeek: week, results: results, recovery: recovery ?? feedback())
    }

    func testRecoveryReminderUsesNextCalendarMorningAcrossClockChanges() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let session = WorkoutSession()
        session.programmeID = "rebuild"; session.isRebuild = true; session.isComplete = true
        for (month, day, hoursUntilMorning) in [(3, 27, 8.5), (10, 30, 10.5)] {
            let completed = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: 23, minute: 30)))
            var recovery = session.recovery; recovery.completedAt = completed; session.recovery = recovery
            let reminder = try XCTUnwrap(RebuildReminder(session: session, activeProgrammeIDs: ["rebuild"]))
            let due = try XCTUnwrap(reminder.deliveryDate(calendar: calendar))
            XCTAssertEqual(calendar.component(.day, from: due), day + 1)
            XCTAssertEqual(calendar.component(.hour, from: due), 9)
            XCTAssertEqual(due.timeIntervalSince(completed), hoursUntilMorning * 3600, accuracy: 1)
            XCTAssertFalse(reminder.isDue(now: completed, calendar: calendar))
            XCTAssertTrue(reminder.isDue(now: completed.addingTimeInterval(3600), calendar: calendar), "The survey opens the next calendar day, not 24 hours later")
        }
    }

    func testRecoveryReminderOnlyIncludesUnansweredCompletedActiveStrength() throws {
        let s = WorkoutSession()
        s.programmeID = "rebuild"; s.isRebuild = true; s.isComplete = true
        var recovery = s.recovery; recovery.completedAt = Date(); s.recovery = recovery
        XCTAssertNotNil(RebuildReminder(session: s, activeProgrammeIDs: ["rebuild"]))
        XCTAssertNil(RebuildReminder(session: s, activeProgrammeIDs: []), "Archived programmes do not send reminders")
        s.isComplete = false
        XCTAssertNil(RebuildReminder(session: s, activeProgrammeIDs: ["rebuild"]))
        s.isComplete = true; s.isSkipped = true
        XCTAssertNil(RebuildReminder(session: s, activeProgrammeIDs: ["rebuild"]))
        s.isSkipped = false; s.isTravel = true
        XCTAssertNil(RebuildReminder(session: s, activeProgrammeIDs: ["rebuild"]))
        s.isTravel = false; s.recoveryActivity = "Swimming"
        XCTAssertNil(RebuildReminder(session: s, activeProgrammeIDs: ["rebuild"]))
        s.recoveryActivity = ""; s.isRebuild = false
        XCTAssertNil(RebuildReminder(session: s, activeProgrammeIDs: ["rebuild"]))
        s.isRebuild = true; recovery.nextDay = RebuildNextDay(); s.recovery = recovery
        XCTAssertNil(RebuildReminder(session: s, activeProgrammeIDs: ["rebuild"]))
    }

    func testRecoveryReminderClearsOnCheckInAndKeepsStableIdentityThroughBackup() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let s = try completedSession(c, p, week: 3)
        let original = try XCTUnwrap(RebuildReminder(session: s, activeProgrammeIDs: [p.uuid]))
        let restored = try context()
        try BackupService.restore(from: try XCTUnwrap(BackupService.export(context: c)), context: restored)
        let copy = try XCTUnwrap(restored.fetch(FetchDescriptor<WorkoutSession>()).first)
        XCTAssertEqual(RebuildReminder(session: copy, activeProgrammeIDs: [p.uuid]), original)
        RebuildService.saveNextDay(RebuildNextDay(), session: s, programme: p, context: c,
                                  now: original.completedAt.addingTimeInterval(86400))
        XCTAssertNil(RebuildReminder(session: s, activeProgrammeIDs: [p.uuid]))
        let changes = RebuildReminders.changes(reminders: [], enabled: true,
            pending: [original.id, NotificationManager.restID], delivered: [original.id, NotificationManager.restID])
        XCTAssertEqual(changes.removePending, [original.id])
        XCTAssertEqual(changes.removeDelivered, [original.id])
        XCTAssertTrue(changes.schedule.isEmpty)
    }

    func testRecoveryReminderDoesNotRepeatOrSendOldBacklogAndRespectsOffSwitch() throws {
        let s = WorkoutSession()
        s.programmeID = "rebuild"; s.isRebuild = true; s.isComplete = true
        var recovery = s.recovery; recovery.completedAt = Date(); s.recovery = recovery
        let reminder = try XCTUnwrap(RebuildReminder(session: s, activeProgrammeIDs: ["rebuild"]))
        let tomorrow = try XCTUnwrap(reminder.deliveryDate())
        let stale = RebuildReminder.prefix + "deleted-workout"
        let pending = [reminder.id, stale, NotificationManager.restID]
        let delivered = [reminder.id, stale, NotificationManager.restID]
        let before = RebuildReminders.changes(reminders: [reminder], enabled: true,
            pending: pending, delivered: delivered, now: recovery.completedAt!)
        XCTAssertEqual(before.schedule, [reminder])
        XCTAssertEqual(before.removePending, [stale])
        XCTAssertEqual(before.removeDelivered, [stale])
        let after = RebuildReminders.changes(reminders: [reminder], enabled: true,
            pending: pending, delivered: delivered, now: tomorrow.addingTimeInterval(1))
        XCTAssertTrue(after.schedule.isEmpty, "Reopening the app after delivery must not send another alert")
        XCTAssertEqual(after.removePending, [reminder.id, stale])
        XCTAssertEqual(after.removeDelivered, [stale], "Keep an unanswered delivered reminder available to tap")
        let off = RebuildReminders.changes(reminders: [reminder], enabled: false,
            pending: pending, delivered: delivered, now: recovery.completedAt!)
        XCTAssertTrue(off.schedule.isEmpty)
        XCTAssertEqual(off.removePending, [reminder.id, stale])
        XCTAssertEqual(off.removeDelivered, [reminder.id, stale])
    }

    func testRecoveryNotificationContainsSingleCalendarTriggerAndSpecificWorkoutRoute() throws {
        let s = WorkoutSession()
        s.programmeID = "rebuild"; s.isRebuild = true; s.isComplete = true; s.dayName = "Strength B"
        var recovery = s.recovery; recovery.completedAt = Date(); s.recovery = recovery
        let reminder = try XCTUnwrap(RebuildReminder(session: s, activeProgrammeIDs: ["rebuild"]))
        let request = try XCTUnwrap(reminder.request())
        let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
        XCTAssertFalse(trigger.repeats)
        XCTAssertEqual(trigger.dateComponents.hour, 9)
        XCTAssertEqual(trigger.dateComponents.minute, 0)
        XCTAssertEqual(request.identifier, reminder.id)
        XCTAssertTrue(request.content.body.contains("Strength B"))
        XCTAssertEqual(request.content.interruptionLevel, .active)
        XCTAssertEqual(RebuildReminder.routeID(userInfo: request.content.userInfo), reminder.id)
        XCTAssertNil(RebuildReminder.routeID(userInfo: [:]))
        XCTAssertNil(RebuildReminder.routeID(userInfo: [RebuildReminder.payloadKey: NotificationManager.restID]))
    }

    func testSafetyWinsEvenWithCeilingRepsAndImprovedRIR() {
        XCTAssertEqual(advance([result(pain: 3), result()]).action, .reduce)
        XCTAssertEqual(advance([result(pain: 4), result()]).action, .hold)
        XCTAssertEqual(advance([result(sharp: true), result()]).action, .hold)
        XCTAssertEqual(advance([result(pain: 4, completed: false), result()]).action, .hold)
        var r = feedback(); r.nextDay?.symptomsWorsened = true
        XCTAssertEqual(advance([result(), result()], recovery: r).newLoad, 95)
        r = feedback(); r.post?.energy = 1
        XCTAssertEqual(advance([result(), result()], recovery: r).action, .reduce)
    }

    func testMissingFeedbackPartialSetsAndLowRIRNeverEarnLoad() {
        var r = feedback(); r.nextDay = nil
        XCTAssertEqual(advance([result(), result()], recovery: r).action, .hold)
        r = feedback(); r.post = nil
        XCTAssertEqual(advance([result(), result()], recovery: r).action, .hold)
        XCTAssertEqual(advance([result(pain: nil), result()]).action, .hold)
        XCTAssertEqual(advance([result(rir: nil), result()]).action, .hold)
        XCTAssertEqual(advance([result(rir: 3), result()]).action, .hold)
        XCTAssertEqual(advance([result(completed: false), result()]).action, .hold)
    }

    func testLoadIncreaseBoundedAndNoAutomaticVolumeGrowth() {
        let accepted = advance([result(), result()])
        XCTAssertEqual(accepted.action, .addLoad)
        XCTAssertEqual(accepted.newLoad, 105)
        XCTAssertEqual(accepted.newRepTarget, 8)
        XCTAssertEqual(accepted.newSets, 2)
        XCTAssertEqual(advance([result()], increment: 10).action, .hold)
        for week in [1, 2, 7, 8] {
            XCTAssertEqual(advance([result()], week: week).action, .hold)
        }
    }

    func testGeneralPainReadinessThresholds() throws {
        var r = RebuildReadiness()
        XCTAssertEqual(r.level, .green)
        r.pain = 3
        XCTAssertEqual(r.level, .amber)
        XCTAssertTrue(RebuildService.needsLighterSession(readiness: r))
        r.pain = 4
        XCTAssertEqual(r.level, .red)
        r = RebuildReadiness(); r.significantWeakness = true
        XCTAssertEqual(r.level, .red)
        r = RebuildReadiness(); r.systemicExhaustion = true
        XCTAssertEqual(r.level, .red)
        r = RebuildReadiness(); r.sleep = 1
        XCTAssertEqual(r.level, .amber)
    }

    func testLegacyPainAnswersDecodeAndSurviveEditsAndBackup() throws {
        let legacy = #"{"readiness":{"sleep":4,"energy":3,"soreness":1,"elbowPain":2,"palmPain":4,"significantWeakness":false,"systemicExhaustion":false},"stoppedOrders":[],"adjustmentNotes":[]}"#
        var recovery = try JSONDecoder().decode(RebuildRecovery.self, from: Data(legacy.utf8))
        XCTAssertEqual(recovery.readiness?.pain, 4)
        XCTAssertEqual(recovery.readiness?.level, .red)
        XCTAssertEqual(recovery.readiness?.sleep, 4)
        recovery.readiness?.pain = 1
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let s = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 1, context: c)
        s.recovery = recovery
        let data = try XCTUnwrap(BackupService.export(context: c))
        let restored = try context()
        try BackupService.restore(from: data, context: restored)
        let copy = try XCTUnwrap(restored.fetch(FetchDescriptor<WorkoutSession>()).first)
        XCTAssertEqual(copy.recovery, recovery)
        XCTAssertEqual(copy.recovery.readiness?.level, .green, "An edited general score takes precedence over the legacy answers")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(copy.recoveryJSON.utf8)) as? [String: Any])
        let answers = try XCTUnwrap(json["readiness"] as? [String: Any])
        XCTAssertEqual(answers["elbowPain"] as? Int, 2)
        XCTAssertEqual(answers["palmPain"] as? Int, 4)

        let empty = try JSONDecoder().decode(RebuildReadiness.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, RebuildReadiness())
        let newAnswers = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(empty)) as? [String: Any])
        XCTAssertNil(newAnswers["elbowPain"])
        XCTAssertNil(newAnswers["palmPain"])
    }

    func testLegacyGuidanceRefreshPreservesCustomNotes() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        p.notes = "Aim for 45–55 minutes. Bike, elliptical or brisk walking on cardio days. No grinders, failure, drop sets, supersets or extra sets because you feel good. Choose comfortable grips; leave out shoulder presses if they aggravate your elbow or palms."
        let shoulder = try XCTUnwrap(p.sortedDays.flatMap(\.sortedPrescriptions).first { $0.exerciseID == "machine_shoulder_press" })
        shoulder.setupNotes = "Neutral grip. Leave out if it bothers your palms or elbow."
        let custom = p.sortedDays[0].sortedPrescriptions[0]
        custom.setupNotes = "Seat 3; watch my left knee"
        RebuildService.refreshLegacyGuidance(context: c)
        XCTAssertEqual(p.notes, RebuildService.programmeNotes)
        XCTAssertEqual(shoulder.setupNotes, RebuildService.shoulderPressNotes)
        XCTAssertEqual(custom.setupNotes, "Seat 3; watch my left knee")
        p.notes = "My own recovery plan"
        shoulder.setupNotes = "Use the parallel handles"
        RebuildService.refreshLegacyGuidance(context: c)
        XCTAssertEqual(p.notes, "My own recovery plan")
        XCTAssertEqual(shoulder.setupNotes, "Use the parallel handles")
    }

    func testLifetimeRecordsSpanProgrammesAndUnitsButKeepVariantsSeparate() async throws {
        let c = try context()
        let previous = WorkoutService.insert(ProgrammeFactory.make(input: input), into: c)
        previous.unitsRaw = Units.lb.rawValue
        let old = WorkoutSession(); old.programmeID = previous.uuid; old.isComplete = true
        old.date = Date().addingTimeInterval(-86400)
        c.insert(old)
        let row = SetLog(); row.exerciseID = "lat_pulldown"; row.actualLoad = 180
        row.actualReps = 10; row.completed = true; row.session = old
        c.insert(row); old.setLogs = [row]
        let rebuild = RebuildService.create(input: input, context: c)
        try c.save()

        let live = WorkoutService.exerciseHistories(for: rebuild, context: c)
        let reader = ExerciseHistoryReader(modelContainer: c.container)
        let background = await reader.read(programmeID: rebuild.uuid)
        let expectedLoad = UnitConvert(stored: .lb, display: .kg).toDisplay(180)
        for history in [live, background] {
            let baseline = try XCTUnwrap(history["lat_pulldown"])
            XCTAssertEqual(try XCTUnwrap(baseline.bestLoad), expectedLoad, accuracy: 0.001)
            let low = SetLog(); low.exerciseID = "lat_pulldown"; low.actualLoad = 42.5
            low.actualReps = 12; low.rir = 5; low.completed = true
            XCTAssertFalse(WorkoutService.isPersonalRecord(low, among: [low],
                bestHistoricalE1RM: baseline.bestE1RM, historicalRecordSets: baseline.recordSets))
            XCTAssertNil(history["neutral_lat_pulldown"], "Different exercise variants keep their own baselines")
        }
    }

    func testRebuildSuppressesRecordsAndRepairButKeepsFutureHistory() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let first = try completedSession(c, p, week: 1)
        first.date = Date().addingTimeInterval(-86400)
        let next = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 2, context: c)
        RebuildService.prepare(next, readiness: RebuildReadiness(), programme: p, context: c)
        WorkoutService.start(next, context: c)
        let row = try XCTUnwrap(next.workingSets(forOrder: 0).first)
        row.actualLoad = 120; row.actualReps = 12; row.completed = true
        row.isPR = true; row.isLoadMilestone = true
        let baseline = try XCTUnwrap(WorkoutService.exerciseHistories(for: p, context: c)[row.exerciseID])
        XCTAssertGreaterThan(row.recordE1RM, baseline.bestE1RM)
        XCTAssertEqual(WorkoutService.recordStatus(row, among: [row], bestHistoricalE1RM: baseline.bestE1RM,
            bestHistoricalLoad: baseline.bestLoad, historicalRecordSets: baseline.recordSets), .none)
        let recap = try XCTUnwrap(WorkoutService.complete(next, programme: p, context: c))
        XCTAssertEqual(recap.prCount, 0)
        XCTAssertEqual(recap.loadMilestoneCount, 0)
        XCTAssertFalse(row.isPR)
        XCTAssertFalse(row.isLoadMilestone)

        row.isPR = true; row.isLoadMilestone = true // badges from the previous app version
        WorkoutService.repairStoredPersonalRecords(context: c)
        XCTAssertFalse(row.isPR)
        XCTAssertFalse(row.isLoadMilestone)
        let history = WorkoutService.exerciseFullHistory(exerciseID: row.exerciseID, targetUnit: .kg, context: c)
        XCTAssertEqual(history.sessions.count, 2)
        XCTAssertEqual(history.bestLoad, 120)
        XCTAssertTrue(history.sessions.allSatisfy { !$0.holdsPR && !$0.holdsLoadMilestone })

        let standard = WorkoutService.insert(ProgrammeFactory.make(input: input), into: c)
        let futureHistory = try XCTUnwrap(WorkoutService.exerciseHistories(for: standard, context: c)[row.exerciseID])
        XCTAssertEqual(futureHistory.bestLoad, 120)
        let future = SetLog(); future.exerciseID = row.exerciseID
        future.actualLoad = 125; future.actualReps = 12; future.completed = true
        XCTAssertTrue(WorkoutService.isPersonalRecord(future, among: [future],
            bestHistoricalE1RM: futureHistory.bestE1RM, historicalRecordSets: futureHistory.recordSets))

        row.isPR = true; row.isLoadMilestone = true
        let backup = try XCTUnwrap(BackupService.export(context: c))
        let restored = try context(); try BackupService.restore(from: backup, context: restored)
        let restoredRebuild = try restored.fetch(FetchDescriptor<WorkoutSession>()).filter(\.isRebuild)
        XCTAssertEqual(restoredRebuild.count, 2)
        XCTAssertTrue(restoredRebuild.flatMap(\.sortedLogs).allSatisfy { !$0.isPR && !$0.isLoadMilestone })
    }

    func testBlueprintAndEightWeekRowsDoNotUseNormalPeriodization() throws {
        let c = try context()
        let previous = WorkoutService.insert(ProgrammeFactory.make(input: input), into: c)
        let p = RebuildService.create(input: input, context: c)
        XCTAssertFalse(previous.isActive)
        XCTAssertEqual(try c.fetchCount(FetchDescriptor<Programme>()), 2)
        XCTAssertTrue(p.isRebuild)
        XCTAssertEqual(p.sortedDays.count, 3)
        XCTAssertEqual(p.sortedDays.map { $0.sortedPrescriptions.count }, [7, 7, 7])
        XCTAssertTrue(p.sortedDays.flatMap(\.sortedPrescriptions).allSatisfy { ExerciseCatalog.shared.exercise(id: $0.exerciseID) != nil })
        let openingCounts = [[2, 2, 2, 1, 1, 1, 1], [2, 2, 2, 2, 1, 1, 1], [2, 2, 1, 1, 2, 1, 1]]
        XCTAssertEqual(RebuildService.blueprint(input: input).days.map { $0.exercises.map(\.sets) }, openingCounts)
        XCTAssertEqual(p.sortedDays.map { $0.sortedPrescriptions.map(\.sets) }, openingCounts)
        let efforts: [ClosedRange<Double>] = [4...5, 4...4, 3...3, 3...3, 2...3, 2...3, 2...3, 2...3]
        for week in 1...8 {
            for (index, day) in p.sortedDays.enumerated() {
                let s = WorkoutService.build(day: day, programme: p, week: week, context: c)
                let expected = week == 1 ? openingCounts[index] : Array(repeating: 2, count: 7)
                XCTAssertEqual(day.sortedPrescriptions.map { s.workingSets(forOrder: $0.order).count }, expected)
                let range = efforts[week - 1]
                XCTAssertTrue(s.sortedLogs.filter { !$0.isWarmup }.allSatisfy {
                    $0.rir == range.upperBound && $0.prescribedRIR == range.lowerBound
                        && $0.prescribedRIRUpperBound == range.upperBound && $0.specialSet == .none
                })
                XCTAssertEqual(s.workingSets(forOrder: 0).first?.actualLoad, day.sortedPrescriptions[0].currentLoad)
                XCTAssertEqual(s.recovery.planVersion, RebuildService.planVersion)
                // Week eight holds the same dose, including the requested warm-ups.
                XCTAssertEqual(s.sortedLogs.filter(\.isWarmup).count, input.includeWarmups ? openingCounts[index].filter { $0 == 2 }.count * 2 : 0)
            }
        }
    }

    func testReadinessAppliesOnceAndRedOrStaleCheckInCannotStart() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let s = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 4, context: c)
        WorkoutService.start(s, context: c)
        XCTAssertNil(s.startedAt)
        var r = RebuildReadiness(); r.pain = 3
        for _ in 0..<2 { RebuildService.prepare(s, readiness: r, programme: p, context: c) }
        XCTAssertEqual(s.workingSets(forOrder: 0).count, 1) // general pain lightens all exercises
        XCTAssertEqual(s.workingSets(forOrder: 2).count, 1) // row affected
        XCTAssertEqual(s.workingSets(forOrder: 2).first?.rir, 4)
        XCTAssertEqual(p.sortedDays[0].sortedPrescriptions[2].baseSets, 2)
        XCTAssertEqual(WorkoutService.setSetCount(order: 2, to: 9, in: s, programme: p, context: c), 1)
        WorkoutService.convertTechnique(order: 2, to: .dropSet, in: s, programme: p, context: c)
        XCTAssertTrue(s.workingSets(forOrder: 2).allSatisfy { $0.specialSet == .none })
        r.pain = 4
        RebuildService.prepare(s, readiness: r, programme: p, context: c)
        WorkoutService.start(s, context: c)
        XCTAssertNil(s.startedAt)
        RebuildService.prepare(s, readiness: RebuildReadiness(), programme: p, context: c, now: Date().addingTimeInterval(-86400))
        XCTAssertFalse(RebuildService.canStart(s))
        RebuildService.prepare(s, readiness: RebuildReadiness(), programme: p, context: c)
        WorkoutService.start(s, context: c)
        XCTAssertNotNil(s.startedAt)
    }

    private func completedSession(_ c: ModelContext, _ p: Programme, week: Int = 3) throws -> WorkoutSession {
        let day = p.sortedDays[0]
        for prescription in day.sortedPrescriptions { prescription.currentLoad = 100; prescription.currentRepTarget = prescription.repMax }
        let s = WorkoutService.build(day: day, programme: p, week: week, context: c)
        RebuildService.prepare(s, readiness: RebuildReadiness(), programme: p, context: c)
        WorkoutService.start(s, context: c)
        for row in s.sortedLogs where !row.isWarmup {
            row.actualLoad = 100; row.completed = true; row.rir = row.prescribedRIR
            row.recoveryRIRConfirmed = true; row.painScore = 0
        }
        var r = s.recovery; r.post = RebuildPostSession(); s.recovery = r
        XCTAssertNotNil(WorkoutService.complete(s, programme: p, context: c))
        return s
    }

    func testDeferredProgressionUpdatesCachedNextSessionOnceAndProtectsStartedWork() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let s = try completedSession(c, p)
        let prescription = p.sortedDays[0].sortedPrescriptions[0]
        XCTAssertEqual(prescription.currentLoad, 100)
        let next = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 4, context: c)
        RebuildService.saveNextDay(RebuildNextDay(), session: s, programme: p, context: c) // same day is too soon
        XCTAssertNil(s.recovery.nextDay)
        let tomorrow = Date().addingTimeInterval(86400)
        for _ in 0..<2 { RebuildService.saveNextDay(RebuildNextDay(), session: s, programme: p, context: c, now: tomorrow) }
        XCTAssertEqual(prescription.currentLoad, 105)
        XCTAssertEqual(next.workingSets(forOrder: 0).first?.actualLoad, 105)
        RebuildService.prepare(next, readiness: RebuildReadiness(), programme: p, context: c)
        WorkoutService.start(next, context: c)
        var poor = RebuildNextDay(); poor.symptomsWorsened = true
        let preview = RebuildService.progressionPreview(session: s, programme: p, feedback: .nextDay(poor), context: c, now: tomorrow)
        XCTAssertTrue(preview.canSave)
        XCTAssertNotNil(preview.explanation)
        XCTAssertTrue(preview.targets.isEmpty, "Older feedback must not advertise changes that saving cannot apply")
        RebuildService.saveNextDay(poor, session: s, programme: p, context: c, now: tomorrow)
        XCTAssertEqual(prescription.currentLoad, 105, "Older feedback cannot rewrite a started exposure")
        XCTAssertEqual(next.workingSets(forOrder: 0).first?.actualLoad, 105)
    }

    func testFeedbackBeforeBaselineResetOnlyUpdatesHistory() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let s = try completedSession(c, p)
        let now = Date().addingTimeInterval(60)
        try BaselineService.apply(BaselineService.preview(programme: p, context: c, now: now), programme: p, context: c, now: now)
        let loads = p.sortedDays[0].sortedPrescriptions.map(\.currentLoad)
        let tomorrow = now.addingTimeInterval(86400)
        let preview = RebuildService.progressionPreview(session: s, programme: p, feedback: .nextDay(RebuildNextDay()), context: c, now: tomorrow)
        XCTAssertTrue(preview.canSave)
        XCTAssertTrue(preview.targets.isEmpty)
        XCTAssertNotNil(preview.explanation)
        RebuildService.saveNextDay(RebuildNextDay(), session: s, programme: p, context: c, now: tomorrow)
        XCTAssertNotNil(s.recovery.nextDay)
        XCTAssertEqual(p.sortedDays[0].sortedPrescriptions.map(\.currentLoad), loads)
    }

    func testNextDayPreviewIsReadOnlyAndMatchesEverySavedTarget() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let s = try completedSession(c, p)
        for row in s.workingSets(forOrder: 1) { row.actualReps = 10; row.prescribedReps = 10 }
        s.workingSets(forOrder: 2).first?.painScore = 3
        s.workingSets(forOrder: 3).first?.recoveryRIRConfirmed = false
        s.workingSets(forOrder: 4).first?.sharpPain = true
        let savedRecovery = s.recovery
        let prescriptions = p.sortedDays[0].sortedPrescriptions
        let loads = prescriptions.map(\.currentLoad)
        let tomorrow = Date().addingTimeInterval(86400)
        let preview = RebuildService.progressionPreview(session: s, programme: p,
            feedback: .nextDay(RebuildNextDay()), context: c, now: tomorrow)
        XCTAssertEqual(s.recovery, savedRecovery)
        XCTAssertEqual(prescriptions.map(\.currentLoad), loads)
        XCTAssertEqual(preview.targets[0].decision?.action, .addLoad)
        XCTAssertEqual(preview.targets[0].decision?.newLoad, 105)
        XCTAssertEqual(preview.targets[1].decision?.action, .addReps)
        XCTAssertEqual(preview.targets[1].decision?.newRepTarget, 11)
        XCTAssertEqual(preview.targets[2].decision?.action, .reduce)
        XCTAssertEqual(preview.targets[3].decision?.action, .hold)
        XCTAssertTrue(preview.targets[3].reason.contains("Confirm actual reps in reserve"))
        XCTAssertEqual(preview.targets[4].decision?.action, .hold)
        XCTAssertTrue(preview.targets[4].reason.contains("Stop this exercise"))

        var poor = RebuildNextDay(); poor.symptomsWorsened = true
        let poorPreview = RebuildService.progressionPreview(session: s, programme: p,
            feedback: .nextDay(poor), context: c, now: tomorrow)
        XCTAssertEqual(poorPreview.targets[0].decision?.newLoad, 95)
        XCTAssertEqual(s.recovery, savedRecovery, "Changing draft answers must not persist them")
        RebuildService.saveNextDay(RebuildNextDay(), session: s, programme: p, context: c, now: tomorrow)
        for target in preview.targets {
            let decision = try XCTUnwrap(target.decision)
            XCTAssertEqual(target.prescription.currentLoad, decision.newLoad)
            XCTAssertEqual(target.prescription.currentRepTarget, decision.newRepTarget)
            XCTAssertEqual(target.prescription.sets, decision.newSets)
        }
    }

    func testAfterWorkoutPreviewMatchesCompletionAndCannotPromiseAnIncrease() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        for slot in p.sortedDays[0].sortedPrescriptions { slot.currentLoad = 100; slot.currentRepTarget = slot.repMax }
        let s = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 3, context: c)
        RebuildService.prepare(s, readiness: RebuildReadiness(), programme: p, context: c)
        WorkoutService.start(s, context: c)
        for row in s.sortedLogs where !row.isWarmup {
            row.completed = true; row.painScore = 0; row.recoveryRIRConfirmed = true
        }
        let preview = RebuildService.progressionPreview(session: s, programme: p,
            feedback: .afterWorkout(RebuildPostSession()), context: c)
        XCTAssertTrue(preview.targets.allSatisfy { $0.decision?.action == .hold })
        XCTAssertTrue(preview.targets[0].reason.contains("Next-day recovery"))
        XCTAssertNil(s.recovery.post)
        XCTAssertFalse(RebuildService.progressionPreview(session: s, programme: p,
            feedback: .nextDay(RebuildNextDay()), context: c).canSave)

        var post = RebuildPostSession(); post.difficulty = 4
        let poorPreview = RebuildService.progressionPreview(session: s, programme: p,
            feedback: .afterWorkout(post), context: c)
        XCTAssertTrue(poorPreview.targets.allSatisfy { $0.decision?.action == .reduce })
        var recovery = s.recovery; recovery.post = post; s.recovery = recovery
        XCTAssertNotNil(WorkoutService.complete(s, programme: p, context: c))
        for target in poorPreview.targets {
            XCTAssertEqual(target.prescription.currentLoad, target.decision?.newLoad)
            XCTAssertEqual(target.prescription.sets, target.decision?.newSets)
        }
    }

    func testCardioSupportsCustomDetailsWithoutAdvancingStrengthAndSurvivesBackup() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let previousDate = Date().addingTimeInterval(-86400)
        let loads = p.sortedDays.flatMap(\.sortedPrescriptions).map(\.currentLoad)
        let entry = try XCTUnwrap(RebuildService.logRecovery(activity: "  Swimming  ", minutes: 23,
            programme: p, context: c, date: previousDate, notes: "  750m, easy pace  "))
        XCTAssertEqual(entry.recoveryActivity, "Swimming")
        XCTAssertEqual(entry.durationSeconds, 23 * 60)
        XCTAssertEqual(entry.date, previousDate)
        XCTAssertEqual(entry.sessionNotes, "750m, easy pace")
        XCTAssertTrue(entry.sortedLogs.isEmpty)
        XCTAssertFalse(entry.countsTowardProgrammeWeek)
        XCTAssertNil(RebuildService.logRecovery(activity: " \n ", minutes: 20, programme: p, context: c))
        XCTAssertNil(RebuildService.logRecovery(activity: "Run", minutes: 0, programme: p, context: c))
        XCTAssertEqual(p.sortedDays.flatMap(\.sortedPrescriptions).map(\.currentLoad), loads)
        XCTAssertEqual(WorkoutService.nextUp(for: p, context: c).week, 1)
        XCTAssertEqual(WorkoutService.nextUp(for: p, context: c).dayIndex, 0)
        let backup = try XCTUnwrap(BackupService.export(context: c))
        let restored = try context(); try BackupService.restore(from: backup, context: restored)
        let copy = try XCTUnwrap(restored.fetch(FetchDescriptor<WorkoutSession>()).first)
        XCTAssertEqual(copy.dayName, "Swimming")
        XCTAssertEqual(copy.sessionNotes, "750m, easy pace")
        XCTAssertEqual(copy.durationSeconds, 23 * 60)
        XCTAssertEqual(copy.date.timeIntervalSince1970, previousDate.timeIntervalSince1970, accuracy: 1)
    }

    func testReadinessAndDeferredFeedbackPreserveSwapsOmissionsAndNotes() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let completed = try completedSession(c, p)
        let s = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 4, context: c)
        let slot = p.sortedDays[0].sortedPrescriptions[1]
        let substitute = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "db_bench"))
        WorkoutService.swap(prescription: slot, to: substitute, scope: .thisSession,
            input: input, session: s, programme: p, context: c)
        WorkoutService.adjustLoad(order: slot.order, to: 14, in: s, programme: p, context: c)
        s.setExerciseNote("Use the flat bench", forOrder: slot.order)
        WorkoutService.removeExercise(order: 3, from: s, context: c)
        var readiness = RebuildReadiness(); readiness.pain = 3
        RebuildService.prepare(s, readiness: readiness, programme: p, context: c)
        XCTAssertEqual(s.workingSets(forOrder: slot.order).count, 1)
        RebuildService.prepare(s, readiness: RebuildReadiness(), programme: p, context: c)
        XCTAssertEqual(s.workingSets(forOrder: slot.order).count, 2)
        XCTAssertEqual(s.workingSets(forOrder: slot.order).first?.exerciseID, "db_bench")
        XCTAssertEqual(s.workingSets(forOrder: slot.order).first?.actualLoad, 14)
        XCTAssertEqual(s.exerciseNote(forOrder: slot.order), "Use the flat bench")
        XCTAssertTrue(s.workingSets(forOrder: 3).isEmpty)
        RebuildService.saveNextDay(RebuildNextDay(), session: completed, programme: p, context: c,
            now: Date().addingTimeInterval(86400))
        XCTAssertEqual(s.workingSets(forOrder: 0).first?.actualLoad, 105)
        XCTAssertEqual(s.workingSets(forOrder: slot.order).first?.exerciseID, "db_bench")
        XCTAssertEqual(s.workingSets(forOrder: slot.order).first?.actualLoad, 14)
        XCTAssertTrue(s.workingSets(forOrder: 3).isEmpty)
    }

    func testFutureLibrarySwapSupportsDumbbellsAndTimedLifts() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let s = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 4, context: c)
        let slot = p.sortedDays[0].sortedPrescriptions[1]
        WorkoutService.swap(prescription: slot, to: try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "db_bench")),
            scope: .futureWeeks, input: input, session: s, programme: p, context: c)
        XCTAssertEqual(slot.exerciseID, "db_bench")
        XCTAssertEqual(slot.unitCount, 2)
        XCTAssertEqual(s.workingSets(forOrder: slot.order).count, 2)
        XCTAssertTrue(s.workingSets(forOrder: slot.order).allSatisfy { $0.unitCount == 2 && $0.prescribedRIR == 3 })
        let next = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 5, context: c)
        XCTAssertEqual(next.workingSets(forOrder: slot.order).first?.exerciseID, "db_bench")
        let core = p.sortedDays[0].sortedPrescriptions[6]
        WorkoutService.swap(prescription: core, to: try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "plank")),
            scope: .futureWeeks, input: input, session: s, programme: p, context: c)
        XCTAssertEqual(core.metric, .duration)
        XCTAssertGreaterThanOrEqual(core.repMin, 20, "Timed holds keep seconds instead of inheriting the original rep range")
        XCTAssertEqual(s.workingSets(forOrder: core.order).first?.metric, .duration)
    }

    func testSwapKeepsRebuildTargetsAndProtectsCompletedPainfulWork() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let s = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 4, context: c)
        let slot = p.sortedDays[0].sortedPrescriptions[0]
        let substitute = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "leg_press"))
        WorkoutService.swap(prescription: slot, to: substitute, scope: .thisSession, input: input, session: s, programme: p, context: c)
        XCTAssertEqual(s.workingSets(forOrder: 0).count, 2)
        XCTAssertTrue(s.workingSets(forOrder: 0).allSatisfy { $0.rir == 3 && $0.specialSet == .none })
        let row = try XCTUnwrap(s.workingSets(forOrder: 0).first)
        row.completed = true; row.painScore = 4
        WorkoutService.swap(prescription: slot, to: substitute, scope: .futureWeeks, input: input, session: s, programme: p, context: c)
        XCTAssertEqual(slot.exerciseID, "hack_squat")
        XCTAssertTrue(s.sortedLogs.contains { $0 === row })
        XCTAssertEqual(row.painScore, 4)
    }

    func testRecapIncludesPerformedSubstituteWithoutChangingOriginalTargets() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let s = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 1, context: c)
        let slot = p.sortedDays[0].sortedPrescriptions[0]
        let originalLoad = slot.currentLoad
        let originalReps = slot.currentRepTarget
        RebuildService.prepare(s, readiness: RebuildReadiness(), programme: p, context: c)
        WorkoutService.start(s, context: c)
        let substitute = try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "leg_press"))
        WorkoutService.swap(prescription: slot, to: substitute, scope: .thisSession,
                            input: input, session: s, programme: p, context: c)
        let row = try XCTUnwrap(s.workingSets(forOrder: 0).first)
        row.actualLoad = 50; row.actualReps = 10; row.completed = true
        row.painScore = 0; row.recoveryRIRConfirmed = true
        var recovery = s.recovery; recovery.post = RebuildPostSession(); s.recovery = recovery
        let recap = try XCTUnwrap(WorkoutService.complete(s, programme: p, context: c))
        let lift = try XCTUnwrap(recap.lifts.first { $0.name == substitute.name })
        XCTAssertEqual(lift.bestLoad, 50)
        XCTAssertEqual(lift.bestReps, 10)
        XCTAssertTrue(lift.isSessionOnly)
        XCTAssertFalse(lift.progressed)
        XCTAssertEqual(recap.setsCompleted, 1)
        XCTAssertEqual(recap.totalVolume, row.effectiveLoad * 10)
        XCTAssertEqual(slot.exerciseID, "hack_squat")
        XCTAssertEqual(slot.currentLoad, originalLoad)
        XCTAssertEqual(slot.currentRepTarget, originalReps)
    }

    func testHistoryDoesNotPresentUnconfirmedRIRAsRecorded() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let s = try completedSession(c, p)
        let row = try XCTUnwrap(s.workingSets(forOrder: 0).last)
        row.recoveryRIRConfirmed = false
        try c.save()
        let histories = WorkoutService.exerciseHistories(for: p, context: c)
        let past = try XCTUnwrap(histories[row.exerciseID]?.lastSets.last)
        XCTAssertFalse(past.rirIsRecorded)
        XCTAssertTrue(try XCTUnwrap(histories[p.sortedDays[0].sortedPrescriptions[1].exerciseID]?.lastSets.first).rirIsRecorded)
    }

    func testRecoveryActivitiesNeverResolveStrengthAndBackupRoundTripRetainsSignals() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        RebuildService.logRecovery(activity: "Easy bike", minutes: 35, programme: p, context: c)
        RebuildService.logRecovery(activity: "Rest", minutes: 0, programme: p, context: c)
        XCTAssertEqual(WorkoutService.nextUp(for: p, context: c).dayIndex, 0)
        XCTAssertEqual(WorkoutService.nextUp(for: p, context: c).week, 1)
        let s = try completedSession(c, p)
        s.sortedLogs.first?.painScore = 3; s.sortedLogs.first?.sharpPain = true
        let data = try XCTUnwrap(BackupService.export(context: c))
        let restored = try context()
        try BackupService.restore(from: data, context: restored)
        let programmes = try restored.fetch(FetchDescriptor<Programme>())
        XCTAssertTrue(try XCTUnwrap(programmes.first).isRebuild)
        let sessions = try restored.fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertEqual(sessions.filter { !$0.recoveryActivity.isEmpty }.count, 2)
        let workout = try XCTUnwrap(sessions.first { $0.recovery.completedAt != nil })
        XCTAssertEqual(workout.recovery.post, RebuildPostSession())
        XCTAssertEqual(workout.recovery.readiness, RebuildReadiness())
        XCTAssertEqual(workout.sortedLogs.first?.painScore, 3)
        XCTAssertEqual(workout.sortedLogs.first?.sharpPain, true)
        XCTAssertTrue(workout.sortedLogs.filter { !$0.isWarmup }.allSatisfy(\.recoveryRIRConfirmed))
    }
    func testLegacyBackupWithoutRecoveryFieldsStillRestoresAsStandard() throws {
        let c = try context()
        let p = WorkoutService.insert(ProgrammeFactory.make(input: input), into: c)
        _ = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 1, context: c)
        let data = try XCTUnwrap(BackupService.export(context: c))
        let recoveryKeys: Set<String> = ["trainingModeRaw", "isRebuild", "recoveryJSON", "recoveryActivity",
                                         "painScore", "sharpPain", "recoveryRIRConfirmed", "prescribedRIR", "prescribedRIRUpperBound", "rebuildSetLimit"]
        func strip(_ value: Any) -> Any {
            if let dict = value as? [String: Any] {
                return dict.filter { !recoveryKeys.contains($0.key) }.mapValues(strip)
            }
            if let array = value as? [Any] { return array.map(strip) }
            return value
        }
        let legacy = try JSONSerialization.data(withJSONObject: strip(JSONSerialization.jsonObject(with: data)))
        let restored = try context()
        try BackupService.restore(from: legacy, context: restored)
        XCTAssertFalse(try XCTUnwrap(restored.fetch(FetchDescriptor<Programme>()).first).isRebuild)
        let session = try XCTUnwrap(restored.fetch(FetchDescriptor<WorkoutSession>()).first)
        XCTAssertFalse(session.isRebuild)
        XCTAssertNil(session.recovery.readiness)
        XCTAssertTrue(RebuildService.canStart(session))
        XCTAssertTrue(session.sortedLogs.allSatisfy { $0.painScore == nil && !$0.sharpPain })
    }

    func testPainfulAttemptNeverBanksHigherManualLoadAndSkipKeepsPhase() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let slot = p.sortedDays[0].sortedPrescriptions[0]
        slot.currentLoad = 50
        let s = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 3, context: c)
        let row = try XCTUnwrap(s.workingSets(forOrder: 0).first)
        row.actualLoad = 150; row.completed = true; row.painScore = 4
        XCTAssertEqual(RebuildService.update(for: slot, session: s).newLoad, 50)
        let skipped = WorkoutService.build(day: p.sortedDays[1], programme: p, week: 7, context: c)
        let loads = p.sortedDays[1].sortedPrescriptions.map(\.currentLoad)
        WorkoutService.skip(skipped, programme: p, context: c)
        XCTAssertEqual(p.sortedDays[1].sortedPrescriptions.map(\.currentLoad), loads)
        let recovery = WorkoutService.build(day: p.sortedDays[1], programme: p, week: 8, context: c)
        XCTAssertEqual(recovery.workingSets(forOrder: 0).count, 2)
        XCTAssertEqual(recovery.workingSets(forOrder: 0).first?.prescribedRIRLabel, "2–3")
        XCTAssertEqual(p.sortedDays[1].sortedPrescriptions.map(\.currentLoad), loads)
    }

    func testCoarseEquipmentUsesSetReductionAndCarriesItIntoNextRows() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let slot = p.sortedDays[0].sortedPrescriptions[1]
        slot.currentLoad = 10; slot.loadIncrement = 2.5
        let s = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 3, context: c)
        RebuildService.prepare(s, readiness: RebuildReadiness(), programme: p, context: c)
        WorkoutService.start(s, context: c)
        for row in s.workingSets(forOrder: slot.order) {
            row.actualLoad = 10; row.completed = true; row.painScore = 3
        }
        var r = s.recovery; r.post = RebuildPostSession(); s.recovery = r
        WorkoutService.complete(s, programme: p, context: c)
        XCTAssertEqual(slot.currentLoad, 10)
        XCTAssertEqual(slot.rebuildSetLimit, 1)
        let next = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 4, context: c)
        XCTAssertEqual(next.workingSets(forOrder: slot.order).count, 1)
        RebuildService.prepare(next, readiness: RebuildReadiness(), programme: p, context: c)
        XCTAssertEqual(next.workingSets(forOrder: slot.order).count, 1)
        XCTAssertEqual(WorkoutService.setSetCount(order: slot.order, to: 3, in: next, programme: p, context: c), 1)
        let data = try XCTUnwrap(BackupService.export(context: c))
        let restored = try context()
        try BackupService.restore(from: data, context: restored)
        let copy = try XCTUnwrap(restored.fetch(FetchDescriptor<Programme>()).first)
        XCTAssertEqual(copy.sortedDays[0].sortedPrescriptions[1].rebuildSetLimit, 1)
    }

    private func useLegacyOpeningRows(_ session: WorkoutSession, programme: Programme, context: ModelContext) {
        for p in programme.sortedDays[session.dayIndex].sortedPrescriptions {
            WorkoutService.setSetCount(order: p.order, to: 1, in: session, programme: programme, context: context)
        }
        for log in session.sortedLogs {
            log.prescribedRIR = 5; log.prescribedRIRUpperBound = nil; log.rir = 5
        }
        var recovery = session.recovery; recovery.planVersion = nil; session.recovery = recovery
    }

    func testExistingWeekOneRefreshesOnceWithoutLosingLoadsNotesOrSubstitutes() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let s = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 1, context: c)
        let slot = p.sortedDays[0].sortedPrescriptions[0]
        WorkoutService.swap(prescription: slot, to: try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "leg_press")),
            scope: .thisSession, input: input, session: s, programme: p, context: c)
        useLegacyOpeningRows(s, programme: p, context: c)
        let original = try XCTUnwrap(s.workingSets(forOrder: 0).first)
        original.actualLoad = 42.5; original.actualReps = 9; original.note = "Seat position 3"
        let warmupIDs = s.sortedLogs.filter(\.isWarmup).map(\.persistentModelID)
        let reopened = try XCTUnwrap(WorkoutService.session(for: p, week: 1, dayIndex: 0, context: c))
        XCTAssertTrue(reopened === s)
        XCTAssertEqual(s.sortedLogs.filter { !$0.isWarmup }.count, 10)
        XCTAssertEqual(s.workingSets(forOrder: 0).map(\.exerciseID), ["leg_press", "leg_press"])
        XCTAssertEqual(s.workingSets(forOrder: 0).map(\.actualLoad), [42.5, 42.5])
        XCTAssertEqual(original.actualReps, 9)
        XCTAssertEqual(original.note, "Seat position 3")
        XCTAssertEqual(original.prescribedRIRLabel, "4–5")
        XCTAssertEqual(s.sortedLogs.filter(\.isWarmup).map(\.persistentModelID), warmupIDs)
        XCTAssertEqual(slot.exerciseID, "hack_squat")
        XCTAssertEqual(s.recovery.planVersion, RebuildService.planVersion)
        // A later voluntary reduction belongs to the user; reopening cannot undo it.
        WorkoutService.setSetCount(order: 0, to: 1, in: s, programme: p, context: c)
        _ = WorkoutService.session(for: p, week: 1, dayIndex: 0, context: c)
        XCTAssertEqual(s.workingSets(forOrder: 0).count, 1)
    }

    func testPlanRefreshPreservesStartedCompletedSkippedAndRecordedWork() throws {
        for state in 0..<7 {
            let c = try context(); let p = RebuildService.create(input: input, context: c)
            let s = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 1, context: c)
            useLegacyOpeningRows(s, programme: p, context: c)
            let row = try XCTUnwrap(s.workingSets(forOrder: 0).first)
            switch state {
            case 0: s.startedAt = Date()
            case 1: s.isComplete = true
            case 2: s.isSkipped = true
            case 3: row.completed = true
            case 4: row.recoveryRIRConfirmed = true; row.rir = 4
            case 5: row.painScore = 3
            default: row.sharpPain = true
            }
            let ids = s.sortedLogs.map(\.persistentModelID)
            RebuildService.refreshPlanIfNeeded(s, programme: p, context: c)
            XCTAssertEqual(s.sortedLogs.map(\.persistentModelID), ids)
            XCTAssertEqual(row.prescribedRIRLabel, "5")
            XCTAssertNil(s.recovery.planVersion)
        }
    }

    func testWeekOneAmberAndRecoveryLimitsStayInForceDuringRefreshAndSwaps() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let s = WorkoutService.build(day: p.sortedDays[0], programme: p, week: 1, context: c)
        p.sortedDays[0].sortedPrescriptions[0].rebuildSetLimit = 1
        var readiness = RebuildReadiness(); readiness.pain = 3
        RebuildService.prepare(s, readiness: readiness, programme: p, context: c)
        useLegacyOpeningRows(s, programme: p, context: c)
        RebuildService.refreshPlanIfNeeded(s, programme: p, context: c)
        XCTAssertEqual(s.workingSets(forOrder: 0).count, 1)
        XCTAssertEqual(s.workingSets(forOrder: 1).count, 1)
        XCTAssertEqual(s.workingSets(forOrder: 1).first?.prescribedRIRLabel, "5")
        XCTAssertEqual(s.workingSets(forOrder: 3).count, 1)
        XCTAssertEqual(s.workingSets(forOrder: 3).first?.prescribedRIRLabel, "5")
        RebuildService.prepare(s, readiness: RebuildReadiness(), programme: p, context: c)
        XCTAssertEqual(WorkoutService.setSetCount(order: 0, to: 9, in: s, programme: p, context: c), 1)
        XCTAssertEqual(WorkoutService.setSetCount(order: 1, to: 9, in: s, programme: p, context: c), 2)
        XCTAssertEqual(WorkoutService.setSetCount(order: 3, to: 9, in: s, programme: p, context: c), 1)
        let slot = p.sortedDays[0].sortedPrescriptions[1]
        WorkoutService.swap(prescription: slot, to: try XCTUnwrap(ExerciseCatalog.shared.exercise(id: "pec_deck")),
            scope: .thisSession, input: input, session: s, programme: p, context: c)
        XCTAssertEqual(s.workingSets(forOrder: 1).count, 1, "An isolation substitute is an accessory even in a main slot")
        XCTAssertEqual(WorkoutService.setSetCount(order: 1, to: 9, in: s, programme: p, context: c), 1)
    }

    func testRangeLowerBoundCanEarnProgressionAndSurvivesBackup() throws {
        let c = try context(); let p = RebuildService.create(input: input, context: c)
        let s = try completedSession(c, p, week: 5)
        let row = try XCTUnwrap(s.workingSets(forOrder: 0).first)
        XCTAssertEqual(row.rir, 2)
        XCTAssertEqual(row.prescribedRIRLabel, "2–3")
        RebuildService.saveNextDay(RebuildNextDay(), session: s, programme: p, context: c, now: Date().addingTimeInterval(86400))
        let slot = p.sortedDays[0].sortedPrescriptions[0]
        XCTAssertEqual(slot.currentLoad, 105)
        row.rir = 1
        XCTAssertEqual(RebuildService.update(for: slot, session: s).action, .hold)
        let data = try XCTUnwrap(BackupService.export(context: c))
        let restored = try context(); try BackupService.restore(from: data, context: restored)
        let copy = try XCTUnwrap(restored.fetch(FetchDescriptor<WorkoutSession>()).first)
        XCTAssertEqual(copy.workingSets(forOrder: 0).first?.prescribedRIRLabel, "2–3")
        XCTAssertEqual(copy.recovery.planVersion, RebuildService.planVersion)
    }

}
