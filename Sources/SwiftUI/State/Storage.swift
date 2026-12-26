import Foundation
import FoundationCompat

// MARK: - AppStorage

/// A property backed by a key in `UserDefaults`. Changing the stored value
/// makes the view update.
@propertyWrapper
public struct AppStorage<Value>: DynamicProperty {
    internal let _key: String
    /// The store given to the initializer, or nil for the default store.
    internal let _store: UserDefaults?
    internal let _readValue: (UserDefaults) -> Value
    internal let _writeValue: (UserDefaults, Value) -> Void
    /// The store set with `defaultAppStorage(_:)` above the view, which the
    /// runtime fills in before the view's body runs.
    internal let _environmentStore = _AppStorageStoreBox()

    internal init(
        key: String, store: UserDefaults?,
        read: @escaping (UserDefaults) -> Value, write: @escaping (UserDefaults, Value) -> Void
    ) {
        _key = key
        _store = store
        _readValue = read
        _writeValue = write
    }

    internal var _defaults: UserDefaults { _store ?? _environmentStore.store ?? _wsuStandardDefaults }

    public var wrappedValue: Value {
        get { _readValue(_defaults) }
        nonmutating set {
            let defaults = _defaults
            _writeValue(defaults, newValue)
            // Windows Foundation does not announce the change: tell the
            // views showing the key. Saving it is the store's own work
            // (FoundationCompat/UserDefaultsPersistence.swift).
            _AppStorageWatch.didWrite(key: _key)
        }
    }

    public var projectedValue: Binding<Value> {
        Binding(get: { self.wrappedValue }, set: { self.wrappedValue = $0 })
    }
}

