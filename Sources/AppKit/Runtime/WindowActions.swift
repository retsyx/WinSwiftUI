import ShimSupport

// The window's own action methods that Apple does not declare in Swift, and
// the validation of the items that send them.
//
// AppKit's window answers `undo:` and `redo:` from the Edit menu, which
// travel the responder chain from the first responder, by undoing or
// redoing with the undo manager of the first responder (a text view whose
// delegate gives it one of its own uses that one; every other responder
// finds the window's). It validates their items: enabled while the undo
// manager can undo or redo, and titled with the manager's
// `undoMenuItemTitle` and `redoMenuItemTitle` ("Undo Typing"). It titles an
// item that sends `toggleFullScreen:` "Enter Full Screen" or "Exit Full
// Screen" as the window is, and enables it while the window may enter or is
// in full screen.
//
// The two actions are registered with the selector runtime
// (StandardActions.swift) and are not public members: Apple's NSWindow has
// no `undo(_:)` or `redo(_:)` that Swift can call. Validation is registered
// as `validateMenuItem:` for the same reason; an item for any other action
// the window answers is enabled, as before.

extension NSWindow {
    /// The undo manager `undo:` and `redo:` act on: the first responder's.
    var _actionUndoManager: UndoManager? { (firstResponder ?? self).undoManager }

    /// Undoes the last group of the first responder's undo manager. With
    /// nothing to undo, nothing happens (its item is disabled then).
    func _undo(_ sender: Any?) {
        guard let manager = _actionUndoManager, manager.canUndo else { return }
        manager.undo()
    }

    /// Redoes the last undone group, if there is one.
    func _redo(_ sender: Any?) {
        guard let manager = _actionUndoManager, manager.canRedo else { return }
        manager.redo()
    }

    /// Whether an item that sends one of the window's actions is enabled,
    /// and its title for Undo, Redo and full screen (see the top of the file).
    func _validateWindowMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case Selector("undo:"):
            let manager = _actionUndoManager
            item.title = manager?.undoMenuItemTitle ?? "Undo"
            return manager?.canUndo ?? false
        case Selector("redo:"):
            let manager = _actionUndoManager
            item.title = manager?.redoMenuItemTitle ?? "Redo"
            return manager?.canRedo ?? false
        case Selector("toggleFullScreen:"):
            let isFullScreen = styleMask.contains(.fullScreen)
            item.title = isFullScreen ? "Exit Full Screen" : "Enter Full Screen"
            return isFullScreen || _canEnterFullScreen
        default:
            return true
        }
    }
}

extension NSMenu {
    /// For a menu bar built outside `NSMenu`, as the SwiftUI layer builds a
    /// scene's: an item that sends `action` to the first responder, validated
    /// as a menu with `autoenablesItems` validates its items when it opens.
    /// Returns whether it is enabled and its title after validation, which
    /// the receiver may have changed (Undo and Redo take the undo manager's
    /// titles).
    public static func _validateFirstResponderItem(title: String, action: Selector) -> (isEnabled: Bool, title: String) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        let isEnabled = NSMenu(title: "")._validate(item)
        return (isEnabled, item.title)
    }
}
