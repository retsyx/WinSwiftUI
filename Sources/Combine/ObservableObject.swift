import Foundation
import OpenCombine

// An object that is `ObservableObject` without saying how has one publisher
// of its changes, whether its properties are `@Published` or it calls
// `objectWillChange.send()` itself. OpenCombine keeps the publisher in the
// `@Published` properties, and for an object that has none makes a new one at
// each access, to which nobody has subscribed. So the property is declared
// here again: a module that imports this one sees this declaration and not
// the one it has the same name and type as.

extension ObservableObject where ObjectWillChangePublisher == ObservableObjectPublisher {
    /// A publisher that emits before the object has changed.
    public var objectWillChange: ObservableObjectPublisher { ChangePublishers.publisher(of: self) }
}

/// An object as OpenCombine's own property sees it, which looks for
/// `@Published` properties in what the object reflects.
private final class Reflected: ObservableObject, CustomReflectable {
    private let object: AnyObject
    init(_ object: AnyObject) { self.object = object }
    var customMirror: Mirror { Mirror(reflecting: object) }

    var publisher: ObservableObjectPublisher { self.OpenCombine::objectWillChange }
}

/// The publishers of the objects that have no `@Published` property.
private enum ChangePublishers {
    private struct Entry {
        weak var object: AnyObject?
        let publisher: ObservableObjectPublisher
    }

    private static let lock = NSLock()
    /// Whether the objects of a class have `@Published` properties.
    nonisolated(unsafe) private static var hasPublished: [ObjectIdentifier: Bool] = [:]
    nonisolated(unsafe) private static var entries: [ObjectIdentifier: Entry] = [:]
    /// How many entries there are when those of objects that are gone are
    /// next looked for.
    nonisolated(unsafe) private static var limit = 64

    static func publisher(of object: AnyObject) -> ObservableObjectPublisher {
        let type = ObjectIdentifier(Swift.type(of: object))
        switch lock.withLock({ hasPublished[type] }) {
        case true?:
            return Reflected(object).publisher
        case false?:
            return kept(for: object)
        case nil:
            // A publisher that is kept in a property is there again.
            let reflected = Reflected(object)
            let first = reflected.publisher
            let isPublished = first === reflected.publisher
            lock.withLock { hasPublished[type] = isPublished }
            return isPublished ? first : kept(for: object)
        }
    }

    private static func kept(for object: AnyObject) -> ObservableObjectPublisher {
        let key = ObjectIdentifier(object)
        // What is let go of may be the last of it, and what then ends, a
        // subscriber or an object, may ask for a publisher: after the lock.
        var released: [AnyObject] = []
        defer { withExtendedLifetime(released) {} }
        return lock.withLock {
            if let entry = entries[key] {
                if entry.object === object { return entry.publisher }
                // An object made where one that is gone was has that one's key.
                released.append(entry.publisher)
            }
            if entries.count >= limit {
                entries = entries.filter { _, entry in
                    let object = entry.object
                    released.append(object ?? entry.publisher)
                    return object != nil
                }
                limit = max(64, 2 * entries.count)
            }
            let publisher = ObservableObjectPublisher()
            entries[key] = Entry(object: object, publisher: publisher)
            return publisher
        }
    }
}
