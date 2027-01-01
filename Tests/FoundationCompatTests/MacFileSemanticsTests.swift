@testable import FoundationCompat
import Synchronization
import WinSDK
import WSUDarwin
import XCTest

// The rest of a Mac's file and run-loop semantics: Docs/mac-file-semantics.md.
// The pins, as app code reaches them, are checked in
// Overlay/StandardTests/MacFileSemanticsPinsTests.swift. Every test works in a
// folder of its own in the temporary directory, removed afterwards.

/// A file opened with `FileHandle` can be removed and renamed while it is
/// held, as on a Mac.
final class FileHandleSharingTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = try Probe.makeFolder("FileHandleSharing")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the test's folder could not be removed")
    }

    private func file(_ name: String, _ text: String = "contents") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private enum Use { case reading, writing, updating }

    private let openers: [(String, Use, (URL) throws -> FileHandle?)] = [
        ("forReadingAtPath", .reading, { FileHandle(_wsuForReadingAtPath: $0.path) }),
        ("forWritingAtPath", .writing, { FileHandle(_wsuForWritingAtPath: $0.path) }),
        ("forUpdatingAtPath", .updating, { FileHandle(_wsuForUpdatingAtPath: $0.path) }),
        ("forReadingFrom", .reading, { try FileHandle(_wsuForReadingFrom: $0) }),
        ("forWritingTo", .writing, { try FileHandle(_wsuForWritingTo: $0) }),
        ("forUpdating", .updating, { try FileHandle(_wsuForUpdating: $0) }),
    ]

    func testAFileHeldByEachInitialiserIsRenamedAndRemovedWhileTheHolderKeepsIt() throws {
        for (name, use, open) in openers {
            let url = try file(name + ".txt")
            let before = _wsuOpenDescriptorCount()
            let handle = try XCTUnwrap(open(url), name)
            XCTAssertEqual(_wsuOpenDescriptorCount(), before, "\(name): the file handle is the file's one owner")

            let moved = folder.appendingPathComponent(name + ".moved")
            XCTAssertNoThrow(try FileManager.default.moveItem(at: url, to: moved), name)
            XCTAssertNoThrow(try FileManager.default.removeItem(at: moved), name)
            XCTAssertFalse(FileManager.default.fileExists(atPath: moved.path), name)

            // The holder still has its file, as on a Mac.
            switch use {
            case .reading:
                XCTAssertEqual(try handle.readToEnd(), Data("contents".utf8), name)
            case .writing:
                XCTAssertNoThrow(try handle.write(contentsOf: Data("more".utf8)), name)
            case .updating:
                XCTAssertEqual(try handle.readToEnd(), Data("contents".utf8), name)
                XCTAssertNoThrow(try handle.write(contentsOf: Data("more".utf8)), name)
            }
            // A descriptor for it, as Mac code asks.
            let descriptor = _wsuFileDescriptor(of: handle)
            var status = WSUDarwin.stat()
            XCTAssertEqual(WSUDarwin.fstat(descriptor, &status), 0, name)
            XCTAssertEqual(status.st_nlink, 0, "\(name): a removed file has no links")
            try _wsuClose(handle)
        }
    }

    func testAnotherProgramMayRemoveAFileTheAppHolds() throws {
        let url = try file("held.txt")
        let handle = try FileHandle(_wsuForReadingFrom: url)
        defer { try? handle.close() }
        // Sharing is a matter of the handles, not of the process: Win32's own call, as any program makes it.
        XCTAssertTrue(DeleteFileW(Array(Probe.windows(url).utf16) + [0]), "error \(GetLastError())")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try handle.readToEnd(), Data("contents".utf8))
    }

    func testAFolderHoldingAnOpenLogIsRemoved() throws {
        // As LAD removes a build folder whose worker's log it still holds.
        let build = folder.appendingPathComponent("LAD-build")
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: false)
        let log = build.appendingPathComponent("stderr.log")
        XCTAssertTrue(FileManager.default.createFile(atPath: log.path, contents: nil))
        let handle = try FileHandle(_wsuForWritingTo: log)
        defer { try? handle.close() }
        try handle.write(contentsOf: Data("still writing".utf8))
        XCTAssertNoThrow(try FileManager.default.removeItem(at: build))
        XCTAssertFalse(FileManager.default.fileExists(atPath: build.path))
        XCTAssertNoThrow(try handle.write(contentsOf: Data(" after".utf8)))
    }

    func testWindowsFoundationAloneRefusesWhatThePathFormsHold() throws {
        // What the initialisers are for: Foundation's own do not share deletion.
        let url = try file("foundation.txt")
        let handle = try XCTUnwrap(FileHandle(forReadingAtPath: url.path))
        defer { try? handle.close() }
        XCTAssertThrowsError(try FileManager.default.removeItem(at: url))
    }

    func testWhatCannotBeOpenedFailsAsFoundationFails() throws {
        let missing = folder.appendingPathComponent("missing.txt")
        XCTAssertNil(FileHandle(_wsuForReadingAtPath: missing.path))
        XCTAssertNil(FileHandle(_wsuForWritingAtPath: missing.path))
        XCTAssertNil(FileHandle(_wsuForUpdatingAtPath: missing.path))
        let pairs: [(() throws -> FileHandle, () throws -> FileHandle)] = [
            ({ try FileHandle(_wsuForReadingFrom: missing) }, { try FileHandle(forReadingFrom: missing) }),
            ({ try FileHandle(_wsuForWritingTo: missing) }, { try FileHandle(forWritingTo: missing) }),
            ({ try FileHandle(_wsuForUpdating: missing) }, { try FileHandle(forUpdating: missing) }),
        ]
        for (ours, foundations) in pairs {
            var expected: NSError?
            XCTAssertThrowsError(try foundations()) { expected = $0 as NSError }
            XCTAssertThrowsError(try ours()) { error in
                XCTAssertEqual((error as NSError).domain, expected?.domain)
                XCTAssertEqual((error as NSError).code, expected?.code)
            }
        }
        // Nothing was created.
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testAFolderOpensForReadingAsOnAMac() throws {
        let handle = try XCTUnwrap(FileHandle(_wsuForReadingAtPath: folder.path))
        try handle.close()
        XCTAssertNil(FileHandle(_wsuForWritingAtPath: folder.path), "a folder does not open for writing")
    }

    func testAFIFOIsLeftToFoundation() throws {
        let fifo = folder.appendingPathComponent("fifo")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        // Opening its marker for reading through WSUDarwin would end its one conversation.
        let handle = try XCTUnwrap(FileHandle(_wsuForReadingAtPath: fifo.path))
        try handle.close()
        XCTAssertEqual(WSUDarwin.unlinkat(AT_FDCWD, fifo.path, 0), 0)
    }
}

