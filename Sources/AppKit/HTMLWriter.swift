/// Writes an attributed string as an HTML document, as AppKit's HTML export
/// does: a head with the character set and title, and a body of
/// paragraphs, each a `p` with its margins, indent, alignment and line
/// height, holding a `span` per run of formatting, all as inline CSS. Font
/// sizes are in CSS pixels, one per point. A run's colour, background,
/// weight, slant, decorations, baseline and spacing are written when it has
/// them, so text without a colour has none in the HTML. A link is an `a`
/// around its runs. An empty paragraph holds a `br`; runs of spaces keep
/// their width with non-breaking spaces, and tabs are kept in pre-formatted
/// spans.
///
/// The document is in UTF-8 unless the attributes name another encoding;
/// characters the encoding lacks are character references. The elements
/// listed under `excludedElements` are left out (of `doctype`, `html`,
/// `head`, `body`, `meta`, `title`, `p`, `span` and `a`); `prefixSpaces`
/// indents what the head and body hold.
struct _NSHTMLWriter {
    private let document: _NSDocumentText
    private let attributes: [NSAttributedString.DocumentAttributeKey: Any]
    private let encoding: String.Encoding
    private let excluded: Set<String>
    private let indent: String

    init(_ text: NSAttributedString, documentAttributes: [NSAttributedString.DocumentAttributeKey: Any]) {
        document = _NSDocumentText(text)
        attributes = documentAttributes
        let named = (documentAttributes[.textEncodingName] as? String).flatMap(_NSDocumentAttributes.encoding(ianaName:))
        encoding = _NSDocumentAttributes.encoding(documentAttributes[.characterEncoding]) ?? named ?? .utf8
        excluded = Set((documentAttributes[.excludedElements] as? [String] ?? []).map { $0.lowercased() })
        indent = String(repeating: " ", count: max(0, Int(_NSDocumentAttributes.number(documentAttributes[.prefixSpaces]) ?? 0)))
    }

    func data() throws -> Data {
        guard let data = html.data(using: encoding) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        return data
    }

    private func uses(_ element: String) -> Bool { !excluded.contains(element) }

