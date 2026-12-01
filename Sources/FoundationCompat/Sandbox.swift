import WinSDK

// The sandbox: Docs/process-and-sandbox.md, "Enforcing it".
//
// A sandboxed child runs in an AppContainer, inside a job object. The
// AppContainer's identity has no access to the user's files; the launcher
// adds entries to the access control lists of the places the profile names,
// and takes the ones it added for one launch away again when the launch ends.
//
// There is no weaker mode. Every step here either succeeds or throws a
// message that says what could not be done and why, and `Process.run()`
// then starts nothing.

/// A security identifier in memory of its own.
internal final class SecurityIdentifier {
    let pointer: UnsafeMutableRawPointer
    let subAuthorities: [UInt32]

    /// `S-1-<authority>-<subAuthorities...>`.
    init(authority: UInt8, subAuthorities: [UInt32]) {
        self.subAuthorities = subAuthorities
        pointer = UnsafeMutableRawPointer.allocate(byteCount: 8 + 4 * subAuthorities.count, alignment: 4)
        let bytes = pointer.assumingMemoryBound(to: UInt8.self)
        bytes[0] = 1
        bytes[1] = UInt8(subAuthorities.count)
        for index in 2..<7 { bytes[index] = 0 }
        bytes[7] = authority
        for (index, value) in subAuthorities.enumerated() {
            pointer.storeBytes(of: value.littleEndian, toByteOffset: 8 + 4 * index, as: UInt32.self)
        }
    }

    /// A copy of an identifier the system made.
    convenience init?(copying identifier: UnsafeMutableRawPointer) {
        let bytes = identifier.assumingMemoryBound(to: UInt8.self)
        guard bytes[0] == 1, bytes[1] <= 15, (2..<7).allSatisfy({ bytes[$0] == 0 }) else { return nil }
        let values = (0..<Int(bytes[1])).map {
            UInt32(littleEndian: identifier.loadUnaligned(fromByteOffset: 8 + 4 * $0, as: UInt32.self))
        }
        self.init(authority: bytes[7], subAuthorities: values)
    }

    deinit { pointer.deallocate() }

    var authority: UInt8 { pointer.assumingMemoryBound(to: UInt8.self)[7] }

    var text: String {
        "S-1-\(authority)" + subAuthorities.map { "-\($0)" }.joined()
    }

    /// Every packaged application: what most of Windows itself is readable to.
    static let allApplicationPackages = SecurityIdentifier(authority: 15, subAuthorities: [2, 1])

    /// The packages that have opted out of the above: the one group a
    /// less-privileged AppContainer belongs to. Windows grants it what a
    /// process cannot run without, such as the system directory.
    static let allRestrictedApplicationPackages = SecurityIdentifier(authority: 15, subAuthorities: [2, 2])

    /// The capability `registryRead`, as Windows derives it from that name
    /// (`DeriveCapabilitySidsFromName`; a test checks the two agree). It
    /// lets a less-privileged AppContainer read the parts of the machine's
    /// registry that grant it, which is most of `HKEY_LOCAL_MACHINE`.
    static let registryRead = SecurityIdentifier(
        authority: 15,
        subAuthorities: [3, 1024, 1_065_365_936, 1_281_604_716, 3_511_738_428, 1_654_721_687, 432_734_479, 3_232_135_806, 4_053_264_122, 3_456_934_681])
}

/// Access control lists, as far as the sandbox needs to read and change them.
internal enum AccessList {
    static let read: DWORD = 0x0012_00A9  // FILE_GENERIC_READ | FILE_GENERIC_EXECUTE
    static let modify: DWORD = 0x0013_01BF  // read, write, execute, delete: what `icacls` calls M
    static let subtree: UInt8 = 0x03  // OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE

    private static let inherited: UInt8 = 0x10
    private static let inheritOnly: UInt8 = 0x08
    private static let dacl: DWORD = 0x4
    private static let protectedDACL: DWORD = 0x8000_0000
    private static let unprotectedDACL: DWORD = 0x2000_0000

    /// One entry of a list, as far as it is understood.
    struct Entry {
        var pointer: UnsafeMutableRawPointer
        var type: UInt8
        var flags: UInt8
        var size: Int
        var mask: DWORD
        /// Present for plain allow and deny entries.
        var identifier: UnsafeMutableRawPointer?
        var isInherited: Bool { flags & AccessList.inherited != 0 }
        var isAllow: Bool { type == 0 }
    }

    /// Runs `body` while no other launch in this user's session changes an
    /// access list.
    ///
    /// A list is changed by reading it, editing the copy and writing the
    /// copy back, and the system then works out again what the items below
    /// inherit. Two launches that change one list at once lose each other's
    /// entries: measured, four threads each adding an entry to one folder
    /// left 37 of 40 entries missing from the folder or a file below it
    /// (`GrantRaceTests`). Two sandboxed launches of two apps, or of two test
    /// workers, granting read on a runtime or an engine folder they share
    /// did so, and a child was then refused its own interpreter's script
    /// ("can't open file …\Engine\worker.py: [Errno 13]"). So every change a
    /// launch makes to lists, the grants, their removal and the sweep of
    /// abandoned ones, is made under one named mutex of the session's.
    ///
    /// Throws if the mutex cannot be had.
    static func serialized<Result>(_ body: () throws -> Result) throws -> Result {
        let mutex = "Local\\WSU.sandbox.access-lists".withCString(encodedAs: UTF16.self) { CreateMutexW(nil, false, $0) }
        guard let mutex else {
            throw LaunchFailure(code: WSUDarwin.EPERM, message: "The sandbox cannot be made: the lock on access lists could not be created (Windows error \(GetLastError()))")
        }
        defer { CloseHandle(mutex) }
        // WAIT_OBJECT_0, or WAIT_ABANDONED: a launch died holding it, and the lock is this one's now.
        let waited = WaitForSingleObject(mutex, INFINITE)
        guard waited == 0 || waited == 0x80 else {
            throw LaunchFailure(code: WSUDarwin.EPERM, message: "The sandbox cannot be made: the lock on access lists could not be taken (Windows error \(GetLastError()))")
        }
        defer { ReleaseMutex(mutex) }
        return try body()
    }

