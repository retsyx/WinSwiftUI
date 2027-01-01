import Foundation
import WinSDK
@testable import WSUDarwin
import XCTest

/// A real child process, started the way a process launcher starts one:
/// `CreateProcessW` with an explicit list of the handles the child inherits.
/// It is `ping`, which every Windows has, told to run for two minutes; it
/// knows nothing of locks and does nothing with what it inherits.
private final class Child {
    private let process: HANDLE
    let identifier: pid_t

    /// - Parameters:
    ///   - standardInput: a handle for the child's standard input. A copy
    ///     that the child can inherit is made for the launch and closed after.
    ///   - handles: further handles for the child to inherit, as they are.
    init(standardInput: HANDLE, inheriting handles: [HANDLE]) throws {
        let current = GetCurrentProcess()
        var input: HANDLE?
        guard DuplicateHandle(current, standardInput, current, &input, 0, true, DWORD(DUPLICATE_SAME_ACCESS)), let input else {
            throw XCTSkip("could not duplicate a handle: \(GetLastError())")
        }
        defer { CloseHandle(input) }
        var inheritable = SECURITY_ATTRIBUTES(
            nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: nil, bInheritHandle: true)
        let null: HANDLE = "NUL".withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), &inheritable, DWORD(OPEN_EXISTING), 0, nil)
        }
        defer { CloseHandle(null) }

        // The list of what the child inherits: its standard streams and the handles asked for.
        var inherited: [HANDLE?] = ([input, null] + handles).map { Optional($0) }
        var size: SIZE_T = 0
        InitializeProcThreadAttributeList(nil, 1, 0, &size)
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { storage.deallocate() }
        let attributes = OpaquePointer(storage)
        let handleList: DWORD_PTR = 0x0002_0002
        guard InitializeProcThreadAttributeList(attributes, 1, 0, &size) else { throw XCTSkip("no attribute list: \(GetLastError())") }
        defer { DeleteProcThreadAttributeList(attributes) }

        var startup = STARTUPINFOEXW()
        startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
        startup.StartupInfo.dwFlags = DWORD(STARTF_USESTDHANDLES)
        startup.StartupInfo.hStdInput = input
        startup.StartupInfo.hStdOutput = null
        startup.StartupInfo.hStdError = null
        startup.lpAttributeList = attributes
        var information = PROCESS_INFORMATION()
        var command = Array(#""C:\Windows\System32\ping.exe" -n 120 127.0.0.1"#.utf16) + [0]
        let created: Bool = inherited.withUnsafeMutableBufferPointer { list in
            guard UpdateProcThreadAttribute(
                attributes, 0, handleList, list.baseAddress, SIZE_T(list.count * MemoryLayout<HANDLE?>.size), nil, nil)
            else { return false }
            return withUnsafeMutablePointer(to: &startup) {
                $0.withMemoryRebound(to: STARTUPINFOW.self, capacity: 1) { startup in
                    CreateProcessW(nil, &command, nil, nil, true, DWORD(EXTENDED_STARTUPINFO_PRESENT), nil, nil, startup, &information)
                }
            }
        }
        guard created else { throw XCTSkip("could not start a child process: \(GetLastError())") }
        CloseHandle(information.hThread)
        process = information.hProcess
        identifier = pid_t(information.dwProcessId)
    }

    var isRunning: Bool { WaitForSingleObject(process, 0) == DWORD(WAIT_TIMEOUT) }

    /// Whether the child is seen to have exited within `seconds`.
    func hasExited(within seconds: Double) -> Bool {
        WaitForSingleObject(process, DWORD(seconds * 1000)) == WAIT_OBJECT_0
    }

    /// Ends the child and waits until it has gone, handles and all.
    func end() {
        TerminateProcess(process, 0)
        WaitForSingleObject(process, INFINITE)
    }

    deinit {
        if isRunning { end() }
        CloseHandle(process)
    }
}

