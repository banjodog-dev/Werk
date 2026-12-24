import SwiftUI
import SwiftData
import Charts

/// Logged history + estimated-1RM trend per exercise (the real strength curve under the wave).
struct HistoryView: View {
    let programme: Programme
    @Environment(\.modelContext) private var context
    @Environment(\.displayScale) private var displayScale
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    @Query private var resolvedSessions: [WorkoutSession]
    private var sessions: [WorkoutSession] { resolvedSessions.filter { $0.isComplete && !$0.isSkipped } }
    @Query private var profiles: [TrainingProfile]

    private var displayUnits: Units { resolvedDisplayUnits(programme.units, override: displayOverrideRaw) }
    @State private var showSettings = false
    @State private var sessionToDelete: WorkoutSession?
    @State private var sessionToEdit: WorkoutSession?
    @State private var expanded: Set<PersistentIdentifier> = []
    @State private var expandedLifts: Set<String> = []
    @State private var tab: Tab = Theme.isBento ? .overview : .workouts
    @State private var bodyInsight: BodyInsight = .recovery

    private enum Tab: String, CaseIterable {
        case overview = "Overview", workouts = "Workouts", lifts = "Lifts"
    }
    private enum BodyInsight: String, CaseIterable {
        case recovery = "Recovery"
        case strength = "Strength"
    }

    init(programme: Programme) {
        self.programme = programme
        let id = programme.uuid
        _resolvedSessions = Query(
            filter: #Predicate<WorkoutSession> { $0.programmeID == id && ($0.isComplete || $0.isSkipped) },
            sort: \.date, order: .forward
        )
    }

