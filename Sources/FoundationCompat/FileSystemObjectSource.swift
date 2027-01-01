import Dispatch
import ShimSupport
import WinSDK

// `DispatchSource.makeFileSystemObjectSource`, which Dispatch has only on
// Apple platforms. (`DispatchSource.FileSystemEvent` it has everywhere.)
//
// What is provided is what Docs/darwin-descriptors.md asks for: a source on
// a directory descriptor delivers `.write` when the directory's contents
// change, which is when an entry is created, removed or renamed in it. The
// system's directory change notifications do the watching. And a source on a
// file's descriptor delivers `.funlock` when a `flock` lock on the file is let
// go (LockWatch.swift). Any other source has nothing behind it yet and says so
// when it is started.

extension DispatchSource {
    /// Creates a source that reports changes to the file or directory open
    /// as `fileDescriptor`. The source starts suspended; call `resume()`.
    public class func makeFileSystemObjectSource(
        fileDescriptor: Int32, eventMask: DispatchSource.FileSystemEvent, queue: DispatchQueue? = nil
    ) -> DispatchSourceFileSystemObject {
        FileSystemObjectSource(fileDescriptor: fileDescriptor, eventMask: eventMask, queue: queue)
    }
}

/// A dispatch source that watches a file-system object.
public protocol DispatchSourceFileSystemObject: DispatchSourceProtocol {
    /// The descriptor being watched.
    var handle: Int32 { get }
    /// The events seen since the event handler last ran.
    var data: DispatchSource.FileSystemEvent { get }
    /// The events the source watches for.
    var mask: DispatchSource.FileSystemEvent { get }
}

extension DispatchSourceFileSystemObject {
    // `DispatchSourceProtocol` has the same three properties as plain
    // unsigned integers; these are the typed views of them.
    public var handle: Int32 { Int32(truncatingIfNeeded: (self as DispatchSourceProtocol).handle) }
    public var data: DispatchSource.FileSystemEvent {
        DispatchSource.FileSystemEvent(rawValue: (self as DispatchSourceProtocol).data)
    }
    public var mask: DispatchSource.FileSystemEvent {
        DispatchSource.FileSystemEvent(rawValue: (self as DispatchSourceProtocol).mask)
    }
}

extension DispatchSourceFileSystemObject {
    // Dispatch gives `DispatchSourceProtocol` these conveniences as extension
    // methods that assume the receiver is a `DispatchSource`. The same methods
    // on this more specific protocol take their place for a file-system source.

    private var implementation: FileSystemObjectSource {
        guard let source = self as? FileSystemObjectSource else {
            fatalError("(type(of: self)) is not a source made by makeFileSystemObjectSource")
        }
        return source
    }

    /// Sets the block to run on the source's queue when an event arrives.
    public func setEventHandler(
        qos: DispatchQoS = .unspecified, flags: DispatchWorkItemFlags = [], handler: DispatchSourceHandler?
    ) {
        implementation.set(.event, handler)
    }

    /// Sets the block to run once, on the source's queue, after the source is cancelled.
    public func setCancelHandler(
        qos: DispatchQoS = .unspecified, flags: DispatchWorkItemFlags = [], handler: DispatchSourceHandler?
    ) {
        implementation.set(.cancel, handler)
    }

    /// Sets the block to run once the source has started watching.
    public func setRegistrationHandler(
        qos: DispatchQoS = .unspecified, flags: DispatchWorkItemFlags = [], handler: DispatchSourceHandler?
    ) {
        implementation.set(.registration, handler)
    }

    /// Starts a source that has not been started; the same as `resume()` then.
    public func activate() {
        implementation.resume()
    }
}

private final class FileSystemObjectSource: DispatchSourceFileSystemObject, @unchecked Sendable {
    enum Handler {
        case event
        case cancel
        case registration
    }

    func set(_ kind: Handler, _ handler: (() -> Void)?) {
        lock.withLock {
            switch kind {
            case .event: eventHandler = handler
            case .cancel: cancelHandler = handler
            case .registration: registrationHandler = handler
            }
        }
    }

    private let descriptor: Int32
    private let events: DispatchSource.FileSystemEvent
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var eventHandler: (() -> Void)?
    private var cancelHandler: (() -> Void)?
    private var registrationHandler: (() -> Void)?
    /// A source is created suspended; it is active when this reaches zero.
    private var suspendCount = 1
    private var cancelled = false
    /// The watch, from the first time the source becomes active.
    private var watch: (any FileSystemWatch)?
    private var started = false
    /// Events seen and not yet handed to the event handler.
    private var pending: UInt = 0
    /// Events being handed to the event handler now: what `data` reports.
    private var delivering: UInt = 0
    /// A delivery is already on its way to the queue.
    private var scheduled = false

