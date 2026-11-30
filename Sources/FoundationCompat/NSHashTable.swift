/// Describes how a pointer collection holds and compares its elements.
open class NSPointerFunctions: NSObject {
    /// Memory and personality options for `NSHashTable` and `NSMapTable`.
    public struct Options: OptionSet, Sendable {
        public let rawValue: UInt

        public init(rawValue: UInt) {
            self.rawValue = rawValue
        }

        /// Hold elements strongly. This is the default.
        public static let strongMemory = Options([])
        /// Hold elements weakly; an element disappears when it is deallocated.
        public static let weakMemory = Options(rawValue: 5 << 0)
        /// Compare elements with `isEqual` and `hash`. This is the default.
        public static let objectPersonality = Options([])
        /// Compare elements by identity.
        public static let objectPointerPersonality = Options(rawValue: 2 << 8)

        var isWeak: Bool { rawValue & 0xFF == Options.weakMemory.rawValue }
        var comparesIdentity: Bool { rawValue & 0xFF00 == Options.objectPointerPersonality.rawValue }
    }

    public let options: Options

    public init(options: Options = []) {
        self.options = options
    }
}

/// A slot that holds an object strongly or weakly.
struct PointerSlot {
    private var strongReference: AnyObject?
    private weak var weakReference: AnyObject?

    init(_ object: AnyObject, weak isWeak: Bool) {
        if isWeak { weakReference = object } else { strongReference = object }
    }

    var object: AnyObject? { strongReference ?? weakReference }

    /// Whether two objects count as the same element.
    static func same(_ a: AnyObject, _ b: AnyObject, identity: Bool) -> Bool {
        if a === b { return true }
        if identity { return false }
        if let a = a as? NSObject { return a.isEqual(b) }
        return false
    }
}

/// An enumerator over a fixed list of objects.
final class ListEnumerator: NSEnumerator {
    private var remaining: ArraySlice<AnyObject>

    init(_ objects: [AnyObject]) {
        remaining = objects[...]
    }

    override func nextObject() -> Any? {
        remaining.popFirst()
    }
}

/// A set of objects that can hold its members weakly.
open class NSHashTable<ObjectType: AnyObject>: NSObject {
    private let options: NSPointerFunctions.Options
    private let lock = NSLock()
    private var slots: [PointerSlot] = []

    public init(options: NSPointerFunctions.Options = [], capacity initialCapacity: Int) {
        self.options = options
        super.init()
        slots.reserveCapacity(initialCapacity)
    }

    public convenience init(options: NSPointerFunctions.Options = []) {
        self.init(options: options, capacity: 0)
    }

    /// A table that holds its members weakly and compares them with `isEqual`.
    open class func weakObjects() -> NSHashTable<ObjectType> {
        NSHashTable<ObjectType>(options: .weakMemory)
    }

    /// The pointer functions that describe the table's options.
    open var pointerFunctions: NSPointerFunctions {
        NSPointerFunctions(options: options)
    }

    /// The live members, in the order they were added.
    open var allObjects: [ObjectType] {
        lock.withLock {
            slots.removeAll { $0.object == nil }
            return slots.compactMap { $0.object as? ObjectType }
        }
    }

    /// The number of live members.
    open var count: Int { allObjects.count }

    /// Any one member.
    open var anyObject: ObjectType? { allObjects.first }

    /// The member equal to `object`, if there is one.
    open func member(_ object: ObjectType?) -> ObjectType? {
        guard let object else { return nil }
        return allObjects.first { PointerSlot.same($0, object, identity: options.comparesIdentity) }
    }

    open func contains(_ anObject: ObjectType?) -> Bool {
        member(anObject) != nil
    }

    /// Adds an object unless an equal member is present.
    open func add(_ object: ObjectType?) {
        guard let object, member(object) == nil else { return }
        lock.withLock { slots.append(PointerSlot(object, weak: options.isWeak)) }
    }

