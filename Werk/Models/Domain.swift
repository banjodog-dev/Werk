import Foundation

// MARK: - Core domain enums
// Shared by both the SwiftData @Model layer and the pure-Swift engine so there is a
// single source of truth for the vocabulary of the app.

enum Goal: String, Codable, CaseIterable, Identifiable, Sendable {
    case strength, hypertrophy, powerbuilding, fatLossRecomp, endurance
    var id: String { rawValue }
    var display: String {
        switch self {
        case .strength: return "Strength"
        case .hypertrophy: return "Hypertrophy"
        case .powerbuilding: return "Powerbuilding"
        case .fatLossRecomp: return "Fat loss / recomp"
        case .endurance: return "Muscular endurance"
        }
    }
    /// Plain-language explanation shown in onboarding's info sheet.
    var definition: String {
        switch self {
        case .strength:
            return "Get as strong as possible. Heavy loads and low reps (≈3–6), longer rests, and top-set + back-off work on the main lifts."
        case .hypertrophy:
            return "Build muscle size. Moderate loads in the 6–15 rep range, higher total volume, shorter rests, and intensity techniques on isolation work."
        case .powerbuilding:
            return "Strength and size together. Heavy compound lifts paired with higher-rep accessories — a middle ground between the two."
        case .fatLossRecomp:
            return "Hold onto (or build) muscle while leaning out. Moderate reps with higher training density to keep the stimulus high on lower fuel."
        case .endurance:
            return "Train muscular stamina. Lighter loads, high reps (≈15–25) and short rests to build work capacity and resistance to fatigue."
        }
    }
}

enum Experience: String, Codable, CaseIterable, Identifiable, Sendable {
    case beginner, intermediate, advanced
    var id: String { rawValue }
    var display: String { rawValue.capitalized }
}

/// Biological sex, used only to pick the right column of the strength-standards table when seeding
/// cold-start loads. Strength-to-bodyweight ratios differ enough between sexes (~30%+ on upper-body
/// lifts) that ignoring it produces badly mis-scaled first prescriptions.
enum BiologicalSex: String, Codable, CaseIterable, Identifiable, Sendable {
    case male, female
    var id: String { rawValue }
    var display: String { rawValue.capitalized }
}

/// How much continuity the athlete wants when a programme is redesigned. A goal change should not
/// silently randomise productive lifts, while a redesign prompted by boredom needs an explicit way
/// to ask for genuinely different movements.
enum ExerciseRotation: String, Codable, CaseIterable, Identifiable, Sendable {
    case keepFamiliar, refreshAccessories, maximumVariety

    var id: String { rawValue }
    var display: String {
        switch self {
        case .keepFamiliar: return "Keep familiar"
        case .refreshAccessories: return "Refresh accessories"
        case .maximumVariety: return "Maximum variety"
        }
    }
    var definition: String {
        switch self {
        case .keepFamiliar:
            return "Keep successful movements where they still fit the new schedule."
        case .refreshAccessories:
            return "Keep the main lifts, but rotate accessory and isolation work."
        case .maximumVariety:
            return "Prefer fresh variations throughout while preserving the same movement patterns."
        }
    }
}

/// Why a prescription currently carries its load. `legacyUnknown` is the additive migration
/// default for rows created before this distinction existed; it is the only state eligible for the
/// old swap-repair pass. New cold-start estimates must never be mistaken for legacy broken swaps.
enum PrescriptionLoadSource: String, Codable, Sendable {
    case legacyUnknown
    case coldStartEstimate
    case historySeed
    case resetEstimate
    case demonstrated
    case userAdjusted
    case bodyweight
}

