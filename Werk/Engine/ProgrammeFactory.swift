import Foundation

// MARK: - Value-type blueprint produced by the factory and mapped into SwiftData by the app.

struct ProgrammeBlueprint: Sendable {
    var title: String
    var goal: Goal
    var split: SplitType
    var totalWeeks: Int
    var accumulationWeeks: Int
    var daysPerWeek: Int
    var units: Units
    var includeWarmups: Bool
    var days: [DayBlueprint]
    var essentials: Bool = false
}

struct DayBlueprint: Sendable {
    var name: String
    var targetMuscles: [Muscle]
    var exercises: [PrescriptionBlueprint]
}

struct PrescriptionBlueprint: Sendable {
    var exerciseID: String
    var exerciseName: String
    var primaryMuscle: Muscle
    var secondaryMuscles: [Muscle] = []   // indirect volume, carried through to the set logs
    var role: ExerciseRole
    var sets: Int
    var repMin: Int
    var repMax: Int
    var targetRIR: Double
    var restSeconds: Int
    var specialSet: SpecialSet
    var progressionRule: ProgressionRule
    var loadIncrement: Double
    var initialLoad: Double          // displayed number (already backed out via loadMode)
    var loadMode: LoadMode
    var bodyweightFactor: Double
    var loadEstimated: Bool          // seeded from standards (no history) → calibrate after week 1
    var loadSource: PrescriptionLoadSource
    var unitCount: Int               // implements sharing the entered weight (2 = per-hand dumbbells)
    var unilateral: Bool             // trained one side at a time (reps are per-side)
    var metric: SetMetric = .reps    // reps, or a timed hold (repMin/repMax are then SECONDS)
}

// MARK: - Split definitions

enum DayKind: Sendable {
    case fullBodyA, fullBodyB, fullBodyC
    case upper, lower
    case push, pull, legs

    var muscles: [Muscle] {
        switch self {
        case .fullBodyA, .fullBodyB, .fullBodyC:
            return [.quads, .chest, .back, .sideDelts, .biceps, .hamstrings]
        case .upper: return [.chest, .back, .lats, .frontDelts, .sideDelts, .biceps, .triceps, .rearDelts]
        case .lower: return [.quads, .hamstrings, .glutes, .calves, .abs]
        case .push: return [.chest, .frontDelts, .sideDelts, .triceps]
        case .pull: return [.back, .lats, .rearDelts, .biceps, .traps]
        case .legs: return [.quads, .hamstrings, .glutes, .calves]
        }
    }
}

/// An ordered "slot" the factory tries to fill — by priority, so trimming to fit session length
/// drops the least important work first.
struct Slot: Sendable {
    let muscle: Muscle
    let role: ExerciseRole
    let preferredPattern: MovementPattern?
    init(_ m: Muscle, _ r: ExerciseRole, _ p: MovementPattern? = nil) {
        muscle = m; role = r; preferredPattern = p
    }
}

enum SplitLibrary {

    /// Choose a split from days/week and experience, returning the ordered day kinds.
    static func days(for daysPerWeek: Int, experience: Experience) -> (SplitType, [DayKind]) {
        switch daysPerWeek {
        case ...2: return (.fullBody, [.fullBodyA, .fullBodyB])
        case 3:    return (.fullBody, [.fullBodyA, .fullBodyB, .fullBodyC])
        case 4:    return (.upperLower, [.upper, .lower, .upper, .lower])
        case 5:    return (.pplPlus, [.push, .pull, .legs, .upper, .lower])
        default:   return (.pushPullLegs, [.push, .pull, .legs, .push, .pull, .legs]) // 6+
        }
    }

