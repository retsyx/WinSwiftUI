import WSUPlatform

// How a view is shown: the platform elements it owns while it is in a window.
//
// A view's container element holds, back to front:
//
//   1. the shadow of the view's layer, when it has one (Runtime/LayerTree.swift);
//   2. a swap chain, when the view's layer is a CAMetalLayer;
//   3. a canvas, while `draw(_:)` or the layer's decoration records anything:
//      over the whole element, or a part of it for a view too large to
//      draw whole (see "Drawing a part" below);
//   4. the sublayer host, while the layer has sublayers or a shape to draw
//      (Runtime/LayerTree.swift);
//   5. the hosted element, when a host (SwiftUI) gave the view one;
//   6. the subviews' elements, in the subviews' order.
//
// Elements are made when a view enters a window and released when it leaves;
// a view in no window has them only while it is rendered into a bitmap
// (`_withElementsInNoWindow`).
// Everything a view pushes to its element goes through the `_sync…` methods
// here, each of which reads the view's current state, so they can be called
// at any time and in any order.

extension NSView {
    // MARK: Entering and leaving a window

    /// Gives the view and its descendants their elements, parents first.
    /// The view's superview must have its element already.
    func _attachSubtreeToPlatform() {
        guard _window != nil, let parent = _superview, parent._element != nil else { return }
        _makeSubtreeElements()
    }

    /// Gives the view and its descendants their elements: in the superview's,
    /// if it has one.
    private func _makeSubtreeElements() {
        guard _element == nil, _ownsPlatformElement else { return }
        let element = Platform.current.makeContainer()
        _element = element
        _syncElementFrame()
        _syncElementAppearance()
        _syncElementIdentifier()
        element.tooltip = toolTip
        _syncDropTarget()
        _syncContextMenu()
        if _layer != nil { _attachLayer() }
        _syncHostedElement()
        _elementDidAttach()
        _superview?._insertElement(ofSubview: self)
        _needsDisplay = true
        _trackingAreasNeedUpdate = true
        _window?._cursorRectsAreValid = false
        _window?.viewsNeedDisplay = true
        for view in _subviews { view._makeSubtreeElements() }
        _platformElementDidChange?()
    }

    /// Calls `body` with the view and its descendants, which are in no
    /// window, having elements, for the platform to render. They are taken
    /// back afterwards: a view that enters a window later starts as ever.
    func _withElementsInNoWindow(_ body: () -> Void) {
        guard _window == nil, _element == nil else { return body() }
        _makeSubtreeElements()
        // At the element's own origin, whatever it is in.
        _element?.frame = CGRect(origin: .zero, size: _frame.size)
        // A host places the elements of the views it shows when it lays out.
        layoutSubtreeIfNeeded()
        body()
        _detachSubtreeFromPlatform()
    }

    /// Releases the elements of the view and its descendants, children first.
    func _detachSubtreeFromPlatform() {
        guard let element = _element else { return }
        for view in _subviews { view._detachSubtreeFromPlatform() }
        _elementWillDetach()
        _hostedElement?.removeFromParent()
        _canvas?.removeFromParent()
        _canvas = nil
        _canvasPart = nil
        _detachSwapChain()
        _layerElements?.removeAll()
        _layerElements = nil
        // Wherever the element is: in the superview's, or where a host put it.
        element.removeFromParent()
        element.dropHandlers = nil
        _element = nil
        _committedLayerState = nil
        _layerDecoration = []
        _recordedDrawing = []
        for area in trackingAreas { area._isInside = area.options.contains(.assumeInside) }
        _window?._cursorRectsAreValid = false
        _platformElementDidChange?()
    }

    /// Makes a platform window's root element this view's. For the frame
    /// view, whose element is not its own to make.
    func _adoptRootElement(_ root: any PlatformElement) {
        _element = root
        for view in _subviews {
            if view._element == nil {
                view._attachSubtreeToPlatform()
            } else {
                _insertElement(ofSubview: view)
                view._syncElementFrame()
            }
        }
        // Its own drawing, the window's background, goes into the new root.
        _needsDisplay = true
        _window?.viewsNeedDisplay = true
    }

