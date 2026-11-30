import Foundation

/// A stored property of a view that the framework updates before it evaluates
/// the view's body.
public protocol DynamicProperty {
    /// Called before the body of the view that owns the property is evaluated.
    mutating func update()
}

extension DynamicProperty {
    public mutating func update() {}
}

// MARK: - Storage

/// The storage behind one piece of view-owned state. The node that owns a
/// view keeps its storage alive from one update to the next.
internal final class _StateStorage<Value> {
    var value: Value
    /// Set by the runtime: called after the value changes, to schedule an update.
    var didChange: (() -> Void)?

    init(_ value: Value) { self.value = value }
}

/// The reference a state wrapper holds. A view value is constructed afresh on
/// every update, with a fresh box holding its initial value; the runtime
/// points the box at the storage its node already owns, so the wrapper itself
/// never has to be mutated.
internal final class _StateBox<Value> {
    var storage: _StateStorage<Value>

    init(_ initialValue: Value) { storage = _StateStorage(initialValue) }

    var value: Value {
        get { storage.value }
        set {
            storage.value = newValue
            storage.didChange?()
        }
    }
}

// MARK: - State

/// A value owned by a view. Changing it makes the view update.
@propertyWrapper
public struct State<Value>: DynamicProperty {
    internal let _box: _StateBox<Value>

    public init(wrappedValue value: Value) {
        _box = _StateBox(value)
    }

    public init(initialValue value: Value) {
        _box = _StateBox(value)
    }

    public var wrappedValue: Value {
        get { _box.value }
        nonmutating set { _box.value = newValue }
    }

    /// A binding to the state.
    public var projectedValue: Binding<Value> {
        let box = _box
        return Binding(get: { box.value }, set: { box.value = $0 })
    }
}

extension State where Value: ExpressibleByNilLiteral {
    /// A state that starts as nil.
    public init() {
        self.init(wrappedValue: nil)
    }
}

// MARK: - Binding

/// A way to read and write a value owned somewhere else.
@propertyWrapper @dynamicMemberLookup
public struct Binding<Value> {
    internal let _get: () -> Value
    internal let _set: (Value, Transaction) -> Void

    /// The transaction used when the binding's value is set.
    public var transaction: Transaction

    /// A binding from a getter and a setter.
    public init(get: @escaping () -> Value, set: @escaping (Value) -> Void) {
        _get = get
        _set = { value, _ in set(value) }
        transaction = Transaction()
    }

    /// A binding from a getter and a setter that receives the transaction.
    public init(get: @escaping () -> Value, set: @escaping (Value, Transaction) -> Void) {
        _get = get
        _set = set
        transaction = Transaction()
    }

    /// A binding to a value that cannot change.
    public static func constant(_ value: Value) -> Binding<Value> {
        Binding(get: { value }, set: { _ in })
    }

    public var wrappedValue: Value {
        get { _get() }
        nonmutating set { _set(newValue, transaction) }
    }

    public var projectedValue: Binding<Value> { self }

    /// A binding from the projection of another binding: lets a closure
    /// parameter be declared as `$name`.
    public init(projectedValue: Binding<Value>) {
        self = projectedValue
    }

    /// A binding to a property of the value.
    public subscript<Subject>(dynamicMember keyPath: WritableKeyPath<Value, Subject>) -> Binding<Subject> {
        let get = _get, set = _set
        var binding = Binding<Subject>(
            get: { get()[keyPath: keyPath] },
            set: { newValue, transaction in
                var value = get()
                value[keyPath: keyPath] = newValue
                set(value, transaction)
            }
        )
        binding.transaction = transaction
        return binding
    }

    /// Returns the binding with a transaction to use when its value is set.
    public func transaction(_ transaction: Transaction) -> Binding<Value> {
        var copy = self
        copy.transaction = transaction
        return copy
    }

    /// Returns the binding with an animation to apply when its value is set.
    public func animation(_ animation: Animation? = .default) -> Binding<Value> {
        var copy = self
        copy.transaction.animation = animation
        return copy
    }
}

extension Binding {
    /// A binding to an optional value, from a binding to a value.
    public init<V>(_ base: Binding<V>) where Value == V? {
        self.init(get: { base.wrappedValue }, set: { newValue, transaction in
            if let newValue { base.transaction(transaction).wrappedValue = newValue }
        })
    }

    /// A binding to a value, from a binding to an optional value; nil if the
    /// optional is nil now.
    public init?(_ base: Binding<Value?>) {
        guard base.wrappedValue != nil else { return nil }
        // The source may become nil later; keep answering with the last value.
        var last = base.wrappedValue!
        self.init(get: {
            if let current = base.wrappedValue { last = current }
            return last
        }, set: { newValue, transaction in
            base.transaction(transaction).wrappedValue = newValue
        })
    }
}

extension Binding: DynamicProperty {}

extension Binding: Identifiable where Value: Identifiable {
    public var id: Value.ID { wrappedValue.id }
}
