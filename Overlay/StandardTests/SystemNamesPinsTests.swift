import FoundationCompat

import Foundation
import XCTest

// The names Darwin gives a file that imports only Foundation, written as Mac
// code writes them. The C runtime has some of them too, and warns about its
// own ("the POSIX name for this item is deprecated"); this target is built
// with warnings as errors.
final class SystemNamesPinsTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SystemNames-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func testStatIsAStructureAndAFunction() throws {
        let file = folder.appendingPathComponent("file")
        try Data("12345".utf8).write(to: file)
        var here = stat(), there = stat()
        XCTAssertTrue(stat(file.path, &here) == 0 && stat(folder.path, &there) == 0 && here.st_dev == there.st_dev)
        XCTAssertEqual(here.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(there.st_mode & S_IFMT, S_IFDIR)
        XCTAssertEqual(here.st_size, 5)
        XCTAssertNotEqual(stat(folder.path + "/none", &here), 0)
        XCTAssertEqual(errno, ENOENT)
    }

    func testChangingAMode() throws {
        let file = folder.appendingPathComponent("file")
        try Data().write(to: file)
        var information = stat()
        XCTAssertEqual(chmod(file.path, 0o400), 0)
        XCTAssertEqual(lstat(file.path, &information), 0)
        XCTAssertEqual(information.st_mode & 0o777, 0o400)
        let mode = information.st_mode & ~S_IFMT
        chmod(file.path, mode | S_IRWXU)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(access(file.path, W_OK), 0)
        XCTAssertNotEqual(access(file.path + "x", F_OK), 0)
    }

    func testTheOthers() throws {
        XCTAssertEqual(getpid(), ProcessInfo.processInfo.processIdentifier)
        let copy = strdup(folder.path)
        defer { free(copy) }
        XCTAssertEqual(copy.map { String(cString: $0) }, folder.path)

        let path = folder.appendingPathComponent("lock").path
        let lock = open(path, O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(lock, 0)
        XCTAssertEqual(open(path, O_RDWR | O_EXLOCK | O_NONBLOCK), -1)
        XCTAssertEqual(errno, EWOULDBLOCK)
        write(lock, "123", 3)
        ftruncate(lock, 0)
        var information = stat()
        XCTAssertEqual(fstat(lock, &information), 0)
        XCTAssertEqual(information.st_size, 0)
        close(lock)
        usleep(1_000)

        XCTAssertEqual(chflags(path, UInt32(UF_IMMUTABLE | UF_HIDDEN)), 0)
        XCTAssertEqual(lstat(path, &information), 0)
        XCTAssertNotEqual(information.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE), 0)
        XCTAssertEqual(information.st_flags & UInt32(SF_DATALESS), 0)
        lchflags(path, 0)
        XCTAssertNotEqual(clonefile(path, path + " clone", UInt32(CLONE_NOFOLLOW)), 0)

        var text = "one two", found = false
        let native = StaticString("two")
        found = text.withUTF8 { memmem($0.baseAddress!, $0.count, native.utf8Start, native.utf8CodeUnitCount) != nil }
        XCTAssertTrue(found)
        XCTAssertEqual(Set([EDQUOT, ESTALE, EHOSTDOWN, ENOSPC, EROFS, EIO, ENXIO, ENODEV, ETIMEDOUT]).count, 9)
        XCTAssertGreaterThan(Duration.nanoseconds(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)), .zero)
        let size = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        XCTAssertGreaterThan(size, 1)
    }
}
