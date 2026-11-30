import ShimSupport

/// A path of straight and curved segments that can be stroked, filled and
/// used for clipping.
///
/// The path's elements and its stroke settings are stored here. Appending
/// curves for ovals, rounded rectangles and arcs, hit testing and drawing are
/// the renderer's.
open class NSBezierPath: NSObject, NSCopying {
    /// One element of a path with its points: one for a move or a line, three
    /// for a curve (two control points, then the end point), none for a close.
    struct _Element {
        var type: ElementType
        var points: [NSPoint]
    }

    private var _elements: [_Element] = []
    private var _subpathStart: NSPoint?
    private var _current: NSPoint?

    // MARK: Creating paths

    public override init() { super.init() }

    public convenience init(rect: NSRect) {
        self.init()
        appendRect(rect)
    }

    public convenience init(ovalIn rect: NSRect) {
        self.init()
        appendOval(in: rect)
    }

    public convenience init(roundedRect rect: NSRect, xRadius: CGFloat, yRadius: CGFloat) {
        self.init()
        appendRoundedRect(rect, xRadius: xRadius, yRadius: yRadius)
    }

    public convenience init(cgPath: CGPath) { unimplemented() }

    // MARK: Stroke and fill settings

    open class var defaultLineWidth: CGFloat {
        get { _defaults.lineWidth }
        set { _defaults.lineWidth = newValue }
    }

    open class var defaultMiterLimit: CGFloat {
        get { _defaults.miterLimit }
        set { _defaults.miterLimit = newValue }
    }

    open class var defaultFlatness: CGFloat {
        get { _defaults.flatness }
        set { _defaults.flatness = newValue }
    }

    open class var defaultWindingRule: WindingRule {
        get { _defaults.windingRule }
        set { _defaults.windingRule = newValue }
    }

    open class var defaultLineCapStyle: LineCapStyle {
        get { _defaults.lineCapStyle }
        set { _defaults.lineCapStyle = newValue }
    }

    open class var defaultLineJoinStyle: LineJoinStyle {
        get { _defaults.lineJoinStyle }
        set { _defaults.lineJoinStyle = newValue }
    }

    private struct _Defaults {
        var lineWidth: CGFloat = 1
        var miterLimit: CGFloat = 10
        var flatness: CGFloat = 0.6
        var windingRule: WindingRule = .nonZero
        var lineCapStyle: LineCapStyle = .butt
        var lineJoinStyle: LineJoinStyle = .miter
    }

    private nonisolated(unsafe) static var _defaults = _Defaults()

    open var lineWidth: CGFloat = NSBezierPath.defaultLineWidth
    open var miterLimit: CGFloat = NSBezierPath.defaultMiterLimit
    open var flatness: CGFloat = NSBezierPath.defaultFlatness
    open var windingRule: WindingRule = NSBezierPath.defaultWindingRule
    open var lineCapStyle: LineCapStyle = NSBezierPath.defaultLineCapStyle
    open var lineJoinStyle: LineJoinStyle = NSBezierPath.defaultLineJoinStyle

    private var _dash: (pattern: [CGFloat], phase: CGFloat) = ([], 0)

    open func setLineDash(_ pattern: UnsafePointer<CGFloat>?, count: Int, phase: CGFloat) {
        _dash = (pattern.map { Array(UnsafeBufferPointer(start: $0, count: count)) } ?? [], phase)
    }

    open func getLineDash(_ pattern: UnsafeMutablePointer<CGFloat>?, count: UnsafeMutablePointer<Int>?, phase: UnsafeMutablePointer<CGFloat>?) {
        if let pattern {
            for (index, value) in _dash.pattern.enumerated() { pattern[index] = value }
        }
        count?.pointee = _dash.pattern.count
        phase?.pointee = _dash.phase
    }

    // MARK: Building a path

    open func move(to point: NSPoint) {
        _elements.append(_Element(type: .moveTo, points: [point]))
        _subpathStart = point
        _current = point
    }

    open func line(to point: NSPoint) {
        precondition(_current != nil, "NSBezierPath.line(to:) needs a current point")
        _elements.append(_Element(type: .lineTo, points: [point]))
        _current = point
    }

    open func curve(to endPoint: NSPoint, controlPoint1: NSPoint, controlPoint2: NSPoint) {
        precondition(_current != nil, "NSBezierPath.curve(to:controlPoint1:controlPoint2:) needs a current point")
        _elements.append(_Element(type: .curveTo, points: [controlPoint1, controlPoint2, endPoint]))
        _current = endPoint
    }

