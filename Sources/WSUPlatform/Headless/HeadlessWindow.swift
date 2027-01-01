import Foundation

/// A window that is never shown. Its geometry, state and settings are
/// recorded, its delegate is called as the real window's would be, and a
/// test drives its input through the `user…` methods.
///
/// Geometry: the frame is the content area grown by `contentInsets`: a
/// title area of `titleBarHeight` above it (the platform's `titleBarHeight`
/// for a titled window that is neither borderless nor full-size-content,
/// plus the platform's `menuBarHeight` while the window has a menu bar), and
/// the platform's `windowBorderWidth` at the sides and bottom (none for a
/// borderless window). Setting a menu bar grows the frame and keeps the
/// content size; on a maximized window the content shrinks instead, and the
/// resize is reported. The root element's frame always fills the content
/// area.
///
/// Delegate calls are made synchronously, for programmatic changes as well
/// as the user's, whenever the state they report changes: a frame change
/// reports the move before the resize; activation reports the old active
/// window's loss before the new one's gain, with the application's change
/// between them when there is one. Only one window is active at a time, and
/// when the active window is hidden, minimized or closed no other window
/// becomes active. A window that stops being active dismisses its popovers.
/// Only `show(activating: true)` and the user activate a window. A window is
/// visible to `didChangeOcclusion` while it is shown and not minimized; a
/// call that changes that reports it last, after the activation and the
/// minimizing it reports.
///
/// The minimum and maximum content sizes limit the user's resizing and
/// maximizing only; sizes set through the protocol are applied as given.
///
/// The pointer passes through the window where it does not take it
/// (`pointerPassThrough`, `takesPointer(at:)`): a `user…` pointer event
/// there, while the window holds no press of its own, reaches nothing in it,
/// and its hovered elements are exited as when the pointer leaves.
@MainActor
public final class HeadlessWindow: PlatformWindow {
    public unowned let platform: HeadlessPlatform
    public weak var delegate: (any PlatformWindowDelegate)?
    public let rootElement: HeadlessElement
    public var root: any PlatformElement { rootElement }
    public var title = ""
    public var style: WindowStyle
    /// As set; `.system` by default.
    public var theme: PlatformTheme = .system
    /// The theme the window shows: its own, or for `.system` the
    /// application's (which may itself be `.system`, the system's).
    public var effectiveTheme: PlatformTheme { theme == .system ? platform.theme : theme }

    private var origin: CGPoint
    private var size: CGSize
    public var minimumContentSize: CGSize = .zero
    public var maximumContentSize = CGSize(width: CGFloat.infinity, height: .infinity)
    /// The user is resizing the window by its border.
    public private(set) var isInLiveResize = false
    public private(set) var scale: Double

    public private(set) var isVisible = false
    public private(set) var isMinimized = false
    /// False while the window is in full screen, which keeps the maximized
    /// state to give back when it leaves.
    public var isMaximized: Bool { maximized && !isFullScreen }
    private var maximized = false
    public private(set) var isClosed = false
    /// In full screen: the frame is the screen's, and the insets hold the
    /// menu bar alone (`setFullScreen(_:)`).
    public private(set) var isFullScreen = false
    /// The frame to give back when full screen ends.
    private var frameBeforeFullScreen: CGRect?
    /// Visible (shown and not minimized) as `didChangeOcclusion` last
    /// reported it. A new window is not visible.
    public private(set) var isOcclusionVisible = false
    /// A call is showing, hiding, minimizing or restoring the window: it
    /// reports `didChangeOcclusion` when it is done.
    private var occlusionDeferred = 0
    private var frameBeforeMaximizing: CGRect?

    private weak var ownerWindow: HeadlessWindow?
    /// The attention the window asks for now: what it was last asked to,
    /// until it is taken back or the window becomes active, as a taskbar
    /// button is lit until then. An active window asks for none.
    public private(set) var attention: PlatformAttention?
    /// Every request made of the window, in order; nil takes one back.
    public private(set) var attentionRequests: [PlatformAttention?] = []

    public func requestAttention(_ attention: PlatformAttention?) {
        attentionRequests.append(attention)
        self.attention = isActive ? nil : attention
    }

    /// The window came to the front, which ends what it asked for.
    func endAttentionOnActivation() {
        attention = nil
    }

    public var isAlwaysOnTop = false
    public var opacity: Double = 1
    /// As set; true by default. What the window draws is
    /// `HeadlessTransparency.swift`'s.
    public var isOpaque = true
    /// As set; `.none` by default. The `user…` pointer methods deliver
    /// nothing at a point the window does not take (`takesPointer(at:)`).
    public var pointerPassThrough: PointerPassThrough = .none
    /// As set; true by default. A press by `userPointerDown` does not
    /// activate a window a click does not activate.
    public var activatesOnClick = true
    public var menuBar: (any PlatformMenu)? {
        didSet {
            (oldValue as? HeadlessMenu)?.menuBarUseCount -= 1
            (menuBar as? HeadlessMenu)?.menuBarUseCount += 1
            // The frame grows or shrinks by the bar, since it is derived from
            // the content size; a maximized window keeps its frame instead.
            let change = (menuBar != nil ? 1.0 : 0) - (oldValue != nil ? 1.0 : 0)
            if change != 0, isMaximized || isFullScreen, platform.menuBarHeight > 0 {
                setGeometry(origin: origin, size: CGSize(width: Double(size.width),
                                                         height: max(0, Double(size.height) - change * platform.menuBarHeight)))
            }
        }
    }
    public var dragRegions: [CGRect] = []
    public var isDocumentEdited = false
    /// How many times `beginDrag()` asked to move the window with the pointer.
    public private(set) var beginDragCount = 0

    public private(set) var focusedHeadlessElement: HeadlessElement?
    public var focusedElement: (any PlatformElement)? { focusedHeadlessElement }
    public var keyPreview: (@MainActor (KeyEvent, _ isDown: Bool) -> Bool)?

    /// The element pointer events go to until the buttons come up.
    public internal(set) var capturedElement: HeadlessElement?
    /// The pointer-tracking elements under the pointer, deepest first.
    public private(set) var hoveredElements: [HeadlessElement] = []
    /// Where the pointer last was in this window, in content coordinates.
    public private(set) var pointerLocation: CGPoint?
    /// Every sheet shown on the window, in order.
    public private(set) var sheets: [HeadlessSheetPresentation] = []

    /// The element that handled the current press (its handler returned
    /// true, or a control consumed it), until every button is up or the
    /// press is cancelled.
    public private(set) var pressHandler: HeadlessElement?

