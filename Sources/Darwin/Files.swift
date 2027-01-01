import CRT
import WinSDK

// Calls that take a path.

/// Opens a file for reading or writing.
@discardableResult
public func open(_ path: UnsafePointer<CChar>, _ oflag: Int32) -> Int32 {
    openFile(AT_FDCWD, path, oflag, 0)
}

/// Opens a file, creating it with the permissions `mode` when `O_CREAT` asks for that.
@discardableResult
public func open(_ path: UnsafePointer<CChar>, _ oflag: Int32, _ mode: mode_t) -> Int32 {
    openFile(AT_FDCWD, path, oflag, mode)
}

/// Opens a file named relative to the directory `fd`.
@discardableResult
public func openat(_ fd: Int32, _ path: UnsafePointer<CChar>, _ oflag: Int32) -> Int32 {
    openFile(fd, path, oflag, 0)
}

/// Opens or creates a file named relative to the directory `fd`.
@discardableResult
public func openat(_ fd: Int32, _ path: UnsafePointer<CChar>, _ oflag: Int32, _ mode: mode_t) -> Int32 {
    openFile(fd, path, oflag, mode)
}

/// Reports on a file without following a final symbolic link.
@discardableResult
public func lstat(_ path: UnsafePointer<CChar>!, _ buf: UnsafeMutablePointer<stat>!) -> Int32 {
    guard let path, path.pointee != 0 else { return fail(ENOENT) }
    let text = extendedPath(path)
    func handle(access: DWORD) -> HANDLE? {
        let handle = text.withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        return handle
    }
    // The owner and the access control list need the right to read them.
    let attributes = DWORD(FILE_READ_ATTRIBUTES), security = DWORD(READ_CONTROL)
    var opened = handle(access: attributes | security)
    if opened == nil, GetLastError() == DWORD(ERROR_ACCESS_DENIED) {
        // Win32 asks for the right to wait on every handle it opens, which a
        // file's access control list may not grant even its owner. The
        // native API asks for exactly what is needed: the right to read the
        // security descriptor, which an owner always has, and the right to
        // read attributes, which listing the folder gives. Failing that,
        // attributes alone; the file then counts as somebody else's and open
        // to all.
        if let location = Location(directory: AT_FDCWD, path: path) {
            defer { location.close() }
            for access in [attributes | security, attributes] where opened == nil {
                if case .success(let found) = Native.open(
                    relativeTo: location.directory, name: location.name, access: access, disposition: FILE_OPEN,
                    options: FILE_OPEN_REPARSE_POINT | FILE_OPEN_FOR_BACKUP_INTENT, exactAccess: true)
                {
                    opened = found.handle
                }
            }
        }
        guard opened != nil else { return fail(EACCES) }
    }
    guard let opened else { return failWithLastError(opening: text) }
    defer { CloseHandle(opened) }
    return fileStatus(of: opened, into: buf)
}

/// Renames a file, replacing `new` if it exists.
@discardableResult
public func rename(_ old: UnsafePointer<CChar>!, _ new: UnsafePointer<CChar>!) -> Int32 {
    renameFile(AT_FDCWD, old, AT_FDCWD, new, flags: 0)
}

/// Renames a file, with each name relative to a directory descriptor.
@discardableResult
public func renameat(
    _ fromfd: Int32, _ from: UnsafePointer<CChar>!, _ tofd: Int32, _ to: UnsafePointer<CChar>!
) -> Int32 {
    renameFile(fromfd, from, tofd, to, flags: 0)
}

/// Renames a file with `RENAME_EXCL` (fail if the destination exists) or
/// `RENAME_SWAP` (exchange the two files).
@discardableResult
public func renamex_np(_ from: UnsafePointer<CChar>!, _ to: UnsafePointer<CChar>!, _ flags: UInt32) -> Int32 {
    renameFile(AT_FDCWD, from, AT_FDCWD, to, flags: flags)
}

/// Removes a file, or with `AT_REMOVEDIR` a directory, named relative to the directory `fd`.
///
/// Windows refuses to remove an item while a handle somebody else holds does
/// not share deletion, as the search indexer's and a virus scanner's do for a
/// moment; a Mac never does. Such a refusal is tried again for about two
/// seconds, and one the access control lists explain fails at once
/// (Refusals.swift).
@discardableResult
public func unlinkat(_ fd: Int32, _ path: UnsafePointer<CChar>!, _ flag: Int32) -> Int32 {
    guard flag & ~AT_REMOVEDIR == 0 else { return fail(EINVAL) }
    guard let location = Location(directory: fd, path: path) else { return -1 }
    defer { location.close() }
    return retryingMomentaryRefusals { removeEntry(location, directory: flag & AT_REMOVEDIR != 0) }
}

/// Removes a file. A directory is not removed (`EPERM`), as on a Mac.
@discardableResult
public func unlink(_ path: UnsafePointer<CChar>!) -> Int32 {
    unlinkat(AT_FDCWD, path, 0)
}

