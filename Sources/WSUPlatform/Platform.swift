import Foundation
import WSUCoreGraphics

// The platform seam: everything the AppKit and SwiftUI shims need from
// Windows, as Swift protocols. Two implementations exist: one over the native
// bridge (Bridge/include/WSUBridge.h), and a headless one for tests that
// records what it is asked to show and lets a test play the user.
//
// The protocols mirror the bridge's C interface section by section. When one
// changes, change the other.

/// The platform in use. Set once, before any window or element is made.
@MainActor
public enum Platform {
    private static var installed: (any PlatformServices)?
    /// Makes the default platform the first time one is needed. The module
    /// that implements the bridge-backed platform sets this.
    public static var makeDefault: (@MainActor () -> any PlatformServices)?

    /// The name of the environment variable that chooses the platform for a
    /// process that installs none. Its one value is "headless": the platform
    /// that shows nothing. An app's own test suite, which this project does
    /// not edit and so cannot make install a platform, is run that way.
    public static let environmentVariable = "WSU_PLATFORM"

    public static var current: any PlatformServices {
        if let installed { return installed }
        let platform: any PlatformServices
        if ProcessInfo.processInfo.environment[environmentVariable] == "headless" {
            // An app's tests compare text drawn in the process (TextKit, Core
            // Graphics) with text the platform lays out, which are the same
            // text on a Mac: it measures as the bridge does.
            let headless = HeadlessPlatform()
            headless.measuresTextWithDirectWrite = true
            platform = headless
        } else if let makeDefault {
            platform = makeDefault()
        } else {
            fatalError("WinSwiftUI: no platform is installed. Tests install a headless platform, or run with "
                + "\(environmentVariable)=headless; apps link the bridge.")
        }
        installed = platform
        connectPointer()
        return platform
    }

    /// Whether `current` has a platform or can make one, without making it.
    public static var isAvailable: Bool {
        installed != nil || makeDefault != nil || ProcessInfo.processInfo.environment[environmentVariable] == "headless"
    }

    /// Replaces the platform. For tests.
    public static func install(_ platform: (any PlatformServices)?) {
        installed = platform
        connectPointer()
    }

    /// Gives Core Graphics the platform's pointer, which a new `CGEvent`
    /// takes as its location.
    private static func connectPointer() {
        CGEvent._platformPointerLocation = {
            Thread.isMainThread ? MainActor.assumeIsolated { installed?.pointerLocation } : nil
        }
    }
}

// MARK: Application

public struct ApplicationOptions: Sendable {
    public var theme: PlatformTheme
    /// Shown by the system where an app name is needed.
    public var displayName: String
    /// When true the app keeps running with no windows open, as macOS apps do.
    public var keepsRunningWithoutWindows: Bool
    /// Names the app so that only one instance of it runs: a further launch
    /// passes its files and URLs to the first instance and exits. Nil lets
    /// every launch be its own process.
    public var singleInstanceKey: String?

    public init(theme: PlatformTheme = .system, displayName: String, keepsRunningWithoutWindows: Bool = true,
                singleInstanceKey: String? = nil) {
        self.theme = theme
        self.displayName = displayName
        self.keepsRunningWithoutWindows = keepsRunningWithoutWindows
        self.singleInstanceKey = singleInstanceKey
    }
}

@MainActor
public protocol PlatformApplicationDelegate: AnyObject {
    /// The platform is up; windows may be created from here on.
    func applicationDidLaunch()
    /// The user or the system asked the app to quit. Return false to refuse.
    func applicationShouldTerminate() -> Bool
    /// Last call before the process exits.
    func applicationWillTerminate()
    /// The app was asked to open files or URLs. What it was started to open
    /// comes before `applicationDidLaunch`, all at once.
    func application(open urls: [URL])
    /// The system theme, accent colour or contrast setting changed.
    func applicationAppearanceDidChange()
    /// Called once per turn of the UI loop before it waits for input, so that
    /// run-loop observers can run.
    func applicationWillWait()
    /// The user started the app again with nothing to open, and this
    /// instance was told (see `ApplicationOptions.singleInstanceKey`). The
    /// app does what a macOS app does when its Dock icon is clicked.
    func applicationDidReopen()
    /// The app became active (true) or stopped being active (false). The
    /// app is active while one of its windows is the active window, or since
    /// `activateWithoutWindow()` until another program is. Becoming
    /// active is reported before the window's activation; stopping, after
    /// its deactivation. Moving activation between the app's own windows
    /// reports nothing.
    func applicationDidChangeActive(_ isActive: Bool)
    /// Disks arrived or went, each by the path it is or was mounted at.
    func applicationVolumesDidChange(mounted: [URL], unmounted: [URL])
}

