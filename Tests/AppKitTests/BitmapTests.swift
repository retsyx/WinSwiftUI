@testable import WSUAppKit
import WSUPlatform
import XCTest

// AppKit's bitmaps: NSBitmapImageRep's layouts, pixels, encodings and memory
// rule; NSImage's representations, encodings and lockFocus; drawing into a
// bitmap through NSGraphicsContext. None of these needs a platform.

/// A colour as 8-bit sRGB components with straight alpha, for exact comparisons.
private func bytes(_ color: NSColor?) -> [Int] {
    guard let color = color?.usingColorSpace(.sRGB) else { return [] }
    return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
        .map { Int(($0 * 255).rounded()) }
}

private func pixel(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> [Int] { bytes(rep.colorAt(x: x, y: y)) }

/// Every pixel of an image as straight RGBA bytes, top row first.
private func straightRGBA(_ image: CGImage) -> [[Int]] {
    let pixels = image.pixels(in: .rgba)
    return stride(from: 0, to: pixels.count, by: 4).map { Array(pixels[$0..<($0 + 4)]).map(Int.init) }
}

/// A 4 by 3 straight-alpha RGBA bitmap with a different colour in every
/// pixel; opaque unless `alpha` is given.
private func sampleBitmap(alpha: [Int]? = nil) throws -> NSBitmapImageRep {
    let rep = try XCTUnwrap(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 3, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bitmapFormat: .alphaNonpremultiplied, bytesPerRow: 0,
        bitsPerPixel: 0))
    let data = try XCTUnwrap(rep.bitmapData)
    for y in 0..<3 {
        for x in 0..<4 {
            let index = y * 4 + x
            let offset = y * rep.bytesPerRow + x * 4
            data[offset] = UInt8(20 * index)
            data[offset + 1] = UInt8(255 - 17 * index)
            data[offset + 2] = UInt8((60 + 40 * index) % 256)
            data[offset + 3] = UInt8(alpha?[index] ?? 255)
        }
    }
    return rep
}

private func expectedSample(_ index: Int, alpha: [Int]? = nil) -> [Int] {
    [20 * index, 255 - 17 * index, (60 + 40 * index) % 256, alpha?[index] ?? 255]
}

final class BitmapTests: XCTestCase {
    func testRetaggingKeepsThePixelsInAnotherColourSpace() throws {
        let rep = try sampleBitmap()
        let retagged = try XCTUnwrap(rep.retagging(with: .sRGB))
        XCTAssertEqual(retagged.colorSpace, .sRGB)
        XCTAssertEqual(retagged.pixelsWide, 4)
        XCTAssertEqual(retagged.size, rep.size)
        let bytes = try XCTUnwrap(retagged.bitmapData), original = try XCTUnwrap(rep.bitmapData)
        XCTAssertEqual(Array(UnsafeBufferPointer(start: bytes, count: 3 * retagged.bytesPerRow)),
                       Array(UnsafeBufferPointer(start: original, count: 3 * rep.bytesPerRow)), "the samples are not converted")
        bytes[0] = 1
        XCTAssertNotEqual(original[0], 1, "a copy")
        XCTAssertNil(rep.retagging(with: .genericGray), "another model")
    }

    // MARK: Encodings

    func testLosslessEncodingsRoundTripEveryPixelExactly() throws {
        let rep = try sampleBitmap()
        for type in [NSBitmapImageRep.FileType.png, .tiff, .bmp, .gif] {
            let data = try XCTUnwrap(rep.representation(using: type, properties: [:]), "\(type)")
            let decoded = try XCTUnwrap(NSBitmapImageRep(data: data), "\(type)")
            XCTAssertEqual(decoded.pixelsWide, 4, "\(type)")
            XCTAssertEqual(decoded.pixelsHigh, 3, "\(type)")
            for y in 0..<3 {
                for x in 0..<4 {
                    XCTAssertEqual(pixel(decoded, x, y), expectedSample(y * 4 + x), "\(type) at \(x), \(y)")
                }
            }
        }
    }

