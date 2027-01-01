import Foundation
import Synchronization
import WinSDK
@testable import WSUDarwin
import XCTest

/// What a folder's rename does to the files of it that this process has open,
/// when something comes in between: Sources/Darwin/HeldFiles.swift.
final class HeldFileTests: DarwinTestCase {
    private func listing() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path(""))) ?? []).sorted()
    }

    /// A file in `folder`, open for reading and writing behind its "abc".
    private func hold() throws -> Int32 {
        try FileManager.default.createDirectory(atPath: path("folder"), withIntermediateDirectories: false)
        let held = open(path("folder/held"), O_RDWR | O_CREAT, 0o600)
        XCTAssertGreaterThanOrEqual(held, 0, "errno \(errno)")
        XCTAssertEqual(writeAll(held, "abc"), 3)
        return held
    }

    /// Whether another opening of the file can have the lock for itself.
    private func canLock(_ name: String) -> Bool {
        let other = open(path(name), O_RDWR)
        XCTAssertGreaterThanOrEqual(other, 0, "errno \(errno)")
        defer { close(other) }
        return flock(other, LOCK_EX | LOCK_NB) == 0
    }

    /// Renames `folder` to `moved`, with `call` made on another thread while
    /// the open files go over to their new handles: the rename's result and
    /// how often they did.
    private func rename(while call: @escaping @Sendable () -> Void) -> (result: Int32, moves: Int) {
        let moves = Mutex(0), called = DispatchGroup(), from = path("folder"), to = path("moved")
        let result = HeldFilesSeam.$beforeSwitch.withValue({
            guard moves.withLock({ $0 += 1; return $0 }) == 1 else { return }
            called.enter()
            Thread.detachNewThread { call(); called.leave() }
            // A call that is not made to wait is through by then.
            _ = called.wait(timeout: .now() + 0.3)
        }) { WSUDarwin.rename(from, to) }
        XCTAssertEqual(called.wait(timeout: .now() + 10), .success)
        return (result, moves.withLock { $0 })
    }

    func testAWriteThatComesInBetweenIsNotLost() throws {
        let held = try hold()
        let renamed = rename { _ = WSUDarwin.write(held, "de", 2) }
        XCTAssertEqual(renamed.result, 0)
        XCTAssertEqual(writeAll(held, "f"), 1)
        XCTAssertEqual(contents("moved/held"), "abcdef")
        XCTAssertEqual(close(held), 0)
    }

    func testALockLetGoOfInBetweenIsFree() throws {
        let held = try hold()
        XCTAssertEqual(flock(held, LOCK_EX | LOCK_NB), 0)
        XCTAssertEqual(rename { _ = WSUDarwin.flock(held, LOCK_UN) }.result, 0)
        XCTAssertTrue(canLock("moved/held"), "nobody holds the lock, and nobody can have it")
        XCTAssertEqual(close(held), 0)
    }

    func testADescriptorClosedInBetweenTakesNothingFromItsDuplicate() throws {
        let held = try hold()
        XCTAssertEqual(flock(held, LOCK_EX | LOCK_NB), 0)
        let twin = fcntl(held, F_DUPFD_CLOEXEC, 0)
        XCTAssertGreaterThanOrEqual(twin, 0)
        let renamed = rename { _ = WSUDarwin.close(held) }
        XCTAssertEqual(renamed.result, 0)
        XCTAssertEqual(renamed.moves, 1, "the duplicate was left behind")
        XCTAssertFalse(canLock("moved/held"))
        XCTAssertEqual(writeAll(twin, "de"), 2)
        XCTAssertEqual(contents("moved/held"), "abcde")
        XCTAssertEqual(close(twin), 0)
    }

    /// A handle on the same opening that is no descriptor, as a child process
    /// has, holds the folder, and shares the position with the descriptor still.
    func testAnOpeningSharedWithSomebodyElseIsLeftAlone() throws {
        let held = try hold(), process = GetCurrentProcess()
        var theirs: HANDLE?
        XCTAssertTrue(DuplicateHandle(process, try XCTUnwrap(_wsuHandle(forDescriptor: held)).handle, process, &theirs, 0, false, DWORD(DUPLICATE_SAME_ACCESS)))
        assertFails(rename {}.result, EACCES)
        var written: DWORD = 0
        XCTAssertTrue(WriteFile(theirs, "de", 2, &written, nil))
        XCTAssertEqual(writeAll(held, "f"), 1)
        XCTAssertEqual(contents("folder/held"), "abcdef")
        CloseHandle(theirs)
        XCTAssertEqual(rename {}.result, 0)
        XCTAssertEqual(close(held), 0)
    }

    func testNothingIsLeftBesideTheFolderOfAReadOnlyFile() throws {
        try FileManager.default.createDirectory(atPath: path("folder"), withIntermediateDirectories: false)
        try make("folder/held", containing: "abc")
        XCTAssertEqual(chmod(path("folder/held"), 0o444), 0, "errno \(errno)")
        let attributes = path("folder/held").withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        XCTAssertNotEqual(attributes & DWORD(FILE_ATTRIBUTE_READONLY), 0)
        let held = open(path("folder/held"), O_RDONLY)
        XCTAssertGreaterThanOrEqual(held, 0, "errno \(errno)")
        XCTAssertEqual(WSUDarwin.rename(path("folder"), path("moved")), 0, "errno \(errno)")
        XCTAssertEqual(listing(), ["moved"])
        XCTAssertEqual(readAll(held), "abc")
        XCTAssertEqual(close(held), 0)
        XCTAssertEqual(chmod(path("moved/held"), 0o644), 0)
    }

    /// A name somebody keeps from being removed is one, and goes the next time.
    func testANameThatCannotBeRemovedIsNotMadeAgain() throws {
        let held = try hold(), theirs = Mutex<UInt>(0), from = path("folder"), to = path("moved")
        let result = HeldFilesSeam.$linked.withValue({ link in
            theirs.withLock { handle in
                guard handle == 0 else { return }
                let opened = link.withCString(encodedAs: UTF16.self) {
                    CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(OPEN_EXISTING), 0, nil)
                }
                handle = UInt(bitPattern: opened)
            }
        }) { WSUDarwin.rename(from, to) == 0 ? 0 : errno }
        XCTAssertEqual(result, EACCES)
        XCTAssertEqual(listing().filter { $0.hasPrefix(".wsu-held-") }.count, 1, "\(listing())")
        CloseHandle(HANDLE(bitPattern: theirs.withLock { $0 }))
        XCTAssertEqual(WSUDarwin.rename(from, to), 0, "errno \(errno)")
        XCTAssertEqual(listing(), ["moved"])
        XCTAssertEqual(writeAll(held, "de"), 2)
        XCTAssertEqual(contents("moved/held"), "abcde")
        XCTAssertEqual(close(held), 0)
    }
}
