import ShimSupport
import WSUPlatform

/// A control that offers a choice of on and off: the platform's switch,
/// which the user clicks, drags or toggles from the keyboard. It has no
/// title and no cell.
@preconcurrency @MainActor open class NSSwitch: NSControl {
    private var _state = NSControl.StateValue.off

    /// `.on` or `.off`; any value but `.off` is on.
    open var state: NSControl.StateValue {
        get { _state }
        set {
            let state: NSControl.StateValue = newValue == .off ? .off : .on
            guard state != _state else { return }
            _state = state
            if let element = _shownElement { _pushState(to: element) }
        }
    }

    /// The state, as a number.
    open override var objectValue: Any? {
        get { NSNumber(value: state.rawValue) }
        set { state = NSControl.StateValue((newValue as? NSNumber)?.intValue ?? (newValue as? String).flatMap { Int($0) } ?? 0) }
    }

    /// A switch has no cell, and ignores one it is given.
    open override var cell: NSCell? {
        get { nil }
        set {}
    }

    /// Does what a click does: the state changes and the action is sent.
    open override func performClick(_ sender: Any?) {
        guard isEnabled else { return }
        state = state == .off ? .on : .off
        sendAction(action, to: target)
    }

    /// Every enabled control takes the keyboard focus on Windows, as with
    /// full keyboard access on a Mac, unless it refuses to.
    open override var acceptsFirstResponder: Bool { isEnabled && !refusesFirstResponder }

    // MARK: Showing the switch

    override func _makeShownElement() -> (any PlatformElement)? { Platform.current.makeControl(.toggle) }

    override func _pushState(to element: any PlatformElement) {
        super._pushState(to: element)
        guard let control = element as? any PlatformControl else { return }
        let value: Double = state == .off ? 0 : 1
        if control.value != value { control.value = value }
    }

    /// The platform's switch has moved when it tells of it.
    override func _installHandlers(on element: any PlatformElement) {
        super._installHandlers(on: element)
        guard let control = element as? any PlatformControl else { return }
        control.handlers.valueChanged = { [weak self] value in
            guard let self else { return }
            self.state = value == 0 ? .off : .on
            self.sendAction(self.action, to: self.target)
        }
    }

    // MARK: Events an app sends

    // The platform's control takes the user's presses itself.

    private var _isPressed = false

    open override func mouseDown(with event: NSEvent) { _isPressed = isEnabled }

    open override func mouseUp(with event: NSEvent) {
        guard _isPressed else { return }
        _isPressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { performClick(nil) }
    }
}