/// Removes an empty directory: `ENOTEMPTY` if it is not, `ENOTDIR` if it is
/// not a directory.
@discardableResult
public func rmdir(_ path: UnsafePointer<CChar>!) -> Int32 {
    unlinkat(AT_FDCWD, path, AT_REMOVEDIR)
}

/// One try of `unlinkat`: 0, or -1 with `errno` set and whether the refusal
/// was momentary.
internal func removeEntry(_ location: Location, directory removesDirectory: Bool) -> (result: Int32, momentary: Bool) {
    let opened: HANDLE
    switch Native.open(
        relativeTo: location.directory, name: location.name, access: DWORD(DELETE), disposition: FILE_OPEN,
        options: Native.synchronous | FILE_OPEN_REPARSE_POINT)
    {
    case .success(let result): opened = result.handle
    case .failure(let failure): return (fail(failure.errorNumber), deletionIsHeld(failure.status))
    }
    defer { CloseHandle(opened) }

    // A link to a directory is not a directory: it is removed as a file is,
    // and what it points at is left alone.
    guard let kind = FileKind(opened) else { return (failWithLastError(), false) }
    let isDirectory = kind.isDirectory && !kind.isLink
    if removesDirectory {
        guard isDirectory else { return (fail(ENOTDIR), false) }
        guard !FolderLock.isLocked(location) else { return (fail(EPERM), false) }
    } else {
        guard !isDirectory else { return (fail(EPERM), false) }
    }
    let marker = isDirectory ? nil : FIFO.Marker(opened)

    // The POSIX way: the name goes at once, even while the file is open
    // elsewhere, and a read-only file can be removed. File systems that do
    // not know that way get the older one.
    let disposition = Native.dispositionDelete | Native.dispositionPOSIXSemantics | Native.dispositionIgnoreReadOnly
    var status = Native.setInformation(opened, Native.fileDispositionInformationEx, disposition)
    var readOnlyRefuses = false
    if Native.isUnsupported(status) {
        status = Native.setInformation(opened, Native.fileDispositionInformation, BOOLEAN(1))
        // The older way refuses a read-only file, which waiting does not change.
        var basic = FILE_BASIC_INFO()
        readOnlyRefuses = GetFileInformationByHandleEx(opened, FileBasicInfo, &basic, DWORD(MemoryLayout<FILE_BASIC_INFO>.size))
            && basic.FileAttributes & DWORD(FILE_ATTRIBUTE_READONLY) != 0
    }
    guard status >= 0 else {
        // The item is open for deletion, so the lists allow it: whatever still
        // refuses is a handle in the way.
        let momentary = deletionIsHeld(status) || status == Native.accessDenied
            || (status == Native.cannotDelete && !readOnlyRefuses)
        return (Native.fail(status), momentary)
    }
    if let marker { FIFO.forget(marker) }
    return (0, false)
}

/// Creates a directory named relative to the directory `fd`.
@discardableResult
public func mkdirat(_ fd: Int32, _ path: UnsafePointer<CChar>!, _ mode: mode_t) -> Int32 {
    guard let location = Location(directory: fd, path: path) else { return -1 }
    defer { location.close() }
    let settles = CreationSecurity.settlesCreatedDirectory(mode)
    // A private directory's list is set again once it exists: the system
    // marks a list given at creation as taking no part in automatic
    // inheritance, and would then not mark what is created inside as having
    // inherited its entries (Security.swift, `CreationSecurity`). So is that
    // of a shared directory which its owner may not write, list or search.
    // Its owner, who creates it, may read and rewrite its list.
    let access = DWORD(FILE_LIST_DIRECTORY) | (settles ? DWORD(READ_CONTROL) | DWORD(WRITE_DAC) : 0)
    return CreationSecurity.with(mode: mode, isDirectory: true) { security in
        switch Native.open(
            relativeTo: location.directory, name: location.name, access: access, disposition: FILE_CREATE,
            options: Native.synchronous | FILE_DIRECTORY_FILE, security: security)
        {
        case .success(let created):
            defer { CloseHandle(created.handle) }
            // A private directory is private either way. This marks its list,
            // or, inside a private folder, gives it the list the folder
            // passes on; if that fails it keeps the list it was created with.
            if settles { _ = CreationSecurity.apply(mode: mode, to: created.handle, isDirectory: true) }
            return 0
        case .failure(let failure):
            return fail(failure.errorNumber)
        }
    }
}

/// Creates a named pipe in the file system. See FIFO.swift for what that is here.
@discardableResult
public func mkfifo(_ path: UnsafePointer<CChar>!, _ mode: mode_t) -> Int32 {
    guard let path, path.pointee != 0 else { return fail(ENOENT) }
    return FIFO.make(path: extendedPath(path), mode: mode)
}

