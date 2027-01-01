import WinSDK

// The sandbox: Docs/process-and-sandbox.md, "Enforcing it".
//
// A sandboxed child runs in an AppContainer, inside a job object. The
// AppContainer's identity has no access to the user's files; the launcher
// adds entries to the access control lists of the places the profile names,
// and takes the ones it added for one launch away again when the launch ends.
//
// There is no weaker mode. Every step here either succeeds or throws a
// message that says what could not be done and why, and `Process.run()`
// then starts nothing.

/// A security identifier in memory of its own, which never changes.
internal final class SecurityIdentifier: @unchecked Sendable {
    let pointer: UnsafeMutableRawPointer
    let subAuthorities: [UInt32]

    /// `S-1-<authority>-<subAuthorities...>`.
    init(authority: UInt8, subAuthorities: [UInt32]) {
        self.subAuthorities = subAuthorities
        pointer = UnsafeMutableRawPointer.allocate(byteCount: 8 + 4 * subAuthorities.count, alignment: 4)
        let bytes = pointer.assumingMemoryBound(to: UInt8.self)
        bytes[0] = 1
        bytes[1] = UInt8(subAuthorities.count)
        for index in 2..<7 { bytes[index] = 0 }
        bytes[7] = authority
        for (index, value) in subAuthorities.enumerated() {
            pointer.storeBytes(of: value.littleEndian, toByteOffset: 8 + 4 * index, as: UInt32.self)
        }
    }

    /// A copy of an identifier the system made.
    convenience init?(copying identifier: UnsafeMutableRawPointer) {
        let bytes = identifier.assumingMemoryBound(to: UInt8.self)
        guard bytes[0] == 1, bytes[1] <= 15, (2..<7).allSatisfy({ bytes[$0] == 0 }) else { return nil }
        let values = (0..<Int(bytes[1])).map {
            UInt32(littleEndian: identifier.loadUnaligned(fromByteOffset: 8 + 4 * $0, as: UInt32.self))
        }
        self.init(authority: bytes[7], subAuthorities: values)
    }

    deinit { pointer.deallocate() }

    var authority: UInt8 { pointer.assumingMemoryBound(to: UInt8.self)[7] }

    var text: String {
        "S-1-\(authority)" + subAuthorities.map { "-\($0)" }.joined()
    }

    /// Every packaged application: what most of Windows itself is readable to.
    static let allApplicationPackages = SecurityIdentifier(authority: 15, subAuthorities: [2, 1])

    /// The packages that have opted out of the above: the one group a
    /// less-privileged AppContainer belongs to. Windows grants it what a
    /// process cannot run without, such as the system directory.
    static let allRestrictedApplicationPackages = SecurityIdentifier(authority: 15, subAuthorities: [2, 2])

    /// The capability `registryRead`, as Windows derives it from that name
    /// (`DeriveCapabilitySidsFromName`; a test checks the two agree). It
    /// lets a less-privileged AppContainer read the parts of the machine's
    /// registry that grant it, which is most of `HKEY_LOCAL_MACHINE`.
    static let registryRead = SecurityIdentifier(
        authority: 15,
        subAuthorities: [3, 1024, 1_065_365_936, 1_281_604_716, 3_511_738_428, 1_654_721_687, 432_734_479, 3_232_135_806, 4_053_264_122, 3_456_934_681])
}

extension SecurityIdentifier {
    /// The user this process runs as.
    static let currentUser: SecurityIdentifier? = {
        var token: HANDLE?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else { return nil }
        defer { CloseHandle(token) }
        var size: DWORD = 0
        GetTokenInformation(token, TokenUser, nil, 0, &size)
        guard size > 0 else { return nil }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { storage.deallocate() }
        guard GetTokenInformation(token, TokenUser, storage, size, &size),
              let identifier = storage.load(as: TOKEN_USER.self).User.Sid
        else { return nil }
        return SecurityIdentifier(copying: identifier)
    }()
}

/// What every session of this user shares by name: the lock on access lists,
/// its sign of life, and the marker of a running launch.
///
/// The lists a launch changes, the notes of its grants and its AppContainer
/// belong to the user, whichever session a launch runs in, so the names are
/// in the namespace all sessions share (`Global\`). That namespace is also
/// every other user's. The lock's name therefore ends in the user's
/// identifier, and each object is made with a list that lets the user and
/// the system in and nobody else: no other user can open this user's lock,
/// hold it, or show life for a holder that has none. A user who makes an
/// object of one of the names first can keep this user's launches from
/// starting, and gains nothing else: a launch that cannot have the lock
/// starts nothing.
internal enum UserNamed {
    static func name(_ stem: String) -> String {
        "Global\\" + stem + (SecurityIdentifier.currentUser.map { "." + $0.text } ?? "")
    }

    /// Calls `body` with the security an object is to be made with, or with
    /// nil, the system's own, if that cannot be built.
    static func withSecurity<Result>(_ body: (UnsafeMutablePointer<SECURITY_ATTRIBUTES>?) -> Result) -> Result {
        var descriptor: PSECURITY_DESCRIPTOR?
        guard let user = SecurityIdentifier.currentUser,
              "D:P(A;;GA;;;\(user.text))(A;;GA;;;SY)".withCString(encodedAs: UTF16.self, {
                  ConvertStringSecurityDescriptorToSecurityDescriptorW($0, 1, &descriptor, nil)
              }), let descriptor
        else { return body(nil) }
        defer { LocalFree(descriptor) }
        var attributes = SECURITY_ATTRIBUTES(
            nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: descriptor, bInheritHandle: false)
        return body(&attributes)
    }
}

/// Access control lists, as far as the sandbox needs to read and change them.
internal enum AccessList {
    static let read: DWORD = 0x0012_00A9  // FILE_GENERIC_READ | FILE_GENERIC_EXECUTE
    static let modify: DWORD = 0x0013_01BF  // read, write, execute, delete: what `icacls` calls M
    /// `modify` without the right to write attributes (FILE_WRITE_ATTRIBUTES):
    /// what a child is granted on a place whose mode it may not change.
    static let modifyButAttributes: DWORD = 0x0013_00BF
    static let subtree: UInt8 = 0x03  // OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE
    /// For what is below the item only, not the item itself (INHERIT_ONLY_ACE).
    static let below: UInt8 = 0x08

    private static let inherited: UInt8 = 0x10
    private static let inheritOnly: UInt8 = 0x08
    private static let dacl: DWORD = 0x4
    private static let protectedDACL: DWORD = 0x8000_0000
    private static let unprotectedDACL: DWORD = 0x2000_0000

    /// One entry of a list, as far as it is understood.
    struct Entry {
        var pointer: UnsafeMutableRawPointer
        var type: UInt8
        var flags: UInt8
        var size: Int
        var mask: DWORD
        /// Present for plain allow and deny entries.
        var identifier: UnsafeMutableRawPointer?
        var isInherited: Bool { flags & AccessList.inherited != 0 }
        var isAllow: Bool { type == 0 }
    }

    // MARK: One change at a time

    // A list is changed by reading it, editing the copy and writing the copy
    // back, and the system then works out again what the items below
    // inherit. Two launches that change one list at once lose each other's
    // entries: measured, four threads each adding an entry to one folder
    // left 37 of 40 entries missing from the folder or a file below it
    // (`GrantRaceTests`). Two sandboxed launches of two apps, or of two test
    // workers, granting read on a runtime or an engine folder they share did
    // so, and a child was then refused its own interpreter's script ("can't
    // open file …\Engine\worker.py: [Errno 13]"). So every change a launch
    // makes to lists, the grants, their removal and the sweep of abandoned
    // ones, is made under one named mutex of the user's, and none is made
    // without it. The mutex is the user's in every session (`UserNamed`): the
    // lists, the notes of grants and the AppContainers are the user's, not a
    // session's, and a second session of the same user (a remote one) changes
    // the same lists.
    //
    // The wait for it has an end, since any program of the user's can hold a
    // named mutex, or be stopped while holding it. But the lock is held
    // honestly for long: the first grant of read access on a whole runtime
    // has the system rewrite the list of every file below it (measured: 3.1 s
    // for 20,000 files in 200 folders on an idle machine), a dozen apps that
    // share a new runtime each make one, and a launch that gave up after a
    // fixed wait and went ahead lost entries to the others (measured with
    // twelve test workers on a runtime of 18,797 items: a child could not
    // read its own standard library). So a wait ends only when the holder
    // shows no sign of life, or at a cap that no honest queue reaches:
    //
    // - Whoever holds the lock changes the state of an event all launches
    //   share (`beat`) when it takes the lock and twice a second while it
    //   holds it. A process that is stopped changes nothing.
    // - A launch that waits gives up when the event has kept its state for
    //   `lockWait`, or when it has waited `lockCap` in all.
    // - A launch that gave up has not got the lock, and changes no list. A
    //   launch that was to grant fails, with a message that says so; one that
    //   was to take its entries away leaves them to the next launch's sweep,
    //   as a launch whose app was killed does (they name a capability no
    //   process holds any more, and allow nobody anything).

    /// How a wait for the lock ended.
    enum Turn: Equatable {
        case held
        /// Not had, and why, in words for a message.
        case gaveUp(String)

        var isHeld: Bool { self == .held }
    }

    /// How long a launch waits for a holder that shows no sign of life, in
    /// milliseconds. Many of the beats an honest holder gives, two a second,
    /// and short enough that an app whose lock a stopped process holds is
    /// told so before its user gives up on it. Tests set a shorter one.
    nonisolated(unsafe) static var lockWait: DWORD = 30_000

    /// How long a launch waits for the lock in all, in milliseconds, while
    /// its holders do show life: far more than a dozen first grants on a
    /// runtime one after another take on a machine that is busy, and an end
    /// to waiting on a program that changes the event for ever. Tests set a
    /// shorter one.
    nonisolated(unsafe) static var lockCap: DWORD = 600_000

    static let lockName = UserNamed.name("WSU.sandbox.access-lists")

    /// The holders' sign of life: an event that every launch of this user
    /// shares by name, and whose state a holder changes. Nil if it cannot be
    /// had, and a wait is then bounded by `lockWait` alone.
    ///
    /// An event, and not memory shared by name: an ordinary user may not
    /// make shared memory in the namespace all sessions share, and may make
    /// an event there.
    nonisolated(unsafe) private static let beat: HANDLE? = UserNamed.withSecurity { security in
        (lockName + ".beat").withCString(encodedAs: UTF16.self) { CreateEventW(security, true, false, $0) }
    }

    /// Whether the event is set, which is all its state is.
    private static var beatState: Bool { beat.map { WaitForSingleObject($0, 0) == 0 } ?? false }

    /// Changes the event's state. A holder's doing only, so two changes
    /// never meet but a holder's own two threads', and one lost between
    /// those is made up by the next.
    static func raiseBeat() {
        guard let beat else { return }
        if beatState { ResetEvent(beat) } else { SetEvent(beat) }
    }

