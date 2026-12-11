/// Reads HTML as AppKit's HTML import does, for the documents and fragments
/// that the HTML writer, browsers and word processors write: the text as a
/// browser lays it out in paragraphs, each run with its font, size, weight,
/// slant, colours, decorations, baseline and spacing, and links; each
/// paragraph with its alignment, indents, spacing and line height; and the
/// document's title, information fields and background.
///
/// Styles come from the elements' defaults, their presentational
/// attributes, the document's style sheets and their `style` attributes,
/// in that order. A style sheet's rules are those whose selectors are an
/// element name, classes and an identifier; the others are left out.
/// One CSS pixel is one point, as the HTML writer has it. A block ends its
/// paragraph with a line feed; `br` is a line separator; whitespace
/// collapses outside pre-formatted text. A list item starts with its bullet
/// or number and a tab; a table's cells are separated by tabs and its rows
/// are paragraphs. Images, scripts and forms are left out.
struct _NSHTMLReader {
    let text: NSAttributedString
    let documentAttributes: [NSAttributedString.DocumentAttributeKey: Any]

    /// Reads `data`, or returns nil when it cannot be decoded.
    init?(_ data: Data, options: [NSAttributedString.DocumentReadingOptionKey: Any]) {
        guard let (source, encoding) = Self.decode(data, options: options) else { return nil }
        var builder = _NSHTMLBuilder(baseURL: Self.baseURL(options[.baseURL]),
                                     sizeMultiplier: CGFloat(_NSDocumentAttributes.number(options[.textSizeMultiplier]) ?? 1))
        builder.read(Array(source.unicodeScalars))
        text = builder.finish()
        var attributes = builder.document
        attributes[.documentType] = NSAttributedString.DocumentType.html
        attributes[.characterEncoding] = NSNumber(value: encoding.rawValue)
        documentAttributes = attributes
    }

    private static func baseURL(_ value: Any?) -> URL? {
        switch value {
        case let url as URL: return url
        case let url as NSURL: return url as URL
        case let string as String: return URL(string: string)
        default: return nil
        }
    }

    /// The text: in the encoding the options name, or the one its byte order
    /// mark or its own character set declaration shows, or UTF-8, or Windows
    /// Latin 1 when it is not UTF-8.
    static func decode(_ data: Data, options: [NSAttributedString.DocumentReadingOptionKey: Any])
        -> (String, String.Encoding)? {
        let named = (options[.textEncodingName] as? String).flatMap(_NSDocumentAttributes.encoding(ianaName:))
        if let encoding = _NSDocumentAttributes.encoding(options[.characterEncoding]) ?? named {
            return String(data: data, encoding: encoding).map { ($0, encoding) }
        }
        let bytes = [UInt8](data.prefix(4))
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) || bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            return _NSDocumentAttributes.decode(data, as: nil)
        }
        let head = String(decoding: data.prefix(4096).map { $0 < 0x80 ? $0 : 0x20 }, as: UTF8.self).lowercased()
        if let range = head.range(of: "charset=") {
            let name = head[range.upperBound...].drop { $0 == "\"" || $0 == "'" || $0 == " " }
                .prefix { !"\"'; >/".contains($0) }
            if let encoding = _NSDocumentAttributes.encoding(ianaName: String(name)),
               let string = String(data: data, encoding: encoding) {
                return (string, encoding)
            }
        }
        return _NSDocumentAttributes.decode(data, as: nil)
    }
}

// MARK: Styles

/// What an element's text looks like: CSS's computed values, as far as an
/// attributed string can say them.
private struct _HTMLStyle: Hashable {
    var family: String? = "Times New Roman"
    var kind = _NSDocumentText.Font.Kind.serif
    var size: CGFloat = 12
    var weight = 400
    var italic = false
    var color: _HTMLColor?
    var background: _HTMLColor?
    var underline = false
    var strikethrough = false
    /// An `NSUnderlineStyle` raw value for the decoration's lines.
    var decorationStyle = NSUnderlineStyle.single.rawValue
    var decorationColor: _HTMLColor?
    var superscript = 0
    var baselineOffset: CGFloat = 0
    var kern: CGFloat = 0
    var link: String?
    var whitespace = _HTMLWhitespace.normal
    var hidden = false
    // Inherited by the paragraphs of the blocks inside.
    var alignment = NSTextAlignment.natural
    var rightToLeft = false
    /// A multiple of the line height when positive; an exact height when negative.
    var lineHeight: CGFloat = 0
}

private enum _HTMLWhitespace: Hashable { case normal, preformatted, preLine }

/// A colour as 8-bit sRGB components and an opacity.
private struct _HTMLColor: Hashable {
    var red: Int
    var green: Int
    var blue: Int
    var alpha: Double

    var color: NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: CGFloat(alpha))
    }
}

/// The box of a block element, in points.
private struct _HTMLBox {
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    var marginLeft: CGFloat = 0
    var marginRight: CGFloat = 0
    var paddingLeft: CGFloat = 0
    var paddingRight: CGFloat = 0
    var textIndent: CGFloat = 0

    var left: CGFloat { marginLeft + paddingLeft }
    var right: CGFloat { marginRight + paddingRight }
}

/// A paragraph's style, before it is an `NSParagraphStyle`.
private struct _HTMLParagraph: Hashable {
    var alignment = NSTextAlignment.natural
    var head: CGFloat = 0
    var firstLine: CGFloat = 0
    var tail: CGFloat = 0
    var before: CGFloat = 0
    var after: CGFloat = 0
    var lineHeight: CGFloat = 0
    var rightToLeft = false
    var tabStop: CGFloat?
}

/// A rule of a style sheet with a simple selector.
private struct _CSSRule {
    var element: String?
    var classes: [String]
    var identifier: String?
    var declarations: [(String, String)]
    var specificity: Int
    var order: Int

    func matches(_ name: String, classes elementClasses: Set<String>, identifier elementIdentifier: String?) -> Bool {
        if let element, element != name { return false }
        if let identifier, identifier != elementIdentifier { return false }
        return classes.allSatisfy { elementClasses.contains($0) }
    }
}

// MARK: The builder

private struct _HTMLElement {
    var name: String
    var style: _HTMLStyle
    var isBlock: Bool
    var box = _HTMLBox()
    /// The indents of the blocks it is in and its own.
    var left: CGFloat = 0
    var right: CGFloat = 0
    /// A list's kind and the number of its next item.
    var orderedList = false
    var listNumber = 1
    var listMarker = "disc"
    var cellsInRow = 0
}

private struct _NSHTMLBuilder {
    let baseURL: URL?
    let sizeMultiplier: CGFloat
    var document: [NSAttributedString.DocumentAttributeKey: Any] = [:]

    private var elements: [_HTMLElement]
    private var rules: [_CSSRule] = []
    private let output = NSMutableAttributedString(string: "")
    private var run = ""
    private var runStyle: _HTMLStyle?
    private var attributeCache: [_HTMLStyle: [NSAttributedString.Key: Any]] = [:]

