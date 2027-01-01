import CRT
import WinSDK

// Helpers shared by this module's implementations. Nothing here is public.

// MARK: Errors

/// The error number that corresponds to a Win32 error code.
internal func errorNumber(forWindowsError code: DWORD) -> Int32 {
    switch Int32(bitPattern: code) {
    case ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND, ERROR_INVALID_NAME, ERROR_BAD_PATHNAME,
         ERROR_INVALID_DRIVE, ERROR_BAD_NETPATH, ERROR_BAD_NET_NAME, ERROR_NO_MORE_FILES:
        return ENOENT
    case ERROR_ACCESS_DENIED, ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION, ERROR_CURRENT_DIRECTORY,
         ERROR_PRIVILEGE_NOT_HELD, ERROR_DELETE_PENDING:
        return EACCES
    case ERROR_FILE_EXISTS, ERROR_ALREADY_EXISTS: return EEXIST
    case ERROR_INVALID_HANDLE: return EBADF
    case ERROR_NOT_ENOUGH_MEMORY, ERROR_OUTOFMEMORY: return ENOMEM
    case ERROR_DIR_NOT_EMPTY: return ENOTEMPTY
    case ERROR_BROKEN_PIPE, ERROR_NO_DATA, ERROR_PIPE_NOT_CONNECTED: return EPIPE
    case ERROR_DISK_FULL, ERROR_HANDLE_DISK_FULL: return ENOSPC
    case ERROR_NOT_SAME_DEVICE: return EXDEV
    case ERROR_TOO_MANY_OPEN_FILES: return EMFILE
    case ERROR_DIRECTORY: return ENOTDIR
    case ERROR_FILENAME_EXCED_RANGE: return ENAMETOOLONG
    case ERROR_WRITE_PROTECT: return EROFS
    case ERROR_BUSY, ERROR_PIPE_BUSY: return EBUSY
    case ERROR_CANT_RESOLVE_FILENAME, ERROR_STOPPED_ON_SYMLINK, ERROR_CANT_ACCESS_FILE: return ELOOP
    case ERROR_NOT_SUPPORTED, ERROR_INVALID_FUNCTION: return ENOTSUP
    case ERROR_SEEK, ERROR_NEGATIVE_SEEK: return EINVAL
    case ERROR_DISK_QUOTA_EXCEEDED: return EDQUOT
    // A disk that fails, that has gone, or that is on a network that has.
    case ERROR_CRC, ERROR_IO_DEVICE, ERROR_READ_FAULT, ERROR_WRITE_FAULT, ERROR_SECTOR_NOT_FOUND, ERROR_GEN_FAILURE: return EIO
    case ERROR_NOT_READY, ERROR_DEVICE_NOT_CONNECTED, ERROR_NO_SUCH_DEVICE, ERROR_DEV_NOT_EXIST: return ENXIO
    case ERROR_FILE_INVALID: return ESTALE
    case ERROR_SEM_TIMEOUT: return ETIMEDOUT
    case ERROR_NETNAME_DELETED: return ENOTCONN
    case ERROR_HOST_DOWN: return EHOSTDOWN
    case ERROR_HOST_UNREACHABLE: return EHOSTUNREACH
    case ERROR_NETWORK_UNREACHABLE: return ENETUNREACH
    default: return EINVAL
    }
}

/// Sets `errno` from the calling thread's last Win32 error and returns -1.
internal func failWithLastError() -> Int32 {
    errno = errorNumber(forWindowsError: GetLastError())
    return -1
}

/// The longest name an item can have, in UTF-16 units: no Windows file system
/// takes a longer one. A Mac's `NAME_MAX` is as many bytes.
internal let longestName = 255

/// `failWithLastError` after opening `path`. Windows calls a name that is too
/// long invalid, which is no telling what is wrong with it.
internal func failWithLastError(opening path: String) -> Int32 {
    if GetLastError() == DWORD(ERROR_INVALID_NAME), let name = splitLastComponent(path)?.name, name.utf16.count > longestName {
        return fail(ENAMETOOLONG)
    }
    return failWithLastError()
}

/// Sets `errno` and returns -1.
internal func fail(_ number: Int32) -> Int32 {
    errno = number
    return -1
}

// MARK: Paths

/// Whether a byte is a path separator. Mac code writes `/`; Win32 accepts both.
@inline(__always)
internal func isSeparator(_ unit: UInt8) -> Bool {
    unit == UInt8(ascii: "/") || unit == UInt8(ascii: "\\")
}

/// A path as the caller wrote it, in the form Win32 takes.
///
/// An app writes an absolute path in a Mac app's form, `/C:/dir/file`, which
/// is not a Win32 path; it loses its first slash (`_wsuWin32Path`,
/// PathForm.swift). Every other path is passed as it is. This is the form to
/// look at (is it absolute, what are its components); a call that opens or
/// changes the item takes `extendedPath`.
internal func windowsPath(_ path: UnsafePointer<CChar>) -> String {
    _wsuWin32Path(String(cString: path))
}

/// A path for a Win32 or native call on the item it names: absolute, in the
/// extended-length form, so that it reaches past `MAX_PATH` as a Mac's path
/// reaches up to 1024 characters (`_wsuExtendedPath`, PathForm.swift).
internal func extendedPath(_ path: UnsafePointer<CChar>) -> String {
    _wsuExtendedPath(String(cString: path))
}

