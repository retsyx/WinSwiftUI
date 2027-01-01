import WinSDK

// Private objects inside a private folder.
//
// This file is security-relevant. An object made with a private mode inside a
// folder the layer made private takes that folder's list instead of a locked
// one of its own (`CreationSecurity.apply`), so that what the folder's owner
// grants on the folder later reaches it: on Windows a program of the user's
// may run as another account, as Codex's sandbox does, and the folder is all
// it is granted. The rules are in Docs/darwin-descriptors.md, "Inside a
// private folder".

internal enum PrivateFolder {
    // MARK: What a private folder is

    /// Whether an object with the private `mode` may take a private folder's
    /// list: only a mode that gives its owner what such a folder passes on to
    /// the owner, reading and writing, and searching for a directory. Taking
    /// it would give a mode that withholds any of those from its owner more
    /// than the mode says.
    static func mayTakeFolderList(_ mode: mode_t, isDirectory: Bool) -> Bool {
        isDirectory ? mode & 0o700 == 0o700 : mode & 0o600 == 0o600
    }

    /// Whether the folder that the object open as `handle` is in keeps what
    /// is made inside it private.
    static func keepsPrivate(folderOf handle: HANDLE) -> Bool {
        guard let path = finalPath(handle), let folder = parent(of: path) else { return false }
        return keepsPrivate(folder)
    }

    /// Whether the folder at `folder`, a path in the form `finalPath` gives,
    /// keeps what is made inside it private. It does when:
    ///
    /// - above it, through folders that inherit their lists, is a folder with
    ///   a list of its own (protected from inheritance) that carries the
    ///   private mark: a folder the layer made private;
    /// - that folder, and every folder from it down to this one, is the
    ///   current user's, so that nobody else may have changed their lists;
    /// - and whatever this folder passes on to anybody but the user, the
    ///   system account, administrators and a sandboxed launch, that folder
    ///   grants them on itself. So an entry that somebody added in between,
    ///   or that a folder moved in from elsewhere still carries, makes it not
    ///   one.
    ///
    /// A sandboxed launch's entry is the launcher's grant of a folder to the
    /// app's own child. Only that child holds the launch's capability, and a
    /// process in an AppContainer is let in only where the list also lets in
    /// the user it runs as; so in a private folder the entry lets in nobody
    /// but the user's child, as a Mac's sandbox lets its child into the
    /// user's private files below the folders it is given. Any other
    /// capability is somebody else: a packaged app may hold it.
    ///
    /// Anything that cannot be read makes it not one.
    static func keepsPrivate(_ folder: String) -> Bool {
        var passedOn: [Entry]?
        var current = folder
        for _ in 0..<128 {
            guard let handle = open(current, access: DWORD(READ_CONTROL)) else { return false }
            let found = read(handle)
            CloseHandle(handle)
            guard let found, found.ownerIsCurrentUser, let entries = found.entries else { return false }
            if passedOn == nil {
                let given = entries.filter { $0.passesOn && $0.kind != .deny }
                if given.contains(where: { $0.kind == .other }) { return false }
                passedOn = given
            }
            if found.isProtected {
                guard entries.contains(where: { $0.isMark }) else { return false }
                return passedOn!.allSatisfy { given in
                    if Identity.trustedBytes.contains(given.identifier) || Identity.isLaunchCapability(given.identifier) {
                        return true
                    }
                    let granted = entries.reduce(DWORD(0)) { sum, own in
                        own.kind == .allow && own.appliesToItself && own.identifier == given.identifier
                            ? sum | Rights.specific(own.mask) : sum
                    }
                    return Rights.specific(given.mask) & ~granted == 0
                }
            }
            guard let above = parent(of: current) else { return false }
            current = above
        }
        return false
    }

    // MARK: Locking

