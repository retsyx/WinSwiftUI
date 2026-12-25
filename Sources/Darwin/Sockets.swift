import WinSDK

// Sockets: `socket`, `connect`, `accept` and the rest, over Winsock.
// Docs/darwin-descriptors.md, "Sockets".
//
// A socket is an entry of the descriptor table like any other, so `read`,
// `write`, `close`, `fcntl`, `poll` and `fstat` take one. There are streams
// over IPv4 and nothing else: `socket` says so for any other kind.
//
// Winsock's own socket never blocks. A call that is to wait looks again when
// `WSAPoll` says so: that gives timeouts their POSIX meaning (Winsock's leave
// a socket unusable), makes `MSG_DONTWAIT` possible, and lets `close` on one
// thread end a call that waits on another.

// MARK: Types

/// An address family, as an address holds it.
public typealias sa_family_t = UInt8
/// The size of an address or of an option's value.
public typealias socklen_t = UInt32
/// An IPv4 address in network byte order.
public typealias in_addr_t = UInt32
/// A port in network byte order.
public typealias in_port_t = UInt16
/// Microseconds.
public typealias suseconds_t = Int32

/// A time in seconds and microseconds.
public struct timeval: Sendable, Hashable {
    public var tv_sec: Int
    public var tv_usec: suseconds_t
    /// Makes the structure as long as C has it, for `MemoryLayout.size`.
    private var padding: Int32 = 0

    public init() { self.init(tv_sec: 0, tv_usec: 0) }

    public init(tv_sec: Int, tv_usec: suseconds_t) {
        self.tv_sec = tv_sec
        self.tv_usec = tv_usec
    }
}

/// The address of a socket of any family: what the calls take and give, over
/// the storage of a `sockaddr_in`.
public struct sockaddr {
    public var sa_len: UInt8
    public var sa_family: sa_family_t
    public var sa_data: (CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar)

    public init() {
        self.init(sa_len: 0, sa_family: 0, sa_data: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    }

    public init(
        sa_len: UInt8, sa_family: sa_family_t,
        sa_data: (CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar)
    ) {
        self.sa_len = sa_len
        self.sa_family = sa_family
        self.sa_data = sa_data
    }
}

/// An IPv4 address.
public struct in_addr: Sendable, Hashable {
    /// In network byte order.
    public var s_addr: in_addr_t

    public init() { s_addr = 0 }
    public init(s_addr: in_addr_t) { self.s_addr = s_addr }
}

/// An IPv4 address and a port. The length is Darwin's: Winsock's address has
/// none, and what is written there does not matter to a call.
public struct sockaddr_in {
    public var sin_len: UInt8
    public var sin_family: sa_family_t
    /// In network byte order.
    public var sin_port: in_port_t
    public var sin_addr: in_addr
    public var sin_zero: (CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar)

