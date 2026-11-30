import ShimSupport

/// Gives `NSWindow` a `delegate` that a subclass can redeclare with another
/// type.
///
/// In Objective-C, `NSSavePanel` redeclares `delegate` as an
/// `NSOpenSavePanelDelegate`: one slot, seen through two protocols. Swift does
/// not let a subclass declare a property with a superclass property's name
/// and a different type. A member of a protocol extension can be shadowed by
/// a class member, though, and the type checker prefers the class member. So
/// `NSWindow.delegate` lives in an extension of this protocol, and
/// `NSSavePanel.delegate` in the class. The cost is that `NSWindow.delegate`
/// cannot be overridden.
@preconcurrency @MainActor public protocol _NSWindowDelegateSlot: AnyObject {}

extension _NSWindowDelegateSlot where Self: NSWindow {
    /// The object that is told about, and can veto, changes to the window.
    public var delegate: (any NSWindowDelegate)? {
        get { _delegateSlot as? NSWindowDelegate }
        set { _delegateSlot = newValue }
    }

    /// Observes a property for changes.
    ///
    /// On macOS this is Foundation's key-value observing, which every
    /// `NSObject` has. Windows has no Objective-C runtime to supply it, so it
    /// is declared where Mac code uses it.
    public func observe<Value>(
        _ keyPath: KeyPath<Self, Value>,
        options: NSKeyValueObservingOptions = [],
        changeHandler: @escaping (Self, NSKeyValueObservedChange<Value>) -> Void
    ) -> NSKeyValueObservation {
        unimplemented()
    }
}

