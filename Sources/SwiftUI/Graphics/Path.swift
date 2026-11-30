import Foundation
import ShimSupport
import WSUCoreGraphics

/// The outline of a two-dimensional shape: a list of lines and curves.
public struct Path: Equatable, Sendable {
    /// One step of a path.
    public enum Element: Equatable, Sendable {
        case move(to: CGPoint)
        case line(to: CGPoint)
        case quadCurve(to: CGPoint, control: CGPoint)
        case curve(to: CGPoint, control1: CGPoint, control2: CGPoint)
        case closeSubpath
    }

    internal var _elements: [Element] = []
    /// The first point of the subpath being built; `closeSubpath` returns to it.
    internal var _subpathStart: CGPoint?
    internal var _current: CGPoint?

    /// An empty path.
    public init() {}

    /// A path of one rectangle.
    public init(_ rect: CGRect) {
        addRect(rect)
    }

    /// A path of one rounded rectangle.
    public init(roundedRect rect: CGRect, cornerSize: CGSize, style: RoundedCornerStyle = .circular) {
        addRoundedRect(in: rect, cornerSize: cornerSize, style: style)
    }

    /// A path of one rounded rectangle with circular corners.
    public init(roundedRect rect: CGRect, cornerRadius: CGFloat, style: RoundedCornerStyle = .circular) {
        addRoundedRect(in: rect, cornerSize: CGSize(width: cornerRadius, height: cornerRadius), style: style)
    }

    /// A path of the ellipse inscribed in a rectangle.
    public init(ellipseIn rect: CGRect) {
        addEllipse(in: rect)
    }

    /// A path built by a closure.
    public init(_ callback: (inout Path) -> ()) {
        callback(&self)
    }

    /// A path with the outline of a Core Graphics path.
    public init(_ path: CGPath) {
        unimplemented()
    }

    /// The path as a Core Graphics path.
    public var cgPath: CGPath { unimplemented() }

    public var isEmpty: Bool { _elements.isEmpty }

    /// The point the next line or curve starts from, or nil for an empty path.
    public var currentPoint: CGPoint? { _current }

    /// The smallest rectangle that contains the path.
    public var boundingRect: CGRect { unimplemented() }

    /// Whether the path's interior contains a point.
    public func contains(_ p: CGPoint, eoFill: Bool = false) -> Bool { unimplemented() }

    /// Calls `body` with each element of the path, in order.
    public func forEach(_ body: (Element) -> Void) {
        _elements.forEach(body)
    }

    /// The outline of the path stroked with a style.
    public func strokedPath(_ style: StrokeStyle) -> Path { unimplemented() }

    /// The part of the path between two fractions of its length.
    public func trimmedPath(from: CGFloat, to: CGFloat) -> Path { unimplemented() }

    // MARK: Building

    /// Starts a new subpath at a point.
    public mutating func move(to end: CGPoint) {
        _elements.append(.move(to: end))
        _subpathStart = end
        _current = end
    }

    /// Adds a straight line to a point. With no current point, a line or
    /// curve only moves to its end.
    public mutating func addLine(to end: CGPoint) {
        guard _current != nil else { return move(to: end) }
        _elements.append(.line(to: end))
        _current = end
    }

    /// Adds a quadratic Bézier curve to a point.
    public mutating func addQuadCurve(to end: CGPoint, control: CGPoint) {
        guard _current != nil else { return move(to: end) }
        _elements.append(.quadCurve(to: end, control: control))
        _current = end
    }

    /// Adds a cubic Bézier curve to a point.
    public mutating func addCurve(to end: CGPoint, control1: CGPoint, control2: CGPoint) {
        guard _current != nil else { return move(to: end) }
        _elements.append(.curve(to: end, control1: control1, control2: control2))
        _current = end
    }

    /// Closes the current subpath with a line back to its first point.
    public mutating func closeSubpath() {
        guard _current != nil else { return }
        _elements.append(.closeSubpath)
        _current = _subpathStart
    }

    /// Adds a rectangle as a closed subpath.
    public mutating func addRect(_ rect: CGRect, transform: CGAffineTransform = .identity) {
        move(to: transform._apply(CGPoint(x: rect.minX, y: rect.minY)))
        addLine(to: transform._apply(CGPoint(x: rect.maxX, y: rect.minY)))
        addLine(to: transform._apply(CGPoint(x: rect.maxX, y: rect.maxY)))
        addLine(to: transform._apply(CGPoint(x: rect.minX, y: rect.maxY)))
        closeSubpath()
    }