extension PlatformApplicationDelegate {
    /// A delegate that does not care is not required to say so.
    public func applicationDidReopen() {}
    /// A delegate that does not care is not required to say so.
    public func applicationDidChangeActive(_ isActive: Bool) {}
    /// A delegate that does not care is not required to say so.
    public func applicationVolumesDidChange(mounted: [URL], unmounted: [URL]) {}
}

// MARK: Images, clipboard, menus

/// An image. What it shows never changes once it is made, so its size, its
/// pixels and its encoded forms are read on any thread, and the reading never
/// waits for the main thread: an app reads them on its workers, and its main
/// thread may be waiting for those very workers. Whether it is a template
/// can change, and is the main actor's.
@MainActor
public protocol PlatformImage: AnyObject, Sendable {
    /// In points. Any thread.
    nonisolated var size: CGSize { get }
    /// Any thread.
    nonisolated var pixels: PlatformBitmap? { get }
    /// Encodes as "public.png", "public.jpeg" or "public.tiff". `quality` is
    /// 0 to 1 for lossy types. Any thread.
    nonisolated func encoded(as type: String, quality: Double) -> Data?
    /// A template image: only its coverage matters, and where it is shown it
    /// is filled with the tint. Symbols are templates from the start.
    var isTemplate: Bool { get set }
}

@MainActor
public protocol PlatformClipboard: AnyObject {
    /// Replaces the clipboard's contents with the given representations.
    func set(_ items: [DataItem])
    /// Goes up whenever the clipboard's contents change.
    var changeCount: UInt64 { get }
    /// The types of the contents, in the order they were given, without repeats.
    var types: [String] { get }
    func hasType(_ type: String) -> Bool
    func data(forType type: String) -> Data?
}

public enum MenuItemState: Int32, Sendable { case off, on, mixed }

public struct KeyShortcut: Hashable, Sendable {
    /// A Windows virtual-key code.
    public var virtualKey: UInt32
    public var modifiers: Modifiers

    public init(virtualKey: UInt32, modifiers: Modifiers) {
        self.virtualKey = virtualKey
        self.modifiers = modifiers
    }
}

public struct MenuItem {
    public var title: String
    public var isSeparator: Bool
    public var isEnabled: Bool
    /// Where the platform has no mixed mark, a mixed item shows as off.
    public var state: MenuItemState
    /// Shows the state as a check mark that the user can toggle.
    public var isToggle: Bool
    public var shortcut: KeyShortcut?
    public var image: (any PlatformImage)?
    public var submenu: (any PlatformMenu)?
    /// Passed back to the menu's `chosen` handler.
    public var tag: UInt64
    public var tooltip: String?
    /// The title is drawn in the system's critical colour, as a SwiftUI
    /// `Button` of the destructive role is in a menu.
    public var isDestructive: Bool
    /// A heading over the items that follow (`NSMenuItem.sectionHeader`, a
    /// SwiftUI menu's `Section`): its title is shown, it cannot be chosen,
    /// and its other fields are ignored. Make one with `sectionHeader(_:)`.
    public var isSectionHeader: Bool { isSeparator && !title.isEmpty }

    public init(title: String, tag: UInt64, isEnabled: Bool = true, state: MenuItemState = .off, isToggle: Bool = false,
                shortcut: KeyShortcut? = nil, image: (any PlatformImage)? = nil, submenu: (any PlatformMenu)? = nil,
                tooltip: String? = nil, isDestructive: Bool = false) {
        self.title = title
        self.isSeparator = false
        self.isEnabled = isEnabled
        self.state = state
        self.isToggle = isToggle
        self.shortcut = shortcut
        self.image = image
        self.submenu = submenu
        self.tag = tag
        self.tooltip = tooltip
        self.isDestructive = isDestructive
    }

    public static var separator: MenuItem {
        var item = MenuItem(title: "", tag: 0)
        item.isSeparator = true
        return item
    }

    /// A section header: a separator with a title, as the bridge's header
    /// represents one.
    public static func sectionHeader(_ title: String) -> MenuItem {
        precondition(!title.isEmpty, "MenuItem.sectionHeader: a section header has a title")
        var item = MenuItem(title: title, tag: 0)
        item.isSeparator = true
        return item
    }
}

