import WinSDK

// Owners and permission bits.
//
// This file is security-relevant. Mac code decides whether a file is private
// by comparing `st_uid` with `getuid()` and the permission bits with `0o700`
// or `0o600`. Windows has neither: it has security identifiers and access
// control lists. Everything here is computed from the object's real security
// descriptor, and every doubt is resolved towards "not mine" and "shared", so
// that a check which passes here would also pass on a Mac. The rules are in
// Docs/darwin-descriptors.md, "Ownership and permissions".

// MARK: Rights

/// The composite access rights of a file. The system headers define them as
/// expressions, which Swift does not import.
internal enum Rights {
    /// `FILE_ALL_ACCESS`.
    static let all: DWORD = 0x001F_01FF
    /// `FILE_GENERIC_READ`.
    static let read: DWORD = 0x0012_0089
    /// `FILE_GENERIC_WRITE`.
    static let write: DWORD = 0x0012_0116
    /// `FILE_GENERIC_EXECUTE`.
    static let execute: DWORD = 0x0012_00A0
}

// MARK: Identities

/// The security identifiers the rules name. They live for the whole process.
internal enum Identity {
    /// The user the process runs as.
    static let currentUser: PSID? = {
        var token: HANDLE?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else { return nil }
        defer { CloseHandle(token) }
        var size: DWORD = 0
        GetTokenInformation(token, TokenUser, nil, 0, &size)
        guard size > 0 else { return nil }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<TOKEN_USER>.alignment)
        defer { buffer.deallocate() }
        guard GetTokenInformation(token, TokenUser, buffer, size, &size),
              let identifier = buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid
        else { return nil }
        return copy(identifier)
    }()

    /// The system account, `S-1-5-18`.
    static let system = wellKnown(WinLocalSystemSid)
    /// The Administrators group, `S-1-5-32-544`.
    static let administrators = wellKnown(WinBuiltinAdministratorsSid)
    /// The placeholder an inheritable entry uses for "whoever creates the child", `S-1-3-0`.
    static let creatorOwner = wellKnown(WinCreatorOwnerSid)
    /// The placeholder for the rights of an object's owner, `S-1-3-4`.
    static let ownerRights = wellKnown(WinCreatorOwnerRightsSid)
    /// Everyone, `S-1-1-0`.
    static let everyone = wellKnown(WinWorldSid)

    /// Whether the process holds the Administrators group enabled, which is
    /// what "running elevated" means. A filtered token carries the group for
    /// denials only and answers false.
    static let isElevated: Bool = {
        guard let administrators else { return false }
        var member = WindowsBool(false)
        return CheckTokenMembership(nil, administrators, &member) && member.boolValue
    }()

    /// The number `getuid()` reports: the last component of the user's
    /// identifier, which is unique among a machine's or a domain's accounts
    /// and never zero for an account. It names the current user and nobody
    /// else; see `userNumber(forOwner:)`.
    static let currentUserNumber: uid_t = {
        guard let currentUser else { return uid_t.max - 1 }
        let number = lastComponent(currentUser)
        return number == 0 ? uid_t.max - 1 : number
    }()

    /// The number reported for an owner that could not be read. It is never
    /// the current user's.
    static var unknownUserNumber: uid_t { currentUserNumber == uid_t.max ? uid_t.max - 2 : uid_t.max }

    /// The `st_uid` for a file owned by `owner`.
    ///
    /// It is `getuid()` only when the owner is the current user, or is the
    /// Administrators group while the process runs elevated, because Windows
    /// makes that group the owner of what an elevated process creates. For
    /// any other owner it is a number derived from the owner's identifier and
    /// guaranteed to differ from `getuid()`, even where the two identifiers
    /// happen to end in the same component, as a local and a domain account
    /// can.
    static func userNumber(forOwner owner: PSID?) -> uid_t {
        guard let owner, IsValidSid(owner) else { return unknownUserNumber }
        if isCurrentUser(owner) { return currentUserNumber }
        let number = lastComponent(owner)
        // Zero means the superuser to Mac code. No Windows identity is that;
        // "Everyone", which owns the files of a volume without security,
        // ends in zero.
        if number == 0 { return unknownUserNumber }
        return number == currentUserNumber ? number ^ 0x8000_0000 : number
    }

    /// Whether files owned by `owner` count as the current user's.
    static func isCurrentUser(_ owner: PSID) -> Bool {
        if let currentUser, EqualSid(owner, currentUser) { return true }
        if isElevated, let administrators, EqualSid(owner, administrators) { return true }
        return false
    }

    /// A group number for a file's primary group. Nothing in the rules reads it.
    static func groupNumber(_ group: PSID?) -> gid_t {
        guard let group, IsValidSid(group) else { return 0 }
        return lastComponent(group)
    }

    private static func lastComponent(_ identifier: PSID) -> UInt32 {
        guard let count = GetSidSubAuthorityCount(identifier), count.pointee > 0,
              let last = GetSidSubAuthority(identifier, DWORD(count.pointee - 1))
        else { return 0 }
        return last.pointee
    }

    private static func wellKnown(_ kind: WELL_KNOWN_SID_TYPE) -> PSID? {
        var size = DWORD(68)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        guard CreateWellKnownSid(kind, nil, buffer, &size) else {
            buffer.deallocate()
            return nil
        }
        return buffer
    }

    private static func copy(_ identifier: PSID) -> PSID? {
        let size = GetLengthSid(identifier)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        guard CopySid(size, buffer, identifier) else {
            buffer.deallocate()
            return nil
        }
        return buffer
    }
}

