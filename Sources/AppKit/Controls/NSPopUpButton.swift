import ShimSupport
import WSUPlatform

/// Displays a pop-up menu, whose chosen item it shows, or a pull-down menu
/// of commands under a fixed title.
///
/// It is the platform's button with its `NSMenu` as the menu the button
/// drops, whichever kind it is: the platform's menus have what the items of
/// an `NSMenu` can be (separators, section headers, submenus, images, marks,
/// disabled items), which its drop-down list of strings does not. The
/// platform opens a button's menu under it, so a pop-up menu's selected item
/// is not placed over the button.
///
/// A menu knows the button it belongs to (`NSMenu._popUpButton`): an item
/// with no action of its own is enabled and sends the button's, choosing an
/// item selects it, and a change made to the menu itself is shown.
@preconcurrency @MainActor open class NSPopUpButton: NSButton {
    /// Posted by the button as its menu is about to open.
    public nonisolated static let willPopUpNotification = NSNotification.Name("NSPopUpButtonWillPopUpNotification")

    public enum ArrowPosition: UInt, Sendable {
        case noArrow = 0
        case arrowAtCenter = 1
        case arrowAtBottom = 2
    }

    // MARK: Making one

    public init(frame buttonFrame: NSRect, pullsDown flag: Bool) {
        _pullsDown = flag
        super.init(frame: buttonFrame)
        _setUp()
    }

