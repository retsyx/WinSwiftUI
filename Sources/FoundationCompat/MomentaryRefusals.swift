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
        try _wsuRetryingMomentaryRefusals({ try removeItem(atPath: path) }) {
            Self.removalRefusalIsMomentary($0, of: path)
        }
    }

    /// Foundation's `removeItem(at:)`, tried again while Windows refuses for a moment.
    internal func removeItemTryingAgain(at url: URL) throws {
        try _wsuRetryingMomentaryRefusals({ try removeItem(at: url) }) {
            url.isFileURL && Self.removalRefusalIsMomentary($0, of: url.path)
        }
    }

    /// Foundation's `moveItem(atPath:toPath:)`, tried again while Windows refuses for a moment.
    internal func moveItemTryingAgain(atPath source: String, toPath destination: String) throws {
        try _wsuRetryingMomentaryRefusals({ try moveItem(atPath: source, toPath: destination) }) {
            Self.refusedPath(in: $0) != nil && _wsuRenameIsMomentary(source, to: destination)
        }
    }

    /// Foundation's `moveItem(at:to:)`, tried again while Windows refuses for a moment.
    internal func moveItemTryingAgain(at source: URL, to destination: URL) throws {
        try _wsuRetryingMomentaryRefusals({ try moveItem(at: source, to: destination) }) {
            source.isFileURL && destination.isFileURL && Self.refusedPath(in: $0) != nil
                && _wsuRenameIsMomentary(source.path, to: destination.path)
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
