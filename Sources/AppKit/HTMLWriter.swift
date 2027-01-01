/// Writes an attributed string as an HTML document, as AppKit's HTML export
/// does: a head with the character set and title, and a body of
/// paragraphs, each a `p` with its margins, indent, alignment and line
/// height, holding a `span` per run of formatting, all as inline CSS. Font
/// sizes are in CSS pixels, one per point. A run's colour, background,
/// weight, slant, decorations, baseline and spacing are written when it has
/// them, so text without a colour has none in the HTML. A link is an `a`
/// around its runs. An empty paragraph holds a `br`; runs of spaces keep
/// their width with non-breaking spaces, and tabs are kept in pre-formatted
/// spans. The paragraphs of a text table are in a `table`, and those of any
/// other text block in a `div`, with the block's sizes, borders and colours.
///
/// The document is in UTF-8 unless the attributes name another encoding;
/// characters the encoding lacks are character references. The elements
/// listed under `excludedElements` are left out (of `doctype`, `html`,
/// `head`, `body`, `meta`, `title`, `p`, `span`, `a`, `div`, `table`,
/// `tbody`, `tr` and `td`); `prefixSpaces` indents what the head and body
/// hold.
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
        write(document.paragraphs[...], depth: 0, indent: uses("body") ? indent : "", to: &lines)
        if uses("body") { lines.append("</body>") }
        if uses("html") { lines.append("</html>") }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Blocks

    /// Writes paragraphs whose first `depth` text blocks are written around
    /// them already: each run of them in one text block as a `div`, and each
    /// run in one text table as a `table`.
    private func write(_ paragraphs: ArraySlice<_NSDocumentText.Paragraph>, depth: Int, indent: String, to lines: inout [String]) {
        func block(_ index: Int) -> NSTextBlock? {
            let blocks = paragraphs[index].style?.textBlocks ?? []
            return blocks.count > depth ? blocks[depth] : nil
        }
        var index = paragraphs.startIndex
        while index < paragraphs.endIndex {
            guard let first = block(index) else {
                write(paragraphs[index], isLast: index == document.paragraphs.count - 1, indent: indent, to: &lines)
                index += 1
                continue
            }
            var end = index + 1
            if let cell = first as? NSTextTableBlock {
                while end < paragraphs.endIndex, (block(end) as? NSTextTableBlock)?.table === cell.table { end += 1 }
                write(cell.table, paragraphs[index..<end], depth: depth, indent: indent, to: &lines)
            } else {
                while end < paragraphs.endIndex, block(end) === first { end += 1 }
                if uses("div") { lines.append(indent + "<div\(attribute(style: blockStyle(first)))>") }
                write(paragraphs[index..<end], depth: depth + 1, indent: indent, to: &lines)
                if uses("div") { lines.append(indent + "</div>") }
            }
            index = end
        }
    }

    /// A table: its cells in rows, each as the paragraphs in it. A place no
    /// cell covers, as in a part of a table, is an empty cell.
    private func write(_ table: NSTextTable, _ paragraphs: ArraySlice<_NSDocumentText.Paragraph>, depth: Int, indent: String,
                       to lines: inout [String]) {
        var cells: [(block: NSTextTableBlock, paragraphs: ArraySlice<_NSDocumentText.Paragraph>)] = []
        for index in paragraphs.indices {
            guard let cell = paragraphs[index].style?.textBlocks[depth] as? NSTextTableBlock else { continue }
            if let last = cells.last, last.block === cell {
                cells[cells.count - 1].paragraphs = paragraphs[last.paragraphs.startIndex...index]
            } else {
                cells.append((cell, paragraphs[index...index]))
            }
        }
        let rows = Dictionary(grouping: cells) { $0.block.startingRow }
        /// The first row each column is free in again, past a cell that
        /// spans rows.
        var free: [Int: Int] = [:]
        if uses("table") {
            lines.append(indent + "<table cellspacing=\"0\" cellpadding=\"0\"\(attribute(style: tableStyle(table)))>")
        }
        if uses("tbody") { lines.append(indent + "<tbody>") }
        for row in rows.keys.sorted() {
            if uses("tr") { lines.append(indent + "<tr>") }
            var column = 0
            for (cell, content) in rows[row]!.sorted(by: { $0.block.startingColumn < $1.block.startingColumn }) {
                while column < cell.startingColumn {
                    if free[column, default: 0] <= row, uses("td") { lines.append(indent + "<td></td>") }
                    column += 1
                }
                let columns = max(1, cell.columnSpan), height = max(1, cell.rowSpan)
                for spanned in column..<column + columns { free[spanned] = row + height }
                column += columns
                if uses("td") {
                    let spans = (height > 1 ? " rowspan=\"\(height)\"" : "") + (columns > 1 ? " colspan=\"\(columns)\"" : "")
                    lines.append(indent + "<td valign=\"\(verticalAlignment(cell))\"\(spans)\(attribute(style: blockStyle(cell)))>")
                }
                write(content, depth: depth + 1, indent: indent, to: &lines)
                if uses("td") { lines.append(indent + "</td>") }
            }
            if uses("tr") { lines.append(indent + "</tr>") }
        }
        if uses("tbody") { lines.append(indent + "</tbody>") }
        if uses("table") { lines.append(indent + "</table>") }
    }

    private func attribute(style: String) -> String { style.isEmpty ? "" : " style=\"\(style)\"" }

    private func verticalAlignment(_ block: NSTextBlock) -> String {
        switch block.verticalAlignment {
        case .topAlignment: return "top"
        case .middleAlignment: return "middle"
        case .bottomAlignment: return "bottom"
        case .baselineAlignment: return "baseline"
        }
    }

    private func tableStyle(_ table: NSTextTable) -> String {
        var properties = boxStyle(table)
        if table.collapsesBorders { properties.append("border-collapse: collapse") }
        if table.hidesEmptyCells { properties.append("empty-cells: hide") }
        if table.layoutAlgorithm == .fixedLayoutAlgorithm { properties.append("table-layout: fixed") }
        return properties.joined(separator: "; ")
    }

    private func blockStyle(_ block: NSTextBlock) -> String { boxStyle(block).joined(separator: "; ") }

    /// What a text block says of its box: its size, margins, borders,
    /// padding and background.
    private func boxStyle(_ block: NSTextBlock) -> [String] {
        // The edges as CSS has them, from the top clockwise.
        let edges: [NSRectEdge] = [.minY, .maxX, .maxY, .minX]
        func widths(_ layer: NSTextBlock.Layer) -> String? {
            guard edges.contains(where: { block.width(for: layer, edge: $0) != 0 }) else { return nil }
            return edges.map { length(block.width(for: layer, edge: $0), block.widthValueType(for: layer, edge: $0)) }.joined(separator: " ")
        }
        var properties: [String] = []
        let dimensions: [(NSTextBlock.Dimension, String)] = [
            (.width, "width"), (.minimumWidth, "min-width"), (.maximumWidth, "max-width"),
            (.height, "height"), (.minimumHeight, "min-height"), (.maximumHeight, "max-height"),
        ]
        for (dimension, name) in dimensions where block.value(for: dimension) > 0 {
            properties.append("\(name): \(length(block.value(for: dimension), block.valueType(for: dimension)))")
        }
        if let margin = widths(.margin) { properties.append("margin: \(margin)") }
        if let border = widths(.border) {
            properties.append("border-style: solid")
            properties.append("border-width: \(border)")
            // TextKit draws nothing at an edge without a colour.
            let colors = edges.map { _NSDocumentText.Color(block.borderColor(for: $0)).map(css) ?? "transparent" }
            properties.append("border-color: \(colors.joined(separator: " "))")
        }
        if let padding = widths(.padding) { properties.append("padding: \(padding)") }
        if let color = _NSDocumentText.Color(block.backgroundColor) { properties.append("background-color: \(css(color))") }
        return properties
    }

    private func length(_ value: CGFloat, _ type: NSTextBlock.ValueType) -> String {
        type == .percentageValueType ? number(value) + "%" : px(value)
    }

    // MARK: Paragraphs

    private func write(_ paragraph: _NSDocumentText.Paragraph, isLast: Bool, indent: String, to lines: inout [String]) {
        var line = runs(paragraph)
        if uses("p") {
            if line.isEmpty { line = "<br>" }
            line = "<p\(attribute(style: paragraphStyle(paragraph)))>" + line + "</p>"
        } else if !isLast || paragraph.mark != nil {
            line += "<br>"
        }
        lines.append(indent + line)
    }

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
