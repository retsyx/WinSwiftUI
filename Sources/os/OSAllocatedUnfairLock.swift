import WinSDK

/// A lock that protects a value of type `State`, allocated on the heap so that
/// it has a stable address and can be shared between threads.
///
/// Apple builds this on `os_unfair_lock`. Here it is a slim reader-writer lock
/// held exclusively, which has the same properties that matter to callers: it
/// is not recursive, and it must be unlocked by the thread that locked it.
public struct OSAllocatedUnfairLock<State>: @unchecked Sendable {
    /// Whether the calling thread is expected to hold a lock.
    public enum Ownership: Hashable, Sendable {
        case owner
        case notOwner
    }

    private final class Storage {
        var lock = SRWLOCK()
        /// The identifier of the thread holding the lock, or 0. Read without
        /// the lock only by the ownership checks, which compare it with the
        /// caller's own identifier.
        var owner: DWORD = 0
        var state: State

        init(_ state: State) { self.state = state }

        func acquire() {
            AcquireSRWLockExclusive(&lock)
            owner = GetCurrentThreadId()
        }

        func tryAcquire() -> Bool {
            guard TryAcquireSRWLockExclusive(&lock) != 0 else { return false }
            owner = GetCurrentThreadId()
            return true
        }

        func release() {
            Swift.precondition(owner == GetCurrentThreadId(), "OSAllocatedUnfairLock: unlocked by a thread that does not hold it")
            owner = 0
            ReleaseSRWLockExclusive(&lock)
        }
    }

    private let storage: Storage

    /// Creates a lock protecting `initialState`, which need not be `Sendable`.
    public init(uncheckedState initialState: State) {
        storage = Storage(initialState)
    }

    /// Runs `body` with exclusive access to the state. Neither the closure nor
    /// its result is checked for sendability.
    public func withLockUnchecked<R>(_ body: (inout State) throws -> R) rethrows -> R {
        storage.acquire()
        defer { storage.release() }
        return try body(&storage.state)
    }

    /// Runs `body` with exclusive access to the state.
    public func withLock<R>(_ body: @Sendable (inout State) throws -> R) rethrows -> R where R: Sendable {
        storage.acquire()
        defer { storage.release() }
        return try body(&storage.state)
    }

    /// Runs `body` with exclusive access to the state if the lock is free, and
    /// returns nil without waiting if it is not.
    public func withLockIfAvailableUnchecked<R>(_ body: (inout State) throws -> R) rethrows -> R? {
        guard storage.tryAcquire() else { return nil }
        defer { storage.release() }
        return try body(&storage.state)
    }

    /// Runs `body` with exclusive access to the state if the lock is free, and
    /// returns nil without waiting if it is not.
    public func withLockIfAvailable<R>(_ body: @Sendable (inout State) throws -> R) rethrows -> R? where R: Sendable {
        guard storage.tryAcquire() else { return nil }
        defer { storage.release() }
        return try body(&storage.state)
    }

    /// Stops the program unless the calling thread's ownership of the lock is
    /// as stated.
    public func precondition(_ condition: Ownership) {
        let isOwner = storage.owner == GetCurrentThreadId()
        switch condition {
        case .owner: Swift.precondition(isOwner, "OSAllocatedUnfairLock: the calling thread does not hold the lock")
        case .notOwner: Swift.precondition(!isOwner, "OSAllocatedUnfairLock: the calling thread holds the lock")
        }
    }
}

extension OSAllocatedUnfairLock where State: Sendable {
    /// Creates a lock protecting `initialState`.
    public init(initialState: State) {
        self.init(uncheckedState: initialState)
    }
}

extension OSAllocatedUnfairLock where State == Void {
    /// Creates a lock that protects no state.
    public init() {
        self.init(uncheckedState: ())
    }

    /// Runs `body` while holding the lock. Neither the closure nor its result
    /// is checked for sendability.
    public func withLockUnchecked<R>(_ body: () throws -> R) rethrows -> R {
        try withLockUnchecked { (_: inout Void) in try body() }
    }

    /// Runs `body` while holding the lock.
    public func withLock<R>(_ body: @Sendable () throws -> R) rethrows -> R where R: Sendable {
        try withLockUnchecked { (_: inout Void) in try body() }
    }

    /// Runs `body` while holding the lock if the lock is free, and returns nil
    /// without waiting if it is not.
    public func withLockIfAvailableUnchecked<R>(_ body: () throws -> R) rethrows -> R? {
        try withLockIfAvailableUnchecked { (_: inout Void) in try body() }
    }

    /// Runs `body` while holding the lock if the lock is free, and returns nil
    /// without waiting if it is not.
    public func withLockIfAvailable<R>(_ body: @Sendable () throws -> R) rethrows -> R? where R: Sendable {
        try withLockIfAvailableUnchecked { (_: inout Void) in try body() }
    }

    /// Acquires the lock, waiting if another thread holds it.
    public func lock() {
        storage.acquire()
    }

    /// Releases the lock. The calling thread must hold it.
    public func unlock() {
        storage.release()
    }

    /// Acquires the lock if it is free. Returns whether it did.
    public func lockIfAvailable() -> Bool {
        storage.tryAcquire()
    }
}
