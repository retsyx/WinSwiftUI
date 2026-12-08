@testable import WSUAppKit
import WSUPlatform
import XCTest

// A view's sublayers, drawn by Runtime/LayerTree.swift. Each test shows a view
// in a headless window, ends a turn of the loop (when layer changes are
// committed), and checks the elements made and, through the headless
// platform's software rendering, the pixels they draw. The headless platform
// draws no shadows, so a shadow is checked as the element that casts it.

/// An unflipped or flipped layer-backed view.
private final class LayerView: NSView {
    var flipped = false
    override var isFlipped: Bool { flipped }
}

/// A view that draws a blue rectangle over its bounds.
private final class DrawnLayerView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).setFill()
        NSBezierPath(rect: bounds).fill()
    }
}

/// LAD's selection outline (PromptScreenshot.swift): a dashed white outline
/// with a dark shadow, moved on every drag.
private final class RegionOverlayView: NSView {
    let outline = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        outline.fillColor = nil
        outline.strokeColor = NSColor.white.cgColor
        outline.lineWidth = 1
        outline.lineDashPattern = [5, 4]
        outline.shadowColor = NSColor.black.cgColor
        outline.shadowOpacity = 0.9
        outline.shadowRadius = 1
        outline.shadowOffset = .zero
        layer?.addSublayer(outline)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        outline.contentsScale = window?.backingScaleFactor ?? 2
    }

    func show(_ region: NSRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.path = CGPath(rect: region, transform: nil)
        CATransaction.commit()
    }
}

private let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
private let green = CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)

/// A layer with a red background and a frame.
private func redLayer(_ frame: CGRect) -> CALayer {
    let layer = CALayer()
    layer.frame = frame
    layer.backgroundColor = red
    return layer
}

/// A 2 by 2 image: red top left, green top right, blue bottom left, white
/// bottom right, its first row the top one.
private func quadrantImage() -> CGImage {
    // Premultiplied B, G, R, A.
    let bytes: [UInt8] = [0, 0, 255, 255, 0, 255, 0, 255,
                          255, 0, 0, 255, 255, 255, 255, 255]
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    return CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info,
                   provider: CGDataProvider(data: Data(bytes) as NSData)!, decode: nil, shouldInterpolate: false,
                   intent: .defaultIntent)!
}

extension NSView {
    /// The sublayer host, if the view has one.
    fileprivate var sublayerHost: HeadlessElement? {
        _layerElements?.host as? HeadlessElement
    }

    /// The colour of a pixel of the view as the headless platform draws it,
    /// at one pixel a point, from the view's top-left corner.
    @MainActor
    fileprivate func pixel(_ x: Int, _ y: Int) -> String {
        guard let bitmap = headless.renderImage(scale: 1)?.pixels else { return "no pixels" }
        let p = bitmap.pixel(x: x, y: y)
        func level(_ value: UInt8) -> String { value > 200 ? "1" : value < 55 ? "0" : "~" }
        return level(p.red) + level(p.green) + level(p.blue) + level(p.alpha)
    }
}

final class LayerDrawingTests: XCTestCase {
    /// A window, launched so that a loop turn commits layer changes.
    @MainActor
    private func makeWindow() -> (HeadlessPlatform, NSWindow) {
        let platform = installHeadlessPlatform()
        let window = makeShownWindow()
        platform.launch(delegate: NSApplication.shared._platformDelegate)
        return (platform, window)
    }

    // MARK: Order and geometry

