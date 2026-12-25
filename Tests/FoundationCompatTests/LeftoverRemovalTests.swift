@testable import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

/// Removing a folder whatever a program left in it, with the calls a Mac app
/// makes when `FileManager.removeItem` gives up: `lstat`, `lchflags`,
/// `fchmodat`, `rename`, `unlink` and `rmdir` on each item, by its path
/// (Docs/mac-file-semantics.md). LAD removes its build folders so; what the
/// program was is a sandboxed child's doing, which can write and name files
/// in ways no Mac program can.
final class LeftoverRemovalTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("WSULeftovers-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() {
        if let root { Sandbox.removeWithoutFollowing(Probe.windows(root)) }
    }

    /// The path of an item as Windows takes it without rewriting anything: a
    /// name that ends in a dot or a space, or is a device's, is itself.
    private func exact(_ path: String) -> String { "\\\\?\\" + Probe.windows(root) + "\\" + path }

    private func makeFolder(_ path: String, attributes: DWORD = 0) throws {
        let made = exact(path).withCString(encodedAs: UTF16.self) { CreateDirectoryW($0, nil) }
        XCTAssertTrue(made, "\(path): error \(GetLastError())")
        if attributes != 0 { _ = exact(path).withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, attributes) } }
    }

    private func makeFile(_ path: String, attributes: DWORD = DWORD(FILE_ATTRIBUTE_NORMAL), text: String = "x") throws {
        let handle = exact(path).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(CREATE_NEW), attributes, nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return XCTFail("\(path): error \(GetLastError())") }
        var written: DWORD = 0
        let bytes = Array(text.utf8)
        WriteFile(handle, bytes, DWORD(bytes.count), &written, nil)
        CloseHandle(handle)
    }

    /// What a Mac app does to delete `item` whatever is in it: LAD's
    /// `EngineBuildArtifacts.remove`, call for call.
    private func remove(_ item: URL) -> Bool {
        if (try? FileManager.default.removeItem(at: item)) != nil { return true }
        let root = Probe.windows(item)
        func unlock(_ path: String) -> Bool {
            var info = WSUDarwin.stat()
            guard WSUDarwin.lstat(path, &info) == 0 else { return false }
            if info.st_flags != 0 { WSUDarwin.lchflags(path, 0) }
            guard info.st_mode & S_IFMT == S_IFDIR else { return false }
            WSUDarwin.fchmodat(AT_FDCWD, path, 0o700, AT_SYMLINK_NOFOLLOW)
            return true
        }
        guard unlock(root) else { return WSUDarwin.unlink(root) == 0 }
        var folders = [root]
        while let folder = folders.popLast() {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
                let path = folder + "/" + name
                if unlock(path) {
                    let moved = root + "/" + UUID().uuidString
                    if WSUDarwin.rename(path, moved) == 0 { folders.append(moved) }
                } else {
                    WSUDarwin.unlink(path)
                }
            }
            if folder != root { WSUDarwin.rmdir(folder) }
        }
        return WSUDarwin.rmdir(root) == 0
    }

    /// What is still below the test's folder, for a failure's message.
    private func left() -> [String] {
        AccessList.descendants(of: Probe.windows(root)).map { String($0.path.dropFirst(4 + Probe.windows(root).count)) }
    }

    private func assertRemoved(file: StaticString = #filePath, line: UInt = #line) {
        let item = root.appendingPathComponent("item")
        XCTAssertTrue(remove(item), "left: \(left())", file: file, line: line)
        XCTAssertFalse(Sandbox.exists(Probe.windows(item)), "left: \(left())", file: file, line: line)
    }

    func testReadOnlyHiddenAndSystemItems() throws {
        try makeFolder("item")
        try makeFolder("item\\locked")
        try makeFile("item\\locked\\file", attributes: DWORD(FILE_ATTRIBUTE_READONLY))
        _ = exact("item\\locked").withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_READONLY)) }
        try makeFolder("item\\hidden", attributes: DWORD(FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_SYSTEM | FILE_ATTRIBUTE_READONLY))
        try makeFile("item\\hidden-file", attributes: DWORD(FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_SYSTEM | FILE_ATTRIBUTE_READONLY))
        try makeFolder("item\\empty-read-only", attributes: DWORD(FILE_ATTRIBUTE_READONLY))
        assertRemoved()
    }

    func testATreeDeeperThanAPathCanName() throws {
        try makeFolder("item")
        var path = "item"
        for _ in 0..<40 {
            path += "\\" + String(repeating: "d", count: 30)
            try makeFolder(path)
        }
        try makeFile(path + "\\leaf", attributes: DWORD(FILE_ATTRIBUTE_READONLY))
        XCTAssertGreaterThan(exact(path).count, 1200)
        assertRemoved()
    }

    func testNamesWin32DoesNotSpell() throws {
        try makeFolder("item")
        for name in ["ends in a dot.", "ends in a space ", "NUL", "CON.txt", "COM1", "aux", "..."] {
            try makeFile("item\\" + name)
        }
        try makeFolder("item\\folder.")
        try makeFile("item\\folder.\\inside ")
        try makeFolder("item\\PRN")
        assertRemoved()
    }

    func testAStreamAndManyNamesForOneFile() throws {
        try makeFolder("item")
        try makeFile("item\\streams")
        try makeFile("item\\streams:kept", text: String(repeating: "x", count: 4096))
        for number in 0..<40 {
            let made = exact("item\\name-\(number)").withCString(encodedAs: UTF16.self) { link in
                exact("item\\streams").withCString(encodedAs: UTF16.self) { CreateHardLinkW(link, $0, nil) }
            }
            XCTAssertTrue(made, "error \(GetLastError())")
        }
        assertRemoved()
    }
}
