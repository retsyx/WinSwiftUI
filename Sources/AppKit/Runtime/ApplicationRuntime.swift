import FoundationCompat
import ShimSupport
import WSUCoreFoundation
import WSUPlatform

// How NSApplication follows the platform: launching, the loop's turns,
// termination, activation, and which window is key and which is main.

/// Receives the platform's application callbacks and hands them to the
/// shared `NSApplication`.
@MainActor
final class _NSApplicationPlatformDelegate: PlatformApplicationDelegate {
    func applicationDidLaunch() { NSApplication.shared._platformDidLaunch() }
    func applicationShouldTerminate() -> Bool { NSApplication.shared._platformShouldTerminate() }
    func applicationWillTerminate() { NSApplication.shared._platformWillTerminate() }
    func application(open urls: [URL]) { NSApplication.shared._platformOpen(urls) }
    func applicationDidReopen() { NSApplication.shared._platformDidReopen() }
    func applicationAppearanceDidChange() {
        _SystemLook.refresh()
        NSApplication.shared._effectiveAppearanceDidChange()
    }
    func applicationWillWait() { NSApplication.shared._platformWillWait() }
    func applicationDidChangeActive(_ isActive: Bool) { NSApplication.shared._setActive(isActive) }
    func applicationVolumesDidChange(mounted: [URL], unmounted: [URL]) {
        NSWorkspace.shared._volumesDidChange(mounted: mounted, unmounted: unmounted)
    }
}

extension NSApplication {
    /// Tells the delegate, then posts the notification.
    func _announce(_ name: NSNotification.Name, _ tellDelegate: (any NSApplicationDelegate, Notification) -> Void) {
        let notification = Notification(name: name, object: self)
        if let delegate = _delegate(for: _delegateSelector(for: name)) { tellDelegate(delegate, notification) }
        NotificationCenter.default.post(notification)
    }

    /// The object that receives the delegate message `selector`
    /// (Runtime/DelegateMessages.swift).
    func _delegate(for selector: Selector) -> (any NSApplicationDelegate)? {
        _objcMessageTarget(delegate, selector)
    }

    /// The theme the platform is asked for: the system's unless the
    /// application has an appearance of its own.
    var _platformTheme: PlatformTheme {
        guard let appearance else { return .system }
        return appearance._isDark ? .dark : .light
    }

    // MARK: Launching and the loop

