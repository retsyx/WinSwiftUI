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
// links. A call on another thread that is using the descriptor's position or
// its lock at that moment keeps the handle, and the rename waits for it as
// for any other handle.

/// Where the layer's tests come in between.
internal enum HeldFilesSeam {
    /// Called with the name a file is opened by once more, before it is removed.
    @TaskLocal static var linked: (@Sendable (String) -> Void)?
    /// Called before the descriptors go over to the new handle.
    @TaskLocal static var beforeSwitch: (@Sendable () -> Void)?
}

internal enum HeldFiles {
    private static let lock = Lock()
    nonisolated(unsafe) private static var made: UInt64 = 0
    /// The names made here that could not be removed, by their files.
    nonisolated(unsafe) private static var leftovers: [FileIdentity: String] = [:]

    /// Moves the regular files of the folder open as `folder` that this
    /// process has open by descriptors of the table's own off the folder's
    /// names. Returns how many descriptors now use another handle.
    @discardableResult
    static func release(fromFolderOpenAs folder: HANDLE) -> Int {
        guard let root = PrivateFolder.finalPath(folder) else { return 0 }
        let prefix = (root.hasSuffix("\\") ? root : root + "\\").lowercased()
        // Descriptors duplicated from one open share its position and its
        // lock: they move together, over duplicates of one new handle.
        var opens: [ObjectIdentifier: Description] = [:]
        for (_, file) in DescriptorTable.shared.ownedRegularFiles() {
            guard let path = PrivateFolder.finalPath(file.handle), path.count > prefix.count, path.lowercased().hasPrefix(prefix)
            else { continue }
            opens[ObjectIdentifier(file.description)] = file.description
        }
        // One that a call is using now is left for the rename's next try.
        return opens.values.reduce(0) { sum, description in
            sum + (description.whileUnused { move(description, besideFolder: root) } ?? 0)
        }
    }

    /// Call with the description to oneself (`Description.whileUnused`).
    private static func move(_ description: Description, besideFolder root: String) -> Int {
        let open = DescriptorTable.shared.ownedRegularFiles().filter { $0.file.description === description }
        // Somebody else with a handle on the same opening, a child process or
        // a file handle, shares its position and is in the way all the same.
        guard let first = open.first, handleCount(first.file.handle) == open.count,
              let opened = reopen(first.file, besideFolder: root) else { return 0 }
        defer { CloseHandle(opened) }
        // A handle for each, so that a descriptor closed meanwhile takes
        // nothing from the others.
        let process = GetCurrentProcess()
        var handles = open.compactMap { _ -> HANDLE? in
            var handle: HANDLE?
            return DuplicateHandle(process, opened, process, &handle, 0, false, DWORD(DUPLICATE_SAME_ACCESS)) ? handle : nil
        }
        defer { for handle in handles { CloseHandle(handle) } }
        var position = LARGE_INTEGER()
        guard handles.count == open.count,
              SetFilePointerEx(first.file.handle, LARGE_INTEGER(), &position, DWORD(FILE_CURRENT)),
              SetFilePointerEx(opened, position, nil, DWORD(FILE_BEGIN)),
              moveLock(description.lockHeld, from: first.file.handle, to: opened)
        else { return 0 }

        HeldFilesSeam.beforeSwitch?()
        // The old handles close with the last reference to each, here or in a
        // call that has one still. What was closed meanwhile takes none over.
        var former: [OpenFile] = []
        for (entry, handle) in zip(open, handles) {
            guard let old = DescriptorTable.shared.replace(entry.descriptor, naming: entry.file, withHandle: handle) else { continue }
            former.append(old)
            handles.removeAll { $0 == handle }
        }
        return former.count
    }

    /// Opens a file once more by a name beside the folder, which is gone when
    /// this returns. Nil when that cannot be had.
    private static func reopen(_ file: OpenFile, besideFolder root: String) -> HANDLE? {
        guard let path = PrivateFolder.finalPath(file.handle), let end = root.lastIndex(of: "\\"), let identity = FileIdentity(file.handle)
        else { return nil }
        // While a name made for the file cannot be removed, no other is made.
        if let left = lock.withLock({ leftovers[identity] }) {
            guard remove(left) else { return nil }
            lock.withLock { leftovers[identity] = nil }
        }
        let number: UInt64 = lock.withLock {
            made += 1
            return made
        }
        // Beside the folder: the rename does not move it, and a rename
        // within a folder needs the right to add a name there anyway.
        let link = String(root[...end]) + ".wsu-held-\(GetCurrentProcessId())-\(number)"
        let linked = link.withCString(encodedAs: UTF16.self) { link in
            path.withCString(encodedAs: UTF16.self) { CreateHardLinkW(link, $0, nil) }
        }
        guard linked else { return nil }
        HeldFilesSeam.linked?(link)
        var access: DWORD = 0
        if file.canRead { access |= DWORD(GENERIC_READ) }
        if file.canWrite { access |= DWORD(GENERIC_WRITE) }
        let opened = link.withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        // The name has served. The file stays open without it.
        let isRemoved = remove(link)
        if !isRemoved { lock.withLock { leftovers[identity] = link } }
        guard let opened, opened != INVALID_HANDLE_VALUE else { return nil }
        guard isRemoved else {
            CloseHandle(opened)
            return nil
        }
        return opened
    }

    /// Removes a name made here, of a read-only file too, in one try. True
    /// when it is gone.
    private static func remove(_ link: String) -> Bool {
        guard let location = link.withCString({ Location(directory: AT_FDCWD, path: $0) }) else { return errno == ENOENT }
        defer { location.close() }
        return removeEntry(location, directory: false).result == 0 || errno == ENOENT
    }

    /// How many handles there are on what `handle` has open, in all
    /// processes: the duplicates of one opening. Nil if that cannot be had.
    private static func handleCount(_ handle: HANDLE) -> Int? {
        var information = PUBLIC_OBJECT_BASIC_INFORMATION()
        let size = ULONG(MemoryLayout<PUBLIC_OBJECT_BASIC_INFORMATION>.size)
        guard Native.queryObject(handle, 0, &information, size, nil) >= 0 else { return nil }
        return Int(information.HandleCount)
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
