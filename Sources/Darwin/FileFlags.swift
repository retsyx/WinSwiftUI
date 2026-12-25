import CRT
import WinSDK

// File flags: `chflags`, `lchflags`, `fchflags`, and `st_flags`.
//
// Which flags Windows can hold, and what each comes to, is in
// Docs/darwin-descriptors.md, "File flags". In short:
//
// - `UF_HIDDEN` is the hidden attribute.
// - `UF_IMMUTABLE` on a file is the read-only attribute, which Windows
//   enforces for every program that would open the file for writing. It is
//   also what `chmod` leaves on a file with a shared mode its owner may not
//   write, so the two are one here: a file made read-only is reported as
//   immutable, and it can still be renamed and removed, as such a file can on
//   a Mac.
// - Windows ignores that attribute on a folder. `UF_IMMUTABLE` and
//   `UF_APPEND` on a folder are an entry of its access control list that
//   denies everyone what the flag forbids (`FolderLock`).
// - `SF_DATALESS` is reported for a file whose contents are in the cloud.

/// The file's contents have been archived.
public let SF_ARCHIVED: Int32 = 0x0001_0000
/// The file may not be changed, and only the superuser may say otherwise.
public let SF_IMMUTABLE: Int32 = 0x0002_0000
/// Writes to the file may only append, and only the superuser may say otherwise.
public let SF_APPEND: Int32 = 0x0004_0000
/// The file is protected by the system.
public let SF_RESTRICTED: Int32 = 0x0008_0000
/// The item may not be removed, renamed or mounted on.
public let SF_NOUNLINK: Int32 = 0x0010_0000
/// The file has no data on the disk: its contents are somewhere else, and
/// reading the file brings them back.
public let SF_DATALESS: Int32 = 0x4000_0000

/// Sets a file's flags. A final symbolic link is followed.
///
/// Fails with `ENOTSUP` for a flag Windows cannot hold.
@discardableResult
public func chflags(_ path: UnsafePointer<CChar>!, _ flags: UInt32) -> Int32 {
    setFlags(flags, at: path, followsLink: true)
}

/// Sets a file's flags. A final symbolic link's own are set.
@discardableResult
public func lchflags(_ path: UnsafePointer<CChar>!, _ flags: UInt32) -> Int32 {
    setFlags(flags, at: path, followsLink: false)
}

/// Sets the flags of the file open as `fd`, however it was opened.
@discardableResult
public func fchflags(_ fd: Int32, _ flags: UInt32) -> Int32 {
    guard let reference = DescriptorTable.shared.find(fd) else { return -1 }
    guard reference.file.kind == .regularFile || reference.file.kind == .directory else { return fail(EINVAL) }
    return withExtendedLifetime(reference) {
        FileFlags.set(flags) { access in
            let handle = ReOpenFile(
                reference.file.handle, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                DWORD(FILE_FLAG_BACKUP_SEMANTICS))
            guard let handle, handle != INVALID_HANDLE_VALUE else {
                _ = fail(GetLastError() == DWORD(ERROR_ACCESS_DENIED) ? EPERM : errorNumber(forWindowsError: GetLastError()))
                return nil
            }
            return handle
        }
    }
}

private func setFlags(_ flags: UInt32, at path: UnsafePointer<CChar>?, followsLink: Bool) -> Int32 {
    FileFlags.set(flags) { openItem(AT_FDCWD, path, access: $0, followsLink: followsLink) }
}

