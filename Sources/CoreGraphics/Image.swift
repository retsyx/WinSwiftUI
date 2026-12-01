// Bitmap images and the data they are made from.
//
// A CGImage holds pixel bytes the shim owns, in the layout its description
// states, and no Windows object: it can be used from any thread. Images
// decoded from files are decoded in full when they are made.

import ShimSupport

/// Where the alpha component of a pixel is and whether colour is premultiplied by it.
public enum CGImageAlphaInfo: UInt32, Sendable {
    case none = 0
    case premultipliedLast = 1
    case premultipliedFirst = 2
    case last = 3
    case first = 4
    case noneSkipLast = 5
    case noneSkipFirst = 6
    case alphaOnly = 7
}

/// The byte order of a pixel.
public enum CGImageByteOrderInfo: UInt32, Sendable {
    case orderMask = 0x7000
    case orderDefault = 0
    case order16Little = 0x1000
    case order32Little = 0x2000
    case order16Big = 0x3000
    case order32Big = 0x4000
}

/// The layout of a bitmap's pixels: alpha placement in the low bits, then
/// component type and byte order.
public struct CGBitmapInfo: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let alphaInfoMask = CGBitmapInfo(rawValue: 0x1F)
    public static let floatInfoMask = CGBitmapInfo(rawValue: 0xF00)
    public static let floatComponents = CGBitmapInfo(rawValue: 1 << 8)
    public static let byteOrderMask = CGBitmapInfo(rawValue: 0x7000)
    public static let byteOrder16Little = CGBitmapInfo(rawValue: 1 << 12)
    public static let byteOrder32Little = CGBitmapInfo(rawValue: 2 << 12)
    public static let byteOrder16Big = CGBitmapInfo(rawValue: 3 << 12)
    public static let byteOrder32Big = CGBitmapInfo(rawValue: 4 << 12)

    /// The byte order of the processor. Every Windows target is little-endian.
    public static let byteOrder16Host = byteOrder16Little
    public static let byteOrder32Host = byteOrder32Little
}

/// A source of bytes for an image.
public final class CGDataProvider: Sendable {
    /// The bytes. Images read their pixels from here.
    package let storage: Data

    /// A provider of the bytes of `data`. Apple's parameter is a CFData.
    public init?(data: NSData) {
        // Copied, so that later changes to a mutable `data` do not show through.
        storage = Data(bytes: data.bytes, count: data.length)
    }

    /// A provider of the contents of the file at `url`, or nil when it cannot
    /// be read. Apple's parameter is a CFURL.
    public init?(url: NSURL) {
        guard let contents = try? Data(contentsOf: url as URL) else { return nil }
        storage = contents
    }

    /// A provider of bytes the shim has made.
    package init(bytes: Data) {
        storage = bytes
    }

    /// A copy of the provider's bytes. Apple's type is CFData.
    public var data: NSData? { storage as NSData }
}

/// A bitmap image: pixel dimensions, a pixel layout, a colour space and the
/// pixel bytes.
public final class CGImage: Sendable {
    public let width: Int
    public let height: Int
    public let bitsPerComponent: Int
    public let bitsPerPixel: Int
    public let bytesPerRow: Int
    public let colorSpace: CGColorSpace?
    public let bitmapInfo: CGBitmapInfo
    public let dataProvider: CGDataProvider?
    public let shouldInterpolate: Bool
    public let renderingIntent: CGColorRenderingIntent
    /// Two values, a minimum and a maximum, for each colour component.
    /// Package-visible for AppKit's bitmaps, which hold pixels as stored.
    package let decodeArray: [CGFloat]?

    /// Every image is made here, once its description has been checked.
    init(checkedWidth width: Int, height: Int, bitsPerComponent: Int, bitsPerPixel: Int, bytesPerRow: Int,
         space: CGColorSpace?, bitmapInfo: CGBitmapInfo, provider: CGDataProvider, decode: [CGFloat]?,
         shouldInterpolate: Bool, intent: CGColorRenderingIntent) {
        self.width = width
        self.height = height
        self.bitsPerComponent = bitsPerComponent
        self.bitsPerPixel = bitsPerPixel
        self.bytesPerRow = bytesPerRow
        colorSpace = space
        self.bitmapInfo = bitmapInfo
        dataProvider = provider
        self.shouldInterpolate = shouldInterpolate
        renderingIntent = intent
        decodeArray = decode
    }

