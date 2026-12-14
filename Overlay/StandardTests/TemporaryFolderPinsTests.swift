// A Mac's shared temporary folder, `/tmp`, as Mac code sees it:
// Docs/path-form.md, "A Mac's /tmp". This file is compiled the way an app is,
// with the standard overlay in its module, so the Foundation members below
// are the pinned ones.
//
// Everything is made in folders with names of the test's own in the user's
// temporary folder, which `/tmp` names, and removed afterwards.

import Foundation
import FoundationCompat
import XCTest

final class TemporaryFolderPinsTests: XCTestCase {
    private let manager = FileManager.default
    private var folderName = ""
    /// The folder through `/tmp`, as Mac code names it, and the same folder in the user's temporary folder.
    private var mac: String { "/tmp/" + folderName }
    private var real: String { NSTemporaryDirectory() + folderName }

    override func setUpWithError() throws {
        folderName = "WSUTmpPins-\(UUID().uuidString.prefix(8))"
    }

    override func tearDownWithError() throws {
        try? manager.removeItem(atPath: real)
        XCTAssertFalse(manager.fileExists(atPath: real), "the test's folder could not be removed")
        // `\tmp` would be read as a Mac's /tmp too: the root of the drive is named with its letter.
        let drive = String(Array(manager.currentDirectoryPath)[1]) + #":\"#
        XCTAssertFalse(manager.fileExists(atPath: drive + "tmp") || manager.fileExists(atPath: drive + "private"),
                       "nothing was made at the root of the drive")
    }

    func testAPathInTmpKeepsItsSpellingAsOnAMac() {
        let url = URL(fileURLWithPath: "/tmp/x/../y.png")
        XCTAssertEqual(URL(fileURLWithPath: "/tmp/y.png").path, "/tmp/y.png")
        XCTAssertEqual(url.standardized.path, "/tmp/y.png")
        XCTAssertEqual(URL(fileURLWithPath: "/private/tmp/y.png").absoluteString, "file:///private/tmp/y.png")
        XCTAssertEqual(URL(string: "file:///tmp/My%20Part.fs")?.standardizedFileURL.path, "/tmp/My Part.fs")
        XCTAssertEqual(URL(fileURLWithPath: "/tmp/My Part.fs").standardizedFileURL, URL(string: "file:///tmp/My%20Part.fs")?.standardizedFileURL)
        XCTAssertEqual(("/tmp/x/../y" as NSString).standardizingPath, "/tmp/y")
        XCTAssertEqual(("/tmp/y" as NSString).abbreviatingWithTildeInPath, "/tmp/y")
        XCTAssertEqual(("/tmp/y" as NSString).expandingTildeInPath, "/tmp/y")
    }