    /// Lets go of a root element whose window is gone. The subviews keep
    /// their elements, out of any tree, for the next platform window.
    func _releaseRootElement() {
        for view in _subviews { view._element?.removeFromParent() }
        _canvas?.removeFromParent()
        _canvas = nil
        _canvasPart = nil
        _element = nil
    }

    // MARK: Order

    // Where each of the view's own elements goes among its element's
    // children, given which of them it has now.

    private var _swapChainIndex: Int { _layerElements?.shadow != nil ? 1 : 0 }
    private var _canvasIndex: Int { _swapChainIndex + (_swapChain != nil ? 1 : 0) }
    private var _sublayerHostIndex: Int { _canvasIndex + (_canvas != nil ? 1 : 0) }
    private var _hostedElementIndex: Int { _sublayerHostIndex + (_layerElements?.host != nil ? 1 : 0) }

    /// How many of the element's children are the view's own and come
    /// before its subviews' elements.
    private var _ownElementCount: Int { _hostedElementIndex + (_hostedElement != nil ? 1 : 0) }

    /// Puts a subview's element where the subview is among the subviews.
    /// A subview without an element, or whose element its host places, is
    /// left alone and not counted.
    func _insertElement(ofSubview subview: NSView) {
        guard let element = _element, let child = subview._element, !subview._elementIsPlacedByHost,
              let index = _subviews.firstIndex(where: { $0 === subview }) else { return }
        let before = _subviews[..<index].filter { $0._element != nil && !$0._elementIsPlacedByHost }.count
        element.insertChild(child, at: _ownElementCount + before)
    }

    /// Makes the order of the subviews' elements the order of the subviews.
    func _syncSubviewElementOrder() {
        guard _element != nil else { return }
        for view in _subviews { _insertElement(ofSubview: view) }
    }

    /// The view has a new superview in the same window.
    func _moveElementToSuperview() {
        guard _window != nil, let parent = _superview else { return }
        if _element == nil {
            _attachSubtreeToPlatform()
        } else if parent._element == nil {
            _detachSubtreeFromPlatform()
        } else {
            parent._insertElement(ofSubview: self)
            _syncElementFrame()
        }
    }

    // MARK: Geometry

    /// Pushes the view's frame to its element, and the element's size to
    /// the canvas, swap chain and hosted element that fill it. A canvas
    /// that covers a part keeps its frame until the view draws again.
    func _syncElementFrame() {
        guard let element = _element, !(self is _NSWindowFrameView) else { return }
        if _elementIsPlacedByHost {
            // The host owns the position; the size stays the frame's.
            let sized = CGRect(origin: element.frame.origin, size: _frame.size)
            if element.frame != sized { element.frame = sized }
        } else if let parent = _superview {
            let placement = _NSGeometry.placement(ofSubviewFrame: _frame, in: parent._elementSpace)
            if element.frame != placement.frame { element.frame = placement.frame }
            if element.transform != placement.transform { element.transform = placement.transform }
        }
        let fill = CGRect(origin: .zero, size: _frame.size)
        if let canvas = _canvas, _canvasPart == nil, canvas.frame != fill { canvas.frame = fill }
        if let swapChain = _swapChain, swapChain.frame != fill { swapChain.frame = fill }
        _syncHostedElementFrame()
    }

    /// Places every subview's element again. A subview's element is
    /// measured from this view's top edge, so this follows any change to
    /// this view's size or bounds.
    func _syncSubviewElementFrames() {
        guard _element != nil else { return }
        for view in _subviews { view._syncElementFrame() }
        _syncHostedElementFrame()
    }

