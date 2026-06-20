import Foundation
import SwiftData

/// App-side glue between the pure engine and SwiftData: materialises blueprints, builds each
/// session from current prescription state, and runs auto-progression on completion.
@MainActor
enum WorkoutService {

    // MARK: - Programme creation

    @discardableResult
    static func insert(_ blueprint: ProgrammeBlueprint, into context: ModelContext) -> Programme {
        // Deactivate any existing active programmes.
        let existing = (try? context.fetch(FetchDescriptor<Programme>())) ?? []
        for p in existing { p.isActive = false }

        let programme = Programme()
        programme.title = blueprint.title
        programme.goalRaw = blueprint.goal.rawValue
        programme.splitTypeRaw = blueprint.split.rawValue
        programme.totalWeeks = blueprint.totalWeeks
        programme.accumulationWeeks = blueprint.accumulationWeeks
        programme.daysPerWeek = blueprint.daysPerWeek
        programme.unitsRaw = blueprint.units.rawValue
        programme.includeWarmups = blueprint.includeWarmups
        programme.startDate = Date()
        programme.isActive = true
        context.insert(programme)

        var days: [TrainingDay] = []
        for (i, dayBP) in blueprint.days.enumerated() {
            let day = TrainingDay()
            day.dayIndex = i
            day.name = dayBP.name
            day.targetMusclesRaw = dayBP.targetMuscles.map(\.rawValue)
            day.programme = programme
            context.insert(day)

            for (j, ex) in dayBP.exercises.enumerated() {
                let p = ExercisePrescription()
                p.order = j
                p.exerciseID = ex.exerciseID
                p.exerciseName = ex.exerciseName
                p.primaryMuscleRaw = ex.primaryMuscle.rawValue
                p.roleRaw = ex.role.rawValue
                p.sets = ex.sets
                p.baseSets = ex.sets
                p.repMin = ex.repMin
                p.repMax = ex.repMax
                p.targetRIR = ex.targetRIR
                p.restSeconds = ex.restSeconds
                p.specialSetRaw = ex.specialSet.rawValue
                p.progressionRuleRaw = ex.progressionRule.rawValue
                p.loadIncrement = ex.loadIncrement
                p.currentLoad = ex.initialLoad
                p.currentRepTarget = ex.repMin
                p.currentRIR = ex.targetRIR
                p.blockStartLoad = ex.initialLoad
                p.day = day
                context.insert(p)
            }
            days.append(day)
        }
        programme.days = days
        try? context.save()
        return programme
    }

    // MARK: - Scheduling