    func testFilesWrittenAndReadThroughTmpAreInTheUsersTemporaryFolder() throws {
        // As LAD's tests write their diagnostics.
        try manager.createDirectory(at: URL(fileURLWithPath: "/private" + mac, isDirectory: true), withIntermediateDirectories: true)
        XCTAssertTrue(manager.fileExists(atPath: real))
        XCTAssertTrue(manager.fileExists(atPath: mac))
        try Data("png".utf8).write(to: URL(fileURLWithPath: mac + "/a.png"))
        try Data("json".utf8).write(to: URL(fileURLWithPath: mac + "/b.json"), options: .atomic)
        try "text".write(toFile: "/private" + mac + "/c.txt", atomically: true, encoding: .utf8)
        try "url".write(to: URL(fileURLWithPath: mac + "/d.txt"), atomically: false, encoding: .utf8)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: real + "/a.png")), Data("png".utf8), "the file is in the user's temporary folder")

        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: mac + "/b.json")), Data("json".utf8))
        XCTAssertEqual(try String(contentsOfFile: mac + "/c.txt", encoding: .utf8), "text")
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: mac + "/d.txt"), encoding: .utf8), "url")
        XCTAssertEqual(manager.contents(atPath: mac + "/a.png"), Data("png".utf8))
        XCTAssertTrue(manager.createFile(atPath: mac + "/e.txt", contents: Data("e".utf8)))
        XCTAssertEqual(try manager.attributesOfItem(atPath: mac + "/e.txt")[.size] as? NSNumber, 1)

        let names = ["a.png", "b.json", "c.txt", "d.txt", "e.txt"]
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: mac).sorted(), names)
        let listed = try manager.contentsOfDirectory(at: URL(fileURLWithPath: mac), includingPropertiesForKeys: [.fileSizeKey])
        XCTAssertEqual(listed.map(\.lastPathComponent).sorted(), names)
        // As a Mac lists /tmp: the link followed (it gives /private/tmp/...), here the user's temporary folder.
        XCTAssertTrue(listed.allSatisfy { $0.path.hasPrefix(real) }, "\(listed.map(\.path))")
        XCTAssertEqual((manager.enumerator(atPath: mac)?.allObjects as? [String])?.sorted(), names)
        XCTAssertEqual(manager.enumerator(at: URL(fileURLWithPath: mac), includingPropertiesForKeys: nil)?.allObjects.count, names.count)

        let file = URL(fileURLWithPath: mac + "/c.txt")
        XCTAssertEqual(try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]).fileSize, 4)
        XCTAssertTrue(try file.checkResourceIsReachable())
        XCTAssertEqual(file.path, mac + "/c.txt", "the URL is as it was written")

        let reading = try FileHandle(forReadingFrom: file)
        XCTAssertEqual(try reading.readToEnd(), Data("text".utf8))
        try reading.close()
        let writing = try XCTUnwrap(FileHandle(forWritingAtPath: mac + "/c.txt"))
        try writing.seekToEnd()
        try writing.write(contentsOf: Data("!".utf8))
        try writing.close()
        XCTAssertEqual(try String(contentsOfFile: real + "/c.txt", encoding: .utf8), "text!")
        for handle in [FileHandle(forReadingAtPath: mac + "/a.png"), FileHandle(forUpdatingAtPath: mac + "/a.png")] {
            XCTAssertNotNil(handle)
            try handle?.close()
        }
        try FileHandle(forWritingTo: URL(fileURLWithPath: mac + "/a.png")).close()
        try FileHandle(forUpdating: URL(fileURLWithPath: mac + "/a.png")).close()

        try manager.copyItem(atPath: mac + "/a.png", toPath: mac + "/copy1.png")
        try manager.copyItem(at: URL(fileURLWithPath: mac + "/a.png"), to: URL(fileURLWithPath: mac + "/copy2.png"))
        try manager.moveItem(atPath: mac + "/copy1.png", toPath: mac + "/moved1.png")
        try manager.moveItem(at: URL(fileURLWithPath: mac + "/copy2.png"), to: URL(fileURLWithPath: mac + "/moved2.png"))
        XCTAssertTrue(manager.fileExists(atPath: real + "/moved1.png") && manager.fileExists(atPath: real + "/moved2.png"))
        try manager.removeItem(atPath: mac + "/moved1.png")
        try manager.removeItem(at: URL(fileURLWithPath: mac + "/moved2.png"))
        XCTAssertFalse(manager.fileExists(atPath: mac + "/moved1.png") || manager.fileExists(atPath: mac + "/moved2.png"))
        try manager.removeItem(at: URL(fileURLWithPath: mac, isDirectory: true))
        XCTAssertFalse(manager.fileExists(atPath: real))
    }

    func testLADsDiagnosticsReachTheUsersTemporaryFolder() throws {
        // CADAgentArbitraryCameraTests, PartsSidebarInteractionTests and
        // ViewportOrientationCubeTests, as written.
        try manager.createDirectory(at: URL(fileURLWithPath: "/private/tmp/" + folderName, isDirectory: true), withIntermediateDirectories: true)
        try Data([0x89, 0x50]).write(to: URL(fileURLWithPath: "/tmp/\(folderName)/lad-agent-arbitrary-camera-roll.png"))
        try "diagnostic".write(toFile: "/private/tmp/\(folderName)/lad-parts-sidebar-native.txt", atomically: true, encoding: .utf8)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: real).sorted(),
                       ["lad-agent-arbitrary-camera-roll.png", "lad-parts-sidebar-native.txt"])
    }

    func testABundleInTmpIsReadByItsPath() throws {
        let bundle = mac + "/Thing.bundle"
        try manager.createDirectory(atPath: bundle + "/Contents", withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.thing", "CFBundlePackageType": "BNDL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: bundle + "/Contents/Info.plist"))
        XCTAssertEqual(Bundle(path: bundle)?.bundleIdentifier, "com.example.thing")
        XCTAssertEqual(Bundle(url: URL(fileURLWithPath: bundle, isDirectory: true))?.bundleIdentifier, "com.example.thing")
        XCTAssertNil(Bundle(path: mac + "/Missing.bundle"))
    }
}