// MARK: Reading

/// Who owns an object and what its access control list allows, in POSIX terms.
internal struct Ownership {
    var user: uid_t
    var group: gid_t
    /// The nine permission bits.
    var permissions: mode_t

    /// What is reported when the security descriptor cannot be read: not the
    /// current user's, and open to everyone. A check for privacy fails.
    static var unreadable: Ownership {
        Ownership(user: Identity.unknownUserNumber, group: 0, permissions: 0o777)
    }

    /// Reads the owner and the access control list of the object behind `handle`.
    static func read(_ handle: HANDLE) -> Ownership {
        let wanted = DWORD(OWNER_SECURITY_INFORMATION | GROUP_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION)
        var size: DWORD = 0
        GetKernelObjectSecurity(handle, wanted, nil, 0, &size)
        guard size > 0 else { return unreadable }
        let descriptor = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { descriptor.deallocate() }
        guard GetKernelObjectSecurity(handle, wanted, descriptor, size, &size) else { return unreadable }

        var owner: PSID?, group: PSID?
        var defaulted = WindowsBool(false)
        guard GetSecurityDescriptorOwner(descriptor, &owner, &defaulted), let owner, IsValidSid(owner) else { return unreadable }
        GetSecurityDescriptorGroup(descriptor, &group, &defaulted)

        var present = WindowsBool(false)
        var list: PACL?
        guard GetSecurityDescriptorDacl(descriptor, &present, &list, &defaulted) else { return unreadable }
        return Ownership(
            user: Identity.userNumber(forOwner: owner), group: Identity.groupNumber(group),
            permissions: permissions(of: present.boolValue ? list : nil, owner: owner))
    }

