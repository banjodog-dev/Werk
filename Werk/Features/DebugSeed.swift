#if DEBUG
import Foundation
import SwiftData

/// DEBUG-only helper to seed a demo programme and some logged history from launch arguments,
/// so the UI can be screenshotted without manual onboarding. Never compiled into release.
@MainActor
enum DebugSeed {
    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("--seed") }

    /// Screenshot helpers: auto-start the rest timer / auto-open the swap sheet on appear.
    static var autoRest: Bool { ProcessInfo.processInfo.arguments.contains("--rest") }
    static var autoSwap: Bool { ProcessInfo.processInfo.arguments.contains("--swap") }
    static var isScreenshotMode: Bool { autoRest || autoSwap }

    /// Initial tab index from `--tab N` (defaults to 0).
    static var initialTab: Int {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--tab"), i + 1 < args.count else { return 0 }
        return Int(args[i + 1]) ?? 0
    }

    static func seedIfRequested(context: ModelContext, existing: [Programme]) {
        guard isRequested, existing.isEmpty else { return }
        let input = TrainingInput(
            goal: .hypertrophy, experience: .intermediate, daysPerWeek: 4, sessionMinutes: 60,
            units: .kg, bodyweight: 82, equipment: [.barbell, .dumbbell, .machine, .cable, .pullupBar],
            injuries: "", likes: "", dislikes: ""
        )
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)

        // Log a handful of sessions so Progress has a trend to draw.
        for _ in 0..<6 {
            let next = WorkoutService.nextUp(for: programme, context: context)
            guard next.week <= programme.totalWeeks,
                  let session = WorkoutService.session(for: programme, week: next.week, dayIndex: next.dayIndex, context: context)
            else { break }
            for log in session.sortedLogs where !log.isWarmup {
                // Hit the top of the prescribed range with 1 in reserve — steady progression.
                log.actualReps = max(log.prescribedReps, 1)
                log.rir = 1
                log.completed = true
            }
            WorkoutService.complete(session, programme: programme, context: context)
        }
    }
}
#endif
