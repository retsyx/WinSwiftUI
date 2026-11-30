// WSUImageIO: stands in for Apple's ImageIO.
//
// Image sources read image files and image destinations write them, through
// Windows Imaging Component (WSUCoreGraphics's ImageCodec). PNG, JPEG, TIFF,
// GIF and BMP always work; HEIF, WebP and the others when the machine has the
// codec. Data the machine has no codec for reads as an unknown type, and a
// destination for a format it cannot write is nil, as Apple's are.
//
// A source keeps the bytes it reads and the answers it has worked out, never
// a Windows object, so it can be used from any thread. Images are decoded in
// full when they are made.
//
// Keys are CFString and option dictionaries CFDictionary, which
// WSUCoreFoundation aliases to NSString and NSDictionary. A dictionary
// literal keyed by these constants casts with `as CFDictionary`.
// Owner: work package 1.5B (declarations) and 2.3 (codecs).

@_exported import Foundation
@_exported import WSUCoreFoundation
@_exported import WSUCoreGraphics
import ShimSupport

// MARK: Image sources

/// A reader of the images and properties in image data.
public final class CGImageSource {
    /// The encoded bytes, when the source was created from data.
    let data: Data?
    /// The file to read, when the source was created from a URL.
    let url: URL?
    let options: CFDictionary?

    private let lock = NSLock()
    private var loaded: Data??
    private var summary: Summary?
    private var properties: [Int: NSDictionary] = [:]

    /// What the source's data turned out to be.
    struct Summary {
        var type: String?
        var count: Int
        var status: CGImageSourceStatus
    }

    init(data: Data?, url: URL?, options: CFDictionary?) {
        self.data = data
        self.url = url
        self.options = options
    }

    /// The encoded bytes: the data, or the file's contents read once. Nil
    /// when the file cannot be read.
    var bytes: Data? {
        lock.lock()
        defer { lock.unlock() }
        if let loaded { return loaded }
        let read = data ?? url.flatMap { try? Data(contentsOf: $0) }
        loaded = .some(read)
        return read
    }

    func summarize() -> Summary {
        lock.lock()
        if let summary { lock.unlock(); return summary }
        lock.unlock()
        var result = Summary(type: nil, count: 0, status: .statusUnknownType)
        if let bytes {
            do {
                result = try ImageDecoder.open(bytes) { decoder in
                    Summary(type: decoder.typeIdentifier, count: decoder.frameCount, status: .statusComplete)
                }
            } catch let error as COMError where error.result == HResult.componentNotFound {
                result.status = .statusUnknownType
            } catch {
                result.status = .statusInvalidData
            }
        }
        lock.lock()
        summary = result
        lock.unlock()
        return result
    }

    /// Runs `body` with a decoder over the source's bytes, when the index is
    /// one of its images. Nil when it is not, or decoding fails.
    func decode<T>(at index: Int, _ body: (ImageDecoder) throws -> T?) -> T? {
        guard index >= 0, index < summarize().count, let bytes else { return nil }
        return (try? ImageDecoder.open(bytes, body)) ?? nil
    }

    func propertiesOfImage(at index: Int) -> NSDictionary? {
        lock.lock()
        if let cached = properties[index] { lock.unlock(); return cached }
        lock.unlock()
        guard let info = decode(at: index, { try $0.info(at: index) }) else { return nil }
        let result = NSMutableDictionary()
        result[kCGImagePropertyPixelWidth] = NSNumber(value: info.width)
        result[kCGImagePropertyPixelHeight] = NSNumber(value: info.height)
        result[kCGImagePropertyDPIWidth] = NSNumber(value: info.dpiX)
        result[kCGImagePropertyDPIHeight] = NSNumber(value: info.dpiY)
        result[kCGImagePropertyDepth] = NSNumber(value: info.depth)
        result[kCGImagePropertyHasAlpha] = NSNumber(value: info.hasAlpha)
        switch info.model {
        case .monochrome: result[kCGImagePropertyColorModel] = kCGImagePropertyColorModelGray
        case .cmyk: result[kCGImagePropertyColorModel] = kCGImagePropertyColorModelCMYK
        case .lab: result[kCGImagePropertyColorModel] = kCGImagePropertyColorModelLab
        default: result[kCGImagePropertyColorModel] = kCGImagePropertyColorModelRGB
        }
        if let orientation = info.orientation {
            result[kCGImagePropertyOrientation] = NSNumber(value: orientation)
        }
        let finished = result.copy() as! NSDictionary
        lock.lock()
        properties[index] = finished
        lock.unlock()
        return finished
    }
}

/// How far an image source has got with reading its data.
public enum CGImageSourceStatus: Int32, Sendable {
    case statusUnexpectedEOF = -5
    case statusInvalidData = -4
    case statusUnknownType = -3
    case statusReadingHeader = -2
    case statusIncomplete = -1
    case statusComplete = 0
}

