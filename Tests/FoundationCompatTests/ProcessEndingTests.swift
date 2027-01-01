@testable import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

/// How a child's end is reported, and a child that ends with the app:
/// Docs/process-and-sandbox.md, "A `Process` of the shim's own".
final class ProcessEndingTests: XCTestCase {
    private func run(_ operations: [String], configure: (FoundationCompat.Process) -> Void = { _ in }) throws -> FoundationCompat.Process {
        let process = FoundationCompat.Process()
        process.executableURL = try Probe.location()
        process.arguments = operations
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        configure(process)
        try process.run()
        return process
    }

    func testAFaultIsReportedAsTheSignalAMacSendsForIt() throws {
        // The child exits with the status Windows gives a process that
        // faulted so; it does not fault, which would leave a report with the
        // system for each. `testARealFaultEndsWithItsStatus` faults once.
        struct Fault {
            var status: UInt32, signal: Int32, what: String
            init(_ status: UInt32, _ signal: Int32, _ what: String) {
                self.status = status
                self.signal = signal
                self.what = what
            }
        }
        let faults: [Fault] = [
            Fault(0xC000_0005, WSUDarwin.SIGSEGV, "access violation"), Fault(0xC000_00FD, WSUDarwin.SIGSEGV, "stack overflow"), Fault(0x8000_0001, WSUDarwin.SIGSEGV, "guard page"),
            Fault(0xC000_0006, WSUDarwin.SIGBUS, "page not read in"), Fault(0x8000_0002, WSUDarwin.SIGBUS, "misaligned data"),
            Fault(0xC000_001D, WSUDarwin.SIGILL, "illegal instruction"), Fault(0xC000_0096, WSUDarwin.SIGILL, "privileged instruction"),
            Fault(0xC000_0094, WSUDarwin.SIGFPE, "integer division by zero"), Fault(0xC000_008E, WSUDarwin.SIGFPE, "floating division by zero"),
            Fault(0xC000_0090, WSUDarwin.SIGFPE, "invalid floating operation"), Fault(0xC000_02B5, WSUDarwin.SIGFPE, "several floating traps"),
            Fault(0x8000_0003, WSUDarwin.SIGTRAP, "breakpoint"), Fault(0x8000_0004, WSUDarwin.SIGTRAP, "single step"),
            Fault(0xC000_0409, WSUDarwin.SIGABRT, "fast failure, as abort is"), Fault(0xC000_0374, WSUDarwin.SIGABRT, "heap corruption"),
            Fault(0xC000_0420, WSUDarwin.SIGABRT, "assertion"), Fault(0xE06D_7363, WSUDarwin.SIGABRT, "a C++ exception nothing caught"),
            Fault(0xC000_0135, WSUDarwin.SIGABRT, "a library not found"), Fault(0xC000_013A, WSUDarwin.SIGINT, "Ctrl-C"),
            // What `terminate()`, `interrupt()` and the Darwin shim's `kill` end a process with.
            Fault(0xC000_000F, WSUDarwin.SIGTERM, "terminate"), Fault(0xC000_0002, WSUDarwin.SIGINT, "interrupt"), Fault(0xC000_0009, WSUDarwin.SIGKILL, "kill"),
        ]
        for fault in faults {
            let process = try run(["--exit=\(Int32(bitPattern: fault.status))"])
            process.waitUntilExit()
            XCTAssertEqual(process.terminationReason, .uncaughtSignal, fault.what)
            XCTAssertEqual(process.terminationStatus, fault.signal, fault.what)
        }
        // An exit status is an exit status, 3 included, which is how the C
        // runtime ends a program whose `abort` has a handler.
        for status: Int32 in [0, 1, 3, 153, 255] {
            let process = try run(["--exit=\(status)"])
            process.waitUntilExit()
            XCTAssertEqual(process.terminationReason, .exit)
            XCTAssertEqual(process.terminationStatus, status)
        }
    }

