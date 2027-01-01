import Dispatch
@testable import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

// Paths past MAX_PATH, moves and removals Windows refuses for a moment, and a
// home directory fixed by the environment: Docs/mac-file-semantics.md, "Long
// paths", "Refused for a moment" and "A home directory fixed by the
// environment". The pins, as app code reaches them, are checked in
// Overlay/StandardTests/MacFileSemanticsPinsTests.swift. Every test works in a
// folder of its own in the temporary directory, removed afterwards.

/// Foundation's members that fail past MAX_PATH, as FoundationCompat gives
/// them to the pins.
final class LongPathFoundationTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = try Probe.makeFolder("LongPaths")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the test's folder could not be removed")
    }

    /// A folder whose path is about `length` characters long, and a file in it.
    private func deep(_ length: Int) throws -> (folder: URL, file: URL) {
        var url = folder.appendingPathComponent("\(length)")
        while url.path.count < length - 65 { url.appendPathComponent(String(repeating: "d", count: 40)) }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let file = url.appendingPathComponent(String(repeating: "f", count: 60) + ".json")
        try Data("hello".utf8).write(to: file, options: .atomic)
        return (url, file)
    }

    func testFileHandlesOpenPastMaxPath() throws {
        for length in [300, 1000] {
            let (_, file) = try deep(length)
            let reading = try FileHandle(_wsuForReadingFrom: file)
            XCTAssertEqual(try reading.readToEnd(), Data("hello".utf8))
            try reading.close()
            let writing = try FileHandle(_wsuForWritingTo: file)
            try writing.seekToEnd()
            try writing.write(contentsOf: Data(" world".utf8))
            try writing.synchronize()
            try writing.close()
            let updating = try FileHandle(_wsuForUpdating: file)
            XCTAssertEqual(try updating.readToEnd(), Data("hello world".utf8))
            try updating.close()
            let byPath = try XCTUnwrap(FileHandle(_wsuForReadingAtPath: file.path))
            try byPath.close()
            // What is not there is still Foundation's error.
            XCTAssertThrowsError(try FileHandle(_wsuForReadingFrom: file.appendingPathExtension("missing"))) { error in
                XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoSuchFile)
            }
        }
    }

    func testResourceValuesPastMaxPath() throws {
        for length in [300, 1000] {
            let (deepFolder, file) = try deep(length)
            let values = try file._wsuResourceValues(forKeys: [
                .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
            ])
            XCTAssertEqual(values.isRegularFile, true)
            XCTAssertEqual(values.isDirectory, false)
            XCTAssertEqual(values.isSymbolicLink, false)
            XCTAssertEqual(values.fileSize, 5)
            XCTAssertNotNil(values.contentModificationDate)
            XCTAssertEqual(try deepFolder._wsuResourceValues(forKeys: [.isDirectoryKey]).isDirectory, true)
            // A Mac app's form.
            let mac = URL(fileURLWithPath: _wsuMacPath(file.path))
            XCTAssertEqual(try mac._wsuResourceValues(forKeys: [.isRegularFileKey]).isRegularFile, true)
            // An error names the URL as it was given.
            let missing = file.appendingPathExtension("missing")
            XCTAssertThrowsError(try missing._wsuResourceValues(forKeys: [.isRegularFileKey])) { error in
                XCTAssertEqual((error as NSError).userInfo[NSURLErrorKey] as? URL, missing)
            }
        }
        // A short path is answered as before.
        let short = folder.appendingPathComponent("short.txt")
        try Data("x".utf8).write(to: short)
        XCTAssertEqual(try short._wsuResourceValues(forKeys: [.fileSizeKey]).fileSize, 1)
    }

    func testTheEnumeratorDescendsPastMaxPath() throws {
        let (_, file) = try deep(1000)
        let manager = FileManager.default
        let listed = try XCTUnwrap(manager._wsuEnumerator(atPath: folder.path)?.allObjects as? [String])
        let expected = try manager.subpathsOfDirectory(atPath: folder.path).map { $0.replacingOccurrences(of: "\\", with: "/") }
        XCTAssertEqual(Set(listed), Set(expected))
        XCTAssertTrue(listed.contains { $0.hasSuffix("/" + file.lastPathComponent) })
        XCTAssertFalse(listed.contains { $0.contains("\\") }, "components are separated by / as on a Mac")

        // Attributes and skipping, as Foundation's enumerator has them.
        let enumerator = try XCTUnwrap(manager._wsuEnumerator(atPath: folder.path))
        XCTAssertEqual(enumerator.nextObject() as? String, "1000")
        XCTAssertEqual(enumerator.fileAttributes?[.type] as? FileAttributeType, .typeDirectory)
        XCTAssertEqual(enumerator.directoryAttributes?[.type] as? FileAttributeType, .typeDirectory)
        XCTAssertEqual(enumerator.level, 1)
        enumerator.skipDescendants()
        XCTAssertNil(enumerator.nextObject())
    }

    func testThePermissionPinsAndReplacingWorkPastMaxPath() throws {
        let manager = FileManager.default
        let (deepFolder, file) = try deep(1000)
        let attributes = try manager._wsuAttributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.size] as? Int, 5)
        XCTAssertNotNil(attributes[.ownerAccountID], "the owner comes from lstat, which reached the file")

        let made = deepFolder.appendingPathComponent("private")
        try manager._wsuCreateDirectory(at: made, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertEqual(try manager._wsuAttributesOfItem(atPath: made.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertTrue(manager._wsuCreateFile(atPath: made.appendingPathComponent("secret").path, contents: Data("s".utf8),
                                             attributes: [.posixPermissions: 0o600]))
        try manager._wsuSetAttributes([.posixPermissions: 0o644], ofItemAtPath: made.appendingPathComponent("secret").path)

        // A file by a file, both ways; a folder by a folder.
        let replacement = deepFolder.appendingPathComponent("new.json")
        try Data("new".utf8).write(to: replacement)
        _ = try manager._wsuReplaceItemAt(file, withItemAt: replacement)
        XCTAssertEqual(try Data(contentsOf: file), Data("new".utf8))
        try Data("newer".utf8).write(to: replacement)
        _ = try manager._wsuReplaceItemAt(file, withItemAt: replacement, backupItemName: "backup.json",
                                          options: [.usingNewMetadataOnly, .withoutDeletingBackupItem])
        XCTAssertEqual(try Data(contentsOf: file), Data("newer".utf8))
        XCTAssertEqual(try Data(contentsOf: deepFolder.appendingPathComponent("backup.json")), Data("new".utf8))
        let package = deepFolder.appendingPathComponent("package.lad")
        let staged = deepFolder.appendingPathComponent(".staged.lad")
        for (url, text) in [(package, "old"), (staged, "new")] {
            try manager.createDirectory(at: url.appendingPathComponent("revisions"), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url.appendingPathComponent("revisions/recipe.json"))
        }
        _ = try manager._wsuReplaceItemAt(package, withItemAt: staged, options: .usingNewMetadataOnly)
        XCTAssertEqual(try Data(contentsOf: package.appendingPathComponent("revisions/recipe.json")), Data("new".utf8))
        XCTAssertFalse(manager.fileExists(atPath: staged.path))
    }

    func testTheLookupsSpellAPathPastMaxPath() throws {
        let (deepFolder, _) = try deep(400)
        let shouting = deepFolder.path.uppercased().replacingOccurrences(of: "/", with: "\\")
        XCTAssertEqual(URL(fileURLWithPath: _wsuCanonicalSpelling(ofPath: shouting)).path.lowercased(), deepFolder.path.lowercased())
        XCTAssertTrue(_wsuCanonicalSpelling(ofPath: shouting).hasSuffix(String(repeating: "d", count: 40)))
    }
}

/// Foundation's `moveItem` and `removeItem`, and `replaceItemAt`, tried again
/// while Windows refuses for a moment.
final class MomentaryRefusalFoundationTests: XCTestCase {
    private var folder: URL!
    private var releases: [DispatchGroup] = []

    override func setUpWithError() throws {
        folder = try Probe.makeFolder("Refusals")
    }

    override func tearDownWithError() throws {
        for release in releases { release.wait() }
        try? FileManager.default.removeItem(at: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the test's folder could not be removed")
    }

    private func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    private func make(_ name: String, _ text: String = "x") throws {
        try FileManager.default.createDirectory(at: url(name).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url(name))
    }

    /// Opens an item of the test's sharing `sharing`, as the indexer does, and
    /// closes it after `seconds` on another thread.
    private func hold(_ name: String, sharing: Int32 = FILE_SHARE_READ | FILE_SHARE_WRITE, for seconds: Double) throws {
        let handle = Probe.windows(url(name)).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(sharing), nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw XCTSkip("could not hold \(name): \(GetLastError())") }
        let release = DispatchGroup()
        release.enter()
        let bits = UInt(bitPattern: handle)
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            CloseHandle(UnsafeMutableRawPointer(bitPattern: bits))
            release.leave()
        }
        releases.append(release)
    }

    private func time(_ body: () -> Void) -> Double {
        let start = Date()
        body()
        return Date().timeIntervalSince(start)
    }

    func testAFileHeldForAMomentIsMovedAndRemovedOnceReleased() throws {
        let manager = FileManager.default
        try make("held.txt")
        try hold("held.txt", for: 0.3)
        let start = Date()
        try manager._wsuMoveItem(at: url("held.txt"), to: url("moved.txt"))
        XCTAssertGreaterThan(Date().timeIntervalSince(start), 0.2)
        try hold("moved.txt", for: 0.3)
        try manager._wsuRemoveItem(atPath: url("moved.txt").path)
        XCTAssertFalse(manager.fileExists(atPath: url("moved.txt").path))
    }

    /// The case of LAD's runtime installer: a folder just unpacked, whose files
    /// the indexer has open, is moved into place.
    func testAFolderWithAFileHeldInsideIsMovedOnceReleased() throws {
        try make("unpacked/lib/module.py")
        try hold("unpacked/lib/module.py", sharing: FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, for: 0.3)
        try FileManager.default._wsuMoveItem(atPath: url("unpacked").path, toPath: url("installed").path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url("installed/lib/module.py").path))
    }

    /// Foundation names an item inside a folder it removes by its name alone.
    func testAFolderWithAFileHeldInsideIsRemovedOnceReleased() throws {
        try make("build/out/log.txt")
        try hold("build/out/log.txt", for: 0.3)
        try FileManager.default._wsuRemoveItem(at: url("build"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("build").path))
    }

    func testReplacingAFileHeldForAMoment() throws {
        try make("document.json", "old")
        try make("staged.json", "new")
        try hold("document.json", for: 0.3)
        _ = try FileManager.default._wsuReplaceItemAt(url("document.json"), withItemAt: url("staged.json"))
        XCTAssertEqual(try Data(contentsOf: url("document.json")), Data("new".utf8))
    }

    func testARefusalThatLastsIsThrownAfterAboutTwoSeconds() throws {
        try make("held.txt")
        try hold("held.txt", for: 4)
        let start = Date()
        XCTAssertThrowsError(try FileManager.default._wsuRemoveItem(at: url("held.txt"))) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteNoPermission)
        }
        let seconds = Date().timeIntervalSince(start)
        XCTAssertGreaterThan(seconds, 1.5)
        XCTAssertLessThan(seconds, 3.0)
    }

    /// Denies everyone `rights` on an item of the test's, ahead of everything else.
    private func setList(_ name: String, denying rights: DWORD?) throws {
        var everyone = [UInt8](repeating: 0, count: 68)
        var size = DWORD(everyone.count)
        XCTAssertTrue(CreateWellKnownSid(WinWorldSid, nil, &everyone, &size))
        var descriptor = SECURITY_DESCRIPTOR()
        XCTAssertTrue(InitializeSecurityDescriptor(&descriptor, DWORD(SECURITY_DESCRIPTOR_REVISION)))
        var storage = [UInt8](repeating: 0, count: 512)
        try storage.withUnsafeMutableBytes { raw in
            let list = raw.baseAddress!.assumingMemoryBound(to: ACL.self)
            XCTAssertTrue(InitializeAcl(list, DWORD(raw.count), DWORD(ACL_REVISION)))
            if let rights { XCTAssertTrue(AddAccessDeniedAce(list, DWORD(ACL_REVISION), rights, &everyone)) }
            XCTAssertTrue(AddAccessAllowedAce(list, DWORD(ACL_REVISION), 0x001F_01FF, &everyone))
            XCTAssertTrue(SetSecurityDescriptorDacl(&descriptor, true, list, false))
            let set = Probe.windows(url(name)).withCString(encodedAs: UTF16.self) {
                SetFileSecurityW($0, DWORD(DACL_SECURITY_INFORMATION), &descriptor)
            }
            guard set else { throw XCTSkip("could not set the list of \(name): \(GetLastError())") }
        }
    }

    /// A refusal the access control lists explain is thrown at once, and costs
    /// next to nothing more than Foundation's own refusal did.
    func testARefusalTheAccessListsExplainIsThrownAtOnce() throws {
        let manager = FileManager.default
        try make("denied/file.txt")
        try make("tree/inside/file.txt")
        try setList("denied/file.txt", denying: DWORD(DELETE))
        try setList("denied", denying: DWORD(FILE_DELETE_CHILD))
        try setList("tree/inside/file.txt", denying: DWORD(DELETE))
        try setList("tree/inside", denying: DWORD(FILE_DELETE_CHILD))
        defer {
            for name in ["denied", "denied/file.txt", "tree/inside", "tree/inside/file.txt"] { try? setList(name, denying: nil) }
        }

        var start = Date()
        XCTAssertThrowsError(try manager._wsuRemoveItem(at: url("denied/file.txt")))
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.2)
        start = Date()
        XCTAssertThrowsError(try manager._wsuMoveItem(at: url("denied/file.txt"), to: url("denied/moved.txt")))
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.2)
        // Inside a folder being removed, named by Foundation by its name alone.
        start = Date()
        XCTAssertThrowsError(try manager._wsuRemoveItem(at: url("tree")))
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.2)

        // What the refusal costs, against Foundation's own.
        // The best of several rounds: other programs slow each of them.
        let count = 20
        var after = Double.infinity, before = Double.infinity
        for _ in 0..<10 {
            after = min(after, time { for _ in 0..<count { try? manager._wsuRemoveItem(at: url("denied/file.txt")) } } / Double(count))
            before = min(before, time { for _ in 0..<count { try? manager.removeItem(at: url("denied/file.txt")) } } / Double(count))
        }
        print("a refusal by the access lists: removeItem \(Int(after * 1_000_000)) µs a call; Foundation's alone \(Int(before * 1_000_000)) µs")
        XCTAssertLessThan(after, before * 3 + 0.000_5)
    }
}

