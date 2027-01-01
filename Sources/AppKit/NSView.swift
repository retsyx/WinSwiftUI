import ShimSupport
import WSUPlatform

/// A rectangular area of a window that draws, handles events and holds
/// subviews.
///
/// The view tree, frames, bounds and coordinate conversion are implemented
/// here. While a view is in a window it is shown by platform elements, which
/// Runtime/ViewElements.swift keeps in step with it.
@preconcurrency @MainActor open class NSView: NSResponder, NSUserInterfaceItemIdentification,
    NSAppearanceCustomization, NSDraggingDestination, NSAccessibilityProtocol
{
    // MARK: Creating a view

    public init(frame frameRect: NSRect) {
        _frame = frameRect
        _bounds = NSRect(origin: .zero, size: frameRect.size)
        super.init()
    }

    public required init?(coder: NSCoder) { unimplemented() }

    public convenience override init() { self.init(frame: .zero) }

    // MARK: Types

    public struct AutoresizingMask: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }

        public static let none: AutoresizingMask = []
        public static let minXMargin = AutoresizingMask(rawValue: 1)
        public static let width = AutoresizingMask(rawValue: 2)
        public static let maxXMargin = AutoresizingMask(rawValue: 4)
        public static let minYMargin = AutoresizingMask(rawValue: 8)
        public static let height = AutoresizingMask(rawValue: 16)
        public static let maxYMargin = AutoresizingMask(rawValue: 32)
    }

    public enum LayerContentsRedrawPolicy: Int, Sendable {
        case never = 0
        case onSetNeedsDisplay = 1
        case duringViewResize = 2
        case beforeViewResize = 3
        case crossfade = 4
    }

    public typealias TrackingRectTag = Int

    /// The value of an intrinsic content size dimension that the view does
    /// not define.
    public nonisolated static let noIntrinsicMetric: CGFloat = -1

    public nonisolated static let frameDidChangeNotification = NSNotification.Name("NSViewFrameDidChangeNotification")
    public nonisolated static let boundsDidChangeNotification = NSNotification.Name("NSViewBoundsDidChangeNotification")
    public nonisolated static let globalFrameDidChangeNotification = NSNotification.Name("NSViewGlobalFrameDidChangeNotification")
    public nonisolated static let didUpdateTrackingAreasNotification = NSNotification.Name("NSViewDidUpdateTrackingAreasNotification")

    // MARK: The view tree

    weak var _superview: NSView?
    var _subviews: [NSView] = []
    weak var _window: NSWindow?

    open var superview: NSView? { _superview }
    open var window: NSWindow? { _window }

    open var subviews: [NSView] {
        get { _subviews }
        set {
            for view in _subviews where !newValue.contains(where: { $0 === view }) { view.removeFromSuperview() }
            for view in newValue where view._superview !== self { addSubview(view) }
            // Every element of `newValue` is now a subview; adopt its order.
            _subviews = newValue
            _syncSubviewElementOrder()
        }
    }

    open func addSubview(_ view: NSView) {
        _insert(view) { $0.append(view) }
    }

    open func addSubview(_ view: NSView, positioned place: NSWindow.OrderingMode, relativeTo otherView: NSView?) {
        _insert(view) { siblings in
            let anchor = otherView.flatMap { other in siblings.firstIndex { $0 === other } }
            switch (place, anchor) {
            case (.below, let index?): siblings.insert(view, at: index)
            case (.below, nil): siblings.insert(view, at: 0)
            case (_, let index?): siblings.insert(view, at: index + 1)
            case (_, nil): siblings.append(view)
            }
        }
    }

    /// Makes `view` a subview, placing it among its siblings with `place`.
    /// A view that is already a subview is only moved.
    private func _insert(_ view: NSView, place: (inout [NSView]) -> Void) {
        precondition(view !== self, "a view cannot be added to itself")
        if view._superview === self {
            _subviews.removeAll { $0 === view }
            place(&_subviews)
            _syncSubviewElementOrder()
            needsDisplay = true
            return
        }
        let newWindow = _window
        let oldWindow = view._window
        let windowChanges = oldWindow !== newWindow
        if windowChanges {
            oldWindow?._viewWillLeave(view)
            view._subtree { $0.viewWillMove(toWindow: newWindow) }
        }
        view.viewWillMove(toSuperview: self)
        if let old = view._superview {
            old.willRemoveSubview(view)
            // Constraints held outside the view that name it go with it, as
            // in AppKit; a view only moved among its superview's subviews
            // keeps them.
            if old !== self { view._deactivateConstraintsLeaving(old) }
            old._subviews.removeAll { $0 === view }
            old.needsDisplay = true
            // A host that was placing the view's element loses it with the view.
            view._elementIsPlacedByHost = false
        }
        // A view that changes windows gets new elements; one that only
        // changes superviews keeps its own and has it moved.
        if windowChanges { view._detachSubtreeFromPlatform() }
        view._superview = self
        view._linkResponder(to: self)
        place(&_subviews)
        if windowChanges {
            view._subtree { $0._window = newWindow }
            view._attachSubtreeToPlatform()
            view._subtree { $0.viewDidMoveToWindow() }
        } else {
            view._moveElementToSuperview()
        }
        view.viewDidMoveToSuperview()
        didAddSubview(view)
        needsLayout = true
        needsDisplay = true
    }

    open func removeFromSuperview() {
        guard let parent = _superview else { return }
        let oldWindow = _window
        if let oldWindow {
            oldWindow._viewWillLeave(self)
            _subtree { $0.viewWillMove(toWindow: nil) }
        }
        viewWillMove(toSuperview: nil)
        parent.willRemoveSubview(self)
        _deactivateConstraintsLeaving(parent)
        parent._subviews.removeAll { $0 === self }
        _superview = nil
        _linkResponder(to: nil)
        _detachSubtreeFromPlatform()
        // A host that was placing the view's element loses it with the view.
        _elementIsPlacedByHost = false
        if oldWindow != nil {
            _subtree { $0._window = nil }
            _subtree { $0.viewDidMoveToWindow() }
        }
        viewDidMoveToSuperview()
        parent.needsLayout = true
        parent.needsDisplay = true
    }

    open func removeFromSuperviewWithoutNeedingDisplay() { removeFromSuperview() }

    open func replaceSubview(_ oldView: NSView, with newView: NSView) {
        guard oldView._superview === self, oldView !== newView else { return }
        addSubview(newView, positioned: .above, relativeTo: oldView)
        oldView.removeFromSuperview()
    }

    /// The view controller that manages this view, if any.
    weak var _viewController: NSViewController?

    /// Points the responder chain at the new superview. A view with a view
    /// controller passes events to the controller, which passes them on.
    private func _linkResponder(to parent: NSView?) {
        if let controller = _viewController {
            nextResponder = controller
            controller.nextResponder = parent
        } else {
            nextResponder = parent
        }
    }

    /// Attaches or detaches a root view, such as a window's frame view.
    func _setWindow(_ window: NSWindow?) {
        guard _window !== window else { return }
        _subtree { $0.viewWillMove(toWindow: window) }
        if window == nil { for view in _subviews { view._detachSubtreeFromPlatform() } }
        _subtree { $0._window = window }
        if window != nil { for view in _subviews { view._attachSubtreeToPlatform() } }
        _subtree { $0.viewDidMoveToWindow() }
    }

    /// Calls `body` on this view and then on every descendant.
    func _subtree(_ body: (NSView) -> Void) {
        body(self)
        for view in _subviews { view._subtree(body) }
    }

    open func isDescendant(of view: NSView) -> Bool {
        var current: NSView? = self
        while let candidate = current {
            if candidate === view { return true }
            current = candidate._superview
        }
        return false
    }

    open func ancestorShared(with view: NSView) -> NSView? {
        var current: NSView? = self
        while let candidate = current {
            if view.isDescendant(of: candidate) { return candidate }
            current = candidate._superview
        }
        return nil
    }

    open var opaqueAncestor: NSView? {
        var current: NSView? = self
        while let candidate = current {
            if candidate.isOpaque { return candidate }
            current = candidate._superview
        }
        return nil
    }

    open var enclosingScrollView: NSScrollView? {
        var current = _superview
        while let candidate = current {
            if let scroll = candidate as? NSScrollView { return scroll }
            current = candidate._superview
        }
        return nil
    }

    open var tag: Int { -1 }

    open func viewWithTag(_ tag: Int) -> NSView? {
        if self.tag == tag { return self }
        for view in _subviews {
            if let found = view.viewWithTag(tag) { return found }
        }
        return nil
    }

    open func viewWillMove(toWindow newWindow: NSWindow?) {}
    open func viewDidMoveToWindow() {}
    open func viewWillMove(toSuperview newSuperview: NSView?) {}
    open func viewDidMoveToSuperview() {}
    open func didAddSubview(_ subview: NSView) {}
    open func willRemoveSubview(_ subview: NSView) {}
    open func viewDidChangeBackingProperties() {}
    open func viewDidChangeEffectiveAppearance() {}
    open func viewDidHide() {}
    open func viewDidUnhide() {}

    // MARK: Frame and bounds

    var _frame: NSRect
    var _bounds: NSRect

    /// Setting the frame resizes the view with `setFrameSize(_:)` and moves
    /// it with `setFrameOrigin(_:)`, as AppKit does, so that a subclass that
    /// overrides either sees every change. Changing both is one change.
    open var frame: NSRect {
        get { _frame }
        set {
            guard newValue != _frame else { return }
            if newValue.size != _frame.size {
                _frameOriginForResize = newValue.origin
                defer { _frameOriginForResize = nil }
                setFrameSize(newValue.size)
            }
            if newValue.origin != _frame.origin { setFrameOrigin(newValue.origin) }
        }
    }

    /// The origin a resize that `frame` started moves the view to at once.
    private var _frameOriginForResize: NSPoint?

    /// Changes the frame: what `setFrameOrigin(_:)` and `setFrameSize(_:)`
    /// do.
    private func _setFrame(_ newValue: NSRect) {
        guard newValue != _frame else { return }
        let oldBoundsSize = _bounds.size
        let oldFrameSize = _frame.size
        _frame = newValue
        if newValue.size != oldFrameSize {
            // The bounds keep their scale relative to the frame.
            let scaleX = oldFrameSize.width != 0 ? _bounds.width / oldFrameSize.width : 1
            let scaleY = oldFrameSize.height != 0 ? _bounds.height / oldFrameSize.height : 1
            _bounds.size = NSSize(width: newValue.width * scaleX, height: newValue.height * scaleY)
            _syncElementFrame()
            if autoresizesSubviews { resizeSubviews(withOldSize: oldBoundsSize) }
            // A subview's element is placed from this view's top edge,
            // so every subview's element moves when the size changes,
            // whether or not autoresizing changed its frame.
            _syncSubviewElementFrames()
            needsLayout = true
        } else {
            _syncElementFrame()
        }
        _geometryDidChange()
        needsDisplay = true
        _superview?.needsDisplay = true
        // A clip view follows its document view's frame whether or not
        // the document posts notifications.
        if let clip = _superview as? NSClipView, clip.documentView === self { clip._documentFrameDidChange() }
        if postsFrameChangedNotifications {
            NotificationCenter.default.post(name: NSView.frameDidChangeNotification, object: self)
        }
    }

    open var bounds: NSRect {
        get { _bounds }
        set {
            guard newValue != _bounds else { return }
            _bounds = newValue
            _syncSubviewElementFrames()
            _geometryDidChange()
            needsDisplay = true
            if postsBoundsChangedNotifications {
                NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: self)
            }
        }
    }

    open func setFrameOrigin(_ newOrigin: NSPoint) { _setFrame(NSRect(origin: newOrigin, size: _frame.size)) }
    open func setFrameSize(_ newSize: NSSize) {
        _setFrame(NSRect(origin: _frameOriginForResize ?? _frame.origin, size: newSize))
    }
    open func setBoundsOrigin(_ newOrigin: NSPoint) { bounds = NSRect(origin: newOrigin, size: _bounds.size) }
    open func setBoundsSize(_ newSize: NSSize) { bounds = NSRect(origin: _bounds.origin, size: newSize) }

    open var postsFrameChangedNotifications: Bool = true
    open var postsBoundsChangedNotifications: Bool = true

    open var isFlipped: Bool { false }
    open var isOpaque: Bool { false }

    open var alphaValue: CGFloat = 1 {
        didSet { if alphaValue != oldValue { _syncElementAppearance() } }
    }

    open var isHidden: Bool = false {
        didSet {
            guard isHidden != oldValue else { return }
            _syncElementAppearance()
            // Descendants hidden by an ancestor of their own do not change state.
            let ancestorHidden = _superview?.isHiddenOrHasHiddenAncestor ?? false
            if !ancestorHidden { _notifyHiddenChanged(hidden: isHidden) }
            // A view hidden while it needed display draws when it is shown.
            if !isHidden { _window?.viewsNeedDisplay = true }
            _superview?.needsDisplay = true
        }
    }

    private func _notifyHiddenChanged(hidden: Bool) {
        if hidden { viewDidHide() } else { viewDidUnhide() }
        for view in _subviews where !view.isHidden { view._notifyHiddenChanged(hidden: hidden) }
    }

    open var isHiddenOrHasHiddenAncestor: Bool {
        isHidden || (_superview?.isHiddenOrHasHiddenAncestor ?? false)
    }

    /// The part of the view that its ancestors do not clip, in its own
    /// coordinates. Empty when the view is hidden.
    open var visibleRect: NSRect {
        guard !isHiddenOrHasHiddenAncestor else { return .zero }
        guard let parent = _superview else { return _bounds }
        let visible = _bounds.intersection(convert(parent.visibleRect, from: parent))
        return visible.isNull ? .zero : visible
    }

    // MARK: Autoresizing

    open var autoresizingMask: AutoresizingMask = []
    open var autoresizesSubviews: Bool = true

    open func resizeSubviews(withOldSize oldSize: NSSize) {
        for view in _subviews { view.resize(withOldSuperviewSize: oldSize) }
    }

    /// Applies the autoresizing mask after the superview's bounds changed from
    /// `oldSize`. Growth is shared between the flexible parts of each axis in
    /// proportion to their sizes.
    open func resize(withOldSuperviewSize oldSize: NSSize) {
        guard let parent = _superview, !autoresizingMask.isEmpty else { return }
        let newSize = parent.bounds.size
        var rect = _frame
        (rect.origin.x, rect.size.width) = NSView._autoresize(
            origin: rect.minX, length: rect.width, oldSpan: oldSize.width, newSpan: newSize.width,
            flexibleMin: autoresizingMask.contains(.minXMargin), flexibleLength: autoresizingMask.contains(.width),
            flexibleMax: autoresizingMask.contains(.maxXMargin))
        (rect.origin.y, rect.size.height) = NSView._autoresize(
            origin: rect.minY, length: rect.height, oldSpan: oldSize.height, newSpan: newSize.height,
            flexibleMin: autoresizingMask.contains(.minYMargin), flexibleLength: autoresizingMask.contains(.height),
            flexibleMax: autoresizingMask.contains(.maxYMargin))
        frame = rect
    }

    private nonisolated static func _autoresize(
        origin: CGFloat, length: CGFloat, oldSpan: CGFloat, newSpan: CGFloat,
        flexibleMin: Bool, flexibleLength: Bool, flexibleMax: Bool
    ) -> (CGFloat, CGFloat) {
        let delta = newSpan - oldSpan
        guard delta != 0, flexibleMin || flexibleLength else { return (origin, length) }
        let maxMargin = oldSpan - origin - length
        let minPart = flexibleMin ? origin : 0
        let lengthPart = flexibleLength ? length : 0
        let maxPart = flexibleMax ? maxMargin : 0
        let total = minPart + lengthPart + maxPart
        if total <= 0 {
            // Nothing to distribute by proportion: split evenly.
            let count = CGFloat((flexibleMin ? 1 : 0) + (flexibleLength ? 1 : 0) + (flexibleMax ? 1 : 0))
            return (origin + (flexibleMin ? delta / count : 0), length + (flexibleLength ? delta / count : 0))
        }
        return (origin + delta * minPart / total, length + delta * lengthPart / total)
    }

    // MARK: Converting coordinates

    /// Maps a point from this view's coordinates to its superview's, or for a
    /// root view to the window's.
    private func _toSuperview(_ point: NSPoint) -> NSPoint {
        let scaleX = _bounds.width != 0 ? _frame.width / _bounds.width : 1
        let scaleY = _bounds.height != 0 ? _frame.height / _bounds.height : 1
        let dx = (point.x - _bounds.minX) * scaleX
        let dy = (point.y - _bounds.minY) * scaleY
        let inverted = isFlipped != (_superview?.isFlipped ?? false)
        return NSPoint(x: _frame.minX + dx, y: inverted ? _frame.maxY - dy : _frame.minY + dy)
    }

    private func _fromSuperview(_ point: NSPoint) -> NSPoint {
        let scaleX = _frame.width != 0 ? _bounds.width / _frame.width : 1
        let scaleY = _frame.height != 0 ? _bounds.height / _frame.height : 1
        let inverted = isFlipped != (_superview?.isFlipped ?? false)
        let dx = point.x - _frame.minX
        let dy = inverted ? _frame.maxY - point.y : point.y - _frame.minY
        return NSPoint(x: _bounds.minX + dx * scaleX, y: _bounds.minY + dy * scaleY)
    }

    private func _toWindow(_ point: NSPoint) -> NSPoint {
        var result = point
        var current: NSView? = self
        while let view = current {
            result = view._toSuperview(result)
            current = view._superview
        }
        return result
    }

    private func _fromWindow(_ point: NSPoint) -> NSPoint {
        guard let parent = _superview else { return _fromSuperview(point) }
        return _fromSuperview(parent._fromWindow(point))
    }

    /// Converts a point from `view`'s coordinates, or from the window's when
    /// `view` is nil.
    open func convert(_ point: NSPoint, from view: NSView?) -> NSPoint {
        _fromWindow(view?._toWindow(point) ?? point)
    }

    /// Converts a point to `view`'s coordinates, or to the window's when
    /// `view` is nil.
    open func convert(_ point: NSPoint, to view: NSView?) -> NSPoint {
        let inWindow = _toWindow(point)
        return view?._fromWindow(inWindow) ?? inWindow
    }

    open func convert(_ rect: NSRect, from view: NSView?) -> NSRect {
        NSView._rect(convert(NSPoint(x: rect.minX, y: rect.minY), from: view),
                     convert(NSPoint(x: rect.maxX, y: rect.maxY), from: view))
    }

    open func convert(_ rect: NSRect, to view: NSView?) -> NSRect {
        NSView._rect(convert(NSPoint(x: rect.minX, y: rect.minY), to: view),
                     convert(NSPoint(x: rect.maxX, y: rect.maxY), to: view))
    }

    open func convert(_ size: NSSize, from view: NSView?) -> NSSize {
        convert(NSRect(origin: .zero, size: size), from: view).size
    }

    open func convert(_ size: NSSize, to view: NSView?) -> NSSize {
        convert(NSRect(origin: .zero, size: size), to: view).size
    }

    private nonisolated static func _rect(_ a: NSPoint, _ b: NSPoint) -> NSRect {
        NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    /// The number of pixels per point of the display the view is on. A view
    /// outside a window uses 1.
    private var _backingScale: CGFloat { _window?.backingScaleFactor ?? 1 }

    open func convertToBacking(_ point: NSPoint) -> NSPoint {
        NSPoint(x: point.x * _backingScale, y: point.y * _backingScale)
    }

    open func convertFromBacking(_ point: NSPoint) -> NSPoint {
        NSPoint(x: point.x / _backingScale, y: point.y / _backingScale)
    }

    open func convertToBacking(_ size: NSSize) -> NSSize {
        NSSize(width: size.width * _backingScale, height: size.height * _backingScale)
    }

    open func convertFromBacking(_ size: NSSize) -> NSSize {
        NSSize(width: size.width / _backingScale, height: size.height / _backingScale)
    }

    open func convertToBacking(_ rect: NSRect) -> NSRect {
        NSRect(origin: convertToBacking(rect.origin), size: convertToBacking(rect.size))
    }

    open func convertFromBacking(_ rect: NSRect) -> NSRect {
        NSRect(origin: convertFromBacking(rect.origin), size: convertFromBacking(rect.size))
    }

    /// The rectangle with its edges moved onto the backing store's pixels, as
    /// `options` says: converted to pixels, made integral, and converted back.
    open func backingAlignedRect(_ rect: NSRect, options: AlignmentOptions = []) -> NSRect {
        convertFromBacking(NSIntegralRectWithOptions(convertToBacking(rect), options))
    }

    open func convertToLayer(_ point: NSPoint) -> NSPoint { point }
    open func convertFromLayer(_ point: NSPoint) -> NSPoint { point }
    open func convertToLayer(_ rect: NSRect) -> NSRect { rect }
    open func convertFromLayer(_ rect: NSRect) -> NSRect { rect }

    // MARK: Hit testing

    /// The deepest visible descendant that contains `point`, which is in the
    /// superview's coordinates.
    open func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let local = _fromSuperview(point)
        guard isMousePoint(local, in: _bounds) else { return nil }
        for view in _subviews.reversed() {
            if let hit = view.hitTest(local) { return hit }
        }
        return self
    }

    open func isMousePoint(_ point: NSPoint, in rect: NSRect) -> Bool {
        // A flipped view owns its top edge and an unflipped one its bottom
        // edge, so that adjacent views never both claim a boundary point.
        guard point.x >= rect.minX, point.x < rect.maxX else { return false }
        return isFlipped
            ? point.y >= rect.minY && point.y < rect.maxY
            : point.y > rect.minY && point.y <= rect.maxY
    }

    open func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    open var mouseDownCanMoveWindow: Bool { !isOpaque }
    open var canBecomeKeyView: Bool { acceptsFirstResponder && !isHiddenOrHasHiddenAncestor }

    /// What made the view and shows it, when that is no view: SwiftUI's node
    /// of a representable.
    public weak var _maker: AnyObject?

    weak var _nextKeyView: NSView?
    weak var _previousKeyView: NSView?

    /// The view that gets the keyboard after this one, where the app linked
    /// one (Runtime/KeyViews.swift).
    open var nextKeyView: NSView? {
        get { _nextKeyView }
        set {
            if _nextKeyView?._previousKeyView === self { _nextKeyView?._previousKeyView = nil }
            _nextKeyView = newValue
            newValue?._previousKeyView = self
        }
    }

    /// The view whose `nextKeyView` this is.
    open var previousKeyView: NSView? { _previousKeyView?._nextKeyView === self ? _previousKeyView : nil }

    /// The closest view after this one that takes the keyboard now, or nil.
    open var nextValidKeyView: NSView? { _validKeyView(after: true) }

    /// The closest view before this one that takes the keyboard now, or nil.
    open var previousValidKeyView: NSView? { _validKeyView(after: false) }

    open var needsPanelToBecomeKey: Bool { false }
    open var focusRingType: NSFocusRingType = .default

    open var toolTip: String? {
        didSet { _element?.tooltip = toolTip }
    }

    private var _inputContext: NSTextInputContext?

    /// The view's text input context, made when it is first asked for; nil
    /// for a view that is no `NSTextInputClient`.
    open var inputContext: NSTextInputContext? {
        if _inputContext == nil, let client = self as? any NSTextInputClient { _inputContext = NSTextInputContext(client: client) }
        return _inputContext
    }

    /// Offers a key-down to the subviews as a key equivalent. A view that
    /// has key equivalents of its own overrides this and asks `super` last.
    open override func performKeyEquivalent(with event: NSEvent) -> Bool {
        for view in _subviews where view.performKeyEquivalent(with: event) { return true }
        return false
    }

    /// Offers a key event to the view and the views in it before the window
    /// gives it to the first responder, or the platform to the control that
    /// has focus. True when one of them took it, which ends it. The default
    /// asks the subviews.
    ///
    /// SPI: Apple's AppKit has no such call. SwiftUI's `onKeyPress` actions
    /// come before what the focused control does with a key.
    open func _takesKeyBeforeFirstResponder(_ event: NSEvent) -> Bool {
        for view in _subviews where view._takesKeyBeforeFirstResponder(event) { return true }
        return false
    }

    /// The view's context menu, which is its element's (Menus/ContextMenus.swift).
    open override var menu: NSMenu? {
        didSet { if menu !== oldValue { _syncContextMenu() } }
    }

    /// The menu the platform shows as the view's context menu: the view's,
    /// except where that is a menu of another kind.
    var _contextMenu: NSMenu? { menu }

    /// The menu to show for a context click. The default is the view's menu.
    open func menu(for event: NSEvent) -> NSMenu? { menu }

    /// The context menu views of the class have when they have none of
    /// their own. None for a plain view.
    open class var defaultMenu: NSMenu? { nil }

    open override func rightMouseDown(with event: NSEvent) {
        if let menu = menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    // MARK: Tracking areas

    private var _trackingAreas: [NSTrackingArea] = []

    open var trackingAreas: [NSTrackingArea] { _trackingAreas }

    open func addTrackingArea(_ trackingArea: NSTrackingArea) {
        guard !_trackingAreas.contains(where: { $0 === trackingArea }) else { return }
        // An area that assumes the pointer is inside reports an exit, and no
        // entry, if the pointer turns out to be elsewhere.
        trackingArea._isInside = trackingArea.options.contains(.assumeInside)
        _trackingAreas.append(trackingArea)
    }

    open func removeTrackingArea(_ trackingArea: NSTrackingArea) {
        _trackingAreas.removeAll { $0 === trackingArea }
    }

    /// Called when the view's geometry changes so that it can replace its
    /// tracking areas. AppKit calls it before the next display, and so does
    /// this layer.
    open func updateTrackingAreas() {}

    var _trackingAreasNeedUpdate = false

    // MARK: Cursor rectangles

    var _cursorRects: [(rect: NSRect, cursor: NSCursor)] = []

    /// Makes `cursor` the cursor while the pointer is in `rect`, in the
    /// view's coordinates. Called from `resetCursorRects()`.
    open func addCursorRect(_ rect: NSRect, cursor object: NSCursor) {
        _cursorRects.append((rect, object))
    }

    open func removeCursorRect(_ rect: NSRect, cursor object: NSCursor) {
        _cursorRects.removeAll { $0.rect == rect && $0.cursor === object }
    }

    open func discardCursorRects() { _cursorRects.removeAll() }

    /// Override to add the view's cursor rectangles with
    /// `addCursorRect(_:cursor:)`. The window calls it whenever they may be
    /// out of date.
    open func resetCursorRects() {}

    // MARK: Drawing and display

    var _needsDisplay = false

    /// Whether the view is to be redrawn. Setting it draws nothing: the
    /// window draws every view that needs it in its next display pass.
    open var needsDisplay: Bool {
        get { _needsDisplay }
        set {
            _needsDisplay = newValue
            if newValue { _window?.viewsNeedDisplay = true }
        }
    }

    open func setNeedsDisplay(_ invalidRect: NSRect) {
        guard !invalidRect.intersection(_bounds).isEmpty else { return }
        // A view drawn in part draws again for a change in that part only:
        // the rest is drawn when it is scrolled into view.
        if let part = _canvasPart, !_needsDisplay,
           !_NSGeometry.elementRect(of: invalidRect, in: _elementSpace)._overlaps(part) { return }
        needsDisplay = true
    }

    /// Draws the view's content. The base class draws nothing.
    open func draw(_ dirtyRect: NSRect) {}

    /// Draws the view and its subviews now, whether or not they need it.
    open func display() {
        guard canDraw else { return }
        _setNeedsDisplayInSubtree()
        _displayIfNeededInSubtree()
    }

    /// Draws the view and those of its subviews that need it, now.
    open func displayIfNeeded() {
        guard canDraw else { return }
        _displayIfNeededInSubtree()
    }

    /// A bitmap of the right size and format to hold the view's drawing of
    /// `rect`, for `cacheDisplay(in:to:)` (see Images/CachingDisplay.swift).
    open func bitmapImageRepForCachingDisplay(in rect: NSRect) -> NSBitmapImageRep? {
        _bitmapForCachingDisplay(in: rect)
    }

    /// Draws the part of the view and its subviews inside `rect` into a
    /// bitmap, as the platform shows them (see Images/CachingDisplay.swift).
    open func cacheDisplay(in rect: NSRect, to bitmapImageRep: NSBitmapImageRep) {
        _cacheDisplay(in: rect, to: bitmapImageRep)
    }
    open var wantsDefaultClipping: Bool { true }
    open var canDraw: Bool { _window != nil && !isHiddenOrHasHiddenAncestor }
    open var inLiveResize: Bool { _window?.inLiveResize ?? false }
    open func viewWillStartLiveResize() {}
    open func viewDidEndLiveResize() {}

    // MARK: Layers

    /// Setting this to true creates the backing layer at once, as AppKit does.
    open var wantsLayer: Bool = false {
        didSet {
            if wantsLayer, _layer == nil { _makeLayer() }
        }
    }

    /// AppKit manages a layer it makes: its anchor point is the bounds'
    /// origin, and it is geometry-flipped when the view is flipped, so that
    /// its sublayers are placed in the view's own coordinates.
    private func _makeLayer() {
        let backing = makeBackingLayer()
        backing.anchorPoint = .zero
        backing.isGeometryFlipped = isFlipped
        layer = backing
    }

    /// The view's layer. Its background, contents, border, corner radius,
    /// clipping, opacity, hidden state and shadow are shown by the view's
    /// element, and its sublayers in front of what the view draws and behind
    /// its subviews (Runtime/LayerTree.swift); they are read when layer
    /// changes are committed, at the end of a turn of the loop. A
    /// `CAMetalLayer` is shown by a swap chain.
    ///
    /// Every view in a window has a layer, as on macOS since 10.14, whether
    /// or not it asked for one. One that did not gets it here, when it is
    /// first asked about; until then the view does without.
    open var layer: CALayer? {
        get {
            if _layer == nil, _window != nil, _ownsPlatformElement { _makeLayer() }
            return _layer
        }
        set {
            let old = _layer
            guard newValue !== old else { return }
            old?._renderContents = nil
            _layer = newValue
            newValue?._renderContents = { [weak self] context in
                // Core Animation renders on any thread; a view's layer here
                // is the view's drawing, which is the main thread's.
                MainActor.assumeIsolated { self?._renderLayer(in: context) }
            }
            _layerDidChange(from: old)
        }
    }

    /// The view's layer, if it has one.
    private(set) var _layer: CALayer?

    open func makeBackingLayer() -> CALayer { CALayer() }
    open var layerContentsRedrawPolicy: LayerContentsRedrawPolicy = .duringViewResize
    open var wantsUpdateLayer: Bool { false }
    open func updateLayer() {}
    open var canDrawSubviewsIntoLayer: Bool = false

    // MARK: Platform elements
    //
    // A view in a window owns a container element. What is kept in it, and
    // when, is in Runtime/ViewElements.swift.

    var _element: (any PlatformElement)?
    /// Shows what `draw(_:)` recorded. Exists only while that is something.
    var _canvas: (any PlatformCanvasElement)?
    /// The part of the element the canvas covers, from its top-left corner,
    /// when the view is too large to draw whole; nil when it covers it all.
    var _canvasPart: CGRect?
    /// Shows the view's `CAMetalLayer`, when its layer is one.
    var _swapChain: (any PlatformSwapChainElement)?
    /// The Metal layer that element was given to, so that the same layer is
    /// disconnected when the element goes, whatever the view's layer is then.
    weak var _attachedMetalLayer: CAMetalLayer?
    /// What of the layer was last pushed to the element.
    var _committedLayerState: _NSLayerState?
    /// Drawing commands for the layer's background, contents and border,
    /// which go under what `draw(_:)` records.
    var _layerDecoration: [DrawCommand] = []
    /// What shows the layer's sublayers and shadow (Runtime/LayerTree.swift).
    var _layerElements: _NSLayerElements?
    var _recordedDrawing: [DrawCommand] = []

    /// The view's container element, or nil while the view is in no window.
    /// For the SwiftUI runtime.
    public var _platformElement: (any PlatformElement)? { _element }

    /// An extra element the view shows behind its subviews' elements and
    /// in front of its own drawing, filling its bounds. AppKit keeps it in
    /// the view's element whenever that exists and keeps its frame equal to
    /// the bounds; whoever sets it owns what is inside it. The SwiftUI
    /// runtime puts a hosting view's content here.
    public var _hostedElement: (any PlatformElement)? {
        didSet {
            guard _hostedElement !== oldValue else { return }
            oldValue?.removeFromParent()
            _syncHostedElement()
        }
    }

    /// When true, the view's element is placed by its host: AppKit makes
    /// and releases the element as usual and keeps its size equal to the
    /// frame's, but does not insert it into the superview's element, does
    /// not reorder it and does not set its position. The SwiftUI runtime
    /// sets this on a representable's view and puts the element among its
    /// own. Everything else about the view is unchanged: it is still a
    /// subview for hit testing, conversion and the responder chain, and its
    /// `frame` is still what those use.
    ///
    /// Turning it off takes the element back: it is removed from wherever
    /// the host put it and placed in the superview's element like any other
    /// subview's. Removing the view from its superview turns it off.
    public var _elementIsPlacedByHost: Bool = false {
        didSet {
            guard _elementIsPlacedByHost != oldValue, let element = _element else { return }
            if !_elementIsPlacedByHost {
                element.removeFromParent()
                _superview?._insertElement(ofSubview: self)
            }
            _syncElementFrame()
        }
    }

    /// Called when the view's element is made or released (entering or
    /// leaving a window), so that a host can place it or let go of it.
    ///
    /// It is called on the main actor, like everything else of a view. The
    /// type does not say `@MainActor`: in a member of this class, which is
    /// `@preconcurrency @MainActor`, the compiler (6.4.3) mangles such a
    /// function type without the actor here and with it in the modules that
    /// use it, and nothing links.
    public var _platformElementDidChange: (() -> Void)?

    /// Whether the view is given a platform element when it enters a
    /// window. True by default. SPI: the SwiftUI runtime overrides it.
    ///
    /// A view that answers false is still a view for everything AppKit does
    /// without the platform: it is a subview, has a frame, takes part in
    /// hit testing, coordinate conversion and the responder chain, and a
    /// click sent to it travels up the responder chain as usual. But the
    /// platform never shows it: it draws nothing, has no context menu, drop
    /// target or tooltip of its own on screen, takes no pointer input from
    /// the platform, and adds nothing to what assistive technology sees.
    /// Its subviews get no elements either, since theirs would have no
    /// parent. The answer is read when the view enters a window, and must
    /// not change while it is in one.
    ///
    /// AppKit's own views that stand in for the title bar answer false,
    /// because Windows draws it; so do the SwiftUI runtime's stand-ins for
    /// its controls, which give AppKit a view at each control without
    /// costing the platform anything.
    open var _ownsPlatformElement: Bool { true }

    /// Called after the window's first responder changed to or from this
    /// view or a view inside it (a text field's field editor, say), once per
    /// change, with `window.firstResponder` already the new one. A view
    /// leaving its window is told before it leaves. Nothing by default.
    ///
    /// SPI: Apple's AppKit has no such call. The SwiftUI runtime follows the
    /// first responder of the AppKit views it shows (a `TextField`'s
    /// `NSTextField`) with it, to keep `@FocusState` in step.
    open func _firstResponderDidChange() {}

    /// Called before a view that a table kept for reuse is handed out
    /// again by `makeView(withIdentifier:owner:)`, to put it back in the
    /// state of a new one. Nothing by default.
    open func prepareForReuse() {}

    /// Called on a clip view's document view when the clip view scrolled or
    /// changed size: what is in view changed. A table gives the rows now in
    /// view their views.
    func _clipViewGeometryDidChange() {}

    /// Called when the view's element has been made and shows the view's
    /// own state, before the subviews get theirs. A view that shows a
    /// platform control, field or scroll element makes it here.
    func _elementDidAttach() {}

    /// Called before the view's element is released, after the subviews'.
    func _elementWillDetach() {}

    /// The element that holds the platform's keyboard focus while the view
    /// is first responder: its own, or the control it shows.
    var _focusElement: (any PlatformElement)? { _element }

    /// The coordinate space the view's subviews are placed in, and the size
    /// of its element.
    var _elementSpace: _NSGeometry.ViewSpace {
        _NSGeometry.ViewSpace(bounds: _bounds, elementSize: _frame.size, isFlipped: isFlipped)
    }

    // MARK: Layout

    /// Whether `layout()` is to be called. Setting it lays out nothing: the
    /// window does that in its next display pass, before drawing.
    open var needsLayout: Bool = false {
        didSet {
            guard needsLayout else { return }
            _NSLayoutEngine.noteChange()
            _window?._scheduleDisplayPass()
        }
    }

    /// Sets the frames of the subviews, and layout guides, that Auto Layout
    /// places, from the solution of the constraints of the view's tree.
    /// Subviews that translate their autoresizing masks are left to
    /// autoresizing. See AutoLayout/NSViewAutoLayout.swift.
    open func layout() {
        needsLayout = false
        _layoutSubviewsFromEngine()
    }

    /// Updates the constraints of the view's tree, then lays out this view
    /// and those of its descendants that need it, superviews first.
    open func layoutSubtreeIfNeeded() { _layoutSubtreeIfNeeded() }

    var _autoLayout = _NSViewLayoutState()

    /// Whether `updateConstraints()` is to be called before the next layout.
    open var needsUpdateConstraints: Bool {
        get { _autoLayout.needsUpdateConstraints }
        set {
            _autoLayout.needsUpdateConstraints = newValue
            guard newValue else { return }
            _NSLayoutEngine.noteChange()
            _window?._scheduleDisplayPass()
        }
    }

    /// Called before layout, subviews before superviews, when
    /// `needsUpdateConstraints` is set. An override changes constraints and
    /// calls `super` last; this implementation takes the view's intrinsic
    /// content size again.
    open func updateConstraints() {
        _autoLayout.intrinsicSize = nil
        _NSLayoutEngine.noteChange()
    }

    open var translatesAutoresizingMaskIntoConstraints: Bool = true {
        didSet { if translatesAutoresizingMaskIntoConstraints != oldValue { _superview?.needsLayout = true } }
    }

    open var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    open func invalidateIntrinsicContentSize() {
        _autoLayout.intrinsicSize = nil
        needsUpdateConstraints = true
        _superview?.needsLayout = true
        _intrinsicContentSizeDidChange?()
    }

    /// Called when the view's intrinsic content size is invalidated, so that
    /// a SwiftUI host showing the view measures it again. Not `@MainActor`
    /// in its type, for the reason `_platformElementDidChange` gives.
    public var _intrinsicContentSizeDidChange: (() -> Void)?

    /// The smallest size that satisfies the constraints the view and its
    /// descendants hold, with its intrinsic content size.
    open var fittingSize: NSSize { _fittingSize() }
    open var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection = .leftToRight

    private var _constraints: [NSLayoutConstraint] = []

    open var constraints: [NSLayoutConstraint] { _constraints }

    /// Holds `constraint`, which makes it active. A constraint is held by one
    /// view at a time.
    open func addConstraint(_ constraint: NSLayoutConstraint) {
        guard !_constraints.contains(where: { $0 === constraint }) else { return }
        constraint._host?.removeConstraint(constraint)
        _constraints.append(constraint)
        constraint._host = self
        needsLayout = true
    }

    open func addConstraints(_ constraints: [NSLayoutConstraint]) {
        for constraint in constraints { addConstraint(constraint) }
    }

    open func removeConstraint(_ constraint: NSLayoutConstraint) {
        _constraints.removeAll { $0 === constraint }
        if constraint._host === self { constraint._host = nil }
        needsLayout = true
    }

    open func removeConstraints(_ constraints: [NSLayoutConstraint]) {
        for constraint in constraints { removeConstraint(constraint) }
    }

    open var layoutGuides: [NSLayoutGuide] { _autoLayout.guides }
    open func addLayoutGuide(_ guide: NSLayoutGuide) { _addLayoutGuide(guide) }
    open func removeLayoutGuide(_ guide: NSLayoutGuide) { _removeLayoutGuide(guide) }

    open var leadingAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor(_item: self, attribute: .leading) }
    open var trailingAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor(_item: self, attribute: .trailing) }
    open var leftAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor(_item: self, attribute: .left) }
    open var rightAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor(_item: self, attribute: .right) }
    open var centerXAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor(_item: self, attribute: .centerX) }
    open var topAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor(_item: self, attribute: .top) }
    open var bottomAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor(_item: self, attribute: .bottom) }
    open var centerYAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor(_item: self, attribute: .centerY) }
    open var firstBaselineAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor(_item: self, attribute: .firstBaseline) }
    open var lastBaselineAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor(_item: self, attribute: .lastBaseline) }
    open var widthAnchor: NSLayoutDimension { NSLayoutDimension(_item: self, attribute: .width) }
    open var heightAnchor: NSLayoutDimension { NSLayoutDimension(_item: self, attribute: .height) }

    private var _hugging: [NSLayoutConstraint.Orientation: NSLayoutConstraint.Priority] = [:]
    private var _compressionResistance: [NSLayoutConstraint.Orientation: NSLayoutConstraint.Priority] = [:]

    open func contentHuggingPriority(for orientation: NSLayoutConstraint.Orientation) -> NSLayoutConstraint.Priority {
        _hugging[orientation] ?? .defaultLow
    }

    open func setContentHuggingPriority(_ priority: NSLayoutConstraint.Priority, for orientation: NSLayoutConstraint.Orientation) {
        _hugging[orientation] = priority
        needsLayout = true
    }

    open func contentCompressionResistancePriority(for orientation: NSLayoutConstraint.Orientation) -> NSLayoutConstraint.Priority {
        _compressionResistance[orientation] ?? .defaultHigh
    }

    open func setContentCompressionResistancePriority(_ priority: NSLayoutConstraint.Priority, for orientation: NSLayoutConstraint.Orientation) {
        _compressionResistance[orientation] = priority
        needsLayout = true
    }

    // MARK: Scrolling

    open func scroll(_ point: NSPoint) { _scrollEnclosingClipView(to: point) }
    @discardableResult
    open func scrollToVisible(_ rect: NSRect) -> Bool { unimplemented() }
    @discardableResult
    open func autoscroll(with event: NSEvent) -> Bool { unimplemented() }

    // MARK: Identification and appearance

    open var identifier: NSUserInterfaceItemIdentifier? {
        didSet { _syncElementIdentifier() }
    }

    open var appearance: NSAppearance? {
        didSet {
            _subtree {
                $0._effectiveAppearanceDidChange()
                $0.viewDidChangeEffectiveAppearance()
            }
        }
    }

    /// The view's effective appearance changed: what the view has shown the
    /// platform in colours that depend on it is shown again. Apart from
    /// `viewDidChangeEffectiveAppearance()`, which is the app's to override.
    func _effectiveAppearanceDidChange() {}

    open var effectiveAppearance: NSAppearance {
        if let appearance { return appearance }
        if let parent = _superview { return parent.effectiveAppearance }
        if let window = _window { return window.effectiveAppearance }
        return NSApplication.shared.effectiveAppearance
    }

    // MARK: Dragging destination

    private var _registeredDraggedTypes: [NSPasteboard.PasteboardType] = []

    open var registeredDraggedTypes: [NSPasteboard.PasteboardType] { _registeredDraggedTypes }

    open func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {
        for type in newTypes where !_registeredDraggedTypes.contains(type) { _registeredDraggedTypes.append(type) }
        _syncDropTarget()
    }

    open func unregisterDraggedTypes() {
        _registeredDraggedTypes.removeAll()
        _syncDropTarget()
    }

    open func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { [] }
    /// What the view would do with a drop where the drag is now. AppKit
    /// treats a destination that does not implement this as giving the
    /// answer it gave when the drag entered, so that is what a view that
    /// does not override it answers.
    open func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let drag = _window?._input.drag, drag.destination === self else { return [] }
        return drag.enteredOperation
    }
    open func draggingExited(_ sender: (any NSDraggingInfo)?) {}
    open func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { true }
    open func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { false }
    open func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {}
    open func draggingEnded(_ sender: any NSDraggingInfo) {}
    open func wantsPeriodicDraggingUpdates() -> Bool { true }
    open func updateDraggingItemsForDrag(_ sender: (any NSDraggingInfo)?) {}

    // MARK: Accessibility

    var _accessibility = _NSAccessibilityStore()

    open func isAccessibilityElement() -> Bool { _accessibility.isElement }
    open func setAccessibilityElement(_ accessibilityElement: Bool) {
        _accessibility.isElement = accessibilityElement
        _syncElementAccessibility()
    }
    open func accessibilityRole() -> NSAccessibility.Role? { _accessibility.role }
    open func setAccessibilityRole(_ accessibilityRole: NSAccessibility.Role?) {
        _accessibility.role = accessibilityRole
        _syncElementAccessibility()
    }
    open func accessibilitySubrole() -> NSAccessibility.Subrole? { _accessibility.subrole }
    open func setAccessibilitySubrole(_ accessibilitySubrole: NSAccessibility.Subrole?) { _accessibility.subrole = accessibilitySubrole }
    open func accessibilityRoleDescription() -> String? { _accessibility.roleDescription }
    open func setAccessibilityRoleDescription(_ accessibilityRoleDescription: String?) { _accessibility.roleDescription = accessibilityRoleDescription }
    open func accessibilityLabel() -> String? { _accessibility.label }
    open func setAccessibilityLabel(_ accessibilityLabel: String?) {
        _accessibility.label = accessibilityLabel
        _syncElementAccessibility()
    }
    open func accessibilityTitle() -> String? { _accessibility.title }
    open func setAccessibilityTitle(_ accessibilityTitle: String?) {
        _accessibility.title = accessibilityTitle
        _syncElementAccessibility()
    }
    open func accessibilityValue() -> Any? { _accessibility.value }
    open func setAccessibilityValue(_ accessibilityValue: Any?) {
        _accessibility.value = accessibilityValue
        _syncElementAccessibility()
    }
    open func accessibilitySelectedText() -> String? { _accessibility.selectedText }
    open func setAccessibilitySelectedText(_ accessibilitySelectedText: String?) { _accessibility.selectedText = accessibilitySelectedText }
    open func accessibilitySelectedTextRange() -> NSRange { _accessibility.selectedTextRange }
    open func setAccessibilitySelectedTextRange(_ accessibilitySelectedTextRange: NSRange) { _accessibility.selectedTextRange = accessibilitySelectedTextRange }
    open func accessibilityHelp() -> String? { _accessibility.help }
    open func setAccessibilityHelp(_ accessibilityHelp: String?) {
        _accessibility.help = accessibilityHelp
        _syncElementAccessibility()
    }
    open func accessibilityIdentifier() -> String { _accessibility.identifier ?? identifier?.rawValue ?? "" }
    open func setAccessibilityIdentifier(_ accessibilityIdentifier: String?) {
        _accessibility.identifier = accessibilityIdentifier
        _syncElementIdentifier()
    }
    open func isAccessibilityEnabled() -> Bool { _accessibility.isEnabled }
    open func setAccessibilityEnabled(_ accessibilityEnabled: Bool) { _accessibility.isEnabled = accessibilityEnabled }
    open func isAccessibilityFocused() -> Bool { _accessibility.isFocused ?? (_window?.firstResponder === self) }
    open func setAccessibilityFocused(_ accessibilityFocused: Bool) { _accessibility.isFocused = accessibilityFocused }
    open func isAccessibilitySelected() -> Bool { _accessibility.isSelected }
    open func setAccessibilitySelected(_ accessibilitySelected: Bool) { _accessibility.isSelected = accessibilitySelected }
    open func isAccessibilityHidden() -> Bool { _accessibility.isHidden ?? isHiddenOrHasHiddenAncestor }
    open func setAccessibilityHidden(_ accessibilityHidden: Bool) {
        _accessibility.isHidden = accessibilityHidden
        _syncElementAccessibility()
    }

    /// The view's frame in screen coordinates, unless one was set.
    open func accessibilityFrame() -> NSRect {
        if let frame = _accessibility.frame { return frame }
        let inWindow = convert(_bounds, to: nil)
        return _window?.convertToScreen(inWindow) ?? inWindow
    }

    open func setAccessibilityFrame(_ accessibilityFrame: NSRect) { _accessibility.frame = accessibilityFrame }
    open func accessibilityParent() -> Any? {
        if let parent = _accessibility.parent { return parent }
        if let parent = _superview { return parent }
        return _window
    }

    open func setAccessibilityParent(_ accessibilityParent: Any?) { _accessibility.parent = accessibilityParent as AnyObject? }

    open func accessibilityChildren() -> [Any]? {
        if let children = _accessibility.children { return children }
        return _subviews
    }

    open func setAccessibilityChildren(_ accessibilityChildren: [Any]?) { _accessibility.children = accessibilityChildren }
    open func accessibilityPerformPress() -> Bool { false }
    open func accessibilityPerformCancel() -> Bool { false }
    open func accessibilityPerformConfirm() -> Bool { false }
    open func accessibilityPerformIncrement() -> Bool { false }
    open func accessibilityPerformDecrement() -> Bool { false }
    open func accessibilityPerformShowMenu() -> Bool { false }
    open func accessibilityPerformPick() -> Bool { false }
}

