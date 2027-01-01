import FoundationCompat
import WSUDarwin
import XCTest

/// Items that are there and may not be read, moves and removals, as the
/// standard overlay pins them: Docs/mac-file-semantics.md, "An item that may
/// not be read" and "Moving an item".
final class UnreadableItemTests: XCTestCase {
    private let manager = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = manager.temporaryDirectory.appendingPathComponent("WSUUnreadableTests-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Each item is given before what is in it is listed.
        for case let item as URL in try XCTUnwrap(manager._wsuEnumerator(at: folder, includingPropertiesForKeys: nil)) {
            _ = _wsuChangeMode(ofItemAtPath: item.path, to: 0o755)
        }
        try manager._wsuRemoveItem(at: folder)
    }

    private func makeFolder(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name, isDirectory: true)
        try manager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeFile(_ name: String, _ text: String = "contents") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func lock(_ url: URL, _ mode: mode_t = 0) {
        XCTAssertEqual(_wsuChangeMode(ofItemAtPath: url.path, to: mode), 0, "errno \(WSUDarwin.errno)")
    }

    private func names(_ enumerator: FileManager.DirectoryEnumerator?) -> [String] {
        (enumerator?.allObjects as? [URL] ?? []).map { String($0.path.dropFirst(folder.path.count + 1)) }
    }

    private func code(_ body: () throws -> Void) -> CocoaError.Code? {
        do {
            try body()
            return nil
        } catch {
            return (error as? CocoaError)?.code
        }
    }

    // MARK: There all the same

