import Foundation
import Observation
import WSUCombine

// MARK: - ObservedObject

/// A property that makes its view update when an observable object changes.
/// The view does not own the object.
@propertyWrapper
public struct ObservedObject<ObjectType: ObservableObject>: DynamicProperty {
    /// Makes bindings to the properties of an observable object.
    @MainActor @preconcurrency @dynamicMemberLookup
    public struct Wrapper {
        internal let _root: ObjectType

        /// A binding to a property of the object.
        public subscript<Subject>(
            dynamicMember keyPath: ReferenceWritableKeyPath<ObjectType, Subject>
        ) -> Binding<Subject> {
            let root = _root
            return Binding(get: { root[keyPath: keyPath] }, set: { root[keyPath: keyPath] = $0 })
        }
    }

    /// The observed object. Settable, so that an initializer can assign the
    /// property directly.
    @MainActor @preconcurrency
    public var wrappedValue: ObjectType

    @MainActor @preconcurrency
    public init(initialValue: ObjectType) {
        wrappedValue = initialValue
    }

    @MainActor @preconcurrency
    public init(wrappedValue: ObjectType) {
        self.wrappedValue = wrappedValue
    }

    @MainActor @preconcurrency
    public var projectedValue: Wrapper { Wrapper(_root: wrappedValue) }
}

// MARK: - StateObject

/// The storage of a `StateObject`: the object, once it has been made.
internal final class _StateObjectStorage<ObjectType> {
    var object: ObjectType?
}

/// The reference a `StateObject` holds. The runtime points it at the storage
/// its node already owns, so the object is made once for the life of the view.
internal final class _StateObjectBox<ObjectType> {
    var storage = _StateObjectStorage<ObjectType>()
    let make: () -> ObjectType

    init(_ make: @escaping () -> ObjectType) { self.make = make }

    var object: ObjectType {
        if let existing = storage.object { return existing }
        let made = make()
        storage.object = made
        return made
    }
}

/// A property that makes an observable object once for the life of its view,
/// and makes the view update when the object changes.
@propertyWrapper
public struct StateObject<ObjectType: ObservableObject>: DynamicProperty {
    internal let _box: _StateObjectBox<ObjectType>

    /// The closure runs once, when the view first appears.
    public init(wrappedValue thunk: @autoclosure @escaping () -> ObjectType) {
        _box = _StateObjectBox(thunk)
    }

    @MainActor @preconcurrency
    public var wrappedValue: ObjectType { _box.object }

    @MainActor @preconcurrency
    public var projectedValue: ObservedObject<ObjectType>.Wrapper {
        ObservedObject<ObjectType>.Wrapper(_root: _box.object)
    }
}

// MARK: - EnvironmentObject

/// A property that reads an observable object supplied by an ancestor with
/// `environmentObject(_:)`, and makes its view update when the object changes.
@propertyWrapper
public struct EnvironmentObject<ObjectType: ObservableObject>: DynamicProperty {
    /// Makes bindings to the properties of the environment object.
    @MainActor @preconcurrency @dynamicMemberLookup
    public struct Wrapper {
        internal let _root: ObjectType

        public subscript<Subject>(
            dynamicMember keyPath: ReferenceWritableKeyPath<ObjectType, Subject>
        ) -> Binding<Subject> {
            let root = _root
            return Binding(get: { root[keyPath: keyPath] }, set: { root[keyPath: keyPath] = $0 })
        }
    }

    internal let _box = _EnvironmentBox()

    public init() {}

    /// The object. Traps if no ancestor supplied one.
    @MainActor @preconcurrency
    public var wrappedValue: ObjectType {
        guard let object = _box.values?._objects[ObjectIdentifier(ObjectType.self)] as? ObjectType else {
            fatalError("No ObservableObject of type \(ObjectType.self) found. A View.environmentObject(_:) for \(ObjectType.self) may be missing as an ancestor of this view.")
        }
        return object
    }

    @MainActor @preconcurrency
    public var projectedValue: Wrapper { Wrapper(_root: wrappedValue) }
}

// MARK: - Bindable

/// A property that makes bindings to the properties of an `@Observable` object.
@propertyWrapper @dynamicMemberLookup
public struct Bindable<Value> {
    private var _value: Value

    public var wrappedValue: Value {
        get { _value }
        set { _value = newValue }
    }

    public var projectedValue: Bindable<Value> { self }

    /// Declared here so that a `@Bindable` property takes part in its type's
    /// memberwise initializer; the usable initializer is the constrained one.
    @available(*, unavailable, message: "The wrapped value must be an object that conforms to Observable")
    public init(wrappedValue: Value) {
        fatalError("Bindable requires an Observable object")
    }
}

extension Bindable where Value: AnyObject {
    /// A binding to a property of the object.
    public subscript<Subject>(
        dynamicMember keyPath: ReferenceWritableKeyPath<Value, Subject>
    ) -> Binding<Subject> {
        let object = wrappedValue
        return Binding(get: { object[keyPath: keyPath] }, set: { object[keyPath: keyPath] = $0 })
    }
}

extension Bindable where Value: AnyObject, Value: Observable {
    public init(wrappedValue: Value) {
        _value = wrappedValue
    }

    public init(_ wrappedValue: Value) {
        _value = wrappedValue
    }

    public init(projectedValue: Bindable<Value>) {
        self = projectedValue
    }
}

extension Bindable: Identifiable where Value: Identifiable {
    public var id: Value.ID { wrappedValue.id }
}

extension Bindable: Sendable where Value: Sendable {}