    public init() {
        self.init(sin_len: 0, sin_family: 0, sin_port: 0, sin_addr: in_addr(), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
    }

    public init(
        sin_len: UInt8, sin_family: sa_family_t, sin_port: in_port_t, sin_addr: in_addr,
        sin_zero: (CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar)
    ) {
        self.sin_len = sin_len
        self.sin_family = sin_family
        self.sin_port = sin_port
        self.sin_addr = sin_addr
        self.sin_zero = sin_zero
    }
}

// MARK: Constants

public let AF_UNSPEC: Int32 = 0
/// Sockets in the file system. There are none here.
public let AF_UNIX: Int32 = 1
/// IPv4.
public let AF_INET: Int32 = 2
/// IPv6. There are no such sockets here; `NWConnection` and `NWListener` have them.
public let AF_INET6: Int32 = 30

/// A stream of bytes over a connection.
public let SOCK_STREAM: Int32 = 1
/// Datagrams. There are no such sockets here.
public let SOCK_DGRAM: Int32 = 2

public let IPPROTO_IP: Int32 = 0
public let IPPROTO_TCP: Int32 = 6
public let IPPROTO_UDP: Int32 = 17
/// Small writes are sent at once.
public let TCP_NODELAY: Int32 = 0x01

/// Every address of this computer.
public let INADDR_ANY: in_addr_t = 0
/// 127.0.0.1, in the computer's byte order.
public let INADDR_LOOPBACK: in_addr_t = 0x7F00_0001
/// What `inet_addr` gives for a text that is no address.
public let INADDR_NONE: in_addr_t = 0xFFFF_FFFF

/// Options of the socket itself.
public let SOL_SOCKET: Int32 = 0xFFFF
/// The socket listens.
public let SO_ACCEPTCONN: Int32 = 0x0002
/// `bind` may take a port that connections of an earlier socket still linger on.
public let SO_REUSEADDR: Int32 = 0x0004
/// An idle connection is tested now and then.
public let SO_KEEPALIVE: Int32 = 0x0008
/// The size of the send buffer.
public let SO_SNDBUF: Int32 = 0x1001
/// The size of the receive buffer.
public let SO_RCVBUF: Int32 = 0x1002
/// How long a send waits, a `timeval`; zero is for ever.
public let SO_SNDTIMEO: Int32 = 0x1005
/// How long a receive waits, a `timeval`; zero is for ever.
public let SO_RCVTIMEO: Int32 = 0x1006
/// The error pending on the socket, which reading it clears.
public let SO_ERROR: Int32 = 0x1007
/// The socket's type.
public let SO_TYPE: Int32 = 0x1008
/// Writing to a connection that has gone raises no `SIGPIPE`. Windows has no
/// such signal, so none is raised either way.
public let SO_NOSIGPIPE: Int32 = 0x1022

/// The most connections that wait to be accepted.
public let SOMAXCONN: Int32 = 128

/// The data stays to be received again.
public let MSG_PEEK: Int32 = 0x2
/// Waits until the buffer is full, or there will be no more.
public let MSG_WAITALL: Int32 = 0x40
/// The call does not wait, whatever the descriptor's flags.
public let MSG_DONTWAIT: Int32 = 0x80

public let SHUT_RD: Int32 = 0
public let SHUT_WR: Int32 = 1
public let SHUT_RDWR: Int32 = 2

// MARK: Making and connecting

/// Creates a socket. `AF_INET` and `SOCK_STREAM` are what there is: another
/// family fails with `EAFNOSUPPORT`, another type or protocol with
/// `EPROTONOSUPPORT`.
///
/// No child process inherits the socket, as none inherits any descriptor here.
@discardableResult
public func socket(_ domain: Int32, _ type: Int32, _ protocol: Int32) -> Int32 {
    guard domain == AF_INET else { return fail(EAFNOSUPPORT) }
    guard type == SOCK_STREAM, `protocol` == 0 || `protocol` == IPPROTO_TCP else { return fail(EPROTONOSUPPORT) }
    guard Winsock.started == 0 else { return fail(Winsock.errorNumber(Winsock.started)) }
    let flags = DWORD(WSA_FLAG_OVERLAPPED) | DWORD(WSA_FLAG_NO_HANDLE_INHERIT)
    let made = WSASocketW(WinSDK.AF_INET, WinSDK.SOCK_STREAM, 0, nil, 0, flags)
    guard made != Winsock.invalid else { return Winsock.failWithLastError() }
    return Winsock.insert(made, statusFlags: 0, options: SocketOptions())
}

/// Gives a socket its own address. Port 0 is any free port.
///
/// A port somebody listens on is taken (`EADDRINUSE`), with `SO_REUSEADDR`
/// too, as on a Mac; Windows' option of that name would let two share it.
@discardableResult
public func bind(_ socket: Int32, _ address: UnsafePointer<sockaddr>!, _ address_len: socklen_t) -> Int32 {
    withSocket(socket) { handle, options in
        guard let given = Winsock.address(address, address_len) else { return -1 }
        // Without this, another program could take the port over by asking
        // for Windows' SO_REUSEADDR. It also refuses a port that an earlier
        // socket's connections linger on, which SO_REUSEADDR is to allow.
        if !options.reusesAddress { Winsock.set(handle, WinSDK.SOL_SOCKET, Winsock.exclusiveAddressUse, 1) }
        return Winsock.with(given) { WinSDK.bind(handle, $0, $1) } == 0 ? 0 : Winsock.failWithLastError()
    }
}

/// Has a socket take connections, `backlog` of them before they are accepted.
/// It must have an address (`EDESTADDRREQ`).
@discardableResult
public func listen(_ socket: Int32, _ backlog: Int32) -> Int32 {
    withSocket(socket) { handle, _ in
        guard WinSDK.listen(handle, backlog < 0 ? SOMAXCONN : min(backlog, SOMAXCONN)) != 0 else { return 0 }
        guard WSAGetLastError() == WSAEINVAL, Winsock.name(of: handle, peer: false) == nil else { return Winsock.failWithLastError() }
        return fail(EDESTADDRREQ)
    }
}

/// Takes a connection that waits on a listening socket, or waits for one.
/// `address` receives where it comes from. The new socket has the listening
/// one's flags and options, as on BSD.
@discardableResult
public func accept(
    _ socket: Int32, _ address: UnsafeMutablePointer<sockaddr>!, _ address_len: UnsafeMutablePointer<socklen_t>!
) -> Int32 {
    guard let reference = findSocket(socket), let options = reference.file.socketOptions else { return -1 }
    return withExtendedLifetime(reference) {
        let file = reference.file
        while true {
            var peer = WinSDK.sockaddr_in(), length = Int32(MemoryLayout<WinSDK.sockaddr_in>.size)
            let accepted = withUnsafeMutablePointer(to: &peer) {
                $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) { WinSDK.accept(file.socket, $0, &length) }
            }
            if accepted != Winsock.invalid {
                Winsock.copy(peer, to: address, address_len)
                return Winsock.insert(accepted, statusFlags: file.description.statusFlags, options: SocketOptions(options))
            }
            let code = WSAGetLastError()
            guard code == WSAEWOULDBLOCK else {
                // Its peer gave the connection up before it was accepted.
                return fail(code == WSAECONNRESET ? ECONNABORTED : Winsock.errorNumber(code))
            }
            guard !file.description.isNonBlocking else { return fail(EAGAIN) }
            if let failure = file.waitForSocket(reading: true, until: nil) { return fail(failure) }
        }
    }
}

/// Connects a socket to an address, and waits until it is connected. One that
/// does not block fails with `EINPROGRESS`: `poll` says when it is writable,
/// and `SO_ERROR` whether it is connected.
@discardableResult
public func connect(_ socket: Int32, _ address: UnsafePointer<sockaddr>!, _ address_len: socklen_t) -> Int32 {
    guard let reference = findSocket(socket) else { return -1 }
    return withExtendedLifetime(reference) {
        let file = reference.file
        guard let given = Winsock.address(address, address_len) else { return -1 }
        // Windows asks a computer that refused a connection twice more, a
        // second in all. On this computer the first answer is the truth.
        if UInt32(bigEndian: given.sin_addr.S_un.S_addr) >> 24 == 127 { Winsock.takeFirstRefusal(file.socket) }
        if Winsock.with(given, { WinSDK.connect(file.socket, $0, $1) }) == 0 { return 0 }
        let code = WSAGetLastError()
        guard code == WSAEWOULDBLOCK else {
            // What Winsock says to a second call while the first is under way.
            return fail(code == WSAEINVAL && Winsock.name(of: file.socket, peer: false) != nil ? EALREADY : Winsock.errorNumber(code))
        }
        guard !file.description.isNonBlocking else { return fail(EINPROGRESS) }
        while true {
            // Older versions of WSAPoll do not report a connection that
            // failed, so the error is looked at whether or not it says so.
            let result = file.waitForSocket(reading: false, until: monotonicMilliseconds() + 50)
            if result == EBADF { return fail(EBADF) }
            let error = Winsock.option(file.socket, WinSDK.SOL_SOCKET, WinSDK.SO_ERROR) ?? WSAGetLastError()
            if error != 0 { return fail(Winsock.errorNumber(error)) }
            if result == nil { return 0 }
        }
    }
}

/// Ends one direction of a connection, or both.
@discardableResult
public func shutdown(_ socket: Int32, _ how: Int32) -> Int32 {
    withSocket(socket) { handle, _ in
        // Winsock numbers the directions as BSD does.
        guard how == SHUT_RD || how == SHUT_WR || how == SHUT_RDWR else { return fail(EINVAL) }
        return WinSDK.shutdown(handle, how) == 0 ? 0 : Winsock.failWithLastError()
    }
}

// MARK: Addresses

/// The address of a socket's own end: all zeros while it has none.
@discardableResult
public func getsockname(
    _ socket: Int32, _ address: UnsafeMutablePointer<sockaddr>!, _ address_len: UnsafeMutablePointer<socklen_t>!
) -> Int32 {
    withSocket(socket) { handle, _ in
        guard address != nil, address_len != nil else { return fail(EFAULT) }
        var unbound = WinSDK.sockaddr_in()
        unbound.sin_family = ADDRESS_FAMILY(WinSDK.AF_INET)
        guard let own = Winsock.name(of: handle, peer: false) ?? (WSAGetLastError() == WSAEINVAL ? unbound : nil) else {
            return Winsock.failWithLastError()
        }
        Winsock.copy(own, to: address, address_len)
        return 0
    }
}

/// The address of the other end of a connection.
@discardableResult
public func getpeername(
    _ socket: Int32, _ address: UnsafeMutablePointer<sockaddr>!, _ address_len: UnsafeMutablePointer<socklen_t>!
) -> Int32 {
    withSocket(socket) { handle, _ in
        guard address != nil, address_len != nil else { return fail(EFAULT) }
        guard let peer = Winsock.name(of: handle, peer: true) else { return Winsock.failWithLastError() }
        Winsock.copy(peer, to: address, address_len)
        return 0
    }
}

/// The IPv4 address a text such as `127.0.0.1` stands for, in network byte
/// order, or `INADDR_NONE`.
///
/// Each part is decimal, octal after `0` or hexadecimal after `0x`, and with
/// fewer than four parts the last fills the bytes that are left.
public func inet_addr(_ cp: UnsafePointer<CChar>!) -> in_addr_t {
    guard let cp else { return INADDR_NONE }
    // The address ends where white space begins.
    let text = String(cString: cp).prefix { !($0.isASCII && $0.isWhitespace) }
    let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { part -> UInt32? in
        let lower = part.lowercased()
        if lower.hasPrefix("0x") { return lower.count == 2 ? 0 : UInt32(lower.dropFirst(2), radix: 16) }
        guard part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return UInt32(part, radix: part.hasPrefix("0") ? 8 : 10)
    }
    guard (1...4).contains(parts.count), parts.allSatisfy({ $0 != nil }) else { return INADDR_NONE }
    let numbers = parts.compactMap { $0 }
    var value: UInt32 = 0
    for (index, number) in numbers.dropLast().enumerated() {
        guard number <= 0xFF else { return INADDR_NONE }
        value |= number << (24 - 8 * UInt32(index))
    }
    let last = numbers[numbers.count - 1], room = UInt64(1) << (8 * UInt64(5 - numbers.count))
    guard UInt64(last) < room else { return INADDR_NONE }
    return (value | last).bigEndian
}

// MARK: Sending and receiving

/// Sends bytes over a connection: all of them, or as many as there is room
/// for when it does not wait. Returns how many. `EPIPE` means that nobody
/// will receive them.
@discardableResult
public func send(_ socket: Int32, _ buffer: UnsafeRawPointer!, _ length: Int, _ flags: Int32) -> Int {
    guard length >= 0 else { return Int(fail(EINVAL)) }
    guard let reference = findSocket(socket) else { return -1 }
    return withExtendedLifetime(reference) { reference.file.send(buffer, length, flags) }
}

/// Receives up to `length` bytes, and returns how many: 0 when the other end
/// has sent its last. `EAGAIN` means that there was nothing in the time there
/// is (`SO_RCVTIMEO`), or at all when it does not wait.
@discardableResult
public func recv(_ socket: Int32, _ buffer: UnsafeMutableRawPointer!, _ length: Int, _ flags: Int32) -> Int {
    guard length >= 0 else { return Int(fail(EINVAL)) }
    guard let reference = findSocket(socket) else { return -1 }
    return withExtendedLifetime(reference) { reference.file.receive(buffer, length, flags) }
}

// MARK: Options

/// Sets one of the options above. Any other fails with `ENOPROTOOPT`.
@discardableResult
public func setsockopt(
    _ socket: Int32, _ level: Int32, _ option_name: Int32, _ option_value: UnsafeRawPointer!, _ option_len: socklen_t
) -> Int32 {
    withSocket(socket) { handle, options in
        guard let option_value else { return fail(EFAULT) }
        func number() -> Int32? {
            option_len >= socklen_t(MemoryLayout<Int32>.size) ? option_value.loadUnaligned(as: Int32.self) : nil
        }
        if level == SOL_SOCKET, option_name == SO_RCVTIMEO || option_name == SO_SNDTIMEO {
            guard option_len >= socklen_t(MemoryLayout<timeval>.size) else { return fail(EINVAL) }
            let time = option_value.loadUnaligned(as: timeval.self)
            guard time.tv_sec >= 0, time.tv_sec <= Int(Int32.max), (0..<1_000_000).contains(time.tv_usec) else { return fail(EDOM) }
            // A wait shorter than the clock tells is still a wait.
            let milliseconds = Int64(time.tv_sec) * 1000 + (Int64(time.tv_usec) + 999) / 1000
            if option_name == SO_RCVTIMEO { options.receiveTimeout = milliseconds } else { options.sendTimeout = milliseconds }
            return 0
        }
        switch (level, option_name) {
        case (SOL_SOCKET, SO_REUSEADDR):
            guard let number = number() else { return fail(EINVAL) }
            options.reusesAddress = number != 0
            return 0
        case (SOL_SOCKET, SO_NOSIGPIPE):
            guard let number = number() else { return fail(EINVAL) }
            options.raisesNoSignal = number != 0
            return 0
        case (SOL_SOCKET, SO_KEEPALIVE), (SOL_SOCKET, SO_SNDBUF), (SOL_SOCKET, SO_RCVBUF), (IPPROTO_TCP, TCP_NODELAY):
            guard let number = number() else { return fail(EINVAL) }
            // Winsock has these by the same numbers.
            return Winsock.set(handle, level, option_name, number) ? 0 : Winsock.failWithLastError()
        default:
            return fail(ENOPROTOOPT)
        }
    }
}

/// Reads one of the options above. Any other fails with `ENOPROTOOPT`.
@discardableResult
public func getsockopt(
    _ socket: Int32, _ level: Int32, _ option_name: Int32, _ option_value: UnsafeMutableRawPointer!,
    _ option_len: UnsafeMutablePointer<socklen_t>!
) -> Int32 {
    withSocket(socket) { handle, options in
        guard let option_value, let option_len else { return fail(EFAULT) }
        func give<Value>(_ value: Value) -> Int32 {
            let size = min(Int(option_len.pointee), MemoryLayout<Value>.size)
            withUnsafeBytes(of: value) { option_value.copyMemory(from: $0.baseAddress!, byteCount: size) }
            option_len.pointee = socklen_t(size)
            return 0
        }
        func time(_ milliseconds: Int64) -> timeval {
            timeval(tv_sec: Int(milliseconds / 1000), tv_usec: suseconds_t(milliseconds % 1000) * 1000)
        }
        switch (level, option_name) {
        case (SOL_SOCKET, SO_RCVTIMEO): return give(time(options.receiveTimeout))
        case (SOL_SOCKET, SO_SNDTIMEO): return give(time(options.sendTimeout))
        case (SOL_SOCKET, SO_REUSEADDR): return give(options.reusesAddress ? SO_REUSEADDR : 0)
        case (SOL_SOCKET, SO_NOSIGPIPE): return give(options.raisesNoSignal ? SO_NOSIGPIPE : 0)
        case (SOL_SOCKET, SO_TYPE): return give(SOCK_STREAM)
        case (SOL_SOCKET, SO_ERROR), (SOL_SOCKET, SO_ACCEPTCONN), (SOL_SOCKET, SO_KEEPALIVE), (SOL_SOCKET, SO_SNDBUF),
             (SOL_SOCKET, SO_RCVBUF), (IPPROTO_TCP, TCP_NODELAY):
            guard let value = Winsock.option(handle, level, option_name) else { return Winsock.failWithLastError() }
            return give(option_name == SO_ERROR && level == SOL_SOCKET && value != 0 ? Winsock.errorNumber(value) : value)
        default:
            return fail(ENOPROTOOPT)
        }
    }
}

// MARK: A socket in the descriptor table

/// The options this module carries out itself. Duplicates of a descriptor
/// share them, as they share the socket.
internal final class SocketOptions: @unchecked Sendable {
    private let lock = Lock()
    private var reuses = false
    private var silent = false
    private var receiving: Int64 = 0
    private var sending: Int64 = 0

