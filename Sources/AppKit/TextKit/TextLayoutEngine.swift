import ShimSupport

// The layout of a text storage in a text container (TextKit 1), in the
// container's coordinates: origin at its top-left corner, y downward.
//
// The text is laid out a paragraph at a time. Each paragraph's lines come
// from Core Graphics's text engine (`CGContext.layoutParagraph`), which
// breaks them as the platform's text elements break theirs, at the width the
// paragraph's style leaves: the container's (or its innermost text block's
// layout rectangle's) less the line fragment padding at each end, less the
// head and tail indents, the first line from its own indent; in a paragraph
// that runs from right to left, from the right edge. A line's fragment
// spans that rectangle; its height is the line's, from the fonts on it in
// whole points (`lineBox`; with the style's line height multiple, minimum
// and maximum), plus the paragraph spacing before the paragraph's first
// line, and after every line but the text's last, the line spacing and,
// after a paragraph's last line, the paragraph spacing. The used rectangle
// is where the line's text is, with the padding at each end, as high as the
// line and its line spacing. Blocks and tables are placed as
// TextBlocks.swift describes.

/// A text storage laid out.
final class _NSLaidOutText {
    struct Fragment {
        /// Glyphs and characters are the same.
        var range: NSRange
        var rect: NSRect
        var usedRect: NSRect
        /// The baseline's distance below `rect.minY`.
        var baseline: CGFloat
        var paragraph: Int
        /// The line's index in its paragraph's layout.
        var line: Int
        /// The top of the line's text, below the paragraph spacing.
        var textTop: CGFloat
        var lineHeight: CGFloat
    }

    struct Paragraph {
        var range: NSRange
        var text: CGTextParagraph
        /// The x of the paragraph's space, where tab stops and indents start.
        var left: CGFloat
    }

    struct Block {
        var block: NSTextBlock
        var range: NSRange
        var layoutRect: NSRect
        var boundsRect: NSRect
        var depth: Int
    }

    var fragments: [Fragment] = []
    var paragraphs: [Paragraph] = []
    /// In the order they are drawn: a block before the blocks inside it.
    var blocks: [Block] = []
    var extraFragment: (rect: NSRect, usedRect: NSRect)?
    var usedRect = NSRect.zero
    /// Where text after this text starts: below its last line or block.
    var height: CGFloat = 0
    /// Each table's last row, by the table and the start of its text.
    var lastRows: [(table: ObjectIdentifier, range: NSRange, row: Int)] = []

