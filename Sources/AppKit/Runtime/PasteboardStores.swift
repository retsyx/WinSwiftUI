import FoundationCompat
import WSUPlatform

// Where a pasteboard's contents are kept. A pasteboard is not a main-actor
// type, so a store can be used from any thread: the memory store locks, and
// the stores over the platform go to the main thread.
//
// A pasteboard holds items, each with its own types, as in AppKit. The
// platform's clipboard and its drags hold one flat list of types instead
// (`_NSFlatPasteboard`). So every pasteboard keeps the items this process
// wrote to it here, and the platform is given their flat form, which is
// what another application can use. For as long as the platform shows that
// nobody else has written since (the clipboard's change count; for a drag,
// the drag being the one this application started), the items kept here are
// what the application reads back. What another application wrote is read
// from the platform's flat list, as the items it stands for.

/// One item on a pasteboard as a store keeps it: its types in the order
/// they were written or declared, each with its data, or none for a type
/// declared and not yet written.
struct _NSPasteboardItemContents {
    var entries: [(type: String, data: Data?)] = []

    var types: [String] { entries.map(\.type) }

    func contains(_ type: String) -> Bool { entries.contains { $0.type == type } }

    func data(forType type: String) -> Data? {
        guard let entry = entries.first(where: { $0.type == type }) else { return nil }
        return entry.data
    }

    mutating func declare(_ type: String) {
        if !contains(type) { entries.append((type, nil)) }
    }

    mutating func set(_ data: Data, forType type: String) {
        if let index = entries.firstIndex(where: { $0.type == type }) {
            entries[index].data = data
        } else {
            entries.append((type, data))
        }
    }
}

extension Array where Element == _NSPasteboardItemContents {
    /// Every type of every item, once, the first item's first.
    var _allTypes: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in self {
            for type in item.types where seen.insert(type).inserted { result.append(type) }
        }
        return result
    }

    /// The data of a type from the first item that has the type, as
    /// `NSPasteboard.data(forType:)` reads it.
    func _data(forType type: String) -> Data? {
        first { $0.contains(type) }?.data(forType: type)
    }

    /// Lists types on the first item, made if there is none.
    mutating func _declareOnFirst(_ types: [String]) {
        if isEmpty { append(_NSPasteboardItemContents()) }
        for type in types { self[0].declare(type) }
    }

    /// Sets a type's data on the first item, made if there is none.
    mutating func _setOnFirst(_ data: Data, forType type: String) {
        if isEmpty { append(_NSPasteboardItemContents()) }
        self[0].set(data, forType: type)
    }
}

/// The platform's form of a pasteboard: one representation per type.
enum _NSFlatPasteboard {
    static let fileURL = NSPasteboard.PasteboardType.fileURL.rawValue
    static let url = NSPasteboard.PasteboardType.URL.rawValue

    /// What the platform is given for a list of items: each type once, in
    /// the order first written; the file URLs, and the URLs, of all the
    /// items as one list with a URL per line, which is how the platform
    /// holds several files; of any other type, the first item's data.
    /// Declared types with no data are left out.
    static func flatten(_ items: [_NSPasteboardItemContents]) -> [DataItem] {
        var result: [DataItem] = []
        for item in items {
            for case let (type, written?) in item.entries {
                // A file's URL goes to other programs with its names as Windows takes them.
                let data = type == fileURL ? fileSystemURL(written) : written
                if let index = result.firstIndex(where: { $0.type == type }) {
                    guard type == fileURL || type == url else { continue }
                    result[index].data = result[index].data + Data("\n".utf8) + data
                } else {
                    result.append(DataItem(type: type, data: data))
                }
            }
        }
        return result
    }

    /// The items a flat list stands for: one per file URL, or one when
    /// there are none, with every other type on the first.
    static func items(types: [String], data: (String) -> Data?) -> [_NSPasteboardItemContents] {
        guard !types.isEmpty else { return [] }
        let urls = fileURLLines(data(fileURL))
        var items: [_NSPasteboardItemContents] = []
        for index in 0..<Swift.max(1, urls.count) {
            var item = _NSPasteboardItemContents()
            if index < urls.count { item.set(urls[index], forType: fileURL) }
            if index == 0 {
                for type in types where type != fileURL {
                    if let value = data(type) { item.set(value, forType: type) } else { item.declare(type) }
                }
            }
            items.append(item)
        }
        return items
    }