/// `FileManager.replaceItemAt(_:withItemAt:backupItemName:options:)`, from Apple's documentation.
final class ItemReplacementTests: XCTestCase {
    private var folder: URL!
    private let manager = FileManager.default

    override func setUpWithError() throws {
        folder = try Probe.makeFolder("ItemReplacement")
    }

    override func tearDownWithError() throws {
        try? manager.removeItem(at: folder)
        XCTAssertFalse(manager.fileExists(atPath: folder.path), "the test's folder could not be removed")
    }

    private func write(_ name: String, _ text: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func directory(_ name: String, holding files: [String: String]) throws -> URL {
        let url = folder.appendingPathComponent(name, isDirectory: true)
        try manager.createDirectory(at: url, withIntermediateDirectories: false)
        for (file, text) in files { try Data(text.utf8).write(to: url.appendingPathComponent(file)) }
        return url
    }

    private func text(_ url: URL) throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }

    private func names() throws -> [String] { try manager.contentsOfDirectory(atPath: folder.path).sorted() }

    private func identity(_ url: URL) -> UInt64 {
        var status = WSUDarwin.stat()
        XCTAssertEqual(lstat(url.path, &status), 0)
        return status.st_ino
    }

    private func setAttribute(_ url: URL, _ name: String, _ value: String) {
        let bytes = Array(value.utf8)
        XCTAssertEqual(bytes.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, $0.count, 0, 0) }, 0)
    }

    private func attribute(_ url: URL, _ name: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: 256)
        let count = buffer.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, $0.count, 0, 0) }
        return count < 0 ? nil : String(decoding: buffer[..<count], as: UTF8.self)
    }

    func testAFileByAFileWithTheNewMetadataIsOneRename() throws {
        let original = try write("Original.txt", "old"), new = try write("New.txt", "new")
        let newIdentity = identity(new)
        let result = try manager._wsuReplaceItemAt(original, withItemAt: new, options: .usingNewMetadataOnly)
        XCTAssertEqual(result, original)
        XCTAssertEqual(try text(original), "new")
        XCTAssertEqual(identity(original), newIdentity, "the new file itself took the name")
        XCTAssertEqual(try names(), ["Original.txt"])
    }

    func testAFileHeldOpenIsReplacedAndItsHolderKeepsTheOldContents() throws {
        let original = try write("Original.txt", "old"), new = try write("New.txt", "new")
        let holder = try FileHandle(_wsuForReadingFrom: original)
        defer { try? holder.close() }
        _ = try manager._wsuReplaceItemAt(original, withItemAt: new, options: .usingNewMetadataOnly)
        XCTAssertEqual(try text(original), "new")
        XCTAssertEqual(try holder.readToEnd(), Data("old".utf8))
        // And with the original's metadata kept, through ReplaceFileW.
        let newer = try write("Newer.txt", "newer")
        let second = try FileHandle(_wsuForReadingFrom: original)
        defer { try? second.close() }
        _ = try manager._wsuReplaceItemAt(original, withItemAt: newer)
        XCTAssertEqual(try text(original), "newer")
        XCTAssertEqual(try names(), ["Original.txt"])
    }

    func testByDefaultTheOriginalsCreationDateAndAttributesCarryOver() throws {
        for (label, makeOriginal, makeNew) in [
            ("file by file", { try self.write("O-\(UUID().uuidString.prefix(4))", "old") }, { try self.write("N-\(UUID().uuidString.prefix(4))", "new") }),
            ("folder by folder", { try self.directory("O-\(UUID().uuidString.prefix(4))", holding: ["a": "old"]) },
             { try self.directory("N-\(UUID().uuidString.prefix(4))", holding: ["a": "new"]) }),
            ("file by folder", { try self.write("O-\(UUID().uuidString.prefix(4))", "old") },
             { try self.directory("N-\(UUID().uuidString.prefix(4))", holding: ["a": "new"]) }),
        ] as [(String, () throws -> URL, () throws -> URL)] {
            let original = try makeOriginal()
            setAttribute(original, "com.apple.FinderInfo", "label and color")
            let created = try XCTUnwrap(manager.attributesOfItem(atPath: original.path)[.creationDate] as? Date)
            Thread.sleep(forTimeInterval: 0.05)
            let new = try makeNew()
            setAttribute(new, "kept", "the new item's own")
            _ = try manager._wsuReplaceItemAt(original, withItemAt: new)
            XCTAssertEqual(attribute(original, "com.apple.FinderInfo"), "label and color", label)
            XCTAssertEqual(attribute(original, "kept"), "the new item's own", label)
            let now = try XCTUnwrap(manager.attributesOfItem(atPath: original.path)[.creationDate] as? Date)
            XCTAssertEqual(now.timeIntervalSince1970, created.timeIntervalSince1970, accuracy: 0.001, label)
            try manager.removeItem(at: original)
        }
    }

    func testWithTheNewMetadataOnlyNothingCarriesOver() throws {
        for newIsFolder in [false, true] {
            let original = try write("Original-\(newIsFolder)", "old")
            setAttribute(original, "com.apple.FinderInfo", "label and color")
            let new = newIsFolder ? try directory("New-\(newIsFolder)", holding: ["a": "new"]) : try write("New-\(newIsFolder)", "new")
            _ = try manager._wsuReplaceItemAt(original, withItemAt: new, options: .usingNewMetadataOnly)
            XCTAssertNil(attribute(original, "com.apple.FinderInfo"))
            try manager.removeItem(at: original)
        }
    }

    func testAFileByAPackageAndBackAsLADMigrates() throws {
        // LAD's ProjectDevelopmentMigrationTests.testAtomicReplacementSupportsLegacyFilesPackagesAndRollback.
        let original = folder.appendingPathComponent("Original.lad")
        let package = folder.appendingPathComponent("Staged.lad", isDirectory: true)
        let rollback = folder.appendingPathComponent("Rollback.lad.zip")
        try Data("original archive bytes".utf8).write(to: original)
        try Data("original archive bytes".utf8).write(to: rollback)
        try manager.createDirectory(at: package, withIntermediateDirectories: false)
        try Data("manifest".utf8).write(to: package.appendingPathComponent("project.json"))

        let packaged = try XCTUnwrap(manager._wsuReplaceItemAt(original, withItemAt: package, options: .usingNewMetadataOnly))
        XCTAssertTrue(packaged.hasDirectoryPath, "the item there now is a directory")
        XCTAssertEqual(packaged.standardizedFileURL.path, original.standardizedFileURL.path)
        XCTAssertEqual(try text(original.appendingPathComponent("project.json")), "manifest")
        let restored = try XCTUnwrap(manager._wsuReplaceItemAt(original, withItemAt: rollback, options: .usingNewMetadataOnly))
        XCTAssertEqual(restored, original)
        XCTAssertEqual(try text(original), "original archive bytes")
        XCTAssertEqual(try names(), ["Original.lad"])
    }

    func testAFolderByAFolder() throws {
        // A folder with something in it.
        let full = try directory("Full", holding: ["a": "old"]), replacement = try directory("Replacement", holding: ["b": "new"])
        _ = try manager._wsuReplaceItemAt(full, withItemAt: replacement, options: .usingNewMetadataOnly)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: full.path), ["b"])
        // An empty folder, replaced in one step.
        let empty = try directory("Empty", holding: [:]), other = try directory("Other", holding: ["c": "new"])
        let otherIdentity = identity(other)
        _ = try manager._wsuReplaceItemAt(empty, withItemAt: other, options: .usingNewMetadataOnly)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: empty.path), ["c"])
        XCTAssertEqual(identity(empty), otherIdentity)
        XCTAssertEqual(try names(), ["Empty", "Full"])
    }

    func testABackupIsKeptOnlyWhenAsked() throws {
        for (label, isFolder, keepsMetadata) in [("file", false, false), ("file, metadata kept", false, true), ("folder", true, false)] {
            for keep in [false, true] {
                let original = isFolder ? try directory("Original", holding: ["a": "old"]) : try write("Original", "old")
                let new = isFolder ? try directory("New", holding: ["a": "new"]) : try write("New", "new")
                // Whatever has the backup's name already goes.
                _ = try write("Original.backup", "in the way")
                var options: FileManager.ItemReplacementOptions = keepsMetadata ? [] : .usingNewMetadataOnly
                if keep { options.insert(.withoutDeletingBackupItem) }
                _ = try manager._wsuReplaceItemAt(original, withItemAt: new, backupItemName: "Original.backup", options: options)
                let readable = isFolder ? original.appendingPathComponent("a") : original
                XCTAssertEqual(try text(readable), "new", label)
                let backup = folder.appendingPathComponent("Original.backup")
                if keep {
                    XCTAssertEqual(try text(isFolder ? backup.appendingPathComponent("a") : backup), "old", "\(label): the backup is the original")
                    XCTAssertEqual(try names(), ["Original", "Original.backup"], label)
                } else {
                    XCTAssertEqual(try names(), ["Original"], "\(label): the backup is removed after success")
                }
                for name in try names() { try manager.removeItem(at: folder.appendingPathComponent(name)) }
            }
        }
    }

    func testAMissingItemIsNoSuchFileAndChangesNothing() throws {
        let present = try write("Present", "here"), absent = folder.appendingPathComponent("Absent")
        XCTAssertThrowsError(try manager._wsuReplaceItemAt(absent, withItemAt: present)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileNoSuchFile)
            XCTAssertEqual((error as? CocoaError)?.userInfo[NSURLErrorKey] as? URL, absent)
            XCTAssertEqual(((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)?.code, Int(WSUDarwin.ENOENT))
        }
        XCTAssertThrowsError(try manager._wsuReplaceItemAt(present, withItemAt: absent)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileNoSuchFile)
        }
        XCTAssertEqual(try text(present), "here")
        XCTAssertEqual(try names(), ["Present"])
    }

    func testAFailedReplacementPutsTheOriginalBack() throws {
        // The new item is held by a handle that does not share deletion, so
        // it cannot be renamed: the original, set aside first, goes back.
        let original = try directory("Original", holding: ["a": "old"])
        let new = try write("New", "new")
        let holder = try XCTUnwrap(FileHandle(forReadingAtPath: new.path))
        defer { try? holder.close() }
        XCTAssertThrowsError(try manager._wsuReplaceItemAt(original, withItemAt: new, options: .usingNewMetadataOnly)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteNoPermission)
            XCTAssertNil((error as NSError).userInfo[NSFileOriginalItemLocationKey])
        }
        XCTAssertEqual(try text(original.appendingPathComponent("a")), "old")
        XCTAssertEqual(try names(), ["New", "Original"])
        // A file original, too.
        let file = try write("File", "old")
        XCTAssertThrowsError(try manager._wsuReplaceItemAt(file, withItemAt: new, options: .usingNewMetadataOnly))
        XCTAssertThrowsError(try manager._wsuReplaceItemAt(file, withItemAt: new))
        XCTAssertEqual(try text(file), "old")
        XCTAssertEqual(try names(), ["File", "New", "Original"])
    }

    /// The original's folder never shows what is unfinished: an original that
    /// cannot be removed once it is replaced is left where the new item was.
    func testAnOriginalIsSetAsideWhereTheNewItemWas() throws {
        let original = try directory("Original", holding: ["a": "old"]), locked = original.appendingPathComponent("Locked")
        try manager.createDirectory(at: locked, withIntermediateDirectories: false)
        try Data("inner".utf8).write(to: locked.appendingPathComponent("inner"))
        XCTAssertEqual(_wsuChangeMode(ofItemAtPath: locked.path, to: 0), 0)

        let elsewhere = try Probe.makeFolder("ItemReplacementStaging"), new = elsewhere.appendingPathComponent("Original", isDirectory: true)
        defer { try? manager.removeItem(at: elsewhere) }
        try manager.createDirectory(at: new, withIntermediateDirectories: false)
        try Data("new".utf8).write(to: new.appendingPathComponent("a"))

        _ = try manager._wsuReplaceItemAt(original, withItemAt: new, options: .usingNewMetadataOnly)
        XCTAssertEqual(try text(original.appendingPathComponent("a")), "new")
        XCTAssertEqual(try names(), ["Original"])
        let left = try manager.contentsOfDirectory(atPath: elsewhere.path)
        XCTAssertEqual(left.count, 1)
        XCTAssertTrue(try XCTUnwrap(left.first).hasPrefix(".Original.wsu-replaced-"))
        XCTAssertEqual(_wsuChangeMode(ofItemAtPath: elsewhere.path + "/\(left.first ?? "")/Locked", to: 0o755), 0)
    }

    /// What is left if the program ends between the two renames a package is
    /// replaced by: the whole original, in its own place or, without a
    /// transaction, beside it, and never in the folder of the new item alone.
    func testAnEndInTheMiddleOfAReplacementLosesNothing() throws {
        let elsewhere = try Probe.makeFolder("ItemReplacementStaging")
        defer { try? manager.removeItem(at: elsewhere) }
        let folder = folder!
        for hasNoTransactions in [false, true] {
            for backupName in [nil, "Backup"] {
                let original = try directory("Original", holding: ["a": "old"])
                let new = elsewhere.appendingPathComponent("Original", isDirectory: true)
                try manager.createDirectory(at: new, withIntermediateDirectories: false)
                try Data("new".utf8).write(to: new.appendingPathComponent("a"))
                let seen = Mutex<[String]>([])
                try ReplacementSeam.$hasNoTransactions.withValue(hasNoTransactions) {
                    try ReplacementSeam.$betweenRenames.withValue({
                        seen.withLock { $0 = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }
                        return false
                    }) {
                        XCTAssertThrowsError(try manager._wsuReplaceItemAt(
                            original, withItemAt: new, backupItemName: backupName, options: .usingNewMetadataOnly)) { XCTAssertTrue($0 is ReplacementSeam.Ended, "\($0)") }
                    }
                }
                let names = try names()
                XCTAssertEqual(names, seen.withLock { $0 })
                XCTAssertEqual(names.count, 1)
                let kept = try XCTUnwrap(names.first)
                if !hasNoTransactions {
                    XCTAssertEqual(kept, "Original")
                } else if let backupName {
                    XCTAssertEqual(kept, backupName)
                } else {
                    XCTAssertTrue(kept.hasPrefix(".Original.wsu-replaced-"), kept)
                }
                XCTAssertEqual(try text(folder.appendingPathComponent(kept).appendingPathComponent("a")), "old")
                XCTAssertEqual(try manager.contentsOfDirectory(atPath: elsewhere.path), ["Original"])
                XCTAssertEqual(try text(new.appendingPathComponent("a")), "new")

                // The next one goes through from there.
                if kept != "Original" { try manager.moveItem(at: folder.appendingPathComponent(kept), to: original) }
                try ReplacementSeam.$hasNoTransactions.withValue(hasNoTransactions) {
                    _ = try manager._wsuReplaceItemAt(original, withItemAt: new, backupItemName: backupName, options: .usingNewMetadataOnly)
                }
                XCTAssertEqual(try text(original.appendingPathComponent("a")), "new")
                XCTAssertEqual(try self.names(), ["Original"])
                XCTAssertEqual(try manager.contentsOfDirectory(atPath: elsewhere.path), [])
                try manager.removeItem(at: original)
            }
        }
    }

    /// Without transactions the failures end as they do with them.
    func testAFailedReplacementWithoutATransactionPutsTheOriginalBack() throws {
        try ReplacementSeam.$hasNoTransactions.withValue(true) { try testAFailedReplacementPutsTheOriginalBack() }
    }

    /// An original whose folder takes no new items stays where it is: what is
    /// moved out of such a folder cannot be put back.
    func testNothingIsReplacedInAFolderThatMayNotBeWritten() throws {
        let closed = try directory("Closed", holding: ["file": "old"]), package = closed.appendingPathComponent("Package", isDirectory: true)
        try manager.createDirectory(at: package, withIntermediateDirectories: false)
        try Data("old".utf8).write(to: package.appendingPathComponent("a"))
        defer { _ = _wsuChangeMode(ofItemAtPath: closed.path, to: 0o755) }
        for mode: mode_t in [0o555, 0o500] {
            XCTAssertEqual(_wsuChangeMode(ofItemAtPath: closed.path, to: mode), 0)
            for original in [package, closed.appendingPathComponent("file")] {
                for options: FileManager.ItemReplacementOptions in [[], .usingNewMetadataOnly] {
                    let new = try directory("New", holding: ["a": "new"])
                    XCTAssertThrowsError(try manager._wsuReplaceItemAt(original, withItemAt: new, options: options)) { error in
                        XCTAssertEqual((error as? CocoaError)?.code, .fileWriteNoPermission)
                        XCTAssertNil((error as NSError).userInfo[NSFileOriginalItemLocationKey])
                    }
                    try manager.removeItem(at: new)
                }
            }
            XCTAssertEqual(try manager.contentsOfDirectory(atPath: closed.path).sorted(), ["Package", "file"])
            XCTAssertEqual(try text(package.appendingPathComponent("a")), "old")
            XCTAssertEqual(try text(closed.appendingPathComponent("file")), "old")
        }
    }

    /// Gives a folder a list that lets its owner do all but `rights`, which
    /// it denies for the folder itself and not for what is inside.
    private func deny(_ rights: Int32, in url: URL) throws {
        let text = "D:P(D;;0x\(String(rights, radix: 16));;;WD)(A;OICI;FA;;;OW)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)"
        var descriptor: PSECURITY_DESCRIPTOR?, list: PACL?
        var present = WindowsBool(false), defaulted = WindowsBool(false)
        XCTAssertTrue(text.withCString(encodedAs: UTF16.self) { ConvertStringSecurityDescriptorToSecurityDescriptorW($0, 1, &descriptor, nil) })
        defer { LocalFree(descriptor) }
        XCTAssertTrue(GetSecurityDescriptorDacl(descriptor, &present, &list, &defaulted))
        var name = Array(Probe.windows(url).utf16) + [0]
        let code = SetNamedSecurityInfoW(&name, SE_FILE_OBJECT, DWORD(DACL_SECURITY_INFORMATION) | 0x8000_0000, nil, nil, list, nil)
        XCTAssertEqual(code, DWORD(ERROR_SUCCESS))
    }

    /// A folder that takes files and no folders, or folders and no files: an
    /// item is replaced where items of its kind may be added.
    func testAFolderIsAskedOnlyForTheRightTheItemNeeds() throws {
        let place = try directory("Place", holding: ["file": "old", "new": "new", "newer": "newer"])
        for name in ["Package", "NewPackage", "NewerPackage"] {
            let package = place.appendingPathComponent(name, isDirectory: true)
            try manager.createDirectory(at: package, withIntermediateDirectories: false)
            try Data(name.utf8).write(to: package.appendingPathComponent("a"))
        }
        let file = place.appendingPathComponent("file"), package = place.appendingPathComponent("Package", isDirectory: true)
        let refused: (any Error) -> Void = { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteNoPermission) }

        try deny(FILE_ADD_SUBDIRECTORY, in: place)
        _ = try manager._wsuReplaceItemAt(file, withItemAt: place.appendingPathComponent("new"))
        XCTAssertEqual(try text(file), "new")
        _ = try manager._wsuReplaceItemAt(file, withItemAt: place.appendingPathComponent("newer"), options: .usingNewMetadataOnly)
        XCTAssertEqual(try text(file), "newer")
        XCTAssertThrowsError(try manager._wsuReplaceItemAt(package, withItemAt: place.appendingPathComponent("NewPackage", isDirectory: true)), "", refused)
        XCTAssertEqual(try text(package.appendingPathComponent("a")), "Package")

        try deny(FILE_ADD_FILE, in: place)
        _ = try manager._wsuReplaceItemAt(package, withItemAt: place.appendingPathComponent("NewPackage", isDirectory: true))
        XCTAssertEqual(try text(package.appendingPathComponent("a")), "NewPackage")
        _ = try manager._wsuReplaceItemAt(package, withItemAt: place.appendingPathComponent("NewerPackage", isDirectory: true), options: .usingNewMetadataOnly)
        XCTAssertEqual(try text(package.appendingPathComponent("a")), "NewerPackage")
        // A folder takes the file's place, and the file could not be put back.
        let last = try directory("Last", holding: ["a": "last"])
        XCTAssertThrowsError(try manager._wsuReplaceItemAt(file, withItemAt: last), "", refused)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: place.path).sorted(), ["Package", "file"])
    }

    /// A directory that may not be written keeps its parent: an item from
    /// another folder does not take its place, one from its own does.
    func testADirectoryThatMayNotBeWrittenStaysInItsFolder() throws {
        let original = try directory("Original", holding: ["a": "old"]), staging = try directory("Staging", holding: [:])
        defer { _ = _wsuChangeMode(ofItemAtPath: original.path, to: 0o755) }
        let new = staging.appendingPathComponent("Original", isDirectory: true)
        try manager.createDirectory(at: new, withIntermediateDirectories: false)
        try Data("new".utf8).write(to: new.appendingPathComponent("a"))

        XCTAssertEqual(_wsuChangeMode(ofItemAtPath: original.path, to: 0o555), 0)
        for options: FileManager.ItemReplacementOptions in [[], .usingNewMetadataOnly] {
            XCTAssertThrowsError(try manager._wsuReplaceItemAt(original, withItemAt: new, options: options)) { error in
                XCTAssertEqual((error as? CocoaError)?.code, .fileWriteNoPermission)
            }
            XCTAssertEqual(try text(original.appendingPathComponent("a")), "old")
            XCTAssertEqual(try text(new.appendingPathComponent("a")), "new")
        }
        XCTAssertEqual(try names(), ["Original", "Staging"])
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: staging.path), ["Original"])

        let beside = try directory("Beside", holding: ["a": "beside"])
        _ = try manager._wsuReplaceItemAt(original, withItemAt: beside, options: .usingNewMetadataOnly)
        XCTAssertEqual(try text(original.appendingPathComponent("a")), "beside")
        _ = try manager._wsuReplaceItemAt(original, withItemAt: new, options: .usingNewMetadataOnly)
        XCTAssertEqual(try text(original.appendingPathComponent("a")), "new")
        XCTAssertEqual(try names(), ["Original", "Staging"])
    }

    func testWhatIsNotAFileURLOrAFileNameIsRefused() throws {
        let original = try write("Original", "old"), new = try write("New", "new")
        XCTAssertThrowsError(try manager._wsuReplaceItemAt(URL(string: "https://example.com/x")!, withItemAt: new)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteUnsupportedScheme)
        }
        XCTAssertThrowsError(try manager._wsuReplaceItemAt(original, withItemAt: new, backupItemName: "sub/backup")) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteInvalidFileName)
        }
        XCTAssertEqual(try names(), ["New", "Original"])
    }

    func testAPathInAMacsTmp() throws {
        // A Mac's /tmp is the user's temporary folder, where the test's own folder is.
        let original = URL(fileURLWithPath: "/tmp/" + folder.lastPathComponent + "/Original")
        let new = URL(fileURLWithPath: "/tmp/" + folder.lastPathComponent + "/New")
        _ = try write("Original", "old")
        _ = try write("New", "new")
        XCTAssertEqual(try manager._wsuReplaceItemAt(original, withItemAt: new, options: .usingNewMetadataOnly), original)
        XCTAssertEqual(try text(folder.appendingPathComponent("Original")), "new")
    }
}

