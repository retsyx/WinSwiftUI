// Run loops and their observers. Sources are in RunLoopSource.swift.
//
// Foundation on Windows has a run loop but does not expose its Core
// Foundation side, so the observer API cannot be attached to it. This file
// keeps the observers themselves: registration, ordering, modes, repeating
// and invalidation are real. Whoever pumps a thread's loop reports each stage
// by calling `CFRunLoop._notifyObservers(_:in:)`; for the main thread that is
// the platform layer's message loop (DESIGN.md section 6.5).

/// The stages of a run-loop pass that an observer can ask to hear about.
public struct CFRunLoopActivity: OptionSet, Sendable {
    public let rawValue: CFOptionFlags

    public init(rawValue: CFOptionFlags) {
        self.rawValue = rawValue
    }

    public static let entry = CFRunLoopActivity(rawValue: 1 << 0)
    public static let beforeTimers = CFRunLoopActivity(rawValue: 1 << 1)
    public static let beforeSources = CFRunLoopActivity(rawValue: 1 << 2)
    public static let beforeWaiting = CFRunLoopActivity(rawValue: 1 << 5)
    public static let afterWaiting = CFRunLoopActivity(rawValue: 1 << 6)
    public static let exit = CFRunLoopActivity(rawValue: 1 << 7)
    public static let allActivities = CFRunLoopActivity(rawValue: 0x0FFF_FFFF)
}

/// The name of a run-loop mode.
public struct CFRunLoopMode: RawRepresentable, Hashable, @unchecked Sendable {
    public let rawValue: CFString

    public init(_ rawValue: CFString) {
        self.rawValue = rawValue
    }

    public init(rawValue: CFString) {
        self.rawValue = rawValue
    }

    /// The mode a run loop normally runs in.
    public static let defaultMode: CFRunLoopMode! = standard
    /// Stands for every mode registered as common, the default mode among them.
    public static let commonModes: CFRunLoopMode! = common

    fileprivate static let standard = CFRunLoopMode("kCFRunLoopDefaultMode")
    fileprivate static let common = CFRunLoopMode("kCFRunLoopCommonModes")
}

/// Receives a callback at chosen stages of a run loop's pass.
public final class CFRunLoopObserver: @unchecked Sendable {
    fileprivate let activities: CFRunLoopActivity
    fileprivate let repeats: Bool
    fileprivate let order: CFIndex
    private let lock = NSLock()
    private var handler: ((CFRunLoopObserver?, CFRunLoopActivity) -> Void)?
    private weak var runLoop: CFRunLoop?

    fileprivate init(
        activities: CFRunLoopActivity, repeats: Bool, order: CFIndex,
        handler: @escaping (CFRunLoopObserver?, CFRunLoopActivity) -> Void
    ) {
        self.activities = activities
        self.repeats = repeats
        self.order = order
        self.handler = handler
    }

    fileprivate var isValid: Bool {
        lock.withLock { handler != nil }
    }

    /// Attaches the observer to a loop. An observer belongs to one loop only.
    fileprivate func attach(to loop: CFRunLoop) -> Bool {
        lock.withLock {
            guard handler != nil, runLoop == nil || runLoop === loop else { return false }
            runLoop = loop
            return true
        }
    }

    fileprivate func fire(_ activity: CFRunLoopActivity) {
        let current = lock.withLock { handler }
        current?(self, activity)
        if !repeats { invalidate() }
    }

    fileprivate func invalidate() {
        let loop: CFRunLoop? = lock.withLock {
            handler = nil
            defer { runLoop = nil }
            return runLoop
        }
        loop?.removeEverywhere(self)
    }
}

/// A thread's run loop, as far as observers and sources are concerned.
public final class CFRunLoop: @unchecked Sendable {
    private let lock = NSLock()
    private var observers: [CFRunLoopMode: [CFRunLoopObserver]] = [:]
    /// Foundation's loop for the same thread.
    internal let foundation: RunLoop

    fileprivate init(_ foundation: RunLoop) {
        self.foundation = foundation
    }

    fileprivate static let main = CFRunLoop(.main)
    fileprivate static let threadKey = "WSUCoreFoundation.CFRunLoop"

