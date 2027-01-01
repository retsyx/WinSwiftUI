import Foundation
import WSUAppKit
import WSUPlatform

// The grouped form style. Apple documents it as "a form style with
// scrolling, grouped rows", whose rows "have leading aligned labels and
// trailing aligned controls within visually grouped sections". So a grouped
// form is a scroll view of its sections; each section is its header, a box of
// its rows, and its footer; and a control in a row puts its label at the
// row's leading edge and itself at the trailing edge. A button, which is
// nothing but the control, is at the trailing edge when it is a row by itself.
//
// How the box looks (its corners, fill and insets, a separator between rows,
// the header's font) is the platform's style and is not documented: the
// values below are assumptions. Content of the form outside any section is
// laid out as it is, unboxed.

extension EnvironmentValues {
    private enum GroupedFormKey: EnvironmentKey { static var defaultValue: Bool { false } }
    private enum GroupedFormRowKey: EnvironmentKey { static var defaultValue: Bool { false } }

    /// Whether the view is in a grouped form, where a section is a box of rows.
    internal var _isInGroupedForm: Bool {
        get { self[GroupedFormKey.self] }
        set { self[GroupedFormKey.self] = newValue }
    }

    /// Whether the view is in a row of a grouped form: a control here puts
    /// its label at the leading edge and itself at the trailing edge.
    internal var _isGroupedFormRow: Bool {
        get { self[GroupedFormRowKey.self] }
        set { self[GroupedFormRowKey.self] = newValue }
    }
}

/// The spacing of a grouped form: around the form, between its sections,
/// between a section's header, box and footer, and around each row in a box.
internal enum _GroupedFormMetrics {
    static let formInsets = EdgeInsets(top: 20, leading: 20, bottom: 20, trailing: 20)
    static let sectionSpacing: CGFloat = 18
    static let headerSpacing: CGFloat = 6
    static let rowInsets = EdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10)
    static let cornerRadius: CGFloat = 6
}

/// The form itself: its content in a vertical scroll view, starting at the
/// top, its sections one below another, on the system's background for
/// scrolling content, which is a window's.
@MainActor
internal func _groupedForm(_ content: some View) -> some View {
    ScrollView {
        VStack(alignment: .leading, spacing: _GroupedFormMetrics.sectionSpacing) { content }
            .padding(_GroupedFormMetrics.formInsets)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
    .environment(\._isInGroupedForm, true)
    .background(Color(nsColor: .windowBackgroundColor))
}

/// A section of a grouped form: the header, the box of rows, the footer.
@MainActor
internal func _groupedFormSection(header: some View, content: some View, footer: some View,
                                  boundaries: _FormRowBoundaries) -> some View {
    VStack(alignment: .leading, spacing: _GroupedFormMetrics.headerSpacing) {
        header.font(.headline)
        _GroupedFormRows(boundaries: boundaries, content: content.environment(\._isGroupedFormRow, true))
            .background(_GroupedFormBox(boundaries: boundaries))
        footer.font(.footnote).foregroundStyle(.secondary)
    }
}

/// Where the rows of one box meet, as its layout last placed them at each
/// size: the box drawn behind them puts its separators there. Layout also
/// places at sizes it is only trying (to find alignment guides), so the
/// offsets are kept by size, and the box reads those of its own size.
internal final class _FormRowBoundaries {
    private var offsets: [(size: CGSize, offsets: [CGFloat])] = []

    func record(_ values: [CGFloat], for size: CGSize) {
        offsets.removeAll { $0.size == size }
        offsets.append((size, values))
        if offsets.count > 4 { offsets.removeFirst() }
    }

    func offsets(for size: CGSize) -> [CGFloat] {
        offsets.last { $0.size == size }?.offsets ?? []
    }
}

/// Set by a control that is at the trailing edge when it is a row itself.
internal struct _IsTrailingFormRow: LayoutValueKey {
    static var defaultValue: Bool { false }
}

/// A box's rows: each item of the content a row, the full width of the box
/// within the row insets, one under another. Without `boundaries` it lays out
/// the rows that one row of the box is made of, a disclosure group's: as far
/// apart as the others, and with no insets around them.
internal struct _GroupedFormRowsLayout: Layout {
    let boundaries: _FormRowBoundaries?

    private var insets: EdgeInsets { _GroupedFormMetrics.rowInsets }
    private var outerInsets: EdgeInsets { boundaries == nil ? EdgeInsets() : insets }

    private func rowWidth(in width: CGFloat?) -> CGFloat? {
        guard let width, width.isFinite else { return nil }
        return max(width - outerInsets.leading - outerInsets.trailing, 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let inner = rowWidth(in: proposal.width)
        var width: CGFloat = 0
        var height: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: inner, height: nil))
            width = max(width, size.width)
            height += size.height + insets.top + insets.bottom
        }
        if boundaries == nil { height = max(height - insets.top - insets.bottom, 0) }
        if let proposed = proposal.width, proposed.isFinite { return CGSize(width: proposed, height: height) }
        return CGSize(width: width + outerInsets.leading + outerInsets.trailing, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let inner = rowWidth(in: bounds.width) ?? 0
        var y = bounds.minY - insets.top + outerInsets.top
        var offsets: [CGFloat] = []
        for (index, subview) in subviews.enumerated() {
            if index > 0 { offsets.append(y - bounds.minY) }
            let size = subview.sizeThatFits(ProposedViewSize(width: inner, height: nil))
            let isTrailing = subview[_IsTrailingFormRow.self]
            subview.place(at: CGPoint(x: isTrailing ? bounds.maxX - outerInsets.trailing : bounds.minX + outerInsets.leading,
                                      y: y + insets.top),
                          anchor: isTrailing ? .topTrailing : .topLeading,
                          proposal: ProposedViewSize(width: inner, height: size.height))
            y += size.height + insets.top + insets.bottom
        }
        boundaries?.record(offsets, for: bounds.size)
    }
}