/// `flock` and child processes: Docs/darwin-descriptors.md, "flock".
///
/// On a Mac a lock belongs to the open file, so a child that was given a
/// locked descriptor keeps the file locked after its parent has closed its
/// own descriptors, or died. Mac code leases a folder to a worker that way.
final class LockInheritanceTests: DarwinTestCase {
    private func openLease(creating: Bool = false) -> Int32 {
        let flags = creating ? O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC : O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let descriptor = open(path(".lad-build-lease"), flags, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        return descriptor
    }

    private func handle(of descriptor: Int32) throws -> HANDLE {
        try XCTUnwrap(_wsuHandle(forDescriptor: descriptor)?.handle)
    }

    /// Starts a child with a duplicate of `descriptor` as its standard input
    /// and, through the launcher's seam, whatever keeps that descriptor's
    /// lock held. Then closes the duplicate, as the launcher's caller would.
    private func startChild(holding descriptor: Int32, file: StaticString = #filePath, line: UInt = #line) throws -> Child {
        let copy = fcntl(descriptor, F_DUPFD_CLOEXEC, 3)
        XCTAssertGreaterThanOrEqual(copy, 3, file: file, line: line)
        defer { close(copy) }
        return try _wsuWithLockHandles(heldThrough: [copy]) { handles in
            XCTAssertEqual(handles.count, 1, "one lock, one handle for the child", file: file, line: line)
            return try Child(standardInput: try handle(of: copy), inheriting: handles)
        }
    }

    /// The proof: the parent's descriptors are closed, which is all that the
    /// parent's death would do, and the lock is held until the child exits.
    func testASharedLockIsHeldByAChildAfterItsTakerHasLetGo() throws {
        let lease = openLease(creating: true)
        XCTAssertEqual(flock(lease, LOCK_SH | LOCK_NB), 0)
        XCTAssertTrue(_wsuLockCanBeInherited(lease))
        let child = try startChild(holding: lease)
        XCTAssertEqual(close(lease), 0)

        // Cleanup's probe, from a descriptor of its own: the folder is still leased.
        let probe = openLease()
        assertFails(flock(probe, LOCK_EX | LOCK_NB), EWOULDBLOCK, "the child holds the lock")
        // A shared lock is compatible with the one the child holds.
        XCTAssertEqual(flock(probe, LOCK_SH | LOCK_NB), 0)
        XCTAssertEqual(flock(probe, LOCK_UN), 0)
        assertFails(flock(probe, LOCK_EX | LOCK_NB), EWOULDBLOCK)
        // Still advisory: the file is read, written and renamed under it.
        XCTAssertEqual(writeAll(probe, "LAD CAD scratch directory v1\n"), 29, "errno \(errno)")
        XCTAssertEqual(rename(path(".lad-build-lease"), path("renamed")), 0, "errno \(errno)")
        // The lock is on the file, not on its name.
        let byNewName = open(path("renamed"), O_RDWR | O_NOFOLLOW)
        assertFails(flock(byNewName, LOCK_EX | LOCK_NB), EWOULDBLOCK)
        XCTAssertEqual(close(byNewName), 0)

        XCTAssertTrue(child.isRunning)
        child.end()
        XCTAssertEqual(flock(probe, LOCK_EX | LOCK_NB), 0, "the child has gone and nobody holds the lock: errno \(errno)")
        XCTAssertEqual(close(probe), 0)
    }

    func testAnExclusiveLockHeldByAChildKeepsEveryLockerOut() throws {
        let lease = openLease(creating: true)
        XCTAssertEqual(flock(lease, LOCK_EX | LOCK_NB), 0)
        let child = try startChild(holding: lease)
        XCTAssertEqual(close(lease), 0)

        let probe = openLease()
        assertFails(flock(probe, LOCK_SH | LOCK_NB), EWOULDBLOCK)
        assertFails(flock(probe, LOCK_EX | LOCK_NB), EWOULDBLOCK)

        // A blocking request waits for the child to go.
        let started = Date()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { child.end() }
        XCTAssertEqual(flock(probe, LOCK_SH), 0)
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 0.3, "the lock should have waited for the child")
        // A dying process's handles close, which is what frees the lock, an
        // instant before the process is seen to have exited.
        XCTAssertTrue(child.hasExited(within: 10))
        XCTAssertEqual(flock(probe, LOCK_EX | LOCK_NB), 0)
        XCTAssertEqual(close(probe), 0)
    }

