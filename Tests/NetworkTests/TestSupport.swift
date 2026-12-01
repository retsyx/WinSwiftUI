import Foundation
import WinSDK
@testable import WSUNetwork
import XCTest

/// Values collected from callbacks, which a test can wait on.
final class Log<Value>: @unchecked Sendable {
    private let condition = NSCondition()
    private var values: [Value] = []

    func append(_ value: Value) {
        condition.lock()
        values.append(value)
        condition.broadcast()
        condition.unlock()
    }

    var all: [Value] {
        condition.lock()
        defer { condition.unlock() }
        return values
    }

    /// Forgets the values, dropping the log's references to them.
    func removeAllForTesting() {
        condition.lock()
        values.removeAll()
        condition.unlock()
    }

    /// Waits until `predicate` holds for the values so far, or the time runs out.
    @discardableResult
    func wait(timeout: TimeInterval = 10, until predicate: ([Value]) -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        condition.lock()
        defer { condition.unlock() }
        while !predicate(values) {
            if !condition.wait(until: deadline) { return predicate(values) }
        }
        return true
    }

    /// Waits until there are at least `count` values.
    @discardableResult
    func wait(count: Int, timeout: TimeInterval = 10) -> Bool {
        wait(timeout: timeout) { $0.count >= count }
    }
}

/// A serial queue that callbacks are checked to run on.
final class CallbackQueue: @unchecked Sendable {
    private static let key = DispatchSpecificKey<String>()
    let queue: DispatchQueue
    let name: String
    private let offQueue = Log<String>()

    init(_ name: String = "callbacks") {
        self.name = name + "." + UUID().uuidString
        queue = DispatchQueue(label: self.name)
        queue.setSpecific(key: CallbackQueue.key, value: self.name)
    }

    /// Records a callback that is not running on this queue.
    func check(_ what: String) {
        if DispatchQueue.getSpecific(key: CallbackQueue.key) != name { offQueue.append(what) }
    }

    var callbacksOffQueue: [String] { offQueue.all }
}

enum Raw {
    static let loopback = IPv4Address.loopback.rawValue

    /// A blocking TCP socket, with receives that give up after `timeout` seconds.
    static func makeSocket(family: Int32 = AF_INET, timeout: Int32 = 10) -> SOCKET {
        _ = Winsock.started
        let made = socket(family, SOCK_STREAM, IPPROTO_TCP.rawValue)
        precondition(made != Winsock.invalid)
        _ = Winsock.setOption(made, level: SOL_SOCKET, name: SO_RCVTIMEO, value: timeout * 1000)
        return made
    }

    static func address(_ port: UInt16, ipv4 bytes: Data = loopback) -> SocketAddress {
        SocketAddress(ipv4: bytes, port: port)
    }

    /// Connects a blocking socket; returns the Winsock error, or 0.
    static func connect(_ socket: SOCKET, to address: SocketAddress) -> Int32 {
        address.withSockaddr { WinSDK.connect(socket, $0, $1) } == 0 ? 0 : WSAGetLastError()
    }

    static func connected(to port: UInt16) throws -> SOCKET {
        let socket = makeSocket()
        let error = connect(socket, to: address(port))
        guard error == 0 else {
            closesocket(socket)
            throw NSError(domain: "Winsock", code: Int(error))
        }
        return socket
    }

    static func bind(_ socket: SOCKET, to address: SocketAddress) -> Int32 {
        address.withSockaddr { WinSDK.bind(socket, $0, $1) } == 0 ? 0 : WSAGetLastError()
    }

    /// A blocking listening socket on the loopback address, on a port the system chooses.
    static func listening() -> (socket: SOCKET, port: UInt16) {
        let socket = makeSocket()
        precondition(bind(socket, to: address(0)) == 0)
        precondition(WinSDK.listen(socket, 16) == 0)
        return (socket, Winsock.localAddress(socket)!.port)
    }

    static func accept(_ listening: SOCKET) -> SOCKET {
        let accepted = WinSDK.accept(listening, nil, nil)
        precondition(accepted != Winsock.invalid, "accept failed: \(WSAGetLastError())")
        _ = Winsock.setOption(accepted, level: SOL_SOCKET, name: SO_RCVTIMEO, value: 10_000)
        return accepted
    }

