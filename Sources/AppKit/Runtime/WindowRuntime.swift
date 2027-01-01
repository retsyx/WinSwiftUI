import WSUPlatform

// How an NSWindow follows its platform window, and the other way round.
//
// A change the application makes (a new frame, a title, an order to show or
// close) is applied to the platform window. A change the user makes arrives
// through `_NSWindowPlatformDelegate`. Either way the window's own state is
// then brought up to date in one place per kind of state, which tells the
// delegate and posts the notification. Those methods compare before they
// act, so it does not matter whether a platform reports a programmatic change
// back while it is being made (the headless platform does), later, or never.

/// Receives a platform window's callbacks for the `NSWindow` that owns it.
@MainActor
final class _NSWindowPlatformDelegate: PlatformWindowDelegate {
    weak var window: NSWindow?

    /// The window, if `platformWindow` is still the one it owns. A window
    /// that was closed and shown again has a new platform window, and the old
    /// one's late reports mean nothing to it.
    private func owner(of platformWindow: any PlatformWindow) -> NSWindow? {
        guard let window, window._platformWindow === platformWindow else { return nil }
        return window
    }

    func windowShouldClose(_ window: any PlatformWindow) -> Bool {
        owner(of: window)?._platformShouldClose() ?? true
    }

    func windowDidClose(_ window: any PlatformWindow) {
        owner(of: window)?._platformDidClose()
    }

    func window(_ window: any PlatformWindow, didChangeActivation isActive: Bool) {
        owner(of: window)?._platformDidChangeActivation(isActive)
    }

    func window(_ window: any PlatformWindow, didResizeContentTo size: CGSize) {
        owner(of: window)?._syncFrameFromPlatform()
    }

    func window(_ window: any PlatformWindow, didMoveTo origin: CGPoint) {
        owner(of: window)?._syncFrameFromPlatform()
    }

    func window(_ window: any PlatformWindow, didChangeScaleTo scale: Double) {
        owner(of: window)?._platformDidChangeScale(CGFloat(scale))
    }

    func window(_ window: any PlatformWindow, didChangeMinimized isMinimized: Bool) {
        owner(of: window)?._platformDidChangeMinimized(isMinimized)
    }

    func window(_ window: any PlatformWindow, didChangeOcclusion isVisible: Bool) {
        owner(of: window)?._platformDidChangeOcclusion(isVisible)
    }

    func window(_ window: any PlatformWindow, didChangeLiveResize isResizing: Bool) {
        owner(of: window)?._platformDidChangeLiveResize(isResizing)
    }

    func window(_ window: any PlatformWindow, didChangeFullScreen isFullScreen: Bool) {
        owner(of: window)?._platformDidChangeFullScreen(isFullScreen)
    }
}

extension NSWindow {
    // MARK: Setting up a platform window

    /// The smallest content size the platform is asked to keep: the larger
    /// of `contentMinSize` and what `minSize`, a frame size, leaves inside
    /// the window's insets.
    var _minimumContentSize: CGSize {
        let insets = _contentInsets
        return CGSize(width: max(contentMinSize.width, minSize.width - CGFloat(insets.leading + insets.trailing)),
                      height: max(contentMinSize.height, minSize.height - CGFloat(insets.top + insets.bottom)))
    }

    /// The largest content size the platform is asked to let the user give
    /// the window: the smaller of `contentMaxSize` and what `maxSize`, a
    /// frame size, leaves inside the window's insets. AppKit says "no limit"
    /// with the largest float, the platform with infinity.
    var _maximumContentSize: CGSize {
        let insets = _contentInsets
        func limit(content: CGFloat, frame: CGFloat, insets: Double) -> CGFloat {
            let noLimit = CGFloat(Float.greatestFiniteMagnitude)
            let fromContent = content >= noLimit ? CGFloat.infinity : content
            let fromFrame = frame >= noLimit ? CGFloat.infinity : frame - CGFloat(insets)
            return max(0, min(fromContent, fromFrame))
        }
        return CGSize(width: limit(content: contentMaxSize.width, frame: maxSize.width, insets: insets.leading + insets.trailing),
                      height: limit(content: contentMaxSize.height, frame: maxSize.height, insets: insets.top + insets.bottom))
    }

