import ShimSupport
import WinSDK

// Message ports: a named place in the user's login session that takes messages
// from any of the user's programs. See MessagePipe.swift for how they travel.

/// Answers a message on the run loop its port's source was added to. The data
/// it returns is the reply, and is released for it.
public typealias CFMessagePortCallBack = (
    CFMessagePort?, Int32, CFData?, UnsafeMutableRawPointer?
) -> Unmanaged<CFData>?

/// Hears that a port became invalid.
public typealias CFMessagePortInvalidationCallBack = (CFMessagePort?, UnsafeMutableRawPointer?) -> Void

/// The program's own data for a local port, which its callbacks are given.
public struct CFMessagePortContext {
    /// Must be 0.
    public var version: CFIndex
    public var info: UnsafeMutableRawPointer!
    public var retain: ((UnsafeRawPointer?) -> UnsafeRawPointer?)!
    public var release: ((UnsafeRawPointer?) -> Void)!
    public var copyDescription: ((UnsafeRawPointer?) -> Unmanaged<CFString>?)!

    public init() {
        version = 0
    }

    public init(
        version: CFIndex, info: UnsafeMutableRawPointer!, retain: ((UnsafeRawPointer?) -> UnsafeRawPointer?)!,
        release: ((UnsafeRawPointer?) -> Void)!, copyDescription: ((UnsafeRawPointer?) -> Unmanaged<CFString>?)!
    ) {
        self.version = version
        self.info = info
        self.retain = retain
        self.release = release
        self.copyDescription = copyDescription
    }
}

/// The message was sent, and the reply received if one was wanted.
public var kCFMessagePortSuccess: Int32 { 0 }
/// The port did not take the message in time.
public var kCFMessagePortSendTimeout: Int32 { -1 }
/// The port has the message and did not answer in time.
public var kCFMessagePortReceiveTimeout: Int32 { -2 }
/// There is no such port any more.
public var kCFMessagePortIsInvalid: Int32 { -3 }
/// The message could not be sent.
public var kCFMessagePortTransportError: Int32 { -4 }
/// The port went away before it answered.
public var kCFMessagePortBecameInvalidError: Int32 { -5 }

/// One end of a channel between threads or programs of the same user: a local
/// port receives, a remote port sends to the local port of its name.
public final class CFMessagePort: @unchecked Sendable {
    private let lock = NSLock()
    fileprivate let name: String
    fileprivate let path: String
    fileprivate let isRemote: Bool
    private var isMarkedInvalid = false
    private var invalidation: CFMessagePortInvalidationCallBack?

    // A local port's.
    private var server: MessageServer?
    private var callback: CFMessagePortCallBack?
    fileprivate private(set) var context = CFMessagePortContext()
    private var source: CFRunLoopSource?

    fileprivate init(remote name: String, path: String) {
        self.name = name
        self.path = path
        isRemote = true
    }

    private init(
        local name: String, path: String, server: MessageServer?, callback: CFMessagePortCallBack?, context: CFMessagePortContext
    ) {
        self.name = name
        self.path = path
        self.server = server
        self.callback = callback
        self.context = context
        if let retain = context.retain, let info = context.info {
            self.context.info = retain(info).map { UnsafeMutableRawPointer(mutating: $0) }
        }
        isRemote = false
    }

    deinit { invalidate() }

    // MARK: Local ports

    private struct Entry { weak var port: CFMessagePort? }
    /// This program's local ports by pipe.
    nonisolated(unsafe) private static var locals: [String: Entry] = [:]
    private static let localsLock = NSLock()

    /// Makes the local port of a name, or finds the one this program has.
    fileprivate static func local(
        _ name: String, _ callback: CFMessagePortCallBack?, _ context: CFMessagePortContext
    ) -> (port: CFMessagePort, isNew: Bool)? {
        guard let path = MessagePipe.path(for: name) else { return nil }
        return localsLock.withLock {
            if let port = locals[path]?.port, port.isLive { return (port, false) }
            guard let server = MessageServer(path: path) else { return nil }
            let port = CFMessagePort(local: name, path: path, server: server, callback: callback, context: context)
            locals[path] = Entry(port: port)
            return (port, true)
        }
    }

