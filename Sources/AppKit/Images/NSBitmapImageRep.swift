import ShimSupport

/// An image representation that is a grid of pixels.
///
/// Where the pixels are. A bitmap made with `bitmapDataPlanes` lives in
/// memory from the start: the caller's planes when it gave them, used in
/// place, or memory the rep allocates, cleared to zero. A bitmap made from a
/// `CGImage`, or decoded from data, starts as that image and gets memory the
/// first time its samples are read or written one by one (`colorAt`,
/// `bitmapData`, a graphics context); the memory then holds the image in the
/// layout the rep reports.
///
/// The memory rule. Writes into the memory, by the caller through
/// `bitmapData` or by drawing through a graphics context on the rep, show in
/// every later read: `colorAt`, `cgImage` and the encodings, as on macOS.
/// `colorAt` reads the memory itself. `cgImage`, which every encoding goes
/// through, returns the image the rep was made from for as long as nothing
/// can have written to the memory; after that it copies the memory into a
/// new image on every call, because a write through a pointer the caller
/// holds cannot be seen. The cost is one copy of the bitmap a call (and a
/// reordering of the samples for a planar bitmap) once `bitmapData` or a
/// graphics context has been handed out, and none before. An image `cgImage`
/// returned earlier is not changed by later writes: images are immutable.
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

        /// TIFF compression; an `NSNumber` holding a `TIFFCompression` value.
        public static let compressionMethod = PropertyKey(rawValue: "NSImageCompressionMethod")
        /// JPEG quality from 0 (most compressed) to 1 (least); an `NSNumber`.
        public static let compressionFactor = PropertyKey(rawValue: "NSImageCompressionFactor")
        public static let ditherTransparency = PropertyKey(rawValue: "NSImageDitherTransparency")
        public static let rgbColorTable = PropertyKey(rawValue: "NSImageRGBColorTable")
        public static let interlaced = PropertyKey(rawValue: "NSImageInterlaced")
        public static let colorSyncProfileData = PropertyKey(rawValue: "NSImageColorSyncProfileData")
        public static let frameCount = PropertyKey(rawValue: "NSImageFrameCount")
        public static let currentFrame = PropertyKey(rawValue: "NSImageCurrentFrame")
        public static let currentFrameDuration = PropertyKey(rawValue: "NSImageCurrentFrameDuration")
        public static let loopCount = PropertyKey(rawValue: "NSImageLoopCount")
        public static let gamma = PropertyKey(rawValue: "NSImageGamma")
        public static let progressive = PropertyKey(rawValue: "NSImageProgressive")
        public static let exifData = PropertyKey(rawValue: "NSImageEXIFData")
        /// The colour a JPEG's transparent pixels are composited over; an `NSColor`.
        public static let fallbackBackgroundColor = PropertyKey(rawValue: "NSImageFallbackBackgroundColor")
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

    private let _layout: _NSBitmapLayout
    private let _colorSpace: NSColorSpace
    /// The memory, once there is any: one pointer a plane.
    private var _planes: [UnsafeMutablePointer<UInt8>] = []
    /// Memory the rep allocated, freed with it.
    private var _ownedMemory: UnsafeMutableRawPointer?
    /// The image the memory is to be filled from, until it is, with the
    /// pixel layout to convert it to when the rep does not hold it as it is.
    private var _source: (image: CGImage, conversion: PixelLayout?)?
    /// An image equal to the memory, kept while nothing can have written to
    /// the memory since it was made.
    private var _snapshot: CGImage?
    /// Whether code outside the rep holds a pointer to the memory, through
    /// `bitmapData` or a graphics context. From then on nothing is kept.
    private var _memoryExposed = false

    init(_layout layout: _NSBitmapLayout, colorSpace: NSColorSpace) {
        _layout = layout
        _colorSpace = colorSpace
        super.init()
        pixelsWide = layout.width
        pixelsHigh = layout.height
        size = NSSize(width: layout.width, height: layout.height)
        hasAlpha = layout.hasAlpha
        isOpaque = !layout.hasAlpha
        bitsPerSample = layout.bitsPerSample
    }

    deinit {
        _ownedMemory?.deallocate()
    }

    // MARK: Making bitmaps

    /// Decodes the first image of `data`, in any format ImageIO reads. Nil
    /// when the data is no image. The size in points is the pixel size at
    /// the file's resolution (72 pixels an inch when it states none).
    public convenience init?(data: Data) {
        guard let decoded = _NSImageCoding.decode(data, allImages: false)?.first else { return nil }
        self.init(cgImage: decoded.image)
        size = decoded.size
    }

    /// A bitmap of the pixels of `cgImage`, one point a pixel. The rep holds
    /// the image, and `cgImage` returns it until the memory is written.
    public convenience init(cgImage: CGImage) {
        let (layout, conversion) = _NSBitmapLayout.forImage(cgImage)
        self.init(_layout: layout, colorSpace: NSBitmapImageRep._colorSpace(of: cgImage, model: layout.model))
        _source = (cgImage, conversion)
        _snapshot = cgImage
    }

    /// A bitmap in the layout the arguments describe, over `planes` when the
    /// first of them is not nil, else over memory the rep allocates and
    /// clears. `bytesPerRow` and `bitsPerPixel` of 0 are computed, with no
    /// padding. Nil when the arguments contradict each other.
    public convenience init?(
        bitmapDataPlanes planes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, pixelsWide width: Int,
        pixelsHigh height: Int, bitsPerSample bps: Int, samplesPerPixel spp: Int, hasAlpha alpha: Bool,
        isPlanar: Bool, colorSpaceName: NSColorSpaceName, bytesPerRow rBytes: Int, bitsPerPixel pBits: Int
    ) {
        self.init(bitmapDataPlanes: planes, pixelsWide: width, pixelsHigh: height, bitsPerSample: bps,
                  samplesPerPixel: spp, hasAlpha: alpha, isPlanar: isPlanar, colorSpaceName: colorSpaceName,
                  bitmapFormat: [], bytesPerRow: rBytes, bitsPerPixel: pBits)
    }

    /// As the initializer without a format, with alpha first or last,
    /// premultiplied or not, and the byte order of 16-bit samples as
    /// `bitmapFormat` says. Samples of 8 and 16 bits are implemented; other
    /// widths, floating-point samples and CMYK trap.
    public convenience init?(
        bitmapDataPlanes planes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, pixelsWide width: Int,
        pixelsHigh height: Int, bitsPerSample bps: Int, samplesPerPixel spp: Int, hasAlpha alpha: Bool,
        isPlanar: Bool, colorSpaceName: NSColorSpaceName, bitmapFormat: Format, bytesPerRow rBytes: Int,
        bitsPerPixel pBits: Int
    ) {
        guard width > 0, height > 0, (1...5).contains(spp), !alpha || spp >= 2 else { return nil }
        let space: NSColorSpace, model: _NSBitmapLayout.ColorModel
        switch colorSpaceName {
        case .deviceRGB: (space, model) = (.deviceRGB, .rgb)
        case .calibratedRGB: (space, model) = (.genericRGB, .rgb)
        case .deviceWhite: (space, model) = (.deviceGray, .gray)
        case .calibratedWhite: (space, model) = (.genericGray, .gray)
        case .deviceCMYK: unimplemented("NSBitmapImageRep with CMYK samples")
        default: return nil
        }
        guard spp == (model == .rgb ? 3 : 1) + (alpha ? 1 : 0) else { return nil }
        guard [1, 2, 4, 8, 12, 16, 32].contains(bps) else { return nil }
        if bitmapFormat.contains(.floatingPointSamples) { unimplemented("NSBitmapImageRep with floating-point samples") }
        guard bps == 8 || bps == 16 else { unimplemented("NSBitmapImageRep with samples other than 8 or 16 bits") }
        let tight = spp * bps
        let pixelBits = pBits != 0 ? pBits : isPlanar ? bps : tight
        if isPlanar {
            guard pixelBits == bps else { return nil }
        } else {
            guard pixelBits >= tight, pixelBits % 8 == 0 else { return nil }
        }
        let minimumRow = (width * pixelBits + 7) / 8
        let rowBytes = rBytes != 0 ? rBytes : minimumRow
        guard rowBytes >= minimumRow, height <= Int.max / rowBytes else { return nil }
        let layout = _NSBitmapLayout(width: width, height: height, bitsPerSample: bps, samplesPerPixel: spp,
                                     hasAlpha: alpha, isPlanar: isPlanar, bitsPerPixel: pixelBits, bytesPerRow: rowBytes,
                                     format: bitmapFormat, model: model)
        self.init(_layout: layout, colorSpace: space)
        if let planes, planes[0] != nil {
            var given: [UnsafeMutablePointer<UInt8>] = []
            for index in 0..<layout.planeCount {
                guard let plane = planes[index] else { return nil }
                given.append(plane)
            }
            _planes = given
            // The caller's memory: it may write there whenever it likes.
            _memoryExposed = true
        } else {
            _allocate()
        }
    }

    /// A cleared bitmap of 8-bit sRGB with premultiplied alpha last, the
    /// layout AppKit draws into for an image's focus.
    convenience init(_premultipliedWidth width: Int, height: Int) {
        let layout = _NSBitmapLayout(width: width, height: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                     isPlanar: false, bitsPerPixel: 32, bytesPerRow: width * 4, format: [], model: .rgb)
        self.init(_layout: layout, colorSpace: .sRGB)
        _allocate()
    }

    /// The representations of the images in `data`: one for each image of a
    /// TIFF or icon file, one for the first image of any other format.
    /// Empty when the data is no image.
    open class func imageReps(with data: Data) -> [NSImageRep] {
        (_NSImageCoding.decode(data, allImages: true) ?? []).map { decoded in
            let rep = NSBitmapImageRep(cgImage: decoded.image)
            rep.size = decoded.size
            return rep
        }
    }

    // MARK: The memory

    private func _allocate() {
        let planeBytes = _layout.bytesPerPlane
        let memory = UnsafeMutableRawPointer.allocate(byteCount: max(1, planeBytes * _layout.planeCount), alignment: 16)
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: planeBytes * _layout.planeCount)
        _ownedMemory = memory
        let bytes = memory.assumingMemoryBound(to: UInt8.self)
        _planes = (0..<_layout.planeCount).map { bytes + $0 * planeBytes }
    }

    /// Gives the rep memory holding its pixels, if it has none yet.
    private func _ensureMemory() {
        guard _planes.isEmpty else { return }
        _allocate()
        guard let (image, conversion) = _source else { return }
        _source = nil
        if let conversion {
            image.copyPixels(to: UnsafeMutableRawPointer(_planes[0]), stride: _layout.bytesPerRow, layout: conversion)
        } else if let bytes = image.dataProvider?.storage, !bytes.isEmpty {
            // Held as it is: the same layout, row for row. Bytes the image's
            // provider lacks stay zero, as Core Graphics reads them.
            let count = min(bytes.count, _layout.bytesPerPlane)
            bytes.withUnsafeBytes { _planes[0].update(from: $0.bindMemory(to: UInt8.self).baseAddress!, count: count) }
        }
    }

    /// Hands the memory to code outside the rep, which may write it at any time.
    private func _exposeMemory() {
        _ensureMemory()
        _memoryExposed = true
        _snapshot = nil
    }

    /// Takes back the memory from a graphics context of AppKit's own that
    /// has ended (an image's `lockFocus`), so that `cgImage` may keep its
    /// image again.
    func _concealMemory() {
        _memoryExposed = false
        _snapshot = nil
    }

    /// A copy of the bitmap whose samples are said to be in `newSpace`: they
    /// are copied, not converted. Nil when `newSpace`'s model is not the
    /// bitmap's.
    open func retagging(with newSpace: NSColorSpace) -> NSBitmapImageRep? {
        guard newSpace.colorSpaceModel == _colorSpace.colorSpaceModel else { return nil }
        _ensureMemory()
        let copy = NSBitmapImageRep(_layout: _layout, colorSpace: newSpace)
        copy.size = size
        copy._allocate()
        for (plane, bytes) in zip(copy._planes, _planes) { plane.update(from: bytes, count: _layout.bytesPerPlane) }
        return copy
    }

    /// The first plane of the memory. Writes into it show in every later read.
    open var bitmapData: UnsafeMutablePointer<UInt8>? {
        _exposeMemory()
        return _planes.first
    }

    /// Fills `data`, an array of five pointers, with the planes: one for
    /// meshed data, one a sample for planar data, nil for the rest.
    open func getBitmapDataPlanes(_ data: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>) {
        _exposeMemory()
        for index in 0..<5 { data[index] = index < _planes.count ? _planes[index] : nil }
    }

    // MARK: The layout

    open var bitmapFormat: Format { _layout.format }
    open var bytesPerRow: Int { _layout.bytesPerRow }
    open var bitsPerPixel: Int { _layout.bitsPerPixel }
    open var samplesPerPixel: Int { _layout.samplesPerPixel }
    open var isPlanar: Bool { _layout.isPlanar }
    open var numberOfPlanes: Int { _layout.planeCount }
    open var bytesPerPlane: Int { _layout.bytesPerPlane }
    open var colorSpace: NSColorSpace { _colorSpace }

    // MARK: Images and encodings

    /// An image of the bitmap's current pixels.
    open var cgImage: CGImage? {
        if let _snapshot { return _snapshot }
        _ensureMemory()
        let image = _makeImage()
        if !_memoryExposed { _snapshot = image }
        return image
    }

    /// A copy of the memory as an image: as it is when Core Graphics can
    /// describe it, else with the samples meshed and the padding dropped.
    private func _makeImage() -> CGImage {
        let layout = _layout.cgDescription != nil ? _layout : _layout.meshed
        var bytes = Data(count: layout.bytesPerPlane)
        bytes.withUnsafeMutableBytes { buffer in
            let target = buffer.bindMemory(to: UInt8.self).baseAddress!
            if layout == _layout {
                target.update(from: _planes[0], count: layout.bytesPerPlane)
            } else {
                layout.copySamples(from: _planes, layout: _layout, to: [target])
            }
        }
        let (info, bitsPerComponent) = layout.cgDescription!
        guard let space = _colorSpace.cgColorSpace,
              let image = CGImage(width: layout.width, height: layout.height, bitsPerComponent: bitsPerComponent,
                                  bitsPerPixel: layout.bitsPerPixel, bytesPerRow: layout.bytesPerRow, space: space,
                                  bitmapInfo: info, provider: CGDataProvider(bytes: bytes), decode: nil,
                                  shouldInterpolate: true, intent: .defaultIntent) else {
            preconditionFailure("NSBitmapImageRep: the bitmap's description did not make an image")
        }
        return image
    }

    open override func cgImage(forProposedRect proposedDestRect: UnsafeMutablePointer<NSRect>?, context: NSGraphicsContext?,
                               hints: [NSImageRep.HintKey: Any]?) -> CGImage? {
        cgImage
    }

    /// The bitmap encoded as TIFF.
    open var tiffRepresentation: Data? {
        NSBitmapImageRep.representationOfImageReps(in: [self], using: .tiff, properties: [:])
    }

    /// The bitmap encoded in a file format, through ImageIO, with the
    /// bitmap's resolution. Of the properties, `compressionFactor` (JPEG)
    /// and `fallbackBackgroundColor` are honoured; one that would change the
    /// file in a way ImageIO cannot write traps. Nil when the format cannot
    /// be written here (JPEG 2000 has no encoder on Windows).
    open func representation(using storageType: FileType, properties: [PropertyKey: Any]) -> Data? {
        NSBitmapImageRep.representationOfImageReps(in: [self], using: storageType, properties: properties)
    }

    /// The bitmaps among `imageReps` encoded as one TIFF file, a page each.
    open class func tiffRepresentationOfImageReps(in imageReps: [NSImageRep]) -> Data? {
        representationOfImageReps(in: imageReps, using: .tiff, properties: [:])
    }

    /// The bitmaps among `imageReps` encoded in one file: a page each for
    /// TIFF and GIF, the first alone for the other formats.
    open class func representationOfImageReps(in imageReps: [NSImageRep], using storageType: FileType,
                                              properties: [PropertyKey: Any]) -> Data? {
        let bitmaps = imageReps.compactMap { $0 as? NSBitmapImageRep }
        guard !bitmaps.isEmpty else { return nil }
        let pages = storageType == .tiff || storageType == .gif ? bitmaps : [bitmaps[0]]
        return _NSImageCoding.encode(pages, as: storageType, properties: properties)
    }

    // MARK: Pixels

    /// Whether `(x, y)` is a pixel of the bitmap.
    private func _contains(x: Int, y: Int) -> Bool {
        x >= 0 && y >= 0 && x < _layout.width && y < _layout.height
    }

    /// The colour of one pixel, in the bitmap's colour space; the origin is
    /// the top-left corner. Nil outside the bitmap.
    ///
    /// Apple is silent on premultiplied alpha here; this returns the colour
    /// itself, divided by its alpha when the bitmap is premultiplied, so
    /// that it is what `setColor(_:atX:y:)` was given.
    open func colorAt(x: Int, y: Int) -> NSColor? {
        guard _contains(x: x, y: y) else { return nil }
        _ensureMemory()
        let layout = _layout
        let maximum = layout.maximum
        let alpha = layout.alphaIndex.map { Double(layout.read(_planes, x: x, y: y, sample: $0)) / maximum } ?? 1
        var components: [CGFloat] = []
        components.reserveCapacity(layout.colorSamples + 1)
        for index in 0..<layout.colorSamples {
            var value = Double(layout.read(_planes, x: x, y: y, sample: layout.firstColorIndex + index)) / maximum
            if layout.isPremultiplied { value = alpha > 0 ? min(1, value / alpha) : 0 }
            components.append(CGFloat(value))
        }
        components.append(CGFloat(alpha))
        return components.withUnsafeBufferPointer {
            NSColor(colorSpace: _colorSpace, components: $0.baseAddress!, count: $0.count)
        }
    }

    /// Sets one pixel to `color`, converted to the bitmap's colour space
    /// and, in a premultiplied bitmap, multiplied by its alpha. The origin
    /// is the top-left corner; a pixel outside the bitmap is not set.
    open func setColor(_ color: NSColor, atX x: Int, y: Int) {
        guard _contains(x: x, y: y) else { return }
        guard let converted = color.usingColorSpace(_colorSpace) else {
            unimplemented("NSBitmapImageRep.setColor(_:atX:y:) with a colour that has no components in the bitmap's space")
        }
        _ensureMemory()
        _snapshot = nil
        let layout = _layout
        let alpha = Double(converted.alphaComponent)
        let colors: [Double] = layout.model == .rgb
            ? [converted.redComponent, converted.greenComponent, converted.blueComponent].map { Double($0) }
            : [Double(converted.whiteComponent)]
        func store(_ value: Double, _ sample: Int) {
            let clamped = min(1, max(0, value))
            layout.write(_planes, x: x, y: y, sample: sample, value: Int((clamped * layout.maximum).rounded()))
        }
        for (index, value) in colors.enumerated() {
            store(layout.isPremultiplied ? value * alpha : value, layout.firstColorIndex + index)
        }
        if let alphaIndex = layout.alphaIndex { store(alpha, alphaIndex) }
    }

    /// The raw sample values of one pixel, in the order they are stored.
    open func getPixel(_ p: UnsafeMutablePointer<Int>, atX x: Int, y: Int) {
        guard _contains(x: x, y: y) else { return }
        _ensureMemory()
        for sample in 0..<_layout.samplesPerPixel { p[sample] = _layout.read(_planes, x: x, y: y, sample: sample) }
    }

    /// Sets the raw sample values of one pixel, in the order they are stored.
    open func setPixel(_ p: UnsafeMutablePointer<Int>, atX x: Int, y: Int) {
        guard _contains(x: x, y: y) else { return }
        _ensureMemory()
        _snapshot = nil
        for sample in 0..<_layout.samplesPerPixel {
            _layout.write(_planes, x: x, y: y, sample: sample, value: p[sample])
        }
    }

    // MARK: Drawing

    /// Draws the bitmap at the origin at its size in points, in the current
    /// graphics context. Like `draw(in:)`, it does not allow for a flipped
    /// context. False when there is no context to draw in.
    open override func draw() -> Bool {
        draw(in: NSRect(origin: .zero, size: size))
    }

    /// Draws the bitmap scaled into `rect` in the current graphics context.
    open override func draw(in rect: NSRect) -> Bool {
        guard NSGraphicsContext.current != nil else { return false }
        let image = NSImage(size: size)
        image.addRepresentation(self)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        return true
    }

    // MARK: Graphics contexts

    /// A Core Graphics context over the bitmap's memory, or nil when the
    /// layout is one a bitmap context cannot draw in: planar, straight
    /// alpha, or grey with alpha (Apple's refuse these too). 16-bit samples
    /// reach Core Graphics, which does not implement them and traps.
    func _makeCGContext() -> CGContext? {
        let layout = _layout
        guard !layout.isPlanar, !layout.hasAlpha || layout.isPremultiplied, let space = _colorSpace.cgColorSpace else {
            return nil
        }
        let alphaInfo: CGImageAlphaInfo
        switch (layout.model, layout.hasAlpha) {
        case (.rgb, true):
            guard layout.bitsPerPixel == 4 * layout.bitsPerSample else { return nil }
            alphaInfo = layout.alphaFirst ? .premultipliedFirst : .premultipliedLast
        case (.rgb, false):
            guard layout.bitsPerPixel == 4 * layout.bitsPerSample else { return nil }
            alphaInfo = .noneSkipLast
        case (.gray, false):
            guard layout.bitsPerPixel == layout.bitsPerSample else { return nil }
            alphaInfo = .none
        case (.gray, true):
            return nil
        }
        var info = alphaInfo.rawValue
        if layout.bitsPerSample == 16 {
            info |= layout.isBigEndian ? CGBitmapInfo.byteOrder16Big.rawValue : CGBitmapInfo.byteOrder16Little.rawValue
        }
        _exposeMemory()
        return CGContext(data: UnsafeMutableRawPointer(_planes[0]), width: layout.width, height: layout.height,
                         bitsPerComponent: layout.bitsPerSample, bytesPerRow: layout.bytesPerRow, space: space,
                         bitmapInfo: info)
    }

    // MARK: Colour spaces

    /// AppKit's colour space for a Core Graphics image's: the one with the
    /// same meaning, or sRGB or gamma 2.2 grey when AppKit has none.
    static func _colorSpace(of image: CGImage, model: _NSBitmapLayout.ColorModel) -> NSColorSpace {
        if let space = image.colorSpace, let match = NSColorSpace._matching(space),
           match.colorSpaceModel == (model == .rgb ? .rgb : .gray) {
            return match
        }
        return model == .rgb ? .sRGB : .genericGamma22Gray
    }
}
