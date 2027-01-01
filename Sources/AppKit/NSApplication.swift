import FoundationCompat
import ShimSupport
import WSUPlatform
import WSUUniformTypeIdentifiers

/// The shared application object. Nil until `NSApplication.shared` is first read.
@preconcurrency @MainActor public var NSApp: NSApplication!

/// The object that owns the event loop, the window list and the routing of
/// action messages.
@preconcurrency @MainActor open class NSApplication: NSResponder, NSAppearanceCustomization {
    // MARK: Types

    /// The result of a modal session, an alert or a panel.
    public struct ModalResponse: RawRepresentable, Hashable, Sendable {
        public var rawValue: Int
        public init(_ rawValue: Int) { self.rawValue = rawValue }
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let stop = ModalResponse(-1000)
        public static let abort = ModalResponse(-1001)
        public static let `continue` = ModalResponse(-1002)
        public static let cancel = ModalResponse(0)
        public static let OK = ModalResponse(1)
        public static let alertFirstButtonReturn = ModalResponse(1000)
        public static let alertSecondButtonReturn = ModalResponse(1001)
        public static let alertThirdButtonReturn = ModalResponse(1002)
    }

    public enum TerminateReply: UInt, Sendable {
        case terminateCancel = 0
        case terminateNow = 1
        case terminateLater = 2
    }

    public enum ActivationPolicy: Int, Sendable {
        case regular = 0
        case accessory = 1
        case prohibited = 2
    }

