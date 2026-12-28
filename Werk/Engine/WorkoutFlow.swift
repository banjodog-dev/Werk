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
        let logs = Dictionary(grouping: session.sortedLogs, by: \.order)
        return upcoming(in: session, sequence: session.displayOrder(for: Array(logs.keys)), logs: logs).current
    }

    /// Keep the focused set first, then follow the displayed slots, wrapping once. The "Next"
    /// badge and the working cue must agree even when the focused lift has just been finished.
    static func upcoming(in session: WorkoutSession, sequence: [Int], logs: [Int: [SetLog]])
        -> (current: SetLog?, nextOrder: Int?) {
        guard !session.isComplete, !session.isSkipped else { return (nil, nil) }
        let stopped = session.isRebuild ? Set(session.recovery.stoppedOrders) : []
        // A removed focus still marks where to resume. Restore it just for this walk so
        // the next surviving slot wins before wrapping to earlier work.
        var walk = sequence
        if let focus = session.focusedExerciseOrder, !walk.contains(focus) {
            walk = session.displayOrder(for: sequence + [focus])
        }
        let start = session.focusedExerciseOrder.flatMap { walk.firstIndex(of: $0) } ?? 0
        var current: SetLog?
        for order in walk[start...] + walk[..<start] where !stopped.contains(order) {
            let remaining = (logs[order] ?? []).filter { !$0.isWarmup && !$0.completed }
            guard let first = remaining.first else { continue }
            if current != nil { return (current, order) }
            if order == session.focusedExerciseOrder, let index = session.focusedSetIndex {
                current = remaining.first { $0.setIndex >= index } ?? first
            } else {
                current = first
            }
        }
        return (current, nil)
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
        let amount: String
        if next.needsDropReps { amount = load }
        else if next.metric == .duration { amount = "\(load) · \(Format.hold(reps))" }
        else { amount = "\(load) × \(reps)" }
        let convention = next.loadMode == .total && next.unitCount > 1 ? " per hand" : ""
        return Cue(exercise: next.exerciseName, order: next.order, setLabel: label,
                   preview: "\(next.exerciseName) · \(amount)\(convention)")
    }

    /// Both phone and Watch completions honour the same cluster and final-set rules.
    static func startRest(after log: SetLog, in session: WorkoutSession, card: Cue,
                          seconds: Int, timer: RestTimer) -> String? {
        let next = nextSet(in: session)
        let cue = restCue(after: log, next: next)
        switch cue {
        case .finished:
            timer.skip()
        case .full, .fixed:
            NotificationManager.requestAuthorization()
            let duration: Int
            if case .fixed(let fixed) = cue { duration = fixed } else { duration = seconds }
            timer.start(seconds: duration, exerciseName: log.exerciseName, order: log.order,
                        sourceSetIndex: log.setIndex, nextSet: card.preview,
                        nextExercise: card.exercise, nextSetLabel: card.setLabel)
        case .none:
            timer.skip()
            return continuationLabel(for: next) ?? "next set"
        }
        return nil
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
