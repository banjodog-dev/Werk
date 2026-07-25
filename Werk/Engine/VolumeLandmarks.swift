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

// MARK: - Muscle fatigue model

/// Turns logged sets into per-muscle *effective sets* — the same currency `VolumeLandmarks.weekly`
/// is expressed in — and models how that stimulus decays as the muscle recovers. Pure value math,
/// deliberately free of SwiftData and SwiftUI so it can be unit tested directly (the muscle heat
/// map is a view over this, not the owner of it).
///
/// THE UNIT INVARIANT: a credit is a number of *sets*, never tonnage. A hard working set at a
/// normal load is 1.0, and load/effort modulate around that within a bounded range. Switching the
/// currency to load × reps would make every MEV/MAV/MRV band meaningless (a 100 kg × 8 bench would
/// score 800 against a chest MEV of 8), so any change here must preserve the unit.
enum MuscleFatigue {

    /// Indirect volume credited to a movement's supporting muscles — a row is roughly half a curl
    /// for the biceps. Flat rather than per-exercise so a catalog movement and an AI-classified
    /// custom one with the same muscles heat identically.
    static let secondaryShare = 0.5

    /// Ceiling on a single set's credit, so no one set can dominate the map.
    static let maxCredit = 1.75

    /// The hold that counts as one working set. A timed isometric carries SECONDS in its rep field.
    static let referenceHoldSeconds = 45.0

    /// Credit one completed working set contributes to its PRIMARY muscle, in effective-set units.
    /// Secondary muscles get this × `secondaryShare`.
    ///
    /// Note a normal rep set taken at the app's default target RIR of 2 returns exactly 1.0 — the
    /// same flat credit the map used before load-awareness — so existing histories do not shift.
    /// Only sets left well short of failure, and timed holds, move off 1.0.
    static func setCredit(metric: SetMetric, loadMode: LoadMode, reps: Int, rir: Double,
                          effectiveLoad: Double, bodyweightBaseLoad: Double) -> Double {
        // Only an ASSISTED movement can legitimately end up with no resistance (the assistance
        // cancels bodyweight). Deliberately NOT a blanket `effectiveLoad > 0` gate: a `.bodyweight`
        // row logged before bodyweight was snapshotted reports 0 for want of data, and dropping
        // those would quietly delete real history from the map.
        if loadMode == .assisted, effectiveLoad <= 0 { return 0 }

        switch metric {
        case .reps:
            return min(max(effortFactor(rir: rir) * repsWorkFactor(reps: reps), 0), maxCredit)
        case .duration:
            // Effort is deliberately NOT applied to a hold. Its intensity is already expressed by
            // time under tension, and its RIR is stamped from the prescription rather than chosen
            // by the athlete (a timed set row has no RIR control) — so folding RIR in would make a
            // travel hold outscore the same hold in a normal week for no physical reason.
            let work = holdWorkFactor(seconds: reps, loadMode: loadMode, effectiveLoad: effectiveLoad,
                                      bodyweightBaseLoad: bodyweightBaseLoad)
            return min(max(work, 0), maxCredit)
        }
    }

    /// Proximity to failure — the best-supported per-set stimulus modulator. RIR ≤ 2 is a genuinely
    /// hard set; past that the stimulus per set falls off. Floored so a sandbagged set still counts
    /// for something (it was still work, and it still costs recovery).
    static func effortFactor(rir: Double) -> Double {
        min(max(1.0 - 0.10 * max(0, rir - 2), 0.5), 1.0)
    }

    /// Reps in any productive range are one set: a heavy triple is a full set of tension, and a set
    /// of 20 is a full set of metabolic work. Only very high, necessarily-light rep counts taper.
    static func repsWorkFactor(reps: Int) -> Double {
        guard reps > 0 else { return 0 }
        guard reps > 30 else { return 1.0 }
        return max(0.7, 1.0 - 0.01 * Double(reps - 30))
    }

    /// A timed hold, scored from seconds held and how loaded the hold was. Time scales linearly
    /// against `referenceHoldSeconds` and is clamped at both ends, so neither a token 5-second rep
    /// nor a five-minute grind distorts the map.
    static func holdWorkFactor(seconds: Int, loadMode: LoadMode,
                               effectiveLoad: Double, bodyweightBaseLoad: Double) -> Double {
        guard seconds > 0 else { return 0 }
        let time = min(max(Double(seconds) / referenceHoldSeconds, 0.3), 1.5)
        return time * holdIntensity(loadMode: loadMode, effectiveLoad: effectiveLoad,
                                    bodyweightBaseLoad: bodyweightBaseLoad)
    }

