import ShimSupport
import WSUPlatform

/// One representation of an image, such as a bitmap at a given resolution.
/// `NSBitmapImageRep` (Images/NSBitmapImageRep.swift) is the one implemented.
open class NSImageRep: NSObject {
    public struct HintKey: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let ctm = HintKey(rawValue: "NSImageHintCTM")
        public static let interpolation = HintKey(rawValue: "NSImageHintInterpolation")
        public static let userInterfaceLayoutDirection = HintKey(rawValue: "NSImageHintUserInterfaceLayoutDirection")
    }

    public override init() { super.init() }

    /// The size in points.
    open var size: NSSize = .zero
    open var pixelsWide: Int = 0
    open var pixelsHigh: Int = 0
    open var hasAlpha: Bool = false
    open var isOpaque: Bool = false
    open var bitsPerSample: Int = 0

    open func draw() -> Bool { unimplemented() }
    open func draw(in rect: NSRect) -> Bool { unimplemented() }

    open func cgImage(forProposedRect proposedDestRect: UnsafeMutablePointer<NSRect>?, context: NSGraphicsContext?, hints: [HintKey: Any]?) -> CGImage? {
        unimplemented()
    }
}

/// The name of a colour space, in the older API that names them.
public struct NSColorSpaceName: RawRepresentable, Hashable, Sendable {
    public var rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let calibratedWhite = NSColorSpaceName("NSCalibratedWhiteColorSpace")
    public static let calibratedRGB = NSColorSpaceName("NSCalibratedRGBColorSpace")
    public static let deviceWhite = NSColorSpaceName("NSDeviceWhiteColorSpace")
    public static let deviceRGB = NSColorSpaceName("NSDeviceRGBColorSpace")
    public static let deviceCMYK = NSColorSpaceName("NSDeviceCMYKColorSpace")
    public static let named = NSColorSpaceName("NSNamedColorSpace")
    public static let pattern = NSColorSpaceName("NSPatternColorSpace")
    public static let custom = NSColorSpaceName("NSCustomColorSpace")
}

/// An image: one or more representations of the same picture, with a size in
/// points.
///
/// What the picture is: bitmap representations (an image made from a
/// `CGImage`, decoded from data through ImageIO, or drawn into with
/// `lockFocus`), a drawing handler, or an image the platform made (a file's
/// icon, a symbol, data ImageIO does not read). None of these needs the
/// platform until the image is shown in a window; encoding, `cgImage` and
/// drawing into a bitmap work without one.
open class NSImage: NSObject, NSCopying, @unchecked Sendable {
    public typealias Name = String

    public enum ResizingMode: Int, Sendable {
        case stretch = 0
        case tile = 1
    }

    private var _size: NSSize
    private var _representations: [NSImageRep] = []
    /// An image the platform made: the picture, when the image has no
    /// representations.
    private var _platformSource: (any PlatformImage)?
    /// The platform's copy of the representations, made the first time the
    /// image is shown and dropped when they change. A write into a bitmap
    /// representation's memory after that does not reach it, as AppKit's
    /// cached images do not show such a write either.
    private var _platformCache: (any PlatformImage)?
    /// Draws the image, for one made with a drawing handler.
    var _drawingHandler: (flipped: Bool, draw: (NSRect) -> Bool)?
    /// The bitmap and context `lockFocus` made, until `unlockFocus`.
    private var _focus: (bitmap: NSBitmapImageRep, context: NSGraphicsContext)?

    // MARK: Creating images

    /// An empty image of a given size, to be drawn into or given representations.
    public init(size: NSSize) {
        _size = size
        super.init()
    }

    public override convenience init() { self.init(size: .zero) }

    /// An image that shows `cgImage` at `size` points. A zero size means the
    /// image's pixel size. Its representation is a bitmap of the image,
    /// whose `cgImage` is `cgImage` itself until the bitmap is written to.
    public init(cgImage: CGImage, size: NSSize) {
        _size = size
        super.init()
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        if size != .zero { bitmap.size = size }
        _representations = [bitmap]
    }

    /// An image the platform made: a decoded file, a file's icon. Also for
    /// the SwiftUI runtime.
    public init(_platformImage image: any PlatformImage) {
        _size = _onMain { image.size }
        _platformSource = image
        super.init()
    }

