import Foundation

/// One next-set decision for the workout screen, rest notification and every Live Activity surface.
@MainActor
enum WorkoutFlow {
    struct Cue: Equatable {
        var exercise = ""
        var order: Int?
        var setLabel: String?
        var preview: String?
    }

    static func workoutID(for session: WorkoutSession) -> String? {
        session.startedAt.map { "\(session.programmeID).\(session.week).\(session.dayIndex).\($0.timeIntervalSince1970)" }
    }

    /// Restore the last interaction, including a completed final set, rather than advancing to the
    /// next lift when rest expires. Anchor the whole card so its heading and set table stay together.
    static func scrollExerciseOrder(in session: WorkoutSession, availableOrders: [Int]) -> Int? {
        guard session.startedAt != nil, !session.isComplete, !session.isSkipped else { return nil }
        if let order = session.focusedExerciseOrder, availableOrders.contains(order) { return order }
        if let next = nextSet(in: session), availableOrders.contains(next.order) { return next.order }
        return availableOrders.first
    }

    static func resumableSession(in sessions: [WorkoutSession], programmeID: String, week: Int,
                                 countdown: RestCountdown?, now: Date = Date()) -> WorkoutSession? {
        let open = sessions.filter {
            $0.programmeID == programmeID && ($0.week == week || $0.isBonus) && !$0.isComplete && !$0.isSkipped
                && $0.recoveryActivity.isEmpty && $0.startedAt != nil
        }
        if let countdown, countdown.state.restEnd.map({ $0 > (countdown.state.pausedAt ?? now) }) == true,
           let match = open.first(where: { workoutID(for: $0) == countdown.workoutID }) { return match }
        return open.filter { $0.isPaused || Double($0.elapsedSeconds(at: now)) < RestActivityAttributes.maxDuration }
            .max { $0.startedAt! < $1.startedAt! }
    }

    static func hasRestSource(in session: WorkoutSession, order: Int, index: Int, exercise: String) -> Bool {
        !session.isComplete && !session.isSkipped
            && !(session.isRebuild && session.recovery.stoppedOrders.contains(order))
            && session.workingSets(forOrder: order).contains {
                $0.setIndex == index && $0.completed && $0.exerciseName == exercise
            }
    }

    static func nextSet(in session: WorkoutSession) -> SetLog? {
        guard !session.isComplete, !session.isSkipped else { return nil }
        let stopped = session.isRebuild ? Set(session.recovery.stoppedOrders) : []
        let remaining = session.sortedLogs.filter { !$0.isWarmup && !$0.completed && !stopped.contains($0.order) }
        guard let focus = session.focusedExerciseOrder else { return remaining.first }
        // Stay with the lift actually being performed. When finished, move forward from that lift,
        // wrapping back to any earlier unfinished work. Alternating lifts changes focus on each set.
        return remaining.first { $0.order == focus && $0.setIndex >= (session.focusedSetIndex ?? 0) }
            ?? remaining.first { $0.order == focus }
            ?? remaining.first { $0.order > focus }
            ?? remaining.first
    }

    static func cue(in session: WorkoutSession, programme: Programme, displayUnits: Units) -> Cue {
        guard let next = nextSet(in: session) else { return Cue() }
        let working = session.workingSets(forOrder: next.order)
        let numbered = working.filter { $0.countsForProgression || session.isExtraSession }
        let label: String?
        if !next.countsForProgression && !session.isExtraSession {
            switch next.specialSet {
            case .dropSet: label = "Drop set"
            case .restPause: label = "Rest-pause"
            case .myoReps: label = "Myo-reps"
            default: label = nil
            }
        } else if let index = numbered.firstIndex(where: { $0 === next }) {
            label = "Set \(index + 1) of \(numbered.count)"
        } else { label = nil }
        let increment = WorkoutService.loadIncrement(forOrder: next.order, in: session, programme: programme)
        let load = Format.load(next.actualLoad, units: programme.units, display: displayUnits,
                               increment: increment, mode: next.loadMode)
        let reps = next.actualReps > 0 ? next.actualReps : next.prescribedReps
        let amount = next.metric == .duration ? "\(load) · \(Format.hold(reps))" : "\(load) × \(reps)"
        let convention = next.loadMode == .total && next.unitCount > 1 ? " per hand" : ""
        return Cue(exercise: next.exerciseName, order: next.order, setLabel: label,
                   preview: "\(next.exerciseName) · \(amount)\(convention)")
    }

    static func restCue(after completed: SetLog, next: SetLog?) -> RestCue {
        // No remaining working sets means the workout needs no rest.
        guard let next else { return .finished }
        guard next.order == completed.order, next.setIndex > completed.setIndex else { return .full }
        switch next.specialSet {
        case .dropSet where !next.countsForProgression, .myoReps: return .none
        case .restPause where !next.countsForProgression: return .fixed(WorkoutService.restPauseIntraRestSeconds)
        default: return .full
        }
    }

    static func continuationLabel(for next: SetLog?) -> String? {
        guard let next else { return nil }
        switch next.specialSet {
        case .dropSet where !next.countsForProgression: return "drop set"
        case .myoReps: return "myo-reps"
        default: return nil
        }
    }
}

enum RestCue: Equatable {
    case finished
    case full
    case fixed(Int)
    case none
}
