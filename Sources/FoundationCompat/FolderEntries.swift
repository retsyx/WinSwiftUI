// What is in a folder, and below it, as Windows lists it:
// Docs/mac-file-semantics.md, "Listing a folder that is changing" and
// "An item that may not be read".

import WinSDK

/// An entry of a folder, as Windows lists it: no entry is opened, so one
/// that may not be read is listed like any other.
internal struct FolderEntry {
    /// The name as the disk keeps it.
    var name: String
    /// A directory, or a link to one.
    var isDirectory: Bool
    /// A symbolic link or a junction: what is below it is another folder's.
    var isLink: Bool
    /// Whether Windows marks it hidden.
    var isMarkedHidden: Bool

    /// Whether listings that skip hidden files skip it: a Mac hides names
    /// that begin with a dot.
    var isHidden: Bool { isMarkedHidden || name.hasPrefix(".") }

    private init(_ data: WIN32_FIND_DATAW) {
        name = withUnsafeBytes(of: data.cFileName) { buffer in
            String(decoding: buffer.bindMemory(to: UInt16.self).prefix(while: { $0 != 0 }), as: UTF16.self)
        }
        isDirectory = data.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
        // `IsReparseTagNameSurrogate`: the tag says the item stands for another.
        isLink = data.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 && data.dwReserved0 & 0x2000_0000 != 0
        isMarkedHidden = data.dwFileAttributes & DWORD(FILE_ATTRIBUTE_HIDDEN) != 0
    }

    /// Why a folder could not be listed.
    struct Failure: Error {
        var code: DWORD
        /// It may not be listed.
        var isRefusal: Bool { code == DWORD(ERROR_ACCESS_DENIED) }
        var isMissing: Bool { code == DWORD(ERROR_FILE_NOT_FOUND) || code == DWORD(ERROR_PATH_NOT_FOUND) }
        /// Something else than a folder is there.
        var isNoFolder: Bool { code == DWORD(ERROR_DIRECTORY) }

        /// The error Foundation throws for it.
        func cocoaError(at url: URL) -> CocoaError {
            let number = isRefusal ? WSUDarwin.EACCES : isMissing ? WSUDarwin.ENOENT : isNoFolder ? WSUDarwin.ENOTDIR : WSUDarwin.EIO
            return CocoaError(isRefusal ? .fileReadNoPermission : isMissing ? .fileReadNoSuchFile : .fileReadUnknown, userInfo: [
                NSURLErrorKey: url, NSFilePathErrorKey: url.path,
                NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(number)),
            ])
        }
    }

    /// The entries of the folder at `path` at this moment.
    static func entries(ofFolderAtPath path: String) -> Result<[FolderEntry], Failure> {
        let folder = _wsuExtendedPath(path)
        var data = WIN32_FIND_DATAW()
        let search = find(folder.hasSuffix("\\") || folder.hasSuffix("/") ? folder + "*" : folder + "\\*", into: &data)
        guard let search else {
            let code = GetLastError()
            // The root of an empty drive, which has no entry for itself.
            return code == DWORD(ERROR_FILE_NOT_FOUND) ? .success([]) : .failure(Failure(code: code))
        }
        defer { FindClose(search) }
        var entries: [FolderEntry] = []
        repeat {
            let entry = FolderEntry(data)
            if entry.name != ".", entry.name != ".." { entries.append(entry) }
        } while FindNextFileW(search, &data)
        let code = GetLastError()
        return code == DWORD(ERROR_NO_MORE_FILES) ? .success(entries) : .failure(Failure(code: code))
    }

    /// The entry that the item at `path` is in its folder. Nil where there is
    /// none, for the root of a volume, and where the folder may not be listed.
    static func entry(ofItemAtPath path: String) -> FolderEntry? {
        var item = _wsuExtendedPath(path)
        while item.hasSuffix("\\") || item.hasSuffix("/") { item.removeLast() }
        // No name has these; the search would take them for others.
        guard !item.isEmpty, !item.dropFirst(4).contains(where: { $0 == "*" || $0 == "?" }) else { return nil }
        var data = WIN32_FIND_DATAW()
        guard let search = find(item, into: &data) else { return nil }
        FindClose(search)
        return FolderEntry(data)
    }

    /// Whether the item at `path` is a folder, and not a link to one. It asks
    /// for nothing else, so it is quick for an item that may not be read too.
    static func isFolder(_ path: String) -> Bool {
        let attributes = _wsuExtendedPath(path).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        return attributes != INVALID_FILE_ATTRIBUTES && attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
            && attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0
    }

    private static func find(_ pattern: String, into data: inout WIN32_FIND_DATAW) -> HANDLE? {
        let search = pattern.withCString(encodedAs: UTF16.self) {
            FindFirstFileExW($0, FindExInfoBasic, &data, FindExSearchNameMatch, nil, DWORD(FIND_FIRST_EX_LARGE_FETCH))
        }
        return search == INVALID_HANDLE_VALUE ? nil : search
    }
}

