import Foundation
import WSUAppKit
import WSUPlatform

// SwiftUI's content in AppKit's accessibility tree: what a hosting view's
// `accessibilityChildren()` gives.
//
// Assistive technology on Windows reads the platform's elements and never
// comes here. Mac code does, to see what is read aloud, as a test may that
// walks the tree from a hosting view. Both are to say the same, so an element
// here keeps nothing of its own: it is made for a node when somebody asks,
// stays that node's, and answers from what the node's platform element was
// last given.
//
// The elements are those of what the commit step shows, in drawing order as
// the platform's are:
//
// - a view that has a role, a label or a value: text, an image, a container
//   made an accessibility element;
// - a control, whose value is what it shows. Its label names it and is not
//   read beside it (ControlLabels.swift);
// - a scroll view, as the scroll area its content is in;
// - the AppKit view of a representable, which speaks for itself.
//
// Any other node is passed through: what it holds is its parent's. Of what
// is left out, hidden or wholly transparent there is nothing. The content of
// an accessibility representation is there, though it is not drawn.
//
// Accessibility modifiers around one element describe that element, and
// around several make a group of them (AccessibilityNodes.swift).

/// The accessibility elements of what is shown at and under `nodes`:
/// `_NodeAccessibilityElement`s, whose parent is `parent`, and AppKit views.
@MainActor
internal func _accessibilityElements(of nodes: [_ViewNode], parent: NSObject) -> [Any] {
    var found: [NSObject] = []
    for node in nodes { _collectAccessibilityElements(of: node, into: &found) }
    for case let element as _NodeAccessibilityElement in found { element.setAccessibilityParent(parent) }
    return found
}

@MainActor
private func _collectAccessibilityElements(of node: _ViewNode, into found: inout [NSObject]) {
    if node.isLeftOut || node is _HiddenNode || (node as? _OpacityNode)?.opacity == 0 || node is _ControlLabelPartNode {
        return
    }
    if let hosted = node as? any _HostedViewNode, hosted.showsAppKitView, !_NodeAccessibilityElement.describes(node) {
        if let view = hosted.hostedView, !view.isAccessibilityHidden() { found.append(view) }
        return
    }
    if node.element?.accessibility.isHidden == true { return }
    if let modifier = node as? _AccessibilityNode, modifier.mode == .container, modifier.chainAttached.children == nil {
        var inside: [NSObject] = []
        for child in node.drawingChildren { _collectAccessibilityElements(of: child, into: &inside) }
        if inside.count == 1, let element = inside[0] as? _NodeAccessibilityElement {
            element.isDescribed(by: node)
            found.append(element)
        } else {
            found.append(_NodeAccessibilityElement.element(of: node))
        }
        return
    }
    if _NodeAccessibilityElement.describes(node) {
        found.append(_NodeAccessibilityElement.element(of: node))
        return
    }
    let first = found.count
    for child in node.drawingChildren { _collectAccessibilityElements(of: child, into: &found) }
    if node is _HelpNode {
        for case let element as _NodeAccessibilityElement in found[first...] { element.isDescribed(by: node) }
    }
}

/// The accessibility element of one node.
///
/// What an app sets as its role, label, value and the like is what it then
/// answers, as any `NSAccessibilityElement` does; setting them changes
/// nothing of the content.
@MainActor
internal final class _NodeAccessibilityElement: NSAccessibilityElement {
    private struct Describer { weak var node: _ViewNode? }

    private weak var node: _ViewNode?
    /// The nodes around this one that say something of it, innermost first:
    /// those of accessibility modifiers, and of help.
    private var describers: [Describer] = []

    private init(node: _ViewNode) {
        self.node = node
        super.init()
    }

    /// The element of a node, the same one each time, described by nothing
    /// around it yet.
    static func element(of node: _ViewNode) -> _NodeAccessibilityElement {
        let element = node.accessibilityElement ?? _NodeAccessibilityElement(node: node)
        node.accessibilityElement = element
        element.describers = []
        return element
    }

    fileprivate func isDescribed(by node: _ViewNode) { describers.append(Describer(node: node)) }

    /// Whether a node is an element itself, and not only what is inside it.
    static func describes(_ node: _ViewNode) -> Bool {
        if node is any _KeyShortcutTarget || node is any _AppKitContainerNode || node is any _TextFieldViewOwner { return true }
        guard let element = node.element else { return false }
        if case .control = element.kind { return true }
        let said = element.accessibility
        return said.role != .none || said.label?.isEmpty == false || said.value != nil
    }

