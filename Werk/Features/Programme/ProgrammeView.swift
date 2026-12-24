import SwiftUI
import SwiftData

/// The active programme as a living plan: where the athlete is now, what the current block is doing,
/// what changed after recent sessions, and the targets that are waiting next time.
struct ProgrammeView: View {
    let programme: Programme
    @Environment(\.modelContext) private var context
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    @Query private var sessions: [WorkoutSession]
    @Query private var profiles: [TrainingProfile]
    @Environment(\.displayScale) private var displayScale
    @State private var showAllAdjustments = false
    @State private var showAllMuscles = false
    @State private var showEdit = false
    @State private var showSummary = false
    @State private var selectedWeek: Int?
    @State private var expandedDays: Set<Int> = []
    @State private var detailsExpanded = false
    @State private var dashboard: ProgrammeDashboardSnapshot?

    init(programme: Programme) {
        self.programme = programme
        let id = programme.uuid
        _sessions = Query(
            filter: #Predicate<WorkoutSession> { $0.programmeID == id },
            sort: \WorkoutSession.date,
            order: .reverse
        )
    }

    private var displayUnits: Units {
        resolvedDisplayUnits(programme.units, override: displayOverrideRaw)
    }
    private var insight: ProgrammeInsightSnapshot {
        dashboard!.insight
    }
    private var currentPosition: BlockPosition {
        programme.position(week: insight.currentWeek)
    }
    private var inspectedWeek: Int {
        min(max(1, selectedWeek ?? insight.currentWeek), max(1, programme.totalWeeks))
    }
    private var inspectedPosition: BlockPosition {
        programme.position(week: inspectedWeek)
    }
    private var adaptations: [ProgrammeAdaptation] {
        dashboard?.adaptations ?? []
    }

    /// Cheap observation token for changes that can affect the dashboard. The @Query keeps history
    /// updates live, but the expensive set-log relationships are read by ProgrammeDashboardReader
    /// on its own model actor.
    private var dashboardRevision: Int {
        var hasher = Hasher()
        hasher.combine(programme.unitsRaw)
        hasher.combine(programme.totalWeeks)
        hasher.combine(programme.accumulationWeeks)
        hasher.combine(sessions.count)
        for session in sessions {
            hasher.combine(session.persistentModelID)
            hasher.combine(session.date)
            hasher.combine(session.week)
            hasher.combine(session.dayIndex)
            hasher.combine(session.isComplete)
            hasher.combine(session.isSkipped)
            hasher.combine(session.isTravel)
        }
        for day in programme.sortedDays {
            for prescription in day.sortedPrescriptions where !prescription.oneOff {
                hasher.combine(prescription.exerciseID)
                hasher.combine(prescription.currentLoad.bitPattern)
                hasher.combine(prescription.currentRepTarget)
                hasher.combine(prescription.currentRIR.bitPattern)
                hasher.combine(prescription.blockStartLoad.bitPattern)
                hasher.combine(prescription.sets)
            }
        }
        return hasher.finalize()
    }

    var body: some View {
        if programme.isRebuild { RebuildPlanView(programme: programme) }
        else { standardBody }
    }

    private var standardBody: some View {
        WerkScreen(title: "Block", chromeProgramme: programme) {
            if let dashboard {
                overview

                if !dashboard.trends.isEmpty {
                    LiftOverview(trends: dashboard.trends, units: programme.units, displayUnits: displayUnits)
                }

                volumeLedger(dashboard.volume)

                BlockSection(title: "Block map") {
                    ProgrammeBlockTimeline(
                        totalWeeks: programme.totalWeeks,
                        accumulationWeeks: programme.accumulationWeeks, steadyRIR: programme.isEssentials ? 2 : nil,
                        currentWeek: insight.currentWeek,
                        resolvedWeeks: resolvedWeeks,
                        selectedWeek: inspectedWeek,
                        onSelect: { selectedWeek = $0 }
                    )
                    inspectedWeekDetail
                    hairline
                    HStack {
                        Text("Programme week \(insight.currentWeek) of \(programme.totalWeeks)")
                        Spacer()
                        Text(insight.completionFraction, format: .percent.precision(.fractionLength(0)))
                    }
                    .font(.caption).foregroundStyle(Theme.secondaryText)
                }

                if let plan = weekPlan {
                    thisWeek(plan)
                }

                trainingIntent

                if insight.completedWorkoutsInBlock > 0 {
                    blockProgress
                }

                evolvingPlan
                cadence
                planDetails
            } else {
                VStack(spacing: 12) {
                    ProgressView().tint(Theme.accent)
                    Text("Updating your programme…")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 54)
                .werkFullWidth()
            }
        } trailing: {
            Button { showEdit = true } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .accessibilityLabel("Edit programme")
        }
        .sheet(isPresented: $showEdit) { EditProgrammeView(programme: programme) }
        .sheet(isPresented: $showSummary) { ProgrammeSummaryView(programme: programme) }
        .task(id: dashboardRevision) { await refreshDashboard() }
        .onChange(of: dashboard?.insight.currentDayIndex) { _, _ in expandRecommendedDayIfNeeded() }
    }