    // The paragraph being written.
    private var paragraphStart = 0
    private var paragraphHasContent = false
    private var paragraphSpec: _HTMLParagraph?
    private var spacingBefore: CGFloat = 0
    private var pendingSpace = false
    private var pendingLineBreaks = 0
    /// Whether the line has text, after which whitespace is a space.
    private var lineHasText = false
    /// Pre-formatted text began: a line feed first in it is not shown.
    private var skipsLineFeed = false
    private var paragraphs: [(range: NSRange, spec: _HTMLParagraph)] = []
    private var tabStops: [CGFloat: NSTextTab] = [:]

    init(baseURL: URL?, sizeMultiplier: CGFloat) {
        self.baseURL = baseURL
        self.sizeMultiplier = sizeMultiplier > 0 ? sizeMultiplier : 1
        var root = _HTMLStyle()
        root.size *= self.sizeMultiplier
        elements = [_HTMLElement(name: "#root", style: root, isBlock: true)]
    }

    // MARK: Reading

    mutating func read(_ source: [Unicode.Scalar]) {
        var index = 0
        var text: [Unicode.Scalar] = []
        func flush(_ builder: inout _NSHTMLBuilder) {
            guard !text.isEmpty else { return }
            builder.characters(_HTMLEntities.decode(text))
            text.removeAll()
        }
        while index < source.count {
            let scalar = source[index]
            guard scalar == "<", index + 1 < source.count else {
                text.append(scalar)
                index += 1
                continue
            }
            let next = source[index + 1]
            if next == "!" {
                flush(&self)
                if source[index...].starts(with: Array("<!--".unicodeScalars)) {
                    index = Self.find(Array("-->".unicodeScalars), in: source, from: index + 4).map { $0 + 3 } ?? source.count
                } else {
                    index = (source[index...].firstIndex(of: ">") ?? source.count - 1) + 1
                }
                continue
            }
            if next == "?" {
                flush(&self)
                index = (source[index...].firstIndex(of: ">") ?? source.count - 1) + 1
                continue
            }
            let closing = next == "/"
            let nameStart = closing ? index + 2 : index + 1
            guard nameStart < source.count, source[nameStart].properties.isAlphabetic else {
                text.append(scalar)
                index += 1
                continue
            }
            flush(&self)
            var cursor = nameStart
            while cursor < source.count, source[cursor].properties.isAlphabetic || ("0"..."9").contains(source[cursor])
                    || source[cursor] == "-" || source[cursor] == ":" {
                cursor += 1
            }
            let name = String(String.UnicodeScalarView(source[nameStart..<cursor])).lowercased()
            var attributes: [String: String] = [:]
            var selfClosing = false
            while cursor < source.count, source[cursor] != ">" {
                let character = source[cursor]
                if character == "/" {
                    selfClosing = true
                    cursor += 1
                    continue
                }
                if character.properties.isWhitespace {
                    cursor += 1
                    continue
                }
                let attributeStart = cursor
                while cursor < source.count, !source[cursor].properties.isWhitespace, source[cursor] != "=",
                      source[cursor] != ">", source[cursor] != "/" || cursor == attributeStart {
                    cursor += 1
                }
                let attribute = String(String.UnicodeScalarView(source[attributeStart..<cursor])).lowercased()
                while cursor < source.count, source[cursor].properties.isWhitespace { cursor += 1 }
                var value = ""
                if cursor < source.count, source[cursor] == "=" {
                    cursor += 1
                    while cursor < source.count, source[cursor].properties.isWhitespace { cursor += 1 }
                    if cursor < source.count, source[cursor] == "\"" || source[cursor] == "'" {
                        let quote = source[cursor]
                        let valueStart = cursor + 1
                        cursor = source[valueStart...].firstIndex(of: quote) ?? source.count
                        value = _HTMLEntities.decode(Array(source[valueStart..<cursor]))
                        cursor = min(source.count, cursor + 1)
                    } else {
                        let valueStart = cursor
                        while cursor < source.count, !source[cursor].properties.isWhitespace, source[cursor] != ">" { cursor += 1 }
                        value = _HTMLEntities.decode(Array(source[valueStart..<cursor]))
                    }
                }
                selfClosing = false
                if !attribute.isEmpty, attributes[attribute] == nil { attributes[attribute] = value }
            }
            index = min(source.count, cursor + 1)
            if closing {
                endElement(name)
                continue
            }
            if ["script", "style", "title", "textarea", "xmp", "noscript", "template"].contains(name) {
                // Raw text, to the element's end tag.
                let end = Self.find(Array("</\(name)".unicodeScalars), in: source, from: index, caseInsensitive: true) ?? source.count
                let raw = Array(source[index..<end])
                index = min(source.count, (source[end...].firstIndex(of: ">") ?? source.count - 1) + 1)
                rawElement(name, raw)
                continue
            }
            startElement(name, attributes)
            if selfClosing || Self.voidElements.contains(name), elements.last?.name == name { endElement(name) }
        }
        flush(&self)
    }

    private static let voidElements: Set<String> = [
        "br", "img", "hr", "meta", "link", "input", "base", "col", "area", "wbr", "embed", "source", "param", "track",
    ]

    private static func find(_ needle: [Unicode.Scalar], in source: [Unicode.Scalar], from start: Int,
                             caseInsensitive: Bool = false) -> Int? {
        guard needle.count > 0, start <= source.count - needle.count else { return nil }
        // Tag names are ASCII: their letters match in either case.
        func folded(_ scalar: Unicode.Scalar) -> UInt32 {
            ("A"..."Z").contains(scalar) ? scalar.value | 0x20 : scalar.value
        }
        func same(_ a: Unicode.Scalar, _ b: Unicode.Scalar) -> Bool {
            caseInsensitive ? folded(a) == folded(b) : a == b
        }
        for position in start...(source.count - needle.count) where same(source[position], needle[0]) {
            if (1..<needle.count).allSatisfy({ same(source[position + $0], needle[$0]) }) { return position }
        }
        return nil
    }

    private mutating func rawElement(_ name: String, _ raw: [Unicode.Scalar]) {
        let text = String(String.UnicodeScalarView(raw))
        switch name {
        case "style": rules += _CSS.rules(text, startingAt: rules.count)
        case "title":
            let title = _HTMLEntities.decode(raw).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if !title.isEmpty { document[.title] = title }
        case "textarea", "xmp":
            startElement("pre", [:])
            characters(name == "xmp" ? text : _HTMLEntities.decode(raw))
            endElement("pre")
        default:
            break
        }
    }

    // MARK: Elements

