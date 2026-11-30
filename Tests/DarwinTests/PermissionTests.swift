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
    /// that passes that on to whatever is created in it.
    private func makeFolderOpenToUsers(_ name: String) throws {
        try makeDirectory(name)
        setAccess(name, [
            Entry(identifier: .currentUser, mask: Self.fullControl, flags: Self.inherited),
            Entry(identifier: .system, mask: Self.fullControl, flags: Self.inherited),
            Entry(identifier: .administrators, mask: Self.fullControl, flags: Self.inherited),
            Entry(identifier: .users, mask: Self.readAndExecute, flags: Self.inherited),
        ])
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

        // What is made inside by any means is private too, because the list passes on.
        try make("private/by-foundation", containing: "x")
        XCTAssertEqual(permissions("private/by-foundation"), 0o700)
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
        XCTAssertEqual(permissions("open/existing"), 0o755)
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
        XCTAssertEqual(permissions("open/shared.txt"), 0o755)
        XCTAssertEqual(close(parent), 0)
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

    /// A folder under the user's profile that nobody else can reach reports
    /// `0o700` without anything having been done to it. Mac code relies on
    /// that for the folders it makes with Foundation.
    func testFolderMadeByFoundationInThePrivateTemporaryDirectory() throws {
        try makeDirectory("plain")
        guard let found = access("plain") else { return XCTFail("could not read the access control list") }
        guard Set(found.allowed).isSubset(of: Identifier.trusted) else {
            throw XCTSkip("the temporary directory on this machine is open to \(Set(found.allowed).subtracting(Identifier.trusted)), so a folder in it is not private")
        }
        guard found.owner == .currentUser else {
            throw XCTSkip("new files on this machine are owned by \(found.owner), not by the user: the process is elevated")
        }
        let info = status("plain")
        XCTAssertEqual(info.st_uid, getuid())
        XCTAssertEqual(info.st_mode & 0o777, 0o700)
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
