import Foundation

// Nodes that send values up the tree and react to them: `preference`,
// `transformPreference`, `onPreferenceChange`, `onGeometryChange`, and the
// values a view publishes for its window, `preferredColorScheme` and
// `navigationTitle`.

/// Whether two preference keys are the same type.
private func _isKey<A: PreferenceKey, B: PreferenceKey>(_ a: A.Type, _ b: B.Type) -> Bool {
    ObjectIdentifier(a) == ObjectIdentifier(b)
}

// MARK: - Writing and transforming

/// The node of `preference(key:value:)`.
///
/// The view's value for the key is the modifier's value: what the content
/// set for the same key is replaced, not combined. That is how SwiftUI's
/// preference-writing modifier behaves (`transformPreference` is the way to
/// combine); Apple's documentation does not state it. The value is folded
/// into the values of the views before it with the key's `reduce`.
@MainActor
internal final class _PreferenceWritingNode<K: PreferenceKey>: _ModifierNode<_PreferenceWritingModifier<K>> {
    override func reducePreference<Key: PreferenceKey>(_ key: Key.Type, into value: inout Key.Value) {
        guard _isKey(key, K.self), let own = modifier.value as? Key.Value else {
            super.reducePreference(key, into: &value)
            return
        }
        Key.reduce(value: &value) { own }
    }
}

extension _PreferenceWritingModifier {
    @MainActor func _makeNode() -> _ViewNode { _PreferenceWritingNode<K>() }
}

/// The node of `transformPreference(_:_:)`: the content's value for the key,
/// gathered from the key's default, is passed through the closure before it
/// joins the values of the views before it.
@MainActor
internal final class _PreferenceTransformNode<K: PreferenceKey>: _ModifierNode<_PreferenceTransformModifier<K>> {
    override func reducePreference<Key: PreferenceKey>(_ key: Key.Type, into value: inout Key.Value) {
        guard _isKey(key, K.self) else {
            super.reducePreference(key, into: &value)
            return
        }
        var inner = Key.defaultValue
        super.reducePreference(key, into: &inner)
        guard var own = inner as? K.Value else { return }
        modifier.transform(&own)
        if let transformed = own as? Key.Value {
            Key.reduce(value: &value) { transformed }
        }
    }
}

extension _PreferenceTransformModifier {
    @MainActor func _makeNode() -> _ViewNode { _PreferenceTransformNode<K>() }
}

// MARK: - Reacting

/// The node of `onPreferenceChange(_:perform:)`.
///
/// After each update of the tree the node gathers the key's value from its
/// content and calls the action if it differs from the last value it saw.
/// The preference still travels on to the node's ancestors.
///
/// The first value it compares against is the key's default, so the action
/// runs when the view appears only if the content sets something other than
/// the default. Apple does not document whether the action runs for the
/// initial value; this is an assumption.
@MainActor
internal final class _PreferenceActionNode<K: PreferenceKey>: _ModifierNode<_PreferenceActionModifier<K>>
where K.Value: Equatable {
    private var lastSeen = K.defaultValue

    override func didMount() {
        host?.observeUpdates(self)
    }

    override func treeDidUpdate() {
        let value = preference(K.self)
        guard value != lastSeen else { return }
        lastSeen = value
        modifier.action(value)
    }
}

extension _PreferenceActionModifier {
    @MainActor func _makeNode() -> _ViewNode { _PreferenceActionNode<K>() }
}

/// The node of `onGeometryChange(for:of:action:)`.
///
/// The node records where its content is placed, as its own frame, and after
/// each layout computes the value from a `GeometryProxy` of that frame. If
/// the value differs from the last one, the action runs with the old and new
/// values. It also runs after the first layout, with the first value as both
/// old and new: SwiftUI reports the initial geometry, which is what apps use
/// this modifier for, but Apple does not say what `oldValue` is then.
///
/// When the content is a group of several views, the frame is the union of
/// theirs; SwiftUI would report each view separately.
@MainActor
internal final class _GeometryActionNode<Value: Equatable>: _ModifierNode<_GeometryActionModifier<Value>> {
    private enum Reported {
        case nothing
        case value(Value)
    }