    var body: some View {
        WerkScreen(title: "Log", chromeProgramme: programme, coachID: "log.coach",
                   titleMode: Theme.isBento ? .inline : .large) {
            Picker("View", selection: $tab) {
                ForEach(Tab.allCases.filter { Theme.isBento || $0 != .overview }, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).controlSize(Theme.isBento ? .regular : .large)
            .werkReadableWidth().werkFullWidth()

            if sessions.isEmpty && tab != .overview {
                VStack(alignment: .leading, spacing: 8) {
                    Label("No history yet", systemImage: "chart.line.uptrend.xyaxis")
                        .font(.headline).foregroundStyle(Theme.text)
                    Text("Complete a session and your estimated-1RM trend will appear here.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                .werkFullWidth()
            } else {
                switch tab {
                case .overview:
                    LogOverview(programme: programme, sessions: resolvedSessions,
                                experience: profiles.first?.experience ?? .intermediate, displayUnits: displayUnits,
                                showWorkouts: { tab = .workouts }, showLifts: { tab = .lifts })
                        .werkReadableWidth().werkFullWidth()
                case .lifts:    liftsTab
                case .workouts: workoutsTab
                }
            }
        } trailing: {
            if #available(iOS 27.1, *) {
                ToolbarItem(id: "log.settings", placement: .topBarTrailing) { settingsButton }
                    .sharedBackgroundVisibility(.hidden)
                    .axisBehavior(.verticalPreferred)
                    .visibilityPriority(.high)
            } else {
                ToolbarItem(id: "log.settings", placement: .topBarTrailing) { settingsButton }
                    .sharedBackgroundVisibility(.hidden)
            }
        }
        .onChange(of: Theme.isBento) { _, bento in
            if bento { tab = .overview }
            else if tab == .overview { tab = .workouts }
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
        .sheet(isPresented: $showSettings) { SettingsView() }
        .onChange(of: NotificationNavigation.shared.workoutRequest) { showSettings = false }
        .sheet(item: $sessionToEdit) { session in
            EditSessionView(session: session, programme: programme)
        }
    }

    private var settingsButton: some View {
        WerkToolbarButton(title: "Settings", icon: "gearshape") { showSettings = true }
            .id("log.settings")
    }

    // MARK: - Lifts tab

    @ViewBuilder private var liftsTab: some View {
        let trends = LiftTrend.series(in: sessions)
        if trends.isEmpty {
            Text("Log a few sets and your strength trends will appear here.")
                .font(.subheadline).foregroundStyle(Theme.secondaryText)
        } else {
            LiftOverview(trends: trends, units: programme.units, displayUnits: displayUnits)
                .padding(Theme.isBento ? 16 : 0)
                .bentoCard(glow: Theme.steel)
        }

        VStack(alignment: .leading, spacing: 20) {
            bodyInsightSelector
            switch bodyInsight {
            case .recovery:
                MuscleHeatCard(sessions: sessions, programme: programme,
                               experience: profiles.first?.experience ?? .intermediate)
            case .strength:
                StrengthBalanceCard(sessions: sessions, programme: programme, profile: profiles.first)
            }
        }
        if !trends.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                AtelierSectionHeader(title: "All lifts").padding(.bottom, 16)
                ForEach(trends) { trend in
                    Theme.hairline.frame(height: 1 / displayScale)
                    liftRow(trend)
                }
            }
            .monospacedDigit()
            .padding(Theme.isBento ? 16 : 0)
            .bentoCard()
        }
    }

    private var bodyInsightSelector: some View {
        HStack(spacing: 10) {
            bodyInsightButton(.recovery, icon: "waveform.path.ecg", detail: "7-day fatigue")
            bodyInsightButton(.strength, icon: "figure.strengthtraining.traditional",
                              detail: "12-week balance")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Body insight")
    }

    private func bodyInsightButton(_ insight: BodyInsight, icon: String, detail: String) -> some View {
        let selected = bodyInsight == insight
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) { bodyInsight = insight }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                Text(insight.rawValue).font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(selected ? Theme.ink : Theme.secondaryText)
            .frame(maxWidth: .infinity, minHeight: 52)
            .overlay(alignment: .bottom) {
                Rectangle().fill(selected ? Theme.ink : Theme.hairline)
                    .frame(height: selected ? 2 : 1 / displayScale)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(insight.rawValue), \(detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func liftRow(_ trend: LiftTrend) -> some View {
        let isOpen = expandedLifts.contains(trend.exercise)
        let conversion = UnitConvert(stored: programme.units, display: displayUnits)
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
                    VStack(alignment: .leading, spacing: 8) {
                        Text(trend.exercise).font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                        Text("est. 1RM \(Format.load(conversion.toDisplay(latest), units: displayUnits))")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer()
                    if trend.points.count > 1 && abs(delta) >= 0.5 {
                        let up = delta > 0
                        Label("\(up ? "+" : "−")\(Format.load(conversion.toDisplay(abs(delta)), units: displayUnits))",
                              systemImage: up ? "arrow.up.right" : "arrow.down.right")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(up ? Theme.ink : Theme.secondaryText)
                            .labelStyle(.titleAndIcon)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isOpen {
                LiftTrendChart(points: trend.points, conversion: conversion)
                    .padding(.top, 12)
            }
        }
        .padding(.vertical, 16)
    }

    // MARK: - Workouts tab

    private struct Entry {
        let session: WorkoutSession
        let sets: Int
        let records: [SetLog]

        init(_ session: WorkoutSession) {
            self.session = session
            let working = (session.setLogs ?? []).filter { !$0.isWarmup && $0.completed }
            sets = working.count
            records = working.filter(\.isPR).sorted { ($0.order, $0.setIndex) < ($1.order, $1.setIndex) }
        }
    }

    private var workoutsTab: some View {
        let entries = sessions.reversed().map(Entry.init)
        let workouts = entries.filter { $0.session.recoveryActivity.isEmpty }
        let recoveryCount = entries.count - workouts.count
        let blocks = Set(workouts.map { $0.session.blockNumber }).count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                metric(workouts.count, "Sessions")
                Theme.hairline.frame(width: 1 / displayScale)
                metric(blocks, blocks == 1 ? "Block" : "Blocks")
                Theme.hairline.frame(width: 1 / displayScale)
                metric(workouts.reduce(0) { $0 + $1.sets }, "Sets")
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 24)
            if recoveryCount > 0 {
                InfoRow(label: "Recovery entries", value: "\(recoveryCount)").padding(.bottom, 12)
            }
            Theme.hairline.frame(height: 1 / displayScale)
            ForEach(entries, id: \.session.persistentModelID) { entry in
                sessionRow(entry)
                Theme.hairline.frame(height: 1 / displayScale)
            }
        }
        .foregroundStyle(Theme.ink).monospacedDigit()
        .padding(Theme.isBento ? 16 : 0)
        .bentoCard(glow: Theme.steel)
        .werkReadableWidth().werkFullWidth()
    }

    private func metric(_ count: Int, _ title: LocalizedStringKey) -> some View {
        VStack(spacing: 8) {
            Text("\(count)").font(Theme.isBento ? Theme.heroNumberFont(size: 30) : .title.bold()).tracking(-1)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(title).font(.subheadline).foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func sessionRow(_ entry: Entry) -> some View {
        let session = entry.session
        let id = session.persistentModelID
        let isOpen = expanded.contains(id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if isOpen { expanded.remove(id) } else { expanded.insert(id) }
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(session.date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).year())
                        Spacer()
                        Text("Week \(session.week)")
                    }
                    .font(.footnote.weight(.medium)).foregroundStyle(Theme.secondaryText)
                    HStack {
                        Text(session.dayName).font(.title2.bold()).tracking(-0.8)
                        Spacer()
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                            .font(.footnote.bold()).foregroundStyle(Theme.secondaryText)
                    }
                    Text(sessionSummary(entry)).font(.subheadline).foregroundStyle(Theme.secondaryText)
                    ForEach(entry.records, id: \.persistentModelID) { log in
                        let load = Format.load(log.actualLoad, units: programme.units,
                                               display: displayUnits, mode: log.loadMode)
                        HStack(spacing: 8) {
                            RecordTag()
                            Text(log.exerciseName)
                            Spacer(minLength: 0)
                            Text("\(load) × \(log.actualReps)")
                                .fontWeight(.semibold)
                        }
                        .font(.subheadline).padding(.top, 6)
                    }
                }
                .multilineTextAlignment(.leading)
                .padding(.vertical, 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")

            if isOpen {
                sessionDetail(session)
                HStack(spacing: 22) {
                    if session.recoveryActivity.isEmpty {
                        Button { sessionToEdit = session } label: {
                            Label("Edit workout", systemImage: "square.and.pencil")
                                .font(.subheadline.weight(.medium)).foregroundStyle(Theme.accent)
                        }
                        .buttonStyle(.plain)
                    }
                    Button(role: .destructive) { sessionToDelete = session } label: {
                        Label("Delete", systemImage: "trash")
                            .font(.subheadline.weight(.medium)).foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 16)
            }
        }
    }

    private func sessionSummary(_ entry: Entry) -> String {
        let seconds = entry.session.durationSeconds
        let duration = seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m"
        if !entry.session.recoveryActivity.isEmpty { return "\(duration) recovery" }
        let count = entry.sets == 1 ? "1 set" : "\(entry.sets) sets"
        return seconds > 0 ? "\(count) · \(duration)" : count
    }

    /// Per-exercise set log for an expanded session.
    @ViewBuilder private func sessionDetail(_ session: WorkoutSession) -> some View {
        let working = session.sortedLogs.filter { !$0.isWarmup }
        let byOrder = Dictionary(grouping: working, by: \.order)
        VStack(alignment: .leading, spacing: 22) {
            ForEach(byOrder.keys.sorted(), id: \.self) { order in
                let logs = (byOrder[order] ?? []).sorted { $0.setIndex < $1.setIndex }
                let note = session.exerciseNote(forOrder: order)
                // A mid-session swap leaves two lifts in one slot: name both, in the order done.
                let names: [String] = logs.map(\.exerciseName).reduce(into: []) { if $0.last != $1 { $0.append($1) } }
                VStack(alignment: .leading, spacing: 8) {
                    Text(names.joined(separator: " → "))
                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                    Text(logs.map(setText).joined(separator: "   "))
                        .font(.caption.monospaced()).foregroundStyle(Theme.secondaryText)
                    // The athlete's own "how did it go" note for this lift, if they left one.
                    if !note.isEmpty {
                        Label(note, systemImage: "text.bubble")
                            .font(.footnote).foregroundStyle(Theme.secondaryText)
                            .labelStyle(.titleAndIcon)
                    }
                }
            }

            if session.isRebuild && session.recoveryActivity.isEmpty { RebuildRecoverySummary(session: session) }
            if !session.recoveryActivity.isEmpty && !session.sessionNotes.isEmpty {
                Label(session.sessionNotes, systemImage: "note.text")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
            // The saved post-session review bookend (empty only for pre-feature sessions).
            if !session.coachReview.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Session review", systemImage: "sparkles")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                    MarkdownText(markdown: session.coachReview)
                        .font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                .padding(.top, 4)
            }
        }
        .lineSpacing(6)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func setText(_ log: SetLog) -> String {
        let w = Format.load(log.actualLoad, units: programme.units, display: displayUnits, mode: log.loadMode)
        if log.needsDropReps { return "·\(w) × —" }
        let mark = log.completed ? "" : "·"   // tiny marker for an unticked set
        // A timed hold logs seconds, not reps: show "30s" (with any added load prefixed).
        if log.metric == .duration {
            let load = log.actualLoad > 0 && log.loadMode != .bodyweight ? "\(w) " : ""
            return "\(mark)\(load)\(Format.hold(log.actualReps))"
        }
        let feedback = log.session?.isRebuild == true
            ? " · RIR \(log.recoveryRIRConfirmed ? String(Int(log.rir)) : "—") · pain \(log.painScore.map(String.init) ?? "—")\(log.sharpPain ? " sharp" : "")" : ""
        return "\(mark)\(w)×\(log.actualReps)\(feedback)"
    }
}

/// The overview links to the full session list, lift charts and anatomical map.
private struct LogOverview: View {
    let programme: Programme
    let sessions: [WorkoutSession]
    let experience: Experience
    let displayUnits: Units
    let showWorkouts: () -> Void
    let showLifts: () -> Void
    @State private var showRecovery = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var conversion: UnitConvert { UnitConvert(stored: programme.units, display: displayUnits) }
    private var unit: String { displayUnits.display.lowercased() }

    var body: some View {
        let now = Date()
        let metrics = LogMetrics(programme: programme, sessions: sessions, experience: experience, now: now)
        let workouts = sessions.filter { $0.isComplete && !$0.isSkipped && $0.recoveryActivity.isEmpty && $0.date <= now }
        let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        VStack(spacing: 14) {
            weeklyChart(metrics)
            TrainingArc(readiness: metrics.readiness)
            VStack(spacing: 6) {
                Text(metrics.headline).font(Theme.headerFont(size: 24)).tracking(Theme.isBento ? -0.2 : -0.6)
                    .accessibilityAddTraits(.isHeader)
                Text(metrics.detail).font(.subheadline).foregroundStyle(Theme.secondaryText)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.8)
            }
            .multilineTextAlignment(.center)
            .padding(.bottom, 6)
            row {
                Button(action: showWorkouts) { recent(workouts) }
                Button(action: showLifts) { progression(metrics.trend) }
            }
            .fixedSize(horizontal: false, vertical: true)
            row {
                adherenceTile(metrics.adherence)
                Button { showRecovery = true } label: { recovery(metrics.muscles) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(WerkPressStyle())
        .foregroundStyle(Theme.ink)
        .monospacedDigit()
        .sheet(isPresented: $showRecovery) {
            WerkScreen(title: "Muscle recovery", titleMode: .inline) {
                MuscleHeatCard(sessions: workouts, programme: programme, experience: experience)
                    .werkReadableWidth().werkFullWidth()
            } trailing: {
                ToolbarItem(id: "recovery.done", placement: .confirmationAction) {
                    Button("Done") { showRecovery = false }
                }
            }
        }
    }

    private func weeklyChart(_ metrics: LogMetrics) -> some View {
        let weeks = metrics.weeks
        let peak = CGFloat(max(1, weeks.map(\.count).max() ?? 0))
        let chartHeight: CGFloat = weeks.contains(where: { $0.count > 0 }) ? 84 : 16
        return VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(weeks) { week in
                    let current = week.start == weeks.last?.start
                    let height = week.count > 0 ? max(28, 84 * CGFloat(week.count) / peak) : 3
                    VStack(spacing: 5) {
                        UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6)
                            .fill((current ? Theme.amber : Theme.steel).opacity(week.count > 0 ? 1 : 0.28))
                            .frame(height: height)
                            .overlay(alignment: .top) {
                                if week.count > 0 {
                                    Text("\(week.count)")
                                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                                        .foregroundStyle(Theme.background).lineLimit(1).minimumScaleFactor(0.7)
                                        .frame(maxWidth: .infinity, minHeight: 18)
                                        .background(Theme.ink, in: Capsule()).padding(4)
                                }
                            }
                            .frame(height: chartHeight, alignment: .bottom)
                        Group {
                            if current {
                                Text("Now")
                            } else {
                                Text(week.start, format: .dateTime.day().month(.abbreviated))
                            }
                        }
                        .font(.system(size: 10))
                        .foregroundStyle(current ? Theme.ink.opacity(0.8) : Theme.secondaryText)
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .frame(height: 14)
                    }
                    .frame(minWidth: 0, maxWidth: 34)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Week of \(week.start.formatted(date: .abbreviated, time: .omitted)), \(week.count) hard sets")
                }
            }
            .padding(.bottom, 5)
            Theme.hairline.frame(height: 1)
            HStack(spacing: 9) {
                Circle().fill(Theme.steel).frame(width: 8, height: 8)
                Text("Weekly hard sets")
                Text("·").foregroundStyle(Theme.secondaryText)
                Text("Target \(metrics.target)").foregroundStyle(Theme.amber)
            }
            .font(.footnote).lineLimit(1).minimumScaleFactor(0.8).padding(.vertical, 9)
            Theme.hairline.frame(height: 1)
        }
    }

    private func tile<Content: View>(_ title: LocalizedStringKey, glow: Color,
                                    alignment: UnitPoint = .topLeading,
                                    @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).microLabel(Theme.ink.opacity(0.78)).minimumScaleFactor(0.8)
                .lineLimit(1)
            content()
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 132, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .bentoCard(glow: glow, alignment: alignment)
        .accessibilityElement(children: .combine)
    }

    private func recent(_ workouts: [WorkoutSession]) -> some View {
        let latest = Array(workouts.suffix(3).reversed())
        return tile("Recent Sessions", glow: Theme.steel) {
            if latest.isEmpty {
                Text("No sessions yet").font(.footnote).foregroundStyle(Theme.secondaryText)
            }
            ForEach(latest, id: \.persistentModelID) { session in
                if session !== latest.first { Theme.hairline.frame(height: 0.75) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.dayName).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(sessionDetail(session))
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
            }
        }
    }

    private func sessionDetail(_ session: WorkoutSession) -> String {
        let weekday = session.date.formatted(.dateTime.weekday(.abbreviated))
        let duration = session.durationSeconds > 0 ? " · \(max(1, session.durationSeconds / 60))m" : ""
        let load = conversion.toDisplay(LogMetrics.tonnage(session))
        let volume = load > 0 ? " · \(load.formatted(.number.precision(.fractionLength(0)))) \(unit)" : ""
        return weekday + duration + volume
    }

    private func progression(_ trend: LiftTrend?) -> some View {
        tile("Lift Progression", glow: Theme.copper, alignment: .topTrailing) {
            if let trend, let first = trend.points.first, let latest = trend.points.last {
                Text(trend.exercise).font(.subheadline.weight(.semibold)).lineLimit(2)
                let delta = conversion.toDisplay(latest.e1rm - first.e1rm)
                let amount = trend.points.count > 1 ? delta : conversion.toDisplay(latest.e1rm)
                let value = amount.formatted(.number.precision(.fractionLength(0...1)))
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(delta > 0 ? "+\(value)" : value).font(Theme.heroNumberFont(size: 26))
                    Text("\(unit) e1RM").font(.caption).foregroundStyle(Theme.secondaryText)
                }
                .lineLimit(1).minimumScaleFactor(0.75)
                LiftSparkline(points: trend.points)
                    .frame(minHeight: 54, maxHeight: .infinity)
                    .accessibilityHidden(true)
            } else {
                Text("Log a lift to see its trend").font(.footnote).foregroundStyle(Theme.secondaryText)
            }
        }
    }

    private func adherenceTile(_ adherence: BlockAdherence) -> some View {
        tile("Block Adherence", glow: Theme.steel) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(adherence.trained) / \(adherence.resolved)").font(Theme.heroNumberFont(size: 30))
                Text("sessions").font(.caption).foregroundStyle(Theme.secondaryText)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            if let fraction = adherence.fraction {
                Text("\(fraction.formatted(.percent.precision(.fractionLength(0)))) on-plan")
                    .font(.subheadline)
            } else {
                Text("No sessions due yet").font(.caption).foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 0)
            GeometryReader { proxy in
                let step = proxy.size.width / CGFloat(max(1, adherence.slots.count))
                HStack(spacing: 0) {
                    ForEach(adherence.slots.indices, id: \.self) { index in
                        let slot = adherence.slots[index]
                        Circle().fill(slot == .trained ? Theme.steel : slot == .skipped ? Theme.amber : Theme.actionStroke)
                            .frame(width: min(9, step * 0.76), height: 9)
                            .frame(width: step)
                    }
                }
            }
            .frame(height: 10)
            .accessibilityHidden(true)
        }
    }

    private func recovery(_ muscles: [LogMetrics.Recovery]) -> some View {
        tile("Muscle Recovery", glow: Theme.copper, alignment: .bottom) {
            if muscles.isEmpty {
                Text("No sets in the last 7 days").font(.footnote).foregroundStyle(Theme.secondaryText)
            }
            ForEach(muscles) { muscle in
                VStack(spacing: 5) {
                    HStack {
                        Text(muscle.muscle.display)
                        Spacer(minLength: 2)
                        Text(muscle.fraction, format: .percent.precision(.fractionLength(0)))
                            .foregroundStyle(Theme.secondaryText)
                    }
                    .font(.footnote).lineLimit(1).minimumScaleFactor(0.75)
                    GeometryReader { proxy in
                        Capsule().fill(Theme.actionStroke)
                        Capsule().fill(muscle.fraction < 0.4 ? Theme.amber : Theme.sage)
                            .frame(width: proxy.size.width * CGFloat(muscle.fraction))
                    }
                    .frame(height: 5)
                }
            }
        }
    }
}

private struct TrainingArc: View {
    let readiness: TrainingReadiness
    private static let badgeSize = CGSize(width: 60, height: 50)
    private static let clearance: CGFloat = 10