    init(fileDescriptor: Int32, eventMask: DispatchSource.FileSystemEvent, queue: DispatchQueue?) {
        descriptor = fileDescriptor
        events = eventMask
        self.queue = queue ?? .global()
    }

    /// A source let go of without being cancelled stops watching all the same.
    deinit {
        watch?.stop(then: nil)
    }

    var handle: UInt { UInt(truncatingIfNeeded: descriptor) }
    var mask: UInt { events.rawValue }
    var data: UInt { lock.withLock { delivering } }
    var isCancelled: Bool { lock.withLock { cancelled } }

    func setEventHandler(qos: DispatchQoS, flags: DispatchWorkItemFlags, handler: DispatchSourceHandler?) {
        set(.event, handler)
    }

    func setEventHandler(handler: DispatchWorkItem) {
        set(.event) { handler.perform() }
    }

    func setCancelHandler(qos: DispatchQoS, flags: DispatchWorkItemFlags, handler: DispatchSourceHandler?) {
        set(.cancel, handler)
    }

    func setCancelHandler(handler: DispatchWorkItem) {
        set(.cancel) { handler.perform() }
    }

    func setRegistrationHandler(qos: DispatchQoS, flags: DispatchWorkItemFlags, handler: DispatchSourceHandler?) {
        set(.registration, handler)
    }

    func setRegistrationHandler(handler: DispatchWorkItem) {
        set(.registration) { handler.perform() }
    }

    func resume() {
        enum Step {
            case nothing
            case start
            case deliver
        }
        let step: Step = lock.withLock {
            guard suspendCount > 0 else { return .nothing }
            suspendCount -= 1
            guard suspendCount == 0, !cancelled else { return .nothing }
            if !started {
                started = true
                return .start
            }
            // Events that arrived while the source was suspended are delivered now.
            guard pending != 0, !scheduled else { return .nothing }
            scheduled = true
            return .deliver
        }
        switch step {
        case .nothing: break
        case .start: startWatching()
        case .deliver: queue.async { [weak self] in self?.deliver() }
        }
    }

    func suspend() {
        lock.withLock { suspendCount += 1 }
    }

    /// Stops the watch, then runs the cancel handler once on the source's queue.
    func cancel() {
        let (handler, watch): ((() -> Void)?, (any FileSystemWatch)?) = lock.withLock {
            guard !cancelled else { return (nil, nil) }
            cancelled = true
            eventHandler = nil
            defer {
                cancelHandler = nil
                self.watch = nil
            }
            return (cancelHandler, self.watch)
        }
        let queue = queue
        let run = handler.map(Block.init)
        if let watch {
            // The handler runs once the watch has let go of the directory,
            // so that it may close the descriptor, as Mac code does there.
            watch.stop(then: run.map { run in { @Sendable in queue.async { run.call() } } })
        } else if let run {
            queue.async { run.call() }
        }
    }

    private func startWatching() {
        guard let watch = makeWatch() else { return }
        // `start` returns once the system is recording changes, so nothing
        // that happens after `resume()` returns is missed.
        watch.start()
        let (registration, orphaned): ((() -> Void)?, Bool) = lock.withLock {
            defer { registrationHandler = nil }
            // Cancelled while the watch was starting: nobody will stop it but this.
            guard !cancelled else { return (nil, true) }
            self.watch = watch
            return (registrationHandler, false)
        }
        if orphaned { watch.stop(then: nil) }
        if let run = registration.map(Block.init) { queue.async { run.call() } }
    }

    /// What waits for the events asked for, or nil if the descriptor is not
    /// open: there is nothing to watch, and as on Darwin the source simply
    /// never fires.
    private func makeWatch() -> (any FileSystemWatch)? {
        if events == .funlock {
            guard let file = _wsuOpenForLockNotification(descriptor: descriptor) else {
                if WSUDarwin.errno != WSUDarwin.EBADF {
                    unimplemented("DispatchSource.makeFileSystemObjectSource for .funlock on a descriptor that is not a regular file open for reading or writing")
                }
                return nil
            }
            return LockWatch(file: file.handle, offset: file.offset) { [weak self] in self?.note(.funlock) }
        }
        guard events.contains(.write) else {
            unimplemented("DispatchSource.makeFileSystemObjectSource for events other than .write and .funlock")
        }
        guard let directory = _wsuOpenForChangeNotification(descriptor: descriptor) else {
            if WSUDarwin.errno == WSUDarwin.ENOTDIR {
                unimplemented("DispatchSource.makeFileSystemObjectSource for .write on a descriptor that is not a directory")
            }
            return nil
        }
        return DirectoryWatch(directory: directory) { [weak self] event in
            if case .ended = event { return }
            self?.note(.write)
        }
    }

