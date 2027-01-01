import CRT
import WinSDK

// A rename or a removal that Windows refuses for a moment:
// Docs/mac-file-semantics.md, "Refused for a moment".
//
// A Mac never refuses to rename or remove a file because another process has
// it open. Windows does, while a handle somebody holds does not share
// deletion: the search indexer and virus scanners open new files for a few
// hundred milliseconds (measured: moving a freshly unpacked folder under
// Documents failed with "access denied" for 150 to 350 ms in 4 of 7 tries),
// and a process holds its working directory until it ends. A folder cannot
// be renamed while anything inside it is open, however it was opened. So a
// rename or a removal that Windows refuses that way is tried again, for about
// two seconds, backing off, before its failure is reported.
//
// A refusal the access control lists explain is reported at once, as it was
// before, so that code which expects a refusal gets it without waiting. What
// tells the two apart, without waiting:
// - The item is opened for deletion, sharing everything. A sharing violation
//   (or a deletion already pending) is a holder in the way: momentary.
//   "Access denied" is the lists: the item's own list grants no deletion and
//   its folder's list grants no deletion of its children. Final.
// - When the item can be opened for deletion and the rename or removal is
//   still refused with "access denied", the lists did not refuse it. For a
//   rename, the folder it goes to must grant adding an entry, and an item in
//   the way must be open for deletion too; a file is never renamed over a
//   folder. What remains is a handle in the way (inside a folder being
//   renamed, or a running program's image): momentary. Unless it is this
//   process's own, a descriptor's, and the call is made on the main thread:
//   a Mac app closes its descriptors there or from there, and nothing does
//   while the main thread waits. That is final, and said at once.
// - Anything else (no such item, a folder not empty, a name in the way when
//   none may be replaced) is final.

/// How long a momentary refusal is tried again for, in milliseconds.
internal let momentaryRefusalLimit: Int64 = 2_000

/// The first pause between two tries, in milliseconds; each pause doubles, up
/// to `longestPause`.
private let firstPause: Int64 = 10
private let longestPause: Int64 = 200

/// Calls `attempt` again while it fails with a momentary refusal and the time
/// allowed has not run out. `attempt` returns what the call returns (0 for
/// success, -1 with `errno` set) and whether a failure was momentary. The last
/// failure is returned, with its `errno`.
internal func retryingMomentaryRefusals(_ attempt: () -> (result: Int32, momentary: Bool)) -> Int32 {
    let start = monotonicMilliseconds()
    var pause = firstPause
    while true {
        let (result, momentary) = attempt()
        guard result != 0, momentary else { return result }
        let reason = errno
        guard monotonicMilliseconds() - start + pause <= momentaryRefusalLimit else {
            errno = reason
            return result
        }
        Sleep(DWORD(pause))
        pause = min(pause * 2, longestPause)
    }
}

/// Calls `body` again while it throws an error that `isMomentary` says is a
/// momentary refusal, for about two seconds, backing off, as WSUDarwin's
/// `rename` and `unlinkat` do (Refusals.swift). The last error is thrown.
///
/// Not Apple API. FoundationCompat calls it around Foundation's `moveItem`
/// and `removeItem`, and in `replaceItemAt`.
public func _wsuRetryingMomentaryRefusals<Result>(
    _ body: () throws -> Result, isMomentary: (any Error) -> Bool
) throws -> Result {
    let start = monotonicMilliseconds()
    var pause = firstPause
    while true {
        do {
            return try body()
        } catch {
            guard isMomentary(error), monotonicMilliseconds() - start + pause <= momentaryRefusalLimit else { throw error }
            Sleep(DWORD(pause))
            pause = min(pause * 2, longestPause)
        }
    }
}

/// Whether a failure to open an item for deletion is a holder in the way.
internal func deletionIsHeld(_ status: NTSTATUS) -> Bool {
    status == Native.sharingViolation || status == Native.deletePending
}

