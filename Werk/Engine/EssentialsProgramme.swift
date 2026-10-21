import Foundation

/// A repeatable full-body template. The first four slots preserve movement coverage;
/// the last two provide variety without adding intensity techniques or extra volume.
enum EssentialsProgramme {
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
            var p = ProgrammeFactory.makePrescription(def: def, role: index < 4 ? .secondary : .isolation, input: input)
            p.sets = index < 4 ? 2 : 1
            p.targetRIR = 3; p.specialSet = .none
            p.restSeconds = def.pattern == .isolation ? 90 : 120
            if def.metric == .reps {
                p.repMin = 10; p.repMax = index < 4 ? 15 : 20
                p.initialLoad = StrengthStandards.coldStartLoad(def: def, repRange: (p.repMin, p.repMax), input: input)
            }
            return p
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
