import SwiftUI
import SwiftData
import Charts

struct ExerciseCompanionPanel: View {
    let exercise: SetLog?
    let currentSession: WorkoutSession
    let units: Units
    let displayUnits: Units
    @Environment(\.modelContext) private var context
    @State private var history = ExerciseCompanionHistory.Result()
    @State private var historyExerciseKey: String?
    @State private var failed = false

    private var exerciseKey: String { exercise?.exerciseID ?? "" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(exercise?.exerciseName ?? "Exercise history")
                    .font(.title3.weight(.semibold)).foregroundStyle(Theme.text)
                if let best = history.best {
                    CardSection(title: "Best set overall") {
                        Text(summary(best)).font(.headline)
                        Text("Estimated 1RM: \(Format.load(best.e1RM, units: units, display: displayUnits))")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    CardSection(title: "Recent sessions") {
                        ForEach(history.sessions) { session in
                            HStack {
                                Text(session.date, format: .dateTime.day().month().year())
                                    .foregroundStyle(Theme.secondaryText)
                                Spacer()
                                Text(summary(session.best))
                            }
                            .font(.subheadline)
                        }
                    }
                    CardSection(title: "Estimated 1RM") {
                        Chart(history.chartPoints) { point in
                            LineMark(x: .value("Date", point.date),
                                     y: .value("e1RM", chartLoad(point.best.e1RM)))
                            PointMark(x: .value("Date", point.date),
                                      y: .value("e1RM", chartLoad(point.best.e1RM)))
                        }
                        .foregroundStyle(Theme.accent)
                        .chartXAxis(.hidden)
                        .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
                        .frame(height: 140)
                        Text(displayUnits.display).font(.caption2).foregroundStyle(Theme.secondaryText)
                    }
                } else {
                    CardSection {
                        Text(failed ? "History couldn't be loaded" : "No history yet")
                            .font(.headline)
                        Text(exercise?.metric == .duration
                             ? "Timed holds don't have an estimated 1RM."
                             : "Previous completed working sets will appear here.")
                            .font(.subheadline).foregroundStyle(Theme.secondaryText)
                    }
                }
            }
            .padding(20)
        }
        .task(id: "\(exerciseKey)-\(currentSession.persistentModelID)") { await loadHistory() }
    }

    private func chartLoad(_ load: Double) -> Double {
        UnitConvert(stored: units, display: displayUnits).toDisplay(load)
    }

    private func summary(_ entry: ExerciseCompanionHistory.Entry) -> String {
        "\(Format.load(entry.load, units: units, display: displayUnits)) × \(entry.reps)"
    }

    @MainActor private func loadHistory() async {
        guard !Task.isCancelled else { return }
        let key = exerciseKey
        // Refresh in place: collapsing the chart/cards during a same-lift reload shifts the pane.
        history = ExerciseCompanionHistory.historyForReload(
            history, previousExerciseID: historyExerciseKey, exerciseID: key)
        historyExerciseKey = key
        failed = false
        guard !key.isEmpty else { return }
        do {
            let entries = try await ExerciseCompanionStore.loadEntries(
                context: context, exerciseID: key, excluding: currentSession.persistentModelID,
                fallbackUnits: units, displayUnits: units)
            guard !Task.isCancelled else { return }
            history = ExerciseCompanionHistory.summarize(
                entries, excluding: String(describing: currentSession.persistentModelID))
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
    }
}