    /// The permission bits an access control list amounts to.
    ///
    /// - A missing list lets everyone do everything: `0o777`.
    /// - The "other" bits are the union of what the list grants to any
    ///   identity outside the trusted set: the owner, the current user, the
    ///   system account, the Administrators group, and the two placeholders
    ///   for creator and owner rights. An identity not recognised is "other".
    ///   Entries that only pass on to children count too, because whatever is
    ///   created below would be open to that identity, and denials are not
    ///   subtracted. Both choices err towards reporting the object as shared.
    /// - The group bits equal the "other" bits.
    /// - The owner's bits are what the list grants the owner, by name or
    ///   through the owner-rights placeholder, plus whatever "other" has,
    ///   less what the list denies the owner.
    static func permissions(of list: PACL?, owner: PSID) -> mode_t {
        guard let list else { return 0o777 }
        var information = ACL_SIZE_INFORMATION()
        guard GetAclInformation(list, &information, DWORD(MemoryLayout<ACL_SIZE_INFORMATION>.size), AclSizeInformation) else {
            return 0o777
        }

        let ownerIsCurrentUser = Identity.isCurrentUser(owner)
        func isOwner(_ identifier: PSID) -> Bool {
            if EqualSid(identifier, owner) { return true }
            if let ownerRights = Identity.ownerRights, EqualSid(identifier, ownerRights) { return true }
            if ownerIsCurrentUser, let user = Identity.currentUser, EqualSid(identifier, user) { return true }
            return false
        }
        func isTrusted(_ identifier: PSID) -> Bool {
            if isOwner(identifier) { return true }
            for trusted in [Identity.currentUser, Identity.system, Identity.administrators, Identity.creatorOwner] {
                if let trusted, EqualSid(identifier, trusted) { return true }
            }
            return false
        }

        var grantedToOwner: DWORD = 0, deniedToOwner: DWORD = 0, grantedToOthers: DWORD = 0
        for index in 0..<information.AceCount {
            var entry: UnsafeMutableRawPointer?
            // An entry that cannot be read might grant anything.
            guard GetAce(list, index, &entry), let entry else { return 0o777 }
            let header = entry.load(as: ACE_HEADER.self)
            // Every kind of entry keeps its access mask after the header.
            let mask = specific(entry.load(fromByteOffset: MemoryLayout<ACE_HEADER>.size, as: DWORD.self))
            let identifier = entry + MemoryLayout<ACE_HEADER>.size + MemoryLayout<DWORD>.size
            let inheritOnly = Int32(header.AceFlags) & INHERIT_ONLY_ACE != 0

            switch Int32(header.AceType) {
            case ACCESS_ALLOWED_ACE_TYPE, ACCESS_ALLOWED_CALLBACK_ACE_TYPE:
                guard IsValidSid(identifier) else {
                    grantedToOthers |= mask
                    continue
                }
                if isOwner(identifier), !inheritOnly { grantedToOwner |= mask }
                if !isTrusted(identifier) { grantedToOthers |= mask }
            case ACCESS_DENIED_ACE_TYPE, ACCESS_DENIED_CALLBACK_ACE_TYPE:
                if IsValidSid(identifier), isOwner(identifier), !inheritOnly { deniedToOwner |= mask }
            default:
                // An entry of a kind not understood here is taken to grant
                // its mask to somebody unknown.
                grantedToOthers |= mask
            }
        }

        let others = sharedBits(grantedToOthers)
        let ownerBits = (bits(grantedToOwner & ~deniedToOwner) | (bits(grantedToOthers) & ~bits(deniedToOwner)))
        return ownerBits << 6 | others << 3 | others
    }

    /// An access mask with the generic rights spelled out as a file's.
    private static func specific(_ mask: DWORD) -> DWORD {
        var result = mask & 0x0FFF_FFFF
        if mask & DWORD(GENERIC_ALL) != 0 { result |= Rights.all }
        if mask & DWORD(GENERIC_READ) != 0 { result |= Rights.read }
        if mask & DWORD(GENERIC_WRITE) != 0 { result |= Rights.write }
        if mask & DWORD(GENERIC_EXECUTE) != 0 { result |= Rights.execute }
        return result
    }

    /// `rwx` for the rights that read, change and run or search an object.
    /// The same bit positions mean list, add and traverse for a directory.
    private static func bits(_ mask: DWORD) -> mode_t {
        var result: mode_t = 0
        if mask & DWORD(FILE_READ_DATA) != 0 { result |= 0o4 }
        if mask & DWORD(FILE_WRITE_DATA) != 0 { result |= 0o2 }
        if mask & DWORD(FILE_EXECUTE) != 0 { result |= 0o1 }
        return result
    }

    /// `rwx` for somebody the owner did not choose to trust. Any right that
    /// changes the object or its contents counts as writing, and the right to
    /// rewrite its access control list or take it over counts as everything.
    private static func sharedBits(_ mask: DWORD) -> mode_t {
        if mask & DWORD(WRITE_DAC | WRITE_OWNER) != 0 { return 0o7 }
        var result = bits(mask)
        let changing = FILE_WRITE_DATA | FILE_APPEND_DATA | FILE_DELETE_CHILD | FILE_WRITE_EA | FILE_WRITE_ATTRIBUTES
        if mask & (DWORD(changing) | DWORD(DELETE)) != 0 { result |= 0o2 }
        return result
    }
}

