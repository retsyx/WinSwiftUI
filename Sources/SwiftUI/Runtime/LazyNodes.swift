import Foundation

// LazyVStack, LazyHStack, LazyVGrid and LazyHGrid.
//
// These are laid out eagerly: every child gets a node and is measured, as in
// an ordinary stack. The frames are the ones a lazy version would give; only
// the cost differs. Laziness belongs in the containers' `currentSubviews`:
// once a scroll view tells its content which part of it is visible, these
// layouts can measure the children in that window only, and the nodes of
// children far outside it can be released. Pinned section headers and
// footers (`pinnedViews`) are laid out in place, unpinned, until then.

/// The fraction of a length at which an alignment's default guide falls:
/// 0 for leading or top, 1/2 for centre, 1 for trailing or bottom.
private func _fraction(of alignment: HorizontalAlignment) -> CGFloat {
    ViewDimensions(size: CGSize(width: 1, height: 1))[alignment]
}

private func _fraction(of alignment: VerticalAlignment) -> CGFloat {
    ViewDimensions(size: CGSize(width: 1, height: 1))[alignment]
}

// MARK: - Stacks

/// A lazy stack sizes its children along its axis exactly as an ordinary
/// stack does. Across its axis it takes all the space it is offered, where an
/// ordinary stack hugs its widest child. That difference is SwiftUI's known
/// behaviour (a `LazyVStack` fills the width of a scroll view); Apple's
/// documentation does not state it.
internal struct _LazyStackEngine {
    var axis: Axis
    var spacing: CGFloat?

    private var stack: _StackEngine { _StackEngine(axis: axis, spacing: spacing) }

    private func cross(_ size: CGSize) -> CGFloat { axis == .horizontal ? size.height : size.width }
    private func main(_ size: CGSize) -> CGFloat { axis == .horizontal ? size.width : size.height }

    func size(_ proposal: ProposedViewSize, _ subviews: LayoutSubviews) -> CGSize {
        var size = stack.solve(proposal, subviews).size
        let offered = axis == .horizontal ? proposal.height : proposal.width
        if let offered, offered.isFinite {
            if axis == .horizontal { size.height = max(size.height, offered) } else { size.width = max(size.width, offered) }
        }
        return size
    }

    /// Places the children one after another. Across the axis their guides
    /// meet on one line, as in a stack, and the block they make is aligned
    /// in the bounds: at the start for leading or top, in the middle for centre.
    func place(in bounds: CGRect, _ subviews: LayoutSubviews, fraction: CGFloat, guide: (ViewDimensions) -> CGFloat) {
        let solution = stack.solve(ProposedViewSize(bounds.size), subviews)
        let views = Array(subviews)
        guard !views.isEmpty else { return }
        let guides = views.indices.map { guide(views[$0].dimensions(in: ProposedViewSize(solution.sizes[$0]))) }
        let line = guides.max() ?? 0
        var extent: CGFloat = 0
        for index in views.indices { extent = max(extent, line - guides[index] + cross(solution.sizes[index])) }
        let blockStart = (axis == .horizontal ? bounds.minY : bounds.minX) + (cross(bounds.size) - extent) * fraction
        var position = axis == .horizontal ? bounds.minX : bounds.minY
        for index in views.indices {
            let across = blockStart + line - guides[index]
            let point = axis == .horizontal ? CGPoint(x: position, y: across) : CGPoint(x: across, y: position)
            views[index].place(at: point, anchor: .topLeading, proposal: ProposedViewSize(solution.sizes[index]))
            position += main(solution.sizes[index])
            if index < solution.gaps.count { position += solution.gaps[index] }
        }
    }
}

internal struct _LazyVStackLayout: Layout {
    var alignment: HorizontalAlignment
    var spacing: CGFloat?

    static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .vertical
        return properties
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        _LazyStackEngine(axis: .vertical, spacing: spacing).size(proposal, subviews)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let alignment = alignment
        _LazyStackEngine(axis: .vertical, spacing: spacing)
            .place(in: bounds, subviews, fraction: _fraction(of: alignment)) { $0[alignment] }
    }
}

internal struct _LazyHStackLayout: Layout {
    var alignment: VerticalAlignment
    var spacing: CGFloat?

    static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .horizontal
        return properties
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        _LazyStackEngine(axis: .horizontal, spacing: spacing).size(proposal, subviews)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let alignment = alignment
        _LazyStackEngine(axis: .horizontal, spacing: spacing)
            .place(in: bounds, subviews, fraction: _fraction(of: alignment)) { $0[alignment] }
    }
}

