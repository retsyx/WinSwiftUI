import FoundationCompat
import ShimSupport

// Reading and writing attributed strings as documents: plain text, RTF and
// HTML.
//
// Writing is implemented for plain text, RTF (RTFWriter.swift) and HTML
// (HTMLWriter.swift), and so is reading (RTFReader.swift, HTMLReader.swift).
// Reading and writing RTFD and the word processor formats trap.
// `FileWrapper` is not in Foundation here, so the file wrapper forms are
// not declared.

extension NSAttributedString {
    /// A format an attributed string is read from or written to.
    public struct DocumentType: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(_ rawValue: String) { self.rawValue = rawValue }
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let plain = DocumentType("NSPlainText")
        public static let rtf = DocumentType("NSRTF")
        public static let rtfd = DocumentType("NSRTFD")
        public static let html = DocumentType("NSHTML")
        public static let macSimpleText = DocumentType("NSMacSimpleText")
        public static let docFormat = DocumentType("NSDocFormat")
        public static let wordML = DocumentType("NSWordML")
        public static let webArchive = DocumentType("NSWebArchive")
        public static let officeOpenXML = DocumentType("NSOfficeOpenXML")
        public static let openDocument = DocumentType("NSOpenDocument")
    }

    /// An attribute of a whole document: its format, encoding, page and
    /// view settings, and its information fields.
    public struct DocumentAttributeKey: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(_ rawValue: String) { self.rawValue = rawValue }
        public init(rawValue: String) { self.rawValue = rawValue }

        /// A `DocumentType`.
        public static let documentType = DocumentAttributeKey("DocumentType")
        /// An integer: positive when the document was converted by a filter,
        /// negative when it was lossy.
        public static let converted = DocumentAttributeKey("Converted")
        /// A number: the version of the Cocoa RTF the document was written by.
        public static let cocoaVersion = DocumentAttributeKey("CocoaRTFVersion")
        /// A string: the document's uniform type identifier.
        public static let fileType = DocumentAttributeKey("UTI")
        public static let title = DocumentAttributeKey("title")
        public static let company = DocumentAttributeKey("company")
        public static let copyright = DocumentAttributeKey("copyright")
        public static let subject = DocumentAttributeKey("subject")
        public static let author = DocumentAttributeKey("author")
        /// An array of strings.
        public static let keywords = DocumentAttributeKey("keywords")
        public static let comment = DocumentAttributeKey("comment")
        public static let editor = DocumentAttributeKey("editor")
        /// A date.
        public static let creationTime = DocumentAttributeKey("creationTime")
        /// A date.
        public static let modificationTime = DocumentAttributeKey("modificationTime")
        public static let manager = DocumentAttributeKey("manager")
        public static let category = DocumentAttributeKey("category")
        public static let appearance = DocumentAttributeKey("NSAppearanceDocumentAttribute")
        /// A number holding a `String.Encoding` raw value: the encoding of
        /// plain text, and of HTML (UTF-8 when absent).
        public static let characterEncoding = DocumentAttributeKey("CharacterEncoding")
        /// A dictionary of the attributes of plain text.
        public static let defaultAttributes = DocumentAttributeKey("DefaultAttributes")
        /// A size, in points.
        public static let paperSize = DocumentAttributeKey("PaperSize")
        /// A number, in points.
        public static let leftMargin = DocumentAttributeKey("LeftMargin")
        public static let rightMargin = DocumentAttributeKey("RightMargin")
        public static let topMargin = DocumentAttributeKey("TopMargin")
        public static let bottomMargin = DocumentAttributeKey("BottomMargin")
        /// A size, in points.
        public static let viewSize = DocumentAttributeKey("ViewSize")
        /// A number: a percentage.
        public static let viewZoom = DocumentAttributeKey("ViewZoom")
        /// A number: 0 for a normal view, 1 for a page layout.
        public static let viewMode = DocumentAttributeKey("ViewMode")
        /// A number: greater than zero when the document is read-only.
        public static let readOnly = DocumentAttributeKey("ReadOnly")
        /// A colour behind the whole document.
        public static let backgroundColor = DocumentAttributeKey("BackgroundColor")
        /// A number from 0 to 1.
        public static let hyphenationFactor = DocumentAttributeKey("HyphenationFactor")
        /// A number, in points.
        public static let defaultTabInterval = DocumentAttributeKey("DefaultTabInterval")
        public static let textLayoutSections = DocumentAttributeKey("NSTextLayoutSectionsAttribute")
        /// An array of HTML element names that written HTML does not use.
        public static let excludedElements = DocumentAttributeKey("ExcludedElements")
        /// A string: the IANA name of the encoding of HTML.
        public static let textEncodingName = DocumentAttributeKey("TextEncodingName")
        /// A number: how many spaces nested HTML elements are indented by.
        public static let prefixSpaces = DocumentAttributeKey("PrefixSpacesDocumentAttribute")
        public static let textScaling = DocumentAttributeKey("TextScaling")
        public static let sourceTextScaling = DocumentAttributeKey("SourceTextScaling")
    }

    /// An option for reading a document.
    public struct DocumentReadingOptionKey: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(_ rawValue: String) { self.rawValue = rawValue }
        public init(rawValue: String) { self.rawValue = rawValue }

        /// The `DocumentType` to read the data as, rather than one guessed.
        public static let documentType = DocumentReadingOptionKey("DocumentType")
        /// The attributes plain text is given.
        public static let defaultAttributes = DocumentReadingOptionKey("DefaultAttributes")
        /// A number holding a `String.Encoding` raw value.
        public static let characterEncoding = DocumentReadingOptionKey("CharacterEncoding")
        /// A string: the IANA name of the encoding.
        public static let textEncodingName = DocumentReadingOptionKey("TextEncodingName")
        public static let baseURL = DocumentReadingOptionKey("BaseURL")
        public static let timeout = DocumentReadingOptionKey("Timeout")
        public static let webPreferences = DocumentReadingOptionKey("WebPreferences")
        public static let webResourceLoadDelegate = DocumentReadingOptionKey("WebResourceLoadDelegate")
        public static let textSizeMultiplier = DocumentReadingOptionKey("TextSizeMultiplier")
        public static let fileType = DocumentReadingOptionKey("UTI")
        public static let targetTextScaling = DocumentReadingOptionKey("TargetTextScaling")
        public static let sourceTextScaling = DocumentReadingOptionKey("SourceTextScaling")
    }
}

