import CRT
import WinSDK

// Extended attributes, kept as NTFS alternate data streams:
// Docs/mac-file-semantics.md, "Extended attributes".
//
// An attribute is a named data stream of the file or directory: `name` is
// stream `:<stream name>:$DATA`, where the stream name is the attribute's
// name with `%`, `:`, `/` and `\` written as `%25`, `%3A`, `%2F` and `%5C`
// (NTFS refuses the last three in a stream name, and the first keeps the
// mapping reversible). Every named data stream is an attribute, Windows' own
// among them (`Zone.Identifier`).
//
// Each call opens the file once, by path or through the descriptor, and then
// opens the stream relative to that handle, so that the stream is the open
// file's even if the path changes meanwhile, and a long path costs nothing
// more than its file's own open does.
//
// What a Mac app could notice, and why:
// - NTFS compares stream names without regard to case, so names that differ
//   only in case are one attribute, listed as it was first written.
// - A stream another program named with `%` followed by two hexadecimal
//   digits is listed with those decoded; one whose name is longer than
//   `XATTR_MAXNAMELEN` bytes once decoded is not an attribute.
// - A write is not atomic: a reader at the same moment may see part of it.
// - `com.apple.FinderInfo` is an attribute like any other: neither the size
//   of 32 bytes nor the all-zero value reading as absent is enforced.
// - Only volumes that have named streams have attributes; elsewhere every
//   call fails with `ENOTSUP`.

// MARK: Constants

/// Hand back the attributes that describe compression, too. Nothing here is compressed that way.
public let XATTR_SHOWCOMPRESSION: Int32 = 0x0020
/// The longest attribute name, in bytes of UTF-8, not counting the terminating zero.
public let XATTR_MAXNAMELEN: Int32 = 127
/// The name of the Finder's information.
public let XATTR_FINDERINFO_NAME = "com.apple.FinderInfo"
/// The name of the resource fork.
public let XATTR_RESOURCEFORK_NAME = "com.apple.ResourceFork"

// MARK: The calls

/// Reads an extended attribute of the file at `path`: copies up to `size`
/// bytes of its value into `value` and returns the number copied, or with a
/// nil `value` returns the value's size.
///
/// `position` is an offset into the value, and must be 0 for every attribute
/// but the resource fork. With `XATTR_NOFOLLOW` a final symbolic link's own
/// attributes are read. Returns -1 with `errno` set: `ENOATTR` when the file
/// has no such attribute, `ERANGE` when `size` is too small for the value.
@discardableResult
public func getxattr(
    _ path: UnsafePointer<CChar>!, _ name: UnsafePointer<CChar>!, _ value: UnsafeMutableRawPointer!,
    _ size: Int, _ position: UInt32, _ options: Int32
) -> Int {
    guard options & ~(XATTR_NOFOLLOW | XATTR_SHOWCOMPRESSION) == 0 else { return Int(fail(EINVAL)) }
    return withAttributeFile(path: path, following: options & XATTR_NOFOLLOW == 0) {
        readAttribute(of: $0, name: name, into: value, size: size, position: position)
    }
}

/// `getxattr` on an open descriptor.
@discardableResult
public func fgetxattr(
    _ fd: Int32, _ name: UnsafePointer<CChar>!, _ value: UnsafeMutableRawPointer!,
    _ size: Int, _ position: UInt32, _ options: Int32
) -> Int {
    guard options & ~XATTR_SHOWCOMPRESSION == 0 else { return Int(fail(EINVAL)) }
    return withAttributeFile(descriptor: fd) { readAttribute(of: $0, name: name, into: value, size: size, position: position) }
}

/// Sets an extended attribute of the file at `path` to the `size` bytes at `value`.
///
/// With `XATTR_CREATE` it fails with `EEXIST` if the attribute exists; with
/// `XATTR_REPLACE`, with `ENOATTR` if it does not. `position` must be 0 for
/// every attribute but the resource fork, which is written from that offset
/// on. The file's modification time does not change; its status change time
/// does. Returns 0, or -1 with `errno` set.
@discardableResult
public func setxattr(
    _ path: UnsafePointer<CChar>!, _ name: UnsafePointer<CChar>!, _ value: UnsafeRawPointer!,
    _ size: Int, _ position: UInt32, _ options: Int32
) -> Int32 {
    guard options & ~(XATTR_NOFOLLOW | XATTR_CREATE | XATTR_REPLACE) == 0 else { return fail(EINVAL) }
    return withAttributeFile(path: path, following: options & XATTR_NOFOLLOW == 0) {
        writeAttribute(of: $0, name: name, from: value, size: size, position: position, options: options)
    }
}

