import Foundation
import WSUPlatform

// Nodes for modifiers that register something for others to find: handlers
// the platform layer calls (hover, submit, standard commands, opened URLs),
// values controls read (tags, help text, styles), and the transaction and
// animation modifiers, which record their values and change nothing yet.
// None of them changes layout. A handler is read from the node's current
// modifier, so a new view value replaces it at once.

// MARK: - Tags and help

/// A `tag(_:)` node seen without its tag's type.
@MainActor
internal protocol _AnyTagNode: _ViewNode {
    var anyTag: AnyHashable { get }
}

/// The node of `tag(_:)`. A picker or a list finds the tags of its rows here.
@MainActor
internal final class _TagNode<Tag: Hashable>: _ModifierNode<_TagModifier<Tag>>, _AnyTagNode {
    var tag: Tag { modifier.tag }
    var anyTag: AnyHashable { AnyHashable(modifier.tag) }
}

extension _TagModifier {
    @MainActor func _makeNode() -> _ViewNode { _TagNode<Tag>() }
}

/// The node of `help(_:)`: the tooltip the platform shows over the content,
/// set on a container around the content's elements. Apple documents that
/// help text also configures the view's accessibility hint, so the
/// container carries it as its hint. Empty help text shows no tooltip.
@MainActor
internal final class _HelpNode: _ModifierNode<_HelpModifier>, _EffectElementNode {
    var helpText: Text { modifier.text }
    private var pushed: String?

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        let text = helpText._plainString
        guard pushed != text else { return }
        element.tooltip = text.isEmpty ? nil : text
        var accessibility = element.accessibility
        accessibility.hint = text.isEmpty ? nil : text
        element.accessibility = accessibility
        pushed = text
    }
}

extension _HelpModifier {
    @MainActor func _makeNode() -> _ViewNode { _HelpNode() }
}

// MARK: - Input handlers

/// The node of `onHover(perform:)`: a container around the content's
/// elements that tracks the pointer and calls the action with true when the
/// pointer enters it and false when it leaves. It has handlers for entering
/// and leaving only, so presses, releases and moves are not its to handle
/// and go on to the elements inside it and to its ancestors. The handlers
/// call the node's current action.
@MainActor
internal final class _HoverNode: _ModifierNode<_HoverModifier>, _EffectElementNode {
    func hoverChanged(_ isInside: Bool) {
        modifier.action(isInside)
    }

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        let element = platform.makeContainer()
        var input = InputHandlers()
        input.pointerEntered = { [weak self] _ in self?.hoverChanged(true) }
        input.pointerExited = { [weak self] _ in self?.hoverChanged(false) }
        element.input = input
        element.tracksPointer = true
        return element
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {}
}

extension _HoverModifier {
    @MainActor func _makeNode() -> _ViewNode { _HoverNode() }
}

/// One `onSubmit` action in the environment.
internal struct _SubmitAction {
    var triggers: SubmitTriggers
    var action: () -> Void
}

extension EnvironmentValues {
    private enum SubmitActionsKey: EnvironmentKey {
        static var defaultValue: [_SubmitAction] { [] }
    }

    /// The `onSubmit` actions above the view, outermost first.
    internal var _submitActions: [_SubmitAction] {
        get { self[SubmitActionsKey.self] }
        set { self[SubmitActionsKey.self] = newValue }
    }

    /// Runs the `onSubmit` actions that apply to a submission from a view of
    /// the kind `trigger` names. A text field calls this when the user
    /// presses Return. Every matching action runs, innermost first: Apple
    /// says a submission travels up the hierarchy until `submitScope` stops
    /// it, but not in which order the actions run.
    @MainActor internal func _submit(_ trigger: SubmitTriggers) {
        for submit in _submitActions.reversed() where submit.triggers.contains(trigger) {
            submit.action()
        }
    }
}

/// The node of `onSubmit(of:_:)`. As in SwiftUI, the action goes into the
/// environment, where the text fields inside the content find it.
@MainActor
internal final class _SubmitNode: _ModifierNode<_SubmitModifier> {
    override var contentEnvironment: EnvironmentValues {
        var values = environment
        values._submitActions.append(_SubmitAction(triggers: modifier.triggers, action: modifier.action))
        return values
    }
}

extension _SubmitModifier {
    @MainActor func _makeNode() -> _ViewNode { _SubmitNode() }
}

/// The node of `onExitCommand(perform:)` and `onDeleteCommand(perform:)`.
@MainActor
internal final class _CommandNode: _ModifierNode<_CommandModifier> {
    var command: _CommandModifier.Command { modifier.command }
    var action: (() -> Void)? { modifier.action }
}

extension _CommandModifier {
    @MainActor func _makeNode() -> _ViewNode { _CommandNode() }
}

