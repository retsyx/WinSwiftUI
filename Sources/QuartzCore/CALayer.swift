// CALayer: the subset that holds geometry, appearance and the layer tree.
//
// These are stored properties and tree bookkeeping. Nothing composites a
// layer yet; the object that shows a layer on screen reads this state.

/// How a layer's contents are placed in its bounds.
public struct CALayerContentsGravity: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let center = CALayerContentsGravity(rawValue: "center")
    public static let top = CALayerContentsGravity(rawValue: "top")
    public static let bottom = CALayerContentsGravity(rawValue: "bottom")
    public static let left = CALayerContentsGravity(rawValue: "left")
    public static let right = CALayerContentsGravity(rawValue: "right")
    public static let topLeft = CALayerContentsGravity(rawValue: "topLeft")
    public static let topRight = CALayerContentsGravity(rawValue: "topRight")
    public static let bottomLeft = CALayerContentsGravity(rawValue: "bottomLeft")
    public static let bottomRight = CALayerContentsGravity(rawValue: "bottomRight")
    public static let resize = CALayerContentsGravity(rawValue: "resize")
    public static let resizeAspect = CALayerContentsGravity(rawValue: "resizeAspect")
    public static let resizeAspectFill = CALayerContentsGravity(rawValue: "resizeAspectFill")
}

/// A rectangle of visual content with a place in a tree of layers.
open class CALayer: NSObject {
    public override init() {
        super.init()
    }

    /// A layer that copies the properties of another, as Core Animation does
    /// for presentation copies. Sublayers are not copied.
    public init(layer: Any) {
        super.init()
        guard let other = layer as? CALayer else { return }
        bounds = other.bounds
        position = other.position
        zPosition = other.zPosition
        anchorPoint = other.anchorPoint
        isHidden = other.isHidden
        masksToBounds = other.masksToBounds
        contents = other.contents
        contentsScale = other.contentsScale
        contentsGravity = other.contentsGravity
        isOpaque = other.isOpaque
        needsDisplayOnBoundsChange = other.needsDisplayOnBoundsChange
        backgroundColor = other.backgroundColor
        cornerRadius = other.cornerRadius
        borderWidth = other.borderWidth
        borderColor = other.borderColor
        opacity = other.opacity
        name = other.name
    }

    // MARK: Geometry

    /// The layer's rectangle in its own coordinates.
    open var bounds: CGRect = .zero

    /// Where the anchor point lies in the superlayer's coordinates.
    open var position: CGPoint = .zero

    open var zPosition: CGFloat = 0

    /// The point of the bounds that `position` places, in unit coordinates.
    open var anchorPoint = CGPoint(x: 0.5, y: 0.5)

    /// The layer's rectangle in its superlayer's coordinates, derived from
    /// `bounds`, `position` and `anchorPoint`.
    open var frame: CGRect {
        get {
            CGRect(x: position.x - anchorPoint.x * bounds.width, y: position.y - anchorPoint.y * bounds.height,
                   width: bounds.width, height: bounds.height)
        }
        set {
            bounds.size = newValue.size
            position = CGPoint(x: newValue.minX + anchorPoint.x * newValue.width,
                               y: newValue.minY + anchorPoint.y * newValue.height)
        }
    }

    // MARK: Appearance

    open var isHidden: Bool = false
    open var opacity: Float = 1
    /// Whether sublayers are clipped to the bounds.
    open var masksToBounds: Bool = false
    /// Whether the content covers the bounds completely with opaque pixels.
    open var isOpaque: Bool = false
    open var backgroundColor: CGColor?
    open var cornerRadius: CGFloat = 0
    open var borderWidth: CGFloat = 0
    open var borderColor: CGColor? = .black

    /// What the layer shows: usually a CGImage.
    open var contents: Any?
    /// The number of content pixels per point.
    open var contentsScale: CGFloat = 1
    open var contentsGravity: CALayerContentsGravity = .resize
    open var needsDisplayOnBoundsChange: Bool = false

    open var name: String?

    // MARK: The layer tree

    /// The layer that contains this one.
    open private(set) weak var superlayer: CALayer?

    private var children: [CALayer] = []

    /// The layers this one contains, back to front, or nil when it has none.
    open var sublayers: [CALayer]? {
        get { children.isEmpty ? nil : children }
        set {
            for child in children { child.superlayer = nil }
            children = []
            for child in newValue ?? [] { addSublayer(child) }
        }
    }

    /// Adds a layer in front of the other sublayers, taking it out of any
    /// tree it was in.
    open func addSublayer(_ layer: CALayer) {
        layer.removeFromSuperlayer()
        layer.superlayer = self
        children.append(layer)
    }

    /// Adds a layer at an index among the sublayers.
    open func insertSublayer(_ layer: CALayer, at idx: UInt32) {
        layer.removeFromSuperlayer()
        layer.superlayer = self
        children.insert(layer, at: min(Int(idx), children.count))
    }

    /// Adds a layer just behind a sibling, or in front of every sublayer when
    /// `sibling` is nil.
    open func insertSublayer(_ layer: CALayer, below sibling: CALayer?) {
        layer.removeFromSuperlayer()
        layer.superlayer = self
        children.insert(layer, at: sibling.flatMap { target in children.firstIndex { $0 === target } } ?? children.count)
    }

    /// Adds a layer just in front of a sibling, or in front of every sublayer
    /// when `sibling` is nil.
    open func insertSublayer(_ layer: CALayer, above sibling: CALayer?) {
        layer.removeFromSuperlayer()
        layer.superlayer = self
        let index = sibling.flatMap { target in children.firstIndex { $0 === target } }.map { $0 + 1 }
        children.insert(layer, at: index ?? children.count)
    }

    /// Puts `newLayer` where `oldLayer` is among the sublayers.
    open func replaceSublayer(_ oldLayer: CALayer, with newLayer: CALayer) {
        guard oldLayer !== newLayer, oldLayer.superlayer === self else { return }
        newLayer.removeFromSuperlayer()
        guard let index = children.firstIndex(where: { $0 === oldLayer }) else { return }
        oldLayer.superlayer = nil
        newLayer.superlayer = self
        children[index] = newLayer
    }

    open func removeFromSuperlayer() {
        guard let parent = superlayer else { return }
        parent.children.removeAll { $0 === self }
        superlayer = nil
    }
}
