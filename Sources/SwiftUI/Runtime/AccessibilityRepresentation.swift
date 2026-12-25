import Foundation
import WSUPlatform

// `accessibilityRepresentation(representation:)`: views that assistive
// technology reads in place of the view they are attached to.
//
// The view itself is hidden from assistive technology, and the
// representation is an overlay on it that is offered its size and has no
// part in layout. The platform describes to assistive technology the
// elements it has, so the represented views have elements, in a container
// that is wholly transparent and takes no pointer input: the platform keeps
// such elements in its accessibility tree, as it would not hidden ones.
//
// An app may represent a great deal of content that it does not draw, such
// as a long list's rows that are out of view, so what is not drawn is kept
// cheap:
//
// - Text has a plain container for its element, with the text as its label,
//   and its size, which only says where the text is, is worked out from the
//   beginning of a long text (`_TextNode`).
// - The content is laid out and committed when it or its size changes, and
//   not for a pass that changes something else or moves it. The frames of
//   its nodes are therefore where it was when it was last laid out; its
//   elements' are right, being relative to the container.
//
// Two things are not as on a Mac. A control in a representation is a real
// one, which Tab reaches. And AppKit's own accessibility tree
// (`accessibilityChildren()` of a hosting view) has SwiftUI's elements
// neither here nor elsewhere: they are the platform's.

/// The represented views.
internal struct _AccessibilityRepresentation<Content: View> {
    var content: Content
}

extension _AccessibilityRepresentation: View, _PrimitiveView {
    typealias Body = Never
    @MainActor func _makeNode() -> _ViewNode { _AccessibilityRepresentationNode<Content>() }
}

extension EnvironmentValues {
    private enum RepresentationKey: EnvironmentKey { static var defaultValue: Bool { false } }

    /// Whether the view is one that assistive technology reads and that is
    /// not drawn.
    internal var _isAccessibilityRepresentation: Bool {
        get { self[RepresentationKey.self] }
        set { self[RepresentationKey.self] = newValue }
    }
}

/// A node whose content is only for assistive technology.
@MainActor
internal protocol _AnyAccessibilityRepresentationNode: _ViewNode {}

@MainActor
internal final class _AccessibilityRepresentationNode<Content: View>: _ViewNode, _ElementNode,
    _AnyAccessibilityRepresentationNode {
    private var child: _ViewNode?
    /// Where, how large and with what layout the content was last placed.
    private var placed: (frame: CGRect, stamp: Int)?
    /// Whether the content has AppKit views, whose order among the others
    /// and whose frames each pass works out anew.
    private var holdsViews = false

    override var children: [_ViewNode] { child.map { [$0] } ?? [] }
    override var passesOnItsValue: Bool { true }
    // It takes what it is offered.
    override var hasLayoutOfItsOwn: Bool { false }
    override var layoutIgnoresContent: Bool { true }

    override func update(_ view: any View) {
        guard let representation = view as? _AccessibilityRepresentation<Content> else { return }
        var environment = environment
        environment._isAccessibilityRepresentation = true
        child = reconcile(child, with: representation.content, environment: environment)
        contentDidChange()
    }

    override func contentDidChange() {
        committed.contentIsCurrent = false
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    override func place(at origin: CGPoint, size: CGSize) {
        super.place(at: origin, size: size)
        if let placed, placed.stamp == layoutStamp, placed.frame.size == size, !holdsViews { return }
        placed = (frame, layoutStamp)
        contentDidChange()
        var items: [any _LayoutItem] = []
        child?.appendItems(to: &items)
        for item in items { item.place(at: origin, size: item.sizeThatFits(ProposedViewSize(size))) }
    }

    // MARK: Element

    var elementHoldsContent: Bool { true }
    var elementContentOrigin: CGPoint? { placed?.frame.origin }
    var keepsCommittedContent: Bool { !holdsViews }

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        let element = platform.makeContainer()
        element.opacity = 0
        element.isHitTestable = false
        return element
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        guard !committed.contentIsCurrent else { return }
        holdsViews = false
        walk { [self] node in
            if node is any _HostedViewNode || node is any _ControlStandInNode { holdsViews = true }
        }
    }

    override var debugName: String { "AccessibilityRepresentation" }
}
