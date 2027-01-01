import Foundation
import WSUAppKit
import WSUPlatform

// Sheets, popovers and alerts.
//
// The binding is the truth. A presenter reads its item (or flag) at the end
// of each pass in which it took part, and when what is shown differs from
// what the binding says, it brings the two together just after the pass, from
// the platform's queue: by then the commit has put the presenter's elements
// in their window, which a popover needs for its anchor. A presentation
// appears after the pass in which its item becomes non-nil and disappears
// after the pass in which it becomes nil; for the `item:` forms, an item with
// a different identity ends the presentation and starts a new one.
//
// When the user or the platform ends a presentation (a popover's light
// dismissal, the content's `dismiss` action, an alert's button), the node
// writes the binding. A presentation ended by the binding is not written
// back, and one ended by the node is not ended again when the binding
// follows. A presenter that leaves the tree ends what it shows and writes
// its binding as a dismissal would. `onDismiss` runs once per presentation,
// however it ends, after the content's own disappear actions.
//
// Where Apple says nothing, this runtime chose: a binding is written only
// while it still holds the item that was shown, so a dismissal never clears
// an item the app has meanwhile replaced; a presentation the platform
// refuses (no window yet, a sheet already up) is not recorded and is tried
// again after the next pass that finds the binding still set; and the same
// item with new values gives the shown content new values, keeping its state.
//
// A sheet's and a popover's content is a second host (`_PresentedHost`),
// shown in a root element of its own that is handed to the platform. Its
// environment is the presenter's, taken when the presenter is updated, with
// a `dismiss` action that ends the presentation. It is laid out at its ideal
// size. Its own state changes ask the presenting host for a pass, and the
// presenter runs the content's pass from that pass (`treeDidLayout`). Its
// state lives in its own nodes, so each presentation starts afresh.
//
// When the presenter is in an AppKit window, the content is shown in an
// AppKit window of its own, as on a Mac, whose content view
// (`_PresentedContentView`) holds its root element and is its host's owner
// view: a sheet in an `NSPanel` begun as a sheet, a popover in a popover's
// window (`_NSPopoverWindow`, AppKit's Panels/Popovers.swift). So the AppKit
// views in the content (representables' views, scroll views, text fields,
// controls' stand-ins) are shown, and have a window, a first responder and
// a responder chain, as in a hosting view.
//
// An alert is the platform's: its title, message and buttons are read from
// the modifier's views, which are built as nodes the way a menu's content
// is, and never laid out or committed.

// MARK: - Identity

/// The identity of a presented item: its `id` when it is `Identifiable`,
/// and one fixed identity otherwise (the `isPresented:` forms present `()`).
internal func _presentationIdentity(of item: Any) -> AnyHashable {
    if let identifiable = item as? any Identifiable { return _identity(of: identifiable) }
    return AnyHashable(_UnidentifiedItem())
}

private func _identity<T: Identifiable>(of item: T) -> AnyHashable {
    AnyHashable(item.id)
}

private struct _UnidentifiedItem: Hashable {}

/// A node held weakly by work posted to the platform's queue.
internal final class _PostedReference<Node: AnyObject>: @unchecked Sendable {
    weak var node: Node?
    init(_ node: Node) { self.node = node }
}

/// Something a presenter reads itself, outside a body: its binding, or the
/// closure that makes its content. When what was read of an observable model
/// changes, the presenter is refreshed. It is refreshed for each change of the
/// content it shows as well, and reads again only what has changed.
@MainActor
internal final class _PresenterReading {
    private(set) var hasChanged = false
    private let reading = _ObservedReading()

    func read<Value>(for node: _ViewNode, _ body: () -> Value) -> Value {
        hasChanged = false
        return reading.read(body) { [weak self, weak node] in
            _onMainActor { self?.hasChanged = true }
            node?.invalidate()
        }
    }
}

// MARK: - Presentations

/// One appearance of a sheet's or a popover's content.
@MainActor
internal final class _Presentation {
    let identity: AnyHashable
    let content: _PresentedHost
    private(set) var isEnded = false
    /// The window a sheet is shown on.
    weak var window: (any PlatformWindow)?
    /// What the content's `dismiss` action reaches.
    private(set) var dismissTarget: _PresentationDismissTarget!

    init(identity: AnyHashable, content: _PresentedHost, owner: _PresentationOwner) {
        self.identity = identity
        self.content = content
        dismissTarget = _PresentationDismissTarget(presentation: self, owner: owner)
    }

    /// Marks the presentation ended. Returns false when it already was.
    func markEnded() -> Bool {
        guard !isEnded else { return false }
        isEnded = true
        return true
    }
}

