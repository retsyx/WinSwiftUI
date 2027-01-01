import Foundation
import WinSDK
import WSUDarwin
import XCTest

/// A FIFO opened for reading and writing before its reader is there, and a
/// FIFO's marker as every process sees it: Docs/darwin-descriptors.md, "FIFOs".
final class FIFOBeforeItsReaderTests: DarwinTestCase {
    /// A process that is not this layer's reads a FIFO by the pipe its marker names.
    private func reader(of fifo: String, _ code: String) throws -> (process: Process, output: Pipe) {
        let name = try XCTUnwrap(_wsuPipeName(forFIFO: fifo))
        let (process, _, output) = try Tools.python(code, [name])
        try process.run()
        return (process, output)
    }

    func testWhatIsWrittenBeforeTheReaderOpensTheFIFOIsKeptForIt() throws {
        let fifo = path("start")
        XCTAssertEqual(mkfifo(fifo, 0o600), 0, "errno \(errno)")
        // As a Mac app that starts its reader later: there at once, with nobody reading.
        let descriptor = open(fifo, O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        defer { close(descriptor) }
        var opened = stat()
        XCTAssertEqual(fstat(descriptor, &opened), 0)
        XCTAssertEqual(opened.st_mode & S_IFMT, S_IFIFO)
        XCTAssertEqual(fcntl(descriptor, F_GETFL), O_RDWR | O_NONBLOCK)

        XCTAssertEqual(writeAll(descriptor, "first\n"), 6)
        XCTAssertEqual(writeAll(descriptor, "second\n"), 7)
        // A second descriptor shares the end: it is a writer where there is a reader, this one.
        let other = open(fifo, O_WRONLY | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(other, 0, "errno \(errno)")
        XCTAssertEqual(writeAll(other, "third\n"), 6)
        XCTAssertEqual(close(other), 0)
        Thread.sleep(forTimeInterval: 0.3)

        let (process, output) = try reader(of: fifo, """
            import sys
            with open(sys.argv[1], 'rb') as pipe:
                for line in pipe:
                    print(line.decode().strip(), flush=True)
            print('end', flush=True)
            """)
        XCTAssertEqual(output.readLine(), "first")
        XCTAssertEqual(output.readLine(), "second")
        XCTAssertEqual(output.readLine(), "third")
        // With the reader there, a write goes to the pipe as any writer's.
        XCTAssertEqual(writeAll(descriptor, "fourth\n"), 7)
        XCTAssertEqual(output.readLine(), "fourth")
        // Reading through the descriptor is not provided.
        var byte: UInt8 = 0
        assertFails(read(descriptor, &byte, 1), EBADF)
        XCTAssertEqual(close(descriptor), 0)
        XCTAssertEqual(output.readLine(), "end")
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(unlink(fifo), 0)
    }

    /// Removing the name takes nothing from who has the FIFO open.
    func testAWriterGoesOnOnceTheNameIsRemoved() throws {
        for writesBefore in [true, false] {
            let fifo = path("named")
            XCTAssertEqual(mkfifo(fifo, 0o600), 0, "errno \(errno)")
            let name = try XCTUnwrap(_wsuPipeName(forFIFO: fifo))
            let descriptor = open(fifo, O_RDWR | O_NONBLOCK)
            XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
            if writesBefore { XCTAssertEqual(writeAll(descriptor, "first\n"), 6) }
            XCTAssertEqual(unlink(fifo), 0, "errno \(errno)")
            assertFails(open(fifo, O_WRONLY | O_NONBLOCK), ENOENT)
            // Time for what was kept to be let go of.
            Thread.sleep(forTimeInterval: 0.05)
            guard writeAll(descriptor, "second\n") == 7 else {
                XCTFail("errno \(errno)")
                close(descriptor)
                return
            }
            let twin = fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
            XCTAssertEqual(close(descriptor), 0)

            let (process, _, output) = try Tools.python("""
                import sys
                with open(sys.argv[1], 'rb') as pipe:
                    for line in pipe:
                        print(line.decode().strip(), flush=True)
                print('end', flush=True)
                """, [name])
            try process.run()
            if writesBefore { XCTAssertEqual(output.readLine(), "first") }
            XCTAssertEqual(output.readLine(), "second")
            XCTAssertEqual(writeAll(twin, "third\n"), 6)
            XCTAssertEqual(output.readLine(), "third")
            XCTAssertEqual(close(twin), 0)
            XCTAssertEqual(output.readLine(), "end")
            process.waitUntilExit()
        }
    }

    func testAsMuchAsThePipeHoldsIsKeptAndNoMore() throws {
        let fifo = path("full")
        XCTAssertEqual(mkfifo(fifo, 0o600), 0, "errno \(errno)")
        let descriptor = open(fifo, O_RDWR | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        defer { close(descriptor) }
        // A write of at most PIPE_BUF bytes goes whole or not at all.
        let piece = [UInt8](repeating: UInt8(ascii: "x"), count: Int(PIPE_BUF))
        var kept = 0
        while true {
            let written = write(descriptor, piece, piece.count)
            if written < 0 { break }
            XCTAssertEqual(written, piece.count)
            kept += written
            XCTAssertLessThanOrEqual(kept, 1 << 20, "nothing bounds what is kept")
        }
        XCTAssertEqual(errno, EAGAIN)
        XCTAssertEqual(kept, 65_536)

        // The reader gets all of it, and room is made for more.
        let (process, output) = try reader(of: fifo, """
            import sys
            with open(sys.argv[1], 'rb') as pipe:
                print(len(pipe.read(65536 + 5)), flush=True)
            """)
        var more = -1
        for _ in 0..<2000 {
            more = write(descriptor, "more.", 5)
            if more >= 0 || errno != EAGAIN { break }
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTAssertEqual(more, 5, "errno \(errno)")
        XCTAssertEqual(output.readLine(), "65541")
        process.waitUntilExit()
        XCTAssertEqual(unlink(fifo), 0)
    }

    func testClosedBeforeAnyReaderCameTheFIFOIsOver() throws {
        let fifo = path("unread")
        XCTAssertEqual(mkfifo(fifo, 0o600), 0, "errno \(errno)")
        let descriptor = open(fifo, O_RDWR | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        XCTAssertEqual(writeAll(descriptor, "nobody reads this\n"), 18)
        XCTAssertEqual(close(descriptor), 0)
        assertFails(open(fifo, O_WRONLY | O_NONBLOCK), ENXIO)
        assertFails(open(fifo, O_RDWR | O_NONBLOCK), ENXIO)
        XCTAssertEqual(unlink(fifo), 0)
    }

    func testAReaderThatCameAndWentLeavesAWriterWithEPIPE() throws {
        let fifo = path("left")
        XCTAssertEqual(mkfifo(fifo, 0o600), 0, "errno \(errno)")
        let descriptor = open(fifo, O_RDWR | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        defer { close(descriptor) }
        let (process, _) = try reader(of: fifo, "import sys; open(sys.argv[1], 'rb').close()")
        process.waitUntilExit()
        var written = 0
        for _ in 0..<400 {
            written = write(descriptor, "late", 4)
            if written < 0 { break }
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTAssertEqual(written, -1)
        XCTAssertEqual(errno, EPIPE)
        XCTAssertEqual(unlink(fifo), 0)
    }

    func testAFIFOsMarkerSaysWhatItIsToEveryProcess() throws {
        let fifo = path("named")
        XCTAssertEqual(mkfifo(fifo, 0o600), 0, "errno \(errno)")
        // The marker is empty, and its stream names the pipe.
        XCTAssertEqual(contents("named"), "")
        var name = [UInt8](repeating: 0, count: 512)
        let length = getxattr(fifo, "wsu.fifo", &name, name.count, 0, 0)
        XCTAssertGreaterThan(length, 0, "errno \(errno)")
        XCTAssertEqual(String(decoding: name[..<max(length, 0)], as: UTF8.self), _wsuPipeName(forFIFO: fifo))
        XCTAssertEqual(unlink(fifo), 0)

        // A marker another process made, which this one has no pipe for: seen
        // as a FIFO, and opened as the empty file it is.
        try make("foreign")
        XCTAssertEqual(status("foreign").st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(setxattr(path("foreign"), "wsu.fifo", "\\\\.\\pipe\\elsewhere", 18, 0, 0), 0, "errno \(errno)")
        XCTAssertEqual(status("foreign").st_mode & S_IFMT, S_IFIFO)
        XCTAssertNil(_wsuPipeName(forFIFO: path("foreign")))
        let descriptor = open(path("foreign"), O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        var opened = stat()
        XCTAssertEqual(fstat(descriptor, &opened), 0)
        XCTAssertEqual(opened.st_mode & S_IFMT, S_IFIFO)
        XCTAssertEqual(close(descriptor), 0)
        // A file with something in it is a file, whatever streams it has.
        try make("file", containing: "contents")
        XCTAssertEqual(setxattr(path("file"), "wsu.fifo", "", 0, 0, 0), 0, "errno \(errno)")
        XCTAssertEqual(status("file").st_mode & S_IFMT, S_IFREG)
    }

    func testAFIFOMadeForAnotherProcessIsOnlyThere() throws {
        let directory = path("").withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, DWORD(FILE_READ_ATTRIBUTES) | DWORD(SYNCHRONIZE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let directory, directory != INVALID_HANDLE_VALUE else { return XCTFail("the folder did not open: \(GetLastError())") }
        defer { CloseHandle(directory) }
        var admitted = 0
        XCTAssertEqual(_wsuMakeFIFO(in: directory, named: ".program", mode: 0o644) { _ in admitted += 1 }, 0)
        XCTAssertEqual(admitted, 1)
        let information = status(".program")
        XCTAssertEqual(information.st_mode & S_IFMT, S_IFIFO)
        XCTAssertEqual(information.st_uid, getuid())
        // A list of its own, private whatever the mode's other bits.
        XCTAssertEqual(information.st_mode & 0o777, 0o600, String(information.st_mode, radix: 8))
        XCTAssertEqual(information.st_size, 0)
        XCTAssertNil(_wsuPipeName(forFIFO: path(".program")))
        // A name that is taken is not replaced.
        XCTAssertEqual(_wsuMakeFIFO(in: directory, named: ".program", mode: 0o600) { _ in admitted += 1 }, EEXIST)
        try make("taken", containing: "a file")
        XCTAssertEqual(_wsuMakeFIFO(in: directory, named: "taken", mode: 0o600) { _ in admitted += 1 }, EEXIST)
        XCTAssertEqual(contents("taken"), "a file")
        XCTAssertEqual(admitted, 1)
        XCTAssertEqual(unlink(path(".program")), 0, "errno \(errno)")
    }
}
