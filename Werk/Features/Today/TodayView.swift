import SwiftUI
import SwiftData

struct TodayView: View {
    let programme: Programme
    @Environment(\.modelContext) private var context
    @State private var session: WorkoutSession?
    @State private var reloadToken = 0

    var body: some View {
        NavigationStack {
            Group {
                if let session {
                    SessionView(session: session, programme: programme) {
                        WorkoutService.complete(session, programme: programme, context: context)
                        self.session = nil
                        reloadToken += 1
                    }
                } else {
                    ContentUnavailableView("Programme complete",
                                           systemImage: "checkmark.seal",
                                           description: Text("You've logged every session. Add or regenerate a programme in Settings."))
                }
            }
            .navigationTitle("Today")
            .task(id: reloadToken) { resolveSession() }
        }
    }

    private func resolveSession() {
        let next = WorkoutService.nextUp(for: programme, context: context)
        guard next.week <= programme.totalWeeks else { session = nil; return }
        session = WorkoutService.session(for: programme, week: next.week, dayIndex: next.dayIndex, context: context)
    }
}

private struct SessionView: View {
    @Bindable var session: WorkoutSession
    let programme: Programme
    let onComplete: () -> Void

    private var prescriptionsByOrder: [Int: ExercisePrescription] {
        guard let day = programme.sortedDays.first(where: { $0.dayIndex == session.dayIndex }) else { return [:] }
        return Dictionary(uniqueKeysWithValues: day.sortedPrescriptions.map { ($0.order, $0) })
    }

    private var pos: BlockPosition {
        Periodization.position(week: session.week, accumulationWeeks: programme.accumulationWeeks)
    }

    private var orders: [Int] {
        Array(Set(session.sortedLogs.map(\.order))).sorted()
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Label("Week \(session.week) · Block \(session.blockNumber)", systemImage: "calendar")
                    Spacer()
                    if pos.isDeload {
                        Text("DELOAD").font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 2)
                            .background(.orange.opacity(0.2)).clipShape(Capsule())
                    }
                }
                Text("\(session.dayName) · target \(Format.rir(Periodization.targetRIR(at: pos)))")
                    .font(.subheadline).foregroundStyle(.secondary)
            }

            ForEach(orders, id: \.self) { order in
                if let p = prescriptionsByOrder[order] {
                    ExerciseLogCard(prescription: p,
                                    logs: session.sortedLogs.filter { $0.order == order },
                                    units: programme.units)
                }
            }

            Section {
                Button(action: onComplete) {
                    Text("Complete session & progress").bold().frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }
}

private struct ExerciseLogCard: View {
    let prescription: ExercisePrescription
    let logs: [SetLog]
    let units: Units

    var body: some View {
        Section {
            ForEach(logs) { log in
                SetRow(log: log, units: units)
            }
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                Text(prescription.exerciseName).font(.headline).textCase(nil)
                HStack(spacing: 8) {
                    Text("\(prescription.sets)×\(Format.reps(min: prescription.repMin, max: prescription.repMax))")
                    Text("·")
                    Text(prescription.specialSet.display)
                    Text("·")
                    Text("\(prescription.restSeconds)s rest")
                }
                .font(.caption).foregroundStyle(.secondary).textCase(nil)
            }
        }
    }
}

private struct SetRow: View {
    @Bindable var log: SetLog
    let units: Units

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: log.completed ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(log.completed ? .green : .secondary)
                .onTapGesture { log.completed.toggle() }

            Text(label).font(.caption.monospaced()).frame(width: 52, alignment: .leading)
                .foregroundStyle(log.isWarmup ? .secondary : .primary)

            if log.prescribedLoad > 0 {
                TextField("load", value: $log.actualLoad, format: .number)
                    .keyboardType(.decimalPad).frame(width: 56)
                Text(units.display.lowercased()).font(.caption).foregroundStyle(.secondary)
            } else {
                Text("BW").font(.caption).foregroundStyle(.secondary).frame(width: 56 + 28, alignment: .leading)
            }

            Text("×").foregroundStyle(.secondary)
            TextField("reps", value: $log.actualReps, format: .number)
                .keyboardType(.numberPad).frame(width: 38)

            Spacer()
            if !log.isWarmup {
                Picker("RIR", selection: $log.rir) {
                    ForEach([0.0, 1, 2, 3, 4, 5], id: \.self) { Text("\(Int($0))").tag($0) }
                }
                .pickerStyle(.menu).labelsHidden().frame(width: 56)
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private var label: String {
        if log.isWarmup { return "W\(log.setIndex + 1)" }
        switch log.specialSet {
        case .topSetBackoff: return "Top"
        case .backoff: return "Back"
        case .dropSet: return "Drop"
        case .myoReps: return "Myo"
        case .restPause: return "R-P"
        case .amrapFinisher: return "AMRAP"
        case .none: return "Set"
        }
    }
}
