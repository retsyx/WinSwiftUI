import ShimSupport

// Text blocks and tables (TextKit 1).
//
// A paragraph whose style lists text blocks is laid out inside them, the
// outermost first. Consecutive paragraphs that list the same block object at
// the same place are one block. The layout manager asks each block where its
// text goes (`rectForLayout(at:in:textContainer:characterRange:)`), lays the
// paragraphs out there, and asks it what its whole rectangle is once their
// height is known (`boundsRect(forContentRect:in:textContainer:characterRange:)`);
// the text after the block starts below that. A table's cells are blocks
// that defer both questions to their table, which places them in columns;
// the cells of a row sit side by side, and a row is as high as its tallest
// cell. Every one of these methods is called through the class, so a
// subclass's override decides.
//
// Widths given as percentages are of the width the block is laid out in,
// less the block's own margins, borders and padding.

/// A block of text with margins, borders, padding and a background.
open class NSTextBlock: NSObject {
    public enum ValueType: UInt, Sendable {
        case absoluteValueType = 0
        case percentageValueType = 1
    }

    public enum Dimension: UInt, Sendable {
        case width = 0
        case minimumWidth = 1
        case maximumWidth = 2
        case height = 4
        case minimumHeight = 5
        case maximumHeight = 6
    }

    public enum Layer: Int, Sendable {
        case padding = -1
        case border = 0
        case margin = 1
    }

    public enum VerticalAlignment: UInt, Sendable {
        case topAlignment = 0
        case middleAlignment = 1
        case bottomAlignment = 2
        case baselineAlignment = 3
    }

    public override init() { super.init() }

    private var _values: [Dimension: (value: CGFloat, type: ValueType)] = [:]
    private var _widths: [Layer: [NSRectEdge: (value: CGFloat, type: ValueType)]] = [:]
    private var _borderColors: [NSRectEdge: NSColor] = [:]

    /// Where a cell's text sits in a row taller than it. Top by default.
    open var verticalAlignment: VerticalAlignment = .topAlignment
    /// Drawn inside the borders. None by default.
    open var backgroundColor: NSColor?

    // MARK: Dimensions

    open func setValue(_ val: CGFloat, type: ValueType, for dimension: Dimension) {
        _values[dimension] = (val, type)
    }

    /// Zero when not set.
    open func value(for dimension: Dimension) -> CGFloat { _values[dimension]?.value ?? 0 }

    open func valueType(for dimension: Dimension) -> ValueType { _values[dimension]?.type ?? .absoluteValueType }

    /// The width of the block's content: `value(for: .width)`.
    open func setContentWidth(_ val: CGFloat, type: ValueType) { setValue(val, type: type, for: .width) }
    open var contentWidth: CGFloat { value(for: .width) }
    open var contentWidthValueType: ValueType { valueType(for: .width) }

    // MARK: Margins, borders and padding

    open func setWidth(_ val: CGFloat, type: ValueType, for layer: Layer, edge rectEdge: NSRectEdge) {
        _widths[layer, default: [:]][rectEdge] = (val, type)
    }

    /// The same width on every edge.
    open func setWidth(_ val: CGFloat, type: ValueType, for layer: Layer) {
        for edge in NSTextBlock._edges { setWidth(val, type: type, for: layer, edge: edge) }
    }

    open func width(for layer: Layer, edge rectEdge: NSRectEdge) -> CGFloat { _widths[layer]?[rectEdge]?.value ?? 0 }

    open func widthValueType(for layer: Layer, edge rectEdge: NSRectEdge) -> ValueType {
        _widths[layer]?[rectEdge]?.type ?? .absoluteValueType
    }

    open func setBorderColor(_ color: NSColor?, for edge: NSRectEdge) { _borderColors[edge] = color }

    /// The same border colour on every edge.
    open func setBorderColor(_ color: NSColor?) {
        for edge in NSTextBlock._edges { setBorderColor(color, for: edge) }
    }

    open func borderColor(for edge: NSRectEdge) -> NSColor? { _borderColors[edge] }

    static let _edges: [NSRectEdge] = [.minX, .minY, .maxX, .maxY]

