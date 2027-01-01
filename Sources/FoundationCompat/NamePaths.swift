// Names Windows refuses, in URLs and in what Foundation lists:
// Docs/path-form.md, "Names Windows refuses".
//
// A URL the app holds has the app's own names: `3" bracket.lad`, `a:b`. They
// become the names Windows takes where the URL reaches the file system
// (`_wsuFileSystemURL`, TemporaryFolder.swift), and what the file system
// lists comes back with the app's (`_wsuAppURL`, below).
//
// One character needs more. Windows Foundation takes a `\` for a separator
// wherever it makes or lengthens a file URL (measured:
// `URL(fileURLWithPath:)`, `URL(filePath:)`, `appendingPathComponent`,
// `appending(path:)` and `appending(component:)` all make two components of
// `Bob's \lid.step`), and so do `standardizedFileURL`,
// `resolvingSymlinksInPath()` and `NSString`'s `lastPathComponent` and
// `deletingLastPathComponent`. A URL made from a string with the `\` written
// `%5C` keeps it, through `path`, `lastPathComponent`, `pathComponents`,
// `deletingLastPathComponent`, `deletingPathExtension`, `standardized`, an
// archive and JSON. So the members that make a URL from a Mac app's path or
// name are pinned in app modules, and make it that way when the path holds a
// `\` that is part of a name (`_wsuBackslashIsInAName`): a path in a Mac
// app's form or a relative one, and any name appended. Every other path goes
// to Foundation's own member, unchanged.

import WinSDK

/// The characters a file URL's path is written with unencoded, as Windows
/// Foundation writes them, less the `\`.
private let pathCharacters: CharacterSet = {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "\\")
    return allowed
}()

/// Those, less the `:` too: in a relative reference a first name with a
/// colon would read as a scheme.
private let relativePathCharacters: CharacterSet = {
    var allowed = pathCharacters
    allowed.remove(charactersIn: ":")
    return allowed
}()

/// Those, less the `/`: for one name.
private let nameCharacters: CharacterSet = {
    var allowed = relativePathCharacters
    allowed.remove(charactersIn: "/")
    return allowed
}()

/// Whether a path, in any form an app gives one, names a folder that is there.
private func isFolder(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default._wsuFileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
}

extension URL {
    /// `init(fileURLWithPath:)` and its forms with `isDirectory` and
    /// `relativeTo`, for a path whose names may hold a `\`.
    ///
    /// Not Apple API. The standard overlay pins the four to this.
    public init(_wsuFileURLWithPath path: String, isDirectory: Bool? = nil, relativeTo base: URL? = nil) {
        if _wsuBackslashIsInAName(path), let made = URL.withBackslashNames(path, isDirectory: isDirectory, relativeTo: base) {
            self = made
            return
        }
        switch (isDirectory, base) {
        case (nil, nil): self.init(fileURLWithPath: path)
        case (let isDirectory?, nil): self.init(fileURLWithPath: path, isDirectory: isDirectory)
        case (nil, let base?): self.init(fileURLWithPath: path, relativeTo: base)
        case (let isDirectory?, let base?): self.init(fileURLWithPath: path, isDirectory: isDirectory, relativeTo: base)
        }
    }

    /// `init(filePath:directoryHint:relativeTo:)`, for a path whose names may
    /// hold a `\`.
    ///
    /// Not Apple API. The standard overlay pins it to this.
    public init(_wsuFilePath path: String, directoryHint: URL.DirectoryHint = .inferFromPath, relativeTo base: URL? = nil) {
        if _wsuBackslashIsInAName(path),
           let made = URL.withBackslashNames(path, isDirectory: URL.isDirectory(directoryHint, path), relativeTo: base) {
            self = made
            return
        }
        self.init(filePath: path, directoryHint: directoryHint, relativeTo: base)
    }

    /// What a directory hint says of a path: nil to ask the file system.
    private static func isDirectory(_ hint: URL.DirectoryHint, _ path: String) -> Bool? {
        switch hint {
        case .isDirectory: return true
        case .notDirectory: return false
        case .checkFileSystem: return nil
        case .inferFromPath: return path.hasSuffix("/")
        @unknown default: return path.hasSuffix("/")
        }
    }

    /// A file URL for a path in a Mac app's form or a relative one, in which
    /// only `/` separates; nil where no URL can be made of it.
    private static func withBackslashNames(_ path: String, isDirectory: Bool?, relativeTo base: URL?) -> URL? {
        if path.hasPrefix("/") {
            guard var encoded = path.addingPercentEncoding(withAllowedCharacters: pathCharacters) else { return nil }
            if !encoded.hasSuffix("/"), isDirectory ?? isFolder(path) { encoded += "/" }
            return URL(string: "file://" + encoded)
        }
        // A relative path, against the base or the working directory, as
        // Foundation takes one.
        let base = base ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        guard var encoded = path.addingPercentEncoding(withAllowedCharacters: relativePathCharacters) else { return nil }
        if !encoded.hasSuffix("/") {
            let folder = isDirectory ?? (URL(string: encoded, relativeTo: base).map { isFolder($0._wsuPath) } ?? false)
            if folder { encoded += "/" }
        }
        return URL(string: encoded, relativeTo: base)
    }

