import WinSDK

// FIFOs: Docs/darwin-descriptors.md, "FIFOs".
//
// A Windows named pipe lives in the pipe namespace, not at a path in the file
// system. `mkfifo` therefore makes two things: the server end of a named pipe
// with a unique name, and an empty marker file at the path, so that the path
// exists and goes away with its folder. The pair is remembered here.
//
// The marker says what it is to every process: it has a data stream of its
// own name, `wsu.fifo`, which holds the pipe's name. `lstat` in any process
// that uses this layer reports such a file as a FIFO, and a program that
// reads the FIFO, which this process cannot be (it is a program of its own),
// finds the pipe by it. The stream is empty for a FIFO with no pipe: one
// that is only there, made for a sandboxed child that can make none it could
// not take back (`_wsuMakeFIFO`).
//
// This covers a FIFO that this process writes and another process reads.
// Whoever starts the reader passes it `_wsuPipeName(forFIFO:)` in place of
// the path, or has it read the marker.

/// One FIFO made by `mkfifo`.
internal final class FIFO: @unchecked Sendable {
    /// What identifies the marker file, however its path is spelled.
    typealias Marker = FileIdentity

    let marker: Marker
    /// The marker's path as `mkfifo` was given it, in Win32 form.
    let path: String
    /// The pipe's name in the pipe namespace, `\\.\pipe\...`.
    let pipeName: String

    // `FIFO.lock` guards the rest.
    /// The server end while no descriptor has it: listening for the reader.
    private var listening: HANDLE?
    /// A handle of the FIFO's own on the server end, kept while descriptors
    /// write to it: a further writer's handle is duplicated from this one,
    /// whichever descriptors have come and gone meanwhile.
    private var spare: HANDLE?
    /// What the FIFO's writers share. They write to one end of one pipe, so
    /// they have its non-blocking flag in common, as duplicates do: the
    /// first writer's open sets it, and `fcntl` changes it for all.
    private var shared: Description?
    private var descriptors = 0
    /// The marker has been removed: nobody opens the FIFO any more. Who has
    /// it open goes on, as on a Mac.
    private var isNameless = false
    /// The last of its descriptors has been closed: a FIFO made here carries
    /// one conversation, which is over.
    private var isOver = false
    /// Whether the reader has been seen to have the pipe open. A descriptor
    /// opened for reading and writing exists before that.
    private var connected = false
    /// What was written through such a descriptor before the reader had the
    /// pipe open: a FIFO keeps what is written to it for whoever reads it
    /// later, and a Windows pipe takes nothing until its reader is there.
    private var pending: [UInt8] = []
    /// Whether the thread that hands `pending` to the reader is running.
    private var delivering = false

    private init(marker: Marker, path: String, pipeName: String, server: HANDLE) {
        self.marker = marker
        self.path = path
        self.pipeName = pipeName
        listening = server
    }

    // MARK: The registry

    private static let lock = Lock()
    private static var known: [Marker: FIFO] = [:]

    /// The FIFO whose marker file `handle` has open, if it is one.
    static func find(markerOpenAs handle: HANDLE) -> FIFO? {
        guard lock.withLock({ !known.isEmpty }), let marker = Marker(handle) else { return nil }
        return lock.withLock { known[marker] }
    }

    /// The FIFO whose marker is at `path`, in Win32 form.
    static func find(path: String) -> FIFO? {
        guard lock.withLock({ !known.isEmpty }), let handle = openMarker(path) else { return nil }
        defer { CloseHandle(handle) }
        return find(markerOpenAs: handle)
    }