    /// Decodes image data, or returns nil if it is not a readable image.
    ///
    /// ImageIO decodes it into bitmap representations: every image of a
    /// TIFF or icon file, the first of any other. Data ImageIO does not read
    /// goes to the platform, which may still show it, on the main thread
    /// alone: another thread would wait for that one, for the same codecs.
    public convenience init?(data: Data) {
        let bitmaps = NSBitmapImageRep.imageReps(with: data)
        if let first = bitmaps.first {
            self.init(size: first.size)
            _representations = bitmaps
            return
        }
        guard !data.isEmpty, Thread.isMainThread,
              let image = _onMain({ Platform.current.makeImage(encoded: data) }) else { return nil }
        self.init(_platformImage: image)
    }

    /// Reads and decodes an image file. Only file URLs are read.
    public convenience init?(contentsOf url: URL) {
        guard url.isFileURL, let data = try? Data(contentsOf: url) else { return nil }
        self.init(data: data)
    }

    public convenience init?(contentsOfFile fileName: String) {
        self.init(contentsOf: URL(fileURLWithPath: fileName))
    }

    /// As `init(contentsOf:)`. AppKit reads the file when the image is first
    /// used; this reads it now.
    public convenience init?(byReferencing url: URL) {
        self.init(contentsOf: url)
    }

    /// The image with a given name in the main bundle or the system's set.
    public convenience init?(named name: Name) { unimplemented() }

    /// A system symbol image.
    public convenience init?(systemSymbolName name: String, accessibilityDescription description: String?) { unimplemented() }

    /// An image drawn on demand by a closure.
    public convenience init(size: NSSize, flipped drawingHandlerShouldBeCalledWithFlippedContext: Bool, drawingHandler: @escaping (NSRect) -> Bool) {
        self.init(size: size)
        _drawingHandler = (drawingHandlerShouldBeCalledWithFlippedContext, drawingHandler)
    }

    // MARK: Properties

    /// The size in points: the size set, or else the first representation's.
    open var size: NSSize {
        get {
            if _size == .zero, let first = _representations.first { return first.size }
            return _size
        }
        set { _size = newValue }
    }

    open var isValid: Bool {
        !_representations.isEmpty || _platformSource != nil || _drawingHandler != nil
    }
    open var isTemplate: Bool = false
    open var accessibilityDescription: String?
    open var resizingMode: ResizingMode = .stretch
    open var capInsets: NSEdgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    open var cacheMode: Int = 0
    open var backgroundColor: NSColor = .clear

    private var _name: Name?

    open func name() -> Name? { _name }

    @discardableResult
    open func setName(_ string: Name?) -> Bool {
        _name = string
        return true
    }

    open var representations: [NSImageRep] { _representations }

    open func addRepresentation(_ imageRep: NSImageRep) {
        _representations.append(imageRep)
        _platformCache = nil
    }

    open func addRepresentations(_ imageReps: [NSImageRep]) {
        _representations.append(contentsOf: imageReps)
        _platformCache = nil
    }

    open func removeRepresentation(_ imageRep: NSImageRep) {
        _representations.removeAll { $0 === imageRep }
        _platformCache = nil
    }

    // MARK: Pixels

    /// The bitmap representation that best fills `pixels`: the smallest at
    /// least that large, or else the largest. Nil when there is none.
    private func _bestBitmap(for pixels: NSSize?) -> NSBitmapImageRep? {
        let bitmaps = _representations.compactMap { $0 as? NSBitmapImageRep }
        guard bitmaps.count > 1 else { return bitmaps.first }
        let area: (NSBitmapImageRep) -> Int = { $0.pixelsWide * $0.pixelsHigh }
        if let pixels {
            let enough = bitmaps.filter { CGFloat($0.pixelsWide) >= pixels.width && CGFloat($0.pixelsHigh) >= pixels.height }
            if let best = enough.min(by: { area($0) < area($1) }) { return best }
        }
        return bitmaps.max { area($0) < area($1) }
    }

    /// Pixels a point of the image's best bitmap, or 1 when it has none.
    private var _resolution: CGFloat {
        guard let bitmap = _bestBitmap(for: nil), bitmap.size.width > 0 else { return 1 }
        return CGFloat(bitmap.pixelsWide) / bitmap.size.width
    }

