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
/// temporary folder, one in a Mac's application
/// (`file:///System/Applications/TextEdit.app`) is in the bundle that stands
/// for it (Docs/applications.md, "A Mac's applications"), and a name that
/// holds what Windows refuses in one is written as Windows takes it
/// (WSUDarwin's NameForm.swift); every other URL is returned as it is.
///
/// Not Apple API.
public func _wsuFileSystemURL(_ url: URL) -> URL {
    guard url.isFileURL else { return url }
    let path = url.path
    let named = _wsuWindowsNames(inURLPath: path)
    guard let mapped = _wsuTemporaryFolderPath(forMacPath: named ?? path) ?? _wsuMacApplicationPath(forMacPath: named ?? path) ?? named else {
        return url
    }
    return URL(fileURLWithPath: mapped, isDirectory: url.hasDirectoryPath)
}

/// The path a path names on this machine: one in a Mac's shared temporary
/// folder (`/tmp/x`) is the same path in the user's temporary folder, one in
/// a Mac's application is in the bundle that stands for it, and a name that
/// holds what Windows refuses in one is written as Windows takes it; every
/// other path is returned as it is.
///
/// Not Apple API.
public func _wsuFileSystemPath(_ path: String) -> String {
    let named = _wsuWindowsNames(inPath: path)
    return _wsuTemporaryFolderPath(forMacPath: named) ?? _wsuMacApplicationPath(forMacPath: named) ?? named
}

extension Bundle {
    /// `init?(path:)`, for a path in a Mac's `/tmp` too, and a Mac
    /// application's path, which gives the bundle that stands for the
    /// application here.
    ///
    /// Not Apple API. The standard overlay pins `init?(path:)` to this.
    public convenience init?(_wsuPath path: String) {
        self.init(path: _wsuFileSystemPath(path))
    }

    /// `init?(url:)`, for a URL in a Mac's `/tmp` too, and a Mac
    /// application's URL, which gives the bundle that stands for the
    /// application here.
    ///
    /// Not Apple API. The standard overlay pins `init?(url:)` to this.
    public convenience init?(_wsuURL url: URL) {
        self.init(url: _wsuFileSystemURL(url))
    }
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
        try _wsuSayingTooLongANameIsOne(url.path) { try write(to: _wsuFileSystemURL(url), options: options) }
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
        try _wsuSayingTooLongANameIsOne(url.path) {
            try write(to: _wsuFileSystemURL(url), atomically: useAuxiliaryFile, encoding: encoding)
        }
    }

    /// `write(toFile:atomically:encoding:)`, for a path in a Mac's `/tmp` too.
    ///
    /// Not Apple API. The standard overlay pins `write(toFile:atomically:encoding:)` to this.
    public func _wsuWrite(toFile path: String, atomically useAuxiliaryFile: Bool, encoding: String.Encoding) throws {
        try _wsuSayingTooLongANameIsOne(path) {
            try write(toFile: _wsuFileSystemPath(path), atomically: useAuxiliaryFile, encoding: encoding)
        }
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
        try contentsOfDirectory(atPath: _wsuFileSystemPath(path)).map(_wsuMacName)
    }

    /// The URLs are of the folder the given URL names, as a Mac gives them:
    /// a Mac lists `/tmp/x` as `file:///private/tmp/x/...`, the link followed.
    /// An entry that goes while the folder is listed is no failure (DirectoryListing.swift).
    /// Every URL has the names the app has (NamePaths.swift).
    public func _wsuContentsOfDirectory(
        at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?, options mask: DirectoryEnumerationOptions = []
    ) throws -> [URL] {
        try _wsuListedContents(of: _wsuFileSystemURL(url), includingPropertiesForKeys: keys, options: mask).map(_wsuAppURL)
    }

    /// Past MAX_PATH too, with `/` between components as on a Mac (LongPaths.swift).
    public func _wsuEnumerator(atPath path: String) -> DirectoryEnumerator? {
        _wsuLongEnumerator(atPath: _wsuFileSystemPath(path)).map(AppNamesEnumerator.init)
    }

    /// As `_wsuContentsOfDirectory(at:...)`, the URLs are of the folder the given URL names.
    public func _wsuEnumerator(
        at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?, options mask: DirectoryEnumerationOptions = [],
        errorHandler handler: ((URL, any Error) -> Bool)? = nil
    ) -> DirectoryEnumerator? {
        let told: ((URL, any Error) -> Bool)? = handler.map { handler in { item, error in handler(_wsuAppURL(item), error) } }
        return _wsuSteadyEnumerator(at: _wsuFileSystemURL(url), includingPropertiesForKeys: keys, options: mask, errorHandler: told)
            .map(AppNamesEnumerator.init)
    }

    // Removing and moving are tried again while Windows refuses for a moment,
    // because a handle somebody else holds is in the way: MomentaryRefusals.swift.

    public func _wsuRemoveItem(atPath path: String) throws {
        try removeItemTryingAgain(atPath: _wsuFileSystemPath(path))
    }

    public func _wsuRemoveItem(at url: URL) throws {
        try removeItemTryingAgain(at: _wsuFileSystemURL(url))
    }

    public func _wsuCopyItem(atPath source: String, toPath destination: String) throws {
        try copyItem(atPath: _wsuFileSystemPath(source), toPath: _wsuFileSystemPath(destination))
    }

    public func _wsuCopyItem(at source: URL, to destination: URL) throws {
        try copyItem(at: _wsuFileSystemURL(source), to: _wsuFileSystemURL(destination))
    }

    public func _wsuMoveItem(atPath source: String, toPath destination: String) throws {
        try moveItemTryingAgain(atPath: _wsuFileSystemPath(source), toPath: _wsuFileSystemPath(destination))
    }

    public func _wsuMoveItem(at source: URL, to destination: URL) throws {
        try moveItemTryingAgain(at: _wsuFileSystemURL(source), to: _wsuFileSystemURL(destination))
    }
}

// `FileHandle`'s six initialisers by path and URL take a path in a Mac's
// `/tmp` too, and open the file so that it can be removed and renamed while
// open: FileHandleOpening.swift.

extension URL {
    // `resourceValues(forKeys:)`, for a URL in a Mac's `/tmp` too, is in
    // FileFacts.swift, with what a Mac says a file is.

    /// `checkResourceIsReachable()`, for a URL in a Mac's `/tmp` too, and
    /// for an item that may not be read: Foundation opens it for reading.
    ///
    /// Not Apple API. The standard overlay pins `checkResourceIsReachable()` to this.
    public func _wsuCheckResourceIsReachable() throws -> Bool {
        let url = _wsuFileSystemURL(self)
        do { return try url.checkResourceIsReachable() } catch {
            guard url.isFileURL, FileManager.default._wsuIsThere(atPath: url.path) else { throw error }
            return true
        }
    }
}
