import WinSDK

// The descriptor table: Docs/darwin-descriptors.md, "The table".
//
// A descriptor is a small non-negative integer that names an entry here. The
// C runtime has a table of its own, which this module never touches: no
// function in the module makes, uses or closes a C runtime descriptor.

/// A lock for state that several threads read and change.
internal final class Lock: @unchecked Sendable {
    private let raw = UnsafeMutablePointer<SRWLOCK>.allocate(capacity: 1)

    init() { InitializeSRWLock(raw) }
    deinit { raw.deallocate() }

    func withLock<Result>(_ body: () throws -> Result) rethrows -> Result {
        AcquireSRWLockExclusive(raw)
        defer { ReleaseSRWLockExclusive(raw) }
        return try body()
    }
}

/// What duplicated descriptors have in common, as an open file description
/// does on POSIX: the status flags and the advisory lock. (They also share
/// the file position, which Windows keeps with the handles themselves.)
internal final class Description: @unchecked Sendable {
    private let lock = Lock()
    /// Held together by the calls that use a regular file's position or its
    /// lock, and alone while the file's descriptors go over to other handles
    /// (HeldFiles.swift). Taken before the table's lock.
    private let gate = UnsafeMutablePointer<SRWLOCK>.allocate(capacity: 1)
    private var flags: Int32
    private var heldLock: Int32 = 0
    private var marker: HANDLE?
    private var modeApplied = false
    private var stallBegan: Int64?
    private var lastStalledWrite: Int64 = 0
    private var roomWhenStalled: ULONG = 0

    init(statusFlags: Int32) {
        flags = statusFlags & Description.settableFlags
        InitializeSRWLock(gate)
    }

    /// When the last descriptor of the description has gone, so has its lock.
    deinit {
        if let marker { CloseHandle(marker) }
        gate.deallocate()
    }

    /// Calls `body` while the descriptors stay with the handles they have.
    func keepingHandles<Result>(_ body: () -> Result) -> Result {
        holdHandles()
        defer { letGoOfHandles() }
        return body()
    }

    /// The two halves of `keepingHandles`, both for one thread.
    func holdHandles() { AcquireSRWLockShared(gate) }
    func letGoOfHandles() { ReleaseSRWLockShared(gate) }

    /// Calls `body` while no call uses the position or the lock; nil, at
    /// once, when one does.
    func whileUnused<Result>(_ body: () -> Result) -> Result? {
        guard TryAcquireSRWLockExclusive(gate) != 0 else { return nil }
        defer { ReleaseSRWLockExclusive(gate) }
        return body()
    }

    /// The flags `F_SETFL` may change.
    static let settableFlags = O_NONBLOCK | O_APPEND

    /// `O_NONBLOCK` and `O_APPEND`, as set.
    var statusFlags: Int32 {
        get { lock.withLock { flags } }
        set { lock.withLock { flags = newValue & Description.settableFlags } }
    }

    var isNonBlocking: Bool { statusFlags & O_NONBLOCK != 0 }
    var appends: Bool { statusFlags & O_APPEND != 0 }

    /// The `flock` lock held through this description: 0, `LOCK_SH` or `LOCK_EX`.
    var lockHeld: Int32 { lock.withLock { heldLock } }

    /// Records the lock now held, with the handle that marks it as held for
    /// as long as anybody has that handle (see Locks.swift), if it has one.
    func holdLock(_ mode: Int32, marker: HANDLE?) {
        lock.withLock {
            heldLock = mode
            self.marker = marker
        }
    }

    /// Records that no lock is held. Returns the marker, for the caller to close.
    func dropLock() -> HANDLE? {
        lock.withLock {
            heldLock = 0
            defer { marker = nil }
            return marker
        }
    }

    /// A duplicate of the lock's marker that a child process can inherit, for
    /// the caller to close once the child exists. Nil if no lock is held or
    /// the lock has no marker.
    ///
    /// The child holds the marker and does nothing else with it, so the
    /// duplicate may be waited on (SYNCHRONIZE) and no more: the marker's
    /// maker may set it and rewrite its list, and a child, which may be a
    /// sandboxed one, is not to.
    func inheritableMarker() -> HANDLE? {
        lock.withLock {
            guard let marker else { return nil }
            let process = GetCurrentProcess()
            var copy: HANDLE?
            guard DuplicateHandle(process, marker, process, &copy, DWORD(SYNCHRONIZE), true, 0) else { return nil }
            return copy
        }
    }