    fileprivate func add(_ observer: CFRunLoopObserver, mode: CFRunLoopMode) {
        guard observer.attach(to: self) else { return }
        lock.withLock {
            var list = observers[mode, default: []]
            guard !list.contains(where: { $0 === observer }) else { return }
            // Observers run in ascending order; equal orders keep insertion order.
            let index = list.firstIndex(where: { $0.order > observer.order }) ?? list.endIndex
            list.insert(observer, at: index)
            observers[mode] = list
        }
    }

    fileprivate func remove(_ observer: CFRunLoopObserver, mode: CFRunLoopMode) {
        lock.withLock { observers[mode]?.removeAll { $0 === observer } }
    }

    fileprivate func contains(_ observer: CFRunLoopObserver, mode: CFRunLoopMode) -> Bool {
        lock.withLock { observers[mode]?.contains { $0 === observer } ?? false }
    }

    fileprivate func removeEverywhere(_ observer: CFRunLoopObserver) {
        lock.withLock {
            for mode in observers.keys { observers[mode]?.removeAll { $0 === observer } }
        }
    }

    /// Calls the observers registered for `activity`. The code that pumps this
    /// loop calls it at each stage of a pass made in `mode`. Not Apple API.
    public func _notifyObservers(_ activity: CFRunLoopActivity, in mode: CFRunLoopMode = .defaultMode!) {
        let due: [CFRunLoopObserver] = lock.withLock {
            // Every mode this layer knows is a common mode.
            let specific = observers[mode] ?? []
            let common = mode == .common ? [] : observers[.common] ?? []
            return (specific + common.filter { item in !specific.contains { $0 === item } })
                .filter { !$0.activities.isDisjoint(with: activity) }
                .sorted { $0.order < $1.order }
        }
        for observer in due where observer.isValid { observer.fire(activity) }
    }
}

/// The main thread's run loop.
public func CFRunLoopGetMain() -> CFRunLoop! {
    CFRunLoop.main
}

/// The calling thread's run loop.
public func CFRunLoopGetCurrent() -> CFRunLoop! {
    if Thread.isMainThread { return CFRunLoop.main }
    let storage = Thread.current.threadDictionary
    if let existing = storage[CFRunLoop.threadKey] as? CFRunLoop { return existing }
    let created = CFRunLoop(.current)
    storage[CFRunLoop.threadKey] = created
    return created
}

/// Creates an observer that calls `block` at the stages in `activities`.
///
/// Observers with a lower `order` run first. An observer that does not repeat
/// is invalidated after its first callback.
public func CFRunLoopObserverCreateWithHandler(
    _ allocator: CFAllocator!, _ activities: CFOptionFlags, _ repeats: Bool, _ order: CFIndex,
    _ block: ((CFRunLoopObserver?, CFRunLoopActivity) -> Void)!
) -> CFRunLoopObserver! {
    CFRunLoopObserver(
        activities: CFRunLoopActivity(rawValue: activities), repeats: repeats, order: order, handler: block)
}

/// Adds an observer to a run loop in a mode.
public func CFRunLoopAddObserver(_ rl: CFRunLoop!, _ observer: CFRunLoopObserver!, _ mode: CFRunLoopMode!) {
    rl.add(observer, mode: mode)
}

/// Removes an observer from a run loop's mode.
public func CFRunLoopRemoveObserver(_ rl: CFRunLoop!, _ observer: CFRunLoopObserver!, _ mode: CFRunLoopMode!) {
    rl.remove(observer, mode: mode)
}

/// Whether a run loop has the observer in a mode.
public func CFRunLoopContainsObserver(
    _ rl: CFRunLoop!, _ observer: CFRunLoopObserver!, _ mode: CFRunLoopMode!
) -> Bool {
    rl.contains(observer, mode: mode)
}

/// Stops an observer for good and removes it from its run loop.
public func CFRunLoopObserverInvalidate(_ observer: CFRunLoopObserver!) {
    observer.invalidate()
}

/// Whether an observer can still fire.
public func CFRunLoopObserverIsValid(_ observer: CFRunLoopObserver!) -> Bool {
    observer.isValid
}

/// The stages an observer asked for.
public func CFRunLoopObserverGetActivities(_ observer: CFRunLoopObserver!) -> CFOptionFlags {
    observer.activities.rawValue
}

/// Whether an observer fires more than once.
public func CFRunLoopObserverDoesRepeat(_ observer: CFRunLoopObserver!) -> Bool {
    observer.repeats
}

/// An observer's position among the observers of its run loop.
public func CFRunLoopObserverGetOrder(_ observer: CFRunLoopObserver!) -> CFIndex {
    observer.order
}