    /// A `CGImage` of the picture, suited to the proposed rectangle (the
    /// whole image when nil) in the reference context's pixels: the pixels
    /// of the bitmap representation that best fills it, or the drawing
    /// handler drawn at that size. An image made from a `CGImage` returns
    /// that one while its bitmap is unchanged. Nil for an empty image.
    open func cgImage(forProposedRect proposedDestRect: UnsafeMutablePointer<NSRect>?, context referenceContext: NSGraphicsContext?, hints: [NSImageRep.HintKey: Any]?) -> CGImage? {
        let rect = proposedDestRect?.pointee ?? NSRect(origin: .zero, size: size)
        let scale = referenceContext?._cgContext.map { context -> CGFloat in
            let m = context.ctm
            return abs(m.a * m.d - m.b * m.c).squareRoot()
        } ?? 1
        let pixels = NSSize(width: abs(rect.width) * scale, height: abs(rect.height) * scale)
        if let bitmap = _bestBitmap(for: pixels) { return bitmap.cgImage }
        if let other = _representations.first {
            return other.cgImage(forProposedRect: proposedDestRect, context: referenceContext, hints: hints)
        }
        if _drawingHandler != nil {
            guard size.width > 0, size.height > 0 else { return nil }
            return _rendered(pixelsWide: max(1, Int(pixels.width.rounded(.up))),
                             pixelsHigh: max(1, Int(pixels.height.rounded(.up)))).cgImage
        }
        if let platform = _platformSource {
            guard let image = NSImage._cgImage(of: platform) else {
                unimplemented("the pixels of an image the platform made without any (a symbol or icon of the headless platform)")
            }
            return image
        }
        return nil
    }

