// What a file is, as a Mac says it: Docs/mac-file-semantics.md, "What a file is".
//
// Mac code asks `URL.resourceValues(forKeys:)` what an item is before it
// trusts it: its content type, whether it is a package or an application,
// whether it may be executed, whether it was received from elsewhere.
// Windows Foundation has no content type, says no file is executable and no
// folder an application, calls every folder with a dot in its name a package,
// and neither keeps nor reads quarantine properties. Those answers are made
// here, from the item itself:
//
// - `contentTypeKey`, `URLResourceValues.contentType`: the type of the item's
//   kind and filename extension (`contentType(ofItemAt:)` below).
// - `isExecutableKey`: whether the user may execute the file or search the
//   directory, by the mode `lstat` reports (Docs/darwin-descriptors.md).
// - `isPackageKey`, `isApplicationKey`: a directory whose extension names a
//   package type, or an application's.
// - `nameKey`: the item's name as the disk keeps it. Foundation gives the
//   spelling in the URL, which on a volume that ignores case can be another.
// - `quarantinePropertiesKey`: Quarantine.swift.
// - the volume's name, identity and place, and whether it is local:
//   VolumeFacts.swift.
// - `isUbiquitousItemKey`, `ubiquitousItemDownloadingStatusKey`: Ubiquity.swift.
//
// Foundation's `URLResourceValues` cannot be made with values of one's own,
// and the two of these it declares have no setter. The one place it lets a
// caller put anything is the dictionary of its quarantine properties, which
// Windows Foundation itself never fills. So the answers travel there, under
// a key no quarantine dictionary has, and the standard overlay pins the
// members that read them (`isExecutable`, `isApplication`,
// `quarantineProperties`, `volumeName` and so on, `allValues`) to the `_wsu` members below, which
// know. Code that reads Foundation's own members sees Foundation's answers,
// and the carrier in `quarantineProperties`.

import WSUUniformTypeIdentifiers

extension URLResourceKey {
    /// The item's content type, a `UTType`. Apple's Foundation declares the
    /// key; Windows Foundation does not.
    public static let contentTypeKey = URLResourceKey(rawValue: "NSURLContentTypeKey")
}

/// The answers `resourceValues(forKeys:)` gives itself.
struct _WSUFileFacts {
    /// The key they travel under in Foundation's quarantine dictionary: a
    /// private-use character first, which no key of Launch Services' has.
    static let carrier = "\u{F8FF}WSUFileFacts"

    var contentType: UTType?
    var isExecutable: Bool?
    var isApplication: Bool?
    /// The quarantine properties, when they were asked for or set: nil
    /// inside for none (read) or for their removal (set).
    var quarantine: [String: Any]??
    var volume: _WSUVolumeFacts?
    /// Which facts of the volume were asked for.
    var volumeKeys: Set<URLResourceKey> = []
    var isUbiquitous: Bool?

    /// The keys answered here and not by Foundation.
    static let keys = _WSUVolumeFacts.keys.union([
        .contentTypeKey, .isExecutableKey, .isApplicationKey, .isPackageKey, .quarantinePropertiesKey, .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey, .nameKey,
    ])
}

extension URLResourceValues {
    /// The answers this module gave, if these values came from
    /// `_wsuResourceValues(forKeys:)` or were set through the members below.
    var _wsuFacts: _WSUFileFacts? {
        get { quarantineProperties?[_WSUFileFacts.carrier] as? _WSUFileFacts }
        set { quarantineProperties = newValue.map { [_WSUFileFacts.carrier: $0] } }
    }

    /// The item's content type, when `contentTypeKey` was asked for. Apple's
    /// UniformTypeIdentifiers declares this member.
    public var contentType: UTType? { _wsuFacts?.contentType }

    /// `isExecutable` as a Mac answers it.
    ///
    /// Not Apple API. The standard overlay pins `isExecutable` to this.
    public var _wsuIsExecutable: Bool? {
        if let facts = _wsuFacts { return facts.isExecutable }
        return isExecutable
    }

    /// `isApplication` as a Mac answers it.
    ///
    /// Not Apple API. The standard overlay pins `isApplication` to this.
    public var _wsuIsApplication: Bool? {
        if let facts = _wsuFacts { return facts.isApplication }
        return isApplication
    }

