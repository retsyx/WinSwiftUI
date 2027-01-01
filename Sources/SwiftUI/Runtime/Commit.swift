import Foundation
import WSUPlatform
import ShimSupport

// The commit step: after the tree has been updated and laid out, the
// platform's element tree is made to agree with it. See "From nodes to
// elements" in Docs/runtime-architecture.md.
//
// Most nodes own no element: they arrange, or they change the environment.
// A node owns one when it has something to show or to intercept: text, a
// shape, an image, a control, or an effect on everything under it (opacity,
// a clip, a transform). Such a node conforms to `_ElementNode`, and the rest
// follows from that one conformance.

/// A node that shows something through a platform element of its own.
@MainActor
internal protocol _ElementNode: _ViewNode {
    /// Makes the node's element. Called once, the first time the node is
    /// committed; the element lives as long as the node.
    func makeElement(_ platform: any PlatformServices) -> any PlatformElement

    /// The frame of the element in the host's coordinates, or nil while the
    /// node has nothing to show (it has not been placed).
    var elementFrame: CGRect? { get }

    /// Whether the elements of the nodes under this one go inside its
    /// element. True for a node that affects everything under it; false for
    /// a leaf, whose element holds nothing.
    var elementHoldsContent: Bool { get }

    /// The point, in the host's coordinates, that the element's own origin
    /// stands for: the elements inside it get their frames relative to this
    /// point. It is the origin of `elementFrame` for every element but one
    /// that the platform itself moves, such as the content of a scroll view,
    /// which stays where it is in its parent while layout places what is in
    /// it at the scrolled position.
    var elementContentOrigin: CGPoint? { get }

    /// Whether the commit step passes over the nodes inside the element
    /// while `committed.contentIsCurrent` holds, which the node then clears
    /// whenever one of them may have changed.
    var keepsCommittedContent: Bool { get }

    /// Pushes to the element whatever it shows that may have changed since
    /// the last commit. Called on every commit, after the element's frame
    /// is set, so it must compare with what it last pushed and push only
    /// differences: every push crosses into the platform.
    func updateElement(_ element: any PlatformElement, size: CGSize)
}

extension _ElementNode {
    /// The frame of a leaf: where layout placed the node.
    var elementFrame: CGRect? { frame }
    var elementHoldsContent: Bool { false }
    var elementContentOrigin: CGPoint? { nil }
    var keepsCommittedContent: Bool { false }
}

/// What the commit step last did for a node, so that the next commit pushes
/// only what changed.
internal struct _CommittedState {
    /// The element's frame as last set, in its parent's coordinates.
    var frame: CGRect?
    /// The element's children as last arranged, for an element that holds content.
    var children: [any PlatformElement] = []
    /// The shadow last given to a leaf's element.
    var shadow: PlatformShadow?
    /// Whether the content has been committed as it is, for a node that
    /// keeps track (`_ElementNode.keepsCommittedContent`).
    var contentIsCurrent = false
}

/// The device's pixels, as frames are put on them. SwiftUI rounds where
/// things are drawn to whole pixels, so that edges are crisp and something 30
/// points high covers 30 rows wherever it is; layout itself is not rounded.
internal struct _PixelGrid {
    /// A point that is on a pixel's corner: the corner of the host, or of a
    /// scroll view's content, which moves over the pixels as a whole.
    var origin: CGPoint
    /// Pixels per point.
    var scale: CGFloat

    /// Each edge at the nearest pixel edge. (The millionth is for sums that
    /// should be half a pixel and come out a little less.)
    func nearest(_ frame: CGRect) -> CGRect {
        func edge(_ value: CGFloat, _ start: CGFloat) -> CGFloat {
            start + ((value - start) * scale + 0.500001).rounded(.down) / scale
        }
        guard scale > 0, frame.minX.isFinite, frame.minY.isFinite, frame.maxX.isFinite, frame.maxY.isFinite else { return frame }
        let x = edge(frame.minX, origin.x), y = edge(frame.minY, origin.y)
        return CGRect(x: x, y: y, width: edge(frame.maxX, origin.x) - x, height: edge(frame.maxY, origin.y) - y)
    }

