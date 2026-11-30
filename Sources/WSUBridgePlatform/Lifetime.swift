import CWSUBridge
import Foundation
import WSUPlatform

// Handles, callback contexts, and when each is let go.
//
// Handles. Each Swift object owns one reference to its bridge handle. A
// Swift object can be deallocated on any thread and the bridge must be
// called on the UI thread, so its deinit hands the handle to the main queue,
// which releases it there (`disposeOnMainQueue`).
//
// Borrowed handles (`wsu_window_root`, `wsu_window_focused_element`,
// `wsu_element_window`) are looked up in `HandleTable`, a weak map from
// handle to Swift object, so that one element is always one object; a
// borrowed handle with no object yet gets one, which takes a reference of
// its own.
//
// Callbacks that repeat (input, window, scroll, control, drop, key preview,
// menu) take as their context a `CallbackBox`: one per Swift object per
// callback struct, holding a weak reference to the object, kept alive by the
// object. A callback finds its object through the box, or does nothing and
// answers "not handled" when the object is gone. When the object is
// deallocated, the work it posts to the main queue first clears the
// callbacks in the bridge, then releases the handle, and only then lets the
// box go; a callback arriving before that finds a live box with no owner.
//
// Callbacks that arrive once, later (`wsu_element_render`'s receive, alert,
// drag and popover completions), and the receivers of the calls that report
// through a function (clipboard, image and field reads), take as their
// context a token from `PendingCallbacks`, not a pointer: the token maps to
// the closure until the callback takes it. A second call with the same token,
// or one after the token was withdrawn, finds nothing and does nothing, so no
// callback can reach freed memory and none can run twice.

/// The context of one callback struct of one Swift object.
final class CallbackBox<Owner: AnyObject>: @unchecked Sendable {
    weak var owner: Owner?

    init(_ owner: Owner? = nil) {
        self.owner = owner
    }

    /// The pointer the bridge passes back. The box must outlive every call
    /// the bridge can make with it.
    var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    /// The owner of the box behind a context, if it is still alive.
    static func owner(_ context: UnsafeMutableRawPointer?) -> Owner? {
        guard let context else { return nil }
        return Unmanaged<CallbackBox<Owner>>.fromOpaque(context).takeUnretainedValue().owner
    }
}

/// Callbacks the bridge makes once, or only during one call: each pending
/// one is a token, and the token maps to what the callback needs.
public enum PendingCallbacks {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var lastToken: UInt = 0
    nonisolated(unsafe) private static var entries: [UInt: AnyObject] = [:]

    /// Registers an entry and returns the context to give the bridge.
    static func register(_ entry: AnyObject) -> UnsafeMutableRawPointer {
        lock.lock()
        defer { lock.unlock() }
        lastToken += 1
        entries[lastToken] = entry
        return UnsafeMutableRawPointer(bitPattern: lastToken)!
    }

    /// Takes the entry for a context out: the first call gets it, any later
    /// one nil.
    static func take<Entry: AnyObject>(_ context: UnsafeMutableRawPointer?, as type: Entry.Type) -> Entry? {
        guard let context else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return entries.removeValue(forKey: UInt(bitPattern: context)) as? Entry
    }

    /// The entry for a context, left in place, for a receiver called several times.
    static func peek<Entry: AnyObject>(_ context: UnsafeMutableRawPointer?, as type: Entry.Type) -> Entry? {
        guard let context else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return entries[UInt(bitPattern: context)] as? Entry
    }

    /// Withdraws an entry the bridge will not call, or has finished calling.
    static func withdraw(_ context: UnsafeMutableRawPointer) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeValue(forKey: UInt(bitPattern: context))
    }

    /// How many callbacks are pending.
    public static var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }
}

/// A value that is only touched on the main actor, carried through a
/// closure the compiler cannot see that of.
struct MainActorBound<Value>: @unchecked Sendable {
    let value: Value
}

/// Runs `work` on the main queue, soon. For deinits, which may run on any thread.
func disposeOnMainQueue<Value>(_ value: Value, _ work: @escaping @MainActor (Value) -> Void) {
    let bound = MainActorBound(value: value)
    DispatchQueue.main.async {
        MainActor.assumeIsolated { work(bound.value) }
    }
}

/// The Swift object for each live handle the platform has handed out.
@MainActor
public enum HandleTable {
    private struct Entry {
        weak var object: AnyObject?
    }

    private static var entries: [UInt: Entry] = [:]

    static func key(_ handle: OpaquePointer) -> UInt { UInt(bitPattern: Int(bitPattern: UnsafeRawPointer(handle))) }

    static func register(_ object: AnyObject, for handle: OpaquePointer) {
        entries[key(handle)] = Entry(object: object)
    }

    static func object(for handle: OpaquePointer) -> AnyObject? {
        entries[key(handle)]?.object
    }

    /// Forgets a handle whose object is gone. An entry made since for the
    /// same handle, by a lookup that found the old object gone, stays.
    static func forget(_ handle: OpaquePointer) {
        let key = key(handle)
        if let entry = entries[key], entry.object == nil { entries.removeValue(forKey: key) }
    }

    /// Handles whose Swift object is alive or not yet disposed of.
    public static var count: Int { entries.count }
}

/// Releases a handle the bridge says may be released on any thread (paths,
/// fonts and images), at once.
func releaseAnyThreadHandle(_ handle: OpaquePointer) {
    bridge.wsu_release(UnsafeMutableRawPointer(handle))
}
