import ShimSupport
import WSUPlatform

// How a view's layer tree is shown: Core Animation's compositing, done with
// the platform's canvases and containers.
//
// A view's own layer is shown by the view's element (ViewElements.swift):
// its background, contents and border on the view's canvas, under what
// `draw(_:)` records, or a plain background as the element's own; its clip,
// opacity and hidden state as the element's. Its sublayers, and the path of a
// view layer that is a CAShapeLayer, are drawn in the view's sublayer host, a
// container in front of the view's canvas and behind its hosted element and
// its subviews' elements. So sublayers are drawn over the view's drawing and
// under its subviews. (On a Mac a subview's layer is itself a sublayer, among
// the others; here the subviews are always in front.)
//
// Each layer draws, back to front: its shadow, background, contents, shape,
// sublayers (by zPosition, then in order) and border. Drawing goes on one
// canvas until a layer needs elements of its own:
//
// - A layer with an opacity below 1, or that masks to its bounds, is a
//   container that holds what it and its sublayers draw: faded as one group,
//   and clipped to its bounds, rounded by its corner radius.
// - A layer's shadow is the platform's shadow of an element whose own content
//   is clipped away, so that only the shadow shows: a canvas on which the
//   layer and its sublayers are drawn, or, for a shadow path, an empty
//   container clipped to the path. The platform blurs what the element covers.
//
// Coordinates. A layer's position, anchor point, transform, bounds origin,
// geometry flipping and its superlayer's sublayer transform make one affine
// transform from the layer's coordinates to the host's, which are the view's
// element's (y down). The view's layer's coordinates are its bounds, with y up
// unless it is geometry-flipped; AppKit flips the layer of a flipped view
// (NSView.wantsLayer). A transform's perspective is left out. Canvases are as
// large as what is drawn on them, also outside the view, but nothing is drawn
// more than a window's size beyond the view.
//
// Commit. Layers do not announce changes. At each commit, the end of a turn of
// the run loop, a layer-backed view compares a snapshot of its layer tree
// (`_NSLayerSnapshot`) with the last one, and draws the tree again when they
// differ. Nothing is animated.

// MARK: Snapshots

/// What of a layer and its sublayers is drawn: when two snapshots are equal,
/// the layers draw the same.
struct _NSLayerSnapshot: Equatable {
    struct Shape: Equatable {
        var path: CGPath?
        var fillColor: CGColor?
        var fillRule: CAShapeLayerFillRule
        var strokeColor: CGColor?
        var strokeStart: CGFloat
        var strokeEnd: CGFloat
        var lineWidth: CGFloat
        var miterLimit: CGFloat
        var lineCap: CAShapeLayerLineCap
        var lineJoin: CAShapeLayerLineJoin
        var lineDashPhase: CGFloat
        var lineDashPattern: [Double]?
    }

    /// An object compared by identity: a layer's contents.
    struct Identity: Equatable {
        let object: AnyObject
        static func == (lhs: Identity, rhs: Identity) -> Bool { lhs.object === rhs.object }
    }

    var bounds: CGRect
    var position: CGPoint
    var anchorPoint: CGPoint
    var zPosition: CGFloat
    var transform: CGAffineTransform
    var sublayerTransform: CGAffineTransform
    var isGeometryFlipped: Bool
    var isHidden: Bool
    var opacity: Float
    var masksToBounds: Bool
    var backgroundColor: CGColor?
    var cornerRadius: CGFloat
    var borderWidth: CGFloat
    var borderColor: CGColor?
    var contents: Identity?
    var contentsGravity: CALayerContentsGravity
    var contentsScale: CGFloat
    var shadowColor: CGColor?
    var shadowOpacity: Float
    var shadowRadius: CGFloat
    var shadowOffset: CGSize
    var shadowPath: CGPath?
    var shape: Shape?
    var sublayers: [_NSLayerSnapshot]

    init(_ layer: CALayer) {
        bounds = layer.bounds
        position = layer.position
        anchorPoint = layer.anchorPoint
        zPosition = layer.zPosition
        transform = layer.transform._planeTransform
        sublayerTransform = layer.sublayerTransform._planeTransform
        isGeometryFlipped = layer.isGeometryFlipped
        isHidden = layer.isHidden
        opacity = layer.opacity
        masksToBounds = layer.masksToBounds
        backgroundColor = layer.backgroundColor
        cornerRadius = layer.cornerRadius
        borderWidth = layer.borderWidth
        borderColor = layer.borderColor
        switch layer.contents {
        case let image as CGImage: contents = Identity(object: image)
        case let image as NSImage: contents = Identity(object: image)
        default: contents = nil
        }
        contentsGravity = layer.contentsGravity
        contentsScale = layer.contentsScale
        shadowColor = layer.shadowColor
        shadowOpacity = layer.shadowOpacity
        shadowRadius = layer.shadowRadius
        shadowOffset = layer.shadowOffset
        shadowPath = layer.shadowPath
        if let shape = layer as? CAShapeLayer {
            self.shape = Shape(path: shape.path, fillColor: shape.fillColor, fillRule: shape.fillRule,
                               strokeColor: shape.strokeColor, strokeStart: shape.strokeStart, strokeEnd: shape.strokeEnd,
                               lineWidth: shape.lineWidth, miterLimit: shape.miterLimit, lineCap: shape.lineCap,
                               lineJoin: shape.lineJoin, lineDashPhase: shape.lineDashPhase,
                               lineDashPattern: shape.lineDashPattern?.map(\.doubleValue))
        } else {
            shape = nil
        }
        sublayers = (layer.sublayers ?? []).map(_NSLayerSnapshot.init)
    }
}

