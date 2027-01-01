import CRT
import ShimSupport
import Synchronization
import WinSDK

// Processes, signals and the calling user.

// MARK: Resource usage

/// What `proc_pid_rusage` reports in its fourth form, for the fields Windows
/// keeps of a process:
/// - `ri_phys_footprint`: the memory charged to the process, its private
///   committed memory (`PrivateUsage`), whether in RAM or the page file.
/// - `ri_lifetime_max_phys_footprint`: the most it has had (`PeakPagefileUsage`).
/// - `ri_resident_size`: its working set.
/// - `ri_diskio_bytesread`, `ri_diskio_byteswritten`: the bytes its reads and
///   writes have moved, files and devices together (`IO_COUNTERS`).
/// - `ri_logical_writes`: the bytes it has written, counted as it writes
///   them, whatever became of the files since: the same count of its writes.
///   Windows keeps no other. It counts a write to a pipe or a device as one
///   to a file, and leaves out what a process puts in a file without a write
///   call: what it changes through a mapping of the file, and the space a
///   file takes when its size is set (Docs/process-and-sandbox.md, "What it
///   does not match").
public struct rusage_info_v4 {
    public var ri_resident_size: UInt64 = 0
    public var ri_phys_footprint: UInt64 = 0
    public var ri_diskio_bytesread: UInt64 = 0
    public var ri_diskio_byteswritten: UInt64 = 0
    public var ri_lifetime_max_phys_footprint: UInt64 = 0
    public var ri_logical_writes: UInt64 = 0

    public init() {}
}

/// The buffer `proc_pid_rusage` fills, whichever form it is.
public typealias rusage_info_t = UnsafeMutableRawPointer

public let RUSAGE_INFO_V4: Int32 = 4

/// Fills `buffer`, a `rusage_info_v4`, with the resource usage of the running
/// process `pid`, a Windows process ID. Returns 0, or -1 with `errno` set:
/// `ESRCH` when no such process is running, `EPERM` when it may not be read.
public func proc_pid_rusage(_ pid: Int32, _ flavor: Int32, _ buffer: UnsafeMutablePointer<rusage_info_t?>!) -> Int32 {
    guard flavor == RUSAGE_INFO_V4 else { unimplemented("proc_pid_rusage of a form other than RUSAGE_INFO_V4") }
    guard let buffer, pid > 0 else { return fail(EINVAL) }
    let access = DWORD(PROCESS_QUERY_LIMITED_INFORMATION) | DWORD(SYNCHRONIZE)
    guard let process = OpenProcess(access, false, DWORD(pid)) else {
        return fail(GetLastError() == DWORD(ERROR_ACCESS_DENIED) ? EPERM : ESRCH)
    }
    defer { CloseHandle(process) }
    // An exited process can still be opened while somebody holds a handle to it.
    guard WaitForSingleObject(process, 0) == DWORD(WAIT_TIMEOUT) else { return fail(ESRCH) }
    var memory = PROCESS_MEMORY_COUNTERS_EX()
    memory.cb = DWORD(MemoryLayout<PROCESS_MEMORY_COUNTERS_EX>.size)
    let measured = withUnsafeMutablePointer(to: &memory) {
        $0.withMemoryRebound(to: PROCESS_MEMORY_COUNTERS.self, capacity: 1) {
            K32GetProcessMemoryInfo(process, $0, DWORD(MemoryLayout<PROCESS_MEMORY_COUNTERS_EX>.size))
        }
    }
    var io = IO_COUNTERS()
    guard measured, GetProcessIoCounters(process, &io) else {
        return fail(GetLastError() == DWORD(ERROR_ACCESS_DENIED) ? EPERM : ESRCH)
    }
    var info = rusage_info_v4()
    info.ri_resident_size = UInt64(memory.WorkingSetSize)
    info.ri_phys_footprint = UInt64(memory.PrivateUsage)
    info.ri_lifetime_max_phys_footprint = UInt64(memory.PeakPagefileUsage)
    info.ri_diskio_bytesread = io.ReadTransferCount
    info.ri_diskio_byteswritten = io.WriteTransferCount
    info.ri_logical_writes = io.WriteTransferCount
    // The caller's storage is a `rusage_info_v4` seen as a pointer: its bytes are copied in.
    withUnsafeBytes(of: &info) { bytes in
        UnsafeMutableRawPointer(buffer).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
    }
    return 0
}