extension LazyVStack {
    @MainActor func _makeNode() -> _ViewNode {
        _LayoutContainerNode<_LazyVStackLayout> { view in
            guard let stack = view as? LazyVStack<Content> else { return nil }
            return (_LazyVStackLayout(alignment: stack._alignment, spacing: stack._spacing), stack._content)
        }
    }
}

extension LazyHStack {
    @MainActor func _makeNode() -> _ViewNode {
        _LayoutContainerNode<_LazyHStackLayout> { view in
            guard let stack = view as? LazyHStack<Content> else { return nil }
            return (_LazyHStackLayout(alignment: stack._alignment, spacing: stack._spacing), stack._content)
        }
    }
}

// MARK: - Grids

/// Sizes and places the cells of a lazy grid.
///
/// The grid items describe tracks across the grid's axis: columns of a
/// `LazyVGrid`, rows of a `LazyHGrid`. Cells fill the tracks in order, one
/// line at a time, and the lines are stacked along the axis.
///
/// Track lengths, from the length `L` offered across the axis. Apple
/// documents what each kind of item means but not the order in which space
/// is shared; this follows SwiftUI's observed behaviour, as an assumption:
/// 1. the spacing after every item but the last is taken from `L`;
/// 2. fixed items take their size;
/// 3. the other items, in order, are each offered an equal share of what is
///    left; a flexible item takes the share clamped to its limits, and an
///    adaptive item takes at least its minimum;
/// 4. an adaptive item then holds as many tracks of at least its minimum as
///    fit in its length, with its own spacing between them, each no longer
///    than its maximum.
///
/// With no length offered, a flexible or adaptive item is one track of its
/// minimum. Each line is as long as its longest cell, with each cell offered
/// its track's length and nothing along the axis.
internal struct _LazyGridEngine {
    var axis: Axis
    var items: [GridItem]
    var spacing: CGFloat?

    struct Track {
        var length: CGFloat
        /// The space after this track, before the next.
        var spacing: CGFloat
        var alignment: Alignment
    }

    private func cross(_ size: CGSize) -> CGFloat { axis == .vertical ? size.width : size.height }
    private func main(_ size: CGSize) -> CGFloat { axis == .vertical ? size.height : size.width }
    private func proposal(cross: CGFloat?, main: CGFloat?) -> ProposedViewSize {
        axis == .vertical ? ProposedViewSize(width: cross, height: main) : ProposedViewSize(width: main, height: cross)
    }

    func tracks(across offered: CGFloat?) -> [Track] {
        let gaps = items.map { $0.spacing ?? _defaultSpacing }
        var lengths = [CGFloat](repeating: 0, count: items.count)
        if let offered, offered.isFinite {
            var remaining = offered - gaps.dropLast().reduce(0, +)
            var unsized = items.count
            for (index, item) in items.enumerated() {
                if case .fixed(let size) = item.size {
                    lengths[index] = size
                    remaining -= size
                    unsized -= 1
                }
            }
            for (index, item) in items.enumerated() {
                let share = max(0, remaining / CGFloat(max(1, unsized)))
                switch item.size {
                case .fixed: continue
                case .flexible(let minimum, let maximum): lengths[index] = min(maximum, max(minimum, share))
                case .adaptive(let minimum, _): lengths[index] = max(minimum, share)
                }
                remaining -= lengths[index]
                unsized -= 1
            }
        } else {
            for (index, item) in items.enumerated() {
                switch item.size {
                case .fixed(let size): lengths[index] = size
                case .flexible(let minimum, _), .adaptive(let minimum, _): lengths[index] = minimum
                }
            }
        }
        var tracks: [Track] = []
        for (index, item) in items.enumerated() {
            let alignment = item.alignment ?? .center
            if case .adaptive(let minimum, let maximum) = item.size {
                let length = lengths[index], gap = gaps[index]
                let fit = ((length + gap) / (minimum + gap)).rounded(.down)
                let count = fit.isFinite ? max(1, Int(fit)) : 1
                let each = min(maximum, (length - gap * CGFloat(count - 1)) / CGFloat(count))
                for _ in 0..<count { tracks.append(Track(length: each, spacing: gap, alignment: alignment)) }
            } else {
                tracks.append(Track(length: lengths[index], spacing: gaps[index], alignment: alignment))
            }
        }
        return tracks
    }

    struct Solution {
        var tracks: [Track] = []
        var lines: [CGFloat] = []
        var tracksLength: CGFloat = 0
        var size: CGSize = .zero
    }

