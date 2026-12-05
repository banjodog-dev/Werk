import Foundation

/// Designs a short, optional focused bonus session with Claude: pick exercises from the catalog
/// for the muscles (and free-text wishes) the athlete chose. Returns nil when there's no endpoint
/// or the call fails/doesn't validate — the caller then builds the session deterministically.
struct BonusDesigner {
    let catalog: ExerciseCatalog
    init(catalog: ExerciseCatalog = .shared) { self.catalog = catalog }

    private struct AIItem: Decodable { let exerciseID: String; let role: String }
    private struct AIDesign: Decodable { let exercises: [AIItem] }

    /// An ordered list of (exerciseID, role) to pass to `WorkoutService.makeEssentialsBonus(plan:)`.
    func plan(request: BonusRequest, input: TrainingInput) async -> [(exerciseID: String, role: ExerciseRole)]? {
        guard let endpoint = APIKeyProvider.endpoint, !request.isEmpty else { return nil }

        let muscles = Muscle.allCases.filter(request.muscles.contains)
        let available = catalog.available(with: input.equipment).filter { def in
            !input.dislikes.localizedCaseInsensitiveContains(def.name)
                && (muscles.isEmpty || muscles.contains(def.primaryMuscle) || def.secondaryMuscles.contains(where: muscles.contains))
        }
        guard !available.isEmpty else { return nil }

        let menu = available.map { def in
            let also = def.secondaryMuscles.isEmpty ? "" : "; also \(def.secondaryMuscles.map(\.rawValue).joined(separator: ", "))"
            return "\(def.id): \(def.name) [\(def.primaryMuscle.rawValue)\(also); \(def.pattern.rawValue)]"
        }.joined(separator: "\n")

        let system = """
        You are an expert strength & hypertrophy coach designing ONE short, OPTIONAL bonus session \
        that sits outside the athlete's main programme. Select exercises from the provided catalog \
        ONLY (use exact ids). Focus on what the athlete asked for, choosing movements that train \
        those muscles directly as the primary mover (e.g. calf raises for calves; hip thrust, glute \
        drive or kickback for glutes), compound-before-isolation, no duplicates. Keep it brief: \
        about 4–6 exercises, at least one per requested muscle. Assign each exercise a role: \
        primary, secondary, accessory, or isolation. Do NOT specify sets, reps or loads — those are \
        computed downstream.
        """
        let user = """
        \(muscles.isEmpty ? "" : "Muscles to work: \(muscles.map(\.rawValue).joined(separator: ", ")).\n")\
        \(request.trimmedPrompt.isEmpty ? "" : "Athlete's request: \"\(request.trimmedPrompt)\"\n")\
        Equipment available: \(input.equipment.map(\.display).sorted().joined(separator: ", ")).
        Produce about 4–6 exercises, most important first. Each must reference a catalog id below.

        Catalog (id: name [primary muscle; also secondary muscles; pattern]):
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
        let tool = ToolSpec(name: "submit_bonus_session", description: "Submit the bonus session.", inputSchema: schema)
        guard let design = try? await AnthropicClient(endpoint: endpoint)
            .generate(system: system, userPrompt: user, tool: tool, as: AIDesign.self) else { return nil }

        // Validate against the catalog + equipment, dedup, and check every requested muscle is covered.
        let plan = design.exercises.map { (exerciseID: $0.exerciseID, role: ExerciseRole(rawValue: $0.role) ?? .accessory) }
        return EssentialsProgramme.validatedFocusPlan(plan, muscles: request.muscles, input: input, catalog: catalog)?
            .map { (exerciseID: $0.def.id, role: $0.role) }
    }
}
