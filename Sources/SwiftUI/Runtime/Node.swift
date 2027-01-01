import Foundation
import WSUAppKit
import WSUPlatform

// The retained view tree. See Docs/runtime-architecture.md.
//
// A node exists for every view value on screen. Updating gives a node a new
// value of its view and reconciles its children; layout sizes and places the
// tree; committing to platform elements comes later and is not in this file.
// Nothing here touches the platform except through `_Platform`, so the whole
// of it runs under test without a window.

/// What the runtime needs from the platform. Tests supply a fake.
@MainActor
internal protocol _Platform: AnyObject {
    /// The size `string` takes when drawn in `font`, wrapped to `width` (nil
    /// for no wrapping) and limited to `lineLimit` lines (nil for no limit).
    func measureText(_ string: String, font: Font?, lineLimit: Int?, width: CGFloat?) -> CGSize
    /// The distances from the top of `string`, laid out as `measureText` lays
    /// it out, down to its first and its last baseline. A default in
    /// `Runtime/Leaves.swift` estimates them from the height of a line.
    func textBaselines(_ string: String, font: Font?, lineLimit: Int?, width: CGFloat?) -> (first: CGFloat, last: CGFloat)
    /// The size of text resolved to runs and layout options, wrapped to
    /// `width`. This is what a `Text` is measured with. The default, in
    /// `Runtime/Leaves.swift`, measures the characters in the text's first
    /// font, which suits a platform whose text is arithmetic.
    func measureText(_ text: _ResolvedText, width: CGFloat?) -> CGSize
    /// The baselines of resolved text; see `textBaselines(_:font:lineLimit:width:)`.
    func textBaselines(_ text: _ResolvedText, width: CGFloat?) -> (first: CGFloat, last: CGFloat)
    /// The size of the system symbol `name` drawn in `font` (nil for the
    /// body style) at `scale`. Added for `Image(systemName:)`; a default in
    /// `Runtime/ImageNode.swift` derives it from the font's line height.
    func symbolSize(_ name: String, font: Font?, scale: Image.Scale) -> CGSize
    /// The size in points of the image named `name` in `bundle` (nil for the
    /// main bundle), or nil if there is none. Added for `Image(_:bundle:)`;
    /// the default in `Runtime/ImageNode.swift` finds none.
    func imageSize(named name: String, bundle: Bundle?) -> CGSize?
}

/// Something a container lays out: a unary node, or a wrapper's view of one.
///
/// An item is also the source of its own alignment guides (`_GuideSource`):
/// `explicitGuide(_:for:)` answers for one guide at one size, in the item's
/// own coordinates.
@MainActor
internal protocol _LayoutItem: _GuideSource {
    /// The size the item takes for a proposal. Cached for the layout pass.
    func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize
    /// Gives the item its frame, in the host's coordinates, and lays out
    /// whatever is inside it.
    func place(at origin: CGPoint, size: CGSize)
    /// The frame the item was last given, in the host's coordinates.
    var frame: CGRect { get }
    var layoutPriority: Double { get }
    /// The item's place from back to front among the items of its container.
    /// It changes the order of drawing and nothing about layout.
    var zIndex: Double { get }
    var spacing: ViewSpacing { get }
    /// A value set with `layoutValue(key:value:)`, by the key's type.
    func layoutValue(for key: ObjectIdentifier) -> Any?
    /// The axis of the stack that holds the item, which spacers and dividers
    /// follow. Set by the container before it measures.
    var stackOrientation: Axis? { get set }
    /// The node that presents the item: the item itself when it is a node,
    /// and otherwise the wrapper whose view of its content the item is.
    var node: _ViewNode { get }
}

extension _LayoutItem {
    /// The item's size and alignment guides for a proposal.
    func dimensions(in proposal: ProposedViewSize) -> ViewDimensions {
        ViewDimensions(size: sizeThatFits(proposal), source: self)
    }
}

