import WinSDK

// `flock`: Docs/darwin-descriptors.md, "flock".
//
// A POSIX lock belongs to the open file description. Every descriptor
// duplicated from it holds the lock, in whatever process, and the lock lasts
// until the last of them is closed. Mac code leans on that: it hands a
// worker process a locked descriptor, so that the lock outlives the app if
// the app dies. No single Windows mechanism behaves so, and two are used.
//
// 1. A byte-range lock, among the living. One byte far beyond any real data
//    is locked, shared or exclusive. The system arbitrates, and a blocking
//    request waits in the system. But such a lock belongs to the process
//    that took it: a child that inherits the handle does not hold it, and it
//    is gone when its taker dies.
//
// 2. A marker, for what the first cannot do. While a lock is held, its
//    description also holds a handle on a named kernel object whose name is
//    made from the file's identity and the kind of lock. The object exists
//    for as long as anybody has a handle on it. A child that inherits the
//    handle keeps the marker in existence by being alive, and knows nothing
//    of it. Whoever asks for a lock takes the byte first and then looks for
//    markers: a marker it finds while it holds the byte belongs to nobody
//    living, so it is a lock left with a child, and it counts.
//
// The marker is a kernel object and not a part of the file, such as an
// alternate data stream opened with sharing modes that mirror the two kinds
// of lock. That was measured and set aside: while a stream is held for an
// exclusive lock the whole file cannot be copied (`CopyFileEx` fails with a
// sharing violation), which no advisory lock may cause; creating the stream
// changes the file, needs the right to write to it, and fails on a file with
// the read-only attribute; and only some file systems have streams. A kernel
// object changes nothing on disk and blocks nothing. It is named by the
// file's identity, so it follows the file through a rename and outlasts its
// unlinking. It disappears by itself when its last holder has gone.

/// The marker of a held lock.
internal enum LockMarker {
    /// The two names for one file: what shared holders hold, and what an
    /// exclusive holder holds.
    struct Names {
        var shared: String
        var exclusive: String
    }

    /// The names for the file open as `handle`, or nil if the file system
    /// gives the file no identity. They are in the namespace all sessions
    /// share, so that a lock is seen from every session of the machine.
    static func names(for handle: HANDLE) -> Names? {
        var volume: UInt64 = 0
        var identifier: [UInt8] = []
        var wide = FILE_ID_INFO()
        if GetFileInformationByHandleEx(handle, FileIdInfo, &wide, DWORD(MemoryLayout<FILE_ID_INFO>.size)) {
            volume = wide.VolumeSerialNumber
            identifier = withUnsafeBytes(of: wide.FileId) { Array($0) }
        } else if let narrow = FileIdentity(handle) {
            volume = UInt64(narrow.volume)
            identifier = withUnsafeBytes(of: narrow.index) { Array($0) }
        }
        guard identifier.contains(where: { $0 != 0 }) else { return nil }
        let digits = identifier.reversed().map { byte in (byte < 16 ? "0" : "") + String(byte, radix: 16) }.joined()
        let stem = #"Global\WSU.flock.\#(String(volume, radix: 16)).\#(digits)"#
        return Names(shared: stem + ".shared", exclusive: stem + ".exclusive")
    }

    /// What looking for a marker found.
    private enum Presence {
        case absent
        case present
        /// The namespace could not be asked.
        case unknown
    }

    private static func presence(of name: String) -> Presence {
        if let found = name.withCString(encodedAs: UTF16.self, { OpenEventW(DWORD(SYNCHRONIZE), false, $0) }) {
            CloseHandle(found)
            return .present
        }
        switch Int32(bitPattern: GetLastError()) {
        case ERROR_FILE_NOT_FOUND: return .absent
        // It exists and its owner keeps others out, or the name is taken by
        // an object of another kind. Either way something has the name.
        case ERROR_ACCESS_DENIED, ERROR_INVALID_HANDLE: return .present
        default: return .unknown
        }
    }

    /// Whether either marker is there.
    static func isPresent(_ names: Names) -> Bool {
        [names.shared, names.exclusive].contains { if case .present = presence(of: $0) { true } else { false } }
    }

