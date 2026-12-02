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

    private func assertPrivateList(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let found = access(name) else { return XCTFail("could not read the access control list of \(name)", file: file, line: line) }
        XCTAssertEqual(Set(found.allowed), Identifier.trusted, "\(name) names \(found.allowed)", file: file, line: line)
        XCTAssertEqual(found.allowed.count, 3, file: file, line: line)
        XCTAssertTrue(found.protected, "\(name) must not inherit from its folder", file: file, line: line)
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
        assertPrivateList("private")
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
        assertPrivateList("open/folder")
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
