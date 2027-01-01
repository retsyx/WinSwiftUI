import Foundation
import Observation
import WSUAppKit
import WSUPlatform

// SwiftUI inside AppKit, and AppKit inside SwiftUI.
//
// A hosting view owns a `_ViewHost` and shows its content through an element
// of its own, which AppKit keeps inside the view's element
// (`NSView._hostedElement`). A representable's AppKit view is a subview of
// its AppKit container (see AppKitContainers.swift): the hosting view, or the
// document view of the `ScrollView` it is in, as on macOS, so that
// `superview`, `enclosingScrollView`, `hitTest`, coordinate conversion and the
// responder chain are AppKit's own. Its element, though, is placed by the
// commit step among SwiftUI's elements, at the node's place in the drawing
// order, so that SwiftUI content can be drawn above and below it and an
// effect around it applies to it.

// MARK: - The host's side

extension _ViewHost {
    /// The size the content takes for a proposal, without placing anything.
    /// Pending changes are brought up to date first.
    func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        update()
        var items: [any _LayoutItem] = []
        root.appendItems(to: &items)
        var size = CGSize.zero
        for item in items {
            let itemSize = item.sizeThatFits(proposal)
            size.width = max(size.width, itemSize.width)
            size.height = max(size.height, itemSize.height)
        }
        return size
    }
}

/// A node that shows an AppKit view: a representable's, a scroll view's
/// `NSScrollView`, or a text field's `NSTextField`.
@MainActor
internal protocol _HostedViewNode: _ViewNode {
    /// The AppKit view, once made, while the node shows it.
    var hostedView: NSView? { get }

    /// Whether the node is shown as its AppKit view now. A node that can
    /// also show itself through elements of its own (a scroll view or a text
    /// field in a host with no owner view) answers false meanwhile, and is
    /// committed as an element node. True by default.
    var showsAppKitView: Bool { get }

    /// Puts the view in its AppKit container. The host calls it on every
    /// such node, parents first, when its owner view changes. Safe to call
    /// again.
    func attachHostedView()

    /// Called by the commit step as it reaches the view, in drawing order,
    /// with what the content around the node says: whether it is hidden
    /// (`hidden()` above it), and whether it takes hits (false under
    /// `allowsHitTesting(false)`). A node pushes what its view shows here,
    /// as an element node does in `updateElement`. Nothing by default.
    func hostedViewWillCommit(hidden: Bool, takesHits: Bool)
}

extension _HostedViewNode {
    var showsAppKitView: Bool { true }

    func hostedViewWillCommit(hidden: Bool, takesHits: Bool) {}

    func attachHostedView() {
        attachToAppKitContainer()
    }

    /// Makes the view a subview of its AppKit container, with its element
    /// left for the commit step to place. Safe to call again. In a host that
    /// is in no view the view stays where it is, and the view of a node that
    /// is left out is in none until the node is shown.
    func attachToAppKitContainer() {
        guard !isLeftOut, let view = hostedView, let container = _appKitContainer(of: self)?.view else { return }
        if view.superview !== container {
            container.addSubview(view)
        }
        // Removing a view from its superview hands its element back to
        // AppKit, so this is said again after every move.
        if !view._elementIsPlacedByHost { view._elementIsPlacedByHost = true }
        view._platformElementDidChange = { [weak self] in
            // The element appears when the view enters a window and goes when
            // it leaves; either way the tree has to be committed again.
            MainActor.assumeIsolated { self?.host?.setNeedsLayout() }
        }
    }

    func detachHostedView() {
        guard let view = hostedView else { return }
        view._platformElementDidChange = nil
        view.removeFromSuperview()
    }
}

/// What a hosting view keeps: the host, and the element its content is shown in.
///
/// Nothing is built when a hosting view is made or given a root view. The
/// node tree is built the first time the view is laid out or asked for a
/// size, which is also the first time a platform is needed; a hosting view
/// that is made and never shown costs nothing and evaluates no `body`.
@MainActor
internal final class _HostingCore {
    private weak var view: NSView?
    private var rootElement: (any PlatformElement)?
    private var pendingRootView: (any View)?
    /// Environment values the owner of the hosting view supplies: a scene
    /// gives its windows their actions here.
    var baseEnvironment = EnvironmentValues() {
        didSet { environmentIsStale = true }
    }

    init(view: NSView) {
        self.view = view
        screenReaderObserver = NotificationCenter.default.addObserver(
            forName: _ScreenReader.didChange, object: nil, queue: nil) { [weak view] _ in
            MainActor.assumeIsolated { view?.needsLayout = true }
        }
    }

    private nonisolated(unsafe) var screenReaderObserver: (any NSObjectProtocol)?

