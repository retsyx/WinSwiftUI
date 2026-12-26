import Foundation
import WSUPlatform

// State that belongs to a whole tree rather than to one node: keyboard focus,
// the values published by the focused part of the tree, and scene storage.
// Each `_ViewHost` owns one `_HostDataFlow`.
//
// There is no real keyboard focus without the platform. Focus is modelled as
// a property of the host: a node is given it with `requestFocus(_:)` and it is
// taken away with `resignFocus()`. The `focused(_:)` nodes keep `@FocusState`
// in line with it in both directions, and the focused values follow it. The
// platform layer only has to call the same two methods when the user moves
// focus. When the app moves focus, the host moves the platform's to the
// control's element, or clears it (`moveElementFocus`). A control shown as an
// AppKit view (a text field's `NSTextField`) holds focus as its window's
// first responder instead, both ways.

/// A weak reference to a node, for lists of nodes that must not keep them alive.
@MainActor
internal struct _WeakNode {
    weak var node: _ViewNode?
    init(_ node: _ViewNode) { self.node = node }
}

extension Array where Element == _WeakNode {
    /// Adds `node` unless it is already in the list, dropping released nodes.
    @MainActor mutating func _insert(_ node: _ViewNode) {
        removeAll { $0.node == nil }
        if !contains(where: { $0.node === node }) { append(_WeakNode(node)) }
    }

    /// The nodes still alive and in a tree.
    @MainActor var _mounted: [_ViewNode] {
        compactMap { $0.node }.filter { $0.isMounted }
    }
}

/// Whether `node` is `ancestor` or lies under it.
@MainActor
internal func _isNode(_ node: _ViewNode, within ancestor: _ViewNode) -> Bool {
    var current: _ViewNode? = node
    while let candidate = current {
        if candidate === ancestor { return true }
        current = candidate.parent
    }
    return false
}

/// A node that keeps a `@FocusState` in line with the host's focus: the
/// node of `focused(_:)` and `focused(_:equals:)`.
@MainActor
internal protocol _FocusBinding: _ViewNode {
    /// Called after the host's focus moves, so that the node can write its
    /// focus state. Not called for a node that has been unmounted.
    func focusDidMove()
}

/// A node whose element is a control that can take the platform's keyboard
/// focus: a field, a button, a toggle, a slider or a picker. Its element
/// reports focus to the host (`_reportFocus`), and takes focus when the
/// host's focus moves to it or to a view around it.
@MainActor
internal protocol _FocusableControlNode: _ViewNode {
    /// Whether the control can take focus now: it is enabled.
    var acceptsElementFocus: Bool { get }

    /// Gives the control keyboard focus: the platform's focus on its
    /// element, or, for a control shown as an AppKit view, its window's
    /// first responder. Returns false, changing nothing, while the control
    /// has no element (or no view in a window) to take it; it takes it when
    /// it is next committed.
    func takeKeyboardFocus() -> Bool
}

extension _FocusableControlNode {
    func takeKeyboardFocus() -> Bool { _focusElement(of: self) }
}

/// Gives the platform's focus to `node`'s element. False when it has none yet.
@MainActor
internal func _focusElement(of node: _ViewNode) -> Bool {
    guard let element = node.element else { return false }
    if element.window?.focusedElement !== element { element.focus() }
    return true
}

/// A control that holds keyboard focus as an AppKit view does, as its
/// window's first responder, while it is shown as one: a text field shown as
/// an `NSTextField` (Runtime/TextFieldViews.swift). It reports the first
/// responder entering and leaving it to the host, as an element reports the
/// platform's focus.
@MainActor
internal protocol _ResponderControlNode: _FocusableControlNode {
    /// Makes the window first responder if the control is: the app cleared
    /// focus.
    func resignKeyboardFocus()
}

