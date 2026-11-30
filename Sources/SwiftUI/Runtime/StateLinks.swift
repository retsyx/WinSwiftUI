import Foundation
import WSUCombine

// The state wrappers that `CompositeNode.swift` does not link: `@AppStorage`,
// `@SceneStorage`, `@FocusState` and the focused-value readers, with the
// modifiers that feed them: `defaultAppStorage`, `focused` and the
// `focusedValue` family. The per-host side is in `DataFlow.swift`.

// MARK: - AppStorage

extension EnvironmentValues {
    private enum DefaultAppStorageKey: EnvironmentKey {
        static var defaultValue: UserDefaults? { nil }
    }

    /// The store set with `defaultAppStorage(_:)`, or nil for the standard one.
    internal var _defaultAppStorage: UserDefaults? {
        get { self[DefaultAppStorageKey.self] }
        set { self[DefaultAppStorageKey.self] = newValue }
    }
}

/// The node of `defaultAppStorage(_:)`.
@MainActor
internal final class _DefaultAppStorageNode: _ModifierNode<_DefaultAppStorageModifier> {
    override var contentEnvironment: EnvironmentValues {
        var values = environment
        values._defaultAppStorage = modifier.store
        return values
    }
}

extension _DefaultAppStorageModifier {
    @MainActor func _makeNode() -> _ViewNode { _DefaultAppStorageNode() }
}

/// Removes a notification observer when it is released.
private final class _NotificationRegistration: @unchecked Sendable {
    let token: NSObjectProtocol

    init(_ token: NSObjectProtocol) { self.token = token }

    deinit { NotificationCenter.default.removeObserver(token) }
}

/// A value in `UserDefaults`, reduced to what is needed to tell whether it
/// changed. Every type `@AppStorage` stores is hashable; anything else is
/// taken to have changed.
private enum _StoredValue: Equatable {
    case absent
    case value(AnyHashable)
    case unknown

    init(_ object: Any?) {
        if let object {
            self = (object as? AnyHashable).map { .value($0) } ?? .unknown
        } else {
            self = .absent
        }
    }

    static func == (lhs: _StoredValue, rhs: _StoredValue) -> Bool {
        switch (lhs, rhs) {
        case (.absent, .absent): return true
        case let (.value(a), .value(b)): return a == b
        default: return false
        }
    }
}

/// What a node keeps for one `@AppStorage` property: a watch on the store
/// that refreshes the node when the value under its key changes.
///
/// `UserDefaults` announces every change with `didChangeNotification`, from
/// whichever thread made it and through whichever instance, without saying
/// which key changed. The watcher compares the value under its key with the
/// one it saw last, on the main actor, so that a change to another key or a
/// write of the same value does not refresh the view.
@MainActor
internal final class _AppStorageObserver {
    let defaults: UserDefaults
    let key: String
    private weak var node: _ViewNode?
    private var stored: _StoredValue
    private var registration: _NotificationRegistration?

    init(defaults: UserDefaults, key: String, node: _ViewNode) {
        self.defaults = defaults
        self.key = key
        self.node = node
        stored = _StoredValue(defaults.object(forKey: key))
        let check: @MainActor () -> Void = { [weak self] in self?.storeDidChange() }
        let token = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { _ in _onMainActor(check) }
        registration = _NotificationRegistration(token)
    }

    private func storeDidChange() {
        let current = _StoredValue(defaults.object(forKey: key))
        guard current != stored else { return }
        stored = current
        node?.invalidate()
    }
}

extension AppStorage: _NodeLinkedProperty {
    func _link(to node: _ViewNode, storage: inout Any?) {
        _environmentStore.store = node.environment._defaultAppStorage
        let defaults = _defaults
        if let observer = storage as? _AppStorageObserver, observer.defaults === defaults, observer.key == _key {
            return
        }
        storage = _AppStorageObserver(defaults: defaults, key: _key, node: node)
    }
}

// MARK: - SceneStorage

extension SceneStorage: _NodeLinkedProperty {
    func _link(to node: _ViewNode, storage: inout Any?) {
        guard let host = node.host else { return }
        _box.storage = host.dataFlow.sceneStorage.storage(for: _key, initial: _box.storage.value, node: node)
    }
}

// MARK: - FocusState

