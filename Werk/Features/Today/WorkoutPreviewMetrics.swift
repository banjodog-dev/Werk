import Foundation

/// Derived from today's rows, including substitutions and any changes to sets or rest.
struct WorkoutPreviewMetrics {
    let effort: String
    let minutes: Int
    let sets: Int
    let lifts: Int

    @MainActor
    init(logs: [SetLog], prescriptions: [Int: ExercisePrescription]) {
        let working = logs.filter { !$0.isWarmup }
        sets = WorkoutService.primarySetCount(in: working)
        lifts = Set(working.map(\.order)).count
        let targets = Set(working.map(Self.targetEffort))
        effort = targets.count == 1 ? targets.first ?? "—" : targets.isEmpty ? "—" : "Varies"

        // Estimate three seconds per rep and a minute to set up each lift. Use the
        // actual hold duration and rest rules, including no rest between drops.
        var seconds = lifts * 60
        for (index, log) in logs.enumerated() {
            let prescription = prescriptions[log.order]
            let sides = prescription?.unilateral == true ? 2 : 1
            // Drops have no rep prescription. Budget time without inventing a rep count.
            let work = log.metric == .duration ? log.prescribedReps : log.prescribedReps * 3
            seconds += (log.isDropContinuation ? 30 : work) * sides
            guard index + 1 < logs.count else { continue }
            if log.isWarmup {
                seconds += 45
                continue
            }
            switch WorkoutFlow.restCue(after: log, next: logs[index + 1]) {
            case .full: seconds += prescription?.restSeconds ?? 90
            case .fixed(let rest): seconds += rest
            case .none, .finished: break
            }
        }
        minutes = (seconds + 59) / 60
    }

    /// Clinical targets can be ranges. Normal targets can include half reps.
    static func targetEffort(_ log: SetLog) -> String {
        if log.prescribedRIRUpperBound != nil { return "RIR \(log.prescribedRIRLabel)" }
        return Format.rir(log.prescribedRIR)
    }
}
