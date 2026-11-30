// Winsock, as the listener and the connection use it.
//
// Every socket this module makes is non-blocking and cannot be inherited by a
// child process: an app that starts helpers must not hand them its listening
// socket, or the port would stay taken after the app stops listening.
// Owner: work package 2.4.

import Foundation
import WinSDK

internal enum Winsock {
    /// `INVALID_SOCKET`, which the SDK defines with a cast the importer drops.
    static let invalid = SOCKET.max

    /// `SO_EXCLUSIVEADDRUSE`, defined as `~SO_REUSEADDR`.
    static let exclusiveAddressUse = ~Int32(SO_REUSEADDR)

    /// `FIONBIO`, defined with `_IOW`, which the importer drops.
    static let nonBlockingIO = Int32(bitPattern: 0x8004_667E)

    /// Starts Winsock once for the process. Winsock counts starts, and the
    /// module never calls `WSACleanup`: its sockets live as long as the app.
    static let started: Void = {
        var data = WSADATA()
        let result = WSAStartup(WORD(0x0202), &data)
        precondition(result == 0, "WSAStartup failed with \(result)")
    }()

    static var lastError: Int32 { WSAGetLastError() }

    /// A new non-blocking, non-inheritable socket.
    static func makeSocket(family: Int32, type: Int32, protocol: Int32) -> Result<SOCKET, NWError> {
        _ = started
        let flags = DWORD(WSA_FLAG_OVERLAPPED) | DWORD(WSA_FLAG_NO_HANDLE_INHERIT)
        let socket = WSASocketW(family, type, `protocol`, nil, 0, flags)
        guard socket != invalid else { return .failure(NWError(winsock: lastError)) }
        if let error = makeNonBlocking(socket) {
            closesocket(socket)
            return .failure(error)
        }
        return .success(socket)
    }

    /// Makes a socket non-blocking.
    static func makeNonBlocking(_ socket: SOCKET) -> NWError? {
        var on: u_long = 1
        return ioctlsocket(socket, nonBlockingIO, &on) == 0 ? nil : NWError(winsock: lastError)
    }

    /// Stops a socket being inherited. An accepted socket takes most of its
    /// properties from the listening socket, but Winsock does not document
    /// that this is one of them, so it is set again.
    static func makeNonInheritable(_ socket: SOCKET) {
        let handle = HANDLE(bitPattern: UInt(socket))
        _ = SetHandleInformation(handle, DWORD(HANDLE_FLAG_INHERIT), 0)
    }

    /// Sets an integer socket option.
    static func setOption(_ socket: SOCKET, level: Int32, name: Int32, value: Int32) -> NWError? {
        var value = value
        let result = withUnsafePointer(to: &value) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<Int32>.size) {
                setsockopt(socket, level, name, $0, Int32(MemoryLayout<Int32>.size))
            }
        }
        return result == 0 ? nil : NWError(winsock: lastError)
    }

    /// The error pending on a socket, which is how a failed connect reports.
    static func pendingError(_ socket: SOCKET) -> Int32 {
        var value: Int32 = 0
        var length = Int32(MemoryLayout<Int32>.size)
        let result = withUnsafeMutablePointer(to: &value) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<Int32>.size) {
                getsockopt(socket, SOL_SOCKET, SO_ERROR, $0, &length)
            }
        }
        return result == 0 ? value : lastError
    }

    /// Closes a socket so that the peer gets a reset instead of an orderly
    /// end, and unsent data is dropped: `SO_LINGER` on with a zero timeout.
    static func closeAbortively(_ socket: SOCKET) {
        var option = linger(l_onoff: 1, l_linger: 0)
        _ = withUnsafePointer(to: &option) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<linger>.size) {
                setsockopt(socket, SOL_SOCKET, SO_LINGER, $0, Int32(MemoryLayout<linger>.size))
            }
        }
        closesocket(socket)
    }

    /// The address a socket is bound to.
    static func localAddress(_ socket: SOCKET) -> SocketAddress? {
        var address = SocketAddress()
        var length = Int32(MemoryLayout<SOCKADDR_STORAGE>.size)
        let result = address.withMutableSockaddr { getsockname(socket, $0, &length) }
        guard result == 0 else { return nil }
        address.length = length
        return address
    }
}

