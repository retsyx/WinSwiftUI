import CRT
import ShimSupport
import WinSDK

// Processes, signals and the calling user.

/// Sends a signal to a process.
@discardableResult
public func kill(_ pid: pid_t, _ sig: Int32) -> Int32 {
    unimplemented()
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
        return withCRT { CRT.signal(sig, handler) }
    default:
        return nil
    }
}

/// The identifier of the user running the process.
///
/// Windows names a user by a security identifier, not a number. This is the
/// identifier's last component, which is unique among a machine's or a
/// domain's accounts. `fstat` and `lstat` report the same value as the owner
/// of every file; see `status(of:into:)`.
public func getuid() -> uid_t {
    currentUserIdentifier
}

private let currentUserIdentifier: uid_t = {
    var token: HANDLE?
    guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else { return 0 }
    defer { CloseHandle(token) }
    var size: DWORD = 0
    GetTokenInformation(token, TokenUser, nil, 0, &size)
    guard size > 0 else { return 0 }
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<TOKEN_USER>.alignment)
    defer { buffer.deallocate() }
    guard GetTokenInformation(token, TokenUser, buffer, size, &size),
          let sid = buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid,
          let count = GetSidSubAuthorityCount(sid), count.pointee > 0,
          let last = GetSidSubAuthority(sid, DWORD(count.pointee - 1))
    else { return 0 }
    return uid_t(last.pointee)
}()

/// Suspends the calling thread for a number of seconds. Returns the time left
/// unslept, which is always zero here because nothing interrupts the wait.
@discardableResult
public func sleep(_ seconds: UInt32) -> UInt32 {
    Sleep(DWORD(min(UInt64(seconds) * 1000, UInt64(UInt32.max - 1))))
    return 0
}

/// The message for an error number.
public func strerror(_ errnum: Int32) -> UnsafeMutablePointer<CChar>! {
    CRT.strerror(errnum)
}
