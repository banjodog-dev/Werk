import SwiftUI
import SwiftData

/// Block is the standing plan. Train owns today's edits and Log owns performed sets.
struct ProgrammeView: View {
    let programme: Programme
    @Query private var sessions: [WorkoutSession]
    @Query private var profiles: [TrainingProfile]
    @State private var sheet: Sheet?
    @State private var showRegenConfirm = false

    private enum Sheet: String, Identifiable {
        case edit, details, manage, next, activity
        var id: String { rawValue }
    }

    init(programme: Programme) {
        self.programme = programme
        let id = programme.uuid
        _sessions = Query(filter: #Predicate<WorkoutSession> { $0.programmeID == id })
    }

    var body: some View {
        let schedule = ProgrammeSchedule(programme: programme, sessions: sessions)
        WerkScreen(title: Theme.isBento ? "" : "Block", chromeProgramme: programme, coachID: "block.coach", titleMode: .inline) {
            VStack(alignment: .leading, spacing: 10) {
                if Theme.isBento { Text("Active programme").microLabel() }
                Text(CoachCopy.display(programme.title))
                    .font(Theme.isBento ? Theme.headerFont(size: 32) : .title.bold())
                    .tracking(Theme.isBento ? -0.2 : -0.6)
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                if Theme.isBento { weekBar(schedule) }
                Text(progress(schedule))
                    .font(.body.monospacedDigit()).foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .werkFullWidth()

            BlockWorkouts(programme: programme, schedule: schedule,
                          sessions: sessions.filter { $0.week == schedule.week })
                .werkFullWidth()

            if Theme.isBento { planTiles.werkFullWidth() }

            if programme.isRebuild {
                RebuildRecoveryQueue(programme: programme)
                Button { sheet = .activity } label: {
                    Label("Log cardio or recovery", systemImage: "heart.text.clipboard")
                        .frame(minHeight: 44)
                }
            }
        } trailing: {
            WerkOptionsMenu(itemID: "block.actions", title: "Programme options") {
                Button("Edit programme", systemImage: "slider.horizontal.3") { sheet = .edit }
                Button("Plan details", systemImage: "doc.text") { sheet = .details }
                Divider()
                if schedule.isComplete {
                    Button("Build next programme", systemImage: "plus") { sheet = .next }
                }
                Button(programme.isEssentials ? "Refresh Essentials" : "Regenerate with AI",
                       systemImage: "arrow.clockwise") { showRegenConfirm = true }
                    .disabled(profiles.first == nil)
                Button("Manage programme", systemImage: "folder") { sheet = .manage }
            }
        }
        .modifier(ProgrammeRegeneration(programme: programme, showRegenConfirm: $showRegenConfirm))
        .sheet(item: $sheet) { destination in
            switch destination {
            case .edit:
                EditProgrammeView(programme: programme)
            case .details:
                if programme.isRebuild {
                    RebuildPlanView(programme: programme)
                } else {
                    PlanDetails(programme: programme, schedule: schedule)
                }
            case .manage:
                WerkScreen(title: "Manage programme", titleMode: .inline) {
                    ProgrammeManagementSection(programme: programme)
                        .werkReadableWidth().werkFullWidth()
                } trailing: {
                    ToolbarItem(id: "manage.done", placement: .confirmationAction) {
                        Button("Done") { sheet = nil }
                    }
                }
            case .next:
                OnboardingQuestionnaire(mode: .create, prefill: ProgrammeCompletion.nextProgrammeInput(
                    profile: profiles.first, finished: programme))
            case .activity:
                RebuildActivityView(programme: programme)
            }
        }
        .onChange(of: NotificationNavigation.shared.workoutRequest) { sheet = nil }
    }

    private func weekBar(_ schedule: ProgrammeSchedule) -> some View {
        let block = TrainingBlock(programme: programme, week: schedule.week)
        return HStack(spacing: 4) {
            ForEach(1...block.length, id: \.self) { week in
                let current = week == block.week && !schedule.isComplete
                Capsule()
                    .fill(current ? Theme.accent : week <= block.week ? Theme.steel : Theme.hairline)
                    .frame(height: 5)
                    .shadow(color: current ? Theme.accent.opacity(0.55) : .clear, radius: 5)
            }
        }
        .padding(.top, 6)
        .accessibilityHidden(true)
    }

    private var planTiles: some View {
        HStack(spacing: 12) {
            planTile("Plan details", detail: "\(programme.sortedDays.count) days/wk · \(programme.totalWeeks) wks",
                     icon: "doc.text", glow: Theme.steel, destination: .details)
            planTile("Edit programme", detail: "Schedule and units",
                     icon: "slider.horizontal.3", glow: Theme.copper, destination: .edit)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func planTile(_ title: LocalizedStringKey, detail: String, icon: String,
                          glow: Color, destination: Sheet) -> some View {
        Button { sheet = destination } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: icon).foregroundStyle(glow)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
                .accessibilityHidden(true)
                .padding(.bottom, 4)
                Text(title).font(.subheadline.bold()).foregroundStyle(Theme.ink)
                Text(detail).font(.caption)
            }
            .foregroundStyle(Theme.secondaryText)
            .multilineTextAlignment(.leading)
            .minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(15).bentoCard(glow: glow)
        }
        .buttonStyle(WerkPressStyle())
    }

    private func progress(_ schedule: ProgrammeSchedule) -> String {
        if schedule.isComplete { return programme.isRebuild ? "Rebuild complete" : "Programme complete" }
        if Theme.isBento {
            let block = TrainingBlock(programme: programme, week: schedule.week)
            let phase = programme.isRebuild ? RebuildPhase.at(week: schedule.week).name
                : programme.isEssentials ? "Steady" : programme.position(week: schedule.week).isDeload ? "Deload" : "Build"
            return "Week \(block.week) of \(block.length) · \(phase)"
        }
        if programme.isRebuild || programme.isEssentials {
            return "Week \(schedule.week) of \(programme.totalWeeks)"
        }
        let position = programme.position(week: schedule.week)
        let length = position.accumulationWeeksInBlock + 1
        let weeks = min(length, programme.totalWeeks - schedule.week + position.weekInBlock)
        let block = programme.totalWeeks > length ? "Block \(position.blockNumber) · " : ""
        let phase = position.isDeload ? " · Deload" : ""
        return "\(block)Week \(position.weekInBlock) of \(weeks)\(phase)"
    }
}

private extension ProgrammeSchedule.Status {
    var title: LocalizedStringKey {
        switch self {
        case .completed: "Completed"
        case .travel: "Covered by travel"
        case .skipped: "Skipped"
        case .next: "Up next"
        case .upcoming: "Upcoming"
        }
    }

