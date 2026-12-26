import Foundation
import ShimSupport
import WSUPlatform

// The accessibility modifiers, and what elements tell assistive technology.
//
// Every accessibility modifier wraps its view in an
// `AccessibilityAttachmentModifier` holding one property. Their properties
// become the `accessibility` of one platform element:
//
// - the content's own element, when the content comes down to one leaf that
//   shows itself (text, a shape, an image, a canvas): the leaf pushes its
//   default accessibility with the modifiers around it applied;
// - otherwise a container around the content's elements, owned by the
//   outermost of the modifiers written one after another.
//
// A leaf finds the modifiers that apply to it by walking up through nodes
// that own no element and hold only it; a modifier decides which case it is
// by walking down the same way. Both walks follow the same rule, so they
// agree.
//
// Where Apple's documentation is silent, these choices are made:
//
// - Of two modifiers that set the same property, the outer one wins, so that
//   a view's user can relabel it.
// - A container with no `accessibilityElement(children:)` is a group that
//   keeps its children, as `.contain` makes it.
// - `.combine` labels the container with its children's labels (and values)
//   joined by ", "; `.ignore` leaves the label to the modifiers. Either way
//   the element stands for its children (`standsForChildren`), and
//   assistive technology does not see them.
// - Shapes, colours, dividers, canvases and decorative images are hidden
//   until a label, value or hint is attached to them.
// - Traits become roles where the platform has one: button, link, header,
//   toggle, image and static text, in that order of precedence. Selected is
//   the element's selected state. The other traits have no counterpart and
//   change nothing.
// - The default action is the platform's default action, and named actions
//   are its custom actions, in the order they are written; of two with the
//   same name, the outer one is kept, in the inner one's place. The other
//   kinds (escape, magic tap, delete, show menu) have no counterpart: each
//   kind prints one line, once, and is not offered.

// MARK: - Properties

/// The accessibility properties that modifiers attach to one element.
internal struct _AttachedAccessibility {
    var label: String?
    var value: String?
    var hint: String?
    var identifier: String?
    var isHidden: Bool?
    /// Traits added and removed, in the order the modifiers apply: innermost first.
    var traitChanges: [(add: AccessibilityTraits, remove: AccessibilityTraits)] = []
    var children: AccessibilityChildBehavior?
    var defaultAction: (() -> Void)?
    /// The named actions, in the order they are written.
    var customActions: [(name: String, handler: () -> Void)] = []

    /// Applies a modifier's property over those applied so far, which are
    /// those of modifiers further in.
    mutating func apply(_ property: AccessibilityAttachmentModifier.Property) {
        switch property {
        case .label(let text): label = text._plainString
        case .value(let text): value = text._plainString.isEmpty ? nil : text._plainString
        case .hint(let text): hint = text._plainString.isEmpty ? nil : text._plainString
        case .identifier(let name): identifier = name
        case .hidden(let hidden): isHidden = hidden
        case .addTraits(let traits): traitChanges.append((traits, []))
        case .removeTraits(let traits): traitChanges.append(([], traits))
        case .element(let behavior): children = behavior
        case .action(let kind, let handler):
            switch kind._kind {
            case .default:
                defaultAction = handler
            case .named(let text):
                let name = text._plainString
                if let index = customActions.firstIndex(where: { $0.name == name }) {
                    customActions[index].handler = handler
                } else {
                    customActions.append((name, handler))
                }
            // Not offered; reported when the node took the modifier.
            case .escape, .magicTap, .delete, .showMenu:
                break
            }
        // Stopped when the node took the modifier.
        case .sortPriority: break
        }
    }

    /// Runs the named action at `index` of `customActions`, if there is one.
    func performCustomAction(at index: Int) {
        guard customActions.indices.contains(index) else { return }
        customActions[index].handler()
    }

    /// `base` with these properties applied.
    func applied(to base: PlatformAccessibility) -> PlatformAccessibility {
        var result = base
        if let label { result.label = label }
        if let value { result.value = value }
        if let hint { result.hint = hint }
        if let identifier { result.identifier = identifier }
        var traits = _traits(of: result.role)
        if result.isSelected { traits.insert(.isSelected) }
        for change in traitChanges {
            traits.formUnion(change.add)
            traits.subtract(change.remove)
        }
        result.role = _role(for: traits, otherwise: result.role)
        result.isSelected = traits.contains(.isSelected)
        // Something hidden by default is shown once it is described.
        if result.isHidden && (label != nil || value != nil || hint != nil) { result.isHidden = false }
        if let isHidden { result.isHidden = isHidden }
        if defaultAction != nil { result.hasAction = true }
        if !customActions.isEmpty { result.customActions = customActions.map(\.name) }
        if children == .ignore || children == .combine { result.standsForChildren = true }
        return result
    }
}

/// The roles that traits stand for, in order of precedence.
private let _roleTraits: [(role: AccessibilityRole, trait: AccessibilityTraits)] = [
    (.button, .isButton), (.link, .isLink), (.header, .isHeader), (.toggle, .isToggle), (.image, .isImage),
    (.text, .isStaticText),
]

