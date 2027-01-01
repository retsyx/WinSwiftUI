// Moving and removing an item that Windows refuses for a moment:
// Docs/mac-file-semantics.md, "Refused for a moment".
//
// A Mac never refuses to move or remove an item because another process has
// it open. Windows does while a handle somebody holds does not share
// deletion (the search indexer, a virus scanner, a process whose working
// directory it is), and refuses to rename a folder while anything inside it
// is open. WSUDarwin's `rename`, `renameat`, `unlinkat`, `unlink` and `rmdir`
// try such a refusal again for about two seconds (Sources/Darwin/
// Refusals.swift); so do Foundation's `moveItem` and `removeItem` as the
// standard overlay pins them, and `replaceItemAt`.
//
// Foundation reports both kinds of refusal alike, as "no permission"
// (NSCocoaErrorDomain 513 over Win32 error 5 or 32; measured,
// Scripts/held-item-probe.swift), with the path of the item it could not
// move or remove: the whole path for the item it was given, the name alone
// for an item inside a folder it removes. The item is then looked at the way
// WSUDarwin looks at its own failures: one the access control lists refuse
// to delete is a refusal for good, and the error is thrown at once.

extension FileManager {
    /// Foundation's `removeItem(atPath:)`, tried again while Windows refuses for a moment.
    internal func removeItemTryingAgain(atPath path: String) throws {
        try Self.requireListing(below: path)
        try _wsuRetryingMomentaryRefusals({ try removeItem(atPath: path) }) {
            Self.removalRefusalIsMomentary($0, of: path)
        }
    }

    /// Foundation's `removeItem(at:)`, tried again while Windows refuses for a moment.
    internal func removeItemTryingAgain(at url: URL) throws {
        if url.isFileURL { try Self.requireListing(below: url.path) }
        try _wsuRetryingMomentaryRefusals({ try removeItem(at: url) }) {
            url.isFileURL && Self.removalRefusalIsMomentary($0, of: url.path)
        }
    }

    /// Foundation's `moveItem(atPath:toPath:)`, tried again while Windows refuses for a moment.
    internal func moveItemTryingAgain(atPath source: String, toPath destination: String) throws {
        if Self.respells(source, as: destination) { return try Self.respell(source, as: destination) }
        do {
            try _wsuRetryingMomentaryRefusals({ try moveItem(atPath: source, toPath: destination) }) {
                Self.refusedPath(in: $0) != nil && _wsuRenameIsMomentary(source, to: destination)
            }
        } catch { throw Self.explained(error, movingTo: destination) }
    }

    /// Foundation's `moveItem(at:to:)`, tried again while Windows refuses for a moment.
    internal func moveItemTryingAgain(at source: URL, to destination: URL) throws {
        let isLocal = source.isFileURL && destination.isFileURL
        if isLocal, Self.respells(source.path, as: destination.path) { return try Self.respell(source.path, as: destination.path) }
        do {
            try _wsuRetryingMomentaryRefusals({ try moveItem(at: source, to: destination) }) {
                isLocal && Self.refusedPath(in: $0) != nil && _wsuRenameIsMomentary(source.path, to: destination.path)
            }
        } catch { throw isLocal ? Self.explained(error, movingTo: destination.path) : error }
    }

    // MARK: What Foundation gets wrong besides

    /// Whether a move gives an item in its own folder its own name in other
    /// capitals. Foundation takes the item itself for one in the way.
    private static func respells(_ source: String, as destination: String) -> Bool {
        let from = NSString(string: source), to = NSString(string: destination)
        return from.lastPathComponent != to.lastPathComponent
            && from.lastPathComponent.lowercased() == to.lastPathComponent.lowercased()
            && from.deletingLastPathComponent.lowercased() == to.deletingLastPathComponent.lowercased()
    }

