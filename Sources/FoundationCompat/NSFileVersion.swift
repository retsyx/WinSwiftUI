import WinSDK

// Versions of files.
//
// On macOS the system keeps earlier versions of a document for the apps that
// ask it to, and iCloud adds a version when two computers changed a document
// at the same time. There is no iCloud here, so no version is ever in
// conflict. The versions an app adds itself are kept, in the user's folder
// for such things (`confstr` with `_CS_DARWIN_USER_DIR`):
//
//     <folder>\FileVersions\<digest of the item's path>\<identifier>\Version.plist
//     <folder>\FileVersions\<digest of the item's path>\<identifier>\Contents\<name>
//
// They are an item's by its path: an item that is moved leaves them behind.

/// How the layer's tests stop a version's being added between its steps.
internal enum VersionSeam {
    @TaskLocal static var betweenSteps: (@Sendable () throws -> Void)?
    /// Undoes nothing, as the end of the program would.
    struct Ended: Error {}
}

/// A version of a file or a file package at a moment in its life.
open class NSFileVersion: NSObject, @unchecked Sendable {
    /// How a version is added.
    public struct AddingOptions: OptionSet, Sendable {
        public let rawValue: UInt

        public init(rawValue: UInt) {
            self.rawValue = rawValue
        }

        /// The contents are moved, not copied.
        public static let byMoving = AddingOptions(rawValue: 1 << 0)
    }

    /// How a version takes the place of the item.
    public struct ReplacingOptions: OptionSet, Sendable {
        public let rawValue: UInt

        public init(rawValue: UInt) {
            self.rawValue = rawValue
        }

        /// The version's contents are moved, not copied, which removes it.
        public static let byMoving = ReplacingOptions(rawValue: 1 << 0)
    }

    private let item: URL
    /// The version's folder, or nil for the item as it is now.
    private let folder: URL?
    private let identifier: String

    /// Where the version's contents are.
    public let url: URL
    /// The name the item had.
    open var localizedName: String? { url.lastPathComponent }
    /// The computer the version was saved on.
    open var localizedNameOfSavingComputer: String? { computer }
    private let computer: String?
    /// When the version's contents were last changed.
    open var modificationDate: Date? { date }
    private let date: Date?
    /// Names the version among those of its item, now and later.
    open var persistentIdentifier: any NSCoding { identifier as NSString }

    /// Whether the version was made when two computers changed the item at
    /// the same time, which only iCloud finds.
    open var isConflict: Bool { false }
    /// Whether nobody has to settle the version. Every version is but a
    /// conflict nobody has seen to.
    open var isResolved: Bool {
        get { true }
        set {}
    }
    /// Whether the version's contents are on this computer.
    open var hasLocalContents: Bool { true }
    open var hasThumbnail: Bool { false }

    private init(item: URL, folder: URL?, identifier: String, url: URL, computer: String?, date: Date?) {
        self.item = item
        self.folder = folder
        self.identifier = identifier
        self.url = url
        self.computer = computer
        self.date = date
    }

