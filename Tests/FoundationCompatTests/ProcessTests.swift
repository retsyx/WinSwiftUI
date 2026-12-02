@testable import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

/// The shim's `Process`, launching the probe without a sandbox:
/// Docs/process-and-sandbox.md, "A `Process` of the shim's own".
///
/// Every assertion is on what the child reported, not on what the launcher
/// believes it did.
final class ProcessTests: XCTestCase {
    private var probe: URL!
    private var folder: URL!

    override func setUpWithError() throws {
        probe = try Probe.location()
        folder = try Probe.makeFolder("Process")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    func testArgumentsEnvironmentAndDirectoryReachTheChild() throws {
        let arguments = ["plain", "two words", "quote\"inside", "trailing\\", "a\\\"b c", "", "héllo wörld ✓", "--exit=0"]
        let temporary = folder.appendingPathComponent("tmp")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let (report, process) = try Probe.run(probe, arguments) {
            $0.environment = ["PATH": "/usr/bin:/bin", "HOME": self.folder.path, "TMPDIR": temporary.path, "GREETING": "héllo wörld"]
            $0.currentDirectoryURL = self.folder
        }
        XCTAssertTrue(report.finished, report.text)
        XCTAssertEqual(Array(report.arguments.dropFirst()), arguments)
        XCTAssertEqual(report.environment["GREETING"], "héllo wörld")
        XCTAssertEqual(report.environment["PATH"]?.lowercased(), ProcessLaunch.systemDirectory(ProcessInfo.processInfo.environment).lowercased())
        XCTAssertEqual(report.environment["TEMP"], Probe.windows(temporary))
        XCTAssertEqual(report.environment["TMP"], Probe.windows(temporary))
        XCTAssertEqual(report.environment["USERPROFILE"], Probe.windows(folder))
        XCTAssertNotNil(report.environment["SystemRoot"])
        // An explicit environment is the whole environment.
        XCTAssertNil(report.environment["USERNAME"])
        XCTAssertEqual(report.workingDirectory?.lowercased(), Probe.windows(folder).lowercased())
        XCTAssertEqual(report.inAppContainer, false)
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(process.terminationReason, .exit)
    }

    func testZerosEndArgumentsAndEnvironmentEntriesAsOnAMac() throws {
        let (report, process) = try Probe.run(probe, ["first\0--exit=9", "second", "\0", "last"]) {
            $0.environment = ["SAFE": "value\0INJECTED=yes", "NAME\0X": "kept", "PATH": "/usr/bin:/bin"]
        }
        // An argument is cut at its zero; the arguments after it are all there.
        XCTAssertEqual(Array(report.arguments.dropFirst()), ["first", "second", "", "last"])
        XCTAssertEqual(process.terminationStatus, 0, "the text after a zero was taken for an argument")
        // A value is cut at its zero, and what followed did not become a variable.
        XCTAssertEqual(report.environment["SAFE"], "value")
        XCTAssertNil(report.environment["INJECTED"])
        XCTAssertEqual(report.environment["NAME"], "kept")
        XCTAssertTrue(report.finished)
    }

    func testWithoutAnEnvironmentTheChildHasTheParents() throws {
        let (report, _) = try Probe.run(probe, [])
        XCTAssertEqual(report.environment["USERNAME"], ProcessInfo.processInfo.environment["USERNAME"])
        XCTAssertNotNil(report.environment.first { $0.key.caseInsensitiveCompare("PATH") == .orderedSame })
        // Plus PYTHONUTF8 where this process's locale would make a Mac's Python use UTF-8.
        let own = ProcessInfo.processInfo.environment
        if ProcessLaunch.pythonShouldUseUTF8(in: own) {
            XCTAssertEqual(report.environment["PYTHONUTF8"], "1")
        } else {
            XCTAssertEqual(report.environment["PYTHONUTF8"], own.first { $0.key.caseInsensitiveCompare("PYTHONUTF8") == .orderedSame }?.value)
        }
        // Everything else of this process's reaches it as it is.
        for name in ["USERPROFILE", "SystemRoot", "LOCALAPPDATA", "TEMP", "COMPUTERNAME"] {
            XCTAssertEqual(report.environment[name], own[name], name)
        }
    }

    func testExitStatusAndTerminationHandler() throws {
        let ended = expectation(description: "the termination handler ran")
        let (report, process) = try Probe.run(probe, ["--exit=7"]) {
            $0.terminationHandler = { finished in
                XCTAssertFalse(finished.isRunning)
                XCTAssertEqual(finished.terminationStatus, 7)
                ended.fulfill()
            }
        }
        XCTAssertTrue(report.finished)
        wait(for: [ended], timeout: 10)
        XCTAssertFalse(process.isRunning)
        XCTAssertEqual(process.terminationStatus, 7)
        XCTAssertEqual(process.terminationReason, .exit)
        XCTAssertGreaterThan(process.processIdentifier, 0)
        XCTAssertThrowsError(try process.run(), "a process runs once")
    }

    func testANotificationIsPostedWhenThereIsNoHandler() throws {
        let process = FoundationCompat.Process()
        process.executableURL = probe
        process.arguments = ["--exit=3"]
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let posted = expectation(forNotification: FoundationCompat.Process.didTerminateNotification, object: process)
        try process.run()
        wait(for: [posted], timeout: 10)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 3)
    }

