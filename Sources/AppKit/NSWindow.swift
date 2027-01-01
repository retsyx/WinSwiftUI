import ShimSupport
import WSUPlatform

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
}

/// A window on screen: a frame, a tree of views, and a first responder.
///
/// The view tree, the frame and the first responder are kept here. Each
/// window owns a platform window, which shows it and reports what the user
/// does to it; WindowRuntime.swift keeps the two in step.
@preconcurrency @MainActor open class NSWindow: NSResponder, NSUserInterfaceItemIdentification,
    NSAppearanceCustomization, NSMenuItemValidation, _NSWindowDelegateSlot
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

    /// Creates the window and, with it, its platform window. The platform
    /// window is made at once whatever `defer` says: what surrounds the
    /// content area (title bar, menu bar, border), which the frame depends
    /// on, is the platform window's to tell.
    public init(contentRect: NSRect, styleMask style: StyleMask, backing backingStoreType: BackingStoreType, defer flag: Bool) {
        let platformWindow = Platform.current.makeWindow(style: NSWindow._platformStyle(style))
        _platformWindow = platformWindow
        styleMask = style
        backingType = backingStoreType
        // Replaced below, once the window's menu bar is known.
        _frame = contentRect
        NSWindow._lastWindowNumber += 1
        windowNumber = NSWindow._lastWindowNumber
        super.init()
        _bridge.window = self
        // `contentRect` is the content area's. The menu bar is part of the
        // frame around it, so it is given to the platform window first, and
        // the frame is the content rectangle grown by the insets it then has.
        _setPlatformMenuBar(on: platformWindow)
        _frame = NSWindow._frameRect(forContentRect: contentRect, insets: platformWindow.contentInsets)
        _frameView.frame = NSRect(origin: .zero, size: _frame.size)
        _frameView.nextResponder = self
        _configurePlatformWindow()
        _frameView._setWindow(self)
        _installTitlebar()
        contentView = NSView(frame: NSRect(origin: .zero, size: contentRect.size))
        NSApplication.shared._windows.append(_WeakWindow(self))
    }

    /// A window that is released without being closed takes its platform
    /// window with it.
    deinit {
        guard let platformWindow = _platformWindow else { return }
        let box = _UncheckedBox(platformWindow)
        let close: @MainActor @Sendable () -> Void = {
            box.value.delegate = nil
            box.value.close()
        }
        if Thread.isMainThread { _onMain(close) } else { DispatchQueue.main.async(execute: close) }
    }

    /// Creates a window that has no platform window of its own: `root`, an
    /// element that something else shows, is its frame view's element, and
    /// its content area is the whole of `contentRect`. A popover's window is
    /// one (Panels/Popovers.swift). It is in the application's list of
    /// windows, as every window is; whoever made it installs its input.
    init(_contentRect contentRect: NSRect, styleMask style: StyleMask, rootElement root: any PlatformElement) {
        styleMask = style
        backingType = .buffered
        _frame = contentRect
        NSWindow._lastWindowNumber += 1
        windowNumber = NSWindow._lastWindowNumber
        super.init()
        _bridge.window = self
        _frameView.frame = NSRect(origin: .zero, size: contentRect.size)
        _frameView.nextResponder = self
        _frameView._adoptRootElement(root)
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

    /// The platform's style for an AppKit style mask. A mask without
    /// `.titled` is AppKit's borderless window.
    static func _platformStyle(_ style: StyleMask) -> WindowStyle {
        var result: WindowStyle = []
        if style.contains(.titled) { result.insert(.titled) } else { result.insert(.borderless) }
        if style.contains(.closable) { result.insert(.closable) }
        if style.contains(.miniaturizable) { result.insert(.minimizable) }
        if style.contains(.resizable) { result.insert(.resizable) }
        if style.contains(.fullSizeContentView) { result.insert(.fullSizeContent) }
        if style.contains(.utilityWindow) || style.contains(.hudWindow) { result.insert(.utility) }
        return result
    }

    /// Whether a window of a style, of a panel class or not, shows the main
    /// menu: a titled window that is not a panel. A borderless window has no
    /// place for a menu bar.
    static func _showsMainMenu(_ style: StyleMask, isPanel: Bool) -> Bool {
        style.contains(.titled) && !isPanel
    }

    /// A content rectangle grown by a window's insets into its frame. AppKit
    /// measures from the bottom left, so the bottom inset moves the origin
    /// and the top one only adds height.
    static func _frameRect(forContentRect rect: NSRect, insets: PlatformInsets) -> NSRect {
        NSRect(x: rect.minX - CGFloat(insets.leading), y: rect.minY - CGFloat(insets.bottom),
               width: rect.width + CGFloat(insets.leading + insets.trailing),
               height: rect.height + CGFloat(insets.top + insets.bottom))
    }

    /// A frame shrunk by a window's insets to its content rectangle.
    static func _contentRect(forFrameRect rect: NSRect, insets: PlatformInsets) -> NSRect {
        NSRect(x: rect.minX + CGFloat(insets.leading), y: rect.minY + CGFloat(insets.bottom),
               width: max(0, rect.width - CGFloat(insets.leading + insets.trailing)),
               height: max(0, rect.height - CGFloat(insets.top + insets.bottom)))
    }

    /// The insets of a window of a style made from this class, as the
    /// platform gives them.
    ///
    /// Apple's class methods know of no menu bar, since macOS shows none in a
    /// window. Here a window's menu bar is inside its frame, so these count
    /// the one a window of this class and style would show: the main menu,
    /// when the application has one (see `_showsMainMenu`). A menu bar of a
    /// window's own (`_menuBar`) belongs to no style and is not counted; the
    /// instance methods count it.
    class func _styleInsets(_ style: StyleMask) -> PlatformInsets {
        let hasMenuBar = NSApplication.shared.mainMenu != nil && _showsMainMenu(style, isPanel: self is NSPanel.Type)
        return Platform.current.windowContentInsets(for: _platformStyle(style), hasMenuBar: hasMenuBar)
    }

    open class func frameRect(forContentRect cRect: NSRect, styleMask style: StyleMask) -> NSRect {
        _frameRect(forContentRect: cRect, insets: _styleInsets(style))
    }

    open class func contentRect(forFrameRect fRect: NSRect, styleMask style: StyleMask) -> NSRect {
        _contentRect(forFrameRect: fRect, insets: _styleInsets(style))
    }

    /// The number of the frontmost window a mouse-down at `point`, in screen
    /// coordinates, would hit, below the window numbered `windowNumber` when
    /// that is not 0; 0 when there is none. Windows that are not visible, are
    /// minimized or ignore mouse events are passed over, and so is a window
    /// that lets the mouse through where it draws nothing, there
    /// (`ignoresMouseEvents`).
    ///
    /// The platform keeps the order of the windows on screen and the shim
    /// cannot read it, so this sees the application's own windows only, in
    /// the order AppKit knows: a child window, such as a shown popover's,
    /// above the window it is in, the key window above the others, and the
    /// rest newest first. A Mac would also return another application's
    /// window there; here the window behind it is returned, or 0.
    open class func windowNumber(at point: NSPoint, belowWindowWithWindowNumber windowNumber: Int) -> Int {
        var order = _frontToBack
        if windowNumber != 0 {
            guard let start = order.firstIndex(where: { $0.windowNumber == windowNumber }) else { return 0 }
            order.removeFirst(start + 1)
        }
        let hit = order.first { $0.isVisible && !$0.isMiniaturized && $0._takesMouseDown(at: point) }
        return hit?.windowNumber ?? 0
    }

    /// Whether a mouse-down at a point on screen reaches the window: it is in
    /// the frame, and the window does not let it through there. Where it lets
    /// the mouse through depends on what it draws, which its platform window
    /// tells.
    func _takesMouseDown(at point: NSPoint) -> Bool {
        guard _frame.contains(point), !ignoresMouseEvents else { return false }
        guard let platformWindow = _platformWindow, _pointerPassThrough == .transparent else { return true }
        // The platform's content coordinates: from the content area's
        // top-left corner, y down.
        let local = convertPoint(fromScreen: point)
        let content = _contentArea
        return platformWindow.takesPointer(at: CGPoint(x: local.x - content.minX, y: content.maxY - local.y))
    }

    /// The application's windows front to back, as `windowNumber(at:below…)`
    /// orders them.
    static var _frontToBack: [NSWindow] {
        let all = NSApplication.shared.windows
        let key = NSApplication.shared.keyWindow
        var topLevel = Array(all.filter { $0.parent == nil }.reversed())
        if let key = key.flatMap({ window -> NSWindow? in
            var top = window
            while let parent = top.parent { top = parent }
            return top
        }), let index = topLevel.firstIndex(where: { $0 === key }) {
            topLevel.insert(topLevel.remove(at: index), at: 0)
        }
        func withChildren(_ window: NSWindow) -> [NSWindow] {
            window._childWindows.reversed().flatMap(withChildren) + [window]
        }
        return topLevel.flatMap(withChildren)
    }

    /// The distances from the window's frame in to its content area: the
    /// title bar, the menu bar it shows, and the border. Its platform
    /// window's, or for a closed window those of its style with the menu bar
    /// it would show.
    var _contentInsets: PlatformInsets {
        if let platformWindow = _platformWindow { return platformWindow.contentInsets }
        let hasMenuBar = (NSApplication.shared.mainMenu != nil && _showsMainMenu) || _menuBar != nil
        return Platform.current.windowContentInsets(for: NSWindow._platformStyle(styleMask), hasMenuBar: hasMenuBar)
    }

    open func frameRect(forContentRect contentRect: NSRect) -> NSRect {
        NSWindow._frameRect(forContentRect: contentRect, insets: _contentInsets)
    }

    open func contentRect(forFrameRect frameRect: NSRect) -> NSRect {
        NSWindow._contentRect(forFrameRect: frameRect, insets: _contentInsets)
    }

    /// The platform's content area in window coordinates: where the content
    /// view is, and what the platform window's root element shows. It starts
    /// at the left and bottom insets, under the title bar and menu bar.
    var _contentArea: NSRect {
        NSWindow._contentRect(forFrameRect: NSRect(origin: .zero, size: _frame.size), insets: _contentInsets)
    }

    /// The part of the window that the title bar does not cover, in window
    /// coordinates: the content area, below the title bar and the menu bar
    /// and inside the border.
    open var contentLayoutRect: NSRect { _contentArea }

    // MARK: Configuration

    /// Changing the style keeps the window's frame; the content area takes
    /// up whatever the new title bar leaves.
    open var styleMask: StyleMask {
        didSet {
            guard styleMask != oldValue else { return }
            _platformWindow?.style = NSWindow._platformStyle(styleMask)
            _platformWindow?.activatesOnClick = canBecomeKey
            _chromeDidChange()
        }
    }

    open var backingType: BackingStoreType
    public let windowNumber: Int

    open var title: String = "" {
        didSet { _platformWindow?.title = title }
    }

    open var subtitle: String = ""
    open var titleVisibility: TitleVisibility = .visible
    open var titlebarAppearsTransparent: Bool = false
    open var representedURL: URL?

    open var isDocumentEdited: Bool = false {
        didSet { _platformWindow?.isDocumentEdited = isDocumentEdited }
    }

    open var identifier: NSUserInterfaceItemIdentifier?

    /// A window above the normal level stays above the other applications'
    /// windows too: Windows has one "always on top" band where AppKit has
    /// several levels.
    open var level: Level = .normal {
        didSet { _platformWindow?.isAlwaysOnTop = level > .normal }
    }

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

    /// Whether the window is transparent to mouse events: they go to
    /// whatever is behind it on the desktop, another application's window
    /// included. False by default; but a window that is not opaque and was
    /// never told either way lets them through where it draws nothing, as
    /// the Mac's window server does with clear pixels, and takes them
    /// elsewhere. Setting false makes it take them everywhere.
    open var ignoresMouseEvents: Bool {
        get { _ignoresMouseEvents ?? false }
        set {
            _ignoresMouseEvents = newValue
            _platformWindow?.root.isHitTestable = !newValue
            _platformWindow?.pointerPassThrough = _pointerPassThrough
        }
    }

    /// `ignoresMouseEvents` as the application set it; nil while it never has.
    var _ignoresMouseEvents: Bool?

    /// Where the platform window lets the pointer through.
    var _pointerPassThrough: PointerPassThrough {
        switch _ignoresMouseEvents {
        case true?: return .all
        case false?: return .none
        case nil: return isOpaque ? .none : .transparent
        }
    }

    /// Whether the window fills itself. One that is not opaque is composed
    /// with what is behind it on the desktop, pixel by pixel: where it draws
    /// nothing, that shows through, and a `backgroundColor` with alpha below
    /// 1 is translucent over it.
    open var isOpaque: Bool = true {
        didSet {
            guard isOpaque != oldValue, let platformWindow = _platformWindow else { return }
            platformWindow.isOpaque = isOpaque
            platformWindow.pointerPassThrough = _pointerPassThrough
        }
    }

    /// Kept, and shown by nothing: Windows draws a titled window's shadow
    /// around its frame whatever this says, and draws none for a borderless
    /// window.
    open var hasShadow: Bool = true

    /// Applies to the whole window on top of what it draws, a window that
    /// is not opaque included.
    open var alphaValue: CGFloat = 1 {
        didSet { _platformWindow?.opacity = Double(alphaValue) }
    }

    /// Drawn behind the content view by the frame view, in the window's
    /// appearance. In a window that is not opaque a colour with alpha below
    /// 1 is translucent over the desktop, and `.clear` shows it.
    open var backgroundColor: NSColor! = .windowBackgroundColor {
        didSet { _frameView.needsDisplay = true }
    }

    /// The limits bind the user's resizing only: a size the application
    /// sets is applied as given, as AppKit's `setFrame` applies it.
    open var contentMinSize: NSSize = .zero {
        didSet { _pushSizeLimits() }
    }

    open var contentMaxSize: NSSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude) {
        didSet { _pushSizeLimits() }
    }

    open var minSize: NSSize = .zero {
        didSet { _pushSizeLimits() }
    }

    open var maxSize: NSSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude) {
        didSet { _pushSizeLimits() }
    }

    /// The window's own appearance, which its platform window shows as its
    /// theme (title bar, menu bar, frame, and the default of its content):
    /// dark or light, or the application's when it has none.
    open var appearance: NSAppearance? {
        didSet {
            guard appearance != oldValue else { return }
            _platformWindow?.theme = _platformTheme
            _effectiveAppearanceDidChange()
        }
    }
    open weak var windowController: NSWindowController?

    /// The view that gets the keyboard as the window comes on screen, while
    /// no other view has it.
    open weak var initialFirstResponder: NSView?

    var _keyViewSelectionDirection = SelectionDirection.directSelection

    /// Which way the window is moving the keyboard from view to view, for a
    /// view that becomes first responder to ask.
    open var keyViewSelectionDirection: SelectionDirection { _keyViewSelectionDirection }

    /// The cell of the button that Return clicks: the first shown button of
    /// the window whose key equivalent is Return alone. The key equivalents
    /// are what is kept, so setting a cell gives its button Return and takes
    /// it from the button that had it.
    open var defaultButtonCell: NSButtonCell? {
        get { _defaultButton?.cell as? NSButtonCell }
        set {
            if let button = _defaultButton, button.cell !== newValue { button.keyEquivalent = "" }
            guard let newValue else { return }
            newValue.keyEquivalent = "\r"
            newValue.keyEquivalentModifierMask = []
        }
    }

    private var _defaultButton: NSButton? {
        var found: NSButton?
        _frameView._subtree { view in
            guard found == nil, let button = view as? NSButton, button.keyEquivalent == "\r",
                  button.keyEquivalentModifierMask.isDisjoint(with: [.command, .option, .control, .shift]),
                  !button.isHiddenOrHasHiddenAncestor else { return }
            found = button
        }
        return found
    }

    /// Whether an item that sends one of the window's actions is enabled.
    /// Undo and Redo take the titles of the undo manager they act on, the
    /// first responder's (see Runtime/WindowActions.swift).
    open func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { _validateWindowMenuItem(menuItem) }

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
            newValue.frame = _contentArea
            newValue.autoresizingMask = [.width, .height]
            _frameView.addSubview(newValue, positioned: .below, relativeTo: nil)
        }
    }

    open var contentViewController: NSViewController? {
        didSet { contentView = contentViewController?.view }
    }

    // MARK: Frame

    var _frame: NSRect

    /// The window's frame in screen coordinates, whose origin is the
    /// bottom-left corner of the primary screen.
    open var frame: NSRect { _frame }

    /// Moves and resizes the window. A titled window whose size changes is
    /// kept on its screen first (`constrainFrameRect(_:to:)`). The platform
    /// may give a different frame from the one asked for (a size under its
    /// minimum, say); `frame` is what it gave. Views are redisplayed on the
    /// next display pass whatever `display` says: drawing never happens
    /// inside this call.
    open func setFrame(_ frameRect: NSRect, display flag: Bool) {
        _applyFrame(frameRect.size == _frame.size ? frameRect : _constrained(frameRect))
    }

    /// Returns `frameRect` changed so that its top edge is on `screen`: no
    /// higher than the top of the screen's visible frame, and no lower than
    /// the bottom, where the title bar could not be reached. The height of a
    /// resizable window that would be taller than the room from there to the
    /// bottom of the screen is cut to that room, though not below the
    /// window's minimum. The width and the horizontal position are kept.
    ///
    /// Called when a titled window is placed on screen and when `setFrame`
    /// changes its size, with the screen that shows most of the window; a
    /// subclass overrides it to constrain its windows otherwise, or not at
    /// all. It is not called for a resize by the user, which the platform
    /// does, nor in full screen or while the window is maximized or
    /// minimized. Apple does not say what a nil screen means. Here it is
    /// what a frame that touches no screen has, and leaves the frame as it
    /// is: an application that puts a window off every screen means to.
    open func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        guard let screen else { return frameRect }
        let highest = screen.visibleFrame.maxY, lowest = screen.frame.minY
        var constrained = frameRect
        if styleMask.contains(.resizable), frameRect.height > highest - lowest {
            let insets = _contentInsets
            let minimum = _minimumContentSize.height + CGFloat(insets.top + insets.bottom)
            constrained.size.height = min(frameRect.height, max(highest - lowest, minimum))
        }
        let titleBar = min(constrained.height, _NSTitlebarContainerView.height)
        let top = min(max(frameRect.maxY, screen.visibleFrame.minY + titleBar), highest)
        constrained.origin.y = top - constrained.height
        return constrained
    }

    /// What the window makes of a frame it is to have.
    private func _constrained(_ frameRect: NSRect) -> NSRect {
        guard styleMask.contains(.titled), !styleMask.contains(.fullScreen), !isZoomed, !isMiniaturized else { return frameRect }
        return constrainFrameRect(frameRect, to: NSScreen._screen(showing: frameRect))
    }

    /// Keeps a window that is about to be placed on screen on it.
    func _constrainFrameForShowing() {
        let constrained = _constrained(_frame)
        if constrained != _frame { _applyFrame(constrained) }
    }

    private func _applyFrame(_ frameRect: NSRect) {
        var target = frameRect
        if let platformWindow = _platformWindow {
            let primary = _NSGeometry.primaryScreenFrame(Platform.current.screens)
            // The platform reports the change back while it is being made.
            // It is recorded once, below, so that the resize is announced
            // before the move, as AppKit announces them.
            _isApplyingFrame = true
            platformWindow.frame = _NSGeometry.platformScreenRect(frameRect, primary: primary)
            _isApplyingFrame = false
            target = _NSGeometry.appKitScreenRect(platformWindow.frame, primary: primary)
        }
        _recordFrame(target)
    }

    /// Takes a new frame as the window's and tells the views, the delegate
    /// and observers what changed.
    ///
    /// A frame the application set has moved when its origin changed. A
    /// frame the platform reports has moved when its top-left corner did:
    /// the user dragging the bottom edge changes the origin in AppKit's
    /// coordinates, and AppKit calls that a resize and not a move.
    func _recordFrame(_ newFrame: NSRect, fromPlatform: Bool = false) {
        let old = _frame
        guard newFrame != old else { return }
        _frame = newFrame
        let moved = fromPlatform
            ? newFrame.minX != old.minX || newFrame.maxY != old.maxY
            : newFrame.origin != old.origin
        if newFrame.size != old.size {
            _frameView.frame = NSRect(origin: .zero, size: newFrame.size)
            _layoutChrome()
            _sheetContentDidResize()
            _announce(NSWindow.didResizeNotification) { $0.windowDidResize($1) }
        }
        if moved {
            _announce(NSWindow.didMoveNotification) { $0.windowDidMove($1) }
        }
        _updateScreen()
        // A popover shown in this window is placed against it on screen.
        for case let popover as _NSPopoverWindow in _childWindows { popover._syncFrameFromPopover() }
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

    /// Places the window in the upper middle of its screen's visible area:
    /// centred across it, with twice as much room below as above. Apple
    /// says only "somewhat above center"; the proportion is this layer's.
    open func center() {
        guard let visible = (screen ?? _screen ?? NSScreen.main)?.visibleFrame else { return }
        let x = visible.minX + ((visible.width - _frame.width) / 2).rounded()
        let y = visible.minY + ((visible.height - _frame.height) * 2 / 3).rounded()
        setFrameOrigin(NSPoint(x: x, y: y))
    }

    @discardableResult
    open func setFrameAutosaveName(_ name: FrameAutosaveName) -> Bool { _setFrameAutosaveName(name) }

    /// Tells the delegate, then posts the notification.
    func _announce(_ name: NSNotification.Name, userInfo: [AnyHashable: Any]? = nil,
                   _ tellDelegate: (any NSWindowDelegate, Notification) -> Void) {
        let notification = Notification(name: name, object: self, userInfo: userInfo)
        if let delegate = _delegate(for: _delegateSelector(for: name)) { tellDelegate(delegate, notification) }
        NotificationCenter.default.post(notification)
    }

    /// The object that receives the delegate message `selector`
    /// (Runtime/DelegateMessages.swift).
    func _delegate(for selector: Selector) -> (any NSWindowDelegate)? {
        _objcMessageTarget(delegate, selector)
    }

    // MARK: Screen and coordinates

    /// The screen the window was created for. Kept for a window that is on
    /// no screen yet.
    weak var _screen: NSScreen?
    private weak var _lastScreen: NSScreen?

    /// The screen that shows most of the window, or nil while it is off screen.
    open var screen: NSScreen? { NSScreen._screen(showing: _frame) }
    open var deepestScreen: NSScreen? { screen }

    private func _updateScreen() {
        let current = screen
        guard current !== _lastScreen else { return }
        let hadScreen = _lastScreen != nil
        _lastScreen = current
        if hadScreen { _announce(NSWindow.didChangeScreenNotification) { $0.windowDidChangeScreen($1) } }
    }

    /// Pixels per point of the window's display, as the platform reports it.
    var _backingScaleFactor: CGFloat = 1

    open var backingScaleFactor: CGFloat { _backingScaleFactor }

    /// Window coordinates are the frame's, from its bottom-left corner, as
    /// AppKit's are; the content area sits in them at the window's insets
    /// (`_contentArea`). So converting to and from the screen is an offset by
    /// the frame's origin, and the title bar, the menu bar and the border
    /// are accounted for where content coordinates become window ones.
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

    /// The rectangle, in window coordinates, with its edges moved onto the
    /// window's pixels as `options` says.
    open func backingAlignedRect(_ rect: NSRect, options: AlignmentOptions = []) -> NSRect {
        convertFromBacking(NSIntegralRectWithOptions(convertToBacking(rect), options))
    }

    /// The pointer's position in window coordinates, read from the system and
    /// not from the event being handled.
    open var mouseLocationOutsideOfEventStream: NSPoint {
        let platform = Platform.current
        let onScreen = _NSGeometry.appKitScreenPoint(platform.pointerLocation,
                                                     primary: _NSGeometry.primaryScreenFrame(platform.screens))
        return convertPoint(fromScreen: onScreen)
    }

    // MARK: State the window server reports
    //
    // Kept in step with the platform window by WindowRuntime.swift.

    /// Mac code observes `isVisible` by key path, and nothing intercepts a
    /// setter here, so the change is announced as manual key-value observing
    /// announces it.
    var _isVisible: Bool {
        get { _visible }
        set {
            guard newValue != _visible else { return }
            willChangeValue(for: \.isVisible)
            _visible = newValue
            didChangeValue(for: \.isVisible)
        }
    }

    private var _visible = false
    var _isKeyWindow = false
    var _isMainWindow = false
    var _isMiniaturized = false
    var _inLiveResize = false
    var _occlusionState: OcclusionState = []

    /// Whether the window is on screen. A miniaturized window is not.
    open var isVisible: Bool { _isVisible }
    open var isKeyWindow: Bool { _isKeyWindow }
    open var isMainWindow: Bool { _isMainWindow }
    open var isMiniaturized: Bool { _isMiniaturized }
    open var isZoomed: Bool { _platformWindow?.isMaximized ?? false }
    open var inLiveResize: Bool { _inLiveResize }
    open var occlusionState: OcclusionState { _occlusionState }
    open var isOnActiveSpace: Bool { _isVisible }

    /// A window can become key if it has a title bar or can be resized.
    open var canBecomeKey: Bool { styleMask.contains(.titled) || styleMask.contains(.resizable) }

    /// A window can become main if it is visible and has a title bar or can
    /// be resized.
    open var canBecomeMain: Bool { isVisible && (styleMask.contains(.titled) || styleMask.contains(.resizable)) }

    // MARK: Ordering, key status and closing

    /// Shows the window in front and makes it key, if it can become key.
    open func makeKeyAndOrderFront(_ sender: Any?) {
        _show(activating: canBecomeKey)
    }

    open func orderFront(_ sender: Any?) { _show(activating: false) }

    /// Shows the window. The platform cannot put a window behind the
    /// others, so a window ordered back is only shown, without activation.
    open func orderBack(_ sender: Any?) { _show(activating: false) }

    open func orderOut(_ sender: Any?) {
        _platformWindow?.hide()
        _syncVisibility()
    }

    open func orderFrontRegardless() { _show(activating: false) }

    /// Orders the window out, or shows it. The platform cannot order one
    /// window against another, so `otherWin` is not used.
    open func order(_ place: OrderingMode, relativeTo otherWin: Int) {
        if place == .out { orderOut(nil) } else { _show(activating: false) }
    }

    /// Makes the window key, if it is on screen and can become key.
    open func makeKey() {
        guard isVisible, canBecomeKey else { return }
        _show(activating: true)
    }

    /// Makes the window main, if it can become main.
    open func makeMain() {
        guard canBecomeMain else { return }
        NSApplication.shared._setMainWindow(self)
    }

    /// Called when the window has become key. Tells the delegate and
    /// observers; an override calls `super`.
    open func becomeKey() {
        _announce(NSWindow.didBecomeKeyNotification) { $0.windowDidBecomeKey($1) }
        _activationDidChange()
    }

    open func resignKey() {
        _announce(NSWindow.didResignKeyNotification) { $0.windowDidResignKey($1) }
        _activationDidChange()
    }

    open func becomeMain() {
        _announce(NSWindow.didBecomeMainNotification) { $0.windowDidBecomeMain($1) }
    }

    open func resignMain() {
        _announce(NSWindow.didResignMainNotification) { $0.windowDidResignMain($1) }
    }

    /// Closes the window without asking the delegate. It can be shown again
    /// afterwards, which gives it a new platform window.
    open func close() {
        guard let platformWindow = _platformWindow else { return }
        _announceWillClose()
        platformWindow.close()
        // A platform that reports the close while closing has already been
        // through this; one that reports it later, or never, has not.
        _platformDidClose()
    }

    /// Does what a click on the close button does: asks the delegate, and
    /// closes unless it refuses. A window without a close button beeps.
    open func performClose(_ sender: Any?) {
        guard styleMask.contains(.closable) else {
            NSSound.beep()
            return
        }
        if _shouldClose() { close() }
    }

    /// A window in full screen is not miniaturized: it leaves full screen
    /// first on a Mac, where its minimize button is disabled meanwhile.
    open func miniaturize(_ sender: Any?) {
        guard let platformWindow = _platformWindow, !platformWindow.isMinimized,
              !styleMask.contains(.fullScreen) else { return }
        _announceWillMiniaturize()
        platformWindow.minimize()
        _platformDidChangeMinimized(platformWindow.isMinimized)
    }

    /// The window comes back key, as on a Mac. The platform's restore does
    /// not activate a window, so it is asked for.
    open func deminiaturize(_ sender: Any?) { _deminiaturize(activating: true) }

    func _deminiaturize(activating: Bool) {
        guard let platformWindow = _platformWindow, platformWindow.isMinimized else { return }
        platformWindow.restore()
        _platformDidChangeMinimized(platformWindow.isMinimized)
        guard activating, canBecomeKey, platformWindow.isVisible, !platformWindow.isMinimized else { return }
        _show(activating: true)
    }

    /// Does what a click on the minimize button does. A window without one beeps.
    open func performMiniaturize(_ sender: Any?) {
        guard styleMask.contains(.miniaturizable) else {
            NSSound.beep()
            return
        }
        miniaturize(sender)
    }

    /// Toggles between the window's own frame and the largest the screen
    /// allows, which on Windows is the maximized state. The delegate may
    /// refuse with `windowShouldZoom(_:toFrame:)`.
    open func zoom(_ sender: Any?) {
        guard let platformWindow = _platformWindow, !styleMask.contains(.fullScreen) else { return }
        if !platformWindow.isMaximized, delegate != nil {
            let available = (screen ?? NSScreen.main)?.visibleFrame ?? _frame
            let standard = _delegate(for: "windowWillUseStandardFrame:defaultFrame:")?
                .windowWillUseStandardFrame(self, defaultFrame: available) ?? available
            guard _delegate(for: "windowShouldZoom:toFrame:")?.windowShouldZoom(self, toFrame: standard) ?? true else { return }
        }
        platformWindow.toggleMaximize()
        _syncFrameFromPlatform()
    }

    /// Does what a click on the zoom button does. A window that cannot be
    /// resized beeps.
    open func performZoom(_ sender: Any?) {
        guard styleMask.contains(.resizable) else {
            NSSound.beep()
            return
        }
        zoom(sender)
    }

    /// Takes the window into full screen, or out of it. See
    /// Runtime/FullScreen.swift for what full screen is on Windows and the
    /// order in which the delegate and observers hear of it.
    open func toggleFullScreen(_ sender: Any?) {
        if styleMask.contains(.fullScreen) { _exitFullScreen() } else { _enterFullScreen() }
    }

    open func print(_ sender: Any?) { unimplemented() }

    /// Starts moving the window with the pointer, as a drag in the title bar does.
    open func performDrag(with event: NSEvent) {
        _platformWindow?.beginDrag()
    }

    /// Draws every view in the window now, whether or not it needs it.
    open func display() {
        _frameView._setNeedsDisplayInSubtree()
        displayIfNeeded()
    }

    /// Lays out and draws the views that need it. Display passes that views
    /// ask for by setting `needsDisplay` end up here, from the main queue.
    open func displayIfNeeded() {
        _runDisplayPass()
    }

    open var viewsNeedDisplay: Bool = false {
        didSet { if viewsNeedDisplay { _scheduleDisplayPass() } }
    }

    open func invalidateShadow() {}

    // MARK: The first responder

    private weak var _firstResponder: NSResponder? {
        didSet { if _firstResponder !== oldValue { _firstResponderDidChange(from: oldValue) } }
    }

    /// Tells the views that held the first responder or hold it now, and
    /// the views around them, that it moved (`NSView._firstResponderDidChange`).
    /// Each is told once, the old responder's first.
    private func _firstResponderDidChange(from old: NSResponder?) {
        var told = Set<ObjectIdentifier>()
        for responder in [old, _firstResponder] {
            var view = responder as? NSView
            while let current = view {
                if told.insert(ObjectIdentifier(current)).inserted { current._firstResponderDidChange() }
                view = current.superview
            }
        }
    }

    // MARK: Undo

    /// The undo manager the window made for itself, once it has.
    var _ownUndoManager: UndoManager?

    /// The window's undo manager: the delegate's
    /// (`windowWillReturnUndoManager(_:)`), asked each time until it gives
    /// none, whereupon the window makes one of its own and never asks again,
    /// as Apple documents. Views find it along the responder chain.
    open override var undoManager: UndoManager? {
        if let own = _ownUndoManager { return own }
        if let supplied = _delegate(for: "windowWillReturnUndoManager:")?.windowWillReturnUndoManager(self) {
            return supplied
        }
        let own = UndoManager()
        _ownUndoManager = own
        return own
    }

    /// The responder that receives key events and untargeted actions first.
    /// The window itself when no view has taken the role.
    open var firstResponder: NSResponder? { _firstResponder ?? self }

    /// Makes `responder` the first responder, or the window when it is nil.
    /// The current first responder may refuse to resign, which leaves it in
    /// place and makes the result false.
    @discardableResult
    open func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let target = responder ?? self
        let current = _firstResponder ?? self
        if target === current { return true }
        if current !== self, !current.resignFirstResponder() { return false }
        _firstResponder = nil
        defer { _syncPlatformFocus() }
        if target === self { return true }
        // Apple documents that when the new responder refuses, the window
        // becomes first responder and the result is still true: only a
        // refusal to resign makes it false.
        // A responder that hands the role on as it takes it (a text field
        // to its field editor) has made the other first responder already.
        if target.becomeFirstResponder(), _firstResponder == nil { _firstResponder = target }
        return true
    }

    /// Gives up the first responder if it is `view` or inside it. Called
    /// before `view` leaves the window.
    func _viewWillLeave(_ view: NSView) {
        _forgetMouseTargets(in: view)
        guard let responder = _firstResponder as? NSView, responder.isDescendant(of: view) else { return }
        _ = responder.resignFirstResponder()
        _firstResponder = nil
        _syncPlatformFocus()
    }

    /// Takes the first responder from whatever holds it, as the window
    /// leaves the screen: it is asked to resign, and loses the role even if
    /// it refuses, as a view leaving its window does.
    func _resignFirstResponderForClosing() {
        guard _firstResponder != nil, !makeFirstResponder(nil) else { return }
        _firstResponder = nil
        _syncPlatformFocus()
    }

    /// The view whose element holds the platform's keyboard focus on the
    /// first responder's behalf.
    weak var _focusedView: NSView?

    /// Moves the platform's keyboard focus to the first responder. A view
    /// that is first responder holds focus in its own element, so that keys
    /// are no longer typed into whichever native control had focus before.
    /// With the window as first responder (`makeFirstResponder(nil)`)
    /// nothing has focus, and keys go to the root element; focus held by
    /// the views of a popover shown in the window is the popover window's,
    /// and stays.
    func _syncPlatformFocus() {
        NSTextInputContext._followFirstResponder()
        guard let platformWindow = _displayingPlatformWindow else { return }
        let view = _firstResponder as? NSView
        if let old = _focusedView, old !== view { old._element?.isFocusable = false }
        _focusedView = view
        guard let element = view?._focusElement else {
            if let focused = platformWindow.focusedElement, _mayClearPlatformFocus(focused) { platformWindow.clearFocus() }
            return
        }
        element.isFocusable = true
        element.focus()
    }

    /// Whether the window may take the platform's keyboard focus from
    /// `focused` when none of its views is first responder: unless a view
    /// of a popover's window shown in this one holds it. A popover's window
    /// answers otherwise (Panels/Popovers.swift).
    func _mayClearPlatformFocus(_ focused: any PlatformElement) -> Bool {
        !_childWindows.contains { ($0 as? _NSPopoverWindow)?._viewsShow(focused) ?? false }
    }

    /// Whether `element` shows one of the window's views, or the control
    /// that holds keyboard focus for one.
    func _viewsShow(_ element: any PlatformElement) -> Bool {
        var found = false
        _frameView._subtree { view in
            if !found, view._element === element || view._focusElement === element { found = true }
        }
        return found
    }

    /// The platform's keyboard focus left `view`'s control for another
    /// element of the window that no responder took it for, such as a
    /// SwiftUI control. The first responder, if it is `view` or inside it,
    /// resigns and the window takes the role, leaving the focus where the
    /// user put it; a first responder that refuses gets the focus back.
    func _platformFocusMovedAway(from view: NSView) {
        guard let responder = _firstResponder as? NSView, responder.isDescendant(of: view) else { return }
        guard responder.resignFirstResponder() else {
            _syncPlatformFocus()
            return
        }
        if _firstResponder === responder { _firstResponder = nil }
        if _focusedView === responder { _focusedView = nil }
    }

    /// The shared text object that edits a field's text.
    open func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? { unimplemented() }
    open func endEditing(for object: Any?) { unimplemented() }

    open override var acceptsFirstResponder: Bool { true }

    // MARK: Events

    open var currentEvent: NSEvent? { NSApplication.shared.currentEvent }

    /// Puts an event in the application's event queue, at its front or its end.
    open func postEvent(_ event: NSEvent, atStart flag: Bool) {
        NSApplication.shared.postEvent(event, atStart: flag)
    }

    /// Dispatches an event to the view it belongs to or to the first responder.
    open func sendEvent(_ event: NSEvent) {
        _dispatch(event)
    }

    /// Offers a key-down to the views as a key equivalent, front to back
    /// down the view tree. True when one of them took it.
    open override func performKeyEquivalent(with event: NSEvent) -> Bool {
        _frameView.performKeyEquivalent(with: event)
    }

    /// A key nobody in the responder chain took ends here. AppKit's window
    /// moves the key view on Tab and cancels on Escape before giving up.
    /// Here the platform owns the focus order (but for the app's own links,
    /// Runtime/KeyViews.swift) and dismisses its own popovers, so those two
    /// keys are left to it, without the alert sound.
    open override func keyDown(with event: NSEvent) {
        let shortcut: NSEvent.ModifierFlags = [.command, .control, .option]
        if event.modifierFlags.isDisjoint(with: shortcut), event.keyCode == _NSKey.tab || event.keyCode == _NSKey.escape {
            if event.keyCode == _NSKey.tab, _moveKeyView(for: event) { return }
            NSApplication.shared._eventWentUnhandled = true
            return
        }
        super.keyDown(with: event)
    }

    // MARK: Cursor rectangles

    var _cursorRectsAreValid = false
    var _cursorRectsDisabled = 0
    weak var _cursorRectView: NSView?

    open var areCursorRectsEnabled: Bool { _cursorRectsDisabled == 0 }
    open func enableCursorRects() { _cursorRectsDisabled = max(0, _cursorRectsDisabled - 1) }
    open func disableCursorRects() { _cursorRectsDisabled += 1 }

    /// Throws away every view's cursor rectangles.
    open func discardCursorRects() {
        _frameView._discardCursorRectsInSubtree()
    }

    /// Marks a view's cursor rectangles as out of date. They are rebuilt,
    /// with every other view's, before the pointer next moves.
    open func invalidateCursorRects(for view: NSView) {
        _cursorRectsAreValid = false
    }

    /// Rebuilds every view's cursor rectangles by asking each view to
    /// `resetCursorRects()`.
    open func resetCursorRects() {
        discardCursorRects()
        _frameView._resetCursorRectsInSubtree()
        _cursorRectsAreValid = true
    }

    // MARK: Title bar buttons

    /// The view AppKit keeps the title bar's own views in. Its superview is
    /// the frame view, as code that walks up from a title bar button expects.
    var _titlebarContainer: _NSTitlebarContainerView?
    var _titlebarButtons: [ButtonType: NSButton] = [:]

    /// One of the window's close, minimize and zoom buttons, or nil when the
    /// window's style has no title bar.
    ///
    /// The buttons exist as objects so that code which disables, hides or
    /// moves them runs. They show nothing and do nothing: Windows draws the
    /// caption buttons itself, where and how it draws them for every window.
    open func standardWindowButton(_ b: ButtonType) -> NSButton? {
        guard styleMask.contains(.titled) else { return nil }
        return _titlebarButtons[b]
    }

    /// A title bar button that belongs to no window. See the instance method.
    open class func standardWindowButton(_ b: ButtonType, for styleMask: StyleMask) -> NSButton? {
        guard styleMask.contains(.titled), _NSTitlebarContainerView.buttonTypes.contains(b) else { return nil }
        return _NSTitlebarContainerView.makeButton(b, index: _NSTitlebarContainerView.buttonTypes.firstIndex(of: b) ?? 0)
    }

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
        _beginSheet(sheetWindow, critical: false, completionHandler: handler)
    }

    open func beginCriticalSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        _beginSheet(sheetWindow, critical: true, completionHandler: handler)
    }

    open func endSheet(_ sheetWindow: NSWindow) { endSheet(sheetWindow, returnCode: .stop) }
    open func endSheet(_ sheetWindow: NSWindow, returnCode: NSApplication.ModalResponse) { _endSheet(sheetWindow, returnCode: returnCode) }

    /// The window this one is a child of. Setting it attaches or detaches
    /// the window as `addChildWindow(_:ordered:)` and
    /// `removeChildWindow(_:)` do.
    open var parent: NSWindow? {
        get { _parent }
        set {
            guard newValue !== _parent else { return }
            _parent?.removeChildWindow(self)
            newValue?.addChildWindow(self, ordered: .above)
        }
    }

    open var childWindows: [NSWindow]? { _childWindows.isEmpty ? nil : _childWindows }

    /// Attaches a window that stays with this one: it floats above it and
    /// closes with it. The platform keeps an owned window above its owner,
    /// so a child ordered `.below` is above its parent all the same. When
    /// this window is on screen, the child is ordered in with it, without
    /// being activated, as on a Mac. (A popover's window is shown by its
    /// popover and is left to it.)
    open func addChildWindow(_ childWin: NSWindow, ordered place: OrderingMode) {
        guard childWin !== self, childWin._parent !== self else { return }
        childWin._parent?.removeChildWindow(childWin)
        _childWindows.append(childWin)
        childWin._parent = self
        childWin._platformWindow?.owner = _platformWindow
        if isVisible, !isMiniaturized, childWin._hasPlatformWindowOfItsOwn, !childWin.isVisible {
            childWin._show(activating: false)
        }
    }

    open func removeChildWindow(_ childWin: NSWindow) {
        guard childWin._parent === self else { return }
        _childWindows.removeAll { $0 === childWin }
        childWin._parent = nil
        childWin._platformWindow?.owner = nil
    }

    // MARK: The platform window
    //
    // See WindowRuntime.swift for how these are used.

    /// The platform window, or nil once the window is closed. Showing a
    /// closed window makes a new one.
    var _platformWindow: (any PlatformWindow)?

    // A popover's window (Panels/Popovers.swift) has no platform window of
    // its own: its views are shown in a popover of another window's, and
    // answer the four members below otherwise.

    /// Whether showing the window makes it a platform window when it has
    /// none (a closed window shown again).
    var _hasPlatformWindowOfItsOwn: Bool { true }

    /// The element the window's views are shown in, which takes the input
    /// that reaches the window: its platform window's root. Nil while the
    /// window has none, as when it is closed.
    var _rootElement: (any PlatformElement)? { _platformWindow?.root }

    /// The platform window that shows the window's views and holds their
    /// keyboard focus.
    var _displayingPlatformWindow: (any PlatformWindow)? { _platformWindow }

    /// A point in `_displayingPlatformWindow`'s content coordinates, where
    /// the platform reports the pointer, in this window's content
    /// coordinates.
    func _contentPoint(fromPlatform point: CGPoint) -> CGPoint { point }

    let _bridge = _NSWindowPlatformDelegate()
    var _isApplyingFrame = false
    /// `toggleFullScreen(_:)` is asking the platform: "will" is announced.
    var _fullScreenRequested = false
    var _willCloseAnnounced = false
    var _willMiniaturizeAnnounced = false
    var _platformReportsVisible = true
    var _displayPassScheduled = false
    var _input = _NSWindowInputState()
    /// Views with a backing layer, whose layers are read at each commit.
    var _layerBackedViews: [_WeakView] = []
    /// Views drawn in part, which each display pass checks against what is
    /// visible of them (Runtime/ViewElements.swift).
    var _partlyDrawnViews: [_WeakView] = []
}

