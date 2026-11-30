import ShimSupport

/// A piece of user interface. A composite view describes itself through
/// `body`; a primitive view has `Body == Never` and is realised by the runtime.
@MainActor @preconcurrency
public protocol View {
    /// The type of view that `body` produces.
    associatedtype Body: View

    /// The content and behaviour of the view.
    @ViewBuilder @MainActor @preconcurrency var body: Self.Body { get }
}

extension Never: View {
    public typealias Body = Never
    public nonisolated var body: Never { fatalError("Never has no body") }
}

// MARK: - Internal skeleton

/// One node of the retained view tree. The runtime keeps a node for each
/// primitive view on screen and gives it children, layout state and, where one
/// applies, a platform element. This phase declares only the type.
@MainActor
internal final class _ViewNode {
    init() {}
}

/// A view that the runtime turns into a node directly, without evaluating
/// `body`. The runtime tells primitives from composites by casting to this
/// protocol.
internal protocol _PrimitiveView {
    /// Brings `node` in line with this view value. Called once to build the
    /// node and again whenever a new value of the same view arrives.
    @MainActor func _update(_ node: _ViewNode)
}

extension _PrimitiveView {
    @MainActor func _update(_ node: _ViewNode) {
        _unimplementedPrimitive(Self.self)
    }

    /// Primitive views have no body; the runtime never asks for one.
    public nonisolated var body: Never {
        fatalError("WinSwiftUI: \(Self.self) is a primitive view and has no body")
    }
}

/// Traps naming a primitive view or modifier type whose node support has not
/// been written. `unimplemented()` cannot name a generic `Self`.
@inline(never)
internal func _unimplementedPrimitive(
    _ type: Any.Type,
    _ member: StaticString = #function,
    file: StaticString = #fileID,
    line: UInt = #line
) -> Never {
    fatalError("WinSwiftUI: \(type).\(member) is not implemented yet (\(file):\(line))")
}

// MARK: - Empty, erased and grouped views

/// A view that shows nothing and takes no space.
public struct EmptyView: Sendable {
    public typealias Body = Never
    public init() {}
}
extension EmptyView: View, _PrimitiveView {}

/// A view whose concrete type has been erased.
public struct AnyView {
    public typealias Body = Never
    internal let _storage: any View

    /// Wraps `view`, hiding its type.
    public init<V: View>(_ view: V) {
        if let erased = view as? AnyView { self = erased } else { _storage = view }
    }

    public init<V: View>(erasing view: V) { self.init(view) }
}
extension AnyView: View, _PrimitiveView {}

/// A view that groups its content without adding layout of its own, so that
/// modifiers apply to each member.
public struct Group<Content> {
    public typealias Body = Never
    internal let _content: Content
}
extension Group: View, _PrimitiveView where Content: View {
    public nonisolated init(@ViewBuilder content: () -> Content) { _content = content() }
}

/// A view built from another view and a modifier applied to it.
public struct ModifiedContent<Content, Modifier> {
    public typealias Body = Never
    public var content: Content
    public var modifier: Modifier

    public init(content: Content, modifier: Modifier) {
        self.content = content
        self.modifier = modifier
    }
}
extension ModifiedContent: View, _PrimitiveView where Content: View, Modifier: ViewModifier {}
extension ModifiedContent: Equatable where Content: Equatable, Modifier: Equatable {}
extension ModifiedContent: Sendable where Content: Sendable, Modifier: Sendable {}
