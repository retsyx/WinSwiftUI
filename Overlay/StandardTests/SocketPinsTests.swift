import FoundationCompat

import Darwin
import Foundation
import XCTest

// Sockets, child processes and the system's facts, written as Mac code writes
// them, in a file that has Foundation's names and the C runtime's as well.
final class SocketPinsTests: XCTestCase {
    /// A port of this computer that tells which connections reached it.
    private final class Listener {
        let port: UInt16
        private let descriptor: Int32

        init() throws {
            descriptor = socket(AF_INET, SOCK_STREAM, 0)
            var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let descriptor = descriptor
            let bound = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(descriptor, $0, length) == 0 && listen(descriptor, 64) == 0 && getsockname(descriptor, $0, &length) == 0
                }
            }
            port = UInt16(bigEndian: address.sin_port)
            guard bound, fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else { throw POSIXError(.EADDRNOTAVAIL) }
        }

        deinit { close(descriptor) }

        func connection() throws -> Int32 {
            var item = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&item, 1, 10_000) == 1 else { throw POSIXError(.ETIMEDOUT) }
            let connection = accept(descriptor, nil, nil)
            guard connection >= 0, fcntl(connection, F_SETFL, 0) == 0 else { throw POSIXError(.init(rawValue: errno)!) }
            return connection
        }
    }

    private final class Client {
        private let descriptor: Int32

        init(port: UInt16) throws {
            descriptor = socket(AF_INET, SOCK_STREAM, 0)
            var on: Int32 = 1, timeout = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            for option in [SO_RCVTIMEO, SO_SNDTIMEO] { setsockopt(descriptor, SOL_SOCKET, option, &timeout, socklen_t(MemoryLayout<timeval>.size)) }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET); address.sin_port = port.bigEndian; address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard result == 0 else { throw POSIXError(.init(rawValue: errno)!) }
        }

        deinit { close(descriptor) }

        func send(_ data: Data) throws {
            try data.withUnsafeBytes { bytes in
                let count = Darwin.send(descriptor, bytes.baseAddress!, bytes.count, 0)
                guard count == bytes.count else { throw POSIXError(.init(rawValue: errno)!) }
            }
        }

        func rest() throws -> String {
            var received = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                let count = recv(descriptor, &buffer, buffer.count, 0)
                guard count >= 0 else { throw POSIXError(.init(rawValue: errno)!) }
                if count == 0 { return String(decoding: received, as: UTF8.self) }
                received.append(contentsOf: buffer[..<count])
            }
        }
    }

    func testAClientAndAServer() throws {
        let listener = try Listener(), client = try Client(port: listener.port)
        let server = try listener.connection()
        try client.send(Data("question".utf8))
        var buffer = [UInt8](repeating: 0, count: 100)
        let count = read(server, &buffer, 100)
        XCTAssertEqual(String(decoding: buffer[..<max(count, 0)], as: UTF8.self), "question")
        write(server, "answer", 6)
        close(server)
        XCTAssertEqual(try client.rest(), "answer")
        XCTAssertThrowsError(try Client(port: 0))
    }

    func testAChildProcess() {
        var child: pid_t = 0
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("sleep"), strdup("60"), nil]
        defer { arguments.forEach { free($0) } }
        XCTAssertEqual(posix_spawn(&child, "/usr/bin/no such program", nil, nil, &arguments, nil), ENOENT)
        XCTAssertEqual(waitpid(getpid(), nil, WNOHANG), -1)
        XCTAssertEqual(errno, ECHILD)
    }

    func testFactsAndMemory() throws {
        var value: Int32 = 0, size = MemoryLayout<Int32>.size
        XCTAssertTrue(sysctlbyname("kern.hv_vmm_present", &value, &size, nil, 0) == 0 && (0...1).contains(value))
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        XCTAssertGreaterThan(Int(statistics.size_in_use), 0)
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        XCTAssertEqual(result, KERN_SUCCESS)
        XCTAssertGreaterThan(Int(info.phys_footprint), 0)
        let open = (0..<getdtablesize()).count {
            var info = stat()
            return fstat($0, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        }
        XCTAssertGreaterThanOrEqual(open, 0)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("wsu-truncate-\(UUID().uuidString)")
        try Data("0123".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(truncate(file.path, 2), 0)
        XCTAssertEqual(try Data(contentsOf: file), Data("01".utf8))
    }
}
