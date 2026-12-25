import Foundation
import WinSDK
import WSUDarwin
import XCTest

// The tests in this folder are written the way Mac code calls POSIX:
// unqualified. Foundation shows this module the C runtime's `open`, `close`,
// `errno`, `ENOENT` and so on as well, and a declaration in the module itself
// wins over both, so the names the tests use are pinned to the shim here, as
// `Overlay/Standard/DarwinPins.swift` pins them inside an app.

typealias stat = WSUDarwin.stat

@discardableResult func open(_ path: UnsafePointer<CChar>, _ oflag: Int32) -> Int32 { WSUDarwin.open(path, oflag) }
@discardableResult func open(_ path: UnsafePointer<CChar>, _ oflag: Int32, _ mode: mode_t) -> Int32 {
    WSUDarwin.open(path, oflag, mode)
}
@discardableResult func close(_ fd: Int32) -> Int32 { WSUDarwin.close(fd) }
@discardableResult func read(_ fd: Int32, _ buf: UnsafeMutableRawPointer!, _ nbyte: Int) -> Int { WSUDarwin.read(fd, buf, nbyte) }
@discardableResult func write(_ fd: Int32, _ buf: UnsafeRawPointer!, _ nbyte: Int) -> Int { WSUDarwin.write(fd, buf, nbyte) }
// The C runtime declares these three with other parameter types as well, and
// a pin shadows only the signature it repeats.
@_disfavoredOverload @discardableResult func open(_ path: UnsafePointer<CChar>, _ oflag: Int32, _ mode: Int32) -> Int32 {
    WSUDarwin.open(path, oflag, mode_t(truncatingIfNeeded: mode))
}
@_disfavoredOverload @discardableResult func read(_ fd: Int32, _ buf: UnsafeMutableRawPointer!, _ nbyte: UInt32) -> Int32 {
    Int32(WSUDarwin.read(fd, buf, Int(nbyte)))
}
@_disfavoredOverload @discardableResult func write(_ fd: Int32, _ buf: UnsafeRawPointer!, _ nbyte: UInt32) -> Int32 {
    Int32(WSUDarwin.write(fd, buf, Int(nbyte)))
}
@discardableResult func fstat(_ fd: Int32, _ buf: UnsafeMutablePointer<stat>!) -> Int32 { WSUDarwin.fstat(fd, buf) }
@discardableResult func rename(_ old: UnsafePointer<CChar>!, _ new: UnsafePointer<CChar>!) -> Int32 { WSUDarwin.rename(old, new) }
@discardableResult func chmod(_ path: UnsafePointer<CChar>!, _ mode: mode_t) -> Int32 { WSUDarwin.chmod(path, mode) }
@_disfavoredOverload @discardableResult func chmod(_ path: UnsafePointer<CChar>!, _ mode: Int32) -> Int32 {
    WSUDarwin.chmod(path, mode_t(truncatingIfNeeded: mode))
}
@discardableResult func access(_ path: UnsafePointer<CChar>!, _ mode: Int32) -> Int32 { WSUDarwin.access(path, mode) }
@discardableResult func unlink(_ path: UnsafePointer<CChar>!) -> Int32 { WSUDarwin.unlink(path) }
@discardableResult func rmdir(_ path: UnsafePointer<CChar>!) -> Int32 { WSUDarwin.rmdir(path) }

var errno: Int32 {
    get { WSUDarwin.errno }
    set { WSUDarwin.errno = newValue }
}

let EPERM = WSUDarwin.EPERM, ENOENT = WSUDarwin.ENOENT, ESRCH = WSUDarwin.ESRCH, EBADF = WSUDarwin.EBADF
let EAGAIN = WSUDarwin.EAGAIN, EACCES = WSUDarwin.EACCES, EEXIST = WSUDarwin.EEXIST, ENOTDIR = WSUDarwin.ENOTDIR
let EISDIR = WSUDarwin.EISDIR, EINVAL = WSUDarwin.EINVAL, EPIPE = WSUDarwin.EPIPE, ENXIO = WSUDarwin.ENXIO
let ENOTEMPTY = WSUDarwin.ENOTEMPTY, ELOOP = WSUDarwin.ELOOP, ENOTSUP = WSUDarwin.ENOTSUP
let EWOULDBLOCK = WSUDarwin.EWOULDBLOCK, ESPIPE = WSUDarwin.ESPIPE
let O_RDONLY = WSUDarwin.O_RDONLY, O_WRONLY = WSUDarwin.O_WRONLY, O_RDWR = WSUDarwin.O_RDWR
let O_APPEND = WSUDarwin.O_APPEND, O_CREAT = WSUDarwin.O_CREAT, O_TRUNC = WSUDarwin.O_TRUNC, O_EXCL = WSUDarwin.O_EXCL
let S_IFMT = WSUDarwin.S_IFMT, S_IFIFO = WSUDarwin.S_IFIFO, S_IFCHR = WSUDarwin.S_IFCHR
let S_IFDIR = WSUDarwin.S_IFDIR, S_IFREG = WSUDarwin.S_IFREG
let SIGTERM = WSUDarwin.SIGTERM, SIGINT = WSUDarwin.SIGINT

