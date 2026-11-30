import CRT
import WinSDK

// Calls that work on an open descriptor.

/// The calling thread's error number. It is the C runtime's, so that an
/// error set here means the same to Foundation as it does to the app.
public var errno: Int32 {
    get { CRT.errno }
    set { CRT.errno = newValue }
}

/// Closes a descriptor.
///
/// The handle closes with it when the table owns the handle. A descriptor
/// borrowed from a `FileHandle` only stops being a descriptor: the file
/// handle still has its file open.
@discardableResult
public func close(_ fd: Int32) -> Int32 {
    DescriptorTable.shared.remove(fd) == nil ? -1 : 0
}

/// Reads up to `nbyte` bytes at the descriptor's position.
@discardableResult
public func read(_ fd: Int32, _ buf: UnsafeMutableRawPointer!, _ nbyte: Int) -> Int {
    guard nbyte >= 0 else { return Int(fail(EINVAL)) }
    guard let reference = DescriptorTable.shared.find(fd) else { return -1 }
    return withExtendedLifetime(reference) { reference.file.read(buf, nbyte) }
}

/// Writes up to `nbyte` bytes at the descriptor's position.
@discardableResult
public func write(_ fd: Int32, _ buf: UnsafeRawPointer!, _ nbyte: Int) -> Int {
    guard nbyte >= 0 else { return Int(fail(EINVAL)) }
    guard let reference = DescriptorTable.shared.find(fd) else { return -1 }
    return withExtendedLifetime(reference) { reference.file.write(buf, nbyte) }
}

/// Reads up to `nbyte` bytes at `offset` without moving the descriptor's position.
@discardableResult
public func pread(_ fd: Int32, _ buf: UnsafeMutableRawPointer!, _ nbyte: Int, _ offset: off_t) -> Int {
    guard nbyte >= 0, offset >= 0 else { return Int(fail(EINVAL)) }
    guard let reference = DescriptorTable.shared.find(fd) else { return -1 }
    return withExtendedLifetime(reference) { reference.file.read(buf, nbyte, at: offset) }
}

/// Writes the descriptor's file through to the device.
@discardableResult
public func fsync(_ fd: Int32) -> Int32 {
    guard let reference = DescriptorTable.shared.find(fd) else { return -1 }
    return withExtendedLifetime(reference) { reference.file.flush() }
}

/// Creates a pipe. `fds[0]` is the read end and `fds[1]` the write end.
@discardableResult
public func pipe(_ fds: UnsafeMutablePointer<Int32>!) -> Int32 {
    guard let fds else { return fail(EFAULT) }
    var attributes = SECURITY_ATTRIBUTES(
        nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: nil, bInheritHandle: false)
    var readEnd: HANDLE?, writeEnd: HANDLE?
    // Darwin's pipes hold 64 KB once they have grown; ask for that much.
    guard CreatePipe(&readEnd, &writeEnd, &attributes, 65_536), let readEnd, let writeEnd else { return failWithLastError() }

    // An entry that does not get a descriptor closes its handle as it goes.
    let writer = OpenFile(handle: writeEnd, kind: .pipe, access: O_WRONLY, description: Description(statusFlags: 0))
    let reading = DescriptorTable.shared.insert(
        OpenFile(handle: readEnd, kind: .pipe, access: O_RDONLY, description: Description(statusFlags: 0)))
    guard reading >= 0 else { return -1 }
    let writing = DescriptorTable.shared.insert(writer)
    guard writing >= 0 else {
        _ = DescriptorTable.shared.remove(reading)
        return fail(EMFILE)
    }
    fds[0] = reading
    fds[1] = writing
    return 0
}

/// Reports on the file a descriptor refers to.
@discardableResult
public func fstat(_ fd: Int32, _ buf: UnsafeMutablePointer<stat>!) -> Int32 {
    guard let reference = DescriptorTable.shared.find(fd) else { return -1 }
    return withExtendedLifetime(reference) { fileStatus(of: reference.file.handle, into: buf) }
}

/// Performs a control operation that takes no argument, such as `F_GETFL`.
@discardableResult
public func fcntl(_ fd: Int32, _ cmd: Int32) -> Int32 {
    control(fd, cmd, 0)
}

/// Performs a control operation that takes an integer, such as `F_SETFL`.
@discardableResult
public func fcntl(_ fd: Int32, _ cmd: Int32, _ value: Int32) -> Int32 {
    control(fd, cmd, value)
}

