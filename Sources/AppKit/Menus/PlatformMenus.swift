import WSUPlatform

// How an NSMenu is shown: by a platform menu of its own, made the first time
// the menu is shown (in the menu bar, as a pop-up, as a context menu, or as
// the submenu of one of those), and kept in step with it from then on.
//
// Items. Each NSMenuItem has a tag that is unique in the process, so a test
// can find it in any menu. Separators, hidden items, and items that mean
// nothing here (see `_isShownOnPlatform`) are left out; separators that would
// then stand at an end or next to another are dropped. A change to the items
// reaches the platform on the next turn of the loop, and at once when the
// menu is about to be shown.
//
// Enabling. With `autoenablesItems`, an item's enabled state is decided when
// its menu opens: the platform's `willOpen` validates every item (see
// `_validate`). While the menu is closed, the platform is given each item as
// enabled when validation could enable it (it has an action or a submenu), so
// that the platform's shortcut matching finds it: the platform opens the menus
// on the way to a shortcut's item, which validates it, and does not choose an
// item that turned out disabled. That is AppKit's order for a key equivalent:
// find the item, validate it, perform it if it is enabled.
//
// Tracking. The first menu to open starts a tracking session and the last to
// close ends it. AppKit tells a menu's delegate that it closed before the
// chosen item's action is sent, so a choice made while menus are open is held
// until the session ends, and then performed. Apple does not document this
// order; it is what AppKit does.

/// A menu, held weakly by what crosses to the main queue for it.
struct _WeakMenu {
    weak var menu: NSMenu?
}

/// The tracking session in progress: the menus the user has open.
@MainActor
enum _NSMenuTracking {
    /// The outermost menu open now.
    static weak var root: NSMenu?
    /// The item chosen during the session, performed when it ends.
    static var pendingChoice: (menu: NSMenu, item: NSMenuItem)?
    /// Whether the diagnostic about items with custom views was printed.
    static var reportedCustomView = false
}

extension NSMenu {
    // MARK: The platform menu

    /// The platform menu, made the first time it is asked for, with its items
    /// up to date.
    func _ensurePlatformMenu() -> any PlatformMenu {
        if let existing = _platformMenu {
            _syncPlatformIfNeeded()
            return existing
        }
        let made = Platform.current.makeMenu(title: title)
        let box = _UncheckedBox(_WeakMenu(menu: self))
        made.chosen = { tag in box.value.menu?._platformChose(tag) }
        made.willOpen = { box.value.menu?._platformWillOpen() }
        made.closed = { box.value.menu?._platformDidClose() }
        _platformMenu = made
        _needsPlatformSync = true
        _syncPlatformIfNeeded()
        return made
    }

    /// Brings the platform menu up to date on the next turn of the loop.
    func _schedulePlatformSync() {
        guard _platformMenu != nil, !_platformSyncScheduled else { return }
        _platformSyncScheduled = true
        let box = _UncheckedBox(_WeakMenu(menu: self))
        Platform.current.post {
            guard let menu = box.value.menu else { return }
            menu._platformSyncScheduled = false
            menu._syncPlatformIfNeeded()
        }
    }

    /// Gives the platform menu the menu's title and items, if they changed.
    func _syncPlatformIfNeeded() {
        guard let platformMenu = _platformMenu, _needsPlatformSync else { return }
        _needsPlatformSync = false
        if platformMenu.title != title { platformMenu.title = title }
        platformMenu.items = _platformItems()
    }

