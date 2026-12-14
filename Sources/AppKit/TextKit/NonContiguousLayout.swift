import ShimSupport

// Non-contiguous layout (`allowsNonContiguousLayout`).
//
// The text is cut into pieces of about `pieceLength` characters, each laid
// out by itself (`_NSTextLayoutBuilder.Part`) when something asks about its
// glyphs or the part of the container it takes, and not before. A piece ends
// where the paragraphs after it are in no block of its own: between
// paragraphs at the top level, after a block at the top level, or between
// two rows of a table at the top level as long as the piece, which is cut
// apart from the text around it (a row spanning into the next keeps them in
// one piece). Laid out by itself, a piece is laid out as it would be in the
// whole text, so the pieces laid out sit where they would.
//
// A piece not laid out takes the height its paragraphs are estimated at:
// each a line of its font for every so many characters of the width, the
// cells of a row one row, with the paragraph spacing; once the first piece
// is laid out, estimates are scaled by how far off its own was. A piece's
// place is below the pieces before it, laid out or estimated. A piece laid
// out takes what it differs from its estimate from the pieces not laid out
// below it, as far as the next piece laid out, and then from those above it,
// as far as the one before: so the pieces laid out, the text that shows
// among them, stay where they are, and the text's height with them. Only
// what the estimates cannot give moves the pieces after it, and the text
// views of the container resize with that at the end of the turn.
//
// A table cut into pieces is one block, from the top of its first piece to
// the bottom of its last: the content rectangle between where its first and
// last pieces put it (estimated by its insets in a piece not laid out), and
// its bounds as the table says around that.

/// A text laid out in pieces, as far as it has been.
final class _NSNonContiguousLayout {
    struct Piece {
        var part: _NSTextLayoutBuilder.Part
        /// Its characters.
        var range: NSRange
        /// Its estimated height, before scaling.
        var estimate: CGFloat
        /// What it gives to, or takes from, the pieces laid out around it.
        var adjustment: CGFloat = 0
        /// Its layout, its top at 0.
        var laidOut: _NSLaidOutText?
    }

    /// A table cut into pieces: the first and the last, and its text and last row.
    struct SplitTable {
        var table: NSTextTable
        var range: NSRange
        var first: Int
        var last: Int
        var lastRow: Int
    }

    /// About how many characters a piece holds.
    static let pieceLength = 4096

    let storage: NSAttributedString
    let container: NSTextContainer
    let width: CGFloat
    let padding: CGFloat
    let length: Int
    private let defaultFont: NSFont
    private let paragraphs: [_NSTextLayoutBuilder.Paragraph]
    private(set) var pieces: [Piece] = []
    private var splitTables: [ObjectIdentifier: SplitTable] = [:]
    /// Laid-out height over estimated height, from the first piece laid out.
    private var scale: CGFloat?
    private var cachedOrigins: [CGFloat]?
    private var cachedAssembly: _NSLaidOutText?

    init(storage: NSAttributedString, container: NSTextContainer, width: CGFloat, padding: CGFloat, defaultFont: NSFont) {
        self.storage = storage
        self.container = container
        self.width = width
        self.padding = padding
        self.defaultFont = defaultFont
        length = storage.length
        paragraphs = _NSTextLayoutBuilder.paragraphs(of: storage)
        cut()
    }

    // MARK: Cutting the text into pieces

    private func characters(_ indices: Range<Int>) -> Int {
        guard !indices.isEmpty else { return 0 }
        return NSMaxRange(paragraphs[indices.upperBound - 1].range) - paragraphs[indices.lowerBound].range.location
    }

    private func cell(_ index: Int) -> NSTextTableBlock? { paragraphs[index].blocks.first as? NSTextTableBlock }

    private func append(_ part: _NSTextLayoutBuilder.Part) {
        guard !part.paragraphs.isEmpty else { return }
        let first = paragraphs[part.paragraphs.lowerBound].range.location
        pieces.append(Piece(part: part, range: NSRange(location: first, length: characters(part.paragraphs)),
                            estimate: estimate(part.paragraphs), laidOut: nil))
    }

