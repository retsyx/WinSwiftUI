// Paths in a Mac app's form, `/C:/...`, as Mac code sees them: Docs/path-form.md.
// This file is compiled the way an app is, with the standard overlay in its
// module, so `URL.path`, `NSTemporaryDirectory()`, `Bundle`'s paths, the
// `NSString` path members and `getcwd` below are the pinned ones.
//
// Everything is made in the test's own folder. The working directory and
// the environment variables a test changes are its own process's, and are
// put back.

import Darwin
import Foundation
import FoundationCompat
import XCTest

final class PathFormPinsTests: XCTestCase {
    private let manager = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = manager.temporaryDirectory.appendingPathComponent("WSUPathFormPins-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try manager.createDirectory(at: folder.appendingPathComponent("dir/sub"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: folder.appendingPathComponent("dir/file.txt"))
    }

    override func tearDownWithError() throws {
        try? manager.removeItem(at: folder)
        XCTAssertFalse(manager.fileExists(atPath: folder.path), "the test's folder could not be removed")
    }

    /// The test's folder in Windows' own form, as a user might type it or another program report it.
    private var windowsForm: String { String(folder.path.dropFirst()).replacingOccurrences(of: "/", with: "\\") }

    private func isMacForm(_ path: String, file: StaticString = #filePath, line: UInt = #line) {
        let units = Array(path.utf8)
        XCTAssertTrue(units.count >= 3 && units[0] == UInt8(ascii: "/") && units[2] == UInt8(ascii: ":") && !path.contains("\\"),
                      "\(path) is not in a Mac app's form", file: file, line: line)
    }

    // MARK: Each pin, given each form

    func testAFileURLsPathStartsWithASlash() {
        let path = folder.path
        isMacForm(path)
        for given in [path, windowsForm, String(path.dropFirst())] {
            let url = URL(fileURLWithPath: given)
            XCTAssertEqual(url.path, path, given)
            XCTAssertEqual(url.appendingPathComponent("dir/file.txt").path, path + "/dir/file.txt", given)
            XCTAssertEqual(url.appendingPathComponent("dir").relativePath, path + "/dir", given)
            XCTAssertEqual(url.pathComponents.first, "/")
        }
        XCTAssertEqual(URL(fileURLWithPath: "sub", relativeTo: folder.appendingPathComponent("dir/")).relativePath, "sub")
        XCTAssertEqual(URL(fileURLWithPath: "/usr/bin/env").path, "/usr/bin/env")
        XCTAssertEqual(URL(string: "https://example.com/a")?.path, "/a")
    }

    func testTheLookupsAndTheWorkingDirectoryStartWithASlash() {
        let temporary = NSTemporaryDirectory()
        isMacForm(temporary)
        XCTAssertTrue(temporary.hasSuffix("/"))
        XCTAssertEqual(temporary, manager.temporaryDirectory.path + "/")
        isMacForm(NSHomeDirectory())
        XCTAssertEqual(NSHomeDirectory(), manager.homeDirectoryForCurrentUser.path)
        XCTAssertEqual(NSHomeDirectoryForUser(nil), NSHomeDirectory())
        NSSearchPathForDirectoriesInDomains(.cachesDirectory, .userDomainMask, true).forEach { isMacForm($0) }

        let original = manager.currentDirectoryPath
        isMacForm(original)
        defer { manager.changeCurrentDirectoryPath(original) }
        for given in [folder.path + "/dir", windowsForm + #"\dir"#] {
            XCTAssertTrue(manager.changeCurrentDirectoryPath(given), given)
            XCTAssertEqual(manager.currentDirectoryPath, folder.path + "/dir", given)
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
            XCTAssertNotNil(getcwd(&buffer, buffer.count))
            XCTAssertEqual(String(cString: buffer), folder.path + "/dir")
            // A relative path is taken against it, as on a Mac.
            XCTAssertEqual(URL(fileURLWithPath: "file.txt").path, folder.path + "/dir/file.txt")
        }
    }

    func testTheNSStringMembersGiveTheMacForm() {
        for given in [folder.path, windowsForm] {
            XCTAssertEqual(((given + "/dir/sub/../file.txt") as NSString).standardizingPath, folder.path + "/dir/file.txt", given)
            XCTAssertEqual(((given + "/dir/sub") as NSString).resolvingSymlinksInPath, folder.path + "/dir/sub", given)
            XCTAssertTrue((given as NSString).isAbsolutePath, given)
        }
        XCTAssertEqual(("~/Documents" as NSString).expandingTildeInPath, NSHomeDirectory() + "/Documents")
        XCTAssertEqual(((NSHomeDirectory() + "/Documents") as NSString).abbreviatingWithTildeInPath, "~/Documents")
        // The members that keep the form they are given need no pin.
        XCTAssertEqual((folder.path as NSString).appendingPathComponent("x"), folder.path + "/x")
        XCTAssertEqual(((folder.path + "/dir") as NSString).deletingLastPathComponent, folder.path)
        XCTAssertEqual((folder.path as NSString).pathComponents.first, "/")
    }

    func testABundlesPathsAndTheProgramsOwnStartWithASlash() throws {
        let bundle = try XCTUnwrap(Bundle(path: folder.path + "/dir"))
        XCTAssertEqual(bundle.bundlePath, folder.path + "/dir")
        XCTAssertEqual(bundle.path(forResource: "file", ofType: "txt"), folder.path + "/dir/file.txt")
        XCTAssertEqual(bundle.paths(forResourcesOfType: "txt", inDirectory: nil), [folder.path + "/dir/file.txt"])
        isMacForm(Bundle.main.bundlePath)
        XCTAssertEqual(Bundle.main.bundlePath, Bundle.main.bundleURL.path)
        if let executable = Bundle.main.executablePath { isMacForm(executable) }
        if let resources = Bundle.main.resourcePath { isMacForm(resources) }
        isMacForm(try XCTUnwrap(ProcessInfo.processInfo.arguments.first))
    }

