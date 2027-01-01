import Foundation
import Observation
import WSUPlatform

// Buttons, their styles, and keyboard shortcuts.
//
// A button is shown one of two ways, chosen by its style.
//
// - A style the system draws (automatic, bordered, bordered prominent,
//   borderless, link): a stock button with no title of its own, with the
//   label's elements committed on top of it in a container that takes no
//   pointer input, so that the control gets the pointer and draws hover,
//   press and focus. The label is arbitrary SwiftUI content, which is why the
//   control's own title is not used.
// - A style the app draws (plain, any `ButtonStyle`, any other
//   `PrimitiveButtonStyle`): no stock control. The style's body is evaluated
//   with a configuration, inside a container whose pointer handlers track
//   the press.
//
// Every built-in style's `makeBody` returns `_BuiltInStyleBody`, whose node
// is here, so a button always goes through its style's body, and an app's
// own style that wraps a built-in one gets the built-in one's look.

// MARK: - Button

@MainActor
private func _primitiveButtonBody<S: PrimitiveButtonStyle>(_ style: S,
                                                           _ configuration: PrimitiveButtonStyleConfiguration) -> any View {
    style.makeBody(configuration: configuration)
}

@MainActor
private func _buttonBody<S: ButtonStyle>(_ style: S, _ configuration: ButtonStyleConfiguration) -> any View {
    style.makeBody(configuration: configuration)
}

/// The node of a `Button`.
///
/// Its style is the nearest `buttonStyle` above it, or the default. A
/// primitive style's body is the button; the built-in ones show a stock
/// control or plain content (see `_BuiltInStyleNode`), and an app's own sits
/// in a container that carries whether it is enabled, its `trigger()` being
/// the button's action. A `ButtonStyle`'s body is evaluated with whether the
/// button is pressed, inside a container that tracks the press; a change of
/// the pressed state evaluates the body again.
///
/// A disabled button performs nothing, whatever its style. In a menu the
/// button is an item, and only its label is kept here, for the menu builder.
@MainActor
internal final class _ButtonNode<Label: View>: _ForwardingNode, _KeyShortcutTarget {
    private(set) var button: Button<Label>?
    private(set) var isPressed = false
    private var evaluator = _StyleEvaluator()
    private(set) var isMenuItem = false

    // The button stands for itself in its container's drawing order, so
    // that the keyboard shortcut walk meets it.
    override var isStructural: Bool { false }

    var isEnabled: Bool { environment.isEnabled }
    var role: ButtonRole? { button?._role }

    /// The shortcut that performs the button, from the environment. A menu
    /// item's shortcut is the menu's to handle.
    var keyboardShortcut: KeyboardShortcut? { isMenuItem ? nil : environment.keyboardShortcut }

    override func update(_ view: any View) {
        button = view as? Button<Label>
        compose()
    }

    override func refresh() {
        compose()
    }

    /// Performs the button's action, unless the button is disabled.
    func perform() {
        guard isEnabled, let button else { return }
        button._action()
    }

    private func setPressed(_ pressed: Bool) {
        guard pressed != isPressed else { return }
        isPressed = pressed
        invalidate()
    }

