import Foundation

/// Value-only history reduction. Loads must already share a unit; effective load includes
/// the logged bodyweight/implement snapshot. Equal scores prefer the newest session,
/// then the lowest set index, then the stable set identifier.
enum ExerciseCompanionHistory {
    struct Entry: Sendable {
        let id: String
        let sessionID: String
        let date: Date
        let setIndex: Int
        let load: Double
        let effectiveLoad: Double
        let reps: Int
        let rir: Double
        var isWarmup = false
        var completed = true
        var sessionComplete = true
        var isDuration = false

        nonisolated var e1RM: Double {
            Estimators.e1RM(load: effectiveLoad, reps: reps, rir: rir)
        }
    }

    struct Summary: Identifiable, Sendable {
        let id: String
        let date: Date
        let best: Entry
    }

    struct Result: Sendable {
        var sessions: [Summary] = [] // newest first
        var best: Entry?
        nonisolated var chartPoints: [Summary] { sessions.reversed() }
    }

    nonisolated static func historyForReload(_ previous: Result, previousExerciseID: String?,
                                             exerciseID: String) -> Result {
        previousExerciseID == exerciseID ? previous : Result()
    }

    nonisolated static func summarize(_ entries: [Entry], excluding currentSessionID: String,
                                      limit: Int = 5) -> Result {
        let eligible = entries.filter {
            $0.sessionID != currentSessionID && $0.sessionComplete && $0.completed
                && !$0.isWarmup && !$0.isDuration && $0.e1RM.isFinite && $0.e1RM > 0
        }
        let ranked = eligible.sorted { lhs, rhs in
            if lhs.e1RM != rhs.e1RM { return lhs.e1RM > rhs.e1RM }
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            if lhs.setIndex != rhs.setIndex { return lhs.setIndex < rhs.setIndex }
            return lhs.id < rhs.id
        }
        var seen = Set<String>()
        let sessions = ranked.filter { seen.insert($0.sessionID).inserted }.map {
            Summary(id: $0.sessionID, date: $0.date, best: $0)
        }.sorted {
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.id < $1.id
        }
        return Result(sessions: Array(sessions.prefix(max(0, limit))), best: ranked.first)
    }
}
