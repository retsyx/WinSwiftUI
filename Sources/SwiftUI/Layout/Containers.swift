import Foundation
import ShimSupport

// MARK: - Stacks

/// A view that arranges its children in a horizontal line.
nonisolated public struct HStack<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _alignment: VerticalAlignment
    internal var _spacing: CGFloat?
    internal var _content: Content

    public init(alignment: VerticalAlignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        _alignment = alignment
        _spacing = spacing
        _content = content()
    }
}

/// A view that arranges its children in a vertical line.
nonisolated public struct VStack<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _alignment: HorizontalAlignment
    internal var _spacing: CGFloat?
    internal var _content: Content

    public init(alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        _alignment = alignment
        _spacing = spacing
        _content = content()
    }
}

/// A view that overlays its children, aligning them in both axes.
nonisolated public struct ZStack<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _alignment: Alignment
    internal var _content: Content

    public init(alignment: Alignment = .center, @ViewBuilder content: () -> Content) {
        _alignment = alignment
        _content = content()
    }
}

/// The layout of an `HStack`, usable as a `Layout` value.
public struct HStackLayout: Layout, Sendable {
    public var alignment: VerticalAlignment
    public var spacing: CGFloat?

    public init(alignment: VerticalAlignment = .center, spacing: CGFloat? = nil) {
        self.alignment = alignment
        self.spacing = spacing
    }

    public static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .horizontal
        return properties
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let alignment = alignment
        return _StackEngine(axis: .horizontal, spacing: spacing).solve(proposal, subviews) { $0[alignment] }.size
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let alignment = alignment
        _StackEngine(axis: .horizontal, spacing: spacing).place(in: bounds, subviews) { $0[alignment] }
    }

    /// The stack's own alignment guide is the line its children's guides
    /// meet on, and it is explicit only where a child's is: a stack of views
    /// whose guides are all implicit has an implicit guide too, or a frame
    /// around a column holding the stack would align the column by it. Any
    /// other guide is left to the children that set it.
    public func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        guard guide == alignment, !subviews.isEmpty else { return nil }
        let alignment = alignment
        let engine = _StackEngine(axis: .horizontal, spacing: spacing)
        let solution = engine.solve(ProposedViewSize(bounds.size), subviews) { $0[alignment] }
        guard _anySubview(subviews, sizes: solution.sizes, hasExplicit: { $0[explicit: alignment] }) else { return nil }
        return bounds.minY + solution.line
    }
}

/// Whether any of the subviews, at the size it was given, sets a guide
/// explicitly.
internal func _anySubview(_ subviews: LayoutSubviews, sizes: [CGSize],
                          hasExplicit explicit: (ViewDimensions) -> CGFloat?) -> Bool {
    for (subview, size) in zip(subviews, sizes) where explicit(subview.dimensions(in: ProposedViewSize(size))) != nil {
        return true
    }
    return false
}

/// The layout of a `VStack`, usable as a `Layout` value.
public struct VStackLayout: Layout, Sendable {
    public var alignment: HorizontalAlignment
    public var spacing: CGFloat?

    public init(alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil) {
        self.alignment = alignment
        self.spacing = spacing
    }

    public static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .vertical
        return properties
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let alignment = alignment
        return _StackEngine(axis: .vertical, spacing: spacing).solve(proposal, subviews) { $0[alignment] }.size
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let alignment = alignment
        _StackEngine(axis: .vertical, spacing: spacing).place(in: bounds, subviews) { $0[alignment] }
    }

    /// The stack's own alignment guide is the line its children's guides
    /// meet on, explicit only where a child's is (see `HStackLayout`). Any
    /// other guide is left to the children that set it.
    public func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        guard guide == alignment, !subviews.isEmpty else { return nil }
        let alignment = alignment
        let engine = _StackEngine(axis: .vertical, spacing: spacing)
        let solution = engine.solve(ProposedViewSize(bounds.size), subviews) { $0[alignment] }
        guard _anySubview(subviews, sizes: solution.sizes, hasExplicit: { $0[explicit: alignment] }) else { return nil }
        return bounds.minX + solution.line
    }
}

/// The layout of a `ZStack`, usable as a `Layout` value.
public struct ZStackLayout: Layout, Sendable {
    public var alignment: Alignment

    public init(alignment: Alignment = .center) {
        self.alignment = alignment
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        _OverlayEngine(alignment: alignment).size(proposal, subviews)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _OverlayEngine(alignment: alignment).place(in: bounds, subviews)
    }

