import SwiftUI
import SwiftData

/// Edit a live programme without regenerating it. Phase 1: the changes that preserve progression —
/// warm-ups, units (converts loads), bodyweight, length, block length, and session time
/// (adds/trims exercises). Goal, days/week and equipment changes are bigger and come later.
struct EditProgrammeView: View {
    @Bindable var programme: Programme
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var profiles: [TrainingProfile]

    @State private var includeWarmups: Bool
    @State private var units: Units
    @State private var bodyweight: Double
    @State private var sex: BiologicalSex = .male
    @State private var totalWeeks: Int
    @State private var accumulationWeeks: Int
    @State private var sessionMinutes: Int
    @State private var savedNote: String?
    @State private var reseedNote: String?

    private var profile: TrainingProfile? { profiles.first }

    init(programme: Programme) {
        self.programme = programme
        _includeWarmups = State(initialValue: programme.includeWarmups)
        _units = State(initialValue: programme.units)
        _totalWeeks = State(initialValue: programme.totalWeeks)
        _accumulationWeeks = State(initialValue: programme.accumulationWeeks)
        // Profile-backed values get their real defaults in .task once the query resolves.
        _bodyweight = State(initialValue: 80)
        _sessionMinutes = State(initialValue: 60)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Training") {
                    Stepper("Session: \(sessionMinutes) min", value: $sessionMinutes, in: 30...120, step: 15)
                    if let preview = resizePreview { resizeNote(preview) }
                    Toggle("Include warm-up sets", isOn: $includeWarmups)
                }

                Section("Schedule") {
                    Stepper("Length: \(totalWeeks) weeks", value: $totalWeeks, in: 4...24)
                    Stepper("Build weeks per block: \(accumulationWeeks)", value: $accumulationWeeks, in: 3...8)
                }

                Section("You") {
                    Picker("Units", selection: $units) {
                        ForEach(Units.allCases) { Text($0.display).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: units) { old, new in
                        guard old != new else { return }
                        bodyweight = ((bodyweight * (old == .kg ? 2.20462 : 1 / 2.20462)) * 10).rounded() / 10
                    }
                    Picker("Sex", selection: $sex) {
                        ForEach(BiologicalSex.allCases) { Text($0.display).tag($0) }
                    }.pickerStyle(.segmented)
                    HStack {
                        Text("Bodyweight")
                        Spacer()
                        TextField("", value: $bodyweight, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 70)
                        Text(units.display.lowercased()).foregroundStyle(.secondary)
                    }
                    if units != programme.units {
                        Text("Saving converts all your loads and history to \(units.display).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("Starting loads") {
                    Button("Recalculate starting loads") { reseed() }
                    if let reseedNote {
                        Text(reseedNote).font(.footnote).foregroundStyle(Theme.accent)
                    }
                    Text("Re-estimates every lift from your sex, bodyweight and experience using the strength model. Use this if week-1 weights were off. Lifts you've already logged keep progressing from your logged history.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Button("Save changes") { save() }
                    if let savedNote {
                        Text(savedNote).font(.footnote).foregroundStyle(Theme.accent)
                    }
                    Text("Changing your goal, days per week, or equipment needs a bigger rebuild — that's coming next.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Edit programme")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .task {
                bodyweight = profile?.bodyweight ?? 80
                sessionMinutes = profile?.sessionMinutes ?? 60
                sex = profile?.sex ?? .male
            }
        }
    }

    private var resizePreview: ProgrammeEditor.ResizeResult? {
        guard let profile, sessionMinutes != profile.sessionMinutes else { return nil }
        let r = ProgrammeEditor.resizePreview(programme: programme, profile: profile, newMinutes: sessionMinutes)
        return (r.added.isEmpty && r.removed.isEmpty) ? nil : r
    }

    @ViewBuilder private func resizeNote(_ r: ProgrammeEditor.ResizeResult) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if !r.added.isEmpty {
                Text("Adds per day: \(unique(r.added))").font(.caption).foregroundStyle(Theme.accent)
            }
            if !r.removed.isEmpty {
                Text("Removes per day: \(unique(r.removed))").font(.caption).foregroundStyle(.orange)
            }
            Text("Your other lifts keep their current loads.").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func unique(_ names: [String]) -> String {
        var seen = Set<String>(); var out: [String] = []
        for n in names where !seen.contains(n) { seen.insert(n); out.append(n) }
        return out.joined(separator: ", ")
    }

    private func save() {
        programme.includeWarmups = includeWarmups
        programme.totalWeeks = totalWeeks
        programme.accumulationWeeks = accumulationWeeks

        var notes: [String] = []
        if units != programme.units {
            ProgrammeEditor.convertUnits(programme: programme, to: units, profile: profile, context: context)
            notes.append("Converted to \(units.display).")
        }
        if let profile { profile.bodyweight = bodyweight; profile.sex = sex }

        if let profile, sessionMinutes != profile.sessionMinutes {
            let r = ProgrammeEditor.resizeSessions(programme: programme, profile: profile,
                                                   newMinutes: sessionMinutes, context: context)
            if !r.added.isEmpty { notes.append("Added \(unique(r.added)).") }
            if !r.removed.isEmpty { notes.append("Removed \(unique(r.removed)).") }
        }

        try? context.save()
        savedNote = notes.isEmpty ? "Saved." : notes.joined(separator: " ")
    }

    /// Persist the current sex/bodyweight (and units if changed) first, then re-seed every lift.
    private func reseed() {
        guard let profile else { reseedNote = "No profile to read."; return }
        if units != programme.units {
            ProgrammeEditor.convertUnits(programme: programme, to: units, profile: profile, context: context)
        }
        profile.bodyweight = bodyweight
        profile.sex = sex
        let n = ProgrammeEditor.reseedStartingLoads(programme: programme, profile: profile, context: context)
        reseedNote = "Recalculated \(n) lift\(n == 1 ? "" : "s") from the strength model."
    }
}