    /// Opens a file or directory to read and change its list. A symbolic
    /// link or junction is opened itself, never followed.
    static func open(_ path: String, write: Bool = true) -> HANDLE? {
        let access: DWORD = write ? 0x0006_0000 : 0x0002_0000  // READ_CONTROL (| WRITE_DAC)
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        return handle
    }

    /// Reads the list of an open object and hands its entries to `body`.
    /// A missing list, which lets everyone in, is given as nil.
    static func read<Result>(
        _ handle: HANDLE, type: SE_OBJECT_TYPE = SE_FILE_OBJECT, _ body: ([Entry]?, _ isProtected: Bool) -> Result
    ) -> Result? {
        var list: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        guard GetSecurityInfo(handle, type, dacl, nil, nil, &list, nil, &descriptor) == DWORD(ERROR_SUCCESS) else { return nil }
        defer { LocalFree(descriptor) }
        var control: WORD = 0
        var revision: DWORD = 0
        GetSecurityDescriptorControl(descriptor, &control, &revision)
        guard let list else { return body(nil, control & 0x1000 != 0) }
        var entries: [Entry] = []
        for index in 0..<DWORD(list.pointee.AceCount) {
            var pointer: UnsafeMutableRawPointer?
            guard GetAce(list, index, &pointer), let pointer else { continue }
            let header = pointer.load(as: ACE_HEADER.self)
            let plain = header.AceType == 0 || header.AceType == 1
            entries.append(Entry(
                pointer: pointer, type: header.AceType, flags: header.AceFlags, size: Int(header.AceSize),
                mask: pointer.load(fromByteOffset: 4, as: DWORD.self), identifier: plain ? pointer + 8 : nil))
        }
        return body(entries, control & 0x1000 != 0)
    }

    /// Generic rights in a mask, spelled out as the file rights they stand for.
    static func specific(_ mask: DWORD) -> DWORD {
        var result = mask & 0x0FFF_FFFF
        if mask & 0x8000_0000 != 0 { result |= 0x0012_0089 }
        if mask & 0x4000_0000 != 0 { result |= 0x0012_0116 }
        if mask & 0x2000_0000 != 0 { result |= 0x0012_00A0 }
        if mask & 0x1000_0000 != 0 { result |= 0x001F_01FF }
        return result
    }

    /// Whether the object itself already allows `mask` to one of the identifiers.
    static func allows(_ handle: HANDLE, mask: DWORD, toAnyOf identifiers: [SecurityIdentifier]) -> Bool {
        read(handle) { entries, _ in
            guard let entries else { return true }
            var granted: DWORD = 0
            for entry in entries where entry.isAllow && entry.flags & inheritOnly == 0 {
                guard let identifier = entry.identifier, identifiers.contains(where: { EqualSid(identifier, $0.pointer) }) else { continue }
                granted |= specific(entry.mask)
            }
            return granted & mask == mask
        } ?? false
    }

    /// Rewrites the list of an open object: entries of its own for the
    /// identifiers `removing` picks are dropped, and one allowing `adding`
    /// is put after the explicit entries that stay. Entries the object
    /// inherits are left to the system, which works them out again.
    /// Returns a Windows error code, 0 for success.
    static func edit(
        _ handle: HANDLE, type: SE_OBJECT_TYPE = SE_FILE_OBJECT, removing: (UnsafeMutableRawPointer) -> Bool,
        adding: (identifier: SecurityIdentifier, mask: DWORD, flags: UInt8)?
    ) -> DWORD {
        var list: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        let status = GetSecurityInfo(handle, type, dacl, nil, nil, &list, nil, &descriptor)
        guard status == DWORD(ERROR_SUCCESS) else { return status }
        defer { LocalFree(descriptor) }
        // No list at all lets everyone in. Adding an entry would make a
        // list, and shut out everyone else.
        guard let list else { return 0 }
        var control: WORD = 0
        var revision: DWORD = 0
        GetSecurityDescriptorControl(descriptor, &control, &revision)
        let isProtected = control & 0x1000 != 0

        var kept: [(pointer: UnsafeMutableRawPointer, size: Int)] = []
        for index in 0..<DWORD(list.pointee.AceCount) {
            var pointer: UnsafeMutableRawPointer?
            guard GetAce(list, index, &pointer), let pointer else { continue }
            let header = pointer.load(as: ACE_HEADER.self)
            if header.AceFlags & inherited != 0 { continue }
            if header.AceType == 0 || header.AceType == 1, removing(pointer + 8) { continue }
            kept.append((pointer, Int(header.AceSize)))
        }
        var size = MemoryLayout<ACL>.size + kept.reduce(0) { $0 + $1.size }
        if let adding { size += 8 + Int(GetLengthSid(adding.identifier.pointer)) }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { storage.deallocate() }
        let rewritten = storage.assumingMemoryBound(to: ACL.self)
        let listRevision = DWORD(list.pointee.AclRevision)
        guard InitializeAcl(rewritten, DWORD(size), listRevision) else { return GetLastError() }
        for entry in kept {
            guard AddAce(rewritten, listRevision, DWORD.max, entry.pointer, DWORD(entry.size)) else { return GetLastError() }
        }
        if let adding {
            guard AddAccessAllowedAceEx(rewritten, listRevision, DWORD(adding.flags), adding.mask, adding.identifier.pointer)
            else { return GetLastError() }
        }
        var information = dacl
        if type == SE_FILE_OBJECT { information |= isProtected ? protectedDACL : unprotectedDACL }
        let code = SetSecurityInfo(handle, type, information, nil, nil, rewritten, nil)
        guard code == DWORD(ERROR_SUCCESS), type == SE_FILE_OBJECT else { return code }
        restoreMark(handle, isProtected: isProtected, wasAutoInherited: control & 0x0400 != 0)
        return code
    }

