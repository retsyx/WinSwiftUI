@testable import WSUAppKit
import WSUPlatform
import XCTest

/// Non-contiguous layout (TextKit/NonContiguousLayout.swift): a layout
/// manager that allows it lays out the pieces of the text something asks
/// about, each where the whole text puts it, and estimates the rest.
final class NonContiguousLayoutTests: XCTestCase {
    private let font = NSFont.systemFont(ofSize: 12)
    /// The text storages laid out: a layout manager does not keep its own.
    private var kept: [NSTextStorage] = []

    private func text(_ string: String, blocks: [NSTextBlock] = []) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [.font: font]
        if !blocks.isEmpty {
            let style = NSMutableParagraphStyle()
            style.textBlocks = blocks
            style.paragraphSpacing = 4
            attributes[.paragraphStyle] = style
        }
        return NSAttributedString(string: string, attributes: attributes)
    }

    /// A long document: paragraphs, a block with a background, a bordered
    /// table long enough to be cut between its rows, and more paragraphs.
    private func document() -> (text: NSAttributedString, table: NSTextTable, cell: NSTextTableBlock, code: NSTextBlock) {
        let whole = NSMutableAttributedString(string: "")
        for index in 1...300 { whole.append(text("Paragraph \(index) " + String(repeating: "word ", count: index % 17) + "\n")) }
        let code = NSTextBlock()
        code.setWidth(6, type: .absoluteValueType, for: .padding)
        code.backgroundColor = .lightGray
        for index in 1...20 { whole.append(text("code line \(index)\n", blocks: [code])) }
        let table = NSTextTable()
        table.numberOfColumns = 3
        table.setWidth(1, type: .absoluteValueType, for: .border)
        table.setWidth(2, type: .absoluteValueType, for: .padding)
        table.setBorderColor(.black)
        var middle: NSTextTableBlock?
        for row in 0..<600 {
            for column in 0..<3 {
                let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                cell.setWidth(3, type: .absoluteValueType, for: .padding)
                if row == 300, column == 1 { middle = cell }
                let content = column == 2 && row % 7 == 0 ? "A cell long enough to wrap in its column, row \(row)" : "Row \(row) \(column)"
                whole.append(text(content + "\n", blocks: [cell]))
            }
        }
        for index in 1...300 { whole.append(text("After \(index) " + String(repeating: "more ", count: index % 13) + "\n")) }
        return (whole, table, middle!, code)
    }

    private func lay(_ text: NSAttributedString, nonContiguous: Bool) -> (NSTextStorage, NSLayoutManager, NSTextContainer) {
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        manager.allowsNonContiguousLayout = nonContiguous
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        kept.append(storage)
        return (storage, manager, container)
    }

    private func location(of substring: String, in storage: NSTextStorage) -> Int {
        (storage.string as NSString).range(of: substring).location
    }

    private func assertEqual(_ a: NSRect, _ b: NSRect, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)] {
            XCTAssertEqual(x, y, accuracy: 1e-6, "\(message): \(a) is not \(b)", file: file, line: line)
        }
    }

    func testPiecesLaidOutInAnyOrderSitWhereTheWholeTextPutsThem() {
        onMainActor {
            installHeadlessPlatform()
            let (text, table, cell, code) = document()
            let (storage, whole, wholeContainer) = lay(text, nonContiguous: false)
            let (_, pieces, container) = lay(text, nonContiguous: true)
            let length = storage.length
            XCTAssertGreaterThan(length, 4 * _NSNonContiguousLayout.pieceLength)

            // The end, then the middle of the table, then the rest.
            pieces.ensureLayout(forCharacterRange: NSRange(location: length - 1, length: 1))
            XCTAssertEqual(pieces.firstUnlaidCharacterIndex(), 0, "the start is not laid out")
            let middle = location(of: "Row 300 1", in: storage)
            pieces.ensureLayout(forCharacterRange: NSRange(location: middle, length: 1))
            XCTAssertEqual(pieces.firstUnlaidCharacterIndex(), 0)
            pieces.ensureLayout(for: container)
            XCTAssertEqual(pieces.firstUnlaidCharacterIndex(), length)

            var index = 0
            while index < length {
                var range = NSRange()
                let expected = whole.lineFragmentRect(forGlyphAt: index, effectiveRange: &range)
                var piecesRange = NSRange()
                assertEqual(pieces.lineFragmentRect(forGlyphAt: index, effectiveRange: &piecesRange), expected, "line at \(index)")
                XCTAssertEqual(piecesRange, range)
                assertEqual(pieces.lineFragmentUsedRect(forGlyphAt: index, effectiveRange: nil),
                            whole.lineFragmentUsedRect(forGlyphAt: index, effectiveRange: nil), "used rect at \(index)")
                index = NSMaxRange(range)
            }
            assertEqual(pieces.usedRect(for: container), whole.usedRect(for: wholeContainer), "the used rectangle")
            assertEqual(pieces.extraLineFragmentRect, whole.extraLineFragmentRect, "the extra line fragment")

            // The table is one block across its pieces; its cells and the
            // block before it are where they are in the whole text.
            let inTable = NSRange(location: middle, length: 1)
            assertEqual(pieces.boundsRect(for: table, glyphRange: inTable), whole.boundsRect(for: table, glyphRange: inTable), "the table")
            assertEqual(pieces.layoutRect(for: table, glyphRange: inTable), whole.layoutRect(for: table, glyphRange: inTable),
                        "the table's content")
            assertEqual(pieces.boundsRect(for: cell, glyphRange: inTable), whole.boundsRect(for: cell, glyphRange: inTable), "a cell")
            let inCode = NSRange(location: location(of: "code line 3", in: storage), length: 1)
            assertEqual(pieces.boundsRect(for: code, glyphRange: inCode), whole.boundsRect(for: code, glyphRange: inCode), "the block")
            XCTAssertEqual(pieces._lastRow(of: table, at: middle), 599)
            XCTAssertEqual(whole._lastRow(of: table, at: middle), 599)
        }
    }

    func testOnlyWhatIsAskedAboutIsLaidOut() {
        onMainActor {
            installHeadlessPlatform()
            let (text, _, _, _) = document()
            let (storage, manager, container) = lay(text, nonContiguous: true)
            let length = storage.length
            XCTAssertEqual(manager.firstUnlaidCharacterIndex(), 0)

            // The used rectangle reaches as far as the estimate of the rest;
            // its bottom is the end of the text.
            let used = manager.usedRect(for: container)
            XCTAssertEqual(manager.firstUnlaidCharacterIndex(), 0, "only the end is laid out")
            XCTAssertGreaterThan(used.height, 1000)
            let bottom = NSRect(x: 0, y: used.maxY - 100, width: 400, height: 100)
            manager.ensureLayout(forBoundingRect: bottom, in: container)
            let end = manager.usedRect(for: container).maxY
            let shown = manager.glyphRange(forBoundingRect: NSRect(x: 0, y: end - 100, width: 400, height: 100), in: container)
            XCTAssertEqual(NSMaxRange(shown), length, "the lines at the bottom are the text's last")
            XCTAssertEqual(manager.firstUnlaidCharacterIndex(), 0)

            // A glyph in the middle lays out its piece, below the estimate of
            // the text above it.
            let middle = location(of: "Row 300 1", in: storage)
            let line = manager.lineFragmentRect(forGlyphAt: middle, effectiveRange: nil)
            XCTAssertGreaterThan(line.height, 0)
            XCTAssertGreaterThan(line.minY, 1000)
            XCTAssertEqual(manager.firstUnlaidCharacterIndex(), 0)
            let across = NSRect(x: 0, y: line.minY + 1, width: 400, height: line.height - 2)
            XCTAssertEqual(manager.glyphRange(forBoundingRect: across, in: container).location,
                           location(of: "Row 300 0", in: storage), "the row's first cell starts the row's glyphs")

            // An edit forgets the layout; a manager that does not allow it
            // lays the text out whole.
            storage.append(self.text("The end.\n"))
            XCTAssertEqual(manager.firstUnlaidCharacterIndex(), 0)
            manager.allowsNonContiguousLayout = false
            manager.ensureLayout(forCharacterRange: NSRange(location: 0, length: 1))
            XCTAssertEqual(manager.firstUnlaidCharacterIndex(), storage.length)
        }
    }

    func testAShortTextIsOnePiece() {
        onMainActor {
            installHeadlessPlatform()
            let (storage, manager, container) = lay(text("One line\nand another\n"), nonContiguous: true)
            let (_, whole, wholeContainer) = lay(text("One line\nand another\n"), nonContiguous: false)
            manager.ensureLayout(forCharacterRange: NSRange(location: 0, length: 1))
            XCTAssertEqual(manager.firstUnlaidCharacterIndex(), storage.length)
            assertEqual(manager.usedRect(for: container), whole.usedRect(for: wholeContainer), "the used rectangle")
            assertEqual(manager.extraLineFragmentRect, whole.extraLineFragmentRect, "the extra line fragment")

            let (_, empty, emptyContainer) = lay(NSAttributedString(string: ""), nonContiguous: true)
            XCTAssertEqual(empty.usedRect(for: emptyContainer), .zero)
            XCTAssertGreaterThan(empty.extraLineFragmentRect.height, 0, "empty text has its one empty line")
        }
    }
}
