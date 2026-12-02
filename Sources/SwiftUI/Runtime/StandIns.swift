import Foundation
import WSUAppKit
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
// a `Picker`, a `Menu` and a `DisclosureGroup`'s indicator (and `Stepper`,
// `Link`, `ColorPicker` and `DatePicker` when the runtime shows them). Text,
// images, shapes, backgrounds and rows have none; text fields, secure fields
// and editors have none either, because they are to be real `NSTextField`s.
// Classes particular to one macOS release, focus-ring views and row-wide
// views are left out. LAD's revision test counts exactly two leaves per row,
// its two buttons, so any other view in a row changes what it sees.
//
// A stand-in:
//
// - is an `NSView`, or for a button in the borderless and link styles an
//   `NSButton` (those two are `NSButton`s on every release), with the label's
//   text as its `title` and `performClick(_:)` performing the button;
// - has no platform element (`_ownsPlatformElement` false): it draws nothing,
//   takes no pointer input from the platform, adds nothing to what assistive
//   technology sees (the control's own element is already named by its
//   label), and is not an accessibility element to AppKit either;
// - covers what the Mac's AppKit control would: a button's whole frame, its
//   label included; a toggle with its label; a slider's track only;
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

    /// Whether the stand-in is an `NSButton`.
    var standInIsButton: Bool { get }
}

extension _ControlStandInNode {
    var standInIsButton: Bool { false }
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
extension _MenuNode: _ControlStandInNode {
    var standInFrame: CGRect? { isMenuItem ? nil : display?.layoutBounds }
}

// MARK: - The views

/// What the two kinds of stand-in have in common.
@MainActor
internal protocol _StandInView: NSView {
    /// The node of the control the view stands in for.
    var control: (any _ControlStandInNode)? { get }
    /// Whether the control's content takes hits; false under
    /// `allowsHitTesting(false)`.
    var takesHits: Bool { get set }
}

/// The stand-in of a control that is not an `NSButton` on a Mac.
@MainActor
internal final class _ControlStandIn: NSView, _StandInView {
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
}

/// The stand-in of a button in the borderless or link style, which is an
/// `NSButton` on every macOS release: its title is the label's text, and
/// `performClick(_:)` performs the button.
@MainActor
internal final class _ButtonStandIn: NSButton, _StandInView {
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
            if (view is _ButtonStandIn) == control.standInIsButton { return view }
            view.removeFromSuperview()
        }
        let view: any _StandInView = control.standInIsButton
            ? _ButtonStandIn(control: control) : _ControlStandIn(control: control)
        entries[key] = Entry(control: control, view: view)
        if entries.count >= pruneAt {
            entries = entries.filter { $0.value.control != nil && $0.value.view != nil }
            pruneAt = max(256, entries.count * 2)
        }
        return view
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
        (view as? _ButtonStandIn)?.update(from: control)
        views.append(view)
    }
}
