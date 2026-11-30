import Dispatch
import ShimSupport

// `DispatchSource.makeFileSystemObjectSource`, which Dispatch has only on
// Apple platforms. (`DispatchSource.FileSystemEvent` it has everywhere.)
// Handlers, cancellation and the suspend count work here; watching the file
// system itself is phase 2.2, so activating a source calls `unimplemented()`.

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

private final class FileSystemObjectSource: DispatchSourceFileSystemObject, @unchecked Sendable {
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
    private var pending: UInt = 0

    init(fileDescriptor: Int32, eventMask: DispatchSource.FileSystemEvent, queue: DispatchQueue?) {
        descriptor = fileDescriptor
        events = eventMask
        self.queue = queue ?? .global()
    }

    var handle: UInt { UInt(truncatingIfNeeded: descriptor) }
    var mask: UInt { events.rawValue }
    var data: UInt { lock.withLock { pending } }
    var isCancelled: Bool { lock.withLock { cancelled } }

    func setEventHandler(qos: DispatchQoS, flags: DispatchWorkItemFlags, handler: DispatchSourceHandler?) {
        lock.withLock { eventHandler = handler }
    }

    func setEventHandler(handler: DispatchWorkItem) {
        lock.withLock { eventHandler = { handler.perform() } }
    }

    func setCancelHandler(qos: DispatchQoS, flags: DispatchWorkItemFlags, handler: DispatchSourceHandler?) {
        lock.withLock { cancelHandler = handler }
    }

    func setCancelHandler(handler: DispatchWorkItem) {
        lock.withLock { cancelHandler = { handler.perform() } }
    }

    func setRegistrationHandler(qos: DispatchQoS, flags: DispatchWorkItemFlags, handler: DispatchSourceHandler?) {
        lock.withLock { registrationHandler = handler }
    }

    func setRegistrationHandler(handler: DispatchWorkItem) {
        lock.withLock { registrationHandler = { handler.perform() } }
    }

    func activate() {
        resume()
    }

    func resume() {
        let becameActive: Bool = lock.withLock {
            guard suspendCount > 0 else { return false }
            suspendCount -= 1
            return suspendCount == 0 && !cancelled
        }
        // Watching the object for changes is not implemented yet.
        if becameActive { unimplemented() }
    }

    func suspend() {
        lock.withLock { suspendCount += 1 }
    }

    /// Stops the source and runs the cancel handler once, on the source's queue.
    func cancel() {
        let handler: (() -> Void)? = lock.withLock {
            guard !cancelled else { return nil }
            cancelled = true
            eventHandler = nil
            defer { cancelHandler = nil }
            return cancelHandler
        }
        if let handler { queue.async(execute: handler) }
    }
}
