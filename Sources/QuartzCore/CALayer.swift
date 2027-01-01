// CALayer: the subset that holds geometry, appearance, shadows and the layer
// tree.
//
// These are stored properties and tree bookkeeping. A layer does not draw
// itself: the AppKit shim shows a view's layer and its sublayers, reading
// this state when it commits layer changes at the end of a turn of the run
// loop (AppKit's Runtime/LayerTree.swift). Nothing is animated: a change is
// shown, whole, at that commit (see CATransaction.swift).

import ShimSupport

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
        transform = other.transform
        sublayerTransform = other.sublayerTransform
        isGeometryFlipped = other.isGeometryFlipped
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
        shadowColor = other.shadowColor
        shadowOpacity = other.shadowOpacity
        shadowRadius = other.shadowRadius
        shadowOffset = other.shadowOffset
        shadowPath = other.shadowPath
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

    /// The transform applied to the layer, about its anchor point, in its
    /// superlayer's coordinates. It is drawn as it moves the plane of the
    /// layer; perspective (m14, m24) is left out.
    open var transform: CATransform3D = CATransform3DIdentity

    /// The transform applied to the sublayers, about the layer's anchor point.
    open var sublayerTransform: CATransform3D = CATransform3DIdentity

    /// The layer's transform as an affine transform.
    open func affineTransform() -> CGAffineTransform {
        CATransform3DGetAffineTransform(transform)
    }

    open func setAffineTransform(_ m: CGAffineTransform) {
        transform = CATransform3DMakeAffineTransform(m)
    }

    /// Whether the layer's own coordinates, in which its sublayers are placed
    /// and its path or contents are laid out, have y growing the other way
    /// from its superlayer's. The layer's contents are still drawn upright.
    /// A view's backing layer has it as AppKit sets it (NSView.wantsLayer).
    open var isGeometryFlipped: Bool = false

    /// Whether the layer's contents are drawn flipped to stay upright: true
    /// when the layer or an odd number of its superlayers is geometry-flipped.
    open func contentsAreFlipped() -> Bool {
        var flipped = false
        var layer: CALayer? = self
        while let current = layer {
            if current.isGeometryFlipped { flipped.toggle() }
            layer = current.superlayer
        }
        return flipped
    }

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
    /// The layer's opacity, applied to it and its sublayers as one group.
    open var opacity: Float = 1
    /// Whether the layer's contents, sublayers and shadow are clipped to its
    /// bounds, rounded by the corner radius.
    open var masksToBounds: Bool = false
    /// Whether the content covers the bounds completely with opaque pixels.
    open var isOpaque: Bool = false
    open var backgroundColor: CGColor?
    open var cornerRadius: CGFloat = 0
    open var borderWidth: CGFloat = 0
    open var borderColor: CGColor? = .black

    /// What the layer shows over its background: a CGImage or, in AppKit, an
    /// NSImage. Anything else shows nothing.
    open var contents: Any?
    /// The number of content pixels per point: a CGImage in `contents` is
    /// its pixel size divided by this, in points.
    open var contentsScale: CGFloat = 1
    /// How the contents are placed in the bounds. The positions name the
    /// layer's own coordinates: `top` is the edge where y is greatest.
    open var contentsGravity: CALayerContentsGravity = .resize
    open var needsDisplayOnBoundsChange: Bool = false

    // MARK: Shadow

    /// The colour of the shadow. Opaque black by default.
    open var shadowColor: CGColor? = .black
    /// How opaque the shadow is, 0 to 1. 0 by default, which shows none.
    open var shadowOpacity: Float = 0
    /// The blur radius of the shadow, in points: the standard deviation of
    /// its Gaussian blur. 3 by default.
    open var shadowRadius: CGFloat = 3
    /// Where the shadow lies from the layer, in the layer's coordinates:
    /// (0, -3) by default, below the layer where y grows upward.
    open var shadowOffset = CGSize(width: 0, height: -3)
    /// The shape of the shadow, filled with the non-zero winding rule, in
    /// place of the shape of what the layer draws. Nil by default.
    open var shadowPath: CGPath? {
        get { _shadowPath }
        // Kept as a copy, so that a mutable path changed later does not change it.
        set { _shadowPath = newValue?.copy() }
    }

    private var _shadowPath: CGPath?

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

    /// Draws the layer and its sublayers into a context, in the layer's
    /// coordinates. A layer does not draw itself here: the platform shows a
    /// view's layer, and renders what it shows. No other layer can be drawn.
    open func render(in ctx: CGContext) {
        guard let _renderContents else {
            unimplemented("CALayer.render(in:) of a layer that is not a view's")
        }
        _renderContents(ctx)
    }

    /// Draws what shows the layer, which AppKit sets for a view's layer.
    package var _renderContents: ((CGContext) -> Void)?
}