    /// A pop-up button.
    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        _setUp()
    }

    public required init?(coder: NSCoder) { unimplemented() }

    /// A pop-up button, with the menu's first item selected.
    public convenience init(popUpMenu: NSMenu, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero, pullsDown: false)
        menu = popUpMenu
        self.target = target
        self.action = action
    }

    /// A pull-down button with a title of its own: every item of the menu is
    /// in the menu.
    public convenience init(title: String, image: NSImage? = nil, pullDownMenu: NSMenu) {
        self.init(frame: .zero, pullsDown: true)
        _showOwnTitle()
        self.title = title
        self.image = image
        menu = pullDownMenu
    }

    /// A pull-down button that shows an image of its own.
    public convenience init(image: NSImage, pullDownMenu: NSMenu) {
        self.init(title: "", image: image, pullDownMenu: pullDownMenu)
        imagePosition = .imageOnly
    }

    // A method, so that a subclass's override is called (see `NSButton`).
    private func _showOwnTitle() { usesItemFromMenu = false }

    private func _setUp() {
        let made = NSMenu(title: "")
        made._popUpButton = self
        _popUpMenu = made
        cell = NSPopUpButtonCell(of: self)
        // The image is an item's, shown where the item has one.
        imagePosition = .imageLeft
    }

    // MARK: The kind of menu

    private var _pullsDown = false

    /// Whether the menu is a pull-down menu, not a pop-up menu. The mark of
    /// the selected item goes with a change to one, and comes back with a
    /// change from it.
    open var pullsDown: Bool {
        get { _pullsDown }
        set {
            guard newValue != _pullsDown else { return }
            if newValue, altersStateOfSelectedItem { selectedItem?.state = .off }
            _pullsDown = newValue
            if _marksSelection { selectedItem?.state = .on }
            _popUpMenu?._menuDidChange()
        }
    }

    /// Whether the title and image shown are an item's: the selected one's
    /// in a pop-up button, and in a pull-down button the first one's, which
    /// is then not in the menu shown. When false they are the button's own.
    open var usesItemFromMenu: Bool = true {
        didSet { if usesItemFromMenu != oldValue { _popUpMenu?._menuDidChange() } }
    }

    /// Whether the selected item of a pop-up button is marked as on.
    open var altersStateOfSelectedItem: Bool = true {
        didSet {
            guard altersStateOfSelectedItem != oldValue, !pullsDown else { return }
            selectedItem?.state = altersStateOfSelectedItem ? .on : .off
        }
    }

    private var _marksSelection: Bool { altersStateOfSelectedItem && !pullsDown }

    /// Whether the menu's first item is shown as the button's title, and so
    /// not in the menu.
    var _hidesFirstItem: Bool { pullsDown && usesItemFromMenu }

    /// The edge the menu opens at where there is little room, which the
    /// platform chooses itself.
    open var preferredEdge: NSRectEdge = .maxY {
        didSet { if preferredEdge != .maxY { unimplemented("NSPopUpButton.preferredEdge other than .maxY") } }
    }

    /// Whether the menu enables its items itself (`NSMenu.autoenablesItems`).
    open var autoenablesItems: Bool {
        get { _popUpMenu?.autoenablesItems ?? true }
        set { _popUpMenu?.autoenablesItems = newValue }
    }

    // MARK: The menu

    /// The menu itself. What asks about its items goes through `menu`, which
    /// a subclass may fill when it is asked for (SwiftUI's stand-ins do).
    private(set) var _popUpMenu: NSMenu?

    /// The menu the button opens. A new one's first item becomes the
    /// selected item.
    open override var menu: NSMenu? {
        get { _popUpMenu }
        set {
            guard newValue !== _popUpMenu else { return }
            if let old = _popUpMenu, old._popUpButton === self {
                old._popUpButton = nil
                old._menuDidChange()
            }
            _popUpMenu = newValue
            _selected = nil
            _isDeselected = false
            _pullDownTitle = nil
            newValue?._popUpButton = self
            newValue?._menuDidChange()
            _controlContentDidChange()
        }
    }

    /// The button's menu opens when the button is pressed, and is not a
    /// context menu.
    override var _contextMenu: NSMenu? { nil }

    open override func menu(for event: NSEvent) -> NSMenu? { nil }

    /// The menu to add items to: the button's, made if it was set to nil.
    private func _menuForItems() -> NSMenu {
        if let menu = _popUpMenu { return menu }
        let made = NSMenu(title: "")
        menu = made
        return made
    }

    /// The menu's items changed: the first is selected if the selected one
    /// has gone or there was none yet, but not if the app selected none.
    func _popUpMenuDidChange() {
        if selectedItem == nil, !_isDeselected, let first = _popUpMenu?.items.first {
            _select(first)
        } else {
            _controlContentDidChange()
        }
    }

    // MARK: Items

    /// Adds an item with the title at the end, in place of any that has it.
    open func addItem(withTitle title: String) {
        insertItem(withTitle: title, at: numberOfItems)
    }

    open func addItems(withTitles itemTitles: [String]) {
        for title in itemTitles { addItem(withTitle: title) }
    }

    /// Inserts an item with the title, in place of any that has it. The item
    /// has no action of its own: choosing it sends the button's.
    open func insertItem(withTitle title: String, at index: Int) {
        let menu = _menuForItems()
        precondition((0...menu.numberOfItems).contains(index),
                     "NSPopUpButton: no item can be inserted at \(index) (\(menu.numberOfItems) items)")
        if let existing = menu.item(withTitle: title) { menu.removeItem(existing) }
        menu.insertItem(withTitle: title, action: nil, keyEquivalent: "", at: min(index, menu.numberOfItems))
        synchronizeTitleAndSelectedItem()
    }

    /// Removes the item with the title, which must be there, as in AppKit.
    open func removeItem(withTitle title: String) {
        removeItem(at: indexOfItem(withTitle: title))
    }

    open func removeItem(at index: Int) {
        _popUpMenu?.removeItem(_existingItem(at: index))
        synchronizeTitleAndSelectedItem()
    }

    open func removeAllItems() {
        _popUpMenu?.removeAllItems()
        synchronizeTitleAndSelectedItem()
    }

    open var itemArray: [NSMenuItem] { menu?.items ?? [] }
    open var numberOfItems: Int { itemArray.count }
    open var itemTitles: [String] { itemArray.map(\.title) }
    open var lastItem: NSMenuItem? { itemArray.last }

    /// The item at an index, which must be one of the menu's: AppKit raises
    /// an exception for any other, -1 included.
    open func item(at index: Int) -> NSMenuItem? { _existingItem(at: index) }

    /// The title of the item at an index, or "" where there is none.
    open func itemTitle(at index: Int) -> String { menu?.item(at: index)?.title ?? "" }

    open func item(withTitle title: String) -> NSMenuItem? { menu?.item(withTitle: title) }

    private func _existingItem(at index: Int) -> NSMenuItem {
        guard let item = menu?.item(at: index) else {
            preconditionFailure("NSPopUpButton: there is no item at \(index) (\(numberOfItems) items)")
        }
        return item
    }

    // Each is -1 for no such item.

    open func index(of item: NSMenuItem) -> Int { menu?.index(of: item) ?? -1 }
    open func indexOfItem(withTitle title: String) -> Int { menu?.indexOfItem(withTitle: title) ?? -1 }
    open func indexOfItem(withTag tag: Int) -> Int { menu?.indexOfItem(withTag: tag) ?? -1 }

    open func indexOfItem(withRepresentedObject obj: Any?) -> Int {
        itemArray.firstIndex { item in
            switch (item.representedObject, obj) {
            case (nil, nil): return true
            case (let mine?, let other?):
                if let mine = mine as? NSObject, let other = other as? NSObject { return mine.isEqual(other) }
                if let mine = mine as? AnyHashable, let other = other as? AnyHashable { return mine == other }
                return type(of: mine) is AnyClass && type(of: other) is AnyClass && (mine as AnyObject) === (other as AnyObject)
            default: return false
            }
        } ?? -1
    }

    /// The first item with the target and the action, or with a nil action
    /// the first with the target.
    open func indexOfItem(withTarget target: Any?, andAction actionSelector: Selector?) -> Int {
        let target = target as AnyObject?
        return itemArray.firstIndex { $0.target === target && (actionSelector == nil || $0.action == actionSelector) } ?? -1
    }

    // MARK: Selection

    private weak var _selected: NSMenuItem?
    /// The app selected no item, so none is selected for it.
    private var _isDeselected = false

    /// The item the user chose last, or the app selected.
    open var selectedItem: NSMenuItem? {
        guard let item = _selected, let menu = item._menu, menu === _popUpMenu else { return nil }
        return item
    }

    open var indexOfSelectedItem: Int { selectedItem.map { index(of: $0) } ?? -1 }
    open var titleOfSelectedItem: String? { selectedItem?.title }

    /// The selected item's tag, or -1 with none selected.
    open func selectedTag() -> Int { selectedItem?.tag ?? -1 }

    /// Selects an item of the menu, or none for nil. The action is not sent.
    open func select(_ item: NSMenuItem?) {
        _select(item.flatMap { index(of: $0) >= 0 ? $0 : nil })
    }

    /// Selects the item at an index, or none for -1.
    open func selectItem(at index: Int) {
        _select(index == -1 ? nil : _existingItem(at: index))
    }

    /// Selects the item with the title, or none when there is none.
    open func selectItem(withTitle title: String) {
        _select(title.isEmpty ? nil : item(withTitle: title))
    }

    /// Selects the item with the tag. Returns false, and changes nothing,
    /// when there is none.
    @discardableResult
    open func selectItem(withTag tag: Int) -> Bool {
        guard let item = menu?.item(withTag: tag) else { return false }
        _select(item)
        return true
    }

    private func _select(_ item: NSMenuItem?) {
        let old = selectedItem
        _selected = item
        _isDeselected = item == nil
        if _marksSelection {
            if old !== item { old?.state = .off }
            item?.state = .on
        }
        _controlContentDidChange()
    }

    /// The menu performs an item of its own: it becomes the selected item,
    /// and the button's action is sent when it has none.
    func _performChosen(_ item: NSMenuItem) {
        _select(item)
        if item.action == nil { sendAction(action, to: target) }
    }

    /// The selected item's index, as a number.
    open override var objectValue: Any? {
        get { NSNumber(value: indexOfSelectedItem) }
        set {
            let index = (newValue as? NSNumber)?.intValue ?? (newValue as? String).flatMap { Int($0) } ?? -1
            selectItem(at: index)
        }
    }

    // MARK: The title and image shown

    /// The title given to a pull-down button that shows an item's, until it
    /// next shows the item's again.
    private var _pullDownTitle: String?

    /// The item whose title and image the button shows.
    private var _titleItem: NSMenuItem? { pullsDown ? _popUpMenu?.items.first : selectedItem }

    /// The title shown. Setting it is `setTitle(_:)`.
    open override var title: String {
        get {
            guard usesItemFromMenu else { return super.title }
            if pullsDown, let title = _pullDownTitle { return title }
            return _titleItem.map { $0.attributedTitle?.string ?? $0.title } ?? ""
        }
        set { setTitle(newValue) }
    }

    /// In a pop-up button, selects the item with the title, adding it if
    /// there is none. In a pull-down button, or one with a title of its own,
    /// sets the title shown.
    open func setTitle(_ string: String) {
        if !usesItemFromMenu {
            super.title = string
        } else if pullsDown {
            _pullDownTitle = string
            _controlContentDidChange()
        } else {
            if item(withTitle: string) == nil { addItem(withTitle: string) }
            _select(item(withTitle: string))
        }
    }

    open override var attributedTitle: NSAttributedString {
        get {
            guard usesItemFromMenu else { return super.attributedTitle }
            return (_pullDownTitle == nil ? _titleItem?.attributedTitle : nil) ?? NSAttributedString(string: title)
        }
        set {
            if usesItemFromMenu { setTitle(newValue.string) } else { super.attributedTitle = newValue }
        }
    }

    /// The image shown. One set here is shown only by a button with a title
    /// of its own; otherwise the image is the item's.
    open override var image: NSImage? {
        get { usesItemFromMenu ? _titleItem?.image : super.image }
        set { super.image = newValue }
    }

    /// Selects the first item if none is selected, and shows the title of
    /// the item the button shows.
    open func synchronizeTitleAndSelectedItem() {
        _pullDownTitle = nil
        if selectedItem == nil, let first = _popUpMenu?.items.first {
            _select(first)
        } else {
            _controlContentDidChange()
        }
    }

    // MARK: Showing the button

    override func _pushState(to element: any PlatformElement) {
        super._pushState(to: element)
        guard element === _shownElement, let control = element as? any PlatformControl else { return }
        // A menu that is shown brings its platform menu up to date itself.
        let menu = _popUpMenu.map { $0._platformMenu ?? $0._ensurePlatformMenu() }
        if control.menu !== menu { control.menu = menu }
    }

    /// A pop-up button is as large as its largest item needs, so that it
    /// keeps its size whichever is selected.
    override func _measuredSize(_ proposed: CGSize) -> CGSize? {
        guard usesItemFromMenu, !pullsDown, numberOfItems > 1 else { return super._measuredSize(proposed) }
        let control = Platform.current.makeControl(_platformKind)
        _pushState(to: control)
        var size = control.measure(proposed)
        for item in itemArray where !item.isSeparatorItem && !item.isSectionHeader && !item.isHidden && item !== selectedItem {
            control.title = imagePosition == .imageOnly ? "" : item.attributedTitle?.string ?? item.title
            control.image = imagePosition == .noImage ? nil : item.image?._platformImage()
            let needed = control.measure(proposed)
            size = CGSize(width: max(size.width, needed.width), height: max(size.height, needed.height))
        }
        return size
    }

    // MARK: Opening the menu

    /// The menu is about to open, before its delegate fills it in.
    func _menuWillPopUp() {
        if let cell { NotificationCenter.default.post(name: NSPopUpButtonCell.willPopUpNotification, object: cell) }
        NotificationCenter.default.post(name: NSPopUpButton.willPopUpNotification, object: self)
    }

    /// Opens the menu under the button, as a click does, and returns when
    /// the user has chosen an item or dismissed it. A button in no window
    /// has nowhere to open it.
    open override func performClick(_ sender: Any?) {
        guard isEnabled, let menu = _popUpMenu, let element = _shownElement else { return }
        _ = menu._popUpModal(at: CGPoint(x: 0, y: Double(frame.height)), in: element, contextView: nil)
    }

    /// The platform's button takes the user's presses itself: this is an
    /// event an app sends.
    open override func mouseDown(with event: NSEvent) { performClick(nil) }

    /// The platform opens the menu of a pressed button. It reports a press
    /// only when the button has no menu, and then there is nothing to do.
    override func _userClicked() {}

    /// The button's own key equivalent opens its menu, and an item's
    /// chooses the item.
    open override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard isEnabled, window != nil, !isHiddenOrHasHiddenAncestor else { return false }
        return _popUpMenu?.performKeyEquivalent(with: event) ?? false
    }
}

