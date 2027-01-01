import WinSDK

// `FileManager.replaceItemAt(_:withItemAt:backupItemName:options:)`:
// Docs/mac-file-semantics.md, "Replacing an item".
//
// Windows Foundation declares it and traps ("not yet implemented"). Mac code
// uses it to save safely: the new contents are written beside the original
// and then put in its place. The standard overlay pins it in app modules to
// the function here, which follows Apple's documentation:
//
// - The new item takes the original's place and its name, and is gone from
//   where it was. The result is the URL of the item now at the original's
//   location.
// - With `backupItemName`, the original is kept under that name in its
//   folder, replacing whatever had the name; the backup is removed after
//   success unless `.withoutDeletingBackupItem` says to keep it.
// - By default the original's creation date, permissions and extended
//   attributes (where a Mac keeps the Finder's label and color and the
//   Spotlight comment) carry over to the item that replaces it;
//   `.usingNewMetadataOnly` keeps the new item's own.
// - Either item may be a file or a directory (a package).
// - An original that does not exist is an error, `NSFileNoSuchFileError`, as
//   is a new item that does not exist. Every failure is a Cocoa file error
//   with the POSIX error under it; if the original could not be put back
//   where it was, `NSFileOriginalItemLocationKey` says where it is.
//
// How, and what is atomic (measured: Scripts/file-semantics-probe.swift):
// - A file by a file, keeping the new item's metadata: one rename with POSIX
//   semantics over the original. Atomic: the name always names one or the
//   other, even while the original is open sharing deletion. A backup is a
//   hard link to the original made first (a copy where links cannot be made).
// - A file by a file, keeping the original's metadata: `ReplaceFileW`, which
//   carries over the original's creation time, access control list,
//   attributes and the named streams the new file lacks. It is always given
//   a backup name, the caller's or a temporary one, so that whatever step
//   fails the original survives under one of the two names, and it is put
//   back if it was left under the backup name. Microsoft does not document
//   it as atomic.
// - A directory by an empty directory, without a backup: one rename with
//   POSIX semantics over it. Atomic.
// - Any other pair (NTFS renames neither a file over a directory, nor a
//   directory over a file or a directory with anything in it): the original
//   is renamed aside, under the backup name or a temporary one,
//   `.<name>.wsu-replaced-<UUID>`, and the new item renamed into its place,
//   both in one NTFS transaction (Sources/Darwin/TransactedRenames.swift).
//   Atomic: whenever the program or the machine ends, the name names the
//   whole original or the whole new item. An original that is no backup is
//   set aside in the folder the new item comes from, where a Mac's exchange
//   of the two leaves it, and nobody sees it there before the new item is in
//   place.
// - The same pair where there is no transaction (another file system than
//   NTFS, or one refused): the two renames one after the other. Between them
//   the original's name is absent, and a program that ends there leaves it
//   so. The original is therefore set aside beside its own place, never in
//   the new item's folder, which is often a temporary one that its maker, or
//   Windows, clears. It is renamed back if the second rename fails.
// - The original set aside is removed once the new item is in place, if it is
//   not a backup to keep; one that cannot be removed (something inside it is
//   open and does not share deletion) stays under its temporary name.
// - Nothing is moved out of a folder that takes no new items, because nothing
//   could be put in its place, the original included. Windows would let the
//   original go, by the right to remove the item itself.
// - Nor is a directory that may not be written exchanged with an item of
//   another folder: a directory holds its parent, as `..`, so a Mac moves one
//   to another parent only for who may write it. Windows asks nothing of it.
// - A new item on another volume is first copied beside the original, and
//   removed from where it was after the replacement.

/// The key, in the user info of an error from replacing an item, whose value
/// is the URL of the original item when the failure left it somewhere other
/// than its own location. Windows Foundation does not declare it.
public let NSFileOriginalItemLocationKey = "NSFileOriginalItemLocationKey"

/// How the layer's tests stop a replacement between its two renames.
internal enum ReplacementSeam {
    /// Called between the renames. False ends the replacement there and undoes
    /// nothing, as the end of the program would.
    @TaskLocal static var betweenRenames: (@Sendable () -> Bool)?
    /// Takes the volume for one without transactions.
    @TaskLocal static var hasNoTransactions = false
    struct Ended: Error {}
}

