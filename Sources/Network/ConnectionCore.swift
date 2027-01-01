// What an `NWConnection` does, over a Winsock TCP socket.
//
// The public object owns this core; the I/O thread holds it while it is
// registered. The core never holds the public object, so an app that drops
// its last reference without cancelling still gets its socket closed: the
// public object's `deinit` asks for it.
//
// Every callback goes through `callbacks`, a serial queue that targets the
// queue the app passed to `start(queue:)`, and is enqueued while `lock` is
// held, so callbacks run in the order the core decided on them, one at a
// time, and never on the I/O thread. The queue is created inactive and
// activated as `start` returns, so nothing runs before that.
// Owner: work package 2.4.

import Foundation
import ShimSupport
import WinSDK

internal final class ConnectionCore: SocketChannel, @unchecked Sendable {
    typealias ReceiveCompletion = @Sendable (Data?, NWConnection.ContentContext?, Bool, NWError?) -> Void

    private struct Receive {
        let minimum: Int
        let maximum: Int
        let completion: ReceiveCompletion
    }

    private struct Send {
        let bytes: Data
        var offset = 0
        /// The last bytes of the final message: the write side closes after them.
        let closesWrite: Bool
        let completion: NWConnection.SendCompletion
    }

    private enum Phase {
        /// Not started, or an accepted connection the app has not started.
        case setup
        /// Looking up a host name, off the I/O thread.
        case resolving
        /// The I/O thread should try these addresses in order.
        case connectPending([SocketAddress], NWError?)
        /// The socket is connecting; the rest are tried if it fails.
        case connecting([SocketAddress], NWError?)
        /// Connected.
        case established
        /// No address could be reached. Apple's connection waits for the
        /// network to change and tries again; this one waits for `cancel()`.
        case waiting
        /// The socket is closed, after a failure or a cancel.
        case closed
    }

    private enum Cancel {
        case graceful
        case force
        /// The public object went away without cancelling.
        case abandoned
    }

    private static let chunkSize = 64 * 1024
    /// How often a channel whose peer hung up retries a blocked write.
    private static let hungUpRetry: Int32 = 10

    private let lock = NSLock()
    let endpoint: NWEndpoint
    let parameters: NWParameters
    private let inbound: Bool

    private var socket = Winsock.invalid
    private var phase: Phase
    private var _state: NWConnection.State = .setup
    private var _queue: DispatchQueue?
    private var callbacks: DispatchQueue?
    /// Whether the I/O thread holds this core. Once it does, only it closes the socket.
    private var registered = false
    private var cancel: Cancel?
    /// Whether the cancel has been carried out: socket closed, end reported.
    private var cancelProcessed = false
    private var failure: NWError?

    private var receives: [Receive] = []
    private var sends: [Send] = []
    private var received = ByteQueue()
    private var endOfStream = false
    private var writeClosed = false
    /// The peer has closed its side, so the socket is no longer waited on.
    private var peerHungUp = false
    /// The app queued a send or receive since the I/O thread last looked.
    private var dirty = false

    private var _stateUpdateHandler: (@Sendable (NWConnection.State) -> Void)?
    private var _viabilityUpdateHandler: (@Sendable (Bool) -> Void)?
    private var _betterPathUpdateHandler: (@Sendable (Bool) -> Void)?

    /// An outbound connection to `endpoint`.
    init(endpoint: NWEndpoint, parameters: NWParameters) {
        self.endpoint = endpoint
        self.parameters = parameters
        inbound = false
        phase = .setup
    }

    /// A connection a listener accepted, connected but not started.
    init(accepted socket: SOCKET, endpoint: NWEndpoint, parameters: NWParameters) {
        self.endpoint = endpoint
        self.parameters = parameters
        self.socket = socket
        inbound = true
        phase = .setup
    }

    deinit {
        // Only reached with a socket if a path below forgot one.
        if socket != Winsock.invalid { closesocket(socket) }
    }

    // MARK: - Properties

    var state: NWConnection.State { lock.withLock { _state } }
    var queue: DispatchQueue? { lock.withLock { _queue } }

    /// The socket, for tests that look at it with Winsock.
    var currentSocket: SOCKET? { lock.withLock { socket == Winsock.invalid ? nil : socket } }