    /// What taking a marker came to.
    enum Outcome {
        /// The lock may be held, and this is the handle that marks it.
        case marked(HANDLE)
        /// The lock may be held, and it cannot be marked: it lasts for as
        /// long as this process holds it, and no child can be given it.
        case unmarked
        /// A lock left with a child process is in the way.
        case conflict
    }

    /// Looks for locks left with child processes, and marks the lock about to
    /// be held. The caller holds the file's byte in the mode it asks for, so
    /// nobody living holds a lock that conflicts, and nobody else is looking
    /// for or making a marker that would.
    static func take(_ mode: Int32, for names: Names) -> Outcome {
        switch presence(of: names.exclusive) {
        case .present: return .conflict
        case .unknown: return .unmarked
        case .absent: break
        }
        if mode == LOCK_EX {
            switch presence(of: names.shared) {
            case .present: return .conflict
            case .unknown: return .unmarked
            case .absent: break
            }
        }

        let name = mode == LOCK_EX ? names.exclusive : names.shared
        return withMarkerSecurity { security in make(name, mode, security) }
    }

    /// Makes the marker `name`, or for a shared lock joins the one there is.
    ///
    /// Any user may hold the marker beside its maker, which is how two users
    /// share a lock; nobody but its maker and the system may do anything else
    /// with it.
    private static func make(_ name: String, _ mode: Int32, _ security: UnsafeMutablePointer<SECURITY_ATTRIBUTES>?) -> Outcome {
        SetLastError(DWORD(NO_ERROR))
        if let made = name.withCString(encodedAs: UTF16.self, { CreateEventW(security, true, false, $0) }) {
            let existed = GetLastError() == DWORD(ERROR_ALREADY_EXISTS)
            if mode == LOCK_EX, existed {
                CloseHandle(made)
                return .conflict
            }
            return .marked(made)
        }
        // Somebody else's marker, which lets others hold it and no more.
        if mode == LOCK_SH, let joined = name.withCString(encodedAs: UTF16.self, { OpenEventW(DWORD(SYNCHRONIZE), false, $0) }) {
            return .marked(joined)
        }
        return mode == LOCK_EX && presence(of: name) == .present ? .conflict : .unmarked
    }

    /// What taking a lock on a directory came to.
    enum DirectoryOutcome {
        case held(HANDLE)
        case conflict
        /// The namespace of the markers is out of reach.
        case unavailable
    }

    /// Takes the lock on a directory, which has no byte to lock: the marker
    /// alone is the lock. Whoever locks a directory by the same steps takes
    /// part, whatever program it is.
    ///
    /// - Exclusive: make the exclusive marker, which must not have been
    ///   there; then look for a shared one, and if there is one, close the
    ///   marker just made.
    /// - Shared: look for the exclusive marker; make or join the shared one;
    ///   look for the exclusive marker again, and if there is one now, close
    ///   the shared one.
    ///
    /// Each makes its own marker before it looks for the other's for the last
    /// time, so of two that conflict at least one sees the other. Both may:
    /// then neither has the lock, and a request that may wait tries again.
    static func takeDirectory(_ mode: Int32, for names: Names) -> DirectoryOutcome {
        if mode == LOCK_SH {
            switch presence(of: names.exclusive) {
            case .present: return .conflict
            case .unknown: return .unavailable
            case .absent: break
            }
        }
        let made = withMarkerSecurity { security in make(mode == LOCK_EX ? names.exclusive : names.shared, mode, security) }
        switch made {
        case .conflict: return .conflict
        case .unmarked: return .unavailable
        case .marked(let marker):
            switch presence(of: mode == LOCK_EX ? names.shared : names.exclusive) {
            case .absent: return .held(marker)
            case .present:
                CloseHandle(marker)
                return .conflict
            case .unknown:
                CloseHandle(marker)
                return .unavailable
            }
        }
    }

