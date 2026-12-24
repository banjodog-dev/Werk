import SwiftUI
import SwiftData

/// Edit a *past* (completed) session from the history log — retick sets that weren't logged at the
/// time, correct a weight or rep count, add a set that was performed but never entered, or drop one
/// logged by mistake. Writes straight to the stored `SetLog`s, so the change flows into the strength
/// trends and the muscle-heat map immediately.
///
/// Deliberately does NOT re-run progression: the session already advanced the programme when it was
/// completed, so this only repairs the record — it never retroactively bumps next week's target.
struct EditSessionView: View {
    @Bindable var session: WorkoutSession
    let programme: Programme
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue

    private var displayUnits: Units { resolvedDisplayUnits(programme.units, override: displayOverrideRaw) }

    /// One entry per exercise (grouped by `order`), each with its working sets in set order. Warm-ups
    /// are omitted — history only ever surfaces and edits the working sets.
    private var exercises: [(order: Int, name: String, sets: [SetLog])] {
        let working = session.sortedLogs.filter { !$0.isWarmup }
        let byOrder = Dictionary(grouping: working, by: \.order)
        return byOrder.keys.sorted().map { order in
            let sets = (byOrder[order] ?? []).sorted { $0.setIndex < $1.setIndex }
            // A mid-session swap leaves two lifts in one slot: name both, in the order done.
            let names: [String] = sets.map(\.exerciseName).reduce(into: []) { if $0.last != $1 { $0.append($1) } }
            return (order, names.isEmpty ? "Exercise" : names.joined(separator: " → "), sets)
        }
    }

    /// The slot's plate/step size, for plate-rounding a converted (kg↔lb) entry.
    private func loadIncrement(_ order: Int) -> Double {
        let inc = WorkoutService.prescription(forOrder: order, dayIndex: session.dayIndex, in: programme)?.loadIncrement ?? 0
        return inc > 0 ? inc : programme.units.smallIncrement
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    ForEach(exercises, id: \.order) { ex in
                        exerciseCard(ex)
                    }
                    Text("Editing a past session updates your history and strength trends. It won't change the weights prescribed for your next workout.")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 30)
                .frame(maxWidth: .infinity, alignment: .leading)
                .werkReadableWidth()
            }
            .background { ThemeCanvas() }
            .navigationTitle("Edit workout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { try? context.save(); dismiss() }.bold()
                }
            }
        }
        .preferredColorScheme(Theme.colorScheme)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Week \(session.week) · \(session.dayName)")
                .font(.headline).foregroundStyle(Theme.text)
            Text(session.date.formatted(date: .abbreviated, time: .omitted))
                .font(.subheadline).foregroundStyle(Theme.secondaryText)
        }
    }

    private func exerciseCard(_ ex: (order: Int, name: String, sets: [SetLog])) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ex.name)
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            ForEach(Array(ex.sets.enumerated()), id: \.element.persistentModelID) { index, log in
                if index > 0 && !log.continuesDropCluster(after: ex.sets[index - 1]) {
                    Rectangle().fill(Theme.cardStroke).frame(height: 1)
                }
                EditSetRow(log: log,
                           units: programme.units,
                           displayUnits: displayUnits,
                           loadIncrement: loadIncrement(ex.order),
                           onDelete: { WorkoutService.deleteSet(log, context: context) })
            }
            Button {
                WorkoutService.addSet(toOrder: ex.order, in: session, context: context)
            } label: {
                Label("Add set", systemImage: "plus.circle")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .werkCard()
    }
}

/// One editable set inside `EditSessionView`: a completion toggle, an inline weight + reps entry
/// (the same select-all-on-focus fields as the live logger), a Rebuild-only RIR picker, and a delete control.
private struct EditSetRow: View {
    @Bindable var log: SetLog
    let units: Units
    let displayUnits: Units
    let loadIncrement: Double
    let onDelete: () -> Void

    @State private var repsFocusRequest = 0

    private var conv: UnitConvert { UnitConvert(stored: units, display: displayUnits) }

    /// Weight shown in the display unit (plate-rounded) but stored in the programme's own unit —
    /// mirrors the live `SetRow` so editing history in lb never rewrites the underlying kg data.
    private var loadField: Binding<Double> {
        Binding(get: { conv.displayLoad(log.actualLoad, increment: loadIncrement) },
                set: { log.actualLoad = conv.storeLoad($0, increment: loadIncrement) })
    }

