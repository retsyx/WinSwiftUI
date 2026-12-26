import ShimSupport
import WSUPlatform
import WSUUniformTypeIdentifiers

/// A modal message with buttons, shown as a window or as a sheet.
///
/// The alert's text and buttons are stored here; the platform shows them in
/// its own dialog (Panels/Alerts.swift).
@preconcurrency @MainActor open class NSAlert: NSObject {
    public enum Style: UInt, Sendable {
        case warning = 0
        case informational = 1
        case critical = 2
    }

    public override init() { super.init() }

    /// An alert that presents an error's description and recovery options.
    public convenience init(error: Error) {
        self.init()
        messageText = error.localizedDescription
    }

    open var messageText: String = ""
    open var informativeText: String = ""
    open var alertStyle: Style = .warning
    open var icon: NSImage!
    open var accessoryView: NSView?
    open var showsHelp: Bool = false
    open var helpAnchor: String?
    open weak var delegate: (any NSAlertDelegate)?

    public private(set) var buttons: [NSButton] = []

    /// Adds a button. The first is the default button and returns
    /// `.alertFirstButtonReturn`, the second `.alertSecondButtonReturn`, and
    /// so on; the tag holds that value. The button is a view of the alert's
    /// window, and a click on it chooses it (Panels/Alerts.swift).
    @discardableResult
    open func addButton(withTitle title: String) -> NSButton {
        let button = _NSAlertButton(title: title, target: nil, action: nil)
        button._alert = self
        button.tag = NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + buttons.count
        if buttons.isEmpty {
            button.keyEquivalent = "\r"
        } else if title == "Cancel" {
            button.keyEquivalent = "\u{1b}"
        }
        buttons.append(button)
        return button
    }

    open var showsSuppressionButton: Bool = false

    /// The "Do not show this message again" checkbox. It exists whether or not
    /// it is shown, and is a view of the alert's window while it is.
    public private(set) lazy var suppressionButton: NSButton? = _NSAlertButton(
        checkboxWithTitle: "Do not show this message again", target: nil, action: nil)

    /// The panel that shows the alert. The platform's dialog shows it in
    /// fact; the panel stands for it, and showing the panel shows the alert
    /// as a window of its own.
    open var window: NSWindow {
        if let _panel { return _panel }
        let panel = _NSAlertPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        panel._alert = self
        _panel = panel
        return panel
    }

    /// The panel, once something asked for it.
    var _panel: _NSAlertPanel?

    /// Whether the platform's suppression check box started checked when
    /// the alert was last shown.
    var _shownSuppressionChecked = false

    /// Lays out the alert's panel now rather than just before it is shown:
    /// its content view holds the buttons, the suppression check box when it
    /// is shown, and the accessory view (Panels/Alerts.swift). The platform's
    /// dialog lays out what it shows itself.
    open func layout() { _layoutPanel() }

    /// Runs the alert as an application-modal dialog and returns the button
    /// the user chose.
    @discardableResult
    open func runModal() -> NSApplication.ModalResponse { _runModal() }

    /// Shows the alert as a sheet on `sheetWindow` and calls `handler` with
    /// the button the user chose.
    open func beginSheetModal(for sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        sheetWindow.beginSheet(window) { handler?($0) }
    }

    /// Shows the alert as a sheet and returns the button the user chose.
    @discardableResult
    open func beginSheetModal(for sheetWindow: NSWindow) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            beginSheetModal(for: sheetWindow) { continuation.resume(returning: $0) }
        }
    }
}

/// Lets an alert's owner respond to its help button.
@preconcurrency @MainActor public protocol NSAlertDelegate: NSObjectProtocol {
    func alertShowHelp(_ alert: NSAlert) -> Bool
}

extension NSAlertDelegate {
    public func alertShowHelp(_ alert: NSAlert) -> Bool { false }
}

/// Gives `NSSavePanel` the title Apple declares for it, an implicitly
/// unwrapped optional, over `NSWindow.title`, which is not one. A class cannot
/// redeclare a property with another type, but a protocol it adopts can add
/// one: `panel.title ?? ""` takes this one, and code that wants a string the
/// window's. They are one title.
@preconcurrency @MainActor public protocol _NSSavePanelTitle: AnyObject {}

extension _NSSavePanelTitle where Self: NSSavePanel {
    /// The panel's title. Setting nil gives it its standard one again.
    public var title: String! {
        get { (self as NSWindow).title }
        set { (self as NSWindow).title = newValue ?? "" }
    }
}

