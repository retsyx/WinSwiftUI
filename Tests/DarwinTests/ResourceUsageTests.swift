import Foundation
import WSUDarwin
import XCTest

/// `proc_pid_rusage`, its fourth form, from Windows' counters of a process.
final class ResourceUsageTests: DarwinTestCase {
    private func usage(_ pid: pid_t) -> (status: Int32, info: rusage_info_v4) {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return (status, info)
    }

    func testARunningProcessReportsItsMemory() throws {
        let own = pid_t(ProcessInfo.processInfo.processIdentifier)
        let before = usage(own)
        XCTAssertEqual(before.status, 0, "errno \(errno)")
        XCTAssertGreaterThan(before.info.ri_phys_footprint, 1 << 20)
        XCTAssertGreaterThan(before.info.ri_resident_size, 1 << 20)
        XCTAssertGreaterThanOrEqual(before.info.ri_lifetime_max_phys_footprint, before.info.ri_phys_footprint)
        // 64 MB more of the process's own memory, written to, is seen.
        let count = 64 << 20
        let block = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 16)
        defer { block.deallocate() }
        block.initializeMemory(as: UInt8.self, repeating: 1, count: count)
        let after = usage(own)
        XCTAssertEqual(after.status, 0)
        XCTAssertGreaterThanOrEqual(after.info.ri_phys_footprint, before.info.ri_phys_footprint + UInt64(count) - (4 << 20))
    }

    func testAnEndedOrUnknownProcessIsNotFound() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "C:/Windows/System32/ping.exe")
        process.arguments = ["-n", "120", "127.0.0.1"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let pid = process.processIdentifier
        XCTAssertEqual(usage(pid).status, 0, "errno \(errno)")
        XCTAssertGreaterThan(usage(pid).info.ri_phys_footprint, 0)
        process.terminate()
        process.waitUntilExit()
        // The same ID, now ended, while Foundation still holds the process.
        assertFails(usage(pid).status, ESRCH)
        assertFails(usage(0).status, EINVAL)
        withExtendedLifetime(process) {}
    }
}