/// The first control at or under `node`, in drawing order, that can take
/// focus. Menu and picker content is not drawn and is not searched; nor is
/// what stands for a view to assistive technology.
@MainActor
internal func _firstFocusableControl(at node: _ViewNode) -> (any _FocusableControlNode)? {
    if let control = node as? any _FocusableControlNode, control.acceptsElementFocus { return control }
    if node.isLeftOut || node is any _AnyAccessibilityRepresentationNode { return nil }
    for child in node.drawingChildren {
        if let found = _firstFocusableControl(at: child) { return found }
    }
    return nil
}

/// A reference to an element that can cross to the platform's queue.
private final class _ElementReference: @unchecked Sendable {
    weak var element: (any PlatformElement)?
    init(_ element: any PlatformElement) { self.element = element }
}

/// A node that publishes focused values: the node of `focusedValue`,
/// `focusedSceneValue`, `focusedObject` and `focusedSceneObject`.
@MainActor
internal protocol _FocusedValuePublisher: _ViewNode {
    /// Whether the node is in the tree: from its first update, before it is
    /// mounted, so that readers inside it see its values when they are first
    /// evaluated, until it is unmounted.
    var isPublishing: Bool { get }
    /// Whether the values are published while the scene has focus, rather
    /// than only while the node or something inside it has focus.
    var publishesForScene: Bool { get }
    /// Writes the node's values.
    func publish(into values: inout FocusedValues)
}

@MainActor
internal final class _HostDataFlow {
    init() {}

    // MARK: Focus

    private weak var storedFocus: _ViewNode?
    /// Whether the focus nodes were last told that something has focus.
    private var announcedFocus = false
    private var focusBindings: [_WeakNode] = []

    /// The node that has focus, or nil. A node that has left the tree, or
    /// is left out of what is shown, does not keep it.
    var focusedNode: _ViewNode? {
        guard let node = storedFocus, node.isMounted, !node.isLeftOut else { return nil }
        return node
    }

    /// Called after focus moves, with the node that now has it, so that the
    /// platform layer can move the native focus to that node's element.
    var focusDidChange: ((_ViewNode?) -> Void)?

    func register(focusBinding node: any _FocusBinding) {
        focusBindings._insert(node)
    }

    /// Moves focus to `node`, or clears it, and tells everything that
    /// depends on focus.
    func setFocus(_ node: _ViewNode?) {
        if node === storedFocus, (node != nil) == announcedFocus { return }
        storedFocus = node
        announcedFocus = node != nil
        for case let binding as any _FocusBinding in focusBindings._mounted {
            binding.focusDidMove()
        }
        updateFocusedValues()
        moveElementFocus(to: node)
        focusDidChange?(node)
    }

    // MARK: Element focus

    /// The control node whose element is to take the platform's focus when
    /// it is next committed: focus moved to it before it had an element.
    weak var pendingElementFocus: _ViewNode?

    /// The element of this tree's controls that has the platform's focus, as
    /// the elements report it (`_reportFocus`); nil while none has.
    weak var focusedControlElement: (any PlatformElement)?

    /// The control of this tree that is its window's first responder, as an
    /// AppKit view, as it reports it; nil while none is.
    weak var focusedResponderControl: (any _ResponderControlNode)?

    /// Gives keyboard focus to the first control at or under `node`, in
    /// drawing order, that can take it: focus on a view bound with
    /// `focused(_:)` is focus on the control inside it. A control whose
    /// element (or AppKit view) is not in its window yet takes focus when it
    /// is committed.
    ///
    /// Clearing focus takes the platform's focus from this tree's control
    /// that has it, so that its window focuses nothing, as
    /// `NSWindow.makeFirstResponder(nil)` leaves it; a control shown as an
    /// AppKit view that is first responder hands the role to the window.
    /// Focus that is on an element of no control of this tree (the user
    /// moved it there, and the control that lost it already said so) is
    /// left alone.
    private func moveElementFocus(to node: _ViewNode?) {
        pendingElementFocus = nil
        guard let node else {
            if let element = focusedControlElement, let window = element.window, window.focusedElement === element {
                window.clearFocus()
            }
            focusedResponderControl?.resignKeyboardFocus()
            return
        }
        guard let target = _firstFocusableControl(at: node) else { return }
        if !target.takeKeyboardFocus() {
            pendingElementFocus = target
        }
    }

