@testable import FoundationCompat
import Foundation
import WinSDK
import XCTest

/// Names Windows refuses, where paths come in from other programs and go
/// out to them, and in the members that make URLs (NamePaths.swift,
/// PathForm.swift; Docs/path-form.md, "Names Windows refuses"). The names
/// themselves are WSUDarwin's (DarwinTests.NameFormTests), and the pins as an
/// app calls them are in StandardOverlayTests.NamePinsTests.
final class NamePathsTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSUNamePaths-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: What another program sends back

    /// A relative path that a Windows program separates with `\` is
    /// separated where it comes in, and nowhere later: `Sources\LAD\x.swift`
    /// is three names.
    func testARelativePathFromAWindowsProgramIsSeparatedWhereItComesIn() throws {
        let reply: [String: Any] = [
            "changed": [#"Sources\LAD\x.swift"#, #"Tests\a b\y.swift"#, #"out\part"# + "\u{A789}" + " left.obj"],
            "cwd": #"C:\Users\me\ws"#, "image": "C:/Users/me/ws/3\u{02BA} view.png", "share": #"\\server\share\x"#,
            // Text that is no path stays what it is.
            "pattern": #"\d+\.\d+"#, "code": #"print("a\n")"#, "sentence": #"use a \ to continue"#, "plain": "Sources/LAD/x.swift",
            "trailing": #"dir\"#, "doubled": #"a\\b"#, "rooted": #"\Users\me"#, "stream": #"a\b:c"#, "empty": "",
            "nested": ["path": #"docs\guide.md"#, "count": 3],
        ]
        let read = try XCTUnwrap(_wsuMacFormPaths(in: reply) as? [String: Any])
        XCTAssertEqual(read["changed"] as? [String], ["Sources/LAD/x.swift", "Tests/a b/y.swift", "out/part: left.obj"])
        XCTAssertEqual(read["cwd"] as? String, "/C:/Users/me/ws")
        XCTAssertEqual(read["image"] as? String, "/C:/Users/me/ws/3\" view.png")
        XCTAssertEqual(read["share"] as? String, "//server/share/x")
        for key in ["pattern", "code", "sentence", "plain", "trailing", "doubled", "rooted", "stream", "empty"] {
            XCTAssertEqual(read[key] as? String, reply[key] as? String, key)
        }
        XCTAssertEqual((read["nested"] as? [String: Any])?["path"] as? String, "docs/guide.md")
        XCTAssertEqual((read["nested"] as? [String: Any])?["count"] as? Int, 3)

        // What came in so is a path the app holds: its names are the app's from here on.
        let inWorkspace = URL(fileURLWithPath: "/C:/Users/me/ws", isDirectory: true)._wsuAppendingPathComponent("out/part: left.obj")
        XCTAssertEqual(inWorkspace.pathComponents.suffix(2), ["out", "part: left.obj"])
        XCTAssertEqual(_wsuFileSystemURL(inWorkspace).path, "C:/Users/me/ws/out/part\u{A789} left.obj")
    }

    // MARK: What goes to another program

    func testAnArgumentThatIsAnItemsPathGoesWithTheNamesWindowsTakes() throws {
        let macFolder = folder._wsuPath
        try Data("x".utf8)._wsuWrite(to: URL(_wsuFileURLWithPath: macFolder + "/3\" spec: v2.txt"))
        let written = String(macFolder.dropFirst()) + "/3\u{02BA} spec\u{A789} v2.txt"
        // The whole argument, an item that is there.
        XCTAssertEqual(_wsuWin32Text(macFolder + "/3\" spec: v2.txt"), written)
        XCTAssertEqual(_wsuWin32Text(macFolder + "/3\" spec: v2.txt", includingTemporaryFolder: true), written)
        // No item there: the text may as well be a command line, and is converted as before, by its drive alone.
        XCTAssertEqual(_wsuWin32Text(macFolder + "/tool \"quoted arg\" --flag"), String(macFolder.dropFirst()) + "/tool \"quoted arg\" --flag")
        XCTAssertEqual(_wsuWin32Text(macFolder + "/absent: file.txt"), String(macFolder.dropFirst()) + "/absent: file.txt")
        // Inside a longer text a path keeps its names: nothing says where it ends.
        XCTAssertEqual(_wsuWin32Text("--input=" + macFolder + "/3\" spec: v2.txt"), "--input=" + String(macFolder.dropFirst()) + "/3\" spec: v2.txt")
        // A path whose names need nothing is what it was.
        XCTAssertEqual(_wsuWin32Text(macFolder), String(macFolder.dropFirst()))
    }

    // MARK: URLs

    func testAURLMadeFromAMacPathKeepsABackslashInAName() {
        let url = URL(_wsuFileURLWithPath: "/C:/x/Bob's \\lid.step")
        XCTAssertEqual(url._wsuPath, "/C:/x/Bob's \\lid.step")
        XCTAssertEqual(url.lastPathComponent, "Bob's \\lid.step")
        XCTAssertEqual(url.pathComponents, ["/", "C:", "x", "Bob's \\lid.step"])
        XCTAssertEqual(url.absoluteString, "file:///C:/x/Bob's%20%5Clid.step")
        XCTAssertFalse(url.hasDirectoryPath)
        XCTAssertTrue(URL(_wsuFileURLWithPath: "/C:/x/a\\b", isDirectory: true).hasDirectoryPath)
        XCTAssertEqual(URL(_wsuFilePath: "/C:/x/a\\b/").absoluteString, "file:///C:/x/a%5Cb/")
        XCTAssertEqual(URL(_wsuFileURLWithPath: "a\\b", relativeTo: URL(fileURLWithPath: "C:/x", isDirectory: true))._wsuPath, "/C:/x/a\\b")
        // A path with no `\` in a name, and any path in Windows' form, is Foundation's own URL.
        for path in ["/C:/x/a:b", "/C:/x/3\" y", #"C:\x\y"#, #"/C:\x\y"#, "C:/x/y", "relative/x", #"\\server\share\x"#] {
            XCTAssertEqual(URL(_wsuFileURLWithPath: path), URL(fileURLWithPath: path), path)
            XCTAssertEqual(URL(_wsuFileURLWithPath: path, isDirectory: true), URL(fileURLWithPath: path, isDirectory: true), path)
        }
        XCTAssertEqual(url._wsuStandardizedFileURL._wsuPath, "/C:/x/Bob's \\lid.step")
        XCTAssertEqual(URL(_wsuFileURLWithPath: "/C:/x/./y/../Bob's \\lid.step")._wsuStandardizedFileURL._wsuPath, "/C:/x/Bob's \\lid.step")

        let base = URL(fileURLWithPath: "C:/x", isDirectory: true)
        XCTAssertEqual(base._wsuAppendingPathComponent("a\\b").lastPathComponent, "a\\b")
        XCTAssertEqual(base._wsuAppendingPathComponent("a\\b/c").pathComponents.suffix(2), ["a\\b", "c"])
        XCTAssertEqual(base._wsuAppendingPathComponent("a\\b", isDirectory: true).absoluteString, "file:///C:/x/a%5Cb/")
        XCTAssertEqual(base._wsuAppending(path: "a\\b/c").pathComponents.suffix(2), ["a\\b", "c"])
        XCTAssertEqual(base._wsuAppending(component: "a\\b").lastPathComponent, "a\\b")
        XCTAssertEqual(base._wsuAppendingPathComponent("plain"), base.appendingPathComponent("plain"))
        XCTAssertEqual(base._wsuAppendingPathComponent("a:b?c"), base.appendingPathComponent("a:b?c"))
    }

    func testAURLFromTheFileSystemHasTheAppsNames() {
        XCTAssertEqual(_wsuAppURL(URL(fileURLWithPath: "C:/x/3\u{02BA} y/a\u{A789}b.lad"))._wsuPath, "/C:/x/3\" y/a:b.lad")
        XCTAssertEqual(_wsuAppURL(URL(fileURLWithPath: "C:/x/Bob's \u{29F5}lid.step")).lastPathComponent, "Bob's \\lid.step")
        XCTAssertEqual(_wsuAppURL(fileSystemPath: #"C:\x\Lid"# + "\u{097D}", isDirectory: true).absoluteString, "file:///C:/x/Lid%3F/")
        XCTAssertEqual(_wsuAppURL(URL(fileURLWithPath: "C:/x/a\u{2060}\u{A789}b")).lastPathComponent, "a\u{A789}b")
        let plain = URL(fileURLWithPath: "C:/x/plain name.lad")
        XCTAssertEqual(_wsuAppURL(plain), plain)
        XCTAssertEqual(_wsuAppURL(URL(string: "https://example.com/a%EA%9E%89b")!).absoluteString, "https://example.com/a%EA%9E%89b")
        // And back: the two undo each other.
        for path in ["/C:/x/3\" y/a:b.lad", "/C:/x/Bob's \\lid.step", "/C:/x/a\u{A789}b", "/C:/x/dot.", "/C:/x/NUL", "/C:/x/plain"] {
            let url = URL(_wsuFileURLWithPath: path)
            XCTAssertEqual(_wsuAppURL(_wsuFileSystemURL(url))._wsuPath, path)
        }
    }

    func testThePathMembersOfAStringKeepAName() {
        XCTAssertEqual(("/C:/x/Bob's \\lid.step" as NSString)._wsuLastPathComponent, "Bob's \\lid.step")
        XCTAssertEqual(("/C:/x/Bob's \\lid.step" as NSString)._wsuDeletingLastPathComponent, "/C:/x")
        XCTAssertEqual(("/C:/a\\b/" as NSString)._wsuLastPathComponent, "a\\b")
        XCTAssertEqual(("a\\b" as NSString)._wsuLastPathComponent, "a\\b")
        XCTAssertEqual(("a\\b" as NSString)._wsuDeletingLastPathComponent, "")
        XCTAssertEqual(("/a\\b" as NSString)._wsuDeletingLastPathComponent, "/")
        // In Windows' own form, and without a `\`, they are Foundation's.
        for path in [#"C:\x\y.txt"#, "/C:/x/y.txt", "x/y", #"/C:\x\y"#, "/", ""] {
            XCTAssertEqual((path as NSString)._wsuLastPathComponent, (path as NSString).lastPathComponent, path)
            XCTAssertEqual((path as NSString)._wsuDeletingLastPathComponent, (path as NSString).deletingLastPathComponent, path)
        }
        XCTAssertEqual(("/C:/x/./y/../Bob's \\lid.step" as NSString)._wsuStandardizingPath, "/C:/x/Bob's \\lid.step")
        XCTAssertEqual(("/C:/x/./a:b/../3\" y" as NSString)._wsuStandardizingPath, "/C:/x/3\" y")
        XCTAssertEqual(("/C:/x/./y/../plain" as NSString)._wsuStandardizingPath, "/C:/x/plain")
        XCTAssertEqual(("~/Bob's \\lid" as NSString)._wsuExpandingTildeInPath, _wsuNSHomeDirectory() + "/Bob's \\lid")
    }
}