    var symbol: String {
        switch self {
        case .completed: "checkmark.circle.fill"
        case .travel: "airplane.circle.fill"
        case .skipped: "forward.end.circle"
        case .next: "arrow.right.circle.fill"
        case .upcoming: "circle"
        }
    }
}

/// A single list keeps its order as a day opens. In wide layouts the detail has its own column.
private struct BlockWorkouts: View {
    let programme: Programme
    let schedule: ProgrammeSchedule
    let sessions: [WorkoutSession]
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.werkColumnCount) private var columns
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    @State private var selected: Int?

    // The unfolded portrait display is regular width even below the masonry breakpoint.
    private var wide: Bool { sizeClass == .regular || columns == 2 }
    private var hairline: some View { Theme.hairline.frame(height: 1 / displayScale) }

    var body: some View {
        let days = programme.sortedDays
        let selection = days.first { $0.dayIndex == selected }
        let recommended = days.first { $0.dayIndex == schedule.nextDayIndex } ?? days.first
        let active = wide ? selection ?? recommended : selection
        HStack(alignment: .top, spacing: 32) {
            VStack(spacing: Theme.isBento ? 12 : 0) {
                if days.isEmpty {
                    Text("No workouts in this programme.").foregroundStyle(Theme.secondaryText)
                        .padding(.vertical, 20)
                }
                ForEach(days) { day in
                    let isOpen = active?.dayIndex == day.dayIndex
                    let next = schedule.status(for: day.dayIndex) == .next
                    if !Theme.isBento { hairline }
                    VStack(spacing: 0) {
                        workoutButton(day, isOpen: isOpen)
                        if isOpen && !wide {
                            exercises(day).padding(.bottom, 18)
                        }
                    }
                    .padding(.horizontal, Theme.isBento ? 16 : 0)
                    .bentoCard(glow: next ? Theme.copper : nil)
                }
                if !Theme.isBento { hairline }
            }
            .frame(maxWidth: .infinity)
            if wide, let active {
                VStack(alignment: .leading, spacing: 0) {
                    if !Theme.isBento { hairline }
                    Text(active.name).font(.title2.bold()).tracking(-0.5)
                        .padding(.vertical, 18).accessibilityAddTraits(.isHeader)
                    exercises(active)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.isBento ? 16 : 0)
                .bentoCard()
            }
        }
        .foregroundStyle(Theme.ink)
        .onChange(of: schedule.nextDayIndex) { selected = nil }
    }

