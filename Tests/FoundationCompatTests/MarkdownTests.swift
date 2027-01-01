import FoundationCompat
import XCTest

/// `AttributedString(markdown:)`: the runs, block structure, inline styles
/// and source positions it gives typical markdown, as Apple's Foundation
/// gives them.
final class MarkdownTests: XCTestCase {
    func testBlocksAreRunsWithoutTextBetweenThem() throws {
        let parsed = try AttributedString(markdown: "First paragraph.\n\nSecond paragraph.")
        XCTAssertEqual(String(parsed.characters), "First paragraph.Second paragraph.")
        XCTAssertEqual(describe(parsed), [
            "\"First paragraph.\" [paragraph (id 1)]",
            "\"Second paragraph.\" [paragraph (id 2)]",
        ])
    }

    func testHeadingsAndLineBreaks() throws {
        let markdown = "# Title\nA soft break follows\nA hard break follows  \nLast line\n\n## Section\n### Detail\n\nSetext\n==="
        XCTAssertEqual(describe(try parse(markdown)), [
            "\"Title\" [header 1 (id 1)] 1:3-1:7",
            "\"A soft break follows\" [paragraph (id 2)] 2:1-2:20",
            "\" \" [paragraph (id 2)] softBreak",
            // The position of text before a hard break covers its spaces.
            "\"A hard break follows\" [paragraph (id 2)] 3:1-3:22",
            "\"\\n\" [paragraph (id 2)] lineBreak",
            "\"Last line\" [paragraph (id 2)] 4:1-4:9",
            "\"Section\" [header 2 (id 3)] 6:4-6:10",
            "\"Detail\" [header 3 (id 4)] 7:5-7:10",
            "\"Setext\" [header 1 (id 5)] 9:1-9:6",
        ])
    }

    func testListsNestAndCountTheirItems() throws {
        let markdown = "- First item\n  continued\n  - Nested\n- [x] Done\n- [ ] Open\n\n3) Three\n4) Four"
        XCTAssertEqual(describe(try parse(markdown)), [
            "\"First item\" [paragraph (id 3), listItem 1 (id 2), unorderedList (id 1)] 1:3-1:12",
            "\" \" [paragraph (id 3), listItem 1 (id 2), unorderedList (id 1)] softBreak",
            "\"continued\" [paragraph (id 3), listItem 1 (id 2), unorderedList (id 1)] 2:3-2:11",
            "\"Nested\" [paragraph (id 6), listItem 1 (id 5), unorderedList (id 4), listItem 1 (id 2), unorderedList (id 1)] 3:5-3:10",
            // A task list item is text: its box is part of it.
            "\"[x] Done\" [paragraph (id 8), listItem 2 (id 7), unorderedList (id 1)] 4:3-4:10",
            "\"[ ] Open\" [paragraph (id 10), listItem 3 (id 9), unorderedList (id 1)] 5:3-5:10",
            // A list counts from its first number, whatever its delimiter.
            "\"Three\" [paragraph (id 13), listItem 3 (id 12), orderedList (id 11)] 7:4-7:8",
            "\"Four\" [paragraph (id 15), listItem 4 (id 14), orderedList (id 11)] 8:4-8:7",
        ])
        XCTAssertEqual(describe(try parse("0. zero\n1. one")), [
            "\"zero\" [paragraph (id 3), listItem 0 (id 2), orderedList (id 1)] 1:4-1:7",
            "\"one\" [paragraph (id 5), listItem 1 (id 4), orderedList (id 1)] 2:4-2:6",
        ])
    }

    func testBlockQuotesAndThematicBreaks() throws {
        let markdown = "> Clearance\n>\n> Measured\n\n---\n\nEnd\n\n> - quoted item\n>   1. inner"
        XCTAssertEqual(describe(try parse(markdown)), [
            "\"Clearance\" [paragraph (id 2), blockQuote (id 1)] 1:3-1:11",
            "\"Measured\" [paragraph (id 3), blockQuote (id 1)] 3:3-3:10",
            // A thematic break is a run of its own, without a source position.
            "\"\\n\" [thematicBreak (id 4)]",
            "\"End\" [paragraph (id 5)] 7:1-7:3",
            "\"quoted item\" [paragraph (id 9), listItem 1 (id 8), unorderedList (id 7), blockQuote (id 6)] 9:5-9:15",
            "\"inner\" [paragraph (id 12), listItem 1 (id 11), orderedList (id 10), listItem 1 (id 8), unorderedList (id 7), blockQuote (id 6)] 10:8-10:12",
        ])
    }

