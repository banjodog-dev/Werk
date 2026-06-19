import SwiftUI
import SwiftData

/// Read-only overview of the active programme: the block schedule and each day's prescriptions
/// with their current working state.
struct ProgrammeView: View {
    let programme: Programme

    var body: some View {
        NavigationStack {
            List {
                Section("Schedule") {
                    LabeledContent("Goal", value: programme.goal.display)
                    LabeledContent("Split", value: programme.splitType.display)
                    LabeledContent("Length", value: "\(programme.totalWeeks) weeks")
                    LabeledContent("Blocks", value: "\(programme.accumulationWeeks) build + 1 deload")
                }

                Section("Block structure") {
                    BlockTimeline(totalWeeks: programme.totalWeeks, accumulationWeeks: programme.accumulationWeeks)
                        .padding(.vertical, 4)
                }

                ForEach(programme.sortedDays) { day in
                    Section(day.name) {
                        ForEach(day.sortedPrescriptions) { p in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(p.exerciseName).font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text(Format.load(p.currentLoad, units: programme.units))
                                        .font(.subheadline.monospaced())
                                }
                                HStack(spacing: 6) {
                                    Text("\(p.sets)×\(Format.reps(min: p.repMin, max: p.repMax))")
                                    Text("·"); Text(Format.rir(p.currentRIR))
                                    if p.specialSet != .none { Text("·"); Text(p.specialSet.display) }
                                }
                                .font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .navigationTitle("Programme")
        }
    }
}

/// Compact week-by-week strip showing build weeks vs deloads.
private struct BlockTimeline: View {
    let totalWeeks: Int
    let accumulationWeeks: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(1...totalWeeks, id: \.self) { week in
                let pos = Periodization.position(week: week, accumulationWeeks: accumulationWeeks)
                VStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(pos.isDeload ? Color.orange : Color.accentColor)
                        .frame(height: pos.isDeload ? 14 : 14 + CGFloat(pos.accumulationWeek ?? 1) * 4)
                    Text("\(week)").font(.system(size: 8)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
