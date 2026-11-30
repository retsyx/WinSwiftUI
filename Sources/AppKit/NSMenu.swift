import ShimSupport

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

    open var title: String
    open weak var delegate: (any NSMenuDelegate)?
    open var autoenablesItems: Bool = true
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

    open func addItem(_ newItem: NSMenuItem) {
        insertItem(newItem, at: _items.count)
    }

    open func insertItem(_ newItem: NSMenuItem, at index: Int) {
        precondition(newItem.menu == nil, "a menu item can belong to only one menu")
        _items.insert(newItem, at: index)
        newItem._menu = self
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
    }

    open func removeItem(at index: Int) {
        let item = _items.remove(at: index)
        item._menu = nil
    }

    open func removeAllItems() {
        for item in _items { item._menu = nil }
        _items.removeAll()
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

    // MARK: Showing a menu

    /// Shows the menu as a pop-up at `location` in `view`'s coordinates, or
    /// in screen coordinates when `view` is nil, and tracks it until the user
    /// chooses an item or dismisses it. Returns whether an item was chosen.
    @discardableResult
    open func popUp(positioning item: NSMenuItem?, at location: NSPoint, in view: NSView?) -> Bool { unimplemented() }

    /// Shows `menu` as a context menu for an event in `view`.
    open class func popUpContextMenu(_ menu: NSMenu, with event: NSEvent, for view: NSView) { unimplemented() }

    /// Enables or disables each item by asking its target, when
    /// `autoenablesItems` is true.
    open func update() { unimplemented() }

    open func performActionForItem(at index: Int) { unimplemented() }
    open func cancelTracking() { unimplemented() }
    open func performKeyEquivalent(with event: NSEvent) -> Bool { unimplemented() }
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

    private var _isSeparator = false

    open var isSeparatorItem: Bool { _isSeparator }

    weak var _menu: NSMenu?

    /// The menu that holds the item.
    open var menu: NSMenu? {
        get { _menu }
        set { _menu = newValue }
    }

    open var title: String
    open var attributedTitle: NSAttributedString?
    open weak var target: AnyObject?
    open var action: Selector?
    open var tag: Int = 0
    open var keyEquivalent: String
    open var keyEquivalentModifierMask: NSEvent.ModifierFlags = [.command]
    open var isEnabled: Bool = true
    open var isHidden: Bool = false
    open var isAlternate: Bool = false
    open var state: NSControl.StateValue = .off
    open var image: NSImage?
    open var onStateImage: NSImage?
    open var offStateImage: NSImage?
    open var mixedStateImage: NSImage?
    open var indentationLevel: Int = 0
    open var toolTip: String?
    open var representedObject: Any?
    open var view: NSView?
    open var identifier: NSUserInterfaceItemIdentifier?

    open var submenu: NSMenu? {
        didSet {
            guard submenu !== oldValue else { return }
            oldValue?.supermenu = nil
            submenu?.supermenu = _menu
        }
    }

    open var hasSubmenu: Bool { submenu != nil }
    open var parent: NSMenuItem? { _menu?.supermenu?.items.first { $0.submenu === _menu } }
    open var isHiddenOrHasHiddenAncestor: Bool { isHidden || (parent?.isHiddenOrHasHiddenAncestor ?? false) }
}