/// Changes a file's permission bits, as `chmod` does. Not Apple API by this
/// name: FoundationCompat calls it for `FileManager`'s `.posixPermissions`.
///
/// The bits become an access control list by the rule in
/// Docs/darwin-descriptors.md, "Ownership and permissions": a mode with no
/// group or other bits gives the private, protected list; any other mode
/// gives the file back the list its folder passes on. A final symbolic link
/// is followed. Returns 0, or -1 with `errno` set: `EPERM` when the caller
/// may not change the file's list, which its owner always may.
public func _wsuChangeMode(ofItemAtPath path: String, to mode: mode_t) -> Int32 {
    path.withCString { changeMode(AT_FDCWD, $0, mode, followsLink: true) }
}

/// Changes the mode of the item open as `handle`, which may read and rewrite
/// its list and, with `writesAttributes`, write its attributes.
internal func changeMode(of handle: HANDLE, to mode: mode_t, writesAttributes: Bool) -> Int32 {
    var standard = FILE_STANDARD_INFO()
    let isDirectory = GetFileInformationByHandleEx(handle, FileStandardInfo, &standard, DWORD(MemoryLayout<FILE_STANDARD_INFO>.size))
        && standard.Directory != 0
    // An immutable folder's permissions are as fixed as the rest of it.
    if isDirectory, FolderLock.flags(of: handle) != 0 { return fail(EPERM) }
    // A private folder given a shared mode opens up what takes its list. What
    // was made private there first gets the list it has as its own.
    if isDirectory, mode & 0o077 != 0, let folder = PrivateFolder.finalPath(handle), PrivateFolder.keepsPrivate(folder) {
        if PrivateFolder.lock(inside: folder) != 0 {
            // One that its owner may not list, which the mode may be meant to
            // change: it is listed as the private folder it is, open to its owner.
            guard errno == EACCES, CreationSecurity.apply(mode: 0o700, to: handle, isDirectory: true) == 0,
                  PrivateFolder.lock(inside: folder) == 0 else { return -1 }
        }
    }
    guard CreationSecurity.apply(mode: mode, to: handle, isDirectory: isDirectory) == 0 else { return -1 }

    // A shared mode has nowhere to record that the owner may not write,
    // except the read-only attribute, as at creation. Every other mode
    // clears the attribute: a private list says what the owner may do.
    var basic = FILE_BASIC_INFO()
    let size = DWORD(MemoryLayout<FILE_BASIC_INFO>.size)
    if writesAttributes, !isDirectory, GetFileInformationByHandleEx(handle, FileBasicInfo, &basic, size) {
        let attributes = basic.FileAttributes
        let readOnly = mode & 0o077 != 0 && mode & 0o200 == 0
        var updated = readOnly ? attributes | DWORD(FILE_ATTRIBUTE_READONLY) : attributes & ~DWORD(FILE_ATTRIBUTE_READONLY)
        if updated == 0 { updated = DWORD(FILE_ATTRIBUTE_NORMAL) }
        if updated != attributes {
            // Times of zero are left as they are.
            var change = FILE_BASIC_INFO()
            change.FileAttributes = updated
            guard SetFileInformationByHandle(handle, FileBasicInfo, &change, size) else { return failWithLastError() }
        }
    }
    return 0
}

