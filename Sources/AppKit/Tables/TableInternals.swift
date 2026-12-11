import ShimSupport
import WSUPlatform

// How a table keeps its rows, columns, row views and selection. The public
// face is NSTableView.swift.

/// What a table's style adds around its rows' content.
struct _NSTableStyleMetrics {
    /// Between the table's edges and its first and last columns.
    var padding: CGFloat
    /// Between the table's edges and a row's selection.
    var selectionInset: CGFloat
    var selectionRadius: CGFloat
}

/// The text cell a table shows a data source's object value in when the
/// delegate gives the cell no view: the value as text on one line, in the
/// middle of the row, as a text cell draws it.
final class _NSTableTextCellView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("_NSTableTextCell")

    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = _NSTableTextCellView.reuseIdentifier
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        textField = label
    }

    required init?(coder: NSCoder) { unimplemented() }

    override var objectValue: Any? {
        didSet {
            switch objectValue {
            case let text as NSAttributedString: label.attributedStringValue = text
            case let text as String: label.stringValue = text
            case let value?: label.stringValue = "\(value)"
            case nil: label.stringValue = ""
            }
            _placeLabel()
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        _placeLabel()
    }

    private func _placeLabel() {
        let height = min(bounds.height, label.intrinsicContentSize.height)
        label.frame = NSRect(x: 2, y: (bounds.height - height) / 2, width: max(0, bounds.width - 4), height: height)
    }
}

extension NSTableView {
    // MARK: Row geometry

    /// The height of a row with the spacing below it, when rows are all
    /// one height.
    var _rowPitch: CGFloat { rowHeight + intercellSpacing.height }

    /// The height of all the rows.
    var _rowsHeight: CGFloat { _rowOffsets?.last ?? CGFloat(_rowCount ?? 0) * _rowPitch }

