import Foundation
import SwiftData

/// A multi-week periodized plan. Owns its training days; each day owns its prescriptions.
@Model
final class Programme {
    var uuid: String = UUID().uuidString
    var title: String = "Programme"
    var goalRaw: String = Goal.hypertrophy.rawValue
    var splitTypeRaw: String = SplitType.upperLower.rawValue
    var totalWeeks: Int = 12
    var accumulationWeeks: Int = 5   // progressive weeks before each deload
    var daysPerWeek: Int = 4
    var reentryGapDays: Int = 10     // days off that trigger a lighter re-entry session
    var lastReentryReferenceDate: Date? = nil  // last-completed date a re-entry has reacted to
    var unitsRaw: String = Units.kg.rawValue
    var includeWarmups: Bool = true
    var startDate: Date = Date()
    var createdAt: Date = Date()
    var isActive: Bool = true
    var notes: String = ""

    @Relationship(deleteRule: .cascade, inverse: \TrainingDay.programme)
    var days: [TrainingDay]? = []

    init() {}

    var goal: Goal { Goal(rawValue: goalRaw) ?? .hypertrophy }
    var splitType: SplitType { SplitType(rawValue: splitTypeRaw) ?? .upperLower }
    var units: Units { Units(rawValue: unitsRaw) ?? .kg }
    var sortedDays: [TrainingDay] { (days ?? []).sorted { $0.dayIndex < $1.dayIndex } }
}

/// One reusable session template within a programme (e.g. "Push A").
@Model
final class TrainingDay {
    var dayIndex: Int = 0
    var name: String = "Day"
    var targetMusclesRaw: [String] = []

    var programme: Programme?

    @Relationship(deleteRule: .cascade, inverse: \ExercisePrescription.day)
    var prescriptions: [ExercisePrescription]? = []

    init() {}

    var targetMuscles: [Muscle] { targetMusclesRaw.compactMap(Muscle.init(rawValue:)) }
    var sortedPrescriptions: [ExercisePrescription] {
        (prescriptions ?? []).sorted { $0.order < $1.order }
    }
}

/// A prescribed exercise slot. Holds both the fixed prescription and the live working state
/// (current load / rep target / RIR) that the progression engine mutates each week.
@Model
final class ExercisePrescription {
    var order: Int = 0
    var exerciseID: String = ""        // references the bundled catalog
    var exerciseName: String = ""      // denormalized for display & offline
    var primaryMuscleRaw: String = Muscle.chest.rawValue
    var roleRaw: String = ExerciseRole.accessory.rawValue
    var sets: Int = 3          // current week's working-set count (engine may halve on deload)
    var baseSets: Int = 3      // full-volume set count, restored after deloads / new blocks
    var repMin: Int = 8
    var repMax: Int = 12
    var targetRIR: Double = 2
    var restSeconds: Int = 120
    var specialSetRaw: String = SpecialSet.none.rawValue
    var progressionRuleRaw: String = ProgressionRule.doubleProgression.rawValue
    var loadIncrement: Double = 2.5

    // Live working state, advanced weekly by the engine.
    var currentLoad: Double = 0
    var currentRepTarget: Int = 8
    var currentRIR: Double = 2
    var blockStartLoad: Double = 0     // load at the start of the current block (for wave restarts)
    var oneOff: Bool = false           // added just for one session (extra time); not part of the template

    var day: TrainingDay?

    init() {}

    var role: ExerciseRole { ExerciseRole(rawValue: roleRaw) ?? .accessory }
    var primaryMuscle: Muscle { Muscle(rawValue: primaryMuscleRaw) ?? .chest }
    var specialSet: SpecialSet { SpecialSet(rawValue: specialSetRaw) ?? .none }
    var progressionRule: ProgressionRule { ProgressionRule(rawValue: progressionRuleRaw) ?? .doubleProgression }
}