    /// `quarantineProperties`: what was read from the item, or what is to be
    /// set on one; setting nil asks for the quarantine's removal.
    ///
    /// Not Apple API. The standard overlay pins `quarantineProperties` to this.
    public var _wsuQuarantineProperties: [String: Any]? {
        get {
            if let facts = _wsuFacts { return facts.quarantine ?? nil }
            return quarantineProperties
        }
        set {
            var facts = _wsuFacts ?? _WSUFileFacts()
            facts.quarantine = .some(newValue)
            _wsuFacts = facts
        }
    }

    /// `allValues`, with this module's answers under their keys.
    ///
    /// Not Apple API. The standard overlay pins `allValues` to this.
    public var _wsuAllValues: [URLResourceKey: Any] {
        var all = allValues
        for key in [URLResourceKey.nameKey, .localizedNameKey] {
            if let name = all[key] as? String { all[key] = _wsuMacName(name) }
        }
        if let parent = all[.parentDirectoryURLKey] as? URL { all[.parentDirectoryURLKey] = _wsuAppURL(parent) }
        guard let facts = _wsuFacts else { return all }
        all[.quarantinePropertiesKey] = facts.quarantine ?? nil
        all[.contentTypeKey] = facts.contentType
        all[.isExecutableKey] = facts.isExecutable
        all[.isApplicationKey] = facts.isApplication
        all[.isUbiquitousItemKey] = facts.isUbiquitous
        if let volume = facts.volume {
            let answers: [URLResourceKey: Any?] = [
                .volumeURLKey: volume.url, .volumeNameKey: volume.name, .volumeLocalizedNameKey: volume.name,
                .volumeUUIDStringKey: volume.uuid, .volumeIsLocalKey: volume.isLocal,
            ]
            for key in facts.volumeKeys { all[key] = answers[key] ?? nil }
        }
        return all
    }
}

extension URL {
    /// `resourceValues(forKeys:)`, for a URL in a Mac's `/tmp` too, past
    /// MAX_PATH (LongPaths.swift), and with a Mac's answers for what
    /// Windows Foundation does not know (above).
    ///
    /// Not Apple API. The standard overlay pins `resourceValues(forKeys:)` to this.
    public func _wsuResourceValues(forKeys keys: Set<URLResourceKey>) throws -> URLResourceValues {
        let url = _wsuFileSystemURL(self)
        let own = keys.intersection(_WSUFileFacts.keys)
        guard !own.isEmpty, url.isFileURL else { return try url._wsuLongResourceValues(forKeys: keys) }
        return try _WSUVolumeFacts.withoutAsking { try _resourceValues(forKeys: keys, own: own, at: url) }
    }

    private func _resourceValues(forKeys keys: Set<URLResourceKey>, own: Set<URLResourceKey>, at url: URL) throws -> URLResourceValues {
        let path = url.path
        var info = WSUDarwin.stat()
        guard lstat(path, &info) == 0 else {
            let reason = WSUDarwin.errno
            throw CocoaError(reason == WSUDarwin.ENOENT || reason == WSUDarwin.ENOTDIR ? .fileReadNoSuchFile : .fileReadNoPermission,
                             userInfo: [NSURLErrorKey: self, NSFilePathErrorKey: path,
                                        NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(reason))])
        }
        var values = try url._wsuLongResourceValues(forKeys: keys.subtracting(own))
        let kind = info.st_mode & S_IFMT
        let name = url.lastPathComponent
        let directoryType = kind == S_IFDIR ? _wsuDirectoryType(named: name) : nil