    /// The data of a type as the first of `items(types:data:)` that has it
    /// holds it: for file URLs, the first one.
    static func data(forType type: String, data: (String) -> Data?) -> Data? {
        guard let value = data(type) else { return nil }
        guard type == fileURL else { return value }
        return fileURLLines(value).first
    }

    /// A flat list of file URLs, one per line, as data per URL, each with
    /// the names the app has: they come from another program, or from this
    /// one by way of the platform.
    private static func fileURLLines(_ data: Data?) -> [Data] {
        guard let data, let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).filter { !$0.isEmpty }.map { line in
            guard _wsuHoldsWrittenNames(line.removingPercentEncoding ?? String(line)), let url = URL(string: String(line)), url.isFileURL else {
                return Data(line.utf8)
            }
            return Data(_wsuAppURL(url).absoluteString.utf8)
        }
    }

    /// A file URL's text with its names as Windows takes them (`a:b` is
    /// `a꞉b`), and any other text as it is.
    private static func fileSystemURL(_ data: Data) -> Data {
        guard let text = String(data: data, encoding: .utf8), let url = URL(string: text), url.isFileURL else { return data }
        let named = _wsuFileSystemURL(url)
        return named == url ? data : Data(named.absoluteString.utf8)
    }
}

/// The contents of one pasteboard.
protocol _NSPasteboardStore: AnyObject {
    var changeCount: Int { get }
    /// The types present, declared or written, the first item's first.
    var types: [String] { get }
    /// The data of a type from the first item that has it.
    func data(forType type: String) -> Data?
    /// The items, first to last.
    var items: [_NSPasteboardItemContents] { get }
    /// Removes everything.
    func clear()
    /// Lists types on the first item as present before their data is written.
    func declare(_ types: [String])
    /// Sets a type's data on the first item.
    func set(_ data: Data, forType type: String)
    /// Adds items after those on the pasteboard.
    func append(_ items: [_NSPasteboardItemContents])
}

/// A pasteboard that lives in this process: one made with a unique name or
/// any name but the general pasteboard's.
final class _NSMemoryPasteboardStore: _NSPasteboardStore, @unchecked Sendable {
    private let lock = NSLock()
    private var contents: [_NSPasteboardItemContents] = []
    private var changes = 0

    var changeCount: Int { lock.withLock { changes } }
    var items: [_NSPasteboardItemContents] { lock.withLock { contents } }
    var types: [String] { items._allTypes }

    func data(forType type: String) -> Data? { items._data(forType: type) }

    func clear() {
        lock.withLock {
            contents = []
            changes += 1
        }
    }

    func declare(_ types: [String]) {
        lock.withLock {
            contents._declareOnFirst(types)
            changes += 1
        }
    }

    func set(_ data: Data, forType type: String) {
        lock.withLock { contents._setOnFirst(data, forType: type) }
    }

    func append(_ items: [_NSPasteboardItemContents]) {
        lock.withLock { contents += items }
    }

    // MARK: Named pasteboards

    private static let registryLock = NSLock()
    private nonisolated(unsafe) static var registry: [NSPasteboard.Name: _NSMemoryPasteboardStore] = [:]

    /// The store of the pasteboard with a name, made if there is none.
    static func named(_ name: NSPasteboard.Name) -> _NSMemoryPasteboardStore {
        registryLock.withLock {
            if let existing = registry[name] { return existing }
            let store = _NSMemoryPasteboardStore()
            registry[name] = store
            return store
        }
    }

    static func forget(_ name: NSPasteboard.Name) {
        registryLock.withLock { registry[name] = nil }
    }
}

/// The general pasteboard: the platform's clipboard.
///
/// The clipboard is replaced as a whole, where a pasteboard is cleared and
/// then written to item by item and type by type. So the items written since
/// the last clear are kept here, and the clipboard is given their flat form
/// again at each write. While the clipboard's change count is the one it had
/// after this store's last write, nobody else has written since, and the
/// items kept here are what is read; once another application has written,
/// the clipboard is read.
final class _NSClipboardStore: _NSPasteboardStore, @unchecked Sendable {
    private let lock = NSLock()
    private var written: [_NSPasteboardItemContents] = []
    /// The clipboard's change count after this store's last write. When the
    /// clipboard has moved on, what was written here is no longer on it.
    private var ownedChangeCount: UInt64?

