import ShimSupport

/// The view inside a scroll view that shows part of the document view. Its
/// bounds origin is the scroll position.
@preconcurrency @MainActor open class NSClipView: NSView {
    open var documentView: NSView? {
        didSet {
            guard documentView !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let documentView { addSubview(documentView) }
        }
    }

    open var drawsBackground: Bool = true
    open var backgroundColor: NSColor = .controlBackgroundColor
    open var contentInsets: NSEdgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    open var automaticallyAdjustsContentInsets: Bool = true

    /// The document view's frame, or an empty rectangle without one.
    open var documentRect: NSRect { documentView?.frame ?? .zero }

    /// The part of the document view that shows, in its coordinates.
    open var documentVisibleRect: NSRect {
        guard let documentView else { return .zero }
        return documentView.convert(bounds, from: self)
    }

    /// A clip view takes its orientation from its document view.
    open override var isFlipped: Bool { documentView?.isFlipped ?? false }

    /// Scrolls so that `newOrigin` is the origin of the bounds.
    open func scroll(to newOrigin: NSPoint) {
        setBoundsOrigin(newOrigin)
    }

    /// The nearest bounds to `proposedBounds` that do not show past the
    /// document view's edges.
    open func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect { unimplemented() }
}

/// The control that shows and changes a scroll position.
@preconcurrency @MainActor open class NSScroller: NSControl {
    public enum Style: Int, Sendable {
        case legacy = 0
        case overlay = 1
    }

    open var knobProportion: CGFloat = 1
    open var scrollerStyle: Style = .overlay

    /// The style the system prefers, which depends on the pointing device.
    open class var preferredScrollerStyle: Style { unimplemented() }

    open class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: Style) -> CGFloat { unimplemented() }
}

/// A view that scrolls a larger document view inside a clip view.
@preconcurrency @MainActor open class NSScrollView: NSView {
    public enum Elasticity: Int, Sendable {
        case automatic = 0
        case none = 1
        case allowed = 2
    }

    public enum FindBarPosition: Int, Sendable {
        case aboveHorizontalRuler = 0
        case aboveContent = 1
        case belowContent = 2
    }

    public nonisolated static let willStartLiveScrollNotification = NSNotification.Name("NSScrollViewWillStartLiveScrollNotification")
    public nonisolated static let didLiveScrollNotification = NSNotification.Name("NSScrollViewDidLiveScrollNotification")
    public nonisolated static let didEndLiveScrollNotification = NSNotification.Name("NSScrollViewDidEndLiveScrollNotification")

    public override init(frame frameRect: NSRect) {
        contentView = NSClipView(frame: NSRect(origin: .zero, size: frameRect.size))
        super.init(frame: frameRect)
        contentView.autoresizingMask = [.width, .height]
        addSubview(contentView)
    }

    public required init?(coder: NSCoder) { unimplemented() }

    /// The clip view. It fills the scroll view; scrollers overlay it.
    open var contentView: NSClipView {
        didSet {
            guard contentView !== oldValue else { return }
            oldValue.removeFromSuperview()
            contentView.frame = bounds
            contentView.autoresizingMask = [.width, .height]
            addSubview(contentView, positioned: .below, relativeTo: nil)
        }
    }

    open var documentView: NSView? {
        get { contentView.documentView }
        set { contentView.documentView = newValue }
    }

    open var documentVisibleRect: NSRect { contentView.documentVisibleRect }

    /// The size of the area that shows the document.
    open var contentSize: NSSize { contentView.frame.size }

