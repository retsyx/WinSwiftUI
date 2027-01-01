import XCTest
import WSUCoreGraphics

/// Drawing into small bitmap contexts, with pixels checked at points worked
/// out by hand. Memory rows count from the top; Core Graphics's Y from the
/// bottom.
final class ContextTests: XCTestCase {
    private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

    /// An RGBA context with premultiplied alpha last: bytes R, G, B, A.
    private func rgbaContext(_ width: Int, _ height: Int, data: UnsafeMutableRawPointer? = nil) -> CGContext {
        CGContext(data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    /// The four bytes of the pixel in memory row `row`, column `column`.
    private func pixel(_ context: CGContext, _ column: Int, _ row: Int) -> [UInt8] {
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        let start = row * context.bytesPerRow + column * 4
        return Array(UnsafeBufferPointer(start: bytes + start, count: 4))
    }

    private func image(width: Int, height: Int, rgba: [UInt8], alpha: CGImageAlphaInfo = .noneSkipLast) -> CGImage {
        CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: rgb, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
                provider: CGDataProvider(data: Data(rgba) as NSData)!, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent)!
    }

    private let red: [UInt8] = [255, 0, 0, 255]
    private let clear: [UInt8] = [0, 0, 0, 0]

    // MARK: Formats

    func testANewContextIsTransparentAndDescribesItself() {
        let context = rgbaContext(3, 2)
        XCTAssertEqual(context.width, 3)
        XCTAssertEqual(context.height, 2)
        XCTAssertEqual(context.bitsPerComponent, 8)
        XCTAssertEqual(context.bitsPerPixel, 32)
        XCTAssertEqual(context.bytesPerRow, 12)
        XCTAssertEqual(context.alphaInfo, .premultipliedLast)
        XCTAssertEqual(context.colorSpace, rgb)
        XCTAssertEqual(context.ctm, .identity)
        for row in 0..<2 { for column in 0..<3 { XCTAssertEqual(pixel(context, column, row), clear) } }
    }

    func testFormatsAppleRejectsAreNil() {
        // Straight alpha is not a bitmap context format.
        XCTAssertNil(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8, space: rgb,
                               bitmapInfo: CGImageAlphaInfo.last.rawValue))
        // Rows too short for the width.
        XCTAssertNil(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 4, space: rgb,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // A row length of zero is worked out.
        XCTAssertEqual(CGContext(data: nil, width: 5, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)?.bytesPerRow, 20)
    }

    func testBGRAContextFormat() {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: rgb,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.setFillColor(CGColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(pixel(context, 0, 0), [0, 128, 255, 255])
    }

    func testGrayAndAlphaOnlyContexts() {
        let gray = CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 2,
                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        gray.setFillColor(gray: 0.5, alpha: 1)
        gray.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let grayBytes = gray.data!.assumingMemoryBound(to: UInt8.self)
        XCTAssertEqual(Double(grayBytes[0]), 127.5, accuracy: 1)
        XCTAssertEqual(grayBytes[1], 0)

        let alpha = CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 2,
                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)!
        alpha.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 0.25))
        alpha.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
        let alphaBytes = alpha.data!.assumingMemoryBound(to: UInt8.self)
        XCTAssertEqual(alphaBytes[0], 0)
        XCTAssertEqual(Double(alphaBytes[1]), 63.75, accuracy: 1)
        XCTAssertNil(alpha.makeImage()?.colorSpace)
    }

    // MARK: Coordinates

    func testOriginIsAtTheBottomLeft() {
        let context = rgbaContext(4, 4)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        // Core Graphics's (0, 0) is the last row of memory.
        XCTAssertEqual(pixel(context, 0, 3), red)
        XCTAssertEqual(pixel(context, 0, 0), clear)
        XCTAssertEqual(pixel(context, 1, 3), clear)
    }

    func testAnAsymmetricImageIsDrawnUpright() {
        // Row 0 of an image is its top: it lands in row 0 of memory.
        let pixels: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255,
                               255, 255, 0, 255, 0, 255, 255, 255, 255, 0, 255, 255]
        let picture = image(width: 3, height: 2, rgba: pixels)
        let context = rgbaContext(3, 2)
        context.interpolationQuality = .none
        context.draw(picture, in: CGRect(x: 0, y: 0, width: 3, height: 2))
        for row in 0..<2 {
            for column in 0..<3 {
                let start = (row * 3 + column) * 4
                XCTAssertEqual(pixel(context, column, row), Array(pixels[start..<start + 4]), "(\(column), \(row))")
            }
        }

        // With the Y axis flipped, as a view that is flipped does, the image
        // shows upside down.
        let flipped = rgbaContext(3, 2)
        flipped.translateBy(x: 0, y: 2)
        flipped.scaleBy(x: 1, y: -1)
        flipped.interpolationQuality = .none
        flipped.draw(picture, in: CGRect(x: 0, y: 0, width: 3, height: 2))
        XCTAssertEqual(pixel(flipped, 0, 1), [255, 0, 0, 255])
        XCTAssertEqual(pixel(flipped, 2, 0), [255, 0, 255, 255])

        // And makeImage gives the same pixels back, row 0 first.
        XCTAssertEqual(context.makeImage()?.pixels(in: .rgba), pixels)
    }

    func testImageIsScaledToTheRectangle() {
        let picture = image(width: 2, height: 1, rgba: [255, 0, 0, 255, 0, 0, 255, 255])
        let context = rgbaContext(4, 2)
        context.interpolationQuality = .none
        context.draw(picture, in: CGRect(x: 0, y: 0, width: 4, height: 2))
        for row in 0..<2 {
            XCTAssertEqual(pixel(context, 0, row), red)
            XCTAssertEqual(pixel(context, 1, row), red)
            XCTAssertEqual(pixel(context, 2, row), [0, 0, 255, 255])
            XCTAssertEqual(pixel(context, 3, row), [0, 0, 255, 255])
        }
    }

    func testTransformsMoveScaleAndRotate() {
        let context = rgbaContext(10, 10)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.translateBy(x: 2, y: 3)
        context.scaleBy(x: 2, y: 2)
        // User (0, 0, 1, 1) is device (2, 3, 2, 2): columns 2 and 3, memory rows 10 - 5 = 5 and 6.
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(pixel(context, 2, 5), red)
        XCTAssertEqual(pixel(context, 3, 6), red)
        XCTAssertEqual(pixel(context, 4, 5), clear)
        XCTAssertEqual(pixel(context, 2, 4), clear)
        XCTAssertEqual(context.convertToDeviceSpace(CGPoint(x: 1, y: 1)), CGPoint(x: 4, y: 5))
        XCTAssertEqual(context.convertToUserSpace(CGRect(x: 2, y: 3, width: 2, height: 2)),
                       CGRect(x: 0, y: 0, width: 1, height: 1))

        // A quarter turn counterclockwise about the origin takes (1, 0)..(2, 1) to (-1, 1)..(0, 2).
        let turned = rgbaContext(4, 4)
        turned.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        turned.translateBy(x: 2, y: 0)
        turned.rotate(by: .pi / 2)
        turned.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
        // Device (1, 1)..(2, 2): column 1, memory row 2.
        XCTAssertEqual(pixel(turned, 1, 2), red)
        XCTAssertEqual(pixel(turned, 2, 3), clear)
    }

    // MARK: Painting

    func testAlphaAndOverlap() {
        let context = rgbaContext(2, 1)
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 1))
        context.setAlpha(0.5)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
        // Half red over blue: 128 red, 127 blue, opaque.
        let mixed = pixel(context, 1, 0)
        XCTAssertEqual(Double(mixed[0]), 127.5, accuracy: 1)
        XCTAssertEqual(Double(mixed[2]), 127.5, accuracy: 1)
        XCTAssertEqual(mixed[3], 255)
        XCTAssertEqual(pixel(context, 0, 0), [0, 0, 255, 255])

        // Premultiplied: half-transparent white on nothing is 128, 128, 128, 128.
        let alone = rgbaContext(1, 1)
        alone.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.5))
        alone.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        for byte in pixel(alone, 0, 0) { XCTAssertEqual(Double(byte), 127.5, accuracy: 1) }
    }

    func testStrokeWithLineWidthCapsAndDashes() {
        // A horizontal line at y = 5, 2 wide: device rows y 4..6, memory rows 4 and 5.
        let context = rgbaContext(10, 10)
        context.setStrokeColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.setLineWidth(2)
        context.move(to: CGPoint(x: 2, y: 5))
        context.addLine(to: CGPoint(x: 8, y: 5))
        context.strokePath()
        XCTAssertTrue(context.isPathEmpty)
        XCTAssertEqual(pixel(context, 5, 4), red)
        XCTAssertEqual(pixel(context, 5, 5), red)
        XCTAssertEqual(pixel(context, 5, 3), clear)
        XCTAssertEqual(pixel(context, 5, 6), clear)
        // Butt caps stop at the ends.
        XCTAssertEqual(pixel(context, 1, 4), clear)
        XCTAssertEqual(pixel(context, 2, 4), red)

        // Square caps reach half the width further.
        let square = rgbaContext(10, 10)
        square.setStrokeColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        square.setLineWidth(2)
        square.setLineCap(.square)
        square.strokeLineSegments(between: [CGPoint(x: 2, y: 5), CGPoint(x: 8, y: 5)])
        XCTAssertEqual(pixel(square, 1, 4), red)
        XCTAssertEqual(pixel(square, 8, 4), red)
        XCTAssertEqual(pixel(square, 9, 4), clear)

        // Dashes of 2 on, 2 off from x = 0.
        let dashed = rgbaContext(12, 4)
        dashed.setStrokeColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        dashed.setLineWidth(2)
        dashed.setLineDash(phase: 0, lengths: [2, 2])
        dashed.move(to: CGPoint(x: 0, y: 2))
        dashed.addLine(to: CGPoint(x: 12, y: 2))
        dashed.strokePath()
        let row = (0..<12).map { pixel(dashed, $0, 1)[3] }
        XCTAssertEqual(row, [255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0])
    }

    func testStrokedRectAndEllipse() {
        let context = rgbaContext(10, 10)
        context.setStrokeColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.stroke(CGRect(x: 2, y: 2, width: 6, height: 6), width: 2)
        // The edge at x = 2 covers device columns 1 and 2; the inside is empty.
        XCTAssertEqual(pixel(context, 1, 5), red)
        XCTAssertEqual(pixel(context, 2, 5), red)
        XCTAssertEqual(pixel(context, 5, 5), clear)

        let ellipse = rgbaContext(10, 10)
        ellipse.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ellipse.fillEllipse(in: CGRect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertEqual(pixel(ellipse, 5, 5), red)
        XCTAssertEqual(pixel(ellipse, 0, 0), clear)
        XCTAssertEqual(pixel(ellipse, 9, 9), clear)
    }

    func testPathsFillByTheirRule() {
        // A square with a square hole, drawn both the same way round.
        func holed(_ rule: CGPathFillRule) -> CGContext {
            let context = rgbaContext(9, 9)
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.addRect(CGRect(x: 0, y: 0, width: 9, height: 9))
            context.addRect(CGRect(x: 3, y: 3, width: 3, height: 3))
            context.fillPath(using: rule)
            return context
        }
        XCTAssertEqual(pixel(holed(.winding), 4, 4), red)
        XCTAssertEqual(pixel(holed(.evenOdd), 4, 4), clear)
        XCTAssertEqual(pixel(holed(.evenOdd), 1, 1), red)
    }

    func testCurvesAndArcs() {
        let context = rgbaContext(20, 20)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        // A half disc above y = 10, centred at x = 10.
        context.move(to: CGPoint(x: 10, y: 10))
        context.addArc(center: CGPoint(x: 10, y: 10), radius: 8, startAngle: 0, endAngle: .pi, clockwise: false)
        context.closePath()
        context.fillPath()
        XCTAssertEqual(pixel(context, 10, 5), red)   // y = 14.5, inside
        XCTAssertEqual(pixel(context, 10, 14), clear) // y = 5.5, below the diameter
        XCTAssertEqual(pixel(context, 1, 1), clear)
    }

    func testClear() {
        let context = rgbaContext(4, 4)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        context.clear(CGRect(x: 0, y: 0, width: 2, height: 4))
        XCTAssertEqual(pixel(context, 0, 0), clear)
        XCTAssertEqual(pixel(context, 1, 3), clear)
        XCTAssertEqual(pixel(context, 2, 0), red)

        // Inside a clip only the clipped part is cleared.
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        // A disc of radius 7 about (-3, -3): the pixel (0, 0)..(1, 1) is
        // inside it, the pixel (3, 3)..(4, 4) outside.
        context.addEllipse(in: CGRect(x: -10, y: -10, width: 14, height: 14))
        context.clip()
        context.clear(CGRect(x: 0, y: 0, width: 4, height: 4))
        XCTAssertEqual(pixel(context, 0, 3), clear)
        XCTAssertEqual(pixel(context, 3, 0), red)
    }

    /// Whole pixels are cleared as parts of pixels are: inside the clip,
    /// inside the bitmap, under a transform, and no others.
    func testClearOfWholeAndPartialPixels() {
        let context = rgbaContext(6, 6)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        func cleared(_ rect: CGRect) -> [[Int]] {
            context.saveGState()
            context.resetClip()
            context.concatenate(context.ctm.inverted())
            context.fill(CGRect(x: 0, y: 0, width: 6, height: 6))
            context.restoreGState()
            context.clear(rect)
            return (0..<6).map { y in (0..<6).filter { pixel(context, $0, y) == clear } }
        }
        XCTAssertEqual(cleared(CGRect(x: -3, y: -3, width: 20, height: 20)), Array(repeating: [0, 1, 2, 3, 4, 5], count: 6))
        XCTAssertEqual(cleared(CGRect(x: 7, y: 7, width: 3, height: 3)), Array(repeating: [], count: 6))
        context.saveGState()
        context.clip(to: CGRect(x: 1, y: 1, width: 3, height: 4))
        context.scaleBy(x: 2, y: -2)
        // From 2 to 6 across and from 2 to 4 up, in the clip from 1 to 4.
        XCTAssertEqual(cleared(CGRect(x: 1, y: -2, width: 2, height: 1)), [[], [], [2, 3], [2, 3], [], []])
        context.restoreGState()
        // Half a pixel is half cleared.
        XCTAssertEqual(cleared(CGRect(x: 0, y: 0, width: 1.5, height: 6)), Array(repeating: [0], count: 6))
        XCTAssertEqual(pixel(context, 1, 0)[3], 128, accuracy: 1)
    }

    // MARK: Clipping and state

    func testClipToRectsAndPaths() {
        let context = rgbaContext(10, 10)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.saveGState()
        context.clip(to: CGRect(x: 0, y: 0, width: 5, height: 10))
        XCTAssertEqual(context.boundingBoxOfClipPath, CGRect(x: 0, y: 0, width: 5, height: 10))
        context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertEqual(pixel(context, 4, 5), red)
        XCTAssertEqual(pixel(context, 5, 5), clear)
        context.restoreGState()

        // A clip of a triangle: the lower-left half under the diagonal.
        let triangle = rgbaContext(10, 10)
        triangle.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        triangle.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 0, y: 10)])
        triangle.clip()
        triangle.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertEqual(pixel(triangle, 1, 8), red)    // device (1.5, 1.5)
        XCTAssertEqual(pixel(triangle, 8, 1), clear)  // device (8.5, 8.5)

        // Clips intersect, and resetClip removes them.
        let both = rgbaContext(10, 10)
        both.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        both.clip(to: CGRect(x: 0, y: 0, width: 6, height: 10))
        both.clip(to: CGRect(x: 4, y: 0, width: 6, height: 10))
        both.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertEqual(pixel(both, 3, 0), clear)
        XCTAssertEqual(pixel(both, 4, 0), red)
        XCTAssertEqual(pixel(both, 6, 0), clear)
        both.resetClip()
        both.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertEqual(pixel(both, 9, 0), red)
    }

    func testRestoreGStateRestoresEverything() {
        let context = rgbaContext(4, 4)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.saveGState()
        context.translateBy(x: 2, y: 2)
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.setLineWidth(5)
        context.interpolationQuality = .none
        context.restoreGState()
        XCTAssertEqual(context.ctm, .identity)
        XCTAssertEqual(context.interpolationQuality, .default)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(pixel(context, 0, 3), red)
    }

    func testPathQueriesAreInUserSpace() {
        let context = rgbaContext(10, 10)
        context.translateBy(x: 5, y: 5)
        context.move(to: CGPoint(x: 1, y: 1))
        context.addLine(to: CGPoint(x: 3, y: 2))
        XCTAssertEqual(context.currentPointOfPath, CGPoint(x: 3, y: 2))
        XCTAssertEqual(context.boundingBoxOfPath, CGRect(x: 1, y: 1, width: 2, height: 1))
        XCTAssertEqual(context.path?.boundingBox, CGRect(x: 1, y: 1, width: 2, height: 1))
        // Points stay where they were added when the CTM changes afterwards.
        context.translateBy(x: 1, y: 0)
        XCTAssertEqual(context.currentPointOfPath, CGPoint(x: 2, y: 2))
        context.beginPath()
        context.addRect(CGRect(x: 0, y: 0, width: 2, height: 2))
        XCTAssertTrue(context.pathContains(CGPoint(x: 1, y: 1), mode: .fill))
        XCTAssertFalse(context.pathContains(CGPoint(x: 3, y: 1), mode: .fill))
        XCTAssertTrue(context.pathContains(CGPoint(x: 0, y: 1), mode: .stroke))
        XCTAssertFalse(context.pathContains(CGPoint(x: 1, y: 1), mode: .stroke))
    }

    // MARK: Memory

    /// The rule in Context.swift: every drawing call leaves its pixels in the
    /// context's memory before it returns, and sees what the caller wrote
    /// there in between.
    func testCallerMemoryIsCurrentAfterEveryCall() {
        var bytes = [UInt8](repeating: 0, count: 4 * 2 * 4)
        // The caller paints the memory blue before making the context.
        for index in stride(from: 0, to: bytes.count, by: 4) { bytes[index + 2] = 255; bytes[index + 3] = 255 }
        bytes.withUnsafeMutableBytes { memory in
            let context = rgbaContext(4, 2, data: memory.baseAddress)
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            let raw = memory.bindMemory(to: UInt8.self)
            // Visible through the caller's own pointer, at once.
            XCTAssertEqual(Array(raw[16..<20]), red)
            XCTAssertEqual(Array(raw[20..<24]), [0, 0, 255, 255])
            // The caller writes green; a half-transparent fill then blends with it.
            raw[20] = 0; raw[21] = 255; raw[22] = 0; raw[23] = 255
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 0.5))
            context.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
            XCTAssertEqual(Double(raw[20]), 127.5, accuracy: 1)
            XCTAssertEqual(Double(raw[21]), 127.5, accuracy: 1)
            XCTAssertEqual(raw[22], 0)
            XCTAssertEqual(context.data, memory.baseAddress)
        }
        // Pixels the drawing did not reach are as the caller left them.
        XCTAssertEqual(Array(bytes[0..<4]), [0, 0, 255, 255])
    }

    func testMakeImageIsASnapshot() {
        let context = rgbaContext(1, 1)
        let before = context.makeImage()!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let after = context.makeImage()!
        XCTAssertEqual(before.pixels(in: .prgba), clear)
        XCTAssertEqual(after.pixels(in: .prgba), red)
        XCTAssertEqual(after.alphaInfo, .premultipliedLast)
        XCTAssertEqual(after.bytesPerRow, 4)
    }

    func testAContextCanBeUsedOnAnotherThread() {
        let context = rgbaContext(2, 1)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let done = expectation(description: "drawn")
        nonisolated(unsafe) let shared = context
        Thread {
            shared.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            shared.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
            done.fulfill()
        }.start()
        wait(for: [done], timeout: 10)
        XCTAssertEqual(pixel(context, 0, 0), red)
        XCTAssertEqual(pixel(context, 1, 0), [0, 0, 255, 255])
    }

    // MARK: As LAD draws

    /// LAD's thumbnail drawing: a 40 by 20 image fitted into a 200 by 200
    /// bitmap, centred, at high quality.
    func testNonSquareImageFittedAndCentred() {
        let source = rgbaContext(40, 20)
        source.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1))
        source.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        let picture = source.makeImage()!
        let output = rgbaContext(200, 200)
        output.scaleBy(x: 2, y: 2)
        let bounds = output.convertToUserSpace(CGRect(x: 0, y: 0, width: 200, height: 200))
        XCTAssertEqual(bounds, CGRect(x: 0, y: 0, width: 100, height: 100))
        output.interpolationQuality = .high
        output.draw(picture, in: CGRect(x: 0, y: 25, width: 100, height: 50))
        XCTAssertEqual(pixel(output, 100, 25)[3], 0)
        XCTAssertEqual(pixel(output, 100, 175)[3], 0)
        XCTAssertEqual(pixel(output, 1, 100)[3], 255)
        XCTAssertEqual(pixel(output, 198, 100)[3], 255)
        XCTAssertEqual(pixel(output, 100, 51)[3], 255)
        XCTAssertEqual(pixel(output, 100, 148)[3], 255)
    }

    func testShrinkingAtHighQualityAveragesPixels() {
        // Alternating black and white columns, shrunk eight times, are gray.
        var rgba: [UInt8] = []
        for _ in 0..<8 { for x in 0..<64 { rgba += x % 2 == 0 ? [0, 0, 0, 255] : [255, 255, 255, 255] } }
        let stripes = image(width: 64, height: 8, rgba: rgba)
        let context = rgbaContext(8, 1)
        context.interpolationQuality = .high
        context.draw(stripes, in: CGRect(x: 0, y: 0, width: 8, height: 1))
        XCTAssertEqual(Double(pixel(context, 4, 0)[0]), 127.5, accuracy: 8)
    }

    func testTheDirect2DStructureMirrorsMatch() {
        XCTAssertTrue(D2D.mirrorsMatchTheSDK)
    }
}

