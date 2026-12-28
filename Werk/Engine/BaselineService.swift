import Foundation
import SwiftData

/// A reset changes future expectations, never the weights/reps in historical logs.
enum BaselineService {
    struct Suggestion: Identifiable {
        let prescription: ExercisePrescription
        let dayName: String
        let previousLoad: Double
        let load: Double
        let reason: String
        var id: PersistentIdentifier { prescription.persistentModelID }
    }

    /// Always adjust the original preview, so returning to zero restores it exactly.
    /// Assistance runs in the opposite direction: a heavier effort needs less assistance.
    static func adjusted(_ suggestions: [Suggestion], percent: Int, bodyweight: Double) -> [Suggestion] {
        guard percent != 0 else { return suggestions }
        let fraction = Double(min(30, max(-30, percent))) / 100
        return suggestions.map { item in
            let p = item.prescription
            guard p.loadMode != .bodyweight else { return item }
            let raw: Double
            if p.loadMode == .assisted {
                let effective = max(0, bodyweight * p.bodyweightFactor - item.load)
                raw = item.load - effective * fraction
            } else {
                raw = item.load * (1 + fraction)
            }
            let step = p.loadIncrement > 0 ? p.loadIncrement : 1
            let load = (max(0, raw) / step).rounded() * step
            return Suggestion(prescription: p, dayName: item.dayName, previousLoad: item.previousLoad,
                              load: p.loadMode == .total && item.load > 0 ? max(step, load) : load,
                              reason: item.reason)
        }
    }

    enum ResetError: LocalizedError {
        case workoutInProgress, stalePreview
        var errorDescription: String? {
            switch self {
            case .workoutInProgress: return "Finish or cancel your open workout before resetting."
            case .stalePreview: return "Your programme changed. Close this preview and review the updated loads."
            }
        }
    }

    static func resetDate(context: ModelContext) -> Date? {
        ((try? context.fetch(FetchDescriptor<TrainingProfile>())) ?? []).compactMap(\.baselineResetAt).max()
    }

    @MainActor
    static func preview(programme: Programme, context: ModelContext, now: Date = Date(),
                        setupInput: TrainingInput? = nil) -> [Suggestion] {
        let profile = ((try? context.fetch(FetchDescriptor<TrainingProfile>())) ?? []).max { $0.createdAt < $1.createdAt }
        let allProgrammes = (try? context.fetch(FetchDescriptor<Programme>())) ?? []
        var sources: [String: Programme] = [:]
        for source in allProgrammes { sources[source.uuid] = source }
        let earliest = now.addingTimeInterval(-120 * 86400)
        let sessions = ((try? context.fetch(FetchDescriptor<WorkoutSession>())) ?? [])
            .filter { $0.isComplete && !$0.isTravel && !$0.isBonus && !$0.isRebuild && $0.date >= earliest && $0.date <= now }
            .sorted { $0.date > $1.date }
        var input = setupInput ?? profile?.input ?? TrainingInput(goal: programme.goal, experience: .intermediate,
            daysPerWeek: programme.daysPerWeek, sessionMinutes: 60, units: programme.units,
            bodyweight: 80, equipment: [], injuries: "", likes: "", dislikes: "")
        if setupInput != nil {
            input.bodyweight = UnitConvert(stored: input.units, display: programme.units).toDisplay(input.bodyweight)
        } else if let profile {
            input.bodyweight = UnitConvert(stored: profile.units, display: programme.units).toDisplay(profile.bodyweight)
        }
        input.units = programme.units
        input.essentials = programme.isEssentials
        let week = WorkoutService.nextUp(for: programme, context: context).week
        let rir = programme.isRebuild ? RebuildPhase.at(week: week).rir : Periodization.targetRIR(at: programme.position(week: week))
        return programme.allDays.flatMap { day in
            day.sortedPrescriptions.filter { !$0.oneOff }.map { p in
                let estimate = estimate(p, input: input, rir: day.isBonus ? 3 : max(2, rir), sessions: sessions, sources: sources)
                return Suggestion(prescription: p, dayName: day.name, previousLoad: p.currentLoad,
                                  load: estimate.load, reason: estimate.reason)
            }
        }
    }

