import Foundation

/// Calendar volume includes extra workouts. Adherence only considers scheduled slots.
struct WeeklyHardSets: Identifiable, Sendable {
    let start: Date
    let count: Int
    var id: Date { start }

    static func series(in sessions: [WorkoutSession], now: Date = .now,
                       calendar: Calendar = .current) -> [Self] {
        var calendar = calendar
        calendar.firstWeekday = 2
        guard let monday = calendar.dateInterval(of: .weekOfYear, for: now)?.start else { return [] }
        let starts = (-5...0).compactMap { calendar.date(byAdding: .weekOfYear, value: $0, to: monday) }
        var counts: [Date: Int] = [:]
        for session in sessions where session.isComplete && !session.isSkipped
            && session.recoveryActivity.isEmpty && session.date <= now {
            guard let start = starts.last(where: { $0 <= session.date }) else { continue }
            // Match the effort threshold in MuscleFatigue. Timed holds have no measured RIR.
            for log in session.setLogs ?? [] where log.completed && !log.isWarmup
                && log.metric == .reps && log.actualReps > 0 && log.rir <= 2 {
                if session.isRebuild && !session.isTravel && !log.recoveryRIRConfirmed { continue }
                counts[start, default: 0] += 1
            }
        }
        return starts.map { Self(start: $0, count: counts[$0, default: 0]) }
    }
}

struct BlockAdherence: Sendable {
    let trained: Int
    let resolved: Int
    var fraction: Double? { resolved == 0 ? nil : Double(trained) / Double(resolved) }

    init(programme: Programme, sessions: [WorkoutSession]) {
        let schedule = ProgrammeSchedule(programme: programme, sessions: sessions)
        let block = TrainingBlock(programme: programme, week: schedule.week)
        let days = programme.sortedDays
        var completed = 0
        var skipped = 0
        for week in block.weeks where week <= schedule.week {
            for day in days {
                switch schedule.result(week: week, dayIndex: day.dayIndex) {
                case .completed, .travel: completed += 1
                case .skipped: skipped += 1
                default: break
                }
            }
        }
        trained = completed
        resolved = completed + skipped
    }
}