    static func send(_ socket: SOCKET, _ data: Data) {
        var offset = 0
        while offset < data.count {
            let sent = data.withUnsafeBytes { bytes in
                WinSDK.send(socket, bytes.baseAddress!.advanced(by: offset).assumingMemoryBound(to: CChar.self),
                            Int32(data.count - offset), 0)
            }
            precondition(sent > 0, "send failed: \(WSAGetLastError())")
            offset += Int(sent)
        }
    }

    /// One receive: some bytes, empty at the end of the stream, nil on an error.
    static func receive(_ socket: SOCKET, maximum: Int = 65_536) -> Data? {
        var buffer = [UInt8](repeating: 0, count: maximum)
        let count = buffer.withUnsafeMutableBytes { bytes in
            recv(socket, bytes.baseAddress!.assumingMemoryBound(to: CChar.self), Int32(maximum), 0)
        }
        return count < 0 ? nil : Data(buffer[0..<Int(count)])
    }

    /// Everything up to the end of the stream; nil on an error.
    static func receiveAll(_ socket: SOCKET) -> Data? {
        var all = Data()
        while true {
            guard let chunk = receive(socket) else { return nil }
            if chunk.isEmpty { return all }
            all.append(chunk)
        }
    }

    static func shutdownSending(_ socket: SOCKET) {
        WinSDK.shutdown(socket, Int32(SD_SEND))
    }

    /// Tries to connect without the system's usual retries of a refused
    /// attempt, which take two seconds; returns the Winsock error, or 0.
    static func probe(_ address: SocketAddress) -> Int32 {
        let socket = makeSocket(family: address.family)
        defer { closesocket(socket) }
        // SIO_TCP_INITIAL_RTO with TCP_INITIAL_RTO_NO_SYN_RETRANSMISSIONS.
        var parameters: (UInt16, UInt8, UInt8) = (0xFFFF, 0xFE, 0)
        var returned: DWORD = 0
        _ = WSAIoctl(socket, DWORD(0x9800_0011), &parameters, 4, nil, 0, &returned, nil, nil)
        return connect(socket, to: address)
    }

    /// The machine's own addresses other than loopback, as `GetAddrInfoW` gives them for its name.
    static func machineAddresses(port: UInt16) -> [SocketAddress] {
        var name = [UInt16](repeating: 0, count: 256)
        var size = DWORD(name.count)
        guard GetComputerNameExW(ComputerNamePhysicalDnsHostname, &name, &size) else { return [] }
        let host = String(decoding: name[0..<Int(size)], as: UTF16.self)
        guard case .success(let addresses) = Resolver.resolve(host, port: port) else { return [] }
        return addresses.filter { !$0.isLoopback }
    }

    static func isInheritable(_ socket: SOCKET) -> Bool {
        var flags: DWORD = 0
        precondition(GetHandleInformation(HANDLE(bitPattern: UInt(socket)), &flags))
        return flags & DWORD(HANDLE_FLAG_INHERIT) != 0
    }

    /// Seconds of processor time the process has used, kernel and user.
    static var processorTime: Double {
        var creation = FILETIME(), exit = FILETIME(), kernel = FILETIME(), user = FILETIME()
        GetProcessTimes(GetCurrentProcess(), &creation, &exit, &kernel, &user)
        func seconds(_ time: FILETIME) -> Double {
            Double(UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime)) / 10_000_000
        }
        return seconds(kernel) + seconds(user)
    }

    static var handleCount: Int {
        var count: DWORD = 0
        GetProcessHandleCount(GetCurrentProcess(), &count)
        return Int(count)
    }
}

extension NWParameters {
    /// TCP on the loopback address, as LAD's server asks for it.
    static func loopback(port: UInt16 = 0, reuse: Bool = false) -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        parameters.allowLocalEndpointReuse = reuse
        return parameters
    }
}

/// A listener on the loopback address with its callbacks logged.
final class LoggedListener: @unchecked Sendable {
    let listener: NWListener
    let states = Log<NWListener.State>()
    /// Each new connection, with its states logged from before it starts.
    let accepted = Log<LoggedConnection>()
    let callbacks: CallbackQueue

