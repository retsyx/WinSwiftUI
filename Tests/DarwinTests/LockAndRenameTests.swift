import Foundation
@testable import WSUDarwin
import XCTest

/// The way Mac code reaches `flock` where the structure of that name hides
/// the function. This must link against the symbol the shim exports, and it
/// must work on the same descriptors as the function does.
@_silgen_name("flock")
private func lockFile(_ descriptor: Int32, _ operation: Int32) -> Int32

/// `flock`: Docs/darwin-descriptors.md, "flock".
final class LockTests: DarwinTestCase {
    private func openLockFile() -> Int32 {
        let descriptor = open(path("lock"), O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        return descriptor
    }

    func testSharedAndExclusiveBetweenTwoDescriptors() {
        let first = openLockFile(), second = openLockFile()

        // Any number of shared locks; no exclusive one beside them.
        XCTAssertEqual(flock(first, LOCK_SH | LOCK_NB), 0)
        XCTAssertEqual(flock(second, LOCK_SH | LOCK_NB), 0)
        XCTAssertEqual(flock(second, LOCK_UN), 0)
        assertFails(flock(second, LOCK_EX | LOCK_NB), EWOULDBLOCK)
        // Asking again for what is held is fine.
        XCTAssertEqual(flock(first, LOCK_SH | LOCK_NB), 0)

        // One exclusive lock; nothing beside it.
        XCTAssertEqual(flock(first, LOCK_UN), 0)
        XCTAssertEqual(flock(second, LOCK_EX | LOCK_NB), 0)
        assertFails(flock(first, LOCK_SH | LOCK_NB), EWOULDBLOCK)
        assertFails(flock(first, LOCK_EX | LOCK_NB), EWOULDBLOCK)
        assertFails(lockFile(first, LOCK_EX | LOCK_NB), EWOULDBLOCK)

        // Converting, with nobody else holding the file.
        XCTAssertEqual(flock(second, LOCK_SH | LOCK_NB), 0)
        XCTAssertEqual(flock(first, LOCK_SH | LOCK_NB), 0)
        XCTAssertEqual(flock(first, LOCK_UN), 0)
        XCTAssertEqual(flock(second, LOCK_EX | LOCK_NB), 0)

        // Closing the descriptor lets the lock go.
        XCTAssertEqual(close(second), 0)
        XCTAssertEqual(lockFile(first, LOCK_EX | LOCK_NB), 0)
        XCTAssertEqual(flock(first, LOCK_UN), 0)
        XCTAssertEqual(flock(first, LOCK_UN), 0)
        assertFails(flock(first, LOCK_SH | LOCK_EX), EINVAL)
        assertFails(flock(first, 0), EINVAL)
        XCTAssertEqual(close(first), 0)
    }

    /// The lock is advisory: it keeps other lockers out and nobody else.
    func testALockDoesNotBlockReadingOrWriting() {
        let locker = openLockFile(), other = openLockFile()
        XCTAssertEqual(writeAll(other, "before"), 6)
        XCTAssertEqual(flock(locker, LOCK_EX), 0)

        XCTAssertEqual(writeAll(other, " during"), 7, "errno \(errno)")
        var buffer = [UInt8](repeating: 0, count: 32)
        XCTAssertEqual(pread(other, &buffer, 32, 0), 13, "errno \(errno)")
        XCTAssertEqual(String(decoding: buffer.prefix(13), as: UTF8.self), "before during")
        // So does a handle that knows nothing of the lock or of this module.
        XCTAssertEqual(contents("lock"), "before during")
        var info = stat()
        XCTAssertEqual(fstat(other, &info), 0)

        XCTAssertEqual(close(locker), 0)
        XCTAssertEqual(close(other), 0)
    }

    func testBlockingLockWaitsForTheHolder() {
        let holder = openLockFile(), waiter = openLockFile()
        XCTAssertEqual(flock(holder, LOCK_EX), 0)
        let started = Date()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { flock(holder, LOCK_UN) }
        XCTAssertEqual(flock(waiter, LOCK_SH), 0)
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 0.25, "the lock should have waited for the holder")
        XCTAssertEqual(close(holder), 0)
        XCTAssertEqual(close(waiter), 0)
    }

