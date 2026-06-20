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
                if e > (bestThisSession[log.exerciseName] ?? 0) { bestThisSession[log.exerciseName] = e }
            }
            for (name, e) in bestThisSession { byExercise[name, default: []].append((session.date, e)) }
        }
        return byExercise
            .map { (exercise: $0.key, points: $0.value.map { (date: $0.0, e1rm: $0.1) }) }
            .filter { $0.points.count >= 1 }
            .sorted { $0.points.count > $1.points.count }
    }

    var body: some View {
        WerkScreen(title: "Progress") {
            if sessions.isEmpty {
                CardSection {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("No history yet", systemImage: "chart.line.uptrend.xyaxis")
                            .font(.headline).foregroundStyle(.white)
                        Text("Complete a session and your estimated-1RM trend will appear here.")
                            .font(.subheadline).foregroundStyle(Theme.secondaryText)
                    }
                }
            } else {
                CardSection(title: "Sessions completed") {
                    InfoRow(label: "Total", value: "\(sessions.count)")
                    if let last = sessions.last {
                        InfoRow(label: "Latest", value: "Week \(last.week) · \(last.dayName)")
                    }
                }

                ForEach(trends, id: \.exercise) { trend in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(trend.exercise).font(.serif(22)).foregroundStyle(.white)
                        Chart(trend.points, id: \.date) { point in
                            LineMark(x: .value("Date", point.date), y: .value("e1RM", point.e1rm))
                                .foregroundStyle(Theme.accentGradient)
                            PointMark(x: .value("Date", point.date), y: .value("e1RM", point.e1rm))
                                .foregroundStyle(Theme.accentGradient)
                        }
                        .frame(height: 150)
                        .chartYAxisLabel("est. 1RM (\(programme.units.display.lowercased()))")
                        .padding(16)
                        .werkCard()
                    }
                }
            }
        }
    }
}
