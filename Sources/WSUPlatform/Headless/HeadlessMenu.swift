import Foundation

/// A menu that records its items and lets a test choose from it.
///
/// A menu opens (calling `willOpen`) when it pops up as a context menu or
/// from a button, when a test opens it, or on the way to an item a test
/// chooses; it closes (calling `closed`) after an item is chosen or when a
/// test dismisses it. A menu installed as a window's menu bar never opens or
/// closes itself; its submenus do.
///
/// Choosing an enabled item: every menu on the way to it opens (outermost
/// first, calling `willOpen` on those not open yet), a toggle item's state
/// flips (mixed becomes on), the menu holding the item gets `chosen(tag)`,
/// and the opened menus close (innermost first). Choosing a disabled item
/// does nothing. If `willOpen` disables the item, the choice does nothing
/// further and the menus stay open, as they would for a user who sees the
/// item disabled; `userDismisses()` closes them. To let `willOpen` enable
/// an item before it is chosen, open the menu first with `userOpens()`.
///
/// Separators and section headers (separators with a title) cannot be
/// chosen and have no tag to be found by. `dismiss()` closes the menu as
/// `userDismisses()` does, calling `closed` at once.
@MainActor
public final class HeadlessMenu: PlatformMenu {
    public var title: String
    public var items: [MenuItem] = []
    public var chosen: (@MainActor (UInt64) -> Void)?
    public var willOpen: (@MainActor () -> Void)?
    public var closed: (@MainActor () -> Void)?

    public private(set) var isOpen = false
    /// How many times the menu opened.
    public private(set) var openCount = 0
    /// Where the last `popUp` showed it, in `popUpElement`'s coordinates.
    public private(set) var popUpLocation: CGPoint?
    public private(set) weak var popUpElement: HeadlessElement?

    /// Whether the last pop-up was `popUpModal`.
    public private(set) var lastPopUpWasModal = false

    var menuBarUseCount = 0
    /// The menu is some window's menu bar.
    public var isMenuBar: Bool { menuBarUseCount > 0 }
    private unowned let platform: HeadlessPlatform

    init(platform: HeadlessPlatform, title: String) {
        self.platform = platform
        self.title = title
    }

    /// Replaces the first item with the tag. Stops when there is none.
    public func updateItem(tag: UInt64, to item: MenuItem) {
        guard let index = indexOfItem(tagged: tag) else {
            preconditionFailure("HeadlessMenu.updateItem: menu \"\(title)\" has no item with tag \(tag)")
        }
        items[index] = item
    }

    /// Records where the menu was shown and opens it, calling `willOpen`.
    public func popUp(at location: CGPoint, in element: any PlatformElement) {
        popUpLocation = location
        popUpElement = element as? HeadlessElement
        lastPopUpWasModal = false
        open()
    }

    /// Answered from the platform's queue (`queueMenuResponse`), like the
    /// blocking dialogs: records where the menu was shown, opens it
    /// (`willOpen`), then acts as `userChooses(tag:)` or `userDismisses()`
    /// would, and returns whether an item was chosen. A chosen item that
    /// turns out disabled is not chosen, and the menu then closes as if
    /// dismissed, since the call returns only once the menu has closed.
    /// Stops, naming the menu, when no response is queued.
    public func popUpModal(at location: CGPoint, in element: any PlatformElement) -> Bool {
        let response = platform.takeMenuResponse(for: self)
        popUpLocation = location
        popUpElement = element as? HeadlessElement
        lastPopUpWasModal = true
        open()
        switch response {
        case .choose(let tag):
            if userChooses(tag: tag) { return true }
            userDismisses()
            return false
        case .dismiss:
            userDismisses()
            return false
        }
    }

    /// The first item with the tag, not counting separators.
    public func item(tagged tag: UInt64) -> MenuItem? {
        indexOfItem(tagged: tag).map { items[$0] }
    }

    func indexOfItem(tagged tag: UInt64) -> Int? {
        items.firstIndex { !$0.isSeparator && $0.tag == tag }
    }

    func open() {
        guard !isOpen else { return }
        isOpen = true
        openCount += 1
        willOpen?()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        closed?()
    }

    // MARK: The user

    /// Opens the menu, calling `willOpen` if it was closed.
    public func userOpens() {
        open()
    }