    open func remove(_ object: ObjectType?) {
        guard let object else { return }
        lock.withLock {
            slots.removeAll { slot in
                slot.object.map { PointerSlot.same($0, object, identity: options.comparesIdentity) } ?? true
            }
        }
    }

    open func removeAllObjects() {
        lock.withLock { slots.removeAll() }
    }

    open func objectEnumerator() -> NSEnumerator {
        ListEnumerator(allObjects)
    }

    /// A set with the table's live members.
    open var setRepresentation: Set<AnyHashable> {
        Set(allObjects.map { ($0 as? NSObject).map(AnyHashable.init) ?? AnyHashable(ObjectIdentifier($0)) })
    }
}

/// A dictionary of objects that can hold its keys or values weakly.
open class NSMapTable<KeyType: AnyObject, ObjectType: AnyObject>: NSObject {
    private let keyOptions: NSPointerFunctions.Options
    private let valueOptions: NSPointerFunctions.Options
    private let lock = NSLock()
    private var pairs: [(key: PointerSlot, value: PointerSlot)] = []

    public init(
        keyOptions: NSPointerFunctions.Options = [], valueOptions: NSPointerFunctions.Options = [],
        capacity initialCapacity: Int
    ) {
        self.keyOptions = keyOptions
        self.valueOptions = valueOptions
        super.init()
        pairs.reserveCapacity(initialCapacity)
    }

    public convenience init(
        keyOptions: NSPointerFunctions.Options = [], valueOptions: NSPointerFunctions.Options = []
    ) {
        self.init(keyOptions: keyOptions, valueOptions: valueOptions, capacity: 0)
    }

    open class func strongToStrongObjects() -> NSMapTable<KeyType, ObjectType> {
        NSMapTable(keyOptions: .strongMemory, valueOptions: .strongMemory)
    }

    open class func weakToStrongObjects() -> NSMapTable<KeyType, ObjectType> {
        NSMapTable(keyOptions: .weakMemory, valueOptions: .strongMemory)
    }

    open class func strongToWeakObjects() -> NSMapTable<KeyType, ObjectType> {
        NSMapTable(keyOptions: .strongMemory, valueOptions: .weakMemory)
    }

    open class func weakToWeakObjects() -> NSMapTable<KeyType, ObjectType> {
        NSMapTable(keyOptions: .weakMemory, valueOptions: .weakMemory)
    }

    /// The live pairs: those whose key and value both still exist.
    private func live() -> [(key: KeyType, value: ObjectType)] {
        lock.withLock {
            pairs.removeAll { $0.key.object == nil || $0.value.object == nil }
            return pairs.compactMap { pair in
                guard let key = pair.key.object as? KeyType, let value = pair.value.object as? ObjectType else { return nil }
                return (key, value)
            }
        }
    }

    open var count: Int { live().count }

    open func object(forKey aKey: KeyType?) -> ObjectType? {
        guard let aKey else { return nil }
        return live().first { PointerSlot.same($0.key, aKey, identity: keyOptions.comparesIdentity) }?.value
    }

    open func setObject(_ anObject: ObjectType?, forKey aKey: KeyType?) {
        guard let aKey else { return }
        removeObject(forKey: aKey)
        guard let anObject else { return }
        lock.withLock {
            pairs.append((PointerSlot(aKey, weak: keyOptions.isWeak), PointerSlot(anObject, weak: valueOptions.isWeak)))
        }
    }

    open func removeObject(forKey aKey: KeyType?) {
        guard let aKey else { return }
        lock.withLock {
            pairs.removeAll { pair in
                pair.key.object.map { PointerSlot.same($0, aKey, identity: keyOptions.comparesIdentity) } ?? true
            }
        }
    }

    open func removeAllObjects() {
        lock.withLock { pairs.removeAll() }
    }

    open func keyEnumerator() -> NSEnumerator {
        ListEnumerator(live().map { $0.key })
    }

    open func objectEnumerator() -> NSEnumerator? {
        ListEnumerator(live().map { $0.value })
    }
}
