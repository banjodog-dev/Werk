import Foundation

/// AI helpers for adding exercises on the fly: recommend a complementary movement for a session,
/// and classify a free-text custom exercise into catalog-shaped attributes. Both fall back to
/// reasonable rules when there is no API key or the call fails.
struct ExerciseRecommender {
    let catalog: ExerciseCatalog
    init(catalog: ExerciseCatalog = .shared) { self.catalog = catalog }

    // MARK: - Recommend an extra exercise for today

    struct Recommendation { let def: ExerciseDef; let role: ExerciseRole; let rationale: String }

    /// Recommend one catalog exercise to add to the current session, given what's already in it.
    func recommendAddition(input: TrainingInput,
                           dayName: String,
                           existing: [(name: String, muscle: Muscle, role: ExerciseRole)],
                           exclude: Set<String>) async -> Recommendation? {
        if let endpoint = APIKeyProvider.endpoint,
           let rec = try? await aiRecommendation(endpoint: endpoint, input: input, dayName: dayName, existing: existing, exclude: exclude) {
            return rec
        }
        return fallbackRecommendation(input: input, existing: existing, exclude: exclude)
    }

    private struct AIAddition: Decodable { let exerciseID: String; let role: String; let rationale: String }

    private func aiRecommendation(endpoint: AnthropicClient.Endpoint, input: TrainingInput, dayName: String,
                                  existing: [(name: String, muscle: Muscle, role: ExerciseRole)],
                                  exclude: Set<String>) async throws -> Recommendation? {
        let available = catalog.available(with: input.equipment).filter { !exclude.contains($0.id) }
        let menu = available.map { "\($0.id): \($0.name) [\($0.primaryMuscle.rawValue), \($0.pattern.rawValue)]" }
            .joined(separator: "\n")
        let done = existing.map { "\($0.name) (\($0.muscle.rawValue), \($0.role.rawValue))" }.joined(separator: "; ")

        let system = """
        You are an expert hypertrophy/strength coach. The athlete has extra time and wants ONE more \
        exercise to add to today's session. Pick the single best complementary movement from the \
        catalog (exact id) — favour an undertrained muscle for the day, balance, and avoid \
        duplicating what's already programmed. Assign a role: primary, secondary, accessory or \
        isolation (usually accessory or isolation for an add-on). Keep it brief.
        """
        let user = """
        Goal: \(input.goal.display); Experience: \(input.experience.display); Equipment: \
        \(input.equipment.map(\.display).sorted().joined(separator: ", ")).
        Today is "\(dayName)". Already programmed: \(done.isEmpty ? "nothing yet" : done).

        Catalog (id: name [muscle, pattern]):
        \(menu)
        """
        let schema: [String: Any] = [
            "type": "object",
            "properties": [
                "exerciseID": ["type": "string"],
                "role": ["type": "string", "enum": ["primary", "secondary", "accessory", "isolation"]],
                "rationale": ["type": "string"]
            ],
            "required": ["exerciseID", "role", "rationale"]
        ]
        let tool = ToolSpec(name: "recommend_exercise", description: "Recommend one exercise to add.", inputSchema: schema)
        let result: AIAddition = try await AnthropicClient(endpoint: endpoint)
            .generate(system: system, userPrompt: user, tool: tool, as: AIAddition.self)
        guard let def = catalog.exercise(id: result.exerciseID) else { return nil }
        return Recommendation(def: def, role: ExerciseRole(rawValue: result.role) ?? .accessory, rationale: result.rationale)
    }

    /// Rules fallback: pick a movement for the day's least-covered muscle group, equipment-aware.
    private func fallbackRecommendation(input: TrainingInput,
                                        existing: [(name: String, muscle: Muscle, role: ExerciseRole)],
                                        exclude: Set<String>) -> Recommendation? {
        let covered = Dictionary(grouping: existing, by: { $0.muscle.group }).mapValues(\.count)
        // Prefer a group already trained today (to round it out), else arms/calves as common add-ons.
        let candidateGroups: [MuscleGroup] = existing.isEmpty
            ? [.arms, .legs, .core]
            : covered.sorted { $0.value < $1.value }.map(\.key)
        for group in candidateGroups {
            let muscles = Muscle.allCases.filter { $0.group == group }
            for muscle in muscles {
                if let def = catalog.candidates(for: muscle, equipment: input.equipment)
                    .first(where: { !exclude.contains($0.id) }) {
                    return Recommendation(def: def, role: .isolation,
                                          rationale: "Rounds out your \(group.rawValue) work for today.")
                }
            }
        }
        return nil
    }

