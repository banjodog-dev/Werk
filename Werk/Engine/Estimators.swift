import Foundation

/// Strength estimation and plate-math helpers. Pure functions, no state.
enum Estimators {

    /// Estimated 1-rep-max. Averages Epley and Brzycki, which disagree slightly and are each
    /// biased in opposite directions; the mean is a reasonable practical estimate.
    /// Reps are the *clean* reps performed; RIR is added back so a set left in the tank still
    /// reflects true capacity.
    nonisolated static func e1RM(load: Double, reps: Int, rir: Double = 0) -> Double {
        guard load > 0, reps > 0 else { return 0 }
        let effectiveReps = Double(reps) + max(0, rir)
        let epley = load * (1.0 + effectiveReps / 30.0)
        let brzycki = load * (36.0 / (37.0 - min(effectiveReps, 36.0)))
        return (epley + brzycki) / 2.0
    }

    /// Inverse: the load predicted to allow `reps` clean reps given an e1RM.
    static func loadFor(e1RM: Double, reps: Int) -> Double {
        guard e1RM > 0, reps > 0 else { return 0 }
        let r = Double(reps)
        let epleyLoad = e1RM / (1.0 + r / 30.0)
        let brzyckiLoad = e1RM * (37.0 - r) / 36.0
        return (epleyLoad + brzyckiLoad) / 2.0
    }

    /// Round a target load to something actually loadable on the bar/stack.
    /// `increment` is the smallest change available for that movement & unit.
    static func round(_ load: Double, to increment: Double) -> Double {
        guard increment > 0 else { return load }
        return (load / increment).rounded() * increment
    }
}

// MARK: - Cold-start strength standards

/// Bodyweight-multiple strength standards, used ONLY to seed a cold start (an exercise with no
/// logged history). Once real sets exist, progression is driven entirely off logged performance —
/// the engine never re-consults this table.
///
/// Each value is an estimated **1RM ÷ bodyweight**, expressed as *total effective* load. For
/// bodyweight-loaded lifts (dips, pull-ups) that means the multiple includes bodyweight itself
/// (so it is ≥ 1), and the `LoadMode` back-out is what turns it into the displayed "+X kg". This is
/// the single editable table — retune here, not at call sites.
///
/// Multiples approximate widely published population standards: StrengthLevel.com lifter data and
/// the ExRx.net / Lon Kilgore strength-standards tables. They are deliberately mid-conservative;
/// `coldStartBias` then shades the seed low so week 1 calibrates rather than buries the user.
enum StrengthStandards {

    /// Canonical lift the table is keyed by. A catalog movement maps to one of these, then a
    /// per-variant scale accounts for easier/harder versions of the same pattern.
    enum Lift: String {
        case squat, legPress, hinge, benchPress, dip, overheadPress, pushup, row, pulldown, pullup, lunge, isolation
    }

    /// 1RM ÷ bodyweight by [beginner, intermediate, advanced]. `m` = male, `f` = female.
    private struct Std { let m: [Double]; let f: [Double] }

    private static let table: [Lift: Std] = [
        .squat:        Std(m: [1.00, 1.50, 2.00], f: [0.70, 1.10, 1.50]),
        .legPress:     Std(m: [2.00, 3.00, 4.00], f: [1.50, 2.30, 3.20]),
        .hinge:        Std(m: [1.25, 1.90, 2.50], f: [0.90, 1.40, 2.00]),   // conventional deadlift
        .benchPress:   Std(m: [0.75, 1.10, 1.50], f: [0.40, 0.60, 0.90]),
        .dip:          Std(m: [1.00, 1.30, 1.65], f: [0.80, 1.05, 1.35]),   // total incl. bodyweight
        .overheadPress:Std(m: [0.45, 0.65, 0.90], f: [0.25, 0.40, 0.60]),
        .pushup:       Std(m: [0.55, 0.70, 0.95], f: [0.45, 0.55, 0.75]),   // total incl. bodyweight
        .row:          Std(m: [0.70, 1.00, 1.35], f: [0.45, 0.65, 0.95]),
        .pulldown:     Std(m: [0.70, 1.00, 1.30], f: [0.45, 0.65, 0.90]),
        .pullup:       Std(m: [1.00, 1.30, 1.60], f: [0.80, 1.05, 1.30]),   // total incl. bodyweight
        .lunge:        Std(m: [0.60, 0.90, 1.20], f: [0.45, 0.70, 0.95]),   // total incl. bodyweight
        .isolation:    Std(m: [0.15, 0.25, 0.35], f: [0.10, 0.18, 0.28]),
    ]

    /// Shade the cold-start seed below the table estimate so an over-guess can't bury the first
    /// session — the user climbs from a slightly-light week 1 instead of grinding a bad number.
    static let coldStartBias = 0.90

    private static func expIndex(_ e: Experience) -> Int {
        switch e { case .beginner: return 0; case .intermediate: return 1; case .advanced: return 2 }
    }