    /// Closes the current subpath with a line to its first point, which
    /// becomes the current point.
    open func close() {
        guard let start = _subpathStart else { return }
        _elements.append(_Element(type: .closePath, points: []))
        _current = start
    }

    open func removeAllPoints() {
        _elements.removeAll()
        _subpathStart = nil
        _current = nil
    }

    open func relativeMove(to point: NSPoint) {
        guard let current = _current else { preconditionFailure("NSBezierPath.relativeMove(to:) needs a current point") }
        move(to: NSPoint(x: current.x + point.x, y: current.y + point.y))
    }

    open func relativeLine(to point: NSPoint) {
        guard let current = _current else { preconditionFailure("NSBezierPath.relativeLine(to:) needs a current point") }
        line(to: NSPoint(x: current.x + point.x, y: current.y + point.y))
    }

    /// Appends a rectangle as a closed subpath, starting at its origin.
    open func appendRect(_ rect: NSRect) {
        move(to: NSPoint(x: rect.minX, y: rect.minY))
        line(to: NSPoint(x: rect.maxX, y: rect.minY))
        line(to: NSPoint(x: rect.maxX, y: rect.maxY))
        line(to: NSPoint(x: rect.minX, y: rect.maxY))
        close()
    }

    open func appendOval(in rect: NSRect) { unimplemented() }
    open func appendRoundedRect(_ rect: NSRect, xRadius: CGFloat, yRadius: CGFloat) { unimplemented() }

    open func appendArc(withCenter center: NSPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool) {
        unimplemented()
    }