    /// This URL with a path appended in which only `/` separates, or one
    /// name; nil for a URL that is no file's, or where none can be made.
    private func appendingNames(_ text: String, isDirectory: Bool?, oneName: Bool = false) -> URL? {
        guard isFileURL, let encoded = text.addingPercentEncoding(withAllowedCharacters: oneName ? nameCharacters : relativePathCharacters)
        else { return nil }
        var string = absoluteString
        if !string.hasSuffix("/") { string += "/" }
        string += encoded.drop { $0 == "/" }
        if !string.hasSuffix("/") {
            let folder = isDirectory ?? (URL(string: string).map { isFolder($0._wsuPath) } ?? false)
            if folder { string += "/" }
        }
        return URL(string: string)
    }

    /// `appendingPathComponent(_:)`, for a name that may hold a `\`.
    ///
    /// Not Apple API. The standard overlay pins `appendingPathComponent(_:)`
    /// and `appendPathComponent(_:)` to this, and an app adapter that pins
    /// the first pins this in its place.
    public func _wsuAppendingPathComponent(_ pathComponent: String) -> URL {
        guard pathComponent.utf8.contains(UInt8(ascii: "\\")), let made = appendingNames(pathComponent, isDirectory: nil) else {
            return appendingPathComponent(pathComponent)
        }
        return made
    }

    /// `appendingPathComponent(_:isDirectory:)`, for a name that may hold a `\`.
    ///
    /// Not Apple API. The standard overlay pins it and its mutating form to this.
    public func _wsuAppendingPathComponent(_ pathComponent: String, isDirectory: Bool) -> URL {
        guard pathComponent.utf8.contains(UInt8(ascii: "\\")), let made = appendingNames(pathComponent, isDirectory: isDirectory) else {
            return appendingPathComponent(pathComponent, isDirectory: isDirectory)
        }
        return made
    }

    /// `appending(path:directoryHint:)`, for a path whose names may hold a `\`.
    ///
    /// Not Apple API. The standard overlay pins it and `append(path:directoryHint:)` to this.
    public func _wsuAppending(path: String, directoryHint: URL.DirectoryHint = .inferFromPath) -> URL {
        guard path.utf8.contains(UInt8(ascii: "\\")),
              let made = appendingNames(path, isDirectory: URL.isDirectory(directoryHint, path))
        else { return appending(path: path, directoryHint: directoryHint) }
        return made
    }

    /// `appending(component:directoryHint:)`, for a name that may hold a `\`.
    ///
    /// Not Apple API. The standard overlay pins it and `append(component:directoryHint:)` to this.
    public func _wsuAppending(component: String, directoryHint: URL.DirectoryHint = .inferFromPath) -> URL {
        guard component.utf8.contains(UInt8(ascii: "\\")),
              let made = appendingNames(component, isDirectory: URL.isDirectory(directoryHint, component), oneName: true)
        else { return appending(component: component, directoryHint: directoryHint) }
        return made
    }
}

// MARK: Back from the file system

/// A URL the file system gave, as the app has it: its names read back
/// (`a꞉b` is `a:b`), and nothing else about it changed. Nearly every URL
/// holds no such name and is returned as it is, at the cost of one pass over
/// its path.
///
/// For every URL that Windows Foundation, a Win32 call or another program
/// made and the app is given: a listing, a dialog's choice, a drop.
///
/// Not Apple API.
public func _wsuAppURL(_ url: URL) -> URL {
    guard url.isFileURL else { return url }
    let path = url.path
    guard _wsuHoldsWrittenNames(path) else { return url }
    let absolute = _wsuMacPath(path)
    // A path with no drive, as one in a Mac's `/tmp` is written, has names too.
    return URL(_wsuFileURLWithPath: absolute == path ? _wsuMacNames(inRelativePath: path) : absolute, isDirectory: url.hasDirectoryPath)
}

/// A file URL for a path Windows gave, as the app has it: the path in a Mac
/// app's form with its names read back, made so that a `\` in one of them
/// stays in it.
///
/// Not Apple API.
public func _wsuAppURL(fileSystemPath path: String, isDirectory: Bool) -> URL {
    URL(_wsuFileURLWithPath: _wsuMacPath(path), isDirectory: isDirectory)
}

/// A file URL for a path Windows gave, as the app has it, a folder's when
/// the path names one that is there, as `URL(fileURLWithPath:)` makes it.
///
/// Not Apple API.
public func _wsuAppURL(fileSystemPath path: String) -> URL {
    _wsuAppURL(URL(fileURLWithPath: path))
}

/// A directory enumerator of URLs the file system gave, giving them as the
/// app has them.
internal final class AppNamesEnumerator: FileManager.DirectoryEnumerator {
    private let inner: FileManager.DirectoryEnumerator

