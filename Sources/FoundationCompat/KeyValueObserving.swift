// Key-value observing through Swift key paths.
//
// On macOS `observe(_:options:changeHandler:)` rides on the Objective-C
// runtime, which intercepts the setter of any `@objc dynamic` property.
// Windows has no such interception, so a change is seen only when the
// observed class announces it with `willChangeValue(for:)` and
// `didChangeValue(for:)`, as manual key-value observing does on macOS. The
// shim's own classes do that for the properties Mac code observes
// (DESIGN.md section 6.3).

/// What kind of change an observation reports.
public enum NSKeyValueChange: UInt, Sendable {
    case setting = 1
    case insertion = 2
    case removal = 3
    case replacement = 4
}

/// What an observation's handler is told about each change.
public struct NSKeyValueObservingOptions: OptionSet, Sendable {
    public let rawValue: UInt

    public init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    /// Include the value after the change.
    public static let new = NSKeyValueObservingOptions(rawValue: 0x01)
    /// Include the value before the change.
    public static let old = NSKeyValueObservingOptions(rawValue: 0x02)
    /// Call the handler once at registration, with the current value.
    public static let initial = NSKeyValueObservingOptions(rawValue: 0x04)
    /// Call the handler before each change as well as after it.
    public static let prior = NSKeyValueObservingOptions(rawValue: 0x08)
}

/// One change to an observed property.
public struct NSKeyValueObservedChange<Value> {
    public typealias Kind = NSKeyValueChange

    public let kind: Kind
    /// The value after the change, if the observation asked for `.new`.
    public let newValue: Value?
    /// The value before the change, if the observation asked for `.old`.
    public let oldValue: Value?
    /// The affected indexes, for changes to an ordered to-many relationship.
    public let indexes: IndexSet?
    /// Whether this is the notification sent before the change, under `.prior`.
    public let isPrior: Bool
}

/// The token returned by a key-value observation; observation stops when it
/// is invalidated or released.
public final class NSKeyValueObservation: NSObject, @unchecked Sendable {
    private let lock = NSLock()
    private var cancel: (() -> Void)?

    fileprivate init(cancel: @escaping () -> Void) {
        self.cancel = cancel
    }

    /// Stops the observation. Safe to call more than once.
    public func invalidate() {
        let action: (() -> Void)? = lock.withLock {
            defer { cancel = nil }
            return cancel
        }
        action?()
    }

    deinit {
        invalidate()
    }
}

/// The source of `observe`, `willChangeValue(for:)` and `didChangeValue(for:)`.
/// Every `NSObject` conforms.
public protocol _KeyValueCodingAndObserving {}

extension NSObject: _KeyValueCodingAndObserving {}

extension _KeyValueCodingAndObserving {
    /// Calls `changeHandler` whenever the property at `keyPath` changes,
    /// until the returned token is invalidated or released.
    public func observe<Value>(
        _ keyPath: KeyPath<Self, Value>, options: NSKeyValueObservingOptions = [],
        changeHandler: @escaping (Self, NSKeyValueObservedChange<Value>) -> Void
    ) -> NSKeyValueObservation {
        let object = self as AnyObject
        let observer = KeyValueObserver(key: KeyValueKey(keyPath), options: options) { [weak object] old, isPrior in
            guard let observed = object as? Self else { return }
            changeHandler(observed, NSKeyValueObservedChange(
                kind: .setting,
                newValue: options.contains(.new) && !isPrior ? observed[keyPath: keyPath] : nil,
                oldValue: options.contains(.old) ? old as? Value : nil,
                indexes: nil, isPrior: isPrior))
        }
        observer.readOld = { [weak object] in (object as? Self).map { $0[keyPath: keyPath] } }
        KeyValueRegistry.shared.add(observer, to: object)
        if options.contains(.initial) {
            changeHandler(self, NSKeyValueObservedChange(
                kind: .setting, newValue: options.contains(.new) ? self[keyPath: keyPath] : nil, oldValue: nil,
                indexes: nil, isPrior: false))
        }
        return NSKeyValueObservation { [weak object] in
            if let object { KeyValueRegistry.shared.remove(observer, from: object) }
        }
    }

