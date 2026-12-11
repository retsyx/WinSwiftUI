import ShimSupport

/// A column of a table view: its identifier, its header and how wide it is
/// and may become.
@preconcurrency @MainActor open class NSTableColumn: NSObject {
    /// How a column's width may change.
    public struct ResizingOptions: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }

        /// The table resizes the column as its own width changes, by its
        /// `columnAutoresizingStyle`.
        public static let autoresizingMask = ResizingOptions(rawValue: 1 << 0)
        /// The user resizes the column by dragging the edge of its header.
        public static let userResizingMask = ResizingOptions(rawValue: 1 << 1)
    }

    public init(identifier: NSUserInterfaceItemIdentifier) {
        self.identifier = identifier
        headerCell = NSTableHeaderCell(textCell: "")
        super.init()
    }

    public required init(coder: NSCoder) { unimplemented() }

    /// What the delegate knows the column by, and the identifier of the
    /// views of its cells.
    open var identifier: NSUserInterfaceItemIdentifier

    /// The table the column was added to.
    open internal(set) weak var tableView: NSTableView?

    private var _width: CGFloat = 100

    /// The width, kept between `minWidth` and `maxWidth`. A change the
    /// table did not make itself posts the table's column-did-resize
    /// notification.
    open var width: CGFloat {
        get { _width }
        set { _setWidth(newValue, announcing: true) }
    }

    open var minWidth: CGFloat = 10 {
        didSet { if _width < minWidth { width = minWidth } }
    }

    open var maxWidth: CGFloat = 1_000_000 {
        didSet { if _width > maxWidth { width = maxWidth } }
    }

    open var resizingMask: ResizingOptions = [.autoresizingMask, .userResizingMask]

    /// The header's title, kept by the header cell.
    open var title: String {
        get { headerCell.stringValue }
        set {
            headerCell.stringValue = newValue
            tableView?._headerDidChange()
        }
    }

    open var headerCell: NSTableHeaderCell {
        didSet { tableView?._headerDidChange() }
    }

    open var headerToolTip: String?

    /// Whether the user may edit the column's cells: a cell-based table's.
    /// A view-based table's text fields say so themselves.
    open var isEditable: Bool = true

    /// The sort descriptor a click on the column's header puts first among
    /// the table's, reversed by the next click. Nil for a column that does
    /// not sort.
    open var sortDescriptorPrototype: NSSortDescriptor? {
        didSet { tableView?._headerDidChange() }
    }

    open var isHidden: Bool = false {
        didSet { if isHidden != oldValue { tableView?._columnsDidChange() } }
    }

    /// The cell that draws a cell-based table's values. This layer's tables
    /// show views.
    open var dataCell: Any {
        get { unimplemented("NSTableColumn.dataCell: cell-based tables draw with cells; only view-based tables are built") }
        set { unimplemented("NSTableColumn.dataCell: cell-based tables draw with cells; only view-based tables are built") }
    }

    open func dataCell(forRow row: Int) -> Any {
        unimplemented("NSTableColumn.dataCell(forRow:): cell-based tables draw with cells; only view-based tables are built")
    }

    /// Makes the column as wide as its header's title needs, if that is
    /// wider than its least width.
    open func sizeToFit() {
        let needed = headerCell._titleSize.width + 2 * NSTableHeaderView._titleInset
        if needed > minWidth { minWidth = min(needed, maxWidth) }
        if _width < needed { width = needed }
    }

    /// Sets the width within the column's limits. The table announces its
    /// own changes itself, once for a whole pass.
    @discardableResult
    func _setWidth(_ proposed: CGFloat, announcing: Bool) -> Bool {
        let clamped = max(minWidth, min(proposed, maxWidth))
        guard clamped != _width else { return false }
        let old = _width
        _width = clamped
        if announcing { tableView?._columnDidResize(self, from: old) }
        return true
    }
}

/// The cell of a column's header: its title, and how that is shown.
@preconcurrency @MainActor open class NSTableHeaderCell: NSTextFieldCell {
    public override init(textCell string: String) {
        super.init(textCell: string)
        font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        textColor = .headerTextColor
        lineBreakMode = .byTruncatingTail
    }

    public override init() {
        super.init()
        font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        textColor = .headerTextColor
        lineBreakMode = .byTruncatingTail
    }

    var _titleAttributes: [NSAttributedString.Key: Any] {
        [.font: font ?? .systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: textColor ?? .headerTextColor]
    }

    var _titleSize: NSSize { (stringValue as NSString).size(withAttributes: _titleAttributes) }

    /// The square at the trailing end of the header where the sort
    /// indicator goes.
    open func sortIndicatorRect(forBounds rect: NSRect) -> NSRect {
        let side: CGFloat = 9
        return NSRect(x: rect.maxX - side - 5, y: rect.midY - side / 2, width: side, height: side)
    }

