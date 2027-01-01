import Foundation
import WinSDK
@testable import WSUDarwin
import XCTest

/// `confstr`, the clocks, the list of processes, `dlsym` and `memmem`.
final class SystemFactTests: DarwinTestCase {
    private func configuration(_ name: Int32) -> String? {
        let size = confstr(name, nil, 0)
        guard size > 0 else { return nil }
        var buffer = [CChar](repeating: 1, count: size)
        XCTAssertEqual(confstr(name, &buffer, size), size)
        return String(cString: buffer)
    }

    /// The process's own `LOCALAPPDATA` says where the user's folders are,
    /// here a folder of the test's.
    func testTheUsersFoldersAreThereAndPrivate() throws {
        let before = ProcessInfo.processInfo.environment["LOCALAPPDATA"]
        let local = path("Local")
        XCTAssertEqual(mkdirat(AT_FDCWD, local, 0o755), 0)
        setenv("LOCALAPPDATA", local, 1)
        defer { if let before { setenv("LOCALAPPDATA", before, 1) } else { unsetenv("LOCALAPPDATA") } }
        for name in [_CS_DARWIN_USER_DIR, _CS_DARWIN_USER_CACHE_DIR] {
            for _ in 0..<2 {
                let folder = try XCTUnwrap(configuration(name), "errno \(errno)")
                XCTAssertTrue(folder.hasPrefix("/"), folder)
                XCTAssertTrue(folder.hasSuffix("/"), folder)
                XCTAssertTrue(folder.lowercased().hasPrefix(_wsuMacPath(local).lowercased() + "/"), folder)
                var information = stat()
                XCTAssertEqual(lstat(String(folder.dropLast()), &information), 0)
                XCTAssertEqual(information.st_mode, S_IFDIR | 0o700)
                XCTAssertEqual(information.st_uid, getuid())
                // One that was opened up is made private again.
                XCTAssertEqual(chmod(folder, 0o755), 0)
            }
        }
        XCTAssertNotEqual(configuration(_CS_DARWIN_USER_DIR), configuration(_CS_DARWIN_USER_CACHE_DIR))
        XCTAssertEqual(configuration(_CS_DARWIN_USER_TEMP_DIR), _wsuMacPath(_wsuMacTemporaryFolder()) + "/")

        var short = [CChar](repeating: 1, count: 4)
        XCTAssertGreaterThan(confstr(_CS_DARWIN_USER_DIR, &short, 4), 4)
        XCTAssertEqual(short[3], 0)
        XCTAssertEqual(confstr(12_345, nil, 0), 0)
        XCTAssertEqual(errno, EINVAL)
    }

    func testClocks() {
        for clock in [CLOCK_REALTIME, CLOCK_MONOTONIC, CLOCK_MONOTONIC_RAW, CLOCK_UPTIME_RAW] {
            let first = clock_gettime_nsec_np(clock)
            usleep(20_000)
            let passed = clock_gettime_nsec_np(clock) - first
            XCTAssertTrue((15_000_000..<5_000_000_000).contains(passed), "clock \(clock.rawValue): \(passed)")
        }
        let up = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        XCTAssertGreaterThanOrEqual(clock_gettime_nsec_np(CLOCK_MONOTONIC), up)
        var now = WSUDarwin.timespec()
        XCTAssertEqual(clock_gettime(CLOCK_REALTIME, &now), 0)
        XCTAssertEqual(Double(now.tv_sec), Date().timeIntervalSince1970, accuracy: 2)
        XCTAssertEqual(clock_gettime_nsec_np(clockid_t(77)), 0)
        XCTAssertEqual(errno, EINVAL)

        var base = mach_timebase_info_data_t()
        XCTAssertEqual(mach_timebase_info(&base), KERN_SUCCESS)
        let awake = mach_absolute_time() * UInt64(base.numer) / UInt64(base.denom)
        XCTAssertLessThan(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - awake, 1_000_000_000)
    }

