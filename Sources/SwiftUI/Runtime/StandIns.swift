import Foundation
import WSUAppKit
import WSUObjectiveC
import WSUPlatform

// One AppKit view at each SwiftUI control (Docs/design/swiftui-seen-from-appkit.md,
// section 4.2).
//
// On a Mac, SwiftUI content in a hosting view is mostly layers, yet AppKit
// has a view at each control: an `NSButton`, `NSSlider` or the like on older
// releases, and on the release LAD's tests were written against a view at
// every button, plain ones included. Mac code and tests find controls through
// those views (SwiftUI-Introspect; LAD's tests search the leaves of the
// hosting view for them, click their centres, and look for an `NSButton` at a
// borderless button). So while a host has an owner view, each control it
// shows has one *stand-in*: a light leaf view at the control's frame.
//
// **The rule: one stand-in per control SwiftUI shows, and none for anything
// else.** The controls are a `Button` of every style, a `Toggle`, a `Slider`,
// a `Picker`, a `Menu`, a `ProgressView`'s indicator and a
// `DisclosureGroup`'s (and `Stepper`, `Link`, `ColorPicker` and `DatePicker`
// when the runtime shows them), and the dividers of an `HSplitView` or a
// `VSplitView`. Text,
// images, shapes, backgrounds and rows have none; text fields, secure fields
// and editors have none either, because they are to be real `NSTextField`s.
// Classes particular to one macOS release, focus-ring views and row-wide
// views are left out. LAD's revision test counts exactly two leaves per row,
// its two buttons, so any other view in a row changes what it sees.
//
// A stand-in:
//
// - is an `NSView`, or of the AppKit class that Mac code finds there: an
//   `NSButton` for a button in the borderless and link styles, an `NSSwitch`
//   for a toggle shown as a switch, an `NSProgressIndicator` for a progress
//   view (those are the same on every release), an `NSPopUpButton` for a menu
//   and for a picker in the menu style. It says what the control shows (a
//   title, a state, a value), and `performClick(_:)` does what a click does;
// - has no platform element (`_ownsPlatformElement` false): it draws nothing,
//   takes no pointer input from the platform, adds nothing to what assistive
//   technology sees (the control's own element is already named by its
//   label), and is not an accessibility element to AppKit either;
// - covers what the Mac's AppKit control would: a button's whole frame, its
//   label included; a check box with its label; a switch, a slider's track
//   or a progress indicator without its labels;
// - is a subview of the control's AppKit container (the owner view, or the
//   document view of the scroll view the control is in), in that container's
//   coordinates, kept in step by the commit step and in drawing order among
//   the container's other views;
// - is hit by AppKit's `hitTest` inside its bounds, except where the
//   control's content takes no hits (`allowsHitTesting(false)` above it) or
//   is hidden, when it is hidden too; a disabled control's stand-in is still
//   hit, as an `NSButton` is;
// - handles no event: AppKit's default sends a mouse event up the responder
//   chain to the hosting view, which delivers it where the platform would
//   (Runtime/AppKitEvents.swift), so a click on a stand-in is a click at that
//   point. It never becomes first responder, so a click does not take focus
//   from the field editor.
//
// A split view's stand-in is an `NSSplitView` (`_SplitStandIn`), and differs
// where its dividers need it to: it has a view at each pane, it is in front
// of what the panes show, and it handles the presses on its dividers, which
// nothing SwiftUI draws takes.
//
// Stand-ins come and go with their controls' nodes, and with the host's owner
// view: a host in no view (a test's, or what one presents) has none.

// MARK: - Controls

/// A node that shows a control. While its host has an owner view, AppKit has
/// one stand-in view at the control.
@MainActor
internal protocol _ControlStandInNode: _ViewNode {
    /// What AppKit's control would cover, in the host's coordinates. Nil
    /// while the node shows no control: it is an item of a menu, or has not
    /// been laid out.
    var standInFrame: CGRect? { get }

    /// What the stand-in is.
    var standInKind: _StandInKind { get }
}

extension _ControlStandInNode {
    var standInKind: _StandInKind { .view }
}

/// The class of a stand-in. The node of a control with a switch, a progress
/// indicator or a pop-up button conforms to the protocol that says what the
/// view shows.
internal enum _StandInKind {
    /// A plain view.
    case view
    /// `NSButton`, for a `_KeyShortcutTarget`.
    case button
    /// `NSSwitch`, for a `_SwitchStandInNode`.
    case toggleSwitch
    /// `NSProgressIndicator`, for a `_ProgressStandInNode`.
    case progress
    /// `NSPopUpButton`, for a `_PopUpStandInNode`.
    case popUpButton
    /// `NSSplitView`, for a `_SplitViewNode`.
    case splitView
}