/// The items below a folder, as a Mac's enumerator gives them: a folder is
/// listed when the enumeration goes on past it, so what was done to it
/// meanwhile counts, and an item that went since is no error.
///
/// Windows Foundation's own enumerator looks at every item once more before
/// it gives it, by opening it for reading: it ends early, or tells the
/// handler, when one went, and never gives one that may not be read.
internal final class FolderEnumerator: FileManager.DirectoryEnumerator {
    private struct Item {
        var url: URL
        var level: Int
        /// Whether what is below it is still to be listed.
        var descends: Bool
    }

    /// What was listed and not given yet, the next last.
    private var waiting: [Item] = []
    /// The item given last; before the first, the folder asked for.
    private var current: Item?
    private let options: FileManager.DirectoryEnumerationOptions
    private let handler: ((URL, any Error) -> Bool)?

    /// The options that change neither the form nor the order of what is given.
    static let options: FileManager.DirectoryEnumerationOptions = [
        .skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants,
    ]

    init(folder: URL, options: FileManager.DirectoryEnumerationOptions, errorHandler: ((URL, any Error) -> Bool)?) {
        self.options = options
        handler = errorHandler
        current = Item(url: URL(fileURLWithPath: folder.path, isDirectory: true), level: 0, descends: true)
        super.init()
    }

    override func nextObject() -> Any? {
        if let folder = current, folder.descends {
            switch FolderEntry.entries(ofFolderAtPath: folder.url.path) {
            case .success(let entries):
                for entry in entries.reversed() where !(options.contains(.skipsHiddenFiles) && entry.isHidden) {
                    waiting.append(Item(
                        url: folder.url.appendingPathComponent(entry.name, isDirectory: entry.isDirectory),
                        level: folder.level + 1, descends: descends(entry)))
                }
            case .failure(let failure):
                guard folder.level == 0 || isStillRefused(failure, folder.url) else { break }
                guard handler?(folder.url, failure.cocoaError(at: folder.url)) ?? true else {
                    waiting = []
                    break
                }
            }
        }
        current = waiting.popLast()
        return current?.url
    }

    private func descends(_ entry: FolderEntry) -> Bool {
        guard entry.isDirectory, !entry.isLink, !options.contains(.skipsSubdirectoryDescendants) else { return false }
        return !options.contains(.skipsPackageDescendants) || _wsuDirectoryType(named: entry.name)?.conforms(to: .package) != true
    }

    /// Whether a folder that was listed in its own folder is there and may
    /// not be listed itself. One that is going is refused too.
    private func isStillRefused(_ failure: FolderEntry.Failure, _ folder: URL) -> Bool {
        guard !failure.isMissing, !failure.isNoFolder else { return false }
        var info = WSUDarwin.stat()
        return lstat(folder.path, &info) == 0
    }

    override var level: Int { current?.level ?? 0 }

    override func skipDescendants() { current?.descends = false }
}
