// A Mac's shared temporary folder, `/tmp`: Docs/path-form.md, "A Mac's /tmp".
//
// On a Mac `/tmp` is a symbolic link to `/private/tmp`, a folder every
// program may write. Mac code writes there by literal path
// (`URL(fileURLWithPath: "/tmp/x.png")`), and keeps the path as it wrote it:
// `url.path` is `/tmp/x.png`, and so are `standardized` and
// `resolvingSymlinksInPath()`. The link is followed only where the path
// reaches the file system. So it is here: a path in `/tmp`, `/private/tmp`,
// `/var/tmp` or `/private/var/tmp` names the same path in the user's
// temporary folder (`_wsuTemporaryFolderPath(forMacPath:)`, WSUDarwin), and
// it is converted where it reaches the file system or another program, not
// where it is made. Windows Foundation alone reads `/tmp/x` as `\tmp\x` at
// the root of the current drive, which does not exist.
//
// What converts it:
// - every Darwin call and everything in `Sources/` that goes through
//   `_wsuWin32Path` or `_wsuWindowsPath`: the `FileManager` pins of the
//   permissions and launching (`createDirectory`, `createFile`,
//   `setAttributes`, `attributesOfItem`, `fileExists`, `isExecutableFile`),
//   `changeCurrentDirectoryPath`, `destinationOfSymbolicLink`, and `Process`;
// - the members below, which the standard overlay pins in app modules: the
//   Foundation members Mac code most often hands such a path to.
//
// Each forwards to Foundation's own member with the path or URL converted,
// and only a path in a Mac's temporary folder is converted: every other path
// and URL reaches Foundation as the app wrote it.

/// The URL a file URL names on this machine: one whose path is in a Mac's
/// shared temporary folder (`file:///tmp/x`) is the same path in the user's
/// temporary folder; every other URL is returned as it is.
///
/// Not Apple API.
public func _wsuFileSystemURL(_ url: URL) -> URL {
    guard url.isFileURL, let path = _wsuTemporaryFolderPath(forMacPath: url.path) else { return url }
    return URL(fileURLWithPath: path, isDirectory: url.hasDirectoryPath)
}

/// The path a path names on this machine: one in a Mac's shared temporary
/// folder (`/tmp/x`) is the same path in the user's temporary folder; every
/// other path is returned as it is.
///
/// Not Apple API.
public func _wsuFileSystemPath(_ path: String) -> String {
    _wsuTemporaryFolderPath(forMacPath: path) ?? path
}

extension Data {
    /// `init(contentsOf:options:)`, for a URL in a Mac's `/tmp` too.
    ///
    /// Not Apple API. The standard overlay pins `init(contentsOf:options:)` to this.
    public init(_wsuContentsOf url: URL, options: Data.ReadingOptions = []) throws {
        try self.init(contentsOf: _wsuFileSystemURL(url), options: options)
    }

    /// `write(to:options:)`, for a URL in a Mac's `/tmp` too.
    ///
    /// Not Apple API. The standard overlay pins `write(to:options:)` to this.
    public func _wsuWrite(to url: URL, options: Data.WritingOptions = []) throws {
        try write(to: _wsuFileSystemURL(url), options: options)
    }
}

extension String {
    /// `init(contentsOf:encoding:)`, for a URL in a Mac's `/tmp` too.
    ///
    /// Not Apple API. The standard overlay pins `init(contentsOf:encoding:)` to this.
    public init(_wsuContentsOf url: URL, encoding: String.Encoding) throws {
        try self.init(contentsOf: _wsuFileSystemURL(url), encoding: encoding)
    }

    /// `init(contentsOfFile:encoding:)`, for a path in a Mac's `/tmp` too.
    ///
    /// Not Apple API. The standard overlay pins `init(contentsOfFile:encoding:)` to this.
    public init(_wsuContentsOfFile path: String, encoding: String.Encoding) throws {
        try self.init(contentsOfFile: _wsuFileSystemPath(path), encoding: encoding)
    }

    /// `write(to:atomically:encoding:)`, for a URL in a Mac's `/tmp` too.
    ///
    /// Not Apple API. The standard overlay pins `write(to:atomically:encoding:)` to this.
    public func _wsuWrite(to url: URL, atomically useAuxiliaryFile: Bool, encoding: String.Encoding) throws {
        try write(to: _wsuFileSystemURL(url), atomically: useAuxiliaryFile, encoding: encoding)
    }

    /// `write(toFile:atomically:encoding:)`, for a path in a Mac's `/tmp` too.
    ///
    /// Not Apple API. The standard overlay pins `write(toFile:atomically:encoding:)` to this.
    public func _wsuWrite(toFile path: String, atomically useAuxiliaryFile: Bool, encoding: String.Encoding) throws {
        try write(toFile: _wsuFileSystemPath(path), atomically: useAuxiliaryFile, encoding: encoding)
    }
}

