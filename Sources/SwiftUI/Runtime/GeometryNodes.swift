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
@MainActor
internal final class _GeometryReaderNode<Content: View>: _ViewNode {
    private var makeContent: ((GeometryProxy) -> Content)?
    private var child: _ViewNode?
    private var hasBeenLaidOut = false
    /// The frame the content was last made for.
    private var contentFrame: CGRect?

    override var children: [_ViewNode] { child.map { [$0] } ?? [] }

    override func didMount() {
        host?.observeLayout(self)
    }

    override func update(_ view: any View) {
        makeContent = (view as? GeometryReader<Content>)?.content
        if hasBeenLaidOut { evaluate() }
        // It takes what it is offered; its content says for itself what changed.
        keepsLayout = true
    }

    override func refresh() {
        if hasBeenLaidOut { evaluate() }
    }

    override func treeDidLayout() {
        if hasBeenLaidOut, contentFrame != frame { invalidate() }
    }

    private func evaluate() {
        guard let makeContent else { return }
        contentFrame = frame
        let proxy = GeometryProxy(size: frame.size, node: self)
        let content = withObservationTracking {
            makeContent(proxy)
        } onChange: { [weak self] in
            self?.invalidate()
        }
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

/// The node of `coordinateSpace(name:)`: it names the space whose origin is
/// the top-leading corner of its content.
@MainActor
internal final class _CoordinateSpaceNode: _ModifierNode<_CoordinateSpaceModifier> {
    /// The origin of the space, in the host's coordinates.
    private(set) var origin: CGPoint = .zero
    private var originPass = -1

    var name: AnyHashable { modifier.name }

    override var affectsLayout: Bool { true }
    // It notes where its content is placed; sizes and guides are the content's.
    override func layoutIsUnchanged(from previous: _CoordinateSpaceModifier) -> Bool { true }

    override func place(_ base: any _LayoutItem, at origin: CGPoint, size: CGSize) {
        // With several content items (a group), the space is the first one's.
        let pass = host?.layoutPass ?? 0
        if originPass != pass {
            originPass = pass
            self.origin = origin
        }
        base.place(at: origin, size: size)
    }
}

extension _CoordinateSpaceModifier {
    @MainActor func _makeNode() -> _ViewNode { _CoordinateSpaceNode() }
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
        var ancestor = node.parent
        while let current = ancestor {
            if let named = current as? _CoordinateSpaceNode, named.name == name {
                return global.offsetBy(dx: -named.origin.x, dy: -named.origin.y)
            }
            ancestor = current.parent
        }
        return global
    }
}
