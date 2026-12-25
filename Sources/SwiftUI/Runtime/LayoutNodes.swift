import Foundation

// Nodes that take part in layout: containers that run a `Layout` over their
// items, and wrappers that change how one item is sized or placed.

// MARK: - Wrappers

/// A node around one content view that may change the layout of each of the
/// content's items.
///
/// SwiftUI applies a modifier to every view of a group: `Group { A; B }.padding()`
/// pads A and B separately. So a wrapper does not lay out "its child". It
/// offers one wrapped item per item of its content, and its layout methods
/// are written in terms of the item being wrapped.
@MainActor
internal class _WrapperNode: _ViewNode {
    var content: _ViewNode?
    private var wrapped: [ObjectIdentifier: _WrappedItem] = [:]

    override var children: [_ViewNode] { content.map { [$0] } ?? [] }

    /// Whether the wrapper changes layout. One that does not passes its
    /// content's items through untouched.
    var affectsLayout: Bool { false }

    override var hasLayoutOfItsOwn: Bool { affectsLayout }
    // A modifier's content, and what it puts around it, are the view's.
    override var passesOnItsValue: Bool { true }

    override func appendItems(to items: inout [any _LayoutItem]) {
        guard affectsLayout else {
            content?.appendItems(to: &items)
            return
        }
        var inner: [any _LayoutItem] = []
        content?.appendItems(to: &inner)
        var kept: [ObjectIdentifier: _WrappedItem] = [:]
        for base in inner {
            let key = ObjectIdentifier(base)
            let item = wrapped[key] ?? _WrappedItem(wrapper: self, base: base)
            kept[key] = item
            items.append(item)
        }
        wrapped = kept
    }

    // The layout of one item of the content, as this wrapper changes it.

    func size(of base: any _LayoutItem, for proposal: ProposedViewSize) -> CGSize {
        base.sizeThatFits(proposal)
    }

    /// Where the wrapped item goes when the wrapper's item has `size`, in
    /// the wrapper's own coordinates. A wrapper that insets, aligns or
    /// positions its content says so here, once: both placing the content
    /// and moving its alignment guides into the wrapper's coordinates follow
    /// from it.
    func frame(of base: any _LayoutItem, in size: CGSize) -> CGRect {
        CGRect(origin: .zero, size: size)
    }

    func place(_ base: any _LayoutItem, at origin: CGPoint, size: CGSize) {
        let inner = frame(of: base, in: size)
        base.place(at: CGPoint(x: origin.x + inner.minX, y: origin.y + inner.minY), size: inner.size)
    }

    func priority(of base: any _LayoutItem) -> Double { base.layoutPriority }

    func zIndex(of base: any _LayoutItem) -> Double { base.zIndex }

    func spacing(of base: any _LayoutItem) -> ViewSpacing { base.spacing }

    func layoutValue(of base: any _LayoutItem, for key: ObjectIdentifier) -> Any? {
        base.layoutValue(for: key)
    }

    /// The explicit value of a guide for the wrapper's item at `size`: by
    /// default the content's own, moved by where the content sits.
    func explicitGuide(of base: any _LayoutItem, _ key: _GuideKey, for size: CGSize) -> CGFloat? {
        let inner = frame(of: base, in: size)
        guard let value = base.explicitGuide(key, for: inner.size) else { return nil }
        return value + (key.axis == .horizontal ? inner.minX : inner.minY)
    }
}

/// One item of a wrapper's content, as the wrapper presents it to a container.
@MainActor
internal final class _WrappedItem: _LayoutItem {
    private unowned let wrapper: _WrapperNode
    private let base: any _LayoutItem
    private var cache = _SizeCache()
    private var guides = _GuideCache()
    private(set) var frame: CGRect = .zero

    init(wrapper: _WrapperNode, base: any _LayoutItem) {
        self.wrapper = wrapper
        self.base = base
    }

    var node: _ViewNode { wrapper }