/// A socket address, IPv4 or IPv6, in the form Winsock takes.
internal struct SocketAddress: CustomDebugStringConvertible {
    var storage = SOCKADDR_STORAGE()
    var length = Int32(0)

    init() {}

    init(ipv4 bytes: Data, port: UInt16) {
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_port = port.bigEndian
        withUnsafeMutableBytes(of: &address.sin_addr) { $0.copyBytes(from: bytes.prefix(4)) }
        set(address)
    }

    init(ipv6 bytes: Data, port: UInt16, scope: UInt32 = 0) {
        var address = sockaddr_in6()
        address.sin6_family = ADDRESS_FAMILY(AF_INET6)
        address.sin6_port = port.bigEndian
        withUnsafeMutableBytes(of: &address.sin6_addr) { $0.copyBytes(from: bytes.prefix(16)) }
        address.sin6_scope_id = scope
        set(address)
    }

    /// An address from a host that is an IP address, with a port.
    init?(host: NWEndpoint.Host, port: UInt16) {
        switch host {
        case .ipv4(let address): self.init(ipv4: address.rawValue, port: port)
        case .ipv6(let address): self.init(ipv6: address.rawValue, port: port, scope: UInt32(address.interface?.index ?? 0))
        case .name: return nil
        }
    }

    /// Copies an address Winsock returned.
    init?(_ pointer: UnsafePointer<sockaddr>, length: Int) {
        guard length > 0, length <= MemoryLayout<SOCKADDR_STORAGE>.size else { return nil }
        let family = Int32(pointer.pointee.sa_family)
        guard family == AF_INET || family == AF_INET6 else { return nil }
        withUnsafeMutableBytes(of: &storage) { $0.copyMemory(from: UnsafeRawBufferPointer(start: pointer, count: length)) }
        self.length = Int32(length)
    }

    private mutating func set<Address>(_ address: Address) {
        var address = address
        withUnsafeMutableBytes(of: &storage) { storage in
            withUnsafeBytes(of: &address) { storage.copyMemory(from: $0) }
        }
        length = Int32(MemoryLayout<Address>.size)
    }

    var family: Int32 { Int32(storage.ss_family) }

    var port: UInt16 {
        withUnsafeBytes(of: storage) { bytes in
            // The port sits at the same offset in both families.
            UInt16(bigEndian: bytes.load(fromByteOffset: 2, as: UInt16.self))
        }
    }

    /// The address bytes in network order: 4 for IPv4, 16 for IPv6.
    var addressBytes: Data {
        withUnsafeBytes(of: storage) { bytes in
            family == AF_INET ? Data(bytes[4..<8]) : Data(bytes[8..<24])
        }
    }

    /// The host part as Network's host type. An IPv4 address mapped into IPv6
    /// is reported as the IPv4 address it carries.
    var host: NWEndpoint.Host? {
        if family == AF_INET { return IPv4Address(addressBytes).map { .ipv4($0) } }
        guard let address = IPv6Address(addressBytes) else { return nil }
        if let mapped = address.asIPv4 { return .ipv4(mapped) }
        return .ipv6(address)
    }

    var endpoint: NWEndpoint? {
        guard let host, let port = NWEndpoint.Port(rawValue: port) else { return nil }
        return .hostPort(host: host, port: port)
    }

    /// Whether the address is a loopback address: 127.0.0.0/8, `::1`, or
    /// an IPv4 loopback address mapped into IPv6.
    var isLoopback: Bool {
        switch host {
        case .ipv4(let address): return address.isLoopback
        case .ipv6(let address): return address.isLoopback
        default: return false
        }
    }

    func withSockaddr<Result>(_ body: (UnsafePointer<sockaddr>, Int32) -> Result) -> Result {
        withUnsafeBytes(of: storage) { bytes in
            body(bytes.baseAddress!.assumingMemoryBound(to: sockaddr.self), length)
        }
    }