/// A menu: the items of a menu bar, of one of its menus, or of a context menu.
@MainActor
public protocol PlatformMenu: AnyObject {
    /// It can change at any time, open or not.
    var title: String { get set }
    var items: [MenuItem] { get set }
    /// Changes one item in place, found by tag.
    func updateItem(tag: UInt64, to item: MenuItem)
    /// The handlers can be replaced or cleared at any time; once cleared,
    /// none is called again.
    var chosen: (@MainActor (UInt64) -> Void)? { get set }
    /// The menu is about to open: the moment to refresh enabled and checked states.
    var willOpen: (@MainActor () -> Void)? { get set }
    var closed: (@MainActor () -> Void)? { get set }
    /// Shows the menu as a context menu at a point in an element's coordinates.
    func popUp(at location: CGPoint, in element: any PlatformElement)
    /// As `popUp`, but does not return until the menu has closed, while
    /// still running the UI loop. Returns whether an item was chosen. For
    /// `NSMenu.popUp(positioning:at:in:)`, which waits.
    func popUpModal(at location: CGPoint, in element: any PlatformElement) -> Bool
    /// Closes the menu if it is open, with its open submenus, as
    /// `NSMenu.cancelTracking()` does. Nothing is chosen; `closed` is called
    /// for each menu that closes, innermost first, before this returns or
    /// later. Does nothing when the menu is not open.
    func dismiss()
}

// MARK: Windows

public struct WindowStyle: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let titled = WindowStyle(rawValue: 1 << 0)
    public static let closable = WindowStyle(rawValue: 1 << 1)
    public static let minimizable = WindowStyle(rawValue: 1 << 2)
    public static let resizable = WindowStyle(rawValue: 1 << 3)
    /// Content extends under the title bar; the app draws its own header.
    public static let fullSizeContent = WindowStyle(rawValue: 1 << 4)
    /// A floating tool window: no taskbar entry, stays above its owner.
    public static let utility = WindowStyle(rawValue: 1 << 5)
    /// No frame at all.
    public static let borderless = WindowStyle(rawValue: 1 << 6)
}

/// Where the pointer goes over a window (`WSUPointerPassThrough`).
public enum PointerPassThrough: Int32, Sendable {
    /// The window takes the pointer over its whole frame.
    case none = 0
    /// The pointer passes through the whole window, to whatever is behind it:
    /// no press, move or wheel reaches it, and a click does not activate it.
    case all = 1
    /// The pointer passes through where the window draws nothing
    /// (`PlatformWindow.takesPointer(at:)`). For an opaque window, `.none`.
    case transparent = 2
}

@MainActor
public protocol PlatformWindowDelegate: AnyObject {
    /// The user asked to close the window. Return false to keep it open.
    func windowShouldClose(_ window: any PlatformWindow) -> Bool
    func windowDidClose(_ window: any PlatformWindow)
    func window(_ window: any PlatformWindow, didChangeActivation isActive: Bool)
    /// The content area's size changed. In points.
    func window(_ window: any PlatformWindow, didResizeContentTo size: CGSize)
    func window(_ window: any PlatformWindow, didMoveTo origin: CGPoint)
    func window(_ window: any PlatformWindow, didChangeScaleTo scale: Double)
    func window(_ window: any PlatformWindow, didChangeMinimized isMinimized: Bool)
    /// The window stopped being visible (false), or became visible again: it
    /// is visible while it is shown and not minimized, and a new window is
    /// not. Being covered by other windows is not detected. A call that
    /// shows, hides, minimizes or restores the window reports this before it
    /// returns, and last: after the activation it causes and after
    /// `didChangeMinimized`. Nothing is reported after `windowDidClose`.
    func window(_ window: any PlatformWindow, didChangeOcclusion isVisible: Bool)
    /// The user started (true) or finished (false) resizing the window by
    /// its border, as AppKit's live resize. The resizes of the drag come
    /// between the two.
    func window(_ window: any PlatformWindow, didChangeLiveResize isResizing: Bool)
    /// The window entered (true) or left (false) full screen, whatever made
    /// it (`setFullScreen(_:)`). It is the last report of the change: the
    /// window's `isFullScreen` is already the new state during any move or
    /// resize the change reports, and the new frame and insets hold when
    /// this is called, which the delegate reads again then. All of it comes
    /// before `setFullScreen(_:)` returns when that call made the change.
    func window(_ window: any PlatformWindow, didChangeFullScreen isFullScreen: Bool)
}

extension PlatformWindowDelegate {
    /// A delegate that does not care is not required to say so.
    public func window(_ window: any PlatformWindow, didChangeLiveResize isResizing: Bool) {}
    /// A delegate that does not care is not required to say so.
    public func window(_ window: any PlatformWindow, didChangeFullScreen isFullScreen: Bool) {}
}