    /// Locks what was made private at `path` and takes a folder's list, and
    /// what was made private below it, through folders that inherit theirs:
    /// each is given the list it has as its own, protected from inheritance,
    /// so that no later change above it opens it. On a Mac a change to a
    /// folder, or a move to another one, leaves a private file private.
    /// Returns 0, or -1 with `errno` set.
    static func lock(at path: String) -> Int32 {
        lock([path])
    }

    /// Locks what was made private inside the folder at `folder`, as
    /// `lock(at:)` does, but not the folder itself.
    static func lock(inside folder: String) -> Int32 {
        guard let found = children(of: folder) else { return -1 }
        return lock(found)
    }

    private static func lock(_ start: [String]) -> Int32 {
        var pending = start
        while let path = pending.popLast() {
            let handle = open(path, access: DWORD(READ_CONTROL) | DWORD(WRITE_DAC) | DWORD(FILE_READ_ATTRIBUTES))
                ?? open(path, access: DWORD(READ_CONTROL) | DWORD(FILE_READ_ATTRIBUTES))
            guard let handle else {
                let code = GetLastError()
                // Gone since it was listed: nothing to lock.
                if code == DWORD(ERROR_FILE_NOT_FOUND) || code == DWORD(ERROR_PATH_NOT_FOUND) { continue }
                return fail(errorNumber(forWindowsError: code))
            }
            defer { CloseHandle(handle) }
            guard let found = read(handle) else { return fail(EACCES) }
            // A list of its own: what is below follows it, not anything above.
            if found.isProtected { continue }
            var basic = FILE_BASIC_INFO()
            guard GetFileInformationByHandleEx(handle, FileBasicInfo, &basic, DWORD(MemoryLayout<FILE_BASIC_INFO>.size)) else {
                return failWithLastError()
            }
            let isDirectory = basic.FileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
            if found.entries?.contains(where: { $0.isMark }) == true {
                guard freeze(handle, inheritedEntriesExecute: isDirectory || isWindowsProgram(handle)) == 0 else { return -1 }
                continue
            }
            if isDirectory, basic.FileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0 {
                guard let found = children(of: path) else { return -1 }
                pending += found
            }
        }
        return 0
    }

    /// Gives the object open as `handle` the list it has as its own,
    /// protected from inheritance: what it inherited becomes its own entries,
    /// denials first. Without `inheritedEntriesExecute` (a regular file that
    /// is not a program Windows runs), what it inherited gave it no execute
    /// bit (`Ownership.permissions`), and as its own does not give the right
    /// to execute either: the file reads back as it did. Returns 0, or -1
    /// with `errno` set.
    private static func freeze(_ handle: HANDLE, inheritedEntriesExecute: Bool) -> Int32 {
        var list: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        let code = GetSecurityInfo(handle, SE_FILE_OBJECT, DWORD(DACL_SECURITY_INFORMATION), nil, nil, &list, nil, &descriptor)
        guard code == DWORD(ERROR_SUCCESS) else { return fail(errorNumber(forWindowsError: code)) }
        defer { LocalFree(descriptor) }
        guard let list else { return fail(EACCES) }

        let size = Int(list.pointee.AclSize)
        let storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { storage.deallocate() }
        let copy = storage.assumingMemoryBound(to: ACL.self)
        let revision = DWORD(list.pointee.AclRevision)
        guard InitializeAcl(copy, DWORD(size), revision) else { return failWithLastError() }
        let count = DWORD(list.pointee.AceCount)
        for denials in [true, false] {
            for index in 0..<count {
                var entry: UnsafeMutableRawPointer?
                guard GetAce(list, index, &entry), let entry else { return failWithLastError() }
                let header = entry.load(as: ACE_HEADER.self)
                guard Self.isDenial(header.AceType) == denials else { continue }
                guard AddAce(copy, revision, DWORD.max, entry, DWORD(header.AceSize)) else { return failWithLastError() }
            }
        }
        for index in 0..<DWORD(copy.pointee.AceCount) {
            var entry: UnsafeMutableRawPointer?
            guard GetAce(copy, index, &entry), let entry else { return failWithLastError() }
            let header = entry.load(as: ACE_HEADER.self)
            guard Int32(header.AceFlags) & INHERITED_ACE != 0 else { continue }
            entry.storeBytes(of: header.AceFlags & ~UInt8(INHERITED_ACE), toByteOffset: 1, as: UInt8.self)
            if !inheritedEntriesExecute, Int32(header.AceType) == ACCESS_ALLOWED_ACE_TYPE {
                let offset = MemoryLayout<ACE_HEADER>.size
                let mask = Rights.specific(entry.load(fromByteOffset: offset, as: DWORD.self)) & ~DWORD(FILE_EXECUTE)
                entry.storeBytes(of: mask, toByteOffset: offset, as: DWORD.self)
            }
        }
        let protectedList: DWORD = 0x8000_0000
        let set = SetSecurityInfo(handle, SE_FILE_OBJECT, DWORD(DACL_SECURITY_INFORMATION) | protectedList, nil, nil, copy, nil)
        return set == DWORD(ERROR_SUCCESS) ? 0 : fail(errorNumber(forWindowsError: set))
    }

