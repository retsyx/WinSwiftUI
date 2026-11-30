// Paths: sequences of lines and Bézier curves.
//
// Building a path, its bounding boxes, the containment test and stroking are
// computed here. Dashing a path is not implemented yet.

import ShimSupport

/// The kind of a path element.
public enum CGPathElementType: Int32, Sendable {
    case moveToPoint = 0
    case addLineToPoint = 1
    case addQuadCurveToPoint = 2
    case addCurveToPoint = 3
    case closeSubpath = 4
}

/// One element of a path, as handed to a function that walks the path.
/// `points` holds one point for a move or a line, the control point and the
/// end point for a quadratic curve, both control points and the end point for
/// a cubic curve, and nothing for a close.
public struct CGPathElement {
    public var type: CGPathElementType
    public var points: UnsafeMutablePointer<CGPoint>
}

/// The function `CGPath.apply(info:function:)` calls for each element. Apple's
/// type is a C function pointer. A struct declared in Swift cannot appear in
/// one, so this is a Swift function type; a function or a closure that
/// captures nothing converts to either.
public typealias CGPathApplierFunction = (UnsafeMutableRawPointer?, UnsafePointer<CGPathElement>) -> Void

/// An immutable path.
public class CGPath: Hashable, @unchecked Sendable {
    enum Element: Hashable {
        case move(CGPoint)
        case line(CGPoint)
        case quad(control: CGPoint, to: CGPoint)
        case curve(control1: CGPoint, control2: CGPoint, to: CGPoint)
        case close
    }

    /// The elements of the path. Only CGMutablePath changes them.
    var elements: [Element]

    init(elements: [Element]) {
        self.elements = elements
    }

    /// A path of one rectangle.
    public convenience init(rect: CGRect, transform: UnsafePointer<CGAffineTransform>?) {
        self.init(elements: PathBuilder.transformed(PathBuilder.rect(rect), by: transform?.pointee))
    }

    /// A path of the ellipse inscribed in a rectangle.
    public convenience init(ellipseIn rect: CGRect, transform: UnsafePointer<CGAffineTransform>?) {
        self.init(elements: PathBuilder.transformed(PathBuilder.ellipse(in: rect), by: transform?.pointee))
    }

    /// A path of one rectangle with rounded corners. The corner sizes must not
    /// exceed half the rectangle's width and height.
    public convenience init(roundedRect rect: CGRect, cornerWidth: CGFloat, cornerHeight: CGFloat,
                            transform: UnsafePointer<CGAffineTransform>?) {
        let elements = PathBuilder.roundedRect(rect, cornerWidth: cornerWidth, cornerHeight: cornerHeight)
        self.init(elements: PathBuilder.transformed(elements, by: transform?.pointee))
    }

    // MARK: Copies

    public func copy() -> CGPath? { CGPath(elements: elements) }

    public func mutableCopy() -> CGMutablePath? {
        let copy = CGMutablePath()
        copy.elements = elements
        return copy
    }

    /// A copy of the path with every point moved by a transform.
    public func copy(using transform: UnsafePointer<CGAffineTransform>?) -> CGPath? {
        CGPath(elements: PathBuilder.transformed(elements, by: transform?.pointee))
    }

    public func mutableCopy(using transform: UnsafePointer<CGAffineTransform>?) -> CGMutablePath? {
        let copy = CGMutablePath()
        copy.elements = PathBuilder.transformed(elements, by: transform?.pointee)
        return copy
    }

    /// A copy of this path cut into dashes: lengths of the path drawn and
    /// skipped in turn.
    public func copy(dashingWithPhase phase: CGFloat, lengths: [CGFloat],
                     transform: CGAffineTransform = .identity) -> CGPath {
        unimplemented()
    }