    /// The stack's own alignment guides are where its children's coincide,
    /// explicit only where a child's is (see `HStackLayout`).
    public func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        guard guide == alignment.horizontal, !subviews.isEmpty else { return nil }
        let horizontal = alignment.horizontal
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(bounds.size)) }
        guard _anySubview(subviews, sizes: sizes, hasExplicit: { $0[explicit: horizontal] }) else { return nil }
        return bounds.minX + _OverlayEngine(alignment: alignment).anchor(in: bounds.size, subviews).x
    }

    public func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        guard guide == alignment.vertical, !subviews.isEmpty else { return nil }
        let vertical = alignment.vertical
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(bounds.size)) }
        guard _anySubview(subviews, sizes: sizes, hasExplicit: { $0[explicit: vertical] }) else { return nil }
        return bounds.minY + _OverlayEngine(alignment: alignment).anchor(in: bounds.size, subviews).y
    }
}

/// The layout of a `Grid`, usable as a `Layout` value.
public struct GridLayout: Layout, Sendable {
    public var alignment: Alignment
    public var horizontalSpacing: CGFloat?
    public var verticalSpacing: CGFloat?

    public init(alignment: Alignment = .center, horizontalSpacing: CGFloat? = nil, verticalSpacing: CGFloat? = nil) {
        self.alignment = alignment
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let engine = _GridEngine(self)
        return engine.solve(proposal, engine.structure(of: subviews)).size
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _GridEngine(self).place(in: bounds, subviews)
    }
}

// MARK: - Lazy stacks and grids

/// The kinds of section header and footer that stay visible while their
/// section scrolls.
public struct PinnedScrollableViews: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let sectionHeaders = PinnedScrollableViews(rawValue: 1 << 0)
    public static let sectionFooters = PinnedScrollableViews(rawValue: 1 << 1)
}

/// A vertical stack that creates its children only as they are needed.
nonisolated public struct LazyVStack<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _alignment: HorizontalAlignment
    internal var _spacing: CGFloat?
    internal var _pinnedViews: PinnedScrollableViews
    internal var _content: Content

    public init(
        alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil,
        pinnedViews: PinnedScrollableViews = .init(), @ViewBuilder content: () -> Content
    ) {
        _alignment = alignment
        _spacing = spacing
        _pinnedViews = pinnedViews
        _content = content()
    }
}

/// A horizontal stack that creates its children only as they are needed.
nonisolated public struct LazyHStack<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _alignment: VerticalAlignment
    internal var _spacing: CGFloat?
    internal var _pinnedViews: PinnedScrollableViews
    internal var _content: Content

    public init(
        alignment: VerticalAlignment = .center, spacing: CGFloat? = nil,
        pinnedViews: PinnedScrollableViews = .init(), @ViewBuilder content: () -> Content
    ) {
        _alignment = alignment
        _spacing = spacing
        _pinnedViews = pinnedViews
        _content = content()
    }
}

/// The size, spacing and alignment of one column or row of a lazy grid.
public struct GridItem: Sendable {
    /// How a column or row is sized.
    public enum Size: Sendable {
        /// Exactly this size.
        case fixed(CGFloat)
        /// Any size between a minimum and a maximum.
        case flexible(minimum: CGFloat = 10, maximum: CGFloat = .infinity)
        /// As many items of at least the minimum size as fit.
        case adaptive(minimum: CGFloat, maximum: CGFloat = .infinity)
    }

    public var size: Size
    /// The space after this item, or nil for the default.
    public var spacing: CGFloat?
    public var alignment: Alignment?

    public init(_ size: Size = .flexible(), spacing: CGFloat? = nil, alignment: Alignment? = nil) {
        self.size = size
        self.spacing = spacing
        self.alignment = alignment
    }
}

/// A grid that grows vertically, with columns described by grid items.
nonisolated public struct LazyVGrid<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _columns: [GridItem]
    internal var _alignment: HorizontalAlignment
    internal var _spacing: CGFloat?
    internal var _pinnedViews: PinnedScrollableViews
    internal var _content: Content

    public init(
        columns: [GridItem], alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil,
        pinnedViews: PinnedScrollableViews = .init(), @ViewBuilder content: () -> Content
    ) {
        _columns = columns
        _alignment = alignment
        _spacing = spacing
        _pinnedViews = pinnedViews
        _content = content()
    }
}

/// A grid that grows horizontally, with rows described by grid items.
nonisolated public struct LazyHGrid<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _rows: [GridItem]
    internal var _alignment: VerticalAlignment
    internal var _spacing: CGFloat?
    internal var _pinnedViews: PinnedScrollableViews
    internal var _content: Content

    public init(
        rows: [GridItem], alignment: VerticalAlignment = .center, spacing: CGFloat? = nil,
        pinnedViews: PinnedScrollableViews = .init(), @ViewBuilder content: () -> Content
    ) {
        _rows = rows
        _alignment = alignment
        _spacing = spacing
        _pinnedViews = pinnedViews
        _content = content()
    }
}