    /// Clears focus left on a node that has since been unmounted or left out, so that the
    /// focus state bound to it is cleared as well.
    func validateFocus() {
        if announcedFocus && focusedNode == nil { setFocus(nil) }
    }

    // MARK: Focused values

    private var publishers: [_WeakNode] = []
    private var readers: [_WeakNode] = []
    private var publishersChanged = true
    private var currentValues = FocusedValues()
    private var currentFingerprints: [_FocusedValueSlot: _FocusedValueFingerprint] = [:]

    /// Called after the focused values change, so that the scene layer can
    /// refresh what depends on them, such as commands.
    var focusedValuesDidChange: (() -> Void)?

    /// The values published by the scene and by the focused node and its
    /// ancestors.
    var focusedValues: FocusedValues { currentValues }

    func register(publisher node: any _FocusedValuePublisher) {
        publishers._insert(node)
        publishersChanged = true
    }

    /// Notes that a publisher took a new value, so that the values are
    /// gathered again after the update.
    func publisherDidChange() {
        publishersChanged = true
    }

    /// Removes a publisher that is leaving the tree. If no publisher is left
    /// to gather the values after the update, they are gathered now.
    func unregister(publisher node: any _FocusedValuePublisher) {
        publishers.removeAll { $0.node == nil || $0.node === node }
        publishersChanged = true
        if livePublishers().isEmpty { updateFocusedValues() }
    }

    private func livePublishers() -> [any _FocusedValuePublisher] {
        publishers.compactMap { $0.node as? any _FocusedValuePublisher }.filter { $0.isPublishing && !$0.isLeftOut }
    }

    /// Makes `node` refresh when the focused values change.
    func register(reader node: _ViewNode) {
        readers._insert(node)
    }

    /// Gathers the values again if a publisher changed since they were last
    /// gathered. A reader calls this before it reads, so that it reads the
    /// values of the publishers already updated; `sparing` is that reader,
    /// which needs no refresh for what it is about to read.
    func updateFocusedValuesIfNeeded(sparing reader: _ViewNode? = nil) {
        if publishersChanged { updateFocusedValues(sparing: reader) }
    }

    /// Gathers the focused values and refreshes the readers if they differ
    /// from the last ones.
    ///
    /// Scene values are applied first, then the values of the focused node's
    /// ancestors from the outermost in, so a nearer view's value wins. Apple
    /// does not say which wins between a scene value and a view value for the
    /// same key; this gives the view value.
    func updateFocusedValues(sparing spared: _ViewNode? = nil) {
        publishersChanged = false
        let focus = focusedNode
        let live = livePublishers()
        let scene = live.filter { $0.publishesForScene }
        let view = live.filter { publisher in
            !publisher.publishesForScene && focus.map { _isNode($0, within: publisher) } == true
        }
        var values = FocusedValues()
        var fingerprints: [_FocusedValueSlot: _FocusedValueFingerprint] = [:]
        for publisher in scene.sorted(by: { $0.depth < $1.depth }) + view.sorted(by: { $0.depth < $1.depth }) {
            var own = FocusedValues()
            publisher.publish(into: &own)
            let source = ObjectIdentifier(publisher)
            for (key, value) in own._values {
                values._values[key] = value
                fingerprints[.value(key)] = _FocusedValueFingerprint(value, publishedBy: source)
            }
            for (key, object) in own._objects {
                values._objects[key] = object
                fingerprints[.object(key)] = .object(ObjectIdentifier(object))
            }
        }
        currentValues = values
        guard fingerprints != currentFingerprints else { return }
        currentFingerprints = fingerprints
        for reader in readers._mounted where reader !== spared { reader.invalidate() }
        focusedValuesDidChange?()
    }

    // MARK: Scene storage

    /// The host's `@SceneStorage` values.
    let sceneStorage = _SceneStorageValues()
}