    mutating func withMutableSockaddr<Result>(_ body: (UnsafeMutablePointer<sockaddr>) -> Result) -> Result {
        withUnsafeMutableBytes(of: &storage) { bytes in
            body(bytes.baseAddress!.assumingMemoryBound(to: sockaddr.self))
        }
    }

    var debugDescription: String { endpoint?.debugDescription ?? "family \(family)" }
}

/// Name resolution with `GetAddrInfoW`. It blocks, so callers run it off the
/// I/O thread.
internal enum Resolver {
    /// kDNSServiceErr_NoSuchRecord, what Apple reports for a name that does not resolve.
    static let noSuchRecord: Int32 = -65554
    /// kDNSServiceErr_Unknown.
    static let unknown: Int32 = -65537

    /// The TCP addresses of `name`, in the order the system prefers them.
    static func resolve(_ name: String, port: UInt16) -> Result<[SocketAddress], NWError> {
        _ = Winsock.started
        var hints = ADDRINFOW()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP.rawValue
        var list: PADDRINFOW?
        let result = name.withCString(encodedAs: UTF16.self) { node in
            GetAddrInfoW(node, nil, &hints, &list)
        }
        guard result == 0 else {
            switch result {
            case WSAHOST_NOT_FOUND, WSANO_DATA: return .failure(.dns(noSuchRecord))
            default: return .failure(.dns(unknown))
            }
        }
        defer { FreeAddrInfoW(list) }
        var addresses: [SocketAddress] = []
        var entry = list
        while let current = entry {
            if let raw = current.pointee.ai_addr,
               var address = SocketAddress(UnsafePointer(raw), length: Int(current.pointee.ai_addrlen)) {
                address.setPort(port)
                addresses.append(address)
            }
            entry = current.pointee.ai_next
        }
        return addresses.isEmpty ? .failure(.dns(noSuchRecord)) : .success(addresses)
    }
}

extension SocketAddress {
    mutating func setPort(_ port: UInt16) {
        withUnsafeMutableBytes(of: &storage) { bytes in
            bytes.storeBytes(of: port.bigEndian, toByteOffset: 2, as: UInt16.self)
        }
    }
}

extension NWError {
    /// What a cancelled connection's pending receives and sends complete with.
    /// Apple's is `ECANCELED`; see `init(winsock:)` for why it is not here.
    internal static let cancelled = NWError(posixName: .ECANCELED)

    /// The error for a Winsock error code.
    internal init(winsock code: Int32) {
        self.init(posixName: PosixName(winsock: code))
    }

    /// The error for a POSIX error, by Darwin's name for it.
    ///
    /// Apple's `NWError.posix` carries Darwin's `POSIXErrorCode`, which has a
    /// case for every socket error. On Windows the type is the C runtime's,
    /// which stops at the classic codes: it has no `EADDRINUSE`, `ECANCELED`,
    /// `ECONNREFUSED` or `ECONNRESET`, and no raw value can stand for them,
    /// because it is a Swift enumeration. Until the general layer gives apps
    /// a Darwin-complete `POSIXErrorCode`, each socket error is reported as
    /// the nearest classic code, listed here; the Darwin name each stands for
    /// is the case of `PosixName`, so the table is the one place to change.
    internal init(posixName name: PosixName) {
        switch name {
        case .EINTR: self = .posix(.EINTR)
        case .EBADF: self = .posix(.EBADF)
        case .EACCES: self = .posix(.EACCES)
        case .EFAULT: self = .posix(.EFAULT)
        case .EINVAL: self = .posix(.EINVAL)
        case .EMFILE: self = .posix(.EMFILE)
        case .EAGAIN: self = .posix(.EAGAIN)
        case .ENAMETOOLONG: self = .posix(.ENAMETOOLONG)
        case .ENOMEM: self = .posix(.ENOMEM)
        case .EPIPE: self = .posix(.EPIPE)
        // Socket errors the C runtime's type cannot name.
        case .EADDRINUSE: self = .posix(.EBUSY)
        case .EADDRNOTAVAIL: self = .posix(.ENXIO)
        case .ECANCELED: self = .posix(.EINTR)
        case .ECONNREFUSED: self = .posix(.ENXIO)
        case .ECONNRESET, .ECONNABORTED, .ENOTCONN, .ESHUTDOWN: self = .posix(.EPIPE)
        case .ENOBUFS: self = .posix(.ENOMEM)
        case .EAFNOSUPPORT, .EPROTONOSUPPORT, .EOPNOTSUPP: self = .posix(.ENOSYS)
        case .EMSGSIZE: self = .posix(.E2BIG)
        case .ENOTSOCK: self = .posix(.EBADF)
        case .EISCONN, .EALREADY, .EINPROGRESS: self = .posix(.EBUSY)
        case .ETIMEDOUT, .ENETDOWN, .ENETUNREACH, .ENETRESET, .EHOSTDOWN, .EHOSTUNREACH, .EIO: self = .posix(.EIO)
        }
    }