    init() {}

    /// The options an accepted socket has from the listening one.
    init(_ other: SocketOptions) {
        reuses = other.reusesAddress
        silent = other.raisesNoSignal
        receiving = other.receiveTimeout
        sending = other.sendTimeout
    }

    var reusesAddress: Bool {
        get { lock.withLock { reuses } }
        set { lock.withLock { reuses = newValue } }
    }
    var raisesNoSignal: Bool {
        get { lock.withLock { silent } }
        set { lock.withLock { silent = newValue } }
    }
    /// In milliseconds; 0 is for ever.
    var receiveTimeout: Int64 {
        get { lock.withLock { receiving } }
        set { lock.withLock { receiving = newValue } }
    }
    var sendTimeout: Int64 {
        get { lock.withLock { sending } }
        set { lock.withLock { sending = newValue } }
    }
}

/// The entry of a descriptor that names a socket, or nil with `errno` set:
/// `EBADF`, or `ENOTSOCK` for a descriptor of something else.
private func findSocket(_ descriptor: Int32) -> Reference? {
    guard let reference = DescriptorTable.shared.find(descriptor) else { return nil }
    guard reference.file.kind == .socket else {
        errno = ENOTSOCK
        return nil
    }
    return reference
}

private func withSocket(_ descriptor: Int32, _ body: (SOCKET, SocketOptions) -> Int32) -> Int32 {
    guard let reference = findSocket(descriptor), let options = reference.file.socketOptions else { return -1 }
    return withExtendedLifetime(reference) { body(reference.file.socket, options) }
}

extension OpenFile {
    /// The Winsock socket of an entry of kind `socket`.
    var socket: SOCKET { SOCKET(UInt(bitPattern: handle)) }

