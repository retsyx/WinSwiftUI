import FoundationCompat
import WSUDarwin
import XCTest

/// File-system dispatch sources: Docs/darwin-descriptors.md, "File-system dispatch source".
final class FileSystemSourceTests: XCTestCase {
    private var folder: URL!
    private var openAtStart = 0

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSUSourceTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("requests"), withIntermediateDirectories: true)
        openAtStart = _wsuOpenDescriptorCount()
    }

    override func tearDownWithError() throws {
        XCTAssertEqual(_wsuOpenDescriptorCount(), openAtStart, "the test left descriptors open")
        try? FileManager.default.removeItem(at: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "something still holds the watched folder")
    }

    private var requests: URL { folder.appendingPathComponent("requests") }

    /// Opens the folder the way Mac code opens one to watch it.
    private func openForEvents(_ url: URL) -> Int32 {
        let path = url.withUnsafeFileSystemRepresentation { String(cString: $0!) }
        let descriptor = WSUDarwin.open(path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(WSUDarwin.errno)")
        return descriptor
    }

    /// Counts a source's events and lets a test wait for the next one.
    private final class Recorder: @unchecked Sendable {
        private let condition = NSCondition()
        private var events: [DispatchSource.FileSystemEvent] = []

        func record(_ event: DispatchSource.FileSystemEvent) {
            condition.lock()
            events.append(event)
            condition.broadcast()
            condition.unlock()
        }

        var all: [DispatchSource.FileSystemEvent] {
            condition.lock()
            defer { condition.unlock() }
            return events
        }

        /// Waits until more than `count` events have been recorded.
        func waitForMore(than count: Int, timeout: TimeInterval = 10) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            condition.lock()
            defer { condition.unlock() }
            while events.count <= count {
                guard condition.wait(until: deadline) else { return false }
            }
            return true
        }
    }

    func testCreatingAFileDeliversWriteAndCancellingStopsDelivery() throws {
        let descriptor = openForEvents(requests)
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write], queue: DispatchQueue(label: "WSUSourceTests"))
        XCTAssertEqual(source.handle, descriptor)
        XCTAssertEqual(source.mask, [.write])

        let recorder = Recorder()
        // Inside the handler the source reports what it is delivering. (The
        // handler holds the source until cancellation drops the handler.)
        source.setEventHandler { recorder.record(source.data) }
        let cancelled = expectation(description: "the cancel handler ran")
        // As Mac code does: the watcher closes its descriptor when its cancellation completes.
        source.setCancelHandler {
            WSUDarwin.close(descriptor)
            cancelled.fulfill()
        }

        // Nothing is delivered before the source is started.
        try Data().write(to: requests.appendingPathComponent("early.json"))
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(recorder.all, [])
        source.resume()

        // A file created in the folder.
        try Data("{}".utf8).write(to: requests.appendingPathComponent("first.json"))
        XCTAssertTrue(recorder.waitForMore(than: 0), "creating a file delivered nothing")
        XCTAssertTrue(recorder.all.allSatisfy { $0 == .write }, "\(recorder.all)")
        // Outside the handler there is nothing pending to report.
        XCTAssertEqual(source.data, [])

        // A rename and a removal change the folder's contents too.
        Thread.sleep(forTimeInterval: 0.2)
        var seen = recorder.all.count
        try FileManager.default.moveItem(at: requests.appendingPathComponent("first.json"), to: requests.appendingPathComponent("renamed.json"))
        XCTAssertTrue(recorder.waitForMore(than: seen), "renaming a file delivered nothing")
        Thread.sleep(forTimeInterval: 0.2)
        seen = recorder.all.count
        try FileManager.default.removeItem(at: requests.appendingPathComponent("renamed.json"))
        XCTAssertTrue(recorder.waitForMore(than: seen), "removing a file delivered nothing")

        // Cancelling runs the cancel handler, once, and nothing arrives after it.
        source.cancel()
        source.cancel()
        wait(for: [cancelled], timeout: 10)
        XCTAssertTrue(source.isCancelled)
        XCTAssertEqual(fcntl(descriptor, F_GETFD), -1, "the cancel handler closed the descriptor")
        Thread.sleep(forTimeInterval: 0.2)
        seen = recorder.all.count
        try Data().write(to: requests.appendingPathComponent("late.json"))
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(recorder.all.count, seen, "an event was delivered after cancellation")
    }

    func testEventsWhileSuspendedArriveOnResume() throws {
        let descriptor = openForEvents(requests)
        defer { WSUDarwin.close(descriptor) }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write], queue: .global())
        let recorder = Recorder()
        source.setEventHandler { recorder.record(.write) }
        let registered = expectation(description: "the registration handler ran")
        source.setRegistrationHandler { registered.fulfill() }
        source.activate()
        wait(for: [registered], timeout: 10)

        source.suspend()
        try Data().write(to: requests.appendingPathComponent("one"))
        try Data().write(to: requests.appendingPathComponent("two"))
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(recorder.all, [], "a suspended source delivered an event")
        source.resume()
        XCTAssertTrue(recorder.waitForMore(than: 0), "the events seen while suspended were lost")

        let cancelled = expectation(description: "the cancel handler ran")
        source.setCancelHandler { cancelled.fulfill() }
        source.cancel()
        wait(for: [cancelled], timeout: 10)
    }

    /// The watch is on the directory that is open, not on its path.
    func testWatchFollowsTheDirectoryWhenItIsRenamed() throws {
        let descriptor = openForEvents(requests)
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write], queue: .global())
        let recorder = Recorder()
        source.setEventHandler { recorder.record(.write) }
        source.resume()

        let moved = folder.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: requests, to: moved)
        try FileManager.default.createDirectory(at: requests, withIntermediateDirectories: false)
        try Data().write(to: requests.appendingPathComponent("decoy"))
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(recorder.all, [], "a change in the folder that took the old path was reported")
        try Data().write(to: moved.appendingPathComponent("real"))
        XCTAssertTrue(recorder.waitForMore(than: 0), "a change in the renamed folder was not reported")

        // A source that is let go of without being cancelled stops watching:
        // the folder can be removed afterwards (see tearDown).
        let cancelled = expectation(description: "the cancel handler ran")
        source.setCancelHandler { cancelled.fulfill() }
        source.cancel()
        wait(for: [cancelled], timeout: 10)
        WSUDarwin.close(descriptor)
    }

    func testASourceThatIsNeverStartedOrOnADeadDescriptorDoesNothing() {
        // On a descriptor that is not open: no events, and cancellation still completes.
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: 9_999, eventMask: [.write], queue: .global())
        source.setEventHandler { XCTFail("an event on a descriptor that is not open") }
        let cancelled = expectation(description: "the cancel handler ran")
        source.setCancelHandler { cancelled.fulfill() }
        source.resume()
        source.cancel()
        wait(for: [cancelled], timeout: 10)
    }

    // MARK: .funlock

    /// A source on `file` that records its events, and how it looked to
    /// somebody who asked for a shared lock when each came.
    private func watchLocks(of file: URL, _ recorder: Recorder, cancelled: DispatchSemaphore) -> (source: DispatchSourceFileSystemObject, request: FileHandle) {
        let path = file.withUnsafeFileSystemRepresentation { String(cString: $0!) }
        let descriptor = WSUDarwin.open(path, WSUDarwin.O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(WSUDarwin.errno)")
        let request = FileHandle(_wsuFileDescriptor: descriptor, closeOnDealloc: true)
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .funlock, queue: .global())
        let registered = DispatchSemaphore(value: 0)
        source.setRegistrationHandler { registered.signal() }
        source.setEventHandler { recorder.record(source.data) }
        source.setCancelHandler {
            try? _wsuClose(request)
            cancelled.signal()
        }
        source.activate()
        XCTAssertEqual(registered.wait(timeout: .now() + 10), .success)
        return (source, request)
    }

    private func isLocked(_ file: URL) -> Bool {
        let descriptor = WSUDarwin.open(file.withUnsafeFileSystemRepresentation { String(cString: $0!) }, WSUDarwin.O_RDONLY)
        defer { WSUDarwin.close(descriptor) }
        return flock(descriptor, LOCK_SH | LOCK_NB) != 0
    }

    /// A lock that another program holds, which knows nothing of the shim and
    /// locks the byte: the event comes when it unlocks, when it closes the
    /// file and when it dies, wherever the file has been moved to.
    func testALockAnotherProcessLetsGoDeliversFunlock() throws {
        let code = """
            import ctypes, msvcrt, os, sys
            from ctypes import wintypes
            class OVERLAPPED(ctypes.Structure):
                _fields_ = [("Internal", ctypes.c_void_p), ("InternalHigh", ctypes.c_void_p),
                            ("Offset", wintypes.DWORD), ("OffsetHigh", wintypes.DWORD), ("hEvent", wintypes.HANDLE)]
            kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
            kernel32.CreateFileW.restype = wintypes.HANDLE
            kernel32.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p, wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
            kernel32.LockFileEx.argtypes = [wintypes.HANDLE, wintypes.DWORD, wintypes.DWORD, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p]
            kernel32.UnlockFileEx.argtypes = [wintypes.HANDLE, wintypes.DWORD, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p]
            kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
            offset = 0x7FFFFFFF00000000
            for line in sys.stdin:
                word, _, path = line.strip().partition(" ")
                where = OVERLAPPED(None, None, offset & 0xFFFFFFFF, offset >> 32, None)
                if word == "lock":
                    handle = kernel32.CreateFileW(path, 0xC0000000, 7, None, 3, 0, None)
                    print("locked" if kernel32.LockFileEx(handle, 3, 0, 1, 0, ctypes.byref(where)) else "busy", flush=True)
                elif word == "unlock": kernel32.UnlockFileEx(handle, 0, 1, 0, ctypes.byref(where)); print("done", flush=True)
                elif word == "close": kernel32.CloseHandle(handle); print("done", flush=True)
                elif word == "die": os._exit(3)
            """
        for ending in ["unlock", "close", "die"] {
            let file = requests.appendingPathComponent(ending), moved = requests.appendingPathComponent(ending + " moved")
            try Data("{}".utf8).write(to: file)
            let (process, input, output) = try LockHolder.python(code)
            try process.run()
            defer {
                try? input.fileHandleForWriting.close()
                process.waitUntilExit()
            }
            func say(_ word: String) throws { try input.fileHandleForWriting.write(contentsOf: Data((word + "\n").utf8)) }
            try say("lock " + file.withUnsafeFileSystemRepresentation { String(cString: $0!) })
            XCTAssertEqual(LockHolder.line(from: output), "locked")

            let recorder = Recorder(), cancelled = DispatchSemaphore(value: 0)
            let (source, _) = watchLocks(of: file, recorder, cancelled: cancelled)
            XCTAssertTrue(isLocked(file))
            XCTAssertEqual(WSUDarwin.rename(file.path, moved.path), 0, "errno \(WSUDarwin.errno)")
            XCTAssertFalse(recorder.waitForMore(than: 0, timeout: 0.3), "it is still held")
            try say(ending)
            XCTAssertTrue(recorder.waitForMore(than: 0), ending)
            XCTAssertEqual(recorder.all, [.funlock])
            XCTAssertFalse(isLocked(moved))
            source.cancel()
            XCTAssertEqual(cancelled.wait(timeout: .now() + 10), .success)
        }
    }

    /// The watch is in nobody's way, neither while it waits nor after.
    func testAWatchDoesNotKeepOthersFromLocking() throws {
        let file = requests.appendingPathComponent("file")
        try Data().write(to: file)
        let path = file.withUnsafeFileSystemRepresentation { String(cString: $0!) }
        let holder = WSUDarwin.open(path, WSUDarwin.O_RDWR), other = WSUDarwin.open(path, WSUDarwin.O_RDWR)
        XCTAssertEqual(flock(holder, LOCK_SH), 0)
        let recorder = Recorder(), cancelled = DispatchSemaphore(value: 0)
        let (source, _) = watchLocks(of: file, recorder, cancelled: cancelled)
        // The watch waits for the shared lock to go; another is still to be had.
        XCTAssertEqual(flock(other, LOCK_SH | LOCK_NB), 0)
        XCTAssertEqual(flock(holder, LOCK_UN), 0)
        XCTAssertFalse(recorder.waitForMore(than: 0, timeout: 0.2), "the other still holds it")
        XCTAssertEqual(flock(other, LOCK_UN), 0)
        XCTAssertTrue(recorder.waitForMore(than: 0))
        // Locks taken later are seen too, each once.
        for count in 1...3 {
            XCTAssertEqual(flock(holder, LOCK_EX), 0)
            XCTAssertFalse(recorder.waitForMore(than: count, timeout: 0.7))
            XCTAssertEqual(flock(holder, LOCK_UN), 0)
            XCTAssertTrue(recorder.waitForMore(than: count))
            XCTAssertEqual(recorder.all.count, count + 1)
        }
        source.cancel()
        XCTAssertEqual(cancelled.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(flock(holder, LOCK_EX | LOCK_NB), 0)
        XCTAssertEqual(flock(holder, LOCK_UN), 0)
        XCTAssertFalse(recorder.waitForMore(than: 4, timeout: 0.1), "a cancelled source has stopped")

        // Cancelled while it waits for a lock that is still held.
        XCTAssertEqual(flock(holder, LOCK_EX), 0)
        let (waiting, _) = watchLocks(of: file, recorder, cancelled: cancelled)
        waiting.cancel()
        XCTAssertEqual(cancelled.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(WSUDarwin.close(holder), 0)
        XCTAssertEqual(WSUDarwin.close(other), 0)
        XCTAssertEqual(recorder.all.count, 4)
    }
}

/// A second process that locks files.
private enum LockHolder {
    static func python(_ code: String) throws -> (process: Foundation.Process, input: Pipe, output: Pipe) {
        let search = ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "PATH" }?.value ?? ""
        for folder in search.split(separator: ";") where !folder.contains("WindowsApps") {
            let candidate = URL(fileURLWithPath: String(folder)).appendingPathComponent("python.exe")
            guard FileManager.default.fileExists(atPath: candidate.path) else { continue }
            let process = Foundation.Process(), input = Pipe(), output = Pipe()
            process.executableURL = candidate
            process.arguments = ["-I", "-c", code]
            process.standardInput = input
            process.standardOutput = output
            return (process, input, output)
        }
        throw XCTSkip("this test needs Python 3 on PATH")
    }

    static func line(from pipe: Pipe) -> String {
        var bytes: [UInt8] = []
        while let byte = try? pipe.fileHandleForReading.read(upToCount: 1)?.first, byte != UInt8(ascii: "\n") { bytes.append(byte) }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