    /// Darwin's names for the POSIX errors this module reports.
    internal enum PosixName: Equatable {
        case EINTR, EBADF, EACCES, EFAULT, EINVAL, EMFILE, EAGAIN, ENAMETOOLONG, ENOMEM, EPIPE, EIO
        case EADDRINUSE, EADDRNOTAVAIL, ECANCELED, ECONNREFUSED, ECONNRESET, ECONNABORTED, ENOTCONN, ESHUTDOWN
        case ENOBUFS, EAFNOSUPPORT, EPROTONOSUPPORT, EOPNOTSUPP, EMSGSIZE, ENOTSOCK, EISCONN, EALREADY, EINPROGRESS
        case ETIMEDOUT, ENETDOWN, ENETUNREACH, ENETRESET, EHOSTDOWN, EHOSTUNREACH

        /// The POSIX error a Winsock error corresponds to. Winsock numbers
        /// its errors as Berkeley sockets did, plus 10000.
        init(winsock code: Int32) {
            switch code {
            case WSAEINTR: self = .EINTR
            case WSAEBADF: self = .EBADF
            case WSAEACCES: self = .EACCES
            case WSAEFAULT: self = .EFAULT
            case WSAEINVAL: self = .EINVAL
            case WSAEMFILE: self = .EMFILE
            case WSAEWOULDBLOCK: self = .EAGAIN
            case WSAEINPROGRESS: self = .EINPROGRESS
            case WSAEALREADY: self = .EALREADY
            case WSAENOTSOCK: self = .ENOTSOCK
            case WSAEMSGSIZE: self = .EMSGSIZE
            case WSAEPROTONOSUPPORT, WSAESOCKTNOSUPPORT, WSAEPROTOTYPE, WSAENOPROTOOPT: self = .EPROTONOSUPPORT
            case WSAEOPNOTSUPP: self = .EOPNOTSUPP
            case WSAEAFNOSUPPORT, WSAEPFNOSUPPORT: self = .EAFNOSUPPORT
            case WSAEADDRINUSE: self = .EADDRINUSE
            case WSAEADDRNOTAVAIL: self = .EADDRNOTAVAIL
            case WSAENETDOWN: self = .ENETDOWN
            case WSAENETUNREACH: self = .ENETUNREACH
            case WSAENETRESET: self = .ENETRESET
            case WSAECONNABORTED: self = .ECONNABORTED
            case WSAECONNRESET: self = .ECONNRESET
            case WSAENOBUFS: self = .ENOBUFS
            case WSAEISCONN: self = .EISCONN
            case WSAENOTCONN: self = .ENOTCONN
            case WSAESHUTDOWN: self = .ESHUTDOWN
            case WSAETIMEDOUT: self = .ETIMEDOUT
            case WSAECONNREFUSED: self = .ECONNREFUSED
            case WSAENAMETOOLONG: self = .ENAMETOOLONG
            case WSAEHOSTDOWN: self = .EHOSTDOWN
            case WSAEHOSTUNREACH: self = .EHOSTUNREACH
            case WSAECANCELLED, WSA_E_CANCELLED, WSA_OPERATION_ABORTED: self = .ECANCELED
            case WSA_NOT_ENOUGH_MEMORY: self = .ENOMEM
            default: self = .EIO
            }
        }
    }
}
