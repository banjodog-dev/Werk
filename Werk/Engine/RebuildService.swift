import Foundation
import SwiftData

@MainActor
enum RebuildService {
    static let planVersion = 3
    static let programmeNotes = "Aim for 45–55 minutes. Bike, elliptical or brisk walking on cardio days. No grinders, failure, drop sets, supersets or extra sets because you feel good. Choose comfortable grips; leave out any movement that aggravates pain."
    static let shoulderPressNotes = "Use a comfortable grip. Leave out if it aggravates pain."
    static let schedule = ["Mon · Strength A", "Tue · Easy cardio, 30–40 min", "Wed · Strength B",
                           "Thu · Rest / walking", "Fri · Strength C", "Sat · Easy cardio, 30–45 min", "Sun · Rest"]

    static func needsLighterSession(readiness: RebuildReadiness?) -> Bool {
        // A general pain score does not identify which movement is affected, so use the lighter
        // dose throughout an amber session. Set-level feedback still applies to each exercise.
        readiness?.level == .amber
    }

    /// Replace only the old built-in copy, never an athlete's edited setup notes.
    static func refreshLegacyGuidance(context: ModelContext) {
        let programmes = (try? context.fetch(FetchDescriptor<Programme>())) ?? []
        for programme in programmes where programme.isRebuild {
            if programme.notes == "Aim for 45–55 minutes. Bike, elliptical or brisk walking on cardio days. No grinders, failure, drop sets, supersets or extra sets because you feel good. Choose comfortable grips; leave out shoulder presses if they aggravate your elbow or palms." {
                programme.notes = programmeNotes
            }
            for p in programme.sortedDays.flatMap(\.sortedPrescriptions) {
                if p.setupNotes == "Neutral grip. Leave out if it bothers your palms or elbow." {
                    p.setupNotes = shoulderPressNotes
                }
            }
        }
        if context.hasChanges { try? context.save() }
    }

    /// The slot's role and the performed movement both matter: an isolation substitute stays
    /// at one set in week one even when it replaces a main lift.
    static func workingSetCount(exerciseID: String, role: ExerciseRole, week: Int,
                                recoveryLimit: Int? = nil, readiness: RebuildReadiness? = nil) -> Int {
        let phase = RebuildPhase.at(week: week)
        let isMain = (role == .primary || role == .secondary)
            && ExerciseCatalog.shared.exercise(id: exerciseID)?.pattern != .isolation
        let planned = isMain ? phase.sets : phase.accessorySets
        let adjusted = max(1, planned - (needsLighterSession(readiness: readiness) ? 1 : 0))
        return min(adjusted, recoveryLimit ?? planned)
    }

    static func stampPlanVersion(on session: WorkoutSession) {
        guard session.isRebuild, !session.isTravel else { return }
        var recovery = session.recovery
        recovery.planVersion = planVersion
        session.recovery = recovery
    }

    /// Upgrade a cached, unstarted plan in place. Keep loads, notes, substitutions and warm-ups;
    /// never rewrite a workout after training or effort/pain recording has begun.
    static func refreshPlanIfNeeded(_ session: WorkoutSession, programme: Programme, context: ModelContext) {
        guard programme.isRebuild, session.isRebuild, !session.isTravel, session.recoveryActivity.isEmpty,
              session.startedAt == nil, !session.isComplete, !session.isSkipped,
              (session.recovery.planVersion ?? 1) < planVersion,
              session.recovery.stoppedOrders.isEmpty,
              session.sortedLogs.allSatisfy({ !$0.completed && !$0.recoveryRIRConfirmed && $0.painScore == nil && !$0.sharpPain }),
              let day = programme.sortedDays.first(where: { $0.dayIndex == session.dayIndex }) else { return }
        let phase = RebuildPhase.at(week: session.week)
        for p in day.sortedPrescriptions {
            guard let row = session.workingSets(forOrder: p.order).first else { continue }
            let sets = workingSetCount(exerciseID: row.exerciseID, role: p.role, week: session.week,
                                       recoveryLimit: p.rebuildSetLimit, readiness: session.recovery.readiness)
            WorkoutService.setSetCount(order: p.order, to: sets, in: session, programme: programme, context: context)
            let range = phase.rirRange(lighter: needsLighterSession(readiness: session.recovery.readiness))
            for log in session.workingSets(forOrder: p.order) {
                log.prescribedRIR = range.lowerBound
                log.prescribedRIRUpperBound = range.upperBound
                log.rir = range.upperBound
            }
            if needsLighterSession(readiness: session.recovery.readiness) {
                var recovery = session.recovery
                recovery.adjustmentNotes.removeAll { $0.hasPrefix("\(row.exerciseName):") }
                recovery.adjustmentNotes.append("\(row.exerciseName): \(sets) set, RIR \(row.prescribedRIRLabel).")
                session.recovery = recovery
            }
        }
        stampPlanVersion(on: session)
        session.onDeckPreview = ""
        try? context.save()
    }