    public struct ActivationOptions: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let activateAllWindows = ActivationOptions(rawValue: 1 << 0)
        public static let activateIgnoringOtherApps = ActivationOptions(rawValue: 1 << 1)
    }

    public struct PresentationOptions: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let autoHideDock = PresentationOptions(rawValue: 1 << 0)
        public static let hideDock = PresentationOptions(rawValue: 1 << 1)
        public static let autoHideMenuBar = PresentationOptions(rawValue: 1 << 2)
        public static let hideMenuBar = PresentationOptions(rawValue: 1 << 3)
        public static let fullScreen = PresentationOptions(rawValue: 1 << 10)
    }

    public struct OcclusionState: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let visible = OcclusionState(rawValue: 1 << 1)
    }

    public enum RequestUserAttentionType: UInt, Sendable {
        case criticalRequest = 0
        case informationalRequest = 10
    }

    public typealias ModalSession = OpaquePointer

    // MARK: Notifications

    public nonisolated static let willFinishLaunchingNotification = NSNotification.Name("NSApplicationWillFinishLaunchingNotification")
    public nonisolated static let didFinishLaunchingNotification = NSNotification.Name("NSApplicationDidFinishLaunchingNotification")
    public nonisolated static let willBecomeActiveNotification = NSNotification.Name("NSApplicationWillBecomeActiveNotification")
    public nonisolated static let didBecomeActiveNotification = NSNotification.Name("NSApplicationDidBecomeActiveNotification")
    public nonisolated static let willResignActiveNotification = NSNotification.Name("NSApplicationWillResignActiveNotification")
    public nonisolated static let didResignActiveNotification = NSNotification.Name("NSApplicationDidResignActiveNotification")
    public nonisolated static let willHideNotification = NSNotification.Name("NSApplicationWillHideNotification")
    public nonisolated static let didHideNotification = NSNotification.Name("NSApplicationDidHideNotification")
    public nonisolated static let willUnhideNotification = NSNotification.Name("NSApplicationWillUnhideNotification")
    public nonisolated static let didUnhideNotification = NSNotification.Name("NSApplicationDidUnhideNotification")
    public nonisolated static let willUpdateNotification = NSNotification.Name("NSApplicationWillUpdateNotification")
    public nonisolated static let didUpdateNotification = NSNotification.Name("NSApplicationDidUpdateNotification")
    public nonisolated static let willTerminateNotification = NSNotification.Name("NSApplicationWillTerminateNotification")
    public nonisolated static let didChangeScreenParametersNotification = NSNotification.Name("NSApplicationDidChangeScreenParametersNotification")
    public nonisolated static let didChangeOcclusionStateNotification = NSNotification.Name("NSApplicationDidChangeOcclusionStateNotification")

    // MARK: The shared instance

    private static var _shared: NSApplication?

    /// The application object, created on first use. Creating it also sets `NSApp`.
    open class var shared: NSApplication {
        if let existing = _shared { return existing }
        let application = NSApplication()
        _shared = application
        NSApp = application
        application._installAppleEventHandler()
        // So that no other thread has to wait for the main one to look.
        if Platform.isAvailable { _SystemLook.refresh() }
        return application
    }

    open weak var delegate: (any NSApplicationDelegate)?

    // MARK: State the system reports
    //
    // The platform layer sets the underscored properties.

    var _isActive = false
    var _isHidden = false
    var _isRunning = false
    var _currentEvent: NSEvent?
    var _occlusionState: OcclusionState = []
    var _windows: [_WeakWindow] = []
    /// Windows that are ordered in. AppKit keeps a window alive while it is
    /// on screen or in the Dock, whoever else holds it.
    var _orderedInWindows: [NSWindow] = []
    /// The windows `hide(_:)` took off the screen, kept alive until
    /// `unhide(_:)` shows them again.
    var _hiddenWindows: [NSWindow] = []
    weak var _keyWindow: NSWindow?
    weak var _mainWindow: NSWindow?
    /// The requests for the user's attention that are neither cancelled nor
    /// ended by the app's becoming active, by their numbers.
    var _attentionRequests: [Int: RequestUserAttentionType] = [:]
    var _lastAttentionRequest = 0
    /// The window whose taskbar button shows them.
    weak var _attentionWindow: NSWindow?
    /// Whether the platform was started for this application, by `run()` or
    /// by a test that launched it.
    var _didStartPlatform = false
    /// How far the application has come in launching.
    enum _LaunchStage { case notLaunched, beginning, begun, finished }
    var _launchStage = _LaunchStage.notLaunched
    /// What the application was started to open, until it finishes launching.
    var _launchURLs: [URL] = []
    var _isAwaitingTerminationReply = false
    var _lastWindowCheckScheduled = false
    /// Whether an event was dispatched since the windows were last updated.
    var _eventsSinceUpdate = false
    /// Set when an event travelled the whole responder chain and nobody
    /// took it. Read after a dispatch to tell the platform whether the event
    /// was handled.
    var _eventWentUnhandled = false
    var _eventNumber = 0
    var _dragSequenceNumber = 0
    /// The events posted with `postEvent(_:atStart:)` that nobody has
    /// taken yet, front first.
    var _postedEvents: [NSEvent] = []
    /// A turn of the loop that sends the posted events is scheduled.
    var _postedEventDeliveryScheduled = false
    /// How many `nextEvent` calls are waiting, one inside another.
    var _eventWaits = 0
    /// Changes when the application is reset, so that a turn scheduled for
    /// an earlier platform sends nothing.
    var _postedEventGeneration = 0
    let _platformBridge = _NSApplicationPlatformDelegate()

    /// The object through which the platform reports the application's life
    /// cycle. `run()` passes it to the platform; a test that launches a
    /// headless platform itself passes it to `launch`.
    public var _platformDelegate: any PlatformApplicationDelegate {
        _didStartPlatform = true
        return _platformBridge
    }

    open var isActive: Bool { _isActive }
    open var isHidden: Bool { _isHidden }
    open var isRunning: Bool { _isRunning }
    open var occlusionState: OcclusionState { _occlusionState }

    /// The event being dispatched now, or nil between events.
    open var currentEvent: NSEvent? { _currentEvent }

    /// Every window that still exists, in creation order.
    open var windows: [NSWindow] {
        _windows.removeAll { $0.window == nil }
        return _windows.compactMap(\.window)
    }

    open var keyWindow: NSWindow? { _keyWindow }
    open var mainWindow: NSWindow? { _mainWindow }

    /// The window of the modal session in progress. Modal sessions are not
    /// implemented (`runModal(for:)` traps), so there never is one.
    open var modalWindow: NSWindow? { nil }

    open func window(withWindowNumber windowNum: Int) -> NSWindow? {
        windows.first { $0.windowNumber == windowNum }
    }

    // MARK: Configuration

    /// The menu bar of every ordinary window (see Menus/MainMenu.swift).
    open var mainMenu: NSMenu? {
        didSet { if mainMenu !== oldValue { _mainMenuDidChange(from: oldValue) } }
    }
    open var windowsMenu: NSMenu?
    open var helpMenu: NSMenu?
    open var servicesMenu: NSMenu?
    /// The application's icon, which the taskbar shows for its windows and
    /// their title bars show. Nil goes back to the executable's own.
    open var applicationIconImage: NSImage! {
        didSet { if applicationIconImage !== oldValue { _pushApplicationIcon() } }
    }
    open var appearance: NSAppearance? {
        didSet {
            guard appearance != oldValue else { return }
            if _didStartPlatform { Platform.current.setTheme(_platformTheme) }
            _effectiveAppearanceDidChange()
        }
    }
    open var presentationOptions: PresentationOptions = []
    open var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection = .leftToRight

    /// The application's own appearance, or the system's when none is set.
    open var effectiveAppearance: NSAppearance { appearance ?? NSAppearance.currentDrawing() }

    public let dockTile = NSDockTile()

    private var _activationPolicy: ActivationPolicy = .regular

    open func activationPolicy() -> ActivationPolicy { _activationPolicy }

    /// Windows has no counterpart to the accessory and prohibited policies:
    /// an application with a window has a taskbar button. Only `.regular`,
    /// the policy every application has here, is accepted.
    @discardableResult
    open func setActivationPolicy(_ activationPolicy: ActivationPolicy) -> Bool {
        guard activationPolicy == .regular else { return false }
        _activationPolicy = activationPolicy
        return true
    }

    // MARK: The event loop

    /// Starts the platform's loop, which calls back as the application
    /// launches, receives input and terminates. Does not return: the process
    /// exits when the application terminates.
    open func run() {
        _isRunning = true
        _didStartPlatform = true
        let options = ApplicationOptions(theme: _platformTheme, displayName: ProcessInfo.processInfo.processName,
                                         // AppKit decides this itself, by asking the delegate
                                         // `applicationShouldTerminateAfterLastWindowClosed`.
                                         keepsRunningWithoutWindows: true)
        Platform.current.run(options, delegate: _platformDelegate)
    }

    /// Tells the delegate and observers that launching is about to finish and
    /// then that it has. In between, the delegate is given what the
    /// application was started to open, all at once, and then the windows of
    /// a scene layer open. `run()` does this when the platform is up, and a
    /// second call does nothing.
    open func finishLaunching() {
        _beginLaunching()
        guard _launchStage == .begun else { return }
        _launchStage = .finished
        _announce(NSApplication.didFinishLaunchingNotification) { $0.applicationDidFinishLaunching($1) }
    }

    /// Launches as far as the windows, unless that has been done.
    func _beginLaunching() {
        guard _launchStage == .notLaunched else { return }
        _launchStage = .beginning
        _announce(NSApplication.willFinishLaunchingNotification) { $0.applicationWillFinishLaunching($1) }
        let urls = _launchURLs
        _launchURLs = []
        if !urls.isEmpty { _platformOpen(urls) }
        NSApplication._sceneOpenLaunchWindows?()
        _launchStage = .begun
    }

    open func stop(_ sender: Any?) { unimplemented() }

    /// Asks the delegate whether to quit, and quits unless it refuses. A
    /// delegate that answers `.terminateLater` is waited for: the loop keeps
    /// running until `reply(toApplicationShouldTerminate:)`.
    open func terminate(_ sender: Any?) {
        guard !_isAwaitingTerminationReply else { return }
        switch _delegate(for: "applicationShouldTerminate:")?.applicationShouldTerminate(self) ?? .terminateNow {
        case .terminateCancel: return
        case .terminateLater: _isAwaitingTerminationReply = true
        case .terminateNow: _terminateNow()
        }
    }

    /// Answers an `applicationShouldTerminate(_:)` that returned `.terminateLater`.
    open func reply(toApplicationShouldTerminate shouldTerminate: Bool) {
        guard _isAwaitingTerminationReply else { return }
        _isAwaitingTerminationReply = false
        if shouldTerminate { _terminateNow() }
    }

    /// Passes an event through the local event monitors and then to its
    /// window, or to the key window when it names none. A key-down is first
    /// offered to the window's views as a key equivalent.
    open func sendEvent(_ event: NSEvent) {
        let outer = _currentEvent
        _currentEvent = event
        defer { _currentEvent = outer }
        _eventsSinceUpdate = true
        guard let event = NSEvent._applyLocalMonitors(to: event) else {
            _eventWentUnhandled = false
            return
        }
        _currentEvent = event
        guard let window = event.window ?? _keyWindow else {
            _eventWentUnhandled = true
            return
        }
        // The main menu's key equivalents are not tried here: the platform's
        // menu bar matches its own shortcuts, after the views have had theirs.
        if event.type == .keyDown, window.performKeyEquivalent(with: event) {
            _eventWentUnhandled = false
            return
        }
        window.sendEvent(event)
    }

    /// Adds an event to the application's queue of posted events: at the
    /// front with `atStart`, otherwise at the back.
    ///
    /// The queue holds only what is posted here. `nextEvent(matching:until:inMode:dequeue:)`
    /// takes events from it; whatever nobody takes, the loop sends through
    /// `sendEvent(_:)` on its next turn, in order. Apple allows posting from
    /// other threads; here, as for the rest of the application, it is done
    /// on the main thread.
    open func postEvent(_ event: NSEvent, atStart: Bool) {
        if atStart { _postedEvents.insert(event, at: 0) } else { _postedEvents.append(event) }
        _schedulePostedEventDelivery()
    }

    /// The first event in the application's queue of posted events whose
    /// type is in `mask`, taken out of the queue if `deqFlag` is set, or nil
    /// if there is none by `expiration`. Events of other types stay where
    /// they are. An event taken out becomes `currentEvent`.
    ///
    /// This finds only events posted with `postEvent(_:atStart:)`. On a Mac
    /// the queue also holds the input the window server sends, and this is
    /// how a view can track the mouse by itself; here the platform's input
    /// arrives by callback, through `sendEvent(_:)`, and never reaches the
    /// queue, so this cannot return it.
    ///
    /// While nothing matches, the main run loop runs in `mode` until
    /// `expiration`: the timers and sources of that mode fire, and anything
    /// they post can end the wait. The loop's own turns, and with them its
    /// sending of posted events, wait until this returns. A nil expiration
    /// is `Date.distantPast`: no wait. A wait with no end, until
    /// `Date.distantFuture`, with nothing matching queued, traps: only the
    /// platform's input could end it, and that cannot reach it.
    open func nextEvent(matching mask: NSEvent.EventTypeMask, until expiration: Date?, inMode mode: RunLoop.Mode, dequeue deqFlag: Bool) -> NSEvent? {
        _nextPostedEvent(matching: mask, until: expiration, inMode: mode, dequeue: deqFlag)
    }

    /// Redisplays the windows whose views need it and tells observers that
    /// the windows were updated. The loop does this after handling events.
    open func updateWindows() {
        NotificationCenter.default.post(name: NSApplication.willUpdateNotification, object: self)
        _delegate(for: "applicationWillUpdate:")?
            .applicationWillUpdate(Notification(name: NSApplication.willUpdateNotification, object: self))
        for window in windows where window.isVisible {
            window.displayIfNeeded()
            window._announce(NSWindow.didUpdateNotification) { $0.windowDidUpdate($1) }
        }
        _delegate(for: "applicationDidUpdate:")?
            .applicationDidUpdate(Notification(name: NSApplication.didUpdateNotification, object: self))
        NotificationCenter.default.post(name: NSApplication.didUpdateNotification, object: self)
    }

    // MARK: Activation

    /// Brings the application forward. Windows activates windows, not
    /// applications, so this activates the main window, or failing that the
    /// key window or the last window shown. With no visible window the
    /// application becomes active by itself, if the system lets it, as it
    /// lets one the user has just started.
    open func activate(ignoringOtherApps flag: Bool) {
        guard let window = _mainWindow ?? _keyWindow ?? _orderedInWindows.last(where: { $0.isVisible }) else {
            if _didStartPlatform, !_isActive { Platform.current.activateWithoutWindow() }
            return
        }
        window._platformWindow?.show(activating: true)
        window._syncVisibility()
    }

    open func activate() { activate(ignoringOtherApps: false) }
    open func deactivate() { unimplemented() }

    /// Lets another application become active in the place of this one. It
    /// does so when it activates itself, or when it is activated with
    /// `NSRunningApplication.activate(from:options:)`.
    open func yieldActivation(to application: NSRunningApplication) {
        guard application.processIdentifier != -1 else { return }
        Platform.current.allowActivation(ofProgram: Int32(application.processIdentifier))
    }

    // MARK: Hiding

    /// Hides every window of the application, and the next application in
    /// line is activated, telling the delegate and observers before
    /// ("will hide") and after ("did hide"). Does nothing while hidden.
    ///
    /// Windows has no Dock and no hidden state for an application: each
    /// window that is on screen (or minimized) is hidden, so the
    /// application's taskbar buttons go, and the platform activates another
    /// application when the active window goes. The windows are kept, alive
    /// and remembered, until `unhide(_:)` shows them again; meanwhile they
    /// are not visible.
    open func hide(_ sender: Any?) {
        guard !_isHidden else { return }
        _announce(NSApplication.willHideNotification) { $0.applicationWillHide($1) }
        _isHidden = true
        let shown = _orderedInWindows
        _hiddenWindows = shown
        for window in shown {
            window._platformWindow?.hide()
            window._syncVisibility()
        }
        _announce(NSApplication.didHideNotification) { $0.applicationDidHide($1) }
    }

    /// Shows the windows that hiding took off the screen, then activates
    /// the application (`activate(ignoringOtherApps:)`), whether or not it
    /// was hidden: Apple's "makes the receiver active".
    open func unhide(_ sender: Any?) {
        unhideWithoutActivation()
        activate(ignoringOtherApps: false)
    }

    /// Shows again the windows that `hide(_:)` hid, minimized ones as
    /// minimized, without activating any, telling the delegate and
    /// observers before ("will unhide") and after ("did unhide"). Does
    /// nothing, and tells nobody, when the application is not hidden.
    open func unhideWithoutActivation() {
        guard _isHidden else { return }
        _announce(NSApplication.willUnhideNotification) { $0.applicationWillUnhide($1) }
        _isHidden = false
        let hidden = _hiddenWindows
        _hiddenWindows = []
        for window in hidden {
            guard let platformWindow = window._platformWindow else { continue }
            platformWindow.show(activating: false)
            window._syncVisibility()
        }
        _announce(NSApplication.didUnhideNotification) { $0.applicationDidUnhide($1) }
    }

    open func hideOtherApplications(_ sender: Any?) { unimplemented() }
    open func unhideAllApplications(_ sender: Any?) { unimplemented() }

    open func miniaturizeAll(_ sender: Any?) {
        for window in windows where window.isVisible { window.miniaturize(sender) }
    }

    open func arrangeInFront(_ sender: Any?) { unimplemented() }
    /// Shows the standard About panel. See `Panels/AboutPanel.swift`.
    open func orderFrontStandardAboutPanel(_ sender: Any?) { orderFrontStandardAboutPanel(options: [:]) }
    open func orderFrontColorPanel(_ sender: Any?) { NSColorPanel.shared.orderFront(sender) }
    open func showHelp(_ sender: Any?) { unimplemented() }
    /// Starts a request for the user's attention, and returns its number,
    /// to cancel it with. An app that is active has the user's attention:
    /// nothing is asked, and the number is zero.
    ///
    /// A Mac bounces the app's Dock icon, once for an informational request
    /// and until the app is active for a critical one. Here the taskbar
    /// button of one of the app's windows flashes, the main window's if it
    /// has one, a few times or until the window is in front, and stays lit
    /// while a request stands. The app's becoming active ends every request.
    @discardableResult
    open func requestUserAttention(_ requestType: RequestUserAttentionType) -> Int {
        guard !isActive else { return 0 }
        let wasCritical = _attentionRequests.values.contains(.criticalRequest)
        _lastAttentionRequest += 1
        _attentionRequests[_lastAttentionRequest] = requestType
        // A critical request already flashes for as long as this one would.
        if !wasCritical { _showAttentionRequests() }
        return _lastAttentionRequest
    }

    /// Cancels a request for the user's attention. A number that is no
    /// standing request's is ignored.
    open func cancelUserAttentionRequest(_ request: Int) {
        guard let cancelled = _attentionRequests.removeValue(forKey: request) else { return }
        // What is shown changes only when the most urgent request goes.
        if cancelled == .criticalRequest || _attentionRequests.isEmpty { _showAttentionRequests() }
    }

    /// Shows the most urgent request that stands on a window's taskbar
    /// button, or takes back what was shown when none does.
    func _showAttentionRequests() {
        let attention: PlatformAttention? = _attentionRequests.values.contains(.criticalRequest) ? .critical
            : _attentionRequests.isEmpty ? nil : .informational
        guard let attention else {
            _attentionWindow?._platformWindow?.requestAttention(nil)
            _attentionWindow = nil
            return
        }
        let onTaskbar: (NSWindow) -> Bool = { $0._platformWindow != nil && ($0.isVisible || $0.isMiniaturized) }
        var candidates = [_attentionWindow, _mainWindow, _keyWindow].compactMap { $0 }
        candidates += _orderedInWindows.reversed()
        guard let window = candidates.first(where: onTaskbar) else { return }
        if window !== _attentionWindow { _attentionWindow?._platformWindow?.requestAttention(nil) }
        _attentionWindow = window
        window._platformWindow?.requestAttention(attention)
    }

    // MARK: Modal sessions

    @discardableResult
    open func runModal(for window: NSWindow) -> ModalResponse { unimplemented() }
    open func stopModal() { unimplemented() }
    open func stopModal(withCode returnCode: ModalResponse) { unimplemented() }
    open func abortModal() { unimplemented() }

    // MARK: Action messages

    /// Sends `action` to `target`, or, when `target` is nil, to the first
    /// object along the responder chain that implements it.
    ///
    /// Returns whether an object received the message.
    @discardableResult
    open func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        guard let receiver = self.target(forAction: action, to: target, from: sender) else { return false }
        return _objcSend(receiver as AnyObject, action, [sender]).wasHandled
    }

    /// The object that would receive `action`: `target` if it implements the
    /// action, otherwise the first implementer along the responder chain.
    ///
    /// The chain is the key window's first responder and its next responders,
    /// the key window's delegate, the same for the main window, the
    /// application, and the application's delegate.
    open func target(forAction action: Selector, to target: Any?, from sender: Any?) -> Any? {
        if let target {
            return _objcResponds(target as AnyObject, to: action) ? target : nil
        }
        for candidate in _actionChain() where _objcResponds(candidate, to: action) {
            return candidate
        }
        return nil
    }

    open func target(forAction action: Selector) -> Any? {
        target(forAction: action, to: nil, from: nil)
    }

    private func _actionChain() -> [AnyObject] {
        var chain: [AnyObject] = []
        func append(_ window: NSWindow?) {
            guard let window else { return }
            var responder = window.firstResponder
            while let current = responder {
                chain.append(current)
                responder = current.nextResponder
            }
            if !chain.contains(where: { $0 === window }) { chain.append(window) }
            if let delegate = window.delegate { chain.append(delegate) }
        }
        let key = keyWindow
        // A popover shown in the key window whose views hold the keyboard
        // focus is where the user is typing, as a Mac's popover window is
        // key then (Panels/Popovers.swift).
        append(key?._popoverHoldingFocus)
        append(key)
        if let main = mainWindow, main !== key { append(main) }
        chain.append(self)
        if let delegate { chain.append(delegate) }
        return chain
    }
}

