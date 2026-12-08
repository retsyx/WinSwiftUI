import XCTest
import WSUCoreGraphics

/// One paragraph laid out line by line (TextParagraph.swift): its lines
/// against what `measureText` makes of the same text, carets and hit tests
/// against each other, and what a text element does not do: first-line
/// indents and tab stops.
final class TextParagraphTests: XCTestCase {
    private let black = CGColor(gray: 0, alpha: 1)
    private let body = CGTextFont(size: 12)
    private let quick = "The quick brown fox jumps over the lazy dog, then it rests in the shade of an old oak tree."

    private func runs(_ text: String, _ font: CGTextFont? = nil) -> [CGTextRun] {
        [CGTextRun(text, font: font ?? body, color: black)]
    }

    private func layout(_ text: String, width: CGFloat = .infinity, spacing: CGFloat = 0) -> CGTextParagraph {
        CGContext.layoutParagraph(runs(text), options: CGTextParagraphOptions(lineSpacing: spacing, lineEnd: width))
    }

    func testLinesAreTheTextElementsLines() {
        for width: CGFloat in [120, 200, 333] {
            for spacing: CGFloat in [0, 5] {
                let paragraph = layout(quick, width: width, spacing: spacing)
                let measured = CGContext.measureText(runs(quick), options: CGTextOptions(lineSpacing: spacing),
                                                     proposed: CGSize(width: width, height: .infinity))
                XCTAssertGreaterThan(paragraph.lines.count, 1)
                // measureText rounds up to 1/256 point.
                XCTAssertEqual(paragraph.height, measured.height, accuracy: 1.0 / 256, "width \(width), spacing \(spacing)")
                let widest = paragraph.lines.map { $0.x + $0.width }.max() ?? 0
                XCTAssertEqual(widest, measured.width, accuracy: 1.0 / 256)
                // The line spacing is between lines only.
                for (above, below) in zip(paragraph.lines, paragraph.lines.dropFirst()) {
                    XCTAssertEqual(below.top, above.top + above.height + spacing, accuracy: 1e-9)
                }
            }
        }
    }

    func testLinesCoverTheTextAndTheLineBreakBelongsToTheLast() {
        let text = "First words of a paragraph that wraps onto lines\n"
        let paragraph = layout(text, width: 100)
        XCTAssertEqual(paragraph.length, (text as NSString).length)
        var position = 0
        for line in paragraph.lines {
            XCTAssertEqual(line.range.lowerBound, position)
            position = line.range.upperBound
        }
        XCTAssertEqual(position, paragraph.length)
        XCTAssertEqual(paragraph.lines.last?.newlineLength, 1)
        XCTAssertEqual(paragraph.lines.first?.trailingWhitespaceLength, 1, "a wrapped line ends with its space")
        let metrics = CGContext.textLineMetrics(body)
        XCTAssertEqual(paragraph.lines[0].baseline - paragraph.lines[0].top, metrics.ascent, accuracy: 1e-9)
        XCTAssertEqual(paragraph.lines[0].height, metrics.ascent + metrics.descent, accuracy: 1e-9)

        let empty = layout("\r\n")
        XCTAssertEqual(empty.lines.count, 1)
        XCTAssertEqual(empty.lines[0].range, 0..<2)
        XCTAssertEqual(empty.lines[0].newlineLength, 2)
        XCTAssertEqual(empty.lines[0].height, metrics.ascent + metrics.descent, accuracy: 1e-9,
                       "an empty paragraph is a line of its line break's font")
    }

