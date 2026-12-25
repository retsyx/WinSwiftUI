import Foundation
import WinSDK
import WSUDarwin

/// Waits for `flock` locks on one file to be let go, for a `.funlock` source
/// (Docs/darwin-descriptors.md, "File-system dispatch source").
///
/// A lock among the living is a lock on one byte of the file. The watch asks
/// for that byte through a handle of its own with a request that waits in the
/// system, which grants it once the byte is free, whether the holder unlocked
/// it, closed the file or died, and wherever the file has been moved to. A
/// request that waits is in nobody's way. Once it is granted the byte is let
/// go of before anything else happens.
///
/// An exclusive lock is waited out with a shared request, and shared ones
/// with an exclusive request, which is granted when the last of them has gone.
private final class Request {
    enum Outcome {
        case granted
        case refused
        case stopped
    }

    private let file: HANDLE
    private let offset: UInt64
    private let granted: HANDLE = CreateEventW(nil, true, false, nil)
    // The system writes to this structure until the request completes.
    private let overlapped = UnsafeMutablePointer<OVERLAPPED>.allocate(capacity: 1)

    init(file: HANDLE, offset: UInt64) {
        self.file = file
        self.offset = offset
    }

    deinit {
        CloseHandle(granted)
        overlapped.deallocate()
    }

    private func prepare() {
        overlapped.initialize(to: OVERLAPPED())
        overlapped.pointee.Offset = DWORD(truncatingIfNeeded: offset)
        overlapped.pointee.OffsetHigh = DWORD(truncatingIfNeeded: offset >> 32)
        overlapped.pointee.hEvent = granted
        ResetEvent(granted)
    }

    private func letGo() {
        var range = OVERLAPPED()
        range.Offset = DWORD(truncatingIfNeeded: offset)
        range.OffsetHigh = DWORD(truncatingIfNeeded: offset >> 32)
        UnlockFileEx(file, 0, 1, 0, &range)
    }

    /// Asks for the byte, and lets it go again once it is granted. `waits`
    /// is called if the request has to wait. `refused` means the file can no
    /// longer be asked.
    func take(exclusive: Bool, stop: HANDLE, waits: () -> Void) -> Outcome {
        prepare()
        var transferred: DWORD = 0
        if !LockFileEx(file, exclusive ? DWORD(LOCKFILE_EXCLUSIVE_LOCK) : 0, 0, 1, 0, overlapped) {
            guard GetLastError() == DWORD(ERROR_IO_PENDING) else { return .refused }
            waits()
            var handles: [HANDLE?] = [granted, stop]
            if WaitForMultipleObjects(2, &handles, false, INFINITE) != WAIT_OBJECT_0 {
                CancelIoEx(file, overlapped)
                // It may have been granted all the same.
                if GetOverlappedResult(file, overlapped, &transferred, true) { letGo() }
                return .stopped
            }
        }
        guard GetOverlappedResult(file, overlapped, &transferred, true) else { return .refused }
        letGo()
        return .granted
    }
}

final class LockWatch: FileSystemWatch, @unchecked Sendable {
    private let file: HANDLE
    private let offset: UInt64
    private let released: @Sendable () -> Void
    private let stopEvent: HANDLE = CreateEventW(nil, true, false, nil)
    private let watching = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var whenStopped: (@Sendable () -> Void)?
    private var stopped = false

    /// Takes ownership of `file`, which is open for overlapped requests.
    init(file: HANDLE, offset: UInt64, released: @escaping @Sendable () -> Void) {
        self.file = file
        self.offset = offset
        self.released = released
    }

    deinit { CloseHandle(stopEvent) }

    /// Starts the thread and waits until it knows whether the file is locked
    /// and, if it is, has a request waiting.
    func start() {
        Thread.detachNewThread { [self] in run() }
        watching.wait()
    }

    func stop(then completion: (@Sendable () -> Void)?) {
        let alreadyStopped: Bool = lock.withLock {
            guard !stopped else { return true }
            whenStopped = completion
            return false
        }
        if alreadyStopped { completion?() } else { SetEvent(stopEvent) }
    }

    private func run() {
        watch()
        // A file that cannot be asked has nothing more to report.
        WaitForSingleObject(stopEvent, INFINITE)
        CloseHandle(file)
        let completion: (@Sendable () -> Void)? = lock.withLock {
            stopped = true
            defer { whenStopped = nil }
            return whenStopped
        }
        completion?()
    }

    private func watch() {
        let request = Request(file: file, offset: offset)
        var announced = false
        func announce() {
            if !announced { watching.signal() }
            announced = true
        }
        defer { announce() }
        /// A lock has been seen since the last event.
        var held = false
        /// Asks for the byte; false when the watch is over.
        func take(exclusive: Bool) -> Bool {
            request.take(exclusive: exclusive, stop: stopEvent, waits: { held = true; announce() }) == .granted
        }
        // The exclusive request is made once at the start, and later only when
        // a marker says somebody shares a lock. Until it is let go of again it
        // is in the way of a request that may not wait, which the source's own
        // handler may be making.
        var asksExclusively = true, wasMarked = false
        var pause: DWORD = 10
        while true {
            guard take(exclusive: false) else { return }
            if asksExclusively, !take(exclusive: true) { return }
            // A marker without its byte is a lock left with a child process,
            // or the last of a holder's being closed. Its end cannot be waited
            // for by name, as in `flock`.
            let marked = _wsuLockIsMarked(file)
            asksExclusively = marked && !wasMarked
            wasMarked = marked
            if marked {
                held = true
                pause = 10
            } else if held {
                held = false
                pause = 10
                released()
            } else {
                pause = min(pause * 2, 500)
            }
            announce()
            // The system tells nobody of a lock being taken, so a file nobody
            // has locked is looked at again after a pause.
            guard WaitForSingleObject(stopEvent, pause) == DWORD(WAIT_TIMEOUT) else { return }
        }
    }
}