/// The rows of a box, or of a disclosure group in one, laid out by
/// `_GroupedFormRowsLayout`.
internal struct _GroupedFormRows<Content: View>: View, _PrimitiveView {
    typealias Body = Never
    var boundaries: _FormRowBoundaries?
    var content: Content

    @MainActor func _makeNode() -> _ViewNode {
        _LayoutContainerNode<_GroupedFormRowsLayout> { view in
            guard let rows = view as? _GroupedFormRows<Content> else { return nil }
            return (_GroupedFormRowsLayout(boundaries: rows.boundaries), rows.content)
        }
    }
}

/// The box behind a section's rows: a rounded rectangle in a faint fill of
/// the label colour, outlined, with a line between each two rows, inset as
/// the rows are, in the separator colour.
internal struct _GroupedFormBox: View, _PrimitiveView {
    typealias Body = Never
    var boundaries: _FormRowBoundaries

    @MainActor func _makeNode() -> _ViewNode { _GroupedFormBoxNode() }
}

@MainActor
internal final class _GroupedFormBoxNode: _ViewNode, _ElementNode {
    private var boundaries: _FormRowBoundaries?
    private var fill = PlatformColor.clear
    private var line = PlatformColor.clear

    private struct Pushed: Equatable {
        var path: PlatformPath
        var fill: PlatformColor
        var line: PlatformColor
    }

    private var pushed: Pushed?

    override func update(_ view: any View) {
        guard let box = view as? _GroupedFormBox else { return }
        boundaries = box.boundaries
        fill = _labelColor(level: 4, scheme: environment.colorScheme)
        line = _resolveColor(of: SeparatorShapeStyle(), in: environment, level: 0)
        keepsLayout = true
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        platform.makeShape()
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        updateAccessibility(of: element)
        guard let element = element as? any PlatformShapeElement else { return }
        // The outline is stroked on its edge: inset by half the line, so that
        // all of the line is inside the box.
        var path = Path()
        if size.width > 1, size.height > 1 {
            path = Path(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5),
                        cornerRadius: _GroupedFormMetrics.cornerRadius)
            let insets = _GroupedFormMetrics.rowInsets
            for offset in boundaries?.offsets(for: frame.size) ?? [] {
                path.move(to: CGPoint(x: insets.leading, y: offset))
                path.addLine(to: CGPoint(x: size.width - insets.trailing, y: offset))
            }
        }
        let next = Pushed(path: path._platformPath, fill: fill, line: line)
        guard next != pushed else { return }
        element.setShape(next.path, fill: .color(next.fill), usesEvenOddFill: false, stroke: .color(next.line),
                         strokeStyle: WSUPlatform.StrokeStyle())
        pushed = next
    }

    override var debugName: String { "GroupedFormBox" }
}

/// The box is decoration: assistive technology sees the rows, not the box.
extension _GroupedFormBoxNode: _AccessibleLeaf {
    var defaultAccessibility: PlatformAccessibility { PlatformAccessibility(isHidden: true) }
}
