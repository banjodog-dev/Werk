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

    @Environment(\.displayScale) private var displayScale
    @Environment(\.askCoachAboutLift) private var askCoach

    private var hasLiveRecord: Bool {
        currentSession.sortedLogs.contains {
            $0.exerciseID == exerciseKey && $0.completed && $0.isPR && !$0.isWarmup
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let best = history.best {
                    bestSet(best)
                    recentSessions
                    trend
                } else {
                    Text(exercise?.exerciseName ?? "Exercise history")
                        .font(.title3.weight(.semibold))
                    Theme.hairline.frame(height: 1 / displayScale)
                    Text(failed ? "History couldn't be loaded" : "No history yet").font(.headline)
                    Text(exercise?.metric == .duration
                         ? "Timed holds don't have an estimated 1RM."
                         : "Previous completed working sets will appear here.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                if let askCoach, let exercise {
                    Button { askCoach(exercise.exerciseName) } label: {
                        Label("Ask Coach about this lift", systemImage: "bubble.left")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 18).frame(minHeight: 44)
                            .werkGlassPill(interactive: true)
                    }
                    .buttonStyle(WerkPressStyle())
                    .frame(maxWidth: .infinity)
                }
            }
            .foregroundStyle(Theme.ink).monospacedDigit()
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .task(id: "\(exerciseKey)-\(currentSession.persistentModelID)") { await loadHistory() }
    }

    private func bestSet(_ best: ExerciseCompanionHistory.Entry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                AtelierSectionHeader(title: "Best set overall")
                Spacer()
                // A high estimated 1RM alone doesn't establish a strength record.
                if hasLiveRecord {
                    Text("PR today").font(.caption.bold()).foregroundStyle(Theme.vermilion)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(summary(best)).font(.display(30, .bold)).tracking(-1)
                    .lineLimit(1).minimumScaleFactor(0.65)
                Spacer(minLength: 0)
                Text("e1RM").font(.caption).foregroundStyle(Theme.secondaryText)
                Text(estimatedLoad(best)).font(.headline).foregroundStyle(Theme.vermilion)
                    .fixedSize()
            }
        }
    }

    private var recentSessions: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("Recent sessions", detail: exercise?.exerciseName ?? "")
            ForEach(history.sessions) { session in
                Theme.hairline.frame(height: 1 / displayScale)
                HStack(spacing: 6) {
                    Text(session.date, format: .dateTime.day().month().year())
                        .fontWeight(.medium)
                    Spacer(minLength: 0)
                    Text(summary(session.best))
                    Text(Format.rir(session.best.rir))
                        .foregroundStyle(Theme.secondaryText)
                        .frame(minWidth: 58, alignment: .trailing)
                }
                .font(.footnote).frame(minHeight: 32)
            }
        }
    }

    private func heading(_ title: LocalizedStringKey, detail: String) -> some View {
        VStack(spacing: 0) {
            Theme.ink.frame(height: 2)
            HStack {
                Text(title).font(.headline).tracking(-0.4).layoutPriority(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Text(detail).font(.caption).foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.trailing)
            }
            .frame(minHeight: 40)
        }
    }

    private var trend: some View {
        VStack(alignment: .leading, spacing: 4) {
            heading("Estimated 1RM", detail: displayUnits.display.lowercased())
            Chart(history.chartPoints) { point in
                let value = chartLoad(point.best.e1RM)
                let highlighted = point.id == history.sessions.first?.id || point.best.id == history.best?.id
                LineMark(x: .value("Date", point.date), y: .value("e1RM", value))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(Theme.ink)
                PointMark(x: .value("Date", point.date), y: .value("e1RM", value))
                    .symbolSize(highlighted ? 60 : 20)
                    .foregroundStyle(highlighted ? Theme.vermilion : Theme.ink)
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1 / displayScale, dash: [3, 3]))
                        .foregroundStyle(Theme.hairline)
                    AxisValueLabel().foregroundStyle(Theme.secondaryText)
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .frame(height: 110).padding(.horizontal, 5)
        }
    }

    private func estimatedLoad(_ entry: ExerciseCompanionHistory.Entry) -> String {
        let value = chartLoad(entry.e1RM).formatted(.number.precision(.fractionLength(1)))
        return "\(value) \(displayUnits.display.lowercased())"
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