    /// The view's frame or bounds changed.
    func _geometryDidChange() {
        if let layer = _layer, layer.bounds.size != _bounds.size {
            // AppKit keeps a backing layer the size of its view.
            layer.bounds = CGRect(origin: layer.bounds.origin, size: _bounds.size)
        }
        guard let window = _window else { return }
        _trackingAreasNeedUpdate = true
        window._cursorRectsAreValid = false
        window._scheduleDisplayPass()
    }

    // MARK: The hosted element

    /// Keeps the hosted element in the view's element, behind the subviews
    /// and in front of the canvas and the sublayers.
    func _syncHostedElement() {
        guard let element = _element, let hosted = _hostedElement else { return }
        element.insertChild(hosted, at: _hostedElementIndex)
        _syncHostedElementFrame()
    }

    private func _syncHostedElementFrame() {
        guard _element != nil, let hosted = _hostedElement else { return }
        // Placed as a subview whose frame is the bounds would be.
        let own = _NSGeometry.ViewSpace(bounds: _bounds, elementSize: _frame.size, isFlipped: isFlipped)
        let placement = _NSGeometry.placement(ofSubviewFrame: _bounds, in: own)
        if hosted.frame != placement.frame { hosted.frame = placement.frame }
        if hosted.transform != placement.transform { hosted.transform = placement.transform }
    }

    // MARK: Appearance

    /// Pushes whether the view is hidden and how opaque it is. The layer's
    /// own hidden state and opacity combine with the view's.
    func _syncElementAppearance() {
        guard let element = _element, !(self is _NSWindowFrameView) else { return }
        let hidden = isHidden || (_layer?.isHidden ?? false)
        let opacity = Double(alphaValue) * Double(_layer?.opacity ?? 1)
        if element.isHidden != hidden { element.isHidden = hidden }
        if element.opacity != opacity { element.opacity = opacity }
    }

    /// The view's identifier is its element's accessibility identifier,
    /// which is also how a UI test finds the element.
    func _syncElementIdentifier() {
        guard let element = _element, !(self is _NSWindowFrameView) else { return }
        let identifier = _accessibility.identifier ?? self.identifier?.rawValue
        if element.accessibility.identifier != identifier { element.accessibility.identifier = identifier }
        _syncElementAccessibility()
    }

    /// What a view that presents itself to assistive technology says about
    /// itself, pushed to its element: its role, label, value and help, and
    /// whether it is hidden. A view does so when it is an accessibility
    /// element or was given a role or a label. The accessor methods are
    /// read, so that a subclass's overrides count. A view that shows a
    /// platform control (its hosted element) leaves accessibility to that
    /// control, which has its own; its container stays silent, so that
    /// assistive technology does not find the control twice.
    func _syncElementAccessibility() {
        guard let element = _element, !(self is _NSWindowFrameView), _hostedElement == nil else { return }
        guard isAccessibilityElement() || _accessibility.role != nil || _accessibility.label != nil else { return }
        var wanted = element.accessibility
        wanted.role = _NSAccessibilityRoles.platformRole(accessibilityRole())
        wanted.label = accessibilityLabel() ?? accessibilityTitle()
        wanted.hint = accessibilityHelp()
        switch accessibilityValue() {
        case let string as String: wanted.value = string
        case let number as NSNumber: wanted.value = number.stringValue
        case nil: wanted.value = nil
        case let other?: wanted.value = String(describing: other)
        }
        wanted.isHidden = isAccessibilityHidden()
        if element.accessibility != wanted { element.accessibility = wanted }
    }

    // MARK: Layers

    /// The view was given another layer, or none.
    func _layerDidChange(from old: CALayer?) {
        _detachSwapChain()
        _layerElements?.removeAll()
        _layerElements = nil
        _committedLayerState = nil
        _layerDecoration = []
        if let layer = _layer {
            layer.bounds = CGRect(origin: layer.bounds.origin, size: _bounds.size)
            if let window = _window { layer.contentsScale = window.backingScaleFactor }
        }
        guard let element = _element else { return }
        if _layer != nil {
            _attachLayer()
        } else {
            element.clip = nil
            element.background = .clear
            _syncElementAppearance()
            _commitCanvas()
        }
    }