    // MARK: - Current position

    private var hairline: some View {
        Theme.hairline.frame(height: 1 / displayScale)
    }

    private var overview: some View {
        let position = currentPosition
        let firstWeek = position.week - position.weekInBlock + 1
        let blockWeeks = programme.isEssentials ? programme.totalWeeks
            : min(position.accumulationWeeksInBlock + 1, programme.totalWeeks - firstWeek + 1)
        return VStack(alignment: .leading, spacing: 10) {
            Text(insight.isComplete ? "Programme complete" : "Block \(insight.currentBlock): \(phaseTitle)")
                .font(.title.bold()).tracking(-1.1)
                .accessibilityAddTraits(.isHeader)
            Theme.ink.frame(height: 2)
            HStack(spacing: 16) {
                Text("Week \(position.weekInBlock) of \(blockWeeks)")
                    .font(.subheadline.bold()).fixedSize(horizontal: true, vertical: false)
                GeometryReader { proxy in
                    let fraction = CGFloat(position.weekInBlock) / CGFloat(max(1, blockWeeks))
                    Theme.hairline.overlay(alignment: .leading) {
                        Theme.vermilion.frame(width: proxy.size.width * min(1, fraction))
                    }
                }
                .frame(height: 2 / displayScale)
                .accessibilityHidden(true)
            }
            HStack(alignment: .firstTextBaseline) {
                Text("\(insight.resolvedSlots) of \(insight.totalSlots) sessions resolved")
                Spacer()
                Text(nextMilestone).multilineTextAlignment(.trailing)
            }
            .font(.caption).foregroundStyle(Theme.secondaryText)
            if !adaptations.isEmpty {
                hairline
                adjustments
            }
        }
        .foregroundStyle(Theme.ink).monospacedDigit()
    }

    private var phaseTitle: String {
        if programme.isEssentials { return "Essentials" }
        return currentPosition.isDeload ? "Deload" : "Accumulation"
    }

    private var nextMilestone: String {
        guard !insight.isComplete else { return "100%" }
        if insight.sessionsUntilDeload == 0 { return "Deload in progress" }
        if let count = insight.sessionsUntilDeload {
            return "Deload in \(count) workout\(count == 1 ? "" : "s")"
        }
        return "\(insight.sessionsRemaining) remaining"
    }

    // MARK: - Block map

    private var resolvedWeeks: Set<Int> {
        dashboard?.resolvedWeeks ?? []
    }