    /// Prefix before the editable weight for weighted/assisted bodyweight movements ("+" added,
    /// "−" assistance); nil for plain total loads.
    private var loadSign: String? {
        switch log.loadMode {
        case .added: return "+"
        case .assisted: return "−"
        case .total, .bodyweight: return nil
        }
    }

    private var label: String {
        switch log.specialSet {
        case .topSetBackoff: return "Top"
        case .backoff: return "Back"
        case .dropSet: return log.countsForProgression ? "Set" : "Drop"
        case .myoReps: return "Myo"
        case .restPause: return "R-P"
        case .amrapFinisher: return "AMRAP"
        case .none: return "Set"
        }
    }

    @ViewBuilder private var weightEntry: some View {
        #if canImport(UIKit)
        SelectAllNumberField(value: loadField, fieldLabel: "\(log.exerciseName), weight in \(displayUnits.display)").frame(width: 50)
        #else
        TextField("", value: loadField, format: .number)
            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            .font(.title3.weight(.medium)).foregroundStyle(Theme.text).frame(width: 50)
        #endif
    }

    @ViewBuilder private var repsEntry: some View {
        #if canImport(UIKit)
        SelectAllNumberField(value: Binding(get: { Double(log.actualReps) },
                                            set: { log.enteredReps = Int($0.rounded()) }),
                             decimal: false, blankWhenZero: log.isDropContinuation,
                             focusRequest: repsFocusRequest, alignment: .left,
                             textColor: UIColor(Theme.accent),
                             fieldLabel: "\(log.exerciseName), \(log.metric == .duration ? "duration in seconds" : "repetitions")").frame(width: 30)
        #else
        TextField("", value: $log.enteredReps, format: .number)
            .keyboardType(.numberPad).multilineTextAlignment(.leading)
            .font(.title3.weight(.medium)).foregroundStyle(Theme.accent).frame(width: 30)
        #endif
    }

    var body: some View {
        HStack(spacing: 8) {
            Button { toggle() } label: {
                Image(systemName: log.completed ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(log.completed ? AnyShapeStyle(Theme.isBento ? Theme.sage : Theme.accent) : AnyShapeStyle(Theme.secondaryText))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(log.exerciseName), \(label) \(log.setIndex + 1)")
            .accessibilityValue(log.completed ? "Completed" : "Not completed")
            .accessibilityHint(log.needsDropReps ? "Enter reps before completing this drop" :
                log.completed ? "Mark as incomplete" : "Mark as complete")

            Text(label)
                .font(.subheadline).foregroundStyle(Theme.text)
                .frame(width: 42, alignment: .leading)
                .lineLimit(1).minimumScaleFactor(0.7)

            Spacer(minLength: 4)

            // WEIGHT
            HStack(spacing: 3) {
                if log.prescribedLoad > 0 || log.loadMode == .added || log.loadMode == .assisted {
                    if let sign = loadSign {
                        Text(sign).font(.title3.weight(.medium)).foregroundStyle(Theme.secondaryText)
                    }
                    weightEntry
                    Text(log.unitCount > 1 ? "ea" : displayUnits.display.lowercased())
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                } else {
                    Text("BW").font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
            }

            // REPS
            HStack(spacing: 2) {
                Text("×").foregroundStyle(Theme.secondaryText)
                repsEntry
            }

            if log.session?.isRebuild == true && log.session?.isTravel != true {
                Menu {
                    Picker("RIR", selection: $log.rir) {
                        ForEach([0.0, 1, 2, 3, 4, 5], id: \.self) { Text("RIR \(Int($0))").tag($0) }
                    }
                } label: {
                    HStack(spacing: 2) {
                        Text("\(Int(log.rir))").font(.subheadline.weight(.medium))
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }
                    .foregroundStyle(Theme.rir)
                    .frame(width: 34)
                }
            }

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "minus.circle.fill")
                    .font(.body).foregroundStyle(.red.opacity(0.8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete \(log.exerciseName), set \(log.setIndex + 1)")
        }
        .padding(.vertical, 6)
    }

    private func toggle() {
        if log.needsDropReps && !log.completed {
            repsFocusRequest += 1
            return
        }
        #if canImport(UIKit)
        // Ticking means the numbers are done — drop the (UIKit-backed) keypad so it commits + clears.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
        log.toggleCompletion()
    }
}