    /// Connects the layer of a view that has its element: a Metal layer gets
    /// a swap-chain element to show its drawables in, and every layer is
    /// read at each commit from now on.
    ///
    /// The element only shows: the layer makes the swap chain, on the Metal
    /// device, and hands it over (`CAMetalLayer._attach(to:)`). Out of a
    /// window the layer renders into textures of its own, so an app's render
    /// loop need not know whether its view is on screen.
    private func _attachLayer() {
        guard let element = _element, let layer = _layer else { return }
        if let window = _window {
            window._registerLayerBackedView(self)
            layer.contentsScale = window.backingScaleFactor
        }
        if let metalLayer = layer as? CAMetalLayer, _window != nil {
            let swapChain = Platform.current.makeSwapChain()
            swapChain.frame = CGRect(origin: .zero, size: _frame.size)
            element.insertChild(swapChain, at: _swapChainIndex)
            _swapChain = swapChain
            _attachedMetalLayer = metalLayer
            metalLayer._attach(to: swapChain)
        }
        _syncLayerToElement()
    }

    private func _detachSwapChain() {
        guard let swapChain = _swapChain else { return }
        // The layer first, so that it stops presenting to a swap chain the
        // element no longer shows and goes back to its own textures.
        _attachedMetalLayer?._attach(to: nil)
        _attachedMetalLayer = nil
        swapChain.removeFromParent()
        _swapChain = nil
    }

    /// Pushes the layer's appearance to the element if it or anything in its
    /// tree changed since the last time. A plain background is the element's
    /// own background. A rounded background, the contents and a border are
    /// drawn on the canvas, under the view's drawing, because an element's
    /// background is a rectangle; so is any background when the layer casts
    /// a shadow, which must be behind it. Clipping to the bounds is the
    /// element's clip. The sublayers go to the sublayer host
    /// (Runtime/LayerTree.swift).
    func _syncLayerToElement() {
        guard let element = _element, let layer = _layer else { return }
        let state = _NSLayerState(layer, size: _frame.size, reach: _window?.frame.size ?? .zero)
        let previous = _committedLayerState
        guard state != previous else { return }
        _committedLayerState = state
        _syncElementAppearance()
        let rect = CGRect(origin: .zero, size: state.size)
        let radius = CGSize(width: state.cornerRadius, height: state.cornerRadius)
        if state.masksToBounds {
            element.clip = state.cornerRadius > 0
                ? PlatformPath([.roundedRect(rect, cornerSize: radius, continuous: false)]) : .rect(rect)
        } else {
            element.clip = nil
        }
        let elements = _layerElements ?? _NSLayerElements()
        _layerElements = elements
        let painter = _NSLayerPainter(images: elements.images)
        let place = _NSLayerPlace.root(layer, elementSize: state.size)
        let contents = painter.contents(of: layer, at: place, alpha: nil).commands
        let castsShadow = _NSLayerPainter.shadow(of: layer, at: place) != nil
        let hasBorder = state.borderWidth > 0 && state.borderColor.alpha > 0
        if state.cornerRadius <= 0 && !hasBorder && !castsShadow {
            element.background = state.background
            _layerDecoration = contents
        } else {
            element.background = .clear
            var commands: [DrawCommand] = []
            if state.background.alpha > 0 {
                commands.append(.fill(PlatformPath([.roundedRect(rect, cornerSize: radius, continuous: false)]),
                                      .color(state.background), usesEvenOddRule: false))
            }
            commands += contents
            if hasBorder {
                // Core Animation draws the border inside the bounds.
                let inset = state.borderWidth / 2
                let inner = max(0, state.cornerRadius - inset)
                commands.append(.stroke(
                    PlatformPath([.roundedRect(rect.insetBy(dx: inset, dy: inset),
                                               cornerSize: CGSize(width: inner, height: inner), continuous: false)]),
                    .color(state.borderColor), StrokeStyle(lineWidth: Double(state.borderWidth))))
            }
            _layerDecoration = commands
        }
        elements.showSublayers(painter.sublayerItems(of: layer, at: place), in: element, at: _sublayerHostIndex,
                               size: state.size, limit: state.limit)
        elements.silhouette = castsShadow ? painter.sublayerSilhouette(of: layer, at: place) : _NSLayerDrawing()
        elements.images.endPass()
        // When only the sublayers changed, the canvas shows what it did; the
        // layer's shadow, which they cast too, is drawn again.
        if let previous, state.showsTheSameCanvas(as: previous), !castsShadow { return }
        _commitCanvas()
    }

