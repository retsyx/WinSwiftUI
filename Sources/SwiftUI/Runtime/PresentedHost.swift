import Foundation
import WSUAppKit
import WSUPlatform

// A second host: a tree of views shown outside the layout of the tree that
// owns it. A sheet's and a popover's content are shown in one, and so is a
// drag's preview; the scene layer can show a window's content in one too.
//
// The owner gives the content and the environment to show it in, and runs
// the content's pass from its own pass. The content's own state changes ask
// the owner for that pass, so that both trees settle together and nothing
// runs outside the owner's rhythm. The content is laid out at its ideal size,
// the size it takes when offered nothing (`sizeThatFits(.unspecified)`), and
// committed into a root container element of its own, which the owner hands
// to the platform.
//
// Like a hosting view, a presented host builds nothing until its first pass.
// State lives in its nodes, so a new presented host starts afresh.

/// The root view of a presented host: the content, in the environment the
/// owner gave it. The host's own environment is not used, so that a new
/// environment updates the content once instead of rebuilding it twice.
internal struct _PresentedRoot: View, _PrimitiveView {
    typealias Body = Never

    var content: any View
    var environment: EnvironmentValues

    @MainActor func _makeNode() -> _ViewNode { _PresentedRootNode() }
}

/// The node of `_PresentedRoot`.
@MainActor
internal final class _PresentedRootNode: _ForwardingNode {
    override func update(_ view: any View) {
        guard let root = view as? _PresentedRoot else { return }
        child = reconcile(child, with: root.content, environment: root.environment)
    }

    override var debugName: String { "PresentedRoot" }
}

/// A tree of views shown in a root element of its own, outside the layout of
/// the tree that owns it.
@MainActor
internal final class _PresentedHost {
    private let services: any PlatformServices
    private let requestPass: @MainActor () -> Void
    private var host: _ViewHost?
    private var pending: _PresentedRoot?
    /// Set when the content changed or asked for a pass, and cleared by the pass.
    private(set) var needsPass = true
    /// While the owner drives the host, the host's own requests for a pass
    /// are the owner's business already.
    private var isDriving = false
    private(set) var isTornDown = false

    /// The element the content is shown in, made by the first pass. Its frame
    /// is the content's size, at the origin.
    private(set) var rootElement: (any PlatformElement)?

    /// The content's ideal size as of the last pass; nil before the first.
    private(set) var size: CGSize?

    /// A host that shows its content through `services`. `requestPass` is
    /// called when the content needs a pass; the owner arranges for its own
    /// pass, in which it calls `update()`.
    init(services: any PlatformServices, requestPass: @escaping @MainActor () -> Void) {
        self.services = services
        self.requestPass = requestPass
    }

    /// The tree, for inspection. Nil before the first pass.
    var viewHost: _ViewHost? { host }

    /// The AppKit view the content is shown in, if it is shown in one (a
    /// popover's or a sheet's window's content view): the tree's owner view,
    /// from its first pass if it is given before. Its representables, scroll
    /// views, text fields and controls' stand-ins are AppKit views in it.
    weak var ownerView: NSView? {
        didSet { host?.ownerView = ownerView }
    }

    /// Gives the content a new value and the environment to show it in. The
    /// next `update()` applies them; nothing is built here.
    func setContent(_ view: any View, environment: EnvironmentValues) {
        guard !isTornDown else { return }
        pending = _PresentedRoot(content: view, environment: environment)
        needsPass = true
    }

    /// Runs the content's pass if it changed or asked for one.
    /// Returns whether its size changed.
    @discardableResult
    func updateIfNeeded() -> Bool {
        guard needsPass else { return false }
        return update()
    }

    /// Runs the content's pass: builds the tree the first time, applies the
    /// content last given, measures the ideal size, lays the content out at
    /// that size and commits it to the root element. Returns whether the
    /// size changed.
    @discardableResult
    func update() -> Bool {
        guard !isTornDown else { return false }
        isDriving = true
        defer { isDriving = false }
        needsPass = false
        let host = self.host ?? makeHost()
        if let pending {
            self.pending = nil
            host.setRoot(pending)
        }
        // The first measurement is made before there is a root element, so
        // that nothing is committed at a size the content does not take.
        let ideal = host.sizeThatFits(.unspecified)
        let root: any PlatformElement
        if let existing = rootElement {
            root = existing
        } else {
            root = services.makeContainer()
            rootElement = root
            host.rootElement = root
        }
        let changed = ideal != size
        if changed {
            size = ideal
            host.size = ideal
            root.frame = CGRect(origin: .zero, size: ideal)
        }
        host.update()
        return changed
    }

    private func makeHost() -> _ViewHost {
        let host = _ViewHost(services: services)
        host.ownerView = ownerView
        host.scheduleUpdate = { [weak self] in
            guard let self, !self.isDriving, !self.isTornDown else { return }
            self.needsPass = true
            self.requestPass()
        }
        self.host = host
        return host
    }

    /// Ends the content: its nodes are unmounted, so that their disappear
    /// actions run and their tasks end, and their elements leave the root
    /// element. The host is not used again.
    func tearDown() {
        guard !isTornDown else { return }
        isDriving = true
        defer { isDriving = false }
        if let host {
            host.setRoot(EmptyView())
            host.update()
        }
        pending = nil
        isTornDown = true
        host = nil
    }
}
