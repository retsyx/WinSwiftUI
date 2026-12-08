import WSUPlatform

/// An attributed string as the RTF and HTML writers see it: paragraphs of
/// runs, each with its attributes resolved to what a document can say.
///
/// A paragraph ends at a line feed, a carriage return (with the line feed
/// after it), or a paragraph separator, and takes the paragraph style of its
/// first character, as in AppKit's text system. Text without a font is in
/// AppKit's default, Helvetica 12, for which the system font stands in.
struct _NSDocumentText {
    /// A font as a document names it.
    struct Font: Hashable {
        enum Kind: Hashable { case sansSerif, serif, monospaced, other }

        /// The family written; `alternates` stand in where it is missing.
        var family: String
        var alternates: [String]
        var kind: Kind
        var size: CGFloat
        /// 100 to 900; 400 is regular, 700 bold.
        var weight: Int
        var isItalic: Bool

        /// Bold, as a format with no weights says it.
        var isBold: Bool { weight >= 600 }

        init(_ font: NSFont) {
            let platform = font._platformFont
            size = CGFloat(platform.size)
            weight = platform.weight
            isItalic = platform.isItalic
            if let family = platform.family {
                self.family = family
                alternates = []
                kind = .other
                return
            }
            // The families the system's faces are on Windows: those the
            // platform shows them in (Text.cpp, resolve_family).
            switch platform.design {
            case .monospaced:
                (family, alternates, kind) = ("Cascadia Mono", ["Consolas", "Courier New"], .monospaced)
            case .serif:
                (family, alternates, kind) = ("Cambria", ["Georgia", "Times New Roman"], .serif)
            case .default, .rounded:
                (family, alternates, kind) = ("Segoe UI", [], .sansSerif)
            }
        }
    }

    /// A colour as 8-bit sRGB components and an opacity.
    struct Color: Hashable {
        var red: UInt8
        var green: UInt8
        var blue: UInt8
        var alpha: Double

        init?(_ value: Any?) {
            guard let color = value as? NSColor, let (r, g, b, a) = color._extendedSRGB else { return nil }
            func byte(_ component: CGFloat) -> UInt8 { UInt8((min(1, max(0, component)) * 255).rounded()) }
            red = byte(r)
            green = byte(g)
            blue = byte(b)
            alpha = Double(min(1, max(0, a)))
        }

        /// The colour without its opacity, which RTF has no word for.
        var opaque: Color {
            var color = self
            color.alpha = 1
            return color
        }
    }

    /// A run of text in one set of attributes.
    struct Run {
        var text: String
        var font: Font
        var foreground: Color?
        var background: Color?
        /// An `NSUnderlineStyle` raw value; zero for none.
        var underline: Int
        var underlineColor: Color?
        /// An `NSUnderlineStyle` raw value; zero for none.
        var strikethrough: Int
        var strikethroughColor: Color?
        /// Positive for superscript, negative for subscript.
        var superscript: Int
        /// In points, up from the baseline.
        var baselineOffset: CGFloat
        /// In points, added after each character.
        var kern: CGFloat
        var link: String?

        init(text: String, attributes: [NSAttributedString.Key: Any]) {
            self.text = text
            font = Font(attributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: 12))
            foreground = Color(attributes[.foregroundColor])
            background = Color(attributes[.backgroundColor])
            underline = _NSDocumentText.style(attributes[.underlineStyle])
            underlineColor = Color(attributes[.underlineColor])
            strikethrough = _NSDocumentText.style(attributes[.strikethroughStyle])
            strikethroughColor = Color(attributes[.strikethroughColor])
            superscript = Int(_NSDocumentAttributes.number(attributes[.superscript]) ?? 0)
            baselineOffset = CGFloat(_NSDocumentAttributes.number(attributes[.baselineOffset]) ?? 0)
            kern = CGFloat(_NSDocumentAttributes.number(attributes[.kern]) ?? 0)
            switch attributes[.link] {
            case let url as URL: link = url.absoluteString
            case let url as NSURL: link = url.absoluteString
            case let string as String: link = string
            default: link = nil
            }
        }
    }

    /// A tab stop.
    struct Tab: Equatable {
        enum Alignment { case left, center, right, decimal }
        var location: CGFloat
        var alignment: Alignment
    }

    struct Paragraph {
        var style: NSParagraphStyle?
        var tabs: [Tab]
        var runs: [Run]
        /// The paragraph's end in its own attributes; nil for a last
        /// paragraph that has none.
        var mark: Run?
        /// Whether the paragraph is in the text's natural direction or
        /// written right to left.
        var isRightToLeft: Bool { style?.baseWritingDirection == .rightToLeft }
    }

    let paragraphs: [Paragraph]

    init(_ text: NSAttributedString) {
        let string = text.string as NSString
        let length = string.length
        var paragraphs: [Paragraph] = []
        var start = 0
        while start < length {
            // The paragraph's contents run to its terminator.
            var end = start
            while end < length, !_NSDocumentText.isParagraphEnd(string.character(at: end)) { end += 1 }
            var terminatorLength = 0
            if end < length {
                terminatorLength = 1
                if string.character(at: end) == 0x0D, end + 1 < length, string.character(at: end + 1) == 0x0A {
                    terminatorLength = 2
                }
            }
            let style = text.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle
            var runs: [Run] = []
            if end > start {
                text.enumerateAttributes(in: NSRange(location: start, length: end - start), options: []) { attributes, range, _ in
                    runs.append(Run(text: string.substring(with: range), attributes: attributes))
                }
            }
            var mark: Run?
            if terminatorLength > 0 {
                mark = Run(text: "", attributes: text.attributes(at: end, effectiveRange: nil))
            }
            paragraphs.append(Paragraph(style: style, tabs: _NSDocumentText.tabs(of: style), runs: runs, mark: mark))
            start = end + terminatorLength
        }
        self.paragraphs = paragraphs
    }

    private static func isParagraphEnd(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D || unit == 0x2029
    }

    /// An underline or strikethrough attribute as an `NSUnderlineStyle` raw value.
    static func style(_ value: Any?) -> Int {
        if let style = value as? NSUnderlineStyle { return style.rawValue }
        return Int(_NSDocumentAttributes.number(value) ?? 0)
    }

    /// A paragraph style's tab stops. The shim's `NSParagraphStyle` has no
    /// tab stops yet (`NSTextTab` comes with the text system's engine), so
    /// there are none to write.
    static func tabs(of style: NSParagraphStyle?) -> [Tab] { [] }

    /// Points in twentieths of a point, RTF's unit of length.
    static func twips(_ points: CGFloat) -> Int { Int((points * 20).rounded()) }
}
