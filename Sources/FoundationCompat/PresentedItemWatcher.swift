import Dispatch
import WinSDK

// What a file presenter hears of changes nobody coordinated:
// Docs/mac-file-semantics.md, "A presented item that changes".
//
// On a Mac the service behind file coordination also follows the file system,
// so a presenter hears of a file that any program wrote, renamed or moved,
// whether or not it coordinated. Here the folder an item is in is watched
// while a presenter for it is registered, with Windows' own change
// notifications.

/// One file or folder of a volume, whatever its name.
private struct ItemIdentity: Equatable {
    var volume: UInt64
    var file: [UInt8]
}

/// Watches what one registered presenter presents.
///
/// A presenter is added and removed on an app's main thread. So nobody waits
/// for a look at the file system or for an answer of the presenter's for
/// long: a share that does not answer takes its time, and a presenter may
/// ask the main thread where its item is. Both happen on a queue of the
/// watcher's own, where they hold up no other presenter's either.
internal final class PresentedItemWatcher: @unchecked Sendable {
    /// For tests: called before anything at a path is looked at. It stands
    /// for a share that does not answer by taking its time and then saying
    /// true, that nothing is there.
    nonisolated(unsafe) static var _unreachableForTesting: (@Sendable (String) -> Bool)?

    /// Changes are told together once this long nothing more came: a program
    /// writes a file in several steps.
    private static let quiet: UInt64 = 100_000_000
    /// But no later than this after the first of them.
    private static let limit: UInt64 = 500_000_000
    /// How long an item that left its place is waited for there, before it is
    /// taken for moved or removed: a program may put the next version there.
    private static let patience: UInt64 = 250_000_000
    /// How often a folder that is not there is looked for.
    private static let returning = DispatchTimeInterval.seconds(2)
    /// How long `start` waits for an item that looks to be on this machine.
    private static let reach = DispatchTimeInterval.seconds(1)

    private(set) weak var presenter: (any NSFilePresenter)?
    /// Tells the presenter from others once it has gone, too.
    let key: ObjectIdentifier

    private let queue = DispatchQueue(label: "WSUFoundationCompat.PresentedItemWatcher")
    private let lock = NSLock()
    // `lock` guards these two.
    /// `start` has not returned yet.
    private var isAwaited = true
    private var hasStopped = false

    // The rest belongs to `queue`.
    /// Where the item is, as the presenter says, and the same as Windows' path.
    private var url: URL?
    private var path = ""
    /// Its name as the disk keeps it.
    private var name = ""
    private var identity: ItemIdentity?
    /// The watch of its folder, and how many there were before.
    private var watch: DirectoryWatch?
    private var watchNumber = 0
    private var looksForFolder = false

    /// What was seen since the presenter was last told.
    private var isTouched = false
    private var changes: [DirectoryWatch.Change] = []
    /// It is looked at soon.
    private var isDue = false
    /// When the first and the last of the changes came.
    private var first: UInt64 = 0
    private var last: UInt64 = 0
    /// Somebody is writing it under a coordinator: it is looked at afterwards.
    private var isHeld = false
    /// It was not in its place the last time.
    private var isMissed = false

    init(_ presenter: any NSFilePresenter) {
        self.presenter = presenter
        key = ObjectIdentifier(presenter)
    }

    private var isStopped: Bool { lock.withLock { hasStopped } }

    // MARK: From when to when

    /// Starts watching the item at `url`. What happens to it after this
    /// returns is not missed. An item on another machine, and one that takes
    /// longer than a moment to be reached, is not waited for: once it is
    /// watched, the presenter is told that it has changed, since it may have.
    func start(at url: URL?) {
        let begun = DispatchSemaphore(value: 0)
        queue.async { [self] in
            if let url, Self.isRemote(Self.windowsPath(url)) {
                lock.withLock { isAwaited = false }
                begun.signal()
            }
            place(at: url)
            let isLate = lock.withLock {
                defer { isAwaited = false }
                return !isAwaited
            }
            if isLate, watch != nil { touch() }
            begun.signal()
        }
        if begun.wait(timeout: .now() + Self.reach) == .timedOut { lock.withLock { isAwaited = false } }
    }

    /// The presenter is told nothing more. It may be going away: it is not asked anything.
    func stop() {
        lock.withLock { hasStopped = true }
        queue.async { [self] in stopWatching() }
    }

