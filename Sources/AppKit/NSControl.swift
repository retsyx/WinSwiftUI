import ShimSupport

/// Holds the display settings a control shares with its cell.
///
/// AppKit controls draw through cells. Mac code still reaches a few settings
/// through `control.cell`, so the cell exists as the store for them.
@preconcurrency @MainActor open class NSCell: NSObject {
    public override init() { super.init() }

    public init(textCell string: String) {
        stringValue = string
        super.init()
    }

    open weak var controlView: NSView?
    open var stringValue: String = ""
    open var title: String = ""
    open var font: NSFont?
    open var alignment: NSTextAlignment = .natural
    open var lineBreakMode: NSLineBreakMode = .byWordWrapping
    open var usesSingleLineMode: Bool = false
    open var wraps: Bool = true
    open var isScrollable: Bool = false
    open var truncatesLastVisibleLine: Bool = false
    open var isEditable: Bool = false
    open var isSelectable: Bool = false
    open var isEnabled: Bool = true
    open var isBordered: Bool = false
    open var isBezeled: Bool = false
    open var isHighlighted: Bool = false
    open var state: NSControl.StateValue = .off
    open var tag: Int = 0
    open var representedObject: Any?
    open var controlSize: NSControl.ControlSize = .regular
    open var image: NSImage?
}

/// A cell that sends an action to a target.
@preconcurrency @MainActor open class NSActionCell: NSCell {
    open weak var target: AnyObject?
    open var action: Selector?
}

/// The cell of a text field.
@preconcurrency @MainActor open class NSTextFieldCell: NSActionCell {
    open var placeholderString: String?
    open var drawsBackground: Bool = false
    open var backgroundColor: NSColor?
    open var textColor: NSColor?
}

/// The cell of a button.
@preconcurrency @MainActor open class NSButtonCell: NSActionCell {}

/// The cell of an image view.
@preconcurrency @MainActor open class NSImageCell: NSCell {}

/// A view that the user operates and that reports it by sending an action
/// message to a target.
@preconcurrency @MainActor open class NSControl: NSView {
    // MARK: Types

    public struct StateValue: RawRepresentable, Hashable, Sendable {
        public var rawValue: Int
        public init(_ rawValue: Int) { self.rawValue = rawValue }
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let mixed = StateValue(-1)
        public static let off = StateValue(0)
        public static let on = StateValue(1)
    }

    public enum ControlSize: UInt, Sendable {
        case regular = 0
        case small = 1
        case mini = 2
        case large = 3
    }

    public enum ImagePosition: UInt, Sendable {
        case noImage = 0
        case imageOnly = 1
        case imageLeft = 2
        case imageRight = 3
        case imageBelow = 4
        case imageAbove = 5
        case imageOverlaps = 6
        case imageLeading = 7
        case imageTrailing = 8
    }

    public nonisolated static let textDidBeginEditingNotification = NSNotification.Name("NSControlTextDidBeginEditingNotification")
    public nonisolated static let textDidEndEditingNotification = NSNotification.Name("NSControlTextDidEndEditingNotification")
    public nonisolated static let textDidChangeNotification = NSNotification.Name("NSControlTextDidChangeNotification")

    // MARK: Target and action

    open weak var target: AnyObject?
    open var action: Selector?

    private var _tag = 0

    /// Controls can be tagged; a plain view's tag is fixed.
    open override var tag: Int {
        get { _tag }
        set { _tag = newValue }
    }

    open var isEnabled: Bool = true {
        didSet { if isEnabled != oldValue { needsDisplay = true } }
    }

    open var isHighlighted: Bool = false
    open var isContinuous: Bool = false
    open var controlSize: ControlSize = .regular
    open var refusesFirstResponder: Bool = false
    open var ignoresMultiClick: Bool = false