/// The trait a role stands for, if any.
private func _traits(of role: AccessibilityRole) -> AccessibilityTraits {
    _roleTraits.first { $0.role == role }?.trait ?? []
}

/// The role for a set of traits: the first role a trait stands for, or else
/// `fallback` if no trait stands for it (a trait removed takes its role).
private func _role(for traits: AccessibilityTraits, otherwise fallback: AccessibilityRole) -> AccessibilityRole {
    for entry in _roleTraits where traits.contains(entry.trait) { return entry.role }
    return _roleTraits.contains { $0.role == fallback } ? .none : fallback
}

// MARK: - The modifier's node

/// The node of an accessibility modifier.
@MainActor
internal final class _AccessibilityNode: _ModifierNode<AccessibilityAttachmentModifier>, _ElementNode {
    enum Mode {
        /// Inside another accessibility modifier, which speaks for both.
        case inChain
        /// The properties go on the element of the one leaf inside.
        case leaf
        /// The properties go on a container this node owns.
        case container
    }

    private(set) var mode: Mode = .container
    private var activationIsInstalled = false
    private var customActionsAreInstalled = false

    override func modifierDidChange(from previous: AccessibilityAttachmentModifier?) {
        switch modifier._property {
        case .sortPriority:
            // The platform orders accessibility elements as the element tree
            // orders them, and the tree is in drawing order.
            unimplemented("accessibilitySortPriority(_:)")
        case .action(let kind, _):
            _reportUnofferedAction(kind)
        default:
            break
        }
    }

    override func didMount() {
        host?.observeLayout(self)
    }

    /// The tree has settled: decide where the properties go before the
    /// commit step asks.
    override func treeDidLayout() {
        let next: Mode
        if parent is _AccessibilityNode {
            next = .inChain
        } else if _soleAccessibleLeaf(under: innermostContent) != nil {
            next = .leaf
        } else {
            next = .container
        }
        if next != .container, element != nil {
            // The container leaves the platform's tree at this commit, when
            // its parent is arranged without it; a later one starts afresh.
            element = nil
            committed = _CommittedState()
            activationIsInstalled = false
            customActionsAreInstalled = false
        }
        mode = next
    }

    /// This node and the accessibility modifiers written directly inside it,
    /// outermost first.
    private var chain: [_AccessibilityNode] {
        var nodes: [_AccessibilityNode] = [self]
        while let inner = nodes[nodes.count - 1].content as? _AccessibilityNode { nodes.append(inner) }
        return nodes
    }

    /// What the chain's modifiers wrap.
    private var innermostContent: _ViewNode? { chain.last?.content }

    /// The properties of the chain, for the element it speaks for.
    var chainAttached: _AttachedAccessibility {
        var attached = _AttachedAccessibility()
        for node in chain.reversed() { attached.apply(node.modifier._property) }
        return attached
    }

    var elementFrame: CGRect? { mode == .container ? layoutBounds : nil }
    var elementHoldsContent: Bool { true }

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        platform.makeContainer()
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        let attached = chainAttached
        var base = PlatformAccessibility(role: attached.children == nil || attached.children == .contain ? .group : .none)
        if attached.children == .combine, let content = innermostContent {
            let combined = _combinedAccessibility(under: content)
            if !combined.labels.isEmpty { base.label = combined.labels.joined(separator: ", ") }
            if !combined.values.isEmpty { base.value = combined.values.joined(separator: ", ") }
        }
        var accessibility = attached.applied(to: base)
        if _isHiddenByAncestor(self) { accessibility.isHidden = true }
        if element.accessibility != accessibility { element.accessibility = accessibility }
        if attached.defaultAction != nil, !activationIsInstalled {
            element.input.accessibilityActivated = { [weak self] in self?.chainAttached.defaultAction?() }
            activationIsInstalled = true
        }
        if !attached.customActions.isEmpty, !customActionsAreInstalled {
            element.input.accessibilityAction = { [weak self] index in
                self?.chainAttached.performCustomAction(at: index)
            }
            customActionsAreInstalled = true
        }
    }

    override var debugName: String { "Accessibility" }
}

extension AccessibilityAttachmentModifier {
    @MainActor func _makeNode() -> _ViewNode { _AccessibilityNode() }
}

/// Kinds of action already reported as not offered.
@MainActor private var _reportedActions: Set<String> = []

/// Prints, once per kind, that an action of a kind the platform has no
/// counterpart for is not offered. The default action and named actions are.
@MainActor
private func _reportUnofferedAction(_ kind: AccessibilityActionKind) {
    let name: String
    switch kind._kind {
    case .default, .named: return
    case .escape: name = "escape"
    case .magicTap: name = "magic tap"
    case .delete: name = "delete"
    case .showMenu: name = "show menu"
    }
    guard !_reportedActions.contains(name) else { return }
    _reportedActions.insert(name)
    print("WinSwiftUI: the accessibility action \(name) is not offered: the platform has a default action "
        + "and named ones only")
}

// MARK: - Leaves

