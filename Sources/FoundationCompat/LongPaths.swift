// Paths past MAX_PATH: Docs/mac-file-semantics.md, "Long paths".
//
// A Mac takes a path of up to 1024 characters. Win32 takes 259 unless the
// machine's `LongPathsEnabled` is on, and on most machines it is not. The
// shim's own calls to Win32 and the native API take the extended-length
// form (`_wsuExtendedPath`, WSUDarwin), which reaches past that. Windows
// Foundation does too for most of its members (measured:
// Scripts/longpath-probe.swift), and not for these, which the standard
// overlay pins in app modules:
//
// - `URL.resourceValues(forKeys:)`: throws "no such file" (Win32 error 3)
//   past MAX_PATH. Given the item's extended-length path as a URL, it
//   answers. That URL is used for a path of `extendedFrom` characters or
//   more, and the path as given for a shorter one, so that a key that gives
//   back a path or a URL (`.pathKey`, `.parentDirectoryURLKey`) gives what it
//   gave before; for a long path those give the extended form.
// - `FileManager.enumerator(atPath:)`: lists what is past MAX_PATH below the
//   folder, but does not descend into it. `enumerator(at:...)` and
//   `subpathsOfDirectory(atPath:)` do, so the paths are listed through the
//   first.
// - `FileHandle(forReadingFrom:)`, `(forWritingTo:)` and `(forUpdating:)`:
//   "no such file" past MAX_PATH. They open through WSUDarwin's `open`
//   (FileHandleOpening.swift), which takes the extended-length form.

import WinSDK

/// Paths of this many UTF-16 units or more are given to Windows Foundation's
/// members that fail past MAX_PATH in the extended-length form: MAX_PATH less
/// the twelve characters Win32 keeps for a file's name below a directory.
private let extendedFrom = Int(MAX_PATH) - 12

/// The URL to give a member of Windows Foundation that fails past MAX_PATH:
/// for a long file URL its extended-length path, and nil otherwise.
private func extendedURL(_ url: URL) -> URL? {
    guard url.isFileURL else { return nil }
    let path = url.path
    guard path.utf16.count >= extendedFrom else { return nil }
    let extended = _wsuExtendedPath(path)
    guard extended.hasPrefix(#"\\?\"#) else { return nil }
    return URL(fileURLWithPath: extended, isDirectory: url.hasDirectoryPath)
}

extension URL {
    /// `resourceValues(forKeys:)` past MAX_PATH too, through the item's
    /// extended-length path. An error names the URL as it was given.
    internal func _wsuLongResourceValues(forKeys keys: Set<URLResourceKey>) throws -> URLResourceValues {
        guard let extended = extendedURL(self) else { return try resourceValues(forKeys: keys) }
        do {
            return try extended.resourceValues(forKeys: keys)
        } catch let error as CocoaError {
            var userInfo = error.userInfo
            if userInfo[NSURLErrorKey] != nil { userInfo[NSURLErrorKey] = self }
            if userInfo[NSFilePathErrorKey] != nil { userInfo[NSFilePathErrorKey] = path }
            throw CocoaError(error.code, userInfo: userInfo)
        }
    }
}

extension FileManager {
    /// `enumerator(atPath:)`, which lists the folder's items at any depth
    /// and length: each by its path relative to the folder, components
    /// separated by `/` as on a Mac (Windows Foundation's own separates them
    /// by `\`). Nil where Foundation's `enumerator(at:...)` gives nil.
    internal func _wsuLongEnumerator(atPath path: String) -> DirectoryEnumerator? {
        let root = URL(fileURLWithPath: path, isDirectory: true)
        guard let inner = _wsuSteadyEnumerator(at: root, includingPropertiesForKeys: nil, options: [], errorHandler: nil) else { return nil }
        return RelativePathEnumerator(root: root, inner: inner, manager: self)
    }
}

/// The items below a folder by relative path, read from an enumerator of URLs.
private final class RelativePathEnumerator: FileManager.DirectoryEnumerator {
    private let root: URL
    private let rootComponents: Int
    private let inner: FileManager.DirectoryEnumerator
    private let manager: FileManager
    private var current: URL?

    init(root: URL, inner: FileManager.DirectoryEnumerator, manager: FileManager) {
        self.root = root
        rootComponents = root.pathComponents.count
        self.inner = inner
        self.manager = manager
        super.init()
    }

    override func nextObject() -> Any? {
        guard let url = inner.nextObject() as? URL else {
            current = nil
            return nil
        }
        current = url
        return url.pathComponents.dropFirst(rootComponents).joined(separator: "/")
    }

    override var fileAttributes: [FileAttributeKey: Any]? {
        current.flatMap { try? manager.attributesOfItem(atPath: $0.path) }
    }

    override var directoryAttributes: [FileAttributeKey: Any]? {
        try? manager.attributesOfItem(atPath: root.path)
    }

    override var level: Int { inner.level }

    override func skipDescendants() { inner.skipDescendants() }
}