    /// A path that, filled, covers what this path covers when stroked.
    ///
    /// The result is made of closed pieces that overlap: one for each
    /// segment, join and cap. Their union under the winding rule, which is
    /// the default for filling and for `contains`, is the stroked area. The
    /// even-odd rule does not give it. Curves are stroked as fine polylines.
    /// `transform` is applied to the result.
    public func copy(strokingWithWidth lineWidth: CGFloat, lineCap: CGLineCap, lineJoin: CGLineJoin,
                     miterLimit: CGFloat, transform: CGAffineTransform = .identity) -> CGPath {
        let pieces = PathStroker(halfWidth: abs(lineWidth) / 2, cap: lineCap, join: lineJoin, miterLimit: miterLimit)
            .stroke(PathBuilder.subpaths(elements))
        return CGPath(elements: PathBuilder.transformed(pieces, by: transform))
    }

    // MARK: Queries

    /// True when the path has no elements.
    public var isEmpty: Bool { elements.isEmpty }

    /// The point new elements would start from, or zero for an empty path.
    public var currentPoint: CGPoint {
        PathBuilder.cursor(of: elements)?.current ?? .zero
    }

    /// The smallest rectangle containing every point of the path, including
    /// the control points of its curves. Null for an empty path.
    public var boundingBox: CGRect {
        var box = PathBuilder.Box()
        for element in elements {
            switch element {
            case .move(let p), .line(let p): box.include(p)
            case .quad(let control, let to): box.include(control); box.include(to)
            case .curve(let control1, let control2, let to): box.include(control1); box.include(control2); box.include(to)
            case .close: break
            }
        }
        return box.rect
    }

    /// The smallest rectangle containing the path itself: curves count by
    /// their extent, not by their control points. Null for an empty path.
    public var boundingBoxOfPath: CGRect {
        var box = PathBuilder.Box()
        var current = CGPoint.zero, start = CGPoint.zero
        for element in elements {
            switch element {
            case .move(let p):
                box.include(p); current = p; start = p
            case .line(let p):
                box.include(p); current = p
            case .quad(let control, let to):
                box.include(to)
                for t in PathBuilder.quadExtrema(current, control, to) {
                    box.include(PathBuilder.quadPoint(current, control, to, t))
                }
                current = to
            case .curve(let control1, let control2, let to):
                box.include(to)
                for t in PathBuilder.cubicExtrema(current, control1, control2, to) {
                    box.include(PathBuilder.cubicPoint(current, control1, control2, to, t))
                }
                current = to
            case .close:
                current = start
            }
        }
        return box.rect
    }

    /// True when the path is a single closed rectangle with sides parallel to
    /// the axes; `rect`, when given, receives it.
    public func isRect(_ rect: UnsafeMutablePointer<CGRect>?) -> Bool {
        guard elements.count == 5, case .move(let p0) = elements[0], case .line(let p1) = elements[1],
              case .line(let p2) = elements[2], case .line(let p3) = elements[3], case .close = elements[4] else {
            return false
        }
        let horizontalFirst = p0.y == p1.y && p1.x == p2.x && p2.y == p3.y && p3.x == p0.x
        let verticalFirst = p0.x == p1.x && p1.y == p2.y && p2.x == p3.x && p3.y == p0.y
        guard horizontalFirst || verticalFirst else { return false }
        rect?.pointee = CGRect(x: min(p0.x, p2.x), y: min(p0.y, p2.y),
                               width: abs(p2.x - p0.x), height: abs(p2.y - p0.y))
        return true
    }

    /// Whether the path's interior contains a point. Open subpaths count as
    /// closed. Curves are tested as fine polylines, so a point within a small
    /// fraction of a unit of a curved edge can fall on either side.
    public func contains(_ point: CGPoint, using rule: CGPathFillRule = .winding,
                         transform: CGAffineTransform = .identity) -> Bool {
        let point = point.applying(transform)
        var winding = 0
        for polygon in PathBuilder.flattened(elements) where polygon.count > 1 {
            var a = polygon[polygon.count - 1]
            for b in polygon {
                // Positive when `point` is to the left of the edge from a to b.
                let side = (b.x - a.x) * (point.y - a.y) - (point.x - a.x) * (b.y - a.y)
                if a.y <= point.y {
                    if b.y > point.y, side > 0 { winding += 1 }
                } else if b.y <= point.y, side < 0 {
                    winding -= 1
                }
                a = b
            }
        }
        return rule == .winding ? winding != 0 : winding % 2 != 0
    }