    /// Runs `body` with the lock on access lists, or, if the wait for it
    /// ended first, without it, telling `body` which: a body that was told
    /// it has no lock changes no list.
    static func withLock<Result>(
        quiet: DWORD = AccessList.lockWait, cap: DWORD = AccessList.lockCap, _ body: (Turn) throws -> Result
    ) rethrows -> Result {
        let made = UserNamed.withSecurity { security in
            lockName.withCString(encodedAs: UTF16.self) { CreateMutexW(security, false, $0) }
        }
        guard let mutex = made else {
            return try body(.gaveUp("the lock on access control lists could not be made (Windows error \(GetLastError()))"))
        }
        defer { CloseHandle(mutex) }
        let started = GetTickCount64()
        var seen = beatState
        var moved = started
        var turn: Turn?
        while turn == nil {
            // WAIT_OBJECT_0, or WAIT_ABANDONED: a launch died holding it, and the lock is this one's now.
            let waited = WaitForSingleObject(mutex, min(quiet, 250))
            let now = GetTickCount64()
            if waited == 0 || waited == 0x80 {
                turn = .held
            } else if waited != 0x102 {  // WAIT_TIMEOUT
                turn = .gaveUp("the lock on access control lists could not be waited for (Windows error \(GetLastError()))")
            } else {
                let state = beatState
                if state != seen {
                    seen = state
                    moved = now
                }
                if now - moved >= UInt64(quiet) {
                    turn = .gaveUp("whatever holds the lock on access control lists (\(lockName)) has shown no sign of life for \((now - moved) / 1000) seconds")
                } else if now - started >= UInt64(cap) {
                    turn = .gaveUp("the lock on access control lists (\(lockName)) was held by others for \((now - started) / 1000) seconds, the most a launch waits")
                }
            }
        }
        guard turn == .held else { return try body(turn!) }

        // The holder's sign of life, for as long as `body` runs.
        raiseBeat()
        let stop = CreateEventW(nil, true, false, nil)
        let stopNumber = UInt(bitPattern: stop)
        let finished = DispatchSemaphore(value: 0)
        if stop != nil {
            let ticker = Thread {
                while WaitForSingleObject(HANDLE(bitPattern: stopNumber), 500) == 0x102 { raiseBeat() }
                finished.signal()
            }
            ticker.name = "WSU access-list lock"
            ticker.start()
        }
        defer {
            if let stop {
                SetEvent(stop)
                finished.wait()
                CloseHandle(stop)
            }
            ReleaseMutex(mutex)
        }
        return try body(.held)
    }

    /// Whether the item open as `handle` has been removed since it was
    /// opened: it is being deleted, or has no name left. What is done to the
    /// list of such an item fails, or changes what nobody will open again.
    static func hasGone(_ handle: HANDLE) -> Bool {
        var information = FILE_STANDARD_INFO()
        guard GetFileInformationByHandleEx(handle, FileStandardInfo, &information, DWORD(MemoryLayout<FILE_STANDARD_INFO>.size))
        else { return false }
        return information.DeletePending != 0 || information.NumberOfLinks == 0
    }

    /// Opens a file or directory to read and change its list. A symbolic
    /// link or junction is opened itself, never followed. By the
    /// extended-length form, so that a path past MAX_PATH opens too.
    static func open(_ path: String, write: Bool = true) -> HANDLE? {
        let access: DWORD = write ? 0x0006_0000 : 0x0002_0000  // READ_CONTROL (| WRITE_DAC)
        let handle = _wsuExtendedPath(path).withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        return handle
    }

    /// Reads the list of an open object and hands its entries to `body`.
    /// A missing list, which lets everyone in, is given as nil.
    static func read<Result>(
        _ handle: HANDLE, type: SE_OBJECT_TYPE = SE_FILE_OBJECT, _ body: ([Entry]?, _ isProtected: Bool) -> Result
    ) -> Result? {
        var list: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        guard GetSecurityInfo(handle, type, dacl, nil, nil, &list, nil, &descriptor) == DWORD(ERROR_SUCCESS) else { return nil }
        defer { LocalFree(descriptor) }
        var control: WORD = 0
        var revision: DWORD = 0
        GetSecurityDescriptorControl(descriptor, &control, &revision)
        guard let list else { return body(nil, control & 0x1000 != 0) }
        var entries: [Entry] = []
        for index in 0..<DWORD(list.pointee.AceCount) {
            var pointer: UnsafeMutableRawPointer?
            guard GetAce(list, index, &pointer), let pointer else { continue }
            let header = pointer.load(as: ACE_HEADER.self)
            let plain = header.AceType == 0 || header.AceType == 1
            entries.append(Entry(
                pointer: pointer, type: header.AceType, flags: header.AceFlags, size: Int(header.AceSize),
                mask: pointer.load(fromByteOffset: 4, as: DWORD.self), identifier: plain ? pointer + 8 : nil))
        }
        return body(entries, control & 0x1000 != 0)
    }

    /// Generic rights in a mask, spelled out as the file rights they stand for.
    static func specific(_ mask: DWORD) -> DWORD {
        var result = mask & 0x0FFF_FFFF
        if mask & 0x8000_0000 != 0 { result |= 0x0012_0089 }
        if mask & 0x4000_0000 != 0 { result |= 0x0012_0116 }
        if mask & 0x2000_0000 != 0 { result |= 0x0012_00A0 }
        if mask & 0x1000_0000 != 0 { result |= 0x001F_01FF }
        return result
    }

    /// Whether the object itself already allows `mask` to one of the identifiers.
    static func allows(_ handle: HANDLE, mask: DWORD, toAnyOf identifiers: [SecurityIdentifier]) -> Bool {
        read(handle) { entries, _ in
            guard let entries else { return true }
            var granted: DWORD = 0
            for entry in entries where entry.isAllow && entry.flags & inheritOnly == 0 {
                guard let identifier = entry.identifier, identifiers.contains(where: { EqualSid(identifier, $0.pointer) }) else { continue }
                granted |= specific(entry.mask)
            }
            return granted & mask == mask
        } ?? false
    }

    /// Rewrites the list of an open object: entries of its own for the
    /// identifiers `removing` picks are dropped, one denying `denying` is put
    /// before the explicit entries that stay, where Windows reads a denial
    /// before anything that allows, and one allowing `adding` is put after
    /// them. Entries the object inherits are left to the system, which works
    /// them out again. Returns a Windows error code, 0 for success.
    static func edit(
        _ handle: HANDLE, type: SE_OBJECT_TYPE = SE_FILE_OBJECT, removing: (UnsafeMutableRawPointer) -> Bool,
        adding: (identifier: SecurityIdentifier, mask: DWORD, flags: UInt8)?,
        denying: (identifier: SecurityIdentifier, mask: DWORD)? = nil
    ) -> DWORD {
        var list: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        let status = GetSecurityInfo(handle, type, dacl, nil, nil, &list, nil, &descriptor)
        guard status == DWORD(ERROR_SUCCESS) else { return status }
        defer { LocalFree(descriptor) }
        // No list at all lets everyone in. Adding an entry would make a
        // list, and shut out everyone else.
        guard let list else { return 0 }
        var control: WORD = 0
        var revision: DWORD = 0
        GetSecurityDescriptorControl(descriptor, &control, &revision)
        let isProtected = control & 0x1000 != 0

        var kept: [(pointer: UnsafeMutableRawPointer, size: Int)] = []
        for index in 0..<DWORD(list.pointee.AceCount) {
            var pointer: UnsafeMutableRawPointer?
            guard GetAce(list, index, &pointer), let pointer else { continue }
            let header = pointer.load(as: ACE_HEADER.self)
            if header.AceFlags & inherited != 0 { continue }
            if header.AceType == 0 || header.AceType == 1, removing(pointer + 8) { continue }
            kept.append((pointer, Int(header.AceSize)))
        }
        var size = MemoryLayout<ACL>.size + kept.reduce(0) { $0 + $1.size }
        if let adding { size += 8 + Int(GetLengthSid(adding.identifier.pointer)) }
        if let denying { size += 8 + Int(GetLengthSid(denying.identifier.pointer)) }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { storage.deallocate() }
        let rewritten = storage.assumingMemoryBound(to: ACL.self)
        let listRevision = DWORD(list.pointee.AclRevision)
        guard InitializeAcl(rewritten, DWORD(size), listRevision) else { return GetLastError() }
        if let denying {
            guard AddAccessDeniedAceEx(rewritten, listRevision, 0, denying.mask, denying.identifier.pointer) else { return GetLastError() }
        }
        for entry in kept {
            guard AddAce(rewritten, listRevision, DWORD.max, entry.pointer, DWORD(entry.size)) else { return GetLastError() }
        }
        if let adding {
            guard AddAccessAllowedAceEx(rewritten, listRevision, DWORD(adding.flags), adding.mask, adding.identifier.pointer)
            else { return GetLastError() }
        }
        var information = dacl
        if type == SE_FILE_OBJECT { information |= isProtected ? protectedDACL : unprotectedDACL }
        let code = SetSecurityInfo(handle, type, information, nil, nil, rewritten, nil)
        guard code == DWORD(ERROR_SUCCESS), type == SE_FILE_OBJECT else { return code }
        restoreMark(handle, isProtected: isProtected, wasAutoInherited: control & 0x0400 != 0)
        return code
    }

    /// Whether the object's own list, not what it inherits, has an entry that
    /// allows `mask` to the identifier on the object itself and on nothing
    /// below it: the form `addOwnEntry` writes.
    static func hasOwnEntry(_ handle: HANDLE, mask: DWORD, for identifier: SecurityIdentifier) -> Bool {
        read(handle) { entries, _ in
            (entries ?? []).contains { entry in
                entry.isAllow && !entry.isInherited && entry.flags & (subtree | inheritOnly) == 0 && specific(entry.mask) & mask == mask
                    && entry.identifier.map { EqualSid($0, identifier.pointer) } == true
            }
        } ?? false
    }

