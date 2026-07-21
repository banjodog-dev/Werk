import SwiftUI
import SwiftData
import Charts

/// Logged history + estimated-1RM trend per exercise (the real strength curve under the wave).
struct HistoryView: View {
    let programme: Programme
    @Environment(\.modelContext) private var context
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    @Query private var sessions: [WorkoutSession]
    @Query private var profiles: [TrainingProfile]

    private var displayUnits: Units { resolvedDisplayUnits(programme.units, override: displayOverrideRaw) }
    @State private var sessionToDelete: WorkoutSession?
    @State private var sessionToEdit: WorkoutSession?
    @State private var openSwipe: PersistentIdentifier?   // the one workout row whose delete is swiped open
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
        .sheet(item: $sessionToEdit) { session in
            EditSessionView(session: session, programme: programme)
        }
    }

    // MARK: - Lifts tab

    @ViewBuilder private var liftsTab: some View {
        MuscleHeatCard(sessions: sessions, programme: programme,
                       experience: profiles.first?.experience ?? .intermediate)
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
        VStack(alignment: .leading, spacing: 10) {
            Text("Workout log").textCase(.uppercase).font(.caption).tracking(1.5)
                .foregroundStyle(Theme.secondaryText)
            VStack(spacing: 10) {
                ForEach(sessions.reversed(), id: \.persistentModelID) { session in
                    // Swipe-to-delete only while collapsed — an expanded row is tall and its drag
                    // gesture would otherwise fight the ScrollView's vertical pan (janky scrolling).
                    SwipeToDeleteCard(id: session.persistentModelID, openSwipe: $openSwipe,
                                      swipeEnabled: !expanded.contains(session.persistentModelID),
                                      onDelete: { sessionToDelete = session }) {
                        sessionRow(session)
                    }
                }
            }
        }
    }

    private func sessionRow(_ session: WorkoutSession) -> some View {
        let id = session.persistentModelID
        let isOpen = expanded.contains(id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                // While the delete action is swiped open, a tap closes it rather than toggling the row.
                if openSwipe == id {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { openSwipe = nil }
                } else if isOpen {
                    expanded.remove(id)
                } else {
                    expanded.insert(id)
                }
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
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isOpen {
                sessionDetail(session)
                Button { sessionToEdit = session } label: {
                    Label("Edit workout", systemImage: "square.and.pencil")
                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .padding(.leading, 20).padding(.bottom, 6)
            }
        }
        .padding(16)
    }

    /// Per-exercise set log for an expanded session.
    @ViewBuilder private func sessionDetail(_ session: WorkoutSession) -> some View {
        let working = session.sortedLogs.filter { !$0.isWarmup }
        let byOrder = Dictionary(grouping: working, by: \.order)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(byOrder.keys.sorted(), id: \.self) { order in
                let logs = (byOrder[order] ?? []).sorted { $0.setIndex < $1.setIndex }
                let note = session.exerciseNote(forOrder: order)
                VStack(alignment: .leading, spacing: 2) {
                    Text(logs.first?.exerciseName ?? "")
                        .font(.caption.weight(.medium)).foregroundStyle(.white)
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

            // The saved post-session AI coach review (empty for pre-feature / note-less sessions).
            if !session.coachReview.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Coach review", systemImage: "sparkles")
                        .font(.caption.weight(.semibold)).foregroundStyle(Theme.accentGradient)
                    MarkdownText(markdown: session.coachReview)
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
                .padding(.top, 4)
            }
        }
        .padding(.leading, 20).padding(.top, 4).padding(.bottom, 8)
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
        return "\(mark)\(w)×\(log.actualReps)"
    }
}

// MARK: - Swipe-to-delete card

/// A card that reveals a trailing "Delete" action when swiped left — the history list isn't a `List`,
/// so it can't use `.swipeActions`; this recreates the gesture over the app's own card chrome. The
/// content rides an opaque `cardSolid` fill so it cleanly covers the red action until swiped. Only one
/// card is open at a time, coordinated through the shared `openSwipe` binding.
private struct SwipeToDeleteCard<Content: View>: View {
    let id: PersistentIdentifier
    @Binding var openSwipe: PersistentIdentifier?
    /// Whether the swipe gesture is live. Disabled while the row is expanded so its drag never
    /// competes with the ScrollView's vertical pan; taps (expand toggle, Edit) still work.
    var swipeEnabled: Bool = true
    let onDelete: () -> Void
    @ViewBuilder var content: Content

    private let actionWidth: CGFloat = 88
    @State private var offset: CGFloat = 0
    @GestureState private var drag: CGFloat = 0