    /// Closes a socket's handle, when its last reference goes.
    static func closeSocket(_ handle: HANDLE) { closesocket(SOCKET(UInt(bitPattern: handle))) }

    func send(_ buffer: UnsafeRawPointer?, _ count: Int, _ flags: Int32) -> Int {
        guard flags & ~MSG_DONTWAIT == 0 else { return Int(fail(EOPNOTSUPP)) }
        guard count > 0 else { return 0 }
        guard let bytes = buffer?.assumingMemoryBound(to: CChar.self) else { return Int(fail(EFAULT)) }
        let waits = flags & MSG_DONTWAIT == 0 && !description.isNonBlocking
        let limit = socketOptions?.sendTimeout ?? 0, deadline = limit > 0 ? monotonicMilliseconds() + limit : nil
        var sent = 0
        while true {
            let done = WinSDK.send(socket, bytes + sent, Int32(clamping: count - sent), 0)
            var failure: Int32
            if done >= 0 {
                sent += Int(done)
                // One that waits sends everything; another what there is room for.
                guard waits, sent < count else { return sent }
                continue
            }
            let code = WSAGetLastError()
            if code == WSAEWOULDBLOCK {
                failure = waits ? waitForSocket(reading: false, until: deadline) ?? 0 : EAGAIN
                if failure == 0 { continue }
            } else {
                // Nobody receives any more: this end was shut down, or the other is gone.
                failure = code == WSAESHUTDOWN || code == WSAECONNABORTED ? EPIPE : Winsock.errorNumber(code)
            }
            // What was sent is told first; the failure comes again.
            return sent > 0 ? sent : Int(fail(failure))
        }
    }