    /// Gives the platform window the limits of the user's resizing.
    func _pushSizeLimits() {
        guard let platformWindow = _platformWindow else { return }
        platformWindow.minimumContentSize = _minimumContentSize
        platformWindow.maximumContentSize = _maximumContentSize
    }

    /// Gives the platform window everything the window already is, and takes
    /// its root element as the frame view's.
    func _configurePlatformWindow() {
        guard let platformWindow = _platformWindow else { return }
        let primary = _NSGeometry.primaryScreenFrame(Platform.current.screens)
        platformWindow.delegate = _bridge
        _isApplyingFrame = true
        platformWindow.title = title
        // The menu bar before the frame: the frame is measured around it.
        _setPlatformMenuBar(on: platformWindow)
        _pushSizeLimits()
        platformWindow.frame = _NSGeometry.platformScreenRect(_frame, primary: primary)
        _isApplyingFrame = false
        // What the platform made of the frame is the frame.
        _frame = _NSGeometry.appKitScreenRect(platformWindow.frame, primary: primary)
        _frameView.frame = NSRect(origin: .zero, size: _frame.size)
        platformWindow.opacity = Double(alphaValue)
        platformWindow.isOpaque = isOpaque
        platformWindow.pointerPassThrough = _pointerPassThrough
        platformWindow.activatesOnClick = canBecomeKey
        // A new platform window follows the application's theme: only a
        // theme of the window's own is given to it.
        if _platformTheme != .system { platformWindow.theme = _platformTheme }
        platformWindow.isAlwaysOnTop = level > .normal
        platformWindow.isDocumentEdited = isDocumentEdited
        platformWindow.owner = _parent?._platformWindow
        for child in _childWindows { child._platformWindow?.owner = platformWindow }
        platformWindow.root.isHitTestable = !ignoresMouseEvents
        _backingScaleFactor = CGFloat(platformWindow.scale)
        _platformReportsVisible = true
        _willCloseAnnounced = false
        _willMiniaturizeAnnounced = false
        _installInput(on: platformWindow)
        NSCursor._apply(to: platformWindow.root)
        _frameView._adoptRootElement(platformWindow.root)
    }

    /// Makes a platform window for a window that was closed and is being
    /// shown again. The platform's windows cannot be reopened; AppKit's can.
    func _ensurePlatformWindow() {
        guard _platformWindow == nil, _hasPlatformWindowOfItsOwn else { return }
        _platformWindow = Platform.current.makeWindow(style: NSWindow._platformStyle(styleMask))
        _configurePlatformWindow()
        _layoutChrome()
        if firstResponder !== self { _syncPlatformFocus() }
    }

    /// Lets go of the platform window without closing it or telling anyone.
    /// For tests that replace the platform.
    func _abandonPlatformWindow() {
        _platformWindow?.delegate = nil
        _platformWindow = nil
        _frameView._releaseRootElement()
        _input = _NSWindowInputState()
        _isKeyWindow = false
        _isMainWindow = false
    }

    // MARK: The title bar's views

    /// Builds the views AppKit keeps in a title bar. See `_NSTitlebarContainerView`.
    func _installTitlebar() {
        guard styleMask.contains(.titled), _titlebarContainer == nil else { return }
        let container = _NSTitlebarContainerView(frame: .zero)
        container.autoresizingMask = [.width, .minYMargin]
        container.titlebarView.autoresizingMask = [.width, .height]
        container.addSubview(container.titlebarView)
        for (index, type) in _NSTitlebarContainerView.buttonTypes.enumerated() {
            let button = _NSTitlebarContainerView.makeButton(type, index: index)
            container.titlebarView.addSubview(button)
            _titlebarButtons[type] = button
        }
        _titlebarContainer = container
        _frameView.addSubview(container)
        _layoutChrome()
    }

