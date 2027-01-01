import Foundation

// ViewThatFits, HSplitView and VSplitView: containers that choose among, or
// divide space between, the items of their content.

// MARK: - ViewThatFits

/// The node of a `ViewThatFits`.
///
/// Each item of the content is a candidate. For a proposal, the first
/// candidate whose ideal size fits along the constrained axes is shown: its
/// ideal length along each of those axes, measured with the proposal's other
/// dimension, is no more than the proposal (an axis with no proposal
/// constrains nothing). When none fits, the last is shown. That is Apple's
/// documented rule. The choice depends only on the proposal, so measuring
/// stays a pure function of it.
///
/// Every candidate keeps its node; only the one shown is placed, and the
/// others are left out (`_ViewNode.isLeftOut`), as they all are until the
/// first layout chooses.
@MainActor
internal final class _ViewThatFitsNode<Content: View>: _ViewNode {
    private var content: _ViewNode?
    private var axes: Axis.Set = [.horizontal, .vertical]
    /// The index among the content's items of the candidate placed last.
    private(set) var shownIndex: Int?
    /// The layout stamp for which the nodes of the candidates were last told
    /// which of them is shown, and that one's index.
    private var told: (stamp: Int, index: Int)?

    override var children: [_ViewNode] { content.map { [$0] } ?? [] }
    override var passesOnItsValue: Bool { true }

    override init() {
        super.init()
        showChoosingAmongChildren()
    }

    override func update(_ view: any View) {
        guard let fitting = view as? ViewThatFits<Content> else { return }
        // It chooses among its candidates along its axes.
        keepsLayout = content != nil && axes == fitting._axes
        axes = fitting._axes
        content = reconcile(content, with: fitting._content, environment: environment)
        // Never laid out: the first candidate is the item or the label.
        if environment._isMenuContent { showOnly(0) }
    }

    /// The candidates are left out with the view. When it is shown again,
    /// its next layout chooses.
    override func leaveOutContent(_ leavesOut: Bool) {
        told = nil
        showChoosingAmongChildren()
        if leavesOut { super.leaveOutContent(true) }
    }

    /// Shows the candidate at `index` and leaves out the others.
    private func showOnly(_ index: Int) {
        guard let content, told?.stamp != layoutStamp || told?.index != index else { return }
        told = (layoutStamp, index)
        _ = tell(content, whoseItemsStartAt: 0, shown: index)
    }

    /// Tells `node` which of its items, counted among all the candidates, is
    /// shown, and returns how many it has. A node with one item is that
    /// candidate, modifiers included. One with several gives its container
    /// the items of its children in order, whether it only gives structure
    /// or is a modifier of a group, and the children are told one by one.
    private func tell(_ node: _ViewNode, whoseItemsStartAt first: Int, shown: Int) -> Int {
        var items: [any _LayoutItem] = []
        node.appendItems(to: &items)
        let end = first + items.count
        guard (first..<end).contains(shown) else {
            node.leaveOut(true)
            return items.count
        }
        guard items.count > 1 else {
            node.leaveOut(false)
            return items.count
        }
        node.showChoosingAmongChildren()
        var next = first
        for child in node.children {
            // What is left over is the modifier's own: a background, say.
            if next < end { next += tell(child, whoseItemsStartAt: next, shown: shown) } else { child.leaveOut(false) }
        }
        return items.count
    }

    private func candidates() -> [any _LayoutItem] {
        var items: [any _LayoutItem] = []
        content?.appendItems(to: &items)
        for item in items { item.stackOrientation = stackOrientation }
        return items
    }

    private func choice(among candidates: [any _LayoutItem], for proposal: ProposedViewSize) -> Int? {
        guard !candidates.isEmpty else { return nil }
        let horizontal = axes.contains(.horizontal), vertical = axes.contains(.vertical)
        let ideal = ProposedViewSize(width: horizontal ? nil : proposal.width, height: vertical ? nil : proposal.height)
        func fits(_ length: CGFloat, _ offered: CGFloat?) -> Bool {
            guard let offered else { return true }
            return length <= offered
        }
        for (index, candidate) in candidates.enumerated() {
            let size = candidate.sizeThatFits(ideal)
            if (!horizontal || fits(size.width, proposal.width)) && (!vertical || fits(size.height, proposal.height)) {
                return index
            }
        }
        return candidates.count - 1
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        let candidates = candidates()
        guard let index = choice(among: candidates, for: proposal) else { return .zero }
        return candidates[index].sizeThatFits(proposal)
    }