    /// A width in points: a percentage is of `whole`.
    func _resolved(_ layer: Layer, _ edge: NSRectEdge, of whole: CGFloat) -> CGFloat {
        guard let width = _widths[layer]?[edge] else { return 0 }
        guard width.type == .percentageValueType else { return width.value }
        return whole.isFinite ? whole * width.value / 100 : 0
    }

    func _resolved(_ dimension: Dimension, of whole: CGFloat) -> CGFloat? {
        guard let value = _values[dimension] else { return nil }
        guard value.type == .percentageValueType else { return value.value }
        return whole * value.value / 100
    }

    /// The margin, border and padding on an edge together; a border counts
    /// `borderShare` of its width.
    func _inset(_ edge: NSRectEdge, of whole: CGFloat, borderShare: CGFloat = 1) -> CGFloat {
        _resolved(.margin, edge, of: whole) + _resolved(.border, edge, of: whole) * borderShare
            + _resolved(.padding, edge, of: whole)
    }

    /// The width of content in `available` points, as the width dimensions say.
    func _contentWidth(in available: CGFloat) -> CGFloat {
        var width = _resolved(.width, of: available) ?? available
        if let least = _resolved(.minimumWidth, of: available) { width = max(width, least) }
        if let most = _resolved(.maximumWidth, of: available), most > 0 { width = min(width, most) }
        return max(0, width)
    }

    /// The content's height, as the height dimensions say.
    func _contentHeight(_ laidOut: CGFloat) -> CGFloat {
        var height = _values[.height].map { $0.type == .absoluteValueType ? $0.value : laidOut } ?? laidOut
        if let least = _values[.minimumHeight], least.type == .absoluteValueType { height = max(height, least.value) }
        if let most = _values[.maximumHeight], most.type == .absoluteValueType, most.value > 0 { height = min(height, most.value) }
        return max(0, height)
    }

    // MARK: Layout

    /// Where the block's text is laid out when it starts at `startingPoint`
    /// in `rect`: inside its margins, borders and padding, as wide as its
    /// content width (all of what is left by default), as high as what is
    /// left of `rect`.
    open func rectForLayout(at startingPoint: NSPoint, in rect: NSRect, textContainer: NSTextContainer,
                            characterRange charRange: NSRange) -> NSRect {
        let left = _inset(.minX, of: rect.width), right = _inset(.maxX, of: rect.width)
        let width = _contentWidth(in: max(0, rect.width - left - right))
        let y = startingPoint.y + _inset(.minY, of: rect.width)
        return NSRect(x: startingPoint.x + left, y: y, width: width, height: max(0, rect.maxY - y))
    }

    /// The block's whole rectangle around its laid-out text: the content
    /// with its padding, borders and margins.
    open func boundsRect(forContentRect contentRect: NSRect, in rect: NSRect, textContainer: NSTextContainer,
                         characterRange charRange: NSRange) -> NSRect {
        let left = _inset(.minX, of: rect.width), right = _inset(.maxX, of: rect.width)
        let top = _inset(.minY, of: rect.width), bottom = _inset(.maxY, of: rect.width)
        return NSRect(x: contentRect.minX - left, y: contentRect.minY - top, width: contentRect.width + left + right,
                      height: _contentHeight(contentRect.height) + top + bottom)
    }

    /// Draws the background inside the borders and then the borders, each
    /// inside the margins of `frameRect`, the block's bounds, through the
    /// layout manager's `fillBackgroundRectArray(_:count:forCharacterRange:color:)`.
    open func drawBackground(withFrame frameRect: NSRect, in controlView: NSView?, characterRange charRange: NSRange,
                             layoutManager: NSLayoutManager) {
        _drawDecoration(frameRect, of: self, centredBorders: false, edges: Set(NSTextBlock._edges),
                        characterRange: charRange, layoutManager: layoutManager)
    }