    func testARealFaultEndsWithItsStatus() throws {
        // The probe asks for no dialog and no report before it faults.
        let process = try run(["--crash=access"])
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .uncaughtSignal)
        XCTAssertEqual(process.terminationStatus, WSUDarwin.SIGSEGV)
    }

    func testTheSignalsOfAKilledAndATerminatedChild() throws {
        let killed = try run(["--sleep=60000"])
        XCTAssertEqual(WSUDarwin.kill(killed.processIdentifier, WSUDarwin.SIGKILL), 0)
        killed.waitUntilExit()
        XCTAssertEqual(killed.terminationReason, .uncaughtSignal)
        XCTAssertEqual(killed.terminationStatus, WSUDarwin.SIGKILL)
        let terminated = try run(["--sleep=60000"])
        terminated.terminate()
        terminated.waitUntilExit()
        XCTAssertEqual(terminated.terminationStatus, WSUDarwin.SIGTERM)
    }

    /// A test that stands for a crash of a child sends it the fault's signal
    /// (`kill(pid, SIGSEGV)`), and an app reads from the signal's number what
    /// ended the child.
    func testEverySignalThatEndsAProcessEndsItAsThatSignal() throws {
        // By the shim's names: the C runtime has some of them too.
        let numbers: [Int32] = [
            WSUDarwin.SIGSEGV, WSUDarwin.SIGBUS, WSUDarwin.SIGILL, WSUDarwin.SIGFPE, WSUDarwin.SIGTRAP, WSUDarwin.SIGABRT,
            WSUDarwin.SIGHUP, WSUDarwin.SIGINT, WSUDarwin.SIGQUIT, WSUDarwin.SIGPIPE, WSUDarwin.SIGALRM, WSUDarwin.SIGUSR1, WSUDarwin.SIGUSR2,
            WSUDarwin.SIGKILL, WSUDarwin.SIGTERM,
        ]
        for number in numbers {
            let process = try run(["--sleep=60000"])
            let sent = WSUDarwin.kill(process.processIdentifier, number)
            XCTAssertEqual(sent, 0, "signal \(number): errno \(WSUDarwin.errno)")
            process.waitUntilExit()
            XCTAssertEqual(process.terminationReason, .uncaughtSignal, "signal \(number)")
            XCTAssertEqual(process.terminationStatus, number)
        }
        // One that stops a process, or continues it, ends none.
        let process = try run(["--sleep=60000"])
        XCTAssertEqual(WSUDarwin.kill(process.processIdentifier, WSUDarwin.SIGSTOP), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.EINVAL)
        XCTAssertTrue(process.isRunning)
        process.terminate()
        process.waitUntilExit()
    }

    func testAChildThatEndsWithTheAppEndsWhenTheAppsHandleOnItsJobCloses() throws {
        let process = try run(["--sleep=60000"]) { $0._wsuEndsWithApp = true }
        XCTAssertTrue(process.isRunning)
        // As when the app is killed: its handles close, and nothing else happens.
        process.abandonGroup()
        let ended = expectation(description: "the child ended")
        DispatchQueue.global().async {
            process.waitUntilExit()
            ended.fulfill()
        }
        wait(for: [ended], timeout: 20)
        XCTAssertFalse(process.isRunning)

        // The control: any other child is left running, as on a Mac.
        let other = try run(["--sleep=60000"])
        other.abandonGroup()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(other.isRunning)
        other.terminate()
        other.waitUntilExit()
    }

    func testAChildThatEndsWithTheAppIsStillTerminatedAndWaitedForAsAnyOther() throws {
        let process = try run(["--sleep=60000"]) { $0._wsuEndsWithApp = true }
        process.terminate()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .uncaughtSignal)
        XCTAssertEqual(process.terminationStatus, WSUDarwin.SIGTERM)
        let exited = try run(["--exit=4"]) { $0._wsuEndsWithApp = true }
        exited.waitUntilExit()
        XCTAssertEqual(exited.terminationStatus, 4)
    }
}