    /// Puts the title bar's views along the top of the frame and the content
    /// view in the content area.
    func _layoutChrome() {
        let height = _NSTitlebarContainerView.height
        if let container = _titlebarContainer {
            container.frame = NSRect(x: 0, y: _frame.height - height, width: _frame.width, height: height)
            container.titlebarView.frame = NSRect(x: 0, y: 0, width: _frame.width, height: height)
        }
        contentView?.frame = _contentArea
    }

    /// The style changed, and with it perhaps the title bar and whether the
    /// window shows the main menu.
    func _chromeDidChange() {
        if styleMask.contains(.titled) {
            _installTitlebar()
        } else if let container = _titlebarContainer {
            container.removeFromSuperview()
            _titlebarContainer = nil
            _titlebarButtons = [:]
        }
        if let platformWindow = _platformWindow { _setPlatformMenuBar(on: platformWindow) }
        _contentAreaDidChange()
    }

    /// What surrounds the content area changed: the style, or the menu bar.
    /// The platform keeps the content size and moves the frame's bottom edge,
    /// or for a maximized window keeps the frame and resizes the content; it
    /// reports only a resize of the content, and that perhaps later. The new
    /// frame holds once the change is made, so it is read again here, and
    /// the content view is placed in the new content area even where the
    /// frame did not change.
    func _contentAreaDidChange() {
        _pushSizeLimits()
        _syncFrameFromPlatform()
        _layoutChrome()
        _frameView._syncSubviewElementFrames()
    }

    // MARK: Frame

    /// Takes the platform window's frame as the window's. Called when the
    /// platform reports a move or a resize.
    ///
    /// The content area can change inside a frame that does not, as when a
    /// maximized window's menu bar comes or goes, so the content view is
    /// placed again whenever it is not where the content area now is.
    func _syncFrameFromPlatform() {
        guard !_isApplyingFrame, let platformWindow = _platformWindow else { return }
        let primary = _NSGeometry.primaryScreenFrame(Platform.current.screens)
        _recordFrame(_NSGeometry.appKitScreenRect(platformWindow.frame, primary: primary), fromPlatform: true)
        if let contentView, contentView.frame != _contentArea {
            _layoutChrome()
            _frameView._syncSubviewElementFrames()
        }
    }

    // MARK: Showing and hiding

    /// Shows the window. A window shown while the application is hidden
    /// unhides it first, without activating it (Apple does not say; on
    /// Windows a window on screen would contradict "hidden"). A window that
    /// comes on screen is displayed before this returns, its views laid out
    /// first, as AppKit displays a window it orders in: what a hosting view
    /// shows is made by then.
    func _show(activating: Bool) {
        let application = NSApplication.shared
        if application._isHidden {
            application._hiddenWindows.removeAll { $0 === self }
            application.unhideWithoutActivation()
        }
        _ensurePlatformWindow()
        guard let platformWindow = _platformWindow else { return }
        // A click on a window that cannot become key leaves the key window
        // key, as on a Mac. Read now, since a subclass may decide it late.
        platformWindow.activatesOnClick = canBecomeKey
        let wasVisible = _isVisible
        if !wasVisible { _constrainFrameForShowing() }
        platformWindow.show(activating: activating)
        _syncVisibility()
        _platformDidChangeMinimized(platformWindow.isMinimized)
        if !wasVisible, _isVisible {
            _runDisplayPass()
            _takeInitialFirstResponder()
        }
    }

    /// Brings `isVisible`, the occlusion state and the application's hold on
    /// the window up to date with the platform window.
    func _syncVisibility() {
        let orderedIn = _platformWindow?.isVisible ?? false
        let visible = orderedIn && !(_platformWindow?.isMinimized ?? false)
        if visible != _isVisible {
            _isVisible = visible
            let application = NSApplication.shared
            if visible {
                _scheduleDisplayPass()
            } else {
                // A window that leaves the screen is neither key nor main.
                if application._keyWindow === self { application._setKeyWindow(nil) }
                if application._mainWindow === self { application._setMainWindow(nil) }
                _pointerDidLeave(announcing: false)
            }
        }
        _updateOcclusion()
        // Last: this may be what was keeping the window alive.
        NSApplication.shared._setOrderedIn(self, orderedIn)
    }