extension CocoaError.Code {
    /// The data is not of a document type that can be read.
    public static var textReadInapplicableDocumentType: CocoaError.Code { CocoaError.Code(rawValue: 65806) }
    /// The text cannot be written as the document type asked for.
    public static var textWriteInapplicableDocumentType: CocoaError.Code { CocoaError.Code(rawValue: 66062) }
}

// MARK: Writing

extension NSAttributedString {
    /// The text in `range` as a document of the type `dict` names under
    /// `documentType`, which it must. Plain text is in the encoding under
    /// `characterEncoding`, UTF-8 when there is none; RTF is written as
    /// `rtf(from:documentAttributes:)` writes it; HTML is a whole document,
    /// in UTF-8 unless `characterEncoding` or `textEncodingName` says
    /// otherwise, with characters the encoding lacks as character references.
    public func data(from range: NSRange, documentAttributes dict: [DocumentAttributeKey: Any] = [:]) throws -> Data {
        guard let type = _NSDocumentAttributes.documentType(dict[.documentType]) else {
            throw CocoaError(.textWriteInapplicableDocumentType)
        }
        let text = attributedSubstring(from: range)
        switch type {
        case .plain:
            let encoding = _NSDocumentAttributes.encoding(dict[.characterEncoding]) ?? .utf8
            guard let data = text.string.data(using: encoding) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
            return data
        case .rtf:
            return _NSRTFWriter(text, documentAttributes: dict).data
        case .html:
            return try _NSHTMLWriter(text, documentAttributes: dict).data()
        case .rtfd:
            unimplemented("NSAttributedString.data(from:documentAttributes:) as RTFD")
        case .docFormat, .wordML, .officeOpenXML, .openDocument, .webArchive, .macSimpleText:
            unimplemented("NSAttributedString.data(from:documentAttributes:) as a word processor document")
        default:
            throw CocoaError(.textWriteInapplicableDocumentType)
        }
    }