/// A grid of rows whose columns are sized to their widest cell.
nonisolated public struct Grid<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _alignment: Alignment
    internal var _horizontalSpacing: CGFloat?
    internal var _verticalSpacing: CGFloat?
    internal var _content: Content

    public init(
        alignment: Alignment = .center, horizontalSpacing: CGFloat? = nil, verticalSpacing: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) {
        _alignment = alignment
        _horizontalSpacing = horizontalSpacing
        _verticalSpacing = verticalSpacing
        _content = content()
    }
}

/// One row of a `Grid`.
nonisolated public struct GridRow<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _alignment: VerticalAlignment?
    internal var _content: Content

    public init(alignment: VerticalAlignment? = nil, @ViewBuilder content: () -> Content) {
        _alignment = alignment
        _content = content()
    }
}

// MARK: - Spacing and separation

/// A flexible space that grows along the axis of its stack.
public struct Spacer: Sendable {
    public typealias Body = Never

    /// The smallest length the spacer shrinks to, or nil for the default spacing.
    public var minLength: CGFloat?

    public init(minLength: CGFloat? = nil) {
        self.minLength = minLength
    }
}
extension Spacer: View, _PrimitiveView {}

/// A thin line that separates content, across the axis of its stack.
public struct Divider: Sendable {
    public typealias Body = Never
    public init() {}
}
extension Divider: View, _PrimitiveView {}

// MARK: - Geometry

/// A view's size and position, as seen by a `GeometryReader`'s content.
public struct GeometryProxy {
    /// What the runtime knows about the reader's node. Nil for a proxy made
    /// only with a size, which cannot answer questions about position.
    internal let _node: _ViewNode?
    internal let _size: CGSize
    internal let _safeAreaInsets: EdgeInsets

    internal init(size: CGSize, safeAreaInsets: EdgeInsets = EdgeInsets(), node: _ViewNode? = nil) {
        _size = size
        _safeAreaInsets = safeAreaInsets
        _node = node
    }

    /// The size of the container view.
    public var size: CGSize { _size }

    /// The safe area insets of the container view.
    public var safeAreaInsets: EdgeInsets { _safeAreaInsets }

    /// The container's frame in a coordinate space.
    public func frame(in coordinateSpace: CoordinateSpace) -> CGRect {
        if coordinateSpace == .local { return CGRect(origin: .zero, size: _size) }
        guard let node = _node else { unimplemented("the position of a GeometryProxy made without a view") }
        let size = _size
        // Proxies are handed to view content, which runs on the main actor.
        return MainActor.assumeIsolated {
            let frame = _frame(of: node, size: size, in: coordinateSpace)
            // The reader itself follows its frame in the global space.
            if case .named = coordinateSpace {
                (node as? any _GeometryReadingNode)?.note(_GeometryRead(question: .frame(coordinateSpace), answer: frame))
            }
            return frame
        }
    }

    /// The container's frame in a coordinate space.
    public func frame(in coordinateSpace: some CoordinateSpaceProtocol) -> CGRect {
        frame(in: coordinateSpace.coordinateSpace)
    }

    /// The bounds of a named coordinate space around the container, such as a
    /// scroll view's visible area, in the container's own coordinates; nil
    /// when the container is in no such space.
    public func bounds(of coordinateSpace: NamedCoordinateSpace) -> CGRect? {
        guard let node = _node else { unimplemented("the position of a GeometryProxy made without a view") }
        let space = coordinateSpace.coordinateSpace
        return MainActor.assumeIsolated {
            let bounds = _bounds(of: space, for: node)
            (node as? any _GeometryReadingNode)?.note(_GeometryRead(question: .bounds(space), answer: bounds))
            return bounds
        }
    }

    /// Resolves an anchor to a value in the container's coordinate space.
    public subscript<T>(anchor: Anchor<T>) -> T {
        anchor._resolve(self)
    }
}

/// A container that gives its content the size and coordinate space it has
/// been offered.
nonisolated public struct GeometryReader<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    public var content: (GeometryProxy) -> Content

    public init(@ViewBuilder content: @escaping (GeometryProxy) -> Content) {
        self.content = content
    }
}

// MARK: - Scrolling