    /// An image over the pixel bytes of `provider`. Returns nil when the
    /// dimensions and the pixel layout contradict each other.
    public convenience init?(width: Int, height: Int, bitsPerComponent: Int, bitsPerPixel: Int, bytesPerRow: Int,
                             space: CGColorSpace, bitmapInfo: CGBitmapInfo, provider: CGDataProvider,
                             decode: UnsafePointer<CGFloat>?, shouldInterpolate: Bool, intent: CGColorRenderingIntent) {
        guard width > 0, height > 0, bitsPerComponent > 0, bitsPerComponent <= 32,
              bitsPerPixel >= bitsPerComponent,
              width <= Int.max / bitsPerPixel, bytesPerRow >= (width * bitsPerPixel + 7) / 8 else { return nil }
        self.init(checkedWidth: width, height: height, bitsPerComponent: bitsPerComponent, bitsPerPixel: bitsPerPixel,
                  bytesPerRow: bytesPerRow, space: space, bitmapInfo: bitmapInfo, provider: provider,
                  decode: decode.map { Array(UnsafeBufferPointer(start: $0, count: 2 * space.numberOfComponents)) },
                  shouldInterpolate: shouldInterpolate, intent: intent)
    }

    /// An image decoded from PNG data. Nil when the data is not a PNG file.
    public convenience init?(pngDataProviderSource source: CGDataProvider, decode: UnsafePointer<CGFloat>?,
                             shouldInterpolate: Bool, intent: CGColorRenderingIntent) {
        guard let decoded = CGImage.decodeFile(source.storage, as: "public.png") else { return nil }
        self.init(decoded: decoded, decode: decode, shouldInterpolate: shouldInterpolate, intent: intent)
    }

    /// An image decoded from JPEG data. Nil when the data is not a JPEG file.
    public convenience init?(jpegDataProviderSource source: CGDataProvider, decode: UnsafePointer<CGFloat>?,
                             shouldInterpolate: Bool, intent: CGColorRenderingIntent) {
        guard let decoded = CGImage.decodeFile(source.storage, as: "public.jpeg") else { return nil }
        self.init(decoded: decoded, decode: decode, shouldInterpolate: shouldInterpolate, intent: intent)
    }

    private convenience init(decoded: CGImage, decode: UnsafePointer<CGFloat>?, shouldInterpolate: Bool,
                             intent: CGColorRenderingIntent) {
        let components = decoded.colorSpace?.numberOfComponents ?? 0
        self.init(checkedWidth: decoded.width, height: decoded.height, bitsPerComponent: decoded.bitsPerComponent,
                  bitsPerPixel: decoded.bitsPerPixel, bytesPerRow: decoded.bytesPerRow, space: decoded.colorSpace,
                  bitmapInfo: decoded.bitmapInfo, provider: decoded.dataProvider!,
                  decode: decode.map { Array(UnsafeBufferPointer(start: $0, count: 2 * components)) },
                  shouldInterpolate: shouldInterpolate, intent: intent)
    }

    /// The first image of `data` when it is a file of the format `identifier` names.
    private static func decodeFile(_ data: Data, as identifier: String) -> CGImage? {
        try? ImageDecoder.open(data) { decoder in
            guard decoder.typeIdentifier == identifier, decoder.frameCount > 0 else { return nil }
            return try decoder.image(at: 0)
        }
    }

    /// Where alpha is in each pixel.
    public var alphaInfo: CGImageAlphaInfo {
        CGImageAlphaInfo(rawValue: bitmapInfo.rawValue & CGBitmapInfo.alphaInfoMask.rawValue) ?? .none
    }

    /// The byte order of each pixel.
    public var byteOrderInfo: CGImageByteOrderInfo {
        CGImageByteOrderInfo(rawValue: bitmapInfo.rawValue & CGBitmapInfo.byteOrderMask.rawValue) ?? .orderDefault
    }

    /// Whether the image is a stencil mask. Images made by this initializer never are.
    public var isMask: Bool { false }

    /// A copy of the image. Images are immutable, so the copy shares the pixels.
    public func copy() -> CGImage? { self }