    /// Ordered slots for a day kind (high → low priority).
    static func slots(for kind: DayKind) -> [Slot] {
        switch kind {
        case .push:
            return [Slot(.chest, .primary, .horizontalPush), Slot(.frontDelts, .secondary, .verticalPush),
                    Slot(.chest, .accessory, .horizontalPush), Slot(.triceps, .accessory),
                    Slot(.sideDelts, .isolation), Slot(.triceps, .isolation),
                    Slot(.chest, .isolation), Slot(.sideDelts, .isolation)]
        case .pull:
            return [Slot(.back, .primary, .horizontalPull), Slot(.lats, .secondary, .verticalPull),
                    Slot(.back, .accessory, .horizontalPull), Slot(.biceps, .accessory),
                    Slot(.rearDelts, .isolation), Slot(.biceps, .isolation),
                    Slot(.traps, .isolation), Slot(.rearDelts, .isolation)]
        case .legs:
            return [Slot(.quads, .primary, .squat), Slot(.hamstrings, .secondary, .hinge),
                    Slot(.quads, .accessory, .squat), Slot(.hamstrings, .accessory, .isolation),
                    Slot(.glutes, .accessory, .hinge), Slot(.quads, .isolation),
                    Slot(.calves, .isolation), Slot(.abs, .isolation)]
        case .upper:
            return [Slot(.chest, .primary, .horizontalPush), Slot(.back, .primary, .horizontalPull),
                    Slot(.frontDelts, .secondary, .verticalPush), Slot(.lats, .secondary, .verticalPull),
                    Slot(.sideDelts, .isolation), Slot(.biceps, .isolation),
                    Slot(.triceps, .isolation), Slot(.rearDelts, .isolation)]
        case .lower:
            return [Slot(.quads, .primary, .squat), Slot(.hamstrings, .secondary, .hinge),
                    Slot(.quads, .accessory, .squat), Slot(.hamstrings, .accessory, .isolation),
                    Slot(.glutes, .accessory, .hinge), Slot(.calves, .isolation),
                    Slot(.abs, .isolation), Slot(.quads, .isolation)]
        case .fullBodyA:
            return [Slot(.quads, .primary, .squat), Slot(.chest, .primary, .horizontalPush),
                    Slot(.back, .primary, .horizontalPull), Slot(.sideDelts, .isolation),
                    Slot(.biceps, .isolation), Slot(.calves, .isolation)]
        case .fullBodyB:
            return [Slot(.hamstrings, .primary, .hinge), Slot(.frontDelts, .primary, .verticalPush),
                    Slot(.lats, .primary, .verticalPull), Slot(.quads, .accessory, .squat),
                    Slot(.triceps, .isolation), Slot(.abs, .isolation)]
        case .fullBodyC:
            return [Slot(.quads, .primary, .squat), Slot(.chest, .primary, .horizontalPush),
                    Slot(.back, .primary, .horizontalPull), Slot(.rearDelts, .isolation),
                    Slot(.biceps, .isolation), Slot(.calves, .isolation)]
        }
    }
}

// MARK: - Factory

enum ProgrammeFactory {

    static func make(input: TrainingInput, catalog: ExerciseCatalog = .shared) -> ProgrammeBlueprint {
        if input.essentials { return EssentialsProgramme.make(input: input, catalog: catalog) }
        let (split, dayKinds) = SplitLibrary.days(for: input.daysPerWeek, experience: input.experience)
        let exercisesPerSession = exerciseBudget(minutes: input.sessionMinutes)
        let equipment = input.equipment

        // Track usage across the week so A/B days vary their exercise picks.
        var weeklyUsage: [String: Int] = [:]
        let dayNames = DayNaming.displayNames(for: dayKinds)

        var days: [DayBlueprint] = []
        for (i, kind) in dayKinds.enumerated() {
            let slots = Array(SplitLibrary.slots(for: kind).prefix(exercisesPerSession))
            var usedInDay = Set<String>()
            var exercises: [PrescriptionBlueprint] = []

            for slot in slots {
                guard let def = pick(slot: slot, input: input, catalog: catalog,
                                     usedInDay: usedInDay, weeklyUsage: weeklyUsage) else { continue }
                usedInDay.insert(def.id)
                weeklyUsage[def.id, default: 0] += 1
                exercises.append(makePrescription(def: def, role: slot.role, input: input))
            }

            days.append(DayBlueprint(
                name: dayNames[i],
                targetMuscles: kind.muscles,
                exercises: exercises
            ))
        }

        return ProgrammeBlueprint(
            title: "\(input.goal.display) · \(split.display)",
            goal: input.goal,
            split: split,
            totalWeeks: 12,
            accumulationWeeks: 5,
            daysPerWeek: days.count,   // the real schedule length (may differ from the request at edge inputs)
            units: input.units,
            includeWarmups: input.includeWarmups,
            days: days
        )
    }

    // ~10 productive minutes per exercise incl. warmups/rest; clamp to a sane band.
    // (60 min → 6 exercises; tuned up from 11 after sessions were finishing early.)
    static func exerciseBudget(minutes: Int) -> Int {
        max(4, min(9, minutes / 10))
    }