    func testCodeBlocksKeepTheirLines() throws {
        XCTAssertEqual(describe(try parse("Intro\n```swift\nlet a = 1\n\n  let b = 2\n```\nAfter")), [
            "\"Intro\" [paragraph (id 1)] 1:1-1:5",
            // The text ends with its last line break; the position takes in the fences.
            "\"let a = 1\\n\\n  let b = 2\\n\" [codeBlock 'swift' (id 2)] 2:1-6:3",
            "\"After\" [paragraph (id 3)] 7:1-7:5",
        ])
        XCTAssertEqual(describe(try parse("    indented code\n\n    more\n\nAfter")), [
            // The block ends with the blank line after it: column 0 is the line break before.
            "\"indented code\\n\\nmore\\n\" [codeBlock (id 1)] 1:5-4:0",
            "\"After\" [paragraph (id 2)] 5:1-5:5",
        ])
        XCTAssertEqual(describe(try parse("~~~\nunclosed")), ["\"unclosed\\n\" [codeBlock (id 1)] 1:1-2:8"])
        XCTAssertEqual(describe(try parse("```\n```\nAfter")), ["\"After\" [paragraph (id 2)] 3:1-3:5"],
                       "An empty code block has no text, and so no run.")
    }

    func testTablesNameTheirRowsAndCells() throws {
        let markdown = "| Part | Mass |\n|:--|--:|\n| Lid | 12 g |\n| Base |  |\n\nAfter"
        let parsed = try parse(markdown)
        XCTAssertEqual(describe(parsed), [
            "\"Part\" [tableCell 0 (id 3), tableHeaderRow (id 2), table [left, right] (id 1)] 1:3-1:6",
            "\"Mass\" [tableCell 1 (id 4), tableHeaderRow (id 2), table [left, right] (id 1)] 1:10-1:13",
            "\"Lid\" [tableCell 0 (id 6), tableRow 1 (id 5), table [left, right] (id 1)] 3:3-3:5",
            "\"12 g\" [tableCell 1 (id 7), tableRow 1 (id 5), table [left, right] (id 1)] 3:9-3:12",
            // The empty cell has no text, and so no run.
            "\"Base\" [tableCell 0 (id 9), tableRow 2 (id 8), table [left, right] (id 1)] 4:3-4:6",
            "\"After\" [paragraph (id 11)] 6:1-6:5",
        ])
        let table = try XCTUnwrap(parsed.runs.first?.presentationIntent?.components.last)
        XCTAssertEqual(table.kind, .table(columns: [.init(alignment: .left), .init(alignment: .right)]))

        XCTAssertEqual(describe(try parse("| a | b | c |\n|---|:-:|---|\n| 1 |\n| x | y | z | extra |")), [
            "\"a\" [tableCell 0 (id 3), tableHeaderRow (id 2), table [left, center, left] (id 1)] 1:3-1:3",
            "\"b\" [tableCell 1 (id 4), tableHeaderRow (id 2), table [left, center, left] (id 1)] 1:7-1:7",
            "\"c\" [tableCell 2 (id 5), tableHeaderRow (id 2), table [left, center, left] (id 1)] 1:11-1:11",
            // A short row is filled with empty cells; a long one loses what does not fit.
            "\"1\" [tableCell 0 (id 7), tableRow 1 (id 6), table [left, center, left] (id 1)] 3:3-3:3",
            "\"x\" [tableCell 0 (id 11), tableRow 2 (id 10), table [left, center, left] (id 1)] 4:3-4:3",
            "\"y\" [tableCell 1 (id 12), tableRow 2 (id 10), table [left, center, left] (id 1)] 4:7-4:7",
            "\"z\" [tableCell 2 (id 13), tableRow 2 (id 10), table [left, center, left] (id 1)] 4:11-4:11",
        ])
    }

