import CRT
import WinSDK

// Calls that change a file through a path or a descriptor: its permission
// bits, its length, and the call that makes a clone of it. And two that ask:
// what `stat` and `access` report.

// MARK: Asking

/// What the function `stat(_:_:)` does: reports on a file, following a final
/// symbolic link. Not Apple API by this name: Swift cannot declare a type and
/// a function of one name in a module, so the structure is `stat` here, and
/// the standard overlay gives apps the function.
@discardableResult
public func _wsuStat(_ path: UnsafePointer<CChar>!, _ buf: UnsafeMutablePointer<stat>!) -> Int32 {
    // The owner and the list need the right to read them, which a file's list
    // may withhold from everybody but its owner.
    let attributes = DWORD(FILE_READ_ATTRIBUTES)
    var handle = openItem(AT_FDCWD, path, access: attributes | DWORD(READ_CONTROL), followsLink: true)
    if handle == nil, errno == EPERM { handle = openItem(AT_FDCWD, path, access: attributes, followsLink: true) }
    guard let handle else { return errno == EPERM ? fail(EACCES) : -1 }
    defer { CloseHandle(handle) }
    return fileStatus(of: handle, into: buf)
}

/// Whether the user may do with a file what `mode` says: `F_OK`, or any of
/// `R_OK`, `W_OK` and `X_OK` together. A final symbolic link is followed.
///
/// Windows is asked by opening the item with the rights in question, so the
/// answer counts everything the system counts: the access control list, the
/// read-only attribute, a volume that cannot be written. A folder may be
/// written when an entry may be added to it. A file may be run when `stat`
/// gives the user its execute bit (Docs/darwin-descriptors.md).
@discardableResult
public func access(_ path: UnsafePointer<CChar>!, _ mode: Int32) -> Int32 {
    guard mode & ~(R_OK | W_OK | X_OK) == 0 else { return fail(EINVAL) }
    var information = stat()
    guard _wsuStat(path, &information) == 0 else { return -1 }
    guard mode != F_OK else { return 0 }
    var rights: DWORD = 0
    if mode & R_OK != 0 { rights |= DWORD(FILE_READ_DATA) }
    if mode & W_OK != 0 { rights |= DWORD(FILE_WRITE_DATA) }
    if mode & X_OK != 0 {
        if information.st_mode & S_IFMT == S_IFDIR {
            rights |= DWORD(FILE_TRAVERSE)
        } else {
            guard information.st_mode & (information.st_uid == getuid() ? 0o100 : 0o001) != 0 else { return fail(EACCES) }
        }
    }
    guard rights != 0 else { return 0 }
    if let handle = openItem(AT_FDCWD, path, access: rights, followsLink: true) {
        CloseHandle(handle)
        return 0
    }
    // Held by somebody who shares nothing: the lists were passed.
    if GetLastError() == DWORD(ERROR_SHARING_VIOLATION) { return 0 }
    return errno == EPERM ? fail(EACCES) : -1
}

// MARK: Permission bits

/// Changes a file's permission bits. A final symbolic link is followed.
///
/// What the bits come to is in Docs/darwin-descriptors.md, "Ownership and
/// permissions".
@discardableResult
public func chmod(_ path: UnsafePointer<CChar>!, _ mode: mode_t) -> Int32 {
    changeMode(AT_FDCWD, path, mode, followsLink: true)
}

/// Changes the permission bits of a file named relative to the directory
/// `fd`. With `AT_SYMLINK_NOFOLLOW` a final symbolic link's own are changed.
@discardableResult
public func fchmodat(_ fd: Int32, _ path: UnsafePointer<CChar>!, _ mode: mode_t, _ flag: Int32) -> Int32 {
    guard flag & ~AT_SYMLINK_NOFOLLOW == 0 else { return fail(EINVAL) }
    return changeMode(fd, path, mode, followsLink: flag & AT_SYMLINK_NOFOLLOW == 0)
}

/// Changes the permission bits of the file open as `fd`, however it was opened.
@discardableResult
public func fchmod(_ fd: Int32, _ mode: mode_t) -> Int32 {
    guard let reference = DescriptorTable.shared.find(fd) else { return -1 }
    guard reference.file.kind == .regularFile || reference.file.kind == .directory else { return fail(EINVAL) }
    return withExtendedLifetime(reference) {
        changeMode(mode) { access in
            guard let handle = reopen(reference.file.handle, access: access) else {
                _ = fail(GetLastError() == DWORD(ERROR_ACCESS_DENIED) ? EPERM : errorNumber(forWindowsError: GetLastError()))
                return nil
            }
            return handle
        }
    }
}

