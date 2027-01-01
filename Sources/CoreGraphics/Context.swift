// CGContext: a two-dimensional drawing destination.
//
// A bitmap context draws with Direct2D, software-rendered, on a Windows
// Imaging Component bitmap of premultiplied BGRA pixels: its surface. The
// pixels themselves live in the context's memory, in the layout the context
// was made with: the caller's `data` when it gave one, or memory the context
// allocated.
//
// When the pixels are where they belong. Apple's bitmap context writes into
// its memory as each call draws, so the caller may read the memory, or write
// it, between any two calls. This one does the same: every drawing call
// copies the pixels it may touch from the memory to the surface, draws, and
// copies them back before it returns. The memory is therefore current
// whenever the caller or the shim can look at it: through `data`, in
// `makeImage()`, or straight through the caller's own pointer. Only the
// rectangle a call can reach, inside the clip, is copied each way.
//
// Coordinates. Core Graphics's device space has its origin at the bottom
// left with Y up, and row 0 of the memory is the top row. Direct2D's has its
// origin at the top left with Y down. The context keeps everything in Core
// Graphics's spaces and flips only where it hands geometry to Direct2D.
//
// The current path is kept in device space, as Apple's is: each point is
// transformed by the CTM when it is added, and stroking uses the CTM at the
// time of the stroke for the pen.
//
// Threads: a context may be used from any thread, one at a time. Its
// Windows objects belong to the thread that made them; on another thread
// they are made again.

import WinSDK
import ShimSupport

/// A drawing destination with a graphics state: a transform, a clip, colours
/// and line settings, and a current path.
public final class CGContext {
    // MARK: The bitmap

    private let memory: UnsafeMutableRawPointer
    private let ownsMemory: Bool
    private let pixelsWide: Int
    private let pixelsHigh: Int
    private let componentBits: Int
    private let pixelBits: Int
    private let rowBytes: Int
    private let space: CGColorSpace
    private let info: CGBitmapInfo
    private let layout: PixelLayout

    // MARK: State

    /// One entry of the clip: a region in device space.
    private struct Clip {
        var elements: [CGPath.Element]
        var rule: CGPathFillRule
        /// The region, when it is a rectangle with whole-pixel edges.
        var pixelRect: CGRect?
    }

    private struct GraphicsState {
        var ctm = CGAffineTransform.identity
        var clips: [Clip] = []
        /// The bounding box of the clip, in device space.
        var clipBounds: CGRect
        var fillColor = CGColor(gray: 0, alpha: 1)
        var strokeColor = CGColor(gray: 0, alpha: 1)
        var lineWidth: CGFloat = 1
        var lineCap = CGLineCap.butt
        var lineJoin = CGLineJoin.miter
        var miterLimit: CGFloat = 10
        var dashPhase: CGFloat = 0
        var dashLengths: [CGFloat] = []
        /// Kept for the caller to read back: Direct2D flattens curves to its
        /// own accuracy, which is finer than any flatness Apple accepts.
        var flatness: CGFloat = 0.5
        var alpha: CGFloat = 1
        var blendMode = CGBlendMode.normal
        var shouldAntialias = true
        /// Kept, but without colour management it changes nothing.
        var renderingIntent = CGColorRenderingIntent.defaultIntent
        var interpolationQuality = CGInterpolationQuality.default
    }

    private var state: GraphicsState
    private var savedStates: [GraphicsState] = []
    /// The current path, in device space.
    private var currentPath = CGMutablePath()
    private var allowsAntialiasing = true

    /// The Windows objects the context draws with, for one thread.
    private final class Surface {
        let thread: DWORD
        let factory: COMPointer<IWICImagingFactory>
        let bitmap: COMPointer<IWICBitmap>
        let target: COMPointer<D2D.RenderTarget>
        /// A second surface for working out coverage, made when first needed.
        var mask: (bitmap: COMPointer<IWICBitmap>, target: COMPointer<D2D.RenderTarget>)?

        init(width: Int, height: Int) throws {
            thread = GetCurrentThreadId()
            factory = try WIC.factory()
            (bitmap, target) = try Surface.make(width: width, height: height, factory: factory)
        }

        static func make(width: Int, height: Int, factory: COMPointer<IWICImagingFactory>) throws
            -> (COMPointer<IWICBitmap>, COMPointer<D2D.RenderTarget>) {
            var format = GUID_WICPixelFormat32bppPBGRA
            let bitmap = try comCreate("IWICImagingFactory::CreateBitmap") {
                factory.methods.CreateBitmap(factory.pointer, UINT(width), UINT(height), &format,
                                             WICBitmapCacheOnLoad, $0)
            }
            return (bitmap, try D2D.factory().makeRenderTarget(drawingInto: bitmap))
        }

        func maskSurface(width: Int, height: Int) throws -> (bitmap: COMPointer<IWICBitmap>,
                                                             target: COMPointer<D2D.RenderTarget>) {
            if let mask { return mask }
            let made = try Surface.make(width: width, height: height, factory: factory)
            mask = made
            return made
        }
    }

    private var surface: Surface?

    // MARK: Making a bitmap context

