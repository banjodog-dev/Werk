import Foundation

/// What the athlete asked a bonus workout to work. Empty ⇒ the standard Bonus Full Body.
struct BonusRequest: Equatable, Sendable {
    var muscles: Set<Muscle> = []
    var prompt: String = ""

    var trimmedPrompt: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isEmpty: Bool { muscles.isEmpty && trimmedPrompt.isEmpty }

    /// Obvious muscle words in the prompt, most specific first; a matched phrase is removed so
    /// "rear delts" doesn't also read as "delts", nor "lower back" as "back".
    private static let keywords: [(Muscle, [String])] = [
        (.lowerBack, ["lower back", "erector"]), (.rearDelts, ["rear delt"]), (.frontDelts, ["front delt"]),
        (.sideDelts, ["side delt", "lateral delt", "delt", "shoulder"]), (.adductors, ["adductor", "inner thigh"]),
        (.calves, ["calf", "calve"]), (.glutes, ["glute", "bum", "butt"]), (.hamstrings, ["hamstring", "hammie"]),
        (.quads, ["quad", "quadricep"]), (.chest, ["chest", "pec"]), (.lats, ["lat"]), (.traps, ["trap"]),
        (.back, ["back"]), (.biceps, ["bicep"]), (.triceps, ["tricep"]), (.forearms, ["forearm", "grip"]),
        (.abs, ["ab", "abdominal", "core"])
    ]

    /// " hip thrusts please " — lowercased words, padded so whole-word checks are a `contains`.
    private static func words(_ text: String) -> String {
        " " + text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ") + " "
    }

    private static func mentions(_ phrase: String, in text: String) -> Bool {
        let p = words(phrase).dropFirst().dropLast()
        return text.contains(" \(p) ") || text.contains(" \(p)s ")
    }

    /// Muscles named in the free-text prompt.
    var promptMuscles: Set<Muscle> {
        var text = Self.words(prompt), found = Set<Muscle>()
        for (muscle, phrases) in Self.keywords {
            for phrase in phrases where Self.mentions(phrase, in: text) {
                found.insert(muscle)
                text = text.replacingOccurrences(of: " \(phrase)s ", with: " ").replacingOccurrences(of: " \(phrase) ", with: " ")
            }
        }
        return found
    }

    /// Catalog movements named in the prompt ("hip thrust", "Seated Calf Raise").
    func namedExercises(in available: [ExerciseDef]) -> [ExerciseDef] {
        let text = Self.words(prompt)
        return available.filter { def in
            Self.mentions(def.name, in: text) || Self.mentions(def.id.replacingOccurrences(of: "_", with: " "), in: text)
        }
    }
}

/// A repeatable full-body template. The first four slots preserve movement coverage;
/// the last two provide variety without adding intensity techniques or extra volume.
enum EssentialsProgramme {
    static let focusedBonusPrefix = "Bonus: "

    /// Same short, non-progressing dose for every bonus movement: RIR 3, straight sets, 10+ reps.
    private static func bonusPrescription(_ def: ExerciseDef, role: ExerciseRole, sets: Int, repMax: Int,
                                          input: TrainingInput) -> PrescriptionBlueprint {
        var p = ProgrammeFactory.makePrescription(def: def, role: role, input: input)
        p.sets = sets
        p.targetRIR = 3; p.specialSet = .none
        p.restSeconds = def.pattern == .isolation ? 90 : 120
        if def.metric == .reps {
            p.repMin = 10; p.repMax = repMax
            p.initialLoad = StrengthStandards.coldStartLoad(def: def, repRange: (p.repMin, p.repMax), input: input)
        }
        return p
    }

    private static func compoundFirst<T>(_ items: [T], _ def: (T) -> ExerciseDef) -> [T] {
        items.filter { def($0).pattern != .isolation } + items.filter { def($0).pattern == .isolation }
    }

    /// An AI plan for a focused bonus, kept only if every id is a real catalog movement the
    /// equipment allows (no dislikes, no duplicates) and every requested muscle is worked as a
    /// primary or secondary by at least one pick. Nil ⇒ build deterministically.
    static func validatedFocusPlan(_ plan: [(exerciseID: String, role: ExerciseRole)], muscles: Set<Muscle>,
                                   input: TrainingInput, catalog: ExerciseCatalog = .shared) -> [(def: ExerciseDef, role: ExerciseRole)]? {
        let available = Set(catalog.available(with: input.equipment).map(\.id))
        var seen = Set<String>()
        var out: [(def: ExerciseDef, role: ExerciseRole)] = []
        for item in plan where out.count < max(6, muscles.count) {
            guard let def = catalog.exercise(id: item.exerciseID), available.contains(def.id),
                  !input.dislikes.localizedCaseInsensitiveContains(def.name),
                  seen.insert(def.id).inserted else { continue }
            out.append((def, item.role))
        }
        let covered = muscles.allSatisfy { m in
            out.contains { $0.def.primaryMuscle == m || $0.def.secondaryMuscles.contains(m) }
        }
        return out.isEmpty || !covered ? nil : out
    }