// MARK: What is drawn

/// Commands in the host's coordinates, with where they draw.
struct _NSLayerDrawing {
    var commands: [DrawCommand] = []
    /// The rectangle the commands draw in, erring large; null for none.
    var extent: CGRect = .null

    var isEmpty: Bool { commands.isEmpty }

    mutating func append(_ other: _NSLayerDrawing) {
        guard !other.isEmpty else { return }
        commands += other.commands
        extent = extent.union(other.extent)
    }
}

/// What casts a layer's shadow.
enum _NSShadowCaster {
    /// The layer and its sublayers, drawn.
    case drawing(_NSLayerDrawing)
    /// The layer's shadow path, in the host's coordinates.
    case path(PlatformPath)
}

/// One of the things a view's sublayers are shown with, back to front.
indirect enum _NSLayerItem {
    /// Drawing on a canvas.
    case drawing(_NSLayerDrawing)
    /// Items shown as one: faded by `opacity`, and cut to `clip`, a path in
    /// the host's coordinates.
    case group(opacity: Double, clip: PlatformPath?, items: [_NSLayerItem])
    /// A shadow alone.
    case shadow(PlatformShadow, caster: _NSShadowCaster)
}

/// A list of items in which consecutive drawing goes on one canvas.
struct _NSLayerItems {
    private(set) var items: [_NSLayerItem] = []

    mutating func append(_ drawing: _NSLayerDrawing) {
        guard !drawing.isEmpty else { return }
        if case .drawing(var last)? = items.last {
            last.append(drawing)
            items[items.count - 1] = .drawing(last)
        } else {
            items.append(.drawing(drawing))
        }
    }

    mutating func append(_ item: _NSLayerItem) {
        if case .drawing(let drawing) = item { append(drawing) } else { items.append(item) }
    }

    mutating func append(contentsOf other: [_NSLayerItem]) {
        for item in other { append(item) }
    }
}

/// Where a layer is: how its coordinates map to the host's, and whether its
/// contents are flipped to stay upright (an odd number of geometry flips).
struct _NSLayerPlace {
    var transform: CGAffineTransform
    var contentsAreFlipped: Bool

    /// The place of a view's layer in the view's element of `elementSize`:
    /// its bounds fill the element, y up unless it is geometry-flipped.
    static func root(_ layer: CALayer, elementSize: CGSize) -> _NSLayerPlace {
        let space = _NSGeometry.ViewSpace(bounds: layer.bounds, elementSize: elementSize, isFlipped: layer.isGeometryFlipped)
        let t = _NSGeometry.drawingTransform(for: space)
        return _NSLayerPlace(transform: CGAffineTransform(a: CGFloat(t.a), b: CGFloat(t.b), c: CGFloat(t.c), d: CGFloat(t.d),
                                                          tx: CGFloat(t.tx), ty: CGFloat(t.ty)),
                             contentsAreFlipped: layer.isGeometryFlipped)
    }

    /// The place of `layer`, a sublayer of `parent`, which is at this place.
    func sublayer(_ layer: CALayer, of parent: CALayer) -> _NSLayerPlace {
        let bounds = layer.bounds
        let anchor = CGPoint(x: bounds.minX + layer.anchorPoint.x * bounds.width,
                             y: bounds.minY + layer.anchorPoint.y * bounds.height)
        var toParent = CGAffineTransform.identity
        if layer.isGeometryFlipped {
            toParent = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: bounds.minY + bounds.maxY)
        }
        toParent = toParent.concatenating(CGAffineTransform(translationX: -anchor.x, y: -anchor.y))
            .concatenating(layer.transform._planeTransform)
            .concatenating(CGAffineTransform(translationX: layer.position.x, y: layer.position.y))
        if !CATransform3DIsIdentity(parent.sublayerTransform) {
            // About the superlayer's anchor point.
            let b = parent.bounds
            let pivot = CGPoint(x: b.minX + parent.anchorPoint.x * b.width, y: b.minY + parent.anchorPoint.y * b.height)
            toParent = toParent.concatenating(CGAffineTransform(translationX: -pivot.x, y: -pivot.y))
                .concatenating(parent.sublayerTransform._planeTransform)
                .concatenating(CGAffineTransform(translationX: pivot.x, y: pivot.y))
        }
        return _NSLayerPlace(transform: toParent.concatenating(transform),
                             contentsAreFlipped: contentsAreFlipped != layer.isGeometryFlipped)
    }
}

// MARK: Drawing a layer

/// Draws layers into items. Contents images come from `images`.
@MainActor
struct _NSLayerPainter {
    let images: _NSLayerImages

    /// The sublayers of a view's layer, and its shape when it is a shape
    /// layer: what the view's sublayer host shows.
    func sublayerItems(of root: CALayer, at place: _NSLayerPlace) -> [_NSLayerItem] {
        var items = _NSLayerItems()
        items.append(shape(of: root, at: place, alpha: nil))
        for (child, childPlace) in sublayers(of: root, at: place) {
            items.append(contentsOf: self.items(for: child, at: childPlace))
        }
        return items.items
    }

