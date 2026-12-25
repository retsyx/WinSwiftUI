import Foundation

// MARK: - Angle

/// A geometric angle, stored in radians.
public struct Angle: Hashable, Comparable, Sendable {
    public var radians: Double

    public var degrees: Double {
        get { radians * (180.0 / .pi) }
        set { radians = newValue * (.pi / 180.0) }
    }

    public init() { radians = 0 }
    public init(radians: Double) { self.radians = radians }
    public init(degrees: Double) { self.radians = degrees * (.pi / 180.0) }

    public static func radians(_ radians: Double) -> Angle { Angle(radians: radians) }
    public static func degrees(_ degrees: Double) -> Angle { Angle(degrees: degrees) }

    public static let zero = Angle()

    public static func < (lhs: Angle, rhs: Angle) -> Bool { lhs.radians < rhs.radians }
}

extension Angle: Animatable {
    public var animatableData: Double {
        get { radians }
        set { radians = newValue }
    }

    public static func + (lhs: Angle, rhs: Angle) -> Angle { Angle(radians: lhs.radians + rhs.radians) }
    public static func - (lhs: Angle, rhs: Angle) -> Angle { Angle(radians: lhs.radians - rhs.radians) }
    public static func += (lhs: inout Angle, rhs: Angle) { lhs = lhs + rhs }
    public static func -= (lhs: inout Angle, rhs: Angle) { lhs = lhs - rhs }
    public static prefix func - (angle: Angle) -> Angle { Angle(radians: -angle.radians) }
    public static func * (lhs: Angle, rhs: Double) -> Angle { Angle(radians: lhs.radians * rhs) }
    public static func * (lhs: Double, rhs: Angle) -> Angle { Angle(radians: lhs * rhs.radians) }
    public static func / (lhs: Angle, rhs: Double) -> Angle { Angle(radians: lhs.radians / rhs) }
    public static func *= (lhs: inout Angle, rhs: Double) { lhs = lhs * rhs }
    public static func /= (lhs: inout Angle, rhs: Double) { lhs = lhs / rhs }
}

// MARK: - Unit point

/// A point in a view's own coordinate space where 0 and 1 are opposite edges.
public struct UnitPoint: Hashable, Sendable {
    public var x: CGFloat
    public var y: CGFloat

    public init() { x = 0; y = 0 }
    public init(x: CGFloat, y: CGFloat) { self.x = x; self.y = y }

    public static let zero = UnitPoint(x: 0, y: 0)
    public static let center = UnitPoint(x: 0.5, y: 0.5)
    public static let leading = UnitPoint(x: 0, y: 0.5)
    public static let trailing = UnitPoint(x: 1, y: 0.5)
    public static let top = UnitPoint(x: 0.5, y: 0)
    public static let bottom = UnitPoint(x: 0.5, y: 1)
    public static let topLeading = UnitPoint(x: 0, y: 0)
    public static let topTrailing = UnitPoint(x: 1, y: 0)
    public static let bottomLeading = UnitPoint(x: 0, y: 1)
    public static let bottomTrailing = UnitPoint(x: 1, y: 1)
}

extension UnitPoint: Animatable {
    public var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(x, y) }
        set { x = newValue.first; y = newValue.second }
    }
}

// MARK: - Edges and axes

/// One edge of a rectangle.
public enum Edge: Int8, CaseIterable, Hashable, Sendable {
    case top, leading, bottom, trailing

    /// A set of edges.
    public struct Set: OptionSet, Sendable {
        public let rawValue: Int8
        public init(rawValue: Int8) { self.rawValue = rawValue }

        public static let top = Set(rawValue: 1 << 0)
        public static let leading = Set(rawValue: 1 << 1)
        public static let bottom = Set(rawValue: 1 << 2)
        public static let trailing = Set(rawValue: 1 << 3)
        public static let all: Set = [.top, .leading, .bottom, .trailing]
        public static let horizontal: Set = [.leading, .trailing]
        public static let vertical: Set = [.top, .bottom]

        /// The set holding one edge.
        public init(_ e: Edge) { self.init(rawValue: 1 << e.rawValue) }
    }
}

/// The horizontal edges of a rectangle.
public enum HorizontalEdge: Int8, CaseIterable, Hashable, Sendable {
    case leading, trailing
}

