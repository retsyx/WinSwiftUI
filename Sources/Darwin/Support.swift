import CRT
import WinSDK

// Helpers shared by this module's implementations. Nothing here is public.

/// Runs a call into the C runtime with its invalid-parameter handler silenced.
///
/// The C runtime's default handler ends the process when a function is given
/// a descriptor that is not open. POSIX reports `EBADF` instead, which is what
/// the C runtime does once the handler returns.
@inline(__always)
internal func withCRT<Result>(_ body: () -> Result) -> Result {
    let previous = _set_thread_local_invalid_parameter_handler { _, _, _, _, _ in }
    defer { _ = _set_thread_local_invalid_parameter_handler(previous) }
    return body()
}

/// The Win32 handle behind a C runtime descriptor, or nil with `errno` set to `EBADF`.
internal func osHandle(_ fd: Int32) -> HANDLE? {
    let raw = withCRT { _get_osfhandle(fd) }
    guard raw != -1, raw != -2, let handle = HANDLE(bitPattern: raw) else {
        errno = EBADF
        return nil
    }
    return handle
}

/// The error number that corresponds to a Win32 error code.
internal func errorNumber(forWindowsError code: DWORD) -> Int32 {
    switch Int32(bitPattern: code) {
    case ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND, ERROR_INVALID_NAME, ERROR_BAD_PATHNAME,
         ERROR_INVALID_DRIVE, ERROR_BAD_NETPATH, ERROR_BAD_NET_NAME, ERROR_NO_MORE_FILES:
        return ENOENT
    case ERROR_ACCESS_DENIED, ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION, ERROR_CURRENT_DIRECTORY,
         ERROR_PRIVILEGE_NOT_HELD:
        return EACCES
    case ERROR_FILE_EXISTS, ERROR_ALREADY_EXISTS: return EEXIST
    case ERROR_INVALID_HANDLE: return EBADF
    case ERROR_NOT_ENOUGH_MEMORY, ERROR_OUTOFMEMORY: return ENOMEM
    case ERROR_DIR_NOT_EMPTY: return ENOTEMPTY
    case ERROR_BROKEN_PIPE, ERROR_NO_DATA: return EPIPE
    case ERROR_DISK_FULL, ERROR_HANDLE_DISK_FULL: return ENOSPC
    case ERROR_NOT_SAME_DEVICE: return EXDEV
    case ERROR_TOO_MANY_OPEN_FILES: return EMFILE
    case ERROR_DIRECTORY: return ENOTDIR
    case ERROR_FILENAME_EXCED_RANGE: return ENAMETOOLONG
    case ERROR_WRITE_PROTECT: return EROFS
    case ERROR_BUSY, ERROR_PIPE_BUSY: return EBUSY
    case ERROR_CANT_RESOLVE_FILENAME: return ELOOP
    case ERROR_NOT_SUPPORTED, ERROR_INVALID_FUNCTION: return ENOTSUP
    case ERROR_SEEK, ERROR_NEGATIVE_SEEK: return EINVAL
    default: return EINVAL
    }
}

/// Sets `errno` from the calling thread's last Win32 error and returns -1.
internal func failWithLastError() -> Int32 {
    errno = errorNumber(forWindowsError: GetLastError())
    return -1
}

/// Calls `body` with `path` as a null-terminated UTF-16 string in Win32 form.
///
/// Foundation on Windows spells a file URL's path either as `C:/dir/file` or
/// as `/C:/dir/file`. The second form is not a Win32 path, so its leading
/// slash is dropped. Translation of paths beyond that belongs to the path
/// layer of phase 2.5.
internal func withWindowsPath<Result>(_ path: UnsafePointer<CChar>, _ body: (UnsafePointer<WCHAR>) -> Result) -> Result {
    var text = String(cString: path)
    let units = Array(text.utf8.prefix(3))
    if units.count == 3, units[0] == UInt8(ascii: "/"), units[2] == UInt8(ascii: ":"),
       (units[1] | 0x20) >= UInt8(ascii: "a"), (units[1] | 0x20) <= UInt8(ascii: "z") {
        text.removeFirst()
    }
    return text.withCString(encodedAs: UTF16.self, body)
}

/// Seconds and nanoseconds since 1970 for a Win32 file time.
internal func unixTime(_ time: FILETIME) -> timespec {
    // A file time counts 100-nanosecond intervals from 1601-01-01.
    let ticks = Int64(time.dwHighDateTime) << 32 | Int64(time.dwLowDateTime)
    let sinceEpoch = ticks - 116_444_736_000_000_000
    let (seconds, remainder) = sinceEpoch.quotientAndRemainder(dividingBy: 10_000_000)
    return remainder >= 0
        ? timespec(tv_sec: Int(seconds), tv_nsec: Int(remainder) * 100)
        : timespec(tv_sec: Int(seconds) - 1, tv_nsec: Int(remainder + 10_000_000) * 100)
}
