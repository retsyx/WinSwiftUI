@testable import WSUAppKit
import WSUPlatform
import XCTest

/// NSAttributedString written as plain text, RTF and HTML, and the rich
/// text types on pasteboards.
final class AttributedStringDocumentTests: XCTestCase {
    private let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    private let yellow = NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)

    /// Text in most of the attributes the writers write, in two paragraphs
    /// and an empty one. Runs in two fonts or paragraph styles are kept
    /// apart by one with other attributes: Foundation here traps when it
    /// compares two adjacent runs whose attributes differ only in the
    /// values of fonts or paragraph styles (colours compare).
    private func sample() -> NSAttributedString {
        let text = NSMutableAttributedString(string: "")
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        centred.headIndent = 20
        centred.firstLineHeadIndent = 10
        centred.paragraphSpacingBefore = 4
        centred.paragraphSpacing = 6
        centred.lineSpacing = 2
        centred.lineHeightMultiple = 1.5
        func add(_ string: String, _ attributes: [NSAttributedString.Key: Any] = [:]) {
            var attributes = attributes
            if attributes[.paragraphStyle] == nil { attributes[.paragraphStyle] = centred }
            text.append(NSAttributedString(string: string, attributes: attributes))
        }
        add("Plain ")
        add("Bold", [.font: NSFont.boldSystemFont(ofSize: 13)])
        add(" ")
        add("mono", [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)])
        add(" ")
        add("Red", [.foregroundColor: red, .backgroundColor: yellow])
        add(" under", [.underlineStyle: NSUnderlineStyle.single.rawValue])
        add(" struck", [.strikethroughStyle: NSUnderlineStyle.single.rawValue])
        add("x", [.superscript: 1])
        add("y", [.baselineOffset: 3])
        add(" ")
        add("the link", [.link: "https://example.com/a?b=\"c\"&d"])
        add("\n", [.paragraphStyle: centred])
        let plain = NSParagraphStyle()
        // A kerning of zero, which writes nothing, keeps this run's
        // paragraph style from being compared with the line break's.
        add("Escapes: \\ { } <tag> & \u{E9} \u{1F600}\tend", [.paragraphStyle: plain, .kern: 0])
        add("\n\n", [.paragraphStyle: plain])
        add("Two  spaces", [.paragraphStyle: plain])
        return text
    }

    private func all(_ text: NSAttributedString) -> NSRange { NSRange(location: 0, length: text.length) }

    // MARK: RTF

    func testRTFIsAGroupOfControlWordsInSevenBitText() throws {
        let text = sample()
        let data = try XCTUnwrap(text.rtf(from: all(text), documentAttributes: [:]))
        XCTAssertTrue(data.allSatisfy { $0 < 0x80 }, "RTF is 7-bit")
        let rtf = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(rtf.hasPrefix("{\\rtf1\\ansi\\ansicpg1252\\uc1\\deff0"), rtf)
        XCTAssertTrue(rtf.hasSuffix("}"))
        // Every group is closed: braces balance, escaped ones aside.
        var depth = 0, escaped = false
        for character in rtf {
            if escaped { escaped = false; continue }
            if character == "\\" { escaped = true } else if character == "{" { depth += 1 } else if character == "}" { depth -= 1 }
            XCTAssertGreaterThanOrEqual(depth, 0)
        }
        XCTAssertEqual(depth, 0, "groups balance")

        // The tables.
        XCTAssertTrue(rtf.contains("{\\fonttbl{\\f0\\fswiss\\fcharset0\\fprq2 Segoe UI;}"), "the system font is Segoe UI: \(rtf)")
        XCTAssertTrue(rtf.contains("{\\f1\\fmodern\\fcharset0\\fprq1 Cascadia Mono{\\*\\falt Consolas};}"), "the monospaced one")
        XCTAssertTrue(rtf.contains("{\\colortbl;\\red255\\green0\\blue0;\\red255\\green255\\blue0;}"), "red, then yellow")

        // Character formatting changes where the text's does.
        XCTAssertTrue(rtf.contains("\\pard\\qc\\li400\\fi-200\\sb80\\sa120\\sl360\\slmult1\\slleading40\n"), "the centred paragraph")
        XCTAssertTrue(rtf.contains("Plain \\fs26\\b Bold\\fs24\\b0  \\f1\\fs22 mono\\f0\\fs24  \\cf1\\cb2\\chcbpat2 Red"
                                   + "\\ul\\cf0\\cb0\\chcbpat0  under\\ulnone\\strike  struck\\strike0\\super x\\nosupersub\\up6 y\\up0  "
                                   + "{\\field{\\*\\fldinst{HYPERLINK \"https://example.com/a?b=%22c%22&d\"}}{\\fldrslt the link}}\\par\n"),
                      "bold at 13 points, monospaced at 11, red on yellow, underlined, struck, superscript, raised, "
                      + "and a link as a field: \(rtf)")

        // Escapes and paragraphs.
        XCTAssertTrue(rtf.contains("\\pard\\ql\nEscapes: \\\\ \\{ \\} <tag> & \\u233? \\u-10179?\\u-8704?\\tab end\\par"),
                      "backslash, braces, non-ASCII as \\uN (UTF-16, signed) and tabs: \(rtf)")
        XCTAssertEqual(rtf.components(separatedBy: "\\par\n").count - 1, 3, "a paragraph mark per line break")
        XCTAssertTrue(rtf.hasSuffix("\\pard\\ql\nTwo  spaces}"))
    }

    func testRTFWritesTheDocumentAttributes() throws {
        let text = NSAttributedString(string: "Page")
        let created = DateComponents(calendar: .current, year: 2026, month: 3, day: 4, hour: 5, minute: 6, second: 7).date!
        let data = try text.data(from: all(text), documentAttributes: [
            .documentType: NSAttributedString.DocumentType.rtf,
            .paperSize: NSValue(size: NSSize(width: 612, height: 792)),
            .leftMargin: 72, .rightMargin: 36.0, .topMargin: NSNumber(value: 18), .bottomMargin: CGFloat(9),
            .title: "Report {draft}", .author: "Someone", .keywords: ["a", "b"], .creationTime: created,
            .defaultTabInterval: 36, .viewZoom: 125, .backgroundColor: yellow,
        ])
        let rtf = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(rtf.hasPrefix("{\\rtf1\\ansi\\ansicpg1252\\uc1\\deff0\\deftab720\n"), rtf)
        XCTAssertTrue(rtf.contains("{\\info{\\title Report \\{draft\\}}{\\author Someone}{\\keywords a, b}"
                                   + "{\\creatim\\yr2026\\mo3\\dy4\\hr5\\min6\\sec7}}\n"), rtf)
        XCTAssertTrue(rtf.contains("\\paperw12240\\paperh15840\\margl1440\\margr720\\margt360\\margb180\\viewscale125"), rtf)
        XCTAssertTrue(rtf.contains("{\\sp{\\sn fillColor}{\\sv 65535}}"), "the background as Word writes it: \(rtf)")
        XCTAssertTrue(rtf.hasSuffix("\\pard\\ql\nPage}"))
    }

    func testRTFOfStylesAndTailIndents() throws {
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        style.tailIndent = -36
        style.minimumLineHeight = 20
        style.maximumLineHeight = 20
        let text = NSMutableAttributedString(string: "a", attributes: [.paragraphStyle: style,
                                                                       .underlineStyle: NSUnderlineStyle.double.rawValue,
                                                                       .strikethroughStyle: NSUnderlineStyle.double.rawValue])
        let rtf = String(decoding: try XCTUnwrap(text.rtf(from: all(text))), as: UTF8.self)
        XCTAssertTrue(rtf.contains("\\pard\\qr\\ri720\\sl-400\\slmult0\n"), "exactly 20 points a line: \(rtf)")
        XCTAssertTrue(rtf.contains("\\uldb\\striked1 a}"), "double lines: \(rtf)")
        let wide = NSMutableParagraphStyle()
        wide.tailIndent = 400
        let measured = NSAttributedString(string: "b", attributes: [.paragraphStyle: wide])
        let leading = String(decoding: try XCTUnwrap(measured.rtf(from: all(measured))), as: UTF8.self)
        XCTAssertTrue(leading.contains("\\ri1360"), "a positive tail indent is from the leading margin of a Letter page: \(leading)")
    }

    // MARK: HTML

    func testHTMLIsADocumentOfStyledParagraphsAndSpans() throws {
        let text = sample()
        let data = try text.data(from: all(text), documentAttributes: [.documentType: NSAttributedString.DocumentType.html,
                                                                     .title: "A & B <c>"])
        let html = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(html.hasPrefix("<!DOCTYPE html PUBLIC \"-//W3C//DTD HTML 4.01//EN\""), html)
        XCTAssertTrue(html.contains("<meta http-equiv=\"Content-Type\" content=\"text/html; charset=UTF-8\">"))
        XCTAssertTrue(html.contains("<title>A &amp; B &lt;c&gt;</title>"))
        XCTAssertTrue(html.contains("<body>\n<p style=\"margin: 4px 0px 6px 20px; text-indent: -10px; text-align: center; line-height: 1.5\">"
                                    + "<span style=\"font-family: 'Segoe UI', sans-serif; font-size: 12px\">Plain </span>"), html)
        XCTAssertTrue(html.contains("<span style=\"font-family: 'Segoe UI', sans-serif; font-size: 13px; font-weight: 700\">Bold</span>"))
        XCTAssertTrue(html.contains("font-family: 'Cascadia Mono', Consolas, 'Courier New', monospace; font-size: 11px\">mono</span>"))
        XCTAssertTrue(html.contains("font-size: 12px; color: #ff0000; background-color: #ffff00\">Red</span>"))
        XCTAssertTrue(html.contains("font-size: 12px; text-decoration: underline\"> under</span>"))
        XCTAssertTrue(html.contains("font-size: 12px; text-decoration: line-through\"> struck</span>"))
        XCTAssertTrue(html.contains("vertical-align: super\">x</span>"))
        XCTAssertTrue(html.contains("vertical-align: 3px\">y</span>"))
        XCTAssertTrue(html.contains("<a href=\"https://example.com/a?b=&quot;c&quot;&amp;d\"><span style=\"font-family: 'Segoe UI', sans-serif; font-size: 12px\">the link</span></a></p>"),
                      "a link around its runs: \(html)")
        XCTAssertTrue(html.contains(">Escapes: \\ { } &lt;tag&gt; &amp; \u{E9} \u{1F600}<span style=\"white-space: pre\">\t</span>end</span></p>"),
                      "escaped, in UTF-8, with the tab kept: \(html)")
        XCTAssertTrue(html.contains("<p style=\"margin: 0px 0px 0px 0px\"><br></p>"), "an empty paragraph")
        XCTAssertTrue(html.contains(">Two &nbsp;spaces</span></p>\n</body>\n</html>\n"), "runs of spaces keep their width")
        XCTAssertNil(html.range(of: #"(?<![-\w])color:"#, options: .regularExpression, range: html.range(of: "Escapes")!.lowerBound..<html.endIndex),
                     "text without a colour has none")
    }

    /// A text table is a table, its cells in rows at their columns, and any
    /// other text block a box around its paragraphs.
    func testHTMLOfTablesAndTextBlocks() throws {
        let table = NSTextTable()
        table.numberOfColumns = 3
        table.collapsesBorders = true
        func cell(_ row: Int, _ column: Int, rows: Int = 1, columns: Int = 1) -> NSTextTableBlock {
            NSTextTableBlock(table: table, startingRow: row, rowSpan: rows, startingColumn: column, columnSpan: columns)
        }
        let quote = NSTextBlock()
        quote.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
        quote.setBorderColor(NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), for: .minX)
        quote.setWidth(8, type: .absoluteValueType, for: .padding, edge: .minX)
        let styled = cell(0, 1, columns: 2)
        styled.setWidth(1, type: .absoluteValueType, for: .border)
        styled.setBorderColor(NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        styled.setContentWidth(50, type: .percentageValueType)
        styled.backgroundColor = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
        styled.verticalAlignment = .middleAlignment
        let text = NSMutableAttributedString(string: "")
        func add(_ string: String, _ blocks: [NSTextBlock]) {
            let style = NSMutableParagraphStyle()
            style.textBlocks = blocks
            text.append(NSAttributedString(string: string, attributes: [.paragraphStyle: style]))
        }
        add("Before\n", [])
        add("a\n", [quote, cell(0, 0, rows: 2)])
        add("b\nmore\n", [quote, styled])
        add("c\n", [quote, cell(1, 2)])
        add("quoted\n", [quote])
        add("After", [])
        let html = try XCTUnwrap(String(data: try text.data(from: all(text), documentAttributes: [
            .documentType: NSAttributedString.DocumentType.html, .excludedElements: ["span"]]), encoding: .utf8))
        let body = html.components(separatedBy: "<body>\n").last!.components(separatedBy: "</body>").first!
            .replacingOccurrences(of: " style=\"margin: 0px 0px 0px 0px\"", with: "")
        XCTAssertEqual(body, """
        <p>Before</p>
        <div style="border-style: solid; border-width: 0px 0px 0px 3px; border-color: transparent transparent transparent #0000ff; \
        padding: 0px 0px 0px 8px">
        <table cellspacing="0" cellpadding="0" style="border-collapse: collapse">
        <tbody>
        <tr>
        <td valign="top" rowspan="2">
        <p>a</p>
        </td>
        <td valign="middle" colspan="2" style="width: 50%; border-style: solid; border-width: 1px 1px 1px 1px; \
        border-color: #ff0000 #ff0000 #ff0000 #ff0000; background-color: #00ff00">
        <p>b</p>
        <p>more</p>
        </td>
        </tr>
        <tr>
        <td></td>
        <td valign="top">
        <p>c</p>
        </td>
        </tr>
        </tbody>
        </table>
        <p>quoted</p>
        </div>
        <p>After</p>

        """)
        XCTAssertNil(html.range(of: #"(?<![-\w])color:"#, options: .regularExpression), "no colour the text doesn't have")
    }

    func testHTMLInOtherEncodingsAndWithoutSomeElements() throws {
        let text = NSAttributedString(string: "Caf\u{E9} \u{2713}")
        let latin = try text.data(from: all(text), documentAttributes: [.documentType: NSAttributedString.DocumentType.html,
                                                                      .characterEncoding: String.Encoding.isoLatin1.rawValue])
        let html = try XCTUnwrap(String(data: latin, encoding: .isoLatin1))
        XCTAssertTrue(html.contains("charset=ISO-8859-1"))
        XCTAssertTrue(html.contains(">Caf\u{E9} &#10003;</span>"), "what Latin 1 lacks is a character reference: \(html)")

        let bare = try text.data(from: all(text), documentAttributes: [
            .documentType: NSAttributedString.DocumentType.html,
            .excludedElements: ["DOCTYPE", "html", "head", "body", "span"],
        ])
        XCTAssertEqual(String(data: bare, encoding: .utf8), "<p style=\"margin: 0px 0px 0px 0px\">Caf\u{E9} \u{2713}</p>\n")
    }

    // MARK: Plain text

    func testPlainTextInAnEncoding() throws {
        let text = NSAttributedString(string: "Caf\u{E9} \u{2713}")
        let utf16 = try text.data(from: all(text), documentAttributes: [.documentType: NSAttributedString.DocumentType.plain,
                                                                      .characterEncoding: String.Encoding.utf16.rawValue])
        XCTAssertEqual(utf16, "Caf\u{E9} \u{2713}".data(using: .utf16))
        var attributes: NSDictionary?
        let read = try NSAttributedString(data: utf16, options: [.characterEncoding: String.Encoding.utf16.rawValue],
                                          documentAttributes: &attributes)
        XCTAssertEqual(read.string, text.string)
        XCTAssertEqual(attributes?[NSAttributedString.DocumentAttributeKey.documentType] as? NSAttributedString.DocumentType, .plain)

        // Without an encoding: UTF-8, or the one a byte order mark shows.
        XCTAssertEqual(try NSAttributedString(data: Data("Caf\u{E9}".utf8), documentAttributes: nil).string, "Caf\u{E9}")
        XCTAssertEqual(try NSAttributedString(data: Data([0xFF, 0xFE, 0x41, 0x00]), documentAttributes: nil).string, "A")
        let fonted = try NSAttributedString(data: Data("x".utf8), options: [.defaultAttributes: [NSAttributedString.Key.kern: 2]],
                                            documentAttributes: nil)
        XCTAssertEqual(fonted.attribute(.kern, at: 0, effectiveRange: nil) as? Int, 2)

        XCTAssertThrowsError(try text.data(from: all(text), documentAttributes: [.documentType: NSAttributedString.DocumentType.plain,
                                                                                .characterEncoding: String.Encoding.ascii.rawValue]),
                             "the check mark is not ASCII")
        XCTAssertThrowsError(try text.data(from: all(text), documentAttributes: [:]), "a document type is required")
    }

    // MARK: Pasteboards

    private let markdown = NSPasteboard.PasteboardType("net.daringfireball.markdown")

    /// LAD's copy of a reply: plain text, markdown, RTF and HTML.
    private func writeReply(to pasteboard: NSPasteboard) throws -> (rtf: Data, html: Data) {
        let reply = NSAttributedString(string: "Move the hinge pin.", attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        let rtf = try XCTUnwrap(reply.rtf(from: all(reply), documentAttributes: [:]))
        let html = try reply.data(from: all(reply), documentAttributes: [.documentType: NSAttributedString.DocumentType.html])
        pasteboard.declareTypes([.string, markdown, .rtf, .html], owner: nil)
        XCTAssertTrue(pasteboard.setString("Move the **hinge pin**.", forType: .string))
        XCTAssertTrue(pasteboard.setString("Move the **hinge pin**.", forType: markdown))
        XCTAssertTrue(pasteboard.setData(rtf, forType: .rtf))
        XCTAssertTrue(pasteboard.setData(html, forType: .html))
        return (rtf, html)
    }

    func testANamedPasteboardHoldsTheFourTypesApartFromTheClipboard() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let clipboardChanges = platform.headlessClipboard.changeCount
            let name = NSPasteboard.Name("WSU-rich-text-\(UUID().uuidString)")
            let pasteboard = NSPasteboard(name: name)
            let (rtf, html) = try writeReply(to: pasteboard)

            XCTAssertEqual(pasteboard.types, [.string, markdown, .rtf, .html])
            XCTAssertEqual(pasteboard.string(forType: .string), "Move the **hinge pin**.")
            XCTAssertEqual(pasteboard.string(forType: markdown), "Move the **hinge pin**.")
            XCTAssertEqual(pasteboard.data(forType: .rtf), rtf)
            XCTAssertEqual(pasteboard.data(forType: .html), html)
            XCTAssertEqual(NSPasteboard(name: name).data(forType: .rtf), rtf, "the name is the pasteboard")
            XCTAssertEqual(platform.headlessClipboard.changeCount, clipboardChanges, "the clipboard is not touched")
            XCTAssertNil(NSPasteboard.general.types?.first { $0 == markdown })

            pasteboard.releaseGlobally()
            XCTAssertEqual(NSPasteboard(name: name).types, [], "released, the name names a new, empty pasteboard")
        }
    }

    func testTheGeneralPasteboardGivesTheClipboardTheFourTypes() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let (rtf, html) = try writeReply(to: .general)
            XCTAssertEqual(platform.headlessClipboard.types,
                           ["public.utf8-plain-text", "net.daringfireball.markdown", "public.rtf", "public.html"])
            XCTAssertEqual(platform.headlessClipboard.data(forType: "public.rtf"), rtf)
            XCTAssertEqual(platform.headlessClipboard.data(forType: "public.html"), html)
            XCTAssertEqual(NSPasteboard.general.types, [.string, markdown, .rtf, .html])
            XCTAssertEqual(NSPasteboard.general.string(forType: markdown), "Move the **hinge pin**.")

            // What another application put there is read as it put it.
            platform.headlessClipboard.set([DataItem(type: "public.html", data: Data("<b>theirs</b>".utf8))])
            XCTAssertEqual(NSPasteboard.general.types, [.html])
            XCTAssertEqual(NSPasteboard.general.string(forType: .html), "<b>theirs</b>")
            XCTAssertNil(NSPasteboard.general.data(forType: .rtf))
        }
    }
}