    /// Buttons pressed in this window and not yet released.
    private var pressedButtons: PointerButtons = []
    /// Buttons whose release goes nowhere: their press dismissed popovers
    /// or was cancelled.
    private var swallowedButtons: PointerButtons = []
    private var secondaryPressWasHandled = false
    /// Pointer handlers running now. A press is not cancelled under them;
    /// the cancellation waits until they return.
    private var pointerDispatchDepth = 0
    private var pressCancelPending = false
    private var pendingDragSource: HeadlessElement?

    init(platform: HeadlessPlatform, style: WindowStyle) {
        self.platform = platform
        self.style = style
        origin = .zero
        size = platform.defaultContentSize
        scale = platform.screens.first(where: \.isPrimary)?.scale ?? platform.screens.first?.scale ?? 1
        rootElement = HeadlessElement(platform: platform, kind: .container)
        rootElement.frame = CGRect(origin: .zero, size: size)
        rootElement.hostWindow = self
    }

    // MARK: Geometry

    /// The title area: `contentInsets.top`.
    public var titleBarHeight: Double { contentInsets.top }

    /// The platform's insets for the window's style, with its menu bar if it
    /// has one; in full screen, the menu bar's alone.
    public var contentInsets: PlatformInsets {
        if isFullScreen {
            return PlatformInsets(top: menuBar != nil ? platform.menuBarHeight : 0, leading: 0, bottom: 0, trailing: 0)
        }
        return platform.windowContentInsets(for: style, hasMenuBar: menuBar != nil)
    }

    /// Setting it does nothing while the window is in full screen.
    public var frame: CGRect {
        get {
            let insets = contentInsets
            return CGRect(x: Double(origin.x), y: Double(origin.y),
                          width: Double(size.width) + insets.leading + insets.trailing,
                          height: Double(size.height) + insets.top + insets.bottom)
        }
        set {
            guard !isFullScreen else { return }
            let standard = newValue.standardized
            let insets = contentInsets
            setGeometry(origin: standard.origin,
                        size: CGSize(width: max(0, Double(standard.width) - insets.leading - insets.trailing),
                                     height: max(0, Double(standard.height) - insets.top - insets.bottom)))
        }
    }

    /// Setting it does nothing while the window is in full screen.
    public var contentSize: CGSize {
        get { size }
        set {
            guard !isFullScreen else { return }
            setGeometry(origin: origin, size: CGSize(width: max(0, newValue.width), height: max(0, newValue.height)))
        }
    }

    /// The top-left of the content area in screen coordinates.
    public var contentOriginOnScreen: CGPoint {
        let insets = contentInsets
        return CGPoint(x: Double(origin.x) + insets.leading, y: Double(origin.y) + insets.top)
    }

    /// A content size kept within the minimum and maximum, for the user's resizing.
    private func limited(_ size: CGSize) -> CGSize {
        func limit(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            max(low, high >= low ? min(value, high) : value)
        }
        return CGSize(width: limit(size.width, minimumContentSize.width, maximumContentSize.width),
                      height: limit(size.height, minimumContentSize.height, maximumContentSize.height))
    }

    private func setGeometry(origin newOrigin: CGPoint, size newSize: CGSize) {
        let moved = newOrigin != origin
        let resized = newSize != size
        origin = newOrigin
        size = newSize
        if resized { rootElement.frame = CGRect(origin: .zero, size: newSize) }
        if moved { delegate?.window(self, didMoveTo: newOrigin) }
        if resized { delegate?.window(self, didResizeContentTo: newSize) }
    }

    // MARK: State

    public var isActive: Bool { platform.activeWindow === self }

    /// When the window was last shown, counted across the process: the later,
    /// the nearer the front among windows that own none of each other.
    private(set) var shownOrder = 0
    private static var lastShownOrder = 0

    public func show(activating: Bool) {
        precondition(!isClosed, "HeadlessWindow.show: the window \"\(title)\" is closed")
        Self.lastShownOrder += 1
        shownOrder = Self.lastShownOrder
        reportingOcclusionLast {
            isVisible = true
            if activating {
                if isMinimized { setMinimized(false) }
                activate()
            }
        }
    }

    /// Hides the window, cancelling the press in it, dismissing its popovers
    /// and deactivating it.
    public func hide() {
        guard isVisible else { return }
        reportingOcclusionLast {
            isVisible = false
            cancelPress()
            dismissPopovers()
            deactivate()
        }
    }

    /// Cancels the press in the window, closes the windows it owns,
    /// dismisses its popovers and sheet, deactivates it, drops keyboard focus
    /// (calling `focusChanged(false)`), then calls `windowDidClose`. A closed
    /// window cannot be shown again.
    public func close() {
        guard !isClosed else { return }
        cancelPress()
        for owned in platform.windows where owned.ownerWindow === self { owned.close() }
        dismissPopovers()
        for sheet in sheets where sheet.isShown { endSheet(sheet) }
        deactivate()
        isVisible = false
        isClosed = true
        // Full screen ends with the window, unreported.
        isFullScreen = false
        frameBeforeFullScreen = nil
        if let focused = focusedHeadlessElement {
            focusedHeadlessElement = nil
            focusLost(by: focused)
        }
        hoveredElements = []
        platform.windowDidClose(self)
        delegate?.windowDidClose(self)
        platform.lastWindowMayHaveClosed()
    }

    /// Cancels the press in the window, dismisses its popovers, deactivates
    /// it and minimizes it. Does nothing in full screen.
    public func minimize() {
        guard !isMinimized, !isFullScreen else { return }
        reportingOcclusionLast {
            cancelPress()
            dismissPopovers()
            deactivate()
            setMinimized(true)
        }
    }

    /// Un-minimizes a minimized window; otherwise returns a maximized window
    /// to its earlier frame. It does not activate the window. In full screen
    /// it only brings back a window the system minimized
    /// (`simulateSystemMinimize()`), still in full screen.
    public func restore() {
        if isMinimized {
            reportingOcclusionLast { setMinimized(false) }
        } else if isMaximized {
            unmaximize()
        }
    }

    /// Maximizing sets the frame to the primary screen's work area, or as
    /// much of it, from its top-left, as the maximum content size allows;
    /// toggling again restores the earlier frame. Does nothing in full screen.
    public func toggleMaximize() {
        guard !isFullScreen else { return }
        reportingOcclusionLast { toggleMaximizeNow() }
    }

    private func toggleMaximizeNow() {
        if isMinimized { setMinimized(false) }
        if isMaximized {
            unmaximize()
        } else {
            frameBeforeMaximizing = frame
            maximized = true
            let screen = platform.screens.first(where: \.isPrimary) ?? platform.screens.first
            if let screen {
                let insets = contentInsets
                let area = screen.workArea
                let content = CGSize(width: max(0, Double(area.width) - insets.leading - insets.trailing),
                                     height: max(0, Double(area.height) - insets.top - insets.bottom))
                setGeometry(origin: area.origin,
                            size: CGSize(width: min(content.width, maximumContentSize.width),
                                         height: min(content.height, maximumContentSize.height)))
            }
        }
    }