/// Items in the order they are drawn, back to front: by z-index, and in view
/// order among equal z-indices.
@MainActor
internal func _inDrawingOrder(_ items: [any _LayoutItem]) -> [any _LayoutItem] {
    let indices = items.map(\.zIndex)
    guard indices.contains(where: { $0 != 0 }) else { return items }
    return items.indices
        .sorted { indices[$0] < indices[$1] || (indices[$0] == indices[$1] && $0 < $1) }
        .map { items[$0] }
}

/// How many answers a cache keeps. A container asks an item about a handful
/// of proposals in a pass; more come only as the space around it changes,
/// as when a window is resized, and the oldest of those are let go.
private let _layoutCacheLimit = 32

/// Explicit guide values already worked out while a node's layout stamp is
/// unchanged. A guide of a wrapper or a container is found by asking what is
/// inside it, and may be asked for by every level above; without this the
/// questions multiply at each level.
internal struct _GuideCache {
    private var stamp = -1
    private var entries: [(key: _GuideKey, size: CGSize, value: CGFloat?)] = []

    /// The cached answer: nil if there is none, and otherwise the value,
    /// which is itself nil for a guide the item does not set.
    func lookup(_ key: _GuideKey, size: CGSize, stamp current: Int) -> CGFloat?? {
        guard stamp == current else { return nil }
        for entry in entries where entry.size == size && entry.key == key { return .some(entry.value) }
        return nil
    }

    mutating func store(_ value: CGFloat?, for key: _GuideKey, size: CGSize, stamp current: Int) {
        if stamp != current {
            stamp = current
            entries.removeAll(keepingCapacity: true)
        }
        if entries.count == _layoutCacheLimit { entries.removeFirst(_layoutCacheLimit / 2) }
        entries.append((key, size, value))
    }

    mutating func reset() {
        entries.removeAll(keepingCapacity: true)
    }
}

/// Sizes already computed while a node's layout stamp is unchanged.
/// Containers ask a child for its size several times per pass; without this
/// a deep tree is measured an exponential number of times. Kept from one
/// pass to the next, it makes a pass measure only what changed.
internal struct _SizeCache {
    private var stamp = -1
    private var entries: [(proposal: ProposedViewSize, size: CGSize)] = []
    /// Whether every answer given under the stamp is still kept.
    private var keepsEveryAnswer = true

    mutating func reset() {
        entries.removeAll(keepingCapacity: true)
        keepsEveryAnswer = false
    }

    /// Every answer given while the stamp has been `current`, or nil when
    /// there are none or some were let go.
    func answers(stamp current: Int) -> [(proposal: ProposedViewSize, size: CGSize)]? {
        guard stamp == current, keepsEveryAnswer, !entries.isEmpty else { return nil }
        return entries
    }

    mutating func value(for proposal: ProposedViewSize, stamp current: Int, compute: () -> CGSize) -> CGSize {
        if stamp != current {
            stamp = current
            entries.removeAll(keepingCapacity: true)
            keepsEveryAnswer = true
        }
        for entry in entries where entry.proposal == proposal { return entry.size }
        // A view under the node that takes a value while it is measured
        // changes the node's stamp, and the answer, kept under the stamp it
        // was asked with, is let go at the next question.
        let size = compute()
        guard stamp == current else { return size }
        if entries.count == _layoutCacheLimit {
            entries.removeFirst(_layoutCacheLimit / 2)
            keepsEveryAnswer = false
        }
        entries.append((proposal, size))
        return size
    }
}

/// One node of the retained view tree.
@MainActor
internal class _ViewNode: _LayoutItem {
    weak var parent: _ViewNode?
    weak var host: _ViewHost?
    /// The environment this node was last updated with.
    var environment = EnvironmentValues()
    /// The type of the view this node realises. A value of another type at
    /// the same place replaces the node.
    private(set) var viewType: Any.Type = Never.self
    private(set) var isMounted = false
    /// Distance from the root, so that dirty nodes are updated parents first.
    private(set) var depth = 0
    /// The host update round in which the node last took a value. One that
    /// brings only a new environment does not count, so that the node is
    /// still refreshed if it is waiting to be.
    fileprivate(set) var updatedInRound = -1
    /// The node's frame in the host's coordinates, set by layout.
    private(set) var frame: CGRect = .zero