    private func summary(_ day: TrainingDay, status: ProgrammeSchedule.Status) -> String {
        if status == .completed || status == .travel {
            // Use only session metadata here. Block should not fault in historical sets.
            let workout = sessions.filter {
                $0.dayIndex == day.dayIndex && $0.isComplete && !$0.isSkipped && !$0.isBonus
                    && $0.countsTowardProgrammeWeek && $0.isTravel == (status == .travel)
            }.max { $0.date < $1.date }
            let prefix = status == .travel ? "Covered by travel" : "Completed"
            guard let workout else { return prefix }
            let date = workout.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
            let minutes = max(1, workout.durationSeconds / 60)
            return "\(prefix) \(date)" + (workout.durationSeconds > 0 ? " · \(minutes)m" : "")
        }
        if status == .skipped { return "Skipped" }
        let lifts = day.sortedPrescriptions.filter { !$0.oneOff }
        let sets = lifts.reduce(0) { sum, p in
            sum + (programme.isRebuild
                ? RebuildService.workingSetCount(exerciseID: p.exerciseID, role: p.role,
                    week: schedule.week, recoveryLimit: p.rebuildSetLimit)
                : p.sets)
        }
        return "\(lifts.count) \(lifts.count == 1 ? "lift" : "lifts") · \(sets) \(sets == 1 ? "set" : "sets")"
    }

