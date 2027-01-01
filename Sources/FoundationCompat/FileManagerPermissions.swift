// `FileManager` and POSIX permissions: Docs/darwin-descriptors.md,
// "Ownership and permissions".
//
// Windows Foundation takes `.posixPermissions` for the read-only attribute
// and nothing else: a folder created with `0o700` gets the access control
// list of the folder it is in, and `attributesOfItem` reports every folder
// as `0o700`, every file as `0o600` and every owner as 0, whatever the lists
// say. Mac code makes its private folders and files through `FileManager`
// and trusts those answers. The standard overlay pins the members below
// inside app modules and forwards them here, where a mode becomes a real
// access control list through WSUDarwin and is read back from one.
//
// The rule is the one for `open` and `mkdirat`: a mode with no group or
// other bits gives an explicit, protected list for the user, the system
// account and administrators; any other mode leaves the item with the list
// its folder passes on. A call that carries no mode goes to Foundation
// unchanged: on a Mac it would follow the process's umask, which here is
// "inherit".
//
// A mode with bits for the group or for others cannot be read back from a
// list: the item keeps its folder's, which says who may reach the folder,
// not what was asked (`0o444` in a private folder reads as `0o600`, and
// `0o644` in a folder others may write as `0o666`). Mac code sets such a
// mode and expects to read it again. So a mode set through `FileManager` is
// remembered on the item when the lists say otherwise, in an extended
// attribute of this layer's, with the mode the lists gave at that moment;
// `attributesOfItem` reports the mode that was asked for as long as the
// lists still give that same mode, and what they give once they do not.
// `lstat` and `fstat` report what the lists give, always.

extension FileManager {
    /// `createDirectory(atPath:withIntermediateDirectories:attributes:)`.
    ///
    /// A directory asked for with a private mode is private from the moment
    /// it exists: the list is given at creation, not set afterwards.
    ///
    /// With intermediate directories: Apple documents the attributes as those
    /// "for the new directory and any newly created intermediate
    /// directories", so on a Mac every directory the call creates gets the
    /// mode, and directories that were already there are left as they are.
    /// The same is done here. If the directory itself already exists, the
    /// call succeeds and changes nothing.
    public func _wsuCreateDirectory(
        atPath path: String, withIntermediateDirectories createIntermediates: Bool, attributes: [FileAttributeKey: Any]?
    ) throws {
        // A path in POSIX drive form, `/c/Users/...`, is accepted: see ProcessPaths.swift.
        let path = _wsuWindowsPath(path)
        guard let mode = Self.mode(in: attributes) else {
            return try _wsuSayingTooLongANameIsOne(path) {
                try createDirectory(atPath: path, withIntermediateDirectories: createIntermediates, attributes: attributes)
            }
        }

        // The directories to make, outermost first.
        var wanted = [path]
        if createIntermediates {
            var isDirectory: ObjCBool = false
            if _wsuIsThere(atPath: path, isDirectory: &isDirectory) {
                if isDirectory.boolValue { return }
                throw Self.failure(WSUDarwin.EEXIST, path: path)
            }
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty, parent != wanted[0], !_wsuIsThere(atPath: parent) {
                wanted.insert(parent, at: 0)
                parent = (parent as NSString).deletingLastPathComponent
            }
        }

        var created: [String] = []
        for directory in wanted {
            if mkdirat(AT_FDCWD, directory, mode) == 0 {
                created.append(directory)
                continue
            }
            let reason = WSUDarwin.errno
            // Made by somebody else in the meantime: as good as found.
            var isDirectory: ObjCBool = false
            if createIntermediates, reason == WSUDarwin.EEXIST, _wsuIsThere(atPath: directory, isDirectory: &isDirectory),
               isDirectory.boolValue {
                continue
            }
            throw Self.failure(reason, path: directory)
        }

        for directory in created { rememberMode(mode, ofItemAtPath: directory) }
        // Whatever else was asked for (dates, say) is Foundation's to set.
        let rest = Self.withoutMode(attributes)
        if !rest.isEmpty {
            for directory in created { try setAttributes(rest, ofItemAtPath: directory) }
        }
    }

