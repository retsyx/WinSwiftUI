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

/// Watches what the registered presenters present. All of its state belongs
/// to `queue`.
internal final class PresentedItemWatcher: @unchecked Sendable {
    static let shared = PresentedItemWatcher()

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

    private let queue = DispatchQueue(label: "WSUFoundationCompat.PresentedItemWatcher")
    private static let isOnQueue = DispatchSpecificKey<Bool>()
    private var items: [Item] = []
    private var folders: [String: Folder] = [:]
    private var looksForFolders = false

    /// A folder that is watched, for all the items in it.
    private final class Folder: @unchecked Sendable {
        let key: String
        var watch: DirectoryWatch?
        init(key: String) { self.key = key }
    }

    /// An item and the presenter that presents it.
    private final class Item {
        weak var presenter: (any NSFilePresenter)?
        let presenterKey: ObjectIdentifier
        /// Where it is, as the presenter says, and the same as Windows' path.
        var url: URL?
        var path = ""
        /// Its name as the disk keeps it.
        var name = ""
        var identity: ItemIdentity?
        var folder: Folder?

        /// What was seen since the presenter was last told.
        var isTouched = false
        var changes: [DirectoryWatch.Change] = []
        /// It is looked at soon.
        var isDue = false
        /// When the first and the last of the changes came.
        var first: UInt64 = 0
        var last: UInt64 = 0
        /// Somebody is writing it under a coordinator: it is looked at afterwards.
        var isHeld = false
        /// It was not in its place the last time.
        var isMissed = false

        init(_ presenter: any NSFilePresenter) {
            self.presenter = presenter
            presenterKey = ObjectIdentifier(presenter)
        }
    }

    private init() {
        queue.setSpecific(key: Self.isOnQueue, value: true)
    }

    /// Also for a presenter that goes away on the queue itself, where the
    /// last hold on it may be.
    private func wait(for body: () -> Void) {
        if DispatchQueue.getSpecific(key: Self.isOnQueue) == true { body() } else { queue.sync(execute: body) }
    }

    // MARK: Which presenters

    /// What happens to the presenter's item after this returns is not missed.
    func add(_ presenter: any NSFilePresenter) {
        let url = presenter.presentedItemURL
        wait {
            items.removeAll { $0.presenter == nil || $0.presenterKey == ObjectIdentifier(presenter) }
            let item = Item(presenter)
            items.append(item)
            place(item, at: url)
            releaseFolders()
        }
    }

    /// The presenter may be going away: it is not asked anything.
    func remove(_ presenter: any NSFilePresenter) {
        let key = ObjectIdentifier(presenter)
        wait {
            items.removeAll { $0.presenter == nil || $0.presenterKey == key }
            releaseFolders()
        }
    }

    /// A coordinated write is over: what it changed is told. And a presenter
    /// can have another item, or its first, without a word; this is when one
    /// usually has.
    func coordinatedWriteEnded() {
        queue.async { [self] in
            for item in items {
                if item.presenter?.presentedItemURL != item.url {
                    place(item, at: item.presenter?.presentedItemURL)
                    if item.isHeld { (item.changes, item.isTouched) = ([], true) }
                }
                guard item.isHeld else { continue }
                item.isHeld = false
                schedule(item, in: 0)
            }
            releaseFolders()
        }
    }

    // MARK: Where an item is

    private func place(_ item: Item, at url: URL?) {
        item.url = url
        item.path = url.map { $0.isFileURL ? _wsuWindowsPath($0.path) : "" } ?? ""
        if Self._unreachableForTesting?(item.path) == true { item.folder = nil; item.identity = nil; return }
        item.name = FolderEntry.entry(ofItemAtPath: item.path)?.name ?? NSString(string: item.path).lastPathComponent
        item.folder = nil
        guard !item.path.isEmpty else { item.identity = nil; return }
        watchFolder(of: item)
        item.identity = Self.find(item.path)?.identity
    }

