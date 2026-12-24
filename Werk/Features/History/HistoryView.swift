import SwiftUI
import SwiftData
import Charts

/// Logged history + estimated-1RM trend per exercise (the real strength curve under the wave).
struct HistoryView: View {
    let programme: Programme
    @Environment(\.modelContext) private var context
    @Environment(\.displayScale) private var displayScale
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    @Query private var sessions: [WorkoutSession]
    @Query private var profiles: [TrainingProfile]

    private var displayUnits: Units { resolvedDisplayUnits(programme.units, override: displayOverrideRaw) }
    @State private var sessionToDelete: WorkoutSession?
    @State private var sessionToEdit: WorkoutSession?
    @State private var expanded: Set<PersistentIdentifier> = []
    @State private var expandedLifts: Set<String> = []
    @State private var tab: Tab = .workouts
    @State private var bodyInsight: BodyInsight = .recovery

    private enum Tab: String, CaseIterable { case workouts = "Workouts", lifts = "Lifts" }
    private enum BodyInsight: String, CaseIterable {
        case recovery = "Recovery"
        case strength = "Strength"
    }

    init(programme: Programme) {
        self.programme = programme
        let id = programme.uuid
        _sessions = Query(
            filter: #Predicate<WorkoutSession> { $0.programmeID == id && $0.isComplete },
            sort: \.date, order: .forward
        )
    }