        if own.contains(.isPackageKey) {
            values.isPackage = directoryType?.conforms(to: .package) == true
        }
        if own.contains(.nameKey) {
            values.name = FolderEntry.entry(ofItemAtPath: path)?.name ?? name
        }
        var facts = _WSUFileFacts()
        if own.contains(.contentTypeKey) {
            facts.contentType = _wsuContentType(named: name, mode: info.st_mode, isVolume: url.pathComponents.count <= 2)
        }
        if own.contains(.isExecutableKey) {
            // As access(2) decides: the owner's bit for the owner, and for
            // anybody else the bit of the others, which the group's equals here.
            let bit: mode_t = info.st_uid == WSUDarwin.getuid() ? 0o100 : 0o001
            facts.isExecutable = info.st_mode & bit != 0
        }
        if own.contains(.isApplicationKey) {
            facts.isApplication = directoryType?.conforms(to: .application) == true
        }
        if own.contains(.quarantinePropertiesKey) {
            facts.quarantine = .some(_wsuQuarantineProperties(ofItemAtPath: path))
        }
        facts.volumeKeys = own.intersection(_WSUVolumeFacts.keys)
        if !facts.volumeKeys.isEmpty {
            facts.volume = _WSUVolumeFacts(ofItemAtPath: path)
        }
        if own.contains(.isUbiquitousItemKey) {
            facts.isUbiquitous = false
        }
        // Foundation's own members hold an item's name and whether it is a package.
        if !own.subtracting([.isPackageKey, .nameKey]).isEmpty { values._wsuFacts = facts }
        return values
    }

    /// `setResourceValues(_:)`, which also sets or removes the item's
    /// quarantine (Quarantine.swift). Everything else is Foundation's.
    ///
    /// Not Apple API. The standard overlay pins `setResourceValues(_:)` to this.
    public mutating func _wsuSetResourceValues(_ values: URLResourceValues) throws {
        var url = _wsuFileSystemURL(self)
        // Set through the pinned member, or through Foundation's own.
        let request: [String: Any]??
        if let facts = values._wsuFacts {
            request = facts.quarantine
        } else {
            request = values.quarantineProperties.map { .some($0) }
        }
        if let quarantine = request {
            guard url.isFileURL else {
                throw CocoaError(.fileWriteUnsupportedScheme, userInfo: [NSURLErrorKey: self])
            }
            do {
                try _wsuSetQuarantineProperties(quarantine, ofItemAtPath: url.path)
            } catch let error as CocoaError {
                var userInfo = error.userInfo
                userInfo[NSURLErrorKey] = self
                throw CocoaError(error.code, userInfo: userInfo)
            }
        }
        // Values that hold nothing else have nothing for Foundation.
        if request != nil, values.allValues.keys.allSatisfy({ $0 == .quarantinePropertiesKey }) { return }
        try url.setResourceValues(values)
    }
}

/// The declared type a directory's name gives it: a package's or a bundle's,
/// by its extension. Nil for a plain folder, whatever its name ends in.
internal func _wsuDirectoryType(named name: String) -> UTType? {
    let ext = (name as NSString).pathExtension
    guard !ext.isEmpty else { return nil }
    return UTType.types(tag: ext, tagClass: .filenameExtension, conformingTo: .directory).first { !$0.isDynamic }
}

/// The content type of an item, from its kind and its name, as a Mac gives
/// it: a symbolic link is one whatever it is named; a directory is a folder
/// unless its extension names a package or a bundle; a file is what its
/// extension says, a type made up for the extension when nothing declares
/// it; and a file without an extension is data, or a Unix executable when
/// it may be executed.
func _wsuContentType(named name: String, mode: mode_t, isVolume: Bool = false) -> UTType {
    switch mode & S_IFMT {
    case S_IFLNK:
        return .symbolicLink
    case S_IFDIR:
        return _wsuDirectoryType(named: name) ?? (isVolume ? .volume : .folder)
    default:
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty else { return mode & 0o111 != 0 && mode & S_IFMT == S_IFREG ? .unixExecutable : .data }
        return UTType(filenameExtension: ext) ?? .data
    }
}

extension FileManager {
    /// `displayName(atPath:)`: an application's name is shown without its
    /// `.app`, as a Mac shows it. Everything else is Foundation's.
    ///
    /// Not Apple API. The standard overlay pins `displayName(atPath:)` to this.
    public func _wsuDisplayName(atPath path: String) -> String {
        let path = _wsuFileSystemPath(path)
        // The name is the disk's: the app is shown its own (NamePaths.swift).
        let name = _wsuMacName(displayName(atPath: path))
        var isDirectory: ObjCBool = false
        guard (name as NSString).pathExtension.lowercased() == "app",
              fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return name }
        return (name as NSString).deletingPathExtension
    }
}