    /// Sends `action` to `target`, or along the responder chain when the
    /// target is nil. Returns whether an object received it.
    @discardableResult
    open func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        guard let action else { return false }
        return NSApplication.shared.sendAction(action, to: target, from: self)
    }

    /// Sets which mouse events make the control send its action. Returns the
    /// previous mask.
    @discardableResult
    open func sendAction(on mask: NSEvent.EventTypeMask) -> Int { unimplemented() }

    /// Does what a click on the control does.
    open func performClick(_ sender: Any?) {
        guard isEnabled else { return }
        sendAction(action, to: target)
    }

    // MARK: Value

    /// The cell that holds the settings the control shares with it.
    open var cell: NSCell?

    open var objectValue: Any?

    open var stringValue: String {
        get {
            switch objectValue {
            case let string as String: return string
            case let value?: return "\(value)"
            case nil: return ""
            }
        }
        set { objectValue = newValue }
    }

    open var attributedStringValue: NSAttributedString {
        get { objectValue as? NSAttributedString ?? NSAttributedString(string: stringValue) }
        set { objectValue = newValue }
    }

    open var integerValue: Int {
        get { (objectValue as? NSNumber)?.intValue ?? Int(stringValue) ?? 0 }
        set { objectValue = NSNumber(value: newValue) }
    }

    open var intValue: Int32 {
        get { Int32(truncatingIfNeeded: integerValue) }
        set { integerValue = Int(newValue) }
    }

    open var doubleValue: Double {
        get { (objectValue as? NSNumber)?.doubleValue ?? Double(stringValue) ?? 0 }
        set { objectValue = NSNumber(value: newValue) }
    }

    open var floatValue: Float {
        get { Float(doubleValue) }
        set { doubleValue = Double(newValue) }
    }

    open func takeStringValueFrom(_ sender: Any?) {
        if let control = sender as? NSControl { stringValue = control.stringValue }
    }

    open func takeIntegerValueFrom(_ sender: Any?) {
        if let control = sender as? NSControl { integerValue = control.integerValue }
    }

    open func takeDoubleValueFrom(_ sender: Any?) {
        if let control = sender as? NSControl { doubleValue = control.doubleValue }
    }

    open func takeObjectValueFrom(_ sender: Any?) {
        if let control = sender as? NSControl { objectValue = control.objectValue }
    }

    // MARK: Text

    open var font: NSFont?
    open var alignment: NSTextAlignment = .natural
    open var baseWritingDirection: NSWritingDirection = .natural
    open var formatter: Formatter?
    open var allowsExpansionToolTips: Bool = false

    open var lineBreakMode: NSLineBreakMode {
        get { cell?.lineBreakMode ?? _lineBreakMode }
        set {
            _lineBreakMode = newValue
            cell?.lineBreakMode = newValue
        }
    }

    open var usesSingleLineMode: Bool {
        get { cell?.usesSingleLineMode ?? _usesSingleLineMode }
        set {
            _usesSingleLineMode = newValue
            cell?.usesSingleLineMode = newValue
        }
    }

    private var _lineBreakMode: NSLineBreakMode = .byWordWrapping
    private var _usesSingleLineMode = false

    /// The field editor while the control's text is being edited, else nil.
    open func currentEditor() -> NSText? { nil }

    open func abortEditing() -> Bool { false }
    open func validateEditing() {}

    open func edit(withFrame rect: NSRect, editor textObj: NSText, delegate: Any?, event: NSEvent) { unimplemented() }
    open func select(withFrame rect: NSRect, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) { unimplemented() }
    open func endEditing(_ textObj: NSText) { unimplemented() }

    open func sizeToFit() { unimplemented() }
    open func sizeThatFits(_ size: NSSize) -> NSSize { unimplemented() }
}

