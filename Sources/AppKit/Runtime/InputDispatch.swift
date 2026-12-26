import WSUPlatform

// Input, dispatched from the window as AppKit dispatches it.
//
// Input handlers are installed on the window's root element only. A pointer
// event that no native control or SwiftUI element handled bubbles up to it.
// There it becomes an NSEvent and goes through NSApplication.sendEvent (the
// local monitors) and NSWindow.sendEvent, which finds the view with
// `hitTest` and calls the responder method; NSResponder's defaults pass an
// event nobody overrides up the responder chain.
//
// Every event made here is marked as the platform's (`isFromPlatform`).
// An event an app or a test makes and sends through the application is
// dispatched the same way, except that its press does not ask the platform
// to capture the pointer: nothing holds a real button down for it.
//
// Keys come in two stages, because that is the order the platform gives
// them in. The window's key preview sees a key before anything else: there
// the event goes to the monitors and to the views as a key equivalent. If
// neither takes it, the platform tries its menu bar's shortcuts and the
// focused native control, and what is still unhandled reaches the root
// element's key handler: there the same NSEvent goes to the first responder.

extension NSEvent {
    /// AppKit's phase for the platform's. A mouse wheel's notch has none,
    /// which AppKit reports as an empty phase.
    static func _phase(_ phase: GesturePhase) -> Phase {
        switch phase {
        case .none: return []
        case .began: return .began
        case .changed: return .changed
        case .ended: return .ended
        case .cancelled: return .cancelled
        }
    }
}

/// What a window remembers between input events.
struct _NSWindowInputState {
    /// The view each held button's mouse-down went to, by button number.
    /// The drags and the mouse-up of that button go to the same view.
    var mouseTargets: [Int: _WeakView] = [:]
    /// Where the pointer last was, in window coordinates. Nil while it is
    /// outside the window.
    var pointerLocation: NSPoint?
    /// The last location seen at all, for events that have none of their own.
    var lastLocation = NSPoint.zero
    var modifiers: Modifiers = []
    /// A view began a dragging session with the press that is held: the
    /// drag owns the pointer and no mouse-up follows.
    var draggingSessionBegan = false
    var isPreviewingKey = false
    /// A key event the preview stage let through, and the platform event it
    /// was made from, waiting for the root element's key handler.
    var parkedKeyEvent: NSEvent?
    var parkedPlatformKey: KeyEvent?
    /// A key a native control's command handler delivered to its view,
    /// which the root's key handler is not to deliver again.
    var keyDeliveredByControl: KeyEvent?
    /// Whether a view received the event being dispatched.
    var delivered = false
    /// The press being dispatched activated its window
    /// (`PointerEvent.activatedWindow`).
    var pressActivatedWindow = false
    /// Buttons whose press only activated the window, its view not taking
    /// a first mouse: their drags and release go to no view.
    var swallowedButtons: Set<Int> = []
    /// The root element holds the pointer, for a press the platform sent.
    var pointerCaptured = false
    var cursorIsFromRect = false
    var drag = _NSDragState()
}

extension NSWindow {
    // MARK: Installing

    func _installInput(on platformWindow: any PlatformWindow) {
        _installRootInput(on: platformWindow.root)
        let box = _UncheckedBox(_WeakWindow(self))
        platformWindow.keyPreview = { event, isDown in box.value.window?._previewKey(event, isDown: isDown) ?? false }
    }

