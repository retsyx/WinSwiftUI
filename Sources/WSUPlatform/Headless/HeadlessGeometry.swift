import Foundation

/// Arithmetic the headless platform needs: affine transforms, whether a path
/// contains a point, and numbers written for `describe()`.
enum HeadlessGeometry {
    // MARK: Transforms

    static func apply(_ t: PlatformTransform, to p: CGPoint) -> CGPoint {
        let x = Double(p.x), y = Double(p.y)
        return CGPoint(x: t.a * x + t.c * y + t.tx, y: t.b * x + t.d * y + t.ty)
    }

    /// The inverse, or nil when the transform collapses the plane.
    static func invert(_ t: PlatformTransform) -> PlatformTransform? {
        if t.isIdentity { return t }
        let det = t.a * t.d - t.b * t.c
        guard det != 0, det.isFinite else { return nil }
        let a = t.d / det, b = -t.b / det, c = -t.c / det, d = t.a / det
        return PlatformTransform(a: a, b: b, c: c, d: d, tx: -(a * t.tx + c * t.ty), ty: -(b * t.tx + d * t.ty))
    }

    // MARK: Containment

    /// Whether a path contains a point. A path contains the point when any of
    /// its subpaths does. Rectangles, rounded rectangles and ellipses are
    /// tested exactly (continuous corners as circular ones); other subpaths
    /// are closed, flattened into polygons and tested with the non-zero rule.
    static func path(_ path: PlatformPath, contains p: CGPoint) -> Bool {
        var polygon: [CGPoint] = []
        var current = CGPoint.zero

        func finishSubpath() -> Bool {
            let inside = polygon.count >= 3 && winding(polygon, around: p) != 0
            polygon.removeAll()
            return inside
        }
        func line(to q: CGPoint) {
            if polygon.isEmpty { polygon.append(current) }
            polygon.append(q)
            current = q
        }

        for element in path.elements {
            switch element {
            case .move(let to):
                if finishSubpath() { return true }
                current = to
                polygon = [to]
            case .line(let to):
                line(to: to)
            case .quadCurve(let to, let control):
                let start = current
                for i in 1...16 {
                    let t = Double(i) / 16, u = 1 - t
                    line(to: CGPoint(x: u * u * Double(start.x) + 2 * u * t * Double(control.x) + t * t * Double(to.x),
                                     y: u * u * Double(start.y) + 2 * u * t * Double(control.y) + t * t * Double(to.y)))
                }
            case .curve(let to, let c1, let c2):
                let start = current
                for i in 1...16 {
                    let t = Double(i) / 16, u = 1 - t
                    let x = u * u * u * Double(start.x) + 3 * u * u * t * Double(c1.x) + 3 * u * t * t * Double(c2.x)
                        + t * t * t * Double(to.x)
                    let y = u * u * u * Double(start.y) + 3 * u * u * t * Double(c1.y) + 3 * u * t * t * Double(c2.y)
                        + t * t * t * Double(to.y)
                    line(to: CGPoint(x: x, y: y))
                }
            case .closeSubpath:
                let start = polygon.first
                if finishSubpath() { return true }
                if let start { current = start }
            case .rect(let rect):
                if finishSubpath() { return true }
                if rect.standardized.contains(p) { return true }
            case .roundedRect(let rect, let cornerSize, _):
                if finishSubpath() { return true }
                if roundedRect(rect, cornerSize: cornerSize, contains: p) { return true }
            case .ellipse(let rect):
                if finishSubpath() { return true }
                if ellipse(rect, contains: p) { return true }
            case .arc(let center, let radius, let startAngle, let endAngle, let clockwise):
                // Clockwise as Core Graphics counts it: towards smaller angles.
                var sweep = endAngle - startAngle
                if clockwise {
                    while sweep > 0 { sweep -= 2 * .pi }
                } else {
                    while sweep < 0 { sweep += 2 * .pi }
                }
                sweep = max(-2 * .pi, min(2 * .pi, sweep))
                let steps = max(1, Int((abs(sweep) / (.pi / 16)).rounded(.up)))
                for i in 0...steps {
                    let angle = startAngle + sweep * Double(i) / Double(steps)
                    let q = CGPoint(x: Double(center.x) + radius * cos(angle), y: Double(center.y) + radius * sin(angle))
                    if i == 0 && polygon.isEmpty {
                        current = q
                        polygon = [q]
                    } else {
                        line(to: q)
                    }
                }
            }
        }
        return finishSubpath()
    }

    static func roundedRect(_ rect: CGRect, cornerSize: CGSize, contains p: CGPoint) -> Bool {
        let r = rect.standardized
        guard r.contains(p) else { return false }
        let rx = min(max(0, Double(cornerSize.width)), Double(r.width) / 2)
        let ry = min(max(0, Double(cornerSize.height)), Double(r.height) / 2)
        guard rx > 0, ry > 0 else { return true }
        let x = Double(p.x), y = Double(p.y)
        let cx: Double
        if x < Double(r.minX) + rx {
            cx = Double(r.minX) + rx
        } else if x > Double(r.maxX) - rx {
            cx = Double(r.maxX) - rx
        } else {
            return true
        }
        let cy: Double
        if y < Double(r.minY) + ry {
            cy = Double(r.minY) + ry
        } else if y > Double(r.maxY) - ry {
            cy = Double(r.maxY) - ry
        } else {
            return true
        }
        let dx = (x - cx) / rx, dy = (y - cy) / ry
        return dx * dx + dy * dy <= 1
    }

    static func ellipse(_ rect: CGRect, contains p: CGPoint) -> Bool {
        let r = rect.standardized
        guard r.width > 0, r.height > 0 else { return false }
        let dx = (Double(p.x) - Double(r.midX)) / (Double(r.width) / 2)
        let dy = (Double(p.y) - Double(r.midY)) / (Double(r.height) / 2)
        return dx * dx + dy * dy <= 1
    }

    /// The winding number of a closed polygon around a point.
    static func winding(_ polygon: [CGPoint], around p: CGPoint) -> Int {
        func side(_ a: CGPoint, _ b: CGPoint) -> Double {
            (Double(b.x) - Double(a.x)) * (Double(p.y) - Double(a.y)) - (Double(p.x) - Double(a.x)) * (Double(b.y) - Double(a.y))
        }
        var number = 0
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            if a.y <= p.y {
                if b.y > p.y && side(a, b) > 0 { number += 1 }
            } else if b.y <= p.y && side(a, b) < 0 {
                number -= 1
            }
        }
        return number
    }

    // MARK: Writing numbers

    /// A number as a person would write it: no ".0" on whole numbers, at
    /// most three decimals otherwise.
    static func format(_ value: Double) -> String {
        if value.isNaN { return "nan" }
        if value.isInfinite { return value > 0 ? "inf" : "-inf" }
        if value == value.rounded() && abs(value) < 1e15 { return String(Int(value)) }
        var text = String(format: "%.3f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    static func format(_ rect: CGRect) -> String {
        "(\(format(Double(rect.origin.x))), \(format(Double(rect.origin.y))), "
            + "\(format(Double(rect.size.width))), \(format(Double(rect.size.height))))"
    }

    static func format(_ size: CGSize) -> String {
        "(\(format(Double(size.width))), \(format(Double(size.height))))"
    }

    static func format(_ point: CGPoint) -> String {
        "(\(format(Double(point.x))), \(format(Double(point.y))))"
    }
}
