import XCTest
import WSUCoreGraphics

/// Paragraphs that hold right-to-left text or run from right to left
/// (TextDirection.swift): their levels, where their characters are, and that
/// carets, rectangles and hit tests agree about it.
final class TextDirectionTests: XCTestCase {
    private let black = CGColor(gray: 0, alpha: 1)
    private let body = CGTextFont(size: 13)

    private func layout(_ text: String, width: CGFloat = 300, alignment: CGTextParagraphOptions.Alignment = .natural,
                        direction: CGTextParagraphOptions.Direction = .natural, firstLineStart: CGFloat = 0, lineStart: CGFloat = 0,
                        tabStops: [CGTextTab] = []) -> CGTextParagraph {
        CGContext.layoutParagraph([CGTextRun(text, font: body, color: black)], options: CGTextParagraphOptions(
            alignment: alignment, direction: direction, width: width, firstLineStart: firstLineStart, lineStart: lineStart,
            lineEnd: width, tabStops: tabStops, defaultTabInterval: 28))
    }

    /// The levels of a text's characters, a digit each.
    private func levels(_ paragraph: CGTextParagraph) -> String {
        (0..<paragraph.length).map { String(paragraph.bidiLevel(at: $0)) }.joined()
    }

    /// Where a part of a one-line text shows.
    private func stretches(_ part: String, in text: String, _ paragraph: CGTextParagraph) -> [(left: CGFloat, right: CGFloat)] {
        let range = (text as NSString).range(of: part)
        return paragraph.stretches(of: range.location..<NSMaxRange(range), line: 0)
    }

    func testOnlyTextThatCanRunToTheLeftIsBidirectional() {
        for plain in ["Design a bracket.", "Größe — émoji 🙂 和中文 12.5 mm × 3", "", "\n", "Ελληνικά, кириллица, ไทย, हिन्दी"] {
            let paragraph = layout(plain)
            XCTAssertFalse(paragraph.isBidirectional, plain)
            XCTAssertFalse(paragraph.runsRightToLeft, plain)
            XCTAssertTrue(levels(paragraph).allSatisfy { $0 == "0" }, plain)
        }
        XCTAssertTrue(layout("ציר").runsRightToLeft)
        XCTAssertTrue(layout("سلام").runsRightToLeft)
        XCTAssertTrue(layout("𞤀𞤁").runsRightToLeft, "Adlam, past the Basic Multilingual Plane")
        XCTAssertTrue(layout("Hinge ציר").isBidirectional)
    }

    func testAParagraphRunsAsItsFirstStrongLetterOrAsItIsTold() {
        XCTAssertFalse(layout("Hinge ציר").runsRightToLeft)
        XCTAssertTrue(layout("ציר Hinge").runsRightToLeft)
        XCTAssertTrue(layout("12. (ציר) Hinge").runsRightToLeft, "digits and marks have no direction of their own")
        XCTAssertTrue(layout("\u{2068}Hinge\u{2069} ציר").runsRightToLeft, "an isolated name does not count")
        XCTAssertTrue(layout("Hinge", direction: .rightToLeft).runsRightToLeft)
        XCTAssertFalse(layout("ציר", direction: .leftToRight).runsRightToLeft)
    }

    func testLevelsAreThoseOfTheUnicodeAlgorithm() {
        //                         Hinge_ ציר_לדלת_ 25 _mm
        XCTAssertEqual(levels(layout("Hinge ציר לדלת 25 mm")), "00000011111111122000")
        XCTAssertEqual(levels(layout("הציר abc 123 לדלת")), "11111222222211111")
        XCTAssertEqual(levels(layout("abc! ", direction: .rightToLeft)), "22211")
        XCTAssertEqual(levels(layout("ציר ", direction: .leftToRight)), "1110", "the spaces that end a line are at the paragraph's level")
        XCTAssertEqual(levels(layout("ציר\n")), "1111", "and so is its line break")
        XCTAssertEqual(levels(layout("Hinge ציר\n")), "0000001110")
    }

    func testRightToLeftTextShowsFromTheRight() {
        let text = "הציר החדש מוכן"
        let paragraph = layout(text)
        let line = paragraph.lines[0]
        XCTAssertEqual(line.x + line.width, 300, accuracy: 1e-3, "at the right edge, where the paragraph starts")
        XCTAssertEqual(paragraph.caretOffset(at: 0), 300, accuracy: 1e-3)
        XCTAssertEqual(paragraph.caretOffset(at: paragraph.length), line.x, accuracy: 1e-3)
        for position in 1..<paragraph.length {
            // Each character is left of the one before it.
            XCTAssertLessThan(paragraph.glyphOffset(at: position), paragraph.glyphOffset(at: position - 1))
            XCTAssertEqual(paragraph.caretOffset(at: position), paragraph.glyphOffset(at: position - 1), accuracy: 1e-3)
        }
        XCTAssertEqual(paragraph.lines[0].width, layout(text, direction: .leftToRight).lines[0].width, accuracy: 1e-3)

        XCTAssertEqual(layout(text, alignment: .left).lines[0].x, 0, accuracy: 1e-3)
        XCTAssertEqual(layout(text, alignment: .right).lines[0].x, line.x, accuracy: 1e-3)
        XCTAssertEqual(layout(text, alignment: .center).lines[0].x, line.x / 2, accuracy: 1e-3)
        XCTAssertEqual(layout(text, direction: .leftToRight).lines[0].x, 0, accuracy: 1e-3)
        let latin = layout("Hinge", direction: .rightToLeft).lines[0]
        XCTAssertEqual(latin.x + latin.width, 300, accuracy: 1e-3, "words that run to the right are at the right edge too")
        // With no right edge to start from, where left-to-right lines start.
        XCTAssertEqual(layout(text, width: .infinity).lines[0].x, 0, accuracy: 1e-3)
    }