/// Opens the item open as `handle` once more, with the rights `access`. One
/// that is open by a name that is gone, while it has another (a file whose
/// folder was renamed around it, HeldFiles.swift), is opened by that: the
/// list a folder passes on is found by the item's name.
private func reopen(_ handle: HANDLE, access: DWORD) -> HANDLE? {
    let sharing = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), flags = DWORD(FILE_FLAG_BACKUP_SEMANTICS)
    if PrivateFolder.finalPath(handle)?.contains(#"\$Extend\$Deleted\"#) == true, let identity = FileIdentity(handle), let path = linkedPath(handle) {
        let found = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, access, sharing, nil, DWORD(OPEN_EXISTING), flags | DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        if let found, found != INVALID_HANDLE_VALUE {
            if FileIdentity(found) == identity { return found }
            CloseHandle(found)
        }
    }
    guard let again = ReOpenFile(handle, access, sharing, flags), again != INVALID_HANDLE_VALUE else { return nil }
    return again
}

/// A path of the file open as `handle` by a name it still has, whichever it
/// was opened by. Nil when it has none.
private func linkedPath(_ handle: HANDLE) -> String? {
    // FILE_LINKS_INFORMATION: two counts, then entries of an offset to the
    // next, the folder's number (at 8), and the name's length (at 16) and
    // text. A name that is gone while the file is open is among them, in a
    // folder of the system's that nobody opens.
    let size = 64 * 1024
    let links = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
    defer { links.deallocate() }
    var block = IO_STATUS_BLOCK()
    guard Native.queryInformationFile(handle, &block, links, ULONG(size), Native.fileHardLinkInformation) >= 0 else { return nil }
    let sharing = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
    var entry = 8
    for _ in 0..<links.load(fromByteOffset: 4, as: ULONG.self) {
        let next = Int(links.load(fromByteOffset: entry, as: ULONG.self))
        var item = FILE_ID_DESCRIPTOR()
        item.dwSize = DWORD(MemoryLayout<FILE_ID_DESCRIPTOR>.size)
        item.Type = FileIdType
        item.FileId.QuadPart = links.load(fromByteOffset: entry + 8, as: Int64.self)
        if let folder = OpenFileById(handle, &item, 0, sharing, nil, DWORD(FILE_FLAG_BACKUP_SEMANTICS)), folder != INVALID_HANDLE_VALUE {
            defer { CloseHandle(folder) }
            if let path = PrivateFolder.finalPath(folder), !path.contains(#":\$Extend\"#) {
                let length = Int(links.load(fromByteOffset: entry + 16, as: ULONG.self))
                let name = UnsafeRawBufferPointer(start: links + entry + 20, count: length * 2).bindMemory(to: UInt16.self)
                return (path.hasSuffix("\\") ? path : path + "\\") + String(decoding: name, as: UTF16.self)
            }
        }
        guard next > 0 else { break }
        entry += next
    }
    return nil
}

internal func changeMode(_ directory: Int32, _ path: UnsafePointer<CChar>?, _ mode: mode_t, followsLink: Bool) -> Int32 {
    changeMode(mode) { openItem(directory, path, access: $0, followsLink: followsLink) }
}

/// Changes the mode of the item `open` opens with the rights it is given.
private func changeMode(_ mode: mode_t, open: (DWORD) -> HANDLE?) -> Int32 {
    // The rights to read and rewrite the list are what is needed. The right
    // to write attributes is wanted too, for the read-only attribute, and
    // done without where the file's present list withholds it.
    let security = DWORD(READ_CONTROL) | DWORD(WRITE_DAC)
    if let handle = open(security | DWORD(FILE_WRITE_ATTRIBUTES)) {
        defer { CloseHandle(handle) }
        return changeMode(of: handle, to: mode, writesAttributes: true)
    }
    guard errno == EPERM, let handle = open(security) else { return -1 }
    defer { CloseHandle(handle) }
    return changeMode(of: handle, to: mode, writesAttributes: false)
}