    init(_ inner: FileManager.DirectoryEnumerator) {
        self.inner = inner
        super.init()
    }

    override func nextObject() -> Any? {
        switch inner.nextObject() {
        case let url as URL: return _wsuAppURL(url)
        case let path as String: return _wsuMacNames(inRelativePath: path)
        case let other: return other
        }
    }

    override var fileAttributes: [FileAttributeKey: Any]? { inner.fileAttributes }
    override var directoryAttributes: [FileAttributeKey: Any]? { inner.directoryAttributes }
    override var level: Int { inner.level }
    override func skipDescendants() { inner.skipDescendants() }
}

/// A file URL with its names as Windows takes them and nothing else about
/// it changed: for a member of Windows Foundation that is given the URL as
/// the app wrote it, a Mac's `/tmp` and all. Nearly every URL is returned as
/// it is.
///
/// Not Apple API.
public func _wsuWindowsNamedURL(_ url: URL) -> URL {
    guard url.isFileURL, let named = _wsuWindowsNames(inURLPath: url.path) else { return url }
    return URL(fileURLWithPath: named, isDirectory: url.hasDirectoryPath)
}

extension FileManager {
    // Members of Windows Foundation that take the names as they are written
    // and give back the disk's. Each is Foundation's own with the names as
    // Windows takes them going in and as the app has them coming out, and
    // nothing else changed. Not Apple API: the standard overlay pins each
    // member to the one here with `_wsu` in front.

    public func _wsuSubpathsOfDirectory(atPath path: String) throws -> [String] {
        try subpathsOfDirectory(atPath: _wsuWindowsNames(inPath: path)).map(_wsuMacNames(inRelativePath:))
    }

    public func _wsuSubpaths(atPath path: String) -> [String]? {
        subpaths(atPath: _wsuWindowsNames(inPath: path))?.map(_wsuMacNames(inRelativePath:))
    }

    public func _wsuCreateSymbolicLink(atPath path: String, withDestinationPath destination: String) throws {
        try createSymbolicLink(atPath: _wsuWindowsNames(inPath: path), withDestinationPath: _wsuWindowsNames(inPath: destination))
    }

    public func _wsuCreateSymbolicLink(at url: URL, withDestinationURL destination: URL) throws {
        try createSymbolicLink(at: _wsuWindowsNamedURL(url), withDestinationURL: _wsuWindowsNamedURL(destination))
    }

    public func _wsuLinkItem(atPath source: String, toPath destination: String) throws {
        try linkItem(atPath: _wsuWindowsNames(inPath: source), toPath: _wsuWindowsNames(inPath: destination))
    }

    public func _wsuLinkItem(at source: URL, to destination: URL) throws {
        try linkItem(at: _wsuWindowsNamedURL(source), to: _wsuWindowsNamedURL(destination))
    }
}

extension URLResourceValues {
    // The names the file system answers with, as the app has them. Not Apple
    // API: the standard overlay pins each member to the one here with `_wsu`
    // in front.

    /// `name`: the item's name as the disk spells it, with the characters
    /// the app gave it.
    public var _wsuName: String? { name.map(_wsuMacName) }
    public var _wsuLocalizedName: String? { localizedName.map(_wsuMacName) }
    public var _wsuParentDirectory: URL? { parentDirectory.map(_wsuAppURL) }
}

extension NSString {
    /// `lastPathComponent`, for a path in a Mac app's form whose last name
    /// holds a `\`.
    ///
    /// Not Apple API. The standard overlay pins `lastPathComponent` to this.
    public var _wsuLastPathComponent: String {
        let path = self as String
        guard _wsuBackslashIsInAName(path) else { return lastPathComponent }
        var units = path.utf8[...]
        while units.count > 1, units.last == UInt8(ascii: "/") { units = units.dropLast() }
        guard let cut = units.lastIndex(of: UInt8(ascii: "/")) else { return String(decoding: units, as: UTF8.self) }
        return units.count == 1 ? "/" : String(decoding: units[units.index(after: cut)...], as: UTF8.self)
    }

    /// `deletingLastPathComponent`, for a path in a Mac app's form whose last
    /// name holds a `\`.
    ///
    /// Not Apple API. The standard overlay pins `deletingLastPathComponent` to this.
    public var _wsuDeletingLastPathComponent: String {
        let path = self as String
        guard _wsuBackslashIsInAName(path) else { return deletingLastPathComponent }
        var units = path.utf8[...]
        while units.count > 1, units.last == UInt8(ascii: "/") { units = units.dropLast() }
        guard let cut = units.lastIndex(of: UInt8(ascii: "/")) else { return "" }
        var parent = units[..<cut]
        while parent.count > 1, parent.last == UInt8(ascii: "/") { parent = parent.dropLast() }
        return parent.isEmpty ? "/" : String(decoding: parent, as: UTF8.self)
    }
}
