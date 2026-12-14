import WSUPlatform

// How a clip view shows its document view through the platform's scroll
// element, and follows the user's scrolling.
//
// The scroll element is the clip view's hosted element: AppKit keeps it in
// the clip view's element, as large as the clip view. Its content is the
// document view's element, which the clip view places in it at the
// document's size (`_elementIsPlacedByHost`). The element's offset is the
// distance from the document's top-left corner to the visible area's, and
// the clip view's bounds origin is kept to match it either way: the user
// scrolls and the bounds follow, with the notifications AppKit posts; the
// application moves the bounds and the element follows. When the clip
// view's frame or the document's changes, the bounds are moved back inside
// the document, as AppKit's clip view does.

extension NSClipView {
    /// A text view that shows the platform's editor scrolls its text in it
    /// (`NSTextView._isScrollViewDocument`).
    var _documentScrollsItself: Bool { (documentView as? NSTextView)?._isScrollViewDocument ?? false }

    /// The scroll element holds the document view's element, unless the
    /// document is a text view that shows the platform's editor. That is
    /// settled before the view enters the window, since a text view
    /// decides then whether to draw its text or show an editor
    /// (`NSTextView._elementDidAttach`).
    func _adoptDocumentView(_ view: NSView) {
        // Moving to a new superview forgets a host's placement.
        if let old = view.superview, old !== self { view.removeFromSuperview() }
        _placeDocument(view, inScrollElement: !((view as? NSTextView)?._showsEditor ?? false))
        addSubview(view)
        _syncScrollElement()
        _fitTextDocument()
        _keepBoundsInDocument()
        _pushOffset()
    }

    private func _placeDocument(_ view: NSView, inScrollElement: Bool) {
        view._elementIsPlacedByHost = inScrollElement
        view._platformElementDidChange = inScrollElement ? { [weak self] in
            MainActor.assumeIsolated { self?._placeDocumentElement() }
        } : nil
    }

    func _releaseDocumentView(_ view: NSView) {
        if view._elementIsPlacedByHost { view._platformElementDidChange = nil }
        view.removeFromSuperview()
        _syncScrollElement()
    }

    /// The text view document started or stopped being one that shows the
    /// platform's editor: it moves between the scroll element and the clip
    /// view's own element, with new elements in its new place.
    func _textDocumentEditingDidChange() {
        guard let text = documentView as? NSTextView else { return }
        let inScrollElement = !text._showsEditor
        guard text._elementIsPlacedByHost != inScrollElement else { return }
        let attached = text._element != nil
        if attached { text._detachSubtreeFromPlatform() }
        _placeDocument(text, inScrollElement: inScrollElement)
        _syncScrollElement()
        if attached { text._attachSubtreeToPlatform() }
        _fitTextDocument()
        _keepBoundsInDocument()
        _pushOffset()
    }

    /// Makes or releases the scroll element as the clip view's element and
    /// document view call for one, and shows the scroll bars the scroll
    /// view asks for.
    func _syncScrollElement() {
        // A text view's editor scrolls itself, with its own scroll bars.
        (documentView as? NSTextView)?._pushEditorState()
        let wanted = _element != nil && documentView != nil && !_documentScrollsItself
        if wanted, _scrollElement == nil {
            let scroll = Platform.current.makeScroll()
            scroll.setAxes(horizontal: true, vertical: true)
            scroll.offsetChanged = { [weak self] offset in self?._platformOffsetChanged(offset) }
            scroll.interactionChanged = { [weak self] active in self?._platformInteractionChanged(active) }
            _scrollElement = scroll
            _hostedElement = scroll
        } else if !wanted {
            _releaseScrollElement()
        }
        guard let scroll = _scrollElement else { return }
        // Each axis shows its scroller as the scroll view asks. A hidden
        // scroller does not stop scrolling, as in AppKit, where a document
        // larger than the clip view scrolls with or without one.
        let horizontal = enclosingScrollView?.hasHorizontalScroller ?? false
        let vertical = enclosingScrollView?.hasVerticalScroller ?? false
        if scroll.showsHorizontalIndicator != horizontal { scroll.showsHorizontalIndicator = horizontal }
        if scroll.showsVerticalIndicator != vertical { scroll.showsVerticalIndicator = vertical }
        _placeDocumentElement()
    }

    func _releaseScrollElement() {
        guard let scroll = _scrollElement else { return }
        scroll.offsetChanged = nil
        scroll.interactionChanged = nil
        _scrollElement = nil
        if _hostedElement === scroll { _hostedElement = nil }
    }