    func testSublayersAreDrawnOverTheViewsDrawingAndUnderItsSubviews() {
        onMainActor {
            let (platform, window) = makeWindow()
            let view = DrawnLayerView(frame: rect(0, 0, 100, 50))
            view.wantsLayer = true
            let subview = NSView(frame: rect(0, 0, 10, 10))
            view.addSubview(subview)
            window.contentView?.addSubview(view)
            view.layer?.addSublayer(redLayer(CGRect(x: 10, y: 5, width: 20, height: 10)))
            platform.simulateLoopTurn()

            let host = try? XCTUnwrap(view.sublayerHost)
            XCTAssertEqual(view.headless.children.map(\.kind), [.canvas, .container, .container])
            XCTAssertTrue(view.headless.children[1] === host)
            XCTAssertTrue(view.headless.children[2] === subview.headless)
            XCTAssertEqual(host?.frame, CGRect(x: 0, y: 0, width: 100, height: 50))
            XCTAssertFalse(host?.isHitTestable ?? true, "layers take no input")

            // The view is unflipped: the sublayer at y 5 to 15 is 35 to 45
            // from the top. It covers the view's blue drawing there.
            XCTAssertEqual(view.pixel(20, 40), "1001")
            XCTAssertEqual(view.pixel(20, 10), "0011")
            XCTAssertEqual(view.pixel(40, 40), "0011")

            // Its canvas covers what it draws, a point of antialiasing
            // around it, on a 4-point grid: 9...31 by 34...46.
            let canvas = host?.children.first as? HeadlessCanvasElement
            XCTAssertEqual(canvas?.frame, CGRect(x: 8, y: 32, width: 24, height: 16))

            // A change to a sublayer draws the sublayers again, and not the
            // view's own canvas.
            let drawn = view.headlessCanvas?.drawCount
            view.layer?.sublayers?.first?.backgroundColor = green
            platform.simulateLoopTurn()
            XCTAssertEqual(canvas?.drawCount, 2)
            XCTAssertEqual(view.headlessCanvas?.drawCount, drawn)
            XCTAssertEqual(view.pixel(20, 40), "0101")
        }
    }

    func testAFlippedViewsLayerIsGeometryFlipped() {
        onMainActor {
            let (platform, window) = makeWindow()
            let view = LayerView(frame: rect(0, 0, 100, 50))
            view.flipped = true
            view.wantsLayer = true
            XCTAssertEqual(view.layer?.isGeometryFlipped, true)
            XCTAssertEqual(view.layer?.anchorPoint, .zero, "AppKit's backing layers are anchored at the origin")
            window.contentView?.addSubview(view)
            let sublayer = redLayer(CGRect(x: 10, y: 5, width: 20, height: 10))
            view.layer?.addSublayer(sublayer)
            platform.simulateLoopTurn()
            // Measured from the top, as the view's own coordinates are.
            XCTAssertEqual(view.pixel(20, 10), "1001")
            XCTAssertEqual(view.pixel(20, 40), "0000")
            XCTAssertTrue(sublayer.contentsAreFlipped())

            // An unflipped view whose layer the app flips: from the top too.
            let other = LayerView(frame: rect(0, 60, 100, 50))
            other.wantsLayer = true
            XCTAssertEqual(other.layer?.isGeometryFlipped, false)
            other.layer?.isGeometryFlipped = true
            other.layer?.addSublayer(redLayer(CGRect(x: 10, y: 5, width: 20, height: 10)))
            window.contentView?.addSubview(other)
            platform.simulateLoopTurn()
            XCTAssertEqual(other.pixel(20, 10), "1001")

            // A sublayer that flips its own geometry places its sublayers
            // from its other edge: here from its top, 40 tall, in an
            // unflipped view.
            let third = LayerView(frame: rect(200, 0, 100, 50))
            third.wantsLayer = true
            let flipping = CALayer()
            flipping.frame = CGRect(x: 0, y: 0, width: 100, height: 40)
            flipping.isGeometryFlipped = true
            flipping.addSublayer(redLayer(CGRect(x: 10, y: 0, width: 20, height: 10)))
            third.layer?.addSublayer(flipping)
            window.contentView?.addSubview(third)
            platform.simulateLoopTurn()
            // The flipping layer spans 10...50 from the view's top; its
            // sublayer is at its top, 10...20.
            XCTAssertEqual(third.pixel(20, 15), "1001")
            XCTAssertEqual(third.pixel(20, 45), "0000")
        }
    }