    /// Whether the port has not been invalidated.
    fileprivate var isLive: Bool { lock.withLock { !isMarkedInvalid } }

    /// The source that has the port's messages answered. The source holds the
    /// port, and the port the source, until the port is invalidated.
    fileprivate func runLoopSource(order: CFIndex) -> CFRunLoopSource? {
        let made: (source: CFRunLoopSource, isNew: Bool, server: MessageServer)? = lock.withLock {
            guard !isMarkedInvalid, let server else { return nil }
            if let source, CFRunLoopSourceIsValid(source) { return (source, false, server) }
            let source = CFRunLoopSource(order: order) { self.answerNext() }
            self.source = source
            return (source, true, server)
        }
        guard let made else { return nil }
        if made.isNew { made.server.onArrival { [weak source = made.source] in source?.signal() } }
        return made.source
    }

    /// Answers one message, on the run loop's thread. The others have their
    /// turn after what else the loop has to do.
    private func answerNext() {
        let (server, callback, info, source) = lock.withLock { (self.server, self.callback, context.info, self.source) }
        guard let server, let (message, hasMore) = server.next() else { return }
        if hasMore { source?.signal() }
        let answer = callback?(self, message.id, message.data as CFData?, info)
        server.answer(message, with: answer.map { $0.takeRetainedValue() as Data })
    }

    // MARK: Both

    fileprivate func setInvalidationCallBack(_ callback: CFMessagePortInvalidationCallBack?) {
        let isLate: Bool = lock.withLock {
            invalidation = isMarkedInvalid ? nil : callback
            return isMarkedInvalid
        }
        if isLate { callback?(self, context.info) }
    }

    fileprivate var invalidationCallBack: CFMessagePortInvalidationCallBack? { lock.withLock { invalidation } }

    fileprivate func invalidate() {
        let ended: (server: MessageServer?, source: CFRunLoopSource?, invalidation: CFMessagePortInvalidationCallBack?)? =
            lock.withLock {
                guard !isMarkedInvalid else { return nil }
                isMarkedInvalid = true
                defer { (server, source, invalidation, callback) = (nil, nil, nil, nil) }
                return (server, source, invalidation)
            }
        guard let ended else { return }
        ended.source?.invalidate()
        ended.server?.stop()
        ended.invalidation?(self, context.info)
        if let release = context.release, let info = context.info { release(info) }
        context.info = nil
    }

    /// A remote port is valid while somebody has its name.
    fileprivate var isValid: Bool {
        guard isLive else { return false }
        if !isRemote || MessagePipe.isServed(path) { return true }
        invalidate()
        return false
    }
}

/// Makes the local port of a name, which receives what is sent to it. Nil if
/// another program has the name. A program that has it already gets its port
/// back, and `shouldFreeInfo` is set, as `context` is not used then.
public func CFMessagePortCreateLocal(
    _ allocator: CFAllocator!, _ name: CFString!, _ callout: CFMessagePortCallBack!,
    _ context: UnsafeMutablePointer<CFMessagePortContext>!, _ shouldFreeInfo: UnsafeMutablePointer<DarwinBoolean>!
) -> CFMessagePort! {
    shouldFreeInfo?.pointee = true
    guard let name else { unimplemented("CFMessagePortCreateLocal without a name") }
    guard let (port, isNew) = CFMessagePort.local(name as String, callout, context?.pointee ?? CFMessagePortContext()) else {
        return nil
    }
    shouldFreeInfo?.pointee = DarwinBoolean(!isNew)
    return port
}

/// Finds the port of a name that a program of the same user has in this login
/// session. Nil if nobody has it.
public func CFMessagePortCreateRemote(_ allocator: CFAllocator!, _ name: CFString!) -> CFMessagePort! {
    guard let name, let path = MessagePipe.path(for: name as String), MessagePipe.isServed(path) else { return nil }
    return CFMessagePort(remote: name as String, path: path)
}

/// Whether a port sends.
public func CFMessagePortIsRemote(_ ms: CFMessagePort!) -> Bool {
    ms.isRemote
}

