import Foundation
import WinSDK
@testable import WSUDarwin
import XCTest

/// `chflags` and its kin, `chmod`'s, `ftruncate` and `clonefile`:
/// Docs/darwin-descriptors.md, "File flags" and "Ownership and permissions".
final class FileFlagTests: DarwinTestCase {
    private func attributes(_ name: String) -> DWORD {
        path(name).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
    }

    func testHiddenIsTheHiddenAttribute() throws {
        try make("file", containing: "text")
        XCTAssertEqual(mkdirat(AT_FDCWD, path("folder"), 0o755), 0)
        for name in ["file", "folder"] {
            XCTAssertEqual(status(name).st_flags, 0)
            XCTAssertEqual(chflags(path(name), UInt32(UF_HIDDEN)), 0, "errno \(errno)")
            XCTAssertNotEqual(attributes(name) & DWORD(FILE_ATTRIBUTE_HIDDEN), 0)
            XCTAssertEqual(status(name).st_flags, UInt32(UF_HIDDEN))
            XCTAssertEqual(chflags(path(name), status(name).st_flags & ~UInt32(UF_HIDDEN)), 0)
            XCTAssertEqual(attributes(name) & DWORD(FILE_ATTRIBUTE_HIDDEN), 0)
            XCTAssertEqual(status(name).st_flags, 0)
        }
    }

    func testAnImmutableFileCannotBeWritten() throws {
        try make("file", containing: "kept")
        let modified = status("file").st_mtimespec
        XCTAssertEqual(chflags(path("file"), UInt32(UF_IMMUTABLE | UF_HIDDEN)), 0, "errno \(errno)")
        XCTAssertEqual(status("file").st_flags, UInt32(UF_IMMUTABLE | UF_HIDDEN))
        XCTAssertEqual(status("file").st_mtimespec, modified)
        assertFails(open(path("file"), O_RDWR), EACCES)
        XCTAssertThrowsError(try Data("other".utf8).write(to: folder.appendingPathComponent("file")), "Foundation is held to it")
        XCTAssertEqual(contents("file"), "kept")

        let descriptor = open(path("file"), O_RDONLY)
        XCTAssertEqual(fchflags(descriptor, 0), 0, "errno \(errno)")
        XCTAssertEqual(close(descriptor), 0)
        XCTAssertEqual(status("file").st_flags, 0)
        let writable = open(path("file"), O_RDWR)
        XCTAssertGreaterThanOrEqual(writable, 0)
        XCTAssertEqual(close(writable), 0)
    }

    func testALockedFolderTakesNothingNewAndStays() throws {
        XCTAssertEqual(mkdirat(AT_FDCWD, path("folder"), 0o700), 0)
        try make("folder/there", containing: "text")
        let mode = status("folder").st_mode
        for (flag, takesNew) in [(UF_IMMUTABLE, false), (UF_APPEND, true)] {
            XCTAssertEqual(chflags(path("folder"), UInt32(flag)), 0, "errno \(errno)")
            XCTAssertEqual(status("folder").st_flags, UInt32(flag))
            XCTAssertEqual(status("folder").st_mode, mode, "the flag is not a permission")
            if takesNew {
                XCTAssertNoThrow(try make("folder/new"))
                XCTAssertEqual(mkdirat(AT_FDCWD, path("folder/newer"), 0o700), 0)
            } else {
                assertFails(open(path("folder/new"), O_RDWR | O_CREAT, 0o600), EACCES)
                assertFails(mkdirat(AT_FDCWD, path("folder/newer"), 0o700), EACCES)
                XCTAssertThrowsError(try make("folder/new"), "Foundation is held to it")
            }
            assertFails(rename(path("folder"), path("moved")), EPERM)
            assertFails(rmdir(path("folder")), EPERM)
            assertFails(chmod(path("folder"), 0o755), EPERM)
            XCTAssertEqual(contents("folder/there"), "text")
            XCTAssertEqual(lchflags(path("folder"), 0), 0, "errno \(errno)")
            XCTAssertEqual(status("folder").st_flags, 0)
        }
        XCTAssertEqual(rename(path("folder"), path("moved")), 0, "errno \(errno)")
        XCTAssertEqual(chmod(path("moved"), 0o755), 0)
    }