/// A region of a view that reports the pointer entering, leaving and moving.
open class NSTrackingArea: NSObject {
    public struct Options: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }

        public static let mouseEnteredAndExited = Options(rawValue: 0x01)
        public static let mouseMoved = Options(rawValue: 0x02)
        public static let cursorUpdate = Options(rawValue: 0x04)
        public static let activeWhenFirstResponder = Options(rawValue: 0x10)
        public static let activeInKeyWindow = Options(rawValue: 0x20)
        public static let activeInActiveApp = Options(rawValue: 0x40)
        public static let activeAlways = Options(rawValue: 0x80)
        public static let assumeInside = Options(rawValue: 0x100)
        public static let inVisibleRect = Options(rawValue: 0x200)
        public static let enabledDuringMouseDrag = Options(rawValue: 0x400)
    }

    public let rect: NSRect
    public let options: Options
    public private(set) weak var owner: AnyObject?
    public let userInfo: [AnyHashable: Any]?

    /// Whether the pointer was in the area, and the area active, when the
    /// window last looked. Read and written on the main thread only.
    var _isInside = false

    public init(rect: NSRect, options: Options = [], owner: Any?, userInfo: [AnyHashable: Any]? = nil) {
        self.rect = rect
        self.options = options
        self.owner = owner as AnyObject?
        self.userInfo = userInfo
        super.init()
    }
}
