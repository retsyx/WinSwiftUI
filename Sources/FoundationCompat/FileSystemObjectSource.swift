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
