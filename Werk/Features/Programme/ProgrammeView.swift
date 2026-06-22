import SwiftUI
import SwiftData

/// Read-only overview of the active programme: the block schedule and each day's prescriptions
/// with their current working state.
struct ProgrammeView: View {
    let programme: Programme
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    @State private var showEdit = false
    @State private var showSummary = false

    private var displayUnits: Units { resolvedDisplayUnits(programme.units, override: displayOverrideRaw) }

    var body: some View {
        WerkScreen(title: "Programme") {
            CardSection(title: "Schedule") {
                InfoRow(label: "Goal", value: programme.goal.display)
                InfoRow(label: "Split", value: programme.splitType.display)
                InfoRow(label: "Length", value: "\(programme.totalWeeks) weeks")
                InfoRow(label: "Blocks", value: "\(programme.accumulationWeeks) build + 1 deload")
            }

            Button { showSummary = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.subheadline.weight(.bold)).foregroundStyle(Theme.background)
                        .frame(width: 30, height: 30)
                        .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("How this was designed").font(.subheadline.weight(.medium)).foregroundStyle(.white)
                        Text("A plain-English overview of the logic behind your plan")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.secondaryText)
                }
                .padding(16).frame(maxWidth: .infinity).werkCard()
            }
            .buttonStyle(.plain)

            CardSection(title: "Block structure") {
                BlockTimeline(totalWeeks: programme.totalWeeks, accumulationWeeks: programme.accumulationWeeks)
                    .padding(.vertical, 2)
            }

            ForEach(programme.sortedDays) { day in
                VStack(alignment: .leading, spacing: 10) {
                    Text(day.name).font(.serif(24)).foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(day.sortedPrescriptions.filter { !$0.oneOff }.enumerated()), id: \.element.id) { index, p in
                            if index > 0 { Keyline(color: .white, maxOpacity: 0.08).padding(.vertical, 10) }
                            prescriptionRow(p)
                        }
                    }
                    .padding(16)
                    .werkCard()
                }
            }
        } trailing: {
            Button { showEdit = true } label: {
                Image(systemName: "slider.horizontal.3")
            }
        }
        .sheet(isPresented: $showEdit) { EditProgrammeView(programme: programme) }
        .sheet(isPresented: $showSummary) { ProgrammeSummaryView(programme: programme) }
    }

    private func prescriptionRow(_ p: ExercisePrescription) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(p.exerciseName).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                Spacer()
                Text(Format.load(p.currentLoad, units: programme.units, display: displayUnits, increment: p.loadIncrement, mode: p.loadMode))
                    .font(.subheadline.monospaced()).foregroundStyle(Theme.accentGradient)
            }
            HStack(spacing: 6) {
                Text("\(p.sets)×\(Format.reps(min: p.repMin, max: p.repMax))")
                Text("·"); Text(Format.rir(p.currentRIR))
                if p.specialSet != .none { Text("·"); Text(p.specialSet.display) }
            }
            .font(.caption).foregroundStyle(Theme.secondaryText)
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
                VStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(pos.isDeload ? AnyShapeStyle(Color.orange) : AnyShapeStyle(Theme.accentGradient))
                        .frame(height: pos.isDeload ? 14 : 14 + CGFloat(pos.accumulationWeek ?? 1) * 4)
                    Text("\(week)").font(.system(size: 8)).foregroundStyle(Theme.secondaryText)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
