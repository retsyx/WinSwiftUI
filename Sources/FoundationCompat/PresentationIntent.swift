// The attributes Apple's Foundation gives text parsed from markdown: its
// block structure (`PresentationIntent`), its inline styles
// (`InlinePresentationIntent`) and where it came from in the source
// (`AttributedString.MarkdownSourcePosition`). Windows Foundation has the
// `link` and `imageURL` attributes and none of these.
//
// On a Mac the three keys are stored members of
// `AttributeScopes.FoundationAttributes`. An extension cannot add stored
// members, so here they are computed ones of the same names, whose key paths
// Foundation's own dynamic member lookup takes: `run.presentationIntent`,
// `container.inlinePresentationIntent` and `string[range].markdownSourcePosition`
// read as on a Mac.

import Foundation

/// The block structure of a range of text, such as a paragraph inside a list
/// item inside a list: one component per level, innermost first.
public struct PresentationIntent: Hashable, Codable, Sendable, CustomDebugStringConvertible {
    /// The kind of a block.
    public enum Kind: Hashable, Codable, Sendable, CustomDebugStringConvertible {
        case paragraph
        case header(level: Int)
        case orderedList
        case unorderedList
        /// An item of a list, its number counted from the list's start;
        /// an unordered list counts from 1.
        case listItem(ordinal: Int)
        case codeBlock(languageHint: String?)
        case blockQuote
        case thematicBreak
        case table(columns: [PresentationIntent.TableColumn])
        case tableHeaderRow
        /// A row of a table's body, counted from 1.
        case tableRow(rowIndex: Int)
        /// A cell of a row, counted from 0.
        case tableCell(columnIndex: Int)

        public var debugDescription: String {
            switch self {
            case .paragraph: return "paragraph"
            case .header(let level): return "header \(level)"
            case .orderedList: return "orderedList"
            case .unorderedList: return "unorderedList"
            case .listItem(let ordinal): return "listItem \(ordinal)"
            case .codeBlock(let languageHint): return languageHint.map { "codeBlock '\($0)'" } ?? "codeBlock"
            case .blockQuote: return "blockQuote"
            case .thematicBreak: return "thematicBreak"
            case .table(let columns): return "table [\(columns.map { "\($0.alignment)" }.joined(separator: ", "))]"
            case .tableHeaderRow: return "tableHeaderRow"
            case .tableRow(let rowIndex): return "tableRow \(rowIndex)"
            case .tableCell(let columnIndex): return "tableCell \(columnIndex)"
            }
        }
    }

    /// A column of a table.
    public struct TableColumn: Hashable, Codable, Sendable {
        /// How a column's text is aligned. A column whose delimiter row
        /// names no alignment is aligned left.
        public enum Alignment: Int, Hashable, Codable, Sendable {
            case left
            case center
            case right
        }

        public var alignment: Alignment

        public init(alignment: Alignment) {
            self.alignment = alignment
        }
    }

    /// One level of the structure: its kind, and an identity that every
    /// range of text in the same block shares and no other block has.
    public struct IntentType: Hashable, Codable, Sendable, CustomDebugStringConvertible {
        public var kind: Kind
        public var identity: Int

        public init(kind: Kind, identity: Int) {
            self.kind = kind
            self.identity = identity
        }

        public var debugDescription: String { "\(kind.debugDescription) (id \(identity))" }
    }

    /// The levels of the structure, innermost first.
    public var components: [IntentType]

    /// A block of a kind inside `parent`.
    public init(_ kind: Kind, identity: Int, parent: PresentationIntent?) {
        components = [IntentType(kind: kind, identity: identity)] + (parent?.components ?? [])
    }

    /// A structure of the given levels, innermost first.
    public init(types: [IntentType]) {
        components = types
    }

    /// How many lists and block quotes the text is inside.
    public var indentationLevel: Int {
        components.reduce(0) { count, component in
            switch component.kind {
            case .orderedList, .unorderedList, .blockQuote: return count + 1
            default: return count
            }
        }
    }

    /// Whether the two structures have the same kinds of blocks, whatever
    /// their identities.
    public func isEquivalent(_ other: PresentationIntent) -> Bool {
        components.map(\.kind) == other.components.map(\.kind)
    }

    public var debugDescription: String {
        "[" + components.map(\.debugDescription).joined(separator: ", ") + "]"
    }
}

/// The inline styles of a range of text. The raw values are those of
/// `NSInlinePresentationIntent`.
public struct InlinePresentationIntent: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: UInt

    public init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    public static let emphasized = InlinePresentationIntent(rawValue: 1 << 0)
    public static let stronglyEmphasized = InlinePresentationIntent(rawValue: 1 << 1)
    public static let code = InlinePresentationIntent(rawValue: 1 << 2)
    public static let strikethrough = InlinePresentationIntent(rawValue: 1 << 5)
    /// A line break inside a paragraph that is not a hard break.
    public static let softBreak = InlinePresentationIntent(rawValue: 1 << 6)
    /// A hard line break.
    public static let lineBreak = InlinePresentationIntent(rawValue: 1 << 7)
    public static let inlineHTML = InlinePresentationIntent(rawValue: 1 << 8)
    public static let blockHTML = InlinePresentationIntent(rawValue: 1 << 9)
}

extension AttributedString {
    /// Where a range of text came from in markdown: lines from 1, and
    /// columns in UTF-8 bytes from 1. The end column is that of the range's
    /// last byte; 0 means the line break that ends the line before.
    public struct MarkdownSourcePosition: Hashable, Codable, Sendable {
        public let startLine: Int
        public let startColumn: Int
        public let endLine: Int
        public let endColumn: Int

        public init(startLine: Int, startColumn: Int, endLine: Int, endColumn: Int) {
            self.startLine = startLine
            self.startColumn = startColumn
            self.endLine = endLine
            self.endColumn = endColumn
        }
    }
}

extension AttributeScopes.FoundationAttributes {
    /// The block structure of text parsed from markdown.
    public var presentationIntent: PresentationIntentAttribute { PresentationIntentAttribute() }
    /// The inline styles of text parsed from markdown.
    public var inlinePresentationIntent: InlinePresentationIntentAttribute { InlinePresentationIntentAttribute() }
    /// Where text parsed from markdown came from, when parsing asks for it.
    public var markdownSourcePosition: MarkdownSourcePositionAttribute { MarkdownSourcePositionAttribute() }

    /// The key of `presentationIntent`.
    public struct PresentationIntentAttribute: CodableAttributedStringKey {
        public typealias Value = PresentationIntent
        public static let name = "NSPresentationIntent"
        init() {}
    }

    /// The key of `inlinePresentationIntent`.
    public struct InlinePresentationIntentAttribute: CodableAttributedStringKey {
        public typealias Value = InlinePresentationIntent
        public static let name = "NSInlinePresentationIntent"
        init() {}
    }

    /// The key of `markdownSourcePosition`.
    public struct MarkdownSourcePositionAttribute: CodableAttributedStringKey {
        public typealias Value = AttributedString.MarkdownSourcePosition
        public static let name = "NSMarkdownSourcePosition"
        init() {}
    }
}
