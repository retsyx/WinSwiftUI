import Foundation
import WinSDK
import WSUDarwin
import XCTest

/// Walking a file hierarchy with `fts_open` and `fts_read`.
final class FileTreeTests: DarwinTestCase {
    /// One step of a walk: what the entry is, its path below the test's folder, and its level.
    private struct Step: Equatable, CustomStringConvertible {
        var info: Int32
        var path: String
        var level: Int
        var description: String { "(\(info), \(path), \(level))" }
    }

    /// Walks `root`, a name in the test's folder, calling `visit` on every entry.
    private func walk(_ root: String, _ visit: (UnsafeMutablePointer<FTSENT>, UnsafeMutablePointer<FTS>) -> Void = { _, _ in }) -> [Step] {
        var steps: [Step] = []
        let start = path(root)
        guard let text = _strdup(start) else { return steps }
        defer { free(text) }
        var paths: [UnsafeMutablePointer<CChar>?] = [text, nil]
        guard let tree = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else {
            XCTFail("fts_open failed: errno \(errno)")
            return steps
        }
        while let entry = fts_read(tree) {
            let full = String(cString: entry.pointee.fts_path)
            XCTAssertEqual(String(cString: entry.pointee.fts_accpath), full)
            XCTAssertTrue(full.hasPrefix(start), full)
            let name = withUnsafePointer(to: &entry.pointee.fts_name) { String(cString: $0) }
            XCTAssertEqual(name, URL(fileURLWithPath: full).lastPathComponent)
            XCTAssertEqual(Int(entry.pointee.fts_namelen), name.utf8.count)
            XCTAssertEqual(Int(entry.pointee.fts_pathlen), full.utf8.count)
            steps.append(Step(info: Int32(entry.pointee.fts_info), path: String(full.dropFirst(start.count)), level: Int(entry.pointee.fts_level)))
            visit(entry, tree)
        }
        XCTAssertEqual(errno, 0)
        XCTAssertEqual(fts_close(tree), 0)
        return steps
    }

