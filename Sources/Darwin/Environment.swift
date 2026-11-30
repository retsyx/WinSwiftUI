import CRT
import ShimSupport
import WinSDK

// The process environment, extended attributes that are set, and the BSD file
// flags. This file is self-contained: it uses nothing internal to the module.

// MARK: Environment

/// Sets the environment variable `name` to `value`. With `overwrite` zero, an
/// existing value is kept.
///
/// The variable changes in the C runtime's table, which `getenv` reads, and in
/// the Win32 environment, which Foundation's `ProcessInfo` and child processes
/// read. One difference from POSIX remains: the C runtime cannot hold an empty
/// value, so after setting one `getenv` reports the variable as unset, while
/// the Win32 environment holds it as empty.
@discardableResult
public func setenv(_ name: UnsafePointer<CChar>!, _ value: UnsafePointer<CChar>!, _ overwrite: Int32) -> Int32 {
    guard let name, let value, let key = validEnvironmentName(name) else {
        errno = EINVAL
        return -1
    }
    let wideKey = Array(key.utf16) + [0]
    if overwrite == 0 {
        SetLastError(0)
        let isSet = GetEnvironmentVariableW(wideKey, nil, 0) != 0 || GetLastError() != DWORD(ERROR_ENVVAR_NOT_FOUND)
        if isSet { return 0 }
    }
    let wideValue = Array(String(cString: value).utf16) + [0]
    if wideValue.count == 1 {
        // An empty value removes the variable from the C runtime's table.
        _ = _wputenv_s(wideKey, wideValue)
        guard SetEnvironmentVariableW(wideKey, wideValue) else {
            errno = ENOMEM
            return -1
        }
        return 0
    }
    let result = _wputenv_s(wideKey, wideValue)
    guard result == 0 else {
        errno = result
        return -1
    }
    return 0
}

/// Removes the environment variable `name`. Removing one that is not set succeeds.
@discardableResult
public func unsetenv(_ name: UnsafePointer<CChar>!) -> Int32 {
    guard let name, let key = validEnvironmentName(name) else {
        errno = EINVAL
        return -1
    }
    let wideKey = Array(key.utf16) + [0]
    // The C runtime removes a variable that is given an empty value.
    _ = _wputenv_s(wideKey, [0])
    _ = SetEnvironmentVariableW(wideKey, nil)
    return 0
}

/// `name` as a string, or nil when POSIX rejects it: empty, or containing "=".
private func validEnvironmentName(_ name: UnsafePointer<CChar>) -> String? {
    let key = String(cString: name)
    return key.isEmpty || key.contains("=") ? nil : key
}

// MARK: Extended attributes

/// Sets an extended attribute of a file.
@discardableResult
public func setxattr(
    _ path: UnsafePointer<CChar>!, _ name: UnsafePointer<CChar>!, _ value: UnsafeRawPointer!,
    _ size: Int, _ position: UInt32, _ options: Int32
) -> Int32 {
    unimplemented()
}

// MARK: File flags (`st_flags`)

/// Do not dump the file.
public let UF_NODUMP: Int32 = 0x0000_0001
/// The file may not be changed.
public let UF_IMMUTABLE: Int32 = 0x0000_0002
/// Writes to the file may only append.
public let UF_APPEND: Int32 = 0x0000_0004
/// The directory is opaque when viewed through a union mount.
public let UF_OPAQUE: Int32 = 0x0000_0008
/// The file is compressed by the file system.
public let UF_COMPRESSED: Int32 = 0x0000_0020
/// Renames and deletes of the file are tracked.
public let UF_TRACKED: Int32 = 0x0000_0040
/// The file needs an entitlement to read or write.
public let UF_DATAVAULT: Int32 = 0x0000_0080
/// The file is hidden from the graphical interface.
public let UF_HIDDEN: Int32 = 0x0000_8000
