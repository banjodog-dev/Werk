import Foundation
import SwiftData

/// A read-only, derived view of how an active programme is unfolding. Nothing here is persisted:
/// the dashboard can always be rebuilt from the programme template and its workout history.
struct ProgrammeInsightSnapshot: Sendable {
    let currentWeek: Int
    let currentDayIndex: Int
    let currentBlock: Int
    let resolvedSlots: Int
    let totalSlots: Int
    let sessionsRemaining: Int
    let sessionsUntilDeload: Int?
    let completedWorkoutsInBlock: Int
    let liftsAdvancedInBlock: Int
    let liftsHeldInBlock: Int
    let personalRecordSetsInBlock: Int
    let cadencePerWeek: Double
    let projectedFinish: Date?
    let isComplete: Bool

    var completionFraction: Double {
        guard totalSlots > 0 else { return 0 }
        return min(1, Double(resolvedSlots) / Double(totalSlots))
    }
}

/// A programme change reconstructed from a training day's latest completed session and the current
/// next-time prescription for that day. Restricting the feed to the latest exposure prevents a
/// newer prescription from being incorrectly attributed to an older workout.
struct ProgrammeAdaptation: Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case load
        case reps
        case deload
        case newBlock(Int)
        case backoff
        case hold
    }

    let id: String
    let date: Date
    let week: Int
    let exerciseName: String
    let kind: Kind
    let nextLoad: Double
    let nextRepTarget: Int
    let loadMode: LoadMode
    let metric: SetMetric
    let loadIncrement: Double
    let isPersonalRecord: Bool
}

/// One point per session and movement. PRs are stamped on demonstrated sets, so the
/// session may contain a record even when its highest estimated 1RM came from another set.
struct LiftTrend: Identifiable, Sendable {
    struct Point: Sendable {
        let date: Date
        let e1rm: Double
        let hasRecord: Bool
    }

    let exercise: String
    let points: [Point]
    var id: String { exercise }

    static func series(in sessions: [WorkoutSession]) -> [LiftTrend] {
        var grouped: [String: [Point]] = [:]
        for session in sessions where session.isComplete {
            var best: [String: Double] = [:]
            var records = Set<String>()
            for log in session.setLogs ?? [] where log.completed && !log.isWarmup {
                let value = log.e1RM
                if value > best[log.exerciseName, default: 0] { best[log.exerciseName] = value }
                if log.isPR { records.insert(log.exerciseName) }
            }
            for (name, value) in best where value > 0 {
                grouped[name, default: []].append(Point(date: session.date, e1rm: value,
                                                       hasRecord: records.contains(name)))
            }
        }
        return grouped.map { name, points in
            LiftTrend(exercise: name, points: points.sorted { $0.date < $1.date })
        }.sorted { lhs, rhs in
            lhs.points.count == rhs.points.count ? lhs.exercise < rhs.exercise : lhs.points.count > rhs.points.count
        }
    }
}

/// Shared by the Log volume list and recovery map. Keep the direct set count separate
/// from recovery-adjusted credits, which include secondary muscles and decay over time.
struct WeeklyMuscleVolume: Sendable {
    let direct: [Muscle: Int]
    let credits: [Muscle: Double]

    init(sessions: [WorkoutSession], programme: Programme, now: Date) {
        var counts: [Muscle: Int] = [:]
        let windowStart = Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now

        // Last-resort attribution for rows logged before `SetLog` snapshotted its own muscles and
        // whose exercise isn't in the catalog either. Note this CANNOT see a one-off custom
        // movement from a completed session — completing a session deletes its one-off
        // prescriptions — which is exactly why the snapshot on the log is the primary source now.
        var prescribed: [String: (primary: Muscle, secondary: [Muscle])] = [:]
        for day in programme.sortedDays {
            for p in day.sortedPrescriptions where prescribed[p.exerciseID] == nil {
                prescribed[p.exerciseID] = (p.primaryMuscle, p.secondaryMuscles)
            }
        }

        var sets: [Muscle: Double] = [:]
        for session in sessions where session.isComplete && session.date >= windowStart {
            let ageHours = max(0, now.timeIntervalSince(session.startedAt ?? session.date) / 3600)
            for log in session.setLogs ?? [] where log.completed && !log.isWarmup {
                guard let m = Self.muscles(for: log, prescribed: prescribed) else { continue }
                counts[m.primary, default: 0] += 1
                // Effective-set credit for THIS set: load, effort and hold time all feed in, so a
                // 60 s weighted plank and a sandbagged set of curls no longer both count as "1".
                let credit = MuscleFatigue.setCredit(metric: log.metric, loadMode: log.loadMode,
                                                     reps: log.actualReps, rir: log.rir,
                                                     effectiveLoad: log.effectiveLoad,
                                                     bodyweightBaseLoad: log.bodyweightBaseLoad)
                guard credit > 0 else { continue }
                sets[m.primary, default: 0] += credit * MuscleFatigue.decay(ageHours: ageHours, group: m.primary.group)
                // Defensive: a list that repeats the primary (or itself) would credit that muscle
                // twice for one set. Catalog data doesn't, but AI-classified and restored data can.
                var credited: Set<Muscle> = [m.primary]
                for s in m.secondary where credited.insert(s).inserted {
                    sets[s, default: 0] += credit * MuscleFatigue.secondaryShare
                        * MuscleFatigue.decay(ageHours: ageHours, group: s.group)
                }
            }
        }

        direct = counts
        credits = sets
    }

