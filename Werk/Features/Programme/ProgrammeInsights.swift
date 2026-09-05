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

/// Everything the Programme tab needs from workout history, built once on a background
/// SwiftData actor. Keeping this as a Sendable value prevents relationship faults from leaking into
/// SwiftUI's body evaluation, where they used to be repeated for every card on the screen.
struct ProgrammeDashboardSnapshot: Sendable {
    let insight: ProgrammeInsightSnapshot
    let adaptations: [ProgrammeAdaptation]
    let resolvedWeeks: Set<Int>
    let weekPlan: WorkoutService.WeekPlan?
    let skippedDayIndices: Set<Int>
}

@MainActor
enum ProgrammeInsights {
    private struct Slot: Hashable {
        let week: Int
        let dayIndex: Int
    }

    nonisolated static func snapshot(programme: Programme, sessions: [WorkoutSession], now: Date = Date())
    -> ProgrammeInsightSnapshot {
        let days = programme.sortedDays
        let dayIndices = Set(days.map(\.dayIndex))
        let totalWeeks = max(1, programme.totalWeeks)
        let totalSlots = totalWeeks * days.count

        let resolved = Set(sessions.compactMap { session -> Slot? in
            guard (session.isSkipped || (session.isComplete && session.countsTowardProgrammeWeek)),
                  (1...totalWeeks).contains(session.week),
                  dayIndices.contains(session.dayIndex) else { return nil }
            return Slot(week: session.week, dayIndex: session.dayIndex)
        })

        var next: Slot?
        outer: for week in 1...totalWeeks {
            for day in days where !resolved.contains(Slot(week: week, dayIndex: day.dayIndex)) {
                next = Slot(week: week, dayIndex: day.dayIndex)
                break outer
            }
        }

        let isComplete = next == nil && totalSlots > 0
        let currentWeek = min(next?.week ?? totalWeeks, totalWeeks)
        let currentDayIndex = next?.dayIndex ?? days.first?.dayIndex ?? 0
        let position = Periodization.position(week: currentWeek,
                                              accumulationWeeks: programme.accumulationWeeks)

        let blockSessions = sessions.filter {
            $0.isComplete && !$0.isTravel &&
            (1...totalWeeks).contains($0.week) &&
            Periodization.position(week: $0.week,
                                   accumulationWeeks: programme.accumulationWeeks).blockNumber == position.blockNumber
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
            Periodization.position(week: $0,
                                   accumulationWeeks: programme.accumulationWeeks).isDeload
        }) {
            sessionsUntilDeload = (currentWeek..<deloadWeek).reduce(0) { count, week in
                count + days.filter { !resolved.contains(Slot(week: week, dayIndex: $0.dayIndex)) }.count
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
        let forecastPace = cadence >= 0.25 ? cadence : Double(max(1, days.count))
        let projectedFinish = isComplete ? nil : calendar.date(
            byAdding: .day,
            value: Int(ceil(Double(max(0, totalSlots - resolved.count)) / forecastPace * 7)),
            to: now
        )

        return ProgrammeInsightSnapshot(
            currentWeek: currentWeek,
            currentDayIndex: currentDayIndex,
            currentBlock: position.blockNumber,
            resolvedSlots: resolved.count,
            totalSlots: totalSlots,
            sessionsRemaining: max(0, totalSlots - resolved.count),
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
            .filter { $0.isComplete && !$0.isTravel }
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
            let completedPosition = Periodization.position(
                week: session.week,
                accumulationWeeks: programme.accumulationWeeks
            )
            let nextPosition = Periodization.position(
                week: session.week + 1,
                accumulationWeeks: programme.accumulationWeeks
            )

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

        let days = programme.sortedDays
        let dayIndices = Set(days.map(\.dayIndex))
        let resolvedWeeks = Set((1...max(1, programme.totalWeeks)).filter { week in
            let resolvedDays = Set(sessions.compactMap { session -> Int? in
                guard session.week == week,
                      session.isSkipped || (session.isComplete && session.countsTowardProgrammeWeek),
                      dayIndices.contains(session.dayIndex) else { return nil }
                return session.dayIndex
            })
            return !dayIndices.isEmpty && resolvedDays.count == dayIndices.count
        })

        let currentResolvers = sessions.filter {
            $0.week == insight.currentWeek
                && ($0.isSkipped || ($0.isComplete && $0.countsTowardProgrammeWeek))
        }
        let skippedDayIndices = Set(currentResolvers.filter(\.isSkipped).map(\.dayIndex))
        let weekPlan: WorkoutService.WeekPlan?
        if insight.isComplete {
            weekPlan = nil
        } else {
            let schedules = days.map { day -> WorkoutService.DaySchedule in
                let resolvers = currentResolvers.filter { $0.dayIndex == day.dayIndex }
                let lastCompleted = sessions.lazy
                    .filter { $0.dayIndex == day.dayIndex && $0.isComplete && !$0.isTravel }
                    .map(\.date).max()
                return WorkoutService.DaySchedule(
                    dayIndex: day.dayIndex,
                    name: day.name,
                    resolvedThisWeek: !resolvers.isEmpty,
                    resolvedByTravel: !resolvers.isEmpty && resolvers.allSatisfy(\.isTravel),
                    lastCompleted: lastCompleted
                )
            }
            let recommended = schedules.first { !$0.resolvedThisWeek }?.dayIndex
                ?? insight.currentDayIndex
            weekPlan = WorkoutService.WeekPlan(
                week: insight.currentWeek,
                recommendedDayIndex: recommended,
                days: schedules
            )
        }

        return ProgrammeDashboardSnapshot(
            insight: insight,
            adaptations: adaptations,
            resolvedWeeks: resolvedWeeks,
            weekPlan: weekPlan,
            skippedDayIndices: skippedDayIndices
        )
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