/// Sends a signal to a process.
///
/// A process ID is the Windows process ID, which is what Foundation's
/// `Process` reports. Windows has no signals, so what can be done is:
/// - Signal 0 tests whether the process exists.
/// - A signal that ends a process unless the process handles it ends it
///   here: `SIGKILL` and `SIGTERM`, the signals of a fault (`SIGSEGV`,
///   `SIGBUS`, `SIGILL`, `SIGFPE`, `SIGTRAP`, `SIGABRT`), and `SIGHUP`,
///   `SIGINT`, `SIGQUIT`, `SIGPIPE`, `SIGALRM`, `SIGUSR1` and `SIGUSR2`. The
///   process gets no chance to handle it or to clean up. Its exit code is
///   the one Foundation's `Process` reads back as "ended by this signal"
///   (`endingStatus`).
/// - Any other signal fails with `EINVAL`: one that stops or continues a
///   process, and one a process ignores unless it asks for it.
/// - A process group (an ID of zero or less) fails with `ENOTSUP`.
@discardableResult
public func kill(_ pid: pid_t, _ sig: Int32) -> Int32 {
    guard sig == 0 || endingStatus(forSignal: sig) != nil else { return fail(EINVAL) }
    guard pid > 0 else { return fail(ENOTSUP) }

    var access = DWORD(PROCESS_QUERY_LIMITED_INFORMATION) | DWORD(SYNCHRONIZE)
    if sig != 0 { access |= DWORD(PROCESS_TERMINATE) }
    guard let process = OpenProcess(access, false, DWORD(pid)) else {
        // A process that exists and may not be touched, or no process at all.
        return fail(GetLastError() == DWORD(ERROR_ACCESS_DENIED) ? EPERM : ESRCH)
    }
    defer { CloseHandle(process) }
    // A process that has exited can still be opened for as long as somebody
    // holds a handle to it. Its handle is signalled; a live one's is not.
    guard WaitForSingleObject(process, 0) == DWORD(WAIT_TIMEOUT) else { return fail(ESRCH) }
    guard sig != 0, let status = endingStatus(forSignal: sig) else { return 0 }
    guard TerminateProcess(process, status) else {
        return fail(GetLastError() == DWORD(ERROR_ACCESS_DENIED) ? EPERM : ESRCH)
    }
    return 0
}

/// The exit code a process is ended with for a signal that ends it, or nil
/// for a signal that does not end a process by itself.
///
/// It is the code Foundation's `Process` reads back as that signal
/// (`Process.terminationStatus`). For the signal of a fault it is the status
/// Windows ends a process with for that fault: `0xC0000000` and the signal's
/// number would, for some, be another fault's status (5, `SIGTRAP`, gives an
/// access violation's). For the others it is `0xC0000000` and the number.
private func endingStatus(forSignal signal: Int32) -> UINT? {
    switch signal {
    case SIGSEGV: return 0xC000_0005  // STATUS_ACCESS_VIOLATION
    case SIGBUS: return 0xC000_0006  // STATUS_IN_PAGE_ERROR
    case SIGILL: return 0xC000_001D  // STATUS_ILLEGAL_INSTRUCTION
    case SIGFPE: return 0xC000_008E  // STATUS_FLOAT_DIVIDE_BY_ZERO
    case SIGTRAP: return 0x8000_0003  // STATUS_BREAKPOINT
    case SIGABRT: return 0xC000_0409  // STATUS_STACK_BUFFER_OVERRUN, a fast failure
    case SIGKILL, SIGTERM, SIGHUP, SIGINT, SIGQUIT, SIGPIPE, SIGALRM, SIGUSR1, SIGUSR2: return 0xC000_0000 | UINT(signal)
    default: return nil
    }
}

/// Sets how the process handles a signal and returns the previous handler.
///
/// The C runtime delivers only the signals it knows. The others never arrive
/// on Windows, so setting a handler for one of them has nothing to do and
/// reports the default handler as the previous one.
@discardableResult
public func signal(_ sig: Int32, _ handler: sig_t!) -> sig_t! {
    switch sig {
    case SIGINT, SIGILL, SIGFPE, SIGSEGV, SIGTERM, SIGABRT, CRT.SIGBREAK:
        return CRT.signal(sig, handler)
    default:
        return nil
    }
}

/// The identifier of the user running the process: a stable, non-zero number
/// derived from the user's security identifier.
///
/// `fstat` and `lstat` report this number as `st_uid` for the files this
/// user owns and never for anybody else's; see Security.swift.
public func getuid() -> uid_t {
    Identity.currentUserNumber
}

