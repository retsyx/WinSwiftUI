import ShimSupport
import WSUImageIO

/// Reading and writing image files for AppKit's images, through ImageIO.
enum _NSImageCoding {
    struct Decoded {
        var image: CGImage
        /// In points: the pixel size at the file's resolution.
        var size: NSSize
    }

    /// The images in `data`: every one of a TIFF or icon file when
    /// `allImages`, whose images are versions of one picture, else the
    /// first. Nil when the data is no image ImageIO reads.
    static func decode(_ data: Data, allImages: Bool) -> [Decoded]? {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as NSData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        let type = CGImageSourceGetType(source).map { $0 as String }
        let several = allImages && (type == "public.tiff" || type == "com.microsoft.ico")
        var result: [Decoded] = []
        for index in 0..<(several ? count : 1) {
            guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil)
            func dpi(_ key: CFString) -> CGFloat {
                let value = (properties?[key] as? NSNumber)?.doubleValue ?? 72
                return value > 0 ? CGFloat(value) : 72
            }
            let size = NSSize(width: CGFloat(image.width) * 72 / dpi(kCGImagePropertyDPIWidth),
                              height: CGFloat(image.height) * 72 / dpi(kCGImagePropertyDPIHeight))
            result.append(Decoded(image: image, size: size))
        }
        return result.isEmpty ? nil : result
    }

    /// The uniform type identifier ImageIO writes a file type as.
    static func typeIdentifier(_ type: NSBitmapImageRep.FileType) -> String {
        switch type {
        case .tiff: return "public.tiff"
        case .bmp: return "com.microsoft.bmp"
        case .gif: return "com.compuserve.gif"
        case .jpeg: return "public.jpeg"
        case .png: return "public.png"
        case .jpeg2000: return "public.jpeg-2000"
        }
    }

    /// The bitmaps encoded as one file, each at its own resolution. Nil when
    /// the format cannot be written here or encoding fails.
    static func encode(_ bitmaps: [NSBitmapImageRep], as type: NSBitmapImageRep.FileType,
                       properties: [NSBitmapImageRep.PropertyKey: Any]) -> Data? {
        let options = destinationProperties(properties, type: type)
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, typeIdentifier(type) as NSString,
                                                                 bitmaps.count, nil) else { return nil }
        for bitmap in bitmaps {
            guard let image = bitmap.cgImage else { return nil }
            let imageProperties = NSMutableDictionary(dictionary: options)
            // The resolution that makes the pixels the rep's size in points.
            if bitmap.size.width > 0, bitmap.size.height > 0 {
                imageProperties[kCGImagePropertyDPIWidth] = NSNumber(value: Double(72 * CGFloat(image.width) / bitmap.size.width))
                imageProperties[kCGImagePropertyDPIHeight] = NSNumber(value: Double(72 * CGFloat(image.height) / bitmap.size.height))
            }
            CGImageDestinationAddImage(destination, image, imageProperties)
        }
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// AppKit's encoding properties as ImageIO's. A property that changes
    /// the file in a way ImageIO here cannot write traps; one that does not
    /// apply to the format is ignored, as AppKit ignores it.
    private static func destinationProperties(_ properties: [NSBitmapImageRep.PropertyKey: Any],
                                              type: NSBitmapImageRep.FileType) -> NSDictionary {
        let result = NSMutableDictionary()
        for (key, value) in properties {
            switch key {
            case .compressionFactor:
                // Only JPEG (and JPEG 2000) take a quality.
                guard type == .jpeg || type == .jpeg2000 else { continue }
                if let number = _number(value) { result[kCGImageDestinationLossyCompressionQuality] = NSNumber(value: number) }
            case .fallbackBackgroundColor:
                guard let color = value as? NSColor else { continue }
                result[kCGImageDestinationBackgroundColor] = color.cgColor
            case .interlaced:
                if type == .png, _number(value).map({ $0 != 0 }) ?? false {
                    unimplemented("writing an interlaced PNG: ImageIO here writes PNG without interlacing")
                }
            case .progressive:
                if type == .jpeg, _number(value).map({ $0 != 0 }) ?? false {
                    unimplemented("writing a progressive JPEG: ImageIO here writes baseline JPEG")
                }
            case .compressionMethod:
                if type == .tiff { unimplemented("choosing the compression of a TIFF file") }
            case .gamma:
                if type == .png { unimplemented("writing a PNG gamma value") }
            case .colorSyncProfileData:
                unimplemented("writing a colour profile into an image file")
            case .exifData:
                unimplemented("writing EXIF data into an image file")
            case .ditherTransparency, .rgbColorTable, .loopCount, .currentFrameDuration, .frameCount, .currentFrame:
                if type == .gif { unimplemented("GIF palette, dithering and animation properties") }
            default:
                unimplemented("an NSBitmapImageRep encoding property this shim does not know")
            }
        }
        return result
    }

    private static func _number(_ value: Any) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let number = value as? Double { return number }
        if let number = value as? CGFloat { return Double(number) }
        if let number = value as? Float { return Double(number) }
        if let number = value as? Int { return Double(number) }
        if let flag = value as? Bool { return flag ? 1 : 0 }
        return nil
    }
}