    /// The same, drawn as one, for the shadow of the view's layer.
    func sublayerSilhouette(of root: CALayer, at place: _NSLayerPlace) -> _NSLayerDrawing {
        var drawing = _NSLayerDrawing()
        drawing.append(shape(of: root, at: place, alpha: nil))
        for (child, childPlace) in sublayers(of: root, at: place) {
            silhouette(of: child, at: childPlace, alpha: Double(min(1, child.opacity)), into: &drawing)
        }
        return drawing
    }

    /// A layer's sublayers, back to front, with their places.
    private func sublayers(of layer: CALayer, at place: _NSLayerPlace) -> [(CALayer, _NSLayerPlace)] {
        let ordered = (layer.sublayers ?? []).enumerated().sorted {
            ($0.element.zPosition, $0.offset) < ($1.element.zPosition, $1.offset)
        }
        return ordered.map { ($0.element, place.sublayer($0.element, of: layer)) }
    }

    /// Everything a layer shows.
    func items(for layer: CALayer, at place: _NSLayerPlace) -> [_NSLayerItem] {
        guard !layer.isHidden, layer.opacity > 0 else { return [] }
        if layer is CAMetalLayer { unimplemented("showing a CAMetalLayer as a sublayer rather than as a view's layer") }
        var items = _NSLayerItems()
        if let shadow = _NSLayerPainter.shadow(of: layer, at: place), let caster = caster(of: layer, at: place) {
            items.append(.shadow(shadow, caster: caster))
        }
        items.append(background(of: layer, at: place, alpha: nil))
        items.append(contents(of: layer, at: place, alpha: nil))
        items.append(shape(of: layer, at: place, alpha: nil))
        for (child, childPlace) in sublayers(of: layer, at: place) {
            items.append(contentsOf: self.items(for: child, at: childPlace))
        }
        items.append(border(of: layer, at: place, alpha: nil))
        guard !items.items.isEmpty else { return [] }
        let opacity = Double(min(1, layer.opacity))
        let clip = layer.masksToBounds ? _NSLayerPainter.boundsPath(of: layer, at: place) : nil
        if opacity < 1 || clip != nil { return [.group(opacity: opacity, clip: clip, items: items.items)] }
        return items.items
    }

    /// What casts a layer's shadow: its shadow path, or itself and its
    /// sublayers. Nil when that is nothing, which casts no shadow.
    func caster(of layer: CALayer, at place: _NSLayerPlace) -> _NSShadowCaster? {
        if let path = layer.shadowPath {
            return path.isEmpty ? nil : .path(_NSLayerPainter.platformPath(path, transform: place.transform))
        }
        var drawing = _NSLayerDrawing()
        silhouette(of: layer, at: place, alpha: 1, into: &drawing)
        return drawing.isEmpty ? nil : .drawing(drawing)
    }

    /// A layer and its sublayers drawn on one canvas: each sublayer's
    /// opacity applies to each thing it draws, and shadows are left out.
    private func silhouette(of layer: CALayer, at place: _NSLayerPlace, alpha: Double, into drawing: inout _NSLayerDrawing) {
        guard !layer.isHidden, layer.opacity > 0 else { return }
        let shown: Double? = alpha < 1 ? alpha : nil
        var inner = _NSLayerDrawing()
        inner.append(background(of: layer, at: place, alpha: shown))
        inner.append(contents(of: layer, at: place, alpha: shown))
        inner.append(shape(of: layer, at: place, alpha: shown))
        for (child, childPlace) in sublayers(of: layer, at: place) {
            silhouette(of: child, at: childPlace, alpha: alpha * Double(min(1, child.opacity)), into: &inner)
        }
        inner.append(border(of: layer, at: place, alpha: shown))
        guard !inner.isEmpty else { return }
        if layer.masksToBounds {
            let clip = _NSLayerPainter.boundsPath(of: layer, at: place)
            inner.commands = [.saveState, .clip(clip, usesEvenOddRule: false)] + inner.commands + [.restoreState]
        }
        drawing.append(inner)
    }

    // MARK: A layer's own drawing

    /// Commands in a layer's coordinates, put in the host's.
    private func placed(_ commands: [DrawCommand], at place: _NSLayerPlace, alpha: Double?, extent: CGRect) -> _NSLayerDrawing {
        guard !commands.isEmpty else { return _NSLayerDrawing() }
        var list: [DrawCommand] = [.saveState, .concatenate(_NSLayerPainter.platformTransform(place.transform))]
        if let alpha { list.append(.setOpacity(alpha)) }
        list += commands
        list.append(.restoreState)
        // A point of antialiasing around the edges.
        let host = extent.isNull ? CGRect.null : extent.applying(place.transform).insetBy(dx: -1, dy: -1)
        return _NSLayerDrawing(commands: list, extent: host)
    }

    func background(of layer: CALayer, at place: _NSLayerPlace, alpha: Double?) -> _NSLayerDrawing {
        let color = _NSLayerState.color(layer.backgroundColor)
        let bounds = layer.bounds
        guard color.alpha > 0, bounds.width > 0, bounds.height > 0 else { return _NSLayerDrawing() }
        let path = _NSLayerPainter.roundedRect(bounds, radius: layer.cornerRadius)
        return placed([.fill(path, .color(color), usesEvenOddRule: false)], at: place, alpha: alpha, extent: bounds)
    }

