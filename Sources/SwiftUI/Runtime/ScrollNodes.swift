import Foundation
import WSUAppKit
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
/// A scroll view is shown in one of two ways, chosen from the host: one
/// `measure` and one `place` serve both, and only what is shown differs.
///
/// - **As an `NSScrollView`, in a host that has an owner view** (a hosting
///   view, or a sheet's content view), as on macOS, where app code finds it
///   with `enclosingScrollView` and drives its clip view. The node makes a
///   `_HostingScrollView` and keeps it for its lifetime. AppKit owns the
///   platform's scroll element (the clip view's) and the offset, which is
///   the clip view's bounds origin; the node mirrors it in `contentOffset`.
///   Whatever moves the bounds (the user through the platform, the app with
///   `scroll(to:)`, AppKit keeping them within the document) the node records
///   the new origin and asks for a pass, nothing more, because that can
///   happen inside its own layout. An offset the node asks for itself goes
///   through the clip view's `scroll(to:)`, and the bounds change it causes
///   is not taken for anyone else's. The content's elements go in the
///   document view's hosted element, placed from the document's top-left, so
///   scrolling moves no element and no view inside.
/// - **As a scroll element of its own, in a host that is in no view** (a
///   test's host, or what one presents). The scroll element holds one
///   container, the content's (see `_ScrollContentNode`). The container's
///   frame is the content's size, and the content's elements are placed in
///   it relative to the content's origin, so scrolling moves the container's
///   view of them and re-places none of them. While the user scrolls, the
///   platform owns the offset: its `offsetChanged` sets `contentOffset`, which
///   layout, `scrollTo` and geometry read. An offset the app asks for goes
///   the other way, through `setOffset`. Neither echoes the other: the node
///   ignores the platform's report of an offset the node itself set, and
///   pushes an offset only when the platform's differs from the node's.
///
/// The mode follows the host's owner view: it is checked whenever the node
/// is updated, laid out or committed, and when the owner changes (a sheet's
/// content gets its view after it was built). A change of mode lets go of
/// what the other showed and carries the offset over.
@MainActor
internal final class _ScrollViewNode<Content: View>: _ViewNode, _ScrollableNode, _ElementNode, _AppKitContainerNode {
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
    /// Set while the node moves the offset itself, so that the report of that
    /// move (the platform's, or the clip view's bounds) is not taken for the
    /// user's or the app's.
    private var isSettingOffset = false

    // MARK: Element mode

    /// The container the content's elements go in, made with the scroll
    /// element and kept as its only child.
    private(set) var contentElement: (any PlatformElement)?
    private var pushed: (horizontal: Bool, vertical: Bool, showsHorizontal: Bool, showsVertical: Bool)?

    // MARK: AppKit mode

    /// Whether the scroll view is shown as an `NSScrollView` now.
    private(set) var showsAppKitView = false
    /// The views, made the first time the node is in AppKit mode.
    private(set) var scrollView: _HostingScrollView?
    /// The element the content's elements go in: the document view's hosted
    /// element, made each time the node enters AppKit mode.
    private(set) var contentContainerElement: (any PlatformElement)?
    var committedContentChildren: [any PlatformElement] = []
    /// The document's top-left corner in the host's coordinates.
    private(set) var contentContainerOrigin: CGPoint = .zero
    /// Set while `place` sets the views' frames: what that does to the clip
    /// view's bounds is read when it is done.
    private var isPlacing = false
    /// Set on entering AppKit mode, so that the next layout scrolls the new
    /// clip view to the offset the node had.
    private var carriesOffsetIntoClipView = false

    var hostedView: NSView? { showsAppKitView ? scrollView : nil }
    var contentContainerView: NSView? { showsAppKitView ? scrollView?.document : nil }

    override var children: [_ViewNode] { content.map { [$0] } ?? [] }
    override var passesOnItsValue: Bool { true }