    private func compose() {
        guard let button else { return }
        isMenuItem = environment._isMenuContent
        if isMenuItem {
            child = reconcile(child, with: button._label, environment: environment)
            return
        }
        let trigger: @MainActor () -> Void = { [weak self] in self?.perform() }
        let style = environment._buttonStyle ?? DefaultButtonStyle()
        let body: any View
        if let primitive = style as? any PrimitiveButtonStyle {
            let configuration = PrimitiveButtonStyleConfiguration(
                role: button._role, label: PrimitiveButtonStyleConfiguration.Label(_content: button._label),
                _action: trigger)
            let made = evaluator.body(of: primitive, for: self) { _primitiveButtonBody(primitive, configuration) }
            if made is any _BuiltInStyleBodyMarker {
                body = environment._isGroupedFormRow && !(primitive is PlainButtonStyle) ? Self.trailingFormRow(made) : made
            } else {
                // An app's own primitive style handles the pointer itself.
                body = _Pressable(action: nil, content: made)
            }
        } else if let styled = style as? any ButtonStyle {
            let configuration = ButtonStyleConfiguration(
                role: button._role, label: ButtonStyleConfiguration.Label(_content: button._label), isPressed: isPressed)
            let made = evaluator.body(of: styled, for: self) { _buttonBody(styled, configuration) }
            body = _Pressable(action: trigger, pressedChanged: { [weak self] in self?.setPressed($0) }, content: made)
        } else {
            preconditionFailure("WinSwiftUI: \(Swift.type(of: style)) is not a button style")
        }
        child = reconcile(child, with: body, environment: environment)
    }

    /// A stock button that is a row of a grouped form is where the form has
    /// its controls: at the trailing edge (see GroupedForm.swift).
    private static func trailingFormRow<Body: View>(_ body: Body) -> any View {
        body.layoutValue(key: _IsTrailingFormRow.self, value: true)
    }

    override var debugName: String { "Button" }
}

extension Button {
    @MainActor func _makeNode() -> _ViewNode { _ButtonNode<Label>() }
}

/// A button's AppKit stand-in covers the whole button, its label included,
/// where layout put it (after any offset): where a click presses it. A
/// button in the borderless or link style is an `NSButton`, as on every macOS
/// release. A menu's item has none. See Runtime/StandIns.swift.
extension _ButtonNode: _ControlStandInNode {
    var standInFrame: CGRect? { isMenuItem ? nil : layoutBounds }

    var standInKind: _StandInKind {
        let style = environment._buttonStyle
        return style is BorderlessButtonStyle || style is LinkButtonStyle ? .button : .view
    }
}

extension ButtonStyleConfiguration.Label {
    @MainActor func _makeNode() -> _ViewNode {
        _ContentNode { ($0 as? ButtonStyleConfiguration.Label)?._content }
    }
}

extension PrimitiveButtonStyleConfiguration.Label {
    @MainActor func _makeNode() -> _ViewNode {
        _ContentNode { ($0 as? PrimitiveButtonStyleConfiguration.Label)?._content }
    }
}

// MARK: - Built-in styles

/// `_BuiltInStyleBody` seen without its generic parameters.
internal protocol _BuiltInStyleBodyMarker {}

extension _BuiltInStyleBody: _BuiltInStyleBodyMarker {}

extension _BuiltInStyleBody {
    @MainActor func _makeNode() -> _ViewNode { _BuiltInStyleNode<Style, Configuration>() }
}

/// The node of a built-in style's body: what the style draws, built from
/// the runtime's own views.
@MainActor
internal final class _BuiltInStyleNode<Style, Configuration>: _ForwardingNode {
    private var body: _BuiltInStyleBody<Style, Configuration>?

    override func update(_ view: any View) {
        body = view as? _BuiltInStyleBody<Style, Configuration>
        refresh()
    }

    /// The style may draw a toggle's state, read from its binding.
    override func refresh() {
        guard let body else { return }
        child = reconcile(child, with: observing { compose(body) }, environment: environment)
    }

    private func compose(_ body: _BuiltInStyleBody<Style, Configuration>) -> any View {
        if let configuration = body.configuration as? PrimitiveButtonStyleConfiguration {
            return _builtInButton(style: body.style, configuration: configuration)
        }
        if let configuration = body.configuration as? ToggleStyleConfiguration {
            return _toggleDisplay(style: body.style, configuration: configuration, environment: environment)
        }
        _unimplementedPrimitive(_BuiltInStyleBody<Style, Configuration>.self)
    }