/// Receives the application's life-cycle notifications and decides how it
/// opens files and terminates.
///
/// Every requirement is optional in Apple's protocol. Here each has a default
/// implementation that does what AppKit does when the method is absent.
@preconcurrency @MainActor public protocol NSApplicationDelegate: NSObjectProtocol {
    func applicationWillFinishLaunching(_ notification: Notification)
    func applicationDidFinishLaunching(_ notification: Notification)
    func applicationWillBecomeActive(_ notification: Notification)
    func applicationDidBecomeActive(_ notification: Notification)
    func applicationWillResignActive(_ notification: Notification)
    func applicationDidResignActive(_ notification: Notification)
    func applicationWillHide(_ notification: Notification)
    func applicationDidHide(_ notification: Notification)
    func applicationWillUnhide(_ notification: Notification)
    func applicationDidUnhide(_ notification: Notification)
    func applicationWillUpdate(_ notification: Notification)
    func applicationDidUpdate(_ notification: Notification)
    func applicationWillTerminate(_ notification: Notification)
    func applicationDidChangeScreenParameters(_ notification: Notification)
    func applicationDidChangeOcclusionState(_ notification: Notification)
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu?
    func application(_ application: NSApplication, open urls: [URL])
    func application(_ sender: NSApplication, openFile filename: String) -> Bool
    func application(_ sender: NSApplication, openFiles filenames: [String])
    func application(_ application: NSApplication, willPresentError error: Error) -> Error
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool
}

