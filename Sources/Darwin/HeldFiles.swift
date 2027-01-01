import WinSDK

// A folder renamed while this process has files of it open:
// Docs/darwin-descriptors.md, "A folder renamed around its open files".
//
// A Mac renames a folder whatever is open inside it. Windows refuses while
// any file of it is open through a name in the folder, by anyone and with
// any sharing (measured). Mac code does hold such a file itself: LAD locks
// `.in-use` in a runtime it is about to retire and renames the runtime's
// folder with the lock held, so that no other LAD takes the runtime in
// between; refused here, a retired runtime, a gigabyte, was never reclaimed.
//
// A file that is open through a name outside the folder is not in the way
// (measured: through a hard link beside the folder, the folder renames, and
// the handle is the file still, with a lock taken through it held). So when
// a rename of a folder is refused, each regular file of the folder that
// this process has open by a descriptor of the table's own is opened once
// more through a hard link made beside the folder, which is removed at once,
// and the descriptor goes on over that handle: the same file, at the same
// position, open now as a file whose name was removed is open on a Mac. The
// rename is then tried again, as for any refusal that passes (Refusals.swift).
//
// The `flock` lock goes with it. A lock is one byte locked through the
// handle and a marker the description holds (Locks.swift). The marker is
// named by the file and stays where it is. The byte is locked through the
// new handle: for a shared lock before the old handle lets go of it, so there
// is no gap; for an exclusive lock after, since two handles cannot both hold
// it, and in that instant the marker is the lock: another locker of this
// layer that gets the byte finds the marker, lets go and looks again, as it
// does for a lock a child holds. A program that locks the byte with
// `LockFileEx` and knows no markers could take it in that instant, if it was
// waiting for it then; the byte is then asked back for two seconds, and if it
// does not come back the file is left as it was, lock and all, and the rename
// stays refused.
//
// What is left in the way, and refused as before: a file another process has
// open; one this process has open by a handle the table does not own (a
// Foundation file handle lends its own), or holds mapped; a directory open
// inside the folder; a file with no name left to link; a volume without hard
// links. A call on another thread that is using the descriptor at that moment
// goes on over the old handle, and the rename waits for it like for any
// other handle.

/// Where the layer's tests come in between.
internal enum HeldFilesSeam {
    /// Called with the name a file is opened by once more, before it is removed.
    @TaskLocal static var linked: (@Sendable (String) -> Void)?
    /// Called before the descriptors go over to the new handle.
    @TaskLocal static var beforeSwitch: (@Sendable () -> Void)?
}

internal enum HeldFiles {
    private static let counter = Lock()
    nonisolated(unsafe) private static var made: UInt64 = 0

    /// Moves the regular files of the folder open as `folder` that this
    /// process has open by descriptors of the table's own off the folder's
    /// names. Returns how many descriptors now use another handle.
    @discardableResult
    static func release(fromFolderOpenAs folder: HANDLE) -> Int {
        guard let root = PrivateFolder.finalPath(folder) else { return 0 }
        let prefix = (root.hasSuffix("\\") ? root : root + "\\").lowercased()
        // Descriptors duplicated from one open share its position and its
        // lock: they move together, over duplicates of one new handle.
        var opens: [ObjectIdentifier: [(descriptor: Int32, file: OpenFile, path: String)]] = [:]
        for (descriptor, file) in DescriptorTable.shared.ownedRegularFiles() {
            guard let path = PrivateFolder.finalPath(file.handle), path.count > prefix.count, path.lowercased().hasPrefix(prefix)
            else { continue }
            opens[ObjectIdentifier(file.description), default: []].append((descriptor, file, path))
        }
        return opens.values.reduce(0) { $0 + move($1, besideFolder: root) }
    }