    /// Whether a pipe's end has been put into the wait mode the flags ask for.
    var waitModeApplied: Bool {
        get { lock.withLock { modeApplied } }
        set { lock.withLock { modeApplied = newValue } }
    }

    // Whether a pipe can be written to without waiting.
    //
    // The room a pipe's writing end reports does not settle it. It reports
    // none both when the pipe is full and when a reader is waiting with a
    // buffer at least as large as the pipe, which is how a child process
    // waits for its input: a write fails in the first case and goes straight
    // to the reader in the second. And a pipe with a little room still
    // refuses a small write that needs more, since such a write goes through
    // whole or not at all.
    //
    // So a pipe counts as writable until a write to it has actually failed.
    // After that it counts as writable again when it reports more room than
    // it had at the failure, or else once a pause has passed, which grows
    // from 1 ms to 10 ms while the writes keep failing. A full pipe then
    // costs its writer a retry now and then instead of a spin, and a waiting
    // reader is never left waiting.

    /// A non-blocking write could not proceed. `room` is what the pipe reported then.
    func noteStalledWrite(at now: Int64, room: ULONG) {
        lock.withLock {
            if stallBegan == nil { stallBegan = now }
            lastStalledWrite = now
            roomWhenStalled = room
        }
    }

    /// A write to the pipe went through.
    func writeProceeded() {
        lock.withLock { stallBegan = nil }
    }

    /// Whether the pipe, which now reports `room`, is worth a write.
    func mayWrite(at now: Int64, room: ULONG) -> Bool {
        lock.withLock {
            guard let stallBegan else { return true }
            if room > roomWhenStalled { return true }
            return now - lastStalledWrite >= min(1 + (lastStalledWrite - stallBegan) / 64, 10)
        }
    }
}

/// One entry of the table: what a descriptor names.
internal final class OpenFile: @unchecked Sendable {
    enum Kind {
        case regularFile
        case directory
        case pipe
        /// The writing end of a FIFO made by `mkfifo`: the server end of a named pipe.
        case fifoServer
        case characterDevice
        /// A Winsock socket (Sockets.swift), whose handle is the entry's.
        case socket
    }

    /// Who closes the Win32 handle.
    enum Owner {
        /// The table: `close` closes the handle.
        case table
        /// One of the process's standard handles, which the process keeps.
        case standard
        /// An object outside this module, in practice a Foundation
        /// `FileHandle`, which is held weakly. When it has gone, or says it
        /// no longer has this handle open, the entry is dead.
        case lender(Lender)
        /// Nobody, as far as this entry is concerned: the entry has been
        /// taken out of the table and its handle is another owner's business.
        case released
    }

    struct Lender {
        weak var object: AnyObject?
        /// Whether the object still has the entry's handle open.
        let stillLends: @Sendable (AnyObject) -> Bool
    }

    let handle: HANDLE
    /// For a directory the entry holds no handle on: `handle` is then one on
    /// its volume. `DescriptorTable.find` opens the directory for each call,
    /// so that only what asks for the entry itself ever meets this.
    let unheld: UnheldDirectory?
    let kind: Kind
    /// `O_RDONLY`, `O_WRONLY` or `O_RDWR`.
    let access: Int32
    let description: Description
    /// The FIFO this entry writes to, for `Kind.fifoServer`.
    let fifo: FIFO?
    /// For `Kind.socket`.
    let socketOptions: SocketOptions?

    /// The descriptor has gone over to another handle on the file, which has
    /// its position and its lock now. The description's gate guards it.
    fileprivate(set) var isFormer = false

    // The table's lock guards these.
    /// Whether a descriptor still names the entry. A call that waits on a
    /// socket looks at it, so that `close` ends the wait.
    fileprivate var isOpen = true
    fileprivate(set) var owner: Owner
    /// `FD_CLOEXEC`. It is recorded and reported and has no other effect:
    /// no handle this module makes is inheritable, so a child process gets
    /// exactly the handles `Process` passes to it.
    fileprivate(set) var closeOnExec: Bool