/// `CFFIXED_USER_HOME`: the home lookups answer with it when it is set.
final class FixedHomeTests: XCTestCase {
    private var folder: URL!
    private var previous: String?

    override func setUpWithError() throws {
        folder = try Probe.makeFolder("FixedHome")
        previous = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]
    }

    override func tearDownWithError() throws {
        setFixedHome(previous)
        try? FileManager.default.removeItem(at: folder)
    }

    private func setFixedHome(_ value: String?) {
        if let value { setenv("CFFIXED_USER_HOME", value, 1) } else { unsetenv("CFFIXED_USER_HOME") }
    }

    func testTheLookupsAnswerWithTheFixedHome() throws {
        let box = folder.appendingPathComponent("Box Home")
        try FileManager.default.createDirectory(at: box, withIntermediateDirectories: false)
        let mac = _wsuMacPath(_wsuCanonicalSpelling(ofPath: box.path))
        let manager = FileManager.default

        // Written in each form a tool may write it, with a trailing separator or not.
        for value in [Probe.windows(box), box.path + "/", mac, Probe.windows(box).lowercased()] {
            setFixedHome(value)
            XCTAssertEqual(_wsuNSHomeDirectory(), mac, value)
            XCTAssertEqual(_wsuNSHomeDirectoryForUser(nil), mac, value)
            XCTAssertEqual(_wsuNSHomeDirectoryForUser(NSUserName()), mac, value)
            XCTAssertEqual(manager._wsuHomeDirectoryForCurrentUser.path, URL(fileURLWithPath: mac).path, value)
            XCTAssertTrue(manager._wsuHomeDirectoryForCurrentUser.hasDirectoryPath)
            XCTAssertEqual(manager._wsuHomeDirectory(forUser: NSUserName())?.path, URL(fileURLWithPath: mac).path, value)
            XCTAssertEqual(("~/.codex/config.toml" as NSString)._wsuExpandingTildeInPath, mac + "/.codex/config.toml", value)
            XCTAssertEqual(("~\(NSUserName())/x" as NSString)._wsuExpandingTildeInPath, mac + "/x", value)
            XCTAssertEqual((mac + "/Documents/a.lad" as NSString).abbreviatingWithTildeInPath, "~/Documents/a.lad", value)
            XCTAssertEqual(ProcessInfo.processInfo._wsuAppEnvironment["HOME"], mac, value)
        }
        // The real home is no longer abbreviated.
        setFixedHome(Probe.windows(box))
        let real = NSHomeDirectory() + "\\x"
        XCTAssertEqual((real as NSString).abbreviatingWithTildeInPath, real)
    }

    func testARelativeOrEmptyValueIsIgnored() {
        for value in ["", "relative\\home", "C:home"] {
            setFixedHome(value)
            XCTAssertNil(_wsuFixedHomeDirectory(), value)
            XCTAssertEqual(_wsuNSHomeDirectory(), _wsuMacPath(_wsuCanonicalSpelling(ofPath: NSHomeDirectory())), value)
        }
        setFixedHome(nil)
        XCTAssertNil(_wsuFixedHomeDirectory())
        XCTAssertEqual(ProcessInfo.processInfo._wsuAppEnvironment["HOME"], ProcessInfo.processInfo._wsuEnvironment["HOME"])
    }

    /// Another user's home is the account's, as on a Mac. (Windows Foundation
    /// traps when asked for a user with no profile on the machine, so that is
    /// not asked here.)
    func testAnotherUserIsNotTheFixedHome() throws {
        setFixedHome(Probe.windows(folder))
        XCTAssertNotNil(fixedHomeDirectory(forUser: NSUserName().uppercased()))
        XCTAssertNil(fixedHomeDirectory(forUser: NSUserName() + "-other"))
    }
}