    var stackOrientation: Axis? {
        get { base.stackOrientation }
        set { base.stackOrientation = newValue }
    }

    func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        // The base is under the wrapper, so the wrapper's stamp covers both.
        cache.value(for: proposal, stamp: wrapper.layoutStamp) {
            wrapper.size(of: base, for: proposal)
        }
    }

    func place(at origin: CGPoint, size: CGSize) {
        frame = CGRect(origin: origin, size: size)
        wrapper.place(base, at: origin, size: size)
    }

    var layoutPriority: Double { wrapper.priority(of: base) }
    var zIndex: Double { wrapper.zIndex(of: base) }
    var spacing: ViewSpacing { wrapper.spacing(of: base) }

    func layoutValue(for key: ObjectIdentifier) -> Any? {
        wrapper.layoutValue(of: base, for: key)
    }

    func explicitGuide(_ key: _GuideKey, for size: CGSize) -> CGFloat? {
        let stamp = wrapper.layoutStamp
        if let known = guides.lookup(key, size: size, stamp: stamp) { return known }
        let value = wrapper.explicitGuide(of: base, key, for: size)
        guides.store(value, for: key, size: size, stamp: stamp)
        return value
    }
}

/// The node of content wrapped in a primitive modifier of type `M`.
@MainActor
internal class _ModifierNode<M>: _WrapperNode {
    private var stored: M?

    /// The current modifier. Valid from the first update on.
    final var modifier: M { stored! }

    final override func update(_ view: any View) {
        guard let modified = view as? any _AnyModifiedContent, let modifier = modified._anyModifier as? M else {
            preconditionFailure("WinSwiftUI: \(Swift.type(of: self)) was given \(Swift.type(of: view))")
        }
        let previous = stored
        stored = modifier
        modifierDidChange(from: previous)
        if let previous { keepsLayout = layoutIsUnchanged(from: previous) }
        content = reconcile(content, with: modified._anyContent, environment: contentEnvironment)
    }

    /// Called on each update after `modifier` is set and before the content
    /// is reconciled. `previous` is nil the first time.
    func modifierDidChange(from previous: M?) {}

    /// Whether the wrapper lays out its content as it did with `previous`,
    /// given that the content lays out as it did. Asked only of a wrapper
    /// that affects layout. False unless a wrapper can tell.
    func layoutIsUnchanged(from previous: M) -> Bool { false }

    /// The environment the content is updated with.
    var contentEnvironment: EnvironmentValues { environment }
}

// MARK: - Identity

/// An `id(_:)` node seen without its identifier's type.
@MainActor
internal protocol _AnyIdentityNode: _ViewNode {
    var anyID: AnyHashable { get }
}

/// The node of `id(_:)`. When the identifier changes the content is a
/// different view: its node is replaced and its state starts again.
@MainActor
internal final class _IdentityNode<ID: Hashable>: _ModifierNode<_IdentityModifier<ID>>, _AnyIdentityNode {
    var anyID: AnyHashable { AnyHashable(modifier.id) }

    override func modifierDidChange(from previous: _IdentityModifier<ID>?) {
        if let previous, previous.id != modifier.id {
            content?.unmount()
            content = nil
        }
    }
}

extension _IdentityModifier {
    @MainActor func _makeNode() -> _ViewNode { _IdentityNode<ID>() }
}

// MARK: - Environment and traits

@MainActor
internal final class _EnvironmentWritingNode<Value>: _ModifierNode<_EnvironmentKeyWritingModifier<Value>> {
    override var contentEnvironment: EnvironmentValues {
        var values = environment
        values[keyPath: modifier.keyPath] = modifier.value
        return values
    }
}

extension _EnvironmentKeyWritingModifier {
    @MainActor func _makeNode() -> _ViewNode { _EnvironmentWritingNode<Value>() }
}

@MainActor
internal final class _EnvironmentTransformNode: _ModifierNode<_EnvironmentTransformModifier> {
    override var contentEnvironment: EnvironmentValues {
        var values = environment
        modifier.transform(&values)
        return values
    }
}

