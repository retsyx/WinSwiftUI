import Foundation

// Modifiers that record an effect and leave layout alone: opacity, scale,
// rotation, clipping, the content shape, hit testing and the z-index. Each
// node keeps its modifier, and with it the value; the drawing and input
// layers read the values from the nodes once they exist.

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
internal final class _OpacityNode: _ModifierNode<_OpacityModifier>, _DrawingEffectNode {
    var opacity: Double { modifier.opacity }
    var drawingEffect: _DrawingEffect { .opacity(modifier.opacity) }
}

extension _OpacityModifier {
    @MainActor func _makeNode() -> _ViewNode { _OpacityNode() }
}

@MainActor
internal final class _ScaleEffectNode: _ModifierNode<_ScaleEffectModifier>, _DrawingEffectNode {
    var scale: CGSize { modifier.scale }
    var anchor: UnitPoint { modifier.anchor }
    var drawingEffect: _DrawingEffect { .scale(modifier.scale, anchor: modifier.anchor) }
}

extension _ScaleEffectModifier {
    @MainActor func _makeNode() -> _ViewNode { _ScaleEffectNode() }
}

@MainActor
internal final class _RotationEffectNode: _ModifierNode<_RotationEffectModifier>, _DrawingEffectNode {
    var angle: Angle { modifier.angle }
    var anchor: UnitPoint { modifier.anchor }
    var drawingEffect: _DrawingEffect { .rotation(modifier.angle, anchor: modifier.anchor) }
}

extension _RotationEffectModifier {
    @MainActor func _makeNode() -> _ViewNode { _RotationEffectNode() }
}

/// The node of `clipShape(_:style:)`, `clipped(antialiased:)` (a rectangle)
/// and `cornerRadius(_:antialiased:)` (a rounded rectangle).
@MainActor
internal final class _ClipNode<ClipShape: Shape>: _ModifierNode<_ClipModifier<ClipShape>>, _DrawingEffectNode {
    var shape: ClipShape { modifier.shape }
    var fillStyle: FillStyle { modifier.style }
    var drawingEffect: _DrawingEffect { .clip(AnyShape(modifier.shape), style: modifier.style) }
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
internal final class _AllowsHitTestingNode: _ModifierNode<_AllowsHitTestingModifier> {
    var allowsHitTesting: Bool { modifier.enabled }
}

extension _AllowsHitTestingModifier {
    @MainActor func _makeNode() -> _ViewNode { _AllowsHitTestingNode() }
}

// MARK: - Z-index

/// The node of `zIndex(_:)`.
@MainActor
internal final class _ZIndexNode: _ModifierNode<_ZIndexModifier> {
    var zIndex: Double { modifier.value }
}

extension _ZIndexModifier {
    @MainActor func _makeNode() -> _ViewNode { _ZIndexNode() }
}

/// The z-index of a node among its siblings. Like a layout trait, a z-index
/// set inside a modifier or a view's body belongs to the item the sibling
/// stands for, so it is found through wrappers and forwarding nodes; it is
/// not looked for inside containers, tuples or `ForEach`.
@MainActor
internal func _zIndex(of node: _ViewNode) -> Double {
    var current = node
    while true {
        if let indexed = current as? _ZIndexNode { return indexed.zIndex }
        if let wrapper = current as? _WrapperNode, let content = wrapper.content {
            current = content
        } else if let forwarding = current as? _ForwardingNode, let child = forwarding.child {
            current = child
        } else {
            return 0
        }
    }
}

/// Siblings in drawing order, back to front: by z-index, and in view order
/// among equal z-indices. Without any z-index the order is unchanged.
@MainActor
internal func _inDrawingOrder(_ nodes: [_ViewNode]) -> [_ViewNode] {
    let indices = nodes.map(_zIndex(of:))
    guard indices.contains(where: { $0 != 0 }) else { return nodes }
    return nodes.indices
        .sorted { indices[$0] < indices[$1] || (indices[$0] == indices[$1] && $0 < $1) }
        .map { nodes[$0] }
}