    /// Calls `block` with each element of the path in order.
    public func applyWithBlock(_ block: (UnsafePointer<CGPathElement>) -> Void) {
        let points = UnsafeMutablePointer<CGPoint>.allocate(capacity: 3)
        defer { points.deallocate() }
        points.initialize(repeating: .zero, count: 3)
        for element in elements {
            let type: CGPathElementType
            switch element {
            case .move(let p): type = .moveToPoint; points[0] = p
            case .line(let p): type = .addLineToPoint; points[0] = p
            case .quad(let control, let to): type = .addQuadCurveToPoint; points[0] = control; points[1] = to
            case .curve(let control1, let control2, let to):
                type = .addCurveToPoint; points[0] = control1; points[1] = control2; points[2] = to
            case .close: type = .closeSubpath
            }
            var passed = CGPathElement(type: type, points: points)
            block(&passed)
        }
    }

    /// Calls `function` with `info` and each element of the path in order.
    public func apply(info: UnsafeMutableRawPointer?, function: CGPathApplierFunction) {
        applyWithBlock { function(info, $0) }
    }

    public static func == (lhs: CGPath, rhs: CGPath) -> Bool { lhs.elements == rhs.elements }
    public func hash(into hasher: inout Hasher) { hasher.combine(elements) }
}

/// A path that can be added to.
public final class CGMutablePath: CGPath, @unchecked Sendable {
    /// An empty path.
    public init() {
        super.init(elements: [])
    }

    /// Starts a new subpath at a point.
    public func move(to point: CGPoint, transform: CGAffineTransform = .identity) {
        elements.append(.move(point.applying(transform)))
    }

    /// Adds a straight line from the current point.
    public func addLine(to point: CGPoint, transform: CGAffineTransform = .identity) {
        elements.append(.line(point.applying(transform)))
    }

    /// Adds a quadratic Bézier curve from the current point.
    public func addQuadCurve(to end: CGPoint, control: CGPoint, transform: CGAffineTransform = .identity) {
        elements.append(.quad(control: control.applying(transform), to: end.applying(transform)))
    }

    /// Adds a cubic Bézier curve from the current point.
    public func addCurve(to end: CGPoint, control1: CGPoint, control2: CGPoint,
                         transform: CGAffineTransform = .identity) {
        elements.append(.curve(control1: control1.applying(transform), control2: control2.applying(transform),
                               to: end.applying(transform)))
    }

    /// Closes the current subpath with a line back to its first point.
    public func closeSubpath() {
        guard !elements.isEmpty, elements.last != .close else { return }
        elements.append(.close)
    }

    /// Adds a rectangle as a closed subpath.
    public func addRect(_ rect: CGRect, transform: CGAffineTransform = .identity) {
        elements += PathBuilder.transformed(PathBuilder.rect(rect), by: transform)
    }

    /// Adds each rectangle as a closed subpath.
    public func addRects(_ rects: [CGRect], transform: CGAffineTransform = .identity) {
        for rect in rects { addRect(rect, transform: transform) }
    }

    /// Adds a subpath of straight lines through the points, in order.
    public func addLines(between points: [CGPoint], transform: CGAffineTransform = .identity) {
        guard let first = points.first else { return }
        move(to: first, transform: transform)
        for point in points.dropFirst() { addLine(to: point, transform: transform) }
    }

    /// Adds the ellipse inscribed in a rectangle as a closed subpath.
    public func addEllipse(in rect: CGRect, transform: CGAffineTransform = .identity) {
        elements += PathBuilder.transformed(PathBuilder.ellipse(in: rect), by: transform)
    }

    /// Adds a rectangle with rounded corners as a closed subpath. The corner
    /// sizes must not exceed half the rectangle's width and height.
    public func addRoundedRect(in rect: CGRect, cornerWidth: CGFloat, cornerHeight: CGFloat,
                               transform: CGAffineTransform = .identity) {
        let added = PathBuilder.roundedRect(rect, cornerWidth: cornerWidth, cornerHeight: cornerHeight)
        elements += PathBuilder.transformed(added, by: transform)
    }