    func testPositionAnchorTransformAndSublayerTransform() {
        onMainActor {
            let (platform, window) = makeWindow()
            let view = LayerView(frame: rect(0, 0, 100, 100))
            view.flipped = true
            view.wantsLayer = true
            window.contentView?.addSubview(view)

            // 20 by 10 about its centre at (50, 25), turned a quarter: 10 wide
            // and 20 tall, from (45, 15).
            let turned = redLayer(.zero)
            turned.bounds = CGRect(x: 0, y: 0, width: 20, height: 10)
            turned.position = CGPoint(x: 50, y: 25)
            turned.transform = CATransform3DMakeRotation(.pi / 2, 0, 0, 1)
            view.layer?.addSublayer(turned)
            platform.simulateLoopTurn()
            XCTAssertEqual(view.pixel(50, 18), "1001")
            XCTAssertEqual(view.pixel(42, 25), "0000")

            // The anchor point picks the point placed at the position.
            turned.transform = CATransform3DIdentity
            turned.anchorPoint = .zero
            platform.simulateLoopTurn()
            XCTAssertEqual(view.pixel(65, 30), "1001")
            XCTAssertEqual(view.pixel(45, 30), "0000")

            // A bounds origin moves what is inside the layer the other way.
            turned.position = .zero
            turned.bounds = CGRect(x: 0, y: 0, width: 40, height: 40)
            turned.backgroundColor = nil
            let inner = redLayer(CGRect(x: 10, y: 10, width: 10, height: 10))
            turned.addSublayer(inner)
            turned.bounds.origin = CGPoint(x: 5, y: 5)
            platform.simulateLoopTurn()
            XCTAssertEqual(view.pixel(7, 7), "1001")
            XCTAssertEqual(view.pixel(17, 17), "0000")

            // A sublayer transform scales the sublayers about the anchor
            // point, which is (0, 0) here.
            turned.bounds.origin = .zero
            turned.sublayerTransform = CATransform3DMakeScale(2, 2, 1)
            platform.simulateLoopTurn()
            XCTAssertEqual(view.pixel(35, 35), "1001", "10...20 scaled to 20...40")
            XCTAssertEqual(view.pixel(15, 15), "0000")

            // The affine form of the transform.
            turned.sublayerTransform = CATransform3DIdentity
            turned.setAffineTransform(CGAffineTransform(translationX: 50, y: 0))
            XCTAssertEqual(turned.affineTransform(), CGAffineTransform(translationX: 50, y: 0))
            platform.simulateLoopTurn()
            XCTAssertEqual(view.pixel(65, 15), "1001")
        }
    }

    func testZPositionHiddenOpacityAndMasking() throws {
        try onMainActor {
            let (platform, window) = makeWindow()
            let view = LayerView(frame: rect(0, 0, 100, 100))
            view.flipped = true
            view.wantsLayer = true
            window.contentView?.addSubview(view)
            let front = redLayer(CGRect(x: 0, y: 0, width: 40, height: 40))
            front.zPosition = 1
            let back = CALayer()
            back.frame = CGRect(x: 20, y: 20, width: 40, height: 40)
            back.backgroundColor = green
            view.layer?.addSublayer(front)
            view.layer?.addSublayer(back)
            platform.simulateLoopTurn()
            XCTAssertEqual(view.pixel(30, 30), "1001", "the higher zPosition is in front, though added first")
            XCTAssertEqual(view.pixel(50, 50), "0101")

            // Hidden, or fully transparent, draws nothing; nor does a
            // translucent layer with nothing in it.
            front.isHidden = true
            back.opacity = 0
            let empty = CALayer()
            empty.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
            empty.opacity = 0.5
            view.layer?.addSublayer(empty)
            platform.simulateLoopTurn()
            XCTAssertEqual(view.pixel(30, 30), "0000")
            XCTAssertNil(view.sublayerHost, "nothing to show, no host")
            empty.removeFromSuperlayer()

            // Partly transparent: a container faded as one, in front of the
            // green layer's canvas.
            front.isHidden = false
            back.opacity = 1
            front.opacity = 0.5
            platform.simulateLoopTurn()
            let host = try XCTUnwrap(view.sublayerHost)
            XCTAssertEqual(host.children.map(\.kind), [.canvas, .container])
            XCTAssertEqual(host.children[1].opacity, 0.5)
            XCTAssertNil(host.children[1].clip)
            XCTAssertEqual(host.children[1].children.map(\.kind), [.canvas])

            // Masking to the bounds: a container clipped to the rounded
            // bounds, which cuts the sublayers.
            front.opacity = 1
            front.masksToBounds = true
            front.cornerRadius = 4
            front.addSublayer(redLayer(CGRect(x: 30, y: 30, width: 40, height: 40)))
            front.backgroundColor = nil
            platform.simulateLoopTurn()
            let group = try XCTUnwrap(view.sublayerHost?.children.last)
            XCTAssertEqual(group.clip, PlatformPath([.roundedRect(CGRect(x: 0, y: 0, width: 40, height: 40),
                                                                 cornerSize: CGSize(width: 4, height: 4), continuous: false)]))
            XCTAssertEqual(view.pixel(35, 35), "1001")
            XCTAssertEqual(view.pixel(45, 45), "0101", "cut at the masking layer's edge; the green layer shows")
        }
    }