    /// Which muscles a logged set worked.
    ///
    /// Order matters. The set's OWN snapshot wins: it records what was actually performed, survives
    /// the one-off prescription being deleted and the programme template being edited, and is right
    /// even for a this-session swap (where the prescription still names the old movement). The
    /// catalog is next, for rows logged before the snapshot existed. The programme's prescriptions
    /// are the last resort. A set that resolves nowhere is skipped — unchanged from before, but it
    /// is now a genuinely rare case rather than the norm for anything typed in by hand.
    private static func muscles(for log: SetLog,
                                prescribed: [String: (primary: Muscle, secondary: [Muscle])])
    -> (primary: Muscle, secondary: [Muscle])? {
        if let primary = log.primaryMuscle {
            return (primary, log.secondaryMuscles)
        }
        if let def = ExerciseCatalog.shared.exercise(id: log.exerciseID) {
            return (def.primaryMuscle, def.secondaryMuscles)
        }
        return prescribed[log.exerciseID]
    }
}

/// The workout list needs session flags only. Never fault in set logs to open Block.
struct ProgrammeSchedule {
    enum Status: Int {
        case upcoming, next, skipped, travel, completed
    }

    let week: Int
    let nextDayIndex: Int?
    let isComplete: Bool
    let resolvedCount: Int
    private let results: [Int: [Int: Status]]

    init(programme: Programme, sessions: [WorkoutSession]) {
        let indices = programme.sortedDays.map(\.dayIndex)
        let totalWeeks = max(1, programme.totalWeeks)
        var results: [Int: [Int: Status]] = [:]
        for session in sessions where WorkoutService.resolvesProgrammeSlot(session)
            && (1...totalWeeks).contains(session.week) && indices.contains(session.dayIndex) {
            let status: Status = session.isSkipped ? .skipped : session.isTravel ? .travel : .completed
            // A real workout wins if duplicate sessions also include a skip or travel cover.
            let existing = results[session.week]?[session.dayIndex] ?? .upcoming
            if status.rawValue > existing.rawValue {
                results[session.week, default: [:]][session.dayIndex] = status
            }
        }
        self.results = results
        resolvedCount = results.values.reduce(0) { $0 + $1.count }
        let current = (1...totalWeeks).first { (results[$0]?.count ?? 0) < indices.count }
        week = current ?? totalWeeks
        isComplete = current == nil && !indices.isEmpty
        let currentResults = results[current ?? totalWeeks] ?? [:]
        nextDayIndex = indices.first { currentResults[$0] == nil }
    }

    func result(week: Int, dayIndex: Int) -> Status? {
        results[week]?[dayIndex]
    }

    func status(for dayIndex: Int) -> Status {
        result(week: week, dayIndex: dayIndex) ?? (dayIndex == nextDayIndex ? .next : .upcoming)
    }

    func resolvedCount(in week: Int) -> Int { results[week]?.count ?? 0 }
}

/// The more expensive history used by Plan details is read only when the sheet is open.
struct ProgrammeDashboardSnapshot: Sendable {
    let insight: ProgrammeInsightSnapshot
    let adaptations: [ProgrammeAdaptation]
}