    /// The contents image, placed by the contents gravity and drawn upright.
    func contents(of layer: CALayer, at place: _NSLayerPlace, alpha: Double?) -> _NSLayerDrawing {
        guard let contents = layer.contents,
              let found = images.image(for: contents, contentsScale: layer.contentsScale) else { return _NSLayerDrawing() }
        let rect = _NSLayerPainter.contentsRect(layer.contentsGravity, bounds: layer.bounds, size: found.size)
        guard rect.width > 0, rect.height > 0 else { return _NSLayerDrawing() }
        let draw = DrawCommand.image(found.image, in: rect, interpolation: .default, tint: nil)
        // Images are stored top-down. Where y grows upward the image is
        // mirrored about its rectangle's midline to stand upright.
        let commands: [DrawCommand] = place.contentsAreFlipped
            ? [draw] : [.saveState, .concatenate(_NSGeometry.uprightTransform(in: rect)), draw, .restoreState]
        return placed(commands, at: place, alpha: alpha, extent: rect)
    }

    /// A shape layer's path, filled and then stroked.
    func shape(of layer: CALayer, at place: _NSLayerPlace, alpha: Double?) -> _NSLayerDrawing {
        guard let shape = layer as? CAShapeLayer, let path = shape.path, !path.isEmpty else { return _NSLayerDrawing() }
        var commands: [DrawCommand] = []
        var extent = CGRect.null
        let fill = _NSLayerState.color(shape.fillColor)
        if fill.alpha > 0 {
            commands.append(.fill(_NSLayerPainter.platformPath(path), .color(fill), usesEvenOddRule: shape.fillRule == .evenOdd))
            extent = path.boundingBox
        }
        let stroke = _NSLayerState.color(shape.strokeColor)
        let width = shape.lineWidth
        if stroke.alpha > 0, width > 0, width.isFinite,
           let stroked = _NSPathTrimming.part(of: path, from: shape.strokeStart, to: shape.strokeEnd) {
            let style = StrokeStyle(lineWidth: Double(width), cap: _NSLayerPainter.lineCap(shape.lineCap),
                                    join: _NSLayerPainter.lineJoin(shape.lineJoin), miterLimit: Double(shape.miterLimit),
                                    dashes: _NSLayerPainter.dashes(shape.lineDashPattern),
                                    dashPhase: Double(shape.lineDashPhase))
            commands.append(.stroke(_NSLayerPainter.platformPath(stroked), .color(stroke), style))
            // How far a stroke reaches beyond its path: half its width, more
            // at a mitred corner or a square cap.
            let joinReach = shape.lineJoin == .miter ? max(1, shape.miterLimit) : 1
            let reach = width / 2 * max(joinReach, shape.lineCap == .square ? 2.squareRoot() : 1)
            extent = extent.union(stroked.boundingBox.insetBy(dx: -reach, dy: -reach))
        }
        return placed(commands, at: place, alpha: alpha, extent: extent)
    }

    /// The border, inside the bounds, over the contents and the sublayers.
    func border(of layer: CALayer, at place: _NSLayerPlace, alpha: Double?) -> _NSLayerDrawing {
        let color = _NSLayerState.color(layer.borderColor)
        let width = layer.borderWidth
        let bounds = layer.bounds
        guard color.alpha > 0, width > 0, bounds.width > 0, bounds.height > 0 else { return _NSLayerDrawing() }
        let radius = _NSLayerPainter.cornerRadius(of: layer)
        let command: DrawCommand
        if 2 * width >= min(bounds.width, bounds.height) {
            // A border as wide as half the layer covers all of it.
            command = .fill(_NSLayerPainter.roundedRect(bounds, radius: radius), .color(color), usesEvenOddRule: false)
        } else {
            let inset = width / 2
            command = .stroke(_NSLayerPainter.roundedRect(bounds.insetBy(dx: inset, dy: inset), radius: max(0, radius - inset)),
                              .color(color), StrokeStyle(lineWidth: Double(width)))
        }
        return placed([command], at: place, alpha: alpha, extent: bounds)
    }

    // MARK: Values

    /// A layer's shadow as the platform's, in the host's coordinates, or nil
    /// when it has none to show.
    nonisolated static func shadow(of layer: CALayer, at place: _NSLayerPlace) -> PlatformShadow? {
        guard layer.shadowOpacity > 0 else { return nil }
        var color = _NSLayerState.color(layer.shadowColor)
        color.alpha *= min(1, layer.shadowOpacity)
        guard color.alpha > 0 else { return nil }
        let t = place.transform
        let offset = layer.shadowOffset
        let scale = abs(t.a * t.d - t.b * t.c).squareRoot()
        // The platform's radius is twice the standard deviation of the blur;
        // Core Animation's is the standard deviation.
        return PlatformShadow(color: color, radius: Double(2 * max(0, layer.shadowRadius) * scale),
                              offset: CGSize(width: t.a * offset.width + t.c * offset.height,
                                             height: t.b * offset.width + t.d * offset.height))
    }

    nonisolated static func cornerRadius(of layer: CALayer) -> CGFloat {
        min(max(0, layer.cornerRadius), layer.bounds.width / 2, layer.bounds.height / 2)
    }