/// The vertical edges of a rectangle.
public enum VerticalEdge: Int8, CaseIterable, Hashable, Sendable {
    case top, bottom
}

/// The distances by which a rectangle's edges are inset.
public struct EdgeInsets: Equatable, Sendable {
    public var top: CGFloat
    public var leading: CGFloat
    public var bottom: CGFloat
    public var trailing: CGFloat

    public init(top: CGFloat, leading: CGFloat, bottom: CGFloat, trailing: CGFloat) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }

    public init() { self.init(top: 0, leading: 0, bottom: 0, trailing: 0) }
}

extension EdgeInsets: Animatable {
    public typealias AnimatableData = AnimatablePair<CGFloat, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>>

    public var animatableData: AnimatableData {
        get { AnimatablePair(top, AnimatablePair(leading, AnimatablePair(bottom, trailing))) }
        set {
            top = newValue.first
            leading = newValue.second.first
            bottom = newValue.second.second.first
            trailing = newValue.second.second.second
        }
    }
}

/// A horizontal or vertical direction.
public enum Axis: Int8, CaseIterable, Hashable, Sendable {
    case horizontal, vertical

    /// A set of axes.
    public struct Set: OptionSet, Sendable {
        public let rawValue: Int8
        public init(rawValue: Int8) { self.rawValue = rawValue }

        public static let horizontal = Set(rawValue: 1 << 0)
        public static let vertical = Set(rawValue: 1 << 1)
    }
}

/// The direction in which text and layout flow.
public enum LayoutDirection: Hashable, CaseIterable, Sendable {
    case leftToRight, rightToLeft
}

/// The regions that count as a view's safe area.
public struct SafeAreaRegions: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }

    public static let container = SafeAreaRegions(rawValue: 1 << 0)
    public static let keyboard = SafeAreaRegions(rawValue: 1 << 1)
    public static let all: SafeAreaRegions = [.container, .keyboard]
}

// MARK: - Alignment

/// The identity of an alignment guide and its default position in a view.
public protocol AlignmentID {
    /// The guide's position in a view that sets no explicit value for it.
    static func defaultValue(in context: ViewDimensions) -> CGFloat
}

/// An alignment position along the horizontal axis.
public struct HorizontalAlignment: Equatable, @unchecked Sendable {
    internal let _id: any AlignmentID.Type

    /// Makes an alignment guide with a custom identity.
    public init(_ id: any AlignmentID.Type) { _id = id }

    public static func == (lhs: HorizontalAlignment, rhs: HorizontalAlignment) -> Bool {
        ObjectIdentifier(lhs._id) == ObjectIdentifier(rhs._id)
    }

    private enum Leading: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { 0 }
    }
    private enum Center: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context.width / 2 }
    }
    private enum Trailing: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context.width }
    }

    public static let leading = HorizontalAlignment(Leading.self)
    public static let center = HorizontalAlignment(Center.self)
    public static let trailing = HorizontalAlignment(Trailing.self)
}

/// An alignment position along the vertical axis.
public struct VerticalAlignment: Equatable, @unchecked Sendable {
    internal let _id: any AlignmentID.Type

    /// Makes an alignment guide with a custom identity.
    public init(_ id: any AlignmentID.Type) { _id = id }

    public static func == (lhs: VerticalAlignment, rhs: VerticalAlignment) -> Bool {
        ObjectIdentifier(lhs._id) == ObjectIdentifier(rhs._id)
    }

    private enum Top: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { 0 }
    }
    private enum Center: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context.height / 2 }
    }
    private enum Bottom: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context.height }
    }
    // A view with no text has its baselines at its bottom edge. Text sets
    // explicit values for these guides when it is measured.
    private enum FirstTextBaseline: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context.height }
    }
    private enum LastTextBaseline: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context.height }
    }

    public static let top = VerticalAlignment(Top.self)
    public static let center = VerticalAlignment(Center.self)
    public static let bottom = VerticalAlignment(Bottom.self)
    public static let firstTextBaseline = VerticalAlignment(FirstTextBaseline.self)
    public static let lastTextBaseline = VerticalAlignment(LastTextBaseline.self)
}

/// An alignment in both axes.
public struct Alignment: Equatable, Sendable {
    public var horizontal: HorizontalAlignment
    public var vertical: VerticalAlignment