    private func unmaximize() {
        maximized = false
        if let previous = frameBeforeMaximizing { frame = previous }
        frameBeforeMaximizing = nil
    }

    // MARK: Full screen

    /// Entering: the frame becomes that of the screen that shows most of the
    /// window (the primary one when none does), and the insets the menu
    /// bar's alone; the move and resize are reported, then
    /// `didChangeFullScreen(true)`. Leaving gives back the frame the window
    /// had, as its style's insets now make it, and its maximized state, then
    /// reports `didChangeFullScreen(false)`. `isFullScreen` is the new state
    /// from the start, during the move and resize. Asking for the state the
    /// window is in does nothing, and so does entering while closed, hidden
    /// or minimized; leaving works whatever the state, a window the system
    /// minimized staying minimized.
    public func setFullScreen(_ fullScreen: Bool) {
        guard fullScreen != isFullScreen, !isClosed else { return }
        if fullScreen {
            guard isVisible, !isMinimized else { return }
            let before = frame
            let screen = screenShowingMost(of: before)
            frameBeforeFullScreen = before
            isFullScreen = true
            let top = contentInsets.top
            let area = screen?.frame ?? before
            setGeometry(origin: area.origin,
                        size: CGSize(width: Double(area.width), height: max(0, Double(area.height) - top)))
        } else {
            isFullScreen = false
            let previous = frameBeforeFullScreen ?? frame
            frameBeforeFullScreen = nil
            let insets = contentInsets
            setGeometry(origin: previous.origin,
                        size: CGSize(width: max(0, Double(previous.width) - insets.leading - insets.trailing),
                                     height: max(0, Double(previous.height) - insets.top - insets.bottom)))
        }
        delegate?.window(self, didChangeFullScreen: fullScreen)
    }

    /// The screen whose frame shares the most area with `rect`, or the
    /// primary screen when none shares any.
    private func screenShowingMost(of rect: CGRect) -> ScreenInfo? {
        var best: (ScreenInfo, CGFloat)?
        for screen in platform.screens {
            let overlap = screen.frame.intersection(rect)
            guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { continue }
            let area = overlap.width * overlap.height
            if best == nil || area > best!.1 { best = (screen, area) }
        }
        return best?.0 ?? platform.screens.first(where: \.isPrimary) ?? platform.screens.first
    }

    private func setMinimized(_ minimized: Bool) {
        guard isMinimized != minimized else { return }
        isMinimized = minimized
        delegate?.window(self, didChangeMinimized: minimized)
    }

    /// Runs a change of the window's visibility, then reports
    /// `didChangeOcclusion` if the window became visible or stopped being
    /// visible: last, after what the change itself reported.
    private func reportingOcclusionLast(_ change: () -> Void) {
        occlusionDeferred += 1
        change()
        occlusionDeferred -= 1
        updateOcclusion()
    }

    /// Reports `didChangeOcclusion` when the window's visibility (shown and
    /// not minimized) is not what was last reported. Nothing is reported
    /// for a closed window.
    private func updateOcclusion() {
        guard !isClosed, occlusionDeferred == 0 else { return }
        let visible = isVisible && !isMinimized
        guard visible != isOcclusionVisible else { return }
        isOcclusionVisible = visible
        delegate?.window(self, didChangeOcclusion: visible)
    }

    func activate() {
        guard !isActive else { return }
        platform.moveActivation(to: self)
    }

    private func deactivate() {
        guard isActive else { return }
        platform.moveActivation(to: nil)
    }

    /// The window stopped being active: its popovers close (note 124).
    func dismissPopoversOnDeactivation() {
        dismissPopovers()
    }

    public var owner: (any PlatformWindow)? {
        get { ownerWindow }
        set {
            guard let newValue else {
                ownerWindow = nil
                return
            }
            guard let window = newValue as? HeadlessWindow else {
                preconditionFailure("HeadlessWindow.owner: \(type(of: newValue)) is not a headless window")
            }
            var ancestor: HeadlessWindow? = window
            while let current = ancestor {
                precondition(current !== self, "HeadlessWindow.owner: a window cannot own itself, directly or not")
                ancestor = current.ownerWindow
            }
            ownerWindow = window
        }
    }

    public func beginDrag() {
        beginDragCount += 1
    }

    // MARK: Sheets

    /// Shows the sheet at the top of the content area, centred across it.
    /// Fails when the window is closed, a sheet is already shown, or the
    /// content is already in a tree.
    public func showSheet(_ content: any PlatformElement, size: CGSize) -> Bool {
        guard let content = content as? HeadlessElement else {
            preconditionFailure("HeadlessWindow.showSheet: \(type(of: content)) is not a headless element")
        }
        guard !isClosed, currentSheet == nil, content.parent == nil, content.hostWindow == nil,
              content.hostOrigin == nil else { return false }
        let sheet = HeadlessSheetPresentation(window: self, content: content, size: size)
        sheets.append(sheet)
        content.hostWindow = self
        content.hostOrigin = { [weak sheet] in sheet?.frameInWindow.origin ?? .zero }
        return true
    }

    /// Does nothing when the content is not this window's sheet.
    public func dismissSheet(_ content: any PlatformElement) {
        guard let sheet = sheets.last(where: { $0.isShown && $0.content === content }) else { return }
        endSheet(sheet)
        revalidateInteraction()
    }

    /// Records the new size; the sheet stays at the top, centred. Does
    /// nothing when the content is not this window's sheet.
    public func setSheetSize(_ size: CGSize, for content: any PlatformElement) {
        guard let sheet = sheets.last(where: { $0.isShown && $0.content === content }) else { return }
        sheet.size = size
        sheet.sizes.append(size)
    }

    private func endSheet(_ sheet: HeadlessSheetPresentation) {
        sheet.isShown = false
        sheet.content.hostWindow = nil
        sheet.content.hostOrigin = nil
    }

    /// The sheet shown now, if any.
    public var currentSheet: HeadlessSheetPresentation? { sheets.last { $0.isShown } }

    /// The popovers shown now from elements of this window, oldest first.
    public var popovers: [HeadlessPopoverPresentation] {
        platform.popovers.filter { $0.isShown && $0.window === self }
    }

    private func dismissPopovers() {
        for popover in popovers.reversed() { platform.dismiss(popover) }
    }

    // MARK: Focus

    /// Focuses nothing: the focused element hears `focusChanged(false)`, and
    /// a field's open edit session ends.
    public func clearFocus() {
        moveFocus(to: nil)
    }