    override func place(at origin: CGPoint, size: CGSize) {
        super.place(at: origin, size: size)
        let candidates = candidates()
        let proposal = ProposedViewSize(size)
        shownIndex = choice(among: candidates, for: proposal)
        guard let shownIndex else { return }
        showOnly(shownIndex)
        let shown = candidates[shownIndex]
        let shownSize = shown.sizeThatFits(proposal)
        shown.place(at: _alignedOrigin(of: shownSize, in: CGRect(origin: origin, size: size), alignment: .center),
                    size: shownSize)
    }

    override var debugName: String { "ViewThatFits" }
}

extension ViewThatFits {
    @MainActor func _makeNode() -> _ViewNode { _ViewThatFitsNode<Content>() }
}

// MARK: - Split views

/// The node of an `HSplitView` or a `VSplitView`: the items of its content
/// are panes, side by side along its axis, with a divider between each two.
///
/// Assumed where Apple says nothing:
/// - The split view takes all the space it is offered, as the AppKit split
///   view behind it does, and its ideal size (for a missing proposal) is its
///   panes' ideal sizes.
/// - A divider is 1 point thick: the thin divider of AppKit's split view.
/// - Panes start at their ideal lengths, kept within their minimum and
///   maximum. Space left over, or missing, is shared equally among the panes
///   that can still grow, or shrink, within their limits. When the split
///   view's length changes later, the change is shared the same way, and
///   panes otherwise keep their lengths. (AppKit's own default resizes
///   proportionally; SwiftUI's choice is not documented.)
/// - Each pane is offered its slot and centred in it.
///
/// The pane lengths, and so the divider positions, are kept on the node. Its
/// stand-in, an `NSSplitView` (StandIns.swift), moves a divider with
/// `moveDivider(_:to:)` when the user or the app moves its own.
@MainActor
internal final class _SplitViewNode: _ViewNode {
    let axis: Axis
    private let read: (any View) -> (any View)?
    private var content: _ViewNode?
    /// The length of each pane along the axis, from the last layout.
    private(set) var paneLengths: [CGFloat] = []
    /// The least and greatest length of each pane, from the last layout.
    private var limits: [(minimum: CGFloat, maximum: CGFloat)] = []

    static let dividerThickness: CGFloat = 1

    init(axis: Axis, read: @escaping (any View) -> (any View)?) {
        self.axis = axis
        self.read = read
    }

    override var children: [_ViewNode] { content.map { [$0] } ?? [] }
    override var passesOnItsValue: Bool { true }

    override func update(_ view: any View) {
        guard let contentView = read(view) else { return }
        content = reconcile(content, with: contentView, environment: environment)
        // Its axis is fixed, and its size follows its panes.
        keepsLayout = true
    }

    /// The leading (or top) edge of each divider, from the split view's
    /// origin along its axis.
    var dividerPositions: [CGFloat] {
        var positions: [CGFloat] = []
        var position: CGFloat = 0
        for length in paneLengths.dropLast() {
            position += length
            positions.append(position)
            position += Self.dividerThickness
        }
        return positions
    }

    /// Moves the divider after pane `index` so that its leading (or top) edge
    /// is at `position`. Only the two panes beside it change, and neither
    /// leaves its limits. Takes effect at the next layout, which this schedules.
    func moveDivider(_ index: Int, to position: CGFloat) {
        guard index >= 0, index + 1 < paneLengths.count, index + 1 < limits.count else { return }
        let start = paneLengths[..<index].reduce(0, +) + Self.dividerThickness * CGFloat(index)
        let pair = paneLengths[index] + paneLengths[index + 1]
        let lowest = max(limits[index].minimum, pair - limits[index + 1].maximum)
        let highest = min(limits[index].maximum, pair - limits[index + 1].minimum)
        let first = min(max(position - start, lowest), max(lowest, highest))
        paneLengths[index] = first
        paneLengths[index + 1] = pair - first
        invalidate()
    }

