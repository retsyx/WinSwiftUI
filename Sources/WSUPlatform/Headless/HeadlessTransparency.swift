import Foundation

// What a window that is not opaque draws, for the pointer passing through
// where it draws nothing (`PointerPassThrough.transparent`). The rules are
// the seam's, stated at `wsu_window_takes_pointer_at`, and the bridge's
// (Bridge/src/Transparency.cpp) are the same: elements, not pixels, decide,
// except for paths and images, whose coverage is looked at.

extension HeadlessWindow {
    /// Whether the window draws something at `point`, in content
    /// coordinates: everywhere when it is opaque; on its title bar, menu bar
    /// and border; over a popover, and anywhere while a sheet or an alert is
    /// shown over it; and where an element draws.
    func draws(at point: CGPoint) -> Bool {
        if isOpaque { return true }
        guard CGRect(origin: .zero, size: contentSize).contains(point) else { return true }
        if platform.isShowingAlert(over: self) || currentSheet != nil { return true }
        if popovers.contains(where: { $0.frameInWindow.contains(point) }) { return true }
        return rootElement.subtreeDraws(at: point)
    }
}

extension HeadlessElement {
    /// Whether this subtree draws at a point in the parent's coordinates. A
    /// hidden element, or one of opacity 0, draws nothing, with everything
    /// in it; so does a point outside its clip, or outside a scroll
    /// element's viewport.
    func subtreeDraws(at pointInParent: CGPoint) -> Bool {
        guard !isHidden, opacity > 0, let local = pointFromParent(pointInParent) else { return false }
        if let clip, !HeadlessGeometry.path(clip, contains: local) { return false }
        let inBounds = bounds.contains(local)
        if clipsChildrenToBounds && !inBounds { return false }
        let shift = childCoordinateShift
        let childPoint = CGPoint(x: local.x + shift.x, y: local.y + shift.y)
        if children.reversed().contains(where: { $0.subtreeDraws(at: childPoint) }) { return true }
        // A canvas draws from its top-left at its own size, not cut at its frame.
        if let canvas = self as? HeadlessCanvasElement, canvas.canvasDraws(at: local) { return true }
        return inBounds && drawsItself(at: local)
    }

    /// Whether the element itself, not its children, draws at a point of
    /// its bounds.
    private func drawsItself(at point: CGPoint) -> Bool {
        if background.alpha > 0 { return true }
        switch kind {
        case .container, .scroll, .canvas:
            return false
        case .text:
            return !((self as? HeadlessTextElement)?.runs.isEmpty ?? true)
        case .shape:
            guard let shape = self as? HeadlessShapeElement else { return false }
            if let fill = shape.fill, fill.canDraw, HeadlessGeometry.path(shape.path, contains: point) { return true }
            if let stroke = shape.stroke, stroke.canDraw, shape.strokeStyle.lineWidth > 0,
               HeadlessGeometry.path(shape.path, strokeContains: point, lineWidth: shape.strokeStyle.lineWidth) {
                return true
            }
            return false
        case .image:
            guard let image = (self as? HeadlessImageElement)?.image else { return false }
            return HeadlessGeometry.image(image, in: bounds, hasAlphaAt: point)
        case .swapChain, .control:
            return true
        }
    }
}