    private func _updateOcclusion() {
        let state: OcclusionState = _isVisible && _platformReportsVisible ? [.visible] : []
        guard state != _occlusionState else { return }
        _occlusionState = state
        _announce(NSWindow.didChangeOcclusionStateNotification) { $0.windowDidChangeOcclusionState($1) }
        NSApplication.shared._updateOcclusionState()
    }

    func _platformDidChangeOcclusion(_ isVisible: Bool) {
        _platformReportsVisible = isVisible
        _updateOcclusion()
    }

    /// The user started or finished resizing the window by its border.
    /// `inLiveResize` is true from the start to the end. Apple does not say
    /// in which order the window and its views hear of it; here the window's
    /// delegate and observers hear of the start before the views
    /// (`viewWillStartLiveResize`), and of the end after them
    /// (`viewDidEndLiveResize`, by which `inLiveResize` is already false, so
    /// that a view redisplaying there draws as it does outside a resize).
    func _platformDidChangeLiveResize(_ isResizing: Bool) {
        guard isResizing != _inLiveResize else { return }
        if isResizing {
            _inLiveResize = true
            _announce(NSWindow.willStartLiveResizeNotification) { $0.windowWillStartLiveResize($1) }
            _frameView._subtree { $0.viewWillStartLiveResize() }
        } else {
            _inLiveResize = false
            _frameView._subtree { $0.viewDidEndLiveResize() }
            _announce(NSWindow.didEndLiveResizeNotification) { $0.windowDidEndLiveResize($1) }
        }
    }

    func _platformDidChangeActivation(_ isActive: Bool) {
        // The platform activates a window as part of showing it, before the
        // call that shows it returns.
        _syncVisibility()
        NSApplication.shared._windowActivationChanged(self, isActive: isActive)
    }

    /// The window became or stopped being key, or the application active:
    /// tracking areas and cursor rectangles that depend on that are looked
    /// at again where the pointer is.
    func _activationDidChange() {
        _cursorRectsAreValid = false
        _retrackPointer()
    }

    // MARK: Closing

    func _shouldClose() -> Bool {
        _delegate(for: "windowShouldClose:")?.windowShouldClose(self) ?? true
    }

    func _announceWillClose() {
        guard !_willCloseAnnounced else { return }
        _willCloseAnnounced = true
        _announce(NSWindow.willCloseNotification) { $0.windowWillClose($1) }
    }

    /// The user asked the platform to close the window. When the delegate
    /// agrees the platform closes it at once, so this is the last moment at
    /// which "will close" is still true.
    func _platformShouldClose() -> Bool {
        guard _shouldClose() else { return false }
        _announceWillClose()
        return true
    }

    /// The platform window is gone: closed by `close()`, by the user, or
    /// with the window that owned it.
    func _platformDidClose() {
        guard let platformWindow = _platformWindow else { return }
        _announceWillClose()
        platformWindow.delegate = nil
        _platformWindow = nil
        _frameView._releaseRootElement()
        _input = _NSWindowInputState()
        _isMiniaturized = false
        _inLiveResize = false
        _fullScreenEndedWithPlatformWindow()
        if let parent = _parent { parent.removeChildWindow(self) }
        let application = NSApplication.shared
        application._windowDidClose(self)
        _syncVisibility()
    }

    // MARK: Miniaturizing

    func _announceWillMiniaturize() {
        guard !_willMiniaturizeAnnounced else { return }
        _willMiniaturizeAnnounced = true
        _announce(NSWindow.willMiniaturizeNotification) { $0.windowWillMiniaturize($1) }
    }

    func _platformDidChangeMinimized(_ isMinimized: Bool) {
        guard isMinimized != _isMiniaturized else { return }
        if isMinimized {
            // When the user minimizes, the platform says so afterwards.
            _announceWillMiniaturize()
            _willMiniaturizeAnnounced = false
            _isMiniaturized = true
            _syncVisibility()
            _announce(NSWindow.didMiniaturizeNotification) { $0.windowDidMiniaturize($1) }
        } else {
            _isMiniaturized = false
            _syncVisibility()
            _announce(NSWindow.didDeminiaturizeNotification) { $0.windowDidDeminiaturize($1) }
        }
    }

