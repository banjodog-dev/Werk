import SwiftUI
import SwiftData

private extension ReadinessLevel {
    var color: Color { self == .green ? .green : self == .amber ? .orange : .red }
    var title: String { self == .green ? "Ready for today's plan" : self == .amber ? "A lighter session today" : "Make today a recovery day" }
}

struct RebuildPlanView: View {
    let programme: Programme
    @Environment(\.modelContext) private var context
    @Query(sort: \WorkoutSession.date, order: .reverse) private var allSessions: [WorkoutSession]
    @State private var showActivity = false
    private var sessions: [WorkoutSession] { allSessions.filter { $0.programmeID == programme.uuid && $0.isComplete } }
    private var week: Int { min(8, WorkoutService.nextUp(for: programme, context: context).week) }
    private var phase: RebuildPhase { RebuildPhase.at(week: week) }
    var body: some View {
        WerkScreen(title: "Rebuild", chromeProgramme: programme) {
            CardSection(title: "Week \(week) of 8 · \(phase.name)") {
                Text(phase.intent).font(.headline)
                Text("\(phase.setLabel) · RIR \(phase.rirLabel) · 45–55 minutes")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
                Text("No grinders, failure, drop sets, supersets or bonus sets. Leave the gym with plenty in reserve.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
                if WorkoutService.nextUp(for: programme, context: context).week > 8 {
                    Label("Rebuild complete", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.accent)
                }
            }
            .werkFullWidth()
            CardSection(title: "Your week") {
                ForEach(RebuildService.schedule, id: \.self) { Text($0).font(.subheadline) }
                Text("This is a suggested rhythm. Strength days advance in order when completed or explicitly skipped; cardio and rest never use a strength slot.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
                Button("Log cardio or recovery") { showActivity = true }.buttonStyle(.bordered)
            }
            RebuildRecoveryQueue(programme: programme)
            CardSection(title: "When to check in") {
                Text("Before each strength workout, when you finish, and once the following day. No daily survey is needed on other rest or cardio days.")
                    .font(.subheadline)
                Text("Readiness adjusts today's session. Reps and load for the next occurrence of that workout depend on your logged sets and recovery; each survey shows its effect before you save.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
                Text("Recovery reminders are available at 9am the following morning. Manage them in Settings.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
            CardSection(title: "Eight-week plan") {
                ForEach(1...8, id: \.self) { n in
                    let phase = RebuildPhase.at(week: n)
                    HStack(alignment: .top, spacing: 12) {
                        Text("\(n)").font(.headline.monospacedDigit()).foregroundStyle(n == week ? Theme.accent : Theme.secondaryText)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(phase.name).font(.subheadline)
                            Text("\(phase.setLabel) · RIR \(phase.rirLabel)")
                                .font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        Spacer()
                    }
                }
            }
            ForEach(programme.sortedDays) { day in
                CardSection(title: LocalizedStringKey(day.name)) {
                    ForEach(day.sortedPrescriptions.filter { !$0.oneOff }) { p in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(p.exerciseName).font(.subheadline.weight(.medium))
                            let sets = RebuildService.workingSetCount(exerciseID: p.exerciseID, role: p.role,
                                week: week, recoveryLimit: p.rebuildSetLimit)
                            Text("\(sets) × \(p.repMin)–\(p.repMax) reps\(p.unilateral ? " per side" : "") · \(p.restSeconds)s rest")
                                .font(.caption).foregroundStyle(Theme.secondaryText)
                            if !p.setupNotes.isEmpty { Text(p.setupNotes).font(.caption).foregroundStyle(Theme.rir) }
                        }.padding(.vertical, 3)
                    }
                }
            }
            if let first = sessions.last(where: { $0.recovery.readiness != nil }),
               let latest = sessions.first(where: { $0.recovery.readiness != nil }),
               let baseline = first.recovery.readiness, let current = latest.recovery.readiness {
                CardSection(title: "Recovery · first → latest check-in") {
                    InfoRow(label: "Energy", value: "\(baseline.energy) → \(current.energy) / 5")
                    InfoRow(label: "Soreness", value: "\(baseline.soreness) → \(current.soreness) / 5")
                    InfoRow(label: "Pain", value: "\(baseline.pain) → \(current.pain) / 5")
                    Text("Higher energy and lower soreness or pain are the useful trends.").font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            CardSection(title: "Recent recovery") {
                if sessions.isEmpty { Text("Your check-ins and recovery activities will appear here.").font(.subheadline) }
                ForEach(Array(sessions.prefix(12))) { session in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(session.dayName) · \(session.date.formatted(date: .abbreviated, time: .omitted))").font(.subheadline)
                        if !session.recoveryActivity.isEmpty {
                            Text("\(session.durationSeconds / 60) minutes").font(.caption)
                        } else {
                            RebuildRecoverySummary(session: session)
                        }
                    }.padding(.vertical, 4)
                }
            }
        }
        .sheet(isPresented: $showActivity) { RebuildActivityView(programme: programme) }
    }
}

struct RebuildRecoverySummary: View {
    let session: WorkoutSession
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let readiness = session.recovery.readiness {
                Text(readiness.level.title).foregroundStyle(readiness.level.color)
            }
            if let post = session.recovery.post {
                Text("Difficulty \(post.difficulty)/5 · Energy afterwards \(post.energy)/5")
            }
            if let next = session.recovery.nextDay {
                Text("Next-day soreness \(next.soreness)/5 · Symptoms \(next.symptomsWorsened ? "worsened" : "stable or better")")
            } else if session.isComplete { Text("Next-day check-in pending · progression held") }
            if let notes = session.recovery.progressionNotes, !notes.isEmpty {
                DisclosureGroup("Targets for next time") {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                        Text(note).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                    }
                }
            }
        }.font(.caption).foregroundStyle(Theme.secondaryText)
    }
}

struct RebuildReadinessCard: View {
    @Bindable var session: WorkoutSession
    let programme: Programme
    @State private var showReadiness = false
    @State private var showActivity = false
    var body: some View {
        CardSection(title: "\(RebuildPhase.at(week: session.week).name) · recovery check") {
            Text(RebuildPhase.at(week: session.week).intent).font(.subheadline)
            if let readiness = session.recovery.readiness {
                Label(readiness.level.title, systemImage: readiness.level == .red ? "hand.raised.fill" : "heart.fill")
                    .font(.headline).foregroundStyle(readiness.level.color)
                ForEach(session.recovery.adjustmentNotes, id: \.self) { Text($0).font(.caption).foregroundStyle(Theme.secondaryText) }
            }
            if session.startedAt == nil {
                Button(session.recovery.readiness == nil ? "Check readiness" : "Update today's check-in") { showReadiness = true }
                    .buttonStyle(.borderedProminent)
                if !RebuildService.canStart(session) {
                    Text(session.recovery.readiness?.level == .red
                         ? "Strength training is paused for this check-in. Choose recovery or rest."
                         : "A current check-in is needed before starting strength training.")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
                Button("Log cardio or recovery") { showActivity = true }.buttonStyle(.bordered)
                Text("Check before strength training, after finishing, and once the next day. No daily check is needed otherwise.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
        .sheet(isPresented: $showReadiness) { RebuildReadinessView(session: session, programme: programme) }
        .sheet(isPresented: $showActivity) { RebuildActivityView(programme: programme) }
    }
}

private struct RecoveryScale: View {
    let title: String
    @Binding var value: Int
    var range: ClosedRange<Int> = 0...5
    var anchors = "None → severe"
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack { Text(title); Spacer(); Text("\(value) / 5").monospacedDigit() }
            Slider(value: Binding(get: { Double(value) }, set: { value = Int($0) }), in: Double(range.lowerBound)...Double(range.upperBound), step: 1)
                .accessibilityLabel(title)
            Text(anchors).font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 3)
    }
}

private struct RebuildReadinessView: View {
    let session: WorkoutSession
    let programme: Programme
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var value = RebuildReadiness()
    var body: some View {
        NavigationStack {
            Form {
                Section("If you save these answers") {
                    Text(value.level.title).foregroundStyle(value.level.color).font(.headline)
                    Text(value.level == .red ? "Strength training will be paused today. Choose rest or comfortable easy movement." : value.level == .amber ? "Today's load stays the same. Use one fewer set than the phase plan (minimum one), with one more rep in reserve, up to RIR 5." : "Use today's phase targets. Your chosen exercises and loads stay the same.")
                        .font(.subheadline)
                    Text("This check never increases load. It applies to today's workout only. The after-workout and next-day checks decide the next targets from your logged sets.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Before you train") {
                    RecoveryScale(title: "Sleep", value: $value.sleep, range: 1...5, anchors: "Poor → restful")
                    RecoveryScale(title: "Energy", value: $value.energy, range: 1...5, anchors: "Drained → energised")
                    RecoveryScale(title: "Whole-body soreness", value: $value.soreness)
                    RecoveryScale(title: "Any pain?", value: $value.pain)
                    Text("Rate the worst pain anywhere in your body today. Record general muscle soreness separately above.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Significant weakness", isOn: $value.significantWeakness)
                    Toggle("Systemic exhaustion", isOn: $value.systemicExhaustion)
                }
            }
            .navigationTitle("Readiness")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save check-in") {
                    RebuildService.prepare(session, readiness: value, programme: programme, context: context)
                    dismiss()
                } }
            }
        }.onAppear { value = session.recovery.readiness ?? RebuildReadiness() }.tint(Theme.accent)
    }
}

struct RebuildPostSessionView: View {
    let session: WorkoutSession
    let programme: Programme
    let onSave: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var value = RebuildPostSession()
    private var preview: RebuildService.ProgressionPreview {
        RebuildService.progressionPreview(session: session, programme: programme,
            feedback: .afterWorkout(value), context: context)
    }
    var body: some View {
        NavigationStack {
            Form {
                RebuildProgressionSummary(preview: preview, session: session)
                Section("How did that feel?") {
                    RecoveryScale(title: "Session difficulty", value: $value.difficulty, range: 1...5, anchors: "Easy → very hard")
                    RecoveryScale(title: "Energy afterwards", value: $value.energy, range: 1...5, anchors: "Drained → energised")
                }
                Text("Save this once when you finish. Check recovery once from tomorrow; load or reps cannot increase until then. Poor recovery can reduce the next dose immediately.").font(.subheadline)
                RebuildTargetPreviewRows(preview: preview, programme: programme)
            }.navigationTitle("After your workout")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Keep training") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Save & finish") {
                        var recovery = session.recovery; recovery.post = value; session.recovery = recovery
                        try? context.save(); onSave()
                    }.disabled(!preview.canSave) }
                }
        }.onAppear { value = session.recovery.post ?? RebuildPostSession() }.tint(Theme.accent)
    }
}