/// Performs a control operation that takes a pointer, such as `F_GETPATH`.
/// None of the operations provided takes one, so this fails with `EINVAL`
/// on an open descriptor.
@discardableResult
public func fcntl(_ fd: Int32, _ cmd: Int32, _ ptr: UnsafeMutableRawPointer) -> Int32 {
    guard DescriptorTable.shared.find(fd) != nil else { return -1 }
    return fail(EINVAL)
}

/// Waits until one of the descriptors is ready, or for `timeout` milliseconds.
///
/// A regular file or a directory is always ready. A pipe is readable when it
/// holds bytes; when its writer has gone it reports `POLLHUP`, and so does
/// the writing end of a pipe whose reader has gone, as on Darwin.
///
/// Windows cannot wait on an anonymous pipe: its handle is not an object a
/// wait function accepts, and Foundation's pipes are not opened for
/// overlapped reads either. So the descriptors are looked at again after a
/// pause until one is ready or the time is up. The pause starts at 1 ms, so
/// that a reply from a child process is seen about as promptly as a real
/// `poll` would see it, and grows by 1 ms for every 64 ms waited up to 10 ms,
/// so that a call which waits for minutes wakes a hundred times a second and
/// not a thousand.
@discardableResult
public func poll(_ fds: UnsafeMutablePointer<pollfd>!, _ nfds: nfds_t, _ timeout: Int32) -> Int32 {
    let count = Int(nfds)
    guard count == 0 || fds != nil else { return fail(EFAULT) }
    let start = monotonicMilliseconds()
    let deadline: Int64? = timeout < 0 ? nil : start + Int64(timeout)
    var timer = PauseTimer()
    defer { timer.close() }

    while true {
        var ready: Int32 = 0
        let now = monotonicMilliseconds()
        for index in 0..<count {
            fds[index].revents = 0
            // A negative descriptor is an entry to skip.
            guard fds[index].fd >= 0 else { continue }
            var found: Int32 = POLLNVAL
            if let reference = DescriptorTable.shared.find(fds[index].fd) {
                found = withExtendedLifetime(reference) { reference.file.readiness(for: Int32(fds[index].events), now: now) }
            }
            if found != 0 {
                fds[index].revents = Int16(truncatingIfNeeded: found)
                ready += 1
            }
        }
        if ready > 0 { return ready }
        if let deadline, now >= deadline { return 0 }
        var pause = min(1 + (now - start) / 64, 10)
        if let deadline { pause = min(pause, deadline - now) }
        timer.wait(milliseconds: max(pause, 1))
    }
}

/// Applies or removes an advisory lock on an open file.
///
/// The C symbol `flock` is exported as well, because Mac code reaches this
/// function with `@_silgen_name("flock")` where the structure of the same
/// name hides it. Both names are this one function over the same table.
@_cdecl("flock")
@discardableResult
public func flock(_ fd: Int32, _ operation: Int32) -> Int32 {
    guard let reference = DescriptorTable.shared.find(fd) else { return -1 }
    return withExtendedLifetime(reference) { reference.file.lock(operation) }
}

// MARK: Control

private func control(_ fd: Int32, _ command: Int32, _ value: Int32) -> Int32 {
    let table = DescriptorTable.shared
    switch command {
    case F_GETFD:
        guard let flag = table.closeOnExec(fd) else { return -1 }
        return flag ? FD_CLOEXEC : 0
    case F_SETFD:
        return table.closeOnExec(fd, set: value & FD_CLOEXEC != 0) == nil ? -1 : 0
    default:
        break
    }

    guard let reference = table.find(fd) else { return -1 }
    let file = reference.file
    return withExtendedLifetime(reference) {
        switch command {
        case F_GETFL:
            return file.access | file.description.statusFlags
        case F_SETFL:
            file.description.statusFlags = value
            file.applyWaitMode()
            return 0
        case F_DUPFD, F_DUPFD_CLOEXEC:
            guard value >= 0, value < DescriptorTable.limit else { return fail(EINVAL) }
            let process = GetCurrentProcess()
            var duplicate: HANDLE?
            guard DuplicateHandle(process, file.handle, process, &duplicate, 0, false, DWORD(DUPLICATE_SAME_ACCESS)),
                  let duplicate
            else { return failWithLastError() }
            // The new descriptor has a handle of its own, which the table
            // owns even where the original was borrowed. It shares the
            // status flags and the lock, as a duplicate does on POSIX.
            file.fifo?.descriptorAdded()
            return table.insert(
                OpenFile(
                    handle: duplicate, kind: file.kind, access: file.access, description: file.description,
                    closeOnExec: command == F_DUPFD_CLOEXEC, fifo: file.fifo),
                atLeast: value)
        case F_SETNOSIGPIPE:
            // There is no SIGPIPE on Windows: a write to a pipe whose reader
            // has gone always fails with EPIPE, which is what this asks for.
            return 0
        case F_FULLFSYNC:
            return file.flush()
        default:
            return fail(EINVAL)
        }
    }
}