    func testCaretsAndHitTestsAgree() {
        let paragraph = layout(quick, width: 150)
        for (index, line) in paragraph.lines.enumerated() {
            var previous = -CGFloat.infinity
            let end = line.range.upperBound - line.trailingWhitespaceLength
            for position in line.range.lowerBound..<end {
                let x = paragraph.caretOffset(at: position)
                XCTAssertGreaterThan(x, previous, "carets move right along a line")
                previous = x
                let next = paragraph.caretOffset(at: position + 1)
                // A point a quarter of the way through the character.
                let hit = paragraph.character(atX: x + (next - x) / 4, line: index)
                if next > x {
                    XCTAssertEqual(hit.position, position)
                    XCTAssertEqual(hit.fraction, 0.25, accuracy: 0.05)
                }
            }
            XCTAssertEqual(paragraph.caretOffset(at: line.range.lowerBound), line.x, accuracy: 1e-3)
        }
        // Past the end of the last line, the last character, all the way through.
        let last = paragraph.lines.count - 1
        let hit = paragraph.character(atX: 10_000, line: last)
        XCTAssertEqual(hit.position, paragraph.length - 1)
        XCTAssertEqual(hit.fraction, 1)

        // Past the end of a line with a line break: the line break.
        let broken = layout("Short\n")
        let pastEnd = broken.character(atX: 500, line: 0)
        XCTAssertEqual(pastEnd.position, 5)
        XCTAssertEqual(pastEnd.fraction, 0)
        XCTAssertEqual(broken.caretOffset(at: 5), broken.caretOffset(at: 6), "the line break is after the last character")
    }

    func testTheFirstLineHasItsOwnStartAndWidth() {
        let plain = layout(quick, width: 200)
        let indented = CGContext.layoutParagraph(runs(quick), options: CGTextParagraphOptions(
            firstLineStart: 0, lineStart: 40, lineEnd: 200))
        XCTAssertEqual(indented.lines[0].range, plain.lines[0].range, "the first line is as wide as without the indent")
        XCTAssertEqual(indented.lines[0].x, 0)
        for line in indented.lines.dropFirst() {
            XCTAssertEqual(line.x, 40)
            XCTAssertLessThanOrEqual(line.x + line.width, 200 + 1e-3)
        }
        XCTAssertEqual(indented.caretOffset(at: indented.lines[1].range.lowerBound), 40, accuracy: 1e-3)
        XCTAssertGreaterThan(indented.lines.count, plain.lines.count - 1)
    }

    func testTabsReachTheirStops() {
        // A list item's marker: right-aligned on 14, its text from 20.
        let tabs = [CGTextTab(location: 14, alignment: .right), CGTextTab(location: 20, alignment: .left)]
        let item = CGContext.layoutParagraph(runs("\t•\tFirst item"), options: CGTextParagraphOptions(
            lineStart: 20, lineEnd: 300, tabStops: tabs, defaultTabInterval: 28))
        XCTAssertEqual(item.caretOffset(at: 2), 14, accuracy: 0.01, "the marker ends at the right tab stop")
        XCTAssertEqual(item.caretOffset(at: 3), 20, accuracy: 0.01, "the text starts at the left tab stop")

        // Centred on a stop, and past the stops every interval.
        let centred = CGContext.layoutParagraph(runs("a\tmiddle\tb\tc"), options: CGTextParagraphOptions(
            tabStops: [CGTextTab(location: 100, alignment: .center)], defaultTabInterval: 50))
        let middle = (centred.caretOffset(at: 2) + centred.caretOffset(at: 8)) / 2
        XCTAssertEqual(middle, 100, accuracy: 0.01)
        XCTAssertEqual(centred.caretOffset(at: 9), 150, accuracy: 0.01)
        XCTAssertEqual(centred.caretOffset(at: 11), 200, accuracy: 0.01)
    }

    func testAlignmentAndFonts() {
        let centred = CGContext.layoutParagraph(runs("Centred"), options: CGTextParagraphOptions(alignment: .center, lineEnd: 200))
        XCTAssertEqual(centred.lines[0].x, (200 - centred.lines[0].width) / 2, accuracy: 1e-3)
        let trailing = CGContext.layoutParagraph(runs("Right"), options: CGTextParagraphOptions(alignment: .trailing, lineEnd: 200))
        XCTAssertEqual(trailing.lines[0].x + trailing.lines[0].width, 200, accuracy: 1e-3)

        // A line is as high as the tallest font on it.
        let mixed = CGContext.layoutParagraph([CGTextRun("small ", font: CGTextFont(size: 10), color: black),
                                               CGTextRun("LARGE", font: CGTextFont(size: 24), color: black)],
                                              options: CGTextParagraphOptions())
        let large = CGContext.textLineMetrics(CGTextFont(size: 24))
        XCTAssertEqual(mixed.lines[0].height, large.ascent + large.descent, accuracy: 1e-9)
        XCTAssertGreaterThan(mixed.minimumWidth(), 0)
        XCTAssertLessThan(mixed.minimumWidth(), mixed.lines[0].width)
    }
}
