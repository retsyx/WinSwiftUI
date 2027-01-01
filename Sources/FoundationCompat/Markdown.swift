// `AttributedString(markdown:)`, which Windows Foundation lacks.
//
// Apple's Foundation parses markdown with cmark-gfm, the CommonMark parser
// with GitHub's extensions, in the form Apple keeps as swift-cmark: that fork
// has the parsing modes `interpretedSyntax` names (`CMARK_OPT_INLINE_ONLY`,
// `CMARK_OPT_PRESERVE_WHITESPACE`) and Foundation's `^[text](attributes)`
// syntax. This file parses with the same library and maps its tree to the
// attributes of PresentationIntent.swift, so text splits, nests and is
// positioned as on a Mac:
//
// - Blocks are not separated by any text; each run carries its blocks as a
//   `presentationIntent`, innermost first. Identities count the blocks in
//   document order from 1, a container before what it contains.
// - Adjacent text in one block is one run (cmark joins it), with one source
//   position from its first byte to its last.
// - A code block's text is its lines, each with its line break. Its source
//   position is the block's, fences included.
// - Tables are GitHub's: the header row is `.tableHeaderRow`, body rows count
//   from 1 and cells from 0. A cell without text has no run.
// - Bare web addresses and mail addresses are links, as GitHub's extension
//   makes them. Task list items are not interpreted: `[x] ` stays text.

internal import cmark_gfm
internal import cmark_gfm_extensions
import Foundation
import ShimSupport

extension AttributedString {
    /// How markdown is parsed into an attributed string.
    public struct MarkdownParsingOptions: Hashable, Sendable {
        /// Which markdown syntax is interpreted.
        public enum InterpretedSyntax: Hashable, Sendable {
            /// Block and inline syntax.
            case full
            /// Inline syntax only; block syntax stays text.
            case inlineOnly
            /// Inline syntax only, with every space and line break kept.
            case inlineOnlyPreservingWhitespace
        }

        /// What parsing does with markdown it cannot interpret.
        public enum FailurePolicy: Hashable, Sendable {
            case throwError
            case returnPartiallyParsedIfPossible
        }

        /// Whether `^[text](attributes)` applies the attributes it names.
        public var allowsExtendedAttributes: Bool
        public var interpretedSyntax: InterpretedSyntax
        public var failurePolicy: FailurePolicy
        /// The document's BCP-47 language code, applied to its text as its
        /// `languageIdentifier`.
        public var languageCode: String?
        /// Whether each run of text carries a `markdownSourcePosition`.
        public var appliesSourcePositionAttributes: Bool

        public init(
            allowsExtendedAttributes: Bool = false, interpretedSyntax: InterpretedSyntax = .full,
            failurePolicy: FailurePolicy = .throwError, languageCode: String? = nil,
            appliesSourcePositionAttributes: Bool = false
        ) {
            self.allowsExtendedAttributes = allowsExtendedAttributes
            self.interpretedSyntax = interpretedSyntax
            self.failurePolicy = failurePolicy
            self.languageCode = languageCode
            self.appliesSourcePositionAttributes = appliesSourcePositionAttributes
        }
    }

    /// The text of markdown, with its structure and styles as attributes.
    public init(markdown: String, options: MarkdownParsingOptions = .init(), baseURL: URL? = nil) throws {
        var converter = MarkdownConverter(options: options, baseURL: baseURL)
        self = converter.convert(markdown)
    }

    /// The text of markdown, with attributes from a scope as well.
    public init<S: AttributeScope>(
        markdown: String, including scope: KeyPath<AttributeScopes, S.Type>,
        options: MarkdownParsingOptions = .init(), baseURL: URL? = nil
    ) throws {
        try self.init(markdown: markdown, options: options, baseURL: baseURL)
    }

    /// The text of markdown, with attributes from a scope as well.
    public init<S: AttributeScope>(
        markdown: String, including scope: S.Type,
        options: MarkdownParsingOptions = .init(), baseURL: URL? = nil
    ) throws {
        try self.init(markdown: markdown, options: options, baseURL: baseURL)
    }