    /// The row that holds a height, or nil above the first and below the
    /// last.
    func _row(atY y: CGFloat) -> Int? {
        guard let count = _rowCount, count > 0, y >= 0 else { return nil }
        if let offsets = _rowOffsets {
            guard y < offsets[count] else { return nil }
            var low = 0, high = count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if offsets[middle] <= y { low = middle } else { high = middle - 1 }
            }
            return low
        }
        guard _rowPitch > 0 else { return nil }
        let row = Int(y / _rowPitch)
        return row < count ? row : nil
    }

    // MARK: Loading rows

    /// Asks the data source for the rows if they were marked for
    /// reloading. The selection keeps the rows that are still there (an
    /// outline's, the items that are); when that changes it, the change is
    /// announced.
    func _loadRowsIfNeeded() {
        guard _rowCount == nil, !_isLoadingRows else { return }
        _isLoadingRows = true
        let count = max(0, _askNumberOfRows())
        _rowCount = count
        _loadRowHeights()
        _isLoadingRows = false
        if _selectionAnchor >= count { _selectionAnchor = -1 }
        if _selectionLead >= count { _selectionLead = -1 }
        if let token = _reloadSelectionToken {
            _reloadSelectionToken = nil
            let selection = _rows(forSelectionToken: token)
            // The same things at other rows are no change of selection.
            if selection.isTheSame { _selectedRows = selection.rows } else { _setSelectedRows(selection.rows) }
        } else {
            _setSelectedRows(_selectedRows.filteredIndexSet { $0 < count })
        }
    }

    /// Marks the rows as needing to be asked for again.
    func _invalidateRows() {
        if _rowCount != nil, _reloadSelectionToken == nil { _reloadSelectionToken = _selectionToken() }
        _rowCount = nil
        _rowOffsets = nil
    }

    /// Asks the delegate for each row's height, when it may give any.
    func _loadRowHeights() {
        guard let count = _rowCount, count > 0, _delegateGivesRowHeights else {
            _rowOffsets = nil
            return
        }
        var offsets: [CGFloat] = []
        offsets.reserveCapacity(count + 1)
        var y: CGFloat = 0
        for row in 0..<count {
            offsets.append(y)
            y += max(0, _askHeight(ofRow: row)) + intercellSpacing.height
        }
        offsets.append(y)
        _rowOffsets = offsets
    }

    /// The rows are now `count`, with a selection that followed them: the
    /// row views are made again at the next layout. When the same things
    /// are selected as before, at other rows (`selectionIsTheSame`), nobody
    /// is told of a change.
    func _rowsDidChange(count: Int, selection: IndexSet, selectionIsTheSame: Bool = false) {
        _rowCount = count
        _reloadSelectionToken = nil
        _loadRowHeights()
        _retireRowViews()
        if _selectionAnchor >= count { _selectionAnchor = -1 }
        if _selectionLead >= count { _selectionLead = -1 }
        let rows = selection.filteredIndexSet { $0 >= 0 && $0 < count }
        if selectionIsTheSame { _selectedRows = rows } else { _setSelectedRows(rows) }
        _setNeedsTile()
    }

    func _rowGeometryDidChange() {
        if _rowCount != nil { _loadRowHeights() }
        _backgroundView.needsDisplay = true
        _setNeedsTile()
    }

    func _gridDidChange() {
        _backgroundView.needsDisplay = true
        for view in _rowViews.values { view.needsDisplay = true }
    }

    func _styleDidChange() {
        _columnRects = nil
        let metrics = _metrics
        for view in _rowViews.values {
            view._selectionInset = metrics.selectionInset
            view._selectionRadius = metrics.selectionRadius
            view.needsDisplay = true
        }
        headerView?.needsDisplay = true
        _setNeedsTile()
    }

    // MARK: Columns

    /// What the effective style adds around the rows' content. Apple gives
    /// no figures; these are a Mac's, to the point.
    var _metrics: _NSTableStyleMetrics {
        switch effectiveStyle {
        case .plain: return _NSTableStyleMetrics(padding: 0, selectionInset: 0, selectionRadius: 0)
        case .fullWidth: return _NSTableStyleMetrics(padding: 6, selectionInset: 0, selectionRadius: 0)
        case .inset, .sourceList, .automatic: return _NSTableStyleMetrics(padding: 16, selectionInset: 10, selectionRadius: 5)
        }
    }

    /// Each column's rectangle, zero high: where it starts and how wide it
    /// is with the spacing around its cells. A hidden column's is empty.
    func _currentColumnRects() -> [NSRect] {
        if let rects = _columnRects { return rects }
        var x = _metrics.padding
        var rects: [NSRect] = []
        for column in _columns {
            let width = column.isHidden ? 0 : column.width + intercellSpacing.width
            rects.append(NSRect(x: x, y: 0, width: width, height: 0))
            x += width
        }
        _columnRects = rects
        return rects
    }

    /// The width of the columns with the style's padding at both ends.
    var _columnsWidth: CGFloat {
        let padding = _metrics.padding
        return (_currentColumnRects().last?.maxX ?? padding) + padding
    }

    /// Columns were added, removed, moved, hidden or shown.
    func _columnsDidChange() {
        _columnRects = nil
        _retireRowViews()
        _headerDidChange()
        _setNeedsTile()
    }

    func _headerDidChange() {
        guard let headerView else { return }
        headerView.needsDisplay = true
        headerView.window?.invalidateCursorRects(for: headerView)
    }

    /// A column's width was set from outside the table.
    func _columnDidResize(_ column: NSTableColumn, from old: CGFloat) {
        _columnRects = nil
        _headerDidChange()
        _announceColumn(type(of: self).columnDidResizeNotification, userInfo: ["NSTableColumn": column, "NSOldWidth": old])
        _saveAutosavedColumns()
        _setNeedsTile()
    }

    /// Resizes the columns that the table may resize so that they fill a
    /// width, as the autoresizing style says and as far as their limits
    /// allow. The column the user is resizing is left as the user has it.
    func _autoresizeColumns(toFit available: CGFloat) {
        guard columnAutoresizingStyle != .noColumnAutoresizing else { return }
        var delta = available - _columnsWidth
        guard abs(delta) > 0.01 else { return }
        let showing = _columns.filter { !$0.isHidden }
        let candidates = showing.filter { $0.resizingMask.contains(.autoresizingMask) && $0 !== _userResizedColumn }
        var resized: [(column: NSTableColumn, old: CGFloat)] = []
        func give(_ column: NSTableColumn, _ amount: CGFloat) -> CGFloat {
            let old = column.width
            guard column._setWidth(old + amount, announcing: false) else { return 0 }
            if !resized.contains(where: { $0.column === column }) { resized.append((column, old)) }
            return column.width - old
        }
        switch columnAutoresizingStyle {
        case .noColumnAutoresizing:
            break
        case .firstColumnOnlyAutoresizingStyle:
            if let first = showing.first, candidates.contains(where: { $0 === first }) { _ = give(first, delta) }
        case .lastColumnOnlyAutoresizingStyle:
            if let last = showing.last, candidates.contains(where: { $0 === last }) { _ = give(last, delta) }
        case .sequentialColumnAutoresizingStyle, .reverseSequentialColumnAutoresizingStyle:
            let order = columnAutoresizingStyle == .sequentialColumnAutoresizingStyle ? candidates : candidates.reversed()
            for column in order where abs(delta) > 0.01 { delta -= give(column, delta) }
        case .uniformColumnAutoresizingStyle:
            // An equal share each; what a column at its limit cannot take
            // is shared among the rest.
            var remaining = candidates
            while !remaining.isEmpty, abs(delta) > 0.01 {
                let share = delta / CGFloat(remaining.count)
                var unlimited: [NSTableColumn] = []
                for column in remaining {
                    let taken = give(column, share)
                    delta -= taken
                    if abs(taken - share) < 0.001 { unlimited.append(column) }
                }
                if unlimited.count == remaining.count { break }
                remaining = unlimited
            }
        }
        guard !resized.isEmpty else { return }
        _columnRects = nil
        _headerDidChange()
        for entry in resized {
            _announceColumn(type(of: self).columnDidResizeNotification,
                            userInfo: ["NSTableColumn": entry.column, "NSOldWidth": entry.old])
        }
    }

    /// The user drags a column's edge.
    func _userResizesColumn(_ index: Int, to width: CGFloat) {
        guard _columns.indices.contains(index) else { return }
        let column = _columns[index]
        let old = column.width
        guard column._setWidth(width, announcing: false) else { return }
        _columnRects = nil
        _headerDidChange()
        _announceColumn(type(of: self).columnDidResizeNotification, userInfo: ["NSTableColumn": column, "NSOldWidth": old])
        _saveAutosavedColumns()
        _userResizedColumn = column
        sizeToFit()
        _userResizedColumn = nil
    }

    /// The user dragged a column's header onto another column's.
    func _userMovesColumn(_ index: Int, to newIndex: Int) {
        guard allowsColumnReordering, _columns.indices.contains(index), _columns.indices.contains(newIndex), index != newIndex,
              _askShouldReorder(column: index, to: newIndex) else { return }
        let column = _columns[index]
        moveColumn(index, toColumn: newIndex)
        _tellDidDrag(column)
    }

    func _headerMouseDown(column index: Int) {
        guard _columns.indices.contains(index) else { return }
        _tellMouseDownInHeader(of: _columns[index])
    }

    /// A click on a column's header sorts by the column, if it has a sort
    /// descriptor prototype: first by it, and the other way round on the
    /// next click. Otherwise it selects the column, in a table that allows
    /// that.
    func _headerClicked(column index: Int) {
        guard _columns.indices.contains(index) else { return }
        let column = _columns[index]
        if let prototype = column.sortDescriptorPrototype {
            var descriptors = sortDescriptors
            // Foundation on Windows knows a sort descriptor by its key
            // path, not by a key.
            if let first = descriptors.first, first.keyPath == prototype.keyPath,
               let reversed = first.reversedSortDescriptor as? NSSortDescriptor {
                descriptors[0] = reversed
            } else {
                descriptors.removeAll { $0.keyPath == prototype.keyPath }
                descriptors.insert(prototype, at: 0)
            }
            highlightedTableColumn = column
            sortDescriptors = descriptors
        } else if allowsColumnSelection, _askSelectionShouldChange(), _askShouldSelect(column: column) {
            _setSelectedRows(IndexSet())
            _setSelectedColumns(IndexSet(integer: index))
        }
        _tellDidClick(column)
    }

    /// The header's context menu when the delegate lets the user show and
    /// hide columns: an item for each such column, checked while it shows.
    /// Nil when it lets none.
    func _columnVisibilityMenu() -> NSMenu? {
        let columns = _columns.filter { _askUserCanChangeVisibility(of: $0) }
        guard !columns.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for column in columns {
            let item = NSMenuItem(title: column.title, action: _NSTableActions.toggleColumn, keyEquivalent: "")
            item.target = self
            item.representedObject = column
            item.state = column.isHidden ? .off : .on
            menu.addItem(item)
        }
        return menu
    }

    /// The user chose a column in the header's menu: it hides or shows.
    func _toggleColumnVisibility(_ sender: Any?) {
        guard let column = (sender as? NSMenuItem)?.representedObject as? NSTableColumn,
              _columns.contains(where: { $0 === column }) else { return }
        column.isHidden.toggle()
        _tellUserDidChangeVisibility(of: [column])
    }

    /// The width a column needs for its header's title and for the cells
    /// of the rows in view.
    func _defaultFittingWidth(ofColumn index: Int) -> CGFloat {
        guard _columns.indices.contains(index) else { return 0 }
        let column = _columns[index]
        var width = column.headerCell._titleSize.width + 2 * NSTableHeaderView._titleInset
        let columnStart = rect(ofColumn: index).minX
        for (row, rowView) in _rowViews {
            guard index < rowView._cellViews.count, let cell = rowView._cellViews[index] else { continue }
            let fitting = cell.fittingSize.width
            guard fitting > 0 else { continue }
            let leading = _cellSpan(column: index, row: row).x - columnStart
            width = max(width, fitting + leading + intercellSpacing.width / 2)
        }
        return width
    }

    // MARK: Row views

    /// Sets aside the views of every row: the rows are to be made again.
    /// They stay on screen until the next layout puts new ones in their
    /// place, and the delegate hears that they left the table.
    func _retireRowViews() {
        guard !_rowViews.isEmpty else { return }
        let views = _rowViews
        _rowViews = [:]
        _requestedRows = []
        _takeFirstResponder(from: Array(views.values))
        for row in views.keys.sorted() {
            guard let view = views[row] else { continue }
            view._row = -1
            _retiredRowViews.append(view)
            didRemove(view, forRow: row)
            _tellDidRemove(view, row: row)
        }
    }

    /// A view in one of `views` that is first responder gives the role to
    /// the table, as when its row is reloaded under it.
    private func _takeFirstResponder(from views: [NSTableRowView]) {
        guard let window, let responder = window.firstResponder as? NSView, responder !== self,
              views.contains(where: { responder.isDescendant(of: $0) }) else { return }
        window.makeFirstResponder(self)
    }

    private func _discard(_ rowView: NSTableRowView) {
        for index in rowView._cellViews.indices {
            if let cell = rowView._cellViews[index] { _enqueueForReuse(cell) }
            rowView._cellViews[index] = nil
        }
        if let group = rowView._groupView {
            _enqueueForReuse(group)
            rowView._groupView = nil
        }
        if let button = rowView._disclosureButton {
            _enqueueForReuse(button)
            rowView._disclosureButton = nil
        }
        rowView._tableView = nil
        rowView.isTargetForDropOperation = false
        rowView._isContextTarget = false
        if rowView.identifier != nil { _enqueueForReuse(rowView) } else { rowView.removeFromSuperview() }
    }

    /// Takes a view out of the table and keeps it, if it has an
    /// identifier, for `makeView(withIdentifier:owner:)` to give out again.
    func _enqueueForReuse(_ view: NSView) {
        view.removeFromSuperview()
        guard let identifier = view.identifier else { return }
        // No more than a screenful or two of each kind is worth keeping.
        if _reusableViews[identifier, default: []].count < 128 { _reusableViews[identifier, default: []].append(view) }
    }

    /// Whether a row view holds the first responder: such a row keeps its
    /// view when it scrolls out of view, so that editing in it goes on.
    private func _holdsFirstResponder(_ rowView: NSTableRowView) -> Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: rowView)
    }

    /// Gives the rows in view their views and lets go of the views of rows
    /// that left it, then places every row view and the background.
    func _updateVisibleRows() {
        guard !_isUpdatingRows else { return }
        _isUpdatingRows = true
        defer { _isUpdatingRows = false }
        _loadRowsIfNeeded()
        for view in _retiredRowViews { _discard(view) }
        _retiredRowViews = []
        let count = _rowCount ?? 0
        let visible = visibleRect
        var wanted = IndexSet()
        if count > 0, visible.width > 0, visible.height > 0 {
            // A couple of rows more than show, so that a small scroll
            // uncovers rows that are already there.
            let range = rows(in: visible.insetBy(dx: 0, dy: -2 * max(_rowPitch, 1)))
            if range.length > 0 { wanted.insert(integersIn: range.location..<(range.location + range.length)) }
        }
        // A view made on request stays until the rows in view change.
        if wanted != _rowsLastInView {
            _rowsLastInView = wanted
            _requestedRows = []
        }
        for (row, view) in _rowViews where !wanted.contains(row) {
            if row < count, _requestedRows.contains(row) || _holdsFirstResponder(view) { continue }
            _rowViews[row] = nil
            _requestedRows.remove(row)
            view._row = -1
            didRemove(view, forRow: row)
            _tellDidRemove(view, row: row)
            _discard(view)
        }
        for row in wanted where _rowViews[row] == nil { _addRowView(forRow: row) }
        if _rowLayoutIsStale {
            _rowLayoutIsStale = false
            _layoutRowViews()
        }
        _placeBackground(over: visible)
        _syncHeaderOffset()
        _showDropTarget()
        _updateVisibleRowsDidFinish()
    }

    /// Keeps the header scrolled sideways with the table: its coordinates
    /// are the table's along the rows.
    func _syncHeaderOffset() {
        guard let headerView, let clip = superview as? NSClipView, headerView.superview != nil else { return }
        let origin = NSPoint(x: clip.bounds.minX, y: 0)
        if headerView.bounds.origin != origin {
            headerView.setBoundsOrigin(origin)
            headerView.window?.invalidateCursorRects(for: headerView)
        }
    }

    /// Makes the view of a row with its cells' views and adds it to the
    /// table.
    @discardableResult
    func _addRowView(forRow row: Int) -> NSTableRowView {
        let rowView = _askRowView(forRow: row)
            ?? makeView(withIdentifier: NSTableView.rowViewKey, owner: self) as? NSTableRowView
            ?? NSTableRowView(frame: .zero)
        rowView._tableView = self
        rowView._row = row
        _rowViews[row] = rowView
        let metrics = _metrics
        rowView._selectionInset = metrics.selectionInset
        rowView._selectionRadius = metrics.selectionRadius
        rowView.selectionHighlightStyle = selectionHighlightStyle
        rowView.draggingDestinationFeedbackStyle = draggingDestinationFeedbackStyle
        rowView.isGroupRowStyle = _askIsGroupRow(row)
        rowView.backgroundColor = _backgroundColor(forRow: row)
        rowView.isEmphasized = _showsEmphasis
        rowView.isSelected = _selectedRows.contains(row)
        rowView.isPreviousRowSelected = _selectedRows.contains(row - 1)
        rowView.isNextRowSelected = _selectedRows.contains(row + 1)
        rowView.frame = _rowViewFrame(row)
        if let indicator = _dropIndicator {
            addSubview(rowView, positioned: .below, relativeTo: indicator)
        } else {
            addSubview(rowView)
        }
        _fillCells(of: rowView, row: row, onlyColumns: nil)
        _decorate(rowView, row: row)
        rowView._syncRowAccessibility()
        didAdd(rowView, forRow: row)
        _tellDidAdd(rowView, row: row)
        return rowView
    }

    /// Asks the delegate for the views of a row's cells, all or those of
    /// some columns, and puts them in the row view. A group row has one
    /// view across it, asked for with no column. A cell the delegate gives
    /// no view shows the data source's object value as text, if it has one.
    func _fillCells(of rowView: NSTableRowView, row: Int, onlyColumns: IndexSet?) {
        if rowView.isGroupRowStyle {
            if let old = rowView._groupView { _enqueueForReuse(old) }
            rowView._groupView = _askView(for: nil, row: row)
            if let view = rowView._groupView { rowView.addSubview(view) }
        } else {
            if rowView._cellViews.count != _columns.count {
                for case let cell? in rowView._cellViews { _enqueueForReuse(cell) }
                rowView._cellViews = Array(repeating: nil, count: _columns.count)
            }
            for (index, column) in _columns.enumerated() where onlyColumns?.contains(index) ?? true {
                if let old = rowView._cellViews[index] {
                    _enqueueForReuse(old)
                    rowView._cellViews[index] = nil
                }
                guard !column.isHidden else { continue }
                let value = _askObjectValue(for: column, row: row)
                var view = _askView(for: column, row: row)
                if view == nil, value != nil {
                    view = makeView(withIdentifier: _NSTableTextCellView.reuseIdentifier, owner: self)
                        ?? _NSTableTextCellView(frame: .zero)
                }
                guard let view else { continue }
                if let value {
                    if let cell = view as? NSTableCellView { cell.objectValue = value } else { (view as? NSControl)?.objectValue = value }
                }
                rowView._cellViews[index] = view
                rowView.addSubview(view)
            }
        }
        _placeCells(of: rowView, row: row)
        rowView._pushBackgroundStyle()
    }

    /// Puts a row's cell views where their columns are.
    private func _placeCells(of rowView: NSTableRowView, row: Int) {
        let rowRect = rect(ofRow: row)
        let height = max(0, rowRect.height - intercellSpacing.height)
        if let group = rowView._groupView {
            let padding = _metrics.padding
            let frame = NSRect(x: padding, y: intercellSpacing.height / 2, width: max(0, rowRect.width - 2 * padding), height: height)
            if group.frame != frame { group.frame = frame }
        }
        for (index, cell) in rowView._cellViews.enumerated() {
            guard let cell, index < _columns.count else { continue }
            let span = _cellSpan(column: index, row: row)
            let frame = NSRect(x: span.x - rowRect.minX, y: intercellSpacing.height / 2, width: span.width, height: height)
            if cell.frame != frame { cell.frame = frame }
        }
    }

    /// Where a row's view goes: the row's rectangle with its edges on the
    /// window's pixels, so that what row views next to each other draw
    /// (the selection of several rows, alternate backgrounds) meets without
    /// a seam where a row's height is not a whole number of pixels.
    func _rowViewFrame(_ row: Int) -> NSRect {
        backingAlignedRect(rect(ofRow: row), options: .alignAllEdgesNearest)
    }

    /// Places every row view at its row, and its cells at their columns.
    func _layoutRowViews() {
        for (row, rowView) in _rowViews {
            let frame = _rowViewFrame(row)
            if rowView.frame != frame { rowView.frame = frame }
            _placeCells(of: rowView, row: row)
            _decorate(rowView, row: row)
        }
    }

    func _backgroundColor(forRow row: Int) -> NSColor {
        usesAlternatingRowBackgroundColors && row % 2 == 1 ? NSColor.alternatingContentBackgroundColors[1] : .clear
    }

    /// Keeps the background view over the part of the table in view, with
    /// the table's coordinates as its own.
    private func _placeBackground(over visible: NSRect) {
        if _backgroundView.frame != visible { _backgroundView.frame = visible }
        if _backgroundView.bounds.origin != visible.origin { _backgroundView.setBoundsOrigin(visible.origin) }
        if _backgroundView.superview !== self || subviews.first !== _backgroundView {
            addSubview(_backgroundView, positioned: .below, relativeTo: nil)
        }
    }

    // MARK: Selection

    /// Makes `rows` the selected rows. The row views show it and, if it is
    /// a change, the delegate and the notification's observers hear of it.
    func _setSelectedRows(_ rows: IndexSet) {
        guard rows != _selectedRows else { return }
        _selectedRows = rows
        if !rows.isEmpty, !_selectedColumns.isEmpty {
            _selectedColumns = IndexSet()
            _backgroundView.needsDisplay = true
        }
        for (row, view) in _rowViews {
            view.isSelected = rows.contains(row)
            view.isPreviousRowSelected = rows.contains(row - 1)
            view.isNextRowSelected = rows.contains(row + 1)
        }
        _announceSelection(type(of: self).selectionDidChangeNotification)
    }

    func _setSelectedColumns(_ columns: IndexSet) {
        guard columns != _selectedColumns else { return }
        _selectedColumns = columns
        _backgroundView.needsDisplay = true
        if !columns.isEmpty, !_selectedRows.isEmpty {
            _setSelectedRows(IndexSet())
        } else {
            _announceSelection(type(of: self).selectionDidChangeNotification)
        }
    }

    /// The user selects rows: the delegate may refuse the change, or some
    /// of the rows.
    func _userSelectRows(_ proposed: IndexSet) {
        guard proposed != selectedRowIndexes, _askSelectionShouldChange() else { return }
        var rows = _askSelection(proposed: proposed)
        if !allowsMultipleSelection, rows.count > 1, let last = rows.last { rows = IndexSet(integer: last) }
        if rows.isEmpty, !allowsEmptySelection, !_selectedRows.isEmpty { return }
        _setSelectedRows(rows)
    }

    /// An arrow key: the selection moves a row up or down from where it
    /// last went, or with Shift reaches from where it started to there. A
    /// row the delegate will not have selected is passed over.
    func _moveSelection(by step: Int, extending: Bool) {
        let count = numberOfRows
        guard count > 0 else { return }
        let lead: Int? = _selectedRows.contains(_selectionLead) ? _selectionLead : (step > 0 ? _selectedRows.last : _selectedRows.first)
        var target = lead.map { $0 + step } ?? (step > 0 ? 0 : count - 1)
        while target >= 0, target < count, _askSelection(proposed: IndexSet(integer: target)).isEmpty { target += step }
        guard target >= 0, target < count else { return }
        if extending, allowsMultipleSelection, _selectionAnchor >= 0, _selectionAnchor < count {
            _userSelectRows(IndexSet(integersIn: min(_selectionAnchor, target)...max(_selectionAnchor, target)))
        } else {
            _userSelectRows(IndexSet(integer: target))
            _selectionAnchor = target
        }
        _selectionLead = target
        scrollRowToVisible(target)
    }

    // MARK: Scrolling

    func _scrollClip(_ clip: NSClipView, to origin: NSPoint) {
        let constrained = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin
        guard constrained != clip.bounds.origin else { return }
        clip.scroll(to: constrained)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    /// Home and End: to the top or the bottom of the rows.
    func _scrollVertically(toFraction fraction: CGFloat) {
        guard let clip = superview as? NSClipView else { return }
        _scrollClip(clip, to: NSPoint(x: clip.bounds.minX, y: fraction * max(0, frame.height - clip.bounds.height)))
    }

    /// Page Up and Page Down: by what is in view, less a row.
    func _scrollVertically(byPages pages: CGFloat) {
        guard let clip = superview as? NSClipView else { return }
        let page = max(_rowPitch, clip.bounds.height - _rowPitch)
        _scrollClip(clip, to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + pages * page))
    }

    // MARK: Emphasis and editing

    /// Whether the selection is drawn as having the keyboard's attention:
    /// the table, or a view in it, is first responder in the key window.
    var _showsEmphasis: Bool {
        guard let window, window.isKeyWindow, let responder = window.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: self)
    }

    func _emphasisDidChange() {
        let emphasized = _showsEmphasis
        for view in _rowViews.values where view.isEmphasized != emphasized { view.isEmphasized = emphasized }
        if !_selectedColumns.isEmpty { _backgroundView.needsDisplay = true }
    }

    /// The text field of a cell that is being edited, if one is.
    var _editedField: NSTextField? {
        guard let responder = window?.firstResponder as? NSView, responder !== self, responder.isDescendant(of: self) else { return nil }
        var view: NSView? = responder
        while let candidate = view, candidate !== self {
            if let field = candidate as? NSTextField { return field }
            view = candidate.superview
        }
        return nil
    }

    /// A control ended its editing. When it is a cell's text field and the
    /// user ended it with Return, the table takes the keyboard back, as a
    /// Mac's does, so that the arrow keys move the selection again.
    func _cellEditingDidEnd(_ control: NSControl?, movement: Int) {
        guard movement == _NSTextMovement.return, let control, let window, control.window === window,
              control.isDescendant(of: self), let responder = window.firstResponder as? NSView,
              responder.isDescendant(of: control) else { return }
        window.makeFirstResponder(self)
    }

    // MARK: Dragging rows out

    /// Starts dragging the pressed row, with the rest of the selection when
    /// it is selected, if the data source writes any of them to the
    /// pasteboard. False when there is nothing to drag.
    func _beginDraggingRows(for press: _NSTablePress, event: NSEvent) -> Bool {
        let rows = _selectedRows.contains(press.row) ? _selectedRows : IndexSet(integer: press.row)
        guard canDragRows(with: rows, at: press.location) else { return false }
        var items: [NSDraggingItem] = []
        var dragged = IndexSet()
        for row in rows {
            guard let writer = _askPasteboardWriter(forRow: row) else { continue }
            let item = NSDraggingItem(pasteboardWriter: writer)
            item.draggingFrame = rect(ofRow: row)
            items.append(item)
            dragged.insert(row)
        }
        guard let first = items.first, let firstRow = dragged.first else { return false }
        var offset = NSPoint.zero
        let image = dragImageForRows(with: dragged, tableColumns: _columns, event: event, offset: &offset)
        first.setDraggingFrame(rect(ofRow: firstRow), contents: image)
        _draggedRows = dragged
        beginDraggingSession(with: items, event: event, source: self)
        return true
    }

    /// A view as its window shows it, or nil for a view that shows nothing.
    static func _image(of view: NSView) -> NSImage? {
        guard view.window != nil, view._element != nil, view.bounds.width > 0, view.bounds.height > 0,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(bitmap)
        return image
    }

    // MARK: Drops

    /// A drag is over the table: the data source says what a drop there
    /// would do, and the target it settled on is marked.
    func _dragMoved(_ info: any NSDraggingInfo) -> NSDragOperation {
        let point = convert(info.draggingLocation, from: nil)
        let operation = _validateDrop(info, at: point)
        _dragIsOver = !operation.isEmpty
        _showDropTarget()
        return operation
    }

    /// The drag left the table, was dropped or ended: nothing is marked.
    func _dragDidLeave() {
        _dragIsOver = false
        _showDropTarget()
    }

    /// Marks where the drag would drop: the row it would drop on, a line
    /// where it would drop between rows, or an outline around what is in
    /// view for the table as a whole.
    func _showDropTarget() {
        let target = _dragIsOver && draggingDestinationFeedbackStyle != .none ? _dropTarget : .none
        for (row, view) in _rowViews {
            if case .onRow(row, let indentation) = target {
                view.indentationForDropOperation = indentation
                view.isTargetForDropOperation = true
            } else {
                view.isTargetForDropOperation = false
            }
        }
        let frame: NSRect
        switch target {
        case .none, .onRow:
            _dropIndicator?.removeFromSuperview()
            _dropIndicator = nil
            return
        case .table:
            frame = visibleRect
        case .aboveRow(let row, let indentation):
            let count = _rowCount ?? 0
            let y = row < count ? rect(ofRow: row).minY : _rowsHeight
            let start = _metrics.padding + indentation
            frame = NSRect(x: start, y: y - 4, width: max(0, max(bounds.width, _columnsWidth) - start - _metrics.padding), height: 8)
        }
        let indicator = _dropIndicator ?? _NSTableDropIndicatorView(frame: frame)
        if _dropIndicator == nil {
            _dropIndicator = indicator
            addSubview(indicator)
        }
        if indicator.frame != frame { indicator.frame = frame }
        if indicator.outlinesTable != (target == .table) { indicator.outlinesTable = target == .table }
    }

    // MARK: Type selection

    /// The text a row is found by when the delegate gives none: the data
    /// source's object value for the column if it is text, else the text of
    /// the row's cell in that column, for a row that has its views.
    func _defaultTypeSelectString(column: NSTableColumn?, row: Int) -> String? {
        if let text = _askObjectValue(for: column, row: row) as? String { return text }
        guard let column, let index = _columns.firstIndex(where: { $0 === column }),
              let view = _rowViews[row]?.view(atColumn: index) else { return nil }
        return (view as? NSTableCellView)?.textField?.stringValue ?? (view as? NSTextField)?.stringValue
    }

    /// The first row from `start` round to `end` whose text starts with the
    /// search, whatever the case, or -1.
    func _defaultTypeSelectMatch(from start: Int, to end: Int, for search: String) -> Int {
        let count = numberOfRows
        guard count > 0, start >= 0, start < count else { return -1 }
        let wanted = search.lowercased()
        var row = start
        for _ in 0..<count {
            if let text = _askTypeSelectString(row: row), text.lowercased().hasPrefix(wanted) { return row }
            if row == end { break }
            row = (row + 1) % count
        }
        return -1
    }

    // MARK: Saving the columns

    private var _autosaveKey: String? {
        guard autosaveTableColumns, let name = autosaveName, !name.isEmpty else { return nil }
        return "NSTableView Columns " + name
    }

    /// Keeps the columns' order and widths in the user defaults, when the
    /// table autosaves its columns under a name.
    func _saveAutosavedColumns() {
        guard let key = _autosaveKey else { return }
        let saved: [[String: Any]] = _columns.map { ["Identifier": $0.identifier.rawValue, "Width": Double($0.width)] }
        UserDefaults.standard.set(saved, forKey: key)
    }

    /// Gives every column the place and the width that were saved.
    func _restoreAutosavedColumns() {
        guard let key = _autosaveKey, let saved = UserDefaults.standard.array(forKey: key) as? [[String: Any]] else { return }
        var ordered: [NSTableColumn] = []
        for entry in saved {
            guard let identifier = entry["Identifier"] as? String,
                  let column = _columns.first(where: { $0.identifier.rawValue == identifier }),
                  !ordered.contains(where: { $0 === column }) else { continue }
            if let width = entry["Width"] as? Double { column._setWidth(CGFloat(width), announcing: false) }
            ordered.append(column)
        }
        _columns = ordered + _columns.filter { column in !ordered.contains { $0 === column } }
        _columnsDidChange()
    }

    /// Gives a column that joins the table the width that was saved for it.
    func _restoreAutosavedColumn(_ column: NSTableColumn) {
        guard let key = _autosaveKey, let saved = UserDefaults.standard.array(forKey: key) as? [[String: Any]],
              let entry = saved.first(where: { $0["Identifier"] as? String == column.identifier.rawValue }),
              let width = entry["Width"] as? Double else { return }
        column._setWidth(CGFloat(width), announcing: false)
    }
}