    open var hasVerticalScroller: Bool = false
    open var hasHorizontalScroller: Bool = false
    open var autohidesScrollers: Bool = false
    open var verticalScroller: NSScroller?
    open var horizontalScroller: NSScroller?
    open var scrollerStyle: NSScroller.Style = .overlay
    open var borderType: NSBorderType = .noBorder
    open var drawsBackground: Bool = true
    open var backgroundColor: NSColor = .controlBackgroundColor
    open var scrollsDynamically: Bool = true
    open var lineScroll: CGFloat = 10
    open var verticalLineScroll: CGFloat = 10
    open var horizontalLineScroll: CGFloat = 10
    open var pageScroll: CGFloat = 10
    open var horizontalScrollElasticity: Elasticity = .automatic
    open var verticalScrollElasticity: Elasticity = .automatic
    open var usesPredominantAxisScrolling: Bool = true
    open var allowsMagnification: Bool = false
    open var magnification: CGFloat = 1
    open var minMagnification: CGFloat = 0.25
    open var maxMagnification: CGFloat = 4
    open var contentInsets: NSEdgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    open var scrollerInsets: NSEdgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    open var automaticallyAdjustsContentInsets: Bool = true
    open var findBarPosition: FindBarPosition = .aboveContent

    /// Lays out the clip view and the scrollers.
    open func tile() { unimplemented() }

    /// Updates the scrollers after the clip view scrolled or changed size.
    open func reflectScrolledClipView(_ cView: NSClipView) { unimplemented() }

    open func flashScrollers() { unimplemented() }
}

/// A view that arranges its subviews in a row or column separated by
/// dividers the user can drag.
@preconcurrency @MainActor open class NSSplitView: NSView {
    public enum DividerStyle: Int, Sendable {
        case thick = 1
        case thin = 2
        case paneSplitter = 3
    }

    public typealias AutosaveName = String

    public nonisolated static let willResizeSubviewsNotification = NSNotification.Name("NSSplitViewWillResizeSubviewsNotification")
    public nonisolated static let didResizeSubviewsNotification = NSNotification.Name("NSSplitViewDidResizeSubviewsNotification")

    /// True when the dividers are vertical and the panes sit side by side.
    open var isVertical: Bool = false {
        didSet {
            guard isVertical != oldValue else { return }
            needsLayout = true
            _dividersMoved()
        }
    }

    open var dividerStyle: DividerStyle = .thick {
        didSet {
            guard dividerStyle != oldValue else { return }
            needsLayout = true
            _dividersMoved()
        }
    }

    open var dividerColor: NSColor { .separatorColor }
    open var autosaveName: AutosaveName?
    open weak var delegate: (any NSSplitViewDelegate)?
    open var arrangesAllSubviews: Bool = true {
        didSet { if arrangesAllSubviews != oldValue { needsLayout = true } }
    }

    /// The thickness of a divider. A thin divider is one point. Apple does
    /// not give the other styles' thickness, and the platform has no split
    /// view to measure; 9 points is the thick divider AppKit draws, and the
    /// pane splitter is given the same.
    open var dividerThickness: CGFloat {
        switch dividerStyle {
        case .thin: return 1
        case .thick, .paneSplitter: return 9
        }
    }

    /// A split view is flipped, as AppKit's is: the first pane of a
    /// horizontal split view is at the top, and divider positions are
    /// measured from the top.
    open override var isFlipped: Bool { true }

    private var _arranged: [NSView] = []

    /// The panes, in order.
    open var arrangedSubviews: [NSView] { arrangesAllSubviews ? subviews : _arranged }

    open func addArrangedSubview(_ view: NSView) {
        insertArrangedSubview(view, at: arrangesAllSubviews ? subviews.count : _arranged.count)
    }

    open func insertArrangedSubview(_ view: NSView, at index: Int) {
        if arrangesAllSubviews {
            // Every subview is a pane, so the pane's place is its place
            // among the subviews.
            let others = subviews.filter { $0 !== view }
            if index < others.count {
                addSubview(view, positioned: .below, relativeTo: others[index])
            } else {
                addSubview(view, positioned: .above, relativeTo: others.last)
            }
        } else {
            _arranged.removeAll { $0 === view }
            _arranged.insert(view, at: min(index, _arranged.count))
            if view.superview !== self { addSubview(view) }
        }
        needsLayout = true
    }

    open func removeArrangedSubview(_ view: NSView) {
        if arrangesAllSubviews {
            // Apple: with `arrangesAllSubviews` on, removing an arranged
            // subview removes it from the subviews.
            if view.superview === self { view.removeFromSuperview() }
        } else {
            _arranged.removeAll { $0 === view }
        }
        needsLayout = true
    }