    @MainActor
    private static func estimate(_ p: ExercisePrescription, input: TrainingInput, rir: Double,
                                 sessions: [WorkoutSession], sources: [String: Programme]) -> (load: Double, reason: String) {
        if p.loadMode == .bodyweight { return (0, "Bodyweight · progress with reps") }
        if p.metric == .duration { return (easier(p.currentLoad, mode: p.loadMode, increment: p.loadIncrement), "Lighter starting hold") }
        var capacities: [Double] = []
        var displayed: [Double] = []
        for session in sessions {
            guard let source = sources[session.programmeID], !source.position(week: session.week).isDeload else { continue }
            let conversion = UnitConvert(stored: source.units, display: input.units)
            let rows = session.sortedLogs.filter {
                $0.exerciseID == p.exerciseID && $0.completed && !$0.isWarmup && $0.countsForProgression
                    && !$0.excludesProgrammeProgression && $0.metric == .reps && (3...20).contains($0.actualReps)
                    && $0.loadMode == p.loadMode && $0.unitCount == p.unitCount
            }
            guard !rows.isEmpty else { continue }
            // Use typical sets and typical sessions; never take a best set or add estimated RIR
            // back to capacity. The 10% margin is an adjustable product heuristic, not a diagnosis.
            capacities.append(median(rows.map { conversion.toDisplay($0.recordE1RM) }))
            displayed.append(median(rows.map { conversion.toDisplay($0.actualLoad) }))
            if capacities.count == 3 { break }
        }
        if let capacity = capacities.isEmpty ? nil : median(capacities), capacity > 0 {
            let effective = Estimators.loadFor(e1RM: capacity * 0.9, reps: p.repMin + Int(ceil(rir)))
            var load = max(0, p.loadMode.displayed(forEffective: effective, bodyweight: input.bodyweight,
                                                 factor: p.bodyweightFactor) / Double(max(1, p.unitCount)))
            if p.loadMode == .total || p.loadMode == .added { load = min(load, median(displayed) * 0.9) }
            if p.loadMode == .assisted { load = max(load, median(displayed)) }
            return (rounded(load, mode: p.loadMode, increment: p.loadIncrement), "Typical recent sets · fresh starting margin")
        }
        if let def = ExerciseCatalog.shared.exercise(id: p.exerciseID) {
            let load = StrengthStandards.coldStartLoad(def: def, repRange: (p.repMin, p.repMax), input: input)
            return (load, "Profile estimate · check during warm-up")
        }
        return (easier(p.currentLoad, mode: p.loadMode, increment: p.loadIncrement), "Adjusted from your current target")
    }

    @MainActor
    static func resetLoad(for blueprint: PrescriptionBlueprint, programme: Programme,
                          input: TrainingInput, context: ModelContext) -> Double {
        let p = ExercisePrescription()
        p.exerciseID = blueprint.exerciseID; p.repMin = blueprint.repMin; p.repMax = blueprint.repMax
        p.loadModeRaw = blueprint.loadMode.rawValue; p.metricRaw = blueprint.metric.rawValue
        p.bodyweightFactor = blueprint.bodyweightFactor; p.unitCount = blueprint.unitCount
        p.currentLoad = blueprint.initialLoad; p.loadIncrement = blueprint.loadIncrement
        let now = Date(), earliest = Date().addingTimeInterval(-120 * 86400)
        let sessions = ((try? context.fetch(FetchDescriptor<WorkoutSession>())) ?? [])
            .filter { $0.isComplete && !$0.isTravel && !$0.isBonus && !$0.isRebuild && $0.date >= earliest && $0.date <= now }
            .sorted { $0.date > $1.date }
        var sources: [String: Programme] = [:]
        for source in (try? context.fetch(FetchDescriptor<Programme>())) ?? [] { sources[source.uuid] = source }
        return estimate(p, input: input, rir: max(2, blueprint.targetRIR), sessions: sessions, sources: sources).load
    }

    static func median(_ values: [Double]) -> Double {
        let ordered = values.filter(\.isFinite).sorted()
        guard !ordered.isEmpty else { return 0 }
        let middle = ordered.count / 2
        return ordered.count.isMultiple(of: 2) ? (ordered[middle - 1] + ordered[middle]) / 2 : ordered[middle]
    }

    private static func rounded(_ load: Double, mode: LoadMode, increment: Double) -> Double {
        let step = increment > 0 ? increment : 1
        let result = (max(0, load) / step).rounded(mode == .assisted ? .up : .down) * step
        return mode == .total && load > 0 ? max(step, result) : result
    }

    private static func easier(_ load: Double, mode: LoadMode, increment: Double) -> Double {
        rounded(mode == .assisted ? load + max(increment, load * 0.1) : load * 0.9, mode: mode, increment: increment)
    }