extension _EnvironmentTransformModifier {
    @MainActor func _makeNode() -> _ViewNode { _EnvironmentTransformNode() }
}

@MainActor
internal final class _LayoutPriorityNode: _ModifierNode<_LayoutPriorityModifier> {
    override var affectsLayout: Bool { true }
    override func priority(of base: any _LayoutItem) -> Double { modifier.value }
    override func layoutIsUnchanged(from previous: _LayoutPriorityModifier) -> Bool { _isSameValue(previous, modifier) }
}

extension _LayoutPriorityModifier {
    @MainActor func _makeNode() -> _ViewNode { _LayoutPriorityNode() }
}

@MainActor
internal final class _LayoutValueNode<K: LayoutValueKey>: _ModifierNode<_LayoutValueModifier<K>> {
    override var affectsLayout: Bool { true }

    override func layoutValue(of base: any _LayoutItem, for key: ObjectIdentifier) -> Any? {
        key == ObjectIdentifier(K.self) ? modifier.value : base.layoutValue(for: key)
    }

    override func layoutIsUnchanged(from previous: _LayoutValueModifier<K>) -> Bool { _isSameValue(previous, modifier) }
}

extension _LayoutValueModifier {
    @MainActor func _makeNode() -> _ViewNode { _LayoutValueNode<K>() }
}

// MARK: - Padding, frames, fixed size, offset

/// The padding the platform applies when none is given.
internal let _defaultPadding: CGFloat = 16

@MainActor
internal final class _PaddingNode: _ModifierNode<_PaddingModifier> {
    override var affectsLayout: Bool { true }
    override func layoutIsUnchanged(from previous: _PaddingModifier) -> Bool { _isSameValue(previous, modifier) }

    private var insets: EdgeInsets {
        if let insets = modifier.insets { return insets }
        let edges = modifier.edges
        return EdgeInsets(top: edges.contains(.top) ? _defaultPadding : 0,
                          leading: edges.contains(.leading) ? _defaultPadding : 0,
                          bottom: edges.contains(.bottom) ? _defaultPadding : 0,
                          trailing: edges.contains(.trailing) ? _defaultPadding : 0)
    }

    override func size(of base: any _LayoutItem, for proposal: ProposedViewSize) -> CGSize {
        let insets = insets
        let horizontal = insets.leading + insets.trailing, vertical = insets.top + insets.bottom
        let inner = ProposedViewSize(width: proposal.width.map { max(0, $0 - horizontal) },
                                     height: proposal.height.map { max(0, $0 - vertical) })
        let size = base.sizeThatFits(inner)
        return CGSize(width: size.width + horizontal, height: size.height + vertical)
    }

    override func frame(of base: any _LayoutItem, in size: CGSize) -> CGRect {
        let insets = insets
        return CGRect(x: insets.leading, y: insets.top,
                      width: max(0, size.width - insets.leading - insets.trailing),
                      height: max(0, size.height - insets.top - insets.bottom))
    }
}

extension _PaddingModifier {
    @MainActor func _makeNode() -> _ViewNode { _PaddingNode() }
}

/// Where a box of `size` sits inside `bounds` for an alignment.
@MainActor
internal func _alignedOrigin(of size: CGSize, in bounds: CGRect, alignment: Alignment) -> CGPoint {
    _alignedOrigin(of: ViewDimensions(size: size), in: bounds, alignment: alignment)
}

/// Where a view with the given dimensions sits inside `bounds` for an
/// alignment: its guides meet the bounds' own. Explicit guides of the view
/// count, so a view that moves its leading guide is moved in a
/// leading-aligned frame.
@MainActor
internal func _alignedOrigin(of inner: ViewDimensions, in bounds: CGRect, alignment: Alignment) -> CGPoint {
    let outer = ViewDimensions(size: bounds.size)
    return CGPoint(x: bounds.minX + outer[alignment.horizontal] - inner[alignment.horizontal],
                   y: bounds.minY + outer[alignment.vertical] - inner[alignment.vertical])
}

