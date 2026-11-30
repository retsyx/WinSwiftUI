import ShimSupport

/// A relationship between two layout attributes that Auto Layout must satisfy.
///
/// An active constraint is held by a view: the nearest common ancestor of its
/// items when activated, or the view it was added to. The layout engine
/// (AutoLayout/NSLayoutEngine.swift) solves the constraints of a view tree.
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

    /// Can be changed while the constraint is active; the next layout pass
    /// takes the new value.
    open var constant: CGFloat {
        didSet { if constant != oldValue { _host?.needsLayout = true } }
    }

    /// Can be changed while the constraint is active, but not between
    /// required and optional: AppKit raises an exception for that.
    open var priority: Priority = .required {
        didSet {
            guard priority != oldValue, let host = _host else { return }
            if (priority.rawValue >= 1000) != (oldValue.rawValue >= 1000) {
                fatalError("Mutating a priority from required to not on an installed constraint (or vice-versa) "
                    + "is not supported. You passed priority \(priority.rawValue) and the existing priority was "
                    + "\(oldValue.rawValue).")
            }
            host.needsLayout = true
        }
    }

    open var identifier: String?
    open var shouldBeArchived: Bool = false

    /// Raises, as AppKit does, for a pairing of attributes that means
    /// nothing: a location equal to a constant, attributes of different
    /// axes, a location with a size, or leading and trailing with left and
    /// right.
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
        if let problem = NSLayoutConstraint._invalidPairing(attr1, attr2, hasSecondItem: view2 != nil && multiplier != 0) {
            fatalError("Invalid constraint \(_summary): \(problem)")
        }
    }

    private enum _Axis { case horizontal, horizontalAbsolute, vertical, size, none }

    private static func _axis(_ attribute: Attribute) -> _Axis {
        switch attribute {
        case .leading, .trailing: return .horizontal
        case .left, .right, .centerX: return .horizontalAbsolute
        case .top, .bottom, .centerY, .firstBaseline, .lastBaseline: return .vertical
        case .width, .height: return .size
        case .notAnAttribute: return .none
        }
    }

    private static func _invalidPairing(_ first: Attribute, _ second: Attribute, hasSecondItem: Bool) -> String? {
        let a = _axis(first)
        let b = _axis(second)
        if a == .none { return "the first attribute cannot be notAnAttribute" }
        if !hasSecondItem || b == .none {
            return a == .size ? nil : "a constraint cannot make a location equal to a constant"
        }
        if a == .size || b == .size { return a == b ? nil : "a size cannot be related to a location" }
        if a == b { return nil }
        // centerX goes with either kind of horizontal attribute.
        if first == .centerX || second == .centerX, a != .vertical, b != .vertical { return nil }
        if (a == .horizontal && b == .horizontalAbsolute) || (a == .horizontalAbsolute && b == .horizontal) {
            return "leading and trailing cannot be related to left and right"
        }
        return "attributes of different axes cannot be related"
    }

    /// The view that holds the constraint while it is active. Set by
    /// `NSView.addConstraint(_:)` and cleared by `removeConstraint(_:)`.
    weak var _host: NSView? {
        didSet {
            guard _host != nil, oldValue == nil else { return }
            NSLayoutConstraint._activations += 1
            _activationOrder = NSLayoutConstraint._activations
        }
    }

    /// When the constraint was last activated, counted across all
    /// constraints. The engine adds constraints in this order, as AppKit's
    /// adds them when they are activated, which decides which constraint of
    /// a conflict is broken: the one activated last.
    private(set) var _activationOrder = 0
    private static var _activations = 0

    open var isActive: Bool {
        get { _host != nil }
        set {
            guard newValue != isActive else { return }
            if newValue {
                guard let host = _commonAncestor() else {
                    fatalError("Unable to activate constraint \(_summary) because its items have no common ancestor. "
                        + "Does the constraint reference items in different view hierarchies? That's illegal.")
                }
                host.addConstraint(self)
            } else {
                _host?.removeConstraint(self)
            }
        }
    }

    /// The nearest common ancestor of the items. A layout guide stands for
    /// its owning view.
    private func _commonAncestor() -> NSView? {
        guard let first = _NSLayoutEngine.view(of: _firstItem) else { return nil }
        guard let secondItem = _secondItem else { return first }
        guard let second = _NSLayoutEngine.view(of: secondItem) else { return nil }
        return first.ancestorShared(with: second)
    }

    /// The constraint as diagnostics show it, such as
    /// `NSStackView.trailing <= MyView.trailing - 8`.
    var _summary: String {
        func item(_ object: AnyObject?, _ attribute: Attribute) -> String {
            guard let object else { return "(released)" }
            return "\(type(of: object)).\(attribute)"
        }
        let symbol: String
        switch relation {
        case .lessThanOrEqual: symbol = "<="
        case .equal: symbol = "=="
        case .greaterThanOrEqual: symbol = ">="
        }
        var text = (identifier.map { "'\($0)' " } ?? "") + item(_firstItem, firstAttribute) + " " + symbol
        if _secondItem != nil {
            text += " " + item(_secondItem, secondAttribute)
            if multiplier != 1 { text += " * \(multiplier)" }
            if constant != 0 { text += constant < 0 ? " - \(-constant)" : " + \(constant)" }
        } else {
            text += " \(constant)"
        }
        if priority.rawValue < 1000 { text += " @\(priority.rawValue)" }
        return text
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
