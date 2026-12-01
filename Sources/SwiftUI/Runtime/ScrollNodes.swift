import Foundation
import Observation
import WSUPlatform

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
///
/// On the platform a scroll view is a scroll element holding one container,
/// the content's (see `_ScrollContentNode`). The container's frame is the
/// content's size, and the content's elements are placed in it relative to
/// the content's origin, so scrolling moves the container's view of them and
/// re-places none of them. While the user scrolls, the platform owns the
/// offset: its `offsetChanged` sets `contentOffset`, which layout, `scrollTo`
/// and geometry read. An offset the app asks for goes the other way, through
/// `setOffset`. Neither echoes the other: the node ignores the platform's
/// report of an offset the node itself set, and pushes an offset only when
/// the platform's differs from the node's.
@MainActor
internal final class _ScrollViewNode<Content: View>: _ViewNode, _ScrollableNode, _ElementNode {
    private var content: _ViewNode?
    private(set) var axes: Axis.Set = .vertical
    /// Whether each axis shows its indicator: the view's `showsIndicators`,
    /// unless `scrollIndicators` hides the axis's. Apple says `visible`
    /// shows indicators within the platform's conventions, which the
    /// platform's scroll element keeps; `automatic` is the view's choice.
    private(set) var showsHorizontalIndicator = true
    private(set) var showsVerticalIndicator = true
    private(set) var contentOffset: CGPoint = .zero
    /// The size of the content at the last layout.
    private(set) var contentSize: CGSize = .zero

    /// The container the content's elements go in, made with the scroll
    /// element and kept as its only child.
    private(set) var contentElement: (any PlatformElement)?
    /// Set while the node moves the platform's offset, so that the report
    /// of that move is not taken for the user's.
    private var isSettingOffset = false
    private var pushed: (horizontal: Bool, vertical: Bool, showsHorizontal: Bool, showsVertical: Bool)?

    override var children: [_ViewNode] { content.map { [$0] } ?? [] }

    override func update(_ view: any View) {
        guard let scrollView = view as? ScrollView<Content> else { return }
        axes = scrollView.axes
        showsHorizontalIndicator = scrollView.showsIndicators && !environment.horizontalScrollIndicatorVisibility._hides
        showsVerticalIndicator = scrollView.showsIndicators && !environment.verticalScrollIndicatorVisibility._hides
        let stack: any View
        if axes == .horizontal {
            stack = HStack { scrollView.content }
        } else {
            stack = VStack { scrollView.content }
        }
        content = reconcile(content, with: _ScrollContent(stack: stack), environment: environment)
    }

    // MARK: The platform's elements