    func receive(_ buffer: UnsafeMutableRawPointer?, _ count: Int, _ flags: Int32) -> Int {
        guard flags & ~(MSG_DONTWAIT | MSG_PEEK | MSG_WAITALL) == 0 else { return Int(fail(EOPNOTSUPP)) }
        guard count > 0 else { return 0 }
        guard let bytes = buffer?.assumingMemoryBound(to: CChar.self) else { return Int(fail(EFAULT)) }
        let waits = flags & MSG_DONTWAIT == 0 && !description.isNonBlocking
        let peeks = flags & MSG_PEEK != 0
        let limit = socketOptions?.receiveTimeout ?? 0, deadline = limit > 0 ? monotonicMilliseconds() + limit : nil
        var received = 0
        while true {
            let done = WinSDK.recv(socket, bytes + received, Int32(clamping: count - received), peeks ? WinSDK.MSG_PEEK : 0)
            if done >= 0 {
                received += Int(done)
                guard done > 0, flags & MSG_WAITALL != 0, waits, !peeks, received < count else { return received }
                continue
            }
            let code = WSAGetLastError(), failure: Int32
            if code == WSAEWOULDBLOCK {
                failure = waits ? waitForSocket(reading: true, until: deadline) ?? 0 : EAGAIN
                if failure == 0 { continue }
            } else if code == WSAESHUTDOWN {
                // This end was shut down for receiving: nothing more comes.
                return received
            } else {
                failure = Winsock.errorNumber(code)
            }
            return received > 0 ? received : Int(fail(failure))
        }
    }

