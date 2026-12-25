import CRT
import ShimSupport
import WinSDK

// Questions Mac code asks the system about itself: configuration strings, the
// processes there are, and the symbols a process has loaded. And `memmem`,
// which the C runtime lacks.

// MARK: confstr

/// The search path that finds the standard utilities.
public let _CS_PATH: Int32 = 1
/// A folder of the user's own, for files that last.
public let _CS_DARWIN_USER_DIR: Int32 = 65536
/// The user's temporary folder.
public let _CS_DARWIN_USER_TEMP_DIR: Int32 = 65537
/// A folder of the user's own, for files that can be made again.
public let _CS_DARWIN_USER_CACHE_DIR: Int32 = 65538

/// Copies a configuration string to `buf`, which holds `len` bytes, cut short
/// if it must be. Returns the size the whole string needs with the zero that
/// ends it, or 0 with `errno` set: `EINVAL` for a name there is not.
///
/// The three folders of Darwin's are there when this returns, open to the
/// user alone, and end in a slash: `%LOCALAPPDATA%\WSU\User` and
/// `%LOCALAPPDATA%\WSU\Caches`, by the process's own `LOCALAPPDATA`, and the
/// temporary folder Windows gives the process.
@discardableResult
public func confstr(_ name: Int32, _ buf: UnsafeMutablePointer<CChar>!, _ len: Int) -> Int {
    let folder: String?
    switch name {
    case _CS_DARWIN_USER_DIR: folder = privateUserFolder("User")
    case _CS_DARWIN_USER_CACHE_DIR: folder = privateUserFolder("Caches")
    case _CS_DARWIN_USER_TEMP_DIR: folder = _wsuMacPath(_wsuMacTemporaryFolder())
    default:
        errno = EINVAL
        return 0
    }
    guard let folder else { return 0 }
    let bytes = Array((folder.hasSuffix("/") ? folder : folder + "/").utf8CString)
    if let buf, len > 0 {
        let count = min(bytes.count, len)
        buf.update(from: bytes, count: count)
        buf[count - 1] = 0
    }
    return bytes.count
}

/// A folder of the layer's own below the user's local application data, made
/// if it is not there, in a Mac app's form. Nil with `errno` set if it cannot
/// be made, or is there and cannot be made the user's alone.
private func privateUserFolder(_ name: String) -> String? {
    func variable(_ name: String) -> String? {
        name.withCString(encodedAs: UTF16.self) { name in
            var value = [WCHAR](repeating: 0, count: 32_768)
            let length = Int(GetEnvironmentVariableW(name, &value, DWORD(value.count)))
            return length > 0 && length < value.count ? String(decoding: value[..<length], as: UTF16.self) : nil
        }
    }
    guard let local = variable("LOCALAPPDATA") ?? variable("USERPROFILE").map({ $0 + #"\AppData\Local"# }) else {
        errno = ENOENT
        return nil
    }
    let base = _wsuMacPath(local) + "/WSU", folder = base + "/" + name
    guard mkdirat(AT_FDCWD, base, 0o755) == 0 || errno == EEXIST else { return nil }
    if mkdirat(AT_FDCWD, folder, 0o700) == 0 { return folder }
    guard errno == EEXIST else { return nil }
    func isPrivate() -> Bool {
        var information = stat()
        guard lstat(folder, &information) == 0 else { return false }
        return information.st_mode & S_IFMT == S_IFDIR && information.st_uid == getuid() && information.st_mode & 0o077 == 0
    }
    if isPrivate() { return folder }
    guard fchmodat(AT_FDCWD, folder, 0o700, AT_SYMLINK_NOFOLLOW) == 0, isPrivate() else {
        errno = EACCES
        return nil
    }
    return folder
}

// MARK: Processes

/// Every process.
public let PROC_ALL_PIDS: Int32 = 1
/// The processes of a process group.
public let PROC_PGRP_ONLY: Int32 = 2
/// The processes of a terminal.
public let PROC_TTY_ONLY: Int32 = 3
/// The processes of a user, by the identity they act with.
public let PROC_UID_ONLY: Int32 = 4
/// The processes of a user, by the identity they were started with.
public let PROC_RUID_ONLY: Int32 = 5
/// The children of a process.
public let PROC_PPID_ONLY: Int32 = 6

/// Writes the process IDs of the running processes of one kind to `buffer`,
/// which holds `buffersize` bytes, and returns how many bytes it wrote. With
/// no buffer it returns how many bytes to have room for.
///
/// A process ID is the Windows process ID. A process whose user may not be
/// asked for is nobody's: it is left out of every user's.
@discardableResult
public func proc_listpids(_ type: UInt32, _ typeinfo: UInt32, _ buffer: UnsafeMutableRawPointer!, _ buffersize: Int32) -> Int32 {
    let size = MemoryLayout<pid_t>.size
    // Darwin leaves room for processes that start before the second call.
    guard let buffer else { return Int32((runningProcesses().count + 20) * size) }
    let found: [pid_t]
    switch Int32(bitPattern: type) {
    case PROC_ALL_PIDS: found = runningProcesses()
    case PROC_UID_ONLY, PROC_RUID_ONLY: found = runningProcesses().filter { user(ofProcess: $0) == typeinfo }
    case PROC_PPID_ONLY: found = children(ofProcess: typeinfo)
    case PROC_PGRP_ONLY, PROC_TTY_ONLY: unimplemented("proc_listpids by process group or terminal")
    default: return fail(EINVAL)
    }
    let count = min(found.count, max(0, Int(buffersize)) / size)
    found.withUnsafeBytes { if count > 0 { buffer.copyMemory(from: $0.baseAddress!, byteCount: count * size) } }
    return Int32(count * size)
}

/// Writes the process IDs of a process's children to `buffer`, which holds
/// `buffersize` bytes, and returns how many there are in it.
@discardableResult
public func proc_listchildpids(_ ppid: pid_t, _ buffer: UnsafeMutableRawPointer!, _ buffersize: Int32) -> Int32 {
    let bytes = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(bitPattern: ppid), buffer, buffersize)
    return bytes < 0 ? bytes : bytes / Int32(MemoryLayout<pid_t>.size)
}