    private var sizeCache = _SizeCache()

    /// Changes whenever what layout works out for the node may have changed:
    /// when the node first takes a value, takes one that may change its
    /// layout or is refreshed, when anything under it does so or is removed,
    /// or when a representable's view says its size changed. The node's
    /// sizes and guides, and a container's items, are kept for as long as it
    /// is unchanged, so that a pass measures again only what changed and the
    /// nodes above it.
    private(set) var layoutStamp = 0

    /// Whether the node has a layout of its own. One that has none lays out
    /// as its children do, its items being theirs, so a new value of its
    /// view changes its layout only through them, and their stamps say so.
    /// True by default.
    var hasLayoutOfItsOwn: Bool { true }

    /// Set by `update(_:)` when the value just taken leaves the node's own
    /// layout as it was: its size for every proposal, its guides, its
    /// spacing, priority and layout values. The node's stamp is then kept.
    /// Cleared before every update; a node that cannot tell leaves it false.
    final var keepsLayout = false
    private var hasTakenValue = false

    /// Whether the node's sizes and guides are the same whatever it
    /// contains, so that a change of layout inside it is none for the nodes
    /// above it.
    var layoutIgnoresContent: Bool { false }

    /// Notes that the node's layout may have changed, and so that of every
    /// node above it, as far as one whose layout ignores its content.
    final func invalidateLayout() {
        var node: _ViewNode? = self
        while let current = node {
            current.layoutStamp &+= 1
            if current.layoutIgnoresContent, current.hasTakenValue { return }
            node = current.parent
        }
    }

    /// Whether the node is in a view that its container holds and does not
    /// show: a candidate a `ViewThatFits` has not chosen. It is measured,
    /// and its state is kept, but it is not in the picture: it has nothing
    /// on screen, takes no input or focus, and sends nothing up the tree.
    private(set) final var isLeftOut = false
    /// Whether the node's children are told apart as shown and left out, so
    /// that a new one is left out until it is told.
    private final var choosesAmongChildren = false

    /// Leaves the node out, with everything under it, or shows it again.
    final func leaveOut(_ leavesOut: Bool) {
        guard isLeftOut != leavesOut || choosesAmongChildren else { return }
        choosesAmongChildren = false
        setLeftOut(leavesOut)
        leaveOutContent(leavesOut)
    }

    /// Shows the node, whose children the caller then shows or leaves out
    /// one by one.
    final func showChoosingAmongChildren() {
        choosesAmongChildren = true
        setLeftOut(false)
    }

    /// Does for the node's children what `leaveOut(_:)` did for the node. A
    /// node that chooses among them overrides this.
    func leaveOutContent(_ leavesOut: Bool) {
        for child in children { child.leaveOut(leavesOut) }
    }

    private func setLeftOut(_ leavesOut: Bool) {
        guard isLeftOut != leavesOut else { return }
        isLeftOut = leavesOut
        host?.leftOutDidChange(self)
    }

    /// The node's platform element, once the commit step has made it. Only
    /// a node that conforms to `_ElementNode` has one. See Commit.swift.
    final var element: (any PlatformElement)?
    /// What the commit step last pushed for the node.
    final var committed = _CommittedState()
    /// The node's element in AppKit's accessibility tree, once something has
    /// asked for it. See AccessibilityElements.swift.
    final var accessibilityElement: _NodeAccessibilityElement?

    var stackOrientation: Axis? {
        didSet { if oldValue != stackOrientation { sizeCache.reset() } }
    }

    init() {}

    // MARK: Update

    /// Gives the node a value of its view and the environment to use.
    final func apply(_ view: any View, environment: EnvironmentValues) {
        viewType = type(of: view)
        self.environment = environment
        if _UpdateTrace.isOn { _UpdateTrace.applied += 1 }
        keepsLayout = false
        if takesOnlyEnvironment, passesOnItsValue {
            update(view)
        } else {
            takingNewValue { update(view) }
        }
        // A node's first value is new to its container whatever it is.
        if !hasTakenValue || (hasLayoutOfItsOwn && !keepsLayout) { invalidateLayout() }
        hasTakenValue = true
        host?.setNeedsLayout()
    }