extension FileManager {
    /// `replaceItemAt(_:withItemAt:backupItemName:options:)`. Not Apple API:
    /// the standard overlay pins Foundation's member to this.
    public func _wsuReplaceItemAt(
        _ originalItemURL: URL, withItemAt newItemURL: URL, backupItemName: String? = nil,
        options: FileManager.ItemReplacementOptions = []
    ) throws -> URL? {
        guard originalItemURL.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme, userInfo: [NSURLErrorKey: originalItemURL]) }
        guard newItemURL.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme, userInfo: [NSURLErrorKey: newItemURL]) }
        let original = Self.systemPath(originalItemURL), suppliedNew = Self.systemPath(newItemURL)
        let folder = (original as NSString).deletingLastPathComponent
        let name = (original as NSString).lastPathComponent

        var originalStatus = WSUDarwin.stat(), newStatus = WSUDarwin.stat(), folderStatus = WSUDarwin.stat()
        guard lstat(original, &originalStatus) == 0 else { throw Self.replacementError(WSUDarwin.errno, originalItemURL) }
        guard lstat(suppliedNew, &newStatus) == 0 else { throw Self.replacementError(WSUDarwin.errno, newItemURL) }
        guard lstat(folder, &folderStatus) == 0 else { throw Self.replacementError(WSUDarwin.errno, originalItemURL) }
        let originalIsDirectory = originalStatus.st_mode & WSUDarwin.S_IFMT == WSUDarwin.S_IFDIR
        let newIsDirectory = newStatus.st_mode & WSUDarwin.S_IFMT == WSUDarwin.S_IFDIR
        let bothFiles = originalStatus.st_mode & WSUDarwin.S_IFMT == WSUDarwin.S_IFREG
            && newStatus.st_mode & WSUDarwin.S_IFMT == WSUDarwin.S_IFREG

        var backup: String?
        if let backupItemName {
            guard !backupItemName.isEmpty, !backupItemName.contains("/"), !backupItemName.contains("\\"),
                  backupItemName != ".", backupItemName != ".."
            else { throw CocoaError(.fileWriteInvalidFileName, userInfo: [NSURLErrorKey: originalItemURL]) }
            backup = (folder as NSString).appendingPathComponent(backupItemName)
        }
        let keepsBackup = backup != nil && options.contains(.withoutDeletingBackupItem)
        // The new item goes into the folder, and the original back if that fails.
        guard Self.takes(files: !originalIsDirectory || !newIsDirectory, folders: originalIsDirectory || newIsDirectory, in: folder) else { throw Self.replacementError(WSUDarwin.EACCES, originalItemURL) }
        if originalIsDirectory, backup == nil, newStatus.st_dev == folderStatus.st_dev {
            var newFolderStatus = WSUDarwin.stat()
            let leavesItsFolder = lstat((suppliedNew as NSString).deletingLastPathComponent, &newFolderStatus) != 0
                || newFolderStatus.st_ino != folderStatus.st_ino
            guard !leavesItsFolder || WSUDarwin.access(original, WSUDarwin.W_OK) == 0 else {
                throw Self.replacementError(WSUDarwin.EACCES, originalItemURL)
            }
        }

        // A new item on another volume cannot be renamed into place: it is
        // copied beside the original first.
        var new = suppliedNew
        var copied: String?
        if newStatus.st_dev != folderStatus.st_dev {
            let copy = (folder as NSString).appendingPathComponent(".\(name).wsu-new-\(UUID().uuidString)")
            do { try copyItem(atPath: suppliedNew, toPath: copy) } catch { throw Self.replacementError(error, newItemURL) }
            copied = copy
            new = copy
        }
        defer { if let copied, fileExists(atPath: copied) { try? removeItem(atPath: copied) } }

        // An item already under the backup name goes, as Apple documents.
        if let backup { try removeIfPresent(backup, reporting: originalItemURL) }

        if !options.contains(.usingNewMetadataOnly), !bothFiles {
            Self.carryMetadata(from: original, to: new, newIsDirectory: newIsDirectory)
        }

        if bothFiles, options.contains(.usingNewMetadataOnly) {
            try replaceFileByRenaming(original, with: new, backup: backup, url: originalItemURL)
        } else if bothFiles {
            try replaceFileKeepingMetadata(original, with: new, backup: backup, url: originalItemURL)
        } else if originalIsDirectory, newIsDirectory, backup == nil, WSUDarwin.rename(new, original) == 0 {
            // The original was an empty directory: replaced in one step.
        } else {
            try replaceBySettingAside(original, with: new, backup: backup, url: originalItemURL)
        }

        if let backup, !keepsBackup { try? removeIfPresent(backup, reporting: originalItemURL) }
        if copied != nil { try? removeItem(atPath: suppliedNew) }
        copied = nil
        return originalItemURL.hasDirectoryPath == newIsDirectory
            ? originalItemURL : URL(_wsuFileURLWithPath: originalItemURL._wsuPath, isDirectory: newIsDirectory)
    }

    // MARK: The ways of replacing

    /// One rename with POSIX semantics over the original, after a backup made as a hard link.
    private func replaceFileByRenaming(_ original: String, with new: String, backup: String?, url: URL) throws {
        if let backup {
            let linked = _wsuExtendedPath(backup).withCString(encodedAs: UTF16.self) { link in
                _wsuExtendedPath(original).withCString(encodedAs: UTF16.self) { CreateHardLinkW(link, $0, nil) }
            }
            if !linked {
                do { try copyItem(atPath: original, toPath: backup) } catch { throw Self.replacementError(error, url) }
            }
        }
        guard WSUDarwin.rename(new, original) == 0 else {
            let reason = WSUDarwin.errno
            if let backup { try? removeIfPresent(backup, reporting: url) }
            throw Self.replacementError(reason, url)
        }
    }

    /// `ReplaceFileW`, always with a backup name, so that the original survives a failure at any step.
    private func replaceFileKeepingMetadata(_ original: String, with new: String, backup: String?, url: URL) throws {
        // Beside the original: Windows may leave it there (see above).
        let aside = backup ?? Self.temporaryName(for: original, inFolderOf: original)
        let flags = DWORD(REPLACEFILE_IGNORE_MERGE_ERRORS) | DWORD(REPLACEFILE_IGNORE_ACL_ERRORS)
        struct Refused: Error { var code: DWORD }
        var code = DWORD(NO_ERROR)
        do {
            // Tried again while Windows refuses for a moment, as long as both
            // names are as they were (MomentaryRefusals.swift). The paths are
            // in the extended-length form, which reaches past MAX_PATH
            // (Docs/mac-file-semantics.md, "Long paths").
            try _wsuRetryingMomentaryRefusals({
                let replaced = _wsuExtendedPath(original).withCString(encodedAs: UTF16.self) { replacedName in
                    _wsuExtendedPath(new).withCString(encodedAs: UTF16.self) { replacementName in
                        _wsuExtendedPath(aside).withCString(encodedAs: UTF16.self) {
                            ReplaceFileW(replacedName, replacementName, $0, flags, nil, nil)
                        }
                    }
                }
                if !replaced { throw Refused(code: GetLastError()) }
            }) { error in
                switch Int32(bitPattern: (error as? Refused)?.code ?? 0) {
                case ERROR_SHARING_VIOLATION, ERROR_ACCESS_DENIED, ERROR_UNABLE_TO_REMOVE_REPLACED, ERROR_UNABLE_TO_MOVE_REPLACEMENT:
                    return _wsuRemovalIsMomentary(original) && _wsuRemovalIsMomentary(new)
                default:
                    return false
                }
            }
            if backup == nil { try? removeItemTryingAgain(atPath: aside) }
            return
        } catch let refused as Refused {
            code = refused.code
        }
        // The original is under the backup name and its own name is free: it
        // goes back. Every other failure leaves both names as they were.
        if code == DWORD(ERROR_UNABLE_TO_MOVE_REPLACEMENT_2), !fileExists(atPath: original), fileExists(atPath: aside) {
            if let location = Self.putBack(aside, to: original) { throw Self.replacementError(WSUDarwin.EIO, url, originalLocation: location) }
        }
        throw Self.replacementError(Self.errorNumber(forWindowsError: code), url)
    }

    /// The original renamed aside and the new item renamed into its place, in
    /// one step where the volume has one, else one after the other.
    private func replaceBySettingAside(_ original: String, with new: String, backup: String?, url: URL) throws {
        let goesOn = ReplacementSeam.betweenRenames ?? { true }
        var aside = backup ?? Self.temporaryName(for: original, inFolderOf: new)
        if !ReplacementSeam.hasNoTransactions {
            if _wsuRenameTogether([(original, aside), (new, original)], between: goesOn) == 0 {
                if backup == nil { try? removeItemTryingAgain(atPath: aside) }
                return
            }
            if WSUDarwin.errno == WSUDarwin.ECANCELED { throw ReplacementSeam.Ended() }
        }

        // What ends the program from here on leaves the original under this name.
        aside = backup ?? Self.temporaryName(for: original, inFolderOf: original)
        guard renamex_np(original, aside, UInt32(RENAME_EXCL)) == 0 else { throw Self.replacementError(WSUDarwin.errno, url) }
        guard goesOn() else { throw ReplacementSeam.Ended() }
        guard renamex_np(new, original, UInt32(RENAME_EXCL)) == 0 else {
            let reason = WSUDarwin.errno
            throw Self.replacementError(reason, url, originalLocation: Self.putBack(aside, to: original))
        }
        // What was set aside under a temporary name goes; a backup is dealt with by the caller.
        if backup == nil { try? removeItemTryingAgain(atPath: aside) }
    }

    // MARK: Helpers

    /// Whether items of the kinds asked for can be added to a folder.
    private static func takes(files: Bool, folders: Bool, in folder: String) -> Bool {
        let rights = (files ? DWORD(FILE_ADD_FILE) : 0) | (folders ? DWORD(FILE_ADD_SUBDIRECTORY) : 0)
        let handle = _wsuExtendedPath(folder.isEmpty ? "." : folder).withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, rights, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return GetLastError() != DWORD(ERROR_ACCESS_DENIED) }
        CloseHandle(handle)
        return true
    }

    /// Gives an original that was set aside its name back. Returns where it
    /// is when it cannot have it: something else may have taken it.
    private static func putBack(_ aside: String, to original: String) -> URL? {
        renamex_np(aside, original, UInt32(RENAME_EXCL)) == 0 ? nil : URL(fileURLWithPath: aside)
    }

    /// A name for the original while it is set aside, in the folder of
    /// `item`: its own, less what a name has no room for, and a unique ending.
    private static func temporaryName(for original: String, inFolderOf item: String) -> String {
        var name = (original as NSString).lastPathComponent
        while name.utf16.count > 200 { name.removeLast() }
        return ((item as NSString).deletingLastPathComponent as NSString)
            .appendingPathComponent(".\(name).wsu-replaced-\(UUID().uuidString)")
    }

    /// A file URL's path as the file system takes it: Windows' form, with a
    /// Mac's `/tmp` in the user's temporary folder.
    private static func systemPath(_ url: URL) -> String {
        _wsuWindowsPath(url._wsuPath)
    }

    private func removeIfPresent(_ path: String, reporting url: URL) throws {
        var status = WSUDarwin.stat()
        guard lstat(path, &status) == 0 else { return }
        do { try removeItemTryingAgain(atPath: path) } catch { throw Self.replacementError(error, url) }
    }

    /// The original's creation date, permissions and the extended attributes
    /// the new item lacks, given to the new item. Each is attempted, as Apple
    /// documents; one that cannot be carried over does not stop the replacement.
    private static func carryMetadata(from original: String, to new: String, newIsDirectory: Bool) {
        var status = WSUDarwin.stat()
        guard lstat(original, &status) == 0 else { return }

        // The creation date.
        let ticks = (Int64(status.st_birthtimespec.tv_sec) + 11_644_473_600) * 10_000_000 + Int64(status.st_birthtimespec.tv_nsec / 100)
        _ = setTimes(ofItemAtPath: new, created: ticks, modified: nil)

        // The permissions, as `chmod` gives them.
        _ = _wsuChangeMode(ofItemAtPath: new, to: status.st_mode & 0o7777)

        // The extended attributes, each one the new item does not have.
        let size = listxattr(original, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return }
        var names = [CChar](repeating: 0, count: size)
        let listed = listxattr(original, &names, names.count, XATTR_NOFOLLOW)
        guard listed > 0 else { return }
        for raw in names[..<listed].split(separator: 0) {
            let attribute = String(decoding: raw.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard getxattr(new, attribute, nil, 0, 0, XATTR_NOFOLLOW) < 0, WSUDarwin.errno == ENOATTR else { continue }
            let length = getxattr(original, attribute, nil, 0, 0, XATTR_NOFOLLOW)
            guard length >= 0 else { continue }
            var value = [UInt8](repeating: 0, count: max(length, 1))
            let read = value.withUnsafeMutableBytes { getxattr(original, attribute, $0.baseAddress, length, 0, XATTR_NOFOLLOW) }
            guard read >= 0 else { continue }
            _ = value.withUnsafeBytes { setxattr(new, attribute, $0.baseAddress, read, 0, XATTR_NOFOLLOW | XATTR_CREATE) }
        }
    }

    /// A date in the units Windows keeps file times in: 100 nanoseconds from 1601.
    internal static func ticks(_ date: Date) -> Int64 {
        Int64(((date.timeIntervalSince1970 + 11_644_473_600) * 10_000_000).rounded())
    }

    /// Sets an item's dates, with the right to do that and no other, which
    /// its owner always has. A date that is nil stays; a symbolic link is not followed.
    internal static func setTimes(ofItemAtPath path: String, created: Int64?, modified: Int64?) -> Bool {
        let handle = _wsuExtendedPath(path).withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, DWORD(FILE_WRITE_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return false }
        defer { CloseHandle(handle) }
        // A time of 0 leaves the one the item has.
        func time(_ ticks: Int64?) -> FILETIME {
            FILETIME(dwLowDateTime: DWORD(truncatingIfNeeded: ticks ?? 0), dwHighDateTime: DWORD(truncatingIfNeeded: (ticks ?? 0) >> 32))
        }
        var creation = time(created), writing = time(modified)
        return SetFileTime(handle, &creation, nil, &writing)
    }

    /// The POSIX error for a Win32 error of `ReplaceFileW`.
    private static func errorNumber(forWindowsError code: DWORD) -> Int32 {
        switch Int32(bitPattern: code) {
        case ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND: return WSUDarwin.ENOENT
        case ERROR_ACCESS_DENIED, ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION,
             ERROR_UNABLE_TO_REMOVE_REPLACED, ERROR_UNABLE_TO_MOVE_REPLACEMENT, ERROR_UNABLE_TO_MOVE_REPLACEMENT_2:
            return WSUDarwin.EACCES
        case ERROR_DISK_FULL, ERROR_HANDLE_DISK_FULL: return WSUDarwin.ENOSPC
        case ERROR_WRITE_PROTECT: return WSUDarwin.EROFS
        case ERROR_NOT_SAME_DEVICE: return WSUDarwin.EXDEV
        default: return WSUDarwin.EIO
        }
    }

    /// The Cocoa file error for a POSIX failure of a replacement.
    private static func replacementError(_ number: Int32, _ url: URL, originalLocation: URL? = nil) -> CocoaError {
        let code: CocoaError.Code
        switch number {
        case WSUDarwin.ENOENT: code = .fileNoSuchFile
        case WSUDarwin.EEXIST: code = .fileWriteFileExists
        case WSUDarwin.EACCES, WSUDarwin.EPERM: code = .fileWriteNoPermission
        case WSUDarwin.ENOSPC: code = .fileWriteOutOfSpace
        case WSUDarwin.EROFS: code = .fileWriteVolumeReadOnly
        case WSUDarwin.ENAMETOOLONG: code = .fileWriteInvalidFileName
        default: code = .fileWriteUnknown
        }
        var userInfo: [String: Any] = [NSURLErrorKey: url, NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(number))]
        if let originalLocation { userInfo[NSFileOriginalItemLocationKey] = originalLocation }
        return CocoaError(code, userInfo: userInfo)
    }

    /// A Foundation error from a step of a replacement, about the item `url`.
    private static func replacementError(_ error: any Error, _ url: URL) -> CocoaError {
        if let cocoa = error as? CocoaError { return cocoa }
        return CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url, NSUnderlyingErrorKey: error])
    }
}
