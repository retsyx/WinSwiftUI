import CRT
import ShimSupport
import WinSDK

// `FileHandle` and POSIX descriptors: Docs/darwin-descriptors.md, "Working
// with Foundation".
//
// Windows Foundation's file handle wraps a Win32 handle and has no
// descriptor: `fileDescriptor` is marked unavailable, and
// `init(fileDescriptor:closeOnDealloc:)` takes a descriptor of the C runtime,
// which WSUDarwin's descriptors are not. The standard overlay pins all three
// members inside app modules and forwards them here. Shim modules, where the
// pins do not apply, call these functions directly.
//
// Who owns what:
// - A handle Foundation made (`Pipe`, `FileHandle(forReadingFrom:)`) lends
//   its Win32 handle to a descriptor. Closing the descriptor leaves the file
//   open; when the file handle closes or goes, the descriptor is dead.
// - `FileHandle(fileDescriptor:closeOnDealloc: true)` takes the file over
//   from the descriptor's entry, which from then on borrows the file
//   handle's Win32 handle in the same way.
// - `FileHandle(fileDescriptor:closeOnDealloc: false)` gets a handle of its
//   own on the same open file, and the descriptor keeps its own.
// In the first two cases there is one handle on the file and one owner of
// it, so a pipe closes when its owner closes it and the other end sees that.

/// The descriptor of a file handle. Not Apple API: the standard overlay
/// forwards the app's `FileHandle.fileDescriptor` here.
///
/// Asking again gives the same number, and the standard handles give 0, 1
/// and 2. A file handle that has been closed has no descriptor: the result
/// is -1 and `errno` is `EBADF`.
public func _wsuFileDescriptor(of fileHandle: FileHandle) -> Int32 {
    let handle = fileHandle._handle
    guard handle != INVALID_HANDLE_VALUE else {
        WSUDarwin.errno = WSUDarwin.EBADF
        return -1
    }
    // A file handle made over a descriptor without taking it over reports that descriptor.
    if let made = Borrowers.descriptor(of: fileHandle) { return made }
    return _wsuDescriptor(forHandle: handle, lentBy: fileHandle, stillLends: lending(handle))
}

/// Closes a file handle. Not Apple API: the standard overlay forwards the
/// app's `FileHandle.close()` and `closeFile()` here.
///
/// A descriptor that borrows the file handle's file dies with it. Nothing
/// tells the descriptor table when a file handle closes, and it would notice
/// only when it next had a reason to look. A lock held through the
/// descriptor must not last that long, so the table is told here.
public func _wsuClose(_ fileHandle: FileHandle) throws {
    defer { _wsuReleaseDeadDescriptors() }
    try fileHandle.close()
}

/// Whether a file handle still has `handle` open. A descriptor borrowed from
/// a file handle is dead once this is false.
private func lending(_ handle: HANDLE) -> @Sendable (AnyObject) -> Bool {
    let address = UInt(bitPattern: handle)
    return { owner in
        guard let fileHandle = owner as? FileHandle else { return false }
        return UInt(bitPattern: fileHandle._handle) == address
    }
}

/// Where the layer's tests come in between.
internal enum FileHandleSeam {
    /// Called once the descriptor's handle is known, before it is used.
    @TaskLocal static var handleFound: (@Sendable () -> Void)?
}

