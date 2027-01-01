import WinSDK

// A folder's contents as URLs, while the folder changes: Docs/mac-file-semantics.md,
// "Listing a folder that is changing".
//
// Windows Foundation's `contentsOfDirectory(at:includingPropertiesForKeys:options:)`
// throws ("The file doesn't exist", or "You don't have permission") when an
// entry is renamed or removed while it lists the folder, about one listing in
// ten while another thread creates, renames and removes a file in it
// (measured). A Mac lists a snapshot of the names and fails only when the
// folder itself cannot be read; LAD's agent bridge lists its requests folder
// while the agent server renames a request into it, and stopped on the error.
// Its `contentsOfDirectory(atPath:)`, which lists names alone, never failed so.
//
// Its `enumerator(at:includingPropertiesForKeys:options:errorHandler:)` has
// the same fault: it looks at each item again after it has listed it, and
// tells the error handler, or without one ends early, where a Mac's goes on.
// `_wsuSteadyEnumerator` goes on past an item that went.

extension FileManager {
    /// `contentsOfDirectory(at:includingPropertiesForKeys:options:)`: the
    /// names in the folder, each a URL of the folder, a directory's with a
    /// directory's path. An entry that goes while the folder is listed is
    /// listed, or not, as it was found; it is no failure. The keys are not
    /// fetched ahead: a URL's resource values are read when asked for, as
    /// they would be anyway. Hidden files are those whose names begin with a
    /// dot, as on a Mac, and those Windows marks hidden (Windows Foundation
    /// skips only the latter). Options this does not take
    /// (`.producesRelativePathURLs`, `.includesDirectoriesPostOrder`), a URL
    /// that is not a file URL, and a folder that cannot be listed go to
    /// Foundation's own, so its errors are Foundation's.
    func _wsuListedContents(of url: URL, includingPropertiesForKeys keys: [URLResourceKey]?,
                            options mask: DirectoryEnumerationOptions) throws -> [URL] {
        // Neither descends: the listing is of one folder.
        let taken: DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants]
        guard url.isFileURL, mask.subtracting(taken).isEmpty, let names = try? contentsOfDirectory(atPath: url.path) else {
            return try contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
        }
        var result: [URL] = []
        result.reserveCapacity(names.count)
        for name in names {
            let attributes = _wsuExtendedPath((url.path as NSString).appendingPathComponent(name))
                .withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
            let known = attributes != INVALID_FILE_ATTRIBUTES
            if mask.contains(.skipsHiddenFiles),
               name.hasPrefix(".") || (known && attributes & DWORD(FILE_ATTRIBUTE_HIDDEN) != 0) {
                continue
            }
            let isDirectory = known && attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
            result.append(url.appendingPathComponent(name, isDirectory: isDirectory))
        }
        return result
    }

    /// Foundation's `enumerator(at:includingPropertiesForKeys:options:errorHandler:)`,
    /// which goes on past an item that went after it was listed, without
    /// telling the handler: on a Mac there is no error to tell. Without a
    /// handler it goes on past every error, as Apple documents for nil.
    ///
    /// Foundation reports an item other than the folder when it looks for an
    /// item it listed and finds none, `fileExists(atPath:)` saying no. That is
    /// an item that went, or was going (a file being deleted cannot be looked
    /// at), and is passed over. It is also an item that is there and that
    /// Foundation cannot look at: a folder nobody may list, and a name that
    /// Windows reads as another when it is not spelled out (`x.`, `x `,
    /// `NUL`). Such an item is told to the handler, as a Mac tells of a folder
    /// it may not read (`.fileReadNoPermission`): an app that counts what a
    /// folder holds, to limit what a program writes there, must hear that
    /// there is something it could not count, or a program hides what it
    /// writes behind one. Which of the two it is, is asked of the item's
    /// folder by the item's exact name (`isStillThere`), once: a name that
    /// went and came back meanwhile is a file that can be looked at, and
    /// Foundation's atomic writes make every temporary file of a thread under
    /// one name, so in a folder written to that way a name goes and comes
    /// back all the time.
    internal func _wsuSteadyEnumerator(
        at folder: URL, includingPropertiesForKeys keys: [URLResourceKey]?, options mask: DirectoryEnumerationOptions,
        errorHandler handler: ((URL, any Error) -> Bool)?
    ) -> DirectoryEnumerator? {
        func spelled(_ url: URL) -> String {
            var path = url.standardizedFileURL.path
            while path.count > 3, path.hasSuffix("/") { path.removeLast() }
            return path.lowercased()
        }
        let root = spelled(folder)
        return enumerator(at: folder, includingPropertiesForKeys: keys, options: mask) { item, error in
            // The folder asked for is not an item that went: its failure is the caller's to hear.
            if spelled(item) == root { return handler?(item, error) ?? true }
            guard FileManager.isStillThere(item) else { return true }
            let refusal = CocoaError(.fileReadNoPermission, userInfo: [NSURLErrorKey: item, NSFilePathErrorKey: item.path])
            return handler?(item, refusal) ?? true
        }
    }

    /// Whether an item Foundation could not look at is in its folder under
    /// exactly its name: asked by the extended-length form of the path,
    /// which Windows does not rewrite, and of the attributes alone, which the
    /// item's folder gives whatever the item's own list refuses. An item that
    /// is being deleted is refused this too, and is not there.
    private static func isStillThere(_ item: URL) -> Bool {
        var path = item.path
        while path.count > 3, path.hasSuffix("/") { path.removeLast() }
        let exact = #"\\?\"# + _wsuWindowsPath(path).backslashed
        return exact.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) } != INVALID_FILE_ATTRIBUTES
    }
}