    private var reported = Reported.nothing
    private var placedPass = -1
    private var placedFrame: CGRect?

    override var affectsLayout: Bool { true }
    // It reports where its content is placed; sizes and guides are the content's.
    override func layoutIsUnchanged(from previous: _GeometryActionModifier<Value>) -> Bool { true }

    override func place(_ base: any _LayoutItem, at origin: CGPoint, size: CGSize) {
        base.place(at: origin, size: size)
        let rect = CGRect(origin: origin, size: size)
        let pass = host?.layoutPass ?? 0
        let frame = placedPass == pass ? (placedFrame?.union(rect) ?? rect) : rect
        placedPass = pass
        placedFrame = frame
        // The node's own frame is its content's, so that a proxy built on
        // the node answers for the content.
        place(at: frame.origin, size: frame.size)
    }

    override func didMount() {
        host?.observeLayout(self)
    }

    override func treeDidLayout() {
        guard placedFrame != nil else { return }
        let value = modifier.transform(GeometryProxy(size: frame.size, node: self))
        switch reported {
        case .nothing:
            reported = .value(value)
            modifier.action(value, value)
        case .value(let old):
            guard old != value else { return }
            reported = .value(value)
            modifier.action(old, value)
        }
    }
}

extension _GeometryActionModifier {
    @MainActor func _makeNode() -> _ViewNode { _GeometryActionNode<Value>() }
}

// MARK: - Values for the window

/// The colour scheme a view asks its window to use, published with
/// `preferredColorScheme(_:)`. Among siblings, the first that states a
/// scheme wins.
internal struct _PreferredColorSchemeKey: PreferenceKey {
    static var defaultValue: ColorScheme? { nil }

    static func reduce(value: inout ColorScheme?, nextValue: () -> ColorScheme?) {
        if value == nil { value = nextValue() }
    }
}

/// The title a view gives its window, published with `navigationTitle(_:)`.
/// Among siblings, the first that sets a title wins.
internal struct _NavigationTitleKey: PreferenceKey {
    static var defaultValue: Text? { nil }

    static func reduce(value: inout Text?, nextValue: () -> Text?) {
        if value == nil { value = nextValue() }
    }
}

/// The node of `preferredColorScheme(_:)`. Like any preference written by a
/// modifier, its value replaces one set inside it; nil states no preference
/// and lets the content's through. SwiftUI documents neither; both are
/// assumptions.
@MainActor
internal final class _PreferredColorSchemeNode: _ModifierNode<_PreferredColorSchemeModifier> {
    override func reducePreference<Key: PreferenceKey>(_ key: Key.Type, into value: inout Key.Value) {
        guard _isKey(key, _PreferredColorSchemeKey.self), let own = modifier.colorScheme as? Key.Value,
              modifier.colorScheme != nil else {
            super.reducePreference(key, into: &value)
            return
        }
        Key.reduce(value: &value) { own }
    }
}

extension _PreferredColorSchemeModifier {
    @MainActor func _makeNode() -> _ViewNode { _PreferredColorSchemeNode() }
}

/// The node of `navigationTitle(_:)`. Its title replaces one set inside it,
/// as a written preference does; an assumption, since Apple does not say
/// which of two nested titles a window shows.
@MainActor
internal final class _NavigationTitleNode: _ModifierNode<_NavigationTitleModifier> {
    override func reducePreference<Key: PreferenceKey>(_ key: Key.Type, into value: inout Key.Value) {
        guard _isKey(key, _NavigationTitleKey.self), let own = Optional(modifier.title) as? Key.Value else {
            super.reducePreference(key, into: &value)
            return
        }
        Key.reduce(value: &value) { own }
    }
}

extension _NavigationTitleModifier {
    @MainActor func _makeNode() -> _ViewNode { _NavigationTitleNode() }
}

extension _ViewHost {
    /// The colour scheme the content asks its window to use, or nil for the
    /// system's. The window layer reads this after each pass.
    var preferredColorScheme: ColorScheme? { root.preference(_PreferredColorSchemeKey.self) }

    /// The title the content gives its window, or nil. The window layer
    /// reads this after each pass.
    var navigationTitle: Text? { root.preference(_NavigationTitleKey.self) }
}