/// The process's identifier: the Windows process ID, which Foundation's
/// `Process` and `ProcessInfo` report too.
public func getpid() -> pid_t {
    pid_t(bitPattern: GetCurrentProcessId())
}

/// Suspends the calling thread for a number of seconds. Returns the time left
/// unslept, which is always zero here because nothing interrupts the wait.
@discardableResult
public func sleep(_ seconds: UInt32) -> UInt32 {
    Sleep(DWORD(min(UInt64(seconds) * 1000, UInt64(UInt32.max - 1))))
    return 0
}

/// The message for an error number. The string belongs to the library and
/// stays valid for the life of the process.
public func strerror(_ errnum: Int32) -> UnsafeMutablePointer<CChar>! {
    errorMessages.withLock { messages in
        if let known = messages[errnum] { return known }
        let message = _strdup(darwinErrorMessages[errnum] ?? "Unknown error: \(errnum)")
        messages[errnum] = message
        return message
    }
}

/// Darwin's messages, which an app shows its user. The C runtime has others
/// for many of its errors ("Resource device" for `EBUSY`).
private let darwinErrorMessages: [Int32: String] = [
    0: "Undefined error: 0",
    EPERM: "Operation not permitted", ENOENT: "No such file or directory", ESRCH: "No such process",
    EINTR: "Interrupted system call", EIO: "Input/output error", ENXIO: "Device not configured",
    E2BIG: "Argument list too long", ENOEXEC: "Exec format error", EBADF: "Bad file descriptor",
    ECHILD: "No child processes", EDEADLK: "Resource deadlock avoided", ENOMEM: "Cannot allocate memory",
    EACCES: "Permission denied", EFAULT: "Bad address", EBUSY: "Resource busy", EEXIST: "File exists",
    EXDEV: "Cross-device link", ENODEV: "Operation not supported by device", ENOTDIR: "Not a directory",
    EISDIR: "Is a directory", EINVAL: "Invalid argument", ENFILE: "Too many open files in system",
    EMFILE: "Too many open files", ENOTTY: "Inappropriate ioctl for device", ETXTBSY: "Text file busy",
    EFBIG: "File too large", ENOSPC: "No space left on device", ESPIPE: "Illegal seek", EROFS: "Read-only file system",
    EMLINK: "Too many links", EPIPE: "Broken pipe", EDOM: "Numerical argument out of domain", ERANGE: "Result too large",
    EAGAIN: "Resource temporarily unavailable", EINPROGRESS: "Operation now in progress",
    EALREADY: "Operation already in progress", ENOTSOCK: "Socket operation on non-socket",
    EDESTADDRREQ: "Destination address required", EMSGSIZE: "Message too long",
    EPROTOTYPE: "Protocol wrong type for socket", ENOPROTOOPT: "Protocol not available",
    EPROTONOSUPPORT: "Protocol not supported", ENOTSUP: "Operation not supported",
    EOPNOTSUPP: "Operation not supported on socket", EAFNOSUPPORT: "Address family not supported by protocol family",
    EADDRINUSE: "Address already in use", EADDRNOTAVAIL: "Can't assign requested address", ENETDOWN: "Network is down",
    ENETUNREACH: "Network is unreachable", ENETRESET: "Network dropped connection on reset",
    ECONNABORTED: "Software caused connection abort", ECONNRESET: "Connection reset by peer",
    ENOBUFS: "No buffer space available", EISCONN: "Socket is already connected", ENOTCONN: "Socket is not connected",
    ETIMEDOUT: "Operation timed out", ECONNREFUSED: "Connection refused", ELOOP: "Too many levels of symbolic links",
    ENAMETOOLONG: "File name too long", EHOSTDOWN: "Host is down", EHOSTUNREACH: "No route to host",
    ENOTEMPTY: "Directory not empty", EDQUOT: "Disc quota exceeded", ESTALE: "Stale NFS file handle",
    ENOLCK: "No locks available", ENOSYS: "Function not implemented",
    EOVERFLOW: "Value too large to be stored in data type", ECANCELED: "Operation canceled",
    EILSEQ: "Illegal byte sequence", ENOATTR: "Attribute not found", EBADMSG: "Bad message", EPROTO: "Protocol error",
]

/// A copy of a string, in memory from `malloc`, for the caller to free.
public func strdup(_ s1: UnsafePointer<CChar>!) -> UnsafeMutablePointer<CChar>! {
    _strdup(s1)
}

/// Messages handed out by `strerror`, one allocation per error number.
private let errorMessages = Mutex<[Int32: UnsafeMutablePointer<CChar>]>([:])