/// AppKit's event-tracking and modal-panel modes, run as the default mode.
final class RunLoopModeForwardingTests: XCTestCase {
    private let tracking = RunLoop.Mode("NSEventTrackingRunLoopMode")
    private let modal = RunLoop.Mode("NSModalPanelRunLoopMode")

    /// Runs `body` with a repeating timer added for `mode`, and gives how often it fired.
    private func firing(addedFor mode: RunLoop.Mode, _ body: () -> Void) -> Int {
        final class Count: @unchecked Sendable { var value = 0 }
        let count = Count()
        let timer = Timer(timeInterval: 0.01, repeats: true) { _ in count.value += 1 }
        RunLoop.current._wsuAdd(timer, forMode: mode)
        defer { timer.invalidate() }
        body()
        return count.value
    }

    func testACommonTimerFiresWhileTheLoopRunsInEitherMode() {
        for mode in [tracking, modal] {
            var ran = false
            let fired = firing(addedFor: .common) { ran = RunLoop.current._wsuRun(mode: mode, before: Date(timeIntervalSinceNow: 0.1)) }
            XCTAssertTrue(ran, mode.rawValue)
            XCTAssertGreaterThan(fired, 0, mode.rawValue)
        }
        // Foundation alone: nothing runs.
        let fired = firing(addedFor: .common) { XCTAssertFalse(RunLoop.current.run(mode: tracking, before: Date(timeIntervalSinceNow: 0.1))) }
        XCTAssertEqual(fired, 0)
    }

