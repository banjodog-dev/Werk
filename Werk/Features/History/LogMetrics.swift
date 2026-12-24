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
    enum Slot: Sendable { case trained, skipped, remaining }
    let slots: [Slot]
    let week: Int
    let trained: Int
    let resolved: Int
    var fraction: Double? { resolved == 0 ? nil : Double(trained) / Double(resolved) }

    init(programme: Programme, sessions: [WorkoutSession]) {
        let schedule = ProgrammeSchedule(programme: programme, sessions: sessions)
        let block = TrainingBlock(programme: programme, week: schedule.week)
        let days = programme.sortedDays
        week = schedule.week
        var results: [Slot] = []
        for week in block.weeks {
            for day in days {
                let status = week <= schedule.week ? schedule.result(week: week, dayIndex: day.dayIndex) : nil
                switch status {
                case .completed, .travel: results.append(.trained)
                case .skipped: results.append(.skipped)
                default: results.append(.remaining)
                }
            }
        }
        slots = results
        trained = results.count { $0 == .trained }
        resolved = results.count { $0 != .remaining }
    }
}

/// A training summary, derived from the same session and muscle data as the detail views.
struct LogMetrics: Sendable {
    struct Recovery: Identifiable, Sendable {
        let muscle: Muscle
        let fraction: Double
        var id: Muscle { muscle }
    }

    let weeks: [WeeklyHardSets]
    let target: Int
    let adherence: BlockAdherence
    let muscles: [Recovery]
    let trend: LiftTrend?
    let readiness: TrainingReadiness
    let headline: String
    let detail: String

    init(programme: Programme, sessions: [WorkoutSession], experience: Experience, now: Date = .now) {
        let resolved = sessions.filter { $0.date <= now && $0.recoveryActivity.isEmpty }
        let workouts = resolved.filter { $0.isComplete && !$0.isSkipped }
        let block = BlockAdherence(programme: programme, sessions: resolved)
        adherence = block
        weeks = WeeklyHardSets.series(in: workouts, now: now)
        // A deload or an easier opening week doesn't prescribe hard sets.
        let effort = programme.isRebuild ? RebuildPhase.at(week: block.week).rir
            : Periodization.targetRIR(at: programme.position(week: block.week))
        target = effort > 2 ? 0 : programme.sortedDays.flatMap(\.sortedPrescriptions)
            .filter { !$0.oneOff && $0.metric == .reps }
            .reduce(0) { $0 + $1.sets }

        let volume = WeeklyMuscleVolume(sessions: workouts, programme: programme, now: now)
        // Credits already decay with time. At the muscle map's ceiling recovery is 60%,
        // then approaches 20% smoothly as more work accumulates.
        var recovery: [Recovery] = volume.credits.map { muscle, credit in
            let ceiling = MuscleFatigue.bands(for: muscle, experience: experience).mrv
            return Recovery(muscle: muscle, fraction: 0.2 + 0.8 / (1 + credit / ceiling))
        }
        recovery.sort {
            $0.fraction == $1.fraction ? $0.muscle.rawValue < $1.muscle.rawValue : $0.fraction < $1.fraction
        }
        muscles = Array(recovery.prefix(3))
        let hardSets = weeks.last?.count ?? 0
        readiness = TrainingReadiness(adherence: block.fraction, hardSets: hardSets, target: target,
                                      recovery: muscles.map(\.fraction), hasWorkouts: !workouts.isEmpty)
        // Prefer the longest measured series. Ties already sort by exercise name.
        trend = LiftTrend.series(in: workouts).first
        if workouts.isEmpty {
            headline = "Your first session starts the trend"
            detail = "Complete a workout to see your training score."
        } else {
            if let trend, let first = trend.points.first, let last = trend.points.last,
               first.e1rm > 0, last.e1rm / first.e1rm >= 1.005 {
                let gain = (last.e1rm / first.e1rm - 1).formatted(.percent.precision(.fractionLength(0)))
                headline = "\(trend.exercise) e1RM rose \(gain)"
            } else if block.resolved > 0 {
                headline = "\(block.trained) of \(block.resolved) sessions on plan"
            } else {
                headline = "\(hardSets) hard sets this week"
            }
            detail = target > 0 ? "\(hardSets) of \(target) planned hard sets this week"
                : "No hard sets prescribed this week"
        }
    }

    static func tonnage(_ session: WorkoutSession) -> Double {
        (session.setLogs ?? []).reduce(0) { sum, log in
            guard log.completed, !log.isWarmup, log.metric == .reps else { return sum }
            return sum + log.effectiveLoad * Double(log.actualReps)
        }
    }
}

/// Coaching heuristic only. Adherence carries 40%, weekly volume and recovery 30% each.
/// Never reward excess volume or assume the athlete is rested before the first workout.
struct TrainingReadiness: Sendable {
    let consistency: Double
    let volume: Double
    let recovery: Double
    let score: Int?
    let status: String

    init(adherence: Double?, hardSets: Int, target: Int, recovery fractions: [Double], hasWorkouts: Bool) {
        consistency = adherence ?? 0
        volume = target > 0 ? min(1, Double(hardSets) / Double(target)) : 0
        recovery = fractions.isEmpty ? (hasWorkouts ? 1 : 0) : fractions.reduce(0, +) / Double(fractions.count)
        guard hasWorkouts else {
            score = nil
            status = "Building"
            return
        }
        // Omit the volume component when no hard work is prescribed.
        let volumeWeight = target > 0 ? 30.0 : 0.0
        let weighted = 40 * consistency + volumeWeight * volume + 30 * recovery
        let value = Int((100 * weighted / (70 + volumeWeight)).rounded())
        score = value
        let overload = recovery < 0.25 || (target > 0 && Double(hardSets) > 1.25 * Double(target))
        status = overload ? "High load" : value >= 75 ? "Ready" : "Building"
    }
}
