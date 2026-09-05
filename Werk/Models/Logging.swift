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
    /// Whether this completed session closes its (week, day) programme slot. Normal sessions and
    /// skips do; a travel workout explicitly logged as maintenance does not. Additive/default true
    /// preserves the scheduling semantics of existing stores.
    var countsTowardProgrammeWeek: Bool = true
    var isReentry: Bool = false      // first session back after a layoff — loads reduced
    var reentryGapDays: Int = 0      // days off that triggered the re-entry (for display)
    var reentryPercent: Int = 0      // how much lighter the re-entry is (for display)
    var sessionNotes: String = ""
    /// The post-session AI coach review, captured when the reflection runs so it can be shown again
    /// in the workout history (not just on the completion recap, where it used to be lost). Empty for
    /// sessions completed before this existed, when the coach was off, or when no notes were left.
    /// Additive default-valued field — a safe lightweight SwiftData/CloudKit migration.
    var coachReview: String = ""

    /// The pre-workout AI "what's on deck" hype line, generated once for the upcoming session and
    /// cached here so reopening the app re-presents it instead of paying for a fresh Sonnet call every
    /// launch. Empty until generated (or when there's no API key / the call fails, so it can retry).
    /// Additive default-valued field — a safe lightweight SwiftData/CloudKit migration.
    var onDeckPreview: String = ""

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

    /// The row that carries an exercise's session note — its first working set (falling back to any
    /// row for the slot). Notes live on one canonical row per exercise so a single free-text memo
    /// attaches to the whole movement.
    private func noteAnchor(forOrder order: Int) -> SetLog? {
        sortedLogs.first { $0.order == order && !$0.isWarmup } ?? sortedLogs.first { $0.order == order }
    }

    /// A free-text "how did it go" note for one exercise this session (empty when none).
    func exerciseNote(forOrder order: Int) -> String { noteAnchor(forOrder: order)?.note ?? "" }

    /// Store a per-exercise session note on the slot's canonical row. No-op if the slot has no rows.
    func setExerciseNote(_ text: String, forOrder order: Int) { noteAnchor(forOrder: order)?.note = text }

    /// A Sendable snapshot of one exercise's note — safe to hand to the async coach client.
    struct ExerciseNote: Sendable {
        let order: Int
        let exerciseID: String
        let exerciseName: String
        let note: String
    }

    /// One entry per exercise that has a non-empty session note, in session order — the payload the
    /// post-session reflection reasons over.
    var exerciseNotes: [ExerciseNote] {
        var seen = Set<Int>()
        var out: [ExerciseNote] = []
        for log in sortedLogs where !log.isWarmup && !log.note.isEmpty && seen.insert(log.order).inserted {
            out.append(ExerciseNote(order: log.order, exerciseID: log.exerciseID,
                                    exerciseName: log.exerciseName, note: log.note))
        }
        return out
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
    /// A real set performed under a one-session constraint (for example a hotel dumbbell cap).
    /// It remains in volume/history, but must not pull the standing programme down to the temporary
    /// load or make the post-session coach treat the adaptation as a failed prescription.
    /// Additive default-valued field, so existing stores migrate without a data rewrite.
    var excludesProgrammeProgression: Bool = false
    /// Stamped when the set establishes the best demonstrated load × reps for the exercise. A
    /// heaviest-ever external load is tracked separately below so a high-RIR early-block set is not
    /// presented as a strength PR.
    /// Additive default-valued field, so it's a safe lightweight SwiftData/CloudKit migration.
    var isPR: Bool = false
    /// A heaviest-ever external load, distinct from a strength PR. Additive/default false keeps the
    /// model migration lightweight; the chronological repair pass backfills historical milestones.
    var isLoadMilestone: Bool = false
    /// Per-exercise "how did it go" note, held on the exercise's canonical row (see
    /// `WorkoutSession.exerciseNote`). Fed to the post-session coach reflection. Additive
    /// default-valued field — a safe lightweight SwiftData/CloudKit migration.
    var note: String = ""
    /// Reps vs a timed hold. For `.duration`, prescribedReps/actualReps carry SECONDS held, not reps.
    /// Additive default-valued field — a safe lightweight SwiftData/CloudKit migration.
    var metricRaw: String = SetMetric.reps.rawValue

    /// Which muscles this set actually worked, snapshotted when the row is generated.
    ///
    /// The muscle heat map cannot reliably re-derive this later: a typed-in movement
    /// ("custom:plank") is not in the bundled catalog, and its one-off prescription is DELETED when
    /// the session completes — so the attribution vanished and the set was silently dropped from
    /// the map. Holding it on the log (the immutable historical record) also means a this-session
    /// swap credits the movement actually performed rather than the one the prescription still
    /// names, and editing the catalog or the programme template never rewrites history.
    ///
    /// `primaryMuscleRaw` empty ⇒ never snapshotted (a pre-migration row); see
    /// `WorkoutService.backfillMuscleAttribution`. Additive default-valued fields — a safe
    /// lightweight SwiftData/CloudKit migration.
    var primaryMuscleRaw: String = ""
    /// `Muscle` raw values worked indirectly — see `Muscle.encodeList`.
    var secondaryMusclesRaw: [String] = []

    var session: WorkoutSession?

    init() {}

    var specialSet: SpecialSet { SpecialSet(rawValue: specialSetRaw) ?? .none }
    var loadMode: LoadMode { LoadMode(rawValue: loadModeRaw) ?? .total }
    var metric: SetMetric { SetMetric(rawValue: metricRaw) ?? .reps }

    /// Snapshotted primary muscle, or nil when this row predates the snapshot (or carries an
    /// unrecognised value). Nil is meaningful — callers fall back to the catalog/prescription.
    var primaryMuscle: Muscle? { Muscle(rawValue: primaryMuscleRaw) }
    var secondaryMuscles: [Muscle] { Muscle.decodeList(secondaryMusclesRaw) }

    /// Bodyweight component of this set's resistance (0 for a pure `.total` movement, and 0 on old
    /// rows that never snapshotted a bodyweight). Used to judge how loaded a timed hold was.
    var bodyweightBaseLoad: Double { max(0, bodyweightAtTime * bodyweightFactor) }

    /// Total resistance actually moved — for a weighted dip this is bodyweight + the +kg on the belt;
    /// for two dumbbells it's both of them (entered weight × 2). This is what 1RM and progression
    /// must reason about.
    var effectiveLoad: Double {
        loadMode.effectiveLoad(displayed: actualLoad * Double(max(1, unitCount)),
                               bodyweight: bodyweightAtTime, factor: bodyweightFactor)
    }

    /// Estimated 1RM for this set (0 for warm-ups / empty), computed from *effective* load. A timed
    /// hold has no meaningful 1RM (its "reps" are seconds), so it never produces an e1RM — which also
    /// keeps it out of the PR logic and the e1RM history chart.
    var e1RM: Double {
        guard !isWarmup, completed, metric == .reps else { return 0 }
        return Estimators.e1RM(load: effectiveLoad, reps: actualReps, rir: rir)
    }

    /// Record score for work actually demonstrated: load × completed reps, without credit for reps
    /// merely estimated to remain in reserve. Capacity e1RM above still uses RIR for coaching and
    /// strength analysis; PR badges use this conservative score so a light 8 @ RIR 4 cannot edge out
    /// a visibly stronger 10 @ RIR 0 on rounding noise alone.
    var recordE1RM: Double {
        guard !isWarmup, completed, metric == .reps else { return 0 }
        return Estimators.e1RM(load: effectiveLoad, reps: actualReps, rir: 0)
    }
}
