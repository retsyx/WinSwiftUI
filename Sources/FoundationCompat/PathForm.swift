// Paths as a Mac app sees them: Docs/path-form.md.
//
// On a Mac every absolute path starts with `/`, and Mac code relies on it:
// `path.hasPrefix("/")`, `path.first == "/"`, a split on `/` whose first
// piece is empty. So every absolute path the shim gives app code is written
// in a Mac app's form, `/C:/Users/me/...`: the drive letter kept, forward
// slashes. That is a file URL's own path (`file:///C:/Users/me/...`). A UNC
// path is `//server/share/...`, which starts with `/` already.
//
// The standard overlay pins the members that give paths out inside app
// modules (`URL.path`, `NSTemporaryDirectory()`, `Bundle`'s paths and the
// rest) and forwards them here. Code in `Sources/` keeps Windows Foundation's
// form, which Win32 takes.
//
// Every place that takes a path from app code accepts the Mac form as well as
// the Windows forms. Windows Foundation does already (Docs/path-form.md,
// "Measured in full"); Win32 and a child process do not, so everything in
// `Sources/` that hands a path string to either goes through
// `_wsuWin32Path(_:)`. That function and its inverse, `_wsuMacPath(_:)`, are
// WSUDarwin's (Sources/Darwin/PathForm.swift), which this module re-exports:
// Darwin's own calls need them, and cannot import this module.

/// Whether a path is an absolute drive path in a Mac app's form: `/C:`
/// followed by nothing or a separator.
///
/// Not Apple API.
public func _wsuIsMacDrivePath(_ path: String) -> Bool {
    _wsuWin32DrivePath(path) != path
}

// MARK: JSON that crosses to or from a Windows program

/// A JSON value (as `JSONSerialization` takes and gives it) with every
/// string in it, at any depth, in the form a Windows program takes: each
/// path in a Mac app's form embedded in a string loses its first slash
/// (`_wsuWin32Text`). Dictionary keys and values of other kinds are kept.
///
/// For an app adapter whose app writes paths into a message for another
/// program, through a pipe the launcher does not see (Docs/path-form.md).
///
/// Not Apple API.
public func _wsuWindowsFormStrings(in value: Any) -> Any {
    switch value {
    case let text as String: return _wsuWin32Text(text)
    case let dictionary as [String: Any]: return dictionary.mapValues(_wsuWindowsFormStrings(in:))
    case let array as [Any]: return array.map(_wsuWindowsFormStrings(in:))
    default: return value
    }
}

/// A JSON value with every string in it that is, as a whole, an absolute
/// drive or UNC path in a Windows form (`C:\x`, `C:/x`, `\\server\share`) in
/// a Mac app's form (`_wsuMacPath`). For what another program sends an app
/// back. Text that merely contains a path is kept.
///
/// Not Apple API.
public func _wsuMacFormPaths(in value: Any) -> Any {
    switch value {
    case let text as String: return _wsuMacPath(text)
    case let dictionary as [String: Any]: return dictionary.mapValues(_wsuMacFormPaths(in:))
    case let array as [Any]: return array.map(_wsuMacFormPaths(in:))
    default: return value
    }
}

extension JSONSerialization {
    // `_wsuData(withJSONObject:options:)`, which the standard overlay's pin of
    // `data(withJSONObject:options:)` forwards to, is in JSONNumbers.swift.

    /// Foundation's `jsonObject(with:options:)`, for an adapter's pin of that
    /// member to forward to: inside an app module the pin would find itself.
    ///
    /// Not Apple API.
    public static func _wsuJSONObject(with data: Data, options: ReadingOptions = []) throws -> Any {
        try jsonObject(with: data, options: options)
    }
}

// MARK: What the standard overlay pins

extension URL {
    /// `path`, in a Mac app's form for a file URL with an absolute drive or
    /// UNC path, and as Foundation gives it otherwise.
    ///
    /// Not Apple API. The standard overlay pins `path` to this.
    public var _wsuPath: String {
        isFileURL ? _wsuMacPath(path) : path
    }

    /// `relativePath`, in a Mac app's form where it is an absolute drive or
    /// UNC path. A path relative to a base URL is relative, and stays so.
    ///
    /// Not Apple API. The standard overlay pins `relativePath` to this.
    public var _wsuRelativePath: String {
        isFileURL ? _wsuMacPath(relativePath) : relativePath
    }