    /// `accept` runs for each new connection on the callback queue; by
    /// default the connection is started there.
    init(port: UInt16 = 0, reuse: Bool = false, callbacks: CallbackQueue = CallbackQueue(),
         accept: (@Sendable (NWConnection, DispatchQueue) -> Void)? = nil) throws {
        self.callbacks = callbacks
        listener = try NWListener(using: .loopback(port: port, reuse: reuse))
        listener.stateUpdateHandler = { [states, callbacks] state in
            callbacks.check("listener state \(state)")
            states.append(state)
        }
        listener.newConnectionHandler = { [accepted, callbacks] connection in
            callbacks.check("new connection")
            let logged = LoggedConnection(connection, callbacks: callbacks)
            if let accept { accept(connection, callbacks.queue) } else { connection.start(queue: callbacks.queue) }
            accepted.append(logged)
        }
    }

    /// The accepted connections.
    var connections: [NWConnection] { accepted.all.map(\.connection) }

    func start() {
        listener.start(queue: callbacks.queue)
    }

    /// Starts and waits for the first state after `setup`.
    func startAndWait() -> NWListener.State? {
        start()
        states.wait(count: 1)
        return states.all.first
    }

    var port: UInt16 { listener.port?.rawValue ?? 0 }

    func cancelAndWait() {
        listener.cancel()
        XCTAssertTrue(states.wait { $0.last == .cancelled }, "The listener never reported cancelled.")
    }
}

/// A connection with its states logged.
final class LoggedConnection: @unchecked Sendable {
    let connection: NWConnection
    let states = Log<NWConnection.State>()
    let callbacks: CallbackQueue

    init(_ connection: NWConnection, callbacks: CallbackQueue = CallbackQueue()) {
        self.connection = connection
        self.callbacks = callbacks
        connection.stateUpdateHandler = { [states, callbacks] state in
            callbacks.check("connection state \(state)")
            states.append(state)
        }
    }

    convenience init(port: UInt16, callbacks: CallbackQueue = CallbackQueue()) {
        self.init(NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp),
                  callbacks: callbacks)
    }

    func start() {
        connection.start(queue: callbacks.queue)
    }

    func waitReady() -> Bool {
        states.wait { $0.contains(.ready) || $0.contains { if case .failed = $0 { return true }; return false } }
        return states.all.contains(.ready)
    }

    /// One receive, waited for.
    func receive(minimum: Int = 1, maximum: Int = 65_536, timeout: TimeInterval = 10) -> Received? {
        let log = Log<Received>()
        connection.receive(minimumIncompleteLength: minimum, maximumLength: maximum) { [callbacks] data, _, complete, error in
            callbacks.check("receive")
            log.append(Received(data: data, isComplete: complete, error: error))
        }
        log.wait(count: 1, timeout: timeout)
        return log.all.first
    }

    /// Sends and waits for the send to be processed; returns its error.
    @discardableResult
    func send(_ data: Data, final: Bool = false) -> NWError? {
        let log = Log<NWError?>()
        connection.send(content: data, contentContext: final ? .finalMessage : .defaultMessage, isComplete: true,
                        completion: .contentProcessed { [callbacks] error in
                            callbacks.check("send")
                            log.append(error)
                        })
        XCTAssertTrue(log.wait(count: 1), "The send never completed.")
        return log.all.first ?? nil
    }

    func cancelAndWait() {
        connection.cancel()
        XCTAssertTrue(states.wait { $0.last == .cancelled }, "The connection never reported cancelled.")
    }
}

struct Received {
    var data: Data?
    var isComplete: Bool
    var error: NWError?
}

/// Bytes that are easy to check: each one depends on its position.
func pattern(_ count: Int, seed: UInt32 = 7) -> Data {
    var state = seed
    var bytes = [UInt8](repeating: 0, count: count)
    for index in 0..<count {
        state = state &* 1_103_515_245 &+ 12_345
        bytes[index] = UInt8(truncatingIfNeeded: state >> 16)
    }
    return Data(bytes)
}