/// Calls `body` with `path` as a null-terminated UTF-16 string in the
/// extended-length form.
internal func withWindowsPath<Result>(_ path: UnsafePointer<CChar>, _ body: (UnsafePointer<WCHAR>) -> Result) -> Result {
    extendedPath(path).withCString(encodedAs: UTF16.self, body)
}

/// Whether a path in Win32 form names its file without reference to a
/// directory descriptor: it starts at a root, a drive or a share.
internal func isAbsolute(_ path: String) -> Bool {
    let units = Array(path.utf8.prefix(2))
    guard let first = units.first else { return false }
    if isSeparator(first) { return true }
    return units.count == 2 && units[1] == UInt8(ascii: ":")
}

/// The components of a relative path, with empty ones and `.` dropped.
/// Returns nil if a component is `..`: a lookup relative to an open directory
/// cannot climb out of it on Windows, where the system resolves the name
/// below the directory's handle and never above it.
internal func relativeComponents(_ path: String) -> [Substring]? {
    var components: [Substring] = []
    for component in path.split(whereSeparator: { $0 == "/" || $0 == "\\" }) where component != "." {
        if component == ".." { return nil }
        components.append(component)
    }
    return components
}

/// The components of a path relative to the open directory `directory`, as
/// the caller wrote it: `relativeComponents` of the path in the form Win32
/// takes. Where one of its names was written otherwise than it stands because
/// Windows would have read the name itself as another item's (a dot or a
/// space at its end, a device's name: NameForm.swift), and an item is there
/// under the very names, those are the components, as `_wsuExtendedPath`
/// has it for a whole path.
internal func relativeComponents(of path: UnsafePointer<CChar>, below directory: HANDLE) -> [Substring]? {
    let written = String(cString: path)
    let named = windowsNames(in: written)
    guard let components = relativeComponents(win32Form(named?.path ?? written)) else { return nil }
    guard named?.reread == true,
          let itself = relativeComponents(win32Form(windowsNames(in: written, asItStands: true)?.path ?? written)),
          !itself.isEmpty, itself != components else { return components }
    guard case .success(let found) = Native.open(
        relativeTo: directory, name: itself.joined(separator: "\\"), access: DWORD(FILE_READ_ATTRIBUTES), disposition: FILE_OPEN,
        options: FILE_OPEN_FOR_BACKUP_INTENT | FILE_OPEN_REPARSE_POINT, exactAccess: true)
    else { return components }
    CloseHandle(found.handle)
    return itself
}

/// A path split into the directory that holds its last component and that
/// component's name. Returns nil for a path with no last component, such as
/// a drive's root, or one that ends in `.` or `..`.
internal func splitLastComponent(_ path: String) -> (directory: String, name: String)? {
    var units = Array(path.utf8)
    while units.count > 1, let last = units.last, isSeparator(last) { units.removeLast() }
    guard let cut = units.lastIndex(where: { isSeparator($0) || $0 == UInt8(ascii: ":") }) else {
        let name = String(decoding: units, as: UTF8.self)
        return name.isEmpty || name == "." || name == ".." ? nil : (".", name)
    }
    let name = String(decoding: units[(cut + 1)...], as: UTF8.self)
    guard !name.isEmpty, name != ".", name != ".." else { return nil }
    // Keep the separator of a root (`C:\`, `\`), and the colon of `C:name`.
    var directory = units[...cut]
    while directory.count > 1, let last = directory.last, isSeparator(last),
          directory.dropLast().last != UInt8(ascii: ":") {
        directory.removeLast()
    }
    return (String(decoding: directory, as: UTF8.self), name)
}

// MARK: Time

/// Seconds and nanoseconds since 1970 for a count of 100-nanosecond intervals
/// from 1601-01-01, which is how Windows keeps file times.
internal func unixTime(ticks: Int64) -> timespec {
    let sinceEpoch = ticks - 116_444_736_000_000_000
    let (seconds, remainder) = sinceEpoch.quotientAndRemainder(dividingBy: 10_000_000)
    return remainder >= 0
        ? timespec(tv_sec: Int(seconds), tv_nsec: Int(remainder) * 100)
        : timespec(tv_sec: Int(seconds) - 1, tv_nsec: Int(remainder + 10_000_000) * 100)
}

/// Seconds and nanoseconds since 1970 for a Win32 file time.
internal func unixTime(_ time: FILETIME) -> timespec {
    unixTime(ticks: Int64(time.dwHighDateTime) << 32 | Int64(time.dwLowDateTime))
}

/// A monotonic clock in milliseconds, for timeouts.
internal func monotonicMilliseconds() -> Int64 {
    var counter = LARGE_INTEGER(), frequency = LARGE_INTEGER()
    QueryPerformanceCounter(&counter)
    QueryPerformanceFrequency(&frequency)
    let (seconds, remainder) = counter.QuadPart.quotientAndRemainder(dividingBy: frequency.QuadPart)
    return seconds * 1000 + remainder * 1000 / frequency.QuadPart
}

/// Sixteen random bytes as hexadecimal, from the system's secure generator.
internal func randomName() -> String {
    var generator = SystemRandomNumberGenerator()
    let high = generator.next(), low = generator.next()
    let digits = String(high, radix: 16) + String(low, radix: 16)
    return String(repeating: "0", count: 32 - digits.count) + digits
}
