import ShimSupport

// How a split view places its panes and dividers, and moves a divider the
// user drags.
//
// Along the split view's axis each pane has a start and a length, measured
// from the split view's leading edge: its left edge when the dividers are
// vertical, its top edge otherwise (the split view is flipped, as AppKit's
// is). A divider's position is the coordinate of its leading edge, which is
// where the pane before it ends. Across the axis every pane fills the split
// view.

extension NSSplitView {
    // MARK: Spans and positions

    /// The split view's length along its axis.
    var _axisLength: CGFloat { isVertical ? bounds.width : bounds.height }

    /// Where a pane starts along the axis, and how long it is.
    func _span(of view: NSView) -> (start: CGFloat, length: CGFloat) {
        let frame = view.frame
        if isVertical { return (frame.minX - bounds.minX, frame.width) }
        if isFlipped { return (frame.minY - bounds.minY, frame.height) }
        return (bounds.maxY - frame.maxY, frame.height)
    }

    /// Gives a pane its span along the axis, and the whole split view across it.
    func _place(_ view: NSView, start: CGFloat, length: CGFloat) {
        let frame: NSRect
        if isVertical {
            frame = NSRect(x: bounds.minX + start, y: bounds.minY, width: length, height: bounds.height)
        } else if isFlipped {
            frame = NSRect(x: bounds.minX, y: bounds.minY + start, width: bounds.width, height: length)
        } else {
            frame = NSRect(x: bounds.minX, y: bounds.maxY - start - length, width: bounds.width, height: length)
        }
        if view.frame != frame { view.frame = frame }
    }

    /// The coordinate, in the split view, of a distance from its leading edge.
    func _position(ofOffset offset: CGFloat) -> CGFloat {
        if isVertical { return bounds.minX + offset }
        return isFlipped ? bounds.minY + offset : bounds.maxY - offset
    }

    func _offset(ofPosition position: CGFloat) -> CGFloat {
        if isVertical { return position - bounds.minX }
        return isFlipped ? position - bounds.minY : bounds.maxY - position
    }

    func _axisCoordinate(of point: NSPoint) -> CGFloat { isVertical ? point.x : point.y }

    /// The position of a divider: where the pane before it ends.
    func _position(ofDividerAt index: Int) -> CGFloat {
        let span = _span(of: arrangedSubviews[index])
        return _position(ofOffset: span.start + span.length)
    }

    // MARK: Dividers

    /// The rectangle a divider is drawn in.
    func _dividerRect(at index: Int) -> NSRect? {
        let panes = arrangedSubviews
        guard index >= 0, index < panes.count - 1 else { return nil }
        let span = _span(of: panes[index])
        let offset = span.start + span.length
        let thickness = dividerThickness
        if isVertical {
            return NSRect(x: bounds.minX + offset, y: bounds.minY, width: thickness, height: bounds.height)
        }
        if isFlipped {
            return NSRect(x: bounds.minX, y: bounds.minY + offset, width: bounds.width, height: thickness)
        }
        return NSRect(x: bounds.minX, y: bounds.maxY - offset - thickness, width: bounds.width, height: thickness)
    }

    func _isDividerHidden(at index: Int) -> Bool {
        delegate?.splitView(self, shouldHideDividerAt: index) ?? false
    }

    /// The thinnest a divider's effective rectangle is, so that a thin
    /// divider can be taken hold of. Apple does not give AppKit's figure;
    /// this is a choice: two points on either side of a one-point divider.
    static let _minimumEffectiveThickness: CGFloat = 5

    /// Where the pointer takes hold of a divider: its drawn rectangle,
    /// widened to the minimum along the axis, as the delegate adjusts it,
    /// and any additional rectangle the delegate gives.
    func _effectiveRects(ofDividerAt index: Int) -> [NSRect] {
        guard !_isDividerHidden(at: index), let drawn = _dividerRect(at: index) else { return [] }
        let extra = max(0, NSSplitView._minimumEffectiveThickness - dividerThickness) / 2
        let proposed = isVertical ? drawn.insetBy(dx: -extra, dy: 0) : drawn.insetBy(dx: 0, dy: -extra)
        var rects = [delegate?.splitView(self, effectiveRect: proposed, forDrawnRect: drawn, ofDividerAt: index) ?? proposed]
        if let additional = delegate?.splitView(self, additionalEffectiveRectOfDividerAt: index), !additional.isEmpty {
            rects.append(additional)
        }
        return rects
    }