    /// A short bonus aimed at what the athlete asked for. Uses a valid AI `plan` when given;
    /// otherwise one movement per muscle (primary mover, else secondary), topped up to about four
    /// with further primary then secondary movers, compound before isolation. Nil when nothing in
    /// the request maps to available equipment — the caller then builds the standard bonus.
    static func focusedBonus(_ request: BonusRequest, input: TrainingInput,
                             plan: [(exerciseID: String, role: ExerciseRole)]? = nil,
                             catalog: ExerciseCatalog = .shared) -> DayBlueprint? {
        var input = input
        input.essentials = true
        let available = catalog.available(with: input.equipment)
            .filter { !input.dislikes.localizedCaseInsensitiveContains($0.name) }
        // Typed-only requests borrow obvious muscle and movement names from the prompt.
        let named = request.muscles.isEmpty ? request.namedExercises(in: available) : []
        let wanted = request.muscles.isEmpty ? request.promptMuscles.union(named.map(\.primaryMuscle)) : request.muscles
        let targets = Muscle.allCases.filter(wanted.contains)

        let chosen: [(def: ExerciseDef, role: ExerciseRole)]
        if let plan, let valid = validatedFocusPlan(plan, muscles: request.muscles, input: input, catalog: catalog) {
            chosen = valid
        } else {
            var picks = named
            func pool(_ m: Muscle, primary: Bool) -> [ExerciseDef] {
                compoundFirst(available.filter { d in
                    !picks.contains { $0.id == d.id } && (primary ? d.primaryMuscle == m : d.secondaryMuscles.contains(m))
                }) { $0 }
            }
            for m in targets where !picks.contains(where: { $0.primaryMuscle == m }) {
                if let d = (pool(m, primary: true) + pool(m, primary: false)).first { picks.append(d) }
            }
            for primary in [true, false] {
                var added = true
                while picks.count < 4, added {
                    added = false
                    for m in targets where picks.count < 4 {
                        if let d = pool(m, primary: primary).first { picks.append(d); added = true }
                    }
                }
            }
            chosen = picks.map { (def: $0, role: $0.pattern == .isolation ? ExerciseRole.isolation : .secondary) }
        }
        guard !chosen.isEmpty else { return nil }
        let exercises = compoundFirst(chosen) { $0.def }.map {
            bonusPrescription($0.def, role: $0.role, sets: 2, repMax: $0.def.pattern == .isolation ? 20 : 15, input: input)
        }
        let names = targets.map(\.display)
        let label = names.isEmpty ? "Custom"
            : names.count <= 3 ? names.joined(separator: ", ") : names.prefix(2).joined(separator: ", ") + " +\(names.count - 2)"
        return DayBlueprint(name: focusedBonusPrefix + label,
                            targetMuscles: Array(Set(exercises.map(\.primaryMuscle))), exercises: exercises)
    }

    /// A small optional dose, separate from the four-day plan's redistributed weekly volume.
    static func bonus(input: TrainingInput, catalog: ExerciseCatalog = .shared) -> DayBlueprint {
        var input = input
        input.essentials = true
        let slots = [
            ["leg_press", "hack_squat", "goblet_squat", "back_squat"],
            ["machine_chest_press", "db_incline_bench", "db_bench", "bb_bench"],
            ["neutral_lat_pulldown", "lat_pulldown", "machine_row", "cable_row", "db_row"],
            ["seated_leg_curl", "lying_leg_curl", "db_rdl", "rdl"],
            ["face_pull", "reverse_pec_deck", "db_reverse_fly", "db_lateral_raise"],
            ["cable_crunch", "ab_wheel", "hanging_leg_raise", "plank"]
        ]
        let available = catalog.available(with: input.equipment)
        var used = Set<String>()
        let exercises = slots.enumerated().compactMap { index, ids -> PrescriptionBlueprint? in
            guard let def = ids.compactMap({ id in available.first { $0.id == id } }).first(where: {
                !used.contains($0.id) && !input.dislikes.localizedCaseInsensitiveContains($0.name)
            }) else { return nil }
            used.insert(def.id)
            return bonusPrescription(def, role: index < 4 ? .secondary : .isolation, sets: index < 4 ? 2 : 1,
                                     repMax: index < 4 ? 15 : 20, input: input)
        }
        return DayBlueprint(name: "Bonus Full Body", targetMuscles: Array(Set(exercises.map(\.primaryMuscle))), exercises: exercises)
    }

