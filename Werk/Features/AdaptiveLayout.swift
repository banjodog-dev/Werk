import SwiftUI

/// Width rules and deterministic masonry geometry, independent of view isolation.
enum WerkLayout {
    /// A native vertical rail in compact width is the outer-display layout.
    /// Inner display layouts (including book/chair) use regular width.
    nonisolated static func usesOuterRestRail(compactWidth: Bool, hasVerticalBar: Bool) -> Bool {
        compactWidth && hasVerticalBar
    }

    /// Collapsed card transform, using global frames from separate content/toolbar hosts.
    nonisolated static func restRailTransform(card: CGRect, pill: CGRect) -> (scale: CGSize, offset: CGSize) {
        guard !card.isEmpty, !pill.isEmpty else {
            return (CGSize(width: 1, height: 1), .zero)
        }
        return (
            CGSize(width: max(0.01, pill.width / card.width), height: max(0.01, pill.height / card.height)),
            CGSize(width: pill.midX - card.midX, height: pill.midY - card.midY)
        )
    }

    /// Fade the card before it reaches the rail item.
    nonisolated static func restRailGenie(card: CGRect, pill: CGRect, progress: Double) -> (scale: CGSize, offset: CGSize, opacity: Double) {
        let p = min(1, max(0, progress))
        let target = restRailTransform(card: card, pill: pill)
        let fraction = CGFloat(p)
        return (
            CGSize(width: target.scale.width + (1 - target.scale.width) * fraction,
                   height: target.scale.height + (1 - target.scale.height) * fraction),
            CGSize(width: target.offset.width * (1 - fraction),
                   height: target.offset.height * (1 - fraction)),
            min(1, p / 0.35)
        )
    }

    nonisolated static let readableWidth: CGFloat = 680
    nonisolated static let twoColumnMinWidth: CGFloat = 760
    nonisolated static let maxTwoColumnWidth: CGFloat = 1100

    nonisolated static func columnCount(forContainerWidth w: CGFloat) -> Int {
        w >= twoColumnMinWidth ? 2 : 1
    }

    enum SessionArrangement: Equatable {
        case singleColumn
        case splitHorizontal   // iOS 27.1+ ArrangementView, landscape (width > height)
        case splitStack        // HStack of two panes
    }

    /// Never enter a two-pane path until the container has a real, finite size: the first layout
    /// pass reports 0x0, and proposing a zero width to the panes (or ArrangementView) is unsafe.
    nonisolated static func sessionArrangement(width: CGFloat, height: CGFloat,
                                               supportsArrangementView: Bool) -> SessionArrangement {
        guard width.isFinite, height.isFinite, width > 0, height > 0,
              columnCount(forContainerWidth: width) == 2 else { return .singleColumn }
        return supportsArrangementView && width > height ? .splitHorizontal : .splitStack
    }

    nonisolated static func horizontalPadding(forContainerWidth w: CGFloat) -> CGFloat {
        w >= 600 ? 28 : 20
    }

    /// Column ends include trailing spacing; spanning items synchronize every column.
    /// Missing fullWidth flags are treated as false. Column nil means spanning.
    nonisolated static func masonryPlacement(
        heights: [CGFloat], fullWidth: [Bool], columns: Int, spacing: CGFloat
    ) -> [(column: Int?, y: CGFloat)] {
        var ends = Array(repeating: CGFloat.zero, count: max(1, columns))
        return heights.enumerated().map { (index: Int, height: CGFloat) -> (column: Int?, y: CGFloat) in
            if ends.count == 1 || (index < fullWidth.count && fullWidth[index]) {
                let y = ends.max() ?? 0
                ends = Array(repeating: y + height + spacing, count: ends.count)
                return (column: nil, y: y)
            }
            let column = ends.indices.min { ends[$0] < ends[$1] } ?? 0
            let y = ends[column]
            ends[column] = y + height + spacing
            return (column: column, y: y)
        }
    }

    /// Total occupied height, excluding trailing spacing (zero for no items).
    nonisolated static func masonryHeight(
        heights: [CGFloat], fullWidth: [Bool], columns: Int, spacing: CGFloat
    ) -> CGFloat {
        let placements = masonryPlacement(heights: heights, fullWidth: fullWidth,
                                          columns: columns, spacing: spacing)
        return zip(placements, heights).map { $0.0.y + $0.1 }.max() ?? 0
    }
}

struct WerkFullWidthKey: LayoutValueKey {
    static let defaultValue = false
}

extension View {
    func werkFullWidth(_ on: Bool = true) -> some View {
        layoutValue(key: WerkFullWidthKey.self, value: on)
    }

    func werkReadableWidth(_ maxWidth: CGFloat = WerkLayout.readableWidth) -> some View {
        modifier(ReadableContent(maxWidth: maxWidth))
    }
}