    /// Makes the window's root element hand the window the input that
    /// reaches it. A popover's window has these on its root, and no key
    /// preview: the window it is shown in previews its keys.
    func _installRootInput(on root: any PlatformElement) {
        let box = _UncheckedBox(_WeakWindow(self))
        var input = InputHandlers()
        input.pointerDown = { box.value.window?._pointerDown($0) ?? false }
        input.pointerUp = { box.value.window?._pointerUp($0) ?? false }
        input.pointerMoved = { box.value.window?._pointerMoved($0) ?? false }
        input.pointerEntered = { box.value.window?._pointerEntered($0) }
        input.pointerExited = { _ in box.value.window?._pointerDidLeave(announcing: true) }
        input.pointerCanceled = { box.value.window?._pointerCanceled() }
        input.scrolled = { box.value.window?._scrolled($0) ?? false }
        input.magnified = { box.value.window?._magnified($0) ?? false }
        input.keyDown = { box.value.window?._keyFromRoot($0, isDown: true) ?? false }
        input.keyUp = { box.value.window?._keyFromRoot($0, isDown: false) ?? false }
        input.modifiersChanged = { box.value.window?._modifiersChanged($0) }
        root.input = input
        // Moves with no button held are wanted: tracking areas live on them.
        root.tracksPointer = true
    }

    // MARK: Making events

    private func _event(_ type: NSEvent.EventType, at location: NSPoint, modifiers: Modifiers, timestamp: Double,
                        _ fill: (inout NSEvent._Record) -> Void = { _ in }) -> NSEvent {
        var record = NSEvent._Record()
        record.type = type
        record.locationInWindow = location
        record.modifierFlags = _NSKey.modifierFlags(modifiers)
        record.timestamp = timestamp
        record.windowNumber = windowNumber
        record.eventNumber = NSApplication.shared._nextEventNumber()
        // Every event made here answers the platform's input.
        record.isFromPlatform = true
        fill(&record)
        return NSEvent(_record: record, window: self)
    }

    private func _note(_ location: CGPoint, _ modifiers: Modifiers) -> NSPoint {
        let point = _NSGeometry.windowPoint(fromContent: _contentPoint(fromPlatform: location), contentArea: _contentArea)
        _input.pointerLocation = point
        _input.lastLocation = point
        _input.modifiers = modifiers
        return point
    }

    /// Sends an event through the application and reports whether a view
    /// received it and some responder took it.
    private func _send(_ event: NSEvent) -> Bool {
        let application = NSApplication.shared
        application._eventWentUnhandled = false
        _input.delivered = false
        application.sendEvent(event)
        return _input.delivered && !application._eventWentUnhandled
    }

    private static func _buttonNumber(_ button: PointerButtons) -> Int? {
        if button == .primary { return 0 }
        if button == .secondary { return 1 }
        if button == .middle { return 2 }
        return nil
    }

