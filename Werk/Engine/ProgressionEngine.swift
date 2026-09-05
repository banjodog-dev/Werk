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
    /// Effort the completed week prescribed. RIR is self-reported/coarse, so only a true RIR-0
    /// grind blocks a progression when the week called for reps in reserve.
    var targetRIR: Double = 0
    /// Display-load direction differs for assisted work: a smaller assistance number is harder.
    /// Keeping the mode in the pure input prevents "progression" from adding assistance.
    var loadMode: LoadMode = .total
    /// A history-derived, conservatively rounded load for the first week of the next block. The
    /// service normally supplies the prior block's second-week equivalent, capped by what the
    /// athlete demonstrated at the new block's high-RIR target. Nil falls back to the current
    /// block's opening load — never an automatic percentage increase.
    var newBlockSeedLoad: Double? = nil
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
            let load = deloadLoad(input)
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

        // 2. New block → return to a demonstrated early-block load. A percentage bump here used to
        // turn a coarse machine increment into an unearned load PR (and ignored a low reported RIR).
        // The service can provide a Week-2/performance-capped seed; without history, repeat the
        // prior block's opening load rather than inventing an increase.
        if nextWeek.blockNumber > completedWeek.blockNumber {
            let seed: Double
            switch input.loadMode {
            case .assisted, .total, .added:
                seed = max(0, input.newBlockSeedLoad ?? input.blockStartLoad)
            case .bodyweight:
                seed = 0
            }
            return PrescriptionUpdate(
                newLoad: input.loadMode == .added || input.loadMode == .total
                    ? max(seed, input.loadIncrement) : seed,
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
        let working = input.results.filter(\.completed)
        // No usable data (skipped) → repeat the prescription unchanged.
        guard !working.isEmpty else {
            return hold(input, nextRIR: nextRIR,
                        rationale: "No sets logged — repeating this week's prescription.")
        }

        // Set rows are pre-filled with their prescribed reps before they are ticked. Treating those
        // placeholder values as performance made an unfinished exercise look fully completed and
        // could award a progression. Partial work is useful training, but it does not earn the next
        // step in a double-progression ladder.
        guard working.count == input.results.count else {
            return hold(input, nextRIR: nextRIR,
                        rationale: "Not all working sets were completed — repeating the prescription.")
        }

        // The rep gate keys off the sets that actually chase the rep target — a top-set/backoff top
        // set (gatesProgression == false) is a heavy low-rep anchor and must not drag the minimum
        // down, or hitting every backoff target would still read as a miss. Overreach (RIR) still
        // considers every completed set. Fall back to all sets if nothing gates (defensive).
        let gating = working.filter(\.gatesProgression)
        let minReps = (gating.isEmpty ? working : gating).map(\.actualReps).min() ?? 0
        let minRIR = working.compactMap(\.rir).min()
        let clearedCeiling = minReps >= input.repMax
        let hitTarget = minReps >= input.currentRepTarget
        // RIR is coarse, so allow a one-rep tolerance — but keep it meaningful. The old `> 0` rule
        // let 12 reps @ RIR 1 progress during an RIR 3 week, which quietly erased the early-block
        // recovery margin and made prescriptions climb much faster than the periodisation promised.
        let acceptableRIR = max(0, input.targetRIR - 1)
        let effortOnTarget = minRIR.map { $0 + 0.0001 >= acceptableRIR } ?? true
        // Zero is the hardest value the UI can record. Missing reps there is the reachable signal
        // that the current prescription is too heavy; the former `< 0` gate could never fire.
        let overreached = !hitTarget && (minRIR ?? 1) <= 0

        switch input.rule {
        case .repsOnly:
            // Bodyweight-style: never auto-load; cycle reps up to the ceiling then hold.
            if clearedCeiling && effortOnTarget {
                return hold(input, nextRIR: nextRIR,
                            rationale: "At the top of the rep range on bodyweight — add load externally or a set when ready.")
            }
            if hitTarget && effortOnTarget {
                return addReps(input, achievedFloor: minReps, nextRIR: nextRIR)
            }
            if overreached { return reduce(input, nextRIR: nextRIR) }
            if hitTarget {
                return hold(input, nextRIR: nextRIR,
                            rationale: "Hit the reps, but below the target RIR — repeating until the effort is owned.")
            }
            return hold(input, nextRIR: nextRIR, rationale: "Missed target reps — repeating to consolidate.")

        case .loadOnly:
            let hitAll = (gating.isEmpty ? working : gating).allSatisfy { $0.actualReps >= input.currentRepTarget }
            if hitAll && effortOnTarget {
                return addLoad(input, nextRIR: nextRIR,
                               rationale: "Hit all prescribed reps — adding load.")
            }
            if overreached {
                return reduce(input, nextRIR: nextRIR)
            }
            return hold(input, nextRIR: nextRIR, rationale: "Short of prescribed reps — repeating the load.")

        case .doubleProgression:
            if clearedCeiling && effortOnTarget {
                return addLoad(input, nextRIR: nextRIR,
                               rationale: "Cleared the top of the rep range on every set — adding load, reps reset to \(input.repMin).")
            }
            if hitTarget && effortOnTarget {
                return addReps(input, achievedFloor: minReps, nextRIR: nextRIR)
            }
            if overreached {
                return reduce(input, nextRIR: nextRIR)
            }
            let rationale = hitTarget
                ? "Hit the reps, but below the target RIR — repeating until the effort is owned."
                : "Missed \(input.currentRepTarget) reps — repeating to earn the progression."
            return hold(input, nextRIR: nextRIR, rationale: rationale)
        }
    }

    // MARK: - Actions

    private static func addLoad(_ input: ExerciseProgressInput, nextRIR: Double, rationale: String) -> PrescriptionUpdate {
        let load: Double
        if input.loadMode == .assisted {
            load = max(0, input.currentLoad - input.loadIncrement)
            if load == input.currentLoad {
                return hold(input, nextRIR: nextRIR,
                            rationale: "No assistance remains — holding full bodyweight at the top of the range.")
            }
        } else {
            load = Estimators.round(input.currentLoad + input.loadIncrement, to: input.loadIncrement)
        }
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
        let load: Double
        switch input.loadMode {
        case .total:
            let reduced = Estimators.round(input.currentLoad * 0.95, to: input.loadIncrement)
            load = input.currentLoad > 0 ? max(reduced, input.loadIncrement) : 0
        case .added:
            load = max(0, input.currentLoad - input.loadIncrement)
        case .assisted:
            load = input.currentLoad + input.loadIncrement
        case .bodyweight:
            return hold(input, nextRIR: nextRIR,
                        rationale: "Missed reps at failure on bodyweight — repeating before adding reps.")
        }
        guard abs(load - input.currentLoad) > 0.0001 else {
            return hold(input, nextRIR: nextRIR,
                        rationale: "Missed reps at failure, but no lower load is available — repeating to rebuild cleanly.")
        }
        return PrescriptionUpdate(newLoad: load, newRepTarget: input.currentRepTarget,
                                  newSets: input.prescribedSets, newTargetRIR: nextRIR, action: .reduce,
                                  rationale: "Missed reps at failure — backing off the resistance to rebuild cleanly.")
    }

    /// Materialise the displayed load for a recovery week. Kept as a value-only helper so the
    /// session builder can enforce a deload even when the preceding slot was skipped/travel work
    /// (and therefore never ran `advance`).
    static func deloadLoad(currentLoad: Double, loadIncrement: Double, loadMode: LoadMode) -> Double {
        switch loadMode {
        case .total:
            return Estimators.round(currentLoad * Periodization.deloadLoadMultiplier(),
                                    to: loadIncrement)
        case .added:
            return max(0, currentLoad - loadIncrement)
        case .assisted:
            return currentLoad + loadIncrement
        case .bodyweight:
            return 0
        }
    }

    private static func deloadLoad(_ input: ExerciseProgressInput) -> Double {
        deloadLoad(currentLoad: input.currentLoad, loadIncrement: input.loadIncrement,
                   loadMode: input.loadMode)
    }
}