    /// Puts the document view's element in the scroll element, at the
    /// document's size.
    func _placeDocumentElement() {
        guard let scroll = _scrollElement, let document = documentView, document._elementIsPlacedByHost,
              let element = document._element else { return }
        scroll.insertChild(element, at: 0)
        let frame = CGRect(origin: .zero, size: document.frame.size)
        if element.frame != frame { element.frame = frame }
        _pushOffset()
    }

    // MARK: Offset and bounds

    /// The element's offset for bounds of the clip view: from the
    /// document's top-left corner to the bounds'.
    func _offset(forBounds bounds: NSRect) -> CGPoint {
        guard let document = documentView?.frame else { return .zero }
        let y = isFlipped ? bounds.minY - document.minY : document.maxY - bounds.maxY
        return CGPoint(x: bounds.minX - document.minX, y: y)
    }

    /// The bounds origin that shows the document at an offset.
    func _boundsOrigin(forOffset offset: CGPoint) -> NSPoint {
        guard let document = documentView?.frame else { return bounds.origin }
        let y = isFlipped ? document.minY + offset.y : document.maxY - offset.y - bounds.height
        return NSPoint(x: document.minX + offset.x, y: y)
    }

    /// Moves the element's offset to the bounds.
    func _pushOffset() {
        guard let scroll = _scrollElement, !_syncingOffset else { return }
        let offset = _offset(forBounds: bounds)
        guard scroll.offset != offset else { return }
        _syncingOffset = true
        scroll.setOffset(offset, animated: false)
        _syncingOffset = false
    }

    func _boundsDidChange() {
        _pushOffset()
        documentView?._clipViewGeometryDidChange()
    }

    /// The document view's frame changed (NSView's frame setter calls this).
    func _documentFrameDidChange() {
        guard let document = documentView else { return }
        viewFrameChanged(Notification(name: NSView.frameDidChangeNotification, object: document))
    }

    /// Moves the bounds back inside the document if a change of either
    /// frame left them showing past its edges, with `constrainBoundsRect`
    /// as `scroll(to:)` uses it, and has the scroll view show the result.
    /// Moving the bounds posts the bounds-change notification.
    func _keepBoundsInDocument() {
        guard documentView != nil else { return }
        let origin = constrainBoundsRect(bounds).origin
        if origin != bounds.origin { setBoundsOrigin(origin) }
        if let scrollView = enclosingScrollView, scrollView.contentView === self {
            scrollView.reflectScrolledClipView(self)
        }
    }

    /// The user scrolled: the bounds follow, which posts the bounds-change
    /// notification, and while the user is scrolling the scroll view says
    /// it scrolled live.
    func _platformOffsetChanged(_ offset: CGPoint) {
        guard !_syncingOffset else { return }
        _syncingOffset = true
        setBoundsOrigin(_boundsOrigin(forOffset: offset))
        _syncingOffset = false
        if _isLiveScrolling, let scrollView = enclosingScrollView {
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scrollView)
        }
    }

    func _platformInteractionChanged(_ active: Bool) {
        guard active != _isLiveScrolling else { return }
        _isLiveScrolling = active
        guard let scrollView = enclosingScrollView else { return }
        let name = active ? NSScrollView.willStartLiveScrollNotification : NSScrollView.didEndLiveScrollNotification
        NotificationCenter.default.post(name: name, object: scrollView)
    }

    // MARK: A text document

    /// A text view document that shows the platform's editor is kept
    /// exactly as large as the clip view, at the visible area: its editor
    /// scrolls the text inside it. On each axis it resizes on, its least
    /// size is the clip view's (see `NSTextView._isScrollViewDocument`).
    func _fitTextDocument() {
        guard let text = documentView as? NSTextView, text._isScrollViewDocument else { return }
        let frame = NSRect(origin: bounds.origin, size: bounds.size)
        let least = NSSize(width: text.isHorizontallyResizable ? bounds.width : text.minSize.width,
                           height: text.isVerticallyResizable ? bounds.height : text.minSize.height)
        if text.minSize != least { text.minSize = least }
        if text.frame != frame { text.frame = frame }
    }
}

extension NSView {
    /// What `scroll(_:)` does: scrolls the nearest enclosing clip view so
    /// that a point of this view is at its bounds origin, within the
    /// document.
    func _scrollEnclosingClipView(to point: NSPoint) {
        var ancestor = superview
        while let view = ancestor {
            if let clip = view as? NSClipView {
                clip.scroll(to: clip.convert(point, from: self))
                clip.enclosingScrollView?.reflectScrolledClipView(clip)
                return
            }
            ancestor = view.superview
        }
    }
}