    /// Estimated 1RM as a multiple of bodyweight for a lift, sex and experience level.
    static func oneRMMultiple(_ lift: Lift, sex: BiologicalSex, experience: Experience) -> Double {
        let std = table[lift] ?? table[.isolation]!
        let row = sex == .male ? std.m : std.f
        return row[expIndex(experience)]
    }

    /// Map a catalog movement to its canonical lift. Named lifts win; otherwise fall back on the
    /// movement pattern + load mode (a `verticalPull` you can load with a belt is a pull-up; one you
    /// can't is a pulldown).
    static func lift(for def: ExerciseDef) -> Lift {
        switch def.id {
        case "leg_press", "leg_press_calf_raise", "hack_squat": return .legPress
        case "dips":                                            return .dip
        case "pushup":                                          return .pushup
        case "pullup", "chinup":                                return .pullup
        default: break
        }
        switch def.pattern {
        case .squat:          return .squat
        case .hinge:          return .hinge
        case .horizontalPush: return def.loadMode == .total ? .benchPress : .pushup
        case .verticalPush:   return .overheadPress
        case .horizontalPull: return .row
        case .verticalPull:   return def.loadMode == .total ? .pulldown : .pullup
        case .lunge:          return .lunge
        case .carry:          return .hinge
        case .isolation:      return .isolation
        }
    }

    /// Scale for easier/harder variants of the same canonical lift, relative to the barbell standard
    /// (1.0). Keeps an incline press from being prescribed like a flat bench, etc.
    static func variantScale(for def: ExerciseDef) -> Double {
        let id = def.id
        if id.contains("incline") { return 0.82 }
        if id.contains("front")   { return 0.85 }
        if id.contains("romanian") || id.contains("rdl") || id == "back_extension" { return 0.80 }
        if id == "cgbp" || id.contains("close_grip") { return 0.90 }
        if id == "pendlay_row" { return 0.90 }
        // A goblet squat is capped by what you can hold at the chest, not by leg strength — far below
        // a back squat. Without this it inherits the full squat standard and prescribes absurd loads.
        if id == "goblet_squat" { return 0.45 }
        // A single-arm "total"-loaded lift (one-arm dumbbell row) trains one side with one implement,
        // so the per-hand load is ~half the canonical two-limb barbell standard it maps to.
        if def.unilateral && def.loadMode == .total { return 0.50 }
        // Equipment-based softening for non-barbell compounds (machines stabilise; dumbbells split load).
        if def.loadMode == .total {
            if def.equipment.first == .dumbbell { return 0.90 }
            if def.equipment.first == .machine || def.equipment.first == .smithMachine { return 0.95 }
        }
        return 1.0
    }

    /// Cold-start working load for one exercise, returned as the **displayed** number (already
    /// backed out via `LoadMode`) in the user's units. Always biased low; pair with a "this is an
    /// estimate" flag so the first real session recalibrates it.
    ///
    /// Pipeline (total/effective first, display last):
    /// 1. effective 1RM = bodyweight × standard-multiple × variant-scale
    /// 2. working effective load = load for the TOP of the rep range (submaximal) × coldStartBias
    /// 3. back out bodyweight via LoadMode → displayed number; clamp / fall back to bodyweight
    /// 4. round to a loadable increment
    static func coldStartLoad(def: ExerciseDef, repRange: (min: Int, max: Int), input: TrainingInput) -> Double {
        // Pure bodyweight movements carry no external number.
        if def.loadMode == .bodyweight { return 0 }

        let bwKg = input.units == .lb ? input.bodyweight / 2.20462 : input.bodyweight
        guard bwKg > 0 else { return 0 }

        let mult = oneRMMultiple(lift(for: def), sex: input.sex, experience: input.experience)
        let effective1RM = bwKg * mult * variantScale(for: def)
        guard effective1RM > 0 else { return 0 }

        // Work the TOP of the rep range so the seed is a submaximal, repeatable load.
        let calibReps = max(repRange.max, repRange.min)
        let workingEffective = Estimators.loadFor(e1RM: effective1RM, reps: calibReps) * coldStartBias

        // Convert effective → displayed as the LAST step. `displayed(forEffective:)` yields the
        // combined external load; divide by the implement count so a two-dumbbell movement shows the
        // per-hand number.
        let factor = def.bodyweightFactor
        let incKg = def.loadIncrementKg > 0 ? def.loadIncrementKg : Units.kg.smallIncrement
        let combined = def.loadMode.displayed(forEffective: workingEffective, bodyweight: bwKg, factor: factor)
        var displayedKg = combined / Double(max(1, def.unitCount))

        switch def.loadMode {
        case .added:
            // Target at or below bodyweight ⇒ no plates yet, just bodyweight.
            if displayedKg < incKg { return 0 }
        case .assisted:
            // Strong enough for full bodyweight ⇒ no assistance.
            displayedKg = max(0, displayedKg)
        case .total:
            displayedKg = max(displayedKg, incKg)   // never below one loadable step
        case .bodyweight:
            return 0
        }

        let roundedKg = Estimators.round(displayedKg, to: incKg)
        return input.units == .lb ? Estimators.round(roundedKg * 2.20462, to: 2.5) : roundedKg
    }
}