    /// Casts the shadow of the view's layer, behind everything the view
    /// shows, from the canvas's `commands`, in the element's coordinates and
    /// drawing in `extent`, and the sublayers: or, with a shadow path, from
    /// the path. The subviews cast none of it.
    private func _syncLayerShadow(canvasCommands commands: [DrawCommand], extent: CGRect) {
        guard let element = _element, let elements = _layerElements else { return }
        guard let layer = _layer, !(self is _NSWindowFrameView), let state = _committedLayerState else {
            elements.removeShadow()
            return
        }
        let place = _NSLayerPlace.root(layer, elementSize: state.size)
        guard let shadow = _NSLayerPainter.shadow(of: layer, at: place) else {
            elements.removeShadow()
            return
        }
        let caster: _NSShadowCaster?
        if let path = layer.shadowPath {
            caster = path.isEmpty ? nil : .path(_NSLayerPainter.platformPath(path, transform: place.transform))
        } else {
            var drawing = _NSLayerDrawing(commands: commands, extent: commands.isEmpty ? .null : extent)
            drawing.append(elements.silhouette)
            caster = drawing.isEmpty ? nil : .drawing(drawing)
        }
        // Nothing drawn casts no shadow.
        elements.showShadow(shadow, caster: caster, in: element, at: 0, size: state.size, limit: state.limit)
    }

    // MARK: Display

    func _setNeedsDisplayInSubtree() {
        _subtree { $0._needsDisplay = true }
        _window?.viewsNeedDisplay = true
    }

    /// Draws this view if it needs display, then its subviews likewise. A
    /// hidden view is skipped with everything in it, and keeps its need.
    func _displayIfNeededInSubtree() {
        guard !isHidden else { return }
        if _needsDisplay {
            _needsDisplay = false
            if _element != nil { _drawIntoCanvas() }
        }
        for view in _subviews { view._displayIfNeededInSubtree() }
    }

    /// Calls `draw(_:)` with a recording graphics context current, and shows
    /// what it recorded: for the whole view, or for `part` of its element
    /// (`_canvasPartToShow(around:)`).
    func _drawIntoCanvas(part: CGRect? = nil) {
        let part = part ?? _canvasPartToShow()
        _canvasPart = part
        if part != nil { _window?._notePartlyDrawnView(self) }
        let dirty = part.map { _NSGeometry.viewRect(of: $0, in: _elementSpace).intersection(_bounds) } ?? _bounds
        let recorder = _NSDrawingRecorder()
        // System colours resolve against the view's appearance while it draws.
        if dirty.width > 0, dirty.height > 0 { effectiveAppearance.performAsCurrentDrawingAppearance {
            if wantsUpdateLayer, layer != nil {
                updateLayer()
            } else {
                let context = NSGraphicsContext(_recorder: recorder, flipped: isFlipped, viewBounds: dirty,
                                                backingScale: _window?.backingScaleFactor ?? 1)
                NSGraphicsContext._withCurrent(context) { draw(dirty) }
                // What went into the view's Core Graphics context, over what
                // was recorded before it, with every state the drawing left
                // saved closed first.
                _ = recorder.finish()
                context._recordViewBitmap()
            }
        } }
        _recordedDrawing = recorder.finish()
        _syncLayerToElement()
        _commitCanvas()
    }

