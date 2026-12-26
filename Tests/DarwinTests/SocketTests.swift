import Foundation
import WSUDarwin
import XCTest

/// Sockets: Docs/darwin-descriptors.md, "Sockets". Both ends are the test's
/// own, or a Python process's it started, and every address is 127.0.0.1
/// with a port the system chose.
final class SocketTests: DarwinTestCase {
    private let addressLength = socklen_t(MemoryLayout<sockaddr_in>.size)

    private func address(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }

    private func with<Result>(_ address: sockaddr_in, _ body: (UnsafePointer<sockaddr>) -> Result) -> Result {
        withUnsafePointer(to: address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1, body) }
    }

    /// The port of a socket's own end, or of its peer.
    private func port(_ descriptor: Int32, peer: Bool = false) -> UInt16 {
        var address = sockaddr_in(), length = addressLength
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                peer ? getpeername(descriptor, $0, &length) : getsockname(descriptor, $0, &length)
            }
        }
        XCTAssertEqual(result, 0, "errno \(errno)")
        XCTAssertEqual(length, addressLength)
        XCTAssertEqual(address.sin_len, 16)
        XCTAssertEqual(address.sin_family, sa_family_t(AF_INET))
        return UInt16(bigEndian: address.sin_port)
    }

    /// A listening socket with a port of its own.
    private func makeListener(backlog: Int32 = SOMAXCONN) -> Int32 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        XCTAssertEqual(with(address(port: 0)) { bind(descriptor, $0, addressLength) }, 0, "errno \(errno)")
        XCTAssertEqual(listen(descriptor, backlog), 0, "errno \(errno)")
        return descriptor
    }

    private func connect(_ descriptor: Int32, port: UInt16) -> Int32 {
        with(address(port: port)) { WSUDarwin.connect(descriptor, $0, addressLength) }
    }

    /// The two ends of a connection.
    private func makeConnection() -> (client: Int32, server: Int32) {
        let listener = makeListener()
        defer { close(listener) }
        let client = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertEqual(connect(client, port: port(listener)), 0, "errno \(errno)")
        let server = accept(listener, nil, nil)
        XCTAssertGreaterThanOrEqual(server, 0, "errno \(errno)")
        return (client, server)
    }

    private func text(_ descriptor: Int32, _ flags: Int32 = 0, count: Int = 100) -> String? {
        var buffer = [UInt8](repeating: 0, count: count)
        let received = recv(descriptor, &buffer, count, flags)
        return received < 0 ? nil : String(decoding: buffer[..<received], as: UTF8.self)
    }

    private func setTimeout(_ descriptor: Int32, _ option: Int32, milliseconds: Int32) {
        var time = timeval(tv_sec: Int(milliseconds / 1000), tv_usec: milliseconds % 1000 * 1000)
        XCTAssertEqual(setsockopt(descriptor, SOL_SOCKET, option, &time, socklen_t(MemoryLayout<timeval>.size)), 0)
    }

    private func value(_ descriptor: Int32, _ level: Int32, _ option: Int32) -> Int32? {
        var value: Int32 = -1, length = socklen_t(4)
        guard getsockopt(descriptor, level, option, &value, &length) == 0 else { return nil }
        XCTAssertEqual(length, 4)
        return value
    }

    func testAnAddressIsLaidOutAsDarwins() {
        XCTAssertEqual(MemoryLayout<sockaddr>.size, 16)
        XCTAssertEqual(MemoryLayout<sockaddr_in>.size, 16)
        XCTAssertEqual(MemoryLayout<sockaddr_in>.offset(of: \.sin_family), 1)
        XCTAssertEqual(MemoryLayout<sockaddr_in>.offset(of: \.sin_port), 2)
        XCTAssertEqual(MemoryLayout<sockaddr_in>.offset(of: \.sin_addr), 4)
        XCTAssertEqual(MemoryLayout<timeval>.size, 16)
        XCTAssertEqual(inet_addr("127.0.0.1"), INADDR_LOOPBACK.bigEndian)
        XCTAssertEqual(inet_addr("1.2.3.4"), UInt32(0x0102_0304).bigEndian)
        XCTAssertEqual(inet_addr("0x7f.1"), INADDR_LOOPBACK.bigEndian)
        XCTAssertEqual(inet_addr("10.1.0400"), UInt32(0x0A01_0100).bigEndian)
        for wrong in ["", "1.2.3.4.5", "256.0.0.1", "1..2", "localhost", "1.2.3.-4", "09.0.0.1"] {
            XCTAssertEqual(inet_addr(wrong), INADDR_NONE, wrong)
        }
    }

    func testBytesGoBothWaysUntilOneEndIsDone() {
        let listener = makeListener()
        defer { close(listener) }
        XCTAssertNotEqual(port(listener), 0)
        let client = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(client) }
        XCTAssertEqual(port(client), 0, "it has no address yet")
        XCTAssertEqual(connect(client, port: port(listener)), 0)
        assertFails(connect(client, port: port(listener)), WSUDarwin.EISCONN)

        var from = sockaddr_in(), length = addressLength
        let server = withUnsafeMutablePointer(to: &from) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(listener, $0, &length) }
        }
        defer { close(server) }
        XCTAssertGreaterThanOrEqual(server, 0)
        XCTAssertEqual(UInt16(bigEndian: from.sin_port), port(client))
        XCTAssertEqual(from.sin_addr.s_addr, inet_addr("127.0.0.1"))
        XCTAssertEqual(port(server, peer: true), port(client))
        XCTAssertEqual(port(client, peer: true), port(listener))

        XCTAssertEqual(send(client, "hello", 5, 0), 5)
        XCTAssertEqual(text(server, MSG_PEEK), "hello")
        XCTAssertEqual(text(server), "hello")
        XCTAssertEqual(writeAll(server, "read and write"), 14)
        XCTAssertEqual(text(client, MSG_WAITALL, count: 4), "read")
        var rest = [UInt8](repeating: 0, count: 100)
        XCTAssertEqual(read(client, &rest, 100), 10)

        // Its last has been sent; it can still receive.
        XCTAssertEqual(shutdown(client, SHUT_WR), 0)
        XCTAssertEqual(text(server), "")
        assertFails(send(client, "x", 1, 0), EPIPE)
        assertFails(write(client, "x", 1), EPIPE)
        XCTAssertEqual(send(server, "bye", 3, 0), 3)
        XCTAssertEqual(text(client), "bye")
        assertFails(shutdown(client, 3), EINVAL)
    }

    func testMoreThanTheBuffersHoldIsSentWhole() {
        let (client, server) = makeConnection()
        defer { close(client); close(server) }
        let bytes = (0..<20_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) }
        let sent = expectation(description: "everything was sent")
        DispatchQueue.global().async {
            XCTAssertEqual(send(client, bytes, bytes.count, 0), bytes.count)
            shutdown(client, SHUT_WR)
            sent.fulfill()
        }
        var received: [UInt8] = [], buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = recv(server, &buffer, buffer.count, 0)
            guard count > 0 else {
                XCTAssertEqual(count, 0, "errno \(errno)")
                break
            }
            received += buffer[..<count]
        }
        wait(for: [sent], timeout: 10)
        XCTAssertTrue(received == bytes)
    }

    func testATimeoutEndsAWaitAndNothingElse() {
        let (client, server) = makeConnection()
        defer { close(client); close(server) }
        setTimeout(client, SO_RCVTIMEO, milliseconds: 1_200)
        var time = timeval(), length = socklen_t(MemoryLayout<timeval>.size)
        XCTAssertEqual(getsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &time, &length), 0)
        XCTAssertEqual(time, timeval(tv_sec: 1, tv_usec: 200_000))

        setTimeout(client, SO_RCVTIMEO, milliseconds: 120)
        let start = ContinuousClock.now
        XCTAssertNil(text(client))
        XCTAssertEqual(errno, EAGAIN)
        let waited = ContinuousClock.now - start
        XCTAssertGreaterThan(waited, .milliseconds(100))
        XCTAssertLessThan(waited, .seconds(5))
        // The connection is as good as before.
        XCTAssertEqual(send(server, "late", 4, 0), 4)
        XCTAssertEqual(text(client), "late")

        // Nobody reads, so the buffers fill, and what was sent is told.
        setTimeout(client, SO_SNDTIMEO, milliseconds: 100)
        let block = [UInt8](repeating: 7, count: 1_000_000)
        var result = 0, total = 0
        for _ in 0..<200 {
            result = send(client, block, block.count, 0)
            guard result > 0 else { break }
            total += result
        }
        assertFails(result, EAGAIN)
        XCTAssertGreaterThan(total, 0)

        var wrong = timeval(tv_sec: 0, tv_usec: 1_000_000)
        assertFails(setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &wrong, length), WSUDarwin.EDOM)
    }

    func testOneThatDoesNotBlock() {
        let listener = makeListener(backlog: 64)
        defer { close(listener) }
        XCTAssertEqual(fcntl(listener, F_SETFL, O_NONBLOCK), 0)
        XCTAssertEqual(fcntl(listener, F_GETFL), O_RDWR | O_NONBLOCK)
        assertFails(accept(listener, nil, nil), EAGAIN)

        let client = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(client) }
        XCTAssertEqual(fcntl(client, F_SETFL, O_NONBLOCK), 0)
        if connect(client, port: port(listener)) != 0 { XCTAssertEqual(errno, WSUDarwin.EINPROGRESS) }
        var item = pollfd(fd: client, events: Int16(POLLOUT), revents: 0)
        XCTAssertEqual(poll(&item, 1, 5_000), 1)
        XCTAssertEqual(Int32(item.revents), POLLOUT)
        XCTAssertEqual(value(client, SOL_SOCKET, SO_ERROR), 0)

        // A connection to accept makes a listening socket readable.
        item = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        XCTAssertEqual(poll(&item, 1, 5_000), 1)
        let server = accept(listener, nil, nil)
        XCTAssertGreaterThanOrEqual(server, 0)
        XCTAssertEqual(fcntl(server, F_GETFL), O_RDWR | O_NONBLOCK, "it has the listening one's flags")
        XCTAssertNil(text(server))
        XCTAssertEqual(errno, EAGAIN)

        item = pollfd(fd: server, events: Int16(POLLIN | POLLOUT), revents: 0)
        XCTAssertEqual(poll(&item, 1, 0), 1)
        XCTAssertEqual(Int32(item.revents), POLLOUT)
        XCTAssertEqual(send(client, "now", 3, 0), 3)
        item.events = Int16(POLLIN)
        XCTAssertEqual(poll(&item, 1, 5_000), 1)
        XCTAssertEqual(Int32(item.revents), POLLIN)
        var status = stat()
        XCTAssertEqual(fstat(server, &status), 0)
        XCTAssertEqual(status.st_mode & S_IFMT, WSUDarwin.S_IFSOCK)
        XCTAssertEqual(status.st_size, 3)
        XCTAssertEqual(text(server), "now")

        // One call alone that does not wait, on a socket that does.
        XCTAssertEqual(fcntl(server, F_SETFL, 0), 0)
        XCTAssertNil(text(server, MSG_DONTWAIT))
        XCTAssertEqual(errno, EAGAIN)

        // The other end goes: readable, for its end, and hung up.
        XCTAssertEqual(shutdown(client, SHUT_WR), 0)
        XCTAssertEqual(poll(&item, 1, 5_000), 1)
        XCTAssertNotEqual(Int32(item.revents) & (POLLIN | POLLHUP), 0)
        XCTAssertEqual(text(server), "")
        XCTAssertEqual(close(server), 0)
    }

    func testAConnectionNobodyTakesIsRefusedAtOnce() {
        let listener = makeListener(), free = port(listener)
        close(listener)
        let start = ContinuousClock.now
        let client = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(client) }
        assertFails(connect(client, port: free), WSUDarwin.ECONNREFUSED)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1), "Windows asks again for two seconds")
        assertFails(send(client, "x", 1, 0), WSUDarwin.ENOTCONN)

        let waiting = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(waiting) }
        fcntl(waiting, F_SETFL, O_NONBLOCK)
        XCTAssertEqual(connect(waiting, port: free), -1)
        if errno == WSUDarwin.EINPROGRESS {
            var item = pollfd(fd: waiting, events: Int16(POLLOUT), revents: 0)
            XCTAssertEqual(poll(&item, 1, 5_000), 1)
            XCTAssertNotEqual(Int32(item.revents) & (POLLERR | POLLHUP), 0)
            XCTAssertEqual(value(waiting, SOL_SOCKET, SO_ERROR), WSUDarwin.ECONNREFUSED)
        } else {
            XCTAssertEqual(errno, WSUDarwin.ECONNREFUSED)
        }
    }

    func testAPortSomebodyListensOnIsTaken() {
        let listener = makeListener()
        defer { close(listener) }
        for reuses in [Int32(0), 1] {
            let second = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(second) }
            var reuses = reuses
            XCTAssertEqual(setsockopt(second, SOL_SOCKET, SO_REUSEADDR, &reuses, 4), 0)
            assertFails(with(address(port: port(listener))) { bind(second, $0, addressLength) }, WSUDarwin.EADDRINUSE, "SO_REUSEADDR \(reuses)")
        }
        let unnamed = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(unnamed) }
        assertFails(listen(unnamed, 1), WSUDarwin.EDESTADDRREQ)
        XCTAssertEqual(port(unnamed), 0, "listen did not bind it to every address")
    }

    func testAPortWhoseConnectionsLingerCanBeTakenAgain() {
        let listener = makeListener(), number = port(listener)
        let client = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertEqual(connect(client, port: number), 0)
        let server = accept(listener, nil, nil)
        // The end that closes first is the one that lingers.
        close(server)
        XCTAssertEqual(text(client), "")
        close(client)
        close(listener)
        let next = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(next) }
        var on: Int32 = 1
        XCTAssertEqual(setsockopt(next, SOL_SOCKET, SO_REUSEADDR, &on, 4), 0)
        XCTAssertEqual(with(address(port: number)) { bind(next, $0, addressLength) }, 0, "errno \(errno)")
        XCTAssertEqual(listen(next, 1), 0)
    }

    func testClosingEndsAWaitOnAnotherThread() {
        let listener = makeListener()
        let (client, server) = makeConnection()
        defer { close(server) }
        let ended = expectation(description: "both waits ended")
        ended.expectedFulfillmentCount = 2
        DispatchQueue.global().async {
            XCTAssertEqual(accept(listener, nil, nil), -1)
            XCTAssertEqual(errno, EBADF)
            ended.fulfill()
        }
        DispatchQueue.global().async {
            var byte: UInt8 = 0
            XCTAssertEqual(recv(client, &byte, 1, 0), -1)
            XCTAssertEqual(errno, EBADF)
            ended.fulfill()
        }
        usleep(100_000)
        XCTAssertEqual(close(listener), 0)
        XCTAssertEqual(close(client), 0)
        wait(for: [ended], timeout: 10)
    }

    func testADuplicateIsTheSameSocket() {
        let (client, server) = makeConnection()
        defer { close(server) }
        let copy = fcntl(client, F_DUPFD, 0)
        XCTAssertGreaterThanOrEqual(copy, 0, "errno \(errno)")
        XCTAssertEqual(port(copy), port(client))
        setTimeout(client, SO_RCVTIMEO, milliseconds: 50)
        XCTAssertNil(text(copy))
        XCTAssertEqual(errno, EAGAIN, "they share their options")
        XCTAssertEqual(close(client), 0)
        XCTAssertEqual(send(copy, "still", 5, 0), 5)
        XCTAssertEqual(text(server), "still")
        XCTAssertEqual(close(copy), 0)
        XCTAssertEqual(text(server), "", "the last one closed the connection")
    }

    func testOptions() {
        let descriptor = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        defer { close(descriptor) }
        var on: Int32 = 1
        for (level, option) in [(SOL_SOCKET, SO_NOSIGPIPE), (SOL_SOCKET, SO_REUSEADDR), (SOL_SOCKET, SO_KEEPALIVE), (IPPROTO_TCP, TCP_NODELAY)] {
            XCTAssertEqual(value(descriptor, level, option), 0, "\(option)")
            XCTAssertEqual(setsockopt(descriptor, level, option, &on, 4), 0, "\(option)")
            XCTAssertNotEqual(value(descriptor, level, option), 0, "\(option)")
        }
        XCTAssertEqual(value(descriptor, SOL_SOCKET, SO_TYPE), SOCK_STREAM)
        XCTAssertEqual(value(descriptor, SOL_SOCKET, SO_ACCEPTCONN), 0)
        assertFails(setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, 2), EINVAL)
        assertFails(setsockopt(descriptor, SOL_SOCKET, 0x7FFF, &on, 4), WSUDarwin.ENOPROTOOPT)
        XCTAssertNil(value(descriptor, IPPROTO_IP, 4))
        XCTAssertEqual(errno, WSUDarwin.ENOPROTOOPT)
    }

    func testWhatThereIsNotFailsAndSaysSo() throws {
        assertFails(socket(AF_INET6, SOCK_STREAM, 0), WSUDarwin.EAFNOSUPPORT)
        assertFails(socket(AF_UNIX, SOCK_STREAM, 0), WSUDarwin.EAFNOSUPPORT)
        assertFails(socket(AF_INET, SOCK_DGRAM, 0), WSUDarwin.EPROTONOSUPPORT)
        assertFails(socket(AF_INET, SOCK_STREAM, IPPROTO_UDP), WSUDarwin.EPROTONOSUPPORT)

        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var wrong = address(port: 0)
        wrong.sin_family = sa_family_t(AF_INET6)
        assertFails(with(wrong) { bind(descriptor, $0, addressLength) }, WSUDarwin.EAFNOSUPPORT)
        assertFails(with(address(port: 0)) { bind(descriptor, $0, 4) }, EINVAL)
        XCTAssertEqual(close(descriptor), 0)
        assertFails(listen(descriptor, 1), EBADF)
        assertFails(recv(descriptor, nil, 0, 0), EBADF)

        try make("file")
        let file = open(path("file"), O_RDWR)
        defer { close(file) }
        assertFails(accept(file, nil, nil), WSUDarwin.ENOTSOCK)
        assertFails(send(file, "x", 1, 0), WSUDarwin.ENOTSOCK)
    }

    /// The other end is a process that knows nothing of this module.
    func testAnotherProcessConnects() throws {
        let listener = makeListener()
        defer { close(listener) }
        let (process, _, output) = try Tools.python(
            """
            import socket, sys
            s = socket.create_connection(("127.0.0.1", int(sys.argv[1])))
            s.sendall(b"from Python")
            s.shutdown(socket.SHUT_WR)
            print(s.makefile().read())
            """, ["\(port(listener))"])
        try process.run()
        let server = accept(listener, nil, nil)
        XCTAssertGreaterThanOrEqual(server, 0)
        XCTAssertFalse(isInherited(server))
        XCTAssertFalse(isInherited(listener))
        XCTAssertEqual(readAll(server), "from Python")
        XCTAssertEqual(writeAll(server, "to Python"), 9)
        XCTAssertEqual(close(server), 0)
        XCTAssertEqual(output.readLine(), "to Python")
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}