    /// Closes the menu and its open submenus, innermost first.
    public func userDismisses() {
        guard isOpen || isMenuBar else { return }
        for item in items {
            if let submenu = item.submenu as? HeadlessMenu, submenu.isOpen { submenu.userDismisses() }
        }
        close()
    }

    /// How many times the app called `dismiss()`.
    public private(set) var dismissCount = 0

    /// The app closes the menu, as `userDismisses()` does.
    public func dismiss() {
        dismissCount += 1
        userDismisses()
    }

    /// Chooses the item with the tag in this menu or one of its submenus.
    /// Returns whether it was chosen. Stops when there is no such item.
    @discardableResult
    public func userChooses(tag: UInt64) -> Bool {
        guard let path = path(toItemTagged: tag) else {
            preconditionFailure("HeadlessMenu.userChooses: menu \"\(title)\" has no item with tag \(tag)")
        }
        let holder = path[path.count - 1]
        guard holder.item(tagged: tag)?.isEnabled == true else { return false }
        let opened = path.filter { !$0.isMenuBar }
        for menu in opened { menu.open() }
        return Self.choose(tag: tag, in: holder, closing: opened)
    }

    /// Chooses the item if it is enabled, then closes `menus` innermost first.
    static func choose(tag: UInt64, in menu: HeadlessMenu, closing menus: [HeadlessMenu]) -> Bool {
        guard let index = menu.indexOfItem(tagged: tag), menu.items[index].isEnabled else { return false }
        if menu.items[index].isToggle {
            menu.items[index].state = menu.items[index].state == .on ? .off : .on
        }
        menu.chosen?(tag)
        for opened in menus.reversed() { opened.close() }
        return true
    }

    /// This menu and the submenus leading to the item with the tag.
    func path(toItemTagged tag: UInt64, depth: Int = 0) -> [HeadlessMenu]? {
        guard depth < 64 else { return nil }
        if indexOfItem(tagged: tag) != nil { return [self] }
        for item in items {
            if let submenu = item.submenu as? HeadlessMenu,
               let rest = submenu.path(toItemTagged: tag, depth: depth + 1) {
                return [self] + rest
            }
        }
        return nil
    }

    /// The first item, depth first, whose shortcut is `shortcut`, enabled or
    /// not (its menus' `willOpen` may change that), with the menus leading to it.
    func path(toShortcut shortcut: KeyShortcut, depth: Int = 0) -> ([HeadlessMenu], UInt64)? {
        guard depth < 64 else { return nil }
        for item in items where !item.isSeparator {
            if let itemShortcut = item.shortcut,
               itemShortcut.virtualKey == shortcut.virtualKey,
               itemShortcut.modifiers.subtracting(.capsLock) == shortcut.modifiers {
                return ([self], item.tag)
            }
            if let submenu = item.submenu as? HeadlessMenu,
               let (rest, tag) = submenu.path(toShortcut: shortcut, depth: depth + 1) {
                return ([self] + rest, tag)
            }
        }
        return nil
    }

    /// The items, one per line, for failure messages.
    public func describe() -> String {
        var lines = ["menu \(HeadlessElement.quoted(title))" + (isOpen ? " open" : "")]
        appendItems(to: &lines, depth: 1)
        return lines.joined(separator: "\n")
    }

    private func appendItems(to lines: inout [String], depth: Int) {
        guard depth < 64 else { return }
        let indent = String(repeating: "  ", count: depth)
        for item in items {
            if item.isSectionHeader {
                lines.append(indent + "## " + HeadlessElement.quoted(item.title))
                continue
            }
            if item.isSeparator {
                lines.append(indent + "---")
                continue
            }
            var parts = ["\(item.tag)", HeadlessElement.quoted(item.title)]
            if !item.isEnabled { parts.append("disabled") }
            if item.isDestructive { parts.append("destructive") }
            if item.state != .off { parts.append("state=\(item.state)") }
            if item.isToggle { parts.append("toggle") }
            if let shortcut = item.shortcut {
                parts.append("shortcut=\(shortcut.modifiers.rawValue)+0x\(String(shortcut.virtualKey, radix: 16))")
            }
            lines.append(indent + parts.joined(separator: " "))
            (item.submenu as? HeadlessMenu)?.appendItems(to: &lines, depth: depth + 1)
        }
    }
}