    private static let _downTypes: [NSEvent.EventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    private static let _upTypes: [NSEvent.EventType] = [.leftMouseUp, .rightMouseUp, .otherMouseUp]
    private static let _dragTypes: [NSEvent.EventType] = [.leftMouseDragged, .rightMouseDragged, .otherMouseDragged]

    // MARK: Pointer handlers

    private func _pointerDown(_ pointer: PointerEvent) -> Bool {
        guard let button = NSWindow._buttonNumber(pointer.button) else { return false }
        let point = _note(pointer.windowLocation, pointer.modifiers)
        _input.draggingSessionBegan = false
        let event = _event(NSWindow._downTypes[button], at: point, modifiers: pointer.modifiers, timestamp: pointer.timestamp) {
            $0.clickCount = pointer.clickCount
            $0.buttonNumber = button
            $0.pressure = 1
        }
        _input.pressActivatedWindow = pointer.activatedWindow
        defer { _input.pressActivatedWindow = false }
        return _send(event)
    }

    private func _pointerUp(_ pointer: PointerEvent) -> Bool {
        guard let button = NSWindow._buttonNumber(pointer.button) else { return false }
        let point = _note(pointer.windowLocation, pointer.modifiers)
        let event = _event(NSWindow._upTypes[button], at: point, modifiers: pointer.modifiers, timestamp: pointer.timestamp) {
            $0.clickCount = pointer.clickCount
            $0.buttonNumber = button
        }
        let handled = _send(event)
        // Entries and exits are held back while a button is down.
        if _input.mouseTargets.isEmpty { _trackPointer(timestamp: pointer.timestamp) }
        return handled
    }

    private func _pointerMoved(_ pointer: PointerEvent) -> Bool {
        let point = _note(pointer.windowLocation, pointer.modifiers)
        if !pointer.buttons.isEmpty {
            // A drag: it belongs to whichever view each held button went down in.
            var handled = false
            for button in 0..<3 where _input.mouseTargets[button]?.view != nil {
                let event = _event(NSWindow._dragTypes[button], at: point, modifiers: pointer.modifiers,
                                   timestamp: pointer.timestamp) {
                    $0.buttonNumber = button
                    $0.pressure = 1
                }
                if _send(event) { handled = true }
            }
            _trackPointer(timestamp: pointer.timestamp, duringDrag: true)
            return handled
        }
        _trackPointer(timestamp: pointer.timestamp)
        _updateCursorFromRects(at: point)
        guard !_mouseMovedReceivers().isEmpty else { return false }
        return _send(_event(.mouseMoved, at: point, modifiers: pointer.modifiers, timestamp: pointer.timestamp))
    }

    private func _pointerEntered(_ pointer: PointerEvent) {
        _ = _note(pointer.windowLocation, pointer.modifiers)
        if _input.mouseTargets.isEmpty { _trackPointer(timestamp: pointer.timestamp) }
    }

    /// The pointer left the window, or the window left the screen. Every
    /// tracking area the pointer was in is exited; when the window is gone
    /// that is only recorded, with nobody told.
    func _pointerDidLeave(announcing: Bool) {
        _input.pointerLocation = nil
        if announcing {
            _trackPointer(timestamp: 0)
        } else {
            for (_, area) in _trackingAreasInTree() { area._isInside = false }
        }
        if _input.cursorIsFromRect {
            _input.cursorIsFromRect = false
            NSCursor.arrow.set()
        }
    }

    /// A press ended with no release. If a view began a dragging session
    /// with it, nothing more is sent, as AppKit sends no mouse-up after a
    /// drag. Otherwise each view that was sent a mouse-down is sent the
    /// mouse-up it is waiting for, at the last known location, so that
    /// whatever it was tracking ends.
    private func _pointerCanceled() {
        _input.swallowedButtons = []
        if _input.draggingSessionBegan {
            _input.draggingSessionBegan = false
            _input.mouseTargets = [:]
            _input.pointerCaptured = false
            return
        }
        for button in 0..<3 where _input.mouseTargets[button]?.view != nil {
            let event = _event(NSWindow._upTypes[button], at: _input.lastLocation, modifiers: _input.modifiers, timestamp: 0) {
                $0.buttonNumber = button
            }
            _ = _send(event)
        }
        _input.mouseTargets = [:]
    }

    /// Records that a view began a dragging session with the press that is
    /// held. Whatever implements dragging sources calls this, so that the
    /// cancellation the platform reports for the press sends no mouse-up.
    public func _noteDraggingSessionBegan() {
        _input.draggingSessionBegan = true
    }

    /// Forgets mouse-downs that went to a view that is leaving the window.
    func _forgetMouseTargets(in view: NSView) {
        for (button, target) in _input.mouseTargets {
            if let target = target.view, target.isDescendant(of: view) { _input.mouseTargets[button] = nil }
        }
        if _cursorRectView?.isDescendant(of: view) == true { _cursorRectView = nil }
    }

    private func _scrolled(_ scroll: ScrollEvent) -> Bool {
        let point = _note(scroll.windowLocation, scroll.modifiers)
        // The platform reports points. A wheel's notch arrives as a number of
        // lines at 16 points each (the bridge's rule); AppKit reports a wheel
        // in lines and a trackpad in points.
        let pointsPerLine: CGFloat = 16
        let event = _event(.scrollWheel, at: point, modifiers: scroll.modifiers, timestamp: scroll.timestamp) {
            $0.hasPreciseScrollingDeltas = scroll.isPrecise
            $0.phase = NSEvent._phase(scroll.phase)
            $0.momentumPhase = NSEvent._phase(scroll.momentumPhase)
            if scroll.isPrecise {
                $0.scrollingDeltaX = scroll.delta.width
                $0.scrollingDeltaY = scroll.delta.height
                $0.deltaX = scroll.delta.width / 10
                $0.deltaY = scroll.delta.height / 10
            } else {
                $0.scrollingDeltaX = scroll.delta.width / pointsPerLine
                $0.scrollingDeltaY = scroll.delta.height / pointsPerLine
                $0.deltaX = $0.scrollingDeltaX
                $0.deltaY = $0.scrollingDeltaY
            }
        }
        return _send(event)
    }

    private func _magnified(_ magnify: MagnifyEvent) -> Bool {
        let point = _note(magnify.windowLocation, magnify.modifiers)
        let event = _event(.magnify, at: point, modifiers: magnify.modifiers, timestamp: magnify.timestamp) {
            $0.magnification = CGFloat(magnify.magnification)
            $0.phase = NSEvent._phase(magnify.phase)
        }
        return _send(event)
    }

    // MARK: Key handlers

    private func _keyEvent(from key: KeyEvent, isDown: Bool) -> NSEvent {
        _input.modifiers = key.modifiers
        return _event(isDown ? .keyDown : .keyUp, at: _input.lastLocation, modifiers: key.modifiers, timestamp: key.timestamp) {
            let characters = _NSKey.characters(of: key)
            $0.characters = characters.characters
            $0.charactersIgnoringModifiers = characters.ignoringModifiers
            $0.isARepeat = key.isRepeat
            $0.keyCode = _NSKey.macKeyCode(forVirtualKey: key.virtualKey)
            $0.platformKey = key
            if _NSKey.isFunctionKey(key.virtualKey) { $0.modifierFlags.insert(.function) }
            if _NSKey.isNumericPadKey(key.virtualKey) { $0.modifierFlags.insert(.numericPad) }
        }
    }

    /// The first stage: the monitors and the key equivalents. True when one
    /// of them took the key, which ends it.
    private func _previewKey(_ key: KeyEvent, isDown: Bool) -> Bool {
        let event = _keyEvent(from: key, isDown: isDown)
        _input.parkedKeyEvent = nil
        _input.parkedPlatformKey = nil
        _input.keyDeliveredByControl = nil
        _input.isPreviewingKey = true
        NSApplication.shared.sendEvent(event)
        _input.isPreviewingKey = false
        // `sendEvent` parks a key it would otherwise give the first responder.
        guard _input.parkedKeyEvent != nil else { return true }
        _input.parkedPlatformKey = key
        return false
    }

    /// The second stage: the key that nothing native took goes to the first
    /// responder. True unless it travelled the whole responder chain.
    private func _keyFromRoot(_ key: KeyEvent, isDown: Bool) -> Bool {
        if isDown, _input.keyDeliveredByControl == key {
            // A control's view had it, and let the control and the platform
            // have it after.
            _input.keyDeliveredByControl = nil
            return false
        }
        let application = NSApplication.shared
        application._eventWentUnhandled = false
        if let parked = _takeParkedKeyEvent(for: key) {
            let outer = application._currentEvent
            application._currentEvent = parked
            defer { application._currentEvent = outer }
            _deliverKey(parked)
        } else {
            // A key that had no preview: everything happens here.
            application.sendEvent(_keyEvent(from: key, isDown: isDown))
        }
        return !application._eventWentUnhandled
    }

    /// The event the preview stage made for `key` and parked, taken from
    /// where it was parked: this window, or the window whose platform
    /// window shows this one and so previewed the key (a popover's), in
    /// which case it is made this window's event. Nil when nothing parked
    /// it. With `droppingOthers`, an event parked for another key is
    /// dropped too.
    private func _takeParkedKeyEvent(for key: KeyEvent, droppingOthers: Bool = false) -> NSEvent? {
        let previewing = _platformWindow != nil ? self : NSApplication.shared.windows.first {
            $0._platformWindow != nil && $0._platformWindow === _displayingPlatformWindow
        }
        guard let previewing, let parked = previewing._input.parkedKeyEvent else { return nil }
        let matches = previewing._input.parkedPlatformKey == key
        if matches || droppingOthers {
            previewing._input.parkedKeyEvent = nil
            previewing._input.parkedPlatformKey = nil
        }
        guard matches else { return nil }
        guard previewing !== self else { return parked }
        var record = parked._record
        record.windowNumber = windowNumber
        record.locationInWindow = _input.lastLocation
        return NSEvent(_record: record, window: self)
    }

    /// Offers a key to the views that come before the first responder: those
    /// of the popovers shown in the window, whose keys it previews, then its
    /// own. A key that the platform is about to match to a shortcut in the
    /// window's menu bar is the menu's.
    private func _viewsTakeKeyBeforeFirstResponder(_ event: NSEvent) -> Bool {
        if _input.isPreviewingKey, event.type == .keyDown, let key = event._record.platformKey,
           let bar = _shownMenuBar {
            let shortcut = KeyShortcut(virtualKey: key.virtualKey, modifiers: key.modifiers.subtracting(.capsLock))
            if Self._hasItem(bar, for: shortcut) { return false }
        }
        return _offerKeyToViews(event)
    }

    private func _offerKeyToViews(_ event: NSEvent) -> Bool {
        for case let popover as _NSPopoverWindow in _childWindows.reversed()
        where popover._isShown && popover._offerKeyToViews(event) {
            return true
        }
        return contentView?._takesKeyBeforeFirstResponder(event) ?? false
    }

    private static func _hasItem(_ menu: any PlatformMenu, for shortcut: KeyShortcut) -> Bool {
        menu.items.contains { item in
            if let submenu = item.submenu { return _hasItem(submenu, for: shortcut) }
            return item.isEnabled && item.shortcut == shortcut
        }
    }

    private func _deliverKey(_ event: NSEvent) {
        let responder = firstResponder ?? self
        if event.type == .keyDown { responder.keyDown(with: event) } else { responder.keyUp(with: event) }
    }

    /// A native control offers its view a key before its own editing (see
    /// `ControlHandlers.command`): the key goes to `responder`'s
    /// `keyDown(with:)` as the event the preview stage made, if it parked
    /// one. If the control then leaves the key unhandled, the root's key
    /// handler does not deliver it a second time.
    func _deliverKeyFromControl(_ key: KeyEvent, to responder: NSResponder) {
        let event = _takeParkedKeyEvent(for: key, droppingOthers: true) ?? _keyEvent(from: key, isDown: true)
        _input.keyDeliveredByControl = key
        let application = NSApplication.shared
        let outer = application._currentEvent
        application._currentEvent = event
        defer { application._currentEvent = outer }
        responder.keyDown(with: event)
    }

    private func _modifiersChanged(_ modifiers: Modifiers) {
        let old = _input.modifiers
        _input.modifiers = modifiers
        let event = _event(.flagsChanged, at: _input.lastLocation, modifiers: modifiers, timestamp: 0) {
            $0.keyCode = _NSKey.keyCode(ofModifierChangedFrom: old, to: modifiers)
        }
        NSApplication.shared.sendEvent(event)
    }

    // MARK: Dispatch

    /// The view a pointer event at a point in window coordinates belongs
    /// to: what the content view's `hitTest` says. A view whose `hitTest`
    /// returns nil is passed over, with everything in it, for whatever is
    /// behind.
    func _hitView(at point: NSPoint) -> NSView? {
        guard !ignoresMouseEvents, let content = contentView else { return nil }
        // The content view's superview is the frame view, whose coordinates
        // are the window's.
        return content.hitTest(point)
    }

    /// What `sendEvent(_:)` does.
    func _dispatch(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            guard let target = _hitView(at: event.locationInWindow) else { return }
            if event.type == .leftMouseDown, _input.pressActivatedWindow, !target.acceptsFirstMouse(for: event) {
                // The press activated the window and the view takes no first
                // mouse: as in AppKit, the press only activates the window.
                // Only the primary button is held to this; Apple documents
                // the rule for the mouse-down that activates a window, and
                // a secondary press still shows a context menu.
                _input.swallowedButtons.insert(event.buttonNumber)
                _input.delivered = true
                return
            }
            _input.mouseTargets[event.buttonNumber] = _WeakView(target)
            // Moves and the release now come to the root wherever the
            // pointer goes. Only for a press the platform sent: an event an
            // app sent has no pointer behind it, and the drags and release
            // that follow it reach the target through `mouseTargets` alone.
            if event._isFromPlatform, let root = _rootElement {
                root.capturePointer()
                _input.pointerCaptured = true
            }
            _input.delivered = true
            if event.type == .leftMouseDown, firstResponder !== target, target.acceptsFirstResponder {
                makeFirstResponder(target)
            }
            switch event.type {
            case .leftMouseDown: target.mouseDown(with: event)
            case .rightMouseDown: target.rightMouseDown(with: event)
            default: target.otherMouseDown(with: event)
            }

        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            if _input.swallowedButtons.remove(event.buttonNumber) != nil {
                _input.delivered = true
                return
            }
            let target = _input.mouseTargets[event.buttonNumber]?.view ?? _hitView(at: event.locationInWindow)
            _input.mouseTargets[event.buttonNumber] = nil
            if _input.mouseTargets.isEmpty, _input.pointerCaptured {
                _input.pointerCaptured = false
                _rootElement?.releasePointer()
            }
            guard let target else { return }
            _input.delivered = true
            switch event.type {
            case .leftMouseUp: target.mouseUp(with: event)
            case .rightMouseUp: target.rightMouseUp(with: event)
            default: target.otherMouseUp(with: event)
            }

        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            guard let target = _input.mouseTargets[event.buttonNumber]?.view else { return }
            _input.delivered = true
            switch event.type {
            case .leftMouseDragged: target.mouseDragged(with: event)
            case .rightMouseDragged: target.rightMouseDragged(with: event)
            default: target.otherMouseDragged(with: event)
            }

        case .mouseMoved:
            for receiver in _mouseMovedReceivers() {
                _input.delivered = true
                receiver.mouseMoved(with: event)
            }

        case .mouseEntered, .mouseExited, .cursorUpdate:
            guard let owner = event.trackingArea?.owner as? NSResponder else { return }
            _input.delivered = true
            switch event.type {
            case .mouseEntered: owner.mouseEntered(with: event)
            case .mouseExited: owner.mouseExited(with: event)
            default: owner.cursorUpdate(with: event)
            }

        case .scrollWheel, .magnify:
            guard let target = _hitView(at: event.locationInWindow) else { return }
            _input.delivered = true
            if event.type == .scrollWheel { target.scrollWheel(with: event) } else { target.magnify(with: event) }

        case .keyDown, .keyUp:
            if _viewsTakeKeyBeforeFirstResponder(event) { return }
            if _input.isPreviewingKey {
                _input.parkedKeyEvent = event
            } else {
                _deliverKey(event)
            }

        case .flagsChanged:
            (firstResponder ?? self).flagsChanged(with: event)

        default:
            break
        }
    }

