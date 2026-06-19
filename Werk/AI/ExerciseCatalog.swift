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

    enum CodingKeys: String, CodingKey {
        case id, name, primaryMuscle, secondaryMuscles, equipment, pattern, unilateral, loadIncrementKg
    }
}

/// Loads and queries the bundled exercise library.
struct ExerciseCatalog {
    let all: [ExerciseDef]
    private let byID: [String: ExerciseDef]

    static let shared = ExerciseCatalog()

    init() {
        let loaded = Self.loadBundled()
        all = loaded
        byID = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
    }

    func exercise(id: String) -> ExerciseDef? { byID[id] }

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