    /// The next (week, dayIndex) to train, derived from *resolved* (completed OR skipped) session
    /// count. Schedule follows training order, not the calendar — missed days never drop a
    /// session, they just shift everything later, and an explicit skip advances past one.
    static func nextUp(for programme: Programme, context: ModelContext) -> (week: Int, dayIndex: Int) {
        let id = programme.uuid
        let descriptor = FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && ($0.isComplete || $0.isSkipped) }
        )
        let resolved = (try? context.fetch(descriptor))?.count ?? 0
        let perWeek = max(1, programme.daysPerWeek)
        return (week: resolved / perWeek + 1, dayIndex: resolved % perWeek)
    }

    /// Find or create the session for a (week, dayIndex). Reuses an in-progress one if present.
    /// When a fresh session is built after a layoff, applies a gap-aware re-entry first.
    static func session(for programme: Programme, week: Int, dayIndex: Int, context: ModelContext) -> WorkoutSession? {
        guard let day = programme.sortedDays.first(where: { $0.dayIndex == dayIndex }) else { return nil }
        let id = programme.uuid
        let descriptor = FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && $0.week == week && $0.dayIndex == dayIndex && !$0.isComplete && !$0.isSkipped }
        )
        if let existing = try? context.fetch(descriptor).first { return existing }

        let reentry = applyReentryIfNeeded(programme: programme, context: context)
        let session = build(day: day, programme: programme, week: week, context: context)
        if reentry.applied {
            session.isReentry = true
            session.reentryGapDays = reentry.gapDays
            session.reentryPercent = reentry.percent
            try? context.save()
        }
        return session
    }

    /// Start the overall workout timer for a session (no-op if already started).
    static func start(_ session: WorkoutSession, context: ModelContext) {
        guard session.startedAt == nil else { return }
        session.startedAt = Date()
        try? context.save()
    }

    /// Skip the current session: advance the sequence without logging or progressing any lifts.
    static func skip(_ session: WorkoutSession, context: ModelContext) {
        clearOneOffs(programmeID: session.programmeID, dayIndex: session.dayIndex, context: context)
        session.isSkipped = true
        try? context.save()
    }

    /// Cancel an in-progress session: discard it (and its set logs) entirely without advancing
    /// the sequence. The same workout comes back fresh next time — nothing logged or progressed.
    static func cancel(_ session: WorkoutSession, context: ModelContext) {
        clearOneOffs(programmeID: session.programmeID, dayIndex: session.dayIndex, context: context)
        context.delete(session)
        try? context.save()
    }

    // MARK: - Add an extra exercise for one session

    /// Append an AI-recommended (or custom) exercise to an in-progress session only. It is added
    /// to the day as a one-off prescription (excluded from future sessions and the programme view)
    /// and its set rows are appended without disturbing already-logged work.
    @discardableResult
    static func addOneOff(_ def: ExerciseDef, role: ExerciseRole, to session: WorkoutSession,
                          programme: Programme, input: TrainingInput, context: ModelContext) -> Bool {
        guard let day = programme.sortedDays.first(where: { $0.dayIndex == session.dayIndex }) else { return false }
        let bp = ProgrammeFactory.makePrescription(def: def, role: role, input: input)
        let p = ExercisePrescription()
        p.order = (day.sortedPrescriptions.map(\.order).max() ?? -1) + 1
        p.oneOff = true
        p.exerciseID = bp.exerciseID
        p.exerciseName = bp.exerciseName
        p.primaryMuscleRaw = bp.primaryMuscle.rawValue
        p.roleRaw = bp.role.rawValue
        p.sets = bp.sets
        p.baseSets = bp.sets
        p.repMin = bp.repMin
        p.repMax = bp.repMax
        p.targetRIR = bp.targetRIR
        p.restSeconds = bp.restSeconds
        p.specialSetRaw = bp.specialSet.rawValue
        p.progressionRuleRaw = bp.progressionRule.rawValue
        p.loadIncrement = bp.loadIncrement
        p.currentLoad = bp.initialLoad
        p.currentRepTarget = bp.repMin
        p.currentRIR = bp.targetRIR
        p.blockStartLoad = bp.initialLoad
        p.day = day
        context.insert(p)

        let pos = Periodization.position(week: session.week, accumulationWeeks: programme.accumulationWeeks)
        _ = makeSets(spec(from: p), isDeload: pos.isDeload, includeWarmups: programme.includeWarmups,
                     session: session, context: context)
        try? context.save()
        return true
    }

    /// Remove any one-off prescriptions from a day (cleanup on resolve).
    private static func clearOneOffs(programmeID: String, dayIndex: Int, context: ModelContext) {
        let descriptor = FetchDescriptor<Programme>(predicate: #Predicate { $0.uuid == programmeID })
        guard let programme = try? context.fetch(descriptor).first,
              let day = programme.sortedDays.first(where: { $0.dayIndex == dayIndex }) else { return }
        for p in day.sortedPrescriptions where p.oneOff { context.delete(p) }
    }

    // MARK: - Gap-aware re-entry

    /// If enough days have passed since the last *completed* session, reduce every lift's working
    /// load (tiered by gap length) and reset rep targets so you re-acclimate and climb back. Runs
    /// at most once per gap — a later skip won't re-trigger it.
    private static func applyReentryIfNeeded(programme: Programme, context: ModelContext) -> (applied: Bool, gapDays: Int, percent: Int) {
        let id = programme.uuid
        var d = FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.programmeID == id && $0.isComplete })
        d.sortBy = [SortDescriptor(\.date, order: .reverse)]
        d.fetchLimit = 1
        guard let lastDone = (try? context.fetch(d))?.first?.date else { return (false, 0, 0) }

        let gapDays = Calendar.current.dateComponents([.day], from: lastDone, to: Date()).day ?? 0
        guard gapDays >= programme.reentryGapDays else { return (false, 0, 0) }
        if let ref = programme.lastReentryReferenceDate, ref == lastDone { return (false, 0, 0) }

        let mult = reentryMultiplier(gapDays: gapDays)
        for day in programme.sortedDays {
            for p in day.sortedPrescriptions where p.currentLoad > 0 {
                p.currentLoad = Estimators.round(p.currentLoad * mult, to: p.loadIncrement)
                p.blockStartLoad = Estimators.round(p.blockStartLoad * mult, to: p.loadIncrement)
                p.currentRepTarget = p.repMin
            }
        }
        programme.lastReentryReferenceDate = lastDone
        try? context.save()
        return (true, gapDays, Int(((1 - mult) * 100).rounded()))
    }

    /// Longer layoffs warrant a bigger back-off.
    private static func reentryMultiplier(gapDays: Int) -> Double {
        switch gapDays {
        case 35...: return 0.80
        case 21...: return 0.85
        default:    return 0.90
        }
    }

    /// Build a fresh session from current prescription state, applying the week's block position.
    static func build(day: TrainingDay, programme: Programme, week: Int, context: ModelContext) -> WorkoutSession {
        let pos = Periodization.position(week: week, accumulationWeeks: programme.accumulationWeeks)
        let session = WorkoutSession()
        session.date = Date()
        session.week = week
        session.blockNumber = pos.blockNumber
        session.dayIndex = day.dayIndex
        session.dayName = day.name
        session.programmeID = programme.uuid
        context.insert(session)

        var logs: [SetLog] = []
        for p in day.sortedPrescriptions where !p.oneOff {
            logs.append(contentsOf: makeSets(spec(from: p), isDeload: pos.isDeload,
                                             includeWarmups: programme.includeWarmups, session: session, context: context))
        }
        session.setLogs = logs
        try? context.save()
        return session
    }

    /// Minimal description of an exercise slot, enough to generate its set-log rows. Lets us
    /// build rows from either a stored prescription or a freshly computed blueprint (session swap).
    private struct SetSpec {
        let order: Int
        let exerciseID: String
        let exerciseName: String
        let role: ExerciseRole
        let currentLoad: Double
        let currentRepTarget: Int
        let repMin: Int
        let currentRIR: Double
        let sets: Int
        let loadIncrement: Double
        let specialSet: SpecialSet
    }

    private static func spec(from p: ExercisePrescription) -> SetSpec {
        SetSpec(order: p.order, exerciseID: p.exerciseID, exerciseName: p.exerciseName, role: p.role,
                currentLoad: p.currentLoad, currentRepTarget: p.currentRepTarget, repMin: p.repMin,
                currentRIR: p.currentRIR, sets: p.sets, loadIncrement: p.loadIncrement, specialSet: p.specialSet)
    }

    private static func spec(from bp: PrescriptionBlueprint, order: Int) -> SetSpec {
        SetSpec(order: order, exerciseID: bp.exerciseID, exerciseName: bp.exerciseName, role: bp.role,
                currentLoad: bp.initialLoad, currentRepTarget: bp.repMin, repMin: bp.repMin,
                currentRIR: bp.targetRIR, sets: bp.sets, loadIncrement: bp.loadIncrement, specialSet: bp.specialSet)
    }

    /// Generate warm-up + working set placeholders for one slot.
    private static func makeSets(_ s: SetSpec, isDeload: Bool, includeWarmups: Bool, session: WorkoutSession, context: ModelContext) -> [SetLog] {
        var result: [SetLog] = []
        var index = 0

        func make(load: Double, reps: Int, warmup: Bool, special: SpecialSet) -> SetLog {
            let log = SetLog()
            log.order = s.order
            log.exerciseID = s.exerciseID
            log.exerciseName = s.exerciseName
            log.setIndex = index
            log.isWarmup = warmup
            log.specialSetRaw = special.rawValue
            log.prescribedReps = reps
            log.prescribedLoad = load
            log.actualReps = reps
            log.actualLoad = load
            log.rir = warmup ? 5 : s.currentRIR
            log.completed = false
            log.session = session
            context.insert(log)
            index += 1
            return log
        }

        // Warm-ups for heavier compound work only (when enabled for the programme).
        if includeWarmups && s.currentLoad > 0 && (s.role == .primary || s.role == .secondary) && !isDeload {
            result.append(make(load: Estimators.round(s.currentLoad * 0.5, to: s.loadIncrement), reps: 8, warmup: true, special: .none))
            result.append(make(load: Estimators.round(s.currentLoad * 0.75, to: s.loadIncrement), reps: 4, warmup: true, special: .none))
        }

        // Working sets.
        let workingCount = max(1, s.sets)
        if s.specialSet == .topSetBackoff && !isDeload {
            // One top set at the working load, then lighter backoff sets.
            result.append(make(load: s.currentLoad, reps: s.repMin, warmup: false, special: .topSetBackoff))
            let backoff = Estimators.round(s.currentLoad * 0.9, to: s.loadIncrement)
            for _ in 1..<workingCount {
                result.append(make(load: backoff, reps: s.currentRepTarget, warmup: false, special: .backoff))
            }
        } else {
            for i in 0..<workingCount {
                // Tag the final set with any intensity technique.
                let isLast = i == workingCount - 1
                let special: SpecialSet = (isLast && !isDeload) ? s.specialSet : .none
                result.append(make(load: s.currentLoad, reps: s.currentRepTarget, warmup: false,
                                   special: special == .topSetBackoff ? .none : special))
            }
        }
        return result
    }

    // MARK: - Exercise swap

    enum SwapScope { case thisSession, futureWeeks }

    /// Replace the movement in a slot with a different one (same role).
    /// `.futureWeeks` rewrites the prescription template so progression continues on the new lift;
    /// `.thisSession` only rebuilds the current session's rows and leaves the programme untouched.
    static func swap(prescription p: ExercisePrescription, to def: ExerciseDef, scope: SwapScope,
                     input: TrainingInput, session: WorkoutSession?,
                     programme: Programme, context: ModelContext) {
        let bp = ProgrammeFactory.makePrescription(def: def, role: p.role, input: input)
        switch scope {
        case .futureWeeks:
            p.exerciseID = bp.exerciseID
            p.exerciseName = bp.exerciseName
            p.primaryMuscleRaw = bp.primaryMuscle.rawValue
            p.sets = bp.sets
            p.baseSets = bp.sets
            p.repMin = bp.repMin
            p.repMax = bp.repMax
            p.targetRIR = bp.targetRIR
            p.restSeconds = bp.restSeconds
            p.specialSetRaw = bp.specialSet.rawValue
            p.progressionRuleRaw = bp.progressionRule.rawValue
            p.loadIncrement = bp.loadIncrement
            p.currentLoad = bp.initialLoad
            p.currentRepTarget = bp.repMin
            p.currentRIR = bp.targetRIR
            p.blockStartLoad = bp.initialLoad
            if let session { rebuildLogs(spec(from: p), in: session, programme: programme, context: context) }
        case .thisSession:
            if let session {
                rebuildLogs(spec(from: bp, order: p.order), in: session, programme: programme, context: context)
            }
        }
        try? context.save()
    }

    /// Remove and regenerate the set logs for one slot (by order) in a session.
    private static func rebuildLogs(_ s: SetSpec, in session: WorkoutSession,
                                    programme: Programme, context: ModelContext) {
        for log in (session.setLogs ?? []) where log.order == s.order { context.delete(log) }
        let pos = Periodization.position(week: session.week, accumulationWeeks: programme.accumulationWeeks)
        _ = makeSets(s, isDeload: pos.isDeload, includeWarmups: programme.includeWarmups, session: session, context: context)
    }

    // MARK: - Completion + auto-progression

    /// Mark the session complete and advance every prescription to next week per the engine.
    static func complete(_ session: WorkoutSession, programme: Programme, context: ModelContext) {
        let completedWeek = Periodization.position(week: session.week, accumulationWeeks: programme.accumulationWeeks)
        let nextWeek = Periodization.position(week: session.week + 1, accumulationWeeks: programme.accumulationWeeks)
        recordDuration(session)
        guard let day = programme.sortedDays.first(where: { $0.dayIndex == session.dayIndex }) else {
            session.isComplete = true; try? context.save(); return
        }

        for p in day.sortedPrescriptions where !p.oneOff {
            let working = session.workingSets(forOrder: p.order)
            guard !working.isEmpty else { continue }
            let results = working.map {
                WorkingSetResult(prescribedReps: $0.prescribedReps,
                                 actualReps: $0.actualReps,
                                 load: $0.actualLoad,
                                 rir: $0.completed ? $0.rir : nil,
                                 completed: $0.completed)
            }
            let input = ExerciseProgressInput(
                repMin: p.repMin, repMax: p.repMax, prescribedSets: p.baseSets,
                currentLoad: p.currentLoad, currentRepTarget: p.currentRepTarget,
                loadIncrement: p.loadIncrement, rule: p.progressionRule,
                results: results, blockStartLoad: p.blockStartLoad
            )
            let update = ProgressionEngine.advance(input, completedWeek: completedWeek, nextWeek: nextWeek)
            p.currentLoad = update.newLoad
            p.currentRepTarget = update.newRepTarget
            p.currentRIR = update.newTargetRIR
            p.sets = update.newSets
            if update.action == .newBlock { p.blockStartLoad = update.newLoad }
        }

        // One-off add-ons are logged into history but don't persist or progress.
        for p in day.sortedPrescriptions where p.oneOff { context.delete(p) }

        session.isComplete = true
        try? context.save()
    }

    /// Capture total workout time from the start-timer, if it was started.
    private static func recordDuration(_ session: WorkoutSession) {
        guard let start = session.startedAt else { return }
        session.durationSeconds = max(0, Int(Date().timeIntervalSince(start)))
    }
}
