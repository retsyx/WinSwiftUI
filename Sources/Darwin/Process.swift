import CRT
import Synchronization
import WinSDK

// Processes, signals and the calling user.

/// Sends a signal to a process.
///
/// A process ID is the Windows process ID, which is what Foundation's
/// `Process` reports. Windows has no signals, so what can be done is:
/// - Signal 0 tests whether the process exists.
/// - `SIGKILL` and `SIGTERM` end it. It gets no chance to clean up, whichever
///   of the two is sent. Its exit code is the one Foundation's `Process`
///   reads back as "ended by this signal".
/// - Any other signal fails with `EINVAL`.
/// - A process group (an ID of zero or less) fails with `ENOTSUP`.
@discardableResult
public func kill(_ pid: pid_t, _ sig: Int32) -> Int32 {
    guard sig == 0 || sig == SIGKILL || sig == SIGTERM else { return fail(EINVAL) }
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
    guard sig != 0 else { return 0 }
    guard TerminateProcess(process, 0xC000_0000 | UINT(sig)) else {
        return fail(GetLastError() == DWORD(ERROR_ACCESS_DENIED) ? EPERM : ESRCH)
    }
    return 0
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
        var buffer = [CChar](repeating: 0, count: 256)
        if errnum == ENOATTR {
            // The C runtime does not know this one.
            buffer = Array("Attribute not found".utf8CString)
        } else if strerror_s(&buffer, buffer.count, errnum) != 0 {
            buffer = Array("Unknown error: \(errnum)".utf8CString)
        }
        let message = _strdup(buffer)
        messages[errnum] = message
        return message
    }
}

/// Messages handed out by `strerror`, one allocation per error number.
private let errorMessages = Mutex<[Int32: UnsafeMutablePointer<CChar>]>([:])
