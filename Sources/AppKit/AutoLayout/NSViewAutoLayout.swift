import Foundation

/// What Auto Layout keeps for each view.
struct _NSViewLayoutState {
    /// Whether `updateConstraints()` is to be called in the next pass.
    /// A new view's constraints have never been updated.
    var needsUpdateConstraints = true
    var guides: [NSLayoutGuide] = []
    /// The intrinsic content size the engine works with. It is read again
    /// after `invalidateIntrinsicContentSize()` and `updateConstraints()`.
    var intrinsicSize: NSSize?
    /// The engine of the tree this view is the root of.
    var engine: _NSLayoutEngine?
}

// The passes of Auto Layout, which `NSView`'s layout members call.
//
// A layout pass (the window's display pass calls `layoutSubtreeIfNeeded()`
// on its frame view) has three steps, in AppKit's order:
//
// 1. Update constraints: `updateConstraints()` of every view that needs it,
//    subviews before their superview, over the whole tree.
// 2. Solve: the tree's engine takes in what changed, and the superviews of
//    views the solution moves are marked as needing layout.
// 3. Lay out: `layout()` of each view that needs it, superviews before their
//    subviews. `NSView.layout()` sets its subviews' frames from the solution.
extension NSView {
    /// The view at the top of this view's tree.
    var _layoutRoot: NSView {
        var view = self
        while let parent = view._superview { view = parent }
        return view
    }

    func _layoutSubtreeIfNeeded() {
        let root = _layoutRoot
        root._updateConstraintsForSubtreeIfNeeded()
        _NSLayoutEngine.prepare(root: root)
        _layoutTopDown()
    }

    private func _layoutTopDown() {
        if needsLayout {
            _viewController?.viewWillLayout()
            layout()
            _viewController?.viewDidLayout()
        }
        for view in _subviews { view._layoutTopDown() }
    }

    /// Calls `updateConstraints()` on the views of this subtree that need
    /// it, subviews first. A view that asks again while the pass runs is
    /// updated again; after ten rounds the rest waits for the next pass.
    func _updateConstraintsForSubtreeIfNeeded() {
        for _ in 0..<10 {
            var updated = false
            _updateConstraintsBottomUp(&updated)
            if !updated { return }
        }
    }

    private func _updateConstraintsBottomUp(_ updated: inout Bool) {
        for view in _subviews { view._updateConstraintsBottomUp(&updated) }
        guard _autoLayout.needsUpdateConstraints else { return }
        _autoLayout.needsUpdateConstraints = false
        updated = true
        updateConstraints()
        _viewController?.updateViewConstraints()
    }

    /// What `NSView.layout()` does: sets the frames of the subviews that Auto
    /// Layout places, and of the view's layout guides.
    func _layoutSubviewsFromEngine() {
        _NSLayoutEngine.engine(for: self)?.applyFrames(toSubviewsOf: self)
    }

    func _fittingSize() -> NSSize {
        _updateConstraintsForSubtreeIfNeeded()
        return _NSLayoutEngine.fittingSize(of: self)
    }

    /// Deactivates the constraints held by `oldSuperview` and its ancestors
    /// that name this view or anything inside it, as AppKit does when a view
    /// leaves its superview.
    ///
    /// `removeFromSuperview()` and moving a view to another superview do not
    /// call this yet: they are outside the layout functions this work
    /// package may change. Until they do, the engine deactivates such
    /// constraints at the tree's next layout, which differs only for a view
    /// put back before then.
    func _deactivateConstraintsLeaving(_ oldSuperview: NSView) {
        var ancestor: NSView? = oldSuperview
        while let host = ancestor {
            for constraint in host.constraints {
                let names = [constraint.firstItem, constraint.secondItem].contains { item in
                    _NSLayoutEngine.view(of: item)?.isDescendant(of: self) ?? false
                }
                if names { constraint.isActive = false }
            }
            ancestor = host._superview
        }
    }

    func _addLayoutGuide(_ guide: NSLayoutGuide) {
        guard guide._owningView !== self else { return }
        guide._owningView?._removeLayoutGuide(guide)
        _autoLayout.guides.append(guide)
        guide._owningView = self
        needsLayout = true
    }

    func _removeLayoutGuide(_ guide: NSLayoutGuide) {
        guard guide._owningView === self else { return }
        _autoLayout.guides.removeAll { $0 === guide }
        guide._owningView = nil
        needsLayout = true
    }
}
