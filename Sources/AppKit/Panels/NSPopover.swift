import Foundation
import ShimSupport
import WSUPlatform

// A popover: its content view controller's view in a popover's window of
// AppKit's own (`_NSPopoverWindow`, Popovers.swift), which the platform shows
// as a popover of the window the positioning view is in.
//
// Where the platform decides:
// - Closing. The platform's popover closes on a press outside it, an Escape
//   nothing took, or its window being deactivated, hidden, minimized or
//   closed: a transient popover's way. A popover of another behavior closes
//   so too, and its delegate hears of it as of any close. `behavior` is kept.
// - Placement. The platform puts the popover against the preferred edge and
//   does not flip it to another.
// - Animation. The platform shows and takes away popovers as it does; `animates`
//   is kept.
// Detaching a popover to a window is not done: `popoverShouldDetach(_:)` is
// never asked.

/// A means to display additional content related to existing content on the screen.
@preconcurrency @MainActor open class NSPopover: NSResponder, NSAppearanceCustomization {
    /// The appearance and disappearance behavior of a popover.
    public enum Behavior: Int, Sendable {
        /// Your application assumes responsibility for closing the popover.
        case applicationDefined = 0
        /// The system will close the popover when the user interacts with a
        /// user interface element outside the popover.
        case transient = 1
        /// The system will close the popover when the user interacts with
        /// user interface elements in the window containing the popover's
        /// positioning view.
        case semitransient = 2
    }

    /// Values that specify the reason for the `willCloseNotification` notification.
    public struct CloseReason: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        /// The popover has been closed in a standard way.
        public static let standard = CloseReason(rawValue: "NSPopoverCloseReasonStandard")
        /// The popover has been closed because it is being detached to a window.
        public static let detachToWindow = CloseReason(rawValue: "NSPopoverCloseReasonDetachToWindow")
    }

    /// Sent before the popover is shown.
    public static let willShowNotification = NSNotification.Name("NSPopoverWillShowNotification")
    /// Sent after the popover has been shown.
    public static let didShowNotification = NSNotification.Name("NSPopoverDidShowNotification")
    /// Sent before the popover is closed.
    public static let willCloseNotification = NSNotification.Name("NSPopoverWillCloseNotification")
    /// Sent after the popover has closed.
    public static let didCloseNotification = NSNotification.Name("NSPopoverDidCloseNotification")
    /// The `userInfo` key of `willCloseNotification` whose value is the `CloseReason`.
    public static let closeReasonUserInfoKey = "NSPopoverCloseReasonKey"

    public override init() {
        super.init()
    }

    public required init?(coder: NSCoder) { unimplemented() }

    /// Specifies the behavior of the popover.
    open var behavior: Behavior = .applicationDefined

    /// The appearance of the popover.
    open var appearance: NSAppearance? {
        didSet { _window?.appearance = appearance }
    }

    /// The appearance used when the popover is displayed onscreen: its own,
    /// or else that of the view it points at.
    open var effectiveAppearance: NSAppearance {
        appearance ?? _positioningView?.effectiveAppearance ?? NSApplication.shared.effectiveAppearance
    }

    /// Specifies if the popover is to be animated.
    open var animates: Bool = true

    /// The view controller that manages the content of the popover. Setting
    /// it sets the content size to its view's size.
    open var contentViewController: NSViewController? {
        didSet {
            guard contentViewController !== oldValue else { return }
            guard !isShown else { unimplemented("replacing the content view controller of a shown popover") }
            oldValue?._presentingPopover = nil
            contentViewController?._presentingPopover = self
            if let controller = contentViewController { _contentSize = controller.view.frame.size }
        }
    }

    private var _contentSize: NSSize = .zero

    /// The content size of the popover: the content view controller's
    /// preferred content size when it has one, as AppKit's popover follows
    /// it, and otherwise the size set here or by setting the content view
    /// controller.
    open var contentSize: NSSize {
        get {
            if let preferred = contentViewController?.preferredContentSize, preferred != .zero { return preferred }
            return _contentSize
        }
        set {
            _contentSize = newValue
            _resizeShown()
        }
    }

    /// The rectangle within the positioning view relative to which the
    /// popover is positioned.
    open var positioningRect: NSRect = .zero {
        didSet {
            if isShown, positioningRect != oldValue { unimplemented("moving a shown popover by its positioning rectangle") }
        }
    }

    /// The delegate of the popover.
    open weak var delegate: (any NSPopoverDelegate)?

    /// The display state of the popover.
    open private(set) var isShown = false

    /// Whether the popover has been detached to a window: never, here.
    open var isDetached: Bool { false }

    private var _window: _NSPopoverWindow?
    private weak var _positioningView: NSView?

    /// Shows the popover anchored to `positioningRect` in `positioningView`,
    /// against `preferredEdge` of it. A popover shown already stays where it is.
    open func show(relativeTo positioningRect: NSRect, of positioningView: NSView, preferredEdge: NSRectEdge) {
        guard !isShown else { return }
        guard let controller = contentViewController else {
            preconditionFailure("NSPopover.show(relativeTo:of:preferredEdge:) needs a content view controller")
        }
        guard let parent = positioningView.window, let anchor = _anchor(for: positioningRect, in: positioningView) else {
            return
        }
        self.positioningRect = positioningRect
        _positioningView = positioningView
        _post(NSPopover.willShowNotification) { $0.popoverWillShow($1) }
        let window = _NSPopoverWindow(contentSize: contentSize)
        window.appearance = appearance
        controller.viewWillAppear()
        window.contentView = controller.view
        let shown = window._show(relativeTo: anchor.element, anchorRect: anchor.rect,
                                 preferredEdge: _platformEdge(preferredEdge, flipped: anchor.isFlipped),
                                 parent: parent) { [weak self] in self?._platformClosed() }
        guard shown else {
            window.contentView = nil
            return
        }
        _window = window
        isShown = true
        controller.viewDidAppear()
        _post(NSPopover.didShowNotification) { $0.popoverDidShow($1) }
    }

    /// Attempts to close the popover: not when its delegate's
    /// `popoverShouldClose(_:)` says no.
    open func performClose(_ sender: Any?) {
        guard isShown else { return }
        if let delegate, !delegate.popoverShouldClose(self) { return }
        close()
    }

    /// Forces the popover to close without consulting its delegate.
    open func close() {
        guard isShown, let window = _window else { return }
        _post(NSPopover.willCloseNotification, reason: .standard) { $0.popoverWillClose($1) }
        contentViewController?.viewWillDisappear()
        isShown = false
        window.close()
        _didClose(window)
    }

    /// The platform closed the popover: its delegate hears of it as of any close.
    private func _platformClosed() {
        guard isShown, let window = _window else { return }
        _post(NSPopover.willCloseNotification, reason: .standard) { $0.popoverWillClose($1) }
        contentViewController?.viewWillDisappear()
        isShown = false
        _didClose(window)
    }

    private func _didClose(_ window: _NSPopoverWindow) {
        window.contentView = nil
        _window = nil
        contentViewController?.viewDidDisappear()
        _post(NSPopover.didCloseNotification) { $0.popoverDidClose($1) }
    }

    /// The content view controller would like another size.
    func _contentPreferredSizeDidChange() {
        _resizeShown()
    }

    private func _resizeShown() {
        guard isShown, let window = _window, window.frame.size != contentSize else { return }
        window.setContentSize(contentSize)
    }

    // MARK: Where it points

    /// The element the popover points into, and `rect` in it: that of the
    /// positioning view, or of the nearest view above it that has one.
    private func _anchor(for rect: NSRect, in view: NSView) -> (element: any PlatformElement, rect: CGRect, isFlipped: Bool)? {
        var holder: NSView? = view
        while let current = holder, current._element == nil { holder = current.superview }
        guard let holder, let element = holder._element else { return nil }
        let local = holder === view ? rect : view.convert(rect, to: holder)
        let space = holder._elementSpace
        let x = (local.minX - space.bounds.minX) * space.scaleX
        let y = space.isFlipped ? (local.minY - space.bounds.minY) * space.scaleY
                                : (space.bounds.maxY - local.maxY) * space.scaleY
        return (element, CGRect(x: x, y: y, width: local.width * space.scaleX, height: local.height * space.scaleY),
                view.isFlipped)
    }

    /// The edge of the positioning rectangle, as the platform names it: in
    /// a flipped view the rectangle's minimum y is its top.
    private func _platformEdge(_ edge: NSRectEdge, flipped: Bool) -> PopoverEdge {
        switch edge {
        case .minX: return .leading
        case .maxX: return .trailing
        case .minY: return flipped ? .top : .bottom
        case .maxY: return flipped ? .bottom : .top
        }
    }

    // MARK: Notifications

    private func _post(_ name: NSNotification.Name, reason: CloseReason? = nil,
                       delegateMethod: (any NSPopoverDelegate, Notification) -> Void) {
        let userInfo: [AnyHashable: Any]? = reason.map { [NSPopover.closeReasonUserInfoKey: $0.rawValue] }
        let notification = Notification(name: name, object: self, userInfo: userInfo)
        if let delegate { delegateMethod(delegate, notification) }
        NotificationCenter.default.post(notification)
    }
}

