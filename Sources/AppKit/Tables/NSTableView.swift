import ShimSupport
import WSUPlatform

// A view-based table, as AppKit's: rows of views in columns, with a header,
// selection, keyboard navigation, dragging and drops.
//
// How it is built (Docs/runtime-architecture.md, "Tables"):
//
// - The table is the document view of a scroll view's clip view, flipped,
//   as wide as its columns and as high as its rows, and never smaller than
//   the clip view. Its header view is shown by the scroll view, above the
//   clip view.
// - Only the rows in view have views: an `NSTableRowView` for each, holding
//   the cell views the delegate gives. They are made when a row scrolls into
//   view and let go when it leaves; cell views with an identifier are kept
//   for `makeView(withIdentifier:owner:)` to hand out again.
// - The table draws nothing itself. A background view the size of what is
//   in view draws the background, the grid and the selected columns; each
//   row view draws its own selection.
// - Rows are loaded lazily: `reloadData()` only marks them, and the data
//   source is asked when the rows are next needed.
//
// An outline view is a table whose rows are the visible items of a tree:
// `NSOutlineView` overrides the hooks below that ask about rows.

/// Gives a table its `dataSource` and `delegate`. An outline view declares
/// its own, of its own protocols, over the same two slots.
@preconcurrency @MainActor public protocol _NSTableViewDelegateSlots: AnyObject {}

extension _NSTableViewDelegateSlots where Self: NSTableView {
    /// The object that supplies the rows. Not retained.
    public var dataSource: (any NSTableViewDataSource)? {
        get { _dataSourceSlot as? NSTableViewDataSource }
        set { _setDataSourceSlot(newValue) }
    }

    /// The object that supplies the views and hears of the user's actions.
    /// Not retained.
    public var delegate: (any NSTableViewDelegate)? {
        get { _delegateSlot as? NSTableViewDelegate }
        set { _setDelegateSlot(newValue) }
    }
}

/// A press of the primary button in a table, until its release.
struct _NSTablePress {
    var row: Int
    var column: Int
    /// In the table's coordinates.
    var location: NSPoint
    var clickCount: Int
    /// The row was selected with others when pressed: a release without a
    /// drag selects it alone.
    var selectsAloneOnRelease = false
    /// The row was selected when pressed with Command: a release without a
    /// drag takes it out of the selection.
    var deselectsOnRelease = false
    /// The pointer moved far enough to select by dragging.
    var isDragSelecting = false
}

/// Where a drag over a table would drop.
enum _NSTableDropTarget: Equatable {
    case none
    /// On the table as a whole.
    case table
    case onRow(Int, indentation: CGFloat)
    /// Between rows: above the row, or below the last when the row is the
    /// number of rows.
    case aboveRow(Int, indentation: CGFloat)
}

@preconcurrency @MainActor open class NSTableView: NSControl, NSUserInterfaceValidations, NSDraggingSource, _NSTableViewDelegateSlots {
    // MARK: Types

    public enum ColumnAutoresizingStyle: UInt, Sendable {
        case noColumnAutoresizing = 0
        case uniformColumnAutoresizingStyle = 1
        case sequentialColumnAutoresizingStyle = 2
        case reverseSequentialColumnAutoresizingStyle = 3
        case lastColumnOnlyAutoresizingStyle = 4
        case firstColumnOnlyAutoresizingStyle = 5
    }