@MainActor
internal protocol _SwitchStandInNode: _ControlStandInNode {
    var isOn: Bool { get }
    /// Turns it on or off, as a click does.
    func flip()
}

@MainActor
internal protocol _ProgressStandInNode: _ControlStandInNode {
    /// How much is done, from 0 to 1, or nil when that is not known.
    var fraction: Double? { get }
}

extension _ProgressStandInNode {
    var standInKind: _StandInKind { .progress }
}

@MainActor
internal protocol _PopUpStandInNode: _ControlStandInNode {
    var standInPullsDown: Bool { get }
    var standInTitle: String { get }
    /// The menu's items as they are now.
    func standInMenu() -> _StandInMenuContent
    /// Opens the menu, as a click does.
    func openStandInMenu()
}

/// The items of a menu, and what choosing one by its tag does.
internal struct _StandInMenuContent {
    var items: [MenuItem] = []
    var choose: @MainActor (UInt64) -> Void = { _ in }
}

/// The first node under `control`, in view order, that `matches`; nodes
/// inside another control are not looked at, being that control's.
@MainActor
internal func _controlPart(of control: _ViewNode, where matches: (_ViewNode) -> Bool) -> _ViewNode? {
    for child in control.children {
        if matches(child) { return child }
        if child is any _ControlStandInNode { continue }
        if let found = _controlPart(of: child, where: matches) { return found }
    }
    return nil
}

/// Every node under `control` that `matches`, in view order, not looking
/// inside the nodes found or inside other controls.
@MainActor
internal func _controlParts(of control: _ViewNode, where matches: (_ViewNode) -> Bool) -> [_ViewNode] {
    var found: [_ViewNode] = []
    for child in control.children {
        if matches(child) {
            found.append(child)
        } else if !(child is any _ControlStandInNode) {
            found += _controlParts(of: child, where: matches)
        }
    }
    return found
}

/// A menu is a stock button that drops the menu; its stand-in covers the
/// button, label included. An item of another menu has none.
extension _MenuNode: _PopUpStandInNode {
    var standInFrame: CGRect? { isMenuItem ? nil : display?.layoutBounds }
    var standInKind: _StandInKind { .popUpButton }
    var standInPullsDown: Bool { true }

    /// The label's text as shown.
    var standInTitle: String { _textTitle(of: display) }

    func standInMenu() -> _StandInMenuContent {
        guard let platform = _controlPlatform else { return _StandInMenuContent() }
        let menu = controller.menu(on: platform)
        controller.rebuild()
        return _StandInMenuContent(items: menu.items, choose: { menu.chosen?($0) })
    }

    /// Performs the primary action, or drops the menu and waits until it
    /// closes.
    func openStandInMenu() {
        guard let button = display as? _SystemButtonNode<Label>, let platform = _controlPlatform else { return }
        if let action = button.button?.action {
            action()
        } else if let element = button.element {
            _ = controller.menu(on: platform).popUpModal(at: CGPoint(x: 0, y: element.frame.height), in: element)
        }
    }
}

// MARK: - The views

/// What every kind of stand-in has in common.
@MainActor
internal protocol _StandInView: NSView {
    var kind: _StandInKind { get }
    /// The node of the control the view stands in for.
    var control: (any _ControlStandInNode)? { get }
    /// Whether the control's content takes hits; false under
    /// `allowsHitTesting(false)`.
    var takesHits: Bool { get set }
    /// Shows what the control shows.
    func update(from control: any _ControlStandInNode)
}

/// The stand-in of a control that no AppKit class is found at.
@MainActor
internal final class _ControlStandIn: NSView, _StandInView {
    let kind = _StandInKind.view
    private(set) weak var control: (any _ControlStandInNode)?
    var takesHits = true

    init(control: any _ControlStandInNode) {
        self.control = control
        super.init(frame: .zero)
        // The commit step moves stand-ins as content is laid out; nothing
        // watches them.
        postsFrameChangedNotifications = false
    }

    /// Made by SwiftUI only, never decoded from an archive.
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WinSwiftUI: a SwiftUI control's stand-in view cannot be decoded from an archive")
    }

    /// The platform never shows a stand-in: the control's element does.
    override var _ownsPlatformElement: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func isAccessibilityElement() -> Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        takesHits ? super.hitTest(point) : nil
    }

    func update(from control: any _ControlStandInNode) {}
}