    func testInlineStyles() throws {
        XCTAssertEqual(describe(try parse("Make the **bracket** *thinner* with `fillet(2)` and ~~old~~ notes.")), [
            "\"Make the \" [paragraph (id 1)] 1:1-1:9",
            "\"bracket\" [paragraph (id 1)] stronglyEmphasized 1:12-1:18",
            "\" \" [paragraph (id 1)] 1:21-1:21",
            "\"thinner\" [paragraph (id 1)] emphasized 1:23-1:29",
            "\" with \" [paragraph (id 1)] 1:31-1:36",
            "\"fillet(2)\" [paragraph (id 1)] code 1:38-1:46",
            "\" and \" [paragraph (id 1)] 1:48-1:52",
            "\"old\" [paragraph (id 1)] strikethrough 1:55-1:57",
            "\" notes.\" [paragraph (id 1)] 1:60-1:66",
        ])
        XCTAssertEqual(describe(try parse("***both*** `multi\nline` <b>x</b>")), [
            "\"both\" [paragraph (id 1)] emphasized+stronglyEmphasized 1:4-1:7",
            "\" \" [paragraph (id 1)] 1:11-1:11",
            // A code span's line break is a space; its position spans both lines.
            "\"multi line\" [paragraph (id 1)] code 1:13-2:4",
            "\" \" [paragraph (id 1)] 2:6-2:6",
            "\"<b>\" [paragraph (id 1)] inlineHTML 2:7-2:9",
            "\"x\" [paragraph (id 1)] 2:10-2:10",
            "\"</b>\" [paragraph (id 1)] inlineHTML 2:11-2:14",
        ])
        XCTAssertEqual(describe(try parse("<div>\nhi\n</div>\n\nAfter")), [
            "\"<div>\\nhi\\n</div>\\n\" nil blockHTML 1:1-3:6",
            "\"After\" [paragraph (id 1)] 5:1-5:5",
        ])
    }

    func testLinksAndImages() throws {
        let markdown = "See [the guide](https://example.com/guide), [notes](notes/a.md) and ![a *plan*](plan.png \"Plan\")."
        let base = try XCTUnwrap(URL(string: "https://base.example/dir/"))
        XCTAssertEqual(describe(try parse(markdown, baseURL: base)), [
            "\"See \" [paragraph (id 1)] 1:1-1:4",
            "\"the guide\" [paragraph (id 1)] 1:6-1:14 link https://example.com/guide",
            "\", \" [paragraph (id 1)] 1:43-1:44",
            "\"notes\" [paragraph (id 1)] 1:46-1:50 link https://base.example/dir/notes/a.md",
            "\" and \" [paragraph (id 1)] 1:64-1:68",
            "\"a plan\" [paragraph (id 1)] 1:71-1:77 image https://base.example/dir/plan.png",
            "\".\" [paragraph (id 1)] 1:97-1:97",
        ])
        let relative = try parse("[notes](notes/a.md)")
        let link = try XCTUnwrap(relative.runs.first?.link)
        XCTAssertNil(link.scheme, "Without a base URL a relative link stays relative.")
        XCTAssertEqual(link.relativeString, "notes/a.md")
    }

    /// What a link or an image holds is one run of its text, without styles
    /// of its own; the styles around it stay.
    func testALinksTextIsOneRunWithoutItsStyles() throws {
        XCTAssertEqual(describe(try parse("**See [a *b* `c` ~~d~~](http://u.co/a_b \"T\") now**")), [
            "\"See \" [paragraph (id 1)] stronglyEmphasized 1:3-1:6",
            "\"a b c d\" [paragraph (id 1)] stronglyEmphasized 1:8-1:20 link http://u.co/a_b",
            "\" now\" [paragraph (id 1)] stronglyEmphasized 1:45-1:48",
        ])
        // Its lines are joined.
        XCTAssertEqual(describe(try parse("[one\ntwo  \nthree](http://u.co)")), [
            "\"onetwothree\" [paragraph (id 1)] 1:2-3:5 link http://u.co",
        ])
        // An image among other text is its description; by itself, the image.
        XCTAssertEqual(describe(try parse("[a ![b *c*](i.png)](http://u.co)")), [
            "\"a b c\" [paragraph (id 1)] 1:2-1:9 link http://u.co",
        ])
        XCTAssertEqual(describe(try parse("[![b *c*](i.png)](http://u.co)")), [
            "\"b c\" [paragraph (id 1)] 1:4-1:7 link http://u.co image i.png",
        ])
    }

    func testAnImageWithoutADescriptionIsAnAttachment() throws {
        XCTAssertEqual(describe(try parse("a ![](i.png) b")), [
            "\"a \" [paragraph (id 1)] 1:1-1:2",
            "\"\u{FFFC}\" [paragraph (id 1)] image i.png",
            "\" b\" [paragraph (id 1)] 1:13-1:14",
        ])
        XCTAssertEqual(describe(try parse("[](http://u.co)")), [], "a link without text shows nothing")
    }

