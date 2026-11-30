import Foundation

// Grid, GridRow and GridLayout, and the values grid cells pass to the grid.
//
// `GridLayout` is an ordinary `Layout`, so it sees one flat list of subviews.
// A `GridRow` therefore has no layout of its own: like a group, it splices its
// cells into the grid's list, and it marks each of them with a layout value
// naming the row, so the layout can tell where one row ends and the next
// begins. A subview without a row mark is a row of its own, spanning every
// column. Outside a grid the mark is ignored and a row behaves as a group,
// which is what SwiftUI does with a `GridRow` it finds anywhere else.

// MARK: - Values cells pass to the grid

/// The row a grid cell belongs to.
internal struct _GridRowMark {
    /// The identity of the `GridRow` node.
    var row: ObjectIdentifier
    /// The row's vertical alignment, or nil for the grid's.
    var alignment: VerticalAlignment?
}

/// Set by `GridRow` on each of its cells.
internal enum _GridRowKey: LayoutValueKey {
    static var defaultValue: _GridRowMark? { nil }
}

/// The number of columns a cell spans: the value of `gridCellColumns(_:)`.
internal enum _GridCellColumnsKey: LayoutValueKey {
    static var defaultValue: Int { 1 }
}

/// The point of the cell's area that the cell is pinned to, instead of being
/// aligned: the value of `gridCellAnchor(_:)`.
internal enum _GridCellAnchorKey: LayoutValueKey {
    static var defaultValue: UnitPoint? { nil }
}

/// The horizontal alignment of the cell's whole column: the value of
/// `gridColumnAlignment(_:)`, which may be set on any one cell of the column.
internal enum _GridColumnAlignmentKey: LayoutValueKey {
    static var defaultValue: HorizontalAlignment? { nil }
}

/// The axes along which the cell takes only the space the other cells make,
/// and asks for none of its own: the value of `gridCellUnsizedAxes(_:)`.
internal enum _GridCellUnsizedAxesKey: LayoutValueKey {
    static var defaultValue: Axis.Set { [] }
}

nonisolated extension View {
    /// Makes this cell of a grid span `count` columns.
    public func gridCellColumns(_ count: Int) -> some View {
        layoutValue(key: _GridCellColumnsKey.self, value: count)
    }

    /// Pins this cell of a grid to a point of its area, instead of aligning it.
    public func gridCellAnchor(_ anchor: UnitPoint) -> some View {
        layoutValue(key: _GridCellAnchorKey.self, value: anchor)
    }

    /// Sets the horizontal alignment of the whole grid column this cell is in.
    public func gridColumnAlignment(_ guide: HorizontalAlignment) -> some View {
        layoutValue(key: _GridColumnAlignmentKey.self, value: guide)
    }

    /// Stops this cell of a grid asking for space along `axes`: it takes
    /// what the other cells make there.
    public func gridCellUnsizedAxes(_ axes: Axis.Set) -> some View {
        layoutValue(key: _GridCellUnsizedAxesKey.self, value: axes)
    }
}

// MARK: - The layout

/// Sizes and places the cells of a grid.
///
/// Columns are sized like the children of an `HStack` and rows like those of
/// a `VStack`: a column asks for the width of its widest cell, a row for the
/// height of its tallest, and when the grid is offered a length the least
/// flexible column (or row) is served first with an equal share of what is
/// left. SwiftUI documents the outcome (columns as wide as their widest cell,
/// rows as tall as their tallest) but not how it shares space between
/// flexible cells; this follows the stacks, and is an assumption.
internal struct _GridEngine {
    var alignment: Alignment
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat

    init(_ layout: GridLayout) {
        alignment = layout.alignment
        // SwiftUI uses the views' own spacing preferences when no spacing is
        // given. This uses the default distance between any two views.
        horizontalSpacing = layout.horizontalSpacing ?? _defaultSpacing
        verticalSpacing = layout.verticalSpacing ?? _defaultSpacing
    }

    struct Cell {
        var subview: LayoutSubview
        var column: Int
        var span: Int
        var anchor: UnitPoint?
        var unsized: Axis.Set
    }

    struct Row {
        var cells: [Cell] = []
        var alignment: VerticalAlignment?
    }

    /// The subviews sorted into rows and columns.
    struct Structure {
        var rows: [Row] = []
        var columnCount = 0
        /// The alignment each column takes from `gridColumnAlignment(_:)`.
        var columnAlignments: [HorizontalAlignment?] = []
    }

    struct Solution {
        var widths: [CGFloat] = []
        var heights: [CGFloat] = []
        var size: CGSize = .zero
    }