    func testStandardInputThroughAPipe() throws {
        let input = Pipe()
        let (report, _) = try Probe.run(probe, ["--stdin"]) { process in
            process.standardInput = input
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                input.fileHandleForWriting.write(Data("from the test".utf8))
                try? input.fileHandleForWriting.close()
            }
        }
        XCTAssertEqual(report.standardInput, "from the test")
    }

    func testStandardStreamsAsFiles() throws {
        let source = folder.appendingPathComponent("input.txt")
        let destination = folder.appendingPathComponent("output.txt")
        try Data("read from a file".utf8).write(to: source)
        XCTAssertTrue(FileManager.default.createFile(atPath: destination.path, contents: nil))
        let process = FoundationCompat.Process()
        process.executableURL = probe
        process.arguments = ["--stdin"]
        process.standardInput = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: destination)
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try output.close()
        let report = ProbeReport(try String(contentsOf: destination, encoding: .utf8))
        XCTAssertEqual(report.standardInput, "read from a file")
        XCTAssertTrue(report.finished)
    }

    func testTheNullDeviceIsAnEmptyInput() throws {
        let (report, _) = try Probe.run(probe, ["--stdin"])
        XCTAssertEqual(report.standardInput, "")
    }

    func testTerminateEndsTheChildAsASignalWould() throws {
        for (signal, end) in [
            (Int32(15), { (process: FoundationCompat.Process) in process.terminate() }),
            (Int32(2), { (process: FoundationCompat.Process) in process.interrupt() }),
            (Int32(9), { (process: FoundationCompat.Process) in XCTAssertEqual(WSUDarwin.kill(process.processIdentifier, WSUDarwin.SIGKILL), 0) }),
        ] {
            let process = FoundationCompat.Process()
            process.executableURL = probe
            process.arguments = ["--sleep=60000"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            XCTAssertTrue(process.isRunning)
            end(process)
            process.waitUntilExit()
            XCTAssertFalse(process.isRunning)
            XCTAssertEqual(process.terminationReason, .uncaughtSignal)
            XCTAssertEqual(process.terminationStatus, signal)
        }
    }

    func testTerminateEndsWhatTheChildStartedToo() throws {
        // The child starts a child of its own, which says it runs, waits to
        // be told to go on, and then leaves a file.
        func run(_ label: String, end: (FoundationCompat.Process) -> Void) throws -> (go: URL, after: URL) {
            let ready = folder.appendingPathComponent("\(label)-ready.txt"), go = folder.appendingPathComponent("\(label)-go.txt")
            let after = folder.appendingPathComponent("\(label)-after.txt")
            let inner = "\"\(Probe.windows(probe))\" --write=\(Probe.windows(ready)) --wait-file=\(Probe.windows(go)) --write=\(Probe.windows(after))"
            let process = FoundationCompat.Process()
            process.executableURL = probe
            process.arguments = ["--spawn=\(inner)"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            for _ in 0..<500 where !FileManager.default.fileExists(atPath: ready.path) { Thread.sleep(forTimeInterval: 0.02) }
            XCTAssertTrue(FileManager.default.fileExists(atPath: ready.path), "\(label): the child's own child did not start")
            end(process)
            process.waitUntilExit()
            return (go, after)
        }
        func leavesItsFile(_ files: (go: URL, after: URL)) throws -> Bool {
            try Data().write(to: files.go)
            for _ in 0..<75 where !FileManager.default.fileExists(atPath: files.after.path) { Thread.sleep(forTimeInterval: 0.02) }
            return FileManager.default.fileExists(atPath: files.after.path)
        }

        // terminate(): the child cannot be told to stop what it started, as a
        // program on a Mac is, so that ends with it.
        XCTAssertFalse(try leavesItsFile(try run("terminated") { $0.terminate() }), "what the child started outlived terminate()")
        // Darwin's kill ends the one process, as on a Mac, and what it
        // started goes on (and ends by itself here, once told to).
        let killed = try run("killed") { XCTAssertEqual(WSUDarwin.kill($0.processIdentifier, WSUDarwin.SIGKILL), 0) }
        XCTAssertTrue(try leavesItsFile(killed), "what the child started did not outlive a kill of the child alone")
    }

    func testOnlyTheListedHandlesReachTheChild() throws {
        // A file this process holds open through a handle a child could
        // inherit, as any library in an app might.
        let held = folder.appendingPathComponent("held-open.txt")
        try Data("not for the child".utf8).write(to: held)
        var inheritable = SECURITY_ATTRIBUTES(
            nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: nil, bInheritHandle: true)
        let handle = Probe.windows(held).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), &inheritable, DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return XCTFail("could not open the file: \(GetLastError())") }
        defer { CloseHandle(handle) }
        let input = folder.appendingPathComponent("the-input.txt")
        try Data("for the child".utf8).write(to: input)

        let (report, _) = try Probe.run(probe, ["--stdin"]) { $0.standardInput = try FileHandle(forReadingFrom: input) }
        XCTAssertEqual(report.standardInput, "for the child")
        XCTAssertTrue(report.openFiles.contains { $0.hasSuffix("the-input.txt") }, "the child's own input is among its handles")
        XCTAssertFalse(report.openFiles.contains { $0.hasSuffix("held-open.txt") }, "a handle that was not on the list reached the child")

        // The control: Foundation's own `Process` has no list, and the same
        // file does reach its child. This is what the list is for.
        let control = Foundation.Process()
        control.executableURL = probe
        let output = Pipe()
        control.standardOutput = output
        control.standardInput = FileHandle.nullDevice
        try control.run()
        let leaked = ProbeReport(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        control.waitUntilExit()
        XCTAssertTrue(leaked.openFiles.contains { $0.hasSuffix("held-open.txt") }, "the control no longer shows the leak the list prevents")
    }

    func testACommandLineWindowsCannotTakeIsRefusedInWordsThatSayWhy() throws {
        // As long as Windows takes: the child gets it whole.
        let long = String(repeating: "x", count: 30_000)
        let (report, _) = try Probe.run(probe, [long, "--exit=0"]) { _ in }
        XCTAssertTrue(report.finished, report.text)
        XCTAssertEqual(report.arguments.dropFirst().first?.count, long.count)

        // Longer, which a Mac would take: "argument list too long", and nothing started.
        let process = FoundationCompat.Process()
        process.executableURL = probe
        process.arguments = [String(repeating: "x", count: 40_000)]
        XCTAssertThrowsError(try process.run()) { error in
            XCTAssertEqual((error as NSError).domain, NSPOSIXErrorDomain)
            XCTAssertEqual((error as NSError).code, Int(WSUDarwin.E2BIG))
            XCTAssertTrue(error.localizedDescription.contains("command line"), error.localizedDescription)
        }
        XCTAssertFalse(process.isRunning)
    }

    func testAMissingExecutableIsNoSuchFile() {
        for path in ["/usr/bin/env", "/bin/sh", folder.appendingPathComponent("nothing-here").path] {
            let process = FoundationCompat.Process()
            process.executableURL = URL(fileURLWithPath: path)
            XCTAssertThrowsError(try process.run(), path) { error in
                XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
                XCTAssertEqual((error as NSError).code, CocoaError.Code.fileNoSuchFile.rawValue)
            }
            XCTAssertFalse(process.isRunning)
        }
    }

    func testAProgramNamedWithoutItsExtension() throws {
        let copy = folder.appendingPathComponent("bin/tool.exe")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: probe, to: copy)
        let named = folder.appendingPathComponent("bin/tool")
        XCTAssertTrue(FileManager.default._wsuIsExecutableFile(atPath: named.path))
        XCTAssertTrue(FileManager.default._wsuFileExists(atPath: named.path))
        for path in [named.path, _wsuPOSIXPath(named.path)] {
            XCTAssertTrue(FileManager.default._wsuIsExecutableFile(atPath: path), path)
            let (report, process) = try Probe.run(URL(fileURLWithPath: path), ["--exit=5"])
            XCTAssertEqual(report.arguments.first?.lowercased(), Probe.windows(copy).lowercased(), path)
            XCTAssertEqual(process.terminationStatus, 5)
        }
    }

    func testTheSystemsTarStandsForUsrBinTar() throws {
        let (text, process) = try Probe.run(URL(fileURLWithPath: "/usr/bin/tar"), ["--version"])
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(text.text.lowercased().contains("tar"), text.text)
    }

    func testAScriptRunsThroughItsInterpreterAndOnlyWithAnExecuteBit() throws {
        // The probe is the interpreter: it reports what it was started with.
        let script = folder.appendingPathComponent("agent")
        let interpreter = probe.path
        XCTAssertTrue(FileManager.default._wsuCreateFile(
            atPath: script.path, contents: Data("#!\(interpreter) --marker\nbody\n".utf8), attributes: [.posixPermissions: 0o600]))

        // No execute bit: not executable, and it does not run.
        XCTAssertFalse(FileManager.default._wsuIsExecutableFile(atPath: script.path))
        let refused = FoundationCompat.Process()
        refused.executableURL = script
        XCTAssertThrowsError(try refused.run()) { error in
            XCTAssertEqual((error as NSError).domain, NSPOSIXErrorDomain)
            XCTAssertEqual((error as NSError).code, Int(WSUDarwin.EACCES))
        }

        try FileManager.default._wsuSetAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        XCTAssertTrue(FileManager.default._wsuIsExecutableFile(atPath: script.path))
        let (report, process) = try Probe.run(script, ["one", "two words"])
        XCTAssertEqual(Array(report.arguments.dropFirst()), ["--marker", Probe.windows(script), "one", "two words"])
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testAScriptForBinShRunsOnlyWhenSomethingStandsForIt() throws {
        let script = folder.appendingPathComponent("codex")
        XCTAssertTrue(FileManager.default._wsuCreateFile(
            atPath: script.path, contents: Data("#!/bin/sh\necho hello\n".utf8), attributes: [.posixPermissions: 0o755]))
        func setConfiguration(_ value: String?) {
            _ = "WSU_VIRTUAL_EXECUTABLES".withCString(encodedAs: UTF16.self) { name in
                if let value { return value.withCString(encodedAs: UTF16.self) { SetEnvironmentVariableW(name, $0) } }
                return SetEnvironmentVariableW(name, nil)
            }
        }
        let before = ProcessInfo.processInfo.environment["WSU_VIRTUAL_EXECUTABLES"]
        defer { setConfiguration(before) }

        // Windows has no /bin/sh, and the general layer does not pretend it has.
        setConfiguration(nil)
        XCTAssertFalse(FileManager.default._wsuIsExecutableFile(atPath: script.path))
        XCTAssertThrowsError(try Probe.run(script, []))

        // A test environment that has a shell offers it for one process tree.
        setConfiguration("/bin/sh=\(Probe.windows(probe))")
        XCTAssertTrue(FileManager.default._wsuIsExecutableFile(atPath: script.path))
        let (report, _) = try Probe.run(script, ["argument"]) { $0.environment = ["ONLY": "this"] }
        XCTAssertEqual(Array(report.arguments.dropFirst()), [Probe.windows(script), "argument"])
        // The configuration reaches the tree below, explicit environment or not.
        XCTAssertEqual(report.environment["WSU_VIRTUAL_EXECUTABLES"], "/bin/sh=\(Probe.windows(probe))")
    }

    func testABatchFileNamedByTheTableIsNotRun() throws {
        // Windows would run it through cmd.exe, which reads the arguments by
        // its own rules: with the quoting a program is given, the argument
        // below starts a second command (measured before the table refused
        // such an entry).
        let marker = folder.appendingPathComponent("second-command.txt")
        let tool = folder.appendingPathComponent("tool.cmd")
        try Data("@echo off\r\necho ran> \"\(Probe.windows(folder))\\tool-ran.txt\"\r\n".utf8).write(to: tool)
        let name = Array("WSU_VIRTUAL_EXECUTABLES".utf16) + [0]
        let before = ProcessInfo.processInfo.environment["WSU_VIRTUAL_EXECUTABLES"]
        defer { _ = before.map { SetEnvironmentVariableW(name, Array($0.utf16) + [0]) } ?? SetEnvironmentVariableW(name, nil) }
        XCTAssertTrue(SetEnvironmentVariableW(name, Array("/usr/local/bin/wsu-test-tool=\(Probe.windows(tool))".utf16) + [0]))

        XCTAssertFalse(FileManager.default._wsuIsExecutableFile(atPath: "/usr/local/bin/wsu-test-tool"))
        XCTAssertThrowsError(try Probe.run(URL(fileURLWithPath: "/usr/local/bin/wsu-test-tool"), ["x\"&echo injected>\"\(Probe.windows(marker))\"&rem \""])) {
            XCTAssertTrue($0.localizedDescription.contains("is not a program"), $0.localizedDescription)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("tool-ran.txt").path), "the batch file ran")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "a second command ran")
    }

    func testALockedLeaseAsStandardInputKeepsItsLockWhileTheChildLives() throws {
        let lease = folder.appendingPathComponent("lease")
        try Data("lease".utf8).write(to: lease)
        let release = folder.appendingPathComponent("release")

        /// Whether somebody holds the lock: a second open of the file cannot take it.
        func isLocked() -> Bool {
            let other = WSUDarwin.open(lease.path, WSUDarwin.O_RDWR)
            XCTAssertGreaterThanOrEqual(other, 0)
            defer { XCTAssertEqual(WSUDarwin.close(other), 0) }
            if WSUDarwin.flock(other, LOCK_EX | LOCK_NB) == 0 {
                XCTAssertEqual(WSUDarwin.flock(other, LOCK_UN), 0)
                return false
            }
            XCTAssertEqual(WSUDarwin.errno, WSUDarwin.EWOULDBLOCK)
            return true
        }

        let descriptor = WSUDarwin.open(lease.path, WSUDarwin.O_RDWR)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        XCTAssertEqual(WSUDarwin.flock(descriptor, LOCK_EX | LOCK_NB), 0)
        guard _wsuLockCanBeInherited(descriptor) else {
            XCTAssertEqual(WSUDarwin.close(descriptor), 0)
            throw XCTSkip("the file's volume gives it no identity, so its lock has no marker a child could inherit")
        }
        XCTAssertTrue(isLocked())

        // What LAD does: the child's standard input is a duplicate of the lease.
        let duplicate = WSUDarwin.fcntl(descriptor, F_DUPFD_CLOEXEC, 3)
        XCTAssertGreaterThanOrEqual(duplicate, 0)
        let process = FoundationCompat.Process()
        process.executableURL = probe
        process.arguments = ["--wait-file=\(Probe.windows(release))", "--exit=0"]
        process.standardInput = FileHandle(_wsuFileDescriptor: duplicate, closeOnDealloc: true)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()

        // The parent lets go of every descriptor it has on the lease.
        process.standardInput = nil
        XCTAssertEqual(WSUDarwin.close(descriptor), 0)
        _wsuReleaseDeadDescriptors()
        XCTAssertTrue(process.isRunning)
        XCTAssertTrue(isLocked(), "the lock went with the parent's descriptors although the child lives")

        // The child exits, and the lock goes with it.
        try Data().write(to: release)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        var free = false
        for _ in 0..<100 where !free {
            free = !isLocked()
            if !free { Thread.sleep(forTimeInterval: 0.02) }
        }
        XCTAssertTrue(free, "the lock outlived the child")
    }
}
