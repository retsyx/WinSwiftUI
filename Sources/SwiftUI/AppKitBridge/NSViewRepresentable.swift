import Foundation
import ShimSupport
import WSUAppKit

/// A wrapper that puts an AppKit view into a SwiftUI view hierarchy.
@MainActor @preconcurrency
public protocol NSViewRepresentable: View where Body == Never {
    /// The type of AppKit view to present.
    associatedtype NSViewType: NSView

    /// The type of object that communicates changes from the AppKit view to SwiftUI.
    associatedtype Coordinator = Void

    typealias Context = NSViewRepresentableContext<Self>

    /// Makes the AppKit view. Called once for the life of the SwiftUI view.
    @MainActor @preconcurrency func makeNSView(context: Self.Context) -> Self.NSViewType

    /// Updates the AppKit view with new information from SwiftUI.
    @MainActor @preconcurrency func updateNSView(_ nsView: Self.NSViewType, context: Self.Context)

    /// Cleans up the AppKit view and its coordinator before they are removed.
    @MainActor @preconcurrency static func dismantleNSView(_ nsView: Self.NSViewType, coordinator: Self.Coordinator)

    /// Makes the coordinator. Called once, before `makeNSView(context:)`.
    @MainActor @preconcurrency func makeCoordinator() -> Self.Coordinator

    /// The size the view takes for a proposal, or nil to use the AppKit
    /// view's own sizing.
    @MainActor @preconcurrency func sizeThatFits(
        _ proposal: ProposedViewSize, nsView: Self.NSViewType, context: Self.Context
    ) -> CGSize?
}

extension NSViewRepresentable where Coordinator == () {
    public func makeCoordinator() -> Coordinator {
        ()
    }
}

extension NSViewRepresentable {
    /// By default there is nothing to clean up.
    public static func dismantleNSView(_ nsView: NSViewType, coordinator: Coordinator) {}

    /// By default the AppKit view's own sizing is used.
    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize? {
        nil
    }

    /// A representable has no body; the runtime hosts its AppKit view.
    public nonisolated var body: Never {
        fatalError("WinSwiftUI: \(Self.self) is an NSViewRepresentable and has no body")
    }
}

/// The state of the system at the time a representable's view is made or updated.
@MainActor @preconcurrency
public struct NSViewRepresentableContext<View: NSViewRepresentable> {
    /// The representable's coordinator.
    public let coordinator: View.Coordinator

    /// The transaction of the update in progress.
    public private(set) var transaction: Transaction

    /// The environment of the representable.
    public private(set) var environment: EnvironmentValues

    internal init(coordinator: View.Coordinator, transaction: Transaction, environment: EnvironmentValues) {
        self.coordinator = coordinator
        self.transaction = transaction
        self.environment = environment
    }
}

// MARK: - Hosting

/// What a hosting view constrains its size by.
public struct NSHostingSizingOptions: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Constraints keep the view at least as large as its content's minimum size.
    public static let minSize = NSHostingSizingOptions(rawValue: 1 << 0)
    /// The view's intrinsic content size is its content's ideal size.
    public static let intrinsicContentSize = NSHostingSizingOptions(rawValue: 1 << 1)
    /// Constraints keep the view at most as large as its content's maximum size.
    public static let maxSize = NSHostingSizingOptions(rawValue: 1 << 2)
    /// The owning view controller's preferred content size follows the content's ideal size.
    public static let preferredContentSize = NSHostingSizingOptions(rawValue: 1 << 3)
    /// The minimum, intrinsic and maximum sizes together.
    public static let standardBounds: NSHostingSizingOptions = [.minSize, .intrinsicContentSize, .maxSize]
}

/// An AppKit view that hosts a SwiftUI view hierarchy.
@MainActor @preconcurrency
open class NSHostingView<Content: View>: NSView {
    /// The root of the hosted SwiftUI view hierarchy. The runtime reads it
    /// when it builds or updates the node tree that the view hosts.
    public var rootView: Content

    /// What the view constrains its size by.
    public var sizingOptions: NSHostingSizingOptions = .standardBounds

    /// The safe area regions the hosted content respects.
    public var safeAreaRegions: SafeAreaRegions = .all

    /// Makes a hosting view for a SwiftUI view.
    public required init(rootView: Content) {
        self.rootView = rootView
        super.init(frame: .zero)
    }

    /// Hosting views are not archived.
    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("NSHostingView cannot be decoded from an archive")
    }
}