    func testAnItemThatMayNotBeReadIsThere() throws {
        let locked = try makeFolder("Locked"), file = try makeFile("locked.txt")
        let before = try [locked, file].map { try manager._wsuAttributesOfItem(atPath: $0.path) }
        lock(locked)
        lock(file)

        var isDirectory: ObjCBool = false
        XCTAssertTrue(manager._wsuFileExists(atPath: locked.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        XCTAssertTrue(manager._wsuFileExists(atPath: file.path, isDirectory: &isDirectory))
        XCTAssertFalse(isDirectory.boolValue)
        XCTAssertTrue(try locked._wsuCheckResourceIsReachable())
        XCTAssertFalse(manager._wsuFileExists(atPath: folder.path + "/none"))
        XCTAssertThrowsError(try folder.appendingPathComponent("none")._wsuCheckResourceIsReachable())

        // What it is, it still is: the same attributes under the same keys.
        for (url, known) in zip([locked, file], before) {
            let attributes = try manager._wsuAttributesOfItem(atPath: url.path)
            XCTAssertEqual(Set(attributes.keys), Set(known.keys), url.lastPathComponent)
            for key in [FileAttributeKey.size, .systemNumber, .systemFileNumber, .referenceCount, .ownerAccountID] {
                XCTAssertEqual(attributes[key] as? NSNumber, known[key] as? NSNumber, "\(key) of \(url.lastPathComponent)")
            }
            XCTAssertEqual(attributes[.type] as? FileAttributeType, known[.type] as? FileAttributeType)
            for key in [FileAttributeKey.modificationDate, .creationDate] {
                let now = try XCTUnwrap(attributes[key] as? Date), then = try XCTUnwrap(known[key] as? Date)
                XCTAssertEqual(now.timeIntervalSince(then), 0, accuracy: 0.001, "\(key) of \(url.lastPathComponent)")
            }
            XCTAssertEqual(attributes[.posixPermissions] as? NSNumber, 0)
        }
        XCTAssertEqual(code { _ = try self.manager._wsuAttributesOfItem(atPath: self.folder.path + "/none") }, .fileReadNoSuchFile)
    }

    /// An owner sets the dates of an item that may not be read.
    func testTheDatesOfAnItemThatMayNotBeReadCanBeSet() throws {
        let locked = try makeFolder("Locked"), file = try makeFile("locked.txt")
        let then = Date(timeIntervalSince1970: 1_700_000_000), before = Date(timeIntervalSince1970: 1_600_000_000)
        for url in [locked, file] {
            lock(url)
            try manager._wsuSetAttributes([.modificationDate: then], ofItemAtPath: url.path)
            var attributes = try manager._wsuAttributesOfItem(atPath: url.path)
            XCTAssertEqual(attributes[.modificationDate] as? Date, then, url.lastPathComponent)
            try manager._wsuSetAttributes([.creationDate: before], ofItemAtPath: url.path)
            attributes = try manager._wsuAttributesOfItem(atPath: url.path)
            XCTAssertEqual(attributes[.creationDate] as? Date, before, url.lastPathComponent)
            XCTAssertEqual(attributes[.modificationDate] as? Date, then, url.lastPathComponent)
        }
    }

    /// A folder whose mode withholds writing reads back as it was set, though
    /// the record of that is something written to it.
    func testAFoldersModeWithoutWritingReadsBack() throws {
        let closed = try makeFolder("Closed")
        try manager._wsuSetAttributes([.posixPermissions: 0o555], ofItemAtPath: closed.path)
        XCTAssertEqual(try manager._wsuAttributesOfItem(atPath: closed.path)[.posixPermissions] as? NSNumber, 0o555)
        XCTAssertThrowsError(try Data("x".utf8).write(to: closed.appendingPathComponent("new")))
        try manager._wsuCreateDirectory(atPath: folder.path + "/Made", withIntermediateDirectories: false, attributes: [.posixPermissions: 0o555])
        XCTAssertThrowsError(try Data("x".utf8).write(to: folder.appendingPathComponent("Made/new")))
        try manager._wsuSetAttributes([.posixPermissions: 0o755], ofItemAtPath: closed.path)
        try Data("x".utf8).write(to: closed.appendingPathComponent("new"))
    }

    // MARK: Enumerating

    /// Every item is given, a folder that may not be listed too; what the
    /// caller does to it before going on counts, as on a Mac.
    func testAnEnumerationGivesWhatMayNotBeReadAndListsItLater() throws {
        let locked = try makeFolder("a-locked")
        _ = try makeFile("a-locked/inner")
        _ = try makeFile("b.txt")
        lock(locked)

        var told: [String] = []
        XCTAssertEqual(names(manager._wsuEnumerator(at: folder, includingPropertiesForKeys: nil)), ["a-locked", "b.txt"])
        XCTAssertEqual(names(manager._wsuEnumerator(at: folder, includingPropertiesForKeys: nil, errorHandler: { url, error in
            told.append("\(url.lastPathComponent) \((error as NSError).code)")
            return true
        })), ["a-locked", "b.txt"])
        XCTAssertEqual(told, ["a-locked 257"])
        XCTAssertEqual(names(manager._wsuEnumerator(at: folder, includingPropertiesForKeys: nil, errorHandler: { _, _ in false })), ["a-locked"])

        var given: [String] = []
        for case let item as URL in try XCTUnwrap(manager._wsuEnumerator(at: folder, includingPropertiesForKeys: nil)) {
            given.append(item.lastPathComponent)
            XCTAssertEqual(_wsuChangeMode(ofItemAtPath: item.path, to: 0o755), 0)
        }
        XCTAssertEqual(given, ["a-locked", "inner", "b.txt"])
    }

    /// Of a tree that can be read, the items are Foundation's, each by the same URL.
    func testAnEnumerationGivesFoundationsItems() throws {
        _ = try makeFolder("one/two/three")
        _ = try makeFolder("Package.rtfd")
        for name in ["file", "one/file.txt", "one/two/three/deep", "Package.rtfd/TXT.rtf"] { _ = try makeFile(name) }
        for options: FileManager.DirectoryEnumerationOptions in [[], [.skipsSubdirectoryDescendants], [.skipsHiddenFiles]] {
            let ours = manager._wsuEnumerator(at: folder, includingPropertiesForKeys: nil, options: options)?.allObjects as? [URL]
            let foundations = manager.enumerator(at: folder, includingPropertiesForKeys: nil, options: options)?.allObjects as? [URL]
            XCTAssertEqual(ours?.map(\.absoluteString).sorted(), foundations?.map(\.absoluteString).sorted(), "\(options)")
        }
        let outside = manager._wsuEnumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsPackageDescendants])
        XCTAssertFalse(names(outside).contains("Package.rtfd/TXT.rtf"))

        // Levels, and a folder passed over.
        let items = try XCTUnwrap(manager._wsuEnumerator(at: folder, includingPropertiesForKeys: nil))
        var levels: [String: Int] = [:]
        while let item = items.nextObject() as? URL {
            levels[item.lastPathComponent] = items.level
            if item.lastPathComponent == "two" { items.skipDescendants() }
        }
        XCTAssertEqual(levels, ["one": 1, "two": 2, "file.txt": 2, "file": 1, "Package.rtfd": 1, "TXT.rtf": 2])

        // A folder that is not there is told to the handler.
        var told: [Int] = []
        let missing = manager._wsuEnumerator(at: folder.appendingPathComponent("none"), includingPropertiesForKeys: nil, errorHandler: { _, error in
            told.append((error as NSError).code)
            return true
        })
        XCTAssertNil(missing?.nextObject())
        XCTAssertEqual(told, [CocoaError.Code.fileReadNoSuchFile.rawValue])
    }