    open override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        _arranged.removeAll { $0 === subview }
        needsLayout = true
    }

    /// Resizes the panes so that they and the dividers fill the split view.
    ///
    /// The difference is shared among the panes the delegate lets change
    /// (`shouldAdjustSizeOfSubview`) of the lowest holding priority, in
    /// proportion to their sizes. With every priority equal, as by default,
    /// that keeps the panes' proportions, which is what Apple documents.
    /// Collapsed panes keep no length.
    open func adjustSubviews() {
        _announceResize(divider: nil) { _fillAlongAxis() }
    }

    /// A split view that changes size asks its delegate to place the panes,
    /// and places them with `adjustSubviews()` when there is no delegate.
    open override func resizeSubviews(withOldSize oldSize: NSSize) {
        let panes = arrangedSubviews
        // Subviews that are not panes autoresize as in any view.
        for view in subviews where !panes.contains(where: { $0 === view }) {
            view.resize(withOldSuperviewSize: oldSize)
        }
        guard !panes.isEmpty else { return }
        _announceResize(divider: nil) {
            if let delegate {
                delegate.splitView(self, resizeSubviewsWithOldSize: oldSize)
            } else {
                _fillAlongAxis()
            }
        }
    }

    /// A split view whose panes do not tile it, as after panes were added
    /// or removed, adjusts them when it is laid out.
    open override func layout() {
        super.layout()
        if !_panesTile { adjustSubviews() }
    }

    open func isSubviewCollapsed(_ subview: NSView) -> Bool { subview.isHidden }

    /// Moves a divider: the pane before it ends at `position` and the pane
    /// after it starts past the divider, keeping its far edge. The position
    /// is kept between `minPossiblePositionOfDivider(at:)` and
    /// `maxPossiblePositionOfDivider(at:)`; the delegate's constraints are
    /// for the user's drags and are not consulted.
    open func setPosition(_ position: CGFloat, ofDividerAt dividerIndex: Int) {
        guard dividerIndex >= 0, dividerIndex < arrangedSubviews.count - 1 else { return }
        _announceResize(divider: dividerIndex) {
            let lower = minPossiblePositionOfDivider(at: dividerIndex)
            let upper = maxPossiblePositionOfDivider(at: dividerIndex)
            _moveDivider(at: dividerIndex, toOffset: _offset(ofPosition: min(max(position, lower), upper)))
        }
    }

    /// The position the divider has when the pane before it is collapsed:
    /// that pane's leading edge.
    open func minPossiblePositionOfDivider(at dividerIndex: Int) -> CGFloat {
        let panes = arrangedSubviews
        guard dividerIndex >= 0, dividerIndex < panes.count - 1 else { return 0 }
        return _position(ofOffset: _span(of: panes[dividerIndex]).start)
    }

    /// The position the divider has when the pane after it is collapsed:
    /// that pane's trailing edge, less the divider.
    open func maxPossiblePositionOfDivider(at dividerIndex: Int) -> CGFloat {
        let panes = arrangedSubviews
        guard dividerIndex >= 0, dividerIndex < panes.count - 1 else { return 0 }
        let next = _span(of: panes[dividerIndex + 1])
        return _position(ofOffset: next.start + next.length - dividerThickness)
    }

    /// Draws a divider. A thin divider is filled with `dividerColor`; a
    /// thick one or a pane splitter shows a one-point line of that colour
    /// along its middle. The platform has no split view whose divider
    /// could be shown instead, and AppKit's dimple is not imitated.
    open func drawDivider(in rect: NSRect) {
        dividerColor.setFill()
        switch dividerStyle {
        case .thin:
            NSBezierPath.fill(rect)
        case .thick, .paneSplitter:
            let line = isVertical
                ? NSRect(x: rect.midX - 0.5, y: rect.minY, width: 1, height: rect.height)
                : NSRect(x: rect.minX, y: rect.midY - 0.5, width: rect.width, height: 1)
            NSBezierPath.fill(line)
        }
    }

    open override func draw(_ dirtyRect: NSRect) {
        for index in 0..<max(0, arrangedSubviews.count - 1) where !_isDividerHidden(at: index) {
            if let rect = _dividerRect(at: index) { drawDivider(in: rect) }
        }
    }

    // MARK: The user's drags

    /// The divider being dragged, and where in it the pointer took hold.
    private var _drag: (index: Int, grab: CGFloat)?

    /// A press on a divider starts dragging it; a double click on it
    /// collapses a pane the delegate allows to be collapsed that way.
    /// Anywhere else the press goes on up the responder chain.
    open override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = _dividerIndex(at: point) else {
            super.mouseDown(with: event)
            return
        }
        if event.clickCount == 2 {
            _collapseOnDoubleClick(dividerAt: index)
            return
        }
        _drag = (index, _axisCoordinate(of: point) - _position(ofDividerAt: index))
    }

    open override func mouseDragged(with event: NSEvent) {
        guard let drag = _drag else {
            super.mouseDragged(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        _userMovesDivider(at: drag.index, to: _axisCoordinate(of: point) - drag.grab)
    }

    open override func mouseUp(with event: NSEvent) {
        guard _drag != nil else {
            super.mouseUp(with: event)
            return
        }
        _drag = nil
    }

    /// The dividers' effective rectangles belong to the split view, even
    /// where they reach over a pane.
    open override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let local = superview.map { convert(point, from: $0) } ?? convert(point, from: nil)
        if isMousePoint(local, in: bounds), _dividerIndex(at: local) != nil { return self }
        return super.hitTest(point)
    }

    /// A resize cursor over each divider that shows.
    open override func resetCursorRects() {
        let cursor: NSCursor = isVertical ? .resizeLeftRight : .resizeUpDown
        for index in 0..<max(0, arrangedSubviews.count - 1) {
            for rect in _effectiveRects(ofDividerAt: index) { addCursorRect(rect, cursor: cursor) }
        }
    }

    private var _holdingPriorities: [Int: NSLayoutConstraint.Priority] = [:]

    open func holdingPriorityForSubview(at subviewIndex: Int) -> NSLayoutConstraint.Priority {
        _holdingPriorities[subviewIndex] ?? .defaultLow
    }

    open func setHoldingPriority(_ priority: NSLayoutConstraint.Priority, forSubviewAt subviewIndex: Int) {
        _holdingPriorities[subviewIndex] = priority
    }

    /// How deep `_announceResize` calls are nested: only the outermost posts.
    var _resizeAnnouncementDepth = 0
}