    func moveFocus(to element: HeadlessElement?) {
        guard focusedHeadlessElement !== element else { return }
        let previous = focusedHeadlessElement
        focusedHeadlessElement = element
        if let previous {
            focusLost(by: previous)
            guard focusedHeadlessElement === element else { return }
        }
        element?.input.focusChanged?(true)
    }

    private func focusLost(by element: HeadlessElement) {
        element.input.focusChanged?(false)
        (element as? HeadlessField)?.endEditing()
    }

    /// Restores the window's invariants after the tree or an element's state
    /// changed: the element that handled the press and the capturing
    /// element must still be in the window, visible and enabled (otherwise
    /// the press is cancelled); the focused element must still be able to
    /// take focus here (otherwise focus is dropped, calling
    /// `focusChanged(false)`); and the hovered elements must still be in the
    /// window.
    func revalidateInteraction() {
        if pressIsBroken { cancelPress() }
        if let focused = focusedHeadlessElement, !(focused.headlessWindow === self && focused.canTakeFocus) {
            moveFocus(to: nil)
        }
        hoveredElements.removeAll { $0.headlessWindow !== self }
    }

    // MARK: Cancelling a press

    /// The element that handled the press, or the capturing element, left
    /// the window or was hidden or disabled.
    private var pressIsBroken: Bool {
        [pressHandler, capturedElement].contains { element in
            guard let element else { return false }
            return element.headlessWindow !== self || !element.isEffectivelyVisible || !element.isEffectivelyEnabled
        }
    }

    /// A drag began from `source`: the drag owns the pointer from now on.
    func pointerTakenByDrag(from source: HeadlessElement) {
        pendingDragSource = source
        cancelPress()
    }

    /// Ends the current press without a release (see
    /// `InputHandlers.pointerCanceled`). While pointer handlers run, the
    /// cancellation waits until they return, so that no handler hears it
    /// in the middle of handling an event.
    private func cancelPress() {
        if pointerDispatchDepth > 0 {
            pressCancelPending = true
            return
        }
        let source = pendingDragSource
        pendingDragSource = nil
        pressCancelPending = false
        var recipients: [HeadlessElement] = []
        for case let element? in [pressHandler, capturedElement, source]
        where !recipients.contains(where: { $0 === element }) {
            recipients.append(element)
        }
        pressHandler = nil
        capturedElement = nil
        if platform.activeDrag == nil { swallowedButtons.formUnion(pressedButtons) }
        pressedButtons = []
        for element in recipients { element.pointerWasCanceled() }
        if isVisible && !isMinimized && !isClosed && platform.activeDrag == nil { updateHover() }
    }

    /// Runs pointer handlers; afterwards carries out a cancellation they
    /// asked for, or one their changes made necessary.
    private func dispatchingPointer<Result>(_ body: () -> Result) -> Result {
        pointerDispatchDepth += 1
        let result = body()
        pointerDispatchDepth -= 1
        if pointerDispatchDepth == 0 && (pressCancelPending || pressIsBroken) { cancelPress() }
        return result
    }

    // MARK: Hit testing

    /// The press hit test: the element a press, release, move with a button
    /// held, scroll or pinch at `point` (in content coordinates) goes to,
    /// unless an element captures the pointer: the deepest element that
    /// takes presses, topmost first. Popovers are above sheets, which are
    /// above the root; while a sheet is shown, points outside it reach
    /// nothing.
    public func hitTest(_ point: CGPoint) -> HeadlessElement? {
        topmostElement(at: point) { $0.takesPresses }
    }

    /// The press hit test's target at `point`, as `hitTest` finds it; nil
    /// once the window is closed, and while an alert is shown over it, which
    /// takes every press itself. It changes nothing: no handler is called,
    /// and capture, hover, focus and popovers stay as they are.
    public func element(at point: CGPoint) -> (any PlatformElement)? {
        isClosed || platform.isShowingAlert(over: self) ? nil : hitTest(point)
    }

    /// Whether the window takes the pointer at `point`, in content
    /// coordinates: inside its frame (the content area grown by its insets)
    /// with `.none`; nowhere with `.all`; with `.transparent` where it draws
    /// something (`draws(at:)`, HeadlessTransparency.swift). False once it
    /// is closed.
    public func takesPointer(at point: CGPoint) -> Bool {
        guard !isClosed else { return false }
        let insets = contentInsets
        let frameArea = CGRect(x: -insets.leading, y: -insets.top, width: Double(size.width) + insets.leading + insets.trailing,
                               height: Double(size.height) + insets.top + insets.bottom)
        guard frameArea.contains(point) else { return false }
        switch pointerPassThrough {
        case .none: return true
        case .all: return false
        case .transparent: return draws(at: point)
        }
    }

    /// The pointer at `point` passes through the window to what is behind
    /// it: the window does not take it there, and holds no press of its own.
    /// The window then sees the pointer leave, as when it moves to another
    /// window.
    private func passesPointer(at point: CGPoint) -> Bool {
        guard pressedButtons.isEmpty, capturedElement == nil, !takesPointer(at: point) else { return false }
        if pointerLocation != nil {
            updateHover(leaving: true)
            pointerLocation = nil
        }
        return true
    }

    /// The hover hit test: the element enters, exits and moves with no
    /// button held at `point` start from: the deepest element that takes
    /// presses or tracks hover, topmost first, through the same layers.
    public func hoverTarget(at point: CGPoint) -> HeadlessElement? {
        topmostElement(at: point) { $0.takesPresses || $0.tracksHover }
    }

    /// The drop target at `point`: the same hit testing, among elements with
    /// drop handlers.
    public func dropTarget(at point: CGPoint) -> HeadlessElement? {
        topmostElement(at: point) { $0.dropHandlers != nil }
    }

    func topmostElement(at point: CGPoint, accepting accepts: (HeadlessElement) -> Bool) -> HeadlessElement? {
        for popover in popovers.reversed() {
            let region = popover.frameInWindow
            if region.contains(point) {
                return popover.content.hitTest(CGPoint(x: point.x - region.minX, y: point.y - region.minY),
                                               accepting: accepts)
            }
        }
        if let sheet = currentSheet {
            let region = sheet.frameInWindow
            guard region.contains(point) else { return nil }
            return sheet.content.hitTest(CGPoint(x: point.x - region.minX, y: point.y - region.minY), accepting: accepts)
        }
        return rootElement.hitTest(point, accepting: accepts)
    }

    /// The top of the layer that holds `element`, if it is in this window.
    private func layerTop(of element: HeadlessElement) -> HeadlessElement? {
        let top = element.topAncestor
        return top.hostWindow === self ? top : nil
    }

    // MARK: Pointer input