    /// Puts the mark that says a list was worked out by inheritance
    /// (`SE_DACL_AUTO_INHERITED`) back to what it was. `SetSecurityInfo`
    /// sets it on every list it writes, and the lists the Darwin shim gives
    /// private files and folders do not have it. Nothing reads access from
    /// the mark; it is kept so that a list an entry was added to and taken
    /// from again is, to the last bit, the list it was.
    private static func restoreMark(_ handle: HANDLE, isProtected: Bool, wasAutoInherited: Bool) {
        var list: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        guard GetSecurityInfo(handle, SE_FILE_OBJECT, dacl, nil, nil, &list, nil, &descriptor) == DWORD(ERROR_SUCCESS) else { return }
        defer { LocalFree(descriptor) }
        var control: WORD = 0
        var revision: DWORD = 0
        GetSecurityDescriptorControl(descriptor, &control, &revision)
        guard (control & 0x0400 != 0) != wasAutoInherited, let list else { return }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)  // SECURITY_DESCRIPTOR_MIN_LENGTH is 40
        defer { storage.deallocate() }
        // SE_DACL_AUTO_INHERIT_REQ and SE_DACL_AUTO_INHERITED together set
        // the mark; without them it is cleared. SE_DACL_PROTECTED stays.
        let wanted: WORD = (wasAutoInherited ? 0x0100 | 0x0400 : 0) | (isProtected ? 0x1000 : 0)
        guard InitializeSecurityDescriptor(storage, DWORD(SECURITY_DESCRIPTOR_REVISION)),
              SetSecurityDescriptorDacl(storage, true, list, false),
              SetSecurityDescriptorControl(storage, 0x0100 | 0x0400 | 0x1000, wanted)
        else { return }
        // Written as it is, with no inheritance worked out again: the
        // entries are the ones `SetSecurityInfo` has just put there.
        SetKernelObjectSecurity(handle, dacl, storage)
    }

    /// The items below a directory, deepest last. A link or junction is
    /// listed, never entered: what it points at is not below the directory.
    static func descendants(of directory: String) -> [(path: String, isDirectory: Bool)] {
        var found: [(path: String, isDirectory: Bool)] = []
        var pending = [directory]
        while let current = pending.popLast() {
            var data = WIN32_FIND_DATAW()
            let search = (current + "\\*").withCString(encodedAs: UTF16.self) { FindFirstFileW($0, &data) }
            guard let search, search != INVALID_HANDLE_VALUE else { continue }
            defer { FindClose(search) }
            repeat {
                let name = withUnsafeBytes(of: &data.cFileName) { buffer -> String in
                    let units = buffer.bindMemory(to: UInt16.self)
                    return String(decoding: units.prefix(while: { $0 != 0 }), as: UTF16.self)
                }
                guard name != ".", name != ".." else { continue }
                let path = current + "\\" + name
                let isLink = data.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0
                let isDirectory = data.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
                guard !isLink else { continue }
                found.append((path, isDirectory))
                if isDirectory { pending.append(path) }
            } while FindNextFileW(search, &data)
        }
        return found
    }
}

internal enum Sandbox {
    // MARK: The AppContainer

    private typealias CreateProfile = @convention(c) (
        UnsafePointer<UInt16>?, UnsafePointer<UInt16>?, UnsafePointer<UInt16>?, UnsafeMutableRawPointer?, DWORD,
        UnsafeMutablePointer<UnsafeMutableRawPointer?>?
    ) -> Int32
    private typealias DeriveIdentifier = @convention(c) (
        UnsafePointer<UInt16>?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?
    ) -> Int32
    private typealias DeleteProfile = @convention(c) (UnsafePointer<UInt16>?) -> Int32

    /// The profile functions live in `userenv.dll`, which the Swift SDK's
    /// module map does not link. They are looked up by name.
    private struct Functions {
        var create: CreateProfile
        var derive: DeriveIdentifier
        var delete: DeleteProfile
    }

    private static let functions: Functions? = {
        guard let module = "userenv.dll".withCString(encodedAs: UTF16.self, { LoadLibraryW($0) }),
              let create = GetProcAddress(module, "CreateAppContainerProfile"),
              let derive = GetProcAddress(module, "DeriveAppContainerSidFromAppContainerName"),
              let delete = GetProcAddress(module, "DeleteAppContainerProfile")
        else { return nil }
        return Functions(
            create: unsafeBitCast(create, to: CreateProfile.self), derive: unsafeBitCast(derive, to: DeriveIdentifier.self),
            delete: unsafeBitCast(delete, to: DeleteProfile.self))
    }()

    /// Whether this Windows has AppContainers at all.
    static var isAvailable: Bool { functions != nil }

    private static let nameLock = NSLock()
    private static var chosenName: String?
    private static var chosenJournal: URL?

    /// Puts the notes of grants somewhere else. For tests.
    static func setJournalFolder(_ folder: URL?) {
        nameLock.lock()
        chosenJournal = folder
        nameLock.unlock()
    }

    private static var plainForComparison = false