/// The frame of `base` aligned in a box of `size` that offers it all its space.
@MainActor
internal func _alignedFrame(of base: any _LayoutItem, in size: CGSize, alignment: Alignment) -> CGRect {
    let dimensions = base.dimensions(in: ProposedViewSize(size))
    let origin = _alignedOrigin(of: dimensions, in: CGRect(origin: .zero, size: size), alignment: alignment)
    return CGRect(origin: origin, size: dimensions._size)
}

@MainActor
internal final class _FrameNode: _ModifierNode<_FrameModifier> {
    override var affectsLayout: Bool { true }
    override func layoutIsUnchanged(from previous: _FrameModifier) -> Bool { _isSameValue(previous, modifier) }

    private func inner(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: modifier.width ?? proposal.width, height: modifier.height ?? proposal.height)
    }

    override func size(of base: any _LayoutItem, for proposal: ProposedViewSize) -> CGSize {
        if let width = modifier.width, let height = modifier.height { return CGSize(width: width, height: height) }
        let size = base.sizeThatFits(inner(proposal))
        return CGSize(width: modifier.width ?? size.width, height: modifier.height ?? size.height)
    }

    override func frame(of base: any _LayoutItem, in size: CGSize) -> CGRect {
        _alignedFrame(of: base, in: size, alignment: modifier.alignment)
    }
}

extension _FrameModifier {
    @MainActor func _makeNode() -> _ViewNode { _FrameNode() }
}

@MainActor
internal final class _FlexFrameNode: _ModifierNode<_FlexFrameModifier> {
    override var affectsLayout: Bool { true }
    override func layoutIsUnchanged(from previous: _FlexFrameModifier) -> Bool { _isSameValue(previous, modifier) }

    /// One dimension of a flexible frame. The frame offers its content the
    /// proposal clamped to its limits, with its ideal standing in for a
    /// missing proposal. Its own length is the content's, pulled towards the
    /// offer: no smaller than the minimum and, when there is a maximum, as
    /// large as the offer allows up to it.
    private static func offered(_ proposal: CGFloat?, min: CGFloat?, ideal: CGFloat?, max: CGFloat?) -> CGFloat? {
        guard var value = proposal ?? ideal else { return nil }
        if let min, value < min { value = min }
        if let max, value > max { value = max }
        return value
    }

    private static func length(content: CGFloat, offered: CGFloat?, min: CGFloat?, max: CGFloat?) -> CGFloat {
        var result = content
        let target = offered ?? content
        if let min { result = Swift.max(min, Swift.min(target, result)) }
        if let max { result = Swift.min(max, Swift.max(target, result)) }
        return result
    }

    private func offer(_ proposal: ProposedViewSize) -> ProposedViewSize {
        let m = modifier
        return ProposedViewSize(
            width: Self.offered(proposal.width, min: m.minWidth, ideal: m.idealWidth, max: m.maxWidth),
            height: Self.offered(proposal.height, min: m.minHeight, ideal: m.idealHeight, max: m.maxHeight))
    }

    override func size(of base: any _LayoutItem, for proposal: ProposedViewSize) -> CGSize {
        let m = modifier
        let offer = offer(proposal)
        let content = base.sizeThatFits(offer)
        return CGSize(
            width: Self.length(content: content.width, offered: offer.width, min: m.minWidth, max: m.maxWidth),
            height: Self.length(content: content.height, offered: offer.height, min: m.minHeight, max: m.maxHeight))
    }

    override func frame(of base: any _LayoutItem, in size: CGSize) -> CGRect {
        _alignedFrame(of: base, in: size, alignment: modifier.alignment)
    }
}

extension _FlexFrameModifier {
    @MainActor func _makeNode() -> _ViewNode { _FlexFrameNode() }
}