    /// A built-in button style. Plain draws the label alone, in a container
    /// that tracks the press; the others are a stock button. The default
    /// and bordered styles are prominent for the default action, as macOS
    /// draws its default button, and destructive for a destructive role.
    private func _builtInButton(style: Style, configuration: PrimitiveButtonStyleConfiguration) -> any View {
        let trigger: @MainActor () -> Void = { configuration.trigger() }
        let label = configuration.label
        let isDestructive = configuration.role == .destructive
        switch style {
        case is PlainButtonStyle:
            return _Pressable(action: trigger, dimsWhenDisabled: true, content: label)
        case is BorderlessButtonStyle:
            return _SystemButton(prominence: .borderless, labelStyle: isDestructive ? .destructive : .standard,
                                 action: trigger, label: label)
        case is LinkButtonStyle:
            return _SystemButton(prominence: .borderless, labelStyle: .link, action: trigger, label: label)
        case is BorderedProminentButtonStyle:
            return _SystemButton(prominence: isDestructive ? .destructive : .prominent, labelStyle: .prominent,
                                 action: trigger, label: label)
        default:
            if isDestructive {
                return _SystemButton(prominence: .destructive, labelStyle: .destructive, action: trigger, label: label)
            }
            let isDefault = environment.keyboardShortcut.map(_isDefaultAction) ?? false
            return _SystemButton(prominence: isDefault ? .prominent : .standard,
                                 labelStyle: isDefault ? .prominent : .standard, action: trigger, label: label)
        }
    }

    override var debugName: String { "\(Style.self)" }
}

/// Whether a shortcut is the default action's: Return with no modifiers.
private func _isDefaultAction(_ shortcut: KeyboardShortcut) -> Bool {
    shortcut.key == .return && shortcut.modifiers.subtracting([.capsLock, .numericPad]).isEmpty
}

// MARK: - A stock button with a label on top

/// How the label on a stock button is coloured when the app sets no
/// foreground style: as macOS colours the titles of its buttons.
internal enum _SystemButtonLabelStyle {
    /// The label colour.
    case standard
    /// White, on an accent-coloured button.
    case prominent
    /// Red.
    case destructive
    /// The link colour: the accent colour.
    case link
}

/// What makes a stock button a toggle button: whether it is on, and how to
/// set it. A toggle in the button style is one.
internal struct _ButtonToggle {
    var isOn: @MainActor () -> Bool
    var setOn: @MainActor (Bool) -> Void
}

/// A stock button with SwiftUI content on top of it. Buttons, toggles in the
/// button style and menus are shown with it.
internal struct _SystemButton<Label: View>: View, _PrimitiveView {
    typealias Body = Never

    var prominence: ControlProminence
    var labelStyle: _SystemButtonLabelStyle
    var action: (@MainActor () -> Void)?
    /// A menu the button drops when pressed. With `menuIsSecondary` the
    /// button performs its action when pressed and shows the menu on a
    /// secondary click instead.
    var menu: _MenuController?
    var menuIsSecondary = false
    /// Set for a toggle button: the platform's toggle button, which stays
    /// pressed while on and flips when pressed, instead of a push button.
    var toggle: _ButtonToggle?
    /// Whether the button is its label and nothing else, as in the plain
    /// style: no larger than the label, and drawn at half strength while
    /// disabled. For a menu, which needs the stock button to drop from.
    var isPlain = false
    var label: Label

    init(prominence: ControlProminence, labelStyle: _SystemButtonLabelStyle, action: (@MainActor () -> Void)?,
         menu: _MenuController? = nil, menuIsSecondary: Bool = false, toggle: _ButtonToggle? = nil,
         isPlain: Bool = false, label: Label) {
        self.prominence = prominence
        self.labelStyle = labelStyle
        self.action = action
        self.menu = menu
        self.menuIsSecondary = menuIsSecondary
        self.toggle = toggle
        self.isPlain = isPlain
        self.label = label
    }

    /// The kind of stock control the button is.
    var kind: ControlKind { toggle == nil ? .button : .toggleButton }

