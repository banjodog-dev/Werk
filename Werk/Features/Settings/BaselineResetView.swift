import SwiftUI
import SwiftData

struct BaselineResetView: View {
    let programme: Programme
    var setupInput: TrainingInput? = nil
    var onConfirm: (([BaselineService.Suggestion]) throws -> Void)? = nil
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var suggestions: [BaselineService.Suggestion] = []
    @State private var adjustmentPercent = 0
    @State private var bodyweight: Double = 80
    @State private var error: String?

    private var adjustedSuggestions: [BaselineService.Suggestion] {
        BaselineService.adjusted(suggestions, percent: adjustmentPercent, bodyweight: bodyweight)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("A fresh starting point")
                        .font(.display(26, .regular)).foregroundStyle(Theme.text)
                    Text(onConfirm == nil
                         ? "Reset your training targets and start a new period for personal bests. Your workouts, weights and reps stay in History; earlier PR badges and record targets are cleared."
                         : "Start your new programme with fresh training targets and personal bests. Your workouts, weights and reps stay in History; earlier PR badges and record targets are cleared only when you confirm below.")
                        .foregroundStyle(Theme.secondaryText)
                    Text("These are starting suggestions. Recent typical sets inform the loads, with a little room to build. Where history is missing, we use your bodyweight, experience and exercise. Check the suggestions during your warm-up and follow the programme’s target effort.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText)
                    startingWeightsControl
                    ForEach(programme.allDays, id: \.dayIndex) { day in
                        daySection(day)
                    }
                    if let error { Text(error).foregroundStyle(.orange) }
                    Button(onConfirm == nil ? "Reset baseline & PRs" : "Start programme & reset") {
                        do {
                            if let onConfirm { try onConfirm(adjustedSuggestions) }
                            else { try BaselineService.apply(adjustedSuggestions, programme: programme, context: context) }
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                    .disabled(suggestions.isEmpty)
                    Text(onConfirm == nil
                         ? "The programme keeps its place. Progression starts from these loads; the first new workout establishes your new record baseline."
                         : "Your new programme starts from these loads. The first workout establishes your new record baseline. Cancel to return to setup without changing your programme or records.")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }.padding(20)
                .werkReadableWidth()
            }
            .background(Theme.background)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task {
                if let setupInput {
                    bodyweight = UnitConvert(stored: setupInput.units, display: programme.units).toDisplay(setupInput.bodyweight)
                } else if let profile = ((try? context.fetch(FetchDescriptor<TrainingProfile>())) ?? []).max(by: { $0.createdAt < $1.createdAt }) {
                    bodyweight = UnitConvert(stored: profile.units, display: programme.units).toDisplay(profile.bodyweight)
                } else {
                    bodyweight = UnitConvert(stored: .kg, display: programme.units).toDisplay(80)
                }
                suggestions = BaselineService.preview(programme: programme, context: context, setupInput: setupInput)
            }
        }
        .preferredColorScheme(Theme.colorScheme)
    }

    private var startingWeightsControl: some View {
        CardSection(title: "Starting weights") {
            HStack {
                Button { adjustmentPercent -= 5 } label: {
                    Image(systemName: "minus").frame(width: 28, height: 28)
                }
                .accessibilityLabel("Lighter")
                .accessibilityHint("Reduce all suggested starting weights by five percent")
                .disabled(adjustmentPercent <= -30 || suggestions.isEmpty)
                Spacer()
                Text(adjustmentPercent == 0 ? "Suggested" : "\(adjustmentPercent > 0 ? "+" : "")\(adjustmentPercent)%")
                    .font(.headline).monospacedDigit().foregroundStyle(Theme.text)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .accessibilityLabel(adjustmentPercent == 0 ? "Suggested starting weights" : "\(abs(adjustmentPercent)) percent \(adjustmentPercent < 0 ? "lighter" : "heavier") than suggested")
                Spacer()
                Button { adjustmentPercent += 5 } label: {
                    Image(systemName: "plus").frame(width: 28, height: 28)
                }
                .accessibilityLabel("Heavier")
                .accessibilityHint("Increase all suggested starting weights by five percent")
                .disabled(adjustmentPercent >= 30 || suggestions.isEmpty)
            }
            .buttonStyle(.bordered).tint(Theme.accent)
            Text("Adjusts the whole preview in 5% steps, rounded to available weight increments. Small weights may stay the same; assistance moves in the opposite direction.")
                .font(.caption).foregroundStyle(Theme.secondaryText)
            if adjustmentPercent != 0 {
                Button("Use suggested weights") { adjustmentPercent = 0 }
                    .font(.subheadline)
            }
        }
    }

    private func daySection(_ day: TrainingDay) -> some View {
        let items = adjustedSuggestions.filter { $0.prescription.day?.dayIndex == day.dayIndex }
        return CardSection(title: "\(day.name)") {
            ForEach(items) { item in suggestionRow(item) }
        }
    }

    private func suggestionRow(_ item: BaselineService.Suggestion) -> some View {
        let comparison = onConfirm == nil ? load(item.previousLoad, item) + " → " + load(item.load, item) : load(item.load, item)
        return VStack(alignment: .leading, spacing: 4) {
            Text(item.prescription.exerciseName).foregroundStyle(Theme.text)
            Text(comparison).font(.headline).monospacedDigit().foregroundStyle(Theme.accent)
            Text(item.reason).font(.caption).foregroundStyle(Theme.secondaryText)
        }.padding(.vertical, 4)
    }

    private func load(_ value: Double, _ item: BaselineService.Suggestion) -> String {
        let p = item.prescription
        let result = Format.load(value, units: programme.units, display: programme.units, increment: p.loadIncrement, mode: p.loadMode)
        return result + (p.unitCount > 1 ? " / hand" : "")
    }
}
