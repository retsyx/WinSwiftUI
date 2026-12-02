import WinSDK

// FIFOs: Docs/darwin-descriptors.md, "FIFOs".
//
// A Windows named pipe lives in the pipe namespace, not at a path in the file
// system. `mkfifo` therefore makes two things: the server end of a named pipe
// with a unique name, and an empty marker file at the path, so that the path
// exists and goes away with its folder. The pair is remembered here.
//
// This covers the one arrangement asked for: this process writes and another
// process reads. Whoever starts the reader passes it `_wsuPipeName(forFIFO:)`
// in place of the path.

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
    /// A FIFO made here carries one conversation. Once its descriptor has
    /// been closed, or its marker removed, there is nothing left to open.
    private var finished = false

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

    /// `mkfifo`: makes the marker file and the pipe. Returns 0, or -1 with `errno` set.
    static func make(path: String, mode: mode_t) -> Int32 {
        forgetRemoved()
        return CreationSecurity.with(mode: mode) { security in
            var attributes = SECURITY_ATTRIBUTES(
                nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: security, bInheritHandle: false)

            // The marker comes first: creating it is what fails with `EEXIST`
            // when the path is taken.
            let file = path.withCString(encodedAs: UTF16.self) {
                CreateFileW(
                    $0, DWORD(FILE_READ_ATTRIBUTES) | DWORD(DELETE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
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
            switch Native.createOutboundPipe(name: name, capacity: 65_536, security: security) {
            case .success(let server):
                let fifo = FIFO(marker: marker, path: path, pipeName: #"\\.\pipe\"# + name, server: server)
                lock.withLock { known[marker] = fifo }
                return 0
            case .failure(let failure):
                remove(file)
                return fail(failure.errorNumber)
            }
        }
    }

    /// Removes the file open as `handle`, which must have delete access.
    private static func remove(_ handle: HANDLE) {
        _ = Native.setInformation(handle, Native.fileDispositionInformation, BOOLEAN(1))
    }

    /// Drops the FIFO whose marker has just been removed through this module.
    static func forget(_ marker: Marker) {
        let handle: HANDLE? = lock.withLock {
            guard let fifo = known.removeValue(forKey: marker) else { return nil }
            fifo.finished = true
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
    func open(_ flags: Int32) -> Int32 {
        // Reading here, or both ends in one process, is not provided.
        guard flags & O_ACCMODE == O_WRONLY else { return fail(ENOTSUP) }
        let nonBlocking = flags & O_NONBLOCK != 0

        while true {
            var failure: Int32 = ENXIO
            var description: Description?
            let handle: HANDLE? = FIFO.lock.withLock {
                guard !finished else { return nil }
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
                    return duplicate
                }
                guard let server = listening else { return nil }
                // In no-wait mode this returns at once and says where things stand.
                if ConnectNamedPipe(server, nil) { return nil }
                switch Int32(bitPattern: GetLastError()) {
                case ERROR_PIPE_CONNECTED:
                    listening = nil
                    DuplicateHandle(process, server, process, &spare, 0, false, DWORD(DUPLICATE_SAME_ACCESS))
                    descriptors = 1
                    shared = Description(statusFlags: flags)
                    description = shared
                    return server
                case ERROR_PIPE_LISTENING:
                    return nil
                case ERROR_NO_DATA:
                    // A reader connected and has gone already. Make room for the next.
                    DisconnectNamedPipe(server)
                    return nil
                default:
                    failure = errorNumber(forWindowsError: GetLastError())
                    return nil
                }
            }
            if let handle {
                let file = OpenFile(
                    handle: handle, kind: .fifoServer, access: O_WRONLY,
                    description: description ?? Description(statusFlags: flags), closeOnExec: flags & O_CLOEXEC != 0, fifo: self)
                // The server end listened in no-wait mode. From here on it
                // waits or not as the descriptor's flags say.
                file.applyWaitMode()
                // If the table is full the entry goes, and closes the handle.
                return DescriptorTable.shared.insert(file)
            }
            // `ENXIO` means no reader has the FIFO open yet. A non-blocking
            // open reports that; a blocking one waits for the reader.
            guard failure == ENXIO, !nonBlocking, !FIFO.lock.withLock({ finished }) else { return fail(failure) }
            Sleep(FIFO.connectInterval)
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
            finished = true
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
