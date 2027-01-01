import ShimSupport

/// Namespace for accessibility roles, notifications and functions.
public enum NSAccessibility {
    /// The kind of interface element an accessibility object is.
    public struct Role: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let application = Role(rawValue: "AXApplication")
        public static let window = Role(rawValue: "AXWindow")
        public static let sheet = Role(rawValue: "AXSheet")
        public static let group = Role(rawValue: "AXGroup")
        public static let button = Role(rawValue: "AXButton")
        public static let radioButton = Role(rawValue: "AXRadioButton")
        public static let radioGroup = Role(rawValue: "AXRadioGroup")
        public static let incrementor = Role(rawValue: "AXIncrementor")
        public static let checkBox = Role(rawValue: "AXCheckBox")
        public static let popUpButton = Role(rawValue: "AXPopUpButton")
        public static let menuButton = Role(rawValue: "AXMenuButton")
        public static let slider = Role(rawValue: "AXSlider")
        public static let textField = Role(rawValue: "AXTextField")
        public static let textArea = Role(rawValue: "AXTextArea")
        public static let staticText = Role(rawValue: "AXStaticText")
        public static let image = Role(rawValue: "AXImage")
        public static let scrollArea = Role(rawValue: "AXScrollArea")
        public static let scrollBar = Role(rawValue: "AXScrollBar")
        public static let splitGroup = Role(rawValue: "AXSplitGroup")
        public static let splitter = Role(rawValue: "AXSplitter")
        public static let list = Role(rawValue: "AXList")
        public static let table = Role(rawValue: "AXTable")
        public static let outline = Role(rawValue: "AXOutline")
        public static let row = Role(rawValue: "AXRow")
        public static let column = Role(rawValue: "AXColumn")
        public static let cell = Role(rawValue: "AXCell")
        public static let toolbar = Role(rawValue: "AXToolbar")
        public static let menu = Role(rawValue: "AXMenu")
        public static let menuItem = Role(rawValue: "AXMenuItem")
        public static let menuBar = Role(rawValue: "AXMenuBar")
        public static let colorWell = Role(rawValue: "AXColorWell")
        public static let link = Role(rawValue: "AXLink")
        public static let progressIndicator = Role(rawValue: "AXProgressIndicator")
        public static let disclosureTriangle = Role(rawValue: "AXDisclosureTriangle")
        public static let handle = Role(rawValue: "AXHandle")
        public static let popover = Role(rawValue: "AXPopover")
        public static let layoutArea = Role(rawValue: "AXLayoutArea")
        public static let layoutItem = Role(rawValue: "AXLayoutItem")
        public static let unknown = Role(rawValue: "AXUnknown")
    }

    /// A refinement of a role.
    public struct Subrole: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let closeButton = Subrole(rawValue: "AXCloseButton")
        public static let minimizeButton = Subrole(rawValue: "AXMinimizeButton")
        public static let zoomButton = Subrole(rawValue: "AXZoomButton")
        public static let standardWindow = Subrole(rawValue: "AXStandardWindow")
        public static let dialog = Subrole(rawValue: "AXDialog")
        public static let floatingWindow = Subrole(rawValue: "AXFloatingWindow")
        public static let searchField = Subrole(rawValue: "AXSearchField")
        public static let secureTextField = Subrole(rawValue: "AXSecureTextField")
        public static let toggle = Subrole(rawValue: "AXToggle")
        public static let `switch` = Subrole(rawValue: "AXSwitch")
        public static let unknown = Subrole(rawValue: "AXUnknown")
    }

    /// An event announced to assistive applications.
    public struct Notification: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let valueChanged = Notification(rawValue: "AXValueChanged")
        public static let titleChanged = Notification(rawValue: "AXTitleChanged")
        public static let focusedUIElementChanged = Notification(rawValue: "AXFocusedUIElementChanged")
        public static let selectedChildrenChanged = Notification(rawValue: "AXSelectedChildrenChanged")
        public static let layoutChanged = Notification(rawValue: "AXLayoutChanged")
        public static let announcementRequested = Notification(rawValue: "AXAnnouncementRequested")
        public static let created = Notification(rawValue: "AXCreated")
        public static let uiElementDestroyed = Notification(rawValue: "AXUIElementDestroyed")
        public static let moved = Notification(rawValue: "AXMoved")
        public static let resized = Notification(rawValue: "AXResized")
    }

    /// Tells assistive applications that something about `element` changed.
    public static func post(element: Any, notification: Notification) { unimplemented() }
}