/// A view that scrolls its content along one or both axes.
nonisolated public struct ScrollView<Content: View>: View, _PrimitiveView {
    public typealias Body = Never

    public var content: Content

    /// The axes the view scrolls along.
    public var axes: Axis.Set

    /// Whether the view shows scroll indicators.
    public var showsIndicators: Bool

    public init(_ axes: Axis.Set = .vertical, showsIndicators: Bool = true, @ViewBuilder content: () -> Content) {
        self.axes = axes
        self.showsIndicators = showsIndicators
        self.content = content()
    }
}

/// Whether scrollable views show their scroll indicators.
public struct ScrollIndicatorVisibility: Hashable, Sendable, CustomStringConvertible {
    internal enum _Kind: Hashable, Sendable { case automatic, visible, hidden, never }
    internal let _kind: _Kind

    /// As the scrollable view chooses.
    public static var automatic: ScrollIndicatorVisibility { ScrollIndicatorVisibility(_kind: .automatic) }
    /// Shown, within the platform's conventions.
    public static var visible: ScrollIndicatorVisibility { ScrollIndicatorVisibility(_kind: .visible) }
    /// Hidden.
    public static var hidden: ScrollIndicatorVisibility { ScrollIndicatorVisibility(_kind: .hidden) }
    /// Hidden, even where a scrollable view would keep them.
    public static var never: ScrollIndicatorVisibility { ScrollIndicatorVisibility(_kind: .never) }

    public var description: String { "\(_kind)" }

    /// Whether indicators with this visibility are hidden.
    internal var _hides: Bool { _kind == .hidden || _kind == .never }
}

extension EnvironmentValues {
    private enum HorizontalScrollIndicatorVisibilityKey: EnvironmentKey {
        static var defaultValue: ScrollIndicatorVisibility { .automatic }
    }

    private enum VerticalScrollIndicatorVisibilityKey: EnvironmentKey {
        static var defaultValue: ScrollIndicatorVisibility { .automatic }
    }

    /// The visibility of horizontal scroll indicators in the view.
    public var horizontalScrollIndicatorVisibility: ScrollIndicatorVisibility {
        get { self[HorizontalScrollIndicatorVisibilityKey.self] }
        set { self[HorizontalScrollIndicatorVisibilityKey.self] = newValue }
    }

    /// The visibility of vertical scroll indicators in the view.
    public var verticalScrollIndicatorVisibility: ScrollIndicatorVisibility {
        get { self[VerticalScrollIndicatorVisibilityKey.self] }
        set { self[VerticalScrollIndicatorVisibilityKey.self] = newValue }
    }
}

nonisolated extension View {
    /// Sets the visibility of the scroll indicators of the scrollable views
    /// inside this view, along the given axes.
    public func scrollIndicators(_ visibility: ScrollIndicatorVisibility,
                                 axes: Axis.Set = [.vertical, .horizontal]) -> some View {
        modifier(_EnvironmentTransformModifier { values in
            if axes.contains(.horizontal) { values.horizontalScrollIndicatorVisibility = visibility }
            if axes.contains(.vertical) { values.verticalScrollIndicatorVisibility = visibility }
        })
    }
}

/// What the runtime knows about the scroll views inside a `ScrollViewReader`.
/// The runtime subclasses this for the reader's node.
internal class _ScrollProxyTarget {
    init() {}
    func scrollTo(_ id: AnyHashable, anchor: UnitPoint?) { unimplemented() }
}

/// Scrolls the scroll views inside a `ScrollViewReader` to a view with an ID.
public struct ScrollViewProxy {
    internal let _target: _ScrollProxyTarget

    /// Scrolls until the view with `id` is visible, aligned at `anchor` if given.
    public func scrollTo<ID: Hashable>(_ id: ID, anchor: UnitPoint? = nil) {
        _target.scrollTo(AnyHashable(id), anchor: anchor)
    }
}

/// A view whose content can scroll the scroll views inside it by ID.
nonisolated public struct ScrollViewReader<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    public var content: (ScrollViewProxy) -> Content

    public init(@ViewBuilder content: @escaping (ScrollViewProxy) -> Content) {
        self.content = content
    }
}

// MARK: - Split views and fitting

/// A container that arranges its children side by side with draggable dividers.
nonisolated public struct HSplitView<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _content: Content

    public init(@ViewBuilder content: () -> Content) {
        _content = content()
    }
}

/// A container that arranges its children one above the other with draggable dividers.
nonisolated public struct VSplitView<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _content: Content

    public init(@ViewBuilder content: () -> Content) {
        _content = content()
    }
}

/// A view that shows the first of its children that fits the space offered.
nonisolated public struct ViewThatFits<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _axes: Axis.Set
    internal var _content: Content

    public init(in axes: Axis.Set = [.horizontal, .vertical], @ViewBuilder content: () -> Content) {
        _axes = axes
        _content = content()
    }
}