    enum PointerPhase { case down, moved, up }

    /// Stops when the window cannot take input.
    func requireUsable(_ method: String) {
        precondition(!isClosed, "\(method): the window \"\(title)\" is closed")
        precondition(isVisible, "\(method): the window \"\(title)\" is not visible; show it first")
        precondition(!isMinimized, "\(method): the window \"\(title)\" is minimized")
    }

    /// The user presses a pointer button at a point in content coordinates.
    /// An inactive window is activated first, as a click does, unless a
    /// click does not activate it (`activatesOnClick`), and the press says
    /// so (`activatedWindow`). A press outside every shown popover
    /// dismisses them and is consumed. The event goes to the capturing
    /// element or, failing that, the press hit test's target, and then up
    /// its ancestors until one handles it. Returns whether one did. A press
    /// where the window lets the pointer through (`takesPointer(at:)`) goes
    /// to what is behind it: nothing here hears of it.
    @discardableResult
    public func userPointerDown(at point: CGPoint, button: PointerButtons = .primary,
                                device: PointerDevice = .mouse) -> Bool {
        requireUsable("HeadlessWindow.userPointerDown")
        precondition(button.rawValue != 0 && button.rawValue & (button.rawValue - 1) == 0,
                     "HeadlessWindow.userPointerDown: press one button at a time")
        precondition(platform.activeDrag == nil, "HeadlessWindow.userPointerDown: a drag is in progress")
        if passesPointer(at: point) { return false }
        let activating = !isActive && activatesOnClick
        if activating { activate() }
        pointerArrives(at: point)
        platform.currentPointerButtons.insert(button)
        // A new press of the button: no release of an earlier one is awaited.
        swallowedButtons.remove(button)
        let clickCount = platform.registerPress(in: self, at: point, button: button)

        let shown = popovers
        if !shown.isEmpty && !shown.contains(where: { $0.frameInWindow.contains(point) }) {
            dismissPopovers()
            swallowedButtons.insert(button)
            return true
        }

        pressedButtons.insert(button)
        let event = PointerEvent(location: point, windowLocation: point, button: button,
                                 buttons: platform.currentPointerButtons, modifiers: platform.currentModifiers,
                                 clickCount: clickCount, device: device, timestamp: platform.now,
                                 activatedWindow: activating)
        let handler = dispatchingPointer { () -> HeadlessElement? in
            let handler = deliver(event, phase: .down, from: capturedElement ?? hitTest(point))
            if let handler { pressHandler = handler }
            return handler
        }
        if button == .secondary { secondaryPressWasHandled = handler != nil }
        return handler != nil
    }

    /// The user moves the pointer to a point in content coordinates. Pointer
    /// tracking elements are exited and entered first. With a button held,
    /// the move goes to the capturing element or the press hit test's
    /// target, and up its ancestors; with none, to the hover hit test's
    /// target and up its ancestors, reaching only elements that track the
    /// pointer. During a drag the move moves the drag instead.
    @discardableResult
    public func userPointerMove(to point: CGPoint, device: PointerDevice = .mouse) -> Bool {
        requireUsable("HeadlessWindow.userPointerMove")
        if let drag = platform.activeDrag {
            drag.move(to: point, in: self)
            return true
        }
        if passesPointer(at: point) { return false }
        movePointer(to: point)
        updateHover()
        let event = PointerEvent(location: point, windowLocation: point, button: [],
                                 buttons: platform.currentPointerButtons, modifiers: platform.currentModifiers,
                                 clickCount: 0, device: device, timestamp: platform.now)
        let target = capturedElement ?? (event.buttons.isEmpty ? hoverTarget(at: point) : hitTest(point))
        return dispatchingPointer { deliver(event, phase: .moved, from: target) != nil }
    }

    /// The user releases a pointer button. The release goes where a press
    /// would, then capture ends once no button is held. The release of a
    /// press that was cancelled, or that dismissed popovers, goes nowhere.
    /// A secondary release whose press and release were both unhandled opens
    /// the nearest context menu at or above the element under the pointer.
    /// During a drag the release drops it.
    @discardableResult
    public func userPointerUp(at point: CGPoint, button: PointerButtons = .primary,
                              device: PointerDevice = .mouse) -> Bool {
        requireUsable("HeadlessWindow.userPointerUp")
        if let drag = platform.activeDrag {
            drag.drop(at: point, in: self)
            return true
        }
        if !pressedButtons.contains(button) && !swallowedButtons.contains(button) && passesPointer(at: point) {
            return false
        }
        pointerArrives(at: point)
        platform.currentPointerButtons.remove(button)
        pressedButtons.remove(button)
        if swallowedButtons.contains(button) {
            swallowedButtons.remove(button)
            if platform.currentPointerButtons.isEmpty {
                pressHandler = nil
                endCapture()
            }
            return true
        }
        let target = capturedElement ?? hitTest(point)
        let clickCount = platform.lastPress?.button == button ? platform.lastPress?.count ?? 1 : 1
        let event = PointerEvent(location: point, windowLocation: point, button: button,
                                 buttons: platform.currentPointerButtons, modifiers: platform.currentModifiers,
                                 clickCount: clickCount, device: device, timestamp: platform.now)
        let handled = dispatchingPointer { () -> Bool in
            let handled = deliver(event, phase: .up, from: target) != nil
            if platform.currentPointerButtons.isEmpty {
                // The release reached the press: it is over, not cancelled.
                pressHandler = nil
                capturedElement = nil
            }
            return handled
        }
        if button == .secondary && !handled && !secondaryPressWasHandled {
            var element = hitTest(point)
            while let current = element {
                if let menu = current.contextMenu {
                    menu.popUp(at: current.convertFromWindow(point) ?? .zero, in: current)
                    break
                }
                element = current.parent
            }
        }
        if platform.currentPointerButtons.isEmpty { endCapture() }
        return handled
    }

    /// A press and release at the same point.
    @discardableResult
    public func userClick(at point: CGPoint, button: PointerButtons = .primary) -> Bool {
        let down = userPointerDown(at: point, button: button)
        let up = userPointerUp(at: point, button: button)
        return down || up
    }

    /// Two clicks at the same point, without advancing the clock.
    @discardableResult
    public func userDoubleClick(at point: CGPoint) -> Bool {
        let first = userClick(at: point)
        let second = userClick(at: point)
        return first || second
    }

    /// A press at `start`, moves through `points`, and a release at the last.
    public func userDrags(from start: CGPoint, through points: [CGPoint], button: PointerButtons = .primary) {
        userPointerDown(at: start, button: button)
        for point in points { userPointerMove(to: point) }
        userPointerUp(at: points.last ?? start, button: button)
    }