    /// Whether the URL names a drive (`C:/`) and nothing in it. Windows
    /// Foundation loses the slash of one as it standardizes it, which leaves
    /// a relative path: a `C:` in the current directory.
    private var _isDrive: Bool {
        guard isFileURL else { return false }
        let components = absoluteURL.pathComponents
        return components.count == 2 && components[1].utf8.count == 2 && components[1].hasSuffix(":")
    }

    /// `standardizedFileURL`, for a drive too.
    ///
    /// Not Apple API. The standard overlay pins `standardizedFileURL` to this.
    public var _wsuStandardizedFileURL: URL {
        _isDrive ? absoluteURL : standardizedFileURL
    }

    /// `resolvingSymlinksInPath()`, for a drive too.
    ///
    /// Not Apple API. The standard overlay pins `resolvingSymlinksInPath()` to this.
    public func _wsuResolvingSymlinksInPath() -> URL {
        _isDrive ? absoluteURL : resolvingSymlinksInPath()
    }
}

extension FileManager {
    /// `currentDirectoryPath`, in a Mac app's form. Windows Foundation gives
    /// it with backslashes.
    ///
    /// Not Apple API. The standard overlay pins `currentDirectoryPath` to this.
    public var _wsuCurrentDirectoryPath: String {
        _wsuMacPath(currentDirectoryPath)
    }

    /// `changeCurrentDirectoryPath(_:)`, taking a path in any form.
    ///
    /// Not Apple API. The standard overlay pins `changeCurrentDirectoryPath(_:)` to this.
    public func _wsuChangeCurrentDirectoryPath(_ path: String) -> Bool {
        changeCurrentDirectoryPath(_wsuWindowsPath(path))
    }

    /// `destinationOfSymbolicLink(atPath:)`: an absolute destination in a Mac
    /// app's form, a relative one as the link holds it.
    ///
    /// Not Apple API. The standard overlay pins `destinationOfSymbolicLink(atPath:)` to this.
    public func _wsuDestinationOfSymbolicLink(atPath path: String) throws -> String {
        _wsuMacPath(try destinationOfSymbolicLink(atPath: _wsuWindowsPath(path)))
    }
}

/// `NSHomeDirectoryForUser(_:)`, in the disk's spelling and a Mac app's
/// form; for the current user the home `CFFIXED_USER_HOME` fixes, when it
/// is set (DirectoryLookups.swift).
///
/// Not Apple API. The standard overlay pins `NSHomeDirectoryForUser(_:)` to this.
public func _wsuNSHomeDirectoryForUser(_ user: String?) -> String? {
    if let fixed = fixedHomeDirectory(forUser: user) { return _wsuMacPath(fixed) }
    return NSHomeDirectoryForUser(user).map { _wsuMacPath(canonicalPathString($0)) }
}

/// `NSSearchPathForDirectoriesInDomains(_:_:_:)`, each in the disk's
/// spelling and a Mac app's form.
///
/// Not Apple API. The standard overlay pins `NSSearchPathForDirectoriesInDomains` to this.
public func _wsuNSSearchPathForDirectoriesInDomains(
    _ directory: FileManager.SearchPathDirectory, _ domainMask: FileManager.SearchPathDomainMask, _ expandTilde: Bool
) -> [String] {
    NSSearchPathForDirectoriesInDomains(directory, domainMask, expandTilde).map { _wsuMacPath(canonicalPathString($0)) }
}

extension ProcessInfo {
    /// `arguments`, with the first, the program's own path, in a Mac app's
    /// form. The rest are what the program was given, and are left as they are.
    ///
    /// Not Apple API. The standard overlay pins `arguments` to this.
    public var _wsuArguments: [String] {
        var arguments = self.arguments
        if let first = arguments.first { arguments[0] = _wsuMacPath(first) }
        return arguments
    }
}

extension Bundle {
    // A bundle's paths, each in a Mac app's form. Not Apple API: the standard
    // overlay pins each member to the one here with `_wsu` in front.