    /// Draws `block`'s background and borders in `frameRect` less its
    /// margins: borders inside that rectangle, or centred on its edges.
    func _drawDecoration(_ frameRect: NSRect, of block: NSTextBlock, centredBorders: Bool, edges: Set<NSRectEdge>,
                         characterRange charRange: NSRange, layoutManager: NSLayoutManager) {
        let whole = frameRect.width
        let outer = NSRect(x: frameRect.minX + block._resolved(.margin, .minX, of: whole),
                           y: frameRect.minY + block._resolved(.margin, .minY, of: whole),
                           width: frameRect.width - block._resolved(.margin, .minX, of: whole)
                               - block._resolved(.margin, .maxX, of: whole),
                           height: frameRect.height - block._resolved(.margin, .minY, of: whole)
                               - block._resolved(.margin, .maxY, of: whole))
        guard outer.width > 0 || outer.height > 0 else { return }
        let share: CGFloat = centredBorders ? 0.5 : 1
        let left = block._resolved(.border, .minX, of: whole), right = block._resolved(.border, .maxX, of: whole)
        let top = block._resolved(.border, .minY, of: whole), bottom = block._resolved(.border, .maxY, of: whole)
        func fill(_ rect: NSRect, _ color: NSColor) {
            guard rect.width > 0, rect.height > 0 else { return }
            var rects = [rect]
            layoutManager.fillBackgroundRectArray(&rects, count: 1, forCharacterRange: charRange, color: color)
        }
        if let background = block.backgroundColor {
            fill(NSRect(x: outer.minX + left * share, y: outer.minY + top * share,
                        width: outer.width - (left + right) * share, height: outer.height - (top + bottom) * share),
                 background)
        }
        // The top and bottom borders run the whole width; the side borders
        // between them. A centred border reaches half its width past the
        // edge, where the neighbour that draws the next edge starts its own.
        let shift: CGFloat = centredBorders ? 0.5 : 0
        let topEdge = outer.minY - top * shift, bottomEdge = outer.maxY - bottom * (1 - shift)
        let start = outer.minX - left * shift
        let end = edges.contains(.maxX) ? outer.maxX + right * shift : outer.maxX - right * shift
        if edges.contains(.minY), top > 0, let color = block.borderColor(for: .minY) {
            fill(NSRect(x: start, y: topEdge, width: end - start, height: top), color)
        }
        if edges.contains(.maxY), bottom > 0, let color = block.borderColor(for: .maxY) {
            fill(NSRect(x: start, y: bottomEdge, width: end - start, height: bottom), color)
        }
        let sideTop = topEdge + top, sideBottom = bottomEdge
        if edges.contains(.minX), left > 0, let color = block.borderColor(for: .minX) {
            fill(NSRect(x: outer.minX - left * shift, y: sideTop, width: left, height: sideBottom - sideTop), color)
        }
        if edges.contains(.maxX), right > 0, let color = block.borderColor(for: .maxX) {
            fill(NSRect(x: outer.maxX - right * (1 - shift), y: sideTop, width: right, height: sideBottom - sideTop), color)
        }
    }
}

/// A table: text blocks (`NSTextTableBlock`) laid out in rows and columns.
open class NSTextTable: NSTextBlock {
    public enum LayoutAlgorithm: UInt, Sendable {
        /// Columns as wide as their cells' text, shrunk to the widths of
        /// their longest words when the table does not fit.
        case automaticLayoutAlgorithm = 0
        /// Columns as the cells' widths say, sharing what is left equally.
        case fixedLayoutAlgorithm = 1
    }

    open var numberOfColumns: Int = 0
    open var layoutAlgorithm: LayoutAlgorithm = .automaticLayoutAlgorithm
    /// Neighbouring cells share their borders.
    open var collapsesBorders: Bool = false
    /// Cells with no text draw no background or borders.
    open var hidesEmptyCells: Bool = false