/// One entry of `FocusedValues`.
internal enum _FocusedValueSlot: Hashable {
    case value(ObjectIdentifier)
    case object(ObjectIdentifier)
}

/// What is compared to decide whether a focused value changed. Focused
/// values need not be `Equatable`: a hashable value is compared by value, an
/// object by identity, and a binding by the value it currently reads. Any
/// other value is taken to be unchanged while the same view publishes it, so
/// a reader sees a new one when focus moves to another publisher but not
/// when the same publisher changes it.
internal enum _FocusedValueFingerprint: Equatable {
    case hashable(AnyHashable)
    case object(ObjectIdentifier)
    case opaque(publisher: ObjectIdentifier)

    init(_ value: Any, publishedBy publisher: ObjectIdentifier) {
        if let binding = value as? _AnyBindingValue {
            self.init(binding._currentValue, publishedBy: publisher)
        } else if Swift.type(of: value) is AnyClass {
            self = .object(ObjectIdentifier(value as AnyObject))
        } else if let hashable = value as? AnyHashable {
            self = .hashable(hashable)
        } else {
            self = .opaque(publisher: publisher)
        }
    }
}

/// A `Binding` seen without its value type.
internal protocol _AnyBindingValue {
    var _currentValue: Any { get }
}

extension Binding: _AnyBindingValue {
    var _currentValue: Any { wrappedValue }
}

// MARK: - The host's face

extension _ViewHost {
    /// The node that has keyboard focus, or nil.
    var focusedNode: _ViewNode? { dataFlow.focusedNode }

    /// Gives keyboard focus to `node`. The platform layer calls this when the
    /// user focuses a control; `@FocusState` calls it when the app moves
    /// focus. Returns false, and changes nothing, for a node that is not
    /// mounted in this host or not shown in it.
    @discardableResult
    func requestFocus(_ node: _ViewNode) -> Bool {
        guard node.isMounted, !node.isLeftOut, node.host === self else { return false }
        dataFlow.setFocus(node)
        return true
    }

    /// Takes keyboard focus away from whatever has it.
    func resignFocus() {
        dataFlow.setFocus(nil)
    }

    /// Called by a focusable control each time it is committed: if focus
    /// moved to it before it had an element, the element takes the
    /// platform's focus now. An element committed for the first time is not
    /// in its window until the commit has arranged its parent, so it is
    /// focused from the platform's queue, just after the commit.
    func takePendingElementFocus(for node: _ViewNode, element: any PlatformElement) {
        guard dataFlow.pendingElementFocus === node else { return }
        dataFlow.pendingElementFocus = nil
        if element.window != nil {
            element.focus()
            return
        }
        let reference = _ElementReference(element)
        elementPlatform.post {
            guard let element = reference.element, element.window?.focusedElement !== element else { return }
            element.focus()
        }
    }

    /// Called by a focusable control shown as an AppKit view each time it is
    /// committed: if focus moved to it before its view was in a window, the
    /// view takes it now, if it can.
    func takePendingFocus(for node: any _FocusableControlNode) {
        guard dataFlow.pendingElementFocus === node else { return }
        if node.takeKeyboardFocus() { dataFlow.pendingElementFocus = nil }
    }

    /// Focus left `control`, as the control reports it: the host's focus is
    /// cleared if it is on the control or on a view whose control it is.
    /// Focus that has moved elsewhere in the tree already stays there.
    func controlLostFocus(_ control: any _FocusableControlNode) {
        guard let focused = focusedNode else { return }
        if focused === control || _firstFocusableControl(at: focused) === control { resignFocus() }
    }

    /// The values published by the scene and by the focused part of the tree,
    /// for `@FocusedValue`, `@FocusedBinding` and `@FocusedObject`.
    var focusedValues: FocusedValues { dataFlow.focusedValues }
}

// MARK: - Scene storage