    var body: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { proxy in
                // Keep the crown and end caps level as the available width changes.
                let halfWidth = max(1, proxy.size.width / 2 - 14)
                let rise = min(halfWidth, 112)
                let radius = (halfWidth * halfWidth + rise * rise) / (2 * rise)
                let centre = CGPoint(x: proxy.size.width / 2, y: radius + Self.badgeSize.height + Self.clearance)
                let sweep = 2 * atan(rise / halfWidth)
                let third = 2 * sweep / 3
                let gap = 16 / radius
                segment(centre, radius, -third, third - gap, readiness.volume, Theme.sage,
                        "dumbbell.fill", Text("Volume"))
                segment(centre, radius, 0, third - gap, readiness.recovery, Theme.amber,
                        "bolt.heart.fill", Text("Recovery"))
                segment(centre, radius, third, third - gap, readiness.consistency, Theme.steel,
                        "checkmark", Text("Adherence"))
            }
            VStack(spacing: 1) {
                Text(readiness.score.map(String.init) ?? "—")
                    .font(Theme.heroNumberFont(size: 54)).tracking(-1.8)
                Text(readiness.status).microLabel(Theme.ink.opacity(0.76))
            }
        }
        .frame(maxWidth: 440).frame(height: 182)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Training score based on weekly hard sets, recent muscle load and block adherence")
    }

    private func segment(_ centre: CGPoint, _ radius: CGFloat, _ angle: CGFloat, _ length: CGFloat,
                         _ fraction: Double, _ colour: Color, _ icon: String, _ label: Text) -> some View {
        let start = Double(angle - length / 2) - .pi / 2
        let stroke = StrokeStyle(lineWidth: 7, lineCap: .round)
        // Keep the whole label inside the chart and its lower inner corner clear of the arc.
        let badgeSize = Self.badgeSize
        let limit = max(0, centre.x - badgeSize.width / 2 - 2)
        let x = min(limit, max(-limit, (radius + 30) * sin(angle)))
        let innerX = max(0, abs(x) - badgeSize.width / 2)
        let outerRadius = radius + Self.clearance
        let y = sqrt(max(0, outerRadius * outerRadius - innerX * innerX))
        let arc = Path { path in
            path.addArc(center: centre, radius: radius, startAngle: .radians(start),
                        endAngle: .radians(start + Double(length)), clockwise: false)
        }
        return ZStack(alignment: .topLeading) {
            arc.stroke(Color.white.opacity(0.14), style: stroke)
            if fraction > 0 {
                arc.trimmedPath(from: 0, to: CGFloat(fraction)).stroke(colour, style: stroke)
            }
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(Theme.elevated.opacity(0.88), in: Circle())
                    .overlay(Circle().strokeBorder(Theme.actionStroke))
                label.font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(width: badgeSize.width, height: badgeSize.height)
            .position(x: centre.x + x, y: centre.y - y - badgeSize.height / 2)
        }
        .accessibilityHidden(true)
    }
}

