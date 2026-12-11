import ShimSupport
import WSUPlatform

extension NSView {
    /// What a view is shown on, which decides how it draws itself: a cell
    /// view in a selected row that has the keyboard's attention is on an
    /// emphasized background.
    public enum BackgroundStyle: Int, Sendable {
        case normal = 0
        case emphasized = 1
        case raised = 2
        case lowered = 3
    }
}

/// The view of one row of a view-based table: it draws what is behind the
/// row's cells (the background, the selection, the separator below it and
/// the mark of a drop on it) and holds the cells' views.
///
/// A table makes one for each row in view and lets go of it when the row
/// leaves the view.
@preconcurrency @MainActor open class NSTableRowView: NSView {
    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    public required init?(coder: NSCoder) { unimplemented() }

    /// A row view is flipped, as its table is.
    open override var isFlipped: Bool { true }

    // MARK: What the table tells the row

    /// The table that shows the row, and which row it is: -1 for a row
    /// view in no table.
    weak var _tableView: NSTableView?
    var _row: Int = -1
    /// The cells' views, by column; nil where the column shows none.
    var _cellViews: [NSView?] = []
    /// A view over the whole row, for a group row.
    var _groupView: NSView?
    /// How far the selection is drawn from the row's ends, and how round:
    /// the table's style.
    var _selectionInset: CGFloat = 0
    var _selectionRadius: CGFloat = 0
    /// The row is the one a context menu is shown for.
    var _isContextTarget = false {
        didSet { if _isContextTarget != oldValue { needsDisplay = true } }
    }
    /// The disclosure button of an outline's row that can be expanded.
    var _disclosureButton: NSView?
    /// The outline's level of the row, for assistive technology.
    var _outlineLevel = 0
    /// Whether the outline's row can be expanded, and is.
    var _isExpandable = false
    var _isExpanded = false

    open var selectionHighlightStyle: NSTableView.SelectionHighlightStyle = .regular {
        didSet { if selectionHighlightStyle != oldValue { _appearanceDidChange() } }
    }

    /// Whether the selection is drawn as having the keyboard's attention:
    /// the table sets it while it is first responder in the key window.
    open var isEmphasized: Bool = false {
        didSet { if isEmphasized != oldValue { _appearanceDidChange() } }
    }

    open var isGroupRowStyle: Bool = false {
        didSet { if isGroupRowStyle != oldValue { needsDisplay = true } }
    }

    open var isSelected: Bool = false {
        didSet { if isSelected != oldValue { _appearanceDidChange() } }
    }

    open var isPreviousRowSelected: Bool = false {
        didSet { if isPreviousRowSelected != oldValue { needsDisplay = true } }
    }

    open var isNextRowSelected: Bool = false {
        didSet { if isNextRowSelected != oldValue { needsDisplay = true } }
    }

    /// Group rows scroll with the others here, so no row floats.
    open var isFloating: Bool = false

    /// Whether a drag would drop on the row.
    open var isTargetForDropOperation: Bool = false {
        didSet { if isTargetForDropOperation != oldValue { needsDisplay = true } }
    }

    open var draggingDestinationFeedbackStyle: NSTableView.DraggingDestinationFeedbackStyle = .regular {
        didSet { if draggingDestinationFeedbackStyle != oldValue { needsDisplay = true } }
    }

    /// How far from the leading edge the mark of a drop on the row starts:
    /// an outline indents it to the item's level.
    open var indentationForDropOperation: CGFloat = 0 {
        didSet { if indentationForDropOperation != oldValue { needsDisplay = true } }
    }

    /// The colour behind the row's cells. The table gives every other row
    /// the alternate colour when it alternates.
    open var backgroundColor: NSColor = .clear {
        didSet { if backgroundColor !== oldValue { needsDisplay = true } }
    }

    /// What the cells are shown on: emphasized in a selected row whose
    /// selection is drawn with the keyboard's attention.
    open var interiorBackgroundStyle: NSView.BackgroundStyle {
        isSelected && isEmphasized && selectionHighlightStyle == .regular ? .emphasized : .normal
    }