/// The cell of a pop-up button. Everything it says is its button's; one is
/// made with its button, and none can be shown without one.
@preconcurrency @MainActor open class NSPopUpButtonCell: NSButtonCell {
    /// Posted by the cell as the button's menu is about to open.
    public nonisolated static let willPopUpNotification = NSNotification.Name("NSPopUpButtonCellWillPopUpNotification")

    init(of button: NSPopUpButton) {
        super.init()
        controlView = button
    }

    public init(textCell stringValue: String, pullsDown pullDown: Bool) {
        unimplemented("NSPopUpButtonCell.init(textCell:pullsDown:): a cell is shown only by its NSPopUpButton, which makes it")
    }

    private var _button: NSPopUpButton? { controlView as? NSPopUpButton }

    open var menu: NSMenu? {
        get { _button?.menu }
        set { _button?.menu = newValue }
    }

    open var pullsDown: Bool {
        get { _button?.pullsDown ?? false }
        set { _button?.pullsDown = newValue }
    }

    open var autoenablesItems: Bool {
        get { _button?.autoenablesItems ?? true }
        set { _button?.autoenablesItems = newValue }
    }

    open var usesItemFromMenu: Bool {
        get { _button?.usesItemFromMenu ?? true }
        set { _button?.usesItemFromMenu = newValue }
    }

    open var altersStateOfSelectedItem: Bool {
        get { _button?.altersStateOfSelectedItem ?? true }
        set { _button?.altersStateOfSelectedItem = newValue }
    }

    open var preferredEdge: NSRectEdge {
        get { _button?.preferredEdge ?? .maxY }
        set { _button?.preferredEdge = newValue }
    }

    /// Where the arrow is; the platform's button draws its own.
    open var arrowPosition: NSPopUpButton.ArrowPosition = .arrowAtBottom {
        didSet { if arrowPosition != .arrowAtBottom { unimplemented("NSPopUpButtonCell.arrowPosition other than .arrowAtBottom") } }
    }

    open var selectedItem: NSMenuItem? { _button?.selectedItem }
    open var indexOfSelectedItem: Int { _button?.indexOfSelectedItem ?? -1 }
    open var titleOfSelectedItem: String? { _button?.titleOfSelectedItem }

    /// Closes the menu if it is open.
    open func dismissPopUp() { menu?.cancelTracking() }
}