    deinit {
        if let screenReaderObserver { NotificationCenter.default.removeObserver(screenReaderObserver) }
    }

    /// Whether the content has been shown in the view.
    var hasRootElement: Bool { rootElement != nil }

    /// The host, made on first use.
    private(set) lazy var host: _ViewHost = {
        let host = _ViewHost(services: Platform.current)
        host.ownerView = view
        host.scheduleUpdate = { [weak view] in
            // AppKit lays views out in the window's display pass, before the
            // loop waits; SwiftUI's pass runs from the hosting view's `layout()`.
            view?.needsLayout = true
        }
        return host
    }()

    func setRootView(_ rootView: any View) {
        pendingRootView = rootView
        view?.needsLayout = true
    }

    /// Gives the host the root view it is waiting to show, and the
    /// environment of the moment.
    func prepare() {
        applyEnvironment()
        if let rootView = pendingRootView {
            pendingRootView = nil
            host.setRoot(rootView)
        }
    }

    /// Shows the content in the view: called when the view has an element to
    /// show it in. The root element is made once and kept.
    func attach() {
        guard let view else { return }
        if rootElement == nil { rootElement = Platform.current.makeContainer() }
        if view._hostedElement !== rootElement { view._hostedElement = rootElement }
        host.rootElement = rootElement
    }

    /// Brings the content in line with the view's size and appearance, and
    /// runs a pass.
    func layout() {
        guard let view else { return }
        attach()
        prepare()
        host.size = view.bounds.size
        host.update()
        if applyPreferredColorScheme() {
            // The content is shown in the scheme it asked for from its first
            // pass, not one display pass later.
            prepare()
            host.update()
        }
        traceLayout()
    }

    // MARK: The window's appearance

    /// Whether the content's `preferredColorScheme` sets the window's
    /// appearance. A scene's window sets it from its content itself.
    var setsWindowAppearance = true
    /// The window whose appearance the content's preferred colour scheme
    /// set, and the appearance the window had before.
    private weak var schemeWindow: NSWindow?
    private var appearanceBeforeScheme: NSAppearance?

    /// Apple applies a preferred colour scheme to the nearest enclosing
    /// presentation; for content in a hosting view that is the view's
    /// window, whose appearance it sets, so that the window's chrome and all
    /// of its content take the scheme. When the content no longer states
    /// one, the window gets back the appearance it had. Apple does not say
    /// what happens when two hosting views in one window state different
    /// schemes; the last laid out wins. Returns whether the window's
    /// appearance changed.
    private func applyPreferredColorScheme() -> Bool {
        guard setsWindowAppearance, let window = view?.window else { return false }
        guard let scheme = host.preferredColorScheme else {
            guard schemeWindow === window else { return false }
            schemeWindow = nil
            let changed = window.appearance != appearanceBeforeScheme
            window.appearance = appearanceBeforeScheme
            _pushPlatformTheme(of: window)
            return changed
        }
        if schemeWindow !== window {
            schemeWindow = window
            appearanceBeforeScheme = window.appearance
        }
        let wanted: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
        let changed = window.appearance?.name != wanted
        if changed { window.appearance = NSAppearance(named: wanted) }
        _pushPlatformTheme(of: window)
        return changed
    }

    // MARK: Tracing

    /// `WSU_TRACE_LAYOUT=1` prints the tree of nodes with their frames, in
    /// the host's coordinates, to standard error after each of a hosting
    /// view's first passes at a new size: what layout decided, on any
    /// platform.
    private static let tracesLayout = ProcessInfo.processInfo.environment["WSU_TRACE_LAYOUT"] == "1"
    private var tracedSizes: [CGSize] = []

    private func traceLayout() {
        guard Self.tracesLayout, tracedSizes.count < 4, !tracedSizes.contains(host.size) else { return }
        tracedSizes.append(host.size)
        var lines = ["WinSwiftUI layout of \(view.map { "\(type(of: $0))" } ?? "?") at \(host.size)"]
        func visit(_ node: _ViewNode, depth: Int) {
            guard lines.count < 2000 else { return }
            // A wrapper has no frame of its own: the frame of the item it
            // presents its content as is the one that tells.
            var frame = node.frame
            if frame == .zero {
                var items: [any _LayoutItem] = []
                node.appendItems(to: &items)
                if items.count == 1 { frame = items[0].frame }
            }
            lines.append(String(repeating: "  ", count: depth) + "\(node.debugName) "
                + "(\(Int(frame.minX)), \(Int(frame.minY))) \(Int(frame.width)) x \(Int(frame.height))")
            for child in node.children { visit(child, depth: depth + 1) }
        }
        visit(host.root, depth: 0)
        FileHandle.standardError.write(Data((lines.joined(separator: "\n") + "\n").utf8))
    }