    /// The rectangle a cell's text is laid out in, when its row starts at
    /// `startingPoint.y`: its columns' part of the table's width, inside the
    /// cell's margins, borders and padding. Of borders that collapse a cell
    /// has half, and above the first row the other half is left too, so that
    /// the table's top border is below what is above the table. `rect` is the
    /// rectangle the table is laid out in.
    open func rect(for block: NSTextTableBlock, layoutAt startingPoint: NSPoint, in rect: NSRect,
                   textContainer: NSTextContainer, characterRange charRange: NSRange) -> NSRect {
        let table = rectForLayout(at: NSPoint(x: rect.minX, y: startingPoint.y), in: rect, textContainer: textContainer,
                                  characterRange: charRange)
        let widths = textContainer.layoutManager?._columnWidths(of: self, width: table.width, textContainer: textContainer,
                                                                at: charRange.location)
            ?? Array(repeating: table.width / CGFloat(max(1, numberOfColumns)), count: max(1, numberOfColumns))
        let first = min(max(0, block.startingColumn), widths.count)
        let last = min(widths.count, first + max(1, block.columnSpan))
        let share = collapsesBorders ? 0.5 : 1
        let left = block._inset(.minX, of: table.width, borderShare: share)
        let right = block._inset(.maxX, of: table.width, borderShare: share)
        let x = table.minX + widths[..<first].reduce(0, +)
        let width = widths[first..<last].reduce(0, +)
        let y = startingPoint.y + block._inset(.minY, of: table.width, borderShare: block.startingRow == 0 ? 1 : share)
        return NSRect(x: x + left, y: y, width: max(0, width - left - right), height: max(0, rect.maxY - y))
    }

    /// A cell's whole rectangle around its laid-out text.
    open func boundsRect(for block: NSTextTableBlock, contentRect: NSRect, in rect: NSRect, textContainer: NSTextContainer,
                         characterRange charRange: NSRange) -> NSRect {
        let share = collapsesBorders ? 0.5 : 1
        let whole = rect.width
        let left = block._inset(.minX, of: whole, borderShare: share), right = block._inset(.maxX, of: whole, borderShare: share)
        let top = block._inset(.minY, of: whole, borderShare: share), bottom = block._inset(.maxY, of: whole, borderShare: share)
        return NSRect(x: contentRect.minX - left, y: contentRect.minY - top, width: contentRect.width + left + right,
                      height: block._contentHeight(contentRect.height) + top + bottom)
    }

    /// Draws a cell's background and borders in its frame. Collapsed
    /// borders are centred on the cells' edges, and each is drawn once: by
    /// the cell after it, or by the last cell of a row or column.
    open func drawBackground(for block: NSTextTableBlock, withFrame frameRect: NSRect, in controlView: NSView?,
                             characterRange charRange: NSRange, layoutManager: NSLayoutManager) {
        if hidesEmptyCells, let storage = layoutManager.textStorage, NSMaxRange(charRange) <= storage.length {
            let text = (storage.string as NSString).substring(with: charRange)
            if text.allSatisfy(\.isWhitespace) { return }
        }
        guard collapsesBorders else {
            _drawDecoration(frameRect, of: block, centredBorders: false, edges: Set(NSTextBlock._edges),
                            characterRange: charRange, layoutManager: layoutManager)
            return
        }
        var edges: Set<NSRectEdge> = [.minX, .minY]
        if block.startingColumn + max(1, block.columnSpan) >= numberOfColumns { edges.insert(.maxX) }
        if let last = layoutManager._lastRow(of: self, at: charRange.location),
           block.startingRow + max(1, block.rowSpan) - 1 >= last {
            edges.insert(.maxY)
        }
        _drawDecoration(frameRect, of: block, centredBorders: true, edges: edges, characterRange: charRange,
                        layoutManager: layoutManager)
    }
}

/// A cell of a table: a text block its table places.
open class NSTextTableBlock: NSTextBlock {
    public let table: NSTextTable
    public let startingRow: Int
    public let rowSpan: Int
    public let startingColumn: Int
    public let columnSpan: Int

    public init(table: NSTextTable, startingRow row: Int, rowSpan: Int, startingColumn col: Int, columnSpan colSpan: Int) {
        self.table = table
        startingRow = row
        self.rowSpan = rowSpan
        startingColumn = col
        columnSpan = colSpan
        super.init()
    }

    /// The table's `rect(for:layoutAt:in:textContainer:characterRange:)`.
    open override func rectForLayout(at startingPoint: NSPoint, in rect: NSRect, textContainer: NSTextContainer,
                                     characterRange charRange: NSRange) -> NSRect {
        table.rect(for: self, layoutAt: startingPoint, in: rect, textContainer: textContainer, characterRange: charRange)
    }