extension FocusState: _NodeLinkedProperty {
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

/// The value focus state has when its view does not have focus: false for
/// Boolean state, nil for optional state. `FocusState` has no other kind.
private func _unfocusedValue<Value>(_ type: Value.Type) -> Value {
    if let optional = Value.self as? any _OptionalValue.Type, let none = optional._none as? Value {
        return none
    }
    if let no = false as? Value { return no }
    preconditionFailure("WinSwiftUI: focus state of type \(Value.self) has no unfocused value")
}

/// The node of `focused(_:)` and `focused(_:equals:)`: keeps a `@FocusState`
/// and the host's focus in agreement.
///
/// - When the app sets the state to the node's value, the node asks the host
///   for focus after the update; when the app changes the state away from
///   it while the node has focus, the node gives focus up.
/// - When focus moves onto the node or into its content, from the platform
///   or anywhere else, the node writes its value into the state; when focus
///   leaves, it clears the state if the state still holds its value.
/// - A node that leaves the tree with focus takes focus with it and clears
///   its state, as SwiftUI does when a focused view disappears.
///
/// The node counts as focused while the host's focus is on it or on any node
/// inside it, so that the platform can give focus to the control within.
@MainActor
internal final class _FocusedNode<Value: Hashable>: _ModifierNode<_FocusedModifier<Value>>, _FocusBinding {
    private enum Seen {
        case nothing
        case value(Value)
    }

    private var hadFocus = false
    private var seenState = Seen.nothing

    /// Whether the host's focus is on this node or inside it.
    var containsFocus: Bool {
        guard let focused = host?.focusedNode else { return false }
        return _isNode(focused, within: self)
    }

    override func didMount() {
        host?.dataFlow.register(focusBinding: self)
        host?.observeUpdates(self)
    }

    override func willUnmount() {
        // The content is unmounted first, so focus on a node inside it has
        // already been lost; validating announces that.
        host?.dataFlow.validateFocus()
        if containsFocus { host?.resignFocus() }
    }

    /// Moves focus to follow a change the app made to the state.
    override func treeDidUpdate() {
        guard let host else { return }
        host.dataFlow.validateFocus()
        let current = modifier.binding._box.value
        let previous = seenState
        seenState = .value(current)
        if case .value(let old) = previous, old == current { return }
        if current == modifier.value {
            if !containsFocus { host.requestFocus(self) }
        } else if containsFocus, case .value(let old) = previous, old == modifier.value {
            host.resignFocus()
        }
    }

    /// Writes the state to follow a move of focus.
    func focusDidMove() {
        let hasFocus = containsFocus
        guard hasFocus != hadFocus else { return }
        hadFocus = hasFocus
        let box = modifier.binding._box
        if hasFocus {
            if box.value != modifier.value { box.value = modifier.value }
        } else if box.value == modifier.value {
            box.value = _unfocusedValue(Value.self)
        }
    }
}

extension _FocusedModifier {
    @MainActor func _makeNode() -> _ViewNode { _FocusedNode<Value>() }
}

// MARK: - Focused values

/// The node of `focusedValue`, `focusedSceneValue`, `focusedObject` and
/// `focusedSceneObject`. The host gathers the values after each update in
/// which a publisher changed and whenever focus moves; see
/// `_HostDataFlow.updateFocusedValues()`.
@MainActor
internal final class _FocusedValueNode: _ModifierNode<_FocusedValueModifier>, _FocusedValuePublisher {
    var publishesForScene: Bool { modifier.scope == .scene }

    func publish(into values: inout FocusedValues) {
        modifier.write(&values)
    }

    override func modifierDidChange(from previous: _FocusedValueModifier?) {
        // The value is a closure and cannot be compared here; the host
        // compares what it writes after the update.
        host?.dataFlow.publisherDidChange()
    }

    override func didMount() {
        host?.dataFlow.register(publisher: self)
        host?.observeUpdates(self)
    }

    override func willUnmount() {
        host?.dataFlow.unregister(publisher: self)
    }

    override func treeDidUpdate() {
        host?.dataFlow.updateFocusedValuesIfNeeded()
    }
}

extension _FocusedValueModifier {
    @MainActor func _makeNode() -> _ViewNode { _FocusedValueNode() }
}

extension FocusedValue: _NodeLinkedProperty {
    func _link(to node: _ViewNode, storage: inout Any?) {
        guard let host = node.host else { return }
        _box.values = host.focusedValues
        host.dataFlow.register(reader: node)
    }
}

extension FocusedBinding: _NodeLinkedProperty {
    func _link(to node: _ViewNode, storage: inout Any?) {
        guard let host = node.host else { return }
        _box.values = host.focusedValues
        host.dataFlow.register(reader: node)
    }
}

extension FocusedObject: _NodeLinkedProperty {
    func _link(to node: _ViewNode, storage: inout Any?) {
        guard let host = node.host else { return }
        _box.values = host.focusedValues
        host.dataFlow.register(reader: node)
        // The view also refreshes when the object it shows announces a change.
        if let object = _box.values._objects[ObjectIdentifier(ObjectType.self)] as? ObjectType {
            _observe(object, for: node, storage: &storage)
        } else {
            storage = nil
        }
    }
}