    /// The picture drawn into a new bitmap of the given pixel size.
    func _rendered(pixelsWide: Int, pixelsHigh: Int) -> NSBitmapImageRep {
        let bitmap = NSBitmapImageRep(_premultipliedWidth: pixelsWide, height: pixelsHigh)
        bitmap.size = size
        guard let context = bitmap._makeCGContext() else { preconditionFailure("NSImage: a premultiplied bitmap had no context") }
        context.scaleBy(x: CGFloat(pixelsWide) / size.width, y: CGFloat(pixelsHigh) / size.height)
        NSGraphicsContext._withCurrent(NSGraphicsContext(_bitmap: bitmap, context: context, flipped: false)) {
            draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1,
                 respectFlipped: true, hints: nil)
        }
        bitmap._concealMemory()
        return bitmap
    }

    /// The pixels of an image the platform made, when it has them or can
    /// give them as a PNG.
    static func _cgImage(of platform: any PlatformImage) -> CGImage? {
        let (bitmap, png) = _onMain { () -> (PlatformBitmap?, Data?) in
            let pixels = platform.pixels
            return (pixels, pixels == nil ? platform.encoded(as: "public.png", quality: 1) : nil)
        }
        if let bitmap, let space = CGColorSpace(name: CGColorSpace.sRGB) {
            // Premultiplied B, G, R, A, as the platform keeps pixels.
            let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            return CGImage(width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: bitmap.bytesPerRow, space: space, bitmapInfo: info,
                           provider: CGDataProvider(bytes: bitmap.data), decode: nil, shouldInterpolate: true,
                           intent: .defaultIntent)
        }
        return png.flatMap { _NSImageCoding.decode($0, allImages: false)?.first?.image }
    }

    /// The image as TIFF: every bitmap representation a page. An image
    /// drawn by a handler is drawn into a bitmap at one pixel a point first;
    /// one the platform made gives its pixels, or its own encoding when it
    /// has none.
    open var tiffRepresentation: Data? {
        let bitmaps = _representations.compactMap { $0 as? NSBitmapImageRep }
        if !bitmaps.isEmpty { return NSBitmapImageRep.tiffRepresentationOfImageReps(in: bitmaps) }
        if _drawingHandler != nil {
            guard size.width > 0, size.height > 0 else { return nil }
            return _rendered(pixelsWide: max(1, Int(size.width.rounded(.up))),
                             pixelsHigh: max(1, Int(size.height.rounded(.up)))).tiffRepresentation
        }
        guard let platform = _platformSource else { return nil }
        if let image = NSImage._cgImage(of: platform) {
            let bitmap = NSBitmapImageRep(cgImage: image)
            bitmap.size = size
            return bitmap.tiffRepresentation
        }
        return _onMain { platform.encoded(as: "public.tiff", quality: 1) }
    }

    /// The image the platform made, when it is the picture: the image has
    /// no representations or drawing handler. SwiftUI shows it as it is.
    public var _platformPicture: (any PlatformImage)? {
        _representations.isEmpty && _drawingHandler == nil ? _platformSource : nil
    }

    /// The image as the platform draws it: the platform's own image, or a
    /// copy of the best bitmap made the first time. Pixels of 8 bits a
    /// channel with premultiplied alpha, in RGBA or BGRA order, are what the
    /// platform takes, and go as they are; any other layout Core Graphics
    /// can read (grey, straight alpha, 16-bit or float channels, other
    /// orders) is converted to premultiplied BGRA.
    func _platformImage() -> (any PlatformImage)? {
        if let _platformSource { return _platformSource }
        if let _platformCache { return _platformCache }
        guard let cgImage = _bestBitmap(for: nil)?.cgImage else { return nil }
        var format: PixelFormat?
        if cgImage.bitsPerComponent == 8, cgImage.bitsPerPixel == 32 {
            switch (cgImage.alphaInfo, cgImage.byteOrderInfo) {
            case (.premultipliedLast, .orderDefault), (.premultipliedLast, .order32Big),
                 (.noneSkipLast, .orderDefault), (.noneSkipLast, .order32Big):
                format = .rgba8Premultiplied
            case (.premultipliedFirst, .order32Little), (.noneSkipFirst, .order32Little):
                format = .bgra8Premultiplied
            default:
                format = nil
            }
        }
        let pixels: Data, bytesPerRow: Int
        if format != nil, let data = cgImage.dataProvider?.data {
            pixels = data as Data
            bytesPerRow = cgImage.bytesPerRow
        } else {
            pixels = Data(cgImage.pixels(in: .pbgra))
            bytesPerRow = cgImage.width * 4
            format = .bgra8Premultiplied
        }
        let (width, height) = (cgImage.width, cgImage.height)
        let platformFormat = format ?? .bgra8Premultiplied
        // One pixel per point: the size the image is drawn at is the caller's.
        _platformCache = _onMain {
            Platform.current.makeImage(pixels: pixels as Data, width: width, height: height, bytesPerRow: bytesPerRow,
                                       format: platformFormat, scale: 1)
        }
        return _platformCache
    }

    // MARK: Drawing
    //
    // These draw into the current graphics context: through Core Graphics
    // in a bitmap context (Images/BitmapGraphicsContext.swift), by recording
    // in a view's. With no context they draw nothing, as on macOS.

    /// Draws the whole image in `rect`, the right way up whether or not the
    /// context is flipped.
    open func draw(in rect: NSRect) {
        draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// Draws part of the image in a rectangle. This form does not allow for
    /// a flipped context: in one, the image comes out upside down, as it
    /// does on macOS.
    open func draw(in dstSpacePortionRect: NSRect, from srcSpacePortionRect: NSRect, operation op: NSCompositingOperation, fraction requestedAlpha: CGFloat) {
        draw(in: dstSpacePortionRect, from: srcSpacePortionRect, operation: op, fraction: requestedAlpha,
             respectFlipped: false, hints: nil)
    }

    /// Draws part of the image at its own size, with its bottom-left corner
    /// at `point`.
    open func draw(at point: NSPoint, from fromRect: NSRect, operation op: NSCompositingOperation, fraction delta: CGFloat) {
        let portion = fromRect == .zero ? NSRect(origin: .zero, size: size) : fromRect
        draw(in: NSRect(origin: point, size: portion.size), from: fromRect, operation: op, fraction: delta)
    }

    /// Draws the part of the image in `srcSpacePortionRect` (the whole image
    /// when that is the zero rectangle) scaled into `dstSpacePortionRect`.
    /// Source-over and copy are implemented: in a bitmap context copy
    /// replaces what is under the rectangle; a view's context records copy
    /// as source-over.
    open func draw(in dstSpacePortionRect: NSRect, from srcSpacePortionRect: NSRect, operation op: NSCompositingOperation, fraction requestedAlpha: CGFloat, respectFlipped respectContextIsFlipped: Bool, hints: [NSImageRep.HintKey: Any]?) {
        guard let current = NSGraphicsContext.current else { return }
        guard op == .sourceOver || op == .copy else { unimplemented("drawing an image with this compositing operation") }
        let whole = NSRect(origin: .zero, size: size)
        let source = srcSpacePortionRect == .zero ? whole : srcSpacePortionRect
        let target = dstSpacePortionRect
        guard source.width > 0, source.height > 0, whole.width > 0, whole.height > 0 else { return }
        if let context = current._cgContext {
            _draw(in: context, isFlipped: current.isFlipped, target: target, source: source, operation: op,
                  fraction: requestedAlpha, respectFlipped: respectContextIsFlipped, hints: hints)
            return
        }
        guard let recorder = current._recorder else { return }
        let contextIsFlipped = current.isFlipped
        // The image is upright when the context is unflipped, or when it is
        // flipped and the caller asked for that to be allowed for.
        let upright = !contextIsFlipped || respectContextIsFlipped

        recorder.saveState()
        defer { recorder.restoreState() }
        if requestedAlpha < 1 { recorder.append(.setOpacity(Double(max(0, requestedAlpha)))) }
        // Where the whole image falls when `source` is scaled onto `target`:
        // drawing all of it there, clipped to `target`, draws the part. The
        // source rectangle is measured from the image's bottom-left corner.
        // An upright image in a flipped context has its bottom edge at the
        // larger y, so the part's bottom edge is placed from `target.maxY`.
        let sx = target.width / source.width, sy = target.height / source.height
        let fullHeight = whole.height * sy
        let fullMinY = contextIsFlipped && upright
            ? target.maxY + source.minY * sy - fullHeight
            : target.minY - source.minY * sy
        let full = NSRect(x: target.minX - source.minX * sx, y: fullMinY, width: whole.width * sx, height: fullHeight)
        if source != whole { recorder.append(.clip(.rect(target), usesEvenOddRule: false)) }

        if let handler = _drawingHandler {
            // The handler draws in a space of the image's size, flipped or
            // not as it asked. Map that space onto where the image falls.
            let sameSense = handler.flipped == contextIsFlipped
            let transform = sameSense == upright
                ? PlatformTransform(a: Double(sx), b: 0, c: 0, d: Double(sy), tx: Double(full.minX), ty: Double(full.minY))
                : PlatformTransform(a: Double(sx), b: 0, c: 0, d: Double(-sy), tx: Double(full.minX), ty: Double(full.maxY))
            recorder.append(.concatenate(transform))
            NSGraphicsContext._withCurrent(NSGraphicsContext(_recorder: recorder, flipped: handler.flipped)) {
                _ = handler.draw(whole)
            }
            return
        }
        guard let image = _platformImage() else { return }
        if contextIsFlipped && !upright {
            // Mirror the image about the horizontal midline of where it falls.
            recorder.append(.concatenate(_NSGeometry.uprightTransform(in: full)))
        }
        let interpolation: ImageInterpolation
        switch (hints?[.interpolation] as? NSImageInterpolation) ?? current.imageInterpolation {
        case .none: interpolation = .none
        case .medium, .high: interpolation = .high
        case .default, .low: interpolation = .default
        }
        recorder.appendUpright(in: full, contextIsFlipped: contextIsFlipped,
                               .image(image, in: full, interpolation: interpolation, tint: nil))
    }

    // MARK: Drawing into the image

    /// Makes a new bitmap the current drawing destination, unflipped: the
    /// image's size at its resolution (its best bitmap's pixels a point, or
    /// one), with the image's picture so far drawn in it. Until
    /// `unlockFocus()`, drawing goes into it through the current
    /// `NSGraphicsContext`; then the bitmap becomes the image's only
    /// representation.
    open func lockFocus() { lockFocusFlipped(false) }

    /// As `lockFocus()`, with the context flipped (its origin at the top
    /// left, y down) when `flipped` is true.
    open func lockFocusFlipped(_ flipped: Bool) {
        guard _focus == nil else { unimplemented("NSImage.lockFocus() on an image that already has the focus") }
        let size = self.size
        precondition(size.width > 0 && size.height > 0, "NSImage.lockFocus(): the image's size is zero")
        let scale = _resolution
        let width = max(1, Int((size.width * scale).rounded(.up))), height = max(1, Int((size.height * scale).rounded(.up)))
        let bitmap = NSBitmapImageRep(_premultipliedWidth: width, height: height)
        bitmap.size = size
        guard let context = bitmap._makeCGContext() else { preconditionFailure("NSImage: a premultiplied bitmap had no context") }
        context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        if flipped {
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
        }
        let graphicsContext = NSGraphicsContext(_bitmap: bitmap, context: context, flipped: flipped)
        if isValid {
            NSGraphicsContext._withCurrent(graphicsContext) {
                draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1,
                     respectFlipped: true, hints: nil)
            }
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphicsContext
        _focus = (bitmap, graphicsContext)
    }

    /// Ends the drawing `lockFocus()` began: the context current before it
    /// is current again, and the bitmap drawn into becomes the image.
    open func unlockFocus() {
        guard let focus = _focus else { preconditionFailure("NSImage.unlockFocus() without lockFocus()") }
        _focus = nil
        NSGraphicsContext.restoreGraphicsState()
        focus.bitmap._concealMemory()
        _representations = [focus.bitmap]
        _platformSource = nil
        _platformCache = nil
        _drawingHandler = nil
    }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = NSImage(size: _size)
        copy._representations = _representations
        copy._platformSource = _platformSource
        copy._platformCache = _platformCache
        copy._drawingHandler = _drawingHandler
        copy.isTemplate = isTemplate
        copy.accessibilityDescription = accessibilityDescription
        return copy
    }
}
