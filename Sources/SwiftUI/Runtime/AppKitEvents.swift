import Foundation
import ShimSupport
import WSUAppKit
import WSUPlatform

// Mouse events an app sends through AppKit, into SwiftUI content.
//
// Apple documents that an `NSHostingView` "coordinates event delivery" and
// overrides `mouseDown`, `mouseDragged`, `mouseUp` and their siblings. A
// mouse event the platform delivered has reached SwiftUI's elements already,
// and only what they left comes up to AppKit. A mouse event an app makes and
// sends through `NSApp.sendEvent` or `NSWindow.sendEvent` has not: AppKit's
// hit testing finds the hosting view (or a view inside it, whose default
// passes the event up the responder chain to it), and the hosting view
// delivers it into its content as the platform would have delivered a real
// one (Docs/design/swiftui-seen-from-appkit.md, sections 4.3 and 9):
//
// 1. The platform says which element a press at the event's location would
//    reach (`PlatformWindow.element(at:)`): one rule, the platform's, decides
//    real and synthetic presses alike.
// 2. The element is mapped back to the node that made it, through the map
//    the commit step keeps (`_ElementOwners`).
// 3. The event goes to that element's handlers and then up its ancestors
//    until one handles it, as the platform sends it. A stock control's own
//    handling of the primary button comes first (note 79), and runs the
//    control's own response through its `ControlHandlers`. The press's
//    drags and its release go to the element that took the down (a control,
//    or one whose handler took it, and captured the pointer if it did), and
//    up from there; when nothing took the down, where a press would go.
//
// What nothing in the content takes goes on up the responder chain, as an
// event the hosting view does not handle.
//
// Synthetic input never reaches the platform as input (section 4.4): a
// handler's pointer capture during this dispatch is recorded here and not
// passed on (`_capturePointer`), a drag a handler would start traps by name
// instead of starting the platform's drag loop (`_DragNode`), and nothing
// moves the real pointer or injects input.

// MARK: - Which node made an element

/// The node that made each element the commit step committed, held weakly
/// on both sides. The commit step records an element when it makes it; an
/// element whose node has gone, or no longer shows it, maps to nothing.
@MainActor
internal enum _ElementOwners {
    private struct Entry {
        weak var element: AnyObject?
        weak var node: _ViewNode?
    }

    private static var entries: [ObjectIdentifier: Entry] = [:]
    /// The size at which entries whose element or node has gone are dropped.
    private static var pruneAt = 256

    /// Records that `node` made `element`.
    static func record(_ element: any PlatformElement, madeBy node: _ViewNode) {
        entries[ObjectIdentifier(element)] = Entry(element: element, node: node)
        if entries.count >= pruneAt {
            entries = entries.filter { $0.value.element != nil && $0.value.node != nil }
            pruneAt = max(256, entries.count * 2)
        }
    }

    /// The node that made `element` and shows it now, if a SwiftUI host's
    /// commit step made it.
    static func node(for element: any PlatformElement) -> _ViewNode? {
        guard let entry = entries[ObjectIdentifier(element)], entry.element === element,
              let node = entry.node, node.element === element else { return nil }
        return node
    }
}

// MARK: - Pointer capture

/// Captures the pointer for `element`, from a pointer handler. While an
/// event sent through AppKit is being delivered, the capture is that
/// press's: it is recorded, and routes the press's moves and release, and
/// it never reaches the platform, where no button is held.
@MainActor
internal func _capturePointer(_ element: (any PlatformElement)?) {
    guard let element else { return }
    if let press = _AppKitMouseDispatcher.current {
        press.capturer = element
    } else {
        element.capturePointer()
    }
}

/// Releases a capture `_capturePointer` made.
@MainActor
internal func _releasePointer(_ element: (any PlatformElement)?) {
    guard let element else { return }
    if let press = _AppKitMouseDispatcher.current {
        if press.capturer === element { press.capturer = nil }
    } else {
        element.releasePointer()
    }
}

// MARK: - Dispatch

/// One button's press sent through AppKit, from its down to its up.
@MainActor
internal final class _AppKitPress {
    /// AppKit's button number: 0 left, 1 right, 2 other.
    let buttonNumber: Int
    let button: PointerButtons
    /// The element that holds the press: a stock control pressed with the
    /// primary button, or an element whose handler captured the pointer.
    /// The press's moves and its release go to it.
    var capturer: (any PlatformElement)?
    /// The stock control operating the press itself (note 79).
    var control: (any PlatformControl)?
    /// The element whose handler took the down.
    var handler: (any PlatformElement)?