/// Receives a control's text-editing notifications and commands.
///
/// Every requirement is optional in Apple's protocol and has a default here.
/// `control(_:textView:doCommandBy:)` returns false by default, which tells
/// the field editor to handle the command itself.
@preconcurrency @MainActor public protocol NSControlTextEditingDelegate: NSObjectProtocol {
    func controlTextDidBeginEditing(_ obj: Notification)
    func controlTextDidEndEditing(_ obj: Notification)
    func controlTextDidChange(_ obj: Notification)
    func control(_ control: NSControl, textShouldBeginEditing fieldEditor: NSText) -> Bool
    func control(_ control: NSControl, textShouldEndEditing fieldEditor: NSText) -> Bool
    func control(_ control: NSControl, didFailToFormatString string: String, errorDescription error: String?) -> Bool
    func control(_ control: NSControl, didFailToValidatePartialString string: String, errorDescription error: String?)
    func control(_ control: NSControl, isValidObject obj: Any?) -> Bool
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool
    func control(_ control: NSControl, textView: NSTextView, completions words: [String], forPartialWordRange charRange: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String]
}

extension NSControlTextEditingDelegate {
    public func controlTextDidBeginEditing(_ obj: Notification) {}
    public func controlTextDidEndEditing(_ obj: Notification) {}
    public func controlTextDidChange(_ obj: Notification) {}
    public func control(_ control: NSControl, textShouldBeginEditing fieldEditor: NSText) -> Bool { true }
    public func control(_ control: NSControl, textShouldEndEditing fieldEditor: NSText) -> Bool { true }
    public func control(_ control: NSControl, didFailToFormatString string: String, errorDescription error: String?) -> Bool { false }
    public func control(_ control: NSControl, didFailToValidatePartialString string: String, errorDescription error: String?) {}
    public func control(_ control: NSControl, isValidObject obj: Any?) -> Bool { true }
    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool { false }
    public func control(_ control: NSControl, textView: NSTextView, completions words: [String], forPartialWordRange charRange: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String] { words }
}

/// A push button, checkbox or radio button.
@preconcurrency @MainActor open class NSButton: NSControl, NSUserInterfaceValidations {
    public enum ButtonType: UInt, Sendable {
        case momentaryLight = 0
        case pushOnPushOff = 1
        case toggle = 2
        case `switch` = 3
        case radio = 4
        case momentaryChange = 5
        case onOff = 6
        case momentaryPushIn = 7
        case accelerator = 8
        case multiLevelAccelerator = 9
    }

    public enum BezelStyle: UInt, Sendable {
        case automatic = 0
        case push = 1
        case flexiblePush = 2
        case disclosure = 5
        case circular = 7
        case helpButton = 9
        case smallSquare = 10
        case toolbar = 11
        case accessoryBarAction = 12
        case accessoryBar = 13
        case pushDisclosure = 14
        case badge = 15
    }

    /// A push button.
    public convenience init(title: String, target: Any?, action: Selector?) {
        self.init(frame: .zero)
        self.title = title
        self.target = target as AnyObject?
        self.action = action
        cell = NSButtonCell()
    }

    public convenience init(image: NSImage, target: Any?, action: Selector?) {
        self.init(frame: .zero)
        self.image = image
        self.target = target as AnyObject?
        self.action = action
        imagePosition = .imageOnly
        cell = NSButtonCell()
    }

    public convenience init(title: String, image: NSImage, target: Any?, action: Selector?) {
        self.init(title: title, target: target, action: action)
        self.image = image
        imagePosition = .imageLeading
    }

    /// A checkbox.
    public convenience init(checkboxWithTitle title: String, target: Any?, action: Selector?) {
        self.init(title: title, target: target, action: action)
        setButtonType(.switch)
    }

    /// A radio button.
    public convenience init(radioButtonWithTitle title: String, target: Any?, action: Selector?) {
        self.init(title: title, target: target, action: action)
        setButtonType(.radio)
    }

    open var title: String = "" {
        didSet { needsDisplay = true }
    }

    open var alternateTitle: String = ""
    open var attributedTitle: NSAttributedString {
        get { _attributedTitle ?? NSAttributedString(string: title) }
        set {
            _attributedTitle = newValue
            title = newValue.string
        }
    }

    private var _attributedTitle: NSAttributedString?

