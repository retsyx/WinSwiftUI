import ShimSupport
import WSUPlatform

/// An interface item that can be validated: it has an action and a tag.
@preconcurrency @MainActor public protocol NSValidatedUserInterfaceItem: NSObjectProtocol {
    var action: Selector? { get }
    var tag: Int { get }
}

/// An object that decides whether its interface items are enabled.
@preconcurrency @MainActor public protocol NSUserInterfaceValidations {
    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool
}

/// An object that decides whether its menu items are enabled.
@preconcurrency @MainActor public protocol NSMenuItemValidation: NSObjectProtocol {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool
}

/// A menu: an ordered list of items. Used for the menu bar, pop-up menus and
/// context menus.
///
/// The items are kept here. A menu that is shown has a platform menu, which
/// Menus/PlatformMenus.swift keeps in step with it and through which the
/// user's choices arrive.
@preconcurrency @MainActor open class NSMenu: NSObject {
    public nonisolated static let willSendActionNotification = NSNotification.Name("NSMenuWillSendActionNotification")
    public nonisolated static let didSendActionNotification = NSNotification.Name("NSMenuDidSendActionNotification")
    public nonisolated static let didBeginTrackingNotification = NSNotification.Name("NSMenuDidBeginTrackingNotification")
    public nonisolated static let didEndTrackingNotification = NSNotification.Name("NSMenuDidEndTrackingNotification")

    public init(title: String) {
        self.title = title
        super.init()
    }

    public convenience override init() { self.init(title: "") }

    open var title: String {
        didSet {
            guard title != oldValue else { return }
            _menuDidChange()
            // The menu bar shows a top-level menu by its submenu's title.
            supermenu?._menuDidChange()
        }
    }

    open weak var delegate: (any NSMenuDelegate)?

    open var autoenablesItems: Bool = true {
        didSet { if autoenablesItems != oldValue { _menuDidChange() } }
    }

    open var font: NSFont?
    open var minimumWidth: CGFloat = 0
    open var showsStateColumn: Bool = true
    open var allowsContextMenuPlugIns: Bool = true
    open var identifier: NSUserInterfaceItemIdentifier?

    // MARK: Items

    private var _items: [NSMenuItem] = []

    open var items: [NSMenuItem] {
        get { _items }
        set {
            removeAllItems()
            for item in newValue { addItem(item) }
        }
    }

    open var numberOfItems: Int { _items.count }

    /// The menu this one is a submenu of.
    public internal(set) weak var supermenu: NSMenu?

    /// The pop-up button whose menu this is (Controls/NSPopUpButton.swift).
    weak var _popUpButton: NSPopUpButton?

    open func addItem(_ newItem: NSMenuItem) {
        insertItem(newItem, at: _items.count)
    }

    open func insertItem(_ newItem: NSMenuItem, at index: Int) {
        precondition(newItem.menu == nil, "a menu item can belong to only one menu")
        _items.insert(newItem, at: index)
        newItem._menu = self
        newItem.submenu?.supermenu = self
        _menuDidChange()
    }

    @discardableResult
    open func addItem(withTitle string: String, action selector: Selector?, keyEquivalent charCode: String) -> NSMenuItem {
        let item = NSMenuItem(title: string, action: selector, keyEquivalent: charCode)
        addItem(item)
        return item
    }

    @discardableResult
    open func insertItem(withTitle string: String, action selector: Selector?, keyEquivalent charCode: String, at index: Int) -> NSMenuItem {
        let item = NSMenuItem(title: string, action: selector, keyEquivalent: charCode)
        insertItem(item, at: index)
        return item
    }

    open func removeItem(_ item: NSMenuItem) {
        guard item._menu === self else { return }
        _items.removeAll { $0 === item }
        item._menu = nil
        if item.submenu?.supermenu === self { item.submenu?.supermenu = nil }
        _menuDidChange()
    }

    open func removeItem(at index: Int) {
        removeItem(_items[index])
    }

    open func removeAllItems() {
        for item in _items {
            item._menu = nil
            if item.submenu?.supermenu === self { item.submenu?.supermenu = nil }
        }
        _items.removeAll()
        _menuDidChange()
    }

    open func item(at index: Int) -> NSMenuItem? {
        _items.indices.contains(index) ? _items[index] : nil
    }