    /// Takes a new value of the node's view: stores what it needs and
    /// reconciles its children. `environment` is already set.
    func update(_ view: any View) {}

    /// Whether the views the node gives its children are those of its own
    /// value, whatever its environment, so that an update that brings only a
    /// new environment (see EquatableNodes.swift) is one for them as well.
    /// False by default: the children then take what they are given as new.
    var passesOnItsValue: Bool { false }

    /// Whether the update under way brings a new environment, and otherwise
    /// the value the node already has.
    final var takesOnlyEnvironment: Bool { host?.updatesOnlyEnvironment ?? false }

    /// Runs an update of the node in which what its children are given
    /// counts as new.
    final func takingNewValue(_ update: () -> Void) {
        updatedInRound = host?.updateRound ?? -1
        guard let host, host.updatesOnlyEnvironment else { return update() }
        host.updatesOnlyEnvironment = false
        update()
        host.updatesOnlyEnvironment = true
    }

    /// Called on every node above one that was refreshed: what is shown
    /// under it may be new though it was given nothing.
    func contentDidChange() {}

    /// Runs the update again with the value the node already has, because
    /// something it depends on changed. Only nodes that evaluate a body
    /// override this.
    func refresh() {}

    /// The nodes directly under this one, in view order: the order in which
    /// the views are written, which is the order preferences are folded in.
    /// It is not the drawing order. Among a container's items that is set
    /// by `zIndex` (see `_inDrawingOrder`), and a background is drawn before
    /// its content although it is written after it.
    var children: [_ViewNode] { [] }

    /// The nodes directly under this one in the order they are drawn, back
    /// to front. The commit step walks these. The same as `children` unless
    /// a node says otherwise.
    var drawingChildren: [_ViewNode] { children }

    /// Whether the node only gives structure: it has no layout and nothing
    /// to show of its own, and its children's items are its parent's.
    var isStructural: Bool { false }

    /// Brings the child at one position in line with `view`: updates the
    /// existing node when the type is unchanged, and replaces it otherwise.
    final func reconcile(_ existing: _ViewNode?, with view: any View, environment: EnvironmentValues) -> _ViewNode {
        if let existing, existing.viewType == type(of: view) {
            existing.apply(view, environment: environment)
            return existing
        }
        existing?.unmount()
        let node = _makeNode(for: view)
        node.parent = self
        node.host = host
        node.depth = depth + 1
        node.isLeftOut = isLeftOut || choosesAmongChildren
        // Mounted before its first update, so that state changed while the
        // tree under it is being built (by a descendant's `didMount`, say)
        // marks it for another update instead of being dropped.
        node.isMounted = true
        node.apply(view, environment: environment)
        node.didMount()
        return node
    }

    /// Removes the node and everything under it from the tree.
    final func unmount() {
        // The node's container lays out without it from now on.
        parent?.invalidateLayout()
        unmountSubtree()
    }

    private func unmountSubtree() {
        for child in children { child.unmountSubtree() }
        willUnmount()
        isMounted = false
        // The element leaves the platform's tree at the next commit, when
        // its parent's children are arranged without it.
        element = nil
        committed = _CommittedState()
        host?.forget(self)
    }

    func didMount() {}
    func willUnmount() {}

    /// Marks the node as needing `refresh()` in the host's next pass. Safe to
    /// call from any thread.
    nonisolated func invalidate() {
        _onMainActor { [weak self] in
            guard let self, self.isMounted else { return }
            self.host?.invalidate(self)
        }
    }

    private final lazy var reading = _ObservedReading()

    /// Evaluates the node's body, or reads what it shows of a binding, in the
    /// node's own update. When what was read of an observable model changes,
    /// the node is refreshed. Making a binding (`$model.isOn`) reads nothing,
    /// so the body that made it is not evaluated again, and only the reader
    /// learns of the change.
    ///
    /// A reading takes the place of the one before it: a node that reads at
    /// several places has an `_ObservedReading` for each of the others.
    final func observing<Value>(_ read: () -> Value) -> Value {
        reading.read(read) { [weak self] in self?.invalidate() }
    }