    open var image: NSImage?
    open var alternateImage: NSImage?
    open var imagePosition: NSControl.ImagePosition = .noImage
    open var imageScaling: NSImageScaling = .scaleProportionallyDown
    open var imageHugsTitle: Bool = false
    open var bezelStyle: BezelStyle = .automatic
    open var bezelColor: NSColor?
    open var contentTintColor: NSColor?
    open var isBordered: Bool = true
    open var isTransparent: Bool = false
    open var showsBorderOnlyWhileMouseInside: Bool = false
    open var hasDestructiveAction: Bool = false
    open var allowsMixedState: Bool = false
    open var keyEquivalent: String = ""
    open var keyEquivalentModifierMask: NSEvent.ModifierFlags = []
    open var sound: NSSound?

    public private(set) var _buttonType: ButtonType = .momentaryPushIn

    open func setButtonType(_ type: ButtonType) { _buttonType = type }

    open var state: NSControl.StateValue = .off {
        didSet {
            if state == .mixed, !allowsMixedState { state = .on }
            if state != oldValue { needsDisplay = true }
        }
    }

    /// Advances the state as a click does: off, on, and mixed if allowed.
    open func setNextState() {
        switch state {
        case .off: state = .on
        case .on: state = allowsMixedState ? .mixed : .off
        default: state = .off
        }
    }

    /// Does what a click does: a checkbox, radio button or toggle changes
    /// state, and every button sends its action.
    open override func performClick(_ sender: Any?) {
        guard isEnabled else { return }
        switch _buttonType {
        case .switch, .toggle, .pushOnPushOff, .onOff: setNextState()
        case .radio: state = .on
        default: break
        }
        sendAction(action, to: target)
    }

    open func highlight(_ flag: Bool) { isHighlighted = flag }

    open func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool { true }
}

/// A view that displays or edits a line or a few lines of text.
@preconcurrency @MainActor open class NSTextField: NSControl {
    public enum BezelStyle: UInt, Sendable {
        case squareBezel = 0
        case roundedBezel = 1
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cell = NSTextFieldCell()
    }

    public required init?(coder: NSCoder) { unimplemented() }

    /// An editable text field with initial contents.
    public convenience init(string stringValue: String) {
        self.init(frame: .zero)
        self.stringValue = stringValue
    }

    /// A label: not editable, not selectable, no bezel and no background.
    public convenience init(labelWithString stringValue: String) {
        self.init(frame: .zero)
        self.stringValue = stringValue
        isEditable = false
        isSelectable = false
        isBezeled = false
        isBordered = false
        drawsBackground = false
        lineBreakMode = .byClipping
    }

    /// A label that wraps and whose text can be selected.
    public convenience init(wrappingLabelWithString stringValue: String) {
        self.init(labelWithString: stringValue)
        isSelectable = true
        lineBreakMode = .byWordWrapping
    }

    public convenience init(labelWithAttributedString attributedStringValue: NSAttributedString) {
        self.init(labelWithString: attributedStringValue.string)
        self.attributedStringValue = attributedStringValue
    }

    open weak var delegate: (any NSTextFieldDelegate)?
    open var placeholderString: String?
    open var placeholderAttributedString: NSAttributedString?
    open var textColor: NSColor? = .controlTextColor
    open var backgroundColor: NSColor? = .textBackgroundColor
    open var drawsBackground: Bool = true
    open var isBordered: Bool = false
    open var isBezeled: Bool = true
    open var bezelStyle: BezelStyle = .squareBezel
    open var isEditable: Bool = true
    open var isSelectable: Bool = true
    open var allowsEditingTextAttributes: Bool = false
    open var importsGraphics: Bool = false
    open var preferredMaxLayoutWidth: CGFloat = 0
    open var maximumNumberOfLines: Int = 0
    open var allowsDefaultTighteningForTruncation: Bool = false
    open var isAutomaticTextCompletionEnabled: Bool = true

    open override var acceptsFirstResponder: Bool { isEditable || isSelectable }

    /// Begins editing and selects all of the field's text.
    open func selectText(_ sender: Any?) { unimplemented() }

