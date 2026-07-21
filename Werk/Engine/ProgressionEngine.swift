import Foundation

// MARK: - Value-type inputs/outputs
// The engine never touches SwiftData. The app maps @Model objects into these plain values,
// calls `advance`, and writes the result back. This keeps the core IP trivially testable.

/// One working set's logged outcome (warm-ups excluded by the caller).
struct WorkingSetResult: Equatable, Sendable {
    let prescribedReps: Int
    let actualReps: Int
    let load: Double
    let rir: Double?     // reps-in-reserve the athlete reported, if any
    let completed: Bool
    /// Whether this set's reps count toward the double-progression *rep* gate. A top-set/backoff top
    /// set is deliberately heavy and low-rep (prescribed at repMin), so folding it into the min-reps
    /// gate would pin the whole lift below its rep target forever — the athlete hits every backoff
    /// target yet nothing ever progresses. Such a set still counts for overreach detection (its RIR
    /// is included) but not for the rep gate. Defaults true: straight sets, backoff sets and drop-set
    /// tops all gate normally.
    var gatesProgression: Bool = true
}

/// Everything the engine needs to advance ONE exercise to next week.
struct ExerciseProgressInput: Sendable {
    let repMin: Int
    let repMax: Int
    let prescribedSets: Int
    let currentLoad: Double
    let currentRepTarget: Int   // reps we were aiming for this week (within [repMin, repMax])
    let loadIncrement: Double
    let rule: ProgressionRule
    let results: [WorkingSetResult]   // working sets just performed
    let blockStartLoad: Double         // this exercise's load at the start of the block just finished
    /// How much one rep-progression step adds to the rep target. 1 for normal reps; larger for a
    /// timed hold, where repMin/repMax/currentRepTarget are SECONDS and we climb in bigger jumps.
    var repStep: Int = 1
}

enum ProgressionAction: String, Equatable, Sendable {
    case addLoad        // cleared the top of the rep range → heavier, reset reps
    case addReps        // progressing within the range → +1 rep
    case hold           // missed; repeat the same prescription
    case reduce         // overreached/grinding → back off load
    case deload         // scheduled recovery week
    case newBlock       // first week of a new block → wave restart above prior block's start
}

struct PrescriptionUpdate: Equatable, Sendable {
    let newLoad: Double
    let newRepTarget: Int
    let newSets: Int
    let newTargetRIR: Double
    let action: ProgressionAction
    let rationale: String
}

/// Deterministic weekly auto-progression. Given last week's performance and the block position
/// of the upcoming week, produce the next prescription for an exercise.
enum ProgressionEngine {

    static func advance(
        _ input: ExerciseProgressInput,
        completedWeek: BlockPosition,
        nextWeek: BlockPosition
    ) -> PrescriptionUpdate {
        let nextRIR = Periodization.targetRIR(at: nextWeek)

        // 1. Scheduled deload takes priority over performance.
        if nextWeek.isDeload {
            let load = Estimators.round(input.currentLoad * Periodization.deloadLoadMultiplier(),
                                        to: input.loadIncrement)
            let sets = max(1, Int((Double(input.prescribedSets) * 0.5).rounded()))
            return PrescriptionUpdate(
                newLoad: load,
                newRepTarget: input.repMin,
                newSets: sets,
                newTargetRIR: nextRIR,
                action: .deload,
                rationale: "Deload week: ~10% lighter, half the volume, well short of failure to recover."
            )
        }

        // 2. New block → wave restart slightly above the *previous* block's starting load.
        if nextWeek.blockNumber > completedWeek.blockNumber {
            let seed = Estimators.round(input.blockStartLoad * Periodization.newBlockSeedMultiplier(),
                                        to: input.loadIncrement)
            return PrescriptionUpdate(
                newLoad: max(seed, input.loadIncrement),
                newRepTarget: input.repMin,
                newSets: input.prescribedSets,
                newTargetRIR: nextRIR,
                action: .newBlock,
                rationale: "New block: resuming just above last block's opening load, then climbing again."
            )
        }

        // 3. Normal accumulation week — autoregulated double progression from the logs.
        return progressWithinBlock(input, nextRIR: nextRIR)
    }

    // MARK: - Within-block progression