    /// The environment around the hosting view, when it is in the view of a
    /// representable: the content continues the view tree the representable
    /// is in, as on macOS, and has the representable's environment. Nil for a
    /// hosting view that is in no SwiftUI content.
    private func surroundingEnvironment() -> EnvironmentValues? {
        var ancestor = view
        while let current = ancestor {
            if let node = current._maker as? any _RepresentableViewMaker { return node.environment(for: self) }
            ancestor = current.superview
        }
        return nil
    }

    /// The surrounding environment applied last.
    private var surroundings: EnvironmentValues?

    /// The environment around the hosting view may have changed: if it has,
    /// the next pass takes the new one.
    func surroundingsDidChange(to environment: EnvironmentValues) {
        guard let surroundings, !host.isSameEnvironment(surroundings, environment) else { return }
        view?.needsLayout = true
    }

    private func applyEnvironment() {
        let surrounding = surroundingEnvironment()
        switch (surroundings, surrounding) {
        case (nil, nil): break
        case (let old?, let new?) where host.isSameEnvironment(old, new): break
        default:
            surroundings = surrounding
            environmentIsStale = true
        }
        var environment = surrounding ?? baseEnvironment
        if let view {
            let isDark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            environment.colorScheme = isDark ? .dark : .light
            if let scale = view.window?.backingScaleFactor { environment.displayScale = scale }
        }
        environment.accessibilityVoiceOverEnabled = _ScreenReader.isRunning
        // Setting the environment rebuilds the tree, so only a change is passed on.
        if environment.colorScheme != host.environment.colorScheme
            || environment.displayScale != host.environment.displayScale
            || environment.accessibilityVoiceOverEnabled != host.environment.accessibilityVoiceOverEnabled
            || environmentIsStale {
            environmentIsStale = false
            host.environment = environment
        }
    }

    /// Set when `baseEnvironment` changes, which cannot be compared.
    private var environmentIsStale = true

    /// Performs the keyboard shortcut a key is, in the content or in what
    /// it presents. Content that has never been shown has no buttons on
    /// screen, and is not built for the asking.
    func performKeyShortcut(_ key: KeyEvent) -> Bool {
        guard rootElement != nil else { return false }
        return host.routeKeyShortcut(key) == .performed
    }

    /// Sends a key press to the content's focused view. Content that has
    /// never been shown has no focus.
    func performKeyPress(_ press: KeyPress, from responder: NSResponder?) -> Bool {
        guard rootElement != nil else { return false }
        return host.performKeyPress(press, from: responder)
    }
}

/// Gives a window's platform window the theme of the window's appearance:
/// dark, light, or the application's when it has none.
///
/// Work package 3.17A makes AppKit pass every window's appearance to its
/// platform window. Until it does, SwiftUI passes it for the windows whose
/// appearance it sets from a preferred colour scheme; afterwards this is a
/// second, harmless setting of the same theme, and can go.
@MainActor
internal func _pushPlatformTheme(of window: NSWindow) {
    guard let platformWindow = window.contentView?._platformElement?.window else { return }
    let theme: PlatformTheme
    if let appearance = window.appearance {
        theme = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    } else {
        theme = .system
    }
    if platformWindow.theme != theme { platformWindow.theme = theme }
}

/// What became of a key offered to a tree as a keyboard shortcut.
internal enum _KeyShortcutRouting {
    /// A button performed.
    case performed
    /// Nothing performed, and something modal is in front of the trees not
    /// yet asked, so they are not to be asked.
    case stopped
    case notFound
}

extension _ViewHost {
    /// Offers a key as a keyboard shortcut to what is in front first: the
    /// sheets and popovers shown from this tree, the last shown first, and
    /// what those show in turn; then this tree's own buttons. A sheet is
    /// modal, so a key its content has no shortcut for does not reach the
    /// buttons under it; a popover is not.
    func routeKeyShortcut(_ key: KeyEvent) -> _KeyShortcutRouting {
        var shown: [(host: _ViewHost, isModal: Bool)] = []
        root.walkShown { node in
            if let presenter = node as? any _AnyPresentingNode, let host = presenter.presentedViewHost {
                shown.append((host, presenter.presentationIsModal))
            }
        }
        for presentation in shown.reversed() {
            switch presentation.host.routeKeyShortcut(key) {
            case .performed: return .performed
            case .stopped: return .stopped
            case .notFound: if presentation.isModal { return .stopped }
            }
        }
        return performKeyShortcut(key) ? .performed : .notFound
    }
}

