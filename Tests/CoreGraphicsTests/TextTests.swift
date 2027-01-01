import XCTest
import WSUCoreGraphics

/// Text laid out and drawn by a bitmap context (Text.swift), checked by its
/// pixels: where the ink is, in which colour, and how it agrees with the
/// measurement. Memory rows count from the top; Core Graphics's Y from the
/// bottom.
final class TextTests: XCTestCase {
    private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    private let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    private let blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    private let body = CGTextFont(size: 13)
    private let quick = "The quick brown fox jumps over the lazy dog"
    private let unbounded = CGSize(width: CGFloat.infinity, height: CGFloat.infinity)

    private func context(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: rgb,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    /// Memory bytes R, G, B, A of a pixel.
    private func pixel(_ context: CGContext, _ x: Int, _ y: Int) -> [Int] {
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        let start = y * context.bytesPerRow + x * 4
        return (0..<4).map { Int(bytes[start + $0]) }
    }

    /// The pixels with ink (alpha above `threshold`), as a rectangle in
    /// memory coordinates (top-left origin; `maxX` and `maxY` are one past
    /// the last pixel), or nil when there are none.
    private func ink(_ context: CGContext, threshold: Int = 40, in area: CGRect? = nil) -> CGRect? {
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
        let area = area ?? CGRect(x: 0, y: 0, width: context.width, height: context.height)
        for y in Int(area.minY)..<Int(area.maxY) {
            for x in Int(area.minX)..<Int(area.maxX) where pixel(context, x, y)[3] > threshold {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard minX <= maxX else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// The memory rows that have ink, as runs of consecutive rows.
    private func inkBands(_ context: CGContext) -> [ClosedRange<Int>] {
        var bands: [ClosedRange<Int>] = []
        for y in 0..<context.height {
            let has = (0..<context.width).contains { pixel(context, $0, y)[3] > 40 }
            guard has else { continue }
            if let last = bands.last, last.upperBound == y - 1 {
                bands[bands.count - 1] = last.lowerBound...y
            } else {
                bands.append(y...y)
            }
        }
        return bands
    }

    private func runs(_ text: String, _ font: CGTextFont? = nil, color: CGColor? = nil) -> [CGTextRun] {
        [CGTextRun(text, font: font ?? body, color: color ?? red)]
    }

    // MARK: Where the text goes

    func testTextHangsFromTheTopOfItsBoxInAnUnflippedContext() {
        let c = context(120, 60)
        let size = CGContext.measureText(runs("Hello"), options: CGTextOptions(), proposed: unbounded)
        // Box from y 10 to 10 + height, Y up: its top is at memory row 60 - (10 + height).
        let box = CGRect(x: 20, y: 10, width: size.width, height: size.height)
        c.drawText(runs("Hello"), options: CGTextOptions(), in: box, flipped: false)
        let found = ink(c)!
        let top = 60 - box.maxY, bottom = 60 - box.minY
        XCTAssertGreaterThanOrEqual(found.minY, top - 1)
        XCTAssertLessThanOrEqual(found.maxY, bottom + 1)
        XCTAssertGreaterThanOrEqual(found.minX, 19)
        XCTAssertLessThanOrEqual(found.maxX, 20 + size.width + 1)
        // Cap height starts about a fifth of the way down a 13-point line.
        XCTAssertEqual(found.minY - top, 3, accuracy: 2)
    }

    func testAFlippedContextDrawsTheSamePixelsUpright() {
        // The same box on the device, described in a space with Y up and in
        // one with Y down (an AppKit flipped context's transform).
        let up = context(120, 60), down = context(120, 60)
        let size = CGContext.measureText(runs("Tg"), options: CGTextOptions(), proposed: unbounded)
        up.drawText(runs("Tg"), options: CGTextOptions(), in: CGRect(x: 30, y: 20, width: size.width, height: size.height),
                    flipped: false)
        down.translateBy(x: 0, y: 60)
        down.scaleBy(x: 1, y: -1)
        down.drawText(runs("Tg"), options: CGTextOptions(), in: CGRect(x: 30, y: 60 - 20 - size.height, width: size.width,
                                                                       height: size.height), flipped: true)
        var different = 0
        for y in 0..<60 { for x in 0..<120 where pixel(up, x, y) != pixel(down, x, y) { different += 1 } }
        XCTAssertEqual(different, 0)
        // Upright, either way: a T's bar is the top of its ink, its stem the
        // bottom.
        for flipped in [false, true] {
            let t = context(60, 60)
            if flipped {
                t.translateBy(x: 0, y: 60)
                t.scaleBy(x: 1, y: -1)
            }
            t.drawText([CGTextRun("T", font: CGTextFont(size: 30), color: red)], options: CGTextOptions(),
                       in: CGRect(x: 10, y: 10, width: 40, height: 40), flipped: flipped)
            let found = ink(t)!
            let width = { (row: Int) in (0..<60).filter { self.pixel(t, $0, row)[3] > 40 }.count }
            XCTAssertGreaterThan(width(Int(found.minY)), width(Int(found.maxY) - 1) + 5, "flipped \(flipped)")
        }
    }

    func testGlyphsComeOutInTheirColour() {
        let c = context(100, 40)
        c.drawText([CGTextRun("HH", font: CGTextFont(size: 24, weight: 700), color: red),
                    CGTextRun("HH", font: CGTextFont(size: 24, weight: 700), color: blue)],
                   options: CGTextOptions(), in: CGRect(x: 4, y: 4, width: 92, height: 32), flipped: false)
        let found = ink(c)!
        let middle = Int(found.midY)
        let solid = (Int(found.minX)...Int(found.maxX)).map { pixel(c, $0, middle) }.filter { $0[3] == 255 }
        XCTAssertTrue(solid.contains([255, 0, 0, 255]), "the first run is red")
        XCTAssertTrue(solid.contains([0, 0, 255, 255]), "the second run is blue")
        XCTAssertFalse(solid.contains { $0 != [255, 0, 0, 255] && $0 != [0, 0, 255, 255] }, "solid ink is one of the two")
        let firstBlue = solid.firstIndex(of: [0, 0, 255, 255])!, lastRed = solid.lastIndex(of: [255, 0, 0, 255])!
        XCTAssertLessThan(lastRed, firstBlue, "red comes before blue")
    }

    func testTheContextsAlphaClipAndTransformApply() {
        let options = CGTextOptions()
        let font = CGTextFont(size: 20, weight: 700)
        let measured = CGContext.measureText(runs("HHHH", font), options: options, proposed: unbounded)
        let box = CGRect(x: 10, y: 10, width: measured.width, height: measured.height)

        let faded = context(120, 50)
        faded.setAlpha(0.5)
        faded.drawText(runs("HHHH", font), options: options, in: box, flipped: false)
        let alphas = (0..<50).flatMap { y in (0..<120).map { pixel(faded, $0, y)[3] } }
        XCTAssertEqual(Double(alphas.max()!), 127.5, accuracy: 2, "the context's alpha halves the ink")

        let clipped = context(120, 50)
        clipped.clip(to: CGRect(x: 0, y: 0, width: 30, height: 50))
        clipped.drawText(runs("HHHH", font), options: options, in: box, flipped: false)
        XCTAssertLessThanOrEqual(ink(clipped)!.maxX, 30, "nothing right of the clip")
        XCTAssertNotNil(ink(clipped, in: CGRect(x: 10, y: 0, width: 20, height: 50)), "ink left of it")

        // Scaled twice: twice the ink. Turned a quarter: as high as it was wide.
        let plain = context(240, 240), scaled = context(240, 240), turned = context(240, 240)
        plain.drawText(runs("HHHH", font), options: options, in: box, flipped: false)
        scaled.scaleBy(x: 2, y: 2)
        scaled.drawText(runs("HHHH", font), options: options, in: box, flipped: false)
        turned.translateBy(x: 120, y: 120)
        turned.rotate(by: .pi / 2)
        turned.drawText(runs("HHHH", font), options: options, in: CGRect(origin: .zero, size: measured), flipped: false)
        let one = ink(plain)!, two = ink(scaled)!, quarter = ink(turned)!
        XCTAssertEqual(two.width, one.width * 2, accuracy: 3)
        XCTAssertEqual(two.height, one.height * 2, accuracy: 3)
        XCTAssertEqual(quarter.height, one.width, accuracy: 2)
        XCTAssertEqual(quarter.width, one.height, accuracy: 2)
        // A quarter turn anticlockwise (Y up) takes the text's left end to
        // the bottom, and its top (the box's maxY side) to the left of x 120.
        XCTAssertLessThanOrEqual(quarter.maxX, 121)
        XCTAssertGreaterThanOrEqual(quarter.minY, 120 - measured.width - 1, "the text runs up from y 120")
    }

    // MARK: Layout

    func testTextWrapsAtTheBoxWidthAndMeasuresWhatItDraws() {
        let c = context(140, 120)
        let proposed = CGSize(width: 100, height: CGFloat.infinity)
        let measured = CGContext.measureText(runs(quick), options: CGTextOptions(), proposed: proposed)
        XCTAssertEqual(measured.height, 46.80078125, "three lines of 13-point Segoe UI Variable, 15.6 each")
        XCTAssertLessThanOrEqual(measured.width, 100)
        c.drawText(runs(quick), options: CGTextOptions(), in: CGRect(x: 10, y: 120 - 10 - 100, width: 100, height: 100),
                   flipped: false)
        XCTAssertEqual(inkBands(c).count, 3, "three lines of ink")
        let found = ink(c)!
        XCTAssertGreaterThanOrEqual(found.minX, 10)
        XCTAssertLessThanOrEqual(found.maxX, 10 + measured.width + 1, "no ink past the measured width")
        XCTAssertGreaterThan(found.maxX, 10 + measured.width - 4, "ink reaches the measured width")
        XCTAssertGreaterThanOrEqual(found.minY, 10)
        XCTAssertLessThanOrEqual(found.maxY, 10 + measured.height + 1, "no ink below the measured height")
    }

    func testABoxShowsOnlyTheLinesThatFitWhole() {
        let c = context(140, 80)
        // A line is 15.6 high: 40 holds two of the three.
        c.drawText(runs(quick), options: CGTextOptions(), in: CGRect(x: 10, y: 30, width: 100, height: 40), flipped: false)
        XCTAssertEqual(inkBands(c).count, 2)
        XCTAssertEqual(CGContext.measureText(runs(quick), options: CGTextOptions(), proposed: CGSize(width: 100, height: 40)).height,
                       31.203125)
    }

    func testTruncationAndClipping() {
        let font = body
        let width: CGFloat = 80
        func drawn(_ truncation: CGTextOptions.Truncation) -> CGContext {
            let c = context(140, 40)
            c.drawText(runs(quick, font), options: CGTextOptions(lineLimit: 1, truncation: truncation),
                       in: CGRect(x: 10, y: 10, width: width, height: 20), flipped: false)
            return c
        }
        for truncation in [CGTextOptions.Truncation.tail, .head, .middle, .clip] {
            let c = drawn(truncation)
            let found = ink(c)!
            XCTAssertEqual(inkBands(c).count, 1, "\(truncation): one line")
            XCTAssertLessThanOrEqual(found.maxX, 10 + width + 1, "\(truncation): nothing past the box")
            XCTAssertGreaterThan(found.maxX, 10 + width - 12, "\(truncation): the line reaches the box's end")
        }
        // The clipped line is cut mid-glyph at the box's edge: ink right up
        // to it, in the column just inside.
        let clipped = drawn(.clip)
        XCTAssertNotNil(ink(clipped, in: CGRect(x: 10 + width - 3, y: 0, width: 3, height: 40)))
        XCTAssertNil(ink(clipped, in: CGRect(x: 10 + width + 1, y: 0, width: 40, height: 40)))
        // Tail truncation ends in an ellipsis: three dots, low on the line.
        let tail = drawn(.tail)
        let found = ink(tail)!
        let dots = ink(tail, in: CGRect(x: found.maxX - 8, y: 0, width: 9, height: 40))!
        XCTAssertGreaterThan(dots.minY, found.minY + 6, "the end of the line is low dots, not letters")
        XCTAssertEqual(CGContext.measureText(runs(quick, font), options: CGTextOptions(lineLimit: 1),
                                             proposed: CGSize(width: width, height: CGFloat.infinity)).width, width,
                       "a truncated line measures the whole width")
    }

    func testAlignment() {
        func inkFor(_ alignment: CGTextOptions.Alignment) -> CGRect {
            let c = context(200, 30)
            c.drawText(runs("Centred"), options: CGTextOptions(alignment: alignment),
                       in: CGRect(x: 0, y: 5, width: 200, height: 20), flipped: false)
            return ink(c)!
        }
        let leading = inkFor(.leading), center = inkFor(.center), trailing = inkFor(.trailing)
        XCTAssertLessThan(leading.minX, 3)
        XCTAssertEqual(center.midX, 100, accuracy: 2)
        XCTAssertGreaterThan(trailing.maxX, 196)
        XCTAssertEqual(leading.width, trailing.width, accuracy: 1)
    }

    func testABackgroundFillsItsRunOnEachLine() {
        func marked(_ before: String, _ text: String, _ after: String) -> [CGTextRun] {
            [CGTextRun(before, font: body, color: red), CGTextRun(text, font: body, color: red, backgroundColor: blue),
             CGTextRun(after, font: body, color: red)]
        }
        func width(_ text: String) -> CGFloat { CGContext.measureText(runs(text), options: CGTextOptions(), proposed: unbounded).width }
        let one = marked("before ", "marked", " after"), line = CGContext.measureText(one, options: CGTextOptions(), proposed: unbounded)
        XCTAssertEqual(line, CGContext.measureText(runs("before marked after"), options: CGTextOptions(), proposed: unbounded),
                       "a background takes no space")
        let boxes = CGContext.textBackgrounds(one, options: CGTextOptions(), size: line)
        XCTAssertEqual(boxes.count, 1)
        XCTAssertEqual(boxes[0].color, blue)
        XCTAssertEqual(boxes[0].rect.minX, width("before x") - width("x"), accuracy: 0.1)
        XCTAssertEqual(boxes[0].rect.width, width("marked"), accuracy: 0.1)
        XCTAssertEqual(boxes[0].rect.minY, 0)
        XCTAssertEqual(boxes[0].rect.height, line.height, accuracy: 0.01)
        XCTAssertTrue(CGContext.textBackgrounds(runs("none"), options: CGTextOptions(), size: line).isEmpty)

        // Under the letters, from the top of the line to its bottom.
        let c = context(160, 40)
        c.drawText(one, options: CGTextOptions(), in: CGRect(x: 10, y: 10, width: line.width, height: line.height), flipped: false)
        let left = 10 + Int(boxes[0].rect.minX.rounded(.up)), right = 10 + Int(boxes[0].rect.maxX)
        let top = 40 - 10 - Int(line.height)
        for x in left..<right { XCTAssertEqual(pixel(c, x, top), [0, 0, 255, 255], "column \(x)") }
        XCTAssertEqual(pixel(c, left - 3, top)[3], 0)
        XCTAssertEqual(pixel(c, right + 3, top)[3], 0)
        XCTAssertTrue((left..<right).contains { pixel(c, $0, top + 8)[0] > 200 }, "the letters are over it")

        // On every line the run is on, without the spacing between lines and
        // the space the line was broken at.
        let wrapped = CGTextOptions(lineSpacing: 6), room = width("xx marked text") + 1
        let lines = CGContext.textBackgrounds(marked("xx ", "marked text goes on", " xx"), options: wrapped,
                                              size: CGSize(width: room, height: 200))
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].rect.maxX, width("xx marked text"), accuracy: 0.1)
        XCTAssertEqual(lines[1].rect.minX, 0, accuracy: 0.1)
        XCTAssertEqual(lines[1].rect.width, width("goes on"), accuracy: 0.1)
        XCTAssertEqual(lines[1].rect.minY - lines[0].rect.maxY, 6, accuracy: 0.01)

        // Nor is the white space the text ends in, or a line ends in before a line break.
        let ends = CGContext.textBackgrounds([CGTextRun("one  \ntwo  ", font: body, color: red, backgroundColor: blue)],
                                             options: CGTextOptions(), size: CGSize(width: 200, height: 40))
        XCTAssertEqual(ends.count, 2)
        XCTAssertEqual(ends[0].rect.width, width("one"), accuracy: 0.1)
        XCTAssertEqual(ends[1].rect.width, width("two"), accuracy: 0.1)

        // Two fonts side by side in one colour are filled without a seam.
        let bold = CGTextFont(size: 13, weight: 700)
        let pair = CGContext.textBackgrounds([CGTextRun("one", font: body, color: red, backgroundColor: blue),
                                              CGTextRun("two", font: bold, color: red, backgroundColor: blue)],
                                             options: CGTextOptions(), size: CGSize(width: 200, height: 20))
        XCTAssertEqual(pair.count, 1)
    }

    func testABackgroundIsOnlyWhereItsTextShows() {
        let text = [CGTextRun("The quick ", font: body, color: red), CGTextRun("brown", font: body, color: red, backgroundColor: blue),
                    CGTextRun(" fox jumps over the lazy ", font: body, color: red), CGTextRun("dog", font: body, color: red, backgroundColor: blue)]
        func boxes(_ truncation: CGTextOptions.Truncation, _ width: CGFloat) -> [CGRect] {
            CGContext.textBackgrounds(text, options: CGTextOptions(lineLimit: 1, truncation: truncation), size: CGSize(width: width, height: 20))
                .map(\.rect)
        }
        let whole = boxes(.tail, 400)
        XCTAssertEqual(whole.count, 2)
        XCTAssertEqual(boxes(.tail, 130), [whole[0]], "the end is cut off, its background with it")
        XCTAssertTrue(boxes(.tail, 50).isEmpty)
        let head = boxes(.head, 130)
        XCTAssertEqual(head.count, 1)
        XCTAssertEqual(head[0].width, whole[1].width, accuracy: 0.1)
        XCTAssertLessThanOrEqual(head[0].maxX, 130.1)
        XCTAssertGreaterThan(head[0].minX, 90)
        XCTAssertEqual(boxes(.middle, 200).count, 2)

        // The ellipsis of a line that is cut has the background of the text it stands for.
        let cut = boxes(.tail, whole[0].maxX + 2)
        XCTAssertEqual(cut.count, 1)
        XCTAssertEqual(cut[0].minX, whole[0].minX, accuracy: 0.1)
        let c = context(120, 20)
        c.drawText(text, options: CGTextOptions(lineLimit: 1), in: CGRect(x: 0, y: 0, width: whole[0].maxX + 2, height: 20), flipped: false)
        let letters = context(120, 20)
        letters.drawText(text.map { CGTextRun($0.text, font: $0.font, color: $0.color) }, options: CGTextOptions(lineLimit: 1),
                         in: CGRect(x: 0, y: 0, width: whole[0].maxX + 2, height: 20), flipped: false)
        XCTAssertEqual(pixel(c, Int(ink(letters)!.maxX) - 1, 1), [0, 0, 255, 255], "behind the last dot")

        let word = CGContext.measureText(runs("The quick"), options: CGTextOptions(), proposed: unbounded).width
        let dots = CGContext.measureText(runs("\u{2026}"), options: CGTextOptions(), proposed: unbounded).width
        func beside(_ first: (String, CGColor?), _ second: (String, CGColor?), _ truncation: CGTextOptions.Truncation) -> [CGRect] {
            CGContext.textBackgrounds([first, second].map { CGTextRun($0.0, font: body, color: red, backgroundColor: $0.1) },
                                      options: CGTextOptions(lineLimit: 1, truncation: truncation),
                                      size: CGSize(width: word + dots + 2, height: 20)).map(\.rect)
        }
        let ends = beside(("The quick", blue), (" brown fox jumps", nil), .tail)
        XCTAssertEqual(ends.count, 1)
        XCTAssertEqual(ends[0].maxX, word, accuracy: 0.1, "not behind the ellipsis")
        let begins = beside(("The quick", nil), (" brown fox jumps", blue), .tail)
        XCTAssertEqual(begins.count, 1)
        XCTAssertEqual(begins[0].minX, word, accuracy: 0.1)
        XCTAssertEqual(begins[0].width, dots, accuracy: 0.1)
        let after = beside(("jumps over the ", nil), ("The quick", blue), .head)
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after[0].minX, dots, accuracy: 0.1)
        XCTAssertEqual(after[0].width, word, accuracy: 0.1)

        // Clipped text's backgrounds end at the box.
        let clipped = boxes(.clip, whole[0].midX)
        XCTAssertEqual(clipped.count, 1)
        XCTAssertEqual(clipped[0].maxX, whole[0].midX, accuracy: 0.01)
    }

    func testWhiteSpaceAtTheEndsOfLinesCountsWhenAsked() {
        func width(_ text: String, counts: Bool) -> CGFloat {
            CGContext.measureText(runs(text), options: CGTextOptions(), proposed: unbounded, countsTrailingWhitespace: counts).width
        }
        let space = width("a b", counts: false) - width("ab", counts: false)
        XCTAssertGreaterThan(space, 2)
        XCTAssertEqual(width("ab  ", counts: false), width("ab", counts: false))
        XCTAssertEqual(width("ab  ", counts: true), width("ab", counts: false) + 2 * space, accuracy: 0.1)
        XCTAssertEqual(width("ab  \na", counts: true), width("ab", counts: false) + 2 * space, accuracy: 0.1)
        XCTAssertEqual(width("a b", counts: true), width("a b", counts: false))
    }

    func testDecorationsLineSpacingAndMixedSizes() {
        // An underline is a line of ink under the whole run.
        let plain = context(120, 40), underlined = context(120, 40)
        let box = CGRect(x: 10, y: 10, width: 100, height: 20)
        plain.drawText(runs("over"), options: CGTextOptions(), in: box, flipped: false)
        underlined.drawText([CGTextRun("over", font: body, color: red, isUnderlined: true)], options: CGTextOptions(),
                            in: box, flipped: false)
        let extra = ink(underlined)!.maxY - ink(plain)!.maxY
        XCTAssertGreaterThan(extra, 0, "the underline is below the letters")
        let underline = Int(ink(underlined)!.maxY) - 1
        XCTAssertGreaterThan((0..<120).filter { pixel(underlined, $0, underline)[3] > 100 }.count, 20)

        // Spacing goes between lines: two lines 4 points further apart.
        let spaced = CGContext.measureText(runs("One\nTwo"), options: CGTextOptions(lineSpacing: 4),
                                           proposed: unbounded)
        XCTAssertEqual(spaced.height, 2 * 15.6015625 + 4, accuracy: 0.01)
        let c = context(80, 60)
        c.drawText(runs("One\nTwo"), options: CGTextOptions(lineSpacing: 4), in: CGRect(x: 5, y: 5, width: 70, height: 50),
                   flipped: false)
        let bands = inkBands(c)
        XCTAssertEqual(bands.count, 2)

        // Lines of different sizes are as high as their own fonts need, and
        // each is drawn where that puts it.
        let small = CGTextFont(size: 11), large = CGTextFont(size: 22)
        let mixed = [CGTextRun("small text that wraps ", font: small, color: red), CGTextRun("LARGE", font: large, color: red)]
        let size = CGContext.measureText(mixed, options: CGTextOptions(), proposed: CGSize(width: 90, height: CGFloat.infinity))
        XCTAssertEqual(size.height, 13.203125 * 2 + 26.40234375, accuracy: 0.01)
        let m = context(120, 80)
        m.drawText(mixed, options: CGTextOptions(), in: CGRect(x: 5, y: 80 - 5 - size.height, width: 90, height: size.height),
                   flipped: false)
        let lines = inkBands(m)
        XCTAssertEqual(lines.count, 3)
        // The large line's capitals start 0.9 em - cap height below its top,
        // its top 2 x 13.2 below the box's.
        XCTAssertEqual(Double(lines[2].lowerBound), 5 + 26.4 + 19.8 - 15.5, accuracy: 2)
        XCTAssertLessThanOrEqual(Double(lines[2].upperBound), 5 + size.height + 1)
        XCTAssertLessThan(lines[0].upperBound, 5 + 14, "the first line is a small one")
    }

    func testGrayAndAlphaOnlyContextsTakeText() {
        let gray = CGContext(data: nil, width: 60, height: 30, bitsPerComponent: 8, bytesPerRow: 60,
                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        gray.setFillColor(gray: 1, alpha: 1)
        gray.fill(CGRect(x: 0, y: 0, width: 60, height: 30))
        gray.drawText([CGTextRun("Hi", font: CGTextFont(size: 18, weight: 700), color: CGColor(gray: 0, alpha: 1))],
                      options: CGTextOptions(), in: CGRect(x: 5, y: 3, width: 50, height: 24), flipped: false)
        let grayBytes = UnsafeBufferPointer(start: gray.data!.assumingMemoryBound(to: UInt8.self), count: 60 * 30)
        XCTAssertEqual(grayBytes.min(), 0, "black ink on white")

        let mask = CGContext(data: nil, width: 60, height: 30, bitsPerComponent: 8, bytesPerRow: 60,
                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)!
        mask.drawText([CGTextRun("Hi", font: CGTextFont(size: 18, weight: 700), color: red)], options: CGTextOptions(),
                      in: CGRect(x: 5, y: 3, width: 50, height: 24), flipped: false)
        let maskBytes = UnsafeBufferPointer(start: mask.data!.assumingMemoryBound(to: UInt8.self), count: 60 * 30)
        XCTAssertEqual(maskBytes.max(), 255, "the glyphs' coverage")
    }

    func testColourFontsDrawInTheirColours() {
        let c = context(60, 50)
        c.drawText([CGTextRun("\u{1F600}", font: CGTextFont(size: 28), color: CGColor(gray: 0, alpha: 1))],
                   options: CGTextOptions(), in: CGRect(x: 5, y: 5, width: 50, height: 40), flipped: false)
        var coloured = 0
        for y in 0..<50 {
            for x in 0..<60 {
                let p = pixel(c, x, y)
                if p[3] == 255, abs(p[0] - p[2]) > 60 { coloured += 1 }
            }
        }
        XCTAssertGreaterThan(coloured, 50, "an emoji is drawn in its own colours, not the run's black")
    }

    func testTheDirectWriteMirrorsHaveTheSDKSizes() {
        XCTAssertTrue(DWrite.mirrorsHaveTheSDKSizes)
    }

    func testFontsResolveAsTheBridgeResolvesThem() {
        let infinite = CGSize(width: CGFloat.infinity, height: CGFloat.infinity)
        // A family that is not installed is the system font.
        XCTAssertEqual(CGContext.measureText(runs("Fallback", CGTextFont(family: "No Such Family WSU", size: 14)),
                                             options: CGTextOptions(), proposed: infinite),
                       CGContext.measureText(runs("Fallback", CGTextFont(size: 14)), options: CGTextOptions(),
                                             proposed: infinite))
        // A font with an optical-size axis: 0.9 em above the baseline, 1.2 em a line.
        XCTAssertEqual(CGContext.textFirstBaseline(runs("Title", CGTextFont(size: 20)), options: CGTextOptions(),
                                                   proposed: infinite), 18, accuracy: 1e-6)
        XCTAssertEqual(CGContext.measureText(runs("Title", CGTextFont(size: 20)), options: CGTextOptions(),
                                             proposed: infinite).height, 24)
        // Arial: its ascent, then its descent and line gap.
        let arial = CGContext.measureText(runs("Arial", CGTextFont(family: "Arial", size: 15)), options: CGTextOptions(),
                                          proposed: infinite)
        XCTAssertEqual(arial.height, 17.25, accuracy: 0.01)
        // Digits of equal width.
        let ones = CGContext.measureText(runs("1111", CGTextFont(size: 13, hasMonospacedDigits: true)),
                                         options: CGTextOptions(), proposed: infinite)
        let zeros = CGContext.measureText(runs("0000", CGTextFont(size: 13, hasMonospacedDigits: true)),
                                          options: CGTextOptions(), proposed: infinite)
        XCTAssertEqual(ones.width, zeros.width, accuracy: 0.01)
        XCTAssertNotEqual(CGContext.measureText(runs("1111"), options: CGTextOptions(), proposed: infinite).width,
                          CGContext.measureText(runs("0000"), options: CGTextOptions(), proposed: infinite).width)
        XCTAssertEqual(CGContext.measureText([], options: CGTextOptions(), proposed: infinite), .zero)
    }
}