/// A window on screen: a frame, a tree of views, and a first responder.
///
/// The view tree, the frame and the first responder are kept here. Ordering,
/// key status, closing and everything else the window server does call into
/// the platform layer.
@preconcurrency @MainActor open class NSWindow: NSResponder, NSUserInterfaceItemIdentification,
    NSAppearanceCustomization, _NSWindowDelegateSlot
{
    // MARK: Types

    public struct StyleMask: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }

        public static let borderless: StyleMask = []
        public static let titled = StyleMask(rawValue: 1 << 0)
        public static let closable = StyleMask(rawValue: 1 << 1)
        public static let miniaturizable = StyleMask(rawValue: 1 << 2)
        public static let resizable = StyleMask(rawValue: 1 << 3)
        public static let utilityWindow = StyleMask(rawValue: 1 << 4)
        public static let docModalWindow = StyleMask(rawValue: 1 << 6)
        public static let nonactivatingPanel = StyleMask(rawValue: 1 << 7)
        public static let unifiedTitleAndToolbar = StyleMask(rawValue: 1 << 12)
        public static let hudWindow = StyleMask(rawValue: 1 << 13)
        public static let fullScreen = StyleMask(rawValue: 1 << 14)
        public static let fullSizeContentView = StyleMask(rawValue: 1 << 15)
    }

    public enum BackingStoreType: UInt, Sendable {
        case retained = 0
        case nonretained = 1
        case buffered = 2
    }

    public struct Level: RawRepresentable, Hashable, Comparable, Sendable {
        public var rawValue: Int
        public init(_ rawValue: Int) { self.rawValue = rawValue }
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }

        public static let normal = Level(0)
        public static let floating = Level(3)
        public static let submenu = Level(3)
        public static let tornOffMenu = Level(3)
        public static let modalPanel = Level(8)
        public static let mainMenu = Level(24)
        public static let statusBar = Level(25)
        public static let popUpMenu = Level(101)
        public static let screenSaver = Level(1000)
    }

    public struct CollectionBehavior: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }

        public static let canJoinAllSpaces = CollectionBehavior(rawValue: 1 << 0)
        public static let moveToActiveSpace = CollectionBehavior(rawValue: 1 << 1)
        public static let managed = CollectionBehavior(rawValue: 1 << 2)
        public static let transient = CollectionBehavior(rawValue: 1 << 3)
        public static let stationary = CollectionBehavior(rawValue: 1 << 4)
        public static let participatesInCycle = CollectionBehavior(rawValue: 1 << 5)
        public static let ignoresCycle = CollectionBehavior(rawValue: 1 << 6)
        public static let fullScreenPrimary = CollectionBehavior(rawValue: 1 << 7)
        public static let fullScreenAuxiliary = CollectionBehavior(rawValue: 1 << 8)
        public static let fullScreenNone = CollectionBehavior(rawValue: 1 << 9)
        public static let fullScreenAllowsTiling = CollectionBehavior(rawValue: 1 << 11)
        public static let fullScreenDisallowsTiling = CollectionBehavior(rawValue: 1 << 12)
        public static let primary = CollectionBehavior(rawValue: 1 << 16)
        public static let auxiliary = CollectionBehavior(rawValue: 1 << 17)
        public static let canJoinAllApplications = CollectionBehavior(rawValue: 1 << 18)
    }

    public enum OrderingMode: Int, Sendable {
        case above = 1
        case below = -1
        case out = 0
    }

    public enum ButtonType: UInt, Sendable {
        case closeButton = 0
        case miniaturizeButton = 1
        case zoomButton = 2
        case toolbarButton = 3
        case documentIconButton = 4
        case documentVersionsButton = 6
    }

    public enum TabbingMode: Int, Sendable {
        case automatic = 0
        case preferred = 1
        case disallowed = 2
    }

    public enum TitleVisibility: Int, Sendable {
        case visible = 0
        case hidden = 1
    }

    public enum AnimationBehavior: Int, Sendable {
        case `default` = 0
        case none = 2
        case documentWindow = 3
        case utilityWindow = 4
        case alertPanel = 5
    }

    public struct OcclusionState: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let visible = OcclusionState(rawValue: 1 << 1)
    }

    public typealias FrameAutosaveName = String

    // MARK: Notifications

    public nonisolated static let didBecomeKeyNotification = NSNotification.Name("NSWindowDidBecomeKeyNotification")
    public nonisolated static let didResignKeyNotification = NSNotification.Name("NSWindowDidResignKeyNotification")
    public nonisolated static let didBecomeMainNotification = NSNotification.Name("NSWindowDidBecomeMainNotification")
    public nonisolated static let didResignMainNotification = NSNotification.Name("NSWindowDidResignMainNotification")
    public nonisolated static let willCloseNotification = NSNotification.Name("NSWindowWillCloseNotification")
    public nonisolated static let willMoveNotification = NSNotification.Name("NSWindowWillMoveNotification")
    public nonisolated static let didMoveNotification = NSNotification.Name("NSWindowDidMoveNotification")
    public nonisolated static let didResizeNotification = NSNotification.Name("NSWindowDidResizeNotification")
    public nonisolated static let willMiniaturizeNotification = NSNotification.Name("NSWindowWillMiniaturizeNotification")
    public nonisolated static let didMiniaturizeNotification = NSNotification.Name("NSWindowDidMiniaturizeNotification")
    public nonisolated static let didDeminiaturizeNotification = NSNotification.Name("NSWindowDidDeminiaturizeNotification")
    public nonisolated static let didExposeNotification = NSNotification.Name("NSWindowDidExposeNotification")
    public nonisolated static let didUpdateNotification = NSNotification.Name("NSWindowDidUpdateNotification")
    public nonisolated static let didChangeScreenNotification = NSNotification.Name("NSWindowDidChangeScreenNotification")
    public nonisolated static let didChangeBackingPropertiesNotification = NSNotification.Name("NSWindowDidChangeBackingPropertiesNotification")
    public nonisolated static let didChangeOcclusionStateNotification = NSNotification.Name("NSWindowDidChangeOcclusionStateNotification")
    public nonisolated static let willStartLiveResizeNotification = NSNotification.Name("NSWindowWillStartLiveResizeNotification")
    public nonisolated static let didEndLiveResizeNotification = NSNotification.Name("NSWindowDidEndLiveResizeNotification")
    public nonisolated static let willEnterFullScreenNotification = NSNotification.Name("NSWindowWillEnterFullScreenNotification")
    public nonisolated static let didEnterFullScreenNotification = NSNotification.Name("NSWindowDidEnterFullScreenNotification")
    public nonisolated static let willExitFullScreenNotification = NSNotification.Name("NSWindowWillExitFullScreenNotification")
    public nonisolated static let didExitFullScreenNotification = NSNotification.Name("NSWindowDidExitFullScreenNotification")
    public nonisolated static let willBeginSheetNotification = NSNotification.Name("NSWindowWillBeginSheetNotification")
    public nonisolated static let didEndSheetNotification = NSNotification.Name("NSWindowDidEndSheetNotification")

    // MARK: Creating a window

    public init(contentRect: NSRect, styleMask style: StyleMask, backing backingStoreType: BackingStoreType, defer flag: Bool) {
        styleMask = style
        backingType = backingStoreType
        _frame = NSWindow.frameRect(forContentRect: contentRect, styleMask: style)
        NSWindow._lastWindowNumber += 1
        windowNumber = NSWindow._lastWindowNumber
        super.init()
        _frameView.frame = NSRect(origin: .zero, size: _frame.size)
        _frameView.nextResponder = self
        _frameView._setWindow(self)
        contentView = NSView(frame: NSRect(origin: .zero, size: contentRect.size))
        NSApplication.shared._windows.append(_WeakWindow(self))
    }

    public convenience init(contentRect: NSRect, styleMask style: StyleMask, backing backingStoreType: BackingStoreType, defer flag: Bool, screen: NSScreen?) {
        self.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        _screen = screen
    }

    /// A titled window with an empty content rectangle.
    public convenience override init() {
        self.init(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    }

    /// Windows are never decoded from archives; use `init(contentRect:styleMask:backing:defer:)`.
    @available(*, unavailable)
    public required init?(coder: NSCoder) { unimplemented() }

    private static var _lastWindowNumber = 0

    // MARK: Chrome metrics

    /// The height of the title bar the platform draws for a window style. The
    /// platform layer sets this; until it does, only borderless windows can
    /// be measured.
    public static var _titlebarHeight: ((StyleMask) -> CGFloat)?

    private static func _chromeHeight(_ style: StyleMask) -> CGFloat {
        guard style.contains(.titled) else { return 0 }
        guard let measure = _titlebarHeight else { unimplemented("title bar metrics for a titled window") }
        return measure(style)
    }

    open class func frameRect(forContentRect cRect: NSRect, styleMask style: StyleMask) -> NSRect {
        NSRect(x: cRect.minX, y: cRect.minY, width: cRect.width, height: cRect.height + _chromeHeight(style))
    }

    open class func contentRect(forFrameRect fRect: NSRect, styleMask style: StyleMask) -> NSRect {
        NSRect(x: fRect.minX, y: fRect.minY, width: fRect.width, height: max(0, fRect.height - _chromeHeight(style)))
    }

    open func frameRect(forContentRect contentRect: NSRect) -> NSRect {
        NSWindow.frameRect(forContentRect: contentRect, styleMask: styleMask)
    }

    open func contentRect(forFrameRect frameRect: NSRect) -> NSRect {
        NSWindow.contentRect(forFrameRect: frameRect, styleMask: styleMask)
    }

    /// The part of the window that the title bar does not cover, in window
    /// coordinates.
    open var contentLayoutRect: NSRect {
        NSRect(origin: .zero, size: contentRect(forFrameRect: _frame).size)
    }

    // MARK: Configuration

    open var styleMask: StyleMask
    open var backingType: BackingStoreType
    public let windowNumber: Int
    open var title: String = ""
    open var subtitle: String = ""
    open var titleVisibility: TitleVisibility = .visible
    open var titlebarAppearsTransparent: Bool = false
    open var representedURL: URL?
    open var isDocumentEdited: Bool = false
    open var identifier: NSUserInterfaceItemIdentifier?
    open var level: Level = .normal
    open var collectionBehavior: CollectionBehavior = []
    open var tabbingMode: TabbingMode = .automatic
    open var animationBehavior: AnimationBehavior = .default
    open var isReleasedWhenClosed: Bool = true
    open var hidesOnDeactivate: Bool = false
    open var isMovable: Bool = true
    open var isMovableByWindowBackground: Bool = false
    open var isRestorable: Bool = true
    open var isExcludedFromWindowsMenu: Bool = false
    open var acceptsMouseMovedEvents: Bool = false
    open var ignoresMouseEvents: Bool = false
    open var isOpaque: Bool = true
    open var hasShadow: Bool = true
    open var alphaValue: CGFloat = 1
    open var backgroundColor: NSColor! = .windowBackgroundColor
    open var contentMinSize: NSSize = .zero
    open var contentMaxSize: NSSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    open var minSize: NSSize = .zero
    open var maxSize: NSSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    open var appearance: NSAppearance?
    open weak var windowController: NSWindowController?
    open weak var initialFirstResponder: NSView?

    /// Whether windows may be merged into tabs automatically.
    open class var allowsAutomaticWindowTabbing: Bool {
        get { _allowsAutomaticWindowTabbing }
        set { _allowsAutomaticWindowTabbing = newValue }
    }

    private static var _allowsAutomaticWindowTabbing = true

    open var effectiveAppearance: NSAppearance { appearance ?? NSApplication.shared.effectiveAppearance }

    open var windowTitlebarLayoutDirection: NSUserInterfaceLayoutDirection {
        NSApplication.shared.userInterfaceLayoutDirection
    }

    weak var _delegateSlot: AnyObject?

    // MARK: Content

    /// The root of the window's view tree: the superview of the content view
    /// and of the title bar's own views.
    let _frameView = _NSWindowFrameView(frame: .zero)

    private var _contentView: NSView?

    open var contentView: NSView? {
        get { _contentView }
        set {
            guard newValue !== _contentView else { return }
            _contentView?.removeFromSuperview()
            _contentView = newValue
            guard let newValue else { return }
            newValue.frame = contentLayoutRect
            newValue.autoresizingMask = [.width, .height]
            _frameView.addSubview(newValue, positioned: .below, relativeTo: nil)
        }
    }

    open var contentViewController: NSViewController? {
        didSet { contentView = contentViewController?.view }
    }

    // MARK: Frame

    private var _frame: NSRect

    open var frame: NSRect { _frame }

    open func setFrame(_ frameRect: NSRect, display flag: Bool) {
        let old = _frame
        guard frameRect != old else { return }
        _frame = frameRect
        if frameRect.size != old.size {
            _frameView.frame = NSRect(origin: .zero, size: frameRect.size)
            _announce(NSWindow.didResizeNotification) { $0.windowDidResize($1) }
        }
        if frameRect.origin != old.origin {
            _announce(NSWindow.didMoveNotification) { $0.windowDidMove($1) }
        }
    }

    open func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        setFrame(frameRect, display: displayFlag)
    }

    open func setFrameOrigin(_ point: NSPoint) {
        setFrame(NSRect(origin: point, size: _frame.size), display: false)
    }

    open func setFrameTopLeftPoint(_ point: NSPoint) {
        setFrameOrigin(NSPoint(x: point.x, y: point.y - _frame.height))
    }

    /// Resizes the window so that its content area has `size`, keeping the
    /// top-left corner where it is.
    open func setContentSize(_ size: NSSize) {
        let newFrame = frameRect(forContentRect: NSRect(origin: .zero, size: size))
        setFrame(NSRect(x: _frame.minX, y: _frame.maxY - newFrame.height, width: newFrame.width, height: newFrame.height),
                 display: true)
    }

    /// Places the window in the upper middle of its screen.
    open func center() { unimplemented() }

    @discardableResult
    open func setFrameAutosaveName(_ name: FrameAutosaveName) -> Bool { unimplemented() }

    private func _announce(_ name: NSNotification.Name, _ tellDelegate: (any NSWindowDelegate, Notification) -> Void) {
        let notification = Notification(name: name, object: self)
        if let delegate { tellDelegate(delegate, notification) }
        NotificationCenter.default.post(notification)
    }

    // MARK: Screen and coordinates

    weak var _screen: NSScreen?

    /// The screen that shows most of the window, or nil while it is off screen.
    open var screen: NSScreen? { _screen }
    open var deepestScreen: NSScreen? { _screen }

    /// Pixels per point of the window's display. The platform layer updates
    /// it when the window moves to a screen; before that it is 1.
    public var _backingScaleFactor: CGFloat = 1

    open var backingScaleFactor: CGFloat { _backingScaleFactor }

    open func convertToScreen(_ rect: NSRect) -> NSRect {
        rect.offsetBy(dx: _frame.minX, dy: _frame.minY)
    }

    open func convertFromScreen(_ rect: NSRect) -> NSRect {
        rect.offsetBy(dx: -_frame.minX, dy: -_frame.minY)
    }

    open func convertPoint(toScreen point: NSPoint) -> NSPoint {
        NSPoint(x: point.x + _frame.minX, y: point.y + _frame.minY)
    }

    open func convertPoint(fromScreen point: NSPoint) -> NSPoint {
        NSPoint(x: point.x - _frame.minX, y: point.y - _frame.minY)
    }

    open func convertToBacking(_ rect: NSRect) -> NSRect {
        NSRect(x: rect.minX * _backingScaleFactor, y: rect.minY * _backingScaleFactor,
               width: rect.width * _backingScaleFactor, height: rect.height * _backingScaleFactor)
    }

    open func convertFromBacking(_ rect: NSRect) -> NSRect {
        NSRect(x: rect.minX / _backingScaleFactor, y: rect.minY / _backingScaleFactor,
               width: rect.width / _backingScaleFactor, height: rect.height / _backingScaleFactor)
    }

    /// The pointer's position in window coordinates, read from the system and
    /// not from the event being handled.
    open var mouseLocationOutsideOfEventStream: NSPoint { unimplemented() }

    // MARK: State the window server reports
    //
    // The platform layer sets the underscored properties as the native window
    // changes.

    public var _isVisible = false
    public var _isKeyWindow = false
    public var _isMainWindow = false
    public var _isMiniaturized = false
    public var _isZoomed = false
    public var _inLiveResize = false
    public var _occlusionState: OcclusionState = []

    open var isVisible: Bool { _isVisible }
    open var isKeyWindow: Bool { _isKeyWindow }
    open var isMainWindow: Bool { _isMainWindow }
    open var isMiniaturized: Bool { _isMiniaturized }
    open var isZoomed: Bool { _isZoomed }
    open var inLiveResize: Bool { _inLiveResize }
    open var occlusionState: OcclusionState { _occlusionState }
    open var isOnActiveSpace: Bool { _isVisible }

    /// A window can become key if it has a title bar or can be resized.
    open var canBecomeKey: Bool { styleMask.contains(.titled) || styleMask.contains(.resizable) }

    /// A window can become main if it is visible and has a title bar or can
    /// be resized.
    open var canBecomeMain: Bool { isVisible && (styleMask.contains(.titled) || styleMask.contains(.resizable)) }

    // MARK: Ordering, key status and closing

    open func makeKeyAndOrderFront(_ sender: Any?) { unimplemented() }
    open func orderFront(_ sender: Any?) { unimplemented() }
    open func orderBack(_ sender: Any?) { unimplemented() }
    open func orderOut(_ sender: Any?) { unimplemented() }
    open func orderFrontRegardless() { unimplemented() }
    open func order(_ place: OrderingMode, relativeTo otherWin: Int) { unimplemented() }
    open func makeKey() { unimplemented() }
    open func makeMain() { unimplemented() }
    open func becomeKey() {}
    open func resignKey() {}
    open func becomeMain() {}
    open func resignMain() {}
    open func close() { unimplemented() }
    open func performClose(_ sender: Any?) { unimplemented() }
    open func miniaturize(_ sender: Any?) { unimplemented() }
    open func deminiaturize(_ sender: Any?) { unimplemented() }
    open func performMiniaturize(_ sender: Any?) { unimplemented() }
    open func zoom(_ sender: Any?) { unimplemented() }
    open func performZoom(_ sender: Any?) { unimplemented() }
    open func toggleFullScreen(_ sender: Any?) { unimplemented() }
    open func print(_ sender: Any?) { unimplemented() }

    /// Starts moving the window with the pointer, as a drag in the title bar does.
    open func performDrag(with event: NSEvent) { unimplemented() }

    open func display() { unimplemented() }
    open func displayIfNeeded() { unimplemented() }
    open var viewsNeedDisplay: Bool = false
    open func invalidateShadow() {}

    // MARK: The first responder

    private weak var _firstResponder: NSResponder?

    /// The responder that receives key events and untargeted actions first.
    /// The window itself when no view has taken the role.
    open var firstResponder: NSResponder? { _firstResponder ?? self }

    /// Makes `responder` the first responder, or the window when it is nil.
    /// The current first responder may refuse to resign and the new one may
    /// refuse to accept; either way the result is false.
    @discardableResult
    open func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let target = responder ?? self
        let current = _firstResponder ?? self
        if target === current { return true }
        if current !== self, !current.resignFirstResponder() { return false }
        _firstResponder = nil
        if target === self { return true }
        guard target.becomeFirstResponder() else { return false }
        _firstResponder = target
        return true
    }

    /// Gives up the first responder if it is `view` or inside it. Called
    /// before `view` leaves the window.
    func _viewWillLeave(_ view: NSView) {
        guard let responder = _firstResponder as? NSView, responder.isDescendant(of: view) else { return }
        _ = responder.resignFirstResponder()
        _firstResponder = nil
    }

    /// The shared text object that edits a field's text.
    open func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? { unimplemented() }
    open func endEditing(for object: Any?) { unimplemented() }

    open override var acceptsFirstResponder: Bool { true }

    // MARK: Events

    open var currentEvent: NSEvent? { NSApplication.shared.currentEvent }

    /// Dispatches an event to the view it belongs to or to the first responder.
    open func sendEvent(_ event: NSEvent) { unimplemented() }

    // MARK: Title bar buttons

    /// One of the window's close, minimize and zoom buttons, or nil when the
    /// window's style has none.
    open func standardWindowButton(_ b: ButtonType) -> NSButton? { unimplemented() }

    open class func standardWindowButton(_ b: ButtonType, for styleMask: StyleMask) -> NSButton? { unimplemented() }

    // MARK: Sheets and child windows

    public internal(set) weak var _attachedSheet: NSWindow?
    public internal(set) weak var _sheetParent: NSWindow?
    public internal(set) weak var _parent: NSWindow?
    var _childWindows: [NSWindow] = []

    open var attachedSheet: NSWindow? { _attachedSheet }
    open var sheetParent: NSWindow? { _sheetParent }
    open var sheets: [NSWindow] { _attachedSheet.map { [$0] } ?? [] }
    open var isSheet: Bool { _sheetParent != nil }

    open func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        unimplemented()
    }

    open func beginCriticalSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        unimplemented()
    }

    open func endSheet(_ sheetWindow: NSWindow) { endSheet(sheetWindow, returnCode: .stop) }
    open func endSheet(_ sheetWindow: NSWindow, returnCode: NSApplication.ModalResponse) { unimplemented() }

    open var parent: NSWindow? {
        get { _parent }
        set { _parent = newValue }
    }

    open var childWindows: [NSWindow]? { _childWindows.isEmpty ? nil : _childWindows }
    open func addChildWindow(_ childWin: NSWindow, ordered place: OrderingMode) { unimplemented() }
    open func removeChildWindow(_ childWin: NSWindow) { unimplemented() }
}