    /// `createDirectory(at:withIntermediateDirectories:attributes:)`.
    public func _wsuCreateDirectory(
        at url: URL, withIntermediateDirectories createIntermediates: Bool, attributes: [FileAttributeKey: Any]?
    ) throws {
        // The URL's path with its own names: a `\` in one is the name's (NamePaths.swift).
        let path = url._wsuPath
        guard url.isFileURL, Self.mode(in: attributes) != nil || _wsuWindowsPath(path) != url.path else {
            return try _wsuSayingTooLongANameIsOne(path) {
                try createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
            }
        }
        try _wsuCreateDirectory(atPath: path, withIntermediateDirectories: createIntermediates, attributes: attributes)
    }

    /// `createFile(atPath:contents:attributes:)`.
    ///
    /// With a mode, the contents are written to a new file beside the
    /// destination, created with the list the mode stands for, and that file
    /// is then renamed over the destination. So the contents are never in a
    /// file more open than was asked for, and the destination changes in one
    /// step, as it does when Foundation writes atomically.
    public func _wsuCreateFile(atPath path: String, contents data: Data?, attributes: [FileAttributeKey: Any]?) -> Bool {
        // A path in POSIX drive form, `/c/Users/...`, is accepted: see ProcessPaths.swift.
        let path = _wsuWindowsPath(path)
        guard let mode = Self.mode(in: attributes) else {
            return createFile(atPath: path, contents: data, attributes: attributes)
        }
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty else { return false }
        let temporary = ((path as NSString).deletingLastPathComponent as NSString)
            .appendingPathComponent(".\(name).\(UUID().uuidString).wsu-new")

        let descriptor = WSUDarwin.open(
            temporary, WSUDarwin.O_WRONLY | WSUDarwin.O_CREAT | WSUDarwin.O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard descriptor >= 0 else { return false }
        var written = true
        (data ?? Data()).withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = WSUDarwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                guard count > 0 else {
                    written = false
                    return
                }
                offset += count
            }
        }
        WSUDarwin.close(descriptor)
        guard written, WSUDarwin.rename(temporary, path) == 0 else {
            unlinkat(AT_FDCWD, temporary, 0)
            return false
        }
        rememberMode(mode, ofItemAtPath: path)
        let rest = Self.withoutMode(attributes)
        if !rest.isEmpty {
            do { try setAttributes(rest, ofItemAtPath: path) } catch { return false }
        }
        return true
    }

    /// `setAttributes(_:ofItemAtPath:)`. A mode among the attributes changes
    /// the item's access control list, as `chmod` changes its bits on a Mac.
    public func _wsuSetAttributes(_ attributes: [FileAttributeKey: Any], ofItemAtPath path: String) throws {
        // A path in POSIX drive form, `/c/Users/...`, is accepted: see ProcessPaths.swift.
        let path = _wsuWindowsPath(path)
        guard let mode = Self.mode(in: attributes) else { return try setAttributesWithoutMode(attributes, ofItemAtPath: path) }
        // The rest first: a mode that takes the owner's right to write away
        // would take away the right to set a date as well.
        let rest = Self.withoutMode(attributes)
        if !rest.isEmpty { try setAttributesWithoutMode(rest, ofItemAtPath: path) }
        guard _wsuChangeMode(ofItemAtPath: path, to: mode) == 0 else {
            throw Self.failure(WSUDarwin.errno, path: path, reading: WSUDarwin.errno == WSUDarwin.ENOENT)
        }
        rememberMode(mode, ofItemAtPath: path)
    }

    /// Foundation's `setAttributes(_:ofItemAtPath:)`, with the dates set here
    /// where it fails: it leaves a creation date alone and says nothing, and
    /// it opens the item for reading, which a Mac does not ask of an owner who
    /// sets a date.
    private func setAttributesWithoutMode(_ attributes: [FileAttributeKey: Any], ofItemAtPath path: String) throws {
        let created = (attributes[.creationDate] as? Date).map(Self.ticks), modified = (attributes[.modificationDate] as? Date).map(Self.ticks)
        do { try setAttributes(attributes, ofItemAtPath: path) } catch {
            guard let code = (error as? CocoaError)?.code, code == .fileReadNoPermission || code == .fileWriteNoPermission,
                  modified != nil, Self.setTimes(ofItemAtPath: path, created: created, modified: modified)
            else { throw error }
            let rest = attributes.filter { $0.key != .modificationDate && $0.key != .creationDate }
            if !rest.isEmpty { try setAttributes(rest, ofItemAtPath: path) }
            return
        }
        if created != nil, !Self.setTimes(ofItemAtPath: path, created: created, modified: nil) {
            throw Self.failure(WSUDarwin.EACCES, path: path)
        }
    }

    /// `attributesOfItem(atPath:)`.
    ///
    /// The permissions, the owner and the group are the ones `lstat` reports:
    /// computed from the item's security descriptor, never assumed; but a
    /// mode set through `FileManager` that the lists could not say is the
    /// one reported, while the lists give what they gave then (above). The file
    /// number and the link count are `lstat`'s too, so that an identity taken
    /// from here agrees with one taken from `stat`. Foundation's own file
    /// number keeps only the low half of the system's. Everything else is
    /// Foundation's. As on a Mac, a final symbolic link is not followed.
    ///
    /// Foundation opens the item for reading, and throws for one that may not
    /// be read or that somebody holds without sharing it. A Mac asks the
    /// folder's permission only, so what such an item is comes from `lstat`.
    public func _wsuAttributesOfItem(atPath path: String) throws -> [FileAttributeKey: Any] {
        // A path in POSIX drive form, `/c/Users/...`, is accepted: see ProcessPaths.swift.
        let path = _wsuWindowsPath(path)
        var info = WSUDarwin.stat()
        let isKnown = lstat(path, &info) == 0
        var result: [FileAttributeKey: Any]
        do { result = try attributesOfItem(atPath: path) } catch {
            guard isKnown else { throw error }
            result = Self.attributes(info)
        }
        if isKnown {
            let computed = info.st_mode & 0o7777
            result[.posixPermissions] = NSNumber(value: Self.modeRecord(ofItemAtPath: path).flatMap { $0.computed == computed ? $0.asked : nil } ?? computed)
            result[.ownerAccountID] = NSNumber(value: info.st_uid)
            result[.groupOwnerAccountID] = NSNumber(value: info.st_gid)
            result[.systemFileNumber] = NSNumber(value: info.st_ino)
            result[.referenceCount] = NSNumber(value: info.st_nlink)
        } else {
            // What cannot be read is not reported as private or as anybody's.
            result[.posixPermissions] = NSNumber(value: 0o777 as mode_t)
            result[.ownerAccountID] = nil
            result[.groupOwnerAccountID] = nil
        }
        return result
    }

    /// What Foundation's `attributesOfItem(atPath:)` says besides the
    /// permissions and the owner, from `lstat`.
    private static func attributes(_ info: WSUDarwin.stat) -> [FileAttributeKey: Any] {
        func date(_ time: WSUDarwin.timespec) -> Date {
            Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
        }
        let type: FileAttributeType = switch info.st_mode & S_IFMT {
        case S_IFDIR: .typeDirectory
        case S_IFLNK: .typeSymbolicLink
        case S_IFREG: .typeRegular
        default: .typeUnknown
        }
        return [
            .type: type, .size: NSNumber(value: UInt64(max(0, info.st_size))),
            .modificationDate: date(info.st_mtimespec), .creationDate: date(info.st_birthtimespec),
            .systemNumber: NSNumber(value: UInt32(bitPattern: info.st_dev)),
        ]
    }

    // MARK: A mode the lists cannot say

    /// The extended attribute that remembers a mode: the mode asked for and
    /// the mode the lists gave then, in octal.
    private static let modeAttribute = "wsu.mode"

    private static func modeRecord(ofItemAtPath path: String) -> (asked: mode_t, computed: mode_t)? {
        var bytes = [UInt8](repeating: 0, count: 32)
        let length = bytes.withUnsafeMutableBytes { getxattr(path, modeAttribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }
        guard length > 0 else { return nil }
        let fields = String(decoding: bytes.prefix(length), as: UTF8.self).split(separator: " ")
        guard fields.count == 2, let asked = mode_t(fields[0], radix: 8), let computed = mode_t(fields[1], radix: 8) else { return nil }
        return (asked, computed)
    }

    /// Remembers the mode an item was just given, when it has bits for the
    /// group or for others and the lists give another; forgets an earlier
    /// one otherwise.
    private func rememberMode(_ mode: mode_t, ofItemAtPath path: String) {
        var info = WSUDarwin.stat()
        guard lstat(path, &info) == 0 else { return }
        let computed = info.st_mode & 0o7777
        let wanted = mode & 0o077 != 0 && computed != mode ? (asked: mode, computed: computed) : nil
        let earlier = Self.modeRecord(ofItemAtPath: path)
        guard earlier?.asked != wanted?.asked || earlier?.computed != wanted?.computed else { return }
        // An item that may not be written takes no attribute either: it is
        // the owner's to write for the moment.
        let locked = [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT) && mode & 0o200 == 0
        if locked, _wsuChangeMode(ofItemAtPath: path, to: mode | 0o200) != 0 { return }
        if let wanted {
            let text = Array("\(String(wanted.asked, radix: 8)) \(String(wanted.computed, radix: 8))".utf8)
            setxattr(path, Self.modeAttribute, text, text.count, 0, XATTR_NOFOLLOW)
        } else {
            removexattr(path, Self.modeAttribute, XATTR_NOFOLLOW)
        }
        if locked { _ = _wsuChangeMode(ofItemAtPath: path, to: mode) }
    }

    // MARK: Helpers

    /// The mode among some attributes, if there is one and it is a number.
    private static func mode(in attributes: [FileAttributeKey: Any]?) -> mode_t? {
        guard let value = attributes?[.posixPermissions] else { return nil }
        if let number = value as? NSNumber { return mode_t(truncatingIfNeeded: number.intValue) & 0o7777 }
        if let integer = value as? any BinaryInteger { return mode_t(truncatingIfNeeded: integer) & 0o7777 }
        return nil
    }

    private static func withoutMode(_ attributes: [FileAttributeKey: Any]?) -> [FileAttributeKey: Any] {
        var rest = attributes ?? [:]
        rest[.posixPermissions] = nil
        return rest
    }

    /// The error Foundation would throw for a POSIX failure while writing.
    internal static func failure(_ number: Int32, path: String, reading: Bool = false) -> CocoaError {
        let code: CocoaError.Code
        switch number {
        case WSUDarwin.EEXIST: code = .fileWriteFileExists
        case WSUDarwin.ENOENT: code = reading ? .fileReadNoSuchFile : .fileNoSuchFile
        case WSUDarwin.EACCES, WSUDarwin.EPERM: code = .fileWriteNoPermission
        case WSUDarwin.ENOSPC: code = .fileWriteOutOfSpace
        case WSUDarwin.EROFS: code = .fileWriteVolumeReadOnly
        case WSUDarwin.ENAMETOOLONG: code = .fileWriteInvalidFileName
        default: code = .fileWriteUnknown
        }
        return CocoaError(code, userInfo: [
            NSFilePathErrorKey: path,
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(number)),
        ])
    }
}

/// Runs a call of Foundation's that makes an item at `path`, and throws what a
/// Mac does where a name in the path is longer than any file system here
/// takes: "invalid file name" over `ENAMETOOLONG`. Foundation puts Windows'
/// own code under its error, which is the one for any name that is not
/// allowed, and Mac code tells its user which of the two it was.
internal func _wsuSayingTooLongANameIsOne<Result>(_ path: String, _ body: () throws -> Result) throws -> Result {
    do { return try body() } catch {
        guard path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains(where: { $0.utf16.count > 255 }) else { throw error }
        throw FileManager.failure(WSUDarwin.ENAMETOOLONG, path: path)
    }
}
