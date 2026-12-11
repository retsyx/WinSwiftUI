/// Reads RTF as AppKit's RTF reader does: the text, with each run's font,
/// size, weight, slant, colours, underline and strikethrough, superscript,
/// baseline offset, character spacing and link, and each paragraph's
/// alignment, indents, spacing, line height and tab stops; and the
/// document's attributes: its paper, margins, view, default tab interval,
/// read-only flag and information fields.
///
/// Fonts are found by family. The families the RTF writer gives the system
/// faces (`_NSDocumentText.Font`) come back as the system fonts; any other
/// is that family, which the platform resolves. `\par` ends a paragraph with
/// a line feed, `\line` is a line separator, `\page` a form feed. A table's
/// cells are separated by tabs and its rows are paragraphs. Pictures,
/// objects, headers, footers, footnotes, comments and the tables of styles,
/// lists and revisions are left out; a HYPERLINK field's result is its text,
/// with the link. Characters are read as Unicode (`\uN`) or in the code page
/// of the font's character set, or of the document.
struct _NSRTFReader {
    let text: NSAttributedString
    let documentAttributes: [NSAttributedString.DocumentAttributeKey: Any]

    /// Reads `data`, or returns nil when it is not RTF.
    init?(_ data: Data) {
        let bytes = [UInt8](data)
        var start = 0
        while start < bytes.count, bytes[start] == 0x20 || bytes[start] == 0x09 || bytes[start] == 0x0D || bytes[start] == 0x0A {
            start += 1
        }
        guard bytes[start...].starts(with: Array("{\\rtf".utf8)) else { return nil }
        var parser = _NSRTFParser(bytes, from: start)
        parser.parse()
        text = parser.output
        documentAttributes = parser.document
    }
}

// MARK: Formatting

/// Character formatting as RTF states it: indexes into the tables, sizes
/// in half-points and twips.
private struct _RTFCharacterFormat: Hashable {
    var font = -1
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
    var hidden = false
    var link: String?
}

private struct _RTFTab: Hashable {
    var twips: Int
    var alignment: NSTextAlignment
    var decimal: Bool
}

/// Paragraph formatting as RTF states it, in twips.
private struct _RTFParagraphFormat: Hashable {
    var alignment: NSTextAlignment = .natural
    var left = 0
    var right = 0
    var firstLine = 0
    var before = 0
    var after = 0
    /// `\sl`: positive for at least, negative for exactly; a multiple of
    /// 240 when `lineMultiple`.
    var line = 0
    var lineMultiple = false
    var leading = 0
    var maximum = 0
    var tabs: [_RTFTab] = []
    /// The kind of the tab stop that the next `\tx` sets.
    var nextTabAlignment = NSTextAlignment.left
    var nextTabIsDecimal = false
    var rightToLeft = false
}

/// Where a group's text goes.
private enum _RTFDestination: Equatable {
    case text
    case skip
    case fontTable
    case colorTable
    /// The information group, or one of its text fields.
    case information(NSAttributedString.DocumentAttributeKey?)
    /// A creation or revision time in the information group.
    case time(NSAttributedString.DocumentAttributeKey)
    case fieldInstruction
}

private struct _RTFGroup {
    var destination = _RTFDestination.text
    var character = _RTFCharacterFormat()
    var paragraph = _RTFParagraphFormat()
    /// How many characters stand in for each `\uN` (`\ucN`).
    var unicodeSkip = 1
    /// Whether this group began its destination, which ends with it.
    var beganDestination = false
}

private struct _RTFFont {
    var family = ""
    var kind = _NSDocumentText.Font.Kind.other
    var codePage: Int?
    /// The Symbol font's character set, whose bullet is not Windows Latin 1's.
    var isSymbol = false
}

// MARK: The parser

private struct _NSRTFParser {
    private let bytes: [UInt8]
    private var index: Int
    private var group = _RTFGroup()
    private var stack: [_RTFGroup] = []

    let output = NSMutableAttributedString(string: "")
    var document: [NSAttributedString.DocumentAttributeKey: Any] = [.documentType: NSAttributedString.DocumentType.rtf]

