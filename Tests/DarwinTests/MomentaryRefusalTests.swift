import Dispatch
import Foundation
import WinSDK
@testable import WSUDarwin
import XCTest

/// A rename or a removal that Windows refuses for a moment: Docs/mac-file-semantics.md,
/// "Refused for a moment".
///
/// Every handle in the way is the test's own, opened as the search indexer
/// and virus scanners open what they look at (sharing reading and writing,
/// not deletion), and closed from another thread after a delay.
final class MomentaryRefusalTests: DarwinTestCase {
    private var releases: [DispatchGroup] = []

    override func tearDownWithError() throws {
        for release in releases { release.wait() }
        try super.tearDownWithError()
    }

    /// Opens an entry of the test's folder, sharing `sharing`, and closes it
    /// after `seconds` on another thread.
    private func hold(_ name: String, sharing: Int32 = FILE_SHARE_READ | FILE_SHARE_WRITE, for seconds: Double) throws {
        let handle = path(name).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(sharing), nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw XCTSkip("could not hold \(name): \(GetLastError())") }
        let release = DispatchGroup()
        release.enter()
        let bits = UInt(bitPattern: handle)
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            CloseHandle(UnsafeMutableRawPointer(bitPattern: bits))
            release.leave()
        }
        releases.append(release)
    }

    /// Seconds `body` took.
    private func time(_ body: () -> Void) -> Double {
        let start = Date()
        body()
        return Date().timeIntervalSince(start)
    }

    // MARK: Held for a moment

    func testAFileHeldForAMomentIsRemovedOnceReleased() throws {
        try make("held.txt", containing: "x")
        try hold("held.txt", for: 0.3)
        let seconds = time { XCTAssertEqual(unlink(path("held.txt")), 0, "errno \(errno)") }
        XCTAssertFalse(exists("held.txt"))
        XCTAssertGreaterThan(seconds, 0.2, "the file was held, so the first try must have been refused")
        XCTAssertLessThan(seconds, 2.0)
    }

    func testAFileHeldForAMomentIsRenamedOnceReleased() throws {
        try make("held.txt", containing: "x")
        try hold("held.txt", for: 0.3)
        XCTAssertEqual(rename(path("held.txt"), path("moved.txt")), 0, "errno \(errno)")
        XCTAssertEqual(contents("moved.txt"), "x")
        XCTAssertFalse(exists("held.txt"))
    }

    /// A folder cannot be renamed while anything inside it is open, however
    /// it was opened: this is what the indexer does to a folder just unpacked.
    func testAFolderWithAFileHeldInsideIsRenamedOnceReleased() throws {
        try FileManager.default.createDirectory(atPath: path("folder"), withIntermediateDirectories: false)
        try make("folder/inner.txt", containing: "x")
        try hold("folder/inner.txt", sharing: FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, for: 0.3)
        let seconds = time { XCTAssertEqual(rename(path("folder"), path("renamed")), 0, "errno \(errno)") }
        XCTAssertEqual(contents("renamed/inner.txt"), "x")
        XCTAssertGreaterThan(seconds, 0.2)
    }

    /// A folder that is a process's working directory is held so, until the process ends.
    func testAFolderHeldIsRemovedOnceReleased() throws {
        try FileManager.default.createDirectory(atPath: path("empty"), withIntermediateDirectories: false)
        try hold("empty", for: 0.3)
        XCTAssertEqual(rmdir(path("empty")), 0, "errno \(errno)")
        XCTAssertFalse(exists("empty"))
    }

    func testThroughADescriptorAlike() throws {
        try make("held.txt", containing: "x")
        try make("other.txt", containing: "y")
        try hold("held.txt", for: 0.3)
        let directory = open(path(""), O_RDONLY | O_DIRECTORY)
        XCTAssertEqual(renameat(directory, "held.txt", directory, "moved.txt"), 0, "errno \(errno)")
        try hold("other.txt", for: 0.3)
        XCTAssertEqual(unlinkat(directory, "other.txt", 0), 0, "errno \(errno)")
        XCTAssertEqual(close(directory), 0)
        XCTAssertEqual(contents("moved.txt"), "x")
        XCTAssertFalse(exists("other.txt"))
    }

    /// A refusal that lasts is reported, after about two seconds.
    func testARefusalThatLastsIsReportedAfterAboutTwoSeconds() throws {
        try make("held.txt", containing: "x")
        try hold("held.txt", for: 4)
        var reason: Int32 = 0
        let seconds = time {
            XCTAssertEqual(unlink(path("held.txt")), -1)
            reason = errno
        }
        XCTAssertEqual(reason, EACCES)
        XCTAssertGreaterThan(seconds, 1.5)
        XCTAssertLessThan(seconds, 3.0)
        XCTAssertTrue(exists("held.txt"))
    }

    // MARK: Refused for good

    /// Adds to an entry's own access control list an entry that denies
    /// everyone `rights`, ahead of what it inherits.
    private func deny(_ name: String, _ rights: DWORD) throws {
        var everyone = [UInt8](repeating: 0, count: 68)
        var size = DWORD(everyone.count)
        XCTAssertTrue(CreateWellKnownSid(WinWorldSid, nil, &everyone, &size))
        var descriptor = SECURITY_DESCRIPTOR()
        XCTAssertTrue(InitializeSecurityDescriptor(&descriptor, DWORD(SECURITY_DESCRIPTOR_REVISION)))
        var storage = [UInt8](repeating: 0, count: 512)
        try storage.withUnsafeMutableBytes { raw in
            let list = raw.baseAddress!.assumingMemoryBound(to: ACL.self)
            XCTAssertTrue(InitializeAcl(list, DWORD(raw.count), DWORD(ACL_REVISION)))
            XCTAssertTrue(AddAccessDeniedAce(list, DWORD(ACL_REVISION), rights, &everyone))
            XCTAssertTrue(AddAccessAllowedAce(list, DWORD(ACL_REVISION), 0x001F_01FF, &everyone))
            XCTAssertTrue(SetSecurityDescriptorDacl(&descriptor, true, list, false))
            let set = path(name).withCString(encodedAs: UTF16.self) {
                SetFileSecurityW($0, DWORD(DACL_SECURITY_INFORMATION), &descriptor)
            }
            guard set else { throw XCTSkip("could not set the list of \(name): \(GetLastError())") }
        }
    }

    /// Takes the denying entry away again, so that the test's folder can be removed.
    private func allowAgain(_ name: String) {
        var everyone = [UInt8](repeating: 0, count: 68)
        var size = DWORD(everyone.count)
        CreateWellKnownSid(WinWorldSid, nil, &everyone, &size)
        var descriptor = SECURITY_DESCRIPTOR()
        InitializeSecurityDescriptor(&descriptor, DWORD(SECURITY_DESCRIPTOR_REVISION))
        var storage = [UInt8](repeating: 0, count: 256)
        storage.withUnsafeMutableBytes { raw in
            let list = raw.baseAddress!.assumingMemoryBound(to: ACL.self)
            InitializeAcl(list, DWORD(raw.count), DWORD(ACL_REVISION))
            AddAccessAllowedAce(list, DWORD(ACL_REVISION), 0x001F_01FF, &everyone)
            SetSecurityDescriptorDacl(&descriptor, true, list, false)
            _ = path(name).withCString(encodedAs: UTF16.self) {
                SetFileSecurityW($0, DWORD(DACL_SECURITY_INFORMATION), &descriptor)
            }
        }
    }

    /// A file the access control lists refuse to delete, in a folder that
    /// refuses deleting its children: the refusal is reported at once, and
    /// costs next to nothing more than it did.
    func testARefusalTheAccessListsExplainIsReportedAtOnce() throws {
        try FileManager.default.createDirectory(atPath: path("denied"), withIntermediateDirectories: false)
        try make("denied/file.txt", containing: "x")
        try deny("denied/file.txt", DWORD(DELETE))
        try deny("denied", DWORD(FILE_DELETE_CHILD))
        defer {
            allowAgain("denied")
            allowAgain("denied/file.txt")
        }

        var reason: Int32 = 0
        var seconds = time {
            XCTAssertEqual(unlink(path("denied/file.txt")), -1)
            reason = errno
        }
        XCTAssertEqual(reason, EACCES)
        XCTAssertLessThan(seconds, 0.2)
        seconds = time {
            XCTAssertEqual(rename(path("denied/file.txt"), path("denied/renamed.txt")), -1)
            reason = errno
        }
        XCTAssertEqual(reason, EACCES)
        XCTAssertLessThan(seconds, 0.2)

        // What a refusal costs, against what the same refusal cost before
        // (the parent opened, the item opened for deletion and refused).
        let count = 200
        let after = time { for _ in 0..<count { _ = unlink(path("denied/file.txt")) } } / Double(count)
        let before = time {
            for _ in 0..<count {
                guard let location = path("denied/file.txt").withCString({ Location(directory: AT_FDCWD, path: $0) }) else { continue }
                if case .success(let opened) = Native.open(
                    relativeTo: location.directory, name: location.name, access: DWORD(DELETE), disposition: FILE_OPEN,
                    options: Native.synchronous | FILE_OPEN_REPARSE_POINT)
                {
                    CloseHandle(opened.handle)
                }
                location.close()
            }
        } / Double(count)
        print("a refusal by the access lists: unlink \(Int(after * 1_000_000)) µs a call; the same calls without retrying \(Int(before * 1_000_000)) µs")
        XCTAssertLessThan(after, before * 3 + 0.000_2)
    }

    /// A rename into a folder that refuses adding to it, and a file renamed
    /// over a folder, are refused at once.
    func testARenameTheDestinationRefusesIsReportedAtOnce() throws {
        try FileManager.default.createDirectory(atPath: path("closed"), withIntermediateDirectories: false)
        try FileManager.default.createDirectory(atPath: path("empty"), withIntermediateDirectories: false)
        try make("file.txt", containing: "x")
        try deny("closed", DWORD(FILE_ADD_FILE))
        defer { allowAgain("closed") }

        var seconds = time { XCTAssertEqual(rename(path("file.txt"), path("closed/file.txt")), -1) }
        XCTAssertEqual(errno, EACCES)
        XCTAssertLessThan(seconds, 0.2)
        seconds = time { XCTAssertEqual(rename(path("file.txt"), path("empty")), -1) }
        XCTAssertLessThan(seconds, 0.2)
        XCTAssertTrue(exists("file.txt"))
    }

    func testAFolderNotEmptyIsReportedAtOnce() throws {
        try FileManager.default.createDirectory(atPath: path("full"), withIntermediateDirectories: false)
        try make("full/file.txt")
        let seconds = time { XCTAssertEqual(rmdir(path("full")), -1) }
        XCTAssertEqual(errno, ENOTEMPTY)
        XCTAssertLessThan(seconds, 0.2)
        assertFails(rmdir(path("full/file.txt")), ENOTDIR)
        assertFails(unlink(path("full")), EPERM)
    }
}