/// Opens the item a path names, relative to the directory `directory`, to
/// read or change what the system keeps about it. Returns nil with `errno`
/// set: `EPERM` when the item's access control list withholds one of the
/// rights in `access`.
///
/// Win32 asks for more than it is asked for: every handle it opens may read
/// attributes and be waited on, which a list may withhold even from the
/// file's owner. So where it is refused, the native API is asked for exactly
/// `access`.
internal func openItem(_ directory: Int32, _ path: UnsafePointer<CChar>?, access: DWORD, followsLink: Bool) -> HANDLE? {
    guard let path, path.pointee != 0 else {
        errno = ENOENT
        return nil
    }
    if directory == AT_FDCWD || isAbsolute(windowsPath(path)) {
        let handle = withWindowsPath(path) {
            CreateFileW(
                $0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                DWORD(FILE_FLAG_BACKUP_SEMANTICS) | (followsLink ? 0 : DWORD(FILE_FLAG_OPEN_REPARSE_POINT)), nil)
        }
        if let handle, handle != INVALID_HANDLE_VALUE { return handle }
        guard GetLastError() == DWORD(ERROR_ACCESS_DENIED) else {
            _ = failWithLastError()
            return nil
        }
    }
    guard let location = Location(directory: directory, path: path) else { return nil }
    defer { location.close() }
    switch Native.open(
        relativeTo: location.directory, name: location.name, access: access, disposition: FILE_OPEN,
        options: FILE_OPEN_FOR_BACKUP_INTENT | (followsLink ? 0 : FILE_OPEN_REPARSE_POINT), exactAccess: true)
    {
    case .success(let found): return found.handle
    case .failure(let failure):
        errno = failure.status == Native.accessDenied ? EPERM : failure.errorNumber
        return nil
    }
}

// MARK: Length

/// Makes the file open as `fd` exactly `length` bytes long: cuts it, or adds
/// zeros. The file position stays where it is.
@discardableResult
public func ftruncate(_ fd: Int32, _ length: off_t) -> Int32 {
    guard length >= 0 else { return fail(EINVAL) }
    guard let reference = DescriptorTable.shared.find(fd) else { return -1 }
    guard reference.file.kind == .regularFile, reference.file.canWrite else { return fail(EINVAL) }
    return withExtendedLifetime(reference) {
        var end = FILE_END_OF_FILE_INFO()
        end.EndOfFile.QuadPart = length
        let size = DWORD(MemoryLayout<FILE_END_OF_FILE_INFO>.size)
        return SetFileInformationByHandle(reference.file.handle, FileEndOfFileInfo, &end, size) ? 0 : failWithLastError()
    }
}

/// Makes a file exactly `length` bytes long, as `ftruncate` does. A final
/// symbolic link is followed.
@discardableResult
public func truncate(_ path: UnsafePointer<CChar>!, _ length: off_t) -> Int32 {
    guard length >= 0 else { return fail(EINVAL) }
    guard let handle = openItem(AT_FDCWD, path, access: DWORD(FILE_WRITE_DATA | FILE_READ_ATTRIBUTES), followsLink: true) else {
        // A refusal is the file's mode, not its owner's rights.
        return errno == EPERM ? fail(EACCES) : -1
    }
    defer { CloseHandle(handle) }
    guard let kind = FileKind(handle) else { return failWithLastError() }
    guard !kind.isDirectory else { return fail(EISDIR) }
    var end = FILE_END_OF_FILE_INFO()
    end.EndOfFile.QuadPart = length
    let size = DWORD(MemoryLayout<FILE_END_OF_FILE_INFO>.size)
    return SetFileInformationByHandle(handle, FileEndOfFileInfo, &end, size) ? 0 : failWithLastError()
}

// MARK: Clones

/// Do not follow a symbolic link at the source.
public let CLONE_NOFOLLOW: Int32 = 0x0001
/// Do not copy the owner from the source.
public let CLONE_NOOWNERCOPY: Int32 = 0x0002
/// Copy the access control list from the source.
public let CLONE_ACL: Int32 = 0x0004

/// Makes a copy of a file that shares its storage with the original until
/// either changes.
///
/// It fails with `ENOTSUP` on every volume, which is what it does on a Mac
/// for a volume that cannot clone, and which callers answer with a copy. NTFS
/// cannot. ReFS can, and this does not use it. What is wrong with the paths
/// is reported first: `ENOENT` for a source and `EEXIST` for a destination.
@discardableResult
public func clonefile(_ src: UnsafePointer<CChar>!, _ dst: UnsafePointer<CChar>!, _ flags: UInt32) -> Int32 {
    let known = UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY | CLONE_ACL)
    guard flags & ~known == 0 else { return fail(EINVAL) }
    let attributes = DWORD(FILE_READ_ATTRIBUTES)
    guard let source = openItem(AT_FDCWD, src, access: attributes, followsLink: flags & UInt32(CLONE_NOFOLLOW) == 0) else { return -1 }
    CloseHandle(source)
    if let existing = openItem(AT_FDCWD, dst, access: attributes, followsLink: false) {
        CloseHandle(existing)
        return fail(EEXIST)
    }
    return errno == ENOENT ? fail(ENOTSUP) : -1
}