/// A node that presents content and can be asked to end a presentation.
@MainActor
internal protocol _PresentationOwner: AnyObject {
    func endFromContent(_ presentation: _Presentation)
}

/// The target of the `dismiss` action inside presented content: it ends the
/// presentation, if it is still shown, and writes the binding.
internal final class _PresentationDismissTarget: _DismissTarget {
    private weak var presentation: _Presentation?
    private weak var owner: (any _PresentationOwner)?

    @MainActor
    init(presentation: _Presentation, owner: any _PresentationOwner) {
        self.presentation = presentation
        self.owner = owner
        super.init()
    }

    @MainActor override func dismiss() {
        guard let presentation, let owner else { return }
        owner.endFromContent(presentation)
    }
}

/// A sheet's or a popover's node seen without its modifier's type.
@MainActor
internal protocol _AnyPresentingNode: _ViewNode {
    /// The tree of the content shown now, if anything is shown and its
    /// first pass has run.
    var presentedViewHost: _ViewHost? { get }
    /// Whether what is shown keeps input from what is under it: a sheet
    /// does, a popover does not.
    var presentationIsModal: Bool { get }
}

extension _ViewHost {
    /// The trees of the sheets and popovers shown from this tree and from
    /// the content they show, in turn: those shown from a presentation come
    /// after it. The window layer sends keys to the last of them first, so
    /// that a button in a sheet answers its keyboard shortcut (LAD's image
    /// sheet closes on Escape this way).
    var presentedHosts: [_ViewHost] {
        var hosts: [_ViewHost] = []
        func gather(_ host: _ViewHost) {
            host.root.walkShown { node in
                guard let presenter = node as? any _AnyPresentingNode, let shown = presenter.presentedViewHost else {
                    return
                }
                hosts.append(shown)
                gather(shown)
            }
        }
        gather(self)
        return hosts
    }
}

/// What sheets and popovers share: the binding, the content host, and when
/// to show and end. A subclass says how the platform shows the content.
@MainActor
internal class _PresentingNode<M>: _ModifierNode<M>, _PresentationOwner, _AnyPresentingNode {
    /// What is shown now; nil when nothing is.
    private(set) var presentation: _Presentation?
    private var reconcileIsPosted = false
    private let itemReading = _PresenterReading()
    private let contentReading = _PresenterReading()

    var presentedViewHost: _ViewHost? { presentation?.content.viewHost }
    var presentationIsModal: Bool { false }

    // MARK: Subclass's part

    /// The item the binding holds now, or nil.
    var currentItem: Any? { preconditionFailure("WinSwiftUI: \(Swift.type(of: self)) does not read its item") }
    /// Sets the binding to nil.
    func clearItem() { preconditionFailure("WinSwiftUI: \(Swift.type(of: self)) does not write its item") }
    /// The content for an item.
    func contentView(for item: Any) -> any View {
        preconditionFailure("WinSwiftUI: \(Swift.type(of: self)) has no content")
    }
    /// The action to run when a presentation ends.
    var dismissAction: (() -> Void)? { nil }
    /// Whether the platform has what it needs to show the content now.
    var canShow: Bool { false }
    /// Called before the content's first pass, which can then build it in
    /// the view it will be shown in. Nothing by default.
    func willShow(_ presentation: _Presentation) {}
    /// Shows the content's root element at `size`. Returns whether it is shown.
    func show(_ presentation: _Presentation, root: any PlatformElement, size: CGSize) -> Bool { false }
    /// Takes the content off the platform, for a presentation ended here.
    func hide(_ presentation: _Presentation, root: any PlatformElement) {}
    /// Called once the content has ended, however it ended, and when it
    /// could not be shown. Nothing by default.
    func didEnd(_ presentation: _Presentation) {}
    /// The content's ideal size changed while it is shown.
    func resize(_ presentation: _Presentation, root: any PlatformElement, to size: CGSize) {}

    // MARK: The tree

    /// The content of what is shown is not part of this tree: its
    /// preferences stay in its own host.
    override func reducePreference<K: PreferenceKey>(_ key: K.Type, into value: inout K.Value) {
        content?.reducePreference(key, into: &value)
    }

    override func didMount() {
        host?.observeLayout(self)
    }

    override func refresh() {
        if itemReading.hasChanged || contentReading.hasChanged { readAgain() }
    }

    override func modifierDidChange(from previous: M?) { readAgain() }