    /// The table's `boundsRect(for:contentRect:in:textContainer:characterRange:)`.
    open override func boundsRect(forContentRect contentRect: NSRect, in rect: NSRect, textContainer: NSTextContainer,
                                  characterRange charRange: NSRange) -> NSRect {
        table.boundsRect(for: self, contentRect: contentRect, in: rect, textContainer: textContainer, characterRange: charRange)
    }

    /// The table's `drawBackground(for:withFrame:in:characterRange:layoutManager:)`.
    open override func drawBackground(withFrame frameRect: NSRect, in controlView: NSView?, characterRange charRange: NSRange,
                                      layoutManager: NSLayoutManager) {
        table.drawBackground(for: self, withFrame: frameRect, in: controlView, characterRange: charRange,
                             layoutManager: layoutManager)
    }
}

// MARK: Finding blocks in text

extension NSAttributedString {
    /// The ranges of the text's paragraphs, each with its line break.
    var _paragraphRanges: [NSRange] {
        let text = string as NSString
        let length = text.length
        var ranges: [NSRange] = []
        var start = 0, index = 0
        while index < length {
            let unit = text.character(at: index)
            if unit == 0x0A || unit == 0x2029 {
                ranges.append(NSRange(location: start, length: index + 1 - start))
                start = index + 1
            } else if unit == 0x0D {
                let end = index + 1 < length && text.character(at: index + 1) == 0x0A ? index + 2 : index + 1
                ranges.append(NSRange(location: start, length: end - start))
                start = end
                index = end
                continue
            }
            index += 1
        }
        if start < length { ranges.append(NSRange(location: start, length: length - start)) }
        return ranges
    }

    func _textBlocks(at location: Int) -> [NSTextBlock] {
        guard location < length else { return [] }
        return (attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks ?? []
    }

    /// The paragraphs around `location` whose blocks up to `level` match
    /// `matches`, which is given each paragraph's blocks.
    private func _range(around location: Int, _ matches: ([NSTextBlock]) -> Bool) -> NSRange {
        let paragraphs = _paragraphRanges
        guard let index = paragraphs.firstIndex(where: { NSLocationInRange(location, $0) }),
              matches(_textBlocks(at: paragraphs[index].location)) else {
            return NSRange(location: NSNotFound, length: 0)
        }
        var first = index, last = index
        while first > 0, matches(_textBlocks(at: paragraphs[first - 1].location)) { first -= 1 }
        while last + 1 < paragraphs.count, matches(_textBlocks(at: paragraphs[last + 1].location)) { last += 1 }
        return NSRange(location: paragraphs[first].location, length: NSMaxRange(paragraphs[last]) - paragraphs[first].location)
    }

    /// The range of the consecutive paragraphs around `location` that are
    /// in `block`, or a range at `NSNotFound` when the paragraph there is not.
    public func range(of block: NSTextBlock, at location: Int) -> NSRange {
        let blocks = _textBlocks(at: location)
        guard let level = blocks.firstIndex(where: { $0 === block }) else { return NSRange(location: NSNotFound, length: 0) }
        let outer = Array(blocks[...level])
        return _range(around: location) { other in
            other.count > level && zip(other[...level], outer).allSatisfy { $0 === $1 }
        }
    }

    /// The range of the consecutive paragraphs around `location` that are
    /// in cells of `table`, or a range at `NSNotFound`.
    public func rangeOfTextTable(_ table: NSTextTable, at location: Int) -> NSRange {
        let blocks = _textBlocks(at: location)
        guard let level = blocks.firstIndex(where: { ($0 as? NSTextTableBlock)?.table === table }) else {
            return NSRange(location: NSNotFound, length: 0)
        }
        let outer = Array(blocks[..<level])
        return _range(around: location) { other in
            other.count > level && zip(other[..<level], outer).allSatisfy { $0 === $1 }
                && (other[level] as? NSTextTableBlock)?.table === table
        }
    }
}