    init(
        handle: HANDLE, kind: Kind, access: Int32, description: Description, owner: Owner = .table,
        closeOnExec: Bool = false, fifo: FIFO? = nil, socketOptions: SocketOptions? = nil, unheld: UnheldDirectory? = nil
    ) {
        self.handle = handle
        self.unheld = unheld
        self.kind = kind
        self.access = access
        self.description = description
        self.owner = owner
        self.closeOnExec = closeOnExec
        self.fifo = fifo
        self.socketOptions = socketOptions
    }

    /// The handle closes when the last reference goes: the table's, and that
    /// of any call still working on the entry, so a `close` on one thread
    /// never pulls the handle from under a `read` on another.
    deinit {
        if case .table = owner {
            if kind == .socket { OpenFile.closeSocket(handle) } else { CloseHandle(handle) }
        }
        fifo?.descriptorClosed()
    }

    var isPipe: Bool { kind == .pipe || kind == .fifoServer }
    var waitModeApplied: Bool {
        get { description.waitModeApplied }
        set { description.waitModeApplied = newValue }
    }
    var canRead: Bool { access != O_WRONLY }
    var canWrite: Bool { access != O_RDONLY }

    /// The kind of object a handle from elsewhere refers to.
    static func kind(of handle: HANDLE) -> Kind {
        switch GetFileType(handle) {
        case DWORD(FILE_TYPE_PIPE): return .pipe
        case DWORD(FILE_TYPE_DISK):
            var information = FILE_ATTRIBUTE_TAG_INFO()
            let size = DWORD(MemoryLayout<FILE_ATTRIBUTE_TAG_INFO>.size)
            if GetFileInformationByHandleEx(handle, FileAttributeTagInfo, &information, size),
               information.FileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 {
                return .directory
            }
            return .regularFile
        default: return .characterDevice
        }
    }

    /// The access mode a handle from elsewhere was opened with.
    static func access(of handle: HANDLE) -> Int32 {
        var granted: DWORD = 0
        guard Native.queryInformation(handle, Native.fileAccessInformation, into: &granted) >= 0 else { return O_RDWR }
        let reads = granted & DWORD(FILE_READ_DATA) != 0
        let writes = granted & DWORD(FILE_WRITE_DATA | FILE_APPEND_DATA) != 0
        return reads && writes ? O_RDWR : writes ? O_WRONLY : O_RDONLY
    }
}

/// An entry found for a call to work on. Holding `lender` keeps the object
/// that owns a borrowed handle, and so the handle, alive for the call.
internal struct Reference {
    let file: OpenFile
    let lender: AnyObject?
}

internal final class DescriptorTable: @unchecked Sendable {
    static let shared = DescriptorTable()

    /// One more than the highest descriptor the table hands out.
    static let limit = 65_536

    private let lock = Lock()
    private var entries: [OpenFile?] = []
    /// The lowest descriptor over each handle, so that asking a file handle
    /// for its descriptor is not a search. Entries die without notice, so
    /// what this finds is checked before it is believed.
    private var descriptors: [UInt: Int32] = [:]

    /// Descriptors 0, 1 and 2 start as entries over the standard handles.
    /// In a process that has no console the handles are not valid. The three
    /// numbers are taken all the same, so that the first descriptor opened is
    /// 3, as Mac code expects, and every call on them fails with `EBADF`.
    private init() {
        for (index, name) in [-10, -11, -12].enumerated() {
            let handle: HANDLE = GetStdHandle(DWORD(bitPattern: Int32(name))) ?? INVALID_HANDLE_VALUE
            let file = OpenFile(
                handle: handle, kind: OpenFile.kind(of: handle), access: index == 0 ? O_RDONLY : O_WRONLY,
                description: Description(statusFlags: 0), owner: .standard)
            entries.append(file)
            if handle != INVALID_HANDLE_VALUE, descriptors[Self.key(handle)] == nil {
                descriptors[Self.key(handle)] = Int32(index)
            }
        }
    }