final class ImageOperationTests: XCTestCase {
    private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

    private func numbered() -> CGImage {
        // 3 by 2; pixel n has red n.
        let rgba: [UInt8] = (1...6).flatMap { [UInt8($0), 0, 0, 255] }
        return CGImage(width: 3, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 12, space: rgb,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(rgba) as NSData)!, decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)!
    }

    func testCroppingCountsRowsFromTheTop() throws {
        let cropped = try XCTUnwrap(numbered().cropping(to: CGRect(x: 1, y: 0, width: 2, height: 1)))
        XCTAssertEqual(cropped.width, 2)
        XCTAssertEqual(cropped.height, 1)
        XCTAssertEqual(cropped.pixels(in: .prgba).enumerated().filter { $0.offset % 4 == 0 }.map(\.element), [2, 3])
        // Made integral, then clipped to the image.
        let grown = try XCTUnwrap(numbered().cropping(to: CGRect(x: 1.5, y: 0.5, width: 10, height: 10)))
        XCTAssertEqual(grown.width, 2)
        XCTAssertEqual(grown.height, 2)
        XCTAssertEqual(grown.pixels(in: .prgba)[0], 2)
        XCTAssertNil(numbered().cropping(to: CGRect(x: 5, y: 5, width: 2, height: 2)))
    }

    func testCopyWithAnotherColorSpace() {
        let image = numbered()
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let copy = image.copy(colorSpace: p3)
        XCTAssertEqual(copy?.colorSpace, p3)
        XCTAssertEqual(copy?.pixels(in: .prgba), image.pixels(in: .prgba))
        XCTAssertNil(image.copy(colorSpace: CGColorSpaceCreateDeviceGray()))
    }

    func testDataProviderGivesThePixels() {
        XCTAssertEqual(numbered().dataProvider?.data.map { Array($0 as Data).prefix(4) }, [1, 0, 0, 255])
    }

    func testPixelLayoutsFromBitmapInfo() {
        func layout(_ info: UInt32, bits: Int = 32, model: CGColorSpaceModel = .rgb) -> PixelLayout? {
            PixelLayout(bitsPerComponent: 8, bitsPerPixel: bits, bitmapInfo: CGBitmapInfo(rawValue: info), model: model)
        }
        XCTAssertEqual(layout(CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       .pbgra)
        XCTAssertEqual(layout(CGImageAlphaInfo.premultipliedLast.rawValue), .prgba)
        XCTAssertEqual(layout(CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue), .prgba)
        XCTAssertEqual(layout(CGImageAlphaInfo.last.rawValue), .rgba)
        XCTAssertEqual(layout(CGImageAlphaInfo.noneSkipLast.rawValue), .rgbx)
        XCTAssertEqual(layout(CGImageAlphaInfo.none.rawValue, bits: 8, model: .monochrome), .gray)
        XCTAssertEqual(layout(CGImageAlphaInfo.alphaOnly.rawValue, bits: 8), .alphaOnly)
        // Alpha first, big-endian: A R G B.
        let argb = layout(CGImageAlphaInfo.first.rawValue)
        XCTAssertEqual(argb?.alphaOffset, 0)
        XCTAssertEqual(argb?.red, 1)
        XCTAssertEqual(argb?.blue, 3)
        XCTAssertNil(layout(CGImageAlphaInfo.premultipliedLast.rawValue, bits: 24))
    }

    func testConversionsBetweenLayouts() {
        // Straight half-transparent red to premultiplied, and back.
        let straight: [UInt8] = [200, 100, 0, 128]
        let image = CGImage(width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4, space: rgb,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                            provider: CGDataProvider(data: Data(straight) as NSData)!, decode: nil,
                            shouldInterpolate: true, intent: .defaultIntent)!
        XCTAssertEqual(image.pixels(in: .prgba), [100, 50, 0, 128])
        XCTAssertEqual(image.pixels(in: .bgra), [0, 100, 200, 128])
        XCTAssertEqual(image.pixels(in: .rgbx), [200, 100, 0, 255])
        XCTAssertEqual(image.pixels(in: .alphaOnly), [128])
        // Rec. 709 luma of (200, 100, 0): (200·54 + 100·183 + 128) / 256 = 114.
        XCTAssertEqual(image.pixels(in: .gray), [114])
    }
}