    var stateUpdateHandler: (@Sendable (NWConnection.State) -> Void)? {
        get { lock.withLock { _stateUpdateHandler } }
        set { lock.withLock { _stateUpdateHandler = newValue } }
    }

    var viabilityUpdateHandler: (@Sendable (Bool) -> Void)? {
        get { lock.withLock { _viabilityUpdateHandler } }
        set { lock.withLock { _viabilityUpdateHandler = newValue } }
    }

    var betterPathUpdateHandler: (@Sendable (Bool) -> Void)? {
        get { lock.withLock { _betterPathUpdateHandler } }
        set { lock.withLock { _betterPathUpdateHandler = newValue } }
    }

    // MARK: - The app's calls

    func start(queue: DispatchQueue) {
        ParameterSupport.check(parameters)
        var target: (host: NWEndpoint.Host, port: UInt16)?
        if !inbound {
            guard case .hostPort(let host, let port) = endpoint else {
                unimplemented("NWConnection to a Bonjour service, Unix socket or URL endpoint")
            }
            target = (host, port.rawValue)
        }
        var resolve: (name: String, port: UInt16)?
        let callbacks = DispatchQueue(label: "WSUNetwork.NWConnection", attributes: .initiallyInactive, target: queue)
        let register = lock.withLock { () -> Bool in
            // Starting twice, or after a cancel, does nothing.
            guard self.callbacks == nil, cancel == nil else { return false }
            _queue = queue
            self.callbacks = callbacks
            report(.preparing)
            if inbound {
                phase = .established
                report(.ready)
            } else if let target {
                if let address = SocketAddress(host: target.host, port: target.port) {
                    phase = .connectPending([address], nil)
                } else if case .name(let name, _) = target.host {
                    phase = .resolving
                    resolve = (name, target.port)
                }
            }
            registered = true
            return true
        }
        if register {
            SocketLoop.shared.register(self)
            if let resolve { lookUp(resolve.name, port: resolve.port) }
        }
        callbacks.activate()
    }

    func cancel(force: Bool) {
        finish(force ? .force : .graceful)
    }

    /// The public object is going away.
    func abandon() {
        finish(.abandoned)
    }

    private func finish(_ kind: Cancel) {
        var dropped: [Any] = []
        let wake = lock.withLock { () -> Bool in
            if cancel == .graceful, kind == .force, !cancelProcessed {
                // Not carried out yet: the forced cancel takes its place.
                cancel = .force
                return false
            }
            guard cancel == nil else { return false }
            cancel = kind
            if registered { return true }
            // Not started, or already off the I/O thread: nobody else uses the socket.
            dropped = closeAndFlush(kind, error: .cancelled)
            return false
        }
        _ = dropped
        if wake { SocketLoop.shared.wake() }
    }

    func receive(minimum: Int, maximum: Int, completion: @escaping ReceiveCompletion) {
        let wake = lock.withLock { () -> Bool in
            let receive = Receive(minimum: minimum, maximum: maximum, completion: completion)
            if case .closed = phase {
                deliver(receive, data: nil, isComplete: false, error: failure ?? .cancelled)
                return false
            }
            if cancel != nil {
                deliver(receive, data: nil, isComplete: false, error: .cancelled)
                return false
            }
            receives.append(receive)
            dirty = true
            return registered
        }
        if wake { SocketLoop.shared.wake() }
    }

    func send(_ bytes: Data, closesWrite: Bool, completion: NWConnection.SendCompletion) {
        let wake = lock.withLock { () -> Bool in
            if case .closed = phase {
                complete(completion, error: failure ?? .cancelled)
                return false
            }
            if cancel != nil {
                complete(completion, error: .cancelled)
                return false
            }
            if writeClosed || sends.contains(where: \.closesWrite) {
                // The final message has been sent; nothing can follow it.
                complete(completion, error: NWError(posixName: .EPIPE))
                return false
            }
            sends.append(Send(bytes: bytes, closesWrite: closesWrite, completion: completion))
            dirty = true
            return registered
        }
        if wake { SocketLoop.shared.wake() }
    }

    // MARK: - The I/O thread