    @MainActor func _makeNode() -> _ViewNode { _SystemButtonNode<Label>() }
}

/// The node of `_SystemButton`.
///
/// The control is a leaf, and the label's nodes are its child: the commit
/// step commits them after the control, in the same parent, so the label is
/// drawn on top. The label is in a container that takes no pointer input.
///
/// The button is as large as its label plus the control's padding, and
/// never smaller than the control's minimum (a borderless button, which has
/// neither, as large as its label: see `chrome`). Both come from measuring the
/// control with no title: its width is taken as the padding across, and its
/// height as the minimum height. The platform's measurement does not tell
/// padding along the vertical from the minimum height, so a label taller
/// than the minimum gets no padding above and below. The label is centred.
@MainActor
internal final class _SystemButtonNode<Label: View>: _ViewNode, _ElementNode, _FocusableControlNode, _LabelOfControl {
    private(set) var button: _SystemButton<Label>?
    private var labelNode: _ViewNode?
    private(set) var isEnabled = true
    private var size: WSUPlatform.ControlSize = .regular

    private struct Pushed {
        var prominence: ControlProminence?
        var size: WSUPlatform.ControlSize?
        var isEnabled: Bool?
        var menu: ObjectIdentifier??
        var contextMenu: ObjectIdentifier??
        var value: Double?
    }

    private var pushed = Pushed()
    /// The kind of control the element was made as.
    private var madeKind: ControlKind?

    override var children: [_ViewNode] { labelNode.map { [$0] } ?? [] }

    override func update(_ view: any View) {
        guard let button = view as? _SystemButton<Label> else { return }
        let previousChrome = chromeInputs
        if let madeKind, madeKind != button.kind, element != nil {
            // A push button cannot become a toggle button: the element made
            // as the other kind leaves the platform's tree at this commit,
            // and a new one is made.
            element = nil
            committed = _CommittedState()
            pushed = Pushed()
            self.madeKind = nil
        }
        self.button = button
        isEnabled = environment.isEnabled
        size = environment.controlSize._platformSize
        let labelStyle = button.labelStyle, isEnabled = isEnabled, isPlain = button.isPlain
        let label = HStack { button.label }
            .modifier(_EnvironmentTransformModifier {
                Self.adjustLabel(&$0, style: labelStyle, isEnabled: isEnabled || isPlain)
            })
            .modifier(_AllowsHitTestingModifier(enabled: false, opacity: isPlain && !isEnabled ? _disabledPlainOpacity : 1))
        labelNode = reconcile(labelNode, with: label, environment: environment)
        // Its size is its chrome's and its label's, and the label says for itself.
        keepsLayout = previousChrome != nil && previousChrome == chromeInputs
    }

    /// What the chrome is measured from; see `chrome`.
    private struct ChromeInputs: Equatable {
        var kind: ControlKind
        var prominence: ControlProminence
        var size: WSUPlatform.ControlSize
        var hasMenu: Bool
        var menuIsSecondary: Bool
        var isPlain: Bool
    }

    private var chromeInputs: ChromeInputs? {
        button.map { ChromeInputs(kind: $0.kind, prominence: $0.prominence, size: size, hasMenu: $0.menu != nil,
                                  menuIsSecondary: $0.menuIsSecondary, isPlain: $0.isPlain) }
    }

    /// The label's foreground: the style's colour unless the app set one,
    /// and fainter while the button is disabled, since the label is not part
    /// of the control the platform dims.
    private nonisolated static func adjustLabel(_ environment: inout EnvironmentValues, style: _SystemButtonLabelStyle,
                                                isEnabled: Bool) {
        if environment._foregroundStyles.isEmpty {
            switch style {
            case .standard: break
            case .prominent: environment._foregroundStyles = [AnyShapeStyle(Color.white)]
            case .destructive: environment._foregroundStyles = [AnyShapeStyle(Color.red)]
            case .link: environment._foregroundStyles = [AnyShapeStyle(Color.accentColor)]
            }
        }
        if !isEnabled {
            environment._foregroundStyles = _boundForeground([AnyShapeStyle(HierarchicalShapeStyle.tertiary)],
                                                             to: environment)
        }
    }

