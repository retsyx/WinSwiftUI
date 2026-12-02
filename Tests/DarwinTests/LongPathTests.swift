import Foundation
import WinSDK
@testable import WSUDarwin
import XCTest

/// Paths past MAX_PATH: Docs/mac-file-semantics.md, "Long paths".
///
/// The machine this runs on is expected to have `LongPathsEnabled` off, as
/// most have; Win32 then refuses any path of 260 characters or more that is
/// not in the extended-length form. A Mac takes 1024.
final class LongPathTests: DarwinTestCase {
    /// A folder below the test's own whose path is about `length` characters
    /// long, made with Foundation, which reaches past MAX_PATH itself.
    private func deepFolder(_ length: Int) throws -> String {
        var url = folder!
        url.appendPathComponent("\(length)")
        while url.path.count < length - 65 { url.appendPathComponent(String(repeating: "d", count: 40)) }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return Self.fileSystemPath(url)
    }

    private let fileName = String(repeating: "f", count: 60) + ".json"

    func testTheExtendedFormIsWhatWindowsWouldHaveMadeOfThePath() throws {
        XCTAssertEqual(_wsuExtendedPath(#"C:\a\b"#), #"\\?\C:\a\b"#)
        // Separators, `.` and `..`, a trailing dot or space: as Win32 reads them.
        XCTAssertEqual(_wsuExtendedPath("C:/a/./b/../c"), #"\\?\C:\a\c"#)
        XCTAssertEqual(_wsuExtendedPath(#"C:\a\b. "#), #"\\?\C:\a\b"#)
        // A Mac app's form, and the drive alone, which is its root.
        XCTAssertEqual(_wsuExtendedPath("/C:/a/b"), #"\\?\C:\a\b"#)
        XCTAssertEqual(_wsuExtendedPath("/C:"), #"\\?\C:\"#)
        // A share.
        XCTAssertEqual(_wsuExtendedPath(#"\\server\share\x"#), #"\\?\UNC\server\share\x"#)
        XCTAssertEqual(_wsuExtendedPath("//server/share/x/../y"), #"\\?\UNC\server\share\y"#)
        // Already extended, a device, nothing: as they are.
        XCTAssertEqual(_wsuExtendedPath(#"\\?\C:\a\..\b"#), #"\\?\C:\a\..\b"#)
        XCTAssertEqual(_wsuExtendedPath(#"\\.\pipe\x"#), #"\\.\pipe\x"#)
        XCTAssertEqual(_wsuExtendedPath(""), "")
        // A relative path, against the working directory.
        let workingDirectory = FileManager.default.currentDirectoryPath.replacingOccurrences(of: "/", with: "\\")
        let expected = #"\\?\"# + (workingDirectory.hasSuffix("\\") ? workingDirectory : workingDirectory + "\\") + #"x\y"#
        XCTAssertEqual(_wsuExtendedPath("x/y").lowercased(), expected.lowercased())
        // A Mac's /tmp, in the user's temporary folder.
        let temporary = _wsuMacTemporaryFolder().replacingOccurrences(of: "/", with: "\\")
        XCTAssertEqual(_wsuExtendedPath("/tmp/x"), #"\\?\"# + temporary + #"\x"#)
    }

    func testDarwinCallsReachPastMaxPath() throws {
        for length in [300, 1000] {
            let deep = try deepFolder(length)
            let file = deep + "\\" + fileName
            XCTAssertGreaterThanOrEqual(file.count, length - 5)

            // Making, writing, reading.
            var descriptor = open(file, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            XCTAssertGreaterThanOrEqual(descriptor, 0, "open, \(file.count) characters: errno \(errno)")
            XCTAssertEqual(writeAll(descriptor, "hello"), 5)
            XCTAssertEqual(close(descriptor), 0)
            descriptor = open(file, O_RDONLY)
            XCTAssertEqual(readAll(descriptor), "hello")
            XCTAssertEqual(close(descriptor), 0)

            var info = stat()
            XCTAssertEqual(lstat(file, &info), 0, "lstat: errno \(errno)")
            XCTAssertEqual(info.st_size, 5)
            XCTAssertEqual(info.st_mode & 0o777, 0o600)
            XCTAssertEqual(_wsuChangeMode(ofItemAtPath: file, to: 0o644), 0, "chmod: errno \(errno)")

            // In a Mac app's form too.
            let macFile = _wsuMacPath(file)
            XCTAssertEqual(lstat(macFile, &info), 0)
            let resolved = try XCTUnwrap(realpath(macFile, nil), "realpath: errno \(errno)")
            XCTAssertTrue(String(cString: resolved).hasSuffix("/" + fileName))
            XCTAssertTrue(String(cString: resolved).hasPrefix("/"))
            free(resolved)

            // Extended attributes, copying, renaming.
            let value = Array("v".utf8)
            XCTAssertEqual(setxattr(file, "com.example.long", value, value.count, 0, 0), 0, "setxattr: errno \(errno)")
            XCTAssertEqual(getxattr(file, "com.example.long", nil, 0, 0, 0), 1)
            let copy = deep + "\\copy.json"
            XCTAssertEqual(copyfile(file, copy, nil, copyfile_flags_t(COPYFILE_DATA)), 0, "copyfile: errno \(errno)")
            let moved = deep + "\\moved.json"
            XCTAssertEqual(rename(copy, moved), 0, "rename: errno \(errno)")
            XCTAssertEqual(renamex_np(moved, copy, UInt32(RENAME_EXCL)), 0, "renamex_np: errno \(errno)")

            // Through a descriptor on the deep folder.
            let directory = open(deep, O_RDONLY | O_DIRECTORY)
            XCTAssertGreaterThanOrEqual(directory, 0, "open of the folder: errno \(errno)")
            XCTAssertEqual(renameat(directory, "copy.json", directory, "again.json"), 0)
            XCTAssertEqual(mkdirat(directory, "made", 0o700), 0)
            XCTAssertEqual(unlinkat(directory, "made", AT_REMOVEDIR), 0)
            XCTAssertEqual(close(directory), 0)

            // Making and removing by path.
            XCTAssertEqual(mkdirat(AT_FDCWD, deep + "\\sub", 0o700), 0, "mkdirat: errno \(errno)")
            XCTAssertEqual(rmdir(deep + "\\sub"), 0, "rmdir: errno \(errno)")
            XCTAssertEqual(unlink(deep + "\\again.json"), 0, "unlink: errno \(errno)")
            XCTAssertEqual(mkfifo(deep + "\\fifo", 0o600), 0, "mkfifo: errno \(errno)")
            XCTAssertNotNil(_wsuPipeName(forFIFO: deep + "\\fifo"))
            XCTAssertEqual(unlink(deep + "\\fifo"), 0)
            XCTAssertEqual(unlinkat(AT_FDCWD, file, 0), 0, "unlinkat: errno \(errno)")
            XCTAssertNotEqual(lstat(file, &info), 0)
        }
    }

    /// A path past what a Mac takes is still taken, up to what Windows
    /// itself allows (32,767 characters).
    func testAPathLongerThanAMacsIsTaken() throws {
        let deep = try deepFolder(1500)
        let file = deep + "\\" + fileName
        let descriptor = open(file, O_WRONLY | O_CREAT, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        XCTAssertEqual(close(descriptor), 0)
        XCTAssertEqual(unlink(file), 0)
    }
}
