@testable import FoundationCompat
import WinSDK
import XCTest

/// What the launcher and the sandbox do to files by their paths, where a
/// plain Win32 path does not reach: past MAX_PATH, and at a name Win32
/// rewrites (one that ends in a dot or a space).
///
/// Everything is made inside a folder of the test's own, by the
/// extended-length form, and removed with it.
final class LauncherLongPathTests: XCTestCase {
    private var root = ""

    override func setUpWithError() throws {
        root = Probe.windows(try Probe.makeFolder("LongLaunch"))
    }

    override func tearDown() {
        Sandbox.removeWithoutFollowing(root)
        XCTAssertFalse(Sandbox.exists(root), "\(root) could not be removed")
    }

    private func extended(_ path: String) -> String { #"\\?\"# + path }

    private func makeFolder(_ path: String) throws {
        let made = extended(path).withCString(encodedAs: UTF16.self) { CreateDirectoryW($0, nil) }
        XCTAssertTrue(made, "\(path) could not be made: \(GetLastError())")
        if !made { throw CocoaError(.fileWriteUnknown) }
    }

    /// Makes a file and returns it open, sharing what `sharing` says.
    private func openNewFile(_ path: String, attributes: Int32 = FILE_ATTRIBUTE_NORMAL, sharing: Int32) throws -> HANDLE {
        let handle = extended(path).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), DWORD(sharing), nil, DWORD(CREATE_NEW), DWORD(attributes), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else {
            XCTFail("\(path) could not be made: \(GetLastError())")
            throw CocoaError(.fileWriteUnknown)
        }
        return handle
    }

    private func makeFile(_ path: String, attributes: Int32 = FILE_ATTRIBUTE_NORMAL) throws {
        CloseHandle(try openNewFile(path, attributes: attributes, sharing: FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE))
    }

    /// A folder below `parent` whose path is past MAX_PATH.
    private func makeDeepFolder(below parent: String) throws -> String {
        var path = parent
        while path.utf16.count < 300 {
            path += "\\" + String(repeating: "d", count: 40)
            try makeFolder(path)
        }
        return path
    }

    /// A tree with a file past MAX_PATH, a folder and a file whose names
    /// Win32 rewrites, and a read-only file. Returns its items, deepest last.
    private func makeTree(_ tree: String) throws -> [String] {
        try makeFolder(tree)
        var items: [String] = []
        var folder = tree
        while folder.utf16.count < 300 {
            folder += "\\" + String(repeating: "d", count: 40)
            try makeFolder(folder)
            items.append(folder)
        }
        try makeFile(folder + "\\deep.txt")
        try makeFolder(tree + "\\ends in a dot.")
        try makeFile(tree + "\\ends in a dot.\\inside.txt")
        try makeFile(tree + "\\ends in a space ")
        try makeFile(tree + "\\read only.txt", attributes: FILE_ATTRIBUTE_READONLY)
        return items + [
            folder + "\\deep.txt", tree + "\\ends in a dot.", tree + "\\ends in a dot.\\inside.txt", tree + "\\ends in a space ",
            tree + "\\read only.txt",
        ]
    }

    func testAFinalPathIsFoundPastMAXPATH() throws {
        let file = try makeDeepFolder(below: root) + "\\file.txt"
        try makeFile(file)
        XCTAssertGreaterThan(file.utf16.count, Int(MAX_PATH))
        let base = try XCTUnwrap(ProcessLaunch.finalPath(root))
        let final = try XCTUnwrap(ProcessLaunch.finalPath(file), "no final path past MAX_PATH")
        XCTAssertEqual(final.lowercased(), (base + file.dropFirst(root.count)).lowercased())
        XCTAssertFalse(final.hasPrefix(#"\\?\"#), final)
        XCTAssertNil(ProcessLaunch.finalPath(file + ".missing"))
    }

    func testEveryItemBelowAFolderIsListedAndOpensByThePathListed() throws {
        let tree = root + "\\tree"
        let made = try makeTree(tree)
        let listed = AccessList.descendants(of: tree)
        XCTAssertEqual(Set(listed.map { $0.path.withoutExtendedPrefix.lowercased() }), Set(made.map { $0.lowercased() }))
        for item in listed {
            XCTAssertTrue(item.path.hasPrefix(#"\\?\"#), item.path)
            let handle = AccessList.open(item.path, write: false)
            XCTAssertNotNil(handle, "\(item.path) did not open: \(GetLastError())")
            if let handle { CloseHandle(handle) }
        }
        // By the plain path too, where Win32 would not rewrite it.
        let deep = try XCTUnwrap(made.first { $0.hasSuffix("deep.txt") })
        let handle = try XCTUnwrap(AccessList.open(deep, write: false), "\(deep) did not open: \(GetLastError())")
        CloseHandle(handle)
        XCTAssertTrue(Sandbox.exists(deep))
        XCTAssertFalse(Sandbox.exists(deep + ".missing"))
    }

    func testADrivesRootIsListedWithoutASecondSeparator() {
        XCTAssertEqual(AccessList.child(of: #"\\?\C:\"#, named: "x"), #"\\?\C:\x"#)
        XCTAssertEqual(AccessList.child(of: #"\\?\C:\folder"#, named: "x"), #"\\?\C:\folder\x"#)
    }

    func testRemovalTakesWhatAPlainPathDoesNotReach() throws {
        let kept = root + "\\kept"
        try makeFolder(kept)
        try makeFile(kept + "\\file.txt")
        let tree = root + "\\tree"
        _ = try makeTree(tree)
        try Probe.makeJunction(URL(fileURLWithPath: tree + "\\link"), to: URL(fileURLWithPath: kept))

        Sandbox.removeWithoutFollowing(tree)
        XCTAssertFalse(Sandbox.exists(tree), "\(tree) is still there")
        XCTAssertTrue(Sandbox.exists(kept + "\\file.txt"), "what a junction pointed at was removed")
    }

    func testRemovalWaitsForAnItemSomebodyHoldsForAMoment() throws {
        let folder = root + "\\held"
        try makeFolder(folder)
        // Open without sharing deletion, as a scanner or a process that is
        // ending has it, and let go of a little later.
        let holder = UInt(bitPattern: try openNewFile(folder + "\\file.txt", sharing: FILE_SHARE_READ))
        let released = DispatchSemaphore(value: 0)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
            CloseHandle(HANDLE(bitPattern: holder))
            released.signal()
        }
        let start = GetTickCount64()
        Sandbox.removeWithoutFollowing(folder)
        let took = GetTickCount64() - start
        XCTAssertEqual(released.wait(timeout: .now() + 5), .success)
        XCTAssertFalse(Sandbox.exists(folder), "\(folder) is still there after \(took) ms")
        XCTAssertLessThan(took, 2_000)
    }

    func testRemovalGivesUpOnAnItemHeldForGood() throws {
        let folder = root + "\\held"
        try makeFolder(folder)
        let holder = try openNewFile(folder + "\\file.txt", sharing: FILE_SHARE_READ)
        try makeFile(folder + "\\free.txt")
        let start = GetTickCount64()
        Sandbox.removeWithoutFollowing(folder)
        let took = GetTickCount64() - start
        CloseHandle(holder)
        // About two seconds over the whole removal, however much is held.
        XCTAssertLessThan(took, 3_000)
        XCTAssertTrue(Sandbox.exists(folder + "\\file.txt"))
        XCTAssertFalse(Sandbox.exists(folder + "\\free.txt"), "what nobody held was left")
    }
}