    private var isOpen: Bool { openSwipe == id }

    var body: some View {
        // Clamp to the open stop, with a little rubber-band past it.
        let live = min(0, max(-actionWidth - 24, offset + drag))
        ZStack(alignment: .trailing) {
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { close() }
                onDelete()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "trash").font(.body.weight(.semibold))
                    Text("Delete").font(.caption2.weight(.medium))
                }
                .foregroundStyle(.white)
                .frame(width: actionWidth)
                .frame(maxHeight: .infinity)
            }
            .buttonStyle(.plain)
            .opacity(live < -1 ? 1 : 0)   // no stray red peeking while closed
            // CRITICAL: opacity 0 does NOT disable hit-testing, so without this the Delete button is
            // live *underneath the row during a swipe* — a swipe (or its release) could fire the
            // delete before the red button was ever deliberately tapped. Only accept taps once the row
            // is committed-open, so a swipe can only REVEAL the button; deleting always takes a second,
            // deliberate tap on it.
            .allowsHitTesting(isOpen)

            content
                .background(Theme.cardSolid)
                .offset(x: live)
                // `.subviews` disables THIS card's swipe while keeping its buttons (and the parent
                // ScrollView's scroll) working, so an expanded row scrolls normally.
                .gesture(swipe, including: swipeEnabled ? .all : .subviews)
        }
        .background(Color.red)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.cardStroke, lineWidth: 1))
        .onChange(of: openSwipe) { _, new in
            if new != id, offset != 0 { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { offset = 0 } }
        }
        .onChange(of: swipeEnabled) { _, enabled in
            // Expanding a swiped-open row snaps it shut so it can't sit half-open with the swipe off.
            if !enabled, offset != 0 { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { close() } }
        }
    }

    private func open() { offset = -actionWidth; openSwipe = id }
    private func close() { offset = 0; if isOpen { openSwipe = nil } }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 14)
            .updating($drag) { value, state, _ in
                // Horizontal intent only, so vertical scrolls pass straight through to the ScrollView.
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                state = value.translation.width
            }
            .onEnded { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                let projected = offset + value.translation.width + value.predictedEndTranslation.width * 0.2
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    if projected < -actionWidth / 2 { open() } else { close() }
                }
            }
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
private struct WeeklyMuscleHeat {
    /// True when at least one working set landed inside the window (drives the empty state).
    let hasData: Bool
    private let fill: [Muscle: Color]

    /// Barely-there neutral for untrained muscles and structural pieces (head, hands, …).
    static let dim = Color.white.opacity(0.07)
    // Legend anchors — mid-band representatives of the four ramps below.
    static let low = Color.white.opacity(0.16)
    static let onTarget = Theme.accent
    static let high = Color(red: 0.99, green: 0.63, blue: 0.19)
    static let over = Color(red: 0.96, green: 0.28, blue: 0.26)

    func color(for muscle: Muscle?) -> Color {
        guard let muscle else { return Self.dim }
        return fill[muscle] ?? Self.dim
    }

    init(sessions: [WorkoutSession], programme: Programme, experience: Experience, now: Date = Date()) {
        let windowStart = Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now

        // Custom ("custom:"-prefixed) exercises aren't in the catalog; fall back to the muscle the
        // programme's prescription declares for that ID. Still-unresolvable sets are skipped.
        var prescribedMuscle: [String: Muscle] = [:]
        for day in programme.sortedDays {
            for p in day.sortedPrescriptions { prescribedMuscle[p.exerciseID] = p.primaryMuscle }
        }

        var sets: [Muscle: Double] = [:]
        for session in sessions where session.isComplete && session.date >= windowStart {
            let ageHours = max(0, now.timeIntervalSince(session.startedAt ?? session.date) / 3600)
            func credit(_ muscle: Muscle, _ amount: Double) {
                sets[muscle, default: 0] += amount * exp2(-ageHours / Self.recoveryHalfLifeHours(muscle.group))
            }
            for log in session.setLogs ?? [] where log.completed && !log.isWarmup {
                if let def = ExerciseCatalog.shared.exercise(id: log.exerciseID) {
                    credit(def.primaryMuscle, 1)
                    for m in def.secondaryMuscles { credit(m, 0.5) }
                } else if let m = prescribedMuscle[log.exerciseID] {
                    credit(m, 1)
                }
            }
        }

        hasData = !sets.isEmpty
        var fills: [Muscle: Color] = [:]
        for m in Muscle.allCases {
            fills[m] = Self.heatColor(sets: sets[m] ?? 0, muscle: m, experience: experience)
        }
        fill = fills
    }

