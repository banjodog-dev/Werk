import Foundation

/// A movement in the bundled library. Static reference data — not synced, not SwiftData.
struct ExerciseDef: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let primaryMuscle: Muscle
    let secondaryMuscles: [Muscle]
    let equipment: [Equipment]
    let pattern: MovementPattern
    let unilateral: Bool
    /// Default load jump for this movement, in kg (converted for lb users at use site).
    let loadIncrementKg: Double
    /// How the displayed load relates to total effective resistance. Optional in JSON — derived
    /// from equipment + increment when absent (bodyweight gear + plates ⇒ `added`, bodyweight gear
    /// + no plates ⇒ `bodyweight`, otherwise `total`).
    let loadMode: LoadMode
    /// Share of bodyweight that counts as resistance for bodyweight-based movements (a dip moves
    /// ≈all of you; a split squat ≈half). Ignored for `.total` movements. Optional in JSON.
    let bodyweightFactor: Double
    /// Explicit implement count from JSON, when the derived heuristic is wrong. A goblet squat is a
    /// non-unilateral dumbbell movement but uses ONE implement held in both hands (so `1`, not `2`).
    /// `nil` ⇒ fall back to the equipment/unilateral heuristic in `unitCount`.
    let declaredUnitCount: Int?
    /// Short "how to perform" form cue, shown under the demo clip. Optional in JSON (defaults empty).
    let howTo: String
    /// Whether the working set is measured in reps or in seconds held (an isometric like a plank).
    /// Optional in JSON (defaults `.reps`); the AI classifier sets it for a typed-in custom exercise.
    let metric: SetMetric

    enum CodingKeys: String, CodingKey {
        case id, name, primaryMuscle, secondaryMuscles, equipment, pattern, unilateral, loadIncrementKg
        case loadMode, bodyweightFactor, howTo, metric
        case declaredUnitCount = "unitCount"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        primaryMuscle = try c.decode(Muscle.self, forKey: .primaryMuscle)
        secondaryMuscles = try c.decode([Muscle].self, forKey: .secondaryMuscles)
        equipment = try c.decode([Equipment].self, forKey: .equipment)
        pattern = try c.decode(MovementPattern.self, forKey: .pattern)
        unilateral = try c.decode(Bool.self, forKey: .unilateral)
        loadIncrementKg = Self.standardIncrementKg(try c.decode(Double.self, forKey: .loadIncrementKg),
                                                   equipment: equipment)

        loadMode = try c.decodeIfPresent(LoadMode.self, forKey: .loadMode)
            ?? Self.derivedLoadMode(equipment: equipment, loadIncrementKg: loadIncrementKg)
        bodyweightFactor = try c.decodeIfPresent(Double.self, forKey: .bodyweightFactor)
            ?? Self.defaultBodyweightFactor(pattern: pattern, mode: loadMode, unilateral: unilateral)
        declaredUnitCount = try c.decodeIfPresent(Int.self, forKey: .declaredUnitCount)
        howTo = try c.decodeIfPresent(String.self, forKey: .howTo) ?? ""
        metric = try c.decodeIfPresent(SetMetric.self, forKey: .metric) ?? .reps
    }

    /// Gym hardware moves in fixed steps regardless of what the data (or an AI classification)
    /// says: cable stacks pin in 2.5 kg plates, and dumbbell racks run in 2 kg pairs (even numbers
    /// per hand). Both inits route through this, so no cable/dumbbell movement can carry a
    /// micro-step. 0 (bodyweight / reps-only) passes through; the first-listed equipment is the
    /// movement's primary implement.
    static func standardIncrementKg(_ inc: Double, equipment: [Equipment]) -> Double {
        guard inc > 0 else { return inc }
        if equipment.contains(.cable) { return 2.5 }
        if equipment.first == .dumbbell { return 2.0 }
        return inc
    }

    /// Infer the load mode from gear + increment when not stated explicitly: bodyweight equipment
    /// with loadable plates ⇒ `added` (weighted dip), bodyweight equipment alone ⇒ `bodyweight`,
    /// anything else ⇒ `total`.
    static func derivedLoadMode(equipment: [Equipment], loadIncrementKg: Double) -> LoadMode {
        guard equipment.contains(.bodyweight) else { return .total }
        return loadIncrementKg > 0 ? .added : .bodyweight
    }

    /// How many implements share the entered weight. A two-dumbbell movement is logged per-hand, so
    /// the real (combined) external load is `displayed × 2`. Only the first-listed (primary)
    /// implement controls this: an EZ/barbell movement that merely offers dumbbells as an alternative
    /// is still one bar and must show one total weight. Unilateral work (one-arm row, split squat)
    /// uses a single implement and is logged as that one weight. A JSON `unitCount` overrides this
    /// for single-implement bilateral holds (goblet squat, KB swing).
    var unitCount: Int { declaredUnitCount ?? ((equipment.first == .dumbbell && !unilateral) ? 2 : 1) }

    init(id: String, name: String, primaryMuscle: Muscle, secondaryMuscles: [Muscle],
         equipment: [Equipment], pattern: MovementPattern, unilateral: Bool, loadIncrementKg: Double,
         loadMode: LoadMode, bodyweightFactor: Double, declaredUnitCount: Int? = nil, howTo: String = "",
         metric: SetMetric = .reps) {
        self.id = id; self.name = name; self.primaryMuscle = primaryMuscle
        self.secondaryMuscles = secondaryMuscles; self.equipment = equipment; self.pattern = pattern
        self.unilateral = unilateral
        self.loadIncrementKg = Self.standardIncrementKg(loadIncrementKg, equipment: equipment)
        self.loadMode = loadMode; self.bodyweightFactor = bodyweightFactor
        self.declaredUnitCount = declaredUnitCount
        self.howTo = howTo
        self.metric = metric
    }

    /// Fallback share-of-bodyweight when the JSON doesn't specify one, by movement geometry.
    static func defaultBodyweightFactor(pattern: MovementPattern, mode: LoadMode, unilateral: Bool) -> Double {
        guard mode != .total else { return 1.0 }
        if unilateral { return 0.5 }
        switch pattern {
        case .verticalPull, .horizontalPush: return 0.95  // pull-ups, dips, push-ups move ~all of you
        case .lunge, .hinge:                  return 0.5
        case .isolation:                      return 0.6
        default:                              return 0.7
        }
    }
}