    var elementHoldsContent: Bool { true }

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        let scroll = platform.makeScroll()
        let container = platform.makeContainer()
        scroll.insertChild(container, at: 0)
        contentElement = container
        // The container is already the scroll element's child: the commit
        // step finds it arranged and leaves it in place.
        committed.children = [container]
        scroll.offsetChanged = { [weak self] offset in self?.platformDidScroll(to: offset) }
        return scroll
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        guard let scroll = element as? any PlatformScrollElement else { return }
        let horizontal = axes.contains(.horizontal), vertical = axes.contains(.vertical)
        if pushed?.horizontal != horizontal || pushed?.vertical != vertical {
            setting { scroll.setAxes(horizontal: horizontal, vertical: vertical) }
        }
        if pushed?.showsHorizontal != showsHorizontalIndicator {
            scroll.showsHorizontalIndicator = showsHorizontalIndicator
        }
        if pushed?.showsVertical != showsVerticalIndicator { scroll.showsVerticalIndicator = showsVerticalIndicator }
        pushed = (horizontal, vertical, showsHorizontalIndicator, showsVerticalIndicator)
    }

    /// Moves the platform's offset to the node's, if they differ. Called
    /// once the content's container has its size, so that the platform can
    /// scroll as far as the content reaches.
    func pushOffset() {
        guard let scroll = element as? any PlatformScrollElement, scroll.offset != contentOffset else { return }
        setting { scroll.setOffset(contentOffset, animated: false) }
    }

    private func setting(_ change: () -> Void) {
        isSettingOffset = true
        change()
        isSettingOffset = false
    }

    /// The platform moved the offset: the user scrolled.
    private func platformDidScroll(to offset: CGPoint) {
        guard !isSettingOffset, offset != contentOffset else { return }
        contentOffset = offset
        invalidate()
    }

    private func contentProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: axes.contains(.horizontal) ? nil : proposal.width,
                         height: axes.contains(.vertical) ? nil : proposal.height)
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        let content = self.content?.sizeThatFits(contentProposal(proposal)) ?? .zero
        func length(_ offered: CGFloat?, content: CGFloat, scrolls: Bool) -> CGFloat {
            guard scrolls, let offered, offered.isFinite else { return content }
            return offered
        }
        return CGSize(width: length(proposal.width, content: content.width, scrolls: axes.contains(.horizontal)),
                      height: length(proposal.height, content: content.height, scrolls: axes.contains(.vertical)))
    }

    override func place(at origin: CGPoint, size: CGSize) {
        super.place(at: origin, size: size)
        guard let node = self.content else { return }
        let content = node.sizeThatFits(contentProposal(ProposedViewSize(size)))
        contentSize = content
        contentOffset = clamped(contentOffset)
        let unscrolled = unscrolledContentOrigin(in: size)
        node.place(at: CGPoint(x: origin.x + unscrolled.x - contentOffset.x, y: origin.y + unscrolled.y - contentOffset.y),
                   size: content)
    }

    /// Where the content sits in the viewport at offset zero: at the start
    /// along the scroll axes, centred across them.
    func unscrolledContentOrigin(in viewport: CGSize) -> CGPoint {
        CGPoint(x: axes.contains(.horizontal) ? 0 : (viewport.width - contentSize.width) / 2,
                y: axes.contains(.vertical) ? 0 : (viewport.height - contentSize.height) / 2)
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

/// A scroll view's content: the stack its views are laid out in.
internal struct _ScrollContent: View, _PrimitiveView {
    typealias Body = Never
    var stack: any View

    @MainActor func _makeNode() -> _ViewNode { _ScrollContentNode() }
}

/// The node of a scroll view's content. It lays out as its stack does, and
/// owns the container in the scroll element that the content's elements go
/// in.
///
/// Layout places the content moved by the scroll offset, and everything in
/// it with it. On the platform the scroll element moves its child by the
/// offset itself, so the container sits at its unscrolled place
/// (`elementFrame`), and the content's elements are placed in it relative to
/// where layout put the content (`elementContentOrigin`): they keep the same
/// frames however far the content is scrolled, and a scroll step re-places
/// nothing.
@MainActor
internal final class _ScrollContentNode: _ViewNode, _ElementNode {
    private var stack: _ViewNode?

    override var children: [_ViewNode] { stack.map { [$0] } ?? [] }

    override func update(_ view: any View) {
        guard let content = view as? _ScrollContent else { return }
        stack = reconcile(stack, with: content.stack, environment: environment)
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        stack?.sizeThatFits(proposal) ?? .zero
    }

    override func place(at origin: CGPoint, size: CGSize) {
        super.place(at: origin, size: size)
        stack?.place(at: origin, size: size)
    }

    var elementHoldsContent: Bool { true }

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        (parent as? _AnyScrollViewNode)?.contentElement ?? platform.makeContainer()
    }

    /// The content at its unscrolled place in the viewport.
    var elementFrame: CGRect? {
        guard let scrollView = parent as? _AnyScrollViewNode else { return frame }
        let viewport = scrollView.frame
        let origin = scrollView.unscrolledContentOrigin(in: viewport.size)
        return CGRect(origin: CGPoint(x: viewport.minX + origin.x, y: viewport.minY + origin.y), size: frame.size)
    }

    /// Where layout put the content: its unscrolled place moved by the offset.
    var elementContentOrigin: CGPoint? { frame.origin }

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        // The container has its size by now, so the platform can scroll as
        // far as the content reaches.
        (parent as? _AnyScrollViewNode)?.pushOffset()
    }

    override var debugName: String { "ScrollContent" }
}

/// A scroll view's node seen by its content's node, without its content's type.
@MainActor
internal protocol _AnyScrollViewNode: _ScrollableNode {
    var contentElement: (any PlatformElement)? { get }
    func unscrolledContentOrigin(in viewport: CGSize) -> CGPoint
    func pushOffset()
}

extension _ScrollViewNode: _AnyScrollViewNode {}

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

/// The frame of what `node` shows, in the host's coordinates: the union of
/// the frames of its layout items (see `_ViewNode.layoutBounds`). For
/// `Text("a").padding()` that is the padded frame.
@MainActor
internal func _layoutBounds(of node: _ViewNode) -> CGRect? {
    node.layoutBounds
}