    open func textShouldBeginEditing(_ textObject: NSText) -> Bool {
        delegate?.control(self, textShouldBeginEditing: textObject) ?? true
    }

    open func textShouldEndEditing(_ textObject: NSText) -> Bool {
        delegate?.control(self, textShouldEndEditing: textObject) ?? true
    }

    open func textDidBeginEditing(_ notification: Notification) {
        _relay(NSControl.textDidBeginEditingNotification, from: notification) { $0.controlTextDidBeginEditing($1) }
    }

    open func textDidEndEditing(_ notification: Notification) {
        _relay(NSControl.textDidEndEditingNotification, from: notification) { $0.controlTextDidEndEditing($1) }
    }

    open func textDidChange(_ notification: Notification) {
        _relay(NSControl.textDidChangeNotification, from: notification) { $0.controlTextDidChange($1) }
    }

    /// Reposts a field editor's notification as the control's own, with the
    /// editor in the user info, and tells the delegate.
    private func _relay(_ name: NSNotification.Name, from notification: Notification, _ tellDelegate: (any NSTextFieldDelegate, Notification) -> Void) {
        var userInfo: [AnyHashable: Any] = [:]
        if let editor = notification.object { userInfo["NSFieldEditor"] = editor }
        let relayed = Notification(name: name, object: self, userInfo: userInfo)
        if let delegate { tellDelegate(delegate, relayed) }
        NotificationCenter.default.post(relayed)
    }
}

/// The delegate of a text field.
@preconcurrency @MainActor public protocol NSTextFieldDelegate: NSControlTextEditingDelegate {}

/// A view that displays an image.
@preconcurrency @MainActor open class NSImageView: NSControl {
    public enum FrameStyle: UInt, Sendable {
        case none = 0
        case photo = 1
        case grayBezel = 2
        case groove = 3
        case button = 4
    }

    public convenience init(image: NSImage) {
        self.init(frame: .zero)
        self.image = image
    }

    open var image: NSImage? {
        didSet {
            if image !== oldValue {
                invalidateIntrinsicContentSize()
                needsDisplay = true
            }
        }
    }

    open var imageScaling: NSImageScaling = .scaleProportionallyDown
    open var imageAlignment: NSImageAlignment = .alignCenter
    open var imageFrameStyle: FrameStyle = .none
    open var isEditable: Bool = false
    open var animates: Bool = true
    open var allowsCutCopyPaste: Bool = true
    open var contentTintColor: NSColor?

    open override var intrinsicContentSize: NSSize {
        image?.size ?? NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }
}

/// A control that shows a colour and opens the colour panel to change it.
@preconcurrency @MainActor open class NSColorWell: NSControl {
    public enum Style: Int, Sendable {
        case `default` = 0
        case minimal = 1
        case expanded = 2
    }

    public convenience init(style: Style) {
        self.init(frame: .zero)
        colorWellStyle = style
    }

    open var color: NSColor = .black {
        didSet { needsDisplay = true }
    }

    open var colorWellStyle: Style = .default
    open var supportsAlpha: Bool = true
    open var isBordered: Bool = true
    open var image: NSImage?
    open weak var pulldownTarget: AnyObject?
    open var pulldownAction: Selector?

    public private(set) var _isActive = false

    /// Whether the well is the one the colour panel edits.
    open var isActive: Bool { _isActive }

    /// Connects the well to the colour panel and shows the panel. An exclusive
    /// activation deactivates every other well.
    open func activate(_ exclusive: Bool) { unimplemented() }

    /// Disconnects the well from the colour panel.
    open func deactivate() {
        guard _isActive else { return }
        unimplemented()
    }

    open func takeColorFrom(_ sender: Any?) {
        if let well = sender as? NSColorWell {
            color = well.color
        } else if let panel = sender as? NSColorPanel {
            color = panel.color
        }
    }

    open func drawWell(inside insideRect: NSRect) { unimplemented() }
}