    /// Adds an arc of a circle, joined to the current point by a straight
    /// line. Angles are in radians from the positive X axis. `clockwise` is as
    /// seen where the Y axis points up.
    public func addArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool,
                       transform: CGAffineTransform = .identity) {
        let turn = 2 * CGFloat.pi
        var delta = endAngle - startAngle
        if clockwise {
            if delta <= -turn {
                delta = -turn
            } else {
                delta = delta.truncatingRemainder(dividingBy: turn)
                if delta > 0 { delta -= turn }
            }
        } else if delta >= turn {
            delta = turn
        } else {
            delta = delta.truncatingRemainder(dividingBy: turn)
            if delta < 0 { delta += turn }
        }
        addRelativeArc(center: center, radius: radius, startAngle: startAngle, delta: delta, transform: transform)
    }

    /// Adds an arc of a circle that starts at `startAngle` and sweeps through
    /// `delta` radians, joined to the current point by a straight line.
    public func addRelativeArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, delta: CGFloat,
                               transform: CGAffineTransform = .identity) {
        let start = CGPoint(x: center.x + radius * CGFloat(cos(Double(startAngle))),
                            y: center.y + radius * CGFloat(sin(Double(startAngle))))
        if PathBuilder.cursor(of: elements) == nil {
            move(to: start, transform: transform)
        } else {
            addLine(to: start, transform: transform)
        }
        for segment in PathBuilder.arc(center: center, radius: radius, startAngle: startAngle, delta: delta) {
            addCurve(to: segment.to, control1: segment.control1, control2: segment.control2, transform: transform)
        }
    }

    /// Adds an arc of the given radius that touches the line from the current
    /// point to `tangent1End` and the line from `tangent1End` to
    /// `tangent2End`, joined to the current point by a straight line.
    public func addArc(tangent1End: CGPoint, tangent2End: CGPoint, radius: CGFloat,
                       transform: CGAffineTransform = .identity) {
        guard let cursor = PathBuilder.cursor(of: elements) else {
            move(to: tangent1End, transform: transform)
            return
        }
        // Work in the caller's coordinates: the current point is stored
        // transformed, so bring it back.
        let origin = cursor.current.applying(transform.inverted())
        func unit(_ from: CGPoint, _ to: CGPoint) -> CGVector? {
            let dx = to.x - from.x, dy = to.y - from.y
            let length = (dx * dx + dy * dy).squareRoot()
            return length > 0 ? CGVector(dx: dx / length, dy: dy / length) : nil
        }
        guard radius > 0, let back = unit(tangent1End, origin), let forward = unit(tangent1End, tangent2End) else {
            addLine(to: tangent1End, transform: transform)
            return
        }
        let cross = back.dx * forward.dy - back.dy * forward.dx
        let cosine = max(-1, min(1, back.dx * forward.dx + back.dy * forward.dy))
        // The angle between the two lines at their corner.
        let corner = CGFloat(acos(Double(cosine)))
        guard abs(cross) > 1e-12, corner > 0 else {
            addLine(to: tangent1End, transform: transform)
            return
        }
        let reach = radius / CGFloat(tan(Double(corner) / 2))
        let first = CGPoint(x: tangent1End.x + back.dx * reach, y: tangent1End.y + back.dy * reach)
        let toCenter = radius / CGFloat(sin(Double(corner) / 2))
        let bisector = unit(.zero, CGPoint(x: back.dx + forward.dx, y: back.dy + forward.dy))!
        let center = CGPoint(x: tangent1End.x + bisector.dx * toCenter, y: tangent1End.y + bisector.dy * toCenter)
        let startAngle = CGFloat(atan2(Double(first.y - center.y), Double(first.x - center.x)))
        // The path turns left at the corner when `cross` is negative, and the
        // arc then runs counterclockwise.
        let sweep = (CGFloat.pi - corner) * (cross < 0 ? 1 : -1)
        addLine(to: first, transform: transform)
        for segment in PathBuilder.arc(center: center, radius: radius, startAngle: startAngle, delta: sweep) {
            addCurve(to: segment.to, control1: segment.control1, control2: segment.control2, transform: transform)
        }
    }

    /// Appends the elements of another path.
    public func addPath(_ path: CGPath, transform: CGAffineTransform = .identity) {
        elements += PathBuilder.transformed(path.elements, by: transform)
    }
}

