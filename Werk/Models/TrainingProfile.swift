import Foundation
import SwiftData

/// The athlete's inputs that drive programme design. Single active instance in practice.
@Model
final class TrainingProfile {
    var goalRaw: String = Goal.hypertrophy.rawValue
    var experienceRaw: String = Experience.intermediate.rawValue
    var daysPerWeek: Int = 4
    var sessionMinutes: Int = 60
    var equipmentRaw: [String] = []
    var injuries: String = ""
    var likes: String = ""
    var dislikes: String = ""
    var unitsRaw: String = Units.kg.rawValue
    var bodyweight: Double = 80
    var sexRaw: String = BiologicalSex.male.rawValue
    var includeWarmups: Bool = true
    var exerciseRotationRaw: String = ExerciseRotation.refreshAccessories.rawValue
    var essentials: Bool = false
    var baselineResetAt: Date? = nil
    var createdAt: Date = Date()

    init() {}

    var sex: BiologicalSex {
        get { BiologicalSex(rawValue: sexRaw) ?? .male }
        set { sexRaw = newValue.rawValue }
    }

    var goal: Goal {
        get { Goal(rawValue: goalRaw) ?? .hypertrophy }
        set { goalRaw = newValue.rawValue }
    }
    var experience: Experience {
        get { Experience(rawValue: experienceRaw) ?? .intermediate }
        set { experienceRaw = newValue.rawValue }
    }
    var units: Units {
        get { Units(rawValue: unitsRaw) ?? .kg }
        set { unitsRaw = newValue.rawValue }
    }
    var equipment: Set<Equipment> {
        get { Set(equipmentRaw.compactMap(Equipment.init(rawValue:))) }
        set { equipmentRaw = newValue.map(\.rawValue).sorted() }
    }
    var exerciseRotation: ExerciseRotation {
        get { ExerciseRotation(rawValue: exerciseRotationRaw) ?? .refreshAccessories }
        set { exerciseRotationRaw = newValue.rawValue }
    }

    /// Sendable value snapshot for the engine/factory boundary.
    var input: TrainingInput {
        TrainingInput(goal: goal, experience: experience, daysPerWeek: daysPerWeek,
                      sessionMinutes: sessionMinutes, units: units, bodyweight: bodyweight,
                      equipment: equipment, injuries: injuries, likes: likes, dislikes: dislikes,
                      includeWarmups: includeWarmups, sex: sex,
                      exerciseRotation: exerciseRotation, essentials: essentials)
    }
}
