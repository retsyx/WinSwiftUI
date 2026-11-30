import Foundation

// The algorithms behind HStackLayout, VStackLayout and ZStackLayout.

/// The distance between adjacent views when neither states a preference.
internal let _defaultSpacing: CGFloat = 8

extension ViewSpacing {
    /// The distance between this view and the next along an axis. A stated
    /// preference wins over the default; two stated preferences take the larger.
    internal func _distance(to next: ViewSpacing, along axis: Axis) -> CGFloat {
        let mine = _edges[axis == .horizontal ? .trailing : .bottom]
        let theirs = next._edges[axis == .horizontal ? .leading : .top]
        switch (mine, theirs) {
        case let (mine?, theirs?): return max(mine, theirs)
        case let (mine?, nil): return mine
        case let (nil, theirs?): return theirs
        case (nil, nil): return _defaultSpacing
        }
    }
}

/// Sizes the children of a horizontal or vertical stack.
///
/// The space left after spacing is shared out by layout priority, highest
/// first. Within one priority the least flexible child is asked first and
/// offered an equal share of what remains, so that a child that cannot use
/// its share leaves the rest to the others.
internal struct _StackEngine {
    var axis: Axis
    var spacing: CGFloat?

    struct Solution {
        var sizes: [CGSize] = []
        var gaps: [CGFloat] = []
        /// Each child's alignment guide, from its own leading or top edge.
        var guides: [CGFloat] = []
        /// Where the guides meet, from the stack's leading or top edge.
        var line: CGFloat = 0
        var size: CGSize = .zero
    }

    private func main(_ size: CGSize) -> CGFloat { axis == .horizontal ? size.width : size.height }
    private func cross(_ size: CGSize) -> CGFloat { axis == .horizontal ? size.height : size.width }

    private func proposal(main: CGFloat?, cross: CGFloat?) -> ProposedViewSize {
        axis == .horizontal ? ProposedViewSize(width: main, height: cross) : ProposedViewSize(width: cross, height: main)
    }

    private func size(main: CGFloat, cross: CGFloat) -> CGSize {
        axis == .horizontal ? CGSize(width: main, height: cross) : CGSize(width: cross, height: main)
    }

    /// Sizes the children and the stack. `guide` reads the stack's alignment
    /// guide from a child's dimensions; without it the children are taken to
    /// be aligned at their leading or top edges.
    func solve(_ proposed: ProposedViewSize, _ subviews: LayoutSubviews,
               guide: ((ViewDimensions) -> CGFloat)? = nil) -> Solution {
        var solution = Solution()
        let count = subviews.count
        guard count > 0 else { return solution }
        let views = Array(subviews)

        solution.gaps = (0..<(count - 1)).map { index in
            spacing ?? views[index].spacing._distance(to: views[index + 1].spacing, along: axis)
        }
        let totalGap = solution.gaps.reduce(0, +)
        let crossProposal = axis == .horizontal ? proposed.height : proposed.width
        let mainProposal = axis == .horizontal ? proposed.width : proposed.height

        func measure(_ index: Int, _ length: CGFloat?) -> CGSize {
            views[index].sizeThatFits(proposal(main: length, cross: crossProposal))
        }

        solution.sizes = Array(repeating: .zero, count: count)
        if let available = mainProposal {
            var remaining = available - totalGap
            let priorities = Set(views.map(\.priority)).sorted(by: >)
            // Minimum lengths are needed only to hold space back for lower priorities.
            let minimums: [CGFloat] = priorities.count > 1 ? (0..<count).map { main(measure($0, 0)) } : []
            for priority in priorities {
                let group = (0..<count).filter { views[$0].priority == priority }
                let reserved = minimums.isEmpty ? 0
                    : (0..<count).filter { views[$0].priority < priority }.reduce(CGFloat(0)) { $0 + minimums[$1] }
                var groupRemaining = remaining - reserved
                let byFlexibility = group
                    .map { index in (index: index, flexibility: main(measure(index, .infinity)) - main(measure(index, 0))) }
                    .sorted { $0.flexibility < $1.flexibility }
                var unsized = group.count
                for entry in byFlexibility {
                    let share = max(0, groupRemaining / CGFloat(unsized))
                    let childSize = measure(entry.index, share)
                    solution.sizes[entry.index] = childSize
                    groupRemaining -= main(childSize)
                    remaining -= main(childSize)
                    unsized -= 1
                }
            }
        } else {
            for index in 0..<count { solution.sizes[index] = measure(index, nil) }
        }

        // Across the stack the children's guides meet on one line. The stack
        // reaches as far before the line as the furthest guide, and as far
        // after it as the longest remainder, so a child whose guide moves it
        // out past the others makes the stack larger.
        if let guide {
            solution.guides = views.indices.map { index in
                guide(views[index].dimensions(in: ProposedViewSize(solution.sizes[index])))
            }
        } else {
            solution.guides = Array(repeating: 0, count: count)
        }
        solution.line = solution.guides.max() ?? 0
        var after: CGFloat = 0
        for index in 0..<count { after = max(after, cross(solution.sizes[index]) - solution.guides[index]) }

        let length = solution.sizes.reduce(CGFloat(0)) { $0 + main($1) } + totalGap
        solution.size = size(main: length, cross: solution.line + after)
        return solution
    }