private struct LiftSparkline: View {
    let points: [LiftTrend.Point]

    var body: some View {
        GeometryReader { proxy in
            let samples = coordinates(in: proxy.size)
            if let start = samples.first, let end = samples.last {
                let curve = makeCurve(through: samples)
                Path { area in
                    area.addPath(curve)
                    area.addLine(to: CGPoint(x: end.x, y: proxy.size.height))
                    area.addLine(to: CGPoint(x: start.x, y: proxy.size.height))
                    area.closeSubpath()
                }
                .fill(LinearGradient(colors: [Theme.amber.opacity(0.32), .clear],
                                     startPoint: .top, endPoint: .bottom))
                curve.stroke(Theme.amber, style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
                Circle().fill(Theme.amber).frame(width: 8, height: 8)
                    .shadow(color: Theme.amber, radius: 5).position(end)
            }
        }
    }

    private func coordinates(in size: CGSize) -> [CGPoint] {
        let values = points.map(\.e1rm)
        guard let low = values.min(), let high = values.max() else { return [] }
        return values.enumerated().map { index, value in
            let progress = values.count > 1 ? CGFloat(index) / CGFloat(values.count - 1) : 0.5
            let level = high > low ? CGFloat((high - value) / (high - low)) : 0.5
            return CGPoint(x: 5 + progress * max(0, size.width - 10), y: 6 + level * max(0, size.height - 14))
        }
    }

    // Horizontal tangents keep the line inside the measured range even at local peaks.
    private func makeCurve(through samples: [CGPoint]) -> Path {
        Path { path in
            guard let first = samples.first else { return }
            path.move(to: first)
            for (a, b) in zip(samples, samples.dropFirst()) {
                let mid = (a.x + b.x) / 2
                path.addCurve(to: b, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: b.y))
            }
        }
    }
}

// MARK: - Shared Block and Log progression views

struct RecordTag: View {
    var body: some View {
        Label("PR", systemImage: "arrow.up.right")
            .labelStyle(.titleAndIcon)
            .font(.caption2.bold()).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 3)
            .foregroundStyle(Theme.colorScheme == .dark ? Theme.background : Color.white)
            .background(Theme.isBento ? Theme.record : Theme.vermilion, in: RoundedRectangle(cornerRadius: 4))
            .accessibilityLabel("Personal record")
    }
}

struct LiftOverview: View {
    let trends: [LiftTrend]
    let units: Units
    let displayUnits: Units
    @State private var selection: String?
    @State private var weeks = 0

    var body: some View {
        if let trend = trends.first(where: { $0.exercise == selection }) ?? trends.first {
            let conversion = UnitConvert(stored: units, display: displayUnits)
            let points = filteredPoints(trend)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Menu {
                        ForEach(trends) { item in
                            Button(item.exercise) { selection = item.exercise }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(trend.exercise).font(.headline).tracking(-0.4)
                            Image(systemName: "chevron.down").font(.caption.bold())
                        }
                        .multilineTextAlignment(.leading).frame(minHeight: 44)
                    }
                    Spacer(minLength: 4)
                    Menu {
                        Picker("Period", selection: $weeks) {
                            Text("6 weeks").tag(6)
                            Text("12 weeks").tag(12)
                            Text("All time").tag(0)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(weeks == 0 ? "All time" : "\(weeks) weeks")
                            Image(systemName: "chevron.down")
                        }
                        .font(.caption.monospaced()).foregroundStyle(Theme.secondaryText)
                        .frame(minHeight: 44).fixedSize(horizontal: true, vertical: false)
                    }
                }
                .tint(Theme.ink)
                if let latest = points.last {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(conversion.toDisplay(latest.e1rm), format: .number.precision(.fractionLength(1)))
                            .font(Theme.isBento ? Theme.heroNumberFont(size: 36) : .largeTitle.bold()).tracking(-1.4)
                        Text("\(displayUnits.display.lowercased()) e1RM").font(.subheadline)
                            .foregroundStyle(Theme.isBento ? Theme.secondaryText : Theme.ink)
                        if latest.hasRecord { RecordTag() }
                    }
                    LiftTrendChart(points: points, conversion: conversion)
                    if points.contains(where: \.hasRecord) {
                        HStack(spacing: 6) {
                            Circle().fill(Theme.isBento ? Theme.record : Theme.vermilion).frame(width: 7, height: 7)
                            Text("Personal record session")
                                .font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                    }
                } else {
                    Text("No sets in this period. Select a longer period to see earlier sessions.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
            }
            .monospacedDigit().foregroundStyle(Theme.ink)
        }
    }

