/// Writes an attributed string as RTF, in the control words of the RTF 1.9
/// specification that word processors read, and a few of Cocoa's own that
/// others skip (`\slleading`, `\slmaximum`, `\strikec`, `\readonlydoc`).
///
/// The document is 7-bit text: characters beyond ASCII are `\uN?`, with a
/// question mark for readers without Unicode; `\`, `{` and `}` are escaped.
/// A font is an entry of the font table, with the family its system face
/// is shown in on Windows and the families that stand in for it
/// (`\*\falt`); its size, weight (bold from semibold up) and slant are
/// character formatting. Colours are entries of the colour table, without
/// their opacity. A link is a HYPERLINK field around its runs. Each
/// paragraph starts with `\pard` and its alignment, indents, spacing, line
/// height and tab stops; its end takes the formatting of its own character.
struct _NSRTFWriter {
    private let document: _NSDocumentText
    private let attributes: [NSAttributedString.DocumentAttributeKey: Any]

    init(_ text: NSAttributedString, documentAttributes: [NSAttributedString.DocumentAttributeKey: Any]) {
        document = _NSDocumentText(text)
        attributes = documentAttributes
    }

    var data: Data { Data(rtf.utf8) }

    /// The character formatting in effect, as indexes into the tables.
    private struct CharacterState: Equatable {
        var font = 0
        var halfPoints = 24
        var bold = false
        var italic = false
        var underline = 0
        var underlineColor = 0
        var strikethrough = 0
        var strikethroughColor = 0
        var foreground = 0
        var background = 0
        var superscript = 0
        var offsetHalfPoints = 0
        var kernTwips = 0
    }

    private struct FontEntry: Hashable {
        var family: String
        var alternates: [String]
        var kind: _NSDocumentText.Font.Kind
    }

    var rtf: String {
        // The tables, in the order the text first uses their entries.
        var fonts: [FontEntry] = []
        var colors: [_NSDocumentText.Color] = []
        func fontIndex(_ font: _NSDocumentText.Font) -> Int {
            let entry = FontEntry(family: font.family, alternates: font.alternates, kind: font.kind)
            if let index = fonts.firstIndex(of: entry) { return index }
            fonts.append(entry)
            return fonts.count - 1
        }
        func colorIndex(_ color: _NSDocumentText.Color?) -> Int {
            guard let color = color?.opaque else { return 0 }
            if let index = colors.firstIndex(of: color) { return index + 1 }
            colors.append(color)
            return colors.count
        }
        func state(of run: _NSDocumentText.Run) -> CharacterState {
            var state = CharacterState()
            state.font = fontIndex(run.font)
            state.halfPoints = Int((run.font.size * 2).rounded())
            state.bold = run.font.isBold
            state.italic = run.font.isItalic
            state.underline = run.underline
            state.underlineColor = run.underline != 0 ? colorIndex(run.underlineColor) : 0
            state.strikethrough = run.strikethrough
            state.strikethroughColor = run.strikethrough != 0 ? colorIndex(run.strikethroughColor) : 0
            state.foreground = colorIndex(run.foreground)
            state.background = colorIndex(run.background)
            state.superscript = run.superscript.signum()
            state.offsetHalfPoints = Int((run.baselineOffset * 2).rounded())
            state.kernTwips = _NSDocumentText.twips(run.kern)
            return state
        }

        var body = ""
        var current = CharacterState()
        for paragraph in document.paragraphs {
            body += paragraphControls(paragraph)
            var index = 0
            let runs = paragraph.runs
            while index < runs.count {
                guard let link = runs[index].link else {
                    body += text(runs[index], in: state(of: runs[index]), from: &current)
                    index += 1
                    continue
                }
                // A link's runs are the result of a field; the field's group
                // keeps their formatting to itself.
                var inField = current
                body += "{\\field{\\*\\fldinst{HYPERLINK \"\(Self.escape(Self.fieldArgument(link)))\"}}{\\fldrslt "
                while index < runs.count, runs[index].link == link {
                    body += text(runs[index], in: state(of: runs[index]), from: &inField)
                    index += 1
                }
                body += "}}"
            }
            if let mark = paragraph.mark {
                body += controls(from: current, to: state(of: mark))
                current = state(of: mark)
                body += "\\par\n"
            }
        }

        var header = "{\\rtf1\\ansi\\ansicpg1252\\uc1\\deff0"
        if let interval = number(.defaultTabInterval), interval > 0 { header += "\\deftab\(_NSDocumentText.twips(interval))" }
        header += "\n{\\fonttbl"
        if fonts.isEmpty { fonts.append(FontEntry(family: "Segoe UI", alternates: [], kind: .sansSerif)) }
        for (index, font) in fonts.enumerated() {
            let family: String
            switch font.kind {
            case .sansSerif: family = "\\fswiss"
            case .serif: family = "\\froman"
            case .monospaced: family = "\\fmodern"
            case .other: family = "\\fnil"
            }
            let pitch = font.kind == .monospaced ? "\\fprq1" : font.kind == .other ? "" : "\\fprq2"
            let alternate = font.alternates.first.map { "{\\*\\falt \(Self.escape($0))}" } ?? ""
            header += "{\\f\(index)\(family)\\fcharset0\(pitch) \(Self.escape(font.family))\(alternate);}"
        }
        header += "}\n{\\colortbl;"
        for color in colors { header += "\\red\(color.red)\\green\(color.green)\\blue\(color.blue);" }
        header += "}\n"
        header += information
        header += documentControls
        return header + body + "}"
    }

