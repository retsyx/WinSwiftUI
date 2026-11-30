import ShimSupport
import WSUUniformTypeIdentifiers

/// A modal message with buttons, shown as a window or as a sheet.
///
/// The alert's text and buttons are stored here; showing it is the platform's.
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
    /// so on; the tag holds that value.
    @discardableResult
    open func addButton(withTitle title: String) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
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
    /// it is shown.
    public private(set) lazy var suppressionButton: NSButton? = NSButton(
        checkboxWithTitle: "Do not show this message again", target: nil, action: nil)

    /// The panel that shows the alert.
    public private(set) lazy var window: NSWindow = NSPanel(
        contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)

    open func layout() { unimplemented() }

    /// Runs the alert as an application-modal dialog and returns the button
    /// the user chose.
    @discardableResult
    open func runModal() -> NSApplication.ModalResponse { unimplemented() }

    /// Shows the alert as a sheet on `sheetWindow` and calls `handler` with
    /// the button the user chose.
    open func beginSheetModal(for sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        unimplemented()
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

/// The system's dialog for choosing where to save a file.
///
/// The panel's settings are stored here; the dialog itself is the platform's.
@preconcurrency @MainActor open class NSSavePanel: NSPanel {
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
    open var prompt: String! = "Save"
    open var message: String! = ""
    open var nameFieldLabel: String! = "Save As:"
    open var nameFieldStringValue: String = ""

    /// Whether the panel shows its file browser, not only the name field.
    open var isExpanded: Bool { _isExpanded }

    open func validateVisibleColumns() { unimplemented() }
    open func ok(_ sender: Any?) { unimplemented() }
    open func cancel(_ sender: Any?) { unimplemented() }

    /// Runs the panel as an application-modal dialog. Returns `.OK` or `.cancel`.
    @discardableResult
    open func runModal() -> NSApplication.ModalResponse { unimplemented() }

    /// Shows the panel as a window of its own and calls `handler` when the
    /// user confirms or cancels.
    open func begin(completionHandler handler: @escaping (NSApplication.ModalResponse) -> Void) { unimplemented() }

    @discardableResult
    open func begin() async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            begin { continuation.resume(returning: $0) }
        }
    }

    /// Shows the panel as a sheet on `window`.
    open func beginSheetModal(for window: NSWindow, completionHandler handler: @escaping (NSApplication.ModalResponse) -> Void) {
        unimplemented()
    }

    @discardableResult
    open func beginSheetModal(for window: NSWindow) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
    }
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

    /// The colour the panel shows. Setting it tells the target.
    open var color: NSColor = .white {
        didSet {
            guard !color.isEqual(oldValue) else { return }
            if let action = _action { NSApplication.shared.sendAction(action, to: _target, from: self) }
            NotificationCenter.default.post(name: NSColorPanel.colorDidChangeNotification, object: self)
        }
    }

    open var showsAlpha: Bool = false
    open var isContinuous: Bool = true
    open var mode: Mode = .wheel
    open var accessoryView: NSView?

    /// The opacity the panel shows; 1 when it does not show alpha.
    open var alpha: CGFloat { showsAlpha ? color.alphaComponent : 1 }

    private weak var _target: AnyObject?
    private var _action: Selector?

    open func setTarget(_ target: Any?) { _target = target as AnyObject? }
    open func setAction(_ selector: Selector?) { _action = selector }
}
