import Foundation
import WSUPlatform

// Modifiers that change layout: aspect ratio, position, alignment guides,
// the safe area, hidden, and backgrounds and overlays of a style or shape.

// MARK: - Aspect ratio

/// The node of `aspectRatio(_:contentMode:)`, and of `scaledToFit()` and
/// `scaledToFill()`.
///
/// The content is offered the largest box of the ratio that fits in the
/// proposal (`.fit`), or the smallest that covers it (`.fill`), and the
/// modified view is the size the content takes for that offer. A nil ratio
/// is the ratio of the content's ideal size. With one dimension proposed the
/// other follows from the ratio. With neither (or neither finite), the box
/// is fitted to, or made to cover, the content's ideal size; SwiftUI's
/// behaviour there is not documented.
@MainActor
internal final class _AspectRatioNode: _ModifierNode<_AspectRatioModifier> {
    override var affectsLayout: Bool { true }
    override func layoutIsUnchanged(from previous: _AspectRatioModifier) -> Bool { _isSameValue(previous, modifier) }

    private func offer(_ proposal: ProposedViewSize, to base: any _LayoutItem) -> ProposedViewSize {
        let ratio: CGFloat
        if let given = modifier.aspectRatio {
            ratio = given
        } else {
            let ideal = base.sizeThatFits(.unspecified)
            guard ideal.width > 0, ideal.height > 0 else { return proposal }
            ratio = ideal.width / ideal.height
        }
        guard ratio > 0, ratio.isFinite else { return proposal }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let height = proposal.height.flatMap { $0.isFinite ? $0 : nil }
        switch (width, height) {
        case let (width?, height?):
            let proposalIsWider = width > height * ratio
            // Fitting a wider box, or covering a narrower one, the height decides.
            if (modifier.contentMode == .fit) == proposalIsWider {
                return ProposedViewSize(width: height * ratio, height: height)
            }
            return ProposedViewSize(width: width, height: width / ratio)
        case let (width?, nil):
            return ProposedViewSize(width: width, height: width / ratio)
        case let (nil, height?):
            return ProposedViewSize(width: height * ratio, height: height)
        case (nil, nil):
            let ideal = base.sizeThatFits(.unspecified)
            guard ideal.width > 0, ideal.height > 0, ideal.width.isFinite, ideal.height.isFinite else { return proposal }
            return offer(ProposedViewSize(ideal), to: base)
        }
    }

    override func size(of base: any _LayoutItem, for proposal: ProposedViewSize) -> CGSize {
        base.sizeThatFits(offer(proposal, to: base))
    }

    override func frame(of base: any _LayoutItem, in size: CGSize) -> CGRect {
        let childSize = base.sizeThatFits(offer(ProposedViewSize(size), to: base))
        return CGRect(origin: _alignedOrigin(of: childSize, in: CGRect(origin: .zero, size: size), alignment: .center),
                      size: childSize)
    }
}

extension _AspectRatioModifier {
    @MainActor func _makeNode() -> _ViewNode { _AspectRatioNode() }
}

// MARK: - Position

/// The node of `position(_:)`: the content's centre goes to a point in the
/// modified view's own space. Apple documents that; the modified view itself
/// takes all the space it is offered and offers it all to the content, which
/// is SwiftUI's known behaviour, assumed here. A missing dimension of the
/// proposal is 10, as for any view that fills its proposal.
@MainActor
internal final class _PositionNode: _ModifierNode<_PositionModifier> {
    override var affectsLayout: Bool { true }
    override func layoutIsUnchanged(from previous: _PositionModifier) -> Bool { _isSameValue(previous, modifier) }

    override func size(of base: any _LayoutItem, for proposal: ProposedViewSize) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    override func frame(of base: any _LayoutItem, in size: CGSize) -> CGRect {
        let childSize = base.sizeThatFits(ProposedViewSize(size))
        let position = modifier.position
        return CGRect(origin: CGPoint(x: position.x - childSize.width / 2, y: position.y - childSize.height / 2),
                      size: childSize)
    }
}

extension _PositionModifier {
    @MainActor func _makeNode() -> _ViewNode { _PositionNode() }
}

// MARK: - Alignment guides

/// The modifier behind `alignmentGuide(_:computeValue:)`, which sets an
/// explicit value for one guide, computed from the view's dimensions.
internal struct _AlignmentGuideModifier: _PrimitiveModifier {
    var guide: _GuideKey
    var computeValue: (ViewDimensions) -> CGFloat
}

nonisolated extension View {
    /// Sets the position of a horizontal alignment guide of this view,
    /// computed from the view's dimensions.
    public func alignmentGuide(_ g: HorizontalAlignment, computeValue: @escaping (ViewDimensions) -> CGFloat) -> some View {
        modifier(_AlignmentGuideModifier(guide: _GuideKey(g), computeValue: computeValue))
    }

    /// Sets the position of a vertical alignment guide of this view,
    /// computed from the view's dimensions.
    public func alignmentGuide(_ g: VerticalAlignment, computeValue: @escaping (ViewDimensions) -> CGFloat) -> some View {
        modifier(_AlignmentGuideModifier(guide: _GuideKey(g), computeValue: computeValue))
    }
}