/// The action for a standard command sent to `node`: the nearest handler for
/// it at or above the node. The platform layer sends Escape and Delete to the
/// focused node this way. A handler given a nil action does not handle the
/// command, which goes on to the handlers above it.
@MainActor
internal func _commandAction(_ command: _CommandModifier.Command, for node: _ViewNode) -> (() -> Void)? {
    var current: _ViewNode? = node
    while let candidate = current {
        if let handler = candidate as? _CommandNode, handler.command == command, let action = handler.action {
            return action
        }
        current = candidate.parent
    }
    return nil
}

/// The node of `onOpenURL(perform:)`.
@MainActor
internal final class _OpenURLNode: _ModifierNode<_OpenURLModifier> {
    var action: (URL) -> Void { modifier.action }
}

extension _OpenURLModifier {
    @MainActor func _makeNode() -> _ViewNode { _OpenURLNode() }
}

/// The node of `handlesExternalEvents(preferring:allowing:)`. The scene layer
/// reads the sets to choose the window that receives an opened URL.
@MainActor
internal final class _ExternalEventsNode: _ModifierNode<_ExternalEventsModifier> {
    var preferring: Set<String> { modifier.preferring }
    var allowing: Set<String> { modifier.allowing }
}

extension _ExternalEventsModifier {
    @MainActor func _makeNode() -> _ViewNode { _ExternalEventsNode() }
}

extension _ViewHost {
    /// The `onOpenURL` actions in the tree, in view order. The scene layer
    /// calls them when the app is asked to open a URL.
    var openURLActions: [(URL) -> Void] {
        var actions: [(URL) -> Void] = []
        root.walkShown { if let node = $0 as? _OpenURLNode { actions.append(node.action) } }
        return actions
    }
}

// MARK: - Transactions and animation

/// The node of `transaction(_:)`. There is no animation yet: every change
/// applies at once, so the transform is only kept for when there is.
@MainActor
internal final class _TransactionNode: _ModifierNode<_TransactionModifier> {
    /// The transaction the content's changes would carry, given the one
    /// that started them.
    func transaction(from base: Transaction) -> Transaction {
        var transaction = base
        modifier.transform(&transaction)
        return transaction
    }
}

extension _TransactionModifier {
    @MainActor func _makeNode() -> _ViewNode { _TransactionNode() }
}

/// The node of `animation(_:value:)`. There is no animation yet: changes
/// apply at once. The animation and the value it watches are kept.
@MainActor
internal final class _AnimationNode<Value: Equatable>: _ModifierNode<_AnimationModifier<Value>> {
    var animation: Animation? { modifier.animation }
    var value: Value { modifier.value }
}

extension _AnimationModifier {
    @MainActor func _makeNode() -> _ViewNode { _AnimationNode<Value>() }
}

// MARK: - Styles

/// The kinds of control whose style a modifier sets for its descendants.
internal enum _ControlStyleKind: Hashable {
    case button, picker, textField, menu, form, toggle

    /// The kind `style` is a style for.
    init(of style: Any) {
        switch style {
        case is any PrimitiveButtonStyle, is any ButtonStyle: self = .button
        case is any PickerStyle: self = .picker
        case is any TextFieldStyle: self = .textField
        case is any MenuStyle: self = .menu
        case is any FormStyle: self = .form
        case is any ToggleStyle: self = .toggle
        default: preconditionFailure("WinSwiftUI: \(Swift.type(of: style)) is not a style of a known control")
        }
    }
}

extension EnvironmentValues {
    private enum ControlStylesKey: EnvironmentKey {
        static var defaultValue: [_ControlStyleKind: Any] { [:] }
    }

    /// The styles set for controls in the view, by kind of control.
    internal var _controlStyles: [_ControlStyleKind: Any] {
        get { self[ControlStylesKey.self] }
        set { self[ControlStylesKey.self] = newValue }
    }

    /// The button style in effect: an `any PrimitiveButtonStyle` or an
    /// `any ButtonStyle`, or nil for the default.
    internal var _buttonStyle: Any? { _controlStyles[.button] }
    internal var _pickerStyle: (any PickerStyle)? { _controlStyles[.picker] as? any PickerStyle }
    internal var _textFieldStyle: (any TextFieldStyle)? { _controlStyles[.textField] as? any TextFieldStyle }
    internal var _menuStyle: (any MenuStyle)? { _controlStyles[.menu] as? any MenuStyle }
    internal var _formStyle: (any FormStyle)? { _controlStyles[.form] as? any FormStyle }
    internal var _toggleStyle: (any ToggleStyle)? { _controlStyles[.toggle] as? any ToggleStyle }
}

/// The node of `buttonStyle`, `pickerStyle`, `textFieldStyle`, `menuStyle`,
/// `formStyle` and `toggleStyle`: puts the style in the environment for the
/// controls inside. The nearest style wins, as in SwiftUI.
@MainActor
internal final class _StyleWritingNode<Style>: _ModifierNode<_StyleWritingModifier<Style>> {
    override var contentEnvironment: EnvironmentValues {
        var values = environment
        values._controlStyles[_ControlStyleKind(of: modifier.style)] = modifier.style
        return values
    }
}

extension _StyleWritingModifier {
    @MainActor func _makeNode() -> _ViewNode { _StyleWritingNode<Style>() }
}