/// How an exercise's *displayed* load number relates to the total effective resistance the working
/// muscles actually move. The strength model always computes targets in total/effective load and
/// converts to the displayed number via this enum as the LAST step — the single guard against the
/// "+35 kg on dips" class of bug (where a number that is really bodyweight+35 gets shown as +35
/// and then prescribed as if 35 were the whole load).
enum LoadMode: String, Codable, CaseIterable, Sendable {
    case total       // displayed == external resistance (barbell, machine, cable). effective = displayed
    case added       // bodyweight movement loaded with extra weight (weighted dip / pull-up). effective = bw·factor + displayed
    case assisted    // bodyweight movement with assistance removed (assisted machine / bands). effective = bw·factor − displayed
    case bodyweight  // pure bodyweight, no external load. effective = bw·factor

    /// Real resistance the muscles work against, given a displayed number.
    /// `factor` is the share of bodyweight that counts as load for this movement (≈1 for a dip,
    /// ≈0.5 for a split squat) — see `ExerciseDef.bodyweightFactor`.
    func effectiveLoad(displayed: Double, bodyweight: Double, factor: Double) -> Double {
        let base = bodyweight * factor
        switch self {
        case .total:      return max(0, displayed)
        case .added:      return base + max(0, displayed)
        case .assisted:   return max(0, base - max(0, displayed))
        case .bodyweight: return base
        }
    }

    /// Inverse of `effectiveLoad`: the displayed number that yields `effective` total resistance.
    /// May be negative (target below bodyweight for an `added` movement) — callers clamp or fall back.
    func displayed(forEffective effective: Double, bodyweight: Double, factor: Double) -> Double {
        let base = bodyweight * factor
        switch self {
        case .total:      return effective
        case .added:      return effective - base
        case .assisted:   return base - effective
        case .bodyweight: return 0
        }
    }
}

enum Equipment: String, Codable, CaseIterable, Identifiable, Sendable {
    case barbell, dumbbell, machine, cable, smithMachine, kettlebell, bands, bodyweight, pullupBar, dipStation
    var id: String { rawValue }
    var display: String {
        switch self {
        case .smithMachine: return "Smith machine"
        case .pullupBar: return "Pull-up bar"
        case .dipStation: return "Dip station"
        default: return rawValue.capitalized
        }
    }
}

enum Muscle: String, Codable, CaseIterable, Identifiable, Sendable {
    case chest, back, lats, traps, frontDelts, sideDelts, rearDelts
    case biceps, triceps, forearms
    case quads, hamstrings, glutes, calves, adductors
    case abs, lowerBack
    var id: String { rawValue }
    var display: String {
        switch self {
        case .frontDelts: return "Front delts"
        case .sideDelts: return "Side delts"
        case .rearDelts: return "Rear delts"
        case .lowerBack: return "Lower back"
        default: return rawValue.capitalized
        }
    }
    /// Coarse grouping used for weekly volume accounting and split balance.
    var group: MuscleGroup {
        switch self {
        case .chest: return .chest
        case .back, .lats, .traps: return .back
        case .frontDelts, .sideDelts, .rearDelts: return .shoulders
        case .biceps, .triceps, .forearms: return .arms
        case .quads, .hamstrings, .glutes, .calves, .adductors: return .legs
        case .abs, .lowerBack: return .core
        }
    }
}

extension Muscle {
    /// SwiftData (and therefore CloudKit) cannot store `[Muscle]` directly, so multi-muscle
    /// attribution is persisted as `[String]` of raw values — the same idiom already in the schema
    /// for `TrainingDay.targetMusclesRaw` and `TrainingProfile.equipmentRaw`.
    /// Unknown raw values are dropped rather than throwing, so a list written by a newer build
    /// degrades gracefully on an older one.
    static func encodeList(_ muscles: [Muscle]) -> [String] {
        muscles.map(\.rawValue)
    }

    static func decodeList(_ raw: [String]) -> [Muscle] {
        raw.compactMap(Muscle.init(rawValue:))
    }
}

enum MuscleGroup: String, Codable, CaseIterable, Sendable {
    case chest, back, shoulders, arms, legs, core
}

enum MovementPattern: String, Codable, CaseIterable, Sendable {
    case squat, hinge, horizontalPush, verticalPush, horizontalPull, verticalPull, lunge, carry, isolation
}

