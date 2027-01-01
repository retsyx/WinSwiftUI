import Foundation
import WSUAppKit
import WSUPlatform

// The AppKit views that SwiftUI content is shown in.
//
// In a host that has an owner view (a hosting view, or a sheet's content
// view), some of the content is AppKit views, as on macOS: a representable's
// view, a `ScrollView`, which is an `NSScrollView` whose document view holds
// the scroll content, and each control's stand-in (StandIns.swift). Each of
// those views is a subview of its *AppKit container*: the document view of
// the nearest scroll view around it that is shown as one, or else the owner
// view. So `enclosingScrollView`, `superview`, `visibleRect`, coordinate
// conversion, hit testing and the responder chain are AppKit's own, as an
// app's code expects of them.
//
// The views' elements are AppKit's, but each view's own element is placed by
// the commit step among SwiftUI's elements, at its node's place in the
// drawing order (`NSView._elementIsPlacedByHost`); a stand-in has none. The
// commit step also keeps each container's subviews in that order, so that
// AppKit's hit testing finds the frontmost view where SwiftUI draws it in
// front.
//
// A container's coordinates and the host's differ only by the container's
// origin: the owner view and every document view are flipped, and neither is
// scaled. A view's frame in its container is its node's frame less the
// container's origin, which for a document view is where the scrolled
// document's top-left corner is, so a view inside scrolled content keeps the
// same frame however far it is scrolled.

/// A node that shows an AppKit view and hosts SwiftUI content inside it: a
/// scroll view shown as an `NSScrollView`.
///
/// The view itself is committed as a representable's is. Its content is
/// committed into `contentContainerElement`, an element that AppKit keeps in
/// the view's inside (a document view's hosted element), and the AppKit views
/// inside the content are subviews of `contentContainerView`.
@MainActor
internal protocol _AppKitContainerNode: _HostedViewNode {
    /// Whether the node is shown as its AppKit view now. When false it shows
    /// its content through elements of its own, as any other node does.
    var showsAppKitView: Bool { get }

    /// The view that the AppKit views inside the content are subviews of.
    var contentContainerView: NSView? { get }

    /// Where `contentContainerView`'s top-left corner is, in the host's
    /// coordinates, as last laid out.
    var contentContainerOrigin: CGPoint { get }

    /// The element the content's elements are children of, in
    /// `contentContainerView`'s coordinates.
    var contentContainerElement: (any PlatformElement)? { get }

    /// The children of `contentContainerElement` as the last commit arranged them.
    var committedContentChildren: [any PlatformElement] { get set }
}

/// Where an AppKit view inside a node's content goes: the view it is a
/// subview of, and that view's top-left corner in the host's coordinates.
/// Nil in a host that is in no view, where AppKit views are made and sized
/// but shown nowhere.
@MainActor
internal func _appKitContainer(of node: _ViewNode) -> (view: NSView, origin: CGPoint)? {
    var ancestor = node.parent
    while let current = ancestor {
        if let container = current as? any _AppKitContainerNode, container.showsAppKitView,
           let view = container.contentContainerView {
            return (view, container.contentContainerOrigin)
        }
        ancestor = current.parent
    }
    guard let owner = node.host?.ownerView else { return nil }
    return (owner, .zero)
}

/// Where layout last put a node, in whole pixels (`_PixelGrid`) and in the
/// coordinates of the view its own AppKit view is a subview of: that view is
/// flipped, so its coordinates are the host's moved to its origin.
@MainActor
internal func _frameInAppKitContainer(of node: _ViewNode) -> CGRect {
    let origin = _appKitContainer(of: node)?.origin ?? .zero
    let grid = _PixelGrid(origin: origin, scale: node.environment.displayScale)
    return grid.nearest(node.frame).offsetBy(dx: -origin.x, dy: -origin.y)
}

/// The AppKit views of one container met during a commit, in drawing order:
/// representables' views, scroll views and controls' stand-ins.
@MainActor
internal final class _HostedViewOrder {
    let container: NSView
    /// The container's top-left corner in the host's coordinates.
    let origin: CGPoint
    private(set) var views: [NSView] = []

    init(container: NSView, origin: CGPoint) {
        self.container = container
        self.origin = origin
    }

    func append(_ view: NSView) {
        views.append(view)
    }

    /// Gives the container's subviews that were met the order they were met
    /// in, back to front. Subviews that were not met (an app's own, say) keep
    /// their places, and nothing moves when the order is already right. A
    /// control's stand-in that was not met stands for nothing shown here any
    /// longer, and goes.
    func apply() {
        let met = Set(views.lazy.filter { $0.superview === self.container }.map(ObjectIdentifier.init))
        for case let standIn as any _StandInView in container.subviews where !met.contains(ObjectIdentifier(standIn)) {
            _StandIns.remove(standIn)
        }
        guard !met.isEmpty else { return }
        let subviews = container.subviews
        let current = subviews.filter { met.contains(ObjectIdentifier($0)) }
        let wanted = views.filter { $0.superview === container }
        if current.count == wanted.count, zip(current, wanted).allSatisfy({ $0 === $1 }) { return }
        var next = wanted.makeIterator()
        container.subviews = subviews.map { met.contains(ObjectIdentifier($0)) ? next.next() ?? $0 : $0 }
    }
}

// MARK: - The views a scroll view is shown as

/// The `NSScrollView` a SwiftUI `ScrollView` is shown as in a host that has
/// an owner view: no background and no border, as SwiftUI's has none, with a
/// clip view that tells the scroll view's node when its bounds move, and a
/// flipped document view whose hosted element holds the scroll content's
/// elements.
@MainActor
internal final class _HostingScrollView: NSScrollView {
    let clipView: _HostingClipView
    let document: _HostingDocumentView

    init() {
        clipView = _HostingClipView(frame: .zero)
        document = _HostingDocumentView(frame: .zero)
        super.init(frame: .zero)
        contentView = clipView
        drawsBackground = false
        borderType = .noBorder
        documentView = document
    }

    /// Made by SwiftUI only, never decoded from an archive.
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WinSwiftUI: a SwiftUI scroll view's NSScrollView cannot be decoded from an archive")
    }
}

/// The clip view of a SwiftUI scroll view's `NSScrollView`. Its bounds
/// origin is the scroll offset, whoever moved it: the user through the
/// platform, the app through `scroll(to:)`, or AppKit keeping it within the
/// document. It tells the scroll view's node every time.
@MainActor
internal final class _HostingClipView: NSClipView {
    /// Called after the bounds change. The node only records the new origin
    /// and asks for a pass: this can run inside SwiftUI's own layout.
    var boundsDidChange: (() -> Void)?

    override var bounds: NSRect {
        didSet { if bounds != oldValue { boundsDidChange?() } }
    }
}

/// The document view of a SwiftUI scroll view's `NSScrollView`: flipped, as
/// SwiftUI's coordinates are, and as large as the scroll content along the
/// scroll axes and the viewport across them. SwiftUI places its subviews
/// (representables' views and nested scroll views), so it arranges nothing
/// itself, as a hosting view does not.
@MainActor
internal final class _HostingDocumentView: NSView {
    override var isFlipped: Bool { true }

    override func layout() {
        needsLayout = false
    }
}