    func testAPartOfMixedTextShowsInSeveralPlaces() throws {
        let text = "Hinge ציר לדלת 25 mm wide"
        let paragraph = layout(text)
        XCTAssertEqual(paragraph.lines[0].x, 0)
        XCTAssertEqual(stretches(text, in: text, paragraph).count, 1)
        XCTAssertEqual(stretches("inge", in: text, paragraph).count, 1)
        // "nge " and then the right end of the Hebrew.
        let across = stretches("nge צי", in: text, paragraph)
        XCTAssertEqual(across.count, 2)
        let hebrew = try XCTUnwrap(stretches("ציר לדלת", in: text, paragraph).first)
        XCTAssertEqual(across[0].right, stretches("Hinge ", in: text, paragraph)[0].right, accuracy: 1e-3)
        XCTAssertEqual(across[1].right, hebrew.right, accuracy: 1e-3)
        // The number is left of the Hebrew it follows.
        let number = try XCTUnwrap(stretches("25", in: text, paragraph).first)
        XCTAssertLessThan(number.right, hebrew.left)
        XCTAssertGreaterThan(number.left, across[0].right - 1e-3)
        XCTAssertEqual(stretches("25 mm", in: text, paragraph).count, 2)

        let runs = paragraph.directionalRuns(of: 0..<paragraph.length, line: 0)
        XCTAssertEqual(runs.map(\.level), [0, 1, 2, 0])
        XCTAssertEqual(runs.map { (text as NSString).substring(with: NSRange(location: $0.range.lowerBound, length: $0.range.count)) },
                       ["Hinge ", "ציר לדלת ", "25", " mm wide"])
        XCTAssertEqual(runs.reduce(0) { $0 + $1.width }, paragraph.lines[0].width, accuracy: 1e-2, "side by side, without a gap")
        XCTAssertEqual(paragraph.marks(around: runs[0]).before, "")
        XCTAssertEqual(paragraph.marks(around: runs[1]).before, "\u{202E}")
    }

    func testTheSpacesThatEndARightToLeftLineHang() {
        let text = "הזזנו את Hinge לדלת הציר ב־ 5 מילימטר"
        let paragraph = layout(text, width: 110)
        XCTAssertGreaterThan(paragraph.lines.count, 2)
        for (index, line) in paragraph.lines.enumerated() {
            XCTAssertEqual(line.x + line.width, 110, accuracy: 1e-3)
            let visible = line.range.lowerBound..<line.visibleEnd
            let leftmost = visible.map { paragraph.glyphOffset(at: $0) }.min()
            XCTAssertEqual(leftmost ?? 0, line.x, accuracy: 1e-3)
            for space in line.visibleEnd..<line.range.upperBound {
                XCTAssertEqual(paragraph.glyphOffset(at: space), leftmost, "exactly where the leftmost letter is")
                XCTAssertTrue(paragraph.stretches(of: space..<(space + 1), line: index).isEmpty)
            }
            XCTAssertEqual(paragraph.endOffset(of: index), line.x, accuracy: 1e-3)
        }
        // In a paragraph that runs to the right they have places, past the text.
        let latin = layout("ציר החדש is outside", width: 90, direction: .leftToRight)
        let first = latin.lines[0]
        XCTAssertEqual(latin.glyphOffset(at: first.visibleEnd), first.x + first.width, accuracy: 1e-3)
        XCTAssertGreaterThan(latin.endOffset(of: 0), first.x + first.width)
    }

    func testLettersOfALigatureShareItAndMarksAreWithTheirLetter() {
        // Lam and alef join into one glyph.
        let text = "السلام عليكم"
        let paragraph = layout(text)
        let word = stretches("السلام", in: text, paragraph)
        XCTAssertEqual(word.count, 1)
        let lam = stretches("لا", in: text, paragraph)
        XCTAssertEqual(lam.count, 1)
        XCTAssertGreaterThan(lam[0].left, word[0].left)
        XCTAssertLessThan(lam[0].right, word[0].right)
        for letter in 0..<5 {
            XCTAssertFalse(paragraph.stretches(of: letter..<(letter + 1), line: 0).isEmpty)
            XCTAssertEqual(paragraph.caretOffset(at: letter + 1), paragraph.glyphOffset(at: letter), accuracy: 1e-3)
        }
        // A letter and its vowel mark show in one place.
        let vowels = layout("كَبِير")
        XCTAssertEqual(vowels.glyphOffset(at: 0), vowels.glyphOffset(at: 1))
        XCTAssertEqual(vowels.stretches(of: 0..<1, line: 0).map(\.right), vowels.stretches(of: 0..<2, line: 0).map(\.right))
        XCTAssertGreaterThan(vowels.stretches(of: 0..<1, line: 0)[0].right, vowels.glyphOffset(at: 0))
    }