    open func item(withTitle title: String) -> NSMenuItem? { _items.first { $0.title == title } }
    open func item(withTag tag: Int) -> NSMenuItem? { _items.first { $0.tag == tag } }
    open func index(of item: NSMenuItem) -> Int { _items.firstIndex { $0 === item } ?? -1 }
    open func indexOfItem(withTitle title: String) -> Int { _items.firstIndex { $0.title == title } ?? -1 }
    open func indexOfItem(withTag tag: Int) -> Int { _items.firstIndex { $0.tag == tag } ?? -1 }

    open func setSubmenu(_ menu: NSMenu?, for item: NSMenuItem) {
        item.submenu = menu
    }

    // MARK: The platform menu
    //
    // See Menus/PlatformMenus.swift.

    /// The platform menu that shows this one, made the first time the menu
    /// is shown.
    var _platformMenu: (any PlatformMenu)?
    var _needsPlatformSync = false
    var _platformSyncScheduled = false
    /// Between the platform's `willOpen` and `closed`.
    var _isOpen = false
    /// Counts changes to the items, so that a change made while the menu
    /// opens can be noticed.
    var _changeCount = 0
    /// The view a context menu was shown for, whose responder chain its
    /// items' actions travel.
    weak var _contextView: NSView?

    // MARK: Showing a menu

    /// Shows the menu as a pop-up at `location` in `view`'s coordinates, or
    /// in screen coordinates when `view` is nil, and tracks it until the user
    /// chooses an item or dismisses it. Returns whether an item was chosen.
    ///
    /// The platform opens a menu at a point and cannot place a given item
    /// there, so `item` is not used.
    @discardableResult
    open func popUp(positioning item: NSMenuItem?, at location: NSPoint, in view: NSView?) -> Bool {
        guard let (element, point) = _placement(of: location, in: view) else { return false }
        return _popUpModal(at: point, in: element, contextView: view)
    }

    /// Shows `menu` as a context menu for an event in `view`, and tracks it
    /// until the user chooses an item or dismisses it.
    open class func popUpContextMenu(_ menu: NSMenu, with event: NSEvent, for view: NSView) {
        let location = view.convert(event.locationInWindow, from: nil)
        guard let (element, point) = menu._placement(of: location, in: view) else { return }
        _ = menu._popUpModal(at: point, in: element, contextView: view)
    }

    /// Enables or disables each item by asking its target, when
    /// `autoenablesItems` is true. See `_validate(_:)` for how.
    open func update() {
        guard autoenablesItems else { return }
        for item in _items where !item.isSeparatorItem && !item.isSectionHeader {
            let enabled = _validate(item)
            if item.isEnabled != enabled { item.isEnabled = enabled }
        }
    }

    /// Sends the item's action to its target, or along the responder chain
    /// when it has none, posting the will-send and did-send notifications
    /// around it. An item of a pop-up button's menu becomes the button's
    /// selected item first, and sends the button's action if it has none.
    open func performActionForItem(at index: Int) {
        let item = _items[index]
        guard item.action != nil || _popUpButton != nil else { return }
        let userInfo: [AnyHashable: Any] = ["MenuItem": item]
        NotificationCenter.default.post(name: NSMenu.willSendActionNotification, object: self, userInfo: userInfo)
        _popUpButton?._performChosen(item)
        if let action = item.action {
            NSApplication.shared.sendAction(action, to: _target(for: item) ?? item.target, from: item)
        }
        NotificationCenter.default.post(name: NSMenu.didSendActionNotification, object: self, userInfo: userInfo)
    }

    /// Dismisses the menu and ends the menu tracking it is part of: the
    /// outermost open menu is closed, with every submenu open in it, and
    /// nothing is chosen. The delegates hear `menuDidClose` as the menus
    /// close, innermost first, when the platform reports it (now or on a
    /// later turn of the loop). With the menu not open there is nothing to
    /// cancel.
    open func cancelTracking() {
        guard _isOpen else { return }
        let root = _NSMenuTracking.root ?? self
        _NSMenuTracking.pendingChoice = nil
        (root._platformMenu ?? _platformMenu)?.dismiss()
    }

    /// As `cancelTracking()`: the platform's menus close without animating
    /// or not as the platform does.
    open func cancelTrackingWithoutAnimation() {
        cancelTracking()
    }

    /// Performs the action of the enabled item, in this menu or a submenu,
    /// whose key equivalent the event is. See Menus/KeyEquivalents.swift.
    open func performKeyEquivalent(with event: NSEvent) -> Bool {
        _performKeyEquivalent(with: event)
    }