@MainActor
public protocol PlatformWindow: AnyObject {
    /// Held weakly. Setting nil stops every delegate call at once.
    var delegate: (any PlatformWindowDelegate)? { get set }
    /// The element that fills the window's content area.
    var root: any PlatformElement { get }
    var title: String { get set }
    var style: WindowStyle { get set }
    /// The window's own theme, as `NSWindow.appearance` gives one: it applies
    /// to the window's chrome (title bar, caption buttons, frame, menu bar)
    /// and is the default theme of its content, its popovers and sheets.
    /// `.system`, the default, follows the application's theme; a window
    /// with a theme of its own keeps it when the application's changes.
    var theme: PlatformTheme { get set }
    /// The window's outer frame in screen coordinates, in points: the
    /// content size plus `contentInsets`.
    var frame: CGRect { get set }
    var contentSize: CGSize { get set }
    /// The smallest content size the user can resize the window to. It
    /// limits the user's resizing only: sizes set by calls are applied as
    /// given, and setting it resizes nothing.
    var minimumContentSize: CGSize { get set }
    /// The largest content size the user can resize the window to, as
    /// `NSWindow.contentMaxSize`; infinite on an axis for no limit, the
    /// default. As the minimum, it limits the user's resizing only.
    var maximumContentSize: CGSize { get set }
    /// The height of the title area above the content, in points: the title
    /// bar (none without `.titled`, or with `.borderless` or
    /// `.fullSizeContent`) and the menu bar when the window has one. It is
    /// `contentInsets.top`.
    var titleBarHeight: Double { get }
    /// The distances from the frame in to the content area: `top` is the
    /// title area, the others the border. The content area's top-left on
    /// screen is the frame's origin plus (`leading`, `top`).
    var contentInsets: PlatformInsets { get }
    /// Pixels per point on the window's screen.
    var scale: Double { get }

    /// Shows the window. With `activating` it is also restored if it is
    /// minimized and becomes the active window.
    ///
    /// Only this, with `activating`, and the user activate a window. Nothing
    /// else done to a window that is not active activates it: showing it
    /// without `activating`, `restore()`, minimizing and maximizing, moving
    /// and sizing, full screen, focus calls, and a popover, sheet, menu or
    /// alert opening in it (`wsu_window_show`). Code that wants a window
    /// active after any of those asks for it here.
    func show(activating: Bool)
    func hide()
    /// Closes without asking the delegate's `windowShouldClose`. The
    /// delegate's `windowDidClose` is still called. A closed window cannot
    /// be shown again.
    func close()
    func minimize()
    /// Brings a minimized window back, or a maximized one to its earlier
    /// frame. It does not activate the window.
    func restore()
    func toggleMaximize()
    /// Asks for the user's attention while another program's window is in
    /// front, as `NSApp.requestUserAttention(_:)` bounces the Dock icon: the
    /// window's taskbar button and title bar flash, a few times for
    /// `.informational`, after which the button stays lit, and until the
    /// window is in front for `.critical`. Nil takes the request back. The
    /// window's coming to the front ends it too, and a window that is in
    /// front shows nothing. It activates no window
    /// (`wsu_window_request_attention`).
    func requestAttention(_ attention: PlatformAttention?)
    var isVisible: Bool { get }
    var isActive: Bool { get }
    var isMinimized: Bool { get }
    var isMaximized: Bool { get }
    /// Whether the window is in full screen: covering its monitor with no
    /// title bar or border, its menu bar kept at the top
    /// (`wsu_window_is_full_screen`). True from the start of entering,
    /// before any report of the change, and false from the start of leaving.
    var isFullScreen: Bool { get }
    /// Puts the window in full screen or takes it out, as
    /// `NSWindow.toggleFullScreen(_:)` does (`wsu_window_set_full_screen`).
    /// The frame becomes the monitor's and the content insets the menu
    /// bar's alone; leaving gives back the style, frame and maximized state
    /// the window had. The delegate hears `didChangeFullScreen` before this
    /// returns; asking for the state the window is in does nothing, and a
    /// hidden or minimized window cannot enter (leaving always works).
    /// While in full screen the window is not maximized, moved or resized,
    /// by the user or by these members, nor minimized by `minimize()`, and a
    /// style set meanwhile waits until it leaves. The system can still
    /// minimize it; that is reported as for any window, and `restore()`
    /// brings it back, in full screen throughout.
    func setFullScreen(_ fullScreen: Bool)

