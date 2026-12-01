import Foundation
import WSUPlatform

// A control and its label are one thing to assistive technology.
//
// SwiftUI draws a stock control's label itself (beside a check box, a switch,
// a slider or a picker, and over a button), so that the label is any view,
// in the view's own font and colour. On macOS such a control is one
// accessibility element, named by its label. Here the same: the platform
// control takes its label's text as its accessible name, and the label's own
// elements are hidden from assistive technology, so that a screen reader
// reads "Greet, button", not an unnamed button and then the word "Greet".
//
// A composed control marks its label with `_ControlLabelPart` and the whole
// of itself with `_ControlLabelScope`; the control's leaf finds the label in
// the nearest scope above it. A system button holds its label as its own
// child and names itself from it.

/// Marks the label of a composed control.
internal struct _ControlLabelPart: _PrimitiveModifier {}

/// Marks a composed control: the leaf and the label inside belong together.
internal struct _ControlLabelScope: _PrimitiveModifier {}

/// A node whose content assistive technology does not see on its own: a
/// control's label, which the control is named by.
@MainActor
internal protocol _LabelOfControl: _ViewNode {}

@MainActor
internal final class _ControlLabelPartNode: _ModifierNode<_ControlLabelPart>, _LabelOfControl {
    override var debugName: String { "ControlLabel" }
}

@MainActor
internal final class _ControlLabelScopeNode: _ModifierNode<_ControlLabelScope> {
    /// The text of the label inside the scope, or nil when there is none.
    var labelText: String? {
        var part: _ViewNode?
        walk { node in if part == nil, node is _ControlLabelPartNode { part = node } }
        guard let part else { return nil }
        let text = _textTitle(of: part)
        return text.isEmpty ? nil : text
    }

    override var debugName: String { "ControlScope" }
}

extension _ControlLabelPart {
    @MainActor func _makeNode() -> _ViewNode { _ControlLabelPartNode() }
}

extension _ControlLabelScope {
    @MainActor func _makeNode() -> _ViewNode { _ControlLabelScopeNode() }
}

extension View {
    /// Marks this view as the label of the composed control around it.
    internal func _controlLabelPart() -> some View { modifier(_ControlLabelPart()) }
    /// Marks this view as a composed control whose label is marked inside it.
    internal func _controlLabelScope() -> some View { modifier(_ControlLabelScope()) }
}

extension _ViewNode {
    /// The text of the label of the composed control this node is the leaf
    /// of: the label in the nearest scope above it.
    @MainActor
    var _composedControlLabel: String? {
        var current = parent
        while let node = current {
            if let scope = node as? _ControlLabelScopeNode { return scope.labelText }
            current = node.parent
        }
        return nil
    }
}

/// Gives a control its accessible name, when it changed.
@MainActor
internal func _nameControl(_ element: any PlatformElement, _ name: String?) {
    guard element.accessibility.label != name else { return }
    var accessibility = element.accessibility
    accessibility.label = name
    element.accessibility = accessibility
}
