import Foundation
import Observation
import WSUCombine

// MARK: - FocusState

/// A property that tracks, and can move, keyboard focus among the views bound
/// to it with `focused(_:)` or `focused(_:equals:)`. The runtime moves focus
/// when the value changes and writes the value when focus moves.
@propertyWrapper
public struct FocusState<Value: Hashable>: DynamicProperty {
    /// A binding to focus state, passed to `focused(_:)` and `focused(_:equals:)`.
    @propertyWrapper
    public struct Binding {
        internal let _box: _StateBox<Value>

        public var wrappedValue: Value {
            get { _box.value }
            nonmutating set { _box.value = newValue }
        }

        public var projectedValue: FocusState<Value>.Binding { self }
    }

    internal let _box: _StateBox<Value>

    public var wrappedValue: Value {
        get { _box.value }
        nonmutating set { _box.value = newValue }
    }

    public var projectedValue: FocusState<Value>.Binding { Binding(_box: _box) }

    /// Focus state that is true while the bound view has focus.
    public init() where Value == Bool {
        _box = _StateBox(false)
    }

    /// Focus state that holds the value of whichever bound view has focus.
    public init<T>() where Value == T?, T: Hashable {
        _box = _StateBox(nil)
    }
}

internal struct _FocusedModifier<Value: Hashable>: _PrimitiveModifier {
    var binding: FocusState<Value>.Binding
    /// The value the binding has while this view is focused.
    var value: Value
}

nonisolated extension View {
    /// Binds the view's focus to a value of focus state: the view is focused
    /// while the state equals `value`.
    public func focused<Value: Hashable>(_ binding: FocusState<Value>.Binding, equals value: Value) -> some View {
        modifier(_FocusedModifier(binding: binding, value: value))
    }

    /// Binds the view's focus to Boolean focus state.
    public func focused(_ condition: FocusState<Bool>.Binding) -> some View {
        modifier(_FocusedModifier(binding: condition, value: true))
    }
}

// MARK: - Focused values

/// A key for a value published by the focused view or scene.
public protocol FocusedValueKey {
    associatedtype Value
}

/// The values published by the focused view and its ancestors.
public struct FocusedValues {
    internal var _values: [ObjectIdentifier: Any] = [:]
    internal var _objects: [ObjectIdentifier: AnyObject] = [:]

    internal init() {}

    /// The value for a key, or nil if the focused view publishes none.
    public subscript<Key: FocusedValueKey>(key: Key.Type) -> Key.Value? {
        get { _values[ObjectIdentifier(key)] as? Key.Value }
        set { _values[ObjectIdentifier(key)] = newValue }
    }
}

/// Where a focused-value property finds the focused values of its scene. The
/// runtime fills it in before evaluating the body of the view that owns it.
internal final class _FocusedValuesBox {
    var values = FocusedValues()
}

/// A property that reads a value published by the focused view or scene.
@propertyWrapper
public struct FocusedValue<Value>: DynamicProperty {
    internal let _readValue: (FocusedValues) -> Value?
    internal let _box = _FocusedValuesBox()

    /// Reads the focused value at a key path.
    public init(_ keyPath: KeyPath<FocusedValues, Value?>) {
        _readValue = { $0[keyPath: keyPath] }
    }

    /// The value, or nil when nothing in focus publishes it.
    public var wrappedValue: Value? { _readValue(_box.values) }
}

extension FocusedValue {
    /// Reads an observable object published with `focusedValue(_:)`.
    public init(_ objectType: Value.Type) where Value: AnyObject, Value: Observable {
        _readValue = { $0._objects[ObjectIdentifier(objectType)] as? Value }
    }
}

/// A property that reads and writes through a binding published by the
/// focused view or scene.
@propertyWrapper
public struct FocusedBinding<Value>: DynamicProperty {
    internal let _keyPath: KeyPath<FocusedValues, Binding<Value>?>
    internal let _box = _FocusedValuesBox()

    public init(_ keyPath: KeyPath<FocusedValues, Binding<Value>?>) {
        _keyPath = keyPath
    }

    public var wrappedValue: Value? {
        get { _box.values[keyPath: _keyPath]?.wrappedValue }
        nonmutating set {
            if let newValue, let binding = _box.values[keyPath: _keyPath] { binding.wrappedValue = newValue }
        }
    }