extension AppStorage {
    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Bool {
        self.init(key: key, store: store,
                  read: { $0.object(forKey: key) == nil ? wrappedValue : $0.bool(forKey: key) },
                  write: { $0.set($1, forKey: key) })
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Int {
        self.init(key: key, store: store,
                  read: { $0.object(forKey: key) == nil ? wrappedValue : $0.integer(forKey: key) },
                  write: { $0.set($1, forKey: key) })
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Double {
        self.init(key: key, store: store,
                  read: { $0.object(forKey: key) == nil ? wrappedValue : $0.double(forKey: key) },
                  write: { $0.set($1, forKey: key) })
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == String {
        self.init(key: key, store: store,
                  read: { $0.string(forKey: key) ?? wrappedValue },
                  write: { $0.set($1, forKey: key) })
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == URL {
        self.init(key: key, store: store,
                  read: { $0.url(forKey: key) ?? wrappedValue },
                  write: { $0.set($1, forKey: key) })
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Data {
        self.init(key: key, store: store,
                  read: { $0.data(forKey: key) ?? wrappedValue },
                  write: { $0.set($1, forKey: key) })
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil)
    where Value: RawRepresentable, Value.RawValue == Int {
        self.init(key: key, store: store,
                  read: { ($0.object(forKey: key) as? Int).flatMap(Value.init(rawValue:)) ?? wrappedValue },
                  write: { $0.set($1.rawValue, forKey: key) })
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil)
    where Value: RawRepresentable, Value.RawValue == String {
        self.init(key: key, store: store,
                  read: { $0.string(forKey: key).flatMap(Value.init(rawValue:)) ?? wrappedValue },
                  write: { $0.set($1.rawValue, forKey: key) })
    }
}

extension AppStorage where Value: ExpressibleByNilLiteral {
    /// Writes an optional: nil removes the key.
    private static func write<T>(_ key: String) -> (UserDefaults, T?) -> Void {
        { defaults, value in
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
    }

    public init(_ key: String, store: UserDefaults? = nil) where Value == Bool? {
        self.init(key: key, store: store, read: { $0.object(forKey: key) as? Bool }, write: Self.write(key))
    }

    public init(_ key: String, store: UserDefaults? = nil) where Value == Int? {
        self.init(key: key, store: store, read: { $0.object(forKey: key) as? Int }, write: Self.write(key))
    }

    public init(_ key: String, store: UserDefaults? = nil) where Value == Double? {
        self.init(key: key, store: store, read: { $0.object(forKey: key) as? Double }, write: Self.write(key))
    }

    public init(_ key: String, store: UserDefaults? = nil) where Value == String? {
        self.init(key: key, store: store, read: { $0.string(forKey: key) }, write: Self.write(key))
    }

    public init(_ key: String, store: UserDefaults? = nil) where Value == URL? {
        self.init(key: key, store: store, read: { $0.url(forKey: key) }, write: { defaults, value in
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        })
    }

    public init(_ key: String, store: UserDefaults? = nil) where Value == Data? {
        self.init(key: key, store: store, read: { $0.data(forKey: key) }, write: Self.write(key))
    }
}

extension AppStorage {
    public init<R>(_ key: String, store: UserDefaults? = nil)
    where Value == R?, R: RawRepresentable, R.RawValue == String {
        self.init(key: key, store: store,
                  read: { $0.string(forKey: key).flatMap(R.init(rawValue:)) },
                  write: { defaults, value in
                      if let value { defaults.set(value.rawValue, forKey: key) } else { defaults.removeObject(forKey: key) }
                  })
    }

    public init<R>(_ key: String, store: UserDefaults? = nil)
    where Value == R?, R: RawRepresentable, R.RawValue == Int {
        self.init(key: key, store: store,
                  read: { ($0.object(forKey: key) as? Int).flatMap(R.init(rawValue:)) },
                  write: { defaults, value in
                      if let value { defaults.set(value.rawValue, forKey: key) } else { defaults.removeObject(forKey: key) }
                  })
    }
}

nonisolated extension View {
    /// Sets the store that `@AppStorage` properties in the view use by default.
    public func defaultAppStorage(_ store: UserDefaults) -> some View {
        modifier(_DefaultAppStorageModifier(store: store))
    }
}

internal struct _DefaultAppStorageModifier: _PrimitiveModifier {
    var store: UserDefaults
}

/// Where an `AppStorage` finds the default store of the view that owns it.
internal final class _AppStorageStoreBox {
    var store: UserDefaults?
}

// MARK: - SceneStorage

/// A property the system saves and restores with the scene it belongs to.
/// The box holds the value for the life of the view; the runtime points it at
/// the scene's restorable storage under `key`.
@propertyWrapper
public struct SceneStorage<Value>: DynamicProperty {
    internal let _key: String
    internal let _box: _StateBox<Value>

    internal init(key: String, initialValue: Value) {
        _key = key
        _box = _StateBox(initialValue)
    }

    public var wrappedValue: Value {
        get { _box.value }
        nonmutating set { _box.value = newValue }
    }

    public var projectedValue: Binding<Value> {
        let box = _box
        return Binding(get: { box.value }, set: { box.value = $0 })
    }
}

extension SceneStorage {
    public init(wrappedValue: Value, _ key: String) where Value == Bool {
        self.init(key: key, initialValue: wrappedValue)
    }

    public init(wrappedValue: Value, _ key: String) where Value == Int {
        self.init(key: key, initialValue: wrappedValue)
    }

    public init(wrappedValue: Value, _ key: String) where Value == Double {
        self.init(key: key, initialValue: wrappedValue)
    }

    public init(wrappedValue: Value, _ key: String) where Value == String {
        self.init(key: key, initialValue: wrappedValue)
    }

    public init(wrappedValue: Value, _ key: String) where Value == URL {
        self.init(key: key, initialValue: wrappedValue)
    }

    public init(wrappedValue: Value, _ key: String) where Value == Data {
        self.init(key: key, initialValue: wrappedValue)
    }

    public init(wrappedValue: Value, _ key: String) where Value: RawRepresentable, Value.RawValue == Int {
        self.init(key: key, initialValue: wrappedValue)
    }

    public init(wrappedValue: Value, _ key: String) where Value: RawRepresentable, Value.RawValue == String {
        self.init(key: key, initialValue: wrappedValue)
    }
}

extension SceneStorage where Value: ExpressibleByNilLiteral {
    public init(_ key: String) where Value == Bool? { self.init(key: key, initialValue: nil) }
    public init(_ key: String) where Value == Int? { self.init(key: key, initialValue: nil) }
    public init(_ key: String) where Value == Double? { self.init(key: key, initialValue: nil) }
    public init(_ key: String) where Value == String? { self.init(key: key, initialValue: nil) }
    public init(_ key: String) where Value == URL? { self.init(key: key, initialValue: nil) }
    public init(_ key: String) where Value == Data? { self.init(key: key, initialValue: nil) }
}