    private func main(_ size: CGSize) -> CGFloat { axis == .horizontal ? size.width : size.height }
    private func cross(_ size: CGSize) -> CGFloat { axis == .horizontal ? size.height : size.width }
    private func proposal(main: CGFloat?, cross: CGFloat?) -> ProposedViewSize {
        axis == .horizontal ? ProposedViewSize(width: main, height: cross) : ProposedViewSize(width: cross, height: main)
    }

    private func panes() -> [any _LayoutItem] {
        var items: [any _LayoutItem] = []
        content?.appendItems(to: &items)
        return items
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        let panes = panes()
        let offeredMain = axis == .horizontal ? proposal.width : proposal.height
        let offeredCross = axis == .horizontal ? proposal.height : proposal.width
        let ideals = panes.map { $0.sizeThatFits(self.proposal(main: nil, cross: offeredCross)) }
        let dividers = Self.dividerThickness * CGFloat(max(0, panes.count - 1))
        var mainLength = ideals.reduce(0) { $0 + main($1) } + dividers
        if let offeredMain, offeredMain.isFinite { mainLength = offeredMain }
        var crossLength = ideals.reduce(0) { max($0, cross($1)) }
        if let offeredCross, offeredCross.isFinite { crossLength = offeredCross }
        return axis == .horizontal ? CGSize(width: mainLength, height: crossLength) : CGSize(width: crossLength, height: mainLength)
    }

    override func place(at origin: CGPoint, size: CGSize) {
        super.place(at: origin, size: size)
        let panes = panes()
        guard !panes.isEmpty else {
            paneLengths = []
            limits = []
            return
        }
        let crossLength = cross(size)
        limits = panes.map { pane in
            (main(pane.sizeThatFits(proposal(main: 0, cross: crossLength))),
             main(pane.sizeThatFits(proposal(main: .infinity, cross: crossLength))))
        }
        var lengths: [CGFloat]
        if paneLengths.count == panes.count {
            lengths = paneLengths
        } else {
            lengths = panes.indices.map { index in
                let ideal = main(panes[index].sizeThatFits(proposal(main: nil, cross: crossLength)))
                return min(max(ideal, limits[index].minimum), limits[index].maximum)
            }
        }
        let available = main(size) - Self.dividerThickness * CGFloat(panes.count - 1)
        paneLengths = Self.distribute(available - lengths.reduce(0, +), over: lengths, within: limits)

        var position = axis == .horizontal ? origin.x : origin.y
        for (index, pane) in panes.enumerated() {
            let slot = axis == .horizontal
                ? CGRect(x: position, y: origin.y, width: paneLengths[index], height: crossLength)
                : CGRect(x: origin.x, y: position, width: crossLength, height: paneLengths[index])
            let paneSize = pane.sizeThatFits(ProposedViewSize(slot.size))
            pane.place(at: _alignedOrigin(of: paneSize, in: slot, alignment: .center), size: paneSize)
            position += paneLengths[index] + Self.dividerThickness
        }
    }

    /// Adds `change` to `lengths`, in equal shares among the lengths that can
    /// still move that way within their limits.
    private static func distribute(_ change: CGFloat, over lengths: [CGFloat],
                                   within limits: [(minimum: CGFloat, maximum: CGFloat)]) -> [CGFloat] {
        var lengths = lengths
        var remaining = change
        var open = lengths.indices.filter { remaining > 0 ? lengths[$0] < limits[$0].maximum : lengths[$0] > limits[$0].minimum }
        while abs(remaining) > 0.0001, !open.isEmpty {
            let share = remaining / CGFloat(open.count)
            var stillOpen: [Int] = []
            for index in open {
                let target = min(max(lengths[index] + share, limits[index].minimum), limits[index].maximum)
                remaining -= target - lengths[index]
                if target == lengths[index] + share { stillOpen.append(index) }
                lengths[index] = target
            }
            if stillOpen.count == open.count { break }
            open = stillOpen
        }
        return lengths
    }

    override var debugName: String { axis == .horizontal ? "HSplitView" : "VSplitView" }
}

extension HSplitView {
    @MainActor func _makeNode() -> _ViewNode {
        _SplitViewNode(axis: .horizontal) { ($0 as? HSplitView<Content>)?._content }
    }
}

extension VSplitView {
    @MainActor func _makeNode() -> _ViewNode {
        _SplitViewNode(axis: .vertical) { ($0 as? VSplitView<Content>)?._content }
    }
}