    static func blueprint(input: TrainingInput) -> ProgrammeBlueprint {
        let slots: [[(String, Int, Int)]] = [
            [("hack_squat", 8, 10), ("machine_chest_press", 8, 12), ("machine_row", 8, 12),
             ("seated_leg_curl", 10, 15), ("cable_lateral_raise", 12, 20), ("standing_calf_raise", 10, 15), ("cable_crunch", 10, 15)],
            [("single_leg_press", 10, 12), ("neutral_lat_pulldown", 8, 12), ("incline_machine_press", 8, 12),
             ("glute_drive", 8, 12), ("reverse_pec_deck", 12, 20), ("leg_extension", 10, 15), ("cable_crunch", 10, 15)],
            [("leg_press", 10, 12), ("machine_row", 8, 12), ("pec_deck", 10, 15),
             ("lying_leg_curl", 10, 15), ("machine_shoulder_press", 8, 12), ("standing_calf_raise", 10, 15), ("cable_lateral_raise", 12, 20)]
        ]
        let days = slots.enumerated().map { index, slots in
            let exercises = slots.map { id, low, high -> PrescriptionBlueprint in
                // All IDs are bundled and covered by the blueprint integration test.
                let def = ExerciseCatalog.shared.exercise(id: id)!
                var p = ProgrammeFactory.makePrescription(def: def, role: def.pattern == .isolation ? .isolation : .secondary, input: input)
                p.sets = workingSetCount(exerciseID: id, role: p.role, week: 1)
                p.repMin = low; p.repMax = high; p.targetRIR = RebuildPhase.at(week: 1).rir
                p.specialSet = .none; p.progressionRule = .doubleProgression
                p.restSeconds = def.pattern == .isolation ? 75 : 120
                p.initialLoad = p.loadIncrement > 0 ? (p.initialLoad * 0.55 / p.loadIncrement).rounded(.down) * p.loadIncrement : 0
                return p
            }
            return DayBlueprint(name: "Strength \(["A", "B", "C"][index])",
                                targetMuscles: Array(Set(exercises.map(\.primaryMuscle))).sorted { $0.rawValue < $1.rawValue }, exercises: exercises)
        }
        return ProgrammeBlueprint(title: "Rebuild", goal: .hypertrophy, split: .fullBody,
                                  totalWeeks: 8, accumulationWeeks: 7, daysPerWeek: 3,
                                  units: input.units, includeWarmups: input.includeWarmups, days: days)
    }

    static func draft(input: TrainingInput) -> Programme {
        let programme = WorkoutService.draft(blueprint(input: input))
        configureDraft(programme)
        return programme
    }

    private static func configureDraft(_ programme: Programme) {
        programme.trainingModeRaw = "rebuild"
        programme.designSourceRaw = DesignSource.template.rawValue
        programme.designedAt = Date()
        programme.designNote = "Rebuild · eight weeks of recovery-led strength training."
        programme.designRationale = "Three full-body days distribute leg work across the week. One or two straight working sets, generous reps in reserve, and two easy cardio days keep the dose manageable. Reps and load only advance after pain and next-day recovery checks; volume never automatically increases beyond two sets."
        programme.notes = programmeNotes
        for day in programme.sortedDays {
            for p in day.sortedPrescriptions {
                p.baseSets = 2
                if let def = ExerciseCatalog.shared.exercise(id: p.exerciseID) {
                    p.setupNotes = def.stress.modifiers.joined(separator: ". ")
                }
                if p.exerciseID == "machine_shoulder_press" { p.setupNotes = shoulderPressNotes }
                p.loadEstimated = false
            }
        }
    }

