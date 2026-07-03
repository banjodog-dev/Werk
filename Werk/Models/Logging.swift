import Foundation
import SwiftData

/// A performed (or in-progress) workout — one calendar instance of a TrainingDay in a given week.
@Model
final class WorkoutSession {
    var date: Date = Date()
    var week: Int = 1
    var blockNumber: Int = 1
    var dayIndex: Int = 0
    var dayName: String = ""
    var programmeID: String = ""    // PersistentIdentifier-free link by a stable UUID string
    var startedAt: Date? = nil       // when the overall workout timer was started
    var durationSeconds: Int = 0     // total workout time, recorded on completion
    var isComplete: Bool = false
    var isSkipped: Bool = false      // advanced past without training
    var isTravel: Bool = false       // a limited-gym maintenance session: logged for credit, but
                                     // never progresses lifts and is ignored by the re-entry clock
    var isReentry: Bool = false      // first session back after a layoff — loads reduced
    var reentryGapDays: Int = 0      // days off that triggered the re-entry (for display)
    var reentryPercent: Int = 0      // how much lighter the re-entry is (for display)
    var sessionNotes: String = ""

    @Relationship(deleteRule: .cascade, inverse: \SetLog.session)
    var setLogs: [SetLog]? = []

    init() {}

    var sortedLogs: [SetLog] {
        (setLogs ?? []).sorted { ($0.order, $0.setIndex) < ($1.order, $1.setIndex) }
    }

    /// Working sets grouped by their exercise (order index), warm-ups excluded.
    func workingSets(forOrder order: Int) -> [SetLog] {
        sortedLogs.filter { $0.order == order && !$0.isWarmup }
    }
}

/// A single logged set.
@Model
final class SetLog {
    var order: Int = 0              // which exercise in the session (matches prescription.order)
    var exerciseID: String = ""
    var exerciseName: String = ""
    var setIndex: Int = 0          // 0-based within the exercise
    var isWarmup: Bool = false
    var specialSetRaw: String = SpecialSet.none.rawValue
    var prescribedReps: Int = 0
    var prescribedLoad: Double = 0     // DISPLAYED number (e.g. +kg for a weighted dip), not total
    var actualReps: Int = 0
    var actualLoad: Double = 0         // DISPLAYED number, as entered by the user
    var rir: Double = 2
    var completed: Bool = false

    // Snapshot so effective load (and therefore e1RM/history) stays correct even if the movement's
    // classification or the user's bodyweight changes later.
    var loadModeRaw: String = LoadMode.total.rawValue
    var bodyweightAtTime: Double = 0   // user's bodyweight (display units) when this set was generated
    var bodyweightFactor: Double = 1
    var unitCount: Int = 1             // implements sharing the entered weight (2 = per-hand dumbbells)
    /// Whether this set drives auto-progression. Reduced drop-set sub-sets are real work (they count
    /// for volume) but must NOT feed the load decision, or the lighter weight would read as a miss.
    var countsForProgression: Bool = true
    /// Stamped the moment the set is ticked when its e1RM beats everything on record for the
    /// exercise (see `WorkoutService.isPersonalRecord`); cleared on untick. Deliberately NOT
    /// re-evaluated when the load/reps are edited after completion — the stamp records the moment
    /// the record was set, and re-deriving it on every edit would need the full history in scope.
    /// Additive default-valued field, so it's a safe lightweight SwiftData/CloudKit migration.
    var isPR: Bool = false

    var session: WorkoutSession?

    init() {}

    var specialSet: SpecialSet { SpecialSet(rawValue: specialSetRaw) ?? .none }
    var loadMode: LoadMode { LoadMode(rawValue: loadModeRaw) ?? .total }

    /// Total resistance actually moved — for a weighted dip this is bodyweight + the +kg on the belt;
    /// for two dumbbells it's both of them (entered weight × 2). This is what 1RM and progression
    /// must reason about.
    var effectiveLoad: Double {
        loadMode.effectiveLoad(displayed: actualLoad * Double(max(1, unitCount)),
                               bodyweight: bodyweightAtTime, factor: bodyweightFactor)
    }

    /// Estimated 1RM for this set (0 for warm-ups / empty), computed from *effective* load.
    var e1RM: Double {
        guard !isWarmup, completed else { return 0 }
        return Estimators.e1RM(load: effectiveLoad, reps: actualReps, rir: rir)
    }
}