    /// The part of the image inside `rect`, in pixel coordinates with the
    /// origin at the top left (row 0 is the first row of the image's bytes).
    /// As Apple's does, the rectangle is first made integral and clipped to
    /// the image; nil when nothing is left.
    public func cropping(to rect: CGRect) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let area = rect.standardized.integral.intersection(bounds)
        guard !area.isNull, area.width > 0, area.height > 0 else { return nil }
        guard bitsPerPixel % 8 == 0 else {
            unimplemented("CGImage.cropping(to:) of an image whose pixels are not whole bytes")
        }
        let pixelBytes = bitsPerPixel / 8
        let x = Int(area.minX), y = Int(area.minY), newWidth = Int(area.width), newHeight = Int(area.height)
        let rowBytes = newWidth * pixelBytes
        let source = paddedBytes
        var cropped = Data(count: rowBytes * newHeight)
        cropped.withUnsafeMutableBytes { output in
            source.withUnsafeBytes { input in
                for row in 0..<newHeight {
                    let from = (y + row) * bytesPerRow + x * pixelBytes
                    (output.baseAddress! + row * rowBytes).copyMemory(from: input.baseAddress! + from, byteCount: rowBytes)
                }
            }
        }
        return CGImage(checkedWidth: newWidth, height: newHeight, bitsPerComponent: bitsPerComponent,
                       bitsPerPixel: bitsPerPixel, bytesPerRow: rowBytes, space: colorSpace, bitmapInfo: bitmapInfo,
                       provider: CGDataProvider(bytes: cropped), decode: decodeArray,
                       shouldInterpolate: shouldInterpolate, intent: renderingIntent)
    }

    /// The same pixels interpreted in another colour space. Nil for a mask,
    /// or when the spaces have different numbers of components.
    public func copy(colorSpace space: CGColorSpace) -> CGImage? {
        guard !isMask, let current = colorSpace, current.numberOfComponents == space.numberOfComponents else {
            return nil
        }
        return CGImage(checkedWidth: width, height: height, bitsPerComponent: bitsPerComponent,
                       bitsPerPixel: bitsPerPixel, bytesPerRow: bytesPerRow, space: space, bitmapInfo: bitmapInfo,
                       provider: dataProvider!, decode: decodeArray, shouldInterpolate: shouldInterpolate,
                       intent: renderingIntent)
    }
}

// MARK: Reading pixels

extension CGImage {
    /// An image over bytes the shim has made, in one of the standard layouts.
    package static func decoded(width: Int, height: Int, bytes: [UInt8], stride: Int, layout: PixelLayout,
                                space: CGColorSpace? = nil) -> CGImage {
        let description = layout.bitmapDescription
        let space = space ?? (layout.model == .rgb ? CGColorSpace(identifier: "kCGColorSpaceSRGB")!
                              : layout.model == .gray ? CGColorSpace(identifier: "kCGColorSpaceGenericGrayGamma2_2")!
                              : nil)
        return CGImage(checkedWidth: width, height: height, bitsPerComponent: 8, bitsPerPixel: description.bitsPerPixel,
                       bytesPerRow: stride, space: space, bitmapInfo: description.bitmapInfo,
                       provider: CGDataProvider(bytes: Data(bytes)), decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)
    }

    /// The layout of the pixels as they are stored, when they can be read
    /// byte by byte: 8-bit RGB, gray or alpha-only, with no decode array.
    var storedLayout: PixelLayout? {
        guard decodeArray == nil || decodeIsIdentity else { return nil }
        return PixelLayout(bitsPerComponent: bitsPerComponent, bitsPerPixel: bitsPerPixel, bitmapInfo: bitmapInfo,
                           model: colorSpace?.model)
    }

    private var decodeIsIdentity: Bool {
        guard let decodeArray else { return true }
        return stride(from: 0, to: decodeArray.count, by: 2).allSatisfy { decodeArray[$0] == 0 && decodeArray[$0 + 1] == 1 }
    }

    /// The component order of the pixels, or a trap for a format this shim
    /// cannot read.
    private var componentOrder: ComponentOrder {
        guard let order = ComponentOrder(bitsPerPixel: bitsPerPixel, bitsPerComponent: bitsPerComponent,
                                         bitmapInfo: bitmapInfo, model: colorSpace?.model) else {
            unimplemented("reading the pixels of a CGImage whose format is not 8-bit, 16-bit or float RGB, gray or alpha")
        }
        return order
    }