@MainActor
enum ProgrammeInsights {
    nonisolated static func snapshot(programme: Programme, sessions: [WorkoutSession], now: Date = Date())
    -> ProgrammeInsightSnapshot {
        let days = programme.sortedDays
        let totalWeeks = max(1, programme.totalWeeks)
        let totalSlots = totalWeeks * days.count
        let schedule = ProgrammeSchedule(programme: programme, sessions: sessions)
        let isComplete = schedule.isComplete
        let currentWeek = schedule.week
        let currentDayIndex = schedule.nextDayIndex ?? days.first?.dayIndex ?? 0
        let position = programme.position(week: currentWeek)

        let blockSessions = sessions.filter {
            $0.isComplete && !$0.isTravel && !$0.isBonus &&
            (1...totalWeeks).contains($0.week) &&
            programme.position(week: $0.week).blockNumber == position.blockNumber
        }
        let standingExerciseIDs = Set(days.flatMap(\.sortedPrescriptions)
            .filter { !$0.oneOff }
            .map(\.exerciseID))
        var trainedExerciseIDs = Set<String>()
        var recordSets = 0
        for session in blockSessions {
            // No ordering is needed for either metric. Touch the prefetched relationship exactly
            // once per session instead of sorting it twice.
            for log in session.setLogs ?? [] where !log.isWarmup && log.completed {
                if standingExerciseIDs.contains(log.exerciseID) {
                    trainedExerciseIDs.insert(log.exerciseID)
                }
                if log.isPR { recordSets += 1 }
            }
        }

        var advancedExerciseIDs = Set<String>()
        for prescription in days.flatMap(\.sortedPrescriptions)
        where !prescription.oneOff && trainedExerciseIDs.contains(prescription.exerciseID) {
            let loadAdvanced = WorkoutService.isHarderLoad(
                prescription.currentLoad,
                than: prescription.blockStartLoad,
                mode: prescription.loadMode
            )
            let targetAdvanced = prescription.currentRepTarget > prescription.repMin
            if loadAdvanced || targetAdvanced { advancedExerciseIDs.insert(prescription.exerciseID) }
        }

        let sessionsUntilDeload: Int?
        if position.isDeload {
            sessionsUntilDeload = 0
        } else if let deloadWeek = (currentWeek...totalWeeks).first(where: {
            programme.position(week: $0).isDeload
        }) {
            sessionsUntilDeload = (currentWeek..<deloadWeek).reduce(0) { count, week in
                count + days.count - schedule.resolvedCount(in: week)
            }
        } else {
            sessionsUntilDeload = nil
        }

        // A rolling four-week training rate. Use at least a seven-day denominator early in a
        // programme so two workouts in the first 48 hours are not presented as an absurd cadence.
        let calendar = Calendar.current
        let fourWeeksAgo = calendar.date(byAdding: .day, value: -28, to: now) ?? now
        let windowStart = max(programme.startDate, fourWeeksAgo)
        let elapsedDays = max(7, min(28, calendar.dateComponents([.day], from: windowStart, to: now).day ?? 7))
        let completedInWindow = sessions.filter {
            $0.isComplete && $0.date >= windowStart && $0.date <= now
        }.count
        let cadence = Double(completedInWindow) / Double(elapsedDays) * 7
        let scheduledInWindow = sessions.filter {
            $0.isComplete && !$0.isBonus && $0.countsTowardProgrammeWeek && $0.date >= windowStart && $0.date <= now
        }.count
        let scheduledCadence = Double(scheduledInWindow) / Double(elapsedDays) * 7
        let forecastPace = scheduledCadence >= 0.25 ? scheduledCadence : Double(max(1, days.count))
        let projectedFinish = isComplete ? nil : calendar.date(
            byAdding: .day,
            value: Int(ceil(Double(max(0, totalSlots - schedule.resolvedCount)) / forecastPace * 7)),
            to: now
        )

        return ProgrammeInsightSnapshot(
            currentWeek: currentWeek,
            currentDayIndex: currentDayIndex,
            currentBlock: position.blockNumber,
            resolvedSlots: schedule.resolvedCount,
            totalSlots: totalSlots,
            sessionsRemaining: max(0, totalSlots - schedule.resolvedCount),
            sessionsUntilDeload: sessionsUntilDeload,
            completedWorkoutsInBlock: blockSessions.count,
            liftsAdvancedInBlock: advancedExerciseIDs.count,
            liftsHeldInBlock: max(0, trainedExerciseIDs.count - advancedExerciseIDs.count),
            personalRecordSetsInBlock: recordSets,
            cadencePerWeek: cadence,
            projectedFinish: projectedFinish,
            isComplete: isComplete
        )
    }