    private func filteredPoints(_ trend: LiftTrend) -> [LiftTrend.Point] {
        guard weeks > 0, let start = Calendar.current.date(byAdding: .weekOfYear, value: -weeks, to: Date())
        else { return trend.points }
        return trend.points.filter { $0.date >= start }
    }
}

private struct LiftTrendChart: View {
    let points: [LiftTrend.Point]
    let conversion: UnitConvert
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Chart(points.indices, id: \.self) { index in
            let point = points[index]
            let value = conversion.toDisplay(point.e1rm)
            LineMark(x: .value("Date", point.date), y: .value("e1RM", value))
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .foregroundStyle(Theme.isBento ? Theme.steel : Theme.ink)
            PointMark(x: .value("Date", point.date), y: .value("e1RM", value))
                .symbolSize(point.hasRecord ? 65 : 18)
                .foregroundStyle(point.hasRecord ? (Theme.isBento ? Theme.record : Theme.vermilion) : Theme.ink)
                .accessibilityLabel(Text(point.hasRecord ? "Personal record session" : "Estimated 1RM"))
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
        .frame(height: 125).padding(.horizontal, 5)
        .accessibilityLabel("Estimated 1RM in \(conversion.display.display.lowercased())")
    }
}

// MARK: - Muscle heat map

/// Per-muscle *recovery-adjusted* working-set volume over the rolling last 7 days, pre-resolved to
/// fill colours so the Canvas figures only do dictionary lookups per region.
///
/// Crediting: a set counts 1.0 toward its exercise's primary muscle and 0.5 toward each secondary.
/// The landmarks count *direct* sets, so the half-credit is a deliberate approximation of the
/// indirect volume compound lifts deliver (a row is roughly half a curl for the biceps).
///
/// Decay: each credit is then weighted by 2^(−age/halfLife) for its muscle group, so the map cools
/// as muscles recover — a leg day burns red the evening it happens, fades through amber the next
/// day or two, and is back to on-target/low by day 3–4 (mirroring the SRA curve) instead of
/// glowing "over" at full strength until it falls off a 7-day cliff. The landmark bands are scaled
/// by the matching steady-state factor (see `heatColor`) so "on target" still means "training this
/// muscle at target weekly volume".
@MainActor
private struct WeeklyMuscleHeat {
    /// True when at least one working set landed inside the window (drives the empty state).
    let hasData: Bool
    let volume: WeeklyMuscleVolume
    private let fill: [Muscle: Color]

    /// Barely-there neutral for untrained muscles and structural pieces (head, hands, …).
    static var dim: Color { Theme.text.opacity(Theme.isBento ? 0.21 : 0.07) }
    // Legend anchors — mid-band representatives of the four ramps below.
    static var low: Color { Theme.text.opacity(Theme.isBento ? 0.35 : 0.16) }
    // Recovery colours stay distinct from the warm brand accent and amber warning band.
    static var onTarget: Color { Theme.isBento ? Theme.steel : Color(red: 0.19, green: 0.35, blue: 0.51) }
    static var high: Color { Theme.isBento ? Theme.amber : Color(red: 0.99, green: 0.63, blue: 0.19) }
    static var over: Color { Theme.isBento ? Theme.accent : Color(red: 0.96, green: 0.28, blue: 0.26) }

    func color(for muscle: Muscle?) -> Color {
        guard let muscle else { return Self.dim }
        return fill[muscle] ?? Self.dim
    }

    init(sessions: [WorkoutSession], programme: Programme, experience: Experience, now: Date = Date()) {
        volume = WeeklyMuscleVolume(sessions: sessions, programme: programme, now: now)
        let sets = volume.credits
        hasData = !sets.isEmpty
        var fills: [Muscle: Color] = [:]
        for m in Muscle.allCases {
            fills[m] = Self.heatColor(sets: sets[m] ?? 0, muscle: m, experience: experience)
        }
        fill = fills
    }

    /// Fill colour for a muscle at a decay-weighted set count. The group landmark is apportioned to
    /// the muscle by `share` so every muscle gets its own MEV/MAV/MRV band, then:
    /// 0 → dim neutral · below MEV → slowly brightening neutral · MEV→MAV → accent-blue ramp ·
    /// MAV→MRV → amber ramp · at/above MRV → red. The band jumps are intentional — crossing a
    /// landmark should be readable at a glance, not smoothed away.
    private static func heatColor(sets: Double, muscle: Muscle, experience: Experience) -> Color {
        let (mev, mav, mrv) = MuscleFatigue.bands(for: muscle, experience: experience)
        guard sets > 0 else { return dim }
        if sets < mev {   // never entered with mev == 0 (core), so the division is safe
            return Theme.text.opacity((Theme.isBento ? 0.26 : 0.07) + 0.11 * (sets / mev))
        }
        if sets < mav {
            let f = (sets - mev) / max(mav - mev, 0.5)
            if Theme.isBento { return onTarget.opacity(0.8 + 0.2 * f) }
            return lerp((0.50, 0.65, 0.77), (0.19, 0.35, 0.51), f)   // pale blue → onTarget
        }
        if sets < mrv {
            let f = (sets - mav) / max(mrv - mav, 0.5)
            if Theme.isBento { return high.opacity(0.85 + 0.15 * f) }
            return lerp((0.98, 0.73, 0.22), (0.99, 0.52, 0.16), f)   // amber → orange
        }
        return over
    }

    private static func lerp(_ from: (r: Double, g: Double, b: Double),
                             _ to: (r: Double, g: Double, b: Double), _ f: Double) -> Color {
        let t = min(max(f, 0), 1)
        return Color(red: from.r + (to.r - from.r) * t,
                     green: from.g + (to.g - from.g) * t,
                     blue: from.b + (to.b - from.b) * t)
    }
}

/// Absolute SVG path on the viewer's left, mirrored about x = 110.
private struct BodyRegion {
    let muscle: Muscle
    let d: String
}

private enum BodyMap {
    static let unitWidth: CGFloat = 220
    static let unitHeight: CGFloat = 440

    // Crown to crotch. Both ends have horizontal tangents for a smooth join with
    // the reflected half. Only the fill closes along the centreline.
    static let contour = """
    M 110 12 C 98 12 91 19.5 92 32 C 92.2 34.6 90 32 91 37 \
    C 92 42 93.5 41 95 46 C 96.5 51 100 51 100 60 C 100 67 93 70 82 73 \
    C 71 76 62 76 56 84 C 50 92 51 100 49 109 \
    C 47 118 44 121 42 134 C 40 147 40 151 37 158 \
    C 34 165 30 168 28 181 C 26 194 25 201 22 210 \
    C 20 216 13 220 11.5 228 C 10.75 232 12 233 14 231 \
    C 16 229 13 240 15 246 C 16 249 19 248 23 242 C 27 236 29 231 30 225 \
    C 31 219 32 216 35 210 C 40 200 49 185 52 174 \
    C 54 166.7 54 161 57 155 C 62 145 64 137 66 122 \
    C 67 114.5 69 114.5 70 122 C 72 137 80 151 80 168 \
    C 80 185 73 195 70 218 C 67 241 65 260 70 288 \
    C 72.5 302 74 308 74 322 C 74 332 68 338 68 354 \
    C 68 370 74 387 74 403 C 74 410 66 415 62 422 \
    C 60 425.5 67 428 74 428 C 81 428 84 427 86 425 \
    C 89 422 86 419 87 413 C 88 407 86.5 404 87 399 \
    C 88.5 384 97 373 97 354 C 97 339 95 335 95 324 \
    C 95 313 99 304 101 290 C 105 262 105 228 110 228
    """