    /// An event came. Called on the watch's thread.
    private func note(_ event: DispatchSource.FileSystemEvent) {
        let schedule: Bool = lock.withLock {
            guard !cancelled else { return false }
            pending |= event.rawValue
            guard suspendCount == 0, !scheduled else { return false }
            scheduled = true
            return true
        }
        if schedule { queue.async { [weak self] in self?.deliver() } }
    }

    /// Runs the event handler with everything seen since it last ran.
    private func deliver() {
        let handler: (() -> Void)? = lock.withLock {
            scheduled = false
            guard !cancelled, suspendCount == 0, pending != 0 else { return nil }
            delivering = pending
            pending = 0
            return eventHandler
        }
        handler?()
        lock.withLock { delivering = 0 }
    }
}

/// A handler the app supplied, which runs on the queue the app named.
private struct Block: @unchecked Sendable {
    let call: () -> Void
}

/// What a source waits with, on a thread of its own.
protocol FileSystemWatch: AnyObject, Sendable {
    /// Starts watching. What happens after it returns is not missed.
    func start()
    /// Stops watching. `completion` runs on the watch's thread once it has
    /// let go of what it watched.
    func stop(then completion: (@Sendable () -> Void)?)
}

/// Watches one directory for entries being created, removed or renamed, and
/// for more when asked.
///
/// It owns a handle of its own on the directory, opened for overlapped
/// reads, and a thread that waits for either a change or the order to stop.
/// A descriptor's own handle would not do: it is opened for one blocking call
/// at a time, and a pending wait on it would hold up every other call on the
/// descriptor.
internal final class DirectoryWatch: FileSystemWatch, @unchecked Sendable {
    /// What happened to an entry. Paths are below the directory, in Windows' form.
    struct Change: Sendable {
        enum Kind: Sendable { case added, removed, modified, renamed }
        var kind: Kind
        var path: String
        /// What it is called now, for a renamed one.
        var next: String?
    }

    enum Event: Sendable {
        case changes([Change])
        /// More happened than the system could note down.
        case tooMany
        /// The directory is gone: nothing more will come.
        case ended
    }

    /// Entries created, removed and renamed: what changes a directory's
    /// contents, and so what `.write` means for a directory on Darwin.
    static let names = DWORD(FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_DIR_NAME)
    /// The entries' contents and attributes too.
    static let everything = names | DWORD(
        FILE_NOTIFY_CHANGE_ATTRIBUTES | FILE_NOTIFY_CHANGE_SIZE | FILE_NOTIFY_CHANGE_LAST_WRITE | FILE_NOTIFY_CHANGE_CREATION
            | FILE_NOTIFY_CHANGE_SECURITY)

    private let directory: HANDLE
    private let watchesBelow: Bool
    private let filter: DWORD
    private let stopEvent: HANDLE
    private let changed: @Sendable (Event) -> Void
    private let watching = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var whenStopped: (@Sendable () -> Void)?
    private var stopped = false

    /// Takes ownership of `directory`. `changed` runs on the watch's thread.
    init(directory: HANDLE, watchesBelow: Bool = false, filter: DWORD = names, changed: @escaping @Sendable (Event) -> Void) {
        self.directory = directory
        self.watchesBelow = watchesBelow
        self.filter = filter
        self.changed = changed
        stopEvent = CreateEventW(nil, true, false, nil)
    }

    deinit {
        CloseHandle(stopEvent)
    }

    /// Starts the thread and waits until the first request for changes is
    /// with the system, from which point the system records them.
    func start() {
        // The thread keeps this object alive until it has finished.
        Thread.detachNewThread { [self] in run() }
        watching.wait()
    }