    private static func isDenial(_ type: UInt8) -> Bool {
        [ACCESS_DENIED_ACE_TYPE, ACCESS_DENIED_OBJECT_ACE_TYPE, ACCESS_DENIED_CALLBACK_ACE_TYPE,
         ACCESS_DENIED_CALLBACK_OBJECT_ACE_TYPE].contains(Int32(type))
    }

    // MARK: Paths

    /// The path of the object open as `handle`, in the extended-length form
    /// (`\\?\C:\...`, `\\?\UNC\server\share\...`), with links resolved.
    static func finalPath(_ handle: HANDLE, naming volume: DWORD = DWORD(VOLUME_NAME_DOS)) -> String? {
        let flags = DWORD(FILE_NAME_NORMALIZED) | volume
        var wide = [WCHAR](repeating: 0, count: Int(MAX_PATH) + 1)
        var length = Int(GetFinalPathNameByHandleW(handle, &wide, DWORD(wide.count), flags))
        if length >= wide.count {
            wide = [WCHAR](repeating: 0, count: length + 1)
            length = Int(GetFinalPathNameByHandleW(handle, &wide, DWORD(wide.count), flags))
        }
        guard length > 0, length < wide.count else { return nil }
        return String(decoding: wide[..<length], as: UTF16.self)
    }