    /// The items written here, while the clipboard still holds them. On
    /// the main thread.
    @MainActor private func ownItems() -> [_NSPasteboardItemContents]? {
        let count = Platform.current.clipboard.changeCount
        return lock.withLock { ownedChangeCount == count ? written : nil }
    }

    var changeCount: Int {
        _onMain { Int(truncatingIfNeeded: Platform.current.clipboard.changeCount) }
    }

    var types: [String] {
        _onMain { ownItems()?._allTypes ?? Platform.current.clipboard.types }
    }

    func data(forType type: String) -> Data? {
        _onMain {
            if let own = ownItems() { return own._data(forType: type) }
            let clipboard = Platform.current.clipboard
            return _NSFlatPasteboard.data(forType: type) { clipboard.data(forType: $0) }
        }
    }

    var items: [_NSPasteboardItemContents] {
        _onMain {
            if let own = ownItems() { return own }
            let clipboard = Platform.current.clipboard
            return _NSFlatPasteboard.items(types: clipboard.types) { clipboard.data(forType: $0) }
        }
    }

    func clear() {
        lock.withLock { written = [] }
        push()
    }

    /// Declared types are kept here only: the clipboard gets a type when its
    /// data is written.
    func declare(_ types: [String]) {
        _onMain {
            if ownItems() == nil { clear() }
            lock.withLock { written._declareOnFirst(types) }
        }
    }

    func set(_ data: Data, forType type: String) {
        _onMain {
            startAfreshIfReplaced()
            lock.withLock { written._setOnFirst(data, forType: type) }
            push()
        }
    }

    func append(_ items: [_NSPasteboardItemContents]) {
        _onMain {
            startAfreshIfReplaced()
            lock.withLock { written += items }
            push()
        }
    }

    /// Writing to a clipboard someone else has since filled starts afresh.
    @MainActor private func startAfreshIfReplaced() {
        if ownItems() == nil { lock.withLock { written = [] } }
    }

    private func push() {
        _onMain {
            let clipboard = Platform.current.clipboard
            clipboard.set(_NSFlatPasteboard.flatten(lock.withLock { written }))
            let count = clipboard.changeCount
            lock.withLock { ownedChangeCount = count }
        }
    }
}

/// The pasteboard of a drag over one of the application's windows. For a
/// drag this application started, the items its source wrote (see
/// `NSView.beginDraggingSession`); for any other, what the platform's drag
/// session offers, read from the session when asked for and kept, because
/// some sources give it only while the drop is handled. It cannot be
/// written to.
final class _NSDragSessionStore: _NSPasteboardStore, @unchecked Sendable {
    private let session: any PlatformDragSession
    private let ownItems: [_NSPasteboardItemContents]?
    private let lock = NSLock()
    private var cache: [String: Data] = [:]

    init(session: any PlatformDragSession, ownItems: [_NSPasteboardItemContents]?) {
        self.session = session
        self.ownItems = ownItems
    }

    var changeCount: Int { 0 }

    var types: [String] {
        if let ownItems { return ownItems._allTypes }
        let session = self.session
        return _onMain { session.types }
    }

    func data(forType type: String) -> Data? {
        if let ownItems { return ownItems._data(forType: type) }
        return _NSFlatPasteboard.data(forType: type, data: sessionData)
    }

    var items: [_NSPasteboardItemContents] {
        ownItems ?? _NSFlatPasteboard.items(types: types, data: sessionData)
    }

    /// The session's data of a type, as the platform holds it.
    private func sessionData(_ type: String) -> Data? {
        if let cached = lock.withLock({ cache[type] }) { return cached }
        let session = self.session
        guard let data = _onMain({ session.data(forType: type) }) else { return nil }
        lock.withLock { cache[type] = data }
        return data
    }

    // A destination cannot change what the source is dragging.
    func clear() {}
    func declare(_ types: [String]) {}
    func set(_ data: Data, forType type: String) {}
    func append(_ items: [_NSPasteboardItemContents]) {}
}
