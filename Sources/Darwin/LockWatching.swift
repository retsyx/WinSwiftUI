import WinSDK

// What a dispatch source for `.funlock` waits with (FoundationCompat,
// `LockWatch`). Not Apple API.

/// Opens the regular file behind a descriptor once more, for overlapped
/// requests, and gives the byte `flock` locks in it (Locks.swift). The caller
/// closes the handle. Nil with `errno` set to `EBADF` for a descriptor that is
/// not open, or `ENOTSUP` for one that is not on a regular file.
public func _wsuOpenForLockNotification(descriptor: Int32) -> (handle: HANDLE, offset: UInt64)? {
    guard let reference = DescriptorTable.shared.find(descriptor) else { return nil }
    guard reference.file.kind == .regularFile else {
        errno = ENOTSUP
        return nil
    }
    return withExtendedLifetime(reference) {
        // Reading and writing are the rights that allow locking, and either does.
        for access in [DWORD(GENERIC_READ), DWORD(GENERIC_WRITE)] {
            let handle = ReOpenFile(
                reference.file.handle, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                DWORD(FILE_FLAG_OVERLAPPED))
            if let handle, handle != INVALID_HANDLE_VALUE { return (handle, OpenFile.lockOffset) }
        }
        _ = failWithLastError()
        return nil
    }
}

/// Whether a lock on the file open as `handle` is marked: held by a shimmed
/// process, or left with a child of one.
public func _wsuLockIsMarked(_ handle: HANDLE) -> Bool {
    LockMarker.names(for: handle).map(LockMarker.isPresent) ?? false
}
