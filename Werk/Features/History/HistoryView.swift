import SwiftUI
import SwiftData
import Charts

/// Logged history + estimated-1RM trend per exercise (the real strength curve under the wave).
struct HistoryView: View {
    let programme: Programme
    @Query private var sessions: [WorkoutSession]

    init(programme: Programme) {
        self.programme = programme
        let id = programme.uuid
        _sessions = Query(
            filter: #Predicate<WorkoutSession> { $0.programmeID == id && $0.isComplete },
            sort: \.date, order: .forward
        )
    }

    /// Best e1RM per exercise per session date, grouped by exercise name.
    private var trends: [(exercise: String, points: [(date: Date, e1rm: Double)])] {
        var byExercise: [String: [(Date, Double)]] = [:]
        for session in sessions {
            var bestThisSession: [String: Double] = [:]
            for log in session.sortedLogs where !log.isWarmup && log.completed {
                let e = log.e1RM
                if e > (bestThisSession[log.exerciseName] ?? 0) {
                    bestThisSession[log.exerciseName] = e
                }
            }
            for (name, e) in bestThisSession {
                byExercise[name, default: []].append((session.date, e))
            }
        }
        return byExercise
            .map { (exercise: $0.key, points: $0.value.map { (date: $0.0, e1rm: $0.1) }) }
            .filter { $0.points.count >= 1 }
            .sorted { $0.points.count > $1.points.count }
    }

    var body: some View {
        NavigationStack {
            if sessions.isEmpty {
                ContentUnavailableView("No history yet",
                                       systemImage: "chart.line.uptrend.xyaxis",
                                       description: Text("Complete a session and your estimated-1RM trend will appear here."))
                    .navigationTitle("Progress")
            } else {
                List {
                    Section("Sessions completed") {
                        LabeledContent("Total", value: "\(sessions.count)")
                        if let last = sessions.last {
                            LabeledContent("Latest", value: "Week \(last.week) · \(last.dayName)")
                        }
                    }
                    ForEach(trends, id: \.exercise) { trend in
                        Section(trend.exercise) {
                            Chart(trend.points, id: \.date) { point in
                                LineMark(x: .value("Date", point.date), y: .value("e1RM", point.e1rm))
                                PointMark(x: .value("Date", point.date), y: .value("e1RM", point.e1rm))
                            }
                            .frame(height: 140)
                            .chartYAxisLabel("est. 1RM (\(programme.units.display.lowercased()))")
                        }
                    }
                }
                .navigationTitle("Progress")
            }
        }
    }
}