    /// A context that draws into a bitmap. With nil `data` the context
    /// allocates the pixels itself, cleared to transparent black.
    ///
    /// The pixel formats are Apple's for 8-bit components: RGB in 32 bits
    /// with premultiplied alpha or a skipped byte, first or last, in either
    /// byte order; gray in 8 bits with no alpha; alpha alone in 8 bits. Nil
    /// for a combination Apple does not support either. Contexts with 16-bit
    /// or floating-point components, or CMYK, trap.
    public init?(data: UnsafeMutableRawPointer?, width: Int, height: Int, bitsPerComponent: Int, bytesPerRow: Int,
                 space: CGColorSpace, bitmapInfo: UInt32) {
        let info = CGBitmapInfo(rawValue: bitmapInfo)
        guard width > 0, height > 0, let alphaInfo = CGImageAlphaInfo(rawValue: bitmapInfo & 0x1F) else { return nil }
        if bitsPerComponent != 8 || info.contains(.floatComponents) || space.model == .cmyk {
            guard [5, 8, 16, 32].contains(bitsPerComponent), space.model != .rgb || alphaInfo != .none else { return nil }
            unimplemented("CGContext bitmap contexts with 16-bit, floating-point or CMYK pixels")
        }
        let bitsPerPixel: Int
        if alphaInfo == .alphaOnly {
            bitsPerPixel = 8
        } else if space.model == .rgb, [.premultipliedFirst, .premultipliedLast, .noneSkipFirst, .noneSkipLast]
            .contains(alphaInfo) {
            bitsPerPixel = 32
        } else if space.model == .monochrome, alphaInfo == .none {
            bitsPerPixel = 8
        } else {
            return nil
        }
        guard let layout = PixelLayout(bitsPerComponent: 8, bitsPerPixel: bitsPerPixel, bitmapInfo: info,
                                       model: space.model) else { return nil }
        let minimumRow = width * bitsPerPixel / 8
        let rowBytes = bytesPerRow == 0 ? minimumRow : bytesPerRow
        guard rowBytes >= minimumRow, height <= Int.max / rowBytes else { return nil }
        if let data {
            memory = data
            ownsMemory = false
        } else {
            memory = UnsafeMutableRawPointer.allocate(byteCount: rowBytes * height, alignment: 16)
            memory.initializeMemory(as: UInt8.self, repeating: 0, count: rowBytes * height)
            ownsMemory = true
        }
        pixelsWide = width
        pixelsHigh = height
        componentBits = 8
        pixelBits = bitsPerPixel
        self.rowBytes = rowBytes
        self.space = space
        self.info = info
        self.layout = layout
        state = GraphicsState(clipBounds: CGRect(x: 0, y: 0, width: width, height: height))
    }

    deinit {
        if ownsMemory { memory.deallocate() }
    }