    /// Pick the best catalog exercise for a slot, avoiding repeats within the day and preferring
    /// movements used least so far this week (variety across A/B sessions).
    private static func pick(slot: Slot, input: TrainingInput, catalog: ExerciseCatalog,
                             usedInDay: Set<String>, weeklyUsage: [String: Int]) -> ExerciseDef? {
        let candidates = catalog.candidates(for: slot.muscle, equipment: input.equipment)
            .filter { !usedInDay.contains($0.id) }
        guard !candidates.isEmpty else { return nil }

        func score(_ def: ExerciseDef) -> (Int, Int, Int, Int) {
            // 1) pattern match, 2) compound-ness vs requested role, 3) requested continuity/variety,
            // 4) least-used this week.
            let patternMatch = (slot.preferredPattern == nil || def.pattern == slot.preferredPattern) ? 0 : 1
            let wantsCompound = slot.role == .primary || slot.role == .secondary
            let isCompound = def.pattern != .isolation
            let roleMatch = (wantsCompound == isCompound) ? 0 : 1
            let wasInPrevious = input.previousExerciseIDs.contains(def.id)
            let rotation: Int
            if input.previousExerciseIDs.isEmpty {
                rotation = 0
            } else {
                switch input.exerciseRotation {
                case .keepFamiliar:
                    rotation = wasInPrevious ? 0 : 1
                case .refreshAccessories:
                    rotation = wantsCompound ? (wasInPrevious ? 0 : 1) : (wasInPrevious ? 1 : 0)
                case .maximumVariety:
                    rotation = wasInPrevious ? 1 : 0
                }
            }
            let usage = weeklyUsage[def.id, default: 0]
            return (patternMatch, roleMatch, rotation, usage)
        }
        return candidates.min { score($0) < score($1) }
    }

    /// Enforce the requested rotation on an AI proposal. The prompt normally gets this right, but
    /// applying the same rule locally makes the preference deterministic when a fresh, equivalent
    /// catalog movement exists.
    static func rotatedExercise(_ proposed: ExerciseDef, role: ExerciseRole, input: TrainingInput,
                                catalog: ExerciseCatalog, usedInDay: Set<String>,
                                weeklyUsage: [String: Int]) -> ExerciseDef {
        guard input.previousExerciseIDs.contains(proposed.id) else { return proposed }
        let shouldRotate: Bool
        switch input.exerciseRotation {
        case .keepFamiliar: shouldRotate = false
        case .refreshAccessories: shouldRotate = role == .accessory || role == .isolation
        case .maximumVariety: shouldRotate = true
        }
        guard shouldRotate else { return proposed }

        let wantsCompound = role == .primary || role == .secondary
        let alternatives = catalog.candidates(for: proposed.primaryMuscle, equipment: input.equipment)
            .filter {
                $0.id != proposed.id && !input.previousExerciseIDs.contains($0.id)
                    && !usedInDay.contains($0.id)
            }
        guard !alternatives.isEmpty else { return proposed }

        func score(_ def: ExerciseDef) -> (Int, Int, Int) {
            let pattern = def.pattern == proposed.pattern ? 0 : 1
            let isCompound = def.pattern != .isolation
            let roleMatch = wantsCompound == isCompound ? 0 : 1
            return (pattern, roleMatch, weeklyUsage[def.id, default: 0])
        }
        return alternatives.min { score($0) < score($1) } ?? proposed
    }

    /// Build a full prescription for a chosen exercise + role. Shared by the rules-based split
    /// builder and the AI designer so the prescription science lives in exactly one place.
    static func makePrescription(def: ExerciseDef, role: ExerciseRole, input: TrainingInput) -> PrescriptionBlueprint {
        let goal = input.goal
        let timed = def.metric == .duration
        // A timed hold's "reps" are seconds: a fixed hold-time range, climbing to the ceiling then
        // (if loaded) adding weight. Intensity clusters (drop/rest-pause/top-set) don't apply to a
        // hold, so it's always straight sets.
        let range = timed ? (min: 20, max: 60) : VolumeLandmarks.repRange(role: role, goal: goal)
        let special = (timed || input.essentials) ? SpecialSet.none : VolumeLandmarks.specialSet(role: role, goal: goal)
        let rest = VolumeLandmarks.restSeconds(role: role, goal: goal)
        let sets = input.essentials ? (role == .primary || role == .secondary ? 3 : 2) : setCount(role: role, experience: input.experience)
        let increment = loadIncrement(def: def, units: input.units)
        let rule: ProgressionRule = def.loadIncrementKg == 0 ? .repsOnly : .doubleProgression
        // Cold-start seed: a strength-standards estimate computed in total/effective load and backed
        // out to the displayed number via LoadMode. Biased low and flagged so week 1 calibrates. A
        // timed hold has no strength standard, so it seeds at bodyweight/no-load and the athlete adds
        // any weight themselves.
        let initial = timed ? 0 : StrengthStandards.coldStartLoad(def: def, repRange: range, input: input)

        return PrescriptionBlueprint(
            exerciseID: def.id,
            exerciseName: def.name,
            primaryMuscle: def.primaryMuscle,
            secondaryMuscles: def.secondaryMuscles,
            role: role,
            sets: sets,
            repMin: range.min,
            repMax: range.max,
            targetRIR: input.essentials ? 2 : 3,                      // week 1 starts submaximal; engine tightens it
            restSeconds: rest,
            specialSet: special,
            progressionRule: rule,
            loadIncrement: increment,
            initialLoad: initial,
            loadMode: def.loadMode,
            bodyweightFactor: def.bodyweightFactor,
            loadEstimated: initial > 0,         // bodyweight-only seeds need no calibration
            loadSource: initial > 0 ? .coldStartEstimate : .bodyweight,
            unitCount: def.unitCount,
            unilateral: def.unilateral,
            metric: def.metric
        )
    }