    // MARK: What the node shows

    /// The platform element that shows the node: its own, or for a button
    /// the first inside it, which is the whole button's.
    private var shown: (any PlatformElement)? {
        func first(in node: _ViewNode) -> (any PlatformElement)? {
            if let element = node.element { return element }
            for child in node.drawingChildren where !child.isLeftOut {
                if let element = first(in: child) { return element }
            }
            return nil
        }
        return node.flatMap { $0.isMounted ? first(in: $0) : nil }
    }

    private var control: (any PlatformControl)? { shown as? any PlatformControl }

    /// The field of a text field that is shown as one of AppKit's.
    private var field: NSTextField? { (node as? any _HostedViewNode)?.hostedView as? NSTextField }

    /// What the platform element was told, with what the nodes around say.
    private var said: PlatformAccessibility {
        var said = shown?.accessibility ?? PlatformAccessibility()
        if said.label == nil, let node, node is any _KeyShortcutTarget {
            let labels = _combinedAccessibility(under: node).labels
            if !labels.isEmpty { said.label = labels.joined(separator: ", ") }
        }
        for case let node? in describers.map(\.node) {
            if let modifier = node as? _AccessibilityNode {
                said = modifier.chainAttached.applied(to: said)
            } else if said.hint == nil {
                said.hint = node.element?.accessibility.hint
            }
        }
        return said
    }

    /// Whether the element stands for what is inside it, which is then not read.
    private var standsForContent: Bool {
        node is any _KeyShortcutTarget || field != nil || control != nil || said.standsForChildren
    }

    // MARK: NSAccessibility