// MARK: Reading and writing

extension OpenFile {
    /// Puts a pipe's end into the wait mode the status flags ask for.
    ///
    /// Windows keeps the mode with the end of the pipe, as POSIX keeps
    /// `O_NONBLOCK` with the open file description: duplicates of the handle
    /// share it, and so does Foundation if the handle is borrowed from one of
    /// its file handles. The other end of the pipe has a mode of its own.
    func applyWaitMode() {
        guard isPipe else { return }
        var state: DWORD = 0
        GetNamedPipeHandleStateW(handle, &state, nil, nil, nil, nil, 0)
        var mode = (state & DWORD(PIPE_READMODE_MESSAGE)) | DWORD(description.isNonBlocking ? PIPE_NOWAIT : PIPE_WAIT)
        waitModeApplied = SetNamedPipeHandleState(handle, &mode, nil, nil)
    }

    fileprivate func read(_ buffer: UnsafeMutableRawPointer?, _ count: Int, at offset: off_t? = nil) -> Int {
        guard canRead, kind != .fifoServer else { return Int(fail(EBADF)) }
        guard kind != .directory else { return Int(fail(EISDIR)) }
        if let offset { return read(buffer, count, atOffset: offset) }
        // A read of nothing must not wait for a pipe to have something.
        guard count > 0 else { return 0 }
        var length = DWORD(min(count, Int(Int32.max)))

        while true {
            if isPipe, description.isNonBlocking, !waitModeApplied {
                // The pipe could not be put into no-wait mode, so look before reading.
                var available: DWORD = 0
                guard PeekNamedPipe(handle, nil, 0, nil, &available, nil) else {
                    return GetLastError() == DWORD(ERROR_BROKEN_PIPE) ? 0 : Int(failWithLastError())
                }
                guard available > 0 else { return Int(fail(EAGAIN)) }
                length = min(length, available)
            }
            var done: DWORD = 0
            guard ReadFile(handle, buffer, length, &done, nil) else {
                switch Int32(bitPattern: GetLastError()) {
                case ERROR_BROKEN_PIPE, ERROR_HANDLE_EOF, ERROR_PIPE_NOT_CONNECTED:
                    // The writer has gone, or the file has ended.
                    return 0
                case ERROR_NO_DATA:
                    // An empty pipe in no-wait mode.
                    return Int(fail(EAGAIN))
                case ERROR_ACCESS_DENIED:
                    // The handle is not open for reading.
                    return Int(fail(EBADF))
                default:
                    return Int(failWithLastError())
                }
            }
            // A pipe reports nothing read when the other end wrote nothing,
            // which is not the end of the stream: that arrives as an error.
            if done == 0, isPipe {
                if description.isNonBlocking { return Int(fail(EAGAIN)) }
                continue
            }
            return Int(done)
        }
    }

    private func read(_ buffer: UnsafeMutableRawPointer?, _ count: Int, atOffset offset: off_t) -> Int {
        guard kind == .regularFile else { return Int(fail(ESPIPE)) }
        // Win32 moves the file pointer of a synchronous handle even for a read at
        // an explicit offset, so the position is put back afterwards.
        var position = LARGE_INTEGER()
        guard SetFilePointerEx(handle, LARGE_INTEGER(), &position, DWORD(FILE_CURRENT)) else { return Int(fail(ESPIPE)) }
        defer { SetFilePointerEx(handle, position, nil, DWORD(FILE_BEGIN)) }

        var overlapped = OVERLAPPED()
        overlapped.Offset = DWORD(truncatingIfNeeded: offset)
        overlapped.OffsetHigh = DWORD(truncatingIfNeeded: offset >> 32)
        var done: DWORD = 0
        guard ReadFile(handle, buffer, DWORD(min(count, Int(Int32.max))), &done, &overlapped) else {
            let code = GetLastError()
            if code == DWORD(ERROR_HANDLE_EOF) { return 0 }
            return Int(fail(code == DWORD(ERROR_ACCESS_DENIED) ? EBADF : errorNumber(forWindowsError: code)))
        }
        return Int(done)
    }