    /// The rename itself, which replaces nothing: in a folder that tells
    /// capitals apart another item can have the name.
    private static func respell(_ source: String, as destination: String) throws {
        guard renamex_np(source, destination, UInt32(RENAME_EXCL)) != 0 else { return }
        let failure = failure(WSUDarwin.errno, path: source)
        throw CocoaError(failure.code, userInfo: failure.userInfo.merging([
            "NSSourceFilePathErrorKey": source, "NSDestinationFilePath": destination,
        ]) { current, _ in current })
    }

    /// Foundation's error for a move, saying what happened: where something
    /// has the destination's name it says "unknown", over a Win32 error of 0,
    /// and a Mac says that the file exists.
    private static func explained(_ error: any Error, movingTo destination: String) -> any Error {
        var info = WSUDarwin.stat()
        guard let cocoa = error as? CocoaError, cocoa.code == .fileWriteUnknown, lstat(destination, &info) == 0 else { return error }
        var userInfo = cocoa.userInfo
        userInfo[NSUnderlyingErrorKey] = NSError(domain: NSPOSIXErrorDomain, code: Int(WSUDarwin.EEXIST))
        return CocoaError(.fileWriteFileExists, userInfo: userInfo)
    }

    /// Throws for a folder at or below `path` that holds something and may
    /// not be listed, before anything is removed. A Mac stops at such a
    /// folder; Windows Foundation tries to remove it for ever, because it
    /// finds nothing in it to remove and cannot remove it as it is not empty.
    private static func requireListing(below path: String) throws {
        var info = WSUDarwin.stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return }
        var pending = [path]
        while let folder = pending.popLast() {
            switch FolderEntry.entries(ofFolderAtPath: folder) {
            case .success(let entries):
                for entry in entries where entry.isDirectory && !entry.isLink { pending.append(folder + "/" + entry.name) }
            case .failure(let failure):
                // An empty one can go all the same. What else is the matter Foundation says.
                guard failure.isRefusal, WSUDarwin.rmdir(folder) != 0, lstat(folder, &info) == 0 else { continue }
                throw Self.failure(WSUDarwin.EACCES, path: folder)
            }
        }
    }

    /// The path a refusal of Foundation's names, if `error` is one: "no
    /// permission", or the file being locked. Empty when it names none.
    private static func refusedPath(in error: any Error) -> String? {
        guard let cocoa = error as? CocoaError, cocoa.code == .fileWriteNoPermission || cocoa.code == .fileLocking else {
            return nil
        }
        return (cocoa.userInfo[NSFilePathErrorKey] as? String) ?? (cocoa.userInfo[NSURLErrorKey] as? URL)?.path ?? ""
    }

    /// Whether Foundation's refusal to remove `item`, or something inside it,
    /// is momentary.
    private static func removalRefusalIsMomentary(_ error: any Error, of item: String) -> Bool {
        guard let refused = refusedPath(in: error) else { return false }
        if refused.isEmpty || isAbsolute(refused) { return _wsuRemovalIsMomentary(refused.isEmpty ? item : refused) }
        // An item inside a folder, by its name alone: every item of that name
        // below the folder is looked at, and one the lists refuse makes the
        // refusal final.
        let folder = URL(fileURLWithPath: _wsuFileSystemPath(item), isDirectory: true)
        guard let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return true }
        var looked = 0
        while let entry = entries.nextObject() as? URL, looked < 100_000 {
            looked += 1
            if entry.lastPathComponent == refused, !_wsuRemovalIsMomentary(entry.path) { return false }
        }
        return true
    }

    /// Whether a path is absolute: a drive path in either form, or a UNC path.
    private static func isAbsolute(_ path: String) -> Bool {
        let units = Array(_wsuWindowsPath(path).utf8.prefix(3))
        guard units.count >= 2 else { return false }
        let separators: [UInt8] = [UInt8(ascii: "/"), UInt8(ascii: "\\")]
        if separators.contains(units[0]) { return separators.contains(units[1]) }
        return units.count == 3 && units[1] == UInt8(ascii: ":") && separators.contains(units[2])
    }
}