    open override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NSFileVersion else { return false }
        return other.identifier == identifier && FileCoordination.key(other.item) == FileCoordination.key(item)
    }

    open override var hash: Int { identifier.hashValue }

    // MARK: Finding versions

    /// The item as it is now, or nil if there is none.
    open class func currentVersionOfItem(at url: URL) -> NSFileVersion? {
        let url = _wsuFileSystemURL(url)
        guard let attributes = try? FileManager.default._wsuAttributesOfItem(atPath: url.path) else { return nil }
        return NSFileVersion(
            item: url, folder: nil, identifier: "current", url: url, computer: Store.computer, date: attributes[.modificationDate] as? Date)
    }

    /// The versions kept of an item, the newest first, or nil if there is no
    /// such item.
    open class func otherVersionsOfItem(at url: URL) -> [NSFileVersion]? {
        let url = _wsuFileSystemURL(url)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return Store.versions(of: url)
    }

    /// The versions of an item that are in conflict with it and that nobody
    /// has settled, or nil if there is no such item.
    open class func unresolvedConflictVersionsOfItem(at url: URL) -> [NSFileVersion]? {
        otherVersionsOfItem(at: url)?.filter { $0.isConflict && !$0.isResolved }
    }

    /// The version of an item with an identifier.
    open class func version(ofItemAt url: URL, forPersistentIdentifier persistentIdentifier: Any) -> NSFileVersion? {
        guard let identifier = persistentIdentifier as? NSString else { return nil }
        let versions = [currentVersionOfItem(at: url)].compactMap { $0 } + (otherVersionsOfItem(at: url) ?? [])
        return versions.first { $0.identifier == identifier as String }
    }

    // MARK: Changing versions

    /// Keeps the contents of a file as a version of an item.
    open class func addOfItem(
        at url: URL, withContentsOf contentsURL: URL, options: AddingOptions = []
    ) throws -> NSFileVersion {
        let url = _wsuFileSystemURL(url)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSURLErrorKey: url])
        }
        let version = try Store.add(contentsURL, to: url, moving: options.contains(.byMoving))
        FileCoordination.shared.tellPresenters(of: url) { $0.presentedItemDidGain(version) }
        return version
    }

    /// A folder to write a new version of an item in before it is added.
    open class func temporaryDirectoryURLForNewVersionOfItem(at url: URL) -> URL {
        let folder = FileManager.default._wsuTemporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default._wsuCreateDirectory(at: folder, withIntermediateDirectories: true, attributes: nil)
        return folder
    }

    /// Removes every version of an item but the item itself.
    open class func removeOtherVersionsOfItem(at url: URL) throws {
        for version in Store.versions(of: _wsuFileSystemURL(url)) { try version.remove() }
    }

    /// Removes the version. The item as it is now cannot be removed so.
    open func remove() throws {
        guard let folder else { throw CocoaError(.featureUnsupported, userInfo: [NSURLErrorKey: url]) }
        try FileManager.default._wsuRemoveItem(at: folder)
        // Goes with the last version.
        _ = WSUDarwin.rmdir(folder.deletingLastPathComponent().path)
        FileCoordination.shared.tellPresenters(of: item) { [self] in $0.presentedItemDidLose(self) }
    }

    /// Puts the version's contents in the place of an item, and says where
    /// they are.
    @discardableResult
    open func replaceItem(at url: URL, options: ReplacingOptions = []) throws -> URL {
        guard folder != nil else { throw CocoaError(.featureUnsupported, userInfo: [NSURLErrorKey: url]) }
        let destination = _wsuFileSystemURL(url), manager = FileManager.default
        let copy = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)")
        do {
            try manager._wsuCopyItem(at: self.url, to: copy)
            if manager.fileExists(atPath: destination.path) {
                _ = try manager._wsuReplaceItemAt(destination, withItemAt: copy, backupItemName: nil, options: [])
            } else {
                try manager._wsuMoveItem(at: copy, to: destination)
            }
        } catch {
            try? manager._wsuRemoveItem(at: copy)
            throw error
        }
        if options.contains(.byMoving) { try remove() }
        return url
    }

    // MARK: Where they are kept

    /// Another folder for the versions, for tests.
    nonisolated(unsafe) static var _storeForTesting: URL?

    private enum Store {
        static let recordName = "Version.plist", contentsName = "Contents", copyName = "Copy"
        static let pathKey = "Path", computerKey = "Computer", dateKey = "ModificationDate", addedKey = "Added"

        /// The name of this computer as its user knows it.
        static let computer: String? = {
            var size: DWORD = 256
            return withUnsafeTemporaryAllocation(of: WCHAR.self, capacity: Int(size)) { buffer in
                GetComputerNameExW(ComputerNamePhysicalDnsHostname, buffer.baseAddress, &size)
                    ? String(decodingCString: buffer.baseAddress!, as: UTF16.self) : nil
            }
        }()

        private static var home: URL? {
            if let folder = NSFileVersion._storeForTesting { return folder }
            var path = [CChar](repeating: 0, count: Int(PATH_MAX))
            guard confstr(_CS_DARWIN_USER_DIR, &path, path.count) > 0 else { return nil }
            return URL(fileURLWithPath: String(cString: path), isDirectory: true).appendingPathComponent("FileVersions", isDirectory: true)
        }

        /// The folder of an item's versions, named by a hash (FNV-1a) of its
        /// path; each version notes the path.
        private static func folder(of item: URL) -> URL? {
            var hash: UInt64 = 0xCBF2_9CE4_8422_2325
            for byte in FileCoordination.key(item).utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3 }
            return home?.appendingPathComponent(String(hash, radix: 16), isDirectory: true)
        }

        static func versions(of item: URL) -> [NSFileVersion] {
            guard let folder = folder(of: item),
                  let names = try? FileManager.default._wsuContentsOfDirectory(atPath: folder.path) else { return [] }
            let found = names.compactMap { name -> (NSFileVersion, Date)? in
                let place = folder.appendingPathComponent(name, isDirectory: true)
                let contents = place.appendingPathComponent(contentsName, isDirectory: true)
                guard let data = try? Data(contentsOf: place.appendingPathComponent(recordName)),
                      let record = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      record[pathKey] as? String == FileCoordination.key(item), let added = record[addedKey] as? Date,
                      let file = try? FileManager.default._wsuContentsOfDirectory(atPath: contents.path).first else { return nil }
                return (NSFileVersion(
                    item: item, folder: place, identifier: name, url: contents.appendingPathComponent(file),
                    computer: record[computerKey] as? String, date: record[dateKey] as? Date), added)
            }
            return found.sorted { $0.1 > $1.1 }.map(\.0)
        }

        private static func isOneVolume(_ first: URL, _ second: URL) -> Bool {
            var one = WSUDarwin.stat(), other = WSUDarwin.stat()
            return lstat(first.path, &one) == 0 && lstat(second.path, &other) == 0 && one.st_dev == other.st_dev
        }

        static func add(_ contents: URL, to item: URL, moving: Bool) throws -> NSFileVersion {
            guard let parent = folder(of: item) else { throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: item]) }
            let manager = FileManager.default, contents = _wsuFileSystemURL(contents)
            let identifier = UUID().uuidString
            let date = try manager._wsuAttributesOfItem(atPath: contents.path)[.modificationDate] as? Date
            let place = parent.appendingPathComponent(identifier, isDirectory: true)
            let inside = place.appendingPathComponent(contentsName, isDirectory: true)
            let url = inside.appendingPathComponent(item.lastPathComponent)
            // The contents come last and by one rename, which makes the
            // version: until then there is none, and they are where they were.
            do {
                try manager._wsuCreateDirectory(at: inside, withIntermediateDirectories: true, attributes: nil)
                try VersionSeam.betweenSteps?()
                var record: [String: Any] = [pathKey: FileCoordination.key(item), addedKey: Date()]
                record[computerKey] = computer
                record[dateKey] = date
                try PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0)
                    .write(to: place.appendingPathComponent(recordName))
                try VersionSeam.betweenSteps?()
                if moving, isOneVolume(contents, place) {
                    try manager._wsuMoveItem(at: contents, to: url)
                } else {
                    let copy = place.appendingPathComponent(copyName)
                    try manager._wsuCopyItem(at: contents, to: copy)
                    try VersionSeam.betweenSteps?()
                    try manager._wsuMoveItem(at: copy, to: url)
                    // The version is there: what cannot be removed stays as well.
                    if moving { try? manager._wsuRemoveItem(at: contents) }
                }
            } catch {
                if error is VersionSeam.Ended { throw error }
                try? manager._wsuRemoveItem(at: place)
                throw error
            }
            return NSFileVersion(item: item, folder: place, identifier: identifier, url: url, computer: computer, date: date)
        }
    }
}