/// Loads and queries the bundled exercise library.
struct ExerciseCatalog {
    let all: [ExerciseDef]
    private let byID: [String: ExerciseDef]
    private let byName: [String: ExerciseDef]

    static let shared = ExerciseCatalog()

    init() {
        let loaded = Self.loadBundled()
        all = loaded
        byID = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
        // Names are unique in the library; `uniquingKeysWith` keeps the first rather than trapping
        // if a future edit introduces a collision.
        byName = Dictionary(loaded.map { (Self.nameKey($0.name), $0) }, uniquingKeysWith: { first, _ in first })
    }

    func exercise(id: String) -> ExerciseDef? { byID[id] }

    /// A bundled movement whose name matches free text the athlete typed, ignoring case, spacing
    /// and punctuation ("side-plank", "Farmer's Carry", "hollow body hold"). Exact match only:
    /// adopting a catalog entry also adopts its load mode, increment and cold-start standard, so a
    /// loose match here would mis-prescribe. Names in the library are unique.
    func named(_ text: String) -> ExerciseDef? {
        let key = Self.nameKey(text)
        guard !key.isEmpty else { return nil }
        return byName[key]
    }

    /// Normalised form used to match a typed name against the library.
    static func nameKey(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Movements trainable with the available equipment.
    func available(with equipment: Set<Equipment>) -> [ExerciseDef] {
        guard !equipment.isEmpty else { return all }
        return all.filter { def in def.equipment.contains { equipment.contains($0) } }
    }

    /// Pick exercises that primarily train `muscle`, preferring a movement pattern, filtered by equipment.
    func candidates(for muscle: Muscle, equipment: Set<Equipment>) -> [ExerciseDef] {
        available(with: equipment).filter { $0.primaryMuscle == muscle }
    }

    private static func loadBundled() -> [ExerciseDef] {
        guard let url = Bundle.main.url(forResource: "ExerciseLibrary", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            assertionFailure("ExerciseLibrary.json missing from bundle")
            return []
        }
        do {
            return try JSONDecoder().decode([ExerciseDef].self, from: data)
        } catch {
            assertionFailure("ExerciseLibrary.json decode failed: \(error)")
            return []
        }
    }
}

/// Resolves the bundled "how to perform" demo clip for an exercise. Clips live in the app bundle's
/// `ExerciseMedia/` folder reference (see project.yml), named by the catalog `id` — e.g.
/// `bb_bench.mp4` with a `bb_bench.jpg` poster — and are produced from purchased GymVisual GIFs by
/// `scripts/import-exercise-media.sh`. Custom (`custom:`-prefixed) exercises never ship a clip, so
/// the lookup returns nil and callers simply hide the entry point. No catalog/data-model change is
/// needed: the persisted `exerciseID` IS the asset key.
enum ExerciseMedia {
    private static let subdir = "ExerciseMedia"

    /// The looping demo clip for this exercise id, or nil if none is bundled.
    static func clipURL(for exerciseID: String) -> URL? {
        Bundle.main.url(forResource: exerciseID, withExtension: "mp4", subdirectory: subdir)
    }

    /// A still poster frame (first frame of the clip), or nil if none is bundled.
    static func posterURL(for exerciseID: String) -> URL? {
        Bundle.main.url(forResource: exerciseID, withExtension: "jpg", subdirectory: subdir)
    }

    /// Whether a demo clip ships for this exercise — drives whether "How to perform" is offered.
    static func hasClip(_ exerciseID: String) -> Bool { clipURL(for: exerciseID) != nil }
}
