import CRT
import ShimSupport
import WinSDK

// Calls that take a path.

/// Opens a file for reading or writing.
@discardableResult
public func open(_ path: UnsafePointer<CChar>, _ oflag: Int32) -> Int32 {
    openFile(path, oflag, 0)
}

/// Opens a file, creating it with the permissions `mode` when `O_CREAT` asks for that.
@discardableResult
public func open(_ path: UnsafePointer<CChar>, _ oflag: Int32, _ mode: mode_t) -> Int32 {
    openFile(path, oflag, mode)
}

/// Opens a file named relative to the directory `fd`.
@discardableResult
public func openat(_ fd: Int32, _ path: UnsafePointer<CChar>, _ oflag: Int32) -> Int32 {
    unimplemented()
}

/// Opens or creates a file named relative to the directory `fd`.
@discardableResult
public func openat(_ fd: Int32, _ path: UnsafePointer<CChar>, _ oflag: Int32, _ mode: mode_t) -> Int32 {
    unimplemented()
}

/// Reports on a file without following a final symbolic link.
@discardableResult
public func lstat(_ path: UnsafePointer<CChar>!, _ buf: UnsafeMutablePointer<stat>!) -> Int32 {
    let handle = withWindowsPath(path) {
        CreateFileW(
            $0, DWORD(FILE_READ_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
            DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
    }
    guard let handle, handle != INVALID_HANDLE_VALUE else { return failWithLastError() }
    defer { CloseHandle(handle) }
    return status(of: handle, into: buf)
}

/// Renames a file, replacing `new` if it exists.
@discardableResult
public func rename(_ old: UnsafePointer<CChar>!, _ new: UnsafePointer<CChar>!) -> Int32 {
    let moved = withWindowsPath(old) { source in
        withWindowsPath(new) { destination in
            MoveFileExW(source, destination, DWORD(MOVEFILE_REPLACE_EXISTING))
        }
    }
    return moved ? 0 : failWithLastError()
}

/// Renames a file, with each name relative to a directory descriptor.
@discardableResult
public func renameat(
    _ fromfd: Int32, _ from: UnsafePointer<CChar>!, _ tofd: Int32, _ to: UnsafePointer<CChar>!
) -> Int32 {
    unimplemented()
}

/// Renames a file with `RENAME_EXCL` (fail if the destination exists) or
/// `RENAME_SWAP` (exchange the two files atomically).
@discardableResult
public func renamex_np(_ from: UnsafePointer<CChar>!, _ to: UnsafePointer<CChar>!, _ flags: UInt32) -> Int32 {
    unimplemented()
}

/// Removes a file, or with `AT_REMOVEDIR` a directory, named relative to the directory `fd`.
@discardableResult
public func unlinkat(_ fd: Int32, _ path: UnsafePointer<CChar>!, _ flag: Int32) -> Int32 {
    unimplemented()
}

/// Creates a directory named relative to the directory `fd`.
@discardableResult
public func mkdirat(_ fd: Int32, _ path: UnsafePointer<CChar>!, _ mode: mode_t) -> Int32 {
    unimplemented()
}

/// Creates a named pipe in the file system.
@discardableResult
public func mkfifo(_ path: UnsafePointer<CChar>!, _ mode: mode_t) -> Int32 {
    unimplemented()
}

/// Resolves a path to an absolute one with no symbolic links.
///
/// The result is written to `resolved`, which must hold `PATH_MAX` bytes, or
/// to memory from `malloc` when `resolved` is nil.
@discardableResult
public func realpath(
    _ path: UnsafePointer<CChar>!, _ resolved: UnsafeMutablePointer<CChar>!
) -> UnsafeMutablePointer<CChar>! {
    let handle = withWindowsPath(path) {
        CreateFileW(
            $0, 0, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
            DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
    }
    guard let handle, handle != INVALID_HANDLE_VALUE else {
        _ = failWithLastError()
        return nil
    }
    defer { CloseHandle(handle) }

    var wide = [WCHAR](repeating: 0, count: 32_768)
    let length = GetFinalPathNameByHandleW(handle, &wide, DWORD(wide.count), DWORD(FILE_NAME_NORMALIZED | VOLUME_NAME_DOS))
    guard length > 0, length < wide.count else {
        _ = failWithLastError()
        return nil
    }
    // The name comes back in the `\\?\` form; give the ordinary one.
    var text = String(decoding: wide[..<Int(length)], as: UTF16.self)
    if text.hasPrefix(#"\\?\UNC\"#) {
        text = #"\\"# + text.dropFirst(8)
    } else if text.hasPrefix(#"\\?\"#) {
        text = String(text.dropFirst(4))
    }

    let bytes = Array(text.utf8CString)
    if let resolved {
        guard bytes.count <= Int(PATH_MAX) else {
            errno = ENAMETOOLONG
            return nil
        }
        resolved.update(from: bytes, count: bytes.count)
        return resolved
    }
    guard let allocated = malloc(bytes.count)?.assumingMemoryBound(to: CChar.self) else {
        errno = ENOMEM
        return nil
    }
    allocated.update(from: bytes, count: bytes.count)
    return allocated
}

/// Copies a file, its metadata, or both, as `flags` say.
@discardableResult
public func copyfile(
    _ from: UnsafePointer<CChar>!, _ to: UnsafePointer<CChar>!, _ state: copyfile_state_t!,
    _ flags: copyfile_flags_t
) -> Int32 {
    unimplemented()
}

/// Reads an extended attribute of a file.
@discardableResult
public func getxattr(
    _ path: UnsafePointer<CChar>!, _ name: UnsafePointer<CChar>!, _ value: UnsafeMutableRawPointer!,
    _ size: Int, _ position: UInt32, _ options: Int32
) -> Int {
    unimplemented()
}

// MARK: Opening

/// `open` over `CreateFileW`, so that directories can be opened and files can
/// be renamed and deleted while open, as POSIX allows.
///
/// Not carried yet, and left to phase 2.2 with `fcntl`: `O_NONBLOCK` and
/// `O_EVTONLY` are accepted but not remembered on the descriptor.
private func openFile(_ path: UnsafePointer<CChar>, _ oflag: Int32, _ mode: mode_t) -> Int32 {
    let accessMode = oflag & O_ACCMODE
    var access: DWORD
    switch accessMode {
    case O_RDONLY: access = DWORD(GENERIC_READ)
    case O_WRONLY: access = DWORD(GENERIC_WRITE)
    case O_RDWR: access = DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE)
    default:
        errno = EINVAL
        return -1
    }
    if oflag & O_EVTONLY != 0 { access = DWORD(FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES) | DWORD(SYNCHRONIZE) }
    if oflag & O_APPEND != 0 {
        access = (access & ~DWORD(GENERIC_WRITE)) | DWORD(FILE_APPEND_DATA | FILE_WRITE_ATTRIBUTES) | DWORD(SYNCHRONIZE)
    }

    let disposition: Int32
    switch (oflag & O_CREAT != 0, oflag & O_EXCL != 0, oflag & O_TRUNC != 0) {
    case (true, true, _): disposition = CREATE_NEW
    case (true, false, true): disposition = CREATE_ALWAYS
    case (true, false, false): disposition = OPEN_ALWAYS
    case (false, _, true): disposition = TRUNCATE_EXISTING
    case (false, _, false): disposition = OPEN_EXISTING
    }

    var flags = DWORD(FILE_FLAG_BACKUP_SEMANTICS)
    if oflag & (O_NOFOLLOW | O_SYMLINK) != 0 { flags |= DWORD(FILE_FLAG_OPEN_REPARSE_POINT) }
    var attributes = DWORD(FILE_ATTRIBUTE_NORMAL)
    if oflag & O_CREAT != 0, mode & 0o200 == 0 { attributes = DWORD(FILE_ATTRIBUTE_READONLY) }

    // A descriptor is inherited by child processes unless O_CLOEXEC says otherwise.
    var security = SECURITY_ATTRIBUTES(
        nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: nil,
        bInheritHandle: WindowsBool(oflag & O_CLOEXEC == 0))
    let handle = withWindowsPath(path) {
        CreateFileW(
            $0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), &security,
            DWORD(disposition), flags | attributes, nil)
    }
    guard let handle, handle != INVALID_HANDLE_VALUE else { return failWithLastError() }

    var information = BY_HANDLE_FILE_INFORMATION()
    if GetFileInformationByHandle(handle, &information) {
        let isDirectory = information.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
        let isLink = information.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 && isSymbolicLink(handle)
        var failure: Int32?
        if oflag & O_NOFOLLOW != 0, isLink {
            failure = ELOOP
        } else if oflag & O_DIRECTORY != 0, !isDirectory {
            failure = ENOTDIR
        } else if isDirectory, accessMode != O_RDONLY {
            failure = EISDIR
        }
        if let failure {
            CloseHandle(handle)
            errno = failure
            return -1
        }
    }

    var runtimeFlags = _O_BINARY
    if accessMode == O_RDONLY { runtimeFlags |= _O_RDONLY }
    if oflag & O_APPEND != 0 { runtimeFlags |= _O_APPEND }
    if oflag & O_CLOEXEC != 0 { runtimeFlags |= _O_NOINHERIT }
    let descriptor = withCRT { _open_osfhandle(Int(bitPattern: handle), runtimeFlags) }
    if descriptor < 0 {
        CloseHandle(handle)
        errno = EMFILE
    }
    return descriptor
}