/// The system's dialog for choosing where to save a file.
///
/// The panel's settings are stored here; the dialog itself is the platform's
/// (Panels/FileDialogs.swift).
@preconcurrency @MainActor open class NSSavePanel: NSPanel, _NSSavePanelTitle {
    /// The panel's delegate. It shares one slot with `NSWindow.delegate`, as
    /// on macOS, where the same property is redeclared with this type.
    open var delegate: (any NSOpenSavePanelDelegate)? {
        get { _delegateSlot as? NSOpenSavePanelDelegate }
        set { _delegateSlot = newValue }
    }

    public var _url: URL?
    public var _isExpanded = false

    /// The chosen location, once the user confirmed the panel.
    open var url: URL? { _url }

    open var directoryURL: URL?
    open var allowedContentTypes: [UTType] = []
    open var allowsOtherFileTypes: Bool = false
    open var accessoryView: NSView?
    open var canCreateDirectories: Bool = true
    open var canSelectHiddenExtension: Bool = false
    open var isExtensionHidden: Bool = false
    open var treatsFilePackagesAsDirectories: Bool = false
    open var showsHiddenFiles: Bool = false
    open var showsTagField: Bool = true
    open var tagNames: [String]?

    /// The confirm button's title: "Save" for a save panel and "Open" for an
    /// open panel until it is set.
    open var prompt: String! {
        get { _prompt ?? (self is NSOpenPanel ? "Open" : "Save") }
        set { _prompt = newValue }
    }

    private var _prompt: String?
    open var message: String! = ""
    open var nameFieldLabel: String! = "Save As:"
    open var nameFieldStringValue: String = ""

    /// Whether the panel shows its file browser, not only the name field.
    /// Windows' file dialogs always show it.
    open var isExpanded: Bool { _isExpanded }

    /// Has the panel's browser show changed visibility settings. The
    /// platform's dialog has no columns to validate, so there is nothing to do.
    open func validateVisibleColumns() {}

    /// Confirms the panel as its OK button does. A dialog that has not been
    /// shown yet cannot be confirmed: the platform's dialog has a chosen
    /// location only once the user chose one.
    open func ok(_ sender: Any?) {
        guard _dialogIsPending || _dialogIsRunning else { return }
        unimplemented("confirming a file dialog from code: the platform's dialog has no call for it")
    }

    /// Cancels the panel as its Cancel button does. A dialog about to be
    /// shown is not shown, and its completion handler gets `.cancel`. One on
    /// screen cannot be closed: the platform's dialog has no call for it.
    /// With no dialog there is nothing to cancel (AppKit orders the panel
    /// out, and it is never on screen itself here).
    open func cancel(_ sender: Any?) { _cancelDialog() }

    /// Runs the panel as an application-modal dialog. Returns `.OK` or `.cancel`.
    @discardableResult
    open func runModal() -> NSApplication.ModalResponse { _runDialog(parent: nil) }

    /// Shows the panel as a window of its own and calls `handler` when the
    /// user confirms or cancels. The platform's dialog is modal, so it is
    /// shown on the next turn of the loop and this returns at once, as
    /// AppKit's does.
    open func begin(completionHandler handler: @escaping (NSApplication.ModalResponse) -> Void) {
        _beginDialog(handler)
    }

    @discardableResult
    open func begin() async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            begin { continuation.resume(returning: $0) }
        }
    }

    /// Shows the panel as a sheet on `window`.
    open func beginSheetModal(for window: NSWindow, completionHandler handler: @escaping (NSApplication.ModalResponse) -> Void) {
        window.beginSheet(self) { handler($0) }
    }

    @discardableResult
    open func beginSheetModal(for window: NSWindow) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
    }

    // MARK: The platform's dialog (Panels/FileDialogs.swift)

    /// The completion handler of a dialog that `begin` scheduled and that
    /// has not been shown yet.
    var _pendingCompletion: ((NSApplication.ModalResponse) -> Void)?
    var _dialogIsPending: Bool { _pendingCompletion != nil }
    /// While the platform's dialog is on screen.
    var _dialogIsRunning = false
    /// Whether this panel has said which of its accessory view it cannot show.
    var _reportedUnshownAccessory = false

    /// The panel's own window is never shown: the platform's dialog stands
    /// in for it.
    open override var isVisible: Bool { _dialogIsRunning }
}

/// The system's dialog for choosing files or folders to open.
@preconcurrency @MainActor open class NSOpenPanel: NSSavePanel {
    public var _urls: [URL] = []

    /// The chosen files and folders, once the user confirmed the panel.
    open var urls: [URL] { _urls }