internal enum FileFlags {
    /// The flags a file's attributes stand for.
    static func flags(attributes: DWORD) -> UInt32 {
        var flags: UInt32 = 0
        if attributes & DWORD(FILE_ATTRIBUTE_HIDDEN) != 0 { flags |= UInt32(UF_HIDDEN) }
        if attributes & DWORD(FILE_ATTRIBUTE_READONLY) != 0, attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) == 0 {
            flags |= UInt32(UF_IMMUTABLE)
        }
        if attributes & DWORD(FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS) != 0 { flags |= UInt32(SF_DATALESS) }
        return flags
    }

    /// Sets the flags of the item `open` opens with the rights it is given.
    /// Returns 0, or -1 with `errno` set.
    static func set(_ flags: UInt32, open: (DWORD) -> HANDLE?) -> Int32 {
        let attributeRights = DWORD(FILE_READ_ATTRIBUTES) | DWORD(FILE_WRITE_ATTRIBUTES)
        guard let handle = open(attributeRights) else { return -1 }
        defer { CloseHandle(handle) }
        var basic = FILE_BASIC_INFO()
        let size = DWORD(MemoryLayout<FILE_BASIC_INFO>.size)
        guard GetFileInformationByHandleEx(handle, FileBasicInfo, &basic, size) else { return failWithLastError() }
        let isDirectory = basic.FileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0

        // The system's own flag for a file without data is neither set nor
        // cleared by asking, as on Darwin.
        let wanted = flags & ~UInt32(SF_DATALESS)
        let locks = UInt32(UF_IMMUTABLE) | (isDirectory ? UInt32(UF_APPEND) : 0)
        guard wanted & ~(UInt32(UF_HIDDEN) | locks) == 0 else { return fail(ENOTSUP) }

        if isDirectory {
            let lock = wanted & locks
            guard let security = open(DWORD(READ_CONTROL)) else { return -1 }
            let held = FolderLock.flags(of: security)
            CloseHandle(security)
            if lock != held {
                guard let changing = open(DWORD(READ_CONTROL) | DWORD(WRITE_DAC)) else { return -1 }
                defer { CloseHandle(changing) }
                guard FolderLock.set(lock, on: changing) == 0 else { return -1 }
            }
        }

        var updated = basic.FileAttributes & ~DWORD(FILE_ATTRIBUTE_HIDDEN)
        if wanted & UInt32(UF_HIDDEN) != 0 { updated |= DWORD(FILE_ATTRIBUTE_HIDDEN) }
        if !isDirectory {
            updated &= ~DWORD(FILE_ATTRIBUTE_READONLY)
            if wanted & UInt32(UF_IMMUTABLE) != 0 { updated |= DWORD(FILE_ATTRIBUTE_READONLY) }
        }
        if updated == 0 { updated = DWORD(FILE_ATTRIBUTE_NORMAL) }
        guard updated != basic.FileAttributes else { return 0 }
        // Times of zero are left as they are.
        var change = FILE_BASIC_INFO()
        change.FileAttributes = updated
        return SetFileInformationByHandle(handle, FileBasicInfo, &change, size) ? 0 : failWithLastError()
    }
}

/// `UF_IMMUTABLE` and `UF_APPEND` on a folder: an entry at the head of its
/// access control list that denies everyone adding to the folder, removing it
/// and removing through it what is inside, or only the last two. It passes on
/// to nothing. The system holds every program to it.
///
/// Windows lets an item be removed by a right on the item as well as by one
/// on its folder. So what is in a locked folder can still be removed by
/// whoever may remove the item itself, which on a Mac nobody can; and the
/// locked folder could be removed by a right on the folder it is in, which
/// this module's `rename`, `unlink` and `rmdir` refuse (`isLocked`).
internal enum FolderLock {
    private static let appendOnly = DWORD(FILE_DELETE_CHILD) | DWORD(DELETE)
    private static let immutable = appendOnly | DWORD(FILE_ADD_FILE) | DWORD(FILE_ADD_SUBDIRECTORY)

    private static func denied(by flags: UInt32) -> DWORD {
        flags & UInt32(UF_IMMUTABLE) != 0 ? immutable : flags & UInt32(UF_APPEND) != 0 ? appendOnly : 0
    }

    /// The flags an access control list stands for.
    static func flags(in list: PACL?) -> UInt32 {
        var flags: UInt32 = 0
        forEachEntry(of: list) { entry, _ in flags |= meaning(of: entry) }
        return flags
    }

    /// The flags of the folder open as `handle`, which may read its list.
    static func flags(of handle: HANDLE) -> UInt32 {
        withList(of: handle) { list, _ in flags(in: list) } ?? 0
    }

    /// Whether the entry a call is about to rename or remove is a folder that
    /// one of the flags keeps in its place.
    static func isLocked(_ location: Location) -> Bool {
        guard case .success(let found) = Native.open(
            relativeTo: location.directory, name: location.name, access: DWORD(READ_CONTROL), disposition: FILE_OPEN,
            options: FILE_OPEN_REPARSE_POINT | FILE_OPEN_FOR_BACKUP_INTENT, exactAccess: true)
        else { return false }
        defer { CloseHandle(found.handle) }
        return flags(of: found.handle) != 0
    }

    /// The flags one entry stands for: 0 for every entry but the two made here.
    private static func meaning(of entry: UnsafeMutableRawPointer) -> UInt32 {
        let header = entry.load(as: ACE_HEADER.self)
        guard Int32(header.AceType) == ACCESS_DENIED_ACE_TYPE, header.AceFlags == 0, let everyone = Identity.everyone,
              EqualSid(entry + MemoryLayout<ACE_HEADER>.size + MemoryLayout<DWORD>.size, everyone) else { return 0 }
        switch entry.load(fromByteOffset: MemoryLayout<ACE_HEADER>.size, as: DWORD.self) {
        case immutable: return UInt32(UF_IMMUTABLE)
        case appendOnly: return UInt32(UF_APPEND)
        default: return 0
        }
    }

