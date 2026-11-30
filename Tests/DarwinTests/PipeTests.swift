import Foundation
import WSUDarwin
import XCTest

/// Pipes, `O_NONBLOCK` and `poll`: Docs/darwin-descriptors.md, "read, write, pread" and "poll".
final class PipeTests: DarwinTestCase {
    private var reading: Int32 = -1
    private var writing: Int32 = -1

    override func setUpWithError() throws {
        try super.setUpWithError()
        var ends: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&ends), 0)
        reading = ends[0]
        writing = ends[1]
    }

    override func tearDownWithError() throws {
        if reading >= 0 { close(reading) }
        if writing >= 0 { close(writing) }
        try super.tearDownWithError()
    }

    private func closeReading() {
        XCTAssertEqual(close(reading), 0)
        reading = -1
    }

    private func closeWriting() {
        XCTAssertEqual(close(writing), 0)
        writing = -1
    }

    private func setNonBlocking(_ descriptor: Int32) {
        XCTAssertEqual(fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK), 0)
        XCTAssertNotEqual(fcntl(descriptor, F_GETFL) & O_NONBLOCK, 0)
    }

    /// Calls `poll` on one descriptor and returns what it found, or nil on a timeout.
    private func poll(_ descriptor: Int32, _ events: Int32, timeout: Int32) -> Int32? {
        var entry = pollfd(fd: descriptor, events: Int16(events), revents: 0)
        let result = WSUDarwin.poll(&entry, 1, timeout)
        XCTAssertGreaterThanOrEqual(result, 0)
        return result == 0 ? nil : Int32(entry.revents)
    }

    func testBytesGoThroughAndThePipeReportsItself() {
        XCTAssertEqual(writeAll(writing, "through"), 7)
        var info = stat()
        XCTAssertEqual(fstat(reading, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFIFO)
        XCTAssertEqual(info.st_size, 7)
        var buffer = [UInt8](repeating: 0, count: 3)
        XCTAssertEqual(read(reading, &buffer, 3), 3)
        XCTAssertEqual(buffer, Array("thr".utf8))
        XCTAssertEqual(fcntl(reading, F_GETFL), O_RDONLY)
        XCTAssertEqual(fcntl(writing, F_GETFL), O_WRONLY)

        // Each end goes one way, and a pipe has no positions.
        var byte: UInt8 = 0
        assertFails(write(reading, &byte, 1), EBADF)
        assertFails(read(writing, &byte, 1), EBADF)
        assertFails(pread(reading, &byte, 1, 0), ESPIPE)
        // A read of nothing does not wait.
        XCTAssertEqual(read(reading, &byte, 0), 0)
    }

    func testBlockingReadWaitsForAWriterAndSeesEndOfFile() {
        let started = Date()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { [writing] in
            var byte: UInt8 = 7
            write(writing, &byte, 1)
        }
        var byte: UInt8 = 0
        XCTAssertEqual(read(reading, &byte, 1), 1)
        XCTAssertEqual(byte, 7)
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 0.15, "the read should have waited for the write")

        // What was written before the writer closed is still read; then the end.
        XCTAssertEqual(writeAll(writing, "last"), 4)
        closeWriting()
        XCTAssertEqual(readAll(reading), "last")
        XCTAssertEqual(read(reading, &byte, 1), 0)
        XCTAssertEqual(read(reading, &byte, 1), 0)
    }

    func testWriteToAPipeWithNoReaderFailsWithEPIPE() {
        XCTAssertEqual(fcntl(writing, F_SETNOSIGPIPE, 1), 0)
        closeReading()
        var byte: UInt8 = 1
        assertFails(write(writing, &byte, 1), EPIPE)
        setNonBlocking(writing)
        assertFails(write(writing, &byte, 1), EPIPE)
    }

    func testNonBlockingReadFailsWithEAGAINUntilThereIsData() {
        setNonBlocking(reading)
        var buffer = [UInt8](repeating: 0, count: 64)
        assertFails(read(reading, &buffer, buffer.count), EAGAIN)
        XCTAssertEqual(writeAll(writing, "now"), 3)
        XCTAssertEqual(read(reading, &buffer, buffer.count), 3)
        // The way Mac code drains a pipe: read until nothing is left.
        XCTAssertEqual(writeAll(writing, String(repeating: "x", count: 200)), 200)
        var drained = 0
        while true {
            let count = read(reading, &buffer, buffer.count)
            guard count > 0 else {
                XCTAssertEqual(count, -1)
                XCTAssertEqual(errno, EAGAIN)
                break
            }
            drained += count
        }
        XCTAssertEqual(drained, 200)

        // With the writer gone a non-blocking read reports the end, not "try again".
        closeWriting()
        XCTAssertEqual(read(reading, &buffer, buffer.count), 0)

        // Turning the flag off makes reads wait again.
        XCTAssertEqual(fcntl(reading, F_SETFL, 0), 0)
        XCTAssertEqual(fcntl(reading, F_GETFL), O_RDONLY)
        XCTAssertEqual(read(reading, &buffer, buffer.count), 0)
    }

    func testNonBlockingWriteFailsWithEAGAINWhenThePipeIsFull() {
        setNonBlocking(writing)
        let chunk = [UInt8](repeating: 0x61, count: 1000)
        var written = 0
        var attempts = 0
        while attempts < 10_000 {
            attempts += 1
            let count = write(writing, chunk, chunk.count)
            if count < 0 {
                XCTAssertEqual(errno, EAGAIN)
                break
            }
            XCTAssertGreaterThan(count, 0)
            written += count
        }
        XCTAssertGreaterThanOrEqual(written, 4096, "a pipe holds at least a page")
        XCTAssertLessThan(attempts, 10_000, "the pipe never filled")
        // A small write is all or nothing.
        var byte: UInt8 = 0x62
        assertFails(write(writing, &byte, 1), EAGAIN)

        // Reading makes room, and the write goes through.
        var buffer = [UInt8](repeating: 0, count: 2000)
        XCTAssertEqual(read(reading, &buffer, buffer.count), 2000)
        XCTAssertEqual(write(writing, chunk, chunk.count), 1000)
        // A write longer than the room left is cut to it rather than refused.
        XCTAssertEqual(write(writing, chunk + chunk, 2000), 1000)

        // Everything written arrives, in order.
        closeWriting()
        var total = 2000
        while true {
            let count = read(reading, &buffer, buffer.count)
            guard count > 0 else { break }
            total += count
        }
        XCTAssertEqual(total, written + 2000)
    }

    func testPollTimesOutAndIsSatisfied() {
        // Nothing to read: the timeout expires, and not early.
        var started = Date()
        XCTAssertNil(poll(reading, POLLIN, timeout: 150))
        var elapsed = Date().timeIntervalSince(started)
        XCTAssertGreaterThanOrEqual(elapsed, 0.14)
        XCTAssertLessThan(elapsed, 3)
        XCTAssertNil(poll(reading, POLLIN, timeout: 0))

        // A write arrives while poll waits: it returns then, not at the timeout.
        started = Date()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { [writing] in
            var byte: UInt8 = 1
            write(writing, &byte, 1)
        }
        XCTAssertEqual(poll(reading, POLLIN | POLLHUP | POLLERR, timeout: 30_000), POLLIN)
        elapsed = Date().timeIntervalSince(started)
        XCTAssertGreaterThan(elapsed, 0.15)
        XCTAssertLessThan(elapsed, 5)
        // Still readable until it is read.
        XCTAssertEqual(poll(reading, POLLIN, timeout: 0), POLLIN)
        var byte: UInt8 = 0
        XCTAssertEqual(read(reading, &byte, 1), 1)
        XCTAssertNil(poll(reading, POLLIN, timeout: 0))

        // The writing end has room.
        XCTAssertEqual(poll(writing, POLLOUT | POLLHUP | POLLERR, timeout: 0), POLLOUT)

        // Several descriptors: only the ready ones are counted and marked.
        try? make("file")
        let file = open(path("file"), O_RDONLY)
        var entries = [
            pollfd(fd: reading, events: Int16(POLLIN), revents: 0),
            pollfd(fd: file, events: Int16(POLLIN | POLLOUT), revents: 0),
            pollfd(fd: -1, events: Int16(POLLIN), revents: 0),
            pollfd(fd: writing, events: Int16(POLLOUT), revents: 0),
        ]
        XCTAssertEqual(WSUDarwin.poll(&entries, nfds_t(entries.count), -1), 2)
        XCTAssertEqual(entries.map { Int32($0.revents) }, [0, POLLIN | POLLOUT, 0, POLLOUT])
        XCTAssertEqual(close(file), 0)
    }

    func testPollReportsHangUp() {
        // The writer goes while poll waits on the reading end, with no timeout.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { [writing] in close(writing) }
        let found = poll(reading, POLLIN | POLLHUP | POLLERR, timeout: -1)
        writing = -1
        XCTAssertEqual(found, POLLHUP)
        var byte: UInt8 = 0
        XCTAssertEqual(read(reading, &byte, 1), 0)
    }

    func testPollReportsHangUpOnTheWritingEnd() {
        closeReading()
        XCTAssertEqual(poll(writing, POLLOUT | POLLHUP | POLLERR, timeout: 0), POLLHUP)
    }

    func testPollOnDataThenHangUp() {
        XCTAssertEqual(writeAll(writing, "tail"), 4)
        closeWriting()
        // Data first; the hang-up shows once it has been read.
        XCTAssertEqual(poll(reading, POLLIN | POLLHUP, timeout: 0), POLLIN)
        XCTAssertEqual(readAll(reading), "tail")
        XCTAssertEqual(poll(reading, POLLIN | POLLHUP, timeout: 0), POLLHUP)
    }

    /// A pipe that is full must not turn its writer's poll-and-write loop
    /// into a spin, and must report room as soon as there is some.
    func testAFullPipeDoesNotSpinItsWriter() {
        setNonBlocking(writing)
        let chunk = [UInt8](repeating: 0x61, count: 512)
        while write(writing, chunk, chunk.count) > 0 {}
        XCTAssertEqual(errno, EAGAIN)

        let deadline = Date().addingTimeInterval(0.3)
        var attempts = 0
        while Date() < deadline {
            _ = poll(writing, POLLOUT, timeout: 50)
            if write(writing, chunk, chunk.count) > 0 { XCTFail("the pipe was full"); break }
            attempts += 1
        }
        XCTAssertLessThan(attempts, 400, "\(attempts) attempts in 0.3 s is a spin")

        // The same when there is some room, and not enough for a write that
        // must go through whole.
        var buffer = [UInt8](repeating: 0, count: 4096)
        XCTAssertEqual(read(reading, &buffer, 100), 100)
        let secondDeadline = Date().addingTimeInterval(0.3)
        attempts = 0
        while Date() < secondDeadline {
            _ = poll(writing, POLLOUT, timeout: 50)
            if write(writing, chunk, chunk.count) > 0 { XCTFail("there was no room for the whole write"); break }
            XCTAssertEqual(errno, EAGAIN)
            attempts += 1
        }
        XCTAssertLessThan(attempts, 400, "\(attempts) attempts in 0.3 s is a spin")

        // Once the reader has made room, the writer is told without delay.
        XCTAssertEqual(read(reading, &buffer, buffer.count), 4096)
        XCTAssertEqual(poll(writing, POLLOUT, timeout: 0), POLLOUT)
        XCTAssertEqual(write(writing, chunk, chunk.count), 512)
    }

    /// The self-pipe Mac code uses to interrupt a wait: both ends
    /// non-blocking, one byte written from another thread.
    func testWakePipeInterruptsAnIndefinitePoll() {
        for descriptor in [reading, writing] {
            setNonBlocking(descriptor)
            XCTAssertEqual(fcntl(descriptor, F_SETFD, FD_CLOEXEC), 0)
        }
        var other: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&other), 0)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { [writing] in
            var byte: UInt8 = 1
            write(writing, &byte, 1)
        }
        var entries = [
            pollfd(fd: other[0], events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0),
            pollfd(fd: reading, events: Int16(POLLIN), revents: 0),
        ]
        XCTAssertEqual(WSUDarwin.poll(&entries, 2, -1), 1)
        XCTAssertEqual(entries[0].revents, 0)
        XCTAssertNotEqual(entries[1].revents, 0)
        var bytes = [UInt8](repeating: 0, count: 64)
        while read(reading, &bytes, bytes.count) > 0 {}
        XCTAssertEqual(errno, EAGAIN)
        XCTAssertEqual(close(other[0]), 0)
        XCTAssertEqual(close(other[1]), 0)
    }

    func testDuplicatedEndsShareTheNonBlockingFlag() {
        let copy = fcntl(reading, F_DUPFD_CLOEXEC, 3)
        XCTAssertGreaterThanOrEqual(copy, 3)
        setNonBlocking(reading)
        XCTAssertNotEqual(fcntl(copy, F_GETFL) & O_NONBLOCK, 0)
        var byte: UInt8 = 0
        assertFails(read(copy, &byte, 1), EAGAIN)
        // The pipe stays open for reading until both are closed.
        closeReading()
        XCTAssertEqual(write(writing, &byte, 1), 1)
        XCTAssertEqual(read(copy, &byte, 1), 1)
        XCTAssertEqual(close(copy), 0)
        assertFails(write(writing, &byte, 1), EPIPE)
    }
}
