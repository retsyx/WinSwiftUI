import Foundation
import ShimSupport

/// A size offered to a view by its container. A nil dimension asks the view
/// for its ideal size in that dimension.
public struct ProposedViewSize: Equatable, Sendable {
    public var width: CGFloat?
    public var height: CGFloat?

    public init(width: CGFloat?, height: CGFloat?) {
        self.width = width
        self.height = height
    }

    public init(_ size: CGSize) {
        self.init(width: size.width, height: size.height)
    }

    /// Zero in both dimensions: asks for the view's minimum size.
    public static let zero = ProposedViewSize(width: 0, height: 0)

    /// Nil in both dimensions: asks for the view's ideal size.
    public static let unspecified = ProposedViewSize(width: nil, height: nil)

    /// Infinite in both dimensions: asks for the view's maximum size.
    public static let infinity = ProposedViewSize(width: .infinity, height: .infinity)

    /// The proposal as a size, with each nil dimension taken from `size`.
    public func replacingUnspecifiedDimensions(by size: CGSize = CGSize(width: 10, height: 10)) -> CGSize {
        CGSize(width: width ?? size.width, height: height ?? size.height)
    }
}

/// Layout behaviour that a container reports about itself.
public struct LayoutProperties: Sendable {
    /// The axis a stack-like layout arranges its subviews along, if any.
    public var stackOrientation: Axis?

    public init() {}
}

/// A key for a value that a view passes to its container's layout.
public protocol LayoutValueKey {
    associatedtype Value
    static var defaultValue: Value { get }
}

/// The preferred distances between a view and its neighbours.
public struct ViewSpacing: Sendable {
    /// The explicit distance on each edge; an edge with no entry uses the
    /// platform's default spacing.
    internal var _edges: [Edge: CGFloat]

    /// Default spacing on every edge.
    public init() { _edges = [:] }

    /// No spacing on any edge.
    public static let zero = ViewSpacing(_edges: [.top: 0, .leading: 0, .bottom: 0, .trailing: 0])

    internal init(_edges: [Edge: CGFloat]) { self._edges = _edges }

    /// Merges another view's preferences into these, keeping the larger
    /// distance on each of `edges`.
    public mutating func formUnion(_ other: ViewSpacing, edges: Edge.Set = .all) {
        for edge in Edge.allCases where edges.contains(Edge.Set(edge)) {
            switch (_edges[edge], other._edges[edge]) {
            case let (mine?, theirs?): _edges[edge] = max(mine, theirs)
            case (nil, let theirs?): _edges[edge] = theirs
            default: break
            }
        }
    }

    public func union(_ other: ViewSpacing, edges: Edge.Set = .all) -> ViewSpacing {
        var result = self
        result.formUnion(other, edges: edges)
        return result
    }

    /// The distance to leave between this view and the next one along an axis.
    public func distance(to next: ViewSpacing, along axis: Axis) -> CGFloat {
        unimplemented()
    }
}

/// What the runtime knows about one subview of a layout: how to measure and
/// place it. The runtime subclasses this for each child node.
internal class _LayoutSubviewProxy {
    init() {}
    var priority: Double { unimplemented() }
    var spacing: ViewSpacing { unimplemented() }
    func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize { unimplemented() }
    func dimensions(in proposal: ProposedViewSize) -> ViewDimensions { unimplemented() }
    func place(at position: CGPoint, anchor: UnitPoint, proposal: ProposedViewSize) { unimplemented() }
    func value<K: LayoutValueKey>(for key: K.Type) -> K.Value { unimplemented() }
}

/// A stand-in for one subview of a layout, through which the layout measures
/// and places it.
public struct LayoutSubview: Equatable {
    internal let _proxy: _LayoutSubviewProxy

    public static func == (lhs: LayoutSubview, rhs: LayoutSubview) -> Bool {
        lhs._proxy === rhs._proxy
    }

    /// A value the subview set with `layoutValue(key:value:)`.
    public subscript<K: LayoutValueKey>(key: K.Type) -> K.Value {
        _proxy.value(for: key)
    }

    /// The subview's layout priority.
    public var priority: Double { _proxy.priority }

    /// The size the subview takes for a proposal.
    public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        _proxy.sizeThatFits(proposal)
    }

    /// The subview's size and alignment guides for a proposal.
    public func dimensions(in proposal: ProposedViewSize) -> ViewDimensions {
        _proxy.dimensions(in: proposal)
    }

    /// The subview's preferred spacing.
    public var spacing: ViewSpacing { _proxy.spacing }

    /// Places the subview with the point `anchor` of it at `position`.
    public func place(at position: CGPoint, anchor: UnitPoint = .topLeading, proposal: ProposedViewSize) {
        _proxy.place(at: position, anchor: anchor, proposal: proposal)
    }
}