    @MainActor
    static func apply(_ suggestions: [Suggestion], programme: Programme, context: ModelContext,
                      now: Date = Date(), checkpoint: Bool = true) throws {
        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let open = sessions.filter { !$0.isComplete && !$0.isSkipped }
        guard !open.contains(where: { $0.startedAt != nil || $0.sortedLogs.contains(where: \.completed) }) else {
            throw ResetError.workoutInProgress
        }
        let prescriptions = programme.allDays.flatMap(\.sortedPrescriptions).filter { !$0.oneOff }
        guard programme.isActive, suggestions.count == prescriptions.count,
              Set(suggestions.map(\.id)) == Set(prescriptions.map(\.persistentModelID)),
              suggestions.allSatisfy({ $0.prescription.currentLoad == $0.previousLoad }) else { throw ResetError.stalePreview }
        // Save a checkpoint so a failed write can roll back just this operation.
        if checkpoint { try context.save() }
        do {
            let profiles = try context.fetch(FetchDescriptor<TrainingProfile>())
            let profile = profiles.max { $0.createdAt < $1.createdAt } ?? TrainingProfile()
            if profiles.isEmpty { context.insert(profile) }
            profile.baselineResetAt = now
            for source in try context.fetch(FetchDescriptor<Programme>()) {
                source.baselineResetAt = now
                source.lastReentryReferenceDate = sessions.filter { $0.programmeID == source.uuid && $0.isComplete && !$0.isTravel && !$0.isBonus }.map(\.date).max()
            }
            for item in suggestions {
                let p = item.prescription
                p.currentLoad = item.load
                p.blockStartLoad = item.load
                p.currentRepTarget = p.repMin
                p.loadEstimated = false // ordinary progression; no one-set jump back to an old estimate
                p.loadSource = .resetEstimate
            }
            for session in sessions where session.date < now {
                for log in session.sortedLogs { log.isPR = false; log.isLoadMilestone = false }
            }
            for session in open where session.programmeID == programme.uuid && !session.isTravel {
                // Retain exercise choices, set counts, notes and omissions. Only untouched targets
                // for matching standing exercises are refreshed; warm-ups scale with their lift.
                for item in suggestions where item.prescription.day?.dayIndex == session.dayIndex {
                    let p = item.prescription
                    var dropLoad = item.load
                    for log in session.sortedLogs where log.order == p.order && log.exerciseID == p.exerciseID {
                        let load: Double
                        if log.isWarmup {
                            let ratio = item.previousLoad > 0 ? log.prescribedLoad / item.previousLoad : 0
                            load = rounded(item.load * ratio, mode: p.loadMode, increment: p.loadIncrement)
                        } else if log.isDropContinuation {
                            dropLoad = WorkoutService.nextDropLoad(dropLoad, increment: p.loadIncrement)
                            load = dropLoad
                            log.prescribedReps = 0
                            log.actualReps = 0
                        } else {
                            load = item.load
                            log.prescribedReps = p.repMin
                            log.actualReps = p.repMin
                        }
                        log.prescribedLoad = load
                        log.actualLoad = load
                    }
                }
                session.date = now
                session.onDeckPreview = ""
            }
            try context.save()
        } catch { context.rollback(); throw error }
    }

    /// Confirm setup and reset together. Cancelling the detached preview never writes anything;
    /// a failed confirmation restores the previous active programme, profile and record baseline.
    @MainActor
    static func activateDraft(_ programme: Programme, suggestions: [Suggestion], input: TrainingInput,
                              context: ModelContext, now: Date = Date()) throws {
        guard programme.modelContext == nil else { throw ResetError.stalePreview }
        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        guard !sessions.contains(where: { !$0.isComplete && !$0.isSkipped
            && ($0.startedAt != nil || $0.sortedLogs.contains(where: \.completed)) }) else {
            throw ResetError.workoutInProgress
        }
        let prescriptions = programme.allDays.flatMap(\.sortedPrescriptions).filter { !$0.oneOff }
        guard suggestions.count == prescriptions.count,
              Set(suggestions.map(\.id)) == Set(prescriptions.map(\.persistentModelID)),
              suggestions.allSatisfy({ $0.previousLoad == $0.prescription.currentLoad && $0.load.isFinite && $0.load >= 0 }) else {
            throw ResetError.stalePreview
        }
        try context.save()
        do {
            for existing in try context.fetch(FetchDescriptor<Programme>()) { existing.isActive = false }
            programme.isActive = true
            programme.startDate = now
            context.insert(programme)
            WorkoutService.upsertTrainingProfile(input, context: context, save: false)
            try apply(suggestions, programme: programme, context: context, now: now, checkpoint: false)
        } catch { context.rollback(); throw error }
    }

    /// Called only for new estimates after a reset. Exact post-reset history takes precedence in
    /// the normal seeder; older history remains a reference for a cautious initial suggestion.
    @MainActor
    static func seedEstimates(programme: Programme, context: ModelContext) {
        guard resetDate(context: context) != nil else { return }
        for item in preview(programme: programme, context: context) where item.prescription.loadSource == .coldStartEstimate {
            let p = item.prescription
            p.currentLoad = item.load; p.blockStartLoad = item.load
            p.loadEstimated = false; p.loadSource = .resetEstimate
        }
        try? context.save()
    }
}