    var html: String {
        var lines: [String] = []
        if uses("doctype") {
            lines.append(#"<!DOCTYPE html PUBLIC "-//W3C//DTD HTML 4.01//EN" "http://www.w3.org/TR/html4/strict.dtd">"#)
        }
        if uses("html") { lines.append("<html>") }
        if uses("head") {
            lines.append("<head>")
            if uses("meta") {
                let charset = _NSDocumentAttributes.ianaName(of: encoding).map { "; charset=\($0)" } ?? ""
                lines.append(indent + #"<meta http-equiv="Content-Type" content="text/html\#(charset)">"#)
                lines.append(indent + #"<meta http-equiv="Content-Style-Type" content="text/css">"#)
            }
            if uses("title") { lines.append(indent + "<title>\(escape(attributes[.title] as? String ?? ""))</title>") }
            if uses("meta") {
                var fields: [(String, String)] = []
                if let author = attributes[.author] as? String { fields.append(("Author", author)) }
                if let keywords = attributes[.keywords] as? [String] { fields.append(("Keywords", keywords.joined(separator: ", "))) }
                if let comment = attributes[.comment] as? String { fields.append(("Description", comment)) }
                if let copyright = attributes[.copyright] as? String { fields.append(("Copyright", copyright)) }
                for (name, value) in fields {
                    lines.append(indent + "<meta name=\"\(name)\" content=\"\(escape(value, attribute: true))\">")
                }
            }
            lines.append("</head>")
        }
        if uses("body") {
            if let background = _NSDocumentText.Color(attributes[.backgroundColor]) {
                lines.append("<body style=\"background-color: \(css(background))\">")
            } else {
                lines.append("<body>")
            }
        }
        let paragraphs = document.paragraphs
        for (index, paragraph) in paragraphs.enumerated() {
            var line = runs(paragraph)
            if uses("p") {
                if line.isEmpty { line = "<br>" }
                let style = paragraphStyle(paragraph)
                line = (style.isEmpty ? "<p>" : "<p style=\"\(style)\">") + line + "</p>"
            } else if index < paragraphs.count - 1 || paragraph.mark != nil {
                line += "<br>"
            }
            lines.append((uses("body") ? indent : "") + line)
        }
        if uses("body") { lines.append("</body>") }
        if uses("html") { lines.append("</html>") }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Paragraphs

    private func paragraphStyle(_ paragraph: _NSDocumentText.Paragraph) -> String {
        let style = paragraph.style ?? NSParagraphStyle()
        var properties: [String] = []
        // Margins: before, trailing (a negative tail indent), after, leading.
        let trailing = style.tailIndent < 0 ? -style.tailIndent : 0
        properties.append("margin: \(px(style.paragraphSpacingBefore)) \(px(trailing)) \(px(style.paragraphSpacing)) \(px(style.headIndent))")
        if style.tailIndent > 0 { properties.append("max-width: \(px(style.tailIndent - style.headIndent))") }
        if style.firstLineHeadIndent != style.headIndent {
            properties.append("text-indent: \(px(style.firstLineHeadIndent - style.headIndent))")
        }
        switch style.alignment {
        case .left: properties.append("text-align: left")
        case .center: properties.append("text-align: center")
        case .right: properties.append("text-align: right")
        case .justified: properties.append("text-align: justify")
        case .natural: break
        }
        if paragraph.isRightToLeft { properties.append("direction: rtl") }
        if style.lineHeightMultiple > 0 {
            properties.append("line-height: \(number(style.lineHeightMultiple))")
        } else if style.minimumLineHeight > 0, style.maximumLineHeight == style.minimumLineHeight {
            properties.append("line-height: \(px(style.minimumLineHeight))")
        } else if style.minimumLineHeight > 0 {
            properties.append("min-height: \(px(style.minimumLineHeight))")
        }
        return properties.joined(separator: "; ")
    }

    // MARK: Runs

    /// A paragraph's runs, each a span, and a link's an `a` around them.
    private func runs(_ paragraph: _NSDocumentText.Paragraph) -> String {
        var html = ""
        var spaceBefore = true
        let runs = paragraph.runs
        var index = 0
        while index < runs.count {
            let link = uses("a") ? runs[index].link : nil
            if let link { html += "<a href=\"\(escape(link, attribute: true))\">" }
            repeat {
                let run = runs[index]
                let text = escape(run.text, spaceBefore: &spaceBefore, endsParagraph: index == runs.count - 1)
                let style = uses("span") ? runStyle(run) : ""
                html += style.isEmpty ? text : "<span style=\"\(style)\">\(text)</span>"
                index += 1
            } while link != nil && index < runs.count && runs[index].link == link
            if link != nil { html += "</a>" }
        }
        return html
    }

    private func runStyle(_ run: _NSDocumentText.Run) -> String {
        var properties: [String] = []
        let font = run.font
        var families = ([font.family] + font.alternates).map(fontFamily)
        switch font.kind {
        case .sansSerif: families.append("sans-serif")
        case .serif: families.append("serif")
        case .monospaced: families.append("monospace")
        case .other: break
        }
        properties.append("font-family: \(families.joined(separator: ", "))")
        properties.append("font-size: \(px(font.size))")
        if font.weight != 400 { properties.append("font-weight: \(font.weight)") }
        if font.isItalic { properties.append("font-style: italic") }
        if let color = run.foreground { properties.append("color: \(css(color))") }
        if let color = run.background { properties.append("background-color: \(css(color))") }
        var lines: [String] = []
        if run.underline != 0 { lines.append("underline") }
        if run.strikethrough != 0 { lines.append("line-through") }
        if !lines.isEmpty {
            properties.append("text-decoration: \(lines.joined(separator: " "))")
            let style = run.underline != 0 ? run.underline : run.strikethrough
            if style & 0xFF == 0x09 {
                properties.append("text-decoration-style: double")
            } else if style & 0x0F00 == 0x0100 {
                properties.append("text-decoration-style: dotted")
            } else if style & 0x0F00 != 0 {
                properties.append("text-decoration-style: dashed")
            }
            if style & 0xFF == 0x02 { properties.append("text-decoration-thickness: 2px") }
            if let color = run.underline != 0 ? run.underlineColor : run.strikethroughColor {
                properties.append("text-decoration-color: \(css(color))")
            }
        }
        if run.superscript > 0 {
            properties.append("vertical-align: super")
        } else if run.superscript < 0 {
            properties.append("vertical-align: sub")
        } else if run.baselineOffset != 0 {
            properties.append("vertical-align: \(px(run.baselineOffset))")
        }
        if run.kern != 0 { properties.append("letter-spacing: \(px(run.kern))") }
        return properties.joined(separator: "; ")
    }

    // MARK: Values

    private func number(_ value: CGFloat) -> String {
        let rounded = (Double(value) * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }

    private func px(_ value: CGFloat) -> String { value == 0 ? "0px" : number(value) + "px" }

    private func css(_ color: _NSDocumentText.Color) -> String {
        if color.alpha < 1 {
            return "rgba(\(color.red), \(color.green), \(color.blue), \(number(CGFloat(color.alpha))))"
        }
        func hex(_ byte: UInt8) -> String { (byte < 16 ? "0" : "") + String(byte, radix: 16) }
        return "#" + hex(color.red) + hex(color.green) + hex(color.blue)
    }

    /// A family name as CSS takes it: quoted, unless it is a single word.
    private func fontFamily(_ name: String) -> String {
        if !name.isEmpty, name.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "-" }),
           !(name.first?.isNumber ?? false) {
            return name
        }
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        return "'\(escape(escaped, attribute: true))'"
    }

    // MARK: Text

    /// Text as HTML: `&`, `<` and `>` as entities (and `"` in an
    /// attribute), characters the encoding lacks as character references.
    private func escape(_ text: String, attribute: Bool = false) -> String {
        var spaceBefore = false
        return escape(text, spaceBefore: &spaceBefore, endsParagraph: false, attribute: attribute, keepsSpaces: false)
    }

    /// A run's text: as `escape(_:attribute:)`, and a space at the start or
    /// end of its paragraph or after another as a non-breaking space, a tab
    /// in a pre-formatted span, a line separator as a line break.
    /// `spaceBefore` says whether what came before in the paragraph ends
    /// with a space, or nothing did.
    private func escape(_ text: String, spaceBefore: inout Bool, endsParagraph: Bool, attribute: Bool = false,
                        keepsSpaces: Bool = true) -> String {
        var result = ""
        let scalars = Array(text.unicodeScalars)
        let wide = encoding == .utf8 || encoding == .utf16 || encoding == .utf16BigEndian
            || encoding == .utf16LittleEndian || encoding == .utf32 || encoding == .unicode
        for (index, scalar) in scalars.enumerated() {
            let isSpace = scalar == " "
            defer { spaceBefore = isSpace }
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"" where attribute: result += "&quot;"
            case " " where keepsSpaces:
                let last = endsParagraph && index == scalars.count - 1
                result += spaceBefore || last ? "&nbsp;" : " "
            case "\t" where keepsSpaces: result += "<span style=\"white-space: pre\">\t</span>"
            case "\u{2028}" where keepsSpaces, "\u{0C}" where keepsSpaces: result += "<br>"
            case "\u{A0}": result += "&nbsp;"
            case "\u{FFFC}": break
            default:
                if scalar.value < 0x20, scalar != "\t" { continue }
                if scalar.isASCII || wide || String(scalar).canBeConverted(to: encoding) {
                    result.unicodeScalars.append(scalar)
                } else {
                    result += "&#\(scalar.value);"
                }
            }
        }
        return result
    }
}
