// What an `NWListener` does, over a listening Winsock TCP socket.
//
// Like the connection core: owned by the public object, held by the I/O
// thread while registered, callbacks enqueued in order on a serial queue
// that targets the app's queue and starts when `start(queue:)` returns.
// Owner: work package 2.4.

import Foundation
import ShimSupport
import WinSDK

internal final class ListenerCore: SocketChannel, @unchecked Sendable {
    /// An address to listen on.
    struct BindTarget: Equatable {
        var address: SocketAddress
        /// For the IPv6 wildcard only: accept IPv4 connections too.
        var dualStack = false

        static func == (left: BindTarget, right: BindTarget) -> Bool {
            left.dualStack == right.dualStack && left.address.family == right.address.family
                && left.address.addressBytes == right.address.addressBytes && left.address.port == right.address.port
        }
    }

    /// Where a listener binds, decided from its parameters.
    enum BindPlan: Equatable {
        case bind([BindTarget])
        case resolve(name: String, port: UInt16)
        case failure(NWError)
    }

    private enum Phase {
        case setup
        case resolving
        case bindPending([BindTarget])
        case listening
        case closed
    }

    /// How long accepting pauses after the system runs out of sockets or memory.
    private static let resourcePause: Int32 = 100

    private let lock = NSLock()
    let parameters: NWParameters
    private let requestedPort: NWEndpoint.Port

    private var socket = Winsock.invalid
    private var phase = Phase.setup
    private var _state: NWListener.State = .setup
    private var _port: NWEndpoint.Port?
    private var _queue: DispatchQueue?
    private var callbacks: DispatchQueue?
    private var registered = false
    private var cancelRequested = false
    private var abandoned = false
    private var paused = false

    private var _stateUpdateHandler: (@Sendable (NWListener.State) -> Void)?
    private var _newConnectionHandler: (@Sendable (NWConnection) -> Void)?
    private var _newConnectionLimit = NWListener.InfiniteConnectionLimit

    init(parameters: NWParameters, port: NWEndpoint.Port) {
        self.parameters = parameters
        requestedPort = port
    }

    deinit {
        if socket != Winsock.invalid { closesocket(socket) }
    }

    // MARK: - Properties

    var state: NWListener.State { lock.withLock { _state } }
    var port: NWEndpoint.Port? { lock.withLock { _port } }
    var queue: DispatchQueue? { lock.withLock { _queue } }

    /// The listening socket, for tests that look at it with Winsock.
    var currentSocket: SOCKET? { lock.withLock { socket == Winsock.invalid ? nil : socket } }

    var stateUpdateHandler: (@Sendable (NWListener.State) -> Void)? {
        get { lock.withLock { _stateUpdateHandler } }
        set { lock.withLock { _stateUpdateHandler = newValue } }
    }

    var newConnectionHandler: (@Sendable (NWConnection) -> Void)? {
        get { lock.withLock { _newConnectionHandler } }
        set { lock.withLock { _newConnectionHandler = newValue } }
    }

    var newConnectionLimit: Int {
        get { lock.withLock { _newConnectionLimit } }
        set {
            let wake = lock.withLock { () -> Bool in
                _newConnectionLimit = newValue
                return registered
            }
            if wake { SocketLoop.shared.wake() }
        }
    }

    // MARK: - Where to bind

    /// Where a listener with these parameters binds.
    ///
    /// A required local endpoint is bound exactly: `127.0.0.1` is that
    /// address and no other, and an IPv6 address does not take IPv4
    /// connections. Without one, the listener takes connections on every
    /// interface, IPv4 and IPv6, as Apple's does. A port given to the
    /// listener stands in for a zero port in the endpoint; two different
    /// non-zero ports are an error.
    static func plan(parameters: NWParameters, port requested: NWEndpoint.Port) -> BindPlan {
        guard let local = parameters.requiredLocalEndpoint else {
            return .bind([BindTarget(address: SocketAddress(ipv6: IPv6Address.any.rawValue, port: requested.rawValue),
                                     dualStack: true)])
        }
        guard case .hostPort(let host, let endpointPort) = local else {
            unimplemented("NWListener with a local endpoint that is not a host and port")
        }
        var port = endpointPort.rawValue
        if requested.rawValue != 0 {
            guard port == 0 || port == requested.rawValue else { return .failure(NWError(posixName: .EINVAL)) }
            port = requested.rawValue
        }
        if let address = SocketAddress(host: host, port: port) { return .bind([BindTarget(address: address)]) }
        guard case .name(let name, _) = host else { return .failure(NWError(posixName: .EINVAL)) }
        return .resolve(name: name, port: port)
    }

    // MARK: - The app's calls