    private static func move(_ open: [(descriptor: Int32, file: OpenFile, path: String)], besideFolder root: String) -> Int {
        guard let first = open.first, let end = root.lastIndex(of: "\\") else { return 0 }
        let number: UInt64 = counter.withLock {
            made += 1
            return made
        }
        // Beside the folder: the rename does not move it, and a rename
        // within a folder needs the right to add a name there anyway.
        let link = String(root[...end]) + ".wsu-held-\(GetCurrentProcessId())-\(number)"
        let linked = link.withCString(encodedAs: UTF16.self) { link in
            first.path.withCString(encodedAs: UTF16.self) { CreateHardLinkW(link, $0, nil) }
        }
        guard linked else { return 0 }
        HeldFilesSeam.linked?(link)
        var access: DWORD = 0
        if first.file.canRead { access |= DWORD(GENERIC_READ) }
        if first.file.canWrite { access |= DWORD(GENERIC_WRITE) }
        let opened = link.withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        // The name has served. The file stays open without it.
        let unlinked = link.withCString(encodedAs: UTF16.self) { DeleteFileW($0) }
        guard let opened, opened != INVALID_HANDLE_VALUE else { return 0 }
        guard unlinked else {
            // A name that would stay behind: nothing is moved, and it is asked to go once the handle has.
            CloseHandle(opened)
            _ = link.withCString(encodedAs: UTF16.self) { DeleteFileW($0) }
            return 0
        }

        var position = LARGE_INTEGER()
        guard SetFilePointerEx(first.file.handle, LARGE_INTEGER(), &position, DWORD(FILE_CURRENT)),
              SetFilePointerEx(opened, position, nil, DWORD(FILE_BEGIN)),
              moveLock(first.file.description.lockHeld, from: first.file.handle, to: opened)
        else {
            CloseHandle(opened)
            return 0
        }

        HeldFilesSeam.beforeSwitch?()
        var moved = 0
        var former: [OpenFile] = []
        let process = GetCurrentProcess()
        for (index, entry) in open.enumerated() {
            var handle: HANDLE? = opened
            if index > 0 {
                handle = nil
                guard DuplicateHandle(process, opened, process, &handle, 0, false, DWORD(DUPLICATE_SAME_ACCESS)) else { continue }
            }
            guard let handle else { continue }
            // A descriptor that was closed meanwhile takes no handle over.
            if let old = DescriptorTable.shared.replace(entry.descriptor, naming: entry.file, withHandle: handle) {
                former.append(old)
                moved += 1
            } else {
                CloseHandle(handle)
            }
        }
        // The old handles close here, with the last reference to each.
        former.removeAll()
        return moved
    }

    /// Has the byte of a `flock` lock held through `old` locked through
    /// `new`. False, with `old` holding it again if it can be had, when
    /// another program took the byte and kept it.
    private static func moveLock(_ held: Int32, from old: HANDLE, to new: HANDLE) -> Bool {
        guard held != 0 else { return true }
        func range() -> OVERLAPPED {
            var range = OVERLAPPED()
            range.Offset = DWORD(truncatingIfNeeded: OpenFile.lockOffset)
            range.OffsetHigh = DWORD(truncatingIfNeeded: OpenFile.lockOffset >> 32)
            return range
        }
        func take(_ handle: HANDLE, exclusive: Bool) -> Bool {
            let flags = DWORD(LOCKFILE_FAIL_IMMEDIATELY) | (exclusive ? DWORD(LOCKFILE_EXCLUSIVE_LOCK) : 0)
            let start = monotonicMilliseconds()
            while true {
                var bytes = range()
                if LockFileEx(handle, flags, 0, 1, 0, &bytes) { return true }
                guard monotonicMilliseconds() - start < momentaryRefusalLimit else { return false }
                Sleep(1)
            }
        }
        if held == LOCK_SH {
            // Two handles hold a shared lock together: the old one lets go when it closes.
            return take(new, exclusive: false)
        }
        var bytes = range()
        UnlockFileEx(old, 0, 1, 0, &bytes)
        if take(new, exclusive: true) { return true }
        _ = take(old, exclusive: true)
        return false
    }
}