    /// The items as the platform shows them.
    func _platformItems() -> [MenuItem] {
        let isMainMenu = NSApplication.shared.mainMenu === self
        // A pull-down button shows its menu's first item as its title.
        let hidesFirst = _popUpButton?._hidesFirstItem ?? false
        var result: [MenuItem] = []
        // A plain separator, not a section header, which the platform also
        // holds as a separator (with a title).
        func endsWithSeparator() -> Bool { result.last.map { $0.isSeparator && !$0.isSectionHeader } ?? false }
        for (index, item) in items.enumerated() where item._isShownOnPlatform && !(hidesFirst && index == 0) {
            if item.isSeparatorItem {
                if !result.isEmpty, !endsWithSeparator() { result.append(.separator) }
                continue
            }
            if item.isSectionHeader {
                // The platform's header is a separator with a title; one
                // without a title is a plain separator.
                let header = item.attributedTitle?.string ?? item.title
                if !header.isEmpty {
                    result.append(.sectionHeader(header))
                } else if !result.isEmpty, !endsWithSeparator() {
                    result.append(.separator)
                }
                continue
            }
            if item.view != nil, !_NSMenuTracking.reportedCustomView {
                _NSMenuTracking.reportedCustomView = true
                print("WinSwiftUI: a menu item's custom view cannot be shown in the platform's menus; its title is shown")
            }
            var title = item.attributedTitle?.string ?? item.title
            if isMainMenu {
                // The menu bar shows the application menu by the
                // application's name and the others by their submenus'
                // titles, whatever their items' titles are, as macOS does.
                title = index == 0 ? _NSMainMenu.applicationName : (item.submenu?.title ?? title)
            }
            let state: MenuItemState
            switch item.state {
            case .on: state = .on
            case .mixed: state = .mixed
            default: state = .off
            }
            // AppKit never changes an item's state itself, so the platform
            // is not asked to toggle it: the action does that.
            result.append(MenuItem(
                title: title, tag: item._platformTag, isEnabled: _platformIsEnabled(item), state: state, isToggle: false,
                shortcut: _NSKeyEquivalent.shortcut(item.keyEquivalent, mask: item.keyEquivalentModifierMask),
                image: item.image?._platformImage(), submenu: item.submenu?._ensurePlatformMenu(),
                tooltip: item.toolTip))
        }
        while endsWithSeparator() { result.removeLast() }
        return result
    }

    /// Whether the platform shows an item enabled. See the note at the top
    /// of the file.
    func _platformIsEnabled(_ item: NSMenuItem) -> Bool {
        if !autoenablesItems || _isOpen { return item.isEnabled }
        return item.hasSubmenu || item.action != nil || _popUpButton != nil
    }

    // MARK: Opening, choosing and closing

