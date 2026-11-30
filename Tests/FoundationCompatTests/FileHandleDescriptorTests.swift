import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

// Foundation shows this module the C runtime's `open`, `close`, `errno` and
// so on next to the shim's, so the shim's are named in full here. An app
// reaches them unqualified through the standard overlay's pins, which
// `Overlay/StandardTests` exercises.

private func python() throws -> URL {
    // The variable is spelled `Path` on Windows, and the dictionary's keys keep their case.
    let search = ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "PATH" }?.value ?? ""
    for folder in search.split(separator: ";") {
        let candidate = URL(fileURLWithPath: String(folder)).appendingPathComponent("python.exe")
        if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
    }
    throw XCTSkip("Python 3 is not on PATH; this test needs it as a child process")
}

/// `FileHandle` and descriptors: Docs/darwin-descriptors.md, "Working with Foundation".
final class FileHandleDescriptorTests: XCTestCase {
    private var folder: URL!
    private var openAtStart = 0

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSUFileHandleTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        openAtStart = _wsuOpenDescriptorCount()
    }

    override func tearDownWithError() throws {
        XCTAssertEqual(_wsuOpenDescriptorCount(), openAtStart, "the test left descriptors open")
        try? FileManager.default.removeItem(at: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    private func path(_ name: String) -> String {
        folder.appendingPathComponent(name).withUnsafeFileSystemRepresentation { String(cString: $0!) }
    }

    private func assertNotOpen(_ descriptor: Int32, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(fcntl(descriptor, F_GETFD), -1, "descriptor \(descriptor) should be dead", file: file, line: line)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.EBADF, file: file, line: line)
    }

    /// Whether nothing at all has the file open: an open that shares with
    /// nobody succeeds only then.
    private func nothingHasOpen(_ name: String) -> Bool {
        let handle = path(name).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return false }
        CloseHandle(handle)
        return true
    }

    private var handleCount: Int {
        var count: DWORD = 0
        GetProcessHandleCount(GetCurrentProcess(), &count)
        return Int(count)
    }

    // MARK: Descriptors of Foundation's handles

    func testPipeHandlesGiveStableDescriptors() throws {
        let pipe = Pipe()
        let reading = _wsuFileDescriptor(of: pipe.fileHandleForReading)
        let writing = _wsuFileDescriptor(of: pipe.fileHandleForWriting)
        XCTAssertGreaterThanOrEqual(reading, 3)
        XCTAssertGreaterThanOrEqual(writing, 3)
        XCTAssertNotEqual(reading, writing)
        for _ in 0..<3 {
            XCTAssertEqual(_wsuFileDescriptor(of: pipe.fileHandleForReading), reading)
            XCTAssertEqual(_wsuFileDescriptor(of: pipe.fileHandleForWriting), writing)
        }

        // The descriptors are the pipe's two ends, the right way round.
        XCTAssertEqual(fcntl(reading, F_GETFL), WSUDarwin.O_RDONLY)
        XCTAssertEqual(fcntl(writing, F_GETFL), WSUDarwin.O_WRONLY)
        var info = WSUDarwin.stat()
        XCTAssertEqual(WSUDarwin.fstat(reading, &info), 0)
        XCTAssertEqual(info.st_mode & WSUDarwin.S_IFMT, WSUDarwin.S_IFIFO)

        // Descriptor and file handle are one pipe, with one handle on each end.
        XCTAssertEqual(WSUDarwin.write(writing, "by descriptor", 13), 13)
        XCTAssertEqual(try pipe.fileHandleForReading.read(upToCount: 13), Data("by descriptor".utf8))
        try pipe.fileHandleForWriting.write(contentsOf: Data("by handle".utf8))
        var buffer = [UInt8](repeating: 0, count: 32)
        XCTAssertEqual(WSUDarwin.read(reading, &buffer, buffer.count), 9)
        XCTAssertEqual(String(decoding: buffer.prefix(9), as: UTF8.self), "by handle")
    }

    func testBorrowedDescriptorDiesWithItsFileHandle() throws {
        var pipe: Pipe? = Pipe()
        let reading = _wsuFileDescriptor(of: pipe!.fileHandleForReading)
        let writing = _wsuFileDescriptor(of: pipe!.fileHandleForWriting)
        XCTAssertEqual(fcntl(writing, F_GETFD), 0)
        // (Non-blocking, so that a mistake here fails the test and does not hang it.)
        XCTAssertEqual(fcntl(reading, F_SETFL, O_NONBLOCK), 0)

        // Closing the file handle is the end of its descriptor...
        try pipe!.fileHandleForWriting.close()
        assertNotOpen(writing)
        var byte: UInt8 = 1
        XCTAssertEqual(WSUDarwin.write(writing, &byte, 1), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.EBADF)
        XCTAssertEqual(_wsuFileDescriptor(of: pipe!.fileHandleForWriting), -1)
        // ...and of the pipe's writing end: nothing else holds it open, so
        // the reading end sees the end of the stream.
        XCTAssertEqual(WSUDarwin.read(reading, &byte, 1), 0)

        // Letting go of the file handle is the same.
        XCTAssertEqual(fcntl(reading, F_GETFD), 0)
        pipe = nil
        assertNotOpen(reading)
        XCTAssertEqual(WSUDarwin.close(reading), -1)

        // The dead numbers are free again: new descriptors take them.
        let first = WSUDarwin.open(path("a"), WSUDarwin.O_RDWR | WSUDarwin.O_CREAT, 0o600)
        let second = WSUDarwin.open(path("b"), WSUDarwin.O_RDWR | WSUDarwin.O_CREAT, 0o600)
        XCTAssertEqual(Set([first, second]), Set([reading, writing]))
        XCTAssertEqual(WSUDarwin.close(first), 0)
        XCTAssertEqual(WSUDarwin.close(second), 0)
    }

    func testClosingABorrowedDescriptorLeavesTheFileHandleOpen() throws {
        let pipe = Pipe()
        let writing = _wsuFileDescriptor(of: pipe.fileHandleForWriting)
        XCTAssertEqual(WSUDarwin.close(writing), 0)
        assertNotOpen(writing)

        try pipe.fileHandleForWriting.write(contentsOf: Data("still".utf8))
        XCTAssertEqual(try pipe.fileHandleForReading.read(upToCount: 5), Data("still".utf8))
        // Asked again, the file handle gets a descriptor again.
        let again = _wsuFileDescriptor(of: pipe.fileHandleForWriting)
        XCTAssertGreaterThanOrEqual(again, 3)
        XCTAssertEqual(fcntl(again, F_GETFL), WSUDarwin.O_WRONLY)
    }

    func testStandardHandlesHaveTheStandardDescriptors() {
        let standard: [(FileHandle, Int32, Int32)] = [
            (.standardInput, 0, -10), (.standardOutput, 1, -11), (.standardError, 2, -12),
        ]
        var checked = 0
        for (handle, expected, name) in standard {
            guard handle._handle != INVALID_HANDLE_VALUE, handle._handle == GetStdHandle(DWORD(bitPattern: name)) else { continue }
            let descriptor = _wsuFileDescriptor(of: handle)
            // Output and error may be one handle, which is then descriptor 1.
            XCTAssertTrue(descriptor == expected || (expected == 2 && descriptor == 1), "\(descriptor) for standard handle \(expected)")
            checked += 1
        }
        if checked == 0 { print("note: this process has no standard handles to check") }
    }

    // MARK: File handles over descriptors

    func testOwningFileHandleClosesTheFileWhenItGoes() throws {
        let descriptor = WSUDarwin.open(
            path("owned"), WSUDarwin.O_RDWR | WSUDarwin.O_CREAT | WSUDarwin.O_EXCL | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        var handle: FileHandle? = FileHandle(_wsuFileDescriptor: descriptor, closeOnDealloc: true)
        try handle!.write(contentsOf: Data("through Foundation".utf8))

        // While the file handle lives, the descriptor works and is its descriptor.
        XCTAssertEqual(_wsuFileDescriptor(of: handle!), descriptor)
        var info = WSUDarwin.stat()
        XCTAssertEqual(WSUDarwin.fstat(descriptor, &info), 0)
        XCTAssertEqual(info.st_size, 18)
        XCTAssertEqual(WSUDarwin.write(descriptor, "!", 1), 1)
        XCTAssertFalse(nothingHasOpen("owned"))

        handle = nil
        XCTAssertTrue(nothingHasOpen("owned"), "the file handle should have closed the file")
        assertNotOpen(descriptor)
        XCTAssertEqual(try String(contentsOfFile: path("owned"), encoding: .utf8), "through Foundation!")

        // Closed by hand, the same.
        let second = WSUDarwin.open(path("owned"), WSUDarwin.O_RDONLY)
        let closing = FileHandle(_wsuFileDescriptor: second, closeOnDealloc: true)
        XCTAssertEqual(try closing.read(upToCount: 7), Data("through".utf8))
        try closing.close()
        XCTAssertTrue(nothingHasOpen("owned"))
        assertNotOpen(second)

        // A descriptor that is not open gives a file handle that is not open.
        let invalid = FileHandle(_wsuFileDescriptor: 9_999, closeOnDealloc: true)
        XCTAssertTrue(invalid._handle == INVALID_HANDLE_VALUE)
        XCTAssertEqual(_wsuFileDescriptor(of: invalid), -1)
    }

    /// Mac code opens and reads files this way all day. Ten thousand of
    /// them must use up nothing: no descriptors, no handles, no slots in the
    /// C runtime's table.
    private func openAndRelease(_ count: Int) throws {
        try Data("data".utf8).write(to: folder.appendingPathComponent("read"))
        let handlesBefore = handleCount
        var lowest = Int32.max, highest = Int32.min
        for index in 0..<count {
            let descriptor = WSUDarwin.open(path("read"), WSUDarwin.O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { return XCTFail("open \(index) failed with errno \(WSUDarwin.errno)") }
            lowest = min(lowest, descriptor)
            highest = max(highest, descriptor)
            let file = FileHandle(_wsuFileDescriptor: descriptor, closeOnDealloc: true)
            guard try file.read(upToCount: 4) == Data("data".utf8) else { return XCTFail("read \(index) failed") }
        }
        XCTAssertEqual(lowest, highest, "every open should have reused the one free descriptor")
        XCTAssertLessThan(handleCount - handlesBefore, 20, "handles were leaked")
        XCTAssertTrue(nothingHasOpen("read"))

        // The C runtime's own table is as empty as before.
        var runtimeDescriptor: Int32 = -1
        XCTAssertEqual(_sopen_s(&runtimeDescriptor, path("read"), _O_RDONLY, _SH_DENYNO, 0), 0)
        XCTAssertLessThan(runtimeDescriptor, 64)
        _close(runtimeDescriptor)
    }

    func testTenThousandOwningFileHandlesExhaustNothing() throws {
        try openAndRelease(10_000)
    }

    func testNonOwningFileHandleLeavesTheDescriptorUsable() throws {
        let descriptor = WSUDarwin.open(path("kept"), WSUDarwin.O_RDWR | WSUDarwin.O_CREAT | O_CLOEXEC, 0o600)
        do {
            let handle = FileHandle(_wsuFileDescriptor: descriptor, closeOnDealloc: false)
            try handle.write(contentsOf: Data("abc".utf8))
            XCTAssertEqual(_wsuFileDescriptor(of: handle), descriptor)
            // The two share the open file and its position.
            XCTAssertEqual(WSUDarwin.write(descriptor, "def", 3), 3)
            try handle.write(contentsOf: Data("ghi".utf8))
        }
        // The file handle has gone; the descriptor has not.
        XCTAssertEqual(fcntl(descriptor, F_GETFD), FD_CLOEXEC)
        XCTAssertEqual(WSUDarwin.write(descriptor, "jkl", 3), 3)
        XCTAssertFalse(nothingHasOpen("kept"))

        // Closed by hand, the file handle still leaves the descriptor alone.
        let closing = FileHandle(_wsuFileDescriptor: descriptor, closeOnDealloc: false)
        try closing.close()
        XCTAssertEqual(_wsuFileDescriptor(of: closing), -1)
        XCTAssertEqual(WSUDarwin.write(descriptor, "mno", 3), 3)

        XCTAssertEqual(WSUDarwin.close(descriptor), 0)
        XCTAssertTrue(nothingHasOpen("kept"))
        XCTAssertEqual(try String(contentsOfFile: path("kept"), encoding: .utf8), "abcdefghijklmno")
    }

    /// A descriptor that is itself borrowed has nothing to hand over: a file
    /// handle made over it, owning or not, leaves the real owner's file open.
    func testFileHandleOverABorrowedDescriptorDoesNotCloseItsOwnersFile() throws {
        let pipe = Pipe()
        let writing = _wsuFileDescriptor(of: pipe.fileHandleForWriting)
        do {
            let extra = FileHandle(_wsuFileDescriptor: writing, closeOnDealloc: true)
            try extra.write(contentsOf: Data("x".utf8))
            XCTAssertEqual(_wsuFileDescriptor(of: extra), writing)
        }
        XCTAssertEqual(fcntl(writing, F_GETFL), WSUDarwin.O_WRONLY)
        try pipe.fileHandleForWriting.write(contentsOf: Data("y".utf8))
        XCTAssertEqual(try pipe.fileHandleForReading.read(upToCount: 2), Data("xy".utf8))

        // Standard output is still there after a file handle over descriptor 1 has gone.
        if FileHandle.standardOutput._handle != INVALID_HANDLE_VALUE {
            do { _ = FileHandle(_wsuFileDescriptor: 1, closeOnDealloc: true) }
            var flags: DWORD = 0
            XCTAssertTrue(GetHandleInformation(FileHandle.standardOutput._handle, &flags))
            XCTAssertEqual(fcntl(1, F_GETFD), 0)
        }
    }

    /// A build folder's lease, as Mac code keeps it: a locked file held by a
    /// file handle, and a duplicate of it handed to a worker.
    func testLeaseAndItsDuplicate() throws {
        let contents = Data("LAD CAD scratch directory v1\n".utf8)
        let descriptor = WSUDarwin.open(
            path("lease"), WSUDarwin.O_RDWR | WSUDarwin.O_CREAT | WSUDarwin.O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        let lease = FileHandle(_wsuFileDescriptor: descriptor, closeOnDealloc: true)
        XCTAssertEqual(flock(descriptor, LOCK_SH | LOCK_NB), 0)
        try lease.write(contentsOf: contents)

        let copy = fcntl(_wsuFileDescriptor(of: lease), F_DUPFD_CLOEXEC, 3)
        XCTAssertGreaterThanOrEqual(copy, 3)
        XCTAssertNotEqual(copy, descriptor)
        let workerInput = FileHandle(_wsuFileDescriptor: copy, closeOnDealloc: true)
        XCTAssertNotEqual(workerInput._handle, lease._handle)

        // Cleanup's probe: the lease is taken while either of them is open.
        let probe = WSUDarwin.open(path("lease"), WSUDarwin.O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        XCTAssertEqual(flock(probe, LOCK_EX | LOCK_NB), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.EWOULDBLOCK)
        try lease.close()
        XCTAssertEqual(flock(probe, LOCK_EX | LOCK_NB), -1, "the duplicate still holds the lease")
        try workerInput.close()
        XCTAssertEqual(flock(probe, LOCK_EX | LOCK_NB), 0)

        var read = Data(count: contents.count)
        XCTAssertEqual(read.withUnsafeMutableBytes { pread(probe, $0.baseAddress, $0.count, 0) }, contents.count)
        XCTAssertEqual(read, contents)
        XCTAssertEqual(WSUDarwin.close(probe), 0)
    }

    // MARK: Child processes

    /// Sends `payload` to a child's standard input the way Mac code does,
    /// through non-blocking descriptors and `poll`, closes the write end, and
    /// returns what the child printed: the number of bytes it read before it
    /// saw the end of its input.
    private func roundTrip(_ payload: Data) throws -> String {
        let process = Foundation.Process()
        process.executableURL = try python()
        process.arguments = ["-I", "-c", "import sys; data = sys.stdin.buffer.read(); sys.stdout.write(str(len(data))); sys.stdout.flush()"]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        defer { if process.isRunning { process.terminate() } }

        let inputFD = _wsuFileDescriptor(of: input.fileHandleForWriting)
        let outputFD = _wsuFileDescriptor(of: output.fileHandleForReading)
        for descriptor in [outputFD, inputFD] {
            XCTAssertEqual(fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK), 0)
        }
        XCTAssertEqual(fcntl(inputFD, F_SETNOSIGPIPE, 1), 0)
        let deadline = Date().addingTimeInterval(120)

        var offset = 0
        while offset < payload.count {
            guard Date() < deadline else {
                XCTFail("the child did not take its input in time")
                break
            }
            let written = payload.withUnsafeBytes { WSUDarwin.write(inputFD, $0.baseAddress! + offset, $0.count - offset) }
            if written > 0 {
                offset += written
            } else if written < 0, WSUDarwin.errno != WSUDarwin.EAGAIN {
                XCTFail("write failed with errno \(WSUDarwin.errno)")
                break
            } else {
                var entry = WSUDarwin.pollfd(fd: inputFD, events: Int16(WSUDarwin.POLLOUT | WSUDarwin.POLLHUP | WSUDarwin.POLLERR), revents: 0)
                _ = poll(&entry, 1, 1_000)
            }
        }
        // What Mac code does to say "no more input".
        try input.fileHandleForWriting.close()

        var reply: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 256)
        reading: while true {
            guard Date() < deadline else {
                XCTFail("the child never saw the end of its input")
                break
            }
            var entry = WSUDarwin.pollfd(fd: outputFD, events: Int16(WSUDarwin.POLLIN | WSUDarwin.POLLHUP | WSUDarwin.POLLERR), revents: 0)
            guard poll(&entry, 1, 1_000) > 0 else { continue }
            while true {
                let count = WSUDarwin.read(outputFD, &buffer, buffer.count)
                if count == 0 { break reading }
                if count < 0 { break }
                reply += buffer[..<count]
            }
        }
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return String(decoding: reply, as: UTF8.self)
    }

    /// A file handle made over a descriptor is a file handle like any other
    /// to `Process`: Mac code gives a worker its lease this way.
    func testFileHandleOverADescriptorAsAChildsStandardInput() throws {
        try Data("leased to the worker".utf8).write(to: folder.appendingPathComponent("lease"))
        let descriptor = WSUDarwin.open(path("lease"), WSUDarwin.O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        let lease = FileHandle(_wsuFileDescriptor: descriptor, closeOnDealloc: true)
        XCTAssertEqual(flock(descriptor, LOCK_SH | LOCK_NB), 0)
        let copy = fcntl(_wsuFileDescriptor(of: lease), F_DUPFD_CLOEXEC, 3)
        let workerInput = FileHandle(_wsuFileDescriptor: copy, closeOnDealloc: true)

        let process = Foundation.Process()
        process.executableURL = try python()
        process.arguments = ["-I", "-c", "import sys; sys.stdout.write(sys.stdin.read())"]
        let output = Pipe()
        process.standardInput = workerInput
        process.standardOutput = output
        try process.run()
        let reply = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(String(decoding: reply, as: UTF8.self), "leased to the worker")
        XCTAssertEqual(process.terminationStatus, 0)

        // Both file handles and both descriptors are as they were.
        XCTAssertEqual(_wsuFileDescriptor(of: workerInput), copy)
        XCTAssertEqual(_wsuFileDescriptor(of: lease), descriptor)
        XCTAssertEqual(flock(descriptor, LOCK_SH | LOCK_NB), 0)
        try workerInput.close()
        try lease.close()
        XCTAssertTrue(nothingHasOpen("lease"))
    }

    /// Starts a child that does nothing for two minutes, with a duplicate of
    /// a locked descriptor as its standard input, as Mac code gives a worker
    /// its lease. `launch` is how Foundation's `Process` gets run.
    private func leaseToAChild(_ launch: (Int32, Foundation.Process) throws -> Void) throws -> (child: Foundation.Process, lease: FileHandle, input: FileHandle) {
        try Data("lease".utf8).write(to: folder.appendingPathComponent("lease"))
        let descriptor = WSUDarwin.open(path("lease"), WSUDarwin.O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        let lease = FileHandle(_wsuFileDescriptor: descriptor, closeOnDealloc: true)
        XCTAssertEqual(flock(descriptor, LOCK_SH | LOCK_NB), 0)
        let copy = fcntl(descriptor, F_DUPFD_CLOEXEC, 3)
        let workerInput = FileHandle(_wsuFileDescriptor: copy, closeOnDealloc: true)

        let process = Foundation.Process()
        process.executableURL = URL(fileURLWithPath: "C:/Windows/System32/ping.exe")
        process.arguments = ["-n", "120", "127.0.0.1"]
        process.standardInput = workerInput
        process.standardOutput = FileHandle.nullDevice
        try launch(copy, process)
        return (process, lease, workerInput)
    }

    private func lockExclusively() -> Int32 {
        let probe = WSUDarwin.open(path("lease"), WSUDarwin.O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        defer { WSUDarwin.close(probe) }
        return flock(probe, LOCK_EX | LOCK_NB)
    }

    /// A child holds its parent's lock only if it is given the lock's
    /// handle, which is the launcher's business (`_wsuWithLockHandles`).
    /// Foundation's `Process` used as it comes gives the child the file and
    /// not the lock: once this process has closed its file handles the lock
    /// is gone, although the child still has the file open. On Darwin the
    /// child would hold it. Written down as a test so that it stays known.
    func testAChildStartedByFoundationAloneDoesNotHoldTheLock() throws {
        let (child, lease, workerInput) = try leaseToAChild { _, process in try process.run() }
        defer {
            kill(child.processIdentifier, SIGKILL)
            child.waitUntilExit()
        }
        XCTAssertEqual(lockExclusively(), -1, "this process still holds the lock")
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.EWOULDBLOCK)
        try _wsuClose(lease)
        try _wsuClose(workerInput)

        // This process has let go of the file; the child has not.
        XCTAssertTrue(child.isRunning)
        XCTAssertFalse(nothingHasOpen("lease"), "the child still has the file open")
        XCTAssertEqual(lockExclusively(), 0, "the child was given no lock handle, so it holds no lock")
    }

    /// The same launch made inside the launcher's seam: the lock's handle
    /// can be inherited while `Process` creates the child, the child holds
    /// it, and the lock lasts until the child exits.
    func testAChildStartedInsideTheSeamHoldsTheLock() throws {
        let (child, lease, workerInput) = try leaseToAChild { descriptor, process in
            try _wsuWithLockHandles(heldThrough: [descriptor]) { handles in
                XCTAssertEqual(handles.count, 1)
                try process.run()
            }
        }
        // Closing the file handles is the end of this process's hold, with no
        // further call needed: the descriptors die and their lock with them.
        try _wsuClose(lease)
        try _wsuClose(workerInput)
        XCTAssertEqual(lockExclusively(), -1, "the child holds the lock")
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.EWOULDBLOCK)

        kill(child.processIdentifier, SIGKILL)
        child.waitUntilExit()
        XCTAssertEqual(lockExclusively(), 0, "the child has gone: errno \(WSUDarwin.errno)")
    }

    /// A lock held through a file handle's descriptor ends when the file
    /// handle is closed, at once, and at the latest when it is let go of.
    func testALockEndsWithTheFileHandleThatOwnsItsDescriptor() throws {
        try Data("lease".utf8).write(to: folder.appendingPathComponent("lease"))
        let descriptor = WSUDarwin.open(path("lease"), WSUDarwin.O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        var lease: FileHandle? = FileHandle(_wsuFileDescriptor: descriptor, closeOnDealloc: true)
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
        XCTAssertTrue(_wsuLockCanBeInherited(descriptor))
        XCTAssertEqual(lockExclusively(), -1)

        try _wsuClose(lease!)
        XCTAssertEqual(lockExclusively(), 0, "errno \(WSUDarwin.errno)")

        // Let go of without being closed: the lock is gone by the next time anybody asks for one.
        let second = WSUDarwin.open(path("lease"), WSUDarwin.O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        lease = FileHandle(_wsuFileDescriptor: second, closeOnDealloc: true)
        XCTAssertEqual(flock(second, LOCK_EX | LOCK_NB), 0)
        lease = nil
        XCTAssertEqual(lockExclusively(), 0, "errno \(WSUDarwin.errno)")
    }

    func testChildSeesEndOfFileWhenTheWriteEndIsClosed() throws {
        XCTAssertEqual(try roundTrip(Data("hello".utf8)), "5")
        XCTAssertEqual(try roundTrip(Data()), "0")
    }

    /// Far more than the pipe holds, so the writes stall and resume.
    func testLargeInputReachesAChildThroughANonBlockingPipe() throws {
        XCTAssertEqual(try roundTrip(Data(repeating: 0x61, count: 3_000_000)), "3000000")
    }
}