    private static func setCount(role: ExerciseRole, experience: Experience) -> Int {
        let base: Int
        switch role {
        case .primary: base = 4
        case .secondary: base = 3
        case .accessory: base = 3
        case .isolation: base = 3
        }
        return experience == .beginner ? max(2, base - 1) : base
    }

    static func loadIncrement(def: ExerciseDef, units: Units) -> Double {
        if def.loadIncrementKg == 0 { return 0 }
        switch units {
        case .kg: return def.loadIncrementKg
        case .lb: return def.loadIncrementKg <= 1.25 ? 2.5 : 5.0
        }
    }

}

// MARK: - Day naming

/// Display titles for template days. `DayKind` stringifies as its case name ("fullBodyA"); that once
/// leaked into the AI prompt, came back as the day's `name` and showed on the Today card. Every
/// generated title goes through here, and stored raw keys are repaired with `sanitized`.
enum DayNaming {
    private static let titles: [(key: String, title: String)] = [
        ("fullbody", "Full Body"), ("upper", "Upper"), ("lower", "Lower"),
        ("push", "Push"), ("pull", "Pull"), ("legs", "Legs")
    ]
    private static let fullBody = "Full Body"

    /// "Full Body A/B/C" carry their own letter; a repeated kind is lettered from its second
    /// occurrence ("Upper", "Upper B").
    static func displayName(_ kind: DayKind, occurrence: Int) -> String {
        switch kind {
        case .fullBodyA: return "\(fullBody) A"
        case .fullBodyB: return "\(fullBody) B"
        case .fullBodyC: return "\(fullBody) C"
        case .upper: return lettered("Upper", occurrence)
        case .lower: return lettered("Lower", occurrence)
        case .push: return lettered("Push", occurrence)
        case .pull: return lettered("Pull", occurrence)
        case .legs: return lettered("Legs", occurrence)
        }
    }

    static func displayNames(for kinds: [DayKind]) -> [String] {
        kinds.indices.map { i in
            displayName(kinds[i], occurrence: kinds[...i].filter { $0 == kinds[i] }.count)
        }
    }

    /// A template key rather than a title: no spaces, names a day kind, and not already title case
    /// ("fullBodyA", "upper", "full_body_b", "UPPER" — never "Push" or "Full Body A").
    static func isRawKey(_ name: String) -> Bool {
        guard let first = name.first, !name.contains(where: \.isWhitespace), parse(name) != nil else { return false }
        let titleCase = first.isUppercase && name.dropFirst().allSatisfy(\.isLowercase)
        return !titleCase
    }

    /// Replace raw keys with display titles, leaving real titles untouched. Repeats are lettered
    /// against every earlier day of the same kind, so ["upper", "lower", "upper"] reads
    /// "Upper, Lower, Upper B" like the built-in factory.
    static func sanitized(_ names: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return names.map { name in
            guard let parsed = parse(name) else { return name }
            seen[parsed.title, default: 0] += 1
            guard isRawKey(name) else { return name }
            let occurrence = seen[parsed.title] ?? 1
            if parsed.title == fullBody { return "\(fullBody) \(parsed.letter ?? letter(occurrence))" }
            return lettered(parsed.title, occurrence)
        }
    }

    static func sanitized(_ name: String) -> String { sanitized([name])[0] }

    /// The day kind's title ("Upper" for "upper" or "Upper B"), for matching a raw session name to
    /// its repaired day.
    static func kindTitle(_ name: String) -> String? { parse(name)?.title }

    /// "fullBodyA" → ("Full Body", "A"); "Upper B" → ("Upper", "B"); "Strength A" → nil.
    private static func parse(_ name: String) -> (title: String, letter: String?)? {
        let squashed = name.lowercased().filter(\.isLetter)
        for (key, title) in titles where squashed.hasPrefix(key) {
            let rest = squashed.dropFirst(key.count)
            if rest.isEmpty { return (title, nil) }
            if rest.count == 1, let c = rest.first, "abcdefgh".contains(c) { return (title, c.uppercased()) }
        }
        return nil
    }

    private static func lettered(_ title: String, _ occurrence: Int) -> String {
        occurrence > 1 ? "\(title) \(letter(occurrence))" : title
    }

    private static func letter(_ n: Int) -> String {
        let scalars = "ABCDEFGH"
        let idx = max(0, min(scalars.count - 1, n - 1))
        return String(Array(scalars)[idx])
    }
}