    private var kind: (role: NSAccessibility.Role?, subrole: NSAccessibility.Subrole?) {
        switch said.role {
        case .button: return (.button, nil)
        case .text: return (.staticText, nil)
        case .image: return (.image, nil)
        case .group: return (.group, nil)
        case .list: return (.list, nil)
        case .listItem: return (.row, nil)
        case .header: return (NSAccessibility.Role(rawValue: "AXHeading"), nil)
        case .toggle: return (.checkBox, nil)
        case .slider: return (.slider, nil)
        case .link: return (.link, nil)
        case .none: break
        }
        if node is any _KeyShortcutTarget { return (.button, nil) }
        if node is any _AppKitContainerNode { return (.scrollArea, nil) }
        if let field { return (.textField, field is NSSecureTextField ? .secureTextField : nil) }
        // What has a label or a value and no role of its own, such as an
        // element combined of others.
        guard let control, case .control(let kind) = control.kind else { return (.group, nil) }
        switch kind {
        case .button: return (control.menu == nil ? .button : .menuButton, nil)
        case .toggle: return (.checkBox, .switch)
        case .toggleButton: return (.checkBox, .toggle)
        case .checkBox: return (.checkBox, nil)
        case .radioButton: return (.radioButton, nil)
        case .slider: return (.slider, nil)
        case .stepper: return (.incrementor, nil)
        case .textField: return (.textField, nil)
        case .secureField: return (.textField, .secureTextField)
        case .textEditor: return (.textArea, nil)
        case .picker: return (.popUpButton, nil)
        case .segmented: return (.radioGroup, nil)
        case .progress: return (.progressIndicator, nil)
        case .colorWell: return (.colorWell, nil)
        }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { super.accessibilityRole() ?? kind.role }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { super.accessibilitySubrole() ?? kind.subrole }
    override func accessibilityRoleDescription() -> String? {
        super.accessibilityRoleDescription() ?? accessibilityRole()?.description(with: accessibilitySubrole())
    }

    /// The label; for text none, unless it has another value, since text is
    /// its own value. A field with no label has its placeholder's.
    override func accessibilityLabel() -> String? {
        if let label = super.accessibilityLabel() { return label }
        let said = said
        if said.role == .text, said.value == nil { return nil }
        return said.label ?? field?.placeholderString ?? (control as? any PlatformField)?.placeholder
    }

    /// What an accessibility modifier gives as the value, or else the text
    /// of text or a field, the number of a toggle (0, 1, or 2 when mixed),
    /// slider, stepper or progress view, and the title of the item chosen in
    /// a picker. A secure field has a bullet for each character.
    override func accessibilityValue() -> Any? {
        if let value = super.accessibilityValue() { return value }
        let said = said
        if let value = said.value { return value }
        if said.role == .text { return said.label }
        switch said.toggleState {
        case .off: return NSNumber(value: 0)
        case .on: return NSNumber(value: 1)
        case .mixed: return NSNumber(value: 2)
        case .none: break
        }
        func bullets(_ text: String) -> String { String(repeating: "\u{2022}", count: text.count) }
        if let field { return field is NSSecureTextField ? bullets(field.stringValue) : field.stringValue }
        guard let control, case .control(let kind) = control.kind else { return nil }
        switch kind {
        case .toggle, .checkBox, .radioButton, .toggleButton:
            return NSNumber(value: control.value < 0 ? 2 : control.value == 0 ? 0 : 1)
        case .slider, .stepper:
            return NSNumber(value: control.value)
        case .progress:
            let isIndeterminate = (node as? _ControlLeafNode)?.leaf?.progress?.isIndeterminate ?? false
            return isIndeterminate ? nil : NSNumber(value: control.value)
        case .picker, .segmented:
            let index = Int(control.value)
            return control.items.indices.contains(index) ? control.items[index] : nil
        case .textField, .textEditor: return (control as? any PlatformField)?.text
        case .secureField: return (control as? any PlatformField).map { bullets($0.text) }
        case .button, .colorWell: return nil
        }
    }

    override func accessibilityHelp() -> String? { super.accessibilityHelp() ?? said.hint }

    override func accessibilityIdentifier() -> String {
        let identifier = super.accessibilityIdentifier()
        return identifier.isEmpty ? said.identifier ?? "" : identifier
    }

    override func isAccessibilityEnabled() -> Bool {
        super.isAccessibilityEnabled() && (field?.isEnabled ?? shown?.isEnabled ?? true)
    }

    override func isAccessibilitySelected() -> Bool { super.isAccessibilitySelected() || said.isSelected }

    override func isAccessibilityFocused() -> Bool {
        if let field { return _TextFieldLink.hasKeyboardFocus(field) }
        guard let shown else { return false }
        return shown.window?.focusedElement === shown
    }

    /// Where the platform shows the element, on the screen, scrolled and
    /// scaled as it is; empty while it is in no window.
    override func accessibilityFrame() -> NSRect {
        guard let shown, let view = node?.host?.ownerView, let window = view.window,
              let origin = view._platformElement?.convertToWindow(.zero) else { return .zero }
        let size = shown.frame.size
        let corners = [CGPoint.zero, CGPoint(x: size.width, y: 0), CGPoint(x: 0, y: size.height),
                       CGPoint(x: size.width, y: size.height)].map(shown.convertToWindow)
        let x = corners.map(\.x), y = corners.map(\.y)
        guard let left = x.min(), let right = x.max(), let top = y.min(), let bottom = y.max() else { return .zero }
        // The owner view is flipped, as the platform's coordinates are.
        let inView = NSRect(x: left - origin.x + view.bounds.minX, y: top - origin.y + view.bounds.minY,
                            width: right - left, height: bottom - top)
        return window.convertToScreen(view.convert(inView, to: nil))
    }

    override func accessibilityChildren() -> [Any]? {
        if let children = super.accessibilityChildren() { return children }
        guard let node, node.isMounted, !standsForContent else { return [] }
        return _accessibilityElements(of: node.drawingChildren, parent: self)
    }

    /// Does what assistive technology's press does: the default action an
    /// accessibility modifier gives, or else what a click does on a button,
    /// or on a control that is on or off. False for anything else, and while
    /// it is disabled.
    override func accessibilityPerformPress() -> Bool {
        guard isAccessibilityEnabled(), let node, let shown else { return false }
        for case let modifier as _AccessibilityNode in describers.reversed().map(\.node) {
            if let action = modifier.chainAttached.defaultAction {
                action()
                return true
            }
        }
        if shown.accessibility.hasAction, let action = shown.input.accessibilityActivated {
            action()
            return true
        }
        if let button = node as? any _KeyShortcutTarget {
            button.perform()
            return true
        }
        guard let control, case .control(let kind) = control.kind else { return false }
        switch kind {
        case .toggle, .checkBox, .toggleButton: control.value = control.value > 0 ? 0 : 1
        case .radioButton: control.value = 1
        default: return false
        }
        // The platform reports only what the user changes.
        control.handlers.valueChanged?(control.value)
        return true
    }
}
