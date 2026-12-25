import Foundation
import Observation

// GeometryReader, named coordinate spaces, and the frames a GeometryProxy
// reports.

/// The node of a `GeometryReader`.
///
/// The reader takes all the space it is offered (10 by 10 in a dimension
/// with no offer, as for any view that fills its proposal) and offers it all
/// to its content, which it places at its top-leading corner. Apple does not
/// document the placement; it is what SwiftUI has done since macOS 11.
///
/// The content is made from a proxy that knows the reader's size, so it can
/// only be made once the reader has been laid out. The first pass lays out a
/// reader with no content; after each layout, if the reader's frame is not
/// the one its content was made for, the node invalidates itself and the
/// host runs one more pass, in which the content is made for the new frame
/// and laid out. A pass whose layout leaves the frame unchanged ends there.
/// The content is made again as well when a coordinate space it asked the
/// proxy about has moved or changed size since: a scroll view may be resized,
/// or an ancestor move, with the reader where it was.
@MainActor
internal final class _GeometryReaderNode<Content: View>: _ViewNode, _GeometryReadingNode {
    private var makeContent: ((GeometryProxy) -> Content)?
    /// The content last made.
    private var content: Content?
    private var child: _ViewNode?
    private var hasBeenLaidOut = false
    /// The frame the content was last made for.
    private var contentFrame: CGRect?
    /// What the content was told of coordinate spaces.
    private var reads: [_GeometryRead] = []

    override var children: [_ViewNode] { child.map { [$0] } ?? [] }
    override var passesOnItsValue: Bool { true }
    // Its size is what it is offered.
    override var hasLayoutOfItsOwn: Bool { false }
    override var layoutIgnoresContent: Bool { true }

    override func didMount() {
        host?.observeLayout(self)
    }

    override func update(_ view: any View) {
        if takesOnlyEnvironment, let content {
            child = reconcile(child, with: content, environment: environment)
            return
        }
        takingNewValue {
            makeContent = (view as? GeometryReader<Content>)?.content
            if hasBeenLaidOut { evaluate() }
        }
    }

    override func refresh() {
        if hasBeenLaidOut { evaluate() }
    }

    override func treeDidLayout() {
        guard hasBeenLaidOut else { return }
        if contentFrame != frame || reads.contains(where: { $0.isStale(for: self) }) { invalidate() }
    }

    func note(_ read: _GeometryRead) {
        // What an action reads later, outside an update, makes nothing.
        guard host?.isUpdating == true else { return }
        reads.removeAll { $0.question == read.question }
        reads.append(read)
    }

    private func evaluate() {
        guard let makeContent else { return }
        contentFrame = frame
        reads = []
        let proxy = GeometryProxy(size: frame.size, node: self)
        let content = withObservationTracking {
            makeContent(proxy)
        } onChange: { [weak self] in
            self?.invalidate()
        }
        self.content = content
        child = reconcile(child, with: content, environment: environment)
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    override func place(at origin: CGPoint, size: CGSize) {
        super.place(at: origin, size: size)
        hasBeenLaidOut = true
        var items: [any _LayoutItem] = []
        child?.appendItems(to: &items)
        for item in items {
            item.place(at: origin, size: item.sizeThatFits(ProposedViewSize(size)))
        }
    }

    override var debugName: String { "GeometryReader" }
}

extension GeometryReader {
    @MainActor func _makeNode() -> _ViewNode { _GeometryReaderNode<Content>() }
}

/// What a `GeometryProxy` was asked of a coordinate space, and its answer.
internal struct _GeometryRead {
    enum Question: Equatable {
        case frame(CoordinateSpace)
        case bounds(CoordinateSpace)
    }

    var question: Question
    var answer: CGRect?

    /// Whether the answer would be another now.
    @MainActor func isStale(for node: _ViewNode) -> Bool {
        switch question {
        case .frame(let space): return answer != _frame(of: node, size: node.frame.size, in: space)
        case .bounds(let space): return answer != _bounds(of: space, for: node)
        }
    }
}

/// A node whose content depends on what its `GeometryProxy` answers.
@MainActor
internal protocol _GeometryReadingNode: _ViewNode {
    func note(_ read: _GeometryRead)
}

/// The node of `coordinateSpace(name:)`: it names the space whose origin is
/// the top-leading corner of its content.
@MainActor
internal final class _CoordinateSpaceNode: _ModifierNode<_CoordinateSpaceModifier> {
    /// The rectangle of the space, in the host's coordinates.
    private(set) var bounds: CGRect = .zero
    private var boundsPass = -1

    var name: AnyHashable { modifier.name }

    override var affectsLayout: Bool { true }
    // It notes where its content is placed; sizes and guides are the content's.
    override func layoutIsUnchanged(from previous: _CoordinateSpaceModifier) -> Bool { true }

    override func place(_ base: any _LayoutItem, at origin: CGPoint, size: CGSize) {
        // With several content items (a group), the space is the first one's.
        let pass = host?.layoutPass ?? 0
        if boundsPass != pass {
            boundsPass = pass
            bounds = CGRect(origin: origin, size: size)
        }
        base.place(at: origin, size: size)
    }
}

extension _CoordinateSpaceModifier {
    @MainActor func _makeNode() -> _ViewNode { _CoordinateSpaceNode() }
}

/// The name of the coordinate space a scroll view has by itself: its visible
/// area. With an axis, only a scroll view that scrolls along it has the space.
internal struct _ScrollViewSpaceName: Hashable {
    var axis: Axis?
}

/// The rectangle, in the host's coordinates, of the coordinate space of a
/// name around a node, from the nearest ancestor that has it; nil when none
/// does.
@MainActor
private func _rectangle(ofSpace name: AnyHashable, around node: _ViewNode) -> CGRect? {
    let scrollViewSpace = name.base as? _ScrollViewSpaceName
    var ancestor = node.parent
    while let current = ancestor {
        if let scrollViewSpace {
            if let scrollView = current as? any _ScrollableNode,
               scrollViewSpace.axis.map({ scrollView.axes.contains($0 == .horizontal ? .horizontal : .vertical) }) ?? true {
                return scrollView.frame
            }
        } else if let named = current as? _CoordinateSpaceNode, named.name == name {
            return named.bounds
        }
        ancestor = current.parent
    }
    return nil
}

/// The bounds of a coordinate space in the coordinates of a node inside it;
/// nil when no ancestor of the node has the space.
@MainActor
internal func _bounds(of space: CoordinateSpace, for node: _ViewNode) -> CGRect? {
    guard case .named(let name) = space, let rectangle = _rectangle(ofSpace: name, around: node) else { return nil }
    return rectangle.offsetBy(dx: -node.frame.minX, dy: -node.frame.minY)
}

/// The frame of a node of size `size` in a coordinate space. The global space
/// is the host's: the window's content, for a window's host. A named space
/// is the nearest ancestor of that name; when there is none, SwiftUI's
/// behaviour is not documented, and the global space is used.
@MainActor
internal func _frame(of node: _ViewNode, size: CGSize, in space: CoordinateSpace) -> CGRect {
    let global = CGRect(origin: node.frame.origin, size: size)
    switch space {
    case .local:
        return CGRect(origin: .zero, size: size)
    case .global:
        return global
    case .named(let name):
        guard let rectangle = _rectangle(ofSpace: name, around: node) else { return global }
        return global.offsetBy(dx: -rectangle.minX, dy: -rectangle.minY)
    }
}