// MARK: Creating

/// The security descriptor for an object created with a private mode.
internal final class CreationSecurity {
    private let descriptor: UnsafeMutableRawPointer
    private let list: UnsafeMutableRawPointer

    /// A descriptor for a mode with no group or other bits, or nil if one
    /// cannot be built.
    ///
    /// The list is explicit and protected from inheritance. It grants the
    /// current user what the owner's bits say, and the system account and the
    /// Administrators group everything; nobody else is named. In a directory
    /// the entries pass on to whatever is created inside, so that the
    /// contents of a private directory are private too. Windows needs that
    /// where POSIX does not: a user may open a file by its full path without
    /// being allowed to search the directories above it.
    private init?(privateMode mode: mode_t, isDirectory: Bool) {
        guard let user = Identity.currentUser, let system = Identity.system, let administrators = Identity.administrators
        else { return nil }

        let size = MemoryLayout<ACL>.size
            + [user, system, administrators].reduce(0) { $0 + MemoryLayout<ACCESS_ALLOWED_ACE>.size + Int(GetLengthSid($1)) }
        list = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        descriptor = UnsafeMutableRawPointer.allocate(
            byteCount: MemoryLayout<SECURITY_DESCRIPTOR>.size, alignment: MemoryLayout<SECURITY_DESCRIPTOR>.alignment)
        let entries = list.assumingMemoryBound(to: ACL.self)
        let inheritance = isDirectory ? DWORD(OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE) : 0
        let all = Rights.all
        guard InitializeAcl(entries, DWORD(size), DWORD(ACL_REVISION)),
              AddAccessAllowedAceEx(entries, DWORD(ACL_REVISION), inheritance, Self.rights(forOwnerBits: mode >> 6), user),
              AddAccessAllowedAceEx(entries, DWORD(ACL_REVISION), inheritance, all, system),
              AddAccessAllowedAceEx(entries, DWORD(ACL_REVISION), inheritance, all, administrators),
              InitializeSecurityDescriptor(descriptor, DWORD(SECURITY_DESCRIPTOR_REVISION)),
              SetSecurityDescriptorDacl(descriptor, true, entries, false),
              SetSecurityDescriptorControl(
                  descriptor, SECURITY_DESCRIPTOR_CONTROL(SE_DACL_PROTECTED), SECURITY_DESCRIPTOR_CONTROL(SE_DACL_PROTECTED))
        else {
            list.deallocate()
            descriptor.deallocate()
            return nil
        }
    }

    deinit {
        list.deallocate()
        descriptor.deallocate()
    }

    /// The rights the owner's three bits stand for. The owner always keeps
    /// the rights to read and set the object's attributes, to remove it and
    /// to change its access control list: the owner of a file on POSIX may
    /// stat it, set its times, unlink it and chmod it whatever its mode.
    private static func rights(forOwnerBits bits: mode_t) -> DWORD {
        if bits & 0o7 == 0o7 { return Rights.all }
        var rights = DWORD(READ_CONTROL | WRITE_DAC | WRITE_OWNER | DELETE) | DWORD(SYNCHRONIZE)
            | DWORD(FILE_READ_ATTRIBUTES) | DWORD(FILE_WRITE_ATTRIBUTES)
        if bits & 0o4 != 0 { rights |= Rights.read }
        if bits & 0o2 != 0 { rights |= Rights.write | DWORD(FILE_DELETE_CHILD) }
        if bits & 0o1 != 0 { rights |= Rights.execute }
        return rights
    }

