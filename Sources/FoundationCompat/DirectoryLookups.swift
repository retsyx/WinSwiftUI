// The directories Foundation finds for an app, spelled the way the disk spells
// them.
//
// On a Mac, `temporaryDirectory`, `urls(for:in:)` and the home directory come
// from the system's own records, in the one spelling the file system uses.
// Windows Foundation builds them from environment variables, `TMP` and `TEMP`
// for the temporary directory and caches, `USERPROFILE` (through the known
// folders' `%USERPROFILE%\...` entries) for Application Support, Documents and
// the rest, and passes on whatever spelling those hold: an 8.3 short name
// (`C:\Users\JOHNSM~1\...`), another case (`C:\USERS\...`), a lower-case
// drive letter. Mac code compares paths as text. A path that went through
// `realpath`, `resolvingSymlinksInPath()` or a Python `Path.resolve()` comes
// back in the disk's spelling, and no longer starts with the directory the
// lookup gave. The standard overlay pins the lookups inside app modules and
// forwards them here, where each result gets the disk's spelling:
//
// - every component the long name, in the case the directory lists it in;
// - the drive letter upper case, as Windows itself writes it;
// - nothing else changed: separators as Foundation gives them, a component
//   that does not exist (and everything after it) as written, and a
//   junction or symbolic link kept, not followed. A Mac's lookups do not
//   resolve links either (`NSTemporaryDirectory()` is under `/var`, a link to
//   `/private/var`); code that needs the final path asks for it.

import Foundation
import WinSDK

/// `path` with every existing component in the spelling its directory lists
/// it in (the long name, in its real case) and an upper-case drive letter.
/// Either separator is accepted; the result has backslashes, and a trailing
/// separator if `path` had one. A relative path, a drive-relative one
/// (`C:name`) and a `\\?\` or `\\.\` name are returned as they are.
public func _wsuCanonicalSpelling(ofPath path: String) -> String {
    let text = _wsuWin32Path(path).replacingOccurrences(of: "/", with: "\\")
    let root: String
    let rest: Substring
    if text.hasPrefix(#"\\"#) {
        if text.hasPrefix(#"\\?\"#) || text.hasPrefix(#"\\.\"#) { return path }
        // \\server\share is the root of a UNC path: the server says how it is spelled.
        let parts = text.dropFirst(2).split(separator: "\\", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2, !parts[0].isEmpty, !parts[1].isEmpty else { return path }
        root = #"\\"# + parts[0] + "\\" + parts[1]
        rest = parts.count > 2 ? parts[2] : ""
    } else {
        let characters = Array(text.prefix(3))
        guard characters.count == 3, characters[0].isASCII, characters[0].isLetter, characters[1] == ":",
              characters[2] == "\\" else { return path }
        root = characters[0].uppercased() + ":"
        rest = text.dropFirst(3)
    }

    let components = rest.split(separator: "\\")
    var result = root
    var found = 0
    for component in components {
        // A wildcard would be read as a pattern, and . or .. are not names a directory lists.
        guard component != ".", component != "..", !component.contains("*"), !component.contains("?"),
              let name = listedName(of: result + "\\" + component) else { break }
        result += "\\" + name
        found += 1
    }
    for component in components.dropFirst(found) { result += "\\" + component }
    // A drive's root keeps its separator: `C:` alone would name the drive's current directory.
    if text.hasSuffix("\\") || (components.isEmpty && !root.hasPrefix(#"\\"#)) { result += "\\" }
    return result
}

/// The name a directory lists the item at `path` under, or nil if it lists
/// none (missing, or a directory this user may not list).
private func listedName(of path: String) -> String? {
    // Past MAX_PATH only the \\?\ form reaches the item.
    var query = path
    if query.utf16.count >= Int(MAX_PATH) {
        query = query.hasPrefix(#"\\"#) ? #"\\?\UNC\"# + query.dropFirst(2) : #"\\?\"# + query
    }
    var data = WIN32_FIND_DATAW()
    let handle = query.withCString(encodedAs: UTF16.self) { FindFirstFileW($0, &data) }
    guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
    FindClose(handle)
    let name = withUnsafeBytes(of: &data.cFileName) { raw -> String in
        let units = raw.bindMemory(to: UInt16.self)
        return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }
    return name.isEmpty ? nil : name
}

/// A directory URL from a lookup, in the disk's spelling.
private func canonical(_ url: URL) -> URL {
    guard url.isFileURL else { return url }
    return URL(fileURLWithPath: _wsuCanonicalSpelling(ofPath: url.path), isDirectory: url.hasDirectoryPath)
}

/// A path string from a lookup, in the disk's spelling, with Foundation's
/// separators and its trailing separator kept as they were.
internal func canonicalPathString(_ path: String) -> String {
    let spelled = _wsuCanonicalSpelling(ofPath: path)
    guard spelled != path else { return path }
    var result = path.contains("\\") || !path.contains("/") ? spelled : spelled.replacingOccurrences(of: "\\", with: "/")
    let trailing = path.hasSuffix("\\") || path.hasSuffix("/")
    if !trailing, result.count > 3, result.hasSuffix("\\") || result.hasSuffix("/") { result.removeLast() }
    return result
}

/// `NSTemporaryDirectory()`, in the disk's spelling and a Mac app's form,
/// with the trailing slash a Mac's has: `/C:/Users/me/AppData/Local/Temp/`.
/// See PathForm.swift.
public func _wsuNSTemporaryDirectory() -> String {
    _wsuMacPath(canonicalPathString(NSTemporaryDirectory()))
}

/// `NSHomeDirectory()`, in the disk's spelling and a Mac app's form:
/// `/C:/Users/me`. See PathForm.swift.
public func _wsuNSHomeDirectory() -> String {
    _wsuMacPath(canonicalPathString(NSHomeDirectory()))
}

extension FileManager {
    /// `temporaryDirectory`, in the disk's spelling.
    public var _wsuTemporaryDirectory: URL {
        canonical(temporaryDirectory)
    }

    /// `homeDirectoryForCurrentUser`, in the disk's spelling.
    public var _wsuHomeDirectoryForCurrentUser: URL {
        canonical(homeDirectoryForCurrentUser)
    }

    /// `homeDirectory(forUser:)`, in the disk's spelling.
    public func _wsuHomeDirectory(forUser userName: String) -> URL? {
        homeDirectory(forUser: userName).map(canonical)
    }

    /// `urls(for:in:)`, each in the disk's spelling.
    public func _wsuURLs(for directory: SearchPathDirectory, in domainMask: SearchPathDomainMask) -> [URL] {
        urls(for: directory, in: domainMask).map(canonical)
    }

    /// `url(for:in:appropriateFor:create:)`, in the disk's spelling.
    public func _wsuURL(
        for directory: SearchPathDirectory, in domain: SearchPathDomainMask, appropriateFor url: URL?, create shouldCreate: Bool
    ) throws -> URL {
        canonical(try self.url(for: directory, in: domain, appropriateFor: url, create: shouldCreate))
    }
}