@MainActor
internal final class _FixedSizeNode: _ModifierNode<_FixedSizeModifier> {
    override var affectsLayout: Bool { true }
    override func layoutIsUnchanged(from previous: _FixedSizeModifier) -> Bool { _isSameValue(previous, modifier) }

    override func size(of base: any _LayoutItem, for proposal: ProposedViewSize) -> CGSize {
        base.sizeThatFits(ProposedViewSize(width: modifier.horizontal ? nil : proposal.width,
                                           height: modifier.vertical ? nil : proposal.height))
    }
}

extension _FixedSizeModifier {
    @MainActor func _makeNode() -> _ViewNode { _FixedSizeNode() }
}

@MainActor
internal final class _OffsetNode: _ModifierNode<_OffsetModifier> {
    override var affectsLayout: Bool { true }
    // An offset moves its content when placed; sizes and guides are the content's.
    override func layoutIsUnchanged(from previous: _OffsetModifier) -> Bool { true }

    override func place(_ base: any _LayoutItem, at origin: CGPoint, size: CGSize) {
        base.place(at: CGPoint(x: origin.x + modifier.offset.width, y: origin.y + modifier.offset.height), size: size)
    }
}

extension _OffsetModifier {
    @MainActor func _makeNode() -> _ViewNode { _OffsetNode() }
}

// MARK: - Background and overlay

/// The node of `background` and `overlay` with a view. The layer takes the
/// size of the content and never affects it.
@MainActor
internal final class _LayerNode<Layer: View>: _WrapperNode {
    /// The node of the background or overlay view.
    private(set) var layer: _ViewNode?
    private var alignment = Alignment.center
    /// Whether the layer is drawn in front of the content, not behind it.
    private(set) var isOverlay = false

    override var affectsLayout: Bool { true }

    // View order: the content, then the layer, whichever of them is in front.
    override var children: [_ViewNode] {
        (content.map { [$0] } ?? []) + (layer.map { [$0] } ?? [])
    }

    // A background is drawn before the content, an overlay after it.
    override var drawingChildren: [_ViewNode] { isOverlay ? children : children.reversed() }

    override func update(_ view: any View) {
        guard let modified = view as? any _AnyModifiedContent,
              let modifier = modified._anyModifier as? _LayerModifier<Layer> else { return }
        // The layer takes the content's size; only where it is aligned is the node's own.
        keepsLayout = content != nil && modifier.alignment == alignment
        alignment = modifier.alignment
        isOverlay = modifier.position == .overlay
        content = reconcile(content, with: modified._anyContent, environment: environment)
        layer = reconcile(layer, with: modifier.layer, environment: environment)
    }

    override func place(_ base: any _LayoutItem, at origin: CGPoint, size: CGSize) {
        base.place(at: origin, size: size)
        // With several content items SwiftUI repeats the layer for each. This
        // node has one layer, so it follows whichever item is placed last.
        // The layer's guides meet the content's, explicit ones included.
        let outer = ViewDimensions(size: size, source: base)
        var items: [any _LayoutItem] = []
        layer?.appendItems(to: &items)
        for item in items {
            let inner = item.dimensions(in: ProposedViewSize(size))
            item.place(at: CGPoint(x: origin.x + outer[alignment.horizontal] - inner[alignment.horizontal],
                                   y: origin.y + outer[alignment.vertical] - inner[alignment.vertical]),
                       size: inner._size)
        }
    }
}

extension _LayerModifier {
    @MainActor func _makeNode() -> _ViewNode { _LayerNode<Layer>() }
}

// MARK: - Containers

/// What a container's `Layout` sees of one item. `Layout` is not isolated to
/// the main actor, but layout always runs on it.
internal final class _ItemProxy: _LayoutSubviewProxy {
    let item: any _LayoutItem
    /// While true, `place` notes in `trialFrame` where the layout would put
    /// the item and leaves the item alone. A container uses this to learn
    /// where its children would be at a size it has not been given.
    var isTrial = false
    var trialFrame: CGRect?

    init(_ item: any _LayoutItem) {
        self.item = item
        super.init()
    }

