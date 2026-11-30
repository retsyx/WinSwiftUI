import Foundation
import WSUDarwin
import XCTest

// Inside this package the shim is imported by its real name, so its
// declarations are reached qualified where the C runtime has the same name.
// An app sees them unqualified through the pins in Overlay/Standard.

/// The way Mac code reaches `flock` where the structure of that name hides
/// the function. This must link against the symbol the shim exports.
@_silgen_name("flock")
private func lockFile(_ descriptor: Int32, _ operation: Int32) -> Int32

final class DarwinTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSUDarwinTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func path(_ name: String) -> String {
        folder.appendingPathComponent(name).withUnsafeFileSystemRepresentation { String(cString: $0!) }
    }

    func testOpenWriteReadClose() throws {
        let file = path("data.bin")
        let writer = WSUDarwin.open(file, WSUDarwin.O_WRONLY | WSUDarwin.O_CREAT | WSUDarwin.O_EXCL | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(writer, 0)
        let bytes: [UInt8] = [1, 2, 3, 10, 13, 26, 255]
        XCTAssertEqual(WSUDarwin.write(writer, bytes, bytes.count), bytes.count)
        XCTAssertEqual(WSUDarwin.fsync(writer), 0)
        XCTAssertEqual(WSUDarwin.close(writer), 0)

        // O_EXCL refuses a file that exists.
        XCTAssertEqual(WSUDarwin.open(file, WSUDarwin.O_WRONLY | WSUDarwin.O_CREAT | WSUDarwin.O_EXCL, 0o600), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.EEXIST)

        let reader = WSUDarwin.open(file, WSUDarwin.O_RDONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(reader, 0)
        var buffer = [UInt8](repeating: 0, count: 16)
        XCTAssertEqual(WSUDarwin.read(reader, &buffer, buffer.count), bytes.count)
        XCTAssertEqual(Array(buffer.prefix(bytes.count)), bytes)
        XCTAssertEqual(WSUDarwin.read(reader, &buffer, buffer.count), 0)

        // pread reads at an offset and leaves the position where it was.
        var two = [UInt8](repeating: 0, count: 2)
        XCTAssertEqual(pread(reader, &two, 2, 3), 2)
        XCTAssertEqual(two, [10, 13])
        XCTAssertEqual(WSUDarwin.read(reader, &buffer, buffer.count), 0)
        XCTAssertEqual(WSUDarwin.close(reader), 0)
    }

    func testMissingFileAndBadDescriptorReportErrors() {
        XCTAssertEqual(WSUDarwin.open(path("absent"), WSUDarwin.O_RDONLY), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.ENOENT)
        XCTAssertEqual(WSUDarwin.close(-1), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.EBADF)
        var info = WSUDarwin.stat()
        XCTAssertEqual(WSUDarwin.fstat(9_999, &info), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.EBADF)
    }

    func testStatusOfFileAndDirectory() throws {
        let file = path("sized.bin")
        try Data(count: 1_234).write(to: URL(fileURLWithPath: file))

        var info = WSUDarwin.stat()
        XCTAssertEqual(lstat(file, &info), 0)
        XCTAssertEqual(info.st_mode & WSUDarwin.S_IFMT, WSUDarwin.S_IFREG)
        XCTAssertEqual(info.st_size, 1_234)
        XCTAssertEqual(info.st_nlink, 1)
        XCTAssertEqual(info.st_uid, getuid())
        XCTAssertGreaterThan(info.st_mtimespec.tv_sec, 1_600_000_000)

        let descriptor = WSUDarwin.open(file, WSUDarwin.O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        var opened = WSUDarwin.stat()
        XCTAssertEqual(WSUDarwin.fstat(descriptor, &opened), 0)
        XCTAssertEqual(opened.st_ino, info.st_ino)
        XCTAssertEqual(opened.st_dev, info.st_dev)
        XCTAssertEqual(WSUDarwin.close(descriptor), 0)

        var directory = WSUDarwin.stat()
        XCTAssertEqual(lstat(path(""), &directory), 0)
        XCTAssertEqual(directory.st_mode & WSUDarwin.S_IFMT, WSUDarwin.S_IFDIR)

        // A directory opens with O_DIRECTORY; a file does not.
        let directoryDescriptor = WSUDarwin.open(path(""), WSUDarwin.O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(directoryDescriptor, 0)
        XCTAssertEqual(WSUDarwin.close(directoryDescriptor), 0)
        XCTAssertEqual(WSUDarwin.open(file, WSUDarwin.O_RDONLY | O_DIRECTORY), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.ENOTDIR)
    }

    func testPipeCarriesBytes() {
        var descriptors: [Int32] = [-1, -1]
        XCTAssertEqual(WSUDarwin.pipe(&descriptors), 0)
        var byte: UInt8 = 42
        XCTAssertEqual(WSUDarwin.write(descriptors[1], &byte, 1), 1)
        var received: UInt8 = 0
        XCTAssertEqual(WSUDarwin.read(descriptors[0], &received, 1), 1)
        XCTAssertEqual(received, 42)

        var info = WSUDarwin.stat()
        XCTAssertEqual(WSUDarwin.fstat(descriptors[0], &info), 0)
        XCTAssertEqual(info.st_mode & WSUDarwin.S_IFMT, S_IFIFO)
        XCTAssertEqual(WSUDarwin.close(descriptors[0]), 0)
        XCTAssertEqual(WSUDarwin.close(descriptors[1]), 0)
    }

    func testDescriptorsWorkWithFoundationFileHandle() throws {
        let file = path("handle.txt")
        let descriptor = WSUDarwin.open(file, WSUDarwin.O_RDWR | WSUDarwin.O_CREAT | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: Data("through Foundation".utf8))
        try handle.close()
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), "through Foundation")
    }

    func testRenameReplacesAndRealpathResolves() throws {
        let first = path("first.txt"), second = path("second.txt")
        try Data("1".utf8).write(to: URL(fileURLWithPath: first))
        try Data("2".utf8).write(to: URL(fileURLWithPath: second))
        XCTAssertEqual(WSUDarwin.rename(first, second), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first))
        XCTAssertEqual(try String(contentsOfFile: second, encoding: .utf8), "1")

        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        XCTAssertNotNil(realpath(second, &buffer))
        XCTAssertTrue(String(cString: buffer).hasSuffix("second.txt"))
        XCTAssertNil(realpath(first, &buffer))
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.ENOENT)
    }

    func testConstantsHaveTheirDocumentedTypes() {
        let mode: mode_t = WSUDarwin.S_IFMT
        XCTAssertEqual(mode, 0o170000)
        XCTAssertEqual(Int16(POLLIN | POLLHUP | POLLERR), 0x19)
        XCTAssertEqual(pollfd(fd: 3, events: Int16(POLLOUT), revents: 0).events, 4)
        XCTAssertEqual(copyfile_flags_t(COPYFILE_CLONE), 1 << 24)
        XCTAssertEqual(UInt32(RENAME_EXCL), 4)
        XCTAssertEqual(String(cString: WSUDarwin.strerror(WSUDarwin.ENOENT)), "No such file or directory")
        XCTAssertNotEqual(ENOATTR, WSUDarwin.ENOENT)
        XCTAssertNil(WSUDarwin.signal(SIGPIPE, WSUDarwin.SIG_IGN))
    }

    /// Referencing the function is what matters here: it makes the linker
    /// resolve the C symbol `flock`. Locking itself arrives in phase 2.2.
    func testFlockSymbolLinks() {
        let lock: (Int32, Int32) -> Int32 = lockFile
        XCTAssertNotNil(lock as Any)
    }
}