    /// A thread's clock runs while it works and stands while it waits.
    func testAThreadsProcessorTime() {
        let idle = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        usleep(100_000)
        XCTAssertLessThan(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - idle, 50_000_000)
        let working = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), process = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        let end = clock_gettime_nsec_np(CLOCK_MONOTONIC) + 30_000_000_000
        while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - working < 60_000_000, clock_gettime_nsec_np(CLOCK_MONOTONIC) < end {}
        XCTAssertGreaterThanOrEqual(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - working, 60_000_000)
        XCTAssertGreaterThanOrEqual(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - process, 40_000_000)
    }

    /// It tells apart less than one of the scheduler's ticks, and agrees
    /// with Windows' own count over many.
    func testAThreadsProcessorTimeIsFine() {
        func counted() -> UInt64 {
            var created = FILETIME(), ended = FILETIME(), kernel = FILETIME(), user = FILETIME()
            XCTAssertTrue(GetThreadTimes(GetCurrentThread(), &created, &ended, &kernel, &user))
            return (UInt64(kernel.dwLowDateTime) + UInt64(user.dwLowDateTime)) * 100
        }
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), before = counted()
        var least = UInt64.max, last = start
        while last - start < 400_000_000 {
            let now = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            if now > last { least = min(least, now - last) }
            last = now
        }
        XCTAssertLessThan(least, 100_000)
        XCTAssertEqual(Double(counted() - before), 400_000_000, accuracy: 80_000_000)
    }

    func testTheUsersProcesses() throws {
        func list(_ type: Int32, _ of: UInt32) -> [pid_t] {
            let size = proc_listpids(UInt32(type), of, nil, 0)
            XCTAssertGreaterThan(size, 0)
            var found = [pid_t](repeating: 0, count: Int(size) / 4 + 256)
            let bytes = proc_listpids(UInt32(type), of, &found, Int32(found.count * 4))
            return Array(found.prefix(Int(bytes) / 4))
        }
        let own = pid_t(GetCurrentProcessId())
        let mine = list(PROC_UID_ONLY, getuid()), all = list(PROC_ALL_PIDS, 0)
        XCTAssertTrue(mine.contains(own))
        XCTAssertTrue(all.contains(own))
        XCTAssertLessThan(mine.count, all.count, "the system's processes are not the user's")
        XCTAssertFalse(list(PROC_UID_ONLY, getuid() ^ 1).contains(own))

        let (process, input, _) = try Tools.python("import sys; sys.stdin.read()", [])
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        var children = [pid_t](repeating: 0, count: 64)
        let count = proc_listchildpids(own, &children, 64 * 4)
        XCTAssertTrue(children.prefix(Int(count)).contains(process.processIdentifier))
        XCTAssertEqual(proc_listpids(UInt32(PROC_ALL_PIDS), 0, &children, 8), 8)
    }

    /// The errors the C runtime does not know have numbers and messages of their own.
    func testErrorsTheRuntimeLacks() {
        var numbers: Set<Int32> = []
        for (number, message) in [(ENOATTR, "Attribute not found"), (EDQUOT, "Disc quota exceeded"),
                                  (ESTALE, "Stale NFS file handle"), (EHOSTDOWN, "Host is down")] {
            XCTAssertTrue(numbers.insert(number).inserted)
            XCTAssertEqual(String(cString: WSUDarwin.strerror(number)), message)
        }
        for number in Int32(1)...140 where !numbers.contains(number) {
            XCTAssertFalse(["Disc quota exceeded", "Host is down"].contains(String(cString: WSUDarwin.strerror(number))))
        }
        // The C runtime's words for these are not Darwin's.
        for (number, message) in [(WSUDarwin.EBUSY, "Resource busy"), (WSUDarwin.ENOTTY, "Inappropriate ioctl for device"),
                                  (WSUDarwin.EADDRINUSE, "Address already in use"), (Int32(9999), "Unknown error: 9999")] {
            XCTAssertEqual(String(cString: WSUDarwin.strerror(number)), message)
        }
        let others: [Int32] = [
            WSUDarwin.ENOSPC, WSUDarwin.EIO, WSUDarwin.ETIMEDOUT, WSUDarwin.EHOSTUNREACH, WSUDarwin.ENOTCONN, WSUDarwin.EROFS,
        ]
        XCTAssertTrue(numbers.isDisjoint(with: others))
        XCTAssertEqual(errorNumber(forWindowsError: DWORD(ERROR_DISK_QUOTA_EXCEEDED)), EDQUOT)
        XCTAssertEqual(errorNumber(forWindowsError: DWORD(ERROR_FILE_INVALID)), ESTALE)
        XCTAssertEqual(errorNumber(forWindowsError: DWORD(ERROR_HOST_DOWN)), EHOSTDOWN)
    }

    func testTheProcessAndCopiesOfStrings() {
        XCTAssertEqual(WSUDarwin.getpid(), ProcessInfo.processInfo.processIdentifier)
        let copy = WSUDarwin.strdup("text")
        XCTAssertEqual(copy.map { String(cString: $0) }, "text")
        free(copy)
    }

    func testSymbols() {
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2)
        XCTAssertNil(dlsym(everywhere, "sandbox_check"))
        XCTAssertNotNil(dlsym(everywhere, "GetCurrentProcessId"))
    }

    func testFindingBytes() {
        let text = Array("one two three two".utf8)
        text.withUnsafeBytes { bytes in
            let base = bytes.baseAddress!
            func place(_ word: String, in count: Int = 17) -> Int? {
                Array(word.utf8).withUnsafeBytes { memmem(base, count, $0.baseAddress, $0.count).map { UnsafeRawPointer($0) - base } }
            }
            XCTAssertEqual(place("two"), 4)
            XCTAssertEqual(place("three two"), 8)
            XCTAssertEqual(place("one"), 0)
            XCTAssertEqual(place("two", in: 6), nil)
            XCTAssertEqual(place("t t"), nil)
            XCTAssertEqual(place(""), 0)
            XCTAssertEqual(place("one two three two and more"), nil)
        }
    }

    // MARK: Hardware, memory

    func testFactsByName() {
        func fact<Value: FixedWidthInteger>(_ name: String, _ type: Value.Type) -> Value? {
            var value: Value = 0, size = MemoryLayout<Value>.size
            guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
            XCTAssertEqual(size, MemoryLayout<Value>.size, name)
            return value
        }
        XCTAssertEqual(fact("hw.memsize", UInt64.self), ProcessInfo.processInfo.physicalMemory)
        let logical = fact("hw.logicalcpu", Int32.self) ?? 0, physical = fact("hw.physicalcpu", Int32.self) ?? 0
        XCTAssertEqual(Int(logical), ProcessInfo.processInfo.processorCount)
        XCTAssertEqual(fact("hw.ncpu", Int32.self), logical)
        XCTAssertTrue((1...logical).contains(physical), "\(physical) of \(logical)")
        let virtual = fact("kern.hv_vmm_present", Int32.self)
        XCTAssertTrue(virtual == 0 || virtual == 1)

        var size = 0
        XCTAssertEqual(sysctlbyname("hw.memsize", nil, &size, nil, 0), 0)
        XCTAssertEqual(size, 8)
        // What there is room for is given, and the call fails.
        var bytes = [UInt8](repeating: 0, count: 8), short = 4
        XCTAssertEqual(sysctlbyname("hw.memsize", &bytes, &short, nil, 0), -1)
        XCTAssertEqual(errno, WSUDarwin.ENOMEM)
        XCTAssertEqual(short, 4)
        XCTAssertEqual(bytes[4...], [0, 0, 0, 0])
        assertFails(sysctlbyname("hw.none", nil, &size, nil, 0), ENOENT)
        var one: Int32 = 1
        assertFails(sysctlbyname("hw.ncpu", nil, nil, &one, 4), EPERM)
    }

    func testTheHeapAndTheProcessGrowWithWhatIsAllocated() throws {
        func heap() -> malloc_statistics_t {
            var statistics = malloc_statistics_t()
            malloc_zone_statistics(nil, &statistics)
            return statistics
        }
        func footprint() -> Int {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            XCTAssertEqual(result, KERN_SUCCESS)
            XCTAssertGreaterThan(info.resident_size, 0)
            XCTAssertGreaterThanOrEqual(info.resident_size_peak, info.resident_size)
            XCTAssertGreaterThan(info.virtual_size, info.phys_footprint)
            XCTAssertEqual(info.page_size, 4096)
            return Int(info.phys_footprint)
        }
        let size = 64 << 20, before = heap(), printBefore = footprint()
        // A large block, and many small ones.
        let block = malloc(size)
        memset(block, 1, size)
        let small = (0..<10_000).map { _ in malloc(100) }
        let during = heap(), printDuring = footprint()
        free(block)
        small.forEach { free($0) }
        let after = heap(), printAfter = footprint()
        XCTAssertEqual(Double(during.size_in_use - before.size_in_use), Double(size + 1_000_000), accuracy: 2_000_000)
        XCTAssertGreaterThanOrEqual(during.blocks_in_use, before.blocks_in_use + 9_000)
        XCTAssertGreaterThanOrEqual(during.size_allocated, during.size_in_use)
        XCTAssertLessThan(after.size_in_use - before.size_in_use, 2_000_000)
        XCTAssertGreaterThanOrEqual(after.max_size_in_use, during.size_in_use)
        XCTAssertGreaterThan(printDuring - printBefore, size * 9 / 10)
        XCTAssertLessThan(printAfter, printDuring - size / 2)

        var info = integer_t(), count: mach_msg_type_number_t = 1
        XCTAssertEqual(task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), &info, &count), KERN_INVALID_ARGUMENT, "no room")
    }

    // MARK: Descriptors

    func testEveryNumberOfTheTableCanBeAskedQuickly() throws {
        var ends: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&ends), 0)
        defer { ends.forEach { close($0) } }
        try make("file")
        let file = open(path("file"), O_RDONLY)
        defer { close(file) }
        XCTAssertGreaterThan(getdtablesize(), max(file, ends[0], ends[1]))
        func pipes() -> Set<Int32> {
            Set((0..<getdtablesize()).filter {
                var info = stat()
                guard fstat($0, &info) == 0 else {
                    XCTAssertEqual(errno, EBADF)
                    return false
                }
                return info.st_mode & S_IFMT == S_IFIFO
            })
        }
        let start = ContinuousClock.now
        let open = pipes()
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
        XCTAssertTrue(open.isSuperset(of: ends))
        XCTAssertFalse(open.contains(file))
        close(ends.removeLast())
        XCTAssertEqual(pipes().count, open.count - 1)
    }

    func testAFileIsCutOrGrownByItsPath() throws {
        try make("file", containing: "0123456789")
        XCTAssertEqual(truncate(path("file"), 4), 0)
        XCTAssertEqual(contents("file"), "0123")
        XCTAssertEqual(truncate(path("file"), 6), 0)
        XCTAssertEqual(contents("file"), "0123\0\0")
        // Somebody has it open, and may.
        let descriptor = open(path("file"), O_RDWR)
        XCTAssertEqual(truncate(path("file"), 0), 0)
        XCTAssertEqual(close(descriptor), 0)
        XCTAssertEqual(contents("file"), "")
        assertFails(truncate(path("file"), -1), EINVAL)
        assertFails(truncate(path("none"), 0), ENOENT)
        assertFails(truncate(path(""), 0), EISDIR)
        XCTAssertEqual(chmod(path("file"), 0o400), 0)
        assertFails(truncate(path("file"), 0), EACCES)
        XCTAssertEqual(chmod(path("file"), 0o600), 0)
    }
}
