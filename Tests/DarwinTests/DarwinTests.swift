import Foundation
import WSUDarwin
import XCTest

/// The table itself: Docs/darwin-descriptors.md, "The table".
final class DescriptorTableTests: DarwinTestCase {
    /// Every number below `descriptor` is in use, so `descriptor` was the lowest free one.
    private func assertWasLowestFree(_ descriptor: Int32, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThanOrEqual(descriptor, 3, file: file, line: line)
        // (0, 1 and 2 are taken even in a process that has no standard handles.)
        for lower in 0..<max(descriptor, 0) where lower > 2 || hasStandardHandle(lower) {
            XCTAssertNotEqual(fcntl(lower, F_GETFD), -1, "descriptor \(lower), below \(descriptor), is free", file: file, line: line)
        }
    }

    func testStandardDescriptorsExist() {
        for descriptor in Int32(0)...2 {
            guard hasStandardHandle(descriptor) else {
                // No such standard handle: the number is taken, and calls on it fail.
                print("note: this process has no standard handle \(descriptor)")
                assertFails(fcntl(descriptor, F_GETFD), EBADF)
                continue
            }
            XCTAssertNotEqual(fcntl(descriptor, F_GETFD), -1, "descriptor \(descriptor) should exist")
            XCTAssertEqual(fcntl(descriptor, F_GETFL) & O_ACCMODE, descriptor == 0 ? O_RDONLY : O_WRONLY)
            var info = stat()
            XCTAssertEqual(fstat(descriptor, &info), 0)
            var entry = pollfd(fd: descriptor, events: 0, revents: 0)
            _ = poll(&entry, 1, 0)
            XCTAssertEqual(Int32(entry.revents) & POLLNVAL, 0, "a standard descriptor is not reported as invalid")
        }
        // Whatever the process was given, nothing that is opened lands below 3.
        let opened = open(path("a"), O_RDWR | O_CREAT, 0o600)
        XCTAssertGreaterThanOrEqual(opened, 3)
        XCTAssertEqual(close(opened), 0)
    }