    /// The text in `range` as RTF. Of the document attributes, the paper
    /// size, margins, view settings, default tab interval, hyphenation,
    /// read-only flag, background colour and information fields are written.
    public func rtf(from range: NSRange, documentAttributes dict: [DocumentAttributeKey: Any] = [:]) -> Data? {
        _NSRTFWriter(attributedSubstring(from: range), documentAttributes: dict).data
    }

    /// The text in `range` as flat RTFD.
    public func rtfd(from range: NSRange, documentAttributes dict: [DocumentAttributeKey: Any] = [:]) -> Data? {
        unimplemented("NSAttributedString.rtfd(from:documentAttributes:)")
    }

    /// The text in `range` as a Word document.
    public func docFormat(from range: NSRange, documentAttributes dict: [DocumentAttributeKey: Any] = [:]) -> Data? {
        unimplemented("NSAttributedString.docFormat(from:documentAttributes:)")
    }
}

// MARK: Reading

extension NSAttributedString {
    /// Reads a document. Plain text is read: in the encoding the options
    /// name, or the one its byte order mark shows, or UTF-8, or Windows
    /// Latin 1 when it is not UTF-8; it is given the default attributes the
    /// options carry. RTF and HTML are read as their readers describe;
    /// HTML in the encoding the options name, or its own, and with its links
    /// relative to the `baseURL` option. Reading RTFD and the word processor
    /// formats is not implemented. Without a `documentType` option, data
    /// that starts as one of those formats reads as that format.
    ///
    /// `dict`, when given, receives the document's attributes: its type and
    /// encoding, and those the document states.
    public convenience init(data: Data, options: [DocumentReadingOptionKey: Any] = [:],
                            documentAttributes dict: UnsafeMutablePointer<NSDictionary?>?) throws {
        let type = _NSDocumentAttributes.documentType(options[.documentType]) ?? _NSDocumentAttributes.guessedType(of: data)
        switch type {
        case .plain:
            let named = (options[.textEncodingName] as? String).flatMap(_NSDocumentAttributes.encoding(ianaName:))
            guard let (string, encoding) = _NSDocumentAttributes.decode(
                data, as: _NSDocumentAttributes.encoding(options[.characterEncoding]) ?? named) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            let attributes = options[.defaultAttributes] as? [NSAttributedString.Key: Any]
            self.init(string: string, attributes: attributes)
            dict?.pointee = NSDictionary(dictionary: [
                AnyHashable(DocumentAttributeKey.documentType): DocumentType.plain,
                AnyHashable(DocumentAttributeKey.characterEncoding): NSNumber(value: encoding.rawValue),
            ])
        case .rtf:
            guard let reader = _NSRTFReader(data) else { throw CocoaError(.fileReadCorruptFile) }
            self.init(attributedString: reader.text)
            dict?.pointee = _NSDocumentAttributes.dictionary(reader.documentAttributes)
        case .rtfd:
            unimplemented("NSAttributedString(data:options:documentAttributes:) reading RTFD")
        case .html:
            guard let reader = _NSHTMLReader(data, options: options) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            self.init(attributedString: reader.text)
            dict?.pointee = _NSDocumentAttributes.dictionary(reader.documentAttributes)
        case .docFormat, .wordML, .officeOpenXML, .openDocument, .webArchive, .macSimpleText:
            unimplemented("NSAttributedString(data:options:documentAttributes:) reading a word processor document")
        default:
            throw CocoaError(.textReadInapplicableDocumentType)
        }
    }