    // MARK: Tracking areas

    private func _trackingAreasInTree() -> [(view: NSView, area: NSTrackingArea)] {
        var result: [(NSView, NSTrackingArea)] = []
        _frameView._subtree { view in
            for area in view.trackingAreas { result.append((view, area)) }
        }
        return result
    }

    private func _isActive(_ area: NSTrackingArea, in view: NSView) -> Bool {
        let options = area.options
        if options.contains(.activeAlways) { return true }
        if options.contains(.activeInActiveApp) { return NSApplication.shared.isActive }
        if options.contains(.activeInKeyWindow) { return isKeyWindow }
        if options.contains(.activeWhenFirstResponder) { return isKeyWindow && firstResponder === view }
        return false
    }

    /// Whether the pointer is in an area now: the area is active, its view
    /// is showing, and the point is in its rectangle. Views in front do not
    /// matter: a tracking area tracks under them, as on macOS.
    private func _contains(_ area: NSTrackingArea, in view: NSView, point: NSPoint?) -> Bool {
        guard let point, isVisible, _isActive(area, in: view), !view.isHiddenOrHasHiddenAncestor else { return false }
        let rect = area.options.contains(.inVisibleRect) ? view.visibleRect : area.rect
        return view.isMousePoint(view.convert(point, from: nil), in: rect)
    }

