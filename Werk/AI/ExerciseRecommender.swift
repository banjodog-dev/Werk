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
    }

    /// Turn a free-text exercise name into catalog-shaped attributes so the engine can prescribe it.
    func classifyCustom(name: String, input: TrainingInput) async -> ExerciseDef? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let endpoint = APIKeyProvider.endpoint, let def = try? await aiClassify(endpoint: endpoint, name: trimmed) {
            return def
        }
        // Fallback (no key / offline): a generic loaded accessory — but recognise the common isometric
        // holds by name so "plank" doesn't ask for reps even without the AI.
        let lower = trimmed.lowercased()
        let isHold = ["plank", "hold", "hang", "wall sit", "l-sit", "l sit", "hollow", "carry", "isometric"]
            .contains { lower.contains($0) }
        if isHold {
            return ExerciseDef(id: customID(trimmed), name: trimmed, primaryMuscle: .abs,
                               secondaryMuscles: [], equipment: [.bodyweight],
                               pattern: .isolation, unilateral: false, loadIncrementKg: 0,
                               loadMode: .bodyweight, bodyweightFactor: 0.6, metric: .duration)
        }
        return ExerciseDef(id: customID(trimmed), name: trimmed, primaryMuscle: .chest,
                           secondaryMuscles: [], equipment: [.dumbbell],
                           pattern: .isolation, unilateral: false, loadIncrementKg: input.units == .lb ? 2.5 : 2.0,
                           loadMode: .total, bodyweightFactor: 1)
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
                "pattern": ["type": "string", "enum": MovementPattern.allCases.map(\.rawValue)],
                "equipment": ["type": "array", "items": ["type": "string", "enum": Equipment.allCases.map(\.rawValue)]],
                "loadIncrementKg": ["type": "number"],
                "metric": ["type": "string", "enum": SetMetric.allCases.map(\.rawValue)]
            ],
            "required": ["primaryMuscle", "pattern", "equipment", "loadIncrementKg", "metric"]
        ]
        let tool = ToolSpec(name: "classify_exercise", description: "Classify a custom exercise.", inputSchema: schema)
        let r: AICustom = try await AnthropicClient(endpoint: endpoint)
            .generate(system: system, userPrompt: user, tool: tool, as: AICustom.self)
        let equip = r.equipment.compactMap(Equipment.init(rawValue:))
        let resolvedEquip = equip.isEmpty ? [.dumbbell] : equip
        let pattern = MovementPattern(rawValue: r.pattern) ?? .isolation
        let inc = max(0, r.loadIncrementKg)
        let mode = ExerciseDef.derivedLoadMode(equipment: resolvedEquip, loadIncrementKg: inc)
        let metric = SetMetric(rawValue: r.metric ?? "") ?? .reps
        return ExerciseDef(
            id: customID(name),
            name: name,
            primaryMuscle: Muscle(rawValue: r.primaryMuscle) ?? .chest,
            secondaryMuscles: [],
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