    public init(horizontal: HorizontalAlignment, vertical: VerticalAlignment) {
        self.horizontal = horizontal
        self.vertical = vertical
    }

    public static let center = Alignment(horizontal: .center, vertical: .center)
    public static let leading = Alignment(horizontal: .leading, vertical: .center)
    public static let trailing = Alignment(horizontal: .trailing, vertical: .center)
    public static let top = Alignment(horizontal: .center, vertical: .top)
    public static let bottom = Alignment(horizontal: .center, vertical: .bottom)
    public static let topLeading = Alignment(horizontal: .leading, vertical: .top)
    public static let topTrailing = Alignment(horizontal: .trailing, vertical: .top)
    public static let bottomLeading = Alignment(horizontal: .leading, vertical: .bottom)
    public static let bottomTrailing = Alignment(horizontal: .trailing, vertical: .bottom)
    public static let centerFirstTextBaseline = Alignment(horizontal: .center, vertical: .firstTextBaseline)
    public static let centerLastTextBaseline = Alignment(horizontal: .center, vertical: .lastTextBaseline)
    public static let leadingFirstTextBaseline = Alignment(horizontal: .leading, vertical: .firstTextBaseline)
    public static let leadingLastTextBaseline = Alignment(horizontal: .leading, vertical: .lastTextBaseline)
    public static let trailingFirstTextBaseline = Alignment(horizontal: .trailing, vertical: .firstTextBaseline)
    public static let trailingLastTextBaseline = Alignment(horizontal: .trailing, vertical: .lastTextBaseline)
}

/// An alignment guide's identity together with the axis it is measured
/// along: a horizontal alignment's guide is an x position, a vertical
/// alignment's a y position. One `AlignmentID` type can back a guide of each
/// kind, so the identity alone does not say which is meant.
internal struct _GuideKey: Hashable {
    let id: any AlignmentID.Type
    let axis: Axis

    init(_ guide: HorizontalAlignment) {
        id = guide._id
        axis = .horizontal
    }

    init(_ guide: VerticalAlignment) {
        id = guide._id
        axis = .vertical
    }

    static func == (lhs: _GuideKey, rhs: _GuideKey) -> Bool {
        ObjectIdentifier(lhs.id) == ObjectIdentifier(rhs.id) && lhs.axis == rhs.axis
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(id))
        hasher.combine(axis)
    }

    /// Makes one value of the explicit values several views give this guide,
    /// each already in the coordinates of the container that holds them. The
    /// first text baseline of a group is its topmost, the last its
    /// bottommost; any other guide is the mean of the values.
    func combine(_ values: [CGFloat]) -> CGFloat? {
        guard let first = values.first else { return nil }
        if self == _GuideKey(VerticalAlignment.firstTextBaseline) { return values.min() }
        if self == _GuideKey(VerticalAlignment.lastTextBaseline) { return values.max() }
        return values.count == 1 ? first : values.reduce(0, +) / CGFloat(values.count)
    }
}

/// Something that can say where a view of a given size sets a guide
/// explicitly. The runtime's layout items are the sources of the dimensions
/// that layouts and `alignmentGuide` closures see.
@MainActor
internal protocol _GuideSource: AnyObject {
    /// The explicit value of the guide for the view at `size`, in the view's
    /// own coordinates, or nil if the view sets none.
    func explicitGuide(_ key: _GuideKey, for size: CGSize) -> CGFloat?
}

/// A view's size and alignment guides, in its own coordinate space.
public struct ViewDimensions: Equatable {
    public var width: CGFloat { _size.width }
    public var height: CGFloat { _size.height }

    internal var _size: CGSize
    /// Where explicit guide values come from; nil for a view that sets none.
    /// They are looked up when asked for: a view cannot list its guides, and
    /// a container's depend on where it would put its children.
    internal var _source: (any _GuideSource)?

    internal init(size: CGSize, source: (any _GuideSource)? = nil) {
        _size = size
        _source = source
    }

    public static func == (lhs: ViewDimensions, rhs: ViewDimensions) -> Bool {
        lhs._size == rhs._size && lhs._source === rhs._source
    }

    /// The explicit value of a guide. Layout runs on the main actor; this
    /// type is not isolated because `Layout` is not.
    internal func _explicit(_ key: _GuideKey) -> CGFloat? {
        guard let source = _source else { return nil }
        let size = _size
        return MainActor.assumeIsolated { source.explicitGuide(key, for: size) }
    }

