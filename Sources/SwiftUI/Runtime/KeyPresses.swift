import WSUAppKit

// Key presses in SwiftUI content: `onKeyPress`.
//
// A press goes to the view that has focus and then to the views around it,
// until an action returns `.handled`. It does so before the focused control
// does anything with it: an `onKeyPress(.downArrow)` around a text field
// that has suggestions takes the arrow before the field moves its insertion
// point.
//
// The window therefore offers each key, after the keyboard shortcuts of its
// views and before its first responder, to the views in it
// (`NSView._takesKeyBeforeFirstResponder(_:)`), and a view that shows SwiftUI
// content dispatches it here. AppKit does this whichever way the key comes:
// from the platform, whose focused control has not seen it yet, or from an
// app that sends an event to the window itself. A key taken is not given to
// the first responder or to the control. The shortcuts of the window's menu
// bar go first too, though the platform matches them after the window's
// views: the window does not offer a key that is one.

/// The node of the `onKeyPress` modifiers.
@MainActor
internal final class _KeyPressNode: _ModifierNode<_KeyPressModifier> {
    /// Whether the action took the press.
    func takes(_ press: KeyPress) -> Bool {
        modifier.phases.contains(press.phase) && modifier.keys.contain(press) && modifier.action(press) == .handled
    }
}

extension _KeyPressModifier {
    @MainActor func _makeNode() -> _ViewNode { _KeyPressNode() }
}

extension KeyPress {
    /// The press that a key event of AppKit's is; nil for one that types
    /// nothing, such as a dead key or a key an input method takes.
    internal init?(_ event: NSEvent) {
        guard event.type == .keyDown || event.type == .keyUp,
              let characters = event.charactersIgnoringModifiers, let character = characters.first else { return nil }
        phase = event.type == .keyUp ? .up : event.isARepeat ? .repeat : .down
        switch character {
        // AppKit's delete key types DEL, and Enter on the keypad ETX.
        case "\u{7F}": key = .delete
        case "\u{03}": key = .return
        // A key is the same one with Shift down.
        default: key = KeyEquivalent(character.lowercased().first ?? character)
        }
        self.characters = characters
        var modifiers: EventModifiers = []
        let flags = event.modifierFlags
        if flags.contains(.capsLock) { modifiers.insert(.capsLock) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.numericPad) { modifiers.insert(.numericPad) }
        self.modifiers = modifiers
    }
}

extension _ViewHost {
    /// Sends a press to the view that has focus, and up from there. True
    /// when an action took it. `responder` is the first responder of the
    /// window the content is in, which has focus if it is inside the content.
    func performKeyPress(_ press: KeyPress, from responder: NSResponder? = nil) -> Bool {
        var node = (responder as? NSView).flatMap(hostedViewNode(containing:))
        if node == nil, let focused = focusedNode {
            // Focus on a view bound with `focused(_:)` is on the control in it.
            node = _firstFocusableControl(at: focused) ?? focused
        }
        while let current = node {
            if let handler = current as? _KeyPressNode, handler.takes(press) { return true }
            node = current.parent
        }
        return false
    }
}