    /// Waits until the socket can be read or written, or has failed, which
    /// the call that follows finds out. Returns nil then, `EAGAIN` once
    /// `deadline` has passed, and `EBADF` when the descriptor was closed
    /// meanwhile.
    ///
    /// The wait looks up twenty times a second for that last case: Winsock
    /// has no safe way to close a socket another thread waits on.
    fileprivate func waitForSocket(reading: Bool, until deadline: Int64?) -> Int32? {
        while true {
            guard DescriptorTable.shared.isOpen(self) else { return EBADF }
            var pause: Int64 = 50
            if let deadline {
                let left = deadline - monotonicMilliseconds()
                guard left > 0 else { return EAGAIN }
                pause = min(pause, left)
            }
            let wanted = Int16(reading ? WinSDK.POLLRDNORM : WinSDK.POLLWRNORM)
            var item = WSAPOLLFD(fd: socket, events: wanted, revents: 0)
            guard WSAPoll(&item, 1, Int32(pause)) != 0 else { continue }
            if !reading, Int32(item.revents) == WinSDK.POLLHUP {
                // The other end has sent its last and there is no room to
                // send: Winsock reports the first at once, every time.
                Sleep(DWORD(min(pause, 10)))
            }
            return nil
        }
    }

    /// `poll` for a socket: a listening one can be read when a connection
    /// waits, a connecting one written once it is connected. One whose other
    /// end has sent its last can be read, and hung up.
    func socketReadiness(reading: Int32, writing: Int32) -> Int32 {
        var item = WSAPOLLFD(fd: socket, events: 0, revents: 0)
        if reading != 0 { item.events |= Int16(WinSDK.POLLRDNORM) }
        if writing != 0 { item.events |= Int16(WinSDK.POLLWRNORM) }
        guard WSAPoll(&item, 1, 0) > 0 else { return 0 }
        let found = Int32(item.revents)
        var result: Int32 = 0
        if found & (WinSDK.POLLRDNORM | WinSDK.POLLHUP | WinSDK.POLLERR) != 0 { result |= reading }
        if found & WinSDK.POLLWRNORM != 0 { result |= writing }
        if found & WinSDK.POLLHUP != 0 { result |= POLLHUP }
        if found & WinSDK.POLLERR != 0 { result |= POLLERR }
        return result
    }

