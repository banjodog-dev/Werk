import Foundation

/// Designs a single limited-gym "travel" session with Claude: pick exercises from the catalog,
/// constrained to the available equipment and the session's target muscles, on a maintenance brief.
/// Returns nil when there's no endpoint or the call fails/!validates — the caller then builds the
/// session deterministically (offline-safe).
struct TravelDesigner {
    let catalog: ExerciseCatalog
    init(catalog: ExerciseCatalog = .shared) { self.catalog = catalog }

    private struct AIItem: Decodable { let exerciseID: String; let role: String }
    private struct AIDesign: Decodable { let exercises: [AIItem] }

    /// An ordered list of (exerciseID, role) to pass to `WorkoutService.makeTravelSession(plan:)`.
    func plan(slots: [TravelSlot], equipment: Set<Equipment>, minutes: Int,
              input: TrainingInput) async -> [(exerciseID: String, role: ExerciseRole)]? {
        guard let endpoint = APIKeyProvider.endpoint, !slots.isEmpty, !equipment.isEmpty else { return nil }

        let targetMuscles = orderedUniqueMuscles(slots)
        let available = catalog.available(with: equipment).filter { targetMuscles.contains($0.primaryMuscle) }
        guard !available.isEmpty else { return nil }

        let want = max(1, min(ProgrammeFactory.exerciseBudget(minutes: minutes), slots.count))
        let menu = available.map { "\($0.id): \($0.name) [\($0.primaryMuscle.rawValue), \($0.pattern.rawValue)]" }
            .joined(separator: "\n")
        let muscleList = targetMuscles.map(\.rawValue).joined(separator: ", ")
        let usual = slots.compactMap(\.preferred).compactMap { catalog.exercise(id: $0)?.name }

        let system = """
        You are an expert strength & hypertrophy coach designing ONE short MAINTENANCE session for an \
        athlete training in a limited gym (e.g. a hotel). Select exercises from the provided catalog \
        ONLY (use exact ids). The goal is to maintain, not progress: cover the listed muscles \
        efficiently with the available equipment, compound-before-isolation, no duplicates. Loads will \
        be light, so favour movements that train well at higher reps. Assign each exercise a role: \
        primary, secondary, accessory, or isolation. Do NOT specify sets, reps or loads — those are \
        computed downstream.
        """
        let user = """
        Target muscles (priority order): \(muscleList).
        Equipment available: \(equipment.map(\.display).sorted().joined(separator: ", ")).
        \(usual.isEmpty ? "" : "Normally trains here: \(usual.joined(separator: ", ")) — keep the equivalent if the equipment allows.\n")\
        Produce about \(want) exercises, most important first. Each must reference a catalog id below.

        Catalog (id: name [muscle, pattern]):
        \(menu)
        """

        let schema: [String: Any] = [
            "type": "object",
            "properties": [
                "exercises": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "exerciseID": ["type": "string"],
                            "role": ["type": "string", "enum": ["primary", "secondary", "accessory", "isolation"]]
                        ],
                        "required": ["exerciseID", "role"]
                    ]
                ]
            ],
            "required": ["exercises"]
        ]
        let tool = ToolSpec(name: "submit_travel_session", description: "Submit the limited-gym session.", inputSchema: schema)
        guard let design = try? await AnthropicClient(endpoint: endpoint)
            .generate(system: system, userPrompt: user, tool: tool, as: AIDesign.self) else { return nil }

        // Validate against the catalog + equipment, dedup, cap to the budget.
        var seen = Set<String>()
        var result: [(exerciseID: String, role: ExerciseRole)] = []
        for item in design.exercises where result.count < want {
            guard let def = catalog.exercise(id: item.exerciseID),
                  def.equipment.contains(where: { equipment.contains($0) }),
                  !seen.contains(def.id) else { continue }
            seen.insert(def.id)
            result.append((def.id, ExerciseRole(rawValue: item.role) ?? .accessory))
        }
        return result.isEmpty ? nil : result
    }

    private func orderedUniqueMuscles(_ slots: [TravelSlot]) -> [Muscle] {
        var seen = Set<Muscle>()
        var out: [Muscle] = []
        for s in slots where !seen.contains(s.muscle) { seen.insert(s.muscle); out.append(s.muscle) }
        return out
    }
}