    /// The divider whose effective rectangle holds a point in the split
    /// view's coordinates.
    func _dividerIndex(at point: NSPoint) -> Int? {
        for index in 0..<max(0, arrangedSubviews.count - 1)
        where _effectiveRects(ofDividerAt: index).contains(where: { $0.contains(point) }) {
            return index
        }
        return nil
    }

    /// The dividers moved or changed: they are drawn again, and their
    /// cursor rectangles rebuilt.
    func _dividersMoved() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    // MARK: Filling the split view

    /// Whether the panes and dividers fill the split view exactly, in order.
    var _panesTile: Bool {
        let tolerance: CGFloat = 0.01
        var offset: CGFloat = 0
        let panes = arrangedSubviews
        for pane in panes {
            let span = _span(of: pane)
            guard abs(span.start - offset) < tolerance else { return false }
            let frame = pane.frame
            let crossFits = isVertical
                ? abs(frame.minY - bounds.minY) < tolerance && abs(frame.height - bounds.height) < tolerance
                : abs(frame.minX - bounds.minX) < tolerance && abs(frame.width - bounds.width) < tolerance
            guard crossFits else { return false }
            offset += span.length + dividerThickness
        }
        return panes.isEmpty || abs(offset - dividerThickness - _axisLength) < tolerance
    }

    /// What `adjustSubviews()` does, without the notifications.
    func _fillAlongAxis() {
        let panes = arrangedSubviews
        guard !panes.isEmpty else { return }
        let thickness = dividerThickness
        let available = max(0, _axisLength - CGFloat(panes.count - 1) * thickness)
        let open = panes.indices.filter { !isSubviewCollapsed(panes[$0]) }
        var lengths = panes.indices.map { open.contains($0) ? max(0, _span(of: panes[$0]).length) : 0 }
        var delta = available - lengths.reduce(0, +)

        var candidates = open.filter { delegate?.splitView(self, shouldAdjustSizeOfSubview: panes[$0]) ?? true }
        if candidates.isEmpty { candidates = open }
        while abs(delta) > 1e-9, !candidates.isEmpty {
            let lowest = candidates.map { holdingPriorityForSubview(at: $0).rawValue }.min() ?? 0
            let group = candidates.filter { holdingPriorityForSubview(at: $0).rawValue == lowest }
            let groupLength = group.reduce(0) { $0 + lengths[$1] }
            if delta > 0 {
                // Growth goes to the group, in proportion, or evenly when
                // its panes are all empty.
                for index in group {
                    lengths[index] += groupLength > 0 ? delta * lengths[index] / groupLength : delta / CGFloat(group.count)
                }
                delta = 0
            } else if -delta <= groupLength {
                for index in group { lengths[index] += delta * lengths[index] / groupLength }
                delta = 0
            } else {
                // The group shrinks to nothing; the next priority gives the rest.
                for index in group { lengths[index] = 0 }
                delta += groupLength
                candidates.removeAll { group.contains($0) }
            }
        }

        var offset: CGFloat = 0
        for (index, pane) in panes.enumerated() {
            _place(pane, start: offset, length: lengths[index])
            offset += lengths[index] + thickness
        }
        _dividersMoved()
    }

    /// Moves a divider to a distance from the leading edge: the pane before
    /// it ends there, the pane after it starts past the divider and keeps
    /// its far edge.
    func _moveDivider(at index: Int, toOffset offset: CGFloat) {
        let panes = arrangedSubviews
        let before = _span(of: panes[index]), after = _span(of: panes[index + 1])
        let end = after.start + after.length
        let beforeLength = max(0, offset - before.start)
        let afterStart = before.start + beforeLength + dividerThickness
        _place(panes[index], start: before.start, length: beforeLength)
        _place(panes[index + 1], start: afterStart, length: max(0, end - afterStart))
        _dividersMoved()
    }

    // MARK: Announcing

