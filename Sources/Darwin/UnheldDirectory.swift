import CRT
import WinSDK

// A directory that a descriptor names without holding it open:
// Docs/darwin-descriptors.md, "A directory opened for its events".
//
// On a Mac a folder can be renamed whatever is open inside it. Windows
// refuses while anything inside it is open, whoever opened it and however it
// is shared. A descriptor opened with `O_EVTONLY` exists to be watched and
// asked what it is, for as long as the app likes, and a Mac app expects
// nothing in the way of a rename from it. So for a directory such an entry
// keeps the directory's number on its volume, and each call opens the
// directory by that number and closes it again. Like a descriptor, the number
// stays the directory's wherever it is moved to.

/// A directory by its number on its volume.
internal struct UnheldDirectory {
    private let number: FILE_ID_128
    private let access: DWORD
    /// What `fstat` said of it when it was opened.
    private let status: stat

    /// The directory open as `handle`, with a new handle on its volume, which
    /// is what its number means anything to. Nil where the directory can be
    /// kept only by a handle: on a file server, on a volume that opens nothing
    /// by number, and for the root of a volume, which nobody renames.
    static func find(_ handle: HANDLE) -> (directory: UnheldDirectory, volume: HANDLE)? {
        var information = FILE_ID_INFO(), status = stat(), access: DWORD = 0, features: DWORD = 0
        guard GetVolumeInformationByHandleW(handle, nil, 0, nil, nil, &features, nil, 0),
              features & DWORD(FILE_SUPPORTS_OPEN_BY_FILE_ID) != 0,
              GetFileInformationByHandleEx(handle, FileIdInfo, &information, DWORD(MemoryLayout<FILE_ID_INFO>.size)),
              Native.queryInformation(handle, Native.fileAccessInformation, into: &access) >= 0,
              fileStatus(of: handle, into: &status) == 0,
              // \\?\Volume{...}\ and the path below it.
              let path = PrivateFolder.finalPath(handle, naming: DWORD(VOLUME_NAME_GUID)),
              let end = path.firstIndex(of: "}"), path[end...].hasPrefix("}\\"), path[end...].count > 2
        else { return nil }
        let root: HANDLE? = path[...path.index(after: end)].withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, DWORD(FILE_READ_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let root, root != INVALID_HANDLE_VALUE else { return nil }
        let directory = UnheldDirectory(number: information.FileId, access: access, status: status)
        // It is believed once it has found the directory.
        guard let again = directory.open(on: root) else {
            CloseHandle(root)
            return nil
        }
        defer { CloseHandle(again) }
        guard let first = FileIdentity(handle), first == FileIdentity(again) else {
            CloseHandle(root)
            return nil
        }
        return (directory, root)
    }

    /// Opens the directory, wherever it is now, for the caller to close. Nil
    /// with `errno` set: `ENOENT` once it is removed. A number that is given
    /// to another item later comes with another sequence number in it, and is
    /// another number.
    func open(on volume: HANDLE) -> HANDLE? {
        var name = FILE_ID_DESCRIPTOR()
        name.dwSize = DWORD(MemoryLayout<FILE_ID_DESCRIPTOR>.size)
        name.Type = ExtendedFileIdType
        name.ExtendedFileId = number
        let handle = OpenFileById(
            volume, &name, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(FILE_FLAG_BACKUP_SEMANTICS))
        guard let handle, handle != INVALID_HANDLE_VALUE else {
            // This is how NTFS says that nothing has the number.
            errno = GetLastError() == DWORD(ERROR_INVALID_PARAMETER) ? ENOENT : errorNumber(forWindowsError: GetLastError())
            return nil
        }
        return handle
    }

    /// A new handle on the directory open as `handle`, for overlapped reading
    /// of its change notifications. Windows refuses those through a handle
    /// that was opened by a number (`ERROR_INVALID_PARAMETER`), so this one is
    /// opened by the path the directory has now. Nil with `errno` set.
    static func openForChanges(_ handle: HANDLE) -> HANDLE? {
        // Again if it was renamed between the two calls.
        for _ in 0..<10 {
            guard let path = PrivateFolder.finalPath(handle, naming: DWORD(VOLUME_NAME_GUID)) else {
                errno = errorNumber(forWindowsError: GetLastError())
                return nil
            }
            let opened: HANDLE? = path.withCString(encodedAs: UTF16.self) {
                CreateFileW(
                    $0, DWORD(FILE_LIST_DIRECTORY), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                    DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT) | DWORD(FILE_FLAG_OVERLAPPED), nil)
            }
            if let opened, opened != INVALID_HANDLE_VALUE {
                if let found = FileIdentity(opened), found == FileIdentity(handle) { return opened }
                CloseHandle(opened)
                continue
            }
            let error = GetLastError()
            guard error == DWORD(ERROR_FILE_NOT_FOUND) || error == DWORD(ERROR_PATH_NOT_FOUND) else {
                errno = errorNumber(forWindowsError: error)
                return nil
            }
        }
        errno = ENOENT
        return nil
    }

    /// What `fstat` says once the directory is removed: what it was, with no
    /// name left, as of any file that is removed while a descriptor names it.
    var statusOnceRemoved: stat {
        var status = status
        status.st_nlink = 0
        return status
    }
}