    static let front: [BodyRegion] = [
        // Clavicle and shoulder cap
        BodyRegion(muscle: .traps, d: "M 102 64 C 99 71 90 73.5 80 76.5 C 89 76 100 78 106 80 C 103 75 102 70 102 64 Z"),
        BodyRegion(muscle: .frontDelts, d: "M 78 79 C 67 84 63 99 55 110 C 66 106 72 98 78 90 L 87 79 Z"),
        BodyRegion(muscle: .sideDelts, d: "M 72 79.5 C 55 83 54 93 52 109 C 60 99 62 88 72 79.5 Z"),
        BodyRegion(muscle: .chest, d: "M 90 79.5 C 96 80 103 81 108.8 84 L 108.8 114 C 108.8 120 104 122 96 122 C 82 122 75 117 68 106 C 77 99 82 89 90 79.5 Z"),
        BodyRegion(muscle: .biceps, d: "M 65.5 107.5 C 60 112 55 113 50 114.5 C 43 130 45 144 40.5 156 C 54 152 60.5 143 63 124 Z"),
        BodyRegion(muscle: .forearms, d: "M 40 159 C 29 174 31 187 25 210 C 29 210 31 207 35 200 C 46 181 51.5 176 52.5 153 C 49 156 45 158 40 159 Z"),

        // Rectus abdominis and oblique
        BodyRegion(muscle: .abs, d: "M 108.8 121.5 C 105 124 100 124.5 95 124.5 L 94 140 L 108.8 138 Z"),
        BodyRegion(muscle: .abs, d: "M 108.8 140.5 L 94 142.5 L 94 158 L 108.8 156.5 Z"),
        BodyRegion(muscle: .abs, d: "M 108.8 159 L 94 160.5 L 95 176 L 108.8 175 Z"),
        BodyRegion(muscle: .abs, d: "M 108.8 177.5 L 95 178.5 C 96 192 100 202 108.8 210 Z"),
        BodyRegion(muscle: .abs, d: "M 72 116 C 79 122 85 124 92.5 124.5 C 91 149 90 180 96 196 L 81 183 C 87 160 75 143 72 116 Z"),

        // Outer, central and medial quadriceps frame the adductor wedge.
        BodyRegion(muscle: .quads, d: "M 79 189 C 70 220 67 257 72.5 288 C 75 302 76 311 77 315 C 81 310 84 307 83 302 C 77 272 78 244 80.5 220 C 81.5 210 80 198 79 189 Z"),
        BodyRegion(muscle: .quads, d: "M 81.5 187 L 88 192.5 C 92 210 96 238 94 260 C 93 272 89 292 85 300 C 80 274 80 244 83 220 C 84 210 82.5 198 81.5 187 Z"),
        BodyRegion(muscle: .quads, d: "M 101.5 262 C 100 281 97 298 94 310 C 92 318 85.5 314 86 304 C 93 288 96 271 96.5 263 Z"),
        BodyRegion(muscle: .adductors, d: "M 91.5 195.5 L 108.8 214 C 103 230 104 248 101.5 259.5 L 96.5 260.5 C 99 237 95 213 91.5 195.5 Z"),
        BodyRegion(muscle: .calves, d: "M 76 330 C 73 340 69 347 71 363 C 72 375 76 389 77 399 C 80 376 89 348 76 330 Z"),
        BodyRegion(muscle: .calves, d: "M 91 334 C 97 349 95 366 84 383 C 84 361 86 346 91 334 Z"),
    ]

    static let back: [BodyRegion] = [
        BodyRegion(muscle: .traps, d: "M 108.8 57 L 103 60 C 103 70 93 73 79 77 C 96 88 99 112 108.8 132 Z"),
        BodyRegion(muscle: .rearDelts, d: "M 76.5 78.5 C 57 81 54 91 52 112 C 63 109 72 100 83 86 Z"),
        BodyRegion(muscle: .back, d: "M 85.5 87 C 80 95 74 102 68 107 C 77 116 91 120 102.5 124 C 97 111 95 99 85.5 87 Z"),
        BodyRegion(muscle: .lats, d: "M 71 113 C 81 121 99 124 104 128 L 108.5 136 C 99 155 92 167 82 176 C 85 155 75 143 71 113 Z"),
        BodyRegion(muscle: .lowerBack, d: "M 108.8 141 C 100 159 92 172 81 180 C 94 181 102 189 108.8 197 Z"),
        BodyRegion(muscle: .triceps, d: "M 65.5 108 C 61 111 55 114 50 115 C 44 128 45 144 40.5 156 L 53 155 C 62 140 63 124 65.5 108 Z"),
        BodyRegion(muscle: .forearms, d: "M 40 159 C 30 173 30 190 25 210 C 29 210 32 207 36 201 C 43 189 51 180 52 158 Z"),

        BodyRegion(muscle: .glutes, d: "M 81 183 C 93 184 104 193 108.8 202 L 108.8 221 C 105 232 87 236 72 224 C 73 210 78 195 81 183 Z"),
        BodyRegion(muscle: .hamstrings, d: "M 72 227 C 67 259 71 277 77 315 C 86 297 87 258 86 234 C 81 233 76 230 72 227 Z"),
        BodyRegion(muscle: .hamstrings, d: "M 88.5 234 C 90.5 268 83 298 92 315 C 97 299 102 260 104.5 230.5 C 99 234 94 235 88.5 234 Z"),
        BodyRegion(muscle: .calves, d: "M 76 330 C 72 343 69 350 72 368 C 73 375 76 381 81 385 C 82 362 86 342 76 330 Z"),
        BodyRegion(muscle: .calves, d: "M 92 330 C 96 350 97 368 85 388 C 84.5 369 84 344 92 330 Z"),
    ]

    // Parsed once — Canvas redraws (size changes, heat updates) reuse the same unit-space paths.
    static let mirror = CGAffineTransform(translationX: unitWidth, y: 0).scaledBy(x: -1, y: 1)
    static let frontPaths: [(Muscle, Path)] = paths(front)
    static let backPaths: [(Muscle, Path)] = paths(back)
    static let silhouetteFill: Path = {
        var half = parse(contour)
        half.closeSubpath()
        var p = half
        p.addPath(half.applying(mirror))
        return p
    }()
    static let silhouetteStroke: Path = {
        let half = parse(contour)
        var p = half
        p.addPath(half.applying(mirror))
        return p
    }()

    private static func paths(_ regions: [BodyRegion]) -> [(Muscle, Path)] {
        regions.flatMap { r -> [(Muscle, Path)] in
            let p = parse(r.d)
            return [(r.muscle, p), (r.muscle, p.applying(mirror))]
        }
    }