    /// A duplicate is the same open file, so it holds the same lock, and the
    /// lock lasts until the last of them is closed. Mac code hands such a
    /// duplicate to a worker process to keep a folder leased.
    func testADuplicateSharesTheLock() {
        let original = openLockFile(), other = openLockFile()
        XCTAssertEqual(flock(original, LOCK_SH | LOCK_NB), 0)
        let copy = fcntl(original, F_DUPFD_CLOEXEC, 3)
        XCTAssertGreaterThanOrEqual(copy, 3)
        XCTAssertEqual(flock(copy, LOCK_SH | LOCK_NB), 0)

        XCTAssertEqual(close(original), 0)
        assertFails(flock(other, LOCK_EX | LOCK_NB), EWOULDBLOCK, "the duplicate still holds the lock")
        XCTAssertEqual(close(copy), 0)
        XCTAssertEqual(flock(other, LOCK_EX | LOCK_NB), 0)
        XCTAssertEqual(close(other), 0)
    }

    func testAPipeDoesNotLock() {
        var ends: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&ends), 0)
        assertFails(flock(ends[0], LOCK_SH), ENOTSUP)
        XCTAssertEqual(close(ends[0]), 0)
        XCTAssertEqual(close(ends[1]), 0)
    }

    /// Another process takes the same lock the same way: one byte at the
    /// offset this module documents. It is a real process that does not use
    /// the shim, so this also pins down the protocol a helper written in
    /// another language would follow.
    func testSharedAndExclusiveBetweenTwoProcesses() throws {
        let code = """
            import ctypes, msvcrt, os, sys
            from ctypes import wintypes
            class OVERLAPPED(ctypes.Structure):
                _fields_ = [("Internal", ctypes.c_void_p), ("InternalHigh", ctypes.c_void_p),
                            ("Offset", wintypes.DWORD), ("OffsetHigh", wintypes.DWORD), ("hEvent", wintypes.HANDLE)]
            kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
            kernel32.LockFileEx.argtypes = [wintypes.HANDLE, wintypes.DWORD, wintypes.DWORD, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p]
            kernel32.UnlockFileEx.argtypes = [wintypes.HANDLE, wintypes.DWORD, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p]
            path, offset = sys.argv[1], int(sys.argv[2])
            handle = msvcrt.get_osfhandle(os.open(path, os.O_RDWR | os.O_BINARY))
            for line in sys.stdin:
                word = line.strip()
                where = OVERLAPPED(None, None, offset & 0xFFFFFFFF, offset >> 32, None)
                if word == "unlock":
                    kernel32.UnlockFileEx(handle, 0, 1, 0, ctypes.byref(where))
                    print("unlocked", flush=True)
                else:
                    flags = 1 | (2 if word == "exclusive" else 0)
                    print("locked" if kernel32.LockFileEx(handle, flags, 0, 1, 0, ctypes.byref(where)) else "busy", flush=True)
            """
        let (process, input, output) = try Tools.python(code, [path("lock"), String(OpenFile.lockOffset)])
        let descriptor = openLockFile()
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        func ask(_ word: String) -> String {
            try? input.fileHandleForWriting.write(contentsOf: Data((word + "\n").utf8))
            return output.readLine()
        }

        // The other process holds it exclusively: nothing for this one.
        XCTAssertEqual(ask("exclusive"), "locked")
        assertFails(flock(descriptor, LOCK_SH | LOCK_NB), EWOULDBLOCK)
        assertFails(flock(descriptor, LOCK_EX | LOCK_NB), EWOULDBLOCK)
        // The lock is still advisory across processes.
        XCTAssertEqual(writeAll(descriptor, "written under the other's lock"), 30, "errno \(errno)")
        XCTAssertEqual(ask("unlock"), "unlocked")

        // Both hold it shared; neither gets it exclusively.
        XCTAssertEqual(flock(descriptor, LOCK_SH | LOCK_NB), 0)
        XCTAssertEqual(ask("shared"), "locked")
        XCTAssertEqual(ask("exclusive"), "busy")
        assertFails(flock(descriptor, LOCK_EX | LOCK_NB), EWOULDBLOCK)
        // That failed conversion gave up the shared lock, as BSD's does.
        XCTAssertEqual(ask("unlock"), "unlocked")

        // This one holds it exclusively: nothing for the other.
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
        XCTAssertEqual(ask("shared"), "busy")
        XCTAssertEqual(ask("exclusive"), "busy")
        // Closing the descriptor releases it for the other process.
        XCTAssertEqual(close(descriptor), 0)
        XCTAssertEqual(ask("exclusive"), "locked")
    }
}

