@testable import FoundationCompat
import Synchronization
import WinSDK
import WSUDarwin
import XCTest

/// The rules of a profile that narrow, with the probe as the sandboxed
/// program: Docs/process-and-sandbox.md, "Kept from the child", "What the
/// child asks for" and "Measured: what a child may do to what it may write".
///
/// As in `SandboxTests`, every assertion is on what the probe reports it
/// could do, and each denial has its control: the same operation under a
/// profile without the rule, or with the user's rights.
final class SandboxRulesTests: XCTestCase {
    private var root: URL!
    private var runtime: URL!
    private var writable: URL!
    private var outside: URL!
    private var probe: URL!
    private var lock: TestLaunchNamesLock?

    /// A profile with none of the rules.
    private let plainProfile = """
        (version 1)
        (deny default)
        (allow file-read* (subpath (param "RUNTIME")) (subpath (param "OUT")))
        (allow file-write* (subpath (param "OUT")))
        (allow process-exec (literal (param "PROBE")))

        """

    /// The rules, as LAD's profile has them, about a name of the tests' own.
    private let rules = #"""
        (deny file-write-create (vnode-type SYMLINK))
        (deny file-clone)
        (deny file-write-unlink (vnode-type FIFO))
        (deny system-fcntl (fcntl-command F_PREALLOCATE))
        (deny file-write* (regex #"/\.kept-lease$"))
        (deny file-write-mode (literal (param "OUT")))
        (deny file-write-acl)
        (deny syscall-unix (syscall-number 217 427))
        (deny process-info*)
        (allow process-info* (target self))
        (allow sysctl-read)
        (deny sysctl-read (sysctl-name-prefix "kern.proc"))
        """#

    private var ruledProfile: String { plainProfile + rules }

    override func setUpWithError() throws {
        guard Sandbox.isAvailable else { throw XCTSkip("this Windows has no AppContainers") }
        lock = try TestLaunchNamesLock()
        let original = try Probe.location()
        Sandbox.identityName = "WSU.Tests.\(UUID().uuidString.prefix(8))"
        Sandbox.launchNamePrefix = "wsu.test."
        root = try Probe.makeFolder("Rules")
        Sandbox.setJournalFolder(root.appendingPathComponent("grants"))
        runtime = root.appendingPathComponent("runtime")
        writable = root.appendingPathComponent("out")
        outside = root.appendingPathComponent("outside")
        for folder in [runtime!, writable!, outside!] {
            try FileManager.default._wsuCreateDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try FileManager.default.copyItem(at: original, to: runtime.appendingPathComponent("probe.exe"))
        probe = runtime.appendingPathComponent("probe")
        try Data("secret".utf8).write(to: outside.appendingPathComponent("secret.txt"))
    }

    override func tearDown() {
        Sandbox.setJournalFolder(nil)
        Sandbox.setNextLaunchRandom(nil)
        if let root { try? FileManager.default.removeItem(at: root) }
        Sandbox.sweepAbandonedIdentities()
        let left = Sandbox.registeredLaunchNames().filter { name in
            Sandbox.launchRandom(ofName: name).map { Sandbox.launchIsOver($0[...]) } == true
        }
        XCTAssertEqual(left, [], "AppContainers of launches that are over are still registered")
        Sandbox.launchNamePrefix = "wsu.run."
        lock?.release()
        lock = nil
    }

    /// A sandboxed probe that has been started and not yet waited for.
    private struct Running {
        var process: FoundationCompat.Process
        var output: Pipe

        /// Waits for the probe and gives its report.
        func report() -> ProbeReport {
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return ProbeReport(String(decoding: data, as: UTF8.self))
        }
    }

    private func start(_ operations: [String], profile: String) throws -> Running {
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-D", "RUNTIME=\(runtime.path)", "-D", "OUT=\(writable.path)", "-D", "PROBE=\(probe.path)", "-p", profile, probe.path]
            + operations
        let output = Pipe()
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = runtime
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": writable.path, "TMPDIR": writable.path]
        try process.run()
        return Running(process: process, output: output)
    }

    private func sandboxed(_ operations: [String], profile: String) throws -> ProbeReport {
        try start(operations, profile: profile).report()
    }

    private func unsandboxed(_ operations: [String]) throws -> ProbeReport {
        try Probe.run(probe, operations) { $0.currentDirectoryURL = self.runtime }.report
    }

    private func path(_ folder: URL, _ name: String) -> String { Probe.windows(folder.appendingPathComponent(name)) }

    /// A private file as an app makes its lease: `open` with `O_CREAT`,
    /// `O_EXCL` and mode `0o600`.
    private func makePrivateFile(_ url: URL, _ text: String = "lease") throws {
        let descriptor = WSUDarwin.open(url.path, WSUDarwin.O_RDWR | WSUDarwin.O_CREAT | WSUDarwin.O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(WSUDarwin.errno) for \(url.path)")
        let bytes = Array(text.utf8)
        XCTAssertEqual(WSUDarwin.write(descriptor, bytes, bytes.count), bytes.count)
        XCTAssertEqual(WSUDarwin.close(descriptor), 0)
    }

    private func status(_ url: URL) -> WSUDarwin.stat {
        var information = WSUDarwin.stat()
        XCTAssertEqual(WSUDarwin.lstat(url.path, &information), 0, "errno \(WSUDarwin.errno) for \(url.path)")
        return information
    }

    /// Everything a program might do to a file but read it.
    private func tampering(with file: String, beside folder: URL, tag: String) -> [String] {
        [
            "--append=\(file)", "--truncate=\(file)", "--write=\(file)", "--hardlink=\(path(folder, "link-\(tag)"))|\(file)",
            "--attributes=\(file)|1", "--times=\(file)", "--access-list=\(file)",
            "--rename=\(file)|\(path(folder, "moved-\(tag)"))",
            "--write=\(path(folder, "new-\(tag)"))", "--rename=\(path(folder, "new-\(tag)"))|\(file)",
            "--delete=\(file)",
        ]
    }

    /// The operations of `tampering`, as the probe names them, with the argument each reports.
    private func tamperingResults(_ report: ProbeReport, file: String, tag: String) -> [(String, String?)] {
        let name = file.lowercased()
        func outcome(_ operation: String, _ suffix: String) -> String? { report.outcome(operation, suffix) }
        return [
            ("append", outcome("append", name)), ("truncate", outcome("truncate", name)), ("write", outcome("write", name)),
            ("hardlink", outcome("hardlink", "link-\(tag)")), ("attributes", outcome("attributes", name)), ("times", outcome("times", name)),
            ("write-dac", outcome("write-dac", name)), ("write-owner", outcome("write-owner", name)),
            ("set-access-list", outcome("set-access-list", name)),
            ("rename away", outcome("rename", "moved-\(tag)")), ("rename over", report.results.first { $0.operation == "rename" && $0.argument.lowercased() == name }?.outcome),
            ("delete-by-handle", outcome("delete-by-handle", name)), ("delete", outcome("delete", name)),
        ]
    }

    // MARK: A file of a kept name

    func testAFileOfAKeptNameCanBeReadAndNothingElse() throws {
        // As an app has it: private, in a private folder whose list it takes;
        // one in a folder below; and one the app makes while the child runs.
        let nested = writable.appendingPathComponent("nested"), late = writable.appendingPathComponent("late")
        for folder in [nested, late] {
            try FileManager.default._wsuCreateDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        let leases = [writable.appendingPathComponent(".kept-lease"), nested.appendingPathComponent(".Kept-Lease"), late.appendingPathComponent(".kept-lease")]
        try makePrivateFile(leases[0])
        try makePrivateFile(leases[1])
        let folderBefore = Probe.accessList(Probe.windows(writable))
        let go = writable.appendingPathComponent("go")

        var operations = ["--wait-file=\(Probe.windows(go))"]
        for (index, lease) in leases.enumerated() {
            operations += ["--read=\(Probe.windows(lease))"] + tampering(with: Probe.windows(lease), beside: lease.deletingLastPathComponent(), tag: "\(index)")
        }
        // Another file beside them is the child's to do with as it likes.
        try makePrivateFile(writable.appendingPathComponent("other.txt"))
        operations += tampering(with: path(writable, "other.txt"), beside: writable, tag: "other")
        let running = try start(operations, profile: ruledProfile)
        let launch = try XCTUnwrap(running.process.session?.launch.text)
        try makePrivateFile(leases[2])
        // While the child runs it is named on each for reading and nothing more.
        for lease in leases {
            let list = try XCTUnwrap(Probe.accessList(Probe.windows(lease)))
            XCTAssertTrue(list.contains("(A;;0x1200a9;;;\(launch))"), "\(lease.path): \(list)")
            XCTAssertEqual(list.components(separatedBy: launch).count, 2, "\(lease.path) names the launch more than once: \(list)")
            XCTAssertTrue(list.hasPrefix("D:P"), "\(lease.path) still takes its folder's list: \(list)")
        }
        try Data().write(to: go)
        let report = running.report()
        XCTAssertTrue(report.finished, report.text)
        XCTAssertEqual(report.inAppContainer, true)

        for (index, lease) in leases.enumerated() {
            let file = Probe.windows(lease)
            XCTAssertEqual(report.outcome("read", file), "ok", "\(file)\n\(report.text)")
            XCTAssertEqual(report.data("read", file), "lease")
            for (operation, outcome) in tamperingResults(report, file: file, tag: "\(index)") {
                XCTAssertEqual(outcome, "error 5", "\(operation) of \(file) was not refused\n\(report.text)")
            }
            // It is what it was, and the app's as it was: its own, private, one name.
            XCTAssertEqual(try String(contentsOf: lease, encoding: .utf8), "lease")
            let information = status(lease)
            XCTAssertEqual(information.st_uid, getuid())
            XCTAssertEqual(information.st_mode & 0o777, 0o600, String(information.st_mode, radix: 8))
            XCTAssertEqual(information.st_nlink, 1)
            XCTAssertEqual(information.st_size, 5)
            // Nothing of the launch stays on it.
            let list = try XCTUnwrap(Probe.accessList(file))
            XCTAssertFalse(list.contains("S-1-15-3-1024-1465079123"), list)
            XCTAssertFalse(list.contains("S-1-15-2-"), list)
        }
        // The control within the same launch: the file beside them.
        for (operation, outcome) in tamperingResults(report, file: path(writable, "other.txt"), tag: "other")
        where !["write-dac", "write-owner", "set-access-list", "delete"].contains(operation) {
            XCTAssertEqual(outcome, "ok", "\(operation) of the other file\n\(report.text)")
        }
        XCTAssertEqual(Probe.accessList(Probe.windows(writable)), folderBefore, "the folder's list is not as it was")
        // The app removes it as before.
        XCTAssertEqual(WSUDarwin.unlink(leases[0].path), 0, "errno \(WSUDarwin.errno)")

        // The control: without the rule a file of that name is the child's to write.
        try makePrivateFile(leases[0])
        let control = try sandboxed(tampering(with: Probe.windows(leases[0]), beside: writable, tag: "control"), profile: plainProfile)
        for (operation, outcome) in tamperingResults(control, file: Probe.windows(leases[0]), tag: "control")
        where !["write-dac", "write-owner", "set-access-list", "delete"].contains(operation) {
            XCTAssertEqual(outcome, "ok", "\(operation) without the rule\n\(control.text)")
        }
    }

    func testAKeptFileWithAListOfItsOwnIsNamedForReadingOnly() throws {
        // A private file outside a private folder keeps a list of its own:
        // the launch is named on it for reading, where any other gets writing.
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("WSURulesShared-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: output) }
        let lease = output.appendingPathComponent(".kept-lease")
        try makePrivateFile(lease)
        XCTAssertTrue(try XCTUnwrap(Probe.accessList(Probe.windows(lease))).hasPrefix("D:P"))
        let before = Probe.accessList(Probe.windows(lease))

        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        let file = Probe.windows(lease)
        process.arguments = ["-D", "RUNTIME=\(runtime.path)", "-D", "OUT=\(output.path)", "-D", "PROBE=\(probe.path)", "-p", ruledProfile, probe.path,
                             "--read=\(file)"] + tampering(with: file, beside: output, tag: "own")
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = runtime
        try process.run()
        let report = Running(process: process, output: pipe).report()
        XCTAssertEqual(report.outcome("read", file), "ok", report.text)
        for (operation, outcome) in tamperingResults(report, file: file, tag: "own") {
            XCTAssertEqual(outcome, "error 5", "\(operation) was not refused\n\(report.text)")
        }
        XCTAssertEqual(Probe.accessList(file), before, "the file's list is not as it was")
    }

    // MARK: A place whose mode is fixed

    func testThePlaceWhoseModeIsFixedKeepsItsAttributes() throws {
        let out = Probe.windows(writable)
        let operations = [
            "--attributes=\(out)|1", "--attributes=\(out)|2", "--times=\(out)", "--access-list=\(out)",
            // What is inside is the child's.
            "--write=\(path(writable, "file.txt"))", "--attributes=\(path(writable, "file.txt"))|1", "--mkdir=\(path(writable, "sub"))",
            "--attributes=\(path(writable, "sub"))|2", "--times=\(path(writable, "sub"))", "--write=\(path(writable, "sub\\inner.txt"))",
        ]
        let before = Probe.accessList(out)
        let report = try sandboxed(operations, profile: ruledProfile)
        XCTAssertTrue(report.finished, report.text)
        for (operation, argument) in [("attributes", out), ("times", out), ("write-dac", out), ("write-owner", out), ("set-access-list", out)] {
            XCTAssertEqual(report.results.first { $0.operation == operation && $0.argument == argument }?.outcome, "error 5", "\(operation)\n\(report.text)")
        }
        XCTAssertEqual(report.results.filter { $0.operation == "attributes" && $0.argument == out }.map(\.outcome), ["error 5", "error 5"])
        XCTAssertEqual(report.outcome("write", "out\\file.txt"), "ok", report.text)
        XCTAssertEqual(report.outcome("attributes", "out\\file.txt"), "ok", report.text)
        XCTAssertEqual(report.outcome("mkdir", "out\\sub"), "ok", report.text)
        XCTAssertEqual(report.outcome("attributes", "out\\sub"), "ok", report.text)
        XCTAssertEqual(report.outcome("times", "out\\sub"), "ok", report.text)
        XCTAssertEqual(report.outcome("write", "sub\\inner.txt"), "ok", report.text)
        let attributes = out.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        XCTAssertEqual(attributes & DWORD(FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_HIDDEN), 0)
        XCTAssertEqual(status(writable).st_mode & 0o777, 0o700)
        XCTAssertEqual(Probe.accessList(out), before)

        // The control: without the rule the folder's attributes are the child's to set.
        let control = try sandboxed(["--attributes=\(out)|2", "--times=\(out)", "--attributes=\(out)|80"], profile: plainProfile)
        XCTAssertEqual(control.results.filter { $0.operation == "attributes" }.map(\.outcome), ["ok", "ok"], control.text)
        XCTAssertEqual(control.outcome("times", "out"), "ok", control.text)
    }

    func testAFixedModeInsideAWritableFolderIsRefused() throws {
        let profile = plainProfile + "(deny file-write-mode (literal \"\(writable.appendingPathComponent("inner").path)\"))"
        // Refused as a sandbox that could not be applied: the probe never
        // starts, and standard error names the rule.
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-D", "RUNTIME=\(runtime.path)", "-D", "OUT=\(writable.path)", "-D", "PROBE=\(probe.path)", "-p", profile,
                             probe.path, "--write=\(path(writable, "ran.txt"))"]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.currentDirectoryURL = runtime
        try process.run()
        let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 71, text)
        XCTAssertTrue(text.contains("is not itself a place the profile names for writing"), text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path(writable, "ran.txt")), "the probe ran")
    }

    // MARK: FIFOs

    func testAFIFOCanBeSeenByTheChildAndNotTakenAway() throws {
        let before = writable.appendingPathComponent("before"), during = writable.appendingPathComponent("during")
        let made = writable.appendingPathComponent("made"), go = writable.appendingPathComponent("go")
        XCTAssertEqual(WSUDarwin.mkfifo(before.path, 0o600), 0)
        let out = Probe.windows(writable)

        var operations = ["--wait-file=\(Probe.windows(go))"]
        // The child asks the launcher for one, and for what it may not have.
        operations += [
            "--mkfifo=\(Probe.windows(made))", "--mkfifo=\(Probe.windows(made))", "--mkfifo=\(path(outside, "fifo"))",
            "--mkfifo=\(out)\\..\\outside\\fifo", "--mkfifo=\(out)\\NUL", "--mkfifo=\(out)\\a:b", "--mkfifo=\(out)\\ends.",
            "--mkfifo=relative", "--mkfifo=\(out)\\missing\\fifo", "--mkfifo=\(path(writable, "shared"))|666",
            "--broker-line=unlink \(Probe.windows(made))", "--broker-line=mkfifo 9 \(out)\\bad-mode",
        ]
        for fifo in [before, during, made, writable.appendingPathComponent("shared")] {
            let file = Probe.windows(fifo)
            operations += ["--fifo=\(file)", "--read=\(file)"] + tampering(with: file, beside: writable, tag: fifo.lastPathComponent)
        }
        let running = try start(operations, profile: ruledProfile)
        XCTAssertEqual(WSUDarwin.mkfifo(during.path, 0o600), 0)
        try Data().write(to: go)
        let report = running.report()
        XCTAssertTrue(report.finished, report.text)

        // What the launcher answered: an error number, 0 for a FIFO made.
        let asked = report.results.filter { $0.operation == "mkfifo" }.map { "\($0.argument.replacingOccurrences(of: out + "\\", with: "OUT\\")) \($0.outcome)" }
        XCTAssertEqual(asked, [
            "OUT\\made ok", "OUT\\made error \(WSUDarwin.EEXIST)", "\(path(outside, "fifo")) error \(WSUDarwin.EPERM)",
            "OUT\\..\\outside\\fifo error \(WSUDarwin.EPERM)", "OUT\\NUL error \(WSUDarwin.EINVAL)", "OUT\\a:b error \(WSUDarwin.EINVAL)",
            "OUT\\ends. error \(WSUDarwin.EINVAL)", "relative error \(WSUDarwin.EINVAL)", "OUT\\missing\\fifo error \(WSUDarwin.ENOENT)",
            "OUT\\shared ok",
        ], report.text)
        XCTAssertEqual(report.results.filter { $0.operation == "broker-line" }.map(\.outcome), ["error \(WSUDarwin.ENOSYS)", "error \(WSUDarwin.ENOSYS)"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("fifo").path))

        for fifo in [before, during, made, writable.appendingPathComponent("shared")] {
            let file = Probe.windows(fifo)
            // The child sees a FIFO, and the app's have a pipe to read.
            XCTAssertEqual(report.outcome("fifo", file), "ok", "\(file)\n\(report.text)")
            let hasPipe = report.data("fifo", file)?.hasPrefix("\\\\.\\pipe\\wsu-fifo-") == true
            XCTAssertEqual(hasPipe, fifo == before || fifo == during, "\(file): \(report.data("fifo", file) ?? "")")
            for (operation, outcome) in tamperingResults(report, file: file, tag: fifo.lastPathComponent) {
                XCTAssertEqual(outcome, "error 5", "\(operation) of the FIFO \(file) was not refused\n\(report.text)")
            }
            // The app sees a FIFO, its own to remove.
            XCTAssertEqual(status(fifo).st_mode & S_IFMT, S_IFIFO, file)
            XCTAssertEqual(status(fifo).st_uid, getuid())
            let list = try XCTUnwrap(Probe.accessList(file))
            XCTAssertFalse(list.contains("S-1-15-3-1024-1465079123"), list)
            XCTAssertEqual(WSUDarwin.unlink(fifo.path), 0, "errno \(WSUDarwin.errno) for \(file)")
        }

        // The control: without the rule there is no channel, and a FIFO the
        // app made is the child's to remove.
        XCTAssertEqual(WSUDarwin.mkfifo(before.path, 0o600), 0)
        let control = try sandboxed(["--mkfifo=\(Probe.windows(made))", "--fifo=\(Probe.windows(before))", "--delete=\(Probe.windows(before))"], profile: plainProfile)
        XCTAssertEqual(control.outcome("mkfifo", "made"), "error 1000", control.text)
        XCTAssertNil(control.environment[SandboxBroker.environmentName])
        XCTAssertEqual(control.outcome("fifo", "before"), "ok", control.text)
        XCTAssertEqual(control.outcome("delete-by-handle", "before"), "ok", control.text)
    }

    func testTheChannelIsTheLaunchsOwnWhateverTheEnvironmentSays() throws {
        // A value the app's environment carries is another process's handles.
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-D", "RUNTIME=\(runtime.path)", "-D", "OUT=\(writable.path)", "-D", "PROBE=\(probe.path)", "-p", plainProfile, probe.path,
                             "--mkfifo=\(path(writable, "made"))"]
        let output = Pipe()
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = runtime
        process.environment = ["PATH": "/usr/bin:/bin", SandboxBroker.environmentName: "4,8"]
        try process.run()
        let report = Running(process: process, output: output).report()
        XCTAssertNil(report.environment[SandboxBroker.environmentName], report.text)
        XCTAssertEqual(report.outcome("mkfifo", "made"), "error 1000", report.text)
    }

    func testTheChildTellsTheAppItIsReadyThroughAFIFOAndWaitsForItToGo() throws {
        // As LAD's worker hands over what it wrote: the app makes the FIFO
        // while the child runs, the child opens it to read, the app's open
        // to write succeeds only then, and the child goes on once the app
        // has removed the FIFO.
        let fifo = writable.appendingPathComponent("inputs"), go = writable.appendingPathComponent("go")
        let running = try start(["--wait-file=\(Probe.windows(go))", "--fifo-hold=\(Probe.windows(fifo))|20000"], profile: ruledProfile)
        XCTAssertEqual(WSUDarwin.mkfifo(fifo.path, 0o600), 0)
        // Nobody has it open: the app's open fails as on a Mac.
        XCTAssertEqual(WSUDarwin.open(fifo.path, WSUDarwin.O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.ENXIO)
        try Data().write(to: go)
        var descriptor: Int32 = -1
        for _ in 0..<2000 {
            descriptor = WSUDarwin.open(fifo.path, WSUDarwin.O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            if descriptor >= 0 || WSUDarwin.errno != WSUDarwin.ENXIO { break }
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(WSUDarwin.errno)")
        XCTAssertEqual(WSUDarwin.close(descriptor), 0)
        // The child is still waiting: the FIFO is there.
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertTrue(running.process.isRunning)
        XCTAssertEqual(WSUDarwin.unlink(fifo.path), 0, "errno \(WSUDarwin.errno)")
        let report = running.report()
        XCTAssertEqual(report.outcome("fifo-hold", "inputs"), "ok", report.text)
        XCTAssertEqual(report.data("fifo-hold", "inputs"), "gone", report.text)
    }

    func testWhatTheAppWroteToAFIFOBeforeTheChildOpenedItReachesTheChild() throws {
        // As LAD gives a worker it started early its build: the FIFO is open
        // for reading and writing before the child starts, the line is
        // written whenever the app has it, and the child reads it when it is
        // ready to.
        let fifo = writable.appendingPathComponent("start"), go = writable.appendingPathComponent("go")
        XCTAssertEqual(WSUDarwin.mkfifo(fifo.path, 0o600), 0)
        let descriptor = WSUDarwin.open(fifo.path, WSUDarwin.O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(WSUDarwin.errno)")
        defer { WSUDarwin.close(descriptor) }
        let running = try start(["--wait-file=\(Probe.windows(go))", "--fifo-read=\(Probe.windows(fifo))"], profile: ruledProfile)
        let line = Array("{\"threads\": 2}\n".utf8)
        XCTAssertEqual(WSUDarwin.write(descriptor, line, line.count), line.count)
        try Data().write(to: go)
        let report = running.report()
        XCTAssertEqual(report.outcome("fifo-read", "start"), "ok", report.text)
        XCTAssertEqual(report.data("fifo-read", "start"), "{\"threads\": 2}", report.text)
    }

    func testNoFIFOIsMadeForALaunchThatHasEnded() throws {
        let go = writable.appendingPathComponent("go")
        let during = writable.appendingPathComponent("during"), after = writable.appendingPathComponent("after")
        let running = try start(["--wait-file=\(Probe.windows(go))"], profile: ruledProfile)
        let session = try XCTUnwrap(running.process.session)
        let broker = try XCTUnwrap(session.broker)
        let launch = session.launch.text
        // While the launch runs a request is served, and the FIFO names the launch.
        XCTAssertEqual(broker.serve("mkfifo 600 \(Probe.windows(during))"), 0)
        XCTAssertTrue(try XCTUnwrap(Probe.accessList(Probe.windows(during))).contains(launch))
        try Data().write(to: go)
        XCTAssertTrue(running.report().finished)
        // The launch is over, and its entries are gone. A request the
        // serving thread had still to answer is refused and makes nothing:
        // a FIFO made now would name a launch whose entries nothing takes
        // away any more.
        XCTAssertEqual(broker.serve("mkfifo 600 \(Probe.windows(after))"), WSUDarwin.EPERM)
        XCTAssertFalse(FileManager.default.fileExists(atPath: after.path))
        XCTAssertFalse(try XCTUnwrap(Probe.accessList(Probe.windows(during))).contains(launch))
        XCTAssertEqual(WSUDarwin.unlink(during.path), 0, "errno \(WSUDarwin.errno)")
    }

    // MARK: While a launch is prepared

    /// Fills the folder the child may write, so that letting a launch into
    /// it takes a while.
    private func fillWritable() throws {
        for folder in 0..<8 {
            let sub = writable.appendingPathComponent("filled-\(folder)")
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
            for file in 0..<60 { try Data("x".utf8).write(to: sub.appendingPathComponent("f\(file).txt")) }
        }
    }

    /// A private file as `makePrivateFile` makes it, for a thread of the
    /// test's own: whether it was made.
    private static func makeLease(_ path: String) -> Bool {
        let descriptor = WSUDarwin.open(path, WSUDarwin.O_RDWR | WSUDarwin.O_CREAT | WSUDarwin.O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        let bytes = Array("lease".utf8)
        let wrote = WSUDarwin.write(descriptor, bytes, bytes.count) == bytes.count
        return WSUDarwin.close(descriptor) == 0 && wrote
    }

    /// Another thread of the app makes leases, each in a folder of its own
    /// as LAD makes one for each request, all the while a launch is let into
    /// the folder they are in. Whenever one was made, the launch's child may
    /// read it and no more: by its list, and for every fourth by what the
    /// child could do to it.
    func testAKeptFileMadeWhileALaunchIsPreparedIsKeptFromItsChild() throws {
        try fillWritable()
        let out = writable.path
        for round in 0..<3 {
            let stop = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
            let made = Mutex<[Int]>([])
            Thread {
                var index = 0
                while index < 400, stop.wait(timeout: .now()) == .timedOut {
                    let folder = "\(out)/r\(round)-\(index)"
                    guard WSUDarwin.mkdirat(WSUDarwin.AT_FDCWD, folder, 0o700) == 0, SandboxRulesTests.makeLease(folder + "/.kept-lease") else { break }
                    made.withLock { $0.append(index) }
                    index += 1
                }
                done.signal()
            }.start()
            let go = writable.appendingPathComponent("go-\(round)")
            let names = (0..<400).map { path(writable, "r\(round)-\($0)\\.kept-lease") }
            let tried = stride(from: 0, to: names.count, by: 4)
            let running: Running
            do {
                running = try start(["--wait-file=\(Probe.windows(go))"] + tried.map { "--append=\(names[$0])" }, profile: ruledProfile)
            } catch {
                stop.signal()
                done.wait()
                throw error
            }
            stop.signal()
            done.wait()
            let launch = try XCTUnwrap(running.process.session?.launch.text)
            let leases = made.withLock { $0 }
            XCTAssertFalse(leases.isEmpty, "round \(round): no lease was made")
            // Each has a list of its own that names the launch once, for reading.
            let open = leases.filter { index in
                guard let list = Probe.accessList(names[index]) else { return true }
                return !(list.hasPrefix("D:P") && list.contains("(A;;0x1200a9;;;\(launch))") && list.components(separatedBy: launch).count == 2)
            }
            XCTAssertEqual(
                open, [], "round \(round): of \(leases.count) leases these are not kept from the launch; the first has \(open.first.flatMap { Probe.accessList(names[$0]) } ?? "no list")")
            try Data().write(to: go)
            let report = running.report()
            XCTAssertTrue(report.finished, report.text)
            let written = leases.filter { index in
                tried.contains(index)
                    && (report.outcome("append", names[index]) != "error 5" || (try? String(contentsOfFile: names[index], encoding: .utf8)) != "lease")
            }
            XCTAssertEqual(written, [], "round \(round): of \(leases.count) leases the child could write these\n\(report.text)")
        }
    }

    /// Other threads of the app go on using the folder a launch is let
    /// into: an atomic write's temporary file comes and goes, a request's
    /// folder is made, filled and removed. What has gone between being
    /// listed and being looked at is nothing to grant, and no reason to
    /// refuse the launch.
    func testWhatGoesWhileALaunchIsPreparedIsNothingToGrant() throws {
        try fillWritable()
        let out = writable!
        let stop = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        Thread {
            var round = 0
            while stop.wait(timeout: .now()) == .timedOut {
                round += 1
                let folder = out.appendingPathComponent("request-\(round)")
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                for part in 0..<4 { try? Data("x".utf8).write(to: folder.appendingPathComponent("part-\(part)"), options: .atomic) }
                try? Data("x".utf8).write(to: out.appendingPathComponent("state.json"), options: .atomic)
                try? FileManager.default.removeItem(at: folder)
            }
            done.signal()
        }.start()
        defer {
            stop.signal()
            done.wait()
        }
        for round in 0..<20 {
            let report: ProbeReport
            do {
                report = try sandboxed(["--write=\(path(writable, "ran-\(round).txt"))"], profile: ruledProfile)
            } catch {
                XCTFail("launch \(round) was refused: \(error.localizedDescription)")
                break
            }
            XCTAssertTrue(report.finished, report.text)
            XCTAssertEqual(report.outcome("write", "ran-\(round).txt"), "ok", report.text)
        }
    }

    /// A running launch's marker is found from every session of the user,
    /// and by nobody else. (That a second session finds it takes a second
    /// session to show.)
    func testALaunchsMarkerIsTheUsersInEverySessionAndNobodyElses() throws {
        let user = try XCTUnwrap(SecurityIdentifier.currentUser).text
        let go = writable.appendingPathComponent("go")
        let running = try start(["--wait-file=\(Probe.windows(go))"], profile: plainProfile)
        let random = try XCTUnwrap(running.process.session?.launch.subAuthorities.dropFirst(4))
        let name = Sandbox.livenessName(random)
        XCTAssertTrue(name.hasPrefix("Global\\"), name)
        let marker = name.withCString(encodedAs: UTF16.self) { OpenEventW(DWORD(READ_CONTROL), false, $0) }
        XCTAssertEqual(marker.flatMap(Probe.kernelObjectList), ["allow 1f0003 \(user)", "allow 1f0003 S-1-5-18"])
        if let marker { CloseHandle(marker) }
        XCTAssertFalse(Sandbox.launchIsOver(random))
        try Data().write(to: go)
        XCTAssertTrue(running.report().finished)
        XCTAssertTrue(Sandbox.launchIsOver(random))
    }

    // MARK: What Windows refuses every sandboxed child

    func testWindowsRefusesWhatTheOtherRulesDenyWhateverTheProfile() throws {
        try Data("0123456789".utf8).write(to: writable.appendingPathComponent("plain.txt"))
        let out = Probe.windows(writable)
        let own = ProcessInfo.processInfo.processIdentifier
        let numbers = try unsandboxed(["--file-number=\(path(outside, "secret.txt"))", "--file-number=\(path(writable, "plain.txt"))"])
        let secret = try XCTUnwrap(numbers.data("file-number", "secret.txt")), plain = try XCTUnwrap(numbers.data("file-number", "plain.txt"))
        let operations = [
            // (deny file-write-acl): the list of what it may write, and of what it made.
            "--write=\(path(writable, "mine.txt"))", "--access-list=\(path(writable, "mine.txt"))", "--access-list=\(path(writable, "plain.txt"))",
            "--access-list=\(out)",
            // (deny file-clone).
            "--clone=\(path(writable, "plain.txt"))|\(path(writable, "cloned.txt"))",
            // (deny syscall-unix (syscall-number 217 427)): a file by its number.
            "--open-by-number=\(out)|\(secret)", "--open-by-number=\(out)|\(plain)",
            // (deny process-info*) and kern.proc: the other processes.
            "--processes=\(own)", "--open-process=\(own)",
        ]
        // Under a profile with none of the rules: it is Windows that refuses.
        for profile in [plainProfile, ruledProfile] {
            let report = try sandboxed(operations, profile: profile)
            XCTAssertTrue(report.finished, report.text)
            for file in ["mine.txt", "plain.txt", "out"] {
                for operation in ["write-dac", "write-owner", "set-access-list"] {
                    XCTAssertEqual(report.outcome(operation, file), "error 5", "\(operation) of \(file)\n\(report.text)")
                }
                XCTAssertEqual(report.outcome("read-control", file), "ok", report.text)
            }
            XCTAssertEqual(report.outcome("clone", "cloned.txt"), "error 5", report.text)
            // A file its profile does not let it read is not opened by its
            // number, whatever is asked of it, and so not named.
            let byNumber = report.results.filter { $0.operation.hasPrefix("open-by-number") }
            XCTAssertEqual(byNumber.filter { $0.argument == secret }.map(\.outcome), ["error 5", "error 5", "error 5"], report.text)
            XCTAssertFalse(report.text.contains("secret.txt\n"), report.text)
            // One it may read is: the number is no secret, the file's list decides.
            XCTAssertEqual(byNumber.filter { $0.argument == plain }.map(\.outcome), ["error 5", "ok", "ok"], report.text)
            // The system tells it of itself and of nothing else that runs.
            let processes = try XCTUnwrap(report.data("processes", "\(own)"))
            XCTAssertTrue(processes.hasSuffix(" unseen "), processes)
            XCTAssertLessThanOrEqual(Int(processes.split(separator: " ").first ?? "") ?? 99, 2, processes)
            XCTAssertEqual(report.outcome("open-process", "\(own)"), "error 5", report.text)
            XCTAssertEqual(report.outcome("write-process", "\(own)"), "error 5", report.text)
        }

        // The control: with the user's rights each is done, or refused for
        // another reason (this volume clones no blocks).
        let control = try unsandboxed(operations)
        for operation in ["write-dac", "write-owner", "set-access-list"] {
            XCTAssertEqual(control.outcome(operation, "plain.txt"), "ok", control.text)
        }
        XCTAssertNotEqual(control.outcome("clone", "cloned.txt"), "error 5", control.text)
        let byNumber = control.results.filter { $0.operation.hasPrefix("open-by-number") && $0.argument == secret }
        XCTAssertEqual(byNumber.map(\.outcome), ["error 5", "ok", "ok"], control.text)
        XCTAssertTrue(byNumber.last?.data.hasSuffix("outside\\secret.txt") == true, control.text)
        let processes = try XCTUnwrap(control.data("processes", "\(own)"))
        XCTAssertTrue(processes.contains(" seen "), processes)
        XCTAssertEqual(control.outcome("open-process", "\(own)"), "ok", control.text)
    }

    func testAFilesSizeCanBeSetWithoutWritingIt() throws {
        // What the denial of F_PREALLOCATE is about, and what Windows does
        // not refuse: whoever may write a file may give it a size, and the
        // volume then holds the space (Docs/process-and-sandbox.md, "What it
        // does not match"). This says so for the machine it runs on.
        let report = try sandboxed(["--allocate=\(path(writable, "reserved.bin"))|16777216"], profile: ruledProfile)
        XCTAssertEqual(report.outcome("allocate", "reserved.bin"), "ok", report.text)
        XCTAssertEqual(report.data("allocate", "reserved.bin"), "16777216", report.text)
    }
}
