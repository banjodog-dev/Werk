import SwiftUI

// Mock Dynamic Island chrome around the REAL compact / minimal views (`IslandCompactLeading`,
// `IslandCompactTrailing`, `IslandMinimal` — the same builders `RestLiveActivity`'s
// ActivityConfiguration uses), so the island can be checked without a device in every state and on
// both island shapes: the horizontal iPhone island and the iPhone Duo cover's vertical pill.
// Always compiled (no #if DEBUG) so it can't drift out of sync with the views it hosts.
// Note: these render as ordinary SwiftUI, not through the widget renderer, so system-drawn parts
// (the circular ProgressView in particular) can look slightly different from the device.

/// Compact presentation in island chrome.
/// Horizontal: ~44 pt tall, ~52 pt leading | 120×36 sensor bump | ~52 pt trailing.
/// Vertical (Duo cover): ~44 pt wide, ~48 pt leading on top | ~36 pt bump | ~48 pt trailing below.
struct IslandCompactPreview: View {
    let axis: Axis
    let state: RestActivityAttributes.ContentState
    let attributes: RestActivityAttributes

    var body: some View {
        Group {
            switch axis {
            case .horizontal:
                HStack(spacing: 0) {
                    IslandCompactLeading(state: state, attributes: attributes)
                        .frame(width: 52, height: 44)
                    IslandSensorBump(axis: .horizontal)
                        .frame(width: 120, height: 36)
                    IslandCompactTrailing(state: state, attributes: attributes)
                        .frame(width: 52, height: 44)
                }
                .padding(.horizontal, 4)
            case .vertical:
                VStack(spacing: 0) {
                    IslandCompactLeading(state: state, attributes: attributes)
                        .frame(width: 44, height: 48)
                    IslandSensorBump(axis: .vertical)
                        .frame(width: 36, height: 36)
                    IslandCompactTrailing(state: state, attributes: attributes)
                        .frame(width: 44, height: 48)
                }
                .padding(.vertical, 4)
            }
        }
        .background(Capsule().fill(.black))
        .environment(\.colorScheme, .dark) // the island is always dark
    }
}

/// Minimal presentation in a ~44 pt circular island.
struct IslandMinimalPreview: View {
    let state: RestActivityAttributes.ContentState
    let attributes: RestActivityAttributes

    var body: some View {
        IslandMinimal(state: state, attributes: attributes)
            .frame(width: 44, height: 44)
            .background(Circle().fill(.black))
            .environment(\.colorScheme, .dark)
    }
}

/// The camera / sensor cutout, drawn just off-black so the regions either side of it read clearly.
private struct IslandSensorBump: View {
    let axis: Axis

    var body: some View {
        Capsule()
            .fill(Color(white: 0.07))
            .overlay(alignment: axis == .horizontal ? .trailing : .center) {
                Circle()
                    .fill(Color(white: 0.13))
                    .frame(width: 14, height: 14)
                    .padding(axis == .horizontal ? 11 : 0)
            }
    }
}

/// Every state, each as horizontal compact, vertical compact and minimal, on a soft gradient.
struct IslandPreviewBoard: View {
    var body: some View {
        let now = Date()
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(IslandPreviewSample.all(now: now)) { sample in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(sample.title)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.black.opacity(0.55))
                        HStack(alignment: .center, spacing: 14) {
                            IslandCompactPreview(axis: .horizontal, state: sample.state, attributes: sample.attributes)
                            IslandCompactPreview(axis: .vertical, state: sample.state, attributes: sample.attributes)
                            IslandMinimalPreview(state: sample.state, attributes: sample.attributes)
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(
            LinearGradient(colors: [Color(red: 0.95, green: 0.96, blue: 0.98),
                                    Color(red: 0.86, green: 0.91, blue: 0.95)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
        )
    }
}

/// One labelled board row, built with the same `ContentState` transitions the app uses.
struct IslandPreviewSample: Identifiable {
    let title: String
    let state: RestActivityAttributes.ContentState
    let attributes: RestActivityAttributes
    var id: String { title }

    /// The workout clock reads ~17:23 in every row.
    static let elapsed: TimeInterval = 17 * 60 + 23

    static func all(now: Date = Date()) -> [IslandPreviewSample] {
        let attributes = RestActivityAttributes(startedAt: now.addingTimeInterval(-elapsed), dayName: "Push A")

        func working() -> RestActivityAttributes.ContentState {
            var s = RestActivityAttributes.ContentState()
            s.exercise = "Bench Press"
            s.setLabel = "Set 3 of 4"
            s.elapsedStart = now.addingTimeInterval(-elapsed)
            return s
        }
        // Ends half a second short of a whole number, so a timer that rounds up reads exactly
        // `seconds` (e.g. "9:59", not "10:00").
        func resting(_ seconds: TimeInterval, total: Int) -> RestActivityAttributes.ContentState {
            var s = working()
            s.restID = "preview"
            s.beginRest(end: now.addingTimeInterval(seconds - 0.5), total: total,
                        restExercise: "Bench Press", nextSet: "Bench Press · 60 kg × 8",
                        workingExercise: "Bench Press", workingSetLabel: "Set 3 of 4")
            return s
        }
        var go = resting(1, total: 90)
        go.enterGo(until: now.addingTimeInterval(RestActivityAttributes.ContentState.goDuration))
        var paused = working()
        paused.pausedAt = now

        return [
            IslandPreviewSample(title: "Rest · ~17s", state: resting(17, total: 90), attributes: attributes),
            IslandPreviewSample(title: "Rest · 1:24", state: resting(84, total: 120), attributes: attributes),
            IslandPreviewSample(title: "Rest · 9:59", state: resting(599, total: 600), attributes: attributes),
            IslandPreviewSample(title: "Go", state: go, attributes: attributes),
            IslandPreviewSample(title: "Working · ~17:23", state: working(), attributes: attributes),
            IslandPreviewSample(title: "Paused · 17:23", state: paused, attributes: attributes),
        ]
    }
}

#Preview("Dynamic Island — compact & minimal") {
    IslandPreviewBoard()
}
