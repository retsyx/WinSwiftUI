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

/// A JSON value with every string in it that is, as a whole, a path in a
/// Windows form, in a Mac app's form: an absolute drive or UNC path (`C:\x`,
/// `C:/x`, `\\server\share`; `_wsuMacPath`), and a relative path that
/// Windows separates with `\` (`Sources\LAD\x.swift` is
/// `Sources/LAD/x.swift`; `_wsuMacNames(inRelativePath:)`). The names are
/// read back as a Mac app has them. For what another program sends an app
/// back. Text that merely contains a path is kept.
///
/// A relative path is told from other text with a `\` by its look alone,
/// since nothing else says what a string is: it has no `\` at its start or
/// its end and no two together, and between them are names Windows takes:
/// none of `" * ? < > | :`, no control character, no `/`, and no space or
/// dot at a name's end (`.` and `..` are names here). A regular expression, a
/// quoted text and a sentence fail that; `domain\user` passes, and is read
/// as a path.
///
/// Not Apple API.
public func _wsuMacFormPaths(in value: Any) -> Any {
    switch value {
    case let text as String:
        let path = _wsuMacPath(text)
        return path == text && isRelativeWindowsPath(text) ? _wsuMacNames(inRelativePath: text) : path
    case let dictionary as [String: Any]: return dictionary.mapValues(_wsuMacFormPaths(in:))
    case let array as [Any]: return array.map(_wsuMacFormPaths(in:))
    default: return value
    }
}

/// Whether a text is, as a whole, a relative path that Windows separates
/// with `\`, by the look described at `_wsuMacFormPaths`.
private func isRelativeWindowsPath(_ text: String) -> Bool {
    let units = text.utf8
    guard units.count <= 1024, units.contains(UInt8(ascii: "\\")) else { return false }
    var length = 0
    var last: UInt8 = 0, first: UInt8 = 0
    func endsAName() -> Bool {
        guard length > 0 else { return false }
        if last == UInt8(ascii: " ") { return false }
        if last == UInt8(ascii: "."), !(length == 1 || (length == 2 && first == UInt8(ascii: "."))) { return false }
        return true
    }
    for unit in units {
        switch unit {
        case UInt8(ascii: "\\"):
            guard endsAName() else { return false }
            length = 0
        case 0..<0x20, UInt8(ascii: "\""), UInt8(ascii: "*"), UInt8(ascii: "?"), UInt8(ascii: "<"), UInt8(ascii: ">"),
             UInt8(ascii: "|"), UInt8(ascii: ":"), UInt8(ascii: "/"):
            return false
        default:
            if length == 0 { first = unit }
            last = unit
            length += 1
        }
    }
    return endsAName()
}

// `JSONSerialization._wsuData(withJSONObject:options:)` and
// `_wsuJSONObject(with:options:)`, which the standard overlay's pins of
// `data(withJSONObject:options:)` and `jsonObject(with:options:)` forward to
// and an adapter pins in their place, are in JSONNumbers.swift and
// JSONReading.swift.

// MARK: What the standard overlay pins

extension URL {
    /// `path`, in a Mac app's form for a file URL with an absolute drive or
    /// UNC path, and as Foundation gives it otherwise. The names are the
    /// URL's own: only the form changes (`_wsuMacForm(ofURLPath:)`), so a `\`
    /// in a name stays one.
    ///
    /// Not Apple API. The standard overlay pins `path` to this.
    public var _wsuPath: String {
        isFileURL ? _wsuMacForm(ofURLPath: path) : path
    }

    /// `relativePath`, in a Mac app's form where it is an absolute drive or
    /// UNC path. A path relative to a base URL is relative, and stays so.
    ///
    /// Not Apple API. The standard overlay pins `relativePath` to this.
    public var _wsuRelativePath: String {
        isFileURL ? _wsuMacForm(ofURLPath: relativePath) : relativePath
    }

    /// Whether the URL names a drive (`C:/`) and nothing in it. Windows
    /// Foundation loses the slash of one as it standardizes it, which leaves
    /// a relative path: a `C:` in the current directory.
    private var _isDrive: Bool {
        guard isFileURL else { return false }
        let components = absoluteURL.pathComponents
        return components.count == 2 && components[1].utf8.count == 2 && components[1].hasSuffix(":")
    }