/// A test with a folder of its own, which is removed afterwards, and a check
/// that it closed every descriptor it opened.
class DarwinTestCase: XCTestCase {
    private(set) var folder: URL!
    private var openAtStart = 0

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSUDarwinTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        openAtStart = _wsuOpenDescriptorCount()
    }

    override func tearDownWithError() throws {
        XCTAssertEqual(_wsuOpenDescriptorCount(), openAtStart, "the test left descriptors open")
        try? FileManager.default.removeItem(at: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the test's folder could not be removed")
    }

    /// The path of an entry in the test's folder, as Mac code would pass it.
    func path(_ name: String) -> String {
        name.isEmpty ? Self.fileSystemPath(folder) : Self.fileSystemPath(folder.appendingPathComponent(name))
    }

    static func fileSystemPath(_ url: URL) -> String {
        url.withUnsafeFileSystemRepresentation { String(cString: $0!) }
    }

    /// Writes a file with Foundation, outside the layer under test.
    func make(_ name: String, containing text: String = "") throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }

    /// A file's contents, read outside the layer under test. The file is
    /// opened sharing everything, so that descriptors a test still has open
    /// on it are not in the way.
    func contents(_ name: String) -> String? {
        let handle = path(name).withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        defer { CloseHandle(handle) }
        var bytes: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var count: DWORD = 0
        while ReadFile(handle, &buffer, DWORD(buffer.count), &count, nil), count > 0 { bytes += buffer[..<Int(count)] }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Gives a file a second name: a hard link.
    func link(_ name: String, to existing: String) throws {
        let made = path(name).withCString(encodedAs: UTF16.self) { link in
            path(existing).withCString(encodedAs: UTF16.self) { CreateHardLinkW(link, $0, nil) }
        }
        if !made { throw XCTSkip("this volume has no hard links (error \(GetLastError()))") }
    }

    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    /// Everything readable from a descriptor's current position.
    func readAll(_ descriptor: Int32) -> String {
        var bytes: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { break }
            bytes += buffer[..<count]
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    @discardableResult
    func writeAll(_ descriptor: Int32, _ text: String) -> Int {
        let bytes = Array(text.utf8)
        return write(descriptor, bytes, bytes.count)
    }

    /// What `lstat` says about an entry of the test's folder.
    func status(_ name: String, file: StaticString = #filePath, line: UInt = #line) -> stat {
        var info = stat()
        XCTAssertEqual(lstat(path(name), &info), 0, "lstat failed: \(String(cString: WSUDarwin.strerror(errno)))", file: file, line: line)
        return info
    }

    /// Checks that a call failed with the given error number.
    func assertFails<Value: BinaryInteger>(
        _ result: Value, _ expected: Int32, _ message: String = "", file: StaticString = #filePath, line: UInt = #line
    ) {
        let reason = errno
        XCTAssertEqual(Int(result), -1, "the call should have failed. \(message)", file: file, line: line)
        XCTAssertEqual(
            reason, expected,
            "errno is \(reason) (\(String(cString: WSUDarwin.strerror(reason)))), expected \(expected). \(message)",
            file: file, line: line)
    }
}

/// Whether the process has the standard handle that descriptor 0, 1 or 2
/// stands for. A process started without a console has none.
func hasStandardHandle(_ descriptor: Int32) -> Bool {
    guard let handle = GetStdHandle(DWORD(bitPattern: -10 - descriptor)) else { return false }
    return handle != INVALID_HANDLE_VALUE
}

/// Whether a child process that inherits handles would have a descriptor's.
func isInherited(_ descriptor: Int32) -> Bool {
    var flags: DWORD = 0
    guard let handle = _wsuHandle(forDescriptor: descriptor)?.handle, GetHandleInformation(handle, &flags) else { return true }
    return flags & DWORD(HANDLE_FLAG_INHERIT) != 0
}

/// Programs outside this package that tests start: real, unshimmed processes.
enum Tools {
    /// Python 3, if it is on PATH and runs.
    static let python: URL? = {
        // The variable is spelled `Path` on Windows, and the dictionary's keys keep their case.
        let search = ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "PATH" }?.value ?? ""
        let folders = search.split(separator: ";")
        for folder in folders {
            let candidate = URL(fileURLWithPath: String(folder)).appendingPathComponent("python.exe")
            guard FileManager.default.fileExists(atPath: candidate.path) else { continue }
            let process = Process()
            process.executableURL = candidate
            process.arguments = ["-I", "-c", "import sys; sys.exit(0 if sys.version_info[0] == 3 else 1)"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { continue }
            process.waitUntilExit()
            if process.terminationStatus == 0 { return candidate }
        }
        return nil
    }()

    /// Python, or a visible skip.
    static func requirePython() throws -> URL {
        guard let python else { throw XCTSkip("Python 3 is not on PATH; this test needs it to act as an unshimmed process") }
        return python
    }

    /// A Python process running `code`, with pipes on its standard streams.
    static func python(_ code: String, _ arguments: [String] = []) throws -> (process: Process, input: Pipe, output: Pipe) {
        let process = Process()
        process.executableURL = try requirePython()
        process.arguments = ["-I", "-c", code] + arguments
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        return (process, input, output)
    }
}

extension Pipe {
    /// The next line the other end writes, without its line ending. Read
    /// with Foundation, outside the layer under test.
    func readLine() -> String {
        var bytes: [UInt8] = []
        while true {
            guard let data = try? fileHandleForReading.read(upToCount: 1), let byte = data.first else { break }
            if byte == UInt8(ascii: "\n") { break }
            if byte != UInt8(ascii: "\r") { bytes.append(byte) }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
