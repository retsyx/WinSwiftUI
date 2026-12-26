import XCTest
import WSUCoreGraphics

/// Images drawn into gray contexts: a pixel becomes its luminance, worked
/// out in linear light, in the encoding of the context's gray colour space.
final class GrayContextTests: XCTestCase {
    private func image(_ pixels: [[UInt8]], width: Int, space: NSString = CGColorSpace.sRGB,
                       alpha: CGImageAlphaInfo = .noneSkipLast) -> CGImage {
        CGImage(width: width, height: pixels.count / width, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpace(name: space)!, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
                provider: CGDataProvider(data: Data(pixels.flatMap { $0 }) as NSData)!, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent)!
    }

    private func grayContext(_ width: Int, _ height: Int, _ space: NSString, bytesPerRow: Int = 0) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                  space: CGColorSpace(name: space)!, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    }

    private func values(_ context: CGContext) -> [Int] {
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<context.height).flatMap { row in (0..<context.width).map { Int(bytes[row * context.bytesPerRow + $0]) } }
    }

    /// The luminance of an sRGB colour, 0 to 1.
    private func luminance(_ color: [UInt8]) -> Double {
        func linear(_ value: UInt8) -> Double {
            let encoded = Double(value) / 255
            return encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4)
        }
        return 0.212639 * linear(color[0]) + 0.715169 * linear(color[1]) + 0.072192 * linear(color[2])
    }

    private let colors: [[UInt8]] = [
        [0, 0, 0, 255], [255, 255, 255, 255], [119, 119, 119, 255], [255, 0, 0, 255], [0, 128, 0, 255], [0, 0, 255, 255],
        [255, 255, 0, 255], [0, 255, 255, 255], [10, 200, 30, 255], [1, 1, 1, 255], [254, 254, 254, 255], [255, 165, 0, 255],
    ]

    func testAColourImageInALinearGrayContextIsItsLuminance() {
        let context = grayContext(colors.count, 1, CGColorSpace.linearGray)
        context.draw(image(colors, width: colors.count), in: CGRect(x: 0, y: 0, width: colors.count, height: 1))
        let drawn = values(context)
        XCTAssertEqual(drawn, colors.map { Int((luminance($0) * 255).rounded()) })
        // Worked out by hand: black, white, #777777, red, the green of CSS, blue, yellow, cyan.
        XCTAssertEqual(Array(drawn[0..<8]), [0, 255, 47, 54, 39, 18, 237, 201])
    }

    func testAColourImageInAGammaGrayContextIsItsLuminanceEncoded() {
        for space in [CGColorSpace.genericGrayGamma2_2] {
            let context = grayContext(colors.count, 1, space)
            context.draw(image(colors, width: colors.count), in: CGRect(x: 0, y: 0, width: colors.count, height: 1))
            XCTAssertEqual(values(context), colors.map { Int((pow(luminance($0), 1 / 2.2) * 255).rounded()) })
        }
        let device = CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                               bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        device.draw(image([[119, 119, 119, 255], [255, 0, 0, 255]], width: 2), in: CGRect(x: 0, y: 0, width: 2, height: 1))
        XCTAssertEqual(values(device), [118, 126], "Device gray is taken as gamma 2.2: #777777 and red, by hand.")
    }

    func testRowsMayBeLongerThanTheirPixels() {
        let context = grayContext(3, 2, CGColorSpace.linearGray, bytesPerRow: 8)
        XCTAssertEqual(context.bytesPerRow, 8)
        let pixels: [[UInt8]] = [[255, 0, 0, 255], [255, 255, 255, 255], [0, 0, 255, 255], [0, 0, 0, 255], [255, 255, 0, 255], [119, 119, 119, 255]]
        context.draw(image(pixels, width: 3), in: CGRect(x: 0, y: 0, width: 3, height: 2))
        XCTAssertEqual(values(context), [54, 255, 18, 0, 237, 47], "The image's first row is the memory's first row.")
    }

    func testATranslucentPixelIsMixedWithWhatIsThere() {
        let context = grayContext(2, 1, CGColorSpace.linearGray)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 1))
        XCTAssertEqual(values(context), [255, 255])
        // Black at half opacity, and nothing at all: straight alpha.
        context.draw(image([[0, 0, 0, 128], [255, 0, 0, 0]], width: 2, alpha: .last), in: CGRect(x: 0, y: 0, width: 2, height: 1))
        let drawn = values(context)
        XCTAssertEqual(drawn[0], 127, accuracy: 1)
        XCTAssertEqual(drawn[1], 255)
    }

    func testAnImageInALinearSpaceIsNotDecodedTwice() {
        let context = grayContext(2, 1, CGColorSpace.linearGray)
        context.draw(image([[128, 128, 128, 255], [255, 0, 0, 255]], width: 2, space: CGColorSpace.linearSRGB),
                     in: CGRect(x: 0, y: 0, width: 2, height: 1))
        XCTAssertEqual(values(context), [128, 54])
    }

    /// As large as an app measures a whole sheet's contrast on.
    func testALargeImageIsConvertedInGoodTime() {
        let width = 4000, height = 2000
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for index in stride(from: 0, to: pixels.count, by: 4 * 997) { pixels[index] = 0; pixels[index + 1] = 0; pixels[index + 2] = 0 }
        let large = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider: CGDataProvider(data: Data(pixels) as NSData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let context = grayContext(width, height, CGColorSpace.linearGray)
        let start = ContinuousClock.now
        context.draw(large, in: CGRect(x: 0, y: 0, width: width, height: height))
        let taken = ContinuousClock.now - start
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        XCTAssertEqual(bytes[0], 0)
        XCTAssertEqual(bytes[1], 255)
        XCTAssertEqual(bytes[997], 0)
        XCTAssertEqual(bytes[width * height - 1], 255)
        print("GrayContextTests: \(width) x \(height) drawn into gray in \(taken)")
        XCTAssertLessThan(taken, .seconds(8))
    }
}