    // MARK: Removing

    /// A folder that holds something and may not be listed stops a removal,
    /// as on a Mac. (Foundation's own never returns.)
    func testAFolderThatMayNotBeListedStopsARemoval() throws {
        let locked = try makeFolder("Outer/Locked")
        _ = try makeFile("Outer/Locked/inner")
        _ = try makeFolder("Outer/Empty")
        lock(locked)
        lock(folder.appendingPathComponent("Outer/Empty"))
        let outer = folder.appendingPathComponent("Outer")
        XCTAssertEqual(code { try self.manager._wsuRemoveItem(at: outer) }, .fileWriteNoPermission)
        XCTAssertEqual(code { try self.manager._wsuRemoveItem(atPath: locked.path) }, .fileWriteNoPermission)
        XCTAssertTrue(manager._wsuFileExists(atPath: locked.path))
        lock(locked, 0o755)
        try manager._wsuRemoveItem(at: outer)
        XCTAssertFalse(manager._wsuFileExists(atPath: outer.path))
        XCTAssertEqual(code { try self.manager._wsuRemoveItem(at: outer) }, .fileNoSuchFile)
    }

    // MARK: Moving

    func testAMoveCanChangeTheCapitalsOfAName() throws {
        let file = try makeFile("Bracket.txt"), package = try makeFolder("Package.lad")
        _ = try makeFile("Package.lad/inner")
        try manager._wsuMoveItem(at: file, to: folder.appendingPathComponent("BRACKET.txt"))
        try manager._wsuMoveItem(atPath: package.path, toPath: folder.path + "/PACKAGE.LAD")
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: folder.path).sorted(), ["BRACKET.txt", "PACKAGE.LAD"])
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: package.path), ["inner"])
        XCTAssertEqual(code { try self.manager._wsuMoveItem(atPath: self.folder.path + "/None", toPath: self.folder.path + "/NONE") }, .fileNoSuchFile)

        // The spelling the disk keeps is the item's name, whatever the URL says.
        XCTAssertEqual(try file._wsuResourceValues(forKeys: [.nameKey]).name, "BRACKET.txt")
        let values = try package._wsuResourceValues(forKeys: [.nameKey, .isDirectoryKey])
        XCTAssertEqual(values.name, "PACKAGE.LAD")
        XCTAssertEqual(values.isDirectory, true)
        XCTAssertEqual(values._wsuAllValues[.nameKey] as? String, "PACKAGE.LAD")
    }

    /// Something in the way is said to be there, as on a Mac.
    func testAMoveOntoAnotherItemSaysThatItExists() throws {
        let file = try makeFile("file"), other = try makeFile("other", "other"), holder = try makeFolder("folder")
        for (source, destination) in [(file, other), (file, holder), (holder, file), (file, file)] {
            XCTAssertEqual(code { try self.manager._wsuMoveItem(at: source, to: destination) }, .fileWriteFileExists)
            XCTAssertEqual(code { try self.manager._wsuMoveItem(atPath: source.path, toPath: destination.path) }, .fileWriteFileExists)
        }
        XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "other")
        XCTAssertEqual(code { try self.manager._wsuMoveItem(at: self.folder.appendingPathComponent("none"), to: other) }, .fileNoSuchFile)
    }
}