    init(buttonNumber: Int, button: PointerButtons) {
        self.buttonNumber = buttonNumber
        self.button = button
    }
}

/// Delivers the mouse events an app sends through AppKit into a hosting
/// view's content. Each entry point returns whether the content took the
/// event; one it did not take, and every event the platform delivered, is
/// the caller's to pass up the responder chain.
@MainActor
internal final class _AppKitMouseDispatcher {
    /// The press whose handlers are running now. While it is set, a mouse
    /// event sent through AppKit is being delivered.
    private(set) static var current: _AppKitPress?

    /// Whether an event sent through AppKit is being delivered now.
    static var isDispatching: Bool { current != nil }

    /// Stops instead of doing what an event sent through AppKit must not
    /// do, or what this dispatch does not do yet, naming it. It traps
    /// (`unimplemented`); a test replaces it to see the name without
    /// stopping, and the caller then does nothing.
    static var refuse: @MainActor (StaticString) -> Void = { unimplemented($0) }

    private weak var view: NSView?
    /// The presses under way, by AppKit's button number.
    private var presses: [Int: _AppKitPress] = [:]

    init(view: NSView) {
        self.view = view
    }

    private enum Phase { case down, moved, up }

    /// An element and the node that made it.
    private struct Target {
        let element: any PlatformElement
        let node: _ViewNode
    }

    // MARK: Entry points

    /// A mouse-down of any button.
    func mouseDown(_ event: NSEvent) -> Bool {
        guard !event._isFromPlatform, let button = Self.button(event.buttonNumber),
              let point = windowPoint(of: event) else { return false }
        // A press of the same button whose release never came ends first.
        if let earlier = presses.removeValue(forKey: event.buttonNumber) { cancel(earlier) }
        let press = _AppKitPress(buttonNumber: event.buttonNumber, button: button)
        presses[event.buttonNumber] = press
        guard let start = target(at: point) else { return false }
        let handler = running(press) { deliver(.down, event, at: point, press: press, from: start) }
        press.handler = handler
        if handler == nil, button == .secondary, showContextMenu(from: start, at: point) { return true }
        return handler != nil
    }

    /// A mouse-dragged of any button.
    func mouseDragged(_ event: NSEvent) -> Bool {
        guard !event._isFromPlatform, let button = Self.button(event.buttonNumber),
              let point = windowPoint(of: event) else { return false }
        let press = presses[event.buttonNumber] ?? _AppKitPress(buttonNumber: event.buttonNumber, button: button)
        guard let start = pressTarget(press, at: point) else { return false }
        return running(press) { deliver(.moved, event, at: point, press: press, from: start) } != nil
    }

    /// A mouse-up of any button. The press ends here, whoever takes it.
    func mouseUp(_ event: NSEvent) -> Bool {
        guard !event._isFromPlatform, let button = Self.button(event.buttonNumber),
              let point = windowPoint(of: event) else { return false }
        let press = presses[event.buttonNumber] ?? _AppKitPress(buttonNumber: event.buttonNumber, button: button)
        guard let start = pressTarget(press, at: point) else {
            presses[event.buttonNumber] = nil
            return false
        }
        // Released, the button is no longer held.
        presses[event.buttonNumber] = nil
        return running(press) { deliver(.up, event, at: point, press: press, from: start) } != nil
    }

    /// A scroll wheel or touchpad scroll: to the scroll handlers where a
    /// press would go and up its ancestors; a scroll element on the way that
    /// no handler took it from scrolls itself if it can, as the platform's
    /// does.
    func scrollWheel(_ event: NSEvent) -> Bool {
        guard !event._isFromPlatform, let point = windowPoint(of: event), let start = target(at: point) else {
            return false
        }
        // AppKit reports a wheel in lines and a touchpad in points; the
        // platform's lines are 16 points (the bridge's rule).
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 16
        let delta = CGSize(width: event.scrollingDeltaX * scale, height: event.scrollingDeltaY * scale)
        let scrollPress = _AppKitPress(buttonNumber: -1, button: [])
        return running(scrollPress) {
            for (element, _) in chain(from: start) {
                if let handler = element.input.scrolled {
                    let scroll = ScrollEvent(location: Self.local(point, in: element), windowLocation: point, delta: delta,
                                             isPrecise: event.hasPreciseScrollingDeltas,
                                             modifiers: Self.modifiers(event.modifierFlags), timestamp: event.timestamp,
                                             phase: Self.phase(event.phase), momentumPhase: Self.phase(event.momentumPhase))
                    if handler(scroll) { return true }
                }
                if let scroll = element as? any PlatformScrollElement, Self.scroll(scroll, by: delta) { return true }
            }
            return false
        }
    }

