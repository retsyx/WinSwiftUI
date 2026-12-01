import ShimSupport
import WSUPlatform

/// One representation of an image, such as a bitmap at a given resolution.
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

/// An image representation that is a grid of pixels.
open class NSBitmapImageRep: NSImageRep {
    public enum FileType: UInt, Sendable {
        case tiff = 0
        case bmp = 1
        case gif = 2
        case jpeg = 3
        case png = 4
        case jpeg2000 = 5
    }

    public struct PropertyKey: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let compressionFactor = PropertyKey(rawValue: "NSImageCompressionFactor")
        public static let interlaced = PropertyKey(rawValue: "NSImageInterlaced")
        public static let gamma = PropertyKey(rawValue: "NSImageGamma")
    }

    public struct Format: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }

        public static let alphaFirst = Format(rawValue: 1 << 0)
        public static let alphaNonpremultiplied = Format(rawValue: 1 << 1)
        public static let floatingPointSamples = Format(rawValue: 1 << 2)
        public static let sixteenBitLittleEndian = Format(rawValue: 1 << 8)
        public static let thirtyTwoBitLittleEndian = Format(rawValue: 1 << 9)
        public static let sixteenBitBigEndian = Format(rawValue: 1 << 10)
        public static let thirtyTwoBitBigEndian = Format(rawValue: 1 << 11)
    }

    /// Decodes image data, or returns nil if it is not a readable bitmap.
    public convenience init?(data: Data) { unimplemented() }

    /// A bitmap that shares or copies the pixels of a `CGImage`.
    public convenience init(cgImage: CGImage) { unimplemented() }

    /// An empty bitmap with the given layout, or one that wraps `planes`.
    public convenience init?(
        bitmapDataPlanes planes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, pixelsWide width: Int,
        pixelsHigh height: Int, bitsPerSample bps: Int, samplesPerPixel spp: Int, hasAlpha alpha: Bool,
        isPlanar: Bool, colorSpaceName: NSColorSpaceName, bytesPerRow rBytes: Int, bitsPerPixel pBits: Int
    ) {
        unimplemented()
    }

    open var cgImage: CGImage? { unimplemented() }
    open var bitmapData: UnsafeMutablePointer<UInt8>? { unimplemented() }
    open var bitmapFormat: Format { unimplemented() }
    open var bytesPerRow: Int { unimplemented() }
    open var bitsPerPixel: Int { unimplemented() }
    open var samplesPerPixel: Int { unimplemented() }
    open var isPlanar: Bool { unimplemented() }
    open var colorSpace: NSColorSpace { unimplemented() }
    open var tiffRepresentation: Data? { unimplemented() }

    /// The colour of one pixel; the origin is the top-left corner.
    open func colorAt(x: Int, y: Int) -> NSColor? { unimplemented() }
    open func setColor(_ color: NSColor, atX x: Int, y: Int) { unimplemented() }

    /// The bitmap encoded in a file format.
    open func representation(using storageType: FileType, properties: [PropertyKey: Any]) -> Data? { unimplemented() }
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
/// An image made from a `CGImage` keeps it. Decoding image files and drawing
/// need the platform's imaging services.
open class NSImage: NSObject, NSCopying, @unchecked Sendable {
    public typealias Name = String

    public enum ResizingMode: Int, Sendable {
        case stretch = 0
        case tile = 1
    }

    private var _size: NSSize
    private var _cgImage: CGImage?
    private var _representations: [NSImageRep] = []
    /// The platform's image: what the image was decoded into, or what its
    /// `CGImage` became the first time it was drawn.
    private var _platform: (any PlatformImage)?
    /// Draws the image, for one made with a drawing handler.
    private var _drawingHandler: (flipped: Bool, draw: (NSRect) -> Bool)?

    // MARK: Creating images

    /// An empty image of a given size, to be drawn into or given representations.
    public init(size: NSSize) {
        _size = size
        super.init()
    }

    public override convenience init() { self.init(size: .zero) }

