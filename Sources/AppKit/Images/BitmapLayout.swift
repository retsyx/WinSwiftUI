import ShimSupport

// How an NSBitmapImageRep's samples lie in memory, and the moves between that
// and the layouts Core Graphics describes.
//
// A bitmap is one plane of meshed samples (every sample of a pixel together)
// or one plane per sample (planar). Samples are 8 or 16 bits. Within a pixel
// the colour samples come in their standard order (red, green, blue; or
// white), with alpha before them when the format says `alphaFirst` and after
// them otherwise. In a planar bitmap the planes follow the same order. Apple
// documents the meshed order; for planes it is silent, and this shim puts the
// alpha plane where `alphaFirst` puts the alpha sample.
//
// Sixteen-bit samples are in the processor's byte order, little-endian on
// every Windows target, unless the format says `sixteenBitBigEndian`.

/// The layout of a bitmap's samples.
struct _NSBitmapLayout: Equatable {
    enum ColorModel: Equatable { case rgb, gray }

    var width: Int
    var height: Int
    /// 8 or 16.
    var bitsPerSample: Int
    /// Colour samples plus alpha: 1 to 4.
    var samplesPerPixel: Int
    var hasAlpha: Bool
    var isPlanar: Bool
    /// For meshed data, at least `samplesPerPixel × bitsPerSample`; the bits
    /// after the samples are padding. For planar data, `bitsPerSample`.
    var bitsPerPixel: Int
    /// The bytes from one row to the next, in each plane.
    var bytesPerRow: Int
    var format: NSBitmapImageRep.Format
    var model: ColorModel

    var planeCount: Int { isPlanar ? samplesPerPixel : 1 }
    var bytesPerPlane: Int { bytesPerRow * height }
    var bytesPerSample: Int { bitsPerSample / 8 }
    var colorSamples: Int { samplesPerPixel - (hasAlpha ? 1 : 0) }
    var alphaFirst: Bool { hasAlpha && format.contains(.alphaFirst) }
    /// The index of the alpha sample in a pixel, when there is one.
    var alphaIndex: Int? { hasAlpha ? (alphaFirst ? 0 : samplesPerPixel - 1) : nil }
    /// The index of the first colour sample.
    var firstColorIndex: Int { alphaFirst ? 1 : 0 }
    var isPremultiplied: Bool { hasAlpha && !format.contains(.alphaNonpremultiplied) }
    var isBigEndian: Bool { bitsPerSample == 16 && format.contains(.sixteenBitBigEndian) }
    /// The largest sample value.
    var maximum: Double { bitsPerSample == 16 ? 65535 : 255 }

    /// Where sample `sample` of the pixel at column `x`, row `y` (row 0 is
    /// the top) is: its plane and its byte offset in the plane.
    @inline(__always)
    func location(x: Int, y: Int, sample: Int) -> (plane: Int, offset: Int) {
        if isPlanar { return (sample, y * bytesPerRow + x * bytesPerSample) }
        return (0, y * bytesPerRow + x * (bitsPerPixel / 8) + sample * bytesPerSample)
    }

    /// The raw value of a sample.
    @inline(__always)
    func read(_ planes: [UnsafeMutablePointer<UInt8>], x: Int, y: Int, sample: Int) -> Int {
        let (plane, offset) = location(x: x, y: y, sample: sample)
        let base = planes[plane] + offset
        guard bitsPerSample == 16 else { return Int(base.pointee) }
        let raw = UnsafeRawPointer(base).loadUnaligned(as: UInt16.self)
        return Int(isBigEndian ? UInt16(bigEndian: raw) : UInt16(littleEndian: raw))
    }

    @inline(__always)
    func write(_ planes: [UnsafeMutablePointer<UInt8>], x: Int, y: Int, sample: Int, value: Int) {
        let (plane, offset) = location(x: x, y: y, sample: sample)
        let base = planes[plane] + offset
        guard bitsPerSample == 16 else {
            base.pointee = UInt8(clamping: value)
            return
        }
        let raw = UInt16(clamping: value)
        UnsafeMutableRawPointer(base).storeBytes(of: isBigEndian ? raw.bigEndian : raw.littleEndian, as: UInt16.self)
    }

    // MARK: To and from Core Graphics descriptions

    /// The Core Graphics description of this layout, when Core Graphics can
    /// read the memory as it is: meshed, with any padding after the samples
    /// only when there is no alpha and it is one sample wide.
    var cgDescription: (bitmapInfo: CGBitmapInfo, bitsPerComponent: Int)? {
        guard !isPlanar else { return nil }
        let tight = samplesPerPixel * bitsPerSample
        let alphaInfo: CGImageAlphaInfo
        if hasAlpha {
            guard bitsPerPixel == tight else { return nil }
            switch (alphaFirst, isPremultiplied) {
            case (true, true): alphaInfo = .premultipliedFirst
            case (true, false): alphaInfo = .first
            case (false, true): alphaInfo = .premultipliedLast
            case (false, false): alphaInfo = .last
            }
        } else if bitsPerPixel == tight {
            alphaInfo = .none
        } else if bitsPerPixel == tight + bitsPerSample {
            alphaInfo = .noneSkipLast
        } else {
            return nil
        }
        var info = alphaInfo.rawValue
        if bitsPerSample == 16 {
            info |= isBigEndian ? CGBitmapInfo.byteOrder16Big.rawValue : CGBitmapInfo.byteOrder16Little.rawValue
        }
        return (CGBitmapInfo(rawValue: info), bitsPerSample)
    }