    private static func withMarkerSecurity(_ body: (UnsafeMutablePointer<SECURITY_ATTRIBUTES>?) -> Outcome) -> Outcome {
        guard let user = Identity.currentUser, let system = Identity.system, let everyone = Identity.everyone else { return body(nil) }
        let size = MemoryLayout<ACL>.size
            + [user, system, everyone].reduce(0) { $0 + MemoryLayout<ACCESS_ALLOWED_ACE>.size + Int(GetLengthSid($1)) }
        let list = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { list.deallocate() }
        let entries = list.assumingMemoryBound(to: ACL.self)
        var descriptor = SECURITY_DESCRIPTOR()
        let all: DWORD = 0x1F_0003
        guard InitializeAcl(entries, DWORD(size), DWORD(ACL_REVISION)),
              AddAccessAllowedAce(entries, DWORD(ACL_REVISION), all, user),
              AddAccessAllowedAce(entries, DWORD(ACL_REVISION), all, system),
              AddAccessAllowedAce(entries, DWORD(ACL_REVISION), DWORD(SYNCHRONIZE), everyone),
              InitializeSecurityDescriptor(&descriptor, DWORD(SECURITY_DESCRIPTOR_REVISION)),
              SetSecurityDescriptorDacl(&descriptor, true, entries, false)
        else { return body(nil) }
        return withUnsafeMutablePointer(to: &descriptor) { descriptor in
            var attributes = SECURITY_ATTRIBUTES(
                nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: descriptor, bInheritHandle: false)
            return body(&attributes)
        }
    }
}

extension OpenFile {
    /// Where the byte-range lock is taken: one byte far beyond any real data.
    ///
    /// A Windows byte-range lock stops other handles reading and writing the
    /// bytes it covers, where a POSIX lock is advisory. Locking a byte no
    /// file reaches gives the advisory kind: it excludes other lockers, which
    /// lock the same byte, and gets in nobody's way otherwise. A process
    /// that does not use this module and locks this byte with `LockFileEx`
    /// takes part in the lock as far as the living go.
    static let lockOffset: UInt64 = 0x7FFF_FFFF_0000_0000

    private var lockRange: OVERLAPPED {
        var range = OVERLAPPED()
        range.Offset = DWORD(truncatingIfNeeded: OpenFile.lockOffset)
        range.OffsetHigh = DWORD(truncatingIfNeeded: OpenFile.lockOffset >> 32)
        return range
    }

    /// `flock`.
    func lock(_ operation: Int32) -> Int32 {
        let wanted = operation & ~LOCK_NB
        guard wanted == LOCK_SH || wanted == LOCK_EX || wanted == LOCK_UN else { return fail(EINVAL) }
        guard kind == .regularFile || kind == .directory else { return fail(ENOTSUP) }
        // A descriptor that a file handle owned and has closed is dead, and
        // its lock must not outlive it; nothing tells the table when that
        // happens, so it looks now.
        DescriptorTable.shared.releaseDead()

        let held = description.lockHeld
        if wanted == held { return 0 }
        if held != 0 {
            // Changing a shared lock into an exclusive one, or back, is
            // unlock then lock. It is not atomic: another locker can get in
            // between, and then this call waits, or with LOCK_NB fails and
            // leaves the file unlocked. BSD's flock behaves the same way.
            unlock()
        }
        if wanted == LOCK_UN { return 0 }

        let names = LockMarker.names(for: handle)
        if kind == .directory { return lockDirectory(wanted, names, waits: operation & LOCK_NB == 0) }
        var flags: DWORD = wanted == LOCK_EX ? DWORD(LOCKFILE_EXCLUSIVE_LOCK) : 0
        if operation & LOCK_NB != 0 { flags |= DWORD(LOCKFILE_FAIL_IMMEDIATELY) }
        let started = monotonicMilliseconds()
        while true {
            // Among the living, the system decides, and makes a blocking request wait.
            var range = lockRange
            guard LockFileEx(handle, flags, 0, 1, 0, &range) else {
                let code = GetLastError()
                return fail(code == DWORD(ERROR_LOCK_VIOLATION) || code == DWORD(ERROR_IO_PENDING)
                    ? EWOULDBLOCK : errorNumber(forWindowsError: code))
            }
            // Then the locks nobody living holds: those left with a child.
            switch names.map({ LockMarker.take(wanted, for: $0) }) ?? .unmarked {
            case .marked(let marker):
                description.holdLock(wanted, marker: marker)
                return 0
            case .unmarked:
                description.holdLock(wanted, marker: nil)
                return 0
            case .conflict:
                UnlockFileEx(handle, 0, 1, 0, &range)
                if operation & LOCK_NB != 0 { return fail(EWOULDBLOCK) }
                // A process's end cannot be waited for by name, so the
                // marker is looked for again after a pause, which grows from
                // 1 ms to 10 ms as `poll`'s does and for the same reasons.
                Sleep(DWORD(min(1 + (monotonicMilliseconds() - started) / 64, 10)))
            }
        }
    }