    private static func key(_ handle: HANDLE) -> UInt { UInt(bitPattern: handle) }

    /// The object lending an entry's handle, and whether the entry is alive.
    /// Call with the lock held.
    private func liveness(of file: OpenFile) -> (alive: Bool, lender: AnyObject?) {
        guard case .lender(let lender) = file.owner else { return (true, nil) }
        guard let object = lender.object, lender.stillLends(object) else { return (false, nil) }
        return (true, object)
    }

    /// Takes the entry out of slot `index`. Call with the lock held, and let
    /// go of the result after releasing the lock: an entry's last reference
    /// may close a handle and tell the FIFO registry, which has its own lock.
    private func vacate(_ index: Int) -> OpenFile? {
        guard let file = entries[index] else { return nil }
        entries[index] = nil
        file.isOpen = false
        if descriptors[Self.key(file.handle)] == Int32(index) { descriptors[Self.key(file.handle)] = nil }
        return file
    }

    /// Puts an entry at the lowest free descriptor at or above `minimum`, as
    /// POSIX requires, and returns the descriptor. Returns -1 with `errno`
    /// set to `EMFILE` when the table is full.
    func insert(_ file: OpenFile, atLeast minimum: Int32 = 0) -> Int32 {
        var dead: [OpenFile] = []
        let descriptor: Int32 = lock.withLock {
            var index = Int(max(minimum, 0))
            while index < entries.count, let existing = entries[index] {
                if liveness(of: existing).alive {
                    index += 1
                } else {
                    // A dead entry's number is free.
                    if let vacated = vacate(index) { dead.append(vacated) }
                }
            }
            guard index < Self.limit else { return -1 }
            if index >= entries.count {
                entries.append(contentsOf: repeatElement(nil, count: index - entries.count + 1))
            }
            entries[index] = file
            let key = Self.key(file.handle)
            if let known = descriptors[key], known < index, let other = entries[Int(known)], other.handle == file.handle {
                // An entry with a lower number already names this handle.
            } else {
                descriptors[key] = Int32(index)
            }
            return Int32(index)
        }
        dead.removeAll()
        return descriptor >= 0 ? descriptor : fail(EMFILE)
    }

    /// What a descriptor names, for a call to work on, or nil with `errno`
    /// set to `EBADF` when the descriptor is closed, was never opened, or is
    /// dead. A directory the entry holds no handle on is open for as long as
    /// the caller has the result; `ENOENT` once it is removed.
    func find(_ descriptor: Int32) -> Reference? {
        guard let found = entry(descriptor) else { return nil }
        return found.file.unheld == nil ? found : opened(found.file).map { Reference(file: $0, lender: nil) }
    }

    /// An entry over a directory that `file` holds no handle on, with a handle.
    private func opened(_ file: OpenFile) -> OpenFile? {
        guard let handle = file.unheld?.open(on: file.handle) else { return nil }
        return OpenFile(
            handle: handle, kind: file.kind, access: file.access, description: file.description,
            closeOnExec: lock.withLock { file.closeOnExec })
    }

    /// What `find` finds, for a caller that keeps the handle: the descriptor
    /// holds its directory open from now on.
    func findHeld(_ descriptor: Int32) -> Reference? {
        guard let found = entry(descriptor) else { return nil }
        guard found.file.unheld != nil else { return found }
        guard let held = opened(found.file) else { return nil }
        let isTheSame = lock.withLock {
            guard entries[Int(descriptor)] === found.file else { return false }
            _ = vacate(Int(descriptor))
            entries[Int(descriptor)] = held
            descriptors[Self.key(held.handle)] = descriptor
            return true
        }
        guard isTheSame else {
            errno = EBADF
            return nil
        }
        return Reference(file: held, lender: nil)
    }