    nonisolated static func roundedRect(_ rect: CGRect, radius: CGFloat) -> PlatformPath {
        let r = min(max(0, radius), rect.width / 2, rect.height / 2)
        return r > 0 ? PlatformPath([.roundedRect(rect, cornerSize: CGSize(width: r, height: r), continuous: false)]) : .rect(rect)
    }

    /// A layer's bounds rounded by its corner radius, in the host's coordinates.
    nonisolated static func boundsPath(of layer: CALayer, at place: _NSLayerPlace) -> PlatformPath {
        let bounds = layer.bounds, radius = cornerRadius(of: layer), t = place.transform
        if t.b == 0, t.c == 0 {
            let rect = bounds.applying(t)
            let rx = radius * abs(t.a), ry = radius * abs(t.d)
            return rx > 0 && ry > 0
                ? PlatformPath([.roundedRect(rect, cornerSize: CGSize(width: rx, height: ry), continuous: false)]) : .rect(rect)
        }
        let path = CGMutablePath()
        if radius > 0 {
            path.addRoundedRect(in: bounds, cornerWidth: radius, cornerHeight: radius, transform: t)
        } else {
            path.addRect(bounds, transform: t)
        }
        return platformPath(path)
    }

    /// Where contents of `size` points go in `bounds`. The positions name
    /// the layer's own coordinates: top is the edge where y is greatest.
    nonisolated static func contentsRect(_ gravity: CALayerContentsGravity, bounds: CGRect, size: CGSize) -> CGRect {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: x, y: y, width: size.width, height: size.height) }
        let midX = bounds.midX - size.width / 2, midY = bounds.midY - size.height / 2
        let top = bounds.maxY - size.height, right = bounds.maxX - size.width
        switch gravity {
        case .center: return at(midX, midY)
        case .top: return at(midX, top)
        case .bottom: return at(midX, bounds.minY)
        case .left: return at(bounds.minX, midY)
        case .right: return at(right, midY)
        case .topLeft: return at(bounds.minX, top)
        case .topRight: return at(right, top)
        case .bottomLeft: return at(bounds.minX, bounds.minY)
        case .bottomRight: return at(right, bounds.minY)
        case .resizeAspect, .resizeAspectFill:
            guard size.width > 0, size.height > 0 else { return bounds }
            let sx = bounds.width / size.width, sy = bounds.height / size.height
            let scale = gravity == .resizeAspect ? min(sx, sy) : max(sx, sy)
            let fitted = CGSize(width: size.width * scale, height: size.height * scale)
            return CGRect(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2,
                          width: fitted.width, height: fitted.height)
        default:
            // `resize`, and any gravity Core Animation does not name.
            return bounds
        }
    }

    /// A dash pattern as the platform takes it: lengths of at least zero,
    /// an odd count repeated so that dashes and gaps alternate, and empty
    /// for a solid line.
    nonisolated static func dashes(_ pattern: [NSNumber]?) -> [Double] {
        let lengths = (pattern ?? []).map { length -> Double in
            let value = length.doubleValue
            return value.isFinite ? max(0, value) : 0
        }
        guard lengths.contains(where: { $0 > 0 }) else { return [] }
        return lengths.count % 2 == 1 ? lengths + lengths : lengths
    }

    nonisolated static func lineCap(_ cap: CAShapeLayerLineCap) -> LineCap {
        switch cap {
        case .round: return .round
        case .square: return .square
        default: return .butt
        }
    }

    nonisolated static func lineJoin(_ join: CAShapeLayerLineJoin) -> LineJoin {
        switch join {
        case .round: return .round
        case .bevel: return .bevel
        default: return .miter
        }
    }

    nonisolated static func platformTransform(_ t: CGAffineTransform) -> PlatformTransform {
        PlatformTransform(a: Double(t.a), b: Double(t.b), c: Double(t.c), d: Double(t.d), tx: Double(t.tx), ty: Double(t.ty))
    }

    /// A Core Graphics path as the platform takes it, moved by `transform`.
    nonisolated static func platformPath(_ path: CGPath, transform: CGAffineTransform = .identity) -> PlatformPath {
        var elements: [PlatformPath.Element] = []
        path.applyWithBlock { element in
            let points = element.pointee.points
            func point(_ index: Int) -> CGPoint { points[index].applying(transform) }
            switch element.pointee.type {
            case .moveToPoint: elements.append(.move(to: point(0)))
            case .addLineToPoint: elements.append(.line(to: point(0)))
            case .addQuadCurveToPoint: elements.append(.quadCurve(to: point(1), control: point(0)))
            case .addCurveToPoint: elements.append(.curve(to: point(2), control1: point(0), control2: point(1)))
            case .closeSubpath: elements.append(.closeSubpath)
            }
        }
        return PlatformPath(elements)
    }
}

// MARK: Contents images

/// The platform's images for the contents of a view's layers, kept while a
/// layer shows them.
@MainActor
final class _NSLayerImages {
    private typealias Entry = (object: AnyObject, image: any PlatformImage)
    private var kept: [ObjectIdentifier: Entry] = [:]
    private var used: [ObjectIdentifier: Entry] = [:]