/// Decides how a split view's panes resize and collapse.
///
/// Every requirement is optional in Apple's protocol and has a default here:
/// positions are left as proposed, nothing collapses, and a resize is handled
/// by `adjustSubviews()`.
@preconcurrency @MainActor public protocol NSSplitViewDelegate: NSObjectProtocol {
    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool
    func splitView(_ splitView: NSSplitView, shouldCollapseSubview subview: NSView, forDoubleClickOnDividerAt dividerIndex: Int) -> Bool
    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat
    func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat
    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize)
    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool
    func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool
    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect
    func splitView(_ splitView: NSSplitView, additionalEffectiveRectOfDividerAt dividerIndex: Int) -> NSRect
    func splitViewWillResizeSubviews(_ notification: Notification)
    func splitViewDidResizeSubviews(_ notification: Notification)
}

extension NSSplitViewDelegate {
    public func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { false }
    public func splitView(_ splitView: NSSplitView, shouldCollapseSubview subview: NSView, forDoubleClickOnDividerAt dividerIndex: Int) -> Bool { false }
    public func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { proposedMinimumPosition }
    public func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { proposedMaximumPosition }
    public func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { proposedPosition }
    public func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) { splitView.adjustSubviews() }
    public func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool { true }
    public func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool { false }
    public func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect { proposedEffectiveRect }
    public func splitView(_ splitView: NSSplitView, additionalEffectiveRectOfDividerAt dividerIndex: Int) -> NSRect { .zero }
    public func splitViewWillResizeSubviews(_ notification: Notification) {}
    public func splitViewDidResizeSubviews(_ notification: Notification) {}
}

/// A view that lays its arranged subviews out in a row or a column with
/// Auto Layout.
@preconcurrency @MainActor open class NSStackView: NSView {
    public enum Gravity: Int, Sendable {
        case top = 1
        case center = 2
        case bottom = 3