struct ReadableContent: ViewModifier {
    var maxWidth: CGFloat = WerkLayout.readableWidth

    func body(content: Content) -> some View {
        content.frame(maxWidth: maxWidth).frame(maxWidth: .infinity)
    }
}

/// Container size that ignores layout only while the scene is in the background. A backgrounded scene
/// can be laid out again at other sizes for app-switcher snapshots (e.g. the Duo inner display at 669pt
/// portrait as well as 951pt landscape). Following those flips Today between its one- and two-pane
/// layouts, which rebuilds the workout list at the top. Sizes in .active and .inactive apply at once:
/// at launch the real size can arrive during a brief .inactive after a bogus tiny one, and on return
/// (background → inactive → active) the real size may arrive during .inactive. A size reported while
/// backgrounded is applied after leaving the background only if it still differs, i.e. a real rotation
/// or fold while away.
struct ActiveSceneSize: ViewModifier {
    @Binding var size: CGSize
    let label: String
    @Environment(\.scenePhase) private var scenePhase
    @State private var held: CGSize?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { new in
                // Ignore unmeasured/invalid passes. The first real size is taken in any phase.
                guard new.width.isFinite, new.height.isFinite, new.width > 0, new.height > 0 else { return }
                if scenePhase != .background || size == .zero {
                    held = nil
                    apply(new)
                } else if new != size {
                    held = new
                    LifecycleLog.log("\(label) held \(Self.text(new)), kept \(Self.text(size)) (\(scenePhase))")
                } else {
                    held = nil
                }
            }
            // Apply a held size a beat after leaving the background, so a real size arriving on the way
            // back (the snapshot size being undone) lands first and clears it.
            .task(id: scenePhase) {
                guard scenePhase != .background, held != nil else { return }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let pending = held else { return }
                held = nil
                apply(pending)
            }
    }

    private func apply(_ new: CGSize) {
        guard new != size else { return }
        LifecycleLog.log("\(label) size \(Self.text(size)) → \(Self.text(new)) (\(scenePhase))")
        size = new
    }

    private static func text(_ size: CGSize) -> String { "\(Int(size.width))x\(Int(size.height))" }
}

struct WerkColumns: Layout {
    var columns: Int
    var spacing: CGFloat

    private func geometry(width proposedWidth: CGFloat?, subviews: Subviews)
        -> (width: CGFloat, columns: Int, heights: [CGFloat], fullWidth: [Bool]) {
        let finiteWidth = proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
        let count = finiteWidth == nil ? 1 : max(1, columns)
        let width = finiteWidth ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let flags: [Bool] = subviews.map { $0[WerkFullWidthKey.self] }
        let heights: [CGFloat] = subviews.enumerated().map { (index: Int, view: LayoutSubview) -> CGFloat in
            let itemWidth = count == 1 || flags[index]
                ? width : max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
            return view.sizeThatFits(ProposedViewSize(width: itemWidth, height: nil)).height
        }
        return (width, count, heights, flags)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let g = geometry(width: proposal.width, subviews: subviews)
        return CGSize(width: g.width, height: WerkLayout.masonryHeight(
            heights: g.heights, fullWidth: g.fullWidth, columns: g.columns, spacing: spacing))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // Retain the single-column fallback used during measurement for unspecified proposals.
        let g = geometry(width: proposal.width, subviews: subviews)
        let placements = WerkLayout.masonryPlacement(heights: g.heights, fullWidth: g.fullWidth,
                                                     columns: g.columns, spacing: spacing)
        let columnWidth = max(0, (g.width - spacing * CGFloat(g.columns - 1)) / CGFloat(g.columns))
        for (index, view) in subviews.enumerated() {
            let item = placements[index]
            let x = item.column.map { CGFloat($0) * (columnWidth + spacing) } ?? 0
            view.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + item.y), anchor: .topLeading,
                       proposal: ProposedViewSize(width: item.column == nil ? g.width : columnWidth,
                                                  height: g.heights[index]))
        }
    }
}

private struct OuterRestRailKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var werkOuterRestRail: Bool {
        get { self[OuterRestRailKey.self] }
        set { self[OuterRestRailKey.self] = newValue }
    }
}

/// Read the system bar axis outside SessionScroll so every pane shares the same decision.
struct OuterRestRailEnvironment: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.modifier(VerticalRestRailEnvironment())
        } else {
            content
        }
    }
}

@available(iOS 27.1, *)
private struct VerticalRestRailEnvironment: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.toolbarVerticalEdge) private var edge

    func body(content: Content) -> some View {
        content.environment(\.werkOuterRestRail, WerkLayout.usesOuterRestRail(
            compactWidth: sizeClass == .compact, hasVerticalBar: edge != nil))
    }
}
