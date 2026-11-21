import Foundation
import SwiftData

/// Which generator produced a programme's exercise selection.
/// `unknown` covers programmes created before design-source tracking existed.
enum DesignSource: String {
    case ai, template, unknown

    /// Full label for Settings.
    var label: String {
        switch self {
        case .ai: return "Claude (AI)"
        case .template: return "Built-in template"
        case .unknown: return "Unknown (made before tracking)"
        }
    }

    /// Short badge for the Today header.
    var badge: String {
        switch self {
        case .ai: return "AI"
        case .template: return "TEMPLATE"
        case .unknown: return "—"
        }
    }
}

/// A multi-week periodized plan. Owns its training days; each day owns its prescriptions.
@Model
final class Programme {
    var uuid: String = UUID().uuidString
    var title: String = String(localized: "Programme")   // localised at creation (e.g. "Program" in en-US)
    var goalRaw: String = Goal.hypertrophy.rawValue
    var splitTypeRaw: String = SplitType.upperLower.rawValue
    var trainingModeRaw: String = "standard"
    var baselineResetAt: Date? = nil
    /// Bumped on each future-weeks swap so CloudKit dedup prefers the copy with the newer template.
    var templateRevision: Int = 0
    var isEssentials: Bool { trainingModeRaw == "essentials" }
    func position(week: Int) -> BlockPosition {
        Periodization.position(week: week, accumulationWeeks: isEssentials ? max(totalWeeks, accumulationWeeks) : accumulationWeeks, steadyRIR: isEssentials ? 2 : nil)
    }
    var isRebuild: Bool { trainingModeRaw == "rebuild" }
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
    /// False for programmes created before the load-model rework (LoadMode / per-hand / logged-load
    /// progression). A one-time launch migration backfills metadata + recovers real loads, then sets this.
    var loadModelMigrated: Bool = false

    /// How this programme's split was designed (AI vs built-in template), persisted so it's
    /// verifiable after the fact. Defaults to `unknown` for programmes made before tracking.
    var designSourceRaw: String = DesignSource.unknown.rawValue
    var designNote: String = ""          // human detail (e.g. the fallback reason)
    var designedAt: Date? = nil          // when the current design was produced
    var designRationale: String = ""     // cached AI "how this was developed" summary (lazy; see ProgrammeExplainer)

    @Relationship(deleteRule: .cascade, inverse: \TrainingDay.programme)
    var days: [TrainingDay]? = []

    init() {}

    var goal: Goal { Goal(rawValue: goalRaw) ?? .hypertrophy }
    var splitType: SplitType { SplitType(rawValue: splitTypeRaw) ?? .upperLower }
    var units: Units { Units(rawValue: unitsRaw) ?? .kg }
    var allDays: [TrainingDay] { (days ?? []).sorted { $0.dayIndex < $1.dayIndex } }
    /// Optional workouts are stored with the programme but never enter its required rotation.
    var sortedDays: [TrainingDay] { allDays.filter { !$0.isBonus } }

    var designSource: DesignSource { DesignSource(rawValue: designSourceRaw) ?? .unknown }

    /// Record which generator produced this programme. Call right after `WorkoutService.insert`.
    func applyDesign(_ source: ProgrammeDesigner.Source) {
        switch source {
        case .ai:
            designSourceRaw = DesignSource.ai.rawValue
            designNote = "Designed by Claude."
        case .fallback(let reason):
            designSourceRaw = DesignSource.template.rawValue
            designNote = reason
        }
        designRationale = ""   // invalidate any cached summary; it'll regenerate for the new design
        designedAt = Date()
    }
}

/// One reusable session template within a programme (e.g. "Push A").
@Model
final class TrainingDay {
    var dayIndex: Int = 0
    var isBonus: Bool = false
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
    /// `Muscle` raw values the movement also works (see `Muscle.encodeList`). Carried so a
    /// custom/AI-classified movement — which has no catalog entry to look up — still contributes
    /// indirect volume when its rows are regenerated. Additive default-valued field = safe
    /// lightweight migration, matching `TrainingDay.targetMusclesRaw`.
    var secondaryMusclesRaw: [String] = []
    var roleRaw: String = ExerciseRole.accessory.rawValue
    var sets: Int = 3          // current week's working-set count (engine may halve on deload)
    var rebuildSetLimit: Int? = nil  // temporary recovery cap, separate from the fixed phase
    var baseSets: Int = 3      // full-volume set count, restored after deloads / new blocks
    var repMin: Int = 8
    var repMax: Int = 12
    var targetRIR: Double = 2
    var restSeconds: Int = 120
    var specialSetRaw: String = SpecialSet.none.rawValue
    var progressionRuleRaw: String = ProgressionRule.doubleProgression.rawValue
    var loadIncrement: Double = 2.5
    /// Reps vs a timed hold. For `.duration`, repMin/repMax/currentRepTarget carry SECONDS, not reps.
    /// Additive default-valued field — a safe lightweight SwiftData/CloudKit migration.
    var metricRaw: String = SetMetric.reps.rawValue

    // How `currentLoad` (the displayed number) maps to total effective resistance.
    var loadModeRaw: String = LoadMode.total.rawValue
    var bodyweightFactor: Double = 1      // share of bodyweight that is resistance (added/assisted/bodyweight)
    var loadEstimated: Bool = false       // currentLoad came from the cold-start estimator; calibrate after first log
    /// Distinguishes a fresh estimate from history-backed/user-demonstrated state. The legacy
    /// default lets the one-time old-swap repair remain possible without touching new programmes.
    var loadSourceRaw: String = PrescriptionLoadSource.legacyUnknown.rawValue
    var unitCount: Int = 1                // implements sharing the entered weight (2 = per-hand dumbbells)
    var unilateral: Bool = false          // trained one side at a time (reps are per-side)

    /// The lifter's own setup memo ("seat height 4, narrow grip"), shown on the exercise card and
    /// edited from its "…" menu. Additive default-valued field = safe lightweight migration.
    var setupNotes: String = ""

    // Live working state, advanced weekly by the engine.
    var currentLoad: Double = 0           // DISPLAYED number (e.g. +kg for a weighted dip), not total
    var currentRepTarget: Int = 8
    var currentRIR: Double = 2
    var blockStartLoad: Double = 0     // load at the start of the current block (for wave restarts)
    var oneOff: Bool = false           // added just for one session (extra time); not part of the template

    var day: TrainingDay?

    init() {}

    var role: ExerciseRole { ExerciseRole(rawValue: roleRaw) ?? .accessory }
    var primaryMuscle: Muscle { Muscle(rawValue: primaryMuscleRaw) ?? .chest }
    var secondaryMuscles: [Muscle] { Muscle.decodeList(secondaryMusclesRaw) }
    var specialSet: SpecialSet { SpecialSet(rawValue: specialSetRaw) ?? .none }
    var progressionRule: ProgressionRule { ProgressionRule(rawValue: progressionRuleRaw) ?? .doubleProgression }
    var loadMode: LoadMode { LoadMode(rawValue: loadModeRaw) ?? .total }
    var metric: SetMetric { SetMetric(rawValue: metricRaw) ?? .reps }
    var loadSource: PrescriptionLoadSource {
        get { PrescriptionLoadSource(rawValue: loadSourceRaw) ?? .legacyUnknown }
        set { loadSourceRaw = newValue.rawValue }
    }
}
