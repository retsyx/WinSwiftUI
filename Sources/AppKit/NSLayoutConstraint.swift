import ShimSupport

/// A relationship between two layout attributes that Auto Layout must satisfy.
///
/// Constraints are recorded here: created, activated on the nearest common
/// ancestor, and deactivated. Solving them is the layout engine's job.
@preconcurrency @MainActor open class NSLayoutConstraint: NSObject {
    public enum Attribute: Int, Sendable {
        case left = 1
        case right = 2
        case top = 3
        case bottom = 4
        case leading = 5
        case trailing = 6
        case width = 7
        case height = 8
        case centerX = 9
        case centerY = 10
        case lastBaseline = 11
        case firstBaseline = 12
        case notAnAttribute = 0
    }

    public enum Relation: Int, Sendable {
        case lessThanOrEqual = -1
        case equal = 0
        case greaterThanOrEqual = 1
    }

    public enum Orientation: Int, Sendable {
        case horizontal = 0
        case vertical = 1
    }

    public struct Priority: RawRepresentable, Hashable, Sendable {
        public var rawValue: Float
        public init(_ rawValue: Float) { self.rawValue = rawValue }
        public init(rawValue: Float) { self.rawValue = rawValue }

        public static let required = Priority(1000)
        public static let defaultHigh = Priority(750)
        public static let dragThatCanResizeWindow = Priority(510)
        public static let windowSizeStayPut = Priority(500)
        public static let dragThatCannotResizeWindow = Priority(490)
        public static let defaultLow = Priority(250)
        public static let fittingSizeCompression = Priority(50)
    }

    private weak var _firstItem: AnyObject?
    private weak var _secondItem: AnyObject?

    open var firstItem: AnyObject? { _firstItem }
    open var secondItem: AnyObject? { _secondItem }
    public let firstAttribute: Attribute
    public let secondAttribute: Attribute
    public let relation: Relation
    public let multiplier: CGFloat
    open var constant: CGFloat
    open var priority: Priority = .required
    open var identifier: String?
    open var shouldBeArchived: Bool = false

    public init(
        item view1: Any, attribute attr1: Attribute, relatedBy relation: Relation,
        toItem view2: Any?, attribute attr2: Attribute, multiplier: CGFloat, constant c: CGFloat
    ) {
        _firstItem = view1 as AnyObject
        _secondItem = view2 as AnyObject?
        firstAttribute = attr1
        secondAttribute = attr2
        self.relation = relation
        self.multiplier = multiplier
        constant = c
        super.init()
    }

    /// The view that holds the constraint while it is active.
    private weak var _host: NSView?

    open var isActive: Bool {
        get { _host != nil }
        set {
            guard newValue != isActive else { return }
            if newValue {
                guard let host = _commonAncestor() else {
                    fatalError("Unable to activate a constraint whose items have no common ancestor")
                }
                _host = host
                host.addConstraint(self)
            } else {
                _host?.removeConstraint(self)
                _host = nil
            }
        }
    }

    private func _commonAncestor() -> NSView? {
        let first = _firstItem as? NSView
        guard let second = _secondItem as? NSView else { return first }
        guard let first else { return second }
        return first.ancestorShared(with: second)
    }

    open class func activate(_ constraints: [NSLayoutConstraint]) {
        for constraint in constraints { constraint.isActive = true }
    }

    open class func deactivate(_ constraints: [NSLayoutConstraint]) {
        for constraint in constraints { constraint.isActive = false }
    }
}

/// A layout attribute of a view, from which constraints are made.
@preconcurrency @MainActor open class NSLayoutAnchor<AnchorType: AnyObject>: NSObject {
    public private(set) weak var item: AnyObject?
    let _attribute: NSLayoutConstraint.Attribute

    public init(_item item: AnyObject, attribute: NSLayoutConstraint.Attribute) {
        self.item = item
        _attribute = attribute
        super.init()
    }

    open var name: String { "\(_attribute)" }

    private func _constraint(_ relation: NSLayoutConstraint.Relation, _ anchor: NSLayoutAnchor<AnchorType>, _ constant: CGFloat) -> NSLayoutConstraint {
        guard let item, let other = anchor.item else { fatalError("layout anchor outlived its view") }
        return NSLayoutConstraint(item: item, attribute: _attribute, relatedBy: relation, toItem: other,
                                  attribute: anchor._attribute, multiplier: 1, constant: constant)
    }

