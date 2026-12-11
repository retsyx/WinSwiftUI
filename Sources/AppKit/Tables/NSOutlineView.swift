import ShimSupport
import WSUPlatform

// An outline view: a table whose rows are the items of a tree that are in
// view, each indented to its level, with a disclosure button on the items
// that can be expanded.
//
// The outline keeps an entry for every item it has asked its data source
// for: the top level, and the children of expanded items. Items are known by
// identity, as AppKit knows them: an object that is hashable (any NSObject)
// by its own equality, any other object by its address. Which items are
// expanded is kept by item, so an item that is expanded again after its
// parent was collapsed, or that the data source gives again after a reload,
// shows as it was.
//
// Items are loaded lazily, as a table's rows are: `reloadData()` only marks
// them, and the data source is asked when rows are next needed (when the
// outline is laid out, or `numberOfRows`, `row(forItem:)`, `item(atRow:)`
// or `expandItem(_:)` is called). The children of an item that is not
// expanded are not asked for until it is.

/// What the outline knows an item by.
enum _NSOutlineItemKey: Hashable {
    case value(AnyHashable)
    case object(ObjectIdentifier)

    init(_ item: Any) {
        if let hashable = item as? AnyHashable {
            self = .value(hashable)
        } else {
            self = .object(ObjectIdentifier(item as AnyObject))
        }
    }
}

/// An item the outline has asked for, in the tree it shows.
final class _NSOutlineEntry {
    /// Nil for the root, which stands for the outline itself.
    let item: Any?
    let key: _NSOutlineItemKey?
    weak var parent: _NSOutlineEntry?
    /// Nil until the data source has been asked for them.
    var children: [_NSOutlineEntry]?
    var isExpandable = false
    var isExpanded = false
    /// 0 for the top level; -1 for the root.
    var level = -1
    /// The entry's row, or -1 while an ancestor is collapsed.
    var row = -1

    init(item: Any?) {
        self.item = item
        key = item.map { _NSOutlineItemKey($0) }
    }

    func isDescendant(of other: _NSOutlineEntry) -> Bool {
        var entry = parent
        while let current = entry {
            if current === other { return true }
            entry = current.parent
        }
        return false
    }
}

/// The button that opens and closes an item of an outline: a chevron that
/// points along the row while the item is closed and down while it is open.
/// It draws itself, so that it is as small as a Mac's.
final class _NSOutlineDisclosureButton: NSButton {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = NSOutlineView.disclosureButtonIdentifier
        setButtonType(.pushOnPushOff)
        bezelStyle = .disclosure
        isBordered = false
        title = ""
        refusesFirstResponder = true
        setAccessibilityRole(.disclosureTriangle)
    }

    required init?(coder: NSCoder) { unimplemented() }

    /// No platform control shows it.
    override func _makeShownElement() -> (any PlatformElement)? { nil }

    /// To assistive technology it is a button, pressed by its action.
    override func _elementDidAttach() {
        super._elementDidAttach()
        guard let element = _element else { return }
        element.input.accessibilityActivated = { [weak self] in self?._userClicked() }
        element.accessibility.hasAction = true
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 13, height: 13) }

    override func draw(_ dirtyRect: NSRect) {
        let size: CGFloat = 6
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let path = NSBezierPath()
        if state == .off {
            // Along the row: to the right.
            path.move(to: NSPoint(x: center.x - size / 4, y: center.y - size / 2))
            path.line(to: NSPoint(x: center.x + size / 4, y: center.y))
            path.line(to: NSPoint(x: center.x - size / 4, y: center.y + size / 2))
        } else {
            // Down, whichever way the view's y runs.
            let tip = isFlipped ? size / 4 : -size / 4
            path.move(to: NSPoint(x: center.x - size / 2, y: center.y - tip))
            path.line(to: NSPoint(x: center.x, y: center.y + tip))
            path.line(to: NSPoint(x: center.x + size / 2, y: center.y - tip))
        }
        path.lineWidth = 1.5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        (isHighlighted ? NSColor.labelColor : NSColor.secondaryLabelColor).setStroke()
        path.stroke()
    }

    private var isPressed = false

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        isHighlighted = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isPressed else { return }
        isPressed = false
        isHighlighted = false
        needsDisplay = true
        if bounds.insetBy(dx: -3, dy: -3).contains(convert(event.locationInWindow, from: nil)) { _userClicked() }
    }
}

@preconcurrency @MainActor open class NSOutlineView: NSTableView {
    /// The identifier `makeView(withIdentifier:owner:)` is asked for an
    /// item's disclosure button with. A subclass may return its own button;
    /// the outline sets its target and action.
    public nonisolated static let disclosureButtonIdentifier = NSUserInterfaceItemIdentifier("NSOutlineViewDisclosureButtonKey")
    public nonisolated static let showHideButtonIdentifier = NSUserInterfaceItemIdentifier("NSOutlineViewShowHideButtonKey")

    open nonisolated override class var selectionDidChangeNotification: NSNotification.Name {
        NSNotification.Name("NSOutlineViewSelectionDidChangeNotification")
    }

    open nonisolated override class var selectionIsChangingNotification: NSNotification.Name {
        NSNotification.Name("NSOutlineViewSelectionIsChangingNotification")
    }

    open nonisolated override class var columnDidMoveNotification: NSNotification.Name {
        NSNotification.Name("NSOutlineViewColumnDidMoveNotification")
    }