    func prepare() -> SocketInterest {
        lock.withLock {
            if let cancel, !cancelProcessed {
                _ = closeAndFlush(cancel, error: .cancelled)
            }
            if case .connectPending(let addresses, let error) = phase {
                connect(to: addresses, firstError: error)
            }
            switch phase {
            case .connecting:
                return SocketInterest(socket: socket, events: SocketLoop.writable)
            case .established:
                if dirty { pump(read: true, write: true) }
                guard case .established = phase else { return leave() }
                if peerHungUp {
                    return SocketInterest(tick: sends.isEmpty ? nil : ConnectionCore.hungUpRetry)
                }
                var events: Int16 = 0
                if needsData { events |= SocketLoop.readable }
                if !sends.isEmpty { events |= SocketLoop.writable }
                // Waited on even with no events, to hear of a reset.
                return SocketInterest(socket: socket, events: events)
            case .closed:
                return leave()
            case .setup, .resolving, .connectPending, .waiting:
                return .idle
            }
        }
    }

    func handle(_ events: Int16) {
        lock.withLock {
            switch phase {
            case .connecting(let rest, let firstError):
                let code = Winsock.pendingError(socket)
                if code != 0 || events & (SocketLoop.failed | SocketLoop.hungUp) != 0 {
                    // Writable is reported alongside a failure; the pending error decides.
                    closesocket(socket)
                    socket = Winsock.invalid
                    let error = NWError(winsock: code != 0 ? code : WSAECONNREFUSED)
                    phase = .connectPending(rest, firstError ?? error)
                } else if events & SocketLoop.writable != 0 {
                    phase = .established
                    report(.ready)
                    pump(read: true, write: true)
                }
            case .established:
                if events & SocketLoop.failed != 0 {
                    // Read what the system kept, which reports the error.
                    readAvailable()
                    if case .established = phase {
                        let code = Winsock.pendingError(socket)
                        fail(NWError(winsock: code != 0 ? code : WSAECONNRESET))
                    }
                    return
                }
                if events & SocketLoop.hungUp != 0 { peerHungUp = true }
                pump(read: events & (SocketLoop.readable | SocketLoop.hungUp) != 0,
                     write: events & (SocketLoop.writable | SocketLoop.hungUp) != 0)
            default:
                break
            }
        }
    }

    func tick() {
        lock.withLock {
            guard case .established = phase, peerHungUp else { return }
            pump(read: true, write: true)
        }
    }

    // MARK: - Connecting

    private func lookUp(_ name: String, port: UInt16) {
        DispatchQueue.global().async { [self] in
            let result = Resolver.resolve(name, port: port)
            lock.withLock {
                guard case .resolving = phase, cancel == nil else { return }
                switch result {
                case .success(let addresses):
                    phase = .connectPending(addresses, nil)
                case .failure(let error):
                    phase = .waiting
                    report(.waiting(error))
                }
            }
            SocketLoop.shared.wake()
        }
    }

    /// Tries each address until one connects or is connecting. Lock held.
    private func connect(to addresses: [SocketAddress], firstError: NWError?) {
        var remaining = addresses[...]
        var firstError = firstError
        while let address = remaining.popFirst() {
            let made: SOCKET
            switch Winsock.makeSocket(family: address.family, type: SOCK_STREAM, protocol: IPPROTO_TCP.rawValue) {
            case .success(let socket): made = socket
            case .failure(let error):
                firstError = firstError ?? error
                continue
            }
            if let error = bindLocalEndpoint(made, family: address.family) {
                closesocket(made)
                firstError = firstError ?? error
                continue
            }
            if address.withSockaddr({ WinSDK.connect(made, $0, $1) }) == 0 {
                socket = made
                phase = .established
                report(.ready)
                return
            }
            let code = Winsock.lastError
            if code == WSAEWOULDBLOCK {
                socket = made
                phase = .connecting(Array(remaining), firstError)
                return
            }
            closesocket(made)
            firstError = firstError ?? NWError(winsock: code)
        }
        // Apple's connection reports an unreachable or refusing peer as
        // waiting, not failed.
        phase = .waiting
        report(.waiting(firstError ?? NWError(posixName: .ECONNREFUSED)))
    }

