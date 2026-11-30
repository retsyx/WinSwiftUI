import Foundation
import Observation

// ScrollView and ScrollViewReader.

/// A scroll view's node as the rest of the runtime sees it, without its
/// content's type.
@MainActor
internal protocol _ScrollableNode: _ViewNode {
    var axes: Axis.Set { get }
    /// The point of the content shown at the viewport's top-leading corner.
    var contentOffset: CGPoint { get }
    /// Scrolls to an offset, clamped to the content.
    func scroll(to offset: CGPoint)
}

/// The node of a `ScrollView`.
///
/// Along its scroll axes the scroll view takes the length it is offered and
/// offers its content nothing, so the content takes its ideal length. Across
/// them it offers the content its own proposal and is as long as the content.
/// Apple documents the first half; the second (the scroll view hugs its
/// content across its axes) is SwiftUI's observed behaviour, assumed here.
///
/// SwiftUI lays out several views in a scroll view as a stack along its axis:
/// a `VStack`, or an `HStack` for a scroll view that scrolls only
/// horizontally. The node puts the content in that stack.
///
/// Content shorter than the viewport along a scroll axis sits at its start;
/// across the axes it is centred.
@MainActor
internal final class _ScrollViewNode<Content: View>: _ViewNode, _ScrollableNode {
    private var stack: _ViewNode?
    private(set) var axes: Axis.Set = .vertical
    private(set) var showsIndicators = true
    private(set) var contentOffset: CGPoint = .zero
    /// The size of the content at the last layout.
    private(set) var contentSize: CGSize = .zero

    override var children: [_ViewNode] { stack.map { [$0] } ?? [] }

    override func update(_ view: any View) {
        guard let scrollView = view as? ScrollView<Content> else { return }
        axes = scrollView.axes
        showsIndicators = scrollView.showsIndicators
        let content: any View
        if axes == .horizontal {
            content = HStack { scrollView.content }
        } else {
            content = VStack { scrollView.content }
        }
        stack = reconcile(stack, with: content, environment: environment)
    }

    private func contentProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: axes.contains(.horizontal) ? nil : proposal.width,
                         height: axes.contains(.vertical) ? nil : proposal.height)
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        let content = stack?.sizeThatFits(contentProposal(proposal)) ?? .zero
        func length(_ offered: CGFloat?, content: CGFloat, scrolls: Bool) -> CGFloat {
            guard scrolls, let offered, offered.isFinite else { return content }
            return offered
        }
        return CGSize(width: length(proposal.width, content: content.width, scrolls: axes.contains(.horizontal)),
                      height: length(proposal.height, content: content.height, scrolls: axes.contains(.vertical)))
    }

    override func place(at origin: CGPoint, size: CGSize) {
        super.place(at: origin, size: size)
        guard let stack else { return }
        let content = stack.sizeThatFits(contentProposal(ProposedViewSize(size)))
        contentSize = content
        contentOffset = clamped(contentOffset)
        let x = axes.contains(.horizontal) ? origin.x - contentOffset.x : origin.x + (size.width - content.width) / 2
        let y = axes.contains(.vertical) ? origin.y - contentOffset.y : origin.y + (size.height - content.height) / 2
        stack.place(at: CGPoint(x: x, y: y), size: content)
    }

    /// The offset limited to the content: from zero to the length by which
    /// the content exceeds the viewport, along the scroll axes only.
    private func clamped(_ offset: CGPoint) -> CGPoint {
        let viewport = frame.size
        let x = axes.contains(.horizontal) ? min(max(0, offset.x), max(0, contentSize.width - viewport.width)) : 0
        let y = axes.contains(.vertical) ? min(max(0, offset.y), max(0, contentSize.height - viewport.height)) : 0
        return CGPoint(x: x, y: y)
    }

    /// Scrolls the content so that `offset` is at the viewport's top-leading
    /// corner. The platform calls this when the user scrolls. The offset is
    /// clamped now to the last layout's content, and again at the next
    /// layout, which this schedules.
    func scroll(to offset: CGPoint) {
        let target = clamped(offset)
        guard target != contentOffset else { return }
        contentOffset = target
        invalidate()
    }

    override var debugName: String { "ScrollView" }
}

extension ScrollView {
    @MainActor func _makeNode() -> _ViewNode { _ScrollViewNode<Content>() }
}

// MARK: - ScrollViewReader

/// Where a `ScrollViewProxy` sends its requests: the reader's node.
internal final class _ScrollReaderTarget: _ScrollProxyTarget {
    // Weak: the node owns the proxy that holds this target, and a proxy may
    // be kept by the app after the reader is gone.
    private weak var node: _ScrollReaderNodeBase?

    init(node: _ScrollReaderNodeBase) {
        self.node = node
        super.init()
    }

    override func scrollTo(_ id: AnyHashable, anchor: UnitPoint?) {
        _onMainActor { [weak node] in node?.requestScroll(to: id, anchor: anchor) }
    }
}