    /// The platform is about to show the menu. The delegate fills it in,
    /// the items are validated, and the delegate is told it opens; items it
    /// adds then are validated too. Apple documents no order between the
    /// delegate's `menuWillOpen` and validation; this follows AppKit, which
    /// validates when the menu is populated.
    func _platformWillOpen() {
        guard !_isOpen else { return }
        if _NSMenuTracking.root == nil {
            _NSMenuTracking.root = self
            _NSMenuTracking.pendingChoice = nil
            NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: self)
        }
        _isOpen = true
        _popUpButton?._menuWillPopUp()
        delegate?.menuNeedsUpdate(self)
        update()
        let validated = _changeCount
        delegate?.menuWillOpen(self)
        if _changeCount != validated { update() }
        _needsPlatformSync = true
        _syncPlatformIfNeeded()
    }

    /// The platform closed the menu. The delegate is told; when this was the
    /// outermost open menu, the session ends and the chosen item, if any,
    /// sends its action.
    func _platformDidClose() {
        guard _isOpen else { return }
        _isOpen = false
        delegate?.menuDidClose(self)
        // Back to the states the platform keeps while the menu is closed.
        _needsPlatformSync = true
        _syncPlatformIfNeeded()
        guard _NSMenuTracking.root === self else { return }
        _NSMenuTracking.root = nil
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: self)
        if let choice = _NSMenuTracking.pendingChoice {
            _NSMenuTracking.pendingChoice = nil
            choice.menu._perform(choice.item)
        }
    }

    /// The user chose the item with `tag` in this menu.
    func _platformChose(_ tag: UInt64) {
        guard let item = items.first(where: { $0._platformTag == tag }) else { return }
        // Chosen without the menu opening (an item of the menu bar itself):
        // validated now, as a key equivalent's item is.
        if autoenablesItems, !_isOpen { item.isEnabled = _validate(item) }
        guard item.isEnabled else { return }
        if _NSMenuTracking.root != nil {
            _NSMenuTracking.pendingChoice = (self, item)
        } else {
            _perform(item)
        }
    }

    /// Sends an item's action, as `performActionForItem(at:)` does.
    func _perform(_ item: NSMenuItem) {
        let index = index(of: item)
        guard index >= 0 else { return }
        performActionForItem(at: index)
    }

    /// Shows the menu at a point in an element and waits until it closes.
    /// Items without a target in a context menu look for one along the
    /// responder chain of `contextView` first.
    func _popUpModal(at point: CGPoint, in element: any PlatformElement, contextView: NSView?) -> Bool {
        let platformMenu = _ensurePlatformMenu()
        let outer = _contextView
        if let contextView { _contextView = contextView }
        defer { _contextView = outer }
        return platformMenu.popUpModal(at: point, in: element)
    }

    /// Where a point in a view's coordinates is in the view's element, or
    /// where a point on the screen is in the root element of the key window
    /// (or the main window, or the frontmost one) when there is no view.
    func _placement(of location: NSPoint, in view: NSView?) -> (any PlatformElement, CGPoint)? {
        if let view, !(view is _NSWindowFrameView) {
            guard let element = view._element else { return nil }
            let space = _NSGeometry.ViewSpace(bounds: view.bounds, elementSize: view.frame.size, isFlipped: view.isFlipped)
            let t = _NSGeometry.drawingTransform(for: space)
            let x = Double(location.x), y = Double(location.y)
            return (element, CGPoint(x: t.a * x + t.c * y + t.tx, y: t.b * x + t.d * y + t.ty))
        }
        let application = NSApplication.shared
        let window: NSWindow?
        let inWindow: NSPoint
        if let view {
            window = view.window
            inWindow = location
        } else {
            window = application.keyWindow ?? application.mainWindow ?? application._orderedInWindows.last { $0.isVisible }
            inWindow = window?.convertPoint(fromScreen: location) ?? location
        }
        guard let window, let root = window._rootElement else { return nil }
        return (root, _NSGeometry.contentPoint(fromWindow: inWindow, contentArea: window._contentArea))
    }

    // MARK: Validation

    /// The view whose responder chain this menu's items search for a target:
    /// the context view of this menu or of the nearest menu above it.
    var _sessionContextView: NSView? {
        var menu: NSMenu? = self
        while let current = menu {
            if let view = current._contextView { return view }
            menu = current.supermenu
        }
        return nil
    }

    /// The object that would receive an item's action: its target if that
    /// implements the action, otherwise the first object along the responder
    /// chain that does. A context menu's chain starts at its view; the
    /// others' at the key window's first responder.
    func _target(for item: NSMenuItem) -> AnyObject? {
        guard let action = item.action else { return nil }
        if let target = item.target { return _objcResponds(target, to: action) ? target : nil }
        if let view = _sessionContextView {
            return NSMenu._contextChain(from: view).first { _objcResponds($0, to: action) }
        }
        return NSApplication.shared.target(forAction: action, to: nil, from: item) as AnyObject?
    }

    /// The responder chain of a context menu: the view and its next
    /// responders, then the window's delegate, the application and its
    /// delegate.
    static func _contextChain(from view: NSView) -> [AnyObject] {
        var chain: [AnyObject] = []
        var responder: NSResponder? = view
        while let current = responder, !chain.contains(where: { $0 === current }) {
            chain.append(current)
            responder = current.nextResponder
        }
        if let window = view.window {
            if !chain.contains(where: { $0 === window }) { chain.append(window) }
            if let delegate = window.delegate { chain.append(delegate) }
        }
        let application = NSApplication.shared
        chain.append(application)
        if let delegate = application.delegate { chain.append(delegate) }
        return chain
    }

    /// Whether an item is enabled, as AppKit's automatic enabling decides:
    /// an item with a submenu is; an item with no action, or whose action
    /// nothing would receive, is not; otherwise the receiver decides, with
    /// `validateMenuItem(_:)` if it has it, else `validateUserInterfaceItem(_:)`,
    /// and is enabled if it has neither. An item of a pop-up button's menu
    /// with no action sends the button's, and is enabled.
    func _validate(_ item: NSMenuItem) -> Bool {
        if item.hasSubmenu || item.action == nil && _popUpButton != nil { return true }
        guard let target = _target(for: item) else { return false }
        if let validator = target as? NSMenuItemValidation { return validator.validateMenuItem(item) }
        if case .handled(let answer) = _objcSend(target, "validateMenuItem:", [item]) { return answer as? Bool ?? true }
        if let validator = target as? NSUserInterfaceValidations { return validator.validateUserInterfaceItem(item) }
        if case .handled(let answer) = _objcSend(target, "validateUserInterfaceItem:", [item]) {
            return answer as? Bool ?? true
        }
        return true
    }
}

extension NSMenuItem {
    /// Whether the item is given to the platform. Hidden items are not, nor
    /// are alternates, which macOS shows in place of their item while Option
    /// is held and Windows menus have no place for, nor the items whose
    /// standard actions mean nothing here: the Services submenu, and Hide,
    /// Hide Others and Show All.
    var _isShownOnPlatform: Bool {
        if isHidden || isAlternate { return false }
        if let action, _NSMainMenu.meaninglessActions.contains(action) { return false }
        if let submenu, let services = NSApplication.shared.servicesMenu, submenu === services { return false }
        return true
    }
}