extension NSAccessibility.Role {
    /// What assistive technology calls an element of the role, refined by
    /// a subrole: "text" for static text, "close button" for a button that
    /// closes a window. Nil for a role it has no name for.
    public func description(with subrole: NSAccessibility.Subrole?) -> String? {
        switch (self, subrole) {
        case (.button, .closeButton?): return "close button"
        case (.button, .minimizeButton?): return "minimize button"
        case (.button, .zoomButton?): return "zoom button"
        case (.button, .toggle?): return "toggle button"
        case (.checkBox, .switch?): return "switch"
        case (.window, .standardWindow?): return "standard window"
        case (.window, .dialog?): return "dialog"
        case (.window, .floatingWindow?): return "floating window"
        case (.textField, .searchField?): return "search text field"
        case (.textField, .secureTextField?): return "secure text field"
        default: break
        }
        let names: [NSAccessibility.Role: String] = [
            .application: "application", .window: "window", .sheet: "sheet", .group: "group", .button: "button",
            .radioButton: "radio button", .radioGroup: "radio group", .incrementor: "stepper",
            .checkBox: "checkbox", .popUpButton: "pop up button", .menuButton: "menu button",
            .slider: "slider", .textField: "text field", .textArea: "text entry area", .staticText: "text",
            .image: "image", .scrollArea: "scroll area", .scrollBar: "scroll bar", .splitGroup: "split group",
            .splitter: "splitter", .list: "list", .table: "table", .outline: "outline", .row: "row", .column: "column",
            .cell: "cell", .toolbar: "toolbar", .menu: "menu", .menuItem: "menu item", .menuBar: "menu bar",
            .colorWell: "color well", .link: "link", .progressIndicator: "progress indicator",
            .disclosureTriangle: "disclosure triangle", .handle: "handle", .popover: "popover",
            .layoutArea: "layout area", .layoutItem: "layout item", .unknown: "unknown",
        ]
        return names[self]
    }
}

/// What an interface element tells assistive applications about itself, and
/// the actions they can ask it to perform.
///
/// This is the subset of Apple's protocol that the module's classes implement.
@preconcurrency @MainActor public protocol NSAccessibilityProtocol: NSObjectProtocol {
    func isAccessibilityElement() -> Bool
    func setAccessibilityElement(_ accessibilityElement: Bool)
    func accessibilityRole() -> NSAccessibility.Role?
    func setAccessibilityRole(_ accessibilityRole: NSAccessibility.Role?)
    func accessibilitySubrole() -> NSAccessibility.Subrole?
    func setAccessibilitySubrole(_ accessibilitySubrole: NSAccessibility.Subrole?)
    func accessibilityRoleDescription() -> String?
    func setAccessibilityRoleDescription(_ accessibilityRoleDescription: String?)
    func accessibilityLabel() -> String?
    func setAccessibilityLabel(_ accessibilityLabel: String?)
    func accessibilityTitle() -> String?
    func setAccessibilityTitle(_ accessibilityTitle: String?)
    func accessibilityValue() -> Any?
    func setAccessibilityValue(_ accessibilityValue: Any?)
    func accessibilitySelectedText() -> String?
    func setAccessibilitySelectedText(_ accessibilitySelectedText: String?)
    func accessibilitySelectedTextRange() -> NSRange
    func setAccessibilitySelectedTextRange(_ accessibilitySelectedTextRange: NSRange)
    func accessibilityHelp() -> String?
    func setAccessibilityHelp(_ accessibilityHelp: String?)
    func accessibilityIdentifier() -> String
    func setAccessibilityIdentifier(_ accessibilityIdentifier: String?)
    func isAccessibilityEnabled() -> Bool
    func setAccessibilityEnabled(_ accessibilityEnabled: Bool)
    func isAccessibilityFocused() -> Bool
    func setAccessibilityFocused(_ accessibilityFocused: Bool)
    func isAccessibilitySelected() -> Bool
    func setAccessibilitySelected(_ accessibilitySelected: Bool)
    func isAccessibilityHidden() -> Bool
    func setAccessibilityHidden(_ accessibilityHidden: Bool)
    func accessibilityFrame() -> NSRect
    func setAccessibilityFrame(_ accessibilityFrame: NSRect)
    func accessibilityParent() -> Any?
    func setAccessibilityParent(_ accessibilityParent: Any?)
    func accessibilityChildren() -> [Any]?
    func setAccessibilityChildren(_ accessibilityChildren: [Any]?)
    func accessibilityPerformPress() -> Bool
    func accessibilityPerformCancel() -> Bool
    func accessibilityPerformConfirm() -> Bool
    func accessibilityPerformIncrement() -> Bool
    func accessibilityPerformDecrement() -> Bool
    func accessibilityPerformShowMenu() -> Bool
    func accessibilityPerformPick() -> Bool
}

/// The accessibility values a class stores when they are set explicitly.
struct _NSAccessibilityStore {
    var isElement = false
    var role: NSAccessibility.Role?
    var subrole: NSAccessibility.Subrole?
    var roleDescription: String?
    var label: String?
    var title: String?
    var value: Any?
    var selectedText: String?
    var selectedTextRange = NSRange(location: 0, length: 0)
    var help: String?
    var identifier: String?
    var isEnabled = true
    var isFocused: Bool?
    var isSelected = false
    var isHidden: Bool?
    var frame: NSRect?
    weak var parent: AnyObject?
    var children: [Any]?
}