/// Geometry shared by the two path classes.
enum PathBuilder {
    typealias Element = CGPath.Element

    /// The ratio of control-point distance to radius that makes a cubic
    /// Bézier curve follow a quarter circle.
    static let quarterCircle: CGFloat = 0.5522847498307936

    struct Box {
        var low = CGPoint(x: CGFloat.infinity, y: CGFloat.infinity)
        var high = CGPoint(x: -CGFloat.infinity, y: -CGFloat.infinity)
        var isEmpty = true

        mutating func include(_ p: CGPoint) {
            isEmpty = false
            low = CGPoint(x: min(low.x, p.x), y: min(low.y, p.y))
            high = CGPoint(x: max(high.x, p.x), y: max(high.y, p.y))
        }

        var rect: CGRect {
            isEmpty ? .null : CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
        }
    }

    static func transformed(_ elements: [Element], by transform: CGAffineTransform?) -> [Element] {
        guard let t = transform, !t.isIdentity else { return elements }
        return elements.map { element in
            switch element {
            case .move(let p): return .move(p.applying(t))
            case .line(let p): return .line(p.applying(t))
            case .quad(let control, let to): return .quad(control: control.applying(t), to: to.applying(t))
            case .curve(let control1, let control2, let to):
                return .curve(control1: control1.applying(t), control2: control2.applying(t), to: to.applying(t))
            case .close: return .close
            }
        }
    }

    /// The current point and the first point of the current subpath, or nil
    /// for an empty path.
    static func cursor(of elements: [Element]) -> (current: CGPoint, start: CGPoint)? {
        var result: (current: CGPoint, start: CGPoint)?
        for element in elements {
            switch element {
            case .move(let p): result = (p, p)
            case .line(let p), .quad(_, let p), .curve(_, _, let p): result = (p, result?.start ?? p)
            case .close: if let start = result?.start { result = (start, start) }
            }
        }
        return result
    }

    static func rect(_ rect: CGRect) -> [Element] {
        [.move(CGPoint(x: rect.minX, y: rect.minY)), .line(CGPoint(x: rect.maxX, y: rect.minY)),
         .line(CGPoint(x: rect.maxX, y: rect.maxY)), .line(CGPoint(x: rect.minX, y: rect.maxY)), .close]
    }