    open func constraint(equalTo anchor: NSLayoutAnchor<AnchorType>) -> NSLayoutConstraint { _constraint(.equal, anchor, 0) }
    open func constraint(greaterThanOrEqualTo anchor: NSLayoutAnchor<AnchorType>) -> NSLayoutConstraint { _constraint(.greaterThanOrEqual, anchor, 0) }
    open func constraint(lessThanOrEqualTo anchor: NSLayoutAnchor<AnchorType>) -> NSLayoutConstraint { _constraint(.lessThanOrEqual, anchor, 0) }
    open func constraint(equalTo anchor: NSLayoutAnchor<AnchorType>, constant c: CGFloat) -> NSLayoutConstraint { _constraint(.equal, anchor, c) }
    open func constraint(greaterThanOrEqualTo anchor: NSLayoutAnchor<AnchorType>, constant c: CGFloat) -> NSLayoutConstraint { _constraint(.greaterThanOrEqual, anchor, c) }
    open func constraint(lessThanOrEqualTo anchor: NSLayoutAnchor<AnchorType>, constant c: CGFloat) -> NSLayoutConstraint { _constraint(.lessThanOrEqual, anchor, c) }
}

/// A horizontal layout anchor.
@preconcurrency @MainActor open class NSLayoutXAxisAnchor: NSLayoutAnchor<NSLayoutXAxisAnchor> {}

/// A vertical layout anchor.
@preconcurrency @MainActor open class NSLayoutYAxisAnchor: NSLayoutAnchor<NSLayoutYAxisAnchor> {}

/// A width or height anchor, which can also be constrained to a constant.
@preconcurrency @MainActor open class NSLayoutDimension: NSLayoutAnchor<NSLayoutDimension> {
    private func _constant(_ relation: NSLayoutConstraint.Relation, _ constant: CGFloat) -> NSLayoutConstraint {
        guard let item else { fatalError("layout anchor outlived its view") }
        return NSLayoutConstraint(item: item, attribute: _attribute, relatedBy: relation, toItem: nil,
                                  attribute: .notAnAttribute, multiplier: 1, constant: constant)
    }

    private func _scaled(_ relation: NSLayoutConstraint.Relation, _ anchor: NSLayoutDimension, _ multiplier: CGFloat, _ constant: CGFloat) -> NSLayoutConstraint {
        guard let item, let other = anchor.item else { fatalError("layout anchor outlived its view") }
        return NSLayoutConstraint(item: item, attribute: _attribute, relatedBy: relation, toItem: other,
                                  attribute: anchor._attribute, multiplier: multiplier, constant: constant)
    }

    open func constraint(equalToConstant c: CGFloat) -> NSLayoutConstraint { _constant(.equal, c) }
    open func constraint(greaterThanOrEqualToConstant c: CGFloat) -> NSLayoutConstraint { _constant(.greaterThanOrEqual, c) }
    open func constraint(lessThanOrEqualToConstant c: CGFloat) -> NSLayoutConstraint { _constant(.lessThanOrEqual, c) }
    open func constraint(equalTo anchor: NSLayoutDimension, multiplier m: CGFloat) -> NSLayoutConstraint { _scaled(.equal, anchor, m, 0) }
    open func constraint(greaterThanOrEqualTo anchor: NSLayoutDimension, multiplier m: CGFloat) -> NSLayoutConstraint { _scaled(.greaterThanOrEqual, anchor, m, 0) }
    open func constraint(lessThanOrEqualTo anchor: NSLayoutDimension, multiplier m: CGFloat) -> NSLayoutConstraint { _scaled(.lessThanOrEqual, anchor, m, 0) }
    open func constraint(equalTo anchor: NSLayoutDimension, multiplier m: CGFloat, constant c: CGFloat) -> NSLayoutConstraint { _scaled(.equal, anchor, m, c) }
    open func constraint(greaterThanOrEqualTo anchor: NSLayoutDimension, multiplier m: CGFloat, constant c: CGFloat) -> NSLayoutConstraint { _scaled(.greaterThanOrEqual, anchor, m, c) }
    open func constraint(lessThanOrEqualTo anchor: NSLayoutDimension, multiplier m: CGFloat, constant c: CGFloat) -> NSLayoutConstraint { _scaled(.lessThanOrEqual, anchor, m, c) }
}