    private static func openMarker(_ path: String) -> HANDLE? {
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, DWORD(FILE_READ_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        return handle
    }

    // MARK: The marker

    /// The marker's stream, relative to the marker's handle.
    private static let stream = ":wsu.fifo:$DATA"

    /// Whether the empty file open as `handle` is a FIFO's marker, made by
    /// this process or by any other: it has the stream. A file somebody
    /// else may write can be given one; what the layer makes of a FIFO then
    /// follows, and no more (`open` treats it as the empty file it is).
    static func isMarker(_ handle: HANDLE) -> Bool {
        guard case .success(let opened) = Native.open(
            relativeTo: handle, name: stream, access: DWORD(FILE_READ_ATTRIBUTES), disposition: FILE_OPEN,
            options: FILE_NON_DIRECTORY_FILE | FILE_OPEN_REPARSE_POINT, exactAccess: true)
        else { return false }
        CloseHandle(opened.handle)
        return true
    }

    /// Gives the marker open as `handle` its stream, holding `text`.
    private static func mark(_ handle: HANDLE, with text: String) -> Bool {
        guard case .success(let opened) = Native.open(
            relativeTo: handle, name: stream, access: DWORD(FILE_WRITE_DATA), disposition: FILE_CREATE,
            options: Native.synchronous | FILE_NON_DIRECTORY_FILE | FILE_OPEN_REPARSE_POINT)
        else { return false }
        defer { CloseHandle(opened.handle) }
        let bytes = Array(text.utf8)
        var written: DWORD = 0
        return bytes.isEmpty || (WriteFile(opened.handle, bytes, DWORD(bytes.count), &written, nil) && Int(written) == bytes.count)
    }

    /// `mkfifo`: makes the marker file and the pipe. Returns 0, or -1 with `errno` set.
    static func make(path: String, mode: mode_t) -> Int32 {
        forgetRemoved()
        return CreationSecurity.with(mode: mode) { security in
            var attributes = SECURITY_ATTRIBUTES(
                nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: security, bInheritHandle: false)

            // The marker comes first: creating it is what fails with `EEXIST`
            // when the path is taken. Its creator may read and rewrite its
            // list, for a sandboxed child that is to see it (below).
            let access = DWORD(FILE_READ_ATTRIBUTES) | DWORD(DELETE) | DWORD(READ_CONTROL) | DWORD(WRITE_DAC)
            let file = path.withCString(encodedAs: UTF16.self) {
                CreateFileW(
                    $0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                    &attributes, DWORD(CREATE_NEW), DWORD(FILE_ATTRIBUTE_NORMAL) | DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
            }
            guard let file, file != INVALID_HANDLE_VALUE else { return failWithLastError() }
            defer { CloseHandle(file) }

            // The pipe: written by this process only, one instance, local
            // clients only, under a name nobody can guess or have taken
            // already, and with the access control list the mode asks for.
            // It starts in no-wait mode so that asking whether a reader has
            // connected never blocks.
            let name = "wsu-fifo-\(GetCurrentProcessId())-\(randomName())"
            guard let marker = Marker(file) else {
                let code = GetLastError()
                remove(file)
                return fail(errorNumber(forWindowsError: code))
            }
            switch Native.createOutboundPipe(name: name, capacity: capacity, security: security) {
            case .success(let server):
                let fifo = FIFO(marker: marker, path: path, pipeName: #"\\.\pipe\"# + name, server: server)
                // A volume without streams keeps a FIFO this process alone knows.
                _ = mark(file, with: fifo.pipeName)
                // A sandboxed child that may write the folder is to see the
                // FIFO, and to read it: the marker's list, of its own, and
                // the pipe's let it in for nothing until the launcher says.
                for launch in SandboxedLaunches.covering(file) {
                    launch.admit(file, .fifo)
                    launch.admit(server, .fifoPipe)
                }
                lock.withLock { known[marker] = fifo }
                return 0
            case .failure(let failure):
                remove(file)
                return fail(failure.errorNumber)
            }
        }
    }

    /// Makes a FIFO that is only there, with no pipe, named `name` in the
    /// folder open as `directory`: an errno, 0 for one made.
    ///
    /// Its list is the private one of `mode`'s owner bits, of its own
    /// whatever the mode's other bits and wherever it is, as every marker's
    /// is; `admit` is then called with a handle that may read and rewrite it.
    static func makeNode(in directory: HANDLE, named name: String, mode: mode_t, admit: (HANDLE) -> Void) -> Int32 {
        // What stands if the private list cannot be built: nothing is made.
        var result = EACCES
        _ = CreationSecurity.with(mode: mode & 0o700) { security in
            let access = DWORD(READ_CONTROL) | DWORD(WRITE_DAC) | DWORD(DELETE)
            switch Native.open(
                relativeTo: directory, name: name, access: access, disposition: FILE_CREATE,
                options: Native.synchronous | FILE_NON_DIRECTORY_FILE | FILE_OPEN_REPARSE_POINT, security: security)
            {
            case .success(let created):
                defer { CloseHandle(created.handle) }
                // Without its stream it would be an empty file and no FIFO.
                if mark(created.handle, with: "") {
                    admit(created.handle)
                    result = 0
                } else {
                    remove(created.handle)
                    result = ENOTSUP
                }
            case .failure(let failure):
                result = failure.errorNumber
            }
            return result == 0 ? 0 : -1
        }
        return result
    }

    /// Room in the pipe, and so in what a descriptor may write before the
    /// reader has the pipe open.
    private static let capacity: ULONG = 65_536

    /// Removes the file open as `handle`, which must have delete access.
    private static func remove(_ handle: HANDLE) {
        _ = Native.setInformation(handle, Native.fileDispositionInformation, BOOLEAN(1))
    }

    /// Drops the FIFO whose marker has just been removed through this module.
    static func forget(_ marker: Marker) {
        let handle: HANDLE? = lock.withLock {
            guard let fifo = known.removeValue(forKey: marker) else { return nil }
            fifo.isNameless = true
            defer { fifo.listening = nil }
            return fifo.listening
        }
        if let handle { CloseHandle(handle) }
    }

    /// Drops FIFOs whose marker has been removed behind this module's back,
    /// as when Foundation deletes the folder it was in.
    private static func forgetRemoved() {
        let candidates = lock.withLock { known.values.filter { $0.descriptors == 0 } }
        for fifo in candidates {
            if let handle = openMarker(fifo.path) {
                let same = Marker(handle) == fifo.marker
                CloseHandle(handle)
                if same { continue }
            }
            forget(fifo.marker)
        }
    }

    // MARK: Opening

    /// How long a blocking `open` waits between looks for a reader: short
    /// against the time a reader takes to start, long enough not to spin.
    private static let connectInterval: DWORD = 2

    /// `open` on the marker's path. Returns a descriptor, or -1 with `errno` set.
    ///
    /// For writing, it is there once a reader has the FIFO open. For reading
    /// and writing it is there at once, as on a Mac, where such a descriptor
    /// is its own reader: what is written through it before the reader has
    /// the pipe open is kept for the reader. Reading through it is not
    /// provided; nor is opening the FIFO to read.
    func open(_ flags: Int32) -> Int32 {
        let mode = flags & O_ACCMODE
        guard mode == O_WRONLY || mode == O_RDWR else { return fail(ENOTSUP) }
        let nonBlocking = flags & O_NONBLOCK != 0

        while true {
            var failure: Int32 = ENXIO
            var description: Description?
            var hasReader = true
            let handle: HANDLE? = FIFO.lock.withLock {
                guard !isOver, !isNameless else { return nil }
                let process = GetCurrentProcess()
                if descriptors > 0 {
                    // A further writer shares the end the first one has.
                    var duplicate: HANDLE?
                    guard let spare, DuplicateHandle(process, spare, process, &duplicate, 0, false, DWORD(DUPLICATE_SAME_ACCESS))
                    else {
                        failure = EMFILE
                        return nil
                    }
                    descriptors += 1
                    description = shared
                    hasReader = connected
                    return duplicate
                }
                guard let server = listening else { return nil }
                // In no-wait mode this returns at once and says where things stand.
                if ConnectNamedPipe(server, nil) { hasReader = false }
                else {
                    switch Int32(bitPattern: GetLastError()) {
                    case ERROR_PIPE_CONNECTED:
                        break
                    case ERROR_PIPE_LISTENING:
                        hasReader = false
                    case ERROR_NO_DATA:
                        // A reader connected and has gone already. Make room for the next.
                        DisconnectNamedPipe(server)
                        hasReader = false
                    default:
                        failure = errorNumber(forWindowsError: GetLastError())
                        return nil
                    }
                }
                guard hasReader || mode == O_RDWR else { return nil }
                listening = nil
                DuplicateHandle(process, server, process, &spare, 0, false, DWORD(DUPLICATE_SAME_ACCESS))
                descriptors = 1
                connected = hasReader
                shared = Description(statusFlags: flags)
                description = shared
                return server
            }
            if let handle {
                let file = OpenFile(
                    handle: handle, kind: .fifoServer, access: mode,
                    description: description ?? Description(statusFlags: flags), closeOnExec: flags & O_CLOEXEC != 0, fifo: self)
                // The server end listened in no-wait mode. From here on it
                // waits or not as the descriptor's flags say; one that is
                // there before its reader finds the reader without waiting
                // (`readerArrived`).
                file.applyWaitMode()
                // If the table is full the entry goes, and closes the handle.
                return DescriptorTable.shared.insert(file)
            }
            // `ENXIO` means no reader has the FIFO open yet. A non-blocking
            // open reports that; a blocking one waits for the reader.
            guard failure == ENXIO, !nonBlocking, !FIFO.lock.withLock({ isOver || isNameless }) else { return fail(failure) }
            Sleep(FIFO.connectInterval)
        }
    }

    // MARK: Writing before the reader is there

    private static let listeningState: ULONG = 2
    private static let connectedState: ULONG = 3

    /// Whether the reader has the pipe open now, and whether it had and has
    /// gone. Asked of the pipe, which answers at once in either wait mode.
    /// Under `FIFO.lock`.
    private func readerArrived() -> (here: Bool, gone: Bool) {
        if connected { return (true, false) }
        guard let spare, let pipe = PipeLocalInformation.read(spare) else { return (false, true) }
        if pipe.namedPipeState == FIFO.connectedState {
            connected = true
            return (true, false)
        }
        return (false, pipe.namedPipeState != FIFO.listeningState)
    }

    /// What a write through a descriptor does before the pipe takes it.
    enum Early {
        /// The reader has the pipe open and nothing waits for it: write to the pipe.
        case proceed
        /// So many bytes were kept for the reader.
        case kept(Int)
        case failed(Int32)
    }

    /// Takes a write made before the reader has the pipe open, or while what
    /// was written before that is still being handed over.
    func writeEarly(_ buffer: UnsafeRawPointer?, _ count: Int, nonBlocking: Bool) -> Early {
        while true {
            let outcome: Early? = FIFO.lock.withLock {
                guard !isOver else { return .failed(EPIPE) }
                let reader = readerArrived()
                if reader.here, pending.isEmpty, !delivering { return .proceed }
                // A reader that came and went before anything reached it.
                if reader.gone { return .failed(EPIPE) }
                let room = Int(FIFO.capacity) - pending.count
                // Up to PIPE_BUF bytes go whole or not at all, as POSIX promises.
                let taken = count <= Int(PIPE_BUF) ? (room >= count ? count : 0) : min(room, count)
                guard taken > 0, let buffer else { return nonBlocking ? .failed(EAGAIN) : nil }
                pending.append(contentsOf: UnsafeRawBufferPointer(start: buffer, count: taken))
                startDelivering()
                return .kept(taken)
            }
            if let outcome { return outcome }
            // A blocking write waits for room, which the reader makes.
            Sleep(FIFO.connectInterval)
        }
    }

    /// Starts the thread that hands `pending` to the reader once it has the
    /// pipe open. Under `FIFO.lock`.
    private func startDelivering() {
        guard !delivering else { return }
        delivering = true
        let context = Unmanaged.passRetained(self).toOpaque()
        let routine: @convention(c) (UnsafeMutableRawPointer?) -> DWORD = { context in
            guard let context else { return 0 }
            let fifo = Unmanaged<FIFO>.fromOpaque(context).takeRetainedValue()
            while fifo.deliver() { Sleep(FIFO.connectInterval) }
            return 0
        }
        guard let thread = CreateThread(nil, 0, routine, context, 0, nil) else {
            Unmanaged<FIFO>.fromOpaque(context).release()
            delivering = false
            return
        }
        CloseHandle(thread)
    }

    /// One look by the delivering thread: whether to look again.
    private func deliver() -> Bool {
        FIFO.lock.withLock {
            guard !isOver, let spare else {
                pending = []
                delivering = false
                return false
            }
            let reader = readerArrived()
            if reader.gone {
                pending = []
                delivering = false
                return false
            }
            guard reader.here else { return true }
            // The pipe is empty and has room for all of it: nothing was
            // written to it before this.
            var written: DWORD = 0
            if !pending.isEmpty, WriteFile(spare, pending, DWORD(pending.count), &written, nil) {
                pending.removeFirst(Int(written))
            } else if !pending.isEmpty, GetLastError() != DWORD(ERROR_PIPE_LISTENING) {
                pending = []
            }
            guard pending.isEmpty else { return true }
            delivering = false
            return false
        }
    }

    /// Runs `body` with a handle on the pipe that may read and change its
    /// access control list, while the FIFO still has one.
    func withPipe<Result>(_ body: (HANDLE) -> Result) -> Result? {
        FIFO.lock.withLock {
            guard let handle = listening ?? spare else { return nil }
            return body(handle)
        }
    }

    /// A descriptor duplicated from one that writes to this FIFO now exists.
    func descriptorAdded() {
        FIFO.lock.withLock { descriptors += 1 }
    }

    /// A descriptor that wrote to this FIFO has been closed. When it was the
    /// last, the server end closes with it, and the reader sees end-of-file
    /// once it has read what was written.
    func descriptorClosed() {
        let last: HANDLE? = FIFO.lock.withLock {
            descriptors -= 1
            guard descriptors <= 0 else { return nil }
            isOver = true
            shared = nil
            defer { spare = nil }
            return spare
        }
        if let last { CloseHandle(last) }
    }
}

/// The Windows pipe name for a FIFO made with `mkfifo`, or nil if `path` is
/// not one. Not Apple API.
///
/// A FIFO made by this module is a named pipe, which a process that does not
/// use this module cannot open by the FIFO's path. Whoever starts the process
/// that reads the FIFO must pass it this name in place of the path.
public func _wsuPipeName(forFIFO path: String) -> String? {
    path.withCString { FIFO.find(path: extendedPath($0))?.pipeName }
}

/// Runs `body` with a handle on the pipe behind a FIFO made with `mkfifo`,
/// or returns nil if `path` is not one or its pipe has gone. Not Apple API.
///
/// The handle may read and change the pipe's access control list
/// (`READ_CONTROL` and `WRITE_DAC`), and is valid only while `body` runs. It
/// is for whoever starts the FIFO's reader under an identity the list does
/// not name yet: a sandboxed child (Docs/process-and-sandbox.md). Opening
/// the pipe by name to change its list would take the one place a reader has.
public func _wsuWithPipe<Result>(forFIFO path: String, _ body: (UnsafeMutableRawPointer) -> Result) -> Result? {
    guard let fifo = path.withCString({ FIFO.find(path: extendedPath($0)) }) else { return nil }
    return fifo.withPipe(body)
}

/// Whether the file open as `handle` is a FIFO's marker, whoever made the
/// FIFO. Not Apple API.
public func _wsuIsFIFO(_ handle: UnsafeMutableRawPointer) -> Bool {
    var size = LARGE_INTEGER()
    guard GetFileType(handle) == DWORD(FILE_TYPE_DISK), GetFileSizeEx(handle, &size), size.QuadPart == 0 else { return false }
    return FIFO.find(markerOpenAs: handle) != nil || FIFO.isMarker(handle)
}

/// Makes a FIFO named `name` in the folder open as `directory`, for a
/// sandboxed child that asked the launcher for one. Not Apple API.
///
/// A sandboxed child can change no access control list, so nothing it makes
/// can be kept from itself, and a profile may deny it the removal of a FIFO
/// (Docs/process-and-sandbox.md, "Kept from the child"). So the launcher
/// makes the FIFO for it, here: a marker with a list of its own, the private
/// one of `mode`'s owner bits, and no pipe. It can be seen (`lstat` reports
/// a FIFO) and not opened. `admit` is called with a handle that may read and
/// rewrite the marker's list, for the launcher to let the child see it.
/// Returns 0, or an error number: `EEXIST` when the name is taken.
public func _wsuMakeFIFO(
    in directory: UnsafeMutableRawPointer, named name: String, mode: mode_t, _ admit: (UnsafeMutableRawPointer) -> Void
) -> Int32 {
    FIFO.makeNode(in: directory, named: name, mode: mode, admit: admit)
}