    /// The image for a layer's contents, and its size in points: a CGImage's
    /// pixels divided by the contents scale, an NSImage's own size. Nil for
    /// contents that are neither, or have no pixels.
    func image(for contents: Any, contentsScale: CGFloat) -> (image: any PlatformImage, size: CGSize)? {
        let object: AnyObject, size: CGSize
        let make: () -> (any PlatformImage)?
        switch contents {
        case let image as CGImage:
            let scale = contentsScale > 0 && contentsScale.isFinite ? contentsScale : 1
            object = image
            size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
            make = { NSImage(cgImage: image, size: .zero)._platformImage() }
        case let image as NSImage:
            object = image
            size = image.size
            make = {
                image._platformImage() ?? image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    .flatMap { NSImage(cgImage: $0, size: image.size)._platformImage() }
            }
        default:
            return nil
        }
        let key = ObjectIdentifier(object)
        if let entry = used[key] ?? kept[key] {
            used[key] = entry
            return (entry.image, size)
        }
        guard let image = make() else { return nil }
        used[key] = (object, image)
        return (image, size)
    }

    /// Lets go of the images no layer showed since the last call.
    func endPass() {
        kept = used
        used = [:]
    }
}

// MARK: Elements

/// The elements that show what a view's layer tree draws besides the view's
/// own canvas: the sublayer host and its contents, and the element that
/// casts the shadow of the view's layer. Kept from one commit to the next,
/// and reused where the items keep their kinds.
@MainActor
final class _NSLayerElements {
    /// An element shown for an item.
    indirect enum Node {
        case canvas(any PlatformCanvasElement)
        case group(any PlatformElement, children: [Node])
        case drawnShadow(any PlatformCanvasElement)
        case pathShadow(any PlatformElement)

        var element: any PlatformElement {
            switch self {
            case .canvas(let element): return element
            case .group(let element, _): return element
            case .drawnShadow(let element): return element
            case .pathShadow(let element): return element
            }
        }
    }

    let images = _NSLayerImages()
    /// Holds what the sublayers are shown with, while there is anything.
    private(set) var host: (any PlatformElement)?
    private var hostNodes: [Node] = []
    /// Casts the shadow of the view's layer, while it has one.
    private(set) var shadow: Node?
    /// The view layer's shape and sublayers drawn as one, for its shadow.
    var silhouette = _NSLayerDrawing()

    /// Shows `items` in the host, made when there is something to show. A
    /// new host is inserted into `parent` at `index`. `size` is the view's
    /// element's; nothing is drawn outside `limit`.
    func showSublayers(_ items: [_NSLayerItem], in parent: any PlatformElement, at index: Int, size: CGSize, limit: CGRect) {
        if items.isEmpty {
            removeHost()
            return
        }
        let host: any PlatformElement
        if let existing = self.host {
            host = existing
        } else {
            host = Platform.current.makeContainer()
            host.isHitTestable = false
            parent.insertChild(host, at: index)
            self.host = host
        }
        let frame = CGRect(origin: .zero, size: size)
        if host.frame != frame { host.frame = frame }
        hostNodes = _NSLayerElements.reconcile(items, in: host, old: hostNodes, size: size, limit: limit)
    }

    func removeHost() {
        host?.removeFromParent()
        host = nil
        hostNodes = []
    }

    /// Shows the shadow of the view's layer, inserting a new element into
    /// `parent` at `index`, or removes it when `shadow` is nil.
    func showShadow(_ shadow: PlatformShadow?, caster: _NSShadowCaster?, in parent: any PlatformElement, at index: Int,
                    size: CGSize, limit: CGRect) {
        guard let shadow, let caster else {
            removeShadow()
            return
        }
        let node = _NSLayerElements.shadowNode(shadow, caster: caster, reusing: self.shadow, size: size, limit: limit)
        if node.element !== self.shadow?.element {
            self.shadow?.element.removeFromParent()
            parent.insertChild(node.element, at: index)
        }
        self.shadow = node
    }

    func removeShadow() {
        shadow?.element.removeFromParent()
        shadow = nil
    }

    func removeAll() {
        removeHost()
        removeShadow()
        silhouette = _NSLayerDrawing()
    }

    // MARK: Reconciling

    /// Makes `parent`'s children show `items`, reusing the nodes of `old`
    /// position by position where they are of the same kind.
    private static func reconcile(_ items: [_NSLayerItem], in parent: any PlatformElement, old: [Node], size: CGSize,
                                  limit: CGRect) -> [Node] {
        var nodes: [Node] = []
        for (index, item) in items.enumerated() {
            let existing = index < old.count ? old[index] : nil
            let node: Node
            switch item {
            case .drawing(let drawing):
                let canvas: any PlatformCanvasElement
                if case .canvas(let reused)? = existing { canvas = reused } else { canvas = makeCanvas() }
                show(drawing, on: canvas, limit: limit)
                node = .canvas(canvas)
            case .group(let opacity, let clip, let children):
                let container: any PlatformElement, previous: [Node]
                if case .group(let reused, let reusedChildren)? = existing {
                    (container, previous) = (reused, reusedChildren)
                } else {
                    (container, previous) = (makeContainer(), [])
                }
                let frame = CGRect(origin: .zero, size: size)
                if container.frame != frame { container.frame = frame }
                if container.opacity != opacity { container.opacity = opacity }
                if container.clip != clip { container.clip = clip }
                node = .group(container, children: reconcile(children, in: container, old: previous, size: size, limit: limit))
            case .shadow(let shadow, let caster):
                node = shadowNode(shadow, caster: caster, reusing: existing, size: size, limit: limit)
            }
            if node.element !== existing?.element {
                parent.insertChild(node.element, at: index)
                existing?.element.removeFromParent()
            }
            nodes.append(node)
        }
        for leftover in old.dropFirst(items.count) { leftover.element.removeFromParent() }
        return nodes
    }

