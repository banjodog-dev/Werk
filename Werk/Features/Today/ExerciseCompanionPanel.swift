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
            var unitByProgramme: [String: Units] = [:]
            for programme in try context.fetch(FetchDescriptor<Programme>()) {
                unitByProgramme[programme.uuid] = programme.units
            }
            var descriptor = FetchDescriptor<SetLog>(
                predicate: #Predicate {
                    $0.exerciseID == key && $0.completed && !$0.isWarmup && $0.session?.isComplete == true
                },
                sortBy: [SortDescriptor(\SetLog.session?.date, order: .reverse),
                         SortDescriptor(\SetLog.setIndex)])
            descriptor.fetchLimit = 60
            var entries: [ExerciseCompanionHistory.Entry] = []
            // Bounded pages keep model fetches scoped to this lift. Older pages are needed
            // for an actual all-time best, rather than a best within the latest 60 sets.
            while !Task.isCancelled {
                let logs = try context.fetch(descriptor)
                for log in logs {
                    guard let session = log.session,
                          session.persistentModelID != currentSession.persistentModelID else { continue }
                    let conversion = UnitConvert(stored: unitByProgramme[session.programmeID] ?? units,
                                                 display: units)
                    entries.append(.init(
                        id: String(describing: log.persistentModelID),
                        sessionID: String(describing: session.persistentModelID), date: session.date,
                        setIndex: log.setIndex, load: conversion.toDisplay(log.actualLoad),
                        effectiveLoad: conversion.toDisplay(log.effectiveLoad), reps: log.actualReps,
                        rir: log.rir, isWarmup: log.isWarmup, completed: log.completed,
                        sessionComplete: session.isComplete, isDuration: log.metric == .duration))
                }
                if logs.count < 60 { break }
                descriptor.fetchOffset = (descriptor.fetchOffset ?? 0) + logs.count
                await Task.yield()
            }
            guard !Task.isCancelled else { return }
            history = ExerciseCompanionHistory.summarize(
                entries, excluding: String(describing: currentSession.persistentModelID))
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
    }
}
