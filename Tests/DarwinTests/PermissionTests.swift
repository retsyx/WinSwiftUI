import Foundation
import WinSDK
import WSUDarwin
import XCTest

/// Owners and permission bits: Docs/darwin-descriptors.md, "Ownership and permissions".
///
/// Access control lists are built and read back here with Win32 calls of the
/// test's own, so that what the layer reports is checked against the system
/// and not against itself.
final class PermissionTests: DarwinTestCase {
    // MARK: Win32 helpers

    /// A security identifier, kept as its bytes.
    private struct Identifier: Hashable, CustomStringConvertible {
        var bytes: [UInt8]

        init(_ identifier: PSID) {
            bytes = Array(UnsafeRawBufferPointer(start: identifier, count: Int(GetLengthSid(identifier))))
        }

        init(wellKnown kind: WELL_KNOWN_SID_TYPE) {
            var size: DWORD = 68
            var buffer = [UInt8](repeating: 0, count: Int(size))
            precondition(CreateWellKnownSid(kind, nil, &buffer, &size))
            bytes = Array(buffer.prefix(Int(size)))
        }

        /// An identifier written out as `S-1-...`.
        init(_ text: String) {
            var identifier: PSID?
            precondition(text.withCString(encodedAs: UTF16.self) { ConvertStringSidToSidW($0, &identifier) })
            self.init(identifier!)
            LocalFree(identifier)
        }

        static let currentUser: Identifier = {
            var token: HANDLE?
            precondition(OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token))
            defer { CloseHandle(token) }
            var size: DWORD = 0
            GetTokenInformation(token, TokenUser, nil, 0, &size)
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
            defer { buffer.deallocate() }
            precondition(GetTokenInformation(token, TokenUser, buffer, size, &size))
            return Identifier(buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid)
        }()
        static let system = Identifier(wellKnown: WinLocalSystemSid)
        static let administrators = Identifier(wellKnown: WinBuiltinAdministratorsSid)
        static let users = Identifier(wellKnown: WinBuiltinUsersSid)
        static let everyone = Identifier(wellKnown: WinWorldSid)
        static let authenticatedUsers = Identifier(wellKnown: WinAuthenticatedUserSid)
        /// The three identities a private object is open to.
        static let trusted: Set<Identifier> = [currentUser, system, administrators]
        /// The private mark: the capability `wsu.madePrivate`.
        static let madePrivate = Identifier(
            "S-1-15-3-1024-1827423244-3470939649-3957885569-1012771203-1152549680-3473278839-1580714332-3169992906")
        /// An account no machine has, standing for one the folder's owner
        /// grants a folder to, as Codex's sandbox is granted its workspace.
        static let agent = Identifier("S-1-5-21-1111111111-2222222222-3333333333-4321")
        /// A capability of the form the sandbox launcher makes for one
        /// launch: its tag, then six numbers.
        static let launch = Identifier("S-1-15-3-1024-1465079123-1095648322-11-22-33-44-55-66")