    // MARK: The document

    private func number(_ key: NSAttributedString.DocumentAttributeKey) -> CGFloat? {
        _NSDocumentAttributes.number(attributes[key]).map { CGFloat($0) }
    }

    /// The width text has between the margins, for a tail indent measured
    /// from the leading margin: the document's paper and margins, or US
    /// Letter with inch margins.
    private var textWidth: CGFloat {
        let paper = _NSDocumentAttributes.size(attributes[.paperSize]) ?? CGSize(width: 612, height: 792)
        return paper.width - (number(.leftMargin) ?? 72) - (number(.rightMargin) ?? 72)
    }

    /// The page and view settings the attributes give.
    private var documentControls: String {
        var controls = ""
        if let paper = _NSDocumentAttributes.size(attributes[.paperSize]) {
            controls += "\\paperw\(_NSDocumentText.twips(paper.width))\\paperh\(_NSDocumentText.twips(paper.height))"
        }
        for (key, word) in [(NSAttributedString.DocumentAttributeKey.leftMargin, "margl"), (.rightMargin, "margr"),
                            (.topMargin, "margt"), (.bottomMargin, "margb")] {
            if let margin = number(key) { controls += "\\\(word)\(_NSDocumentText.twips(margin))" }
        }
        if let view = _NSDocumentAttributes.size(attributes[.viewSize]) {
            controls += "\\vieww\(_NSDocumentText.twips(view.width))\\viewh\(_NSDocumentText.twips(view.height))"
        }
        if let zoom = number(.viewZoom) { controls += "\\viewscale\(Int(zoom.rounded()))" }
        if let mode = number(.viewMode) { controls += "\\viewkind\(Int(mode))" }
        if let readOnly = number(.readOnly), readOnly > 0 { controls += "\\readonlydoc1" }
        if let factor = number(.hyphenationFactor), factor > 0 { controls += "\\hyphauto1" }
        if let background = _NSDocumentText.Color(attributes[.backgroundColor]) {
            // Word's form: a background shape, shown in the normal view too.
            let fill = Int(background.red) + Int(background.green) << 8 + Int(background.blue) << 16
            controls += "\\viewbksp1{\\*\\background{\\shp{\\*\\shpinst{\\sp{\\sn shapeType}{\\sv 1}}{\\sp{\\sn fillColor}{\\sv \(fill)}}}}}"
        }
        return controls.isEmpty ? "" : controls + "\n"
    }

