import CRT
import ShimSupport
import WinSDK

// Calls that work on an open descriptor.

/// The calling thread's error number. It is the C runtime's.
public var errno: Int32 {
    get { CRT.errno }
    set { CRT.errno = newValue }
}

/// Closes a descriptor.
@discardableResult
public func close(_ fd: Int32) -> Int32 {
    withCRT { CRT._close(fd) }
}

/// Reads up to `nbyte` bytes at the descriptor's position.
@discardableResult
public func read(_ fd: Int32, _ buf: UnsafeMutableRawPointer!, _ nbyte: Int) -> Int {
    guard nbyte >= 0 else {
        errno = EINVAL
        return -1
    }
    return Int(withCRT { CRT._read(fd, buf, UInt32(min(nbyte, Int(Int32.max)))) })
}

/// Writes up to `nbyte` bytes at the descriptor's position.
@discardableResult
public func write(_ fd: Int32, _ buf: UnsafeRawPointer!, _ nbyte: Int) -> Int {
    guard nbyte >= 0 else {
        errno = EINVAL
        return -1
    }
    return Int(withCRT { CRT._write(fd, buf, UInt32(min(nbyte, Int(Int32.max)))) })
}

/// Reads up to `nbyte` bytes at `offset` without moving the descriptor's position.
@discardableResult
public func pread(_ fd: Int32, _ buf: UnsafeMutableRawPointer!, _ nbyte: Int, _ offset: off_t) -> Int {
    guard let handle = osHandle(fd) else { return -1 }
    guard nbyte >= 0, offset >= 0 else {
        errno = EINVAL
        return -1
    }
    // Win32 moves the file pointer of a synchronous handle even for a read at
    // an explicit offset, so the position is put back afterwards.
    var position = LARGE_INTEGER()
    guard SetFilePointerEx(handle, LARGE_INTEGER(), &position, DWORD(FILE_CURRENT)) else {
        errno = ESPIPE
        return -1
    }
    defer { SetFilePointerEx(handle, position, nil, DWORD(FILE_BEGIN)) }

    var overlapped = OVERLAPPED()
    overlapped.Offset = DWORD(truncatingIfNeeded: offset)
    overlapped.OffsetHigh = DWORD(truncatingIfNeeded: offset >> 32)
    var count: DWORD = 0
    guard ReadFile(handle, buf, DWORD(min(nbyte, Int(Int32.max))), &count, &overlapped) else {
        let code = GetLastError()
        if code == DWORD(ERROR_HANDLE_EOF) { return 0 }
        errno = errorNumber(forWindowsError: code)
        return -1
    }
    return Int(count)
}

/// Writes the descriptor's buffered data through to the device.
@discardableResult
public func fsync(_ fd: Int32) -> Int32 {
    withCRT { CRT._commit(fd) }
}

/// Creates a pipe. `fds[0]` is the read end and `fds[1]` the write end.
@discardableResult
public func pipe(_ fds: UnsafeMutablePointer<Int32>!) -> Int32 {
    withCRT { CRT._pipe(fds, 65_536, _O_BINARY) }
}

/// Reports on the file a descriptor refers to.
@discardableResult
public func fstat(_ fd: Int32, _ buf: UnsafeMutablePointer<stat>!) -> Int32 {
    guard let handle = osHandle(fd) else { return -1 }
    return status(of: handle, into: buf)
}

/// Performs a control operation that takes no argument, such as `F_GETFL`.
@discardableResult
public func fcntl(_ fd: Int32, _ cmd: Int32) -> Int32 {
    unimplemented()
}

/// Performs a control operation that takes an integer, such as `F_SETFL`.
@discardableResult
public func fcntl(_ fd: Int32, _ cmd: Int32, _ value: Int32) -> Int32 {
    unimplemented()
}

/// Performs a control operation that takes a pointer, such as `F_GETPATH`.
@discardableResult
public func fcntl(_ fd: Int32, _ cmd: Int32, _ ptr: UnsafeMutableRawPointer) -> Int32 {
    unimplemented()
}

/// Waits until one of the descriptors is ready, or for `timeout` milliseconds.
@discardableResult
public func poll(_ fds: UnsafeMutablePointer<pollfd>!, _ nfds: nfds_t, _ timeout: Int32) -> Int32 {
    unimplemented()
}

/// Applies or removes an advisory lock on an open file.
///
/// The C symbol `flock` is exported as well, because Mac code reaches this
/// function with `@_silgen_name("flock")` where the structure of the same
/// name hides it.
@_cdecl("flock")
@discardableResult
public func flock(_ fd: Int32, _ operation: Int32) -> Int32 {
    unimplemented()
}

// MARK: File status

/// Fills `buf` from an open handle. Returns 0, or -1 with `errno` set.
///
/// Windows has no user and group identifiers and no permission bits, so three
/// fields are approximations, to be revisited in phase 2.2:
/// - `st_uid` is always `getuid()`: the file is reported as the caller's.
/// - The permission bits are the owner's only: `rwx` for a directory, `rw-`
///   for a file, without `w` when the read-only attribute is set.
/// - `st_ino` is the volume's file index and `st_dev` its serial number.
internal func status(of handle: HANDLE, into buf: UnsafeMutablePointer<stat>) -> Int32 {
    var result = stat()
    result.st_uid = getuid()
    result.st_blksize = 4096

    switch GetFileType(handle) {
    case DWORD(FILE_TYPE_PIPE):
        result.st_mode = S_IFIFO | 0o600
        result.st_nlink = 1
        buf.pointee = result
        return 0
    case DWORD(FILE_TYPE_CHAR):
        result.st_mode = S_IFCHR | 0o600
        result.st_nlink = 1
        buf.pointee = result
        return 0
    default:
        break
    }

    var information = BY_HANDLE_FILE_INFORMATION()
    guard GetFileInformationByHandle(handle, &information) else { return failWithLastError() }

    var kind = S_IFREG
    if information.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0, isSymbolicLink(handle) {
        kind = S_IFLNK
    } else if information.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 {
        kind = S_IFDIR
    }
    var permissions: mode_t = kind == S_IFDIR ? 0o700 : 0o600
    if information.dwFileAttributes & DWORD(FILE_ATTRIBUTE_READONLY) != 0 { permissions &= ~0o200 }

    result.st_mode = kind | permissions
    result.st_dev = dev_t(bitPattern: information.dwVolumeSerialNumber)
    result.st_ino = ino_t(information.nFileIndexHigh) << 32 | ino_t(information.nFileIndexLow)
    result.st_nlink = nlink_t(clamping: information.nNumberOfLinks)
    result.st_size = off_t(information.nFileSizeHigh) << 32 | off_t(information.nFileSizeLow)
    result.st_blocks = (result.st_size + 511) / 512
    result.st_atimespec = unixTime(information.ftLastAccessTime)
    result.st_mtimespec = unixTime(information.ftLastWriteTime)
    result.st_ctimespec = unixTime(information.ftLastWriteTime)
    result.st_birthtimespec = unixTime(information.ftCreationTime)
    buf.pointee = result
    return 0
}

/// Whether an open reparse point is a symbolic link or a junction.
internal func isSymbolicLink(_ handle: HANDLE) -> Bool {
    var tag = FILE_ATTRIBUTE_TAG_INFO()
    guard GetFileInformationByHandleEx(
        handle, FileAttributeTagInfo, &tag, DWORD(MemoryLayout<FILE_ATTRIBUTE_TAG_INFO>.size))
    else { return false }
    return tag.ReparseTag == 0xA000_000C /* symbolic link */ || tag.ReparseTag == 0xA000_0003 /* junction */
}