    private func cut() {
        let limit = Self.pieceLength
        var start = 0, index = 0
        while index < paragraphs.count {
            if let first = cell(index) {
                let table = first.table
                var end = index + 1
                while end < paragraphs.count, cell(end)?.table === table { end += 1 }
                if characters(index..<end) >= 2 * limit, Self.splits(table) {
                    append(.init(paragraphs: start..<index))
                    split(table, index..<end)
                    start = end
                }
                index = end
            } else if let block = paragraphs[index].blocks.first {
                index += 1
                while index < paragraphs.count, paragraphs[index].blocks.first === block { index += 1 }
            } else {
                index += 1
            }
            if characters(start..<index) >= limit {
                append(.init(paragraphs: start..<index))
                start = index
            }
        }
        append(.init(paragraphs: start..<paragraphs.count))
        if pieces.isEmpty {
            pieces.append(Piece(part: .init(paragraphs: 0..<paragraphs.count), range: NSRange(location: 0, length: length),
                                estimate: estimate(0..<paragraphs.count), laidOut: nil))
        }
        lineHeights = [:]
    }

    /// A table may be cut between rows unless its height is given, which
    /// its bounds take from all of its rows.
    private static func splits(_ table: NSTextTable) -> Bool {
        [.height, .minimumHeight, .maximumHeight].allSatisfy { table.value(for: $0) == 0 }
    }

    /// Cuts a table between rows, into pieces of at least `pieceLength`
    /// characters, the last too.
    private func split(_ table: NSTextTable, _ indices: Range<Int>) {
        let limit = Self.pieceLength
        let range = NSRange(location: paragraphs[indices.lowerBound].range.location, length: characters(indices))
        let firstPiece = pieces.count
        var start = indices.lowerBound, lastRow = -1
        for index in indices {
            guard let cell = cell(index) else { continue }
            if index > start, cell !== self.cell(index - 1), cell.startingRow > lastRow,
               characters(start..<index) >= limit, characters(index..<indices.upperBound) >= limit {
                append(.init(paragraphs: start..<index, resuming: resumption(table, range, at: start), endsInTable: true))
                start = index
            }
            lastRow = max(lastRow, cell.startingRow + max(1, cell.rowSpan) - 1)
        }
        append(.init(paragraphs: start..<indices.upperBound, resuming: resumption(table, range, at: start)))
        if pieces.count - firstPiece > 1 {
            splitTables[ObjectIdentifier(table)] = SplitTable(table: table, range: range, first: firstPiece,
                                                              last: pieces.count - 1, lastRow: lastRow)
        }
    }

    private func resumption(_ table: NSTextTable, _ range: NSRange, at index: Int) -> (table: NSTextTable, range: NSRange, row: Int)? {
        guard index > 0, paragraphs[index].range.location > range.location, let cell = cell(index) else { return nil }
        return (table, range, cell.startingRow)
    }

    // MARK: Estimates

    /// Line heights by font, while the text is cut, when its storage holds
    /// the fonts.
    private var lineHeights: [ObjectIdentifier: CGFloat] = [:]

    private func lineHeight(_ font: NSFont) -> CGFloat {
        let key = ObjectIdentifier(font)
        if let known = lineHeights[key] { return known }
        let metrics = CGContext.textLineMetrics(font.cgTextFont)
        let height = metrics.ascent + metrics.descent
        lineHeights[key] = height
        return height
    }

    /// The paragraphs' height, estimated: each a line of its font for every
    /// half an em of each character across the width it has, the cells of a
    /// row as high as its first, with the paragraph spacing.
    private func estimate(_ indices: Range<Int>) -> CGFloat {
        var height: CGFloat = 0
        for index in indices {
            let paragraph = paragraphs[index]
            var space = width.isFinite ? max(1, width - 2 * padding) : CGFloat.infinity
            if let cell = paragraph.blocks.last as? NSTextTableBlock {
                if index > 0, let previous = paragraphs[index - 1].blocks.last as? NSTextTableBlock,
                   previous.table === cell.table, previous.startingRow == cell.startingRow {
                    continue
                }
                space /= CGFloat(max(1, cell.table.numberOfColumns))
            }
            let font = paragraph.range.length > 0
                ? storage.attribute(.font, at: paragraph.range.location, effectiveRange: nil) as? NSFont ?? defaultFont
                : defaultFont
            let across = CGFloat(paragraph.range.length) * font.pointSize / 2
            let lines = space.isFinite ? max(1, (across / space).rounded(.up)) : 1
            let style = paragraph.style
            height += lines * lineHeight(font) + (lines - 1) * max(0, style.lineSpacing)
                + max(0, style.paragraphSpacingBefore) + max(0, style.paragraphSpacing)
        }
        return height
    }

    /// A piece's height: laid out, or estimated.
    private func height(_ index: Int) -> CGFloat {
        let piece = pieces[index]
        return piece.laidOut?.height ?? max(0, piece.estimate * (scale ?? 1) + piece.adjustment)
    }