    /// Compares where the pointer is with where each tracking area last saw
    /// it, and sends the exits, then the entries (with a cursor update for
    /// the areas that ask for one). While a button is held only the areas
    /// enabled during a drag are looked at.
    func _trackPointer(timestamp: Double, duringDrag: Bool = false) {
        let point = _input.pointerLocation
        var exited: [NSTrackingArea] = []
        var entered: [NSTrackingArea] = []
        for (view, area) in _trackingAreasInTree() {
            if duringDrag, !area.options.contains(.enabledDuringMouseDrag) { continue }
            let inside = _contains(area, in: view, point: point)
            guard inside != area._isInside else { continue }
            area._isInside = inside
            if inside { entered.append(area) } else { exited.append(area) }
        }
        guard !exited.isEmpty || !entered.isEmpty else { return }
        let location = point ?? _input.lastLocation
        func send(_ type: NSEvent.EventType, _ area: NSTrackingArea) {
            let event = _event(type, at: location, modifiers: _input.modifiers, timestamp: timestamp) {
                $0.trackingNumber = ObjectIdentifier(area).hashValue
            }
            event._trackingArea = area
            NSApplication.shared.sendEvent(event)
        }
        // Innermost first on the way out, outermost first on the way in.
        for area in exited.reversed() where area.options.contains(.mouseEnteredAndExited) { send(.mouseExited, area) }
        for area in entered {
            if area.options.contains(.mouseEnteredAndExited) { send(.mouseEntered, area) }
            if area.options.contains(.cursorUpdate) { send(.cursorUpdate, area) }
        }
    }