    func solve(_ proposed: ProposedViewSize, _ subviews: LayoutSubviews) -> Solution {
        var solution = Solution()
        let offered = axis == .vertical ? proposed.width : proposed.height
        solution.tracks = tracks(across: offered)
        let count = solution.tracks.count
        guard count > 0 else { return solution }
        solution.tracksLength = solution.tracks.reduce(0) { $0 + $1.length } + solution.tracks.dropLast().reduce(0) { $0 + $1.spacing }
        let views = Array(subviews)
        var index = 0
        while index < views.count {
            var longest: CGFloat = 0
            for track in solution.tracks where index < views.count {
                longest = max(longest, main(views[index].sizeThatFits(proposal(cross: track.length, main: nil))))
                index += 1
            }
            solution.lines.append(longest)
        }
        let lineSpacing = spacing ?? _defaultSpacing
        let mainLength = solution.lines.reduce(0, +) + lineSpacing * CGFloat(max(0, solution.lines.count - 1))
        // Like a lazy stack, the grid takes all the length offered across its axis.
        var crossLength = solution.tracksLength
        if let offered, offered.isFinite { crossLength = max(crossLength, offered) }
        solution.size = axis == .vertical ? CGSize(width: crossLength, height: mainLength) : CGSize(width: mainLength, height: crossLength)
        return solution
    }

    /// `fraction` places the block of tracks across the bounds, from the grid's alignment.
    func place(in bounds: CGRect, _ subviews: LayoutSubviews, fraction: CGFloat) {
        let solution = solve(ProposedViewSize(bounds.size), subviews)
        guard !solution.tracks.isEmpty else { return }
        var trackStarts: [CGFloat] = []
        var across = (axis == .vertical ? bounds.minX : bounds.minY) + (cross(bounds.size) - solution.tracksLength) * fraction
        for track in solution.tracks {
            trackStarts.append(across)
            across += track.length + track.spacing
        }
        let lineSpacing = spacing ?? _defaultSpacing
        var along = axis == .vertical ? bounds.minY : bounds.minX
        let views = Array(subviews)
        for (line, length) in solution.lines.enumerated() {
            for (column, track) in solution.tracks.enumerated() {
                let index = line * solution.tracks.count + column
                guard index < views.count else { break }
                let area = axis == .vertical
                    ? CGRect(x: trackStarts[column], y: along, width: track.length, height: length)
                    : CGRect(x: along, y: trackStarts[column], width: length, height: track.length)
                let offer = proposal(cross: track.length, main: nil)
                let dimensions = views[index].dimensions(in: offer)
                let outer = ViewDimensions(size: area.size)
                let origin = CGPoint(x: area.minX + outer[track.alignment.horizontal] - dimensions[track.alignment.horizontal],
                                     y: area.minY + outer[track.alignment.vertical] - dimensions[track.alignment.vertical])
                views[index].place(at: origin, anchor: .topLeading, proposal: offer)
            }
            along += length + lineSpacing
        }
    }
}

internal struct _LazyVGridLayout: Layout {
    var columns: [GridItem]
    var alignment: HorizontalAlignment
    var spacing: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        _LazyGridEngine(axis: .vertical, items: columns, spacing: spacing).solve(proposal, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _LazyGridEngine(axis: .vertical, items: columns, spacing: spacing)
            .place(in: bounds, subviews, fraction: _fraction(of: alignment))
    }
}

internal struct _LazyHGridLayout: Layout {
    var rows: [GridItem]
    var alignment: VerticalAlignment
    var spacing: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        _LazyGridEngine(axis: .horizontal, items: rows, spacing: spacing).solve(proposal, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _LazyGridEngine(axis: .horizontal, items: rows, spacing: spacing)
            .place(in: bounds, subviews, fraction: _fraction(of: alignment))
    }
}

extension LazyVGrid {
    @MainActor func _makeNode() -> _ViewNode {
        _LayoutContainerNode<_LazyVGridLayout> { view in
            guard let grid = view as? LazyVGrid<Content> else { return nil }
            return (_LazyVGridLayout(columns: grid._columns, alignment: grid._alignment, spacing: grid._spacing), grid._content)
        }
    }
}

extension LazyHGrid {
    @MainActor func _makeNode() -> _ViewNode {
        _LayoutContainerNode<_LazyHGridLayout> { view in
            guard let grid = view as? LazyHGrid<Content> else { return nil }
            return (_LazyHGridLayout(rows: grid._rows, alignment: grid._alignment, spacing: grid._spacing), grid._content)
        }
    }
}