struct RebuildRecoveryQueue: View {
    let programme: Programme
    @Query(sort: \WorkoutSession.date, order: .reverse) private var sessions: [WorkoutSession]
    @State private var selected: WorkoutSession?
    private var pending: [WorkoutSession] {
        sessions.filter { $0.programmeID == programme.uuid && $0.isRebuild && $0.isComplete && !$0.isTravel
            && $0.recoveryActivity.isEmpty && $0.recovery.nextDay == nil
            && $0.recovery.completedAt.map { Calendar.current.startOfDay(for: $0) < Calendar.current.startOfDay(for: Date()) } == true }
    }
    var body: some View {
        if !pending.isEmpty {
            CardSection(title: "Next-day recovery") {
                ForEach(pending) { session in
                    Button { selected = session } label: {
                        Label("\(session.dayName) · \(session.date.formatted(date: .abbreviated, time: .omitted))", systemImage: "heart.text.clipboard")
                    }
                }
                Text("One follow-up per strength workout, from the next day. Preview the next targets before saving; comfortable recovery alone does not guarantee a load increase.").font(.caption).foregroundStyle(Theme.secondaryText)
            }
            .sheet(item: $selected) { RebuildNextDayView(session: $0, programme: programme) }
        }
    }
}

struct RebuildNextDayView: View {
    let session: WorkoutSession
    let programme: Programme
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var value = RebuildNextDay()
    private var preview: RebuildService.ProgressionPreview {
        RebuildService.progressionPreview(session: session, programme: programme,
            feedback: .nextDay(value), context: context)
    }
    var body: some View {
        NavigationStack {
            Form {
                RebuildProgressionSummary(preview: preview, session: session)
                Section(session.dayName) {
                    RecoveryScale(title: "Next-day soreness", value: $value.soreness)
                    Toggle("Symptoms worsened after training", isOn: $value.symptomsWorsened)
                }
                Text("Compare symptoms with how you felt before this workout. Higher soreness or worsening symptoms reduces the next dose.").font(.subheadline)
                RebuildTargetPreviewRows(preview: preview, programme: programme)
            }.navigationTitle("Next-day recovery")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Later") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Save") {
                        RebuildService.saveNextDay(value, session: session, programme: programme, context: context)
                        dismiss()
                    }.disabled(!preview.canSave) }
                }
        }.onAppear { value = session.recovery.nextDay ?? RebuildNextDay() }.tint(Theme.accent)
    }
}