    static func make(input: TrainingInput, catalog: ExerciseCatalog = .shared) -> ProgrammeBlueprint {
        var input = input
        input.essentials = true
        input.goal = .hypertrophy
        let fourDays = input.daysPerWeek == 4
        let squat = ["back_squat", "hack_squat", "goblet_squat"]
        let bench = ["bb_bench", "db_bench", "machine_chest_press"]
        let row = ["machine_row", "cable_row", "db_row", "bb_row"]
        let curl = ["seated_leg_curl", "lying_leg_curl", "db_rdl", "rdl"]
        let hinge = ["rdl", "db_rdl", "back_extension", "seated_leg_curl"]
        let incline = ["db_incline_bench", "bb_incline_bench", "incline_machine_press", "machine_chest_press"]
        let pull = ["lat_pulldown", "neutral_lat_pulldown", "pullup", "cable_row", "db_row"]
        let legs = ["leg_press", "hack_squat", "goblet_squat", "back_squat"]
        let lateral = ["cable_lateral_raise", "machine_lateral_raise", "db_lateral_raise"]
        let triceps = ["overhead_ext", "skullcrusher", "triceps_pushdown"]
        let rear = ["reverse_pec_deck", "face_pull", "db_reverse_fly"]
        let biceps = ["incline_curl", "preacher_curl", "hammer_curl", "cable_curl"]
        let shoulder = ["arnold_press", "db_shoulder_press", "machine_shoulder_press", "bb_ohp"]
        let core = ["cable_crunch", "ab_wheel", "hanging_leg_raise", "plank"]
        var templates = [
            [squat, bench, row, curl, lateral, triceps],
            [hinge, incline, pull, legs, rear, biceps],
            [["hack_squat", "front_squat", "goblet_squat", "back_squat"],
             ["db_bench", "bb_bench", "machine_chest_press"], row, curl, shoulder, core]
        ]
        if fourDays { templates.append([legs, incline, pull, curl, lateral, ["standing_calf_raise", "seated_calf_raise", "leg_press_calf_raise"]]) }
        let available = catalog.available(with: input.equipment)
        var days: [DayBlueprint] = []
        for (index, slots) in templates.enumerated() {
            var used = Set<String>()
            var exercises: [PrescriptionBlueprint] = []
            for (slotIndex, ids) in slots.enumerated() {
                var options = ids.compactMap { id in available.first { $0.id == id } }
                if slotIndex >= 4, input.exerciseRotation != .keepFamiliar {
                    options.sort { !input.previousExerciseIDs.contains($0.id) && input.previousExerciseIDs.contains($1.id) }
                }
                // Exact named dislikes also work offline. Other limitations are reviewed in the
                // exercise preview; arbitrary medical prose is never interpreted as a diagnosis.
                options.removeAll { used.contains($0.id) || input.dislikes.localizedCaseInsensitiveContains($0.name) }
                guard let def = options.first else { continue }
                used.insert(def.id)
                let role: ExerciseRole = slotIndex < 4 ? (slotIndex == 0 ? .primary : .secondary) : .isolation
                var p = ProgrammeFactory.makePrescription(def: def, role: role, input: input)
                p.sets = fourDays ? (slotIndex == (index == 3 ? 1 : 0) ? 3 : 2) : (slotIndex < 4 ? 3 : 2)
                if def.metric == .reps {
                    p.repMin = slotIndex < 4 ? (def.pattern == .isolation ? 10 : 6) : 10
                    p.repMax = slotIndex < 4 ? (def.pattern == .isolation ? 15 : 10) : 15
                    if def.primaryMuscle == .sideDelts || def.primaryMuscle == .rearDelts { p.repMin = 12; p.repMax = 20 }
                    p.initialLoad = StrengthStandards.coldStartLoad(def: def, repRange: (p.repMin, p.repMax), input: input)
                }
                p.restSeconds = def.pattern == .isolation ? 90 : (slotIndex == 0 ? 180 : 120)
                exercises.append(p)
            }
            days.append(DayBlueprint(name: "Full Body \(Array("ABCD")[index])",
                                     targetMuscles: Array(Set(exercises.map(\.primaryMuscle))), exercises: exercises))
        }
        return ProgrammeBlueprint(title: "Werk Essentials", goal: .hypertrophy, split: .fullBody,
                                  totalWeeks: 8, accumulationWeeks: 8, daysPerWeek: days.count,
                                  units: input.units, includeWarmups: input.includeWarmups,
                                  days: days, essentials: true)
    }
}