    /// Four cubic curves, starting at the middle of the right-hand side and
    /// running the same way round as `rect(_:)`.
    static func ellipse(in rect: CGRect) -> [Element] {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let rx = rect.width / 2, ry = rect.height / 2
        let kx = rx * quarterCircle, ky = ry * quarterCircle
        func point(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: center.x + dx, y: center.y + dy) }
        return [
            .move(point(rx, 0)),
            .curve(control1: point(rx, ky), control2: point(kx, ry), to: point(0, ry)),
            .curve(control1: point(-kx, ry), control2: point(-rx, ky), to: point(-rx, 0)),
            .curve(control1: point(-rx, -ky), control2: point(-kx, -ry), to: point(0, -ry)),
            .curve(control1: point(kx, -ry), control2: point(rx, -ky), to: point(rx, 0)),
            .close,
        ]
    }

    static func roundedRect(_ rect: CGRect, cornerWidth: CGFloat, cornerHeight: CGFloat) -> [Element] {
        precondition(cornerWidth >= 0 && 2 * cornerWidth <= rect.width,
                     "corner width must be between 0 and half the rectangle's width")
        precondition(cornerHeight >= 0 && 2 * cornerHeight <= rect.height,
                     "corner height must be between 0 and half the rectangle's height")
        let rx = cornerWidth, ry = cornerHeight
        let kx = rx * (1 - quarterCircle), ky = ry * (1 - quarterCircle)
        let x0 = rect.minX, x1 = rect.maxX, y0 = rect.minY, y1 = rect.maxY
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        return [
            .move(p(x0 + rx, y0)),
            .line(p(x1 - rx, y0)),
            .curve(control1: p(x1 - kx, y0), control2: p(x1, y0 + ky), to: p(x1, y0 + ry)),
            .line(p(x1, y1 - ry)),
            .curve(control1: p(x1, y1 - ky), control2: p(x1 - kx, y1), to: p(x1 - rx, y1)),
            .line(p(x0 + rx, y1)),
            .curve(control1: p(x0 + kx, y1), control2: p(x0, y1 - ky), to: p(x0, y1 - ry)),
            .line(p(x0, y0 + ry)),
            .curve(control1: p(x0, y0 + ky), control2: p(x0 + kx, y0), to: p(x0 + rx, y0)),
            .close,
        ]
    }

    /// Cubic curves that follow a circular arc, each sweeping at most a
    /// quarter turn.
    static func arc(center: CGPoint, radius: CGFloat, startAngle: CGFloat,
                    delta: CGFloat) -> [(control1: CGPoint, control2: CGPoint, to: CGPoint)] {
        guard delta != 0, delta.isFinite, radius.isFinite else { return [] }
        let count = max(1, Int((abs(Double(delta)) / (Double.pi / 2)).rounded(.up)))
        let step = Double(delta) / Double(count)
        let handle = 4.0 / 3.0 * tan(step / 4) * Double(radius)
        var segments: [(control1: CGPoint, control2: CGPoint, to: CGPoint)] = []
        var angle = Double(startAngle)
        for _ in 0..<count {
            let next = angle + step
            let from = CGPoint(x: Double(center.x) + Double(radius) * cos(angle),
                               y: Double(center.y) + Double(radius) * sin(angle))
            let to = CGPoint(x: Double(center.x) + Double(radius) * cos(next),
                             y: Double(center.y) + Double(radius) * sin(next))
            segments.append((CGPoint(x: Double(from.x) - handle * sin(angle), y: Double(from.y) + handle * cos(angle)),
                             CGPoint(x: Double(to.x) + handle * sin(next), y: Double(to.y) - handle * cos(next)), to))
            angle = next
        }
        return segments
    }

    static func quadPoint(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x,
                       y: u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y)
    }

    static func cubicPoint(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        return CGPoint(x: a * p0.x + b * p1.x + c * p2.x + d * p3.x,
                       y: a * p0.y + b * p1.y + c * p2.y + d * p3.y)
    }

    /// Parameters strictly inside 0...1 where a quadratic curve turns back
    /// along the X or the Y axis.
    static func quadExtrema(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint) -> [CGFloat] {
        func root(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat) -> CGFloat? {
            let denominator = a - 2 * b + c
            guard denominator != 0 else { return nil }
            let t = (a - b) / denominator
            return t > 0 && t < 1 ? t : nil
        }
        return [root(p0.x, p1.x, p2.x), root(p0.y, p1.y, p2.y)].compactMap { $0 }
    }

    /// Parameters strictly inside 0...1 where a cubic curve turns back along
    /// the X or the Y axis.
    static func cubicExtrema(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) -> [CGFloat] {
        func roots(_ v0: CGFloat, _ v1: CGFloat, _ v2: CGFloat, _ v3: CGFloat) -> [CGFloat] {
            // The derivative is a quadratic a·t² + b·t + c, up to a factor of 3.
            let a = -v0 + 3 * v1 - 3 * v2 + v3
            let b = 2 * (v0 - 2 * v1 + v2)
            let c = v1 - v0
            var found: [CGFloat] = []
            if a == 0 {
                if b != 0 { found.append(-c / b) }
            } else {
                let discriminant = b * b - 4 * a * c
                if discriminant >= 0 {
                    let root = discriminant.squareRoot()
                    found.append((-b + root) / (2 * a))
                    found.append((-b - root) / (2 * a))
                }
            }
            return found.filter { $0 > 0 && $0 < 1 }
        }
        return roots(p0.x, p1.x, p2.x, p3.x) + roots(p0.y, p1.y, p2.y, p3.y)
    }

    /// Each subpath as a polygon, with curves replaced by short chords.
    static func flattened(_ elements: [Element]) -> [[CGPoint]] {
        subpaths(elements).map(\.points)
    }

    /// Each subpath as a polyline, with curves replaced by short chords, and
    /// whether the subpath was closed.
    static func subpaths(_ elements: [Element]) -> [(points: [CGPoint], closed: Bool)] {
        func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
            ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot()
        }
        // Enough chords that each strays from its curve by well under a
        // tenth of a unit.
        func chords(_ controlLength: CGFloat) -> Int {
            guard controlLength.isFinite else { return 4 }
            return max(4, min(256, Int((controlLength.squareRoot() * 1.5).rounded(.up))))
        }
        var polygons: [(points: [CGPoint], closed: Bool)] = []
        var polygon: [CGPoint] = []
        var current = CGPoint.zero, start = CGPoint.zero
        for element in elements {
            switch element {
            case .move(let p):
                if !polygon.isEmpty { polygons.append((polygon, false)) }
                polygon = [p]; current = p; start = p
            case .line(let p):
                if polygon.isEmpty { polygon = [current] }
                polygon.append(p); current = p
            case .quad(let control, let to):
                if polygon.isEmpty { polygon = [current] }
                let count = chords(distance(current, control) + distance(control, to))
                for step in 1...count {
                    polygon.append(quadPoint(current, control, to, CGFloat(step) / CGFloat(count)))
                }
                current = to
            case .curve(let control1, let control2, let to):
                if polygon.isEmpty { polygon = [current] }
                let count = chords(distance(current, control1) + distance(control1, control2) + distance(control2, to))
                for step in 1...count {
                    polygon.append(cubicPoint(current, control1, control2, to, CGFloat(step) / CGFloat(count)))
                }
                current = to
            case .close:
                if !polygon.isEmpty { polygons.append((polygon, true)) }
                polygon = []; current = start
            }
        }
        if !polygon.isEmpty { polygons.append((polygon, false)) }
        return polygons
    }
}