    // MARK: Layout

    /// Adds this node's layout items to `items`. A unary node adds itself. A
    /// node with no layout of its own (a tuple, a group, a conditional) adds
    /// its children's items instead, so that they join the parent's list.
    func appendItems(to items: inout [any _LayoutItem]) {
        items.append(self)
    }

    final func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        sizeCache.value(for: proposal, stamp: layoutStamp) {
            if _UpdateTrace.isOn { _UpdateTrace.measured += 1 }
            return measure(proposal)
        }
    }

    /// Computes the size for a proposal. `sizeThatFits` caches the result.
    func measure(_ proposal: ProposedViewSize) -> CGSize { .zero }

    /// Whether the node, measured again, gives every proposal it has
    /// answered since its stamp last changed the size it gave then. A node
    /// whose size depends on what it cannot compare, such as an AppKit view,
    /// keeps its layout when this is so: nothing laid out from its answers
    /// can differ.
    final func measuresAsBefore() -> Bool {
        guard let answers = sizeCache.answers(stamp: layoutStamp) else { return false }
        return answers.allSatisfy { measure($0.proposal) == $0.size }
    }

    func place(at origin: CGPoint, size: CGSize) {
        frame = CGRect(origin: origin, size: size)
    }

    var layoutPriority: Double { 0 }
    var zIndex: Double { 0 }
    var spacing: ViewSpacing { ViewSpacing() }
    func layoutValue(for key: ObjectIdentifier) -> Any? { nil }
    func explicitGuide(_ key: _GuideKey, for size: CGSize) -> CGFloat? { nil }
    final var node: _ViewNode { self }

    /// The frame of what the node shows, in the host's coordinates: the
    /// union of the frames its layout items were last given. For a modifier
    /// that is the modified view's frame, so a padded view's includes the
    /// padding. Nil for a node that shows nothing.
    final var layoutBounds: CGRect? {
        var items: [any _LayoutItem] = []
        appendItems(to: &items)
        guard var bounds = items.first?.frame else { return nil }
        for item in items.dropFirst() { bounds = bounds.union(item.frame) }
        return bounds
    }

    // MARK: Values that travel upward

    /// Folds the preference values set at or under this node into `value`, in
    /// view order. Nodes that write or transform a preference override this;
    /// the default visits the children that are shown.
    func reducePreference<K: PreferenceKey>(_ key: K.Type, into value: inout K.Value) {
        for child in children where !child.isLeftOut { child.reducePreference(key, into: &value) }
    }

    /// The value of a preference for the tree under this node.
    final func preference<K: PreferenceKey>(_ key: K.Type) -> K.Value {
        var value = K.defaultValue
        reducePreference(key, into: &value)
        return value
    }

    // MARK: After a pass

    /// Called after every update of the tree, before layout, on nodes that
    /// registered with `host.observeUpdates(_:)`. A node that reacts to
    /// values gathered from the tree, such as preferences, does its work here.
    /// Changing state here causes another round.
    func treeDidUpdate() {}

    /// Called after every layout on nodes that registered with
    /// `host.observeLayout(_:)`. A node that reports geometry does its work
    /// here. Changing state here causes another round.
    func treeDidLayout() {}

    // MARK: Inspection

    /// A short description for tests and debugging.
    var debugName: String { String(describing: Swift.type(of: self)) }

    /// Visits this node and every node under it, parents first.
    final func walk(_ visit: (_ViewNode) -> Void) {
        visit(self)
        for child in children { child.walk(visit) }
    }

    /// Visits this node and every node under it that it shows, parents first.
    final func walkShown(_ visit: (_ViewNode) -> Void) {
        visit(self)
        for child in children where isLeftOut || !child.isLeftOut { child.walkShown(visit) }
    }

    fileprivate final func markMountedAsRoot(host: _ViewHost) {
        self.host = host
        isMounted = true
    }
}