    /// `flock` on a directory. `LockFileEx` locks only a file's bytes, so the
    /// marker is the whole lock (`LockMarker.takeDirectory`).
    private func lockDirectory(_ wanted: Int32, _ names: LockMarker.Names?, waits: Bool) -> Int32 {
        guard let names else { return fail(ENOTSUP) }
        let started = monotonicMilliseconds()
        while true {
            switch LockMarker.takeDirectory(wanted, for: names) {
            case .held(let marker):
                description.holdLock(wanted, marker: marker)
                return 0
            case .unavailable: return fail(ENOTSUP)
            case .conflict:
                guard waits else { return fail(EWOULDBLOCK) }
                Sleep(DWORD(min(1 + (monotonicMilliseconds() - started) / 64, 10)))
            }
        }
    }

    /// Lets go of the lock held through this entry's description.
    private func unlock() {
        // The marker first and the byte after. So a marker whose holder is
        // alive never exists without that holder's byte being locked, and a
        // marker found with the byte free is known to be a child's.
        if let marker = description.dropLock() { CloseHandle(marker) }
        guard kind == .regularFile else { return }
        var range = lockRange
        UnlockFileEx(handle, 0, 1, 0, &range)
    }
}

// MARK: For the process launcher

/// Calls `launch` with the handles a child process must inherit, besides its
/// standard streams, so that it holds the `flock` locks held through
/// `descriptors`. Not Apple API.
///
/// On a Mac a child that is given a locked descriptor holds the lock for as
/// long as it lives, whatever becomes of its parent. Here that takes one
/// more handle per lock: the lock's marker (see the top of this file).
/// Whoever starts a process passes the descriptors it gives the child as
/// standard input, output and error, and adds the handles it is called with
/// to the handles the child inherits. The child needs to do nothing.
///
/// The handles exist, and can be inherited, only while `launch` runs: they
/// are duplicates made for this one launch and closed when it returns. The
/// rules for the caller:
/// - Create the child with an explicit list of the handles it inherits
///   (`PROC_THREAD_ATTRIBUTE_HANDLE_LIST`), holding these and its standard
///   streams. A process created with handle inheritance on and no list gets
///   every inheritable handle in this process, these included if it is
///   created while another launch is in here; a lock would then last as long
///   as that unrelated child. Foundation's `Process` creates children that
///   way.
/// - Do not keep the handles or close them.
///
/// A lock that has no marker, because the file has no identity on its volume
/// or the marker could not be made, yields no handle: it cannot be given to
/// a child, and lasts only as long as this process holds it.
public func _wsuWithLockHandles<Result>(
    heldThrough descriptors: [Int32], _ launch: ([UnsafeMutableRawPointer]) throws -> Result
) rethrows -> Result {
    var seen: [ObjectIdentifier] = []
    var handles: [UnsafeMutableRawPointer] = []
    for descriptor in descriptors {
        guard let reference = DescriptorTable.shared.find(descriptor) else { continue }
        let description = reference.file.description
        guard !seen.contains(ObjectIdentifier(description)) else { continue }
        seen.append(ObjectIdentifier(description))
        if let handle = description.inheritableMarker() { handles.append(handle) }
    }
    defer {
        for handle in handles { CloseHandle(handle) }
    }
    return try launch(handles)
}

/// Whether the lock held through a descriptor has a marker, and so can be
/// given to a child process. For tests.
public func _wsuLockCanBeInherited(_ descriptor: Int32) -> Bool {
    _wsuWithLockHandles(heldThrough: [descriptor]) { !$0.isEmpty }
}

/// Takes descriptors whose file handle has been closed or has gone out of
/// the table now, with the locks they held. Not Apple API: FoundationCompat
/// calls it when a file handle is closed, because nothing else tells the
/// table, which otherwise notices at the next `open` or `flock`.
public func _wsuReleaseDeadDescriptors() {
    DescriptorTable.shared.releaseDead()
}
