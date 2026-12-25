import Foundation
@testable import WSUDarwin
import XCTest

/// `flock` on a directory, where the marker alone is the lock, and the locks
/// `open` takes: Docs/darwin-descriptors.md, "flock".
final class DirectoryLockTests: DarwinTestCase {
    private func openFolder() -> Int32 {
        let descriptor = open(path(""), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        return descriptor
    }

    func testSharedAndExclusiveBetweenTwoDescriptors() {
        let first = openFolder(), second = openFolder()
        XCTAssertEqual(flock(first, LOCK_EX | LOCK_NB), 0, "errno \(errno)")
        XCTAssertEqual(flock(first, LOCK_EX | LOCK_NB), 0, "it is held already")
        assertFails(flock(second, LOCK_EX | LOCK_NB), EWOULDBLOCK)
        assertFails(flock(second, LOCK_SH | LOCK_NB), EWOULDBLOCK)
        XCTAssertEqual(flock(first, LOCK_SH | LOCK_NB), 0)
        XCTAssertEqual(flock(second, LOCK_SH | LOCK_NB), 0)
        assertFails(flock(second, LOCK_EX | LOCK_NB), EWOULDBLOCK)
        // The failed conversion gave the shared lock up.
        XCTAssertEqual(flock(first, LOCK_EX | LOCK_NB), 0, "errno \(errno)")
        XCTAssertEqual(flock(first, LOCK_UN), 0)
        XCTAssertEqual(flock(second, LOCK_EX | LOCK_NB), 0)
        XCTAssertEqual(close(second), 0)
        XCTAssertEqual(flock(first, LOCK_SH | LOCK_NB), 0, "closing let the lock go")
        XCTAssertEqual(close(first), 0)
    }

    func testABlockingLockWaitsForTheHolder() {
        let first = openFolder(), second = openFolder()
        XCTAssertEqual(flock(first, LOCK_EX), 0)
        let released = DispatchSemaphore(value: 0)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
            released.signal()
            WSUDarwin.flock(first, LOCK_UN)
        }
        XCTAssertEqual(flock(second, LOCK_EX), 0)
        XCTAssertEqual(released.wait(timeout: .now()), .success, "the lock was not to be had before it was let go")
        XCTAssertEqual(close(first), 0)
        XCTAssertEqual(close(second), 0)
    }

    func testTheLockIsTheFoldersUnderAnyName() throws {
        let made = path("made"), moved = path("moved")
        XCTAssertEqual(mkdirat(AT_FDCWD, made, 0o700), 0)
        let first = open(made, O_RDONLY | O_DIRECTORY)
        XCTAssertEqual(flock(first, LOCK_EX | LOCK_NB), 0)
        XCTAssertEqual(rename(made, moved), 0, "errno \(errno)")
        let second = open(moved, O_RDONLY | O_DIRECTORY)
        assertFails(flock(second, LOCK_EX | LOCK_NB), EWOULDBLOCK)
        XCTAssertEqual(mkdirat(AT_FDCWD, made, 0o700), 0)
        let other = open(made, O_RDONLY | O_DIRECTORY)
        XCTAssertEqual(flock(other, LOCK_EX | LOCK_NB), 0)
        for descriptor in [first, second, other] { XCTAssertEqual(close(descriptor), 0) }
    }