    /// The pointer leaves the window: every hovered element is exited.
    public func userPointerLeaves() {
        requireUsable("HeadlessWindow.userPointerLeaves")
        updateHover(leaving: true)
        pointerLocation = nil
    }

    /// The user scrolls a wheel or touchpad over a point. The event goes to
    /// the capturing or hit-tested element and its ancestors; a scroll
    /// element on the way that its handler leaves it to scrolls itself if it
    /// can, which handles the event. A wheel's notch has no phases; give
    /// them for a touchpad's gesture, or use `userScrollGesture`.
    @discardableResult
    public func userScroll(at point: CGPoint, delta: CGSize, isPrecise: Bool = false, phase: GesturePhase = .none,
                           momentumPhase: GesturePhase = .none) -> Bool {
        requireUsable("HeadlessWindow.userScroll")
        if passesPointer(at: point) { return false }
        pointerArrives(at: point)
        let event = ScrollEvent(location: point, windowLocation: point, delta: delta, isPrecise: isPrecise,
                                modifiers: platform.currentModifiers, timestamp: platform.now, phase: phase,
                                momentumPhase: momentumPhase)
        return dispatchingPointer { () -> Bool in
            var element = capturedElement ?? hitTest(point)
            while let current = element {
                if let handler = current.input.scrolled, let local = current.convertFromWindow(point) {
                    var copy = event
                    copy.location = local
                    if handler(copy) { return true }
                }
                if let scroll = current as? HeadlessScrollElement, scroll.userScrolls(by: delta) { return true }
                element = current.parent
            }
            return false
        }
    }

    /// A touchpad scroll gesture over a point, precise throughout: a
    /// `.began` event with no delta, a `.changed` event for each of
    /// `deltas`, an `.ended` event with no delta; then, if there are
    /// `momentumDeltas`, momentum events with `phase` `.none`: `.began` with
    /// the first, `.changed` with the rest, and `.ended` with no delta.
    /// Returns whether any event was handled.
    @discardableResult
    public func userScrollGesture(at point: CGPoint, deltas: [CGSize], momentumDeltas: [CGSize] = []) -> Bool {
        var handled = userScroll(at: point, delta: .zero, isPrecise: true, phase: .began)
        for delta in deltas { handled = userScroll(at: point, delta: delta, isPrecise: true, phase: .changed) || handled }
        handled = userScroll(at: point, delta: .zero, isPrecise: true, phase: .ended) || handled
        for (index, delta) in momentumDeltas.enumerated() {
            handled = userScroll(at: point, delta: delta, isPrecise: true,
                                 momentumPhase: index == 0 ? .began : .changed) || handled
        }
        if !momentumDeltas.isEmpty {
            handled = userScroll(at: point, delta: .zero, isPrecise: true, momentumPhase: .ended) || handled
        }
        return handled
    }

    /// The user pinches by `magnification` (0.05 is 5% larger) over a point.
    /// A pinch is a gesture: give its phase, or use `userPinch`.
    @discardableResult
    public func userMagnify(at point: CGPoint, by magnification: Double, phase: GesturePhase = .none) -> Bool {
        requireUsable("HeadlessWindow.userMagnify")
        if passesPointer(at: point) { return false }
        pointerArrives(at: point)
        return dispatchingPointer { () -> Bool in
            var element = capturedElement ?? hitTest(point)
            while let current = element {
                if let handler = current.input.magnified, let local = current.convertFromWindow(point) {
                    if handler(MagnifyEvent(location: local, windowLocation: point, magnification: magnification,
                                            modifiers: platform.currentModifiers, timestamp: platform.now,
                                            phase: phase)) {
                        return true
                    }
                }
                element = current.parent
            }
            return false
        }
    }

    /// A pinch over a point: `.began` with no magnification, `.changed`
    /// for each step, `.ended` with none. Returns whether any event was handled.
    @discardableResult
    public func userPinch(at point: CGPoint, steps: [Double]) -> Bool {
        var handled = userMagnify(at: point, by: 0, phase: .began)
        for step in steps { handled = userMagnify(at: point, by: step, phase: .changed) || handled }
        return userMagnify(at: point, by: 0, phase: .ended) || handled
    }

    /// A press, release, scroll or pinch somewhere the pointer was not: it
    /// moved there first, so hover catches up before the event.
    private func pointerArrives(at point: CGPoint) {
        let moved = point != pointerLocation
        movePointer(to: point)
        if moved { updateHover() }
    }

    func movePointer(to point: CGPoint) {
        pointerLocation = point
        let originOnScreen = contentOriginOnScreen
        platform.pointerLocation = CGPoint(x: originOnScreen.x + point.x, y: originOnScreen.y + point.y)
    }

    /// A drag from outside the app enters the window at `point`: the drag
    /// moves there at once. The test then moves, drops or cancels it.
    @discardableResult
    public func userBeginsDrag(items: [DataItem], allowed: DragOperations = [.copy], at point: CGPoint)
        -> HeadlessDragSession {
        requireUsable("HeadlessWindow.userBeginsDrag")
        precondition(platform.activeDrag == nil, "HeadlessWindow.userBeginsDrag: a drag is already in progress")
        let session = HeadlessDragSession(platform: platform, items: items, allowed: allowed, preview: nil, source: nil,
                                          completion: nil, window: self, location: point)
        platform.activeDrag = session
        session.move(to: point)
        return session
    }

    /// Sends a pointer event to `target` and up its ancestors until handled.
    /// Returns the element that handled it: it is a control that consumed
    /// the event (a control's own handling comes first, note 79), or its
    /// handler returned true.
    private func deliver(_ event: PointerEvent, phase: PointerPhase, from target: HeadlessElement?)
        -> HeadlessElement? {
        var element = target
        while let current = element {
            let handler: (@MainActor (PointerEvent) -> Bool)?
            switch phase {
            case .down: handler = current.input.pointerDown
            case .up: handler = current.input.pointerUp
            case .moved: handler = event.buttons.isEmpty && !current.tracksPointer ? nil : current.input.pointerMoved
            }
            if let local = current.convertFromWindow(event.windowLocation) {
                var copy = event
                copy.location = local
                if let control = current as? HeadlessControl, control.builtInPointer(copy, phase: phase) {
                    return current
                }
                if let handler, handler(copy) { return current }
            }
            element = current.parent
        }
        return nil
    }

    /// Ends pointer capture and brings hover up to date.
    func endCapture() {
        capturedElement = nil
        updateHover()
    }