extension FileManager {
    // Each of these is Foundation's member of the same name without `_wsu`,
    // for a path or URL in a Mac's `/tmp` too. Not Apple API: the standard
    // overlay pins each to the one here.

    public func _wsuContents(atPath path: String) -> Data? {
        contents(atPath: _wsuFileSystemPath(path))
    }

    public func _wsuContentsOfDirectory(atPath path: String) throws -> [String] {
        try contentsOfDirectory(atPath: _wsuFileSystemPath(path))
    }

    /// The URLs are of the folder the given URL names, as a Mac gives them:
    /// a Mac lists `/tmp/x` as `file:///private/tmp/x/...`, the link followed.
    public func _wsuContentsOfDirectory(
        at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?, options mask: DirectoryEnumerationOptions = []
    ) throws -> [URL] {
        try contentsOfDirectory(at: _wsuFileSystemURL(url), includingPropertiesForKeys: keys, options: mask)
    }

    public func _wsuEnumerator(atPath path: String) -> DirectoryEnumerator? {
        enumerator(atPath: _wsuFileSystemPath(path))
    }

    /// As `_wsuContentsOfDirectory(at:...)`, the URLs are of the folder the given URL names.
    public func _wsuEnumerator(
        at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?, options mask: DirectoryEnumerationOptions = [],
        errorHandler handler: ((URL, any Error) -> Bool)? = nil
    ) -> DirectoryEnumerator? {
        enumerator(at: _wsuFileSystemURL(url), includingPropertiesForKeys: keys, options: mask, errorHandler: handler)
    }

    public func _wsuRemoveItem(atPath path: String) throws {
        try removeItem(atPath: _wsuFileSystemPath(path))
    }

    public func _wsuRemoveItem(at url: URL) throws {
        try removeItem(at: _wsuFileSystemURL(url))
    }

    public func _wsuCopyItem(atPath source: String, toPath destination: String) throws {
        try copyItem(atPath: _wsuFileSystemPath(source), toPath: _wsuFileSystemPath(destination))
    }

    public func _wsuCopyItem(at source: URL, to destination: URL) throws {
        try copyItem(at: _wsuFileSystemURL(source), to: _wsuFileSystemURL(destination))
    }

    public func _wsuMoveItem(atPath source: String, toPath destination: String) throws {
        try moveItem(atPath: _wsuFileSystemPath(source), toPath: _wsuFileSystemPath(destination))
    }

    public func _wsuMoveItem(at source: URL, to destination: URL) throws {
        try moveItem(at: _wsuFileSystemURL(source), to: _wsuFileSystemURL(destination))
    }
}

extension FileHandle {
    // Foundation's initialisers of the same names without `_wsu`, for a path
    // or URL in a Mac's `/tmp` too. Not Apple API: the standard overlay pins
    // each to the one here.

    public convenience init?(_wsuForReadingAtPath path: String) {
        self.init(forReadingAtPath: _wsuFileSystemPath(path))
    }

    public convenience init?(_wsuForWritingAtPath path: String) {
        self.init(forWritingAtPath: _wsuFileSystemPath(path))
    }

    public convenience init?(_wsuForUpdatingAtPath path: String) {
        self.init(forUpdatingAtPath: _wsuFileSystemPath(path))
    }

    public convenience init(_wsuForReadingFrom url: URL) throws {
        try self.init(forReadingFrom: _wsuFileSystemURL(url))
    }

    public convenience init(_wsuForWritingTo url: URL) throws {
        try self.init(forWritingTo: _wsuFileSystemURL(url))
    }

    public convenience init(_wsuForUpdating url: URL) throws {
        try self.init(forUpdating: _wsuFileSystemURL(url))
    }
}

extension URL {
    /// `resourceValues(forKeys:)`, for a URL in a Mac's `/tmp` too.
    ///
    /// Not Apple API. The standard overlay pins `resourceValues(forKeys:)` to this.
    public func _wsuResourceValues(forKeys keys: Set<URLResourceKey>) throws -> URLResourceValues {
        try _wsuFileSystemURL(self).resourceValues(forKeys: keys)
    }

    /// `checkResourceIsReachable()`, for a URL in a Mac's `/tmp` too.
    ///
    /// Not Apple API. The standard overlay pins `checkResourceIsReachable()` to this.
    public func _wsuCheckResourceIsReachable() throws -> Bool {
        try _wsuFileSystemURL(self).checkResourceIsReachable()
    }
}