    /// Gives the canvas the layer's decoration and the recorded drawing, or
    /// removes the canvas when there is neither; and the layer's shadow what
    /// the canvas now shows.
    func _commitCanvas() {
        guard let element = _element else { return }
        // The element's space: for the frame view, the content area.
        let space = _elementSpace
        var commands = _layerDecoration
        if !_recordedDrawing.isEmpty {
            // The drawing is in the view's coordinates; the canvas is the
            // element's, top-left origin.
            let transform = _NSGeometry.drawingTransform(for: space)
            if transform.isIdentity {
                commands += _recordedDrawing
            } else {
                commands += [.saveState, .concatenate(transform)] + _recordedDrawing + [.restoreState]
            }
        }
        if _canvasPart == nil, !commands.isEmpty, let part = _canvasPartToShow() {
            // Too large to show whole, with nothing drawn for a part yet: a
            // layer's decoration before the first drawing, or a drawing made
            // before the view grew, which draws again.
            _canvasPart = part
            _window?._notePartlyDrawnView(self)
        }
        let frame = _canvasPart ?? CGRect(origin: .zero, size: space.elementSize)
        if let part = _canvasPart, !commands.isEmpty {
            // AppKit clips drawing to the rectangle it asked for.
            commands = [.saveState, .clip(.rect(part), usesEvenOddRule: false)] + commands + [.restoreState]
        }
        let drawn = commands
        defer { _syncLayerShadow(canvasCommands: drawn, extent: frame) }
        if commands.isEmpty {
            _canvas?.removeFromParent()
            _canvas = nil
            return
        }
        let canvas: any PlatformCanvasElement
        if let existing = _canvas {
            canvas = existing
            if canvas.frame != frame { canvas.frame = frame }
        } else {
            canvas = Platform.current.makeCanvas()
            canvas.frame = frame
            element.insertChild(canvas, at: _canvasIndex)
            _canvas = canvas
        }
        // The canvas draws from its top-left corner, the part's.
        if frame.origin != .zero {
            let shift = PlatformTransform(a: 1, b: 0, c: 0, d: 1, tx: -Double(frame.minX), ty: -Double(frame.minY))
            commands = [.saveState, .concatenate(shift)] + commands + [.restoreState]
        }
        canvas.draw(commands, size: frame.size)
    }

    // MARK: Drawing a part

    // A canvas is drawn into a surface of its own size in device pixels, and
    // the graphics device draws nothing larger than its largest bitmap. A
    // view larger than `_canvasPixelBudget` on either axis, a long document
    // in a scroll view, draws only a part of itself on that axis, as AppKit's
    // views draw only what needs drawing: around what is visible of it, and
    // again when what is visible leaves the part it drew. A view within the
    // budget draws whole, once, and scrolling never draws it again.

    /// The most device pixels a canvas spans on either axis. Direct2D draws
    /// no bitmap larger than its device allows, 16384 pixels on Direct3D 11
    /// hardware and on WARP; half of that stays clear of it with room to
    /// spare, and still holds many screens of a long document.
    static let _canvasPixelBudget: CGFloat = 8192

