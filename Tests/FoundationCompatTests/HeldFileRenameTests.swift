@testable import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

/// A folder renamed while this process has a file of it open, and locked:
/// Sources/Darwin/HeldFiles.swift. An app locks a file in a folder and renames
/// the folder with the lock held, so that nobody takes the folder in between.
final class HeldFileRenameTests: XCTestCase {
    private var root: URL!
    private var folder: URL { root.appendingPathComponent("runtime") }
    private var moved: URL { root.appendingPathComponent("moved") }

    override func setUpWithError() throws {
        root = try Probe.makeFolder("HeldFile")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
    }

    private func put(_ text: String, _ descriptor: Int32) -> Int {
        let bytes = Array(text.utf8)
        return WSUDarwin.write(descriptor, bytes, bytes.count)
    }

    /// Whether another opening of the file can have the lock.
    private func canLock(_ file: URL, _ mode: Int32) -> Bool {
        let other = WSUDarwin.open(file.path, WSUDarwin.O_RDWR)
        XCTAssertGreaterThanOrEqual(other, 0)
        defer { WSUDarwin.close(other) }
        return WSUDarwin.flock(other, mode | WSUDarwin.LOCK_NB) == 0
    }

    func testAFolderIsRenamedAroundAFileThisProcessHoldsOpenAndLocked() throws {
        let rounds: [(mode: Int32, move: String)] = [(WSUDarwin.LOCK_EX, "rename"), (WSUDarwin.LOCK_SH, "rename"), (WSUDarwin.LOCK_EX, "moveItem")]
        for (mode, move) in rounds {
            let held = WSUDarwin.open(folder.appendingPathComponent(".in-use").path, WSUDarwin.O_RDWR | WSUDarwin.O_CREAT, 0o600)
            XCTAssertGreaterThanOrEqual(held, 0, "errno \(WSUDarwin.errno)")
            XCTAssertEqual(put("abc", held), 3)
            XCTAssertEqual(WSUDarwin.flock(held, mode | WSUDarwin.LOCK_NB), 0)
            // A duplicate shares the position and the lock.
            let twin = WSUDarwin.fcntl(held, WSUDarwin.F_DUPFD_CLOEXEC, 0)
            XCTAssertGreaterThanOrEqual(twin, 0)
            try Data("beside".utf8).write(to: folder.appendingPathComponent("other.txt"))

            if move == "rename" {
                XCTAssertEqual(WSUDarwin.rename(folder.path, moved.path), 0, "\(mode) errno \(WSUDarwin.errno)")
            } else {
                try FileManager.default._wsuMoveItem(at: folder, to: moved)
            }
            XCTAssertEqual(try names(), ["moved"], "a name was left beside the folder, or the folder did not move")

            // The descriptors are the file still, where they stood.
            XCTAssertEqual(put("de", twin), 2)
            XCTAssertEqual(put("f", held), 1)
            let file = moved.appendingPathComponent(".in-use")
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "abcdef")
            XCTAssertEqual(try String(contentsOf: moved.appendingPathComponent("other.txt"), encoding: .utf8), "beside")
            // And the lock is held still, through both.
            XCTAssertFalse(canLock(file, WSUDarwin.LOCK_EX), "the lock went with the rename")
            XCTAssertEqual(canLock(file, WSUDarwin.LOCK_SH), mode == WSUDarwin.LOCK_SH)
            XCTAssertEqual(WSUDarwin.close(held), 0)
            XCTAssertFalse(canLock(file, WSUDarwin.LOCK_EX), "the duplicate holds it")
            XCTAssertEqual(WSUDarwin.close(twin), 0)
            XCTAssertTrue(canLock(file, WSUDarwin.LOCK_EX), "nobody holds it now")

            // Back, for the next round: with nothing open it renames as ever.
            XCTAssertEqual(WSUDarwin.rename(moved.path, folder.path), 0)
            try FileManager.default.removeItem(at: folder.appendingPathComponent(".in-use"))
            try FileManager.default.removeItem(at: folder.appendingPathComponent("other.txt"))
        }
    }

    /// A descriptor that stayed open through the rename can be watched for
    /// its file's lock to be let go of.
    func testALockIsWatchedThroughADescriptorWhoseFolderWasRenamed() throws {
        let held = WSUDarwin.open(folder.appendingPathComponent("lock").path, WSUDarwin.O_RDWR | WSUDarwin.O_CREAT, 0o600)
        XCTAssertGreaterThanOrEqual(held, 0, "errno \(WSUDarwin.errno)")
        XCTAssertEqual(WSUDarwin.rename(folder.path, moved.path), 0, "errno \(WSUDarwin.errno)")
        let other = WSUDarwin.open(moved.appendingPathComponent("lock").path, WSUDarwin.O_RDWR)
        XCTAssertEqual(WSUDarwin.flock(other, WSUDarwin.LOCK_EX | WSUDarwin.LOCK_NB), 0)

        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: held, eventMask: .funlock, queue: .global())
        let registered = DispatchSemaphore(value: 0), released = DispatchSemaphore(value: 0), cancelled = DispatchSemaphore(value: 0)
        source.setRegistrationHandler { registered.signal() }
        source.setEventHandler { released.signal() }
        source.setCancelHandler { cancelled.signal() }
        source.activate()
        XCTAssertEqual(registered.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(released.wait(timeout: .now() + 0.3), .timedOut)
        XCTAssertEqual(WSUDarwin.flock(other, WSUDarwin.LOCK_UN), 0)
        XCTAssertEqual(released.wait(timeout: .now() + 10), .success)
        source.cancel()
        XCTAssertEqual(cancelled.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(WSUDarwin.close(other), 0)
        XCTAssertEqual(WSUDarwin.close(held), 0)
    }

    /// A file handle is made over a descriptor in steps, by the handle the
    /// descriptor had at the first. Another thread's rename of the folder,
    /// which puts another handle under the descriptor, waits for the last.
    func testAFolderIsRenamedWhileAFileHandleIsMadeOverADescriptor() throws {
        for takesOver in [false, true] {
            let file = folder.appendingPathComponent("file")
            try Data("abc".utf8).write(to: file)
            let held = WSUDarwin.open(file.path, WSUDarwin.O_RDONLY)
            XCTAssertGreaterThanOrEqual(held, 0, "errno \(WSUDarwin.errno)")
            let (from, to) = (folder.path, moved.path), renamed = DispatchSemaphore(value: 0)
            let rename: @Sendable () -> Void = {
                Thread {
                    let result = WSUDarwin.rename(from, to)
                    XCTAssertEqual(result, 0, "errno \(WSUDarwin.errno)")
                    renamed.signal()
                }.start()
                XCTAssertEqual(renamed.wait(timeout: .now() + 0.3), .timedOut, "the folder was renamed meanwhile")
            }
            let handle = FileHandleSeam.$handleFound.withValue(rename) { FileHandle(_wsuFileDescriptor: held, closeOnDealloc: takesOver) }
            XCTAssertEqual(try handle.readToEnd(), Data("abc".utf8))
            // What the file handle has open is in the way until it is closed.
            try _wsuClose(handle)
            XCTAssertEqual(renamed.wait(timeout: .now() + 10), .success)
            XCTAssertEqual(WSUDarwin.close(held), takesOver ? -1 : 0)
            try XCTSkipIf(testRun?.failureCount != 0, "a handle that somebody closed is not handed over")
            XCTAssertEqual(WSUDarwin.rename(to, from), 0, "errno \(WSUDarwin.errno)")
        }
    }

    /// A handle that is not a descriptor of this layer's, as another
    /// process's is not, stays in the way, and the rename is refused as
    /// before, with nothing changed and nothing left behind.
    func testAFolderHeldBySomebodyElsesHandleIsStillRefused() throws {
        let file = folder.appendingPathComponent(".in-use")
        try Data("abc".utf8).write(to: file)
        let theirs = Probe.windows(file).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        XCTAssertNotEqual(theirs, INVALID_HANDLE_VALUE)
        // One of this layer's beside it, which alone would not have been in the way.
        let own = WSUDarwin.open(file.path, WSUDarwin.O_RDONLY)
        XCTAssertGreaterThanOrEqual(own, 0)
        XCTAssertEqual(WSUDarwin.flock(own, WSUDarwin.LOCK_SH | WSUDarwin.LOCK_NB), 0)

        XCTAssertEqual(WSUDarwin.rename(folder.path, moved.path), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.EACCES)
        XCTAssertEqual(try names(), ["runtime"])
        var byte: UInt8 = 0
        XCTAssertEqual(WSUDarwin.read(own, &byte, 1), 1)
        XCTAssertEqual(byte, UInt8(ascii: "a"))
        XCTAssertFalse(canLock(file, WSUDarwin.LOCK_EX), "the lock was lost on the way")

        CloseHandle(theirs)
        XCTAssertEqual(WSUDarwin.rename(folder.path, moved.path), 0, "errno \(WSUDarwin.errno)")
        XCTAssertEqual(WSUDarwin.read(own, &byte, 1), 1)
        XCTAssertEqual(byte, UInt8(ascii: "b"))
        XCTAssertEqual(WSUDarwin.close(own), 0)
        XCTAssertEqual(try names(), ["moved"])
    }
}