    func testNewDescriptorIsTheLowestFreeAndIsReusedAfterClose() {
        let first = open(path("a"), O_RDWR | O_CREAT, 0o600)
        assertWasLowestFree(first)
        let second = open(path("b"), O_RDWR | O_CREAT, 0o600)
        assertWasLowestFree(second)
        let third = open(path("c"), O_RDWR | O_CREAT, 0o600)
        assertWasLowestFree(third)
        XCTAssertTrue(first < second && second < third)

        // The middle one is closed, so its number is the lowest free again.
        XCTAssertEqual(close(second), 0)
        let reused = open(path("d"), O_RDWR | O_CREAT, 0o600)
        XCTAssertEqual(reused, second)
        var ends: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&ends), 0)
        assertWasLowestFree(ends[0])
        assertWasLowestFree(ends[1])
        XCTAssertGreaterThan(ends[0], third)

        for descriptor in [first, reused, third, ends[0], ends[1]] { XCTAssertEqual(close(descriptor), 0) }
    }

    func testDuplicateTakesTheLowestFreeAtOrAboveTheMinimum() {
        let original = open(path("a"), O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        XCTAssertEqual(fcntl(original, F_GETFD), FD_CLOEXEC)

        let high = fcntl(original, F_DUPFD, 200)
        XCTAssertGreaterThanOrEqual(high, 200)
        for lower in 200..<high { XCTAssertNotEqual(fcntl(lower, F_GETFD), -1) }
        XCTAssertEqual(fcntl(high, F_GETFD), 0, "F_DUPFD clears FD_CLOEXEC on the copy")
        let next = fcntl(original, F_DUPFD_CLOEXEC, 200)
        XCTAssertGreaterThan(next, high)
        XCTAssertEqual(fcntl(next, F_GETFD), FD_CLOEXEC)

        // FD_CLOEXEC is the descriptor's own; the file position is shared.
        XCTAssertEqual(fcntl(next, F_SETFD, 0), 0)
        XCTAssertEqual(fcntl(next, F_GETFD), 0)
        XCTAssertEqual(fcntl(original, F_GETFD), FD_CLOEXEC)
        XCTAssertEqual(writeAll(original, "abc"), 3)
        XCTAssertEqual(writeAll(high, "def"), 3)
        XCTAssertEqual(contents("a"), "abcdef")

        // The copy outlives the original.
        XCTAssertEqual(close(original), 0)
        XCTAssertEqual(writeAll(next, "ghi"), 3)
        XCTAssertEqual(contents("a"), "abcdefghi")
        XCTAssertEqual(close(high), 0)
        XCTAssertEqual(close(next), 0)
        assertFails(fcntl(0, F_DUPFD, -1), EINVAL)
    }

    func testClosedAndNeverOpenedDescriptorsFailWithEBADF() {
        let descriptor = open(path("a"), O_RDWR | O_CREAT, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        XCTAssertEqual(close(descriptor), 0)

        var byte: UInt8 = 0
        var info = stat()
        for bad in [descriptor, 9_999, 70_000, -1, -7] {
            assertFails(close(bad), EBADF, "close(\(bad))")
            assertFails(read(bad, &byte, 1), EBADF, "read(\(bad))")
            assertFails(write(bad, &byte, 1), EBADF, "write(\(bad))")
            assertFails(pread(bad, &byte, 1, 0), EBADF, "pread(\(bad))")
            assertFails(fstat(bad, &info), EBADF, "fstat(\(bad))")
            assertFails(fsync(bad), EBADF, "fsync(\(bad))")
            assertFails(fcntl(bad, F_GETFD), EBADF, "F_GETFD(\(bad))")
            assertFails(fcntl(bad, F_SETFD, FD_CLOEXEC), EBADF, "F_SETFD(\(bad))")
            assertFails(fcntl(bad, F_GETFL), EBADF, "F_GETFL(\(bad))")
            assertFails(fcntl(bad, F_DUPFD_CLOEXEC, 3), EBADF, "F_DUPFD_CLOEXEC(\(bad))")
            assertFails(fcntl(bad, F_SETNOSIGPIPE, 1), EBADF, "F_SETNOSIGPIPE(\(bad))")
            assertFails(flock(bad, LOCK_SH), EBADF, "flock(\(bad))")
            assertFails(openat(bad, "x", O_RDONLY), EBADF, "openat(\(bad))")
            assertFails(mkdirat(bad, "x", 0o700), EBADF, "mkdirat(\(bad))")
            assertFails(unlinkat(bad, "x", 0), EBADF, "unlinkat(\(bad))")
            assertFails(renameat(bad, "x", bad, "y"), EBADF, "renameat(\(bad))")
        }
        // poll reports a descriptor that is not open in its entry, and skips a negative one.
        var entries = [pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0), pollfd(fd: -1, events: Int16(POLLIN), revents: 7)]
        XCTAssertEqual(poll(&entries, 2, 0), 1)
        XCTAssertEqual(Int32(entries[0].revents), POLLNVAL)
        XCTAssertEqual(entries[1].revents, 0)
    }

    func testControlOperationsOutsideTheDesignFailWithEINVAL() {
        let descriptor = open(path("a"), O_RDWR | O_CREAT, 0o600)
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        assertFails(fcntl(descriptor, F_GETPATH, &buffer), EINVAL)
        assertFails(fcntl(descriptor, F_GETNOSIGPIPE), EINVAL)
        assertFails(fcntl(descriptor, 12_345, 0), EINVAL)
        XCTAssertEqual(fcntl(descriptor, F_SETNOSIGPIPE, 1), 0)
        XCTAssertEqual(fcntl(descriptor, F_FULLFSYNC), 0)
        XCTAssertEqual(close(descriptor), 0)
    }

    func testOpeningAndClosingFromSeveralThreads() {
        let threads = 8, rounds = 150
        let lock = NSLock()
        var inUse = Set<Int32>()
        var failures: [String] = []
        func claim(_ descriptor: Int32) {
            lock.withLock {
                if descriptor < 0 { failures.append("a call failed with errno \(errno)") }
                else if !inUse.insert(descriptor).inserted { failures.append("descriptor \(descriptor) was handed out twice") }
            }
        }
        func release(_ descriptor: Int32) {
            // Give the number up before closing: it may be handed out again at once.
            lock.withLock { _ = inUse.remove(descriptor) }
            if close(descriptor) != 0 { lock.withLock { failures.append("close(\(descriptor)) failed with errno \(errno)") } }
        }

        DispatchQueue.concurrentPerform(iterations: threads) { thread in
            for round in 0..<rounds {
                let file = open(path("t\(thread)"), O_RDWR | O_CREAT | O_APPEND, 0o600)
                claim(file)
                var ends: [Int32] = [-1, -1]
                if pipe(&ends) != 0 { lock.withLock { failures.append("pipe failed with errno \(errno)") } }
                claim(ends[0])
                claim(ends[1])
                let copy = fcntl(file, F_DUPFD_CLOEXEC, 3)
                claim(copy)

                var byte = UInt8(truncatingIfNeeded: round)
                if write(ends[1], &byte, 1) != 1 || read(ends[0], &byte, 1) != 1 || write(copy, &byte, 1) != 1 {
                    lock.withLock { failures.append("input or output failed with errno \(errno)") }
                }
                for descriptor in [file, ends[0], ends[1], copy] where descriptor >= 0 { release(descriptor) }
            }
        }
        XCTAssertEqual(failures, [])
        XCTAssertTrue(inUse.isEmpty)
        for thread in 0..<threads {
            XCTAssertEqual(try? Data(contentsOf: folder.appendingPathComponent("t\(thread)")).count, rounds)
        }
    }
}