    /// Another program, without the shim, that takes the lock by the same
    /// steps. Its end, however it comes, lets the lock go.
    func testSharedAndExclusiveBetweenTwoProcesses() throws {
        let code = """
            import ctypes, os, sys
            from ctypes import wintypes
            kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
            kernel32.CreateEventW.restype = kernel32.OpenEventW.restype = wintypes.HANDLE
            kernel32.CreateEventW.argtypes = [ctypes.c_void_p, wintypes.BOOL, wintypes.BOOL, wintypes.LPCWSTR]
            kernel32.OpenEventW.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.LPCWSTR]
            kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
            shared, exclusive = sys.argv[1:3]
            held = None
            def there(name):
                found = kernel32.OpenEventW(0x100000, False, name)
                if found: kernel32.CloseHandle(found)
                return bool(found)
            def take(name, other, new):
                handle = kernel32.CreateEventW(None, True, False, name)
                existed = ctypes.get_last_error() == 183
                if new and existed or there(other):
                    kernel32.CloseHandle(handle)
                    return None
                return handle
            for line in sys.stdin:
                word = line.strip()
                if held: kernel32.CloseHandle(held)
                held = None
                if word == "die": os._exit(3)
                if word == "unlock": print("unlocked", flush=True); continue
                if word == "exclusive": held = take(exclusive, shared, True)
                elif not there(exclusive): held = take(shared, exclusive, False)
                print("locked" if held else "busy", flush=True)
            """
        let descriptor = openFolder()
        let names = try XCTUnwrap(LockMarker.names(for: try XCTUnwrap(_wsuHandle(forDescriptor: descriptor)?.handle)))
        let (process, input, output) = try Tools.python(code, [names.shared, names.exclusive])
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        func ask(_ word: String) -> String {
            try? input.fileHandleForWriting.write(contentsOf: Data((word + "\n").utf8))
            return output.readLine()
        }
        XCTAssertEqual(ask("exclusive"), "locked")
        assertFails(flock(descriptor, LOCK_SH | LOCK_NB), EWOULDBLOCK)
        assertFails(flock(descriptor, LOCK_EX | LOCK_NB), EWOULDBLOCK)
        XCTAssertEqual(ask("shared"), "locked")
        assertFails(flock(descriptor, LOCK_EX | LOCK_NB), EWOULDBLOCK)
        XCTAssertEqual(flock(descriptor, LOCK_SH | LOCK_NB), 0)
        XCTAssertEqual(ask("exclusive"), "busy")
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
        XCTAssertEqual(ask("shared"), "busy")
        XCTAssertEqual(flock(descriptor, LOCK_UN), 0)
        XCTAssertEqual(ask("exclusive"), "locked")
        try input.fileHandleForWriting.write(contentsOf: Data("die\n".utf8))
        // Waits for the end of the process, and no longer.
        XCTAssertEqual(flock(descriptor, LOCK_EX), 0)
        XCTAssertEqual(close(descriptor), 0)
    }

    // MARK: open(2)

    func testOpenTakesALock() throws {
        let exclusive = open(path("lock"), O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(exclusive, 0, "errno \(errno)")
        writeAll(exclusive, "123")
        let plain = open(path("lock"), O_RDWR)
        assertFails(flock(plain, LOCK_SH | LOCK_NB), EWOULDBLOCK)
        for flags in [O_EXLOCK, O_SHLOCK, O_EXLOCK | O_TRUNC, O_SHLOCK | O_APPEND] {
            assertFails(open(path("lock"), O_RDWR | O_CREAT | O_NONBLOCK | flags, 0o600), EWOULDBLOCK)
        }
        XCTAssertEqual(contents("lock"), "123", "a file that somebody else has locked is not cut")
        XCTAssertEqual(close(exclusive), 0)

        let shared = open(path("lock"), O_RDONLY | O_SHLOCK | O_NONBLOCK), second = open(path("lock"), O_RDONLY | O_SHLOCK | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(shared, 0)
        XCTAssertGreaterThanOrEqual(second, 0)
        assertFails(open(path("lock"), O_RDONLY | O_EXLOCK | O_NONBLOCK), EWOULDBLOCK)
        for descriptor in [plain, shared, second] { XCTAssertEqual(close(descriptor), 0) }

        let cut = open(path("lock"), O_RDWR | O_EXLOCK | O_TRUNC)
        XCTAssertGreaterThanOrEqual(cut, 0)
        XCTAssertEqual(contents("lock"), "")
        XCTAssertEqual(close(cut), 0)
        assertFails(open(path("lock"), O_RDWR | O_EXLOCK | O_SHLOCK), EINVAL)
        assertFails(open(path("none"), O_RDWR | O_EXLOCK), ENOENT)

        let folder = open(path(""), O_RDONLY | O_DIRECTORY | O_EXLOCK | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(folder, 0, "errno \(errno)")
        assertFails(open(path(""), O_RDONLY | O_DIRECTORY | O_SHLOCK | O_NONBLOCK), EWOULDBLOCK)
        XCTAssertEqual(close(folder), 0)
    }

    func testOpenWaitsForALock() {
        let holder = open(path("lock"), O_RDWR | O_CREAT | O_EXLOCK, 0o600)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { WSUDarwin.close(holder) }
        let started = clock_gettime_nsec_np(CLOCK_MONOTONIC)
        let waiting = open(path("lock"), O_RDWR | O_EXLOCK)
        XCTAssertGreaterThanOrEqual(waiting, 0)
        XCTAssertGreaterThan(clock_gettime_nsec_np(CLOCK_MONOTONIC) - started, 100_000_000)
        XCTAssertEqual(close(waiting), 0)
    }
}