    override func update(_ view: any View) {
        guard let scrollView = view as? ScrollView<Content> else { return }
        // Its size follows its axes and its content.
        keepsLayout = content != nil && axes == scrollView.axes
        axes = scrollView.axes
        showsHorizontalIndicator = scrollView.showsIndicators && !environment.horizontalScrollIndicatorVisibility._hides
        showsVerticalIndicator = scrollView.showsIndicators && !environment.verticalScrollIndicatorVisibility._hides
        // Before the content: AppKit views inside it attach to the document
        // view as they are made.
        updateMode()
        updateScrollers()
        let stack: any View
        if axes == .horizontal {
            stack = HStack { scrollView.content }
        } else {
            stack = VStack { scrollView.content }
        }
        content = reconcile(content, with: _ScrollContent(stack: stack), environment: environment)
    }

    override func willUnmount() {
        (element as? any PlatformScrollElement)?.offsetChanged = nil
        guard let view = scrollView else { return }
        scrollView = nil
        view.clipView.boundsDidChange = nil
        view._platformElementDidChange = nil
        view.removeFromSuperview()
        view.document._hostedElement = nil
        contentContainerElement = nil
    }

    // MARK: Choosing the mode

    /// Shows the scroll view as an `NSScrollView` when the host has an owner
    /// view and through elements of its own when it has none. A change lets
    /// go of what the other mode showed, which the next commit drops, and
    /// carries the offset over.
    private func updateMode() {
        let wanted = host?.ownerView != nil
        guard wanted != showsAppKitView else { return }
        (element as? any PlatformScrollElement)?.offsetChanged = nil
        element = nil
        committed = _CommittedState()
        contentElement = nil
        pushed = nil
        if let content {
            // The content's node had the element-mode container as its element.
            content.element = nil
            content.committed = _CommittedState()
        }
        showsAppKitView = wanted
        if wanted {
            let view = scrollView ?? makeScrollView()
            let container = elementPlatform.makeContainer()
            view.document._hostedElement = container
            contentContainerElement = container
            committedContentChildren = []
            carriesOffsetIntoClipView = true
            attachToAppKitContainer()
            updateScrollers()
        } else if let view = scrollView {
            view._platformElementDidChange = nil
            view.removeFromSuperview()
            view.document._hostedElement = nil
            contentContainerElement = nil
            committedContentChildren = []
        }
        host?.setNeedsLayout()
    }

    private var elementPlatform: any PlatformServices { host?.elementPlatform ?? Platform.current }

    private func makeScrollView() -> _HostingScrollView {
        let view = _HostingScrollView()
        view.clipView.boundsDidChange = { [weak self] in self?.clipViewBoundsDidChange() }
        scrollView = view
        return view
    }

    /// The host's owner view changed: the mode follows, and the scroll view
    /// goes to its container.
    func attachHostedView() {
        updateMode()
        attachToAppKitContainer()
    }

    /// AppKit shows a scroller on an axis that scrolls and shows its indicator.
    private func updateScrollers() {
        guard showsAppKitView, let view = scrollView else { return }
        let vertical = axes.contains(.vertical) && showsVerticalIndicator
        let horizontal = axes.contains(.horizontal) && showsHorizontalIndicator
        if view.hasVerticalScroller != vertical { view.hasVerticalScroller = vertical }
        if view.hasHorizontalScroller != horizontal { view.hasHorizontalScroller = horizontal }
    }