    public struct GridLineStyle: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }

        public static let solidVerticalGridLineMask = GridLineStyle(rawValue: 1 << 0)
        public static let solidHorizontalGridLineMask = GridLineStyle(rawValue: 1 << 1)
        public static let dashedHorizontalGridLineMask = GridLineStyle(rawValue: 1 << 3)
    }

    public enum RowSizeStyle: Int, Sendable {
        case `default` = -1
        case custom = 0
        case small = 1
        case medium = 2
        case large = 3
    }

    public enum Style: Int, Sendable {
        case automatic = 0
        case fullWidth = 1
        case inset = 2
        case sourceList = 3
        case plain = 4
    }

    public enum SelectionHighlightStyle: Int, Sendable {
        case none = -1
        case regular = 0
        case sourceList = 1
    }

    public enum DraggingDestinationFeedbackStyle: Int, Sendable {
        case none = -1
        case regular = 0
        case sourceList = 1
        case gap = 2
    }

    public enum DropOperation: UInt, Sendable {
        case on = 0
        case above = 1
    }

    /// How rows come and go when inserted and removed. Nothing animates
    /// here: the change shows whole.
    public struct AnimationOptions: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }

        public static let effectFade = AnimationOptions(rawValue: 0x1)
        public static let effectGap = AnimationOptions(rawValue: 0x2)
        public static let slideUp = AnimationOptions(rawValue: 0x10)
        public static let slideDown = AnimationOptions(rawValue: 0x20)
        public static let slideLeft = AnimationOptions(rawValue: 0x30)
        public static let slideRight = AnimationOptions(rawValue: 0x40)
    }

    public enum RowActionEdge: Int, Sendable {
        case leading = 0
        case trailing = 1
    }

    public typealias AutosaveName = String

    /// The identifier `makeView(withIdentifier:owner:)` is asked for a row
    /// view with, when the delegate gives none.
    public nonisolated static let rowViewKey = NSUserInterfaceItemIdentifier("NSTableViewRowViewKey")

    open nonisolated class var selectionDidChangeNotification: NSNotification.Name {
        NSNotification.Name("NSTableViewSelectionDidChangeNotification")
    }

    open nonisolated class var selectionIsChangingNotification: NSNotification.Name {
        NSNotification.Name("NSTableViewSelectionIsChangingNotification")
    }

    open nonisolated class var columnDidMoveNotification: NSNotification.Name {
        NSNotification.Name("NSTableViewColumnDidMoveNotification")
    }

    open nonisolated class var columnDidResizeNotification: NSNotification.Name {
        NSNotification.Name("NSTableViewColumnDidResizeNotification")
    }

    // MARK: Creating a table

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        _backgroundView.table = self
        addSubview(_backgroundView)
        let header = NSTableHeaderView()
        header.tableView = self
        headerView = header
        _ = _NSTableActions.registered
    }

    public required init?(coder: NSCoder) { unimplemented() }

    /// A table is flipped: its first row is at the top.
    open override var isFlipped: Bool { true }

    open override var acceptsFirstResponder: Bool { true }

    // MARK: The data source and the delegate

    weak var _dataSourceSlot: AnyObject?
    weak var _delegateSlot: AnyObject?

    /// A new data source's rows are loaded when they are next needed.
    func _setDataSourceSlot(_ object: AnyObject?) {
        guard _dataSourceSlot !== object else { return }
        _dataSourceSlot = object
        reloadData()
    }

    func _setDelegateSlot(_ object: AnyObject?) {
        guard _delegateSlot !== object else { return }
        _delegateSlot = object
        reloadData()
    }

    /// Tables whose rows are archived with them come from nib files, which
    /// do not exist here.
    open var usesStaticContents: Bool {
        get { false }
        set { if newValue { unimplemented("NSTableView.usesStaticContents: static rows come from a nib file") } }
    }

    // MARK: Columns

    var _columns: [NSTableColumn] = []
    /// Each column's rectangle, hidden columns' empty; nil when out of date.
    var _columnRects: [NSRect]?

    open var tableColumns: [NSTableColumn] { _columns }
    open var numberOfColumns: Int { _columns.count }

    open func addTableColumn(_ tableColumn: NSTableColumn) {
        tableColumn.tableView?.removeTableColumn(tableColumn)
        tableColumn.tableView = self
        _columns.append(tableColumn)
        _restoreAutosavedColumn(tableColumn)
        _columnsDidChange()
    }

    open func removeTableColumn(_ tableColumn: NSTableColumn) {
        guard let index = _columns.firstIndex(where: { $0 === tableColumn }) else { return }
        _columns.remove(at: index)
        tableColumn.tableView = nil
        _selectedColumns = IndexSet(_selectedColumns.compactMap { $0 == index ? nil : ($0 > index ? $0 - 1 : $0) })
        if highlightedTableColumn === tableColumn { highlightedTableColumn = nil }
        _columnsDidChange()
    }

    /// Moves a column to another place among the columns, and tells the
    /// delegate and whoever observes the column-did-move notification.
    open func moveColumn(_ oldIndex: Int, toColumn newIndex: Int) {
        guard oldIndex != newIndex, _columns.indices.contains(oldIndex), _columns.indices.contains(newIndex) else { return }
        let selected = _selectedColumns.map { _columns[$0] }
        let column = _columns.remove(at: oldIndex)
        _columns.insert(column, at: newIndex)
        _selectedColumns = IndexSet(selected.compactMap { one in _columns.firstIndex { $0 === one } })
        _columnsDidChange()
        _announceColumn(type(of: self).columnDidMoveNotification, userInfo: ["NSOldColumn": oldIndex, "NSNewColumn": newIndex])
        _saveAutosavedColumns()
    }

    /// The index of the first column with the identifier, or -1.
    open func column(withIdentifier identifier: NSUserInterfaceItemIdentifier) -> Int {
        _columns.firstIndex { $0.identifier == identifier } ?? -1
    }

    open func tableColumn(withIdentifier identifier: NSUserInterfaceItemIdentifier) -> NSTableColumn? {
        _columns.first { $0.identifier == identifier }
    }

    open var allowsColumnReordering: Bool = true
    open var allowsColumnResizing: Bool = true {
        didSet { window?.invalidateCursorRects(for: headerView ?? self) }
    }

    open var columnAutoresizingStyle: ColumnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle {
        didSet { if columnAutoresizingStyle != oldValue { _setNeedsTile() } }
    }

    /// The column whose header is drawn highlighted: the one last clicked
    /// to sort by.
    open weak var highlightedTableColumn: NSTableColumn? {
        didSet { headerView?.needsDisplay = true }
    }

    private var _indicatorImages: [ObjectIdentifier: NSImage] = [:]

    open func indicatorImage(in tableColumn: NSTableColumn) -> NSImage? { _indicatorImages[ObjectIdentifier(tableColumn)] }

    open func setIndicatorImage(_ image: NSImage?, in tableColumn: NSTableColumn) {
        _indicatorImages[ObjectIdentifier(tableColumn)] = image
        headerView?.needsDisplay = true
    }

    /// The sort descriptors, first the one the rows are sorted by first. A
    /// click on the header of a column that has a prototype changes them;
    /// the data source is told and sorts its rows.
    open var sortDescriptors: [NSSortDescriptor] = [] {
        didSet {
            guard sortDescriptors != oldValue else { return }
            headerView?.needsDisplay = true
            _dataSourceSortDescriptorsDidChange(oldValue)
        }
    }

    // MARK: The header and the corner

    /// The view that shows the columns' titles, above the table in its
    /// scroll view. Nil for a table without a header.
    open var headerView: NSTableHeaderView? {
        didSet {
            guard headerView !== oldValue else { return }
            if oldValue?.tableView === self { oldValue?.tableView = nil }
            headerView?.tableView = self
            enclosingScrollView?._documentHeaderDidChange()
        }
    }

    /// The view where the header meets the vertical scroller on a Mac. The
    /// platform's scroll bars lie over the content, so it has no place and
    /// is never shown.
    open var cornerView: NSView?

    // MARK: Looks

    open var rowHeight: CGFloat = 17 {
        didSet { if rowHeight != oldValue { _rowGeometryDidChange() } }
    }

    open var intercellSpacing: NSSize = NSSize(width: 3, height: 2) {
        didSet { if intercellSpacing != oldValue { _rowGeometryDidChange() } }
    }

    /// Row heights worked out from the cells' constraints.
    open var usesAutomaticRowHeights: Bool {
        get { false }
        set { if newValue { unimplemented("NSTableView.usesAutomaticRowHeights: rows are as high as rowHeight or the delegate says") } }
    }

    open var backgroundColor: NSColor = .controlBackgroundColor {
        didSet {
            guard backgroundColor !== oldValue else { return }
            _backgroundView.needsDisplay = true
            headerView?.needsDisplay = true
        }
    }

    open var usesAlternatingRowBackgroundColors: Bool = false {
        didSet {
            guard usesAlternatingRowBackgroundColors != oldValue else { return }
            _backgroundView.needsDisplay = true
            for (row, view) in _rowViews { view.backgroundColor = _backgroundColor(forRow: row) }
        }
    }

    open var gridColor: NSColor = .gridColor {
        didSet { if gridColor !== oldValue { _gridDidChange() } }
    }

    open var gridStyleMask: GridLineStyle = [] {
        didSet { if gridStyleMask != oldValue { _gridDidChange() } }
    }

    open var selectionHighlightStyle: SelectionHighlightStyle = .regular {
        didSet {
            guard selectionHighlightStyle != oldValue else { return }
            for view in _rowViews.values { view.selectionHighlightStyle = selectionHighlightStyle }
        }
    }

    open var style: Style = .automatic {
        didSet { if style != oldValue { _styleDidChange() } }
    }

    /// The style in effect. An automatic style is full width in a scroll
    /// view with a border and inset otherwise.
    open var effectiveStyle: Style {
        guard style == .automatic else { return style }
        if let scroll = enclosingScrollView, scroll.borderType != .noBorder { return .fullWidth }
        return .inset
    }

    open var rowSizeStyle: RowSizeStyle = .custom {
        didSet { if rowSizeStyle != oldValue { _rowGeometryDidChange() } }
    }

    /// The row size style in effect: the default style is the medium one,
    /// the system's setting on a Mac.
    open var effectiveRowSizeStyle: RowSizeStyle { rowSizeStyle == .default ? .medium : rowSizeStyle }

    /// Group rows scroll with the others here: none floats over them.
    open var floatsGroupRows: Bool = true

    open var draggingDestinationFeedbackStyle: DraggingDestinationFeedbackStyle = .regular

    /// Swipes that uncover a row's actions do not exist on the platform.
    open var rowActionsVisible: Bool {
        get { false }
        set { if newValue { unimplemented("NSTableView.rowActionsVisible: the platform has no swipe that uncovers row actions") } }
    }

    // MARK: Selection settings

    open var allowsMultipleSelection: Bool = false
    open var allowsEmptySelection: Bool = true
    open var allowsColumnSelection: Bool = false
    open var allowsTypeSelect: Bool = true

    // MARK: Rows

    /// The number of rows, nil until the data source has been asked since
    /// the last reload.
    var _rowCount: Int?
    var _isLoadingRows = false
    /// What the selection was when the rows were marked for reloading, for
    /// a table whose selection follows its rows (`_selectionToken()`).
    var _reloadSelectionToken: Any?
    var _isUpdatingRows = false
    /// The row views are to be placed again: the table was laid out since
    /// they last were. Scrolling alone moves no row.
    var _rowLayoutIsStale = true
    /// The column whose edge the user is dragging.
    weak var _userResizedColumn: NSTableColumn?
    /// Where each row starts, and the last one ends, when rows differ in
    /// height; nil when every row is `rowHeight` high.
    var _rowOffsets: [CGFloat]?

    /// The number of rows. Asks the data source if the rows were reloaded
    /// since it was last asked.
    open var numberOfRows: Int {
        _loadRowsIfNeeded()
        return _rowCount ?? 0
    }

    /// Marks every row as needing to be loaded again: the data source is
    /// asked when the rows are next needed, and the views of the rows in
    /// view are made again at the next layout. The selection keeps the rows
    /// that are still there.
    open func reloadData() {
        _invalidateRows()
        _retireRowViews()
        _setNeedsTile()
    }

    /// Makes the views of some rows and columns again.
    open func reloadData(forRowIndexes rowIndexes: IndexSet, columnIndexes: IndexSet) {
        for row in rowIndexes {
            guard let rowView = _rowViews[row] else { continue }
            _fillCells(of: rowView, row: row, onlyColumns: columnIndexes)
        }
    }

    /// The data source's number of rows changed: the table asks for it
    /// again and keeps the views of the rows it has.
    open func noteNumberOfRowsChanged() {
        _invalidateRows()
        _setNeedsTile()
    }

    /// The heights of some rows changed: the delegate is asked again.
    open func noteHeightOfRows(withIndexesChanged indexSet: IndexSet) {
        guard _rowCount != nil else { return }
        _loadRowHeights()
        _setNeedsTile()
    }

    private var _updateDepth = 0

    /// Groups row insertions, removals and moves. Nothing animates here,
    /// so a group shows as each of its changes would alone.
    open func beginUpdates() { _updateDepth += 1 }
    open func endUpdates() { _updateDepth = max(0, _updateDepth - 1) }

    /// Tells the table that the data source has new rows at these places.
    open func insertRows(at indexes: IndexSet, withAnimation animationOptions: AnimationOptions = []) {
        guard let count = _rowCount else { return }
        var selection = _selectedRows
        for index in indexes { selection.shift(startingAt: index, by: 1) }
        _rowsDidChange(count: count + indexes.count, selection: selection)
    }

    /// Tells the table that the data source no longer has these rows.
    open func removeRows(at indexes: IndexSet, withAnimation animationOptions: AnimationOptions = []) {
        guard let count = _rowCount else { return }
        var selection = _selectedRows
        for index in indexes.reversed() {
            selection.remove(index)
            selection.shift(startingAt: index + 1, by: -1)
        }
        _rowsDidChange(count: max(0, count - indexes.count), selection: selection)
    }

    /// Tells the table that the data source moved a row.
    open func moveRow(at oldIndex: Int, to newIndex: Int) {
        guard let count = _rowCount, oldIndex != newIndex else { return }
        var selection = _selectedRows
        let wasSelected = selection.contains(oldIndex)
        selection.remove(oldIndex)
        selection.shift(startingAt: oldIndex + 1, by: -1)
        selection.shift(startingAt: newIndex, by: 1)
        if wasSelected { selection.insert(newIndex) }
        _rowsDidChange(count: count, selection: selection)
    }

    open func hideRows(at indexes: IndexSet, withAnimation rowAnimation: AnimationOptions = []) {
        unimplemented("NSTableView.hideRows(at:withAnimation:)")
    }

    open func unhideRows(at indexes: IndexSet, withAnimation rowAnimation: AnimationOptions = []) {
        unimplemented("NSTableView.unhideRows(at:withAnimation:)")
    }

    /// No row is hidden: hiding rows is not built.
    open var hiddenRowIndexes: IndexSet { IndexSet() }

    // MARK: What the data source and the delegate are asked
    //
    // An outline view overrides these, to ask its own data source and
    // delegate about items.

    func _dataSource(_ selector: Selector) -> (any NSTableViewDataSource)? {
        _objcMessageTarget(_dataSourceSlot as? NSTableViewDataSource, selector)
    }

    func _delegate(_ selector: Selector) -> (any NSTableViewDelegate)? {
        _objcMessageTarget(_delegateSlot as? NSTableViewDelegate, selector)
    }

    /// The number of rows the data source has now.
    func _askNumberOfRows() -> Int {
        _dataSource(_NSTableSelector.numberOfRows)?.numberOfRows(in: self) ?? 0
    }

    /// Whether the delegate may give rows heights of their own. When it is
    /// known not to, no row is asked about.
    var _delegateGivesRowHeights: Bool {
        _objcOptional(_delegateSlot as? NSTableViewDelegate, _NSTableSelector.heightOfRow) != nil
    }

    func _askHeight(ofRow row: Int) -> CGFloat {
        _delegate(_NSTableSelector.heightOfRow)?.tableView(self, heightOfRow: row) ?? rowHeight
    }

    func _askIsGroupRow(_ row: Int) -> Bool {
        _delegate(_NSTableSelector.isGroupRow)?.tableView(self, isGroupRow: row) ?? false
    }

    func _askView(for column: NSTableColumn?, row: Int) -> NSView? {
        _delegate(_NSTableSelector.viewFor)?.tableView(self, viewFor: column, row: row)
    }

    func _askRowView(forRow row: Int) -> NSTableRowView? {
        _delegate(_NSTableSelector.rowViewForRow)?.tableView(self, rowViewForRow: row)
    }

    /// The data source's value for a cell, when it may have one.
    func _askObjectValue(for column: NSTableColumn?, row: Int) -> Any? {
        guard let source = _objcOptional(_dataSourceSlot as? NSTableViewDataSource, _NSTableSelector.objectValue) else { return nil }
        return source.tableView(self, objectValueFor: column, row: row)
    }

    func _tellDidAdd(_ rowView: NSTableRowView, row: Int) {
        _delegate(_NSTableSelector.didAdd)?.tableView(self, didAdd: rowView, forRow: row)
    }

    func _tellDidRemove(_ rowView: NSTableRowView, row: Int) {
        _delegate(_NSTableSelector.didRemove)?.tableView(self, didRemove: rowView, forRow: row)
    }

    func _askSelectionShouldChange() -> Bool {
        _delegate(_NSTableSelector.selectionShouldChange)?.selectionShouldChange(in: self) ?? true
    }

    /// The rows the delegate lets the user select, of those proposed. With
    /// a delegate known to have `selectionIndexesForProposedSelection`,
    /// only that is asked, as Apple documents; otherwise each row the
    /// selection would gain is put to `shouldSelectRow` first.
    func _askSelection(proposed: IndexSet) -> IndexSet {
        guard let delegate = _delegateSlot as? NSTableViewDelegate else { return proposed }
        var rows = proposed
        if !_objcHasMethod(delegate, _NSTableSelector.selectionIndexes),
           let target = _delegate(_NSTableSelector.shouldSelectRow) {
            for row in proposed.subtracting(_selectedRows) where !target.tableView(self, shouldSelectRow: row) {
                rows.remove(row)
            }
        }
        if let target = _delegate(_NSTableSelector.selectionIndexes) {
            rows = target.tableView(self, selectionIndexesForProposedSelection: rows)
        }
        return rows
    }

    func _askShouldSelect(column: NSTableColumn) -> Bool {
        _delegate(_NSTableSelector.shouldSelectColumn)?.tableView(self, shouldSelect: column) ?? true
    }

    /// Posts a selection notification and tells the delegate, after it.
    func _announceSelection(_ name: NSNotification.Name) {
        let notification = Notification(name: name, object: self)
        NotificationCenter.default.post(notification)
        guard let delegate = _delegate(_delegateSelector(for: name)) else { return }
        if name == NSTableView.selectionDidChangeNotification {
            delegate.tableViewSelectionDidChange(notification)
        } else {
            delegate.tableViewSelectionIsChanging(notification)
        }
    }

    /// Posts a column notification and tells the delegate.
    func _announceColumn(_ name: NSNotification.Name, userInfo: [AnyHashable: Any]) {
        let notification = Notification(name: name, object: self, userInfo: userInfo)
        NotificationCenter.default.post(notification)
        guard let delegate = _delegate(_delegateSelector(for: name)) else { return }
        if name == NSTableView.columnDidMoveNotification {
            delegate.tableViewColumnDidMove(notification)
        } else {
            delegate.tableViewColumnDidResize(notification)
        }
    }

    func _tellMouseDownInHeader(of column: NSTableColumn) {
        _delegate(_NSTableSelector.mouseDownInHeader)?.tableView(self, mouseDownInHeaderOf: column)
    }

    func _tellDidClick(_ column: NSTableColumn) {
        _delegate(_NSTableSelector.didClick)?.tableView(self, didClick: column)
    }

    func _tellDidDrag(_ column: NSTableColumn) {
        _delegate(_NSTableSelector.didDrag)?.tableView(self, didDrag: column)
    }

    func _askShouldReorder(column: Int, to newColumn: Int) -> Bool {
        _delegate(_NSTableSelector.shouldReorderColumn)?.tableView(self, shouldReorderColumn: column, toColumn: newColumn) ?? true
    }

    func _askFittingWidth(ofColumn column: Int) -> CGFloat {
        _delegate(_NSTableSelector.sizeToFitWidth)?.tableView(self, sizeToFitWidthOfColumn: column)
            ?? _defaultFittingWidth(ofColumn: column)
    }

    func _askUserCanChangeVisibility(of column: NSTableColumn) -> Bool {
        _delegate(_NSTableSelector.userCanChangeVisibility)?.tableView(self, userCanChangeVisibilityOf: column) ?? false
    }

    func _tellUserDidChangeVisibility(of columns: [NSTableColumn]) {
        _delegate(_NSTableSelector.userDidChangeVisibility)?.tableView(self, userDidChangeVisibilityOf: columns)
    }

    func _dataSourceSortDescriptorsDidChange(_ old: [NSSortDescriptor]) {
        _dataSource(_NSTableSelector.sortDescriptorsDidChange)?.tableView(self, sortDescriptorsDidChange: old)
    }

    func _askPasteboardWriter(forRow row: Int) -> (any NSPasteboardWriting)? {
        _dataSource(_NSTableSelector.pasteboardWriter)?.tableView(self, pasteboardWriterForRow: row)
    }

    func _tellDraggingSession(_ session: NSDraggingSession, willBeginAt point: NSPoint, rows: IndexSet) {
        _dataSource(_NSTableSelector.sessionWillBegin)?
            .tableView(self, draggingSession: session, willBeginAt: point, forRowIndexes: rows)
    }

    func _tellDraggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        _dataSource(_NSTableSelector.sessionEnded)?
            .tableView(self, draggingSession: session, endedAt: point, operation: operation)
    }

    func _tellUpdateDraggingItems(_ info: any NSDraggingInfo) {
        _dataSource(_NSTableSelector.updateDraggingItems)?.tableView(self, updateDraggingItemsForDrag: info)
    }

    /// Proposes where a drag at a point of the table would drop, lets the
    /// data source answer and move the target, and returns its answer. The
    /// target it settled on is `_dropTarget`.
    func _validateDrop(_ info: any NSDraggingInfo, at point: NSPoint) -> NSDragOperation {
        let count = numberOfRows
        var row = self.row(at: point)
        var operation = DropOperation.on
        if row < 0 {
            // Past the last row: after it.
            row = count
            operation = .above
        } else {
            // The middle half of a row is the row; the quarters at its
            // edges are the gaps above and below it.
            let rect = self.rect(ofRow: row)
            if point.y < rect.minY + rect.height / 4 {
                operation = .above
            } else if point.y > rect.maxY - rect.height / 4 {
                operation = .above
                row += 1
            }
        }
        setDropRow(row, dropOperation: operation)
        guard let source = _dataSource(_NSTableSelector.validateDrop) else { return [] }
        return source.tableView(self, validateDrop: info, proposedRow: row, proposedDropOperation: operation)
    }

    /// Gives the data source the drop at the target the validation left.
    func _acceptDrop(_ info: any NSDraggingInfo) -> Bool {
        guard let source = _dataSource(_NSTableSelector.acceptDrop) else { return false }
        return source.tableView(self, acceptDrop: info, row: _dropRow, dropOperation: _dropOperation)
    }

    func _askTypeSelectString(row: Int) -> String? {
        let column = _columns.first { !$0.isHidden }
        guard let delegate = _delegate(_NSTableSelector.typeSelectString) else {
            return _defaultTypeSelectString(column: column, row: row)
        }
        return delegate.tableView(self, typeSelectStringFor: column, row: row)
    }

    func _askTypeSelectMatch(from start: Int, to end: Int, for search: String) -> Int {
        guard let delegate = _delegate(_NSTableSelector.nextTypeSelectMatch) else {
            return _defaultTypeSelectMatch(from: start, to: end, for: search)
        }
        return delegate.tableView(self, nextTypeSelectMatchFromRow: start, toRow: end, for: search)
    }

    func _askShouldTypeSelect(for event: NSEvent, search: String?) -> Bool {
        _delegate(_NSTableSelector.shouldTypeSelect)?.tableView(self, shouldTypeSelectFor: event, withCurrentSearch: search) ?? true
    }

    /// Where a column's cell starts and how wide it is in a row: the
    /// column's rectangle inside the spacing. An outline indents its
    /// outline column.
    func _cellSpan(column: Int, row: Int) -> (x: CGFloat, width: CGFloat) {
        let rect = self.rect(ofColumn: column)
        return (rect.minX + intercellSpacing.width / 2, max(0, rect.width - intercellSpacing.width))
    }

    /// Lets a subclass add to a row view the table made or is laying out:
    /// an outline places the row's disclosure button.
    func _decorate(_ rowView: NSTableRowView, row: Int) {}

    /// Called when the rows in view have been given their views.
    func _updateVisibleRowsDidFinish() {}

    /// The selection as something that survives the rows changing places:
    /// nil for a table, whose selection is its rows' numbers.
    func _selectionToken() -> Any? { nil }

    /// The rows a token from `_selectionToken()` stands for now, and
    /// whether they are all that it stood for.
    func _rows(forSelectionToken token: Any) -> (rows: IndexSet, isTheSame: Bool) { (IndexSet(), false) }

    // MARK: Views

    /// The views of the rows in view, by row.
    var _rowViews: [Int: NSTableRowView] = [:]
    /// Row views of rows that were reloaded, shown until the next layout
    /// replaces them.
    var _retiredRowViews: [NSTableRowView] = []
    /// Cell views that left the table, by identifier, for
    /// `makeView(withIdentifier:owner:)`.
    var _reusableViews: [NSUserInterfaceItemIdentifier: [NSView]] = [:]
    /// Rows whose views were asked for while out of view, and are kept
    /// until the rows in view next change.
    var _requestedRows: Set<Int> = []
    /// The rows that had views for being in view, when last looked.
    var _rowsLastInView = IndexSet()
    let _backgroundView = _NSTableBackgroundView(frame: .zero)
    var _dropIndicator: _NSTableDropIndicatorView?

    /// A view with the identifier that the table no longer shows, to be
    /// used again, or nil when it has none: the caller then makes one.
    /// Views come from nib files on a Mac; here only reuse gives one.
    open func makeView(withIdentifier identifier: NSUserInterfaceItemIdentifier, owner: Any?) -> NSView? {
        guard let view = _reusableViews[identifier]?.popLast() else { return nil }
        view.prepareForReuse()
        return view
    }

    /// The view of a row, or nil when the row has none: it is out of view
    /// and `makeIfNecessary` is false.
    open func rowView(atRow row: Int, makeIfNecessary: Bool) -> NSTableRowView? {
        guard row >= 0, row < numberOfRows else { return nil }
        _updateVisibleRows()
        if let view = _rowViews[row] { return view }
        guard makeIfNecessary else { return nil }
        _requestedRows.insert(row)
        return _addRowView(forRow: row)
    }

    /// The view of a cell, or nil.
    open func view(atColumn column: Int, row: Int, makeIfNecessary: Bool) -> NSView? {
        rowView(atRow: row, makeIfNecessary: makeIfNecessary)?.view(atColumn: column) as? NSView
    }

    /// Calls `handler` with each row view the table has, in row order.
    open func enumerateAvailableRowViews(_ handler: (NSTableRowView, Int) -> Void) {
        for row in _rowViews.keys.sorted() {
            if let view = _rowViews[row] { handler(view, row) }
        }
    }

    /// The row whose view holds `view`, or -1.
    open func row(for view: NSView) -> Int {
        var current: NSView? = view
        while let candidate = current {
            if let rowView = candidate as? NSTableRowView, rowView._tableView === self, _rowViews[rowView._row] === rowView {
                return rowView._row
            }
            current = candidate.superview
        }
        return -1
    }

    /// The column whose cell view holds `view`, or -1.
    open func column(for view: NSView) -> Int {
        var current: NSView? = view
        while let candidate = current, let parent = candidate.superview {
            if let rowView = parent as? NSTableRowView, rowView._tableView === self {
                if rowView._groupView === candidate { return 0 }
                return rowView._cellViews.firstIndex { $0 === candidate } ?? -1
            }
            current = parent
        }
        return -1
    }

    /// Called when a row view joins the table. For subclasses.
    open func didAdd(_ rowView: NSTableRowView, forRow row: Int) {}

    /// Called when a row view leaves the table. For subclasses.
    open func didRemove(_ rowView: NSTableRowView, forRow row: Int) {}

    // MARK: Geometry

    /// The rectangle of a column, with the spacing around its cells.
    open func rect(ofColumn column: Int) -> NSRect {
        let rects = _currentColumnRects()
        guard column >= 0, column < rects.count else { return .zero }
        var rect = rects[column]
        rect.size.height = max(bounds.height, _rowsHeight)
        return rect
    }

    /// The rectangle of a row, across the table, with the spacing between
    /// rows.
    open func rect(ofRow row: Int) -> NSRect {
        guard row >= 0, row < numberOfRows else { return .zero }
        let width = max(bounds.width, _columnsWidth)
        if let offsets = _rowOffsets {
            return NSRect(x: 0, y: offsets[row], width: width, height: offsets[row + 1] - offsets[row])
        }
        return NSRect(x: 0, y: CGFloat(row) * _rowPitch, width: width, height: _rowPitch)
    }

    /// The rows that touch a rectangle.
    open func rows(in rect: NSRect) -> NSRange {
        let count = numberOfRows
        guard count > 0, rect.height > 0, rect.maxY > 0, rect.minY < _rowsHeight else { return NSRange(location: 0, length: 0) }
        let first = _row(atY: max(rect.minY, 0)) ?? 0
        // The row that holds the rectangle's last point, which is just
        // inside its far edge.
        let last = _row(atY: min(rect.maxY, _rowsHeight).nextDown) ?? count - 1
        return NSRange(location: first, length: max(0, last - first + 1))
    }

    /// The columns that touch a rectangle.
    open func columnIndexes(in rect: NSRect) -> IndexSet {
        var result = IndexSet()
        for (index, column) in _currentColumnRects().enumerated() where !_columns[index].isHidden {
            if column.maxX > rect.minX, column.minX < rect.maxX { result.insert(index) }
        }
        return result
    }

    /// The column at a point, or -1.
    open func column(at point: NSPoint) -> Int {
        for (index, rect) in _currentColumnRects().enumerated() where !_columns[index].isHidden {
            if point.x >= rect.minX, point.x < rect.maxX { return index }
        }
        return -1
    }

    /// The row at a point, or -1 where there is none.
    open func row(at point: NSPoint) -> Int {
        guard point.x >= bounds.minX, point.x < max(bounds.maxX, _columnsWidth) else { return -1 }
        _loadRowsIfNeeded()
        return _row(atY: point.y) ?? -1
    }

    /// Where the view of a cell goes: the column's and the row's
    /// rectangles inside the spacing between cells.
    open func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        guard column >= 0, column < _columns.count, row >= 0, row < numberOfRows, !_columns[column].isHidden else { return .zero }
        let rowRect = rect(ofRow: row)
        let span = _cellSpan(column: column, row: row)
        return NSRect(x: span.x, y: rowRect.minY + intercellSpacing.height / 2, width: span.width,
                      height: max(0, rowRect.height - intercellSpacing.height))
    }

    /// Resizes the columns to fill the width in view, by the autoresizing
    /// style, and lays the table out.
    open override func sizeToFit() {
        _needsTile = true
        tile()
    }

    /// Makes the last column reach the edge of what is in view.
    open func sizeLastColumnToFit() {
        guard let last = _columns.last(where: { !$0.isHidden }) else { return }
        let available = (superview as? NSClipView)?.bounds.width ?? frame.width
        last._setWidth(last.width + available - _columnsWidth, announcing: false)
        _columnRects = nil
        _setNeedsTile()
    }

    private var _isTiling = false
    private var _needsTile = true
    /// The clip view's size the table was last laid out for.
    private var _tiledClipSize: NSSize?

    /// Lays the table out: asks for the rows if they were reloaded, sizes
    /// the columns to the width in view by the autoresizing style, makes
    /// the table as large as its columns and rows and no smaller than its
    /// clip view, and gives the rows in view their views.
    open func tile() {
        guard !_isTiling else { return }
        _isTiling = true
        _needsTile = false
        // The scroll view places the header first, which decides how much
        // of the clip view is left.
        enclosingScrollView?._documentHeaderDidChange()
        _loadRowsIfNeeded()
        let clip = superview as? NSClipView
        _tiledClipSize = clip?.bounds.size
        let available = clip?.bounds.width ?? frame.width
        if available > 0 { _autoresizeColumns(toFit: available) }
        let size = NSSize(width: max(_columnsWidth, clip != nil ? available : 0),
                          height: max(_rowsHeight, clip?.bounds.height ?? 0))
        if frame.size != size { setFrameSize(size) }
        _isTiling = false
        _rowLayoutIsStale = true
        _updateVisibleRows()
        if let row = _pendingScrollRow, let clip, clip.bounds.height > 0 {
            _pendingScrollRow = nil
            scrollRowToVisible(row)
        }
    }

    func _setNeedsTile() {
        _needsTile = true
        needsLayout = true
    }

    open override func layout() {
        super.layout()
        if _needsTile { tile() } else { _updateVisibleRows() }
    }

    open override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        _setNeedsTile()
        enclosingScrollView?._documentHeaderDidChange()
    }

    /// The row views are placed on the window's pixels, which changed size.
    open override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        _setNeedsTile()
    }

    /// The clip view around the table scrolled or changed size.
    override func _clipViewGeometryDidChange() {
        guard !_isTiling else { return }
        if let clip = superview as? NSClipView, clip.bounds.size != _tiledClipSize {
            tile()
        } else {
            _updateVisibleRows()
        }
    }

    // MARK: Scrolling

    /// A row to scroll into view once the table has a size to scroll in.
    private var _pendingScrollRow: Int?

    /// Scrolls the least that brings a row into view.
    open func scrollRowToVisible(_ row: Int) {
        guard row >= 0, row < numberOfRows else { return }
        guard let clip = superview as? NSClipView, clip.bounds.height > 0 else {
            _pendingScrollRow = row
            return
        }
        if _needsTile { tile() }
        let rect = self.rect(ofRow: row)
        var origin = clip.bounds.origin
        if rect.minY < clip.bounds.minY {
            origin.y = rect.minY
        } else if rect.maxY > clip.bounds.maxY {
            origin.y = rect.maxY - clip.bounds.height
        }
        _scrollClip(clip, to: origin)
    }

    /// Scrolls the least that brings a column into view.
    open func scrollColumnToVisible(_ column: Int) {
        guard column >= 0, column < _columns.count, let clip = superview as? NSClipView, clip.bounds.width > 0 else { return }
        let rect = self.rect(ofColumn: column)
        var origin = clip.bounds.origin
        if rect.minX < clip.bounds.minX {
            origin.x = rect.minX
        } else if rect.maxX > clip.bounds.maxX {
            origin.x = rect.maxX - clip.bounds.width
        }
        _scrollClip(clip, to: origin)
    }

    // MARK: Drawing

    /// Fills the part of the table in `clipRect` with the background
    /// colour and, when rows alternate, every other row's place with the
    /// alternate colour, past the last row too.
    open func drawBackground(inClipRect clipRect: NSRect) {
        if backgroundColor.alphaComponent > 0 {
            backgroundColor.setFill()
            NSBezierPath.fill(clipRect)
        }
        guard usesAlternatingRowBackgroundColors, _rowPitch > 0 else { return }
        // Rows have views that draw their own; this is the stripes below
        // the last row.
        let alternate = NSColor.alternatingContentBackgroundColors[1]
        alternate.setFill()
        var row = numberOfRows
        var y = _rowsHeight
        while y < clipRect.maxY {
            if row % 2 == 1, y + _rowPitch > clipRect.minY {
                NSBezierPath.fill(NSRect(x: clipRect.minX, y: y, width: clipRect.width, height: _rowPitch))
            }
            row += 1
            y += _rowPitch
        }
    }

    /// Draws the vertical grid lines in `clipRect`. Each row view draws the
    /// horizontal line under its row.
    open func drawGrid(inClipRect clipRect: NSRect) {
        guard gridStyleMask.contains(.solidVerticalGridLineMask) else { return }
        gridColor.setFill()
        for (index, rect) in _currentColumnRects().enumerated() where !_columns[index].isHidden {
            guard rect.maxX > clipRect.minX, rect.maxX <= clipRect.maxX else { continue }
            NSBezierPath.fill(NSRect(x: rect.maxX - 1, y: clipRect.minY, width: 1, height: clipRect.height))
        }
    }

    /// Draws the selected columns' highlight in `clipRect`. Selected rows
    /// are drawn by their row views.
    open func highlightSelection(inClipRect clipRect: NSRect) {
        guard !_selectedColumns.isEmpty, selectionHighlightStyle != .none else { return }
        let color: NSColor = _showsEmphasis ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
        color.setFill()
        for column in _selectedColumns {
            let rect = self.rect(ofColumn: column)
            NSBezierPath.fill(NSRect(x: rect.minX, y: clipRect.minY, width: rect.width, height: clipRect.height))
        }
    }

    /// Draws a row of a cell-based table. A view-based table's rows are
    /// views, which draw themselves.
    open func drawRow(_ row: Int, clipRect: NSRect) {}

    // MARK: Selection

    var _selectedRows = IndexSet()
    var _selectedColumns = IndexSet()
    /// Where a selection the user extends started, and where it reached.
    var _selectionAnchor = -1
    var _selectionLead = -1

    open var selectedRowIndexes: IndexSet {
        _loadRowsIfNeeded()
        return _selectedRows
    }

    /// The last selected row, or -1.
    open var selectedRow: Int { selectedRowIndexes.last ?? -1 }
    open var numberOfSelectedRows: Int { selectedRowIndexes.count }
    open func isRowSelected(_ row: Int) -> Bool { selectedRowIndexes.contains(row) }

    open var selectedColumnIndexes: IndexSet { _selectedColumns }
    open var selectedColumn: Int { _selectedColumns.last ?? -1 }
    open var numberOfSelectedColumns: Int { _selectedColumns.count }
    open func isColumnSelected(_ column: Int) -> Bool { _selectedColumns.contains(column) }

    /// Selects rows, in place of the selection or added to it. Rows the
    /// table does not have are left out; a table that allows one row to be
    /// selected takes the last. The delegate is not asked, and hears that
    /// the selection changed.
    open func selectRowIndexes(_ indexes: IndexSet, byExtendingSelection extend: Bool) {
        let count = numberOfRows
        var rows = (extend ? _selectedRows.union(indexes) : indexes).filteredIndexSet { $0 >= 0 && $0 < count }
        if !allowsMultipleSelection, rows.count > 1, let last = indexes.last ?? rows.last { rows = IndexSet(integer: last) }
        if let last = indexes.last, rows.contains(last) {
            _selectionAnchor = last
            _selectionLead = last
        }
        _setSelectedRows(rows)
    }

    open func selectColumnIndexes(_ indexes: IndexSet, byExtendingSelection extend: Bool) {
        var columns = (extend ? _selectedColumns.union(indexes) : indexes).filteredIndexSet { $0 >= 0 && $0 < _columns.count }
        if !allowsMultipleSelection, columns.count > 1, let last = indexes.last ?? columns.last { columns = IndexSet(integer: last) }
        _setSelectedColumns(columns)
    }

    open func deselectRow(_ row: Int) {
        guard _selectedRows.contains(row) else { return }
        var rows = _selectedRows
        rows.remove(row)
        _setSelectedRows(rows)
    }

    open func deselectColumn(_ column: Int) {
        guard _selectedColumns.contains(column) else { return }
        var columns = _selectedColumns
        columns.remove(column)
        _setSelectedColumns(columns)
    }

    /// Selects every row, if the table allows several and the delegate
    /// lets the selection change.
    open override func selectAll(_ sender: Any?) {
        guard allowsMultipleSelection, numberOfRows > 0 else { return }
        _userSelectRows(IndexSet(integersIn: 0..<numberOfRows))
    }

    /// Selects nothing, if the table allows that and the delegate lets the
    /// selection change.
    open func deselectAll(_ sender: Any?) {
        guard allowsEmptySelection, _askSelectionShouldChange() else { return }
        _setSelectedColumns(IndexSet())
        _setSelectedRows(IndexSet())
    }

    open func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == Selector("selectAll:") { return allowsMultipleSelection && numberOfRows > 0 }
        if item.action == Selector("deselectAll:") { return allowsEmptySelection }
        return true
    }

    // MARK: Clicks

    /// The row and the column of the click an action or a context menu is
    /// for: -1 where the click was on none, and outside both.
    open private(set) var clickedRow: Int = -1
    open private(set) var clickedColumn: Int = -1

    /// Sent to `target` when the user double-clicks a row.
    open var doubleAction: Selector?

    var _press: _NSTablePress?

    /// A click on a label, an image or the bare part of a cell is the
    /// row's: those views take no clicks, so the click comes up the
    /// responder chain to the table. A click in a control or in a view that
    /// takes it itself is that view's, and one in a text field that shows
    /// the platform's field (an editable one) is the field's: the platform
    /// gives it the keyboard before AppKit hears of the click, so a Mac's
    /// rule that the first click on such a field only selects its row does
    /// not hold here.
    ///
    /// Whether a view in a cell may become first responder: a control that
    /// is enabled may, and a text field that the user may edit or select
    /// in; a label and an image may not.
    open override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        guard let view = responder as? NSView, view !== self, view.isDescendant(of: self) else {
            return super.validateProposedFirstResponder(responder, for: event)
        }
        if let field = view as? NSTextField { return field.isEnabled && (field.isEditable || field.isSelectable) }
        if let image = view as? NSImageView { return image.isEnabled && image.isEditable }
        if let control = view as? NSControl { return control.isEnabled }
        return true
    }

    /// The context menu for a click, which is then the clicked row's: the
    /// table notes the row and the column under it first.
    open override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        clickedRow = row(at: point)
        clickedColumn = column(at: point)
        return super.menu(for: event)
    }

    /// Shows the context menu for the row under the pointer, which is
    /// outlined while the menu is open, with the rest of the selection when
    /// it is selected.
    open override func rightMouseDown(with event: NSEvent) {
        guard let menu = menu(for: event) else {
            _clearClick()
            return super.rightMouseDown(with: event)
        }
        let rows = clickedRow < 0 ? IndexSet() : (_selectedRows.contains(clickedRow) ? _selectedRows : IndexSet(integer: clickedRow))
        for row in rows { _rowViews[row]?._isContextTarget = true }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        for view in _rowViews.values { view._isContextTarget = false }
        _clearClick()
    }

    private func _clearClick() {
        clickedRow = -1
        clickedColumn = -1
    }

    /// A press selects as a Mac's does: a row alone, with Command a row
    /// more or less, with Shift the rows from where the selection started;
    /// a press on no row selects nothing. A press on a row that is selected
    /// with others leaves the selection alone until the release, so that
    /// the rows can be dragged together.
    open override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        // The click may have landed on a view of a cell, which is not the
        // table: the table takes the keyboard for itself.
        if let window, window.firstResponder !== self { window.makeFirstResponder(self) }
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        clickedRow = row
        clickedColumn = column(at: point)
        var press = _NSTablePress(row: row, column: clickedColumn, location: point, clickCount: event.clickCount)
        let flags = event.modifierFlags
        if row < 0 {
            if flags.isDisjoint(with: [.command, .shift]), allowsEmptySelection { _userSelectRows(IndexSet()) }
        } else if flags.contains(.command) {
            if _selectedRows.contains(row) {
                press.deselectsOnRelease = true
            } else {
                _userSelectRows(allowsMultipleSelection ? _selectedRows.union(IndexSet(integer: row)) : IndexSet(integer: row))
                (_selectionAnchor, _selectionLead) = (row, row)
            }
        } else if flags.contains(.shift), allowsMultipleSelection, _selectionAnchor >= 0, _selectionAnchor < numberOfRows {
            _userSelectRows(IndexSet(integersIn: min(_selectionAnchor, row)...max(_selectionAnchor, row)))
            _selectionLead = row
        } else if _selectedRows.contains(row) {
            press.selectsAloneOnRelease = _selectedRows.count > 1
            (_selectionAnchor, _selectionLead) = (row, row)
        } else {
            _userSelectRows(IndexSet(integer: row))
            (_selectionAnchor, _selectionLead) = (row, row)
        }
        _press = press
    }

    /// A press that moves drags the rows, if the data source writes them
    /// to the pasteboard; otherwise it selects the rows it passes over.
    open override func mouseDragged(with event: NSEvent) {
        guard var press = _press else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !press.isDragSelecting {
            let dx = point.x - press.location.x, dy = point.y - press.location.y
            guard dx * dx + dy * dy >= 9 else { return }
            if press.row >= 0, verticalMotionCanBeginDrag || abs(dx) >= abs(dy), _beginDraggingRows(for: press, event: event) {
                _press = nil
                _clearClick()
                return
            }
            press.isDragSelecting = true
            _press = press
        }
        let count = numberOfRows
        guard count > 0, press.row >= 0 else { return }
        let row = _row(atY: min(max(point.y, 0), _rowsHeight.nextDown)) ?? count - 1
        guard row != _selectionLead else { return }
        let anchor = _selectionAnchor >= 0 ? _selectionAnchor : press.row
        _announceSelection(type(of: self).selectionIsChangingNotification)
        _userSelectRows(allowsMultipleSelection ? IndexSet(integersIn: min(anchor, row)...max(anchor, row)) : IndexSet(integer: row))
        _selectionLead = row
        scrollRowToVisible(row)
    }

    /// The release ends the click: the selection settles, and the action
    /// is sent, or the double action for the second click of two.
    open override func mouseUp(with event: NSEvent) {
        guard let press = _press else { return }
        _press = nil
        if !press.isDragSelecting, press.row >= 0 {
            if press.deselectsOnRelease {
                var rows = _selectedRows
                rows.remove(press.row)
                if !rows.isEmpty || allowsEmptySelection { _userSelectRows(rows) }
            } else if press.selectsAloneOnRelease {
                _userSelectRows(IndexSet(integer: press.row))
            }
        }
        if press.clickCount == 2, let doubleAction {
            sendAction(doubleAction, to: target)
        } else if let action {
            sendAction(action, to: target)
        }
        _clearClick()
    }

    // MARK: Keys

    /// The arrow keys move the selection, with Shift extending it; Page Up,
    /// Page Down, Home and End scroll; keys that type select the row whose
    /// text starts with what was typed. Anything else goes on up the
    /// responder chain.
    open override func keyDown(with event: NSEvent) {
        guard isEnabled, !_handleKey(event) else { return }
        super.keyDown(with: event)
    }

    /// What `keyDown` does with a key, and whether it took it. An outline
    /// adds the left and right arrows.
    func _handleKey(_ event: NSEvent) -> Bool {
        guard let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch Int(scalar.value) {
        case NSUpArrowFunctionKey where flags.subtracting(.shift).isEmpty:
            _moveSelection(by: -1, extending: flags.contains(.shift))
        case NSDownArrowFunctionKey where flags.subtracting(.shift).isEmpty:
            _moveSelection(by: 1, extending: flags.contains(.shift))
        case NSHomeFunctionKey where flags.isEmpty:
            _scrollVertically(toFraction: 0)
        case NSEndFunctionKey where flags.isEmpty:
            _scrollVertically(toFraction: 1)
        case NSPageUpFunctionKey where flags.isEmpty:
            _scrollVertically(byPages: -1)
        case NSPageDownFunctionKey where flags.isEmpty:
            _scrollVertically(byPages: 1)
        default:
            return _typeSelect(event)
        }
        return true
    }

    private var _typeSelectSearch: (text: String, time: TimeInterval)?

    /// Selects the first row at or after the selection whose text starts
    /// with what the user has typed in the last second.
    private func _typeSelect(_ event: NSEvent) -> Bool {
        guard allowsTypeSelect, event.modifierFlags.isDisjoint(with: [.command, .control]),
              let typed = event.characters, _NSKeyBindings.types(typed), numberOfRows > 0 else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        let continuing = _typeSelectSearch.map { now - $0.time < 1 } ?? false
        // A lone space types nothing to search for.
        guard continuing || typed != " " else { return false }
        guard _askShouldTypeSelect(for: event, search: continuing ? _typeSelectSearch?.text : nil) else { return false }
        let search = (continuing ? _typeSelectSearch?.text ?? "" : "") + typed
        _typeSelectSearch = (search, now)
        let count = numberOfRows
        // A search going on looks from the selected row; a new one from
        // the row after it, so that the same letter steps through matches.
        let start = max(0, _selectedRows.first ?? 0) + (continuing || _selectedRows.isEmpty ? 0 : 1)
        let row = _askTypeSelectMatch(from: start % count, to: (start + count - 1) % count, for: search)
        if row >= 0, row < count {
            _userSelectRows(IndexSet(integer: row))
            (_selectionAnchor, _selectionLead) = (row, row)
            scrollRowToVisible(row)
        }
        return true
    }

    // MARK: Editing

    /// Makes the text field of a cell first responder, which starts editing
    /// it, with all of its text selected when `select` is true.
    open func editColumn(_ column: Int, row: Int, with event: NSEvent?, select: Bool) {
        guard let view = view(atColumn: column, row: row, makeIfNecessary: true) else { return }
        let field = (view as? NSTableCellView)?.textField ?? view as? NSTextField
        guard let field, field.isEditable, let window else { return }
        if select { field.selectText(nil) } else { window.makeFirstResponder(field) }
    }

    /// The row and the column of the text field being edited, or -1.
    open var editedRow: Int { _editedField.map { row(for: $0) } ?? -1 }
    open var editedColumn: Int { _editedField.map { column(for: $0) } ?? -1 }

    // MARK: First responder and emphasis

    /// The first responder moved to or from the table or a view in it: the
    /// rows' selection is drawn with or without emphasis.
    open override func _firstResponderDidChange() {
        super._firstResponderDidChange()
        _emphasisDidChange()
    }

    private var _windowObservers: [any NSObjectProtocol] = []

    open override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        for observer in _windowObservers { NotificationCenter.default.removeObserver(observer) }
        _windowObservers = []
    }

    /// In a window the table follows the window's key state, which decides
    /// the emphasis of its selection, and the end of the editing of its
    /// cells' text fields, after which it takes the keyboard back.
    open override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            _windowObservers.append(center.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?._emphasisDidChange() }
            })
        }
        _windowObservers.append(center.addObserver(forName: NSControl.textDidEndEditingNotification, object: nil, queue: nil) {
            [weak self] notification in
            let box = _UncheckedBox(notification.object as AnyObject?)
            let movement = notification.userInfo?[_NSTextMovement.key] as? Int ?? _NSTextMovement.other
            MainActor.assumeIsolated { self?._cellEditingDidEnd(box.value as? NSControl, movement: movement) }
        })
        _emphasisDidChange()
        _setNeedsTile()
    }

    // MARK: Dragging rows out

    /// Whether a vertical drag starts dragging rows. When false, only a
    /// drag that starts sideways does, and a vertical one selects rows.
    open var verticalMotionCanBeginDrag: Bool = true

    private var _sourceMaskLocal: NSDragOperation = .every
    private var _sourceMaskElsewhere: NSDragOperation = []

    /// What may be done with rows dragged from the table: inside the
    /// application (everything, until set) and in other applications
    /// (nothing, until set).
    open func setDraggingSourceOperationMask(_ mask: NSDragOperation, forLocal isLocal: Bool) {
        if isLocal { _sourceMaskLocal = mask } else { _sourceMaskElsewhere = mask }
    }

    /// Whether the rows may be dragged from a point. For subclasses.
    open func canDragRows(with rowIndexes: IndexSet, at mouseDownPoint: NSPoint) -> Bool { true }

    /// The image of rows being dragged: the first of them that is in view,
    /// as the window shows it. `dragImageOffset` is left as it is.
    open func dragImageForRows(with dragRows: IndexSet, tableColumns: [NSTableColumn], event dragEvent: NSEvent,
                               offset dragImageOffset: NSPointPointer) -> NSImage {
        for row in dragRows {
            if let rowView = _rowViews[row], let image = NSTableView._image(of: rowView) { return image }
        }
        return NSImage(size: NSSize(width: 1, height: 1))
    }

    /// The rows of the drag the table started, while it lasts.
    var _draggedRows = IndexSet()

    open func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? _sourceMaskLocal : _sourceMaskElsewhere
    }

    open func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        _tellDraggingSession(session, willBeginAt: screenPoint, rows: _draggedRows)
    }

    open func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        _draggedRows = IndexSet()
        _tellDraggingSession(session, endedAt: screenPoint, operation: operation)
    }

    // MARK: Drops

    var _dropTarget = _NSTableDropTarget.none
    /// A drag is over the table: its target is marked.
    var _dragIsOver = false
    var _dropRow = -1
    var _dropOperation = DropOperation.on

    /// Moves the target of the drop being validated: on a row, on the
    /// table as a whole (row -1, on), or above a row (the number of rows
    /// for below the last).
    open func setDropRow(_ row: Int, dropOperation: DropOperation) {
        _dropRow = row
        _dropOperation = dropOperation
        let count = numberOfRows
        switch dropOperation {
        case .on: _dropTarget = row >= 0 && row < count ? .onRow(row, indentation: 0) : .table
        case .above: _dropTarget = .aboveRow(min(max(row, 0), count), indentation: 0)
        }
    }

    open override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { _dragMoved(sender) }
    open override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { _dragMoved(sender) }

    open override func draggingExited(_ sender: (any NSDraggingInfo)?) { _dragDidLeave() }

    open override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        // The target is the one the last validation left; a destination
        // sent no update before the drop is validated now.
        if !_dragIsOver, _dragMoved(sender).isEmpty { return false }
        let accepted = _acceptDrop(sender)
        _dragDidLeave()
        return accepted
    }

    open override func draggingEnded(_ sender: any NSDraggingInfo) { _dragDidLeave() }

    open override func updateDraggingItemsForDrag(_ sender: (any NSDraggingInfo)?) {
        if let sender { _tellUpdateDraggingItems(sender) }
    }

    // MARK: Saving the columns

    /// The name the columns' order and widths are kept under in the user
    /// defaults, when `autosaveTableColumns` is on.
    open var autosaveName: AutosaveName? {
        didSet { _restoreAutosavedColumns() }
    }

    open var autosaveTableColumns: Bool = false {
        didSet { if autosaveTableColumns { _restoreAutosavedColumns() } }
    }

    // MARK: Accessibility

    open override func isAccessibilityElement() -> Bool { true }
    open override func accessibilityRole() -> NSAccessibility.Role? { _accessibility.role ?? .table }

    /// The views of the rows the table has views for: the rows in view.
    open func accessibilityRows() -> [NSTableRowView] {
        _updateVisibleRows()
        return _rowViews.keys.sorted().compactMap { _rowViews[$0] }
    }

    open func accessibilityVisibleRows() -> [NSTableRowView] { accessibilityRows() }

    open func accessibilitySelectedRows() -> [NSTableRowView] {
        accessibilityRows().filter(\.isSelected)
    }

    /// Selects the rows of the given row views.
    open func setAccessibilitySelectedRows(_ selectedRows: [NSTableRowView]) {
        _userSelectRows(IndexSet(selectedRows.compactMap { $0._tableView === self && $0._row >= 0 ? $0._row : nil }))
    }

    open func accessibilityColumns() -> [NSTableColumn] { _columns.filter { !$0.isHidden } }
    open func accessibilityHeader() -> NSTableHeaderView? { headerView }
    open func accessibilityRowCount() -> Int { numberOfRows }
    open func accessibilityColumnCount() -> Int { accessibilityColumns().count }
}