    /// Announces that the property at `keyPath` is about to change.
    public func willChangeValue<Value>(for keyPath: KeyPath<Self, Value>) {
        KeyValueRegistry.shared.willChange(self as AnyObject, key: KeyValueKey(keyPath))
    }

    /// Announces that the property at `keyPath` has changed.
    public func didChangeValue<Value>(for keyPath: KeyPath<Self, Value>) {
        KeyValueRegistry.shared.didChange(self as AnyObject, key: KeyValueKey(keyPath))
    }
}

// MARK: Registry

/// Names a property independently of the class the key path was written
/// against, so that `\NSPanel.isVisible` and `\NSWindow.isVisible` match.
///
/// Two key paths of different root types never compare equal, even when they
/// reach the same inherited property. What they share is their description
/// after the root type, so that is compared when the key paths differ.
private struct KeyValueKey {
    let keyPath: AnyKeyPath
    let leaf: String

    init(_ keyPath: AnyKeyPath) {
        self.keyPath = keyPath
        let text = String(describing: keyPath)
        let root = "\\" + String(describing: type(of: keyPath).rootType)
        leaf = text.hasPrefix(root) ? String(text.dropFirst(root.count)) : text
    }

    func matches(_ other: KeyValueKey) -> Bool {
        keyPath == other.keyPath || leaf == other.leaf
    }
}

private final class KeyValueObserver {
    let key: KeyValueKey
    let options: NSKeyValueObservingOptions
    /// Delivers one notification, given the old value and whether it is the prior one.
    let notify: (Any?, Bool) -> Void
    var readOld: () -> Any? = { nil }
    /// Values captured by `willChange`, innermost last.
    var pending: [Any?] = []

    init(key: KeyValueKey, options: NSKeyValueObservingOptions, notify: @escaping (Any?, Bool) -> Void) {
        self.key = key
        self.options = options
        self.notify = notify
    }
}

private final class KeyValueRegistry: @unchecked Sendable {
    static let shared = KeyValueRegistry()

    private struct Entry {
        weak var object: AnyObject?
        var observers: [KeyValueObserver]
    }

    private let lock = NSRecursiveLock()
    private var entries: [ObjectIdentifier: Entry] = [:]

    func add(_ observer: KeyValueObserver, to object: AnyObject) {
        lock.withLock {
            // An identifier can be reused once its object is gone; drop what is stale.
            entries = entries.filter { $0.value.object != nil }
            entries[ObjectIdentifier(object), default: Entry(object: object, observers: [])].observers.append(observer)
        }
    }

    func remove(_ observer: KeyValueObserver, from object: AnyObject) {
        lock.withLock {
            let id = ObjectIdentifier(object)
            entries[id]?.observers.removeAll { $0 === observer }
            if entries[id]?.observers.isEmpty == true { entries[id] = nil }
        }
    }

    private func observers(of object: AnyObject, key: KeyValueKey) -> [KeyValueObserver] {
        lock.withLock {
            guard let entry = entries[ObjectIdentifier(object)], entry.object === object else { return [] }
            return entry.observers.filter { $0.key.matches(key) }
        }
    }

    func willChange(_ object: AnyObject, key: KeyValueKey) {
        for observer in observers(of: object, key: key) {
            let old = observer.options.contains(.old) ? observer.readOld() : nil
            lock.withLock { observer.pending.append(old) }
            if observer.options.contains(.prior) { observer.notify(old, true) }
        }
    }

    func didChange(_ object: AnyObject, key: KeyValueKey) {
        for observer in observers(of: object, key: key) {
            let old: Any? = lock.withLock { observer.pending.popLast() ?? nil }
            observer.notify(old, false)
        }
    }
}
