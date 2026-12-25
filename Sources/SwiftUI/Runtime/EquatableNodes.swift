import Foundation

// `EquatableView`, and updates that bring a new environment and nothing else.
//
// The runtime updates everything under a view whose value is made again,
// because it does not prove a child unchanged. An `EquatableView` is where the
// app proves it: when its new value equals the one its content was made from,
// the update stops there. What is under it is still updated by what it reads
// itself, since a node with changed state or an observed change is refreshed
// on its own, wherever it is.
//
// The environment is the one thing that comes to those nodes from above
// besides the value, so an equal value leaves two cases:
//
// - The environment is the same too, compared value by value
//   (`_isSameEnvironmentValue`). Nothing under the node is visited.
// - Something in it changed: a font, a colour scheme, or an action, which is
//   a new closure each time the body that sets it runs. The environment then
//   goes down the tree by itself (`_ViewHost.updatesOnlyEnvironment`). Every
//   node takes it, but a body is evaluated again only if what an
//   `@Environment` property of its view reads has changed; otherwise the node
//   gives its child the body it already has.
//
// A node that makes its children's values from its environment (a control from
// its style, a label from its axis) ends the second kind of update for them:
// their values may be new. The nodes that do not say so with
// `passesOnItsValue`.

/// The node of an `EquatableView`.
@MainActor
internal final class _EquatableNode<Content: Equatable & View>: _ForwardingNode {
    /// The value the content was made from.
    private var content: Content?
    /// The environment the content was last given.
    private var contentEnvironment = EnvironmentValues()
    /// What the bindings stored in `content` read when it was taken. A view's
    /// `==` cannot say that a binding's value changed, as both views' bindings
    /// read the new one.
    private var bindingValues: [Any] = []

    override var passesOnItsValue: Bool { true }

    override func update(_ view: any View) {
        guard let value = (view as? EquatableView<Content>)?.content else { return }
        guard let content, child != nil, content == value, bindingsAreUnchanged(in: value) else {
            takingNewValue {
                content = value
                bindingValues = _bindingValues(of: value)
                contentEnvironment = environment
                child = reconcile(child, with: value, environment: environment)
            }
            return
        }
        guard let host, !host.isSameEnvironment(contentEnvironment, environment) else { return }
        contentEnvironment = environment
        host.updatingOnlyEnvironment {
            child = reconcile(child, with: content, environment: environment)
        }
    }

    private func bindingsAreUnchanged(in value: Content) -> Bool {
        if bindingValues.isEmpty { return true }
        let current = _bindingValues(of: value)
        return current.count == bindingValues.count && zip(bindingValues, current).allSatisfy { _isSameEnvironmentValue($0, $1) }
    }

    override var debugName: String { "EquatableView" }
}

extension EquatableView {
    @MainActor func _makeNode() -> _ViewNode { _EquatableNode<Content>() }
}

/// What the bindings stored in a view read now, in declaration order.
private func _bindingValues(of view: Any) -> [Any] {
    Mirror(reflecting: view).children.compactMap { ($0.value as? any _AnyBindingValue)?._currentValue }
}

// MARK: - Comparing environments

extension EnvironmentValues {
    /// Whether every value of the two is the same, as far as can be told.
    internal func _isSame(as other: EnvironmentValues) -> Bool {
        if _isSameInMemory(self, other) { return true }
        guard _values.count == other._values.count, _objects.count == other._objects.count else { return false }
        for (key, object) in _objects where other._objects[key] !== object { return false }
        for (key, value) in _values {
            guard let theirs = other._values[key], _isSameEnvironmentValue(value, theirs) else { return false }
        }
        return true
    }
}

/// Gives the environment-reading properties stored in `value` (a view or a
/// modifier) the environment `new`, and returns whether what any of them
/// reads from it differs from what it read from `old`.
@MainActor
internal func _takeEnvironment(_ new: EnvironmentValues, after old: EnvironmentValues, in value: Any) -> Bool {
    var isChanged = false
    for child in Mirror(reflecting: value).children {
        if let property = child.value as? any _NodeLinkedProperty {
            if property._takeEnvironment(new, after: old) { isChanged = true }
        } else if let property = child.value as? any DynamicProperty {
            if _takeEnvironment(new, after: old, in: property) { isChanged = true }
        }
    }
    return isChanged
}