    /// Minimal SVG path-data parser — absolute `M`(implicit lineto after) / `L` / `C` / `Z` only,
    /// which is all the figure data uses. Kept tiny on purpose; not a general SVG consumer.
    private static func parse(_ d: String) -> Path {
        var path = Path()
        var nums: [CGFloat] = []
        var cmd: Character = " "
        var i = d.startIndex

        func flush() {
            var k = 0
            func pt() -> CGPoint { defer { k += 2 }; return CGPoint(x: nums[k], y: nums[k + 1]) }
            while k < nums.count {
                switch cmd {
                case "M": path.move(to: pt()); cmd = "L"
                case "L": path.addLine(to: pt())
                case "C": let c1 = pt(), c2 = pt(), p = pt(); path.addCurve(to: p, control1: c1, control2: c2)
                default: k = nums.count
                }
            }
            nums.removeAll()
        }

        while i < d.endIndex {
            let ch = d[i]
            if "MLCZ".contains(ch) {
                flush()
                cmd = ch
                if ch == "Z" { path.closeSubpath() }
                i = d.index(after: i)
            } else if ch == " " || ch == "\n" {
                i = d.index(after: i)
            } else {
                var j = i
                while j < d.endIndex, "0123456789.-".contains(d[j]) { j = d.index(after: j) }
                nums.append(CGFloat(Double(d[i..<j]) ?? 0))
                i = j
            }
        }
        flush()
        return path
    }
}

/// One anatomical silhouette drawn in a single Canvas — body fill, hairline outer contour, then
/// every muscle path in the colour supplied by the active Recovery/Strength model. One draw pass
/// per figure, no per-region view overhead.
private struct BodyMapFigure: View {
    let regions: [(Muscle, Path)]
    let accessibilityName: LocalizedStringKey
    let colorForMuscle: (Muscle) -> Color

    var body: some View {
        let bodyFill = Theme.colorScheme == .dark
            ? Color(red: 0.11, green: 0.125, blue: 0.135)
            : Color(red: 0.905, green: 0.890, blue: 0.855)
        let outline = Theme.ink.opacity(Theme.isBento ? 0.56 : 0.28)
        let seamWidth: CGFloat = Theme.isBento ? 0.85 : 0.6
        let paper = Theme.background

        Canvas { ctx, size in
            let s = min(size.width / BodyMap.unitWidth, size.height / BodyMap.unitHeight)
            guard s > 0 else { return }
            ctx.translateBy(x: (size.width - BodyMap.unitWidth * s) / 2,
                            y: (size.height - BodyMap.unitHeight * s) / 2)
            ctx.scaleBy(x: s, y: s)
            ctx.fill(BodyMap.silhouetteFill, with: .color(bodyFill))

            // Keep both strokes in screen points as the card changes size.
            ctx.stroke(BodyMap.silhouetteStroke, with: .color(outline), lineWidth: 1.1 / s)
            let seam = StrokeStyle(lineWidth: seamWidth / s, lineJoin: .round)
            for (muscle, path) in regions {
                ctx.fill(path, with: .color(colorForMuscle(muscle)))
                ctx.stroke(path, with: .color(paper), style: seam)
            }
        }
        .aspectRatio(BodyMap.unitWidth / BodyMap.unitHeight, contentMode: .fit)
        .accessibilityLabel(Text(accessibilityName))
    }
}

private struct BodyMapPair: View {
    let accessibilityName: LocalizedStringKey
    let colorForMuscle: (Muscle) -> Color

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            figure(BodyMap.frontPaths, "Front")
            figure(BodyMap.backPaths, "Back")
        }
        .frame(maxWidth: 340)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    private func figure(_ regions: [(Muscle, Path)], _ label: LocalizedStringKey) -> some View {
        VStack(spacing: 6) {
            BodyMapFigure(regions: regions, accessibilityName: accessibilityName,
                          colorForMuscle: colorForMuscle)
            Text(label)
                .font(.caption.weight(.medium))
                .tracking(0.6)
                .foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct BodyMapLegend: View {
    let entries: [(Color, LocalizedStringKey)]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { items }
            VStack(alignment: .leading, spacing: 6) { items }
        }
        .frame(maxWidth: .infinity)
    }

    private var items: some View {
        ForEach(entries.indices, id: \.self) { index in
            let (color, label) = entries[index]
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(color)
                    .frame(width: 10, height: 10)
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.cardStroke, lineWidth: 1))
                Text(label).font(.caption2).foregroundStyle(Theme.secondaryText)
            }
        }
    }
}

/// The signature Progress visual: front/back segmented silhouettes tinted by each muscle's
/// recovery-adjusted recent volume relative to its share of the group's MEV/MAV/MRV landmarks —
/// hot right after training, cooling back toward neutral as the muscle recovers.
private struct MuscleHeatCard: View {
    private let heat: WeeklyMuscleHeat
    private let experience: Experience

    init(sessions: [WorkoutSession], programme: Programme, experience: Experience) {
        // Totals are computed once here (per data update), not per body evaluation.
        self.experience = experience
        heat = WeeklyMuscleHeat(sessions: sessions, programme: programme, experience: experience)
    }