    var body: some View {
        WerkScreen(title: "Log", chromeProgramme: programme) {
            VStack(spacing: 16) {
                Theme.ink.frame(height: 2)
                Picker("View", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).controlSize(.large)
            }
            .werkReadableWidth().werkFullWidth()

            if sessions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label("No history yet", systemImage: "chart.line.uptrend.xyaxis")
                        .font(.headline).foregroundStyle(Theme.text)
                    Text("Complete a session and your estimated-1RM trend will appear here.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                .werkFullWidth()
            } else {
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
        .sheet(item: $sessionToEdit) { session in
            EditSessionView(session: session, programme: programme)
        }
    }

    // MARK: - Lifts tab

    @ViewBuilder private var liftsTab: some View {
        let trends = LiftTrend.series(in: sessions)
        if trends.isEmpty {
            Text("Log a few sets and your strength trends will appear here.")
                .font(.subheadline).foregroundStyle(Theme.secondaryText)
        } else {
            LiftOverview(trends: trends, units: programme.units, displayUnits: displayUnits)
        }

        VStack(alignment: .leading, spacing: 12) {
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
                AtelierSectionHeader(title: "All lifts").padding(.bottom, 10)
                ForEach(trends) { trend in
                    Theme.hairline.frame(height: 1 / displayScale)
                    liftRow(trend)
                }
            }
            .monospacedDigit()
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
                VStack(alignment: .leading, spacing: 2) {
                    Text(insight.rawValue).font(.subheadline.weight(.semibold))
                    Text(detail).font(.caption2).foregroundStyle(Theme.secondaryText)
                }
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
                    VStack(alignment: .leading, spacing: 2) {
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
        .padding(.vertical, 10)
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
            .padding(.bottom, 18)
            if recoveryCount > 0 {
                InfoRow(label: "Recovery entries", value: "\(recoveryCount)").padding(.bottom, 12)
            }
            Theme.ink.frame(height: 2)
            ForEach(entries, id: \.session.persistentModelID) { entry in
                sessionRow(entry)
                Theme.hairline.frame(height: 1 / displayScale)
            }
        }
        .foregroundStyle(Theme.ink).monospacedDigit()
        .werkReadableWidth().werkFullWidth()
    }

    private func metric(_ count: Int, _ title: LocalizedStringKey) -> some View {
        VStack(spacing: 4) {
            Text("\(count)").font(.title.bold()).tracking(-1)
                .lineLimit(1).minimumScaleFactor(0.7)
            AtelierSectionHeader(title: title)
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
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(session.date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).year())
                        Spacer()
                        Text("Week \(session.week)").foregroundStyle(Theme.secondaryText)
                    }
                    .font(.caption.monospaced().weight(.semibold)).tracking(0.6).textCase(.uppercase)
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
                .padding(.vertical, 16).contentShape(Rectangle())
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
                .padding(.vertical, 12)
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
        VStack(alignment: .leading, spacing: 8) {
            ForEach(byOrder.keys.sorted(), id: \.self) { order in
                let logs = (byOrder[order] ?? []).sorted { $0.setIndex < $1.setIndex }
                let note = session.exerciseNote(forOrder: order)
                // A mid-session swap leaves two lifts in one slot: name both, in the order done.
                let names: [String] = logs.map(\.exerciseName).reduce(into: []) { if $0.last != $1 { $0.append($1) } }
                VStack(alignment: .leading, spacing: 2) {
                    Text(names.joined(separator: " → "))
                        .font(.caption.weight(.medium)).foregroundStyle(Theme.text)
                    Text(logs.map(setText).joined(separator: "   "))
                        .font(.caption2.monospaced()).foregroundStyle(Theme.secondaryText)
                    // The athlete's own "how did it go" note for this lift, if they left one.
                    if !note.isEmpty {
                        Label(note, systemImage: "text.bubble")
                            .font(.caption2).foregroundStyle(Theme.secondaryText)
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
                VStack(alignment: .leading, spacing: 4) {
                    Label("Session review", systemImage: "sparkles")
                        .font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                    MarkdownText(markdown: session.coachReview)
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
                .padding(.top, 4)
            }
        }
        .padding(.top, 4).padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func setText(_ log: SetLog) -> String {
        let w = Format.load(log.actualLoad, units: programme.units, display: displayUnits, mode: log.loadMode)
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

// MARK: - Shared Block and Log progression views

struct RecordTag: View {
    var body: some View {
        Label("PR", systemImage: "arrow.up.right")
            .labelStyle(.titleAndIcon)
            .font(.caption2.bold()).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 3)
            .foregroundStyle(Theme.selected == .classic ? Theme.background : Color.white)
            .background(Theme.vermilion, in: RoundedRectangle(cornerRadius: 4))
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
            VStack(alignment: .leading, spacing: 6) {
                Theme.ink.frame(height: 2)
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
                            .font(.largeTitle.bold()).tracking(-1.4)
                        Text("\(displayUnits.display.lowercased()) e1RM").font(.subheadline)
                        if latest.hasRecord { RecordTag() }
                    }
                    LiftTrendChart(points: points, conversion: conversion)
                    if points.contains(where: \.hasRecord) {
                        HStack(spacing: 6) {
                            Circle().fill(Theme.vermilion).frame(width: 7, height: 7)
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
                .foregroundStyle(Theme.ink)
            PointMark(x: .value("Date", point.date), y: .value("e1RM", value))
                .symbolSize(point.hasRecord ? 65 : 18)
                .foregroundStyle(point.hasRecord ? Theme.vermilion : Theme.ink)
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
    private let fill: [Muscle: Color]

    /// Barely-there neutral for untrained muscles and structural pieces (head, hands, …).
    static var dim: Color { Theme.text.opacity(0.07) }
    // Legend anchors — mid-band representatives of the four ramps below.
    static var low: Color { Theme.text.opacity(0.16) }
    // Recovery colours stay distinct from the warm brand accent and amber warning band.
    static let onTarget = Color(red: 0.19, green: 0.35, blue: 0.51)
    static let high = Color(red: 0.99, green: 0.63, blue: 0.19)
    static let over = Color(red: 0.96, green: 0.28, blue: 0.26)

    func color(for muscle: Muscle?) -> Color {
        guard let muscle else { return Self.dim }
        return fill[muscle] ?? Self.dim
    }

    init(sessions: [WorkoutSession], programme: Programme, experience: Experience, now: Date = Date()) {
        let sets = WeeklyMuscleVolume(sessions: sessions, programme: programme, now: now).credits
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
            return Theme.text.opacity(0.07 + 0.11 * (sets / mev))
        }
        if sets < mav {
            let f = (sets - mev) / max(mav - mev, 0.5)
            return lerp((0.50, 0.65, 0.77), (0.19, 0.35, 0.51), f)   // pale blue → onTarget
        }
        if sets < mrv {
            let f = (sets - mav) / max(mrv - mav, 0.5)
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

/// One anatomical muscle region: an SVG-style path (`M/L/C/Z`, absolute) in BodyMap's unit space.
/// Every region is authored for the viewer-LEFT side and mirrored about the centreline, so the
/// figure is symmetric by construction; centred masses (the trap diamond, glutes, abs column)
/// are authored as their left half and completed by the same mirror.
private struct BodyRegion {
    let muscle: Muscle
    let d: String
}

/// Anatomical figure data in a 220 × 440 unit space (centreline x = 110), plus the parsed-path
/// caches the Canvas draws from. The coordinates were authored and hand-tuned against offline
/// CoreGraphics renders (scratchpad harness) until the figure read as human — adjust them the
/// same way, never blind.
private enum BodyMap {
    static let unitWidth: CGFloat = 220
    static let unitHeight: CGFloat = 440

    /// Outer body contour, OPEN, from the crown (110, 6) down the viewer-left side — around the
    /// arm, hand, leg and foot — ending at the crotch (110, 232). Stroked as-is for the outline
    /// (two mirrored halves meet seamlessly at crown and crotch); closed for the silhouette fill
    /// (the straight closing edge lies on the centreline, so the two half-fills abut invisibly).
    static let contour = """
    M  110 6 C  99 6  91.5 15  91.5 30 C  91.5 41  96 48  102 53 L  101 64 \
    C  95 72  83 75  70 80 C  56 85  47 93  47 106 C  46 126  45 146  42.5 164 C  39 174  37 188  35 198 C  34.5 204  35.5 208  36.5 211 \
    C  32.9 217.1  27.6 226.9  26.3 234.6 C  25.1 240.1  29.1 240.1  31.2 236.8 C  29 243.4  26.7 249.9  27.5 255.4 C  28.4 259.8  31.4 258.7  32.6 254.3 \
    C  32.4 259.8  34.3 262  36.4 258.7 C  39.6 254.3  41.9 246.6  44.1 240.1 L  48.6 225.8 C  50.8 219.3  52 215.2  50 211 C  52.5 196  54.5 180  57 166 C  59 154  60.5 143  62 134 L  70 118 \
    C  74 131.8  78 145  78 156.6 C  78 169.8  77 179.7  77 187 C  76.5 191  77.5 194.5  79 198 \
    C  73 210  69.4 232  68.7 252 C  67.8 276  70 298  74.4 314.5 C  75 325.4  75.7 334.2  76.5 340.7 \
    C  72.3 345  69.8 360.1  70.1 377.5 C  70.6 392.6  75.1 405.6  78.9 413.2 C  78.7 418.6  77.5 424  74.3 428.3 \
    C  71.2 432.7  73 437  78 437 L  92 437 C  96 437  98.1 433.8  97.3 428.3 L  95.9 412.1 \
    C  95.4 399.1  93.9 384  93.5 366.6 C  93.9 355.8  95.3 345  96.7 334.2 L  96.9 327.6 C  97.3 318.9  98.5 312.3  99.8 303.5 \
    C  101.5 283.8  103.2 264.2  104.9 246.6 C  106.3 233.5  107.7 222.6  110 216
    """

    static let front: [BodyRegion] = [
        // traps visible from the front: the slope from neck to shoulder
        BodyRegion(muscle: .traps, d: "M  102 64 C  96 70  86 74  75 78 C  84 80  96 77  102 72 Z"),
        // shoulder caps: front delt (inner lobe) + side delt (outer)
        BodyRegion(muscle: .frontDelts, d: "M  82 82 C  75 84  71 90  71 98 C  75 94  82 90  88 88 C  87 84  85 81  82 82 Z"),
        BodyRegion(muscle: .sideDelts, d: "M  78 82 C  64 85  50 94  50 106 C  50 114  55 117  59 113 C  66 106  70 96  78 90 Z"),
        // pec slab: clavicle line to sternum, rounded lower edge
        BodyRegion(muscle: .chest, d: "M  108 84 L  86 85 C  77 86  71 93  71 102 C  71 116  82 128  95 131 C  102 131.8  108 129  108 122 Z"),
        BodyRegion(muscle: .biceps, d: "M  60 116 C  52 122  47 133.5  46 144.4 C  45.5 155.3  50 162.9  55 166.2 C  62 162.4  64.5 151  64.5 139.1 C  64.5 128  63 119  60 116 Z"),
        BodyRegion(muscle: .forearms, d: "M  54 169.8 C  46 176.4  40 187.9  37.5 199.5 C  36.5 206.1  37 211  39 213.5 C  46 208.6  51 197.8  54.5 186.3 C  56.5 178.9  56.5 173.9  54 169.8 Z"),
        // rectus abdominis: four stacked cells per side (the mirror completes the six-pack grid)…
        BodyRegion(muscle: .abs, d: "M  108 136.8 L  96 138.4 C  94 141.7  94 146.7  96 150 L  108 150.8 Z"),
        BodyRegion(muscle: .abs, d: "M  108 154.1 L  96 153.3 C  94 156.6  94 161.5  96 164.8 L  108 165.7 Z"),
        BodyRegion(muscle: .abs, d: "M  108 169 L  96 168.1 C  94 171.4  94 176.4  96 179.7 L  108 180.5 Z"),
        BodyRegion(muscle: .abs, d: "M  108 183.8 L  96 183 C  95 189.6  98 197.8  104 202.8 C  106 199.5  108 192.9  108 187.9 Z"),
        // …plus the oblique strip down the waist
        BodyRegion(muscle: .abs, d: "M  92 140.1 C  86 145  82 154.9  82 164.8 C  82 176.4  86 186.3  92 192.9 C  94 186.3  93 176.4  92 166.5 C  91 156.6  91 146.7  92 140.1 Z"),
        // quads: vastus lateralis (outer), rectus femoris (mid), vastus medialis (inner teardrop)
        BodyRegion(muscle: .quads, d: "M  77.4 231.3 C  71.9 244.5  70.1 268.5  71.3 290.4 C  71.8 303.5  74.4 314.5  78.3 318.9 C  82.6 310.1  84.4 288.2  84.1 268.5 C  83.8 248.8  81.3 235.7  77.4 231.3 Z"),
        BodyRegion(muscle: .quads, d: "M  89.5 229.1 C  86 242.3  84.2 266.3  84.4 288.2 C  84.9 301.4  86.6 310.1  89.5 312.3 C  93.8 303.5  96.6 281.7  97.4 259.8 C  97 242.3  93.4 231.3  89.5 229.1 Z"),
        BodyRegion(muscle: .quads, d: "M  97.8 275.1 C  95.4 286  94.9 301.4  96.5 312.3 C  98.3 318.9  101.3 317.8  102.6 310.1 C  104 299.2  103.5 283.8  101.8 276.2 C  100 270.7  99 270.7  97.8 275.1 Z"),
        BodyRegion(muscle: .adductors, d: "M  101.5 229.1 C  98.1 240.1  96.6 253.2  98.1 268.5 C  101.2 264.2  104.7 251  106.2 237.9 C  106.5 229.1  104.6 225.8  101.5 229.1 Z"),
        // calf mass as seen from the front (tibialis/peroneal sliver)
        BodyRegion(muscle: .calves, d: "M  79.5 340.7 C  75.1 351.5  73.5 368.8  74.8 386.1 C  75.5 394.8  78.3 400.2  81.3 401.3 C  84.6 392.6  86.3 373.1  85.8 358 C  85.3 346.1  82.5 340.7  79.5 340.7 Z"),
    ]

    static let back: [BodyRegion] = [
        // traps: half-diamond from neck to shoulder, tapering to mid-spine
        BodyRegion(muscle: .traps, d: "M  110 58 C  103 64  93 71  80 78 C  89 85  98 99  103 119 C  106 131  109 140.9  110 145.9 Z"),
        BodyRegion(muscle: .rearDelts, d: "M  72 82 C  60 86  51 95  51 106 C  51 112  56 116  60 112 C  66 105  71 96  76 88 C  75 84  74 81  72 82 Z"),
        // upper back (rhomboid / teres area) tucked between the trap edge and lat top
        BodyRegion(muscle: .back, d: "M  90 96 C  83 100  78 108  78 118 C  82 124  88 127  93 128 C  96 120  97 108  95 100 C  94 96  92 94  90 96 Z"),
        // lats: wing from armpit to waist taper, seam under the trap diamond
        BodyRegion(muscle: .lats, d: "M  76 124 C  85 129  97 131.8  105 133.5 L  107 138.4 C  106 156.6  102 173.1  95 183 C  90 174.7  83 161.5  79 150 C  76 140.1  75 131.8  76 124 Z"),
        // erector column beside the spine
        BodyRegion(muscle: .lowerBack, d: "M  108 148.3 L  101 151.6 C  99 164.8  100 184.6  103 201.1 C  105 206.1  108 207.7  108 201.1 Z"),
        BodyRegion(muscle: .triceps, d: "M  60 114 C  52 120  47 133.5  46 146 C  45.5 156.9  50 164.5  55 167.8 C  62 163.2  64.5 151  64.5 137.4 C  64.5 126  63 117  60 114 Z"),
        BodyRegion(muscle: .forearms, d: "M  52 171.4 C  45 178  39 189.6  37.5 201.1 C  36.5 207.7  37.5 211.9  39.5 214.3 C  46 208.6  51 197.8  54 186.3 C  55.5 179.7  54.5 174.7  52 171.4 Z"),
        BodyRegion(muscle: .glutes, d: "M  109 209.4 C  94 209.4  83 215.2  79.6 226.9 C  75.9 244.5  80.3 262  92.1 268.5 C  100.9 272.9  107.1 267.4  107.6 253.2 Z"),
        // hamstrings: two long heads
        BodyRegion(muscle: .hamstrings, d: "M  77.8 277.3 C  73.3 290.4  71.6 310.1  73.9 329.8 C  75.5 340.7  78.2 347.2  81.2 349.3 C  84.5 340.7  86.3 318.9  86 299.2 C  85.5 284.9  81.8 277.3  77.8 277.3 Z"),
        BodyRegion(muscle: .hamstrings, d: "M  89.7 279.5 C  86.2 292.6  84.5 312.3  85.8 332 C  86.4 342.8  89.2 349.3  92.1 350.4 C  96.5 340.7  98.3 318.9  98 299.2 C  97.5 284.9  93.7 279.5  89.7 279.5 Z"),
        // gastrocnemius: two heads per leg
        BodyRegion(muscle: .calves, d: "M  77.2 349.3 C  72.8 360.1  71.1 377.5  72.6 392.6 C  73.3 401.3  77.1 405.6  80.3 401.3 C  83.6 392.6  84.3 373.1  83.8 360.1 C  83.1 351.5  80.3 346.1  77.2 349.3 Z"),
        BodyRegion(muscle: .calves, d: "M  89.1 351.5 C  86.8 360.1  85.2 375.3  86.8 388.3 C  87.5 395.9  90.4 398  92.6 393.7 C  94.9 384  95.5 366.6  94.9 356.9 C  94.2 349.3  91.3 346.1  89.1 351.5 Z"),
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

    /// Slightly lifted from the card surface so the figure reads as a body, not a hole.
    private static let bodyFill = Color(red: 0.10, green: 0.115, blue: 0.12)

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width / BodyMap.unitWidth, size.height / BodyMap.unitHeight)
            ctx.translateBy(x: (size.width - BodyMap.unitWidth * s) / 2,
                            y: (size.height - BodyMap.unitHeight * s) / 2)
            ctx.scaleBy(x: s, y: s)
            ctx.fill(BodyMap.silhouetteFill, with: .color(Self.bodyFill))
            // Hairline contour: width is specified in unit space, so divide the on-screen width out.
            ctx.stroke(BodyMap.silhouetteStroke, with: .color(Theme.text.opacity(0.30)), lineWidth: 1.2 / s)
            for (muscle, path) in regions {
                ctx.fill(path, with: .color(colorForMuscle(muscle)))
            }
        }
        .aspectRatio(BodyMap.unitWidth / BodyMap.unitHeight, contentMode: .fit)
        .accessibilityLabel(Text(accessibilityName))
    }
}

/// The signature Progress visual: front/back segmented silhouettes tinted by each muscle's
/// recovery-adjusted recent volume relative to its share of the group's MEV/MAV/MRV landmarks —
/// hot right after training, cooling back toward neutral as the muscle recovers.
private struct MuscleHeatCard: View {
    private let heat: WeeklyMuscleHeat

    init(sessions: [WorkoutSession], programme: Programme, experience: Experience) {
        // Totals are computed once here (per data update), not per body evaluation.
        heat = WeeklyMuscleHeat(sessions: sessions, programme: programme, experience: experience)
    }

    var body: some View {
        CardSection(title: "Muscle heat") {
            HStack(alignment: .top, spacing: 24) {
                figure(BodyMap.frontPaths, "Front")
                figure(BodyMap.backPaths, "Back")
            }
            .frame(maxWidth: 340)              // keeps the figures human-scaled on wide screens
            .frame(maxWidth: .infinity)        // …while centring them in the card
            .padding(.top, 4)

            if heat.hasData {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 14) {
                        legendItem(WeeklyMuscleHeat.low, "Low")
                        legendItem(WeeklyMuscleHeat.onTarget, "On target")
                        legendItem(WeeklyMuscleHeat.high, "High")
                        legendItem(WeeklyMuscleHeat.over, "Fatigued")
                    }
                    Text("Last 7 days · cools as muscles recover")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
            } else {
                Text("No workouts in the last 7 days — complete a session to light this up.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
    }

    private func figure(_ regions: [(Muscle, Path)], _ label: LocalizedStringKey) -> some View {
        VStack(spacing: 8) {
            BodyMapFigure(regions: regions, accessibilityName: "Muscle recovery map",
                          colorForMuscle: heat.color(for:))
            Text(label).font(.caption2).foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity)
    }

    private func legendItem(_ color: Color, _ label: LocalizedStringKey) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3)
                .fill(color)
                .frame(width: 10, height: 10)
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.cardStroke, lineWidth: 1))
            Text(label).font(.caption2).foregroundStyle(Theme.secondaryText)
        }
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
                    HStack(alignment: .top, spacing: 24) {
                        figure(BodyMap.frontPaths, "Front")
                        figure(BodyMap.backPaths, "Back")
                    }
                    .frame(maxWidth: 340)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)

                    HStack(spacing: 14) {
                        legendItem(StrengthMuscleScale.developing, "Developing")
                        legendItem(StrengthMuscleScale.atLevel, "At level")
                        legendItem(StrengthMuscleScale.ahead, "Ahead")
                    }
                    Text("100 = your \(experience.display.lowercased()) strength standard · best performances from the last 12 weeks")
                        .font(.caption).foregroundStyle(Theme.secondaryText)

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

    private func figure(_ regions: [(Muscle, Path)], _ label: LocalizedStringKey) -> some View {
        VStack(spacing: 8) {
            BodyMapFigure(regions: regions, accessibilityName: "Muscle strength map") { muscle in
                StrengthMuscleScale.color(for: assessment.muscleScores[muscle])
            }
            Text(label).font(.caption2).foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity)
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

    private func legendItem(_ color: Color, _ label: LocalizedStringKey) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3)
                .fill(color).frame(width: 10, height: 10)
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.cardStroke, lineWidth: 1))
            Text(label).font(.caption2).foregroundStyle(Theme.secondaryText)
        }
    }
}

/// A cool blue-to-violet scale, intentionally unrelated to the green/amber/red recovery language.
/// Missing evidence stays neutral; these colours represent performance relative to the athlete's
/// selected experience standard, not fatigue or injury risk.
@MainActor
private enum StrengthMuscleScale {
    static var dim: Color { Theme.text.opacity(0.07) }
    static let developing = Color(red: 0.30, green: 0.48, blue: 0.94)
    static let atLevel = Color(red: 0.20, green: 0.74, blue: 0.90)
    static let ahead = Color(red: 0.68, green: 0.42, blue: 0.96)

    static func color(for score: StrengthBalance.MuscleScore?) -> Color {
        guard let score else { return dim }
        if score.ratio < 0.85 { return developing }
        if score.ratio <= 1.15 { return atLevel }
        return ahead
    }
}
