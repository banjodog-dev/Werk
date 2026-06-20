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
    var isSkipped: Bool = false      // advanced past without training (e.g. travel)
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
    var prescribedLoad: Double = 0
    var actualReps: Int = 0
    var actualLoad: Double = 0
    var rir: Double = 2
    var completed: Bool = false

    var session: WorkoutSession?

    init() {}

    var specialSet: SpecialSet { SpecialSet(rawValue: specialSetRaw) ?? .none }

    /// Estimated 1RM for this set (0 for warm-ups / empty).
    var e1RM: Double {
        guard !isWarmup, completed else { return 0 }
        return Estimators.e1RM(load: actualLoad, reps: actualReps, rir: rir)
    }
}