    // MARK: Appearance

    func testBackgroundBorderAndCornerRadius() throws {
        try onMainActor {
            let (platform, window) = makeWindow()
            let view = LayerView(frame: rect(0, 0, 100, 100))
            view.flipped = true
            view.wantsLayer = true
            window.contentView?.addSubview(view)
            let layer = redLayer(CGRect(x: 10, y: 10, width: 40, height: 40))
            layer.cornerRadius = 10
            layer.borderWidth = 4
            layer.borderColor = green
            let child = CALayer()
            child.frame = CGRect(x: 0, y: 0, width: 40, height: 20)
            child.backgroundColor = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
            layer.addSublayer(child)
            view.layer?.addSublayer(layer)
            platform.simulateLoopTurn()
            XCTAssertEqual(view.pixel(30, 40), "1001", "the background")
            XCTAssertEqual(view.pixel(11, 48), "0000", "a rounded corner")
            XCTAssertEqual(view.pixel(30, 12), "0101", "the border is inside the bounds, over the sublayer")
            XCTAssertEqual(view.pixel(30, 20), "0011", "the sublayer")
            let canvas = try XCTUnwrap(view.sublayerHost?.children.first as? HeadlessCanvasElement)
            guard case .stroke(_, .color(let border), let style)? = canvas.commands.dropLast().last else {
                return XCTFail("the border is drawn last")
            }
            XCTAssertEqual(border, PlatformColor(red: 0, green: 1, blue: 0))
            XCTAssertEqual(style.lineWidth, 4)
        }
    }

    func testContentsGravityAndScale() throws {
        try onMainActor {
            let (platform, window) = makeWindow()
            let view = LayerView(frame: rect(0, 0, 100, 100))
            view.wantsLayer = true
            window.contentView?.addSubview(view)
            let layer = CALayer()
            layer.frame = CGRect(x: 0, y: 60, width: 40, height: 40)
            layer.contents = quadrantImage()
            view.layer?.addSublayer(layer)
            platform.simulateLoopTurn()
            // Resized to the bounds, upright in the unflipped view: the
            // layer is the view's top 40 points.
            XCTAssertEqual(view.pixel(10, 10), "1001", "red at the top left")
            XCTAssertEqual(view.pixel(30, 10), "0101", "green at the top right")
            XCTAssertEqual(view.pixel(10, 30), "0011", "blue at the bottom left")
            XCTAssertEqual(view.pixel(30, 30), "1111", "white at the bottom right")

            // Upright in a flipped view as well.
            let flipped = LayerView(frame: rect(0, 0, 100, 100))
            flipped.flipped = true
            flipped.wantsLayer = true
            window.contentView?.addSubview(flipped)
            let other = CALayer()
            other.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
            other.contents = quadrantImage()
            flipped.layer?.addSublayer(other)
            platform.simulateLoopTurn()
            XCTAssertEqual(flipped.pixel(10, 10), "1001")
            XCTAssertEqual(flipped.pixel(10, 30), "0011")

            // At its own size, two pixels a point, at the top of the bounds,
            // which is where y is greatest.
            layer.contentsScale = 2
            layer.contentsGravity = .top
            platform.simulateLoopTurn()
            let canvas = try XCTUnwrap(view.sublayerHost?.children.first as? HeadlessCanvasElement)
            guard let rect = canvas.commands.compactMap({ command -> CGRect? in
                if case .image(_, let rect, _, _) = command { return rect }
                return nil
            }).first else { return XCTFail("no image drawn") }
            XCTAssertEqual(rect, CGRect(x: 19.5, y: 39, width: 1, height: 1), "in the layer's coordinates")

            // The view's own layer shows its contents too, under its drawing.
            view.layer?.contents = quadrantImage()
            platform.simulateLoopTurn()
            XCTAssertEqual(view.pixel(90, 10), "0101", "green: the top right of the view's own contents")
            XCTAssertEqual(view.pixel(90, 90), "1111")
        }
    }