    open func appendArc(withCenter center: NSPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat) {
        appendArc(withCenter: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
    }

    open func appendArc(from point1: NSPoint, to point2: NSPoint, radius: CGFloat) { unimplemented() }

    /// Appends a polyline through `points`, starting a subpath if there is none.
    open func appendPoints(_ points: UnsafeMutablePointer<NSPoint>, count: Int) {
        for index in 0..<count {
            if _current == nil { move(to: points[index]) } else { line(to: points[index]) }
        }
    }

    /// Appends another path's elements.
    open func append(_ path: NSBezierPath) {
        _elements.append(contentsOf: path._elements)
        if let start = path._subpathStart { _subpathStart = start }
        if let current = path._current { _current = current }
    }

    /// Applies an affine transform to every point of the path.
    open func transform(using transform: AffineTransform) {
        func apply(_ point: NSPoint) -> NSPoint { transform.transform(point) }
        for index in _elements.indices {
            _elements[index].points = _elements[index].points.map(apply)
        }
        _subpathStart = _subpathStart.map(apply)
        _current = _current.map(apply)
    }

    // MARK: Inspecting a path

    open var isEmpty: Bool { _elements.isEmpty }
    open var elementCount: Int { _elements.count }

    open var currentPoint: NSPoint {
        guard let current = _current else { preconditionFailure("NSBezierPath.currentPoint: the path is empty") }
        return current
    }

    open func element(at index: Int) -> ElementType { _elements[index].type }

    /// The type of the element at `index`, with its points copied to
    /// `points`: one for a move or a line, three for a curve.
    open func element(at index: Int, associatedPoints points: UnsafeMutablePointer<NSPoint>?) -> ElementType {
        let element = _elements[index]
        if let points {
            for (offset, point) in element.points.enumerated() { points[offset] = point }
        }
        return element.type
    }

    /// The smallest rectangle that holds every point of the path, control
    /// points included.
    open var controlPointBounds: NSRect {
        let points = _elements.flatMap(\.points)
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points.dropFirst() {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// The smallest rectangle that holds the path itself. For a path with no
    /// curves this is the control point bounds.
    open var bounds: NSRect {
        if _elements.contains(where: { $0.type == .curveTo }) { unimplemented("bounds of a path with curves") }
        return controlPointBounds
    }

    /// Whether filling the path would paint `point`.
    open func contains(_ point: NSPoint) -> Bool { unimplemented() }

    open var cgPath: CGPath { unimplemented() }

    // MARK: Drawing

    open func stroke() { unimplemented() }
    open func fill() { unimplemented() }

    /// Intersects the current clipping path with this path.
    open func addClip() { unimplemented() }

    /// Replaces the current clipping path with this path.
    open func setClip() { unimplemented() }

    open class func fill(_ rect: NSRect) { NSBezierPath(rect: rect).fill() }
    open class func stroke(_ rect: NSRect) { NSBezierPath(rect: rect).stroke() }
    open class func clip(_ rect: NSRect) { NSBezierPath(rect: rect).addClip() }

    open class func strokeLine(from point1: NSPoint, to point2: NSPoint) {
        let path = NSBezierPath()
        path.move(to: point1)
        path.line(to: point2)
        path.stroke()
    }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = NSBezierPath()
        copy._elements = _elements
        copy._subpathStart = _subpathStart
        copy._current = _current
        copy._dash = _dash
        copy.lineWidth = lineWidth
        copy.miterLimit = miterLimit
        copy.flatness = flatness
        copy.windingRule = windingRule
        copy.lineCapStyle = lineCapStyle
        copy.lineJoinStyle = lineJoinStyle
        return copy
    }
}

/// A destination for drawing, with a stack of saved graphics states.
open class NSGraphicsContext: NSObject {
    public init(cgContext graphicsPort: CGContext, flipped initialFlippedState: Bool) {
        cgContext = graphicsPort
        isFlipped = initialFlippedState
        super.init()
    }

    public let cgContext: CGContext
    public let isFlipped: Bool
    open var shouldAntialias: Bool = true
    open var compositingOperation: NSCompositingOperation = .sourceOver
    open var patternPhase: NSPoint = .zero

    /// The context that drawing on this thread goes to.
    open class var current: NSGraphicsContext? {
        get { unimplemented() }
        set { unimplemented() }
    }

    /// Saves the current context's graphics state.
    open class func saveGraphicsState() { unimplemented() }

    /// Restores the current context's most recently saved graphics state.
    open class func restoreGraphicsState() { unimplemented() }

    open func saveGraphicsState() { unimplemented() }
    open func restoreGraphicsState() { unimplemented() }
    open func flushGraphics() { unimplemented() }
}

extension NSAffineTransform {
    /// Appends this transform to the current graphics context's.
    public func concat() { unimplemented() }

    /// Replaces the current graphics context's transform with this one.
    public func set() { unimplemented() }

    /// A copy of `path` with this transform applied.
    public func transform(_ path: NSBezierPath) -> NSBezierPath {
        guard let copy = path.copy() as? NSBezierPath else { return path }
        let matrix = transformStruct
        copy.transform(using: AffineTransform(m11: matrix.m11, m12: matrix.m12, m21: matrix.m21, m22: matrix.m22,
                                              tX: matrix.tX, tY: matrix.tY))
        return copy
    }
}

/// The pointer's image and hot spot.
@preconcurrency @MainActor open class NSCursor: NSObject {
    enum _Kind {
        case system(String)
        case custom(NSImage, NSPoint)
    }

    let _kind: _Kind

    private init(_ name: String) {
        _kind = .system(name)
        super.init()
    }

    public init(image newImage: NSImage, hotSpot point: NSPoint) {
        _kind = .custom(newImage, point)
        super.init()
    }

    public static let arrow = NSCursor("arrow")
    public static let iBeam = NSCursor("iBeam")
    public static let crosshair = NSCursor("crosshair")
    public static let closedHand = NSCursor("closedHand")
    public static let openHand = NSCursor("openHand")
    public static let pointingHand = NSCursor("pointingHand")
    public static let resizeLeft = NSCursor("resizeLeft")
    public static let resizeRight = NSCursor("resizeRight")
    public static let resizeLeftRight = NSCursor("resizeLeftRight")
    public static let resizeUp = NSCursor("resizeUp")
    public static let resizeDown = NSCursor("resizeDown")
    public static let resizeUpDown = NSCursor("resizeUpDown")
    public static let disappearingItem = NSCursor("disappearingItem")
    public static let operationNotAllowed = NSCursor("operationNotAllowed")
    public static let dragLink = NSCursor("dragLink")
    public static let dragCopy = NSCursor("dragCopy")
    public static let contextualMenu = NSCursor("contextualMenu")
    public static let iBeamCursorForVerticalLayout = NSCursor("iBeamCursorForVerticalLayout")

    /// The cursor the application last set.
    open class var current: NSCursor { unimplemented() }

    open var image: NSImage {
        guard case .custom(let image, _) = _kind else { unimplemented("the image of a system cursor") }
        return image
    }

    open var hotSpot: NSPoint {
        guard case .custom(_, let point) = _kind else { unimplemented("the hot spot of a system cursor") }
        return point
    }

    /// Makes this the current cursor.
    open func set() { unimplemented() }

    /// Makes this the current cursor and remembers the one it replaces.
    open func push() { unimplemented() }

    /// Restores the cursor that the last `push()` replaced.
    open func pop() { unimplemented() }
    open class func pop() { unimplemented() }
    open class func hide() { unimplemented() }
    open class func unhide() { unimplemented() }
    open class func setHiddenUntilMouseMoves(_ flag: Bool) { unimplemented() }
}
