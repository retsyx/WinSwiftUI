import XCTest
import WinSDK
import WSUImageIO

/// Encoding and decoding through Windows Imaging Component, checked pixel by
/// pixel against images built from known bytes.
final class CodecTests: XCTestCase {
    // MARK: Helpers

    /// An image from straight RGBA bytes.
    private func image(width: Int, height: Int, rgba: [UInt8], alpha: CGImageAlphaInfo = .last,
                       space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) -> CGImage {
        let provider = CGDataProvider(data: Data(rgba) as NSData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// A 3 by 2 image no two of whose pixels are alike, with partial alpha.
    private func asymmetric() -> CGImage {
        image(width: 3, height: 2, rgba: [
            255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255,
            10, 20, 30, 128, 200, 100, 50, 64, 1, 2, 3, 255,
        ])
    }

    private func encode(_ images: [CGImage], as type: String, properties: CFDictionary? = nil) throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, images.count, nil),
                                        "no destination for \(type)")
        for image in images { CGImageDestinationAddImage(destination, image, properties) }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func decode(_ data: Data, index: Int = 0) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil))
    }

    private func properties(_ data: Data) throws -> [String: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("WSUImageIO-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: Round trips

    func testPNGRoundTripKeepsEveryPixel() throws {
        let original = asymmetric()
        let png = try encode([original], as: "public.png")
        XCTAssertEqual(Array(png.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
        let decoded = try decode(png)
        XCTAssertEqual(decoded.width, 3)
        XCTAssertEqual(decoded.height, 2)
        XCTAssertEqual(decoded.alphaInfo, .last)
        XCTAssertEqual(decoded.pixels(in: .rgba), original.pixels(in: .rgba))
    }

    func testTIFFRoundTripKeepsEveryPixel() throws {
        let original = asymmetric()
        let tiff = try encode([original], as: "public.tiff")
        let decoded = try decode(tiff)
        XCTAssertEqual(decoded.pixels(in: .rgba), original.pixels(in: .rgba))
    }

    /// Image I/O compresses a TIFF only when asked to.
    func testATIFFIsNotCompressed() throws {
        let plain = image(width: 200, height: 100, rgba: [UInt8](repeating: 255, count: 200 * 100 * 4))
        let tiff = try encode([plain], as: "public.tiff")
        XCTAssertGreaterThanOrEqual(tiff.count, 200 * 100 * 4)
    }

    func testBMPRoundTripOfAnOpaqueImage() throws {
        let original = image(width: 3, height: 2, rgba: [
            255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255,
            10, 20, 30, 255, 200, 100, 50, 255, 1, 2, 3, 255,
        ], alpha: .noneSkipLast)
        let decoded = try decode(encode([original], as: "com.microsoft.bmp"))
        XCTAssertEqual(decoded.pixels(in: .rgbx), original.pixels(in: .rgbx))
    }

    func testGIFRoundTripOfAFewColours() throws {
        let original = image(width: 4, height: 1, rgba: [
            255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255,
        ], alpha: .noneSkipLast)
        let gif = try encode([original], as: "com.compuserve.gif")
        XCTAssertEqual(String(decoding: gif.prefix(3), as: UTF8.self), "GIF")
        let decoded = try decode(gif)
        XCTAssertEqual(decoded.pixels(in: .rgbx), original.pixels(in: .rgbx))
    }

    func testJPEGRoundTripIsWithinATolerance() throws {
        // Four 16 by 16 blocks of flat colour, so that JPEG's blocks, whose
        // colour is sampled at half resolution, see no edges.
        let colours: [[UInt8]] = [[220, 40, 30], [30, 200, 60], [40, 50, 210], [240, 240, 240]]
        var rgba: [UInt8] = []
        for y in 0..<32 {
            for x in 0..<32 {
                rgba += colours[(y / 16) * 2 + x / 16] + [255]
            }
        }
        let original = image(width: 32, height: 32, rgba: rgba, alpha: .noneSkipLast)
        let jpeg = try encode([original], as: "public.jpeg",
                              properties: [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        XCTAssertEqual(Array(jpeg.prefix(2)), [0xFF, 0xD8])
        let decoded = try decode(jpeg)
        XCTAssertEqual(decoded.alphaInfo, .noneSkipLast)
        let got = decoded.pixels(in: .rgbx), expected = original.pixels(in: .rgbx)
        // The decoder interpolates colour between its half-resolution
        // samples, which blends the blocks at their edges; look inside them.
        for index in got.indices where index % 4 != 3 {
            let x = (index / 4) % 32, y = (index / 4) / 32
            guard (2..<14).contains(x % 16), (2..<14).contains(y % 16) else { continue }
            XCTAssertLessThanOrEqual(abs(Int(got[index]) - Int(expected[index])), 6, "byte \(index)")
        }
    }

    func testLowerJPEGQualityMakesASmallerFile() throws {
        var rgba: [UInt8] = []
        var seed: UInt32 = 12345
        for _ in 0..<(64 * 64) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            rgba += [UInt8(truncatingIfNeeded: seed >> 24), UInt8(truncatingIfNeeded: seed >> 16),
                     UInt8(truncatingIfNeeded: seed >> 8), 255]
        }
        let noisy = image(width: 64, height: 64, rgba: rgba, alpha: .noneSkipLast)
        let small = try encode([noisy], as: "public.jpeg",
                               properties: [kCGImageDestinationLossyCompressionQuality: 0.2] as CFDictionary)
        let large = try encode([noisy], as: "public.jpeg",
                               properties: [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        XCTAssertLessThan(small.count, large.count)
    }

    func testTransparentImageIsCompositedOverWhiteForJPEG() throws {
        let clear = image(width: 8, height: 8, rgba: [UInt8](repeating: 0, count: 8 * 8 * 4))
        let decoded = try decode(encode([clear], as: "public.jpeg"))
        let pixels = decoded.pixels(in: .rgbx)
        XCTAssertGreaterThan(pixels[0], 245)
        XCTAssertGreaterThan(pixels[1], 245)
    }

    func testGrayImageStaysGray() throws {
        let provider = CGDataProvider(data: Data([0, 64, 128, 255]) as NSData)!
        let gray = CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 2,
                           space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: [],
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let png = try encode([gray], as: "public.png")
        XCTAssertEqual(try properties(png)[kCGImagePropertyColorModel as String] as? String, "Gray")
        let decoded = try decode(png)
        XCTAssertEqual(decoded.bitsPerPixel, 8)
        XCTAssertEqual(decoded.colorSpace?.model, .monochrome)
        XCTAssertEqual(decoded.dataProvider?.data.map { Array($0 as Data) }, [0, 64, 128, 255])
    }

    func testSixteenBitImageEncodesAtEightBits() throws {
        // Big-endian 16-bit RGB: 0xFFFF red, 0x8080 green, zero blue.
        let bytes: [UInt8] = [0xFF, 0xFF, 0x80, 0x80, 0, 0]
        let wide = CGImage(width: 1, height: 1, bitsPerComponent: 16, bitsPerPixel: 48, bytesPerRow: 6,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: [],
                           provider: CGDataProvider(data: Data(bytes) as NSData)!, decode: nil,
                           shouldInterpolate: false, intent: .defaultIntent)!
        XCTAssertEqual(Array(try decode(encode([wide], as: "public.png")).pixels(in: .rgbx)), [255, 128, 0, 255])
    }

    // MARK: Properties

    func testPropertiesReadBack() throws {
        let png = try encode([asymmetric()], as: "public.png",
                             properties: [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary)
        let values = try properties(png)
        XCTAssertEqual(values[kCGImagePropertyPixelWidth as String] as? Int, 3)
        XCTAssertEqual(values[kCGImagePropertyPixelHeight as String] as? Int, 2)
        XCTAssertEqual(values[kCGImagePropertyDPIWidth as String] as? Double, 144)
        XCTAssertEqual(values[kCGImagePropertyDPIHeight as String] as? Double, 144)
        XCTAssertEqual(values[kCGImagePropertyDepth as String] as? Int, 8)
        XCTAssertEqual(values[kCGImagePropertyHasAlpha as String] as? Bool, true)
        XCTAssertEqual(values[kCGImagePropertyColorModel as String] as? String, "RGB")
        XCTAssertNil(values[kCGImagePropertyOrientation as String])

        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.png")
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        XCTAssertEqual(CGImageSourceGetStatus(source), .statusComplete)
        let container = try XCTUnwrap(CGImageSourceCopyProperties(source, nil) as? [String: Any])
        XCTAssertEqual(container[kCGImagePropertyFileSize as String] as? Int, png.count)
        XCTAssertNil(CGImageSourceCopyPropertiesAtIndex(source, 1, nil))
        XCTAssertNil(CGImageSourceCreateImageAtIndex(source, 1, nil))
    }

    func testDefaultResolutionIs72() throws {
        let values = try properties(encode([asymmetric()], as: "public.png"))
        XCTAssertEqual(values[kCGImagePropertyDPIWidth as String] as? Double, 72)
    }

    func testOrientationIsWrittenAndRead() throws {
        for type in ["public.jpeg", "public.png", "public.tiff"] {
            let data = try encode([asymmetric()], as: type,
                                  properties: [kCGImagePropertyOrientation: 6] as CFDictionary)
            let values = try properties(data)
            XCTAssertEqual((values[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue, 6, type)
            XCTAssertEqual(values[kCGImagePropertyPixelWidth as String] as? Int, 3, type)
        }
    }

    func testTypesOfEachFormat() throws {
        for type in ["public.png", "public.jpeg", "public.tiff", "com.compuserve.gif", "com.microsoft.bmp"] {
            let source = try XCTUnwrap(CGImageSourceCreateWithData(encode([asymmetric()], as: type) as CFData, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, type)
        }
        let readable = try XCTUnwrap(CGImageSourceCopyTypeIdentifiers() as? [String])
        let writable = try XCTUnwrap(CGImageDestinationCopyTypeIdentifiers() as? [String])
        for type in ["public.png", "public.jpeg", "public.tiff", "com.compuserve.gif", "com.microsoft.bmp"] {
            XCTAssertTrue(readable.contains(type), type)
            XCTAssertTrue(writable.contains(type), type)
        }
    }

    func testDataThatIsNoImage() throws {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(Data("not an image".utf8) as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 0)
        XCTAssertNil(CGImageSourceGetType(source))
        XCTAssertEqual(CGImageSourceGetStatus(source), .statusUnknownType)
        XCTAssertNil(CGImageSourceCopyPropertiesAtIndex(source, 0, nil))
        XCTAssertNil(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let empty = try XCTUnwrap(CGImageSourceCreateWithData(Data() as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(empty), 0)
    }

    func testDestinationRules() throws {
        XCTAssertNil(CGImageDestinationCreateWithData(NSMutableData(), "public.no-such-format" as CFString, 1, nil))
        // Too few images: finalizing fails and writes nothing.
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 2, nil))
        CGImageDestinationAddImage(destination, asymmetric(), nil)
        XCTAssertFalse(CGImageDestinationFinalize(destination))
        XCTAssertEqual(data.length, 0)
        // A second finalize fails.
        let once = try XCTUnwrap(CGImageDestinationCreateWithData(NSMutableData(), "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(once, asymmetric(), nil)
        XCTAssertTrue(CGImageDestinationFinalize(once))
        XCTAssertFalse(CGImageDestinationFinalize(once))
    }

    func testMultipleImagesInOneTIFF() throws {
        let tiff = try encode([asymmetric(), image(width: 1, height: 1, rgba: [1, 2, 3, 255])], as: "public.tiff")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(tiff as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 2)
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(source, 1, nil)?.width, 1)
    }

    func testAddImageFromSourceKeepsOrientation() throws {
        let jpeg = try encode([asymmetric()], as: "public.jpeg",
                              properties: [kCGImagePropertyOrientation: 3] as CFDictionary)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.tiff" as CFString, 1, nil))
        CGImageDestinationAddImageFromSource(destination, source, 0, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        XCTAssertEqual((try properties(data as Data)[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue, 3)
    }

    // MARK: Files

    func testFileWrittenByTheShimOpensInWindowsOwnDecoder() throws {
        let directory = try temporaryDirectory()
        let url = directory.appendingPathComponent("written.png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as NSURL, "public.png" as CFString, 1, nil))
        let original = image(width: 5, height: 7, rgba: [UInt8](repeating: 200, count: 5 * 7 * 4))
        CGImageDestinationAddImage(destination, original, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        // Windows Imaging Component, called directly. The shim has kept the
        // multithreaded apartment alive, so this thread can use COM as it is.
        var clsid = CLSID_WICImagingFactory2, iid = IID_IWICImagingFactory
        var factory: UnsafeMutablePointer<IWICImagingFactory>?
        let created = withUnsafeMutablePointer(to: &factory) { result in
            result.withMemoryRebound(to: LPVOID?.self, capacity: 1) {
                CoCreateInstance(&clsid, nil, DWORD(CLSCTX_INPROC_SERVER.rawValue), &iid, $0)
            }
        }
        XCTAssertGreaterThanOrEqual(created, 0)
        let wic = try XCTUnwrap(factory)
        defer { _ = wic.pointee.lpVtbl.pointee.Release(wic) }
        var decoder: UnsafeMutablePointer<IWICBitmapDecoder>?
        let path = Array(url.withUnsafeFileSystemRepresentation { String(cString: $0!) }.utf16) + [0]
        XCTAssertGreaterThanOrEqual(wic.pointee.lpVtbl.pointee.CreateDecoderFromFilename(
            wic, path, nil, DWORD(0x8000_0000) /* GENERIC_READ */, WICDecodeMetadataCacheOnDemand, &decoder), 0)
        let opened = try XCTUnwrap(decoder)
        defer { _ = opened.pointee.lpVtbl.pointee.Release(opened) }
        var frame: UnsafeMutablePointer<IWICBitmapFrameDecode>?
        XCTAssertGreaterThanOrEqual(opened.pointee.lpVtbl.pointee.GetFrame(opened, 0, &frame), 0)
        let first = try XCTUnwrap(frame)
        defer { _ = first.pointee.lpVtbl.pointee.Release(first) }
        var width: UINT = 0, height: UINT = 0
        XCTAssertGreaterThanOrEqual(first.pointee.lpVtbl.pointee.GetSize(first, &width, &height), 0)
        XCTAssertEqual(width, 5)
        XCTAssertEqual(height, 7)

        // And the shim reads it back from the URL.
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as NSURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(source, 0, nil)?.pixels(in: .rgba), original.pixels(in: .rgba))
    }

    func testSourceForAMissingFile() throws {
        let directory = try temporaryDirectory()
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(directory.appendingPathComponent("none.png") as NSURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 0)
        XCTAssertNil(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    // MARK: Thumbnails

    /// 40 by 20: the left half red, the right half blue.
    private func halves() -> CGImage {
        var rgba: [UInt8] = []
        for _ in 0..<20 {
            for x in 0..<40 { rgba += x < 20 ? [230, 20, 20, 255] : [20, 20, 230, 255] }
        }
        return image(width: 40, height: 20, rgba: rgba, alpha: .noneSkipLast)
    }

    private func isRed(_ pixels: [UInt8], _ offset: Int) -> Bool { pixels[offset + 2] > 150 && pixels[offset] < 100 }
    private func isBlue(_ pixels: [UInt8], _ offset: Int) -> Bool { pixels[offset] > 150 && pixels[offset + 2] < 100 }

    func testThumbnailOfARotatedNonSquareImage() throws {
        let jpeg = try encode([halves()], as: "public.jpeg",
                              properties: [kCGImagePropertyOrientation: 6] as CFDictionary)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let upright = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 20,
        ] as CFDictionary))
        // Turned a quarter clockwise and halved: the stored left half is now on top.
        XCTAssertEqual(upright.width, 10)
        XCTAssertEqual(upright.height, 20)
        let pixels = upright.pixels(in: .bgra)
        XCTAssertTrue(isRed(pixels, (2 * 10 + 5) * 4), "top is red")
        XCTAssertTrue(isBlue(pixels, (17 * 10 + 5) * 4), "bottom is blue")

        let stored = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 20,
        ] as CFDictionary))
        XCTAssertEqual(stored.width, 20)
        XCTAssertEqual(stored.height, 10)
        let storedPixels = stored.pixels(in: .bgra)
        XCTAssertTrue(isRed(storedPixels, (5 * 20 + 2) * 4), "left is red")
        XCTAssertTrue(isBlue(storedPixels, (5 * 20 + 17) * 4), "right is blue")
    }

    func testEveryOrientationTurnsUpright() {
        // A 3 by 2 image, numbered in reading order: 1 2 3 / 4 5 6.
        let stored: [UInt8] = [1, 2, 3, 4, 5, 6]
        // What each orientation shows, in reading order, and its width.
        let expected: [Int: ([UInt8], Int)] = [
            1: ([1, 2, 3, 4, 5, 6], 3), 2: ([3, 2, 1, 6, 5, 4], 3), 3: ([6, 5, 4, 3, 2, 1], 3),
            4: ([4, 5, 6, 1, 2, 3], 3), 5: ([1, 4, 2, 5, 3, 6], 2), 6: ([4, 1, 5, 2, 6, 3], 2),
            7: ([6, 3, 5, 2, 4, 1], 2), 8: ([3, 6, 2, 5, 1, 4], 2),
        ]
        for (orientation, (pixels, width)) in expected {
            let turned = ImageDecoder.upright(stored, width: 3, height: 2, bytesPerPixel: 1, orientation: orientation)
            XCTAssertEqual(turned.bytes, pixels, "orientation \(orientation)")
            XCTAssertEqual(turned.width, width, "orientation \(orientation)")
        }
    }

    func testThumbnailWithoutLimitIsFullSizeAndNeverEnlarged() throws {
        let png = try encode([halves()], as: "public.png")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let full = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
        ] as CFDictionary))
        XCTAssertEqual(full.width, 40)
        let notEnlarged = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 400,
        ] as CFDictionary))
        XCTAssertEqual(notEnlarged.width, 40)
        XCTAssertEqual(notEnlarged.height, 20)
        // A PNG has no thumbnail of its own, so without permission to make one there is none.
        XCTAssertNil(CGImageSourceCreateThumbnailAtIndex(source, 0, nil))
        XCTAssertNotNil(CGImageSourceCreateThumbnailAtIndex(source, 0,
            [kCGImageSourceCreateThumbnailFromImageIfAbsent: true] as CFDictionary))
    }

    func testSubsampling() throws {
        let png = try encode([halves()], as: "public.png")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let half = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0,
            [kCGImageSourceSubsampleFactor: 2] as CFDictionary))
        XCTAssertEqual(half.width, 20)
        XCTAssertEqual(half.height, 10)
    }

    // MARK: CoreGraphics's own decoders

    func testImageFromPNGAndJPEGDataProviders() throws {
        let png = try encode([asymmetric()], as: "public.png")
        let provider = try XCTUnwrap(CGDataProvider(data: png as NSData))
        let image = try XCTUnwrap(CGImage(pngDataProviderSource: provider, decode: nil, shouldInterpolate: true,
                                          intent: .defaultIntent))
        XCTAssertEqual(image.pixels(in: .rgba), asymmetric().pixels(in: .rgba))
        XCTAssertNil(CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true,
                             intent: .defaultIntent))
        let jpeg = try XCTUnwrap(CGDataProvider(data: encode([halves()], as: "public.jpeg") as NSData))
        XCTAssertEqual(CGImage(jpegDataProviderSource: jpeg, decode: nil, shouldInterpolate: true,
                               intent: .defaultIntent)?.width, 40)
    }

    func testDecodingWorksOnAnotherThread() throws {
        let png = try encode([asymmetric()], as: "public.png")
        let done = expectation(description: "decoded")
        nonisolated(unsafe) var width = 0
        let thread = Thread {
            let source = CGImageSourceCreateWithData(png as CFData, nil)!
            width = CGImageSourceCreateImageAtIndex(source, 0, nil)?.width ?? -1
            done.fulfill()
        }
        thread.start()
        wait(for: [done], timeout: 10)
        XCTAssertEqual(width, 3)
    }
}