extension HeadlessCanvasElement {
    /// Whether one of the canvas's drawings covers a point of its own
    /// coordinates, within its size and its clips: a fill or stroke whose
    /// paint is not entirely transparent, where its path covers the point;
    /// an image where its pixel has alpha; text over its bounds. Drawing at
    /// an opacity of 0 covers nothing.
    func canvasDraws(at point: CGPoint) -> Bool {
        guard CGRect(origin: .zero, size: canvasSize).contains(point) else { return false }
        struct State {
            var transform: PlatformTransform
            var opacity: Double
            var clips: Int
        }
        var states = [State(transform: .identity, opacity: 1, clips: 0)]
        var clips: [(path: PlatformPath, transform: PlatformTransform)] = []
        /// The point in the coordinates the current drawing is in.
        func local(_ transform: PlatformTransform) -> CGPoint? {
            HeadlessGeometry.invert(transform).map { HeadlessGeometry.apply($0, to: point) }
        }
        func inClips() -> Bool {
            clips.allSatisfy { clip in
                local(clip.transform).map { HeadlessGeometry.path(clip.path, contains: $0) } ?? false
            }
        }
        for command in commands {
            let state = states[states.count - 1]
            switch command {
            case .saveState:
                states.append(State(transform: state.transform, opacity: state.opacity, clips: clips.count))
            case .restoreState:
                if states.count > 1 {
                    clips.removeLast(clips.count - states[states.count - 1].clips)
                    states.removeLast()
                }
            case .concatenate(let transform):
                // The new transform applies first, as Core Graphics's does.
                states[states.count - 1].transform = HeadlessGeometry.concatenate(transform, then: state.transform)
            case .setOpacity(let opacity):
                states[states.count - 1].opacity = opacity
            case .clip(let path, _):
                clips.append((path, state.transform))
            case .fill(let path, let paint, _):
                guard state.opacity > 0, paint.canDraw, let p = local(state.transform) else { break }
                if HeadlessGeometry.path(path, contains: p) && inClips() { return true }
            case .stroke(let path, let paint, let style):
                guard state.opacity > 0, paint.canDraw, style.lineWidth > 0, let p = local(state.transform) else { break }
                if HeadlessGeometry.path(path, strokeContains: p, lineWidth: style.lineWidth) && inClips() { return true }
            case .image(let image, let rect, _, _):
                guard state.opacity > 0, let p = local(state.transform) else { break }
                if HeadlessGeometry.image(image, in: rect, hasAlphaAt: p) && inClips() { return true }
            case .text(_, _, let rect):
                guard state.opacity > 0, let p = local(state.transform) else { break }
                if rect.contains(p) && inClips() { return true }
            }
        }
        return false
    }
}

extension Paint {
    /// Whether the paint can draw anything: it is not entirely transparent.
    var canDraw: Bool {
        switch self {
        case .color(let color): return color.alpha > 0
        case .linearGradient(let stops, _, _), .radialGradient(let stops, _, _, _), .angularGradient(let stops, _, _, _):
            return stops.contains { $0.color.alpha > 0 }
        default: return true
        }
    }
}

extension HeadlessGeometry {
    /// `first`, then `second`.
    static func concatenate(_ first: PlatformTransform, then second: PlatformTransform) -> PlatformTransform {
        PlatformTransform(a: second.a * first.a + second.c * first.b, b: second.b * first.a + second.d * first.b,
                          c: second.a * first.c + second.c * first.d, d: second.b * first.c + second.d * first.d,
                          tx: second.a * first.tx + second.c * first.ty + second.tx,
                          ty: second.b * first.tx + second.d * first.ty + second.ty)
    }

    /// Whether the image, stretched over `rect`, has a pixel with alpha at
    /// `p`. An image with no pixels to read (a symbol) covers all of `rect`.
    @MainActor
    static func image(_ image: any PlatformImage, in rect: CGRect, hasAlphaAt p: CGPoint) -> Bool {
        let r = rect.standardized
        guard r.width > 0, r.height > 0, r.contains(p) else { return false }
        guard let bitmap = image.pixels, bitmap.width > 0, bitmap.height > 0 else { return true }
        let x = min(bitmap.width - 1, Int(Double(p.x - r.minX) / Double(r.width) * Double(bitmap.width)))
        let y = min(bitmap.height - 1, Int(Double(p.y - r.minY) / Double(r.height) * Double(bitmap.height)))
        return bitmap.pixel(x: x, y: y).alpha > 0
    }

    /// Whether a stroke of the path `lineWidth` wide covers `p`: whether `p`
    /// is within half the width of the path's outline. Dashes are not
    /// looked at.
    static func path(_ path: PlatformPath, strokeContains p: CGPoint, lineWidth: Double) -> Bool {
        let reach = lineWidth / 2
        for line in polylines(path) where line.count >= 2 {
            for i in 1..<line.count where distance(from: p, toSegment: line[i - 1], line[i]) <= reach { return true }
        }
        return false
    }

