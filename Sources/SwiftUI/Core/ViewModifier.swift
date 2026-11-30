/// A modifier that, applied to a view, produces a different version of it.
@MainActor @preconcurrency
public protocol ViewModifier {
    /// The type of view that `body(content:)` produces.
    associatedtype Body: View

    /// Returns the modified version of `content`.
    @ViewBuilder @MainActor @preconcurrency func body(content: Self.Content) -> Self.Body

    /// The view being modified, as `body(content:)` sees it.
    typealias Content = _ViewModifier_Content<Self>
}

extension ViewModifier where Body == Never {
    /// Primitive modifiers have no body; the runtime applies them itself.
    public nonisolated func body(content: Content) -> Never {
        fatalError("WinSwiftUI: \(Self.self) is a primitive modifier and has no body")
    }
}

extension ViewModifier {
    /// Returns a modifier that applies this one and then `modifier`.
    public nonisolated func concat<T>(_ modifier: T) -> ModifiedContent<Self, T> {
        ModifiedContent(content: self, modifier: modifier)
    }
}

extension ModifiedContent: ViewModifier where Content: ViewModifier, Modifier: ViewModifier {}

/// The placeholder a modifier's `body(content:)` receives for the view it is
/// applied to.
public struct _ViewModifier_Content<Modifier: ViewModifier> {
    public typealias Body = Never
    internal init() {}
}
extension _ViewModifier_Content: View, _PrimitiveView {}

/// A modifier that changes nothing.
public struct EmptyModifier: Sendable {
    public typealias Body = Never
    public static let identity = EmptyModifier()
    public init() {}
}
extension EmptyModifier: ViewModifier {}

/// A modifier that the runtime applies to a node directly. Every modifier
/// method of this module wraps the view in `ModifiedContent` with one of
/// these, which only stores the method's arguments.
nonisolated internal protocol _PrimitiveModifier: ViewModifier where Body == Never {
    /// Makes the node for content wrapped in this kind of modifier. The node
    /// receives the whole `ModifiedContent` value on each update and takes
    /// the modifier and the content from it.
    @MainActor func _makeNode() -> _ViewNode
}

extension _PrimitiveModifier {
    @MainActor func _makeNode() -> _ViewNode {
        _unimplementedPrimitive(Self.self)
    }
}

nonisolated extension View {
    /// Applies a modifier to the view.
    public func modifier<T>(_ modifier: T) -> ModifiedContent<Self, T> {
        ModifiedContent(content: self, modifier: modifier)
    }
}