    /// The same for a text or a control, which is never made smaller than
    /// layout made it: a text a fraction too narrow would wrap.
    func nearest(ofContent frame: CGRect) -> CGRect {
        let rounded = nearest(frame)
        return CGRect(x: rounded.minX, y: rounded.minY, width: max(rounded.width, frame.width), height: max(rounded.height, frame.height))
    }
}

/// Where the commit step is in the element tree.
@MainActor
internal struct _CommitCursor {
    /// The element that elements met next are children of.
    let parent: any PlatformElement
    /// The parent's top-left corner in the host's coordinates, on the grid.
    let origin: CGPoint
    /// The pixels that the elements in the parent are put on.
    let grid: _PixelGrid
    /// The AppKit views met so far whose container is the current one
    /// (the owner view, or a scroll view's document view), back to front.
    /// Nil in a host that is in no view.
    let views: _HostedViewOrder?
    /// The children gathered so far, back to front.
    var children: [any PlatformElement] = []
    /// Whether the content here is hidden (`hidden()` above it), and so the
    /// stand-ins of the controls in it.
    var hidesStandIns = false
    /// Whether the content here takes hits: false under
    /// `allowsHitTesting(false)`, where a control's stand-in takes none.
    var standInsTakeHits = true
    /// The shadow of `shadow(color:radius:x:y:)` above the content here,
    /// which every leaf's element casts.
    var shadow: PlatformShadow?

    init(parent: any PlatformElement, origin: CGPoint, grid: _PixelGrid, views: _HostedViewOrder?) {
        self.parent = parent
        self.origin = origin
        self.grid = grid
        self.views = views
    }

    /// Takes on what `outer`, the cursor of the content around this one,
    /// says of the content, and what `node`, the node whose element this
    /// cursor is inside, adds to it.
    mutating func inherit(from outer: _CommitCursor, through node: _ViewNode?) {
        hidesStandIns = outer.hidesStandIns || node is _HiddenNode
        standInsTakeHits = outer.standInsTakeHits && (node as? _AllowsHitTestingNode)?.allowsHitTesting != false
            && !(node is any _AnyAccessibilityRepresentationNode)
        shadow = outer.shadow
    }
}

extension _ViewHost {
    /// Makes the element tree under `rootElement` agree with the node tree,
    /// and the owner view's subviews follow the drawing order. Runs at the
    /// end of `update()`, when the tree has settled.
    internal func commit() {
        guard let rootElement else { return }
        _StandIns.hostWillCommit(self, owner: ownerView)
        let views = ownerView.map { _HostedViewOrder(container: $0, origin: .zero) }
        var cursor = _CommitCursor(parent: rootElement, origin: .zero, grid: pixelGrid(from: .zero), views: views)
        commit(root, into: &cursor)
        _arrange(cursor.children, in: rootElement, replacing: &committedRootChildren)
        views?.apply()
    }

    /// The pixels of the display the host is on, counted from `origin`.
    internal func pixelGrid(from origin: CGPoint) -> _PixelGrid {
        _PixelGrid(origin: origin, scale: environment.displayScale)
    }

