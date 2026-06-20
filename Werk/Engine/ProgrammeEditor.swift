import Foundation
import SwiftData

/// In-place edits to a live programme that preserve progression. Tier 1 (warm-ups, weeks, block
/// length, bodyweight) are trivial value sets done in the view; this handles the two that touch
/// stored data: unit conversion and session-time resizing.
@MainActor
enum ProgrammeEditor {

    // MARK: - Units (convert every stored load, never reset)

    static func convertUnits(programme: Programme, to newUnits: Units,
                             profile: TrainingProfile?, context: ModelContext) {
        let old = programme.units
        guard old != newUnits else { return }
        let factor = old == .kg ? 2.20462 : 1.0 / 2.20462

        func conv(_ value: Double, increment: Double) -> Double {
            value == 0 ? 0 : Estimators.round(value * factor, to: increment)
        }

        for day in programme.sortedDays {
            for p in day.sortedPrescriptions {
                let inc = max(newUnits.smallIncrement,
                              Estimators.round(p.loadIncrement * factor, to: newUnits.smallIncrement))
                p.loadIncrement = p.loadIncrement == 0 ? 0 : inc          // keep bodyweight moves at 0
                p.currentLoad = conv(p.currentLoad, increment: inc)
                p.blockStartLoad = conv(p.blockStartLoad, increment: inc)
            }
        }

        // Convert logged history too, so the e1RM charts stay consistent.
        let id = programme.uuid
        let sessions = (try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id }))) ?? []
        for s in sessions {
            for log in (s.setLogs ?? []) {
                log.prescribedLoad = conv(log.prescribedLoad, increment: newUnits.smallIncrement)
                log.actualLoad = conv(log.actualLoad, increment: newUnits.smallIncrement)
            }
        }

        programme.unitsRaw = newUnits.rawValue
        profile?.unitsRaw = newUnits.rawValue   // bodyweight is set by the caller (already in new units)
        try? context.save()
    }

    // MARK: - Session time (add / trim exercises, keep the rest)

    struct ResizeResult { var added: [String]; var removed: [String] }

    static func resizeSessions(programme: Programme, profile: TrainingProfile, newMinutes: Int,
                               catalog: ExerciseCatalog = .shared, context: ModelContext) -> ResizeResult {
        let budget = ProgrammeFactory.exerciseBudget(minutes: newMinutes)
        var added: [String] = [], removed: [String] = []
        let input = profile.input

        for day in programme.sortedDays {
            var rx = day.sortedPrescriptions.filter { !$0.oneOff }

            // Trim lowest-priority (highest-order) work first, never below 3.
            while rx.count > budget && rx.count > 3 {
                let last = rx.removeLast()
                removed.append(last.exerciseName)
                context.delete(last)
            }

            // Add accessories for the day's least-covered muscles to fill the new budget.
            var used = Set(rx.map(\.exerciseID))
            while rx.count < budget {
                guard let def = pickAddition(for: day, current: rx, used: used,
                                             equipment: input.equipment, catalog: catalog) else { break }
                let bp = ProgrammeFactory.makePrescription(def: def, role: .accessory, input: input)
                let p = insert(bp, order: (rx.map(\.order).max() ?? -1) + 1, into: day, context: context)
                rx.append(p); used.insert(def.id); added.append(def.name)
            }
        }

        profile.sessionMinutes = newMinutes
        try? context.save()
        return ResizeResult(added: added, removed: removed)
    }

    /// Dry-run summary for the editor's preview — same selection logic, no mutation.
    static func resizePreview(programme: Programme, profile: TrainingProfile, newMinutes: Int,
                              catalog: ExerciseCatalog = .shared) -> ResizeResult {
        let budget = ProgrammeFactory.exerciseBudget(minutes: newMinutes)
        var added: [String] = [], removed: [String] = []
        for day in programme.sortedDays {
            var rx = day.sortedPrescriptions.filter { !$0.oneOff }
            while rx.count > budget && rx.count > 3 { removed.append(rx.removeLast().exerciseName) }
            var used = Set(rx.map(\.exerciseID))
            while rx.count < budget {
                guard let def = pickAddition(for: day, current: rx, used: used,
                                             equipment: profile.equipment, catalog: catalog) else { break }
                added.append(def.name); used.insert(def.id)
                // placeholder carrying the chosen muscle so coverage tracks like the real resize
                let placeholder = ExercisePrescription()
                placeholder.primaryMuscleRaw = def.primaryMuscle.rawValue
                rx.append(placeholder)
            }
        }
        return ResizeResult(added: added, removed: removed)
    }

    private static func pickAddition(for day: TrainingDay, current: [ExercisePrescription],
                                     used: Set<String>, equipment: Set<Equipment>,
                                     catalog: ExerciseCatalog) -> ExerciseDef? {
        let muscles = day.targetMuscles
        guard !muscles.isEmpty else { return nil }
        let coverage = Dictionary(grouping: current.compactMap { Muscle(rawValue: $0.primaryMuscleRaw) },
                                  by: { $0 }).mapValues(\.count)
        let order = muscles.sorted { (coverage[$0] ?? 0) < (coverage[$1] ?? 0) }
        for muscle in order {
            if let def = catalog.candidates(for: muscle, equipment: equipment).first(where: { !used.contains($0.id) }) {
                return def
            }
        }
        return nil
    }

    private static func insert(_ bp: PrescriptionBlueprint, order: Int, into day: TrainingDay,
                               context: ModelContext) -> ExercisePrescription {
        let p = ExercisePrescription()
        p.order = order
        p.exerciseID = bp.exerciseID
        p.exerciseName = bp.exerciseName
        p.primaryMuscleRaw = bp.primaryMuscle.rawValue
        p.roleRaw = bp.role.rawValue
        p.sets = bp.sets; p.baseSets = bp.sets
        p.repMin = bp.repMin; p.repMax = bp.repMax
        p.targetRIR = bp.targetRIR; p.restSeconds = bp.restSeconds
        p.specialSetRaw = bp.specialSet.rawValue
        p.progressionRuleRaw = bp.progressionRule.rawValue
        p.loadIncrement = bp.loadIncrement
        p.currentLoad = bp.initialLoad
        p.currentRepTarget = bp.repMin
        p.currentRIR = bp.targetRIR
        p.blockStartLoad = bp.initialLoad
        p.day = day
        context.insert(p)
        return p
    }
}