        var description: String {
            var text: LPWSTR?
            var copy = bytes
            guard ConvertSidToStringSidW(&copy, &text), let text else { return "?" }
            defer { LocalFree(text) }
            return String(decodingCString: text, as: UTF16.self)
        }
    }

    /// One entry of an access control list.
    private struct Entry {
        var identifier: Identifier
        var mask: DWORD
        var allows = true
        var flags: DWORD = 0
    }

    private static let fullControl: DWORD = 0x001F_01FF
    private static let readAndExecute: DWORD = 0x0012_00A9
    private static let readOnly: DWORD = 0x0012_0089
    private static let inherited = DWORD(OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE)

    /// Replaces the access control list of an entry of the test's folder.
    /// With `entries` nil the object gets no list at all.
    private func setAccess(_ name: String, _ entries: [Entry]?) {
        var descriptor = SECURITY_DESCRIPTOR()
        XCTAssertTrue(InitializeSecurityDescriptor(&descriptor, DWORD(SECURITY_DESCRIPTOR_REVISION)))
        var storage = [UInt8](repeating: 0, count: 4096)
        storage.withUnsafeMutableBytes { raw in
            let list = raw.baseAddress!.assumingMemoryBound(to: ACL.self)
            XCTAssertTrue(InitializeAcl(list, DWORD(raw.count), DWORD(ACL_REVISION)))
            for entry in entries ?? [] {
                var identifier = entry.identifier.bytes
                let added = entry.allows
                    ? AddAccessAllowedAceEx(list, DWORD(ACL_REVISION), entry.flags, entry.mask, &identifier)
                    : AddAccessDeniedAceEx(list, DWORD(ACL_REVISION), entry.flags, entry.mask, &identifier)
                XCTAssertTrue(added, "could not add an entry: \(GetLastError())")
            }
            XCTAssertTrue(SetSecurityDescriptorDacl(&descriptor, true, entries == nil ? nil : list, false))
            // Protected, so that the folder above adds nothing to it.
            let protected = SECURITY_DESCRIPTOR_CONTROL(SE_DACL_PROTECTED)
            XCTAssertTrue(SetSecurityDescriptorControl(&descriptor, protected, protected))
            let set = path(name).withCString(encodedAs: UTF16.self) {
                SetFileSecurityW($0, DWORD(DACL_SECURITY_INFORMATION), &descriptor)
            }
            XCTAssertTrue(set, "could not set the access control list of \(name): \(GetLastError())")
        }
    }

    /// What Win32 says about an entry of the test's folder: who its access
    /// control list names, whether the list is protected from inheritance,
    /// and who owns it.
    private func access(_ name: String) -> (allowed: [Identifier], protected: Bool, owner: Identifier)? {
        let wanted = DWORD(OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION)
        var size: DWORD = 0
        path(name).withCString(encodedAs: UTF16.self) { _ = GetFileSecurityW($0, wanted, nil, 0, &size) }
        guard size > 0 else { return nil }
        let descriptor = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { descriptor.deallocate() }
        guard path(name).withCString(encodedAs: UTF16.self, { GetFileSecurityW($0, wanted, descriptor, size, &size) }) else { return nil }

        var owner: PSID?, list: PACL?
        var present = WindowsBool(false), defaulted = WindowsBool(false)
        var control: SECURITY_DESCRIPTOR_CONTROL = 0
        var revision: DWORD = 0
        guard GetSecurityDescriptorOwner(descriptor, &owner, &defaulted), let owner,
              GetSecurityDescriptorDacl(descriptor, &present, &list, &defaulted), present.boolValue, let list,
              GetSecurityDescriptorControl(descriptor, &control, &revision)
        else { return nil }
        var information = ACL_SIZE_INFORMATION()
        guard GetAclInformation(list, &information, DWORD(MemoryLayout<ACL_SIZE_INFORMATION>.size), AclSizeInformation) else { return nil }
        var allowed: [Identifier] = []
        for index in 0..<information.AceCount {
            var entry: UnsafeMutableRawPointer?
            guard GetAce(list, index, &entry), let entry else { return nil }
            guard Int32(entry.load(as: ACE_HEADER.self).AceType) == ACCESS_ALLOWED_ACE_TYPE else { continue }
            allowed.append(Identifier(entry + 8))
        }
        return (allowed, Int32(control) & SE_DACL_PROTECTED != 0, Identifier(owner))
    }

    private func permissions(_ name: String, file: StaticString = #filePath, line: UInt = #line) -> mode_t {
        status(name, file: file, line: line).st_mode & 0o777
    }

    /// A list of its own that names the three trusted identities and, for a
    /// folder, the private mark, and nobody else.
    private func assertPrivateList(_ name: String, isFolder: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        guard let found = access(name) else { return XCTFail("could not read the access control list of \(name)", file: file, line: line) }
        let expected = isFolder ? Identifier.trusted.union([.madePrivate]) : Identifier.trusted
        XCTAssertEqual(Set(found.allowed), expected, "\(name) names \(found.allowed)", file: file, line: line)
        XCTAssertEqual(found.allowed.count, expected.count, file: file, line: line)
        XCTAssertTrue(found.protected, "\(name) must not inherit from its folder", file: file, line: line)
    }

    /// The entries of an item's list that allow, split into its own and the
    /// ones it inherited.
    private func allowed(_ name: String) -> (own: [Identifier], inherited: [Identifier], protected: Bool)? {
        var list: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        var wide = Array(path(name).utf16) + [0]
        guard GetNamedSecurityInfoW(&wide, SE_FILE_OBJECT, DWORD(DACL_SECURITY_INFORMATION), nil, nil, &list, nil, &descriptor)
                == DWORD(ERROR_SUCCESS), let list
        else { return nil }
        defer { LocalFree(descriptor) }
        var control: SECURITY_DESCRIPTOR_CONTROL = 0
        var revision: DWORD = 0
        GetSecurityDescriptorControl(descriptor, &control, &revision)
        var own: [Identifier] = [], inherited: [Identifier] = []
        for index in 0..<DWORD(list.pointee.AceCount) {
            var entry: UnsafeMutableRawPointer?
            guard GetAce(list, index, &entry), let entry else { return nil }
            let header = entry.load(as: ACE_HEADER.self)
            guard Int32(header.AceType) == ACCESS_ALLOWED_ACE_TYPE else { continue }
            if Int32(header.AceFlags) & INHERITED_ACE != 0 { inherited.append(Identifier(entry + 8)) } else { own.append(Identifier(entry + 8)) }
        }
        return (own, inherited, Int32(control) & SE_DACL_PROTECTED != 0)
    }

    /// The list of an object made private inside a private folder: the
    /// folder's, and of its own only the private mark (and, for a file its
    /// owner may execute, the entry that is its execute bit).
    private func assertTakesPrivateFolderList(
        _ name: String, executable: Bool = false, file: StaticString = #filePath, line: UInt = #line
    ) {
        guard let found = allowed(name) else { return XCTFail("could not read the access control list of \(name)", file: file, line: line) }
        XCTAssertFalse(found.protected, "\(name) must take its folder's list", file: file, line: line)
        let own: Set<Identifier> = executable ? [.madePrivate, .currentUser] : [.madePrivate]
        XCTAssertEqual(Set(found.own), own, "\(name)'s own entries", file: file, line: line)
        XCTAssertEqual(found.own.count, own.count, file: file, line: line)
        XCTAssertTrue(Set(found.inherited).isSuperset(of: Identifier.trusted), "\(name) inherits \(found.inherited)", file: file, line: line)
    }

    /// Adds an entry to a folder's list that allows `identifier` to read and
    /// change it and what is inside, keeping the list's protection, by the
    /// call any program would make (`SetNamedSecurityInfoW`), which carries
    /// it on to what inherits. So Codex grants its sandbox a workspace.
    private func grant(_ name: String, to identifier: Identifier, mask: DWORD = 0x0013_01BF) {
        var list: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        var wide = Array(path(name).utf16) + [0]
        guard GetNamedSecurityInfoW(&wide, SE_FILE_OBJECT, DWORD(DACL_SECURITY_INFORMATION), nil, nil, &list, nil, &descriptor)
                == DWORD(ERROR_SUCCESS), let list
        else { return XCTFail("could not read the list of \(name)") }
        defer { LocalFree(descriptor) }
        var control: SECURITY_DESCRIPTOR_CONTROL = 0
        var revision: DWORD = 0
        GetSecurityDescriptorControl(descriptor, &control, &revision)
        var storage = [UInt8](repeating: 0, count: 8192)
        let code: DWORD = storage.withUnsafeMutableBytes { raw in
            let rewritten = raw.baseAddress!.assumingMemoryBound(to: ACL.self)
            guard InitializeAcl(rewritten, DWORD(raw.count), DWORD(ACL_REVISION)) else { return GetLastError() }
            for index in 0..<DWORD(list.pointee.AceCount) {
                var entry: UnsafeMutableRawPointer?
                guard GetAce(list, index, &entry), let entry else { return GetLastError() }
                let header = entry.load(as: ACE_HEADER.self)
                guard Int32(header.AceFlags) & INHERITED_ACE == 0 else { continue }
                guard AddAce(rewritten, DWORD(ACL_REVISION), DWORD.max, entry, DWORD(header.AceSize)) else { return GetLastError() }
            }
            var bytes = identifier.bytes
            guard AddAccessAllowedAceEx(rewritten, DWORD(ACL_REVISION), Self.inherited, mask, &bytes) else { return GetLastError() }
            let protection: DWORD = Int32(control) & SE_DACL_PROTECTED != 0 ? 0x8000_0000 : 0x2000_0000
            return SetNamedSecurityInfoW(&wide, SE_FILE_OBJECT, DWORD(DACL_SECURITY_INFORMATION) | protection, nil, nil, rewritten, nil)
        }
        XCTAssertEqual(code, DWORD(ERROR_SUCCESS), "could not grant \(name)")
    }

    /// Creates a file with the layer's `open`, with `mode`.
    private func create(_ name: String, mode: mode_t, file: StaticString = #filePath, line: UInt = #line) {
        let descriptor = open(path(name), O_WRONLY | O_CREAT | O_EXCL, mode)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "\(name): errno \(errno)", file: file, line: line)
        XCTAssertEqual(close(descriptor), 0, file: file, line: line)
    }

    /// Creates a directory with the layer's `mkdir`, with `mode`.
    private func createDirectory(_ name: String, mode: mode_t, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(mkdirat(AT_FDCWD, path(name), mode), 0, "\(name): errno \(errno)", file: file, line: line)
    }

    private func makeDirectory(_ name: String) throws {
        try FileManager.default.createDirectory(atPath: path(name), withIntermediateDirectories: false)
    }

    /// Whether the tests run with the Administrators group enabled.
    private var isElevated: Bool {
        var administrators = Identifier.administrators.bytes
        var member = WindowsBool(false)
        return CheckTokenMembership(nil, &administrators, &member) && member.boolValue
    }

    /// A folder of the test's that the Users group can read and search, and
    /// that passes that on to whatever is created in it. Its list is set as
    /// Windows sets a folder's (`SetNamedSecurityInfoW`), so that what is
    /// created inside is marked as having inherited it.
    private func makeFolderOpenToUsers(_ name: String) throws {
        try makeDirectory(name)
        openToUsers(name)
    }

    /// Sets a folder's list as `makeFolderOpenToUsers` does. The system works
    /// out again what everything below that inherits has.
    private func openToUsers(_ name: String) {
        var storage = [UInt8](repeating: 0, count: 4096)
        let code: DWORD = storage.withUnsafeMutableBytes { raw in
            let list = raw.baseAddress!.assumingMemoryBound(to: ACL.self)
            guard InitializeAcl(list, DWORD(raw.count), DWORD(ACL_REVISION)) else { return GetLastError() }
            for (identifier, mask) in [(Identifier.currentUser, Self.fullControl), (.system, Self.fullControl),
                                       (.administrators, Self.fullControl), (.users, Self.readAndExecute)] {
                var bytes = identifier.bytes
                guard AddAccessAllowedAceEx(list, DWORD(ACL_REVISION), Self.inherited, mask, &bytes) else { return GetLastError() }
            }
            var name = Array(path(name).utf16) + [0]
            // PROTECTED_DACL_SECURITY_INFORMATION: the folder above adds nothing.
            return SetNamedSecurityInfoW(&name, SE_FILE_OBJECT, DWORD(DACL_SECURITY_INFORMATION) | 0x8000_0000, nil, nil, list, nil)
        }
        XCTAssertEqual(code, DWORD(ERROR_SUCCESS), "could not set the access control list of \(name)")
    }

    // MARK: The current user

    func testUserNumberIsStableAndNotZero() {
        XCTAssertNotEqual(getuid(), 0)
        XCTAssertEqual(getuid(), getuid())
    }

    // MARK: Creating

    func testPrivateDirectoryIsPrivateAndReadsBackAsCreated() throws {
        let parent = open(path(""), O_RDONLY | O_DIRECTORY)
        XCTAssertEqual(mkdirat(parent, "private", 0o700), 0, "errno \(errno)")

        let info = status("private")
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFDIR)
        XCTAssertEqual(info.st_mode & 0o777, 0o700)
        XCTAssertEqual(info.st_uid, getuid())
        assertPrivateList("private", isFolder: true)
        // The check Mac code makes, on a descriptor.
        let directory = openat(parent, "private", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var opened = stat()
        XCTAssertTrue(fstat(directory, &opened) == 0 && opened.st_uid == getuid() && opened.st_mode & 0o777 == 0o700)

        // What is made inside by any means is private too, because the list
        // passes on; a file so made is no program (see the execute bits below).
        try make("private/by-foundation", containing: "x")
        XCTAssertEqual(permissions("private/by-foundation"), 0o600)
        XCTAssertEqual(Set(access("private/by-foundation")?.allowed ?? []), Identifier.trusted)
        XCTAssertEqual(close(directory), 0)
        XCTAssertEqual(close(parent), 0)
    }

    func testPrivateFilesArePrivateWhereverTheyAreCreated() throws {
        // In a folder that is open to the Users group: the worst case for a private file.
        try makeFolderOpenToUsers("open")
        let parent = open(path("open"), O_RDONLY | O_DIRECTORY)

        let byPath = open(path("open/by-path"), O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(byPath, 0, "errno \(errno)")
        XCTAssertEqual(writeAll(byPath, "mine"), 4)
        var info = stat()
        XCTAssertEqual(fstat(byPath, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        XCTAssertEqual(info.st_uid, getuid())
        XCTAssertEqual(close(byPath), 0)
        assertPrivateList("open/by-path")
        XCTAssertEqual(permissions("open/by-path"), 0o600)

        let relative = openat(parent, "relative", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(relative, 0, "errno \(errno)")
        XCTAssertEqual(close(relative), 0)
        assertPrivateList("open/relative")
        XCTAssertEqual(permissions("open/relative"), 0o600)

        XCTAssertEqual(mkdirat(parent, "folder", 0o700), 0)
        assertPrivateList("open/folder", isFolder: true)
        XCTAssertEqual(permissions("open/folder"), 0o700)

        XCTAssertEqual(mkfifo(path("open/fifo"), 0o600), 0, "errno \(errno)")
        assertPrivateList("open/fifo")
        XCTAssertEqual(unlinkat(parent, "fifo", 0), 0)

        // The owner's bits are kept as asked.
        let readOnly = openat(parent, "read-only", O_WRONLY | O_CREAT | O_EXCL, 0o400)
        XCTAssertGreaterThanOrEqual(readOnly, 0)
        XCTAssertEqual(close(readOnly), 0)
        XCTAssertEqual(permissions("open/read-only"), 0o400)
        assertPrivateList("open/read-only")
        // (An elevated process may write anyway: administrators are granted everything.)
        if !isElevated { assertFails(open(path("open/read-only"), O_WRONLY), EACCES) }

        // An existing file keeps the list it has: the mode is for creation only.
        try make("open/existing", containing: "x")
        let existing = open(path("open/existing"), O_RDWR | O_CREAT, 0o600)
        XCTAssertGreaterThanOrEqual(existing, 0)
        XCTAssertEqual(close(existing), 0)
        XCTAssertEqual(permissions("open/existing"), 0o644)
        XCTAssertEqual(close(parent), 0)
    }

    func testSharedModeInheritsFromTheFolder() throws {
        try makeFolderOpenToUsers("open")
        let parent = open(path("open"), O_RDONLY | O_DIRECTORY)
        XCTAssertEqual(permissions("open"), 0o755)

        // Asked for with group and other bits, the new directory takes the
        // folder's list, in which the Users group may read and search.
        XCTAssertEqual(mkdirat(parent, "shared", 0o755), 0, "errno \(errno)")
        let info = status("open/shared")
        XCTAssertEqual(info.st_mode & 0o777, 0o755)
        XCTAssertEqual(info.st_uid, getuid())
        XCTAssertTrue(access("open/shared")?.allowed.contains(.users) == true)
        XCTAssertFalse(info.st_uid == getuid() && info.st_mode & 0o777 == 0o700, "the check for a private folder must fail")

        let file = openat(parent, "shared.txt", O_WRONLY | O_CREAT | O_EXCL, 0o644)
        XCTAssertGreaterThanOrEqual(file, 0)
        XCTAssertEqual(close(file), 0)
        XCTAssertEqual(permissions("open/shared.txt"), 0o644)
        XCTAssertEqual(close(parent), 0)
    }

    /// A shared mode that withholds writing from a folder's owner keeps new
    /// items out of it, as on a Mac, until the mode says otherwise; what
    /// others may do stays what the folder above passes on.
    func testAFolderItsOwnerMayNotWriteTakesNothingNew() throws {
        try makeFolderOpenToUsers("open")
        let parent = open(path("open"), O_RDONLY | O_DIRECTORY)
        XCTAssertEqual(mkdirat(parent, "changed", 0o755), 0)
        try make("open/changed/inside", containing: "x")
        try make("open/outside", containing: "y")
        XCTAssertEqual(chmod(path("open/changed"), 0o555), 0, "errno \(errno)")
        // Made with the mode it is the same.
        XCTAssertEqual(mkdirat(parent, "made", 0o555), 0, "errno \(errno)")

        for name in ["changed", "made"] {
            let folder = "open/" + name
            XCTAssertEqual(permissions(folder), 0o555)
            XCTAssertTrue(access(folder)?.allowed.contains(.users) == true)
            XCTAssertEqual(access(folder)?.protected, false)
            XCTAssertEqual(status(folder).st_flags, 0)
            assertFails(WSUDarwin.access(path(folder), W_OK), EACCES)
            XCTAssertEqual(WSUDarwin.access(path(folder), R_OK | X_OK), 0)
            assertFails(open(path(folder + "/new"), O_WRONLY | O_CREAT, 0o644), EACCES)
            assertFails(mkdirat(AT_FDCWD, path(folder + "/new"), 0o755), EACCES)
            assertFails(rename(path("open/outside"), path(folder + "/new")), EACCES)
            XCTAssertThrowsError(try Data("x".utf8).write(to: URL(fileURLWithPath: path(folder + "/new"))))
            XCTAssertThrowsError(try Data("x".utf8).write(to: URL(fileURLWithPath: path(folder + "/new")), options: .atomic))
        }
        // What is inside keeps its own mode, and can be read and written.
        assertFails(rename(path("open/changed/inside"), path("open/changed/other")), EACCES)
        XCTAssertEqual(permissions("open/changed/inside"), 0o644)
        try Data("z".utf8).write(to: URL(fileURLWithPath: path("open/changed/inside")))

        for name in ["changed", "made"] {
            XCTAssertEqual(chmod(path("open/" + name), 0o755), 0, "errno \(errno)")
            XCTAssertEqual(permissions("open/" + name), 0o755)
            try make("open/" + name + "/new", containing: "x")
        }
        XCTAssertEqual(rename(path("open/changed/inside"), path("open/changed/other")), 0)
        XCTAssertEqual(close(parent), 0)
    }

    /// A private mode that withholds writing from a folder's owner keeps new
    /// items out of it, and changes nothing of what is inside.
    func testAPrivateFolderItsOwnerMayNotWriteLeavesItsContentsAlone() throws {
        XCTAssertEqual(mkdirat(AT_FDCWD, path("private"), 0o700), 0)
        XCTAssertEqual(mkdirat(AT_FDCWD, path("private/package"), 0o755), 0)
        try make("private/package/manifest", containing: "x")
        XCTAssertEqual(chmod(path("private"), 0o500), 0, "errno \(errno)")
        assertPrivateList("private", isFolder: true)
        XCTAssertEqual(permissions("private"), 0o500)
        XCTAssertEqual(WSUDarwin.access(path("private"), R_OK | X_OK), 0)
        assertFails(WSUDarwin.access(path("private"), W_OK), EACCES)
        assertFails(open(path("private/new"), O_WRONLY | O_CREAT, 0o644), EACCES)
        assertFails(mkdirat(AT_FDCWD, path("private/new"), 0o755), EACCES)
        assertFails(rename(path("private/package"), path("private/renamed")), EACCES)

        XCTAssertEqual(permissions("private/package") & 0o700, 0o700)
        try make("private/package/new", containing: "y")
        try Data("z".utf8).write(to: URL(fileURLWithPath: path("private/package/manifest")), options: .atomic)
        XCTAssertEqual(chmod(path("private/package/new"), 0o600), 0, "errno \(errno)")
        XCTAssertEqual(unlink(path("private/package/new")), 0, "errno \(errno)")

        XCTAssertEqual(chmod(path("private"), 0o700), 0, "errno \(errno)")
        assertPrivateList("private", isFolder: true)
        XCTAssertEqual(rename(path("private/package"), path("private/renamed")), 0, "errno \(errno)")

        // Nothing in a folder that may not be searched can be reached.
        try make("private/file", containing: "x")
        XCTAssertEqual(chmod(path("private"), 0), 0, "errno \(errno)")
        assertFails(open(path("private/file"), O_RDONLY), EACCES)
        for mode: mode_t in [0o700, 0o755] {
            XCTAssertEqual(chmod(path("private"), mode), 0, "errno \(errno)")
            XCTAssertEqual(permissions("private") & 0o700, 0o700)
            XCTAssertEqual(try String(contentsOfFile: path("private/file"), encoding: .utf8), "x")
            XCTAssertEqual(chmod(path("private"), 0), 0, "errno \(errno)")
        }
        XCTAssertEqual(chmod(path("private"), 0o700), 0, "errno \(errno)")
    }

    /// Listing and searching are withheld the same way, and a folder that is
    /// given nothing by the one above it holds to its mode too.
    func testASharedModeWithholdsListingAndSearching() throws {
        try makeFolderOpenToUsers("open")
        XCTAssertEqual(mkdirat(AT_FDCWD, path("open/folder"), 0o755), 0)
        try make("open/folder/inside", containing: "x")
        XCTAssertEqual(chmod(path("open/folder"), 0o355), 0, "errno \(errno)")
        XCTAssertEqual(permissions("open/folder"), 0o355)
        assertFails(open(path("open/folder"), O_RDONLY | O_DIRECTORY), EACCES)
        XCTAssertEqual(permissions("open/folder/inside"), 0o644)
        XCTAssertEqual(chmod(path("open/folder"), 0o655), 0, "errno \(errno)")
        XCTAssertEqual(permissions("open/folder"), 0o655)
        XCTAssertEqual(chmod(path("open/folder"), 0o755), 0, "errno \(errno)")
        XCTAssertEqual(permissions("open/folder"), 0o755)

        try makeDirectory("closed")
        setAccess("closed", [Entry(identifier: .currentUser, mask: Self.fullControl)])
        XCTAssertEqual(mkdirat(AT_FDCWD, path("closed/folder"), 0o555), 0, "errno \(errno)")
        assertFails(mkdirat(AT_FDCWD, path("closed/folder/new"), 0o755), EACCES)
        XCTAssertEqual(permissions("closed/folder") & 0o700, 0o500)
        XCTAssertEqual(chmod(path("closed/folder"), 0o755), 0, "errno \(errno)")
        XCTAssertEqual(mkdirat(AT_FDCWD, path("closed/folder/new"), 0o755), 0, "errno \(errno)")
    }

    // MARK: Execute bits

    /// A regular file's execute bits are its own entries': the right to
    /// execute that a folder passes on to every file in it gives none, as a
    /// Mac gives a new file none. A mode that lets the owner execute it adds
    /// the entry that does; a private mode's list says so itself.
    func testAFileIsExecutableOnlyOnceGivenTheBit() throws {
        try makeFolderOpenToUsers("open")
        let parent = open(path("open"), O_RDONLY | O_DIRECTORY)
        defer { XCTAssertEqual(close(parent), 0) }

        try make("open/written", containing: "x")
        XCTAssertEqual(permissions("open/written"), 0o644, "a folder's right to execute makes no file a program")
        XCTAssertEqual(_wsuChangeMode(ofItemAtPath: path("open/written"), to: 0o755), 0)
        XCTAssertEqual(permissions("open/written"), 0o744, "the owner may execute; the Users group reads, as the folder has it")
        XCTAssertTrue(access("open/written")?.allowed.contains(.users) == true, "still the folder's list")
        XCTAssertFalse(access("open/written")?.protected ?? true)
        XCTAssertEqual(_wsuChangeMode(ofItemAtPath: path("open/written"), to: 0o644), 0)
        XCTAssertEqual(permissions("open/written"), 0o644)
        XCTAssertEqual(_wsuChangeMode(ofItemAtPath: path("open/written"), to: 0o700), 0)
        XCTAssertEqual(permissions("open/written"), 0o700)
        XCTAssertEqual(_wsuChangeMode(ofItemAtPath: path("open/written"), to: 0o600), 0)
        XCTAssertEqual(permissions("open/written"), 0o600)

        for (name, mode, expected) in [("rwxr-xr-x", mode_t(0o755), mode_t(0o744)), ("rw-r--r--", 0o644, 0o644),
                                       ("rwx", 0o700, 0o700), ("rw", 0o600, 0o600)] {
            let byPath = open(path("open/\(name)"), O_WRONLY | O_CREAT | O_EXCL, mode)
            XCTAssertGreaterThanOrEqual(byPath, 0, "errno \(errno)")
            var info = stat()
            XCTAssertEqual(fstat(byPath, &info), 0)
            XCTAssertEqual(info.st_mode & 0o777, expected, name)
            XCTAssertEqual(close(byPath), 0)
            let relative = openat(parent, "\(name).relative", O_WRONLY | O_CREAT | O_EXCL, mode)
            XCTAssertGreaterThanOrEqual(relative, 0, "errno \(errno)")
            XCTAssertEqual(close(relative), 0)
            XCTAssertEqual(permissions("open/\(name).relative"), expected, name)
        }
        // An existing file keeps what it has: the mode is for creation only.
        let again = open(path("open/rw-r--r--"), O_WRONLY | O_CREAT, 0o755)
        XCTAssertEqual(close(again), 0)
        XCTAssertEqual(permissions("open/rw-r--r--"), 0o644)

        // A program Windows runs is one as its folder's list has it.
        try make("open/tool.exe", containing: "MZ")
        try make("open/TOOL2.COM", containing: "MZ")
        XCTAssertEqual(permissions("open/tool.exe"), 0o755)
        XCTAssertEqual(permissions("open/TOOL2.COM"), 0o755)
        // A folder keeps the right to search that its folder passes on.
        XCTAssertEqual(mkdirat(parent, "folder", 0o755), 0)
        XCTAssertEqual(permissions("open/folder"), 0o755)
    }

    // MARK: Inside a private folder

    /// The private mark is the capability Windows derives from its name.
    func testThePrivateMarkIsTheCapabilityOfItsName() throws {
        typealias Derive = @convention(c) (
            UnsafePointer<UInt16>?, UnsafeMutablePointer<UnsafeMutablePointer<PSID?>?>?, UnsafeMutablePointer<DWORD>?,
            UnsafeMutablePointer<UnsafeMutablePointer<PSID?>?>?, UnsafeMutablePointer<DWORD>?
        ) -> WindowsBool
        let module = "kernelbase.dll".withCString(encodedAs: UTF16.self) { GetModuleHandleW($0) }
        guard let module, let address = GetProcAddress(module, "DeriveCapabilitySidsFromName") else {
            throw XCTSkip("this Windows cannot derive a capability's identifier")
        }
        let derive = unsafeBitCast(address, to: Derive.self)
        var groups: UnsafeMutablePointer<PSID?>?, identifiers: UnsafeMutablePointer<PSID?>?
        var groupCount: DWORD = 0, count: DWORD = 0
        let derived = "wsu.madePrivate".withCString(encodedAs: UTF16.self) { derive($0, &groups, &groupCount, &identifiers, &count) }
        XCTAssertTrue(derived.boolValue)
        defer {
            for index in 0..<Int(groupCount) { LocalFree(groups?[index]) }
            for index in 0..<Int(count) { LocalFree(identifiers?[index]) }
            LocalFree(groups)
            LocalFree(identifiers)
        }
        let first = try XCTUnwrap(identifiers?[0])
        XCTAssertEqual(Identifier(first), .madePrivate)
    }

    /// What is made private inside a folder made private takes that folder's
    /// list, which is private too, so that what the folder's owner grants on
    /// the folder later reaches it: Codex's sandbox runs as an account of its
    /// own, and is granted the workspace and nothing else.
    func testWhatIsMadePrivateInAPrivateFolderTakesItsList() throws {
        createDirectory("task", mode: 0o700)
        assertPrivateList("task", isFolder: true)
        XCTAssertEqual(permissions("task"), 0o700)

        // Made before anybody else is granted the folder: by a descriptor, by
        // path, below a folder that itself took the list, and a program.
        let task = open(path("task"), O_RDONLY | O_DIRECTORY)
        let early = openat(task, "early.txt", O_WRONLY | O_CREAT | O_EXCL, 0o600)
        XCTAssertGreaterThanOrEqual(early, 0, "errno \(errno)")
        XCTAssertEqual(writeAll(early, "early"), 5)
        XCTAssertEqual(close(early), 0)
        XCTAssertEqual(mkdirat(task, "context", 0o700), 0, "errno \(errno)")
        XCTAssertEqual(close(task), 0)
        create("task/context/layout.json", mode: 0o600)
        create("task/tool", mode: 0o700)
        for name in ["task/early.txt", "task/context", "task/context/layout.json"] { assertTakesPrivateFolderList(name) }
        assertTakesPrivateFolderList("task/tool", executable: true)
        // As private as before, and read back as created.
        for (name, mode) in [("task/early.txt", mode_t(0o600)), ("task/context", 0o700), ("task/context/layout.json", 0o600),
                             ("task/tool", 0o700)] {
            let info = status(name)
            XCTAssertEqual(info.st_mode & 0o777, mode, name)
            XCTAssertEqual(info.st_uid, getuid(), name)
            XCTAssertEqual(Set(access(name)?.allowed ?? []).subtracting([.madePrivate]), Identifier.trusted, name)
        }
        XCTAssertEqual(contents("task/early.txt"), "early")

        // The folder's owner grants it to somebody: what is inside follows,
        // and so does what is made afterwards.
        grant("task", to: .agent)
        create("task/late.txt", mode: 0o600)
        createDirectory("task/renders", mode: 0o700)
        create("task/renders/view.png", mode: 0o600)
        for name in ["task/early.txt", "task/context", "task/context/layout.json", "task/tool", "task/late.txt", "task/renders",
                     "task/renders/view.png"] {
            XCTAssertTrue(access(name)?.allowed.contains(.agent) == true, "\(name) does not have the folder's grant")
        }
        // Which the bits show: it is no longer the user's alone.
        XCTAssertNotEqual(permissions("task/early.txt") & 0o077, 0)
        // A chmod to a private mode inside the folder takes its list too.
        try make("task/written.txt", containing: "x")
        XCTAssertEqual(_wsuChangeMode(ofItemAtPath: path("task/written.txt"), to: 0o600), 0)
        assertTakesPrivateFolderList("task/written.txt")
        XCTAssertTrue(access("task/written.txt")?.allowed.contains(.agent) == true)
    }

    /// A file that stays open while its folder is renamed is open by a name
    /// that is gone (HeldFiles.swift). Its mode is the file's all the same,
    /// by the list of the folder the file is in.
    func testModeThroughADescriptorWhoseFolderWasRenamed() throws {
        try makeFolderOpenToUsers("shared")
        createDirectory("private", mode: 0o700)
        for place in ["shared", "private"] {
            try makeDirectory(place + "/folder")
            create(place + "/folder/held", mode: 0o600)
            let held = open(path(place + "/folder/held"), O_RDONLY)
            XCTAssertGreaterThanOrEqual(held, 0, "errno \(errno)")
            XCTAssertEqual(rename(path(place + "/folder"), path(place + "/moved")), 0, "errno \(errno)")
            let file = place + "/moved/held", beside = place + "/moved/beside"
            create(beside, mode: 0o600)
            for mode: mode_t in [0o644, 0o755, 0o600, 0o400, 0o644] {
                XCTAssertEqual(fchmod(held, mode), 0, "errno \(errno)")
                XCTAssertEqual(chmod(path(beside), mode), 0, "errno \(errno)")
                let message = "\(place) \(String(mode, radix: 8))"
                XCTAssertEqual(permissions(file), permissions(beside), message)
                let found = try XCTUnwrap(allowed(file)), expected = try XCTUnwrap(allowed(beside))
                XCTAssertEqual(found.own, expected.own, message)
                XCTAssertEqual(found.inherited, expected.inherited, message)
                XCTAssertEqual(found.protected, expected.protected, message)
            }
            XCTAssertEqual(close(held), 0)
        }
    }

    /// Elsewhere, and where taking the list would give anybody more than the
    /// mode says, a private object keeps a list of its own.
    func testAPrivateObjectKeepsAListOfItsOwnWhereTheFolderCannotKeepIt() throws {
        // A folder with a private list that the layer did not make: the
        // user's profile folder has one, and names another account besides.
        try makeDirectory("plain")
        setAccess("plain", [
            Entry(identifier: .currentUser, mask: Self.fullControl, flags: Self.inherited),
            Entry(identifier: .system, mask: Self.fullControl, flags: Self.inherited),
            Entry(identifier: .administrators, mask: Self.fullControl, flags: Self.inherited),
        ])
        create("plain/file", mode: 0o600)
        assertPrivateList("plain/file")

        createDirectory("task", mode: 0o700)
        // A mode that withholds reading or writing from the owner.
        create("task/read-only", mode: 0o400)
        assertPrivateList("task/read-only")
        XCTAssertEqual(permissions("task/read-only"), 0o400)
        createDirectory("task/unwritable", mode: 0o500)
        assertPrivateList("task/unwritable", isFolder: true)
        // A FIFO's marker keeps the list it is made with.
        XCTAssertEqual(mkfifo(path("task/fifo"), 0o600), 0, "errno \(errno)")
        assertPrivateList("task/fifo")
        XCTAssertEqual(unlink(path("task/fifo")), 0)

        // A folder inside that passes on to somebody the private folder does
        // not grant: an entry somebody added there...
        createDirectory("task/added", mode: 0o755)
        grant("task/added", to: .users, mask: Self.readAndExecute)
        create("task/added/file", mode: 0o600)
        assertPrivateList("task/added/file")
        // ...or one a folder moved in from elsewhere still carries.
        try makeFolderOpenToUsers("open")
        try makeDirectory("open/moved")
        XCTAssertTrue(access("open/moved")?.allowed.contains(.users) == true)
        let moved = path("open/moved").withCString(encodedAs: UTF16.self) { from in
            path("task/moved").withCString(encodedAs: UTF16.self) { MoveFileExW(from, $0, 0) }
        }
        XCTAssertTrue(moved)
        XCTAssertTrue(access("task/moved")?.allowed.contains(.users) == true, "the move kept the list")
        create("task/moved/file", mode: 0o600)
        assertPrivateList("task/moved/file")
    }

    /// A sandboxed launch granted a folder inside a private folder, as a
    /// child's output folder can be: what is made private there afterwards
    /// takes the folder's list, the launch's entry with it, as a Mac's
    /// sandbox lets its child into the user's private files below its
    /// folders. Any other capability is somebody else.
    func testALaunchsGrantOnAFolderInsideAPrivateFolderKeepsItPrivate() throws {
        createDirectory("task", mode: 0o700)
        createDirectory("task/output", mode: 0o700)
        grant("task/output", to: .launch)
        createDirectory("task/output/request", mode: 0o700)
        create("task/output/request/request.json", mode: 0o600)
        create("task/output/lease", mode: 0o600)
        for name in ["task/output/request", "task/output/request/request.json", "task/output/lease"] {
            assertTakesPrivateFolderList(name)
            XCTAssertTrue(access(name)?.allowed.contains(.launch) == true, "\(name) does not have the launch's grant")
        }

        // internetClient, which many packaged apps hold, and an identifier
        // that differs from a launch's in its tag.
        for (name, other) in [("client", Identifier("S-1-15-3-1")),
                              ("almost", Identifier("S-1-15-3-1024-1465079123-1095648323-11-22-33-44-55-66"))] {
            createDirectory("task/\(name)", mode: 0o700)
            grant("task/\(name)", to: other)
            createDirectory("task/\(name)/request", mode: 0o700)
            create("task/\(name)/file", mode: 0o600)
            assertPrivateList("task/\(name)/request", isFolder: true)
            assertPrivateList("task/\(name)/file")
        }
    }

    /// A private folder given a shared mode opens up what takes its list. What
    /// was made private there keeps the list it had: on a Mac a chmod of a
    /// folder leaves a private file private.
    func testOpeningAPrivateFolderUpLeavesWhatWasMadePrivateInItAsItWas() throws {
        try makeFolderOpenToUsers("open")
        createDirectory("open/task", mode: 0o700)
        create("open/task/kept.txt", mode: 0o600)
        createDirectory("open/task/kept", mode: 0o700)
        create("open/task/kept/inside.txt", mode: 0o600)
        createDirectory("open/task/plain", mode: 0o755)
        create("open/task/plain/deep.txt", mode: 0o600)
        try make("open/task/plain.txt", containing: "x")
        grant("open/task", to: .agent)

        XCTAssertEqual(_wsuChangeMode(ofItemAtPath: path("open/task"), to: 0o755), 0, "errno \(errno)")
        XCTAssertTrue(access("open/task")?.allowed.contains(.users) == true, "the folder takes its folder's list")
        // Made private: the list each had, the grant included, as its own.
        for name in ["open/task/kept.txt", "open/task/kept", "open/task/plain/deep.txt"] {
            guard let found = allowed(name) else { return XCTFail("could not read \(name)") }
            XCTAssertTrue(found.protected, name)
            XCTAssertEqual(Set(found.own), Identifier.trusted.union([.madePrivate, .agent]), name)
            XCTAssertEqual(found.inherited, [], name)
        }
        // Below a folder so locked, nothing changed either.
        XCTAssertFalse(access("open/task/kept/inside.txt")?.allowed.contains(.users) ?? true)
        // What was not made private follows its folder, as on a Mac a file
        // made with no mode is readable once its folder is.
        XCTAssertTrue(access("open/task/plain")?.allowed.contains(.users) == true)
        XCTAssertTrue(access("open/task/plain.txt")?.allowed.contains(.users) == true)
    }

    /// What was made private moves out of a private folder with the list it
    /// has, kept as its own: Windows works a moved item's list out again
    /// from its new folder's the next time that changes.
    func testMovingWhatWasMadePrivateOutOfAPrivateFolderKeepsItPrivate() throws {
        try makeFolderOpenToUsers("open")
        createDirectory("task", mode: 0o700)
        // A rename within the folder changes nothing: so an app writes a file
        // under another name and puts it in place.
        create("task/draft", mode: 0o600)
        XCTAssertEqual(rename(path("task/draft"), path("task/final")), 0, "errno \(errno)")
        assertTakesPrivateFolderList("task/final")
        // Nor does a move to another private folder.
        createDirectory("other", mode: 0o700)
        XCTAssertEqual(rename(path("task/final"), path("other/final")), 0, "errno \(errno)")
        assertTakesPrivateFolderList("other/final")
        grant("other", to: .agent)
        XCTAssertTrue(access("other/final")?.allowed.contains(.agent) == true)

        create("task/out.txt", mode: 0o600)
        createDirectory("task/bundle", mode: 0o755)
        create("task/bundle/inner.txt", mode: 0o600)
        XCTAssertEqual(rename(path("task/out.txt"), path("open/out.txt")), 0, "errno \(errno)")
        XCTAssertEqual(rename(path("task/bundle"), path("open/bundle")), 0, "errno \(errno)")
        // The folder's list changes, and the system carries it on.
        openToUsers("open")
        for name in ["open/out.txt", "open/bundle/inner.txt"] {
            XCTAssertTrue(allowed(name)?.protected == true, name)
            XCTAssertFalse(access(name)?.allowed.contains(.users) ?? true, "\(name) was opened by its new folder")
            XCTAssertEqual(permissions(name), 0o600, name)
        }
        XCTAssertTrue(access("open/bundle")?.allowed.contains(.users) == true, "a folder made with a shared mode follows its folder")
    }

    // MARK: Reading

    func testListForEveryoneReadsBackAsShared() throws {
        try makeDirectory("everyone")
        setAccess("everyone", [
            Entry(identifier: .currentUser, mask: Self.fullControl),
            Entry(identifier: .everyone, mask: Self.fullControl),
        ])
        XCTAssertEqual(permissions("everyone"), 0o777)
        XCTAssertEqual(status("everyone").st_uid, getuid())

        setAccess("everyone", [
            Entry(identifier: .currentUser, mask: Self.fullControl),
            Entry(identifier: .everyone, mask: Self.readAndExecute),
        ])
        XCTAssertEqual(permissions("everyone"), 0o755)
        setAccess("everyone", [
            Entry(identifier: .currentUser, mask: Self.fullControl),
            Entry(identifier: .everyone, mask: Self.readOnly),
        ])
        XCTAssertEqual(permissions("everyone"), 0o744)
        // Being allowed to rewrite the list is being allowed everything.
        setAccess("everyone", [
            Entry(identifier: .currentUser, mask: Self.fullControl),
            Entry(identifier: .everyone, mask: DWORD(WRITE_DAC)),
        ])
        XCTAssertEqual(permissions("everyone"), 0o777)

        // The same through a descriptor.
        let descriptor = open(path("everyone"), O_RDONLY | O_DIRECTORY)
        var info = stat()
        XCTAssertEqual(fstat(descriptor, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o777)
        XCTAssertEqual(close(descriptor), 0)
    }

    func testOnlyTrustedIdentitiesReadBackAsPrivate() throws {
        try makeDirectory("folder")
        // The owner, the system account and administrators: private.
        setAccess("folder", [
            Entry(identifier: .currentUser, mask: Self.fullControl),
            Entry(identifier: .system, mask: Self.fullControl),
            Entry(identifier: .administrators, mask: Self.fullControl),
        ])
        XCTAssertEqual(permissions("folder"), 0o700)

        // Anybody else is "other": a group, another account, and an
        // identifier that names nothing this machine knows.
        for outsider in [Identifier.users, .authenticatedUsers, Identifier("S-1-5-21-1111111111-2222222222-3333333333-1234"),
                         Identifier("S-1-5-32-545"), Identifier("S-1-15-2-1")] {
            setAccess("folder", [
                Entry(identifier: .currentUser, mask: Self.fullControl),
                Entry(identifier: .system, mask: Self.fullControl),
                Entry(identifier: outsider, mask: Self.readAndExecute),
            ])
            XCTAssertEqual(permissions("folder"), 0o755, "an entry for \(outsider)")
        }

        // An entry that only passes on to children counts: what is created
        // inside would be open to that identity.
        setAccess("folder", [
            Entry(identifier: .currentUser, mask: Self.fullControl),
            Entry(identifier: .everyone, mask: DWORD(GENERIC_READ), flags: Self.inherited | DWORD(INHERIT_ONLY_ACE)),
        ])
        XCTAssertEqual(permissions("folder"), 0o744)
        // A denial does not make a shared folder private.
        setAccess("folder", [
            Entry(identifier: .everyone, mask: DWORD(FILE_WRITE_DATA), allows: false),
            Entry(identifier: .currentUser, mask: Self.fullControl),
            Entry(identifier: .everyone, mask: Self.readAndExecute),
        ])
        XCTAssertEqual(permissions("folder") & 0o077, 0o055)

        // No list at all: everyone may do everything.
        setAccess("folder", nil)
        XCTAssertEqual(permissions("folder"), 0o777)
        // An empty list: nobody may do anything, the owner included.
        setAccess("folder", [])
        XCTAssertEqual(permissions("folder"), 0o000)
        // The owner's bits follow what the owner is granted.
        setAccess("folder", [Entry(identifier: .currentUser, mask: Self.readAndExecute)])
        XCTAssertEqual(permissions("folder"), 0o500)
        setAccess("folder", [Entry(identifier: .currentUser, mask: Self.fullControl)])
        XCTAssertEqual(permissions("folder"), 0o700)
    }

    /// A file somebody else owns is never reported as the user's.
    func testFilesOfOtherOwnersAreNotTheUsers() throws {
        var info = stat()
        for system in ["C:/Windows", "C:/Windows/System32/kernel32.dll", "C:/Windows/System32/drivers/etc/hosts"] {
            guard lstat(system, &info) == 0 else { continue }
            let owner = try XCTUnwrap(ownerOutsideTheFolder(system))
            guard owner != .currentUser, owner != .administrators else { continue }
            XCTAssertNotEqual(info.st_uid, getuid(), "\(system) is owned by \(owner)")
            XCTAssertNotEqual(info.st_mode & 0o077, 0, "\(system) is readable by other users")
        }
        // The Windows directory is not the user's on any ordinary machine.
        XCTAssertEqual(lstat("C:/Windows", &info), 0)
        XCTAssertNotEqual(info.st_uid, getuid())
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFDIR)
    }

    private func ownerOutsideTheFolder(_ fullPath: String) -> Identifier? {
        var size: DWORD = 0
        let wanted = DWORD(OWNER_SECURITY_INFORMATION)
        fullPath.withCString(encodedAs: UTF16.self) { _ = GetFileSecurityW($0, wanted, nil, 0, &size) }
        guard size > 0 else { return nil }
        let descriptor = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { descriptor.deallocate() }
        guard fullPath.withCString(encodedAs: UTF16.self, { GetFileSecurityW($0, wanted, descriptor, size, &size) }) else { return nil }
        var owner: PSID?
        var defaulted = WindowsBool(false)
        guard GetSecurityDescriptorOwner(descriptor, &owner, &defaulted), let owner else { return nil }
        return Identifier(owner)
    }
}