    /// Draws the triangle that says which way the column sorts. Only the
    /// first sort descriptor's column (priority 0) shows one.
    open func drawSortIndicator(withFrame cellFrame: NSRect, in controlView: NSView, ascending: Bool, priority: Int) {
        guard priority == 0 else { return }
        let rect = sortIndicatorRect(forBounds: cellFrame).insetBy(dx: 1, dy: 2.5)
        // Up for ascending, as seen: the view may be flipped.
        let pointsToMinY = ascending == controlView.isFlipped
        let path = NSBezierPath()
        path.move(to: NSPoint(x: rect.minX, y: pointsToMinY ? rect.maxY : rect.minY))
        path.line(to: NSPoint(x: rect.midX, y: pointsToMinY ? rect.minY : rect.maxY))
        path.line(to: NSPoint(x: rect.maxX, y: pointsToMinY ? rect.maxY : rect.minY))
        path.lineWidth = 1.5
        NSColor.secondaryLabelColor.setStroke()
        path.stroke()
    }
}

/// The view above a table that shows its columns' titles, and by which the
/// user resizes, reorders and sorts the columns.
///
/// The scroll view around the table shows it above the clip view and keeps
/// it scrolled sideways with the table; it draws the part of the columns
/// that shows.
@preconcurrency @MainActor open class NSTableHeaderView: NSView {
    /// The height Apple's header has had since macOS 11.
    static let _defaultHeight: CGFloat = 28
    static let _titleInset: CGFloat = 5
    /// How near a column's trailing edge a press resizes it.
    static let _resizeSlop: CGFloat = 4