    /// Whether launches use a plain AppContainer, which entries naming ALL
    /// APPLICATION PACKAGES let in, instead of a less-privileged one.
    ///
    /// Nothing in the launcher sets this, and nothing falls back to it. It
    /// exists for tests, which show what the less-privileged AppContainer
    /// closes by comparing the two.
    static var usesPlainAppContainerForComparison: Bool {
        get {
            nameLock.lock()
            defer { nameLock.unlock() }
            return plainForComparison
        }
        set {
            nameLock.lock()
            plainForComparison = newValue
            nameLock.unlock()
        }
    }

    /// The AppContainer's name: one per app, after its bundle identifier,
    /// so that grants do not pile up under a new name at every launch.
    /// Tests set a name of their own.
    static var identityName: String {
        get {
            nameLock.lock()
            defer { nameLock.unlock() }
            if let chosenName { return chosenName }
            let executable = (CommandLine.arguments.first.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }) ?? "app"
            let identifier = Bundle.main.bundleIdentifier ?? executable
            let allowed = identifier.unicodeScalars.map { scalar -> Character in
                (scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "." || scalar == "-"))
                    ? Character(scalar) : "-"
            }
            return String(("WSU." + String(allowed)).prefix(64))
        }
        set {
            nameLock.lock()
            chosenName = newValue
            nameLock.unlock()
        }
    }

    /// The identity of the AppContainer with a name.
    ///
    /// Windows will not create a process in an AppContainer it has no
    /// profile registered for (the attempt fails with "file not found"), so
    /// the profile is registered. But a profile comes with folders of its
    /// own under `%LOCALAPPDATA%\Packages`, writable to the child and
    /// outliving it: somewhere to leave things for the next launch, which
    /// the Mac's sandbox does not have. Those folders are deleted before
    /// every launch, and the launch fails if they cannot be. Windows does
    /// not make them again when a process starts, and the child cannot:
    /// it may not write where they were. The same holds for the profile's
    /// registry storage, which a child that may read the registry can
    /// write to.
    static func identity(named name: String) throws -> SecurityIdentifier {
        guard let functions else {
            throw LaunchFailure(code: WSUDarwin.ENOTSUP, message: "The sandbox cannot be made: this Windows has no AppContainers (userenv.dll lacks the profile functions)")
        }
        var identifier: UnsafeMutableRawPointer?
        var result = name.withCString(encodedAs: UTF16.self) { wide in
            functions.create(wide, wide, wide, nil, 0, &identifier)
        }
        // 0x800700B7: the profile is registered already, which is the usual case.
        if UInt32(bitPattern: result) == 0x8007_00B7 {
            result = name.withCString(encodedAs: UTF16.self) { functions.derive($0, &identifier) }
        }
        guard result >= 0, let identifier, let copy = SecurityIdentifier(copying: identifier) else {
            throw LaunchFailure(
                code: WSUDarwin.EPERM,
                message: "The sandbox cannot be made: registering the AppContainer \(name) failed (HRESULT 0x\(String(UInt32(bitPattern: result), radix: 16)))")
        }
        FreeSid(identifier)
        try removeProfileFolders(named: name)
        try removeRegistryStorage(named: name)
        return copy
    }

    // MARK: The profile's registry storage

    /// `HKEY_CURRENT_USER`, which does not import as a constant.
    static let currentUserKey = HKEY(bitPattern: UInt(bitPattern: Int(Int32(bitPattern: 0x8000_0001))))

    /// The key below the current user's under which Windows keeps every
    /// AppContainer profile's registry storage.
    static let registryStorageParent = "Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\CurrentVersion\\AppContainer\\Storage"

    /// The name, below `registryStorageParent`, of the registry storage of
    /// the AppContainer profile of a name.
    static func registryStorageName(named name: String) -> String { name.lowercased() }

    /// Deletes the registry storage Windows made for the AppContainer
    /// profile of a name, and makes sure it is gone.
    ///
    /// A profile comes with a key of its own that its AppContainer may
    /// write, once it may read the registry at all (`registryRead`): the
    /// registry's counterpart of the profile's folders, and treated as they
    /// are. The whole key goes; Windows does not need it to start a process,
    /// and the child cannot make it again, having no right to create keys
    /// where it was.
    ///
    /// This runs with the user's rights on a key a sandboxed process could
    /// write to. Every key is opened as itself (`REG_OPTION_OPEN_LINK`): a
    /// registry link is deleted, and what it points at is never touched.
    static func removeRegistryStorage(named name: String) throws {
        // The name is one key below the storage of every AppContainer. An
        // empty one would name that whole key, and a backslash a key of
        // another AppContainer's: neither is ever removed.
        guard !name.isEmpty, !name.contains("\\") else {
            throw LaunchFailure(
                code: WSUDarwin.EINVAL,
                message: "The sandbox cannot be made: \"\(name)\" is not an AppContainer name. Nothing was started.")
        }
        var parent: HKEY?
        let opened = registryStorageParent.withCString(encodedAs: UTF16.self) {
            RegOpenKeyExW(currentUserKey, $0, 0, 0x0000_0008 | 0x0000_0001, &parent)  // KEY_ENUMERATE_SUB_KEYS | KEY_QUERY_VALUE
        }
        // No AppContainer has ever had storage here: there is nothing to remove.
        if opened == ERROR_FILE_NOT_FOUND { return }
        guard opened == ERROR_SUCCESS, let parent else {
            throw LaunchFailure(
                code: WSUDarwin.EPERM,
                message: "The sandbox cannot be made: the registry storage of AppContainers cannot be opened (Windows error \(opened)). Nothing was started.")
        }
        defer { RegCloseKey(parent) }
        let key = registryStorageName(named: name)
        let code = deleteKeyWithoutFollowing(in: parent, named: key)
        guard code == ERROR_SUCCESS || code == ERROR_FILE_NOT_FOUND, !registryKeyExists(in: parent, named: key) else {
            throw LaunchFailure(
                code: WSUDarwin.EPERM,
                message: "The sandbox cannot be made: the registry key HKEY_CURRENT_USER\\\(registryStorageParent)\\\(key) exists and could not be removed (Windows error \(code)). A sandboxed process could keep data there from one launch to the next. Nothing was started.")
        }
    }

    /// Whether a key, a link included, is below an open key. A link is not followed.
    static func registryKeyExists(in parent: HKEY, named name: String) -> Bool {
        var key: HKEY?
        let status = name.withCString(encodedAs: UTF16.self) {
            RegOpenKeyExW(parent, $0, DWORD(REG_OPTION_OPEN_LINK), 0x0000_0001, &key)  // KEY_QUERY_VALUE
        }
        if let key { RegCloseKey(key) }
        return status != ERROR_FILE_NOT_FOUND
    }

    private typealias DeleteKey = @convention(c) (HANDLE?) -> Int32
    /// `NtDeleteKey`, which deletes the very key a handle is open on.
    /// `RegDeleteKey` and `RegDeleteTree` open the key again by name, and
    /// would follow a link in doing so.
    private static let ntDeleteKey: DeleteKey? = {
        guard let module = "ntdll.dll".withCString(encodedAs: UTF16.self, { GetModuleHandleW($0) }),
              let address = GetProcAddress(module, "NtDeleteKey")
        else { return nil }
        return unsafeBitCast(address, to: DeleteKey.self)
    }()

    /// Deletes a key and everything below it, deepest first. Each key is
    /// opened as itself, so a link is deleted as a key of its own and what it
    /// points at is neither entered nor deleted. Returns a Windows error code.
    static func deleteKeyWithoutFollowing(in parent: HKEY, named name: String) -> Int32 {
        guard let ntDeleteKey else { return Int32(ERROR_PROC_NOT_FOUND) }
        var key: HKEY?
        let status = name.withCString(encodedAs: UTF16.self) {
            // KEY_ENUMERATE_SUB_KEYS | KEY_QUERY_VALUE | DELETE.
            RegOpenKeyExW(parent, $0, DWORD(REG_OPTION_OPEN_LINK), 0x0000_0008 | 0x0000_0001 | 0x0001_0000, &key)
        }
        guard status == ERROR_SUCCESS, let key else { return status }
        defer { RegCloseKey(key) }
        // A link opened as itself has no keys below it; an ordinary key's
        // are collected first, then deleted.
        var children: [String] = []
        var buffer = [UInt16](repeating: 0, count: 256)
        while true {
            var length = DWORD(buffer.count)
            let result = RegEnumKeyExW(key, DWORD(children.count), &buffer, &length, nil, nil, nil, nil)
            if result == ERROR_NO_MORE_ITEMS { break }
            guard result == ERROR_SUCCESS else { return result }
            children.append(String(decoding: buffer[..<Int(length)], as: UTF16.self))
        }
        for child in children {
            let code = deleteKeyWithoutFollowing(in: key, named: child)
            guard code == ERROR_SUCCESS || code == ERROR_FILE_NOT_FOUND else { return code }
        }
        // An NTSTATUS: a failure is negative, so never ERROR_FILE_NOT_FOUND.
        let deleted = ntDeleteKey(HANDLE(key))
        return deleted == 0 ? ERROR_SUCCESS : deleted
    }

    /// Where an AppContainer profile of a name keeps its folders.
    static func profileFolder(named name: String) -> URL? {
        var path: UnsafeMutablePointer<UInt16>?
        // FOLDERID_LocalAppData, asked of the system and not of the
        // environment, which the app or a test runner may have changed.
        var local = GUID(Data1: 0xF1B3_2785, Data2: 0x6FBA, Data3: 0x4FCF, Data4: (0x9D, 0x55, 0x7B, 0x8E, 0x7F, 0x15, 0x70, 0x91))
        guard SHGetKnownFolderPath(&local, 0, nil, &path) >= 0, let path else { return nil }
        defer { CoTaskMemFree(path) }
        return URL(fileURLWithPath: String(decodingCString: path, as: UTF16.self))
            .appendingPathComponent("Packages").appendingPathComponent(name)
    }

    /// Deletes the folders Windows made for the AppContainer profile of a
    /// name, and makes sure they are gone.
    ///
    /// What is in them may have been put there by a sandboxed process, at a
    /// time or in a version of this code that let it write there, and this
    /// runs with the user's rights. So a link or junction inside is removed
    /// itself and never followed: deleting through it would delete what it
    /// points at.
    static func removeProfileFolders(named name: String) throws {
        guard let folder = profileFolder(named: name) else {
            throw LaunchFailure(code: WSUDarwin.EPERM, message: "The sandbox cannot be made: the folder of AppContainer profiles could not be found. Nothing was started.")
        }
        let path = folder.path.replacingOccurrences(of: "/", with: "\\")
        removeWithoutFollowing(path)
        guard !exists(path) else {
            throw LaunchFailure(
                code: WSUDarwin.EPERM,
                message: "The sandbox cannot be made: \(path) exists and could not be removed. A sandboxed process could keep files there from one launch to the next. Nothing was started.",
                path: path)
        }
    }

    /// Whether anything, a link included, is at a path. A link is not followed.
    static func exists(_ path: String) -> Bool {
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, 0x0080, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        if let handle, handle != INVALID_HANDLE_VALUE {
            CloseHandle(handle)
            return true
        }
        let code = GetLastError()
        return code != DWORD(ERROR_FILE_NOT_FOUND) && code != DWORD(ERROR_PATH_NOT_FOUND)
    }

    /// Deletes a file or folder and everything in a folder, deepest first. A
    /// link or junction is deleted as itself; what it points at is not
    /// touched. Failures are left for the caller to find.
    static func removeWithoutFollowing(_ path: String) {
        let attributes = path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard attributes != INVALID_FILE_ATTRIBUTES else { return }
        let isLink = attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0
        if !isLink, attributes & DWORD(FILE_ATTRIBUTE_READONLY) != 0 {
            _ = path.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, attributes & ~DWORD(FILE_ATTRIBUTE_READONLY)) }
        }
        guard attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 else {
            _ = path.withCString(encodedAs: UTF16.self) { DeleteFileW($0) }
            return
        }
        if !isLink {
            var names: [String] = []
            var data = WIN32_FIND_DATAW()
            let search = (path + "\\*").withCString(encodedAs: UTF16.self) { FindFirstFileW($0, &data) }
            if let search, search != INVALID_HANDLE_VALUE {
                repeat {
                    let name = withUnsafeBytes(of: &data.cFileName) { buffer -> String in
                        String(decoding: buffer.bindMemory(to: UInt16.self).prefix(while: { $0 != 0 }), as: UTF16.self)
                    }
                    if name != ".", name != ".." { names.append(name) }
                } while FindNextFileW(search, &data)
                FindClose(search)
            }
            for name in names { removeWithoutFollowing(path + "\\" + name) }
        }
        // A junction or a link to a folder goes with RemoveDirectory, which
        // removes the link and leaves its target.
        _ = path.withCString(encodedAs: UTF16.self) { RemoveDirectoryW($0) }
    }

    /// Removes the registration of an AppContainer profile and its folders.
    /// For tests, which register names of their own.
    static func removeProfile(named name: String) {
        guard let functions else { return }
        _ = name.withCString(encodedAs: UTF16.self) { functions.delete($0) }
        try? removeProfileFolders(named: name)
    }

    // MARK: One launch

    /// Marks an identifier as one made for a single launch by this code.
    private static let launchTag: [UInt32] = [3, 1024, 0x5753_5553, 0x414E_4442]

    private static func livenessName(_ random: ArraySlice<UInt32>) -> String {
        "Local\\WSU.sandbox." + random.map { String($0, radix: 16) }.joined(separator: "-")
    }

    /// Whether an entry is left over from a launch that is no longer running:
    /// one made for a single launch whose marker nobody holds.
    static func isStale(_ identifier: UnsafeMutableRawPointer) -> Bool {
        guard let copy = SecurityIdentifier(copying: identifier), copy.authority == 15, copy.subAuthorities.count == 10,
              Array(copy.subAuthorities.prefix(4)) == launchTag
        else { return false }
        let name = livenessName(copy.subAuthorities.dropFirst(4))
        let marker = name.withCString(encodedAs: UTF16.self) { OpenEventW(DWORD(SYNCHRONIZE), false, $0) }
        if let marker {
            CloseHandle(marker)
            return false
        }
        return GetLastError() == DWORD(ERROR_FILE_NOT_FOUND)
    }

    // MARK: Grants that outlive their launch

    // A launch takes its grants away when it ends. If the app is killed
    // first, nothing of the app's runs to do that. Two things then hold:
    // the entries name a capability no process will ever hold again, so they
    // allow nothing; and each launch leaves a note of where it granted, in
    // the folder below, which the app's next sandboxed launch reads, taking
    // away what the dead launch left before it removes the note.

    /// Where launches note the places they granted for their own duration.
    static var journalFolder: URL {
        nameLock.lock()
        let chosen = chosenJournal
        nameLock.unlock()
        if let chosen { return chosen }
        let environment = ProcessInfo.processInfo.environment
        let base = environment.first { $0.key.caseInsensitiveCompare("LOCALAPPDATA") == .orderedSame }?.value
        let root = base.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        return root.appendingPathComponent("WSU").appendingPathComponent("sandbox-grants")
    }

    private static func journal(for random: [UInt32]) -> URL {
        journalFolder.appendingPathComponent(random.map { String($0, radix: 16) }.joined(separator: "-") + ".txt")
    }

    /// Takes a dead launch's entries off an item and, for a directory, off
    /// everything below it.
    static func removeStaleEntries(at path: String) {
        var items = [path]
        items += AccessList.descendants(of: path).map(\.path)
        for item in items {
            guard let handle = AccessList.open(item) else { continue }
            let hasStale = AccessList.read(handle) { entries, _ in
                (entries ?? []).contains { !$0.isInherited && $0.identifier.map(Sandbox.isStale) == true }
            } ?? false
            if hasStale { _ = AccessList.edit(handle, removing: Sandbox.isStale, adding: nil) }
            CloseHandle(handle)
        }
    }

    /// Cleans up after launches whose app was killed before they ended.
    /// Under the lock on access lists (`AccessList.serialized`), or without
    /// it if it cannot be had: a stale entry allows nobody anything.
    static func sweepAbandonedGrants() {
        if (try? AccessList.serialized(sweepAbandonedGrantsNow)) == nil { sweepAbandonedGrantsNow() }
    }

    private static func sweepAbandonedGrantsNow() {
        let folder = journalFolder
        guard let notes = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for note in notes where note.pathExtension == "txt" {
            let random = note.deletingPathExtension().lastPathComponent.split(separator: "-").compactMap { UInt32($0, radix: 16) }
            guard random.count == 6 else { continue }
            // A launch that is still running, here or in another copy of the app.
            let marker = livenessName(random[...]).withCString(encodedAs: UTF16.self) { OpenEventW(DWORD(SYNCHRONIZE), false, $0) }
            if let marker {
                CloseHandle(marker)
                continue
            }
            guard let text = try? String(contentsOf: note, encoding: .utf8) else { continue }
            for path in text.split(whereSeparator: \.isNewline) where !path.isEmpty { removeStaleEntries(at: String(path)) }
            try? FileManager.default.removeItem(at: note)
        }
    }

    /// What one sandboxed launch holds: its identities, its job, and the
    /// entries it added to access control lists.
    final class Session {
        let policy: SandboxPolicy
        /// The app's AppContainer.
        let container: SecurityIdentifier
        /// Whether the child is a less-privileged AppContainer, as every
        /// launch is outside the tests' comparison.
        let lessPrivileged: Bool
        /// The groups whose entries let the child in besides its own.
        private var groups: [SecurityIdentifier] {
            lessPrivileged
                ? [SecurityIdentifier.allRestrictedApplicationPackages]
                : [SecurityIdentifier.allApplicationPackages, SecurityIdentifier.allRestrictedApplicationPackages]
        }
        /// A capability made for this launch and held by no other process,
        /// ever. What only this launch may reach is granted to it, so an
        /// entry that outlives the launch, because the app was killed
        /// before it could take the entry away, allows nobody anything.
        let launch: SecurityIdentifier
        private(set) var job: HANDLE?
        private var marker: HANDLE?
        private var granted: [SandboxPolicy.Location] = []
        private let random: [UInt32]
        private var ended = false
        private let lock = NSLock()

        init(policy: SandboxPolicy, identityName: String = Sandbox.identityName) throws {
            self.policy = policy
            container = try Sandbox.identity(named: identityName)
            lessPrivileged = !Sandbox.usesPlainAppContainerForComparison
            var generator = SystemRandomNumberGenerator()
            let random = (0..<6).map { _ in UInt32.random(in: 0...UInt32.max, using: &generator) }
            self.random = random
            launch = SecurityIdentifier(authority: 15, subAuthorities: Sandbox.launchTag + random)
            marker = Sandbox.livenessName(random[...]).withCString(encodedAs: UTF16.self) { CreateEventW(nil, true, false, $0) }
            guard marker != nil else {
                throw LaunchFailure(code: WSUDarwin.EPERM, message: "The sandbox cannot be made: the launch's marker could not be created (Windows error \(GetLastError()))")
            }
        }

        deinit { end() }

        /// The capabilities of the child's token: this launch's own;
        /// `registryRead` for a less-privileged AppContainer; and the
        /// network's if the profile allows the network.
        ///
        /// Without `registryRead` a less-privileged AppContainer cannot load
        /// a library that carries a manifest, as CPython's do: the loader
        /// reads the machine's registry to set it up, and the load fails
        /// with "access denied". No grant on a file can stand in for it.
        var capabilities: [SecurityIdentifier] {
            var result = [launch]
            if lessPrivileged { result.append(SecurityIdentifier.registryRead) }
            if policy.allowsNetwork {
                // internetClient, internetClientServer, privateNetworkClientServer.
                result += [1, 2, 3].map { SecurityIdentifier(authority: 15, subAuthorities: [3, $0]) }
            }
            return result
        }

        /// Makes the job and applies the grants. On failure everything
        /// already done is undone and the error says what failed.
        func prepare(fifos: [String]) throws {
            Sandbox.sweepAbandonedGrants()
            do {
                try makeJob()
                try grantLocations()
                try admitToPipes(fifos)
            } catch {
                end()
                throw error
            }
        }

        private func makeJob() throws {
            guard let job = CreateJobObjectW(nil, nil) else {
                throw LaunchFailure(code: WSUDarwin.EPERM, message: "The sandbox cannot be made: no job object (Windows error \(GetLastError()))")
            }
            self.job = job
            var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
            // KILL_ON_JOB_CLOSE | ACTIVE_PROCESS | DIE_ON_UNHANDLED_EXCEPTION:
            // the child dies with the app, and is the only process there is.
            limits.BasicLimitInformation.LimitFlags = 0x2000 | 0x0008 | 0x0400
            limits.BasicLimitInformation.ActiveProcessLimit = 1
            guard SetInformationJobObject(
                job, JobObjectExtendedLimitInformation, &limits, DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size))
            else {
                throw LaunchFailure(code: WSUDarwin.EPERM, message: "The sandbox cannot be made: the job's limits were refused (Windows error \(GetLastError()))")
            }
            // Every user-interface restriction a job has: no handles from
            // outside the job, no clipboard, no system parameters, display
            // settings or global atoms, no other desktop, no logging off.
            var interface = JOBOBJECT_BASIC_UI_RESTRICTIONS(UIRestrictionsClass: 0xFF)
            guard SetInformationJobObject(
                job, JobObjectBasicUIRestrictions, &interface, DWORD(MemoryLayout<JOBOBJECT_BASIC_UI_RESTRICTIONS>.size))
            else {
                throw LaunchFailure(code: WSUDarwin.EPERM, message: "The sandbox cannot be made: the job's user-interface restrictions were refused (Windows error \(GetLastError()))")
            }
        }

        /// Read locations go to the app's identity and stay: they are the
        /// runtime, granted once. Write locations go to this launch alone.
        /// Under the lock on access lists: another launch may be granting on
        /// the same location (`AccessList.serialized`).
        private func grantLocations() throws {
            try AccessList.serialized { try grantLocationsNow() }
        }

        private func grantLocationsNow() throws {
            let writable = policy.writable
            for location in policy.readable where !writable.contains(where: { $0.path.lowercased() == location.path.lowercased() }) {
                guard let handle = AccessList.open(location.path, write: false) else {
                    let code = GetLastError()
                    // Nothing there: nothing to read, and nothing to grant.
                    if code == DWORD(ERROR_FILE_NOT_FOUND) || code == DWORD(ERROR_PATH_NOT_FOUND) { continue }
                    throw failure(location, "its access control list cannot be read", code)
                }
                let reachable = AccessList.allows(
                    handle, mask: AccessList.read, toAnyOf: [container] + groups)
                CloseHandle(handle)
                if reachable { continue }
                guard let writer = AccessList.open(location.path) else {
                    throw failure(location, "its access control list cannot be changed", GetLastError())
                }
                defer { CloseHandle(writer) }
                let code = AccessList.edit(
                    writer, removing: { _ in false },
                    adding: (container, AccessList.read, location.coversSubtree ? AccessList.subtree : 0))
                guard code == 0 else { throw failure(location, "its access control list cannot be changed", code) }
            }
            if !writable.isEmpty {
                // The note comes before the grants, so that no grant exists
                // that a later launch could not find.
                let note = Sandbox.journal(for: random)
                do {
                    try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let newline = String(UnicodeScalar(10))
                    try Data(writable.map(\.path).joined(separator: newline).utf8).write(to: note)
                } catch {
                    throw LaunchFailure(
                        code: WSUDarwin.EPERM,
                        message: "The sandbox cannot be made: the note of this launch's grants could not be written to \(note.path) (\(error.localizedDescription)). Nothing was started.")
                }
            }
            for location in writable {
                guard let handle = AccessList.open(location.path) else {
                    let code = GetLastError()
                    if code == DWORD(ERROR_FILE_NOT_FOUND) || code == DWORD(ERROR_PATH_NOT_FOUND) { continue }
                    throw failure(location, "its access control list cannot be changed", code)
                }
                granted.append(location)
                let code = AccessList.edit(
                    handle, removing: Sandbox.isStale,
                    adding: (launch, AccessList.modify, location.coversSubtree ? AccessList.subtree : 0))
                CloseHandle(handle)
                guard code == 0 else { throw failure(location, "its access control list cannot be changed", code) }
                guard location.coversSubtree else { continue }
                // What is below inherits the entry, except items with a list
                // of their own that inherits nothing: the private files and
                // folders the app made there. They get the entry themselves.
                for item in AccessList.descendants(of: location.path) {
                    guard let handle = AccessList.open(item.path) else {
                        throw failure(location, "the list of \(item.path) inside it cannot be changed", GetLastError())
                    }
                    defer { CloseHandle(handle) }
                    if AccessList.allows(handle, mask: AccessList.modify, toAnyOf: [launch]) { continue }
                    let code = AccessList.edit(
                        handle, removing: Sandbox.isStale,
                        adding: (launch, AccessList.modify, item.isDirectory ? AccessList.subtree : 0))
                    guard code == 0 else { throw failure(location, "the list of \(item.path) inside it cannot be changed", code) }
                }
            }
        }

        private func failure(_ location: SandboxPolicy.Location, _ what: String, _ code: DWORD) -> LaunchFailure {
            LaunchFailure(
                code: WSUDarwin.EPERM,
                message: "The sandbox cannot be made: \(location.path) is named by the profile, but \(what) (Windows error \(code)). Nothing was started.",
                path: location.path)
        }

        /// A named pipe is reachable from an AppContainer only if its list
        /// says so. The reader of a FIFO among the arguments is this launch.
        private func admitToPipes(_ fifos: [String]) throws {
            for fifo in fifos {
                let code: DWORD? = _wsuWithPipe(forFIFO: fifo) { pipe in
                    AccessList.edit(
                        pipe, type: SE_KERNEL_OBJECT, removing: { _ in false },
                        adding: (self.launch, 0x0012_0089, 0))  // FILE_GENERIC_READ
                }
                guard code == 0 else {
                    throw LaunchFailure(
                        code: WSUDarwin.EPERM,
                        message: "The sandbox cannot be made: the FIFO \(fifo) could not be opened to the sandboxed process (Windows error \(code.map(String.init) ?? "the pipe has gone")). Nothing was started.",
                        path: fifo)
                }
            }
        }

        /// Lets go of the launch the way the system does when the app is
        /// killed: the app's handles close, and nothing else happens. The job
        /// then kills the child. The launch's entries and its note stay
        /// behind, for the next launch to take away. For tests, which cannot
        /// kill the process they run in.
        func abandon() {
            lock.lock()
            let already = ended
            ended = true
            lock.unlock()
            guard !already else { return }
            if let job { CloseHandle(job) }
            job = nil
            if let marker { CloseHandle(marker) }
            marker = nil
            granted = []
        }

        /// Ends the launch: whatever is still in the job is killed, and the
        /// entries added for this launch are taken away. Safe to call twice.
        func end() {
            lock.lock()
            let already = ended
            ended = true
            lock.unlock()
            guard !already else { return }
            if let job {
                TerminateJobObject(job, 0xC000_0009)
                CloseHandle(job)
            }
            job = nil
            // Under the lock on access lists, or without it if it cannot be
            // had: the entries are this launch's, and must go either way.
            if (try? AccessList.serialized(removeGrants)) == nil { removeGrants() }
            try? FileManager.default.removeItem(at: Sandbox.journal(for: random))
            if let marker { CloseHandle(marker) }
            marker = nil
        }

        /// Takes this launch's entries away from what it was granted.
        private func removeGrants() {
            let mine: (UnsafeMutableRawPointer) -> Bool = { EqualSid($0, self.launch.pointer) }
            for location in granted {
                if let handle = AccessList.open(location.path) {
                    _ = AccessList.edit(handle, removing: mine, adding: nil)
                    CloseHandle(handle)
                }
                guard location.coversSubtree else { continue }
                for item in AccessList.descendants(of: location.path) {
                    guard let handle = AccessList.open(item.path) else { continue }
                    let hasEntry = AccessList.read(handle) { entries, _ in
                        (entries ?? []).contains { !$0.isInherited && $0.identifier.map(mine) == true }
                    } ?? false
                    if hasEntry { _ = AccessList.edit(handle, removing: mine, adding: nil) }
                    CloseHandle(handle)
                }
            }
            granted = []
        }
    }
}