    /// The entry for a descriptor, as it is. Nil with `errno` set to `EBADF`
    /// when there is none.
    func entry(_ descriptor: Int32) -> Reference? {
        let (found, dead): (Reference?, OpenFile?) = lock.withLock {
            guard descriptor >= 0, descriptor < entries.count, let file = entries[Int(descriptor)] else { return (nil, nil) }
            let (alive, lender) = liveness(of: file)
            guard alive else { return (nil, vacate(Int(descriptor))) }
            // A standard descriptor of a process without that standard handle.
            // (The value also happens to be how Windows spells "this process",
            // so it must never reach a call that takes a handle.)
            guard file.handle != INVALID_HANDLE_VALUE else { return (nil, nil) }
            return (Reference(file: file, lender: lender), nil)
        }
        // A dead entry is let go of here, outside the lock.
        withExtendedLifetime(dead) {}
        if found == nil { errno = EBADF }
        return found
    }

    /// Takes a descriptor out of the table, as `close` does. Returns nil with
    /// `errno` set to `EBADF` if it names no live entry.
    func remove(_ descriptor: Int32) -> OpenFile? {
        var alive = false
        let removed: OpenFile? = lock.withLock {
            guard descriptor >= 0, descriptor < entries.count, let file = entries[Int(descriptor)] else { return nil }
            alive = liveness(of: file).alive
            return vacate(Int(descriptor))
        }
        guard removed != nil, alive else {
            errno = EBADF
            return nil
        }
        return removed
    }

    /// The descriptor of a live entry over `handle`, if there is one.
    func descriptor(forHandle handle: HANDLE) -> Int32? {
        let (found, dead): (Int32?, OpenFile?) = lock.withLock {
            guard let descriptor = descriptors[Self.key(handle)], let file = entries[Int(descriptor)], file.handle == handle
            else { return (nil, nil) }
            guard liveness(of: file).alive else { return (nil, vacate(Int(descriptor))) }
            return (descriptor, nil)
        }
        withExtendedLifetime(dead) {}
        return found
    }

    /// Points a descriptor at `replacement`, another handle on the same open
    /// file, which `lender` owns. The handle the descriptor had is the
    /// caller's to have closed: the table forgets it without closing it.
    /// Everything else about the descriptor stays: its flags, its lock, its
    /// number. Returns false, changing nothing, unless the descriptor names
    /// a live entry over `handle` that the table owns.
    func rebind(_ descriptor: Int32, from handle: HANDLE, to replacement: HANDLE, lender: OpenFile.Lender) -> Bool {
        let previous: OpenFile? = lock.withLock {
            guard descriptor >= 0, descriptor < entries.count, let file = entries[Int(descriptor)],
                  file.handle == handle, case .table = file.owner
            else { return nil }
            let renewed = OpenFile(
                handle: replacement, kind: file.kind, access: file.access, description: file.description,
                owner: .lender(lender), closeOnExec: file.closeOnExec, fifo: file.fifo)
            // Each entry tells the FIFO when it goes; there are two for a moment.
            file.fifo?.descriptorAdded()
            _ = vacate(Int(descriptor))
            file.owner = .released
            entries[Int(descriptor)] = renewed
            descriptors[Self.key(replacement)] = descriptor
            return file
        }
        return previous != nil
    }

    /// The regular files the table itself owns, each with its descriptor.
    func ownedRegularFiles() -> [(descriptor: Int32, file: OpenFile)] {
        lock.withLock {
            entries.enumerated().compactMap { index, entry in
                guard let entry, entry.kind == .regularFile, case .table = entry.owner else { return nil }
                return (Int32(index), entry)
            }
        }
    }

    /// Calls `body` with what `descriptor` names, for a call that uses the
    /// file's position or its lock: meanwhile a regular file's descriptors
    /// stay with the handles they have. Nil with `errno` set to `EBADF` when
    /// there is no such descriptor.
    func use<Result>(_ descriptor: Int32, _ body: (OpenFile) -> Result) -> Result? {
        while let reference = find(descriptor) {
            let file = reference.file
            let result: Result? = withExtendedLifetime(reference) {
                guard file.kind == .regularFile else { return body(file) }
                return file.description.keepingHandles { file.isFormer ? nil : body(file) }
            }
            if let result { return result }
        }
        return nil
    }