extension NSApplicationDelegate {
    public func applicationWillFinishLaunching(_ notification: Notification) {}
    public func applicationDidFinishLaunching(_ notification: Notification) {}
    public func applicationWillBecomeActive(_ notification: Notification) {}
    public func applicationDidBecomeActive(_ notification: Notification) {}
    public func applicationWillResignActive(_ notification: Notification) {}
    public func applicationDidResignActive(_ notification: Notification) {}
    public func applicationWillHide(_ notification: Notification) {}
    public func applicationDidHide(_ notification: Notification) {}
    public func applicationWillUnhide(_ notification: Notification) {}
    public func applicationDidUnhide(_ notification: Notification) {}
    public func applicationWillUpdate(_ notification: Notification) {}
    public func applicationDidUpdate(_ notification: Notification) {}
    public func applicationWillTerminate(_ notification: Notification) {}
    public func applicationDidChangeScreenParameters(_ notification: Notification) {}
    public func applicationDidChangeOcclusionState(_ notification: Notification) {}
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { .terminateNow }
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { true }
    public func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { true }
    public func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool { false }
    public func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { nil }
    public func application(_ application: NSApplication, open urls: [URL]) {}
    public func application(_ sender: NSApplication, openFile filename: String) -> Bool { false }
    public func application(_ sender: NSApplication, openFiles filenames: [String]) {}
    public func application(_ application: NSApplication, willPresentError error: Error) -> Error { error }
    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { false }
}