/// `setxattr` on an open descriptor.
@discardableResult
public func fsetxattr(
    _ fd: Int32, _ name: UnsafePointer<CChar>!, _ value: UnsafeRawPointer!,
    _ size: Int, _ position: UInt32, _ options: Int32
) -> Int32 {
    guard options & ~(XATTR_CREATE | XATTR_REPLACE) == 0 else { return fail(EINVAL) }
    return withAttributeFile(descriptor: fd) {
        writeAttribute(of: $0, name: name, from: value, size: size, position: position, options: options)
    }
}

/// Removes an extended attribute of the file at `path`. Returns 0, or -1
/// with `errno` set: `ENOATTR` when the file has no such attribute.
@discardableResult
public func removexattr(_ path: UnsafePointer<CChar>!, _ name: UnsafePointer<CChar>!, _ options: Int32) -> Int32 {
    guard options & ~(XATTR_NOFOLLOW | XATTR_SHOWCOMPRESSION) == 0 else { return fail(EINVAL) }
    return withAttributeFile(path: path, following: options & XATTR_NOFOLLOW == 0) { removeAttribute(of: $0, name: name) }
}

/// `removexattr` on an open descriptor.
@discardableResult
public func fremovexattr(_ fd: Int32, _ name: UnsafePointer<CChar>!, _ options: Int32) -> Int32 {
    guard options & ~XATTR_SHOWCOMPRESSION == 0 else { return fail(EINVAL) }
    return withAttributeFile(descriptor: fd) { removeAttribute(of: $0, name: name) }
}

/// Lists the names of the extended attributes of the file at `path`: each
/// name followed by a zero byte, all of them into `namebuff`, which holds
/// `size` bytes. Returns the number of bytes, 0 for a file with none; with a
/// nil `namebuff`, the number of bytes needed. Returns -1 with `errno` set:
/// `ERANGE` when `size` is too small.
@discardableResult
public func listxattr(_ path: UnsafePointer<CChar>!, _ namebuff: UnsafeMutablePointer<CChar>!, _ size: Int, _ options: Int32) -> Int {
    guard options & ~(XATTR_NOFOLLOW | XATTR_SHOWCOMPRESSION) == 0 else { return Int(fail(EINVAL)) }
    return withAttributeFile(path: path, following: options & XATTR_NOFOLLOW == 0) { listAttributes(of: $0, into: namebuff, size: size) }
}

/// `listxattr` on an open descriptor.
@discardableResult
public func flistxattr(_ fd: Int32, _ namebuff: UnsafeMutablePointer<CChar>!, _ size: Int, _ options: Int32) -> Int {
    guard options & ~XATTR_SHOWCOMPRESSION == 0 else { return Int(fail(EINVAL)) }
    return withAttributeFile(descriptor: fd) { listAttributes(of: $0, into: namebuff, size: size) }
}

// MARK: Names

/// The largest value an attribute may have, as on a Mac: 64 MB.
private let largestValue = 64 * 1024 * 1024

/// An attribute's name, checked, and the stream that keeps it.
private struct AttributeName {
    let text: String
    let stream: String

    /// Checks a name as Darwin does. Returns nil with `errno` set: `EINVAL`
    /// for an empty name or one that is not UTF-8, `ENAMETOOLONG` for one
    /// longer than `XATTR_MAXNAMELEN` bytes or than a stream name can be.
    init?(_ name: UnsafePointer<CChar>?) {
        guard let name else {
            errno = EFAULT
            return nil
        }
        let length = strlen(name)
        guard length > 0, let text = String(validatingCString: name) else {
            errno = EINVAL
            return nil
        }
        guard length <= Int(XATTR_MAXNAMELEN) else {
            errno = ENAMETOOLONG
            return nil
        }
        let stream = streamName(forAttribute: text)
        guard stream.utf16.count <= 255 else {
            errno = ENAMETOOLONG
            return nil
        }
        self.text = text
        self.stream = stream
    }