    private static let blockElements: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li", "dl", "dt", "dd", "blockquote", "pre", "table",
        "tr", "address", "center", "section", "article", "header", "footer", "nav", "aside", "main", "figure",
        "figcaption", "form", "fieldset", "hr", "body", "html", "caption", "details", "summary", "dir", "menu", "listing",
        "plaintext", "tbody", "thead", "tfoot",
    ]

    private static let hiddenElements: Set<String> = [
        "head", "script", "style", "noscript", "template", "iframe", "object", "svg", "math", "select", "option",
        "button", "input", "canvas", "audio", "video", "map", "datalist", "frameset", "frame", "noframes",
    ]

    private mutating func startElement(_ name: String, _ attributes: [String: String]) {
        let parent = elements.last!
        switch name {
        case "meta":
            meta(attributes)
            return
        case "base":
            return
        case "br":
            if !parent.style.hidden { pendingLineBreaks += 1 }
            return
        case "img", "wbr", "link", "input", "col", "area", "embed", "source", "param", "track":
            return
        default:
            break
        }
        var element = _HTMLElement(name: name, style: parent.style, isBlock: Self.blockElements.contains(name))
        element.style.link = parent.style.link
        // Not inherited: a block's own box and display.
        element.left = parent.left
        element.right = parent.right
        if Self.hiddenElements.contains(name) { element.style.hidden = true }
        var declarations = Self.defaults(name, attributes, style: element.style)
        declarations += Self.presentational(name, attributes)
        let classes = Set((attributes["class"] ?? "").split(whereSeparator: { $0.isWhitespace }).map(String.init))
        let identifier = attributes["id"]
        let matching = rules.filter { $0.matches(name, classes: classes, identifier: identifier) }
            .sorted { ($0.specificity, $0.order) < ($1.specificity, $1.order) }
        for rule in matching { declarations += rule.declarations }
        if let inline = attributes["style"] { declarations += _CSS.declarations(inline) }
        apply(declarations, to: &element, parent: parent)
        if name == "a", let href = attributes["href"], !href.isEmpty {
            element.style.link = URL(string: href, relativeTo: baseURL).map { $0.absoluteString } ?? href
        }
        if name == "body", let background = element.style.background {
            document[.backgroundColor] = background.color
            element.style.background = nil
        }
        if name == "ol" {
            element.orderedList = true
            element.listNumber = Int(attributes["start"] ?? "") ?? 1
            element.listMarker = attributes["type"] ?? "1"
        } else if name == "ul" {
            let depth = elements.filter { $0.name == "ul" || $0.name == "ol" }.count
            element.listMarker = attributes["type"]?.lowercased() ?? ["disc", "circle", "square"][min(depth, 2)]
        }
        if element.isBlock {
            element.left += element.box.left
            element.right += element.box.right
            breakParagraph()
            spacingBefore = max(spacingBefore, element.box.top)
        }
        elements.append(element)
        if element.style.whitespace == .preformatted, parent.style.whitespace != .preformatted { skipsLineFeed = true }
        switch name {
        case "li":
            listItem()
        case "td", "th":
            if let rowIndex = elements.lastIndex(where: { $0.name == "tr" }) {
                if elements[rowIndex].cellsInRow > 0 { inline("\t") }
                elements[rowIndex].cellsInRow += 1
            }
        case "hr":
            breakParagraph()
        default:
            break
        }
    }

    private mutating func endElement(_ name: String) {
        guard let index = elements.lastIndex(where: { $0.name == name }), index > 0 else { return }
        // Elements left open inside it end with it.
        while elements.count > index {
            let element = elements.removeLast()
            if element.isBlock {
                breakParagraph(closing: element)
            }
        }
    }

    private mutating func meta(_ attributes: [String: String]) {
        guard let name = attributes["name"]?.lowercased(), let content = attributes["content"] else { return }
        switch name {
        case "author": document[.author] = content
        case "keywords":
            document[.keywords] = content.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        case "description": document[.comment] = content
        case "copyright": document[.copyright] = content
        case "subject": document[.subject] = content
        default: break
        }
    }

    /// The declarations an element has of its own, as a browser's style sheet gives them.
    private static func defaults(_ name: String, _ attributes: [String: String], style: _HTMLStyle) -> [(String, String)] {
        switch name {
        case "b", "strong", "th": return [("font-weight", "bold")]
        case "i", "em", "cite", "var", "dfn", "address": return [("font-style", "italic")]
        case "u", "ins": return [("text-decoration", "underline")]
        case "s", "strike", "del": return [("text-decoration", "line-through")]
        case "code", "kbd", "samp", "tt": return [("font-family", "monospace")]
        case "pre", "listing", "plaintext":
            return [("font-family", "monospace"), ("white-space", "pre"), ("margin-top", "1em"), ("margin-bottom", "1em")]
        case "sup": return [("vertical-align", "super")]
        case "sub": return [("vertical-align", "sub")]
        case "small": return [("font-size", "smaller")]
        case "big": return [("font-size", "larger")]
        case "mark": return [("background-color", "yellow")]
        case "center": return [("text-align", "center")]
        case "p", "dl": return [("margin-top", "1em"), ("margin-bottom", "1em")]
        case "blockquote", "figure":
            return [("margin-top", "1em"), ("margin-bottom", "1em"), ("margin-left", "40px"), ("margin-right", "40px")]
        case "ul", "ol", "dir", "menu": return [("padding-left", "40px")]
        case "dd": return [("margin-left", "40px")]
        case "h1": return [("font-size", "2em"), ("font-weight", "bold"), ("margin-top", "0.67em"), ("margin-bottom", "0.67em")]
        case "h2": return [("font-size", "1.5em"), ("font-weight", "bold"), ("margin-top", "0.83em"), ("margin-bottom", "0.83em")]
        case "h3": return [("font-size", "1.17em"), ("font-weight", "bold"), ("margin-top", "1em"), ("margin-bottom", "1em")]
        case "h4": return [("font-weight", "bold"), ("margin-top", "1.33em"), ("margin-bottom", "1.33em")]
        case "h5": return [("font-size", "0.83em"), ("font-weight", "bold"), ("margin-top", "1.67em"), ("margin-bottom", "1.67em")]
        case "h6": return [("font-size", "0.67em"), ("font-weight", "bold"), ("margin-top", "2.33em"), ("margin-bottom", "2.33em")]
        default: return []
        }
    }

    /// The declarations an element's presentational attributes stand for.
    private static func presentational(_ name: String, _ attributes: [String: String]) -> [(String, String)] {
        var declarations: [(String, String)] = []
        if let align = attributes["align"], name != "img", name != "table" { declarations.append(("text-align", align)) }
        if let color = attributes["color"], name == "font" { declarations.append(("color", color)) }
        if let face = attributes["face"], name == "font" { declarations.append(("font-family", face)) }
        if let size = attributes["size"], name == "font" {
            let sizes: [CGFloat] = [7.5, 9.75, 12, 13.5, 18, 24, 36]
            let trimmed = size.trimmingCharacters(in: .whitespaces)
            var level = Int(trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "+-"))) ?? 3
            if trimmed.hasPrefix("+") { level = 3 + level } else if trimmed.hasPrefix("-") { level = 3 - level }
            declarations.append(("font-size", "\(sizes[min(max(level, 1), 7) - 1])pt"))
        }
        if let background = attributes["bgcolor"] { declarations.append(("background-color", background)) }
        if let direction = attributes["dir"] { declarations.append(("direction", direction)) }
        return declarations
    }

    /// Applies declarations, in order, to an element's style and box.
    private func apply(_ declarations: [(String, String)], to element: inout _HTMLElement, parent: _HTMLElement) {
        let parentSize = parent.style.size
        func length(_ value: String, relativeTo base: CGFloat) -> CGFloat? {
            _CSS.length(value, fontSize: element.style.size, percentOf: base)
        }
        for (property, rawValue) in declarations {
            let value = rawValue.trimmingCharacters(in: .whitespaces).lowercased()
            switch property {
            case "color":
                if let color = _CSS.color(value) { element.style.color = color }
            case "background-color", "background":
                if value == "transparent" || value == "none" {
                    element.style.background = nil
                } else if let color = value.split(separator: " ").lazy.compactMap({ _CSS.color(String($0)) }).first
                            ?? _CSS.color(value) {
                    element.style.background = color
                }
            case "font-family":
                (element.style.family, element.style.kind) = _CSS.family(rawValue)
            case "font-size":
                if let size = _CSS.fontSize(value, parent: parentSize, multiplier: sizeMultiplier) { element.style.size = size }
            case "font-weight":
                element.style.weight = _CSS.weight(value, parent: parent.style.weight) ?? element.style.weight
            case "font-style":
                element.style.italic = value == "italic" || value.hasPrefix("oblique")
            case "font":
                _CSS.font(rawValue, into: &element.style, parentSize: parentSize, parentWeight: parent.style.weight,
                          multiplier: sizeMultiplier)
            case "text-decoration", "text-decoration-line":
                if value.contains("none") {
                    element.style.underline = false
                    element.style.strikethrough = false
                }
                if value.contains("underline") { element.style.underline = true }
                if value.contains("line-through") { element.style.strikethrough = true }
                if property == "text-decoration" {
                    for word in value.split(separator: " ") {
                        if let style = _CSS.decorationStyle(String(word)) { element.style.decorationStyle = style }
                        if let color = _CSS.color(String(word)) { element.style.decorationColor = color }
                    }
                }
            case "text-decoration-style":
                if let style = _CSS.decorationStyle(value) { element.style.decorationStyle = style }
            case "text-decoration-thickness":
                if let thickness = _CSS.length(value, fontSize: element.style.size, percentOf: 0), thickness >= 2 {
                    element.style.decorationStyle |= NSUnderlineStyle.thick.rawValue
                    element.style.decorationStyle &= ~NSUnderlineStyle.single.rawValue
                }
            case "text-decoration-color":
                element.style.decorationColor = _CSS.color(value)
            case "vertical-align":
                switch value {
                case "super": element.style.superscript = 1
                case "sub": element.style.superscript = -1
                case "baseline":
                    element.style.superscript = 0
                    element.style.baselineOffset = 0
                default:
                    if let offset = length(value, relativeTo: element.style.size) {
                        element.style.superscript = 0
                        element.style.baselineOffset = offset
                    }
                }
            case "letter-spacing":
                element.style.kern = value == "normal" ? 0 : length(value, relativeTo: 0) ?? element.style.kern
            case "text-align":
                switch value {
                case "left", "-webkit-left": element.style.alignment = .left
                case "right", "end", "-webkit-right": element.style.alignment = .right
                case "center", "middle", "-webkit-center": element.style.alignment = .center
                case "justify": element.style.alignment = .justified
                case "start": element.style.alignment = .natural
                default: break
                }
            case "direction":
                element.style.rightToLeft = value == "rtl"
            case "line-height":
                if value == "normal" {
                    element.style.lineHeight = 0
                } else if let multiple = Double(value) {
                    element.style.lineHeight = CGFloat(multiple)
                } else if value.hasSuffix("%"), let percent = Double(value.dropLast()) {
                    element.style.lineHeight = CGFloat(percent / 100)
                } else if let height = length(value, relativeTo: element.style.size) {
                    element.style.lineHeight = -height
                }
            case "white-space":
                switch value {
                case "pre", "pre-wrap", "break-spaces": element.style.whitespace = .preformatted
                case "pre-line": element.style.whitespace = .preLine
                default: element.style.whitespace = .normal
                }
            case "display":
                if value == "none" {
                    element.style.hidden = true
                } else if value == "block" || value == "list-item" || value == "table" || value == "table-row" {
                    element.isBlock = true
                } else if value.hasPrefix("inline") || value == "table-cell" {
                    element.isBlock = false
                }
            case "visibility":
                if value == "hidden" || value == "collapse" { element.style.hidden = true }
            case "margin", "padding":
                let sides = value.split(separator: " ").map { length(String($0), relativeTo: 0) ?? 0 }
                guard !sides.isEmpty else { break }
                let top = sides[0]
                let right = sides.count > 1 ? sides[1] : top
                let bottom = sides.count > 2 ? sides[2] : top
                let left = sides.count > 3 ? sides[3] : right
                if property == "margin" {
                    element.box.top = top
                    element.box.bottom = bottom
                    element.box.marginLeft = left
                    element.box.marginRight = right
                } else {
                    element.box.paddingLeft = left
                    element.box.paddingRight = right
                }
            case "margin-top":
                element.box.top = length(value, relativeTo: 0) ?? element.box.top
            case "margin-bottom":
                element.box.bottom = length(value, relativeTo: 0) ?? element.box.bottom
            case "margin-left", "margin-inline-start":
                element.box.marginLeft = length(value, relativeTo: 0) ?? element.box.marginLeft
            case "margin-right", "margin-inline-end":
                element.box.marginRight = length(value, relativeTo: 0) ?? element.box.marginRight
            case "padding-left", "padding-inline-start":
                element.box.paddingLeft = length(value, relativeTo: 0) ?? element.box.paddingLeft
            case "padding-right", "padding-inline-end":
                element.box.paddingRight = length(value, relativeTo: 0) ?? element.box.paddingRight
            case "text-indent":
                element.box.textIndent = length(value, relativeTo: 0) ?? element.box.textIndent
            default:
                break
            }
        }
    }

    // MARK: Text

    /// Text of the element that is open, as the element's white-space
    /// rule lays it out.
    private mutating func characters(_ text: String) {
        guard let element = elements.last, !element.style.hidden else { return }
        switch element.style.whitespace {
        case .preformatted:
            var text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            if skipsLineFeed, text.hasPrefix("\n") { text.removeFirst() }
            skipsLineFeed = false
            var first = true
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                if !first { lineEnd(inPre: true) }
                first = false
                let content = line.hasSuffix("\r") ? line.dropLast() : line
                if !content.isEmpty { inline(String(content)) }
            }
        case .normal, .preLine:
            var word = ""
            for character in text {
                if character == "\n" || character == "\r\n", element.style.whitespace == .preLine {
                    if !word.isEmpty { inline(word); word = "" }
                    pendingSpace = false
                    pendingLineBreaks += 1
                } else if character.isWhitespace, character != "\u{A0}" {
                    if !word.isEmpty { inline(word); word = "" }
                    if lineHasText { pendingSpace = true }
                } else {
                    word.append(character)
                }
            }
            if !word.isEmpty { inline(word) }
        }
    }

    /// A line feed in pre-formatted text: a paragraph of its own ends.
    private mutating func lineEnd(inPre: Bool) {
        if !paragraphHasContent { beginParagraph() }
        append("\n")
        endParagraph()
    }

    /// Text that is shown: what is pending before it, then the text.
    private mutating func inline(_ text: String) {
        if !paragraphHasContent { beginParagraph() }
        if pendingLineBreaks > 0 {
            append(String(repeating: "\u{2028}", count: pendingLineBreaks))
            pendingLineBreaks = 0
            pendingSpace = false
        }
        if pendingSpace {
            append(" ")
            pendingSpace = false
        }
        append(text)
        lineHasText = true
    }

    private mutating func append(_ text: String) {
        let style = elements.last!.style
        if runStyle != style { flushRun() }
        runStyle = style
        run += text
    }

    private mutating func flushRun() {
        guard let style = runStyle, !run.isEmpty else {
            run = ""
            return
        }
        output.append(NSAttributedString(string: run, attributes: attributes(style)))
        run = ""
    }

    // MARK: Paragraphs

    private mutating func beginParagraph() {
        paragraphHasContent = true
        lineHasText = false
        let block = elements.last { $0.isBlock } ?? elements[0]
        let style = elements.last!.style
        var spec = _HTMLParagraph()
        spec.alignment = style.alignment
        spec.rightToLeft = style.rightToLeft
        spec.lineHeight = style.lineHeight
        spec.head = block.left
        spec.firstLine = block.left + block.box.textIndent
        spec.tail = block.right > 0 ? -block.right : 0
        spec.before = spacingBefore
        spacingBefore = 0
        paragraphSpec = spec
    }

    /// Ends the paragraph being written with a line feed, when it has
    /// anything, or when line breaks are all it has.
    private mutating func breakParagraph(closing block: _HTMLElement? = nil) {
        pendingSpace = false
        if !paragraphHasContent, pendingLineBreaks > 0 {
            beginParagraph()
        }
        pendingLineBreaks = 0
        if let block, block.box.bottom > 0 {
            if paragraphHasContent, let after = paragraphSpec?.after {
                paragraphSpec?.after = max(after, block.box.bottom)
            } else if let last = paragraphs.indices.last, NSMaxRange(paragraphs[last].range) == output.length {
                // The block's last paragraph has ended already.
                let after = paragraphs[last].spec.after
                paragraphs[last].spec.after = max(after, block.box.bottom)
            }
        }
        guard paragraphHasContent else { return }
        append("\n")
        endParagraph()
    }

    private mutating func endParagraph() {
        flushRun()
        if let spec = paragraphSpec {
            paragraphs.append((NSRange(location: paragraphStart, length: output.length - paragraphStart), spec))
        }
        paragraphStart = output.length
        paragraphHasContent = false
        lineHasText = false
        paragraphSpec = nil
    }

    /// A list item's bullet or number, and the tab after it.
    private mutating func listItem() {
        guard let listIndex = elements.lastIndex(where: { $0.name == "ul" || $0.name == "ol" }) else { return }
        let list = elements[listIndex]
        let marker: String
        if list.orderedList {
            marker = Self.number(list.listNumber, style: list.listMarker) + "."
            elements[listIndex].listNumber += 1
        } else {
            switch list.listMarker {
            case "circle": marker = "\u{25E6}"
            case "square": marker = "\u{25AA}"
            case "none": marker = ""
            default: marker = "\u{2022}"
            }
        }
        beginParagraph()
        // The marker hangs in the indent; the text starts at a tab stop.
        let indent = paragraphSpec?.head ?? 0
        paragraphSpec?.firstLine = max(0, indent - 20)
        paragraphSpec?.tabStop = indent
        if !marker.isEmpty { append(marker + "\t") }
    }

    private static func number(_ value: Int, style: String) -> String {
        switch style {
        case "a", "A":
            var letters = ""
            var remaining = max(1, value)
            while remaining > 0 {
                remaining -= 1
                letters = String(UnicodeScalar(UInt8(97 + remaining % 26))) + letters
                remaining /= 26
            }
            return style == "A" ? letters.uppercased() : letters
        case "i", "I":
            let numerals: [(Int, String)] = [(1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"),
                                             (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")]
            var remaining = max(1, value)
            var roman = ""
            for (amount, letters) in numerals {
                while remaining >= amount {
                    roman += letters
                    remaining -= amount
                }
            }
            return style == "I" ? roman.uppercased() : roman
        default:
            return String(value)
        }
    }

    // MARK: The result

    mutating func finish() -> NSAttributedString {
        pendingLineBreaks = 0
        pendingSpace = false
        flushRun()
        if paragraphHasContent { endParagraph() }
        var styles: [_HTMLParagraph: NSParagraphStyle] = [:]
        for (range, spec) in paragraphs where range.length > 0 {
            let style = styles[spec] ?? paragraphStyle(spec)
            styles[spec] = style
            output.addAttribute(.paragraphStyle, value: style, range: range)
        }
        return output
    }

    private func paragraphStyle(_ spec: _HTMLParagraph) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = spec.alignment
        style.headIndent = spec.head
        style.firstLineHeadIndent = spec.firstLine
        style.tailIndent = spec.tail
        style.paragraphSpacingBefore = spec.before
        style.paragraphSpacing = spec.after
        if spec.lineHeight > 0 {
            style.lineHeightMultiple = spec.lineHeight
        } else if spec.lineHeight < 0 {
            style.minimumLineHeight = -spec.lineHeight
            style.maximumLineHeight = -spec.lineHeight
        }
        if spec.rightToLeft { style.baseWritingDirection = .rightToLeft }
        if let stop = spec.tabStop, stop > 0 { style.tabStops = [NSTextTab(textAlignment: .natural, location: stop)] }
        return style
    }

    private mutating func attributes(_ style: _HTMLStyle) -> [NSAttributedString.Key: Any] {
        if let cached = attributeCache[style] { return cached }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: _NSReadFonts.font(family: style.family, kind: style.kind, size: style.size,
                                     weight: _CSS.fontWeight(style.weight), italic: style.italic),
        ]
        if let color = style.color { attributes[.foregroundColor] = color.color }
        if let color = style.background { attributes[.backgroundColor] = color.color }
        if style.underline {
            attributes[.underlineStyle] = NSNumber(value: style.decorationStyle)
            if let color = style.decorationColor { attributes[.underlineColor] = color.color }
        }
        if style.strikethrough {
            attributes[.strikethroughStyle] = NSNumber(value: style.decorationStyle)
            if let color = style.decorationColor { attributes[.strikethroughColor] = color.color }
        }
        if style.superscript != 0 { attributes[.superscript] = NSNumber(value: style.superscript) }
        if style.baselineOffset != 0 { attributes[.baselineOffset] = NSNumber(value: Double(style.baselineOffset)) }
        if style.kern != 0 { attributes[.kern] = NSNumber(value: Double(style.kern)) }
        if let link = style.link { attributes[.link] = URL(string: link).map { $0 as Any } ?? link }
        attributeCache[style] = attributes
        return attributes
    }
}