/// Resolves a path to an absolute one with no symbolic links.
///
/// The result is written to `resolved`, which must hold `PATH_MAX` bytes, or
/// to memory from `malloc` when `resolved` is nil. It is in a Mac app's
/// form, `/C:/Users/me/...` (PathForm.swift): long names, the case the disk
/// keeps, an upper-case drive letter, forward slashes.
@discardableResult
public func realpath(
    _ path: UnsafePointer<CChar>!, _ resolved: UnsafeMutablePointer<CChar>!
) -> UnsafeMutablePointer<CChar>! {
    let handle = withWindowsPath(path) {
        CreateFileW(
            $0, 0, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
            DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
    }
    guard let handle, handle != INVALID_HANDLE_VALUE else {
        _ = failWithLastError()
        return nil
    }
    defer { CloseHandle(handle) }

    var wide = [WCHAR](repeating: 0, count: 32_768)
    let length = GetFinalPathNameByHandleW(handle, &wide, DWORD(wide.count), DWORD(FILE_NAME_NORMALIZED | VOLUME_NAME_DOS))
    guard length > 0, length < wide.count else {
        _ = failWithLastError()
        return nil
    }
    // The name comes back in the `\\?\` form; give the ordinary one.
    var text = String(decoding: wide[..<Int(length)], as: UTF16.self)
    if text.hasPrefix(#"\\?\UNC\"#) {
        text = #"\\"# + text.dropFirst(8)
    } else if text.hasPrefix(#"\\?\"#) {
        text = String(text.dropFirst(4))
    }
    return copyOut(_wsuMacPath(text), to: resolved, capacity: Int(PATH_MAX))
}

/// The current working directory, in a Mac app's form (PathForm.swift).
///
/// Written to `buf`, which holds `size` bytes, or, when `buf` is nil, to
/// memory from `malloc` of the size needed. Fails with `ERANGE` when `buf`
/// is too small and `EINVAL` when `size` is 0 with a buffer.
@discardableResult
public func getcwd(_ buf: UnsafeMutablePointer<CChar>!, _ size: Int) -> UnsafeMutablePointer<CChar>! {
    if buf != nil, size <= 0 {
        errno = EINVAL
        return nil
    }
    var wide = [WCHAR](repeating: 0, count: 32_768)
    let length = GetCurrentDirectoryW(DWORD(wide.count), &wide)
    guard length > 0, Int(length) < wide.count else {
        _ = failWithLastError()
        return nil
    }
    var text = String(decoding: wide[..<Int(length)], as: UTF16.self)
    if text.hasPrefix(#"\\?\UNC\"#) {
        text = #"\\"# + text.dropFirst(8)
    } else if text.hasPrefix(#"\\?\"#) {
        text = String(text.dropFirst(4))
    }
    return copyOut(_wsuMacPath(text), to: buf, capacity: buf == nil ? nil : size, tooSmall: ERANGE)
}

/// Makes a directory with a unique name, readable and writable by its owner
/// only (mode `0700`), from a template whose name ends in `X`s, which are
/// replaced. Returns the template, changed in place to the directory's path,
/// in the form it was written in, or nil with `errno` set: `EINVAL` for a
/// template with no `X`s at its end.
public func mkdtemp(_ template: UnsafeMutablePointer<CChar>!) -> UnsafeMutablePointer<CChar>! {
    guard let template else {
        errno = EINVAL
        return nil
    }
    let length = strlen(template)
    var count = 0
    while count < length, template[length - 1 - count] == CChar(UInt8(ascii: "X")) { count += 1 }
    guard count > 0 else {
        errno = EINVAL
        return nil
    }
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789".utf8)
    var generator = SystemRandomNumberGenerator()
    for _ in 0..<1_000 {
        for index in (length - count)..<length {
            template[index] = CChar(bitPattern: alphabet[Int(generator.next(upperBound: UInt(alphabet.count)))])
        }
        if mkdirat(AT_FDCWD, template, 0o700) == 0 { return template }
        guard errno == EEXIST else { return nil }
    }
    errno = EEXIST
    return nil
}

/// Copies a path out as C text: into `buffer`, which holds `capacity` bytes,
/// or into memory from `malloc` when `buffer` is nil.
private func copyOut(
    _ text: String, to buffer: UnsafeMutablePointer<CChar>?, capacity: Int?, tooSmall: Int32 = ENAMETOOLONG
) -> UnsafeMutablePointer<CChar>? {
    let bytes = Array(text.utf8CString)
    if let buffer {
        guard bytes.count <= capacity ?? Int(PATH_MAX) else {
            errno = tooSmall
            return nil
        }
        buffer.update(from: bytes, count: bytes.count)
        return buffer
    }
    guard let allocated = malloc(bytes.count)?.assumingMemoryBound(to: CChar.self) else {
        errno = ENOMEM
        return nil
    }
    allocated.update(from: bytes, count: bytes.count)
    return allocated
}

/// Copies a file.
///
/// What is provided is copying a file's data, with these flags:
/// - `COPYFILE_CLONE`: the copy shares the original's blocks where the volume
///   can do that (the system decides), and is an ordinary copy elsewhere.
///   As on Darwin it implies not replacing an existing destination and not
///   following a link at the source.
/// - `COPYFILE_DATA` and `COPYFILE_ALL`, alone or with `COPYFILE_EXCL` and
///   `COPYFILE_NOFOLLOW_SRC`.
///
/// The copy takes its access control list from the folder it is made in, as
/// every new file on Windows does, and not from the original. Anything else
/// (a state object, copying metadata alone, moving, recursion, a clone that
/// must not fall back to copying) fails with `ENOTSUP`.
@discardableResult
public func copyfile(
    _ from: UnsafePointer<CChar>!, _ to: UnsafePointer<CChar>!, _ state: copyfile_state_t!,
    _ flags: copyfile_flags_t
) -> Int32 {
    guard let from, let to else { return fail(EINVAL) }
    let flags = Int32(bitPattern: flags)
    let clones = flags & COPYFILE_CLONE != 0
    let exclusive = clones || flags & COPYFILE_EXCL != 0
    var understood = COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW_SRC | COPYFILE_CLONE
    // Not following a link at the destination is only possible by refusing
    // every existing destination.
    if exclusive { understood |= COPYFILE_NOFOLLOW_DST }
    guard state == nil, flags & ~understood == 0, clones || flags & COPYFILE_DATA != 0 else { return fail(ENOTSUP) }

    var options: DWORD = 0
    if exclusive { options |= DWORD(COPY_FILE_FAIL_IF_EXISTS) }
    if clones || flags & COPYFILE_NOFOLLOW_SRC != 0 { options |= DWORD(COPY_FILE_COPY_SYMLINK) }
    let copied = withWindowsPath(from) { source in
        withWindowsPath(to) { destination in CopyFileExW(source, destination, nil, nil, nil, options) }
    }
    return copied ? 0 : failWithLastError()
}

// Extended attributes are in ExtendedAttributes.swift.

// MARK: Finding files

/// A directory open for the length of a call, and the name of an entry in it.
///
/// Everything that changes a directory entry (rename, remove, make a
/// directory) works on a pair like this through the native API, which
/// resolves the name below the directory's handle. When the directory is a
/// descriptor the caller holds, that is what makes the call immune to an
/// ancestor being renamed or replaced meanwhile.
internal struct Location {
    let directory: HANDLE
    let name: String
    /// The directory is one opened here, to close after the call.
    private let opened: Bool
    /// Keeps the caller's descriptor, and so its handle, alive.
    private let reference: Reference?

    /// Resolves `path` against the directory descriptor `fd`. Returns nil with `errno` set.
    init?(directory fd: Int32, path: UnsafePointer<CChar>?) {
        self.init(finding: path, below: fd)
        guard name.utf16.count <= longestName else {
            close()
            errno = ENAMETOOLONG
            return nil
        }
    }

    private init?(finding path: UnsafePointer<CChar>?, below fd: Int32) {
        guard let path, path.pointee != 0 else {
            errno = ENOENT
            return nil
        }
        let text = windowsPath(path)

        if fd == AT_FDCWD || isAbsolute(text) {
            // An absolute path, or one relative to the working directory:
            // Win32 finds the directory, by the extended-length form so that
            // a long path is found too, and the last component is resolved
            // below it.
            guard let (parent, name) = splitLastComponent(extendedPath(path)) else {
                errno = EINVAL
                return nil
            }
            let handle = parent.withCString(encodedAs: UTF16.self) {
                CreateFileW(
                    $0, DWORD(FILE_READ_ATTRIBUTES) | DWORD(SYNCHRONIZE),
                    DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                    DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else {
                _ = failWithLastError()
                return nil
            }
            self.init(directory: handle, name: name, opened: true, reference: nil)
            return
        }

        guard let reference = DescriptorTable.shared.find(fd) else { return nil }
        guard reference.file.kind == .directory else {
            errno = ENOTDIR
            return nil
        }
        guard let components = relativeComponents(of: path, below: reference.file.handle) else {
            errno = ENOTSUP
            return nil
        }
        guard let name = components.last else {
            errno = EINVAL
            return nil
        }
        guard components.count > 1 else {
            self.init(directory: reference.file.handle, name: String(name), opened: false, reference: reference)
            return
        }
        // The directories in between are opened below the descriptor too.
        switch Native.open(
            relativeTo: reference.file.handle, name: components.dropLast().joined(separator: "\\"), access: 0,
            disposition: FILE_OPEN, options: Native.synchronous | FILE_DIRECTORY_FILE)
        {
        case .success(let parent):
            self.init(directory: parent.handle, name: String(name), opened: true, reference: nil)
        case .failure(let failure):
            errno = failure.errorNumber
            return nil
        }
    }

    private init(directory: HANDLE, name: String, opened: Bool, reference: Reference?) {
        self.directory = directory
        self.name = name
        self.opened = opened
        self.reference = reference
    }

    /// The same directory with another name in it.
    func sibling(_ name: String) -> Location {
        Location(directory: directory, name: name, opened: false, reference: reference)
    }

    func close() {
        if opened { CloseHandle(directory) }
    }
}

// MARK: Opening

/// `open` and `openat`.
///
/// A path that is absolute, or relative to the working directory, goes to
/// `CreateFileW`. A path relative to a directory descriptor goes to the
/// native API with the directory's handle as the root of the lookup, so that
/// the file found is the one in that directory, wherever the directory has
/// been moved to and whatever now stands at the path it was opened by.
///
/// Every file is opened sharing reading, writing and deletion, so that it
/// can be renamed and removed while open, as on POSIX. The handle is not
/// inheritable.
private func openFile(_ directory: Int32, _ path: UnsafePointer<CChar>, _ oflag: Int32, _ mode: mode_t) -> Int32 {
    let accessMode = oflag & O_ACCMODE
    guard accessMode != O_ACCMODE else { return fail(EINVAL) }
    let locks = oflag & (O_SHLOCK | O_EXLOCK)
    guard locks != O_SHLOCK | O_EXLOCK else { return fail(EINVAL) }
    guard path.pointee != 0 else { return fail(ENOENT) }
    let text = windowsPath(path)
    let creates = oflag & O_CREAT != 0
    let exclusive = creates && oflag & O_EXCL != 0
    let eventsOnly = oflag & O_EVTONLY != 0

    var access: DWORD
    if eventsOnly {
        // Attribute access only: enough to stat the file and to be the
        // subject of a file-system dispatch source, which opens its own
        // handle to listen with.
        access = DWORD(FILE_READ_ATTRIBUTES) | DWORD(READ_CONTROL)
    } else {
        switch accessMode {
        case O_RDONLY: access = DWORD(GENERIC_READ)
        case O_WRONLY: access = DWORD(GENERIC_WRITE) | DWORD(FILE_READ_ATTRIBUTES)
        default: access = DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE)
        }
    }
    // The link itself is opened, and not what it points at, when the caller
    // says so, and whenever the file must be new: O_EXCL must not create a
    // file through a dangling link.
    let opensLink = oflag & (O_NOFOLLOW | O_SYMLINK) != 0 || exclusive
    // A new file with a private mode gets an access control list that says
    // so (see `CreationSecurity`). A shared mode has nowhere to record that
    // the owner may not write, except the read-only attribute.
    var attributes = DWORD(FILE_ATTRIBUTE_NORMAL)
    if creates, mode & 0o077 != 0, mode & 0o200 == 0 { attributes = DWORD(FILE_ATTRIBUTE_READONLY) }

    // O_TRUNC is not given to the system as part of the open. The file is
    // opened first, checked, and cut afterwards through the handle, so that
    // an open with O_NOFOLLOW can never truncate through a link or replace
    // the link, and an open that fails changes nothing.
    var handle: HANDLE?
    var created = false
    let opened: Int32
    if directory == AT_FDCWD || isAbsolute(text) {
        let extended = extendedPath(path)
        opened = CreationSecurity.with(mode: mode, creates: creates) { security in
            var inheritance = SECURITY_ATTRIBUTES(
                nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: security, bInheritHandle: false)
            let disposition = exclusive ? CREATE_NEW : creates ? OPEN_ALWAYS : OPEN_EXISTING
            var flags = DWORD(FILE_FLAG_BACKUP_SEMANTICS)
            if opensLink { flags |= DWORD(FILE_FLAG_OPEN_REPARSE_POINT) }
            SetLastError(DWORD(NO_ERROR))
            let result = extended.withCString(encodedAs: UTF16.self) {
                CreateFileW(
                    $0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), &inheritance,
                    DWORD(disposition), flags | attributes, nil)
            }
            guard let result, result != INVALID_HANDLE_VALUE else { return failWithLastError(opening: text) }
            // Opening a file that was already there leaves this error behind.
            created = creates && GetLastError() != DWORD(ERROR_ALREADY_EXISTS)
            handle = result
            return 0
        }
    } else {
        guard let reference = DescriptorTable.shared.find(directory) else { return -1 }
        guard reference.file.kind == .directory else { return fail(ENOTDIR) }
        guard let components = relativeComponents(of: path, below: reference.file.handle) else { return fail(ENOTSUP) }
        opened = withExtendedLifetime(reference) {
            CreationSecurity.with(mode: mode, creates: creates) { security in
                let disposition = exclusive ? FILE_CREATE : creates ? FILE_OPEN_IF : FILE_OPEN
                var options = Native.synchronous
                if opensLink { options |= FILE_OPEN_REPARSE_POINT }
                switch Native.open(
                    relativeTo: reference.file.handle, name: components.joined(separator: "\\"), access: access,
                    attributes: attributes, disposition: disposition, options: options, security: security)
                {
                case .success(let result):
                    handle = result.handle
                    created = result.created
                    return 0
                case .failure(let failure):
                    return fail(failure.errorNumber)
                }
            }
        }
    }
    guard opened == 0, let handle else { return -1 }

    var kind = OpenFile.Kind.regularFile
    var failure: Int32?
    switch GetFileType(handle) {
    case DWORD(FILE_TYPE_DISK):
        if let found = FileKind(handle) {
            let isDirectory = found.isDirectory && !found.isLink
            if oflag & O_NOFOLLOW != 0, found.isLink {
                failure = ELOOP
            } else if oflag & O_DIRECTORY != 0, !isDirectory {
                failure = ENOTDIR
            } else if isDirectory, accessMode != O_RDONLY {
                failure = EISDIR
            }
            if isDirectory { kind = .directory }
        } else {
            failure = errorNumber(forWindowsError: GetLastError())
        }
    case DWORD(FILE_TYPE_PIPE):
        kind = .pipe
        if oflag & O_DIRECTORY != 0 { failure = ENOTDIR }
    default:
        kind = .characterDevice
        if oflag & O_DIRECTORY != 0 { failure = ENOTDIR }
    }
    if let failure {
        CloseHandle(handle)
        return fail(failure)
    }

    // The marker file of a FIFO stands for its pipe.
    if kind == .regularFile, let fifo = FIFO.find(markerOpenAs: handle) {
        CloseHandle(handle)
        guard locks == 0 else { return fail(ENOTSUP) }
        return fifo.open(oflag)
    }

    // A new file with a private mode, inside a private folder, takes the
    // list that folder passes on (`CreationSecurity.settle`).
    if created, kind == .regularFile, mode & 0o077 == 0, CreationSecurity.settle(createdFile: handle, mode: mode) != 0 {
        let code = errno
        CloseHandle(handle)
        return fail(code)
    }

    // A new file with a shared mode that lets its owner execute it: the
    // list its folder passed on gives it no execute bit, the entry of its
    // own does (`CreationSecurity.apply`). A private mode's list says so already.
    if created, kind == .regularFile, mode & 0o077 != 0, mode & 0o100 != 0,
       CreationSecurity.grantExecute(toCreated: handle) != 0 {
        let code = errno
        CloseHandle(handle)
        return fail(code)
    }

    // A directory opened for its events alone is not held open (UnheldDirectory.swift).
    if eventsOnly, kind == .directory, locks == 0, let found = UnheldDirectory.find(handle) {
        CloseHandle(handle)
        return DescriptorTable.shared.insert(
            OpenFile(
                handle: found.volume, kind: kind, access: accessMode, description: Description(statusFlags: oflag),
                closeOnExec: oflag & O_CLOEXEC != 0, unheld: found.directory))
    }

    // From here the entry owns the handle, and closes it if it goes.
    let file = OpenFile(
        handle: handle, kind: kind, access: accessMode, description: Description(statusFlags: oflag),
        closeOnExec: oflag & O_CLOEXEC != 0)
    // The lock comes before the cut, so that a file somebody else has locked
    // keeps its contents. A failure leaves a file the open created.
    if locks != 0 {
        let operation = (locks == O_EXLOCK ? LOCK_EX : LOCK_SH) | (oflag & O_NONBLOCK != 0 ? LOCK_NB : 0)
        guard file.lock(operation) == 0 else { return -1 }
    }
    if oflag & O_TRUNC != 0, !created, kind == .regularFile, accessMode != O_RDONLY, !eventsOnly {
        var end = FILE_END_OF_FILE_INFO()
        guard SetFileInformationByHandle(handle, FileEndOfFileInfo, &end, DWORD(MemoryLayout<FILE_END_OF_FILE_INFO>.size)) else {
            return failWithLastError()
        }
    }

    if file.isPipe, file.description.isNonBlocking { file.applyWaitMode() }
    // If the table is full the entry goes, and closes the handle.
    return DescriptorTable.shared.insert(file)
}

// MARK: Renaming

private func renameFile(
    _ fromDirectory: Int32, _ from: UnsafePointer<CChar>?, _ toDirectory: Int32, _ to: UnsafePointer<CChar>?, flags: UInt32
) -> Int32 {
    guard flags == 0 || flags == UInt32(RENAME_EXCL) || flags == UInt32(RENAME_SWAP) else { return fail(EINVAL) }
    guard let source = Location(directory: fromDirectory, path: from) else { return -1 }
    defer { source.close() }
    guard let destination = Location(directory: toDirectory, path: to) else { return -1 }
    defer { destination.close() }
    guard lockLeavingPrivateFolder(source, for: destination) == 0 else { return -1 }
    if flags == UInt32(RENAME_SWAP) {
        guard lockLeavingPrivateFolder(destination, for: source) == 0 else { return -1 }
    }

    switch flags {
    case UInt32(RENAME_EXCL): return move(source, to: destination, replacing: false)
    case UInt32(RENAME_SWAP): return exchange(source, destination)
    default: return move(source, to: destination, replacing: true)
    }
}

/// Before an entry moves from a private folder to a folder that is not one,
/// what was made private in it gets the list it has as its own
/// (`PrivateFolder.lock`). Windows keeps a moved item's list as it was, and
/// works it out again from the new folder's the next time that folder's list
/// changes. Within one folder, or between private folders, nothing changes.
/// Returns 0, or -1 with `errno` set.
internal func lockLeavingPrivateFolder(_ source: Location, for destination: Location) -> Int32 {
    guard let from = PrivateFolder.finalPath(source.directory), let to = PrivateFolder.finalPath(destination.directory),
          from.lowercased() != to.lowercased(),
          PrivateFolder.keepsPrivate(from), !PrivateFolder.keepsPrivate(to)
    else { return 0 }
    return PrivateFolder.lock(at: PrivateFolder.child(of: from, named: source.name))
}

/// Renames one directory entry, by handle and with POSIX semantics: the
/// destination is replaced in one atomic step even while it is open, or,
/// without `replacing`, the rename fails with `EEXIST` if the destination
/// exists. That check and the rename are one step in the file system, which
/// is what publishing a file without overwriting another relies on.
///
/// A rename Windows refuses for a moment, because a handle somebody else
/// holds is in the way, is tried again for about two seconds; one the access
/// control lists explain fails at once (Refusals.swift).
private func move(_ source: Location, to destination: Location, replacing: Bool) -> Int32 {
    retryingMomentaryRefusals { tryMoving(source, to: destination, replacing: replacing) }
}

/// One try of `move`: 0, or -1 with `errno` set and whether the refusal was momentary.
private func tryMoving(_ source: Location, to destination: Location, replacing: Bool) -> (result: Int32, momentary: Bool) {
    let opened: HANDLE
    switch Native.open(
        relativeTo: source.directory, name: source.name, access: DWORD(DELETE), disposition: FILE_OPEN,
        options: Native.synchronous | FILE_OPEN_REPARSE_POINT)
    {
    case .success(let result): opened = result.handle
    case .failure(let failure): return (fail(failure.errorNumber), deletionIsHeld(failure.status))
    }
    defer { CloseHandle(opened) }
    if let kind = FileKind(opened), kind.isDirectory, !kind.isLink, FolderLock.isLocked(source) { return (fail(EPERM), false) }

    // FILE_RENAME_INFO: the flags, the directory the new name is in, and the name.
    let name = Array(destination.name.utf16)
    guard let rootOffset = MemoryLayout<FILE_RENAME_INFO>.offset(of: \.RootDirectory),
          let lengthOffset = MemoryLayout<FILE_RENAME_INFO>.offset(of: \.FileNameLength),
          let nameOffset = MemoryLayout<FILE_RENAME_INFO>.offset(of: \.FileName)
    else { return (fail(ENOTSUP), false) }
    let size = max(nameOffset + name.count * 2, MemoryLayout<FILE_RENAME_INFO>.size)
    let information = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<FILE_RENAME_INFO>.alignment)
    defer { information.deallocate() }
    information.initializeMemory(as: UInt8.self, repeating: 0, count: size)
    information.storeBytes(of: destination.directory, toByteOffset: rootOffset, as: HANDLE?.self)
    information.storeBytes(of: DWORD(name.count * 2), toByteOffset: lengthOffset, as: DWORD.self)
    name.withUnsafeBytes { (information + nameOffset).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }

    var flags = Native.renamePOSIXSemantics
    if replacing { flags |= Native.renameReplaceIfExists | Native.renameIgnoreReadOnly }
    information.storeBytes(of: flags, as: ULONG.self)
    var block = IO_STATUS_BLOCK()
    var status = Native.setInformationFile(opened, &block, information, ULONG(size), Native.fileRenameInformationEx)
    if Native.isUnsupported(status) {
        // A file system that does not know the POSIX form. The older form
        // still refuses an existing destination atomically.
        information.storeBytes(of: ULONG(replacing ? 1 : 0), as: ULONG.self)
        status = Native.setInformationFile(opened, &block, information, ULONG(size), Native.fileRenameInformation)
    } else if status == Native.objectNameCollision, !replacing, isSameFile(opened, destination) {
        // The name that is in the way is the file's own, spelled in another
        // case: the volume ignores case, and the POSIX form does not. Mac
        // code changes the case of a name with an exclusive rename. The
        // older form does that, and still refuses any other file's name.
        information.storeBytes(of: ULONG(0), as: ULONG.self)
        status = Native.setInformationFile(opened, &block, information, ULONG(size), Native.fileRenameInformation)
    }
    guard status < 0 else { return (0, false) }
    let momentary = renameRefusalIsMomentary(status, source: opened, to: destination, replacing: replacing)
    return (Native.fail(status), momentary)
}