    /// A window that floats above its owner and closes with it.
    var owner: (any PlatformWindow)? { get set }
    var isAlwaysOnTop: Bool { get set }
    /// The opacity of the whole window, a window that is not opaque
    /// included, on top of whatever its content draws.
    var opacity: Double { get set }
    /// Whether the window fills its content area with the theme's window
    /// background behind its root (true, the default). A window that is not
    /// opaque is composed with what is behind it on the desktop, pixel by
    /// pixel: where its elements draw nothing, what is behind shows, and what
    /// they draw with alpha below 1 is translucent over it. Its title bar,
    /// menu bar and border are drawn as ever (`wsu_window_set_opaque`).
    var isOpaque: Bool { get set }
    /// Where the pointer goes over the window: to it, or through it to
    /// whatever is behind it on the desktop (`wsu_window_set_pointer_pass_through`).
    var pointerPassThrough: PointerPassThrough { get set }
    /// Whether the window, by `pointerPassThrough`, takes the pointer at
    /// `point`, in its content coordinates: false outside the frame, and
    /// with `.transparent` true only where the window draws something, by
    /// the rules at `wsu_window_takes_pointer_at`.
    func takesPointer(at point: CGPoint) -> Bool
    /// Whether the user's click activates the window (true, the default). A
    /// window a click does not activate still takes the click, while the
    /// active window stays active (`wsu_window_set_activates_on_click`).
    var activatesOnClick: Bool { get set }
    /// The menu bar shown in the window, between the title bar and the
    /// content area. Adding it grows the frame and keeps the content size
    /// (a maximized window's content shrinks instead); removing it does the
    /// reverse.
    var menuBar: (any PlatformMenu)? { get set }
    /// With full-size content: the regions that drag the window, in content
    /// coordinates. Everything else in the title area stays interactive.
    var dragRegions: [CGRect] { get set }
    /// Marks the window's document as having unsaved changes.
    var isDocumentEdited: Bool { get set }
    /// Starts moving the window with the pointer, for a custom header's drag.
    func beginDrag()

    var focusedElement: (any PlatformElement)? { get }
    /// Focuses no element, as `NSWindow.makeFirstResponder(nil)` does: the
    /// focused element hears `focusChanged(false)`, and keys go to the root
    /// as with nothing focused. Does nothing when nothing is focused.
    func clearFocus()
    /// The element a press at `point`, in the window's content coordinates,
    /// would reach: the target of the press hit test (stated at
    /// `wsu_element_set_hit_testable`), through the window's popovers, its
    /// sheet and its root as a press is; nil when nothing there takes
    /// presses, when the window is closed, and while an alert is shown over
    /// the window, which takes every press itself. It changes nothing and calls no
    /// handler; capture, and the popovers a press outside them would
    /// dismiss, are not considered. For input that did not come from the
    /// platform, so that it lands where a real press would.
    func element(at point: CGPoint) -> (any PlatformElement)?
    /// Sees key presses before any element. Return true to consume the
    /// event. Used for menu shortcuts and event monitors.
    var keyPreview: (@MainActor (KeyEvent, _ isDown: Bool) -> Bool)? { get set }

    /// Shows `content` as a modal sheet over the window. Input to the rest
    /// of the window is blocked until it is dismissed.
    func showSheet(_ content: any PlatformElement, size: CGSize) -> Bool
    func dismissSheet(_ content: any PlatformElement)
    /// Resizes a shown sheet, which stays at the top of the content area,
    /// centred across it. Does nothing when the content is not this window's sheet.
    func setSheetSize(_ size: CGSize, for content: any PlatformElement)
}

// MARK: Dialogs

public enum AlertStyle: Int32, Sendable { case informational, warning, critical }
public enum AlertButtonRole: Int32, Sendable { case `default`, cancel, destructive }

/// An alert. Its buttons follow Windows' order (see `WSUAlert`): the first
/// button with the default role is the default one, which Enter chooses;
/// Escape chooses the first cancel button. Alerts are shown one at a time.
public struct PlatformAlert {
    public struct Button: Sendable {
        public var title: String
        public var role: AlertButtonRole
        /// A disabled button is dimmed and cannot be chosen, by a click or a key.
        public var isEnabled: Bool
        /// While the alert is up, this key chooses the button if it is
        /// enabled, as `NSButton.keyEquivalent` does in an `NSAlert`.
        public var shortcut: KeyShortcut?

        public init(title: String, role: AlertButtonRole = .default, isEnabled: Bool = true,
                    shortcut: KeyShortcut? = nil) {
            self.title = title
            self.role = role
            self.isEnabled = isEnabled
            self.shortcut = shortcut
        }
    }

    public var style: AlertStyle
    public var title: String
    public var message: String
    public var buttons: [Button]
    /// A check box under the message, such as "Don't ask again".
    public var suppressionTitle: String?
    /// Whether the suppression check box starts checked.
    public var isSuppressionChecked: Bool
    /// Extra content between the message and the buttons. It is for stock
    /// controls: the input handlers of the elements in it are not called.
    public var accessory: (any PlatformElement)?
    public var accessorySize: CGSize
    /// The title of the alert's own window, where it has one, and the name
    /// assistive technology reads for it. Nil for the app's display name.
    public var windowTitle: String?

