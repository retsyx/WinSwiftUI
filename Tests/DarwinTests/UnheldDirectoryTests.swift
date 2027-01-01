import Dispatch
import Foundation
import WinSDK
@testable import WSUDarwin
import XCTest

/// A directory opened with `O_EVTONLY` is not held open:
/// Docs/darwin-descriptors.md, "A directory opened for its events".
final class UnheldDirectoryTests: DarwinTestCase {
    private func makeFolder(_ name: String) throws {
        try FileManager.default.createDirectory(atPath: path(name), withIntermediateDirectories: true)
    }

    private func openForEvents(_ name: String) -> Int32 {
        let descriptor = open(path(name), O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        return descriptor
    }

    private func status(_ descriptor: Int32, file: StaticString = #filePath, line: UInt = #line) -> stat {
        var information = stat()
        XCTAssertEqual(fstat(descriptor, &information), 0, "errno \(errno)", file: file, line: line)
        return information
    }

    /// Where the item a descriptor names is now.
    private func place(_ descriptor: Int32) -> String? {
        DescriptorTable.shared.find(descriptor).flatMap { reference in
            withExtendedLifetime(reference) { PrivateFolder.finalPath(reference.file.handle) }
        }
    }

    /// The test is about NTFS, which numbers its directories for good.
    private func requireNumbers() throws {
        let descriptor = openForEvents("")
        defer { close(descriptor) }
        guard DescriptorTable.shared.entry(descriptor)?.file.unheld != nil else {
            throw XCTSkip("the temporary folder's volume does not open a directory by its number")
        }
    }

    func testAFolderIsRenamedWithADescriptorOfOneInsideIt() throws {
        try requireNumbers()
        try makeFolder("work/.tools/requests")
        let watched = openForEvents("work/.tools/requests")
        defer { close(watched) }
        let before = status(watched)
        let start = Date()
        XCTAssertEqual(rename(path("work"), path("moved")), 0, "errno \(errno)")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        // The descriptor is the folder's still, and knows where it is.
        let after = status(watched)
        XCTAssertEqual(after.st_ino, before.st_ino)
        XCTAssertEqual(after.st_dev, before.st_dev)
        XCTAssertEqual(after.st_mode, before.st_mode)
        XCTAssertEqual(place(watched)?.lowercased().hasSuffix(#"\moved\.tools\requests"#), true, place(watched) ?? "nowhere")
        // Another folder where it was is not the one it names.
        try makeFolder("work/.tools/requests")
        XCTAssertEqual(status(watched).st_ino, before.st_ino)
    }

    func testAnotherKindOfDescriptorHoldsItsFolderAsBefore() throws {
        try makeFolder("work/inner")
        let reading = open(path("work/inner"), O_RDONLY | O_DIRECTORY)
        defer { close(reading) }
        XCTAssertNil(DescriptorTable.shared.entry(reading)?.file.unheld)
        try make("work/file", containing: "x")
        let file = open(path("work/file"), O_EVTONLY)
        defer { close(file) }
        XCTAssertNil(DescriptorTable.shared.entry(file)?.file.unheld, "a file opened for its events is held")
        XCTAssertEqual(status(file).st_size, 1)
    }

    func testADuplicateAndTheFlagsAreTheEntrys() throws {
        try requireNumbers()
        try makeFolder("work/inner")
        let watched = openForEvents("work/inner")
        let copy = fcntl(watched, F_DUPFD_CLOEXEC, 20)
        defer { close(copy) }
        XCTAssertGreaterThanOrEqual(copy, 20)
        XCTAssertNotNil(DescriptorTable.shared.entry(copy)?.file.unheld)
        XCTAssertEqual(fcntl(watched, F_GETFD), FD_CLOEXEC)
        XCTAssertEqual(fcntl(watched, F_SETFD, 0), 0)
        XCTAssertEqual(fcntl(watched, F_GETFD), 0)
        XCTAssertEqual(fcntl(copy, F_GETFD), FD_CLOEXEC)
        XCTAssertEqual(fcntl(watched, F_GETFL) & O_ACCMODE, O_RDONLY)
        let inode = status(watched).st_ino
        XCTAssertEqual(close(watched), 0)
        XCTAssertEqual(rename(path("work"), path("moved")), 0, "errno \(errno)")
        XCTAssertEqual(status(copy).st_ino, inode)
        var information = stat()
        XCTAssertEqual(fstat(watched, &information), -1)
        XCTAssertEqual(errno, EBADF)
    }

    /// NTFS gives the number of a removed item to another soon. It is another
    /// number then: its sequence number is the next.
    func testARemovedFoldersNumberIsNeverAnothers() throws {
        try requireNumbers()
        try makeFolder("gone")
        let watched = openForEvents("gone")
        defer { close(watched) }
        let before = status(watched)
        XCTAssertEqual(rmdir(path("gone")), 0, "errno \(errno)")
        func record(_ inode: UInt64) -> UInt64 { inode & 0xFFFF_FFFF_FFFF }
        var reused = false
        for index in 0..<2_000 where !reused {
            try makeFolder("gone")
            var fresh = stat()
            XCTAssertEqual(WSUDarwin.lstat(path("gone"), &fresh), 0)
            reused = record(UInt64(fresh.st_ino)) == record(UInt64(before.st_ino))
            // The removed folder's, with no name left, whatever has its place.
            let now = status(watched)
            XCTAssertEqual(now.st_ino, before.st_ino, "after \(index)")
            XCTAssertEqual(now.st_nlink, 0)
            XCTAssertNil(DescriptorTable.shared.find(watched))
            XCTAssertEqual(errno, ENOENT)
            if !reused { XCTAssertEqual(rename(path("gone"), path("kept-\(index)")), 0) }
        }
        print("the removed folder's record was \(reused ? "" : "not ")given to another")
    }

    /// A caller that keeps the handle has one that stays.
    func testAHandleAskedForStays() throws {
        try requireNumbers()
        try makeFolder("work")
        let watched = openForEvents("work")
        let inode = status(watched).st_ino
        let found = try XCTUnwrap(_wsuHandle(forDescriptor: watched))
        XCTAssertTrue(found.isOwned)
        XCTAssertEqual(_wsuHandle(forDescriptor: watched)?.handle, found.handle)
        XCTAssertEqual(FileKind(found.handle)?.isDirectory, true)
        XCTAssertEqual(status(watched).st_ino, inode)
        XCTAssertEqual(close(watched), 0)
    }

    /// On the main thread nothing closes the process's own descriptors while
    /// a rename waits; on another thread the main one may.
    func testARenameOnTheMainThreadDoesNotWaitForADescriptorOfItsOwn() throws {
        XCTAssertTrue(Thread.isMainThread)
        try makeFolder("work/inner")
        let holding = open(path("work/inner"), O_RDONLY | O_DIRECTORY)
        let start = Date()
        XCTAssertEqual(rename(path("work"), path("moved")), -1)
        XCTAssertEqual(errno, EACCES)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1, "it does not wait for two seconds")
        let old = path("work"), new = path("moved"), renamed = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            if rename(old, new) == 0 { renamed.signal() }
        }
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(close(holding), 0)
        XCTAssertEqual(renamed.wait(timeout: .now() + 10), .success)
        XCTAssertTrue(exists("moved/inner"))
    }
}
