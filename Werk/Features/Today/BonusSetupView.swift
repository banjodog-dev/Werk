import SwiftUI

/// Leaving both inputs empty requests the standard shorter full-body session.
struct BonusSetupView: View {
    let underTrained: Set<Muscle>
    let onGenerate: (BonusRequest) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @State private var request = BonusRequest()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("What do you want to work?")
                        .font(.title2.bold()).tracking(-0.8)
                        .accessibilityAddTraits(.isHeader)
                    MuscleChipLayout {
                        ForEach(Muscle.allCases) { muscle in
                            chip(muscle)
                        }
                    }
                    if !underTrained.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            dot
                            Text("Low in your programme — never a main focus on your training days.")
                                .font(.footnote).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text("Anything else?").font(.headline)
                            Text("(optional)").font(.subheadline).foregroundStyle(Theme.secondaryText)
                        }
                        TextField("e.g. calf raises and some glute work", text: $request.prompt, axis: .vertical)
                            .accessibilityLabel("Anything else? (optional)")
                            .textFieldStyle(.plain).lineLimit(1...4)
                            .padding(.horizontal, 13).padding(.vertical, 12)
                            .frame(minHeight: 50)
                            .overlay(RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(Theme.hairline, lineWidth: 1 / displayScale))
                        Text(request.isEmpty
                             ? "Nothing picked? You'll get the usual shorter full-body session."
                             : "A short session for what you picked. Your programme stays the same.")
                            .font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                }
                .padding(.top, 12).padding(.horizontal, 20)
                .werkReadableWidth()
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button {
                    onGenerate(request)
                    dismiss()
                } label: {
                    HStack {
                        Text("Generate bonus session").font(.headline)
                        Spacer()
                        Image(systemName: "arrow.right").font(.title3.weight(.semibold))
                    }
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .foregroundStyle(Theme.inkForeground)
                    .background(Theme.ink, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(WerkPressStyle())
                .padding(.horizontal, 20).padding(.vertical, 10)
                .werkReadableWidth()
                .background(Theme.background)
            }
            .foregroundStyle(Theme.text)
            .navigationTitle("Bonus workout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Text("Cancel").font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14).frame(minHeight: 38)
                            .werkGlassPill(interactive: true)
                    }
                    .buttonStyle(.plain)
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
        .tint(Theme.ink)
        .presentationBackground { Theme.background.opacity(0.9).background(.thinMaterial) }
        .presentationDragIndicator(.visible)
        .presentationDetents([.height(650), .large])
    }

    private var dot: some View {
        Image(systemName: "circle.fill").font(.system(size: 6))
            .foregroundStyle(Theme.vermilion)
            .accessibilityHidden(true)
    }

    private func chip(_ muscle: Muscle) -> some View {
        let selected = request.muscles.contains(muscle)
        let flagged = underTrained.contains(muscle)
        return Button {
            if selected { request.muscles.remove(muscle) }
            else { request.muscles.insert(muscle) }
        } label: {
            HStack(spacing: 5) {
                if flagged { dot }
                Text(muscle.display).font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 13).padding(.vertical, 9)
            .frame(minHeight: 38)
            .foregroundStyle(selected ? Theme.inkForeground : Theme.text)
            .background(selected ? Theme.ink : Theme.background, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? .clear : Theme.hairline, lineWidth: 1 / displayScale))
            .contentShape(Capsule())
        }
        .buttonStyle(WerkPressStyle())
        .accessibilityValue(flagged ? "Low in your programme" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Wrap at the measured label widths so long muscle names and larger type get the room they need.
private struct MuscleChipLayout: Layout {
    private func frames(width: CGFloat?, subviews: Subviews) -> [CGRect] {
        let limit = width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, bottom: CGFloat = 0
        return subviews.map { chip in
            let size = chip.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0 && x + size.width > limit {
                x = 0
                y = bottom + 8
            }
            let frame = CGRect(x: x, y: y, width: size.width, height: size.height)
            x = frame.maxX + 7
            bottom = max(bottom, frame.maxY)
            return frame
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = frames(width: proposal.width, subviews: subviews)
        return CGSize(width: rows.map(\.maxX).max() ?? 0, height: rows.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (chip, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
            chip.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}