    /// Adds to an open object's own list an entry that allows `mask` to the
    /// identifier on the object itself and on nothing below it, and writes
    /// the list as it then is: nothing below is looked at or rewritten, as it
    /// is when `edit` writes a list. Returns a Windows error code, 0 for
    /// success.
    ///
    /// With `flags`, the entry is one that what is below would inherit, and
    /// has not: the list of a folder whose grant did not get below, which
    /// tests build with it.
    static func addOwnEntry(_ handle: HANDLE, mask: DWORD, for identifier: SecurityIdentifier, flags: UInt8 = 0) -> DWORD {
        var list: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        let status = GetSecurityInfo(handle, SE_FILE_OBJECT, dacl, nil, nil, &list, nil, &descriptor)
        guard status == DWORD(ERROR_SUCCESS) else { return status }
        defer { LocalFree(descriptor) }
        // No list at all lets everyone in.
        guard let list else { return 0 }
        var control: WORD = 0
        var revision: DWORD = 0
        GetSecurityDescriptorControl(descriptor, &control, &revision)

        // The object's own entries come before those it inherits, and the
        // new one is the last of its own.
        var own: [(pointer: UnsafeMutableRawPointer, size: Int)] = []
        var fromAbove: [(pointer: UnsafeMutableRawPointer, size: Int)] = []
        for index in 0..<DWORD(list.pointee.AceCount) {
            var pointer: UnsafeMutableRawPointer?
            guard GetAce(list, index, &pointer), let pointer else { continue }
            let header = pointer.load(as: ACE_HEADER.self)
            if header.AceFlags & inherited != 0 {
                fromAbove.append((pointer, Int(header.AceSize)))
            } else {
                own.append((pointer, Int(header.AceSize)))
            }
        }
        let size = MemoryLayout<ACL>.size + (own + fromAbove).reduce(0) { $0 + $1.size } + 8 + Int(GetLengthSid(identifier.pointer))
        let storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { storage.deallocate() }
        let rewritten = storage.assumingMemoryBound(to: ACL.self)
        let listRevision = DWORD(list.pointee.AclRevision)
        guard InitializeAcl(rewritten, DWORD(size), listRevision) else { return GetLastError() }
        for entry in own {
            guard AddAce(rewritten, listRevision, DWORD.max, entry.pointer, DWORD(entry.size)) else { return GetLastError() }
        }
        guard AddAccessAllowedAceEx(rewritten, listRevision, DWORD(flags), mask, identifier.pointer) else { return GetLastError() }
        for entry in fromAbove {
            guard AddAce(rewritten, listRevision, DWORD.max, entry.pointer, DWORD(entry.size)) else { return GetLastError() }
        }
        let written = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)  // SECURITY_DESCRIPTOR_MIN_LENGTH is 40
        defer { written.deallocate() }
        // The marks of the list stay as they are: SE_DACL_AUTO_INHERIT_REQ
        // and SE_DACL_AUTO_INHERITED together keep the one that says it was
        // worked out by inheritance, SE_DACL_PROTECTED the one that says it
        // takes nothing from above.
        let marks: WORD = (control & 0x0400 != 0 ? 0x0100 | 0x0400 : 0) | (control & 0x1000)
        guard InitializeSecurityDescriptor(written, DWORD(SECURITY_DESCRIPTOR_REVISION)),
              SetSecurityDescriptorDacl(written, true, rewritten, false),
              SetSecurityDescriptorControl(written, 0x0100 | 0x0400 | 0x1000, marks),
              SetKernelObjectSecurity(handle, dacl, written)
        else { return GetLastError() }
        return 0
    }

    /// Lets an identifier read a folder and everything below it, in two
    /// steps, so that the folder counts as granted only once all of it is.
    ///
    /// The system writes a folder's list first and then, one by one, the
    /// lists of what is below, which takes seconds for a runtime. An entry
    /// on the folder that let the identifier in at once would say "granted"
    /// to a second launch while files below were still shut, and for ever
    /// if the first was killed on the way. So the first step adds an entry
    /// for what is below only (INHERIT_ONLY), which the system hands down;
    /// and the second, when that has come back, adds the folder's own entry,
    /// which nothing inherits and so is written without going below again.
    /// Only that entry says the tree is granted (`hasOwnEntry`). A tree
    /// found without it is granted again from the first step, which also
    /// takes away whatever entries of the identifier's the folder had.
    /// Returns a Windows error code, 0 for success.
    static func grantTree(_ handle: HANDLE, mask: DWORD, to identifier: SecurityIdentifier) -> DWORD {
        let code = edit(handle, removing: { EqualSid($0, identifier.pointer) }, adding: (identifier, mask, subtree | below))
        guard code == 0 else { return code }
        return addOwnEntry(handle, mask: mask, for: identifier)
    }

    /// Puts the mark that says a list was worked out by inheritance
    /// (`SE_DACL_AUTO_INHERITED`) back to what it was. `SetSecurityInfo`
    /// sets it on every list it writes, and the lists the Darwin shim gives
    /// private files and folders do not have it. Nothing reads access from
    /// the mark; it is kept so that a list an entry was added to and taken
    /// from again is, to the last bit, the list it was.
    private static func restoreMark(_ handle: HANDLE, isProtected: Bool, wasAutoInherited: Bool) {
        var list: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        guard GetSecurityInfo(handle, SE_FILE_OBJECT, dacl, nil, nil, &list, nil, &descriptor) == DWORD(ERROR_SUCCESS) else { return }
        defer { LocalFree(descriptor) }
        var control: WORD = 0
        var revision: DWORD = 0
        GetSecurityDescriptorControl(descriptor, &control, &revision)
        guard (control & 0x0400 != 0) != wasAutoInherited, let list else { return }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)  // SECURITY_DESCRIPTOR_MIN_LENGTH is 40
        defer { storage.deallocate() }
        // SE_DACL_AUTO_INHERIT_REQ and SE_DACL_AUTO_INHERITED together set
        // the mark; without them it is cleared. SE_DACL_PROTECTED stays.
        let wanted: WORD = (wasAutoInherited ? 0x0100 | 0x0400 : 0) | (isProtected ? 0x1000 : 0)
        guard InitializeSecurityDescriptor(storage, DWORD(SECURITY_DESCRIPTOR_REVISION)),
              SetSecurityDescriptorDacl(storage, true, list, false),
              SetSecurityDescriptorControl(storage, 0x0100 | 0x0400 | 0x1000, wanted)
        else { return }
        // Written as it is, with no inheritance worked out again: the
        // entries are the ones `SetSecurityInfo` has just put there.
        SetKernelObjectSecurity(handle, dacl, storage)
    }

    /// Whether the list of an open object is its own, protected from what
    /// its folder passes on; nil if it cannot be read.
    static func isProtected(_ handle: HANDLE) -> Bool? {
        read(handle) { _, isProtected in isProtected }
    }

    /// Gives a file that takes its folder's list that list as its own,
    /// protected from inheritance, without the entries `dropping` picks:
    /// what the folder passes on from then on does not reach the file. What
    /// the file inherited becomes entries of its own, denials first, and as
    /// its own no longer gives the right to execute, which an inherited
    /// entry gives a file in the Darwin shim's reading only where Windows
    /// runs the file as a program (`Ownership.permissions`): the file reads
    /// back with the mode it had. Returns a Windows error code, 0 for
    /// success. A file with no list at all, which lets everyone in, cannot
    /// be kept from anybody: that is an error.
    static func makeOwn(_ handle: HANDLE, dropping: (UnsafeMutableRawPointer) -> Bool) -> DWORD {
        var list: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        let status = GetSecurityInfo(handle, SE_FILE_OBJECT, dacl, nil, nil, &list, nil, &descriptor)
        guard status == DWORD(ERROR_SUCCESS) else { return status }
        defer { LocalFree(descriptor) }
        guard let list else { return DWORD(ERROR_INVALID_ACL) }
        let size = Int(list.pointee.AclSize)
        let storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { storage.deallocate() }
        let own = storage.assumingMemoryBound(to: ACL.self)
        let revision = DWORD(list.pointee.AclRevision)
        guard InitializeAcl(own, DWORD(size), revision) else { return GetLastError() }
        // ACCESS_DENIED_ACE_TYPE and its object and callback kinds.
        let denialTypes: Set<UInt8> = [0x1, 0x6, 0xA, 0xC]
        for denials in [true, false] {
            for index in 0..<DWORD(list.pointee.AceCount) {
                var pointer: UnsafeMutableRawPointer?
                guard GetAce(list, index, &pointer), let pointer else { return GetLastError() }
                let header = pointer.load(as: ACE_HEADER.self)
                guard denialTypes.contains(header.AceType) == denials else { continue }
                if header.AceType == 0 || header.AceType == 1, dropping(pointer + 8) { continue }
                guard AddAce(own, revision, DWORD.max, pointer, DWORD(header.AceSize)) else { return GetLastError() }
            }
        }
        for index in 0..<DWORD(own.pointee.AceCount) {
            var pointer: UnsafeMutableRawPointer?
            guard GetAce(own, index, &pointer), let pointer else { return GetLastError() }
            let header = pointer.load(as: ACE_HEADER.self)
            guard header.AceFlags & inherited != 0 else { continue }
            pointer.storeBytes(of: header.AceFlags & ~inherited, toByteOffset: 1, as: UInt8.self)
            if header.AceType == 0 {
                pointer.storeBytes(of: specific(pointer.load(fromByteOffset: 4, as: DWORD.self)) & ~DWORD(FILE_EXECUTE), toByteOffset: 4, as: DWORD.self)
            }
        }
        return SetSecurityInfo(handle, SE_FILE_OBJECT, dacl | protectedDACL, nil, nil, own, nil)
    }

    /// The items below a directory, deepest last. A link or junction is
    /// listed, never entered: what it points at is not below the directory.
    ///
    /// The paths are in the extended-length form (`\\?\C:\...`), which Win32
    /// hands to the file system as it is: each names its item exactly, past
    /// MAX_PATH too, and so does a name Win32 would otherwise rewrite (one
    /// that ends in a dot or a space). `withoutExtendedPrefix` gives one as
    /// a message shows it.
    static func descendants(of directory: String) -> [(path: String, isDirectory: Bool)] {
        var found: [(path: String, isDirectory: Bool)] = []
        var pending = [_wsuExtendedPath(directory)]
        while let current = pending.popLast() {
            var data = WIN32_FIND_DATAW()
            let search = child(of: current, named: "*").withCString(encodedAs: UTF16.self) { FindFirstFileW($0, &data) }
            guard let search, search != INVALID_HANDLE_VALUE else { continue }
            defer { FindClose(search) }
            repeat {
                let name = withUnsafeBytes(of: &data.cFileName) { buffer -> String in
                    let units = buffer.bindMemory(to: UInt16.self)
                    return String(decoding: units.prefix(while: { $0 != 0 }), as: UTF16.self)
                }
                guard name != ".", name != ".." else { continue }
                let path = child(of: current, named: name)
                let isLink = data.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0
                let isDirectory = data.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
                guard !isLink else { continue }
                found.append((path, isDirectory))
                if isDirectory { pending.append(path) }
            } while FindNextFileW(search, &data)
        }
        return found
    }

    /// The path of an item in a directory. A directory's path may end in a
    /// separator (a drive's root does), and the extended-length form takes
    /// no second one.
    static func child(of directory: String, named name: String) -> String {
        directory.ends(with: "\\") ? directory + name : directory + "\\" + name
    }
}

internal enum Sandbox {
    // MARK: The AppContainer

    private typealias CreateProfile = @convention(c) (
        UnsafePointer<UInt16>?, UnsafePointer<UInt16>?, UnsafePointer<UInt16>?, UnsafeMutableRawPointer?, DWORD,
        UnsafeMutablePointer<UnsafeMutableRawPointer?>?
    ) -> Int32
    private typealias DeriveIdentifier = @convention(c) (
        UnsafePointer<UInt16>?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?
    ) -> Int32
    private typealias DeleteProfile = @convention(c) (UnsafePointer<UInt16>?) -> Int32

    /// The profile functions live in `userenv.dll`, which the Swift SDK's
    /// module map does not link. They are looked up by name.
    private struct Functions {
        var create: CreateProfile
        var derive: DeriveIdentifier
        var delete: DeleteProfile
    }

    private static let functions: Functions? = {
        guard let module = "userenv.dll".withCString(encodedAs: UTF16.self, { LoadLibraryW($0) }),
              let create = GetProcAddress(module, "CreateAppContainerProfile"),
              let derive = GetProcAddress(module, "DeriveAppContainerSidFromAppContainerName"),
              let delete = GetProcAddress(module, "DeleteAppContainerProfile")
        else { return nil }
        return Functions(
            create: unsafeBitCast(create, to: CreateProfile.self), derive: unsafeBitCast(derive, to: DeriveIdentifier.self),
            delete: unsafeBitCast(delete, to: DeleteProfile.self))
    }()

    /// Whether this Windows has AppContainers at all.
    static var isAvailable: Bool { functions != nil }

    private static let nameLock = NSLock()
    private static var chosenName: String?
    private static var chosenJournal: URL?

    /// Puts the notes of grants somewhere else. For tests.
    static func setJournalFolder(_ folder: URL?) {
        nameLock.lock()
        chosenJournal = folder
        nameLock.unlock()
    }

    private static var plainForComparison = false

    /// Whether launches use a plain AppContainer, which entries naming ALL
    /// APPLICATION PACKAGES let in, instead of a less-privileged one.
    ///
    /// Nothing in the launcher sets this, and nothing falls back to it. It
    /// exists for tests, which show what the less-privileged AppContainer
    /// closes by comparing the two.
    static var usesPlainAppContainerForComparison: Bool {
        get {
            nameLock.lock()
            defer { nameLock.unlock() }
            return plainForComparison
        }
        set {
            nameLock.lock()
            plainForComparison = newValue
            nameLock.unlock()
        }
    }

