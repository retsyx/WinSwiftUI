// Names Windows refuses, as Mac code meets them: Docs/path-form.md, "Names
// Windows refuses". This file is compiled the way an app is, with the
// standard overlay in its module, so every Foundation member below is the
// pinned one: the app gives and gets its own names, `3" bracket.lad`, and the
// disk holds the names Windows takes, which look the same.
//
// Everything is made in the test's own folder.

import Darwin
import Foundation
import FoundationCompat
import WinSDK
import XCTest

final class NamePinsTests: XCTestCase {
    private let manager = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = manager.temporaryDirectory.appendingPathComponent("WSUNamePins-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? manager.removeItem(at: folder)
        XCTAssertFalse(manager.fileExists(atPath: folder.path), "the test's folder could not be removed")
    }

    /// The names a folder holds as Windows has them, by Win32 alone. `sub`
    /// is given as Windows names it.
    private func onDisk(_ sub: String = "") -> [String] {
        var data = WIN32_FIND_DATAW()
        let base = String(folder.path.dropFirst()).replacingOccurrences(of: "/", with: "\\")
        let pattern = base + (sub.isEmpty ? "" : "\\" + sub) + "\\*"
        let search = pattern.withCString(encodedAs: UTF16.self) { FindFirstFileW($0, &data) }
        guard let search, search != INVALID_HANDLE_VALUE else { return [] }
        defer { FindClose(search) }
        var names: [String] = []
        repeat {
            let name = withUnsafeBytes(of: &data.cFileName) {
                String(decoding: $0.bindMemory(to: UInt16.self).prefix(while: { $0 != 0 }), as: UTF16.self)
            }
            if name != ".", name != ".." { names.append(name) }
        } while FindNextFileW(search, &data)
        return names.sorted()
    }

    private let names: [(mac: String, windows: String)] = [
        ("3\" bracket.lad", "3\u{02BA} bracket.lad"), ("Lid?.step", "Lid\u{097D}.step"), ("A|B", "A\u{239C}B"), ("a<b>c", "a\u{02C2}b\u{02C3}c"),
        ("star*", "star\u{2217}"), ("Bob's \\lid.step", "Bob's \u{29F5}lid.step"), ("a:b", "a\u{A789}b"), ("dot.", "dot\u{2024}"),
        ("space ", "space\u{2004}"), ("tab\tname", "tab\u{2409}name"), ("NUL", "\u{2060}NUL"),
    ]

    // MARK: A URL keeps the name