    /// The text of markdown in UTF-8, with its structure and styles as attributes.
    public init(markdown: Data, options: MarkdownParsingOptions = .init(), baseURL: URL? = nil) throws {
        try self.init(markdown: String(decoding: markdown, as: UTF8.self), options: options, baseURL: baseURL)
    }

    /// The text of markdown in UTF-8, with attributes from a scope as well.
    public init<S: AttributeScope>(
        markdown: Data, including scope: KeyPath<AttributeScopes, S.Type>,
        options: MarkdownParsingOptions = .init(), baseURL: URL? = nil
    ) throws {
        try self.init(markdown: String(decoding: markdown, as: UTF8.self), options: options, baseURL: baseURL)
    }

    /// The text of markdown in UTF-8, with attributes from a scope as well.
    public init<S: AttributeScope>(
        markdown: Data, including scope: S.Type,
        options: MarkdownParsingOptions = .init(), baseURL: URL? = nil
    ) throws {
        try self.init(markdown: String(decoding: markdown, as: UTF8.self), options: options, baseURL: baseURL)
    }
}

/// Builds an attributed string from cmark's tree of a markdown document.
private struct MarkdownConverter {
    typealias Node = UnsafeMutablePointer<cmark_node>

    /// The text of a thematic break, which has none in the source. Apple's
    /// documentation does not say what it is; it is a run of its own, with
    /// no source position, and a line break is what it is taken to be here.
    static let thematicBreakText = "\n"

    let options: AttributedString.MarkdownParsingOptions
    let baseURL: URL?
    private var result = AttributedString()
    /// The blocks around the current node, outermost first.
    private var blocks: [PresentationIntent.IntentType] = []
    private var nextIdentity = 1
    private var inline: InlinePresentationIntent = []
    private var link: URL?
    private var imageURL: URL?
    /// Positions that replace cmark's, by node.
    private var correctedPositions: [Node: AttributedString.MarkdownSourcePosition] = [:]

    init(options: AttributedString.MarkdownParsingOptions, baseURL: URL?) {
        self.options = options
        self.baseURL = baseURL
    }