/// `rename`, `renameat` and `renamex_np`: Docs/darwin-descriptors.md.
final class RenameTests: DarwinTestCase {
    private func makeDirectory(_ name: String, with file: String) throws {
        try FileManager.default.createDirectory(atPath: path(name), withIntermediateDirectories: false)
        try make(name + "/" + file, containing: name)
    }

    private func listing(_ name: String = "") -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path(name))) ?? []).sorted()
    }

    func testRenameReplacesTheDestination() throws {
        try make("first", containing: "1")
        try make("second", containing: "2")
        XCTAssertEqual(rename(path("first"), path("second")), 0, "errno \(errno)")
        XCTAssertEqual(listing(), ["second"])
        XCTAssertEqual(contents("second"), "1")
        assertFails(rename(path("first"), path("third")), ENOENT)

        // The destination is replaced even while somebody has it open, and
        // whoever has it open keeps the old file.
        try make("newer", containing: "3")
        let holder = open(path("second"), O_RDONLY)
        XCTAssertEqual(rename(path("newer"), path("second")), 0, "replacing an open file: errno \(errno)")
        XCTAssertEqual(contents("second"), "3")
        XCTAssertEqual(readAll(holder), "1")
        XCTAssertEqual(close(holder), 0)
        XCTAssertEqual(listing(), ["second"])

        // A directory moves with what is in it.
        try makeDirectory("folder", with: "inside")
        XCTAssertEqual(rename(path("folder"), path("elsewhere")), 0, "errno \(errno)")
        XCTAssertEqual(contents("elsewhere/inside"), "folder")
    }

    /// What a rename does when a directory is on either side of it.
    func testRenameAndDirectories() throws {
        try makeDirectory("full", with: "kept")
        try FileManager.default.createDirectory(atPath: path("empty"), withIntermediateDirectories: false)
        try makeDirectory("moving", with: "cargo")
        try make("file", containing: "f")

        // A directory that has something in it is never replaced.
        assertFails(rename(path("moving"), path("full")), ENOTEMPTY)
        XCTAssertEqual(listing("full"), ["kept"])
        XCTAssertEqual(listing("moving"), ["cargo"])
        // A file does not replace a directory, nor a directory a file.
        assertFails(rename(path("file"), path("full")), EISDIR)
        assertFails(rename(path("file"), path("empty")), EISDIR)
        assertFails(rename(path("moving"), path("file")), ENOTDIR)
        XCTAssertEqual(contents("file"), "f")
        XCTAssertEqual(listing("moving"), ["cargo"])

        // A directory replaces an empty one, as on POSIX.
        XCTAssertEqual(rename(path("moving"), path("empty")), 0, "errno \(errno)")
        XCTAssertEqual(listing("empty"), ["cargo"])
        XCTAssertFalse(exists("moving"))
    }

    /// Where Windows differs from POSIX: a directory cannot be renamed while
    /// a file somewhere inside it is open, whoever has it open and however.
    /// The directory itself being open does not matter (see the test of
    /// lookups relative to a renamed directory).
    func testADirectoryWithAnOpenFileInsideCannotBeRenamed() throws {
        try makeDirectory("busy", with: "open.txt")
        let inside = open(path("busy/open.txt"), O_RDONLY)
        XCTAssertGreaterThanOrEqual(inside, 0)
        if rename(path("busy"), path("moved")) != 0 {
            XCTAssertEqual(errno, EACCES)
            assertFails(renamex_np(path("busy"), path("moved"), UInt32(RENAME_EXCL)), EACCES)
            XCTAssertEqual(listing("busy"), ["open.txt"])
            XCTAssertEqual(close(inside), 0)
            XCTAssertEqual(rename(path("busy"), path("moved")), 0, "errno \(errno)")
        } else {
            // A later Windows may allow it; then this is no longer a difference.
            XCTAssertEqual(close(inside), 0)
        }
        XCTAssertEqual(listing("moved"), ["open.txt"])
    }

    func testExclusiveRenameNeverReplaces() throws {
        try make("draft", containing: "new")
        try make("published", containing: "old")
        assertFails(renamex_np(path("draft"), path("published"), UInt32(RENAME_EXCL)), EEXIST)
        // Nothing changed.
        XCTAssertEqual(contents("draft"), "new")
        XCTAssertEqual(contents("published"), "old")
        XCTAssertEqual(listing(), ["draft", "published"])

        // A free name is taken.
        XCTAssertEqual(renamex_np(path("draft"), path("other"), UInt32(RENAME_EXCL)), 0, "errno \(errno)")
        XCTAssertEqual(contents("other"), "new")
        XCTAssertEqual(listing(), ["other", "published"])

        // The same for directories, which is what Mac code publishes.
        try makeDirectory("staging", with: "part")
        try makeDirectory("destination", with: "earlier")
        assertFails(renamex_np(path("staging"), path("destination"), UInt32(RENAME_EXCL)), EEXIST)
        XCTAssertEqual(listing("staging"), ["part"])
        XCTAssertEqual(listing("destination"), ["earlier"])
        XCTAssertEqual(renamex_np(path("staging"), path("fresh"), UInt32(RENAME_EXCL)), 0, "errno \(errno)")
        XCTAssertEqual(listing("fresh"), ["part"])

        assertFails(renamex_np(path("absent"), path("anything"), UInt32(RENAME_EXCL)), ENOENT)
        assertFails(renamex_np(path("other"), path("x"), UInt32(RENAME_EXCL | RENAME_SWAP)), EINVAL)
        assertFails(renamex_np(path("other"), path("x"), 0x80), EINVAL)
        XCTAssertTrue(exists("other"))
    }

    /// Names differ by case only: on a volume that ignores case the
    /// destination "exists", and it is the file being renamed. Mac code uses
    /// an exclusive rename for exactly this.
    func testRenameChangesTheCaseOfAName() throws {
        try make("design.lad", containing: "x")
        XCTAssertEqual(renamex_np(path("design.lad"), path("Design.lad"), UInt32(RENAME_EXCL)), 0, "errno \(errno)")
        XCTAssertEqual(listing(), ["Design.lad"])
        XCTAssertEqual(rename(path("Design.lad"), path("DESIGN.lad")), 0, "errno \(errno)")
        XCTAssertEqual(listing(), ["DESIGN.lad"])
        XCTAssertEqual(contents("DESIGN.lad"), "x")

        // A different file under a name that differs by case is still in the way.
        try make("other.lad", containing: "y")
        assertFails(renamex_np(path("other.lad"), path("design.LAD"), UInt32(RENAME_EXCL)), EEXIST)
        XCTAssertEqual(listing(), ["DESIGN.lad", "other.lad"])
    }

    func testSwapExchangesTwoDirectories() throws {
        try makeDirectory("staging", with: "new-part")
        try makeDirectory("destination", with: "old-part")
        let stagingBefore = status("staging").st_ino, destinationBefore = status("destination").st_ino

        XCTAssertEqual(renamex_np(path("staging"), path("destination"), UInt32(RENAME_SWAP)), 0, "errno \(errno)")
        XCTAssertEqual(listing(), ["destination", "staging"], "the temporary name must not be left behind")
        XCTAssertEqual(listing("destination"), ["new-part"])
        XCTAssertEqual(listing("staging"), ["old-part"])
        XCTAssertEqual(contents("destination/new-part"), "staging")
        XCTAssertEqual(status("destination").st_ino, stagingBefore)
        XCTAssertEqual(status("staging").st_ino, destinationBefore)

        // A file and a directory swap as well.
        try make("file", containing: "f")
        XCTAssertEqual(renamex_np(path("file"), path("staging"), UInt32(RENAME_SWAP)), 0, "errno \(errno)")
        XCTAssertEqual(contents("staging"), "f")
        XCTAssertEqual(listing("file"), ["old-part"])
    }

    /// What is left if the program ends between two renames of an exchange:
    /// what was to be replaced is where it was, or, without a transaction,
    /// beside its place, and never in the other entry's folder.
    func testAnEndInTheMiddleOfASwapLosesNothing() throws {
        try FileManager.default.createDirectory(atPath: path("temporary"), withIntermediateDirectories: false)
        try FileManager.default.createDirectory(atPath: path("exports"), withIntermediateDirectories: false)
        for hasNoTransactions in [false, true] {
            for steps in 1...2 {
                try makeDirectory("temporary/new", with: "new-part")
                try makeDirectory("exports/old", with: "old-part")
                let left = Counter(steps)
                let result = ExchangeSeam.$hasNoTransactions.withValue(hasNoTransactions) {
                    ExchangeSeam.$betweenRenames.withValue({ left.take() }) {
                        renamex_np(path("temporary/new"), path("exports/old"), UInt32(RENAME_SWAP)) == 0 ? 0 : errno
                    }
                }
                XCTAssertEqual(result, WSUDarwin.ECANCELED)
                if !hasNoTransactions {
                    XCTAssertEqual(listing("exports"), ["old"])
                    XCTAssertEqual(listing("exports/old"), ["old-part"])
                    XCTAssertEqual(listing("temporary"), ["new"])
                } else {
                    let parked = try XCTUnwrap(listing("exports").first { $0.hasPrefix("old.wsu-swap-") })
                    XCTAssertEqual(listing("exports/" + parked), ["old-part"])
                    XCTAssertEqual(listing("exports").count, steps)
                    XCTAssertEqual(listing(steps == 1 ? "temporary/new" : "exports/old"), ["new-part"])
                    try FileManager.default.removeItem(atPath: path("exports/" + parked))
                }
                for name in ["temporary/new", "exports/old"] { try? FileManager.default.removeItem(atPath: path(name)) }
            }
            // And gone through with, either way ends the same.
            try makeDirectory("temporary/new", with: "new-part")
            try makeDirectory("exports/old", with: "old-part")
            ExchangeSeam.$hasNoTransactions.withValue(hasNoTransactions) {
                XCTAssertEqual(renamex_np(path("temporary/new"), path("exports/old"), UInt32(RENAME_SWAP)), 0, "errno \(errno)")
            }
            XCTAssertEqual(listing("exports") + listing("exports/old"), ["old", "new-part"])
            XCTAssertEqual(listing("temporary") + listing("temporary/new"), ["new", "old-part"])
            for name in ["temporary/new", "exports/old"] { try FileManager.default.removeItem(atPath: path(name)) }
        }
    }

    /// Lets an exchange go on until the step it is to end at.
    private final class Counter: @unchecked Sendable {
        private var left: Int
        init(_ count: Int) { left = count }
        func take() -> Bool { left -= 1; return left > 0 }
    }

    /// When the second name has gone, the swap fails with `ENOENT`, which is
    /// what Mac code looks for, and the first name is back where it was.
    func testSwapWithAMissingSideChangesNothing() throws {
        try makeDirectory("staging", with: "part")
        assertFails(renamex_np(path("staging"), path("destination"), UInt32(RENAME_SWAP)), ENOENT)
        XCTAssertEqual(listing(), ["staging"])
        XCTAssertEqual(listing("staging"), ["part"])
        assertFails(renamex_np(path("absent"), path("staging"), UInt32(RENAME_SWAP)), ENOENT)
        XCTAssertEqual(listing(), ["staging"])
    }
}