    /// The index of the fragment holding a glyph; the last for one past the end.
    func fragmentIndex(containing glyph: Int) -> Int? {
        guard !fragments.isEmpty else { return nil }
        var low = 0, high = fragments.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if fragments[middle].range.location <= glyph { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// The fragment nearest a point: the one it is in, or else the nearest
    /// above or below it, and along that line the nearest across.
    func fragmentIndex(nearest point: NSPoint) -> Int? {
        var best: (index: Int, dy: CGFloat, dx: CGFloat)?
        for (index, fragment) in fragments.enumerated() {
            let rect = fragment.rect
            let dy = point.y < rect.minY ? rect.minY - point.y : (point.y >= rect.maxY ? point.y - rect.maxY + 1e-6 : 0)
            let dx = point.x < rect.minX ? rect.minX - point.x : (point.x > rect.maxX ? point.x - rect.maxX : 0)
            if let current = best, (current.dy, current.dx) <= (dy, dx) { continue }
            best = (index, dy, dx)
        }
        return best?.index
    }

    /// The x of the caret before a glyph, in the container.
    func caretX(_ glyph: Int, in fragment: Fragment) -> CGFloat {
        let paragraph = paragraphs[fragment.paragraph]
        return paragraph.left + paragraph.text.caretOffset(at: glyph - paragraph.range.location)
    }

    /// The x of a glyph's left edge, in the container.
    func glyphX(_ glyph: Int, in fragment: Fragment) -> CGFloat {
        let paragraph = paragraphs[fragment.paragraph]
        return paragraph.left + paragraph.text.glyphOffset(at: glyph - paragraph.range.location)
    }

    /// Where a fragment's text ends, in the container: on its left in a
    /// paragraph that runs from right to left.
    func endX(of fragment: Fragment) -> CGFloat {
        let paragraph = paragraphs[fragment.paragraph]
        return paragraph.left + paragraph.text.endOffset(of: fragment.line)
    }

    /// Where the glyph before `glyph` ends, in the container: after a wrapped
    /// line's last one, whose caret is at the start of the next line, the end
    /// of the line.
    func trailingX(_ glyph: Int, in fragment: Fragment) -> CGFloat {
        glyph == NSMaxRange(fragment.range) ? endX(of: fragment) : caretX(glyph, in: fragment)
    }

    /// Where glyphs of a fragment show across it, in the container, from
    /// left to right: in one place, unless its paragraph holds text that
    /// runs from right to left.
    func stretches(of range: NSRange, in fragment: Fragment) -> [(left: CGFloat, right: CGFloat)] {
        let paragraph = paragraphs[fragment.paragraph]
        guard paragraph.text.isBidirectional else {
            let atEnd = NSMaxRange(range) >= NSMaxRange(fragment.range)
            return [(caretX(range.location, in: fragment), atEnd ? endX(of: fragment) : caretX(NSMaxRange(range), in: fragment))]
        }
        let start = range.location - paragraph.range.location
        return paragraph.text.stretches(of: start..<(start + range.length), line: fragment.line).map {
            (paragraph.left + $0.left, paragraph.left + $0.right)
        }
    }
}

/// Lays a text storage out in a container: all of it, or a run of its
/// paragraphs by itself (NonContiguousLayout.swift), as if the text before
/// them ended at the top of the container.
struct _NSTextLayoutBuilder {
    struct Paragraph {
        var range: NSRange
        var style: NSParagraphStyle
        var blocks: [NSTextBlock]
    }

    /// A run of paragraphs laid out by itself. It starts after a paragraph
    /// that is in no block it is in, or between two rows of a table at the
    /// top level (`resuming`, the table, its text and the row); and it ends
    /// before a paragraph in no block of its own, or between two rows of
    /// its last table (`endsInTable`).
    struct Part {
        var paragraphs: Range<Int>
        var resuming: (table: NSTextTable, range: NSRange, row: Int)?
        var endsInTable = false
    }

    /// The text's paragraphs, each with its style and blocks.
    static func paragraphs(of storage: NSAttributedString) -> [Paragraph] {
        storage._paragraphRanges.map { range in
            let style = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
                ?? .default
            return Paragraph(range: range, style: style, blocks: style.textBlocks)
        }
    }

    final class OpenBlock {
        let block: NSTextBlock
        let range: NSRange
        let enclosing: NSRect
        var content: NSRect
        let frame: Int
        let depth: Int

        init(block: NSTextBlock, range: NSRange, enclosing: NSRect, content: NSRect, frame: Int, depth: Int) {
            self.block = block
            self.range = range
            self.enclosing = enclosing
            self.content = content
            self.frame = frame
            self.depth = depth
        }
    }

    final class TableRun {
        let table: NSTextTable
        let range: NSRange
        let enclosing: NSRect
        let frame: Int
        let top: CGFloat
        var row: Int
        var rowTop: CGFloat
        var lastRow: Int
        /// The top edge of each row's cells: its first cell's.
        var tops: [Int: CGFloat] = [:]
        /// The bottom of the cells that end in each row.
        var bottoms: [Int: CGFloat] = [:]
        /// Cells whose row has not ended: their frame, last row, and the
        /// bottom of their own text.
        var cells: [(frame: Int, lastRow: Int, bottom: CGFloat)] = []

        init(table: NSTextTable, range: NSRange, enclosing: NSRect, frame: Int, top: CGFloat, row: Int) {
            self.table = table
            self.range = range
            self.enclosing = enclosing
            self.frame = frame
            self.top = top
            self.row = row
            rowTop = top
            lastRow = row
        }
    }

    let storage: NSAttributedString
    let container: NSTextContainer
    /// The container's width, infinite for one as wide as can be.
    let width: CGFloat
    let padding: CGFloat
    /// The font of text with none: AppKit's default, Helvetica 12, for
    /// which the system font stands in.
    let defaultFont: NSFont

    private var result = _NSLaidOutText()
    /// All of the text's paragraphs, whatever part of them is laid out.
    private let paragraphs: [Paragraph]
    private var y: CGFloat = 0
    private var open: [OpenBlock] = []
    private var tables: [Int: TableRun] = [:]

    init(storage: NSAttributedString, container: NSTextContainer, width: CGFloat, padding: CGFloat, defaultFont: NSFont,
         paragraphs: [Paragraph]? = nil) {
        self.storage = storage
        self.container = container
        self.width = width
        self.padding = padding
        self.defaultFont = defaultFont
        self.paragraphs = paragraphs ?? Self.paragraphs(of: storage)
    }

    /// The whole text laid out.
    mutating func build() -> _NSLaidOutText {
        build(Part(paragraphs: paragraphs.indices))
    }

    /// A part of the text laid out, its top at the container's: the extra
    /// line fragment is the last part's.
    mutating func build(_ part: Part) -> _NSLaidOutText {
        if let resuming = part.resuming {
            result.blocks.append(_NSLaidOutText.Block(block: resuming.table, range: resuming.range, layoutRect: .zero,
                                                      boundsRect: .zero, depth: 0))
            tables[0] = TableRun(table: resuming.table, range: resuming.range, enclosing: containerRect,
                                 frame: result.blocks.count - 1, top: 0, row: resuming.row)
        }
        for index in part.paragraphs { place(index) }
        while !open.isEmpty { closeBlock() }
        if part.endsInTable, let run = tables.removeValue(forKey: 0) {
            finishRows(of: run, through: max(run.row, run.lastRow))
            frameTable(run)
            y = run.rowTop
        }
        for depth in tables.keys.sorted(by: >) { finishTable(at: depth) }
        if part.paragraphs.upperBound == paragraphs.count { extraFragment() }
        var used: NSRect?
        for fragment in result.fragments { used = used.map { $0.union(fragment.usedRect) } ?? fragment.usedRect }
        for block in result.blocks { used = used.map { $0.union(block.boundsRect) } ?? block.boundsRect }
        result.usedRect = used ?? .zero
        result.height = y
        return result
    }

    private var containerRect: NSRect {
        NSRect(x: 0, y: 0, width: width, height: CGFloat.greatestFiniteMagnitude)
    }

    // MARK: Blocks

    /// Whether two paragraphs' blocks are the same objects up to `level`.
    private func sameBlocks(_ a: [NSTextBlock], _ b: [NSTextBlock], through level: Int) -> Bool {
        a.count > level && b.count > level && zip(a[...level], b[...level]).allSatisfy { $0 === $1 }
    }

    /// The paragraphs from `index` on that are in its block at `level`.
    private func blockRange(_ index: Int, level: Int) -> NSRange {
        let blocks = paragraphs[index].blocks
        var last = index
        while last + 1 < paragraphs.count, sameBlocks(paragraphs[last + 1].blocks, blocks, through: level) { last += 1 }
        return NSRange(location: paragraphs[index].range.location,
                       length: NSMaxRange(paragraphs[last].range) - paragraphs[index].range.location)
    }

    /// The paragraphs from `index` on that are in cells of `table` at `level`.
    private func tableRange(_ index: Int, level: Int, table: NSTextTable) -> NSRange {
        let blocks = paragraphs[index].blocks
        var last = index
        while last + 1 < paragraphs.count {
            let next = paragraphs[last + 1].blocks
            guard next.count > level, level == 0 || sameBlocks(next, blocks, through: level - 1),
                  (next[level] as? NSTextTableBlock)?.table === table else { break }
            last += 1
        }
        return NSRange(location: paragraphs[index].range.location,
                       length: NSMaxRange(paragraphs[last].range) - paragraphs[index].range.location)
    }

    private mutating func place(_ index: Int) {
        let blocks = paragraphs[index].blocks
        var common = 0
        while common < open.count, common < blocks.count, open[common].block === blocks[common] { common += 1 }
        while open.count > common { closeBlock() }
        for depth in tables.keys.sorted(by: >) where depth >= common {
            if depth == common, blocks.count > common, let cell = blocks[common] as? NSTextTableBlock,
               cell.table === tables[depth]?.table {
                continue
            }
            finishTable(at: depth)
        }
        for depth in common..<blocks.count { openBlock(blocks[depth], depth: depth, paragraph: index) }
        layOut(index)
    }

    private mutating func openBlock(_ block: NSTextBlock, depth: Int, paragraph index: Int) {
        let enclosing = depth == 0 ? containerRect : open[depth - 1].content
        let range = blockRange(index, level: depth)
        var start = NSPoint(x: enclosing.minX, y: y)
        if let cell = block as? NSTextTableBlock {
            let run = tableRun(for: cell, depth: depth, paragraph: index, enclosing: enclosing)
            if cell.startingRow > run.row { finishRows(of: run, through: cell.startingRow - 1) }
            run.row = max(run.row, cell.startingRow)
            run.lastRow = max(run.lastRow, cell.startingRow + max(1, cell.rowSpan) - 1)
            start.y = run.rowTop
        }
        var content = block.rectForLayout(at: start, in: enclosing, textContainer: container, characterRange: range)
        if let cell = block as? NSTextTableBlock, let run = tables[depth] {
            // Wherever a subclass puts a row's first cell, the others line up with it.
            let top = cell.boundsRect(forContentRect: NSRect(x: content.minX, y: content.minY, width: content.width, height: 0),
                                      in: enclosing, textContainer: container, characterRange: range).minY
            if let first = run.tops[cell.startingRow] {
                content.origin.y += first - top
            } else {
                run.tops[cell.startingRow] = top
            }
        }
        y = content.minY
        result.blocks.append(_NSLaidOutText.Block(block: block, range: range, layoutRect: content, boundsRect: content,
                                                  depth: depth))
        open.append(OpenBlock(block: block, range: range, enclosing: enclosing, content: content,
                              frame: result.blocks.count - 1, depth: depth))
    }

    private mutating func closeBlock() {
        let block = open.removeLast()
        var content = block.content
        content.size.height = max(0, y - content.minY)
        let bounds = block.block.boundsRect(forContentRect: content, in: block.enclosing, textContainer: container,
                                            characterRange: block.range)
        result.blocks[block.frame].layoutRect = content
        result.blocks[block.frame].boundsRect = bounds
        if let cell = block.block as? NSTextTableBlock, let run = tables[block.depth], run.table === cell.table {
            let last = cell.startingRow + max(1, cell.rowSpan) - 1
            run.bottoms[last] = max(run.bottoms[last] ?? run.rowTop, bounds.maxY)
            run.cells.append((block.frame, last, bounds.maxY))
        }
        y = bounds.maxY
    }

    /// The table a cell is in at `depth`, begun if it is the table's first.
    private mutating func tableRun(for cell: NSTextTableBlock, depth: Int, paragraph index: Int,
                                   enclosing: NSRect) -> TableRun {
        if let run = tables[depth], run.table === cell.table { return run }
        if tables[depth] != nil { finishTable(at: depth) }
        let table = cell.table
        let range = tableRange(index, level: depth, table: table)
        let top = y + table._inset(.minY, of: enclosing.width)
        result.blocks.append(_NSLaidOutText.Block(block: table, range: range, layoutRect: .zero, boundsRect: .zero,
                                                  depth: depth))
        let run = TableRun(table: table, range: range, enclosing: enclosing, frame: result.blocks.count - 1, top: top,
                           row: cell.startingRow)
        tables[depth] = run
        return run
    }

    /// Ends the rows of a table up to `last`: each is as high as its
    /// tallest cell, and the cells that end in it stretch to its bottom.
    private mutating func finishRows(of run: TableRun, through last: Int) {
        while run.row <= last {
            let bottom = max(run.rowTop, run.bottoms[run.row] ?? run.rowTop)
            for cell in run.cells where cell.lastRow == run.row {
                stretch(cell: cell.frame, to: bottom, from: cell.bottom)
            }
            run.cells.removeAll { $0.lastRow == run.row }
            run.rowTop = bottom
            run.row += 1
        }
        y = run.rowTop
    }

    /// Makes a cell's frame reach `bottom`, and moves its text down as its
    /// vertical alignment says.
    private mutating func stretch(cell frame: Int, to bottom: CGFloat, from natural: CGFloat) {
        let extra = bottom - natural
        guard extra > 0 else { return }
        result.blocks[frame].boundsRect.size.height += extra
        let block = result.blocks[frame]
        let shift: CGFloat
        switch block.block.verticalAlignment {
        case .middleAlignment: shift = extra / 2
        case .bottomAlignment: shift = extra
        case .topAlignment, .baselineAlignment: shift = 0
        }
        guard shift > 0 else { return }
        result.blocks[frame].layoutRect.origin.y += shift
        for index in result.fragments.indices where NSLocationInRange(result.fragments[index].range.location, block.range) {
            result.fragments[index].rect.origin.y += shift
            result.fragments[index].usedRect.origin.y += shift
            result.fragments[index].textTop += shift
        }
        for index in result.blocks.indices where result.blocks[index].depth > block.depth
            && NSLocationInRange(result.blocks[index].range.location, block.range) {
            result.blocks[index].layoutRect.origin.y += shift
            result.blocks[index].boundsRect.origin.y += shift
        }
    }

    private mutating func finishTable(at depth: Int) {
        guard let run = tables.removeValue(forKey: depth) else { return }
        finishRows(of: run, through: max(run.row, run.lastRow))
        let bounds = frameTable(run)
        result.lastRows.append((ObjectIdentifier(run.table), run.range, run.lastRow))
        y = bounds.maxY
    }

    /// Frames the table around its rows laid out so far, and returns its
    /// bounds.
    @discardableResult
    private mutating func frameTable(_ run: TableRun) -> NSRect {
        let table = run.table
        var content = table.rectForLayout(at: NSPoint(x: run.enclosing.minX, y: run.top - table._inset(.minY, of: run.enclosing.width)),
                                          in: run.enclosing, textContainer: container, characterRange: run.range)
        content.origin.y = run.top
        content.size.height = max(0, run.rowTop - run.top)
        let bounds = table.boundsRect(forContentRect: content, in: run.enclosing, textContainer: container,
                                      characterRange: run.range)
        result.blocks[run.frame].layoutRect = content
        result.blocks[run.frame].boundsRect = bounds
        return bounds
    }

    // MARK: Lines

    /// The paragraph's style as Core Graphics lays a paragraph out, in a
    /// space `space` wide.
    static func options(_ style: NSParagraphStyle, space: CGFloat) -> CGTextParagraphOptions {
        let alignment: CGTextParagraphOptions.Alignment
        switch style.alignment {
        case .left: alignment = .left
        case .center: alignment = .center
        case .right: alignment = .right
        case .natural, .justified: alignment = .natural
        }
        let direction: CGTextParagraphOptions.Direction
        switch style.baseWritingDirection {
        case .leftToRight: direction = .leftToRight
        case .rightToLeft: direction = .rightToLeft
        case .natural: direction = .natural
        }
        let tail = style.tailIndent
        let end = tail > 0 ? tail : space + tail
        let tabs = style.tabStops.map { tab -> CGTextTab in
            switch tab.alignment {
            case .right: return CGTextTab(location: tab.location, alignment: .right)
            case .center: return CGTextTab(location: tab.location, alignment: .center)
            case .left, .natural, .justified: return CGTextTab(location: tab.location, alignment: .left)
            }
        }
        return CGTextParagraphOptions(alignment: alignment, direction: direction, width: space,
                                      lineSpacing: max(0, style.lineSpacing),
                                      firstLineStart: style.firstLineHeadIndent, lineStart: style.headIndent,
                                      lineEnd: max(style.headIndent, style.firstLineHeadIndent, end), tabStops: tabs,
                                      defaultTabInterval: style.defaultTabInterval)
    }

    /// A paragraph's text as runs of one font and spacing.
    static func runs(of storage: NSAttributedString, _ range: NSRange, defaultFont: NSFont) -> [CGTextRun] {
        var runs: [CGTextRun] = []
        let black = CGColor(gray: 0, alpha: 1)
        storage.enumerateAttributes(in: range, options: []) { attributes, range, _ in
            let font = attributes[.font] as? NSFont ?? defaultFont
            var tracking: CGFloat = 0
            if let kern = attributes[.kern] as? NSNumber { tracking = CGFloat(kern.doubleValue) }
            if let value = attributes[.tracking] as? NSNumber { tracking = CGFloat(value.doubleValue) }
            runs.append(CGTextRun(storage.attributedSubstring(from: range).string, font: font.cgTextFont, color: black,
                                  tracking: tracking))
        }
        return runs
    }

    /// Whether nothing comes after the paragraph: it is the last and the
    /// text does not end with a line break.
    private func isLast(_ index: Int) -> Bool {
        guard index == paragraphs.count - 1 else { return false }
        return !endsWithLineBreak
    }

    private var endsWithLineBreak: Bool {
        let text = storage.string as NSString
        guard text.length > 0 else { return true }
        let last = text.character(at: text.length - 1)
        return last == 0x0A || last == 0x0D || last == 0x2029
    }

    private mutating func layOut(_ index: Int) {
        let paragraph = paragraphs[index]
        let style = paragraph.style
        let rect = open.last?.content ?? containerRect
        let unbounded = !(rect.width < CGFloat.greatestFiniteMagnitude / 2)
        let left = rect.minX + padding
        let space = unbounded ? CGFloat.infinity : max(0, rect.width - 2 * padding)
        let laidOut = CGContext.layoutParagraph(Self.runs(of: storage, paragraph.range, defaultFont: defaultFont),
                                                options: Self.options(style, space: space))
        result.paragraphs.append(_NSLaidOutText.Paragraph(range: paragraph.range, text: laidOut, left: left))
        let paragraphIndex = result.paragraphs.count - 1
        let last = isLast(index)
        for (number, line) in laidOut.lines.enumerated() {
            var (height, ascent) = Self.lineBox(ascent: line.ascent, descent: line.descent)
            let descent = height - ascent
            if style.lineHeightMultiple > 0 {
                let multiplied = height * style.lineHeightMultiple
                ascent += multiplied - height
                height = multiplied
            }
            if style.minimumLineHeight > 0, height < style.minimumLineHeight {
                ascent += style.minimumLineHeight - height
                height = style.minimumLineHeight
            }
            if style.maximumLineHeight > 0, height > style.maximumLineHeight {
                height = style.maximumLineHeight
                ascent = height - descent
            }
            let isFirst = number == 0, isFinal = number == laidOut.lines.count - 1
            let before = isFirst ? max(0, style.paragraphSpacingBefore) : 0
            let textsLast = last && isFinal
            let spacing = textsLast ? 0 : max(0, style.lineSpacing)
            let after = spacing + (isFinal && !textsLast ? max(0, style.paragraphSpacing) : 0)
            let start = left + line.x
            var used = NSRect(x: start - padding, y: y + before, width: line.width + 2 * padding, height: height + spacing)
            if line.range.isEmpty { used.size.width = 2 * padding }
            let fragmentWidth = unbounded ? max(used.maxX, rect.minX) - rect.minX : rect.width
            let fragment = NSRect(x: rect.minX, y: y, width: fragmentWidth, height: before + height + after)
            result.fragments.append(_NSLaidOutText.Fragment(
                range: NSRange(location: paragraph.range.location + line.range.lowerBound, length: line.range.count),
                rect: fragment, usedRect: used, baseline: before + ascent, paragraph: paragraphIndex, line: number,
                textTop: y + before, lineHeight: height))
            y += fragment.height
        }
    }

    /// The height of a line whose fonts reach `ascent` above the baseline and
    /// `descent` below, and the baseline's distance below its top. AppKit's
    /// typesetter gives each a whole number of points, so that lines keep to
    /// pixels: here each is the next one up, so the fonts always fit.
    static func lineBox(ascent: CGFloat, descent: CGFloat) -> (height: CGFloat, baseline: CGFloat) {
        // Less what is only rounding in the sums.
        let above = (ascent - 1e-4).rounded(.up), below = (descent - 1e-4).rounded(.up)
        return (above + below, above)
    }

    static func lineBox(_ font: NSFont) -> (height: CGFloat, baseline: CGFloat) {
        let metrics = CGContext.textLineMetrics(font.cgTextFont)
        return lineBox(ascent: metrics.ascent, descent: metrics.descent)
    }

    /// The empty line after a text that ends with a line break, or of an
    /// empty text, in the font at the text's end.
    private mutating func extraFragment() {
        guard endsWithLineBreak else { return }
        let font = storage.length > 0
            ? storage.attribute(.font, at: storage.length - 1, effectiveRange: nil) as? NSFont ?? defaultFont
            : defaultFont
        let height = Self.lineBox(font).height
        let style = storage.length > 0
            ? storage.attribute(.paragraphStyle, at: storage.length - 1, effectiveRange: nil) as? NSParagraphStyle ?? .default
            : NSParagraphStyle.default
        let unbounded = !(width < CGFloat.greatestFiniteMagnitude / 2)
        let indent = style.firstLineHeadIndent
        let rect = NSRect(x: 0, y: y, width: unbounded ? indent + 2 * padding : width, height: height)
        let start = style.baseWritingDirection == .rightToLeft && !unbounded ? width - indent - 2 * padding : indent
        result.extraFragment = (rect, NSRect(x: start, y: y, width: 2 * padding, height: height))
    }
}