    private var inspectedWeekDetail: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Week \(inspectedWeek) · Block \(inspectedPosition.blockNumber)")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                Spacer()
                if inspectedWeek == insight.currentWeek && !insight.isComplete {
                    Text("CURRENT").font(.caption2.bold()).foregroundStyle(Theme.accent)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Theme.accent.opacity(0.14), in: Capsule())
                }
            }
            Text(weekIntent(inspectedPosition))
                .font(.caption).foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 2)
    }

    // MARK: - This week

    private var weekPlan: WorkoutService.WeekPlan? {
        dashboard?.weekPlan
    }

    private func thisWeek(_ plan: WorkoutService.WeekPlan) -> some View {
        BlockSection(title: "This week") {
            ForEach(Array(plan.days.enumerated()), id: \.element.id) { index, day in
                if index > 0 { hairline }
                HStack(spacing: 12) {
                    Image(systemName: weekStatusIcon(day, plan: plan))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(weekStatusColor(day, plan: plan))
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(day.name).font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                        Text(weekStatusText(day, plan: plan))
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer()
                    if day.dayIndex == plan.recommendedDayIndex && !day.resolvedThisWeek {
                        Text("NEXT").font(.caption2.bold()).foregroundStyle(Theme.accent)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Theme.accent.opacity(0.14), in: Capsule())
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func isSkipped(_ day: WorkoutService.DaySchedule) -> Bool {
        dashboard?.skippedDayIndices.contains(day.dayIndex) == true
    }

    private func weekStatusIcon(_ day: WorkoutService.DaySchedule,
                                plan: WorkoutService.WeekPlan) -> String {
        if isSkipped(day) { return "forward.end.circle.fill" }
        if day.resolvedByTravel { return "airplane.circle.fill" }
        if day.resolvedThisWeek { return "checkmark.circle.fill" }
        if day.dayIndex == plan.recommendedDayIndex { return "arrow.right.circle.fill" }
        return "circle"
    }

    private func weekStatusColor(_ day: WorkoutService.DaySchedule,
                                 plan: WorkoutService.WeekPlan) -> AnyShapeStyle {
        if isSkipped(day) { return AnyShapeStyle(Theme.secondaryText) }
        if day.resolvedByTravel { return AnyShapeStyle(Theme.rir) }
        if day.resolvedThisWeek || day.dayIndex == plan.recommendedDayIndex {
            return AnyShapeStyle(Theme.accent)
        }
        return AnyShapeStyle(Theme.secondaryText)
    }

    private func weekStatusText(_ day: WorkoutService.DaySchedule,
                                plan: WorkoutService.WeekPlan) -> String {
        if isSkipped(day) { return "Skipped" }
        if day.resolvedByTravel { return "Covered by a travel session" }
        if day.resolvedThisWeek { return "Completed" }
        if day.dayIndex == plan.recommendedDayIndex { return "Recommended next" }
        if let last = day.lastCompleted {
            return "Last trained \(last.formatted(.relative(presentation: .named)))"
        }
        return "Upcoming"
    }

    // MARK: - Training intent

    private var trainingIntent: some View {
        BlockSection(title: "What the programme is doing now") {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: currentPosition.isDeload ? "leaf.fill" : "waveform.path.ecg")
                    .font(.headline).foregroundStyle(currentPosition.isDeload ? AnyShapeStyle(.orange) : AnyShapeStyle(Theme.accent))
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text(intentTitle).font(.headline).foregroundStyle(Theme.text)
                    Text(intentBody).font(.subheadline).foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                intentMetric("Volume", "\(Int((Periodization.volumeMultiplier(at: currentPosition) * 100).rounded()))%")
                intentMetric("Effort", Format.rir(Periodization.targetRIR(at: currentPosition)))
                intentMetric("Phase", currentPosition.isDeload ? "Recover" : "Build")
            }
        }
    }

    private var intentTitle: String {
        if insight.isComplete { return "The training cycle is complete" }
        if programme.isEssentials { return "Steady work, room to progress" }
        if currentPosition.isDeload { return "Recovery is the priority" }
        if currentPosition.accumulationWeek == 1 { return "A new build is taking shape" }
        if currentPosition.accumulationWeek == currentPosition.accumulationWeeksInBlock {
            return "This is the block's hardest week"
        }
        return "Workload is building"
    }

    private var intentBody: String {
        if insight.isComplete {
            return "Your full cycle is now available in Log. The plan remains here as a record of the targets you finished on."
        }
        if programme.isEssentials { return "Foundational lifts plus accessory variety. Keep two good reps in reserve; add reps or load when the sets earn it. Continue with the next workout if you miss a day." }
        if currentPosition.isDeload {
            return "Working sets fall to roughly half, load backs off by about 10%, and the target rises to RIR 4.5 so fatigue can dissipate."
        }
        let week = currentPosition.accumulationWeek ?? 1
        if week == 1 {
            return "Loads restart from a productive baseline with full exercise selection. Each successful exposure now builds the next target."
        }
        if week == currentPosition.accumulationWeeksInBlock {
            return "Volume is at its highest planned level and effort is closest to failure. The next phase is a deliberate deload."
        }
        return "Volume and effort are rising together. Successful lifts add reps or load; missed targets repeat or back off automatically."
    }

    private func intentMetric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(Theme.secondaryText)
            Text(value).font(.caption.weight(.semibold)).foregroundStyle(Theme.text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { hairline }
    }

    // MARK: - Block progress and adaptations

    private var blockProgress: some View {
        BlockSection(title: "Since block \(insight.currentBlock) began") {
            InfoRow(label: "Lifts advanced", value: "\(insight.liftsAdvancedInBlock)")
            hairline
            InfoRow(label: "PR sets", value: "\(insight.personalRecordSetsInBlock)")
            hairline
            InfoRow(label: "Workouts", value: "\(insight.completedWorkoutsInBlock)")
            hairline
            InfoRow(label: "Held steady", value: "\(insight.liftsHeldInBlock)")
        }
    }

    private var adjustments: some View {
        VStack(alignment: .leading, spacing: 10) {
            AtelierSectionHeader(title: "Automatic load adjustment")
            ForEach(adaptations.prefix(showAllAdjustments ? adaptations.count : 1)) { adaptation in
                if adaptation.id != adaptations.first?.id { hairline }
                HStack(spacing: 11) {
                    Image(systemName: adaptationIcon(adaptation))
                        .font(.body.bold()).foregroundStyle(Theme.inkForeground)
                        .frame(width: 34, height: 34)
                        .background(Theme.ink, in: RoundedRectangle(cornerRadius: 3))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(adaptation.exerciseName).font(.subheadline.weight(.semibold))
                            if adaptation.isPersonalRecord { RecordTag() }
                        }
                        Text(adaptationText(adaptation))
                            .font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 0)
                    Text(adaptation.date, format: .dateTime.day().month(.abbreviated))
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            if adaptations.count > 1 {
                expandButton("All adjustments (\(adaptations.count))", expanded: $showAllAdjustments)
            }
        }
    }

    private func expandButton(_ title: LocalizedStringKey, expanded: Binding<Bool>) -> some View {
        Button {
            expanded.wrappedValue.toggle()
        } label: {
            HStack {
                Text(expanded.wrappedValue ? "Show less" : title)
                Spacer()
                Image(systemName: expanded.wrappedValue ? "chevron.up" : "chevron.down")
            }
            .font(.footnote.weight(.semibold)).frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func adaptationText(_ adaptation: ProgrammeAdaptation) -> String {
        let target = adaptationTarget(adaptation)
        switch adaptation.kind {
        case .load: return "Moves to \(target) next time"
        case .reps:
            return adaptation.metric == .duration
                ? "Target rises to \(Format.hold(adaptation.nextRepTarget))"
                : "Target rises to \(adaptation.nextRepTarget) reps"
        case .deload: return "Backs off to \(target) for the deload"
        case .newBlock(let block): return "Restarts at \(target) for Block \(block)"
        case .backoff: return "Backs off to \(target) for another exposure"
        case .hold: return "Holds at \(target) for another exposure"
        }
    }

    private func adaptationTarget(_ adaptation: ProgrammeAdaptation) -> String {
        let load = Format.load(adaptation.nextLoad, units: programme.units, display: displayUnits,
                               increment: adaptation.loadIncrement, mode: adaptation.loadMode)
        let reps = adaptation.metric == .duration
            ? Format.hold(adaptation.nextRepTarget)
            : "\(adaptation.nextRepTarget)"
        return "\(load) × \(reps)"
    }

    private func adaptationIcon(_ adaptation: ProgrammeAdaptation) -> String {
        switch adaptation.kind {
        case .load, .reps: return "arrow.up.right"
        case .deload: return "leaf.fill"
        case .newBlock: return "arrow.triangle.2.circlepath"
        case .backoff: return "arrow.down.right"
        case .hold: return "equal"
        }
    }

    // MARK: - Rolling volume and recovery

    private func volumeLedger(_ volume: WeeklyMuscleVolume) -> some View {
        let muscles = Muscle.allCases
            .filter { volume.direct[$0] != nil || volume.credits[$0] != nil }
            .sorted { volume.direct[$0, default: 0] > volume.direct[$1, default: 0] }
        let experience = profiles.first?.experience ?? .intermediate
        return BlockSection(title: "Volume & recovery", detail: "Last 7 days") {
            if muscles.isEmpty {
                Text("Complete a working set to see your weekly volume and recovery.")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
            } else {
                VStack(spacing: 0) {
                    ForEach(muscles.prefix(showAllMuscles ? muscles.count : 4)) { muscle in
                        hairline
                        volumeRow(muscle, volume: volume, experience: experience)
                    }
                }
                if muscles.count > 4 {
                    expandButton("All muscles (\(muscles.count))", expanded: $showAllMuscles)
                }
                Text("Sets count direct work. Fatigue bars include supporting work and fall as you recover.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
    }

    private func volumeRow(_ muscle: Muscle, volume: WeeklyMuscleVolume, experience: Experience) -> some View {
        let count = volume.direct[muscle, default: 0]
        let credit = volume.credits[muscle, default: 0]
        let bands = MuscleFatigue.bands(for: muscle, experience: experience)
        let status: LocalizedStringKey
        if credit >= bands.mrv { status = "Fatigued" }
        else if credit >= bands.mav { status = "High" }
        else if credit > 0 && credit >= bands.mev { status = "On target" }
        else { status = "Low" }
        return HStack(spacing: 8) {
            Text(muscle.display).fontWeight(.medium)
                .frame(width: 87, alignment: .leading)
            GeometryReader { proxy in
                Theme.hairline.overlay(alignment: .leading) {
                    Rectangle().fill(credit >= bands.mav ? Theme.secondaryText : Theme.ink)
                        .frame(width: proxy.size.width * min(1, credit / bands.mrv))
                }
            }
            .frame(height: 5).accessibilityHidden(true)
            Text(count == 1 ? "1 set" : "\(count) sets")
                .frame(minWidth: 47, alignment: .trailing)
            Text(status).font(.caption.weight(.medium))
                .foregroundStyle(credit >= bands.mrv ? Theme.vermilion : Theme.secondaryText)
                .frame(minWidth: 60, alignment: .trailing)
        }
        .font(.footnote).frame(minHeight: 34)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Evolving plan

    private var evolvingPlan: some View {
        BlockSection(title: "Your evolving plan") {
            ForEach(programme.sortedDays) { day in
                let isOpen = expandedDays.contains(day.dayIndex)
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if isOpen { expandedDays.remove(day.dayIndex) }
                            else { expandedDays.insert(day.dayIndex) }
                        }
                    } label: {
                        HStack(spacing: 11) {
                            Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                                .font(.caption2).foregroundStyle(Theme.secondaryText)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(day.name).font(.headline).foregroundStyle(Theme.text)
                                Text("\(day.sortedPrescriptions.filter { !$0.oneOff }.count) exercises")
                                    .font(.caption).foregroundStyle(Theme.secondaryText)
                            }
                            Spacer()
                            if day.dayIndex == insight.currentDayIndex && !insight.isComplete {
                                Text("NEXT").font(.caption2.bold()).foregroundStyle(Theme.accent)
                                    .padding(.horizontal, 7).padding(.vertical, 3)
                                    .background(Theme.accent.opacity(0.14), in: Capsule())
                            }
                        }
                        .padding(.vertical, 10).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if isOpen {
                        hairline
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(day.sortedPrescriptions.filter { !$0.oneOff }.enumerated()), id: \.element.id) { index, prescription in
                                if index > 0 { hairline.padding(.vertical, 10) }
                                prescriptionRow(prescription)
                            }
                        }
                        .padding(.vertical, 12)
                    }
                    hairline
                }
            }
        }
    }

    private func prescriptionRow(_ prescription: ExercisePrescription) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(prescription.exerciseName).font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                Spacer()
                Text(Format.load(prescription.currentLoad, units: programme.units, display: displayUnits,
                                 increment: prescription.loadIncrement, mode: prescription.loadMode))
                    .font(.subheadline.monospaced()).foregroundStyle(Theme.accent)
            }
            HStack(spacing: 6) {
                Text(prescriptionTarget(prescription))
                Text("·")
                Text(Format.rir(prescription.currentRIR))
                if prescription.specialSet != .none { Text("·"); Text(prescription.specialSet.display) }
            }
            .font(.caption).foregroundStyle(Theme.secondaryText)
            Text(blockChangeText(prescription))
                .font(.caption2.weight(.medium))
                .foregroundStyle(blockChangeColor(prescription))
        }
    }

    private func prescriptionTarget(_ prescription: ExercisePrescription) -> String {
        let target = prescription.metric == .duration
            ? Format.hold(prescription.currentRepTarget)
            : "\(prescription.currentRepTarget)"
        return "\(prescription.sets) × \(target)"
    }

    private func blockLoadDelta(_ prescription: ExercisePrescription) -> Double {
        switch prescription.loadMode {
        case .assisted: return prescription.blockStartLoad - prescription.currentLoad
        case .total, .added: return prescription.currentLoad - prescription.blockStartLoad
        case .bodyweight: return 0
        }
    }

    private func blockChangeText(_ prescription: ExercisePrescription) -> String {
        if prescription.loadEstimated { return "Building a demonstrated baseline" }
        let delta = blockLoadDelta(prescription)
        if abs(delta) >= 0.01 {
            let amount = Format.load(abs(delta), units: programme.units, display: displayUnits,
                                     increment: prescription.loadIncrement, mode: .total)
            if prescription.loadMode == .assisted {
                return delta > 0 ? "\(amount) less assistance this block" : "\(amount) more assistance this block"
            }
            return "\(delta > 0 ? "+" : "−")\(amount) this block"
        }
        let repDelta = prescription.currentRepTarget - prescription.repMin
        if repDelta > 0 {
            return prescription.metric == .duration
                ? "+\(repDelta)s target this block"
                : "+\(repDelta) rep\(repDelta == 1 ? "" : "s") target this block"
        }
        if currentPosition.isDeload { return "Recovery target for this deload" }
        return "Steady at the block baseline"
    }

    private func blockChangeColor(_ prescription: ExercisePrescription) -> Color {
        if prescription.loadEstimated { return Theme.secondaryText }
        if blockLoadDelta(prescription) > 0 || prescription.currentRepTarget > prescription.repMin {
            return Theme.accent
        }
        if blockLoadDelta(prescription) < 0 { return .orange }
        if currentPosition.isDeload { return .orange }
        return Theme.secondaryText
    }

    // MARK: - Cadence and details

    private var cadence: some View {
        BlockSection(title: "Cadence") {
            InfoRow(label: "Last four weeks", value: String(format: "%.1f workouts/week", insight.cadencePerWeek))
            hairline
            InfoRow(label: "Planned", value: "\(programme.sortedDays.count) workouts/week")
            if insight.isComplete {
                hairline
                InfoRow(label: "Status", value: "Complete")
            } else if let finish = insight.projectedFinish {
                hairline
                InfoRow(label: "Estimated finish", value: finish.formatted(date: .abbreviated, time: .omitted))
            }
            Text("The finish estimate follows your recent training cadence; Werk still advances by workout order, not calendar deadlines.")
                .font(.caption).foregroundStyle(Theme.secondaryText)
        }
    }

    private var planDetails: some View {
        VStack(alignment: .leading, spacing: 10) {
            DisclosureGroup(isExpanded: $detailsExpanded) {
                VStack(alignment: .leading, spacing: 12) {
                    hairline
                    InfoRow(label: "Goal", value: programme.isEssentials ? "Essentials" : programme.goal.display)
                    InfoRow(label: "Split", value: programme.splitType.display)
                    InfoRow(label: "Length", value: "\(programme.totalWeeks) weeks")
                    InfoRow(label: "Structure", value: programme.isEssentials ? "8 weeks · steady effort" : "\(programme.accumulationWeeks) build + 1 deload")
                    InfoRow(label: "Started", value: programme.startDate.formatted(date: .abbreviated, time: .omitted))
                }
                .padding(.top, 10)
            } label: {
                Text("Plan details").font(.headline).foregroundStyle(Theme.text)
            }
            .tint(Theme.secondaryText)
            .padding(.vertical, 10)
            hairline

            Button { showSummary = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.subheadline.weight(.bold)).foregroundStyle(Theme.ink)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("How this was designed").font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                        Text("The logic behind your exercise selection and structure")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.secondaryText)
                }
                .padding(.vertical, 10).frame(maxWidth: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .monospacedDigit()
        .overlay(alignment: .top) { Theme.ink.frame(height: 2) }
    }

    private func expandRecommendedDayIfNeeded() {
        guard expandedDays.isEmpty, let insight = dashboard?.insight, !insight.isComplete else { return }
        expandedDays.insert(insight.currentDayIndex)
    }

    private func refreshDashboard() async {
        let reader = ProgrammeDashboardReader(modelContainer: context.container)
        let value = await reader.read(programmeID: programme.uuid)
        guard !Task.isCancelled, let value else { return }
        dashboard = value
        expandRecommendedDayIfNeeded()
    }

    private func weekIntent(_ position: BlockPosition) -> String {
        if position.isDeload {
            return "Recovery week · roughly half the working sets · about 10% less load · target RIR 4.5"
        }
        let volume = Int((Periodization.volumeMultiplier(at: position) * 100).rounded())
        return "Build week \(position.accumulationWeek ?? 1) of \(position.accumulationWeeksInBlock) · \(volume)% planned volume · target \(Format.rir(Periodization.targetRIR(at: position)))"
    }
}