    /// As LAD's agent bridge names a workspace: the path of a URL made from
    /// a path is that path, whatever its names hold.
    func testAURLMadeFromAPathGivesThePathBack() {
        for path in ["/tmp/LAD workspace \"quoted\" \\ ü", "/C:/Users/me/Bob's \\lid.step", "/C:/x/a:b/c?d", "/C:/x/3\" bracket.lad"] {
            XCTAssertEqual(URL(fileURLWithPath: path).path, path)
            XCTAssertEqual(URL(fileURLWithPath: path, isDirectory: false).path, path)
            XCTAssertEqual(URL(filePath: path).path, path)
            XCTAssertEqual(URL(fileURLWithPath: path).lastPathComponent, (path as NSString).lastPathComponent)
            XCTAssertEqual(URL(fileURLWithPath: path).deletingLastPathComponent().path, (path as NSString).deletingLastPathComponent)
        }
        XCTAssertEqual(("/C:/x/Bob's \\lid.step" as NSString).lastPathComponent, "Bob's \\lid.step")
        XCTAssertEqual(("/C:/x/Bob's \\lid.step" as NSString).deletingLastPathComponent, "/C:/x")
        XCTAssertEqual(("/C:/x/Bob's \\lid.step" as NSString).pathExtension, "step")
        XCTAssertEqual(URL(fileURLWithPath: "a\\b", relativeTo: URL(fileURLWithPath: "/C:/x", isDirectory: true)).path, "/C:/x/a\\b")
        // A path in Windows' own form is Windows': `\` separates there, as before.
        XCTAssertEqual(URL(fileURLWithPath: #"C:\x\y"#).path, "/C:/x/y")
        XCTAssertEqual(URL(fileURLWithPath: #"/C:\x\y"#).path, "/C:/x/y")
        XCTAssertEqual((#"C:\x\y.txt"# as NSString).lastPathComponent, "y.txt")
    }

    func testANameAppendedToAURLIsOneName() {
        let base = URL(fileURLWithPath: "/C:/Users/me/Designs", isDirectory: true)
        for (name, _) in names {
            XCTAssertEqual(base.appendingPathComponent(name).lastPathComponent, name, name.debugDescription)
            XCTAssertEqual(base.appendingPathComponent(name).path, "/C:/Users/me/Designs/" + name, name.debugDescription)
            XCTAssertEqual(base.appendingPathComponent(name, isDirectory: true).lastPathComponent, name, name.debugDescription)
            XCTAssertEqual(base.appending(path: name).lastPathComponent, name, name.debugDescription)
            XCTAssertEqual(base.appending(component: name).lastPathComponent, name, name.debugDescription)
            XCTAssertEqual(base.appendingPathComponent(name).deletingLastPathComponent().path, "/C:/Users/me/Designs", name.debugDescription)
            var url = base
            url.appendPathComponent(name)
            XCTAssertEqual(url.pathComponents.last, name, name.debugDescription)
            url.appendPathComponent("inner.json")
            XCTAssertEqual(url.path, "/C:/Users/me/Designs/" + name + "/inner.json", name.debugDescription)
            XCTAssertEqual(url.standardizedFileURL.path, url.path, name.debugDescription)
            XCTAssertEqual(url.deletingPathExtension().appendingPathExtension("txt").lastPathComponent, "inner.txt")
        }
        // `/` still separates what is appended, and a name without a `\` is Foundation's own URL.
        XCTAssertEqual(base.appendingPathComponent("a\\b/c\\d").pathComponents.suffix(2), ["a\\b", "c\\d"])
        XCTAssertEqual(base.appendingPathComponent("plain name.lad"), URL(fileURLWithPath: "/C:/Users/me/Designs/plain name.lad"))
    }

    // MARK: On the disk and back

    func testAFileIsWrittenReadListedMovedAndRemovedUnderItsOwnName() throws {
        for (mac, windows) in names {
            let file = folder.appendingPathComponent(mac)
            try Data(mac.utf8).write(to: file)
            XCTAssertEqual(onDisk(), [windows], mac.debugDescription)
            XCTAssertEqual(try Data(contentsOf: file), Data(mac.utf8))
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), mac)
            XCTAssertEqual(try String(contentsOfFile: file.path, encoding: .utf8), mac)
            XCTAssertEqual(manager.contents(atPath: file.path), Data(mac.utf8))
            XCTAssertTrue(manager.fileExists(atPath: file.path), mac.debugDescription)
            XCTAssertTrue(try file.checkResourceIsReachable())
            XCTAssertEqual(try manager.attributesOfItem(atPath: file.path)[.size] as? Int, mac.utf8.count)
            XCTAssertEqual(try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile, true)

            // What the folder lists is the app's name, in a URL the app can use again.
            XCTAssertEqual(try manager.contentsOfDirectory(atPath: folder.path), [mac])
            let listed = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            XCTAssertEqual(listed.map(\.lastPathComponent), [mac])
            XCTAssertEqual(listed.map(\.path), [file.path])
            XCTAssertEqual(try Data(contentsOf: listed[0]), Data(mac.utf8))
            XCTAssertEqual(manager.enumerator(atPath: folder.path)?.allObjects as? [String], [mac])
            XCTAssertEqual((manager.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL])?.map(\.path), [file.path])
            XCTAssertEqual(file.resolvingSymlinksInPath().lastPathComponent, mac, mac.debugDescription)

            let handle = try FileHandle(forUpdating: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("!".utf8))
            try handle.close()
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), mac + "!")

            let copy = folder.appendingPathComponent("copy of " + mac)
            try manager.copyItem(at: file, to: copy)
            let moved = folder.appendingPathComponent("moved " + mac)
            try manager.moveItem(atPath: file.path, toPath: moved.path)
            XCTAssertEqual(Set(try manager.contentsOfDirectory(atPath: folder.path)), ["copy of " + mac, "moved " + mac], mac.debugDescription)
            XCTAssertEqual(try manager.replaceItemAt(moved, withItemAt: copy)?.lastPathComponent, "moved " + mac)
            XCTAssertEqual(try manager.contentsOfDirectory(atPath: folder.path), ["moved " + mac], mac.debugDescription)
            try manager.removeItem(at: moved)
            XCTAssertEqual(onDisk(), [], mac.debugDescription)
        }
    }

    /// A design's package: a folder of such a name, with ordinary files in it,
    /// as LAD keeps a design titled `3" bracket`.
    func testAFolderOfSuchANameHoldsAPackage() throws {
        for (mac, windows) in names {
            let package = folder.appendingPathComponent(mac, isDirectory: true)
            try manager.createDirectory(at: package.appendingPathComponent("conversation"), withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: package.appendingPathComponent("project.json"))
            try "note".write(to: package.appendingPathComponent("conversation/1.txt"), atomically: true, encoding: .utf8)
            XCTAssertTrue(manager.createFile(atPath: package.path + "/made.bin", contents: Data([1, 2, 3])))
            XCTAssertEqual(onDisk(), [windows], mac.debugDescription)
            XCTAssertEqual(onDisk(windows), ["conversation", "made.bin", "project.json"])

            var isDirectory: ObjCBool = false
            XCTAssertTrue(manager.fileExists(atPath: package.path, isDirectory: &isDirectory) && isDirectory.boolValue)
            XCTAssertEqual(try manager.contentsOfDirectory(atPath: package.path).sorted(), ["conversation", "made.bin", "project.json"])
            let paths = (manager.enumerator(at: package, includingPropertiesForKeys: nil)?.allObjects as? [URL])?.map(\.path).sorted()
            XCTAssertEqual(paths, ["conversation", "conversation/1.txt", "made.bin", "project.json"].map { package.path + "/" + $0 })
            XCTAssertEqual((manager.enumerator(atPath: folder.path)?.allObjects as? [String])?.sorted(),
                           [mac, mac + "/conversation", mac + "/conversation/1.txt", mac + "/made.bin", mac + "/project.json"])
            // The Darwin calls reach the same items by the same names.
            var information = stat()
            XCTAssertEqual(lstat(package.path + "/project.json", &information), 0, mac.debugDescription)
            let renamed = folder.appendingPathComponent("renamed " + mac, isDirectory: true)
            XCTAssertEqual(rename(package.path, renamed.path), 0, mac.debugDescription)
            XCTAssertEqual(try String(contentsOf: renamed.appendingPathComponent("conversation/1.txt"), encoding: .utf8), "note")
            try manager.removeItem(atPath: renamed.path)
            XCTAssertEqual(onDisk(), [], mac.debugDescription)
        }
    }

    /// A name that really holds a look-alike comes back as it is, and is
    /// another file than the name with the forbidden character.
    func testANameThatHoldsALookAlikeIsItsOwnFile() throws {
        let colon = folder.appendingPathComponent("a:b"), lookAlike = folder.appendingPathComponent("a\u{A789}b")
        try Data("colon".utf8).write(to: colon)
        try Data("look-alike".utf8).write(to: lookAlike)
        XCTAssertEqual(onDisk(), ["a\u{2060}\u{A789}b", "a\u{A789}b"])
        XCTAssertEqual(Set(try manager.contentsOfDirectory(atPath: folder.path)), ["a:b", "a\u{A789}b"])
        XCTAssertEqual(try String(contentsOf: colon, encoding: .utf8), "colon")
        XCTAssertEqual(try String(contentsOf: lookAlike, encoding: .utf8), "look-alike")
    }

    /// Nothing already on the disk changes its meaning: ordinary names in
    /// every language reach Foundation as the very URL and path they were.
    func testOrdinaryNamesReachTheDiskAsTheyAre() throws {
        let ordinary = [
            "Bracket", "Shelf holder (2)", "lid-top_final", "Gehäuse", "Cafe\u{301} holder", "한글 부품", "ガイド 1 4", "部品（試作）", "ｶﾞｲﾄﾞ",
            "פרויקט חדש", "مشروع جديد", "Проект 2", "ไทย ชิ้นส่วน", "हिन्दी भाग", "🙂 part", "👩\u{200D}🔧 jig", "naïve “quoted” name", "dash – and —",
            "l’apostrophe", "3″ bracket", "version 1.2.3", ".hidden", "Connector", "Console 2", "Component", "auxiliary", "a'b", "R&D", "#1 [draft]",
        ]
        for name in ordinary {
            let file = folder.appendingPathComponent(name + ".lad")
            XCTAssertEqual(_wsuFileSystemURL(file).absoluteString, file.absoluteString, name)
            XCTAssertEqual(Array(_wsuFileSystemPath(file.path).utf8), Array(file.path.utf8), name)
            XCTAssertEqual(_wsuAppURL(file).absoluteString, file.absoluteString, name)
            XCTAssertEqual(file, URL(fileURLWithPath: file.path), name)
            try Data(name.utf8).write(to: file)
            XCTAssertEqual(onDisk(), [name + ".lad"], name)
            XCTAssertEqual(try manager.contentsOfDirectory(atPath: folder.path), [name + ".lad"], name)
            XCTAssertEqual(try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).map(\.absoluteString), [file.absoluteString], name)
            try manager.removeItem(at: file)
        }
    }
}