    open nonisolated override class var columnDidResizeNotification: NSNotification.Name {
        NSNotification.Name("NSOutlineViewColumnDidResizeNotification")
    }

    public nonisolated static let itemWillExpandNotification = NSNotification.Name("NSOutlineViewItemWillExpandNotification")
    public nonisolated static let itemDidExpandNotification = NSNotification.Name("NSOutlineViewItemDidExpandNotification")
    public nonisolated static let itemWillCollapseNotification = NSNotification.Name("NSOutlineViewItemWillCollapseNotification")
    public nonisolated static let itemDidCollapseNotification = NSNotification.Name("NSOutlineViewItemDidCollapseNotification")

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        _root.isExpanded = true
        _root.isExpandable = true
    }

    public required init?(coder: NSCoder) { unimplemented() }

    // MARK: The data source and the delegate

    /// The object that supplies the items. Not retained.
    open var dataSource: (any NSOutlineViewDataSource)? {
        get { _dataSourceSlot as? NSOutlineViewDataSource }
        set { _setDataSourceSlot(newValue) }
    }

    /// The object that supplies the views and hears of the user's actions.
    /// Not retained.
    open var delegate: (any NSOutlineViewDelegate)? {
        get { _delegateSlot as? NSOutlineViewDelegate }
        set { _setDelegateSlot(newValue) }
    }

    private func _outlineDataSource(_ selector: Selector) -> (any NSOutlineViewDataSource)? {
        _objcMessageTarget(_dataSourceSlot as? NSOutlineViewDataSource, selector)
    }

    private func _outlineDelegate(_ selector: Selector) -> (any NSOutlineViewDelegate)? {
        _objcMessageTarget(_delegateSlot as? NSOutlineViewDelegate, selector)
    }

    // MARK: The outline column

    /// The column whose cells are indented and carry the disclosure
    /// buttons. The first column when none was set.
    open var outlineTableColumn: NSTableColumn? {
        didSet { if outlineTableColumn !== oldValue { _columnsDidChange() } }
    }

    private var _outlineColumnIndex: Int? {
        if let outlineTableColumn, let index = tableColumns.firstIndex(where: { $0 === outlineTableColumn }) { return index }
        return tableColumns.firstIndex { !$0.isHidden }
    }

    open var indentationPerLevel: CGFloat = 16 {
        didSet { if indentationPerLevel != oldValue { _setNeedsTile() } }
    }

    /// Whether the disclosure button is indented with its cell, or stays at
    /// the column's leading edge.
    open var indentationMarkerFollowsCell: Bool = true {
        didSet { if indentationMarkerFollowsCell != oldValue { _setNeedsTile() } }
    }

    /// Whether the outline column is widened to fit the cells of items the
    /// user uncovers by expanding one.
    open var autoresizesOutlineColumn: Bool = true

    /// Whether the outline saves which items are expanded under its
    /// autosave name. It asks the data source for each item's persistent
    /// object, and for the items again when the outline is next made.
    open var autosaveExpandedItems: Bool = false {
        didSet { if autosaveExpandedItems { _restoreExpandedItems() } }
    }

    /// The outline keeps the items it was given, as AppKit's does for apps
    /// built since OS X 10.9. It always does here.
    open var stronglyReferencesItems: Bool {
        get { true }
        set { if !newValue { unimplemented("NSOutlineView.stronglyReferencesItems = false: the outline keeps its items") } }
    }

    /// The width a disclosure button's place takes at the start of a cell.
    private static let _disclosureWidth: CGFloat = 16

    /// Where the disclosure button of a row goes, in the outline's
    /// coordinates. Empty for a row whose item cannot be expanded.
    open func frameOfOutlineCell(atRow row: Int) -> NSRect {
        guard row >= 0, row < _rows.count, _rows[row].isExpandable, let column = _outlineColumnIndex else { return .zero }
        let rowRect = rect(ofRow: row)
        let start = super._cellSpan(column: column, row: row).x
        let indent = indentationMarkerFollowsCell ? CGFloat(_rows[row].level) * indentationPerLevel : 0
        return NSRect(x: start + indent, y: rowRect.minY, width: NSOutlineView._disclosureWidth, height: rowRect.height)
    }

    /// The outline column's cells start after the indentation of their
    /// level and the disclosure button's place, which every row keeps so
    /// that items line up whether or not they can be expanded.
    override func _cellSpan(column: Int, row: Int) -> (x: CGFloat, width: CGFloat) {
        let span = super._cellSpan(column: column, row: row)
        guard column == _outlineColumnIndex, row >= 0, row < _rows.count else { return span }
        let indent = CGFloat(_rows[row].level) * indentationPerLevel + NSOutlineView._disclosureWidth
        return (span.x + indent, max(0, span.width - indent))
    }

    // MARK: The tree

    private let _root = _NSOutlineEntry(item: nil)
    /// The entries of the items the outline has asked for, by item.
    private var _entries: [_NSOutlineItemKey: _NSOutlineEntry] = [:]
    /// The entries in view, by row.
    private var _rows: [_NSOutlineEntry] = []
    /// The items that are expanded, or will be when they are next shown.
    private var _expanded: Set<_NSOutlineItemKey> = []

    private func _entry(for item: Any?) -> _NSOutlineEntry? {
        guard let item else { return _root }
        return _entries[_NSOutlineItemKey(item)]
    }

    /// Asks the data source for an entry's children, and for the children
    /// of those that are expanded. An item the outline already had an entry
    /// for keeps it, so that what was selected stays so.
    private func _loadChildren(of entry: _NSOutlineEntry, reusing old: [_NSOutlineItemKey: _NSOutlineEntry]) {
        let source = _outlineDataSource(_NSOutlineSelector.numberOfChildren)
        let count = max(0, source?.outlineView(self, numberOfChildrenOfItem: entry.item) ?? 0)
        var children: [_NSOutlineEntry] = []
        children.reserveCapacity(count)
        for index in 0..<count {
            guard let item = _outlineDataSource(_NSOutlineSelector.child)?.outlineView(self, child: index, ofItem: entry.item) else { break }
            let key = _NSOutlineItemKey(item)
            let child = old[key] ?? _NSOutlineEntry(item: item)
            child.parent = entry
            child.level = entry.level + 1
            child.row = -1
            child.isExpandable = _outlineDataSource(_NSOutlineSelector.isItemExpandable)?.outlineView(self, isItemExpandable: item) ?? false
            child.isExpanded = child.isExpandable && _expanded.contains(key)
            _entries[key] = child
            if child.isExpanded { _loadChildren(of: child, reusing: old) } else { child.children = nil }
            children.append(child)
        }
        entry.children = children
    }

    /// Forgets the entries below an entry.
    private func _removeEntries(below entry: _NSOutlineEntry) {
        for child in entry.children ?? [] {
            _removeEntries(below: child)
            child.row = -1
            if let key = child.key, _entries[key] === child { _entries[key] = nil }
        }
        entry.children = nil
    }

    /// Numbers the entries in view as rows.
    private func _flatten() {
        for entry in _rows { entry.row = -1 }
        _rows = []
        func visit(_ entry: _NSOutlineEntry) {
            for child in entry.children ?? [] {
                child.row = _rows.count
                _rows.append(child)
                if child.isExpanded { visit(child) }
            }
        }
        visit(_root)
    }

    /// The rows were marked for reloading: the whole tree in view is asked
    /// for again. Items that are not in it any more are no longer expanded.
    override func _askNumberOfRows() -> Int {
        let old = _entries
        _entries = [:]
        _root.children = nil
        _loadChildren(of: _root, reusing: old)
        _expanded = Set(_entries.values.compactMap { $0.isExpanded ? $0.key : nil })
        _flatten()
        return _rows.count
    }

    /// Changes the tree in view and brings the rows and the selection up
    /// to date: what was selected stays selected where it is still in view,
    /// and when collapsing an item hides selected ones, the item is
    /// selected in their place, as a Mac's outline does.
    private func _changeTree(collapsing: _NSOutlineEntry? = nil, _ change: () -> Void) {
        let selected = _selectedRows.compactMap { $0 < _rows.count ? _rows[$0] : nil }
        let anchor = _selectionAnchor >= 0 && _selectionAnchor < _rows.count ? _rows[_selectionAnchor] : nil
        let lead = _selectionLead >= 0 && _selectionLead < _rows.count ? _rows[_selectionLead] : nil
        change()
        _flatten()
        var selection = IndexSet(selected.compactMap { $0.row >= 0 ? $0.row : nil })
        var isTheSame = selection.count == selected.count
        if let collapsing, collapsing.row >= 0, !selection.contains(collapsing.row),
           selected.contains(where: { $0.row < 0 && $0.isDescendant(of: collapsing) }) {
            selection.insert(collapsing.row)
            isTheSame = false
        }
        _selectionAnchor = anchor?.row ?? -1
        _selectionLead = lead?.row ?? -1
        // The same items at other rows are no change of selection.
        _rowsDidChange(count: _rows.count, selection: selection, selectionIsTheSame: isTheSame)
    }

    /// An outline's selection follows its items when the rows are reloaded.
    override func _selectionToken() -> Any? {
        _selectedRows.compactMap { $0 < _rows.count ? _rows[$0].key : nil }
    }

    override func _rows(forSelectionToken token: Any) -> (rows: IndexSet, isTheSame: Bool) {
        guard let keys = token as? [_NSOutlineItemKey] else { return (IndexSet(), false) }
        let rows = IndexSet(keys.compactMap { key in _entries[key].flatMap { $0.row >= 0 ? $0.row : nil } })
        return (rows, rows.count == keys.count)
    }

    // MARK: Items and rows

    /// The item at a row, or nil.
    open func item(atRow row: Int) -> Any? {
        _loadRowsIfNeeded()
        return row >= 0 && row < _rows.count ? _rows[row].item : nil
    }

    /// The row of an item, or -1 for an item that is not in view: one the
    /// outline does not know, or inside an item that is not expanded.
    open func row(forItem item: Any?) -> Int {
        _loadRowsIfNeeded()
        guard let item else { return -1 }
        return _entries[_NSOutlineItemKey(item)]?.row ?? -1
    }

    /// How deep an item is: 0 at the top level, -1 for an item the outline
    /// does not know.
    open func level(forItem item: Any?) -> Int {
        _loadRowsIfNeeded()
        guard let item else { return -1 }
        return _entries[_NSOutlineItemKey(item)]?.level ?? -1
    }

    open func level(forRow row: Int) -> Int {
        _loadRowsIfNeeded()
        return row >= 0 && row < _rows.count ? _rows[row].level : -1
    }

    /// The item an item is a child of, or nil for a top-level item.
    open func parent(forItem item: Any?) -> Any? {
        _loadRowsIfNeeded()
        guard let item else { return nil }
        return _entries[_NSOutlineItemKey(item)]?.parent?.item
    }

    /// An item's place among its parent's children, or -1.
    open func childIndex(forItem item: Any) -> Int {
        _loadRowsIfNeeded()
        guard let entry = _entries[_NSOutlineItemKey(item)], let siblings = entry.parent?.children else { return -1 }
        return siblings.firstIndex { $0 === entry } ?? -1
    }

    /// The number of children of an item, or of the top level for nil: what
    /// the outline has loaded, or else what the data source says.
    open func numberOfChildren(ofItem item: Any?) -> Int {
        _loadRowsIfNeeded()
        if let children = _entry(for: item)?.children { return children.count }
        return _outlineDataSource(_NSOutlineSelector.numberOfChildren)?.outlineView(self, numberOfChildrenOfItem: item) ?? 0
    }

    open func child(_ index: Int, ofItem item: Any?) -> Any? {
        _loadRowsIfNeeded()
        if let children = _entry(for: item)?.children { return index >= 0 && index < children.count ? children[index].item : nil }
        guard index >= 0, index < numberOfChildren(ofItem: item) else { return nil }
        return _outlineDataSource(_NSOutlineSelector.child)?.outlineView(self, child: index, ofItem: item)
    }

    /// Whether an item can be expanded.
    open func isExpandable(_ item: Any?) -> Bool {
        guard let item else { return false }
        if let entry = _entries[_NSOutlineItemKey(item)] { return entry.isExpandable }
        return _outlineDataSource(_NSOutlineSelector.isItemExpandable)?.outlineView(self, isItemExpandable: item) ?? false
    }

    /// Whether an item is expanded.
    open func isItemExpanded(_ item: Any?) -> Bool {
        guard let item else { return true }
        return _expanded.contains(_NSOutlineItemKey(item))
    }

    // MARK: Expanding and collapsing

    open func expandItem(_ item: Any?) { expandItem(item, expandChildren: false) }

    /// Expands an item the outline knows that can be expanded, and with
    /// `expandChildren` everything below it; nil stands for the top level.
    /// An item the outline has not been given (inside an item that is not
    /// expanded) is left alone. The delegate may refuse, and hears before
    /// and after.
    open func expandItem(_ item: Any?, expandChildren: Bool) {
        _loadRowsIfNeeded()
        guard let entry = _entry(for: item) else { return }
        _expand(entry, children: expandChildren)
    }

    private func _expand(_ entry: _NSOutlineEntry, children: Bool) {
        if let item = entry.item, let key = entry.key {
            guard entry.isExpandable else { return }
            if !entry.isExpanded {
                guard _outlineDelegate(_NSOutlineSelector.shouldExpandItem)?.outlineView(self, shouldExpandItem: item) ?? true else { return }
                _announceItem(NSOutlineView.itemWillExpandNotification, item) { $0.outlineViewItemWillExpand($1) }
                _changeTree {
                    entry.isExpanded = true
                    _expanded.insert(key)
                    _loadChildren(of: entry, reusing: _entries)
                }
                _announceItem(NSOutlineView.itemDidExpandNotification, item) { $0.outlineViewItemDidExpand($1) }
                if autoresizesOutlineColumn { _needsOutlineColumnFit = true }
                _saveExpandedItems()
            }
        }
        if children {
            for child in entry.children ?? [] { _expand(child, children: true) }
        }
    }

    open func collapseItem(_ item: Any?) { collapseItem(item, collapseChildren: false) }

    /// Collapses an expanded item, and with `collapseChildren` everything
    /// below it first. The delegate may refuse, and hears before and after.
    open func collapseItem(_ item: Any?, collapseChildren: Bool) {
        _loadRowsIfNeeded()
        guard let entry = _entry(for: item) else { return }
        _collapse(entry, children: collapseChildren)
    }

    private func _collapse(_ entry: _NSOutlineEntry, children: Bool) {
        if children {
            for child in entry.children ?? [] { _collapse(child, children: true) }
        }
        guard let item = entry.item, let key = entry.key, entry.isExpanded else { return }
        guard _outlineDelegate(_NSOutlineSelector.shouldCollapseItem)?.outlineView(self, shouldCollapseItem: item) ?? true else { return }
        _announceItem(NSOutlineView.itemWillCollapseNotification, item) { $0.outlineViewItemWillCollapse($1) }
        _changeTree(collapsing: entry) {
            entry.isExpanded = false
            _expanded.remove(key)
            _removeEntries(below: entry)
        }
        _announceItem(NSOutlineView.itemDidCollapseNotification, item) { $0.outlineViewItemDidCollapse($1) }
        _saveExpandedItems()
    }

    private func _announceItem(_ name: NSNotification.Name, _ item: Any,
                               _ tellDelegate: (any NSOutlineViewDelegate, Notification) -> Void) {
        let notification = Notification(name: name, object: self, userInfo: ["NSObject": item])
        NotificationCenter.default.post(notification)
        if let delegate = _outlineDelegate(_delegateSelector(for: name)) { tellDelegate(delegate, notification) }
    }

    /// The user clicked a row's disclosure button: its item opens or
    /// closes, with everything below it when Option is held.
    func _disclosureClicked(_ sender: Any?) {
        guard let button = sender as? NSView else { return }
        let row = self.row(for: button)
        guard row >= 0, row < _rows.count, let item = _rows[row].item else { return }
        let deep = NSApplication.shared.currentEvent?.modifierFlags.contains(.option) ?? false
        if _rows[row].isExpanded {
            collapseItem(item, collapseChildren: deep)
        } else {
            expandItem(item, expandChildren: deep)
        }
        // A button whose item the delegate would not let change points as
        // the item still is.
        if let rowView = _rowViews[row] { _decorate(rowView, row: row) }
    }

    // MARK: Reloading

    open func reloadItem(_ item: Any?) { reloadItem(item, reloadChildren: false) }

    /// Asks the data source about an item again, and with `reloadChildren`
    /// about everything below it that is in view; nil reloads the outline.
    open func reloadItem(_ item: Any?, reloadChildren: Bool) {
        guard let item else { return reloadData() }
        guard _rowCount != nil, let entry = _entries[_NSOutlineItemKey(item)] else { return }
        let expandable = _outlineDataSource(_NSOutlineSelector.isItemExpandable)?.outlineView(self, isItemExpandable: item) ?? false
        if reloadChildren || expandable != entry.isExpandable {
            _changeTree {
                entry.isExpandable = expandable
                if !expandable { entry.isExpanded = false }
                let old = _entries
                _removeEntries(below: entry)
                if entry.isExpanded { _loadChildren(of: entry, reusing: old) }
            }
        } else if entry.row >= 0 {
            reloadData(forRowIndexes: IndexSet(integer: entry.row), columnIndexes: IndexSet(integersIn: 0..<numberOfColumns))
        }
    }

    /// Asks again for the children of a parent that is in view and
    /// expanded: the data source's children changed there.
    private func _reloadChildren(ofParent parent: Any?) {
        guard _rowCount != nil, let entry = _entry(for: parent), entry.isExpanded, entry.children != nil else { return }
        _changeTree {
            let old = _entries
            _removeEntries(below: entry)
            _loadChildren(of: entry, reusing: old)
        }
    }

    /// Tells the outline that the data source has new children at these
    /// places of a parent. Nothing animates here.
    open func insertItems(at indexes: IndexSet, inParent parent: Any?, withAnimation animationOptions: NSTableView.AnimationOptions = []) {
        _reloadChildren(ofParent: parent)
    }

    /// Tells the outline that the data source no longer has these children
    /// of a parent.
    open func removeItems(at indexes: IndexSet, inParent parent: Any?, withAnimation animationOptions: NSTableView.AnimationOptions = []) {
        _reloadChildren(ofParent: parent)
    }

    /// Tells the outline that the data source moved a child from one parent
    /// to another, or within one.
    open func moveItem(at fromIndex: Int, inParent oldParent: Any?, to toIndex: Int, inParent newParent: Any?) {
        let sameParent = _entry(for: oldParent).map { $0 === _entry(for: newParent) } ?? false
        _reloadChildren(ofParent: oldParent)
        if !sameParent { _reloadChildren(ofParent: newParent) }
    }

    // MARK: What a table asks about rows, asked about items

    override var _delegateGivesRowHeights: Bool {
        _objcOptional(_delegateSlot as? NSOutlineViewDelegate, _NSOutlineSelector.heightOfRow) != nil
    }

    override func _askHeight(ofRow row: Int) -> CGFloat {
        guard row < _rows.count, let item = _rows[row].item else { return rowHeight }
        return _outlineDelegate(_NSOutlineSelector.heightOfRow)?.outlineView(self, heightOfRowByItem: item) ?? rowHeight
    }

    override func _askIsGroupRow(_ row: Int) -> Bool {
        guard row < _rows.count, let item = _rows[row].item else { return false }
        return _outlineDelegate(_NSOutlineSelector.isGroupItem)?.outlineView(self, isGroupItem: item) ?? false
    }

    override func _askView(for column: NSTableColumn?, row: Int) -> NSView? {
        guard row < _rows.count, let item = _rows[row].item else { return nil }
        return _outlineDelegate(_NSOutlineSelector.viewFor)?.outlineView(self, viewFor: column, item: item)
    }

    override func _askRowView(forRow row: Int) -> NSTableRowView? {
        guard row < _rows.count, let item = _rows[row].item else { return nil }
        return _outlineDelegate(_NSOutlineSelector.rowViewForItem)?.outlineView(self, rowViewForItem: item)
    }

    override func _askObjectValue(for column: NSTableColumn?, row: Int) -> Any? {
        guard row >= 0, row < _rows.count,
              let source = _objcOptional(_dataSourceSlot as? NSOutlineViewDataSource, _NSOutlineSelector.objectValue) else { return nil }
        return source.outlineView(self, objectValueFor: column, byItem: _rows[row].item)
    }

    override func _tellDidAdd(_ rowView: NSTableRowView, row: Int) {
        _outlineDelegate(_NSOutlineSelector.didAdd)?.outlineView(self, didAdd: rowView, forRow: row)
    }

    override func _tellDidRemove(_ rowView: NSTableRowView, row: Int) {
        _outlineDelegate(_NSOutlineSelector.didRemove)?.outlineView(self, didRemove: rowView, forRow: row)
    }

    override func _askSelectionShouldChange() -> Bool {
        _outlineDelegate(_NSOutlineSelector.selectionShouldChange)?.selectionShouldChange(in: self) ?? true
    }

    override func _askSelection(proposed: IndexSet) -> IndexSet {
        guard let delegate = _delegateSlot as? NSOutlineViewDelegate else { return proposed }
        var rows = proposed
        if !_objcHasMethod(delegate, _NSOutlineSelector.selectionIndexes),
           let target = _outlineDelegate(_NSOutlineSelector.shouldSelectItem) {
            for row in proposed.subtracting(_selectedRows) where row < _rows.count {
                if let item = _rows[row].item, !target.outlineView(self, shouldSelectItem: item) { rows.remove(row) }
            }
        }
        if let target = _outlineDelegate(_NSOutlineSelector.selectionIndexes) {
            rows = target.outlineView(self, selectionIndexesForProposedSelection: rows)
        }
        return rows
    }

    override func _askShouldSelect(column: NSTableColumn) -> Bool {
        _outlineDelegate(_NSOutlineSelector.shouldSelectColumn)?.outlineView(self, shouldSelect: column) ?? true
    }

    override func _announceSelection(_ name: NSNotification.Name) {
        let notification = Notification(name: name, object: self)
        NotificationCenter.default.post(notification)
        guard let delegate = _outlineDelegate(_delegateSelector(for: name)) else { return }
        if name == NSOutlineView.selectionDidChangeNotification {
            delegate.outlineViewSelectionDidChange(notification)
        } else {
            delegate.outlineViewSelectionIsChanging(notification)
        }
    }

    override func _announceColumn(_ name: NSNotification.Name, userInfo: [AnyHashable: Any]) {
        let notification = Notification(name: name, object: self, userInfo: userInfo)
        NotificationCenter.default.post(notification)
        guard let delegate = _outlineDelegate(_delegateSelector(for: name)) else { return }
        if name == NSOutlineView.columnDidMoveNotification {
            delegate.outlineViewColumnDidMove(notification)
        } else {
            delegate.outlineViewColumnDidResize(notification)
        }
    }

    override func _tellMouseDownInHeader(of column: NSTableColumn) {
        _outlineDelegate(_NSOutlineSelector.mouseDownInHeader)?.outlineView(self, mouseDownInHeaderOf: column)
    }

    override func _tellDidClick(_ column: NSTableColumn) {
        _outlineDelegate(_NSOutlineSelector.didClick)?.outlineView(self, didClick: column)
    }

    override func _tellDidDrag(_ column: NSTableColumn) {
        _outlineDelegate(_NSOutlineSelector.didDrag)?.outlineView(self, didDrag: column)
    }

    override func _askShouldReorder(column: Int, to newColumn: Int) -> Bool {
        _outlineDelegate(_NSOutlineSelector.shouldReorderColumn)?
            .outlineView(self, shouldReorderColumn: column, toColumn: newColumn) ?? true
    }

    override func _askFittingWidth(ofColumn column: Int) -> CGFloat {
        _outlineDelegate(_NSOutlineSelector.sizeToFitWidth)?.outlineView(self, sizeToFitWidthOfColumn: column)
            ?? _defaultFittingWidth(ofColumn: column)
    }

    override func _askUserCanChangeVisibility(of column: NSTableColumn) -> Bool {
        _outlineDelegate(_NSOutlineSelector.userCanChangeVisibility)?.outlineView(self, userCanChangeVisibilityOf: column) ?? false
    }

    override func _tellUserDidChangeVisibility(of columns: [NSTableColumn]) {
        _outlineDelegate(_NSOutlineSelector.userDidChangeVisibility)?.outlineView(self, userDidChangeVisibilityOf: columns)
    }

    override func _dataSourceSortDescriptorsDidChange(_ old: [NSSortDescriptor]) {
        _outlineDataSource(_NSOutlineSelector.sortDescriptorsDidChange)?.outlineView(self, sortDescriptorsDidChange: old)
    }

    override func _askPasteboardWriter(forRow row: Int) -> (any NSPasteboardWriting)? {
        guard row >= 0, row < _rows.count, let item = _rows[row].item else { return nil }
        return _outlineDataSource(_NSOutlineSelector.pasteboardWriter)?.outlineView(self, pasteboardWriterForItem: item)
    }

    override func _tellDraggingSession(_ session: NSDraggingSession, willBeginAt point: NSPoint, rows: IndexSet) {
        let items = rows.compactMap { $0 < _rows.count ? _rows[$0].item : nil }
        _outlineDataSource(_NSOutlineSelector.sessionWillBegin)?
            .outlineView(self, draggingSession: session, willBeginAt: point, forItems: items)
    }

    override func _tellDraggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        _outlineDataSource(_NSOutlineSelector.sessionEnded)?
            .outlineView(self, draggingSession: session, endedAt: point, operation: operation)
    }

    override func _tellUpdateDraggingItems(_ info: any NSDraggingInfo) {
        _outlineDataSource(_NSOutlineSelector.updateDraggingItems)?.outlineView(self, updateDraggingItemsForDrag: info)
    }

    override func _askTypeSelectString(row: Int) -> String? {
        let column = _outlineColumnIndex.map { tableColumns[$0] }
        guard row >= 0, row < _rows.count, let item = _rows[row].item,
              let delegate = _outlineDelegate(_NSOutlineSelector.typeSelectString) else {
            return _defaultTypeSelectString(column: column, row: row)
        }
        return delegate.outlineView(self, typeSelectStringFor: column, item: item)
    }

    override func _askTypeSelectMatch(from start: Int, to end: Int, for search: String) -> Int {
        guard start >= 0, start < _rows.count, end >= 0, end < _rows.count, let startItem = _rows[start].item,
              let endItem = _rows[end].item, let delegate = _outlineDelegate(_NSOutlineSelector.nextTypeSelectMatch) else {
            return _defaultTypeSelectMatch(from: start, to: end, for: search)
        }
        let match = delegate.outlineView(self, nextTypeSelectMatchFromItem: startItem, toItem: endItem, for: search)
        return match.map { row(forItem: $0) } ?? -1
    }

    override func _askShouldTypeSelect(for event: NSEvent, search: String?) -> Bool {
        _outlineDelegate(_NSOutlineSelector.shouldTypeSelect)?
            .outlineView(self, shouldTypeSelectFor: event, withCurrentSearch: search) ?? true
    }

    // MARK: Row views

    /// A view the outline kept for reuse, or a disclosure button of the
    /// outline's own when one is asked for and none is kept.
    open override func makeView(withIdentifier identifier: NSUserInterfaceItemIdentifier, owner: Any?) -> NSView? {
        if let view = super.makeView(withIdentifier: identifier, owner: owner) { return view }
        return identifier == NSOutlineView.disclosureButtonIdentifier ? _NSOutlineDisclosureButton(frame: .zero) : nil
    }

    /// The outline column was widened for cells an expansion uncovered.
    private var _needsOutlineColumnFit = false

    /// Gives a row that can be expanded its disclosure button, pointing as
    /// the item is, and tells the row view what assistive technology hears
    /// of it.
    override func _decorate(_ rowView: NSTableRowView, row: Int) {
        guard row >= 0, row < _rows.count else { return }
        let entry = _rows[row]
        rowView._outlineLevel = entry.level
        rowView._isExpandable = entry.isExpandable
        rowView._isExpanded = entry.isExpanded
        var frame = frameOfOutlineCell(atRow: row)
        if !frame.isEmpty, let item = entry.item,
           !(_outlineDelegate(_NSOutlineSelector.shouldShowOutlineCell)?.outlineView(self, shouldShowOutlineCellForItem: item) ?? true) {
            frame = .zero
        }
        if frame.isEmpty {
            if let button = rowView._disclosureButton {
                _enqueueForReuse(button)
                rowView._disclosureButton = nil
            }
        } else {
            let button = rowView._disclosureButton
                ?? makeView(withIdentifier: NSOutlineView.disclosureButtonIdentifier, owner: self)
                ?? _NSOutlineDisclosureButton(frame: .zero)
            if rowView._disclosureButton !== button {
                rowView._disclosureButton = button
                rowView.addSubview(button)
            }
            if let control = button as? NSButton {
                control.target = self
                control.action = _NSTableActions.toggleDisclosure
                let state: NSControl.StateValue = entry.isExpanded ? .on : .off
                if control.state != state { control.state = state }
                control.setAccessibilityLabel(entry.isExpanded ? "Collapse" : "Expand")
            }
            let rowRect = rect(ofRow: row)
            let placed = NSRect(x: frame.minX - rowRect.minX, y: frame.minY - rowRect.minY, width: frame.width, height: frame.height)
            if button.frame != placed { button.frame = placed }
        }
        rowView._syncRowAccessibility()
    }

    /// After the rows in view have their views, the outline column grows to
    /// fit the cells an expansion uncovered, when it resizes itself.
    override func _updateVisibleRowsDidFinish() {
        guard _needsOutlineColumnFit else { return }
        _needsOutlineColumnFit = false
        guard autoresizesOutlineColumn, let index = _outlineColumnIndex else { return }
        let column = tableColumns[index]
        let needed = _defaultFittingWidth(ofColumn: index)
        if needed > column.width { column.width = needed }
    }

    // MARK: Keys

    /// The right arrow expands the selected items, or moves to the first
    /// child of one that is expanded already; the left arrow collapses
    /// them, or moves to the parent of one that is not expanded. With
    /// Option, everything below goes too.
    override func _handleKey(_ event: NSEvent) -> Bool {
        guard let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = Int(scalar.value)
        guard key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey, flags.subtracting(.option).isEmpty else {
            return super._handleKey(event)
        }
        let deep = flags.contains(.option)
        let entries = selectedRowIndexes.compactMap { $0 < _rows.count ? _rows[$0] : nil }
        guard !entries.isEmpty else { return true }
        if key == NSRightArrowFunctionKey {
            if entries.count == 1, let entry = entries.first, entry.isExpanded, !deep, let child = entry.children?.first, child.row >= 0 {
                _selectByKey(child.row)
            } else {
                for entry in entries where entry.isExpandable { expandItem(entry.item, expandChildren: deep) }
            }
        } else if entries.count == 1, let entry = entries.first, !entry.isExpanded, let parent = entry.parent, parent.row >= 0 {
            _selectByKey(parent.row)
        } else {
            for entry in entries where entry.isExpanded { collapseItem(entry.item, collapseChildren: deep) }
        }
        return true
    }

    private func _selectByKey(_ row: Int) {
        _userSelectRows(IndexSet(integer: row))
        (_selectionAnchor, _selectionLead) = (row, row)
        scrollRowToVisible(row)
    }

    // MARK: Drops

    private var _dropItem: Any?
    private var _dropChildIndex = NSOutlineViewDropOnItemIndex

    /// Moves the target of the drop being validated: on an item, or on the
    /// outline as a whole for nil, with `NSOutlineViewDropOnItemIndex`; or
    /// among an item's children, before the child at the index.
    open func setDropItem(_ item: Any?, dropChildIndex index: Int) {
        _loadRowsIfNeeded()
        _dropItem = item
        _dropChildIndex = index
        guard let entry = _entry(for: item) else {
            _dropTarget = .none
            return
        }
        guard index != NSOutlineViewDropOnItemIndex, entry.isExpanded, let children = entry.children else {
            _dropTarget = entry === _root ? .table : (entry.row >= 0 ? .onRow(entry.row, indentation: 0) : .none)
            return
        }
        // Before the child at the index, or after the last child and all
        // that is below it.
        var row: Int
        if index >= 0, index < children.count {
            row = children[index].row
        } else {
            row = entry.row + 1
            while row < _rows.count, _rows[row].isDescendant(of: entry) { row += 1 }
        }
        let indentation = CGFloat(entry.level + 1) * indentationPerLevel + NSOutlineView._disclosureWidth
        _dropTarget = .aboveRow(max(0, row), indentation: indentation)
    }

    /// Whether items that were expanded because a drag hovered over them
    /// are collapsed again after the drag. Nothing expands under a drag
    /// here, so there is nothing to collapse.
    open func shouldCollapseAutoExpandedItems(forDeposited deposited: Bool) -> Bool { true }

    /// Proposes where a drag at a point would drop: on the item of the row
    /// under it over the middle half of the row, and before or after it
    /// among its parent's children over the quarters at its edges (before
    /// the first child of an expanded item, below it); past the last row,
    /// after the last top-level item.
    override func _validateDrop(_ info: any NSDraggingInfo, at point: NSPoint) -> NSDragOperation {
        let row = self.row(at: point)
        var item: Any?
        var index = NSOutlineViewDropOnItemIndex
        if row < 0 || row >= _rows.count {
            index = _root.children?.count ?? 0
        } else {
            let entry = _rows[row]
            let rect = self.rect(ofRow: row)
            let place = entry.parent?.children?.firstIndex { $0 === entry } ?? 0
            if point.y < rect.minY + rect.height / 4 {
                item = entry.parent?.item
                index = place
            } else if point.y > rect.maxY - rect.height / 4 {
                if entry.isExpanded, !(entry.children ?? []).isEmpty {
                    item = entry.item
                    index = 0
                } else {
                    item = entry.parent?.item
                    index = place + 1
                }
            } else {
                item = entry.item
            }
        }
        setDropItem(item, dropChildIndex: index)
        guard let source = _outlineDataSource(_NSOutlineSelector.validateDrop) else { return [] }
        return source.outlineView(self, validateDrop: info, proposedItem: item, proposedChildIndex: index)
    }

    override func _acceptDrop(_ info: any NSDraggingInfo) -> Bool {
        guard let source = _outlineDataSource(_NSOutlineSelector.acceptDrop) else { return false }
        return source.outlineView(self, acceptDrop: info, item: _dropItem, childIndex: _dropChildIndex)
    }

    // MARK: Saving the expanded items

    private var _expandedItemsKey: String? {
        guard autosaveExpandedItems, let name = autosaveName, !name.isEmpty else { return nil }
        return "NSOutlineView Items " + name
    }

    /// Keeps the data source's persistent objects for the expanded items
    /// in the user defaults, when the outline saves them under a name.
    private func _saveExpandedItems() {
        guard let key = _expandedItemsKey, let source = _dataSourceSlot as? NSOutlineViewDataSource else { return }
        let objects = _entries.values.filter(\.isExpanded).compactMap { entry -> Any? in
            source.outlineView(self, persistentObjectForItem: entry.item)
        }
        UserDefaults.standard.set(objects, forKey: key)
    }

    /// Expands the items the data source gives for the persistent objects
    /// that were saved.
    private func _restoreExpandedItems() {
        guard let key = _expandedItemsKey, let source = _dataSourceSlot as? NSOutlineViewDataSource,
              let objects = UserDefaults.standard.array(forKey: key) else { return }
        for object in objects {
            if let item = source.outlineView(self, itemForPersistentObject: object) { _expanded.insert(_NSOutlineItemKey(item)) }
        }
        reloadData()
    }

    // MARK: Accessibility

    open override func accessibilityRole() -> NSAccessibility.Role? { _accessibility.role ?? .outline }
}

/// The actions of tables and outlines that are sent by name, as every
/// control's action is: `deselectAll:`, and the action of an outline's
/// disclosure buttons.
@MainActor
enum _NSTableActions {
    static let toggleDisclosure: Selector = "_outlineViewToggleDisclosure:"
    static let toggleColumn: Selector = "_tableViewToggleColumnVisibility:"

    static let registered: Void = {
        _objcRegisterMethod(NSTableView.self, toggleColumn.description) { table, arguments in
            table._toggleColumnVisibility(arguments[0] as Any?)
        }
        _objcRegisterMethod(NSOutlineView.self, toggleDisclosure.description) { outline, arguments in
            outline._disclosureClicked(arguments[0] as Any?)
        }
        _objcRegisterMethod(NSTableView.self, "deselectAll:") { table, arguments in
            table.deselectAll(arguments[0] as Any?)
        }
    }()
}
