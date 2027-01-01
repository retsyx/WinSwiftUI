import Foundation
import WSUDarwin
import XCTest

/// FIFOs: Docs/darwin-descriptors.md, "FIFOs".
final class FIFOTests: DarwinTestCase {
    /// Opens a FIFO for writing the way Mac code does: without blocking,
    /// again and again while no reader has it open.
    private func openWhenAReaderArrives(_ fifo: String, within seconds: TimeInterval = 30) -> Int32 {
        let deadline = Date().addingTimeInterval(seconds)
        while true {
            let descriptor = open(fifo, O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            if descriptor >= 0 { return descriptor }
            guard errno == ENXIO, Date() < deadline else { return -1 }
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    func testWriterAndAnUnshimmedReader() throws {
        let fifo = path("start")
        XCTAssertEqual(mkfifo(fifo, 0o600), 0, "errno \(errno)")
        assertFails(mkfifo(fifo, 0o600), EEXIST)

        // The path exists and says what it is.
        let info = status("start")
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFIFO)
        XCTAssertEqual(info.st_uid, getuid())
        XCTAssertEqual(info.st_mode & 0o777, 0o600)

        // No reader yet.
        assertFails(open(fifo, O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC), ENXIO)
        assertFails(open(fifo, O_WRONLY | O_NONBLOCK), ENXIO)
        // Reading it here is not provided.
        assertFails(open(fifo, O_RDONLY | O_NONBLOCK), ENOTSUP)

        // The reader is an ordinary process that is given the pipe's name in
        // place of the path. It reads to the end and reports what it got.
        let name = try XCTUnwrap(_wsuPipeName(forFIFO: fifo))
        XCTAssertTrue(name.hasPrefix(#"\\.\pipe\"#), name)
        XCTAssertNil(_wsuPipeName(forFIFO: path("")))
        XCTAssertNil(_wsuPipeName(forFIFO: path("absent")))
        let (reader, _, output) = try Tools.python(
            "import sys; data = open(sys.argv[1], 'rb').read(); print(len(data), data.decode(), flush=True)", [name])
        try reader.run()

        let descriptor = openWhenAReaderArrives(fifo)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "the FIFO never got its reader: errno \(errno)")
        var opened = stat()
        XCTAssertEqual(fstat(descriptor, &opened), 0)
        XCTAssertEqual(opened.st_mode & S_IFMT, S_IFIFO)
        XCTAssertEqual(fcntl(descriptor, F_GETFL), O_WRONLY | O_NONBLOCK)
        var entry = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        XCTAssertEqual(poll(&entry, 1, 1_000), 1)
        XCTAssertEqual(Int32(entry.revents), POLLOUT)

        // What Mac code sends: one write of at most PIPE_BUF bytes, which must go through whole.
        let options = String(repeating: "o", count: Int(PIPE_BUF) - 6) + " done."
        XCTAssertEqual(writeAll(descriptor, options), Int(PIPE_BUF))
        var byte: UInt8 = 0
        assertFails(read(descriptor, &byte, 1), EBADF)

        // Closing is the reader's end-of-file: it stops reading, with everything written.
        XCTAssertEqual(close(descriptor), 0)
        XCTAssertEqual(output.readLine(), "\(PIPE_BUF) \(options)")
        reader.waitUntilExit()
        XCTAssertEqual(reader.terminationStatus, 0)

        // A FIFO made here carries one conversation.
        assertFails(open(fifo, O_WRONLY | O_NONBLOCK), ENXIO)
        XCTAssertEqual(status("start").st_mode & S_IFMT, S_IFIFO)
        // Removing the marker through the layer forgets the FIFO.
        XCTAssertEqual(unlinkat(AT_FDCWD, fifo, 0), 0, "errno \(errno)")
        XCTAssertFalse(exists("start"))
        XCTAssertNil(_wsuPipeName(forFIFO: fifo))
    }

    func testAWriterWhoseReaderHasGoneGetsEPIPE() throws {
        let fifo = path("abandoned")
        XCTAssertEqual(mkfifo(fifo, 0o600), 0, "errno \(errno)")
        let name = try XCTUnwrap(_wsuPipeName(forFIFO: fifo))
        // This reader takes five bytes and leaves.
        let (reader, _, output) = try Tools.python(
            "import sys; pipe = open(sys.argv[1], 'rb', buffering=0); print(pipe.read(5).decode(), flush=True); pipe.close()", [name])
        try reader.run()

        let descriptor = openWhenAReaderArrives(fifo)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        XCTAssertEqual(fcntl(descriptor, F_SETNOSIGPIPE, 1), 0)
        XCTAssertEqual(writeAll(descriptor, "hello"), 5)
        XCTAssertEqual(output.readLine(), "hello")
        reader.waitUntilExit()

        assertFails(writeAll(descriptor, "anybody?"), EPIPE)
        var entry = pollfd(fd: descriptor, events: Int16(POLLOUT | POLLHUP | POLLERR), revents: 0)
        XCTAssertEqual(poll(&entry, 1, 0), 1)
        XCTAssertEqual(Int32(entry.revents), POLLHUP)
        XCTAssertEqual(close(descriptor), 0)
    }

    /// Without O_NONBLOCK the open waits for the reader, and two writers
    /// share the FIFO: the reader sees the end when both have closed.
    func testBlockingOpenWaitsForTheReaderAndWritersShare() throws {
        let fifo = path("shared")
        XCTAssertEqual(mkfifo(fifo, 0o600), 0, "errno \(errno)")
        let name = try XCTUnwrap(_wsuPipeName(forFIFO: fifo))
        let (reader, _, output) = try Tools.python(
            "import sys; print(open(sys.argv[1], 'rb').read().decode(), flush=True)", [name])
        let started = Date()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { try? reader.run() }

        let first = open(fifo, O_WRONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(first, 0, "errno \(errno)")
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 0.25, "the open should have waited for the reader")
        XCTAssertEqual(fcntl(first, F_GETFL), O_WRONLY)
        let second = open(fifo, O_WRONLY | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(second, 0, "errno \(errno)")
        let copy = fcntl(first, F_DUPFD_CLOEXEC, 3)

        XCTAssertEqual(writeAll(first, "one "), 4)
        XCTAssertEqual(close(first), 0)
        XCTAssertEqual(writeAll(second, "two "), 4)
        XCTAssertEqual(close(second), 0)
        // A writer is still there, so the reader is still reading, and one more may join.
        let third = open(fifo, O_WRONLY | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(third, 0, "errno \(errno)")
        XCTAssertEqual(close(third), 0)
        XCTAssertEqual(writeAll(copy, "three"), 5)
        XCTAssertEqual(close(copy), 0)

        XCTAssertEqual(output.readLine(), "one two three")
        reader.waitUntilExit()
        XCTAssertEqual(reader.terminationStatus, 0)
    }

    func testFIFOsAreForgottenWhenTheirFolderIsRemovedBehindTheLayer() throws {
        try FileManager.default.createDirectory(atPath: path("build"), withIntermediateDirectories: false)
        XCTAssertEqual(mkfifo(path("build/start"), 0o600), 0, "errno \(errno)")
        XCTAssertNotNil(_wsuPipeName(forFIFO: path("build/start")))
        // Foundation removes the folder, as Mac code does with a build folder.
        try FileManager.default.removeItem(atPath: path("build"))
        XCTAssertNil(_wsuPipeName(forFIFO: path("build/start")))

        // A file that later takes the same path is a file.
        try FileManager.default.createDirectory(atPath: path("build"), withIntermediateDirectories: false)
        try make("build/start", containing: "plain")
        XCTAssertEqual(status("build/start").st_mode & S_IFMT, S_IFREG)
        // The next mkfifo lets go of what was left of the old one.
        XCTAssertEqual(mkfifo(path("build/other"), 0o644), 0, "errno \(errno)")
        XCTAssertEqual(status("build/other").st_mode & S_IFMT, S_IFIFO)
        assertFails(mkfifo(path("no-such-folder/fifo"), 0o600), ENOENT)
    }
}

/// `kill`: Docs/darwin-descriptors.md, "kill".
final class ProcessTests: DarwinTestCase {
    private func startSleeper() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "C:/Windows/System32/ping.exe")
        process.arguments = ["-n", "120", "127.0.0.1"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    func testSignalZeroTellsALiveProcessFromADeadOne() throws {
        let process = try startSleeper()
        let pid = process.processIdentifier
        XCTAssertEqual(kill(pid, 0), 0, "errno \(errno)")
        XCTAssertTrue(process.isRunning)
        XCTAssertEqual(kill(pid_t(ProcessInfo.processInfo.processIdentifier), 0), 0)

        XCTAssertEqual(kill(pid, SIGKILL), 0, "errno \(errno)")
        process.waitUntilExit()
        XCTAssertFalse(process.isRunning)
        // Foundation reads the exit as "ended by this signal".
        XCTAssertEqual(process.terminationReason, .uncaughtSignal)
        XCTAssertEqual(process.terminationStatus, SIGKILL)

        // The same ID, now dead, while Foundation still holds the process.
        assertFails(kill(pid, 0), ESRCH)
        assertFails(kill(pid, SIGKILL), ESRCH)
        withExtendedLifetime(process) {}
    }

    func testTerminateSignalEndsAProcess() throws {
        let process = try startSleeper()
        XCTAssertEqual(kill(process.processIdentifier, SIGTERM), 0, "errno \(errno)")
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .uncaughtSignal)
        XCTAssertEqual(process.terminationStatus, SIGTERM)
    }

    /// A test that stands for a crash of a child sends it the fault's signal,
    /// and an app reads from the signal's number what ended the child.
    func testEverySignalThatEndsAProcessEndsItAsThatSignal() throws {
        let numbers: [Int32] = [SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP, SIGABRT, SIGHUP, SIGINT, SIGQUIT, SIGPIPE, SIGALRM, SIGUSR1, SIGUSR2]
        for number in numbers {
            let process = try startSleeper()
            let sent = kill(process.processIdentifier, number)
            XCTAssertEqual(sent, 0, "signal \(number): errno \(errno)")
            process.waitUntilExit()
            XCTAssertEqual(process.terminationReason, .uncaughtSignal, "signal \(number)")
            XCTAssertEqual(process.terminationStatus, number)
        }
    }

    func testWhatIsNotProvidedFails() throws {
        let own = pid_t(ProcessInfo.processInfo.processIdentifier)
        // Signals that do not end a process, and a number that is no signal.
        assertFails(kill(own, SIGSTOP), EINVAL)
        assertFails(kill(own, SIGCONT), EINVAL)
        assertFails(kill(own, 999), EINVAL)
        // Process groups.
        assertFails(kill(0, 0), ENOTSUP)
        assertFails(kill(-own, SIGTERM), ENOTSUP)
        // A process ID that cannot exist: they are multiples of four.
        assertFails(kill(0x7FFF_FFF1, 0), ESRCH)
    }
}