    /// Reads the binding, and gives what is shown new content for the same
    /// item. A different item is the posted reconciliation's business.
    private func readAgain() {
        let item = itemReading.read(for: self) { currentItem }
        guard let presentation, let item, _presentationIdentity(of: item) == presentation.identity else { return }
        setContent(of: presentation, for: item)
    }

    private func setContent(of presentation: _Presentation, for item: Any) {
        presentation.content.setContent(contentReading.read(for: self) { contentView(for: item) },
                                        environment: presentedEnvironment(for: presentation))
    }

    /// The presenter's environment, with what presented content adds.
    private func presentedEnvironment(for presentation: _Presentation) -> EnvironmentValues {
        var values = environment
        values.dismiss = DismissAction(_target: presentation.dismissTarget)
        values.isPresented = true
        values._isMenuContent = false
        // What is presented from a form is not part of it.
        values._isInGroupedForm = false
        values._isGroupedFormRow = false
        return values
    }

    /// The end of a pass in which this node or its content took part: the
    /// content's pass, then, if the binding and what is shown differ, a
    /// reconciliation just after the pass.
    override func treeDidLayout() {
        if let presentation, let root = presentation.content.rootElement {
            if presentation.content.updateIfNeeded(), let size = presentation.content.size {
                resize(presentation, root: root, to: size)
            }
        }
        let wanted = itemToShow.map(_presentationIdentity(of:))
        if wanted != presentation?.identity { postReconciliation() }
    }

    /// The binding's item, while the presenter is shown itself.
    private var itemToShow: Any? { isLeftOut ? nil : currentItem }

    private func postReconciliation() {
        guard !reconcileIsPosted, let platform = host?.elementPlatform else { return }
        reconcileIsPosted = true
        let reference = _PostedReference(self)
        platform.post { reference.node?.reconcilePresentation() }
    }

    /// Brings what is shown in line with the binding, as it is now.
    private func reconcilePresentation() {
        reconcileIsPosted = false
        guard isMounted else { return }
        let item = itemToShow
        let wanted = item.map(_presentationIdentity(of:))
        if let presentation, wanted != presentation.identity {
            end(presentation, writesBinding: false, platformEnded: false)
        }
        if presentation == nil, let item, let wanted {
            present(item, identity: wanted)
        }
    }

    private func present(_ item: Any, identity: AnyHashable) {
        // When the platform cannot show it yet (no window), nothing is made;
        // the next pass that finds the binding set tries again.
        guard canShow, let platform = host?.elementPlatform else { return }
        let reference = _PostedReference(self)
        let content = _PresentedHost(services: platform) { reference.node?.invalidate() }
        let presentation = _Presentation(identity: identity, content: content, owner: self)
        setContent(of: presentation, for: item)
        willShow(presentation)
        content.update()
        guard let root = content.rootElement, let size = content.size,
              show(presentation, root: root, size: size) else {
            content.tearDown()
            didEnd(presentation)
            return
        }
        self.presentation = presentation
    }

    /// Ends a presentation: takes it off the platform unless the platform
    /// ended it, writes the binding if asked and it still holds the item,
    /// ends the content, and runs `onDismiss`. Does nothing the second time.
    func end(_ presentation: _Presentation, writesBinding: Bool, platformEnded: Bool) {
        guard presentation.markEnded() else { return }
        if self.presentation === presentation { self.presentation = nil }
        if !platformEnded, let root = presentation.content.rootElement {
            hide(presentation, root: root)
        }
        if writesBinding, let item = currentItem, _presentationIdentity(of: item) == presentation.identity {
            clearItem()
        }
        presentation.content.tearDown()
        didEnd(presentation)
        dismissAction?()
    }

    func endFromContent(_ presentation: _Presentation) {
        end(presentation, writesBinding: true, platformEnded: false)
    }

    /// The platform ended the presentation: a light dismissal.
    func platformEnded(_ presentation: _Presentation) {
        end(presentation, writesBinding: true, platformEnded: true)
    }

    override func willUnmount() {
        if let presentation { end(presentation, writesBinding: true, platformEnded: false) }
    }
}

// MARK: - Sheet

/// The node of `sheet(isPresented:onDismiss:content:)` and
/// `sheet(item:onDismiss:content:)`: the content shown modally over the
/// presenter's window.
@MainActor
internal final class _SheetNode<Item, SheetContent: View>: _PresentingNode<_SheetModifier<Item, SheetContent>> {
    override var currentItem: Any? { modifier.item.wrappedValue.map { $0 as Any } }
    override func clearItem() { modifier.item.wrappedValue = nil }

    override func contentView(for item: Any) -> any View {
        guard let item = item as? Item else { preconditionFailure("WinSwiftUI: a sheet was given \(Swift.type(of: item))") }
        return modifier.content(item)
    }