    public var _wsuBundlePath: String { _wsuMacPath(bundlePath) }
    public var _wsuResourcePath: String? { resourcePath.map(_wsuMacPath) }
    public var _wsuExecutablePath: String? { executablePath.map(_wsuMacPath) }
    public var _wsuPrivateFrameworksPath: String? { privateFrameworksPath.map(_wsuMacPath) }
    public var _wsuSharedFrameworksPath: String? { sharedFrameworksPath.map(_wsuMacPath) }
    public var _wsuSharedSupportPath: String? { sharedSupportPath.map(_wsuMacPath) }
    public var _wsuBuiltInPlugInsPath: String? { builtInPlugInsPath.map(_wsuMacPath) }

    public func _wsuPath(forAuxiliaryExecutable executableName: String) -> String? {
        path(forAuxiliaryExecutable: executableName).map(_wsuMacPath)
    }

    public func _wsuPath(forResource name: String?, ofType ext: String?) -> String? {
        path(forResource: name, ofType: ext).map(_wsuMacPath)
    }

    public func _wsuPath(forResource name: String?, ofType ext: String?, inDirectory subpath: String?) -> String? {
        path(forResource: name, ofType: ext, inDirectory: subpath).map(_wsuMacPath)
    }

    public func _wsuPath(
        forResource name: String?, ofType ext: String?, inDirectory subpath: String?, forLocalization localizationName: String?
    ) -> String? {
        path(forResource: name, ofType: ext, inDirectory: subpath, forLocalization: localizationName).map(_wsuMacPath)
    }

    public func _wsuPaths(forResourcesOfType ext: String?, inDirectory subpath: String?) -> [String] {
        paths(forResourcesOfType: ext, inDirectory: subpath).map(_wsuMacPath)
    }

    public func _wsuPaths(
        forResourcesOfType ext: String?, inDirectory subpath: String?, forLocalization localizationName: String?
    ) -> [String] {
        paths(forResourcesOfType: ext, inDirectory: subpath, forLocalization: localizationName).map(_wsuMacPath)
    }

    // The class methods `path(forResource:ofType:inDirectory:)` and
    // `paths(forResourcesOfType:inDirectory:)` are not pinned: Windows
    // Foundation's trap (measured), and a pin would only move the trap.
}

extension NSString {
    // The path members of `NSString` that give a path. Not Apple API: the
    // standard overlay pins each to the one here with `_wsu` in front.
    // Windows Foundation's keep the form they are given, except
    // `standardizingPath`, which drops the first slash of the Mac form, and
    // `expandingTildeInPath`, which writes the home directory with
    // backslashes before a rest with slashes. A path in a Mac's `/tmp` is
    // left as written: a Mac's `standardizingPath` and
    // `resolvingSymlinksInPath` keep `/tmp/x` too.

    /// `standardizingPath`, in a Mac app's form for an absolute path.
    public var _wsuStandardizingPath: String {
        _wsuMacPath((_wsuWin32DrivePath(self as String) as NSString).standardizingPath)
    }

    /// `resolvingSymlinksInPath`, in a Mac app's form for an absolute path.
    public var _wsuResolvingSymlinksInPath: String {
        _wsuMacPath((_wsuWin32DrivePath(self as String) as NSString).resolvingSymlinksInPath)
    }

    /// `expandingTildeInPath`: a leading `~` becomes the current user's home
    /// directory as `NSHomeDirectory()` gives it, and `~name` that user's, in
    /// a Mac app's form (the current user's by name too: the home
    /// `CFFIXED_USER_HOME` fixes, when it is set). Any other path is
    /// returned as it is.
    public var _wsuExpandingTildeInPath: String {
        let path = self as String
        guard path.hasPrefix("~") else { return path }
        let rest = path.dropFirst()
        if rest.isEmpty || rest.first == "/" || rest.first == "\\" {
            return _wsuMacPath(_wsuNSHomeDirectory() + rest)
        }
        let name = rest.prefix { $0 != "/" && $0 != "\\" }
        if let fixed = fixedHomeDirectory(forUser: String(name)) {
            return _wsuMacPath(fixed + rest.dropFirst(name.count))
        }
        let expanded = (path as NSString).expandingTildeInPath
        return expanded == path ? path : _wsuMacPath(expanded)
    }
}
