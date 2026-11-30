// WSUImageIO: stands in for Apple's ImageIO.
//
// Image sources read image files and image destinations write them. Creating
// either object only records what it was given. Everything that decodes or
// encodes traps with its name until the codec backend exists (DESIGN.md
// section 6.5: Windows Imaging Component).
//
// Keys are CFString and option dictionaries CFDictionary, which
// WSUCoreFoundation aliases to NSString and NSDictionary. A dictionary
// literal keyed by these constants casts with `as CFDictionary`.
// Owner: work package 1.5B.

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

    init(data: Data?, url: URL?, options: CFDictionary?) {
        self.data = data
        self.url = url
        self.options = options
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
    unimplemented()
}

/// The uniform type identifier of the source's container format, or nil when
/// it is not recognised.
public func CGImageSourceGetType(_ isrc: CGImageSource) -> CFString? {
    unimplemented()
}

/// The number of images in the source, not counting thumbnails.
public func CGImageSourceGetCount(_ isrc: CGImageSource) -> Int {
    unimplemented()
}

/// How far the source has got with reading its data.
public func CGImageSourceGetStatus(_ isrc: CGImageSource) -> CGImageSourceStatus {
    unimplemented()
}

/// The properties of the source's container.
public func CGImageSourceCopyProperties(_ isrc: CGImageSource, _ options: CFDictionary?) -> CFDictionary? {
    unimplemented()
}

/// The properties of the image at an index: a dictionary keyed by the
/// `kCGImageProperty…` constants.
public func CGImageSourceCopyPropertiesAtIndex(_ isrc: CGImageSource, _ index: Int,
                                               _ options: CFDictionary?) -> CFDictionary? {
    unimplemented()
}

/// The image at an index, decoded.
public func CGImageSourceCreateImageAtIndex(_ isrc: CGImageSource, _ index: Int,
                                            _ options: CFDictionary?) -> CGImage? {
    unimplemented()
}

/// A thumbnail of the image at an index, made as `options` say.
public func CGImageSourceCreateThumbnailAtIndex(_ isrc: CGImageSource, _ index: Int,
                                                _ options: CFDictionary?) -> CGImage? {
    unimplemented()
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
    let capacity: Int
    let options: CFDictionary?
    /// The images added so far, with the properties given for each.
    var images: [(image: CGImage, properties: CFDictionary?)] = []
    var properties: CFDictionary?

    init(data: NSMutableData?, url: URL?, type: String, capacity: Int, options: CFDictionary?) {
        self.data = data
        self.url = url
        self.type = type
        self.capacity = capacity
        self.options = options
    }
}

/// An image destination that writes `count` images of the format `type`, a
/// uniform type identifier, into `data`. Apple's `data` is a CFMutableData.
public func CGImageDestinationCreateWithData(_ data: NSMutableData, _ type: CFString, _ count: Int,
                                             _ options: CFDictionary?) -> CGImageDestination? {
    guard count > 0 else { return nil }
    return CGImageDestination(data: data, url: nil, type: type as String, capacity: count, options: options)
}

/// An image destination that writes `count` images of the format `type`, a
/// uniform type identifier, to a file.
public func CGImageDestinationCreateWithURL(_ url: CFURL, _ type: CFString, _ count: Int,
                                            _ options: CFDictionary?) -> CGImageDestination? {
    guard count > 0 else { return nil }
    return CGImageDestination(data: nil, url: url as URL, type: type as String, capacity: count, options: options)
}

/// The uniform type identifiers of the formats image destinations can write.
public func CGImageDestinationCopyTypeIdentifiers() -> CFArray {
    unimplemented()
}

/// Sets properties that apply to every image in the destination.
public func CGImageDestinationSetProperties(_ idst: CGImageDestination, _ properties: CFDictionary?) {
    idst.properties = properties
}

/// Adds an image to the destination. Nothing is written until the destination
/// is finalized.
public func CGImageDestinationAddImage(_ idst: CGImageDestination, _ image: CGImage, _ properties: CFDictionary?) {
    idst.images.append((image, properties))
}

/// Adds the image at an index of a source to the destination.
public func CGImageDestinationAddImageFromSource(_ idst: CGImageDestination, _ isrc: CGImageSource, _ index: Int,
                                                 _ properties: CFDictionary?) {
    unimplemented()
}

/// Encodes the added images and writes them out. Returns whether that succeeded.
public func CGImageDestinationFinalize(_ idst: CGImageDestination) -> Bool {
    unimplemented()
}

// MARK: Image destination options

/// The quality of lossy compression, from 0 (smallest) to 1 (lossless where
/// the format allows). The value is a number.
public let kCGImageDestinationLossyCompressionQuality: CFString = "kCGImageDestinationLossyCompressionQuality"
/// The colour to composite a transparent image over when the format has no alpha. The value is a CGColor.
public let kCGImageDestinationBackgroundColor: CFString = "kCGImageDestinationBackgroundColor"