    /// Fill colour for a muscle at a decay-weighted set count. The group landmark is apportioned to
    /// the muscle by `share` so every muscle gets its own MEV/MAV/MRV band, then:
    /// 0 → dim neutral · below MEV → slowly brightening neutral · MEV→MAV → accent-green ramp ·
    /// MAV→MRV → amber ramp · at/above MRV → red. The band jumps are intentional — crossing a
    /// landmark should be readable at a glance, not smoothed away.
    private static func heatColor(sets: Double, muscle: Muscle, experience: Experience) -> Color {
        let lm = VolumeLandmarks.weekly(for: muscle.group, experience: experience)
        let s = share(muscle) * steadyStateScale(muscle.group)
        let mev = Double(lm.mev) * s
        let mav = Double(lm.mav) * s
        let mrv = Double(lm.mrv) * s
        guard sets > 0 else { return dim }
        if sets < mev {   // never entered with mev == 0 (core), so the division is safe
            return Color.white.opacity(0.07 + 0.11 * (sets / mev))
        }
        if sets < mav {
            let f = (sets - mev) / max(mav - mev, 0.5)
            return lerp((0.14, 0.40, 0.28), (0.44, 0.86, 0.51), f)   // deep emerald → Theme.accent
        }
        if sets < mrv {
            let f = (sets - mav) / max(mrv - mav, 0.5)
            return lerp((0.98, 0.73, 0.22), (0.99, 0.52, 0.16), f)   // amber → orange
        }
        return over
    }

    /// How fast a group's trained volume "cools" on the map, as the half-life (hours) of the decay
    /// weight. Roughly half the classic 48–72 h SRA recovery window — big groups carry fatigue
    /// longer than arms/core. Display tuning, not physiology gospel: retune here if the map feels
    /// too hot or too forgetful.
    private static func recoveryHalfLifeHours(_ group: MuscleGroup) -> Double {
        switch group {
        case .legs: return 26
        case .back: return 24
        case .chest: return 22
        case .shoulders: return 18
        case .arms: return 16
        case .core: return 14
        }
    }

    /// What fraction of a weekly set count survives the decay at steady state, i.e. the expected
    /// decayed sum when that volume is spread evenly over the trailing week: (τ/T)(1 − e^(−T/τ))
    /// with τ = halfLife/ln2 and T = one week. Scaling the MEV/MAV/MRV bands by this keeps their
    /// meaning — an athlete training a muscle at MAV all week still reads "on target".
    private static func steadyStateScale(_ group: MuscleGroup) -> Double {
        let tau = recoveryHalfLifeHours(group) / log(2.0)
        let week = 7.0 * 24.0
        return (tau / week) * (1 - exp(-week / tau))
    }

    /// A muscle's typical share of its group's weekly direct volume in a balanced split — used to
    /// scale the per-GROUP landmarks down to per-muscle bands (lats carry most back work, forearms
    /// are mostly indirect, …). Shares within a group sum to 1. Rough but honest: judged against
    /// the whole group landmark instead, every muscle would read permanently undertrained.
    private static func share(_ muscle: Muscle) -> Double {
        switch muscle {
        case .chest: return 1.0
        case .lats: return 0.45
        case .back: return 0.35
        case .traps: return 0.20
        case .sideDelts: return 0.40
        case .frontDelts: return 0.30
        case .rearDelts: return 0.30
        case .biceps: return 0.40
        case .triceps: return 0.45
        case .forearms: return 0.15
        case .quads: return 0.30
        case .hamstrings: return 0.25
        case .glutes: return 0.25
        case .calves: return 0.12
        case .adductors: return 0.08
        case .abs: return 0.65
        case .lowerBack: return 0.35
        }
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
/// every muscle path in its heat colour. One draw pass per figure, no per-region view overhead.
private struct BodyHeatFigure: View {
    let regions: [(Muscle, Path)]
    let heat: WeeklyMuscleHeat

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
            ctx.stroke(BodyMap.silhouetteStroke, with: .color(.white.opacity(0.30)), lineWidth: 1.2 / s)
            for (muscle, path) in regions {
                ctx.fill(path, with: .color(heat.color(for: muscle)))
            }
        }
        .aspectRatio(BodyMap.unitWidth / BodyMap.unitHeight, contentMode: .fit)
        .accessibilityLabel(Text("Muscle heat map"))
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
            BodyHeatFigure(regions: regions, heat: heat)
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