/// The root view of a window. Its coordinates are the window's.
final class _NSWindowFrameView: NSView {}

/// An entry in the application's window list that does not keep the window alive.
struct _WeakWindow {
    weak var window: NSWindow?
    init(_ window: NSWindow) { self.window = window }
}

/// A window that floats above document windows and holds auxiliary controls.
@preconcurrency @MainActor open class NSPanel: NSWindow {
    open var isFloatingPanel: Bool = false {
        didSet { level = isFloatingPanel ? .floating : .normal }
    }

    open var becomesKeyOnlyIfNeeded: Bool = false
    open var worksWhenModal: Bool = false

    /// A panel never becomes the main window.
    open override var canBecomeMain: Bool { false }
}

/// Receives a window's notifications and decides how it resizes and closes.
///
/// Every requirement is optional in Apple's protocol. Here each has a default
/// implementation that does what AppKit does when the method is absent.
@preconcurrency @MainActor public protocol NSWindowDelegate: NSObjectProtocol {
    func windowShouldClose(_ sender: NSWindow) -> Bool
    func windowWillClose(_ notification: Notification)
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize
    func windowDidResize(_ notification: Notification)
    func windowWillMove(_ notification: Notification)
    func windowDidMove(_ notification: Notification)
    func windowDidBecomeKey(_ notification: Notification)
    func windowDidResignKey(_ notification: Notification)
    func windowDidBecomeMain(_ notification: Notification)
    func windowDidResignMain(_ notification: Notification)
    func windowWillMiniaturize(_ notification: Notification)
    func windowDidMiniaturize(_ notification: Notification)
    func windowDidDeminiaturize(_ notification: Notification)
    func windowDidExpose(_ notification: Notification)
    func windowDidUpdate(_ notification: Notification)
    func windowDidChangeScreen(_ notification: Notification)
    func windowDidChangeBackingProperties(_ notification: Notification)
    func windowDidChangeOcclusionState(_ notification: Notification)
    func windowWillStartLiveResize(_ notification: Notification)
    func windowDidEndLiveResize(_ notification: Notification)
    func windowWillEnterFullScreen(_ notification: Notification)
    func windowDidEnterFullScreen(_ notification: Notification)
    func windowWillExitFullScreen(_ notification: Notification)
    func windowDidExitFullScreen(_ notification: Notification)
    func windowWillBeginSheet(_ notification: Notification)
    func windowDidEndSheet(_ notification: Notification)
    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect
    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool
    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any?
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager?
}