/// Builds the pieces of a stroked path: a quadrilateral for each segment and
/// a shape for each join and cap, every one wound the same way so that their
/// union is what the winding rule fills.
struct PathStroker {
    typealias Element = CGPath.Element

    let halfWidth: CGFloat
    let cap: CGLineCap
    let join: CGLineJoin
    let miterLimit: CGFloat

    func stroke(_ subpaths: [(points: [CGPoint], closed: Bool)]) -> [Element] {
        guard halfWidth > 0, halfWidth.isFinite else { return [] }
        var pieces: [Element] = []
        for subpath in subpaths {
            // Coincident neighbours have no direction; drop them.
            var points: [CGPoint] = []
            for point in subpath.points where points.last != point { points.append(point) }
            if subpath.closed, points.count > 1, points.first == points.last { points.removeLast() }
            guard points.count > 1 else {
                if let point = points.first { pieces += dot(at: point) }
                continue
            }
            let count = points.count
            let segmentCount = subpath.closed ? count : count - 1
            for index in 0..<segmentCount {
                var from = points[index], to = points[(index + 1) % count]
                let direction = unit(from, to)
                if !subpath.closed, cap == .square {
                    if index == 0 { from = offset(from, direction, -halfWidth) }
                    if index == segmentCount - 1 { to = offset(to, direction, halfWidth) }
                }
                let side = CGVector(dx: -direction.dy * halfWidth, dy: direction.dx * halfWidth)
                pieces += polygon([CGPoint(x: from.x - side.dx, y: from.y - side.dy),
                                   CGPoint(x: to.x - side.dx, y: to.y - side.dy),
                                   CGPoint(x: to.x + side.dx, y: to.y + side.dy),
                                   CGPoint(x: from.x + side.dx, y: from.y + side.dy)])
            }
            for index in subpath.closed ? Array(0..<count) : Array(1..<(count - 1)) {
                pieces += joint(points[(index + count - 1) % count], points[index], points[(index + 1) % count])
            }
            if !subpath.closed, cap == .round {
                pieces += circle(at: points[0])
                pieces += circle(at: points[count - 1])
            }
        }
        return pieces
    }

