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

/// What a node keeps for one `@AppStorage` property: the value under its key
/// as last seen, compared again whenever the key may have changed. The node
/// refreshes only when the value really changed.
@MainActor
internal final class _AppStorageObserver {
    let defaults: UserDefaults
    let key: String
    private weak var node: _ViewNode?
    private var stored: _StoredValue

    init(defaults: UserDefaults, key: String, node: _ViewNode) {
        self.defaults = defaults
        self.key = key
        self.node = node
        stored = _StoredValue(defaults.object(forKey: key))
        _AppStorageWatch.shared.add(self)
    }

    /// Whether the node still exists, so the observer is worth keeping. A
    /// node is linked before it is mounted, so being mounted is not the test.
    var isLive: Bool { node != nil }

    /// Compares the value under the key with the one seen last, and
    /// refreshes the node if it changed.
    func check() {
        let current = _StoredValue(defaults.object(forKey: key))
        guard current != stored else { return }
        stored = current
        node?.invalidate()
    }
}

/// Watches the keys that `@AppStorage` properties of views show, for the
/// whole process.
///
/// On macOS, `UserDefaults` posts `didChangeNotification` after every change.
/// The Foundation of Windows posts nothing. So a change is found three ways:
/// - a write through any `@AppStorage` checks the observers of its key at
///   once (on the main actor; at once if the write was made there);
/// - `didChangeNotification`, should Foundation ever post it, checks all;
/// - while any observer is live, every key watched is compared twice a
///   second, which finds a change made with `UserDefaults` directly, from any
///   thread, a short while after it is made.
@MainActor
internal final class _AppStorageWatch {
    static let shared = _AppStorageWatch()

    /// How often watched values are compared when nothing announced a change.
    static let pollInterval = DispatchTimeInterval.milliseconds(500)

    private struct Entry {
        weak var observer: _AppStorageObserver?
    }

    private var entries: [Entry] = []
    private var timer: DispatchSourceTimer?
    private var registration: _NotificationRegistration?

    private init() {}

    func add(_ observer: _AppStorageObserver) {
        entries.append(Entry(observer: observer))
        if registration == nil {
            let token = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: nil, queue: nil
            ) { _ in
                _onMainActor { _AppStorageWatch.shared.checkAll() }
            }
            registration = _NotificationRegistration(token)
        }
        startPolling()
    }

    /// Checks the observers of `key`, in any store: two `UserDefaults`
    /// instances of one suite share their values.
    func check(key: String) {
        for observer in liveObservers() where observer.key == key { observer.check() }
    }

    /// Checks every observer.
    func checkAll() {
        for observer in liveObservers() { observer.check() }
    }

    /// Called after `@AppStorage` writes `key`, on whatever thread.
    nonisolated static func didWrite(key: String) {
        _onMainActor { _AppStorageWatch.shared.check(key: key) }
    }

    private func liveObservers() -> [_AppStorageObserver] {
        entries.removeAll { !($0.observer?.isLive ?? false) }
        if entries.isEmpty { stopPolling() }
        return entries.compactMap(\.observer)
    }

    private func startPolling() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.pollInterval, repeating: Self.pollInterval)
        timer.setEventHandler {
            MainActor.assumeIsolated { _AppStorageWatch.shared.checkAll() }
        }
        timer.resume()
        self.timer = timer
    }

    private func stopPolling() {
        timer?.cancel()
        timer = nil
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

    func _takeEnvironment(_ new: EnvironmentValues, after old: EnvironmentValues) -> Bool {
        _environmentStore.store = new._defaultAppStorage
        return new._defaultAppStorage !== old._defaultAppStorage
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
        guard let host, !isLeftOut else { return }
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
    private(set) var isPublishing = false

    var publishesForScene: Bool { modifier.scope == .scene }

    func publish(into values: inout FocusedValues) {
        modifier.write(&values)
    }

    override func modifierDidChange(from previous: _FocusedValueModifier?) {
        if previous == nil {
            // Registered before the content is updated, so that a reader
            // inside it sees these values from its first evaluation.
            isPublishing = true
            host?.dataFlow.register(publisher: self)
        }
        // The value is a closure and cannot be compared here; the host
        // compares what it writes after the update.
        host?.dataFlow.publisherDidChange()
    }

    override func didMount() {
        host?.observeUpdates(self)
    }

    override func willUnmount() {
        isPublishing = false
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
        host.dataFlow.updateFocusedValuesIfNeeded(sparing: node)
        _box.values = host.focusedValues
        host.dataFlow.register(reader: node)
    }
}

extension FocusedBinding: _NodeLinkedProperty {
    func _link(to node: _ViewNode, storage: inout Any?) {
        guard let host = node.host else { return }
        host.dataFlow.updateFocusedValuesIfNeeded(sparing: node)
        _box.values = host.focusedValues
        host.dataFlow.register(reader: node)
    }
}

extension FocusedObject: _NodeLinkedProperty {
    func _link(to node: _ViewNode, storage: inout Any?) {
        guard let host = node.host else { return }
        host.dataFlow.updateFocusedValuesIfNeeded(sparing: node)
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