    /// `fstat` for a socket. Its size is what there is to read.
    func socketStatus(into buf: UnsafeMutablePointer<stat>) -> Int32 {
        var result = stat()
        result.st_mode = S_IFSOCK | 0o666
        result.st_nlink = 1
        result.st_uid = getuid()
        result.st_blksize = 4096
        var available: u_long = 0
        // FIONREAD, which the importer drops.
        if ioctlsocket(socket, Int32(bitPattern: 0x4004_667F), &available) == 0 { result.st_size = off_t(available) }
        buf.pointee = result
        return 0
    }

    /// Another handle on the socket, for a duplicate descriptor. Winsock
    /// keeps count of its sockets, so `DuplicateHandle` is not for them.
    func duplicateSocket() -> HANDLE? {
        var information = WSAPROTOCOL_INFOW()
        guard WSADuplicateSocketW(socket, GetCurrentProcessId(), &information) == 0 else {
            errno = Winsock.errorNumber(WSAGetLastError())
            return nil
        }
        // FROM_PROTOCOL_INFO, -1, for each of the three.
        let made = WSASocketW(-1, -1, -1, &information, 0, DWORD(WSA_FLAG_OVERLAPPED) | DWORD(WSA_FLAG_NO_HANDLE_INHERIT))
        guard made != Winsock.invalid, let handle = HANDLE(bitPattern: UInt(made)) else {
            errno = Winsock.errorNumber(WSAGetLastError())
            return nil
        }
        return handle
    }
}

// MARK: Winsock

private enum Winsock {
    /// `INVALID_SOCKET`, which the SDK defines with a cast the importer drops.
    static let invalid = SOCKET.max
    /// `SO_EXCLUSIVEADDRUSE`, defined as `~SO_REUSEADDR`.
    static let exclusiveAddressUse = ~WinSDK.SO_REUSEADDR

    /// Starts Winsock, once, and gives its error or 0. Winsock counts its
    /// starts, so WSUNetwork's own does not matter to this one.
    static let started: Int32 = {
        var data = WSADATA()
        return WSAStartup(WORD(0x0202), &data)
    }()

    static func failWithLastError() -> Int32 { fail(errorNumber(WSAGetLastError())) }

    /// Puts a new Winsock socket into the table. Returns its descriptor, or
    /// -1 with `errno` set and the socket closed.
    static func insert(_ socket: SOCKET, statusFlags: Int32, options: SocketOptions) -> Int32 {
        guard let handle = HANDLE(bitPattern: UInt(socket)) else { return fail(ENOTSOCK) }
        // An accepted socket has the listening one's mode, but Winsock does
        // not say whether that includes whether it is inherited.
        SetHandleInformation(handle, DWORD(HANDLE_FLAG_INHERIT), 0)
        var on: u_long = 1
        // FIONBIO, which the importer drops.
        guard ioctlsocket(socket, Int32(bitPattern: 0x8004_667E), &on) == 0 else {
            let code = WSAGetLastError()
            closesocket(socket)
            return fail(errorNumber(code))
        }
        return DescriptorTable.shared.insert(
            OpenFile(handle: handle, kind: .socket, access: O_RDWR, description: Description(statusFlags: statusFlags),
                     socketOptions: options))
    }

    @discardableResult
    static func set(_ socket: SOCKET, _ level: Int32, _ name: Int32, _ value: Int32) -> Bool {
        withUnsafeBytes(of: value) {
            WinSDK.setsockopt(socket, level, name, $0.baseAddress!.assumingMemoryBound(to: CChar.self), Int32($0.count)) == 0
        }
    }

    /// An option's value. Some are one byte, which Winsock writes alone.
    static func option(_ socket: SOCKET, _ level: Int32, _ name: Int32) -> Int32? {
        var value: Int32 = 0, length = Int32(MemoryLayout<Int32>.size)
        let result = withUnsafeMutableBytes(of: &value) {
            WinSDK.getsockopt(socket, level, name, $0.baseAddress!.assumingMemoryBound(to: CChar.self), &length)
        }
        return result == 0 ? value : nil
    }

    /// Has a connection fail at the first refusal (`SIO_TCP_INITIAL_RTO`
    /// with no second try). Where Windows does not know this, the refusal
    /// comes later.
    static func takeFirstRefusal(_ socket: SOCKET) {
        // TCP_INITIAL_RTO_PARAMETERS: the first timeout, left as it is, and
        // the number of tries after the first, where 0xFE is none.
        var parameters: (USHORT, UCHAR, UCHAR) = (0xFFFF, 0xFE, 0)
        var written: DWORD = 0
        WSAIoctl(socket, 0x9800_0011, &parameters, DWORD(MemoryLayout.size(ofValue: parameters)), nil, 0, &written, nil, nil)
    }

    // MARK: Addresses