    // MARK: Layout

    private var labelItem: (any _LayoutItem)? {
        var items: [any _LayoutItem] = []
        labelNode?.appendItems(to: &items)
        return items.first
    }

    /// The control with no title: its padding across, and its minimum height,
    /// which is its height with one line of its own text. (A platform may
    /// measure a button with no content as its padding alone: WinUI's is 13
    /// points tall, where a button with a title is 32.)
    ///
    /// Kept by the look it was measured for, since measuring the shared
    /// control with and without a title on every pass would make the
    /// platform lay it out again each time.
    ///
    /// A borderless or link button has none: on macOS it has no bezel and is
    /// exactly as large as its label, which the platform's control, drawn
    /// with no background until hovered, then fills. A borderless menu,
    /// which drops its menu when pressed, keeps the control's, and a plain
    /// one has none.
    private var chrome: CGSize {
        guard let button, !button.isPlain else { return .zero }
        if button.prominence == .borderless, button.kind == .button, button.menu == nil || button.menuIsSecondary {
            return .zero
        }
        guard let platform = _controlPlatform else { return .zero }
        let key = _ChromeKey(kind: button.kind, size: size, prominence: button.prominence,
                             platform: ObjectIdentifier(platform))
        if let cached = chromeCache, cached.key == key { return cached.size }
        let empty = _ControlMeasurer.size(of: button.kind, look: _ControlLook(size: size, prominence: button.prominence),
                                          proposal: .unspecified, platform: platform)
        let oneLine = _ControlMeasurer.size(of: button.kind,
                                            look: _ControlLook(title: "X", size: size, prominence: button.prominence),
                                            proposal: .unspecified, platform: platform)
        let measured = CGSize(width: empty.width, height: max(empty.height, oneLine.height))
        chromeCache = (key, measured)
        return measured
    }

    private struct _ChromeKey: Equatable {
        var kind: ControlKind
        var size: WSUPlatform.ControlSize
        var prominence: ControlProminence
        var platform: ObjectIdentifier
    }

    private var chromeCache: (key: _ChromeKey, size: CGSize)?

