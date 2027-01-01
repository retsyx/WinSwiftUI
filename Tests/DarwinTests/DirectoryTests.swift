import Foundation
import WinSDK
import WSUDarwin
import XCTest

/// Links: `O_NOFOLLOW` and `lstat` against junctions and symbolic links.
final class LinkTests: DarwinTestCase {
    /// Makes a junction, which needs no privilege.
    private func makeJunction(_ name: String, to target: String) throws {
        let link = path(name), destination = #"\??\"# + path(target)
        try FileManager.default.createDirectory(atPath: link, withIntermediateDirectories: false)
        let handle = link.withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING),
                DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw XCTSkip("could not open \(link): \(GetLastError())") }
        defer { CloseHandle(handle) }

        // A mount-point reparse buffer: the tag, the length of what follows,
        // four offsets and lengths, then the target twice, each terminated.
        let substitute = Array(destination.utf16), printed = Array(path(target).utf16)
        var names: [UInt16] = substitute + [0] + printed + [0]
        var buffer = [UInt8](repeating: 0, count: 16 + names.count * 2)
        buffer.withUnsafeMutableBytes { bytes in
            bytes.storeBytes(of: UInt32(0xA000_0003), toByteOffset: 0, as: UInt32.self)
            bytes.storeBytes(of: UInt16(8 + names.count * 2), toByteOffset: 4, as: UInt16.self)
            bytes.storeBytes(of: UInt16(0), toByteOffset: 8, as: UInt16.self)
            bytes.storeBytes(of: UInt16(substitute.count * 2), toByteOffset: 10, as: UInt16.self)
            bytes.storeBytes(of: UInt16(substitute.count * 2 + 2), toByteOffset: 12, as: UInt16.self)
            bytes.storeBytes(of: UInt16(printed.count * 2), toByteOffset: 14, as: UInt16.self)
            names.withUnsafeMutableBytes { bytes.baseAddress!.advanced(by: 16).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        }
        var returned: DWORD = 0
        let setReparsePoint: DWORD = 0x0009_00A4
        guard DeviceIoControl(handle, setReparsePoint, &buffer, DWORD(buffer.count), nil, 0, &returned, nil) else {
            throw XCTSkip("this volume refused a junction: error \(GetLastError())")
        }
    }

    /// Makes a symbolic link, or skips the test where the machine does not
    /// let this user make one.
    private func makeSymbolicLink(_ name: String, to target: String, directory: Bool = false) throws {
        let unprivileged: DWORD = 0x2
        let flags = unprivileged | (directory ? DWORD(SYMBOLIC_LINK_FLAG_DIRECTORY) : 0)
        let made = path(name).withCString(encodedAs: UTF16.self) { link in
            path(target).withCString(encodedAs: UTF16.self) { CreateSymbolicLinkW(link, $0, flags) }
        }
        guard made != 0 else {
            throw XCTSkip("""
                this machine does not let the user create symbolic links (error \(GetLastError())); \
                turn on Developer Mode or run elevated to run this test. Junctions cover the same code without the privilege.
                """)
        }
    }

    func testNoFollowAndStatusAgainstAJunction() throws {
        try FileManager.default.createDirectory(atPath: path("target"), withIntermediateDirectories: false)
        try make("target/inner.txt", containing: "inside")
        try makeJunction("link", to: "target")

        // lstat reports the link; the target is a directory.
        XCTAssertEqual(status("link").st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(status("target").st_mode & S_IFMT, S_IFDIR)
        XCTAssertNotEqual(status("link").st_ino, status("target").st_ino)

        // O_NOFOLLOW refuses the link, with or without O_DIRECTORY.
        assertFails(open(path("link"), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC), ELOOP)
        assertFails(open(path("link"), O_RDONLY | O_NOFOLLOW), ELOOP)
        assertFails(open(path("link"), O_EVTONLY | O_DIRECTORY | O_NOFOLLOW), ELOOP)

        // Without it the link is followed, to the target itself.
        let followed = open(path("link"), O_RDONLY | O_DIRECTORY)
        XCTAssertGreaterThanOrEqual(followed, 0, "errno \(errno)")
        var info = stat()
        XCTAssertEqual(fstat(followed, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFDIR)
        XCTAssertEqual(info.st_ino, status("target").st_ino)
        XCTAssertEqual(close(followed), 0)

        // The same relative to a directory descriptor.
        let parent = open(path(""), O_RDONLY | O_DIRECTORY)
        assertFails(openat(parent, "link", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC), ELOOP)
        // O_NOFOLLOW is about the last component only: a link on the way is followed.
        let inner = openat(parent, "link/inner.txt", O_RDONLY | O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(inner, 0, "errno \(errno)")
        XCTAssertEqual(readAll(inner), "inside")
        XCTAssertEqual(close(inner), 0)

        // A refused open changes nothing, whatever else it asked for.
        assertFails(open(path("link"), O_RDWR | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600), ELOOP)
        assertFails(openat(parent, "link", O_WRONLY | O_TRUNC | O_NOFOLLOW), ELOOP)
        // O_EXCL never creates through a link, and never opens one.
        assertFails(open(path("link"), O_WRONLY | O_CREAT | O_EXCL, 0o600), EEXIST)
        assertFails(openat(parent, "link", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600), EEXIST)
        assertFails(mkdirat(parent, "link", 0o700), EEXIST)
        XCTAssertEqual(status("link").st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(contents("target/inner.txt"), "inside")

        // A rename moves the link, not what it points at.
        XCTAssertEqual(renameat(parent, "link", parent, "moved-link"), 0, "errno \(errno)")
        XCTAssertEqual(status("moved-link").st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(status("target").st_mode & S_IFMT, S_IFDIR)
        XCTAssertEqual(renameat(parent, "moved-link", parent, "link"), 0)

        // Removing the link leaves what it pointed at.
        assertFails(unlinkat(parent, "link", AT_REMOVEDIR), ENOTDIR)
        XCTAssertEqual(unlinkat(parent, "link", 0), 0, "errno \(errno)")
        XCTAssertFalse(exists("link"))
        XCTAssertEqual(contents("target/inner.txt"), "inside")
        XCTAssertEqual(close(parent), 0)
    }

    /// A link whose target has gone is still a link, and still in the way.
    func testADanglingJunction() throws {
        try FileManager.default.createDirectory(atPath: path("target"), withIntermediateDirectories: false)
        try makeJunction("link", to: "target")
        XCTAssertEqual(unlinkat(AT_FDCWD, path("target"), AT_REMOVEDIR), 0, "errno \(errno)")

        XCTAssertEqual(status("link").st_mode & S_IFMT, S_IFLNK)
        assertFails(open(path("link"), O_RDONLY | O_DIRECTORY), ENOENT)
        assertFails(open(path("link"), O_RDONLY | O_DIRECTORY | O_NOFOLLOW), ELOOP)
        assertFails(open(path("link"), O_WRONLY | O_CREAT | O_EXCL, 0o600), EEXIST)
        XCTAssertFalse(exists("target"), "nothing may be created through the link")
        XCTAssertEqual(unlinkat(AT_FDCWD, path("link"), 0), 0, "errno \(errno)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path("link")))
    }

    func testNoFollowAndStatusAgainstASymbolicLink() throws {
        try make("target.txt", containing: "the target")
        try makeSymbolicLink("link.txt", to: "target.txt")

        XCTAssertEqual(status("link.txt").st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(status("target.txt").st_mode & S_IFMT, S_IFREG)

        assertFails(open(path("link.txt"), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC), ELOOP)
        let parent = open(path(""), O_RDONLY | O_DIRECTORY)
        assertFails(openat(parent, "link.txt", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC), ELOOP)
        // A refused open must not have touched the target.
        assertFails(open(path("link.txt"), O_WRONLY | O_TRUNC | O_NOFOLLOW), ELOOP)
        assertFails(openat(parent, "link.txt", O_RDWR | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600), ELOOP)
        XCTAssertEqual(contents("target.txt"), "the target")
        XCTAssertEqual(status("link.txt").st_mode & S_IFMT, S_IFLNK)

        // Followed without the flag.
        let followed = open(path("link.txt"), O_RDONLY)
        XCTAssertGreaterThanOrEqual(followed, 0, "errno \(errno)")
        XCTAssertEqual(readAll(followed), "the target")
        var info = stat()
        XCTAssertEqual(fstat(followed, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(close(followed), 0)

        // O_EXCL does not create through a link whose target is missing.
        try makeSymbolicLink("dangling", to: "nowhere")
        assertFails(open(path("dangling"), O_WRONLY | O_CREAT | O_EXCL, 0o600), EEXIST)
        assertFails(openat(parent, "dangling", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600), EEXIST)
        XCTAssertFalse(exists("nowhere"))

        // A link to a directory.
        try FileManager.default.createDirectory(atPath: path("folder"), withIntermediateDirectories: false)
        try makeSymbolicLink("folder-link", to: "folder", directory: true)
        XCTAssertEqual(status("folder-link").st_mode & S_IFMT, S_IFLNK)
        assertFails(openat(parent, "folder-link", O_RDONLY | O_DIRECTORY | O_NOFOLLOW), ELOOP)
        XCTAssertEqual(unlinkat(parent, "folder-link", 0), 0, "errno \(errno)")
        XCTAssertTrue(exists("folder"))
        XCTAssertEqual(close(parent), 0)
    }
}

/// `openat`, `mkdirat`, `unlinkat` and `renameat`: lookups relative to an open directory.
final class DirectoryRelativeTests: DarwinTestCase {
    private func makeDirectory(_ name: String) throws {
        try FileManager.default.createDirectory(atPath: path(name), withIntermediateDirectories: true)
    }

    private func openDirectory(_ name: String) -> Int32 {
        let descriptor = open(path(name), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        return descriptor
    }

    func testCreateWriteAndReadBelowADirectoryDescriptor() throws {
        try makeDirectory("work")
        let directory = openDirectory("work")

        let created = openat(directory, "note", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(created, 0, "errno \(errno)")
        XCTAssertEqual(writeAll(created, "relative"), 8)
        XCTAssertEqual(close(created), 0)
        XCTAssertEqual(contents("work/note"), "relative")
        assertFails(openat(directory, "note", O_WRONLY | O_CREAT | O_EXCL, 0o600), EEXIST)
        assertFails(openat(directory, "absent", O_RDONLY), ENOENT)

        let reader = openat(directory, "note", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(reader, 0)
        var info = stat()
        XCTAssertEqual(fstat(reader, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(info.st_nlink, 1)
        XCTAssertEqual(info.st_size, 8)
        XCTAssertEqual(readAll(reader), "relative")
        XCTAssertEqual(close(reader), 0)

        // Directories below the descriptor, one level at a time as Mac code walks them.
        XCTAssertEqual(mkdirat(directory, "sub", 0o700), 0, "errno \(errno)")
        assertFails(mkdirat(directory, "sub", 0o700), EEXIST)
        assertFails(mkdirat(directory, "absent/deeper", 0o700), ENOENT)
        let sub = openat(directory, "sub", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(sub, 0, "errno \(errno)")
        let nested = openat(sub, "deep.txt", O_WRONLY | O_CREAT | O_EXCL, 0o600)
        XCTAssertGreaterThanOrEqual(nested, 0)
        XCTAssertEqual(close(nested), 0)
        XCTAssertTrue(exists("work/sub/deep.txt"))
        // A path of several components.
        for spelled in ["sub/deep.txt", "./sub//deep.txt"] {
            let found = openat(directory, spelled, O_RDONLY)
            XCTAssertGreaterThanOrEqual(found, 0, "\(spelled): errno \(errno)")
            XCTAssertEqual(close(found), 0)
        }
        // Only `/` separates in a Mac app's path: a `\` is part of a name (NameFormTests).
        assertFails(openat(directory, #"sub\deep.txt"#, O_RDONLY), ENOENT)
        XCTAssertEqual(mkdirat(directory, "sub/lower", 0o755), 0, "errno \(errno)")
        XCTAssertTrue(exists("work/sub/lower"))

        // O_DIRECTORY and its opposite apply here too.
        assertFails(openat(directory, "note", O_RDONLY | O_DIRECTORY), ENOTDIR)
        assertFails(openat(directory, "sub", O_WRONLY), EISDIR)
        // A lookup cannot climb out of the directory it starts in.
        assertFails(openat(directory, "../outside", O_RDONLY), ENOTSUP)
        assertFails(openat(directory, "sub/../note", O_RDONLY), ENOTSUP)
        // The descriptor must be a directory.
        let file = open(path("work/note"), O_RDONLY)
        assertFails(openat(file, "x", O_RDONLY), ENOTDIR)
        assertFails(mkdirat(file, "x", 0o700), ENOTDIR)
        XCTAssertEqual(close(file), 0)

        // An absolute path ignores the descriptor, and AT_FDCWD means "no descriptor".
        let absolute = openat(directory, path("work/note"), O_RDONLY)
        XCTAssertGreaterThanOrEqual(absolute, 0)
        XCTAssertEqual(close(absolute), 0)
        let viaCurrent = openat(AT_FDCWD, path("work/note"), O_RDONLY)
        XCTAssertGreaterThanOrEqual(viaCurrent, 0)
        XCTAssertEqual(close(viaCurrent), 0)

        XCTAssertEqual(close(sub), 0)
        XCTAssertEqual(close(directory), 0)
    }

    /// The reason for `openat`: the lookup starts at the directory that is
    /// open, not at whatever now has the name it was opened by.
    func testLookupStillReachesTheDirectoryAfterItIsRenamed() throws {
        try makeDirectory("workspace")
        try make("workspace/secret", containing: "original")
        let directory = openDirectory("workspace")
        var before = stat()
        XCTAssertEqual(fstat(directory, &before), 0)

        // The directory is moved away while open, and a decoy takes its place.
        XCTAssertEqual(rename(path("workspace"), path("moved")), 0, "renaming an open directory: errno \(errno)")
        try makeDirectory("workspace")
        try make("workspace/secret", containing: "decoy")

        var after = stat()
        XCTAssertEqual(fstat(directory, &after), 0)
        XCTAssertEqual(after.st_ino, before.st_ino)
        XCTAssertNotEqual(status("workspace").st_ino, before.st_ino)
        XCTAssertEqual(status("moved").st_ino, before.st_ino)

        let found = openat(directory, "secret", O_RDONLY | O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(found, 0, "errno \(errno)")
        XCTAssertEqual(readAll(found), "original")
        XCTAssertEqual(close(found), 0)

        // Everything else relative to the descriptor lands in the moved directory too.
        let created = openat(directory, "new", O_WRONLY | O_CREAT | O_EXCL, 0o600)
        XCTAssertGreaterThanOrEqual(created, 0)
        XCTAssertEqual(close(created), 0)
        XCTAssertEqual(mkdirat(directory, "made", 0o700), 0)
        XCTAssertEqual(renameat(directory, "new", directory, "renamed"), 0, "errno \(errno)")
        XCTAssertEqual(unlinkat(directory, "secret", 0), 0, "errno \(errno)")
        XCTAssertEqual(
            Set(try FileManager.default.contentsOfDirectory(atPath: path("moved"))), ["renamed", "made"])
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: path("workspace"))), ["secret"])
        XCTAssertEqual(contents("workspace/secret"), "decoy")
        XCTAssertEqual(close(directory), 0)
    }

    func testUnlinkat() throws {
        try makeDirectory("work/full")
        try makeDirectory("work/empty")
        try make("work/file", containing: "x")
        try make("work/full/child")
        let directory = openDirectory("work")

        XCTAssertEqual(unlinkat(directory, "file", 0), 0, "errno \(errno)")
        XCTAssertFalse(exists("work/file"))
        assertFails(unlinkat(directory, "file", 0), ENOENT)

        // A directory goes only with AT_REMOVEDIR, and only when empty.
        assertFails(unlinkat(directory, "empty", 0), EPERM)
        assertFails(unlinkat(directory, "full", AT_REMOVEDIR), ENOTEMPTY)
        XCTAssertEqual(unlinkat(directory, "full/child", 0), 0, "errno \(errno)")
        XCTAssertEqual(unlinkat(directory, "full", AT_REMOVEDIR), 0, "errno \(errno)")
        XCTAssertEqual(unlinkat(directory, "empty", AT_REMOVEDIR), 0)
        XCTAssertFalse(exists("work/full"))
        XCTAssertFalse(exists("work/empty"))

        // AT_REMOVEDIR refuses a file, and other flags are refused.
        try make("work/plain")
        assertFails(unlinkat(directory, "plain", AT_REMOVEDIR), ENOTDIR)
        assertFails(unlinkat(directory, "plain", 0x4000), EINVAL)
        assertFails(unlinkat(directory, "../work", AT_REMOVEDIR), ENOTSUP)

        // A read-only file is removed, as POSIX removes one: what counts is the directory.
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: path("work/plain"))
        XCTAssertEqual(unlinkat(directory, "plain", 0), 0, "errno \(errno)")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: path("work")), [])
        XCTAssertEqual(close(directory), 0)

        // With AT_FDCWD and a full path.
        XCTAssertEqual(unlinkat(AT_FDCWD, path("work"), AT_REMOVEDIR), 0, "errno \(errno)")
        XCTAssertFalse(exists("work"))
    }

    func testRenameat() throws {
        try makeDirectory("from")
        try makeDirectory("to")
        try make("from/a", containing: "A")
        try make("to/taken", containing: "old")
        let source = openDirectory("from"), destination = openDirectory("to")

        // Within one directory, as Mac code publishes a file it wrote under a temporary name.
        XCTAssertEqual(renameat(source, "a", source, "b"), 0, "errno \(errno)")
        XCTAssertEqual(contents("from/b"), "A")
        XCTAssertFalse(exists("from/a"))
        // To another directory, replacing what is there.
        XCTAssertEqual(renameat(source, "b", destination, "taken"), 0, "errno \(errno)")
        XCTAssertEqual(contents("to/taken"), "A")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: path("from")), [])

        assertFails(renameat(source, "absent", destination, "x"), ENOENT)
        assertFails(renameat(source, "../to/taken", destination, "x"), ENOTSUP)
        // With AT_FDCWD on one side and a descriptor on the other.
        XCTAssertEqual(renameat(AT_FDCWD, path("to/taken"), source, "back"), 0, "errno \(errno)")
        XCTAssertEqual(contents("from/back"), "A")
        XCTAssertEqual(close(source), 0)
        XCTAssertEqual(close(destination), 0)
    }
}