    public var projectedValue: Binding<Value?> {
        Binding(get: { self.wrappedValue }, set: { self.wrappedValue = $0 })
    }
}

/// A property that reads an observable object published by the focused view
/// or scene, and makes its view update when the object changes.
@propertyWrapper
public struct FocusedObject<ObjectType: ObservableObject>: DynamicProperty {
    /// Makes bindings to the properties of the focused object.
    @MainActor @preconcurrency @dynamicMemberLookup
    public struct Wrapper {
        internal let _root: ObjectType

        public subscript<T>(dynamicMember keyPath: ReferenceWritableKeyPath<ObjectType, T>) -> Binding<T> {
            let root = _root
            return Binding(get: { root[keyPath: keyPath] }, set: { root[keyPath: keyPath] = $0 })
        }
    }

    internal let _box = _FocusedValuesBox()

    public init() {}

    /// The object, or nil when nothing in focus publishes one of this type.
    @MainActor @preconcurrency
    public var wrappedValue: ObjectType? {
        _box.values._objects[ObjectIdentifier(ObjectType.self)] as? ObjectType
    }

    @MainActor @preconcurrency
    public var projectedValue: Wrapper? {
        wrappedValue.map { Wrapper(_root: $0) }
    }
}

/// Publishes a change to the focused values while the view, or its scene, has focus.
internal struct _FocusedValueModifier: _PrimitiveModifier {
    enum Scope { case view, scene }
    var scope: Scope
    var write: (inout FocusedValues) -> Void
}

nonisolated extension View {
    /// Publishes a value while the view or one of its descendants has focus.
    public func focusedValue<Value>(_ keyPath: WritableKeyPath<FocusedValues, Value?>, _ value: Value) -> some View {
        modifier(_FocusedValueModifier(scope: .view) { $0[keyPath: keyPath] = value })
    }

    /// Publishes a value, or withdraws it if nil, while the view has focus.
    public func focusedValue<Value>(_ keyPath: WritableKeyPath<FocusedValues, Value?>, _ value: Value?) -> some View {
        modifier(_FocusedValueModifier(scope: .view) { $0[keyPath: keyPath] = value })
    }

    /// Publishes an observable object while the view has focus.
    public func focusedValue<T: AnyObject & Observable>(_ object: T?) -> some View {
        modifier(_FocusedValueModifier(scope: .view) { $0._objects[ObjectIdentifier(T.self)] = object })
    }

    /// Publishes a value while the scene that contains the view has focus.
    public func focusedSceneValue<T>(_ keyPath: WritableKeyPath<FocusedValues, T?>, _ value: T) -> some View {
        modifier(_FocusedValueModifier(scope: .scene) { $0[keyPath: keyPath] = value })
    }

    /// Publishes a value, or withdraws it if nil, while the view's scene has focus.
    public func focusedSceneValue<T>(_ keyPath: WritableKeyPath<FocusedValues, T?>, _ value: T?) -> some View {
        modifier(_FocusedValueModifier(scope: .scene) { $0[keyPath: keyPath] = value })
    }

    /// Publishes an observable object while the view's scene has focus.
    public func focusedSceneValue<T: AnyObject & Observable>(_ object: T?) -> some View {
        modifier(_FocusedValueModifier(scope: .scene) { $0._objects[ObjectIdentifier(T.self)] = object })
    }

    /// Publishes an observable object while the view has focus.
    public func focusedObject<T: ObservableObject>(_ object: T) -> some View {
        modifier(_FocusedValueModifier(scope: .view) { $0._objects[ObjectIdentifier(T.self)] = object })
    }

    /// Publishes an observable object, or withdraws it if nil, while the view has focus.
    public func focusedObject<T: ObservableObject>(_ object: T?) -> some View {
        modifier(_FocusedValueModifier(scope: .view) { $0._objects[ObjectIdentifier(T.self)] = object })
    }

    /// Publishes an observable object while the view's scene has focus.
    public func focusedSceneObject<T: ObservableObject>(_ object: T) -> some View {
        modifier(_FocusedValueModifier(scope: .scene) { $0._objects[ObjectIdentifier(T.self)] = object })
    }

    /// Publishes an observable object, or withdraws it if nil, while the view's scene has focus.
    public func focusedSceneObject<T: ObservableObject>(_ object: T?) -> some View {
        modifier(_FocusedValueModifier(scope: .scene) { $0._objects[ObjectIdentifier(T.self)] = object })
    }
}