    nonisolated static func recentAdaptations(programme: Programme, sessions: [WorkoutSession])
    -> [ProgrammeAdaptation] {
        let eligible = sessions
            .filter { $0.isComplete && !$0.isTravel && !$0.isBonus && $0.date >= (programme.baselineResetAt ?? .distantPast) }
            .sorted { $0.date > $1.date }

        var latestByDay: [Int: WorkoutSession] = [:]
        for session in eligible where latestByDay[session.dayIndex] == nil {
            latestByDay[session.dayIndex] = session
        }

        var adaptations: [ProgrammeAdaptation] = []
        for day in programme.sortedDays {
            guard let session = latestByDay[day.dayIndex] else { continue }
            let logsByOrder = Dictionary(grouping: (session.setLogs ?? []).filter {
                !$0.isWarmup && $0.completed && $0.countsForProgression
            }, by: \.order)
            let completedPosition = programme.position(week: session.week)
            let nextPosition = programme.position(week: session.week + 1)

            for prescription in day.sortedPrescriptions where !prescription.oneOff {
                let logs = (logsByOrder[prescription.order] ?? []).filter {
                    $0.exerciseID == prescription.exerciseID
                }
                guard !logs.isEmpty else { continue }

                let performedLoad: Double
                if prescription.loadMode == .assisted {
                    performedLoad = logs.map(\.actualLoad).min() ?? prescription.currentLoad
                } else {
                    performedLoad = logs.map(\.actualLoad).max() ?? prescription.currentLoad
                }
                let previousRepTarget = logs.map(\.prescribedReps).max() ?? prescription.repMin
                let sameLoad = abs(prescription.currentLoad - performedLoad) < 0.01

                let kind: ProgrammeAdaptation.Kind
                if nextPosition.isDeload {
                    kind = .deload
                } else if nextPosition.blockNumber > completedPosition.blockNumber {
                    kind = .newBlock(nextPosition.blockNumber)
                } else if WorkoutService.isHarderLoad(
                    prescription.currentLoad,
                    than: performedLoad,
                    mode: prescription.loadMode
                ) {
                    kind = .load
                } else if sameLoad && prescription.currentRepTarget > previousRepTarget {
                    kind = .reps
                } else if !sameLoad {
                    kind = .backoff
                } else {
                    kind = .hold
                }

                adaptations.append(ProgrammeAdaptation(
                    id: "\(session.week)-\(day.dayIndex)-\(prescription.order)",
                    date: session.date,
                    week: session.week,
                    exerciseName: prescription.exerciseName,
                    kind: kind,
                    nextLoad: prescription.currentLoad,
                    nextRepTarget: prescription.currentRepTarget,
                    loadMode: prescription.loadMode,
                    metric: prescription.metric,
                    loadIncrement: prescription.loadIncrement,
                    isPersonalRecord: logs.contains(where: \.isPR)
                ))
            }
        }

        // Prefer actual changes over routine holds, but keep a couple of holds available when the
        // latest workouts produced no progression — that is still useful programme information.
        return adaptations.sorted { left, right in
            if left.date != right.date { return left.date > right.date }
            if left.kind == .hold && right.kind != .hold { return false }
            if left.kind != .hold && right.kind == .hold { return true }
            return left.id < right.id
        }
    }

    /// Builds all history-derived Programme-tab state in one pass. This is deliberately separate
    /// from the live @Model objects rendered by the view: the caller can run it on a ModelActor and
    /// hand SwiftUI a small immutable value.
    nonisolated static func dashboard(programme: Programme, sessions: [WorkoutSession],
                                      now: Date = Date()) -> ProgrammeDashboardSnapshot {
        let insight = snapshot(programme: programme, sessions: sessions, now: now)
        let allAdaptations = recentAdaptations(programme: programme, sessions: sessions)
        let changes = allAdaptations.filter { $0.kind != .hold }
        let adaptations = Array((changes + allAdaptations.filter { $0.kind == .hold }).prefix(5))

        return ProgrammeDashboardSnapshot(insight: insight, adaptations: adaptations)
    }
}

/// A fresh ModelContext on SwiftData's model executor keeps CloudKit relationship materialisation
/// off the UI actor. On a several-week history this is the difference between an ordinary loading
/// state and a frozen tab bar.
@ModelActor
actor ProgrammeDashboardReader {
    func read(programmeID: String, now: Date = Date()) -> ProgrammeDashboardSnapshot? {
        let programmeDescriptor = FetchDescriptor<Programme>(
            predicate: #Predicate { $0.uuid == programmeID }
        )
        guard let programme = try? modelContext.fetch(programmeDescriptor).first else { return nil }

        var sessionDescriptor = FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == programmeID },
            sortBy: [SortDescriptor(\WorkoutSession.date, order: .reverse)]
        )
        sessionDescriptor.relationshipKeyPathsForPrefetching = [\WorkoutSession.setLogs]
        let sessions = (try? modelContext.fetch(sessionDescriptor)) ?? []
        return ProgrammeInsights.dashboard(programme: programme, sessions: sessions, now: now)
    }
}

/// The visible block can be shorter than a full wave at the end of the plan.
/// Essentials and Rebuild each have a single continuous timeline.
struct TrainingBlock {
    let weeks: ClosedRange<Int>
    let week: Int
    var length: Int { weeks.count }

    init(programme: Programme, week: Int) {
        let total = max(1, programme.totalWeeks)
        let current = min(total, max(1, week))
        if programme.isRebuild || programme.isEssentials {
            weeks = 1...total
            self.week = current
        } else {
            let position = programme.position(week: current)
            let first = current - position.weekInBlock + 1
            weeks = first...min(total, first + position.accumulationWeeksInBlock)
            self.week = position.weekInBlock
        }
    }
}