/// The stand-in of a button in the borderless or link style, which is an
/// `NSButton` on every macOS release: its title is the label's text, and
/// `performClick(_:)` performs the button.
@MainActor
internal final class _ButtonStandIn: NSButton, _StandInView {
    let kind = _StandInKind.button
    private(set) weak var control: (any _ControlStandInNode)?
    var takesHits = true

    init(control: any _ControlStandInNode) {
        self.control = control
        super.init(frame: .zero)
        postsFrameChangedNotifications = false
        isBordered = false
    }

    /// Made by SwiftUI only, never decoded from an archive.
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WinSwiftUI: a SwiftUI button's stand-in view cannot be decoded from an archive")
    }

    override var _ownsPlatformElement: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func isAccessibilityElement() -> Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        takesHits ? super.hitTest(point) : nil
    }

    /// Performs the button, as a click on it does: nothing while it is
    /// disabled.
    override func performClick(_ sender: Any?) {
        (control as? any _KeyShortcutTarget)?.perform()
    }

    /// The title and whether the button is enabled, from the button.
    func update(from control: any _ControlStandInNode) {
        let title = _textTitle(of: control)
        if self.title != title { self.title = title }
        let enabled = (control as? any _KeyShortcutTarget)?.isEnabled ?? true
        if isEnabled != enabled { isEnabled = enabled }
    }
}

/// The stand-in of a toggle in the switch style, an `NSSwitch` on every
/// macOS release: its state is the toggle's.
@MainActor
internal final class _SwitchStandIn: NSSwitch, _StandInView {
    let kind = _StandInKind.toggleSwitch
    private(set) weak var control: (any _ControlStandInNode)?
    var takesHits = true

    init(control: any _ControlStandInNode) {
        self.control = control
        super.init(frame: .zero)
        postsFrameChangedNotifications = false
    }

    /// Made by SwiftUI only, never decoded from an archive.
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WinSwiftUI: a SwiftUI switch's stand-in view cannot be decoded from an archive")
    }

    override var _ownsPlatformElement: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func isAccessibilityElement() -> Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        takesHits ? super.hitTest(point) : nil
    }

    // A click is the hosting view's to deliver.
    override func mouseDown(with event: NSEvent) { nextResponder?.mouseDown(with: event) }
    override func mouseUp(with event: NSEvent) { nextResponder?.mouseUp(with: event) }

    /// Turns the toggle on or off, as a click on it does: not while it is
    /// disabled.
    override func performClick(_ sender: Any?) {
        guard let toggle = control as? any _SwitchStandInNode, isEnabled else { return }
        toggle.flip()
        state = toggle.isOn ? .on : .off
    }

    func update(from control: any _ControlStandInNode) {
        state = (control as? any _SwitchStandInNode)?.isOn == true ? .on : .off
        if isEnabled != control.environment.isEnabled { isEnabled = control.environment.isEnabled }
    }
}

/// The stand-in of a progress view, an `NSProgressIndicator` on every macOS
/// release: spinning when how much is done is not known, else a bar.
@MainActor
internal final class _ProgressStandIn: NSProgressIndicator, _StandInView {
    let kind = _StandInKind.progress
    private(set) weak var control: (any _ControlStandInNode)?
    var takesHits = true

    init(control: any _ControlStandInNode) {
        self.control = control
        super.init(frame: .zero)
        postsFrameChangedNotifications = false
        maxValue = 1
    }

    /// Made by SwiftUI only, never decoded from an archive.
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WinSwiftUI: a SwiftUI progress view's stand-in view cannot be decoded from an archive")
    }

    override var _ownsPlatformElement: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func isAccessibilityElement() -> Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        takesHits ? super.hitTest(point) : nil
    }

    func update(from control: any _ControlStandInNode) {
        let fraction = (control as? any _ProgressStandInNode)?.fraction
        style = fraction == nil ? .spinning : .bar
        isIndeterminate = fraction == nil
        doubleValue = fraction ?? 0
        if fraction == nil { startAnimation(nil) } else { stopAnimation(nil) }
        switch control.environment.controlSize {
        case .mini: controlSize = .mini
        case .small: controlSize = .small
        case .regular: controlSize = .regular
        case .large, .extraLarge: controlSize = .large
        }
    }
}

