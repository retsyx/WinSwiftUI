import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

/// `FileManager` and `.posixPermissions`: Docs/darwin-descriptors.md,
/// "Ownership and permissions".
///
/// Everything happens in a folder that the test opens to the Users group, so
/// that an item which merely inherits is visibly shared whatever the machine's
/// temporary directory is like. Access control lists are read back with Win32
/// calls of the test's own.
final class FileManagerPermissionsTests: XCTestCase {
    private let manager = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = manager.temporaryDirectory.appendingPathComponent("WSUFileManagerTests-\(UUID().uuidString)")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try openToUsers(folder)
    }

    override func tearDownWithError() throws {
        // Lists set by a test may keep Foundation from removing what it made.
        _ = _wsuChangeMode(ofItemAtPath: folder.path, to: 0o700)
        try? manager.removeItem(at: folder)
        XCTAssertFalse(manager.fileExists(atPath: folder.path), "the test's folder could not be removed")
    }

    // MARK: Win32 helpers

    private func nativePath(_ url: URL) -> String {
        url.withUnsafeFileSystemRepresentation { String(cString: $0!) }
    }

    private func identifier(_ kind: WELL_KNOWN_SID_TYPE) -> [UInt8] {
        var size: DWORD = 68
        var buffer = [UInt8](repeating: 0, count: Int(size))
        precondition(CreateWellKnownSid(kind, nil, &buffer, &size))
        return Array(buffer.prefix(Int(size)))
    }

    private var currentUser: [UInt8] {
        var token: HANDLE?
        precondition(OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token))
        defer { CloseHandle(token) }
        var size: DWORD = 0
        GetTokenInformation(token, TokenUser, nil, 0, &size)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { buffer.deallocate() }
        precondition(GetTokenInformation(token, TokenUser, buffer, size, &size))
        let identifier = buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid!
        return Array(UnsafeRawBufferPointer(start: identifier, count: Int(GetLengthSid(identifier))))
    }

    /// The three identities a private item is open to.
    private var trusted: Set<[UInt8]> {
        [currentUser, identifier(WinLocalSystemSid), identifier(WinBuiltinAdministratorsSid)]
    }

    /// Gives a folder a list of its own that lets the Users group read and
    /// search it, and passes that on to what is created inside. Set as
    /// Windows sets a folder's list (`SetNamedSecurityInfoW`), so that what is
    /// created inside is marked as having inherited it.
    private func openToUsers(_ url: URL) throws {
        var storage = [UInt8](repeating: 0, count: 1024)
        let inherited = DWORD(OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE)
        let code: DWORD = storage.withUnsafeMutableBytes { raw in
            let list = raw.baseAddress!.assumingMemoryBound(to: ACL.self)
            var user = currentUser, system = identifier(WinLocalSystemSid), users = identifier(WinBuiltinUsersSid)
            guard InitializeAcl(list, DWORD(raw.count), DWORD(ACL_REVISION)),
                  AddAccessAllowedAceEx(list, DWORD(ACL_REVISION), inherited, 0x001F_01FF, &user),
                  AddAccessAllowedAceEx(list, DWORD(ACL_REVISION), inherited, 0x001F_01FF, &system),
                  AddAccessAllowedAceEx(list, DWORD(ACL_REVISION), inherited, 0x0012_00A9, &users)
            else { return GetLastError() }
            var path = Array(nativePath(url).utf16) + [0]
            return SetNamedSecurityInfoW(&path, SE_FILE_OBJECT, DWORD(DACL_SECURITY_INFORMATION) | 0x8000_0000, nil, nil, list, nil)
        }
        if code != DWORD(ERROR_SUCCESS) { throw XCTSkip("could not set an access control list in the temporary directory: \(code)") }
    }

    /// Who an item's access control list names, and whether the list is
    /// protected from its folder's.
    private func accessList(_ url: URL) -> (allowed: Set<[UInt8]>, protected: Bool)? {
        let path = nativePath(url)
        let wanted = DWORD(DACL_SECURITY_INFORMATION)
        var size: DWORD = 0
        path.withCString(encodedAs: UTF16.self) { _ = GetFileSecurityW($0, wanted, nil, 0, &size) }
        guard size > 0 else { return nil }
        let descriptor = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { descriptor.deallocate() }
        guard path.withCString(encodedAs: UTF16.self, { GetFileSecurityW($0, wanted, descriptor, size, &size) }) else { return nil }
        var list: PACL?
        var present = WindowsBool(false), defaulted = WindowsBool(false)
        var control: SECURITY_DESCRIPTOR_CONTROL = 0
        var revision: DWORD = 0
        var information = ACL_SIZE_INFORMATION()
        guard GetSecurityDescriptorDacl(descriptor, &present, &list, &defaulted), present.boolValue, let list,
              GetSecurityDescriptorControl(descriptor, &control, &revision),
              GetAclInformation(list, &information, DWORD(MemoryLayout<ACL_SIZE_INFORMATION>.size), AclSizeInformation)
        else { return nil }
        var allowed = Set<[UInt8]>()
        for index in 0..<information.AceCount {
            var entry: UnsafeMutableRawPointer?
            guard GetAce(list, index, &entry), let entry else { return nil }
            guard Int32(entry.load(as: ACE_HEADER.self).AceType) == ACCESS_ALLOWED_ACE_TYPE else { continue }
            allowed.insert(Array(UnsafeRawBufferPointer(start: entry + 8, count: Int(GetLengthSid(entry + 8)))))
        }
        return (allowed, Int32(control) & SE_DACL_PROTECTED != 0)
    }

    /// The private mark, `wsu.madePrivate`, which a private folder's list
    /// carries. It grants nothing that reads or changes anything.
    private var madePrivate: [UInt8] {
        var identifier: PSID?
        let text = "S-1-15-3-1024-1827423244-3470939649-3957885569-1012771203-1152549680-3473278839-1580714332-3169992906"
        precondition(text.withCString(encodedAs: UTF16.self) { ConvertStringSidToSidW($0, &identifier) })
        defer { LocalFree(identifier) }
        return Array(UnsafeRawBufferPointer(start: identifier, count: Int(GetLengthSid(identifier))))
    }

    private func assertPrivate(_ url: URL, file: StaticString = #filePath, line: UInt = #line) {
        guard let found = accessList(url) else { return XCTFail("could not read the access control list", file: file, line: line) }
        XCTAssertEqual(found.allowed.subtracting([madePrivate]), trusted, "\(url.lastPathComponent) is open to somebody else", file: file, line: line)
        XCTAssertTrue(found.protected, "\(url.lastPathComponent) must not inherit from its folder", file: file, line: line)
    }

    /// Made private inside a private folder: the folder's list, which is
    /// private, with the private mark.
    private func assertTakesPrivateFolderList(_ url: URL, file: StaticString = #filePath, line: UInt = #line) {
        guard let found = accessList(url) else { return XCTFail("could not read the access control list", file: file, line: line) }
        XCTAssertEqual(found.allowed, trusted.union([madePrivate]), "\(url.lastPathComponent) names others", file: file, line: line)
        XCTAssertFalse(found.protected, "\(url.lastPathComponent) must take its folder's list", file: file, line: line)
    }

    private func assertInherits(_ url: URL, file: StaticString = #filePath, line: UInt = #line) {
        guard let found = accessList(url) else { return XCTFail("could not read the access control list", file: file, line: line) }
        XCTAssertTrue(found.allowed.contains(identifier(WinBuiltinUsersSid)), "\(url.lastPathComponent) should have its folder's list", file: file, line: line)
        XCTAssertFalse(found.protected, file: file, line: line)
    }

    /// The nine permission bits and the owner, as `lstat` reports them.
    private func mode(_ url: URL, file: StaticString = #filePath, line: UInt = #line) -> mode_t {
        var info = WSUDarwin.stat()
        XCTAssertEqual(lstat(url.path, &info), 0, "lstat failed with errno \(WSUDarwin.errno)", file: file, line: line)
        return info.st_mode & 0o777
    }

    private func code(of error: Error) -> Int { (error as NSError).code }

    // MARK: Creating directories

    func testDirectoryCreatedWithAPrivateModeIsPrivateFromTheStart() throws {
        let scratch = folder.appendingPathComponent("LAD-build", isDirectory: true)
        try manager._wsuCreateDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        assertPrivate(scratch)
        XCTAssertEqual(mode(scratch), 0o700)

        // What Mac code then checks, both ways of asking.
        var info = WSUDarwin.stat()
        XCTAssertTrue(lstat(scratch.path, &info) == 0 && info.st_uid == getuid() && info.st_mode & 0o777 == 0o700)
        let attributes = try manager._wsuAttributesOfItem(atPath: scratch.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual((attributes[.ownerAccountID] as? NSNumber)?.uint32Value, getuid())
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeDirectory)

        // What is made inside by any means is private too.
        try Data("x".utf8).write(to: scratch.appendingPathComponent("request.json"), options: .atomic)
        XCTAssertEqual(mode(scratch.appendingPathComponent("request.json")), 0o600)
        XCTAssertEqual(accessList(scratch.appendingPathComponent("request.json"))?.allowed, trusted)

        // The path form, and the errors Foundation gives. Made inside a
        // private folder, a private directory takes its list.
        try manager._wsuCreateDirectory(atPath: scratch.path + "/by-path", withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        assertTakesPrivateFolderList(scratch.appendingPathComponent("by-path"))
        XCTAssertEqual(mode(scratch.appendingPathComponent("by-path")), 0o700)
        XCTAssertThrowsError(try manager._wsuCreateDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])) {
            XCTAssertEqual(code(of: $0), CocoaError.Code.fileWriteFileExists.rawValue)
        }
        XCTAssertThrowsError(try manager._wsuCreateDirectory(
            at: folder.appendingPathComponent("absent/child"), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])) {
            XCTAssertEqual(code(of: $0), CocoaError.Code.fileNoSuchFile.rawValue)
        }
    }

    func testIntermediateDirectoriesGetTheModeAndExistingOnesKeepTheirs() throws {
        try manager.createDirectory(at: folder.appendingPathComponent("existing"), withIntermediateDirectories: false)
        XCTAssertEqual(mode(folder.appendingPathComponent("existing")), 0o755)

        let deepest = folder.appendingPathComponent("existing/one/two/three", isDirectory: true)
        try manager._wsuCreateDirectory(at: deepest, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Every directory the call made is private; the one that was there is
        // as it was. Below the first, each is in a private folder, and takes its list.
        assertPrivate(folder.appendingPathComponent("existing/one"))
        for created in ["existing/one/two", "existing/one/two/three"] { assertTakesPrivateFolderList(folder.appendingPathComponent(created)) }
        for created in ["existing/one", "existing/one/two", "existing/one/two/three"] {
            XCTAssertEqual(mode(folder.appendingPathComponent(created)), 0o700, created)
        }
        assertInherits(folder.appendingPathComponent("existing"))
        XCTAssertEqual(mode(folder.appendingPathComponent("existing")), 0o755)

        // A directory that exists is success, and is not touched.
        try manager._wsuCreateDirectory(
            at: folder.appendingPathComponent("existing"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        XCTAssertEqual(mode(folder.appendingPathComponent("existing")), 0o755)
        // A file in the way is an error.
        try Data().write(to: folder.appendingPathComponent("file"))
        XCTAssertThrowsError(try manager._wsuCreateDirectory(
            at: folder.appendingPathComponent("file"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) {
            XCTAssertEqual(code(of: $0), CocoaError.Code.fileWriteFileExists.rawValue)
        }
        XCTAssertThrowsError(try manager._wsuCreateDirectory(
            at: folder.appendingPathComponent("file/under"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]))
    }

    func testDirectoryWithoutAModeOrWithASharedOneTakesItsFoldersList() throws {
        try manager._wsuCreateDirectory(at: folder.appendingPathComponent("plain"), withIntermediateDirectories: false, attributes: nil)
        assertInherits(folder.appendingPathComponent("plain"))
        XCTAssertEqual(mode(folder.appendingPathComponent("plain")), 0o755)
        try manager._wsuCreateDirectory(
            at: folder.appendingPathComponent("shared/deeper"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        assertInherits(folder.appendingPathComponent("shared"))
        assertInherits(folder.appendingPathComponent("shared/deeper"))

        // Other attributes still reach Foundation.
        let then = Date(timeIntervalSince1970: 1_000_000_000)
        try manager._wsuCreateDirectory(
            at: folder.appendingPathComponent("dated"), withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700, .modificationDate: then])
        assertPrivate(folder.appendingPathComponent("dated"))
        XCTAssertEqual(try manager._wsuAttributesOfItem(atPath: folder.appendingPathComponent("dated").path)[.modificationDate] as? Date, then)
    }

    // MARK: Creating files

    func testFileCreatedWithAPrivateModeIsNeverOpenToOthers() throws {
        let url = folder.appendingPathComponent("current-model.json")
        XCTAssertTrue(manager._wsuCreateFile(atPath: url.path, contents: Data("{}".utf8), attributes: [.posixPermissions: 0o600]))
        assertPrivate(url)
        XCTAssertEqual(mode(url), 0o600)
        XCTAssertEqual(try Data(contentsOf: url), Data("{}".utf8))
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: folder.path), ["current-model.json"], "nothing else is left beside it")

        // A file that is there, and shared, is replaced by a private one in one step.
        let existing = folder.appendingPathComponent("existing.txt")
        try Data("old and shared".utf8).write(to: existing)
        assertInherits(existing)
        XCTAssertTrue(manager._wsuCreateFile(atPath: existing.path, contents: Data("new".utf8), attributes: [.posixPermissions: 0o600]))
        assertPrivate(existing)
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "new")

        // No contents is an empty file; a missing folder is failure, with nothing left behind.
        XCTAssertTrue(manager._wsuCreateFile(atPath: folder.appendingPathComponent("empty").path, contents: nil, attributes: [.posixPermissions: 0o600]))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("empty")).count, 0)
        XCTAssertFalse(manager._wsuCreateFile(atPath: folder.appendingPathComponent("absent/file").path, contents: nil, attributes: [.posixPermissions: 0o600]))
        XCTAssertEqual(Set(try manager.contentsOfDirectory(atPath: folder.path)), ["current-model.json", "existing.txt", "empty"])

        // Without a mode, or with a shared one, the file takes its folder's list.
        XCTAssertTrue(manager._wsuCreateFile(atPath: folder.appendingPathComponent("log").path, contents: nil, attributes: nil))
        assertInherits(folder.appendingPathComponent("log"))
        XCTAssertTrue(manager._wsuCreateFile(atPath: folder.appendingPathComponent("public").path, contents: Data("p".utf8), attributes: [.posixPermissions: 0o644]))
        assertInherits(folder.appendingPathComponent("public"))
    }

    /// Inside a folder made private, what is made private takes the folder's
    /// list, by each of `FileManager`'s ways: Docs/darwin-descriptors.md,
    /// "Inside a private folder".
    func testWhatIsMadePrivateInAPrivateFolderTakesItsList() throws {
        let workspace = folder.appendingPathComponent("workspace", isDirectory: true)
        try manager._wsuCreateDirectory(at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        assertPrivate(workspace)
        let context = workspace.appendingPathComponent("context", isDirectory: true)
        try manager._wsuCreateDirectory(at: context, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try manager._wsuSetAttributes([.posixPermissions: 0o700], ofItemAtPath: context.path)
        let layout = context.appendingPathComponent("parts-layout.json")
        XCTAssertTrue(manager._wsuCreateFile(atPath: layout.path, contents: Data("{}".utf8), attributes: [.posixPermissions: 0o600]))
        try manager._wsuSetAttributes([.posixPermissions: 0o600], ofItemAtPath: layout.path)
        let written = workspace.appendingPathComponent("written.txt")
        try Data("x".utf8).write(to: written)
        try manager._wsuSetAttributes([.posixPermissions: 0o600], ofItemAtPath: written.path)
        for (url, expected) in [(context, mode_t(0o700)), (layout, 0o600), (written, 0o600)] {
            assertTakesPrivateFolderList(url)
            XCTAssertEqual(mode(url), expected, url.lastPathComponent)
        }
        XCTAssertEqual(try Data(contentsOf: layout), Data("{}".utf8))
    }

    // MARK: Changing

    func testSetAttributesChangesWhoMayUseAFile() throws {
        let url = folder.appendingPathComponent("image.png")
        try Data("bytes".utf8).write(to: url, options: .atomic)
        assertInherits(url)
        // The folder's list makes a file no program: a Mac's new file is 0o644.
        XCTAssertEqual(mode(url), 0o644)

        try manager._wsuSetAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        assertPrivate(url)
        XCTAssertEqual(mode(url), 0o600)
        XCTAssertEqual(try Data(contentsOf: url), Data("bytes".utf8))
        // Again, as Mac code does to be sure; and with the value as a number object.
        try manager._wsuSetAttributes([.posixPermissions: NSNumber(value: 0o600 as Int16)], ofItemAtPath: url.path)
        assertPrivate(url)

        // A shared mode gives the file back to its folder.
        try manager._wsuSetAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        assertInherits(url)
        XCTAssertEqual(mode(url), 0o644)
        // One that lets the owner execute it adds the entry that does.
        try manager._wsuSetAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        assertInherits(url)
        XCTAssertEqual(mode(url), 0o744, "the folder's list gives the Users group reading; the owner may execute")
        try manager._wsuSetAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertEqual(mode(url), 0o644)

        // A shared mode without the owner's write bit is the read-only attribute; a mode with it clears that.
        func isReadOnly() -> Bool {
            nativePath(url).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) } & DWORD(FILE_ATTRIBUTE_READONLY) != 0
        }
        try manager._wsuSetAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        XCTAssertTrue(isReadOnly())
        try manager._wsuSetAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        XCTAssertFalse(isReadOnly())
        assertPrivate(url)

        // Other attributes go along, and alone they are Foundation's business.
        let then = Date(timeIntervalSince1970: 1_000_000_000)
        try manager._wsuSetAttributes([.posixPermissions: 0o400, .modificationDate: then], ofItemAtPath: url.path)
        XCTAssertEqual(mode(url), 0o400)
        XCTAssertEqual(try manager._wsuAttributesOfItem(atPath: url.path)[.modificationDate] as? Date, then)
        try manager._wsuSetAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try manager._wsuSetAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        XCTAssertEqual(mode(url), 0o600)
        assertPrivate(url)

        XCTAssertThrowsError(try manager._wsuSetAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.appendingPathComponent("absent").path)) {
            XCTAssertEqual(code(of: $0), CocoaError.Code.fileReadNoSuchFile.rawValue)
        }
    }

    /// As on a Mac, a new file is no program until it is given the execute
    /// bit; a program Windows runs (`.exe`) is one as its folder's list has it,
    /// named with or without the extension.
    func testAFileIsExecutableOnceItsOwnerMayExecuteIt() throws {
        let script = folder.appendingPathComponent("agent")
        try Data("#!C:/Windows/System32/whoami.exe\n".utf8).write(to: script)
        XCTAssertEqual(mode(script), 0o644)
        XCTAssertFalse(manager._wsuIsExecutableFile(atPath: script.path), "written, and given no bit")
        try manager._wsuSetAttributes([.posixPermissions: 0o644], ofItemAtPath: script.path)
        XCTAssertFalse(manager._wsuIsExecutableFile(atPath: script.path))
        try manager._wsuSetAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        XCTAssertTrue(manager._wsuIsExecutableFile(atPath: script.path))
        try manager._wsuSetAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        XCTAssertTrue(manager._wsuIsExecutableFile(atPath: script.path))
        try manager._wsuSetAttributes([.posixPermissions: 0o600], ofItemAtPath: script.path)
        XCTAssertFalse(manager._wsuIsExecutableFile(atPath: script.path))

        // Created with a mode: the mode decides.
        let created = folder.appendingPathComponent("created")
        XCTAssertTrue(manager._wsuCreateFile(atPath: created.path, contents: Data("#!C:/Windows/System32/whoami.exe\n".utf8),
                                             attributes: [.posixPermissions: 0o755]))
        assertInherits(created)
        XCTAssertTrue(manager._wsuIsExecutableFile(atPath: created.path))
        let plain = folder.appendingPathComponent("plain")
        XCTAssertTrue(manager._wsuCreateFile(atPath: plain.path, contents: Data("#!C:/Windows/System32/whoami.exe\n".utf8),
                                             attributes: [.posixPermissions: 0o644]))
        XCTAssertFalse(manager._wsuIsExecutableFile(atPath: plain.path))

        // A program, copied in by Foundation, which gives it nothing of its own.
        let program = folder.appendingPathComponent("tool.exe")
        try manager.copyItem(at: URL(fileURLWithPath: "C:/Windows/System32/whoami.exe"), to: program)
        XCTAssertEqual(mode(program) & 0o100, 0o100)
        XCTAssertTrue(manager._wsuIsExecutableFile(atPath: program.path))
        XCTAssertTrue(manager._wsuIsExecutableFile(atPath: folder.appendingPathComponent("tool").path))
    }

    func testMakingADirectoryPrivateMakesItsContentsPrivate() throws {
        let directory = folder.appendingPathComponent("context", isDirectory: true)
        try manager.createDirectory(at: directory.appendingPathComponent("sources"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: directory.appendingPathComponent("sources/source-001.txt"))
        XCTAssertEqual(mode(directory.appendingPathComponent("sources/source-001.txt")), 0o644)

        try manager._wsuSetAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        assertPrivate(directory)
        XCTAssertEqual(mode(directory), 0o700)
        // Windows lets a file be opened by its full path whoever may search
        // the folders above it, so the change has to reach what is inside.
        XCTAssertEqual(mode(directory.appendingPathComponent("sources")), 0o700)
        XCTAssertEqual(mode(directory.appendingPathComponent("sources/source-001.txt")), 0o600)
        XCTAssertEqual(accessList(directory.appendingPathComponent("sources/source-001.txt"))?.allowed, trusted)

        // And back.
        try manager._wsuSetAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        assertInherits(directory)
        XCTAssertEqual(mode(directory.appendingPathComponent("sources/source-001.txt")), 0o644)
    }

    // MARK: Reading

    func testAttributesReportTheRealPermissionsAndOwner() throws {
        let url = folder.appendingPathComponent("shared.txt")
        try Data("abc".utf8).write(to: url)
        let attributes = try manager._wsuAttributesOfItem(atPath: url.path)
        // Foundation alone says 0o600 and owner 0 for every file.
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o644)
        XCTAssertEqual((attributes[.ownerAccountID] as? NSNumber)?.uint32Value, getuid())
        XCTAssertNotEqual((attributes[.ownerAccountID] as? NSNumber)?.intValue, 0)
        // The rest is as Foundation has it.
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeRegular)
        XCTAssertEqual((attributes[.size] as? NSNumber)?.intValue, 3)
        XCTAssertNotNil(attributes[.modificationDate] as? Date)
        XCTAssertNotNil(attributes[.systemNumber] as? NSNumber)

        // The identity agrees with lstat's, and tells two files apart.
        var info = WSUDarwin.stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        XCTAssertEqual((attributes[.systemFileNumber] as? NSNumber)?.uint64Value, info.st_ino)
        XCTAssertNotEqual(info.st_ino, 0)
        XCTAssertEqual((attributes[.referenceCount] as? NSNumber)?.intValue, 1)
        try Data().write(to: folder.appendingPathComponent("other.txt"))
        let other = try manager._wsuAttributesOfItem(atPath: folder.appendingPathComponent("other.txt").path)
        XCTAssertNotEqual(other[.systemFileNumber] as? NSNumber, attributes[.systemFileNumber] as? NSNumber)

        // Somebody else's directory is not reported as the user's or as private.
        let windows = try manager._wsuAttributesOfItem(atPath: "C:/Windows")
        XCTAssertNotEqual((windows[.ownerAccountID] as? NSNumber)?.uint32Value, getuid())
        XCTAssertNotEqual(((windows[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o077, 0)
        XCTAssertThrowsError(try manager._wsuAttributesOfItem(atPath: folder.appendingPathComponent("absent").path))
    }
}