    private static func progressWithinBlock(
        _ input: ExerciseProgressInput,
        nextRIR: Double
    ) -> PrescriptionUpdate {
        let working = input.results.filter { !($0.actualReps == 0 && !$0.completed) }
        // No usable data (skipped) → repeat the prescription unchanged.
        guard !working.isEmpty else {
            return hold(input, nextRIR: nextRIR,
                        rationale: "No sets logged — repeating this week's prescription.")
        }

        // The rep gate keys off the sets that actually chase the rep target — a top-set/backoff top
        // set (gatesProgression == false) is a heavy low-rep anchor and must not drag the minimum
        // down, or hitting every backoff target would still read as a miss. Overreach (RIR) still
        // considers every completed set. Fall back to all sets if nothing gates (defensive).
        let gating = working.filter(\.gatesProgression)
        let minReps = (gating.isEmpty ? working : gating).map(\.actualReps).min() ?? 0
        let avgRIR = averageRIR(working)
        let clearedCeiling = minReps >= input.repMax
        let hitTarget = minReps >= input.currentRepTarget
        let overreached = (avgRIR ?? 1) < 0   // reported negative RIR ⇒ past failure / grinding

        switch input.rule {
        case .repsOnly:
            // Bodyweight-style: never auto-load; cycle reps up to the ceiling then hold.
            if clearedCeiling {
                return hold(input, nextRIR: nextRIR,
                            rationale: "At the top of the rep range on bodyweight — add load externally or a set when ready.")
            }
            if hitTarget {
                return addReps(input, achievedFloor: minReps, nextRIR: nextRIR)
            }
            return hold(input, nextRIR: nextRIR, rationale: "Missed target reps — repeating to consolidate.")

        case .loadOnly:
            let hitAll = (gating.isEmpty ? working : gating).allSatisfy { $0.actualReps >= input.currentRepTarget }
            if hitAll && !overreached {
                return addLoad(input, nextRIR: nextRIR,
                               rationale: "Hit all prescribed reps — adding load.")
            }
            if overreached {
                return reduce(input, nextRIR: nextRIR)
            }
            return hold(input, nextRIR: nextRIR, rationale: "Short of prescribed reps — repeating the load.")

        case .doubleProgression:
            if clearedCeiling && !overreached {
                return addLoad(input, nextRIR: nextRIR,
                               rationale: "Cleared the top of the rep range on every set — adding load, reps reset to \(input.repMin).")
            }
            if hitTarget && !overreached {
                return addReps(input, achievedFloor: minReps, nextRIR: nextRIR)
            }
            if overreached {
                return reduce(input, nextRIR: nextRIR)
            }
            return hold(input, nextRIR: nextRIR,
                        rationale: "Missed \(input.currentRepTarget) reps — repeating to earn the progression.")
        }
    }

    // MARK: - Actions

    private static func addLoad(_ input: ExerciseProgressInput, nextRIR: Double, rationale: String) -> PrescriptionUpdate {
        let load = Estimators.round(input.currentLoad + input.loadIncrement, to: input.loadIncrement)
        return PrescriptionUpdate(newLoad: load, newRepTarget: input.repMin, newSets: input.prescribedSets,
                                  newTargetRIR: nextRIR, action: .addLoad, rationale: rationale)
    }

    /// Climb one rep — but from what was actually *achieved*, not the (possibly stale) prescription.
    /// If the athlete overshot last week (e.g. logged 14 when the card said 11), next week must build
    /// on the 14, not creep up from 11 — otherwise we'd prescribe *fewer* reps than they already own.
    /// `achievedFloor` is the worst working set's reps, so double progression only banks reps hit on
    /// every set. It's ≥ currentRepTarget here (this path is gated on hitting target), so the max() is
    /// just a floor guard; the cap keeps us inside the range.
    private static func addReps(_ input: ExerciseProgressInput, achievedFloor: Int, nextRIR: Double) -> PrescriptionUpdate {
        let base = max(input.currentRepTarget, achievedFloor)
        let reps = min(input.repMax, base + max(1, input.repStep))
        return PrescriptionUpdate(newLoad: input.currentLoad, newRepTarget: reps, newSets: input.prescribedSets,
                                  newTargetRIR: nextRIR, action: .addReps,
                                  rationale: "On track — adding a rep toward \(input.repMax).")
    }

    private static func hold(_ input: ExerciseProgressInput, nextRIR: Double, rationale: String) -> PrescriptionUpdate {
        PrescriptionUpdate(newLoad: input.currentLoad, newRepTarget: input.currentRepTarget, newSets: input.prescribedSets,
                           newTargetRIR: nextRIR, action: .hold, rationale: rationale)
    }

    private static func reduce(_ input: ExerciseProgressInput, nextRIR: Double) -> PrescriptionUpdate {
        let load = Estimators.round(input.currentLoad * 0.95, to: input.loadIncrement)
        return PrescriptionUpdate(newLoad: max(load, input.loadIncrement), newRepTarget: input.currentRepTarget,
                                  newSets: input.prescribedSets, newTargetRIR: nextRIR, action: .reduce,
                                  rationale: "Reps reported past failure and short of target — backing off ~5% to resensitise.")
    }

    private static func averageRIR(_ sets: [WorkingSetResult]) -> Double? {
        let values = sets.compactMap(\.rir)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }
}