    static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> Double {
        let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
        let length = dx * dx + dy * dy
        var t = length > 0 ? (Double(p.x - a.x) * dx + Double(p.y - a.y) * dy) / length : 0
        t = max(0, min(1, t))
        let x = Double(a.x) + t * dx - Double(p.x), y = Double(a.y) + t * dy - Double(p.y)
        return (x * x + y * y).squareRoot()
    }

    /// The path's outline as polylines, curves flattened; a closed subpath
    /// ends where it started.
    static func polylines(_ path: PlatformPath) -> [[CGPoint]] {
        var lines: [[CGPoint]] = []
        var line: [CGPoint] = []
        var current = CGPoint.zero
        func finish() {
            if line.count >= 2 { lines.append(line) }
            line = []
        }
        func to(_ q: CGPoint) {
            if line.isEmpty { line.append(current) }
            line.append(q)
            current = q
        }
        func ring(_ points: [CGPoint]) {
            finish()
            guard let first = points.first else { return }
            lines.append(points + [first])
        }
        func oval(center: CGPoint, rx: Double, ry: Double, from start: Double, steps: Int) -> [CGPoint] {
            (0..<steps).map { i in
                let angle = start + 2 * .pi * Double(i) / Double(steps)
                return CGPoint(x: Double(center.x) + rx * cos(angle), y: Double(center.y) + ry * sin(angle))
            }
        }
        for element in path.elements {
            switch element {
            case .move(let point):
                finish()
                current = point
            case .line(let point):
                to(point)
            case .quadCurve(let end, let control):
                let start = current
                for i in 1...16 {
                    let t = Double(i) / 16, u = 1 - t
                    to(CGPoint(x: u * u * Double(start.x) + 2 * u * t * Double(control.x) + t * t * Double(end.x),
                               y: u * u * Double(start.y) + 2 * u * t * Double(control.y) + t * t * Double(end.y)))
                }
            case .curve(let end, let c1, let c2):
                let start = current
                for i in 1...16 {
                    let t = Double(i) / 16, u = 1 - t
                    to(CGPoint(x: u * u * u * Double(start.x) + 3 * u * u * t * Double(c1.x) + 3 * u * t * t * Double(c2.x)
                                   + t * t * t * Double(end.x),
                               y: u * u * u * Double(start.y) + 3 * u * u * t * Double(c1.y) + 3 * u * t * t * Double(c2.y)
                                   + t * t * t * Double(end.y)))
                }
            case .closeSubpath:
                if let first = line.first { to(first) }
                finish()
            case .rect(let rect):
                let r = rect.standardized
                ring([CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY),
                      CGPoint(x: r.minX, y: r.maxY)])
            case .roundedRect(let rect, let cornerSize, _):
                let r = rect.standardized
                let rx = min(max(0, Double(cornerSize.width)), Double(r.width) / 2)
                let ry = min(max(0, Double(cornerSize.height)), Double(r.height) / 2)
                var points: [CGPoint] = []
                // Each corner a quarter of an ellipse, clockwise from the top right.
                let corners = [(Double(r.maxX) - rx, Double(r.minY) + ry, -Double.pi / 2),
                               (Double(r.maxX) - rx, Double(r.maxY) - ry, 0),
                               (Double(r.minX) + rx, Double(r.maxY) - ry, Double.pi / 2),
                               (Double(r.minX) + rx, Double(r.minY) + ry, Double.pi)]
                for (cx, cy, start) in corners {
                    for i in 0...8 {
                        let angle = start + (Double.pi / 2) * Double(i) / 8
                        points.append(CGPoint(x: cx + rx * cos(angle), y: cy + ry * sin(angle)))
                    }
                }
                ring(points)
            case .ellipse(let rect):
                let r = rect.standardized
                ring(oval(center: CGPoint(x: r.midX, y: r.midY), rx: Double(r.width) / 2, ry: Double(r.height) / 2,
                          from: 0, steps: 64))
            case .arc(let center, let radius, let startAngle, let endAngle, let clockwise):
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
                    if i == 0 && line.isEmpty { current = q } else { to(q) }
                }
            }
        }
        finish()
        return lines
    }
}