// MARK: CSS

/// CSS values, as far as the reader takes them.
private enum _CSS {
    /// A style sheet's rules whose selectors are an element name, classes
    /// and an identifier, each selector of a group a rule of its own.
    static func rules(_ sheet: String, startingAt order: Int) -> [_CSSRule] {
        var text = sheet
        // Comments, and the markup some sheets are wrapped in.
        while let start = text.range(of: "/*") {
            let end = text.range(of: "*/", range: start.upperBound..<text.endIndex)?.upperBound ?? text.endIndex
            text.removeSubrange(start.lowerBound..<end)
        }
        text = text.replacingOccurrences(of: "<!--", with: " ").replacingOccurrences(of: "-->", with: " ")
        var rules: [_CSSRule] = []
        var scalars = Substring(text)
        while let open = scalars.firstIndex(of: "{") {
            let prelude = scalars[..<open].trimmingCharacters(in: .whitespacesAndNewlines)
            // The block, with any blocks nested in it (an at-rule's).
            var depth = 0
            var close = open
            var position = open
            while position < scalars.endIndex {
                if scalars[position] == "{" { depth += 1 }
                if scalars[position] == "}" {
                    depth -= 1
                    if depth == 0 {
                        close = position
                        break
                    }
                }
                position = scalars.index(after: position)
            }
            if position == scalars.endIndex { close = scalars.endIndex }
            let body = scalars[scalars.index(after: open)..<close]
            if !prelude.hasPrefix("@") {
                let declarations = self.declarations(String(body))
                for selector in prelude.split(separator: ",") {
                    if var rule = simpleRule(selector.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        rule.declarations = declarations
                        rule.order = order + rules.count
                        rules.append(rule)
                    }
                }
            }
            scalars = close < scalars.endIndex ? scalars[scalars.index(after: close)...] : ""
        }
        return rules
    }