    public init(style: AlertStyle = .informational, title: String, message: String = "", buttons: [Button],
                suppressionTitle: String? = nil, accessory: (any PlatformElement)? = nil, accessorySize: CGSize = .zero,
                isSuppressionChecked: Bool = false, windowTitle: String? = nil) {
        self.style = style
        self.title = title
        self.message = message
        self.buttons = buttons
        self.suppressionTitle = suppressionTitle
        self.isSuppressionChecked = isSuppressionChecked
        self.accessory = accessory
        self.accessorySize = accessorySize
        self.windowTitle = windowTitle
    }
}

/// An alert shown without waiting, which the app can close.
@MainActor
public protocol PlatformAlertSession: AnyObject {
    /// Closes the alert from code, as `NSWindow.endSheet(_:returnCode:)` on
    /// an alert's window does: the completion gets `button` (-1 for no
    /// button) and the suppression check box's state as it is, before this
    /// returns or later. Does nothing when the alert has already closed.
    func dismiss(button: Int)
}

public struct AlertResult: Equatable, Sendable {
    /// The index of the chosen button.
    public var button: Int
    public var isSuppressed: Bool

    public init(button: Int, isSuppressed: Bool = false) {
        self.button = button
        self.isSuppressed = isSuppressed
    }
}

public struct FileDialogOptions: Sendable {
    public struct FileType: Sendable {
        /// Shown in the type list, such as "LAD designs".
        public var name: String
        /// Without dots.
        public var extensions: [String]
        /// Items of the type are file packages: folders the user is shown,
        /// and chooses, as one file each (`WSUFileType.is_package`). A
        /// dialog that chooses files or saves then ends with a package's
        /// path when the user opens the package, and never shows what is in
        /// it; a save dialog first asks whether to replace it. The rules
        /// are at `wsu_file_dialog_run`.
        public var isPackage: Bool

        public init(name: String, extensions: [String], isPackage: Bool = false) {
            self.name = name
            self.extensions = extensions
            self.isPackage = isPackage
        }
    }

    public var isSave: Bool
    public var title: String?
    /// The confirm button's text.
    public var prompt: String?
    public var message: String?
    public var directory: String?
    /// For save: the suggested name.
    public var fileName: String?
    public var types: [FileType]
    public var allowsOtherTypes: Bool
    public var canChooseFiles: Bool
    public var canChooseDirectories: Bool
    public var allowsMultipleSelection: Bool
    public var canCreateDirectories: Bool
    /// Extra check boxes added to the dialog, with their starting states.
    /// Windows file dialogs accept only simple added controls, so an AppKit
    /// accessory view is reduced to these.
    public var options: [(title: String, isOn: Bool)]

    public init(isSave: Bool) {
        self.isSave = isSave
        self.types = []
        self.allowsOtherTypes = false
        self.canChooseFiles = true
        self.canChooseDirectories = false
        self.allowsMultipleSelection = false
        self.canCreateDirectories = true
        self.options = []
    }
}

public struct FileDialogResult: Sendable {
    public var paths: [String]
    /// The final states of `FileDialogOptions.options`, in order.
    public var optionStates: [Bool]

    public init(paths: [String], optionStates: [Bool] = []) {
        self.paths = paths
        self.optionStates = optionStates
    }
}

public enum PopoverEdge: Int32, Sendable { case top, leading, bottom, trailing }

// MARK: Services

@MainActor
public protocol PlatformServices: AnyObject {
    // MARK: Application

    /// Starts the platform and runs the UI loop on the calling thread. Does
    /// not return: the process exits when the app terminates.
    func run(_ options: ApplicationOptions, delegate: any PlatformApplicationDelegate) -> Never
    /// Asks the app to quit, consulting the delegate unless `force`.
    func terminate(force: Bool)
    /// Whether an application here ends when its last window closes. On a
    /// Mac an app with no window stays reachable in the Dock, and its
    /// delegate decides; on Windows nothing shows that it is still running,
    /// so it quits, as its Quit command would. Not part of the C interface:
    /// each platform knows its own convention.
    var quitsWithLastWindow: Bool { get }
    func setTheme(_ theme: PlatformTheme)
    /// The app's icon, as `NSApp.applicationIconImage`: shown by the taskbar
    /// for its windows and in their title bars. Nil for the executable's own.
    var applicationIcon: (any PlatformImage)? { get set }
    /// A short label over the app's taskbar button, as `NSDockTile.badgeLabel`.
    /// Nil or empty for none.
    var badgeLabel: String? { get set }
    /// Runs `work` on the UI thread soon. Callable from any thread.
    nonisolated func post(_ work: @escaping @MainActor @Sendable () -> Void)

    // MARK: System