    /// Adds each rectangle as a closed subpath.
    public mutating func addRects(_ rects: [CGRect], transform: CGAffineTransform = .identity) {
        for rect in rects { addRect(rect, transform: transform) }
    }

    /// Adds a rounded rectangle as a closed subpath. Continuous corners are
    /// drawn as circular ones.
    public mutating func addRoundedRect(
        in rect: CGRect, cornerSize: CGSize, style: RoundedCornerStyle = .circular,
        transform: CGAffineTransform = .identity
    ) {
        let rx = min(max(cornerSize.width, 0), rect.width / 2)
        let ry = min(max(cornerSize.height, 0), rect.height / 2)
        guard rx > 0, ry > 0 else {
            addRect(rect, transform: transform)
            return
        }
        // The distance of a cubic's control points from its ends that best
        // approximates a quarter of an ellipse.
        let kx = rx * Path.quarterArcControl, ky = ry * Path.quarterArcControl
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { transform._apply(CGPoint(x: x, y: y)) }
        move(to: point(rect.minX + rx, rect.minY))
        addLine(to: point(rect.maxX - rx, rect.minY))
        addCurve(to: point(rect.maxX, rect.minY + ry),
                 control1: point(rect.maxX - rx + kx, rect.minY), control2: point(rect.maxX, rect.minY + ry - ky))
        addLine(to: point(rect.maxX, rect.maxY - ry))
        addCurve(to: point(rect.maxX - rx, rect.maxY),
                 control1: point(rect.maxX, rect.maxY - ry + ky), control2: point(rect.maxX - rx + kx, rect.maxY))
        addLine(to: point(rect.minX + rx, rect.maxY))
        addCurve(to: point(rect.minX, rect.maxY - ry),
                 control1: point(rect.minX + rx - kx, rect.maxY), control2: point(rect.minX, rect.maxY - ry + ky))
        addLine(to: point(rect.minX, rect.minY + ry))
        addCurve(to: point(rect.minX + rx, rect.minY),
                 control1: point(rect.minX, rect.minY + ry - ky), control2: point(rect.minX + rx - kx, rect.minY))
        closeSubpath()
    }

    /// Adds the ellipse inscribed in a rectangle as a closed subpath.
    public mutating func addEllipse(in rect: CGRect, transform: CGAffineTransform = .identity) {
        let rx = rect.width / 2, ry = rect.height / 2
        let kx = rx * Path.quarterArcControl, ky = ry * Path.quarterArcControl
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { transform._apply(CGPoint(x: x, y: y)) }
        move(to: point(rect.maxX, rect.midY))
        addCurve(to: point(rect.midX, rect.maxY),
                 control1: point(rect.maxX, rect.midY + ky), control2: point(rect.midX + kx, rect.maxY))
        addCurve(to: point(rect.minX, rect.midY),
                 control1: point(rect.midX - kx, rect.maxY), control2: point(rect.minX, rect.midY + ky))
        addCurve(to: point(rect.midX, rect.minY),
                 control1: point(rect.minX, rect.midY - ky), control2: point(rect.midX - kx, rect.minY))
        addCurve(to: point(rect.maxX, rect.midY),
                 control1: point(rect.midX + kx, rect.minY), control2: point(rect.maxX, rect.midY - ky))
        closeSubpath()
    }

    /// Adds connected line segments: a move to the first point, then a line
    /// to each of the others.
    public mutating func addLines(_ lines: [CGPoint]) {
        guard let first = lines.first else { return }
        move(to: first)
        for point in lines.dropFirst() { addLine(to: point) }
    }

