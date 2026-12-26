import WSUPlatform

// Context menus.
//
// A view's `menu` is its element's context menu, so the platform shows it
// wherever it shows context menus of its own accord (the keyboard's menu key,
// a secondary click nothing handled). Items without a target search the
// view's responder chain, as a context menu's do.
//
// A secondary press that reaches a view goes the AppKit way:
// `rightMouseDown(with:)` asks `menu(for:)` and shows the answer with
// `NSMenu.popUpContextMenu(_:with:for:)`, which waits for the menu as
// AppKit's does. That handles the press, so the platform does not show the
// element's context menu as well.

extension NSView {
    /// Gives the view's element the view's menu as its context menu.
    func _syncContextMenu() {
        guard let element = _element, !(self is _NSWindowFrameView) else { return }
        var platformMenu: (any PlatformMenu)?
        if let menu = _contextMenu {
            menu._contextView = self
            platformMenu = menu._ensurePlatformMenu()
        }
        if element.contextMenu !== platformMenu { element.contextMenu = platformMenu }
    }
}
