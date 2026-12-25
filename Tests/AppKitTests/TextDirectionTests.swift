@testable import WSUAppKit
import WSUPlatform
import XCTest

/// Text that runs from right to left, and text in both directions, in the
/// layout manager: its levels, where its glyphs are, the rectangles around
/// them, and that they are drawn there.
final class TextDirectionTests: XCTestCase {
    private final class RecordingLayoutManager: NSLayoutManager {
        var fills: [(range: NSRange, rects: [NSRect])] = []

        override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                              forCharacterRange charRange: NSRange, color: NSColor) {
            fills.append((charRange, Array(UnsafeBufferPointer(start: rectArray, count: rectCount))))
            super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
        }
    }

    private struct TextSystem {
        let storage: NSTextStorage
        let manager: RecordingLayoutManager
        let container: NSTextContainer

        var lines: [(rect: NSRect, used: NSRect, glyphs: NSRange)] {
            var lines: [(NSRect, NSRect, NSRange)] = []
            manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: storage.length)) { rect, used, _, glyphs, _ in
                lines.append((rect, used, glyphs))
            }
            return lines
        }

        func range(_ part: String) -> NSRange { (storage.string as NSString).range(of: part) }

        /// `rectArray` as an array.
        func rects(_ range: NSRange, within selection: NSRange = NSRange(location: NSNotFound, length: 0)) -> [NSRect] {
            var count = -1
            let rects = manager.rectArray(forCharacterRange: range, withinSelectedCharacterRange: selection, in: container,
                                          rectCount: &count)
            return Array(UnsafeBufferPointer(start: rects, count: count))
        }

        func levels(_ range: NSRange? = nil) -> [UInt8] {
            let range = range ?? NSRange(location: 0, length: storage.length)
            var levels = [UInt8](repeating: 9, count: range.length)
            manager.getGlyphs(in: range, glyphs: nil, properties: nil, characterIndexes: nil, bidiLevels: &levels)
            return levels
        }
    }

    private let font = NSFont.systemFont(ofSize: 13)

    private func lay(_ string: String, width: CGFloat = 300, _ configure: (NSMutableParagraphStyle) -> Void = { _ in },
                     attributes: [NSAttributedString.Key: Any] = [:]) -> TextSystem {
        let style = NSMutableParagraphStyle()
        configure(style)
        let text = NSAttributedString(string: string, attributes: [.font: font, .paragraphStyle: style].merging(attributes) { $1 })
        let storage = NSTextStorage(attributedString: text), manager = RecordingLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        return TextSystem(storage: storage, manager: manager, container: container)
    }

    func testGlyphsAndTheirLevels() {
        let system = lay("Hinge ציר\n12 e\u{301}\t🙂")
        XCTAssertEqual(system.levels(), [0, 0, 0, 0, 0, 0, 1, 1, 1, 0] + Array(repeating: 0, count: 8))
        XCTAssertEqual(system.levels(NSRange(location: 5, length: 3)), [0, 1, 1])
        XCTAssertEqual(lay("הציר abc").levels(), [1, 1, 1, 1, 1, 2, 2, 2])
        XCTAssertEqual(lay("abc", { $0.baseWritingDirection = .rightToLeft }).levels(), [2, 2, 2])

        let range = NSRange(location: 10, length: 100)
        var glyphs = [CGGlyph](repeating: 7, count: 8), characters = [Int](repeating: 0, count: 8)
        var properties = [NSLayoutManager.GlyphProperty](repeating: [], count: 8)
        XCTAssertEqual(system.manager.getGlyphs(in: range, glyphs: &glyphs, properties: &properties, characterIndexes: &characters,
                                                bidiLevels: nil), 8, "as many as there are")
        XCTAssertEqual(characters, Array(10..<18))
        XCTAssertEqual(properties, [[], [], .elastic, [], .nonBaseCharacter, .controlCharacter, [], .null])
        XCTAssertNotEqual(glyphs[0], 0)
        XCTAssertNotEqual(glyphs[0], glyphs[1])
        XCTAssertEqual(system.manager.getGlyphs(in: NSRange(location: 18, length: 0), glyphs: nil, properties: nil,
                                                characterIndexes: nil, bidiLevels: nil), 0)
    }

    func testRectanglesOfARange() {
        // From left to right: one on each line, from the first glyph to the last.
        let plain = lay("Some words that wrap onto two lines\nand more", width: 100)
        let first = plain.lines[0], second = plain.lines[1]
        let across = NSRange(location: 5, length: NSMaxRange(second.glyphs) - 5 - 3)
        let rects = plain.rects(across)
        XCTAssertEqual(rects.count, 2)
        XCTAssertEqual(rects[0].minX, plain.manager.location(forGlyphAt: 5).x, accuracy: 1e-3)
        XCTAssertGreaterThanOrEqual(rects[0].maxX, first.used.maxX - 1e-3)
        XCTAssertLessThan(rects[0].maxX, first.used.maxX + 10, "the space that ends the line, and no more")
        XCTAssertEqual(rects[0].height, first.rect.height)
        XCTAssertEqual(rects[1].minX, 0, accuracy: 1e-3)
        XCTAssertEqual(rects[1].maxX, plain.manager.location(forGlyphAt: NSMaxRange(across)).x, accuracy: 1e-3)
        // Within a selection, to the end of the line where it goes on.
        XCTAssertEqual(plain.rects(across, within: across).map(\.maxX), [100, rects[1].maxX])
        XCTAssertEqual(plain.rects(first.glyphs, within: across).map(\.maxX), [100])
        XCTAssertEqual(plain.rects(first.glyphs, within: first.glyphs).map(\.maxX), [rects[0].maxX])
        XCTAssertTrue(plain.rects(NSRange(location: 3, length: 0)).isEmpty)
        // The glyph range's is the same.
        var count = 0
        let twin = plain.manager.rectArray(forGlyphRange: across, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                           in: plain.container, rectCount: &count)
        XCTAssertEqual(Array(UnsafeBufferPointer(start: twin, count: count)), rects)

        // In a paragraph from right to left, to its left end.
        let hebrew = lay("הזזנו את הציר לדלת החדשה", width: 90)
        let line = hebrew.lines[0]
        let all = NSRange(location: 0, length: hebrew.storage.length)
        XCTAssertEqual(hebrew.rects(line.glyphs).map(\.minX), [line.used.minX])
        XCTAssertEqual(hebrew.rects(line.glyphs).map(\.maxX), [90])
        XCTAssertEqual(hebrew.rects(all, within: all).first, line.rect)
        XCTAssertEqual(hebrew.manager._selectionRects(all, in: hebrew.manager._layout()!).first, line.rect)
    }

    func testGlyphsOfTextInBothDirections() throws {
        let system = lay("Hinge ציר לדלת 25 mm\nהציר abc", { $0.lineSpacing = 4 })
        let manager = system.manager, container = system.container
        let across = system.range("nge צי")
        XCTAssertEqual(system.rects(across).count, 2)
        // The rectangle around them takes both.
        let bounds = manager.boundingRect(forGlyphRange: across, in: container)
        XCTAssertEqual(bounds.minX, system.rects(across)[0].minX, accuracy: 1e-3)
        XCTAssertEqual(bounds.maxX, system.rects(across)[1].maxX, accuracy: 1e-3)
        var enclosing: [NSRect] = []
        manager.enumerateEnclosingRects(forGlyphRange: across, withinSelectedGlyphRange: across, in: container) { rect, _ in
            enclosing.append(rect)
        }
        XCTAssertEqual(enclosing, system.rects(across))

        // The second paragraph starts at the right edge.
        let second = system.lines[1]
        XCTAssertEqual(second.used.maxX, 300, accuracy: 1e-3)
        XCTAssertGreaterThan(second.used.minX, 200)
        let start = second.glyphs.location
        XCTAssertEqual(manager.boundingRect(forGlyphRange: NSRange(location: start, length: 1), in: container).maxX, 300, accuracy: 1e-3)
        XCTAssertEqual(manager.location(forGlyphAt: start).x, manager.boundingRect(forGlyphRange: NSRange(location: start, length: 1),
                                                                                  in: container).minX, accuracy: 1e-3)

        // Each glyph is found where it is, from its leading edge.
        for glyph in 0..<system.storage.length where glyph != start - 1 {
            let box = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            let point = NSPoint(x: box.minX + box.width / 4, y: box.midY)
            XCTAssertEqual(manager.glyphIndex(for: point, in: container), glyph)
            var fraction: CGFloat = 0
            XCTAssertEqual(manager.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction), glyph)
            XCTAssertEqual(fraction, system.levels()[glyph] % 2 == 1 ? 0.75 : 0.25, accuracy: 1e-3)
        }
        XCTAssertEqual(manager.characterIndex(for: NSPoint(x: 299, y: 2), in: container,
                                              fractionOfDistanceBetweenInsertionPoints: nil), start - 1, "the line break")
    }

    func testAlignmentAndDirectionOfAParagraph() {
        func used(_ string: String, _ configure: (NSMutableParagraphStyle) -> Void) -> NSRect { lay(string, configure).lines[0].used }
        XCTAssertEqual(used("ציר", { _ in }).maxX, 300, accuracy: 1e-3)
        XCTAssertEqual(used("ציר", { $0.alignment = .left }).minX, 0, accuracy: 1e-3)
        XCTAssertEqual(used("ציר", { $0.alignment = .right }).maxX, 300, accuracy: 1e-3)
        XCTAssertEqual(used("ציר", { $0.baseWritingDirection = .leftToRight }).minX, 0, accuracy: 1e-3)
        XCTAssertEqual(used("Hinge", { $0.baseWritingDirection = .rightToLeft }).maxX, 300, accuracy: 1e-3)
        XCTAssertEqual(used("Hinge", { $0.baseWritingDirection = .rightToLeft; $0.alignment = .left }).minX, 0, accuracy: 1e-3)
        XCTAssertEqual(used("ציר", { $0.firstLineHeadIndent = 25 }).maxX, 275, accuracy: 1e-3, "indented from the right")

        // The empty line after a right-to-left text is on the right too.
        let system = lay("Hinge\n", { $0.baseWritingDirection = .rightToLeft })
        XCTAssertEqual(system.manager.extraLineFragmentUsedRect.maxX, 300, accuracy: 1e-3)
        XCTAssertEqual(lay("Hinge\n").manager.extraLineFragmentUsedRect.minX, 0)
    }

    // MARK: Drawing

    /// A flipped context over a bitmap of `scale` pixels a point.
    private func bitmap(_ size: NSSize, scale: CGFloat) throws -> (rep: NSBitmapImageRep, context: NSGraphicsContext) {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep)).cgContext
        context.translateBy(x: 0, y: CGFloat(rep.pixelsHigh))
        context.scaleBy(x: scale, y: -scale)
        return (rep, NSGraphicsContext(cgContext: context, flipped: true))
    }

    private func drawing(in context: NSGraphicsContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The columns of a bitmap with ink in some rows.
    private func columns(_ rep: NSBitmapImageRep, rows: Range<Int>) -> Set<Int> {
        let data = rep.bitmapData!
        return Set((0..<rep.pixelsWide).filter { x in rows.contains { data[$0 * rep.bytesPerRow + x * 4 + 3] > 80 } })
    }

    /// Letters are drawn where the layout manager says they are, and the
    /// rectangles of a range take its own letters and no others.
    func testLettersAreDrawnInTheirOwnRectangles() throws {
        try onMainActor {
            installHeadlessPlatform()
            // At 110 points, lines of this end in a word, a digit and a letter
            // that run left to right, each before a space that hangs.
            let hanging = "הזזנו את Hinge לדלת הציר ב־ 5 מילימטר أيضا عليكم x السلام עליכם"
            // In how many places each part shows on each line.
            let cases: [(text: String, part: String, width: CGFloat, places: [Int])] = [
                ("הציר החדש מוכן", "החדש", 300, [1]),
                ("הציר החדש מוכן!", "מוכן!", 300, [1]),
                ("السلام عليكم ورحمة", "عليكم", 300, [1]),
                ("بَيْتٌ كَبِيرٌ جَدِيدٌ", "كَبِيرٌ", 300, [1]),
                ("Hinge ציר לדלת 25 mm wide", "nge צי", 300, [2]),
                ("Hinge ציר לדלת 25 mm wide", "25 mm", 300, [2]),
                ("Hinge ציר לדלת 25 mm wide", "inge", 300, [1]),
                ("הציר abc 123 לדלת", "123 לד", 300, [2]),
                ("הציר abc 123 לדלת", "abc 12", 300, [1]),
                ("The new lid is הציר החדש שהוספנו לדלת and more", "lid is הציר החדש שהוספנו לדלת and", 130, [1, 1, 1]),
                (hanging, hanging, 110, [1, 1, 1, 1]),
                (hanging, "את H", 110, [2, 0, 0, 0]),
                (hanging, " לדלת הציר ב־ 5", 110, [0, 1, 0, 0]),
                ("\t•\tהציר (abc) לדלת", "(abc)", 300, [1]),
                ("הזזנו את הציר לדלת החדשה", "את", 90, [1, 0]),
                ("הזזנו 5 דלתות וציר אחד", "דלתות", 90, [1, 0]),
            ]
            for (string, part, width, places) in cases {
                for alignment in [NSTextAlignment.natural, .right, .center] {
                    let whole = lay(string, width: width, { $0.alignment = alignment })
                    let range = whole.range(part), lines = whole.lines
                    let name = "“\(part)” in “\(string)”, alignment \(alignment.rawValue)"
                    XCTAssertEqual(lines.count, places.count, name)
                    let rects = whole.rects(range)
                    XCTAssertEqual(lines.map { line in rects.filter { $0.minY == line.rect.minY }.count }, places, name)
                    for scale: CGFloat in [1, 2] {
                        /// The text with letters only in the range, or only outside it.
                        func ink(inside: Bool) throws -> NSBitmapImageRep {
                            let shown = lay(string, width: width, { $0.alignment = alignment }, attributes: [
                                .foregroundColor: inside ? NSColor.clear : .black,
                            ])
                            shown.storage.addAttribute(.foregroundColor, value: inside ? NSColor.black : .clear, range: range)
                            let height = lines.last?.rect.maxY ?? 0
                            let (rep, context) = try bitmap(NSSize(width: width, height: height.rounded(.up)), scale: scale)
                            drawing(in: context) {
                                shown.manager.drawGlyphs(forGlyphRange: NSRange(location: 0, length: shown.storage.length), at: .zero)
                            }
                            return rep
                        }
                        let own = try ink(inside: true), others = try ink(inside: false)
                        for line in lines {
                            // Tails of letters can reach into the line below.
                            let rows = Int((line.rect.minY + 3) * scale)..<Int((line.rect.maxY - 3) * scale)
                            let shown = rects.filter { $0.minY == line.rect.minY }
                            func isShown(_ column: Int, by margin: CGFloat) -> Bool {
                                let x = (CGFloat(column) + 0.5) / scale
                                return shown.contains { $0.minX - margin <= x && x <= $0.maxX + margin }
                            }
                            // Letters reach a little past their own width.
                            let missed = columns(own, rows: rows).filter { !isShown($0, by: 1.5) }
                            XCTAssertTrue(missed.isEmpty, "\(name) at \(scale)x: letters outside their rectangles at \(missed.sorted())")
                            let wrong = columns(others, rows: rows).filter { isShown($0, by: -1.5) }
                            XCTAssertTrue(wrong.isEmpty, "\(name) at \(scale)x: other letters in the rectangles at \(wrong.sorted())")
                            let expected = shown.reduce(0) { $0 + $1.width }
                            guard expected > 0 else { continue }
                            XCTAssertGreaterThan(CGFloat(columns(own, rows: rows).count) / scale, expected * 0.45, "\(name): drawn")
                        }
                    }
                }
            }
        }
    }

    /// A line in both directions is drawn as Core Graphics draws it whole.
    func testAMixedLineIsDrawnInItsVisualOrder() throws {
        try onMainActor {
            installHeadlessPlatform()
            let string = "Hinge (ציר לדלת 25) mm سلام."
            let system = lay(string)
            let size = NSSize(width: 300, height: 20)
            let (runs, runsContext) = try bitmap(size, scale: 2), (whole, wholeContext) = try bitmap(size, scale: 2)
            drawing(in: runsContext) { system.manager.drawGlyphs(forGlyphRange: NSRange(location: 0, length: system.storage.length), at: .zero) }
            drawing(in: wholeContext) { NSAttributedString(string: string, attributes: [.font: font]).draw(at: .zero) }
            let drawn = columns(runs, rows: 0..<40), expected = columns(whole, rows: 0..<40)
            XCTAssertGreaterThan(expected.count, 150)
            XCTAssertLessThan(drawn.symmetricDifference(expected).count, 12, "but for rounding to pixels")
        }
    }

    func testBackgroundsAndTheSelectionShowUnderTheirText() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let system = lay("Hinge ציר לדלת 25 mm\nהזזנו את הציר")
            let view = NSTextView(frame: .zero, textContainer: system.container)
            view.isEditable = false
            view.isSelectable = true
            view.isVerticallyResizable = false
            view.textContainerInset = .zero
            view.frame = rect(0, 200, 300, 100)
            window.contentView?.addSubview(view)
            let across = system.range("nge צי")
            system.storage.addAttribute(.backgroundColor, value: NSColor.yellow, range: across)
            platform.runPostedWork()
            let background = try XCTUnwrap(system.manager.fills.last { $0.range == across })
            XCTAssertEqual(background.rects.map(\.minX), system.rects(across).map(\.minX))
            XCTAssertEqual(background.rects.map(\.width), system.rects(across).map(\.width))

            // From the Hebrew of the first line into the second: on past the
            // first line's end, and from the second's start at the right.
            let start = system.range("לדלת").location, end = NSMaxRange(system.range("הזזנו"))
            let selected = NSRange(location: start, length: end - start)
            system.manager.fills = []
            view.setSelectedRange(selected)
            platform.runPostedWork()
            let selection = try XCTUnwrap(system.manager.fills.last { $0.range == selected }).rects
            XCTAssertEqual(selection, system.rects(selected, within: selected))
            let lines = system.lines
            let first = selection.filter { $0.minY == lines[0].rect.minY }, second = selection.filter { $0.minY == lines[1].rect.minY }
            XCTAssertEqual(first.count, 2, "25 and the Hebrew before it, then the Latin after it")
            XCTAssertEqual(first.last?.maxX, 300)
            XCTAssertEqual(second.count, 1)
            XCTAssertEqual(second[0].maxX, 300, accuracy: 1e-3)
            XCTAssertGreaterThan(second[0].minX, lines[1].used.minX)

            // A click left of a letter's middle is past it.
            let letter = system.manager.boundingRect(forGlyphRange: NSRange(location: start, length: 1), in: system.container)
            XCTAssertEqual(view.characterIndexForInsertion(at: NSPoint(x: letter.minX + letter.width / 4, y: letter.midY)), start + 1)
            XCTAssertEqual(view.characterIndexForInsertion(at: NSPoint(x: letter.minX + letter.width * 3 / 4, y: letter.midY)), start)
        }
    }
}
