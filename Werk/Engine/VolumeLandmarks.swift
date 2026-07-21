import Foundation

/// Best-practice training parameters expressed as explicit, tunable tables rather than magic
/// numbers scattered through the code. Values reflect mainstream hypertrophy/strength science
/// (Schoenfeld volume work, Helms/RP-style RIR autoregulation). Edit here to retune the app.
enum VolumeLandmarks {

    /// Weekly working-set landmarks per muscle group.
    /// MEV = minimum effective volume (block start), MAV = adaptive ceiling we ramp toward,
    /// MRV = maximum recoverable (hard cap). Counts are *direct* sets per week.
    struct Landmark { let mev: Int; let mav: Int; let mrv: Int }

    static func weekly(for group: MuscleGroup, experience: Experience) -> Landmark {
        // Base intermediate values.
        let base: Landmark
        switch group {
        case .chest:     base = Landmark(mev: 8,  mav: 16, mrv: 22)
        case .back:      base = Landmark(mev: 10, mav: 18, mrv: 25)
        case .shoulders: base = Landmark(mev: 8,  mav: 18, mrv: 26) // side delts tolerate volume
        case .arms:      base = Landmark(mev: 6,  mav: 14, mrv: 20)
        case .legs:      base = Landmark(mev: 8,  mav: 16, mrv: 22)
        case .core:      base = Landmark(mev: 0,  mav: 12, mrv: 18)
        }
        switch experience {
        case .beginner:
            // Beginners grow on less and recover from less; keep volumes modest.
            return Landmark(mev: max(4, base.mev - 2), mav: base.mav - 4, mrv: base.mrv - 6)
        case .intermediate:
            return base
        case .advanced:
            return Landmark(mev: base.mev + 2, mav: base.mav + 2, mrv: base.mrv + 2)
        }
    }

    /// Rep range for a movement by role and goal. Returned as (min, max) for double progression.
    static func repRange(role: ExerciseRole, goal: Goal) -> (min: Int, max: Int) {
        switch goal {
        case .strength:
            switch role {
            case .primary:   return (3, 5)
            case .secondary: return (4, 6)
            case .accessory: return (6, 10)
            case .isolation: return (8, 12)
            }
        case .powerbuilding:
            switch role {
            case .primary:   return (4, 6)
            case .secondary: return (6, 8)
            case .accessory: return (8, 12)
            case .isolation: return (10, 15)
            }
        case .hypertrophy:
            switch role {
            case .primary:   return (6, 8)
            case .secondary: return (8, 10)
            case .accessory: return (10, 15)
            case .isolation: return (12, 20)
            }
        case .fatLossRecomp:
            switch role {
            case .primary:   return (6, 10)
            case .secondary: return (8, 12)
            case .accessory: return (10, 15)
            case .isolation: return (12, 20)
            }
        case .endurance:
            switch role {
            case .primary:   return (10, 15)
            case .secondary: return (12, 18)
            case .accessory: return (15, 20)
            case .isolation: return (15, 25)
            }
        }
    }

    /// Rest in seconds by role — heavier/compound work rests longer.
    static func restSeconds(role: ExerciseRole, goal: Goal) -> Int {
        switch role {
        case .primary:   return goal == .strength ? 210 : 180
        case .secondary: return 150
        case .accessory: return 105
        case .isolation: return 75
        }
    }

    /// Default special-set treatment for a role under a goal. Rest-pause (short 15s bursts at the same
    /// load) suits time-efficient density work, so it's the pick for endurance and for fat-loss/
    /// powerbuilding accessory-isolation, where squeezing more quality reps into less time is the goal.
    static func specialSet(role: ExerciseRole, goal: Goal) -> SpecialSet {
        switch (goal, role) {
        case (.strength, .primary), (.powerbuilding, .primary):
            return .topSetBackoff
        case (.hypertrophy, .isolation), (.fatLossRecomp, .isolation):
            return .dropSet
        case (.hypertrophy, .accessory):
            return .amrapFinisher
        case (.powerbuilding, .isolation), (.fatLossRecomp, .accessory):
            return .restPause
        case (.endurance, _):
            return .restPause
        default:
            return .none
        }
    }

    /// Target RIR for a given accumulation week within a block (1-indexed).
    /// Starts easy (RIR 3) and tightens toward failure as the block progresses; the deload
    /// week is handled separately by the periodization layer.
    static func targetRIR(accumulationWeek: Int, totalAccumulationWeeks: Int) -> Double {
        guard totalAccumulationWeeks > 1 else { return 2 }
        let startRIR = 3.0
        let endRIR = 0.5
        let t = Double(accumulationWeek - 1) / Double(totalAccumulationWeeks - 1) // 0...1
        return (startRIR + (endRIR - startRIR) * t).rounded(.toNearestOrEven)
    }
}