    var appearance: SystemAppearance { get }
    var screens: [ScreenInfo] { get }
    /// The modifier keys and pointer buttons held right now.
    var currentModifiers: Modifiers { get }
    var currentPointerButtons: PointerButtons { get }
    /// In screen coordinates, in points.
    var pointerLocation: CGPoint { get }
    /// The longest time from one press to the next that still counts toward
    /// a multiple click, in seconds: the user's setting.
    var doubleClickInterval: Double { get }
    /// Hides the pointer over the app's windows while `hidden` is true, and
    /// shows it again when it is false unless `setPointerHiddenUntilMoved`
    /// still hides it (`NSCursor.hide()`, `unhide()`).
    func setPointerHidden(_ hidden: Bool)
    /// Hides the pointer as `setPointerHidden` does until it next moves,
    /// anywhere, or until this is called with false
    /// (`NSCursor.setHiddenUntilMouseMoves(_:)`).
    func setPointerHiddenUntilMoved(_ hidden: Bool)
    /// Whether either hides the pointer now.
    var isPointerHidden: Bool { get }
    func beep()
    /// Opens a URL or a file with its default application.
    func open(_ url: URL) -> Bool
    /// Shows a file or folder selected in File Explorer.
    func revealInFileManager(_ path: String) -> Bool
    var clipboard: any PlatformClipboard { get }

    // MARK: Applications (Applications.swift; not part of the C interface)

    /// The programs the system offers to open a kind of item with, and the
    /// one that opens such items when the user does not choose. `kind` is a
    /// filename extension with its dot (".pdf") or a URL scheme ("https").
    /// A kind nothing is registered for has no programs and no default.
    func applications(opening kind: String) -> PlatformApplicationChoice
    /// The program in a file, for one the user chose from the file system
    /// and not from a list; nil when the file is not a program.
    func application(atPath path: String) -> PlatformApplication?
    /// The program with an identifier (`PlatformApplication.identifier`,
    /// compared without regard to case), when the system can find it by one.
    func application(withIdentifier identifier: String) -> PlatformApplication?
    /// Whether the system counts files of an extension (with its dot) as
    /// programs: opening one runs it.
    func isProgramExtension(_ fileExtension: String) -> Bool
    /// Opens files or folders with a program, as choosing it under "Open
    /// with" does. `arguments` are for a program started by its path, and
    /// come before the files. Nil when the program could not be asked.
    func open(_ paths: [String], with application: PlatformApplication, arguments: [String]) -> PlatformLaunch?
    /// The icon the system shows for a program.
    func makeApplicationIcon(_ application: PlatformApplication, pointSize: Double) -> (any PlatformImage)?
    /// The icon the system shows for files of an extension (with its dot;
    /// empty for a file of no known kind), or for a folder, without there
    /// being such an item.
    func makeFileIcon(forExtension fileExtension: String, isDirectory: Bool, pointSize: Double) -> (any PlatformImage)?
    /// Where the bundles that stand for this platform's programs are kept
    /// (Docs/applications.md): the user's own cache, or for a platform
    /// whose programs are made up, a folder of its own.
    var applicationBundlesFolder: URL { get }

    // MARK: Running programs (RunningPrograms.swift; not part of the C interface)

    /// The program that runs as a process of the user's session, or nil.
    func program(withProcessIdentifier identifier: Int32) -> PlatformProgram?
    /// Whether the active window is one of a program's.
    func isProgramActive(_ identifier: Int32) -> Bool
    /// Brings the front window of another program forward. False when it has
    /// none on screen or the system does not let this app do it: only the
    /// program the user is working with may.
    func activateProgram(_ identifier: Int32) -> Bool
    /// Lets another program come forward by itself, while this one may.
    func allowActivation(ofProgram identifier: Int32)
    /// Makes this app the active one with no window of its own on screen, if
    /// the system lets it. The delegate hears it as any change.
    func activateWithoutWindow()
    /// Starts this program again beside this one, with this process's
    /// environment and what `environment` adds. Nil when it could not be.
    func startAnotherInstance(arguments: [String], environment: [String: String]) -> PlatformLaunch?

    // MARK: Making things

    func makeWindow(style: WindowStyle) -> any PlatformWindow
    /// The insets a window of `style` would have, with or without a menu
    /// bar, for frame arithmetic before there is a window
    /// (`NSWindow.frameRect(forContentRect:styleMask:)`).
    func windowContentInsets(for style: WindowStyle, hasMenuBar: Bool) -> PlatformInsets
    func makeContainer() -> any PlatformElement
    func makeText() -> any PlatformTextElement
    func makeShape() -> any PlatformShapeElement
    func makeImageElement() -> any PlatformImageElement
    func makeCanvas() -> any PlatformCanvasElement
    func makeSwapChain() -> any PlatformSwapChainElement
    func makeScroll() -> any PlatformScrollElement
    /// A control of any kind but the text ones.
    func makeControl(_ kind: ControlKind) -> any PlatformControl
    /// A text field, secure field or text editor.
    func makeField(_ kind: ControlKind) -> any PlatformField
    func makeMenu(title: String) -> any PlatformMenu