    /// `standardizedFileURL`, for a drive too, and for a name that holds a
    /// `\`, which Windows Foundation's makes a separator where its
    /// `standardized` keeps it (NamePaths.swift).
    ///
    /// Not Apple API. The standard overlay pins `standardizedFileURL` to this.
    public var _wsuStandardizedFileURL: URL {
        if _isDrive { return absoluteURL }
        guard isFileURL, path.utf8.contains(UInt8(ascii: "\\")) else { return standardizedFileURL }
        return standardized
    }

    /// `resolvingSymlinksInPath()`, for a drive too. The names go to the file
    /// system as Windows takes them and what it resolves comes back with the
    /// app's (`_wsuAppURL`); a path in a Mac's `/tmp` keeps its spelling, as
    /// before.
    ///
    /// Not Apple API. The standard overlay pins `resolvingSymlinksInPath()` to this.
    public func _wsuResolvingSymlinksInPath() -> URL {
        if _isDrive { return absoluteURL }
        guard isFileURL, let named = _wsuWindowsNames(inURLPath: path) else { return _wsuAppURL(resolvingSymlinksInPath()) }
        return _wsuAppURL(URL(fileURLWithPath: named, isDirectory: hasDirectoryPath).resolvingSymlinksInPath())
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
    /// app's form, a relative one as the link holds it, with the names of
    /// either as the app has them.
    ///
    /// Not Apple API. The standard overlay pins `destinationOfSymbolicLink(atPath:)` to this.
    public func _wsuDestinationOfSymbolicLink(atPath path: String) throws -> String {
        let destination = try destinationOfSymbolicLink(atPath: _wsuWindowsPath(path))
        let absolute = _wsuMacPath(destination)
        guard absolute == destination, _wsuHoldsWrittenNames(destination) else { return absolute }
        return _wsuMacNames(inRelativePath: destination)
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
        let path = self as String
        guard let named = namesForFoundation(path) else {
            return _wsuMacPath((_wsuWin32DrivePath(path) as NSString).standardizingPath)
        }
        return appPath((named as NSString).standardizingPath)
    }

    /// `resolvingSymlinksInPath`, in a Mac app's form for an absolute path.
    public var _wsuResolvingSymlinksInPath: String {
        let path = self as String
        guard let named = namesForFoundation(path) else {
            return _wsuMacPath((_wsuWin32DrivePath(path) as NSString).resolvingSymlinksInPath)
        }
        return appPath((named as NSString).resolvingSymlinksInPath)
    }

    /// `expandingTildeInPath`: a leading `~` becomes the current user's home
    /// directory as `NSHomeDirectory()` gives it, and `~name` that user's, in
    /// a Mac app's form (the current user's by name too: the home
    /// `CFFIXED_USER_HOME` fixes, when it is set). Any other path is
    /// returned as it is. What follows the `~` is the app's, and is kept.
    public var _wsuExpandingTildeInPath: String {
        let path = self as String
        guard path.hasPrefix("~") else { return path }
        let rest = path.dropFirst()
        if rest.isEmpty || rest.first == "/" || rest.first == "\\" {
            return _wsuNSHomeDirectory() + rest
        }
        let name = rest.prefix { $0 != "/" && $0 != "\\" }
        if let fixed = fixedHomeDirectory(forUser: String(name)) {
            return _wsuMacPath(fixed) + rest.dropFirst(name.count)
        }
        let user = "~" + name
        let home = (user as NSString).expandingTildeInPath
        return home == user ? path : _wsuMacPath(home) + rest.dropFirst(name.count)
    }
}

/// A path the app gave, with its names as Windows takes them, for a member of
/// Windows Foundation that works on the path's text or resolves it, or nil
/// where the names need nothing. A path in a Mac's `/tmp` keeps its spelling.
private func namesForFoundation(_ path: String) -> String? {
    let named = _wsuWindowsNames(inPath: path)
    return named == path ? nil : named
}

/// What Windows Foundation made of such a path, as the app has it: in a Mac
/// app's form, separated by `/`, with the app's names.
private func appPath(_ path: String) -> String {
    let absolute = _wsuMacPath(path)
    guard absolute == path else { return absolute }
    // No drive and no share: a Mac location, or a relative path.
    var units = Array(path.utf8)
    for index in units.indices where units[index] == UInt8(ascii: "\\") { units[index] = UInt8(ascii: "/") }
    if units.count >= 2, units[0] == UInt8(ascii: "."), units[1] == UInt8(ascii: "/") { units.removeFirst(2) }
    return _wsuMacNames(inRelativePath: String(decoding: units, as: UTF8.self))
}
