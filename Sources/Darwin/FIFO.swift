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
    struct Marker: Hashable {
        var volume: DWORD
        var index: UInt64

        init?(_ handle: HANDLE) {
            var information = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(handle, &information) else { return nil }
            volume = information.dwVolumeSerialNumber
            index = UInt64(information.nFileIndexHigh) << 32 | UInt64(information.nFileIndexLow)
        }
    }

    let marker: Marker
    /// The marker's path as `mkfifo` was given it, in Win32 form.
    let path: String
    /// The pipe's name in the pipe namespace, `\\.\pipe\...`.
    let pipeName: String

    // `FIFO.lock` guards the rest.
    /// The server end while no descriptor has it: listening for the reader.
    private var listening: HANDLE?
    /// The server end once a descriptor has it. That descriptor's entry owns it.
    private var connected: HANDLE?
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
            let name = #"\\.\pipe\wsu-fifo-\#(GetCurrentProcessId())-\#(randomName())"#
            let server = name.withCString(encodedAs: UTF16.self) {
                CreateNamedPipeW(
                    $0, DWORD(PIPE_ACCESS_OUTBOUND) | DWORD(FILE_FLAG_FIRST_PIPE_INSTANCE),
                    DWORD(PIPE_TYPE_BYTE) | DWORD(PIPE_NOWAIT) | DWORD(PIPE_REJECT_REMOTE_CLIENTS), 1, 65_536, 0, 0, &attributes)
            }
            guard let server, server != INVALID_HANDLE_VALUE, let marker = Marker(file) else {
                let code = GetLastError()
                if let server, server != INVALID_HANDLE_VALUE { CloseHandle(server) }
                remove(file)
                return fail(errorNumber(forWindowsError: code))
            }
            let fifo = FIFO(marker: marker, path: path, pipeName: name, server: server)
            lock.withLock { known[marker] = fifo }
            return 0
        }
    }

    /// Removes the file open as `handle`, which must have delete access.
    private static func remove(_ handle: HANDLE) {
        var information = FILE_DISPOSITION_INFO(DeleteFile: true)
        SetFileInformationByHandle(handle, FileDispositionInfo, &information, DWORD(MemoryLayout<FILE_DISPOSITION_INFO>.size))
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
            let handle: HANDLE? = FIFO.lock.withLock {
                guard !finished else { return nil }
                if let connected {
                    // A second writer shares the first one's end.
                    var duplicate: HANDLE?
                    let process = GetCurrentProcess()
                    guard DuplicateHandle(process, connected, process, &duplicate, 0, false, DWORD(DUPLICATE_SAME_ACCESS)) else {
                        failure = errorNumber(forWindowsError: GetLastError())
                        return nil
                    }
                    descriptors += 1
                    return duplicate
                }
                guard let server = listening else { return nil }
                // In no-wait mode this returns at once and says where things stand.
                if ConnectNamedPipe(server, nil) { return nil }
                switch Int32(bitPattern: GetLastError()) {
                case ERROR_PIPE_CONNECTED:
                    var mode = DWORD(PIPE_READMODE_BYTE) | DWORD(nonBlocking ? PIPE_NOWAIT : PIPE_WAIT)
                    SetNamedPipeHandleState(server, &mode, nil, nil)
                    listening = nil
                    connected = server
                    descriptors = 1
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
                // If the table is full the entry goes, and closes the handle.
                return DescriptorTable.shared.insert(OpenFile(
                    handle: handle, kind: .fifoServer, access: O_WRONLY, description: Description(statusFlags: flags),
                    closeOnExec: flags & O_CLOEXEC != 0, fifo: self))
            }
            // `ENXIO` means no reader has the FIFO open yet. A non-blocking
            // open reports that; a blocking one waits for the reader.
            guard failure == ENXIO, !nonBlocking, !FIFO.lock.withLock({ finished }) else { return fail(failure) }
            Sleep(FIFO.connectInterval)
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
        FIFO.lock.withLock {
            descriptors -= 1
            if descriptors <= 0 {
                connected = nil
                finished = true
            }
        }
    }
}

/// The Windows pipe name for a FIFO made with `mkfifo`, or nil if `path` is
/// not one. Not Apple API.
///
/// A FIFO made by this module is a named pipe, which a process that does not
/// use this module cannot open by the FIFO's path. Whoever starts the process
/// that reads the FIFO must pass it this name in place of the path.
public func _wsuPipeName(forFIFO path: String) -> String? {
    path.withCString { FIFO.find(path: windowsPath($0))?.pipeName }
}