    /// Without the handle there is no lock in the child: this is what a
    /// launcher that does not use the seam gets, and what every child got
    /// before the seam existed.
    func testAChildThatIsNotGivenTheHandleDoesNotHoldTheLock() throws {
        let lease = openLease(creating: true)
        XCTAssertEqual(flock(lease, LOCK_SH | LOCK_NB), 0)
        let child = try Child(standardInput: try handle(of: lease), inheriting: [])
        XCTAssertEqual(close(lease), 0)

        // The child has the file open, and that alone holds nothing.
        XCTAssertTrue(child.isRunning)
        let probe = openLease()
        XCTAssertEqual(flock(probe, LOCK_EX | LOCK_NB), 0, "errno \(errno)")
        XCTAssertEqual(close(probe), 0)
        child.end()
    }

    /// Where Windows still differs from Darwin, written down as a test. On
    /// Darwin `LOCK_UN` through any descriptor of the open file releases the
    /// lock for all of them, a child's included. Here the child's handle
    /// keeps the lock held until the child exits: the difference errs
    /// towards "locked".
    func testUnlockingDoesNotReleaseWhatAChildHolds() throws {
        let lease = openLease(creating: true)
        XCTAssertEqual(flock(lease, LOCK_SH | LOCK_NB), 0)
        let child = try startChild(holding: lease)
        XCTAssertEqual(flock(lease, LOCK_UN), 0)

        let probe = openLease()
        assertFails(flock(probe, LOCK_EX | LOCK_NB), EWOULDBLOCK)
        child.end()
        XCTAssertEqual(flock(probe, LOCK_EX | LOCK_NB), 0, "errno \(errno)")
        XCTAssertEqual(close(probe), 0)
        XCTAssertEqual(close(lease), 0)
    }

    /// A lock outlasts the unlinking of its file, for those who still have
    /// the file open, and has nothing to do with a new file of the same name.
    func testALockHeldByAChildIsOnTheFileAndNotOnWhatTakesItsName() throws {
        let lease = openLease(creating: true)
        XCTAssertEqual(flock(lease, LOCK_EX | LOCK_NB), 0)
        let child = try startChild(holding: lease)
        let old = fcntl(lease, F_DUPFD_CLOEXEC, 3)
        XCTAssertEqual(close(lease), 0)
        XCTAssertEqual(flock(old, LOCK_UN), 0)

        XCTAssertEqual(unlinkat(AT_FDCWD, path(".lad-build-lease"), 0), 0, "errno \(errno)")
        let successor = openLease(creating: true)
        XCTAssertEqual(flock(successor, LOCK_EX | LOCK_NB), 0, "a new file of the same name is not locked: errno \(errno)")
        // The unlinked file is still locked, as seen through a descriptor that still has it.
        assertFails(flock(old, LOCK_SH | LOCK_NB), EWOULDBLOCK)
        child.end()
        XCTAssertEqual(flock(old, LOCK_SH | LOCK_NB), 0, "errno \(errno)")
        XCTAssertEqual(close(old), 0)
        XCTAssertEqual(close(successor), 0)
    }

    /// A lock that cannot be marked, written down as a test. Here the cause
    /// is an object of another kind under the marker's name; a volume that
    /// gives its files no identity has the same effect. Such a lock works
    /// among the living and cannot be given to a child: the seam says so by
    /// yielding nothing, and nothing pretends otherwise. A taken name can
    /// deny a lock, and never grants one.
    func testALockThatCannotBeMarkedIsNotOfferedToAChild() throws {
        let descriptor = openLease(creating: true)
        let names = try XCTUnwrap(LockMarker.names(for: try handle(of: descriptor)))
        let taken: HANDLE = try XCTUnwrap(names.shared.withCString(encodedAs: UTF16.self) { CreateMutexW(nil, false, $0) })

        XCTAssertEqual(flock(descriptor, LOCK_SH | LOCK_NB), 0, "errno \(errno)")
        XCTAssertFalse(_wsuLockCanBeInherited(descriptor), "the lock has no marker")
        _wsuWithLockHandles(heldThrough: [descriptor]) { XCTAssertEqual($0.count, 0) }

        // Among the living it is a lock like any other.
        let other = openLease()
        assertFails(flock(other, LOCK_EX | LOCK_NB), EWOULDBLOCK)
        XCTAssertEqual(flock(descriptor, LOCK_UN), 0)
        // With nobody holding the lock, the taken name still refuses an
        // exclusive request: it looks like a shared lock left with a child.
        assertFails(flock(other, LOCK_EX | LOCK_NB), EWOULDBLOCK)
        XCTAssertEqual(flock(other, LOCK_SH | LOCK_NB), 0)

        CloseHandle(taken)
        XCTAssertEqual(flock(other, LOCK_EX | LOCK_NB), 0, "errno \(errno)")
        XCTAssertTrue(_wsuLockCanBeInherited(other))
        XCTAssertEqual(close(other), 0)
        XCTAssertEqual(close(descriptor), 0)
    }