/// Makes the node for a view: the view's own kind if it is primitive, and a
/// node that evaluates `body` otherwise.
@MainActor
internal func _makeNode(for view: any View) -> _ViewNode {
    if let primitive = view as? any _PrimitiveView {
        return primitive._makeNode()
    }
    // A representable has no body: its node shows its AppKit view.
    if let representable = view as? any NSViewRepresentable {
        return _makeRepresentableNode(representable)
    }
    return _makeCompositeNode(view)
}

/// Runs `work` on the main actor: at once when already on the main thread,
/// and soon otherwise.
internal func _onMainActor(_ work: @escaping @MainActor () -> Void) {
    if Thread.isMainThread {
        MainActor.assumeIsolated(work)
    } else {
        DispatchQueue.main.async { MainActor.assumeIsolated(work) }
    }
}

/// The parent of a host's root view. It gives the root something to be
/// reconciled against and overlays the root's items in the host's bounds.
@MainActor
internal final class _RootNode: _ViewNode {
    var child: _ViewNode?

    override var children: [_ViewNode] { child.map { [$0] } ?? [] }
    override var isStructural: Bool { true }
    override var hasLayoutOfItsOwn: Bool { false }

    override func update(_ view: any View) {
        child = reconcile(child, with: view, environment: environment)
    }

    override func appendItems(to items: inout [any _LayoutItem]) {
        child?.appendItems(to: &items)
    }
}

/// Owns one tree of nodes: the content of a window or of a hosting view.
@MainActor
internal final class _ViewHost {
    let platform: any _Platform
    /// Keyboard focus, focused values and scene storage for this tree. See
    /// `Runtime/DataFlow.swift`.
    let dataFlow = _HostDataFlow()
    /// The environment the root view is given.
    var environment = EnvironmentValues() {
        didSet { if let rootView { setRoot(rootView) } }
    }

    private let rootNode = _RootNode()
    private var rootView: (any View)?
    private var dirty: [_ViewNode] = []
    private var isScheduled = false
    private(set) var isUpdating = false
    private var isTakingRoot = false
    /// Whether nodes are being given values, in a pass or by `setRoot(_:)`:
    /// what is read then is read by the content, not by an action.
    var isMakingContent: Bool { isUpdating || isTakingRoot }
    private var updateObservers: [_ViewNode] = []
    private var layoutObservers: [_ViewNode] = []
    private(set) var needsLayout = true
    private(set) var layoutPass = 0
    private(set) var updateRound = 0
    /// How many times `update()` has run.
    private(set) var updateCount = 0

    /// Set while nodes are given a new environment with the values they
    /// already have. See EquatableNodes.swift.
    fileprivate(set) var updatesOnlyEnvironment = false
    /// The environments compared last, and whether they were the same: many
    /// nodes under one are given the same two.
    private var comparedEnvironments: (old: EnvironmentValues, new: EnvironmentValues, areSame: Bool)?

    /// Runs an update that gives nodes a new environment and nothing else new.
    func updatingOnlyEnvironment(_ update: () -> Void) {
        let outer = updatesOnlyEnvironment
        updatesOnlyEnvironment = true
        update()
        updatesOnlyEnvironment = outer
    }

    /// Whether every value of two environments is the same, as far as can be
    /// told.
    func isSameEnvironment(_ old: EnvironmentValues, _ new: EnvironmentValues) -> Bool {
        if _isSameInMemory(old, new) { return true }
        if let last = comparedEnvironments, _isSameInMemory(last.old, old), _isSameInMemory(last.new, new) {
            return last.areSame
        }
        let areSame = old._isSame(as: new)
        comparedEnvironments = (old, new, areSame)
        return areSame
    }

    /// The space the content is laid out in.
    var size: CGSize = .zero {
        didSet {
            if size != oldValue {
                needsLayout = true
                schedule()
            }
        }
    }

    /// Called when the host needs `update()` to run. The owner arranges for
    /// that on the main queue. Tests leave it nil and call `update()` themselves.
    var scheduleUpdate: (() -> Void)?