    func testContentsRectForEachGravity() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 50)
        let size = CGSize(width: 20, height: 10)
        func place(_ gravity: CALayerContentsGravity) -> CGRect {
            _NSLayerPainter.contentsRect(gravity, bounds: bounds, size: size)
        }
        XCTAssertEqual(place(.resize), bounds)
        XCTAssertEqual(place(.center), CGRect(x: 40, y: 20, width: 20, height: 10))
        XCTAssertEqual(place(.top), CGRect(x: 40, y: 40, width: 20, height: 10))
        XCTAssertEqual(place(.bottom), CGRect(x: 40, y: 0, width: 20, height: 10))
        XCTAssertEqual(place(.left), CGRect(x: 0, y: 20, width: 20, height: 10))
        XCTAssertEqual(place(.right), CGRect(x: 80, y: 20, width: 20, height: 10))
        XCTAssertEqual(place(.topLeft), CGRect(x: 0, y: 40, width: 20, height: 10))
        XCTAssertEqual(place(.bottomRight), CGRect(x: 80, y: 0, width: 20, height: 10))
        XCTAssertEqual(place(.resizeAspect), CGRect(x: 0, y: 0, width: 100, height: 50))
        XCTAssertEqual(_NSLayerPainter.contentsRect(.resizeAspect, bounds: bounds, size: CGSize(width: 10, height: 10)),
                       CGRect(x: 25, y: 0, width: 50, height: 50))
        XCTAssertEqual(_NSLayerPainter.contentsRect(.resizeAspectFill, bounds: bounds, size: CGSize(width: 10, height: 10)),
                       CGRect(x: 0, y: -25, width: 100, height: 100))
    }

    // MARK: Shape layers

    func testShapeLayerFillsAndStrokesItsPath() throws {
        try onMainActor {
            let (platform, window) = makeWindow()
            let view = LayerView(frame: rect(0, 0, 100, 100))
            view.flipped = true
            view.wantsLayer = true
            window.contentView?.addSubview(view)
            let shape = CAShapeLayer()
            shape.path = CGPath(rect: CGRect(x: 10, y: 10, width: 40, height: 40), transform: nil)
            view.layer?.addSublayer(shape)
            platform.simulateLoopTurn()
            // Filled opaque black by default, unstroked.
            XCTAssertEqual(view.pixel(30, 30), "0001")
            var canvas = try XCTUnwrap(view.sublayerHost?.children.first as? HeadlessCanvasElement)
            XCTAssertEqual(canvas.commands.filter { if case .stroke = $0 { return true } else { return false } }.count, 0)

            // No fill, a dashed stroke with the given style.
            shape.fillColor = nil
            shape.fillRule = .evenOdd
            shape.strokeColor = red
            shape.lineWidth = 3
            shape.lineCap = .round
            shape.lineJoin = .bevel
            shape.miterLimit = 4
            shape.lineDashPattern = [5]
            shape.lineDashPhase = 2
            platform.simulateLoopTurn()
            canvas = try XCTUnwrap(view.sublayerHost?.children.first as? HeadlessCanvasElement)
            let strokes = canvas.commands.compactMap { command -> StrokeStyle? in
                if case .stroke(_, .color(let color), let style) = command, color == PlatformColor(red: 1, green: 0, blue: 0) {
                    return style
                }
                return nil
            }
            XCTAssertEqual(strokes, [StrokeStyle(lineWidth: 3, cap: .round, join: .bevel, miterLimit: 4, dashes: [5, 5],
                                                 dashPhase: 2)])
            XCTAssertFalse(canvas.commands.contains { if case .fill = $0 { return true } else { return false } })
            XCTAssertEqual(view.pixel(30, 30), "0000", "unfilled inside")

            // An even-odd fill.
            shape.fillColor = green
            platform.simulateLoopTurn()
            canvas = try XCTUnwrap(view.sublayerHost?.children.first as? HeadlessCanvasElement)
            XCTAssertTrue(canvas.commands.contains { if case .fill(_, _, true) = $0 { return true } else { return false } })

            // A changed path is drawn at once, with nothing of the old one.
            shape.fillColor = nil
            shape.lineDashPattern = nil
            shape.path = CGPath(rect: CGRect(x: 60, y: 60, width: 20, height: 20), transform: nil)
            platform.simulateLoopTurn()
            XCTAssertEqual(view.pixel(70, 60), "1001")
            XCTAssertEqual(view.pixel(10, 30), "0000")

            // A path set from a mutable path keeps its points when that path
            // changes later.
            let mutable = CGMutablePath()
            mutable.addRect(CGRect(x: 0, y: 0, width: 10, height: 10))
            shape.path = mutable
            mutable.addRect(CGRect(x: 50, y: 50, width: 10, height: 10))
            XCTAssertEqual(shape.path?.boundingBox, CGRect(x: 0, y: 0, width: 10, height: 10))
        }
    }

    func testStrokeStartAndEnd() throws {
        // A 100 by 100 square, 400 long, from (0, 0) round to (0, 0).
        let square = CGPath(rect: CGRect(x: 0, y: 0, width: 100, height: 100), transform: nil)
        XCTAssertTrue(_NSPathTrimming.part(of: square, from: 0, to: 1) === square, "all of it is the path itself")
        XCTAssertNil(_NSPathTrimming.part(of: square, from: 0.5, to: 0.5))
        XCTAssertNil(_NSPathTrimming.part(of: square, from: 0.7, to: 0.2))

        // The first half: along the bottom and up the right side.
        let half = try XCTUnwrap(_NSPathTrimming.part(of: square, from: 0, to: 0.5))
        XCTAssertEqual(points(of: half), [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100)])

        // From an eighth to five eighths: from the middle of the bottom to
        // the middle of the top.
        let middle = try XCTUnwrap(_NSPathTrimming.part(of: square, from: 0.125, to: 0.625))
        XCTAssertEqual(points(of: middle), [CGPoint(x: 50, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100),
                                            CGPoint(x: 50, y: 100)])

        // A curve is cut where its length is: half a circle's quarter arc
        // ends 45 degrees round.
        let arc = CGMutablePath()
        arc.addArc(center: .zero, radius: 100, startAngle: 0, endAngle: .pi / 2, clockwise: false)
        let cut = try XCTUnwrap(_NSPathTrimming.part(of: arc, from: 0, to: 0.5))
        let end = cut.currentPoint
        XCTAssertEqual(Double(end.x), 100 * cos(Double.pi / 4), accuracy: 0.5)
        XCTAssertEqual(Double(end.y), 100 * sin(Double.pi / 4), accuracy: 0.5)

        // Two subpaths: the part spans the gap between them.
        let two = CGMutablePath()
        two.move(to: CGPoint(x: 0, y: 0))
        two.addLine(to: CGPoint(x: 10, y: 0))
        two.move(to: CGPoint(x: 0, y: 10))
        two.addLine(to: CGPoint(x: 10, y: 10))
        let across = try XCTUnwrap(_NSPathTrimming.part(of: two, from: 0.25, to: 0.75))
        XCTAssertEqual(points(of: across), [CGPoint(x: 5, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 0, y: 10), CGPoint(x: 5, y: 10)])
    }

    // MARK: Shadows

    func testShadowsAreCastByElementsOfTheirOwn() throws {
        try onMainActor {
            let (platform, window) = makeWindow()
            let view = LayerView(frame: rect(0, 0, 100, 100))
            view.wantsLayer = true
            window.contentView?.addSubview(view)
            let layer = redLayer(CGRect(x: 10, y: 10, width: 40, height: 40))
            view.layer?.addSublayer(layer)
            platform.simulateLoopTurn()
            XCTAssertEqual(view.sublayerHost?.children.count, 1, "no shadow by default: its opacity is 0")
            XCTAssertEqual(layer.shadowColor, CGColor.black)
            XCTAssertEqual(layer.shadowRadius, 3)
            XCTAssertEqual(layer.shadowOffset, CGSize(width: 0, height: -3))

            layer.shadowOpacity = 0.5
            platform.simulateLoopTurn()
            let host = try XCTUnwrap(view.sublayerHost)
            XCTAssertEqual(host.children.map(\.kind), [.canvas, .canvas])
            let caster = try XCTUnwrap(host.children[0] as? HeadlessCanvasElement)
            // Below the layer in the unflipped view: down on the platform.
            // The blur's standard deviation is the radius, which the
            // platform takes doubled.
            XCTAssertEqual(caster.shadow, PlatformShadow(color: PlatformColor(red: 0, green: 0, blue: 0, alpha: 0.5),
                                                         radius: 6, offset: CGSize(width: 0, height: 3)))
            XCTAssertEqual(caster.clip, PlatformPath(), "the caster's own drawing is clipped away")
            XCTAssertFalse(caster.commands.isEmpty, "it draws what casts the shadow")
            XCTAssertEqual(view.pixel(30, 70), "1001", "the layer still shows once, over its shadow")

            // A shadow path: an empty container clipped to it.
            layer.shadowPath = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 40, height: 40), transform: nil)
            platform.simulateLoopTurn()
            XCTAssertEqual(host.children.map(\.kind), [.container, .canvas])
            XCTAssertEqual(host.children[0].clip?.elements.first, .move(to: CGPoint(x: 50, y: 70)))
            XCTAssertNotNil(host.children[0].shadow)
            XCTAssertTrue(host.children[0].children.isEmpty)

            // Masking to the bounds clips the shadow with everything else.
            layer.shadowPath = nil
            layer.masksToBounds = true
            platform.simulateLoopTurn()
            XCTAssertEqual(host.children.map(\.kind), [.container])
            XCTAssertNotNil(host.children[0].clip)
            XCTAssertEqual(host.children[0].children.map(\.kind), [.canvas, .canvas])
            XCTAssertNotNil(host.children[0].children[0].shadow)

            // The view's own layer: its shadow is behind everything the
            // view shows, its background on the canvas above it.
            view.layer?.backgroundColor = green
            view.layer?.shadowOpacity = 1
            view.layer?.shadowRadius = 0
            platform.simulateLoopTurn()
            XCTAssertEqual(view.headless.children.map(\.kind), [.canvas, .canvas, .container])
            XCTAssertEqual(view.headless.children[0].shadow?.offset, CGSize(width: 0, height: 3))
            XCTAssertEqual(view.headless.children[0].clip, PlatformPath())
            XCTAssertEqual(view.headless.background, .clear)
            XCTAssertTrue(view.headless.children[1] === view._canvas, "the background, on the canvas above the shadow")
            XCTAssertTrue(view.headless.children[2] === view.sublayerHost)
            view.layer?.shadowOpacity = 0
            platform.simulateLoopTurn()
            XCTAssertEqual(view.headless.children.map(\.kind), [.container])
            XCTAssertEqual(view.headless.background, PlatformColor(red: 0, green: 1, blue: 0))
        }
    }

    // MARK: Changes

    func testChangesAreShownAtTheNextCommit() throws {
        try onMainActor {
            let (platform, window) = makeWindow()
            let view = LayerView(frame: rect(0, 0, 100, 100))
            view.flipped = true
            view.wantsLayer = true
            window.contentView?.addSubview(view)
            let a = redLayer(CGRect(x: 0, y: 0, width: 50, height: 50))
            view.layer?.addSublayer(a)
            XCTAssertNil(view.sublayerHost, "nothing before the commit")
            platform.simulateLoopTurn()
            let canvas = try XCTUnwrap(view.sublayerHost?.children.first as? HeadlessCanvasElement)
            XCTAssertEqual(canvas.drawCount, 1)
            platform.simulateLoopTurn()
            XCTAssertEqual(canvas.drawCount, 1, "nothing changed, nothing drawn")

            // In a transaction or not, a change is drawn at the next commit,
            // whole and without animating.
            CATransaction.begin()
            CATransaction.setAnimationDuration(2)
            a.backgroundColor = green
            CATransaction.commit()
            platform.simulateLoopTurn()
            XCTAssertEqual(canvas.drawCount, 2)
            XCTAssertEqual(view.pixel(25, 25), "0101")

            // Adding, reordering and removing layers.
            let b = CALayer()
            b.frame = CGRect(x: 25, y: 25, width: 50, height: 50)
            b.backgroundColor = red
            view.layer?.insertSublayer(b, below: a)
            platform.simulateLoopTurn()
            XCTAssertEqual(view.pixel(40, 40), "0101", "behind the green layer")
            view.layer?.insertSublayer(b, above: a)
            platform.simulateLoopTurn()
            XCTAssertEqual(view.pixel(40, 40), "1001")
            b.removeFromSuperlayer()
            platform.simulateLoopTurn()
            XCTAssertEqual(view.pixel(60, 60), "0000")
            a.removeFromSuperlayer()
            platform.simulateLoopTurn()
            XCTAssertNil(view.sublayerHost)

            // Another layer for the view drops what the old one showed.
            view.layer?.addSublayer(a)
            platform.simulateLoopTurn()
            XCTAssertNotNil(view.sublayerHost)
            view.layer = CALayer()
            XCTAssertNil(view.sublayerHost)
            XCTAssertTrue(view.headless.children.isEmpty)

            // Leaving the window takes the elements with it.
            view.layer?.addSublayer(a)
            platform.simulateLoopTurn()
            XCTAssertNotNil(view.sublayerHost)
            view.removeFromSuperview()
            XCTAssertNil(view._layerElements)
        }
    }

    func testRegionOverlayRedrawsItsOutlineOnEveryDrag() throws {
        try onMainActor {
            let (platform, window) = makeWindow()
            let overlay = NSWindow(contentRect: rect(100, 200, 400, 300), styleMask: .borderless, backing: .buffered,
                                   defer: false)
            window.addChildWindow(overlay, ordered: .above)
            let view = RegionOverlayView(frame: rect(0, 0, 400, 300))
            overlay.contentView = view
            overlay.orderFront(nil)
            platform.simulateLoopTurn()
            XCTAssertNil(view.sublayerHost, "no path, nothing drawn")

            var drawn = 0
            for (index, region) in [rect(10, 10, 50, 40), rect(10, 10, 120, 90), rect(10, 10, 200, 150)].enumerated() {
                view.show(region)
                platform.simulateLoopTurn()
                let host = try XCTUnwrap(view.sublayerHost)
                // The shadow's caster, then the outline.
                XCTAssertEqual(host.children.map(\.kind), [.canvas, .canvas])
                let caster = try XCTUnwrap(host.children[0] as? HeadlessCanvasElement)
                let outline = try XCTUnwrap(host.children[1] as? HeadlessCanvasElement)
                XCTAssertEqual(caster.shadow, PlatformShadow(color: PlatformColor(red: 0, green: 0, blue: 0, alpha: 0.9),
                                                             radius: 2, offset: .zero))
                let strokes = outline.commands.compactMap { command -> (PlatformPath, StrokeStyle)? in
                    if case .stroke(let path, _, let style) = command { return (path, style) }
                    return nil
                }
                XCTAssertEqual(strokes.count, 1, "one outline, none left from before")
                XCTAssertEqual(strokes.first?.1.dashes, [5, 4])
                XCTAssertEqual(strokes.first?.0.elements.first, .move(to: CGPoint(x: 10, y: 10)))
                // The view is unflipped and 300 tall: the first dash runs
                // from the region's bottom-left corner, 290 from the top.
                XCTAssertNotEqual(view.pixel(12, 290), "0000", "drag \(index)")
                XCTAssertEqual(view.pixel(12, 280), "0000", "drag \(index)")
                if index > 0 {
                    XCTAssertEqual(view.pixel(30, 250), "0000", "the last outline's top edge is gone")
                }
                // Covering the region and the stroke, a point around.
                XCTAssertTrue(outline.frame.contains(CGRect(x: region.minX - 1, y: 300 - region.maxY - 1,
                                                            width: region.width + 2, height: region.height + 2)))
                drawn += 1
                XCTAssertEqual(outline.drawCount, drawn, "the same canvas, drawn again")
            }
        }
    }
}

/// The end points of a path's elements.
private func points(of path: CGPath) -> [CGPoint] {
    var result: [CGPoint] = []
    path.applyWithBlock { element in
        switch element.pointee.type {
        case .moveToPoint, .addLineToPoint: result.append(element.pointee.points[0])
        case .addQuadCurveToPoint: result.append(element.pointee.points[1])
        case .addCurveToPoint: result.append(element.pointee.points[2])
        case .closeSubpath: break
        }
    }
    return result
}
