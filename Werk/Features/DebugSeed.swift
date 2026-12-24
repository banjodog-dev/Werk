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
    /// `--bonus-setup` (with `--seed --essentials`): open the bonus focus sheet on Today.
    static var autoBonusSetup: Bool { ProcessInfo.processInfo.arguments.contains("--bonus-setup") }
    /// `--expand-days`: open Today's workout choice menu (week list, travel and bonus rows).
    static var autoExpandDays: Bool { ProcessInfo.processInfo.arguments.contains("--expand-days") }
    static var isScreenshotMode: Bool {
        autoRest || autoSwap || autoRunning || autoAdd || autoBonusSetup || autoExpandDays
            || ProcessInfo.processInfo.arguments.contains("--shot")
    }

    /// Initial tab index from `--tab N` (defaults to 0).
    static var initialTab: Int {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--tab"), i + 1 < args.count else { return 0 }
        return Int(args[i + 1]) ?? 0
    }

    static func seedIfRequested(context: ModelContext, existing: [Programme]) {
        guard isRequested, existing.isEmpty else { return }
        var input = TrainingInput(
            goal: .hypertrophy, experience: .intermediate, daysPerWeek: 4, sessionMinutes: 60,
            units: .kg, bodyweight: 82, equipment: [.barbell, .dumbbell, .machine, .cable, .pullupBar],
            injuries: "", likes: "", dislikes: ""
        )
        if ProcessInfo.processInfo.arguments.contains("--essentials") {
            input.essentials = true; input.daysPerWeek = 3
            WorkoutService.upsertTrainingProfile(input, context: context)
        }
        if ProcessInfo.processInfo.arguments.contains("--rebuild") {
            WorkoutService.upsertTrainingProfile(input, context: context)
            let programme = RebuildService.create(input: input, context: context)
            if ProcessInfo.processInfo.arguments.contains("--gap"),
               let session = WorkoutService.session(for: programme, week: 1, dayIndex: 0, context: context) {
                RebuildService.prepare(session, readiness: RebuildReadiness(), programme: programme, context: context)
                WorkoutService.start(session, context: context)
                for log in session.sortedLogs where !log.isWarmup {
                    log.completed = true; log.painScore = 0; log.recoveryRIRConfirmed = true
                }
                var recovery = session.recovery; recovery.post = RebuildPostSession(); session.recovery = recovery
                WorkoutService.complete(session, programme: programme, context: context)
                let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
                session.date = yesterday; session.startedAt = yesterday.addingTimeInterval(-2700)
                session.durationSeconds = 2700
                recovery = session.recovery; recovery.completedAt = yesterday; recovery.readinessDate = yesterday
                session.recovery = recovery
                try? context.save()
            }
            return
        }
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input), into: context)
        // `--raw-day-names`: store camelCase template keys ("fullBodyA", "upperB") the way old AI
        // programmes did, so sessions copy them too. RootView's launch repair should fix them.
        if ProcessInfo.processInfo.arguments.contains("--raw-day-names") {
            for day in programme.sortedDays {
                let words = day.name.split(separator: " ")
                day.name = (words.first?.lowercased() ?? "") + words.dropFirst().joined()
            }
            try? context.save()
        }

        // Log a handful of sessions so Progress has a trend to draw.
        var demoSessions: [WorkoutSession] = []
        for _ in 0..<(daysBeforeMonday.count + daysBeforeNow.count) {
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
            demoSessions.append(session)
        }

        // `--gap`: backdate completed sessions to simulate returning from a trip (triggers re-entry).
        if ProcessInfo.processInfo.arguments.contains("--gap") {
            let id = programme.uuid
            let completed = (try? context.fetch(
                FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.programmeID == id && $0.isComplete })
            )) ?? []
            for s in completed { s.date = Date().addingTimeInterval(-15 * 86_400) }
            try? context.save()
        } else {
            backdateDemo(demoSessions, programme: programme)
            try? context.save()
        }

        // `--complete`: resolve every remaining slot so Today shows "Programme complete"
        // (it also offers the bonus workout).
        if ProcessInfo.processInfo.arguments.contains("--complete") {
            let firstOpenWeek = WorkoutService.nextUp(for: programme, context: context).week
            if firstOpenWeek <= programme.totalWeeks {
                for week in firstOpenWeek...programme.totalWeeks {
                    WorkoutService.skipRemainingWeek(programme: programme, week: week, context: context)
                }
            }
        }
    }

    private static let daysBeforeMonday = [13, 10, 7, 4]
    private static let daysBeforeNow = [2, 1]

    // Shift the timeline after progression so no intermediate session appears
    // to follow a long break. As in WorkoutService.start, date is the start.
    static func backdateDemo(_ sessions: [WorkoutSession], programme: Programme, now: Date = .now) {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        guard let startOfCurrentWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start else { return }

        // Spread Week 1 over the previous two weeks. Week 2 must never cross Monday.
        let weekOne = daysBeforeMonday.compactMap {
            calendar.date(byAdding: .day, value: -$0, to: startOfCurrentWeek)
        }
        let weekTwo = daysBeforeNow.map {
            max(startOfCurrentWeek, calendar.date(byAdding: .day, value: -$0, to: now) ?? now)
        }
        for (session, start) in zip(sessions, weekOne + weekTwo) {
            session.date = start
            session.startedAt = start
            session.endedAt = start.addingTimeInterval(Double(session.durationSeconds))
        }
        if let first = sessions.first { programme.startDate = first.date }
    }
}
#endif