    private func labelProposal(_ proposal: ProposedViewSize, chrome: CGSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width.map { max(0, $0 - chrome.width) }, height: proposal.height)
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        let chrome = chrome
        let label = labelItem?.sizeThatFits(labelProposal(proposal, chrome: chrome)) ?? .zero
        return CGSize(width: label.width + chrome.width, height: max(label.height, chrome.height))
    }

    /// Where the label goes in a button of `size`, in the button's coordinates.
    private func labelFrame(in size: CGSize) -> CGRect? {
        guard let item = labelItem else { return nil }
        let label = item.sizeThatFits(labelProposal(ProposedViewSize(size), chrome: chrome))
        return CGRect(x: (size.width - label.width) / 2, y: (size.height - label.height) / 2,
                      width: label.width, height: label.height)
    }

    override func place(at origin: CGPoint, size: CGSize) {
        super.place(at: origin, size: size)
        guard let item = labelItem, let frame = labelFrame(in: size) else { return }
        item.place(at: CGPoint(x: origin.x + frame.minX, y: origin.y + frame.minY), size: frame.size)
    }

    /// The label's guides, such as its text baselines, are the button's.
    override func explicitGuide(_ key: _GuideKey, for size: CGSize) -> CGFloat? {
        guard let item = labelItem, let frame = labelFrame(in: size),
              let value = item.explicitGuide(key, for: frame.size) else { return nil }
        return value + (key.axis == .horizontal ? frame.minX : frame.minY)
    }

    // MARK: Element

    var acceptsElementFocus: Bool { isEnabled }

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        let kind = button?.kind ?? .button
        let control = platform.makeControl(kind)
        madeKind = kind
        control.handlers.activated = { [weak self] in self?.button?.action?() }
        // A toggle button flips itself and reports its new value.
        control.handlers.valueChanged = { [weak self] value in self?.userToggled(value) }
        _reportFocus(of: control, to: self)
        return control
    }

    private func userToggled(_ value: Double) {
        guard let toggle = button?.toggle else { return }
        // The control shows the value already; pushing it again would echo.
        pushed.value = value
        toggle.setOn(value != 0)
        invalidate()
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        guard let control = element as? any PlatformControl, let button else { return }
        if pushed.size != self.size {
            control.controlSize = self.size
            pushed.size = self.size
        }
        if pushed.prominence != button.prominence {
            control.prominence = button.prominence
            pushed.prominence = button.prominence
        }
        if let toggle = button.toggle {
            let value: Double = toggle.isOn() ? 1 : 0
            if pushed.value != value {
                control.value = value
                pushed.value = value
            }
        }
        let menu = button.menu.flatMap { controller in _controlPlatform.map { controller.menu(on: $0) } }
        let dropped = button.menuIsSecondary ? nil : menu
        let secondary = button.menuIsSecondary ? menu : nil
        let droppedIdentity = dropped.map { ObjectIdentifier($0) }
        let secondaryIdentity = secondary.map { ObjectIdentifier($0) }
        if pushed.menu != .some(droppedIdentity) {
            control.menu = dropped
            pushed.menu = .some(droppedIdentity)
        }
        if pushed.contextMenu != .some(secondaryIdentity) {
            control.contextMenu = secondary
            pushed.contextMenu = .some(secondaryIdentity)
        }
        if pushed.isEnabled != isEnabled {
            control.isEnabled = isEnabled
            pushed.isEnabled = isEnabled
        }
        // Named by its label, which it draws over itself (ControlLabels.swift).
        let name = _textTitle(of: labelNode)
        _nameControl(control, name.isEmpty ? nil : name)
        host?.takePendingElementFocus(for: self, element: control)
    }

    override var debugName: String { "SystemButton" }
}

// MARK: - Keyboard shortcuts

/// A node that performs something for a keyboard shortcut: a button.
@MainActor
internal protocol _KeyShortcutTarget: _ViewNode {
    var keyboardShortcut: KeyboardShortcut? { get }
    var isEnabled: Bool { get }
    func perform()
}

extension _ViewHost {
    /// Performs the button on screen whose keyboard shortcut is the key and
    /// modifiers of `event`, and returns whether there was one. The window
    /// layer calls this from the window's key preview, before the focused
    /// control sees the key, as AppKit's key equivalents come first.
    ///
    /// The buttons on screen are those the commit step walks: menu and
    /// picker content is not searched, nor are disabled buttons. When
    /// several buttons have the shortcut, the first in drawing order wins.
    @discardableResult
    func performKeyShortcut(_ event: KeyEvent) -> Bool {
        func search(_ node: _ViewNode) -> (any _KeyShortcutTarget)? {
            if node.isLeftOut { return nil }
            if let target = node as? any _KeyShortcutTarget, target.isEnabled,
               let shortcut = target.keyboardShortcut, _keyEvent(event, matches: shortcut) {
                return target
            }
            for child in node.drawingChildren {
                if let found = search(child) { return found }
            }
            return nil
        }
        guard let target = search(root) else { return false }
        target.perform()
        return true
    }
}

/// The platform's modifiers for SwiftUI's, as a Windows user expects them:
/// Command is Control and Option is Alt, as cross-platform toolkits map
/// them (Electron's CmdOrCtrl, Qt, Java's menu shortcut key). Control is
/// Control as well, not the Windows key, which Windows keeps for the shell's
/// own shortcuts; so Command and Control shortcuts on the same key become
/// one shortcut. Caps Lock and the numeric pad do not take part.
internal func _platformModifiers(_ modifiers: EventModifiers) -> Modifiers {
    var result: Modifiers = []
    if modifiers.contains(.command) || modifiers.contains(.control) { result.insert(.control) }
    if modifiers.contains(.option) { result.insert(.alt) }
    if modifiers.contains(.shift) { result.insert(.shift) }
    return result
}