    /// The number of columns the row has views for.
    open var numberOfColumns: Int { _cellViews.count }

    /// The view at a column, or nil.
    open func view(atColumn column: Int) -> Any? {
        if let _groupView, column == 0 { return _groupView }
        guard column >= 0, column < _cellViews.count else { return nil }
        return _cellViews[column]
    }

    /// The selection, the emphasis or the style changed: the row is drawn
    /// again, its cells are told what they are on, and assistive technology
    /// is told whether the row is selected.
    func _appearanceDidChange() {
        needsDisplay = true
        _pushBackgroundStyle()
        _syncRowAccessibility()
    }

    func _pushBackgroundStyle() {
        let style = interiorBackgroundStyle
        for case let view? in _cellViews + [_groupView] { NSTableRowView._setBackgroundStyle(style, of: view) }
    }

    /// A cell view takes the style; a control that is itself the cell's
    /// view takes it as a cell view's controls do.
    static func _setBackgroundStyle(_ style: NSView.BackgroundStyle, of view: NSView) {
        if let cell = view as? NSTableCellView {
            if cell.backgroundStyle != style { cell.backgroundStyle = style }
        } else if let field = view as? NSTextField {
            field._backgroundStyle = style
        }
    }

    // MARK: Drawing

    /// The background, the selection of a selected row, the separator and
    /// the mark of a drop, in that order.
    open override func draw(_ dirtyRect: NSRect) {
        drawBackground(in: dirtyRect)
        if isSelected, selectionHighlightStyle != .none { drawSelection(in: dirtyRect) }
        drawSeparator(in: dirtyRect)
        if isTargetForDropOperation { drawDraggingDestinationFeedback(in: dirtyRect) }
        if _isContextTarget { _drawContextTarget() }
    }

    /// Fills the row with its background colour, if it has one.
    open func drawBackground(in dirtyRect: NSRect) {
        guard backgroundColor.alphaComponent > 0 else { return }
        backgroundColor.setFill()
        NSBezierPath.fill(bounds)
    }

