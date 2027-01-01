import ShimSupport
import WSUPlatform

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

    /// Does what a click on the cell's control does.
    open func performClick(_ sender: Any?) { (controlView as? NSControl)?.performClick(sender) }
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

/// The cell of a button. What it says is its button's; a cell without a
/// button keeps what it is given, and gives it to the button it is set on.
@preconcurrency @MainActor open class NSButtonCell: NSActionCell {
    private var _button: NSButton? { controlView as? NSButton }

    open override var title: String {
        get { _button?.title ?? super.title }
        set { if let _button { _button.title = newValue } else { super.title = newValue } }
    }

    open override var image: NSImage? {
        get { _button.map(\.image) ?? super.image }
        set { if let _button { _button.image = newValue } else { super.image = newValue } }
    }

    open override var state: NSControl.StateValue {
        get { _button?.state ?? super.state }
        set { if let _button { _button.state = newValue } else { super.state = newValue } }
    }

    open override var isEnabled: Bool {
        get { _button?.isEnabled ?? super.isEnabled }
        set { if let _button { _button.isEnabled = newValue } else { super.isEnabled = newValue } }
    }

    private var _keyEquivalent = ""
    private var _keyEquivalentModifierMask: NSEvent.ModifierFlags = []

    open var keyEquivalent: String {
        get { _button?.keyEquivalent ?? _keyEquivalent }
        set { if let _button { _button.keyEquivalent = newValue } else { _keyEquivalent = newValue } }
    }

    open var keyEquivalentModifierMask: NSEvent.ModifierFlags {
        get { _button?.keyEquivalentModifierMask ?? _keyEquivalentModifierMask }
        set {
            if let _button { _button.keyEquivalentModifierMask = newValue } else { _keyEquivalentModifierMask = newValue }
        }
    }