    /// The part of the element the canvas is to show, from the element's
    /// top-left corner: nil for all of it, when the element is within the
    /// budget at the window's backing scale.
    ///
    /// On each axis on which it is larger, the part is what is visible of the
    /// view (`visibleRect`, which the clip views above cut), or `area` when
    /// given, with as much again on each side, so that scrolling by less than
    /// that draws nothing; centred on it and cut to the budget; on a grid of
    /// 4 points, so that its pixels line up with the element's at every scale
    /// Windows uses. When nothing of the view is visible it is the start of
    /// the view: its top, its left.
    func _canvasPartToShow(around area: CGRect? = nil) -> CGRect? {
        let space = _elementSpace
        let size = space.elementSize
        let budget = NSView._canvasPixelBudget / (_window?.backingScaleFactor ?? 1)
        guard size.width > budget || size.height > budget else { return nil }
        let wanted = (area ?? _NSGeometry.elementRect(of: visibleRect, in: space))
            .intersection(CGRect(origin: .zero, size: size))
        let seen = !wanted.isNull && wanted.width > 0 && wanted.height > 0
        func span(_ low: CGFloat, _ high: CGFloat, in length: CGFloat) -> (CGFloat, CGFloat) {
            guard length > budget else { return (0, length) }
            let grid: CGFloat = 4
            let most = (budget / grid).rounded(.down) * grid
            guard seen else { return (0, most) }
            var start = low - (high - low), end = high + (high - low)
            if end - start > most {
                start = (low + high - most) / 2
                end = start + most
            }
            start = max(0, (start / grid).rounded(.down) * grid)
            end = min(length, (end / grid).rounded(.up) * grid, start + most)
            return (start, end)
        }
        let (minX, maxX) = span(wanted.minX, wanted.maxX, in: size.width)
        let (minY, maxY) = span(wanted.minY, wanted.maxY, in: size.height)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Whether the view, drawn in part, is to draw again: what is visible of
    /// it has left the part, or it is now within the budget. The display
    /// pass asks (`NSWindow._redrawMovedParts()`).
    var _canvasPartIsOutOfView: Bool {
        guard let part = _canvasPart, _element != nil, !isHiddenOrHasHiddenAncestor else { return false }
        let space = _elementSpace
        let budget = NSView._canvasPixelBudget / (_window?.backingScaleFactor ?? 1)
        guard space.elementSize.width > budget || space.elementSize.height > budget else { return true }
        let visible = _NSGeometry.elementRect(of: visibleRect, in: space)
            .intersection(CGRect(origin: .zero, size: space.elementSize))
        guard !visible.isNull, visible.width > 0, visible.height > 0 else { return false }
        return !part._holds(visible)
    }

    /// Has every view drawn in part in this one's subtree, this one too,
    /// draw the part of it inside `rect`, in this view's coordinates, if its
    /// canvas does not show that, for a rendering of the rectangle
    /// (`cacheDisplay(in:to:)`). The next display pass draws each around
    /// what is visible of it again.
    func _drawPartsShowing(_ rect: NSRect) {
        var views: [NSView] = []
        if let window = _window {
            views = window._partlyDrawnViews.compactMap(\.view).filter { $0 === self || $0.isDescendant(of: self) }
        } else {
            _subtree { views.append($0) }
        }
        for view in views {
            guard view._window === _window, let part = view._canvasPart, view._element != nil,
                  !view.isHiddenOrHasHiddenAncestor else { continue }
            let space = view._elementSpace
            let wanted = _NSGeometry.elementRect(of: view.convert(rect, from: self), in: space)
                .intersection(CGRect(origin: .zero, size: space.elementSize))
            guard !wanted.isNull, wanted.width > 0, wanted.height > 0, !part._holds(wanted) else { continue }
            view._drawIntoCanvas(part: view._canvasPartToShow(around: wanted))
            view.needsDisplay = true
        }
    }

    // MARK: Tracking areas and cursor rectangles

    func _updateTrackingAreasInSubtreeIfNeeded() {
        if _trackingAreasNeedUpdate {
            _trackingAreasNeedUpdate = false
            updateTrackingAreas()
            NotificationCenter.default.post(name: NSView.didUpdateTrackingAreasNotification, object: self)
        }
        for view in _subviews { view._updateTrackingAreasInSubtreeIfNeeded() }
    }

    func _discardCursorRectsInSubtree() {
        _subtree { $0.discardCursorRects() }
    }

    func _resetCursorRectsInSubtree() {
        guard !isHidden else { return }
        resetCursorRects()
        for view in _subviews { view._resetCursorRectsInSubtree() }
    }

    // MARK: Changes that reach every view

    func _backingPropertiesDidChangeInSubtree() {
        let scale = _window?.backingScaleFactor ?? 1
        _subtree { view in
            view._layer?.contentsScale = scale
            view.viewDidChangeBackingProperties()
            view.needsDisplay = true
        }
    }

    /// Tells the views whose effective appearance is inherited. A view with
    /// an appearance of its own keeps it, and so does everything inside it.
    func _effectiveAppearanceDidChangeInSubtree() {
        guard appearance == nil else { return }
        _effectiveAppearanceDidChange()
        viewDidChangeEffectiveAppearance()
        needsDisplay = true
        for view in _subviews { view._effectiveAppearanceDidChangeInSubtree() }
    }
}

/// What of a layer its view's element shows.
struct _NSLayerState: Equatable {
    var background: PlatformColor
    var borderColor: PlatformColor
    var borderWidth: CGFloat
    var cornerRadius: CGFloat
    var masksToBounds: Bool
    var isHidden: Bool
    var opacity: Float
    var size: CGSize
    /// The layer and its sublayers, as they are drawn.
    var tree: _NSLayerSnapshot
    /// Where anything is drawn, in the element's coordinates: no further
    /// from the element than a window's size, beyond which nothing could be
    /// on screen.
    var limit: CGRect