    override var dismissAction: (() -> Void)? { modifier.onDismiss }
    override var presentationIsModal: Bool { true }

    private var window: (any PlatformWindow)? { host?.rootElement?.window }

    /// The AppKit sheet the content is shown in, when the presenter is in
    /// an AppKit window.
    private var appKitSheet: (sheet: NSWindow, parent: NSWindow, holder: _PresentedContentView)?

    override var canShow: Bool { window != nil }

    /// In an AppKit window, which is where an app's views are, the sheet is
    /// an AppKit sheet: a window whose content view holds the content's
    /// root element, begun as a sheet of the presenter's window. AppKit
    /// shows it the platform's way, and the content has a view of its own
    /// for the views of representables to be subviews of. A sheet begun
    /// while the window has another waits for that one to end, as AppKit's
    /// do. A sheet presented from inside a sheet is not shown: AppKit puts
    /// it on the first sheet's window, which is not itself on screen.
    ///
    /// A host that is in no view (a test's) hands the root element to the
    /// platform's window directly.
    override func show(_ presentation: _Presentation, root: any PlatformElement, size: CGSize) -> Bool {
        guard let parent = host?.ownerView?.window else {
            guard let window, window.showSheet(root, size: size) else { return false }
            presentation.window = window
            return true
        }
        let frame = NSRect(origin: .zero, size: size)
        let holder = _PresentedContentView(frame: frame)
        // A panel: it is not one of the app's windows to the Window menu or
        // to the count of windows left open.
        let sheet = NSPanel(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        sheet.contentView = holder
        holder._hostedElement = root
        holder.content = presentation.content
        presentation.content.ownerView = holder
        appKitSheet = (sheet, parent, holder)
        parent.beginSheet(sheet)
        return true
    }

    override func hide(_ presentation: _Presentation, root: any PlatformElement) {
        guard let shown = appKitSheet else {
            presentation.window?.dismissSheet(root)
            return
        }
        appKitSheet = nil
        shown.parent.endSheet(shown.sheet)
        presentation.content.ownerView = nil
        shown.holder._hostedElement = nil
        shown.holder.content = nil
    }

    /// The content is laid out at its new size, and the sheet on screen
    /// takes it: the platform's sheet for a host in no view, the AppKit
    /// sheet's window otherwise.
    ///
    /// AppKit does not yet pass a sheet window's new content size to the
    /// platform's sheet (work package 3.17A adds that to `setContentSize`), so
    /// the platform's sheet is resized here as well. The second resize to the
    /// same size is harmless once AppKit does it; then this line can go.
    override func resize(_ presentation: _Presentation, root: any PlatformElement, to size: CGSize) {
        guard let shown = appKitSheet else {
            presentation.window?.setSheetSize(size, for: root)
            return
        }
        shown.sheet.setContentSize(size)
        if let element = shown.holder._platformElement { window?.setSheetSize(size, for: element) }
    }

    override var debugName: String { "Sheet" }
}

extension _SheetModifier {
    @MainActor func _makeNode() -> _ViewNode { _SheetNode<Item, SheetContent>() }
}

/// The content view of a sheet's or a popover's window: it holds the
/// presented content's root element, is its host's owner view, and the AppKit
/// views in the content are its subviews. SwiftUI's coordinates start at the
/// top left. Like a hosting view, it takes the mouse events an app sends
/// through AppKit into the content, the content's keyboard shortcuts, and
/// Escape from an AppKit view inside.
internal final class _PresentedContentView: NSView {
    /// The content shown in the view.
    weak var content: _PresentedHost?

    override var isFlipped: Bool { true }

    /// The content's layout is SwiftUI's: the view arranges no subviews
    /// itself, as a hosting view does not.
    override func layout() {
        needsLayout = false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A press sent through AppKit whose release can no longer come here
        // ends, as the platform ends one whose element leaves its window.
        if window == nil { mouseEvents.cancelPresses() }
    }

    // MARK: Mouse events sent through AppKit

    /// Delivers the mouse events an app sends through AppKit into the
    /// content (Runtime/AppKitEvents.swift), as a hosting view does.
    private lazy var mouseEvents = _AppKitMouseDispatcher(view: self)