    func _platformDidLaunch() {
        _didStartPlatform = true
        _SystemLook.refresh()
        // Defaults are saved as they change, as on a Mac (FoundationCompat's
        // UserDefaultsPersistence.swift); not on the headless platform, where
        // tests run and write nothing outside their own folders.
        if !(Platform.current is HeadlessPlatform) { _wsuSaveDefaultsAsTheyChange() }
        // What was set before the platform started reaches it now.
        if applicationIconImage != nil { _pushApplicationIcon() }
        if dockTile.badgeLabel != nil { dockTile._pushBadge() }
        guard NSApplication._sceneOpenLaunchWindows != nil else { return finishLaunching() }
        // A Mac says that the app has launched from its event loop, when the
        // windows are on screen and what their content starts as it appears
        // has begun. So do those tasks here, which are on the main queue.
        _beginLaunching()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                // Unless a test has put the application back meanwhile.
                if self._launchStage == .begun { self.finishLaunching() }
            }
        }
    }

    /// The application icon as the platform shows it, once the platform has
    /// started; until then it waits for launch. An image with no bitmap of
    /// its own (drawn by a handler, or with nothing in it) is drawn into a
    /// bitmap of its size first, so that the platform shows what it draws.
    func _pushApplicationIcon() {
        guard _didStartPlatform else { return }
        guard let icon = applicationIconImage else {
            Platform.current.applicationIcon = nil
            return
        }
        var shown = icon._platformImage()
        if shown == nil, icon.size.width >= 1, icon.size.height >= 1 {
            let bitmap = icon._rendered(pixelsWide: Int(icon.size.width.rounded(.up)), pixelsHigh: Int(icon.size.height.rounded(.up)))
            let drawn = NSImage(size: icon.size)
            drawn.addRepresentation(bitmap)
            shown = drawn._platformImage()
        }
        guard let shown else { unimplemented("NSApp.applicationIconImage with an image of no size") }
        Platform.current.applicationIcon = shown
    }

    /// The application is asked to open URLs: files chosen in Explorer, or
    /// what another launch of the application was given. A scene layer takes
    /// what its scenes handle; the delegate gets the rest. What the
    /// application was itself started to open waits for it to launch.
    func _platformOpen(_ urls: [URL]) {
        // What Windows started the application with, or handed it since, has
        // Windows' names: the application gets its own.
        let urls = urls.map(_wsuAppURL)
        guard _launchStage != .notLaunched else {
            _launchURLs += urls
            return
        }
        let remaining = NSApplication._sceneOpenURLs?(urls) ?? urls
        if !remaining.isEmpty { _delegate(for: "application:open:")?.application(self, open: remaining) }
    }

    /// The user started the application again while it runs, with nothing
    /// to open: what a click on a running application's Dock icon is on
    /// macOS. The delegate is asked whether the application does the usual
    /// thing, which is to come forward: its front window if it has one on
    /// screen, and otherwise a minimized one, restored. A scene layer then
    /// has its turn, to open a window when there is none.
    func _platformDidReopen() {
        let ordinary = windows.filter { !($0 is NSPanel) }
        let hasVisibleWindows = ordinary.contains { $0.isVisible && !$0.isMiniaturized }
        if let delegate = _delegate(for: "applicationShouldHandleReopen:hasVisibleWindows:"),
           !delegate.applicationShouldHandleReopen(self, hasVisibleWindows: hasVisibleWindows) { return }
        if hasVisibleWindows {
            activate(ignoringOtherApps: true)
            let front = keyWindow ?? mainWindow ?? ordinary.first { $0.isVisible && !$0.isMiniaturized }
            front?.makeKeyAndOrderFront(nil)
        } else if let minimized = ordinary.first(where: { $0.isMiniaturized }) {
            minimized.deminiaturize(nil)
            minimized.makeKeyAndOrderFront(nil)
        }
        NSApplication._sceneReopen?(hasVisibleWindows)
    }

    /// One turn of the loop is over and it is about to wait: run-loop
    /// observers hear `beforeWaiting`, as Core Animation's and SwiftUI's do
    /// on macOS, and then whatever they and the turn's events invalidated is
    /// displayed.
    func _platformWillWait() {
        _sendPostedEvents()
        CFRunLoopGetMain()._notifyObservers(.beforeWaiting)
        if _eventsSinceUpdate {
            _eventsSinceUpdate = false
            updateWindows()
        }
        for window in windows where window._rootElement != nil {
            window.displayIfNeeded()
            window._commitLayers()
        }
    }

    // MARK: Termination

    /// The system or the user asked the application to quit through the
    /// platform. The delegate is asked as `terminate(_:)` asks it. When it
    /// answers `.terminateLater` the platform is refused for now, and
    /// `reply(toApplicationShouldTerminate:)` terminates later.
    func _platformShouldTerminate() -> Bool {
        if _isAwaitingTerminationReply { return false }
        switch _delegate(for: "applicationShouldTerminate:")?.applicationShouldTerminate(self) ?? .terminateNow {
        case .terminateNow: return true
        case .terminateCancel: return false
        case .terminateLater:
            _isAwaitingTerminationReply = true
            return false
        }
    }

    func _platformWillTerminate() {
        _announce(NSApplication.willTerminateNotification) { $0.applicationWillTerminate($1) }
        // What the delegate wrote just now, and any write no pin saw.
        _wsuSynchronizeDefaults()
        _isRunning = false
    }

    /// The delegate agreed: the platform is told to quit without asking again.
    func _terminateNow() {
        Platform.current.terminate(force: true)
    }

    /// A window closed. When no ordinary window is left, on screen or
    /// minimized, the application may end. AppKit decides on a later turn of
    /// the loop, so that a window opened in response to the close counts; so
    /// does this.
    ///
    /// On a Mac the delegate decides (`applicationShouldTerminateAfterLastWindowClosed`),
    /// because an app with no window is still in the Dock. Where the
    /// platform's convention is that it ends (`quitsWithLastWindow`, Windows),
    /// it ends whatever the delegate answers there, since nothing would show
    /// that it was still running. Either way it ends through `terminate(_:)`,
    /// so the delegate's `applicationShouldTerminate` can still ask about
    /// unsaved work or refuse. An application the app itself hid is left
    /// alone: its windows are out of sight because it asked.
    func _windowDidClose(_ window: NSWindow) {
        guard !(window is NSPanel), !_lastWindowCheckScheduled else { return }
        _lastWindowCheckScheduled = true
        Platform.current.post {
            let application = NSApplication.shared
            application._lastWindowCheckScheduled = false
            guard !application.windows.contains(where: { ($0.isVisible || $0.isMiniaturized) && !($0 is NSPanel) }) else { return }
            if Platform.current.quitsWithLastWindow {
                guard !application.isHidden else { return }
            } else {
                guard let delegate = application._delegate(for: "applicationShouldTerminateAfterLastWindowClosed:"),
                      delegate.applicationShouldTerminateAfterLastWindowClosed(application) else { return }
            }
            application.terminate(application)
        }
    }

    // MARK: Windows on screen

    /// Keeps a window alive while it is ordered in, and lets go of it when
    /// it is ordered out or closed.
    func _setOrderedIn(_ window: NSWindow, _ orderedIn: Bool) {
        let index = _orderedInWindows.firstIndex { $0 === window }
        if orderedIn, index == nil {
            _orderedInWindows.append(window)
        } else if !orderedIn, let index {
            _orderedInWindows.remove(at: index)
        }
    }

    func _updateOcclusionState() {
        let state: OcclusionState = windows.contains { $0.occlusionState.contains(.visible) } ? [.visible] : []
        guard state != _occlusionState else { return }
        _occlusionState = state
        _announce(NSApplication.didChangeOcclusionStateNotification) { $0.applicationDidChangeOcclusionState($1) }
    }

    // MARK: Activation, key and main

    /// The platform activated or deactivated one of the application's
    /// windows. The platform has one active window; AppKit has a key window,
    /// which takes key events, and a main window, the frontmost document
    /// window. An activated window becomes key if it can and main if it can,
    /// so a panel that becomes key leaves the main window as it is. Whether
    /// the application is active is the platform's to say
    /// (`applicationDidChangeActive`): before the window's activation when
    /// it becomes active, after the window's deactivation when it stops.
    func _windowActivationChanged(_ window: NSWindow, isActive: Bool) {
        if isActive {
            // Key before main, and on the way out key before main too. The
            // order is GNUstep's; Apple documents none.
            if window.canBecomeKey { _setKeyWindow(window) }
            if window.canBecomeMain { _setMainWindow(window) }
        } else {
            if _keyWindow === window { _setKeyWindow(nil) }
        }
    }

    /// The application became or stopped being active, as the platform
    /// reports it: the delegate and observers hear "will" and "did", with
    /// `isActive` changing between them.
    func _setActive(_ active: Bool) {
        guard active != _isActive else { return }
        if active {
            _announce(NSApplication.willBecomeActiveNotification) { $0.applicationWillBecomeActive($1) }
            _isActive = true
            // The user is here: nothing asks for attention any more.
            if !_attentionRequests.isEmpty {
                _attentionRequests = [:]
                _showAttentionRequests()
            }
            _announce(NSApplication.didBecomeActiveNotification) { $0.applicationDidBecomeActive($1) }
        } else {
            _announce(NSApplication.willResignActiveNotification) { $0.applicationWillResignActive($1) }
            _isActive = false
            _announce(NSApplication.didResignActiveNotification) { $0.applicationDidResignActive($1) }
        }
        for window in windows { window._activationDidChange() }
    }

    func _setKeyWindow(_ window: NSWindow?) {
        let old = _keyWindow
        guard old !== window else { return }
        _keyWindow = window
        if let old {
            old._isKeyWindow = false
            old.resignKey()
        }
        if let window {
            window._isKeyWindow = true
            window.becomeKey()
        }
        NSTextInputContext._followFirstResponder()
    }

    func _setMainWindow(_ window: NSWindow?) {
        let old = _mainWindow
        guard old !== window else { return }
        _mainWindow = window
        if let old {
            old._isMainWindow = false
            old.resignMain()
        }
        if let window {
            window._isMainWindow = true
            window.becomeMain()
        }
    }

    // MARK: Appearance

    /// The system's appearance or the application's own changed. Mac code
    /// observes `effectiveAppearance` by key path, so the change is
    /// announced, and every view in a window is told.
    func _effectiveAppearanceDidChange() {
        willChangeValue(for: \.effectiveAppearance)
        didChangeValue(for: \.effectiveAppearance)
        for window in windows { window._effectiveAppearanceDidChange() }
    }

    // MARK: Events

    func _nextEventNumber() -> Int {
        _eventNumber += 1
        return _eventNumber
    }

    // MARK: Posted events
    //
    // On a Mac the loop takes each event from the queue and sends it. Here
    // the platform's input never enters the queue (it comes by callback),
    // so the queue holds only what the application posts, and a turn of the
    // platform's loop sends what nobody took.

    /// Asks the platform's loop for a turn that sends the posted events,
    /// unless one is coming, nothing is queued, a `nextEvent` is waiting
    /// (it may want them), or there is no platform yet. With no platform the
    /// events wait in the queue: the first turn of the loop sends them.
    func _schedulePostedEventDelivery() {
        guard !_postedEvents.isEmpty, !_postedEventDeliveryScheduled, _eventWaits == 0,
              _didStartPlatform || windows.contains(where: { $0._platformWindow != nil }) else { return }
        _postedEventDeliveryScheduled = true
        let generation = _postedEventGeneration
        Platform.current.post {
            let application = NSApplication.shared
            guard generation == application._postedEventGeneration else { return }
            application._postedEventDeliveryScheduled = false
            application._sendPostedEvents()
        }
    }

    /// Sends the posted events through `sendEvent(_:)`, front first,
    /// including those posted meanwhile. Not while a `nextEvent` waits.
    func _sendPostedEvents() {
        while _eventWaits == 0, !_postedEvents.isEmpty {
            sendEvent(_postedEvents.removeFirst())
        }
    }

    /// What `nextEvent(matching:until:inMode:dequeue:)` does.
    func _nextPostedEvent(matching mask: NSEvent.EventTypeMask, until expiration: Date?, inMode mode: RunLoop.Mode,
                          dequeue: Bool) -> NSEvent? {
        if let event = _takePostedEvent(matching: mask, dequeue: dequeue) { return event }
        guard let expiration, expiration > Date() else { return nil }
        if expiration >= .distantFuture {
            unimplemented("NSApplication.nextEvent(matching:until:inMode:dequeue:) waiting with no end for the platform's input")
        }
        _eventWaits += 1
        defer {
            _eventWaits -= 1
            _schedulePostedEventDelivery()
        }
        while true {
            let now = Date()
            guard now < expiration else { return nil }
            // In short slices, so that an event posted by a timer of the
            // mode is seen soon. A mode with nothing in it returns at once;
            // the slice is then slept.
            let slice = min(expiration, now.addingTimeInterval(0.01))
            if !RunLoop.current.run(mode: mode, before: slice) { Thread.sleep(until: slice) }
            if let event = _takePostedEvent(matching: mask, dequeue: dequeue) { return event }
        }
    }

    /// The first posted event whose type is in `mask`, of one window or of
    /// any, removed from the queue and made the current event when `dequeue`
    /// is set.
    func _takePostedEvent(matching mask: NSEvent.EventTypeMask, of window: NSWindow? = nil, dequeue: Bool) -> NSEvent? {
        guard let index = _postedEvents.firstIndex(where: {
            !mask.intersection(NSEvent.EventTypeMask(type: $0.type)).isEmpty && (window == nil || $0.windowNumber == window?.windowNumber)
        }) else { return nil }
        let event = _postedEvents[index]
        if dequeue {
            _postedEvents.remove(at: index)
            _currentEvent = event
        }
        return event
    }

    // MARK: Tests

    /// Forgets every window and returns the application to its state before
    /// launch. A test that installs a fresh platform calls this first:
    /// windows of the platform it replaces are dropped without the delegate
    /// calls and notifications of a close.
    public func _resetRuntimeState() {
        for window in windows { window._abandonPlatformWindow() }
        _windows = []
        _orderedInWindows = []
        _hiddenWindows = []
        _isHidden = false
        _keyWindow = nil
        _mainWindow = nil
        _attentionRequests = [:]
        _lastAttentionRequest = 0
        _attentionWindow = nil
        _isActive = false
        _isRunning = false
        _didStartPlatform = false
        _launchStage = .notLaunched
        NSApplication._sceneOpenLaunchWindows = nil
        NSApplication._sceneOpenURLs = nil
        NSApplication._sceneReopen = nil
        _launchURLs = []
        _isAwaitingTerminationReply = false
        _lastWindowCheckScheduled = false
        _eventsSinceUpdate = false
        _currentEvent = nil
        _postedEvents = []
        _postedEventDeliveryScheduled = false
        _postedEventGeneration += 1
        _occlusionState = []
        NSCursor._reset()
    }
}