    // The tables.
    private var fonts: [Int: _RTFFont] = [:]
    private var colors: [NSColor?] = []
    private var defaultFont = 0
    private var codePage = 1252

    // What is being read.
    private var pendingBytes: [UInt8] = []
    private var pendingUnits: [UInt16] = []
    /// Fallback characters still to skip after a `\uN`.
    private var skipping = 0
    /// A `\*` was read: an unknown destination after it is skipped.
    private var optionalDestination = false
    private var fontEntry: (number: Int, font: _RTFFont)?
    private var colorEntry: (red: Int, green: Int, blue: Int, given: Bool) = (0, 0, 0, false)
    private var informationText = ""
    private var time = DateComponents()
    private var fieldInstruction = ""
    /// A table cell ended: the next text in its row follows a tab.
    private var cellEnded = false

    // The text so far.
    private var run = ""
    private var runFormat: _RTFCharacterFormat?
    private var paragraphStart = 0
    private var paragraphStyles: [_RTFParagraphFormat: NSParagraphStyle] = [:]
    private var attributeCache: [_RTFCharacterFormat: [NSAttributedString.Key: Any]] = [:]

    init(_ bytes: [UInt8], from start: Int) {
        self.bytes = bytes
        index = start
    }

    mutating func parse() {
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case UInt8(ascii: "{"):
                flushCharacters()
                skipping = 0
                stack.append(group)
                group.beganDestination = false
                index += 1
            case UInt8(ascii: "}"):
                flushCharacters()
                skipping = 0
                endGroup()
                index += 1
            case UInt8(ascii: "\\"):
                index += 1
                controlSequence()
            case 0x0D, 0x0A:
                index += 1
            default:
                index += 1
                if skipping > 0 {
                    skipping -= 1
                } else {
                    pendingBytes.append(byte)
                }
            }
        }
        flushCharacters()
        flushRun()
        if output.length > paragraphStart { endParagraph(addingMark: false) }
    }

    // MARK: Groups

    private mutating func endGroup() {
        if group.beganDestination {
            switch group.destination {
            case .fontTable:
                commitFont()
            case .information(let key?):
                let value = informationText.trimmingCharacters(in: .whitespaces)
                if key == .keywords {
                    document[key] = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                } else if !value.isEmpty {
                    document[key] = value
                }
            case .time(let key):
                if let date = Calendar.current.date(from: time) { document[key] = date }
            default:
                break
            }
        } else if group.destination == .fontTable, let entry = fontEntry, !entry.font.family.isEmpty,
                  stack.last?.destination == .fontTable {
            // A font's own group within the table.
            commitFont()
        }
        if stack.count == 1, group.destination == .text {
            // The document's group ends: its last paragraph, in its formatting.
            flushRun()
            if output.length > paragraphStart { endParagraph(addingMark: false) }
        }
        if let outer = stack.popLast() {
            group = outer
        }
        optionalDestination = false
    }

    private mutating func begin(_ destination: _RTFDestination) {
        group.destination = destination
        group.beganDestination = true
    }

    // MARK: Control words and symbols

    private mutating func controlSequence() {
        guard index < bytes.count else { return }
        let first = bytes[index]
        if Self.isLetter(first) {
            let start = index
            while index < bytes.count, Self.isLetter(bytes[index]), index - start < 32 { index += 1 }
            let word = String(decoding: bytes[start..<index], as: UTF8.self)
            var parameter: Int?
            if index < bytes.count, bytes[index] == UInt8(ascii: "-") || Self.isDigit(bytes[index]) {
                let negative = bytes[index] == UInt8(ascii: "-")
                if negative { index += 1 }
                var value = 0
                var digits = 0
                while index < bytes.count, Self.isDigit(bytes[index]) {
                    if digits < 10 { value = value * 10 + Int(bytes[index] - UInt8(ascii: "0")) }
                    digits += 1
                    index += 1
                }
                parameter = negative ? -value : value
            }
            if index < bytes.count, bytes[index] == 0x20 { index += 1 }
            controlWord(word, parameter)
            return
        }
        index += 1
        switch first {
        case UInt8(ascii: "'"):
            guard index + 1 < bytes.count, let high = Self.hex(bytes[index]), let low = Self.hex(bytes[index + 1]) else { return }
            index += 2
            if skipping > 0 {
                skipping -= 1
            } else {
                pendingBytes.append(high << 4 | low)
            }
        case UInt8(ascii: "*"):
            optionalDestination = true
        case UInt8(ascii: "\\"), UInt8(ascii: "{"), UInt8(ascii: "}"):
            if skipping > 0 {
                skipping -= 1
            } else {
                pendingBytes.append(first)
            }
        case UInt8(ascii: "~"): character(0x00A0)
        case UInt8(ascii: "-"): character(0x00AD)
        case UInt8(ascii: "_"): character(0x2011)
        case 0x0D, 0x0A: paragraph()
        case 0x09: character(0x09)
        default: break
        }
    }

    private mutating func controlWord(_ word: String, _ parameter: Int?) {
        let optional = optionalDestination
        optionalDestination = false
        if word != "u" { flushCharacters() }
        let on = (parameter ?? 1) != 0
        switch word {
        // Destinations.
        case "fonttbl": begin(.fontTable)
        case "colortbl":
            begin(.colorTable)
            colorEntry = (0, 0, 0, false)
        case "info": begin(.information(nil))
        case "title": information(.title)
        case "subject": information(.subject)
        case "author": information(.author)
        case "manager": information(.manager)
        case "company": information(.company)
        case "operator": information(.editor)
        case "category": information(.category)
        case "keywords": information(.keywords)
        case "doccomm": information(.comment)
        case "copyright": information(.copyright)
        case "creatim", "revtim":
            begin(.time(word == "creatim" ? .creationTime : .modificationTime))
            time = DateComponents()
        case "yr": time.year = parameter
        case "mo": time.month = parameter
        case "dy": time.day = parameter
        case "hr": time.hour = parameter
        case "min": time.minute = parameter
        case "sec": time.second = parameter
        case "field": fieldInstruction = ""
        case "fldinst": begin(.fieldInstruction)
        case "fldrslt":
            begin(.text)
            if let link = Self.hyperlink(fieldInstruction) { group.character.link = link }
        case "pntext", "listtext":
            // The number or bullet a list paragraph shows, as text.
            break
        case "stylesheet", "listtable", "listoverridetable", "rsidtbl", "revtbl", "pgdsctbl", "filetbl", "pict",
             "object", "nonshppict", "shp", "shpinst", "shppict", "header", "headerl", "headerr", "headerf", "footer",
             "footerl", "footerr", "footerf", "footnote", "annotation", "atnid", "atnauthor", "atndate", "atnref",
             "bkmkstart", "bkmkend", "xe", "tc", "txe", "rxe", "falt", "panose", "fname", "fontemb", "fontfile",
             "generator", "themedata", "colorschememapping", "latentstyles", "datastore", "xmlnstbl", "mmathPr",
             "userprops", "docvar", "ftnsep", "ftnsepc", "aftnsep", "aftnsepc", "background", "expandedcolortbl",
             "objdata", "objclass", "result", "pn", "listpicture", "wgrffmtfilter", "defchp", "defpap", "pgptbl":
            begin(.skip)
        // Text.
        case "par", "sect": paragraph()
        case "row", "nestrow":
            cellEnded = false
            paragraph()
        case "line": character(0x2028)
        case "page": character(0x0C)
        case "tab": character(0x09)
        case "cell", "nestcell": cellEnded = group.destination == .text
        case "emdash": character(0x2014)
        case "endash": character(0x2013)
        case "emspace": character(0x2003)
        case "enspace": character(0x2002)
        case "qmspace": character(0x2005)
        case "bullet": character(0x2022)
        case "lquote": character(0x2018)
        case "rquote": character(0x2019)
        case "ldblquote": character(0x201C)
        case "rdblquote": character(0x201D)
        case "zwj": character(0x200D)
        case "zwnj": character(0x200C)
        case "ltrmark": character(0x200E)
        case "rtlmark": character(0x200F)
        case "u":
            guard let parameter else { break }
            flushBytes()
            let unit = UInt16(truncatingIfNeeded: parameter < 0 ? parameter + 65536 : parameter)
            if group.destination == .text || group.destination == .fieldInstruction
                || group.destination == .fontTable || isInformationText {
                pendingUnits.append(unit)
            }
            skipping = group.unicodeSkip
        case "uc": group.unicodeSkip = max(0, parameter ?? 1)
        case "bin":
            // Binary data, as a picture's: its bytes are not RTF.
            index = min(bytes.count, index + max(0, parameter ?? 0))
        // The document.
        case "ansi": codePage = 1252
        case "mac": codePage = 10000
        case "pc": codePage = 437
        case "pca": codePage = 850
        case "ansicpg": if let parameter, parameter > 0 { codePage = parameter }
        case "deff": defaultFont = parameter ?? 0
        case "deftab": if let parameter, parameter > 0 { document[.defaultTabInterval] = NSNumber(value: Double(parameter) / 20) }
        case "paperw", "paperh":
            var size = _NSDocumentAttributes.size(document[.paperSize]) ?? CGSize(width: 612, height: 792)
            if word == "paperw" { size.width = Self.points(parameter) } else { size.height = Self.points(parameter) }
            document[.paperSize] = NSValue(size: size)
        case "margl": document[.leftMargin] = NSNumber(value: Double(Self.points(parameter)))
        case "margr": document[.rightMargin] = NSNumber(value: Double(Self.points(parameter)))
        case "margt": document[.topMargin] = NSNumber(value: Double(Self.points(parameter)))
        case "margb": document[.bottomMargin] = NSNumber(value: Double(Self.points(parameter)))
        case "vieww", "viewh":
            var size = _NSDocumentAttributes.size(document[.viewSize]) ?? .zero
            if word == "vieww" { size.width = Self.points(parameter) } else { size.height = Self.points(parameter) }
            document[.viewSize] = NSValue(size: size)
        case "viewscale": document[.viewZoom] = NSNumber(value: parameter ?? 100)
        case "viewkind": document[.viewMode] = NSNumber(value: parameter ?? 0)
        case "readonlydoc": if on { document[.readOnly] = NSNumber(value: 1) }
        case "hyphauto": if on { document[.hyphenationFactor] = NSNumber(value: 0.9) }
        case "cocoartf": if let parameter { document[.cocoaVersion] = NSNumber(value: parameter) }
        // Fonts and colours, in their tables.
        case "f":
            if group.destination == .fontTable {
                commitFont()
                fontEntry = (parameter ?? 0, _RTFFont())
            } else {
                group.character.font = parameter ?? 0
            }
        case "fnil", "fswiss", "froman", "fmodern", "fscript", "fdecor", "ftech", "fbidi":
            guard group.destination == .fontTable, var entry = fontEntry else { break }
            switch word {
            case "fswiss": entry.font.kind = .sansSerif
            case "froman": entry.font.kind = .serif
            case "fmodern": entry.font.kind = .monospaced
            default: entry.font.kind = .other
            }
            fontEntry = entry
        case "fcharset":
            guard group.destination == .fontTable, var entry = fontEntry, let parameter else { break }
            entry.font.codePage = Self.codePage(ofCharacterSet: parameter)
            entry.font.isSymbol = parameter == 2
            fontEntry = entry
        case "cpg":
            guard group.destination == .fontTable, var entry = fontEntry, let parameter else { break }
            entry.font.codePage = parameter
            fontEntry = entry
        case "red": colorEntry.red = parameter ?? 0; colorEntry.given = true
        case "green": colorEntry.green = parameter ?? 0; colorEntry.given = true
        case "blue": colorEntry.blue = parameter ?? 0; colorEntry.given = true
        // Characters.
        case "plain":
            let link = group.character.link
            group.character = _RTFCharacterFormat()
            group.character.link = link
        case "fs": group.character.halfPoints = (parameter ?? 24) > 0 ? parameter ?? 24 : 24
        case "b": group.character.bold = on
        case "i": group.character.italic = on
        case "ul", "ulw", "uld", "uldash", "uldashd", "uldashdd", "uldb", "ulth", "ulthd", "ulthdash", "ulthdashd",
             "ulthdashdd", "ulwave", "ulhwave", "ululdbwave", "ulldash", "ulthldash":
            group.character.underline = on ? Self.underline(word) : 0
        case "ulnone": group.character.underline = 0
        case "ulc": group.character.underlineColor = parameter ?? 0
        case "strike": group.character.strikethrough = on ? NSUnderlineStyle.single.rawValue : 0
        case "striked": group.character.strikethrough = on ? NSUnderlineStyle.double.rawValue : 0
        case "strikec": group.character.strikethroughColor = parameter ?? 0
        case "cf": group.character.foreground = parameter ?? 0
        case "cb", "chcbpat", "highlight": group.character.background = parameter ?? 0
        case "super": group.character.superscript = 1
        case "sub": group.character.superscript = -1
        case "nosupersub":
            group.character.superscript = 0
        case "up": group.character.offsetHalfPoints = parameter ?? 6
        case "dn": group.character.offsetHalfPoints = -(parameter ?? 6)
        case "expnd": group.character.kernTwips = (parameter ?? 0) * 5
        case "expndtw": group.character.kernTwips = parameter ?? 0
        case "v": group.character.hidden = on
        // Paragraphs.
        case "pard":
            group.paragraph = _RTFParagraphFormat()
        case "ql": group.paragraph.alignment = .left
        case "qc": group.paragraph.alignment = .center
        case "qr": group.paragraph.alignment = .right
        case "qj", "qd": group.paragraph.alignment = .justified
        case "qnatural": group.paragraph.alignment = .natural
        case "li", "lin": group.paragraph.left = parameter ?? 0
        case "ri", "rin": group.paragraph.right = parameter ?? 0
        case "fi": group.paragraph.firstLine = parameter ?? 0
        case "sb": group.paragraph.before = parameter ?? 0
        case "sa": group.paragraph.after = parameter ?? 0
        case "sl": group.paragraph.line = parameter ?? 0
        case "slmult": group.paragraph.lineMultiple = on
        case "slleading": group.paragraph.leading = parameter ?? 0
        case "slmaximum": group.paragraph.maximum = parameter ?? 0
        case "rtlpar": group.paragraph.rightToLeft = true
        case "ltrpar": group.paragraph.rightToLeft = false
        case "tqc": group.paragraph.nextTabAlignment = .center
        case "tqr": group.paragraph.nextTabAlignment = .right
        case "tqdec":
            group.paragraph.nextTabAlignment = .right
            group.paragraph.nextTabIsDecimal = true
        case "tx", "tb":
            group.paragraph.tabs.append(_RTFTab(twips: parameter ?? 0, alignment: group.paragraph.nextTabAlignment,
                                                decimal: group.paragraph.nextTabIsDecimal))
            group.paragraph.nextTabAlignment = .left
            group.paragraph.nextTabIsDecimal = false
        default:
            // A destination this reader does not know: what it holds is not text.
            if optional { begin(.skip) }
        }
    }

    private mutating func information(_ key: NSAttributedString.DocumentAttributeKey) {
        begin(.information(key))
        informationText = ""
    }

    private var isInformationText: Bool {
        if case .information(_?) = group.destination { return true }
        return false
    }

    // MARK: Characters

    /// A character a control word or symbol stands for.
    private mutating func character(_ unit: UInt16) {
        flushBytes()
        pendingUnits.append(unit)
        flushCharacters()
    }

    /// Decodes the bytes read so far in the code page in effect.
    private mutating func flushBytes() {
        guard !pendingBytes.isEmpty else { return }
        let font = group.destination == .text ? fontFor(group.character.font) : nil
        if font?.isSymbol == true {
            // The Symbol font's bullet; its other characters as Windows Latin 1's.
            pendingBytes = pendingBytes.map { $0 == 0xB7 ? 0x95 : $0 }
        }
        let page = font?.codePage ?? codePage
        let encoding = Self.encoding(codePage: page)
        let decoded = String(bytes: pendingBytes, encoding: encoding)
            ?? String(bytes: pendingBytes, encoding: .windowsCP1252)
            ?? String(decoding: pendingBytes, as: UTF8.self)
        pendingBytes.removeAll()
        pendingUnits.append(contentsOf: decoded.utf16)
    }

    /// Sends what was read to the group's destination.
    private mutating func flushCharacters() {
        flushBytes()
        guard !pendingUnits.isEmpty else { return }
        let text = String(decoding: pendingUnits, as: UTF16.self)
        pendingUnits.removeAll()
        switch group.destination {
        case .text:
            guard !group.character.hidden else { return }
            if runFormat != group.character { flushRun() }
            runFormat = group.character
            if cellEnded {
                cellEnded = false
                run += "\t"
            }
            run += text
        case .fontTable:
            guard fontEntry != nil else { return }
            for character in text {
                if character == ";" {
                    commitFont()
                } else {
                    fontEntry?.font.family.append(character)
                }
            }
        case .colorTable:
            for character in text where character == ";" {
                if colorEntry.given {
                    colors.append(NSColor(srgbRed: CGFloat(colorEntry.red) / 255, green: CGFloat(colorEntry.green) / 255,
                                          blue: CGFloat(colorEntry.blue) / 255, alpha: 1))
                } else {
                    colors.append(nil)
                }
                colorEntry = (0, 0, 0, false)
            }
        case .information(_?):
            informationText += text
        case .fieldInstruction:
            fieldInstruction += text
        case .information(nil), .time, .skip:
            break
        }
    }

    private mutating func commitFont() {
        guard let entry = fontEntry else { return }
        var font = entry.font
        font.family = font.family.trimmingCharacters(in: .whitespaces)
        fonts[entry.number] = font
        fontEntry = nil
    }

    private func fontFor(_ number: Int) -> _RTFFont? {
        fonts[number >= 0 ? number : defaultFont]
    }

    // MARK: Runs and paragraphs

    private mutating func paragraph() {
        flushBytes()
        guard group.destination == .text else {
            flushCharacters()
            return
        }
        flushCharacters()
        endParagraph(addingMark: true)
    }

    /// Ends the paragraph: its mark, in the character formatting in effect,
    /// and its style over the whole of it.
    private mutating func endParagraph(addingMark: Bool) {
        if addingMark {
            if runFormat != group.character { flushRun() }
            runFormat = group.character
            run += "\n"
        }
        flushRun()
        let range = NSRange(location: paragraphStart, length: output.length - paragraphStart)
        if range.length > 0 { output.addAttribute(.paragraphStyle, value: paragraphStyle(group.paragraph), range: range) }
        paragraphStart = output.length
    }

    private mutating func flushRun() {
        guard let format = runFormat, !run.isEmpty else {
            run = ""
            return
        }
        output.append(NSAttributedString(string: run, attributes: attributes(format)))
        run = ""
    }

    private mutating func attributes(_ format: _RTFCharacterFormat) -> [NSAttributedString.Key: Any] {
        if let cached = attributeCache[format] { return cached }
        let entry = fontFor(format.font)
        var attributes: [NSAttributedString.Key: Any] = [
            .font: _NSReadFonts.font(family: entry?.family, kind: entry?.kind ?? .other,
                                     size: CGFloat(format.halfPoints) / 2,
                                     weight: format.bold ? .bold : .regular, italic: format.italic),
        ]
        if let color = color(format.foreground) { attributes[.foregroundColor] = color }
        if let color = color(format.background) { attributes[.backgroundColor] = color }
        if format.underline != 0 {
            attributes[.underlineStyle] = NSNumber(value: format.underline)
            if let color = color(format.underlineColor) { attributes[.underlineColor] = color }
        }
        if format.strikethrough != 0 {
            attributes[.strikethroughStyle] = NSNumber(value: format.strikethrough)
            if let color = color(format.strikethroughColor) { attributes[.strikethroughColor] = color }
        }
        if format.superscript != 0 { attributes[.superscript] = NSNumber(value: format.superscript) }
        if format.offsetHalfPoints != 0 { attributes[.baselineOffset] = NSNumber(value: Double(format.offsetHalfPoints) / 2) }
        if format.kernTwips != 0 { attributes[.kern] = NSNumber(value: Double(format.kernTwips) / 20) }
        if let link = format.link { attributes[.link] = URL(string: link).map { $0 as Any } ?? link }
        attributeCache[format] = attributes
        return attributes
    }

    /// A colour of the table; nil for index 0, the default, and an entry
    /// that names none.
    private func color(_ index: Int) -> NSColor? {
        guard index > 0, index < colors.count else { return nil }
        return colors[index]
    }

    private mutating func paragraphStyle(_ format: _RTFParagraphFormat) -> NSParagraphStyle {
        if let style = paragraphStyles[format] { return style }
        let style = NSMutableParagraphStyle()
        style.alignment = format.alignment
        style.headIndent = Self.points(format.left)
        style.firstLineHeadIndent = Self.points(format.left + format.firstLine)
        if format.right > 0 { style.tailIndent = -Self.points(format.right) }
        style.paragraphSpacingBefore = Self.points(format.before)
        style.paragraphSpacing = Self.points(format.after)
        if format.line > 0, format.lineMultiple {
            style.lineHeightMultiple = CGFloat(format.line) / 240
        } else if format.line < 0 {
            style.minimumLineHeight = Self.points(-format.line)
            style.maximumLineHeight = Self.points(-format.line)
        } else if format.line > 0 {
            style.minimumLineHeight = Self.points(format.line)
        }
        if format.maximum > 0 { style.maximumLineHeight = Self.points(format.maximum) }
        if format.leading > 0 { style.lineSpacing = Self.points(format.leading) }
        if !format.tabs.isEmpty {
            style.tabStops = format.tabs.map { tab in
                let options: [NSTextTab.OptionKey: Any] = tab.decimal
                    ? [.columnTerminators: NSTextTab.columnTerminators(for: nil)] : [:]
                return NSTextTab(textAlignment: tab.alignment, location: Self.points(tab.twips), options: options)
            }
        }
        if format.rightToLeft { style.baseWritingDirection = .rightToLeft }
        if let interval = document[.defaultTabInterval] as? NSNumber, interval.doubleValue > 0 {
            style.defaultTabInterval = CGFloat(interval.doubleValue)
        }
        paragraphStyles[format] = style
        return style
    }

    // MARK: Values

    private static func isLetter(_ byte: UInt8) -> Bool {
        (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x41 && byte <= 0x5A)
    }

    private static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }

    private static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }

    /// Twips in points.
    private static func points(_ twips: Int?) -> CGFloat { CGFloat(twips ?? 0) / 20 }

    /// The `NSUnderlineStyle` raw value of an underline control word.
    private static func underline(_ word: String) -> Int {
        let single = NSUnderlineStyle.single.rawValue
        let thick = NSUnderlineStyle.thick.rawValue
        switch word {
        case "uldb", "ululdbwave": return NSUnderlineStyle.double.rawValue
        case "ulw": return single | NSUnderlineStyle.byWord.rawValue
        case "uld": return single | NSUnderlineStyle.patternDot.rawValue
        case "uldash", "ulldash": return single | NSUnderlineStyle.patternDash.rawValue
        case "uldashd": return single | NSUnderlineStyle.patternDashDot.rawValue
        case "uldashdd": return single | NSUnderlineStyle.patternDashDotDot.rawValue
        case "ulth", "ulhwave": return thick
        case "ulthd": return thick | NSUnderlineStyle.patternDot.rawValue
        case "ulthdash", "ulthldash": return thick | NSUnderlineStyle.patternDash.rawValue
        case "ulthdashd": return thick | NSUnderlineStyle.patternDashDot.rawValue
        case "ulthdashdd": return thick | NSUnderlineStyle.patternDashDotDot.rawValue
        default: return single
        }
    }

    /// The link a HYPERLINK field's instruction names: its argument, or its
    /// bookmark (`\l`) as a fragment.
    static func hyperlink(_ instruction: String) -> String? {
        var rest = Substring(instruction.trimmingCharacters(in: .whitespacesAndNewlines))
        guard rest.uppercased().hasPrefix("HYPERLINK") else { return nil }
        rest = rest.dropFirst("HYPERLINK".count)
        var target: String?
        var fragment: String?
        var nextIsFragment = false
        while true {
            rest = rest.drop { $0 == " " || $0 == "\t" }
            guard let first = rest.first else { break }
            var token: String
            if first == "\"" {
                rest = rest.dropFirst()
                token = String(rest.prefix { $0 != "\"" })
                rest = rest.dropFirst(token.count + 1)
            } else {
                token = String(rest.prefix { $0 != " " && $0 != "\t" })
                rest = rest.dropFirst(token.count)
                if token.hasPrefix("\\") {
                    nextIsFragment = token == "\\l"
                    continue
                }
            }
            token = token.replacingOccurrences(of: "\\\\", with: "\\")
            if nextIsFragment {
                fragment = token
                nextIsFragment = false
            } else if target == nil {
                target = token
            }
        }
        switch (target, fragment) {
        case let (target?, fragment?): return target + "#" + fragment
        case let (target?, nil): return target
        case let (nil, fragment?): return "#" + fragment
        default: return nil
        }
    }

    /// The code page of an RTF font character set; nil for the document's.
    private static func codePage(ofCharacterSet set: Int) -> Int? {
        switch set {
        case 77: return 10000
        case 128: return 932
        case 129: return 949
        case 130: return 1361
        case 134: return 936
        case 136: return 950
        case 161: return 1253
        case 162: return 1254
        case 163: return 1258
        case 177: return 1255
        case 178: return 1256
        case 186: return 1257
        case 204: return 1251
        case 222: return 874
        case 238: return 1250
        case 254: return 437
        case 255: return 850
        default: return nil
        }
    }

    /// The encoding of a Windows code page. Those Foundation does not name
    /// are Core Foundation's encodings, in the form Foundation takes them.
    static func encoding(codePage: Int) -> String.Encoding {
        func coreFoundation(_ value: UInt) -> String.Encoding { String.Encoding(rawValue: 0x8000_0000 | value) }
        switch codePage {
        case 1250: return .windowsCP1250
        case 1251: return .windowsCP1251
        case 1252: return .windowsCP1252
        case 1253: return .windowsCP1253
        case 1254: return .windowsCP1254
        case 932: return .shiftJIS
        case 10000: return .macOSRoman
        case 65001: return .utf8
        case 437: return coreFoundation(0x0400)
        case 850: return coreFoundation(0x0410)
        case 866: return coreFoundation(0x0413)
        case 874: return coreFoundation(0x041D)
        case 936: return coreFoundation(0x0421)
        case 949: return coreFoundation(0x0422)
        case 950: return coreFoundation(0x0423)
        case 1255: return coreFoundation(0x0505)
        case 1256: return coreFoundation(0x0506)
        case 1257: return coreFoundation(0x0507)
        case 1258: return coreFoundation(0x0508)
        case 1361: return coreFoundation(0x0510)
        default: return .windowsCP1252
        }
    }
}

// MARK: Fonts

/// The fonts that documents read name.
enum _NSReadFonts {
    /// The font of a family at a size, weight and slant. The families the
    /// writers give the system faces, and the Mac's names for them, are the
    /// system fonts; a generic kind with no family is the system's face of
    /// that kind.
    static func font(family: String?, kind: _NSDocumentText.Font.Kind, size: CGFloat, weight: NSFont.Weight,
                     italic: Bool) -> NSFont {
        let size = size > 0 ? size : 12
        let face: NSFont._Face
        switch family?.lowercased() {
        case nil, ""?:
            face = kind == .monospaced ? .systemMonospaced : kind == .serif ? .named("Cambria") : .system
        case "segoe ui"?, ".applesystemuifont"?, "system-ui"?, "-apple-system"?:
            face = .system
        case "cascadia mono"?, ".applesystemuifontmonospaced"?, "ui-monospace"?:
            face = .systemMonospaced
        default:
            face = .named(family ?? "")
        }
        return NSFont(face: face, size: size, weight: weight, italic: italic)
    }
}
