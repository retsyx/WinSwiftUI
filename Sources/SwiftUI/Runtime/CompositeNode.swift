import Foundation
import Observation
import WSUCombine

// Nodes for views that have a `body`, and the link between a view's state
// wrappers and the node that keeps their storage.

/// A node with one child and no layout of its own: whatever items the child
/// contributes become this node's items.
@MainActor
internal class _ForwardingNode: _ViewNode {
    var child: _ViewNode?

    override var children: [_ViewNode] { child.map { [$0] } ?? [] }
    override var isStructural: Bool { true }
    override var hasLayoutOfItsOwn: Bool { false }

    override func appendItems(to items: inout [any _LayoutItem]) {
        child?.appendItems(to: &items)
    }
}

/// The node of a view with a `body`.
@MainActor
internal final class _CompositeNode<V: View>: _ForwardingNode {
    private var view: V?
    /// The body last evaluated, and the environment it was evaluated in.
    private var body: (any View)?
    private var bodyEnvironment = EnvironmentValues()
    /// Storage for the view's state wrappers, in declaration order.
    private var slots: [Any?] = []

    override var passesOnItsValue: Bool { true }

    override func update(_ newView: any View) {
        if takesOnlyEnvironment, let view, let body,
           !_takeEnvironment(environment, after: bodyEnvironment, in: view) {
            bodyEnvironment = environment
            child = reconcile(child, with: body, environment: environment)
            return
        }
        takingNewValue {
            view = newView as? V
            evaluate()
        }
    }

    override func refresh() {
        evaluate()
    }

    private func evaluate() {
        guard let view else { return }
        _linkProperties(of: view, to: self, slots: &slots)
        // Reading an `@Observable` model inside `body` subscribes this node.
        let body = withObservationTracking {
            view.body
        } onChange: { [weak self] in
            self?.invalidate()
        }
        self.body = body
        bodyEnvironment = environment
        child = reconcile(child, with: body, environment: environment)
    }

    override var debugName: String { "\(V.self)" }
}

@MainActor
internal func _makeCompositeNode<V: View>(_ view: V) -> _ViewNode {
    _CompositeNode<V>()
}

// MARK: - State wrappers

/// A property wrapper that keeps its storage in the node of the view that
/// declares it.
///
/// A view value is built afresh on every update, so its wrappers start with
/// fresh storage. Before `body` runs, the node hands each wrapper the slot it
/// holds for that property: the wrapper adopts what is there, or deposits its
/// own storage the first time.
@MainActor
internal protocol _NodeLinkedProperty {
    func _link(to node: _ViewNode, storage: inout Any?)

    /// Takes a new environment without the body that reads the property
    /// being evaluated, for what is read later, by an action, and returns
    /// whether the property reads something else from it than from `old`, so
    /// that the body has to be evaluated after all. A property that reads
    /// nothing from the environment has the default, which returns false.
    func _takeEnvironment(_ new: EnvironmentValues, after old: EnvironmentValues) -> Bool
}

extension _NodeLinkedProperty {
    func _takeEnvironment(_ new: EnvironmentValues, after old: EnvironmentValues) -> Bool { false }
}

/// Links every state wrapper stored in `value` (a view or a modifier) to
/// `node`. Wrappers are found by reflection, in declaration order, which is
/// the same on every update because the type does not change.
@MainActor
internal func _linkProperties(of value: Any, to node: _ViewNode, slots: inout [Any?]) {
    var index = 0
    _linkProperties(of: value, to: node, slots: &slots, index: &index)
}

@MainActor
private func _linkProperties(of value: Any, to node: _ViewNode, slots: inout [Any?], index: inout Int) {
    for child in Mirror(reflecting: value).children {
        if let property = child.value as? any _NodeLinkedProperty {
            if index == slots.count { slots.append(nil) }
            property._link(to: node, storage: &slots[index])
            index += 1
        } else if var property = child.value as? any DynamicProperty {
            // An app's own dynamic property: the wrappers inside it keep
            // their storage in this node as well, after which it is told
            // that `body` is about to run. Reflection reads a copy, so
            // `update()` runs on a copy. What it does through the wrappers
            // (setting state, reading the environment) is shared with the
            // original, because wrappers hold their storage by reference;
            // a change it makes to a plain stored property of its own is not
            // seen by `body`.
            _linkProperties(of: property, to: node, slots: &slots, index: &index)
            property.update()
        }
    }
}

extension State: _NodeLinkedProperty {
    func _link(to node: _ViewNode, storage: inout Any?) {
        if let existing = storage as? _StateStorage<Value> {
            _box.storage = existing
        } else {
            let fresh = _box.storage
            fresh.didChange = { [weak node] in node?.invalidate() }
            storage = fresh
        }
    }
}

extension Environment: _NodeLinkedProperty {
    func _link(to node: _ViewNode, storage: inout Any?) {
        _box.values = node.environment
    }

    func _takeEnvironment(_ new: EnvironmentValues, after old: EnvironmentValues) -> Bool {
        _box.values = new
        switch _content {
        case .keyPath(let keyPath): return !_isSameEnvironmentValue(old[keyPath: keyPath], new[keyPath: keyPath])
        case .object(let type, _): return old._objects[type] !== new._objects[type]
        }
    }
}

/// A node's subscription to one observable object.
internal final class _ObjectSubscription {
    let identity: ObjectIdentifier
    let cancellable: AnyCancellable

    init(identity: ObjectIdentifier, cancellable: AnyCancellable) {
        self.identity = identity
        self.cancellable = cancellable
    }
}

