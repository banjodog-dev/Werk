import Foundation

/// Decoded AI design: a split into days, each an ordered list of catalog exercises + roles.
/// Deliberately minimal — the LLM chooses the *creative* structure; the deterministic engine
/// supplies every number (sets/reps/RIR/special sets/loads/progression).
struct AIDesign: Decodable {
    struct Day: Decodable {
        let name: String
        let exercises: [Item]
    }
    struct Item: Decodable {
        let exerciseID: String
        let role: String   // primary | secondary | accessory | isolation
    }
    let title: String
    let split: String
    let days: [Day]
}

/// Produces a ProgrammeBlueprint, preferring Claude for exercise selection and falling back to
/// the deterministic factory if there is no key, no network, or an invalid response.
struct ProgrammeDesigner {
    let catalog: ExerciseCatalog

    init(catalog: ExerciseCatalog = .shared) { self.catalog = catalog }

    enum Source { case ai, fallback(reason: String) }

    func design(input: TrainingInput) async -> (ProgrammeBlueprint, Source) {
        if input.essentials {
            return (ProgrammeFactory.make(input: input, catalog: catalog), .fallback(reason: "Essentials · foundational lifts with accessory variety."))
        }
        guard let endpoint = APIKeyProvider.endpoint else {
            return (ProgrammeFactory.make(input: input, catalog: catalog), .fallback(reason: "AI isn't configured — using built-in best-practice template."))
        }
        do {
            let design = try await requestDesign(input: input, endpoint: endpoint)
            if let blueprint = map(design, input: input) {
                return (blueprint, .ai)
            }
            return (ProgrammeFactory.make(input: input, catalog: catalog), .fallback(reason: "AI plan didn't validate — used built-in template."))
        } catch {
            return (ProgrammeFactory.make(input: input, catalog: catalog), .fallback(reason: "AI unavailable (\(error.localizedDescription)) — used built-in template."))
        }
    }

    // MARK: - AI request