        public static let leading = Gravity.top
        public static let trailing = Gravity.bottom
    }

    public enum Distribution: Int, Sendable {
        case gravityAreas = -1
        case fill = 0
        case fillEqually = 1
        case fillProportionally = 2
        case equalSpacing = 3
        case equalCentering = 4
    }

    /// A stack that arranges `views` horizontally.
    public convenience init(views: [NSView]) {
        self.init(frame: .zero)
        for view in views { addArrangedSubview(view) }
    }

    open var orientation: NSUserInterfaceLayoutOrientation = .horizontal {
        didSet { needsLayout = true }
    }

    open var alignment: NSLayoutConstraint.Attribute = .centerY {
        didSet { needsLayout = true }
    }

    open var distribution: Distribution = .gravityAreas {
        didSet { needsLayout = true }
    }

    open var spacing: CGFloat = 8 {
        didSet { needsLayout = true }
    }

    open var edgeInsets: NSEdgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) {
        didSet { needsLayout = true }
    }

    open var detachesHiddenViews: Bool = true

    private var _arranged: [NSView] = []
    private var _customSpacing: [ObjectIdentifier: CGFloat] = [:]

    open var arrangedSubviews: [NSView] { _arranged }
    open var views: [NSView] { _arranged }

    open func addArrangedSubview(_ view: NSView) {
        insertArrangedSubview(view, at: _arranged.count)
    }

    open func insertArrangedSubview(_ view: NSView, at index: Int) {
        _arranged.removeAll { $0 === view }
        _arranged.insert(view, at: min(index, _arranged.count))
        if view.superview !== self { addSubview(view) }
        needsLayout = true
    }

    /// Stops arranging `view`. It stays a subview.
    open func removeArrangedSubview(_ view: NSView) {
        _arranged.removeAll { $0 === view }
        _customSpacing[ObjectIdentifier(view)] = nil
        needsLayout = true
    }

    open func addView(_ view: NSView, in gravity: Gravity) { addArrangedSubview(view) }

    open func removeView(_ view: NSView) {
        removeArrangedSubview(view)
        if view.superview === self { view.removeFromSuperview() }
    }

    open override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        _arranged.removeAll { $0 === subview }
        _customSpacing[ObjectIdentifier(subview)] = nil
    }

    open func customSpacing(after view: NSView) -> CGFloat {
        _customSpacing[ObjectIdentifier(view)] ?? NSStackView.useDefaultSpacing
    }

    open func setCustomSpacing(_ spacing: CGFloat, after view: NSView) {
        _customSpacing[ObjectIdentifier(view)] = spacing
        needsLayout = true
    }

    /// The custom spacing value that means "use the stack's `spacing`".
    public nonisolated static let useDefaultSpacing: CGFloat = .greatestFiniteMagnitude

    private var _huggingPriorities: [NSLayoutConstraint.Orientation: NSLayoutConstraint.Priority] = [:]
    private var _clippingResistance: [NSLayoutConstraint.Orientation: NSLayoutConstraint.Priority] = [:]

    open func huggingPriority(for orientation: NSLayoutConstraint.Orientation) -> NSLayoutConstraint.Priority {
        _huggingPriorities[orientation] ?? .defaultLow
    }

    open func setHuggingPriority(_ priority: NSLayoutConstraint.Priority, for orientation: NSLayoutConstraint.Orientation) {
        _huggingPriorities[orientation] = priority
    }

    open func clippingResistancePriority(for orientation: NSLayoutConstraint.Orientation) -> NSLayoutConstraint.Priority {
        _clippingResistance[orientation] ?? .required
    }

    open func setClippingResistancePriority(_ priority: NSLayoutConstraint.Priority, for orientation: NSLayoutConstraint.Orientation) {
        _clippingResistance[orientation] = priority
    }

    /// A stack view positions its arranged subviews with constraints, which
    /// need the Auto Layout solver.
    open override func layout() {
        if !_arranged.isEmpty { unimplemented("Auto Layout") }
        super.layout()
    }
}
