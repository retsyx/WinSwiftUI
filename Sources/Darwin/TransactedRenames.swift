import CRT
import WinSDK

// Several renames that are one step: Docs/mac-file-semantics.md, "Replacing
// an item".
//
// A Mac exchanges two entries of a volume in one step (`RENAME_SWAP`), and
// Windows has no such call, but NTFS has transactions: what is renamed in one
// is seen by nobody until it is committed, and is undone if the program or
// the machine ends before that. Microsoft advises new code against them and
// may take them away, and FAT, exFAT, ReFS and network volumes have none, so
// the caller needs another way for a failure.

/// The functions of the kernel transaction manager. Nil where there is none.
private struct TransactionManager: Sendable {
    typealias Create = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, DWORD, DWORD, DWORD, DWORD, UnsafeMutablePointer<WCHAR>?) -> HANDLE?
    typealias Settle = @convention(c) (HANDLE?) -> Int32

    let create: Create
    let commit: Settle
    let rollBack: Settle

    static let shared: TransactionManager? = {
        let library = "ktmw32.dll".withCString(encodedAs: UTF16.self) {
            LoadLibraryExW($0, nil, DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32))
        }
        guard let library, let create = GetProcAddress(library, "CreateTransaction"),
              let commit = GetProcAddress(library, "CommitTransaction"), let rollBack = GetProcAddress(library, "RollbackTransaction")
        else { return nil }
        return TransactionManager(
            create: unsafeBitCast(create, to: Create.self), commit: unsafeBitCast(commit, to: Settle.self),
            rollBack: unsafeBitCast(rollBack, to: Settle.self))
    }()
}

/// Renames the items in order, each to a name that is free by then, as one
/// step: all are renamed or none is, also if the program ends in between.
/// Returns 0, or -1 with `errno` set and everything as it was; `ENOTSUP` where
/// the volume has no transactions.
///
/// A refusal that is momentary is tried again like any rename's (Refusals.swift).
/// `between` is called before each rename but the first; when it returns
/// false the renames are given up (`ECANCELED`). It is for tests.
///
/// Not Apple API.
public func _wsuRenameTogether(_ renames: [(from: String, to: String)], between: () -> Bool = { true }) -> Int32 {
    var places: [(source: Location, destination: Location)] = []
    defer { for place in places { place.source.close(); place.destination.close() } }
    for rename in renames {
        guard let source = rename.from.withCString({ Location(directory: AT_FDCWD, path: $0) }) else { return -1 }
        guard let destination = rename.to.withCString({ Location(directory: AT_FDCWD, path: $0) }) else {
            let reason = errno
            source.close()
            return fail(reason)
        }
        places.append((source, destination))
        guard lockLeavingPrivateFolder(source, for: destination) == 0 else { return -1 }
    }
    return renameTogether(places, between: between)
}

/// The renames of `_wsuRenameTogether`, for entries whose private contents
/// have their lists already (`lockLeavingPrivateFolder`).
internal func renameTogether(_ places: [(source: Location, destination: Location)], between: () -> Bool) -> Int32 {
    guard let manager = TransactionManager.shared else { return fail(ENOTSUP) }
    var renames: [(from: String, to: String)] = []
    for place in places {
        guard !FolderLock.isLocked(place.source) else { return fail(EPERM) }
        guard let from = PrivateFolder.finalPath(place.source.directory), let to = PrivateFolder.finalPath(place.destination.directory) else {
            return fail(ENOTSUP)
        }
        renames.append((PrivateFolder.child(of: from, named: place.source.name), PrivateFolder.child(of: to, named: place.destination.name)))
    }
    return retryingMomentaryRefusals {
        guard let transaction = manager.create(nil, nil, 0, 0, 0, 0, nil), transaction != INVALID_HANDLE_VALUE else {
            return (fail(ENOTSUP), false)
        }
        defer { CloseHandle(transaction) }
        for (index, rename) in renames.enumerated() {
            guard index == 0 || between() else {
                _ = manager.rollBack(transaction)
                return (fail(ECANCELED), false)
            }
            let isRenamed = rename.from.withCString(encodedAs: UTF16.self) { from in
                rename.to.withCString(encodedAs: UTF16.self) { MoveFileTransactedW(from, $0, nil, nil, 0, transaction) }
            }
            if !isRenamed {
                let code = GetLastError()
                _ = manager.rollBack(transaction)
                return (fail(errorNumber(forRefusedRename: code)), isMomentary(code, places[index].source, to: places[index].destination))
            }
        }
        guard manager.commit(transaction) != 0 else { return (failWithLastError(), false) }
        return (0, false)
    }
}

/// Whether a transacted rename was refused for a moment only. It is asked
/// once the transaction is undone, with everything in its own place again.
private func isMomentary(_ code: DWORD, _ source: Location, to destination: Location) -> Bool {
    guard code == DWORD(ERROR_ACCESS_DENIED) || code == DWORD(ERROR_SHARING_VIOLATION) else { return false }
    switch Native.open(
        relativeTo: source.directory, name: source.name, access: DWORD(DELETE), disposition: FILE_OPEN,
        options: Native.synchronous | FILE_OPEN_REPARSE_POINT)
    {
    case .success(let opened):
        defer { CloseHandle(opened.handle) }
        return renameRefusalIsMomentary(Native.accessDenied, source: opened.handle, to: destination, replacing: false)
    case .failure(let failure):
        return deletionIsHeld(failure.status)
    }
}

/// The error of a transacted rename: what says nothing of the items says that
/// the volume has no transactions.
private func errorNumber(forRefusedRename code: DWORD) -> Int32 {
    switch Int32(bitPattern: code) {
    case ERROR_ACCESS_DENIED, ERROR_SHARING_VIOLATION: return EACCES
    case ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND: return ENOENT
    case ERROR_ALREADY_EXISTS, ERROR_FILE_EXISTS: return EEXIST
    default: return ENOTSUP
    }
}