    /// Has `descriptor`, which names `file`, go on over another handle on
    /// the same file: the access, the description, and so the status flags
    /// and the lock, stay. Returns the entry taken out, whose handle closes
    /// with its last reference, for the caller to let go of; nil, with
    /// nothing changed, when the descriptor no longer names `file`. For who
    /// has the description to itself (`Description.whileUnused`).
    func replace(_ descriptor: Int32, naming file: OpenFile, withHandle replacement: HANDLE) -> OpenFile? {
        lock.withLock {
            guard descriptor >= 0, descriptor < entries.count, let current = entries[Int(descriptor)], current === file,
                  case .table = file.owner
            else { return nil }
            let renewed = OpenFile(
                handle: replacement, kind: file.kind, access: file.access, description: file.description,
                closeOnExec: file.closeOnExec)
            _ = vacate(Int(descriptor))
            entries[Int(descriptor)] = renewed
            descriptors[Self.key(replacement)] = descriptor
            file.isFormer = true
            return file
        }
    }

    /// Takes every dead entry out of the table: those borrowed from an object
    /// that has gone or has closed its handle. A dead entry is found anyway
    /// when its descriptor is next used or its number is wanted. This is for
    /// what must not wait until then: an entry's description may hold a
    /// lock, which lasts as long as the description does.
    func releaseDead() {
        let dead: [OpenFile] = lock.withLock {
            var found: [OpenFile] = []
            for index in entries.indices {
                if let file = entries[index], !liveness(of: file).alive, let vacated = vacate(index) { found.append(vacated) }
            }
            return found
        }
        // Let go of outside the lock.
        withExtendedLifetime(dead) {}
    }

    /// Whether a descriptor still names an entry that a call works on.
    func isOpen(_ file: OpenFile) -> Bool {
        lock.withLock { file.isOpen }
    }

    /// Whether the table owns the handle of a live entry.
    func owns(_ file: OpenFile) -> Bool {
        lock.withLock {
            if case .table = file.owner { return true }
            return false
        }
    }

    /// Reads or changes `FD_CLOEXEC`. Returns the flag as it was, or nil with
    /// `errno` set to `EBADF`.
    func closeOnExec(_ descriptor: Int32, set value: Bool? = nil) -> Bool? {
        guard let reference = entry(descriptor) else { return nil }
        return lock.withLock {
            let previous = reference.file.closeOnExec
            if let value { reference.file.closeOnExec = value }
            return previous
        }
    }

    /// How many descriptors are open. For tests.
    var count: Int {
        lock.withLock { entries.reduce(0) { $0 + ($1.map { liveness(of: $0).alive ? 1 : 0 } ?? 0) } }
    }
}

// MARK: For the other shim modules

// These are not Apple API. FoundationCompat uses them to give Foundation's
// file handles descriptors and to watch directories. A Win32 handle is passed
// as the raw pointer it is, so that callers need not agree on a spelling.

/// The Win32 handle behind a descriptor, or nil with `errno` set to `EBADF`.
/// `isOwned` says whether closing the descriptor closes the handle; if not,
/// the handle is borrowed from a file handle or is one of the process's
/// standard handles. Either way the handle stays where it is.
public func _wsuHandle(forDescriptor descriptor: Int32) -> (handle: UnsafeMutableRawPointer, isOwned: Bool)? {
    guard let reference = DescriptorTable.shared.findHeld(descriptor) else { return nil }
    return (reference.file.handle, DescriptorTable.shared.owns(reference.file))
}

/// The Win32 handle behind a descriptor, for a caller that gives it to
/// somebody else. Until `end`, which the thread that asked calls, it stays the
/// descriptor's: a folder renamed around the file by another thread, which
/// has the descriptor go over to another handle and closes this one
/// (HeldFiles.swift), waits.
public final class _WSUHeldHandle {
    public let handle: UnsafeMutableRawPointer
    /// As `_wsuHandle(forDescriptor:)` says it.
    public let isOwned: Bool
    private let reference: Reference

    fileprivate init(_ reference: Reference) {
        self.reference = reference
        handle = reference.file.handle
        isOwned = DescriptorTable.shared.owns(reference.file)
    }

    public func end() {
        if reference.file.kind == .regularFile { reference.file.description.letGoOfHandles() }
    }
}

