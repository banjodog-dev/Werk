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
    static var autoRunning: Bool { ProcessInfo.processInfo.arguments.contains("--running") }
    static var autoAdd: Bool { ProcessInfo.processInfo.arguments.contains("--add") }
    static var isScreenshotMode: Bool {
        autoRest || autoSwap || autoRunning || autoAdd || ProcessInfo.processInfo.arguments.contains("--shot")
    }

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
            WorkoutService.start(session, context: context)        // completion now requires a started session
            session.startedAt = Date().addingTimeInterval(-2700)    // ~45 min so duration looks real
            for log in session.sortedLogs where !log.isWarmup {
                // Hit the top of the prescribed range with 1 in reserve — steady progression.
                log.actualReps = max(log.prescribedReps, 1)
                log.rir = 1
                log.completed = true
            }
            WorkoutService.complete(session, programme: programme, context: context)
        }

        // `--gap`: backdate completed sessions to simulate returning from a trip (triggers re-entry).
        if ProcessInfo.processInfo.arguments.contains("--gap") {
            let id = programme.uuid
            let completed = (try? context.fetch(
                FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.programmeID == id && $0.isComplete })
            )) ?? []
            for s in completed { s.date = Date().addingTimeInterval(-15 * 86_400) }
            try? context.save()
        }
    }
}
#endif