/// `open` and its flags: Docs/darwin-descriptors.md, "open, openat".
final class OpenTests: DarwinTestCase {
    func testOpenWriteReadClose() throws {
        let file = path("data.bin")
        let writer = open(file, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(writer, 0)
        let bytes: [UInt8] = [1, 2, 3, 10, 13, 26, 255]
        XCTAssertEqual(write(writer, bytes, bytes.count), bytes.count)
        XCTAssertEqual(fsync(writer), 0)
        var buffer = [UInt8](repeating: 0, count: 16)
        assertFails(read(writer, &buffer, buffer.count), EBADF, "a descriptor opened for writing does not read")
        XCTAssertEqual(close(writer), 0)

        let reader = open(file, O_RDONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(reader, 0)
        XCTAssertEqual(read(reader, &buffer, buffer.count), bytes.count)
        XCTAssertEqual(Array(buffer.prefix(bytes.count)), bytes)
        XCTAssertEqual(read(reader, &buffer, buffer.count), 0)
        assertFails(write(reader, bytes, 1), EBADF, "a descriptor opened for reading does not write")

        // pread reads at an offset and leaves the position where it was.
        var two = [UInt8](repeating: 0, count: 2)
        XCTAssertEqual(pread(reader, &two, 2, 3), 2)
        XCTAssertEqual(two, [10, 13])
        XCTAssertEqual(pread(reader, &two, 2, 100), 0)
        XCTAssertEqual(read(reader, &buffer, buffer.count), 0)
        XCTAssertEqual(close(reader), 0)
    }

    func testCreateAndExclusive() throws {
        assertFails(open(path("absent"), O_RDONLY), ENOENT)
        assertFails(open(path("absent"), O_WRONLY | O_TRUNC), ENOENT)
        assertFails(open(path("no-such-folder/file"), O_WRONLY | O_CREAT, 0o600), ENOENT)
        assertFails(open(path("file"), O_ACCMODE), EINVAL)
        assertFails(open("", O_RDONLY), ENOENT)
        XCTAssertFalse(exists("absent"))

        // O_CREAT makes the file, and opens it if it is there.
        let created = open(path("file"), O_WRONLY | O_CREAT, 0o600)
        XCTAssertGreaterThanOrEqual(created, 0)
        XCTAssertEqual(writeAll(created, "kept"), 4)
        XCTAssertEqual(close(created), 0)
        let again = open(path("file"), O_RDWR | O_CREAT, 0o600)
        XCTAssertGreaterThanOrEqual(again, 0)
        XCTAssertEqual(readAll(again), "kept")
        XCTAssertEqual(close(again), 0)

        // O_EXCL refuses a file that exists, and leaves it alone.
        assertFails(open(path("file"), O_WRONLY | O_CREAT | O_EXCL, 0o600), EEXIST)
        assertFails(open(path("file"), O_WRONLY | O_CREAT | O_EXCL | O_TRUNC, 0o600), EEXIST)
        XCTAssertEqual(contents("file"), "kept")
        let fresh = open(path("fresh"), O_WRONLY | O_CREAT | O_EXCL, 0o600)
        XCTAssertGreaterThanOrEqual(fresh, 0)
        XCTAssertEqual(close(fresh), 0)
    }

    func testTruncate() throws {
        try make("file", containing: "0123456789")
        let kept = open(path("file"), O_WRONLY)
        XCTAssertEqual(close(kept), 0)
        XCTAssertEqual(contents("file"), "0123456789")

        let cut = open(path("file"), O_WRONLY | O_TRUNC)
        var info = stat()
        XCTAssertEqual(fstat(cut, &info), 0)
        XCTAssertEqual(info.st_size, 0)
        XCTAssertEqual(writeAll(cut, "new"), 3)
        XCTAssertEqual(close(cut), 0)
        XCTAssertEqual(contents("file"), "new")

        let both = open(path("file"), O_RDWR | O_CREAT | O_TRUNC, 0o600)
        XCTAssertEqual(close(both), 0)
        XCTAssertEqual(contents("file"), "")
        let made = open(path("made"), O_RDWR | O_CREAT | O_TRUNC, 0o600)
        XCTAssertGreaterThanOrEqual(made, 0)
        XCTAssertEqual(close(made), 0)
        XCTAssertEqual(contents("made"), "")
    }

    func testAppend() throws {
        let appender = open(path("log"), O_WRONLY | O_CREAT | O_APPEND, 0o600)
        XCTAssertEqual(fcntl(appender, F_GETFL), O_WRONLY | O_APPEND)
        XCTAssertEqual(writeAll(appender, "one"), 3)

        // Another descriptor writes at its own position, the start.
        let plain = open(path("log"), O_WRONLY)
        XCTAssertEqual(writeAll(plain, "X"), 1)
        XCTAssertEqual(contents("log"), "Xne")
        // Every write of the appending one goes to the end, wherever others wrote.
        XCTAssertEqual(writeAll(appender, "two"), 3)
        XCTAssertEqual(writeAll(plain, "Y"), 1)
        XCTAssertEqual(writeAll(appender, "!"), 1)
        XCTAssertEqual(contents("log"), "XYetwo!")

        // F_SETFL turns appending on and off.
        XCTAssertEqual(fcntl(plain, F_SETFL, O_APPEND), 0)
        XCTAssertEqual(fcntl(plain, F_GETFL), O_WRONLY | O_APPEND)
        XCTAssertEqual(writeAll(plain, "?"), 1)
        XCTAssertEqual(contents("log"), "XYetwo!?")
        XCTAssertEqual(fcntl(appender, F_SETFL, 0), 0)
        XCTAssertEqual(fcntl(appender, F_GETFL), O_WRONLY)
        XCTAssertEqual(close(appender), 0)
        XCTAssertEqual(close(plain), 0)
    }

    func testDirectories() throws {
        try make("file")
        let directory = open(path(""), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(directory, 0)
        var info = stat()
        XCTAssertEqual(fstat(directory, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFDIR)
        var byte: UInt8 = 0
        assertFails(read(directory, &byte, 1), EISDIR)
        XCTAssertEqual(close(directory), 0)

        // O_DIRECTORY refuses what is not a directory.
        assertFails(open(path("file"), O_RDONLY | O_DIRECTORY), ENOTDIR)
        // A directory opens for reading without the flag, and never for writing.
        let plain = open(path(""), O_RDONLY)
        XCTAssertGreaterThanOrEqual(plain, 0)
        XCTAssertEqual(close(plain), 0)
        assertFails(open(path(""), O_WRONLY), EISDIR)
        assertFails(open(path(""), O_RDWR | O_DIRECTORY), EISDIR)

        // O_EVTONLY: enough to stat and to watch, not to read.
        let watched = open(path(""), O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(watched, 0)
        XCTAssertEqual(fstat(watched, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFDIR)
        XCTAssertEqual(close(watched), 0)
    }

    func testAnOpenFileCanBeRenamedAndRemoved() throws {
        let descriptor = open(path("first"), O_RDWR | O_CREAT | O_EXCL, 0o600)
        XCTAssertEqual(writeAll(descriptor, "still "), 6)
        var before = stat()
        XCTAssertEqual(fstat(descriptor, &before), 0)
        XCTAssertEqual(before.st_nlink, 1)

        XCTAssertEqual(rename(path("first"), path("second")), 0, "errno \(errno)")
        XCTAssertFalse(exists("first"))
        XCTAssertEqual(writeAll(descriptor, "here"), 4)
        XCTAssertEqual(contents("second"), "still here")
        var renamed = stat()
        XCTAssertEqual(fstat(descriptor, &renamed), 0)
        XCTAssertEqual(renamed.st_ino, before.st_ino)
        XCTAssertEqual(renamed.st_dev, before.st_dev)

        // Removed while open: the name goes at once, the descriptor keeps
        // working, and it reports a file with no links.
        XCTAssertEqual(unlinkat(AT_FDCWD, path("second"), 0), 0, "errno \(errno)")
        XCTAssertFalse(exists("second"))
        var removed = stat()
        XCTAssertEqual(fstat(descriptor, &removed), 0)
        XCTAssertEqual(removed.st_nlink, 0)
        XCTAssertEqual(removed.st_size, 10)
        var buffer = [UInt8](repeating: 0, count: 16)
        XCTAssertEqual(pread(descriptor, &buffer, 16, 0), 10)

        // The name is free for a new file straight away.
        let replacement = open(path("second"), O_WRONLY | O_CREAT | O_EXCL, 0o600)
        XCTAssertGreaterThanOrEqual(replacement, 0, "errno \(errno)")
        XCTAssertEqual(close(replacement), 0)
        XCTAssertEqual(close(descriptor), 0)
    }

    func testStatusOfFileAndDirectory() throws {
        try Data(count: 1_234).write(to: folder.appendingPathComponent("sized.bin"))
        let info = status("sized.bin")
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(info.st_size, 1_234)
        XCTAssertEqual(info.st_nlink, 1)
        XCTAssertEqual(info.st_uid, getuid())
        XCTAssertGreaterThan(info.st_mtimespec.tv_sec, 1_600_000_000)
        XCTAssertGreaterThanOrEqual(info.st_ctimespec.tv_sec, info.st_birthtimespec.tv_sec)

        let descriptor = open(path("sized.bin"), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        var opened = stat()
        XCTAssertEqual(fstat(descriptor, &opened), 0)
        XCTAssertEqual(opened.st_ino, info.st_ino)
        XCTAssertEqual(opened.st_dev, info.st_dev)
        XCTAssertEqual(opened.st_size, 1_234)
        XCTAssertEqual(fcntl(descriptor, F_GETFL), O_RDONLY | O_NONBLOCK)
        XCTAssertEqual(close(descriptor), 0)

        // A second name for the file shows in the link count, which is what
        // Mac code checks to refuse hard links.
        XCTAssertEqual(status("").st_mode & S_IFMT, S_IFDIR)
        var missing = stat()
        assertFails(lstat(path("absent"), &missing), ENOENT)

        try link("other-name", to: "sized.bin")
        XCTAssertEqual(status("sized.bin").st_nlink, 2)
        XCTAssertEqual(status("other-name").st_ino, info.st_ino)
    }

    func testFsyncOnFilesAndDirectories() throws {
        try make("file", containing: "data")
        let writer = open(path("file"), O_WRONLY)
        XCTAssertEqual(fsync(writer), 0)
        XCTAssertEqual(close(writer), 0)
        let reader = open(path("file"), O_RDONLY)
        XCTAssertEqual(fsync(reader), 0, "errno \(errno)")
        XCTAssertEqual(fcntl(reader, F_FULLFSYNC), 0)
        XCTAssertEqual(close(reader), 0)
        // Mac code makes a rename durable by syncing the directory, opened for reading.
        let directory = open(path(""), O_RDONLY)
        XCTAssertEqual(fsync(directory), 0, "errno \(errno)")
        XCTAssertEqual(close(directory), 0)

        var ends: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&ends), 0)
        assertFails(fsync(ends[1]), EINVAL)
        XCTAssertEqual(close(ends[0]), 0)
        XCTAssertEqual(close(ends[1]), 0)
    }

    func testRealpathResolves() throws {
        try make("second.txt")
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        XCTAssertNotNil(realpath(path("second.txt"), &buffer))
        XCTAssertTrue(String(cString: buffer).hasSuffix("second.txt"))
        XCTAssertNil(realpath(path("absent"), &buffer))
        XCTAssertEqual(errno, ENOENT)
    }

    func testCopyfileAndExtendedAttributes() throws {
        try make("source", containing: "payload")
        XCTAssertEqual(copyfile(path("source"), path("copy"), nil, copyfile_flags_t(COPYFILE_CLONE)), 0, "errno \(errno)")
        XCTAssertEqual(contents("copy"), "payload")
        // A clone never replaces what is there.
        try make("taken", containing: "mine")
        assertFails(copyfile(path("source"), path("taken"), nil, copyfile_flags_t(COPYFILE_CLONE)), EEXIST)
        XCTAssertEqual(contents("taken"), "mine")
        assertFails(copyfile(path("absent"), path("other"), nil, copyfile_flags_t(COPYFILE_CLONE)), ENOENT)
        // A plain data copy replaces; with COPYFILE_EXCL it does not.
        XCTAssertEqual(copyfile(path("source"), path("taken"), nil, copyfile_flags_t(COPYFILE_DATA)), 0)
        XCTAssertEqual(contents("taken"), "payload")
        assertFails(copyfile(path("source"), path("taken"), nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL)), EEXIST)
        // What is not provided says so.
        assertFails(copyfile(path("source"), path("moved"), nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_MOVE)), ENOTSUP)
        assertFails(copyfile(path("source"), path("forced"), nil, copyfile_flags_t(COPYFILE_CLONE_FORCE)), ENOTSUP)
        assertFails(copyfile(path("source"), path("meta"), nil, copyfile_flags_t(COPYFILE_METADATA)), ENOTSUP)

        var info = [UInt8](repeating: 0, count: 32)
        let length = info.withUnsafeMutableBytes {
            getxattr(path("source"), "com.apple.FinderInfo", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        assertFails(length, ENOATTR)
    }

    func testConstantsHaveTheirDocumentedTypes() {
        let mode: mode_t = S_IFMT
        XCTAssertEqual(mode, 0o170000)
        XCTAssertEqual(Int16(POLLIN | POLLHUP | POLLERR), 0x19)
        XCTAssertEqual(pollfd(fd: 3, events: Int16(POLLOUT), revents: 0).events, 4)
        XCTAssertEqual(copyfile_flags_t(COPYFILE_CLONE), 1 << 24)
        XCTAssertEqual(UInt32(RENAME_EXCL), 4)
        XCTAssertEqual(String(cString: WSUDarwin.strerror(ENOENT)), "No such file or directory")
        XCTAssertNotEqual(ENOATTR, ENOENT)
        XCTAssertNil(WSUDarwin.signal(SIGPIPE, WSUDarwin.SIG_IGN))
    }
}