    /// The cell becomes `button`'s, which takes what the cell was given.
    func _attach(to button: NSButton) {
        guard _button !== button else { return }
        let title = title, image = image, key = keyEquivalent, mask = keyEquivalentModifierMask
        controlView = button
        if !title.isEmpty { button.title = title }
        if let image { button.image = image }
        if !key.isEmpty {
            button.keyEquivalent = key
            button.keyEquivalentModifierMask = mask
        }
    }
}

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
        didSet {
            guard isEnabled != oldValue else { return }
            needsDisplay = true
            _shownElement?.isEnabled = isEnabled
        }
    }

    open var isHighlighted: Bool = false
    open var isContinuous: Bool = false
    open var controlSize: ControlSize = .regular {
        didSet { if controlSize != oldValue { _controlContentDidChange() } }
    }
    open var refusesFirstResponder: Bool = false
    open var ignoresMultiClick: Bool = false

    // MARK: The platform element

    /// What shows the control while it is in a window: a platform control
    /// or field, or a text element for a label. Nil out of a window, and
    /// for a control that draws itself.
    var _shownElement: (any PlatformElement)?

    /// Makes the element that shows the control. The base class shows
    /// nothing of its own: a control that is not one of AppKit's draws
    /// itself in `draw(_:)`.
    func _makeShownElement() -> (any PlatformElement)? { nil }

    /// Pushes the control's state to an element that shows it: the shown
    /// element, or one made only to measure. Subclasses add their state.
    func _pushState(to element: any PlatformElement) {
        if element.isEnabled != isEnabled { element.isEnabled = isEnabled }
        if let control = element as? any PlatformControl {
            let size = _NSControlMapping.controlSize(controlSize)
            if control.controlSize != size { control.controlSize = size }
        }
    }

    /// Gives the shown element the handlers that report the user's
    /// actions. Subclasses add theirs.
    func _installHandlers(on element: any PlatformElement) {
        if element is any PlatformControl { _installFocusFeedback(on: element) }
    }

    /// Something the control shows changed: the element shows it, and the
    /// control's size may have changed with it.
    func _controlContentDidChange() {
        if let element = _shownElement { _pushState(to: element) }
        invalidateIntrinsicContentSize()
    }

    override func _elementDidAttach() {
        super._elementDidAttach()
        _showElement()
    }

    override func _elementWillDetach() {
        _releaseShownElement()
        super._elementWillDetach()
    }

    override var _focusElement: (any PlatformElement)? { _shownElement ?? _element }

    private func _showElement() {
        guard _element != nil, _shownElement == nil, let element = _makeShownElement() else { return }
        _shownElement = element
        _pushState(to: element)
        _installHandlers(on: element)
        _hostedElement = element
    }

    private func _releaseShownElement() {
        guard let element = _shownElement else { return }
        element.input = InputHandlers()
        if let control = element as? any PlatformControl { control.handlers = ControlHandlers() }
        _shownElement = nil
        if _hostedElement === element { _hostedElement = nil }
    }

    /// The kind of element that shows the control changed (a button's type,
    /// a text field that became or stopped being a label): a new element
    /// replaces the old, and takes the keyboard focus if the old had it.
    func _shownElementKindChanged() {
        invalidateIntrinsicContentSize()
        guard let old = _shownElement else { return }
        let hadFocus = _firstResponderIsShown(by: old)
        _releaseShownElement()
        _showElement()
        if hadFocus { window?._syncPlatformFocus() }
    }

    /// The size the platform measures the control at for a proposal, where
    /// an infinite dimension is unconstrained: by its shown element, or by
    /// one made for the measurement. Nil for a control that shows no
    /// platform control.
    func _measuredSize(_ proposed: CGSize) -> CGSize? {
        if let control = _shownElement as? any PlatformControl { return control.measure(proposed) }
        guard _shownElement == nil, let control = _makeShownElement() as? any PlatformControl else { return nil }
        _pushState(to: control)
        return control.measure(proposed)
    }

    /// The platform's measurement of the control with nothing proposed.
    open override var intrinsicContentSize: NSSize {
        guard let size = _measuredSize(CGSize(width: CGFloat.infinity, height: CGFloat.infinity)) else {
            return super.intrinsicContentSize
        }
        return NSSize(width: size.width, height: size.height)
    }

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
    open var cell: NSCell? {
        didSet {
            guard cell !== oldValue else { return }
            if oldValue?.controlView === self { oldValue?.controlView = nil }
            cell?.controlView = self
        }
    }

    open var objectValue: Any?

    open var stringValue: String {
        get {
            switch objectValue {
            case let string as String: return string
            case let attributed as NSAttributedString: return attributed.string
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

    open var font: NSFont? {
        didSet { if font !== oldValue { _controlContentDidChange() } }
    }

    open var alignment: NSTextAlignment = .natural {
        didSet { if alignment != oldValue { _controlContentDidChange() } }
    }
    open var baseWritingDirection: NSWritingDirection = .natural
    open var formatter: Formatter?
    open var allowsExpansionToolTips: Bool = false

    open var lineBreakMode: NSLineBreakMode {
        get { cell?.lineBreakMode ?? _lineBreakMode }
        set {
            _lineBreakMode = newValue
            cell?.lineBreakMode = newValue
            _controlContentDidChange()
        }
    }

    open var usesSingleLineMode: Bool {
        get { cell?.usesSingleLineMode ?? _usesSingleLineMode }
        set {
            _usesSingleLineMode = newValue
            cell?.usesSingleLineMode = newValue
            _controlContentDidChange()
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

    /// Makes the control the size that fits its content.
    open func sizeToFit() {
        setFrameSize(sizeThatFits(.zero))
    }

    /// The size the platform measures the control at within `size`, where a
    /// dimension of zero or less is unconstrained. A control that shows no
    /// platform control has no content to measure, and its size fits.
    open func sizeThatFits(_ size: NSSize) -> NSSize {
        let proposed = CGSize(width: size.width > 0 ? size.width : .infinity, height: size.height > 0 ? size.height : .infinity)
        guard let measured = _measuredSize(proposed) else { return frame.size }
        return NSSize(width: measured.width, height: measured.height)
    }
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
        _show(title: title)
        self.target = target as AnyObject?
        self.action = action
    }

    public convenience init(image: NSImage, target: Any?, action: Selector?) {
        self.init(frame: .zero)
        _show(image: image)
        self.target = target as AnyObject?
        self.action = action
        _place(image: .imageOnly)
    }

    // A convenience initialiser that set its class's own stored properties
    // would pass a subclass's overrides, and the observers, by. Set from a
    // method, as in the other controls too, they are called, as they are on
    // a Mac: a pop-up button's title is an item of its menu.
    private func _show(title: String) { self.title = title }
    private func _show(image: NSImage) { self.image = image }
    private func _place(image position: NSControl.ImagePosition) { imagePosition = position }

    /// Every button has a cell.
    open override var cell: NSCell? {
        get {
            if super.cell == nil { super.cell = NSButtonCell() }
            return super.cell
        }
        set {
            (newValue as? NSButtonCell)?._attach(to: self)
            super.cell = newValue
        }
    }

    public convenience init(title: String, image: NSImage, target: Any?, action: Selector?) {
        self.init(title: title, target: target, action: action)
        _show(image: image)
        _place(image: .imageLeading)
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
        didSet {
            needsDisplay = true
            if title != oldValue { _controlContentDidChange() }
        }
    }

    /// Shown instead of the title while a toggle-type button is on.
    open var alternateTitle: String = "" {
        didSet { if alternateTitle != oldValue { _controlContentDidChange() } }
    }

    open var attributedTitle: NSAttributedString {
        get { _attributedTitle ?? NSAttributedString(string: title) }
        set {
            _attributedTitle = newValue
            title = newValue.string
        }
    }

    private var _attributedTitle: NSAttributedString?

    open var image: NSImage? {
        didSet { if image !== oldValue { _controlContentDidChange() } }
    }

    /// Shown instead of the image while a toggle-type button is on.
    open var alternateImage: NSImage? {
        didSet { if alternateImage !== oldValue { _controlContentDidChange() } }
    }

    open var imagePosition: NSControl.ImagePosition = .noImage {
        didSet { if imagePosition != oldValue { _controlContentDidChange() } }
    }

    open var imageScaling: NSImageScaling = .scaleProportionallyDown
    open var imageHugsTitle: Bool = false
    /// Every bezel style is the platform's button; see `_prominence`.
    open var bezelStyle: BezelStyle = .automatic
    /// The platform's buttons take no tint; the colours are kept.
    open var bezelColor: NSColor?
    open var contentTintColor: NSColor?
    open var isBordered: Bool = true {
        didSet { if isBordered != oldValue { _controlContentDidChange() } }
    }

    open var isTransparent: Bool = false
    open var showsBorderOnlyWhileMouseInside: Bool = false
    open var hasDestructiveAction: Bool = false {
        didSet { if hasDestructiveAction != oldValue { _controlContentDidChange() } }
    }

    /// Whether the button has a third, mixed state, which a check box shows
    /// as such. A button that does not takes `.mixed` as on.
    open var allowsMixedState: Bool = false {
        didSet { if allowsMixedState != oldValue, let element = _shownElement { _pushState(to: element) } }
    }

    open var keyEquivalent: String = "" {
        didSet { if keyEquivalent != oldValue { _controlContentDidChange() } }
    }

    open var keyEquivalentModifierMask: NSEvent.ModifierFlags = []
    open var sound: NSSound?

    public private(set) var _buttonType: ButtonType = .momentaryPushIn

    open func setButtonType(_ type: ButtonType) {
        let oldKind = _platformKind
        _buttonType = type
        if _platformKind != oldKind { _shownElementKindChanged() } else { _controlContentDidChange() }
    }

    open var state: NSControl.StateValue = .off {
        didSet {
            if state == .mixed, !allowsMixedState { state = .on }
            if state != oldValue {
                needsDisplay = true
                if let element = _shownElement { _pushState(to: element) }
            }
        }
    }

    /// A button's value is its state, as a number.
    open override var objectValue: Any? {
        get { NSNumber(value: state.rawValue) }
        set {
            let raw = (newValue as? NSNumber)?.intValue ?? (newValue as? String).flatMap { Int($0) } ?? 0
            state = NSControl.StateValue(raw)
        }
    }

    /// Advances the state as a click does. Apple's order is on, off, mixed,
    /// on: a button that allows the mixed state goes from off to mixed.
    open func setNextState() {
        switch state {
        case .on: state = .off
        case .off: state = allowsMixedState ? .mixed : .on
        default: state = .on
        }
    }

    /// Does what a click does: a checkbox, radio button or toggle changes
    /// state, and every button sends its action.
    open override func performClick(_ sender: Any?) {
        guard isEnabled else { return }
        _advanceStateForClick()
        sendAction(action, to: target)
    }

    open func highlight(_ flag: Bool) { isHighlighted = flag }

    open func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool { true }

    // MARK: Showing the button

    /// A check box is the platform's check box, a radio button its radio
    /// button, and a button that stays on until clicked again (push on push
    /// off, on-off, toggle) its toggle button, which stays pressed while on.
    /// Every other type is its button.
    var _platformKind: ControlKind {
        switch _buttonType {
        case .switch: return .checkBox
        case .radio: return .radioButton
        case .pushOnPushOff, .onOff, .toggle: return .toggleButton
        default: return .button
        }
    }

    /// How the platform's button stands out: not at all without a border,
    /// in the accent colour as a window's default button (the one whose key
    /// equivalent is Return), in red with a destructive action. Bezel styles
    /// make no difference: the platform has one button.
    var _prominence: ControlProminence {
        if !isBordered { return .borderless }
        if keyEquivalent == "\r" { return .prominent }
        if hasDestructiveAction { return .destructive }
        return .standard
    }

    /// Whether the button's state is shown, as a check box's, a radio
    /// button's or a toggle button's.
    var _showsState: Bool { [.checkBox, .radioButton, .toggleButton].contains(_platformKind) }

    /// The state as the platform shows it: a check box shows a mixed state
    /// as -1, as AppKit numbers it; a radio button and a toggle button,
    /// which have no third state, show it as on.
    var _shownValue: Double {
        switch state {
        case .off: return 0
        case .mixed: return _platformKind == .checkBox ? -1 : 1
        default: return 1
        }
    }

    /// A toggle-type button shows its alternate title and image while on,
    /// where it has them.
    var _showsAlternate: Bool { _buttonType == .toggle && state != .off }

    override func _makeShownElement() -> (any PlatformElement)? {
        Platform.current.makeControl(_platformKind)
    }

    /// The title, the image where the image position shows one, and the
    /// state (see `_shownValue`).
    override func _pushState(to element: any PlatformElement) {
        super._pushState(to: element)
        guard let control = element as? any PlatformControl else { return }
        let title = _showsAlternate && !alternateTitle.isEmpty ? alternateTitle : self.title
        let shownTitle = imagePosition == .imageOnly ? "" : title
        if control.title != shownTitle { control.title = shownTitle }
        let image = _showsAlternate ? alternateImage ?? self.image : self.image
        let shownImage = imagePosition == .noImage ? nil : image?._platformImage()
        if control.image !== shownImage { control.image = shownImage }
        if control.prominence != _prominence { control.prominence = _prominence }
        if _showsState {
            let value = _shownValue
            if control.value != value { control.value = value }
        }
    }

    override func _installHandlers(on element: any PlatformElement) {
        super._installHandlers(on: element)
        guard let control = element as? any PlatformControl else { return }
        control.handlers.activated = { [weak self] in self?._userClicked() }
        control.handlers.valueChanged = { [weak self] _ in self?._userClicked() }
    }

    /// The user clicked the button: its state advances, the platform is
    /// shown the state that gives (a check box the user clicks into the
    /// mixed state, a radio button clicked while on), and then the action
    /// is sent.
    func _userClicked() {
        guard isEnabled else { return }
        _advanceStateForClick()
        if let element = _shownElement { _pushState(to: element) }
        sendAction(action, to: target)
    }

    func _advanceStateForClick() {
        switch _buttonType {
        case .switch, .toggle, .pushOnPushOff, .onOff:
            setNextState()
        case .radio:
            state = .on
            // Radio buttons with the same superview and action are a group:
            // turning one on turns the others off.
            for case let sibling as NSButton in superview?.subviews ?? []
            where sibling !== self && sibling._buttonType == .radio && sibling.action == action {
                sibling.state = .off
            }
        default:
            break
        }
    }

    /// Every enabled button takes the keyboard focus on Windows, as with
    /// full keyboard access on a Mac, unless it refuses to.
    open override var acceptsFirstResponder: Bool { isEnabled && !refusesFirstResponder }

    /// A button whose key equivalent the key is clicks. Return is a
    /// window's default button and Escape its cancel button. An upper-case
    /// key equivalent implies Shift.
    open override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if _matchesKeyEquivalent(event) {
            performClick(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func _matchesKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, !keyEquivalent.isEmpty, isEnabled, window != nil, !isHiddenOrHasHiddenAncestor,
              let characters = event.charactersIgnoringModifiers else { return false }
        let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        var required = keyEquivalentModifierMask.intersection(relevant)
        if keyEquivalent.lowercased() != keyEquivalent { required.insert(.shift) }
        return characters.lowercased() == keyEquivalent.lowercased() && event.modifierFlags.intersection(relevant) == required
    }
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
        _becomeLabel()
    }

    /// A label that wraps and whose text can be selected.
    public convenience init(wrappingLabelWithString stringValue: String) {
        self.init(labelWithString: stringValue)
        _becomeWrappingLabel()
    }

    public convenience init(labelWithAttributedString attributedStringValue: NSAttributedString) {
        self.init(labelWithString: attributedStringValue.string)
        self.attributedStringValue = attributedStringValue
    }

    // In methods, so that a subclass's overrides are called (see `NSButton`).

    private func _becomeLabel() {
        isEditable = false
        isSelectable = false
        isBezeled = false
        isBordered = false
        drawsBackground = false
        lineBreakMode = .byClipping
    }

    private func _becomeWrappingLabel() {
        isSelectable = true
        lineBreakMode = .byWordWrapping
    }

    open weak var delegate: (any NSTextFieldDelegate)?
    open var placeholderString: String? {
        didSet { _controlContentDidChange() }
    }

    open var placeholderAttributedString: NSAttributedString? {
        didSet { _controlContentDidChange() }
    }

    open var textColor: NSColor? = .controlTextColor {
        didSet { if textColor !== oldValue { _controlContentDidChange() } }
    }

    /// A bezeled field's background is the platform's; a field without a
    /// bezel, or a label, draws this one behind its text.
    open var backgroundColor: NSColor? = .textBackgroundColor {
        didSet { if backgroundColor !== oldValue { needsDisplay = true } }
    }

    open var drawsBackground: Bool = true {
        didSet { if drawsBackground != oldValue { needsDisplay = true } }
    }

    open override func draw(_ dirtyRect: NSRect) {
        guard drawsBackground, !isBezeled, let backgroundColor else { return }
        backgroundColor.setFill()
        NSBezierPath.fill(bounds)
    }

    /// The value with the field's font and colour where it has none of its
    /// own. A field shows the font and colour of an attributed value's
    /// start; a label shows all of its attributes.
    open override var attributedStringValue: NSAttributedString {
        get {
            if let attributed = objectValue as? NSAttributedString { return attributed }
            var attributes: [NSAttributedString.Key: Any] = [.font: _shownFont]
            if let textColor { attributes[.foregroundColor] = textColor }
            return NSAttributedString(string: stringValue, attributes: attributes)
        }
        set { objectValue = newValue }
    }
    open var isBordered: Bool = false {
        didSet { if isBordered != oldValue { _controlContentDidChange() } }
    }

    open var isBezeled: Bool = true {
        didSet { if isBezeled != oldValue { _appearanceDidChange(wasLabel: !isEditable && !oldValue) } }
    }

    open var bezelStyle: BezelStyle = .squareBezel
    open var isEditable: Bool = true {
        didSet { if isEditable != oldValue { _appearanceDidChange(wasLabel: !oldValue && !isBezeled) } }
    }

    open var isSelectable: Bool = true {
        didSet { if isSelectable != oldValue { _controlContentDidChange() } }
    }

    open var allowsEditingTextAttributes: Bool = false
    open var importsGraphics: Bool = false
    open var preferredMaxLayoutWidth: CGFloat = 0 {
        didSet { if preferredMaxLayoutWidth != oldValue { invalidateIntrinsicContentSize() } }
    }

    open var maximumNumberOfLines: Int = 0 {
        didSet { if maximumNumberOfLines != oldValue { _controlContentDidChange() } }
    }

    open var allowsDefaultTighteningForTruncation: Bool = false
    open var isAutomaticTextCompletionEnabled: Bool = true

    open override var acceptsFirstResponder: Bool {
        isEnabled && !refusesFirstResponder && (isEditable || isSelectable)
    }

    /// The value, which the field shows. Set while the field is being
    /// edited, it replaces the text being edited.
    open override var objectValue: Any? {
        didSet {
            if !_takingValueFromEditor { _fieldEditor?._controlTextChanged(stringValue) }
            _controlContentDidChange()
        }
    }

    // MARK: Showing the field

    /// A label (not editable, without a bezel) is a text element; any other
    /// text field is the platform's field.
    var _isLabel: Bool { !isEditable && !isBezeled }

    var _fieldKind: ControlKind { .textField }

    /// The platform field that shows the field, while it is in a window.
    var _field: (any PlatformField)? { _shownElement as? any PlatformField }

    /// The font the text is shown in: the field's, or the system font for
    /// its control size.
    var _shownFont: NSFont { font ?? _NSControlMapping.defaultFont(for: controlSize) }

    private func _appearanceDidChange(wasLabel: Bool) {
        if wasLabel != _isLabel { _shownElementKindChanged() } else { _controlContentDidChange() }
    }

    override func _makeShownElement() -> (any PlatformElement)? {
        _isLabel ? Platform.current.makeText() : Platform.current.makeField(_fieldKind)
    }

    /// A label shows its value with its font, colour, alignment and line
    /// breaking. A field shows its text and placeholder, and its font and
    /// colour when either was set (otherwise the platform's own); it is
    /// plain, with no bezel or background of the platform's, when it has
    /// neither bezel nor border.
    override func _pushState(to element: any PlatformElement) {
        super._pushState(to: element)
        // The system's colours are those of the field's own appearance, as
        // when a view draws: a label in a dark view of a light application
        // shows the dark appearance's text colour.
        effectiveAppearance.performAsCurrentDrawingAppearance { _pushText(to: element) }
    }

    /// The colours a label or a field was shown in were those of the
    /// appearance it had.
    override func _effectiveAppearanceDidChange() {
        super._effectiveAppearanceDidChange()
        if let element = _shownElement { _pushState(to: element) }
    }

    private func _pushText(to element: any PlatformElement) {
        if let label = element as? any PlatformTextElement {
            let layout = _labelLayout(coloured: true)
            label.setText(layout.runs, options: layout.options)
            if label.isSelectable != isSelectable { label.isSelectable = isSelectable }
        } else if let field = element as? any PlatformField {
            if field.text != stringValue { field.text = stringValue }
            let placeholder = placeholderString ?? placeholderAttributedString?.string ?? ""
            if field.placeholder != placeholder { field.placeholder = placeholder }
            let start = (objectValue as? NSAttributedString).flatMap { $0.length > 0 ? $0.attributes(at: 0, effectiveRange: nil) : nil }
            let shownFont = start?[.font] as? NSFont ?? font
            let shownColor = start?[.foregroundColor] as? NSColor ?? textColor
            if shownFont != nil || shownColor !== NSColor.controlTextColor {
                field.setFont((shownFont ?? _shownFont)._platformFont, color: (shownColor ?? .controlTextColor)._platformColor)
            }
            if field.isEditable != isEditable { field.isEditable = isEditable }
            let plain = !isBezeled && !isBordered
            if field.isPlain != plain { field.isPlain = plain }
            let alignment = _NSControlMapping.alignment(self.alignment)
            if field.alignment != alignment { field.alignment = alignment }
        }
    }

    /// What the field is shown on, which a table's cell view says: on the
    /// emphasized background of a selected row, a label whose colour is one
    /// of the system's text colours shows in the colour for text on
    /// selected content, as AppKit's text cell does.
    var _backgroundStyle: NSView.BackgroundStyle = .normal {
        didSet {
            guard _backgroundStyle != oldValue, let element = _shownElement else { return }
            _pushState(to: element)
        }
    }

    /// The label's text as the platform lays it out. An attributed value
    /// keeps its attributes; a plain one takes the field's font and colour.
    /// Measuring needs no colour, which is then left out, not resolved.
    func _labelLayout(coloured: Bool) -> _NSTextLayout {
        let text: NSMutableAttributedString
        if let attributed = objectValue as? NSAttributedString {
            text = NSMutableAttributedString(attributedString: attributed)
        } else {
            let color = textColor ?? NSColor.labelColor
            text = NSMutableAttributedString(string: stringValue, attributes: [
                .font: _shownFont, .foregroundColor: _backgroundStyle == .emphasized ? color._onEmphasizedBackground : color,
            ])
        }
        if !coloured { text.removeAttribute(.foregroundColor, range: NSRange(location: 0, length: text.length)) }
        var layout = _NSTextLayout(text)
        layout.options.alignment = _NSControlMapping.alignment(alignment)
        layout.options.truncation = _NSControlMapping.truncation(lineBreakMode)
        layout.options.lineLimit = _lineLimit
        return layout
    }

    /// One line in single-line mode or when the text does not wrap;
    /// otherwise the maximum number of lines, if there is one.
    var _lineLimit: Int? {
        if usesSingleLineMode { return 1 }
        switch lineBreakMode {
        case .byWordWrapping, .byCharWrapping: return maximumNumberOfLines > 0 ? maximumNumberOfLines : nil
        case .byClipping, .byTruncatingHead, .byTruncatingTail, .byTruncatingMiddle:
            return maximumNumberOfLines > 1 ? maximumNumberOfLines : 1
        }
    }

    private func _measureLabel(width: CGFloat, height: CGFloat) -> NSSize {
        let layout = _labelLayout(coloured: false)
        let size = Platform.current.measureText(layout.runs, options: layout.options, proposed: CGSize(width: width, height: height))
        return NSSize(width: size.width, height: size.height)
    }

    /// A label's text measured by the platform, wrapped at the preferred
    /// maximum width if it has one. An editable field has no width of its
    /// own, and the platform's height.
    open override var intrinsicContentSize: NSSize {
        if _isLabel {
            let wraps = _lineLimit != 1 && preferredMaxLayoutWidth > 0
            return _measureLabel(width: wraps ? preferredMaxLayoutWidth : .infinity, height: .infinity)
        }
        let measured = _measuredSize(CGSize(width: CGFloat.infinity, height: CGFloat.infinity))
        return NSSize(width: NSView.noIntrinsicMetric, height: measured?.height ?? NSView.noIntrinsicMetric)
    }

    open override func sizeThatFits(_ size: NSSize) -> NSSize {
        guard _isLabel else { return super.sizeThatFits(size) }
        return _measureLabel(width: size.width > 0 ? size.width : .infinity, height: size.height > 0 ? size.height : .infinity)
    }

    // MARK: Editing

    /// The text view that edits the field's text while the field is first
    /// responder. AppKit shares one per window; here each field has its own,
    /// made when it is first needed.
    var _fieldEditor: _NSFieldEditor?

    /// Set while the field takes its value from its field editor, so that
    /// the value is not given back to the editor.
    var _takingValueFromEditor = false

    func _ensureFieldEditor() -> _NSFieldEditor {
        if let editor = _fieldEditor { return editor }
        let editor = _NSFieldEditor(control: self)
        _fieldEditor = editor
        return editor
    }

    /// The field editor's text is the field's value.
    func _takeValueFromEditor(_ text: String) {
        guard stringValue != text || !(objectValue is String) else { return }
        _takingValueFromEditor = true
        objectValue = text
        _takingValueFromEditor = false
    }

    /// The field editor, while the field is being edited.
    open override func currentEditor() -> NSText? {
        guard let editor = _fieldEditor, window?.firstResponder === editor else { return nil }
        return editor
    }

    /// An editable or selectable field that becomes first responder passes
    /// the role to its field editor, as AppKit's does, which then holds the
    /// field's text. It selects all of it, unless the user focused the
    /// field, whose selection is the one the click made.
    open override func becomeFirstResponder() -> Bool {
        guard let window, let field = _field else { return super.becomeFirstResponder() }
        let editor = _ensureFieldEditor()
        editor._beginSession(with: field, selectingAll: !NSView._focusArrivesFromPlatform)
        if editor.superview !== self { addSubview(editor) }
        editor.frame = bounds
        window.makeFirstResponder(editor)
        return true
    }

    /// Makes the field first responder and selects all of its text. Out of
    /// a window, it does nothing, as in AppKit.
    open func selectText(_ sender: Any?) {
        guard let window, acceptsFirstResponder else { return }
        if let editor = _fieldEditor, window.firstResponder === editor {
            editor.selectAll(nil)
        } else {
            window.makeFirstResponder(self)
        }
    }

    override func _installHandlers(on element: any PlatformElement) {
        super._installHandlers(on: element)
        guard let field = element as? any PlatformField else { return }
        field.handlers.editingChanged = { [weak self] began in self?._ensureFieldEditor()._userEditingChanged(began) }
        field.handlers.textChanged = { [weak self] text in self?._ensureFieldEditor()._userChangedText(text) }
        field.handlers.selectionChanged = { [weak self] range in self?._fieldEditor?._userSelected(range) }
        field.handlers.command = { [weak self] key in self?._ensureFieldEditor()._platformCommand(key) ?? false }
        field.handlers.activated = { [weak self] in self?._userPressedReturn() }
    }

    /// The user pressed Return and the field let it end the editing: the
    /// end is announced, then the action sent.
    func _userPressedReturn() {
        _fieldEditor?._endSession(movement: _NSTextMovement.return)
        sendAction(action, to: target)
    }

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
    /// editor in the user info and how the editing ended, if it says, and
    /// tells the delegate.
    private func _relay(_ name: NSNotification.Name, from notification: Notification, _ tellDelegate: (any NSTextFieldDelegate, Notification) -> Void) {
        var userInfo: [AnyHashable: Any] = [:]
        if let editor = notification.object { userInfo["NSFieldEditor"] = editor }
        if let movement = notification.userInfo?[_NSTextMovement.key] { userInfo[_NSTextMovement.key] = movement }
        let relayed = Notification(name: name, object: self, userInfo: userInfo)
        if let delegate { tellDelegate(delegate, relayed) }
        NotificationCenter.default.post(relayed)
    }
}

/// A text field whose text is not shown: the platform's password field.
@preconcurrency @MainActor open class NSSecureTextField: NSTextField {
    override var _fieldKind: ControlKind { .secureField }
    /// A secure field is never shown as a label, which would show its text.
    override var _isLabel: Bool { false }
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
        _show(image)
    }

    // A method, so that a subclass's override is called (see `NSButton`).
    private func _show(_ image: NSImage) { self.image = image }

    open var image: NSImage? {
        didSet {
            if image !== oldValue {
                invalidateIntrinsicContentSize()
                needsDisplay = true
            }
        }
    }

    open var imageScaling: NSImageScaling = .scaleProportionallyDown {
        didSet { if imageScaling != oldValue { needsDisplay = true } }
    }

    open var imageAlignment: NSImageAlignment = .alignCenter {
        didSet { if imageAlignment != oldValue { needsDisplay = true } }
    }

    /// The platform draws no frames around images; the style is kept.
    open var imageFrameStyle: FrameStyle = .none
    open var isEditable: Bool = false
    open var animates: Bool = true
    open var allowsCutCopyPaste: Bool = true
    open var contentTintColor: NSColor?

    open override var intrinsicContentSize: NSSize {
        image?.size ?? NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    /// Draws the image, scaled and placed as the view says. It is drawn
    /// rather than shown by a platform element so that clicks on it reach
    /// the view, as an image view's subclasses expect.
    open override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        image.draw(in: _imageRect(for: image.size))
    }

    /// Where an image of a size goes in the view.
    func _imageRect(for size: NSSize) -> NSRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        var drawn = size
        switch imageScaling {
        case .scaleAxesIndependently:
            return bounds
        case .scaleNone:
            break
        case .scaleProportionallyDown:
            let scale = min(1, bounds.width / size.width, bounds.height / size.height)
            drawn = NSSize(width: size.width * scale, height: size.height * scale)
        case .scaleProportionallyUpOrDown:
            let scale = min(bounds.width / size.width, bounds.height / size.height)
            drawn = NSSize(width: size.width * scale, height: size.height * scale)
        }
        let x: CGFloat
        switch imageAlignment {
        case .alignLeft, .alignTopLeft, .alignBottomLeft: x = bounds.minX
        case .alignRight, .alignTopRight, .alignBottomRight: x = bounds.maxX - drawn.width
        case .alignCenter, .alignTop, .alignBottom: x = bounds.midX - drawn.width / 2
        }
        let y: CGFloat
        switch imageAlignment {
        case .alignTop, .alignTopLeft, .alignTopRight: y = isFlipped ? bounds.minY : bounds.maxY - drawn.height
        case .alignBottom, .alignBottomLeft, .alignBottomRight: y = isFlipped ? bounds.maxY - drawn.height : bounds.minY
        case .alignCenter, .alignLeft, .alignRight: y = bounds.midY - drawn.height / 2
        }
        return NSRect(x: x, y: y, width: drawn.width, height: drawn.height)
    }
}

/// A control that displays a color value and lets the user change that
/// color value.
///
/// The well draws itself, as a view does: no platform control shows it, so
/// that its clicks reach the view and a subclass's overrides of
/// `activate(_:)` and `deactivate()` run, as they do on a Mac. A bordered
/// well is a bezel with the colour inside it, the bezel's border in the
/// accent colour while the well is active (Apple: "the color well
/// highlights that border while it's active"); a borderless well is the
/// colour alone. The bezel's look is this layer's own. Every style is drawn
/// the same way.
///
/// A click, a press released inside the well, on a bordered well of the
/// default style activates it, which shows the colour panel. Apple does not
/// say what a click on an active well does; here it deactivates it, and the
/// panel stays. A borderless well does nothing when clicked, as Apple
/// documents. A minimal or expanded well sends its pull-down action when it
/// has a pull-down target and action; the colour picker popover it shows
/// otherwise is not built, and the click is refused by name.
@preconcurrency @MainActor open class NSColorWell: NSControl {
    public enum Style: Int, Sendable {
        case `default` = 0
        case minimal = 1
        case expanded = 2
    }

    public convenience init(style: Style) {
        self.init(frame: .zero)
        _take(style)
    }

    // A method, so that a subclass's override is called (see `NSButton`).
    private func _take(_ style: Style) { colorWellStyle = style }

    open var color: NSColor = .black {
        didSet { needsDisplay = true }
    }

    open var colorWellStyle: Style = .default {
        didSet { if colorWellStyle != oldValue { needsDisplay = true } }
    }

    open var supportsAlpha: Bool = true

    open var isBordered: Bool = true {
        didSet { if isBordered != oldValue { needsDisplay = true } }
    }

    open var image: NSImage?
    open weak var pulldownTarget: AnyObject?
    open var pulldownAction: Selector?

    public internal(set) var _isActive = false {
        didSet { if _isActive != oldValue { needsDisplay = true } }
    }

    /// Whether a press in the well is under way, to be a click if it is
    /// released inside.
    private var _isPressed = false

    /// Whether the well is the one the colour panel edits.
    open var isActive: Bool { _isActive }

    /// Connects the well to the colour panel and shows the panel. An exclusive
    /// activation deactivates every other well.
    open func activate(_ exclusive: Bool) { _activateForColorPanel(exclusive) }

    /// Disconnects the well from the colour panel.
    open func deactivate() { _deactivateForColorPanel() }

    open func takeColorFrom(_ sender: Any?) {
        if let well = sender as? NSColorWell {
            color = well.color
        } else if let panel = sender as? NSColorPanel {
            color = panel.color
        }
    }

    // MARK: Drawing

    open override func draw(_ dirtyRect: NSRect) {
        guard isBordered else { return drawWell(inside: bounds) }
        let bezel = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        NSColor.controlColor.setFill()
        bezel.fill()
        if isActive {
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4.5, yRadius: 4.5)
            ring.lineWidth = 2
            NSColor.controlAccentColor.setStroke()
            ring.stroke()
        } else {
            NSColor.separatorColor.setStroke()
            bezel.stroke()
        }
        let inside = bounds.insetBy(dx: 4, dy: 4)
        guard inside.width > 0, inside.height > 0 else { return }
        drawWell(inside: inside)
        // A hairline where the colour ends, so that one like the bezel's shows.
        NSColor.separatorColor.setStroke()
        NSBezierPath(roundedRect: inside.insetBy(dx: 0.5, dy: 0.5), xRadius: 2, yRadius: 2).stroke()
    }

    /// Draws the area inside the color well at the specified location
    /// without drawing borders: the rectangle filled with the well's colour.
    open func drawWell(inside insideRect: NSRect) {
        guard insideRect.width > 0, insideRect.height > 0 else { return }
        color.setFill()
        NSBezierPath(roundedRect: insideRect, xRadius: 2, yRadius: 2).fill()
    }

    // MARK: Clicks

    open override func mouseDown(with event: NSEvent) {
        _isPressed = isEnabled
    }

    open override func mouseUp(with event: NSEvent) {
        guard _isPressed else { return }
        _isPressed = false
        guard isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        _wellClicked()
    }

    /// What a click does, by the well's style.
    func _wellClicked() {
        switch colorWellStyle {
        case .default:
            // "A borderless color well doesn't display the Colors window when
            // someone clicks it."
            guard isBordered else { return }
            if isActive { deactivate() } else { activate(true) }
        case .minimal, .expanded:
            if let pulldownAction, let pulldownTarget {
                sendAction(pulldownAction, to: pulldownTarget)
            } else {
                unimplemented("the colour picker popover of a minimal or expanded colour well")
            }
        }
    }
}