    // MARK: - Classify a free-text custom exercise

    private struct AICustom: Decodable {
        let primaryMuscle: String; let pattern: String; let equipment: [String]; let loadIncrementKg: Double
        let metric: String?   // "reps" (default) or "duration" for an isometric hold (plank, dead hang)
        let secondaryMuscles: [String]?   // indirect volume; drives the muscle heat map alongside primary
    }

    /// What classifying a typed-in exercise name produced.
    enum Classification {
        /// Attributes we trust — a bundled movement, an AI classification, or a strong rules match.
        case classified(ExerciseDef)
        /// Nothing recognised the name and there was no AI available. `draft` carries a usable
        /// scheme but its muscles are a guess, so the caller MUST have the athlete pick before
        /// adding it: that attribution is snapshotted onto every set and painted on the muscle map,
        /// and a wrong muscle drawn on the body is worse than the old silent gap.
        case needsMuscle(draft: ExerciseDef)

        /// The def to use once any required choice has been made.
        var draft: ExerciseDef {
            switch self {
            case .classified(let d), .needsMuscle(let d): return d
            }
        }
    }

    /// Turn a free-text exercise name into catalog-shaped attributes so the engine can prescribe it.
    func classifyCustom(name: String, input: TrainingInput) async -> Classification? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // A typed name that IS a bundled movement should become that movement, not a `custom:` twin.
        // "plank" is in the library (abs + lowerBack, timed) — minting `custom:plank` instead threw
        // away its muscles, its demo clip, and its shared exercise history, and left the muscle map
        // with nothing to attribute the work to. Catalog first, before spending an API call.
        if let known = catalog.named(trimmed) { return .classified(known) }