    /// Stops watching. `completion` runs on the watch's thread once the
    /// directory's handle is closed.
    func stop(then completion: (@Sendable () -> Void)?) {
        let alreadyStopped: Bool = lock.withLock {
            if stopped { return true }
            if let earlier = whenStopped, let completion {
                whenStopped = { earlier(); completion() }
            } else if let completion {
                whenStopped = completion
            }
            return false
        }
        if alreadyStopped {
            completion?()
        } else {
            SetEvent(stopEvent)
        }
    }

    private func run() {
        // No more than 64 KB: a file server takes no more.
        let bufferSize = watchesBelow ? 65_536 : 16_384
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: MemoryLayout<DWORD>.alignment)
        // The system writes to this structure until the request completes,
        // so it has to stay where it is.
        let overlapped = UnsafeMutablePointer<OVERLAPPED>.allocate(capacity: 1)
        let completed: HANDLE = CreateEventW(nil, true, false, nil)
        defer {
            CloseHandle(directory)
            CloseHandle(completed)
            buffer.deallocate()
            overlapped.deallocate()
            let completion: (@Sendable () -> Void)? = lock.withLock {
                stopped = true
                defer { whenStopped = nil }
                return whenStopped
            }
            completion?()
        }

        var announced = false
        var usable = true
        while usable {
            overlapped.initialize(to: OVERLAPPED())
            overlapped.pointee.hEvent = completed
            ResetEvent(completed)
            let requested = ReadDirectoryChangesW(directory, buffer, DWORD(bufferSize), watchesBelow, filter, nil, overlapped, nil)
            if !announced {
                announced = true
                watching.signal()
            }
            // A directory that has been removed can no longer be watched.
            guard requested else { break }

            var handles: [HANDLE?] = [completed, stopEvent]
            let signalled = WaitForMultipleObjects(2, &handles, false, INFINITE)
            var transferred: DWORD = 0
            if signalled == WAIT_OBJECT_0 {
                // Where more changed than the buffer holds, the system says
                // so by success with no data.
                usable = GetOverlappedResult(directory, overlapped, &transferred, false)
                if usable {
                    changed(transferred == 0 ? .tooMany : .changes(Self.changes(in: UnsafeRawBufferPointer(start: buffer, count: Int(transferred)))))
                }
            } else {
                CancelIoEx(directory, overlapped)
                // The buffer must not be freed while the request is live.
                GetOverlappedResult(directory, overlapped, &transferred, true)
                return
            }
        }
        if !announced { watching.signal() }
        changed(.ended)
        WaitForSingleObject(stopEvent, INFINITE)
    }

    /// The entries of a filled buffer (`FILE_NOTIFY_INFORMATION`).
    private static func changes(in buffer: UnsafeRawBufferPointer) -> [Change] {
        guard let nameOffset = MemoryLayout<FILE_NOTIFY_INFORMATION>.offset(of: \.FileName),
              let actionOffset = MemoryLayout<FILE_NOTIFY_INFORMATION>.offset(of: \.Action),
              let lengthOffset = MemoryLayout<FILE_NOTIFY_INFORMATION>.offset(of: \.FileNameLength) else { return [] }
        var changes: [Change] = []
        /// A new name follows the former one.
        var former: String?
        var offset = 0
        while offset + nameOffset <= buffer.count {
            let length = Int(buffer.load(fromByteOffset: offset + lengthOffset, as: DWORD.self))
            let start = offset + nameOffset
            guard start + length <= buffer.count else { break }
            let path = String(decoding: buffer[start..<start + length].withMemoryRebound(to: UInt16.self) { Array($0) }, as: UTF16.self)
            let action = Int32(buffer.load(fromByteOffset: offset + actionOffset, as: DWORD.self))
            if let gone = former, action != FILE_ACTION_RENAMED_NEW_NAME {
                changes.append(Change(kind: .removed, path: gone))
                former = nil
            }
            switch action {
            case FILE_ACTION_ADDED: changes.append(Change(kind: .added, path: path))
            case FILE_ACTION_REMOVED: changes.append(Change(kind: .removed, path: path))
            case FILE_ACTION_RENAMED_OLD_NAME: former = path
            case FILE_ACTION_RENAMED_NEW_NAME:
                changes.append(former.map { Change(kind: .renamed, path: $0, next: path) } ?? Change(kind: .added, path: path))
                former = nil
            default: changes.append(Change(kind: .modified, path: path))
            }
            let next = Int(buffer.load(fromByteOffset: offset, as: DWORD.self))
            guard next > 0 else { break }
            offset += next
        }
        if let former { changes.append(Change(kind: .removed, path: former)) }
        return changes
    }
}