    /// Runs `body` between the will-resize and did-resize notifications,
    /// which the delegate is sent first. Only the outermost of nested calls
    /// announces, so that a resize that adjusts the panes is announced once.
    /// A divider index is in the user info when one divider moved.
    func _announceResize(divider: Int?, _ body: () -> Void) {
        _resizeAnnouncementDepth += 1
        defer { _resizeAnnouncementDepth -= 1 }
        let announces = _resizeAnnouncementDepth == 1
        let userInfo: [AnyHashable: Any]? = divider.map { ["NSSplitViewDividerIndex": $0] }
        if announces {
            let will = Notification(name: NSSplitView.willResizeSubviewsNotification, object: self, userInfo: userInfo)
            delegate?.splitViewWillResizeSubviews(will)
            NotificationCenter.default.post(will)
        }
        body()
        if announces {
            let did = Notification(name: NSSplitView.didResizeSubviewsNotification, object: self, userInfo: userInfo)
            delegate?.splitViewDidResizeSubviews(did)
            NotificationCenter.default.post(did)
        }
    }

    // MARK: The user's drags

    /// The user dragged a divider to `proposed`. The delegate constrains
    /// the position; dragged past its minimum or maximum by more than half
    /// the way to the pane's edge, a pane the delegate lets collapse
    /// collapses (is hidden). A collapsed pane beside the divider opens
    /// again when the divider moves away from it.
    func _userMovesDivider(at index: Int, to proposed: CGFloat) {
        let panes = arrangedSubviews
        guard index >= 0, index < panes.count - 1 else { return }
        let before = panes[index], after = panes[index + 1]
        let minPossible = minPossiblePositionOfDivider(at: index)
        let maxPossible = maxPossiblePositionOfDivider(at: index)
        let lowerPosition = delegate?.splitView(self, constrainMinCoordinate: minPossible, ofSubviewAt: index) ?? minPossible
        let upperPosition = delegate?.splitView(self, constrainMaxCoordinate: maxPossible, ofSubviewAt: index) ?? maxPossible
        let constrained = delegate?.splitView(self, constrainSplitPosition: proposed, ofSubviewAt: index) ?? proposed

        // Worked in distances from the leading edge, which grow toward the
        // pane after the divider.
        let floor = _offset(ofPosition: minPossible), ceiling = _offset(ofPosition: maxPossible)
        let lower = max(floor, _offset(ofPosition: lowerPosition)), upper = min(ceiling, _offset(ofPosition: upperPosition))
        var offset = _offset(ofPosition: constrained)
        var collapsing: NSView?
        if offset < lower {
            let farEnough = (lower > floor) && (offset < (floor + lower) / 2)
            if farEnough, delegate?.splitView(self, canCollapseSubview: before) == true {
                offset = floor
                collapsing = before
            } else {
                offset = lower
            }
        } else if offset > upper {
            let farEnough = (upper < ceiling) && (offset > (ceiling + upper) / 2)
            if farEnough, delegate?.splitView(self, canCollapseSubview: after) == true {
                offset = ceiling
                collapsing = after
            } else {
                offset = upper
            }
        }
        offset = min(max(offset, floor), ceiling)
        _announceResize(divider: index) {
            for pane in [before, after] where pane !== collapsing && isSubviewCollapsed(pane) { pane.isHidden = false }
            collapsing?.isHidden = true
            _moveDivider(at: index, toOffset: offset)
        }
    }

    /// A double click on a divider collapses the pane on either side of it
    /// that the delegate lets collapse, asking for the pane before first.
    func _collapseOnDoubleClick(dividerAt index: Int) {
        let panes = arrangedSubviews
        guard let delegate, index >= 0, index < panes.count - 1 else { return }
        for (pane, toStart) in [(panes[index], true), (panes[index + 1], false)]
        where !isSubviewCollapsed(pane) && delegate.splitView(self, canCollapseSubview: pane)
            && delegate.splitView(self, shouldCollapseSubview: pane, forDoubleClickOnDividerAt: index) {
            let target = toStart ? minPossiblePositionOfDivider(at: index) : maxPossiblePositionOfDivider(at: index)
            _announceResize(divider: index) {
                pane.isHidden = true
                _moveDivider(at: index, toOffset: _offset(ofPosition: target))
            }
            return
        }
    }
}