    fileprivate func write(_ buffer: UnsafeRawPointer?, _ count: Int) -> Int {
        guard canWrite, kind != .directory else { return Int(fail(EBADF)) }
        guard count > 0 else { return 0 }
        var length = DWORD(min(count, Int(Int32.max)))
        var done: DWORD = 0
        let written: Bool

        if isPipe {
            let nonBlocking = description.isNonBlocking && waitModeApplied
            // In no-wait mode a pipe takes what its waiting readers ask for
            // and then the rest only if all of the rest fits; it never takes
            // part of what is left. A write of up to PIPE_BUF bytes is
            // offered whole, so it goes through whole or not at all, as POSIX
            // promises. A longer one is cut to the room the pipe reports,
            // where it reports any, so that it makes progress.
            if nonBlocking, count > Int(PIPE_BUF), let pipe = PipeLocalInformation.read(handle), pipe.writeQuotaAvailable > 0 {
                length = min(length, pipe.writeQuotaAvailable)
            }
            written = WriteFile(handle, buffer, length, &done, nil)
            if written, done == 0, nonBlocking {
                // There is no room for it and nobody is reading: the write cannot proceed.
                description.noteStalledWrite(
                    at: monotonicMilliseconds(), room: PipeLocalInformation.read(handle)?.writeQuotaAvailable ?? 0)
                return Int(fail(EAGAIN))
            }
            if written { description.writeProceeded() }
        } else if kind == .regularFile, description.appends {
            // An offset of all ones means "the end of the file, whatever it
            // is when the write happens", which the file system applies
            // atomically. The position ends up after what was written.
            var overlapped = OVERLAPPED()
            overlapped.Offset = DWORD.max
            overlapped.OffsetHigh = DWORD.max
            written = WriteFile(handle, buffer, length, &done, &overlapped)
        } else {
            written = WriteFile(handle, buffer, length, &done, nil)
        }

        guard written else {
            switch Int32(bitPattern: GetLastError()) {
            case ERROR_BROKEN_PIPE, ERROR_NO_DATA, ERROR_PIPE_NOT_CONNECTED:
                // The reader has gone.
                return Int(fail(EPIPE))
            case ERROR_ACCESS_DENIED:
                // The handle is not open for writing.
                return Int(fail(EBADF))
            default:
                return Int(failWithLastError())
            }
        }
        return Int(done)
    }

    /// `fsync` and `F_FULLFSYNC`.
    fileprivate func flush() -> Int32 {
        guard kind == .regularFile || kind == .directory else { return fail(EINVAL) }
        if FlushFileBuffers(handle) { return 0 }
        guard GetLastError() == DWORD(ERROR_ACCESS_DENIED) else { return failWithLastError() }
        // Windows flushes only through a handle that may write, and POSIX
        // through any descriptor: Mac code opens a directory for reading and
        // calls fsync to make a rename in it durable. So the same file or
        // directory is opened once more, for writing, and flushed through
        // that. Where the user may not write to it at all there is nothing of
        // this process's to flush, and the call succeeds.
        let options = Native.synchronous | (kind == .directory ? FILE_DIRECTORY_FILE : FILE_NON_DIRECTORY_FILE)
        guard case .success(let writable) = Native.open(
            relativeTo: handle, name: "", access: DWORD(FILE_WRITE_DATA), disposition: FILE_OPEN, options: options)
        else { return 0 }
        defer { CloseHandle(writable.handle) }
        return FlushFileBuffers(writable.handle) ? 0 : failWithLastError()
    }

    // MARK: Readiness