    /// How loaded a hold was, relative to the pure-bodyweight version of itself — 1.0 unweighted,
    /// above 1 with a plate on your back. Expressed as a ratio rather than as kilos so a plank
    /// stays comparable to a set of curls instead of multiplying seconds by weight.
    ///
    /// This is only meaningful when bodyweight IS the resistance. For a `.total` hold — a loaded
    /// carry, e.g. `farmer_carry` — `bodyweightFactor` is an unused sentinel of 1, so dividing by
    /// bodyweight would compare the dumbbells against the athlete's mass and make credit FALL as
    /// the weight rises. Those score on time alone.
    static func holdIntensity(loadMode: LoadMode, effectiveLoad: Double, bodyweightBaseLoad: Double) -> Double {
        switch loadMode {
        case .total:
            return 1.0
        case .bodyweight, .added, .assisted:
            // No bodyweight snapshot (an old row) ⇒ no baseline to compare against; treat as unweighted.
            guard bodyweightBaseLoad > 0 else { return 1.0 }
            return min(max(effectiveLoad / bodyweightBaseLoad, 0.5), 1.5)
        }
    }

    /// How fast a group's trained volume cools, as the half-life (hours) of the decay weight.
    /// Roughly half the classic 48–72 h SRA window — big groups carry fatigue longer than
    /// arms/core. Display tuning, not physiology gospel: retune here if the map feels too hot.
    static func recoveryHalfLifeHours(_ group: MuscleGroup) -> Double {
        switch group {
        case .legs: return 26
        case .back: return 24
        case .chest: return 22
        case .shoulders: return 18
        case .arms: return 16
        case .core: return 14
        }
    }

    /// Recovery weight for a credit earned `ageHours` ago.
    static func decay(ageHours: Double, group: MuscleGroup) -> Double {
        exp2(-max(0, ageHours) / recoveryHalfLifeHours(group))
    }

    /// What fraction of a weekly set count survives the decay at steady state, i.e. the expected
    /// decayed sum when that volume is spread evenly over the trailing week: (τ/T)(1 − e^(−T/τ))
    /// with τ = halfLife/ln2 and T = one week. Scaling the MEV/MAV/MRV bands by this keeps their
    /// meaning — an athlete training a muscle at MAV all week still reads "on target".
    static func steadyStateScale(_ group: MuscleGroup) -> Double {
        let tau = recoveryHalfLifeHours(group) / log(2.0)
        let week = 7.0 * 24.0
        return (tau / week) * (1 - exp(-week / tau))
    }

    /// A muscle's typical share of its group's weekly direct volume in a balanced split — used to
    /// scale the per-GROUP landmarks down to per-muscle bands (lats carry most back work, forearms
    /// are mostly indirect, …). Shares within a group sum to 1. Rough but honest: judged against
    /// the whole group landmark instead, every muscle would read permanently undertrained.
    static func share(_ muscle: Muscle) -> Double {
        switch muscle {
        case .chest: return 1.0
        case .lats: return 0.45
        case .back: return 0.35
        case .traps: return 0.20
        case .sideDelts: return 0.40
        case .frontDelts: return 0.30
        case .rearDelts: return 0.30
        case .biceps: return 0.40
        case .triceps: return 0.45
        case .forearms: return 0.15
        case .quads: return 0.30
        case .hamstrings: return 0.25
        case .glutes: return 0.25
        case .calves: return 0.12
        case .adductors: return 0.08
        case .abs: return 0.65
        case .lowerBack: return 0.35
        }
    }

    /// Per-muscle MEV/MAV/MRV in decayed-credit space: the group landmark apportioned by `share`
    /// and rescaled by `steadyStateScale` so the bands mean the same thing under decay.
    static func bands(for muscle: Muscle, experience: Experience) -> (mev: Double, mav: Double, mrv: Double) {
        let lm = VolumeLandmarks.weekly(for: muscle.group, experience: experience)
        let s = share(muscle) * steadyStateScale(muscle.group)
        return (Double(lm.mev) * s, Double(lm.mav) * s, Double(lm.mrv) * s)
    }
}