    /// Reads the document at a URL, as `init(data:options:documentAttributes:)` reads data.
    public convenience init(url: URL, options: [DocumentReadingOptionKey: Any] = [:],
                            documentAttributes dict: UnsafeMutablePointer<NSDictionary?>?) throws {
        try self.init(data: Data(contentsOf: _wsuFileSystemURL(url)), options: options, documentAttributes: dict)
    }

    /// Reads RTF, as `init(data:options:documentAttributes:)` does; nil
    /// when the data is not RTF.
    public convenience init?(rtf data: Data, documentAttributes dict: UnsafeMutablePointer<NSDictionary?>?) {
        guard let reader = _NSRTFReader(data) else { return nil }
        self.init(attributedString: reader.text)
        dict?.pointee = _NSDocumentAttributes.dictionary(reader.documentAttributes)
    }

    public convenience init?(rtfd data: Data, documentAttributes dict: UnsafeMutablePointer<NSDictionary?>?) {
        unimplemented("NSAttributedString(rtfd:documentAttributes:)")
    }

    /// Reads HTML, as `init(data:options:documentAttributes:)` does; nil
    /// when it cannot be decoded.
    public convenience init?(html data: Data, documentAttributes dict: UnsafeMutablePointer<NSDictionary?>?) {
        self.init(html: data, options: [:], documentAttributes: dict)
    }

    /// Reads HTML whose links are relative to `base`.
    public convenience init?(html data: Data, baseURL base: URL, documentAttributes dict: UnsafeMutablePointer<NSDictionary?>?) {
        self.init(html: data, options: [.baseURL: base], documentAttributes: dict)
    }

    public convenience init?(html data: Data, options: [DocumentReadingOptionKey: Any] = [:],
                             documentAttributes dict: UnsafeMutablePointer<NSDictionary?>?) {
        guard let reader = _NSHTMLReader(data, options: options) else { return nil }
        self.init(attributedString: reader.text)
        dict?.pointee = _NSDocumentAttributes.dictionary(reader.documentAttributes)
    }

    public convenience init?(docFormat data: Data, documentAttributes dict: UnsafeMutablePointer<NSDictionary?>?) {
        unimplemented("NSAttributedString(docFormat:documentAttributes:)")
    }
}

// MARK: Attribute values

/// Reads the values of document attributes and text attributes, which Mac
/// code gives in several forms: a number as `NSNumber`, `Int`, `Double` or
/// `CGFloat`; a type or encoding as itself or as its raw value.
enum _NSDocumentAttributes {
    static func documentType(_ value: Any?) -> NSAttributedString.DocumentType? {
        switch value {
        case let type as NSAttributedString.DocumentType: return type
        case let name as String: return NSAttributedString.DocumentType(name)
        default: return nil
        }
    }

    static func number(_ value: Any?) -> Double? {
        switch value {
        case let value as Int: return Double(value)
        case let value as Double: return value
        case let value as CGFloat: return Double(value)
        case let value as Float: return Double(value)
        case let value as UInt: return Double(value)
        case let value as Bool: return value ? 1 : 0
        case let value as NSNumber: return value.doubleValue
        default: return nil
        }
    }

    /// Document attributes as the dictionary AppKit's readers give them in.
    static func dictionary(_ attributes: [NSAttributedString.DocumentAttributeKey: Any]) -> NSDictionary {
        NSDictionary(dictionary: Dictionary(uniqueKeysWithValues: attributes.map { (AnyHashable($0.key), $0.value) }))
    }

    static func size(_ value: Any?) -> CGSize? {
        switch value {
        case let size as CGSize: return size
        case let value as NSValue: return value.sizeValue
        default: return nil
        }
    }