    /// Ends every press under way without a release, as the platform does
    /// when an element leaves its window: the element that handled each
    /// press, and the one holding it, hear `pointerCanceled`; a slider's
    /// drag ends.
    func cancelPresses() {
        let pending = presses.values
        presses = [:]
        for press in pending { cancel(press) }
    }

    // MARK: Finding targets

    /// The event's location in the platform window's content coordinates.
    private func windowPoint(of event: NSEvent) -> CGPoint? {
        guard let view, let element = view._platformElement else { return nil }
        let local = view.convert(event.locationInWindow, from: nil)
        return element.convertToWindow(CGPoint(x: local.x - view.bounds.minX, y: local.y - view.bounds.minY))
    }

    /// What a press at `point` reaches, when a SwiftUI node made it.
    private func target(at point: CGPoint) -> Target? {
        guard let window = view?._platformElement?.window, let element = window.element(at: point),
              let node = _ElementOwners.node(for: element) else { return nil }
        return Target(element: element, node: node)
    }

    /// Where a press's moves and release go: the element holding it (a
    /// control, or one whose handler captured the pointer), or else the
    /// element that took the down, as AppKit sends a view the drags and the
    /// up of the down it took; when nothing took the down, where a press
    /// would go. (The platform sends a handler that did not capture its
    /// moves by hit testing; no handler in the runtime takes a down without
    /// capturing, so the two agree.) A press whose holder has left the
    /// content is cancelled, and its events reach nothing.
    private func pressTarget(_ press: _AppKitPress, at point: CGPoint) -> Target? {
        if let holder = press.capturer ?? press.handler {
            if let node = _ElementOwners.node(for: holder), holder.window != nil {
                return Target(element: holder, node: node)
            }
            presses[press.buttonNumber] = nil
            cancel(press)
            return nil
        }
        return target(at: point)
    }

    /// The target and then its ancestors in the element tree, which are the
    /// elements of the nodes above it whose elements hold their content.
    private func chain(from start: Target) -> [(any PlatformElement, _ViewNode)] {
        var result: [(any PlatformElement, _ViewNode)] = [(start.element, start.node)]
        var node = start.node.parent
        while let current = node {
            if let element = current.element, let owner = current as? any _ElementNode, owner.elementHoldsContent {
                result.append((element, current))
            }
            node = current.parent
        }
        return result
    }

    // MARK: Delivering

    /// Runs `body` with `press` as the press under way, so that capture
    /// calls are recorded for it and nothing reaches the platform.
    private func running<Result>(_ press: _AppKitPress, _ body: () -> Result) -> Result {
        let outer = Self.current
        Self.current = press
        defer { Self.current = outer }
        return body()
    }

    /// The buttons held while `press`'s event is delivered.
    private func buttonsHeld(_ phase: Phase, _ press: _AppKitPress) -> PointerButtons {
        var held = presses.values.reduce(into: PointerButtons()) { $0.formUnion($1.button) }
        if phase == .up { held.remove(press.button) } else { held.formUnion(press.button) }
        return held
    }

    /// Sends a pointer event to `start` and up its ancestors until one takes
    /// it, a control's own handling first. Returns the element that took it.
    private func deliver(_ phase: Phase, _ event: NSEvent, at point: CGPoint, press: _AppKitPress,
                         from start: Target) -> (any PlatformElement)? {
        let held = buttonsHeld(phase, press)
        for (element, node) in chain(from: start) {
            let pointer = PointerEvent(location: Self.local(point, in: element), windowLocation: point,
                                       button: phase == .moved ? [] : press.button, buttons: held,
                                       modifiers: Self.modifiers(event.modifierFlags),
                                       clickCount: phase == .moved ? 0 : max(1, event.clickCount),
                                       device: .mouse, timestamp: event.timestamp)
            if let control = element as? any PlatformControl,
               controlResponds(control, node: node, pointer: pointer, phase: phase, press: press) {
                return element
            }
            let handler: (@MainActor (PointerEvent) -> Bool)?
            switch phase {
            case .down: handler = element.input.pointerDown
            case .moved: handler = element.input.pointerMoved
            case .up: handler = element.input.pointerUp
            }
            if let handler, handler(pointer) { return element }
        }
        return nil
    }