/// The root view of a window. Its coordinates are the window's, and its
/// element is the platform window's root, which fills the content area: the
/// title bar and menu bar at the top of the frame, and the border, are
/// outside it.
final class _NSWindowFrameView: NSView {
    override var _elementSpace: _NSGeometry.ViewSpace {
        let content = window?._contentArea ?? bounds
        return _NSGeometry.ViewSpace(bounds: content, elementSize: content.size, isFlipped: false)
    }

    /// The window's background colour behind its content, as AppKit's frame
    /// view draws it; content that draws no background of its own, such as
    /// a grouped form, stands on it. A window shown in another's element, a
    /// popover, has the platform's background instead.
    override func draw(_ dirtyRect: NSRect) {
        guard let window, window._hasPlatformWindowOfItsOwn, let color = window.backgroundColor else { return }
        color.setFill()
        window._contentArea.fill()
    }
}

/// Stands where AppKit's title bar container does, at the top of the frame
/// view, holding the title bar view and in it the standard buttons. None of
/// these views is shown: they own no elements, because Windows draws the
/// title bar. Their frames are AppKit's customary ones (a 28-point bar, 14 by
/// 16 point buttons 20 points apart) so that code which measures them gets
/// sensible numbers.
final class _NSTitlebarContainerView: NSView {
    static let height: CGFloat = 28
    static let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    let titlebarView = _NSTitlebarView(frame: .zero)