/// The application's icon in the Dock; on Windows, its taskbar button.
@preconcurrency @MainActor open class NSDockTile: NSObject {
    /// A short label over the taskbar button, as over the Dock icon. Nil or
    /// empty for none.
    open var badgeLabel: String? {
        didSet { if badgeLabel != oldValue { _pushBadge() } }
    }

    open var contentView: NSView?

    /// Whether the badge is shown.
    open var showsApplicationBadge: Bool = true {
        didSet { if showsApplicationBadge != oldValue { _pushBadge() } }
    }

    open var size: NSSize { unimplemented() }

    /// Redraws the tile from the application icon or the content view.
    ///
    /// There is no Dock. The taskbar button shows the application icon,
    /// which reaches the platform when it is set; a content view is not
    /// shown, so redrawing has nothing more to do.
    open func display() {}

    /// The badge as the platform shows it, once the platform has started;
    /// until then it waits for `_pushBadge()` at launch.
    func _pushBadge() {
        guard NSApplication.shared._didStartPlatform else { return }
        let label = showsApplicationBadge ? badgeLabel : nil
        Platform.current.badgeLabel = label?.isEmpty == false ? label : nil
    }
}

/// Access to system services: opening files, icons, power and accessibility
/// settings.
open class NSWorkspace: NSObject {
    public struct IconCreationOptions: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let excludeQuickDrawElementsIconCreationOption = IconCreationOptions(rawValue: 1 << 1)
        public static let exclude10_4ElementsIconCreationOption = IconCreationOptions(rawValue: 1 << 2)
    }

    public static let willSleepNotification = NSNotification.Name("NSWorkspaceWillSleepNotification")
    public static let didWakeNotification = NSNotification.Name("NSWorkspaceDidWakeNotification")
    public static let screensDidSleepNotification = NSNotification.Name("NSWorkspaceScreensDidSleepNotification")
    public static let screensDidWakeNotification = NSNotification.Name("NSWorkspaceScreensDidWakeNotification")
    public static let willPowerOffNotification = NSNotification.Name("NSWorkspaceWillPowerOffNotification")
    public static let sessionDidBecomeActiveNotification = NSNotification.Name("NSWorkspaceSessionDidBecomeActiveNotification")
    public static let sessionDidResignActiveNotification = NSNotification.Name("NSWorkspaceSessionDidResignActiveNotification")
    public static let activeSpaceDidChangeNotification = NSNotification.Name("NSWorkspaceActiveSpaceDidChangeNotification")
    /// A disk was connected, or a volume was given a drive letter. The user
    /// info has where it is and its name.
    public static let didMountNotification = NSNotification.Name("NSWorkspaceDidMountNotification")
    /// A volume is gone. The user info has where it was.
    public static let didUnmountNotification = NSNotification.Name("NSWorkspaceDidUnmountNotification")
    /// The key of the URL a volume is or was mounted at.
    public static let volumeURLUserInfoKey = "NSWorkspaceVolumeURLKey"
    /// The key of a volume's name.
    public static let localizedVolumeNameUserInfoKey = "NSWorkspaceVolumeLocalizedNameKey"
    public static let accessibilityDisplayOptionsDidChangeNotification = NSNotification.Name("NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification")

    private static let _shared = NSWorkspace()

    open class var shared: NSWorkspace { _shared }

    /// The center that workspace notifications, such as sleep and wake, are
    /// posted to. It is separate from the default center.
    public let notificationCenter = NotificationCenter()

    /// Opens a file, folder or URL with the application registered for it.
    @discardableResult
    open func open(_ url: URL) -> Bool {
        _onMain { Platform.current.open(url) }
    }

    /// Shows files in the file manager with them selected. File Explorer
    /// selects one file per window, so each file is revealed on its own.
    open func activateFileViewerSelecting(_ fileURLs: [URL]) {
        _onMain {
            for url in fileURLs where url.isFileURL { _ = Platform.current.revealInFileManager(_wsuFileSystemURL(url).path) }
        }
    }

    /// Shows a file in the file manager with it selected, or opens the root
    /// folder when no file is named.
    @discardableResult
    open func selectFile(_ fullPath: String?, inFileViewerRootedAtPath rootFullPath: String) -> Bool {
        _onMain {
            // App code passes paths in a Mac app's form (`/C:/...`); the
            // platform takes Windows' (Docs/path-form.md).
            if let fullPath { return Platform.current.revealInFileManager(_wsuWin32Path(fullPath)) }
            return Platform.current.open(URL(fileURLWithPath: _wsuWin32Path(rootFullPath)))
        }
    }

    /// The icon the system shows for a file, at the 32 points of an AppKit
    /// file icon. An application's is the program's own.
    open func icon(forFile fullPath: String) -> NSImage {
        if let icon = _applicationIcon(forFile: fullPath) { return icon }
        guard let icon = _onMain({ Platform.current.makeFileIcon(forPath: _wsuWin32Path(fullPath), pointSize: 32) }) else {
            unimplemented("an icon for a file the platform has none for")
        }
        return NSImage(_platformImage: icon)
    }

    /// The icon the system shows for files of a type, at the 32 points of
    /// an AppKit file icon.
    open func icon(for contentType: UTType) -> NSImage { _icon(for: contentType) }

    /// Gives a file or folder a custom icon, or removes it when `image` is nil.
    @discardableResult
    open func setIcon(_ image: NSImage?, forFile fullPath: String, options: IconCreationOptions = []) -> Bool {
        unimplemented()
    }

    // Applications: NSWorkspaceApplications.swift, Docs/applications.md.

    /// The application with a bundle identifier, or nil when none has it.
    open func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? {
        _urlsForApplications(withBundleIdentifier: bundleIdentifier).first
    }

    /// Every application with a bundle identifier.
    open func urlsForApplications(withBundleIdentifier bundleIdentifier: String) -> [URL] {
        _urlsForApplications(withBundleIdentifier: bundleIdentifier)
    }

    /// The application the system opens a URL with: for a file, the user's
    /// default for files of its extension. Nil when there is none.
    open func urlForApplication(toOpen url: URL) -> URL? { _applications(toOpen: url).default }

    /// The applications that can open a URL, the default first.
    open func urlsForApplications(toOpen url: URL) -> [URL] { _applications(toOpen: url).all }

    /// The application the system opens files of a type with.
    open func urlForApplication(toOpen contentType: UTType) -> URL? { _applications(toOpen: contentType).default }

    /// The applications that can open files of a type, the default first.
    open func urlsForApplications(toOpen contentType: UTType) -> [URL] { _applications(toOpen: contentType).all }

    /// Opens URLs with an application. The handler, when there is one, is
    /// called on a concurrent queue with the application or the error.
    open func open(_ urls: [URL], withApplicationAt applicationURL: URL, configuration: OpenConfiguration,
                   completionHandler: ((NSRunningApplication?, (any Error)?) -> Void)? = nil) {
        _complete(_onMain { _open(urls, withApplicationAt: applicationURL, configuration: configuration) }, completionHandler)
    }

    /// Opens URLs with an application, and returns the application.
    @MainActor @discardableResult
    open func open(_ urls: [URL], withApplicationAt applicationURL: URL, configuration: OpenConfiguration) async throws
        -> NSRunningApplication {
        try _open(urls, withApplicationAt: applicationURL, configuration: configuration).get()
    }

    /// Opens a URL with the application the system opens it with.
    open func open(_ url: URL, configuration: OpenConfiguration,
                   completionHandler: ((NSRunningApplication?, (any Error)?) -> Void)? = nil) {
        _complete(_onMain { _open(url, configuration: configuration) }, completionHandler)
    }

    /// Opens a URL with the application the system opens it with, and
    /// returns the application.
    @MainActor @discardableResult
    open func open(_ url: URL, configuration: OpenConfiguration) async throws -> NSRunningApplication {
        try _open(url, configuration: configuration).get()
    }

    /// Starts an application, or brings it forward when it is running.
    open func openApplication(at applicationURL: URL, configuration: OpenConfiguration,
                              completionHandler: ((NSRunningApplication?, (any Error)?) -> Void)? = nil) {
        _complete(_onMain { _open([], withApplicationAt: applicationURL, configuration: configuration) }, completionHandler)
    }

    /// Starts an application, or brings it forward when it is running, and
    /// returns it.
    @MainActor @discardableResult
    open func openApplication(at applicationURL: URL, configuration: OpenConfiguration) async throws -> NSRunningApplication {
        try _open([], withApplicationAt: applicationURL, configuration: configuration).get()
    }

    open var accessibilityDisplayShouldReduceMotion: Bool { _SystemLook.current.reducesMotion }
    open var accessibilityDisplayShouldReduceTransparency: Bool { unimplemented() }
    open var accessibilityDisplayShouldIncreaseContrast: Bool { _SystemLook.current.isHighContrast }
    open var accessibilityDisplayShouldDifferentiateWithoutColor: Bool { unimplemented() }
    /// Whether a screen reader runs: Narrator, or another that tells Windows
    /// that it does (Runtime/ScreenReader.swift).
    open var isVoiceOverEnabled: Bool { _onMain { _ScreenReader.isRunning } }
}