    private func makeFolder(_ name: String) throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
    }

    func testAFolderIsVisitedBeforeAndAfterWhatIsInIt() throws {
        try makeFolder("root/sub/deep")
        try makeFolder("root/empty")
        try make("root/a.txt", containing: "a")
        try make("root/sub/b.txt", containing: "bb")
        let steps = walk("root")
        // The order within a folder is the file system's: by name here.
        XCTAssertEqual(steps, [
            Step(info: FTS_D, path: "", level: 0), Step(info: FTS_F, path: "/a.txt", level: 1),
            Step(info: FTS_D, path: "/empty", level: 1), Step(info: FTS_DP, path: "/empty", level: 1),
            Step(info: FTS_D, path: "/sub", level: 1), Step(info: FTS_F, path: "/sub/b.txt", level: 2),
            Step(info: FTS_D, path: "/sub/deep", level: 2), Step(info: FTS_DP, path: "/sub/deep", level: 2),
            Step(info: FTS_DP, path: "/sub", level: 1), Step(info: FTS_DP, path: "", level: 0),
        ])
    }

    func testEachEntryCarriesWhatLstatSaysAndItsParent() throws {
        try makeFolder("root/sub")
        try make("root/sub/file.txt", containing: "12345")
        var sizes: [String: WSUDarwin.off_t] = [:], parents: [String: String] = [:]
        _ = walk("root") { entry, _ in
            let name = withUnsafePointer(to: &entry.pointee.fts_name) { String(cString: $0) }
            if Int32(entry.pointee.fts_info) == FTS_F { sizes[name] = entry.pointee.fts_statp.pointee.st_size }
            XCTAssertEqual(entry.pointee.fts_statp.pointee.st_ino, entry.pointee.fts_ino)
            parents[name] = withUnsafePointer(to: &entry.pointee.fts_parent.pointee.fts_name) { String(cString: $0) }
            XCTAssertEqual(Int(entry.pointee.fts_parent.pointee.fts_level), Int(entry.pointee.fts_level) - 1)
        }
        XCTAssertEqual(sizes, ["file.txt": 5])
        XCTAssertEqual(parents, ["root": "", "sub": "root", "file.txt": "sub"])
    }

    func testALinkIsReportedAsItselfAndNotFollowed() throws {
        try makeFolder("root")
        try makeFolder("elsewhere")
        try make("elsewhere/secret.txt", containing: "s")
        // A junction, which needs no privilege.
        let link = path("root/link"), target = path("elsewhere")
        try FileManager.default.createDirectory(atPath: link, withIntermediateDirectories: false)
        guard Self.makeJunction(link, to: target) else { throw XCTSkip("this volume refused a junction") }
        let steps = walk("root")
        XCTAssertEqual(steps, [Step(info: FTS_D, path: "", level: 0), Step(info: FTS_SL, path: "/link", level: 1), Step(info: FTS_DP, path: "", level: 0)])
        XCTAssertEqual(rmdir(link), -1)
        XCTAssertEqual(unlink(link), 0, "errno \(errno)")
    }

    func testAFolderMadeReadableOnItsFirstVisitIsEntered() throws {
        // What Mac code does before it removes a tree a package install left:
        // a folder its owner may not read is given back to its owner as the
        // walk reaches it, and the walk then goes into it.
        try makeFolder("root/closed/inner")
        try make("root/closed/inner/file.txt", containing: "f")
        XCTAssertEqual(_wsuChangeMode(ofItemAtPath: path("root/closed"), to: 0o300), 0, "errno \(errno)")
        defer { _ = _wsuChangeMode(ofItemAtPath: path("root/closed"), to: 0o700) }

        // Left as it is, it is reported as one that cannot be read, and not entered.
        let refused = walk("root")
        XCTAssertEqual(refused.map(\.info), [FTS_D, FTS_D, FTS_DNR, FTS_DP])
        XCTAssertEqual(refused[2].path, "/closed")

        let steps = walk("root") { entry, _ in
            if Int32(entry.pointee.fts_info) == FTS_D, entry.pointee.fts_statp.pointee.st_mode & S_IRWXU != S_IRWXU {
                XCTAssertEqual(_wsuChangeMode(ofItemAtPath: String(cString: entry.pointee.fts_accpath), to: 0o700), 0)
            }
        }
        XCTAssertEqual(steps.map(\.path), ["", "/closed", "/closed/inner", "/closed/inner/file.txt", "/closed/inner", "/closed", ""])
    }

    func testAFolderTheCallerSkipsIsNotEnteredAndWhatIsMissingIsSaid() throws {
        try makeFolder("root/skipped/inner")
        try makeFolder("root/taken")
        let steps = walk("root") { entry, tree in
            if Int32(entry.pointee.fts_info) == FTS_D, String(cString: entry.pointee.fts_path).hasSuffix("skipped") {
                XCTAssertEqual(fts_set(tree, entry, FTS_SKIP), 0)
            }
        }
        XCTAssertEqual(steps.map(\.path), ["", "/skipped", "/skipped", "/taken", "/taken", ""])

        let missing = walk("absent")
        XCTAssertEqual(missing, [Step(info: FTS_NS, path: "", level: 0)])
        // Neither kind of walk, or both, is an error.
        var paths: [UnsafeMutablePointer<CChar>?] = [nil]
        XCTAssertNil(fts_open(&paths, FTS_NOCHDIR, nil))
        XCTAssertEqual(errno, EINVAL)
    }

    /// Turns an empty folder into a junction to `target`.
    private static func makeJunction(_ link: String, to target: String) -> Bool {
        let handle = link.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return false }
        defer { CloseHandle(handle) }
        let substitute = Array((#"\??\"# + target.replacingOccurrences(of: "/", with: "\\")).utf16)
        let printed = Array(target.replacingOccurrences(of: "/", with: "\\").utf16)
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
        return DeviceIoControl(handle, 0x0009_00A4, &buffer, DWORD(buffer.count), nil, 0, &returned, nil)
    }
}
