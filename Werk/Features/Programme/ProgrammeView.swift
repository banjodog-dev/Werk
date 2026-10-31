import SwiftUI
import SwiftData

/// The active programme as a living plan: where the athlete is now, what the current block is doing,
/// what changed after recent sessions, and the targets that are waiting next time.
struct ProgrammeView: View {
    let programme: Programme
    @Environment(\.modelContext) private var context
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    @Query private var sessions: [WorkoutSession]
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
        WerkScreen(title: "Programme") {
            if dashboard == nil {
                VStack(spacing: 12) {
                    ProgressView().tint(Theme.accent)
                    Text("Updating your programme…")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 54)
                .werkFullWidth()
            } else {
                positionCard.werkFullWidth()

                CardSection(title: "Block map") {
                    ProgrammeBlockTimeline(
                        totalWeeks: programme.totalWeeks,
                        accumulationWeeks: programme.accumulationWeeks, steadyRIR: programme.isEssentials ? 2 : nil,
                        currentWeek: insight.currentWeek,
                        resolvedWeeks: resolvedWeeks,
                        selectedWeek: inspectedWeek,
                        onSelect: { selectedWeek = $0 }
                    )
                    inspectedWeekDetail
                }
                .werkFullWidth()

                if let plan = weekPlan {
                    thisWeekCard(plan)
                }

                trainingIntentCard

                if insight.completedWorkoutsInBlock > 0 {
                    blockProgressCard
                }

                if !adaptations.isEmpty {
                    recentAdaptationsCard
                }

                evolvingPlan
                cadenceCard
                planDetails
            }
        } trailing: {
            Button { showEdit = true } label: {
                Image(systemName: "slider.horizontal.3")
            }
        }
        .sheet(isPresented: $showEdit) { EditProgrammeView(programme: programme) }
        .sheet(isPresented: $showSummary) { ProgrammeSummaryView(programme: programme) }
        .task(id: dashboardRevision) { await refreshDashboard() }
        .onChange(of: dashboard?.insight.currentDayIndex) { _, _ in expandRecommendedDayIfNeeded() }
    }

    // MARK: - Current position

    private var positionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: insight.isComplete ? "checkmark.seal.fill" : "calendar.badge.clock")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Theme.background)
                    .frame(width: 40, height: 40)
                    .background(Theme.accentFill, in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 3) {
                    Text(insight.isComplete ? "Programme complete" : "Week \(insight.currentWeek) of \(programme.totalWeeks)")
                        .font(.display(27, .semibold)).foregroundStyle(Theme.text)
                    Text(insight.isComplete ? "Every programmed session is resolved"
                         : "Block \(insight.currentBlock) · \(phaseName(currentPosition))")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 0)
            }

            ProgressView(value: insight.completionFraction)
                .tint(Theme.accent)

            HStack(alignment: .firstTextBaseline) {
                Text("\(insight.resolvedSlots) of \(insight.totalSlots) sessions resolved")
                Spacer()
                Text(nextMilestone)
            }
            .font(.caption).foregroundStyle(Theme.secondaryText)
        }
        .padding(18)
        .werkCard()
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

    private func thisWeekCard(_ plan: WorkoutService.WeekPlan) -> some View {
        CardSection(title: "This week") {
            ForEach(Array(plan.days.enumerated()), id: \.element.id) { index, day in
                if index > 0 { Rectangle().fill(Theme.cardStroke).frame(height: 1) }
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

    private var trainingIntentCard: some View {
        CardSection(title: "What the programme is doing now") {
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
                intentPill("Volume", "\(Int((Periodization.volumeMultiplier(at: currentPosition) * 100).rounded()))%")
                intentPill("Effort", Format.rir(Periodization.targetRIR(at: currentPosition)))
                intentPill("Phase", currentPosition.isDeload ? "Recover" : "Build")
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
            return "Your full cycle is now available in Progress. The plan remains here as a record of the targets you finished on."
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

    private func intentPill(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(Theme.secondaryText)
            Text(value).font(.caption.weight(.semibold)).foregroundStyle(Theme.text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Theme.text.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Block progress and adaptations

    private var blockProgressCard: some View {
        CardSection(title: "Since block \(insight.currentBlock) began") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                programmeMetric("\(insight.liftsAdvancedInBlock)", "Lifts advanced", "arrow.up.right")
                programmeMetric("\(insight.personalRecordSetsInBlock)", "PB sets", "bolt.fill")
                programmeMetric("\(insight.completedWorkoutsInBlock)", "Workouts", "checkmark")
                programmeMetric("\(insight.liftsHeldInBlock)", "Held steady", "equal")
            }
        }
    }

    private func programmeMetric(_ value: String, _ label: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(value).font(.title2.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.text)
                Spacer()
                Image(systemName: icon).font(.caption.weight(.bold)).foregroundStyle(Theme.accent)
            }
            Text(label).font(.caption).foregroundStyle(Theme.secondaryText)
        }
        .padding(12)
        .background(Theme.text.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }

    private var recentAdaptationsCard: some View {
        CardSection(title: "What changed for next time") {
            ForEach(Array(adaptations.enumerated()), id: \.element.id) { index, adaptation in
                if index > 0 { Rectangle().fill(Theme.cardStroke).frame(height: 1) }
                HStack(alignment: .top, spacing: 11) {
                    Image(systemName: adaptationIcon(adaptation))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(adaptationColor(adaptation))
                        .frame(width: 27, height: 27)
                        .background(adaptationColor(adaptation).opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(adaptation.exerciseName)
                                .font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                            if adaptation.isPersonalRecord {
                                Text("PB").font(.system(size: 9, weight: .bold)).foregroundStyle(.blue)
                            }
                        }
                        Text(adaptationText(adaptation))
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 0)
                    Text(adaptation.date, format: .dateTime.day().month(.abbreviated))
                        .font(.caption2).foregroundStyle(Theme.secondaryText)
                }
                .padding(.vertical, 2)
            }
        }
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

    private func adaptationColor(_ adaptation: ProgrammeAdaptation) -> Color {
        switch adaptation.kind {
        case .deload, .backoff: return .orange
        case .hold: return Theme.secondaryText
        default: return Theme.accent
        }
    }

    // MARK: - Evolving plan

    private var evolvingPlan: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your evolving plan").textCase(.uppercase).font(.caption).tracking(1.5)
                .foregroundStyle(Theme.secondaryText)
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
                        .padding(16).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if isOpen {
                        Rectangle().fill(Theme.cardStroke).frame(height: 1)
                            .padding(.horizontal, 16)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(day.sortedPrescriptions.filter { !$0.oneOff }.enumerated()), id: \.element.id) { index, prescription in
                                if index > 0 { Rectangle().fill(Theme.cardStroke).frame(height: 1).padding(.vertical, 10) }
                                prescriptionRow(prescription)
                            }
                        }
                        .padding(16)
                    }
                }
                .werkCard()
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

    private var cadenceCard: some View {
        CardSection(title: "Cadence") {
            InfoRow(label: "Last four weeks", value: String(format: "%.1f workouts/week", insight.cadencePerWeek))
            InfoRow(label: "Planned", value: "\(programme.sortedDays.count) workouts/week")
            if insight.isComplete {
                InfoRow(label: "Status", value: "Complete")
            } else if let finish = insight.projectedFinish {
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
                    Rectangle().fill(Theme.cardStroke).frame(height: 1)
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
            .padding(16)
            .werkCard()

            Button { showSummary = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.subheadline.weight(.bold)).foregroundStyle(Theme.background)
                        .frame(width: 30, height: 30)
                        .background(Theme.accentFill, in: RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("How this was designed").font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                        Text("The logic behind your exercise selection and structure")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.secondaryText)
                }
                .padding(16).frame(maxWidth: .infinity).werkCard()
            }
            .buttonStyle(.plain)
        }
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

    private func phaseName(_ position: BlockPosition) -> String {
        position.isDeload
            ? "Deload"
            : "Build week \(position.accumulationWeek ?? 1) of \(position.accumulationWeeksInBlock)"
    }

    private func weekIntent(_ position: BlockPosition) -> String {
        if position.isDeload {
            return "Recovery week · roughly half the working sets · about 10% less load · target RIR 4.5"
        }
        let volume = Int((Periodization.volumeMultiplier(at: position) * 100).rounded())
        return "Build week \(position.accumulationWeek ?? 1) of \(position.accumulationWeeksInBlock) · \(volume)% planned volume · target \(Format.rir(Periodization.targetRIR(at: position)))"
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
                            RoundedRectangle(cornerRadius: 4)
                                .fill(fillStyle(week, position: position))
                                .frame(width: 20, height: barHeight(position))
                                .overlay {
                                    if week == currentWeek {
                                        RoundedRectangle(cornerRadius: 4)
                                            .strokeBorder(Theme.text.opacity(0.9), lineWidth: 1.5)
                                    }
                                }
                                .padding(3)
                                .background(
                                    RoundedRectangle(cornerRadius: 7)
                                        .strokeBorder(week == selectedWeek ? Theme.accent : .clear, lineWidth: 1)
                                )
                            Text("\(week)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(week == selectedWeek ? Theme.text : Theme.secondaryText)
                        }
                    }
                    .buttonStyle(.plain)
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
        if position.isDeload {
            return AnyShapeStyle(Color.orange.opacity(week <= currentWeek || resolvedWeeks.contains(week) ? 0.95 : 0.3))
        }
        if week <= currentWeek || resolvedWeeks.contains(week) { return AnyShapeStyle(Theme.accent) }
        return AnyShapeStyle(Theme.text.opacity(0.12))
    }
}
