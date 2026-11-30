import Foundation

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
            platform = HeadlessPlatform()
        } else if let makeDefault {
            platform = makeDefault()
        } else {
            fatalError("WinSwiftUI: no platform is installed. Tests install a headless platform, or run with "
                + "\(environmentVariable)=headless; apps link the bridge.")
        }
        installed = platform
        return platform
    }

    /// Replaces the platform. For tests.
    public static func install(_ platform: (any PlatformServices)?) {
        installed = platform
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
    /// The app was asked to open files or URLs, at launch or later.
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
}

extension PlatformApplicationDelegate {
    /// A delegate that does not care is not required to say so.
    public func applicationDidReopen() {}
}

// MARK: Images, clipboard, menus

@MainActor
public protocol PlatformImage: AnyObject {
    /// In points.
    var size: CGSize { get }
    var pixels: PlatformBitmap? { get }
    /// Encodes as "public.png", "public.jpeg" or "public.tiff". `quality` is
    /// 0 to 1 for lossy types.
    func encoded(as type: String, quality: Double) -> Data?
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
    public var state: MenuItemState
    /// Shows the state as a check mark that the user can toggle.
    public var isToggle: Bool
    public var shortcut: KeyShortcut?
    public var image: (any PlatformImage)?
    public var submenu: (any PlatformMenu)?
    /// Passed back to the menu's `chosen` handler.
    public var tag: UInt64
    public var tooltip: String?

    public init(title: String, tag: UInt64, isEnabled: Bool = true, state: MenuItemState = .off, isToggle: Bool = false,
                shortcut: KeyShortcut? = nil, image: (any PlatformImage)? = nil, submenu: (any PlatformMenu)? = nil,
                tooltip: String? = nil) {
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
    }

    public static var separator: MenuItem {
        var item = MenuItem(title: "", tag: 0)
        item.isSeparator = true
        return item
    }
}

/// A menu: the items of a menu bar, of one of its menus, or of a context menu.
@MainActor
public protocol PlatformMenu: AnyObject {
    var title: String { get set }
    var items: [MenuItem] { get set }
    /// Changes one item in place, found by tag.
    func updateItem(tag: UInt64, to item: MenuItem)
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
    /// The window became fully hidden behind others (false), or visible again.
    func window(_ window: any PlatformWindow, didChangeOcclusion isVisible: Bool)
}

@MainActor
public protocol PlatformWindow: AnyObject {
    /// Held weakly.
    var delegate: (any PlatformWindowDelegate)? { get set }
    /// The element that fills the window's content area.
    var root: any PlatformElement { get }
    var title: String { get set }
    var style: WindowStyle { get set }
    /// The window's outer frame in screen coordinates, in points.
    var frame: CGRect { get set }
    var contentSize: CGSize { get set }
    var minimumContentSize: CGSize { get set }
    /// The height of the title area above the content, in points: zero for a
    /// window without a title bar, and for a borderless or
    /// full-size-content window.
    var titleBarHeight: Double { get }
    /// Pixels per point on the window's screen.
    var scale: Double { get }

    func show(activating: Bool)
    func hide()
    /// Closes without asking the delegate's `windowShouldClose`. The
    /// delegate's `windowDidClose` is still called. A closed window cannot
    /// be shown again.
    func close()
    func minimize()
    func restore()
    func toggleMaximize()
    var isVisible: Bool { get }
    var isActive: Bool { get }
    var isMinimized: Bool { get }
    var isMaximized: Bool { get }

    /// A window that floats above its owner and closes with it.
    var owner: (any PlatformWindow)? { get set }
    var isAlwaysOnTop: Bool { get set }
    var opacity: Double { get set }
    /// The menu bar shown at the top of the window.
    var menuBar: (any PlatformMenu)? { get set }
    /// With full-size content: the regions that drag the window, in content
    /// coordinates. Everything else in the title area stays interactive.
    var dragRegions: [CGRect] { get set }
    /// Marks the window's document as having unsaved changes.
    var isDocumentEdited: Bool { get set }
    /// Starts moving the window with the pointer, for a custom header's drag.
    func beginDrag()

    var focusedElement: (any PlatformElement)? { get }
    /// Sees key presses before any element. Return true to consume the
    /// event. Used for menu shortcuts and event monitors.
    var keyPreview: (@MainActor (KeyEvent, _ isDown: Bool) -> Bool)? { get set }

    /// Shows `content` as a modal sheet over the window. Input to the rest
    /// of the window is blocked until it is dismissed.
    func showSheet(_ content: any PlatformElement, size: CGSize) -> Bool
    func dismissSheet(_ content: any PlatformElement)
}

// MARK: Dialogs

public enum AlertStyle: Int32, Sendable { case informational, warning, critical }
public enum AlertButtonRole: Int32, Sendable { case `default`, cancel, destructive }

public struct PlatformAlert {
    public struct Button: Sendable {
        public var title: String
        public var role: AlertButtonRole

        public init(title: String, role: AlertButtonRole = .default) {
            self.title = title
            self.role = role
        }
    }

    public var style: AlertStyle
    public var title: String
    public var message: String
    public var buttons: [Button]
    /// A check box under the message, such as "Don't ask again".
    public var suppressionTitle: String?
    /// Extra content between the message and the buttons.
    public var accessory: (any PlatformElement)?
    public var accessorySize: CGSize

    public init(style: AlertStyle = .informational, title: String, message: String = "", buttons: [Button],
                suppressionTitle: String? = nil, accessory: (any PlatformElement)? = nil, accessorySize: CGSize = .zero) {
        self.style = style
        self.title = title
        self.message = message
        self.buttons = buttons
        self.suppressionTitle = suppressionTitle
        self.accessory = accessory
        self.accessorySize = accessorySize
    }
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

        public init(name: String, extensions: [String]) {
            self.name = name
            self.extensions = extensions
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
    func setTheme(_ theme: PlatformTheme)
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
    func beep()
    /// Opens a URL or a file with its default application.
    func open(_ url: URL) -> Bool
    /// Shows a file or folder selected in File Explorer.
    func revealInFileManager(_ path: String) -> Bool
    var clipboard: any PlatformClipboard { get }

    // MARK: Making things

    func makeWindow(style: WindowStyle) -> any PlatformWindow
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
    /// `anchor`'s coordinates. `dismissed` is called however it closes.
    func showPopover(_ content: any PlatformElement, size: CGSize, anchor: any PlatformElement, anchorRect: CGRect,
                     preferredEdge: PopoverEdge, dismissed: @escaping @MainActor () -> Void) -> Bool
    func dismissPopover(_ content: any PlatformElement)
    func setPopoverSize(_ size: CGSize, for content: any PlatformElement)

    /// Shows an alert over `window`, or app-wide when it is nil. Returns at once.
    func showAlert(_ alert: PlatformAlert, in window: (any PlatformWindow)?,
                   completion: @escaping @MainActor (AlertResult) -> Void)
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