/// Whether a rename of the item open as `source` to `destination` that the
/// system refused with `status` is a momentary refusal.
internal func renameRefusalIsMomentary(_ status: NTSTATUS, source: HANDLE, to destination: Location, replacing: Bool) -> Bool {
    if deletionIsHeld(status) { return true }
    guard status == Native.accessDenied || status == Native.cannotDelete else { return false }
    let sourceIsDirectory = FileKind(source).map { $0.isDirectory && !$0.isLink } ?? false

    // The folder the name goes to must let an entry of the kind be added.
    let adding = DWORD(sourceIsDirectory ? FILE_ADD_SUBDIRECTORY : FILE_ADD_FILE)
    switch Native.open(
        relativeTo: destination.directory, name: "", access: adding, disposition: FILE_OPEN,
        options: FILE_OPEN_FOR_BACKUP_INTENT, exactAccess: true)
    {
    case .success(let folder): CloseHandle(folder.handle)
    case .failure(let failure): if failure.status == Native.accessDenied { return false }
    }

    // An item in the way must be open for deletion too, and a file never
    // replaces a folder.
    if replacing {
        switch Native.open(
            relativeTo: destination.directory, name: destination.name, access: DWORD(DELETE), disposition: FILE_OPEN,
            options: Native.synchronous | FILE_OPEN_REPARSE_POINT)
        {
        case .success(let existing):
            let kind = FileKind(existing.handle)
            CloseHandle(existing.handle)
            if let kind, kind.isDirectory, !kind.isLink, !sourceIsDirectory { return false }
        case .failure(let failure):
            if deletionIsHeld(failure.status) { return true }
            if failure.status == Native.accessDenied { return false }
        }
    }
    return !(sourceIsDirectory && GetCurrentThreadId() == mainThread && descriptorHoldsItem(inside: source))
}

/// Whether one of the process's own descriptors holds an item open inside the folder open as `folder`.
private func descriptorHoldsItem(inside folder: HANDLE) -> Bool {
    guard let path = PrivateFolder.finalPath(folder)?.lowercased() else { return false }
    return DescriptorTable.shared.heldItems().contains { item in
        PrivateFolder.finalPath(item.file.handle)?.lowercased().hasPrefix(path + "\\") == true
    }
}

/// The process's first thread. Nothing else tells the main thread from the others.
private let mainThread: DWORD = {
    var first: (thread: DWORD, created: UInt64)?
    let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPTHREAD), 0)
    guard let snapshot, snapshot != INVALID_HANDLE_VALUE else { return 0 }
    defer { CloseHandle(snapshot) }
    var entry = THREADENTRY32()
    entry.dwSize = DWORD(MemoryLayout<THREADENTRY32>.size)
    var more = Thread32First(snapshot, &entry)
    while more {
        if entry.th32OwnerProcessID == GetCurrentProcessId(),
           let thread = OpenThread(DWORD(THREAD_QUERY_LIMITED_INFORMATION), false, entry.th32ThreadID) {
            var times = (FILETIME(), FILETIME(), FILETIME(), FILETIME())
            if GetThreadTimes(thread, &times.0, &times.1, &times.2, &times.3) {
                let created = UInt64(times.0.dwHighDateTime) << 32 | UInt64(times.0.dwLowDateTime)
                if first.map({ created < $0.created }) ?? true { first = (entry.th32ThreadID, created) }
            }
            CloseHandle(thread)
        }
        more = Thread32Next(snapshot, &entry)
    }
    return first?.thread ?? 0
}()

/// Whether Windows refuses to remove the item at `path` only for a moment:
/// it can be opened for deletion, or a handle somebody holds is in the way.
/// False when the access control lists refuse its deletion, or it cannot be
/// found. For a failure of a call that does not say why, such as
/// Foundation's `removeItem`.
///
/// Not Apple API.
public func _wsuRemovalIsMomentary(_ path: String) -> Bool {
    guard let location = path.withCString({ Location(directory: AT_FDCWD, path: $0) }) else { return false }
    defer { location.close() }
    switch Native.open(
        relativeTo: location.directory, name: location.name, access: DWORD(DELETE), disposition: FILE_OPEN,
        options: Native.synchronous | FILE_OPEN_REPARSE_POINT)
    {
    case .success(let opened):
        CloseHandle(opened.handle)
        return true
    case .failure(let failure):
        return deletionIsHeld(failure.status)
    }
}

/// Whether Windows refuses to rename the item at `source` to `destination`
/// only for a moment, by the rules above. For a failure of a call that does
/// not say why, such as Foundation's `moveItem`.
///
/// Not Apple API.
public func _wsuRenameIsMomentary(_ source: String, to destination: String) -> Bool {
    guard let from = source.withCString({ Location(directory: AT_FDCWD, path: $0) }) else { return false }
    defer { from.close() }
    guard let to = destination.withCString({ Location(directory: AT_FDCWD, path: $0) }) else { return false }
    defer { to.close() }
    switch Native.open(
        relativeTo: from.directory, name: from.name, access: DWORD(DELETE), disposition: FILE_OPEN,
        options: Native.synchronous | FILE_OPEN_REPARSE_POINT)
    {
    case .success(let opened):
        defer { CloseHandle(opened.handle) }
        return renameRefusalIsMomentary(Native.accessDenied, source: opened.handle, to: to, replacing: true)
    case .failure(let failure):
        return deletionIsHeld(failure.status)
    }
}
