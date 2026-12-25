import WinSDK

// What `fstat` and `lstat` report.

/// Whether a reparse point with this tag stands for another name, as a
/// symbolic link does: a symbolic link, a junction, and any other tag the
/// system marks as a name surrogate. Calls that must not follow a link treat
/// them all alike.
internal func isLink(reparseTag: DWORD) -> Bool {
    reparseTag & 0x2000_0000 != 0
}

/// What identifies a file on this machine, however its path is spelled: the
/// volume it is on and its index there.
internal struct FileIdentity: Hashable {
    var volume: DWORD
    var index: UInt64

    init?(_ handle: HANDLE) {
        var information = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(handle, &information) else { return nil }
        volume = information.dwVolumeSerialNumber
        index = UInt64(information.nFileIndexHigh) << 32 | UInt64(information.nFileIndexLow)
    }
}

/// A file's attributes and, for a reparse point, its tag.
internal struct FileKind {
    var isDirectory: Bool
    var isLink: Bool

    init?(_ handle: HANDLE) {
        var information = FILE_ATTRIBUTE_TAG_INFO()
        let size = DWORD(MemoryLayout<FILE_ATTRIBUTE_TAG_INFO>.size)
        guard GetFileInformationByHandleEx(handle, FileAttributeTagInfo, &information, size) else { return nil }
        isLink = information.FileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0
            && WSUDarwin.isLink(reparseTag: information.ReparseTag)
        isDirectory = information.FileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
    }
}

/// Whether the open file is a program Windows runs as one: its name ends in
/// `.exe` or `.com`. A Mac app names it without the extension, and the
/// launcher finds it so (FoundationCompat, `ProcessLaunch.resolve`); its
/// execute bits are what the list grants, inherited or not, as Windows reads
/// them when it starts the program.
internal func isWindowsProgram(_ handle: HANDLE) -> Bool {
    // FILE_NAME_INFO: the name's length in bytes, then the name. A buffer
    // too small for the name still receives its length.
    var capacity = MemoryLayout<DWORD>.size + 520 * MemoryLayout<WCHAR>.size
    var buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: MemoryLayout<DWORD>.alignment)
    defer { buffer.deallocate() }
    if !GetFileInformationByHandleEx(handle, FileNameInfo, buffer, DWORD(capacity)) {
        guard GetLastError() == DWORD(ERROR_MORE_DATA) else { return false }
        capacity = MemoryLayout<DWORD>.size + Int(buffer.load(as: DWORD.self))
        buffer.deallocate()
        buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: MemoryLayout<DWORD>.alignment)
        guard GetFileInformationByHandleEx(handle, FileNameInfo, buffer, DWORD(capacity)) else { return false }
    }
    let length = Int(buffer.load(as: DWORD.self)) / MemoryLayout<WCHAR>.size
    let name = UnsafeBufferPointer(start: (buffer + MemoryLayout<DWORD>.size).assumingMemoryBound(to: WCHAR.self), count: length)
    guard length >= 4, name[length - 4] == WCHAR(UInt8(ascii: ".")) else { return false }
    let suffix = String(decoding: name[(length - 3)...], as: UTF16.self).lowercased()
    return suffix == "exe" || suffix == "com"
}

/// Fills `buf` from an open handle. Returns 0, or -1 with `errno` set.
///
/// - `st_uid`, `st_gid` and the permission bits come from the object's
///   security descriptor: see Security.swift.
/// - `st_ino` is the volume's file index and `st_dev` its serial number, so
///   that two descriptors on one file compare equal and stay equal across a
///   rename.
/// - `st_nlink` is zero for a file that has been removed while open.
/// - The type is `S_IFLNK` when the handle is on a link itself, which is what
///   `lstat` opens, and `S_IFIFO` for a pipe and for the marker file of a
///   FIFO made by `mkfifo`, in this process or another.
internal func fileStatus(of handle: HANDLE, into buf: UnsafeMutablePointer<stat>) -> Int32 {
    var result = stat()
    result.st_blksize = 4096

    let type = GetFileType(handle)
    if type == DWORD(FILE_TYPE_UNKNOWN), GetLastError() != DWORD(NO_ERROR) { return failWithLastError() }

    guard type == DWORD(FILE_TYPE_DISK) else {
        let ownership = Ownership.read(handle)
        result.st_uid = ownership.user
        result.st_gid = ownership.group
        result.st_mode = (type == DWORD(FILE_TYPE_PIPE) ? S_IFIFO : S_IFCHR) | ownership.permissions
        result.st_nlink = 1
        var available: DWORD = 0
        if type == DWORD(FILE_TYPE_PIPE), PeekNamedPipe(handle, nil, 0, nil, &available, nil) {
            result.st_size = off_t(available)
        }
        buf.pointee = result
        return 0
    }

    var information = BY_HANDLE_FILE_INFORMATION()
    guard GetFileInformationByHandle(handle, &information) else { return failWithLastError() }

    var format = S_IFREG
    if FileKind(handle)?.isLink == true {
        format = S_IFLNK
    } else if information.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 {
        format = S_IFDIR
    } else if FIFO.find(markerOpenAs: handle) != nil
        || (information.nFileSizeLow == 0 && information.nFileSizeHigh == 0 && FIFO.isMarker(handle)) {
        // A FIFO's marker, this process's or another's (FIFO.swift).
        format = S_IFIFO
    }

    // A regular file's execute bits are its own entries' unless Windows runs
    // it as a program (Security.swift, `Ownership.permissions`).
    let ownership = Ownership.read(handle, inheritedEntriesExecute: format != S_IFREG || isWindowsProgram(handle))
    result.st_uid = ownership.user
    result.st_gid = ownership.group
    result.st_mode = format | ownership.permissions
    result.st_flags = FileFlags.flags(attributes: information.dwFileAttributes) | (format == S_IFDIR ? ownership.folderFlags : 0)
    result.st_dev = dev_t(bitPattern: information.dwVolumeSerialNumber)
    result.st_ino = ino_t(information.nFileIndexHigh) << 32 | ino_t(information.nFileIndexLow)
    result.st_nlink = nlink_t(clamping: information.nNumberOfLinks)
    result.st_size = format == S_IFDIR ? 0 : off_t(information.nFileSizeHigh) << 32 | off_t(information.nFileSizeLow)
    result.st_blocks = (result.st_size + 511) / 512
    result.st_atimespec = unixTime(information.ftLastAccessTime)
    result.st_mtimespec = unixTime(information.ftLastWriteTime)
    result.st_ctimespec = result.st_mtimespec
    result.st_birthtimespec = unixTime(information.ftCreationTime)

    var standard = FILE_STANDARD_INFO()
    if GetFileInformationByHandleEx(handle, FileStandardInfo, &standard, DWORD(MemoryLayout<FILE_STANDARD_INFO>.size)) {
        // A removed file keeps its data until the last handle closes, and
        // has no name: no links.
        if standard.DeletePending != 0 { result.st_nlink = 0 }
        result.st_blocks = blkcnt_t(standard.AllocationSize.QuadPart / 512)
    }
    var basic = FILE_BASIC_INFO()
    if GetFileInformationByHandleEx(handle, FileBasicInfo, &basic, DWORD(MemoryLayout<FILE_BASIC_INFO>.size)) {
        // When the file's data or attributes last changed.
        result.st_ctimespec = unixTime(ticks: basic.ChangeTime.QuadPart)
    }
    buf.pointee = result
    return 0
}