    override var _ownsPlatformElement: Bool { false }
    // A hit test from the frame view finds the buttons where they are, as
    // AppKit's does (code checks that its title bar buttons stay clickable
    // where it moved them). The platform's pointer input never reaches
    // them: Windows handles presses on its own title bar and caption
    // buttons, and the window dispatches the rest from its content view
    // (`NSWindow._hitView(at:)`), which these views are not in.

    static func makeButton(_ type: NSWindow.ButtonType, index: Int) -> NSButton {
        let button = _NSTitlebarButton(frame: NSRect(x: 7 + CGFloat(index) * 20, y: (height - 16) / 2, width: 14, height: 16))
        button.isBordered = false
        return button
    }
}

final class _NSTitlebarView: NSView {
    override var _ownsPlatformElement: Bool { false }
}

final class _NSTitlebarButton: NSButton {
    override var _ownsPlatformElement: Bool { false }
}

/// An entry in a list of views that does not keep the view alive.
struct _WeakView {
    weak var view: NSView?
    init(_ view: NSView) { self.view = view }
}

/// A value that crosses to the main queue although its type is not
/// `Sendable`. Whoever makes one vouches that it is used from one thread at
/// a time.
struct _UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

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
    /// The size the controller's view would like. A popover showing the
    /// controller follows it (NSPopover.swift).
    open var preferredContentSize: NSSize = .zero {
        didSet { if preferredContentSize != oldValue { _presentingPopover?._contentPreferredSizeDidChange() } }
    }
    /// The popover whose content view controller this is.
    weak var _presentingPopover: NSPopover?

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