    // MARK: Backing scale and appearance

    func _platformDidChangeScale(_ scale: CGFloat) {
        guard scale != _backingScaleFactor else { return }
        let old = _backingScaleFactor
        _backingScaleFactor = scale
        _announce(NSWindow.didChangeBackingPropertiesNotification,
                  userInfo: ["NSBackingPropertyOldScaleFactorKey": old]) { $0.windowDidChangeBackingProperties($1) }
        _frameView._backingPropertiesDidChangeInSubtree()
    }

    func _effectiveAppearanceDidChange() {
        _frameView._effectiveAppearanceDidChangeInSubtree()
        // A popover shown in the window takes its appearance, unless it has
        // one of its own.
        for case let popover as _NSPopoverWindow in _childWindows where popover.appearance == nil {
            popover._effectiveAppearanceDidChange()
        }
    }

    /// The platform window's theme: the window's own appearance, dark or
    /// light, or `.system`, which follows the application's theme, when it
    /// has none. A high-contrast or vibrant appearance is shown as the dark
    /// or light theme it is a kind of.
    var _platformTheme: PlatformTheme {
        guard let appearance else { return .system }
        return appearance._isDark ? .dark : .light
    }

    // MARK: The display pass

    /// Asks for a display pass on the main queue. Any number of requests
    /// before it runs make one pass.
    func _scheduleDisplayPass() {
        guard !_displayPassScheduled, _rootElement != nil else { return }
        _displayPassScheduled = true
        let box = _UncheckedBox(_WeakWindow(self))
        Platform.current.post { box.value.window?._runDisplayPass() }
    }

    /// Lays out the views that need it, lets views replace their tracking
    /// areas, draws the views that need display, and commits layer changes:
    /// the order of AppKit's display cycle. A window that is not on screen
    /// waits until it is shown, as AppKit's does.
    func _runDisplayPass() {
        _displayPassScheduled = false
        guard _rootElement != nil, _isVisible else { return }
        _frameView.layoutSubtreeIfNeeded()
        _frameView._updateTrackingAreasInSubtreeIfNeeded()
        _redrawMovedParts()
        if viewsNeedDisplay {
            viewsNeedDisplay = false
            _frameView._displayIfNeededInSubtree()
        }
        _commitLayers()
    }

    /// Carries layer properties that changed since the last commit to the
    /// elements. Layers do not announce their changes, so each layer-backed
    /// view's layer is compared with what was last pushed.
    func _commitLayers() {
        _layerBackedViews.removeAll { $0.view == nil || $0.view?.window !== self }
        for entry in _layerBackedViews { entry.view?._syncLayerToElement() }
    }

    /// The same for the layers of one view and its descendants.
    func _commitLayers(in ancestor: NSView) {
        for entry in _layerBackedViews {
            guard let view = entry.view, view.window === self, view === ancestor || view.isDescendant(of: ancestor) else { continue }
            view._syncLayerToElement()
        }
    }

    func _registerLayerBackedView(_ view: NSView) {
        guard !_layerBackedViews.contains(where: { $0.view === view }) else { return }
        _layerBackedViews.append(_WeakView(view))
    }

    func _notePartlyDrawnView(_ view: NSView) {
        guard !_partlyDrawnViews.contains(where: { $0.view === view }) else { return }
        _partlyDrawnViews.append(_WeakView(view))
    }

    /// Has each view drawn in part whose visible part left what it drew draw
    /// again. Scrolling, and any change of a frame or bounds, schedule a
    /// display pass; a window whose views all draw whole does nothing here.
    func _redrawMovedParts() {
        guard !_partlyDrawnViews.isEmpty else { return }
        _partlyDrawnViews.removeAll { $0.view?._window !== self || $0.view?._canvasPart == nil }
        for entry in _partlyDrawnViews {
            guard let view = entry.view, !view._needsDisplay, view._canvasPartIsOutOfView else { continue }
            view.needsDisplay = true
        }
    }
}
