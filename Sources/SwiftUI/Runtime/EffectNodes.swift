import Foundation
import WSUPlatform

// Modifiers that record an effect and leave layout alone: opacity, scale,
// rotation, clipping, the content shape, hit testing and the z-index. Each
// node keeps its modifier, and with it the value.
//
// An effect that changes how its content is drawn or hit owns a container
// element around the content's elements (`_EffectElementNode`), and sets
// the effect on that.

/// A node whose effect applies to everything under it, through a container
/// element that holds the content's elements. The container covers the
/// frame of the modified view: the union of its content's items.
@MainActor
internal protocol _EffectElementNode: _ElementNode {}

extension _EffectElementNode {
    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        platform.makeContainer()
    }

    var elementFrame: CGRect? { layoutBounds }
    var elementHoldsContent: Bool { true }
}

/// The transform that scales by `scale` about the point `anchor` of a box of
/// `size`, in the box's own coordinates. The platform applies an element's
/// transform about its top-left corner, so the anchor is folded in here.
internal func _scaleTransform(_ scale: CGSize, anchor: UnitPoint, size: CGSize) -> PlatformTransform {
    let x = anchor.x * size.width, y = anchor.y * size.height
    return PlatformTransform(a: Double(scale.width), b: 0, c: 0, d: Double(scale.height),
                             tx: Double(x - x * scale.width), ty: Double(y - y * scale.height))
}

/// The transform that turns by `angle`, clockwise on screen, about the point
/// `anchor` of a box of `size`.
internal func _rotationTransform(_ angle: Angle, anchor: UnitPoint, size: CGSize) -> PlatformTransform {
    let x = Double(anchor.x * size.width), y = Double(anchor.y * size.height)
    let cosine = Foundation.cos(angle.radians), sine = Foundation.sin(angle.radians)
    return PlatformTransform(a: cosine, b: sine, c: -sine, d: cosine,
                             tx: x - x * cosine + y * sine, ty: y - x * sine - y * cosine)
}

/// What a drawing effect does to everything under its node.
internal enum _DrawingEffect {
    case opacity(Double)
    /// Scales about the point `anchor` of the content's bounds.
    case scale(CGSize, anchor: UnitPoint)
    /// Rotates about the point `anchor` of the content's bounds.
    case rotation(Angle, anchor: UnitPoint)
    /// Clips to the shape, laid out in the content's bounds.
    case clip(AnyShape, style: FillStyle)
}

/// A node that applies a drawing effect to its content.
@MainActor
internal protocol _DrawingEffectNode: _ViewNode {
    var drawingEffect: _DrawingEffect { get }
}

@MainActor
internal final class _OpacityNode: _ModifierNode<_OpacityModifier>, _DrawingEffectNode, _EffectElementNode {
    var opacity: Double { modifier.opacity }
    var drawingEffect: _DrawingEffect { .opacity(modifier.opacity) }
    private var pushed: Double?

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        guard pushed != opacity else { return }
        element.opacity = opacity
        pushed = opacity
    }
}

extension _OpacityModifier {
    @MainActor func _makeNode() -> _ViewNode { _OpacityNode() }
}

/// The node of `shadow(color:radius:x:y:)`. It owns no element: SwiftUI
/// shadows each thing drawn under it separately, so the commit step gives
/// the shadow to the element of every shape, text, image and colour under
/// the node (`_CommitCursor.shadow`), and the platform shadows each by its
/// own coverage.
@MainActor
internal final class _ShadowNode: _ModifierNode<_ShadowModifier> {
    /// The shadow as the platform draws it, with the colour resolved in the
    /// node's environment.
    var platformShadow: PlatformShadow {
        PlatformShadow(color: modifier.color._resolve(in: environment), radius: Double(modifier.radius),
                       offset: CGSize(width: modifier.x, height: modifier.y))
    }
}

extension _ShadowModifier {
    @MainActor func _makeNode() -> _ViewNode { _ShadowNode() }
}

@MainActor
internal final class _ScaleEffectNode: _ModifierNode<_ScaleEffectModifier>, _DrawingEffectNode, _EffectElementNode {
    var scale: CGSize { modifier.scale }
    var anchor: UnitPoint { modifier.anchor }
    var drawingEffect: _DrawingEffect { .scale(modifier.scale, anchor: modifier.anchor) }
    private var pushed: PlatformTransform?

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        let transform = _scaleTransform(scale, anchor: anchor, size: size)
        guard pushed != transform else { return }
        element.transform = transform
        pushed = transform
    }
}