    /// The 8-bit layout the pixels read as: the stored layout, or for wider
    /// or decoded components the same components at 8 bits each.
    package var readableLayout: PixelLayout {
        if let layout = storedLayout { return layout }
        let order = componentOrder
        // The components in their logical order, one byte each.
        return PixelLayout(bitsPerComponent: 8, bitsPerPixel: order.componentCount * 8,
                           bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo.rawValue & CGBitmapInfo.alphaInfoMask.rawValue),
                           model: colorSpace?.model)!
    }

    /// The pixel bytes, padded with zeros when the provider holds fewer than
    /// the description needs.
    var paddedBytes: Data {
        let bytes = dataProvider?.storage ?? Data()
        let needed = (height - 1) * bytesPerRow + (width * bitsPerPixel + 7) / 8
        guard bytes.count < needed else { return bytes }
        return bytes + Data(count: needed - bytes.count)
    }

    /// Writes the pixels into `target`, rows `stride` bytes apart, converted to `layout`.
    package func copyPixels(to target: UnsafeMutableRawPointer, stride: Int, layout: PixelLayout) {
        if let stored = storedLayout {
            paddedBytes.withUnsafeBytes { input in
                PixelLayout.convert(width: width, height: height, from: input.baseAddress!, sourceStride: bytesPerRow,
                                    sourceLayout: stored, to: target, targetStride: stride, targetLayout: layout)
            }
            return
        }
        let narrow = narrowedComponents()
        narrow.withUnsafeBytes { input in
            PixelLayout.convert(width: width, height: height, from: input.baseAddress!,
                                sourceStride: width * readableLayout.bytesPerPixel, sourceLayout: readableLayout,
                                to: target, targetStride: stride, targetLayout: layout)
        }
    }

    /// The pixels converted to `layout`, rows packed with no padding.
    package func pixels(in layout: PixelLayout) -> [UInt8] {
        let stride = width * layout.bytesPerPixel
        var result = [UInt8](repeating: 0, count: stride * height)
        result.withUnsafeMutableBytes { copyPixels(to: $0.baseAddress!, stride: stride, layout: layout) }
        return result
    }

    /// Every component at 8 bits, in logical order, with the decode array applied.
    private func narrowedComponents() -> [UInt8] {
        let order = componentOrder
        let count = order.componentCount, size = order.componentBytes
        let colorRange = order.colorStart..<(order.colorStart + (order.model == .rgb ? 3 : order.model == .gray ? 1 : 0))
        var result = [UInt8](repeating: 0, count: width * height * count)
        let bytes = paddedBytes
        bytes.withUnsafeBytes { input in
            let base = input.baseAddress!
            for y in 0..<height {
                for x in 0..<width {
                    for component in 0..<count {
                        let offset = y * bytesPerRow + (x * count + order.memoryIndex(component)) * size
                        var value: Double
                        switch size {
                        case 1:
                            value = Double(base.load(fromByteOffset: offset, as: UInt8.self)) / 255
                        case 2:
                            let raw = base.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
                            value = Double(order.littleEndianComponents ? UInt16(littleEndian: raw) : UInt16(bigEndian: raw)) / 65535
                        default:
                            let raw = base.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                            let bits = order.littleEndianComponents ? UInt32(littleEndian: raw) : UInt32(bigEndian: raw)
                            value = order.floatComponents ? Double(Float(bitPattern: bits)) : Double(bits) / 4_294_967_295
                        }
                        if let decodeArray, colorRange.contains(component) {
                            let index = (component - order.colorStart) * 2
                            if index + 1 < decodeArray.count {
                                value = Double(decodeArray[index]) + value * Double(decodeArray[index + 1] - decodeArray[index])
                            }
                        }
                        result[(y * width + x) * count + component] = UInt8((min(1, max(0, value)) * 255).rounded())
                    }
                }
            }
        }
        return result
    }
}

extension PixelLayout {
    /// The bitmap description of one of the standard layouts.
    package var bitmapDescription: (bitmapInfo: CGBitmapInfo, bitsPerPixel: Int) {
        func info(_ alpha: CGImageAlphaInfo, _ order: CGBitmapInfo = []) -> CGBitmapInfo {
            CGBitmapInfo(rawValue: alpha.rawValue | order.rawValue)
        }
        switch self {
        case .pbgra: return (info(.premultipliedFirst, .byteOrder32Little), 32)
        case .bgra: return (info(.first, .byteOrder32Little), 32)
        case .bgrx: return (info(.noneSkipFirst, .byteOrder32Little), 32)
        case .rgba: return (info(.last), 32)
        case .prgba: return (info(.premultipliedLast), 32)
        case .rgbx: return (info(.noneSkipLast), 32)
        case .gray: return (info(.none), 8)
        case .alphaOnly: return (info(.alphaOnly), 8)
        default: preconditionFailure("not one of the standard pixel layouts")
        }
    }
}