/// A leaf that shows itself through its own element and tells assistive
/// technology about it. Its `updateElement` calls `updateAccessibility(of:)`.
@MainActor
internal protocol _AccessibleLeaf: _ElementNode {
    /// What the element is to assistive technology when no modifier says otherwise.
    var defaultAccessibility: PlatformAccessibility { get }
}

extension _AccessibleLeaf {
    /// The modifiers that apply to this leaf's element: those around it with
    /// nothing in between that owns an element or holds more than the leaf.
    /// Nil when there are none.
    var attachedAccessibility: _AttachedAccessibility? {
        var attached = _AttachedAccessibility()
        var isFound = false
        var current = parent
        while let node = current {
            if let modifier = node as? _AccessibilityNode {
                attached.apply(modifier.modifier._property)
                isFound = true
            } else if node is any _ElementNode || node.children.count != 1 {
                break
            }
            current = node.parent
        }
        return isFound ? attached : nil
    }

    /// The leaf's accessibility with its modifiers applied. A leaf whose
    /// modifiers make a new element that ignores its children starts from
    /// nothing, not from its own default.
    var ownAccessibility: PlatformAccessibility {
        guard let attached = attachedAccessibility else { return defaultAccessibility }
        return attached.applied(to: attached.children == .ignore ? PlatformAccessibility() : defaultAccessibility)
    }

    /// Pushes the leaf's accessibility to its element when it differs from
    /// what the element has, and installs the default action's handler and
    /// the named actions' the first time there is one. The handlers find the
    /// current actions when assistive technology invokes them.
    func updateAccessibility(of element: any PlatformElement) {
        var accessibility = ownAccessibility
        if _isHiddenByAncestor(self) { accessibility.isHidden = true }
        if element.accessibility != accessibility { element.accessibility = accessibility }
        if accessibility.hasAction, element.input.accessibilityActivated == nil {
            element.input.accessibilityActivated = { [weak self] in self?.attachedAccessibility?.defaultAction?() }
        }
        if !accessibility.customActions.isEmpty, element.input.accessibilityAction == nil {
            element.input.accessibilityAction = { [weak self] index in
                self?.attachedAccessibility?.performCustomAction(at: index)
            }
        }
    }
}

extension _TextNode: _AccessibleLeaf {
    /// Text is static text, labelled with what it says.
    var defaultAccessibility: PlatformAccessibility { PlatformAccessibility(role: .text, label: string) }
}

extension _ShapeNode: _AccessibleLeaf {
    var defaultAccessibility: PlatformAccessibility { PlatformAccessibility(isHidden: true) }
}

extension _DividerNode: _AccessibleLeaf {
    var defaultAccessibility: PlatformAccessibility { PlatformAccessibility(isHidden: true) }
}

// MARK: - Walking the tree

/// The one accessible leaf `node` comes down to, through nodes that own no
/// element and hold one child, and through accessibility modifiers; nil when
/// the content holds several views or an element of another kind.
@MainActor
internal func _soleAccessibleLeaf(under node: _ViewNode?) -> (any _AccessibleLeaf)? {
    var current = node
    while let candidate = current {
        if let modifier = candidate as? _AccessibilityNode {
            current = modifier.content
            continue
        }
        if let leaf = candidate as? any _AccessibleLeaf { return leaf.elementHoldsContent ? nil : leaf }
        if candidate is any _ElementNode { return nil }
        let children = candidate.children
        guard children.count == 1 else { return nil }
        current = children[0]
    }
    return nil
}

/// Whether `node` is inside a control's label, which the control is named
/// by (ControlLabels.swift), so that assistive technology does not read it
/// on its own. An accessibility container that stands for its content
/// (`.ignore` or `.combine`) hides what is inside it through the platform
/// (`standsForChildren`), not here.
@MainActor
internal func _isHiddenByAncestor(_ node: _ViewNode) -> Bool {
    var current = node.parent
    while let ancestor = current {
        if ancestor is any _LabelOfControl { return true }
        current = ancestor.parent
    }
    return false
}

/// The labels and values of what is visible to assistive technology under
/// `node`, in view order: each accessible leaf's, and each labelled
/// accessibility container's in place of its content's.
@MainActor
internal func _combinedAccessibility(under node: _ViewNode) -> (labels: [String], values: [String]) {
    var labels: [String] = [], values: [String] = []
    func visit(_ node: _ViewNode) {
        if let leaf = node as? any _AccessibleLeaf {
            let accessibility = leaf.ownAccessibility
            guard !accessibility.isHidden else { return }
            if let label = accessibility.label, !label.isEmpty { labels.append(label) }
            if let value = accessibility.value { values.append(value) }
            return
        }
        if let modifier = node as? _AccessibilityNode, modifier.mode == .container {
            let attached = modifier.chainAttached
            if attached.isHidden == true { return }
            if let label = attached.label {
                if !label.isEmpty { labels.append(label) }
                if let value = attached.value { values.append(value) }
                return
            }
        }
        for child in node.children where !child.isLeftOut { visit(child) }
    }
    visit(node)
    return (labels, values)
}