extension NSWindowDelegate {
    public func windowShouldClose(_ sender: NSWindow) -> Bool { true }
    public func windowWillClose(_ notification: Notification) {}
    public func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize { frameSize }
    public func windowDidResize(_ notification: Notification) {}
    public func windowWillMove(_ notification: Notification) {}
    public func windowDidMove(_ notification: Notification) {}
    public func windowDidBecomeKey(_ notification: Notification) {}
    public func windowDidResignKey(_ notification: Notification) {}
    public func windowDidBecomeMain(_ notification: Notification) {}
    public func windowDidResignMain(_ notification: Notification) {}
    public func windowWillMiniaturize(_ notification: Notification) {}
    public func windowDidMiniaturize(_ notification: Notification) {}
    public func windowDidDeminiaturize(_ notification: Notification) {}
    public func windowDidExpose(_ notification: Notification) {}
    public func windowDidUpdate(_ notification: Notification) {}
    public func windowDidChangeScreen(_ notification: Notification) {}
    public func windowDidChangeBackingProperties(_ notification: Notification) {}
    public func windowDidChangeOcclusionState(_ notification: Notification) {}
    public func windowWillStartLiveResize(_ notification: Notification) {}
    public func windowDidEndLiveResize(_ notification: Notification) {}
    public func windowWillEnterFullScreen(_ notification: Notification) {}
    public func windowDidEnterFullScreen(_ notification: Notification) {}
    public func windowWillExitFullScreen(_ notification: Notification) {}
    public func windowDidExitFullScreen(_ notification: Notification) {}
    public func windowWillBeginSheet(_ notification: Notification) {}
    public func windowDidEndSheet(_ notification: Notification) {}
    public func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect { newFrame }
    public func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool { true }
    public func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? { nil }
    public func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { nil }
}