    /// The events of `poll` that are true of this entry now, out of those
    /// asked for. `POLLHUP` is reported whether asked for or not.
    fileprivate func readiness(for events: Int32, now: Int64) -> Int32 {
        let reading = events & (POLLIN | POLLRDNORM), writing = events & POLLOUT
        switch kind {
        case .regularFile, .directory:
            return reading | writing
        case .characterDevice:
            var result = writing
            var mode: DWORD = 0
            // A console signals its handle when input is waiting. Other
            // devices, such as the null device, never make a reader wait.
            if reading != 0, !GetConsoleMode(handle, &mode) || WaitForSingleObject(handle, 0) == WAIT_OBJECT_0 {
                result |= reading
            }
            return result
        case .pipe, .fifoServer:
            var result: Int32 = 0
            if canRead, kind == .pipe {
                var available: DWORD = 0
                if PeekNamedPipe(handle, nil, 0, nil, &available, nil) {
                    if available > 0 { result |= reading }
                } else if GetLastError() == DWORD(ERROR_BROKEN_PIPE) {
                    result |= POLLHUP
                }
            }
            if canWrite {
                guard let pipe = PipeLocalInformation.read(handle) else { return result | writing }
                if pipe.namedPipeState == PipeLocalInformation.closingState {
                    result |= POLLHUP
                } else if writing != 0, description.mayWrite(at: now, room: pipe.writeQuotaAvailable) {
                    result |= writing
                }
            }
            return result
        }
    }

    // MARK: Locking

    /// Where the lock of `flock` is taken: one byte far beyond any real data.
    ///
    /// A Windows byte-range lock stops other handles reading and writing the
    /// bytes it covers, where a POSIX lock is advisory. Locking a byte no
    /// file reaches gives the advisory kind: it excludes other lockers, which
    /// lock the same byte, and gets in nobody's way otherwise.
    static let lockOffset: UInt64 = 0x7FFF_FFFF_0000_0000

    fileprivate func lock(_ operation: Int32) -> Int32 {
        let wanted = operation & ~LOCK_NB
        guard wanted == LOCK_SH || wanted == LOCK_EX || wanted == LOCK_UN else { return fail(EINVAL) }
        guard kind == .regularFile else { return fail(ENOTSUP) }

        var range = OVERLAPPED()
        range.Offset = DWORD(truncatingIfNeeded: OpenFile.lockOffset)
        range.OffsetHigh = DWORD(truncatingIfNeeded: OpenFile.lockOffset >> 32)

        let held = description.lockHeld
        if wanted == held { return 0 }
        if held != 0 {
            // Changing a shared lock into an exclusive one, or back, is
            // unlock then lock. It is not atomic: another locker can get in
            // between, and then this call waits, or with LOCK_NB fails and
            // leaves the file unlocked. BSD's flock behaves the same way.
            UnlockFileEx(handle, 0, 1, 0, &range)
            description.lockHeld = 0
        }
        if wanted == LOCK_UN { return 0 }

        var flags: DWORD = wanted == LOCK_EX ? DWORD(LOCKFILE_EXCLUSIVE_LOCK) : 0
        if operation & LOCK_NB != 0 { flags |= DWORD(LOCKFILE_FAIL_IMMEDIATELY) }
        guard LockFileEx(handle, flags, 0, 1, 0, &range) else {
            let code = GetLastError()
            return fail(code == DWORD(ERROR_LOCK_VIOLATION) || code == DWORD(ERROR_IO_PENDING)
                ? EWOULDBLOCK : errorNumber(forWindowsError: code))
        }
        description.lockHeld = wanted
        return 0
    }
}

// MARK: Pausing

/// Waits a few milliseconds at a time for `poll`.
///
/// `Sleep` rounds a short wait up to the system's clock interrupt, which is
/// 15.6 ms unless some process has asked for a finer one. A high-resolution
/// waitable timer waits the time asked for. Where the system has none,
/// `Sleep` it is.
private struct PauseTimer {
    private var timer: HANDLE?
    private var created = false

    mutating func wait(milliseconds: Int64) {
        if !created {
            created = true
            let highResolution: DWORD = 0x2, allAccess: DWORD = 0x1F_0003
            timer = CreateWaitableTimerExW(nil, nil, highResolution, allAccess)
        }
        if let timer {
            var due = LARGE_INTEGER()
            due.QuadPart = -milliseconds * 10_000
            if SetWaitableTimer(timer, &due, 0, nil, nil, false) {
                WaitForSingleObject(timer, INFINITE)
                return
            }
        }
        Sleep(DWORD(milliseconds))
    }

    mutating func close() {
        if let timer { CloseHandle(timer) }
        timer = nil
    }
}
