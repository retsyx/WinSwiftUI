// CAShapeLayer: a layer that draws a path.
//
// The shape is drawn between the layer's contents and its first sublayer:
// filled, then stroked. Like every layer it is drawn by the AppKit shim
// (Runtime/LayerTree.swift).

/// The rule that decides which points a shape layer's path fills.
public struct CAShapeLayerFillRule: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let nonZero = CAShapeLayerFillRule(rawValue: "non-zero")
    public static let evenOdd = CAShapeLayerFillRule(rawValue: "even-odd")
}

/// The shape of the ends of a shape layer's stroked lines.
public struct CAShapeLayerLineCap: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let butt = CAShapeLayerLineCap(rawValue: "butt")
    public static let round = CAShapeLayerLineCap(rawValue: "round")
    public static let square = CAShapeLayerLineCap(rawValue: "square")
}

/// The shape of the corners of a shape layer's stroked lines.
public struct CAShapeLayerLineJoin: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let miter = CAShapeLayerLineJoin(rawValue: "miter")
    public static let round = CAShapeLayerLineJoin(rawValue: "round")
    public static let bevel = CAShapeLayerLineJoin(rawValue: "bevel")
}

/// A layer that fills and strokes a path, in its own coordinates.
open class CAShapeLayer: CALayer {
    public override init() {
        super.init()
    }

    public override init(layer: Any) {
        super.init(layer: layer)
        guard let other = layer as? CAShapeLayer else { return }
        path = other.path
        fillColor = other.fillColor
        fillRule = other.fillRule
        strokeColor = other.strokeColor
        strokeStart = other.strokeStart
        strokeEnd = other.strokeEnd
        lineWidth = other.lineWidth
        miterLimit = other.miterLimit
        lineCap = other.lineCap
        lineJoin = other.lineJoin
        lineDashPhase = other.lineDashPhase
        lineDashPattern = other.lineDashPattern
    }

    /// The path drawn. Nil, the default, draws nothing.
    open var path: CGPath? {
        get { _path }
        // Kept as a copy, so that a mutable path changed later does not change it.
        set { _path = newValue?.copy() }
    }

    private var _path: CGPath?

    /// The colour the path is filled with: opaque black by default; nil
    /// fills nothing.
    open var fillColor: CGColor? = .black
    open var fillRule: CAShapeLayerFillRule = .nonZero
    /// The colour the path is stroked with: nil, the default, strokes nothing.
    open var strokeColor: CGColor?
    /// Where along the path, as a fraction of its length from 0 to 1, the
    /// stroke starts. 0 by default.
    open var strokeStart: CGFloat = 0
    /// Where along the path the stroke ends. 1 by default.
    open var strokeEnd: CGFloat = 1
    open var lineWidth: CGFloat = 1
    /// How far a mitred corner may reach, in multiples of half the line
    /// width, before it is bevelled instead. 10 by default.
    open var miterLimit: CGFloat = 10
    open var lineCap: CAShapeLayerLineCap = .butt
    open var lineJoin: CAShapeLayerLineJoin = .miter
    /// How far into the dash pattern the stroke starts.
    open var lineDashPhase: CGFloat = 0
    /// The lengths of the painted and unpainted parts of the stroke, in turn;
    /// nil or empty for a solid line.
    open var lineDashPattern: [NSNumber]?
}