        if let endpoint = APIKeyProvider.endpoint, let def = try? await aiClassify(endpoint: endpoint, name: trimmed) {
            return .classified(def)
        }
        return fallbackClassification(name: trimmed, input: input)
    }

    /// Rebuild a draft with the muscle the athlete chose. Secondaries are left empty — a person
    /// picking one muscle from a list is a statement about the target, not about indirect volume,
    /// and inventing secondaries from a single choice would be a guess wearing a fact's clothes.
    func applying(primaryMuscle: Muscle, to draft: ExerciseDef) -> ExerciseDef {
        ExerciseDef(id: draft.id, name: draft.name, primaryMuscle: primaryMuscle,
                    secondaryMuscles: [], equipment: draft.equipment, pattern: draft.pattern,
                    unilateral: draft.unilateral, loadIncrementKg: draft.loadIncrementKg,
                    loadMode: draft.loadMode, bodyweightFactor: draft.bodyweightFactor,
                    declaredUnitCount: draft.declaredUnitCount,
                    metric: draft.metric)
    }

    /// Rules classification for when there is no API key or the call failed. Tries hardest to get
    /// the MUSCLES right, because they drive the fatigue map: an unattributed or misattributed
    /// custom exercise is exactly the bug this path used to cause (a typed "goblet squat" was
    /// classified as chest).
    ///
    /// Order: inherit from the closest catalog movement → known isometric holds → ask the athlete.
    func fallbackClassification(name: String, input: TrainingInput) -> Classification {
        let lower = name.lowercased()

        // 1. Nearest bundled movement by name-token overlap. "incline db press" → `db_incline_press`,
        //    "goblet squat" → `goblet_squat`, inheriting its real primary/secondary muscles.
        if let match = closestCatalogMatch(to: lower) {
            return .classified(ExerciseDef(id: customID(name), name: name,
                               primaryMuscle: match.primaryMuscle, secondaryMuscles: match.secondaryMuscles,
                               equipment: match.equipment, pattern: match.pattern,
                               unilateral: match.unilateral, loadIncrementKg: match.loadIncrementKg,
                               loadMode: match.loadMode, bodyweightFactor: match.bodyweightFactor,
                               metric: match.metric))
        }

        // 2. Common isometric holds, so "plank" is timed (and credited) even with no AI available.
        //    Guard first: these are all STATIC holds, and several of the keywords also appear in
        //    dynamic movements ("hanging leg raise", "hang clean", "farmer walk lunges"). Treating
        //    one of those as a timed forearm hold would be a durable mis-attribution on the map.
        let dynamic = ["raise", "clean", "snatch", "pull-up", "pullup", "row", "curl", "press",
                       "squat", "lunge", "swing", "thrust", "extension", "fly", "flye", "walk"]
        if !dynamic.contains(where: { lower.contains($0) }) {
            let holds: [(keyword: String, primary: Muscle, secondary: [Muscle],
                         equipment: [Equipment], mode: LoadMode, factor: Double, inc: Double)] = [
                ("side plank", .abs,      [.lowerBack],        [.bodyweight], .bodyweight, 0.5, 0),
                ("plank",      .abs,      [.lowerBack, .glutes], [.bodyweight], .bodyweight, 0.6, 0),
                ("hollow",     .abs,      [.quads],            [.bodyweight], .bodyweight, 0.5, 0),
                ("l-sit",      .abs,      [.quads, .triceps],  [.bodyweight], .bodyweight, 0.6, 0),
                ("l sit",      .abs,      [.quads, .triceps],  [.bodyweight], .bodyweight, 0.6, 0),
                ("wall sit",   .quads,    [.glutes],           [.bodyweight], .bodyweight, 0.5, 0),
                ("dead hang",  .forearms, [.lats, .traps],     [.pullupBar, .bodyweight], .bodyweight, 1.0, 0),
                ("bar hang",   .forearms, [.lats, .traps],     [.pullupBar, .bodyweight], .bodyweight, 1.0, 0),
                // A carry is LOADED — mirror the catalog's `farmer_carry` rather than inventing a
                // bodyweight version, or the weight actually carried would never reach the map.
                ("carry",      .forearms, [.traps, .abs],      [.dumbbell],   .total,      1.0, 2),
                ("hold",       .abs,      [],                  [.bodyweight], .bodyweight, 0.5, 0),
                ("isometric",  .abs,      [],                  [.bodyweight], .bodyweight, 0.5, 0),
            ]
            if let hold = holds.first(where: { lower.contains($0.keyword) }) {
                return .classified(ExerciseDef(id: customID(name), name: name, primaryMuscle: hold.primary,
                                   secondaryMuscles: hold.secondary, equipment: hold.equipment,
                                   pattern: .isolation, unilateral: false, loadIncrementKg: hold.inc,
                                   loadMode: hold.mode, bodyweightFactor: hold.factor, metric: .duration))
            }
        }

        // 3. Nothing recognised it. The scheme below is a fine default, but the MUSCLE is not
        //    guessable — and it is about to be written onto every set and drawn on the body map.
        //    Hand it back for the athlete to pick rather than inventing an attribution.
        let draft = ExerciseDef(id: customID(name), name: name, primaryMuscle: .chest,
                                secondaryMuscles: [], equipment: fallbackEquipment(for: name),
                                pattern: .isolation, unilateral: false,
                                loadIncrementKg: input.units == .lb ? 2.5 : 2.0,
                                loadMode: .total, bodyweightFactor: 1)
        return .needsMuscle(draft: draft)
    }

    /// Equipment words in a typed name are stronger evidence than the generic dumbbell fallback.
    /// In particular, an EZ bar is a single barbell-shaped implement, never a pair logged per hand.
    private func fallbackEquipment(for name: String) -> [Equipment] {
        let key = ExerciseCatalog.nameKey(name)
        if key.contains("ezbar") || key.contains("barbell") { return [.barbell] }
        return [.dumbbell]
    }

    /// Best bundled movement for a typed name, by shared significant word. Deliberately strict —
    /// inheriting the WRONG movement's muscles is worse than falling through to the keyword rules,
    /// so a match needs either a full-name containment or two overlapping significant tokens.
    private func closestCatalogMatch(to lower: String) -> ExerciseDef? {
        // Equipment/filler words carry no signal about which muscle is worked.
        let noise: Set<String> = ["the", "a", "with", "and", "machine", "cable", "barbell", "dumbbell",
                                  "db", "bb", "kettlebell", "kb", "smith", "band", "bands", "weighted",
                                  "seated", "standing", "single", "one", "arm", "leg", "grip", "bar"]
        func tokens(_ s: String) -> Set<String> {
            Set(s.lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init)
                .filter { $0.count > 2 && !noise.contains($0) })
        }
        let want = tokens(lower)
        guard !want.isEmpty else { return nil }

        var best: (def: ExerciseDef, score: Int)?
        for def in catalog.all {
            let defName = def.name.lowercased()
            let overlap = tokens(def.name).intersection(want).count
            // Containment ("plank hold" typed, catalog "Plank") is the strongest signal — but only
            // for a distinctive name. Without the length floor, short entries like "Dip" or "Row"
            // would swallow unrelated text ("rowing machine" → Barbell Row).
            let contained = defName.count >= 5 && lower.contains(defName)
            let score = contained ? overlap + 3 : overlap
            guard score >= 2, score > (best?.score ?? 1) else { continue }
            best = (def, score)
        }
        return best?.def
    }

    private func aiClassify(endpoint: AnthropicClient.Endpoint, name: String) async throws -> ExerciseDef? {
        let muscles = Muscle.allCases.map(\.rawValue).joined(separator: ", ")
        let patterns = MovementPattern.allCases.map(\.rawValue).joined(separator: ", ")
        let equipment = Equipment.allCases.map(\.rawValue).joined(separator: ", ")
        let system = """
        Classify a strength-training exercise into structured attributes. Choose the single best \
        primaryMuscle and movement pattern, the equipment it typically uses, and a sensible weight \
        increment in kg (2.5 for cable stacks and most barbell/machine lifts, 2 for dumbbells, \
        5 for big lower-body compounds).

        Set metric to "duration" for an ISOMETRIC HOLD whose working effort is timed rather than \
        counted in reps — a plank, side plank, dead hang, wall sit, L-sit, hollow hold, or a \
        carry/hold for time. Use "reps" for everything else. A held exercise can still be loaded \
        (weighted plank), so give it a normal loadIncrementKg; use 0 only for a pure-bodyweight move.

        secondaryMuscles lists the muscles that do MEANINGFUL supporting work but are not the \
        target — they receive half credit in the athlete's muscle-fatigue map, so getting them \
        right matters. Include only genuine contributors, typically 1-3 (a bench press: frontDelts \
        and triceps; a barbell row: lats, biceps, rearDelts; a standard plank: lowerBack and \
        glutes). Return an empty list for a true single-joint isolation such as a leg extension. \
        Never repeat primaryMuscle in the list, and never pad it with muscles that are merely \
        stabilising isometrically at a trivial intensity.
        """
        let user = """
        Exercise: "\(name)".
        primaryMuscle options: \(muscles)
        pattern options: \(patterns)
        equipment options: \(equipment)
        """
        let schema: [String: Any] = [
            "type": "object",
            "properties": [
                "primaryMuscle": ["type": "string", "enum": Muscle.allCases.map(\.rawValue)],
                "secondaryMuscles": ["type": "array",
                                     "items": ["type": "string", "enum": Muscle.allCases.map(\.rawValue)]],
                "pattern": ["type": "string", "enum": MovementPattern.allCases.map(\.rawValue)],
                "equipment": ["type": "array", "items": ["type": "string", "enum": Equipment.allCases.map(\.rawValue)]],
                "loadIncrementKg": ["type": "number"],
                "metric": ["type": "string", "enum": SetMetric.allCases.map(\.rawValue)]
            ],
            "required": ["primaryMuscle", "secondaryMuscles", "pattern", "equipment", "loadIncrementKg", "metric"]
        ]
        let tool = ToolSpec(name: "classify_exercise", description: "Classify a custom exercise.", inputSchema: schema)
        let r: AICustom = try await AnthropicClient(endpoint: endpoint)
            .generate(system: system, userPrompt: user, tool: tool, as: AICustom.self)
        let equip = r.equipment.compactMap(Equipment.init(rawValue:))
        // Do not let a model classification override explicit hardware in the athlete's own name.
        let namedEquipment = fallbackEquipment(for: name)
        let explicitlyNamesBar = namedEquipment.first == .barbell
        let resolvedEquip = explicitlyNamesBar ? namedEquipment : (equip.isEmpty ? namedEquipment : equip)
        let pattern = MovementPattern(rawValue: r.pattern) ?? .isolation
        let inc = max(0, r.loadIncrementKg)
        let mode = ExerciseDef.derivedLoadMode(equipment: resolvedEquip, loadIncrementKg: inc)
        let metric = SetMetric(rawValue: r.metric ?? "") ?? .reps
        let primary = Muscle(rawValue: r.primaryMuscle) ?? .chest
        // Drop anything unrecognised, the primary echoed back, and duplicates — the heat map credits
        // each listed muscle 0.5, so a repeat would silently double-count it.
        var seen: Set<Muscle> = [primary]
        let secondary = (r.secondaryMuscles ?? []).compactMap(Muscle.init(rawValue:)).filter { seen.insert($0).inserted }
        return ExerciseDef(
            id: customID(name),
            name: name,
            primaryMuscle: primary,
            secondaryMuscles: secondary,
            equipment: resolvedEquip,
            pattern: pattern,
            unilateral: false,
            loadIncrementKg: inc,
            loadMode: mode,
            bodyweightFactor: ExerciseDef.defaultBodyweightFactor(pattern: pattern, mode: mode, unilateral: false),
            metric: metric
        )
    }

    private func customID(_ name: String) -> String {
        "custom:" + name.lowercased().replacingOccurrences(of: " ", with: "_")
    }
}