final class ColorConversionTests: XCTestCase {
    private func convert(_ color: CGColor, to name: NSString) -> [CGFloat] {
        color.converted(to: CGColorSpace(name: name)!, intent: .defaultIntent, options: nil)!.components!
    }

    private func assertEqual(_ got: [CGFloat], _ expected: [CGFloat], accuracy: CGFloat = 0.0005,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(got.count, expected.count, file: file, line: line)
        for (a, b) in zip(got, expected) { XCTAssertEqual(a, b, accuracy: accuracy, file: file, line: line) }
    }

    func testSRGBToLinear() {
        // ((0.5 + 0.055) / 1.055)^2.4 = 0.21404.
        assertEqual(convert(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 0.25), to: CGColorSpace.linearSRGB),
                    [0.21404, 0.21404, 0.21404, 0.25])
        // Below the knee the curve is linear: 0.04 / 12.92 = 0.0030960.
        assertEqual(convert(CGColor(srgbRed: 0.04, green: 0, blue: 1, alpha: 1), to: CGColorSpace.linearSRGB),
                    [0.003096, 0, 1, 1], accuracy: 0.000001)
    }

    func testSRGBToDisplayP3() {
        // Pure sRGB red sits inside P3: (0.9175, 0.2003, 0.1386).
        assertEqual(convert(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), to: CGColorSpace.displayP3),
                    [0.9175, 0.2003, 0.1386, 1])
        // White stays white.
        assertEqual(convert(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), to: CGColorSpace.displayP3),
                    [1, 1, 1, 1])
    }

    func testDisplayP3RedIsOutsideSRGB() {
        let p3Red = [CGFloat(1), 0, 0, 1].withUnsafeBufferPointer {
            CGColor(colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, components: $0.baseAddress!)!
        }
        // Extended sRGB keeps the values outside 0...1: (1.0931, -0.2267, -0.1501).
        assertEqual(convert(p3Red, to: CGColorSpace.extendedSRGB), [1.0931, -0.2267, -0.1501, 1])
        // Plain sRGB clamps them.
        assertEqual(convert(p3Red, to: CGColorSpace.sRGB), [1, 0, 0, 1])
    }

    func testGray() {
        // sRGB 0.5 is linear 0.21404; at gamma 2.2 that is 0.21404^(1/2.2) = 0.49626.
        assertEqual(convert(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1), to: CGColorSpace.genericGrayGamma2_2),
                    [0.49626, 1])
        // Gray 0.5 at gamma 2.2 is linear 0.21764, which sRGB encodes as 0.50387.
        assertEqual(convert(CGColor(gray: 0.5, alpha: 1), to: CGColorSpace.sRGB), [0.50387, 0.50387, 0.50387, 1])
        // Pure green's luminance is 0.71517; linear gray keeps it.
        assertEqual(convert(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1), to: CGColorSpace.linearGray),
                    [0.71517, 1])
    }

    func testOtherSpacesConvertAsSRGB() {
        // Generic RGB is taken to be sRGB: an approximation.
        assertEqual(convert(CGColor(red: 0.3, green: 0.6, blue: 0.9, alpha: 1), to: CGColorSpace.sRGB),
                    [0.3, 0.6, 0.9, 1])
        // CMYK by the naive formula: 50% cyan is (0.5, 1, 1).
        assertEqual(convert(CGColor(genericCMYKCyan: 0.5, magenta: 0, yellow: 0, black: 0, alpha: 1),
                            to: CGColorSpace.sRGB), [0.5, 1, 1, 1])
    }
}