/// The node of an alignment guide: it sets one guide and leaves the others
/// to the content. The value is computed from the content's dimensions, in
/// which the guide being set still has the content's own value.
@MainActor
internal final class _AlignmentGuideNode: _ModifierNode<_AlignmentGuideModifier> {
    override var affectsLayout: Bool { true }

    override func explicitGuide(of base: any _LayoutItem, _ key: _GuideKey, for size: CGSize) -> CGFloat? {
        guard key == modifier.guide else { return base.explicitGuide(key, for: size) }
        return modifier.computeValue(ViewDimensions(size: size, source: base))
    }
}

extension _AlignmentGuideModifier {
    @MainActor func _makeNode() -> _ViewNode { _AlignmentGuideNode() }
}

// MARK: - Safe area

/// The node of `ignoresSafeArea(_:edges:)`. The runtime has no safe-area
/// insets yet, so there is nothing to ignore and layout is unchanged. The
/// regions and edges are kept for when there are.
@MainActor
internal final class _SafeAreaIgnoringNode: _ModifierNode<_SafeAreaIgnoringModifier> {
    var regions: SafeAreaRegions { modifier.regions }
    var edges: Edge.Set { modifier.edges }
}

extension _SafeAreaIgnoringModifier {
    @MainActor func _makeNode() -> _ViewNode { _SafeAreaIgnoringNode() }
}

// MARK: - Hidden

/// The node of `hidden()`: the content keeps its place in layout and is not
/// drawn, nor hit: its elements are inside a hidden container.
@MainActor
internal final class _HiddenNode: _ModifierNode<_HiddenModifier>, _EffectElementNode {
    var hidesContent: Bool { true }
    private var pushed = false

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        guard !pushed else { return }
        element.isHidden = true
        pushed = true
    }
}

extension _HiddenModifier {
    @MainActor func _makeNode() -> _ViewNode { _HiddenNode() }
}

// MARK: - Background and overlay of a style

/// The node of `background` and `overlay` given a style, alone or with a
/// shape. The layer is a shape view (a rectangle when no shape is given)
/// filled with the style, offered the content's bounds and centred in them,
/// so a rectangle fills them exactly and a circle takes the largest square.
/// The layer never changes the content's layout.
///
/// `ignoresSafeAreaEdges` extends a layer into the safe area; there are no
/// safe-area insets yet, so it changes nothing.
@MainActor
internal final class _StyleLayerNode<Style: ShapeStyle, LayerShape: Shape>: _WrapperNode {
    /// The node of the shape that draws the style.
    private(set) var layer: _ViewNode?
    /// Whether the layer is drawn in front of the content, not behind it.
    private(set) var isOverlay = false
    private(set) var ignoredSafeAreaEdges: Edge.Set = []

    override var affectsLayout: Bool { true }

    // View order: the content, then the layer, whichever of them is in front.
    override var children: [_ViewNode] {
        (content.map { [$0] } ?? []) + (layer.map { [$0] } ?? [])
    }

    // A background is drawn before the content, an overlay after it.
    override var drawingChildren: [_ViewNode] { isOverlay ? children : children.reversed() }

    override func update(_ view: any View) {
        guard let modified = view as? any _AnyModifiedContent,
              let modifier = modified._anyModifier as? _StyleLayerModifier<Style, LayerShape> else { return }
        // The layer fills the content's bounds, whatever the modifier says.
        keepsLayout = true
        isOverlay = modifier.position == .overlay
        ignoredSafeAreaEdges = modifier.ignoredSafeAreaEdges
        content = reconcile(content, with: modified._anyContent, environment: environment)
        let layerView: any View
        if let shape = modifier.shape {
            layerView = _ShapeView(shape: shape, style: modifier.style, fillStyle: modifier.fillStyle)
        } else {
            layerView = _ShapeView(shape: Rectangle(), style: modifier.style, fillStyle: modifier.fillStyle)
        }
        layer = reconcile(layer, with: layerView, environment: environment)
    }

    override func place(_ base: any _LayoutItem, at origin: CGPoint, size: CGSize) {
        base.place(at: origin, size: size)
        // As with a view layer: with several content items the layer follows
        // whichever is placed last.
        let bounds = CGRect(origin: origin, size: size)
        var items: [any _LayoutItem] = []
        layer?.appendItems(to: &items)
        for item in items {
            let layerSize = item.sizeThatFits(ProposedViewSize(size))
            item.place(at: _alignedOrigin(of: layerSize, in: bounds, alignment: .center), size: layerSize)
        }
    }
}

extension _StyleLayerModifier {
    @MainActor func _makeNode() -> _ViewNode { _StyleLayerNode<Style, LayerShape>() }
}