    private static var chosenRandom: [UInt32]?

    /// Gives the next launch these six numbers in place of random ones. For
    /// tests that must know a launch's names before it starts.
    static func setNextLaunchRandom(_ random: [UInt32]?) {
        nameLock.lock()
        chosenRandom = random
        nameLock.unlock()
    }

    fileprivate static func takeLaunchRandom() -> [UInt32] {
        nameLock.lock()
        let chosen = chosenRandom
        chosenRandom = nil
        nameLock.unlock()
        if let chosen, chosen.count == 6 { return chosen }
        var generator = SystemRandomNumberGenerator()
        return (0..<6).map { _ in UInt32.random(in: 0...UInt32.max, using: &generator) }
    }

    // MARK: The identities

    // A sandboxed child has three identities of the launcher's making.
    //
    // - Its AppContainer, made for the one launch and removed when it ends.
    //   Windows puts an AppContainer's identity in the access control list
    //   of everything a process in it makes: the process itself, its threads,
    //   its token. So two processes in one AppContainer can open each other,
    //   write each other's memory and take each other's token (measured),
    //   whatever else tells them apart. Two launches therefore never share
    //   one, and nothing is granted to it.
    // - The launch's capability, which only that child holds: what it may
    //   write is granted to it, for as long as the launch lasts.
    // - The app's capability, which every launch of the app holds: what the
    //   app's profiles let a child read is granted to it, once, and stays.
    //   A capability is named in no list but those the launcher adds it to,
    //   so holding it lets a child read those places and do nothing else;
    //   Windows names no capability in the list of a process, thread or
    //   token, so sharing one does not open two children to each other
    //   (measured, and tested with two live launches).