    public convenience init() {
        self.init(frame: NSRect(x: 0, y: 0, width: 0, height: NSTableHeaderView._defaultHeight))
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    public required init?(coder: NSCoder) { unimplemented() }

    open weak var tableView: NSTableView? {
        didSet { needsDisplay = true }
    }

    /// The column being dragged to a new place, or -1.
    open private(set) var draggedColumn: Int = -1
    /// How far the dragged column has moved sideways.
    open private(set) var draggedDistance: CGFloat = 0
    /// The column being resized, or -1.
    open private(set) var resizedColumn: Int = -1

    open override var isFlipped: Bool { true }

    /// The header of a column, in the header's coordinates, which are the
    /// table's sideways.
    open func headerRect(ofColumn column: Int) -> NSRect {
        guard let tableView, column >= 0, column < tableView.numberOfColumns else { return .zero }
        let rect = tableView.rect(ofColumn: column)
        return NSRect(x: rect.minX, y: 0, width: rect.width, height: bounds.height)
    }

    /// The column whose header is at a point, or -1.
    open func column(at point: NSPoint) -> Int {
        guard let tableView, point.y >= bounds.minY, point.y < bounds.maxY else { return -1 }
        return tableView.column(at: NSPoint(x: point.x, y: tableView.bounds.minY))
    }

    // MARK: Drawing

    /// The table's background, each showing column's title, a short line
    /// between columns and a line along the bottom, as a Mac's header.
    open override func draw(_ dirtyRect: NSRect) {
        guard let tableView else { return }
        if tableView.backgroundColor.alphaComponent > 0 {
            tableView.backgroundColor.setFill()
            NSBezierPath.fill(bounds)
        }
        let primary = tableView.sortDescriptors.first
        let columns = tableView.tableColumns
        let showing = columns.indices.filter { !columns[$0].isHidden }
        for index in showing {
            let column = columns[index]
            var rect = headerRect(ofColumn: index)
            if index == draggedColumn { rect.origin.x += draggedDistance }
            guard rect.maxX > bounds.minX, rect.minX < bounds.maxX else { continue }
            if index == draggedColumn || tableView.highlightedTableColumn === column {
                NSColor.labelColor.withAlphaComponent(0.06).setFill()
                NSBezierPath.fill(rect)
            }
            let cell = column.headerCell
            var titleRect = rect.insetBy(dx: NSTableHeaderView._titleInset, dy: 0)
            // The indicator the app set for the column, or the triangle of
            // the column the rows are sorted by first.
            if let image = tableView.indicatorImage(in: column) {
                let place = cell.sortIndicatorRect(forBounds: rect)
                image.draw(in: place)
                titleRect.size.width = max(0, place.minX - 2 - titleRect.minX)
            } else if let primary, let prototype = column.sortDescriptorPrototype, prototype.keyPath == primary.keyPath {
                cell.drawSortIndicator(withFrame: rect, in: self, ascending: primary.ascending, priority: 0)
                titleRect.size.width = max(0, cell.sortIndicatorRect(forBounds: rect).minX - 2 - titleRect.minX)
            }
            let size = cell._titleSize
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            style.alignment = cell.alignment
            var attributes = cell._titleAttributes
            attributes[.paragraphStyle] = style
            let line = NSRect(x: titleRect.minX, y: rect.midY - size.height / 2, width: titleRect.width, height: size.height)
            if line.width > 0 { (cell.stringValue as NSString).draw(in: line, withAttributes: attributes) }
            if index != showing.last {
                NSColor.separatorColor.setFill()
                NSBezierPath.fill(NSRect(x: rect.maxX - 0.5, y: rect.minY + 5, width: 1, height: max(0, rect.height - 10)))
            }
        }
        NSColor.separatorColor.setFill()
        NSBezierPath.fill(NSRect(x: bounds.minX, y: bounds.maxY - 1, width: bounds.width, height: 1))
    }

    // MARK: The user's presses

    private enum Press {
        case resize(column: Int, startX: CGFloat, startWidth: CGFloat)
        case column(Int, startX: CGFloat, moved: Bool)
    }

    private var _press: Press?

    /// The column whose trailing edge is near a point and that the user
    /// may resize, or nil.
    func _resizableColumn(at point: NSPoint) -> Int? {
        guard let tableView, tableView.allowsColumnResizing else { return nil }
        let columns = tableView.tableColumns
        for index in columns.indices where !columns[index].isHidden && columns[index].resizingMask.contains(.userResizingMask) {
            let edge = headerRect(ofColumn: index).maxX
            if abs(point.x - edge) <= NSTableHeaderView._resizeSlop { return index }
        }
        return nil
    }

    /// A press near a column's trailing edge resizes the column, and a
    /// double click there makes it as wide as its title and cells need;
    /// elsewhere it is a click on the column's header, or the start of
    /// moving it.
    open override func mouseDown(with event: NSEvent) {
        guard let tableView else { return super.mouseDown(with: event) }
        let point = convert(event.locationInWindow, from: nil)
        if let column = _resizableColumn(at: point) {
            if event.clickCount == 2 {
                tableView._userResizesColumn(column, to: tableView._askFittingWidth(ofColumn: column))
                return
            }
            resizedColumn = column
            _press = .resize(column: column, startX: point.x, startWidth: tableView.tableColumns[column].width)
            return
        }
        let column = self.column(at: point)
        guard column >= 0 else { return }
        tableView._headerMouseDown(column: column)
        _press = .column(column, startX: point.x, moved: false)
    }

    open override func mouseDragged(with event: NSEvent) {
        guard let tableView, let press = _press else { return super.mouseDragged(with: event) }
        let point = convert(event.locationInWindow, from: nil)
        switch press {
        case .resize(let column, let startX, let startWidth):
            tableView._userResizesColumn(column, to: startWidth + point.x - startX)
        case .column(let column, let startX, let moved):
            let distance = point.x - startX
            guard moved || abs(distance) > 4 else { return }
            guard tableView.allowsColumnReordering else { return }
            draggedColumn = column
            draggedDistance = distance
            _press = .column(column, startX: startX, moved: true)
            needsDisplay = true
        }
    }

    open override func mouseUp(with event: NSEvent) {
        guard let tableView, let press = _press else { return super.mouseUp(with: event) }
        _press = nil
        let point = convert(event.locationInWindow, from: nil)
        switch press {
        case .resize:
            resizedColumn = -1
        case .column(let column, _, let moved):
            let dragged = draggedColumn
            draggedColumn = -1
            draggedDistance = 0
            needsDisplay = true
            if moved, dragged >= 0 {
                let target = self.column(at: NSPoint(x: point.x, y: bounds.midY))
                tableView._userMovesColumn(dragged, to: target)
            } else if !moved {
                tableView._headerClicked(column: column)
            }
        }
    }

    /// The header's own menu, or the menu of the columns the delegate lets
    /// the user show and hide.
    open override func menu(for event: NSEvent) -> NSMenu? {
        super.menu(for: event) ?? tableView?._columnVisibilityMenu()
    }

    /// A resize cursor over each edge the user may drag.
    open override func resetCursorRects() {
        guard let tableView, tableView.allowsColumnResizing else { return }
        let columns = tableView.tableColumns
        for index in columns.indices where !columns[index].isHidden && columns[index].resizingMask.contains(.userResizingMask) {
            let edge = headerRect(ofColumn: index).maxX
            let slop = NSTableHeaderView._resizeSlop
            addCursorRect(NSRect(x: edge - slop, y: bounds.minY, width: 2 * slop, height: bounds.height), cursor: .resizeLeftRight)
        }
    }

    // MARK: Accessibility

    open override func accessibilityRole() -> NSAccessibility.Role? { _accessibility.role ?? .group }
}