    /// The list is left as it was but for the one entry.
    func testLockingAFolderKeepsItsList() throws {
        XCTAssertEqual(mkdirat(AT_FDCWD, path("folder"), 0o755), 0)
        func list() throws -> String {
            var text: UnsafeMutablePointer<WCHAR>?, size: DWORD = 0
            GetFileSecurityW(Array(path("folder").utf16) + [0], DWORD(DACL_SECURITY_INFORMATION), nil, 0, &size)
            let descriptor = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
            defer { descriptor.deallocate() }
            XCTAssertTrue(GetFileSecurityW(Array(path("folder").utf16) + [0], DWORD(DACL_SECURITY_INFORMATION), descriptor, size, &size))
            XCTAssertTrue(ConvertSecurityDescriptorToStringSecurityDescriptorW(descriptor, DWORD(SDDL_REVISION_1), DWORD(DACL_SECURITY_INFORMATION), &text, nil))
            defer { LocalFree(text) }
            return String(decodingCString: try XCTUnwrap(text), as: UTF16.self)
        }
        let before = try list()
        XCTAssertEqual(chflags(path("folder"), UInt32(UF_IMMUTABLE)), 0)
        XCTAssertNotEqual(try list(), before)
        XCTAssertEqual(chflags(path("folder"), 0), 0)
        XCTAssertEqual(try list(), before)
    }

    func testALinksOwnFlags() throws {
        try make("file")
        let made = path("link").withCString(encodedAs: UTF16.self) { link in
            path("file").withCString(encodedAs: UTF16.self) { CreateSymbolicLinkW(link, $0, DWORD(SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE)) }
        }
        guard made != 0 else { throw XCTSkip("symbolic links may not be made here") }
        XCTAssertEqual(lchflags(path("link"), UInt32(UF_HIDDEN)), 0, "errno \(errno)")
        XCTAssertEqual(status("link").st_flags, UInt32(UF_HIDDEN))
        XCTAssertEqual(status("file").st_flags, 0)
        XCTAssertEqual(chflags(path("link"), UInt32(UF_IMMUTABLE)), 0)
        XCTAssertEqual(status("link").st_flags, UInt32(UF_HIDDEN))
        XCTAssertEqual(status("file").st_flags, UInt32(UF_IMMUTABLE))
        XCTAssertEqual(chflags(path("link"), 0), 0)

        XCTAssertEqual(fchmodat(AT_FDCWD, path("link"), 0o600, AT_SYMLINK_NOFOLLOW), 0, "errno \(errno)")
        XCTAssertNotEqual(status("file").st_mode & 0o777, 0o600)
    }

    func testFlagsWindowsCannotHold() throws {
        try make("file")
        for flag in [UF_NODUMP, UF_APPEND, SF_IMMUTABLE] { assertFails(chflags(path("file"), UInt32(flag)), ENOTSUP) }
        assertFails(chflags(path("missing"), 0), ENOENT)
        assertFails(fchflags(999, 0), EBADF)
    }

    // MARK: Modes

    func testModesByPathAndByDescriptor() throws {
        try make("file")
        XCTAssertEqual(chmod(path("file"), 0o600), 0)
        XCTAssertEqual(status("file").st_mode & 0o777, 0o600)
        let descriptor = open(path("file"), O_RDONLY)
        XCTAssertEqual(fchmod(descriptor, 0o400), 0, "errno \(errno)")
        XCTAssertEqual(status("file").st_mode & 0o777, 0o400)
        XCTAssertEqual(close(descriptor), 0)
        let directory = open(path(""), O_RDONLY | O_DIRECTORY)
        XCTAssertEqual(fchmodat(directory, "file", 0o700, 0), 0, "errno \(errno)")
        XCTAssertEqual(close(directory), 0)
        XCTAssertEqual(status("file").st_mode & 0o777, 0o700)

        // Even a folder whose owner may do nothing in it can be opened up again.
        XCTAssertEqual(mkdirat(AT_FDCWD, path("folder"), 0o700), 0)
        XCTAssertEqual(chmod(path("folder"), 0), 0)
        XCTAssertEqual(status("folder").st_mode & 0o777, 0)
        assertFails(open(path("folder/new"), O_RDWR | O_CREAT, 0o600), EACCES)
        XCTAssertEqual(fchmodat(AT_FDCWD, path("folder"), 0o700, AT_SYMLINK_NOFOLLOW), 0, "errno \(errno)")
        XCTAssertEqual(status("folder").st_mode & 0o777, 0o700)
        assertFails(chmod(path("missing"), 0o600), ENOENT)
        assertFails(fchmodat(AT_FDCWD, path("file"), 0o600, 0x4000), EINVAL)
    }