/// The name a port was made with.
public func CFMessagePortGetName(_ ms: CFMessagePort!) -> CFString! {
    ms.name as CFString
}

/// Gives the context a local port was made with.
public func CFMessagePortGetContext(_ ms: CFMessagePort!, _ context: UnsafeMutablePointer<CFMessagePortContext>!) {
    context.pointee = ms.context
}

/// Ends a port for good. The name of a local port is free again.
public func CFMessagePortInvalidate(_ ms: CFMessagePort!) {
    ms.invalidate()
}

/// Whether a port can still receive, or still has somebody to send to.
public func CFMessagePortIsValid(_ ms: CFMessagePort!) -> Bool {
    ms.isValid
}

/// The function called when a port becomes invalid.
public func CFMessagePortGetInvalidationCallBack(_ ms: CFMessagePort!) -> CFMessagePortInvalidationCallBack! {
    ms.invalidationCallBack
}

/// Sets the function called when a port becomes invalid, which is at once if
/// it is already.
public func CFMessagePortSetInvalidationCallBack(_ ms: CFMessagePort!, _ callout: CFMessagePortInvalidationCallBack!) {
    ms.setInvalidationCallBack(callout)
}

/// The run-loop source of a local port. Its messages are answered on the run
/// loops the source is added to, and wait until there is one.
public func CFMessagePortCreateRunLoopSource(
    _ allocator: CFAllocator!, _ local: CFMessagePort!, _ order: CFIndex
) -> CFRunLoopSource! {
    local.runLoopSource(order: order)
}

/// Sends a message to a remote port, and waits for the reply if `replyMode` is
/// given, while the calling thread's run loop runs in that mode.
///
/// The port's program takes the message even while it is busy: then the reply
/// is late (`kCFMessagePortReceiveTimeout`), and the message is answered once
/// the program can. A `sendTimeout` under a second counts as one, since a
/// program that is there needs a moment to take a message.
public func CFMessagePortSendRequest(
    _ remote: CFMessagePort!, _ msgid: Int32, _ data: CFData!, _ sendTimeout: CFTimeInterval, _ rcvTimeout: CFTimeInterval,
    _ replyMode: CFString!, _ returnData: UnsafeMutablePointer<Unmanaged<CFData>?>!
) -> Int32 {
    returnData?.pointee = nil
    guard remote.isLive else { return kCFMessagePortIsInvalid }
    if let data, data.length > Int(Int32.max) { return kCFMessagePortTransportError }
    let frame = MessageFrame(kind: replyMode == nil ? .message : .request, id: msgid, data: data.map { $0 as Data })
    let delivery = MessageDelivery(frame, to: remote.path)
    defer { delivery.cancel() }

    guard delivery.isTaken.wait(milliseconds: milliseconds(max(sendTimeout, 1))) else { return kCFMessagePortSendTimeout }
    if let replyMode, !delivery.isFinished.isSet {
        let mode = CFRunLoopMode(replyMode).foundation
        let start = ProcessInfo.processInfo.systemUptime
        while !delivery.isFinished.isSet {
            let left = rcvTimeout - (ProcessInfo.processInfo.systemUptime - start)
            guard left > 0 else { return kCFMessagePortReceiveTimeout }
            // The run loop cannot wait for the reply, so it is asked often. A
            // loop with nothing in this mode returns at once.
            let pause = min(left, 0.005)
            if !RunLoop.current.run(mode: mode, before: Date(timeIntervalSinceNow: pause)) {
                _ = delivery.isFinished.wait(milliseconds: milliseconds(pause))
            }
        }
    }
    switch delivery.failure {
    case .notThere:
        remote.invalidate()
        return kCFMessagePortIsInvalid
    case .wentAway:
        remote.invalidate()
        return kCFMessagePortBecameInvalidError
    case nil:
        returnData?.pointee = delivery.reply.map { Unmanaged.passRetained($0 as CFData) }
        return kCFMessagePortSuccess
    }
}

/// A time for Windows to wait. A long one is a wait without an end.
private func milliseconds(_ seconds: CFTimeInterval) -> DWORD {
    seconds < 4_000_000 ? DWORD((seconds * 1000).rounded(.up)) : INFINITE
}
