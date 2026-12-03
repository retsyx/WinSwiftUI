import Foundation
import ShimSupport
import WSUAppKit

/// An AppKit view controller that hosts SwiftUI view hierarchy: its view is
/// an `NSHostingView` of the root view.
@MainActor @preconcurrency
open class NSHostingController<Content: View>: NSViewController {
    private var _rootView: Content

    /// Creates a hosting controller object that wraps the specified SwiftUI view.
    public init(rootView: Content) {
        _rootView = rootView
        super.init(nibName: nil, bundle: nil)
    }

    /// Hosting controllers are not archived.
    public required init?(coder: NSCoder) { unimplemented() }

    /// Hosting controllers are not archived.
    public init?(coder: NSCoder, rootView: Content) { unimplemented() }

    /// The root view of the SwiftUI view hierarchy managed by this view controller.
    public var rootView: Content {
        get { _rootView }
        set {
            _rootView = newValue
            _hostingView?.rootView = newValue
        }
    }

    /// The options for how the hosting controller's view sizes itself by its
    /// content. With `preferredContentSize`, the controller's preferred
    /// content size follows the content's ideal size.
    public var sizingOptions: NSHostingSizingOptions = .standardBounds {
        didSet {
            _hostingView?.sizingOptions = sizingOptions
            _updatePreferredContentSize()
        }
    }

    private var _hostingView: NSHostingView<Content>? { isViewLoaded ? view as? NSHostingView<Content> : nil }

    /// The view is a hosting view of the root view.
    open override func loadView() {
        let hosting = NSHostingView(rootView: _rootView)
        hosting.sizingOptions = sizingOptions
        // After each pass of the content, the preferred size follows it.
        hosting._core.host.didUpdate = { [weak self] in self?._updatePreferredContentSize() }
        view = hosting
        _updatePreferredContentSize()
    }

    /// Calculates and returns the most appropriate size for the current view:
    /// the content's size for that proposal.
    public func sizeThatFits(in size: CGSize) -> CGSize {
        guard let hosting = view as? NSHostingView<Content> else { return .zero }
        return hosting._contentSize(ProposedViewSize(width: size.width, height: size.height))
    }

    private func _updatePreferredContentSize() {
        guard sizingOptions.contains(.preferredContentSize), let hosting = _hostingView else { return }
        let ideal = hosting._contentSize(.unspecified)
        if preferredContentSize != ideal { preferredContentSize = ideal }
    }
}