    func structure(of subviews: LayoutSubviews) -> Structure {
        var structure = Structure()
        var currentRow: ObjectIdentifier?
        var fullWidthRows: [Int] = []
        for subview in subviews {
            let anchor = subview[_GridCellAnchorKey.self]
            let unsized = subview[_GridCellUnsizedAxesKey.self]
            guard let mark = subview[_GridRowKey.self] else {
                // Not in a row: a row of its own across every column, whose
                // span is known once every row has been seen.
                currentRow = nil
                structure.rows.append(Row(cells: [Cell(subview: subview, column: 0, span: 0, anchor: anchor, unsized: unsized)]))
                fullWidthRows.append(structure.rows.count - 1)
                continue
            }
            if currentRow != mark.row {
                structure.rows.append(Row(alignment: mark.alignment))
                currentRow = mark.row
            }
            let last = structure.rows.count - 1
            let column = structure.rows[last].cells.last.map { $0.column + $0.span } ?? 0
            let span = max(1, subview[_GridCellColumnsKey.self])
            structure.rows[last].cells.append(Cell(subview: subview, column: column, span: span, anchor: anchor, unsized: unsized))
        }
        let widest = structure.rows.map { $0.cells.last.map { $0.column + $0.span } ?? 0 }.max() ?? 0
        structure.columnCount = max(1, widest)
        for index in fullWidthRows { structure.rows[index].cells[0].span = structure.columnCount }
        structure.columnAlignments = Array(repeating: nil, count: structure.columnCount)
        // Only a cell of one column says how its column is aligned; what a
        // spanning cell's alignment would mean is not documented.
        for row in structure.rows {
            for cell in row.cells where cell.span == 1 && structure.columnAlignments[cell.column] == nil {
                structure.columnAlignments[cell.column] = cell.subview[_GridColumnAlignmentKey.self]
            }
        }
        return structure
    }

    /// Shares `available` out among `count` lengths, as a stack shares its
    /// length among its children: the least flexible first, each offered an
    /// equal share of what remains. `length(i, offer)` is what item `i` takes
    /// for an offer.
    private static func share(_ available: CGFloat?, count: Int, _ length: (Int, CGFloat?) -> CGFloat) -> [CGFloat] {
        guard let available else { return (0..<count).map { length($0, nil) } }
        var flexibility: [CGFloat] = []
        for index in 0..<count {
            let most: CGFloat = length(index, .infinity)
            let least: CGFloat = length(index, 0)
            flexibility.append(most - least)
        }
        // A stable sort: equally flexible lengths keep their order.
        let order = (0..<count).sorted { (a: Int, b: Int) -> Bool in
            flexibility[a] < flexibility[b] || (flexibility[a] == flexibility[b] && a < b)
        }
        var lengths = Array(repeating: CGFloat(0), count: count)
        var remaining = available, unserved = count
        for index in order {
            let offer = max(0, remaining / CGFloat(unserved))
            lengths[index] = length(index, offer)
            remaining -= lengths[index]
            unserved -= 1
        }
        return lengths
    }

    func solve(_ proposal: ProposedViewSize, _ structure: Structure) -> Solution {
        guard !structure.rows.isEmpty else { return Solution() }
        let columns = structure.columnCount
        let totalHorizontalSpacing = horizontalSpacing * CGFloat(columns - 1)
        var solution = Solution()

        // Columns: the cells of one column that ask for width size it.
        var byColumn = Array(repeating: [LayoutSubview](), count: columns)
        for row in structure.rows {
            for cell in row.cells where cell.span == 1 && !cell.unsized.contains(.horizontal) {
                byColumn[cell.column].append(cell.subview)
            }
        }
        solution.widths = Self.share(proposal.width.map { $0 - totalHorizontalSpacing }, count: columns) { column, offer in
            var widest: CGFloat = 0
            for subview in byColumn[column] {
                widest = max(widest, subview.sizeThatFits(ProposedViewSize(width: offer, height: nil)).width)
            }
            return widest
        }

        // A cell across several columns widens them when it needs more than
        // they give it, by the same amount each. It is offered its columns
        // and whatever of the proposal the columns leave unused, so a
        // flexible view across the grid makes the grid as wide as the offer.
        // SwiftUI's documentation shows that outcome; how the extra width is
        // divided among the columns is an assumption.
        for row in structure.rows {
            for cell in row.cells where cell.span > 1 && !cell.unsized.contains(.horizontal) {
                let range = cell.column..<(cell.column + cell.span)
                let spanned: CGFloat = width(of: cell, in: solution)
                let used: CGFloat = solution.widths.reduce(0, +) + totalHorizontalSpacing
                let offer: CGFloat? = proposal.width.map { spanned + max(0, $0 - used) }
                let needed = cell.subview.sizeThatFits(ProposedViewSize(width: offer, height: nil)).width
                if needed > spanned {
                    let extra = (needed - spanned) / CGFloat(cell.span)
                    for column in range { solution.widths[column] += extra }
                }
            }
        }

        // Rows: the cells that ask for height size their row, each offered
        // the width of its columns. A row whose cells all decline is as tall
        // as their ideal heights.
        let rowCount = structure.rows.count
        let totalVerticalSpacing = verticalSpacing * CGFloat(rowCount - 1)
        solution.heights = Self.share(proposal.height.map { $0 - totalVerticalSpacing }, count: rowCount) { index, offer in
            let row = structure.rows[index]
            let sized = row.cells.filter { !$0.unsized.contains(.vertical) }
            let considered = sized.isEmpty ? row.cells : sized
            let height = sized.isEmpty ? nil : offer
            var tallest: CGFloat = 0
            for cell in considered {
                let proposal = ProposedViewSize(width: width(of: cell, in: solution), height: height)
                tallest = max(tallest, cell.subview.sizeThatFits(proposal).height)
            }
            return tallest
        }

        solution.size = CGSize(width: solution.widths.reduce(0, +) + totalHorizontalSpacing,
                               height: solution.heights.reduce(0, +) + totalVerticalSpacing)
        return solution
    }