/// Makes `node` refresh whenever `object` announces a change. Keeps the
/// existing subscription when the object is the one already observed.
@MainActor
internal func _observe<Object: ObservableObject>(_ object: Object, for node: _ViewNode, storage: inout Any?) {
    let identity = ObjectIdentifier(object)
    if let existing = storage as? _ObjectSubscription, existing.identity == identity { return }
    let cancellable = object.objectWillChange.sink { [weak node] _ in node?.invalidate() }
    storage = _ObjectSubscription(identity: identity, cancellable: cancellable)
}

extension ObservedObject: _NodeLinkedProperty {
    func _link(to node: _ViewNode, storage: inout Any?) {
        _observe(wrappedValue, for: node, storage: &storage)
    }
}

extension EnvironmentObject: _NodeLinkedProperty {
    func _link(to node: _ViewNode, storage: inout Any?) {
        _box.values = node.environment
        if let object = node.environment._objects[ObjectIdentifier(ObjectType.self)] as? ObjectType {
            _observe(object, for: node, storage: &storage)
        }
    }

    func _takeEnvironment(_ new: EnvironmentValues, after old: EnvironmentValues) -> Bool {
        _box.values = new
        let type = ObjectIdentifier(ObjectType.self)
        return old._objects[type] !== new._objects[type]
    }
}

/// What a node keeps for one `@StateObject`: the object, once made, and the
/// subscription to it.
internal final class _StateObjectSlot<ObjectType> {
    let storage: _StateObjectStorage<ObjectType>
    var subscription: Any?

    init(storage: _StateObjectStorage<ObjectType>) { self.storage = storage }
}

extension StateObject: _NodeLinkedProperty {
    func _link(to node: _ViewNode, storage: inout Any?) {
        let slot = storage as? _StateObjectSlot<ObjectType> ?? _StateObjectSlot(storage: _box.storage)
        _box.storage = slot.storage
        // Reading the object makes it, the first time, just before `body` runs.
        _observe(_box.object, for: node, storage: &slot.subscription)
        storage = slot
    }
}

// MARK: - Modifiers with a body

/// `ModifiedContent` seen without its generic parameters.
internal protocol _AnyModifiedContent {
    var _anyContent: any View { get }
    var _anyModifier: Any { get }
}

extension ModifiedContent: _AnyModifiedContent where Content: View, Modifier: ViewModifier {
    var _anyContent: any View { content }
    var _anyModifier: Any { modifier }
}

extension ModifiedContent where Content: View, Modifier: ViewModifier {
    @MainActor func _makeNode() -> _ViewNode {
        if let primitive = modifier as? any _PrimitiveModifier {
            return primitive._makeNode()
        }
        return _CustomModifierNode<Modifier>()
    }
}

/// The node of content wrapped in a modifier that has a `body(content:)`.
@MainActor
internal final class _CustomModifierNode<M: ViewModifier>: _ForwardingNode {
    private var modifier: M?
    /// The view the modifier is applied to, which the placeholder in the
    /// modifier's body stands for.
    fileprivate var contentView: (any View)?
    /// The nodes of the placeholders in the modifier's body.
    fileprivate var placeholders: [_WeakNode] = []
    /// The body last evaluated, and the environment it was evaluated in.
    private var body: (any View)?
    private var bodyEnvironment = EnvironmentValues()
    private var slots: [Any?] = []

    override var passesOnItsValue: Bool { true }

    override func update(_ view: any View) {
        guard let modified = view as? any _AnyModifiedContent else { return }
        if takesOnlyEnvironment, let modifier, let body,
           !_takeEnvironment(environment, after: bodyEnvironment, in: modifier) {
            bodyEnvironment = environment
            child = reconcile(child, with: body, environment: environment)
            return
        }
        takingNewValue {
            modifier = modified._anyModifier as? M
            contentView = modified._anyContent
            evaluate()
            // A placeholder that an equatable view in the body kept from
            // being updated shows the new content all the same.
            for placeholder in placeholders._mounted where placeholder.updatedInRound != updatedInRound {
                placeholder.invalidate()
            }
        }
    }

    override func refresh() {
        evaluate()
    }

    private func evaluate() {
        guard let modifier else { return }
        _linkProperties(of: modifier, to: self, slots: &slots)
        let body = withObservationTracking {
            modifier.body(content: _ViewModifier_Content<M>())
        } onChange: { [weak self] in
            self?.invalidate()
        }
        self.body = body
        bodyEnvironment = environment
        child = reconcile(child, with: body, environment: environment)
    }

    override var debugName: String { "\(M.self)" }
}

/// The node of the `content` placeholder inside a modifier's body. It shows
/// the view that the nearest enclosing modifier of its type is applied to.
@MainActor
internal final class _ModifierContentNode<M: ViewModifier>: _ForwardingNode {
    override var passesOnItsValue: Bool { true }

    override func update(_ view: any View) { showContent() }

    /// The modifier's content changed and its body did not.
    override func refresh() { showContent() }

    private func showContent() {
        var ancestor = parent
        while let node = ancestor {
            if let owner = node as? _CustomModifierNode<M> {
                owner.placeholders._insert(self)
                if let content = owner.contentView {
                    child = reconcile(child, with: content, environment: environment)
                }
                return
            }
            ancestor = node.parent
        }
    }
}

extension _ViewModifier_Content {
    @MainActor func _makeNode() -> _ViewNode { _ModifierContentNode<Modifier>() }
}