    // MARK: Text

    /// The size the text takes when laid out in `proposed`. An infinite
    /// dimension means unconstrained. This must agree exactly with how a
    /// text element draws the same runs and options.
    func measureText(_ runs: [TextRun], options: TextLayoutOptions, proposed: CGSize) -> CGSize
    /// The distances from the top of the text, laid out as `measureText`
    /// lays it out, down to the baselines of its first and last lines.
    func textBaselines(_ runs: [TextRun], options: TextLayoutOptions, proposed: CGSize) -> (first: Double, last: Double)
    /// The rectangle of the line that holds the character at `index` (UTF-16
    /// units), in the text laid out as `measureText` lays it out, for
    /// `NSLayoutManager.lineFragmentUsedRect`. (0, 0) is the top-left of the
    /// laid-out text, as wide as a finite proposed width or else its widest
    /// line; `y` and `height` are the line's, `x` and `width` its text's. An
    /// index at the end is on the last line; one past the lines kept, on the
    /// last kept.
    func textLineRect(_ runs: [TextRun], options: TextLayoutOptions, proposed: CGSize, index: Int) -> CGRect
    func metrics(for font: FontDescription) -> FontMetrics

    // MARK: Images

    /// Copies the pixels. `scale` is pixels per point.
    func makeImage(pixels: Data, width: Int, height: Int, bytesPerRow: Int, format: PixelFormat, scale: Double)
        -> (any PlatformImage)?
    /// Decodes PNG, JPEG, GIF, TIFF, BMP, ICO or HEIF data. `scale` is pixels
    /// per point; the resolution recorded in the file is ignored.
    func makeImage(encoded data: Data, scale: Double) -> (any PlatformImage)?
    /// A glyph from the system icon font, tinted where it is shown. `name` is
    /// a glyph name of that font, or a code point written "U+E8A5".
    func makeSymbolImage(named name: String, pointSize: Double, weight: Int) -> (any PlatformImage)?
    /// The icon the system shows for a file or folder.
    func makeFileIcon(forPath path: String, pointSize: Double) -> (any PlatformImage)?

    // MARK: Popovers, alerts and dialogs

    /// Shows `content` in a light-dismiss popup pointing at `anchorRect` in
    /// `anchor`'s coordinates: against the preferred edge, centred along it,
    /// and moved inside the window's content area if it would leave it.
    /// `dismissed` is called once, however it closes: a press outside every
    /// popover, an unhandled Escape, `dismissPopover`, or its window being
    /// deactivated, hidden, minimized or closed. When a call closes it,
    /// `dismissed` may come before the call returns or later.
    func showPopover(_ content: any PlatformElement, size: CGSize, anchor: any PlatformElement, anchorRect: CGRect,
                     preferredEdge: PopoverEdge, dismissed: @escaping @MainActor () -> Void) -> Bool
    func dismissPopover(_ content: any PlatformElement)
    func setPopoverSize(_ size: CGSize, for content: any PlatformElement)

    /// Shows an alert over `window`, or app-wide when it is nil. Returns at once.
    func showAlert(_ alert: PlatformAlert, in window: (any PlatformWindow)?,
                   completion: @escaping @MainActor (AlertResult) -> Void)
    /// As `showAlert`, and returns the alert, through which the app can close
    /// it; nil when it could not be shown.
    func presentAlert(_ alert: PlatformAlert, in window: (any PlatformWindow)?,
                      completion: @escaping @MainActor (AlertResult) -> Void) -> (any PlatformAlertSession)?
    /// As `showAlert`, but does not return until a button is chosen, while
    /// still running the UI loop. For `NSAlert.runModal()`.
    func runModalAlert(_ alert: PlatformAlert, in window: (any PlatformWindow)?) -> AlertResult
    /// Shows a file dialog and waits for it, running the UI loop meanwhile.
    /// Returns nil when the user cancelled.
    func runFileDialog(_ options: FileDialogOptions, parent: (any PlatformWindow)?) -> FileDialogResult?
    /// The system colour picker, shared by the app like macOS's colour panel.
    func showColorPanel(initial: PlatformColor, supportsAlpha: Bool, changed: @escaping @MainActor (PlatformColor) -> Void)
    func hideColorPanel()

    // MARK: Graphics

    /// The Direct3D 11 device the platform created, as an `ID3D11Device *`
    /// with a reference added for the caller, or nil when there is none.
    var graphicsDevice: UnsafeMutableRawPointer? { get }
}

extension PlatformServices {
    /// Decodes at one pixel per point.
    public func makeImage(encoded data: Data) -> (any PlatformImage)? { makeImage(encoded: data, scale: 1) }
}
