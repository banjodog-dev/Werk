import SwiftUI
import SwiftData
import UIKit

/// Snapshot the whole slot (including any replaced lifts). Moving its leading edge past
/// half a neighbour shifts that neighbour into the gap, even for very different heights.
struct ExerciseDrag {
    let sequence: [Int]
    let heights: [Int: CGFloat]
    let source: Int
    private(set) var destination: Int

    init?(order: Int, sequence: [Int], heights: [Int: CGFloat]) {
        guard let source = sequence.firstIndex(of: order), sequence.count > 1,
              sequence.allSatisfy({ (heights[$0] ?? 0) > 0 }) else { return nil }
        self.sequence = sequence
        self.heights = heights
        self.source = source
        destination = source
    }

    var order: Int { sequence[source] }

    mutating func update(translation: CGFloat) {
        let step = translation < 0 ? -1 : 1
        var distance = abs(translation)
        destination = source
        while sequence.indices.contains(destination + step) {
            let height = heights[sequence[destination + step], default: 0]
            guard distance > height / 2 else { break }
            destination += step
            distance -= height
        }
    }

    func shift(for slot: Int) -> CGFloat {
        guard let position = sequence.firstIndex(of: slot) else { return 0 }
        let height = heights[order, default: 0]
        if source < position && position <= destination { return -height }
        if destination <= position && position < source { return height }
        return 0
    }
}

@MainActor @Observable
final class ExerciseReorder {
    @ObservationIgnored var heights: [Int: CGFloat] = [:]
    @ObservationIgnored private var startY: CGFloat = 0
    @ObservationIgnored private let selection = UISelectionFeedbackGenerator()
    private var drag: ExerciseDrag?
    private var translation: CGFloat = 0

    var lifted: Int? { drag?.order }

    func offset(for order: Int) -> CGFloat {
        guard let drag else { return 0 }
        return drag.order == order ? translation : drag.shift(for: order)
    }

    func begin(order: Int, in session: WorkoutSession, y: CGFloat) {
        guard session.canReorderExercises, drag == nil,
              let snapshot = ExerciseDrag(order: order, sequence: session.exerciseSequence,
                                          heights: heights) else { return }
        let impact = UIImpactFeedbackGenerator(style: .medium)
        impact.prepare()
        startY = y
        withAnimation(.spring(duration: 0.22)) { drag = snapshot }
        impact.impactOccurred()
        selection.prepare()
    }

    func update(order: Int, y: CGFloat) {
        guard var snapshot = drag, snapshot.order == order else { return }
        // Only the lifted slot observes translation. Leave its gesture and the list anchored
        // in place until drop, and animate the other slots only when a boundary is crossed.
        translation = y - startY
        let previous = snapshot.destination
        snapshot.update(translation: translation)
        guard snapshot.destination != previous else { return }
        withAnimation(.spring(duration: 0.28, bounce: 0.12)) { drag = snapshot }
        selection.selectionChanged()
        selection.prepare()
    }

    func finish(order: Int, in session: WorkoutSession) {
        guard let drag, drag.order == order else { return }
        guard session.canReorderExercises, session.exerciseSequence == drag.sequence else {
            cancel()
            return
        }
        withAnimation(.spring(duration: 0.28, bounce: 0.1)) {
            self.drag = nil
            translation = 0
            session.moveExercise(from: drag.source, to: drag.destination)
        }
        try? session.modelContext?.save()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func cancel() {
        guard drag != nil else { return }
        withAnimation(.spring(duration: 0.24)) {
            drag = nil
            translation = 0
        }
    }

    func move(order: Int, by delta: Int, in session: WorkoutSession) {
        guard drag == nil, let source = session.exerciseSequence.firstIndex(of: order) else { return }
        let moved = withAnimation(.spring(duration: 0.28)) {
            session.moveExercise(from: source, to: source + delta)
        }
        if moved {
            try? session.modelContext?.save()
            selection.selectionChanged()
        }
    }
}

struct ExerciseSlotMotion: ViewModifier {
    let order: Int
    let reorder: ExerciseReorder

    func body(content: Content) -> some View {
        let lifted = reorder.lifted == order
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                reorder.heights[order] = height
            }
            .background {
                if lifted {
                    RoundedRectangle(cornerRadius: 18)
                        .fill(Theme.card)
                        .shadow(color: Theme.palette.inset.opacity(0.35), radius: 14, y: 6)
                        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.copper.opacity(0.65)))
                        .padding(.bottom, 12)
                }
            }
            .scaleEffect(lifted ? 1.02 : 1)
            .offset(y: reorder.offset(for: order))
            .zIndex(lifted ? 1 : 0)
    }
}

struct ExerciseHandle: View {
    let name: String
    let expanded: Bool
    let order: Int
    let session: WorkoutSession
    let reorder: ExerciseReorder
    let toggle: () -> Void

    var body: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.secondaryText)
            .rotationEffect(.degrees(expanded ? 180 : 0))
            .frame(width: 30, height: 30)
            .background(Theme.secondaryText.opacity(0.07), in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .overlay { ExerciseHandleTouches(handle: self) }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(expanded ? "Collapse \(name)" : "Expand \(name)")
            .accessibilityHint("Tap to expand or collapse. Touch and hold, then drag to reorder.")
            .accessibilityAction { toggle() }
            .accessibilityAction(named: "Move up") { reorder.move(order: order, by: -1, in: session) }
            .accessibilityAction(named: "Move down") { reorder.move(order: order, by: 1, in: session) }
            // Fit the 44pt target into 28pt of layout using the header gap and card padding.
            .padding(.leading, -2)
            .padding(.trailing, -14)
    }
}

/// A quick pan wins over the stationary hold and goes to the enclosing scroll view.
/// Window coordinates stay fixed while the handle itself is moving under the finger.
private struct ExerciseHandleTouches: UIViewRepresentable {
    let handle: ExerciseHandle

    func makeCoordinator() -> Coordinator { Coordinator(handle: handle) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hold(_:)))
        hold.minimumPressDuration = 0.25
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap))
        tap.require(toFail: hold)
        view.addGestureRecognizer(hold)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.handle = handle
        view.isUserInteractionEnabled = context.environment.isEnabled
    }

    @MainActor final class Coordinator: NSObject {
        var handle: ExerciseHandle
        init(handle: ExerciseHandle) { self.handle = handle }

        @objc func tap() { handle.toggle() }

        @objc func hold(_ gesture: UILongPressGestureRecognizer) {
            let y = gesture.location(in: nil).y
            let reorder = handle.reorder
            switch gesture.state {
            case .began: reorder.begin(order: handle.order, in: handle.session, y: y)
            case .changed: reorder.update(order: handle.order, y: y)
            case .ended: reorder.finish(order: handle.order, in: handle.session)
            case .cancelled, .failed:
                if reorder.lifted == handle.order { reorder.cancel() }
            default: break
            }
        }
    }
}