    /// The element that casts a shadow: a canvas, with its drawing clipped
    /// away, or an empty container clipped to the shadow path.
    private static func shadowNode(_ shadow: PlatformShadow, caster: _NSShadowCaster, reusing existing: Node?,
                                   size: CGSize, limit: CGRect) -> Node {
        switch caster {
        case .drawing(let drawing):
            let canvas: any PlatformCanvasElement
            if case .drawnShadow(let reused)? = existing { canvas = reused } else { canvas = makeCanvas() }
            // An empty path clips everything; the shadow is outside the clip.
            if canvas.clip != PlatformPath() { canvas.clip = PlatformPath() }
            show(drawing, on: canvas, limit: limit)
            if canvas.shadow != shadow { canvas.shadow = shadow }
            return .drawnShadow(canvas)
        case .path(let path):
            let container: any PlatformElement
            if case .pathShadow(let reused)? = existing { container = reused } else { container = makeContainer() }
            let frame = CGRect(origin: .zero, size: size)
            if container.frame != frame { container.frame = frame }
            if container.clip != path { container.clip = path }
            if container.shadow != shadow { container.shadow = shadow }
            return .pathShadow(container)
        }
    }

    private static func makeCanvas() -> any PlatformCanvasElement {
        let canvas = Platform.current.makeCanvas()
        canvas.isHitTestable = false
        return canvas
    }

    private static func makeContainer() -> any PlatformElement {
        let container = Platform.current.makeContainer()
        container.isHitTestable = false
        return container
    }

    /// Gives a canvas a drawing: the canvas covers what the drawing covers
    /// inside `limit`, on a grid of 4 points from the host's origin, so that
    /// its pixels line up with the host's at every scale Windows uses.
    static func show(_ drawing: _NSLayerDrawing, on canvas: any PlatformCanvasElement, limit: CGRect) {
        let area = drawing.extent.intersection(limit)
        guard !area.isNull, area.width > 0, area.height > 0 else {
            if canvas.frame != .zero { canvas.frame = .zero }
            canvas.draw([], size: .zero)
            return
        }
        let grid: CGFloat = 4
        let minX = (area.minX / grid).rounded(.down) * grid, minY = (area.minY / grid).rounded(.down) * grid
        let maxX = (area.maxX / grid).rounded(.up) * grid, maxY = (area.maxY / grid).rounded(.up) * grid
        let frame = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        if canvas.frame != frame { canvas.frame = frame }
        let commands = frame.origin == .zero
            ? drawing.commands
            : [.concatenate(PlatformTransform(a: 1, b: 0, c: 0, d: 1, tx: Double(-minX), ty: Double(-minY)))] + drawing.commands
        canvas.draw(commands, size: frame.size)
    }
}

// MARK: Trimming a path

/// The part of a path between two fractions of its length, for a shape
/// layer's `strokeStart` and `strokeEnd`. Lengths along curves are measured
/// on fine chords; curves are cut exactly, by de Casteljau's construction.
enum _NSPathTrimming {
    private enum Segment {
        case line(CGPoint, CGPoint)
        case quad(CGPoint, CGPoint, CGPoint)
        case cubic(CGPoint, CGPoint, CGPoint, CGPoint)
    }

    private struct Subpath {
        var start: CGPoint
        var segments: [Segment] = []
        var closed = false
    }

    /// The part of `path` from `start` to `end`, each a fraction of its
    /// length from 0 to 1: the path itself when that is all of it, nil when
    /// it is nothing.
    static func part(of path: CGPath, from start: CGFloat, to end: CGFloat) -> CGPath? {
        let from = min(max(start.isFinite ? start : 0, 0), 1), to = min(max(end.isFinite ? end : 1, 0), 1)
        guard to > from else { return nil }
        if from == 0, to == 1 { return path }
        let subpaths = self.subpaths(of: path)
        let lengths = subpaths.map { $0.segments.map(length) }
        let total = lengths.joined().reduce(0, +)
        guard total > 0 else { return nil }
        let low = from * total, high = to * total
        let result = CGMutablePath()
        var offset: CGFloat = 0
        for (subpath, segmentLengths) in zip(subpaths, lengths) {
            let subpathStart = offset
            var drawing = false
            for (segment, length) in zip(subpath.segments, segmentLengths) {
                defer { offset += length }
                let segmentLow = max(low, offset), segmentHigh = min(high, offset + length)
                guard length > 0, segmentHigh > segmentLow else {
                    // A segment wholly before or after the part breaks the stroke.
                    if length > 0 { drawing = false }
                    continue
                }
                let piece = cut(segment, from: parameter(segment, at: segmentLow - offset, of: length),
                                to: parameter(segment, at: segmentHigh - offset, of: length))
                if !drawing || segmentLow > offset { result.move(to: firstPoint(piece)) }
                append(piece, to: result)
                drawing = segmentHigh >= offset + length
            }
            // A closed subpath drawn whole stays closed, so that its ends join.
            if subpath.closed, low <= subpathStart, high >= offset { result.closeSubpath() }
        }
        return result.isEmpty ? nil : result
    }