private func runningProcesses() -> [pid_t] {
    var identifiers = [DWORD](repeating: 0, count: 1024)
    while true {
        let room = DWORD(identifiers.count * MemoryLayout<DWORD>.size)
        var written: DWORD = 0
        guard K32EnumProcesses(&identifiers, room, &written) else { return [] }
        // A full buffer may have left some out.
        guard written == room else {
            return identifiers.prefix(Int(written) / MemoryLayout<DWORD>.size).filter { $0 != 0 }.map { pid_t(bitPattern: $0) }
        }
        identifiers = [DWORD](repeating: 0, count: identifiers.count * 2)
    }
}

/// The number `getuid()` gives a process's user, or nil if it may not be asked.
private func user(ofProcess identifier: pid_t) -> uid_t? {
    guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(bitPattern: identifier)) else { return nil }
    defer { CloseHandle(process) }
    var token: HANDLE?
    guard OpenProcessToken(process, DWORD(TOKEN_QUERY), &token), let token else { return nil }
    defer { CloseHandle(token) }
    var size: DWORD = 0
    GetTokenInformation(token, TokenUser, nil, 0, &size)
    guard size > 0 else { return nil }
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<TOKEN_USER>.alignment)
    defer { buffer.deallocate() }
    guard GetTokenInformation(token, TokenUser, buffer, size, &size) else { return nil }
    let owner = buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid
    // The rule for files counts an administrator's group as the user when the
    // process is elevated. A process has a user, and never a group.
    if let owner, let current = Identity.currentUser, EqualSid(owner, current) { return getuid() }
    let number = Identity.userNumber(forOwner: owner)
    return number == getuid() ? nil : number
}

/// The processes a process started that are still running. Windows keeps the
/// number of the process that started each, and gives a number out again once
/// its process has ended: a child is not older than its parent.
private func children(ofProcess parent: DWORD) -> [pid_t] {
    guard let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0), snapshot != INVALID_HANDLE_VALUE else { return [] }
    defer { CloseHandle(snapshot) }
    let started = startTime(ofProcess: parent)
    var found: [pid_t] = []
    var entry = PROCESSENTRY32W()
    entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
    var more = Process32FirstW(snapshot, &entry)
    while more {
        if entry.th32ParentProcessID == parent, entry.th32ProcessID != parent {
            let time = startTime(ofProcess: entry.th32ProcessID)
            if started == nil || time == nil || time! >= started! { found.append(pid_t(bitPattern: entry.th32ProcessID)) }
        }
        more = Process32NextW(snapshot, &entry)
    }
    return found
}

private func startTime(ofProcess identifier: DWORD) -> UInt64? {
    guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, identifier) else { return nil }
    defer { CloseHandle(process) }
    var created = FILETIME(), ended = FILETIME(), kernel = FILETIME(), user = FILETIME()
    guard GetProcessTimes(process, &created, &ended, &kernel, &user) else { return nil }
    return UInt64(created.dwHighDateTime) << 32 | UInt64(created.dwLowDateTime)
}

// MARK: Symbols

/// The address of a symbol, or nil if there is none of the name.
///
/// The handle is `RTLD_DEFAULT`, which C defines as the pointer -2: every
/// module the process has loaded is searched, the program first. What is
/// found is what a Windows module exports, so a name Darwin alone has is nil.
public func dlsym(_ handle: UnsafeMutableRawPointer!, _ symbol: UnsafePointer<CChar>!) -> UnsafeMutableRawPointer! {
    guard handle == UnsafeMutableRawPointer(bitPattern: -2) else { unimplemented("dlsym with a handle other than RTLD_DEFAULT") }
    guard let symbol else { return nil }
    var modules = [HMODULE?](repeating: nil, count: 256)
    while true {
        let room = DWORD(modules.count * MemoryLayout<HMODULE?>.size)
        var needed: DWORD = 0
        guard K32EnumProcessModules(GetCurrentProcess(), &modules, room, &needed) else { return nil }
        let count = Int(needed) / MemoryLayout<HMODULE?>.size
        if needed <= room {
            for module in modules.prefix(count) {
                if let address = GetProcAddress(module, symbol) { return unsafeBitCast(address, to: UnsafeMutableRawPointer.self) }
            }
            return nil
        }
        modules = [HMODULE?](repeating: nil, count: count + 64)
    }
}

// MARK: Memory

/// The first place in `big` where the bytes of `little` are, or nil if there
/// is none. An empty `little` is at the start.
public func memmem(
    _ big: UnsafeRawPointer!, _ big_len: Int, _ little: UnsafeRawPointer!, _ little_len: Int
) -> UnsafeMutableRawPointer! {
    guard let big else { return nil }
    guard let little, little_len > 0 else { return UnsafeMutableRawPointer(mutating: big) }
    let first = Int32(little.load(as: UInt8.self))
    var place = big
    var left = big_len - little_len + 1
    while left > 0, let found = memchr(place, first, left) {
        if memcmp(found, little, little_len) == 0 { return found }
        let next = UnsafeRawPointer(found) + 1
        left -= next - place
        place = next
    }
    return nil
}