    /// The app's name for the sandbox, after its bundle identifier: one per
    /// app, so that what its launches may read is granted once and not again
    /// under a new name at every launch. Tests set a name of their own.
    static var identityName: String {
        get {
            nameLock.lock()
            defer { nameLock.unlock() }
            if let chosenName { return chosenName }
            let executable = (CommandLine.arguments.first.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }) ?? "app"
            let identifier = Bundle.main.bundleIdentifier ?? executable
            let allowed = identifier.unicodeScalars.map { scalar -> Character in
                (scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "." || scalar == "-"))
                    ? Character(scalar) : "-"
            }
            return String(("WSU." + String(allowed)).prefix(64))
        }
        set {
            nameLock.lock()
            chosenName = newValue
            nameLock.unlock()
        }
    }

    private typealias DeriveCapability = @convention(c) (
        UnsafePointer<UInt16>?, UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutableRawPointer?>?>?, UnsafeMutablePointer<DWORD>?,
        UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutableRawPointer?>?>?, UnsafeMutablePointer<DWORD>?
    ) -> WindowsBool

    /// `DeriveCapabilitySidsFromName`, which the Swift SDK's module map does
    /// not declare.
    private static let deriveCapability: DeriveCapability? = {
        guard let module = "kernelbase.dll".withCString(encodedAs: UTF16.self, { GetModuleHandleW($0) }),
              let address = GetProcAddress(module, "DeriveCapabilitySidsFromName")
        else { return nil }
        return unsafeBitCast(address, to: DeriveCapability.self)
    }()

    /// The name of the capability every launch of an app holds: the app's
    /// name for the sandbox and `.read`.
    static func sharedCapabilityName(forApp identityName: String) -> String { identityName + ".read" }

    /// The capability every launch of an app holds, to which what the app's
    /// profiles let a child read is granted.
    ///
    /// It is the capability Windows derives from that name
    /// (`DeriveCapabilitySidsFromName`: `S-1-15-3-1024-` and the SHA-256 of
    /// the name in upper case), so it is the same at every launch and for
    /// every copy of the app, and differs between apps. Nothing rests on its
    /// being unknown. Only a token made for an AppContainer can carry a
    /// capability, and only the launcher makes one for a child here: the
    /// child may start no process and so can hand it to nobody. Throws if
    /// Windows cannot derive it; the launch then starts nothing.
    static func sharedCapability(forApp identityName: String) throws -> SecurityIdentifier {
        let name = sharedCapabilityName(forApp: identityName)
        var groups: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
        var groupCount: DWORD = 0
        var identifiers: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
        var count: DWORD = 0
        let derived = deriveCapability.map { derive in
            name.withCString(encodedAs: UTF16.self) { derive($0, &groups, &groupCount, &identifiers, &count).boolValue }
        } ?? false
        defer {
            for index in 0..<Int(groupCount) { LocalFree(groups?[index]) }
            for index in 0..<Int(count) { LocalFree(identifiers?[index]) }
            LocalFree(groups)
            LocalFree(identifiers)
        }
        guard derived, count > 0, let first = identifiers?[0], let copy = SecurityIdentifier(copying: first), copy.authority == 15,
              copy.subAuthorities.first == 3
        else {
            throw LaunchFailure(
                code: WSUDarwin.EPERM,
                message: "The sandbox cannot be made: Windows could not derive the capability \(name) (Windows error \(GetLastError())). Nothing was started.")
        }
        return copy
    }

    private static var chosenPrefix: String?

    /// What the name of every launch's AppContainer begins with. In lower
    /// case, as Windows keeps an AppContainer's name.
    ///
    /// Tests set another (`wsu.test.`), so that the AppContainers they
    /// register, and those their launches sweep away, are tests' own and
    /// never those a real app's dead launch left.
    static var launchNamePrefix: String {
        get {
            nameLock.lock()
            defer { nameLock.unlock() }
            return chosenPrefix ?? "wsu.run."
        }
        set {
            nameLock.lock()
            chosenPrefix = newValue.lowercased()
            nameLock.unlock()
        }
    }

    /// The name of the AppContainer of the launch with these random
    /// numbers, which also name its marker (`livenessName`): at most 61
    /// characters, of the 64 an AppContainer's name may have.
    static func launchName(_ random: [UInt32]) -> String {
        launchNamePrefix + random.map { String($0, radix: 16) }.joined(separator: "-")
    }

    /// The random numbers of the launch an AppContainer's name is of, or nil
    /// if the name is not a launch's. Windows keeps the name in lower case.
    static func launchRandom(ofName name: String) -> [UInt32]? {
        let name = name.lowercased(), prefix = launchNamePrefix.lowercased()
        guard name.begins(with: prefix) else { return nil }
        let groups = String(scalars: name.unicodeScalars.dropFirst(prefix.unicodeScalars.count)).parts(separatedBy: "-", omittingEmpty: false)
        let random = groups.compactMap { $0.unicodeScalars.count <= 8 ? UInt32($0, radix: 16) : nil }
        guard groups.count == 6, random.count == 6, launchName(random).lowercased().isSame(as: name) else { return nil }
        return random
    }

    /// Whether a text can be the name of an AppContainer, and so of one
    /// folder below `%LOCALAPPDATA%\Packages` and one key below the registry
    /// storage of every AppContainer. Anything else is never registered,
    /// and never removed: an empty name would be that folder and that key
    /// themselves, and a name with a separator or of dots alone a folder or
    /// key of somebody else's.
    static func isProfileName(_ name: String) -> Bool {
        let scalars = name.unicodeScalars
        // Windows drops a dot or a space at the end of a file's name: such a
        // name's folder would be another name's.
        return !scalars.isEmpty && scalars.count <= 64 && scalars.last != "." && scalars.last != " "
            && scalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || "-_. ".unicodeScalars.contains($0) }
    }

    /// Registers the AppContainer of a name, and returns its identity.
    ///
    /// Windows will not create a process in an AppContainer it has no
    /// profile registered for (the attempt fails with "file not found"), so
    /// the profile is registered. But a profile comes with folders of its
    /// own under `%LOCALAPPDATA%\Packages`, writable to the child: those
    /// folders are deleted at once, and the launch fails if they cannot be.
    /// Windows does not make them again when a process starts, and the child
    /// cannot: it may not write where they were. The same holds for the
    /// profile's registry storage, which a child that may read the registry
    /// can write to.
    static func identity(named name: String) throws -> SecurityIdentifier {
        guard let functions else {
            throw LaunchFailure(code: WSUDarwin.ENOTSUP, message: "The sandbox cannot be made: this Windows has no AppContainers (userenv.dll lacks the profile functions)")
        }
        guard isProfileName(name) else {
            throw LaunchFailure(
                code: WSUDarwin.EINVAL, message: "The sandbox cannot be made: \"\(name)\" is not an AppContainer name. Nothing was started.")
        }
        var identifier: UnsafeMutableRawPointer?
        var result = name.withCString(encodedAs: UTF16.self) { wide in
            functions.create(wide, wide, wide, nil, 0, &identifier)
        }
        // 0x800700B7: a profile of the name is registered already. A launch's
        // own name is new; a test may ask for one name twice.
        if UInt32(bitPattern: result) == 0x8007_00B7 {
            result = name.withCString(encodedAs: UTF16.self) { functions.derive($0, &identifier) }
        }
        guard result >= 0, let identifier, let copy = SecurityIdentifier(copying: identifier) else {
            throw LaunchFailure(
                code: WSUDarwin.EPERM,
                message: "The sandbox cannot be made: registering the AppContainer \(name) failed (HRESULT 0x\(String(UInt32(bitPattern: result), radix: 16)))")
        }
        FreeSid(identifier)
        try removeProfileFolders(named: name)
        try removeRegistryStorage(named: name)
        return copy
    }

    /// The identity of the AppContainer of a name, registered or not: Windows
    /// derives it from the name alone.
    static func derivedIdentity(named name: String) -> SecurityIdentifier? {
        guard let functions, isProfileName(name) else { return nil }
        var identifier: UnsafeMutableRawPointer?
        guard name.withCString(encodedAs: UTF16.self, { functions.derive($0, &identifier) }) >= 0, let identifier else { return nil }
        defer { FreeSid(identifier) }
        return SecurityIdentifier(copying: identifier)
    }

    // MARK: The profile's registry storage

    /// `HKEY_CURRENT_USER`, which does not import as a constant.
    static let currentUserKey = HKEY(bitPattern: UInt(bitPattern: Int(Int32(bitPattern: 0x8000_0001))))

    /// The key below the current user's under which Windows keeps every
    /// AppContainer profile's registry storage.
    static let registryStorageParent = "Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\CurrentVersion\\AppContainer\\Storage"

    /// The name, below `registryStorageParent`, of the registry storage of
    /// the AppContainer profile of a name.
    static func registryStorageName(named name: String) -> String { name.lowercased() }

    /// Deletes the registry storage Windows made for the AppContainer
    /// profile of a name, and makes sure it is gone.
    ///
    /// A profile comes with a key of its own that its AppContainer may
    /// write, once it may read the registry at all (`registryRead`): the
    /// registry's counterpart of the profile's folders, and treated as they
    /// are. The whole key goes; Windows does not need it to start a process,
    /// and the child cannot make it again, having no right to create keys
    /// where it was.
    ///
    /// This runs with the user's rights on a key a sandboxed process could
    /// write to. Every key is opened as itself (`REG_OPTION_OPEN_LINK`): a
    /// registry link is deleted, and what it points at is never touched.
    static func removeRegistryStorage(named name: String) throws {
        // The name is one key below the storage of every AppContainer. An
        // empty one would name that whole key, and a backslash a key of
        // another AppContainer's: neither is ever removed.
        guard isProfileName(name) else {
            throw LaunchFailure(
                code: WSUDarwin.EINVAL,
                message: "The sandbox cannot be made: \"\(name)\" is not an AppContainer name. Nothing was started.")
        }
        var parent: HKEY?
        let opened = registryStorageParent.withCString(encodedAs: UTF16.self) {
            RegOpenKeyExW(currentUserKey, $0, 0, 0x0000_0008 | 0x0000_0001, &parent)  // KEY_ENUMERATE_SUB_KEYS | KEY_QUERY_VALUE
        }
        // No AppContainer has ever had storage here: there is nothing to remove.
        if opened == ERROR_FILE_NOT_FOUND { return }
        guard opened == ERROR_SUCCESS, let parent else {
            throw LaunchFailure(
                code: WSUDarwin.EPERM,
                message: "The sandbox cannot be made: the registry storage of AppContainers cannot be opened (Windows error \(opened)). Nothing was started.")
        }
        defer { RegCloseKey(parent) }
        let key = registryStorageName(named: name)
        let code = deleteKeyWithoutFollowing(in: parent, named: key)
        guard code == ERROR_SUCCESS || code == ERROR_FILE_NOT_FOUND, !registryKeyExists(in: parent, named: key) else {
            throw LaunchFailure(
                code: WSUDarwin.EPERM,
                message: "The sandbox cannot be made: the registry key HKEY_CURRENT_USER\\\(registryStorageParent)\\\(key) exists and could not be removed (Windows error \(code)). A sandboxed process could keep data there from one launch to the next. Nothing was started.")
        }
    }

    /// Whether a key, a link included, is below an open key. A link is not followed.
    static func registryKeyExists(in parent: HKEY, named name: String) -> Bool {
        var key: HKEY?
        let status = name.withCString(encodedAs: UTF16.self) {
            RegOpenKeyExW(parent, $0, DWORD(REG_OPTION_OPEN_LINK), 0x0000_0001, &key)  // KEY_QUERY_VALUE
        }
        if let key { RegCloseKey(key) }
        return status != ERROR_FILE_NOT_FOUND
    }

    private typealias DeleteKey = @convention(c) (HANDLE?) -> Int32
    /// `NtDeleteKey`, which deletes the very key a handle is open on.
    /// `RegDeleteKey` and `RegDeleteTree` open the key again by name, and
    /// would follow a link in doing so.
    private static let ntDeleteKey: DeleteKey? = {
        guard let module = "ntdll.dll".withCString(encodedAs: UTF16.self, { GetModuleHandleW($0) }),
              let address = GetProcAddress(module, "NtDeleteKey")
        else { return nil }
        return unsafeBitCast(address, to: DeleteKey.self)
    }()

    /// Deletes a key and everything below it, deepest first. Each key is
    /// opened as itself, so a link is deleted as a key of its own and what it
    /// points at is neither entered nor deleted. Returns a Windows error code.
    static func deleteKeyWithoutFollowing(in parent: HKEY, named name: String) -> Int32 {
        guard let ntDeleteKey else { return Int32(ERROR_PROC_NOT_FOUND) }
        var key: HKEY?
        let status = name.withCString(encodedAs: UTF16.self) {
            // KEY_ENUMERATE_SUB_KEYS | KEY_QUERY_VALUE | DELETE.
            RegOpenKeyExW(parent, $0, DWORD(REG_OPTION_OPEN_LINK), 0x0000_0008 | 0x0000_0001 | 0x0001_0000, &key)
        }
        guard status == ERROR_SUCCESS, let key else { return status }
        defer { RegCloseKey(key) }
        // A link opened as itself has no keys below it; an ordinary key's
        // are collected first, then deleted.
        var children: [String] = []
        var buffer = [UInt16](repeating: 0, count: 256)
        while true {
            var length = DWORD(buffer.count)
            let result = RegEnumKeyExW(key, DWORD(children.count), &buffer, &length, nil, nil, nil, nil)
            if result == ERROR_NO_MORE_ITEMS { break }
            guard result == ERROR_SUCCESS else { return result }
            children.append(String(decoding: buffer[..<Int(length)], as: UTF16.self))
        }
        for child in children {
            let code = deleteKeyWithoutFollowing(in: key, named: child)
            guard code == ERROR_SUCCESS || code == ERROR_FILE_NOT_FOUND else { return code }
        }
        // An NTSTATUS: a failure is negative, so never ERROR_FILE_NOT_FOUND.
        let deleted = ntDeleteKey(HANDLE(key))
        return deleted == 0 ? ERROR_SUCCESS : deleted
    }

    /// The user's local application data folder, as a Windows path: asked
    /// of the system and not of the environment, which the app or a test
    /// runner may have changed.
    static func localApplicationData() -> String? {
        var path: UnsafeMutablePointer<UInt16>?
        // FOLDERID_LocalAppData.
        var local = GUID(Data1: 0xF1B3_2785, Data2: 0x6FBA, Data3: 0x4FCF, Data4: (0x9D, 0x55, 0x7B, 0x8E, 0x7F, 0x15, 0x70, 0x91))
        guard SHGetKnownFolderPath(&local, 0, nil, &path) >= 0, let path else { return nil }
        defer { CoTaskMemFree(path) }
        return String(decodingCString: path, as: UTF16.self).backslashed.withoutTrailingBackslashes
    }

    /// Where an AppContainer profile of a name keeps its folders: one
    /// folder below `%LOCALAPPDATA%\Packages`. Nil for a text that is not
    /// an AppContainer's name.
    static func profileFolder(named name: String) -> URL? {
        guard isProfileName(name), let local = localApplicationData() else { return nil }
        return URL(fileURLWithPath: local).appendingPathComponent("Packages").appendingPathComponent(name)
    }

    /// Deletes the folders Windows made for the AppContainer profile of a
    /// name, and makes sure they are gone.
    ///
    /// What is in them may have been put there by a sandboxed process, at a
    /// time or in a version of this code that let it write there, and this
    /// runs with the user's rights. So a link or junction inside is removed
    /// itself and never followed: deleting through it would delete what it
    /// points at.
    static func removeProfileFolders(named name: String) throws {
        guard let folder = profileFolder(named: name) else {
            throw LaunchFailure(
                code: WSUDarwin.EPERM,
                message: "The sandbox cannot be made: the folder of the AppContainer \"\(name)\" could not be found, or that is not an AppContainer's name. Nothing was started.")
        }
        let path = folder.path.backslashed
        removeWithoutFollowing(path)
        guard !exists(path) else {
            throw LaunchFailure(
                code: WSUDarwin.EPERM,
                message: "The sandbox cannot be made: \(path) exists and could not be removed. A sandboxed process could keep files there from one launch to the next. Nothing was started.",
                path: path)
        }
    }

    /// Whether anything, a link included, is at a path. A link is not followed.
    static func exists(_ path: String) -> Bool {
        let handle = _wsuExtendedPath(path).withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, 0x0080, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        if let handle, handle != INVALID_HANDLE_VALUE {
            CloseHandle(handle)
            return true
        }
        let code = GetLastError()
        return code != DWORD(ERROR_FILE_NOT_FOUND) && code != DWORD(ERROR_PATH_NOT_FOUND)
    }

    /// Deletes a file or folder and everything in a folder, deepest first. A
    /// link or junction is deleted as itself; what it points at is not
    /// touched. Failures are left for the caller to find.
    ///
    /// Every item is named in the extended-length form, so that what is past
    /// MAX_PATH goes too, and so does a name Win32 would otherwise rewrite
    /// (one that ends in a dot or a space). An item Windows refuses to
    /// remove for a moment, because somebody still has it open (a process
    /// that has just ended, a scanner), is tried again, for about two seconds
    /// over the whole removal (Docs/mac-file-semantics.md, "Refused for a
    /// moment").
    static func removeWithoutFollowing(_ path: String) {
        _ = remove(_wsuExtendedPath(path), until: GetTickCount64() + 2_000)
    }

    /// Whether nothing is left at a path in the extended-length form.
    private static func remove(_ path: String, until deadline: UInt64) -> Bool {
        let attributes = path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard attributes != INVALID_FILE_ATTRIBUTES else { return isMissing(GetLastError()) }
        let isLink = attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0
        if !isLink, attributes & DWORD(FILE_ATTRIBUTE_READONLY) != 0 {
            _ = path.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, attributes & ~DWORD(FILE_ATTRIBUTE_READONLY)) }
        }
        guard attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 else {
            return removing(path, until: deadline) { DeleteFileW($0) }
        }
        if !isLink {
            var names: [String] = []
            var data = WIN32_FIND_DATAW()
            let search = AccessList.child(of: path, named: "*").withCString(encodedAs: UTF16.self) { FindFirstFileW($0, &data) }
            if let search, search != INVALID_HANDLE_VALUE {
                repeat {
                    let name = withUnsafeBytes(of: &data.cFileName) { buffer -> String in
                        String(decoding: buffer.bindMemory(to: UInt16.self).prefix(while: { $0 != 0 }), as: UTF16.self)
                    }
                    if name != ".", name != ".." { names.append(name) }
                } while FindNextFileW(search, &data)
                FindClose(search)
            }
            var emptied = true
            for name in names where !remove(AccessList.child(of: path, named: name), until: deadline) { emptied = false }
            // With something left inside, the folder stays, and waiting
            // would not change that.
            guard emptied else { return false }
        }
        // A junction or a link to a folder goes with RemoveDirectory, which
        // removes the link and leaves its target.
        return removing(path, until: deadline) { RemoveDirectoryW($0) }
    }

    private static func isMissing(_ code: DWORD) -> Bool {
        code == DWORD(ERROR_FILE_NOT_FOUND) || code == DWORD(ERROR_PATH_NOT_FOUND)
    }

    /// Makes a removal, again while Windows refuses it for a moment and the
    /// time allowed lasts, and says whether the item is gone. A sharing
    /// violation is a holder in the way; so is "not empty" for a folder
    /// whose items have all been removed (one of them lingers until its last
    /// handle closes); "access denied" is one only if the access control
    /// lists do not explain it.
    private static func removing(_ path: String, until deadline: UInt64, _ remove: (UnsafePointer<UInt16>) -> Bool) -> Bool {
        var pause: DWORD = 10
        while true {
            if path.withCString(encodedAs: UTF16.self, remove) { return true }
            let code = GetLastError()
            if isMissing(code) { return true }
            let momentary =
                code == DWORD(ERROR_SHARING_VIOLATION) || code == DWORD(ERROR_DIR_NOT_EMPTY)
                || (code == DWORD(ERROR_ACCESS_DENIED) && _wsuRemovalIsMomentary(path))
            guard momentary, GetTickCount64() + UInt64(pause) <= deadline else { return false }
            Sleep(pause)
            pause = min(pause * 2, 200)
        }
    }

    /// Removes an AppContainer altogether, and says whether all of it has
    /// gone: its folders and its registry storage first, by this code's own
    /// hands, which follow no link in either, and then its registration,
    /// which is Windows' to remove and is left alone if the first two could
    /// not be removed.
    @discardableResult
    static func removeProfile(named name: String) -> Bool {
        guard let functions, isProfileName(name) else { return false }
        guard (try? removeProfileFolders(named: name)) != nil, (try? removeRegistryStorage(named: name)) != nil else { return false }
        return name.withCString(encodedAs: UTF16.self) { functions.delete($0) } >= 0
    }

    /// The key below the current user's under which Windows lists every
    /// AppContainer registered for the user, each with its name (`Moniker`).
    static let registryMappingsParent = "Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\CurrentVersion\\AppContainer\\Mappings"

    /// The names of the AppContainers registered for launches: those the
    /// user's registry lists whose name is a launch's (`launchRandom(ofName:)`).
    static func registeredLaunchNames() -> [String] {
        var mappings: HKEY?
        let opened = registryMappingsParent.withCString(encodedAs: UTF16.self) {
            RegOpenKeyExW(currentUserKey, $0, 0, 0x0000_0008 | 0x0000_0001, &mappings)  // KEY_ENUMERATE_SUB_KEYS | KEY_QUERY_VALUE
        }
        guard opened == ERROR_SUCCESS, let mappings else { return [] }
        defer { RegCloseKey(mappings) }
        var names: [String] = []
        var key = [UInt16](repeating: 0, count: 256)
        var index: DWORD = 0
        while true {
            var length = DWORD(key.count)
            guard RegEnumKeyExW(mappings, index, &key, &length, nil, nil, nil, nil) == ERROR_SUCCESS else { break }
            index += 1
            var value = [UInt16](repeating: 0, count: 128)
            var size = DWORD(value.count * MemoryLayout<UInt16>.size)
            let read = "Moniker".withCString(encodedAs: UTF16.self) {
                RegGetValueW(mappings, key, $0, 0x0000_0002, nil, &value, &size)  // RRF_RT_REG_SZ
            }
            guard read == ERROR_SUCCESS else { continue }
            let name = String(decoding: value.prefix(while: { $0 != 0 }), as: UTF16.self)
            if launchRandom(ofName: name) != nil { names.append(name) }
        }
        return names
    }

    /// Removes the AppContainers of launches that are over and did not
    /// remove their own, because their app was killed first. They are found
    /// by their names in the registry's list, and a launch is over when
    /// nobody holds its marker; nothing a launch wrote is read for this.
    /// What cannot be removed is left for the next sweep: it is an
    /// AppContainer no process is in.
    static func sweepAbandonedIdentities() {
        for name in registeredLaunchNames() {
            guard let random = launchRandom(ofName: name), launchIsOver(random[...]) else { continue }
            removeProfile(named: name)
        }
    }

    /// Whether the launch with these random numbers is over: its marker is
    /// gone. A marker that cannot be asked after is taken for held.
    static func launchIsOver(_ random: ArraySlice<UInt32>) -> Bool {
        let marker = livenessName(random).withCString(encodedAs: UTF16.self) { OpenEventW(DWORD(SYNCHRONIZE), false, $0) }
        if let marker {
            CloseHandle(marker)
            return false
        }
        return GetLastError() == DWORD(ERROR_FILE_NOT_FOUND)
    }

    // MARK: One launch

    /// Marks an identifier as one made for a single launch by this code.
    private static let launchTag: [UInt32] = _wsuLaunchCapabilityTag

    /// The name of the marker a launch holds for as long as it runs. In the
    /// namespace every session shares, as the lock is: a launch in another
    /// session of the user must find a running one's marker, or it takes the
    /// launch for dead and removes its grants.
    static func livenessName(_ random: ArraySlice<UInt32>) -> String {
        "Global\\WSU.sandbox." + random.map { String($0, radix: 16) }.joined(separator: "-")
    }

    /// Whether an entry is left over from a launch that is no longer running:
    /// one made for a single launch whose marker nobody holds.
    static func isStale(_ identifier: UnsafeMutableRawPointer) -> Bool {
        guard let copy = SecurityIdentifier(copying: identifier), copy.authority == 15, copy.subAuthorities.count == 10,
              Array(copy.subAuthorities.prefix(4)) == launchTag
        else { return false }
        let name = livenessName(copy.subAuthorities.dropFirst(4))
        let marker = name.withCString(encodedAs: UTF16.self) { OpenEventW(DWORD(SYNCHRONIZE), false, $0) }
        if let marker {
            CloseHandle(marker)
            return false
        }
        return GetLastError() == DWORD(ERROR_FILE_NOT_FOUND)
    }

    /// Whether an entry is for a capability made for a single launch by
    /// this code, running or not.
    static func isLaunchCapability(_ identifier: UnsafeMutableRawPointer) -> Bool {
        guard let copy = SecurityIdentifier(copying: identifier) else { return false }
        return copy.authority == 15 && copy.subAuthorities.count == 10 && Array(copy.subAuthorities.prefix(4)) == launchTag
    }

    /// The path of an open item as the system names it, every link in it
    /// followed, in the extended-length form (`\\?\C:\...`): the form the
    /// Darwin shim compares a new item's place with (`_WSUSandboxedLaunch`).
    static func finalPath(_ handle: HANDLE) -> String? {
        var buffer = [UInt16](repeating: 0, count: 32_768)
        // FILE_NAME_NORMALIZED | VOLUME_NAME_DOS.
        let length = GetFinalPathNameByHandleW(handle, &buffer, DWORD(buffer.count), 0)
        guard length > 0, Int(length) < buffer.count else { return nil }
        return String(decoding: buffer[..<Int(length)], as: UTF16.self)
    }

    /// Whether `path` is `folder` or below it, both as `finalPath` gives
    /// them. Without regard to case, as the file system compares names.
    static func isInside(_ path: String, _ folder: String) -> Bool {
        let path = path.lowercased(), folder = folder.lowercased().withoutTrailingBackslashes
        guard path.begins(with: folder) else { return false }
        let rest = path.unicodeScalars.dropFirst(folder.unicodeScalars.count)
        return rest.isEmpty || rest.first == "\\"
    }

    /// Whether a text can be the name of one file that every Windows
    /// program can name and remove again: not empty, with none of the
    /// characters a name may not have, not `.` or `..`, not ending in a dot
    /// or a space, and not one of the names Win32 keeps for devices.
    static func isOrdinaryFileName(_ name: String) -> Bool {
        let scalars = Array(name.unicodeScalars)
        guard !scalars.isEmpty, name.utf16.count <= 255, name != ".", name != "..", scalars.last != ".", scalars.last != " " else {
            return false
        }
        let forbidden = Set("<>:\"/\\|?*".unicodeScalars)
        guard scalars.allSatisfy({ $0.value >= 0x20 && !forbidden.contains($0) }) else { return false }
        // CON, NUL, COM1 and the rest name a device with any extension, and
        // with spaces before it.
        let stem = String(scalars: scalars.prefix { $0 != "." }).uppercased().dropping { $0 == " " }
        let devices: Set<String> = ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"]
        if devices.contains(stem) { return false }
        let numbered = Array(stem.unicodeScalars)
        if numbered.count == 4, ["COM", "LPT"].contains(String(scalars: numbered.prefix(3))),
           ("0"..."9").contains(numbered[3]) || ["\u{B9}", "\u{B2}", "\u{B3}"].contains(numbered[3]) {
            return false
        }
        return true
    }

    // MARK: Grants that outlive their launch

    // A launch takes its grants away when it ends. If the app is killed
    // first, nothing of the app's runs to do that. Two things then hold:
    // the entries name a capability no process will ever hold again, so they
    // allow nothing; and each launch leaves a note of where it granted, in
    // the folder below, which the app's next sandboxed launch reads, taking
    // away what the dead launch left before it removes the note.

    /// Where launches note the places they granted for their own duration.
    static var journalFolder: URL {
        nameLock.lock()
        let chosen = chosenJournal
        nameLock.unlock()
        if let chosen { return chosen }
        let environment = ProcessInfo.processInfo.environment
        let base = environment.first { $0.key.caseInsensitiveCompare("LOCALAPPDATA") == .orderedSame }?.value
        let root = base.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        return root.appendingPathComponent("WSU").appendingPathComponent("sandbox-grants")
    }

    private static func journal(for random: [UInt32]) -> URL {
        journalFolder.appendingPathComponent(random.map { String($0, radix: 16) }.joined(separator: "-") + ".txt")
    }

    /// Takes a dead launch's entries off an item and, for a directory, off
    /// everything below it.
    ///
    /// Nothing below the item is looked at unless the item itself carries
    /// such an entry. A launch puts its entry on a place before it touches
    /// anything below, so a place without one has nothing of a dead launch's
    /// below it; and a note, which any program of the user's could have
    /// written, cannot send the next launch walking through a tree, under
    /// the lock, that no launch was ever granted.
    static func removeStaleEntries(at path: String) {
        func removeEntries(from item: String) -> Bool {
            guard let handle = AccessList.open(item) else { return false }
            defer { CloseHandle(handle) }
            let hasStale = AccessList.read(handle) { entries, _ in
                (entries ?? []).contains { !$0.isInherited && $0.identifier.map(Sandbox.isStale) == true }
            } ?? false
            if hasStale { _ = AccessList.edit(handle, removing: Sandbox.isStale, adding: nil) }
            return hasStale
        }
        guard removeEntries(from: path) else { return }
        for item in AccessList.descendants(of: path) { _ = removeEntries(from: item.path) }
    }

    /// Cleans up after launches whose app was killed before they ended.
    /// Under the lock on access lists, or not at all if the lock is not to
    /// be had while something shows life on it: a stale entry allows nobody
    /// anything, and the next launch sweeps.
    static func sweepAbandonedGrants() {
        AccessList.withLock(cap: AccessList.lockWait) { turn in
            if turn.isHeld { sweepAbandonedGrantsNow() }
        }
    }

    private static func sweepAbandonedGrantsNow() {
        let folder = journalFolder
        guard let notes = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for note in notes where note.pathExtension == "txt" {
            let random = note.deletingPathExtension().lastPathComponent.parts(separatedBy: "-").compactMap { UInt32($0, radix: 16) }
            guard random.count == 6 else { continue }
            // A launch that is still running, here or in another copy of the app.
            let marker = livenessName(random[...]).withCString(encodedAs: UTF16.self) { OpenEventW(DWORD(SYNCHRONIZE), false, $0) }
            if let marker {
                CloseHandle(marker)
                continue
            }
            guard let text = try? String(contentsOf: note, encoding: .utf8) else { continue }
            for path in text.split(whereSeparator: \.isNewline) where !path.isEmpty { removeStaleEntries(at: String(path)) }
            try? FileManager.default.removeItem(at: note)
        }
    }

    /// What one sandboxed launch holds: its identities, its job, and the
    /// entries it added to access control lists.
    final class Session {
        let policy: SandboxPolicy
        /// The name of this launch's AppContainer, registered for it and
        /// removed when it ends.
        let containerName: String
        /// This launch's AppContainer: no other process is ever in it.
        /// Nothing is granted to it; it is what keeps one launch's child
        /// from opening another's.
        let container: SecurityIdentifier
        /// The capability every launch of the app holds: what a child may
        /// only read is granted to it (`Sandbox.sharedCapability`).
        let shared: SecurityIdentifier
        /// Whether the child is a less-privileged AppContainer, as every
        /// launch is outside the tests' comparison.
        let lessPrivileged: Bool
        /// The groups whose entries let the child in besides its own.
        private var groups: [SecurityIdentifier] {
            lessPrivileged
                ? [SecurityIdentifier.allRestrictedApplicationPackages]
                : [SecurityIdentifier.allApplicationPackages, SecurityIdentifier.allRestrictedApplicationPackages]
        }
        /// A capability made for this launch, which no other launch's child
        /// is given. What only this launch may reach is granted to it, so an
        /// entry that outlives the launch, because the app was killed
        /// before it could take the entry away, allows nobody anything.
        let launch: SecurityIdentifier
        private(set) var job: HANDLE?
        private var marker: HANDLE?
        private var granted: [SandboxPolicy.Location] = []
        private let random: [UInt32]
        private var ended = false
        private let lock = NSLock()
        /// The folders the child may write below, as the system names them
        /// (`Sandbox.finalPath`): where the Darwin shim keeps from the child
        /// what the app makes while it runs, and where the launcher makes a
        /// FIFO for it.
        private var writableFolders: [String] = []
        /// What `_wsuSandboxedLaunchBegan` gave, until the launch ends.
        private var registration: Int?
        /// The channel on which the child asks the launcher for what it
        /// cannot do for itself, where the profile calls for one.
        private(set) var broker: SandboxBroker?

        init(policy: SandboxPolicy, identityName: String = Sandbox.identityName) throws {
            self.policy = policy
            lessPrivileged = !Sandbox.usesPlainAppContainerForComparison
            shared = try Sandbox.sharedCapability(forApp: identityName)
            let random = Sandbox.takeLaunchRandom()
            self.random = random
            launch = SecurityIdentifier(authority: 15, subAuthorities: Sandbox.launchTag + random)
            containerName = Sandbox.launchName(random)
            // The marker comes before the AppContainer: one that is
            // registered and has no marker is a dead launch's, and the next
            // sweep, here or in another app, removes it.
            let marker = UserNamed.withSecurity { security in
                Sandbox.livenessName(random[...]).withCString(encodedAs: UTF16.self) { CreateEventW(security, true, false, $0) }
            }
            guard let marker else {
                throw LaunchFailure(code: WSUDarwin.EPERM, message: "The sandbox cannot be made: the launch's marker could not be created (Windows error \(GetLastError()))")
            }
            do {
                container = try Sandbox.identity(named: containerName)
            } catch {
                // Registered, perhaps, with folders that could not be removed.
                Sandbox.removeProfile(named: containerName)
                CloseHandle(marker)
                throw error
            }
            self.marker = marker
        }

        deinit { end() }

        /// The capabilities of the child's token: this launch's own; the
        /// app's, for what it may read; `registryRead` for a less-privileged
        /// AppContainer; and the network's if the profile allows the network.
        ///
        /// Without `registryRead` a less-privileged AppContainer cannot load
        /// a library that carries a manifest, as CPython's do: the loader
        /// reads the machine's registry to set it up, and the load fails
        /// with "access denied". No grant on a file can stand in for it.
        var capabilities: [SecurityIdentifier] {
            var result = [launch, shared]
            if lessPrivileged { result.append(SecurityIdentifier.registryRead) }
            if policy.allowsNetwork {
                // internetClient, internetClientServer, privateNetworkClientServer.
                result += [1, 2, 3].map { SecurityIdentifier(authority: 15, subAuthorities: [3, $0]) }
            }
            return result
        }

        /// Makes the job and applies the grants. On failure everything
        /// already done is undone and the error says what failed.
        func prepare(fifos: [String]) throws {
            Sandbox.sweepAbandonedGrants()
            Sandbox.sweepAbandonedIdentities()
            do {
                try makeJob()
                try grantLocations()
                try admitToPipes(fifos)
                try offerBroker()
            } catch {
                end()
                throw error
            }
        }

        // MARK: Kept from the child

        // A profile may say what the child may not touch where it may write
        // (Docs/process-and-sandbox.md, "Kept from the child"): a file of a
        // certain name, which it may not write, replace, rename or remove
        // (`unwritableNames`), and a FIFO, which it may not remove
        // (`deniesRemovingFIFOs`). The child is let into a folder by an
        // entry that reaches everything in it, and Windows reads no denial
        // for an AppContainer or a capability (measured: a denial naming the
        // launch's capability, its AppContainer or ALL RESTRICTED APPLICATION
        // PACKAGES stopped nothing). So such an item is kept from the child
        // by a list of its own, which the folder's entry does not reach, and
        // in which the launch has an entry for reading and nothing more. With
        // no right to remove what is in the folder (the entry on a folder
        // leaves FILE_DELETE_CHILD out) and none to change a list, the child
        // can then read the item and do nothing else to it.

        /// Whether the profile keeps a file of this path's name from the child.
        private func isKeptName(_ path: String) -> Bool {
            guard !policy.unwritableNames.isEmpty else { return false }
            let name = path.parts(separatedBy: "\\").last?.lowercased() ?? ""
            return policy.unwritableNames.contains { $0.lowercased().isSame(as: name) }
        }

        /// Lets the launch read an item it is kept from otherwise: the item
        /// gets a list of its own if it took its folder's, without any
        /// launch's entry, and this launch's entry for reading.
        private func keep(_ handle: HANDLE) -> DWORD {
            guard let isProtected = AccessList.isProtected(handle) else { return DWORD(ERROR_ACCESS_DENIED) }
            if !isProtected {
                let code = AccessList.makeOwn(handle, dropping: Sandbox.isLaunchCapability)
                guard code == 0 else { return code }
            }
            let launch = self.launch
            return AccessList.edit(
                handle, removing: { EqualSid($0, launch.pointer) || Sandbox.isStale($0) }, adding: (launch, AccessList.read, 0))
        }

        /// Lets the launch read from a FIFO's pipe.
        private func admit(toPipe pipe: HANDLE) -> DWORD {
            if AccessList.read(pipe, type: SE_KERNEL_OBJECT, { entries, _ in
                (entries ?? []).contains { $0.isAllow && $0.identifier.map { EqualSid($0, self.launch.pointer) } == true }
            }) == true { return 0 }
            return AccessList.edit(pipe, type: SE_KERNEL_OBJECT, removing: { _ in false }, adding: (launch, 0x0012_0089, 0))  // FILE_GENERIC_READ
        }

        /// Tells the Darwin shim of the launch, so that what the app makes
        /// below the folders the child may write is kept from it as what was
        /// there already is: a file of a kept name made private, and every
        /// FIFO (SandboxedLaunches.swift). Before any of the folders is
        /// granted and walked (`grantLocationsNow`): what another thread of
        /// the app makes there from now on the shim is told to keep, and
        /// what it made before is there for the walk to find. An item made
        /// in between may come to both, so each gives the launch its one
        /// entry in place of any it has.
        private func keepWhatTheAppMakes() {
            guard !writableFolders.isEmpty else { return }
            let launch = self.launch, keepsFIFOs = policy.deniesRemovingFIFOs
            let mine: @Sendable (UnsafeMutableRawPointer) -> Bool = { EqualSid($0, launch.pointer) }
            registration = _wsuSandboxedLaunchBegan(_WSUSandboxedLaunch(
                writableFolders: writableFolders, keptNames: policy.unwritableNames
            ) { handle, item in
                switch item {
                case .keptFile:
                    _ = AccessList.edit(handle, removing: mine, adding: (launch, AccessList.read, 0))
                case .fifo:
                    _ = AccessList.edit(handle, removing: mine, adding: (launch, keepsFIFOs ? AccessList.read : AccessList.modify, 0))
                case .fifoPipe:
                    _ = AccessList.edit(handle, type: SE_KERNEL_OBJECT, removing: mine, adding: (launch, 0x0012_0089, 0))
                }
            })
        }

        // MARK: What the child asks for

        /// Where the profile denies the removal of FIFOs, the child gets a
        /// channel to ask the launcher for one: nothing a sandboxed child
        /// makes can be kept from itself, since it can change no list
        /// (SandboxBroker.swift).
        private func offerBroker() throws {
            guard policy.deniesRemovingFIFOs, !writableFolders.isEmpty else { return }
            guard let broker = SandboxBroker(handler: { [weak self] request in
                switch request {
                case .makeFIFO(let path, let mode): return self?.makeFIFO(at: path, mode: mode) ?? WSUDarwin.EPERM
                }
            }) else {
                throw LaunchFailure(
                    code: WSUDarwin.EPERM,
                    message: "The sandbox cannot be made: the channel on which the sandboxed process asks for a FIFO could not be made (Windows error \(GetLastError())). Nothing was started.")
            }
            self.broker = broker
            broker.start()
        }

        /// Makes a FIFO for the child: a marker it can see and do nothing
        /// else to, in a folder it may write. Returns an error number.
        ///
        /// The request is the child's, and the child may be hostile. The
        /// folder is opened first and checked where it really is, every link
        /// followed, and the marker is then made below that very handle: no
        /// rename meanwhile sends it elsewhere. The name is one ordinary
        /// file name, so that what the user's cleanup must remove can be
        /// named by it. Nothing that exists is replaced.
        ///
        /// A request that is served after the launch has ended would leave a
        /// marker with an entry for a launch that is over, which nothing
        /// takes away: the end of the launch has taken its entries away
        /// already. So one is refused from then on, and the launch's end
        /// waits for one that is being served: both hold the session's lock.
        fileprivate func makeFIFO(at written: String, mode: mode_t) -> Int32 {
            lock.lock()
            defer { lock.unlock() }
            guard !ended else { return WSUDarwin.EPERM }
            let path = written.backslashed
            let scalars = Array(path.unicodeScalars)
            let isLetter = { (scalar: Unicode.Scalar) in ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) }
            let hasDrive = scalars.count >= 3 && isLetter(scalars[0]) && scalars[1] == ":" && scalars[2] == "\\"
            let isExtended = path.begins(with: "\\\\?\\") && scalars.count >= 7 && isLetter(scalars[4]) && scalars[5] == ":" && scalars[6] == "\\"
            guard hasDrive || isExtended, let cut = scalars.lastIndex(of: "\\") else { return WSUDarwin.EINVAL }
            let name = String(scalars: scalars[(cut + 1)...])
            var folder = String(scalars: scalars[..<cut])
            // The root of a drive keeps its separator.
            if folder.unicodeScalars.last == ":" { folder += "\\" }
            guard Sandbox.isOrdinaryFileName(name) else { return WSUDarwin.EINVAL }
            let directory = _wsuExtendedPath(folder).withCString(encodedAs: UTF16.self) {
                CreateFileW(
                    $0, DWORD(FILE_READ_ATTRIBUTES) | DWORD(SYNCHRONIZE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                    DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
            }
            guard let directory, directory != INVALID_HANDLE_VALUE else {
                let code = GetLastError()
                return code == DWORD(ERROR_ACCESS_DENIED) ? WSUDarwin.EACCES : WSUDarwin.ENOENT
            }
            defer { CloseHandle(directory) }
            var information = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(directory, &information), information.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 else {
                return WSUDarwin.ENOTDIR
            }
            guard let place = Sandbox.finalPath(directory), writableFolders.contains(where: { Sandbox.isInside(place, $0) }) else {
                // As a Mac's sandbox answers what it denies.
                return WSUDarwin.EPERM
            }
            let launch = self.launch
            return _wsuMakeFIFO(in: directory, named: name, mode: mode) { marker in
                _ = AccessList.edit(marker, removing: { _ in false }, adding: (launch, AccessList.read, 0))
            }
        }

        private func makeJob() throws {
            guard let job = CreateJobObjectW(nil, nil) else {
                throw LaunchFailure(code: WSUDarwin.EPERM, message: "The sandbox cannot be made: no job object (Windows error \(GetLastError()))")
            }
            self.job = job
            var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
            // KILL_ON_JOB_CLOSE | ACTIVE_PROCESS | DIE_ON_UNHANDLED_EXCEPTION:
            // the child dies with the app, and is the only process there is.
            limits.BasicLimitInformation.LimitFlags = 0x2000 | 0x0008 | 0x0400
            limits.BasicLimitInformation.ActiveProcessLimit = 1
            guard SetInformationJobObject(
                job, JobObjectExtendedLimitInformation, &limits, DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size))
            else {
                throw LaunchFailure(code: WSUDarwin.EPERM, message: "The sandbox cannot be made: the job's limits were refused (Windows error \(GetLastError()))")
            }
            // Every user-interface restriction a job has: no handles from
            // outside the job, no clipboard, no system parameters, display
            // settings or global atoms, no other desktop, no logging off.
            var interface = JOBOBJECT_BASIC_UI_RESTRICTIONS(UIRestrictionsClass: 0xFF)
            guard SetInformationJobObject(
                job, JobObjectBasicUIRestrictions, &interface, DWORD(MemoryLayout<JOBOBJECT_BASIC_UI_RESTRICTIONS>.size))
            else {
                throw LaunchFailure(code: WSUDarwin.EPERM, message: "The sandbox cannot be made: the job's user-interface restrictions were refused (Windows error \(GetLastError()))")
            }
        }

        /// Read locations go to the app's capability and stay: they are the
        /// runtime, granted once. Write locations go to this launch alone.
        /// Under the lock on access lists: another launch may be granting on
        /// the same location. A launch that cannot have the lock starts
        /// nothing ("One change at a time", in `AccessList`).
        private func grantLocations() throws {
            try AccessList.withLock { turn in
                guard case .gaveUp(let why) = turn else { return try grantLocationsNow() }
                throw LaunchFailure(
                    code: WSUDarwin.EPERM,
                    message: "The sandbox cannot be made: \(why), and no access control list is changed without that lock. Nothing was started.")
            }
        }

        private func grantLocationsNow() throws {
            let writable = policy.writable
            for location in policy.readable where !writable.contains(where: { $0.path.isSamePath(as: location.path) }) {
                guard let handle = AccessList.open(location.path, write: false) else {
                    let code = GetLastError()
                    // Nothing there: nothing to read, and nothing to grant.
                    if code == DWORD(ERROR_FILE_NOT_FOUND) || code == DWORD(ERROR_PATH_NOT_FOUND) { continue }
                    throw failure(location, "its access control list cannot be read", code)
                }
                // A folder with all below it is the app's to read when
                // its own list says so in the entry that is written last
                // (`AccessList.grantTree`), or when it lets in a group every sandboxed
                // child belongs to, which is Windows' doing all the way down.
                // What a folder inherits for the capability says nothing of
                // what is below it: the grant that handed it down may not
                // have got further.
                let reachable = location.coversSubtree
                    ? AccessList.allows(handle, mask: AccessList.read, toAnyOf: groups)
                        || AccessList.hasOwnEntry(handle, mask: AccessList.read, for: shared)
                    : AccessList.allows(handle, mask: AccessList.read, toAnyOf: [shared] + groups)
                CloseHandle(handle)
                if reachable { continue }
                guard let writer = AccessList.open(location.path) else {
                    throw failure(location, "its access control list cannot be changed", GetLastError())
                }
                defer { CloseHandle(writer) }
                let code = location.coversSubtree
                    ? AccessList.grantTree(writer, mask: AccessList.read, to: shared)
                    : AccessList.edit(writer, removing: { _ in false }, adding: (shared, AccessList.read, 0))
                guard code == 0 else { throw failure(location, "its access control list cannot be changed", code) }
            }
            if !writable.isEmpty {
                // The note comes before the grants, so that no grant exists
                // that a later launch could not find.
                let note = Sandbox.journal(for: random)
                do {
                    try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let newline = String(UnicodeScalar(10))
                    try Data(writable.map(\.path).joined(separator: newline).utf8).write(to: note)
                } catch {
                    throw LaunchFailure(
                        code: WSUDarwin.EPERM,
                        message: "The sandbox cannot be made: the note of this launch's grants could not be written to \(note.path) (\(error.localizedDescription)). Nothing was started.")
                }
            }
            // Every place is opened, and every folder found where it really
            // is, before one of them is granted: the Darwin shim is told of
            // the launch first (`keepWhatTheAppMakes`).
            var places: [(location: SandboxPolicy.Location, handle: HANDLE)] = []
            defer { for place in places { CloseHandle(place.handle) } }
            for location in writable {
                guard let handle = AccessList.open(location.path) else {
                    let code = GetLastError()
                    if code == DWORD(ERROR_FILE_NOT_FOUND) || code == DWORD(ERROR_PATH_NOT_FOUND) { continue }
                    throw failure(location, "its access control list cannot be changed", code)
                }
                places.append((location, handle))
                guard location.coversSubtree else { continue }
                // Without its path nothing made in the folder could be kept from the child.
                guard let place = Sandbox.finalPath(handle) else {
                    throw failure(location, "the system does not say where it really is", GetLastError())
                }
                writableFolders.append(place)
            }
            keepWhatTheAppMakes()
            for (location, handle) in places {
                granted.append(location)
                // A place whose mode the child may not change (`fixedModes`)
                // grants it everything else on itself, and all of it on what
                // is below. Here a folder's mode is its list, which no
                // sandboxed child can change, and its attributes: read-only
                // stands for a mode without the owner's write bit, and with
                // the right to set attributes a child could also hide the
                // folder from the app's own listing of where it is.
                let isFixed = policy.fixedModes.contains { $0.isSamePath(as: location.path) }
                var code = AccessList.edit(
                    handle, removing: Sandbox.isStale,
                    adding: (launch, isFixed ? AccessList.modifyButAttributes : AccessList.modify, location.coversSubtree && !isFixed ? AccessList.subtree : 0))
                if code == 0, isFixed, location.coversSubtree {
                    code = AccessList.edit(
                        handle, removing: { _ in false }, adding: (launch, AccessList.modify, AccessList.subtree | AccessList.below))
                }
                guard code == 0 else { throw failure(location, "its access control list cannot be changed", code) }
                guard location.coversSubtree else { continue }
                // What is below inherits the entry, except items with a list
                // of their own that inherits nothing: private files and
                // folders the app made there that keep one (the Darwin shim's
                // PrivateFolder.swift). They get the entry themselves.
                //
                // The app goes on using the folder meanwhile. An item that
                // went between being listed and being looked at (the
                // temporary file of an atomic write, a folder being removed)
                // is nothing to grant. Any other failure refuses the launch.
                for item in AccessList.descendants(of: location.path) {
                    guard let handle = AccessList.open(item.path) else {
                        let code = GetLastError()
                        if code == DWORD(ERROR_FILE_NOT_FOUND) || code == DWORD(ERROR_PATH_NOT_FOUND) { continue }
                        throw failure(location, "the list of \(item.path.withoutExtendedPrefix) inside it cannot be changed", code)
                    }
                    defer { CloseHandle(handle) }
                    // What the profile keeps from the child ("Kept from the
                    // child", above), and a FIFO's pipe, which only its list
                    // opens to the child.
                    if !item.isDirectory {
                        let isFIFO = _wsuIsFIFO(handle)
                        if isFIFO {
                            let admitted: DWORD? = _wsuWithPipe(forFIFO: item.path) { self.admit(toPipe: $0) }
                            guard admitted == nil || admitted == 0 || AccessList.hasGone(handle) else {
                                throw failure(location, "the FIFO \(item.path.withoutExtendedPrefix) inside it could not be opened to the sandboxed process", admitted ?? 0)
                            }
                        }
                        if isKeptName(item.path) || (isFIFO && policy.deniesRemovingFIFOs) {
                            let code = keep(handle)
                            guard code == 0 || AccessList.hasGone(handle) else {
                                throw failure(location, "\(item.path.withoutExtendedPrefix) inside it, which the profile keeps from the sandboxed process, could not be given a list of its own", code)
                            }
                            continue
                        }
                    }
                    if AccessList.allows(handle, mask: AccessList.modify, toAnyOf: [launch]) { continue }
                    let code = AccessList.edit(
                        handle, removing: Sandbox.isStale,
                        adding: (launch, AccessList.modify, item.isDirectory ? AccessList.subtree : 0))
                    guard code == 0 || AccessList.hasGone(handle) else {
                        throw failure(location, "the list of \(item.path.withoutExtendedPrefix) inside it cannot be changed", code)
                    }
                }
            }
        }

        private func failure(_ location: SandboxPolicy.Location, _ what: String, _ code: DWORD) -> LaunchFailure {
            LaunchFailure(
                code: WSUDarwin.EPERM,
                message: "The sandbox cannot be made: \(location.path) is named by the profile, but \(what) (Windows error \(code)). Nothing was started.",
                path: location.path)
        }

        /// A named pipe is reachable from an AppContainer only if its list
        /// says so. The reader of a FIFO among the arguments is this launch.
        private func admitToPipes(_ fifos: [String]) throws {
            for fifo in fifos {
                let code: DWORD? = _wsuWithPipe(forFIFO: fifo) { pipe in
                    AccessList.edit(
                        pipe, type: SE_KERNEL_OBJECT, removing: { _ in false },
                        adding: (self.launch, 0x0012_0089, 0))  // FILE_GENERIC_READ
                }
                guard code == 0 else {
                    throw LaunchFailure(
                        code: WSUDarwin.EPERM,
                        message: "The sandbox cannot be made: the FIFO \(fifo) could not be opened to the sandboxed process (Windows error \(code.map(String.init) ?? "the pipe has gone")). Nothing was started.",
                        path: fifo)
                }
            }
        }

        /// Lets go of the launch the way the system does when the app is
        /// killed: the app's handles close, and nothing else happens. The job
        /// then kills the child. The launch's entries, its note and its
        /// AppContainer stay behind, for the next launch to take away. For
        /// tests, which cannot kill the process they run in.
        func abandon() {
            lock.lock()
            let already = ended
            ended = true
            lock.unlock()
            guard !already else { return }
            if let registration { _wsuSandboxedLaunchEnded(registration) }
            registration = nil
            broker?.childHasItsEnds()
            if let job { CloseHandle(job) }
            job = nil
            if let marker { CloseHandle(marker) }
            marker = nil
            granted = []
        }

        /// Ends the launch: whatever is still in the job is killed, the
        /// entries added for this launch are taken away, and its
        /// AppContainer is removed. Safe to call twice. It never waits
        /// without end: the wait for the lock is bounded, and entries that
        /// could not be taken away under it are left, with the launch's
        /// note, to the next launch's sweep.
        func end() {
            lock.lock()
            let already = ended
            ended = true
            lock.unlock()
            guard !already else { return }
            if let registration { _wsuSandboxedLaunchEnded(registration) }
            registration = nil
            // The channel ends with the child, which the job's end ends:
            // this process's copies of the child's ends go first.
            broker?.childHasItsEnds()
            if let job {
                TerminateJobObject(job, 0xC000_0009)
                CloseHandle(job)
            }
            job = nil
            // Under the lock on access lists. A launch that granted nothing
            // of its own has nothing to take away and does not wait for it.
            let removed = granted.isEmpty || AccessList.withLock(cap: AccessList.lockWait) { turn -> Bool in
                guard turn.isHeld else { return false }
                removeGrants()
                return true
            }
            if removed { try? FileManager.default.removeItem(at: Sandbox.journal(for: random)) }
            // The AppContainer was this launch's alone. If it cannot be
            // removed now, the marker's going leaves it to the next sweep.
            Sandbox.removeProfile(named: containerName)
            if let marker { CloseHandle(marker) }
            marker = nil
        }

        /// Takes this launch's entries away from what it was granted.
        private func removeGrants() {
            let mine: (UnsafeMutableRawPointer) -> Bool = { EqualSid($0, self.launch.pointer) }
            for location in granted {
                if let handle = AccessList.open(location.path) {
                    _ = AccessList.edit(handle, removing: mine, adding: nil)
                    CloseHandle(handle)
                }
                guard location.coversSubtree else { continue }
                for item in AccessList.descendants(of: location.path) {
                    guard let handle = AccessList.open(item.path) else { continue }
                    let hasEntry = AccessList.read(handle) { entries, _ in
                        (entries ?? []).contains { !$0.isInherited && $0.identifier.map(mine) == true }
                    } ?? false
                    if hasEntry { _ = AccessList.edit(handle, removing: mine, adding: nil) }
                    CloseHandle(handle)
                }
            }
            granted = []
        }
    }
}
