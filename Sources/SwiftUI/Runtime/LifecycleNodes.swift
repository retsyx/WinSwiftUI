import Foundation

// Nodes for the modifiers that react to the life of a view: `onAppear`,
// `onDisappear`, `task` and `onChange`. None of them changes layout. Their
// callbacks run from `didMount`, `willUnmount` and `treeDidUpdate`, never
// from `update`, as Docs/runtime-architecture.md requires.

// MARK: - onAppear and onDisappear

/// The node of `onAppear` and `onDisappear`: the appear action runs once the
/// update that mounted the node is over, the disappear action when the node
/// is unmounted. A view that its container leaves out has not appeared: the
/// actions run as it comes to be shown and as it stops being so.
///
/// The appear action does not run from `didMount` itself. A node is mounted
/// while its ancestors are still in their first update and not yet mounted,
/// and `invalidate()` ignores a node that is not mounted, so state of an
/// ancestor changed from `onAppear` would be lost. After the update the whole
/// tree is mounted; the change is then brought up to date in the same pass,
/// before layout, so the first layout already shows it, as in SwiftUI.
///
/// Assumptions, where Apple's documentation is silent:
/// - Order. Nodes are mounted children first, and unmounted children first,
///   so a child's actions run before its parent's in both directions.
///   SwiftUI allows either order between a parent and its children; this
///   runtime always runs children first.
/// - A view removed in the same update that added it never appeared, so it
///   does not disappear either.
/// - Count. The actions run once for the node, even when the content is a
///   group of several views, where SwiftUI would run them once per view.
@MainActor
internal final class _AppearanceActionNode: _ModifierNode<_AppearanceActionModifier> {
    private var hasAppeared = false

    override func didMount() {
        host?.observeUpdates(self)
    }

    override func treeDidUpdate() {
        guard hasAppeared == isLeftOut else { return }
        if isLeftOut {
            hasAppeared = false
            modifier.disappear?()
            return
        }
        hasAppeared = true
        modifier.appear?()
    }

    override func willUnmount() {
        guard hasAppeared else { return }
        // The latest value of the modifier, so the closure sees current state.
        modifier.disappear?()
    }
}

extension _AppearanceActionModifier {
    @MainActor func _makeNode() -> _ViewNode { _AppearanceActionNode() }
}

// MARK: - task

/// The node of `task(priority:_:)` and `task(id:priority:_:)`.
///
/// The task starts when the node is mounted and is cancelled when it is
/// unmounted; for a view that its container leaves out for a while, as
/// `onAppear` and `onDisappear` would run. When the identifier changes, the running task is cancelled and
/// a new one started after the update, with the action of the new view value.
/// The task is created on the main actor, so an action written in a view's
/// body runs there, as Apple documents. The runtime does not wait for a
/// cancelled task to finish before starting the next one; nor does SwiftUI.
@MainActor
internal final class _TaskNode<ID: Equatable>: _ModifierNode<_TaskModifier<ID>> {
    /// The task started last, until the node is unmounted.
    private(set) var task: Task<Void, Never>?
    private var restartPending = false

    override func modifierDidChange(from previous: _TaskModifier<ID>?) {
        // Only noted here: starting a task is a side effect, made after the update.
        if let previous, previous.id != modifier.id { restartPending = true }
    }

    override func didMount() {
        host?.observeUpdates(self)
        if !isLeftOut { start() }
    }

    override func willUnmount() {
        task?.cancel()
        task = nil
        restartPending = false
    }

    override func treeDidUpdate() {
        if isLeftOut {
            task?.cancel()
            task = nil
            restartPending = false
        } else if restartPending || task == nil {
            restartPending = false
            task?.cancel()
            start()
        }
    }

    private func start() {
        let action = modifier.action
        task = Task(priority: modifier.priority) { await action() }
    }
}

extension _TaskModifier {
    @MainActor func _makeNode() -> _ViewNode { _TaskNode<ID>() }
}

// MARK: - onReceive

/// The node of `onReceive(_:perform:)`.
///
/// The node subscribes to the publisher when it is mounted and cancels the
/// subscription when it is unmounted. Each value runs the action of the
/// latest view value, on the main thread: at once when the publisher emits
/// there, and otherwise on the main queue's next turn.
///
/// Assumption, where Apple's documentation is silent: the node keeps the
/// subscription it made for as long as it is mounted. A view's body makes a
/// new publisher value each time it runs; the later ones are not subscribed
/// to.
@MainActor
internal final class _ReceiveNode<P: Publisher>: _ModifierNode<_ReceiveModifier<P>> where P.Failure == Never {
    private var subscription: AnyCancellable?

    override func didMount() {
        let target = _ReceiveTarget(self)
        subscription = modifier.publisher.sink { value in
            let carried = _ReceivedValue(value: value)
            if Thread.isMainThread {
                MainActor.assumeIsolated { target.node?.receive(carried.value) }
            } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { target.node?.receive(carried.value) } }
            }
        }
    }

    override func willUnmount() {
        subscription?.cancel()
        subscription = nil
    }

    fileprivate func receive(_ value: P.Output) {
        guard subscription != nil else { return }
        modifier.action(value)
    }
}

/// The node a subscription delivers to, held weakly so that the
/// subscription does not keep it.
private final class _ReceiveTarget<P: Publisher>: @unchecked Sendable where P.Failure == Never {
    weak var node: _ReceiveNode<P>?
    init(_ node: _ReceiveNode<P>) { self.node = node }
}

/// A value carried to the main thread.
private struct _ReceivedValue<Value>: @unchecked Sendable {
    let value: Value
}

extension _ReceiveModifier {
    @MainActor func _makeNode() -> _ViewNode { _ReceiveNode<P>() }
}

// MARK: - onChange

/// The node of `onChange(of:initial:_:)` in all its forms.
///
/// After each update of the tree the node compares the value it was last
/// given with the value it last reported, and if they differ calls the
/// action with the old and the new value. With `initial`, the action also
/// runs after the update in which the node appears, with the initial value
/// as both old and new, as Apple documents.
///
/// Several changes within one pass are reported as one, from the value
/// before the pass to the value after it, and a value that changes and
/// changes back within a pass is not reported. The action called is the one
/// from the latest view value. Several `onChange` nodes run in the order in
/// which they appeared, which puts children before parents; Apple does not
/// document an order.
@MainActor
internal final class _ValueActionNode<Value: Equatable>: _ModifierNode<_ValueActionModifier<Value>> {
    private enum Reported {
        case nothing
        case value(Value)
    }

    private var reported = Reported.nothing

    override func didMount() {
        host?.observeUpdates(self)
    }

    override func treeDidUpdate() {
        let current = modifier.value
        switch reported {
        case .nothing:
            reported = .value(current)
            if modifier.initial { modifier.action(current, current) }
        case .value(let old):
            guard old != current else { return }
            reported = .value(current)
            modifier.action(old, current)
        }
    }
}

extension _ValueActionModifier {
    @MainActor func _makeNode() -> _ViewNode { _ValueActionNode<Value>() }
}