    func testPNGAndTIFFKeepStraightAlphaExactly() throws {
        let alpha = [255, 0, 128, 64, 1, 254, 200, 100, 30, 255, 0, 77]
        let rep = try sampleBitmap(alpha: alpha)
        for type in [NSBitmapImageRep.FileType.png, .tiff] {
            let decoded = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(rep.representation(using: type, properties: [:]))))
            XCTAssertTrue(decoded.hasAlpha, "\(type)")
            XCTAssertTrue(decoded.bitmapFormat.contains(.alphaNonpremultiplied), "\(type)")
            for index in 0..<12 {
                let x = index % 4, y = index / 4
                // Straight alpha keeps a pixel's colour even where it is transparent.
                XCTAssertEqual(pixel(decoded, x, y), expectedSample(index, alpha: alpha), "\(type) pixel \(index)")
            }
        }
    }

    func testJPEGIsCloseAndItsCompressionFactorIsHonoured() throws {
        // A smooth 64 by 64 gradient: JPEG keeps it close.
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for y in 0..<64 {
            for x in 0..<64 {
                rep.setColor(NSColor(deviceRed: CGFloat(x) / 63, green: CGFloat(y) / 63, blue: 0.5, alpha: 1), atX: x, y: y)
            }
        }
        let best = try XCTUnwrap(rep.representation(using: .jpeg, properties: [.compressionFactor: 1.0]))
        let worst = try XCTUnwrap(rep.representation(using: .jpeg, properties: [.compressionFactor: 0.0]))
        XCTAssertGreaterThan(best.count, worst.count)
        let decoded = try XCTUnwrap(NSBitmapImageRep(data: best))
        XCTAssertFalse(decoded.hasAlpha)
        for (x, y) in [(0, 0), (63, 0), (0, 63), (31, 31), (63, 63)] {
            let got = pixel(decoded, x, y), want = pixel(rep, x, y)
            for channel in 0..<3 { XCTAssertEqual(got[channel], want[channel], accuracy: 6, "pixel \(x), \(y)") }
        }
        // JPEG 2000 has no encoder on Windows.
        XCTAssertNil(rep.representation(using: .jpeg2000, properties: [:]))
    }

    func testTheResolutionIsWrittenAndReadBack() throws {
        let rep = try sampleBitmap()
        rep.size = NSSize(width: 2, height: 1.5)
        let decoded = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(rep.representation(using: .png, properties: [:]))))
        XCTAssertEqual(decoded.pixelsWide, 4)
        XCTAssertEqual(decoded.size.width, 2, accuracy: 0.01)
        XCTAssertEqual(decoded.size.height, 1.5, accuracy: 0.01)
        let image = try XCTUnwrap(NSImage(data: XCTUnwrap(rep.tiffRepresentation)))
        XCTAssertEqual(image.size.width, 2, accuracy: 0.01)
        XCTAssertEqual(image.representations.count, 1)
        XCTAssertNil(NSBitmapImageRep(data: Data([1, 2, 3, 4])))
    }

    func testAFileThatStatesNoResolutionIsSeventyTwoPixelsAnInch() throws {
        // The headless platform writes PNGs with no resolution chunk.
        var png = Data()
        try onMainActor {
            let image = try XCTUnwrap(HeadlessPlatform().makeImage(
                pixels: Data(repeating: 255, count: 4 * 6 * 4), width: 4, height: 6, bytesPerRow: 16,
                format: .rgba8Premultiplied, scale: 1))
            png = try XCTUnwrap(image.encoded(as: "public.png", quality: 1))
        }
        let decoded = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertEqual(decoded.pixelsWide, 4)
        XCTAssertEqual(decoded.size, NSSize(width: 4, height: 6))
        XCTAssertEqual(try XCTUnwrap(NSImage(data: png)).size, NSSize(width: 4, height: 6))
    }

    // MARK: Layouts

    /// One layout of `bitmapDataPlanes`, its pixels written through
    /// `bitmapData` and read back through `colorAt`, `cgImage` and PNG.
    private func checkLayout(bitsPerSample bps: Int, gray: Bool, alpha: Bool, alphaFirst: Bool, premultiplied: Bool,
                             planar: Bool, bigEndian: Bool = false, padding: Int = 0,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let label = "\(bps)-bit \(gray ? "grey" : "RGB")\(alpha ? (alphaFirst ? " alpha first" : " alpha last") : "")"
            + "\(alpha && !premultiplied ? " straight" : "")\(planar ? " planar" : "")\(bigEndian ? " big-endian" : "")"
            + "\(padding > 0 ? " padded" : "")"
        let colors = gray ? 1 : 3
        let spp = colors + (alpha ? 1 : 0)
        var format: NSBitmapImageRep.Format = []
        if alpha && alphaFirst { format.insert(.alphaFirst) }
        if alpha && !premultiplied { format.insert(.alphaNonpremultiplied) }
        if bigEndian { format.insert(.sixteenBitBigEndian) }
        let width = 3, height = 2
        let pixelBits = planar ? 0 : spp * bps + padding
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: bps, samplesPerPixel: spp,
            hasAlpha: alpha, isPlanar: planar, colorSpaceName: gray ? .deviceWhite : .deviceRGB, bitmapFormat: format,
            bytesPerRow: 0, bitsPerPixel: pixelBits), label, file: file, line: line)
        XCTAssertEqual(rep.samplesPerPixel, spp, label, file: file, line: line)
        XCTAssertEqual(rep.isPlanar, planar, label, file: file, line: line)
        XCTAssertEqual(rep.bitsPerPixel, planar ? bps : spp * bps + padding, label, file: file, line: line)
        XCTAssertEqual(rep.numberOfPlanes, planar ? spp : 1, label, file: file, line: line)

        var planes = [UnsafeMutablePointer<UInt8>?](repeating: nil, count: 5)
        rep.getBitmapDataPlanes(&planes)
        XCTAssertEqual(rep.bitmapData, planes[0], label, file: file, line: line)
        let maximum = bps == 16 ? 65535 : 255
        // The straight colour and alpha of each pixel, from 0 to 1.
        func straight(_ x: Int, _ y: Int) -> (colors: [Double], alpha: Double) {
            let index = y * width + x
            let a = alpha ? [1.0, 0.5, 0.25, 0.75, 0, 0.6][index] : 1
            let c = (0..<colors).map { channel in Double((index * 3 + channel * 5) % 8) / 7 }
            return (c, a)
        }
        // Writes every sample through the memory.
        for y in 0..<height {
            for x in 0..<width {
                let (c, a) = straight(x, y)
                var samples = c.map { premultiplied && alpha ? $0 * a : $0 }
                if alpha { if alphaFirst { samples.insert(a, at: 0) } else { samples.append(a) } }
                for (sample, value) in samples.enumerated() {
                    let raw = Int((value * Double(maximum)).rounded())
                    let plane = planar ? planes[sample]! : planes[0]!
                    let offset = planar ? y * rep.bytesPerRow + x * bps / 8
                                        : y * rep.bytesPerRow + x * rep.bitsPerPixel / 8 + sample * bps / 8
                    if bps == 8 {
                        plane[offset] = UInt8(raw)
                    } else {
                        let bytes = bigEndian ? [UInt8(raw >> 8), UInt8(raw & 0xFF)] : [UInt8(raw & 0xFF), UInt8(raw >> 8)]
                        plane[offset] = bytes[0]
                        plane[offset + 1] = bytes[1]
                    }
                }
            }
        }
        // Read back three ways.
        let image = try XCTUnwrap(rep.cgImage, label, file: file, line: line)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]), label, file: file, line: line)
        let decoded = try XCTUnwrap(NSBitmapImageRep(data: png), label, file: file, line: line)
        let imagePixels = straightRGBA(image)
        for y in 0..<height {
            for x in 0..<width {
                let (c, a) = straight(x, y)
                let rgb = gray ? [c[0], c[0], c[0]] : c
                // A premultiplied transparent pixel has no colour left; a straight one keeps it.
                let want = (a == 0 && premultiplied ? [0, 0, 0] : rgb.map { Int(($0 * 255).rounded()) })
                    + [Int((a * 255).rounded())]
                let place = "\(label) at \(x), \(y)"
                let color = try XCTUnwrap(rep.colorAt(x: x, y: y), place, file: file, line: line)
                XCTAssertEqual(color.colorSpace, gray ? .deviceGray : .deviceRGB, place, file: file, line: line)
                for (got, expected) in zip(bytes(color), want) {
                    XCTAssertEqual(got, expected, accuracy: premultiplied ? 2 : 0, "colorAt " + place, file: file, line: line)
                }
                for (got, expected) in zip(imagePixels[y * width + x], want) {
                    XCTAssertEqual(got, expected, accuracy: premultiplied ? 2 : 0, "cgImage " + place, file: file, line: line)
                }
                for (got, expected) in zip(pixel(decoded, x, y), want) {
                    XCTAssertEqual(got, expected, accuracy: premultiplied ? 2 : 0, "PNG " + place, file: file, line: line)
                }
            }
        }
    }

    func testEveryLayoutWrittenThroughTheMemoryReadsBackThreeWays() throws {
        for bps in [8, 16] {
            for planar in [false, true] {
                for gray in [false, true] {
                    try checkLayout(bitsPerSample: bps, gray: gray, alpha: false, alphaFirst: false, premultiplied: false,
                                    planar: planar)
                    for alphaFirst in [false, true] {
                        for premultiplied in [true, false] {
                            try checkLayout(bitsPerSample: bps, gray: gray, alpha: true, alphaFirst: alphaFirst,
                                            premultiplied: premultiplied, planar: planar)
                        }
                    }
                }
            }
        }
        try checkLayout(bitsPerSample: 16, gray: false, alpha: true, alphaFirst: false, premultiplied: true, planar: false,
                        bigEndian: true)
        try checkLayout(bitsPerSample: 16, gray: true, alpha: false, alphaFirst: false, premultiplied: false, planar: true,
                        bigEndian: true)
        // RGB in 32 bits, and RGBA with a padding byte.
        try checkLayout(bitsPerSample: 8, gray: false, alpha: false, alphaFirst: false, premultiplied: false, planar: false,
                        padding: 8)
        try checkLayout(bitsPerSample: 8, gray: false, alpha: true, alphaFirst: true, premultiplied: false, planar: false,
                        padding: 16)
    }

    func testComputedAndGivenRowLengthsAndRefusedArguments() throws {
        let tight = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 5, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
            isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0))
        XCTAssertEqual(tight.bytesPerRow, 15)
        XCTAssertEqual(tight.bitsPerPixel, 24)
        XCTAssertEqual(tight.colorSpace, .genericRGB)
        XCTAssertEqual(tight.size, NSSize(width: 5, height: 2))
        XCTAssertFalse(tight.hasAlpha)
        let padded = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 5, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 32, bitsPerPixel: 32))
        XCTAssertEqual(padded.bytesPerRow, 32)
        padded.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: 4, y: 1)
        XCTAssertEqual(padded.bitmapData![32 + 16], 255)
        XCTAssertEqual(pixel(padded, 4, 1), [255, 0, 0, 255])

        func make(_ spp: Int, alpha: Bool, space: NSColorSpaceName = .deviceRGB, rowBytes: Int = 0, pixelBits: Int = 0,
                  planar: Bool = false) -> NSBitmapImageRep? {
            NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: spp,
                             hasAlpha: alpha, isPlanar: planar, colorSpaceName: space, bytesPerRow: rowBytes,
                             bitsPerPixel: pixelBits)
        }
        XCTAssertNil(make(2, alpha: false), "RGB needs three samples")
        XCTAssertNil(make(1, alpha: true, space: .deviceWhite), "alpha needs a colour sample too")
        XCTAssertNil(make(4, alpha: true, rowBytes: 15), "a row shorter than its pixels")
        XCTAssertNil(make(4, alpha: true, pixelBits: 24), "a pixel smaller than its samples")
        XCTAssertNil(make(4, alpha: true, pixelBits: 32, planar: true), "a planar pixel is one sample")
        XCTAssertNil(make(3, alpha: false, space: .named), "no samples in a named colour space")
        XCTAssertNil(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 0, pixelsHigh: 4, bitsPerSample: 8,
                                      samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0))
    }

    func testTheCallersPlanesAreUsedInPlace() throws {
        var red = [UInt8](repeating: 0, count: 4), green = [UInt8](repeating: 0, count: 4)
        var blue = [UInt8](repeating: 0, count: 4)
        try red.withUnsafeMutableBufferPointer { r in
            try green.withUnsafeMutableBufferPointer { g in
                try blue.withUnsafeMutableBufferPointer { b in
                    var planes: [UnsafeMutablePointer<UInt8>?] = [r.baseAddress, g.baseAddress, b.baseAddress, nil, nil]
                    let rep = try XCTUnwrap(NSBitmapImageRep(
                        bitmapDataPlanes: &planes, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 3,
                        hasAlpha: false, isPlanar: true, colorSpaceName: .deviceRGB, bytesPerRow: 2, bitsPerPixel: 8))
                    XCTAssertEqual(rep.bitmapData, r.baseAddress)
                    // The caller writes its own memory, before and after an image is taken.
                    r[3] = 255
                    XCTAssertEqual(pixel(rep, 1, 1), [255, 0, 0, 255])
                    let before = try XCTUnwrap(rep.cgImage)
                    b[3] = 255
                    XCTAssertEqual(straightRGBA(try XCTUnwrap(rep.cgImage))[3], [255, 0, 255, 255])
                    XCTAssertEqual(straightRGBA(before)[3], [255, 0, 0, 255], "an image taken earlier is not changed")
                    // And the rep writes the caller's memory.
                    rep.setColor(NSColor(deviceRed: 0, green: 1, blue: 0, alpha: 1), atX: 0, y: 0)
                    XCTAssertEqual([r[0], g[0], b[0]], [0, 255, 0])
                }
            }
        }
    }

    // MARK: The memory rule

    func testAWriteIntoTheMemoryAfterAnImageWasTakenShowsInEveryLaterRead() throws {
        // A bitmap made from an image hands that image back until its memory is written.
        let source = try XCTUnwrap(sampleBitmap().cgImage)
        let rep = NSBitmapImageRep(cgImage: source)
        XCTAssertTrue(rep.cgImage === source)
        XCTAssertEqual(pixel(rep, 1, 0), expectedSample(1))
        XCTAssertTrue(rep.cgImage === source, "reading a pixel writes nothing")
        let data = try XCTUnwrap(rep.bitmapData)
        data[0] = 1; data[1] = 2; data[2] = 3
        let after = try XCTUnwrap(rep.cgImage)
        XCTAssertFalse(after === source)
        XCTAssertEqual(straightRGBA(after)[0], [1, 2, 3, 255])
        XCTAssertEqual(straightRGBA(source)[0], expectedSample(0), "the original image is not changed")
        // A second write, after the second image: every read sees it.
        data[4] = 9
        XCTAssertEqual(straightRGBA(try XCTUnwrap(rep.cgImage))[1][0], 9)
        XCTAssertEqual(pixel(rep, 1, 0)[0], 9)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        XCTAssertEqual(pixel(try XCTUnwrap(NSBitmapImageRep(data: png)), 1, 0)[0], 9)
        XCTAssertEqual(pixel(try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(rep.tiffRepresentation))), 0, 0), [1, 2, 3, 255])
        // setColor writes too.
        rep.setColor(NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1), atX: 3, y: 2)
        XCTAssertEqual(straightRGBA(try XCTUnwrap(rep.cgImage))[11], [0, 0, 255, 255])
    }

    func testABitmapFromAnImageInAnotherLayoutHoldsItConverted() throws {
        // Premultiplied BGRA, as a capture gives: held as premultiplied RGBA.
        let bgra: [UInt8] = [0, 0, 255, 255, /**/ 64, 0, 0, 128]
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        let image = try XCTUnwrap(CGImage(
            width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8,
            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: info,
            provider: XCTUnwrap(CGDataProvider(data: Data(bgra) as NSData)), decode: nil, shouldInterpolate: false,
            intent: .defaultIntent))
        let rep = NSBitmapImageRep(cgImage: image)
        XCTAssertEqual(rep.bitmapFormat, [])
        XCTAssertEqual(rep.samplesPerPixel, 4)
        XCTAssertEqual(rep.colorSpace, .sRGB)
        XCTAssertEqual(pixel(rep, 0, 0), [255, 0, 0, 255])
        XCTAssertEqual(pixel(rep, 1, 0), [0, 0, 128, 128])
        XCTAssertEqual(Array(UnsafeBufferPointer(start: rep.bitmapData, count: 8)), [255, 0, 0, 255, 0, 0, 64, 128])
        // Grey stays grey.
        let grey = try XCTUnwrap(CGImage(
            width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 2, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: 0), provider: XCTUnwrap(CGDataProvider(data: Data([0, 200]) as NSData)),
            decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let greyRep = NSBitmapImageRep(cgImage: grey)
        XCTAssertEqual(greyRep.samplesPerPixel, 1)
        XCTAssertEqual(greyRep.colorSpace, .deviceGray)
        XCTAssertEqual(pixel(greyRep, 1, 0), [200, 200, 200, 255])
    }

    // MARK: Graphics contexts

    func testABitmapContextDrawsIntoTheBitmap() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let before = try XCTUnwrap(rep.cgImage)
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        XCTAssertFalse(context.isFlipped)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 8, height: 8).fill()
        NSGraphicsContext.saveGraphicsState()
        NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1).setFill()
        // The bottom-left quarter: rows 4 to 7 from the top.
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 4, height: 4)).fill()
        NSGraphicsContext.restoreGraphicsState()
        // The fill colour is blue again.
        NSBezierPath(rect: NSRect(x: 6, y: 6, width: 2, height: 2)).fill()
        context.imageInterpolation = .none
        XCTAssertEqual(context.cgContext.interpolationQuality, .none)
        XCTAssertEqual(context.imageInterpolation, .none)
        NSGraphicsContext.restoreGraphicsState()
        XCTAssertNil(NSGraphicsContext.current)

        XCTAssertEqual(pixel(rep, 0, 7), [255, 0, 0, 255])
        XCTAssertEqual(pixel(rep, 3, 4), [255, 0, 0, 255])
        XCTAssertEqual(pixel(rep, 4, 4), [0, 0, 255, 255])
        XCTAssertEqual(pixel(rep, 0, 3), [0, 0, 255, 255])
        let after = straightRGBA(try XCTUnwrap(rep.cgImage))
        XCTAssertEqual(after[7 * 8], [255, 0, 0, 255])
        XCTAssertEqual(after[0], [0, 0, 255, 255])
        XCTAssertEqual(straightRGBA(before)[0], [0, 0, 0, 0], "an image taken before drawing is not changed")
    }

    func testAStrokedPathAndAClipInABitmapContext() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 10, pixelsHigh: 10, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        // A two-point vertical line along x = 5, clipped to the top half.
        NSBezierPath(rect: NSRect(x: 0, y: 5, width: 10, height: 5)).addClip()
        NSColor(deviceRed: 0, green: 1, blue: 0, alpha: 1).setStroke()
        let line = NSBezierPath()
        line.move(to: NSPoint(x: 5, y: 0))
        line.line(to: NSPoint(x: 5, y: 10))
        line.lineWidth = 2
        line.stroke()
        NSGraphicsContext.restoreGraphicsState()
        XCTAssertEqual(pixel(rep, 4, 1), [0, 255, 0, 255])
        XCTAssertEqual(pixel(rep, 5, 4), [0, 255, 0, 255])
        XCTAssertEqual(pixel(rep, 3, 1), [0, 0, 0, 0])
        XCTAssertEqual(pixel(rep, 4, 6), [0, 0, 0, 0], "clipped away")
    }

    func testOnlyBitmapsCoreGraphicsDrawsInHaveContexts() throws {
        func rep(_ format: NSBitmapImageRep.Format = [], spp: Int = 4, alpha: Bool = true, planar: Bool = false,
                 space: NSColorSpaceName = .deviceRGB, pixelBits: Int = 0) throws -> NSBitmapImageRep {
            try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: spp, hasAlpha: alpha,
                isPlanar: planar, colorSpaceName: space, bitmapFormat: format, bytesPerRow: 0, bitsPerPixel: pixelBits))
        }
        XCTAssertNotNil(NSGraphicsContext(bitmapImageRep: try rep()))
        XCTAssertNotNil(NSGraphicsContext(bitmapImageRep: try rep(.alphaFirst)))
        XCTAssertNotNil(NSGraphicsContext(bitmapImageRep: try rep(spp: 3, alpha: false, pixelBits: 32)))
        XCTAssertNotNil(NSGraphicsContext(bitmapImageRep: try rep(spp: 1, alpha: false, space: .deviceWhite)))
        XCTAssertNil(NSGraphicsContext(bitmapImageRep: try rep(.alphaNonpremultiplied)))
        XCTAssertNil(NSGraphicsContext(bitmapImageRep: try rep(planar: true)))
        XCTAssertNil(NSGraphicsContext(bitmapImageRep: try rep(spp: 3, alpha: false)), "RGB in 24 bits")
        XCTAssertNil(NSGraphicsContext(bitmapImageRep: try rep(spp: 2, space: .deviceWhite)), "grey with alpha")
    }

    func testAGreyBitmapContextAndGreyColours() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false,
            isPlanar: false, colorSpaceName: .deviceWhite, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(deviceWhite: 1, alpha: 1).setFill()
        NSRect(x: 1, y: 0, width: 1, height: 1).fill()
        NSGraphicsContext.restoreGraphicsState()
        XCTAssertEqual(rep.colorAt(x: 0, y: 0)?.whiteComponent, 0)
        XCTAssertEqual(rep.colorAt(x: 1, y: 0)?.whiteComponent, 1)
        rep.setColor(NSColor(deviceWhite: 0.5, alpha: 1), atX: 0, y: 0)
        XCTAssertEqual(rep.bitmapData?[0], 128)
    }

    // MARK: Images

    func testAnImageMadeFromACGImageHasItAsItsBitmapAndEncodesAsTIFF() throws {
        let source = try XCTUnwrap(sampleBitmap().cgImage)
        let image = NSImage(cgImage: source, size: .zero)
        XCTAssertEqual(image.size, NSSize(width: 4, height: 3))
        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        XCTAssertEqual(image.representations.count, 1)
        XCTAssertTrue(bitmap.cgImage === source)
        XCTAssertTrue(image.cgImage(forProposedRect: nil, context: nil, hints: nil) === source)
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let decoded = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        for index in 0..<12 { XCTAssertEqual(pixel(decoded, index % 4, index / 4), expectedSample(index)) }

        // At a size in points other than its pixels, the resolution follows.
        let half = NSImage(cgImage: source, size: NSSize(width: 2, height: 1.5))
        let halfDecoded = try XCTUnwrap(NSImage(data: XCTUnwrap(half.tiffRepresentation)))
        XCTAssertEqual(halfDecoded.size.width, 2, accuracy: 0.01)
        XCTAssertEqual((halfDecoded.representations.first as? NSBitmapImageRep)?.pixelsWide, 4)
    }

    func testAnImageDecodedFromDataNeedsNoPlatform() throws {
        let png = try XCTUnwrap(sampleBitmap().representation(using: .png, properties: [:]))
        let image = try XCTUnwrap(NSImage(data: png))
        XCTAssertEqual(image.size, NSSize(width: 4, height: 3))
        XCTAssertTrue(image.isValid)
        let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(straightRGBA(cgImage)[5], expectedSample(5))
        XCTAssertNotNil(image.tiffRepresentation)
        XCTAssertNil(NSImage(data: Data()))
    }

    func testUnderTheHeadlessPlatformADecodedImageIsShownByItsPixels() throws {
        try onMainActor {
            _ = installHeadlessPlatform()
            let png = try XCTUnwrap(sampleBitmap().representation(using: .png, properties: [:]))
            let image = try XCTUnwrap(NSImage(data: png))
            let shown = try XCTUnwrap(image._platformImage() as? HeadlessImage)
            // Straight alpha is converted to what the platform takes.
            XCTAssertEqual(shown.source, .pixels(.bgra8Premultiplied))
            let pixels = try XCTUnwrap(shown.pixels)
            XCTAssertEqual(pixels.width, 4)
            let one = pixels.pixel(x: 1, y: 0)
            XCTAssertEqual([one.red, one.green, one.blue, one.alpha], [20, 238, 100, 255])
            // An image made from a CGImage encodes without the platform's help.
            let fromImage = NSImage(cgImage: try XCTUnwrap(sampleBitmap().cgImage), size: .zero)
            let decoded = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(fromImage.tiffRepresentation)))
            XCTAssertEqual(pixel(decoded, 2, 2), expectedSample(10))
        }
    }

    func testTheBestBitmapIsChosenForTheProposedSize() throws {
        let small = try sampleBitmap()
        small.size = NSSize(width: 4, height: 3)
        let large = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 6, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        large.size = NSSize(width: 4, height: 3)
        let image = NSImage(size: NSSize(width: 4, height: 3))
        image.addRepresentations([large, small])
        XCTAssertEqual(image.cgImage(forProposedRect: nil, context: nil, hints: nil)?.width, 4)
        var big = NSRect(x: 0, y: 0, width: 8, height: 6)
        XCTAssertEqual(image.cgImage(forProposedRect: &big, context: nil, hints: nil)?.width, 8)
        var huge = NSRect(x: 0, y: 0, width: 80, height: 60)
        XCTAssertEqual(image.cgImage(forProposedRect: &huge, context: nil, hints: nil)?.width, 8)
        // Both go into the TIFF, a page each.
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        XCTAssertEqual(NSBitmapImageRep.imageReps(with: tiff).count, 2)
    }

    func testAnImageWithADrawingHandlerIsDrawnIntoABitmapWhenItsPixelsAreAskedFor() throws {
        let image = NSImage(size: NSSize(width: 4, height: 2), flipped: false) { rect in
            NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: rect.width / 2, height: rect.height).fill()
            return true
        }
        var rect = NSRect(x: 0, y: 0, width: 8, height: 4)
        let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: &rect, context: nil, hints: nil))
        XCTAssertEqual(cgImage.width, 8)
        let pixels = straightRGBA(cgImage)
        XCTAssertEqual(pixels[0], [255, 0, 0, 255])
        XCTAssertEqual(pixels[7], [0, 0, 0, 0])
        let decoded = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(image.tiffRepresentation)))
        XCTAssertEqual(decoded.pixelsWide, 4)
        XCTAssertEqual(pixel(decoded, 1, 1), [255, 0, 0, 255])
        XCTAssertEqual(pixel(decoded, 2, 1), [0, 0, 0, 0])
    }

    // MARK: lockFocus

    func testLockFocusDrawsARectangleAndAPathIntoANewBitmap() throws {
        let image = NSImage(size: NSSize(width: 8, height: 8))
        image.lockFocus()
        let context = try XCTUnwrap(NSGraphicsContext.current)
        XCTAssertFalse(context.isFlipped)
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 4, height: 4).fill()
        NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).setFill()
        let triangle = NSBezierPath()
        triangle.move(to: NSPoint(x: 4, y: 4))
        triangle.line(to: NSPoint(x: 8, y: 4))
        triangle.line(to: NSPoint(x: 8, y: 8))
        triangle.close()
        triangle.fill()
        image.unlockFocus()
        XCTAssertNil(NSGraphicsContext.current)

        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        XCTAssertEqual(image.representations.count, 1)
        XCTAssertEqual(bitmap.pixelsWide, 8)
        XCTAssertEqual(bitmap.size, NSSize(width: 8, height: 8))
        // Unflipped: y = 0 is the bottom row.
        XCTAssertEqual(pixel(bitmap, 0, 7), [255, 0, 0, 255])
        XCTAssertEqual(pixel(bitmap, 3, 4), [255, 0, 0, 255])
        XCTAssertEqual(pixel(bitmap, 0, 0), [0, 0, 0, 0])
        // The triangle is above the diagonal from (4, 4) to (8, 8): its
        // right-hand side, near the top right.
        XCTAssertEqual(pixel(bitmap, 7, 1), [0, 0, 255, 255])
        XCTAssertEqual(pixel(bitmap, 4, 1), [0, 0, 0, 0])
        // The TIFF, the way LAD makes a thumbnail.
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        XCTAssertEqual(pixel(try XCTUnwrap(NSBitmapImageRep(data: png)), 1, 6), [255, 0, 0, 255])
    }

    func testLockFocusFlippedPutsTheOriginAtTheTop() throws {
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocusFlipped(true)
        XCTAssertTrue(try XCTUnwrap(NSGraphicsContext.current).isFlipped)
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 2, height: 1).fill()
        image.unlockFocus()
        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        XCTAssertEqual(pixel(bitmap, 0, 0), [255, 0, 0, 255])
        XCTAssertEqual(pixel(bitmap, 1, 0), [255, 0, 0, 255])
        XCTAssertEqual(pixel(bitmap, 0, 1), [0, 0, 0, 0])
    }

    func testLockFocusKeepsTheImageAndItsResolution() throws {
        // A 2-point image with 4 pixels a side: two pixels a point.
        let source = try sampleBitmap()
        let start = NSImage(size: NSSize(width: 2, height: 1.5))
        source.size = NSSize(width: 2, height: 1.5)
        start.addRepresentation(source)
        start.lockFocus()
        NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1).setFill()
        // The top-right point: pixels 2 and 3 of the top row.
        NSRect(x: 1, y: 1, width: 1, height: 0.5).fill()
        start.unlockFocus()
        let bitmap = try XCTUnwrap(start.representations.first as? NSBitmapImageRep)
        XCTAssertEqual(bitmap.pixelsWide, 4)
        XCTAssertEqual(bitmap.pixelsHigh, 3)
        XCTAssertEqual(pixel(bitmap, 0, 0), expectedSample(0), "what was there is kept")
        XCTAssertEqual(pixel(bitmap, 1, 2), expectedSample(9))
        XCTAssertEqual(pixel(bitmap, 2, 0), [0, 255, 0, 255])
        XCTAssertEqual(pixel(bitmap, 3, 0), [0, 255, 0, 255])
    }

    func testAnImageDrawnIntoAnImageComesOutUprightFlippedOrNot() throws {
        // A 2 by 2 image: red top left, green top right, blue bottom left, white bottom right.
        let quad = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        quad.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: 0, y: 0)
        quad.setColor(NSColor(deviceRed: 0, green: 1, blue: 0, alpha: 1), atX: 1, y: 0)
        quad.setColor(NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1), atX: 0, y: 1)
        quad.setColor(NSColor(deviceRed: 1, green: 1, blue: 1, alpha: 1), atX: 1, y: 1)
        let source = NSImage(cgImage: try XCTUnwrap(quad.cgImage), size: NSSize(width: 2, height: 2))
        let red = [255, 0, 0, 255], green = [0, 255, 0, 255], blue = [0, 0, 255, 255], white = [255, 255, 255, 255]
        for flipped in [false, true] {
            let image = NSImage(size: NSSize(width: 4, height: 4))
            image.lockFocusFlipped(flipped)
            NSGraphicsContext.current?.imageInterpolation = .none
            source.draw(in: NSRect(x: 0, y: 0, width: 4, height: 4))
            image.unlockFocus()
            let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
            XCTAssertEqual(pixel(bitmap, 0, 0), red, "flipped: \(flipped)")
            XCTAssertEqual(pixel(bitmap, 3, 0), green, "flipped: \(flipped)")
            XCTAssertEqual(pixel(bitmap, 0, 3), blue, "flipped: \(flipped)")
            XCTAssertEqual(pixel(bitmap, 3, 3), white, "flipped: \(flipped)")
        }
        // The form that does not allow for flipping draws upside down in a
        // flipped context, as AppKit's does; part of the image, and a fraction.
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocusFlipped(true)
        NSGraphicsContext.current?.imageInterpolation = .none
        source.draw(in: NSRect(x: 0, y: 0, width: 4, height: 4), from: .zero, operation: .sourceOver, fraction: 1)
        image.unlockFocus()
        var bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        XCTAssertEqual(pixel(bitmap, 0, 0), blue)
        XCTAssertEqual(pixel(bitmap, 3, 3), green)

        let part = NSImage(size: NSSize(width: 2, height: 2))
        part.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .none
        // The top-right point of the source, at the bottom left, half opaque.
        source.draw(in: NSRect(x: 0, y: 0, width: 1, height: 1), from: NSRect(x: 1, y: 1, width: 1, height: 1),
                    operation: .sourceOver, fraction: 0.5)
        part.unlockFocus()
        bitmap = try XCTUnwrap(part.representations.first as? NSBitmapImageRep)
        XCTAssertEqual(pixel(bitmap, 0, 1), [0, 255, 0, 128])
        XCTAssertEqual(pixel(bitmap, 1, 1), [0, 0, 0, 0])
        XCTAssertEqual(pixel(bitmap, 0, 0), [0, 0, 0, 0])
    }

    func testDrawingABitmapRepAndCopyingOverWhatIsThere() throws {
        let rep = try sampleBitmap(alpha: Array(repeating: 128, count: 12))
        let image = NSImage(size: NSSize(width: 4, height: 3))
        image.lockFocus()
        NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 4, height: 3).fill()
        XCTAssertTrue(rep.draw(in: NSRect(x: 0, y: 0, width: 4, height: 3)))
        // Copy replaces: the right half becomes the bitmap's half-transparent pixels.
        NSImage(cgImage: try XCTUnwrap(rep.cgImage), size: .zero)
            .draw(in: NSRect(x: 2, y: 0, width: 2, height: 3), from: NSRect(x: 2, y: 0, width: 2, height: 3),
                  operation: .copy, fraction: 1)
        image.unlockFocus()
        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        // Source-over onto black: the colour at half strength, opaque.
        let over = pixel(bitmap, 0, 0), sample = expectedSample(0)
        for channel in 0..<3 { XCTAssertEqual(over[channel], sample[channel] / 2, accuracy: 2) }
        XCTAssertEqual(over[3], 255)
        let copied = pixel(bitmap, 3, 0)
        XCTAssertEqual(copied[3], 128)
        for channel in 0..<3 { XCTAssertEqual(copied[channel], expectedSample(3)[channel], accuracy: 2) }
        XCTAssertFalse(rep.draw(), "with no context there is nothing to draw in")
    }
}