    /// The width of the columns a cell spans, with the spacing between them.
    func width(of cell: Cell, in solution: Solution) -> CGFloat {
        let columns = solution.widths[cell.column..<(cell.column + cell.span)]
        return columns.reduce(0, +) + horizontalSpacing * CGFloat(cell.span - 1)
    }

    func place(in bounds: CGRect, _ subviews: LayoutSubviews) {
        let structure = structure(of: subviews)
        let solution = solve(ProposedViewSize(bounds.size), structure)
        var columnOrigins: [CGFloat] = []
        var x = bounds.minX
        for width in solution.widths {
            columnOrigins.append(x)
            x += width + horizontalSpacing
        }
        var y = bounds.minY
        for (index, row) in structure.rows.enumerated() {
            let height = solution.heights[index]
            for cell in row.cells {
                let area = CGRect(x: columnOrigins[cell.column], y: y, width: width(of: cell, in: solution), height: height)
                let proposal = ProposedViewSize(area.size)
                let origin: CGPoint
                if let anchor = cell.anchor {
                    let size = cell.subview.sizeThatFits(proposal)
                    origin = CGPoint(x: area.minX + anchor.x * (area.width - size.width),
                                     y: area.minY + anchor.y * (area.height - size.height))
                } else {
                    let horizontal = (cell.span == 1 ? structure.columnAlignments[cell.column] : nil) ?? alignment.horizontal
                    let vertical = row.alignment ?? alignment.vertical
                    let dimensions = cell.subview.dimensions(in: proposal)
                    let outer = ViewDimensions(size: area.size)
                    origin = CGPoint(x: area.minX + outer[horizontal] - dimensions[horizontal],
                                     y: area.minY + outer[vertical] - dimensions[vertical])
                }
                cell.subview.place(at: origin, anchor: .topLeading, proposal: proposal)
            }
            y += height + verticalSpacing
        }
    }
}

// MARK: - Nodes

extension Grid {
    @MainActor func _makeNode() -> _ViewNode {
        _LayoutContainerNode<GridLayout> { view in
            guard let grid = view as? Grid<Content> else { return nil }
            return (GridLayout(alignment: grid._alignment, horizontalSpacing: grid._horizontalSpacing,
                               verticalSpacing: grid._verticalSpacing),
                    grid._content)
        }
    }
}

/// The node of a `GridRow`: its content's items join the enclosing list, each
/// marked as a cell of this row.
@MainActor
internal final class _GridRowNode<Content: View>: _WrapperNode {
    private var alignment: VerticalAlignment?

    override var affectsLayout: Bool { true }

    override func update(_ view: any View) {
        guard let row = view as? GridRow<Content> else { return }
        alignment = row._alignment
        content = reconcile(content, with: row._content, environment: environment)
    }

    override func layoutValue(of base: any _LayoutItem, for key: ObjectIdentifier) -> Any? {
        if key == ObjectIdentifier(_GridRowKey.self) {
            return _GridRowMark(row: ObjectIdentifier(self), alignment: alignment)
        }
        return base.layoutValue(for: key)
    }

    override var debugName: String { "GridRow" }
}

extension GridRow {
    @MainActor func _makeNode() -> _ViewNode { _GridRowNode<Content>() }
}