    static func encoding(_ value: Any?) -> String.Encoding? {
        if let encoding = value as? String.Encoding { return encoding }
        guard let raw = number(value), raw > 0 else { return nil }
        return String.Encoding(rawValue: UInt(raw))
    }

    /// The encoding an IANA character set name names, for the common ones.
    static func encoding(ianaName name: String) -> String.Encoding? {
        switch name.lowercased() {
        case "utf-8", "utf8": return .utf8
        case "utf-16", "utf16": return .utf16
        case "utf-16be": return .utf16BigEndian
        case "utf-16le": return .utf16LittleEndian
        case "utf-32": return .utf32
        case "us-ascii", "ascii": return .ascii
        case "iso-8859-1", "latin1": return .isoLatin1
        case "iso-8859-2", "latin2": return .isoLatin2
        case "windows-1252", "cp1252": return .windowsCP1252
        case "windows-1250": return .windowsCP1250
        case "windows-1251": return .windowsCP1251
        case "windows-1253": return .windowsCP1253
        case "windows-1254": return .windowsCP1254
        case "macintosh", "x-mac-roman": return .macOSRoman
        case "shift_jis": return .shiftJIS
        case "euc-jp": return .japaneseEUC
        case "iso-2022-jp": return .iso2022JP
        default: return nil
        }
    }

    /// The IANA name of an encoding, for HTML's character set.
    static func ianaName(of encoding: String.Encoding) -> String? {
        switch encoding {
        case .utf8: return "UTF-8"
        case .utf16: return "UTF-16"
        case .utf16BigEndian: return "UTF-16BE"
        case .utf16LittleEndian: return "UTF-16LE"
        case .utf32: return "UTF-32"
        case .ascii: return "US-ASCII"
        case .isoLatin1: return "ISO-8859-1"
        case .isoLatin2: return "ISO-8859-2"
        case .windowsCP1250: return "windows-1250"
        case .windowsCP1251: return "windows-1251"
        case .windowsCP1252: return "windows-1252"
        case .windowsCP1253: return "windows-1253"
        case .windowsCP1254: return "windows-1254"
        case .macOSRoman: return "macintosh"
        case .shiftJIS: return "Shift_JIS"
        case .japaneseEUC: return "EUC-JP"
        case .iso2022JP: return "ISO-2022-JP"
        default: return nil
        }
    }

    /// What a document's first bytes show it to be: RTF, flat RTFD, HTML,
    /// or plain text.
    static func guessedType(of data: Data) -> NSAttributedString.DocumentType {
        let head = data.prefix(512)
        if head.starts(with: Array("{\\rtf".utf8)) { return .rtf }
        if head.starts(with: Array("rtfd".utf8)) { return .rtfd }
        let text = String(decoding: head, as: UTF8.self).drop { $0.isWhitespace || $0 == "\u{FEFF}" }.lowercased()
        if text.hasPrefix("<!doctype html") || text.hasPrefix("<html") || text.hasPrefix("<?xml") && text.contains("<html") {
            return .html
        }
        return .plain
    }

    /// Plain text decoded: in `encoding` when given; otherwise in the
    /// encoding its byte order mark shows, or UTF-8, or Windows Latin 1.
    static func decode(_ data: Data, as encoding: String.Encoding?) -> (String, String.Encoding)? {
        if let encoding {
            return String(data: data, encoding: encoding).map { ($0, encoding) }
        }
        let bytes = [UInt8](data.prefix(4))
        if bytes.starts(with: [0xFF, 0xFE, 0, 0]) || bytes.starts(with: [0, 0, 0xFE, 0xFF]) {
            return String(data: data, encoding: .utf32).map { ($0, .utf32) }
        }
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16).map { ($0, .utf16) }
        }
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(data: data.dropFirst(3), encoding: .utf8).map { ($0, .utf8) }
        }
        if let string = String(data: data, encoding: .utf8) { return (string, .utf8) }
        return String(data: data, encoding: .windowsCP1252).map { ($0, .windowsCP1252) }
    }
}