private struct BlockSection<Content: View>: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Theme.ink.frame(height: 2)
            HStack {
                AtelierSectionHeader(title: title)
                if let detail {
                    Spacer()
                    Text(detail).font(.caption.monospaced()).foregroundStyle(Theme.secondaryText)
                }
            }
            content
        }
        .monospacedDigit()
    }
}

/// Tappable week-by-week plan map. Completed weeks retain their colour, the current week is ringed,
/// and future weeks stay quiet until the athlete reaches them.
private struct ProgrammeBlockTimeline: View {
    let totalWeeks: Int
    let accumulationWeeks: Int
    var steadyRIR: Double? = nil
    let currentWeek: Int
    let resolvedWeeks: Set<Int>
    let selectedWeek: Int
    let onSelect: (Int) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .bottom, spacing: 7) {
                ForEach(1...max(1, totalWeeks), id: \.self) { week in
                    let position = Periodization.position(week: week, accumulationWeeks: accumulationWeeks, steadyRIR: steadyRIR)
                    Button { onSelect(week) } label: {
                        VStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(fillStyle(week, position: position))
                                .frame(width: 20, height: barHeight(position))
                                .overlay {
                                    if week == currentWeek {
                                        RoundedRectangle(cornerRadius: 2)
                                            .strokeBorder(Theme.text.opacity(0.9), lineWidth: 1.5)
                                    }
                                }
                                .padding(3)
                                .background(
                                    RoundedRectangle(cornerRadius: 4)
                                        .strokeBorder(week == selectedWeek ? Theme.accent : .clear, lineWidth: 1)
                                )
                            Text("\(week)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(week == selectedWeek ? Theme.text : Theme.secondaryText)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(week == selectedWeek ? .isSelected : [])
                    .accessibilityLabel("Week \(week), \(position.isDeload ? "deload" : "build")")
                }
            }
            .padding(.horizontal, 1)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
    }

    private func barHeight(_ position: BlockPosition) -> CGFloat {
        position.steadyRIR != nil ? 42 : position.isDeload ? 20 : 22 + CGFloat(position.accumulationWeek ?? 1) * 5
    }

    private func fillStyle(_ week: Int, position: BlockPosition) -> AnyShapeStyle {
        if week == currentWeek { return AnyShapeStyle(Theme.vermilion) }
        if week < currentWeek || resolvedWeeks.contains(week) {
            return AnyShapeStyle(position.isDeload ? Theme.secondaryText : Theme.ink)
        }
        return AnyShapeStyle(Theme.hairline)
    }
}