/// Whether the entry at `location` is the file open as `handle`.
private func isSameFile(_ handle: HANDLE, _ location: Location) -> Bool {
    guard case .success(let other) = Native.open(
        relativeTo: location.directory, name: location.name, access: DWORD(FILE_READ_ATTRIBUTES), disposition: FILE_OPEN,
        options: FILE_OPEN_REPARSE_POINT | FILE_OPEN_FOR_BACKUP_INTENT, exactAccess: true)
    else { return false }
    defer { CloseHandle(other.handle) }
    guard let first = FileIdentity(handle), let second = FileIdentity(other.handle) else { return false }
    return first == second
}

/// How the layer's tests stop an exchange between its renames.
internal enum ExchangeSeam {
    /// Called between two renames. False ends the exchange there (`ECANCELED`)
    /// and undoes nothing, as the end of the program would.
    @TaskLocal static var betweenRenames: (@Sendable () -> Bool)?
    /// Takes the volume for one without transactions.
    @TaskLocal static var hasNoTransactions = false
}

/// `RENAME_SWAP`: exchanges two entries.
///
/// Windows has no call that does this. It is done as three renames through a
/// temporary name beside the second entry, `<second>.wsu-swap-<random>`, in
/// one transaction (TransactedRenames.swift). Where there is none the renames
/// are made one after the other, each refusing to replace anything, and a
/// failure undoes those already made. That is not atomic: for a moment the
/// second name does not exist, and a process that dies then leaves its entry
/// under the temporary name. It is the second entry that waits there because
/// Mac code names what it prepared first, often in a temporary folder, and
/// second the item to replace, which must not end up in such a folder alone.
private func exchange(_ first: Location, _ second: Location) -> Int32 {
    let parked = second.sibling(String(second.name.prefix(200)) + ".wsu-swap-" + randomName())
    let goesOn = ExchangeSeam.betweenRenames ?? { true }
    if !ExchangeSeam.hasNoTransactions {
        if renameTogether([(second, parked), (first, second), (parked, first)], between: goesOn) == 0 { return 0 }
        if errno == ECANCELED { return -1 }
    }
    guard move(second, to: parked, replacing: false) == 0 else { return -1 }
    guard goesOn() else { return fail(ECANCELED) }
    guard move(first, to: second, replacing: false) == 0 else {
        let reason = errno
        _ = move(parked, to: second, replacing: false)
        return fail(reason)
    }
    guard goesOn() else { return fail(ECANCELED) }
    guard move(parked, to: first, replacing: false) == 0 else {
        let reason = errno
        _ = move(second, to: first, replacing: false)
        _ = move(parked, to: second, replacing: false)
        return fail(reason)
    }
    return 0
}