    /// Binds an outbound socket to the parameters' local endpoint, if any.
    private func bindLocalEndpoint(_ socket: SOCKET, family: Int32) -> NWError? {
        guard let local = parameters.requiredLocalEndpoint else { return nil }
        guard case .hostPort(let host, let port) = local, let address = SocketAddress(host: host, port: port.rawValue) else {
            unimplemented("NWConnection with a local endpoint that is not an IP address and port")
        }
        guard address.family == family else { return NWError(posixName: .EAFNOSUPPORT) }
        if let error = ParameterSupport.setAddressReuse(socket, allowed: parameters.allowLocalEndpointReuse) { return error }
        if family == AF_INET6,
           let error = Winsock.setOption(socket, level: IPPROTO_IPV6.rawValue, name: IPV6_V6ONLY, value: 1) {
            return error
        }
        return address.withSockaddr { bind(socket, $0, $1) } == 0 ? nil : NWError(winsock: Winsock.lastError)
    }

    // MARK: - Moving data. Lock held for all of these.

    private var isClosed: Bool {
        if case .closed = phase { return true }
        return false
    }

    /// Whether the first receive needs more bytes than are buffered.
    private var needsData: Bool {
        guard let first = receives.first, !endOfStream else { return false }
        return received.count < ConnectionCore.effectiveMinimum(first)
    }

    private static func effectiveMinimum(_ receive: Receive) -> Int {
        max(1, min(receive.minimum, max(1, receive.maximum)))
    }

    private func pump(read: Bool, write: Bool) {
        dirty = false
        if write || !sends.isEmpty { writePending() }
        guard case .established = phase else { return }
        if read || needsData { readAvailable() }
        guard case .established = phase else { return }
        deliverReceives()
    }

    private func writePending() {
        while !sends.isEmpty {
            let remaining = sends[0].bytes.count - sends[0].offset
            if remaining > 0 {
                let sent = sends[0].bytes.withUnsafeBytes { bytes -> Int32 in
                    let start = bytes.baseAddress!.advanced(by: sends[0].offset).assumingMemoryBound(to: CChar.self)
                    // A piece at a time. Winsock takes the whole of what it is
                    // handed, however large, while its buffer has any room,
                    // and the send would be reported as processed although
                    // the peer reads nothing of it. A Mac's stack takes what
                    // its socket buffer holds and no more, and an app tells
                    // from a send that does not complete that its peer has
                    // stopped reading.
                    return WinSDK.send(socket, start, Int32(min(remaining, ConnectionCore.chunkSize)), 0)
                }
                if sent == SOCKET_ERROR {
                    let code = Winsock.lastError
                    if code == WSAEWOULDBLOCK { return }
                    fail(NWError(winsock: code))
                    return
                }
                sends[0].offset += Int(sent)
                if Int(sent) < remaining { continue }
            }
            let done = sends.removeFirst()
            if done.closesWrite {
                shutdown(socket, Int32(SD_SEND))
                writeClosed = true
            }
            complete(done.completion, error: nil)
        }
    }

    /// Reads until the first receive has enough, the system has nothing more,
    /// or the stream ends.
    private func readAvailable() {
        while !endOfStream {
            var chunk = Data(count: ConnectionCore.chunkSize)
            let count = chunk.withUnsafeMutableBytes { bytes in
                recv(socket, bytes.baseAddress!.assumingMemoryBound(to: CChar.self), Int32(bytes.count), 0)
            }
            if count == SOCKET_ERROR {
                let code = Winsock.lastError
                if code == WSAEWOULDBLOCK { return }
                fail(NWError(winsock: code))
                return
            }
            if count == 0 {
                endOfStream = true
                return
            }
            chunk.count = Int(count)
            received.append(chunk)
            if !needsData { return }
        }
    }

    private func deliverReceives() {
        while let first = receives.first {
            let minimum = ConnectionCore.effectiveMinimum(first)
            guard received.count >= minimum || endOfStream else { return }
            receives.removeFirst()
            let count = min(received.count, max(1, first.maximum))
            let data = count > 0 ? received.take(count) : nil
            deliver(first, data: data, isComplete: endOfStream && received.isEmpty, error: nil)
        }
    }