    private static func simpleRule(_ selector: String) -> _CSSRule? {
        guard !selector.isEmpty, !selector.contains(where: { " >+~:[*".contains($0) }) || selector == "*" else { return nil }
        if selector == "*" { return _CSSRule(element: nil, classes: [], identifier: nil, declarations: [], specificity: 0, order: 0) }
        var element: String?
        var classes: [String] = []
        var identifier: String?
        var current = ""
        var kind: Character = " "
        func commit() {
            guard !current.isEmpty else { return }
            switch kind {
            case ".": classes.append(current)
            case "#": identifier = current
            default: element = current.lowercased()
            }
            current = ""
        }
        for character in selector {
            if character == "." || character == "#" {
                commit()
                kind = character
            } else {
                current.append(character)
            }
        }
        commit()
        let specificity = (identifier != nil ? 100 : 0) + classes.count * 10 + (element != nil ? 1 : 0)
        return _CSSRule(element: element, classes: classes, identifier: identifier, declarations: [],
                        specificity: specificity, order: 0)
    }

    /// The declarations of a block or a `style` attribute, in order.
    static func declarations(_ text: String) -> [(String, String)] {
        text.split(separator: ";").compactMap { declaration in
            guard let colon = declaration.firstIndex(of: ":") else { return nil }
            let property = declaration[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var value = declaration[declaration.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if let important = value.range(of: "!important", options: .caseInsensitive) {
                value = value[..<important.lowerBound].trimmingCharacters(in: .whitespaces)
            }
            return property.isEmpty ? nil : (property, value)
        }
    }

    /// A length in points: CSS pixels and points one for one, ems of the
    /// font size, percentages of `percentOf`.
    static func length(_ value: String, fontSize: CGFloat, percentOf base: CGFloat) -> CGFloat? {
        let value = value.trimmingCharacters(in: .whitespaces).lowercased()
        func number(_ suffix: String) -> CGFloat? {
            guard value.hasSuffix(suffix), let number = Double(value.dropLast(suffix.count)) else { return nil }
            return CGFloat(number)
        }
        if let px = number("px") { return px }
        if let pt = number("pt") { return pt }
        if let em = number("em") { return em * fontSize }
        if let rem = number("rem") { return rem * 12 }
        if let ex = number("ex") { return ex * fontSize / 2 }
        if let percent = number("%") { return percent * base / 100 }
        if let inches = number("in") { return inches * 72 }
        if let centimetres = number("cm") { return centimetres * 72 / 2.54 }
        if let millimetres = number("mm") { return millimetres * 72 / 25.4 }
        if let picas = number("pc") { return picas * 12 }
        if let plain = Double(value), plain == 0 { return 0 }
        return nil
    }

    static func fontSize(_ value: String, parent: CGFloat, multiplier: CGFloat) -> CGFloat? {
        let keywords: [String: CGFloat] = [
            "xx-small": 7.5, "x-small": 9, "small": 10, "medium": 12, "large": 14.5, "x-large": 18, "xx-large": 24,
            "xxx-large": 36,
        ]
        if let keyword = keywords[value] { return keyword * multiplier }
        if value == "larger" { return parent * 1.2 }
        if value == "smaller" { return parent / 1.2 }
        if value.hasSuffix("%") || value.hasSuffix("em") && !value.hasSuffix("rem") || value.hasSuffix("ex") {
            return length(value, fontSize: parent, percentOf: parent)
        }
        return length(value, fontSize: parent, percentOf: parent).map { $0 * multiplier }
    }

    static func weight(_ value: String, parent: Int) -> Int? {
        switch value {
        case "normal": return 400
        case "bold": return 700
        case "bolder": return parent < 400 ? 400 : parent < 600 ? 700 : 900
        case "lighter": return parent < 600 ? 100 : parent < 800 ? 400 : 700
        default: return Int(value).map { min(900, max(100, $0)) }
        }
    }

    /// AppKit's weight for a CSS one.
    static func fontWeight(_ weight: Int) -> NSFont.Weight {
        switch weight {
        case ..<150: return .ultraLight
        case ..<250: return .thin
        case ..<350: return .light
        case ..<450: return .regular
        case ..<550: return .medium
        case ..<650: return .semibold
        case ..<750: return .bold
        case ..<850: return .heavy
        default: return .black
        }
    }

    /// The family a list names first, or the generic kind it ends with.
    static func family(_ list: String) -> (String?, _NSDocumentText.Font.Kind) {
        var kind = _NSDocumentText.Font.Kind.other
        var family: String?
        for item in list.split(separator: ",") {
            let name = item.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                .replacingOccurrences(of: "\\'", with: "'")
            switch name.lowercased() {
            case "serif": kind = .serif
            case "sans-serif", "system-ui", "-apple-system", "ui-sans-serif": kind = .sansSerif
            case "monospace", "ui-monospace": kind = .monospaced
            case "cursive", "fantasy", "emoji", "math", "fangsong": break
            default:
                if family == nil, !name.isEmpty { family = name }
            }
            if family != nil { break }
        }
        if family == nil, kind == .sansSerif { return (nil, .sansSerif) }
        return (family, kind)
    }

    /// The `font` shorthand: style, weight, size, line height and family.
    static func font(_ value: String, into style: inout _HTMLStyle, parentSize: CGFloat, parentWeight: Int,
                     multiplier: CGFloat) {
        var words = value.split(separator: " ").map(String.init)
        while let word = words.first {
            let lower = word.lowercased()
            if lower == "italic" || lower == "oblique" {
                style.italic = true
            } else if lower == "normal" || lower == "small-caps" {
                // Nothing to say.
            } else if let weight = weight(lower, parent: parentWeight), lower != "normal" {
                style.weight = weight
            } else {
                break
            }
            words.removeFirst()
        }
        guard let sizeWord = words.first else { return }
        let parts = sizeWord.split(separator: "/", maxSplits: 1).map(String.init)
        guard let size = fontSize(parts[0].lowercased(), parent: parentSize, multiplier: multiplier) else { return }
        style.size = size
        if parts.count > 1 {
            if let multiple = Double(parts[1]) {
                style.lineHeight = CGFloat(multiple)
            } else if let height = length(parts[1], fontSize: size, percentOf: size) {
                style.lineHeight = -height
            }
        }
        words.removeFirst()
        if !words.isEmpty { (style.family, style.kind) = family(words.joined(separator: " ")) }
    }

    static func decorationStyle(_ value: String) -> Int? {
        let single = NSUnderlineStyle.single.rawValue
        switch value {
        case "solid", "wavy": return single
        case "double": return NSUnderlineStyle.double.rawValue
        case "dotted": return single | NSUnderlineStyle.patternDot.rawValue
        case "dashed": return single | NSUnderlineStyle.patternDash.rawValue
        default: return nil
        }
    }

    static func color(_ value: String) -> _HTMLColor? {
        let value = value.trimmingCharacters(in: .whitespaces).lowercased()
        if value.hasPrefix("#") {
            let digits = Array(value.dropFirst())
            func component(_ text: [Character]) -> Int? { Int(String(text), radix: 16) }
            switch digits.count {
            case 3, 4:
                guard let r = component([digits[0], digits[0]]), let g = component([digits[1], digits[1]]),
                      let b = component([digits[2], digits[2]]) else { return nil }
                let a = digits.count == 4 ? Double(component([digits[3], digits[3]]) ?? 255) / 255 : 1
                return _HTMLColor(red: r, green: g, blue: b, alpha: a)
            case 6, 8:
                guard let r = component(Array(digits[0..<2])), let g = component(Array(digits[2..<4])),
                      let b = component(Array(digits[4..<6])) else { return nil }
                let a = digits.count == 8 ? Double(component(Array(digits[6..<8])) ?? 255) / 255 : 1
                return _HTMLColor(red: r, green: g, blue: b, alpha: a)
            default:
                return nil
            }
        }
        if value.hasPrefix("rgb"), let open = value.firstIndex(of: "("), let close = value.lastIndex(of: ")") {
            let parts = value[value.index(after: open)..<close]
                .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).map(String.init)
            guard parts.count >= 3 else { return nil }
            func channel(_ text: String) -> Int {
                if text.hasSuffix("%") { return Int(((Double(text.dropLast()) ?? 0) * 2.55).rounded()) }
                return min(255, max(0, Int((Double(text) ?? 0).rounded())))
            }
            var alpha = 1.0
            if parts.count > 3 {
                alpha = parts[3].hasSuffix("%") ? (Double(parts[3].dropLast()) ?? 100) / 100 : Double(parts[3]) ?? 1
            }
            return _HTMLColor(red: channel(parts[0]), green: channel(parts[1]), blue: channel(parts[2]),
                              alpha: min(1, max(0, alpha)))
        }
        guard let rgb = namedColors[value] else { return nil }
        return _HTMLColor(red: rgb >> 16 & 0xFF, green: rgb >> 8 & 0xFF, blue: rgb & 0xFF, alpha: 1)
    }

    private static let namedColors: [String: Int] = [
        "black": 0x000000, "silver": 0xC0C0C0, "gray": 0x808080, "grey": 0x808080, "white": 0xFFFFFF,
        "maroon": 0x800000, "red": 0xFF0000, "purple": 0x800080, "fuchsia": 0xFF00FF, "magenta": 0xFF00FF,
        "green": 0x008000, "lime": 0x00FF00, "olive": 0x808000, "yellow": 0xFFFF00, "navy": 0x000080,
        "blue": 0x0000FF, "teal": 0x008080, "aqua": 0x00FFFF, "cyan": 0x00FFFF, "orange": 0xFFA500,
        "darkgray": 0xA9A9A9, "darkgrey": 0xA9A9A9, "lightgray": 0xD3D3D3, "lightgrey": 0xD3D3D3,
        "dimgray": 0x696969, "dimgrey": 0x696969, "darkred": 0x8B0000, "darkgreen": 0x006400, "darkblue": 0x00008B,
        "lightblue": 0xADD8E6, "lightgreen": 0x90EE90, "pink": 0xFFC0CB, "brown": 0xA52A2A, "gold": 0xFFD700,
        "indigo": 0x4B0082, "violet": 0xEE82EE, "crimson": 0xDC143C, "coral": 0xFF7F50, "salmon": 0xFA8072,
        "tomato": 0xFF6347, "orangered": 0xFF4500, "darkorange": 0xFF8C00, "khaki": 0xF0E68C, "beige": 0xF5F5DC,
        "tan": 0xD2B48C, "chocolate": 0xD2691E, "sienna": 0xA0522D, "steelblue": 0x4682B4, "royalblue": 0x4169E1,
        "dodgerblue": 0x1E90FF, "skyblue": 0x87CEEB, "slategray": 0x708090, "slategrey": 0x708090,
        "turquoise": 0x40E0D0, "seagreen": 0x2E8B57, "forestgreen": 0x228B22, "limegreen": 0x32CD32,
        "yellowgreen": 0x9ACD32, "darkviolet": 0x9400D3, "orchid": 0xDA70D6, "plum": 0xDDA0DD,
        "lavender": 0xE6E6FA, "ivory": 0xFFFFF0, "whitesmoke": 0xF5F5F5, "gainsboro": 0xDCDCDC,
        "midnightblue": 0x191970, "firebrick": 0xB22222, "hotpink": 0xFF69B4, "deeppink": 0xFF1493,
        "goldenrod": 0xDAA520, "darkgoldenrod": 0xB8860B, "lightyellow": 0xFFFFE0, "aliceblue": 0xF0F8FF,
        "cornflowerblue": 0x6495ED, "darkcyan": 0x008B8B, "darkmagenta": 0x8B008B, "darkslategray": 0x2F4F4F,
        "darkslategrey": 0x2F4F4F, "rebeccapurple": 0x663399,
    ]
}

// MARK: Character references

private enum _HTMLEntities {
    /// Text with its character references replaced by the characters.
    static func decode(_ scalars: [Unicode.Scalar]) -> String {
        var result = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            guard scalar == "&" else {
                result.append(scalar)
                index += 1
                continue
            }
            var end = index + 1
            while end < scalars.count, end - index < 33, scalars[end] != ";", scalars[end] != "&",
                  !scalars[end].properties.isWhitespace, scalars[end] != "<" {
                end += 1
            }
            let name = String(String.UnicodeScalarView(scalars[(index + 1)..<end]))
            let terminated = end < scalars.count && scalars[end] == ";"
            if let value = reference(name, terminated: terminated) {
                result.append(contentsOf: value.unicodeScalars)
                index = terminated ? end + 1 : end
            } else {
                result.append(scalar)
                index += 1
            }
        }
        return String(result)
    }

