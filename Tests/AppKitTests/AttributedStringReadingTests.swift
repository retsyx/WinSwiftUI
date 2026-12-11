@testable import WSUAppKit
import WSUPlatform
import XCTest

/// NSAttributedString read from RTF and HTML: what the writers write comes
/// back, and what word processors and browsers write is read.
final class AttributedStringReadingTests: XCTestCase {
    private let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)

    private func all(_ text: NSAttributedString) -> NSRange { NSRange(location: 0, length: text.length) }

    private func font(_ text: NSAttributedString, _ index: Int) -> NSFont? {
        text.attribute(.font, at: index, effectiveRange: nil) as? NSFont
    }

    private func rgb(_ text: NSAttributedString, _ key: NSAttributedString.Key, _ index: Int) -> [Int]? {
        guard let color = text.attribute(key, at: index, effectiveRange: nil) as? NSColor,
              let (r, g, b, _) = color._extendedSRGB else { return nil }
        return [r, g, b].map { Int(($0 * 255).rounded()) }
    }

    private func number(_ text: NSAttributedString, _ key: NSAttributedString.Key, _ index: Int) -> Double? {
        _NSDocumentAttributes.number(text.attribute(key, at: index, effectiveRange: nil))
    }

    private func style(_ text: NSAttributedString, _ index: Int) -> NSParagraphStyle? {
        text.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
    }

    private func link(_ text: NSAttributedString, _ index: Int) -> String? {
        switch text.attribute(.link, at: index, effectiveRange: nil) {
        case let url as URL: return url.absoluteString
        case let string as String: return string
        default: return nil
        }
    }

    private func index(of word: String, in text: NSAttributedString) -> Int {
        (text.string as NSString).range(of: word).location
    }

    /// Text in most of the attributes the writers write. Runs in two fonts
    /// or paragraph styles are kept apart by one with other attributes.
    private func sample() -> NSAttributedString {
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        centred.headIndent = 20
        centred.firstLineHeadIndent = 10
        centred.paragraphSpacingBefore = 4
        centred.paragraphSpacing = 6
        centred.lineHeightMultiple = 1.5
        let plain = NSParagraphStyle()
        let georgia = NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: "Georgia"]).withSymbolicTraits(.italic),
                             size: 18)!
        let text = NSMutableAttributedString(string: "")
        func add(_ string: String, _ attributes: [NSAttributedString.Key: Any]) {
            var attributes = attributes
            if attributes[.paragraphStyle] == nil { attributes[.paragraphStyle] = centred }
            if attributes[.font] == nil { attributes[.font] = NSFont.systemFont(ofSize: 12) }
            text.append(NSAttributedString(string: string, attributes: attributes))
        }
        add("Plain ", [:])
        add("Bold", [.font: NSFont.boldSystemFont(ofSize: 13)])
        add(" ", [.kern: 2])
        add("Georgia", [.font: georgia])
        add(" red", [.foregroundColor: red, .underlineStyle: NSUnderlineStyle.single.rawValue])
        add(" struck", [.strikethroughStyle: NSUnderlineStyle.double.rawValue])
        add("x", [.superscript: 1])
        add("y", [.baselineOffset: 3])
        add(" ", [.kern: 2])
        add("link", [.link: URL(string: "https://example.com/a?b=1")!])
        add("\n", [:])
        add("Second\tline\u{2028}caf\u{E9} \u{1F600}\n", [.paragraphStyle: plain, .kern: 1])
        return text
    }

    private func checkSample(_ read: NSAttributedString, file: StaticString = #filePath, line: UInt = #line) {
        let original = sample()
        XCTAssertEqual(read.string, original.string, file: file, line: line)
        let plain = font(read, 0)
        XCTAssertEqual(plain?._face, .system, "the system font comes back as it", file: file, line: line)
        XCTAssertEqual(plain?.pointSize, 12, file: file, line: line)
        let bold = font(read, index(of: "Bold", in: read))
        XCTAssertEqual(bold?.pointSize, 13, file: file, line: line)
        XCTAssertEqual(bold?._weight, .bold, file: file, line: line)
        let georgia = font(read, index(of: "Georgia", in: read))
        XCTAssertEqual(georgia?._face, .named("Georgia"), file: file, line: line)
        XCTAssertEqual(georgia?.pointSize, 18, file: file, line: line)
        XCTAssertEqual(georgia?._isItalic, true, file: file, line: line)
        let redIndex = index(of: "red", in: read)
        XCTAssertEqual(rgb(read, .foregroundColor, redIndex), [255, 0, 0], file: file, line: line)
        XCTAssertEqual(number(read, .underlineStyle, redIndex), Double(NSUnderlineStyle.single.rawValue), file: file, line: line)
        XCTAssertEqual(number(read, .strikethroughStyle, index(of: "struck", in: read)),
                       Double(NSUnderlineStyle.double.rawValue), file: file, line: line)
        XCTAssertEqual(number(read, .superscript, index(of: "x", in: read)), 1, file: file, line: line)
        XCTAssertEqual(number(read, .baselineOffset, index(of: "y", in: read)), 3, file: file, line: line)
        XCTAssertEqual(number(read, .kern, index(of: "Second", in: read)), 1, file: file, line: line)
        XCTAssertEqual(link(read, index(of: "link", in: read)), "https://example.com/a?b=1", file: file, line: line)
        let first = style(read, 0)
        XCTAssertEqual(first?.alignment, .center, file: file, line: line)
        XCTAssertEqual(first?.headIndent, 20, file: file, line: line)
        XCTAssertEqual(first?.firstLineHeadIndent, 10, file: file, line: line)
        XCTAssertEqual(first?.paragraphSpacingBefore, 4, file: file, line: line)
        XCTAssertEqual(first?.paragraphSpacing, 6, file: file, line: line)
        XCTAssertEqual(first?.lineHeightMultiple, 1.5, file: file, line: line)
    }

    // MARK: RTF

    func testWhatTheRTFWriterWritesComesBack() throws {
        let text = sample()
        let data = try XCTUnwrap(text.rtf(from: all(text), documentAttributes: [
            .title: "Notes", .author: "Ada", .keywords: ["one", "two"],
            .paperSize: NSValue(size: CGSize(width: 595, height: 842)), .leftMargin: 36,
        ]))
        var attributes: NSDictionary?
        let read = try XCTUnwrap(NSAttributedString(rtf: data, documentAttributes: &attributes))
        checkSample(read)
        let document = try XCTUnwrap(attributes)
        XCTAssertEqual(document[NSAttributedString.DocumentAttributeKey.documentType] as? NSAttributedString.DocumentType, .rtf)
        XCTAssertEqual(document[NSAttributedString.DocumentAttributeKey.title] as? String, "Notes")
        XCTAssertEqual(document[NSAttributedString.DocumentAttributeKey.author] as? String, "Ada")
        XCTAssertEqual(document[NSAttributedString.DocumentAttributeKey.keywords] as? [String], ["one", "two"])
        XCTAssertEqual(_NSDocumentAttributes.size(document[NSAttributedString.DocumentAttributeKey.paperSize]),
                       CGSize(width: 595, height: 842))
        XCTAssertEqual(_NSDocumentAttributes.number(document[NSAttributedString.DocumentAttributeKey.leftMargin]), 36)

        // The same through the document reader, by its type and by its look.
        let typed = try NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                           documentAttributes: nil)
        XCTAssertEqual(typed.string, text.string)
        let guessed = try NSAttributedString(data: data, documentAttributes: nil)
        XCTAssertEqual(guessed.string, text.string)
        XCTAssertNil(NSAttributedString(rtf: Data("not RTF".utf8), documentAttributes: nil))
    }

    func testRTFFromAWordProcessor() throws {
        let source = #"""
        {\rtf1\ansi\ansicpg1252\deff0\nouicompat\deflang1033{\fonttbl{\f0\fnil\fcharset0 Calibri;}{\f1\fswiss\fcharset0 Arial;}{\f2\fnil\fcharset2 Symbol;}}
        {\colortbl ;\red255\green0\blue0;\red0\green0\blue255;}
        {\stylesheet{ Normal;}{\s1 heading 1;}}
        {\*\generator Riched20 10.0.22621}{\info{\title Notes}{\author Ada}}\viewkind4\uc1
        \pard\sa200\sl276\slmult1\f0\fs22\lang9 Hello \b bold\b0  and \cf1 red\cf0 .\par
        \pard\li720\fi-360{\pntext\f2\'B7\tab}A bullet\par
        {\field{\*\fldinst{HYPERLINK "https://example.com/" }}{\fldrslt{\ul\cf2 a link}}}\f0\fs22  \u8364? and caf\'e9\par
        {\*\shppict{\pict\pngblip 89504e47}}\trowd\cellx1000\cellx2000 \intbl one\cell two\cell\row
        }
        """#
        var attributes: NSDictionary?
        let read = try XCTUnwrap(NSAttributedString(rtf: Data(source.utf8), documentAttributes: &attributes))
        XCTAssertEqual(read.string, "Hello bold and red.\n\u{2022}\tA bullet\na link \u{20AC} and caf\u{E9}\none\ttwo\n")
        let hello = try XCTUnwrap(font(read, 0))
        XCTAssertEqual(hello._face, .named("Calibri"))
        XCTAssertEqual(hello.pointSize, 11)
        XCTAssertEqual(font(read, index(of: "bold", in: read))?._weight, .bold)
        XCTAssertEqual(font(read, index(of: "and", in: read))?._weight, .regular)
        XCTAssertEqual(rgb(read, .foregroundColor, index(of: "red", in: read)), [255, 0, 0])
        XCTAssertNil(read.attribute(.foregroundColor, at: index(of: "Hello", in: read), effectiveRange: nil),
                     "the default colour is no colour")
        XCTAssertEqual(style(read, 0)?.paragraphSpacing, 10)
        XCTAssertEqual(Double(style(read, 0)?.lineHeightMultiple ?? 0), 1.15, accuracy: 0.001)
        let bullet = index(of: "A bullet", in: read)
        XCTAssertEqual(style(read, bullet)?.headIndent, 36)
        XCTAssertEqual(style(read, bullet)?.firstLineHeadIndent, 18)
        let linked = index(of: "a link", in: read)
        XCTAssertEqual(link(read, linked), "https://example.com/")
        XCTAssertEqual(number(read, .underlineStyle, linked), 1)
        XCTAssertEqual(rgb(read, .foregroundColor, linked), [0, 0, 255])
        XCTAssertNil(read.attribute(.link, at: index(of: "and caf", in: read), effectiveRange: nil), "the link ends with its field")
        XCTAssertEqual(attributes?[NSAttributedString.DocumentAttributeKey.title] as? String, "Notes")
        XCTAssertEqual(attributes?[NSAttributedString.DocumentAttributeKey.author] as? String, "Ada")
    }

    func testRTFFromTextEdit() throws {
        let source = #"""
        {\rtf1\ansi\ansicpg1252\cocoartf2761
        \cocoatextscaling0\cocoaplatform0{\fonttbl\f0\fswiss\fcharset0 Helvetica;\f1\fnil\fcharset0 Menlo-Regular;}
        {\colortbl;\red255\green255\blue255;\red0\green128\blue0;}
        {\*\expandedcolortbl;;\csgenericrgb\c0\c50196\c0;}
        \paperw11900\paperh16840\margl1440\margr1440\vieww11520\viewh8400\viewkind0
        \pard\tx566\tx1133\pardirnatural\qnatural\partightenfactor0

        \f0\fs24 \cf0 Hello \cf2 green\cf0  \uc0\u8212  \f1 code\
        next line}
        """#
        var attributes: NSDictionary?
        let read = try XCTUnwrap(NSAttributedString(rtf: Data(source.utf8), documentAttributes: &attributes))
        XCTAssertEqual(read.string, "Hello green \u{2014} code\nnext line")
        XCTAssertEqual(font(read, 0)?._face, .named("Helvetica"))
        XCTAssertEqual(font(read, 0)?.pointSize, 12)
        XCTAssertEqual(font(read, index(of: "code", in: read))?._face, .named("Menlo-Regular"))
        XCTAssertEqual(rgb(read, .foregroundColor, index(of: "green", in: read)), [0, 128, 0])
        XCTAssertEqual(style(read, 0)?.alignment, .natural)
        XCTAssertEqual(style(read, 0)?.tabStops.map(\.location), [28.3, 56.65])
        XCTAssertEqual(_NSDocumentAttributes.size(attributes?[NSAttributedString.DocumentAttributeKey.paperSize]),
                       CGSize(width: 595, height: 842))
        XCTAssertEqual(_NSDocumentAttributes.number(attributes?[NSAttributedString.DocumentAttributeKey.cocoaVersion]), 2761)
        XCTAssertEqual(style(read, index(of: "next", in: read))?.tabStops.count, 2, "the last paragraph keeps its formatting")
    }

    func testRTFInACodePage() throws {
        // The document's code page, and a font's character set.
        let cyrillic = #"{\rtf1\ansi\ansicpg1251{\fonttbl{\f0\fnil Arial;}}\f0 \'cf\'f0\'e8\'e2\'e5\'f2}"#
        XCTAssertEqual(try XCTUnwrap(NSAttributedString(rtf: Data(cyrillic.utf8), documentAttributes: nil)).string,
                       "\u{41F}\u{440}\u{438}\u{432}\u{435}\u{442}")
        let charset = #"{\rtf1\ansi\ansicpg1252{\fonttbl{\f0\fnil\fcharset204 Arial;}{\f1\fnil\fcharset0 Arial;}}\f0 \'cf\f1 \'e9}"#
        XCTAssertEqual(try XCTUnwrap(NSAttributedString(rtf: Data(charset.utf8), documentAttributes: nil)).string,
                       "\u{41F}\u{E9}")
    }

    // MARK: HTML

    func testWhatTheHTMLWriterWritesComesBack() throws {
        let text = sample()
        let data = try text.data(from: all(text), documentAttributes: [
            .documentType: NSAttributedString.DocumentType.html, .title: "Notes", .author: "Ada",
        ])
        var attributes: NSDictionary?
        let read = try XCTUnwrap(NSAttributedString(html: data, documentAttributes: &attributes))
        checkSample(read)
        XCTAssertEqual(attributes?[NSAttributedString.DocumentAttributeKey.documentType] as? NSAttributedString.DocumentType, .html)
        XCTAssertEqual(attributes?[NSAttributedString.DocumentAttributeKey.title] as? String, "Notes")
        XCTAssertEqual(attributes?[NSAttributedString.DocumentAttributeKey.author] as? String, "Ada")
        let guessed = try NSAttributedString(data: data, documentAttributes: nil)
        XCTAssertEqual(guessed.string, text.string, "HTML is known by its look")
    }

    func testHTMLFromABrowser() throws {
        let source = """
        <html><body>
        <!--StartFragment--><h1>Title</h1><p>Some <b>bold</b>, <i>italic</i> and <a href="/docs">linked</a>
        text&nbsp;&amp;&#32;more.</p><ul><li>one</li><li>two<br>lines</li></ul>
        <p style="color: rgb(255, 0, 0); font-size: 18px; text-align: right">Red</p><pre>  code
          block</pre><!--EndFragment-->
        </body></html>
        """
        let read = try XCTUnwrap(NSAttributedString(html: Data(source.utf8), baseURL: URL(string: "https://example.com/a/")!,
                                                    documentAttributes: nil))
        XCTAssertEqual(read.string, "Title\nSome bold, italic and linked text\u{A0}& more.\n\u{2022}\tone\n"
                       + "\u{2022}\ttwo\u{2028}lines\nRed\n  code\n  block\n")
        let title = try XCTUnwrap(font(read, 0))
        XCTAssertEqual(title.pointSize, 24)
        XCTAssertEqual(title._weight, .bold)
        XCTAssertEqual(font(read, index(of: "Some", in: read))?._face, .named("Times New Roman"), "a browser's default font")
        XCTAssertEqual(font(read, index(of: "bold", in: read))?._weight, .bold)
        XCTAssertEqual(font(read, index(of: "italic", in: read))?._isItalic, true)
        XCTAssertEqual(link(read, index(of: "linked", in: read)), "https://example.com/docs", "relative to the base URL")
        let one = index(of: "one", in: read)
        XCTAssertEqual(style(read, one)?.headIndent, 40)
        XCTAssertEqual(style(read, one)?.tabStops.map(\.location), [40])
        let redIndex = index(of: "Red", in: read)
        XCTAssertEqual(rgb(read, .foregroundColor, redIndex), [255, 0, 0])
        XCTAssertEqual(font(read, redIndex)?.pointSize, 18)
        XCTAssertEqual(style(read, redIndex)?.alignment, .right)
        XCTAssertEqual(font(read, index(of: "code", in: read))?._face, .systemMonospaced)
    }

    func testHTMLStyleSheetsAndDocumentAttributes() throws {
        let source = """
        <html><head><meta http-equiv="Content-Type" content="text/html; charset=windows-1252"><title>Report</title>
        <meta name="author" content="Ada"><style><!--
        p.MsoNormal, li.MsoNormal {margin:0in; font-size:11.0pt; font-family:"Calibri",sans-serif;}
        .note {color:#00ff00} @page WordSection1 {size:8.5in 11.0in;} a:link {color:blue} div p {color:red}
        --></style></head>
        <body bgcolor="#ffffcc"><div class=WordSection1><p class=MsoNormal>Plain <span class=note>caf\u{E9}</span></p></div></body></html>
        """
        let data = try XCTUnwrap(source.data(using: .windowsCP1252))
        var attributes: NSDictionary?
        let read = try XCTUnwrap(NSAttributedString(html: data, documentAttributes: &attributes))
        XCTAssertEqual(read.string, "Plain caf\u{E9}\n", "in the encoding the document declares")
        XCTAssertEqual(font(read, 0)?._face, .named("Calibri"))
        XCTAssertEqual(font(read, 0)?.pointSize, 11)
        XCTAssertEqual(style(read, 0)?.paragraphSpacing, 0)
        XCTAssertEqual(rgb(read, .foregroundColor, index(of: "caf", in: read)), [0, 255, 0])
        XCTAssertNil(read.attribute(.foregroundColor, at: 0, effectiveRange: nil), "a rule with a combinator is left out")
        XCTAssertEqual(attributes?[NSAttributedString.DocumentAttributeKey.title] as? String, "Report")
        XCTAssertEqual(attributes?[NSAttributedString.DocumentAttributeKey.author] as? String, "Ada")
        let background = attributes?[NSAttributedString.DocumentAttributeKey.backgroundColor] as? NSColor
        XCTAssertEqual(background?._extendedSRGB.map { [$0.r, $0.g, $0.b].map { Int(($0 * 255).rounded()) } }, [255, 255, 204])
        XCTAssertEqual(_NSDocumentAttributes.number(attributes?[NSAttributedString.DocumentAttributeKey.characterEncoding]),
                       Double(String.Encoding.windowsCP1252.rawValue))
    }

    func testAFragmentAsABrowserCopiesIt() throws {
        let source = """
        <html><body>
        <!--StartFragment--><span style="color: rgb(32, 33, 36); font-family: arial, sans-serif; font-size: 14px; \
        font-weight: 400; letter-spacing: normal; text-align: left; text-indent: 0px; white-space: normal; \
        background-color: rgb(255, 255, 255); text-decoration-thickness: initial; text-decoration-style: initial; \
        display: inline !important; float: none;">Some  <b>copied</b>
        text</span><!--EndFragment-->
        </body>
        </html>
        """
        let read = try XCTUnwrap(NSAttributedString(html: Data(source.utf8), documentAttributes: nil))
        XCTAssertEqual(read.string, "Some copied text\n")
        XCTAssertEqual(font(read, 0)?._face, .named("arial"))
        XCTAssertEqual(font(read, 0)?.pointSize, 14)
        XCTAssertEqual(rgb(read, .foregroundColor, 0), [32, 33, 36])
        XCTAssertEqual(font(read, index(of: "copied", in: read))?._weight, .bold)
        XCTAssertNil(read.attribute(.underlineStyle, at: 0, effectiveRange: nil))
    }

    // MARK: Pasteboards and text views

    func testAPasteboardGivesAttributedStringsFromRichText() throws {
        onMainActor {
            installHeadlessPlatform()
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            pasteboard.declareTypes([.rtf, .html, .string], owner: nil)
            pasteboard.setData(Data(#"{\rtf1 plain {\b bold}}"#.utf8), forType: .rtf)
            pasteboard.setString("<p>html</p>", forType: .html)
            pasteboard.setString("plain bold", forType: .string)
            let objects = pasteboard.readObjects(forClasses: [NSAttributedString.self], options: nil) ?? []
            let text = objects.first as? NSAttributedString
            XCTAssertEqual(text?.string, "plain bold", "RTF first")
            XCTAssertEqual((text?.attribute(.font, at: 7, effectiveRange: nil) as? NSFont)?._weight, .bold)

            let window = makeShownWindow()
            let view = NSTextView(frame: rect(0, 0, 200, 100))
            window.contentView?.addSubview(view)
            view.string = ""
            XCTAssertTrue(view.readSelection(from: pasteboard, type: .html))
            XCTAssertEqual(view.string, "html\n")
            view.string = ""
            XCTAssertTrue(view.readSelection(from: pasteboard), "a rich text view reads its preferred type, RTF")
            XCTAssertEqual(view.string, "plain bold")
        }
    }
}