    func testAddressesInTextAreLinks() throws {
        XCTAssertEqual(describe(try parse("Visit https://example.com/a or www.example.com and mail a@example.com now")), [
            "\"Visit \" [paragraph (id 1)] 1:1-1:6",
            "\"https://example.com/a\" [paragraph (id 1)] 1:7-1:27 link https://example.com/a",
            "\" or \" [paragraph (id 1)] 1:28-1:31",
            "\"www.example.com\" [paragraph (id 1)] 1:32-1:46 link http://www.example.com",
            "\" and mail \" [paragraph (id 1)] 1:47-1:56",
            "\"a@example.com\" [paragraph (id 1)] 1:57-1:69 link mailto:a@example.com",
            "\" now\" [paragraph (id 1)] 1:70-1:73",
        ])
    }

    func testEscapesAndEntitiesShareTheirTextsRun() throws {
        // The text differs from its source, which the position spans whole.
        XCTAssertEqual(describe(try parse("a \\* b &amp; c")), ["\"a * b & c\" [paragraph (id 1)] 1:1-1:14"])
    }

    /// Every run with a position names its own text in the source, as an
    /// app copying displayed text back to markdown needs; code blocks name
    /// their fences too.
    func testPositionsNameTheRunsText() throws {
        let markdown = """
            ## Hinge update

            I moved the **hinge pin** outward. See [the guide](https://example.com/guide).

            - Lid walls: 2 mm
              - Nested detail
            - [x] Interference checked

            | Part | Mass |
            |:-----|-----:|
            | Lid  | 12 g |
            | Base | 31 g |

            ```python
            result = box(40, 30, 2)
            lid = result.shell(-2)
            ```

            > The clearance is 0.4 mm.

            Unicode — émoji 🙂 and 中文 at 12.5 mm × 3, in *ünïcödé* too.
            """
        let parsed = try parse(markdown)
        var checked = 0
        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            if case .codeBlock = run.presentationIntent?.components.first?.kind {
                let position = try XCTUnwrap(run.markdownSourcePosition)
                XCTAssertEqual(source(position, in: markdown), "```python\n" + text + "```")
                continue
            }
            let position = try XCTUnwrap(run.markdownSourcePosition, text)
            XCTAssertEqual(source(position, in: markdown), text)
            checked += 1
        }
        XCTAssertEqual(checked, 19)
    }

    func testOptions() throws {
        let markdown = "Use **two** holes.\n\nNow."
        let plain = try AttributedString(markdown: markdown)
        XCTAssertNil(plain.runs.first?.markdownSourcePosition, "Positions are given only when asked for.")
        XCTAssertEqual(describe(plain), [
            "\"Use \" [paragraph (id 1)]",
            "\"two\" [paragraph (id 1)] stronglyEmphasized",
            "\" holes.\" [paragraph (id 1)]",
            "\"Now.\" [paragraph (id 2)]",
        ])
        XCTAssertEqual(try AttributedString(markdown: Data(markdown.utf8)), plain)
        XCTAssertEqual(try AttributedString(markdown: markdown, including: \.foundation), plain)

        let french = try AttributedString(markdown: markdown, options: .init(languageCode: "fr"))
        XCTAssertTrue(french.runs.allSatisfy { $0.languageIdentifier == "fr" })

        // Inline syntax only: block syntax stays text, in one paragraph.
        // cmark-gfm keeps whitespace in both inline modes.
        for syntax in [AttributedString.MarkdownParsingOptions.InterpretedSyntax.inlineOnly, .inlineOnlyPreservingWhitespace] {
            let parsed = try AttributedString(markdown: "# Title\n- item **b**  \n\n  x", options: .init(interpretedSyntax: syntax))
            XCTAssertEqual(describe(parsed), [
                "\"# Title\\n- item \" [paragraph (id 1)]",
                "\"b\" [paragraph (id 1)] stronglyEmphasized",
                "\"  \\n\\n  x\" [paragraph (id 1)]",
            ], "\(syntax)")
        }

        // Without extended attributes, `^[text](attributes)` is its text.
        XCTAssertEqual(String(try AttributedString(markdown: "A ^[word](inflect: true).").characters), "A word.")
        XCTAssertEqual(try AttributedString(markdown: "").characters.count, 0)
    }

    func testAttributesReadAsOnAMac() throws {
        var parsed = try parse("# Title\n\nUse **two** holes.")
        let range = try XCTUnwrap(parsed.range(of: "two"))
        XCTAssertEqual(parsed[range].inlinePresentationIntent, .stronglyEmphasized)
        XCTAssertEqual(parsed[range].presentationIntent, PresentationIntent(.paragraph, identity: 2, parent: nil))
        XCTAssertEqual(parsed[range].markdownSourcePosition,
                       AttributedString.MarkdownSourcePosition(startLine: 3, startColumn: 7, endLine: 3, endColumn: 9))
        let headers = parsed.runs[\.presentationIntent].compactMap { intent, _ in intent?.components.first?.kind }
        XCTAssertEqual(headers, [.header(level: 1), .paragraph])

        var container = AttributeContainer()
        container.inlinePresentationIntent = [.emphasized, .code]
        parsed[range].mergeAttributes(container)
        XCTAssertEqual(parsed[range].inlinePresentationIntent, [.emphasized, .code], "A merged value replaces the one before.")
        XCTAssertEqual(AttributeScopes.FoundationAttributes.PresentationIntentAttribute.name, "NSPresentationIntent")
        XCTAssertEqual(AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.name, "NSInlinePresentationIntent")
        XCTAssertEqual(AttributeScopes.FoundationAttributes.MarkdownSourcePositionAttribute.name, "NSMarkdownSourcePosition")
    }

    func testPresentationIntentValues() throws {
        let list = PresentationIntent(.orderedList, identity: 1, parent: nil)
        let item = PresentationIntent(.listItem(ordinal: 1), identity: 2, parent: list)
        let quote = PresentationIntent(.blockQuote, identity: 3, parent: item)
        let paragraph = PresentationIntent(.paragraph, identity: 4, parent: quote)
        XCTAssertEqual(paragraph.components.map(\.identity), [4, 3, 2, 1], "Innermost first.")
        XCTAssertEqual(paragraph.indentationLevel, 2)
        XCTAssertEqual(paragraph.debugDescription, "[paragraph (id 4), blockQuote (id 3), listItem 1 (id 2), orderedList (id 1)]")
        let renumbered = PresentationIntent(types: paragraph.components.map { .init(kind: $0.kind, identity: $0.identity + 10) })
        XCTAssertNotEqual(renumbered, paragraph)
        XCTAssertTrue(renumbered.isEquivalent(paragraph))
        XCTAssertFalse(item.isEquivalent(paragraph))
        let table = PresentationIntent(.table(columns: [.init(alignment: .center)]), identity: 5, parent: nil)
        let encoded = try JSONEncoder().encode([paragraph, table])
        XCTAssertEqual(try JSONDecoder().decode([PresentationIntent].self, from: encoded), [paragraph, table])
        XCTAssertEqual(InlinePresentationIntent.lineBreak.rawValue, 128)
        XCTAssertEqual(InlinePresentationIntent.strikethrough.rawValue, 32)
    }

    // MARK: Helpers

    private func parse(_ markdown: String, baseURL: URL? = nil) throws -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible,
            languageCode: nil, appliesSourcePositionAttributes: true)
        return try AttributedString(markdown: markdown, options: options, baseURL: baseURL)
    }

    /// Each run as its text, blocks, inline styles, position and link or image.
    private func describe(_ string: AttributedString) -> [String] {
        let names: [(InlinePresentationIntent, String)] = [
            (.emphasized, "emphasized"), (.stronglyEmphasized, "stronglyEmphasized"), (.code, "code"),
            (.strikethrough, "strikethrough"), (.softBreak, "softBreak"), (.lineBreak, "lineBreak"),
            (.inlineHTML, "inlineHTML"), (.blockHTML, "blockHTML"),
        ]
        return string.runs.map { run in
            var parts = [String(string[run.range].characters).debugDescription, run.presentationIntent?.debugDescription ?? "nil"]
            if let inline = run.inlinePresentationIntent {
                parts.append(names.filter { inline.contains($0.0) }.map(\.1).joined(separator: "+"))
            }
            if let position = run.markdownSourcePosition {
                parts.append("\(position.startLine):\(position.startColumn)-\(position.endLine):\(position.endColumn)")
            }
            if let link = run.link { parts.append("link \(link.absoluteString)") }
            if let image = run.imageURL { parts.append("image \(image.absoluteString)") }
            return parts.joined(separator: " ")
        }
    }

    /// The source a position names: lines from 1, UTF-8 columns from 1, the
    /// end column that of the last byte, 0 for the line break before.
    private func source(_ position: AttributedString.MarkdownSourcePosition, in markdown: String) -> String {
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        func index(line: Int, column: Int) -> String.Index {
            let content = lines[line - 1]
            return content.utf8.index(content.startIndex, offsetBy: max(0, min(column - 1, content.utf8.count)))
        }
        let start = index(line: position.startLine, column: position.startColumn)
        let end = position.endColumn == 0 ? index(line: position.endLine, column: 1)
            : index(line: position.endLine, column: position.endColumn + 1)
        return String(markdown[start..<end])
    }
}