    /// The name of the stream relative to the file's handle.
    var relativeName: String { ":" + stream + ":$DATA" }

    var isResourceFork: Bool { text == XATTR_RESOURCEFORK_NAME }
}

/// The stream name that keeps an attribute: the name with `%`, `:`, `/` and
/// `\` written as `%` and two hexadecimal digits.
internal func streamName(forAttribute name: String) -> String {
    var result = ""
    for character in name.unicodeScalars {
        switch character {
        case "%": result += "%25"
        case ":": result += "%3A"
        case "/": result += "%2F"
        case "\\": result += "%5C"
        default: result.unicodeScalars.append(character)
        }
    }
    return result
}

/// The attribute a stream keeps: every `%` and two hexadecimal digits in its
/// name decoded, or nil if the result is not UTF-8, is empty, or is longer
/// than an attribute's name may be.
internal func attributeName(forStream stream: String) -> String? {
    var bytes: [UInt8] = []
    var units = Array(stream.utf8)[...]
    while let first = units.first {
        units = units.dropFirst()
        if first == UInt8(ascii: "%"), units.count >= 2,
           let high = hexadecimalValue(units[units.startIndex]), let low = hexadecimalValue(units[units.startIndex + 1]) {
            bytes.append(high << 4 | low)
            units = units.dropFirst(2)
        } else {
            bytes.append(first)
        }
    }
    guard !bytes.isEmpty, bytes.count <= Int(XATTR_MAXNAMELEN), !bytes.contains(0) else { return nil }
    return String(validating: bytes, as: UTF8.self)
}

private func hexadecimalValue(_ unit: UInt8) -> UInt8? {
    switch unit {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): return unit - UInt8(ascii: "0")
    case UInt8(ascii: "a")...UInt8(ascii: "f"): return unit - UInt8(ascii: "a") + 10
    case UInt8(ascii: "A")...UInt8(ascii: "F"): return unit - UInt8(ascii: "A") + 10
    default: return nil
    }
}

// MARK: The file

/// The file whose attributes a call works on, open for the length of the call.
private struct AttributeFile {
    let handle: HANDLE
}