    /// Ends a press without a release.
    private func cancel(_ press: _AppKitPress) {
        var recipients: [any PlatformElement] = []
        for case let element? in [press.handler, press.capturer]
        where !recipients.contains(where: { $0 === element }) {
            recipients.append(element)
        }
        running(press) {
            for element in recipients {
                element.input.pointerCanceled?()
                if let control = element as? any PlatformControl, press.control === control,
                   control.kind == .control(.slider) {
                    control.handlers.editingChanged?(false)
                }
            }
        }
        press.control = nil
        press.capturer = nil
        press.handler = nil
    }

    /// A secondary press nothing took: the nearest context menu at or above
    /// the element under the pointer opens there, as AppKit opens a view's
    /// `menu(for:)` on a right mouse-down.
    private func showContextMenu(from start: Target, at point: CGPoint) -> Bool {
        for (element, _) in chain(from: start) {
            if let menu = element.contextMenu {
                menu.popUp(at: Self.local(point, in: element), in: element)
                return true
            }
        }
        return false
    }

    /// The nearest context menu at or above what is under the event's point,
    /// brought up to date as it is when it opens, as an AppKit menu.
    func contextMenu(for event: NSEvent) -> NSMenu? {
        guard let point = windowPoint(of: event), let start = target(at: point),
              let content = chain(from: start).lazy.compactMap({ $0.0.contextMenu }).first else { return nil }
        content.willOpen?()
        guard !content.items.isEmpty else { return nil }
        let menu = NSMenu(title: content.title)
        menu.autoenablesItems = false
        _PopUpStandIn.fill(menu, with: content.items, choose: { content.chosen?($0) })
        return menu
    }

    // MARK: Stock controls

    /// A stock control's own response to the primary button, as the
    /// platform's control has it (note 79; `HeadlessControl` states it):
    /// pressing a control holds the press; a release inside presses a
    /// button, flips a switch, check box or toggle button, and turns a radio
    /// button on; a slider follows the pointer from press to release, with
    /// `editingChanged` around; a press on a field focuses it. A control
    /// this does not operate yet is refused by name. Returns whether the
    /// control took the event.
    private func controlResponds(_ control: any PlatformControl, node: _ViewNode, pointer: PointerEvent, phase: Phase,
                                 press: _AppKitPress) -> Bool {
        guard case .control(let kind) = control.kind, kind != .progress else { return false }
        if _isFieldKind(kind) {
            // A click focuses a field (note 81), which holds no press.
            switch phase {
            case .down:
                guard pointer.button == .primary else { return false }
                if control.window?.focusedElement !== control { control.focus() }
                return true
            case .up:
                return pointer.button == .primary
            case .moved:
                return false
            }
        }
        switch phase {
        case .down:
            guard pointer.button == .primary else { return false }
            switch kind {
            case .button, .toggle, .checkBox, .toggleButton, .radioButton, .slider:
                break
            case .picker:
                Self.refuse("a pop-up picker clicked by events sent through AppKit")
                return true
            case .segmented:
                Self.refuse("a segmented control clicked by events sent through AppKit")
                return true
            case .stepper:
                Self.refuse("a stepper clicked by events sent through AppKit")
                return true
            case .colorWell:
                Self.refuse("a colour well clicked by events sent through AppKit")
                return true
            case .textField, .textEditor, .secureField, .progress:
                return false
            }
            press.control = control
            press.capturer = control
            if kind == .slider {
                control.handlers.editingChanged?(true)
                Self.change(control, to: Self.sliderValue(at: pointer.location, of: control, node: node))
            }
            return true
        case .moved:
            guard press.control === control else { return false }
            if kind == .slider { Self.change(control, to: Self.sliderValue(at: pointer.location, of: control, node: node)) }
            return true
        case .up:
            guard pointer.button == .primary, press.control === control else { return false }
            press.control = nil
            press.capturer = nil
            let inside = CGRect(origin: .zero, size: control.frame.size).contains(pointer.location)
            switch kind {
            case .slider:
                Self.change(control, to: Self.sliderValue(at: pointer.location, of: control, node: node))
                control.handlers.editingChanged?(false)
            case .button:
                guard inside else { break }
                if control.menu != nil {
                    Self.refuse("a button's menu opened by events sent through AppKit")
                } else {
                    control.handlers.activated?()
                }
            case .toggle, .checkBox, .toggleButton:
                if inside { Self.change(control, to: control.value == 1 ? 0 : 1) }
            case .radioButton:
                if inside { Self.change(control, to: 1) }
            default:
                break
            }
            return true
        }
    }