    /// Exits the tracking elements no longer under the pointer (deepest
    /// first) and enters the new ones (outermost first): the hover hit
    /// test's target and its ancestors that track the pointer. Nothing
    /// changes while the pointer is captured.
    private func updateHover(leaving: Bool = false) {
        guard capturedElement == nil else { return }
        var chain: [HeadlessElement] = []
        if !leaving, let point = pointerLocation {
            var element = hoverTarget(at: point)
            while let current = element {
                if current.tracksPointer { chain.append(current) }
                element = current.parent
            }
        }
        let previous = hoveredElements
        hoveredElements = chain
        let point = pointerLocation ?? .zero
        func event(for element: HeadlessElement) -> PointerEvent {
            PointerEvent(location: element.convertFromWindow(point) ?? .zero, windowLocation: point, button: [],
                         buttons: platform.currentPointerButtons, modifiers: platform.currentModifiers,
                         clickCount: 0, timestamp: platform.now)
        }
        for element in previous where !chain.contains(where: { $0 === element }) {
            element.input.pointerExited?(event(for: element))
        }
        for element in chain.reversed() where !previous.contains(where: { $0 === element }) {
            element.input.pointerEntered?(event(for: element))
        }
    }

    // MARK: Keyboard input

    private func requireKeyboard(_ method: String) {
        requireUsable(method)
        precondition(isActive, "\(method): the window \"\(title)\" is not active, and keys go to the active window. "
                     + "Activate it first, as a user would by clicking it.")
    }

    /// Where key events start: the focused element, unless a sheet is shown
    /// and focus is outside it and outside every popover, in which case the
    /// sheet's content; with nothing focused, the top of the front layer.
    private var keyTarget: HeadlessElement {
        let sheetTop = currentSheet?.content
        if let focused = focusedHeadlessElement, let top = layerTop(of: focused) {
            if sheetTop == nil || top === sheetTop || popovers.contains(where: { $0.content === top }) {
                return focused
            }
        }
        return sheetTop ?? rootElement
    }

    /// The user presses a key. It goes to `keyPreview`, then to the shortcut
    /// of an enabled item in the menu bar (which is chosen as
    /// `HeadlessMenu.userChooses` would; if the submenus' `willOpen` disables
    /// it, they close again and the key goes on), then to the focused
    /// element (a control's own handling first, then its `keyDown`) and up
    /// its ancestors. An unhandled Tab moves focus to the next focusable element
    /// in tree order (Shift+Tab: the previous); an unhandled context-menu key
    /// or Shift+F10 shows the context menu of the key's target or its nearest
    /// ancestor with one, at that element's top-left; an unhandled Escape
    /// dismisses the front popover. Returns whether something handled it.
    @discardableResult
    public func userKeyDown(_ event: KeyEvent) -> Bool {
        requireKeyboard("HeadlessWindow.userKeyDown")
        if let keyPreview, keyPreview(event, true) { return true }
        if performMenuShortcut(event) { return true }
        let target = keyTarget
        if let control = target as? HeadlessControl, control.builtInKeyDown(event) { return true }
        var element: HeadlessElement? = target
        while let current = element {
            if let handler = current.input.keyDown, handler(event) { return true }
            element = current.parent
        }
        if event.virtualKey == VirtualKey.tab {
            let shortcutModifiers = event.modifiers.intersection([.control, .alt, .windows])
            if shortcutModifiers.isEmpty { return moveFocusInTabOrder(backward: event.modifiers.contains(.shift)) }
        }
        let modifiers = event.modifiers.subtracting(.capsLock)
        if (event.virtualKey == VirtualKey.contextMenu && modifiers.isEmpty)
            || (event.virtualKey == VirtualKey.f10 && modifiers == .shift) {
            var element: HeadlessElement? = target
            while let current = element {
                if let menu = current.contextMenu {
                    menu.popUp(at: .zero, in: current)
                    return true
                }
                element = current.parent
            }
        }
        if event.virtualKey == VirtualKey.escape, let popover = popovers.last {
            platform.dismiss(popover)
            return true
        }
        return false
    }

    /// The user releases a key: `keyPreview`, then the focused element's
    /// `keyUp` and its ancestors'.
    @discardableResult
    public func userKeyUp(_ event: KeyEvent) -> Bool {
        requireKeyboard("HeadlessWindow.userKeyUp")
        if let keyPreview, keyPreview(event, false) { return true }
        var element: HeadlessElement? = keyTarget
        while let current = element {
            if let handler = current.input.keyUp, handler(event) { return true }
            element = current.parent
        }
        return false
    }

    /// A key down and up. `modifiers` defaults to the modifiers held now;
    /// `charactersIgnoringModifiers` is `characters`. Returns whether the
    /// down was handled.
    @discardableResult
    public func userPressesKey(_ virtualKey: UInt32, characters: String = "", modifiers: Modifiers? = nil) -> Bool {
        let event = KeyEvent(virtualKey: virtualKey, characters: characters, charactersIgnoringModifiers: characters,
                             modifiers: modifiers ?? platform.currentModifiers, timestamp: platform.now)
        let handled = userKeyDown(event)
        userKeyUp(event)
        return handled
    }

    /// Types each character as a key press: "\n" or "\r" is Enter, "\t" Tab,
    /// "\u{1B}" Escape, "\u{8}" Backspace, "\u{7F}" Delete. Letters get their
    /// letter key code, digits and space theirs, other characters code 0.
    public func userTypes(_ text: String) {
        for character in text {
            let (key, characters) = Self.key(for: character)
            userPressesKey(key, characters: characters)
        }
    }

    static func key(for character: Character) -> (UInt32, String) {
        switch character {
        case "\n", "\r", "\r\n": return (VirtualKey.enter, "\r")
        case "\t": return (VirtualKey.tab, "\t")
        case "\u{1B}": return (VirtualKey.escape, "\u{1B}")
        case "\u{8}": return (VirtualKey.backspace, "\u{8}")
        case "\u{7F}": return (VirtualKey.delete, "")
        case " ": return (VirtualKey.space, " ")
        default:
            if character.isASCII, let ascii = character.asciiValue {
                if character.isLetter { return (VirtualKey.letter(character), String(character)) }
                if character.isNumber { return (UInt32(ascii), String(character)) }
            }
            return (0, String(character))
        }
    }

    /// The user presses or releases modifier keys. Calls `modifiersChanged`
    /// on the focused element and each of its ancestors (on the front
    /// layer's top when nothing is focused), when the set changes.
    public func userChangesModifiers(to modifiers: Modifiers) {
        requireKeyboard("HeadlessWindow.userChangesModifiers")
        guard modifiers != platform.currentModifiers else { return }
        platform.currentModifiers = modifiers
        var element: HeadlessElement? = keyTarget
        while let current = element {
            current.input.modifiersChanged?(modifiers)
            element = current.parent
        }
    }