/// Opens the file at `path`, following a final link or not, checks that its
/// volume keeps streams, and calls `body` with it.
private func withAttributeFile<Result: BinaryInteger>(
    path: UnsafePointer<CChar>?, following: Bool, _ body: (AttributeFile) -> Result
) -> Result {
    guard let path, path.pointee != 0 else { return Result(fail(ENOENT)) }
    var flags = DWORD(FILE_FLAG_BACKUP_SEMANTICS)
    if !following { flags |= DWORD(FILE_FLAG_OPEN_REPARSE_POINT) }
    // The stream is opened relative to this handle, which needs no right of
    // its own for that; reading attributes tells a volume without streams.
    let handle = withWindowsPath(path) {
        CreateFileW(
            $0, DWORD(FILE_READ_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
            DWORD(OPEN_EXISTING), flags, nil)
    }
    guard let handle, handle != INVALID_HANDLE_VALUE else { return Result(failWithLastError()) }
    defer { CloseHandle(handle) }
    guard keepsStreams(handle) else { return Result(fail(ENOTSUP)) }
    return body(AttributeFile(handle: handle))
}

/// Calls `body` with the file a descriptor names, which must be a regular file or a directory.
private func withAttributeFile<Result: BinaryInteger>(descriptor: Int32, _ body: (AttributeFile) -> Result) -> Result {
    guard let reference = DescriptorTable.shared.find(descriptor) else { return Result(-1) }
    return withExtendedLifetime(reference) {
        switch reference.file.kind {
        case .regularFile, .directory: break
        default: return Result(fail(ENOTSUP))
        }
        guard keepsStreams(reference.file.handle) else { return Result(fail(ENOTSUP)) }
        return body(AttributeFile(handle: reference.file.handle))
    }
}

/// Whether the volume a handle is on keeps named streams.
private func keepsStreams(_ handle: HANDLE) -> Bool {
    var flags: DWORD = 0
    guard GetVolumeInformationByHandleW(handle, nil, 0, nil, nil, &flags, nil, 0) else { return false }
    return flags & DWORD(FILE_NAMED_STREAMS) != 0
}

/// Opens an attribute's stream. A stream that is not there is `ENOATTR`.
///
/// The open does not follow a reparse point: the file's own handle already
/// says whether a link was followed. Without that, a stream opened relative
/// to a link's handle would be its target's (measured with a junction).
private func openStream(
    _ file: AttributeFile, _ name: AttributeName, access: DWORD, disposition: Int32
) -> Result<HANDLE, NativeFailure> {
    switch Native.open(
        relativeTo: file.handle, name: name.relativeName, access: access, disposition: disposition,
        options: Native.synchronous | FILE_NON_DIRECTORY_FILE | FILE_OPEN_REPARSE_POINT)
    {
    case .success(let opened): return .success(opened.handle)
    case .failure(let failure): return .failure(NativeFailure(errorNumber: failure.errorNumber == ENOENT ? ENOATTR : failure.errorNumber))
    }
}

// MARK: Reading, writing, removing, listing

private func readAttribute(
    of file: AttributeFile, name: UnsafePointer<CChar>?, into value: UnsafeMutableRawPointer?, size: Int, position: UInt32
) -> Int {
    guard size >= 0 else { return Int(fail(EINVAL)) }
    guard let name = AttributeName(name) else { return -1 }
    guard position == 0 || name.isResourceFork else { return Int(fail(EINVAL)) }
    let stream: HANDLE
    switch openStream(file, name, access: DWORD(FILE_READ_DATA), disposition: FILE_OPEN) {
    case .success(let opened): stream = opened
    case .failure(let failure): return Int(fail(failure.errorNumber))
    }
    defer { CloseHandle(stream) }
    var length = LARGE_INTEGER()
    guard GetFileSizeEx(stream, &length) else { return Int(failWithLastError()) }
    let total = Int(length.QuadPart)
    guard let value else { return total }

    // The resource fork is read from `position`, as much as fits; any other
    // value is read whole, or not at all.
    let start = Int(position)
    let wanted: Int
    if name.isResourceFork {
        wanted = max(0, min(size, total - start))
    } else {
        guard size >= total else { return Int(fail(ERANGE)) }
        wanted = total
    }
    var done = 0
    while done < wanted {
        var overlapped = OVERLAPPED()
        let offset = UInt64(start + done)
        overlapped.Offset = DWORD(truncatingIfNeeded: offset)
        overlapped.OffsetHigh = DWORD(truncatingIfNeeded: offset >> 32)
        var read: DWORD = 0
        let chunk = DWORD(min(wanted - done, 1 << 30))
        guard ReadFile(stream, value + done, chunk, &read, &overlapped) else {
            if GetLastError() == DWORD(ERROR_HANDLE_EOF) { break }
            return Int(failWithLastError())
        }
        if read == 0 { break }
        done += Int(read)
    }
    return done
}

private func writeAttribute(
    of file: AttributeFile, name: UnsafePointer<CChar>?, from value: UnsafeRawPointer?, size: Int, position: UInt32, options: Int32
) -> Int32 {
    guard options & (XATTR_CREATE | XATTR_REPLACE) != XATTR_CREATE | XATTR_REPLACE else { return fail(EINVAL) }
    guard let name = AttributeName(name) else { return -1 }
    guard position == 0 || name.isResourceFork else { return fail(EINVAL) }
    guard size >= 0, size == 0 || value != nil else { return fail(EINVAL) }
    guard size <= largestValue, Int(position) + size <= largestValue else { return fail(E2BIG) }

    // The stream is opened without truncating it, so that nothing is written
    // through the handle before it is told not to touch the file's times.
    let disposition = options & XATTR_CREATE != 0 ? FILE_CREATE : options & XATTR_REPLACE != 0 ? FILE_OPEN : FILE_OPEN_IF
    let stream: HANDLE
    switch openStream(file, name, access: DWORD(FILE_WRITE_DATA) | DWORD(FILE_WRITE_ATTRIBUTES), disposition: disposition) {
    case .success(let opened): stream = opened
    case .failure(let failure): return fail(failure.errorNumber)
    }
    defer { CloseHandle(stream) }

    // On a Mac setting an attribute changes the file's status change time
    // and not its modification time. Times of all ones leave a time alone
    // for every later operation through this handle.
    var accessed = FILETIME(dwLowDateTime: DWORD.max, dwHighDateTime: DWORD.max), modified = accessed
    _ = SetFileTime(stream, nil, &accessed, &modified)

    var done = 0
    while done < size {
        var overlapped = OVERLAPPED()
        let offset = UInt64(Int(position) + done)
        overlapped.Offset = DWORD(truncatingIfNeeded: offset)
        overlapped.OffsetHigh = DWORD(truncatingIfNeeded: offset >> 32)
        var written: DWORD = 0
        let chunk = DWORD(min(size - done, 1 << 30))
        guard WriteFile(stream, value! + done, chunk, &written, &overlapped) else { return failWithLastError() }
        done += Int(written)
    }
    // A value replaces the old one whole. The resource fork, written from an
    // offset, keeps what lies beyond what was written.
    if !name.isResourceFork || position == 0 {
        var end = FILE_END_OF_FILE_INFO()
        end.EndOfFile.QuadPart = LONGLONG(size)
        guard SetFileInformationByHandle(stream, FileEndOfFileInfo, &end, DWORD(MemoryLayout<FILE_END_OF_FILE_INFO>.size)) else {
            return failWithLastError()
        }
    }
    return 0
}

private func removeAttribute(of file: AttributeFile, name: UnsafePointer<CChar>?) -> Int32 {
    guard let name = AttributeName(name) else { return -1 }
    let stream: HANDLE
    switch openStream(file, name, access: DWORD(DELETE), disposition: FILE_OPEN) {
    case .success(let opened): stream = opened
    case .failure(let failure): return fail(failure.errorNumber)
    }
    defer { CloseHandle(stream) }
    var status = Native.setInformation(stream, Native.fileDispositionInformationEx, Native.dispositionDelete | Native.dispositionPOSIXSemantics)
    if Native.isUnsupported(status) {
        status = Native.setInformation(stream, Native.fileDispositionInformation, BOOLEAN(1))
    }
    return status >= 0 ? 0 : Native.fail(status)
}

private func listAttributes(of file: AttributeFile, into buffer: UnsafeMutablePointer<CChar>?, size: Int) -> Int {
    guard size >= 0 else { return Int(fail(EINVAL)) }
    guard let names = attributeNames(of: file.handle) else { return -1 }
    var bytes: [UInt8] = []
    for name in names {
        bytes += name.utf8
        bytes.append(0)
    }
    guard let buffer, !bytes.isEmpty else { return bytes.count }
    guard bytes.count <= size else { return Int(fail(ERANGE)) }
    bytes.withUnsafeBytes { UnsafeMutableRawPointer(buffer).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    return bytes.count
}

/// The attributes a file has: its named data streams, by the name each keeps,
/// in the order the file system lists them. Nil with `errno` set.
private func attributeNames(of handle: HANDLE) -> [String]? {
    var capacity = 4096
    while true {
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 8)
        defer { buffer.deallocate() }
        guard GetFileInformationByHandleEx(handle, FileStreamInfo, buffer, DWORD(capacity)) else {
            switch Int32(bitPattern: GetLastError()) {
            case ERROR_MORE_DATA where capacity < 1 << 24:
                capacity *= 4
                continue
            case ERROR_HANDLE_EOF:
                // A directory with no named streams has no streams at all.
                return []
            default:
                _ = failWithLastError()
                return nil
            }
        }
        guard let nameOffset = MemoryLayout<FILE_STREAM_INFO>.offset(of: \.StreamName) else { return [] }
        var names: [String] = []
        var entry = buffer
        while true {
            let next = entry.load(as: FILE_STREAM_INFO.self).NextEntryOffset
            let length = Int(entry.load(as: FILE_STREAM_INFO.self).StreamNameLength) / 2
            let units = UnsafeBufferPointer(start: (entry + nameOffset).assumingMemoryBound(to: WCHAR.self), count: length)
            let full = String(decoding: units, as: UTF16.self)
            // `:<name>:$DATA`; the unnamed stream, `::$DATA`, is the file's contents.
            if full.hasPrefix(":"), full.hasSuffix(":$DATA") {
                let stream = String(full.dropFirst().dropLast(":$DATA".count))
                if !stream.isEmpty, let name = attributeName(forStream: stream) { names.append(name) }
            }
            if next == 0 { break }
            entry += Int(next)
        }
        return names
    }
}
