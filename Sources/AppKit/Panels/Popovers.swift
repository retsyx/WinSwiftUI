import ShimSupport
import WSUPlatform

// A popover's window.
//
// On a Mac a popover's content is in a window of its own: `NSPopover` shows
// its content view controller's view in a panel of its own, a child window of
// the window it points into, and inside it the responder chain, the first
// responder, key handling, hit testing and coordinate conversion work as in
// any window. The platform shows a popover as a layer of the window it is
// anchored in (`WSUBridge.h`, "Popovers, sheets and alerts"): its content
// element belongs to that window, which hit-tests it, focuses it and sends
// it keys as it does its root. `_NSPopoverWindow` is the first on top of the
// second:
//
// - It has no platform window. Its root element, which its frame view shows,
//   is the content element the platform shows as the popover, and it takes
//   the input that reaches it as a window's root does: what no element
//   handled becomes an `NSEvent` that `hitTest` from the content view
//   dispatches, and keys go to the window's first responder. The window the
//   popover is shown in previews its keys (a platform window has one
//   preview), and parks a key for this window as it parks one for itself.
// - A view in it has it as its `window`. Window coordinates are the
//   popover's own, from its bottom-left corner, as on a Mac, and the frame is
//   where the platform put the popover on screen, so conversion to and from
//   the screen agrees with what the platform shows.
// - It has a first responder of its own, which holds the platform's keyboard
//   focus in the platform window the popover is shown in. Apple's popover
//   window becomes the key window when a view in it takes the first
//   responder. Here the window it is shown in stays the application's key
//   window, since the platform's focus is that window's; this one answers
//   `isKeyWindow` as that window does, and the keys, and the untargeted
//   actions sent while a view of it is first responder (`sendAction(_:to:
//   from:)` with no target), reach its first responder first. The two first
//   responders share one platform focus: when it moves from one window's
//   views to the other's, the first window's first responder resigns, as it
//   does when focus moves to any element it does not hold.
// - Closing it, from the app or by the platform's light dismissal, takes the
//   first responder from whatever holds it, so that nothing is left editing
//   in a window that is gone, and leaves its views where they are.
//
// Only `_show` shows it, against an anchor. Ordering it in while it is shown
// (`orderFront`, `makeKeyAndOrderFront`) brings the window it is shown in
// forward, and is refused by name while it is not; ordering it out or closing
// it closes the popover. It is a panel, not in the Windows menu.
// `NSPopover`, which this layer does not declare yet, would show its content
// view controller's view in one.

extension NSWindow {
    /// The popover's window shown in this one, or in one shown in it, whose
    /// views hold the first responder and so the keyboard focus: the window
    /// keys reach, and the first whose responder chain an untargeted action
    /// goes up.
    var _popoverHoldingFocus: NSWindow? {
        for case let popover as _NSPopoverWindow in _childWindows.reversed() where popover._isShown {
            if let deeper = popover._popoverHoldingFocus { return deeper }
            if popover.firstResponder is NSView { return popover }
        }
        return nil
    }
}

/// The window a popover's content is shown in. SPI for the SwiftUI runtime,
/// which shows a popover's content in one.
@preconcurrency @MainActor public final class _NSPopoverWindow: NSPanel {
    /// The element the platform shows as the popover's content: the frame
    /// view's.
    private let _layerRoot: any PlatformElement

    /// Whether the platform shows the popover now.
    public private(set) var _isShown = false

    /// Called when the platform closes the popover.
    private var _dismissed: (@MainActor () -> Void)?

    /// A window whose content area is `contentSize`, not yet shown.
    public init(contentSize: NSSize) {
        let root = Platform.current.makeContainer()
        root.frame = CGRect(origin: .zero, size: contentSize)
        _layerRoot = root
        super.init(_contentRect: NSRect(origin: .zero, size: contentSize), styleMask: [.borderless], rootElement: root)
        isExcludedFromWindowsMenu = true
        isOpaque = false
        backgroundColor = .clear
        _installRootInput(on: root)
        NSCursor._apply(to: root)
    }

    /// Popover windows are made by the runtime, never decoded from an archive.
    @available(*, unavailable)
    public required init?(coder: NSCoder) { unimplemented() }