    /// Called at the end of every `update()`, after the commit. The owner of
    /// the host reads what the content asks of it here: a window its title,
    /// its colour scheme and the smallest size its content can take. A
    /// measurement asked for from here uses the pass that has just run.
    var didUpdate: (() -> Void)?

    init(platform: any _Platform) {
        self.platform = platform
        services = nil
        rootNode.markMountedAsRoot(host: self)
    }

    /// A host that measures with, and shows its content through, a platform.
    init(services: any PlatformServices) {
        platform = _PlatformAdapter(services)
        self.services = services
        rootNode.markMountedAsRoot(host: self)
    }

    private let services: (any PlatformServices)?

    /// The platform that makes the content's elements.
    var elementPlatform: any PlatformServices { services ?? Platform.current }

    /// The element the content is shown in: the elements of the nodes are
    /// kept as its children, in its coordinates. Nil for a host that only
    /// lays out, as most tests' hosts do.
    var rootElement: (any PlatformElement)? {
        didSet {
            guard rootElement !== oldValue else { return }
            // Escape runs the focused view's exit command (ExitCommands.swift).
            if let rootElement { installCommandKeys(on: rootElement) }
            for child in committedRootChildren { child.removeFromParent() }
            committedRootChildren = []
            needsLayout = true
            schedule()
        }
    }

    /// The root element's children as the last commit arranged them.
    var committedRootChildren: [any PlatformElement] = []

    /// The AppKit view the host's content is shown in: a hosting view. The
    /// views of representables become its subviews. Nil for a host that is
    /// not in a view, where a representable's view is made and sized but
    /// shown nowhere.
    weak var ownerView: NSView? {
        didSet {
            guard ownerView !== oldValue else { return }
            root.walk { ($0 as? any _HostedViewNode)?.attachHostedView() }
        }
    }

    /// The node of the root view.
    var root: _ViewNode { rootNode }

    /// Shows `view` as the host's content, replacing or updating what was there.
    func setRoot(_ view: any View) {
        rootView = view
        updateRound += 1
        let wasTakingRoot = isTakingRoot
        isTakingRoot = true
        rootNode.apply(view, environment: environment)
        isTakingRoot = wasTakingRoot
        schedule()
    }

    func invalidate(_ node: _ViewNode) {
        if !dirty.contains(where: { $0 === node }) { dirty.append(node) }
        schedule()
    }

    func setNeedsLayout() {
        needsLayout = true
        schedule()
    }

    /// Set when what is left out (`_ViewNode.isLeftOut`) changed since it was
    /// last acted on, with the nodes among it that show an AppKit view.
    private var leftOutChanged = false
    private var leftOutViews: [any _HostedViewNode] = []

    fileprivate func leftOutDidChange(_ node: _ViewNode) {
        leftOutChanged = true
        if let node = node as? any _HostedViewNode { leftOutViews.append(node) }
    }

    /// Follows a layout that changed what is left out: the AppKit views in
    /// it leave their containers, or come back to them, focus in it ends,
    /// and the focused values are gathered again. The observers that then
    /// run find what they are to do from the nodes.
    private func settleLeftOut() {
        guard leftOutChanged else { return }
        leftOutChanged = false
        let views = leftOutViews
        leftOutViews = []
        for node in views where node.isMounted {
            if node.isLeftOut { node.detachHostedView() } else { node.attachHostedView() }
        }
        dataFlow.validateFocus()
        dataFlow.publisherDidChange()
    }

    func forget(_ node: _ViewNode) {
        dirty.removeAll { $0 === node }
        updateObservers.removeAll { $0 === node }
        layoutObservers.removeAll { $0 === node }
    }

    /// Has `treeDidUpdate()` called on `node` after each update, until it is unmounted.
    func observeUpdates(_ node: _ViewNode) {
        if !updateObservers.contains(where: { $0 === node }) { updateObservers.append(node) }
    }