    /// Ends the connection with an error, which every pending call hears.
    private func fail(_ error: NWError) {
        guard !isClosed else { return }
        _ = closeAndFlush(nil, error: error)
    }

    /// Closes the socket, completes every pending call with `error`, and
    /// reports the end: `.cancelled` for a cancel, `.failed` for an error.
    /// Returns closures that could not be delivered, to be released by the
    /// caller once the lock is no longer held.
    private func closeAndFlush(_ kind: Cancel?, error: NWError) -> [Any] {
        if socket != Winsock.invalid {
            if kind == .force { Winsock.closeAbortively(socket) } else { closesocket(socket) }
            socket = Winsock.invalid
        }
        phase = .closed
        if kind == nil { failure = error } else { cancelProcessed = true }
        let pendingReceives = receives
        let pendingSends = sends
        receives.removeAll()
        sends.removeAll()
        guard callbacks != nil else {
            // Never started: there is no queue to tell.
            if kind != nil { _state = .cancelled }
            return pendingReceives.map(\.completion) + pendingSends.map(\.completion)
        }
        for (index, receive) in pendingReceives.enumerated() {
            // Bytes already received go with the error to the first receive.
            let count = index == 0 && kind == nil ? min(received.count, max(1, receive.maximum)) : 0
            deliver(receive, data: count > 0 ? received.take(count) : nil, isComplete: false, error: error)
        }
        for send in pendingSends { complete(send.completion, error: error) }
        switch kind {
        case .graceful, .force: report(.cancelled)
        case .abandoned:
            _state = .cancelled
            // Released on the app's queue, so that nothing the handlers
            // hold is torn down on the I/O thread.
            let handlers: [Any?] = [_stateUpdateHandler, _viabilityUpdateHandler, _betterPathUpdateHandler]
            _stateUpdateHandler = nil
            _viabilityUpdateHandler = nil
            _betterPathUpdateHandler = nil
            callbacks?.async { withExtendedLifetime(handlers) {} }
        case nil: report(.failed(error))
        }
        return []
    }

    /// Leaves the I/O thread. Lock held.
    private func leave() -> SocketInterest {
        registered = false
        return .finished
    }

    // MARK: - Callbacks. Lock held.

    private func report(_ state: NWConnection.State) {
        _state = state
        callbacks?.async { [self] in
            let handler = lock.withLock { _stateUpdateHandler }
            handler?(state)
            if state == .cancelled {
                // Apple releases a cancelled connection's handlers, which
                // breaks the cycle when a handler captures its connection.
                lock.withLock {
                    _stateUpdateHandler = nil
                    _viabilityUpdateHandler = nil
                    _betterPathUpdateHandler = nil
                }
            }
        }
    }

    private func deliver(_ receive: Receive, data: Data?, isComplete: Bool, error: NWError?) {
        let context: NWConnection.ContentContext? = error == nil || data != nil ? .defaultStream : nil
        let completion = receive.completion
        callbacks?.async { completion(data, context, isComplete, error) }
    }

    private func complete(_ completion: NWConnection.SendCompletion, error: NWError?) {
        guard case .contentProcessed(let handler) = completion else { return }
        callbacks?.async { handler(error) }
    }
}

/// Bytes received and not yet handed to the app.
internal struct ByteQueue {
    private var chunks: [Data] = []
    private var offset = 0
    private(set) var count = 0

    var isEmpty: Bool { count == 0 }

    mutating func append(_ data: Data) {
        guard !data.isEmpty else { return }
        chunks.append(data)
        count += data.count
    }

    /// Removes and returns the first `wanted` bytes; `wanted` is at most `count`.
    mutating func take(_ wanted: Int) -> Data {
        precondition(wanted <= count)
        if offset == 0, let first = chunks.first, first.count == wanted {
            chunks.removeFirst()
            count -= wanted
            return first
        }
        var result = Data(capacity: wanted)
        var needed = wanted
        while needed > 0 {
            let chunk = chunks[0]
            let start = chunk.startIndex + offset
            let taken = min(chunk.count - offset, needed)
            result.append(chunk[start..<(start + taken)])
            needed -= taken
            offset += taken
            if offset == chunk.count {
                chunks.removeFirst()
                offset = 0
            }
        }
        count -= wanted
        return result
    }
}