    /// Looks at the tracking areas again where the pointer already is: the
    /// window became key, or the application active, and areas that depend
    /// on that have come alive or gone quiet.
    func _retrackPointer() {
        guard _rootElement != nil, _input.mouseTargets.isEmpty else { return }
        _trackPointer(timestamp: 0)
    }

    /// Who is told that the pointer moved: the owners of the tracking areas
    /// it is in that ask for moves, once each, and the first responder when
    /// the window accepts mouse-moved events.
    private func _mouseMovedReceivers() -> [NSResponder] {
        var receivers: [NSResponder] = []
        func add(_ responder: NSResponder) {
            if !receivers.contains(where: { $0 === responder }) { receivers.append(responder) }
        }
        for (_, area) in _trackingAreasInTree() where area._isInside && area.options.contains(.mouseMoved) {
            if let owner = area.owner as? NSResponder { add(owner) }
        }
        if acceptsMouseMovedEvents, let responder = firstResponder { add(responder) }
        return receivers
    }

    // MARK: Cursor rectangles

    /// Sets the cursor of the cursor rectangle the pointer is in: the
    /// nearest one at or above the view under the pointer. Leaving every
    /// rectangle brings the arrow back. Cursor rectangles work in the key
    /// window only.
    private func _updateCursorFromRects(at point: NSPoint) {
        guard areCursorRectsEnabled, isKeyWindow else { return }
        if !_cursorRectsAreValid { resetCursorRects() }
        var view = _hitView(at: point)
        while let candidate = view {
            let local = candidate.convert(point, from: nil)
            if let match = candidate._cursorRects.last(where: { candidate.isMousePoint(local, in: $0.rect) }) {
                if !_input.cursorIsFromRect || NSCursor.current !== match.cursor { match.cursor.set() }
                _input.cursorIsFromRect = true
                _cursorRectView = candidate
                return
            }
            view = candidate.superview
        }
        if _input.cursorIsFromRect {
            _input.cursorIsFromRect = false
            _cursorRectView = nil
            NSCursor.arrow.set()
        }
    }
}