/// A display attached to the computer.
open class NSScreen: NSObject {
    /// The values the platform layer supplies for a display.
    public init(_frame frame: NSRect, visibleFrame: NSRect, backingScaleFactor: CGFloat, localizedName: String) {
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.backingScaleFactor = backingScaleFactor
        self.localizedName = localizedName
        super.init()
    }

    /// The screen with the key window, or the primary screen when no window
    /// is key.
    open class var main: NSScreen? {
        _onMain { NSApplication.shared.keyWindow?.screen } ?? screens.first
    }

    /// Every screen; the first is the primary one, whose bottom-left corner
    /// is the origin of screen coordinates.
    open class var screens: [NSScreen] {
        let infos = _onMain { Platform.current.screens }
        _cacheLock.lock()
        defer { _cacheLock.unlock() }
        if infos != _cachedInfos {
            let primary = _NSGeometry.primaryScreenFrame(infos)
            // The primary screen first, then the others in the platform's order.
            let ordered = infos.filter(\.isPrimary) + infos.filter { !$0.isPrimary }
            _cachedScreens = ordered.enumerated().map { index, info in
                NSScreen(_frame: _NSGeometry.appKitScreenRect(info.frame, primary: primary),
                         visibleFrame: _NSGeometry.appKitScreenRect(info.workArea, primary: primary),
                         backingScaleFactor: CGFloat(info.scale),
                         // The platform does not name its screens.
                         localizedName: index == 0 ? "Display" : "Display \(index + 1)")
            }
            _cachedInfos = infos
        }
        return _cachedScreens
    }

