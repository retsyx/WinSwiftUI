import ShimSupport
import WSUPlatform

/// A path of straight and curved segments that can be stroked, filled and
/// used for clipping.
///
/// The path's elements and its stroke settings are stored here. Stroking,
/// filling and clipping record into the current graphics context.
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

    public convenience init(cgPath: CGPath) {
        self.init()
        cgPath.applyWithBlock { pointer in
            let element = pointer.pointee
            switch element.type {
            case .moveToPoint: move(to: element.points[0])
            case .addLineToPoint: line(to: element.points[0])
            case .addQuadCurveToPoint:
                // The cubic with the same shape as a quadratic curve.
                let from = currentPoint, control = element.points[0], end = element.points[1]
                curve(to: end,
                      controlPoint1: NSPoint(x: from.x + 2 / 3 * (control.x - from.x), y: from.y + 2 / 3 * (control.y - from.y)),
                      controlPoint2: NSPoint(x: end.x + 2 / 3 * (control.x - end.x), y: end.y + 2 / 3 * (control.y - end.y)))
            case .addCurveToPoint:
                curve(to: element.points[2], controlPoint1: element.points[0], controlPoint2: element.points[1])
            case .closeSubpath: close()
            @unknown default: break
            }
        }
    }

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

    /// The distance of a cubic Bézier's control points from its end points
    /// that makes it the closest fit to a quarter circle of radius 1.
    private static let _kappa: CGFloat = 0.552_284_749_830_793_4

    /// Appends an ellipse as a closed subpath of four curves, starting at
    /// its rightmost point and going counterclockwise.
    open func appendOval(in rect: NSRect) {
        let rx = rect.width / 2, ry = rect.height / 2
        let cx = rect.midX, cy = rect.midY
        let ox = rx * NSBezierPath._kappa, oy = ry * NSBezierPath._kappa
        move(to: NSPoint(x: cx + rx, y: cy))
        curve(to: NSPoint(x: cx, y: cy + ry), controlPoint1: NSPoint(x: cx + rx, y: cy + oy), controlPoint2: NSPoint(x: cx + ox, y: cy + ry))
        curve(to: NSPoint(x: cx - rx, y: cy), controlPoint1: NSPoint(x: cx - ox, y: cy + ry), controlPoint2: NSPoint(x: cx - rx, y: cy + oy))
        curve(to: NSPoint(x: cx, y: cy - ry), controlPoint1: NSPoint(x: cx - rx, y: cy - oy), controlPoint2: NSPoint(x: cx - ox, y: cy - ry))
        curve(to: NSPoint(x: cx + rx, y: cy), controlPoint1: NSPoint(x: cx + ox, y: cy - ry), controlPoint2: NSPoint(x: cx + rx, y: cy - oy))
        close()
    }

    /// Appends a rectangle with elliptical corners as a closed subpath. A
    /// radius larger than half the rectangle's side is reduced to it.
    open func appendRoundedRect(_ rect: NSRect, xRadius: CGFloat, yRadius: CGFloat) {
        let rx = min(max(0, xRadius), rect.width / 2), ry = min(max(0, yRadius), rect.height / 2)
        guard rx > 0, ry > 0 else {
            appendRect(rect)
            return
        }
        let ox = rx * (1 - NSBezierPath._kappa), oy = ry * (1 - NSBezierPath._kappa)
        move(to: NSPoint(x: rect.minX + rx, y: rect.minY))
        line(to: NSPoint(x: rect.maxX - rx, y: rect.minY))
        curve(to: NSPoint(x: rect.maxX, y: rect.minY + ry),
              controlPoint1: NSPoint(x: rect.maxX - ox, y: rect.minY), controlPoint2: NSPoint(x: rect.maxX, y: rect.minY + oy))
        line(to: NSPoint(x: rect.maxX, y: rect.maxY - ry))
        curve(to: NSPoint(x: rect.maxX - rx, y: rect.maxY),
              controlPoint1: NSPoint(x: rect.maxX, y: rect.maxY - oy), controlPoint2: NSPoint(x: rect.maxX - ox, y: rect.maxY))
        line(to: NSPoint(x: rect.minX + rx, y: rect.maxY))
        curve(to: NSPoint(x: rect.minX, y: rect.maxY - ry),
              controlPoint1: NSPoint(x: rect.minX + ox, y: rect.maxY), controlPoint2: NSPoint(x: rect.minX, y: rect.maxY - oy))
        line(to: NSPoint(x: rect.minX, y: rect.minY + ry))
        curve(to: NSPoint(x: rect.minX + rx, y: rect.minY),
              controlPoint1: NSPoint(x: rect.minX, y: rect.minY + oy), controlPoint2: NSPoint(x: rect.minX + ox, y: rect.minY))
        close()
    }

    /// Appends an arc of a circle, with a line to its start from the current
    /// point if there is one. Angles are in degrees, counterclockwise from
    /// the positive x axis. The arc is made of curves of a quarter circle or
    /// less.
    open func appendArc(withCenter center: NSPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool) {
        let start = startAngle * .pi / 180
        let raw = (endAngle - startAngle) * .pi / 180
        // The arc runs from the start angle to the end angle in the asked
        // direction, never more than a full turn.
        let turn = 2 * CGFloat.pi
        let sweep: CGFloat
        if abs(raw) >= turn {
            sweep = clockwise ? -turn : turn
        } else if clockwise {
            sweep = raw > 0 ? raw - turn : raw
        } else {
            sweep = raw < 0 ? raw + turn : raw
        }
        func point(_ angle: CGFloat) -> NSPoint {
            NSPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }
        let first = point(start)
        if _current == nil { move(to: first) } else { line(to: first) }
        let segments = max(1, Int((abs(sweep) / (.pi / 2)).rounded(.up)))
        let step = sweep / CGFloat(segments)
        // The control distance for an arc of `step` radians.
        let handle = 4 / 3 * tan(step / 4) * radius
        for index in 0..<segments {
            let a0 = start + CGFloat(index) * step, a1 = a0 + step
            let p0 = point(a0), p1 = point(a1)
            curve(to: p1,
                  controlPoint1: NSPoint(x: p0.x - handle * sin(a0), y: p0.y + handle * cos(a0)),
                  controlPoint2: NSPoint(x: p1.x + handle * sin(a1), y: p1.y - handle * cos(a1)))
        }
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
        guard _elements.contains(where: { $0.type == .curveTo }) else { return controlPointBounds }
        // A curve lies inside its control points but need not reach them:
        // its extent is its end points and the points where its derivative
        // is zero on either axis.
        var points: [NSPoint] = []
        var current = NSPoint.zero, start = NSPoint.zero
        for element in _elements {
            switch element.type {
            case .moveTo:
                current = element.points[0]
                start = current
                points.append(current)
            case .lineTo:
                current = element.points[0]
                points.append(current)
            case .curveTo:
                let p0 = current, p1 = element.points[0], p2 = element.points[1], p3 = element.points[2]
                func at(_ t: CGFloat) -> NSPoint {
                    let u = 1 - t
                    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                    return NSPoint(x: a * p0.x + b * p1.x + c * p2.x + d * p3.x, y: a * p0.y + b * p1.y + c * p2.y + d * p3.y)
                }
                func extrema(_ v0: CGFloat, _ v1: CGFloat, _ v2: CGFloat, _ v3: CGFloat) -> [CGFloat] {
                    let a = 3 * (-v0 + 3 * v1 - 3 * v2 + v3), b = 6 * (v0 - 2 * v1 + v2), c = 3 * (v1 - v0)
                    if abs(a) < 1e-12 { return abs(b) < 1e-12 ? [] : [-c / b] }
                    let discriminant = b * b - 4 * a * c
                    guard discriminant >= 0 else { return [] }
                    let root = discriminant.squareRoot()
                    return [(-b + root) / (2 * a), (-b - root) / (2 * a)]
                }
                for t in extrema(p0.x, p1.x, p2.x, p3.x) + extrema(p0.y, p1.y, p2.y, p3.y) where t > 0 && t < 1 {
                    points.append(at(t))
                }
                points.append(p3)
                current = p3
            case .closePath:
                current = start
            }
        }
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points.dropFirst() {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// The path's subpaths as polygons, each curve replaced by 32 chords.
    private func _flattened() -> [[NSPoint]] {
        var polygons: [[NSPoint]] = []
        var polygon: [NSPoint] = []
        var start = NSPoint.zero, current = NSPoint.zero
        for element in _elements {
            switch element.type {
            case .moveTo:
                if polygon.count > 1 { polygons.append(polygon) }
                start = element.points[0]
                current = start
                polygon = [start]
            case .lineTo:
                current = element.points[0]
                polygon.append(current)
            case .curveTo:
                let p0 = current, p1 = element.points[0], p2 = element.points[1], p3 = element.points[2]
                for step in 1...32 {
                    let t = CGFloat(step) / 32, u = 1 - t
                    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                    polygon.append(NSPoint(x: a * p0.x + b * p1.x + c * p2.x + d * p3.x,
                                           y: a * p0.y + b * p1.y + c * p2.y + d * p3.y))
                }
                current = p3
            case .closePath:
                current = start
            }
        }
        if polygon.count > 1 { polygons.append(polygon) }
        return polygons
    }

    /// Whether filling the path would paint `point`, by the path's winding
    /// rule. Open subpaths count as closed, as they do when filled.
    open func contains(_ point: NSPoint) -> Bool {
        var winding = 0
        for polygon in _flattened() {
            for index in polygon.indices {
                let a = polygon[index], b = polygon[(index + 1) % polygon.count]
                guard (a.y <= point.y) != (b.y <= point.y) else { continue }
                // Where the edge crosses the horizontal line through the point.
                let x = a.x + (point.y - a.y) / (b.y - a.y) * (b.x - a.x)
                if x > point.x { winding += b.y > a.y ? 1 : -1 }
            }
        }
        return windingRule == .evenOdd ? winding % 2 != 0 : winding != 0
    }

    open var cgPath: CGPath {
        let path = CGMutablePath()
        for element in _elements {
            switch element.type {
            case .moveTo: path.move(to: element.points[0])
            case .lineTo: path.addLine(to: element.points[0])
            case .curveTo: path.addCurve(to: element.points[2], control1: element.points[0], control2: element.points[1])
            case .closePath: path.closeSubpath()
            }
        }
        return path
    }

    // MARK: Drawing
    //
    // These draw into the current graphics context: through Core Graphics in
    // a bitmap context, by recording in a view's. With no context they draw
    // nothing, as on macOS.

    open func stroke() {
        if let (context, _) = NSGraphicsContext._drawingCG {
            if !isEmpty { _stroke(in: context) }
            return
        }
        guard let (recorder, _) = NSGraphicsContext._recording, !isEmpty else { return }
        recorder.append(.stroke(_platformPath, .color(recorder.state.stroke), _strokeStyle))
    }

    open func fill() {
        if let (context, _) = NSGraphicsContext._drawingCG {
            if !isEmpty { _fill(in: context) }
            return
        }
        guard let (recorder, _) = NSGraphicsContext._recording, !isEmpty else { return }
        recorder.append(.fill(_platformPath, .color(recorder.state.fill), usesEvenOddRule: windingRule == .evenOdd))
    }

    /// Intersects the current clipping path with this path.
    open func addClip() {
        if let (context, _) = NSGraphicsContext._drawingCG { return _addClip(in: context) }
        guard let (recorder, _) = NSGraphicsContext._recording else { return }
        recorder.append(.clip(_platformPath, usesEvenOddRule: windingRule == .evenOdd))
    }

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
///
/// The context a view draws in records the platform's draw commands for the
/// view's canvas; it has no Core Graphics context behind it. A context made
/// over a `CGContext` or a bitmap draws through Core Graphics.
open class NSGraphicsContext: NSObject {
    public init(cgContext graphicsPort: CGContext, flipped initialFlippedState: Bool) {
        _cgContext = graphicsPort
        _recorder = nil
        isFlipped = initialFlippedState
        _viewBounds = nil
        _backingScale = 1
        super.init()
    }

    /// A context that records what is drawn in it. A view's drawing context
    /// is given the rectangle the view draws (its dirty rectangle) and the
    /// backing scale, for its Core Graphics context (`cgContext`).
    init(_recorder recorder: _NSDrawingRecorder, flipped: Bool, viewBounds: NSRect? = nil, backingScale: CGFloat = 1) {
        _cgContext = nil
        _recorder = recorder
        isFlipped = flipped
        _viewBounds = viewBounds
        _backingScale = backingScale
        super.init()
    }

    /// The Core Graphics context of a context made over one or over a
    /// bitmap, or of a view's drawing once it was asked for; the drawing
    /// classes draw through it (Images/BitmapGraphicsContext.swift).
    private(set) var _cgContext: CGContext?
    let _recorder: _NSDrawingRecorder?
    /// What the context draws into and must keep: the bitmap of a bitmap context.
    var _drawingTarget: AnyObject?
    private let _viewBounds: NSRect?
    private let _backingScale: CGFloat
    /// The bitmap a view's drawing went into after it asked for `cgContext`.
    private var _viewBitmap: CGContext?

    /// The Core Graphics context this one draws through.
    ///
    /// In a view's `draw(_:)`, the first time it is asked for, it is a bitmap
    /// as large as the view's dirty rectangle (its bounds, unless it draws a
    /// part) at the window's backing scale, in the view's coordinates (turned
    /// over for a flipped view, as on a Mac), with nothing in it. From then
    /// on everything drawn in the view goes into it, the drawing classes'
    /// too, and it is shown over what was drawn before, as a Mac shows a
    /// view's backing store (`_recordViewBitmap`). A transform set before it
    /// was asked for does not carry into it.
    public var cgContext: CGContext {
        if let _cgContext { return _cgContext }
        guard let bounds = _viewBounds, bounds.width > 0, bounds.height > 0,
              let bitmap = CGContext(data: nil, width: Int((bounds.width * _backingScale).rounded(.up)),
                                     height: Int((bounds.height * _backingScale).rounded(.up)), bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { unimplemented("the Core Graphics context of a drawing context with no bounds") }
        bitmap.scaleBy(x: _backingScale, y: _backingScale)
        if isFlipped {
            bitmap.translateBy(x: -bounds.minX, y: bounds.maxY)
            bitmap.scaleBy(x: 1, y: -1)
        } else {
            bitmap.translateBy(x: -bounds.minX, y: -bounds.minY)
        }
        bitmap.setShouldAntialias(shouldAntialias)
        _viewBitmap = bitmap
        _cgContext = bitmap
        return bitmap
    }

    /// Records the bitmap a view's drawing went into, if it asked for one,
    /// over what it recorded before: one image in the view's dirty rectangle.
    func _recordViewBitmap() {
        guard let bitmap = _viewBitmap, let bounds = _viewBounds, let recorder = _recorder,
              let picture = bitmap.makeImage(), let pixels = picture.dataProvider?.data else { return }
        let scale = Double(_backingScale)
        guard let image = _onMain({
            Platform.current.makeImage(pixels: pixels as Data, width: picture.width, height: picture.height,
                                       bytesPerRow: picture.bytesPerRow, format: .bgra8Premultiplied, scale: scale)
        }) else { return }
        recorder.appendUpright(in: bounds, contextIsFlipped: isFlipped,
                               .image(image, in: bounds, interpolation: .high, tint: nil))
    }

    /// The rectangle around the whole pixels a rectangle reaches, unless the
    /// context is turned. What a view's drawing records is taken to have the
    /// view's own coordinates.
    func _pixels(covering rect: NSRect) -> NSRect {
        let toPixels = _cgContext?.ctm ?? CGAffineTransform(scaleX: _backingScale, y: _backingScale)
        guard toPixels.b == 0, toPixels.c == 0, toPixels.a != 0, toPixels.d != 0, !rect.isEmpty else { return rect }
        // Less what is only rounding in the sums.
        let pixels = rect.applying(toPixels), close: CGFloat = 1e-3
        let left = (pixels.minX + close).rounded(.down), top = (pixels.minY + close).rounded(.down)
        return NSRect(x: left, y: top, width: (pixels.maxX - close).rounded(.up) - left,
                      height: (pixels.maxY - close).rounded(.up) - top).applying(toPixels.inverted())
    }

    public let isFlipped: Bool
    /// Whether drawing is antialiased. In a Core Graphics context it is set
    /// on the `CGContext` too.
    open var shouldAntialias: Bool = true {
        didSet { _cgContext?.setShouldAntialias(shouldAntialias) }
    }
    open var compositingOperation: NSCompositingOperation = .sourceOver
    open var patternPhase: NSPoint = .zero

    private var _recordedInterpolation: NSImageInterpolation = .default

    /// How images are resampled when drawn. In a Core Graphics context this
    /// is the `CGContext`'s interpolation quality, part of its graphics state.
    open var imageInterpolation: NSImageInterpolation {
        get {
            guard let _cgContext else { return _recordedInterpolation }
            return NSImageInterpolation(rawValue: UInt(_cgContext.interpolationQuality.rawValue)) ?? .default
        }
        set {
            guard let _cgContext else { return _recordedInterpolation = newValue }
            _cgContext.interpolationQuality = CGInterpolationQuality(rawValue: Int32(newValue.rawValue)) ?? .default
        }
    }

    /// The context that drawing on this thread goes to.
    open class var current: NSGraphicsContext? {
        get { _current }
        set { _current = newValue }
    }

    /// Saves the current context's graphics state, and which context is current.
    open class func saveGraphicsState() { _saveCurrent() }

    /// Makes the context that was current at the matching save current
    /// again and restores its graphics state.
    open class func restoreGraphicsState() { _restoreCurrent() }

    open func saveGraphicsState() {
        if let _recorder { _recorder.saveState() } else { cgContext.saveGState() }
    }

    open func restoreGraphicsState() {
        if let _recorder { _recorder.restoreState() } else { cgContext.restoreGState() }
    }

    /// Sends buffered drawing on its way. A recording context has nothing
    /// buffered: its commands reach the canvas when the view is done.
    open func flushGraphics() {
        if _recorder == nil { cgContext.flush() }
    }
}

extension NSAffineTransform {
    /// Appends this transform to the current graphics context's.
    public func concat() {
        if let (context, _) = NSGraphicsContext._drawingCG {
            let m = transformStruct
            return context.concatenate(CGAffineTransform(a: m.m11, b: m.m12, c: m.m21, d: m.m22, tx: m.tX, ty: m.tY))
        }
        guard let (recorder, _) = NSGraphicsContext._recording else { return }
        let matrix = transformStruct
        recorder.append(.concatenate(PlatformTransform(a: Double(matrix.m11), b: Double(matrix.m12), c: Double(matrix.m21),
                                                       d: Double(matrix.m22), tx: Double(matrix.tX), ty: Double(matrix.tY))))
    }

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

    /// Core Foundation's type word (`_wsuCFTypeInfo`): it must stay the first
    /// stored property, so that values of attributes compare.
    let _cfTypeInfo = _wsuCFTypeInfo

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
    open class var current: NSCursor { _current }

    private static var _current: NSCursor = .arrow
    private static var _stack: [NSCursor] = []
    /// The `hide()` calls that `unhide()` has not balanced yet.
    private static var _hideCount = 0

    static func _reset() {
        _current = .arrow
        _stack = []
        _hideCount = 0
    }

    /// The platform's cursor for this one. The platform has nine cursors;
    /// AppKit's that have no counterpart are shown as the nearest one.
    var _platformCursor: PlatformCursor {
        guard case .system(let name) = _kind else {
            unimplemented("a cursor made from an image: the platform has only its own cursors")
        }
        switch name {
        case "iBeam", "iBeamCursorForVerticalLayout": return .iBeam
        case "crosshair": return .crosshair
        case "closedHand": return .closedHand
        case "openHand": return .openHand
        case "pointingHand": return .pointingHand
        case "resizeLeft", "resizeRight", "resizeLeftRight": return .resizeLeftRight
        case "resizeUp", "resizeDown", "resizeUpDown": return .resizeUpDown
        case "operationNotAllowed": return .notAllowed
        // The arrow with a badge (copy, link, context menu, poof) is the
        // plain arrow here.
        default: return .arrow
        }
    }

    /// Shows the current cursor over an element: a window's root, whose
    /// cursor is the cursor wherever nothing inside it has its own.
    static func _apply(to root: any PlatformElement) {
        _current._show(on: root)
    }

    open var image: NSImage {
        guard case .custom(let image, _) = _kind else { unimplemented("the image of a system cursor") }
        return image
    }

    open var hotSpot: NSPoint {
        guard case .custom(_, let point) = _kind else { unimplemented("the hot spot of a system cursor") }
        return point
    }

    /// Makes this the current cursor. AppKit has one cursor for the whole
    /// application; the platform has one per element. So the cursor is set
    /// on every window's root element, and shows over whichever window the
    /// pointer is in.
    open func set() {
        NSCursor._current = self
        for window in NSApplication.shared.windows {
            if let root = window._rootElement { _show(on: root) }
        }
    }

    /// Makes this the current cursor and remembers the one it replaces.
    open func push() {
        NSCursor._stack.append(NSCursor._current)
        set()
    }

    /// Restores the cursor that the last `push()` replaced.
    open func pop() { NSCursor.pop() }

    open class func pop() {
        guard let previous = _stack.popLast() else { return }
        previous.set()
    }

    /// Hides the cursor, whichever is current, until `unhide()` balances
    /// this call, whatever `setHiddenUntilMouseMoves(_:)` says. On Windows
    /// it is hidden over the application's windows; over other
    /// applications' windows it shows as they show it.
    open class func hide() {
        _hideCount += 1
        if _hideCount == 1 { Platform.current.setPointerHidden(true) }
    }

    /// Balances one `hide()`: the cursor shows again when every one is
    /// balanced, unless `setHiddenUntilMouseMoves(_:)` still hides it. A
    /// call with nothing to balance changes nothing.
    open class func unhide() {
        guard _hideCount > 0 else { return }
        _hideCount -= 1
        if _hideCount == 0 { Platform.current.setPointerHidden(false) }
    }

    /// With `flag` true, hides the cursor until the mouse next moves, or
    /// until this is called again with false.
    open class func setHiddenUntilMouseMoves(_ flag: Bool) {
        Platform.current.setPointerHiddenUntilMoved(flag)
    }
}
