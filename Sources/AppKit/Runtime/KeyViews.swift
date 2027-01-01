// The key view loop: which view gets the keyboard next.
//
// A view's `nextKeyView` is what the app linked. Where the app linked
// nothing, the window's default loop applies, the one AppKit computes from
// the views' places: top to bottom and, in a row, in the reading direction,
// with a view's subviews together. AppKit computes it when the window first
// shows or when `recalculateKeyViewLoop()` asks; here it is worked out
// whenever somebody asks for the next view, so it is never out of date.
//
// The Tab key, pressed by the user, follows the app's links from a view that
// has one. From any other view it is the platform's, whose focus order has
// its own controls in it, which are no views. Everything else asks here:
// `selectNextKeyView(_:)`, a Tab the app sends itself, a field editor's
// `insertTab(_:)` called as a command.

extension NSView {
    /// Whether the app linked a view after or before this one.
    func _hasLinkedKeyView(after: Bool) -> Bool { (after ? nextKeyView : previousKeyView) != nil }

    func _validKeyView(after: Bool) -> NSView? {
        let order = _window?._defaultKeyViewLoop() ?? []
        var visited: Set<ObjectIdentifier> = [ObjectIdentifier(self)]
        var view = self
        while let next = (after ? view._nextKeyView : view.previousKeyView) ?? view._neighbour(in: order, after: after) {
            guard visited.insert(ObjectIdentifier(next)).inserted else { return nil }
            if next.canBecomeKeyView, next._window === _window { return next }
            view = next
        }
        return nil
    }

    /// The view after or before this one in the default loop, which ends
    /// where it began. A view that is not in it, such as a container, comes
    /// where its first descendant would.
    private func _neighbour(in order: [NSView], after: Bool) -> NSView? {
        guard !order.isEmpty else { return nil }
        guard let index = order.firstIndex(where: { $0 === self }) else { return after ? order.first : order.last }
        return order[(index + (after ? 1 : order.count - 1)) % order.count]
    }

    /// The view's shown descendants and the view itself, in reading order.
    fileprivate func _collectKeyViews(into order: inout [NSView]) {
        guard !isHidden else { return }
        order.append(self)
        for view in _subviewsInReadingOrder() { view._collectKeyViews(into: &order) }
    }

    /// The subviews by row, from the top, and in each row from the leading
    /// edge. A view belongs to the row whose first view reaches its middle.
    private func _subviewsInReadingOrder() -> [NSView] {
        guard _subviews.count > 1 else { return _subviews }
        func top(_ view: NSView) -> CGFloat { isFlipped ? view.frame.minY : -view.frame.maxY }
        var rows: [[NSView]] = []
        for view in _subviews.enumerated().sorted(by: { (top($0.element), $0.offset) < (top($1.element), $1.offset) }).map(\.element) {
            if let first = rows.last?.first, top(view) + view.frame.height / 2 < top(first) + first.frame.height {
                rows[rows.count - 1].append(view)
            } else {
                rows.append([view])
            }
        }
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        func leading(_ view: NSView) -> CGFloat { rightToLeft ? -view.frame.maxX : view.frame.minX }
        return rows.flatMap { row in
            row.enumerated().sorted { (leading($0.element), $0.offset) < (leading($1.element), $1.offset) }.map(\.element)
        }
    }
}

extension NSWindow {
    /// How the window is choosing the view that gets the keyboard.
    public enum SelectionDirection: UInt, Sendable {
        case directSelection = 0
        case selectingNext = 1
        case selectingPrevious = 2
    }

    /// Every shown view of the window in the order of the default key view
    /// loop, whether it takes the keyboard or not.
    fileprivate func _defaultKeyViewLoop() -> [NSView] {
        var order: [NSView] = []
        contentView?._collectKeyViews(into: &order)
        return order
    }

    /// Makes the next view that takes the keyboard first responder: the one
    /// after the first responder or, when that is the window, the initial
    /// first responder or the first after it.
    public func selectNextKeyView(_ sender: Any?) { _selectKeyView(after: true) }

    /// Makes the previous view that takes the keyboard first responder.
    public func selectPreviousKeyView(_ sender: Any?) { _selectKeyView(after: false) }

    /// Makes the next view after `view` that takes the keyboard first responder.
    public func selectKeyView(following view: NSView) { _selectKeyView(view.nextValidKeyView, after: true) }

    /// Makes the view before `view` that takes the keyboard first responder.
    public func selectKeyView(preceding view: NSView) { _selectKeyView(view.previousValidKeyView, after: false) }

    /// Throws away the links between the window's views, so that the default
    /// loop applies to all of them.
    public func recalculateKeyViewLoop() {
        _frameView._subtree { $0.nextKeyView = nil }
    }

    private func _selectKeyView(after: Bool) {
        if let view = _keyViewOfFirstResponder {
            _selectKeyView(after ? view.nextValidKeyView : view.previousValidKeyView, after: after)
        } else if let initial = initialFirstResponder ?? contentView {
            let takesIt = initial.canBecomeKeyView
            _selectKeyView(takesIt ? initial : after ? initial.nextValidKeyView : initial.previousValidKeyView, after: after)
        }
    }

    private func _selectKeyView(_ view: NSView?, after: Bool) {
        guard let view else { return }
        let outer = _keyViewSelectionDirection
        _keyViewSelectionDirection = after ? .selectingNext : .selectingPrevious
        defer { _keyViewSelectionDirection = outer }
        makeFirstResponder(view)
    }

    /// The first responder as the loop knows it: for a field editor, the
    /// field it edits.
    private var _keyViewOfFirstResponder: NSView? {
        (firstResponder as? _NSFieldEditor)?._control ?? firstResponder as? NSView
    }

    /// Does what Tab and Shift-Tab do. False for a key that is the
    /// platform's to act on.
    func _moveKeyView(for event: NSEvent) -> Bool {
        let after = !event.modifierFlags.contains(.shift)
        if event._isFromPlatform, _keyViewOfFirstResponder?._hasLinkedKeyView(after: after) != true { return false }
        _selectKeyView(after: after)
        return true
    }

    /// Makes the initial first responder first responder, as the window
    /// comes on screen with no view in the role.
    func _takeInitialFirstResponder() {
        guard firstResponder === self, let initial = initialFirstResponder, initial.window === self else { return }
        makeFirstResponder(initial)
    }
}