/// An image source that reads from data.
public func CGImageSourceCreateWithData(_ data: CFData, _ options: CFDictionary?) -> CGImageSource? {
    CGImageSource(data: Data(bytes: data.bytes, count: data.length), url: nil, options: options)
}

/// An image source that reads from a file.
public func CGImageSourceCreateWithURL(_ url: CFURL, _ options: CFDictionary?) -> CGImageSource? {
    CGImageSource(data: nil, url: url as URL, options: options)
}

/// The uniform type identifiers of the formats image sources can read.
public func CGImageSourceCopyTypeIdentifiers() -> CFArray {
    NSArray(array: ImageFormat.decodable().map { $0 as NSString })
}

/// The uniform type identifier of the source's container format, or nil when
/// it is not recognised.
public func CGImageSourceGetType(_ isrc: CGImageSource) -> CFString? {
    isrc.summarize().type.map { $0 as NSString }
}

/// The number of images in the source, not counting thumbnails.
public func CGImageSourceGetCount(_ isrc: CGImageSource) -> Int {
    isrc.summarize().count
}

/// How far the source has got with reading its data. Sources read their data
/// whole, so this is complete, or says why the data could not be read.
public func CGImageSourceGetStatus(_ isrc: CGImageSource) -> CGImageSourceStatus {
    isrc.summarize().status
}

/// The properties of the source's container: its file size.
public func CGImageSourceCopyProperties(_ isrc: CGImageSource, _ options: CFDictionary?) -> CFDictionary? {
    guard isrc.summarize().status == .statusComplete, let bytes = isrc.bytes else { return nil }
    let result = NSMutableDictionary()
    result[kCGImagePropertyFileSize] = NSNumber(value: bytes.count)
    return result.copy() as? NSDictionary
}

/// The properties of the image at an index: a dictionary keyed by the
/// `kCGImageProperty…` constants. The shim reports pixel size, resolution,
/// orientation (when the file states one), depth, colour model and alpha.
public func CGImageSourceCopyPropertiesAtIndex(_ isrc: CGImageSource, _ index: Int,
                                               _ options: CFDictionary?) -> CFDictionary? {
    isrc.propertiesOfImage(at: index)
}

/// The image at an index, decoded. Of the options, only
/// `kCGImageSourceSubsampleFactor` changes the result; the caching options
/// do not apply, as every image is decoded in full.
public func CGImageSourceCreateImageAtIndex(_ isrc: CGImageSource, _ index: Int,
                                            _ options: CFDictionary?) -> CGImage? {
    var subsample = ImageIOOptions.int(options, kCGImageSourceSubsampleFactor) ?? 1
    if ![2, 4, 8].contains(subsample) { subsample = 1 }
    return isrc.decode(at: index) { try $0.image(at: index, subsample: subsample) }
}

/// A thumbnail of the image at an index, made as `options` say: from the
/// file's own thumbnail unless `kCGImageSourceCreateThumbnailFromImageAlways`,
/// or `…IfAbsent` and the file has none; no larger than
/// `kCGImageSourceThumbnailMaxPixelSize`; turned upright when
/// `kCGImageSourceCreateThumbnailWithTransform`.
public func CGImageSourceCreateThumbnailAtIndex(_ isrc: CGImageSource, _ index: Int,
                                                _ options: CFDictionary?) -> CGImage? {
    let request = ThumbnailRequest(
        maxPixelSize: ImageIOOptions.int(options, kCGImageSourceThumbnailMaxPixelSize),
        fromImageAlways: ImageIOOptions.bool(options, kCGImageSourceCreateThumbnailFromImageAlways),
        fromImageIfAbsent: ImageIOOptions.bool(options, kCGImageSourceCreateThumbnailFromImageIfAbsent),
        withTransform: ImageIOOptions.bool(options, kCGImageSourceCreateThumbnailWithTransform))
    return isrc.decode(at: index) { try $0.thumbnail(at: index, request) }
}

/// Reading values out of option and property dictionaries, which hold
/// NSNumber or Swift values depending on how they were written.
enum ImageIOOptions {
    static func value(_ dictionary: CFDictionary?, _ key: CFString) -> Any? {
        dictionary?[key] ?? dictionary?[key as String]
    }

    static func bool(_ dictionary: CFDictionary?, _ key: CFString) -> Bool {
        let value = value(dictionary, key)
        if let flag = value as? Bool { return flag }
        return (value as? NSNumber)?.boolValue ?? false
    }

