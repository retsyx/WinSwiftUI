import CRT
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
// - `FileHandle(fileDescriptor:closeOnDealloc: true)` takes the Win32 handle
//   over from the descriptor's entry, which then borrows it in the same way.
// - `FileHandle(fileDescriptor:closeOnDealloc: false)` uses the handle and
//   owns nothing; the descriptor closes it.
// In no case are there two handles on the file or two owners of one handle,
// so a pipe closes when its owner closes it and the other end sees that.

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
    return _wsuDescriptor(forHandle: handle, lentBy: fileHandle, stillLends: lending(handle))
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

extension FileHandle {
    /// A file handle over the file a WSUDarwin descriptor names. Not Apple
    /// API: the standard overlay forwards the app's
    /// `FileHandle(fileDescriptor:closeOnDealloc:)` here.
    ///
    /// With `closeOnDealloc` the file handle takes over the file: it closes
    /// it, and the descriptor works for as long as the file handle has it
    /// open. Without, the descriptor keeps the file and the file handle must
    /// not outlive it. A descriptor that is not open gives a file handle that
    /// is not open either.
    public convenience init(_wsuFileDescriptor descriptor: Int32, closeOnDealloc: Bool) {
        guard let handle = _wsuHandle(forDescriptor: descriptor) else {
            self.init(fileDescriptor: FileHandleStorage.noDescriptor, closeOnDealloc: false)
            return
        }
        if FileHandleStorage.useRuntimeDescriptor || FileHandleStorage.handleOffset == nil {
            let transient = _open_osfhandle(Int(bitPattern: handle), _O_BINARY)
            guard transient >= 0 else {
                self.init(fileDescriptor: FileHandleStorage.noDescriptor, closeOnDealloc: false)
                return
            }
            self.init(fileDescriptor: transient, closeOnDealloc: closeOnDealloc)
            FileHandleStorage.release(runtimeDescriptor: transient, keeping: handle)
        } else {
            self.init(fileDescriptor: FileHandleStorage.noDescriptor, closeOnDealloc: closeOnDealloc)
            FileHandleStorage.setHandle(of: self, to: handle)
        }
        precondition(_handle == handle, "FileHandle(fileDescriptor:) could not be given the descriptor's Win32 handle")
        if closeOnDealloc { _wsuLend(descriptor: descriptor, handle: handle, to: self, stillLends: lending(handle)) }
    }
}

/// How a `FileHandle` is made over a Win32 handle that already exists.
///
/// Windows Foundation has no public way to do that. Its only initializer
/// that does not open a file itself is `init(fileDescriptor:closeOnDealloc:)`,
/// which reads the handle out of a C runtime descriptor, and its `_handle`
/// property can be read from outside and not set. Two ways round it are here.
///
/// The one used: make the file handle from the C runtime's "no descriptor"
/// value, which gives one whose handle is invalid and touches no descriptor,
/// then store the real handle into the object's `_handle` field directly. The
/// field's place in the object is not assumed: it is found once, by writing a
/// marker to a candidate place in a scratch file handle and asking the public
/// getter whether it reads the marker back.
///
/// The fallback, if the field is ever not found (Foundation's layout
/// changed): wrap the handle in a C runtime descriptor for the length of the
/// initializer and release the descriptor afterwards without closing the
/// handle. The C runtime has no call for that, so the handle is protected
/// from closing while the descriptor is closed. The descriptor's slot is
/// freed, which is the point: Foundation never closes it, and leaving it
/// would use up the C runtime's table. The cost is that a debugger attached
/// to the process reports the refused close as an exception each time.
internal enum FileHandleStorage {
    /// What the C runtime reports for a standard stream that has no
    /// descriptor. `_get_osfhandle` answers it quietly with "no handle".
    static let noDescriptor: Int32 = -2

    /// Makes the initializer take the fallback. For tests.
    nonisolated(unsafe) static var useRuntimeDescriptor = false

    /// The byte offset of `_handle` in a `FileHandle`, or nil if it was not found.
    static let handleOffset: Int? = {
        let scratch = FileHandle(fileDescriptor: noDescriptor, closeOnDealloc: false)
        guard scratch._handle == INVALID_HANDLE_VALUE else { return nil }
        let object = Unmanaged.passUnretained(scratch).toOpaque()
        // No handle has this value: handles are multiples of four.
        let marker = UnsafeMutableRawPointer(bitPattern: 0x5753_5546)!
        let word = MemoryLayout<UInt>.size
        // The object's header takes two words. `_handle` is the class's
        // first stored property, so it is looked for in the two words after;
        // every file handle is larger than that.
        for offset in [2 * word, 3 * word] where object.load(fromByteOffset: offset, as: UInt.self) == UInt.max {
            object.storeBytes(of: marker, toByteOffset: offset, as: UnsafeMutableRawPointer.self)
            let found = scratch._handle == marker
            object.storeBytes(of: UInt.max, toByteOffset: offset, as: UInt.self)
            if found { return offset }
        }
        return nil
    }()

    static func setHandle(of fileHandle: FileHandle, to handle: HANDLE) {
        guard let handleOffset else { return }
        Unmanaged.passUnretained(fileHandle).toOpaque().storeBytes(of: handle, toByteOffset: handleOffset, as: HANDLE.self)
    }

    /// Frees a C runtime descriptor's slot and leaves its Win32 handle open.
    static func release(runtimeDescriptor: Int32, keeping handle: HANDLE) {
        let protect = DWORD(HANDLE_FLAG_PROTECT_FROM_CLOSE)
        guard SetHandleInformation(handle, protect, protect) else { return }
        // The C runtime's attempt to close the handle is refused, and it
        // frees the slot all the same.
        _close(runtimeDescriptor)
        SetHandleInformation(handle, protect, 0)
    }
}