    private func commit(_ node: _ViewNode, into cursor: inout _CommitCursor) {
        if node.isLeftOut { return }
        // A control has its AppKit stand-in at its place in the drawing
        // order, before what it draws (Runtime/StandIns.swift). A split
        // view's is in front of its panes, for its dividers.
        if let split = node as? _SplitViewNode {
            for child in split.drawingChildren { commit(child, into: &cursor) }
            commitStandIn(of: split, in: cursor)
            return
        }
        if let control = node as? any _ControlStandInNode {
            commitStandIn(of: control, in: cursor)
        }
        if let container = node as? any _AppKitContainerNode {
            // Shown as an AppKit view now, or else as an element node.
            if container.showsAppKitView {
                commit(container, into: &cursor)
                return
            }
        } else if let hosted = node as? any _HostedViewNode, hosted.showsAppKitView {
            commit(hosted, into: &cursor)
            return
        }
        if let shadowing = node as? _ShadowNode {
            // The platform gives an element one shadow; one shadow cast over
            // another's content and shadow has nothing to draw it with.
            if cursor.shadow != nil { unimplemented("shadow(color:radius:x:y:) inside another shadow") }
            cursor.shadow = shadowing.platformShadow
            for child in node.drawingChildren { commit(child, into: &cursor) }
            cursor.shadow = nil
            return
        }
        guard let owner = node as? any _ElementNode, let frame = owner.elementFrame else {
            for child in node.drawingChildren { commit(child, into: &cursor) }
            return
        }
        let element: any PlatformElement
        if let existing = node.element {
            element = existing
        } else {
            element = owner.makeElement(elementPlatform)
            node.element = element
            _ElementOwners.record(element, madeBy: node)
        }
        cursor.children.append(element)

        let holdsText = element is any PlatformTextElement || element is any PlatformControl
        let placed = holdsText ? cursor.grid.nearest(ofContent: frame) : cursor.grid.nearest(frame)
        let local = placed.offsetBy(dx: -cursor.origin.x, dy: -cursor.origin.y)
        if node.committed.frame != local {
            element.frame = local
            node.committed.frame = local
        }
        owner.updateElement(element, size: placed.size)

        if owner.elementHoldsContent {
            if node.committed.contentIsCurrent, owner.keepsCommittedContent { return }
            let content = owner.elementContentOrigin
            var inner = _CommitCursor(parent: element, origin: content ?? placed.origin,
                                      grid: content.map(pixelGrid(from:)) ?? cursor.grid, views: cursor.views)
            inner.inherit(from: cursor, through: node)
            for child in node.drawingChildren { commit(child, into: &inner) }
            _arrange(inner.children, in: element, replacing: &node.committed.children)
            node.committed.contentIsCurrent = true
        } else {
            // What a leaf draws casts the shadow above it, if any.
            if node.committed.shadow != cursor.shadow {
                element.shadow = cursor.shadow
                node.committed.shadow = cursor.shadow
            }
            // A leaf has nothing under it; were there anything, it would be
            // drawn after the leaf, beside it.
            for child in node.drawingChildren { commit(child, into: &cursor) }
        }
    }
}

extension _ViewHost {
    /// Places the element of a representable's AppKit view, or a scroll
    /// view's `NSScrollView`. The element is AppKit's: it exists while the
    /// view is in a window, and AppKit keeps what is inside it. The commit
    /// step only puts it in its place among SwiftUI's elements and gives it
    /// its frame, and notes the view's place among its container's subviews.
    fileprivate func commit(_ node: any _HostedViewNode, into cursor: inout _CommitCursor) {
        guard let view = node.hostedView else {
            node.element = nil
            return
        }
        cursor.views?.append(view)
        node.hostedViewWillCommit(hidden: cursor.hidesStandIns, takesHits: cursor.standInsTakeHits)
        guard let element = view._platformElement else {
            node.element = nil
            return
        }
        if node.element !== element {
            // A view that left its window and came back has a new element.
            node.element = element
            _ElementOwners.record(element, madeBy: node)
            node.committed = _CommittedState()
        }
        cursor.children.append(element)
        let local = cursor.grid.nearest(node.frame).offsetBy(dx: -cursor.origin.x, dy: -cursor.origin.y)
        if node.committed.frame != local {
            element.frame = local
            node.committed.frame = local
        }
    }

    /// Commits a node shown as an AppKit view that holds SwiftUI content (a
    /// scroll view's `NSScrollView`): the view as a representable's, then
    /// the content into the element AppKit keeps inside the view, from the
    /// inside's top-left corner, with the views inside the content kept in
    /// drawing order among the inside's subviews. The content's elements
    /// are there whether or not the view is in a window yet.
    fileprivate func commit(_ node: any _AppKitContainerNode, into cursor: inout _CommitCursor) {
        commit(node as any _HostedViewNode, into: &cursor)
        guard let element = node.contentContainerElement else { return }
        let views = node.contentContainerView.map { _HostedViewOrder(container: $0, origin: node.contentContainerOrigin) }
        var inner = _CommitCursor(parent: element, origin: node.contentContainerOrigin,
                                  grid: pixelGrid(from: node.contentContainerOrigin), views: views)
        inner.inherit(from: cursor, through: nil)
        for child in node.drawingChildren { commit(child, into: &inner) }
        _arrange(inner.children, in: element, replacing: &node.committedContentChildren)
        views?.apply()
    }
}