    /// A window released while it is shown takes its popover with it.
    deinit {
        guard _isShown else { return }
        let box = _UncheckedBox(_layerRoot)
        let dismiss: @MainActor @Sendable () -> Void = { Platform.current.dismissPopover(box.value) }
        if Thread.isMainThread { _onMain(dismiss) } else { DispatchQueue.main.async(execute: dismiss) }
    }

    // MARK: Where it is shown

    override var _hasPlatformWindowOfItsOwn: Bool { false }
    override var _rootElement: (any PlatformElement)? { _layerRoot }
    override var _displayingPlatformWindow: (any PlatformWindow)? { _layerRoot.window }

    /// The pointer is reported in the content coordinates of the window the
    /// popover is in; the popover's own start where the platform put it.
    override func _contentPoint(fromPlatform point: CGPoint) -> CGPoint {
        let origin = _layerRoot.convertToWindow(.zero)
        return CGPoint(x: point.x - origin.x, y: point.y - origin.y)
    }

    /// The content area is the whole window: a popover has no title bar,
    /// menu bar or border of its own.
    override var _contentInsets: PlatformInsets { PlatformInsets() }

    /// Only focus that one of its own views holds is the window's to take.
    override func _mayClearPlatformFocus(_ focused: any PlatformElement) -> Bool {
        _viewsShow(focused)
    }

    // MARK: Showing and closing

    /// Shows the content as the platform's popover, pointing at
    /// `anchorRect` in `anchor`'s coordinates, against `preferredEdge`, as a
    /// child window of `parent`, the window the anchor is in. `dismissed` is
    /// called once if the user closes the popover (a press outside it, an
    /// Escape no element or responder took, its window deactivated, hidden,
    /// minimized or closed), after this window has closed; not when
    /// `close()` closes it. Returns false, showing nothing, when the
    /// platform refuses (the anchor is in no visible window) or the popover
    /// is shown already.
    public func _show(relativeTo anchor: any PlatformElement, anchorRect: CGRect, preferredEdge: PopoverEdge,
                      parent: NSWindow?, dismissed: @escaping @MainActor () -> Void) -> Bool {
        guard !_isShown else { return false }
        contentView?.layoutSubtreeIfNeeded()
        let shown = Platform.current.showPopover(_layerRoot, size: _frame.size, anchor: anchor, anchorRect: anchorRect,
                                                 preferredEdge: preferredEdge) { [weak self] in self?._platformDismissed() }
        guard shown else { return false }
        _isShown = true
        _dismissed = dismissed
        parent?.addChildWindow(self, ordered: .above)
        if let platformWindow = _layerRoot.window { _backingScaleFactor = CGFloat(platformWindow.scale) }
        _syncFrameFromPopover()
        _isVisible = true
        _setOcclusion(visible: true)
        // A view made first responder before the popover was shown takes
        // the platform's focus now that its element is in a window.
        if firstResponder !== self { _syncPlatformFocus() }
        displayIfNeeded()
        return true
    }

    /// Closes the popover: the first responder resigns while its element is
    /// still in the popover, then the platform takes the popover away.
    public override func close() {
        guard _isShown else { return }
        _resignFirstResponderForClosing()
        _isShown = false
        // The platform may report the dismissal before this returns; it is
        // this call's, and `dismissed` is not called for it.
        Platform.current.dismissPopover(_layerRoot)
        _didClose()
    }

    /// Ordering a popover's window out closes the popover.
    public override func orderOut(_ sender: Any?) {
        close()
    }

    // A shown popover is in front of the window it is shown in, and key
    // while that window is: ordering it in, or making it key, brings that
    // window forward. A popover is shown only against an anchor (`_show`),
    // so ordering in one that is not shown is refused by name.

    public override func makeKeyAndOrderFront(_ sender: Any?) {
        _orderIn("makeKeyAndOrderFront(_:) on a popover's window that is not shown") { $0.makeKeyAndOrderFront(sender) }
    }

    public override func makeKey() {
        _orderIn("makeKey() on a popover's window that is not shown") { $0.makeKey() }
    }

    public override func orderFront(_ sender: Any?) {
        _orderIn("orderFront(_:) on a popover's window that is not shown") { $0.orderFront(sender) }
    }