    /// This layout with its samples meshed and no padding beyond what Core
    /// Graphics can describe: what a planar or padded bitmap is copied into
    /// for Core Graphics.
    var meshed: _NSBitmapLayout {
        var result = self
        result.isPlanar = false
        result.bitsPerPixel = samplesPerPixel * bitsPerSample
        result.bytesPerRow = width * result.bitsPerPixel / 8
        return result
    }

    /// Copies every sample from memory in `source`'s layout to memory in this
    /// one. The two have the same size, samples and sample width.
    func copySamples(from sourcePlanes: [UnsafeMutablePointer<UInt8>], layout source: _NSBitmapLayout,
                     to targetPlanes: [UnsafeMutablePointer<UInt8>]) {
        let sampleBytes = bytesPerSample
        for y in 0..<height {
            for x in 0..<width {
                for sample in 0..<samplesPerPixel {
                    let from = source.location(x: x, y: y, sample: sample)
                    let to = location(x: x, y: y, sample: sample)
                    // The same width and byte order: the bytes move as they are.
                    (targetPlanes[to.plane] + to.offset).update(from: sourcePlanes[from.plane] + from.offset,
                                                                count: sampleBytes)
                }
            }
        }
    }

    /// The layout an NSBitmapImageRep takes for a `CGImage`, and the 8-bit
    /// pixel layout to convert the image's pixels to when the rep cannot
    /// hold them as they are (nil when it can).
    ///
    /// Held as they are: 8-bit and 16-bit RGB or grey, alpha first, last or
    /// none, premultiplied or not, with no byte swapping beyond 16-bit
    /// samples in either order and no decode array. RGB with an unused byte
    /// after the colour is held as three samples in 32 bits, as AppKit holds
    /// it. Anything else (BGRA and other swapped orders, an unused byte
    /// first, alpha alone, float or wider samples) is converted to 8 bits:
    /// RGB(A) or grey(A), keeping whether alpha is premultiplied.
    static func forImage(_ image: CGImage) -> (layout: _NSBitmapLayout, conversion: PixelLayout?) {
        let width = image.width, height = image.height
        let order = image.byteOrderInfo
        let alpha = image.alphaInfo
        let spaceModel = image.colorSpace?.model
        let bits = image.bitsPerComponent
        let float = image.bitmapInfo.contains(.floatComponents)
        let model: ColorModel? = spaceModel == .rgb ? .rgb : spaceModel == .monochrome ? .gray : nil
        if let model, !float, (bits == 8 || bits == 16), image.storedLayoutIsPlain, alpha != .alphaOnly,
           alpha != .noneSkipFirst {
            let orderFits = bits == 8 ? (order == .orderDefault || order == .order32Big)
                                      : (order == .orderDefault || order == .order16Big || order == .order16Little)
            let colors = model == .rgb ? 3 : 1
            let hasAlpha = alpha != .none && alpha != .noneSkipLast
            let samples = colors + (hasAlpha ? 1 : 0)
            let pixelBits = alpha == .noneSkipLast ? (samples + 1) * bits : samples * bits
            if orderFits, image.bitsPerPixel == pixelBits {
                var format: NSBitmapImageRep.Format = []
                if alpha == .premultipliedFirst || alpha == .first { format.insert(.alphaFirst) }
                if alpha == .first || alpha == .last { format.insert(.alphaNonpremultiplied) }
                if bits == 16 { format.insert(order == .order16Little ? .sixteenBitLittleEndian : .sixteenBitBigEndian) }
                let layout = _NSBitmapLayout(width: width, height: height, bitsPerSample: bits, samplesPerPixel: samples,
                                             hasAlpha: hasAlpha, isPlanar: false, bitsPerPixel: pixelBits,
                                             bytesPerRow: image.bytesPerRow, format: format, model: model)
                return (layout, nil)
            }
        }
        // Converted to 8 bits a sample.
        let readable = image.readableLayout
        let gray = readable.model == .gray
        let conversion: PixelLayout
        var format: NSBitmapImageRep.Format = []
        switch (gray, readable.alpha) {
        case (true, .none): conversion = .gray
        case (true, let kind):
            conversion = PixelLayout(model: .gray, bytesPerPixel: 2, red: 0, green: 0, blue: 0, alpha: kind, alphaOffset: 1)
            if kind == .straight { format.insert(.alphaNonpremultiplied) }
        case (false, .none): conversion = .rgbx
        case (false, .straight):
            conversion = .rgba
            format.insert(.alphaNonpremultiplied)
        case (false, .premultiplied): conversion = .prgba
        }
        let samples = conversion.bytesPerPixel == 4 && !conversion.hasAlpha ? 3 : conversion.bytesPerPixel
        let layout = _NSBitmapLayout(width: width, height: height, bitsPerSample: 8, samplesPerPixel: samples,
                                     hasAlpha: conversion.hasAlpha, isPlanar: false,
                                     bitsPerPixel: conversion.bytesPerPixel * 8,
                                     bytesPerRow: width * conversion.bytesPerPixel, format: format,
                                     model: gray ? .gray : .rgb)
        return (layout, conversion)
    }
}

extension CGImage {
    /// Whether the stored values are the pixels' values: no decode array
    /// other than the identity.
    var storedLayoutIsPlain: Bool {
        guard let decode = decodeArray else { return true }
        return stride(from: 0, to: decode.count - 1, by: 2).allSatisfy { decode[$0] == 0 && decode[$0 + 1] == 1 }
    }
}