/// The Windows virtual key for a key equivalent, and whether typing its
/// character takes Shift on a US keyboard. Letters are their keys (an
/// upper-case letter takes Shift, as AppKit's key equivalents do), digits
/// theirs, the special keys theirs, and punctuation the US layout's keys.
internal func _virtualKey(for key: KeyEquivalent) -> (key: UInt32, shift: Bool)? {
    switch key {
    case .return: return (0x0D, false)
    case .escape: return (0x1B, false)
    case .tab: return (0x09, false)
    case .space: return (0x20, false)
    case .delete: return (0x08, false)
    case .deleteForward: return (0x2E, false)
    case .upArrow: return (0x26, false)
    case .downArrow: return (0x28, false)
    case .leftArrow: return (0x25, false)
    case .rightArrow: return (0x27, false)
    case .home: return (0x24, false)
    case .end: return (0x23, false)
    case .pageUp: return (0x21, false)
    case .pageDown: return (0x22, false)
    case .clear: return (0x0C, false)
    default: break
    }
    let character = key.character
    guard character.isASCII, let ascii = character.asciiValue else { return nil }
    if character.isLetter {
        return (UInt32(character.uppercased().unicodeScalars.first!.value), character.isUppercase)
    }
    if character.isNumber { return (UInt32(ascii), false) }
    // The US layout: each key's unshifted and shifted characters.
    let keys: [(UInt32, Character, Character)] = [
        (0xBA, ";", ":"), (0xBB, "=", "+"), (0xBC, ",", "<"), (0xBD, "-", "_"), (0xBE, ".", ">"),
        (0xBF, "/", "?"), (0xC0, "`", "~"), (0xDB, "[", "{"), (0xDC, "\\", "|"), (0xDD, "]", "}"),
        (0xDE, "'", "\""),
        (0x31, "1", "!"), (0x32, "2", "@"), (0x33, "3", "#"), (0x34, "4", "$"), (0x35, "5", "%"),
        (0x36, "6", "^"), (0x37, "7", "&"), (0x38, "8", "*"), (0x39, "9", "("), (0x30, "0", ")"),
    ]
    for (code, plain, shifted) in keys {
        if character == plain { return (code, false) }
        if character == shifted { return (code, true) }
    }
    return nil
}

/// A SwiftUI shortcut as the platform's, for a menu item.
internal func _platformShortcut(_ shortcut: KeyboardShortcut) -> KeyShortcut? {
    guard let (key, shift) = _virtualKey(for: shortcut.key) else { return nil }
    var modifiers = _platformModifiers(shortcut.modifiers)
    if shift { modifiers.insert(.shift) }
    return KeyShortcut(virtualKey: key, modifiers: modifiers)
}

/// Whether a key press is a shortcut. The key matches by its virtual key
/// as the US layout places the character, or, for punctuation, by the
/// character the key types; Shift may be held for a character that takes it.
/// The modifiers held must be exactly the shortcut's.
internal func _keyEvent(_ event: KeyEvent, matches shortcut: KeyboardShortcut) -> Bool {
    let held = event.modifiers.subtracting(.capsLock)
    let required = _platformModifiers(shortcut.modifiers)
    if let (key, shift) = _virtualKey(for: shortcut.key), event.virtualKey == key,
       held == (shift ? required.union(.shift) : required) {
        return true
    }
    let character = shortcut.key.character
    if !character.isLetter, !character.isNumber, event.charactersIgnoringModifiers == String(character),
       held == required || held == required.union(.shift) {
        return true
    }
    return false
}