    private func workoutButton(_ day: TrainingDay, isOpen: Bool) -> some View {
        let status = schedule.status(for: day.dayIndex)
        let colour = status == .next ? Theme.vermilion : Theme.secondaryText
        let completedColour = Theme.isBento ? Theme.sage : Theme.ink
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                selected = isOpen && !wide ? nil : day.dayIndex
            }
        } label: {
            HStack(spacing: 14) {
                if !Theme.isBento {
                    Image(systemName: status.symbol)
                        .font(.title2).foregroundStyle(status == .completed ? completedColour : colour)
                        .frame(width: 26).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 5) {
                    if Theme.isBento && status == .next { Text(status.title).microLabel(colour) }
                    HStack(spacing: 7) {
                        Text(day.name)
                            .font(Theme.isBento ? Theme.displayFont(size: 19) : .title3.weight(.semibold))
                            .tracking(-0.4)
                        if Theme.isBento && (status == .completed || status == .travel) {
                            Image(systemName: status.symbol).font(.subheadline)
                                .foregroundStyle(Theme.sage).accessibilityHidden(true)
                        }
                    }
                    if Theme.isBento {
                        let detail = summary(day, status: status)
                        if !detail.isEmpty {
                            Text(detail).font(.subheadline.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                        }
                    } else {
                        Text(status.title).font(.subheadline.weight(status == .next ? .semibold : .regular))
                            .foregroundStyle(colour)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: isOpen && !wide ? "chevron.up" : wide || Theme.isBento ? "chevron.right" : "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(isOpen ? Theme.ink : Theme.secondaryText)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, Theme.isBento ? 16 : 19)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .leading) {
            if wide && isOpen { Theme.ink.frame(width: 2, height: 44).offset(x: -10) }
        }
        .accessibilityAddTraits(wide && isOpen ? .isSelected : [])
        .accessibilityValue(wide ? "" : isOpen ? "Expanded" : "Collapsed")
        .accessibilityHint(isOpen && !wide ? "Hide exercises" : "Show exercises")
    }

    private func exercises(_ day: TrainingDay) -> some View {
        let prescriptions = day.sortedPrescriptions.filter { !$0.oneOff }
        let status = schedule.status(for: day.dayIndex)
        let resolved = status != .upcoming && status != .next
        // Once a day has been trained its standing prescriptions are already for next week.
        let targetWeek = min(programme.totalWeeks, schedule.week + (resolved ? 1 : 0))
        return VStack(alignment: .leading, spacing: 0) {
            if resolved {
                Text(schedule.week == programme.totalWeeks ? "Programme targets" : "Next week’s targets")
                    .font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondaryText)
                    .padding(.bottom, 10)
            }
            ForEach(prescriptions) { p in
                hairline
                VStack(alignment: .leading, spacing: 6) {
                    Text(p.exerciseName).font(.body.weight(.medium))
                    Text(target(p, week: targetWeek))
                        .font(.subheadline.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                    if programme.isRebuild && !p.setupNotes.isEmpty {
                        Text(p.setupNotes).font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                }
                .padding(.vertical, 15)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func target(_ p: ExercisePrescription, week: Int) -> String {
        let units = resolvedDisplayUnits(programme.units, override: displayOverrideRaw)
        var load = Format.load(p.currentLoad, units: programme.units, display: units,
                               increment: p.loadIncrement, mode: p.loadMode)
        if p.unitCount > 1 && p.loadMode == .total && p.currentLoad > 0 { load += " per hand" }
        let side = p.unilateral ? " per side" : ""
        if programme.isRebuild {
            let sets = RebuildService.workingSetCount(exerciseID: p.exerciseID, role: p.role,
                                                      week: week, recoveryLimit: p.rebuildSetLimit)
            let reps = Format.reps(min: p.repMin, max: p.repMax)
            return "\(sets) × \(reps)\(side) · \(load) · RIR \(RebuildPhase.at(week: week).rirLabel) · \(p.restSeconds)s rest"
        }
        let reps = p.metric == .duration ? Format.hold(p.currentRepTarget) : String(p.currentRepTarget)
        let technique = p.metric == .duration || p.specialSet == .none || programme.position(week: week).isDeload
            ? "" : " · \(p.specialSet.display)"
        return "\(p.sets) × \(reps)\(side) · \(load) · \(Format.rir(p.currentRIR))\(technique)"
    }
}

private struct PlanDetails: View {
    let programme: Programme
    let schedule: ProgrammeSchedule
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    @State private var dashboard: ProgrammeDashboardSnapshot?
    @State private var showSummary = false
    @State private var loadFailed = false

    private var displayUnits: Units {
        resolvedDisplayUnits(programme.units, override: displayOverrideRaw)
    }

    var body: some View {
        WerkScreen(title: "Plan details", titleMode: .inline) {
            CardSection(title: "Programme") {
                InfoRow(label: "Goal", value: programme.isEssentials ? "Essentials" : programme.goal.display)
                InfoRow(label: "Split", value: programme.splitType.display)
                InfoRow(label: "Length", value: "\(programme.totalWeeks) weeks")
                InfoRow(label: "Structure", value: programme.isEssentials ? "Steady effort" : "\(programme.accumulationWeeks) build + 1 deload")
                InfoRow(label: "Started", value: programme.startDate.formatted(date: .abbreviated, time: .omitted))
                DisclosureGroup("Weekly targets") {
                    ForEach(1...max(1, programme.totalWeeks), id: \.self) { week in
                        weekRow(week)
                    }
                }
                Button("How this was designed", systemImage: "sparkles") { showSummary = true }
            }
            if let dashboard {
                progress(dashboard.insight)
                if !dashboard.adaptations.isEmpty {
                    CardSection(title: "Recent changes") {
                        ForEach(dashboard.adaptations) { change in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(change.exerciseName).fontWeight(.medium)
                                    if change.isPersonalRecord { RecordTag() }
                                    Spacer()
                                    Text(change.date, format: .dateTime.day().month(.abbreviated))
                                        .font(.caption).foregroundStyle(Theme.secondaryText)
                                }
                                Text(adaptationText(change)).foregroundStyle(Theme.secondaryText)
                            }
                            .font(.subheadline)
                        }
                    }
                }
            } else if loadFailed {
                Text("Couldn’t load training progress.").foregroundStyle(Theme.secondaryText)
            } else {
                ProgressView("Loading training progress…")
            }
        } trailing: {
            ToolbarItem(id: "details.done", placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .sheet(isPresented: $showSummary) { ProgrammeSummaryView(programme: programme) }
        .task {
            let reader = ProgrammeDashboardReader(modelContainer: context.container)
            dashboard = await reader.read(programmeID: programme.uuid)
            loadFailed = dashboard == nil
        }
    }

    private func weekRow(_ week: Int) -> some View {
        let position = programme.position(week: week)
        let volume = Int((Periodization.volumeMultiplier(at: position) * 100).rounded())
        let effort = Format.rir(Periodization.targetRIR(at: position))
        let phase = programme.isEssentials ? "Steady" : position.isDeload ? "Deload" : "Build"
        let current = week == schedule.week && !schedule.isComplete
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Week \(week) · \(phase)").fontWeight(.medium)
                if current {
                    Text("Current").foregroundStyle(Theme.vermilion)
                } else if schedule.resolvedCount(in: week) == programme.sortedDays.count {
                    Image(systemName: "checkmark").accessibilityLabel("Week finished")
                }
            }
            Text("\(volume)% planned volume · \(effort)").foregroundStyle(Theme.secondaryText)
        }
        .font(.subheadline.monospacedDigit())
        .padding(.top, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func progress(_ insight: ProgrammeInsightSnapshot) -> some View {
        CardSection(title: "Training progress") {
            InfoRow(label: "Workouts this block", value: "\(insight.completedWorkoutsInBlock)")
            InfoRow(label: "PR sets", value: "\(insight.personalRecordSetsInBlock)")
            InfoRow(label: "Lifts advanced", value: "\(insight.liftsAdvancedInBlock)")
            InfoRow(label: "Held steady", value: "\(insight.liftsHeldInBlock)")
            DisclosureGroup("Changes by exercise") {
                ForEach(programme.sortedDays) { day in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(day.name).font(.headline)
                        ForEach(day.sortedPrescriptions.filter { !$0.oneOff }) { p in
                            InfoRow(label: p.exerciseName, value: blockChangeText(p) ?? "Unchanged")
                        }
                    }
                    .padding(.top, 14)
                }
            }
            InfoRow(label: "Last four weeks", value: String(format: "%.1f workouts/week", insight.cadencePerWeek))
            InfoRow(label: "Planned", value: "\(programme.sortedDays.count) workouts/week")
            if let finish = insight.projectedFinish {
                InfoRow(label: "Estimated finish", value: finish.formatted(date: .abbreviated, time: .omitted))
            }
        }
        .monospacedDigit()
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

    private func blockLoadDelta(_ prescription: ExercisePrescription) -> Double {
        switch prescription.loadMode {
        case .assisted: return prescription.blockStartLoad - prescription.currentLoad
        case .total, .added: return prescription.currentLoad - prescription.blockStartLoad
        case .bodyweight: return 0
        }
    }

    private func blockChangeText(_ prescription: ExercisePrescription) -> String? {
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
        if programme.position(week: schedule.week).isDeload { return "Recovery target for this deload" }
        return nil
    }
}