    /// The information group: title, author and the other fields given.
    private var information: String {
        var fields = ""
        func add(_ key: NSAttributedString.DocumentAttributeKey, _ destination: String) {
            if let value = attributes[key] as? String { fields += "{\\\(destination) \(Self.escape(value))}" }
        }
        add(.title, "title")
        add(.subject, "subject")
        add(.author, "author")
        add(.manager, "manager")
        add(.company, "company")
        add(.editor, "operator")
        add(.category, "category")
        if let keywords = attributes[.keywords] as? [String] {
            fields += "{\\keywords \(Self.escape(keywords.joined(separator: ", ")))}"
        } else {
            add(.keywords, "keywords")
        }
        add(.comment, "doccomm")
        add(.copyright, "*\\copyright")
        for (key, destination) in [(NSAttributedString.DocumentAttributeKey.creationTime, "creatim"), (.modificationTime, "revtim")] {
            guard let date = attributes[key] as? Date else { continue }
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            fields += "{\\\(destination)\\yr\(parts.year ?? 0)\\mo\(parts.month ?? 0)\\dy\(parts.day ?? 0)"
                + "\\hr\(parts.hour ?? 0)\\min\(parts.minute ?? 0)\\sec\(parts.second ?? 0)}"
        }
        return fields.isEmpty ? "" : "{\\info\(fields)}\n"
    }

    // MARK: Paragraphs

    private func paragraphControls(_ paragraph: _NSDocumentText.Paragraph) -> String {
        var controls = "\\pard"
        guard let style = paragraph.style else { return controls + "\\ql\n" }
        if paragraph.isRightToLeft { controls += "\\rtlpar" }
        switch style.alignment {
        case .left: controls += "\\ql"
        case .center: controls += "\\qc"
        case .right: controls += "\\qr"
        case .justified: controls += "\\qj"
        case .natural: controls += paragraph.isRightToLeft ? "\\qr" : "\\ql"
        }
        let twips = _NSDocumentText.twips
        if style.headIndent != 0 { controls += "\\li\(twips(style.headIndent))" }
        if style.firstLineHeadIndent != style.headIndent { controls += "\\fi\(twips(style.firstLineHeadIndent - style.headIndent))" }
        // A tail indent of zero or less is from the trailing margin; one
        // greater is from the leading margin.
        if style.tailIndent < 0 {
            controls += "\\ri\(twips(-style.tailIndent))"
        } else if style.tailIndent > 0 {
            controls += "\\ri\(twips(max(0, textWidth - style.tailIndent)))"
        }
        if style.paragraphSpacingBefore > 0 { controls += "\\sb\(twips(style.paragraphSpacingBefore))" }
        if style.paragraphSpacing > 0 { controls += "\\sa\(twips(style.paragraphSpacing))" }
        if style.lineHeightMultiple > 0 {
            controls += "\\sl\(Int((style.lineHeightMultiple * 240).rounded()))\\slmult1"
        } else if style.minimumLineHeight > 0, style.maximumLineHeight == style.minimumLineHeight {
            controls += "\\sl-\(twips(style.minimumLineHeight))\\slmult0"
        } else {
            if style.minimumLineHeight > 0 { controls += "\\sl\(twips(style.minimumLineHeight))\\slmult0" }
            if style.maximumLineHeight > 0 { controls += "\\slmaximum\(twips(style.maximumLineHeight))" }
        }
        if style.lineSpacing > 0 { controls += "\\slleading\(twips(style.lineSpacing))" }
        for tab in paragraph.tabs {
            switch tab.alignment {
            case .left: break
            case .center: controls += "\\tqc"
            case .right: controls += "\\tqr"
            case .decimal: controls += "\\tqdec"
            }
            controls += "\\tx\(twips(tab.location))"
        }
        return controls + "\n"
    }

    // MARK: Runs

    /// A run's text after the control words that change the formatting in
    /// effect to the run's.
    private func text(_ run: _NSDocumentText.Run, in state: CharacterState, from current: inout CharacterState) -> String {
        let change = controls(from: current, to: state)
        current = state
        return change + Self.escape(run.text)
    }