    private static func forEachEntry(of list: PACL?, _ body: (UnsafeMutableRawPointer, ACE_HEADER) -> Void) {
        var information = ACL_SIZE_INFORMATION()
        guard let list, GetAclInformation(list, &information, DWORD(MemoryLayout<ACL_SIZE_INFORMATION>.size), AclSizeInformation)
        else { return }
        for index in 0..<information.AceCount {
            var entry: UnsafeMutableRawPointer?
            if GetAce(list, index, &entry), let entry { body(entry, entry.load(as: ACE_HEADER.self)) }
        }
    }

    /// Calls `body` with the object's list and its descriptor's control bits.
    private static func withList<Result>(
        of handle: HANDLE, _ body: (PACL?, SECURITY_DESCRIPTOR_CONTROL) -> Result
    ) -> Result? {
        let wanted = DWORD(DACL_SECURITY_INFORMATION)
        var size: DWORD = 0
        GetKernelObjectSecurity(handle, wanted, nil, 0, &size)
        guard size > 0 else { return nil }
        let descriptor = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { descriptor.deallocate() }
        var present = WindowsBool(false), defaulted = WindowsBool(false), list: PACL?
        var control: SECURITY_DESCRIPTOR_CONTROL = 0, revision: DWORD = 0
        guard GetKernelObjectSecurity(handle, wanted, descriptor, size, &size),
              GetSecurityDescriptorDacl(descriptor, &present, &list, &defaulted),
              GetSecurityDescriptorControl(descriptor, &control, &revision) else { return nil }
        return body(present.boolValue ? list : nil, control)
    }

    /// Makes `flags` the folder's flags: takes out the entries made here and
    /// puts in the one that is wanted. Every other entry stays as it is.
    /// Returns 0, or -1 with `errno` set.
    static func set(_ flags: UInt32, on handle: HANDLE) -> Int32 {
        guard let everyone = Identity.everyone else { return fail(ENOTSUP) }
        let result: Int32? = withList(of: handle) { list, control in
            // A volume without access control has no list to put an entry in.
            guard let list else { return fail(ENOTSUP) }
            let denied = denied(by: flags)
            let size = Int(list.pointee.AclSize) + MemoryLayout<ACCESS_DENIED_ACE>.size + Int(GetLengthSid(everyone))
            let memory = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
            defer { memory.deallocate() }
            let entries = memory.assumingMemoryBound(to: ACL.self)
            let revision = DWORD(list.pointee.AclRevision)
            guard InitializeAcl(entries, DWORD(size), revision),
                  denied == 0 || AddAccessDeniedAce(entries, revision, denied, everyone) else { return failWithLastError() }
            var copied = true
            forEachEntry(of: list) { entry, header in
                guard meaning(of: entry) == 0 else { return }
                copied = AddAce(entries, revision, DWORD.max, entry, DWORD(header.AceSize)) && copied
            }
            guard copied else { return failWithLastError() }
            // The list keeps what it says about inheritance. The system takes
            // "automatically inherited" only from a caller that also sets the
            // request bit.
            var kept = control & SECURITY_DESCRIPTOR_CONTROL(SE_DACL_PROTECTED | SE_DACL_AUTO_INHERITED)
            if kept & SECURITY_DESCRIPTOR_CONTROL(SE_DACL_AUTO_INHERITED) != 0 {
                kept |= SECURITY_DESCRIPTOR_CONTROL(SE_DACL_AUTO_INHERIT_REQ)
            }
            var descriptor = SECURITY_DESCRIPTOR()
            guard InitializeSecurityDescriptor(&descriptor, DWORD(SECURITY_DESCRIPTOR_REVISION)),
                  SetSecurityDescriptorDacl(&descriptor, true, entries, false),
                  SetSecurityDescriptorControl(
                    &descriptor, SECURITY_DESCRIPTOR_CONTROL(SE_DACL_PROTECTED | SE_DACL_AUTO_INHERITED | SE_DACL_AUTO_INHERIT_REQ),
                    kept),
                  SetKernelObjectSecurity(handle, DWORD(DACL_SECURITY_INFORMATION), &descriptor)
            else { return GetLastError() == DWORD(ERROR_ACCESS_DENIED) ? fail(EPERM) : failWithLastError() }
            return 0
        }
        guard let result else { return failWithLastError() }
        // A file system that takes a list and drops it holds no flags.
        return result == 0 && self.flags(of: handle) != flags & (UInt32(UF_IMMUTABLE) | UInt32(UF_APPEND)) ? fail(ENOTSUP) : result
    }
}