    /// Something about the items changed: the platform menu, if there is
    /// one, is brought up to date on the next turn of the loop.
    func _menuDidChange() {
        _changeCount += 1
        _needsPlatformSync = true
        _schedulePlatformSync()
        _popUpButton?._popUpMenuDidChange()
    }
}

/// Is told when a menu opens and closes, and can fill it in on demand.
///
/// Every requirement is optional in Apple's protocol and has a default here.
@preconcurrency @MainActor public protocol NSMenuDelegate: NSObjectProtocol {
    func menuNeedsUpdate(_ menu: NSMenu)
    func menuWillOpen(_ menu: NSMenu)
    func menuDidClose(_ menu: NSMenu)
    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?)
}

extension NSMenuDelegate {
    public func menuNeedsUpdate(_ menu: NSMenu) {}
    public func menuWillOpen(_ menu: NSMenu) {}
    public func menuDidClose(_ menu: NSMenu) {}
    public func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {}
}

/// One command, submenu or separator in a menu.
@preconcurrency @MainActor open class NSMenuItem: NSObject, NSValidatedUserInterfaceItem, NSUserInterfaceItemIdentification {
    public init(title string: String, action selector: Selector?, keyEquivalent charCode: String) {
        title = string
        action = selector
        keyEquivalent = charCode
        NSMenuItem._lastPlatformTag += 1
        _platformTag = NSMenuItem._lastPlatformTag
        super.init()
    }

    public convenience override init() { self.init(title: "", action: nil, keyEquivalent: "") }

    /// A line that separates groups of items.
    open class func separator() -> NSMenuItem {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item._isSeparator = true
        item.isEnabled = false
        return item
    }

    /// A heading over the items that follow it: its title is shown, and it
    /// cannot be chosen.
    open class func sectionHeader(title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item._isSectionHeader = true
        item.isEnabled = false
        return item
    }

    private var _isSeparator = false
    private var _isSectionHeader = false

    open var isSeparatorItem: Bool { _isSeparator }

    /// Whether the item is a section header (`sectionHeader(title:)`).
    open var isSectionHeader: Bool { _isSectionHeader }

    /// The item's tag in the platform's menus. Unique in the process, so
    /// that an item can be found by it in any menu or submenu.
    let _platformTag: UInt64
    private static var _lastPlatformTag: UInt64 = 0

    weak var _menu: NSMenu?

    /// The menu that holds the item.
    open var menu: NSMenu? {
        get { _menu }
        set { _menu = newValue }
    }

    /// Tells the menu that holds the item that the item changed.
    private func _changed() { _menu?._menuDidChange() }

    open var title: String { didSet { if title != oldValue { _changed() } } }
    open var attributedTitle: NSAttributedString? { didSet { _changed() } }
    open weak var target: AnyObject?
    open var action: Selector? { didSet { if action != oldValue { _changed() } } }
    open var tag: Int = 0
    open var keyEquivalent: String { didSet { if keyEquivalent != oldValue { _changed() } } }
    open var keyEquivalentModifierMask: NSEvent.ModifierFlags = [.command] {
        didSet { if keyEquivalentModifierMask != oldValue { _changed() } }
    }
    open var isEnabled: Bool = true { didSet { if isEnabled != oldValue { _changed() } } }
    open var isHidden: Bool = false { didSet { if isHidden != oldValue { _changed() } } }
    open var isAlternate: Bool = false { didSet { if isAlternate != oldValue { _changed() } } }
    open var state: NSControl.StateValue = .off { didSet { if state != oldValue { _changed() } } }
    open var image: NSImage? { didSet { if image !== oldValue { _changed() } } }
    open var onStateImage: NSImage?
    open var offStateImage: NSImage?
    open var mixedStateImage: NSImage?
    open var indentationLevel: Int = 0
    open var toolTip: String? { didSet { if toolTip != oldValue { _changed() } } }
    open var representedObject: Any?
    open var view: NSView?
    open var identifier: NSUserInterfaceItemIdentifier?

    open var submenu: NSMenu? {
        didSet {
            guard submenu !== oldValue else { return }
            if oldValue?.supermenu === _menu { oldValue?.supermenu = nil }
            submenu?.supermenu = _menu
            _changed()
        }
    }

    open var hasSubmenu: Bool { submenu != nil }
    open var parent: NSMenuItem? { _menu?.supermenu?.items.first { $0.submenu === _menu } }
    open var isHiddenOrHasHiddenAncestor: Bool { isHidden || (parent?.isHiddenOrHasHiddenAncestor ?? false) }
}