    /// Places the children one after another, each moved across the stack so
    /// that its alignment guide meets the others'.
    func place(in bounds: CGRect, _ subviews: LayoutSubviews, guide: @escaping (ViewDimensions) -> CGFloat) {
        let solution = solve(ProposedViewSize(bounds.size), subviews, guide: guide)
        let views = Array(subviews)
        guard !views.isEmpty else { return }
        let guides = solution.guides, line = solution.line
        var position = axis == .horizontal ? bounds.minX : bounds.minY
        for index in views.indices {
            let across = (axis == .horizontal ? bounds.minY : bounds.minX) + line - guides[index]
            let point = axis == .horizontal ? CGPoint(x: position, y: across) : CGPoint(x: across, y: position)
            views[index].place(at: point, anchor: .topLeading, proposal: ProposedViewSize(solution.sizes[index]))
            position += main(solution.sizes[index])
            if index < solution.gaps.count { position += solution.gaps[index] }
        }
    }
}

/// Sizes and places the children of a ZStack: each is offered the whole
/// proposal, and they are overlaid with their alignment guides together.
internal struct _OverlayEngine {
    var alignment: Alignment

    /// How far the children reach before and after the point where their
    /// guides coincide.
    private func reach(_ proposed: ProposedViewSize, _ subviews: LayoutSubviews) -> (before: CGSize, after: CGSize) {
        var before = CGSize.zero, after = CGSize.zero
        for subview in subviews {
            let dimensions = subview.dimensions(in: proposed)
            let x = dimensions[alignment.horizontal], y = dimensions[alignment.vertical]
            before.width = max(before.width, x)
            before.height = max(before.height, y)
            after.width = max(after.width, dimensions.width - x)
            after.height = max(after.height, dimensions.height - y)
        }
        return (before, after)
    }

    func size(_ proposed: ProposedViewSize, _ subviews: LayoutSubviews) -> CGSize {
        // The stack is as wide as it needs to be to hold every child once
        // their guides coincide: the furthest reach on each side of the guide.
        let (before, after) = reach(proposed, subviews)
        return CGSize(width: before.width + after.width, height: before.height + after.height)
    }

    /// The point, from the stack's top-leading corner, where the children's
    /// guides coincide in a stack of `size`.
    func anchor(in size: CGSize, _ subviews: LayoutSubviews) -> CGPoint {
        let before = reach(ProposedViewSize(size), subviews).before
        return CGPoint(x: before.width, y: before.height)
    }

    func place(in bounds: CGRect, _ subviews: LayoutSubviews) {
        let proposal = ProposedViewSize(bounds.size)
        let anchor = anchor(in: bounds.size, subviews)
        for subview in subviews {
            let dimensions = subview.dimensions(in: proposal)
            let point = CGPoint(x: bounds.minX + anchor.x - dimensions[alignment.horizontal],
                                y: bounds.minY + anchor.y - dimensions[alignment.vertical])
            subview.place(at: point, anchor: .topLeading, proposal: proposal)
        }
    }
}