    private static func subpaths(of path: CGPath) -> [Subpath] {
        var subpaths: [Subpath] = []
        var current: Subpath?
        var point = CGPoint.zero
        func finish() {
            if let subpath = current, !subpath.segments.isEmpty { subpaths.append(subpath) }
            current = nil
        }
        path.applyWithBlock { element in
            let points = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint:
                finish()
                point = points[0]
                current = Subpath(start: point)
            case .addLineToPoint:
                if current == nil { current = Subpath(start: point) }
                current!.segments.append(.line(point, points[0]))
                point = points[0]
            case .addQuadCurveToPoint:
                if current == nil { current = Subpath(start: point) }
                current!.segments.append(.quad(point, points[0], points[1]))
                point = points[1]
            case .addCurveToPoint:
                if current == nil { current = Subpath(start: point) }
                current!.segments.append(.cubic(point, points[0], points[1], points[2]))
                point = points[2]
            case .closeSubpath:
                guard var subpath = current else { break }
                if point != subpath.start { subpath.segments.append(.line(point, subpath.start)) }
                subpath.closed = true
                point = subpath.start
                current = subpath
                finish()
            }
        }
        finish()
        return subpaths
    }

    private static let samples = 64

    private static func point(_ segment: Segment, at t: CGFloat) -> CGPoint {
        let u = 1 - t
        switch segment {
        case .line(let a, let b):
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        case .quad(let a, let b, let c):
            return CGPoint(x: u * u * a.x + 2 * u * t * b.x + t * t * c.x, y: u * u * a.y + 2 * u * t * b.y + t * t * c.y)
        case .cubic(let a, let b, let c, let d):
            let (wa, wb, wc, wd) = (u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t)
            return CGPoint(x: wa * a.x + wb * b.x + wc * c.x + wd * d.x, y: wa * a.y + wb * b.y + wc * c.y + wd * d.y)
        }
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot()
    }

    /// Lengths along the segment at evenly spaced parameters.
    private static func table(_ segment: Segment) -> [CGFloat] {
        if case .line(let a, let b) = segment { return [0, distance(a, b)] }
        var lengths: [CGFloat] = [0]
        var previous = point(segment, at: 0)
        for step in 1...samples {
            let next = point(segment, at: CGFloat(step) / CGFloat(samples))
            lengths.append(lengths[lengths.count - 1] + distance(previous, next))
            previous = next
        }
        return lengths
    }

    private static func length(_ segment: Segment) -> CGFloat { table(segment).last ?? 0 }

    /// The parameter at which the segment has run `distance` of its `length`.
    private static func parameter(_ segment: Segment, at distance: CGFloat, of length: CGFloat) -> CGFloat {
        guard length > 0 else { return 0 }
        if distance <= 0 { return 0 }
        if distance >= length { return 1 }
        let lengths = table(segment)
        let steps = lengths.count - 1
        var index = 0
        while index < steps - 1, lengths[index + 1] < distance { index += 1 }
        let span = lengths[index + 1] - lengths[index]
        let fraction = span > 0 ? (distance - lengths[index]) / span : 0
        return (CGFloat(index) + fraction) / CGFloat(steps)
    }

    /// The segment between two parameters.
    private static func cut(_ segment: Segment, from t0: CGFloat, to t1: CGFloat) -> Segment {
        func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
        // The part before `t`, and then the part of that after `t0 / t`.
        func head(_ segment: Segment, _ t: CGFloat) -> Segment {
            switch segment {
            case .line(let a, let b): return .line(a, lerp(a, b, t))
            case .quad(let a, let b, let c):
                let ab = lerp(a, b, t), bc = lerp(b, c, t)
                return .quad(a, ab, lerp(ab, bc, t))
            case .cubic(let a, let b, let c, let d):
                let ab = lerp(a, b, t), bc = lerp(b, c, t), cd = lerp(c, d, t)
                let abc = lerp(ab, bc, t), bcd = lerp(bc, cd, t)
                return .cubic(a, ab, abc, lerp(abc, bcd, t))
            }
        }
        func tail(_ segment: Segment, _ t: CGFloat) -> Segment {
            switch segment {
            case .line(let a, let b): return .line(lerp(a, b, t), b)
            case .quad(let a, let b, let c):
                let ab = lerp(a, b, t), bc = lerp(b, c, t)
                return .quad(lerp(ab, bc, t), bc, c)
            case .cubic(let a, let b, let c, let d):
                let ab = lerp(a, b, t), bc = lerp(b, c, t), cd = lerp(c, d, t)
                let abc = lerp(ab, bc, t), bcd = lerp(bc, cd, t)
                return .cubic(lerp(abc, bcd, t), bcd, cd, d)
            }
        }
        let before = t1 < 1 ? head(segment, t1) : segment
        guard t0 > 0, t1 > 0 else { return before }
        return tail(before, min(1, t0 / t1))
    }

    private static func firstPoint(_ segment: Segment) -> CGPoint {
        switch segment {
        case .line(let a, _), .quad(let a, _, _), .cubic(let a, _, _, _): return a
        }
    }

    private static func append(_ segment: Segment, to path: CGMutablePath) {
        switch segment {
        case .line(_, let b): path.addLine(to: b)
        case .quad(_, let b, let c): path.addQuadCurve(to: c, control: b)
        case .cubic(_, let b, let c, let d): path.addCurve(to: d, control1: b, control2: c)
        }
    }
}