    override var priority: Double {
        MainActor.assumeIsolated { item.layoutPriority }
    }

    override var spacing: ViewSpacing {
        MainActor.assumeIsolated { item.spacing }
    }

    override func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        MainActor.assumeIsolated { item.sizeThatFits(proposal) }
    }

    override func dimensions(in proposal: ProposedViewSize) -> ViewDimensions {
        MainActor.assumeIsolated { item.dimensions(in: proposal) }
    }

    override func place(at position: CGPoint, anchor: UnitPoint, proposal: ProposedViewSize) {
        MainActor.assumeIsolated {
            let size = item.sizeThatFits(proposal)
            let origin = CGPoint(x: position.x - anchor.x * size.width, y: position.y - anchor.y * size.height)
            if isTrial {
                trialFrame = CGRect(origin: origin, size: size)
            } else {
                item.place(at: origin, size: size)
            }
        }
    }

    override func value<K: LayoutValueKey>(for key: K.Type) -> K.Value {
        MainActor.assumeIsolated {
            (item.layoutValue(for: ObjectIdentifier(key)) as? K.Value) ?? K.defaultValue
        }
    }
}

/// The node of a view that arranges its content with a `Layout`: the stacks,
/// grids, and any `Layout` an app writes.
@MainActor
internal final class _LayoutContainerNode<L: Layout>: _ViewNode {
    private let read: (any View) -> (layout: L, content: any View)?
    private var layout: L?
    private var content: _ViewNode?
    private var cache: L.Cache?
    private var proxies: [_ItemProxy] = []
    private var subviews = LayoutSubviews([], layoutDirection: .leftToRight)
    private var subviewsStamp = -1
    private var layoutDirection: LayoutDirection?
    private var guides = _GuideCache()
    private var trial: (stamp: Int, size: CGSize, frames: [CGRect?])?

    init(read: @escaping (any View) -> (layout: L, content: any View)?) {
        self.read = read
    }

    override var children: [_ViewNode] { content.map { [$0] } ?? [] }
    override var passesOnItsValue: Bool { true }

    // A container draws its items back to front by z-index.
    override var drawingChildren: [_ViewNode] { content.map { _drawingOrder(of: $0) } ?? [] }

    override func update(_ view: any View) {
        guard let (layout, contentView) = read(view) else { return }
        let previous = self.layout
        self.layout = layout
        content = reconcile(content, with: contentView, environment: environment)
        // The layout and the direction it is given are all of the container's own.
        keepsLayout = previous.map { _isSameValue($0, layout) } == true && layoutDirection == environment.layoutDirection
        layoutDirection = environment.layoutDirection
        guard !keepsLayout else { return }
        subviewsStamp = -1
        guides.reset()
        trial = nil
    }