    open override var url: URL? { _urls.first }

    open var canChooseFiles: Bool = true
    open var canChooseDirectories: Bool = false
    open var allowsMultipleSelection: Bool = false
    open var resolvesAliases: Bool = true
    open var canDownloadUbiquitousContents: Bool = true
    open var canResolveUbiquitousConflicts: Bool = false
    open var isAccessoryViewDisclosed: Bool = false
}

/// Is told about, and can constrain, what the user does in an open or save
/// panel.
///
/// Every requirement is optional in Apple's protocol and has a default here:
/// every URL is enabled and valid, and a typed file name is used as it is.
@preconcurrency @MainActor public protocol NSOpenSavePanelDelegate: NSObjectProtocol {
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool
    func panel(_ sender: Any, validate url: URL) throws
    func panel(_ sender: Any, didChangeToDirectoryURL url: URL?)
    func panel(_ sender: Any, userEnteredFilename filename: String, confirmed okFlag: Bool) -> String?
    func panel(_ sender: Any, willExpand expanding: Bool)
    func panelSelectionDidChange(_ sender: Any?)
}

extension NSOpenSavePanelDelegate {
    public func panel(_ sender: Any, shouldEnable url: URL) -> Bool { true }
    public func panel(_ sender: Any, validate url: URL) throws {}
    public func panel(_ sender: Any, didChangeToDirectoryURL url: URL?) {}
    public func panel(_ sender: Any, userEnteredFilename filename: String, confirmed okFlag: Bool) -> String? { filename }
    public func panel(_ sender: Any, willExpand expanding: Bool) {}
    public func panelSelectionDidChange(_ sender: Any?) {}
}

/// The shared panel for choosing a colour.
///
/// The platform's colour picker stands in for the panel's window, which is
/// never shown itself (Panels/ColorPanel.swift).
@preconcurrency @MainActor open class NSColorPanel: NSPanel {
    public enum Mode: Int, Sendable {
        case none = -1
        case gray = 0
        case RGB = 1
        case CMYK = 2
        case HSB = 3
        case customPalette = 4
        case colorList = 5
        case wheel = 6
        case crayon = 7
    }

    public nonisolated static let colorDidChangeNotification = NSNotification.Name("NSColorPanelColorDidChangeNotification")

    private static var _shared: NSColorPanel?

    /// The application's colour panel, created on first use.
    open class var shared: NSColorPanel {
        if let existing = _shared { return existing }
        let panel = NSColorPanel(contentRect: .zero, styleMask: [.titled, .closable, .resizable, .utilityWindow],
                                 backing: .buffered, defer: true)
        _shared = panel
        return panel
    }

    open class var sharedColorPanelExists: Bool { _shared != nil }

    /// Forgets the shared panel. For tests that replace the platform.
    static func _resetShared() { _shared = nil }

    /// The colour the panel shows. Setting it posts the colour-changed
    /// notification, as AppKit documents, and sends no action: only the
    /// user's choice does.
    open var color: NSColor = .white {
        didSet {
            guard !color.isEqual(oldValue) else { return }
            if !_isApplyingUserColor { _showPlatformPanelIfVisible() }
            NotificationCenter.default.post(name: NSColorPanel.colorDidChangeNotification, object: self)
        }
    }

    open var showsAlpha: Bool = false {
        didSet { if showsAlpha != oldValue { _showPlatformPanelIfVisible() } }
    }

    open var isContinuous: Bool = true
    open var mode: Mode = .wheel
    open var accessoryView: NSView?

    /// The opacity the panel shows; 1 when it does not show alpha.
    open var alpha: CGFloat { showsAlpha ? color.alphaComponent : 1 }

    weak var _target: AnyObject?
    var _action: Selector?
    /// While the platform's picker is shown.
    var _isPickerShown = false
    var _isApplyingUserColor = false

    open func setTarget(_ target: Any?) { _target = target as AnyObject? }
    open func setAction(_ selector: Selector?) { _action = selector }

    open override var isVisible: Bool { _isPickerShown }
    open override func makeKeyAndOrderFront(_ sender: Any?) { _showPlatformPanel() }
    open override func orderFront(_ sender: Any?) { _showPlatformPanel() }
    open override func orderFrontRegardless() { _showPlatformPanel() }
    open override func orderOut(_ sender: Any?) { _hidePlatformPanel() }

    open override func close() {
        _announce(NSWindow.willCloseNotification) { $0.windowWillClose($1) }
        _hidePlatformPanel()
    }
}
