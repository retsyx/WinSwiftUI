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
            return try createDirectory(atPath: path, withIntermediateDirectories: createIntermediates, attributes: attributes)
        }

        // The directories to make, outermost first.
        var wanted = [path]
        if createIntermediates {
            var isDirectory: ObjCBool = false
            if fileExists(atPath: path, isDirectory: &isDirectory) {
                if isDirectory.boolValue { return }
                throw Self.failure(WSUDarwin.EEXIST, path: path)
            }
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty, parent != wanted[0], !fileExists(atPath: parent) {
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
            if createIntermediates, reason == WSUDarwin.EEXIST, fileExists(atPath: directory, isDirectory: &isDirectory),
               isDirectory.boolValue {
                continue
            }
            throw Self.failure(reason, path: directory)
        }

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
        guard url.isFileURL, Self.mode(in: attributes) != nil || _wsuWindowsPath(url.path) != url.path else {
            return try createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
        }
        try _wsuCreateDirectory(atPath: url.path, withIntermediateDirectories: createIntermediates, attributes: attributes)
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
        guard let mode = Self.mode(in: attributes) else { return try setAttributes(attributes, ofItemAtPath: path) }
        // The rest first: a mode that takes the owner's right to write away
        // would take away the right to set a date as well.
        let rest = Self.withoutMode(attributes)
        if !rest.isEmpty { try setAttributes(rest, ofItemAtPath: path) }
        guard _wsuChangeMode(ofItemAtPath: path, to: mode) == 0 else {
            throw Self.failure(WSUDarwin.errno, path: path, reading: WSUDarwin.errno == WSUDarwin.ENOENT)
        }
    }

    /// `attributesOfItem(atPath:)`.
    ///
    /// The permissions, the owner and the group are the ones `lstat` reports:
    /// computed from the item's security descriptor, never assumed. The file
    /// number and the link count are `lstat`'s too, so that an identity taken
    /// from here agrees with one taken from `stat`. Foundation's own file
    /// number keeps only the low half of the system's. Everything else is
    /// Foundation's. As on a Mac, a final symbolic link is not followed.
    public func _wsuAttributesOfItem(atPath path: String) throws -> [FileAttributeKey: Any] {
        // A path in POSIX drive form, `/c/Users/...`, is accepted: see ProcessPaths.swift.
        let path = _wsuWindowsPath(path)
        var result = try attributesOfItem(atPath: path)
        var info = WSUDarwin.stat()
        if lstat(path, &info) == 0 {
            result[.posixPermissions] = NSNumber(value: info.st_mode & 0o7777)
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
    private static func failure(_ number: Int32, path: String, reading: Bool = false) -> CocoaError {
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