    func testHitTestsAndCaretsAgreeInEitherDirection() {
        for text in ["הציר abc 123 לדלת", "Hinge ציר לדלת 25 mm wide"] {
            let paragraph = layout(text)
            for position in 0..<paragraph.length {
                let runsLeft = paragraph.bidiLevel(at: position) % 2 == 1
                let place = paragraph.stretches(of: position..<(position + 1), line: 0)[0]
                let near = place.left + (place.right - place.left) / 4
                let hit = paragraph.character(atX: near, line: 0)
                XCTAssertEqual(hit.position, position, text)
                XCTAssertEqual(hit.fraction, runsLeft ? 0.75 : 0.25, accuracy: 1e-3, "from its leading edge, \(text)")
                XCTAssertEqual(paragraph.caretOffset(at: position), runsLeft ? place.right : place.left, accuracy: 1e-3, text)
            }
        }
        // Beyond the text: the start of the line or its end, as it runs.
        let hebrew = layout("הציר abc")
        XCTAssertEqual(hebrew.character(atX: 400, line: 0).position, 0)
        XCTAssertEqual(hebrew.character(atX: 400, line: 0).fraction, 0)
        XCTAssertEqual(hebrew.character(atX: -5, line: 0).position, 7)
        XCTAssertEqual(hebrew.character(atX: -5, line: 0).fraction, 1)
        let latin = layout("abc הציר\n")
        XCTAssertEqual(latin.character(atX: -5, line: 0).position, 0)
        XCTAssertEqual(latin.character(atX: 280, line: 0).position, 8, "the line break")
        XCTAssertEqual(latin.caretOffset(at: 8), latin.lines[0].x + latin.lines[0].width, accuracy: 1e-3)
    }

    func testIndentsAndTabsAreFromTheRight() {
        // A list item: its marker ends at 14 from the right edge, its lines
        // start at 20 from it.
        let text = "\t•\tהזזנו את הציר לדלת החדשה"
        let tabs = [CGTextTab(location: 14, alignment: .right), CGTextTab(location: 20, alignment: .left)]
        let item = layout(text, width: 110, lineStart: 20, tabStops: tabs)
        XCTAssertGreaterThan(item.lines.count, 1)
        XCTAssertEqual(item.glyphOffset(at: 1), 110 - 14, accuracy: 0.01, "the marker ends at its stop")
        XCTAssertEqual(item.caretOffset(at: 3), 110 - 20, accuracy: 0.01, "the text starts at its stop")
        for line in item.lines.dropFirst() {
            XCTAssertEqual(line.x + line.width, 110 - 20, accuracy: 1e-3)
            XCTAssertGreaterThanOrEqual(line.x, -1e-3)
        }

        // Tabs separate what is on either side, which goes in the order the
        // paragraph runs in, whichever way it runs itself.
        for (direction, text) in [(CGTextParagraphOptions.Direction.leftToRight, "אב\tגד"), (.rightToLeft, "ab\tcd")] {
            let paragraph = layout(text, direction: direction)
            let first = paragraph.stretches(of: 0..<2, line: 0)[0], second = paragraph.stretches(of: 3..<5, line: 0)[0]
            if direction == .leftToRight {
                XCTAssertEqual(first.left, 0, accuracy: 0.01)
                XCTAssertEqual(second.left, 28, accuracy: 0.01)
            } else {
                XCTAssertEqual(first.right, 300, accuracy: 0.01)
                XCTAssertEqual(second.right, 300 - 28, accuracy: 0.01)
            }
        }
    }

    func testMixedLinesAreAsHighAsMeasured() {
        let text = "The new lid is הציר החדש שהוספנו לדלת and more"
        let paragraph = layout(text, width: 130)
        let measured = CGContext.measureText([CGTextRun(text, font: body, color: black)], options: CGTextOptions(),
                                             proposed: CGSize(width: 130, height: CGFloat.infinity))
        XCTAssertEqual(paragraph.height, measured.height, accuracy: 1.0 / 256)
        XCTAssertEqual(paragraph.lines.map(\.width).max() ?? 0, measured.width, accuracy: 1.0 / 256)
    }

    func testGlyphsOfCharactersByThemselves() {
        let glyphs = CGContext.nominalGlyphs(Array("aba🙂".utf16), font: body)
        XCTAssertEqual(glyphs.count, 5)
        XCTAssertEqual(glyphs[0], glyphs[2])
        XCTAssertNotEqual(glyphs[0], glyphs[1])
        XCTAssertNotEqual(glyphs[0], 0)
        XCTAssertEqual(glyphs[4], 0, "the second half of a pair")
    }
}