    static func double(_ dictionary: CFDictionary?, _ key: CFString) -> Double? {
        let value = value(dictionary, key)
        if let number = value as? Double { return number }
        if let number = value as? Int { return Double(number) }
        if let number = value as? CGFloat { return Double(number) }
        if let number = value as? Float { return Double(number) }
        if let number = value as? UInt32 { return Double(number) }
        return (value as? NSNumber)?.doubleValue
    }

    static func int(_ dictionary: CFDictionary?, _ key: CFString) -> Int? {
        double(dictionary, key).map { Int($0.rounded()) }
    }
}

// MARK: Image source options

/// Whether the decoded image is cached. The value is a Boolean.
public let kCGImageSourceShouldCache: CFString = "kCGImageSourceShouldCache"
/// Whether decoding and caching happen when the image is created. The value is a Boolean.
public let kCGImageSourceShouldCacheImmediately: CFString = "kCGImageSourceShouldCacheImmediately"
/// Whether an image may be returned with floating-point components. The value is a Boolean.
public let kCGImageSourceShouldAllowFloat: CFString = "kCGImageSourceShouldAllowFloat"
/// The uniform type identifier the data is expected to have. The value is a string.
public let kCGImageSourceTypeIdentifierHint: CFString = "kCGImageSourceTypeIdentifierHint"
/// Whether a thumbnail is made from the full image when the file has none. The value is a Boolean.
public let kCGImageSourceCreateThumbnailFromImageIfAbsent: CFString = "kCGImageSourceCreateThumbnailFromImageIfAbsent"
/// Whether a thumbnail is always made from the full image. The value is a Boolean.
public let kCGImageSourceCreateThumbnailFromImageAlways: CFString = "kCGImageSourceCreateThumbnailFromImageAlways"
/// The largest width or height of a thumbnail, in pixels. The value is a number.
public let kCGImageSourceThumbnailMaxPixelSize: CFString = "kCGImageSourceThumbnailMaxPixelSize"
/// Whether a thumbnail is rotated and scaled as the image's orientation and
/// pixel aspect ratio say. The value is a Boolean.
public let kCGImageSourceCreateThumbnailWithTransform: CFString = "kCGImageSourceCreateThumbnailWithTransform"
/// The factor to shrink the image by while decoding: 2, 4 or 8. The value is a number.
public let kCGImageSourceSubsampleFactor: CFString = "kCGImageSourceSubsampleFactor"

// MARK: Image properties

public let kCGImagePropertyPixelWidth: CFString = "PixelWidth"
public let kCGImagePropertyPixelHeight: CFString = "PixelHeight"
/// The display orientation, as a `CGImagePropertyOrientation` raw value.
public let kCGImagePropertyOrientation: CFString = "Orientation"
public let kCGImagePropertyDPIWidth: CFString = "DPIWidth"
public let kCGImagePropertyDPIHeight: CFString = "DPIHeight"
/// The number of bits in each colour component.
public let kCGImagePropertyDepth: CFString = "Depth"
public let kCGImagePropertyColorModel: CFString = "ColorModel"
public let kCGImagePropertyHasAlpha: CFString = "HasAlpha"
public let kCGImagePropertyProfileName: CFString = "ProfileName"
public let kCGImagePropertyFileSize: CFString = "FileSize"

public let kCGImagePropertyColorModelRGB: CFString = "RGB"
public let kCGImagePropertyColorModelGray: CFString = "Gray"
public let kCGImagePropertyColorModelCMYK: CFString = "CMYK"
public let kCGImagePropertyColorModelLab: CFString = "Lab"

/// How an image must be turned to be shown upright. The names say where the
/// image's row 0 and column 0 are.
public enum CGImagePropertyOrientation: UInt32, Sendable {
    case up = 1
    case upMirrored = 2
    case down = 3
    case downMirrored = 4
    case leftMirrored = 5
    case right = 6
    case rightMirrored = 7
    case left = 8
}

// MARK: Image destinations

/// A writer of images to data or to a file.
public final class CGImageDestination {
    /// The data that receives the encoded bytes, when writing to data.
    let data: NSMutableData?
    /// The file to write, when writing to a URL.
    let url: URL?
    let type: String
    let format: ImageFormat
    let capacity: Int
    let options: CFDictionary?
    /// The images added so far, with the properties given for each.
    var images: [(image: CGImage, properties: CFDictionary?)] = []
    var properties: CFDictionary?
    var finalized = false

    init(data: NSMutableData?, url: URL?, type: String, format: ImageFormat, capacity: Int, options: CFDictionary?) {
        self.data = data
        self.url = url
        self.type = type
        self.format = format
        self.capacity = capacity
        self.options = options
    }