    init(_ layer: CALayer, size: CGSize, reach: CGSize) {
        background = _NSLayerState.color(layer.backgroundColor)
        borderColor = _NSLayerState.color(layer.borderColor)
        borderWidth = layer.borderWidth
        cornerRadius = layer.cornerRadius
        masksToBounds = layer.masksToBounds
        isHidden = layer.isHidden
        opacity = layer.opacity
        self.size = size
        tree = _NSLayerSnapshot(layer)
        limit = CGRect(origin: .zero, size: size)
            .insetBy(dx: -max(reach.width, size.width), dy: -max(reach.height, size.height))
    }

    /// Whether the view's canvas shows the same in both states: whether all
    /// but the sublayers is the same.
    func showsTheSameCanvas(as other: _NSLayerState) -> Bool {
        var mine = self, theirs = other
        (mine.tree.sublayers, theirs.tree.sublayers) = ([], [])
        (mine.limit, theirs.limit) = (.zero, .zero)
        return mine == theirs
    }

    /// A Core Graphics colour as the platform's. Its components are taken
    /// as sRGB whatever RGB or grey space it names, which is exact for sRGB
    /// and an approximation for the others.
    static func color(_ color: CGColor?) -> PlatformColor {
        guard let components = color?.components else { return .clear }
        switch components.count {
        case 4: return PlatformColor(red: Float(components[0]), green: Float(components[1]),
                                     blue: Float(components[2]), alpha: Float(components[3]))
        case 2: return PlatformColor(red: Float(components[0]), green: Float(components[0]),
                                     blue: Float(components[0]), alpha: Float(components[1]))
        default: return .clear
        }
    }
}

// Edges compared one by one, as Core Graphics compares rectangles: Windows
// Foundation's `contains` compares a union, which rounding moves far from
// the origin, where the parts of a long view are.
extension CGRect {
    /// Whether the rectangle holds `other` whole, give or take a hundredth
    /// of a point at each edge for the rounding of conversions.
    func _holds(_ other: CGRect) -> Bool {
        guard !isNull, !other.isNull else { return false }
        let slack: CGFloat = 0.01
        return minX - slack <= other.minX && minY - slack <= other.minY
            && other.maxX <= maxX + slack && other.maxY <= maxY + slack
    }

    /// Whether the two rectangles share any area.
    func _overlaps(_ other: CGRect) -> Bool {
        guard !isNull, !other.isNull else { return false }
        return minX < other.maxX && other.minX < maxX && minY < other.maxY && other.minY < maxY
    }
}
