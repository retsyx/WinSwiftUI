import CWSUBridge
import Foundation
import WSUPlatform

/// Lets `objects` go once the bridge has run everything queued on its UI
/// loop so far. For the boxes of windows and menus, whose callbacks the
/// header gives no way to clear: what the bridge has queued includes its own
/// release of a closed window, after which nothing calls back with the box.
@MainActor
func releaseAfterBridgeQueue(_ objects: [AnyObject]) {
    guard !objects.isEmpty else { return }
    final class Held {
        let objects: [AnyObject]
        init(_ objects: [AnyObject]) { self.objects = objects }
    }
    let context = PendingCallbacks.register(Held(objects))
    bridge.wsu_post({ context in _ = PendingCallbacks.take(context, as: Held.self) }, context)
}

final class MenuLifetime: @unchecked Sendable {
    let handle: OpaquePointer
    var boxes: [AnyObject] = []

    init(handle: OpaquePointer) {
        self.handle = handle
    }

    @MainActor
    func dispose() {
        HandleTable.forget(handle)
        // Whatever showed the menu let it go when its own Swift object went
        // (an element's context menu, a button's menu), or holds it in Swift
        // (a window's menu bar, a parent menu's items), and a menu keeps
        // itself alive while it pops up; so nothing shows it now.
        if BridgeMenu.clearsCallbacks {
            // From version 2: once cleared, no callback comes, queued ones
            // included, so the boxes can go at once.
            bridge.wsu_menu_set_callbacks(handle, nil)
            bridge.wsu_release(UnsafeMutableRawPointer(handle))
            boxes.removeAll()
            return
        }
        bridge.wsu_release(UnsafeMutableRawPointer(handle))
        releaseAfterBridgeQueue(boxes)
        boxes.removeAll()
    }
}

/// A menu of the bridge.
@MainActor
public final class BridgeMenu: PlatformMenu {
    public nonisolated let handle: OpaquePointer
    let lifetime: MenuLifetime
    private let box: CallbackBox<BridgeMenu>
    /// The menu itself while it pops up, so that its callbacks find it.
    private var shown: BridgeMenu?

    public var chosen: (@MainActor (UInt64) -> Void)?
    public var willOpen: (@MainActor () -> Void)?
    public var closed: (@MainActor () -> Void)?

    init(title: String) {
        let box = CallbackBox<BridgeMenu>()
        var c = WSUMenuCallbacks()
        c.context = box.context
        c.chosen = { context, tag in
            MainActor.assumeIsolated { CallbackBox<BridgeMenu>.owner(context)?.chosen?(tag) }
        }
        c.will_open = { context in
            MainActor.assumeIsolated { CallbackBox<BridgeMenu>.owner(context)?.willOpen?() }
        }
        c.closed = { context in
            MainActor.assumeIsolated {
                guard let menu = CallbackBox<BridgeMenu>.owner(context) else { return }
                let keep = menu.shown
                menu.shown = nil
                menu.closed?()
                withExtendedLifetime(keep) {}
            }
        }
        let created = title.withCString { bridge.wsu_menu_create($0, &c) }
        guard let handle = created else {
            checkImplemented("wsu_menu_create")
            fatalError("WinSwiftUI: the bridge could not make the menu \"\(title)\": \(bridgeLastError())")
        }
        self.handle = handle
        self.box = box
        self.title = title
        lifetime = MenuLifetime(handle: handle)
        lifetime.boxes.append(box)
        box.owner = self
        HandleTable.register(self, for: handle)
    }

    nonisolated deinit {
        disposeOnMainQueue(lifetime) { $0.dispose() }
    }

    /// Whether the DLL can clear a menu's callbacks (version 2 of the header).
    nonisolated static let clearsCallbacks: Bool =
        (try? BridgeLoader.shared())?.missingFunctions.contains("wsu_menu_set_callbacks") == false

    /// It can change at any time, open or not.
    public var title: String {
        didSet {
            guard title != oldValue else { return }
            title.withCString { bridge.wsu_menu_set_title(handle, $0) }
        }
    }

    private var storedItems: [MenuItem] = []

    /// The items hold their images and submenus, which keeps those alive
    /// for as long as the bridge shows them here.
    public var items: [MenuItem] {
        get { storedItems }
        set {
            storedItems = newValue
            let arena = CallArena()
            let converted = newValue.map { Self.convert($0, arena: arena) }
            withExtendedLifetime(arena) {
                bridge.wsu_menu_set_items(handle, arena.array(converted), Int32(converted.count))
            }
            checkImplemented("wsu_menu_set_items")
            // Replacing the items cleared their marks: destructive ones are
            // marked again.
            for item in newValue where item.isDestructive && !item.isSeparator {
                bridge.wsu_menu_set_item_destructive(handle, item.tag, true)
            }
        }
    }

    public func updateItem(tag: UInt64, to item: MenuItem) {
        let arena = CallArena()
        withExtendedLifetime(arena) {
            bridge.wsu_menu_update_item(handle, tag, arena.value(Self.convert(item, arena: arena)))
        }
        checkImplemented("wsu_menu_update_item")
        if item.isDestructive && !item.isSeparator { bridge.wsu_menu_set_item_destructive(handle, item.tag, true) }
        if let index = storedItems.firstIndex(where: { !$0.isSeparator && $0.tag == tag }) {
            storedItems[index] = item
        }
    }

    static func convert(_ item: MenuItem, arena: CallArena) -> WSUMenuItem {
        var c = WSUMenuItem()
        c.title = arena.string(item.title)
        c.is_separator = item.isSeparator
        c.enabled = item.isEnabled
        c.state = Convert.menuItemState(item.state)
        c.is_toggle = item.isToggle
        c.shortcut_key = item.shortcut?.virtualKey ?? 0
        c.shortcut_modifiers = item.shortcut?.modifiers.rawValue ?? 0
        c.image = item.image.map { BridgePlatform.image($0, "MenuItem.image").handle }
        c.submenu = item.submenu.map { BridgePlatform.menu($0, "MenuItem.submenu").handle }
        c.tag = item.tag
        c.tooltip = arena.string(item.tooltip)
        return c
    }

    public func popUp(at location: CGPoint, in element: any PlatformElement) {
        let anchor = BridgeElement.cast(element, "BridgeMenu.popUp")
        shown = self
        bridge.wsu_menu_popup(handle, anchor.handle, WSUPoint(location))
        checkImplemented("wsu_menu_popup")
    }

    public func popUpModal(at location: CGPoint, in element: any PlatformElement) -> Bool {
        let anchor = BridgeElement.cast(element, "BridgeMenu.popUpModal")
        let chose = bridge.wsu_menu_popup_modal(handle, anchor.handle, WSUPoint(location))
        checkImplemented("wsu_menu_popup_modal")
        return chose
    }

    /// `closed` comes for each menu that closes, innermost first, before
    /// this returns or later.
    public func dismiss() {
        bridge.wsu_menu_dismiss(handle)
    }
}