/// The subviews of a layout.
public struct LayoutSubviews: Equatable, RandomAccessCollection {
    public typealias SubSequence = LayoutSubviews
    public typealias Element = LayoutSubview
    public typealias Index = Int

    internal var _base: ArraySlice<LayoutSubview>

    /// The layout direction of the container.
    public var layoutDirection: LayoutDirection

    internal init(_ subviews: [LayoutSubview], layoutDirection: LayoutDirection) {
        _base = subviews[...]
        self.layoutDirection = layoutDirection
    }

    public var startIndex: Int { _base.startIndex }
    public var endIndex: Int { _base.endIndex }

    public subscript(index: Int) -> LayoutSubview { _base[index] }

    public subscript(bounds: Range<Int>) -> LayoutSubviews {
        var slice = self
        slice._base = _base[bounds]
        return slice
    }

    /// The subviews at the given indices.
    public subscript<S: Sequence>(indices: S) -> LayoutSubviews where S.Element == Int {
        LayoutSubviews(indices.map { _base[$0] }, layoutDirection: layoutDirection)
    }
}

/// A type that sizes and places the subviews of a container.
public protocol Layout: Animatable {
    /// Properties of the layout that affect its container.
    static var layoutProperties: LayoutProperties { get }

    /// Data the layout keeps between its measuring and placing calls.
    associatedtype Cache = Void

    typealias Subviews = LayoutSubviews

    /// Makes the cache for a set of subviews.
    func makeCache(subviews: Self.Subviews) -> Self.Cache

    /// Updates the cache when the subviews change.
    func updateCache(_ cache: inout Self.Cache, subviews: Self.Subviews)

    /// The container's preferred spacing.
    func spacing(subviews: Self.Subviews, cache: inout Self.Cache) -> ViewSpacing

    /// The size the container takes for a proposal.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Self.Subviews, cache: inout Self.Cache) -> CGSize

    /// Places the subviews in the container's bounds.
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Self.Subviews, cache: inout Self.Cache)

    /// The position of a horizontal alignment guide, or nil to derive it from the subviews.
    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
        subviews: Self.Subviews, cache: inout Self.Cache
    ) -> CGFloat?

    /// The position of a vertical alignment guide, or nil to derive it from the subviews.
    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
        subviews: Self.Subviews, cache: inout Self.Cache
    ) -> CGFloat?
}

extension Layout {
    public static var layoutProperties: LayoutProperties { LayoutProperties() }

    public func updateCache(_ cache: inout Self.Cache, subviews: Self.Subviews) {
        cache = makeCache(subviews: subviews)
    }

    public func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
        subviews: Self.Subviews, cache: inout Self.Cache
    ) -> CGFloat? {
        nil
    }

    public func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
        subviews: Self.Subviews, cache: inout Self.Cache
    ) -> CGFloat? {
        nil
    }

    /// By default a container prefers the union of its subviews' spacing on
    /// its outer edges.
    public func spacing(subviews: Self.Subviews, cache: inout Self.Cache) -> ViewSpacing {
        subviews.reduce(into: ViewSpacing()) { $0.formUnion($1.spacing) }
    }
}

extension Layout where Cache == () {
    public func makeCache(subviews: Self.Subviews) -> Self.Cache { () }
}

extension Layout {
    /// Makes a view that arranges `content` with this layout.
    public func callAsFunction<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        _LayoutContainer(layout: self, content: content())
    }
}

/// A container that arranges its content with a `Layout`.
nonisolated internal struct _LayoutContainer<L: Layout, Content: View>: View, _PrimitiveView {
    typealias Body = Never
    var layout: L
    var content: Content
}

/// A layout whose concrete type has been erased.
public struct AnyLayout: Layout {
    internal let _base: any Layout

    public init<L: Layout>(_ layout: L) { _base = layout }

    public struct Cache {
        internal var _value: Any
    }

    public func makeCache(subviews: Subviews) -> Cache { unimplemented() }
    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize { unimplemented() }
    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) { unimplemented() }
}

nonisolated extension View {
    /// Passes a value to the layout of the view's container.
    public func layoutValue<K: LayoutValueKey>(key: K.Type, value: K.Value) -> some View {
        modifier(_LayoutValueModifier<K>(value: value))
    }
}

internal struct _LayoutValueModifier<K: LayoutValueKey>: _PrimitiveModifier {
    var value: K.Value
}