/// The stand-in of a menu, a pull-down button titled by its label, or of a
/// picker in the menu style, a pop-up button titled by its selected option.
///
/// Its menu has the SwiftUI menu's items, as they are when it is asked for:
/// a menu nobody asks for is not filled. Performing one of them does what
/// choosing it from the SwiftUI menu does. They have no key equivalents,
/// which are SwiftUI's to handle.
@MainActor
internal final class _PopUpStandIn: NSPopUpButton, NSMenuDelegate, _StandInView {
    let kind = _StandInKind.popUpButton
    private(set) weak var control: (any _ControlStandInNode)?
    var takesHits = true
    private var isFilling = false

    /// As the delegate that SwiftUI gives such a menu on a Mac has, for code
    /// that has the menu filled without opening it.
    private static let registerFill: Void = {
        _objcRegisterMethod(_PopUpStandIn.self, "popUpButtonCell:willShowMenu:") { button, _ in _ = button.menu }
    }()

    init(control: any _PopUpStandInNode) {
        _ = Self.registerFill
        super.init(frame: .zero, pullsDown: control.standInPullsDown)
        postsFrameChangedNotifications = false
        isBordered = false
        // The title and the marks are the control's, not the menu's.
        usesItemFromMenu = false
        altersStateOfSelectedItem = false
        autoenablesItems = false
        super.menu?.delegate = self
        self.control = control
    }

    /// Made by SwiftUI only, never decoded from an archive.
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WinSwiftUI: a SwiftUI menu's stand-in view cannot be decoded from an archive")
    }

    override var _ownsPlatformElement: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func isAccessibilityElement() -> Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        takesHits ? super.hitTest(point) : nil
    }

    // A click and a key are the hosting view's to deliver.
    override func mouseDown(with event: NSEvent) { nextResponder?.mouseDown(with: event) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }

    /// Opens the SwiftUI menu, as a click does: not while it is disabled.
    override func performClick(_ sender: Any?) {
        guard isEnabled else { return }
        (control as? any _PopUpStandInNode)?.openStandInMenu()
    }

    func update(from control: any _ControlStandInNode) {
        guard let control = control as? any _PopUpStandInNode else { return }
        let title = control.standInTitle
        if self.title != title { self.title = title }
        if isEnabled != control.environment.isEnabled { isEnabled = control.environment.isEnabled }
    }

    // MARK: The menu

    override var menu: NSMenu? {
        get {
            let menu = super.menu
            if let menu { fill(menu) }
            return menu
        }
        set { super.menu = newValue }
    }

    override var selectedItem: NSMenuItem? {
        _ = menu
        return super.selectedItem
    }

    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu) }

    private func fill(_ menu: NSMenu) {
        guard !isFilling, let control = control as? any _PopUpStandInNode else { return }
        isFilling = true
        defer { isFilling = false }
        let content = control.standInMenu()
        Self.fill(menu, with: content.items, choose: content.choose)
        if !pullsDown { select(menu.items.first { $0.state == .on }) }
    }

    /// Gives a menu the items. Those it has are kept when they are the same
    /// ones, as far as their kinds and titles tell, and only brought up to
    /// date, so that an item found in the menu stays in it.
    private static func fill(_ menu: NSMenu, with items: [MenuItem], choose: @escaping @MainActor (UInt64) -> Void) {
        let isSame = menu.items.count == items.count && zip(menu.items, items).allSatisfy { item, shown in
            item.isSeparatorItem == (shown.isSeparator && !shown.isSectionHeader)
                && item.isSectionHeader == shown.isSectionHeader && item.title == shown.title
        }
        if !isSame {
            menu.items = items.map { shown in
                if shown.isSectionHeader { return NSMenuItem.sectionHeader(title: shown.title) }
                if shown.isSeparator { return NSMenuItem.separator() }
                return _StandInMenuItem(title: shown.title, action: nil, keyEquivalent: "")
            }
        }
        for (item, shown) in zip(menu.items, items) {
            guard let item = item as? _StandInMenuItem else { continue }
            item.isEnabled = shown.isEnabled
            item.toolTip = shown.tooltip
            if item.shownImage !== shown.image {
                item.shownImage = shown.image
                item.image = shown.image.map { NSImage(_platformImage: $0) }
            }
            switch shown.state {
            case .on: item.state = .on
            case .off: item.state = .off
            case .mixed: item.state = .mixed
            }
            if let inner = shown.submenu {
                let submenu = item.submenu ?? NSMenu(title: shown.title)
                submenu.autoenablesItems = false
                fill(submenu, with: inner.items, choose: { inner.chosen?($0) })
                item.submenu = submenu
                item.action = nil
            } else {
                item.submenu = nil
                item.choose = { choose(shown.tag) }
                item.target = item
                item.action = _StandInMenuItem.chosen
            }
        }
    }
}