/// The `@SceneStorage` values of one scene.
///
/// Every `@SceneStorage` property with the same key in the host shares one
/// value, and a change to it refreshes every view that shows it. The values
/// live as long as the host. Saving them across launches is the scene
/// layer's job: it reads `savedValues` and gives them back to `restore(_:)`
/// before or after the views appear.
@MainActor
internal final class _SceneStorageValues {
    private final class Entry {
        let storage: AnyObject
        let encoded: () -> Any?
        let restore: (Any) -> Bool
        var nodes: [_WeakNode] = []

        init(storage: AnyObject, encoded: @escaping () -> Any?, restore: @escaping (Any) -> Bool) {
            self.storage = storage
            self.encoded = encoded
            self.restore = restore
        }
    }

    private var entries: [String: Entry] = [:]
    /// Values restored for keys no view has asked for yet.
    private var pending: [String: Any] = [:]

    /// Called after a value changes, so that the scene layer can save.
    var valuesDidChange: (() -> Void)?

    init() {}

    /// The shared storage for `key`, made with `initial` (or the restored
    /// value) the first time. `node` is refreshed when the value changes.
    ///
    /// Apple asks that keys be unique within a scene. If two properties use
    /// one key with different types, the later one takes the key over.
    func storage<Value>(for key: String, initial: Value, node: _ViewNode) -> _StateStorage<Value> {
        if let entry = entries[key], let storage = entry.storage as? _StateStorage<Value> {
            entry.nodes._insert(node)
            return storage
        }
        let restored = pending.removeValue(forKey: key).flatMap { _sceneStorageValue($0, as: Value.self) }
        let storage = _StateStorage(restored ?? initial)
        let entry = Entry(
            storage: storage,
            encoded: { [unowned storage] in _sceneStorageEncoded(storage.value) },
            restore: { [unowned storage] raw in
                guard let value = _sceneStorageValue(raw, as: Value.self) else { return false }
                storage.value = value
                return true
            })
        storage.didChange = { [weak self, weak entry] in
            _onMainActor {
                guard let self, let entry else { return }
                for node in entry.nodes._mounted { node.invalidate() }
                self.valuesDidChange?()
            }
        }
        entry.nodes._insert(node)
        entries[key] = entry
        return storage
    }

    /// The current values, as property-list values (`Bool`, `Int`, `Double`,
    /// `String`, `URL`, `Data`), by key. A nil optional is left out.
    var savedValues: [String: Any] {
        var values = pending
        for (key, entry) in entries {
            values[key] = entry.encoded()
        }
        return values
    }

    /// Restores values saved earlier. Views already showing one of them
    /// refresh; the others take theirs when they first appear.
    func restore(_ values: [String: Any]) {
        for (key, raw) in values {
            if let entry = entries[key], entry.restore(raw) {
                for node in entry.nodes._mounted { node.invalidate() }
            } else {
                pending[key] = raw
            }
        }
    }
}

/// An optional seen without its wrapped type.
internal protocol _OptionalValue {
    var _wrapped: Any? { get }
    static var _none: Self { get }
}

extension Optional: _OptionalValue {
    var _wrapped: Any? { self.map { $0 as Any } }
    static var _none: Self { nil }
}

/// A scene storage value as a property-list value, or nil for a nil optional.
internal func _sceneStorageEncoded(_ value: Any) -> Any? {
    if let optional = value as? _OptionalValue {
        return optional._wrapped.flatMap(_sceneStorageEncoded)
    }
    if let raw = value as? any RawRepresentable {
        return raw.rawValue
    }
    return value
}

/// A value of `Value` from a saved property-list value, or nil if it is not one.
internal func _sceneStorageValue<Value>(_ raw: Any, as type: Value.Type) -> Value? {
    if let value = raw as? Value { return value }
    if let representable = Value.self as? any RawRepresentable.Type {
        return _makeRawRepresentable(representable, from: raw) as? Value
    }
    return nil
}

private func _makeRawRepresentable<R: RawRepresentable>(_ type: R.Type, from raw: Any) -> R? {
    (raw as? R.RawValue).flatMap(R.init(rawValue:))
}