    func start(queue: DispatchQueue) {
        ParameterSupport.check(parameters)
        let plan = ListenerCore.plan(parameters: parameters, port: requestedPort)
        var resolve: (name: String, port: UInt16)?
        let callbacks = DispatchQueue(label: "WSUNetwork.NWListener", attributes: .initiallyInactive, target: queue)
        let register = lock.withLock { () -> Bool in
            guard self.callbacks == nil, !cancelRequested else { return false }
            _queue = queue
            self.callbacks = callbacks
            switch plan {
            case .failure(let error):
                phase = .closed
                report(.failed(error))
                return false
            case .bind(let targets):
                phase = .bindPending(targets)
            case .resolve(let name, let port):
                phase = .resolving
                resolve = (name, port)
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

    func cancel() {
        finish(abandoning: false)
    }

    /// The public object is going away.
    func abandon() {
        finish(abandoning: true)
    }

    private func finish(abandoning: Bool) {
        let wake = lock.withLock { () -> Bool in
            guard !cancelRequested else { return false }
            cancelRequested = true
            abandoned = abandoning
            if registered { return true }
            // Never started, or failed: there is no socket.
            phase = .closed
            endReport()
            return false
        }
        if wake { SocketLoop.shared.wake() }
    }

    // MARK: - The I/O thread

    func prepare() -> SocketInterest {
        lock.withLock {
            if cancelRequested {
                if socket != Winsock.invalid {
                    closesocket(socket)
                    socket = Winsock.invalid
                }
                phase = .closed
                endReport()
                return leave()
            }
            if case .bindPending(let targets) = phase { bind(targets) }
            switch phase {
            case .listening:
                let accepting = _newConnectionLimit > 0 && !paused
                return SocketInterest(socket: socket, events: accepting ? SocketLoop.readable : 0,
                                      tick: paused ? ListenerCore.resourcePause : nil)
            case .closed:
                return leave()
            case .setup, .resolving, .bindPending:
                return .idle
            }
        }
    }

    func handle(_ events: Int16) {
        lock.withLock {
            guard case .listening = phase else { return }
            if events & SocketLoop.failed != 0 {
                let code = Winsock.pendingError(socket)
                fail(NWError(winsock: code != 0 ? code : WSAENETDOWN))
                return
            }
            if events & SocketLoop.readable != 0 { acceptPending() }
        }
    }

    func tick() {
        lock.withLock { paused = false }
    }

    // MARK: - Binding and accepting. Lock held.

    private func lookUp(_ name: String, port: UInt16) {
        DispatchQueue.global().async { [self] in
            let result = Resolver.resolve(name, port: port)
            lock.withLock {
                guard case .resolving = phase, !cancelRequested else { return }
                switch result {
                case .success(let addresses):
                    phase = .bindPending(addresses.map { BindTarget(address: $0) })
                case .failure(let error):
                    phase = .closed
                    report(.failed(error))
                }
            }
            SocketLoop.shared.wake()
        }
    }

    /// Binds the first target that can be bound, and listens.
    private func bind(_ targets: [BindTarget]) {
        var firstError: NWError?
        for target in targets {
            switch ListenerCore.listen(on: target, reuse: parameters.allowLocalEndpointReuse) {
            case .success(let listening):
                socket = listening
                if let bound = Winsock.localAddress(listening) { _port = NWEndpoint.Port(rawValue: bound.port) }
                phase = .listening
                report(.ready)
                return
            case .failure(let error):
                firstError = firstError ?? error
            }
        }
        // Apple's listener reports a port in use as failed, not waiting.
        phase = .closed
        report(.failed(firstError ?? NWError(posixName: .EINVAL)))
    }

    private static func listen(on target: BindTarget, reuse: Bool) -> Result<SOCKET, NWError> {
        var address = target.address
        var made = Winsock.makeSocket(family: address.family, type: SOCK_STREAM, protocol: IPPROTO_TCP.rawValue)
        if case .failure(let error) = made, target.dualStack, error == NWError(posixName: .EAFNOSUPPORT) {
            // No IPv6 on this machine: every interface means every IPv4 one.
            address = SocketAddress(ipv4: IPv4Address.any.rawValue, port: address.port)
            made = Winsock.makeSocket(family: AF_INET, type: SOCK_STREAM, protocol: IPPROTO_TCP.rawValue)
        }
        guard case .success(let socket) = made else { return made }
        func fail(_ error: NWError) -> Result<SOCKET, NWError> {
            closesocket(socket)
            return .failure(error)
        }
        if address.family == AF_INET6,
           let error = Winsock.setOption(socket, level: IPPROTO_IPV6.rawValue, name: IPV6_V6ONLY,
                                         value: target.dualStack ? 0 : 1) {
            return fail(error)
        }
        if let error = ParameterSupport.setAddressReuse(socket, allowed: reuse) { return fail(error) }
        guard address.withSockaddr({ WinSDK.bind(socket, $0, $1) }) == 0 else {
            // Windows refuses with "access denied" when the port is held
            // exclusively by another socket, or reserved by the system;
            // either way the port is in use, which is what macOS reports.
            let code = Winsock.lastError
            return fail(NWError(winsock: code == WSAEACCES ? WSAEADDRINUSE : code))
        }
        guard WinSDK.listen(socket, SOMAXCONN) == 0 else { return fail(NWError(winsock: Winsock.lastError)) }
        return .success(socket)
    }

    private func acceptPending() {
        while _newConnectionLimit > 0 {
            var peer = SocketAddress()
            var length = Int32(MemoryLayout<SOCKADDR_STORAGE>.size)
            let accepted = peer.withMutableSockaddr { accept(socket, $0, &length) }
            guard accepted != Winsock.invalid else {
                switch Winsock.lastError {
                case WSAEWOULDBLOCK:
                    return
                case WSAECONNRESET:
                    // The client gave up while it waited to be accepted.
                    continue
                case WSAEMFILE, WSAENOBUFS:
                    // Out of sockets or memory: the socket stays readable,
                    // so waiting on it again at once would spin.
                    paused = true
                    return
                default:
                    return
                }
            }
            peer.length = length
            Winsock.makeNonInheritable(accepted)
            guard Winsock.makeNonBlocking(accepted) == nil, let endpoint = peer.endpoint,
                  !parameters.acceptLocalOnly || ListenerCore.isLocal(peer: peer, on: accepted) else {
                closesocket(accepted)
                continue
            }
            let connection = NWConnection(accepted: accepted, endpoint: endpoint, parameters: parameters.copy())
            if _newConnectionLimit != NWListener.InfiniteConnectionLimit { _newConnectionLimit -= 1 }
            callbacks?.async { [self] in
                let handler = lock.withLock { cancelRequested ? nil : _newConnectionHandler }
                if let handler { handler(connection) } else { connection.cancel() }
            }
        }
    }

    /// Whether a peer is on this machine: a loopback address, or the very
    /// address the connection arrived on, which is what a connection from
    /// this machine to one of its own addresses looks like.
    static func isLocal(peer: SocketAddress, on socket: SOCKET) -> Bool {
        if peer.isLoopback { return true }
        guard let local = Winsock.localAddress(socket) else { return false }
        return local.host == peer.host
    }

    private func fail(_ error: NWError) {
        if socket != Winsock.invalid {
            closesocket(socket)
            socket = Winsock.invalid
        }
        phase = .closed
        report(.failed(error))
    }

    private func leave() -> SocketInterest {
        registered = false
        return .finished
    }

    // MARK: - Callbacks. Lock held.

    /// Reports the end of a cancel: `.cancelled`, unless the listener was
    /// never started or its owner is gone.
    private func endReport() {
        if abandoned, let callbacks {
            // Released on the app's queue, so that nothing the handlers
            // hold is torn down on the I/O thread.
            let handlers: [Any?] = [_stateUpdateHandler, _newConnectionHandler]
            _stateUpdateHandler = nil
            _newConnectionHandler = nil
            callbacks.async { withExtendedLifetime(handlers) {} }
        }
        if callbacks == nil || abandoned {
            _state = .cancelled
        } else {
            report(.cancelled)
        }
    }

    private func report(_ state: NWListener.State) {
        _state = state
        callbacks?.async { [self] in
            let handler = lock.withLock { _stateUpdateHandler }
            handler?(state)
            if state == .cancelled {
                lock.withLock {
                    _stateUpdateHandler = nil
                    _newConnectionHandler = nil
                }
            }
        }
    }
}

/// What the parameters ask for that this module does and does not do.
internal enum ParameterSupport {
    /// Traps on what is not implemented: UDP, and restricting or excluding
    /// interfaces. The service class is a scheduling hint, and proxies and
    /// peer-to-peer interfaces are never used, so those need nothing.
    static func check(_ parameters: NWParameters) {
        if parameters.transport == .udp { unimplemented("NWParameters.udp for a listener or connection") }
        if parameters.requiredInterfaceType != .other || parameters.requiredInterface != nil {
            unimplemented("NWParameters.requiredInterfaceType and requiredInterface")
        }
        if !(parameters.prohibitedInterfaceTypes ?? []).isEmpty || !(parameters.prohibitedInterfaces ?? []).isEmpty {
            unimplemented("NWParameters.prohibitedInterfaceTypes and prohibitedInterfaces")
        }
    }

    /// Sets how a socket shares its local address and port.
    ///
    /// Without reuse the socket takes the port exclusively, so that no
    /// other socket, in this process or another, can bind the same address
    /// and port while it is open, even one that asks to share; a port
    /// already taken is an error the app sees.
    ///
    /// With reuse it sets `SO_REUSEADDR`, which on Windows is not the BSD
    /// option of that name: it lets this socket bind an address and port
    /// another socket is actively using, and then which of them gets each
    /// incoming connection is undefined. So it is set only when the app
    /// asked for reuse.
    static func setAddressReuse(_ socket: SOCKET, allowed: Bool) -> NWError? {
        let option = allowed ? SO_REUSEADDR : Winsock.exclusiveAddressUse
        return Winsock.setOption(socket, level: SOL_SOCKET, name: option, value: 1)
    }
}
