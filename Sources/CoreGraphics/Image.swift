// Bitmap images and the data they are made from.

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
public struct CGBitmapInfo: OptionSet, Hashable, Sendable {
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
    private let storage: Data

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
    private let decodeArray: [CGFloat]?

    /// An image over the pixel bytes of `provider`. Returns nil when the
    /// dimensions and the pixel layout contradict each other.
    public init?(width: Int, height: Int, bitsPerComponent: Int, bitsPerPixel: Int, bytesPerRow: Int,
                 space: CGColorSpace, bitmapInfo: CGBitmapInfo, provider: CGDataProvider,
                 decode: UnsafePointer<CGFloat>?, shouldInterpolate: Bool, intent: CGColorRenderingIntent) {
        guard width > 0, height > 0, bitsPerComponent > 0, bitsPerComponent <= 32,
              bitsPerPixel >= bitsPerComponent,
              width <= Int.max / bitsPerPixel, bytesPerRow >= (width * bitsPerPixel + 7) / 8 else { return nil }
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
        // Two decode values, a minimum and a maximum, for each colour component.
        decodeArray = decode.map { Array(UnsafeBufferPointer(start: $0, count: 2 * space.numberOfComponents)) }
    }

    /// An image decoded from PNG data.
    public init?(pngDataProviderSource source: CGDataProvider, decode: UnsafePointer<CGFloat>?,
                 shouldInterpolate: Bool, intent: CGColorRenderingIntent) {
        unimplemented()
    }

    /// An image decoded from JPEG data.
    public init?(jpegDataProviderSource source: CGDataProvider, decode: UnsafePointer<CGFloat>?,
                 shouldInterpolate: Bool, intent: CGColorRenderingIntent) {
        unimplemented()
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

    /// The part of the image inside `rect`, in pixel coordinates.
    public func cropping(to rect: CGRect) -> CGImage? {
        unimplemented()
    }

    /// The same pixels interpreted in another colour space.
    public func copy(colorSpace space: CGColorSpace) -> CGImage? {
        unimplemented()
    }
}