    /// Watches the folder the item is in, never the item: an open handle on a
    /// folder keeps every folder around it from being renamed. Below a file
    /// there is nothing to watch; an item that is not there can become either.
    private func watchFolder(of item: Item) {
        let parent = NSString(string: item.path).deletingLastPathComponent
        guard !parent.isEmpty, parent != item.path else { return }
        let isFile = Self.find(item.path).map { !$0.isDirectory } ?? false
        let key = FileCoordination.key(URL(fileURLWithPath: parent, isDirectory: true)) + (isFile ? "" : "/**")
        if let folder = folders[key] { item.folder = folder; return }

        let handle = _wsuExtendedPath(parent).withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, DWORD(FILE_LIST_DIRECTORY), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS) | DWORD(FILE_FLAG_OVERLAPPED), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return lookForFolders() }
        let folder = Folder(key: key)
        let watch = DirectoryWatch(directory: handle, watchesBelow: !isFile, filter: DirectoryWatch.everything) { [weak self, weak folder] event in
            guard let self, let folder else { return }
            self.queue.async { self.note(event, in: folder) }
        }
        folder.watch = watch
        folders[key] = folder
        item.folder = folder
        watch.start()
    }

    private func releaseFolders() {
        let used = Set(items.compactMap { $0.folder.map(ObjectIdentifier.init) })
        for folder in folders.values where !used.contains(ObjectIdentifier(folder)) {
            folders[folder.key] = nil
            folder.watch?.stop(then: nil)
        }
    }

    /// Looks now and then for the folders of items that have none, until each has one.
    private func lookForFolders() {
        guard !looksForFolders else { return }
        looksForFolders = true
        queue.asyncAfter(deadline: .now() + Self.returning) { [self] in
            looksForFolders = false
            for item in items where item.presenter != nil && !item.path.isEmpty && item.folder == nil {
                watchFolder(of: item)
                if item.folder != nil { touch(item) }
            }
            if items.contains(where: { $0.presenter != nil && !$0.path.isEmpty && $0.folder == nil }) { lookForFolders() }
        }
    }

    // MARK: What happened

    private func note(_ event: DirectoryWatch.Event, in folder: Folder) {
        let isOver = if case .ended = event { true } else { false }
        if isOver, folders[folder.key] === folder {
            folders[folder.key] = nil
            folder.watch?.stop(then: nil)
        }
        for item in items where item.folder === folder {
            switch event {
            case .changes(let changes):
                let prefix = item.name + "\\"
                let own = changes.filter {
                    $0.path.compare(item.name, options: .caseInsensitive) == .orderedSame
                        || $0.path.range(of: prefix, options: [.caseInsensitive, .anchored]) != nil
                }
                guard !own.isEmpty else { continue }
                item.changes += own
                gather(item)
            case .tooMany:
                touch(item)
            case .ended:
                item.folder = nil
                touch(item)
                lookForFolders()
            }
        }
    }

    /// Something happened that may concern the item.
    private func touch(_ item: Item) {
        item.isTouched = true
        gather(item)
    }

    /// Something came: the item is looked at once nothing more does.
    private func gather(_ item: Item) {
        item.last = DispatchTime.now().uptimeNanoseconds
        guard !item.isDue else { return }
        item.first = item.last
        schedule(item, in: Self.quiet)
    }

    private func schedule(_ item: Item, in time: UInt64) {
        guard !item.isDue else { return }
        item.isDue = true
        queue.asyncAfter(deadline: DispatchTime(uptimeNanoseconds: DispatchTime.now().uptimeNanoseconds + time)) { [weak self, weak item] in
            guard let self, let item else { return }
            item.isDue = false
            let now = DispatchTime.now().uptimeNanoseconds, next = min(item.last + Self.quiet, item.first + Self.limit)
            if next > now { self.schedule(item, in: next - now) } else { self.look(at: item) }
        }
    }

    /// Tells an item's presenter what became of it.
    private func look(at item: Item) {
        guard let presenter = item.presenter, items.contains(where: { $0 === item }) else { return }
        // Who moved it may have told the presenter.
        let url = presenter.presentedItemURL
        if url != item.url {
            place(item, at: url)
            releaseFolders()
            (item.changes, item.isTouched) = ([], true)
        }
        guard let place = item.url, !item.path.isEmpty else { return }
        // As on a Mac, a coordinated write is told when it is done, not in its midst.
        guard !FileCoordination.shared.isWriting(place) else { item.isHeld = true; return }

        if let found = Self.find(item.path) {
            (item.identity, item.isMissed) = (found.identity, false)
            tell(presenter, of: item, at: place)
            return
        }
        guard item.isMissed else {
            item.isMissed = true
            return schedule(item, in: Self.patience)
        }
        item.isMissed = false
        defer { (item.changes, item.isTouched) = ([], false) }
        guard let moved = item.identity.flatMap({ Self.path(of: $0, onVolumeOf: item.path) }) ?? renamedPath(of: item) else {
            presenter.presentedItemOperationQueue.addOperation { presenter.presentedItemDidChange() }
            return
        }
        let name = NSString(string: moved).lastPathComponent
        let folder = NSString(string: moved).deletingLastPathComponent
        let isBeside = FileCoordination.key(URL(fileURLWithPath: folder, isDirectory: true)) == FileCoordination.key(place.deletingLastPathComponent())
        let next = isBeside
            ? place.deletingLastPathComponent().appendingPathComponent(name, isDirectory: place.hasDirectoryPath)
            : URL(fileURLWithPath: moved, isDirectory: place.hasDirectoryPath)
        self.place(item, at: next)
        releaseFolders()
        presenter.presentedItemOperationQueue.addOperation { presenter.presentedItemDidMove(to: next) }
    }

    /// The item's next name in its folder, as its renaming told it: for a
    /// volume that finds no item by its number.
    private func renamedPath(of item: Item) -> String? {
        guard let index = item.changes.lastIndex(where: { $0.next != nil && !$0.path.contains("\\") }), let next = item.changes[index].next else { return nil }
        let path = NSString(string: item.path).deletingLastPathComponent + "/" + next
        return Self.find(path) == nil ? nil : path
    }

    // MARK: Telling

    private func tell(_ presenter: any NSFilePresenter, of item: Item, at place: URL) {
        /// What became of something below the item.
        struct Below {
            var isNew = false
            var former: String?
        }
        var below: [String: Below] = [:], order: [String] = []
        var isChanged = item.isTouched
        let start = item.name.utf16.count + 1
        for change in item.changes {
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
        isChanged = isChanged || (order.isEmpty && !item.changes.isEmpty)
        (item.changes, item.isTouched) = ([], false)

        var calls: [@Sendable (any NSFilePresenter) -> Void] = []
        if isChanged { calls.append { $0.presentedItemDidChange() } }
        for path in order {
            guard let entry = below[path] else { continue }
            let attributes = _wsuExtendedPath(item.path + "/" + path).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
            let isThere = attributes != INVALID_FILE_ATTRIBUTES
            let isDirectory = isThere && attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
            func url(_ path: String) -> URL {
                place.appendingPathComponent(path.replacingOccurrences(of: "\\", with: "/"), isDirectory: isDirectory)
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
        presenter.presentedItemOperationQueue.addOperation { [calls] in for call in calls { call(presenter) } }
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