/// What a reader's node does without its content's type.
@MainActor
internal class _ScrollReaderNodeBase: _ForwardingNode {
    private var pending: (id: AnyHashable, anchor: UnitPoint?)?

    override func didMount() {
        host?.observeLayout(self)
    }

    /// Asks for the scroll views inside the reader to bring the view with
    /// `id` into view after the next layout.
    func requestScroll(to id: AnyHashable, anchor: UnitPoint?) {
        guard isMounted else { return }
        pending = (id, anchor)
        // A layout is needed for the request to be seen; the refresh this
        // causes does not evaluate the content again.
        invalidate()
    }

    override func treeDidLayout() {
        guard let request = pending else { return }
        pending = nil
        var target: _ViewNode?
        walk { node in
            if target == nil, let identified = node as? any _AnyIdentityNode, identified.anyID == request.id {
                target = node
            }
        }
        // SwiftUI does nothing for an identifier it cannot find.
        guard let target, let bounds = _layoutBounds(of: target) else { return }
        // The nearest scroll view around the target, inside this reader.
        var ancestor = target.parent
        while let node = ancestor, node !== self {
            if let scrollView = node as? any _ScrollableNode {
                scrollView.scroll(to: _offset(bringing: bounds, into: scrollView, anchor: request.anchor))
                return
            }
            ancestor = node.parent
        }
    }
}

/// The offset of `scrollView` that shows `target` (a frame in the host's
/// coordinates, at the current offset) at `anchor`: the target's point at
/// the anchor meets the viewport's point at the anchor. With no anchor, the
/// scroll view moves as little as it can to show the whole target, or its
/// start when it is longer than the viewport. That is how Apple documents a
/// nil anchor.
@MainActor
internal func _offset(bringing target: CGRect, into scrollView: any _ScrollableNode, anchor: UnitPoint?) -> CGPoint {
    let viewport = scrollView.frame, current = scrollView.contentOffset
    func along(_ targetMin: CGFloat, _ targetLength: CGFloat, _ viewMin: CGFloat, _ viewLength: CGFloat,
               _ offset: CGFloat, _ unit: CGFloat?) -> CGFloat {
        if let unit {
            return offset + (targetMin + unit * targetLength) - (viewMin + unit * viewLength)
        }
        if targetMin < viewMin || targetLength > viewLength { return offset + targetMin - viewMin }
        if targetMin + targetLength > viewMin + viewLength { return offset + targetMin + targetLength - viewMin - viewLength }
        return offset
    }
    let x = scrollView.axes.contains(.horizontal)
        ? along(target.minX, target.width, viewport.minX, viewport.width, current.x, anchor?.x) : current.x
    let y = scrollView.axes.contains(.vertical)
        ? along(target.minY, target.height, viewport.minY, viewport.height, current.y, anchor?.y) : current.y
    return CGPoint(x: x, y: y)
}

/// The node of a `ScrollViewReader`: its content is made with a proxy that
/// sends scroll requests to this node.
@MainActor
internal final class _ScrollViewReaderNode<Content: View>: _ScrollReaderNodeBase {
    private var makeContent: ((ScrollViewProxy) -> Content)?
    private lazy var proxy = ScrollViewProxy(_target: _ScrollReaderTarget(node: self))
    /// Set when something the content read has changed, so that a refresh
    /// must make the content again. A refresh for a scroll request does not.
    private var contentIsStale = false

    override func update(_ view: any View) {
        makeContent = (view as? ScrollViewReader<Content>)?.content
        evaluate()
    }

    override func refresh() {
        if contentIsStale { evaluate() }
    }

    private func evaluate() {
        contentIsStale = false
        guard let makeContent else { return }
        let proxy = proxy
        // Reading an `@Observable` model while making the content subscribes
        // this node, as a body does.
        let content = withObservationTracking {
            makeContent(proxy)
        } onChange: { [weak self] in
            _onMainActor {
                self?.contentIsStale = true
                self?.invalidate()
            }
        }
        child = reconcile(child, with: content, environment: environment)
    }

    override var debugName: String { "ScrollViewReader" }
}

extension ScrollViewReader {
    @MainActor func _makeNode() -> _ViewNode { _ScrollViewReaderNode<Content>() }
}

// MARK: - Geometry of a node

/// The frame of what `node` shows, in the host's coordinates: the node's own
/// frame if it is a layout item, and otherwise the union of the frames of
/// the outermost layout items under it. A modifier's own frame is not
/// recorded (only the items it wraps are), so for `Text("a").padding()` this
/// is the text's frame, without the padding.
@MainActor
internal func _layoutBounds(of node: _ViewNode) -> CGRect? {
    var items: [any _LayoutItem] = []
    node.appendItems(to: &items)
    if items.count == 1, items[0] === node { return node.frame }
    var union: CGRect?
    for child in node.children {
        guard let bounds = _layoutBounds(of: child) else { continue }
        union = union.map { $0.union(bounds) } ?? bounds
    }
    return union
}