    // MARK: Asking

    func testStatFollowsALinkAndAccessAsksTheSystem() throws {
        try make("file", containing: "12345")
        var information = stat(), byLstat = stat()
        XCTAssertEqual(_wsuStat(path("file"), &information), 0)
        XCTAssertEqual(lstat(path("file"), &byLstat), 0)
        XCTAssertEqual(information.st_size, 5)
        XCTAssertEqual(information.st_ino, byLstat.st_ino)
        XCTAssertEqual(information.st_mode, byLstat.st_mode)
        XCTAssertEqual(_wsuStat(path(""), &information), 0)
        XCTAssertEqual(information.st_mode & S_IFMT, S_IFDIR)
        assertFails(_wsuStat(path("missing"), &information), ENOENT)
        assertFails(_wsuStat(path("file/below"), &information), ENOENT)

        XCTAssertEqual(access(path("file"), F_OK), 0)
        XCTAssertEqual(access(path("file"), R_OK | W_OK), 0)
        assertFails(access(path("file"), X_OK), EACCES)
        assertFails(access(path("missing"), F_OK), ENOENT)
        assertFails(access(path("file"), 64), EINVAL)
        XCTAssertEqual(chflags(path("file"), UInt32(UF_IMMUTABLE)), 0)
        assertFails(access(path("file"), W_OK), EACCES)
        XCTAssertEqual(chflags(path("file"), 0), 0)
        XCTAssertEqual(chmod(path("file"), 0o500), 0)
        XCTAssertEqual(access(path("file"), R_OK | X_OK), 0)
        assertFails(access(path("file"), W_OK), EACCES)

        XCTAssertEqual(mkdirat(AT_FDCWD, path("folder"), 0o700), 0)
        XCTAssertEqual(access(path("folder"), R_OK | W_OK | X_OK), 0)
        XCTAssertEqual(chflags(path("folder"), UInt32(UF_IMMUTABLE)), 0)
        assertFails(access(path("folder"), W_OK), EACCES)
        XCTAssertEqual(access(path("folder"), R_OK | X_OK), 0)
        XCTAssertEqual(chflags(path("folder"), 0), 0)
        XCTAssertEqual(chmod(path("folder"), 0), 0)
        assertFails(access(path("folder"), R_OK), EACCES)
        XCTAssertEqual(_wsuStat(path("folder"), &information), 0, "its owner may still ask")
        XCTAssertEqual(information.st_mode & 0o777, 0)
        XCTAssertEqual(chmod(path("folder"), 0o700), 0)
    }

    // MARK: Length and clones

    func testTruncating() throws {
        let descriptor = open(path("file"), O_RDWR | O_CREAT, 0o600)
        writeAll(descriptor, "12345")
        XCTAssertEqual(ftruncate(descriptor, 2), 0)
        XCTAssertEqual(contents("file"), "12")
        XCTAssertEqual(ftruncate(descriptor, 0), 0)
        XCTAssertEqual(ftruncate(descriptor, 3), 0)
        XCTAssertEqual(contents("file"), "\0\0\0")
        writeAll(descriptor, "6")
        XCTAssertEqual(contents("file"), "\0\0\0\0\06", "the position stays")
        assertFails(ftruncate(descriptor, -1), EINVAL)
        XCTAssertEqual(close(descriptor), 0)
        let readOnly = open(path("file"), O_RDONLY)
        assertFails(ftruncate(readOnly, 0), EINVAL)
        XCTAssertEqual(close(readOnly), 0)
    }

    func testCloning() throws {
        try make("file")
        assertFails(clonefile(path("file"), path("clone"), UInt32(CLONE_NOFOLLOW)), ENOTSUP)
        XCTAssertFalse(exists("clone"))
        assertFails(clonefile(path("missing"), path("clone"), 0), ENOENT)
        assertFails(clonefile(path("file"), path("file"), 0), EEXIST)
    }
}