    func testTheDocumentedDifferences() {
        // What was added for the default mode alone fires during tracking too.
        XCTAssertGreaterThan(firing(addedFor: .default) { _ = RunLoop.current._wsuRun(mode: tracking, before: Date(timeIntervalSinceNow: 0.1)) }, 0)
        // What was added for tracking alone fires in the default mode too.
        XCTAssertGreaterThan(firing(addedFor: tracking) { _ = RunLoop.current._wsuRun(mode: .default, before: Date(timeIntervalSinceNow: 0.1)) }, 0)
        // Another mode is as Foundation has it.
        let other = RunLoop.Mode("WSUOtherMode")
        XCTAssertEqual(firing(addedFor: .common) { XCTAssertFalse(RunLoop.current._wsuRun(mode: other, before: Date(timeIntervalSinceNow: 0.05))) }, 0)
    }

    func testObserversHearThatAPassBeginsAndIsOver() {
        var heard: [CFRunLoopActivity] = []
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, true, 0) { heard.append($1) }
        CFRunLoopAddObserver(CFRunLoopGetCurrent(), observer, .commonModes)
        defer { CFRunLoopObserverInvalidate(observer) }
        _ = RunLoop.current._wsuRun(mode: tracking, before: Date())
        XCTAssertEqual(heard, [.entry, .beforeTimers, .beforeSources, .exit])
        RunLoop.current._wsuAcceptInput(forMode: .default, before: Date())
        XCTAssertEqual(heard.count, 8)
    }

    func testCurrentModeIsTheOneAskedFor() {
        final class Seen: @unchecked Sendable { var outer: RunLoop.Mode?; var nested: RunLoop.Mode?; var after: RunLoop.Mode? }
        let seen = Seen()
        let loop = RunLoop.current
        XCTAssertNil(loop._wsuCurrentMode)
        let timer = Timer(timeInterval: 0.01, repeats: false) { _ in
            let loop = RunLoop.current
            seen.outer = loop._wsuCurrentMode
            let inner = Timer(timeInterval: 0.01, repeats: false) { _ in seen.nested = RunLoop.current._wsuCurrentMode }
            loop._wsuAdd(inner, forMode: .default)
            _ = loop._wsuRun(mode: .default, before: Date(timeIntervalSinceNow: 0.2))
            seen.after = loop._wsuCurrentMode
        }
        loop._wsuAdd(timer, forMode: .common)
        let deadline = Date(timeIntervalSinceNow: 2)
        while seen.after == nil, Date() < deadline { _ = loop._wsuRun(mode: tracking, before: Date(timeIntervalSinceNow: 0.05)) }
        XCTAssertEqual(seen.outer, tracking)
        XCTAssertEqual(seen.nested, .default)
        XCTAssertEqual(seen.after, tracking)
        XCTAssertNil(loop._wsuCurrentMode)
    }

    func testAcceptInputLimitDateAndPerform() {
        // acceptInput, which Apple's Foundation gives a mode.
        XCTAssertGreaterThan(firing(addedFor: .common) {
            let deadline = Date(timeIntervalSinceNow: 0.2)
            while Date() < deadline { RunLoop.current._wsuAcceptInput(forMode: modal, before: Date(timeIntervalSinceNow: 0.05)) }
        }, 0)
        // limitDate: a pass in the default mode, which has a timer.
        let timer = Timer(timeInterval: 30, repeats: false) { _ in }
        RunLoop.current._wsuAdd(timer, forMode: .default)
        XCTAssertNotNil(RunLoop.current._wsuLimitDate(forMode: tracking))
        timer.invalidate()
        // perform(inModes:) for tracking alone runs in the default mode.
        final class Flag: @unchecked Sendable { var value = false }
        let done = Flag()
        RunLoop.current._wsuPerform(inModes: [tracking, modal]) { done.value = true }
        let deadline = Date(timeIntervalSinceNow: 1)
        while !done.value, Date() < deadline { _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) }
        XCTAssertTrue(done.value)
    }
}