    /// What to write with an image: its own properties over the destination's.
    func item(_ image: CGImage, _ imageProperties: CFDictionary?) -> ImageEncodeItem {
        func double(_ key: CFString) -> Double? {
            ImageIOOptions.double(imageProperties, key) ?? ImageIOOptions.double(properties, key)
        }
        let background = ImageIOOptions.value(imageProperties, kCGImageDestinationBackgroundColor)
            ?? ImageIOOptions.value(properties, kCGImageDestinationBackgroundColor)
        return ImageEncodeItem(image: image, quality: double(kCGImageDestinationLossyCompressionQuality),
                               dpiX: double(kCGImagePropertyDPIWidth), dpiY: double(kCGImagePropertyDPIHeight),
                               orientation: double(kCGImagePropertyOrientation).map { Int($0) },
                               background: background.flatMap { $0 as? CGColor })
    }
}

/// An image destination that writes `count` images of the format `type`, a
/// uniform type identifier, into `data`. Nil when `count` is not positive or
/// the machine cannot write the format. Apple's `data` is a CFMutableData.
public func CGImageDestinationCreateWithData(_ data: NSMutableData, _ type: CFString, _ count: Int,
                                             _ options: CFDictionary?) -> CGImageDestination? {
    guard count > 0, let format = ImageFormat.named(type as String), format.canEncode else { return nil }
    return CGImageDestination(data: data, url: nil, type: type as String, format: format, capacity: count,
                              options: options)
}

/// An image destination that writes `count` images of the format `type`, a
/// uniform type identifier, to a file. Nil when `count` is not positive or
/// the machine cannot write the format.
public func CGImageDestinationCreateWithURL(_ url: CFURL, _ type: CFString, _ count: Int,
                                            _ options: CFDictionary?) -> CGImageDestination? {
    guard count > 0, let format = ImageFormat.named(type as String), format.canEncode else { return nil }
    return CGImageDestination(data: nil, url: url as URL, type: type as String, format: format, capacity: count,
                              options: options)
}

/// The uniform type identifiers of the formats image destinations can write.
public func CGImageDestinationCopyTypeIdentifiers() -> CFArray {
    NSArray(array: ImageFormat.encodable().map { $0 as NSString })
}

/// Sets properties that apply to every image in the destination. An image's
/// own properties take precedence.
public func CGImageDestinationSetProperties(_ idst: CGImageDestination, _ properties: CFDictionary?) {
    idst.properties = properties
}

/// Adds an image to the destination. Nothing is written until the destination
/// is finalized. Images beyond the count the destination was made for are
/// not added, as on Apple's platforms.
public func CGImageDestinationAddImage(_ idst: CGImageDestination, _ image: CGImage, _ properties: CFDictionary?) {
    guard !idst.finalized, idst.images.count < idst.capacity else { return }
    idst.images.append((image, properties))
}

/// Adds the image at an index of a source to the destination, with the
/// source's resolution and orientation unless `properties` gives others.
public func CGImageDestinationAddImageFromSource(_ idst: CGImageDestination, _ isrc: CGImageSource, _ index: Int,
                                                 _ properties: CFDictionary?) {
    guard let image = CGImageSourceCreateImageAtIndex(isrc, index, nil) else { return }
    let merged = NSMutableDictionary()
    if let source = CGImageSourceCopyPropertiesAtIndex(isrc, index, nil) {
        for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight, kCGImagePropertyOrientation] {
            if let value = source[key] { merged[key] = value }
        }
    }
    if let properties {
        for (key, value) in properties {
            if let key = key as? NSString {
                merged[key] = value
            } else if let key = key as? String {
                merged[key as NSString] = value
            }
        }
    }
    CGImageDestinationAddImage(idst, image, merged)
}

/// Encodes the added images and writes them out. Returns whether that
/// succeeded: false when fewer images were added than the destination was
/// made for, when it was finalized before, or when encoding or writing fails.
public func CGImageDestinationFinalize(_ idst: CGImageDestination) -> Bool {
    guard !idst.finalized, idst.images.count == idst.capacity else { return false }
    idst.finalized = true
    let items = idst.images.map { idst.item($0.image, $0.properties) }
    guard let encoded = try? ImageEncoder.encode(items, as: idst.format) else { return false }
    if let data = idst.data {
        data.append(encoded)
        return true
    }
    guard let url = idst.url else { return false }
    do {
        try encoded.write(to: url)
        return true
    } catch {
        return false
    }
}

// MARK: Image destination options

/// The quality of lossy compression, from 0 (smallest) to 1 (lossless where
/// the format allows). The value is a number.
public let kCGImageDestinationLossyCompressionQuality: CFString = "kCGImageDestinationLossyCompressionQuality"
/// The colour to composite a transparent image over when the format has no alpha. The value is a CGColor.
public let kCGImageDestinationBackgroundColor: CFString = "kCGImageDestinationBackgroundColor"