    /// Where each piece's top is.
    var origins: [CGFloat] {
        if let known = cachedOrigins { return known }
        var origins: [CGFloat] = []
        origins.reserveCapacity(pieces.count)
        var y: CGFloat = 0
        for index in pieces.indices {
            origins.append(y)
            y += height(index)
        }
        cachedOrigins = origins
        return origins
    }

    /// Where the text ends: below the last piece.
    var totalHeight: CGFloat {
        guard let last = pieces.indices.last else { return 0 }
        return origins[last] + height(last)
    }

    // MARK: Laying pieces out

    /// The first character not laid out, or the end of the text when all is.
    var firstUnlaidCharacterIndex: Int {
        pieces.first { $0.laidOut == nil }?.range.location ?? length
    }

    /// The pieces holding the characters of a range; for an empty range,
    /// the piece holding its location, the last for the end of the text.
    func pieces(holding range: NSRange) -> ClosedRange<Int> {
        let first = piece(holding: range.location)
        let last = range.length > 0 ? piece(holding: NSMaxRange(range) - 1) : first
        return first...max(first, last)
    }

    private func piece(holding location: Int) -> Int {
        var low = 0, high = pieces.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if pieces[middle].range.location <= location { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// The pieces a rectangle's top and bottom lie between: the first or
    /// the last for one above or below the text.
    func pieces(overlapping rect: NSRect) -> ClosedRange<Int> {
        let origins = self.origins
        func index(at y: CGFloat) -> Int {
            var low = 0, high = pieces.count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if origins[middle] <= y { low = middle } else { high = middle - 1 }
            }
            return low
        }
        return index(at: rect.minY)...index(at: rect.maxY)
    }

    /// The outcome of laying pieces out.
    struct Outcome {
        /// Some piece was laid out.
        var laidOut = false
        /// The text's height changed, and pieces laid out may have moved.
        var moved = false
    }

    /// Lays out the pieces not laid out among `indices`.
    @discardableResult
    func layOut(_ indices: ClosedRange<Int>) -> Outcome {
        var outcome = Outcome()
        let total = totalHeight
        for index in indices where pieces[index].laidOut == nil {
            let estimated = height(index)
            var builder = _NSTextLayoutBuilder(storage: storage, container: container, width: width, padding: padding,
                                               defaultFont: defaultFont, paragraphs: paragraphs)
            let laidOut = builder.build(pieces[index].part)
            let first = !pieces.contains { $0.laidOut != nil }
            pieces[index].laidOut = laidOut
            if first, pieces[index].estimate > 0, laidOut.height > 0 {
                scale = laidOut.height / pieces[index].estimate
            } else {
                absorb(laidOut.height - estimated, around: index)
            }
            cachedOrigins = nil
            outcome.laidOut = true
        }
        if outcome.laidOut {
            cachedAssembly = nil
            outcome.moved = abs(totalHeight - total) > 1e-6
        }
        return outcome
    }

    /// Takes `difference` from the heights of the pieces not laid out below
    /// a piece just laid out, as far as the next piece laid out, nearest
    /// first, and then from those above it, as far as the one before: none
    /// goes below nothing.
    private func absorb(_ difference: CGFloat, around index: Int) {
        var remaining = difference
        let next = pieces.indices[(index + 1)...].first { pieces[$0].laidOut != nil } ?? pieces.count
        let previous = pieces.indices[..<index].last { pieces[$0].laidOut != nil } ?? -1
        for other in Array((index + 1)..<next) + Array(((previous + 1)..<index).reversed()) {
            guard abs(remaining) > 1e-9 else { break }
            let taken = remaining > 0 ? min(remaining, height(other)) : remaining
            pieces[other].adjustment -= taken
            remaining -= taken
        }
    }

    /// Lays out the pieces a rectangle overlaps, again as long as laying
    /// them out moves others into it.
    @discardableResult
    func layOut(overlapping rect: NSRect) -> Outcome {
        var outcome = Outcome()
        for _ in pieces.indices {
            let step = layOut(pieces(overlapping: rect))
            guard step.laidOut else { break }
            outcome.laidOut = true
            outcome.moved = outcome.moved || step.moved
        }
        return outcome
    }

    /// Every piece; there is one at least.
    var all: ClosedRange<Int> { 0...(pieces.count - 1) }

    // MARK: The pieces laid out, together

    /// The pieces laid out so far, each moved to its place, with a table
    /// cut into pieces as one block. Their glyphs are the only ones it has.
    var assembled: _NSLaidOutText {
        if let known = cachedAssembly { return known }
        let origins = self.origins
        let result = _NSLaidOutText()
        var placedTables = Set<ObjectIdentifier>()
        for (index, piece) in pieces.enumerated() {
            guard let part = piece.laidOut else { continue }
            let dy = origins[index]
            let paragraphBase = result.paragraphs.count
            result.paragraphs.append(contentsOf: part.paragraphs)
            for var fragment in part.fragments {
                fragment.rect.origin.y += dy
                fragment.usedRect.origin.y += dy
                fragment.textTop += dy
                fragment.paragraph += paragraphBase
                result.fragments.append(fragment)
            }
            for var block in part.blocks {
                let id = ObjectIdentifier(block.block)
                if block.depth == 0, let split = splitTables[id], split.table === block.block, split.range == block.range {
                    guard placedTables.insert(id).inserted else { continue }
                    let frame = tableFrame(split, origins: origins, across: block)
                    block.layoutRect = frame.layout
                    block.boundsRect = frame.bounds
                } else {
                    block.layoutRect.origin.y += dy
                    block.boundsRect.origin.y += dy
                }
                result.blocks.append(block)
            }
            if let extra = part.extraFragment {
                result.extraFragment = (extra.rect.offsetBy(dx: 0, dy: dy), extra.usedRect.offsetBy(dx: 0, dy: dy))
            }
            result.lastRows.append(contentsOf: part.lastRows.filter { splitTables[$0.table]?.range != $0.range })
        }
        result.lastRows.append(contentsOf: splitTables.values.map { (ObjectIdentifier($0.table), $0.range, $0.lastRow) })
        result.usedRect = usedRect
        result.height = totalHeight
        cachedAssembly = result
        return result
    }

    /// A table cut into pieces: its content from where its first piece puts
    /// it to where its last does, and its bounds around that. `sample` is
    /// its block in a piece laid out, which gives its left and width.
    private func tableFrame(_ split: SplitTable, origins: [CGFloat],
                            across sample: _NSLaidOutText.Block) -> (layout: NSRect, bounds: NSRect) {
        let table = split.table
        let enclosing = NSRect(x: 0, y: 0, width: width, height: CGFloat.greatestFiniteMagnitude)
        func own(_ piece: Int) -> _NSLaidOutText.Block? {
            pieces[piece].laidOut?.blocks.first { $0.depth == 0 && $0.block === table }
        }
        let top = own(split.first).map { origins[split.first] + $0.layoutRect.minY }
            ?? origins[split.first] + table._inset(.minY, of: width)
        let bottom = own(split.last).map { origins[split.last] + $0.layoutRect.maxY }
            ?? origins[split.last] + height(split.last) - table._inset(.maxY, of: width)
        let layout = NSRect(x: sample.layoutRect.minX, y: top, width: sample.layoutRect.width, height: max(0, bottom - top))
        let bounds = table.boundsRect(forContentRect: layout, in: enclosing, textContainer: container,
                                      characterRange: split.range)
        return (layout, bounds)
    }

    /// The rectangle the text takes: what the pieces laid out take, and as
    /// high as the estimates of the others reach.
    var usedRect: NSRect {
        let origins = self.origins
        var minX = CGFloat.infinity, maxX = -CGFloat.infinity
        var minY = CGFloat.infinity, maxY = -CGFloat.infinity
        for (index, piece) in pieces.enumerated() {
            if let part = piece.laidOut {
                guard !part.fragments.isEmpty || !part.blocks.isEmpty else { continue }
                let used = part.usedRect.offsetBy(dx: 0, dy: origins[index])
                minX = min(minX, used.minX)
                maxX = max(maxX, used.maxX)
                minY = min(minY, used.minY)
                maxY = max(maxY, used.maxY)
            } else {
                minY = min(minY, origins[index])
                maxY = max(maxY, origins[index] + height(index))
            }
        }
        guard minY.isFinite else { return .zero }
        if !minX.isFinite { minX = 0; maxX = 0 }
        return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// A table's last row, for the table around `location`.
    func lastRow(of table: NSTextTable, at location: Int) -> Int? {
        let id = ObjectIdentifier(table)
        if let split = splitTables[id], NSLocationInRange(location, split.range) { return split.lastRow }
        for piece in pieces {
            guard let part = piece.laidOut else { continue }
            if let row = part.lastRows.first(where: { $0.table == id && NSLocationInRange(location, $0.range) })?.row {
                return row
            }
        }
        return nil
    }
}