    func testDarwinGivesAndTakesTheMacForm() throws {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        for given in [folder.path + "/dir", windowsForm + #"\dir"#] {
            XCTAssertNotNil(realpath(given, &buffer), "\(given): errno \(errno)")
            XCTAssertEqual(String(cString: buffer), folder.path + "/dir")
        }
        var template = Array((NSTemporaryDirectory() + "WSUPathFormPins-XXXXXX").utf8CString)
        let made = try XCTUnwrap(mkdtemp(&template), "errno \(errno)")
        let name = String(cString: made)
        defer { try? manager.removeItem(atPath: name) }
        isMacForm(name)
        XCTAssertTrue(manager.fileExists(atPath: name))
        XCTAssertEqual((try manager.attributesOfItem(atPath: name)[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }

    func testFoundationTakesTheMacForm() throws {
        let file = folder.path + "/dir/file.txt"
        XCTAssertTrue(manager.fileExists(atPath: file))
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), "hello")
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: folder.path + "/dir").sorted(), ["file.txt", "sub"])
        try manager.createDirectory(atPath: folder.path + "/made", withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        XCTAssertEqual((try manager.attributesOfItem(atPath: folder.path + "/made")[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        try manager.moveItem(atPath: file, toPath: folder.path + "/made/moved.txt")
        XCTAssertTrue(manager.fileExists(atPath: folder.path + "/made/moved.txt"))
        let descriptor = open(folder.path + "/made/moved.txt", O_RDONLY)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        if descriptor >= 0 { close(descriptor) }
    }

    // MARK: LAD's three patterns

    /// `RecentProjects` keeps a stored path only if it starts with `/`; the
    /// path it stores is a URL's `path`.
    func testAPathFromAURLStartsWithASlash() {
        let project = folder.appendingPathComponent("Plate.lad")
        let stored = [project].map(\.path)
        let kept = stored.compactMap { path -> URL? in
            guard path.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: path)
        }
        XCTAssertEqual(kept.map(\.path), [project.path])
        XCTAssertEqual(kept.first?.pathExtension, "lad")
    }

    /// `ProjectSaveLocation` takes the stored save location only if it starts
    /// with `/`; the location was stored from a URL's `path` and read back.
    /// (Stored here in a property list in the test's own folder, as the
    /// defaults store it, so that nothing is written to the user's preferences.)
    func testAStoredPathReadBackIsUsed() throws {
        let chosen = folder.appendingPathComponent("Designs", isDirectory: true)
        let preferences = folder.appendingPathComponent("preferences.plist")
        try PropertyListSerialization.data(fromPropertyList: ["projectSaveDirectory": chosen.path], format: .binary, options: 0)
            .write(to: preferences)
        let read = try PropertyListSerialization.propertyList(from: Data(contentsOf: preferences), format: nil) as? [String: Any]

        let directory: URL
        if let path = read?["projectSaveDirectory"] as? String, path.hasPrefix("/") {
            directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        } else {
            directory = manager.homeDirectoryForCurrentUser.appendingPathComponent("Documents/LAD", isDirectory: true)
        }
        XCTAssertEqual(directory.path, chosen.path)
        // As the settings show it: under the home directory, abbreviated.
        let home = NSHomeDirectory()
        let shown = (directory.path as NSString).abbreviatingWithTildeInPath
        XCTAssertEqual(shown, directory.path.hasPrefix(home + "/") ? "~" + directory.path.dropFirst(home.count) : directory.path)
    }

    /// `CADAgentWorkspace.url`: a path is absolute if it starts with `/` and
    /// is appended to the workspace root otherwise; either way it must end up
    /// under the root, and the walk below the root opens each directory.
    func testAWorkspacePathIsAppendedToTheRootOnlyWhenRelative() throws {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        XCTAssertNotNil(realpath(folder.path, &buffer))
        let root = URL(fileURLWithPath: String(cString: buffer), isDirectory: true)
        let supplied = folder.standardizedFileURL

        func url(_ path: String) -> URL? {
            var url = (path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)).standardizedFileURL
            if url.path.hasPrefix(supplied.path + "/") {
                url = root.appendingPathComponent(String(url.path.dropFirst(supplied.path.count + 1)))
            }
            guard url.path.hasPrefix(root.path + "/"), url.path != root.path else { return nil }
            return url
        }

        // A path the app gave an agent, and got back: absolute, under the root.
        let given = root.appendingPathComponent("renders/view.png").path
        XCTAssertEqual(url(given)?.path, given)
        XCTAssertEqual(url("renders/view.png")?.path, given)
        XCTAssertNil(url("../outside.png"))
        XCTAssertNil(url("/C:/elsewhere/file.png"))

        // The walk below the root, as LAD's `parentDescriptor` does it.
        let target = try XCTUnwrap(url(given))
        let relative = String(target.path.dropFirst(root.path.count + 1))
        var descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        for component in relative.split(separator: "/").dropLast().map(String.init) {
            _ = mkdirat(descriptor, component, 0o700)
            let next = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(descriptor)
            XCTAssertGreaterThanOrEqual(next, 0, "\(component) opens below the root: errno \(errno)")
            descriptor = next
        }
        if descriptor >= 0 { close(descriptor) }
        XCTAssertTrue(manager.fileExists(atPath: root.path + "/renders"))
    }
}
