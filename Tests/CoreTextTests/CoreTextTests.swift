import WSUAppKit
import WSUCoreText
import XCTest

/// Lines of text: Sources/CoreText/CoreText.swift.
final class CoreTextTests: XCTestCase {
    private let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)

    private func line(_ text: String, size: CGFloat = 24, color: CGColor? = nil) -> CTLine {
        var attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size)]
        if let color { attributes[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = color }
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    /// A bitmap context with a transparent background, and its pixels read back.
    private struct Bitmap {
        let context: CGContext
        let width: Int, height: Int

        init(width: Int, height: Int) {
            self.width = width
            self.height = height
            context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
        }

        /// The pixel at column `x` and row `y`, counted from the top: (blue, green, red, alpha).
        func pixel(_ x: Int, _ y: Int) -> (b: UInt8, g: UInt8, r: UInt8, a: UInt8) {
            let bytes = context.data!.assumingMemoryBound(to: UInt8.self) + (y * width + x) * 4
            return (bytes[0], bytes[1], bytes[2], bytes[3])
        }

        /// The rectangle, in Core Graphics's coordinates (y up), that holds every pixel with any ink.
        var inked: CGRect? {
            var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
            for y in 0..<height {
                for x in 0..<width where pixel(x, y).a > 0 {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            guard minX <= maxX else { return nil }
            return CGRect(x: minX, y: height - 1 - maxY, width: maxX - minX + 1, height: maxY - minY + 1)
        }
    }

    func testTheAttributeNamesAreApplesAndTheFontsIsAppKits() {
        XCTAssertEqual(kCTFontAttributeName as String, "NSFont")
        XCTAssertEqual(kCTFontAttributeName as String, NSAttributedString.Key.font.rawValue)
        XCTAssertEqual(kCTForegroundColorAttributeName as String, "CTForegroundColor")
    }

    func testALineIsMeasuredFromItsBaseline() {
        let short = CTLineGetBoundsWithOptions(line("Hi"), [])
        let long = CTLineGetBoundsWithOptions(line("Hi there, a longer line"), [])
        XCTAssertGreaterThan(short.width, 0)
        XCTAssertGreaterThan(long.width, short.width * 3)
        // The origin is on the baseline: the line reaches below it by its descent.
        XCTAssertEqual(short.minX, 0)
        XCTAssertLessThan(short.minY, 0)
        XCTAssertGreaterThan(short.maxY, 0)
        XCTAssertGreaterThan(short.maxY, -short.minY, "the ascent is larger than the descent")
        // A larger font makes a larger line; the options give the same bounds.
        let large = CTLineGetBoundsWithOptions(line("Hi", size: 48), [])
        XCTAssertGreaterThan(large.height, short.height * 1.5)
        XCTAssertEqual(CTLineGetBoundsWithOptions(line("Hi"), .useOpticalBounds), short)
        // An empty string makes a line with no width.
        XCTAssertEqual(CTLineGetBoundsWithOptions(line(""), []).width, 0)
    }

    func testTypographicBoundsAreTheLinesBounds() {
        let hello = line("Hello", size: 18)
        let bounds = CTLineGetBoundsWithOptions(hello, [])
        var ascent: CGFloat = -1, descent: CGFloat = -1, leading: CGFloat = -1
        let width = CTLineGetTypographicBounds(hello, &ascent, &descent, &leading)
        XCTAssertEqual(width, Double(bounds.width))
        XCTAssertEqual(ascent, bounds.maxY)
        XCTAssertEqual(descent, -bounds.minY)
        XCTAssertEqual(leading, 0)
        XCTAssertEqual(CTLineGetTypographicBounds(hello, nil, nil, nil), width, "every measure is optional")
    }

    func testALineTooLongIsTruncatedToTheWidth() throws {
        let full = line("A line that is far too long for its place")
        let width = CTLineGetBoundsWithOptions(full, []).width
        let token = line("\u{2026}")
        // A line that fits is the line itself.
        XCTAssertTrue(CTLineCreateTruncatedLine(full, Double(width + 10), .end, token) === full)
        for type in [CTLineTruncationType.end, .start, .middle] {
            let truncated = try XCTUnwrap(CTLineCreateTruncatedLine(full, Double(width / 2), type, token), "\(type)")
            // No wider than the width (measurements are rounded up to 1/256 point), and filling most of it.
            let measured = CTLineGetBoundsWithOptions(truncated, []).width
            XCTAssertLessThanOrEqual(measured, width / 2 + 1.0 / 256, "\(type)")
            XCTAssertGreaterThan(measured, width / 2 * 0.8, "\(type)")
        }
        // As wide as what is left and the token, each in its own font.
        let words = "AAAAAAAAAA", wide = CTLineGetBoundsWithOptions(line("AAAAAAAAA"), []).width - CTLineGetBoundsWithOptions(line("AAAAAAAA"), []).width
        for (type, left) in [(CTLineTruncationType.end, "AAAA>>"), (.start, ">>AAAA"), (.middle, "AA>>AA")] {
            let marker = line(">>"), expected = CTLineGetBoundsWithOptions(line(left), []).width
            let cut = try XCTUnwrap(CTLineCreateTruncatedLine(line(words), Double(expected + wide * 0.6), type, marker))
            XCTAssertEqual(CTLineGetBoundsWithOptions(cut, []).width, expected, accuracy: wide * 0.2, "\(type)")
        }
        let large = try XCTUnwrap(CTLineCreateTruncatedLine(line(words), Double(wide * 6), .end, line("\u{2026}", size: 40)))
        XCTAssertGreaterThan(CTLineGetBoundsWithOptions(large, []).height, CTLineGetBoundsWithOptions(full, []).height * 1.5)
        // No token: cut off at the width, by whole characters.
        let cut = try XCTUnwrap(CTLineCreateTruncatedLine(line(words), Double(wide * 4.5), .end, nil))
        XCTAssertEqual(CTLineGetBoundsWithOptions(cut, []).width, CTLineGetBoundsWithOptions(line("AAAA"), []).width, accuracy: 0.01)
        // A token wider than the width leaves no line.
        XCTAssertNil(CTLineCreateTruncatedLine(full, 2, .end, token))
    }

    /// The line is drawn with its baseline at the text position, in its colour.
    func testALineIsDrawnAtTheTextPositionInItsColour() throws {
        let bitmap = Bitmap(width: 300, height: 80)
        let drawn = line("Hello", color: red)
        let bounds = CTLineGetBoundsWithOptions(drawn, [])
        bitmap.context.textPosition = CGPoint(x: 20, y: 30)
        XCTAssertEqual(bitmap.context.textPosition, CGPoint(x: 20, y: 30))
        CTLineDraw(drawn, bitmap.context)

        let ink = try XCTUnwrap(bitmap.inked, "nothing was drawn")
        // Glyphs start just after the position, and stand on the baseline:
        // some ink above it, within the ascent, and none below the descent.
        XCTAssertGreaterThanOrEqual(ink.minX, 20 - 2)
        XCTAssertLessThan(ink.minX, 20 + 6)
        XCTAssertLessThanOrEqual(ink.maxX, 20 + bounds.width + 2)
        XCTAssertGreaterThanOrEqual(ink.minY, 30 + bounds.minY - 1)
        XCTAssertLessThanOrEqual(ink.maxY, 30 + bounds.maxY + 1)
        XCTAssertGreaterThan(ink.maxY, 30 + bounds.maxY / 2, "the capitals reach up from the baseline")
        // In the line's colour.
        var reddest: (b: UInt8, g: UInt8, r: UInt8, a: UInt8) = (0, 0, 0, 0)
        for y in 0..<bitmap.height { for x in 0..<bitmap.width where bitmap.pixel(x, y).a > reddest.a { reddest = bitmap.pixel(x, y) } }
        XCTAssertEqual(reddest.r, reddest.a)
        XCTAssertEqual(reddest.g, 0)
        XCTAssertEqual(reddest.b, 0)
    }

    /// The text matrix places the line too, and the graphics state does not keep it.
    func testTheTextMatrixIsNotPartOfTheGraphicsState() throws {
        let bitmap = Bitmap(width: 300, height: 120)
        bitmap.context.saveGState()
        bitmap.context.textMatrix = CGAffineTransform(translationX: 150, y: 70)
        bitmap.context.restoreGState()
        XCTAssertEqual(bitmap.context.textPosition, CGPoint(x: 150, y: 70))
        CTLineDraw(line("x", color: red), bitmap.context)
        let ink = try XCTUnwrap(bitmap.inked)
        XCTAssertGreaterThanOrEqual(ink.minX, 148)
        XCTAssertGreaterThanOrEqual(ink.minY, 69)
    }

    /// A truncated line draws within its width, with the ellipsis.
    func testATruncatedLineDrawsWithinItsWidth() throws {
        let bitmap = Bitmap(width: 400, height: 60)
        let full = line("A line that is far too long for its place", color: red)
        let truncated = try XCTUnwrap(CTLineCreateTruncatedLine(full, 120, .end, line("\u{2026}")))
        bitmap.context.textPosition = CGPoint(x: 10, y: 20)
        CTLineDraw(truncated, bitmap.context)
        let ink = try XCTUnwrap(bitmap.inked)
        XCTAssertLessThanOrEqual(ink.maxX, 10 + 120 + 1)
        XCTAssertGreaterThan(ink.width, 60, "most of the width is used")
    }

    /// Without a font a line is in the system's font at 12 points; without a colour, black.
    func testALineWithoutAttributesIsTwelvePointsAndBlack() throws {
        let plain = CTLineCreateWithAttributedString(NSAttributedString(string: "Hello"))
        let twelve = CTLineGetBoundsWithOptions(line("Hello", size: 12), [])
        XCTAssertEqual(CTLineGetBoundsWithOptions(plain, []), twelve)
        let bitmap = Bitmap(width: 200, height: 40)
        bitmap.context.textPosition = CGPoint(x: 5, y: 15)
        CTLineDraw(plain, bitmap.context)
        _ = try XCTUnwrap(bitmap.inked)
        for y in 0..<bitmap.height {
            for x in 0..<bitmap.width {
                let p = bitmap.pixel(x, y)
                XCTAssertTrue(p.r == 0 && p.g == 0 && p.b == 0, "(\(x), \(y)) is not black")
            }
        }
    }
}