/// An accessibility object that is not a view: a part of a custom-drawn view
/// that assistive applications should treat as an element of its own.
@preconcurrency @MainActor open class NSAccessibilityElement: NSObject, NSAccessibilityProtocol {
    public override init() {
        _accessibility.isElement = true
        super.init()
        _NSRegisterStandardActions()
    }

    /// Creates an element with a role, a frame in screen coordinates, a label
    /// and a parent.
    open class func element(withRole role: NSAccessibility.Role, frame: NSRect, label: String?, parent: Any?) -> Any {
        let element = NSAccessibilityElement()
        element.setAccessibilityRole(role)
        element.setAccessibilityFrame(frame)
        element.setAccessibilityLabel(label)
        element.setAccessibilityParent(parent)
        return element
    }

    var _accessibility = _NSAccessibilityStore()

    /// The element's frame in its parent's coordinates.
    open var accessibilityFrameInParentSpace: NSRect = .zero

    open func isAccessibilityElement() -> Bool { _accessibility.isElement }
    open func setAccessibilityElement(_ accessibilityElement: Bool) { _accessibility.isElement = accessibilityElement }
    open func accessibilityRole() -> NSAccessibility.Role? { _accessibility.role }
    open func setAccessibilityRole(_ accessibilityRole: NSAccessibility.Role?) { _accessibility.role = accessibilityRole }
    open func accessibilitySubrole() -> NSAccessibility.Subrole? { _accessibility.subrole }
    open func setAccessibilitySubrole(_ accessibilitySubrole: NSAccessibility.Subrole?) { _accessibility.subrole = accessibilitySubrole }
    open func accessibilityRoleDescription() -> String? { _accessibility.roleDescription }
    open func setAccessibilityRoleDescription(_ accessibilityRoleDescription: String?) { _accessibility.roleDescription = accessibilityRoleDescription }
    open func accessibilityLabel() -> String? { _accessibility.label }
    open func setAccessibilityLabel(_ accessibilityLabel: String?) { _accessibility.label = accessibilityLabel }
    open func accessibilityTitle() -> String? { _accessibility.title }
    open func setAccessibilityTitle(_ accessibilityTitle: String?) { _accessibility.title = accessibilityTitle }
    open func accessibilityValue() -> Any? { _accessibility.value }
    open func setAccessibilityValue(_ accessibilityValue: Any?) { _accessibility.value = accessibilityValue }
    open func accessibilitySelectedText() -> String? { _accessibility.selectedText }
    open func setAccessibilitySelectedText(_ accessibilitySelectedText: String?) { _accessibility.selectedText = accessibilitySelectedText }
    open func accessibilitySelectedTextRange() -> NSRange { _accessibility.selectedTextRange }
    open func setAccessibilitySelectedTextRange(_ accessibilitySelectedTextRange: NSRange) { _accessibility.selectedTextRange = accessibilitySelectedTextRange }
    open func accessibilityHelp() -> String? { _accessibility.help }
    open func setAccessibilityHelp(_ accessibilityHelp: String?) { _accessibility.help = accessibilityHelp }
    open func accessibilityIdentifier() -> String { _accessibility.identifier ?? "" }
    open func setAccessibilityIdentifier(_ accessibilityIdentifier: String?) { _accessibility.identifier = accessibilityIdentifier }
    open func isAccessibilityEnabled() -> Bool { _accessibility.isEnabled }
    open func setAccessibilityEnabled(_ accessibilityEnabled: Bool) { _accessibility.isEnabled = accessibilityEnabled }
    open func isAccessibilityFocused() -> Bool { _accessibility.isFocused ?? false }
    open func setAccessibilityFocused(_ accessibilityFocused: Bool) { _accessibility.isFocused = accessibilityFocused }
    open func isAccessibilitySelected() -> Bool { _accessibility.isSelected }
    open func setAccessibilitySelected(_ accessibilitySelected: Bool) { _accessibility.isSelected = accessibilitySelected }
    open func isAccessibilityHidden() -> Bool { _accessibility.isHidden ?? false }
    open func setAccessibilityHidden(_ accessibilityHidden: Bool) { _accessibility.isHidden = accessibilityHidden }
    open func accessibilityFrame() -> NSRect { _accessibility.frame ?? .zero }
    open func setAccessibilityFrame(_ accessibilityFrame: NSRect) { _accessibility.frame = accessibilityFrame }
    open func accessibilityParent() -> Any? { _accessibility.parent }
    open func setAccessibilityParent(_ accessibilityParent: Any?) { _accessibility.parent = accessibilityParent as AnyObject? }
    open func accessibilityChildren() -> [Any]? { _accessibility.children }
    open func setAccessibilityChildren(_ accessibilityChildren: [Any]?) { _accessibility.children = accessibilityChildren }
    open func accessibilityPerformPress() -> Bool { false }
    open func accessibilityPerformCancel() -> Bool { false }
    open func accessibilityPerformConfirm() -> Bool { false }
    open func accessibilityPerformIncrement() -> Bool { false }
    open func accessibilityPerformDecrement() -> Bool { false }
    open func accessibilityPerformShowMenu() -> Bool { false }
    open func accessibilityPerformPick() -> Bool { false }
}
