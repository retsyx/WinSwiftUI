import WSUPlatform

// Where a pasteboard's contents are kept. A pasteboard is not a main-actor
// type, so a store can be used from any thread: the memory store locks, and
// the stores over the platform go to the main thread.

/// The contents of one pasteboard: data by type, in the order written.
protocol _NSPasteboardStore: AnyObject {
    var changeCount: Int { get }
    /// The types present, declared or written, in order.
    var types: [String] { get }
    func data(forType type: String) -> Data?
    /// Removes everything.
    func clear()
    /// Lists a type as present before its data is written.
    func declare(_ type: String)
    func set(_ data: Data, forType type: String)
}

/// A pasteboard that lives in this process: one made with a unique name or
/// any name but the general pasteboard's.
final class _NSMemoryPasteboardStore: _NSPasteboardStore, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(type: String, data: Data?)] = []
    private var changes = 0

    var changeCount: Int { lock.withLock { changes } }
    var types: [String] { lock.withLock { entries.map(\.type) } }

    func data(forType type: String) -> Data? {
        lock.withLock { entries.first { $0.type == type }?.data }
    }

    func clear() {
        lock.withLock {
            entries = []
            changes += 1
        }
    }

    func declare(_ type: String) {
        lock.withLock {
            if !entries.contains(where: { $0.type == type }) { entries.append((type, nil)) }
            changes += 1
        }
    }

    func set(_ data: Data, forType type: String) {
        lock.withLock {
            if let index = entries.firstIndex(where: { $0.type == type }) {
                entries[index].data = data
            } else {
                entries.append((type, data))
            }
        }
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
/// then written to type by type. So what was written since the last clear is
/// kept here and the clipboard is given all of it again at each write.
/// Reading always asks the clipboard, which another application may have
/// changed.
final class _NSClipboardStore: _NSPasteboardStore, @unchecked Sendable {
    private let lock = NSLock()
    private var written: [DataItem] = []
    private var declared: [String] = []
    /// The clipboard's change count after this store's last write. When the
    /// clipboard has moved on, what was written here is no longer on it.
    private var ownedChangeCount: UInt64?

    private func owns(_ clipboardChangeCount: UInt64) -> Bool {
        lock.withLock { ownedChangeCount == clipboardChangeCount }
    }

    var changeCount: Int {
        _onMain { Int(truncatingIfNeeded: Platform.current.clipboard.changeCount) }
    }

    var types: [String] {
        _onMain {
            let clipboard = Platform.current.clipboard
            var types = clipboard.types
            // Types declared here and not yet written are present too.
            if owns(clipboard.changeCount) {
                for type in lock.withLock({ declared }) where !types.contains(type) { types.append(type) }
            }
            return types
        }
    }

    func data(forType type: String) -> Data? {
        _onMain { Platform.current.clipboard.data(forType: type) }
    }

    func clear() {
        lock.withLock {
            written = []
            declared = []
        }
        push()
    }

    func declare(_ type: String) {
        _onMain {
            let clipboard = Platform.current.clipboard
            if !owns(clipboard.changeCount) { clear() }
            lock.withLock { if !declared.contains(type) { declared.append(type) } }
        }
    }

    func set(_ data: Data, forType type: String) {
        _onMain {
            // Writing to a clipboard someone else has since filled starts afresh.
            if !owns(Platform.current.clipboard.changeCount) {
                lock.withLock {
                    written = []
                    declared = []
                }
            }
            lock.withLock {
                if let index = written.firstIndex(where: { $0.type == type }) {
                    written[index].data = data
                } else {
                    written.append(DataItem(type: type, data: data))
                }
            }
            push()
        }
    }

    private func push() {
        _onMain {
            let clipboard = Platform.current.clipboard
            clipboard.set(lock.withLock { written })
            let count = clipboard.changeCount
            lock.withLock { ownedChangeCount = count }
        }
    }
}

/// The pasteboard of a drag over one of the application's windows: what the
/// platform's drag session offers. Data is read from the session when asked
/// for and kept, because some sources give it only while the drop is handled.
/// It cannot be written to.
final class _NSDragSessionStore: _NSPasteboardStore, @unchecked Sendable {
    private let session: any PlatformDragSession
    private let lock = NSLock()
    private var cache: [String: Data] = [:]

    init(session: any PlatformDragSession) {
        self.session = session
    }

    var changeCount: Int { 0 }

    var types: [String] {
        let session = self.session
        return _onMain { session.types }
    }

    func data(forType type: String) -> Data? {
        if let cached = lock.withLock({ cache[type] }) { return cached }
        let session = self.session
        guard let data = _onMain({ session.data(forType: type) }) else { return nil }
        lock.withLock { cache[type] = data }
        return data
    }

    // A destination cannot change what the source is dragging.
    func clear() {}
    func declare(_ type: String) {}
    func set(_ data: Data, forType type: String) {}
}