    /// An address as Winsock takes it, or nil with `errno` set.
    static func address(_ address: UnsafePointer<sockaddr>?, _ length: socklen_t) -> WinSDK.sockaddr_in? {
        guard let address else {
            errno = EFAULT
            return nil
        }
        guard length >= socklen_t(MemoryLayout<sockaddr_in>.size) else {
            errno = EINVAL
            return nil
        }
        let given = UnsafeRawPointer(address).loadUnaligned(as: sockaddr_in.self)
        guard Int32(given.sin_family) == AF_INET else {
            errno = EAFNOSUPPORT
            return nil
        }
        var result = WinSDK.sockaddr_in()
        result.sin_family = ADDRESS_FAMILY(WinSDK.AF_INET)
        result.sin_port = given.sin_port
        result.sin_addr.S_un.S_addr = given.sin_addr.s_addr
        return result
    }

    static func with<Result>(_ address: WinSDK.sockaddr_in, _ body: (UnsafePointer<WinSDK.sockaddr>, Int32) -> Result) -> Result {
        withUnsafePointer(to: address) {
            $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) { body($0, Int32(MemoryLayout<WinSDK.sockaddr_in>.size)) }
        }
    }

    /// Writes an address in Darwin's form, cut to the room there is.
    static func copy(
        _ address: WinSDK.sockaddr_in, to destination: UnsafeMutablePointer<sockaddr>?, _ length: UnsafeMutablePointer<socklen_t>?
    ) {
        guard let destination, let length else { return }
        var result = sockaddr_in()
        result.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        result.sin_family = sa_family_t(AF_INET)
        result.sin_port = address.sin_port
        result.sin_addr.s_addr = address.sin_addr.S_un.S_addr
        withUnsafeBytes(of: result) {
            UnsafeMutableRawPointer(destination).copyMemory(from: $0.baseAddress!, byteCount: min(Int(length.pointee), $0.count))
        }
        length.pointee = socklen_t(MemoryLayout<sockaddr_in>.size)
    }

    /// The address of a socket's own end or of its peer, or nil if it has none.
    static func name(of socket: SOCKET, peer: Bool) -> WinSDK.sockaddr_in? {
        var result = WinSDK.sockaddr_in(), length = Int32(MemoryLayout<WinSDK.sockaddr_in>.size)
        let status = withUnsafeMutablePointer(to: &result) {
            $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) {
                peer ? WinSDK.getpeername(socket, $0, &length) : WinSDK.getsockname(socket, $0, &length)
            }
        }
        return status == 0 ? result : nil
    }

    // MARK: Errors

    /// The error number for a Winsock error, which is Berkeley's plus 10000.
    static func errorNumber(_ code: Int32) -> Int32 {
        switch code {
        case WSAEINTR: return EINTR
        case WSAEBADF: return EBADF
        case WSAEACCES: return EACCES
        case WSAEFAULT: return EFAULT
        case WSAEINVAL: return EINVAL
        case WSAEMFILE: return EMFILE
        case WSAEWOULDBLOCK: return EAGAIN
        case WSAEINPROGRESS: return EINPROGRESS
        case WSAEALREADY: return EALREADY
        case WSAENOTSOCK: return ENOTSOCK
        case WSAEDESTADDRREQ: return EDESTADDRREQ
        case WSAEMSGSIZE: return EMSGSIZE
        case WSAENOPROTOOPT: return ENOPROTOOPT
        case WSAEPROTONOSUPPORT, WSAESOCKTNOSUPPORT, WSAEPROTOTYPE: return EPROTONOSUPPORT
        case WSAEOPNOTSUPP: return EOPNOTSUPP
        case WSAEAFNOSUPPORT, WSAEPFNOSUPPORT: return EAFNOSUPPORT
        case WSAEADDRINUSE: return EADDRINUSE
        case WSAEADDRNOTAVAIL: return EADDRNOTAVAIL
        case WSAENETDOWN, WSASYSNOTREADY: return ENETDOWN
        case WSAENETUNREACH: return ENETUNREACH
        case WSAENETRESET: return ENETRESET
        case WSAECONNABORTED: return ECONNABORTED
        case WSAECONNRESET: return ECONNRESET
        case WSAENOBUFS: return ENOBUFS
        case WSAEISCONN: return EISCONN
        case WSAENOTCONN: return ENOTCONN
        case WSAESHUTDOWN: return EPIPE
        case WSAETIMEDOUT: return ETIMEDOUT
        case WSAECONNREFUSED: return ECONNREFUSED
        case WSAEHOSTDOWN: return EHOSTDOWN
        case WSAEHOSTUNREACH: return EHOSTUNREACH
        case WSA_NOT_ENOUGH_MEMORY: return ENOMEM
        default: return EIO
        }
    }
}