// MARK: - Representables

/// The node of a representable, as the hosting views inside its view see it.
@MainActor
internal protocol _RepresentableViewMaker: AnyObject {
    /// The representable's environment for `core`, which is told when it
    /// changes from now on.
    func environment(for core: _HostingCore) -> EnvironmentValues
}

/// A representable seen without its type.
@MainActor
internal func _makeRepresentableNode<R: NSViewRepresentable>(_ representable: R) -> _ViewNode {
    _RepresentableNode<R>()
}

/// The node of an `NSViewRepresentable`.
@MainActor
internal final class _RepresentableNode<R: NSViewRepresentable>: _ViewNode, _HostedViewNode, _RepresentableViewMaker {
    private var representable: R?
    private var coordinator: R.Coordinator?
    private var nsView: R.NSViewType?

    private struct Nested {
        weak var core: _HostingCore?
    }
    /// The hosting views in the view, which take the node's environment.
    private var nested: [Nested] = []

    func environment(for core: _HostingCore) -> EnvironmentValues {
        if !nested.contains(where: { $0.core === core }) {
            nested.removeAll { $0.core == nil }
            nested.append(Nested(core: core))
        }
        return environment
    }

    var hostedView: NSView? { nsView }

    private var context: R.Context? {
        guard let coordinator else { return nil }
        return R.Context(coordinator: coordinator, transaction: Transaction(), environment: environment)
    }

    override func update(_ view: any View) {
        guard let representable = view as? R else { return }
        self.representable = representable
        if coordinator == nil { coordinator = representable.makeCoordinator() }
        guard let context else { return }
        if nsView == nil {
            let made = representable.makeNSView(context: context)
            nsView = made
            made._maker = self
            // As in SwiftUI, a representable is measured again when it is
            // updated or when its view says its intrinsic size changed.
            made._intrinsicContentSizeDidChange = { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isMounted else { return }
                    self.invalidateLayout()
                    self.host?.setNeedsLayout()
                }
            }
            attachHostedView()
        }
        updateView()
        for entry in nested { entry.core?.surroundingsDidChange(to: environment) }
        // As in SwiftUI, an updated representable is measured again; if it
        // answers as before, what was laid out from it stands.
        keepsLayout = measuresAsBefore()
    }

    /// An `@Observable` value that `updateNSView` read has changed.
    override func refresh() {
        updateView()
    }

    /// Calls `updateNSView`. As in SwiftUI since macOS 14, reading an
    /// `@Observable` model there subscribes the node, so a change to what
    /// it read calls it again.
    private func updateView() {
        guard let representable, let nsView, let context else { return }
        withObservationTracking {
            representable.updateNSView(nsView, context: context)
        } onChange: { [weak self] in
            self?.invalidate()
        }
    }

    override func didMount() {
        attachHostedView()
    }

    override func willUnmount() {
        detachHostedView()
        nsView?._intrinsicContentSizeDidChange = nil
        nsView?._maker = nil
        if let nsView, let coordinator { R.dismantleNSView(nsView, coordinator: coordinator) }
        nsView = nil
        coordinator = nil
    }

    /// The representable's own answer if it gives one. Otherwise the AppKit
    /// view's: its intrinsic size along an axis where it has one, and what it
    /// is offered where it has none, as SwiftUI sizes a view that has no
    /// intrinsic size.
    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        guard let representable, let nsView, let context else { return .zero }
        if let size = representable.sizeThatFits(proposal, nsView: nsView, context: context) { return size }
        let intrinsic = nsView.intrinsicContentSize
        let offered = proposal.replacingUnspecifiedDimensions()
        return CGSize(width: intrinsic.width == NSView.noIntrinsicMetric ? offered.width : intrinsic.width,
                      height: intrinsic.height == NSView.noIntrinsicMetric ? offered.height : intrinsic.height)
    }

    override func place(at origin: CGPoint, size: CGSize) {
        super.place(at: origin, size: size)
        // The view's container is flipped, so its coordinates are the host's
        // moved to its origin: a hosting view's are the host's own, and a
        // document view's follow the scrolled document.
        let container = _appKitContainer(of: self)?.origin ?? .zero
        let frame = NSRect(x: origin.x - container.x, y: origin.y - container.y, width: size.width, height: size.height)
        if let nsView, nsView.frame != frame { nsView.frame = frame }
    }

    override var debugName: String { "\(R.self)" }
}

// MARK: - The hosting view

extension NSHostingView {
    /// The size the content takes for a proposal.
    internal func _contentSize(_ proposal: ProposedViewSize) -> CGSize {
        _core.prepare()
        return _core.host.sizeThatFits(proposal)
    }
}