    override func mouseDown(with event: NSEvent) {
        if !mouseEvents.mouseDown(event) { super.mouseDown(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        if !mouseEvents.mouseDragged(event) { super.mouseDragged(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        if !mouseEvents.mouseUp(event) { super.mouseUp(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) {
        if !mouseEvents.mouseDown(event) { super.rightMouseDown(with: event) }
    }

    override func rightMouseDragged(with event: NSEvent) {
        if !mouseEvents.mouseDragged(event) { super.rightMouseDragged(with: event) }
    }

    override func rightMouseUp(with event: NSEvent) {
        if !mouseEvents.mouseUp(event) { super.rightMouseUp(with: event) }
    }

    override func otherMouseDown(with event: NSEvent) {
        if !mouseEvents.mouseDown(event) { super.otherMouseDown(with: event) }
    }

    override func otherMouseDragged(with event: NSEvent) {
        if !mouseEvents.mouseDragged(event) { super.otherMouseDragged(with: event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if !mouseEvents.mouseUp(event) { super.otherMouseUp(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        if !mouseEvents.scrollWheel(event) { super.scrollWheel(with: event) }
    }

    // MARK: Keys

    /// A key offered to the window as a key equivalent: the AppKit views
    /// inside first, then the button in the content (or in what it presents)
    /// whose keyboard shortcut it is.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard event.type == .keyDown, let key = event._record.platformKey, let host = content?.viewHost else {
            return false
        }
        return host.routeKeyShortcut(key) == .performed
    }

    /// A key the first responder is about to get goes to the `onKeyPress`
    /// actions around the focused view first (Runtime/KeyPresses.swift).
    override func _takesKeyBeforeFirstResponder(_ event: NSEvent) -> Bool {
        if super._takesKeyBeforeFirstResponder(event) { return true }
        guard let press = KeyPress(event), let host = content?.viewHost else { return false }
        return host.performKeyPress(press, from: window?.firstResponder)
    }

    /// Escape, interpreted by an AppKit view inside the content and sent up
    /// the responder chain: the exit command of the view that holds the
    /// first responder, or of the focused view, runs; with none, the command
    /// goes on up the chain (Runtime/ExitCommands.swift).
    override func cancelOperation(_ sender: Any?) {
        if let host = content?.viewHost, host.performExitCommand(from: window?.firstResponder) { return }
        super.cancelOperation(sender)
    }
}

// MARK: - Popover

/// The node of `popover(isPresented:attachmentAnchor:arrowEdge:content:)`
/// and `popover(item:attachmentAnchor:arrowEdge:content:)`. The modified view
/// is held in a container element, which is what the popover is anchored to.
@MainActor
internal final class _PopoverNode<Item, PopoverContent: View>:
    _PresentingNode<_PopoverModifier<Item, PopoverContent>>, _EffectElementNode {
    override var currentItem: Any? { modifier.item.wrappedValue.map { $0 as Any } }
    override func clearItem() { modifier.item.wrappedValue = nil }

    override func contentView(for item: Any) -> any View {
        guard let item = item as? Item else {
            preconditionFailure("WinSwiftUI: a popover was given \(Swift.type(of: item))")
        }
        return modifier.content(item)
    }

    override var canShow: Bool { element?.window != nil }

    /// The rectangle the popover points at, in the modified view's bounds:
    /// the rectangle of a `.rect` anchor, or an empty rectangle at a
    /// `.point` anchor.
    var anchorRect: CGRect {
        let size = layoutBounds?.size ?? .zero
        switch modifier.attachmentAnchor {
        case .rect(let source):
            return source._resolve(GeometryProxy(size: size))
        case .point(let point):
            return CGRect(x: size.width * point.x, y: size.height * point.y, width: 0, height: 0)
        }
    }

    /// The edge of the anchor the popover is attached to.
    var preferredEdge: PopoverEdge {
        switch modifier.arrowEdge {
        case .top: return .top
        case .bottom: return .bottom
        case .leading: return .leading
        case .trailing: return .trailing
        }
    }

    /// The AppKit window the content is shown in, when the presenter is in
    /// an AppKit window: a popover's window whose content view holds the
    /// content's root element and is its host's owner view.
    private var appKitPopover: (presentation: _Presentation, window: _NSPopoverWindow, holder: _PresentedContentView)?

    /// The AppKit popover's window for `presentation`, if it has one.
    private func appKitPopover(for presentation: _Presentation)
        -> (window: _NSPopoverWindow, holder: _PresentedContentView)? {
        guard let shown = appKitPopover, shown.presentation === presentation else { return nil }
        return (shown.window, shown.holder)
    }

    /// In an AppKit window, which is where an app's views are, the content
    /// is shown in a popover's window of its own, as on a Mac: its content
    /// view is the content's owner view from its first pass, so that the
    /// content is built with its AppKit views in that window. A host that
    /// is in no view (a test's) hands the root element to the platform's
    /// popover directly, as before.
    override func willShow(_ presentation: _Presentation) {
        guard host?.ownerView?.window != nil else { return }
        let window = _NSPopoverWindow(contentSize: .zero)
        let holder = _PresentedContentView(frame: .zero)
        window.contentView = holder
        holder.content = presentation.content
        presentation.content.ownerView = holder
        appKitPopover = (presentation, window, holder)
    }

    override func show(_ presentation: _Presentation, root: any PlatformElement, size: CGSize) -> Bool {
        guard let anchor = element, let platform = host?.elementPlatform else { return false }
        let onDismissal: @MainActor () -> Void = { [weak self, weak presentation] in
            guard let self, let presentation else { return }
            self.platformEnded(presentation)
        }
        guard let shown = appKitPopover(for: presentation) else {
            return platform.showPopover(root, size: size, anchor: anchor, anchorRect: anchorRect,
                                        preferredEdge: preferredEdge, dismissed: onDismissal)
        }
        shown.holder._hostedElement = root
        shown.window.setContentSize(size)
        return shown.window._show(relativeTo: anchor, anchorRect: anchorRect, preferredEdge: preferredEdge,
                                  parent: host?.ownerView?.window, dismissed: onDismissal)
    }

    /// The AppKit popover's window closes, which takes the first responder
    /// from a view in it before the platform takes the popover away.
    override func hide(_ presentation: _Presentation, root: any PlatformElement) {
        if let shown = appKitPopover(for: presentation) {
            shown.window.close()
        } else {
            host?.elementPlatform.dismissPopover(root)
        }
    }

    /// The window has closed, however the popover ended, or was never
    /// shown; once the content has gone, its view lets go of it and leaves
    /// the window.
    override func didEnd(_ presentation: _Presentation) {
        guard let shown = appKitPopover(for: presentation) else { return }
        appKitPopover = nil
        presentation.content.ownerView = nil
        shown.holder._hostedElement = nil
        shown.holder.content = nil
        shown.window.contentView = nil
    }

    /// The popover's window takes the new size, and with it its content
    /// view, which the content fills.
    override func resize(_ presentation: _Presentation, root: any PlatformElement, to size: CGSize) {
        if let shown = appKitPopover(for: presentation) {
            shown.window.setContentSize(size)
        } else {
            host?.elementPlatform.setPopoverSize(size, for: root)
        }
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {}

    override var debugName: String { "Popover" }
}

extension _PopoverModifier {
    @MainActor func _makeNode() -> _ViewNode { _PopoverNode<Item, PopoverContent>() }
}

// MARK: - Alert

/// A node in an alert's actions that is one of its buttons.
@MainActor
internal protocol _AlertActionSource: _ViewNode {
    /// The button's title: the text of its label.
    var alertTitle: String { get }
    var alertRole: ButtonRole? { get }
    var alertShortcut: KeyboardShortcut? { get }
    var isEnabled: Bool { get }
    func perform()
}

extension _ButtonNode: _AlertActionSource {
    var alertTitle: String { _textOfLabel(child) }
    var alertRole: ButtonRole? { role }
    var alertShortcut: KeyboardShortcut? { environment.keyboardShortcut }
}

/// The text of the views at and under `node`, as a menu item's title is
/// read from its label: the strings of its texts, joined by spaces.
@MainActor
internal func _textOfLabel(_ node: _ViewNode?) -> String {
    var parts: [String] = []
    node?.walkShown { if let text = $0 as? _TextNode { parts.append(text.string) } }
    return parts.joined(separator: " ")
}

/// A node in an alert's actions that is a text field.
@MainActor
internal protocol _AlertFieldSource: _ViewNode {
    /// The field's view as it was last given.
    var alertField: (any View)? { get }
}

extension _TextFieldNode: _AlertFieldSource {
    var alertField: (any View)? { field }
}

/// An alert's text fields as its accessory shows them: one under another,
/// 220 points wide, about the width of the text in a macOS alert.
internal struct _AlertFields: View {
    var fields: [any View]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(fields.indices, id: \.self) { index in AnyView(fields[index]) }
        }
        .frame(width: 220)
    }
}

/// One button of a shown alert.
@MainActor
internal struct _AlertButton {
    var title: String
    var role: AlertButtonRole
    var isEnabled = true
    /// The key that chooses the button while the alert is up.
    var shortcut: KeyShortcut?
    /// The button's node; nil for the "OK" of an alert with no actions.
    weak var source: (any _AlertActionSource)?

    var platformButton: PlatformAlert.Button {
        PlatformAlert.Button(title: title, role: role, isEnabled: isEnabled, shortcut: shortcut)
    }
}

/// An alert while it is shown.
@MainActor
internal final class _ShownAlert {
    let buttons: [_AlertButton]
    /// The host of the alert's text fields, if it has any.
    var accessory: _PresentedHost?
    /// The platform's alert, through which the node closes it.
    var session: (any PlatformAlertSession)?
    private(set) var isEnded = false

    init(buttons: [_AlertButton]) {
        self.buttons = buttons
    }

    func markEnded() -> Bool {
        guard !isEnded else { return false }
        isEnded = true
        return true
    }
}

/// The node of `alert(_:isPresented:actions:)` and
/// `alert(_:isPresented:actions:message:)`.
///
/// The actions and the message are built as nodes, as a menu's content is,
/// and never laid out or committed. When the alert is shown they are read:
/// the buttons in view order, each with the text of its label, its role and
/// whether it is the default or cancel action; the message as the strings of
/// its texts, one per line. A cancel role or the `.cancelAction` shortcut
/// make a button the one Escape chooses. The platform takes the first button
/// as the one Return chooses, as `NSAlert` does, so the button with the
/// `.defaultAction` shortcut, if any, is put first. With no buttons the alert
/// has one, "OK", which does nothing but close it.
///
/// Text fields in the actions, which Apple documents for alerts, are the
/// alert's accessory: a second host shows them, with the presenter's
/// environment, under the message. They are the fields of the actions as they
/// were last given, so typing in one writes its binding as usual. The
/// platform's alert keeps the accessory's size from when it was shown.
///
/// A disabled button is shown disabled, and a button's keyboard shortcut is
/// the key that chooses it while the alert is up, as `NSButton.keyEquivalent`
/// is in an `NSAlert`; both as they were when the alert was shown, which the
/// platform's alert keeps.
///
/// Choosing a button sets the binding to false and then runs the button's
/// action, read from its node at that moment; a button that has become
/// disabled, or left the tree, runs nothing. An alert whose binding the app
/// clears, or whose presenter leaves the tree, is closed with no button
/// chosen (`PlatformAlertSession.dismiss`) and runs nothing.
@MainActor
internal final class _AlertNode<Actions: View, Message: View>: _ModifierNode<_AlertModifier<Actions, Message>> {
    private(set) var actionsNode: _ViewNode?
    private(set) var messageNode: _ViewNode?
    private(set) var shown: _ShownAlert?
    private var reconcileIsPosted = false
    private let bindingReading = _PresenterReading()

    override var children: [_ViewNode] { [content, actionsNode, messageNode].compactMap { $0 } }
    override var drawingChildren: [_ViewNode] { content.map { [$0] } ?? [] }

    override func reducePreference<K: PreferenceKey>(_ key: K.Type, into value: inout K.Value) {
        content?.reducePreference(key, into: &value)
    }

    override func didMount() {
        host?.observeLayout(self)
    }

    override func refresh() {
        if bindingReading.hasChanged { readBinding() }
    }

    /// Read so that a change of it brings a pass, whose end compares it with
    /// what is shown.
    private func readBinding() {
        _ = bindingReading.read(for: self) { modifier.isPresented.wrappedValue }
    }

    override func modifierDidChange(from previous: _AlertModifier<Actions, Message>?) {
        readBinding()
        var detached = environment
        detached._isMenuContent = true
        actionsNode = reconcile(actionsNode, with: modifier.actions, environment: detached)
        messageNode = reconcile(messageNode, with: modifier.message, environment: detached)
        if let shown, !shown.isEnded, let accessory = shown.accessory {
            let fields = self.fields
            if !fields.isEmpty { accessory.setContent(_AlertFields(fields: fields), environment: accessoryEnvironment) }
        }
    }

    /// Whether the binding asks for the alert of a presenter that is shown.
    private var wantsAlert: Bool { !isLeftOut && modifier.isPresented.wrappedValue }

    private var accessoryEnvironment: EnvironmentValues {
        var values = environment
        values._isMenuContent = false
        // What is presented from a form is not part of it.
        values._isInGroupedForm = false
        values._isGroupedFormRow = false
        return values
    }

    override func treeDidLayout() {
        if let shown, !shown.isEnded { shown.accessory?.updateIfNeeded() }
        if wantsAlert != (shown != nil) { postReconciliation() }
    }

    private func postReconciliation() {
        guard !reconcileIsPosted, let platform = host?.elementPlatform else { return }
        reconcileIsPosted = true
        let reference = _PostedReference(self)
        platform.post { reference.node?.reconcilePresentation() }
    }

    private func reconcilePresentation() {
        reconcileIsPosted = false
        guard isMounted else { return }
        let wanted = wantsAlert
        if !wanted, let shown { close(shown) }
        if wanted, shown == nil { present() }
    }

    /// Closes a shown alert from here: the binding no longer holds it, or
    /// the presenter is leaving. No button is chosen; the platform's answer
    /// that follows finds the alert ended and runs nothing.
    private func close(_ shown: _ShownAlert) {
        guard shown.markEnded() else { return }
        if self.shown === shown { self.shown = nil }
        shown.session?.dismiss(button: -1)
    }

    /// The buttons and the text fields of the actions, in view order.
    private var actionSources: (buttons: [any _AlertActionSource], fields: [any _AlertFieldSource]) {
        var buttons: [any _AlertActionSource] = []
        var fields: [any _AlertFieldSource] = []
        func gather(_ node: _ViewNode) {
            if let button = node as? any _AlertActionSource {
                buttons.append(button)
                return
            }
            if let field = node as? any _AlertFieldSource {
                fields.append(field)
                return
            }
            for child in node.children { gather(child) }
        }
        if let actionsNode { gather(actionsNode) }
        return (buttons, fields)
    }

    /// The text fields of the actions, as their views were last given.
    var fields: [any View] {
        actionSources.fields.compactMap(\.alertField)
    }

    /// The buttons of the actions, in the order the platform shows them.
    var buttons: [_AlertButton] {
        var sources = actionSources.buttons
        guard !sources.isEmpty else { return [_AlertButton(title: "OK", role: .default, source: nil)] }
        if let first = sources.firstIndex(where: { $0.alertShortcut == .defaultAction }) {
            sources.insert(sources.remove(at: first), at: 0)
        }
        return sources.map { source in
            let role: AlertButtonRole
            if source.alertRole == .cancel || source.alertShortcut == .cancelAction {
                role = .cancel
            } else if source.alertRole == .destructive {
                role = .destructive
            } else {
                role = .default
            }
            return _AlertButton(title: source.alertTitle, role: role, isEnabled: source.isEnabled,
                                shortcut: source.alertShortcut.flatMap(_platformShortcut), source: source)
        }
    }

    /// The message: the strings of its texts, one per line.
    var message: String {
        var lines: [String] = []
        messageNode?.walk { if let text = $0 as? _TextNode { lines.append(text.string) } }
        return lines.joined(separator: "\n")
    }

    private func present() {
        guard let platform = host?.elementPlatform else { return }
        let buttons = self.buttons
        let shown = _ShownAlert(buttons: buttons)
        let fields = self.fields
        if !fields.isEmpty {
            let reference = _PostedReference(self)
            let accessory = _PresentedHost(services: platform) { reference.node?.invalidate() }
            accessory.setContent(_AlertFields(fields: fields), environment: accessoryEnvironment)
            accessory.update()
            shown.accessory = accessory
        }
        let alert = PlatformAlert(title: modifier.title._plainString, message: message,
                                  buttons: buttons.map(\.platformButton),
                                  accessory: shown.accessory?.rootElement,
                                  accessorySize: shown.accessory?.size ?? .zero)
        self.shown = shown
        // The completion keeps the shown alert until the platform answers,
        // since its accessory is on screen until then.
        let session = platform.presentAlert(alert, in: host?.rootElement?.window) { [weak self] result in
            if let self {
                self.answered(shown, result)
            } else {
                shown.accessory?.tearDown()
            }
        }
        guard let session else {
            // Not shown: the next pass that finds the binding set tries again.
            if self.shown === shown { self.shown = nil }
            shown.accessory?.tearDown()
            return
        }
        shown.session = session
    }

    private func answered(_ shown: _ShownAlert, _ result: AlertResult) {
        defer { shown.accessory?.tearDown() }
        guard shown.markEnded() else { return }
        if self.shown === shown { self.shown = nil }
        if modifier.isPresented.wrappedValue { modifier.isPresented.wrappedValue = false }
        guard shown.buttons.indices.contains(result.button),
              let source = shown.buttons[result.button].source, source.isMounted else { return }
        source.perform()
    }

    override func willUnmount() {
        guard let shown, !shown.isEnded else { return }
        close(shown)
        if modifier.isPresented.wrappedValue { modifier.isPresented.wrappedValue = false }
    }

    override var debugName: String { "Alert" }
}

extension _AlertModifier {
    @MainActor func _makeNode() -> _ViewNode { _AlertNode<Actions, Message>() }
}
