import WSUPlatform

// What the controls and the text view share about the platform element that
// shows them: how AppKit's values map to the platform's, and how a native
// control's keyboard focus is told to the window.
//
// A control's view keeps its container element, as every view does, and
// shows one platform control, field or text element inside it, filling its
// bounds. That element is made when the view's element is (the view entered
// a window) and released with it. State set while the view has no element is
// kept in the view and pushed when the element is made. The element is the
// view's hosted element (`NSView._hostedElement`), which AppKit keeps behind
// the view's subviews and as large as its bounds.

/// Why editing ended: the values of AppKit's `NSTextMovement`, carried in a
/// notification's user info under "NSTextMovement".
enum _NSTextMovement {
    static let other = 0
    static let `return` = 0x10
    static let tab = 0x11
    static let backtab = 0x12
    static let cancel = 0x17
    static let key = "NSTextMovement"
}

enum _NSControlMapping {
    static func controlSize(_ size: NSControl.ControlSize) -> WSUPlatform.ControlSize {
        switch size {
        case .regular: return .regular
        case .small: return .small
        case .mini: return .mini
        case .large: return .large
        }
    }

    /// Natural and justified text is laid out from the leading edge: the
    /// platform has neither.
    static func alignment(_ alignment: NSTextAlignment) -> TextAlignment {
        switch alignment {
        case .center: return .center
        case .right: return .trailing
        case .left, .natural, .justified: return .leading
        }
    }

    /// How text that does not fit ends: with an ellipsis at the head, the
    /// middle or the tail, or clipped at the edge with no ellipsis. Where a
    /// wrapping mode's text runs out of lines, it ends at the tail.
    static func truncation(_ mode: NSLineBreakMode) -> TextTruncation {
        switch mode {
        case .byTruncatingHead: return .head
        case .byTruncatingMiddle: return .middle
        case .byClipping: return .clip
        case .byWordWrapping, .byCharWrapping, .byTruncatingTail: return .tail
        }
    }

    /// The font a control shows text in when it was given none: the system
    /// font at the size for the control's size, as AppKit's controls use.
    static func defaultFont(for size: NSControl.ControlSize) -> NSFont {
        .systemFont(ofSize: NSFont.systemFontSize(for: size))
    }
}

extension NSView {
    /// Set while the window is being told that the platform focused one of
    /// its controls, so that a text field keeps the selection the user's
    /// click made instead of selecting everything.
    static var _focusArrivesFromPlatform = false

    /// Tells the window when the platform's keyboard focus enters or leaves
    /// `element`, which shows this view.
    func _installFocusFeedback(on element: any PlatformElement) {
        element.input.focusChanged = { [weak self, weak element] focused in
            guard let self, let element else { return }
            self._platformFocusChanged(focused, element: element)
        }
    }

    /// The user focused the control, or focus left it. Gaining focus makes
    /// the view first responder (a text field passes the role to its field
    /// editor); a view that does not accept the role is not given it. If the
    /// first responder refuses to resign, focus goes back to it. Focus that
    /// moved to another element of the window that no responder took it
    /// for makes the window first responder; focus that moved nowhere (the
    /// element was hidden, removed, or its window closed) changes nothing.
    func _platformFocusChanged(_ focused: Bool, element: any PlatformElement) {
        guard let window else { return }
        if focused {
            if let current = window.firstResponder as? NSView, current._focusElement === element { return }
            guard acceptsFirstResponder else { return }
            NSView._focusArrivesFromPlatform = true
            defer { NSView._focusArrivesFromPlatform = false }
            if !window.makeFirstResponder(self) { window._syncPlatformFocus() }
        } else {
            guard let platformWindow = window._displayingPlatformWindow, platformWindow.isVisible,
                  let now = platformWindow.focusedElement, now !== element else { return }
            window._platformFocusMovedAway(from: self)
        }
    }

    /// Whether the window's first responder is shown by `element`: this
    /// view, or a field editor working on this view's field.
    func _firstResponderIsShown(by element: any PlatformElement) -> Bool {
        guard let current = window?.firstResponder as? NSView else { return false }
        return current._focusElement === element
    }
}

extension NSColor {
    /// The colour as the platform takes it. A system colour is resolved
    /// against the appearance in effect now.
    var _resolvedForPlatform: PlatformColor { _platformColor }
}