/// The job an exercise does in a session — drives rep range, special-set choice and progression.
enum ExerciseRole: String, Codable, CaseIterable, Sendable {
    case primary      // big compound, heaviest, lowest reps
    case secondary    // supporting compound
    case accessory    // smaller compound / loaded isolation
    case isolation     // single-joint, highest reps, finisher territory
}

enum SpecialSet: String, Codable, CaseIterable, Sendable {
    case none
    case topSetBackoff   // one heavy top set, then lighter backoff sets (strength primaries)
    case backoff          // straight sets where last sets are an intentional backoff
    case dropSet
    case myoReps
    case restPause
    case amrapFinisher    // last set taken to technical failure
    var display: String {
        switch self {
        case .none: return "Straight sets"
        case .topSetBackoff: return "Top set + backoff"
        case .backoff: return "Backoff sets"
        case .dropSet: return "Drop set"
        case .myoReps: return "Myo-reps"
        case .restPause: return "Rest-pause"
        case .amrapFinisher: return "AMRAP finisher"
        }
    }
}

enum ProgressionRule: String, Codable, CaseIterable, Sendable {
    case doubleProgression   // progress reps to ceiling, then add load and reset (default)
    case loadOnly            // add load each successful week, fixed reps
    case repsOnly            // add reps only (e.g. bodyweight movements)
}

/// What a set's working target is measured in. Most lifts are `reps`; an isometric hold (plank, dead
/// hang, wall sit, weighted carry-for-time) is `duration` — the target and the logged value are
/// SECONDS, carried in the same rep fields (repMin/repMax/currentRepTarget on the prescription,
/// prescribedReps/actualReps on the set) to keep the change additive. Progression climbs the hold
/// time (in `durationStepSeconds` jumps) up to the ceiling, then — for a loaded hold — adds weight,
/// exactly like double progression on reps. Load still applies, so a weighted plank works.
enum SetMetric: String, Codable, CaseIterable, Sendable {
    case reps, duration
    /// Seconds added per successful progression for a timed hold (reps use +1; holds climb faster).
    var durationStepSeconds: Int { 5 }
}

enum Units: String, Codable, CaseIterable, Identifiable, Sendable {
    case kg, lb
    var id: String { rawValue }
    var display: String { rawValue.uppercased() }
    /// Smallest practical load jump for accessory/isolation work in this unit.
    var smallIncrement: Double { self == .kg ? 1.25 : 2.5 }
    /// Typical jump for a barbell compound.
    var barbellIncrement: Double { self == .kg ? 2.5 : 5.0 }
}

/// Sendable value snapshot of a TrainingProfile, used at the engine/AI boundary so non-Sendable
/// SwiftData models never cross actor boundaries.
struct TrainingInput: Sendable {
    var goal: Goal
    var experience: Experience
    var daysPerWeek: Int
    var sessionMinutes: Int
    var units: Units
    var bodyweight: Double
    var equipment: Set<Equipment>
    var injuries: String
    var likes: String
    var dislikes: String
    var includeWarmups: Bool = true
    var sex: BiologicalSex = .male   // drives the strength-standards column for cold-start loads
    var exerciseRotation: ExerciseRotation = .refreshAccessories
    /// Generation-only context. Persist the preference above, not this snapshot of an old plan.
    var previousExerciseIDs: Set<String> = []
    var essentials: Bool = false
}

enum SplitType: String, Codable, CaseIterable, Sendable {
    case fullBody, upperLower, pushPullLegs, pplPlus, arnold, bro, custom
    var display: String {
        switch self {
        case .fullBody: return "Full Body"
        case .upperLower: return "Upper / Lower"
        case .pushPullLegs: return "Push / Pull / Legs"
        case .pplPlus: return "PPL + Upper/Lower"
        case .arnold: return "Arnold"
        case .bro: return "Bro split"
        case .custom: return "Custom"
        }
    }
}
