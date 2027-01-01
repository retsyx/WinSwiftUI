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
    /// The root of the hosted SwiftUI view hierarchy.
    public var rootView: Content {
        didSet { _core.setRootView(rootView) }
    }

    /// What the view constrains its size by.
    public var sizingOptions: NSHostingSizingOptions = .standardBounds {
        didSet { invalidateIntrinsicContentSize() }
    }

    /// The safe area regions the hosted content respects.
    public var safeAreaRegions: SafeAreaRegions = .all

    /// The host of the content, and the element it is shown in.
    internal lazy var _core = _HostingCore(view: self)

    /// Makes a hosting view for a SwiftUI view.
    public required init(rootView: Content) {
        self.rootView = rootView
        super.init(frame: .zero)
        _core.setRootView(rootView)
    }

    /// SwiftUI's coordinates start at the top left, so a representable's
    /// view has the frame its node has.
    open override var isFlipped: Bool { true }

    /// SwiftUI's pass runs here: AppKit lays its views out in the window's
    /// display pass, and the content asks for a pass by asking for layout.
    /// The hosting view arranges no subviews by constraints, so nothing of
    /// `NSView.layout()` is needed.
    open override func layout() {
        needsLayout = false
        _core.layout()
    }

    open override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            _core.attach()
            needsLayout = true
        } else {
            // A press sent through AppKit whose release can no longer come
            // here ends, as the platform ends a press whose element leaves
            // its window.
            _mouseEvents.cancelPresses()
        }
    }

    // MARK: Accessibility

    private var hasChildrenOfItsOwn = false

    /// The elements of the content as it is shown, laid out first if it is
    /// to be (Runtime/AccessibilityElements.swift), and the views an app
    /// added over it; or what was set, if anything was.
    open override func accessibilityChildren() -> [Any]? {
        if hasChildrenOfItsOwn { return super.accessibilityChildren() }
        layoutSubtreeIfNeeded()
        let added = subviews.filter {
            !$0._elementIsPlacedByHost && !($0 is any _StandInView) && !$0.isAccessibilityHidden()
        }
        return _accessibilityElements(of: [_core.host.root], parent: self) + added
    }

    open override func setAccessibilityChildren(_ accessibilityChildren: [Any]?) {
        hasChildrenOfItsOwn = accessibilityChildren != nil
        super.setAccessibilityChildren(accessibilityChildren)
    }

    // MARK: Mouse events sent through AppKit

    /// Delivers the mouse events an app sends through AppKit into the
    /// content (Runtime/AppKitEvents.swift).
    internal lazy var _mouseEvents = _AppKitMouseDispatcher(view: self)

    // As Apple's hosting view, which "coordinates event delivery", this
    // takes the mouse events AppKit sends it, and those its subviews pass up
    // the responder chain. One an app made and sent through AppKit goes into
    // the content where the platform would have sent a real one. What the
    // content does not take, and every event the platform delivered (which
    // has been offered to the content already), goes on up the chain.

    open override func mouseDown(with event: NSEvent) {
        if !_mouseEvents.mouseDown(event) { super.mouseDown(with: event) }
    }

    open override func mouseDragged(with event: NSEvent) {
        if !_mouseEvents.mouseDragged(event) { super.mouseDragged(with: event) }
    }

    open override func mouseUp(with event: NSEvent) {
        if !_mouseEvents.mouseUp(event) { super.mouseUp(with: event) }
    }

    open override func rightMouseDown(with event: NSEvent) {
        if _mouseEvents.mouseDown(event) { return }
        _platformShowsContextMenu = event._isFromPlatform
        defer { _platformShowsContextMenu = false }
        super.rightMouseDown(with: event)
    }

    /// The user's own secondary press is being handled: the platform opens
    /// the content's context menu, which is its element's.
    private var _platformShowsContextMenu = false

    /// The menu a secondary press at the event's place shows: the view's
    /// own, or the nearest `contextMenu` of the content there, as a menu
    /// whose items do what choosing them does.
    open override func menu(for event: NSEvent) -> NSMenu? {
        if let menu = super.menu(for: event) { return menu }
        return _platformShowsContextMenu ? nil : _mouseEvents.contextMenu(for: event)
    }

    open override func rightMouseDragged(with event: NSEvent) {
        if !_mouseEvents.mouseDragged(event) { super.rightMouseDragged(with: event) }
    }

    open override func rightMouseUp(with event: NSEvent) {
        if !_mouseEvents.mouseUp(event) { super.rightMouseUp(with: event) }
    }

    open override func otherMouseDown(with event: NSEvent) {
        if !_mouseEvents.mouseDown(event) { super.otherMouseDown(with: event) }
    }

    open override func otherMouseDragged(with event: NSEvent) {
        if !_mouseEvents.mouseDragged(event) { super.otherMouseDragged(with: event) }
    }

    open override func otherMouseUp(with event: NSEvent) {
        if !_mouseEvents.mouseUp(event) { super.otherMouseUp(with: event) }
    }

    open override func scrollWheel(with event: NSEvent) {
        if !_mouseEvents.scrollWheel(event) { super.scrollWheel(with: event) }
    }

    /// A key pressed in the window is first offered here, as a key
    /// equivalent: the button in the content whose keyboard shortcut it is
    /// performs. AppKit views inside the content are asked first.
    open override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard event.type == .keyDown, let key = event._record.platformKey else { return false }
        return _core.performKeyShortcut(key)
    }

    /// A key the first responder is about to get goes to the `onKeyPress`
    /// actions around the focused view first (Runtime/KeyPresses.swift).
    open override func _takesKeyBeforeFirstResponder(_ event: NSEvent) -> Bool {
        if super._takesKeyBeforeFirstResponder(event) { return true }
        guard let press = KeyPress(event) else { return false }
        return _core.performKeyPress(press, from: window?.firstResponder)
    }

    /// Escape, interpreted by an AppKit view inside the content and sent up
    /// the responder chain: the exit command (`onExitCommand`) of the view
    /// that holds the first responder, or of the focused view, runs; with
    /// none, the command goes on up the chain (Runtime/ExitCommands.swift).
    open override func cancelOperation(_ sender: Any?) {
        if _core.performExitCommand(from: window?.firstResponder) { return }
        super.cancelOperation(sender)
    }

    open override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    open override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    /// The content's ideal size, when the sizing options ask for it.
    open override var intrinsicContentSize: NSSize {
        guard sizingOptions.contains(.intrinsicContentSize) else {
            return NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
        }
        return _contentSize(.unspecified)
    }

    /// The size the content takes when nothing constrains it.
    open override var fittingSize: NSSize { _contentSize(.unspecified) }

    /// Hosting views are not archived.
    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("NSHostingView cannot be decoded from an archive")
    }
}