/// An item of a SwiftUI menu in its stand-in's `NSMenu`: its action, sent to
/// itself, does what choosing the SwiftUI menu's item does.
@MainActor
private final class _StandInMenuItem: NSMenuItem {
    var choose: (@MainActor () -> Void)?
    var shownImage: (any PlatformImage)?

    static let chosen: Selector = {
        _objcRegisterMethod(_StandInMenuItem.self, "_chooseStandInItem:") { item, _ in item.choose?() }
        return Selector("_chooseStandInItem:")
    }()
}

/// The stand-in of an `HSplitView` or a `VSplitView`: an `NSSplitView` with
/// an empty view at each pane, in order. What a pane shows is not inside its
/// view but in the split view's own container, as content anywhere else is.
///
/// The panes' lengths and limits are the SwiftUI split view's. A divider
/// moved here, by `setPosition(_:ofDividerAt:)` or by the user, moves there
/// as far as the panes' limits let it, and the content follows at the next
/// pass.
@MainActor
internal final class _SplitStandIn: NSSplitView, NSSplitViewDelegate, _StandInView {
    let kind = _StandInKind.splitView
    private(set) weak var control: (any _ControlStandInNode)?
    var takesHits = true
    private var panes: [NSView] = []

    init(control: _SplitViewNode) {
        self.control = control
        super.init(frame: .zero)
        postsFrameChangedNotifications = false
        isVertical = control.axis == .horizontal
        dividerStyle = .thin
        delegate = self
    }

    /// Made by SwiftUI only, never decoded from an archive.
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WinSwiftUI: a SwiftUI split view's stand-in view cannot be decoded from an archive")
    }

    override var _ownsPlatformElement: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func isAccessibilityElement() -> Bool { false }

    /// The split view is hit at its dividers only: what a pane shows is not
    /// inside the pane.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard takesHits, let hit = super.hitTest(point), hit === self else { return nil }
        return self
    }

    func update(from control: any _ControlStandInNode) { placePanes() }

    /// Puts the panes where SwiftUI last laid them out.
    private func placePanes() {
        guard let split = control as? _SplitViewNode else { return }
        while panes.count > split.paneLengths.count { removeArrangedSubview(panes.removeLast()) }
        while panes.count < split.paneLengths.count {
            let pane = NSView()
            insertArrangedSubview(pane, at: panes.count)
            panes.append(pane)
        }
        var start: CGFloat = 0
        for (pane, length) in zip(panes, split.paneLengths) {
            let frame = isVertical ? NSRect(x: start, y: 0, width: length, height: bounds.height)
                                   : NSRect(x: 0, y: start, width: bounds.width, height: length)
            if pane.frame != frame { pane.frame = frame }
            start += length + _SplitViewNode.dividerThickness
        }
    }

    // MARK: Resizing

    override func adjustSubviews() { placePanes() }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) { placePanes() }

    /// A divider moved, here only so far.
    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard let divider = notification.userInfo?["NSSplitViewDividerIndex"] as? Int, panes.indices.contains(divider),
              let split = control as? _SplitViewNode else { return }
        let before = panes[divider].frame
        split.moveDivider(divider, to: isVertical ? before.maxX : before.maxY)
        placePanes()
    }
}

/// The views of a split view that AppKit's split view would manage: all of
/// it, as the node lays it out.
extension _SplitViewNode: _ControlStandInNode {
    var standInFrame: CGRect? { layoutBounds }
    var standInKind: _StandInKind { .splitView }
}

// MARK: - Which control has which stand-in

/// The stand-ins of the controls, by the node of each.
///
/// A stand-in is kept by its container, as a subview; this table finds it
/// again from its node, weakly on both sides, so that a stand-in no container
/// keeps goes, and an entry whose node has gone is dropped. It also knows each
/// host's owner view at its last commit, so that a host whose owner changes
/// or goes loses the stand-ins it made in the old one.
@MainActor
internal enum _StandIns {
    private struct Entry {
        weak var control: _ViewNode?
        weak var view: (any _StandInView)?
    }

    private struct HostRecord {
        weak var host: _ViewHost?
        weak var owner: NSView?
    }

