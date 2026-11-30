import Foundation
import FoundationCompat
import ShimSupport
import WSUUniformTypeIdentifiers

/// What a drop would do, as shown to the user while dragging.
public enum DropOperation: Hashable, Sendable {
    /// The drop is not accepted here.
    case cancel
    /// The drop is not allowed here, and the cursor says so.
    case forbidden
    /// The data is copied.
    case copy
    /// The data is moved.
    case move
}

/// How a drop delegate proposes to handle a drop.
public struct DropProposal: Sendable {
    public let operation: DropOperation

    public init(operation: DropOperation) {
        self.operation = operation
    }
}

/// What the runtime knows about a drag over a drop destination. The runtime
/// subclasses this for the platform's drag session.
internal class _DropSession {
    init() {}
    var location: CGPoint { unimplemented() }
    func hasItemsConforming(to contentTypes: [UTType]) -> Bool { unimplemented() }
    func itemProviders(for contentTypes: [UTType]) -> [NSItemProvider] { unimplemented() }
}

/// The location and contents of a drag over a drop destination.
@MainActor @preconcurrency
public struct DropInfo {
    internal let _session: _DropSession

    /// The drag's location in the coordinate space of the drop destination.
    public var location: CGPoint { _session.location }

    /// Whether at least one dragged item conforms to one of the types.
    public func hasItemsConforming(to contentTypes: [UTType]) -> Bool {
        _session.hasItemsConforming(to: contentTypes)
    }

    /// The providers of the dragged items that conform to one of the types.
    public func itemProviders(for contentTypes: [UTType]) -> [NSItemProvider] {
        _session.itemProviders(for: contentTypes)
    }
}

/// An object that validates and performs drops on a view.
@MainActor @preconcurrency
public protocol DropDelegate {
    /// Whether the drop is acceptable. The default accepts every drop.
    @MainActor @preconcurrency func validateDrop(info: DropInfo) -> Bool

    /// Performs the drop; returns whether it succeeded.
    @MainActor @preconcurrency func performDrop(info: DropInfo) -> Bool

    /// A validated drag has entered the view. The default does nothing.
    @MainActor @preconcurrency func dropEntered(info: DropInfo)

    /// A validated drag has moved within the view. The default proposes nothing.
    @MainActor @preconcurrency func dropUpdated(info: DropInfo) -> DropProposal?

    /// A validated drag has left the view. The default does nothing.
    @MainActor @preconcurrency func dropExited(info: DropInfo)
}

extension DropDelegate {
    public func validateDrop(info: DropInfo) -> Bool { true }
    public func dropEntered(info: DropInfo) {}
    public func dropUpdated(info: DropInfo) -> DropProposal? { nil }
    public func dropExited(info: DropInfo) {}
}

internal struct _DragModifier<Preview: View>: _PrimitiveModifier {
    var data: () -> NSItemProvider
    var preview: Preview
}

internal struct _DropModifier: _PrimitiveModifier {
    var supportedContentTypes: [UTType]
    var delegate: any DropDelegate
}

/// A drop delegate made from the closure forms of `onDrop`.
nonisolated internal struct _ClosureDropDelegate: DropDelegate {
    var supportedContentTypes: [UTType]
    var isTargeted: Binding<Bool>?
    var action: ([NSItemProvider], CGPoint) -> Bool

    @MainActor func dropEntered(info: DropInfo) { isTargeted?.wrappedValue = true }
    @MainActor func dropExited(info: DropInfo) { isTargeted?.wrappedValue = false }

    @MainActor func performDrop(info: DropInfo) -> Bool {
        isTargeted?.wrappedValue = false
        return action(info.itemProviders(for: supportedContentTypes), info.location)
    }
}

nonisolated extension View {
    /// Makes the view a source of drags, providing data when a drag starts.
    public func onDrag(_ data: @escaping () -> NSItemProvider) -> some View {
        modifier(_DragModifier(data: data, preview: EmptyView()))
    }

    /// Makes the view a source of drags, with a custom preview.
    public func onDrag<V: View>(_ data: @escaping () -> NSItemProvider, @ViewBuilder preview: () -> V) -> some View {
        modifier(_DragModifier(data: data, preview: preview()))
    }

    /// Makes the view a destination for drops, handled by a delegate.
    public func onDrop(of supportedContentTypes: [UTType], delegate: any DropDelegate) -> some View {
        modifier(_DropModifier(supportedContentTypes: supportedContentTypes, delegate: delegate))
    }

    /// Makes the view a destination for drops, handled by a closure.
    public func onDrop(
        of supportedContentTypes: [UTType], isTargeted: Binding<Bool>?,
        perform action: @escaping (_ providers: [NSItemProvider]) -> Bool
    ) -> some View {
        modifier(_DropModifier(
            supportedContentTypes: supportedContentTypes,
            delegate: _ClosureDropDelegate(supportedContentTypes: supportedContentTypes, isTargeted: isTargeted,
                                           action: { providers, _ in action(providers) })))
    }

    /// Makes the view a destination for drops, handled by a closure that
    /// also receives the drop location.
    public func onDrop(
        of supportedContentTypes: [UTType], isTargeted: Binding<Bool>?,
        perform action: @escaping (_ providers: [NSItemProvider], _ location: CGPoint) -> Bool
    ) -> some View {
        modifier(_DropModifier(
            supportedContentTypes: supportedContentTypes,
            delegate: _ClosureDropDelegate(supportedContentTypes: supportedContentTypes, isTargeted: isTargeted,
                                           action: action)))
    }
}