    // MARK: The platform's elements (element mode)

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
        guard !showsAppKitView, let scroll = element as? any PlatformScrollElement, scroll.offset != contentOffset else {
            return
        }
        setting { scroll.setOffset(contentOffset, animated: false) }
    }

    private func setting(_ change: () -> Void) {
        isSettingOffset = true
        change()
        isSettingOffset = false
    }

    /// The platform moved the offset: the user scrolled.
    private func platformDidScroll(to offset: CGPoint) {
        guard !showsAppKitView, !isSettingOffset, offset != contentOffset else { return }
        contentOffset = offset
        invalidate()
    }

    // MARK: The clip view (AppKit mode)

    /// The clip view's bounds moved. Called inside whatever moved them, which
    /// may be SwiftUI's own layout (an app's observer scrolling from inside
    /// a frame notification), so the node only records the new origin and
    /// asks for a pass.
    private func clipViewBoundsDidChange() {
        guard showsAppKitView, !isSettingOffset, !isPlacing, let view = scrollView else { return }
        let origin = view.clipView.bounds.origin
        guard origin != contentOffset else { return }
        contentOffset = origin
        invalidate()
    }

    /// Scrolls the clip view, and with it the platform, without taking the
    /// bounds change for anyone else's. AppKit keeps the origin within the
    /// document.
    private func scrollClipView(to offset: CGPoint) {
        guard let view = scrollView else { return }
        setting {
            view.clipView.scroll(to: NSPoint(x: offset.x, y: offset.y))
            view.reflectScrolledClipView(view.clipView)
        }
    }

    /// Sizes the document, then the scroll view, in that order, and returns
    /// the clip view's origin, which AppKit has kept within the document by
    /// then, and which an observer of the clip view may have moved again.
    /// Along a scroll axis the document is as long as the content; across
    /// one it is as long as the viewport, and SwiftUI centres the content in
    /// it, so AppKit never has anything to scroll on an axis SwiftUI does not.
    private func layOutScrollView(viewport: CGRect, content: CGSize) -> CGPoint? {
        guard showsAppKitView, let view = scrollView else { return nil }
        isPlacing = true
        defer { isPlacing = false }
        let document = NSRect(x: 0, y: 0,
                              width: axes.contains(.horizontal) ? content.width : viewport.width,
                              height: axes.contains(.vertical) ? content.height : viewport.height)
        if view.document.frame != document { view.document.frame = document }
        let containerOrigin = _appKitContainer(of: self)?.origin ?? .zero
        let frame = NSRect(x: viewport.minX - containerOrigin.x, y: viewport.minY - containerOrigin.y,
                           width: viewport.width, height: viewport.height)
        if view.frame != frame { view.frame = frame }
        view.tile()
        if carriesOffsetIntoClipView {
            carriesOffsetIntoClipView = false
            scrollClipView(to: contentOffset)
        }
        return view.clipView.bounds.origin
    }

    // MARK: Layout

    private func contentProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: axes.contains(.horizontal) ? nil : proposal.width,
                         height: axes.contains(.vertical) ? nil : proposal.height)
    }

    /// Along its axes a scroll view takes what it is offered, however much:
    /// a stack asks with an infinite offer how far each of its views can grow,
    /// and a scroll view grows further than any view with a limit.
    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        let content = self.content?.sizeThatFits(contentProposal(proposal)) ?? .zero
        func length(_ offered: CGFloat?, content: CGFloat, scrolls: Bool) -> CGFloat {
            scrolls ? offered ?? content : content
        }
        return CGSize(width: length(proposal.width, content: content.width, scrolls: axes.contains(.horizontal)),
                      height: length(proposal.height, content: content.height, scrolls: axes.contains(.vertical)))
    }

    /// The same in both modes, but that in AppKit mode the offset is the clip
    /// view's: the views are sized first, and the content is placed at the
    /// offset they show.
    override func place(at origin: CGPoint, size: CGSize) {
        super.place(at: origin, size: size)
        updateMode()
        guard let node = self.content else { return }
        let content = node.sizeThatFits(contentProposal(ProposedViewSize(size)))
        contentSize = content
        if let clipOrigin = layOutScrollView(viewport: frame, content: content) {
            contentOffset = clipOrigin
        }
        // AppKit has kept the clip view within the document; the platform
        // keeps its own offset within its content in either mode.
        contentOffset = clamped(contentOffset)
        // The document's top-left: views and elements inside it are placed
        // from here, so they keep their frames however far it is scrolled.
        contentContainerOrigin = CGPoint(x: origin.x - contentOffset.x, y: origin.y - contentOffset.y)
        let unscrolled = unscrolledContentOrigin(in: size)
        node.place(at: CGPoint(x: contentContainerOrigin.x + unscrolled.x, y: contentContainerOrigin.y + unscrolled.y),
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
    /// corner: `ScrollViewReader` calls this. The offset is clamped now to
    /// the last layout's content, and again at the next layout, which this
    /// schedules. In AppKit mode the clip view is scrolled, and the offset is
    /// what it shows.
    func scroll(to offset: CGPoint) {
        if showsAppKitView, let view = scrollView {
            scrollClipView(to: offset)
            let origin = view.clipView.bounds.origin
            guard origin != contentOffset else { return }
            contentOffset = origin
            invalidate()
            return
        }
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

/// The node of a scroll view's content. It lays out as its stack does, and,
/// while the scroll view is a scroll element of its own, owns the container
/// in the scroll element that the content's elements go in.
///
/// Layout places the content moved by the scroll offset, and everything in
/// it with it. On the platform the scroll element moves its child by the
/// offset itself, so the container sits at its unscrolled place
/// (`elementFrame`), and the content's elements are placed in it relative to
/// where layout put the content (`elementContentOrigin`): they keep the same
/// frames however far the content is scrolled, and a scroll step re-places
/// nothing.
///
/// While the scroll view is an `NSScrollView` this node has no element: the
/// content's elements go straight into the document view's container, which
/// the scroll view's node gives the commit step.
@MainActor
internal final class _ScrollContentNode: _ViewNode, _ElementNode {
    private var stack: _ViewNode?

    override var children: [_ViewNode] { stack.map { [$0] } ?? [] }
    override var passesOnItsValue: Bool { true }

    override func update(_ view: any View) {
        guard let content = view as? _ScrollContent else { return }
        stack = reconcile(stack, with: content.stack, environment: environment)
        // It is as large as its stack.
        keepsLayout = true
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

    /// The content at its unscrolled place in the viewport; nothing while the
    /// scroll view is an `NSScrollView`.
    var elementFrame: CGRect? {
        guard let scrollView = parent as? _AnyScrollViewNode else { return frame }
        if scrollView.showsAppKitView { return nil }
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
    var showsAppKitView: Bool { get }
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
    /// The host's update in which the view asked for was first looked for,
    /// and not found.
    private var searchedInUpdate: Int?

    override func didMount() {
        host?.observeLayout(self)
    }

    /// Asks for the scroll views inside the reader to bring the view with
    /// `id` into view after the next layout.
    func requestScroll(to id: AnyHashable, anchor: UnitPoint?) {
        guard isMounted else { return }
        pending = (id, anchor)
        searchedInUpdate = nil
        // A layout is needed for the request to be seen; the refresh this
        // causes does not evaluate the content again.
        invalidate()
    }

    override func treeDidLayout() {
        guard let request = pending else { return }
        var target: _ViewNode?
        walkShown { node in
            if target == nil, let identified = node as? any _AnyIdentityNode, identified.anyID == request.id {
                target = node
            }
        }
        guard let target, let bounds = _layoutBounds(of: target) else {
            // The view may be in a `GeometryReader` that makes its content
            // from this layout, for the next one of the same update. SwiftUI
            // does nothing for an identifier it cannot find.
            let update = host?.updateCount
            if searchedInUpdate == nil { searchedInUpdate = update }
            if searchedInUpdate != update { pending = nil }
            return
        }
        pending = nil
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
    /// The content last made.
    private var content: Content?
    private lazy var proxy = ScrollViewProxy(_target: _ScrollReaderTarget(node: self))
    /// Set when something the content read has changed, so that a refresh
    /// must make the content again. A refresh for a scroll request does not.
    private var contentIsStale = false
    private let reading = _ObservedReading()

    override var passesOnItsValue: Bool { true }

    override func update(_ view: any View) {
        if takesOnlyEnvironment, let content {
            child = reconcile(child, with: content, environment: environment)
            return
        }
        takingNewValue {
            makeContent = (view as? ScrollViewReader<Content>)?.content
            evaluate()
        }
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
        let content = reading.read {
            makeContent(proxy)
        } onChange: { [weak self] in
            _onMainActor {
                self?.contentIsStale = true
                self?.invalidate()
            }
        }
        self.content = content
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