    /// As the platform's control changes itself: it shows the new value,
    /// then reports it. Nothing when the value is the same.
    private static func change(_ control: any PlatformControl, to value: Double) {
        guard value != control.value else { return }
        control.value = value
        control.handlers.valueChanged?(value)
    }

    /// The value under a point of a slider, from its node's range and step.
    /// The knob travels the track less its own size, as `NSSlider` measures
    /// it: the knob is as wide as the track is high, and its centre goes
    /// from half its width in from one end to half its width in from the
    /// other (an inference; Apple does not document it).
    private static func sliderValue(at location: CGPoint, of control: any PlatformControl, node: _ViewNode) -> Double {
        let range = (node as? _ControlLeafNode)?.leaf?.range ?? _ControlRange(minimum: 0, maximum: 1, step: 0)
        let size = control.frame.size
        let knob = min(size.height, size.width)
        let travel = size.width - knob
        let fraction: Double
        if travel > 0 {
            fraction = Double((location.x - knob / 2) / travel)
        } else {
            fraction = size.width > 0 ? Double(location.x / size.width) : 0
        }
        var value = range.minimum + min(max(fraction, 0), 1) * (range.maximum - range.minimum)
        if range.step > 0 {
            value = min(range.minimum + ((value - range.minimum) / range.step).rounded() * range.step, range.maximum)
        }
        return value
    }

    // MARK: Scroll elements

    /// A scroll element scrolls itself by a delta as the platform's does
    /// for a scroll nothing handled: it reports the user's interaction and
    /// its new offset. Returns false when it cannot move that way.
    private static func scroll(_ scroll: any PlatformScrollElement, by delta: CGSize) -> Bool {
        let before = scroll.offset
        scroll.setOffset(CGPoint(x: before.x - delta.width, y: before.y - delta.height), animated: false)
        let after = scroll.offset
        guard after != before else { return false }
        scroll.interactionChanged?(true)
        scroll.offsetChanged?(after)
        scroll.interactionChanged?(false)
        return true
    }

    // MARK: Conversions

    /// AppKit's button number as the platform's button.
    private static func button(_ number: Int) -> PointerButtons? {
        switch number {
        case 0: return .primary
        case 1: return .secondary
        case 2: return .middle
        default: return nil
        }
    }

    /// AppKit's modifier flags as the platform's: the reverse of AppKit's
    /// own mapping (Command is Control, Option is Alt, Control is the
    /// Windows key).
    private static func modifiers(_ flags: NSEvent.ModifierFlags) -> Modifiers {
        var modifiers: Modifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.alt) }
        if flags.contains(.control) { modifiers.insert(.windows) }
        if flags.contains(.capsLock) { modifiers.insert(.capsLock) }
        return modifiers
    }

    private static func phase(_ phase: NSEvent.Phase) -> GesturePhase {
        if phase.contains(.began) { return .began }
        if phase.contains(.changed) { return .changed }
        if phase.contains(.ended) { return .ended }
        if phase.contains(.cancelled) { return .cancelled }
        return .none
    }

    /// A point in the window's content coordinates in an element's own,
    /// through the element's conversion to the window (which takes in its
    /// ancestors' frames, transforms and scroll offsets), inverted.
    private static func local(_ point: CGPoint, in element: any PlatformElement) -> CGPoint {
        let origin = element.convertToWindow(.zero)
        let unitX = element.convertToWindow(CGPoint(x: 1, y: 0))
        let unitY = element.convertToWindow(CGPoint(x: 0, y: 1))
        let a = unitX.x - origin.x, b = unitX.y - origin.y
        let c = unitY.x - origin.x, d = unitY.y - origin.y
        let determinant = a * d - b * c
        guard determinant != 0 else { return .zero }
        let x = point.x - origin.x, y = point.y - origin.y
        return CGPoint(x: (d * x - c * y) / determinant, y: (a * y - b * x) / determinant)
    }
}