    /// The items of the content. They are gathered again whenever the
    /// node's layout stamp changes, because a view deeper in the content can
    /// change how many there are without this node being updated.
    private func currentSubviews(for layout: L) -> LayoutSubviews {
        if subviewsStamp == layoutStamp { return subviews }
        subviewsStamp = layoutStamp
        var items: [any _LayoutItem] = []
        content?.appendItems(to: &items)
        let orientation = L.layoutProperties.stackOrientation
        for item in items { item.stackOrientation = orientation }
        proxies = items.map { _ItemProxy($0) }
        subviews = LayoutSubviews(proxies.map { LayoutSubview(_proxy: $0) },
                                  layoutDirection: environment.layoutDirection)
        if cache == nil {
            cache = layout.makeCache(subviews: subviews)
        } else {
            layout.updateCache(&cache!, subviews: subviews)
        }
        return subviews
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        guard let layout else { return .zero }
        let subviews = currentSubviews(for: layout)
        return layout.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache!)
    }

    override func place(at origin: CGPoint, size: CGSize) {
        super.place(at: origin, size: size)
        guard let layout else { return }
        let subviews = currentSubviews(for: layout)
        layout.placeSubviews(in: CGRect(origin: origin, size: size), proposal: ProposedViewSize(size),
                             subviews: subviews, cache: &cache!)
    }

    override var spacing: ViewSpacing {
        guard let layout else { return ViewSpacing() }
        let subviews = currentSubviews(for: layout)
        return layout.spacing(subviews: subviews, cache: &cache!)
    }

    /// Where the layout would put each item in a container of `size`, in the
    /// container's own coordinates, without placing anything. Nil for an
    /// item the layout does not place.
    private func trialFrames(_ layout: L, for size: CGSize) -> [CGRect?] {
        let stamp = layoutStamp
        if let trial, trial.stamp == stamp, trial.size == size { return trial.frames }
        let subviews = currentSubviews(for: layout)
        let proxies = proxies
        for proxy in proxies {
            proxy.isTrial = true
            proxy.trialFrame = nil
        }
        layout.placeSubviews(in: CGRect(origin: .zero, size: size), proposal: ProposedViewSize(size),
                             subviews: subviews, cache: &cache!)
        for proxy in proxies { proxy.isTrial = false }
        let frames = proxies.map(\.trialFrame)
        trial = (stamp, size, frames)
        return frames
    }

    /// A container's guide is where its layout says it is. A layout with no
    /// answer leaves it to the children: the guide is where those that set
    /// it explicitly put it, combined as the guide combines them (the
    /// topmost first baseline, the bottommost last baseline, the mean of
    /// anything else). That is how a stack of text has baselines.
    override func explicitGuide(_ key: _GuideKey, for size: CGSize) -> CGFloat? {
        guard let layout else { return nil }
        let stamp = layoutStamp
        if let known = guides.lookup(key, size: size, stamp: stamp) { return known }
        let subviews = currentSubviews(for: layout)
        let bounds = CGRect(origin: .zero, size: size)
        var value: CGFloat?
        switch key.axis {
        case .horizontal:
            value = layout.explicitAlignment(of: HorizontalAlignment(key.id), in: bounds, proposal: ProposedViewSize(size),
                                             subviews: subviews, cache: &cache!)
        case .vertical:
            value = layout.explicitAlignment(of: VerticalAlignment(key.id), in: bounds, proposal: ProposedViewSize(size),
                                             subviews: subviews, cache: &cache!)
        }
        if value == nil {
            let frames = trialFrames(layout, for: size)
            var values: [CGFloat] = []
            for (proxy, frame) in zip(proxies, frames) {
                guard let frame, let inner = proxy.item.explicitGuide(key, for: frame.size) else { continue }
                values.append(inner + (key.axis == .horizontal ? frame.minX : frame.minY))
            }
            value = key.combine(values)
        }
        guides.store(value, for: key, size: size, stamp: stamp)
        return value
    }

    override var debugName: String { "\(L.self)" }
}

extension HStack {
    @MainActor func _makeNode() -> _ViewNode {
        _LayoutContainerNode<HStackLayout> { view in
            guard let stack = view as? HStack<Content> else { return nil }
            return (HStackLayout(alignment: stack._alignment, spacing: stack._spacing), stack._content)
        }
    }
}

extension VStack {
    @MainActor func _makeNode() -> _ViewNode {
        _LayoutContainerNode<VStackLayout> { view in
            guard let stack = view as? VStack<Content> else { return nil }
            return (VStackLayout(alignment: stack._alignment, spacing: stack._spacing), stack._content)
        }
    }
}

extension ZStack {
    @MainActor func _makeNode() -> _ViewNode {
        _LayoutContainerNode<ZStackLayout> { view in
            guard let stack = view as? ZStack<Content> else { return nil }
            return (ZStackLayout(alignment: stack._alignment), stack._content)
        }
    }
}

extension _LayoutContainer {
    @MainActor func _makeNode() -> _ViewNode {
        _LayoutContainerNode<L> { view in
            guard let container = view as? _LayoutContainer<L, Content> else { return nil }
            return (container.layout, container.content)
        }
    }
}