    private func requestDesign(input: TrainingInput, endpoint: AnthropicClient.Endpoint) async throws -> AIDesign {
        let client = AnthropicClient(endpoint: endpoint)
        let available = catalog.available(with: input.equipment)
        let menu = available.map { "\($0.id): \($0.name) [\($0.primaryMuscle.rawValue), \($0.pattern.rawValue)]" }
            .joined(separator: "\n")

        let (split, dayKinds) = SplitLibrary.days(for: input.daysPerWeek, experience: input.experience)
        let perSession = ProgrammeFactory.exerciseBudget(minutes: input.sessionMinutes)
        let previous = input.previousExerciseIDs.sorted()
        let rotationInstruction: String = {
            switch input.exerciseRotation {
            case .keepFamiliar:
                return "Keep successful exercises from the previous programme when they fit the new structure."
            case .refreshAccessories:
                return "Keep suitable foundational lifts, but replace previous accessory and isolation exercises whenever a sound equivalent is available."
            case .maximumVariety:
                return "Prefer exercises not used in the previous programme throughout, including close compound variations, while preserving the required movement patterns."
            }
        }()

        let system = """
        You are an expert strength & hypertrophy coach. Design a weekly training split by \
        selecting exercises from the provided catalog ONLY (use exact ids). Respect the athlete's \
        equipment, injuries and preferences. Prioritise ~2x weekly frequency per muscle, balanced \
        antagonists, compound-before-isolation ordering, and the target exercise count per session. \
        Assign each exercise a role: primary (heaviest compound), secondary (supporting compound), \
        accessory (smaller compound/loaded isolation), isolation (single-joint). Do NOT specify \
        sets, reps, loads or RIR — those are computed downstream.

        Programming style — keep it interesting without sacrificing results. Anchor each session on \
        the proven foundational lifts for the primary/secondary roles (squat, hinge, bench, row, \
        overhead press and their close variants) — these stay. For the accessory and isolation \
        roles, deliberately favour the more engaging and less generic options the catalog offers: \
        rotate movement variations and implements (dumbbell, cable, machine, unilateral, different \
        angles) across the week rather than defaulting to the most obvious pick, and avoid repeating \
        the same exercise on multiple days when a fresh equivalent exists. Aim for variety that a \
        seasoned lifter would find fresh and motivating, while every choice still earns its place.
        """

        let user = """
        Athlete profile:
        - Goal: \(input.goal.display)
        - Experience: \(input.experience.display)
        - Days/week: \(input.daysPerWeek) (suggested structure: \(split.display) = \(DayNaming.displayNames(for: dayKinds).joined(separator: ", ")))
        - Session length: \(input.sessionMinutes) min — target \(perSession) exercises per session (aim for this count, do not under-fill)
        - Equipment: \(input.equipment.map(\.display).sorted().joined(separator: ", "))
        - Injuries/limitations: \(input.injuries.isEmpty ? "none" : input.injuries)
        - Likes: \(input.likes.isEmpty ? "none stated" : input.likes)
        - Dislikes/avoid: \(input.dislikes.isEmpty ? "none stated" : input.dislikes)
        - Exercise rotation: \(input.exerciseRotation.display). \(rotationInstruction)
        - Previous programme exercise ids: \(previous.isEmpty ? "none — this is the first programme" : previous.joined(separator: ", "))

        Exercise catalog (id: name [primaryMuscle, pattern]):
        \(menu)

        Produce \(input.daysPerWeek) days, each named with a short readable title like those above. \
        Each exercise must reference a catalog id above.
        """

        let schema: [String: Any] = [
            "type": "object",
            "properties": [
                "title": ["type": "string"],
                "split": ["type": "string"],
                "days": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "name": ["type": "string"],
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
                        "required": ["name", "exercises"]
                    ]
                ]
            ],
            "required": ["title", "split", "days"]
        ]

        let tool = ToolSpec(name: "submit_programme",
                            description: "Submit the designed training split.",
                            inputSchema: schema)
        return try await client.generate(system: system, userPrompt: user, tool: tool, as: AIDesign.self)
    }

    // MARK: - Map AI output → blueprint (validates ids; engine supplies numbers)

    private func map(_ design: AIDesign, input: TrainingInput) -> ProgrammeBlueprint? {
        var days: [DayBlueprint] = []
        var weeklyUsage: [String: Int] = [:]
        for day in design.days {
            var prescriptions: [PrescriptionBlueprint] = []
            var targets = Set<Muscle>()
            var usedInDay = Set<String>()
            for item in day.exercises {
                guard let proposed = catalog.exercise(id: item.exerciseID) else { continue }
                let role = ExerciseRole(rawValue: item.role) ?? .accessory
                let def = ProgrammeFactory.rotatedExercise(
                    proposed, role: role, input: input, catalog: catalog,
                    usedInDay: usedInDay, weeklyUsage: weeklyUsage)
                guard usedInDay.insert(def.id).inserted else { continue }
                weeklyUsage[def.id, default: 0] += 1
                prescriptions.append(ProgrammeFactory.makePrescription(def: def, role: role, input: input))
                targets.insert(def.primaryMuscle)
            }
            guard !prescriptions.isEmpty else { continue }
            days.append(DayBlueprint(name: day.name, targetMuscles: Array(targets), exercises: prescriptions))
        }
        guard days.count >= max(1, input.daysPerWeek - 1) else { return nil }
        // Claude may still echo a template key ("fullBodyA") as the day's title.
        for (i, name) in DayNaming.sanitized(days.map(\.name)).enumerated() { days[i].name = name }
        let split = SplitType(rawValue: design.split) ?? SplitLibrary.days(for: input.daysPerWeek, experience: input.experience).0
        return ProgrammeBlueprint(
            title: design.title.isEmpty ? "\(input.goal.display) \(String(localized: "Programme"))" : design.title,
            goal: input.goal,
            split: split,
            totalWeeks: 12,
            accumulationWeeks: 5,
            // The real schedule length is however many days Claude produced — NOT the requested
            // days/week. Storing the request here is what orphaned days when the AI returned more.
            daysPerWeek: days.count,
            units: input.units,
            includeWarmups: input.includeWarmups,
            days: days
        )
    }
}