private struct RebuildProgressionSummary: View {
    let preview: RebuildService.ProgressionPreview
    let session: WorkoutSession
    var body: some View {
        Section("If you save these answers") {
            Text(preview.headline).font(.headline)
            if let explanation = preview.explanation {
                Text(explanation).font(.subheadline)
            } else {
                Text(session.week >= 8 ? "These are your reassessment targets at the end of Rebuild." : "For the next \(session.dayName), when this workout repeats. Other strength days keep their own targets.")
                    .font(.subheadline)
                Text("The preview updates as you change your answers. Each lift's target and reason are below.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct RebuildTargetPreviewRows: View {
    let preview: RebuildService.ProgressionPreview
    let programme: Programme
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    private var displayUnits: Units { resolvedDisplayUnits(programme.units, override: displayOverrideRaw) }
    var body: some View {
        if !preview.targets.isEmpty {
            Section("Targets after saving") {
                ForEach(preview.targets) { target in
                    let p = target.prescription
                    VStack(alignment: .leading, spacing: 5) {
                        Text(p.exerciseName).font(.headline)
                        Text(target.title).font(.subheadline.weight(.medium))
                        let load = target.decision?.newLoad ?? target.currentLoad
                        let reps = target.decision?.newRepTarget ?? target.currentReps
                        let amount = p.metric == .duration ? Format.hold(reps) : "\(reps) reps"
                        Text("\(Format.load(load, units: programme.units, display: displayUnits, increment: p.loadIncrement, mode: p.loadMode)) × \(amount)\(p.unitCount > 1 ? " · per hand" : p.unilateral ? " · per side" : "")")
                            .font(.subheadline).monospacedDigit()
                        if let decision = target.decision {
                            Text("\(decision.newSets) \(decision.newSets == 1 ? "set" : "sets") · RIR \(RebuildPhase.at(week: target.nextWeek).rirLabel)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text(target.reason).font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }
        }
    }
}

struct RebuildSetFeedback: View {
    @Bindable var log: SetLog
    @Environment(\.modelContext) private var context
    private func markStopIfNeeded() {
        guard log.sharpPain || (log.painScore ?? 0) >= 4, let session = log.session else { return }
        var recovery = session.recovery
        if !recovery.stoppedOrders.contains(log.order) { recovery.stoppedOrders.append(log.order) }
        session.recovery = recovery
        try? context.save()
    }
    var body: some View {
        HStack {
            Menu {
                ForEach(0...5, id: \.self) { score in
                    Button("\(score)\(score == 0 ? " · no pain" : "")") { log.painScore = score; markStopIfNeeded() }
                }
            } label: {
                Label(log.painScore.map { "Pain \($0)/5" } ?? "Record pain", systemImage: "heart")
                    .foregroundStyle((log.painScore ?? 0) >= 3 ? .orange : Theme.secondaryText)
            }
            Spacer()
            Toggle("Sharp pain", isOn: $log.sharpPain).toggleStyle(.button)
                .tint(.red)
        }.font(.caption).padding(.bottom, 8)
            .onChange(of: log.sharpPain) { _, _ in markStopIfNeeded() }
    }
}

private struct RebuildActivityView: View {
    let programme: Programme
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var activity = "Easy bike"
    @State private var customActivity = ""
    @State private var minutesText = "30"
    @State private var date = Date()
    @State private var notes = ""
    private var activityName: String {
        (activity == "My own activity" ? customActivity : activity).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var minutes: Int { Int(minutesText) ?? 0 }
    private var canSave: Bool { !activityName.isEmpty && (activityName == "Rest" || (1...1440).contains(minutes)) }
    var body: some View {
        NavigationStack {
            Form {
                Section("What did you do?") {
                    Picker("Activity", selection: $activity) {
                        ForEach(["Easy bike", "Elliptical", "Brisk walk", "Recovery walk", "Rest", "My own activity"], id: \.self) { Text($0) }
                    }
                    if activity == "My own activity" {
                        TextField("Activity name, e.g. swimming", text: $customActivity)
                            .textInputAutocapitalization(.words)
                    }
                    if activityName != "Rest" {
                        HStack {
                            Text("Duration (minutes)")
                            Spacer()
                            TextField("Minutes", text: $minutesText)
                                .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 80)
                        }
                    }
                    DatePicker("Date", selection: $date, in: ...Date(), displayedComponents: .date)
                }
                Section("Notes (optional)") {
                    TextField("Distance, pace, how it felt…", text: $notes, axis: .vertical).lineLimit(2...5)
                }
                Text("The cardio days and durations are suggestions. Log your own activity whenever it suits you. This entry does not advance strength workouts or change their targets.").font(.subheadline)
            }.navigationTitle("Log cardio or recovery")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Save") {
                        if RebuildService.logRecovery(activity: activityName, minutes: minutes, programme: programme,
                            context: context, date: date, notes: notes) != nil { dismiss() }
                    }.disabled(!canSave) }
                }
        }.tint(Theme.accent)
    }
}

struct RebuildSubstitutionView: View {
    let prescription: ExercisePrescription
    let session: WorkoutSession
    let programme: Programme
    let input: TrainingInput
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var futureWeeks = false
    @State private var showAllExercises = false
    @State private var search = ""
    private var performedID: String {
        session.workingSets(forOrder: prescription.order).first?.exerciseID ?? prescription.exerciseID
    }
    private func score(_ def: ExerciseDef) -> Int {
        let s = def.stress
        return s.elbow + s.palmCompression + s.grip + s.axial + s.systemic + s.doms
    }
    private var candidates: [ExerciseDef] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullLibrary = showAllExercises || !query.isEmpty
        let options = fullLibrary ? ExerciseCatalog.shared.all : ExerciseCatalog.shared.available(with: input.equipment)
        return options.filter {
            $0.id != performedID
                && (fullLibrary || ($0.primaryMuscle == prescription.primaryMuscle
                    && ($0.equipment.contains(.machine) || $0.equipment.contains(.cable))))
                && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                    || $0.primaryMuscle.display.localizedCaseInsensitiveContains(query)
                    || $0.equipment.contains { $0.display.localizedCaseInsensitiveContains(query) })
        }.sorted { fullLibrary ? $0.name < $1.name : (score($0), $0.name) < (score($1), $1.name) }
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    if search.isEmpty {
                        Text("Start with the suggested alternatives or choose any lift from the library. Your substitute keeps Rebuild's set limits and effort targets; adjust its starting load to suit you.")
                            .font(.subheadline)
                    }
                    Toggle("Keep the substitute for future weeks", isOn: $futureWeeks)
                    if search.isEmpty {
                        Text(futureWeeks ? "Replaces this lift today and whenever this workout repeats." : "Changes today only. The original lift returns next time.")
                            .font(.caption).foregroundStyle(.secondary)
                        Toggle("Show full exercise library", isOn: $showAllExercises)
                        Button("Leave this exercise out today") {
                            WorkoutService.removeExercise(order: prescription.order, from: session, context: context)
                            dismiss()
                        }
                    }
                }
                Section(showAllExercises || !search.isEmpty ? "Exercise library" : "Suggested machine and cable alternatives") {
                    ForEach(candidates) { def in
                        Button {
                            WorkoutService.swap(prescription: prescription, to: def,
                                scope: futureWeeks ? .futureWeeks : .thisSession, input: input,
                                session: session, programme: programme, context: context)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(def.name).foregroundStyle(Theme.text)
                                Text("\(def.primaryMuscle.display) · \(def.equipment.map(\.display).joined(separator: ", "))")
                                    .font(.caption).foregroundStyle(Theme.secondaryText)
                                if !def.stress.modifiers.isEmpty {
                                    Text(def.stress.modifiers.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.rir)
                                }
                            }
                        }
                    }
                    if candidates.isEmpty { Text("No matching lifts. Try another search or show the full library.") }
                }
            }.navigationTitle("Choose a substitute")
                .searchable(text: $search, prompt: "Search all lifts, muscles or equipment")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }.tint(Theme.accent)
    }
}