    /// What a subpath of a single point draws: its caps alone.
    private func dot(at point: CGPoint) -> [Element] {
        switch cap {
        case .butt: return []
        case .round: return circle(at: point)
        case .square:
            return PathBuilder.rect(CGRect(x: point.x - halfWidth, y: point.y - halfWidth,
                                           width: 2 * halfWidth, height: 2 * halfWidth))
        }
    }

    private func circle(at center: CGPoint) -> [Element] {
        PathBuilder.ellipse(in: CGRect(x: center.x - halfWidth, y: center.y - halfWidth,
                                       width: 2 * halfWidth, height: 2 * halfWidth))
    }

    /// The shape that fills the outer side of the corner at `vertex`.
    private func joint(_ previous: CGPoint, _ vertex: CGPoint, _ next: CGPoint) -> [Element] {
        let incoming = unit(previous, vertex), outgoing = unit(vertex, next)
        let cross = incoming.dx * outgoing.dy - incoming.dy * outgoing.dx
        let cosine = incoming.dx * outgoing.dx + incoming.dy * outgoing.dy
        // Segments that continue straight on leave no gap.
        if abs(cross) < 1e-12, cosine > 0 { return [] }
        if join == .round { return circle(at: vertex) }
        // The gap is on the right of a left turn and on the left of a right turn.
        let outward: CGFloat = cross > 0 ? -halfWidth : halfWidth
        let first = CGVector(dx: -incoming.dy * outward, dy: incoming.dx * outward)
        let second = CGVector(dx: -outgoing.dy * outward, dy: outgoing.dx * outward)
        let firstCorner = CGPoint(x: vertex.x + first.dx, y: vertex.y + first.dy)
        let secondCorner = CGPoint(x: vertex.x + second.dx, y: vertex.y + second.dy)
        // The mitre reaches halfWidth / cos(turn / 2) from the vertex, and
        // cos²(turn / 2) is (1 + cosine) / 2.
        let halfTurnCosineSquared = (1 + cosine) / 2
        if join == .miter, halfTurnCosineSquared > 0, 1 / halfTurnCosineSquared <= miterLimit * miterLimit {
            let tip = CGPoint(x: vertex.x + (first.dx + second.dx) / (2 * halfTurnCosineSquared),
                              y: vertex.y + (first.dy + second.dy) / (2 * halfTurnCosineSquared))
            return polygon([vertex, firstCorner, tip, secondCorner])
        }
        return polygon([vertex, firstCorner, secondCorner])
    }

    /// A closed polygon wound counterclockwise where the Y axis points up,
    /// which is the way `PathBuilder.rect` and `PathBuilder.ellipse` wind.
    private func polygon(_ points: [CGPoint]) -> [Element] {
        var doubledArea: CGFloat = 0
        for index in points.indices {
            let a = points[index], b = points[(index + 1) % points.count]
            doubledArea += a.x * b.y - b.x * a.y
        }
        let ordered = doubledArea < 0 ? Array(points.reversed()) : points
        return [.move(ordered[0])] + ordered.dropFirst().map { Element.line($0) } + [.close]
    }

    private func unit(_ from: CGPoint, _ to: CGPoint) -> CGVector {
        let dx = to.x - from.x, dy = to.y - from.y
        let length = (dx * dx + dy * dy).squareRoot()
        return CGVector(dx: dx / length, dy: dy / length)
    }

    private func offset(_ point: CGPoint, _ direction: CGVector, _ distance: CGFloat) -> CGPoint {
        CGPoint(x: point.x + direction.dx * distance, y: point.y + direction.dy * distance)
    }
}