    /// The screen with the most colours. The platform does not report colour
    /// depth, so this is the primary screen.
    open class var deepest: NSScreen? { screens.first }

    private static let _cacheLock = NSLock()
    private nonisolated(unsafe) static var _cachedInfos: [ScreenInfo] = []
    private nonisolated(unsafe) static var _cachedScreens: [NSScreen] = []

    /// The screen that shows most of a rectangle in screen coordinates, or
    /// nil when none shows any of it.
    static func _screen(showing rect: NSRect) -> NSScreen? {
        var best: (screen: NSScreen, area: CGFloat)?
        for screen in screens {
            let overlap = screen.frame.intersection(rect)
            guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { continue }
            let area = overlap.width * overlap.height
            if best == nil || area > best!.area { best = (screen, area) }
        }
        return best?.screen
    }

    public static let colorSpaceDidChangeNotification = NSNotification.Name("NSScreenColorSpaceDidChangeNotification")

    /// The screen's rectangle in the global coordinate space.
    public let frame: NSRect

    /// The part of the screen not taken by system bars.
    public let visibleFrame: NSRect

    public let backingScaleFactor: CGFloat
    public let localizedName: String

    open var colorSpace: NSColorSpace? { unimplemented() }
    open var maximumFramesPerSecond: Int { unimplemented() }
    open var safeAreaInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }

    open func convertRectToBacking(_ rect: NSRect) -> NSRect {
        NSRect(x: rect.minX * backingScaleFactor, y: rect.minY * backingScaleFactor,
               width: rect.width * backingScaleFactor, height: rect.height * backingScaleFactor)
    }

    open func convertRectFromBacking(_ rect: NSRect) -> NSRect {
        NSRect(x: rect.minX / backingScaleFactor, y: rect.minY / backingScaleFactor,
               width: rect.width / backingScaleFactor, height: rect.height / backingScaleFactor)
    }

    /// The rectangle, in screen coordinates, with its edges moved onto the
    /// screen's pixels as `options` says.
    open func backingAlignedRect(_ rect: NSRect, options: AlignmentOptions = []) -> NSRect {
        convertRectFromBacking(NSIntegralRectWithOptions(convertRectToBacking(rect), options))
    }
}