    public override func orderFrontRegardless() {
        _orderIn("orderFrontRegardless() on a popover's window that is not shown") { $0.orderFrontRegardless() }
    }

    public override func orderBack(_ sender: Any?) {
        _orderIn("orderBack(_:) on a popover's window that is not shown") { $0.orderBack(sender) }
    }

    public override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if place == .out {
            close()
        } else {
            _orderIn("order(_:relativeTo:) on a popover's window that is not shown") { $0.orderFront(nil) }
        }
    }

    private func _orderIn(_ refusal: StaticString, _ bringForward: (NSWindow) -> Void) {
        guard _isShown else { unimplemented(refusal) }
        if let parent { bringForward(parent) }
    }

    /// Escape that nothing in the popover took (a field editor sends
    /// `cancelOperation(_:)` up the responder chain) closes the popover, as
    /// the platform closes one on an Escape no element handled, and as a
    /// Mac's transient popover closes: the popover's owner hears it as a
    /// dismissal.
    public override func cancelOperation(_ sender: Any?) {
        guard _isShown else {
            super.cancelOperation(sender)
            return
        }
        close()
        let dismissed = _dismissed
        _dismissed = nil
        dismissed?()
    }

    /// The platform closed the popover: its content has left the window, and
    /// whatever held keyboard focus in it has lost it.
    private func _platformDismissed() {
        guard _isShown else { return }
        _isShown = false
        _didClose()
        let dismissed = _dismissed
        _dismissed = nil
        dismissed?()
    }

    /// What closing leaves: no first responder, no press under way, not on
    /// screen, no longer a child of the window it was shown in.
    private func _didClose() {
        _resignFirstResponderForClosing()
        _input = _NSWindowInputState()
        _isVisible = false
        _setOcclusion(visible: false)
        _pointerDidLeave(announcing: false)
        parent?.removeChildWindow(self)
    }

    private func _setOcclusion(visible: Bool) {
        let state: OcclusionState = visible ? [.visible] : []
        guard state != _occlusionState else { return }
        _occlusionState = state
        _announce(NSWindow.didChangeOcclusionStateNotification) { $0.windowDidChangeOcclusionState($1) }
        NSApplication.shared._updateOcclusionState()
    }

    // MARK: Frame

    /// The platform places a popover: a new size is given to the shown
    /// popover, and the origin is wherever the platform then puts it.
    public override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        let oldSize = _frame.size
        super.setFrame(frameRect, display: flag)
        if _frame.size != oldSize {
            _layerRoot.frame = CGRect(origin: .zero, size: _frame.size)
            if _isShown { Platform.current.setPopoverSize(_frame.size, for: _layerRoot) }
        }
        _syncFrameFromPopover()
    }

    /// Takes where the platform shows the popover as the window's frame, in
    /// AppKit's screen coordinates: the popover's place in the content area
    /// of the platform window it is in, moved by where that content area is
    /// on screen.
    func _syncFrameFromPopover() {
        guard _isShown, let platformWindow = _layerRoot.window else { return }
        let origin = _layerRoot.convertToWindow(.zero)
        let insets = platformWindow.contentInsets
        let outer = platformWindow.frame
        let onScreen = CGRect(x: outer.minX + CGFloat(insets.leading) + origin.x, y: outer.minY + CGFloat(insets.top) + origin.y,
                              width: _frame.width, height: _frame.height)
        _recordFrame(_NSGeometry.appKitScreenRect(onScreen, primary: _NSGeometry.primaryScreenFrame(Platform.current.screens)))
    }

    // MARK: Key status and appearance

    /// Key while the popover is shown and the window it is shown in is key.
    public override var isKeyWindow: Bool {
        guard _isShown else { return false }
        if let parent { return parent.isKeyWindow }
        return _layerRoot.window?.isActive ?? false
    }

    /// A view in a popover can take the first responder.
    public override var canBecomeKey: Bool { true }

    /// The window's own appearance, or else that of the window it is shown
    /// in, as a popover takes the appearance of what it points into.
    public override var effectiveAppearance: NSAppearance {
        appearance ?? parent?.effectiveAppearance ?? NSApplication.shared.effectiveAppearance
    }
}