/// Owns a window and manages its loading, display and closing.
@preconcurrency @MainActor open class NSWindowController: NSResponder {
    public init(window: NSWindow?) {
        _window = window
        super.init()
        window?.windowController = self
    }

    public required init?(coder: NSCoder) { unimplemented() }

    public convenience override init() { self.init(window: nil) }

    private var _window: NSWindow?

    /// The window the controller owns. A controller made with a nil window
    /// loads one the first time this is read.
    open var window: NSWindow? {
        get {
            if _window == nil, !_didAttemptLoad {
                _didAttemptLoad = true
                windowWillLoad()
                loadWindow()
                if _window != nil { windowDidLoad() }
            }
            return _window
        }
        set {
            _window?.windowController = nil
            _window = newValue
            newValue?.windowController = self
        }
    }

    private var _didAttemptLoad = false

    open var isWindowLoaded: Bool { _window != nil }

    /// Loads the window from its nib. There are no nibs here, so the base
    /// class has nothing to load; subclasses assign `window` themselves.
    open func loadWindow() {}
    open func windowWillLoad() {}
    open func windowDidLoad() {}

    open var contentViewController: NSViewController? {
        get { _window?.contentViewController }
        set { _window?.contentViewController = newValue }
    }

    open var shouldCascadeWindows: Bool = true
    open var windowFrameAutosaveName: NSWindow.FrameAutosaveName = ""