    mutating func convert(_ markdown: String) -> AttributedString {
        cmark_gfm_core_extensions_ensure_registered()
        // Source positions are always asked for: without them cmark loses
        // count of lines after a code span or link that spans lines.
        var parserOptions = CMARK_OPT_SOURCEPOS
        // cmark tests its preserving flag by a mask that includes the inline
        // one, so both inline modes keep whitespace; that is cmark's output,
        // and is kept.
        switch options.interpretedSyntax {
        case .full: break
        case .inlineOnly: parserOptions |= CMARK_OPT_INLINE_ONLY
        case .inlineOnlyPreservingWhitespace:
            // CMARK_OPT_PRESERVE_WHITESPACE, a macro Swift does not import.
            parserOptions |= CMARK_OPT_INLINE_ONLY | (1 << 19)
        }
        // cmark's allocator ends the process rather than return nothing.
        let parser = cmark_parser_new(parserOptions)!
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "autolink"] {
            if let extensionPointer = cmark_find_syntax_extension(name) {
                cmark_parser_attach_syntax_extension(parser, extensionPointer)
            }
        }
        var source = markdown
        source.withUTF8 { bytes in
            bytes.withMemoryRebound(to: CChar.self) { characters in
                if let base = characters.baseAddress { cmark_parser_feed(parser, base, characters.count) }
            }
        }
        guard let document = cmark_parser_finish(parser) else { return result }
        defer { cmark_node_free(document) }
        if options.appliesSourcePositionAttributes { correctAutolinkPositions(in: document) }
        visitChildren(of: document)
        return result
    }

    // MARK: Nodes

    private mutating func visitChildren(of node: Node) {
        var child = cmark_node_first_child(node)
        while let current = child {
            visit(current)
            child = cmark_node_next(current)
        }
    }

    private mutating func visit(_ node: Node) {
        switch cmark_node_get_type(node) {
        case CMARK_NODE_BLOCK_QUOTE:
            inBlock(.blockQuote) { $0.visitChildren(of: node) }
        case CMARK_NODE_LIST:
            visitList(node)
        case CMARK_NODE_CODE_BLOCK:
            let info = Self.string(cmark_node_get_fence_info(node))
            inBlock(.codeBlock(languageHint: info.isEmpty ? nil : info)) {
                $0.append(Self.string(cmark_node_get_literal(node)), at: node)
            }
        case CMARK_NODE_HTML_BLOCK:
            append(Self.string(cmark_node_get_literal(node)), style: .blockHTML, at: node)
        case CMARK_NODE_PARAGRAPH:
            inBlock(.paragraph) { $0.visitChildren(of: node) }
        case CMARK_NODE_HEADING:
            inBlock(.header(level: Int(cmark_node_get_heading_level(node)))) { $0.visitChildren(of: node) }
        case CMARK_NODE_THEMATIC_BREAK:
            inBlock(.thematicBreak) { $0.append(Self.thematicBreakText, at: nil) }
        case CMARK_NODE_TEXT:
            append(Self.string(cmark_node_get_literal(node)), at: node)
        case CMARK_NODE_SOFTBREAK:
            // A soft break reads as the space it is in HTML.
            append(" ", style: .softBreak, at: nil)
        case CMARK_NODE_LINEBREAK:
            append("\n", style: .lineBreak, at: nil)
        case CMARK_NODE_CODE:
            append(Self.string(cmark_node_get_literal(node)), style: .code, at: node)
        case CMARK_NODE_HTML_INLINE:
            append(Self.string(cmark_node_get_literal(node)), style: .inlineHTML, at: node)
        case CMARK_NODE_EMPH:
            styled(.emphasized) { $0.visitChildren(of: node) }
        case CMARK_NODE_STRONG:
            styled(.stronglyEmphasized) { $0.visitChildren(of: node) }
        case CMARK_NODE_LINK:
            let outer = link
            link = url(cmark_node_get_url(node)) ?? outer
            // A link around nothing but an image is that image, linked.
            if let image = cmark_node_first_child(node), cmark_node_next(image) == nil,
               cmark_node_get_type(image) == CMARK_NODE_IMAGE {
                visit(image)
            } else {
                appendJoinedText(of: node)
            }
            link = outer
        case CMARK_NODE_IMAGE:
            let outer = imageURL
            imageURL = url(cmark_node_get_url(node)) ?? outer
            // An image without a description is the character that stands
            // for an attachment.
            if !appendJoinedText(of: node) { append("\u{FFFC}", at: nil) }
            imageURL = outer
        case CMARK_NODE_ATTRIBUTE:
            // `^[text](attributes)`. Without extended attributes the text
            // reads as it is and the attributes are dropped.
            if options.allowsExtendedAttributes {
                unimplemented("AttributedString(markdown:) with allowsExtendedAttributes and ^[text](attributes)")
            }
            visitChildren(of: node)
        default:
            switch Self.string(cmark_node_get_type_string(node)) {
            case "table": visitTable(node)
            case "strikethrough": styled(.strikethrough) { $0.visitChildren(of: node) }
            default: visitChildren(of: node)
            }
        }
    }

    /// Appends the text of a link or an image as one run: what is in it shows
    /// its text alone, without its own styles, and its lines are joined. The
    /// run's position reaches from the first piece of text to the last.
    /// Returns whether there is any.
    @discardableResult
    private mutating func appendJoinedText(of node: Node) -> Bool {
        var text = "", pieces: [Node] = []
        func gather(_ parent: Node) {
            var child = cmark_node_first_child(parent)
            while let current = child {
                switch cmark_node_get_type(current) {
                case CMARK_NODE_TEXT, CMARK_NODE_CODE, CMARK_NODE_HTML_INLINE:
                    text += Self.string(cmark_node_get_literal(current))
                    pieces.append(current)
                default: gather(current)
                }
                child = cmark_node_next(current)
            }
        }
        gather(node)
        guard let first = pieces.first, let last = pieces.last, !text.isEmpty else { return false }
        var place = position(of: first)
        if first != last, let start = place, let end = position(of: last) {
            place = .init(startLine: start.startLine, startColumn: start.startColumn, endLine: end.endLine, endColumn: end.endColumn)
        }
        append(text, position: place)
        return true
    }

    private mutating func visitList(_ list: Node) {
        let ordered = cmark_node_get_list_type(list) == CMARK_ORDERED_LIST
        inBlock(ordered ? .orderedList : .unorderedList) { converter in
            var ordinal = ordered ? Int(cmark_node_get_list_start(list)) : 1
            var item = cmark_node_first_child(list)
            while let current = item {
                converter.inBlock(.listItem(ordinal: ordinal)) { $0.visitChildren(of: current) }
                ordinal += 1
                item = cmark_node_next(current)
            }
        }
    }

    private mutating func visitTable(_ table: Node) {
        let count = Int(cmark_gfm_extensions_get_table_columns(table))
        let alignments = cmark_gfm_extensions_get_table_alignments(table)
        let columns = (0..<count).map { index -> PresentationIntent.TableColumn in
            switch alignments?[index] ?? 0 {
            case UInt8(ascii: "c"): return .init(alignment: .center)
            case UInt8(ascii: "r"): return .init(alignment: .right)
            default: return .init(alignment: .left)
            }
        }
        inBlock(.table(columns: columns)) { converter in
            var rowIndex = 1
            var row = cmark_node_first_child(table)
            while let currentRow = row {
                let header = cmark_gfm_extensions_get_table_row_is_header(currentRow) != 0
                converter.inBlock(header ? .tableHeaderRow : .tableRow(rowIndex: rowIndex)) { converter in
                    var columnIndex = 0
                    var cell = cmark_node_first_child(currentRow)
                    while let currentCell = cell {
                        converter.inBlock(.tableCell(columnIndex: columnIndex)) { $0.visitChildren(of: currentCell) }
                        columnIndex += 1
                        cell = cmark_node_next(currentCell)
                    }
                }
                if !header { rowIndex += 1 }
                row = cmark_node_next(currentRow)
            }
        }
    }

    // MARK: Attributes

    private mutating func inBlock(_ kind: PresentationIntent.Kind, _ body: (inout MarkdownConverter) -> Void) {
        blocks.append(PresentationIntent.IntentType(kind: kind, identity: nextIdentity))
        nextIdentity += 1
        body(&self)
        blocks.removeLast()
    }

    private mutating func styled(_ style: InlinePresentationIntent, _ body: (inout MarkdownConverter) -> Void) {
        let outer = inline
        inline.formUnion(style)
        body(&self)
        inline = outer
    }

    /// Appends text with the attributes of where it is. A node cmark gives
    /// no position (one it made up, such as a break) gives the text none.
    private mutating func append(_ text: String, style: InlinePresentationIntent = [], at node: Node?) {
        append(text, style: style, position: node.flatMap { position(of: $0) })
    }

    private mutating func append(_ text: String, style: InlinePresentationIntent = [],
                                 position: AttributedString.MarkdownSourcePosition?) {
        guard !text.isEmpty else { return }
        var attributes = AttributeContainer()
        if !blocks.isEmpty {
            attributes.presentationIntent = PresentationIntent(types: blocks.reversed())
        }
        let inline = self.inline.union(style)
        if !inline.isEmpty { attributes.inlinePresentationIntent = inline }
        if let link { attributes.link = link }
        if let imageURL { attributes.imageURL = imageURL }
        if let languageCode = options.languageCode { attributes.languageIdentifier = languageCode }
        if options.appliesSourcePositionAttributes, let position {
            attributes.markdownSourcePosition = position
        }
        result.append(AttributedString(text, attributes: attributes))
    }

    // MARK: Source positions

    private func position(of node: Node) -> AttributedString.MarkdownSourcePosition? {
        correctedPositions[node] ?? Self.cmarkPosition(of: node)
    }

    /// The position cmark gives a node; none for a node it made without one.
    private static func cmarkPosition(of node: Node) -> AttributedString.MarkdownSourcePosition? {
        guard cmark_node_get_start_line(node) > 0 else { return nil }
        return AttributedString.MarkdownSourcePosition(
            startLine: Int(cmark_node_get_start_line(node)), startColumn: Int(cmark_node_get_start_column(node)),
            endLine: Int(cmark_node_get_end_line(node)), endColumn: Int(cmark_node_get_end_column(node)))
    }

    /// GitHub's autolink extension places what it links badly: a web address
    /// starts a column early and the text before it keeps the address's
    /// bytes, and a mail address and the text after it get no position at
    /// all while the text before keeps the whole span. Each linked address
    /// is its own text in the source, so its place follows from its length.
    private mutating func correctAutolinkPositions(in parent: Node) {
        var children: [Node] = []
        var child = cmark_node_first_child(parent)
        while let current = child {
            children.append(current)
            child = cmark_node_next(current)
        }
        // A web address: the link and its text share one position, whose
        // end is right.
        for link in children where cmark_node_get_type(link) == CMARK_NODE_LINK {
            guard let position = Self.cmarkPosition(of: link), position.startLine == position.endLine,
                  let text = Self.onlyText(in: link), Self.cmarkPosition(of: text) == position else { continue }
            let length = Self.string(cmark_node_get_literal(text)).utf8.count
            let corrected = AttributedString.MarkdownSourcePosition(
                startLine: position.startLine, startColumn: position.endColumn - length + 1,
                endLine: position.endLine, endColumn: position.endColumn)
            correctedPositions[link] = corrected
            correctedPositions[text] = corrected
        }
        // Mail addresses: text with a position, then links and text without,
        // whose texts together are the source of that position.
        var index = 0
        while index < children.count {
            let first = children[index]
            var next = index + 1
            guard cmark_node_get_type(first) == CMARK_NODE_TEXT, let span = Self.cmarkPosition(of: first),
                  span.startLine == span.endLine else {
                index = next
                continue
            }
            var pieces = [first]
            while next < children.count, Self.cmarkPosition(of: children[next]) == nil {
                let node = children[next]
                if cmark_node_get_type(node) == CMARK_NODE_TEXT {
                    pieces.append(node)
                } else if cmark_node_get_type(node) == CMARK_NODE_LINK, let text = Self.onlyText(in: node) {
                    pieces.append(text)
                } else {
                    break
                }
                next += 1
            }
            let lengths = pieces.map { Self.string(cmark_node_get_literal($0)).utf8.count }
            if pieces.count > 1, lengths.reduce(0, +) == span.endColumn - span.startColumn + 1 {
                var column = span.startColumn
                for (piece, length) in zip(pieces, lengths) {
                    let placed = AttributedString.MarkdownSourcePosition(
                        startLine: span.startLine, startColumn: column, endLine: span.startLine, endColumn: column + length - 1)
                    correctedPositions[piece] = placed
                    if let link = cmark_node_parent(piece), link != parent { correctedPositions[link] = placed }
                    column += length
                }
            }
            index = next
        }
        // Text that ends where the next node starts gave its last bytes away.
        for (text, following) in zip(children, children.dropFirst()) where cmark_node_get_type(text) == CMARK_NODE_TEXT {
            guard let before = position(of: text), let after = position(of: following),
                  before.endLine == after.startLine, before.endColumn >= after.startColumn,
                  after.startColumn > before.startColumn else { continue }
            correctedPositions[text] = AttributedString.MarkdownSourcePosition(
                startLine: before.startLine, startColumn: before.startColumn,
                endLine: before.endLine, endColumn: after.startColumn - 1)
        }
        for child in children { correctAutolinkPositions(in: child) }
    }

    /// The text of a link whose only content is text.
    private static func onlyText(in link: Node) -> Node? {
        guard let text = cmark_node_first_child(link), cmark_node_next(text) == nil,
              cmark_node_get_type(text) == CMARK_NODE_TEXT else { return nil }
        return text
    }

    private func url(_ string: UnsafePointer<CChar>?) -> URL? {
        URL(string: Self.string(string), relativeTo: baseURL)
    }

    private static func string(_ pointer: UnsafePointer<CChar>?) -> String {
        pointer.map { String(cString: $0) } ?? ""
    }
}