extension _ScaleEffectModifier {
    @MainActor func _makeNode() -> _ViewNode { _ScaleEffectNode() }
}

@MainActor
internal final class _RotationEffectNode: _ModifierNode<_RotationEffectModifier>, _DrawingEffectNode, _EffectElementNode {
    var angle: Angle { modifier.angle }
    var anchor: UnitPoint { modifier.anchor }
    var drawingEffect: _DrawingEffect { .rotation(modifier.angle, anchor: modifier.anchor) }
    private var pushed: PlatformTransform?

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        let transform = _rotationTransform(angle, anchor: anchor, size: size)
        guard pushed != transform else { return }
        element.transform = transform
        pushed = transform
    }
}

extension _RotationEffectModifier {
    @MainActor func _makeNode() -> _ViewNode { _RotationEffectNode() }
}

/// The node of `clipShape(_:style:)`, `clipped(antialiased:)` (a rectangle)
/// and `cornerRadius(_:antialiased:)` (a rounded rectangle).
@MainActor
internal final class _ClipNode<ClipShape: Shape>: _ModifierNode<_ClipModifier<ClipShape>>, _DrawingEffectNode,
    _EffectElementNode {
    var shape: ClipShape { modifier.shape }
    var fillStyle: FillStyle { modifier.style }
    var drawingEffect: _DrawingEffect { .clip(AnyShape(modifier.shape), style: modifier.style) }
    private var pushed: PlatformPath?

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        // The shape is laid out in the content's bounds. The platform's clip
        // has no fill rule; a shape that needs the even-odd rule is clipped
        // by its non-zero interior.
        let path = shape.path(in: CGRect(origin: .zero, size: size))._platformPath
        guard pushed != path else { return }
        element.clip = path
        pushed = path
    }
}

extension _ClipModifier {
    @MainActor func _makeNode() -> _ViewNode { _ClipNode<ClipShape>() }
}

/// The node of `contentShape`: the shape, in the content's bounds, that
/// takes part in the kinds of interaction given.
@MainActor
internal final class _ContentShapeNode<ContentShape: Shape>: _ModifierNode<_ContentShapeModifier<ContentShape>> {
    var kinds: ContentShapeKinds { modifier.kinds }
    var shape: ContentShape { modifier.shape }
    var isEOFilled: Bool { modifier.eoFill }
}

extension _ContentShapeModifier {
    @MainActor func _makeNode() -> _ViewNode { _ContentShapeNode<ContentShape>() }
}

/// The node of `allowsHitTesting(_:)`. When false, nothing under the node
/// receives pointer events, and they reach whatever is behind it.
@MainActor
internal final class _AllowsHitTestingNode: _ModifierNode<_AllowsHitTestingModifier>, _EffectElementNode {
    var allowsHitTesting: Bool { modifier.enabled }
    private var pushed: Bool?
    private var pushedOpacity = 1.0

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        if pushed != allowsHitTesting {
            element.isHitTestable = allowsHitTesting
            pushed = allowsHitTesting
        }
        if pushedOpacity != modifier.opacity {
            element.opacity = modifier.opacity
            pushedOpacity = modifier.opacity
        }
    }
}

extension _AllowsHitTestingModifier {
    @MainActor func _makeNode() -> _ViewNode { _AllowsHitTestingNode() }
}

// MARK: - Z-index

/// The node of `zIndex(_:)`. A z-index is a trait of the layout item, like
/// its layout priority: it travels with the item through the modifiers and
/// view bodies around it to the container, which draws its items in the
/// order `_inDrawingOrder` (Node.swift) gives. The tree's own order, and with
/// it the order preferences are folded in, does not change.
@MainActor
internal final class _ZIndexNode: _ModifierNode<_ZIndexModifier> {
    override var affectsLayout: Bool { true }
    override func zIndex(of base: any _LayoutItem) -> Double { modifier.value }
    override func layoutIsUnchanged(from previous: _ZIndexModifier) -> Bool { _isSameValue(previous, modifier) }
}

extension _ZIndexModifier {
    @MainActor func _makeNode() -> _ViewNode { _ZIndexNode() }
}
