import ShimSupport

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

    /// Decodes image data, or returns nil if it is not a readable image.
    public convenience init?(data: Data) { unimplemented() }
    public convenience init?(contentsOf url: URL) { unimplemented() }
    public convenience init?(contentsOfFile fileName: String) { unimplemented() }
    public convenience init?(byReferencing url: URL) { unimplemented() }

    /// The image with a given name in the main bundle or the system's set.
    public convenience init?(named name: Name) { unimplemented() }

    /// A system symbol image.
    public convenience init?(systemSymbolName name: String, accessibilityDescription description: String?) { unimplemented() }

    /// An image drawn on demand by a closure.
    public convenience init(size: NSSize, flipped drawingHandlerShouldBeCalledWithFlippedContext: Bool, drawingHandler: @escaping (NSRect) -> Bool) {
        unimplemented()
    }

    // MARK: Properties

    open var size: NSSize {
        get {
            if _size == .zero, _cgImage != nil {
                unimplemented("the pixel size of a CGImage-backed image")
            }
            return _size
        }
        set { _size = newValue }
    }

    open var isValid: Bool { _cgImage != nil || !_representations.isEmpty }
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

    open var tiffRepresentation: Data? { unimplemented() }

    // MARK: Drawing

    open func draw(in rect: NSRect) { unimplemented() }

    open func draw(in dstSpacePortionRect: NSRect, from srcSpacePortionRect: NSRect, operation op: NSCompositingOperation, fraction requestedAlpha: CGFloat) {
        unimplemented()
    }

    open func draw(at point: NSPoint, from fromRect: NSRect, operation op: NSCompositingOperation, fraction delta: CGFloat) {
        unimplemented()
    }

    open func draw(in dstSpacePortionRect: NSRect, from srcSpacePortionRect: NSRect, operation op: NSCompositingOperation, fraction requestedAlpha: CGFloat, respectFlipped respectContextIsFlipped: Bool, hints: [NSImageRep.HintKey: Any]?) {
        unimplemented()
    }

    open func lockFocus() { unimplemented() }
    open func unlockFocus() { unimplemented() }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = _cgImage.map { NSImage(cgImage: $0, size: _size) } ?? NSImage(size: _size)
        copy._representations = _representations
        copy.isTemplate = isTemplate
        copy.accessibilityDescription = accessibilityDescription
        return copy
    }
}