    /// The position of a horizontal guide: its explicit value, or its default.
    public subscript(guide: HorizontalAlignment) -> CGFloat {
        self[explicit: guide] ?? guide._id.defaultValue(in: self)
    }

    /// The position of a vertical guide: its explicit value, or its default.
    public subscript(guide: VerticalAlignment) -> CGFloat {
        self[explicit: guide] ?? guide._id.defaultValue(in: self)
    }

    /// The explicit position of a horizontal guide, or nil if the view sets none.
    public subscript(explicit guide: HorizontalAlignment) -> CGFloat? {
        _explicit(_GuideKey(guide))
    }

    /// The explicit position of a vertical guide, or nil if the view sets none.
    public subscript(explicit guide: VerticalAlignment) -> CGFloat? {
        _explicit(_GuideKey(guide))
    }

    /// The position of a guide given by its key.
    internal subscript(key: _GuideKey) -> CGFloat {
        _explicit(key) ?? key.id.defaultValue(in: self)
    }
}

// MARK: - Small enumerations

/// How content with an aspect ratio fills a space of a different ratio.
public enum ContentMode: Hashable, CaseIterable, Sendable {
    case fit, fill
}

/// A light or dark appearance.
public enum ColorScheme: Hashable, CaseIterable, Sendable {
    case light, dark
}

/// The size class of controls.
public enum ControlSize: Hashable, CaseIterable, Sendable {
    case mini, small, regular, large, extraLarge
}

/// The horizontal alignment of lines of text.
public enum TextAlignment: Hashable, CaseIterable, Sendable {
    case leading, center, trailing
}

/// Whether an element of the interface is shown.
public enum Visibility: Hashable, CaseIterable, Sendable {
    case automatic, visible, hidden
}

/// The shape of a rounded rectangle's corners.
public enum RoundedCornerStyle: Hashable, Sendable {
    case circular, continuous
}

// MARK: - Coordinate spaces

/// A coordinate space to resolve points and frames in.
public enum CoordinateSpace: Hashable {
    case global
    case local
    case named(AnyHashable)
}

extension CoordinateSpace {
    public var isGlobal: Bool { self == .global }
    public var isLocal: Bool { self == .local }
}

/// A coordinate space that geometry can be resolved in.
public protocol CoordinateSpaceProtocol {
    /// The space as a `CoordinateSpace` value.
    var coordinateSpace: CoordinateSpace { get }
}

/// A coordinate space identified by a name given with `coordinateSpace(_:)`.
public struct NamedCoordinateSpace: CoordinateSpaceProtocol, Equatable {
    internal let _name: AnyHashable
    public var coordinateSpace: CoordinateSpace { .named(_name) }
}

/// The coordinate space of the view itself.
public struct LocalCoordinateSpace: CoordinateSpaceProtocol {
    public init() {}
    public var coordinateSpace: CoordinateSpace { .local }
}

/// The coordinate space of the whole window content.
public struct GlobalCoordinateSpace: CoordinateSpaceProtocol {
    public init() {}
    public var coordinateSpace: CoordinateSpace { .global }
}

extension CoordinateSpaceProtocol where Self == NamedCoordinateSpace {
    /// The space with the given name.
    public static func named(_ name: some Hashable) -> NamedCoordinateSpace {
        NamedCoordinateSpace(_name: AnyHashable(name))
    }

    /// The space of the innermost scroll view around the view, which the
    /// system adds: its bounds are the scroll view's visible area.
    public static var scrollView: NamedCoordinateSpace {
        NamedCoordinateSpace(_name: AnyHashable(_ScrollViewSpaceName(axis: nil)))
    }

    /// The space of the innermost scroll view around the view that scrolls
    /// along `axis`.
    public static func scrollView(axis: Axis) -> NamedCoordinateSpace {
        NamedCoordinateSpace(_name: AnyHashable(_ScrollViewSpaceName(axis: axis)))
    }
}

extension CoordinateSpaceProtocol where Self == LocalCoordinateSpace {
    public static var local: LocalCoordinateSpace { LocalCoordinateSpace() }
}

extension CoordinateSpaceProtocol where Self == GlobalCoordinateSpace {
    public static var global: GlobalCoordinateSpace { GlobalCoordinateSpace() }
}
