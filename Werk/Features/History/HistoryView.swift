import SwiftUI
import SwiftData
import Charts

/// Logged history + estimated-1RM trend per exercise (the real strength curve under the wave).
struct HistoryView: View {
    let programme: Programme
    @Environment(\.modelContext) private var context
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    @Query private var sessions: [WorkoutSession]

    private var displayUnits: Units { resolvedDisplayUnits(programme.units, override: displayOverrideRaw) }
    @State private var sessionToDelete: WorkoutSession?
    @State private var expanded: Set<PersistentIdentifier> = []
    @State private var expandedLifts: Set<String> = []
    @State private var tab: Tab = .lifts

    private enum Tab: String, CaseIterable { case lifts = "Lifts", workouts = "Workouts" }

    init(programme: Programme) {
        self.programme = programme
        let id = programme.uuid
        _sessions = Query(
            filter: #Predicate<WorkoutSession> { $0.programmeID == id && $0.isComplete },
            sort: \.date, order: .forward
        )
    }

    private func completedSets(_ session: WorkoutSession) -> Int {
        session.sortedLogs.filter { !$0.isWarmup && $0.completed }.count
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
            // Most-tracked first, then alphabetical — a stable order so expanding a row never reshuffles.
            .sorted { l, r in l.points.count != r.points.count ? l.points.count > r.points.count : l.exercise < r.exercise }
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
                Picker("View", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                switch tab {
                case .lifts:    liftsTab
                case .workouts: workoutsTab
                }
            }
        }
        .confirmationDialog("Delete this workout?",
                            isPresented: Binding(get: { sessionToDelete != nil },
                                                 set: { if !$0 { sessionToDelete = nil } }),
                            presenting: sessionToDelete) { session in
            Button("Delete", role: .destructive) {
                WorkoutService.delete(session, context: context)
                sessionToDelete = nil
            }
            Button("Cancel", role: .cancel) { sessionToDelete = nil }
        } message: { _ in
            Text("Removes it from your history and trend charts. Your current weights stay where they are; the schedule shifts back by one session.")
        }
    }

    // MARK: - Lifts tab

    @ViewBuilder private var liftsTab: some View {
        if trends.isEmpty {
            Text("Log a few sets and your strength trends will appear here.")
                .font(.subheadline).foregroundStyle(Theme.secondaryText)
        } else {
            CardSection {
                ForEach(Array(trends.enumerated()), id: \.element.exercise) { index, trend in
                    if index > 0 { Rectangle().fill(Theme.cardStroke).frame(height: 1) }
                    liftRow(trend)
                }
            }
        }
    }

    private func liftRow(_ trend: (exercise: String, points: [(date: Date, e1rm: Double)])) -> some View {
        let isOpen = expandedLifts.contains(trend.exercise)
        let latest = trend.points.last?.e1rm ?? 0
        let first = trend.points.first?.e1rm ?? 0
        let delta = latest - first
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if isOpen { expandedLifts.remove(trend.exercise) }
                else { expandedLifts.insert(trend.exercise) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.caption2).foregroundStyle(Theme.secondaryText)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trend.exercise).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                        Text("est. 1RM \(Format.load(latest, units: programme.units, display: displayUnits))")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer()
                    if trend.points.count > 1 && abs(delta) >= 0.5 {
                        let up = delta > 0
                        Label("\(up ? "+" : "−")\(Format.load(abs(delta), units: programme.units, display: displayUnits))",
                              systemImage: up ? "arrow.up.right" : "arrow.down.right")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(up ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.orange))
                            .labelStyle(.titleAndIcon)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isOpen {
                Chart(trend.points, id: \.date) { point in
                    LineMark(x: .value("Date", point.date), y: .value("e1RM", point.e1rm))
                        .foregroundStyle(Theme.accentGradient)
                    PointMark(x: .value("Date", point.date), y: .value("e1RM", point.e1rm))
                        .foregroundStyle(Theme.accentGradient)
                }
                .frame(height: 150)
                .chartYAxisLabel("est. 1RM (\(displayUnits.display.lowercased()))")
                .padding(.top, 12)
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: - Workouts tab

    @ViewBuilder private var workoutsTab: some View {
        CardSection(title: "Sessions completed") {
            InfoRow(label: "Total", value: "\(sessions.count)")
            if let last = sessions.last {
                InfoRow(label: "Latest", value: "Week \(last.week) · \(last.dayName)")
            }
        }
        CardSection(title: "Workout log") {
            ForEach(Array(sessions.reversed().enumerated()), id: \.element.persistentModelID) { index, session in
                if index > 0 { Rectangle().fill(Theme.cardStroke).frame(height: 1) }
                sessionRow(session)
            }
        }
    }

    private func sessionRow(_ session: WorkoutSession) -> some View {
        let isOpen = expanded.contains(session.persistentModelID)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Button {
                    if isOpen { expanded.remove(session.persistentModelID) }
                    else { expanded.insert(session.persistentModelID) }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                            .font(.caption2).foregroundStyle(Theme.secondaryText)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Week \(session.week) · \(session.dayName)")
                                .font(.subheadline.weight(.medium)).foregroundStyle(.white)
                            Text("\(session.date.formatted(date: .abbreviated, time: .omitted)) · \(completedSets(session)) set\(completedSets(session) == 1 ? "" : "s")")
                                .font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                Button { sessionToDelete = session } label: {
                    Image(systemName: "trash").font(.subheadline).foregroundStyle(.red.opacity(0.85))
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 6)

            if isOpen { sessionDetail(session) }
        }
    }

    /// Per-exercise set log for an expanded session.
    @ViewBuilder private func sessionDetail(_ session: WorkoutSession) -> some View {
        let working = session.sortedLogs.filter { !$0.isWarmup }
        let byOrder = Dictionary(grouping: working, by: \.order)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(byOrder.keys.sorted(), id: \.self) { order in
                let logs = (byOrder[order] ?? []).sorted { $0.setIndex < $1.setIndex }
                VStack(alignment: .leading, spacing: 2) {
                    Text(logs.first?.exerciseName ?? "")
                        .font(.caption.weight(.medium)).foregroundStyle(.white)
                    Text(logs.map(setText).joined(separator: "   "))
                        .font(.caption2.monospaced()).foregroundStyle(Theme.secondaryText)
                }
            }
        }
        .padding(.leading, 20).padding(.top, 4).padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func setText(_ log: SetLog) -> String {
        let w = Format.load(log.actualLoad, units: programme.units, display: displayUnits, mode: log.loadMode)
        let mark = log.completed ? "" : "·"   // tiny marker for an unticked set
        return "\(mark)\(w)×\(log.actualReps)"
    }
}