    /// A child holds a lock's marker, which is all it is given it for: it
    /// may wait on it, and may neither set it nor read or rewrite the list
    /// that says who may.
    func testTheHandleAChildIsGivenHoldsTheMarkerAndDoesNothingElse() throws {
        let descriptor = openLease(creating: true)
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0, "errno \(errno)")
        _wsuWithLockHandles(heldThrough: [descriptor]) { handles in
            XCTAssertEqual(handles.count, 1)
            guard let handle = handles.first else { return }
            // 0x102, WAIT_TIMEOUT: it can be waited on, and a marker is never set.
            XCTAssertEqual(WaitForSingleObject(handle, 0), 0x102)
            if SetEvent(handle) {
                ResetEvent(handle)
                XCTFail("the child could set the marker")
            } else {
                XCTAssertEqual(GetLastError(), DWORD(ERROR_ACCESS_DENIED))
            }
            var security: PSECURITY_DESCRIPTOR?
            XCTAssertEqual(
                GetSecurityInfo(handle, SE_KERNEL_OBJECT, 0x4, nil, nil, nil, nil, &security), DWORD(ERROR_ACCESS_DENIED),
                "the child could read the marker's list")
            if let security { LocalFree(security) }
        }
        XCTAssertEqual(flock(descriptor, LOCK_UN), 0)
        XCTAssertEqual(close(descriptor), 0)
    }

    /// Descriptors that hold no lock, or share one, ask nothing extra of the launcher.
    func testTheSeamYieldsOneHandlePerLockAndNoneWithoutOne() throws {
        let locked = openLease(creating: true)
        let copy = fcntl(locked, F_DUPFD_CLOEXEC, 3)
        let unlocked = open(path("plain"), O_RDWR | O_CREAT, 0o600)
        var ends: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&ends), 0)

        _wsuWithLockHandles(heldThrough: [locked, copy, unlocked, ends[0], 0, 1, 2, 9_999]) { XCTAssertEqual($0.count, 0) }
        XCTAssertFalse(_wsuLockCanBeInherited(locked))
        XCTAssertEqual(flock(copy, LOCK_SH), 0)
        // The descriptor and its duplicate are one open file with one lock.
        var seen: [UnsafeMutableRawPointer] = []
        _wsuWithLockHandles(heldThrough: [locked, copy, unlocked, ends[0]]) {
            XCTAssertEqual($0.count, 1)
            seen = $0
            var flags: DWORD = 0
            XCTAssertTrue(GetHandleInformation($0[0], &flags))
            XCTAssertNotEqual(flags & DWORD(HANDLE_FLAG_INHERIT), 0, "the handle can be inherited during the launch")
        }
        // Afterwards the handle is closed: nothing inheritable is left lying about.
        var flags: DWORD = 0
        XCTAssertFalse(GetHandleInformation(seen[0], &flags) && flags & DWORD(HANDLE_FLAG_INHERIT) != 0)
        XCTAssertEqual(flock(locked, LOCK_UN), 0)
        XCTAssertFalse(_wsuLockCanBeInherited(copy))
        for descriptor in [locked, copy, unlocked, ends[0], ends[1]] { XCTAssertEqual(close(descriptor), 0) }
    }
}
