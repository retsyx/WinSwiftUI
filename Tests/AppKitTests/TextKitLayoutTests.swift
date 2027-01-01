@testable import WSUAppKit
import WSUPlatform
import XCTest

/// The layout manager's layout (TextKit/TextLayoutEngine.swift): lines from
/// Core Graphics's text engine, spacing, indents and tabs, text blocks and
/// tables, temporary attributes; and the classes they are described with.
final class TextKitLayoutTests: XCTestCase {
    private let font = NSFont.systemFont(ofSize: 12)

    private func style(_ configure: (NSMutableParagraphStyle) -> Void = { _ in }) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        configure(style)
        return style
    }

    private func text(_ string: String, _ style: NSParagraphStyle? = nil, font: NSFont? = nil) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [.font: font ?? self.font]
        if let style { attributes[.paragraphStyle] = style }
        return NSAttributedString(string: string, attributes: attributes)
    }

    /// The text storages laid out: a layout manager does not keep its own.
    private var kept: [NSTextStorage] = []

    /// A text system laying `text` out `width` wide.
    private func lay(_ text: NSAttributedString, width: CGFloat, padding: CGFloat = 0,
                     manager: NSLayoutManager = NSLayoutManager()) -> (NSTextStorage, NSLayoutManager, NSTextContainer) {
        let storage = NSTextStorage(attributedString: text)
        let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = padding
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        kept.append(storage)
        return (storage, manager, container)
    }

    /// A line of the font, and its baseline: what the font needs above and
    /// below the baseline, each in whole points.
    private var lineHeight: CGFloat { lineAscent + CGContext.textLineMetrics(font.cgTextFont).descent.rounded(.up) }
    private var lineAscent: CGFloat { CGContext.textLineMetrics(font.cgTextFont).ascent.rounded(.up) }

    private func location(of substring: String, in storage: NSTextStorage) -> Int {
        (storage.string as NSString).range(of: substring).location
    }

    func testAFontsMetricsAreItsLinesInTextKit() {
        for font in [NSFont.systemFont(ofSize: 13), .boldSystemFont(ofSize: 24), .monospacedSystemFont(ofSize: 11, weight: .regular)] {
            let (_, manager, _) = lay(text("Hg", font: font), width: 300)
            var range = NSRange()
            let fragment = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &range)
            // In whole points, each up from what the font needs.
            let ascent = font.ascender.rounded(.up), height = ascent + (-font.descender).rounded(.up)
            XCTAssertEqual(fragment.height, height, "\(font)")
            XCTAssertEqual(manager.location(forGlyphAt: 0).y, ascent, "the baseline, \(font)")
            XCTAssertEqual(manager.defaultLineHeight(for: font), height)
            XCTAssertEqual(manager.defaultBaselineOffset(for: font), ascent)
            XCTAssertGreaterThanOrEqual(height, font.ascender - font.descender + font.leading)
            XCTAssertLessThan(font.descender, 0)
        }
    }

    /// Text with no text view is laid out on any thread while the main one
    /// waits for it, and measures what it measures there.
    func testTextIsLaidOutOnSeveralThreadsWhileTheMainOneWaits() {
        let table = NSTextTable()
        table.numberOfColumns = 2
        let cell = style {
            $0.textBlocks = [NSTextTableBlock(table: table, startingRow: 0, rowSpan: 1, startingColumn: 0, columnSpan: 1)]
        }
        let other = style {
            $0.textBlocks = [NSTextTableBlock(table: table, startingRow: 0, rowSpan: 1, startingColumn: 1, columnSpan: 1)]
        }
        let content = NSMutableAttributedString(attributedString: text("Some words that wrap onto two lines, or three. "))
        content.append(text("monospaced\n", font: .monospacedSystemFont(ofSize: 11, weight: .regular)))
        content.append(text("one\n", cell))
        content.append(text("two\n", other))
        content.addAttributes([.foregroundColor: NSColor.controlAccentColor, .backgroundColor: NSColor.textBackgroundColor],
                              range: NSRange(location: 5, length: 5))
        nonisolated(unsafe) let shared = content
        @Sendable func size(_ index: Int) -> NSSize {
            let storage = NSTextStorage(attributedString: shared), manager = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = CGFloat(index)
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            container.size.width = 120
            manager.ensureLayout(for: container)
            _ = manager.boundingRect(forGlyphRange: NSRange(location: 0, length: 20), in: container)
            _ = manager.lineFragmentRect(forGlyphAt: 3, effectiveRange: nil)
            return manager.usedRect(for: container).size
        }
        let expected = (0..<8).map(size)
        nonisolated(unsafe) let sizes = UnsafeMutableBufferPointer<NSSize>.allocate(capacity: 8)
        defer { sizes.deallocate() }
        DispatchQueue.concurrentPerform(iterations: 8) { sizes.initializeElement(at: $0, to: size($0)) }
        XCTAssertEqual(Array(sizes), expected)
        XCTAssertGreaterThan(expected[0].height, 3 * lineHeight)
    }

    /// However many lines there are, each starts at a whole point.
    func testLinesKeepToWholePoints() {
        let (_, manager, _) = lay(text(String(repeating: "line\n", count: 20), style { $0.lineSpacing = 5 }), width: 200)
        for line in 0..<20 {
            XCTAssertEqual(manager.lineFragmentRect(forGlyphAt: 5 * line, effectiveRange: nil).minY, CGFloat(line) * (lineHeight + 5))
        }
    }

    func testARangeOverWrappedLinesIsMeasuredOnEachOfThem() {
        let (storage, manager, container) = lay(text("Some words that wrap onto two lines, or three"), width: 100)
        var lines: [(rect: NSRect, used: NSRect, glyphs: NSRange)] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: storage.length)) { rect, used, _, glyphs, _ in
            lines.append((rect, used, glyphs))
        }
        XCTAssertGreaterThan(lines.count, 2)
        for line in lines {
            let bounds = manager.boundingRect(forGlyphRange: line.glyphs, in: container)
            XCTAssertEqual(bounds.minX, line.used.minX, accuracy: 1e-3)
            XCTAssertGreaterThanOrEqual(bounds.maxX, line.used.maxX - 1e-3, "\(line.glyphs)")
            var selected: [NSRect] = []
            manager.enumerateEnclosingRects(forGlyphRange: line.glyphs, withinSelectedGlyphRange: line.glyphs, in: container) { rect, _ in
                selected.append(rect)
            }
            XCTAssertEqual(selected.count, 1, "\(line.glyphs)")
            XCTAssertEqual(selected.first?.width ?? 0, bounds.width, accuracy: 1e-3)
        }
        let all = manager.boundingRect(forGlyphRange: NSRange(location: 0, length: storage.length), in: container)
        XCTAssertGreaterThanOrEqual(all.maxX, lines.map(\.used.maxX).max()! - 1e-3)
    }

    func testTheTextIsLaidOutWholeWhenFirstAskedAbout() {
        let storage = NSTextStorage(attributedString: text("Some words\nand more"))
        let manager = NSLayoutManager()
        manager.addTextContainer(NSTextContainer(size: NSSize(width: 200, height: CGFloat.greatestFiniteMagnitude)))
        storage.addLayoutManager(manager)
        kept.append(storage)
        XCTAssertEqual(manager.firstUnlaidCharacterIndex(), 0)
        manager.ensureLayout(forCharacterRange: NSRange(location: 0, length: 1))
        XCTAssertEqual(manager.firstUnlaidCharacterIndex(), storage.length)
        XCTAssertEqual(manager.firstUnlaidGlyphIndex(), storage.length)
        storage.append(text(" and an edit"))
        XCTAssertEqual(manager.firstUnlaidCharacterIndex(), 0, "an edit lays the text out again")
    }

    func testAContainersLayoutManagerIsReplacedWithItsTextSystem() throws {
        try onMainActor {
            installHeadlessPlatform()
            let view = NSTextView(frame: rect(0, 0, 200, 100))
            view.string = "Some text"
            let old = try XCTUnwrap(view.layoutManager)
            let container = try XCTUnwrap(view.textContainer)
            let second = NSTextContainer(size: NSSize(width: 100, height: 100))
            old.addTextContainer(second)
            let replacement = NSLayoutManager()
            container.replaceLayoutManager(replacement)
            XCTAssertTrue(view.layoutManager === replacement)
            XCTAssertEqual(replacement.textContainers.count, 2)
            XCTAssertTrue(replacement.textContainers[0] === container && replacement.textContainers[1] === second, "in their order")
            XCTAssertTrue(old.textContainers.isEmpty)
            XCTAssertTrue(replacement.textStorage === view.textStorage)
            XCTAssertEqual(view.textStorage?.layoutManagers.map(ObjectIdentifier.init), [ObjectIdentifier(replacement)])
            XCTAssertNil(old.textStorage)
            XCTAssertGreaterThan(replacement.usedRect(for: container).width, 0, "the new one lays the text out")

            // A container with no layout manager is added to the new one.
            let alone = NSTextContainer(size: NSSize(width: 50, height: 50))
            let other = NSLayoutManager()
            alone.replaceLayoutManager(other)
            XCTAssertTrue(alone.layoutManager === other)
        }
    }

    /// As wide as Core Graphics measures it, in as many lines, each in whole
    /// points.
    func testPlainTextTakesTheSizeCoreGraphicsMeasures() {
        onMainActor {
            installHeadlessPlatform()
            let samples = [
                "Design a mounting bracket with two holes.",
                "I moved the hinge pin 1.5 mm outward so the lid clears the base through its full swing.\n"
                    + "The snap tabs keep their original 0.3 mm interference fit.\n\nPath check: /Users/example/enclosure.step",
                "Unicode — émoji 🙂 and 中文 mixed with numbers 12.5 mm × 3",
                "One\n\n\nTwo after two blank lines",
                "",
            ]
            for sample in samples {
                let (_, manager, container) = lay(text(sample, style { $0.lineSpacing = 5 }), width: 300)
                let used = manager.usedRect(for: container)
                let measured = CGContext.measureText([CGTextRun(sample, font: font.cgTextFont, color: CGColor(gray: 0, alpha: 1))],
                                                     options: CGTextOptions(lineSpacing: 5),
                                                     proposed: CGSize(width: 300, height: CGFloat.infinity))
                // The engine rounds its measurement up to 1/256 point.
                let natural = font.ascender - font.descender, lines = ((measured.height + 5) / (natural + 5)).rounded()
                XCTAssertEqual(measured.height, max(0, lines * (natural + 5) - 5), accuracy: 1.0 / 256, sample.debugDescription)
                XCTAssertEqual(used.height, max(0, lines * (lineHeight + 5) - 5), sample.debugDescription)
                XCTAssertEqual(used.width, measured.width, accuracy: 1.0 / 256, sample.debugDescription)
            }
        }
    }

    func testLineFragmentsHaveTheirLineSpacingAfterEveryLineButTheTextsLast() {
        onMainActor {
            installHeadlessPlatform()
            let (storage, manager, container) = lay(text("First line of text\nSecond", style { $0.lineSpacing = 5 }), width: 300)
            var range = NSRange(location: 0, length: 0)
            let first = manager.lineFragmentRect(forGlyphAt: 3, effectiveRange: &range)
            XCTAssertEqual(range, NSRange(location: 0, length: 19), "the line with its line break")
            XCTAssertEqual(first, NSRect(x: 0, y: 0, width: 300, height: lineHeight + 5))
            let second = manager.lineFragmentRect(forGlyphAt: 20, effectiveRange: &range)
            XCTAssertEqual(range, NSRange(location: 19, length: 6))
            XCTAssertEqual(second.minY, first.maxY)
            XCTAssertEqual(second.height, lineHeight, accuracy: 1e-9, "no spacing after the text's last line")
            XCTAssertEqual(manager.usedRect(for: container).maxY, second.maxY, accuracy: 1e-9)
            let used = manager.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
            XCTAssertEqual(used.minX, 0)
            XCTAssertEqual(used.height, lineHeight + 5, accuracy: 1e-9)
            XCTAssertLessThan(used.width, 300)

            var fragments: [NSRange] = []
            manager.enumerateLineFragments(forGlyphRange: NSRange(location: 6, length: 15)) { rect, usedRect, inContainer, glyphs, _ in
                XCTAssertTrue(inContainer === container)
                XCTAssertTrue(rect.contains(usedRect.origin))
                fragments.append(glyphs)
            }
            XCTAssertEqual(fragments, [NSRange(location: 0, length: 19), NSRange(location: 19, length: 6)])

            // Glyphs: on their line, at the baseline.
            let ascent = lineAscent
            XCTAssertEqual(manager.location(forGlyphAt: 0), NSPoint(x: 0, y: ascent))
            XCTAssertGreaterThan(manager.location(forGlyphAt: 6).x, manager.location(forGlyphAt: 5).x)
            XCTAssertEqual(manager.location(forGlyphAt: 19).x, 0, accuracy: 1e-3)
            XCTAssertEqual(manager.characterIndexForGlyph(at: 7), 7)
            XCTAssertEqual(manager.glyphIndexForCharacter(at: 7), 7)
            XCTAssertEqual(manager.glyphRange(forCharacterRange: NSRange(location: 20, length: 10), actualCharacterRange: nil),
                           NSRange(location: 20, length: 5))
            XCTAssertEqual(manager.numberOfGlyphs, storage.length)
            XCTAssertEqual(manager.extraLineFragmentRect, .zero, "no extra line without a final line break")

            // Hit testing finds the glyphs again.
            let x = manager.location(forGlyphAt: 6).x
            var fraction: CGFloat = 0
            let index = manager.characterIndex(for: NSPoint(x: x + 1, y: ascent), in: container,
                                               fractionOfDistanceBetweenInsertionPoints: &fraction)
            XCTAssertEqual(index, 6)
            XCTAssertGreaterThan(fraction, 0)
            XCTAssertLessThan(fraction, 0.5)
            XCTAssertEqual(manager.characterIndex(for: NSPoint(x: 290, y: 2), in: container,
                                                  fractionOfDistanceBetweenInsertionPoints: nil), 18,
                           "past the end of a line, its line break")
            XCTAssertEqual(manager.glyphIndex(for: NSPoint(x: 1, y: second.midY), in: container), 19)
            let bounds = manager.boundingRect(forGlyphRange: NSRange(location: 6, length: 4), in: container)
            XCTAssertEqual(bounds.minX, x, accuracy: 1e-3)
            XCTAssertEqual(bounds.maxX, manager.location(forGlyphAt: 10).x, accuracy: 1e-3)
            XCTAssertEqual(manager.glyphRange(forBoundingRect: NSRect(x: 0, y: second.midY, width: 10, height: 1), in: container),
                           NSRange(location: 19, length: 6))

            // A final line break leaves an extra line below.
            storage.append(NSAttributedString(string: "\n", attributes: [.font: font]))
            XCTAssertEqual(manager.extraLineFragmentRect.minY, manager.lineFragmentRect(forGlyphAt: 20, effectiveRange: nil).maxY)
            XCTAssertEqual(manager.extraLineFragmentRect.height, lineHeight, accuracy: 1e-9)
            XCTAssertTrue(manager.extraLineFragmentTextContainer === container)
            XCTAssertEqual(manager.characterIndex(for: NSPoint(x: 5, y: manager.extraLineFragmentRect.midY), in: container,
                                                  fractionOfDistanceBetweenInsertionPoints: nil), storage.length)
        }
    }

    func testPaddingIndentsAndTabs() {
        onMainActor {
            installHeadlessPlatform()
            // A list item: its marker right-aligned before the indent, its
            // text from the indent, wrapped lines under the text.
            let item = style {
                $0.headIndent = 20
                $0.firstLineHeadIndent = 0
                $0.tabStops = [NSTextTab(textAlignment: .right, location: 14), NSTextTab(textAlignment: .left, location: 20)]
                $0.defaultTabInterval = 28
            }
            let (storage, manager, _) = lay(text("\t•\tThe first item of a list, long enough to wrap onto more lines", item),
                                            width: 200, padding: 5)
            XCTAssertEqual(manager.location(forGlyphAt: 2).x, 5 + 14, accuracy: 0.01, "the marker ends at the right tab")
            XCTAssertEqual(manager.location(forGlyphAt: 3).x, 5 + 20, accuracy: 0.01, "the text starts at the left tab")
            var first = NSRange(location: 0, length: 0)
            _ = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &first)
            XCTAssertLessThan(NSMaxRange(first), storage.length)
            XCTAssertEqual(manager.location(forGlyphAt: NSMaxRange(first)).x, 5 + 20, accuracy: 0.01,
                           "wrapped lines start at the head indent")
            for index in 0..<storage.length {
                let used = manager.lineFragmentUsedRect(forGlyphAt: index, effectiveRange: nil)
                XCTAssertLessThanOrEqual(used.maxX, 200 + 1e-3)
            }

            // A tail indent from the trailing edge shortens the lines.
            let (_, narrow, _) = lay(text(String(repeating: "word ", count: 30), style { $0.tailIndent = -50 }), width: 200)
            XCTAssertLessThanOrEqual(narrow.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil).maxX, 150 + 1e-3)
            XCTAssertEqual(narrow.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).width, 200)

            // Paragraph spacing before the first line and after the last.
            let spaced = style {
                $0.paragraphSpacingBefore = 4
                $0.paragraphSpacing = 6
            }
            let (_, paragraphs, container) = lay(text("A\nB", spaced), width: 100)
            let a = paragraphs.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            let b = paragraphs.lineFragmentRect(forGlyphAt: 2, effectiveRange: nil)
            XCTAssertEqual(a.height, 4 + lineHeight + 6, accuracy: 1e-9)
            XCTAssertEqual(paragraphs.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil).minY, 4)
            XCTAssertEqual(b.minY, a.maxY)
            XCTAssertEqual(b.height, 4 + lineHeight, accuracy: 1e-9)
            XCTAssertEqual(paragraphs.location(forGlyphAt: 2).y, 4 + lineAscent, accuracy: 1e-9)
            XCTAssertEqual(paragraphs.usedRect(for: container).maxY, b.maxY, accuracy: 1e-9)

            // Centred and right-aligned lines.
            let (_, centred, _) = lay(text("Middle", style { $0.alignment = .center }), width: 200)
            let line = centred.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
            XCTAssertEqual(line.midX, 100, accuracy: 0.01)
            let (_, right, _) = lay(text("Right", style { $0.alignment = .right }), width: 200)
            XCTAssertEqual(right.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil).maxX, 200, accuracy: 0.01)
        }
    }

    func testTextBlocksHoldTheirParagraphs() {
        onMainActor {
            installHeadlessPlatform()
            let box = NSTextBlock()
            box.backgroundColor = .gray
            box.setContentWidth(100, type: .percentageValueType)
            box.setWidth(20, type: .absoluteValueType, for: .margin, edge: .minX)
            box.setWidth(10, type: .absoluteValueType, for: .padding, edge: .minX)
            box.setWidth(10, type: .absoluteValueType, for: .padding, edge: .maxX)
            box.setWidth(7, type: .absoluteValueType, for: .padding, edge: .minY)
            box.setWidth(4, type: .absoluteValueType, for: .padding, edge: .maxY)
            XCTAssertEqual(box.width(for: .padding, edge: .minY), 7)
            XCTAssertEqual(box.contentWidth, 100)
            XCTAssertEqual(box.contentWidthValueType, .percentageValueType)
            let code = style {
                $0.textBlocks = [box]
                $0.lineSpacing = 3
            }
            let whole = NSMutableAttributedString(attributedString: text("Intro\n"))
            whole.append(text("let a = 1\n\nlet b = 2\n", code))
            whole.append(text("After"))
            XCTAssertEqual(whole.range(of: box, at: 9), NSRange(location: 6, length: 21))
            XCTAssertEqual(whole.range(of: box, at: 2).location, NSNotFound)
            let (storage, manager, container) = lay(whole, width: 300)
            let inside = NSRange(location: location(of: "let a", in: storage), length: 1)
            let layout = manager.layoutRect(for: box, glyphRange: inside)
            let intro = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            XCTAssertEqual(layout.minX, 30)
            XCTAssertEqual(layout.minY, intro.maxY + 7, accuracy: 1e-9)
            XCTAssertEqual(layout.width, 260)
            let bounds = manager.boundsRect(for: box, glyphRange: inside)
            XCTAssertEqual(bounds.minX, 0)
            XCTAssertEqual(bounds.width, 300)
            XCTAssertEqual(bounds.minY, intro.maxY, accuracy: 1e-9)
            XCTAssertEqual(bounds.maxY, layout.maxY + 4, accuracy: 1e-9)
            // The block's lines span its layout rectangle; its blank line stays in it.
            let line = manager.lineFragmentRect(forGlyphAt: inside.location, effectiveRange: nil)
            XCTAssertEqual(line.minX, 30)
            XCTAssertEqual(line.width, 260)
            XCTAssertEqual(manager.location(forGlyphAt: inside.location).x, 0, "from the fragment's left edge")
            let blank = manager.lineFragmentRect(forGlyphAt: location(of: "\n\n", in: storage) + 1, effectiveRange: nil)
            XCTAssertEqual(blank.minX, 30)
            // The text after it starts below it.
            let after = manager.lineFragmentRect(forGlyphAt: location(of: "After", in: storage), effectiveRange: nil)
            XCTAssertEqual(after.minY, bounds.maxY, accuracy: 1e-9)
            XCTAssertEqual(after.minX, 0)
            XCTAssertEqual(manager.usedRect(for: container).maxY, after.maxY, accuracy: 1e-9)

            // A rule: an empty paragraph in a block with a top border.
            let rule = NSTextBlock()
            rule.setContentWidth(100, type: .percentageValueType)
            rule.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
            rule.setBorderColor(.red, for: .minY)
            rule.setWidth(8, type: .absoluteValueType, for: .margin, edge: .minY)
            rule.setWidth(4, type: .absoluteValueType, for: .margin, edge: .maxY)
            XCTAssertEqual(rule.borderColor(for: .minY), .red)
            XCTAssertNil(rule.borderColor(for: .maxY))
            let ruled = NSMutableAttributedString(attributedString: text("Above\n"))
            ruled.append(text("\n", style { $0.textBlocks = [rule] }, font: .systemFont(ofSize: 1)))
            ruled.append(text("Below"))
            let (ruledStorage, ruledManager, _) = lay(ruled, width: 200)
            let ruleBounds = ruledManager.boundsRect(for: rule, glyphRange: NSRange(location: 6, length: 1))
            let ruleLine = CGContext.textLineMetrics(NSFont.systemFont(ofSize: 1).cgTextFont)
            XCTAssertEqual(ruleBounds.height, 8 + 1 + ruleLine.ascent.rounded(.up) + ruleLine.descent.rounded(.up) + 4, accuracy: 1e-9)
            XCTAssertEqual(ruledManager.lineFragmentRect(forGlyphAt: location(of: "Below", in: ruledStorage),
                                                         effectiveRange: nil).minY, ruleBounds.maxY, accuracy: 1e-9)
        }
    }

    /// A table whose columns are as its subclass says, as LAD's is.
    private final class FixedTable: NSTextTable {
        var widths: [CGFloat] = [100, 150]
        var asked = 0
        /// The table goes on from the one above it: its first cell, which
        /// stands for its row, gives up the half border above a table.
        var continues = false

        override func rect(for block: NSTextTableBlock, layoutAt startingPoint: NSPoint, in rect: NSRect,
                           textContainer: NSTextContainer, characterRange charRange: NSRange) -> NSRect {
            asked += 1
            var placed = super.rect(for: block, layoutAt: startingPoint, in: rect, textContainer: textContainer,
                                    characterRange: charRange)
            // Collapsed borders: each cell has half of each.
            let inset = block.width(for: .padding, edge: .minX) + block.width(for: .border, edge: .minX) / 2
            placed.origin.x = rect.minX + widths[..<block.startingColumn].reduce(0, +) + inset
            placed.size.width = widths[block.startingColumn] - 2 * inset
            if continues, block.startingRow == 0, block.startingColumn == 0 {
                placed.origin.y -= block.width(for: .border, edge: .minY) / 2
            }
            return placed
        }
    }

    func testTableCellsSitSideBySideInRowsAsHighAsTheirTallestCell() {
        onMainActor {
            installHeadlessPlatform()
            let table = FixedTable()
            table.numberOfColumns = 2
            table.collapsesBorders = true
            let whole = NSMutableAttributedString(string: "")
            var cells: [NSTextTableBlock] = []
            let contents = [["Part", "Mass"], ["Lid", "A long cell whose text wraps onto several lines of its column"]]
            for (row, columns) in contents.enumerated() {
                for (column, content) in columns.enumerated() {
                    let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                    cell.setWidth(4, type: .absoluteValueType, for: .padding)
                    cell.setWidth(1, type: .absoluteValueType, for: .border)
                    cell.setBorderColor(.black)
                    cells.append(cell)
                    whole.append(text(content + "\n", style { $0.textBlocks = [cell] }))
                }
            }
            whole.append(text("After"))
            let (storage, manager, container) = lay(whole, width: 400)
            XCTAssertGreaterThan(table.asked, 0, "the table's override places its cells")
            XCTAssertEqual(storage.rangeOfTextTable(table, at: 6), NSRange(location: 0, length: NSMaxRange(
                (storage.string as NSString).range(of: "column\n"))))
            func line(_ substring: String) -> NSRect {
                manager.lineFragmentRect(forGlyphAt: location(of: substring, in: storage), effectiveRange: nil)
            }
            XCTAssertEqual(line("Part").minX, 4.5)
            XCTAssertEqual(line("Mass").minX, 104.5)
            XCTAssertEqual(line("Mass").width, 141)
            XCTAssertEqual(line("Part").minY, line("Mass").minY, "a row's cells start together")
            XCTAssertEqual(line("Lid").minY, line("A long").minY)
            XCTAssertGreaterThan(line("Lid").minY, line("Part").maxY)
            XCTAssertGreaterThan(line("several").minY, line("A long").minY, "the long cell wraps in its column")

            let lid = manager.boundsRect(for: cells[2], glyphRange: NSRange(location: location(of: "Lid", in: storage), length: 1))
            let long = manager.boundsRect(for: cells[3], glyphRange: NSRange(location: location(of: "A long", in: storage), length: 1))
            let part = manager.boundsRect(for: cells[0], glyphRange: NSRange(location: 0, length: 1))
            XCTAssertEqual(part.minY, 0.5, "half the top border is above the first row, the other half in it")
            XCTAssertEqual(part.height, lineHeight + 9, "half of each border, and the padding")
            XCTAssertEqual(lid.minY, part.maxY, "the rows meet")
            XCTAssertEqual(lid.minY, long.minY)
            XCTAssertEqual(lid.maxY, long.maxY, accuracy: 1e-9, "the row is as high as its tallest cell")
            XCTAssertEqual(lid.minX, 0)
            XCTAssertEqual(lid.maxX, long.minX, accuracy: 1e-9, "collapsed borders: cells meet")
            XCTAssertEqual(line("After").minY, long.maxY, accuracy: 1e-9)
            XCTAssertEqual(manager.usedRect(for: container).maxY, line("After").maxY, accuracy: 1e-9)
            XCTAssertEqual(manager._lastRow(of: table, at: 0), 1)

            // Without an override, columns are as wide as their text.
            let plain = NSTextTable()
            plain.numberOfColumns = 2
            let small = NSMutableAttributedString(string: "")
            for (column, content) in ["a", "bb"].enumerated() {
                let cell = NSTextTableBlock(table: plain, startingRow: 0, rowSpan: 1, startingColumn: column, columnSpan: 1)
                small.append(text(content + "\n", style { $0.textBlocks = [cell] }))
            }
            let (smallStorage, smallManager, _) = lay(small, width: 400)
            let a = CGContext.layoutParagraph([CGTextRun("a", font: font.cgTextFont, color: CGColor(gray: 0, alpha: 1))],
                                              options: CGTextParagraphOptions()).lines[0].width
            XCTAssertEqual(smallManager.lineFragmentRect(forGlyphAt: location(of: "bb", in: smallStorage), effectiveRange: nil).minX,
                           a, accuracy: 0.01)
        }
    }

    func testARowLinesUpWithItsFirstCellWhereverASubclassPutsIt() {
        onMainActor {
            installHeadlessPlatform()
            let whole = NSMutableAttributedString(string: "")
            var cells: [NSTextTableBlock] = []
            for part in 0..<3 {
                let table = FixedTable()
                table.numberOfColumns = 2
                table.collapsesBorders = true
                table.continues = part > 0
                for row in 0..<2 {
                    for column in 0..<2 {
                        let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                        cell.setWidth(3, type: .absoluteValueType, for: .padding)
                        cell.setWidth(1, type: .absoluteValueType, for: .border)
                        cells.append(cell)
                        whole.append(text("x\n", style { $0.textBlocks = [cell] }))
                    }
                }
            }
            let (_, manager, _) = lay(whole, width: 400)
            let bounds = cells.enumerated().map { manager.boundsRect(for: $1, glyphRange: NSRange(location: 2 * $0, length: 1)) }
            for row in 0..<6 {
                XCTAssertEqual(bounds[2 * row].minY, 0.5 + CGFloat(row) * (lineHeight + 7), "row \(row)")
                XCTAssertEqual(bounds[2 * row + 1].minY, bounds[2 * row].minY, "row \(row)")
            }
        }
    }

    func testBackgroundsFillWholePixels() throws {
        try onMainActor {
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 20, pixelsHigh: 20, bitsPerSample: 8,
                                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                     bytesPerRow: 0, bitsPerPixel: 0))
            let manager = NSLayoutManager()
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            var rects = [NSRect(x: 2.5, y: 3.5, width: 4, height: 1), NSRect(x: 10, y: 10.00001, width: 3, height: 2)]
            manager.fillBackgroundRectArray(&rects, count: 2, forCharacterRange: NSRange(location: 0, length: 0), color: .red)
            NSGraphicsContext.restoreGraphicsState()
            var filled = 0
            for y in 0..<20 {
                for x in 0..<20 {
                    let alpha = try XCTUnwrap(rep.colorAt(x: x, y: y)).alphaComponent
                    XCTAssertTrue(alpha == 0 || alpha == 1, "(\(x), \(y))")
                    if alpha == 1 { filled += 1 }
                }
            }
            XCTAssertEqual(filled, 5 * 2 + 3 * 2)
            XCTAssertEqual(rep.colorAt(x: 2, y: 20 - 5)?.alphaComponent, 1)
            XCTAssertEqual(rep.colorAt(x: 6, y: 20 - 4)?.alphaComponent, 1)
        }
    }

    func testTemporaryAttributesFollowTheText() {
        onMainActor {
            installHeadlessPlatform()
            let (storage, manager, _) = lay(text("Hello world"), width: 300)
            manager.addTemporaryAttributes([.backgroundColor: NSColor.red], forCharacterRange: NSRange(location: 0, length: 5))
            var range = NSRange(location: 0, length: 0)
            XCTAssertEqual(manager.temporaryAttributes(atCharacterIndex: 2, effectiveRange: &range)[.backgroundColor] as? NSColor,
                           .red)
            XCTAssertEqual(range, NSRange(location: 0, length: 5))
            manager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: 2))
            XCTAssertTrue(manager.temporaryAttributes(atCharacterIndex: 0, effectiveRange: &range).isEmpty)
            XCTAssertEqual(range, NSRange(location: 0, length: 2))
            manager.setTemporaryAttributes([.foregroundColor: NSColor.blue], forCharacterRange: NSRange(location: 6, length: 5))
            manager.addTemporaryAttribute(.underlineStyle, value: 1, forCharacterRange: NSRange(location: 6, length: 2))
            XCTAssertEqual(manager.temporaryAttribute(.foregroundColor, atCharacterIndex: 7, effectiveRange: nil) as? NSColor, .blue)
            XCTAssertNotNil(manager.temporaryAttribute(.underlineStyle, atCharacterIndex: 7, effectiveRange: nil))
            // An edit of the attributes keeps them; one of the characters
            // removes those of the characters it replaced.
            storage.addAttribute(.foregroundColor, value: NSColor.green, range: NSRange(location: 0, length: storage.length))
            XCTAssertNotNil(manager.temporaryAttribute(.backgroundColor, atCharacterIndex: 3, effectiveRange: nil))
            storage.replaceCharacters(in: NSRange(location: 0, length: 5), with: "Hi")
            XCTAssertNil(manager.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil))
            XCTAssertEqual(manager.temporaryAttribute(.foregroundColor, atCharacterIndex: 4, effectiveRange: nil) as? NSColor, .blue,
                           "the rest moved with their text")
        }
    }

    func testAnEmptyTextStorageTakesText() {
        onMainActor {
            installHeadlessPlatform()
            let storage = NSTextStorage()
            XCTAssertEqual(storage.length, 0)
            let manager = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            XCTAssertEqual(manager.usedRect(for: container), .zero)
            storage.setAttributedString(text("Now some text"))
            XCTAssertEqual(storage.string, "Now some text")
            XCTAssertGreaterThan(manager.usedRect(for: container).height, 0)
        }
    }

    func testEditsReachTheLayoutManager() {
        onMainActor {
            installHeadlessPlatform()
            final class Observer: NSObject, NSTextStorageDelegate {
                var edits: [(NSTextStorage.EditActions, NSRange, Int)] = []
                func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
                    edits.append((editedMask, editedRange, delta))
                }
            }
            let (storage, manager, container) = lay(text("One line"), width: 300)
            let observer = Observer()
            storage.delegate = observer
            let before = manager.usedRect(for: container).height
            storage.append(text("\nand another"))
            XCTAssertEqual(manager.usedRect(for: container).height, before * 2, accuracy: 1e-9)
            XCTAssertEqual(observer.edits.count, 1)
            XCTAssertEqual(observer.edits.first?.1, NSRange(location: 8, length: 12))
            XCTAssertEqual(observer.edits.first?.2, 12)
            storage.beginEditing()
            storage.deleteCharacters(in: NSRange(location: 0, length: 4))
            storage.addAttribute(.kern, value: 1, range: NSRange(location: 0, length: 2))
            storage.endEditing()
            XCTAssertEqual(observer.edits.count, 2, "one edit for the editing session")
            XCTAssertEqual(observer.edits.last?.0, [.editedCharacters, .editedAttributes])
            XCTAssertEqual(observer.edits.last?.2, -4)
            container.size = NSSize(width: 30, height: CGFloat.greatestFiniteMagnitude)
            XCTAssertGreaterThan(manager.usedRect(for: container).height, before * 2, "a narrower container wraps")
        }
    }

    func testParagraphStylesTabsAndFontDescriptors() {
        onMainActor {
            installHeadlessPlatform()
            let plain = NSParagraphStyle.default
            XCTAssertEqual(plain.tabStops.map(\.location), (1...12).map { CGFloat($0) * 28 })
            XCTAssertTrue(plain.textBlocks.isEmpty)
            XCTAssertEqual(plain.lineBreakStrategy, [])
            let block = NSTextBlock()
            let style = NSMutableParagraphStyle()
            style.textBlocks = [block]
            style.lineBreakStrategy = .standard
            style.tabStops = [NSTextTab(textAlignment: .left, location: 40), NSTextTab(textAlignment: .right, location: 10)]
            XCTAssertEqual(style.tabStops.map(\.location), [10, 40], "kept in order")
            style.addTabStop(NSTextTab(textAlignment: .center, location: 20))
            style.removeTabStop(NSTextTab(textAlignment: .left, location: 40))
            XCTAssertEqual(style.tabStops.map(\.location), [10, 20])
            let copy = style.copy() as! NSParagraphStyle
            XCTAssertTrue(copy.textBlocks.first === block)
            XCTAssertEqual(copy.lineBreakStrategy, .standard)
            XCTAssertEqual(copy, style)
            XCTAssertTrue(NSTextTab.columnTerminators(for: Locale(identifier: "en_US")).contains("."))

            let bold = NSFont.systemFont(ofSize: 13, weight: .bold)
            XCTAssertTrue(bold.fontDescriptor.symbolicTraits.contains(.bold))
            XCTAssertFalse(NSFont.systemFont(ofSize: 13).fontDescriptor.symbolicTraits.contains(.bold))
            XCTAssertEqual(bold.fontDescriptor.pointSize, 13)
            let code = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            XCTAssertTrue(code.fontDescriptor.symbolicTraits.contains(.monoSpace))
            let boldItalicCode = NSFont(descriptor: code.fontDescriptor.withSymbolicTraits(
                code.fontDescriptor.symbolicTraits.union([.bold, .italic])), size: code.pointSize)
            XCTAssertEqual(boldItalicCode?.isFixedPitch, true)
            XCTAssertEqual(boldItalicCode?._weight, .bold)
            XCTAssertEqual(boldItalicCode?._isItalic, true)
            XCTAssertEqual(boldItalicCode?._platformFont.isItalic, true)
            XCTAssertEqual(boldItalicCode?.fontDescriptor.symbolicTraits.contains(.italic), true)
            let regular = NSFont(descriptor: bold.fontDescriptor.withSymbolicTraits([]), size: 0)
            XCTAssertEqual(regular, NSFont.systemFont(ofSize: 13), "without the bold trait, the regular weight")
            let arial = NSFont(descriptor: bold.fontDescriptor.withFamily("Arial"), size: 10)
            XCTAssertEqual(arial?._face, .named("Arial"))
            XCTAssertEqual(NSFontDescriptor(name: "Arial", size: 9).postscriptName, "Arial")
            XCTAssertEqual(NSFontDescriptor(name: "Arial", size: 9).pointSize, 9)

            XCTAssertEqual(NSAccessibility.Role.staticText.description(with: nil), "text")
            XCTAssertEqual(NSAccessibility.Role.button.description(with: .closeButton), "close button")
            XCTAssertNil(NSAccessibility.Role(rawValue: "AXSomethingElse").description(with: nil))
        }
    }
}