/// Nil, with `errno` set to `EBADF`, when there is no such descriptor.
public func _wsuHoldHandle(forDescriptor descriptor: Int32) -> _WSUHeldHandle? {
    while let reference = DescriptorTable.shared.findHeld(descriptor) {
        let file = reference.file
        guard file.kind == .regularFile else { return _WSUHeldHandle(reference) }
        file.description.holdHandles()
        if !file.isFormer { return _WSUHeldHandle(reference) }
        file.description.letGoOfHandles()
    }
    return nil
}

/// Whether a descriptor names a socket, whose handle only Winsock's calls take.
public func _wsuIsSocket(descriptor: Int32) -> Bool {
    DescriptorTable.shared.find(descriptor)?.file.kind == .socket
}

/// The descriptor for a Win32 handle that `lender` owns.
///
/// If a live entry already names the handle, its descriptor is returned, so
/// asking twice gives the same number and a standard handle gives 0, 1 or 2.
/// Otherwise a new entry is made that borrows the handle: closing the
/// descriptor leaves the handle open, and once `lender` has gone or
/// `stillLends` answers false the descriptor is dead, as if closed.
/// `lender` is held weakly. Returns -1 with `errno` set if the table is full.
public func _wsuDescriptor(
    forHandle handle: UnsafeMutableRawPointer, lentBy lender: AnyObject,
    stillLends: @escaping @Sendable (AnyObject) -> Bool
) -> Int32 {
    if let known = DescriptorTable.shared.descriptor(forHandle: handle) { return known }
    let file = OpenFile(
        handle: handle, kind: OpenFile.kind(of: handle), access: OpenFile.access(of: handle),
        description: Description(statusFlags: 0),
        owner: .lender(OpenFile.Lender(object: lender, stillLends: stillLends)))
    return DescriptorTable.shared.insert(file)
}

/// Hands the open file behind a descriptor over to `lender`.
///
/// `replacement` is another handle on the same open file, which `lender`
/// owns and closes. The descriptor is pointed at it and from now on borrows
/// it: it stays usable for as long as `lender` lives and `stillLends` answers
/// true. `handle`, which the descriptor owned until now, must have been
/// closed by the caller, or be closed by it; the table does not close it.
/// Returns false, changing nothing, if the descriptor no longer owns `handle`.
@discardableResult
public func _wsuRebind(
    descriptor: Int32, from handle: UnsafeMutableRawPointer, to replacement: UnsafeMutableRawPointer,
    lentBy lender: AnyObject, stillLends: @escaping @Sendable (AnyObject) -> Bool
) -> Bool {
    DescriptorTable.shared.rebind(
        descriptor, from: handle, to: replacement, lender: OpenFile.Lender(object: lender, stillLends: stillLends))
}

/// A new handle on the directory a descriptor names, for the caller to read
/// change notifications from and to close. It is opened for overlapped
/// operations and follows the directory itself, wherever it is renamed to.
/// Returns nil with `errno` set: `EBADF`, or `ENOTDIR` if the descriptor
/// names something else.
public func _wsuOpenForChangeNotification(descriptor: Int32) -> UnsafeMutableRawPointer? {
    guard let entry = DescriptorTable.shared.entry(descriptor),
          let reference = DescriptorTable.shared.find(descriptor) else { return nil }
    guard reference.file.kind == .directory else {
        errno = ENOTDIR
        return nil
    }
    if entry.file.unheld != nil {
        return withExtendedLifetime(reference) { UnheldDirectory.openForChanges(reference.file.handle) }
    }
    return withExtendedLifetime(reference.lender) {
        // No synchronous option: the handle is for overlapped use.
        switch Native.open(
            relativeTo: reference.file.handle, name: "", access: DWORD(FILE_LIST_DIRECTORY), disposition: FILE_OPEN,
            options: FILE_DIRECTORY_FILE | FILE_OPEN_FOR_BACKUP_INTENT)
        {
        case .success(let opened): return opened.handle
        case .failure(let failure):
            errno = failure.errorNumber
            return nil
        }
    }
}

/// How many descriptors are open, counting 0, 1 and 2. For tests.
public func _wsuOpenDescriptorCount() -> Int {
    DescriptorTable.shared.count
}