    private static func reference(_ name: String, terminated: Bool) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let value = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            guard let value else { return nil }
            // References to the C1 controls are Windows Latin 1's characters, as browsers read them.
            if (0x80...0x9F).contains(value), let byte = UInt8(exactly: value),
               let character = String(bytes: [byte], encoding: .windowsCP1252) {
                return character
            }
            return UnicodeScalar(value).map { String($0) } ?? "\u{FFFD}"
        }
        guard let value = named[name] else { return nil }
        // Without its semicolon, only the old names count.
        guard terminated || ["amp", "lt", "gt", "quot", "nbsp", "copy", "reg"].contains(name) else { return nil }
        return value
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "copy": "\u{A9}",
        "reg": "\u{AE}", "trade": "\u{2122}", "hellip": "\u{2026}", "mdash": "\u{2014}", "ndash": "\u{2013}",
        "lsquo": "\u{2018}", "rsquo": "\u{2019}", "sbquo": "\u{201A}", "ldquo": "\u{201C}", "rdquo": "\u{201D}",
        "bdquo": "\u{201E}", "laquo": "\u{AB}", "raquo": "\u{BB}", "lsaquo": "\u{2039}", "rsaquo": "\u{203A}",
        "bull": "\u{2022}", "middot": "\u{B7}", "deg": "\u{B0}", "plusmn": "\u{B1}", "times": "\u{D7}",
        "divide": "\u{F7}", "micro": "\u{B5}", "para": "\u{B6}", "sect": "\u{A7}", "euro": "\u{20AC}",
        "pound": "\u{A3}", "yen": "\u{A5}", "cent": "\u{A2}", "curren": "\u{A4}", "iexcl": "\u{A1}", "iquest": "\u{BF}",
        "shy": "\u{AD}", "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}", "zwnj": "\u{200C}",
        "zwj": "\u{200D}", "lrm": "\u{200E}", "rlm": "\u{200F}", "dagger": "\u{2020}", "Dagger": "\u{2021}",
        "permil": "\u{2030}", "prime": "\u{2032}", "Prime": "\u{2033}", "larr": "\u{2190}", "uarr": "\u{2191}",
        "rarr": "\u{2192}", "darr": "\u{2193}", "harr": "\u{2194}", "rArr": "\u{21D2}", "lArr": "\u{21D0}",
        "hArr": "\u{21D4}", "minus": "\u{2212}", "le": "\u{2264}", "ge": "\u{2265}", "ne": "\u{2260}",
        "asymp": "\u{2248}", "infin": "\u{221E}", "sum": "\u{2211}", "radic": "\u{221A}", "frac12": "\u{BD}",
        "frac14": "\u{BC}", "frac34": "\u{BE}", "sup1": "\u{B9}", "sup2": "\u{B2}", "sup3": "\u{B3}",
        "ordf": "\u{AA}", "ordm": "\u{BA}", "not": "\u{AC}", "macr": "\u{AF}", "acute": "\u{B4}", "cedil": "\u{B8}",
        "uml": "\u{A8}", "brvbar": "\u{A6}", "check": "\u{2713}", "hearts": "\u{2665}", "spades": "\u{2660}",
        "clubs": "\u{2663}", "diams": "\u{2666}", "Agrave": "\u{C0}", "Aacute": "\u{C1}", "Acirc": "\u{C2}",
        "Atilde": "\u{C3}", "Auml": "\u{C4}", "Aring": "\u{C5}", "AElig": "\u{C6}", "Ccedil": "\u{C7}",
        "Egrave": "\u{C8}", "Eacute": "\u{C9}", "Ecirc": "\u{CA}", "Euml": "\u{CB}", "Igrave": "\u{CC}",
        "Iacute": "\u{CD}", "Icirc": "\u{CE}", "Iuml": "\u{CF}", "ETH": "\u{D0}", "Ntilde": "\u{D1}",
        "Ograve": "\u{D2}", "Oacute": "\u{D3}", "Ocirc": "\u{D4}", "Otilde": "\u{D5}", "Ouml": "\u{D6}",
        "Oslash": "\u{D8}", "Ugrave": "\u{D9}", "Uacute": "\u{DA}", "Ucirc": "\u{DB}", "Uuml": "\u{DC}",
        "Yacute": "\u{DD}", "THORN": "\u{DE}", "szlig": "\u{DF}", "agrave": "\u{E0}", "aacute": "\u{E1}",
        "acirc": "\u{E2}", "atilde": "\u{E3}", "auml": "\u{E4}", "aring": "\u{E5}", "aelig": "\u{E6}",
        "ccedil": "\u{E7}", "egrave": "\u{E8}", "eacute": "\u{E9}", "ecirc": "\u{EA}", "euml": "\u{EB}",
        "igrave": "\u{EC}", "iacute": "\u{ED}", "icirc": "\u{EE}", "iuml": "\u{EF}", "eth": "\u{F0}",
        "ntilde": "\u{F1}", "ograve": "\u{F2}", "oacute": "\u{F3}", "ocirc": "\u{F4}", "otilde": "\u{F5}",
        "ouml": "\u{F6}", "oslash": "\u{F8}", "ugrave": "\u{F9}", "uacute": "\u{FA}", "ucirc": "\u{FB}",
        "uuml": "\u{FC}", "yacute": "\u{FD}", "thorn": "\u{FE}", "yuml": "\u{FF}", "OElig": "\u{152}",
        "oelig": "\u{153}", "Scaron": "\u{160}", "scaron": "\u{161}", "Yuml": "\u{178}", "fnof": "\u{192}",
        "circ": "\u{2C6}", "tilde": "\u{2DC}", "Alpha": "\u{391}", "Beta": "\u{392}", "Gamma": "\u{393}",
        "Delta": "\u{394}", "Omega": "\u{3A9}", "alpha": "\u{3B1}", "beta": "\u{3B2}", "gamma": "\u{3B3}",
        "delta": "\u{3B4}", "epsilon": "\u{3B5}", "lambda": "\u{3BB}", "mu": "\u{3BC}", "pi": "\u{3C0}",
        "sigma": "\u{3C3}", "theta": "\u{3B8}", "omega": "\u{3C9}",
    ]
}