    /// Draws the selection: the selected-content colour while emphasized
    /// and its unemphasized grey otherwise, over the whole row or, in the
    /// inset styles, a rounded rectangle that joins those of the selected
    /// rows next to it.
    open func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let color: NSColor = isEmphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
        color.setFill()
        var rect = bounds.insetBy(dx: _selectionInset, dy: 0)
        guard _selectionRadius > 0 else { return NSBezierPath.fill(rect) }
        // Past the row's edge on a side where the next row is selected too,
        // so that the corners there are cut off and the two join.
        if isPreviousRowSelected {
            rect.origin.y -= _selectionRadius
            rect.size.height += _selectionRadius
        }
        if isNextRowSelected { rect.size.height += _selectionRadius }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: bounds).addClip()
        NSBezierPath(roundedRect: rect, xRadius: _selectionRadius, yRadius: _selectionRadius).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Draws the line under the row when the table has horizontal grid
    /// lines.
    open func drawSeparator(in dirtyRect: NSRect) {
        guard let table = _tableView else { return }
        let mask = table.gridStyleMask
        guard mask.contains(.solidHorizontalGridLineMask) || mask.contains(.dashedHorizontalGridLineMask) else { return }
        table.gridColor.setStroke()
        let path = NSBezierPath()
        path.move(to: NSPoint(x: bounds.minX, y: bounds.maxY - 0.5))
        path.line(to: NSPoint(x: bounds.maxX, y: bounds.maxY - 0.5))
        path.lineWidth = 1
        if mask.contains(.dashedHorizontalGridLineMask) {
            let pattern: [CGFloat] = [1, 1]
            path.setLineDash(pattern, count: 2, phase: 0)
        }
        path.stroke()
    }

    /// Marks the row as where a drag would drop: a rounded rectangle in the
    /// accent colour, filled faintly and outlined.
    open func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        guard draggingDestinationFeedbackStyle != .none else { return }
        var rect = bounds.insetBy(dx: max(_selectionInset, 1), dy: 1)
        rect.origin.x += indentationForDropOperation
        rect.size.width = max(0, rect.width - indentationForDropOperation)
        let radius = max(_selectionRadius, 4)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSColor.controlAccentColor.withAlphaComponent(0.2).setFill()
        path.fill()
        path.lineWidth = 2
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }

    /// The outline around the row a context menu is shown for, as a Mac
    /// draws it.
    private func _drawContextTarget() {
        let rect = bounds.insetBy(dx: max(_selectionInset, 1), dy: 1)
        let radius = max(_selectionRadius, 4)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        path.lineWidth = 2
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }

    // MARK: Accessibility

    override func _elementDidAttach() {
        super._elementDidAttach()
        guard let element = _element else { return }
        // Assistive technology selects the row with the row's own action,
        // and opens and closes an outline's row with a named one.
        element.input.accessibilityActivated = { [weak self] in _ = self?.accessibilityPerformPress() }
        element.input.accessibilityAction = { [weak self] _ in
            guard let self else { return }
            self.setAccessibilityDisclosed(!self.isAccessibilityDisclosed())
        }
        _syncRowAccessibility()
    }

    /// Pushes what assistive technology hears of the row beyond what every
    /// view says: that it is a row that can be selected, whether it is, and
    /// whether it opens or closes.
    func _syncRowAccessibility() {
        guard let element = _element else { return }
        var wanted = element.accessibility
        wanted.role = _NSAccessibilityRoles.platformRole(accessibilityRole())
        wanted.label = accessibilityLabel()
        wanted.isSelected = isSelected
        wanted.hasAction = true
        wanted.customActions = _isExpandable ? [_isExpanded ? "Collapse" : "Expand"] : []
        if _tableView is NSOutlineView { wanted.value = "Level \(_outlineLevel + 1)" }
        if element.accessibility != wanted { element.accessibility = wanted }
    }

    open override func isAccessibilityElement() -> Bool { true }
    open override func accessibilityRole() -> NSAccessibility.Role? { _accessibility.role ?? .row }

    /// What the row's cells say, in the columns' order, unless a label was
    /// set.
    open override func accessibilityLabel() -> String? {
        if let label = _accessibility.label { return label }
        let texts = (_cellViews + [_groupView]).compactMap { view -> String? in
            guard let view else { return nil }
            let text = (view as? NSTableCellView)?.textField?.stringValue ?? (view as? NSTextField)?.stringValue
            return text?.isEmpty == false ? text : nil
        }
        return texts.isEmpty ? nil : texts.joined(separator: ", ")
    }

    open override func isAccessibilitySelected() -> Bool { isSelected }

    /// Selects the row alone, or takes it out of the selection.
    open override func setAccessibilitySelected(_ accessibilitySelected: Bool) {
        guard let table = _tableView, _row >= 0 else { return }
        if accessibilitySelected {
            table._userSelectRows(IndexSet(integer: _row))
        } else if table.isRowSelected(_row) {
            var rows = table.selectedRowIndexes
            rows.remove(_row)
            table._userSelectRows(rows)
        }
    }

    /// The row's place among the table's rows.
    open func accessibilityIndex() -> Int { _row }

    /// How deep the row is in an outline: 0 at the top.
    open func accessibilityDisclosureLevel() -> Int { _outlineLevel }

    /// Whether an outline's row is expanded.
    open func isAccessibilityDisclosed() -> Bool { _isExpanded }

    /// Expands or collapses an outline's row.
    open func setAccessibilityDisclosed(_ accessibilityDisclosed: Bool) {
        guard let outline = _tableView as? NSOutlineView, _row >= 0, let item = outline.item(atRow: _row) else { return }
        if accessibilityDisclosed { outline.expandItem(item) } else { outline.collapseItem(item) }
    }

    /// Selects the row, as a click on it does.
    open override func accessibilityPerformPress() -> Bool {
        guard let table = _tableView, _row >= 0 else { return false }
        table._userSelectRows(IndexSet(integer: _row))
        return true
    }
}

/// The view of one cell of a view-based table: usually a text field, with
/// or without an image beside it.
@preconcurrency @MainActor open class NSTableCellView: NSView {
    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    public required init?(coder: NSCoder) { unimplemented() }