    /// Has `treeDidLayout()` called on `node` after each layout, until it is unmounted.
    func observeLayout(_ node: _ViewNode) {
        if !layoutObservers.contains(where: { $0 === node }) { layoutObservers.append(node) }
    }

    private func schedule() {
        // A change made while `update()` runs is picked up by its loop, so
        // asking for another call would only run one that finds nothing to do.
        guard !isScheduled, !isUpdating else { return }
        isScheduled = true
        scheduleUpdate?()
    }

    /// One pass: brings dirty nodes up to date, parents first, lets observers
    /// react, lays out if anything changed, and lets observers react to the
    /// layout. Observers may change state, which starts the pass again; a
    /// tree that never settles is cut off.
    func update() {
        guard !isUpdating else { return }
        isScheduled = false
        isUpdating = true
        updateCount += 1
        defer { isUpdating = false }
        let traceStart = _UpdateTrace.isOn ? _UpdateTrace.now() : 0
        if _UpdateTrace.isOn { _UpdateTrace.reset() }
        var passes = 0
        repeat {
            passes += 1
            if passes > 20 {
                assertionFailure("WinSwiftUI: the view tree did not settle after 20 passes")
                dirty.removeAll()
                needsLayout = false
                leftOutChanged = false
                break
            }
            let updateStart = _UpdateTrace.isOn ? _UpdateTrace.now() : 0
            settleLeftOut()
            refreshDirtyNodes()
            for observer in updateObservers where observer.isMounted { observer.treeDidUpdate() }
            if _UpdateTrace.isOn { _UpdateTrace.updateNanoseconds += _UpdateTrace.now() - updateStart }
            if !dirty.isEmpty { continue }
            if needsLayout {
                let layoutStart = _UpdateTrace.isOn ? _UpdateTrace.now() : 0
                layout()
                for observer in layoutObservers where observer.isMounted { observer.treeDidLayout() }
                if _UpdateTrace.isOn { _UpdateTrace.layoutNanoseconds += _UpdateTrace.now() - layoutStart }
            }
        } while !dirty.isEmpty || needsLayout || leftOutChanged
        comparedEnvironments = nil
        let commitStart = _UpdateTrace.isOn ? _UpdateTrace.now() : 0
        commit()
        if _UpdateTrace.isOn { _UpdateTrace.report(started: traceStart, commitNanoseconds: _UpdateTrace.now() - commitStart) }
        didUpdate?()
    }

    private func refreshDirtyNodes() {
        var rounds = 0
        while !dirty.isEmpty {
            rounds += 1
            if rounds > 100 {
                // A body that changes its own state on every evaluation.
                assertionFailure("WinSwiftUI: the view tree did not settle after 100 update rounds")
                dirty.removeAll()
                break
            }
            updateRound += 1
            let batch = dirty.sorted { $0.depth < $1.depth }
            dirty.removeAll()
            // A node already updated this round, because an ancestor was
            // refreshed, does not need its own refresh.
            for node in batch where node.isMounted && node.updatedInRound != updateRound {
                node.updatedInRound = updateRound
                if _UpdateTrace.isOn { _UpdateTrace.refreshed.append(node.debugName) }
                node.refresh()
                // A refresh may change the node's size without giving it a
                // value: a representable's view updated, a field's text read.
                // A body evaluated again changes layout only through the
                // values its children take.
                if node.hasLayoutOfItsOwn { node.invalidateLayout() }
                var ancestor = node.parent
                while let current = ancestor {
                    current.contentDidChange()
                    ancestor = current.parent
                }
                setNeedsLayout()
            }
        }
    }

    /// Sizes and places the tree in `size`.
    func layout() {
        layoutPass += 1
        needsLayout = false
        var items: [any _LayoutItem] = []
        rootNode.appendItems(to: &items)
        // Several root items are overlaid and centred, each offered the whole space.
        for item in items {
            let itemSize = item.sizeThatFits(ProposedViewSize(size))
            let origin = CGPoint(x: (size.width - itemSize.width) / 2, y: (size.height - itemSize.height) / 2)
            item.place(at: origin, size: itemSize)
        }
    }
}