    var body: some View {
        CardSection(title: "Muscle heat") {
            BodyMapPair(accessibilityName: "Muscle recovery map", colorForMuscle: heat.color(for:))

            if heat.hasData {
                VStack(spacing: 8) {
                    BodyMapLegend(entries: [
                        (WeeklyMuscleHeat.low, "Low"),
                        (WeeklyMuscleHeat.onTarget, "On target"),
                        (WeeklyMuscleHeat.high, "High"),
                        (WeeklyMuscleHeat.over, "Fatigued")
                    ])
                    Text("Last 7 days · cools as muscles recover")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                }
            } else {
                Text("No workouts in the last 7 days — complete a session to light this up.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }

            if !heat.volume.direct.isEmpty {
                DisclosureGroup("Weekly sets by muscle") {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(muscles) { muscle in
                            volumeRow(muscle)
                        }
                        Text("Sets count direct work. Fatigue includes supporting work too.")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(.top, 12)
                }
                .font(.subheadline.weight(.medium))
            }
        }
    }

    private var muscles: [Muscle] {
        let volume = heat.volume
        return Muscle.allCases.filter { volume.direct[$0] != nil || volume.credits[$0] != nil }
            .sorted { volume.direct[$0, default: 0] > volume.direct[$1, default: 0] }
    }

    private func volumeRow(_ muscle: Muscle) -> some View {
        let count = heat.volume.direct[muscle, default: 0]
        let credit = heat.volume.credits[muscle, default: 0]
        let bands = MuscleFatigue.bands(for: muscle, experience: experience)
        let status: LocalizedStringKey
        if credit >= bands.mrv { status = "Fatigued" }
        else if credit >= bands.mav { status = "High" }
        else if credit > 0 && credit >= bands.mev { status = "On target" }
        else { status = "Low" }
        return VStack(spacing: 6) {
            HStack {
                Text(muscle.display)
                Spacer()
                Text(count == 1 ? "1 set" : "\(count) sets")
                Text(status).foregroundStyle(credit >= bands.mrv ? Theme.vermilion : Theme.secondaryText)
            }
            GeometryReader { proxy in
                Theme.hairline.overlay(alignment: .leading) {
                    (Theme.isBento ? Theme.steel : Theme.ink).frame(width: proxy.size.width * min(1, credit / bands.mrv))
                }
            }
            .frame(height: 3).accessibilityHidden(true)
        }
        .font(.footnote).monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

/// Long-horizon counterpart to the recovery heat map. Scores are exercise-normalised before being
/// projected onto muscles, so a squat's kilograms are never compared directly with a row's. The
/// paired checks are the decision surface; the body is a quick visual summary of the same evidence.
private struct StrengthBalanceCard: View {
    private let assessment: StrengthBalance.Assessment
    private let experience: Experience

    init(sessions: [WorkoutSession], programme: Programme, profile: TrainingProfile?) {
        experience = profile?.experience ?? .intermediate
        let fallbackBodyweight: Double
        if let profile {
            fallbackBodyweight = UnitConvert(stored: profile.units, display: programme.units)
                .toDisplay(profile.bodyweight)
        } else {
            fallbackBodyweight = sessions.lazy.flatMap(\.sortedLogs)
                .map(\.bodyweightAtTime).first { $0 > 0 } ?? 80
        }

        let catalog = ExerciseCatalog.shared
        let observations: [StrengthBalance.Observation] = sessions.filter { $0.date >= (profile?.baselineResetAt ?? .distantPast) }.flatMap { session in
            session.sortedLogs.compactMap { log in
                guard log.completed, !log.isWarmup, log.metric == .reps, log.e1RM > 0 else { return nil }
                let definition = catalog.exercise(id: log.exerciseID)
                guard let primary = log.primaryMuscle ?? definition?.primaryMuscle else { return nil }
                let secondary = log.primaryMuscle == nil
                    ? (definition?.secondaryMuscles ?? []) : log.secondaryMuscles
                return StrengthBalance.Observation(
                    exerciseID: log.exerciseID,
                    exerciseName: log.exerciseName,
                    sessionDate: session.date,
                    e1RM: log.e1RM,
                    bodyweight: log.bodyweightAtTime > 0 ? log.bodyweightAtTime : fallbackBodyweight,
                    primaryMuscle: primary,
                    secondaryMuscles: secondary
                )
            }
        }
        assessment = StrengthBalance.assess(
            observations: observations,
            definitions: catalog.all,
            profile: .init(sex: profile?.sex ?? .male, experience: experience,
                           fallbackBodyweight: fallbackBodyweight)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            CardSection(title: "Strength map") {
                if assessment.hasData {
                    BodyMapPair(accessibilityName: "Muscle strength map") { muscle in
                        StrengthMuscleScale.color(for: assessment.muscleScores[muscle])
                    }

                    VStack(spacing: 8) {
                        BodyMapLegend(entries: [
                            (StrengthMuscleScale.developing, "Developing"),
                            (StrengthMuscleScale.atLevel, "At level"),
                            (StrengthMuscleScale.ahead, "Ahead")
                        ])
                        Text("100 = your \(experience.display.lowercased()) strength standard · best performances from the last 12 weeks")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                            .multilineTextAlignment(.center)
                    }

                    if !assessment.ignoredExerciseNames.isEmpty {
                        Label("Not scored: \(shortList(assessment.ignoredExerciseNames)). These movements do not have a comparable Werk strength standard.",
                              systemImage: "info.circle")
                            .font(.caption2).foregroundStyle(Theme.secondaryText)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Not enough comparable strength history", systemImage: "figure.strengthtraining.traditional")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                        Text("Log a loaded squat, hinge, push or pull in at least two sessions. Timed holds, carries and isolation work stay out because their 1RMs are not directly comparable.")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                }
            }

            if assessment.hasData {
                CardSection(title: "Balance checks") {
                    ForEach(Array(assessment.pairs.enumerated()), id: \.element.id) { index, pair in
                        if index > 0 { Rectangle().fill(Theme.cardStroke).frame(height: 1) }
                        pairView(pair)
                    }
                }
            }
        }
    }

    @ViewBuilder private func pairView(_ pair: StrengthBalance.PairAssessment) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(pair.title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                Spacer()
                if let confidence = pair.confidence { confidenceBadge(confidence) }
            }

            if let left = pair.left, let right = pair.right {
                let maximum = max(left.points, right.points, 1)
                scoreBar(pair.leftPattern.display, score: left.points, maximum: maximum,
                         color: Theme.rir)
                scoreBar(pair.rightPattern.display, score: right.points, maximum: maximum,
                         color: StrengthMuscleScale.ahead)

                Text(summary(for: pair))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(pair.isActionable ? AnyShapeStyle(.orange) : AnyShapeStyle(Theme.accent))
                Text("Based on \(evidenceNames(left)) · \(evidenceNames(right))")
                    .font(.caption2).foregroundStyle(Theme.secondaryText)

                if pair.isActionable, let weaker = pair.weakerPattern {
                    Label(trainingCue(for: weaker), systemImage: "arrow.up.forward.circle")
                        .font(.caption).foregroundStyle(.orange)
                } else if let gap = pair.gap, gap >= 0.10, pair.confidence == .low,
                          let weaker = pair.weakerPattern {
                    Text("Log another 1–2 \(weaker.display.lowercased()) sessions before changing your programme.")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
            } else {
                let missing = [pair.left == nil ? pair.leftPattern.display.lowercased() : nil,
                               pair.right == nil ? pair.rightPattern.display.lowercased() : nil]
                    .compactMap { $0 }
                Text("Log recent \(missing.joined(separator: " and ")) work to complete this comparison.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.vertical, 3)
    }

    private func scoreBar(_ label: String, score: Int, maximum: Int, color: Color) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(label).font(.caption).foregroundStyle(Theme.secondaryText)
                Spacer()
                Text("\(score)").font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.text)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.text.opacity(0.07))
                    Capsule().fill(color)
                        .frame(width: geometry.size.width * min(Double(score) / Double(maximum), 1))
                }
            }
            .frame(height: 6)
        }
    }

    private func confidenceBadge(_ confidence: StrengthBalance.Confidence) -> some View {
        Text(confidence.display)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(confidence == .high ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.secondaryText))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Theme.text.opacity(0.055), in: Capsule())
    }

    private func summary(for pair: StrengthBalance.PairAssessment) -> String {
        guard let gap = pair.gap else { return "More data needed" }
        let percent = Int((gap * 100).rounded())
        guard percent >= 10, let stronger = pair.strongerPattern,
              let weaker = pair.weakerPattern else {
            return "Closely matched — \(percent)% apart."
        }
        return "\(weaker.display) trails \(stronger.display.lowercased()) by \(percent)%."
    }

    private func trainingCue(for pattern: StrengthBalance.Pattern) -> String {
        switch pattern {
        case .horizontalPull:
            return "Give a row the next progression-priority slot instead of adding more total work."
        case .horizontalPush:
            return "Give a bench or dumbbell press the next progression-priority slot."
        case .verticalPull:
            return "Prioritise progressing a pull-up or pulldown variation next."
        case .verticalPush:
            return "Prioritise progressing an overhead-press variation next."
        case .kneeDominant:
            return "Prioritise progressing a squat or lunge variation next."
        case .hipDominant:
            return "Prioritise progressing an RDL or deadlift variation next."
        }
    }

    private func evidenceNames(_ score: StrengthBalance.Score) -> String {
        shortList(score.evidence.map(\.exerciseName))
    }

    private func shortList(_ names: [String]) -> String {
        let unique = Array(Set(names)).sorted()
        guard unique.count > 2 else { return unique.joined(separator: " + ") }
        return unique.prefix(2).joined(separator: " + ") + " +\(unique.count - 2)"
    }
}

/// A cool blue-to-violet scale, intentionally unrelated to the green/amber/red recovery language.
/// Missing evidence stays neutral; these colours represent performance relative to the athlete's
/// selected experience standard, not fatigue or injury risk.
@MainActor
private enum StrengthMuscleScale {
    static var dim: Color { Theme.text.opacity(Theme.isBento ? 0.21 : 0.07) }
    static let developing = Color(red: 0.30, green: 0.48, blue: 0.94)
    static var atLevel: Color { Theme.isBento ? Theme.steel : Color(red: 0.20, green: 0.74, blue: 0.90) }
    static let ahead = Color(red: 0.68, green: 0.42, blue: 0.96)

    static func color(for score: StrengthBalance.MuscleScore?) -> Color {
        guard let score else { return dim }
        if score.ratio < 0.85 { return developing }
        if score.ratio <= 1.15 { return atLevel }
        return ahead
    }
}