    /// The value the cell shows, which the table sets from its data
    /// source's object value when that gives one.
    open var objectValue: Any?

    /// The cell's text, when it has any. The cell view does not own it: it
    /// is one of its subviews.
    open weak var textField: NSTextField? {
        didSet { textField?._backgroundStyle = backgroundStyle }
    }

    open weak var imageView: NSImageView?

    /// What the cell is shown on. Its text fields follow: on an emphasized
    /// background they show the system's text colours as the colour for
    /// selected content.
    open var backgroundStyle: NSView.BackgroundStyle = .normal {
        didSet {
            guard backgroundStyle != oldValue else { return }
            textField?._backgroundStyle = backgroundStyle
            for case let field as NSTextField in subviews { field._backgroundStyle = backgroundStyle }
        }
    }

    /// The row size style the table had when it made the cell.
    open var rowSizeStyle: NSTableView.RowSizeStyle = .custom

    /// The cell's part of a drag image: its image, and its text drawn as it
    /// shows.
    open var draggingImageComponents: [NSDraggingImageComponent] {
        var components: [NSDraggingImageComponent] = []
        if let imageView, let image = imageView.image {
            let component = NSDraggingImageComponent(key: .icon)
            component.contents = image
            component.frame = imageView.frame
            components.append(component)
        }
        if let textField, !textField.stringValue.isEmpty, textField.frame.width > 0, textField.frame.height > 0 {
            let text = textField.attributedStringValue
            let image = NSImage(size: textField.frame.size)
            image.lockFocusFlipped(true)
            text.draw(in: NSRect(origin: .zero, size: textField.frame.size))
            image.unlockFocus()
            let component = NSDraggingImageComponent(key: .label)
            component.contents = image
            component.frame = textField.frame
            components.append(component)
        }
        return components
    }

    open override func accessibilityRole() -> NSAccessibility.Role? { _accessibility.role ?? .cell }
}

/// What a table shows behind its rows: its background colour, the alternate
/// colour of every other row, the grid and the selected columns.
///
/// It covers the part of the table that is in view and moves with the
/// scrolling, so that a long table has no canvas as long as itself. Its
/// coordinates are the table's.
final class _NSTableBackgroundView: NSView {
    weak var table: NSTableView?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let table else { return }
        table.drawBackground(inClipRect: bounds)
        table.highlightSelection(inClipRect: bounds)
        table.drawGrid(inClipRect: bounds)
    }

    /// Clicks go to the table.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The mark of where a drag would drop between rows, or on the table as a
/// whole: a line with a ring at its start, or an outline around what is in
/// view. In front of the rows.
final class _NSTableDropIndicatorView: NSView {
    var outlinesTable = false {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setStroke()
        if outlinesTable {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 4, yRadius: 4)
            path.lineWidth = 3
            path.stroke()
            return
        }
        let y = bounds.midY
        let ring = NSBezierPath(ovalIn: NSRect(x: bounds.minX + 1, y: y - 3, width: 6, height: 6))
        ring.lineWidth = 2
        ring.stroke()
        let line = NSBezierPath()
        line.move(to: NSPoint(x: bounds.minX + 7, y: y))
        line.line(to: NSPoint(x: bounds.maxX, y: y))
        line.lineWidth = 2
        line.stroke()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension NSColor {
    /// The colour a label shows in place of this one on the emphasized
    /// background of a selected row: the system's text colours give way to
    /// the colour for text on selected content, the secondary ones to a
    /// fainter one; any other colour is the app's own choice and stays.
    var _onEmphasizedBackground: NSColor {
        guard case .catalog(let name) = _storage else { return self }
        switch name {
        case "labelColor", "controlTextColor", "textColor", "headerTextColor", "windowFrameTextColor", "selectedControlTextColor":
            return .alternateSelectedControlTextColor
        case "secondaryLabelColor", "tertiaryLabelColor", "quaternaryLabelColor", "placeholderTextColor", "disabledControlTextColor":
            return NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.7)
        default:
            return self
        }
    }
}
