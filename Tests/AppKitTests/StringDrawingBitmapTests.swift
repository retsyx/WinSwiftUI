@testable import WSUAppKit
import XCTest

// AppKit's string drawing into a bitmap: drawn by Core Graphics's text engine
// where a Mac puts it, in flipped and unflipped contexts, and measured by the
// same engine while such a context is current. None of these needs a
// platform but the sizes measured with no such context.

final class StringDrawingBitmapTests: XCTestCase {
    private let unbounded = CGSize(width: CGFloat.infinity, height: CGFloat.infinity)

    private func bitmap(_ width: Int, _ height: Int) throws -> NSBitmapImageRep {
        try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    }

    /// Draws with `context` current.
    private func drawing(in context: NSGraphicsContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// A flipped context over a bitmap: Y down from its top, as a flipped
    /// view's drawing is.
    private func flippedContext(_ rep: NSBitmapImageRep) throws -> NSGraphicsContext {
        let cg = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep)).cgContext
        cg.translateBy(x: 0, y: CGFloat(rep.pixelsHigh))
        cg.scaleBy(x: 1, y: -1)
        return NSGraphicsContext(cgContext: cg, flipped: true)
    }

    private func alpha(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> Int {
        Int(rep.bitmapData![y * rep.bytesPerRow + x * 4 + 3])
    }

    /// The pixels with ink, top-left origin, `maxX` and `maxY` one past the
    /// last.
    private func ink(_ rep: NSBitmapImageRep, in area: CGRect? = nil) -> CGRect? {
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
        let area = area ?? CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh)
        for y in Int(area.minY)..<Int(area.maxY) {
            for x in Int(area.minX)..<Int(area.maxX) where alpha(rep, x, y) > 40 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard minX <= maxX else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    private func inkLines(_ rep: NSBitmapImageRep) -> Int {
        var lines = 0, previous = false
        for y in 0..<rep.pixelsHigh {
            let has = (0..<rep.pixelsWide).contains { alpha(rep, $0, y) > 40 }
            if has && !previous { lines += 1 }
            previous = has
        }
        return lines
    }

    private let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1),
    ]
    private let quick = "The quick brown fox jumps over the lazy dog"

    // MARK: Where strings go

    func testDrawAtPutsTheBoxsBottomLeftOnThePointUnflippedAndItsTopLeftFlipped() throws {
        let up = try bitmap(120, 60), down = try bitmap(120, 60)
        var size = NSSize.zero
        drawing(in: try XCTUnwrap(NSGraphicsContext(bitmapImageRep: up))) {
            size = ("Hello" as NSString).size(withAttributes: attributes)
            ("Hello" as NSString).draw(at: NSPoint(x: 20, y: 10), withAttributes: attributes)
        }
        let hello = [CGTextRun("Hello", font: CGTextFont(size: 13), color: CGColor(gray: 0, alpha: 1))]
        XCTAssertEqual(size, CGContext.measureText(hello, options: CGTextOptions(), proposed: unbounded),
                       "measured by the engine that draws")
        XCTAssertEqual(size.height, 15.6015625)
        // Unflipped: the box spans y 10 to 10 + height, memory rows from the
        // top 60 - 10 - height to 50.
        let upInk = try XCTUnwrap(ink(up))
        XCTAssertGreaterThanOrEqual(upInk.minY, 60 - 10 - size.height)
        XCTAssertLessThanOrEqual(upInk.maxY, 50 + 1)
        XCTAssertEqual(upInk.minX, 20, accuracy: 2)

        // Flipped: the box's top-left is the point, rows 10 to 10 + height.
        drawing(in: try flippedContext(down)) {
            ("Hello" as NSString).draw(at: NSPoint(x: 20, y: 60 - 10 - size.height), withAttributes: attributes)
        }
        XCTAssertEqual(try XCTUnwrap(ink(down)), upInk, "the same place, upright")
        XCTAssertEqual(down.bitmapData.map { Array(UnsafeBufferPointer(start: $0, count: 120 * 60 * 4)) },
                       up.bitmapData.map { Array(UnsafeBufferPointer(start: $0, count: 120 * 60 * 4)) },
                       "the same pixels")
    }

    func testDrawInWrapsFromTheTopOfTheRectangle() throws {
        for flipped in [false, true] {
            let rep = try bitmap(140, 120)
            let context = flipped ? try flippedContext(rep) : try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
            // The rectangle covers memory rows 10 to 110 either way.
            drawing(in: context) {
                (quick as NSString).draw(in: NSRect(x: 10, y: 10, width: 100, height: 100), withAttributes: attributes)
            }
            let found = try XCTUnwrap(ink(rep))
            XCTAssertEqual(inkLines(rep), 3, "flipped \(flipped)")
            XCTAssertEqual(found.minY, 10 + 3, accuracy: 2, "flipped \(flipped): from the top")
            XCTAssertLessThanOrEqual(found.maxY, 10 + 47, "flipped \(flipped)")
            XCTAssertLessThanOrEqual(found.maxX, 111, "flipped \(flipped)")
        }
        // A rectangle two lines high shows two lines.
        let short = try bitmap(140, 60)
        drawing(in: try XCTUnwrap(NSGraphicsContext(bitmapImageRep: short))) {
            (quick as NSString).draw(in: NSRect(x: 10, y: 10, width: 100, height: 40), withAttributes: attributes)
        }
        XCTAssertEqual(inkLines(short), 2)
    }

    func testDrawWithOptionsTakesTheBaselineOrTheLineFragmentOrigin() throws {
        let string = NSAttributedString(string: "HHH", attributes: attributes)
        // Without the line fragment origin, the point is the baseline: the
        // capitals stand on it.
        for flipped in [false, true] {
            let rep = try bitmap(100, 60)
            let context = flipped ? try flippedContext(rep) : try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
            let baseline: CGFloat = flipped ? 40 : 20 // memory row 40 either way
            drawing(in: context) { string.draw(with: NSRect(x: 10, y: baseline, width: 0, height: 0)) }
            let found = try XCTUnwrap(ink(rep))
            XCTAssertEqual(found.maxY, 40, accuracy: 1, "flipped \(flipped): capitals stand on the baseline")
            XCTAssertEqual(found.height, 9.5, accuracy: 1.5, "flipped \(flipped): a 13-point capital is 9.5 high")
        }
        // With it, the rectangle's origin is the corner of the text's box,
        // which sits above it unflipped.
        let rep = try bitmap(100, 60)
        var bounds = NSRect.zero
        drawing(in: try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))) {
            bounds = string.boundingRect(with: NSSize(width: 100, height: 0), options: .usesLineFragmentOrigin)
            string.draw(with: NSRect(x: 10, y: 10, width: 100, height: 0), options: .usesLineFragmentOrigin)
        }
        XCTAssertEqual(bounds.height, 15.6015625)
        let found = try XCTUnwrap(ink(rep))
        XCTAssertLessThanOrEqual(found.maxY, 50 + 1)
        XCTAssertGreaterThanOrEqual(found.minY, 50 - bounds.height)
    }

    func testBoundingRectAndSizeComeFromTheEngineWhileABitmapContextIsCurrent() throws {
        let rep = try bitmap(10, 10)
        let string = NSAttributedString(string: quick, attributes: attributes)
        let runs = [CGTextRun(quick, font: CGTextFont(size: 13), color: CGColor(gray: 0, alpha: 1))]
        drawing(in: try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))) {
            let wrapped = string.boundingRect(with: NSSize(width: 100, height: 0), options: .usesLineFragmentOrigin)
            XCTAssertEqual(wrapped.origin, .zero)
            XCTAssertEqual(wrapped.size, CGContext.measureText(runs, options: CGTextOptions(),
                                                               proposed: CGSize(width: 100, height: CGFloat.infinity)))
            let line = string.boundingRect(with: .zero, options: [])
            XCTAssertEqual(line.minY, -(15.6015625 - 11.7), accuracy: 0.01, "the descent below the baseline, negated")
            XCTAssertEqual(line.size, string.size())
        }
    }

    // MARK: What is honoured

    func testColourAndAttributesAreTheTextElementsOnes() throws {
        // Text in a colour is that colour where it is solid, as a fill of the
        // same colour is.
        let rep = try bitmap(140, 60)
        let grey = NSColor(calibratedWhite: 0.13, alpha: 1)
        drawing(in: try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))) {
            grey.setFill()
            NSRect(x: 0, y: 0, width: 4, height: 4).fill()
            ("HHH" as NSString).draw(at: NSPoint(x: 20, y: 20), withAttributes: [
                .font: NSFont.systemFont(ofSize: 20, weight: .bold), .foregroundColor: grey,
            ])
        }
        let filled = try XCTUnwrap(rep.colorAt(x: 1, y: 58))
        let found = try XCTUnwrap(ink(rep, in: CGRect(x: 10, y: 0, width: 130, height: 50)))
        let solid = (Int(found.minX)..<Int(found.maxX)).compactMap { rep.colorAt(x: $0, y: Int(found.midY)) }
            .filter { $0.alphaComponent == 1 }
        XCTAssertFalse(solid.isEmpty)
        for color in solid { XCTAssertEqual(color, filled) }

        // Alignment and truncation from the paragraph style; an underline.
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let centred = try bitmap(200, 40)
        drawing(in: try XCTUnwrap(NSGraphicsContext(bitmapImageRep: centred))) {
            (quick as NSString).draw(in: NSRect(x: 50, y: 10, width: 100, height: 20), withAttributes: [
                .font: NSFont.systemFont(ofSize: 13), .paragraphStyle: style,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ])
        }
        let line = try XCTUnwrap(ink(centred))
        XCTAssertEqual(inkLines(centred), 1, "one truncated line")
        XCTAssertGreaterThanOrEqual(line.minX, 49)
        XCTAssertLessThanOrEqual(line.maxX, 151)
        // The underline is the row below the letters' middle with the most
        // ink: most of the line's width.
        let widest = (Int(line.midY)..<Int(line.maxY)).map { y in (0..<200).filter { alpha(centred, $0, y) > 40 }.count }
        XCTAssertGreaterThan(widest.max() ?? 0, 70, "an underline across most of the line (not the ellipsis)")
    }

    func testAStringsSizeCountsTheWhiteSpaceItEndsIn() throws {
        try onMainActor {
            installHeadlessPlatform().measuresTextWithDirectWrite = true
            func check() {
                let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12)]
                func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: attributes).width }
                let space = width("a b") - width("ab")
                XCTAssertGreaterThan(space, 2)
                XCTAssertEqual(width("ab   "), width("ab") + 3 * space, accuracy: 0.1)
                XCTAssertEqual(width("   "), 3 * space, accuracy: 0.1)
                XCTAssertEqual(("ab   " as NSString).boundingRect(with: .zero, attributes: attributes).width, width("ab   "))
            }
            check()
            // The same in a context that draws through Core Graphics.
            let rep = try bitmap(20, 20)
            drawing(in: try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))) { check() }
        }
    }

    func testABackgroundColourIsDrawnBehindItsText() throws {
        let text = NSMutableAttributedString(string: "plain marked", attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white,
        ])
        let marked = NSRange(location: 6, length: 6)
        text.addAttribute(.backgroundColor, value: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), range: marked)
        let rep = try bitmap(120, 40)
        var start: CGFloat = 0, size = NSSize.zero
        drawing(in: try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))) {
            size = text.size()
            start = size.width - text.attributedSubstring(from: marked).size().width
            text.draw(at: NSPoint(x: 10, y: 10))
        }
        let row = 40 - 10 - Int(size.height) + 1
        for x in Int(10 + start) + 2..<Int(10 + size.width) - 1 {
            XCTAssertEqual(try XCTUnwrap(rep.colorAt(x: x, y: row)).blueComponent, 1, accuracy: 0.01, "column \(x)")
        }
        XCTAssertEqual(alpha(rep, Int(10 + start) - 3, row), 0)
        XCTAssertEqual(alpha(rep, Int(10 + size.width) + 2, row), 0)
    }

    func testALabelCentredUnderATransformAsLADsOrientationCubeDrawsIt() throws {
        // As ViewportOrientationCube.drawLabel: the label's size, then drawn
        // with its box centred on the transform's origin.
        let rep = try bitmap(184, 184)
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        drawing(in: context) {
            context.cgContext.scaleBy(x: 2, y: 2)
            let transform = NSAffineTransform()
            transform.transformStruct = NSAffineTransformStruct(m11: 1, m12: 0, m21: 0, m22: 1, tX: 46, tY: 46)
            transform.concat()
            let label = NSAttributedString(string: "TOP", attributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .semibold),
                .foregroundColor: NSColor(calibratedWhite: 0.13, alpha: 1),
            ])
            let size = label.size()
            label.draw(at: NSPoint(x: -size.width / 2, y: -size.height / 2))
        }
        let found = try XCTUnwrap(ink(rep))
        XCTAssertEqual(found.midX, 92, accuracy: 2)
        // Capitals sit high in their line box (0.9 em above the baseline,
        // 0.3 below), so their middle is above the box's.
        XCTAssertEqual(found.midY, 92 - 2 * (10.8 / 2 - 8.1 + 6.4 / 2), accuracy: 2)
        var dark = 0
        for y in 0..<184 {
            for x in 0..<184 {
                if let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.95,
                   color.redComponent < 0.3 { dark += 1 }
            }
        }
        XCTAssertGreaterThan(dark, 20, "as LAD's test asks of the label's ink")
    }
}