    /// Adds an arc of a circle, given its start angle and the angle it spans.
    /// A line joins the current point, if any, to the start of the arc.
    public mutating func addRelativeArc(
        center: CGPoint, radius: CGFloat, startAngle: Angle, delta: Angle,
        transform: CGAffineTransform = .identity
    ) {
        func point(at angle: Double) -> CGPoint {
            CGPoint(x: center.x + radius * CGFloat(cos(angle)), y: center.y + radius * CGFloat(sin(angle)))
        }
        let start = startAngle.radians
        let first = transform._apply(point(at: start))
        if _current == nil { move(to: first) } else { addLine(to: first) }
        guard delta.radians != 0, radius > 0 else { return }

        // One cubic approximates at most a quarter turn well.
        let segments = max(1, Int((abs(delta.radians) / (Double.pi / 2)).rounded(.up)))
        let step = delta.radians / Double(segments)
        let control = CGFloat(4.0 / 3.0 * tan(step / 4)) * radius
        for index in 0..<segments {
            let from = start + Double(index) * step, to = from + step
            let p0 = point(at: from), p3 = point(at: to)
            let c1 = CGPoint(x: p0.x - control * CGFloat(sin(from)), y: p0.y + control * CGFloat(cos(from)))
            let c2 = CGPoint(x: p3.x + control * CGFloat(sin(to)), y: p3.y - control * CGFloat(cos(to)))
            addCurve(to: transform._apply(p3), control1: transform._apply(c1), control2: transform._apply(c2))
        }
    }

    /// Adds an arc of a circle between two angles. `clockwise` is as seen in
    /// a coordinate space whose y axis points up, as in Core Graphics.
    public mutating func addArc(
        center: CGPoint, radius: CGFloat, startAngle: Angle, endAngle: Angle, clockwise: Bool,
        transform: CGAffineTransform = .identity
    ) {
        let turn = 2 * Double.pi
        var delta = endAngle.radians - startAngle.radians
        if clockwise {
            // Sweep through decreasing angles: at most one full turn.
            if delta <= -turn { delta = -turn }
            else if delta > 0 { delta -= (delta / turn).rounded(.up) * turn }
        } else {
            // Sweep through increasing angles: at most one full turn.
            if delta >= turn { delta = turn }
            else if delta < 0 { delta += (-delta / turn).rounded(.up) * turn }
        }
        addRelativeArc(center: center, radius: radius, startAngle: startAngle, delta: .radians(delta), transform: transform)
    }

    /// Adds an arc of a circle tangent to two lines: from the current point to
    /// `tangent1End`, and from there to `tangent2End`.
    public mutating func addArc(
        tangent1End: CGPoint, tangent2End: CGPoint, radius: CGFloat, transform: CGAffineTransform = .identity
    ) {
        unimplemented()
    }

    /// Appends another path.
    public mutating func addPath(_ path: Path, transform: CGAffineTransform = .identity) {
        for element in path._elements {
            switch element {
            case .move(let to):
                move(to: transform._apply(to))
            case .line(let to):
                addLine(to: transform._apply(to))
            case .quadCurve(let to, let control):
                addQuadCurve(to: transform._apply(to), control: transform._apply(control))
            case .curve(let to, let control1, let control2):
                addCurve(to: transform._apply(to), control1: transform._apply(control1),
                         control2: transform._apply(control2))
            case .closeSubpath:
                closeSubpath()
            }
        }
    }

    /// Returns the path with every point transformed.
    public func applying(_ transform: CGAffineTransform) -> Path {
        var result = Path()
        result.addPath(self, transform: transform)
        return result
    }

    /// Returns the path moved by a distance.
    public func offsetBy(dx: CGFloat, dy: CGFloat) -> Path {
        applying(CGAffineTransform(a: 1, b: 0, c: 0, d: 1, tx: dx, ty: dy))
    }

    /// 4/3 · tan(π/8): the control-point distance, per unit radius, of the
    /// cubic that approximates a quarter circle.
    private static let quarterArcControl: CGFloat = 0.552284749830794
}

extension Path: Shape {
    public func path(in rect: CGRect) -> Path { self }
}

extension CGAffineTransform {
    /// The transform applied to a point. Named apart from Core Graphics's own
    /// operations, which belong to that module.
    internal func _apply(_ point: CGPoint) -> CGPoint {
        CGPoint(x: a * point.x + c * point.y + tx, y: b * point.x + d * point.y + ty)
    }

    /// The transform that applies `self` and then `other`.
    internal func _followed(by other: CGAffineTransform) -> CGAffineTransform {
        CGAffineTransform(
            a: a * other.a + b * other.c,
            b: a * other.b + b * other.d,
            c: c * other.a + d * other.c,
            d: c * other.b + d * other.d,
            tx: tx * other.a + ty * other.c + other.tx,
            ty: tx * other.b + ty * other.d + other.ty
        )
    }
}