    /// The folder `path` is in, for a path in the form `finalPath` gives; nil
    /// for the root of a drive or a share, and for a form not understood.
    static func parent(of path: String) -> String? {
        var text = Substring(path)
        while text.hasSuffix("\\") { text = text.dropLast() }
        let share = #"\\?\UNC\"#, drive = #"\\?\"#
        let root: Substring
        if text.hasPrefix(share) {
            let parts = text.dropFirst(share.count).split(separator: "\\", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count >= 2 else { return nil }
            root = text.prefix(share.count + parts[0].count + 1 + parts[1].count)
        } else if text.hasPrefix(drive), text.dropFirst(drive.count + 1).first == ":" {
            root = text.prefix(drive.count + 2)
        } else {
            return nil
        }
        guard text.count > root.count, let cut = text.lastIndex(of: "\\") else { return nil }
        let head = text[..<cut]
        return head.count <= root.count ? String(root) + "\\" : String(head)
    }

    /// The path of the item `name` in the folder at `folder`.
    static func child(of folder: String, named name: String) -> String {
        folder.hasSuffix("\\") ? folder + name : folder + "\\" + name
    }

    /// The paths of the items in the folder at `folder`, or nil with `errno`
    /// set if it cannot be listed.
    private static func children(of folder: String) -> [String]? {
        var data = WIN32_FIND_DATAW()
        let search = child(of: folder, named: "*").withCString(encodedAs: UTF16.self) { FindFirstFileW($0, &data) }
        guard let search, search != INVALID_HANDLE_VALUE else {
            let code = GetLastError()
            if code == DWORD(ERROR_FILE_NOT_FOUND) { return [] }
            _ = fail(errorNumber(forWindowsError: code))
            return nil
        }
        var found: [String] = []
        repeat {
            let name = withUnsafeBytes(of: &data.cFileName) { buffer -> String in
                String(decoding: buffer.bindMemory(to: UInt16.self).prefix(while: { $0 != 0 }), as: UTF16.self)
            }
            if name != ".", name != ".." { found.append(child(of: folder, named: name)) }
        } while FindNextFileW(search, &data)
        let code = GetLastError()
        FindClose(search)
        guard code == DWORD(ERROR_NO_MORE_FILES) else {
            _ = fail(errorNumber(forWindowsError: code))
            return nil
        }
        return found
    }

    // MARK: Reading lists

    /// One entry of a list, as far as these rules read it.
    struct Entry {
        enum Kind { case allow, deny, other }
        var kind: Kind
        var flags: Int32
        var mask: DWORD
        /// The identifier's bytes; empty for an entry of another kind.
        var identifier: [UInt8]

        var passesOn: Bool { flags & (OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE) != 0 }
        var appliesToItself: Bool { flags & INHERIT_ONLY_ACE == 0 }
        var isInherited: Bool { flags & INHERITED_ACE != 0 }
        /// The private mark, as an entry of the object's own.
        var isMark: Bool {
            kind == .allow && !isInherited && !Identity.madePrivateBytes.isEmpty && identifier == Identity.madePrivateBytes
        }
    }

    /// An object's owner and list, as far as these rules read them.
    struct Found {
        var ownerIsCurrentUser: Bool
        var isProtected: Bool
        /// Nil for an object with no list at all, which lets everyone in.
        var entries: [Entry]?
    }

    static func read(_ handle: HANDLE) -> Found? {
        var owner: PSID?
        var list: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        let wanted = DWORD(OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION)
        guard GetSecurityInfo(handle, SE_FILE_OBJECT, wanted, &owner, nil, &list, nil, &descriptor) == DWORD(ERROR_SUCCESS)
        else { return nil }
        defer { LocalFree(descriptor) }
        var control: SECURITY_DESCRIPTOR_CONTROL = 0
        var revision: DWORD = 0
        guard let owner, IsValidSid(owner), GetSecurityDescriptorControl(descriptor, &control, &revision) else { return nil }
        var found = Found(
            ownerIsCurrentUser: Identity.isCurrentUser(owner), isProtected: Int32(control) & SE_DACL_PROTECTED != 0, entries: nil)
        guard let list else { return found }
        var entries: [Entry] = []
        for index in 0..<DWORD(list.pointee.AceCount) {
            var pointer: UnsafeMutableRawPointer?
            guard GetAce(list, index, &pointer), let pointer else { return nil }
            let header = pointer.load(as: ACE_HEADER.self)
            let type = Int32(header.AceType)
            let plain = type == ACCESS_ALLOWED_ACE_TYPE || type == ACCESS_DENIED_ACE_TYPE
            let identifier = pointer + MemoryLayout<ACE_HEADER>.size + MemoryLayout<DWORD>.size
            entries.append(Entry(
                kind: !plain ? .other : type == ACCESS_ALLOWED_ACE_TYPE ? .allow : .deny,
                flags: Int32(header.AceFlags),
                mask: pointer.load(fromByteOffset: MemoryLayout<ACE_HEADER>.size, as: DWORD.self),
                identifier: plain ? Identity.bytes(of: identifier) : []))
        }
        found.entries = entries
        return found
    }

    /// Opens an item by a path in the extended-length form, to read or change
    /// its list. A link is opened itself, never followed.
    private static func open(_ path: String, access: DWORD) -> HANDLE? {
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        return handle
    }
}
