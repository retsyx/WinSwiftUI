import Foundation
import WinSDK
@testable import WSUDarwin
import XCTest

/// Extended attributes as alternate data streams: Docs/mac-file-semantics.md,
/// "Extended attributes". Every call, its flags, its errors and its size
/// semantics as Darwin documents them in getxattr(2), setxattr(2),
/// removexattr(2) and listxattr(2).
final class ExtendedAttributeTests: DarwinTestCase {
    // The C runtime has these three too; the tests name the shim's.
    private let ERANGE = WSUDarwin.ERANGE, E2BIG = WSUDarwin.E2BIG, ENAMETOOLONG = WSUDarwin.ENAMETOOLONG

    private func set(_ target: String, _ name: String, _ value: [UInt8], position: UInt32 = 0, options: Int32 = 0) -> Int32 {
        value.withUnsafeBytes { setxattr(path(target), name, $0.baseAddress, $0.count, position, options) }
    }

    private func get(_ target: String, _ name: String, size: Int = 1024, position: UInt32 = 0, options: Int32 = 0) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: size)
        let count = buffer.withUnsafeMutableBytes { getxattr(path(target), name, $0.baseAddress, $0.count, position, options) }
        return count < 0 ? nil : Array(buffer[..<count])
    }

    private func list(_ target: String, options: Int32 = 0) -> [String]? {
        let size = listxattr(path(target), nil, 0, options)
        guard size >= 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: max(size, 1))
        let count = listxattr(path(target), &buffer, buffer.count, options)
        guard count >= 0 else { return nil }
        return buffer[..<count].split(separator: 0, omittingEmptySubsequences: false).dropLast().map {
            String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    func testDebugListing() throws {
        try make("file")
        XCTAssertEqual(set("file", "attr", [1]), 0)
        let size = listxattr(path("file"), nil, 0, 0)
        print("DEBUG size \(size) errno \(errno)")
        let handle = path("file").withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(FILE_READ_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                        DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }!
        defer { CloseHandle(handle) }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 8)
        defer { buffer.deallocate() }
        let ok = GetFileInformationByHandleEx(handle, FileStreamInfo, buffer, 4096)
        print("DEBUG ok \(ok) error \(GetLastError()) first next \(buffer.load(as: FILE_STREAM_INFO.self).NextEntryOffset)")
        print("DEBUG name \(attributeName(forStream: "attr") ?? "nil")")
    }

    func testAValueIsSetReadAndSizedAsDarwinDocuments() throws {
        try make("file", containing: "contents")
        let info: [UInt8] = Array(repeating: 0, count: 8) + [0x04, 0x10] + Array(repeating: 0, count: 22)
        XCTAssertEqual(set("file", "com.apple.FinderInfo", info), 0, "errno \(errno)")
        XCTAssertEqual(get("file", "com.apple.FinderInfo"), info)
        // A nil buffer asks for the size.
        XCTAssertEqual(getxattr(path("file"), "com.apple.FinderInfo", nil, 0, 0, 0), 32)
        // A buffer too small for the value is ERANGE, and nothing is read.
        var small = [UInt8](repeating: 0xEE, count: 31)
        assertFails(small.withUnsafeMutableBytes { getxattr(path("file"), "com.apple.FinderInfo", $0.baseAddress, $0.count, 0, 0) }, ERANGE)
        // A value replaces the previous one whole, shorter or longer.
        XCTAssertEqual(set("file", "com.apple.FinderInfo", [1, 2, 3]), 0)
        XCTAssertEqual(get("file", "com.apple.FinderInfo"), [1, 2, 3])
        // An empty value is a value.
        XCTAssertEqual(set("file", "empty", []), 0)
        XCTAssertEqual(get("file", "empty"), [])
        XCTAssertEqual(getxattr(path("file"), "empty", nil, 0, 0, 0), 0)
        // The file's own contents are untouched.
        XCTAssertEqual(contents("file"), "contents")
        _ = small
    }

    func testAMissingAttributeIsENOATTR() throws {
        try make("file")
        assertFails(getxattr(path("file"), "com.apple.FinderInfo", nil, 0, 0, 0), ENOATTR)
        assertFails(removexattr(path("file"), "com.apple.FinderInfo", 0), ENOATTR)
        XCTAssertEqual(list("file"), [])
        XCTAssertEqual(listxattr(path("file"), nil, 0, 0), 0)
        // A missing file is not a missing attribute.
        assertFails(getxattr(path("absent"), "name", nil, 0, 0, 0), ENOENT)
        assertFails(setxattr(path("absent"), "name", nil, 0, 0, 0), ENOENT)
    }

    func testCreateAndReplace() throws {
        try make("file")
        assertFails(set("file", "a", [1], options: XATTR_REPLACE), ENOATTR)
        XCTAssertEqual(set("file", "a", [1], options: XATTR_CREATE), 0)
        assertFails(set("file", "a", [2], options: XATTR_CREATE), EEXIST)
        XCTAssertEqual(get("file", "a"), [1])
        XCTAssertEqual(set("file", "a", [3, 3], options: XATTR_REPLACE), 0)
        XCTAssertEqual(get("file", "a"), [3, 3])
        assertFails(set("file", "a", [4], options: XATTR_CREATE | XATTR_REPLACE), EINVAL)
        XCTAssertEqual(get("file", "a"), [3, 3])
    }

    func testRemovingAndListing() throws {
        try make("file")
        for name in ["first", "com.apple.metadata:kMDItemWhereFroms", "with/slash", "50%", "é"] {
            XCTAssertEqual(set("file", name, Array(name.utf8)), 0, name)
        }
        XCTAssertEqual(Set(list("file") ?? []), ["first", "com.apple.metadata:kMDItemWhereFroms", "with/slash", "50%", "é"])
        XCTAssertEqual(get("file", "com.apple.metadata:kMDItemWhereFroms"), Array("com.apple.metadata:kMDItemWhereFroms".utf8))
        // The size of the list, and a buffer one byte too small.
        let needed = listxattr(path("file"), nil, 0, 0)
        XCTAssertEqual(needed, ["first", "com.apple.metadata:kMDItemWhereFroms", "with/slash", "50%", "é"].reduce(0) { $0 + $1.utf8.count + 1 })
        var buffer = [CChar](repeating: 0, count: needed - 1)
        assertFails(listxattr(path("file"), &buffer, buffer.count, 0), ERANGE)

        XCTAssertEqual(removexattr(path("file"), "with/slash", 0), 0)
        XCTAssertEqual(removexattr(path("file"), "50%", 0), 0)
        XCTAssertEqual(Set(list("file") ?? []), ["first", "com.apple.metadata:kMDItemWhereFroms", "é"])
        assertFails(getxattr(path("file"), "50%", nil, 0, 0, 0), ENOATTR)
    }

    func testDirectoriesHaveAttributes() throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("folder"), withIntermediateDirectories: false)
        XCTAssertEqual(list("folder"), [])
        XCTAssertEqual(set("folder", "com.apple.FinderInfo", Array(repeating: 7, count: 32)), 0, "errno \(errno)")
        XCTAssertEqual(get("folder", "com.apple.FinderInfo"), Array(repeating: 7, count: 32))
        XCTAssertEqual(list("folder"), ["com.apple.FinderInfo"])
        XCTAssertEqual(removexattr(path("folder"), "com.apple.FinderInfo", 0), 0)
        XCTAssertEqual(list("folder"), [])
        // The folder is still a folder with nothing in it.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: path("folder")), [])
    }

    func testTheDescriptorForms() throws {
        try make("file")
        let descriptor = open(path("file"), O_RDONLY)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { close(descriptor) }
        let value: [UInt8] = [9, 8, 7]
        XCTAssertEqual(value.withUnsafeBytes { fsetxattr(descriptor, "through", $0.baseAddress, $0.count, 0, 0) }, 0, "errno \(errno)")
        XCTAssertEqual(get("file", "through"), value)
        var buffer = [UInt8](repeating: 0, count: 8)
        XCTAssertEqual(buffer.withUnsafeMutableBytes { fgetxattr(descriptor, "through", $0.baseAddress, $0.count, 0, 0) }, 3)
        XCTAssertEqual(Array(buffer[..<3]), value)
        var names = [CChar](repeating: 0, count: 64)
        XCTAssertEqual(flistxattr(descriptor, &names, names.count, 0), "through".utf8.count + 1)
        XCTAssertEqual(fremovexattr(descriptor, "through", 0), 0)
        assertFails(fgetxattr(descriptor, "through", nil, 0, 0, 0), ENOATTR)
        // Not following a link means nothing for a descriptor, and Darwin refuses it.
        assertFails(fgetxattr(descriptor, "through", nil, 0, 0, XATTR_NOFOLLOW), EINVAL)
        // A descriptor that is not open.
        assertFails(fgetxattr(9_999, "through", nil, 0, 0, 0), EBADF)
        // A directory descriptor.
        let directory = open(path(""), O_RDONLY | O_DIRECTORY)
        XCTAssertGreaterThanOrEqual(directory, 0)
        defer { close(directory) }
        XCTAssertEqual(value.withUnsafeBytes { fsetxattr(directory, "on-folder", $0.baseAddress, $0.count, 0, 0) }, 0, "errno \(errno)")
        XCTAssertEqual(fgetxattr(directory, "on-folder", nil, 0, 0, 0), 3)
        // A pipe has none.
        var ends: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&ends), 0)
        defer { close(ends[0]); close(ends[1]) }
        assertFails(fgetxattr(ends[0], "name", nil, 0, 0, 0), ENOTSUP)
    }

    func testNamesAndOptionsAreChecked() throws {
        try make("file")
        assertFails(set("file", "", [1]), EINVAL)
        assertFails(set("file", String(repeating: "n", count: Int(XATTR_MAXNAMELEN) + 1), [1]), ENAMETOOLONG)
        XCTAssertEqual(set("file", String(repeating: "n", count: Int(XATTR_MAXNAMELEN)), [1]), 0)
        // Escaped, a name of `:` alone would pass what a stream name may be.
        assertFails(set("file", String(repeating: ":", count: 100), [1]), ENAMETOOLONG)
        // Not UTF-8.
        let invalid: [CChar] = [CChar(bitPattern: 0xFF), CChar(bitPattern: 0xFE), 0]
        assertFails(invalid.withUnsafeBufferPointer { setxattr(path("file"), $0.baseAddress, nil, 0, 0, 0) }, EINVAL)
        // Options a call does not take.
        assertFails(getxattr(path("file"), "name", nil, 0, 0, XATTR_CREATE), EINVAL)
        assertFails(set("file", "name", [1], options: 0x100), EINVAL)
        assertFails(removexattr(path("file"), "name", XATTR_REPLACE), EINVAL)
        assertFails(listxattr(path("file"), nil, 0, XATTR_CREATE), EINVAL)
        // A position belongs to the resource fork alone.
        assertFails(set("file", "name", [1], position: 4), EINVAL)
        assertFails(getxattr(path("file"), "name", nil, 0, 4, 0), EINVAL)
        // A value larger than Darwin allows.
        assertFails(setxattr(path("file"), "name", UnsafeRawPointer(bitPattern: 1), 64 * 1024 * 1024 + 1, 0, 0), E2BIG)
    }

    func testTheResourceForkTakesAPosition() throws {
        try make("file")
        XCTAssertEqual(set("file", XATTR_RESOURCEFORK_NAME, [1, 2, 3, 4]), 0)
        XCTAssertEqual(set("file", XATTR_RESOURCEFORK_NAME, [9, 9], position: 2), 0)
        XCTAssertEqual(get("file", XATTR_RESOURCEFORK_NAME), [1, 2, 9, 9])
        XCTAssertEqual(get("file", XATTR_RESOURCEFORK_NAME, position: 1), [2, 9, 9])
        XCTAssertEqual(get("file", XATTR_RESOURCEFORK_NAME, size: 2, position: 1), [2, 9])
        XCTAssertEqual(set("file", XATTR_RESOURCEFORK_NAME, [5], position: 6), 0)
        XCTAssertEqual(get("file", XATTR_RESOURCEFORK_NAME), [1, 2, 9, 9, 0, 0, 5])
    }

    func testNamesDifferingInCaseAreOneAttribute() throws {
        try make("file")
        XCTAssertEqual(set("file", "Name", [1]), 0)
        XCTAssertEqual(get("file", "name"), [1])
        XCTAssertEqual(set("file", "NAME", [2]), 0)
        XCTAssertEqual(list("file"), ["Name"])
        XCTAssertEqual(get("file", "Name"), [2])
    }

    func testTheModificationTimeStaysAndTheChangeTimeMoves() throws {
        try make("file", containing: "contents")
        let before = status("file")
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(set("file", "a", [1, 2, 3]), 0)
        XCTAssertEqual(set("file", "a", [4], options: XATTR_REPLACE), 0)
        let after = status("file")
        XCTAssertEqual(after.st_mtimespec, before.st_mtimespec, "setting an attribute leaves the modification time")
        XCTAssertNotEqual(after.st_ctimespec, before.st_ctimespec, "and changes the status change time")
    }

    func testAStreamWrittenByAnotherProgramIsAnAttribute() throws {
        try make("file")
        // As Windows marks a download, and as a program that names a stream with escapes would.
        try Data("[ZoneTransfer]".utf8).write(to: URL(fileURLWithPath: path("file") + ":Zone.Identifier"))
        try Data("x".utf8).write(to: URL(fileURLWithPath: path("file") + ":a%3Ab"))
        try Data("y".utf8).write(to: URL(fileURLWithPath: path("file") + ":100%"))
        XCTAssertEqual(Set(list("file") ?? []), ["Zone.Identifier", "a:b", "100%"])
        XCTAssertEqual(get("file", "Zone.Identifier"), Array("[ZoneTransfer]".utf8))
        XCTAssertEqual(get("file", "a:b"), Array("x".utf8))
        XCTAssertEqual(streamName(forAttribute: "100%"), "100%25")
        XCTAssertEqual(attributeName(forStream: "100%"), "100%")
    }

    func testNotFollowingALink() throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("target"), withIntermediateDirectories: false)
        try makeJunction("link", to: "target")
        XCTAssertEqual(set("link", "through", [1]), 0, "errno \(errno)")
        XCTAssertEqual(set("link", "own", [2], options: XATTR_NOFOLLOW), 0, "errno \(errno)")
        XCTAssertEqual(list("target"), ["through"])
        XCTAssertEqual(list("link", options: XATTR_NOFOLLOW), ["own"])
        XCTAssertEqual(get("link", "through"), [1])
        assertFails(getxattr(path("link"), "through", nil, 0, 0, XATTR_NOFOLLOW), ENOATTR)
        XCTAssertEqual(removexattr(path("link"), "own", XATTR_NOFOLLOW), 0)
        XCTAssertEqual(list("link", options: XATTR_NOFOLLOW), [])
    }

    func testARemovedFilesAttributesGoWithIt() throws {
        try make("file")
        XCTAssertEqual(set("file", "a", [1]), 0)
        try FileManager.default.removeItem(atPath: path("file"))
        try make("file")
        XCTAssertEqual(list("file"), [])
        // A rename keeps them.
        XCTAssertEqual(set("file", "a", [1]), 0)
        XCTAssertEqual(rename(path("file"), path("renamed")), 0)
        XCTAssertEqual(get("renamed", "a"), [1])
    }

    /// Makes a junction, which needs no privilege.
    private func makeJunction(_ name: String, to target: String) throws {
        let link = path(name), destination = #"\??\"# + path(target)
        try FileManager.default.createDirectory(atPath: link, withIntermediateDirectories: false)
        let handle = link.withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING),
                DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw XCTSkip("could not open \(link): \(GetLastError())") }
        defer { CloseHandle(handle) }
        let substitute = Array(destination.utf16), printed = Array(path(target).utf16)
        var names: [UInt16] = substitute + [0] + printed + [0]
        var buffer = [UInt8](repeating: 0, count: 16 + names.count * 2)
        buffer.withUnsafeMutableBytes { bytes in
            bytes.storeBytes(of: UInt32(0xA000_0003), toByteOffset: 0, as: UInt32.self)
            bytes.storeBytes(of: UInt16(8 + names.count * 2), toByteOffset: 4, as: UInt16.self)
            bytes.storeBytes(of: UInt16(0), toByteOffset: 8, as: UInt16.self)
            bytes.storeBytes(of: UInt16(substitute.count * 2), toByteOffset: 10, as: UInt16.self)
            bytes.storeBytes(of: UInt16(substitute.count * 2 + 2), toByteOffset: 12, as: UInt16.self)
            bytes.storeBytes(of: UInt16(printed.count * 2), toByteOffset: 14, as: UInt16.self)
            names.withUnsafeMutableBytes { bytes.baseAddress!.advanced(by: 16).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        }
        var returned: DWORD = 0
        guard DeviceIoControl(handle, 0x0009_00A4, &buffer, DWORD(buffer.count), nil, 0, &returned, nil) else {
            throw XCTSkip("this volume refused a junction: error \(GetLastError())")
        }
    }
}