    @discardableResult
    static func create(input: TrainingInput, context: ModelContext) -> Programme {
        let programme = WorkoutService.insert(blueprint(input: input), into: context)
        configureDraft(programme)
        let sessions = (try? context.fetch(FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.date, order: .reverse)]))) ?? []
        let programmes = (try? context.fetch(FetchDescriptor<Programme>())) ?? []
        for day in programme.sortedDays {
            for p in day.sortedPrescriptions {
                // Match the exact movement and load convention. A single-leg or incline variant
                // must never inherit another machine's weight just because its muscles match.
                if let prior = sessions.first(where: { s in
                    s.isComplete && !s.isTravel && !s.isBonus && s.sortedLogs.contains { $0.exerciseID == p.exerciseID && $0.completed && !$0.isWarmup }
                }), let row = prior.sortedLogs.first(where: { $0.exerciseID == p.exerciseID && $0.completed && !$0.isWarmup
                    && $0.loadMode == p.loadMode && $0.unitCount == p.unitCount }) {
                    let sourceUnit = programmes.first { $0.uuid == prior.programmeID }?.units ?? programme.units
                    let load = UnitConvert(stored: sourceUnit, display: programme.units).toDisplay(row.actualLoad)
                    if p.loadIncrement > 0 {
                        p.currentLoad = max(0, (load * 0.55 / p.loadIncrement).rounded(.down) * p.loadIncrement)
                        p.blockStartLoad = p.currentLoad
                        p.loadSource = .historySeed
                    }
                }
                // No cold-start calibration may jump a Rebuild load above its earned progression.
                p.loadEstimated = false
            }
        }
        try? context.save()
        return programme
    }

    /// Start from the current session's own phase. Never compound amber cuts on repeated saves.
    static func prepare(_ session: WorkoutSession, readiness: RebuildReadiness,
                        programme: Programme, context: ModelContext, now: Date = Date()) {
        guard programme.isRebuild, !session.isTravel, session.startedAt == nil,
              !session.isComplete, !session.sortedLogs.contains(where: \.completed) else { return }
        var recovery = session.recovery
        recovery.readiness = readiness
        recovery.readinessDate = now
        recovery.adjustmentNotes = []
        recovery.planVersion = planVersion
        session.recovery = recovery
        refreshDose(session, programme: programme, context: context)
        if readiness.level == .red {
            recovery.adjustmentNotes = ["Recovery day: leave resistance training today. Choose comfortable easy movement or rest."]
        } else if readiness.level == .amber {
            for order in Set(session.sortedLogs.map(\.order)).sorted() {
                guard let row = session.workingSets(forOrder: order).first else { continue }
                recovery.adjustmentNotes.append("\(row.exerciseName): \(session.workingSets(forOrder: order).count) set, RIR \(row.prescribedRIRLabel).")
            }
        }
        session.recovery = recovery
        try? context.save()
    }

    /// Readiness changes the dose of the chosen exercises. Rebuilding from the template here
    /// would silently undo today's swaps, omitted lifts, notes and manually chosen loads.
    private static func refreshDose(_ session: WorkoutSession, programme: Programme, context: ModelContext) {
        guard let day = programme.sortedDays.first(where: { $0.dayIndex == session.dayIndex }) else { return }
        let readiness = session.recovery.readiness
        let phase = RebuildPhase.at(week: session.week)
        let range = phase.rirRange(lighter: needsLighterSession(readiness: readiness))
        for p in day.sortedPrescriptions {
            guard let row = session.workingSets(forOrder: p.order).first else { continue }
            let sets = workingSetCount(exerciseID: row.exerciseID, role: p.role, week: session.week,
                recoveryLimit: p.rebuildSetLimit, readiness: readiness)
            WorkoutService.setSetCount(order: p.order, to: sets, in: session, programme: programme, context: context)
            for log in session.workingSets(forOrder: p.order) {
                log.prescribedRIR = range.lowerBound
                log.prescribedRIRUpperBound = range.upperBound
                if !log.recoveryRIRConfirmed { log.rir = range.upperBound }
            }
        }
    }

    static func canStart(_ session: WorkoutSession, now: Date = Date()) -> Bool {
        guard session.isRebuild && !session.isTravel else { return true }
        guard let readiness = session.recovery.readiness, readiness.level != .red,
              let date = session.recovery.readinessDate else { return false }
        return Calendar.current.isDate(date, inSameDayAs: now)
    }

    static func update(for p: ExercisePrescription, session: WorkoutSession,
                       recovery proposedRecovery: RebuildRecovery? = nil) -> PrescriptionUpdate {
        let recovery = proposedRecovery ?? session.recovery
        let logs = session.workingSets(forOrder: p.order)
        let done = logs.filter(\.completed)
        if recovery.stoppedOrders.contains(p.order) || logs.contains(where: { $0.sharpPain || ($0.painScore ?? 0) >= 4 }) {
            let phase = RebuildPhase.at(week: session.week + 1)
            return PrescriptionUpdate(newLoad: logs.first?.prescribedLoad ?? p.currentLoad,
                newRepTarget: logs.first?.prescribedReps ?? p.currentRepTarget,
                newSets: phase.sets, newTargetRIR: phase.rir, action: .hold,
                rationale: "Stop this exercise. Choose a comfortable substitute or leave it out.")
        }
        // Use the least resistance demonstrated across straight sets to avoid banking a heavy
        // first set followed by lighter sets as if all sets were at the higher weight.
        let load = done.map(\.actualLoad).min() ?? p.currentLoad
        return RebuildEngine.advance(load: load, repTarget: logs.first?.prescribedReps ?? p.currentRepTarget,
            repMin: p.repMin, repMax: p.repMax, increment: p.loadIncrement, mode: p.loadMode,
            completedWeek: session.week, results: logs.map {
                RebuildSetResult(load: $0.actualLoad, reps: $0.actualReps,
                    rir: $0.recoveryRIRConfirmed ? $0.rir : nil, targetRIR: $0.prescribedRIR,
                    pain: $0.painScore, sharpPain: $0.sharpPain, completed: $0.completed)
            }, recovery: recovery)
    }

    enum Feedback {
        case afterWorkout(RebuildPostSession)
        case nextDay(RebuildNextDay)
    }

    struct TargetPreview: Identifiable {
        let prescription: ExercisePrescription
        let currentLoad: Double
        let currentReps: Int
        let nextWeek: Int
        let decision: PrescriptionUpdate?
        let unchangedReason: String?
        var id: Int { prescription.order }
        var reason: String { decision?.rationale ?? unchangedReason ?? "Target unchanged." }
        var title: String {
            switch decision?.action {
            case .addLoad: "Increase load"
            case .addReps: "Add reps · same load"
            case .reduce: "Reduce training dose"
            default: "Keep load steady"
            }
        }
    }

    struct ProgressionPreview {
        var canSave = true
        var explanation: String?
        var targets: [TargetPreview] = []
        var headline: String {
            guard explanation == nil else { return "No target changes" }
            let increases = targets.filter { $0.decision?.action == .addLoad }.count
            let reps = targets.filter { $0.decision?.action == .addReps }.count
            let reductions = targets.filter { $0.decision?.action == .reduce }.count
            var parts: [String] = []
            if increases > 0 { parts.append("Load up on \(increases) \(increases == 1 ? "lift" : "lifts")") }
            if reps > 0 { parts.append("More reps on \(reps) \(reps == 1 ? "lift" : "lifts")") }
            if reductions > 0 { parts.append("Lighter dose on \(reductions) \(reductions == 1 ? "lift" : "lifts")") }
            return parts.isEmpty ? "No load increases" : parts.joined(separator: " · ")
        }
    }

    /// A read-only draft using the same decisions that saving applies. Never write survey values
    /// into the session just to render a preview: cancelling must leave training targets untouched.
    static func progressionPreview(session: WorkoutSession, programme: Programme, feedback: Feedback,
                                   context: ModelContext, now: Date = Date()) -> ProgressionPreview {
        guard programme.isRebuild, session.programmeID == programme.uuid, session.isRebuild,
              !session.isTravel, session.recoveryActivity.isEmpty else {
            return .init(canSave: false, explanation: "This check is for a Rebuild strength workout.")
        }
        var recovery = session.recovery
        switch feedback {
        case .afterWorkout(let post):
            guard WorkoutService.canComplete(session) else {
                return .init(canSave: false, explanation: "Log at least one working set before finishing this workout.")
            }
            recovery.post = post
            recovery.nextDay = nil
        case .nextDay(let nextDay):
            guard session.isComplete, let ended = recovery.completedAt,
                  Calendar.current.startOfDay(for: now) > Calendar.current.startOfDay(for: ended) else {
                return .init(canSave: false, explanation: "Complete this check from the day after your workout.")
            }
            recovery.nextDay = nextDay
        }
        if let resetAt = programme.baselineResetAt, session.date < resetAt {
            return .init(explanation: "Your baseline was reset after this workout. These answers will be saved to history without changing current targets.")
        }
        let id = programme.uuid
        let all = (try? context.fetch(FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.programmeID == id }))) ?? []
        let newer = all.filter { $0 !== session && $0.dayIndex == session.dayIndex && $0.week >= session.week
            && $0.recoveryActivity.isEmpty }
        guard !newer.contains(where: { $0.startedAt != nil || $0.isComplete || $0.isSkipped }) else {
            return .init(explanation: "A later \(session.dayName) workout has already started or been resolved. These answers will be saved to history without changing its targets.")
        }
        guard let day = programme.sortedDays.first(where: { $0.dayIndex == session.dayIndex }) else {
            return .init(explanation: "This workout is no longer in the programme. These answers will be saved to history.")
        }
        let targets = day.sortedPrescriptions.filter { !$0.oneOff }.map { p -> TargetPreview in
            let logs = session.workingSets(forOrder: p.order)
            let unchanged: String?
            if logs.isEmpty {
                unchanged = "This exercise was left out. Its target stays unchanged."
            } else if logs.contains(where: { $0.exerciseID != p.exerciseID }) {
                unchanged = "A different lift was used for this session. The programme's \(p.exerciseName) target stays unchanged."
            } else if logs.contains(where: \.excludesProgrammeProgression) {
                unchanged = "This was a temporary adjustment. The programme target stays unchanged."
            } else {
                unchanged = nil
            }
            return TargetPreview(prescription: p, currentLoad: p.currentLoad, currentReps: p.currentRepTarget,
                nextWeek: session.week + 1,
                decision: unchanged == nil ? update(for: p, session: session, recovery: recovery) : nil,
                unchangedReason: unchanged)
        }
        return .init(targets: targets)
    }

    /// Re-evaluate from immutable session logs, so repeat saves cannot add another load increment.
    /// A newer started or resolved exposure makes older feedback history-only.
    static func saveNextDay(_ feedback: RebuildNextDay, session: WorkoutSession,
                            programme: Programme, context: ModelContext, now: Date = Date()) {
        let preview = progressionPreview(session: session, programme: programme, feedback: .nextDay(feedback),
                                         context: context, now: now)
        guard preview.canSave else { return }
        var recovery = session.recovery; recovery.nextDay = feedback; session.recovery = recovery
        let id = programme.uuid
        let all = (try? context.fetch(FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.programmeID == id }))) ?? []
        let newer = all.filter { $0 !== session && $0.dayIndex == session.dayIndex && $0.week >= session.week && $0.recoveryActivity.isEmpty }
        if preview.explanation == nil {
            recovery.progressionNotes = []
            for target in preview.targets {
                if let decision = target.decision { apply(decision, to: target.prescription) }
                recovery.progressionNotes?.append("\(target.prescription.exerciseName): \(target.reason)")
            }
            session.recovery = recovery
            for open in newer where open.startedAt == nil && !open.isComplete && !open.isSkipped {
                guard open.sortedLogs.allSatisfy({ !$0.completed && !$0.recoveryRIRConfirmed && $0.painScore == nil && !$0.sharpPain }) else { continue }
                for target in preview.targets where target.decision != nil {
                    let p = target.prescription
                    let logs = open.workingSets(forOrder: p.order)
                    guard !logs.isEmpty, logs.allSatisfy({ $0.exerciseID == p.exerciseID }) else { continue }
                    WorkoutService.adjustLoad(order: p.order, to: p.currentLoad, in: open, programme: programme, context: context)
                    WorkoutService.adjustReps(order: p.order, to: p.currentRepTarget, in: open, context: context)
                }
                if let readiness = open.recovery.readiness {
                    prepare(open, readiness: readiness, programme: programme, context: context, now: open.recovery.readinessDate ?? now)
                } else {
                    refreshDose(open, programme: programme, context: context)
                }
            }
        } else if let explanation = preview.explanation {
            recovery.progressionNotes = [explanation]
            session.recovery = recovery
        }
        try? context.save()
    }

    static func apply(_ update: PrescriptionUpdate, to p: ExercisePrescription) {
        p.currentLoad = update.newLoad; p.currentRepTarget = update.newRepTarget
        p.currentRIR = update.newTargetRIR; p.sets = update.newSets
        p.rebuildSetLimit = update.action == .reduce ? update.newSets : nil
        p.loadEstimated = false; p.loadSource = .demonstrated
    }

    @discardableResult
    static func logRecovery(activity: String, minutes: Int, programme: Programme, context: ModelContext,
                            date: Date = Date(), notes: String = "") -> WorkoutSession? {
        let name = activity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name == "Rest" || (1...1440).contains(minutes) else { return nil }
        let session = WorkoutSession()
        session.programmeID = programme.uuid; session.isRebuild = true
        session.week = min(8, WorkoutService.nextUp(for: programme, context: context).week)
        session.dayIndex = -1; session.dayName = name; session.recoveryActivity = name
        session.date = date
        session.sessionNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        session.durationSeconds = (name == "Rest" ? 0 : minutes) * 60
        session.startedAt = date.addingTimeInterval(-Double(session.durationSeconds))
        session.isComplete = true; session.countsTowardProgrammeWeek = false
        context.insert(session); try? context.save()
        return session
    }
}