/// A set of optional methods that a popover delegate can implement to
/// provide additional or custom functionality. The extension below gives each
/// the behavior AppKit has when the delegate does not implement it.
@preconcurrency @MainActor public protocol NSPopoverDelegate: NSObjectProtocol {
    /// Allows a delegate to override a close request.
    func popoverShouldClose(_ popover: NSPopover) -> Bool
    /// Invoked when the popover will show.
    func popoverWillShow(_ notification: Notification)
    /// Invoked when the popover has been shown.
    func popoverDidShow(_ notification: Notification)
    /// Invoked when the popover is about to close.
    func popoverWillClose(_ notification: Notification)
    /// Invoked when the popover did close.
    func popoverDidClose(_ notification: Notification)
    /// Whether a popover should detach to a window. Never asked here.
    func popoverShouldDetach(_ popover: NSPopover) -> Bool
    /// Indicates that a popover has been released while detached. Never sent here.
    func popoverDidDetach(_ popover: NSPopover)
    /// The window a detaching popover's content goes to. Never asked here.
    func detachableWindow(for popover: NSPopover) -> NSWindow?
}

extension NSPopoverDelegate {
    public func popoverShouldClose(_ popover: NSPopover) -> Bool { true }
    public func popoverWillShow(_ notification: Notification) {}
    public func popoverDidShow(_ notification: Notification) {}
    public func popoverWillClose(_ notification: Notification) {}
    public func popoverDidClose(_ notification: Notification) {}
    public func popoverShouldDetach(_ popover: NSPopover) -> Bool { false }
    public func popoverDidDetach(_ popover: NSPopover) {}
    public func detachableWindow(for popover: NSPopover) -> NSWindow? { nil }
}