    /// A coordinated write is over: what it changed is told. And a presenter
    /// can have another item, or its first, without a word; this is when one
    /// usually has.
    func coordinatedWriteEnded() {
        queue.async { [self] in
            guard !isStopped, let presenter else { return }
            let next = presenter.presentedItemURL
            if next != url {
                place(at: next)
                if isHeld { (changes, isTouched) = ([], true) }
            }
            guard isHeld else { return }
            isHeld = false
            schedule(in: 0)
        }
    }

    // MARK: Where the item is

    /// The path Windows knows the item by: what it reports is compared with
    /// this, and the presenter's URL has the app's names (NamePaths.swift).
    private static func windowsPath(_ url: URL) -> String { url.isFileURL ? _wsuWindowsPath(url._wsuPath) : "" }

    /// Whether a path leads to another machine, which may not answer.
    static func isRemote(_ path: String) -> Bool {
        if path.hasPrefix("//") || path.hasPrefix(#"\\"#) { return true }
        guard path.dropFirst().first == ":" else { return false }
        return (path.prefix(2) + "\\").withCString(encodedAs: UTF16.self) { GetDriveTypeW($0) } == UINT(DRIVE_REMOTE)
    }

    private func place(at url: URL?) {
        stopWatching()
        self.url = url
        path = url.map(Self.windowsPath) ?? ""
        name = NSString(string: path).lastPathComponent
        identity = nil
        if !path.isEmpty { watchFolder() }
    }

    /// Watches the folder the item is in, never the item: an open handle on a
    /// folder keeps every folder around it from being renamed. Below a file
    /// there is nothing to watch; an item that is not there can become either.
    private func watchFolder() {
        guard !isStopped else { return }
        if Self._unreachableForTesting?(path) == true { return lookForFolder() }
        let parent = NSString(string: path).deletingLastPathComponent
        guard !parent.isEmpty, parent != path else { return }
        let isFile = Self.find(path).map { !$0.isDirectory } ?? false
        let handle = _wsuExtendedPath(parent).withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, DWORD(FILE_LIST_DIRECTORY), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS) | DWORD(FILE_FLAG_OVERLAPPED), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return lookForFolder() }
        watchNumber += 1
        let watch = DirectoryWatch(directory: handle, watchesBelow: !isFile, filter: DirectoryWatch.everything) { [weak self, watchNumber] event in
            guard let self else { return }
            self.queue.async { if self.watchNumber == watchNumber { self.note(event) } }
        }
        self.watch = watch
        watch.start()
        name = FolderEntry.entry(ofItemAtPath: path)?.name ?? name
        identity = Self.find(path)?.identity
    }

    private func stopWatching() {
        watch?.stop(then: nil)
        watch = nil
        // What the watch has on its way is nobody's any more.
        watchNumber += 1
    }

    /// Looks now and then for a folder that is not there, until it is.
    private func lookForFolder() {
        guard !looksForFolder else { return }
        looksForFolder = true
        queue.asyncAfter(deadline: .now() + Self.returning) { [weak self] in
            guard let self else { return }
            looksForFolder = false
            guard presenter != nil, !path.isEmpty, watch == nil else { return }
            watchFolder()
            if watch != nil { touch() }
        }
    }

    // MARK: What happened

    private func note(_ event: DirectoryWatch.Event) {
        switch event {
        case .changes(let all):
            let prefix = name + "\\"
            let own = all.filter {
                $0.path.compare(name, options: .caseInsensitive) == .orderedSame
                    || $0.path.range(of: prefix, options: [.caseInsensitive, .anchored]) != nil
            }
            guard !own.isEmpty else { return }
            changes += own
            gather()
        case .tooMany:
            touch()
        case .ended:
            stopWatching()
            touch()
            lookForFolder()
        }
    }

    /// Something happened that may concern the item.
    private func touch() {
        isTouched = true
        gather()
    }

    /// Something came: the item is looked at once nothing more does.
    private func gather() {
        last = DispatchTime.now().uptimeNanoseconds
        guard !isDue else { return }
        first = last
        schedule(in: Self.quiet)
    }

    private func schedule(in time: UInt64) {
        guard !isDue else { return }
        isDue = true
        queue.asyncAfter(deadline: DispatchTime(uptimeNanoseconds: DispatchTime.now().uptimeNanoseconds + time)) { [weak self] in
            guard let self else { return }
            isDue = false
            let now = DispatchTime.now().uptimeNanoseconds, next = min(last + Self.quiet, first + Self.limit)
            if next > now { schedule(in: next - now) } else { look() }
        }
    }

    /// Tells the presenter what became of its item.
    private func look() {
        guard !isStopped, let presenter else { return }
        // Who moved it may have told the presenter.
        let said = presenter.presentedItemURL
        if said != url {
            place(at: said)
            (changes, isTouched) = ([], true)
        }
        guard let place = url, !path.isEmpty else { return }
        // As on a Mac, a coordinated write is told when it is done, not in its midst.
        guard !FileCoordination.shared.isWriting(place) else { isHeld = true; return }

        if let found = Self.find(path) {
            (identity, isMissed) = (found.identity, false)
            return tellChanges(presenter, at: place)
        }
        guard isMissed else {
            isMissed = true
            return schedule(in: Self.patience)
        }
        isMissed = false
        defer { (changes, isTouched) = ([], false) }
        guard let moved = identity.flatMap({ Self.path(of: $0, onVolumeOf: path) }) ?? renamedPath() else {
            return tell(presenter) { $0.presentedItemDidChange() }
        }
        let name = NSString(string: moved).lastPathComponent
        let folder = NSString(string: moved).deletingLastPathComponent
        // The presenter is told the names the app has, not Windows' (NamePaths.swift).
        let isBeside = FileCoordination.key(_wsuAppURL(fileSystemPath: folder, isDirectory: true)) == FileCoordination.key(place.deletingLastPathComponent())
        let next = isBeside
            ? place.deletingLastPathComponent()._wsuAppendingPathComponent(_wsuMacName(name), isDirectory: place.hasDirectoryPath)
            : _wsuAppURL(fileSystemPath: moved, isDirectory: place.hasDirectoryPath)
        self.place(at: next)
        tell(presenter) { $0.presentedItemDidMove(to: next) }
    }

    /// The item's next name in its folder, as its renaming told it: for a
    /// volume that finds no item by its number.
    private func renamedPath() -> String? {
        guard let index = changes.lastIndex(where: { $0.next != nil && !$0.path.contains("\\") }), let next = changes[index].next else { return nil }
        let path = NSString(string: self.path).deletingLastPathComponent + "/" + next
        return Self.find(path) == nil ? nil : path
    }

    // MARK: Telling

    /// Has the presenter told something on its queue, unless it is removed before.
    private func tell(_ presenter: any NSFilePresenter, _ body: @escaping @Sendable (any NSFilePresenter) -> Void) {
        presenter.presentedItemOperationQueue.addOperation { [self] in if !isStopped { body(presenter) } }
    }

    private func tellChanges(_ presenter: any NSFilePresenter, at place: URL) {
        /// What became of something below the item.
        struct Below {
            var isNew = false
            var former: String?
        }
        var below: [String: Below] = [:], order: [String] = []
        var isChanged = isTouched
        let start = name.utf16.count + 1
        for change in changes {
            guard change.path.utf16.count > start else { isChanged = isChanged || change.kind != .modified; continue }
            func name(_ path: String) -> String { String(path.utf16.dropFirst(start)) ?? path }
            let path = name(change.path)
            if below[path] == nil { order.append(path) }
            var entry = below[path] ?? Below(isNew: change.kind == .added)
            if change.kind == .added { entry.former = nil }
            below[path] = entry
            if let next = change.next, next.utf16.count > start {
                let next = name(next)
                if below[next] == nil {
                    order.append(next)
                    below[next] = entry.isNew ? Below(isNew: true) : Below(isNew: false, former: path)
                }
            }
        }
        // An item itself "modified" says no more than that an entry below
        // changed, unless none did.
        isChanged = isChanged || (order.isEmpty && !changes.isEmpty)
        (changes, isTouched) = ([], false)

        var calls: [@Sendable (any NSFilePresenter) -> Void] = []
        if isChanged { calls.append { $0.presentedItemDidChange() } }
        for path in order {
            guard let entry = below[path] else { continue }
            let attributes = _wsuExtendedPath(self.path + "/" + path).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
            let isThere = attributes != INVALID_FILE_ATTRIBUTES
            let isDirectory = isThere && attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
            func url(_ path: String) -> URL {
                place._wsuAppendingPathComponent(_wsuMacNames(inRelativePath: path), isDirectory: isDirectory)
            }
            let here = url(path)
            if let former = entry.former.map(url), isThere {
                calls.append { $0.presentedSubitem(at: former, didMoveTo: here) }
            } else if entry.isNew {
                // One that came and went meanwhile is nobody's concern.
                if isThere { calls.append { $0.presentedSubitemDidAppear(at: here) } }
            } else if isThere || !order.contains(where: { below[$0]?.former == path }) {
                calls.append { $0.presentedSubitemDidChange(at: here) }
            }
        }
        guard !calls.isEmpty else { return }
        tell(presenter) { [calls] presenter in for call in calls { call(presenter) } }
    }

    // MARK: Items by name and by number

    /// The item at a path, without following a link, and nil where there is
    /// none. One that may not be looked at is there all the same.
    private static func find(_ path: String) -> (identity: ItemIdentity?, isDirectory: Bool)? {
        let name = _wsuExtendedPath(path)
        let handle = name.withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, DWORD(FILE_READ_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS) | DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else {
            return FolderEntry.entry(ofItemAtPath: path).map { (nil, $0.isDirectory && !$0.isLink) }
        }
        defer { CloseHandle(handle) }
        var tag = FILE_ATTRIBUTE_TAG_INFO()
        let isDirectory = GetFileInformationByHandleEx(handle, FileAttributeTagInfo, &tag, DWORD(MemoryLayout<FILE_ATTRIBUTE_TAG_INFO>.size))
            && tag.FileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 && tag.FileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0
        var information = FILE_ID_INFO()
        guard GetFileInformationByHandleEx(handle, FileIdInfo, &information, DWORD(MemoryLayout<FILE_ID_INFO>.size)) else { return (nil, isDirectory) }
        let file = withUnsafeBytes(of: &information.FileId) { Array($0) }
        return (ItemIdentity(volume: information.VolumeSerialNumber, file: file), isDirectory)
    }

    /// Where an item is now, if it is still on the volume it was on.
    private static func path(of identity: ItemIdentity, onVolumeOf path: String) -> String? {
        var root = [WCHAR](repeating: 0, count: Int(MAX_PATH) + 1)
        let hasRoot = _wsuExtendedPath(path).withCString(encodedAs: UTF16.self) { GetVolumePathNameW($0, &root, DWORD(root.count)) }
        guard hasRoot else { return nil }
        let sharing = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
        let volume = CreateFileW(root, 0, sharing, nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        guard let volume, volume != INVALID_HANDLE_VALUE else { return nil }
        defer { CloseHandle(volume) }
        var descriptor = FILE_ID_DESCRIPTOR()
        descriptor.dwSize = DWORD(MemoryLayout<FILE_ID_DESCRIPTOR>.size)
        descriptor.Type = ExtendedFileIdType
        withUnsafeMutableBytes(of: &descriptor.ExtendedFileId) { $0.copyBytes(from: identity.file) }
        let handle = OpenFileById(
            volume, &descriptor, DWORD(FILE_READ_ATTRIBUTES), sharing, nil,
            DWORD(FILE_FLAG_BACKUP_SEMANTICS) | DWORD(FILE_FLAG_OPEN_REPARSE_POINT))
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        defer { CloseHandle(handle) }
        var information = FILE_ID_INFO()
        guard GetFileInformationByHandleEx(handle, FileIdInfo, &information, DWORD(MemoryLayout<FILE_ID_INFO>.size)),
              information.VolumeSerialNumber == identity.volume else { return nil }

        var name = [WCHAR](repeating: 0, count: 32_768)
        let length = Int(GetFinalPathNameByHandleW(handle, &name, DWORD(name.count), DWORD(FILE_NAME_NORMALIZED)))
        guard length > 0, length < name.count else { return nil }
        var found = String(decoding: name[..<length], as: UTF16.self)
        // NTFS keeps a removed file that is still open among its own.
        guard !found.contains(#":\$Extend\"#) else { return nil }
        if found.hasPrefix(#"\\?\UNC\"#) { found = #"\\"# + found.dropFirst(8) } else if found.hasPrefix(#"\\?\"#) { found.removeFirst(4) }
        return found.replacingOccurrences(of: "\\", with: "/")
    }
}