    private func performMenuShortcut(_ event: KeyEvent) -> Bool {
        guard let bar = menuBar as? HeadlessMenu else { return false }
        let shortcut = KeyShortcut(virtualKey: event.virtualKey, modifiers: event.modifiers.subtracting(.capsLock))
        guard let (path, tag) = bar.path(toShortcut: shortcut) else { return false }
        let opened = path.filter { !$0.isMenuBar }
        for menu in opened { menu.open() }
        if HeadlessMenu.choose(tag: tag, in: path[path.count - 1], closing: opened) { return true }
        for menu in opened.reversed() { menu.close() }
        return false
    }

    private func moveFocusInTabOrder(backward: Bool) -> Bool {
        let scope: HeadlessElement
        if let focused = focusedHeadlessElement, let top = layerTop(of: focused),
           currentSheet == nil || top === currentSheet?.content || popovers.contains(where: { $0.content === top }) {
            scope = top
        } else {
            scope = currentSheet?.content ?? rootElement
        }
        let candidates = scope.subtree.filter(\.canTakeFocus)
        guard !candidates.isEmpty else { return false }
        let next: HeadlessElement
        if let focused = focusedHeadlessElement, let index = candidates.firstIndex(where: { $0 === focused }) {
            next = candidates[(index + (backward ? candidates.count - 1 : 1)) % candidates.count]
        } else {
            next = backward ? candidates[candidates.count - 1] : candidates[0]
        }
        moveFocus(to: next)
        return true
    }

    // MARK: Window operations by the user

    /// The user clicks the close button: closes the window unless the
    /// delegate's `windowShouldClose` returns false. Returns whether it closed.
    @discardableResult
    public func userCloses() -> Bool {
        precondition(!isClosed && isVisible, "HeadlessWindow.userCloses: the window \"\(title)\" is not open on screen")
        if let delegate, !delegate.windowShouldClose(self) { return false }
        close()
        return true
    }

    /// The user drags the window's border to resize the content area, which
    /// is kept within `minimumContentSize` and `maximumContentSize`: a live
    /// resize (`didChangeLiveResize(true)`), the resize, and its end
    /// (`didChangeLiveResize(false)`). Returns false, changing nothing, when
    /// the window is not resizable or is in full screen.
    @discardableResult
    public func userResizes(to contentSize: CGSize) -> Bool {
        userResizes(through: [contentSize])
    }

    /// One live resize through several sizes in turn, each kept within the
    /// minimum and maximum; only those that change the size are reported.
    @discardableResult
    public func userResizes(through sizes: [CGSize]) -> Bool {
        requireUsable("HeadlessWindow.userResizes")
        guard style.contains(.resizable), !isFullScreen else { return false }
        isInLiveResize = true
        delegate?.window(self, didChangeLiveResize: true)
        for size in sizes { self.contentSize = limited(size) }
        isInLiveResize = false
        delegate?.window(self, didChangeLiveResize: false)
        return true
    }

    /// The user moves the window so that its frame's origin is at `origin`.
    public func userMoves(to origin: CGPoint) {
        requireUsable("HeadlessWindow.userMoves")
        frame = CGRect(origin: origin, size: frame.size)
    }

    /// The user brings the window to the front.
    public func userActivates() {
        requireUsable("HeadlessWindow.userActivates")
        activate()
    }

    public func userMinimizes() {
        requireUsable("HeadlessWindow.userMinimizes")
        minimize()
    }

    /// The user restores a minimized window from the taskbar, which also
    /// activates it.
    public func userRestores() {
        precondition(!isClosed, "HeadlessWindow.userRestores: the window \"\(title)\" is closed")
        reportingOcclusionLast {
            restore()
            if isVisible && !isMinimized { activate() }
        }
    }

    /// The system minimizes the window by a way of its own, as showing the
    /// desktop does: even in full screen, where `minimize()` and the user's
    /// minimizing do nothing. It is reported as any minimizing is (the press
    /// cancelled, popovers dismissed, the window deactivated, then
    /// `didChangeMinimized(true)`), the window stays in full screen, and
    /// `restore()` brings it back. Does nothing to a minimized window.
    public func simulateSystemMinimize() {
        precondition(!isClosed && isVisible,
                     "HeadlessWindow.simulateSystemMinimize: the window \"\(title)\" is not open on screen")
        guard !isMinimized else { return }
        reportingOcclusionLast {
            cancelPress()
            dismissPopovers()
            deactivate()
            setMinimized(true)
        }
    }

    public func userTogglesMaximize() {
        requireUsable("HeadlessWindow.userTogglesMaximize")
        toggleMaximize()
    }

    /// The window moves to a screen with another scale.
    public func simulateScaleChange(to newScale: Double) {
        guard newScale != scale else { return }
        scale = newScale
        delegate?.window(self, didChangeScaleTo: newScale)
    }

    // MARK: Finding elements

    /// The window's layers, back to front: the root, the sheet, the popovers.
    public var layers: [HeadlessElement] {
        [rootElement] + (currentSheet.map { [$0.content] } ?? []) + popovers.map(\.content)
    }

    /// The first element, depth first through the layers, that matches.
    public func firstElement(where predicate: (HeadlessElement) -> Bool) -> HeadlessElement? {
        for layer in layers {
            if let found = layer.first(where: predicate) { return found }
        }
        return nil
    }

    /// The first element whose `accessibility.identifier` is `identifier`.
    public func element(withIdentifier identifier: String) -> HeadlessElement? {
        firstElement { $0.accessibility.identifier == identifier }
    }

    // MARK: Description

    /// The window's state, then its root, sheet and popovers as `describe()`
    /// on an element writes them.
    public func describe() -> String {
        var flags: [String] = []
        if isClosed { flags.append("closed") }
        if isVisible { flags.append("visible") }
        if isActive { flags.append("active") }
        if let attention { flags.append(attention == .critical ? "asks-attention-critical" : "asks-attention") }
        if isMinimized { flags.append("minimized") }
        if isMaximized { flags.append("maximized") }
        if isFullScreen { flags.append("full-screen") }
        var lines = ["window \(HeadlessElement.quoted(title)) \(HeadlessGeometry.format(frame)) "
            + "content=\(HeadlessGeometry.format(contentSize))" + (flags.isEmpty ? "" : " " + flags.joined(separator: " "))]
        rootElement.appendDescription(to: &lines, depth: 1)
        if let sheet = currentSheet {
            lines.append("  sheet \(HeadlessGeometry.format(sheet.frameInWindow))")
            sheet.content.appendDescription(to: &lines, depth: 2)
        }
        for popover in popovers {
            lines.append("  popover \(HeadlessGeometry.format(popover.frameInWindow))")
            popover.content.appendDescription(to: &lines, depth: 2)
        }
        return lines.joined(separator: "\n")
    }
}