extension FileHandle {
    /// A file handle over the file a WSUDarwin descriptor names. Not Apple
    /// API: the standard overlay forwards the app's
    /// `FileHandle(fileDescriptor:closeOnDealloc:)` here.
    ///
    /// With `closeOnDealloc` the file handle takes over the file: it closes
    /// it, and the descriptor works for as long as the file handle has it
    /// open. Without, the file handle has the same open file under a handle
    /// of its own, and the descriptor stays the caller's to close. A
    /// descriptor that is not open gives a file handle that is not open.
    ///
    /// How it is done. Windows Foundation has one way to make a file handle
    /// that does not open a file itself, `init(fileDescriptor:closeOnDealloc:)`
    /// on a descriptor of the C runtime. With `closeOnDealloc: true` that
    /// initializer duplicates the descriptor's handle, keeps the duplicate
    /// and closes the descriptor, and with it the original handle. So the
    /// Win32 handle is wrapped in a C runtime descriptor that lives for the
    /// length of that call, and what comes out is a file handle that owns a
    /// handle of its own, with nothing left behind in the C runtime's table.
    /// - Taking the file over: the entry's own handle goes in and is closed
    ///   by that call, and the entry is pointed at the file handle's handle.
    ///   One handle before, one after.
    /// - Otherwise: a duplicate goes in, and the entry is not touched.
    ///
    /// Foundation's `closeOnDealloc: false` is not used at all: on Windows
    /// it closes the handle when the file handle goes all the same, and
    /// leaves the C runtime descriptor behind.
    public convenience init(_wsuFileDescriptor descriptor: Int32, closeOnDealloc: Bool) {
        // The handle is the descriptor's until the descriptor is pointed at
        // the next one.
        guard let entry = _wsuHoldHandle(forDescriptor: descriptor) else {
            self.init(fileDescriptor: FileHandle.noDescriptor, closeOnDealloc: false)
            return
        }
        defer { entry.end() }
        FileHandleSeam.handleFound?()
        if _wsuIsSocket(descriptor: descriptor) { unimplemented("FileHandle(fileDescriptor:) over a socket") }
        // Only a handle the descriptor owns can be handed over. One that is
        // borrowed, from another file handle or from the process's standard
        // handles, stays with its owner.
        let takesOver = closeOnDealloc && entry.isOwned
        var given: HANDLE? = entry.handle
        if !takesOver {
            let process = GetCurrentProcess()
            given = nil
            DuplicateHandle(process, entry.handle, process, &given, 0, false, DWORD(DUPLICATE_SAME_ACCESS))
        }
        let transient = given.map { _open_osfhandle(Int(bitPattern: $0), _O_BINARY) } ?? -1
        guard let given, transient >= 0 else {
            if !takesOver, let given { CloseHandle(given) }
            self.init(fileDescriptor: FileHandle.noDescriptor, closeOnDealloc: false)
            return
        }

        self.init(fileDescriptor: transient, closeOnDealloc: true)
        // If Foundation ever keeps the handle it is given, the C runtime
        // descriptor is still open and owns that handle too, and nothing
        // here can undo that. Stop where the cause is plain.
        precondition(
            _handle != given && _handle != INVALID_HANDLE_VALUE,
            "Foundation's FileHandle(fileDescriptor:closeOnDealloc:) no longer duplicates the descriptor's handle; see FileHandleDescriptor.swift")

        if takesOver {
            _wsuRebind(descriptor: descriptor, from: entry.handle, to: _handle, lentBy: self, stillLends: lending(_handle))
        } else {
            Borrowers.remember(self, madeFrom: descriptor)
        }
    }

    /// What the C runtime reports for a standard stream that has no
    /// descriptor. Foundation makes a file handle with no open file from it,
    /// and the C runtime answers it quietly.
    private static let noDescriptor: Int32 = -2
}

/// File handles made over a descriptor that they did not take over, so that
/// `fileDescriptor` can report the descriptor they were made from.
private enum Borrowers {
    private struct Entry {
        weak var fileHandle: FileHandle?
        var handle: UInt
        var descriptor: Int32
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var entries: [ObjectIdentifier: Entry] = [:]

    static func remember(_ fileHandle: FileHandle, madeFrom descriptor: Int32) {
        lock.withLock {
            // File handles that have gone, or have closed their file, are dropped on the way.
            entries = entries.filter { _, entry in
                guard let live = entry.fileHandle else { return false }
                return UInt(bitPattern: live._handle) == entry.handle
            }
            entries[ObjectIdentifier(fileHandle)] = Entry(
                fileHandle: fileHandle, handle: UInt(bitPattern: fileHandle._handle), descriptor: descriptor)
        }
    }

    /// The descriptor `fileHandle` was made from, while that descriptor is open.
    static func descriptor(of fileHandle: FileHandle) -> Int32? {
        let found: Int32? = lock.withLock {
            guard let entry = entries[ObjectIdentifier(fileHandle)], entry.fileHandle === fileHandle,
                  entry.handle == UInt(bitPattern: fileHandle._handle)
            else { return nil }
            return entry.descriptor
        }
        guard let found, _wsuHandle(forDescriptor: found) != nil else { return nil }
        return found
    }
}