/// Makes `parent`'s children be `children`, in that order, given that they
/// were `previous`. Elements no longer wanted are removed; the others are
/// inserted or moved only where the order differs, so a commit that changes
/// nothing touches nothing.
@MainActor
internal func _arrange(_ children: [any PlatformElement], in parent: any PlatformElement,
                       replacing previous: inout [any PlatformElement]) {
    if children.count == previous.count, zip(children, previous).allSatisfy({ $0 === $1 }) { return }
    let wanted = Set(children.map { ObjectIdentifier($0) })
    var current: [any PlatformElement] = []
    for element in previous {
        if wanted.contains(ObjectIdentifier(element)) {
            current.append(element)
        } else {
            element.removeFromParent()
        }
    }
    for (index, element) in children.enumerated() {
        if index < current.count, current[index] === element { continue }
        parent.insertChild(element, at: index)
        if let old = current.firstIndex(where: { $0 === element }) { current.remove(at: old) }
        current.insert(element, at: index)
    }
    previous = children
}

// MARK: - Measuring with the platform

/// What the runtime asks of the platform, answered by the real one: the
/// bridge when an app runs, the headless platform under test.
@MainActor
internal final class _PlatformAdapter: _Platform {
    let services: any PlatformServices

    init(_ services: any PlatformServices) {
        self.services = services
    }

    private func proposed(_ width: CGFloat?) -> CGSize {
        CGSize(width: width ?? .infinity, height: .infinity)
    }

    func measureText(_ text: _ResolvedText, width: CGFloat?) -> CGSize {
        let started = _UpdateTrace.isOn ? _UpdateTrace.now() : 0
        defer {
            if _UpdateTrace.isOn {
                _UpdateTrace.textMeasured += 1
                _UpdateTrace.textNanoseconds += _UpdateTrace.now() - started
            }
        }
        return services.measureText(text.runs, options: text.options, proposed: proposed(width))
    }

    func textBaselines(_ text: _ResolvedText, width: CGFloat?) -> (first: CGFloat, last: CGFloat) {
        let started = _UpdateTrace.isOn ? _UpdateTrace.now() : 0
        defer {
            if _UpdateTrace.isOn {
                _UpdateTrace.textMeasured += 1
                _UpdateTrace.textNanoseconds += _UpdateTrace.now() - started
            }
        }
        let baselines = services.textBaselines(text.runs, options: text.options, proposed: proposed(width))
        return (CGFloat(baselines.first), CGFloat(baselines.last))
    }

    // The forms that take a bare string are for callers that have no
    // resolved text: they measure it in the font alone.

    private func plain(_ string: String, font: Font?, lineLimit: Int?) -> _ResolvedText {
        let description = (font ?? .body)._description
        return _ResolvedText(runs: [TextRun(string, font: description, color: .black)],
                             options: TextLayoutOptions(lineLimit: lineLimit), font: font)
    }

    func measureText(_ string: String, font: Font?, lineLimit: Int?, width: CGFloat?) -> CGSize {
        measureText(plain(string, font: font, lineLimit: lineLimit), width: width)
    }

    func textBaselines(_ string: String, font: Font?, lineLimit: Int?, width: CGFloat?) -> (first: CGFloat, last: CGFloat) {
        textBaselines(plain(string, font: font, lineLimit: lineLimit), width: width)
    }
}

// MARK: - Drawing order

/// The nodes that stand for a container's items, in the order they are
/// drawn: back to front by z-index, and in view order among equals.
///
/// `content` is the container's content node. The nodes between it and the
/// items (tuples, `ForEach`, conditionals, views with a body) only give
/// structure and are looked through. Without any z-index the answer is the
/// content itself, walked in view order. A modifier around several views
/// takes the z-index of the first.
@MainActor
internal func _drawingOrder(of content: _ViewNode) -> [_ViewNode] {
    var anchors: [_ViewNode] = []
    func gather(_ node: _ViewNode) {
        if node.isStructural {
            for child in node.children { gather(child) }
        } else {
            anchors.append(node)
        }
    }
    gather(content)
    let indices = anchors.map { anchor -> Double in
        var items: [any _LayoutItem] = []
        anchor.appendItems(to: &items)
        return items.first?.zIndex ?? 0
    }
    guard indices.contains(where: { $0 != 0 }) else { return [content] }
    return anchors.indices
        .sorted { indices[$0] < indices[$1] || (indices[$0] == indices[$1] && $0 < $1) }
        .map { anchors[$0] }
}
