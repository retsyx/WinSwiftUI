import Foundation

// Transitions: how a view is shown as it is inserted and removed.
//
// A transition acts only when an insertion or removal is animated. There is
// no animation yet (Runtime/HandlerNodes.swift, `_AnimationNode`): a view
// appears and disappears at once, as it does on a Mac when the change that
// inserts or removes it is not animated. The transition is kept on its node.

/// How a view is shown as it is inserted and removed.
public struct AnyTransition: @unchecked Sendable {
    internal indirect enum Kind {
        case identity
        case opacity
        case scale(CGFloat, anchor: UnitPoint)
        case slide
        case move(Edge)
        case offset(CGSize)
        case push(Edge)
        case asymmetric(insertion: AnyTransition, removal: AnyTransition)
        case combined(AnyTransition, AnyTransition)
        case animated(AnyTransition, Animation?)
        /// A modifier applied with its `active` value while the view enters
        /// or leaves, and its `identity` value once it is in place.
        case modifier(active: Any, identity: Any)
    }

    internal let kind: Kind

    private init(_ kind: Kind) { self.kind = kind }

    /// No change: the view is simply there or not.
    public static let identity = AnyTransition(.identity)
    /// Fades the view in and out.
    public static let opacity = AnyTransition(.opacity)
    /// Grows the view from nothing, and shrinks it away, about its centre.
    public static let scale = AnyTransition(.scale(0, anchor: .center))
    /// Moves the view in from the leading edge and out towards the trailing one.
    public static let slide = AnyTransition(.slide)

    /// Grows the view from `scale` about `anchor`, and shrinks it back.
    public static func scale(scale: CGFloat, anchor: UnitPoint = .center) -> AnyTransition {
        AnyTransition(.scale(scale, anchor: anchor))
    }

    /// Moves the view in from `edge`, and out towards it.
    public static func move(edge: Edge) -> AnyTransition { AnyTransition(.move(edge)) }

    /// Moves the view in from `offset` away, and out to it.
    public static func offset(_ offset: CGSize) -> AnyTransition { AnyTransition(.offset(offset)) }

    public static func offset(x: CGFloat = 0, y: CGFloat = 0) -> AnyTransition {
        AnyTransition(.offset(CGSize(width: x, height: y)))
    }

    /// Moves the view in from `edge` and out towards the opposite one, fading it.
    public static func push(from edge: Edge) -> AnyTransition { AnyTransition(.push(edge)) }

    /// One transition for insertion and another for removal.
    public static func asymmetric(insertion: AnyTransition, removal: AnyTransition) -> AnyTransition {
        AnyTransition(.asymmetric(insertion: insertion, removal: removal))
    }

    /// A transition made of a modifier, `active` while the view enters or
    /// leaves and `identity` once it is in place.
    public static func modifier<E: ViewModifier>(active: E, identity: E) -> AnyTransition {
        AnyTransition(.modifier(active: active, identity: identity))
    }

    /// This transition and `other` together.
    public func combined(with other: AnyTransition) -> AnyTransition {
        AnyTransition(.combined(self, other))
    }

    /// This transition, with its own animation.
    public func animation(_ animation: Animation?) -> AnyTransition {
        AnyTransition(.animated(self, animation))
    }
}

internal struct _TransitionModifier: _PrimitiveModifier {
    var transition: AnyTransition
}

nonisolated extension View {
    /// How the view is shown as it is inserted and removed, when that is animated.
    public func transition(_ t: AnyTransition) -> some View {
        modifier(_TransitionModifier(transition: t))
    }
}

/// The node of `transition(_:)`. It keeps the transition; with no animation
/// yet, insertion and removal are at once and the transition does nothing.
@MainActor
internal final class _TransitionNode: _ModifierNode<_TransitionModifier> {
    var transition: AnyTransition { modifier.transition }
}

extension _TransitionModifier {
    @MainActor func _makeNode() -> _ViewNode { _TransitionNode() }
}
