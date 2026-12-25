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
}