    /// What `chmod` does: gives the object open as `handle` the access control
    /// list that `mode` stands for, by the same rule as creation.
    ///
    /// - A mode with no group or other bits gets the private list described
    ///   above, protected from inheritance.
    /// - Any other mode gives the object back to its folder: its own entries
    ///   go, the protection goes, and it takes the list the folder passes on,
    ///   which is what a file newly created with that mode has. Windows has
    ///   no "group" and "other" to grant to, and naming Everyone here would
    ///   share the object more widely than its folder does.
    ///
    /// The system carries the change on to whatever is inside a directory and
    /// inherits from it, so the contents of a directory made private become
    /// private with it.
    ///
    /// `handle` needs the rights to read and to write the access control
    /// list, which an object's owner always has. Returns 0, or -1 with
    /// `errno` set.
    static func apply(mode: mode_t, to handle: HANDLE, isDirectory: Bool) -> Int32 {
        let list: DWORD = 0x4, protected: DWORD = 0x8000_0000, unprotected: DWORD = 0x2000_0000
        func set(_ entries: UnsafeMutablePointer<ACL>, _ flags: DWORD) -> Int32 {
            let code = SetSecurityInfo(handle, SE_FILE_OBJECT, list | flags, nil, nil, entries, nil)
            return code == DWORD(ERROR_SUCCESS) ? 0 : fail(code == DWORD(ERROR_ACCESS_DENIED) ? EPERM : errorNumber(forWindowsError: code))
        }

        if mode & 0o077 == 0 {
            guard let security = CreationSecurity(privateMode: mode, isDirectory: isDirectory) else { return fail(EACCES) }
            return withExtendedLifetime(security) { set(security.list.assumingMemoryBound(to: ACL.self), protected) }
        }

        var none = ACL()
        guard InitializeAcl(&none, DWORD(MemoryLayout<ACL>.size), DWORD(ACL_REVISION)) else { return failWithLastError() }
        guard set(&none, unprotected) == 0 else { return -1 }
        // A folder that passes nothing on would leave the object with an
        // empty list, which nobody may use. A new object in such a folder
        // gets the list the process gives by default; so does this one.
        var entries: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        guard GetSecurityInfo(handle, SE_FILE_OBJECT, list, nil, nil, &entries, nil, &descriptor) == DWORD(ERROR_SUCCESS) else { return 0 }
        defer { LocalFree(descriptor) }
        var information = ACL_SIZE_INFORMATION()
        guard let entries, GetAclInformation(entries, &information, DWORD(MemoryLayout<ACL_SIZE_INFORMATION>.size), AclSizeInformation),
              information.AceCount == 0
        else { return 0 }
        return withDefaultList { set($0, unprotected) } ?? 0
    }

    /// Calls `body` with the access control list the process gives to what it
    /// creates where nothing is inherited. Returns nil if it cannot be read.
    private static func withDefaultList(_ body: (UnsafeMutablePointer<ACL>) -> Int32) -> Int32? {
        var token: HANDLE?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else { return nil }
        defer { CloseHandle(token) }
        var size: DWORD = 0
        GetTokenInformation(token, TokenDefaultDacl, nil, 0, &size)
        guard size > 0 else { return nil }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<TOKEN_DEFAULT_DACL>.alignment)
        defer { buffer.deallocate() }
        guard GetTokenInformation(token, TokenDefaultDacl, buffer, size, &size),
              let entries = buffer.assumingMemoryBound(to: TOKEN_DEFAULT_DACL.self).pointee.DefaultDacl
        else { return nil }
        return body(entries)
    }

    /// Calls `body` with the security descriptor to create an object with.
    ///
    /// When `mode` has group or other bits, or the call cannot create
    /// anything, that is nil: the object inherits its access control list
    /// from the directory it is created in, as Windows does by default.
    /// Otherwise it is the private descriptor described above. If that one
    /// cannot be built, nothing is created and the result is -1 with `errno`
    /// set to `EACCES`: an object asked for as private is never created
    /// shared.
    static func with(
        mode: mode_t, isDirectory: Bool = false, creates: Bool = true, _ body: (UnsafeMutableRawPointer?) -> Int32
    ) -> Int32 {
        guard creates, mode & 0o077 == 0 else { return body(nil) }
        guard let security = CreationSecurity(privateMode: mode, isDirectory: isDirectory) else { return fail(EACCES) }
        return withExtendedLifetime(security) { body(security.descriptor) }
    }
}