    /// Shows the controller's window and makes it key.
    open func showWindow(_ sender: Any?) {
        window?.makeKeyAndOrderFront(sender)
    }

    open func close() {
        _window?.close()
    }
}

/// Manages a view and the events of its life in a window.
@preconcurrency @MainActor open class NSViewController: NSResponder {
    public typealias NibName = String

    public init(nibName nibNameOrNil: NibName?, bundle nibBundleOrNil: Bundle?) {
        nibName = nibNameOrNil
        nibBundle = nibBundleOrNil
        super.init()
    }

    public required init?(coder: NSCoder) { unimplemented() }

    public convenience override init() { self.init(nibName: nil, bundle: nil) }

    public let nibName: NibName?
    public let nibBundle: Bundle?
    open var representedObject: Any?
    open var title: String?
    open var preferredContentSize: NSSize = .zero

    private var _view: NSView?

    /// The controller's view. Reading it loads the view if needed.
    open var view: NSView {
        get {
            if let _view { return _view }
            loadView()
            guard let loaded = _view else { fatalError("loadView() did not set the view controller's view") }
            viewDidLoad()
            return loaded
        }
        set {
            _view?._viewController = nil
            _view = newValue
            newValue._viewController = self
            newValue.nextResponder = self
            nextResponder = newValue.superview
        }
    }

    open var isViewLoaded: Bool { _view != nil }

    /// Creates the view. With no nib to load, the base class makes an empty one.
    open func loadView() {
        view = NSView(frame: .zero)
    }

    open func viewDidLoad() {}
    open func viewWillAppear() {}
    open func viewDidAppear() {}
    open func viewWillDisappear() {}
    open func viewDidDisappear() {}
    open func viewWillLayout() {}
    open func viewDidLayout() {}
    open func updateViewConstraints() {}

    public private(set) weak var parent: NSViewController?
    public private(set) var children: [NSViewController] = []

    open func addChild(_ childViewController: NSViewController) {
        childViewController.removeFromParent()
        children.append(childViewController)
        childViewController.parent = self
    }

    open func removeFromParent() {
        parent?.children.removeAll { $0 === self }
        parent = nil
    }

    open func presentAsSheet(_ viewController: NSViewController) { unimplemented() }
    open func presentAsModalWindow(_ viewController: NSViewController) { unimplemented() }
    open func dismiss(_ sender: Any?) { unimplemented() }
}
