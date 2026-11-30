import ShimSupport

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
        return application
    }

    open weak var delegate: (any NSApplicationDelegate)?

    // MARK: State the system reports
    //
    // The platform layer sets the underscored properties.

    public var _isActive = false
    public var _isHidden = false
    public var _isRunning = false
    public var _currentEvent: NSEvent?
    public var _occlusionState: OcclusionState = []
    var _windows: [_WeakWindow] = []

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

    open var keyWindow: NSWindow? { windows.first { $0.isKeyWindow } }
    open var mainWindow: NSWindow? { windows.first { $0.isMainWindow } }
    open var modalWindow: NSWindow? { unimplemented() }

    open func window(withWindowNumber windowNum: Int) -> NSWindow? {
        windows.first { $0.windowNumber == windowNum }
    }

    // MARK: Configuration

    open var mainMenu: NSMenu?
    open var windowsMenu: NSMenu?
    open var helpMenu: NSMenu?
    open var servicesMenu: NSMenu?
    open var applicationIconImage: NSImage!
    open var appearance: NSAppearance?
    open var presentationOptions: PresentationOptions = []
    open var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection = .leftToRight

    /// The application's own appearance, or the system's when none is set.
    open var effectiveAppearance: NSAppearance { appearance ?? NSAppearance.currentDrawing() }

    public let dockTile = NSDockTile()

    private var _activationPolicy: ActivationPolicy = .regular

    open func activationPolicy() -> ActivationPolicy { _activationPolicy }

    @discardableResult
    open func setActivationPolicy(_ activationPolicy: ActivationPolicy) -> Bool {
        _activationPolicy = activationPolicy
        return true
    }

    // MARK: The event loop

    open func run() { unimplemented() }
    open func finishLaunching() { unimplemented() }
    open func stop(_ sender: Any?) { unimplemented() }
    open func terminate(_ sender: Any?) { unimplemented() }

    /// Answers an `applicationShouldTerminate(_:)` that returned `.terminateLater`.
    open func reply(toApplicationShouldTerminate shouldTerminate: Bool) { unimplemented() }

    open func sendEvent(_ event: NSEvent) { unimplemented() }
    open func postEvent(_ event: NSEvent, atStart: Bool) { unimplemented() }

    open func nextEvent(matching mask: NSEvent.EventTypeMask, until expiration: Date?, inMode mode: RunLoop.Mode, dequeue deqFlag: Bool) -> NSEvent? {
        unimplemented()
    }

    open func updateWindows() { unimplemented() }

    // MARK: Activation

    open func activate(ignoringOtherApps flag: Bool) { unimplemented() }
    open func activate() { unimplemented() }
    open func deactivate() { unimplemented() }
    open func hide(_ sender: Any?) { unimplemented() }
    open func unhide(_ sender: Any?) { unimplemented() }
    open func hideOtherApplications(_ sender: Any?) { unimplemented() }
    open func unhideAllApplications(_ sender: Any?) { unimplemented() }
    open func miniaturizeAll(_ sender: Any?) { unimplemented() }
    open func arrangeInFront(_ sender: Any?) { unimplemented() }
    open func orderFrontStandardAboutPanel(_ sender: Any?) { unimplemented() }
    open func orderFrontColorPanel(_ sender: Any?) { unimplemented() }
    open func showHelp(_ sender: Any?) { unimplemented() }
    @discardableResult
    open func requestUserAttention(_ requestType: RequestUserAttentionType) -> Int { unimplemented() }
    open func cancelUserAttentionRequest(_ request: Int) { unimplemented() }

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
    open var badgeLabel: String?
    open var contentView: NSView?
    open var showsApplicationBadge: Bool = true
    open var size: NSSize { unimplemented() }

    /// Redraws the tile from the application icon or the content view.
    open func display() { unimplemented() }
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
    public static let accessibilityDisplayOptionsDidChangeNotification = NSNotification.Name("NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification")

    private static let _shared = NSWorkspace()

    open class var shared: NSWorkspace { _shared }

    /// The center that workspace notifications, such as sleep and wake, are
    /// posted to. It is separate from the default center.
    public let notificationCenter = NotificationCenter()

    /// Opens a file, folder or URL with the application registered for it.
    @discardableResult
    open func open(_ url: URL) -> Bool { unimplemented() }

    /// Shows files in the file manager with them selected.
    open func activateFileViewerSelecting(_ fileURLs: [URL]) { unimplemented() }

    @discardableResult
    open func selectFile(_ fullPath: String?, inFileViewerRootedAtPath rootFullPath: String) -> Bool { unimplemented() }

    open func icon(forFile fullPath: String) -> NSImage { unimplemented() }

    /// Gives a file or folder a custom icon, or removes it when `image` is nil.
    @discardableResult
    open func setIcon(_ image: NSImage?, forFile fullPath: String, options: IconCreationOptions = []) -> Bool {
        unimplemented()
    }

    open func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? { unimplemented() }
    open func urlForApplication(toOpen url: URL) -> URL? { unimplemented() }

    open var accessibilityDisplayShouldReduceMotion: Bool { unimplemented() }
    open var accessibilityDisplayShouldReduceTransparency: Bool { unimplemented() }
    open var accessibilityDisplayShouldIncreaseContrast: Bool { unimplemented() }
    open var accessibilityDisplayShouldDifferentiateWithoutColor: Bool { unimplemented() }
    open var isVoiceOverEnabled: Bool { unimplemented() }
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

    /// The screen with the key window.
    open class var main: NSScreen? { unimplemented() }

    /// Every screen; the first holds the menu bar.
    open class var screens: [NSScreen] { unimplemented() }

    open class var deepest: NSScreen? { unimplemented() }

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
}