    /// The control words that change one character formatting to another,
    /// with the space that ends them.
    private func controls(from old: CharacterState, to new: CharacterState) -> String {
        var words = ""
        if new.font != old.font { words += "\\f\(new.font)" }
        if new.halfPoints != old.halfPoints { words += "\\fs\(new.halfPoints)" }
        if new.bold != old.bold { words += new.bold ? "\\b" : "\\b0" }
        if new.italic != old.italic { words += new.italic ? "\\i" : "\\i0" }
        if new.underline != old.underline { words += Self.underline(new.underline) }
        if new.underlineColor != old.underlineColor { words += "\\ulc\(new.underlineColor)" }
        if new.strikethrough != old.strikethrough {
            if old.strikethrough & 0xFF == 0x09 { words += "\\striked0" }
            if new.strikethrough == 0 {
                words += "\\strike0"
            } else if new.strikethrough & 0xFF == 0x09 {
                words += "\\striked1"
            } else {
                words += "\\strike"
            }
        }
        if new.strikethroughColor != old.strikethroughColor { words += "\\strikec\(new.strikethroughColor)" }
        if new.foreground != old.foreground { words += "\\cf\(new.foreground)" }
        if new.background != old.background { words += "\\cb\(new.background)\\chcbpat\(new.background)" }
        if new.superscript != old.superscript { words += new.superscript > 0 ? "\\super" : new.superscript < 0 ? "\\sub" : "\\nosupersub" }
        if new.offsetHalfPoints != old.offsetHalfPoints {
            words += new.offsetHalfPoints < 0 ? "\\dn\(-new.offsetHalfPoints)" : "\\up\(new.offsetHalfPoints)"
        }
        if new.kernTwips != old.kernTwips { words += "\\expnd\(new.kernTwips / 5)\\expndtw\(new.kernTwips)" }
        return words.isEmpty ? "" : words + " "
    }

    /// The control word of an `NSUnderlineStyle`.
    private static func underline(_ style: Int) -> String {
        guard style != 0 else { return "\\ulnone" }
        if style & 0x8000 != 0 { return "\\ulw" }
        let thick = style & 0xFF == 0x02
        switch (style & 0xFF == 0x09, thick, style & 0x0F00) {
        case (true, _, _): return "\\uldb"
        case (_, true, 0x0100): return "\\ulthd"
        case (_, true, 0x0200): return "\\ulthdash"
        case (_, true, 0x0300): return "\\ulthdashd"
        case (_, true, 0x0400): return "\\ulthdashdd"
        case (_, true, _): return "\\ulth"
        case (_, _, 0x0100): return "\\uld"
        case (_, _, 0x0200): return "\\uldash"
        case (_, _, 0x0300): return "\\uldashd"
        case (_, _, 0x0400): return "\\uldashdd"
        default: return "\\ul"
        }
    }

    // MARK: Text

    /// A link as a field's quoted argument: its quotation marks as `%22`.
    private static func fieldArgument(_ link: String) -> String {
        link.replacingOccurrences(of: "\"", with: "%22")
    }

    /// Text as RTF: `\`, `{` and `}` escaped, tabs, line separators, page
    /// breaks and the special spaces and hyphens as their control words, and
    /// characters beyond ASCII as `\uN?`, a UTF-16 unit each, signed. Other
    /// control characters and attachments' placeholders are left out.
    static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x5C: result += "\\\\"
            case 0x7B: result += "\\{"
            case 0x7D: result += "\\}"
            case 0x09: result += "\\tab "
            case 0x2028: result += "\\line "
            case 0x0C: result += "\\page "
            case 0xA0: result += "\\~"
            case 0xAD: result += "\\-"
            case 0x2011: result += "\\_"
            case 0xFFFC: break
            case 0x20...0x7E: result.unicodeScalars.append(scalar)
            case 0..<0x20, 0x7F: break
            default:
                for unit in String(scalar).utf16 { result += "\\u\(Int16(bitPattern: unit))?" }
            }
        }
        return result
    }
}