    /// An image that shows `cgImage` at `size` points. A zero size means the
    /// image's pixel size.
    public init(cgImage: CGImage, size: NSSize) {
        _size = size
        _cgImage = cgImage
        super.init()
    }

    /// An image the platform made: a decoded file, a file's icon.
    init(_platformImage image: any PlatformImage) {
        _size = _onMain { image.size }
        _platform = image
        super.init()
    }

    /// Decodes image data, or returns nil if it is not a readable image.
    public convenience init?(data: Data) {
        guard let image = _onMain({ Platform.current.makeImage(encoded: data) }) else { return nil }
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

    open var size: NSSize {
        get {
            // An image made from a CGImage with no size is one point per pixel.
            if _size == .zero, let _cgImage { return NSSize(width: _cgImage.width, height: _cgImage.height) }
            return _size
        }
        set { _size = newValue }
    }

    open var isValid: Bool {
        _cgImage != nil || _platform != nil || _drawingHandler != nil || !_representations.isEmpty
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
    }

    open func addRepresentations(_ imageReps: [NSImageRep]) {
        _representations.append(contentsOf: imageReps)
    }

    open func removeRepresentation(_ imageRep: NSImageRep) {
        _representations.removeAll { $0 === imageRep }
    }

    // MARK: Pixels

    /// A `CGImage` of the picture, suited to the proposed rectangle. An image
    /// made from a `CGImage` returns that one.
    open func cgImage(forProposedRect proposedDestRect: UnsafeMutablePointer<NSRect>?, context referenceContext: NSGraphicsContext?, hints: [NSImageRep.HintKey: Any]?) -> CGImage? {
        if let _cgImage { return _cgImage }
        unimplemented()
    }

    open var tiffRepresentation: Data? {
        guard let image = _platformImage() else { return nil }
        return _onMain { image.encoded(as: "public.tiff", quality: 1) }
    }

    /// The image as the platform draws it. A `CGImage` is handed over the
    /// first time. Pixels of 8 bits a channel with premultiplied alpha, in
    /// RGBA or BGRA order, are what the platform takes, and go as they are;
    /// any other layout Core Graphics can read (grey, straight alpha, 16-bit
    /// or float channels, other orders) is converted to premultiplied BGRA.
    func _platformImage() -> (any PlatformImage)? {
        if let _platform { return _platform }
        guard let cgImage = _cgImage else { return nil }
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
        _platform = _onMain {
            Platform.current.makeImage(pixels: pixels as Data, width: width, height: height, bytesPerRow: bytesPerRow,
                                       format: platformFormat, scale: 1)
        }
        return _platform
    }

    // MARK: Drawing
    //
    // These record into the current graphics context. With no context, or
    // one that does not record, they draw nothing, as on macOS.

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
    /// Only source-over compositing is recorded; `copy` is treated as it.
    open func draw(in dstSpacePortionRect: NSRect, from srcSpacePortionRect: NSRect, operation op: NSCompositingOperation, fraction requestedAlpha: CGFloat, respectFlipped respectContextIsFlipped: Bool, hints: [NSImageRep.HintKey: Any]?) {
        guard let (recorder, contextIsFlipped) = NSGraphicsContext._recording else { return }
        guard op == .sourceOver || op == .copy else { unimplemented("drawing an image with this compositing operation") }
        let whole = NSRect(origin: .zero, size: size)
        let source = srcSpacePortionRect == .zero ? whole : srcSpacePortionRect
        let target = dstSpacePortionRect
        guard source.width > 0, source.height > 0, whole.width > 0, whole.height > 0 else { return }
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
        recorder.appendUpright(in: full, contextIsFlipped: contextIsFlipped,
                               .image(image, in: full, interpolation: .default, tint: nil))
    }

    open func lockFocus() { unimplemented() }
    open func unlockFocus() { unimplemented() }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = _cgImage.map { NSImage(cgImage: $0, size: _size) } ?? NSImage(size: _size)
        copy._platform = _platform
        copy._drawingHandler = _drawingHandler
        copy._representations = _representations
        copy.isTemplate = isTemplate
        copy.accessibilityDescription = accessibilityDescription
        return copy
    }
}