    private var bitmapBounds: CGRect { CGRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh) }

    // MARK: Text

    /// The transform from text space to user space, which Core Text draws a
    /// line through (WSUCoreText's `CTLineDraw`). Its translation is the
    /// text position. As on Apple's platforms it is not part of the graphics
    /// state: saving and restoring the state leaves it as it is.
    public var textMatrix = CGAffineTransform.identity

    /// Where the next text is drawn, in user space: the text matrix's translation.
    public var textPosition: CGPoint {
        get { CGPoint(x: textMatrix.tx, y: textMatrix.ty) }
        set {
            textMatrix.tx = newValue.x
            textMatrix.ty = newValue.y
        }
    }

    // MARK: Graphics state

    public func saveGState() { savedStates.append(state) }

    /// Restores the most recently saved state. With none saved, nothing
    /// changes, as on Apple's platforms (which log the mistake).
    public func restoreGState() {
        if let saved = savedStates.popLast() { state = saved }
    }

    public func scaleBy(x sx: CGFloat, y sy: CGFloat) { state.ctm = state.ctm.scaledBy(x: sx, y: sy) }
    public func translateBy(x tx: CGFloat, y ty: CGFloat) { state.ctm = state.ctm.translatedBy(x: tx, y: ty) }
    public func rotate(by angle: CGFloat) { state.ctm = state.ctm.rotated(by: angle) }
    public func concatenate(_ transform: CGAffineTransform) { state.ctm = transform.concatenating(state.ctm) }

    /// The current transformation matrix.
    public var ctm: CGAffineTransform { state.ctm }

    /// The transform from user space to device pixels. A bitmap context's
    /// device space is its pixels, so this is the CTM.
    public var userSpaceToDeviceSpaceTransform: CGAffineTransform { state.ctm }

    public func convertToDeviceSpace(_ point: CGPoint) -> CGPoint { point.applying(state.ctm) }
    public func convertToUserSpace(_ point: CGPoint) -> CGPoint { point.applying(state.ctm.inverted()) }
    public func convertToDeviceSpace(_ rect: CGRect) -> CGRect { rect.applying(state.ctm) }
    public func convertToUserSpace(_ rect: CGRect) -> CGRect { rect.applying(state.ctm.inverted()) }

    public func setLineWidth(_ width: CGFloat) { state.lineWidth = width }
    public func setLineCap(_ cap: CGLineCap) { state.lineCap = cap }
    public func setLineJoin(_ join: CGLineJoin) { state.lineJoin = join }
    public func setMiterLimit(_ limit: CGFloat) { state.miterLimit = limit }
    public func setLineDash(phase: CGFloat, lengths: [CGFloat]) {
        state.dashPhase = phase
        state.dashLengths = lengths
    }
    public func setFlatness(_ flatness: CGFloat) { state.flatness = flatness }
    public func setAlpha(_ alpha: CGFloat) { state.alpha = min(1, max(0, alpha)) }

    /// Sets how drawing combines with what is there. Drawing in any mode but
    /// `.normal` is not implemented and traps when it happens.
    public func setBlendMode(_ mode: CGBlendMode) { state.blendMode = mode }
    public func setShouldAntialias(_ shouldAntialias: Bool) { state.shouldAntialias = shouldAntialias }
    public func setAllowsAntialiasing(_ allowsAntialiasing: Bool) { self.allowsAntialiasing = allowsAntialiasing }

    /// Whether drawing now is antialiased: allowed, and asked for.
    var drawsAntialiased: Bool { state.shouldAntialias && allowsAntialiasing }
    public func setRenderingIntent(_ intent: CGColorRenderingIntent) { state.renderingIntent = intent }

    /// The quality of image resampling: `.none` takes the nearest pixel,
    /// `.low` interpolates linearly, and `.medium` and `.high` also first
    /// shrink an image that is drawn at less than half its size with a
    /// filter that averages every source pixel.
    public var interpolationQuality: CGInterpolationQuality {
        get { state.interpolationQuality }
        set { state.interpolationQuality = newValue }
    }

    public func setShadow(offset: CGSize, blur: CGFloat, color: CGColor?) { unimplemented() }
    public func setShadow(offset: CGSize, blur: CGFloat) { unimplemented() }

    // MARK: Colours

    public func setFillColor(_ color: CGColor) { state.fillColor = color }
    public func setStrokeColor(_ color: CGColor) { state.strokeColor = color }

    /// Sets the fill colour space; the fill colour becomes black in it.
    public func setFillColorSpace(_ space: CGColorSpace) { state.fillColor = Self.black(in: space) }
    /// Sets the stroke colour space; the stroke colour becomes black in it.
    public func setStrokeColorSpace(_ space: CGColorSpace) { state.strokeColor = Self.black(in: space) }

    private static func black(in space: CGColorSpace) -> CGColor {
        let values: [CGFloat] = space.model == .cmyk ? [0, 0, 0, 1, 1]
            : Array(repeating: 0, count: space.numberOfComponents) + [1]
        return values.withUnsafeBufferPointer { CGColor(colorSpace: space, components: $0.baseAddress!)! }
    }

    private static func deviceColor(_ values: [CGFloat], _ space: CGColorSpace) -> CGColor {
        values.withUnsafeBufferPointer { CGColor(colorSpace: space, components: $0.baseAddress!)! }
    }

    public func setFillColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        state.fillColor = Self.deviceColor([red, green, blue, alpha], CGColorSpaceCreateDeviceRGB())
    }
    public func setStrokeColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        state.strokeColor = Self.deviceColor([red, green, blue, alpha], CGColorSpaceCreateDeviceRGB())
    }
    public func setFillColor(gray: CGFloat, alpha: CGFloat) {
        state.fillColor = Self.deviceColor([gray, alpha], CGColorSpaceCreateDeviceGray())
    }
    public func setStrokeColor(gray: CGFloat, alpha: CGFloat) {
        state.strokeColor = Self.deviceColor([gray, alpha], CGColorSpaceCreateDeviceGray())
    }

    /// A colour as Direct2D takes it: straight components in the context's
    /// colour space, with the context's alpha applied.
    func surfaceColor(_ color: CGColor) -> D2D.ColorF {
        let alpha = Float(min(1, max(0, color.alpha * state.alpha)))
        switch layout.model {
        case .alphaOnly:
            return D2D.ColorF(r: 0, g: 0, b: 0, a: alpha)
        case .gray:
            let converted = color.colorSpace == space ? color : color.converted(to: space, intent: .defaultIntent,
                                                                                options: nil)
            let gray = Float(min(1, max(0, converted?.components?.first ?? 0)))
            return D2D.ColorF(r: gray, g: gray, b: gray, a: alpha)
        case .rgb:
            let converted = color.colorSpace == space ? color : color.converted(to: space, intent: .defaultIntent,
                                                                                options: nil)
            let values = (converted?.components ?? [0, 0, 0]).map { Float(min(1, max(0, $0))) }
            return D2D.ColorF(r: values[0], g: values[1], b: values[2], a: alpha)
        }
    }

    // MARK: The current path

    public func beginPath() { currentPath = CGMutablePath() }
    public func move(to point: CGPoint) { currentPath.move(to: point, transform: state.ctm) }
    public func addLine(to point: CGPoint) { currentPath.addLine(to: point, transform: state.ctm) }
    public func addCurve(to end: CGPoint, control1: CGPoint, control2: CGPoint) {
        currentPath.addCurve(to: end, control1: control1, control2: control2, transform: state.ctm)
    }
    public func addQuadCurve(to end: CGPoint, control: CGPoint) {
        currentPath.addQuadCurve(to: end, control: control, transform: state.ctm)
    }
    public func closePath() { currentPath.closeSubpath() }
    public func addRect(_ rect: CGRect) { currentPath.addRect(rect, transform: state.ctm) }
    public func addRects(_ rects: [CGRect]) { currentPath.addRects(rects, transform: state.ctm) }
    public func addLines(between points: [CGPoint]) { currentPath.addLines(between: points, transform: state.ctm) }
    public func addEllipse(in rect: CGRect) { currentPath.addEllipse(in: rect, transform: state.ctm) }
    public func addArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool) {
        currentPath.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle,
                           clockwise: clockwise, transform: state.ctm)
    }
    public func addArc(tangent1End: CGPoint, tangent2End: CGPoint, radius: CGFloat) {
        currentPath.addArc(tangent1End: tangent1End, tangent2End: tangent2End, radius: radius, transform: state.ctm)
    }
    public func addPath(_ path: CGPath) { currentPath.addPath(path, transform: state.ctm) }

    /// Replaces the path with the outline of its stroke, using the current
    /// line settings.
    public func replacePathWithStrokedPath() {
        let user = CGPath(elements: userElements(currentPath.elements))
        let stroked = user.copy(strokingWithWidth: state.lineWidth, lineCap: state.lineCap, lineJoin: state.lineJoin,
                                miterLimit: state.miterLimit)
        currentPath = CGMutablePath()
        currentPath.addPath(stroked, transform: state.ctm)
    }

    public var isPathEmpty: Bool { currentPath.isEmpty }
    public var currentPointOfPath: CGPoint { currentPath.currentPoint.applying(state.ctm.inverted()) }
    public var boundingBoxOfPath: CGRect { CGPath(elements: userElements(currentPath.elements)).boundingBox }

    /// A copy of the current path, in user space.
    public var path: CGPath? {
        currentPath.isEmpty ? nil : CGPath(elements: userElements(currentPath.elements))
    }

    public func pathContains(_ point: CGPoint, mode: CGPathDrawingMode) -> Bool {
        let device = CGPath(elements: currentPath.elements)
        let devicePoint = point.applying(state.ctm)
        let inFill = device.contains(devicePoint, using: mode == .eoFill || mode == .eoFillStroke ? .evenOdd : .winding)
        switch mode {
        case .fill, .eoFill: return inFill
        case .stroke, .fillStroke, .eoFillStroke:
            let stroked = CGPath(elements: userElements(currentPath.elements))
                .copy(strokingWithWidth: state.lineWidth, lineCap: state.lineCap, lineJoin: state.lineJoin,
                      miterLimit: state.miterLimit)
            let inStroke = stroked.contains(point)
            return mode == .stroke ? inStroke : inStroke || inFill
        }
    }

    /// Device-space elements brought back to user space with the current CTM.
    private func userElements(_ elements: [CGPath.Element]) -> [CGPath.Element] {
        PathBuilder.transformed(elements, by: state.ctm.inverted())
    }

    private func takePath() -> [CGPath.Element] {
        let elements = currentPath.elements
        currentPath = CGMutablePath()
        return elements
    }

    // MARK: Painting

    public func drawPath(using mode: CGPathDrawingMode) {
        let elements = takePath()
        switch mode {
        case .fill: fill(device: elements, rule: .winding)
        case .eoFill: fill(device: elements, rule: .evenOdd)
        case .stroke: stroke(user: userElements(elements))
        case .fillStroke:
            fill(device: elements, rule: .winding)
            stroke(user: userElements(elements))
        case .eoFillStroke:
            fill(device: elements, rule: .evenOdd)
            stroke(user: userElements(elements))
        }
    }

    public func fillPath(using rule: CGPathFillRule = .winding) { fill(device: takePath(), rule: rule) }
    public func strokePath() { stroke(user: userElements(takePath())) }

    public func fill(_ rect: CGRect) {
        fill(device: PathBuilder.transformed(PathBuilder.rect(rect), by: state.ctm), rule: .winding)
    }

    public func fill(_ rects: [CGRect]) {
        fill(device: PathBuilder.transformed(rects.flatMap { PathBuilder.rect($0) }, by: state.ctm), rule: .winding)
    }

    public func stroke(_ rect: CGRect) { stroke(user: PathBuilder.rect(rect)) }

    public func stroke(_ rect: CGRect, width: CGFloat) {
        let saved = state.lineWidth
        state.lineWidth = width
        stroke(user: PathBuilder.rect(rect))
        state.lineWidth = saved
    }

    /// Makes the pixels inside `rect`, and inside the clip, transparent.
    public func clear(_ rect: CGRect) {
        let user = PathBuilder.rect(rect)
        let bounds = rect.standardized.applying(state.ctm)
        if clearWholePixels(bounds) { return }
        clearCoverage(bounds: bounds) { target in
            target.setTransform(self.surfaceTransform(self.state.ctm))
            let geometry = try self.geometry(user, rule: .winding)
            target.fill(geometry, brush: try target.makeBrush(D2D.ColorF(r: 1, g: 1, b: 1, a: 1)))
        }
    }

    public func fillEllipse(in rect: CGRect) {
        fill(device: PathBuilder.transformed(PathBuilder.ellipse(in: rect), by: state.ctm), rule: .winding)
    }

    public func strokeEllipse(in rect: CGRect) { stroke(user: PathBuilder.ellipse(in: rect)) }

    /// Strokes a line between each pair of points: the first and second,
    /// the third and fourth, and so on.
    public func strokeLineSegments(between points: [CGPoint]) {
        var elements: [CGPath.Element] = []
        var index = 0
        while index + 1 < points.count {
            elements += [.move(points[index]), .line(points[index + 1])]
            index += 2
        }
        stroke(user: elements)
    }

    /// Draws an image scaled to fill a rectangle, its first row at the top
    /// of the rectangle (the high-Y side in user space). In a gray context
    /// the image is converted to the context's gray; between RGB colour
    /// spaces its pixels are taken as they are. Tiling is not implemented
    /// and traps.
    public func draw(_ image: CGImage, in rect: CGRect, byTiling: Bool = false) {
        if byTiling { unimplemented("CGContext.draw(_:in:byTiling:) with tiling") }
        let rect = rect.standardized
        guard rect.width > 0, rect.height > 0, rect.width.isFinite, rect.height.isFinite else { return }
        let quality = state.interpolationQuality
        let nearest = quality == .none || (quality == .default && !image.shouldInterpolate)
        render(bounds: rect.applying(state.ctm)) { target in
            var width = image.width, height = image.height
            var pixels = image.pixels(in: .pbgra)
            // In a gray context an image is its luminance, as the context's colour space encodes it.
            if self.layout.model == .gray { ColorMath.convertToGray(&pixels, from: image.colorSpace, to: self.space) }
            // Drawn at less than half its size, a linear filter would skip
            // pixels: shrink the image first with one that averages them.
            let deviceSize = CGSize(width: rect.width, height: rect.height).applying(self.state.ctm)
            let deviceWidth = Int(abs(deviceSize.width).rounded()), deviceHeight = Int(abs(deviceSize.height).rounded())
            if !nearest, quality == .medium || quality == .high, self.state.ctm.b == 0, self.state.ctm.c == 0,
               deviceWidth > 0, deviceHeight > 0, deviceWidth * 2 < width || deviceHeight * 2 < height {
                pixels = try self.shrink(pixels, width: width, height: height, to: deviceWidth, deviceHeight)
                (width, height) = (deviceWidth, deviceHeight)
            }
            let bitmap = try pixels.withUnsafeBytes {
                try target.makeBitmap(width: width, height: height, pixels: $0.baseAddress!, stride: width * 4)
            }
            // Row 0 at the top of the rectangle: flip the rectangle about its middle.
            let upright = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: rect.minY + rect.maxY)
            target.setTransform(self.surfaceTransform(upright.concatenating(self.state.ctm)))
            target.draw(bitmap, in: D2D.RectF(left: Float(rect.minX), top: Float(rect.minY), right: Float(rect.maxX),
                                              bottom: Float(rect.maxY)),
                        opacity: Float(self.state.alpha),
                        interpolation: nearest ? D2D.interpolationNearest : D2D.interpolationLinear)
        }
    }

    /// Premultiplied BGRA pixels scaled down with WIC's Fant filter.
    private func shrink(_ pixels: [UInt8], width: Int, height: Int, to newWidth: Int, _ newHeight: Int) throws -> [UInt8] {
        let factory = try WIC.factory()
        let bitmap = try pixels.withUnsafeBytes {
            try factory.bitmap(width: width, height: height, format: GUID_WICPixelFormat32bppPBGRA, stride: width * 4,
                               bytes: $0)
        }
        let scaler = try factory.scaler(bitmapSource(bitmap), width: newWidth, height: newHeight)
        return try copyPixels(bitmapSource(scaler), width: newWidth, height: newHeight, bytesPerPixel: 4).bytes
    }

    private func fill(device elements: [CGPath.Element], rule: CGPathFillRule) {
        guard !elements.isEmpty else { return }
        let bounds = CGPath(elements: elements).boundingBox
        let color = surfaceColor(state.fillColor)
        render(bounds: bounds) { target in
            target.setTransform(self.surfaceTransform(.identity))
            let geometry = try self.geometry(elements, rule: rule)
            target.fill(geometry, brush: try target.makeBrush(color))
        }
    }

    /// Strokes user-space elements with the current line settings and the CTM.
    private func stroke(user elements: [CGPath.Element]) {
        guard !elements.isEmpty else { return }
        let ctm = state.ctm
        let determinant = ctm.a * ctm.d - ctm.b * ctm.c
        guard determinant != 0, determinant.isFinite else { return }
        // A width of 0 is the thinnest line the device can show: one pixel.
        let width = state.lineWidth > 0 ? state.lineWidth : 1 / abs(determinant).squareRoot()
        let reach = width / 2 * (state.lineJoin == .miter ? max(state.miterLimit, 1.5) : 1.5)
        let bounds = CGPath(elements: elements).boundingBox.insetBy(dx: -reach, dy: -reach).applying(ctm)
        let color = surfaceColor(state.strokeColor)
        let properties = strokeProperties(width: width)
        render(bounds: bounds) { target in
            target.setTransform(self.surfaceTransform(ctm))
            let geometry = try self.geometry(elements, rule: .winding)
            let style = try D2D.factory().makeStrokeStyle(properties.properties, dashes: properties.dashes)
            target.draw(geometry, brush: try target.makeBrush(color), width: Float(width), style: style)
        }
    }

    /// The stroke style for the current line settings. Direct2D measures
    /// dashes in line widths; Core Graphics in user-space units.
    private func strokeProperties(width: CGFloat) -> (properties: D2D.StrokeStyleProperties, dashes: [Float]) {
        let cap: UInt32
        switch state.lineCap {
        case .butt: cap = D2D.capFlat
        case .round: cap = D2D.capRound
        case .square: cap = D2D.capSquare
        }
        let join: UInt32
        switch state.lineJoin {
        // Core Graphics bevels a mitre that exceeds the limit.
        case .miter: join = D2D.joinMiterOrBevel
        case .round: join = D2D.joinRound
        case .bevel: join = D2D.joinBevel
        }
        var lengths = state.dashLengths.filter { $0 >= 0 }
        var dashStyle = D2D.dashStyleSolid
        if !lengths.isEmpty, lengths.reduce(0, +) > 0 {
            dashStyle = D2D.dashStyleCustom
            if lengths.count % 2 == 1 { lengths += lengths }
        } else {
            lengths = []
        }
        let properties = D2D.StrokeStyleProperties(
            startCap: cap, endCap: cap, dashCap: cap, lineJoin: join, miterLimit: Float(max(1, state.miterLimit)),
            dashStyle: dashStyle, dashOffset: Float(state.dashPhase / width))
        return (properties, lengths.map { Float($0 / width) })
    }

    // MARK: Clipping

    public func clip(using rule: CGPathFillRule = .winding) { addClip(takePath(), rule: rule) }
    public func clip(to rect: CGRect) {
        addClip(PathBuilder.transformed(PathBuilder.rect(rect), by: state.ctm), rule: .winding)
    }
    public func clip(to rects: [CGRect]) {
        addClip(PathBuilder.transformed(rects.flatMap { PathBuilder.rect($0) }, by: state.ctm), rule: .winding)
    }
    public func clip(to rect: CGRect, mask: CGImage) { unimplemented() }

    /// Removes every clip, back to the whole bitmap.
    public func resetClip() {
        state.clips = []
        state.clipBounds = bitmapBounds
    }

    /// The bounding box of the clip, in user space.
    public var boundingBoxOfClipPath: CGRect { state.clipBounds.applying(state.ctm.inverted()) }

    private func addClip(_ elements: [CGPath.Element], rule: CGPathFillRule) {
        let path = CGPath(elements: elements)
        guard !elements.isEmpty else {
            // An empty clip shows nothing.
            state.clipBounds = .zero
            return
        }
        var rect = CGRect.null
        let isPixelRect = path.isRect(&rect) && [rect.minX, rect.minY, rect.maxX, rect.maxY]
            .allSatisfy { $0 == $0.rounded() }
        state.clips.append(Clip(elements: elements, rule: rule, pixelRect: isPixelRect ? rect : nil))
        let bounds = state.clipBounds.intersection(path.boundingBox)
        state.clipBounds = bounds.isNull ? .zero : bounds
    }

    // MARK: Transparency layers and output

    /// Apple's `auxiliaryInfo` is a CFDictionary.
    public func beginTransparencyLayer(auxiliaryInfo: NSDictionary?) { unimplemented() }
    public func endTransparencyLayer() { unimplemented() }

    /// Every drawing call has already written its pixels to the context's
    /// memory (see the top of this file), so there is nothing left to flush.
    public func flush() {}

    /// As `flush()`: nothing is pending.
    public func synchronize() {}

    // MARK: Bitmap contexts

    /// An image of the bitmap's current contents, in the context's pixel
    /// format. The image has its own copy of the pixels.
    public func makeImage() -> CGImage? {
        let bytes = Data(bytes: memory, count: rowBytes * pixelsHigh)
        return CGImage(checkedWidth: pixelsWide, height: pixelsHigh, bitsPerComponent: componentBits,
                       bitsPerPixel: pixelBits, bytesPerRow: rowBytes,
                       space: layout.model == .alphaOnly ? nil : space, bitmapInfo: info,
                       provider: CGDataProvider(bytes: bytes), decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)
    }

    /// The context's memory. Its pixels are current: every drawing call
    /// writes them back before it returns.
    public var data: UnsafeMutableRawPointer? { memory }
    public var width: Int { pixelsWide }
    public var height: Int { pixelsHigh }
    public var bitsPerComponent: Int { componentBits }
    public var bitsPerPixel: Int { pixelBits }
    public var bytesPerRow: Int { rowBytes }
    public var colorSpace: CGColorSpace? { space }
    public var alphaInfo: CGImageAlphaInfo {
        CGImageAlphaInfo(rawValue: info.rawValue & CGBitmapInfo.alphaInfoMask.rawValue) ?? .none
    }
    public var bitmapInfo: CGBitmapInfo { info }

    // MARK: Drawing with Direct2D

    /// The Direct2D transform for geometry in a space that `transform` maps
    /// to Core Graphics's device space.
    func surfaceTransform(_ transform: CGAffineTransform) -> D2D.Matrix {
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(pixelsHigh))
        let t = transform.concatenating(flip)
        return D2D.Matrix(m11: Float(t.a), m12: Float(t.b), m21: Float(t.c), m22: Float(t.d), dx: Float(t.tx),
                          dy: Float(t.ty))
    }

    /// A Direct2D path geometry of path elements, as they are.
    private func geometry(_ elements: [CGPath.Element], rule: CGPathFillRule) throws -> COMPointer<D2D.PathGeometry> {
        let geometry = try D2D.factory().makePathGeometry()
        let sink = try geometry.open()
        sink.setFillMode(rule == .evenOdd ? D2D.fillModeAlternate : D2D.fillModeWinding)
        func point(_ p: CGPoint) -> D2D1_POINT_2F { D2D1_POINT_2F(x: Float(p.x), y: Float(p.y)) }
        var open = false
        var current = CGPoint.zero, start = CGPoint.zero
        func begin(at p: CGPoint) {
            sink.beginFigure(at: point(p))
            open = true
            start = p
        }
        for element in elements {
            switch element {
            case .move(let p):
                if open { sink.endFigure(closed: false) }
                begin(at: p)
            case .line(let p):
                if !open { begin(at: current) }
                sink.addLine(to: point(p))
            case .quad(let control, let to):
                if !open { begin(at: current) }
                sink.addQuadraticBezier(D2D.QuadraticBezierSegment(point1: point(control), point2: point(to)))
            case .curve(let control1, let control2, let to):
                if !open { begin(at: current) }
                sink.addBezier(D2D.BezierSegment(point1: point(control1), point2: point(control2), point3: point(to)))
            case .close:
                if open { sink.endFigure(closed: true) }
                open = false
                current = start
                continue
            }
            current = PathBuilder.cursor(of: [element])?.current ?? current
        }
        if open { sink.endFigure(closed: false) }
        try sink.close()
        return geometry
    }

    /// The surface for this thread.
    private func currentSurface() throws -> Surface {
        if let surface, surface.thread == GetCurrentThreadId() { return surface }
        surface = nil
        let made = try Surface(width: pixelsWide, height: pixelsHigh)
        surface = made
        return made
    }

    /// The pixels, top-left origin, that drawing inside `bounds` (device
    /// space) can change: a little more than the bounds, for antialiasing,
    /// inside the clip and the bitmap. Nil when that is nothing.
    private func pixelRegion(_ bounds: CGRect) -> (x: Int, y: Int, width: Int, height: Int)? {
        guard bounds.minX.isFinite || bounds.isInfinite else { return nil }
        let reach = bounds.insetBy(dx: -2, dy: -2).intersection(state.clipBounds).intersection(bitmapBounds)
        guard !reach.isNull, reach.width > 0, reach.height > 0, reach.minX.isFinite, reach.maxY.isFinite else { return nil }
        let x0 = Int(reach.minX.rounded(.down)), x1 = Int(reach.maxX.rounded(.up))
        let y0 = Int(reach.minY.rounded(.down)), y1 = Int(reach.maxY.rounded(.up))
        return (x0, pixelsHigh - y1, x1 - x0, y1 - y0)
    }

    private enum LockAccess { case read, write }

    /// Calls `body` with the address and stride of a rectangle of a WIC bitmap.
    private func withLock(_ bitmap: COMPointer<IWICBitmap>, _ region: (x: Int, y: Int, width: Int, height: Int),
                          _ access: LockAccess, _ body: (UnsafeMutableRawPointer, Int) -> Void) throws {
        var rect = WICRect(X: INT(region.x), Y: INT(region.y), Width: INT(region.width), Height: INT(region.height))
        let flags = DWORD(access == .read ? WICBitmapLockRead.rawValue : WICBitmapLockWrite.rawValue)
        let lock = try comCreate("IWICBitmap::Lock") {
            bitmap.pointer.pointee.lpVtbl.pointee.Lock(bitmap.pointer, &rect, flags, $0)
        }
        let methods = lock.pointer.pointee.lpVtbl.pointee
        var stride: UINT = 0, size: UINT = 0
        var base: WICInProcPointer?
        try comCheck(methods.GetStride(lock.pointer, &stride), "IWICBitmapLock::GetStride")
        try comCheck(methods.GetDataPointer(lock.pointer, &size, &base), "IWICBitmapLock::GetDataPointer")
        guard let base else { throw COMError(result: HResult.pointer, call: "IWICBitmapLock::GetDataPointer") }
        body(UnsafeMutableRawPointer(base), Int(stride))
    }

    /// The address of the pixel at (x, y), top-left origin, in the memory.
    private func memoryAddress(x: Int, y: Int) -> UnsafeMutableRawPointer {
        memory + y * rowBytes + x * layout.bytesPerPixel
    }

    /// Pushes the clip onto a render target; returns how to pop it.
    private func pushClips(_ target: COMPointer<D2D.RenderTarget>, region: (x: Int, y: Int, width: Int, height: Int))
        throws -> [() -> Void] {
        var pops: [() -> Void] = []
        target.setTransform(D2D.identity)
        target.pushClip(D2D.RectF(left: Float(region.x), top: Float(region.y), right: Float(region.x + region.width),
                                  bottom: Float(region.y + region.height)), antialias: D2D.antialiasAliased)
        pops.append { target.popClip() }
        let antialias = state.shouldAntialias && allowsAntialiasing
        for clip in state.clips {
            if let rect = clip.pixelRect {
                let top = CGFloat(pixelsHigh) - rect.maxY, bottom = CGFloat(pixelsHigh) - rect.minY
                target.pushClip(D2D.RectF(left: Float(rect.minX), top: Float(top), right: Float(rect.maxX),
                                          bottom: Float(bottom)), antialias: D2D.antialiasAliased)
                pops.append { target.popClip() }
            } else {
                // The clip's elements are in device space. The world
                // transform is the identity here, so the mask transform
                // alone flips them to Direct2D's.
                let mask = try geometry(clip.elements, rule: clip.rule)
                let layer = try target.makeLayer()
                target.pushLayer(D2D.LayerParameters(
                    contentBounds: D2D.infiniteRect, geometricMask: mask.raw,
                    maskAntialiasMode: antialias ? D2D.antialiasPerPrimitive : D2D.antialiasAliased,
                    maskTransform: surfaceTransform(.identity), opacity: 1, opacityBrush: nil, layerOptions: 0), layer)
                pops.append { withExtendedLifetime((mask, layer)) { target.popLayer() } }
            }
        }
        target.setAntialiasMode(antialias ? D2D.antialiasPerPrimitive : D2D.antialiasAliased)
        return pops
    }

    /// Draws with Direct2D what `draw` draws, where drawing inside `bounds`
    /// (device space) can change pixels: copies those pixels to the surface,
    /// draws inside the clip, and copies them back to the memory.
    func render(bounds: CGRect, _ draw: (COMPointer<D2D.RenderTarget>) throws -> Void) {
        guard state.alpha > 0, let region = pixelRegion(bounds) else { return }
        guard state.blendMode == .normal else {
            unimplemented("CGContext drawing with a blend mode other than .normal")
        }
        do {
            try attempt {
                let surface = try currentSurface()
                try withLock(surface.bitmap, region, .write) { base, stride in
                    PixelLayout.convert(width: region.width, height: region.height,
                                        from: memoryAddress(x: region.x, y: region.y), sourceStride: rowBytes,
                                        sourceLayout: layout, to: base, targetStride: stride, targetLayout: .pbgra)
                }
                let target = surface.target
                target.beginDraw()
                let pops = try pushClips(target, region: region)
                var failure: Error?
                do { try draw(target) } catch { failure = error }
                for pop in pops.reversed() { pop() }
                try target.endDraw()
                if let failure { throw failure }
                try withLock(surface.bitmap, region, .read) { base, stride in
                    PixelLayout.convert(width: region.width, height: region.height, from: base, sourceStride: stride,
                                        sourceLayout: .pbgra, to: memoryAddress(x: region.x, y: region.y),
                                        targetStride: rowBytes, targetLayout: layout)
                }
            }
        } catch {
            fatalError("WinSwiftUI: CGContext could not draw with Direct2D: \(error)")
        }
    }

    /// Works out with Direct2D how much of each pixel `draw` covers, inside
    /// the clip, and takes that much of each pixel away: Core Graphics's
    /// clear.
    private func clearCoverage(bounds: CGRect, _ draw: (COMPointer<D2D.RenderTarget>) throws -> Void) {
        guard let region = pixelRegion(bounds) else { return }
        do {
            try attempt {
                let surface = try currentSurface()
                let mask = try surface.maskSurface(width: pixelsWide, height: pixelsHigh)
                let target = mask.target
                target.beginDraw()
                target.setTransform(D2D.identity)
                target.pushClip(D2D.RectF(left: Float(region.x), top: Float(region.y),
                                          right: Float(region.x + region.width),
                                          bottom: Float(region.y + region.height)), antialias: D2D.antialiasAliased)
                target.clear(D2D.ColorF(r: 0, g: 0, b: 0, a: 0))
                target.popClip()
                let pops = try pushClips(target, region: region)
                var failure: Error?
                do { try draw(target) } catch { failure = error }
                for pop in pops.reversed() { pop() }
                try target.endDraw()
                if let failure { throw failure }
                try withLock(mask.bitmap, region, .read) { base, stride in
                    removeCoverage(base, stride: stride, region: region)
                }
            }
        } catch {
            fatalError("WinSwiftUI: CGContext could not draw with Direct2D: \(error)")
        }
    }

    /// Zeroes the memory of a cleared rectangle whose edges, inside the clip
    /// and the bitmap, are pixels' edges, which is how a bitmap is cleared
    /// before something is drawn into it. False, and nothing done, for any
    /// other: part of a pixel, a turned rectangle, or a clip that is a shape.
    private func clearWholePixels(_ bounds: CGRect) -> Bool {
        let t = state.ctm
        guard (t.b == 0 && t.c == 0) || (t.a == 0 && t.d == 0), layout.skipOffset == nil,
              state.clips.allSatisfy({ $0.pixelRect != nil }) else { return false }
        let part = bounds.intersection(state.clipBounds).intersection(bitmapBounds)
        guard !part.isNull, part.width > 0, part.height > 0 else { return true }
        guard [part.minX, part.minY, part.maxX, part.maxY].allSatisfy({ $0 == $0.rounded() }) else { return false }
        for row in (pixelsHigh - Int(part.maxY))..<(pixelsHigh - Int(part.minY)) {
            memset(memoryAddress(x: Int(part.minX), y: row), 0, Int(part.width) * layout.bytesPerPixel)
        }
        return true
    }

    /// Scales each pixel of the memory in `region` by one minus the coverage
    /// in the alpha bytes of `mask`.
    private func removeCoverage(_ mask: UnsafeMutableRawPointer, stride: Int,
                                region: (x: Int, y: Int, width: Int, height: Int)) {
        let bytesPerPixel = layout.bytesPerPixel
        // The bytes a clear scales: colour and alpha, but not a skip byte.
        let scaled = (0..<bytesPerPixel).filter { $0 != layout.skipOffset }
        for row in 0..<region.height {
            let coverage = (mask + row * stride).assumingMemoryBound(to: UInt8.self)
            let pixels = memoryAddress(x: region.x, y: region.y + row).assumingMemoryBound(to: UInt8.self)
            for column in 0..<region.width {
                let keep = 255 - Int(coverage[column * 4 + 3])
                guard keep < 255 else { continue }
                for byte in scaled {
                    let index = column * bytesPerPixel + byte
                    pixels[index] = UInt8(PixelLayout.multiply(Int(pixels[index]), keep))
                }
            }
        }
    }

    /// Runs `body`, and once more with new Windows objects if Direct2D says
    /// its render target must be made again.
    private func attempt(_ body: () throws -> Void) throws {
        do {
            try body()
        } catch let error as COMError where error.result == HResult.recreateTarget {
            surface = nil
            try body()
        }
    }
}
