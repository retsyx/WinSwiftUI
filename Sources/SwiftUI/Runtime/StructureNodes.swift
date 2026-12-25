import Foundation
import Observation

// Nodes for views that only give structure: they have no layout of their own,
// and their children's layout items join the enclosing container's list.

/// The node of a view that shows nothing.
@MainActor
internal final class _EmptyNode: _ViewNode {
    override var hasLayoutOfItsOwn: Bool { false }
    override func appendItems(to items: inout [any _LayoutItem]) {}
}

extension EmptyView {
    @MainActor func _makeNode() -> _ViewNode { _EmptyNode() }
}

/// The node of a `TupleView`: a fixed list of children.
@MainActor
internal final class _TupleNode: _ViewNode {
    private var nodes: [_ViewNode] = []
    private let read: (any View) -> [any View]

    init(read: @escaping (any View) -> [any View]) {
        self.read = read
    }

    override var children: [_ViewNode] { nodes }
    override var isStructural: Bool { true }
    override var hasLayoutOfItsOwn: Bool { false }
    override var passesOnItsValue: Bool { true }

    override func update(_ view: any View) {
        let views = read(view)
        var updated: [_ViewNode] = []
        updated.reserveCapacity(views.count)
        for (index, child) in views.enumerated() {
            updated.append(reconcile(index < nodes.count ? nodes[index] : nil, with: child, environment: environment))
        }
        // A tuple's arity is part of its type, so this only runs for a tuple
        // enumerated by reflection that changed shape.
        for stale in nodes.dropFirst(views.count) { stale.unmount() }
        nodes = updated
    }

    override func appendItems(to items: inout [any _LayoutItem]) {
        for node in nodes { node.appendItems(to: &items) }
    }
}

extension TupleView {
    @MainActor func _makeNode() -> _ViewNode {
        _TupleNode { ($0 as? TupleView<T>)?._children ?? [] }
    }
}

/// A forwarding node whose single child view is read out of the node's view.
@MainActor
internal final class _ContentNode: _ForwardingNode {
    private let read: (any View) -> (any View)?

    init(read: @escaping (any View) -> (any View)?) {
        self.read = read
    }

    override var passesOnItsValue: Bool { true }

    override func update(_ view: any View) {
        if let content = read(view) {
            child = reconcile(child, with: content, environment: environment)
        } else {
            child?.unmount()
            child = nil
        }
    }
}

extension Group where Content: View {
    @MainActor func _makeNode() -> _ViewNode {
        _ContentNode { ($0 as? Group<Content>)?._content }
    }
}

extension AnyView {
    @MainActor func _makeNode() -> _ViewNode {
        _ContentNode { ($0 as? AnyView)?._storage }
    }
}

extension Optional where Wrapped: View {
    @MainActor func _makeNode() -> _ViewNode {
        _ContentNode { view in
            guard let optional = view as? Wrapped? else { return nil }
            return optional
        }
    }
}

/// The node of an `if`/`else`. The two branches are different views even
/// when they have the same type, so switching branch replaces the child.
@MainActor
internal final class _ConditionalNode<TrueContent: View, FalseContent: View>: _ForwardingNode {
    private var showsTrueBranch: Bool?

    override var passesOnItsValue: Bool { true }

    override func update(_ view: any View) {
        guard let conditional = view as? _ConditionalContent<TrueContent, FalseContent> else { return }
        let content: any View
        let isTrue: Bool
        switch conditional._storage {
        case .trueContent(let value): content = value; isTrue = true
        case .falseContent(let value): content = value; isTrue = false
        }
        if showsTrueBranch != isTrue {
            child?.unmount()
            child = nil
            showsTrueBranch = isTrue
        }
        child = reconcile(child, with: content, environment: environment)
    }
}

extension _ConditionalContent where TrueContent: View, FalseContent: View {
    @MainActor func _makeNode() -> _ViewNode { _ConditionalNode<TrueContent, FalseContent>() }
}

/// A `ForEach`'s node seen without its types: its elements' nodes with their
/// identifiers, in order.
@MainActor
internal protocol _AnyForEachNode: _ViewNode {
    var identifiedChildren: [(id: AnyHashable, node: _ViewNode)] { get }
}

/// The node of a `ForEach`: one child per element, kept by identifier so that
/// an element that stays keeps its node, and with it its state.
@MainActor
internal final class _ForEachNode<Data: RandomAccessCollection, ID: Hashable, Content: View>: _ViewNode, _AnyForEachNode {
    private var forEach: ForEach<Data, ID, Content>?
    private var order: [ID] = []
    private var nodes: [ID: _ViewNode] = [:]

    override var children: [_ViewNode] { order.compactMap { nodes[$0] } }

    var identifiedChildren: [(id: AnyHashable, node: _ViewNode)] {
        order.compactMap { id in nodes[id].map { (AnyHashable(id), $0) } }
    }
    override var isStructural: Bool { true }
    override var passesOnItsValue: Bool { true }

    override func update(_ view: any View) {
        forEach = view as? ForEach<Data, ID, Content>
        makeElements()
    }

    /// An `@Observable` value that the content's closure read has changed.
    override func refresh() {
        makeElements()
    }

    private func makeElements() {
        guard let forEach else { return }
        var newOrder: [ID] = []
        var views: [Content] = []
        var newNodes: [ID: _ViewNode] = [:]
        newOrder.reserveCapacity(forEach.data.count)
        views.reserveCapacity(forEach.data.count)
        // The closure runs after the body that wrote it, whose observation
        // does not see what it reads: it has its own.
        withObservationTracking {
            var seen: Set<ID> = []
            for element in forEach.data {
                let id = forEach._id(element)
                // A repeated identifier would make two elements share a node.
                // The first wins; SwiftUI's behaviour here is undefined as well.
                guard seen.insert(id).inserted else { continue }
                newOrder.append(id)
                views.append(forEach.content(element))
            }
        } onChange: { [weak self] in
            self?.invalidate()
        }
        for (id, view) in zip(newOrder, views) {
            newNodes[id] = reconcile(nodes[id], with: view, environment: environment)
        }
        for (id, node) in nodes where newNodes[id] == nil { node.unmount() }
        // Elements that came or went said so themselves; elements that
        // moved change the order of the items.
        keepsLayout = newOrder == order
        order = newOrder
        nodes = newNodes
    }

    override func appendItems(to items: inout [any _LayoutItem]) {
        for id in order { nodes[id]?.appendItems(to: &items) }
    }
}

extension ForEach where Content: View {
    @MainActor func _makeNode() -> _ViewNode { _ForEachNode<Data, ID, Content>() }
}