    private static var entries: [ObjectIdentifier: Entry] = [:]
    private static var hosts: [ObjectIdentifier: HostRecord] = [:]
    /// The sizes at which entries whose node or view has gone, and records
    /// whose host has gone, are dropped.
    private static var pruneAt = 256
    private static var prunesHostsAt = 64

    /// The stand-in of `control`, made if it has none or has one of the
    /// other class.
    static func standIn(for control: any _ControlStandInNode) -> any _StandInView {
        let key = ObjectIdentifier(control)
        if let entry = entries[key], entry.control === control, let view = entry.view {
            if view.kind == control.standInKind { return view }
            view.removeFromSuperview()
        }
        let view = makeStandIn(for: control)
        entries[key] = Entry(control: control, view: view)
        if entries.count >= pruneAt {
            entries = entries.filter { $0.value.control != nil && $0.value.view != nil }
            pruneAt = max(256, entries.count * 2)
        }
        return view
    }

    private static func makeStandIn(for control: any _ControlStandInNode) -> any _StandInView {
        switch control.standInKind {
        case .view: return _ControlStandIn(control: control)
        case .button: return _ButtonStandIn(control: control)
        case .toggleSwitch: return _SwitchStandIn(control: control)
        case .progress: return _ProgressStandIn(control: control)
        case .popUpButton:
            guard let control = control as? any _PopUpStandInNode else {
                preconditionFailure("WinSwiftUI: \(control.debugName) has no menu for its NSPopUpButton")
            }
            return _PopUpStandIn(control: control)
        case .splitView:
            guard let control = control as? _SplitViewNode else {
                preconditionFailure("WinSwiftUI: \(control.debugName) has no panes for its NSSplitView")
            }
            return _SplitStandIn(control: control)
        }
    }

    /// The stand-in of `control`, if it has one now.
    static func existing(for control: _ViewNode) -> (any _StandInView)? {
        guard let entry = entries[ObjectIdentifier(control)], entry.control === control else { return nil }
        return entry.view
    }

    /// Takes `control`'s stand-in away, if it has one.
    static func remove(for control: _ViewNode) {
        guard let view = existing(for: control) else { return }
        remove(view)
    }

    /// Takes a stand-in out of its container and forgets it.
    static func remove(_ view: any _StandInView) {
        if let control = view.control, let entry = entries[ObjectIdentifier(control)], entry.view === view {
            entries[ObjectIdentifier(control)] = nil
        }
        view.removeFromSuperview()
    }

    /// Called as `host` begins a commit, with the owner view it shows its
    /// content in now. When that is not the view of its last commit (the
    /// owner changed, or the host is in no view any longer), the stand-ins it
    /// made go, and the commit makes them again where they now belong.
    static func hostWillCommit(_ host: _ViewHost, owner: NSView?) {
        let key = ObjectIdentifier(host)
        if let record = hosts[key], record.host === host, record.owner !== owner || owner == nil {
            for (control, entry) in entries where entry.control == nil || entry.control?.host === host {
                entries[control] = nil
                entry.view?.removeFromSuperview()
            }
        }
        if let owner {
            if hosts[key]?.host !== host || hosts[key]?.owner !== owner {
                hosts[key] = HostRecord(host: host, owner: owner)
                if hosts.count >= prunesHostsAt {
                    hosts = hosts.filter { $0.value.host != nil }
                    prunesHostsAt = max(64, hosts.count * 2)
                }
            }
        } else {
            hosts[key] = nil
        }
    }
}

// MARK: - The commit step

extension _ViewHost {
    /// Puts a control's stand-in at the control, in the AppKit container the
    /// cursor is in, after the views met before it there. A host in no view
    /// shows none, nor does a control that shows nothing.
    func commitStandIn(of control: any _ControlStandInNode, in cursor: _CommitCursor) {
        guard let views = cursor.views, let frame = control.standInFrame else {
            _StandIns.remove(for: control)
            return
        }
        let view = _StandIns.standIn(for: control)
        if view.superview !== views.container { views.container.addSubview(view) }
        // The container is flipped and unscaled: its coordinates are the
        // host's, moved to its origin.
        let local = NSRect(x: frame.minX - views.origin.x, y: frame.minY - views.origin.y,
                           width: frame.width, height: frame.height)
        if view.frame != local { view.frame = local }
        if view.isHidden != cursor.hidesStandIns { view.isHidden = cursor.hidesStandIns }
        view.takesHits = cursor.standInsTakeHits
        view.update(from: control)
        views.append(view)
    }
}
