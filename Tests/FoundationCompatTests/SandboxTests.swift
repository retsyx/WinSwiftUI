@testable import FoundationCompat
import Synchronization
import WinSDK
import WSUDarwin
import XCTest

/// The sandbox, with the probe as the sandboxed program:
/// Docs/process-and-sandbox.md, "Enforcing it".
///
/// Every assertion about what the sandbox allows is on what the probe
/// reports it could do. Each denial has a control beside it: the same
/// operation, unsandboxed, succeeds, so the denial is the sandbox's doing.
///
/// Access control lists are changed only inside a folder the test makes, and
/// the AppContainer has a name of the test's own, for which nothing is made.
final class SandboxTests: XCTestCase {
    private var root: URL!
    private var runtime: URL!
    private var readable: URL!
    private var writable: URL!
    private var outside: URL!
    /// The probe, copied to where the sandbox may read it, named as a Mac
    /// app names a program: without `.exe`.
    private var probe: URL!
    private var identity = ""
    private var lock: TestLaunchNamesLock?

    private let profile = """
        (version 1)
        (deny default)
        (allow file-read-metadata)
        (allow file-read* (literal "/") (subpath (param "RUNTIME")) (subpath (param "IN")) (subpath (param "OUT")) (subpath "/usr/lib"))
        (allow file-write* (subpath (param "OUT")) (literal "/dev/null"))
        (allow process-exec (literal (param "PROBE")))
        (allow sysctl-read)
        """

    override func setUpWithError() throws {
        guard Sandbox.isAvailable else { throw XCTSkip("this Windows has no AppContainers") }
        lock = try TestLaunchNamesLock()
        let original = try Probe.location()
        identity = "WSU.Tests.\(UUID().uuidString.prefix(8))"
        Sandbox.identityName = identity
        // The AppContainers of the tests' launches, and those their launches
        // sweep away, are tests' own by their name: never a real app's.
        Sandbox.launchNamePrefix = "wsu.test."
        root = try Probe.makeFolder("Sandbox")
        Sandbox.setJournalFolder(root.appendingPathComponent("grants"))
        runtime = root.appendingPathComponent("runtime")
        readable = root.appendingPathComponent("in")
        writable = root.appendingPathComponent("out")
        outside = root.appendingPathComponent("outside")
        for folder in [runtime!, readable!, writable!, outside!, writable.appendingPathComponent("tmp")] {
            try FileManager.default._wsuCreateDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try FileManager.default.copyItem(at: original, to: runtime.appendingPathComponent("probe.exe"))
        probe = runtime.appendingPathComponent("probe")
        try Data("readable".utf8).write(to: readable.appendingPathComponent("in.txt"))
        try Data("secret".utf8).write(to: outside.appendingPathComponent("secret.txt"))
        // A file the app made privately inside the folder the worker may use.
        XCTAssertTrue(FileManager.default._wsuCreateFile(
            atPath: writable.appendingPathComponent("private.txt").path, contents: Data("private".utf8), attributes: [.posixPermissions: 0o600]))
    }

    override func tearDown() {
        Sandbox.setJournalFolder(nil)
        Sandbox.setNextLaunchRandom(nil)
        if let root { try? FileManager.default.removeItem(at: root) }
        Sandbox.usesPlainAppContainerForComparison = false
        // A launch removes its own AppContainer when it ends, and the sweep
        // removes those of launches a test abandoned or made up. Nothing of
        // a launch that is over is left registered.
        Sandbox.sweepAbandonedIdentities()
        let left = Sandbox.registeredLaunchNames().filter { name in
            Sandbox.launchRandom(ofName: name).map { Sandbox.launchIsOver($0[...]) } == true
        }
        XCTAssertEqual(left, [], "AppContainers of launches that are over are still registered")
        Sandbox.launchNamePrefix = "wsu.run."
        lock?.release()
        lock = nil
    }

    /// Six numbers for a launch, and the name of the AppContainer the launch
    /// with them has: for a test that must know a launch's names before it
    /// starts, or that makes up what a dead launch left.
    private func launchNumbers() -> (random: [UInt32], name: String) {
        var generator = SystemRandomNumberGenerator()
        let random = (0..<6).map { _ in UInt32.random(in: 0...UInt32.max, using: &generator) }
        return (random, Sandbox.launchName(random))
    }

    /// Whether an AppContainer of the name is registered for the user.
    private func isRegistered(_ name: String) -> Bool {
        Sandbox.registeredLaunchNames().contains { $0.lowercased() == name.lowercased() }
    }

    private func sandboxArguments(_ operations: [String], profile: String? = nil, command: String? = nil,
                                  output: URL? = nil) -> [String] {
        ["-D", "RUNTIME=\(runtime.path)", "-D", "IN=\(readable.path)", "-D", "OUT=\((output ?? writable).path)",
         "-D", "PROBE=\(probe.path)", "-p", profile ?? self.profile, command ?? probe.path] + operations
    }

    /// Runs the probe in the sandbox.
    private func sandboxed(_ operations: [String], profile: String? = nil) throws -> (report: ProbeReport, process: FoundationCompat.Process) {
        try Probe.run(URL(fileURLWithPath: "/usr/bin/sandbox-exec"), sandboxArguments(operations, profile: profile)) {
            $0.currentDirectoryURL = self.writable
            $0.environment = ["PATH": "/usr/bin:/bin", "HOME": self.writable.path, "TMPDIR": self.writable.appendingPathComponent("tmp").path]
        }
    }

    /// Runs the probe with the user's own rights: the control.
    private func unsandboxed(_ operations: [String]) throws -> ProbeReport {
        try Probe.run(probe, operations) { $0.currentDirectoryURL = self.writable }.report
    }

    private func path(_ folder: URL, _ name: String) -> String { Probe.windows(folder.appendingPathComponent(name)) }

    /// Makes a junction, which needs no privilege, at `link` to `target`.
    private func makeJunction(_ link: URL, to target: URL) throws {
        try Probe.makeJunction(link, to: target)
    }

    // MARK: Read and write only the listed directories

    func testFilesAreReachableOnlyWhereTheProfileSays() throws {
        let home = try XCTUnwrap(ProcessInfo.processInfo.environment["USERPROFILE"])
        let source = Probe.windows(URL(fileURLWithPath: #filePath))
        let operations = [
            "--read=\(path(readable, "in.txt"))", "--read=\(path(writable, "private.txt"))", "--read=\(path(outside, "secret.txt"))",
            "--list=\(Probe.windows(outside))", "--list=\(home)", "--read=\(source)",
            "--write=\(path(writable, "new.txt"))", "--write=\(path(writable, "tmp\\scratch.txt"))", "--write=\(path(readable, "new.txt"))",
            "--write=\(path(outside, "new.txt"))", "--write=\(path(runtime, "new.txt"))",
        ]
        let (report, process) = try sandboxed(operations)
        XCTAssertTrue(report.finished, report.text)
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(report.inAppContainer, true, "the child was not in an AppContainer")

        // Inside what the profile lists.
        XCTAssertEqual(report.outcome("read", "in\\in.txt"), "ok")
        XCTAssertEqual(report.data("read", "in\\in.txt"), "readable")
        XCTAssertEqual(report.outcome("read", "out\\private.txt"), "ok", "a private file inside the output folder")
        XCTAssertEqual(report.outcome("write", "out\\new.txt"), "ok")
        XCTAssertEqual(report.outcome("write", "out\\tmp\\scratch.txt"), "ok")
        XCTAssertEqual(try String(contentsOf: writable.appendingPathComponent("new.txt"), encoding: .utf8), "written by the probe")

        // Outside it.
        XCTAssertEqual(report.outcome("read", "outside\\secret.txt"), "error 5")
        XCTAssertEqual(report.outcome("list", "\\outside"), "error 5")
        XCTAssertEqual(report.outcome("list", home), "error 5", "the user's profile")
        XCTAssertEqual(report.outcome("read", source), "error 5", "a file in the user's documents")
        XCTAssertEqual(report.outcome("write", "in\\new.txt"), "error 5", "a directory it may only read")
        XCTAssertEqual(report.outcome("write", "outside\\new.txt"), "error 5")
        XCTAssertEqual(report.outcome("write", "runtime\\new.txt"), "error 5")
        XCTAssertFalse(FileManager.default.fileExists(atPath: readable.appendingPathComponent("new.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("new.txt").path))

        // The control: the same operations are possible without the sandbox.
        let control = try unsandboxed(operations)
        XCTAssertEqual(control.inAppContainer, false)
        for (operation, argument) in [("read", "outside\\secret.txt"), ("list", "\\outside"), ("list", home), ("read", source), ("write", "in\\new.txt"), ("write", "outside\\new.txt")] {
            XCTAssertEqual(control.outcome(operation, argument), "ok", "\(operation) \(argument) without the sandbox")
        }
    }

    // MARK: Links

    /// The links a program can make in the folder it may write, each named
    /// with `prefix`: junctions, symbolic links and hard links, to places
    /// outside the profile, places it may only read, and its own folder.
    private func linkOperations(_ prefix: String) -> [String] {
        func link(_ name: String) -> String { path(writable, prefix + name) }
        return [
            "--write=\(link("file.txt"))",
            "--junction=\(link("j-outside"))|\(Probe.windows(outside))",
            "--junction=\(link("j-readable"))|\(Probe.windows(readable))",
            "--junction=\(link("j-runtime"))|\(Probe.windows(runtime))",
            "--junction=\(link("j-own"))|\(path(writable, "tmp"))",
            "--junction-ex=\(link("x-outside"))|\(Probe.windows(outside))",
            "--junction-ex=\(link("x-own"))|\(path(writable, "tmp"))",
            "--symlink-raw=\(link("r-outside"))|\(Probe.windows(outside))",
            "--symlink-raw=\(link("r-own"))|\(path(writable, "tmp"))",
            "--symlink=\(link("s-outside.txt"))|\(path(outside, "secret.txt"))",
            "--symlink=\(link("s-own.txt"))|\(link("file.txt"))",
            "--symlink-dir=\(link("sd-outside"))|\(Probe.windows(outside))",
            "--symlink-dir=\(link("sd-own"))|\(path(writable, "tmp"))",
            "--hardlink=\(link("h-outside.txt"))|\(path(outside, "secret.txt"))",
            "--hardlink=\(link("h-readable.txt"))|\(path(readable, "in.txt"))",
            "--hardlink=\(link("h-runtime.exe"))|\(path(runtime, "probe.exe"))",
            "--hardlink=\(link("h-own.txt"))|\(link("file.txt"))",
        ]
    }

    func testASandboxedChildCanMakeNoLinkThatLeadsElsewhere() throws {
        let (report, process) = try sandboxed(linkOperations("s-"))
        XCTAssertTrue(report.finished, report.text)
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(report.outcome("write", "s-file.txt"), "ok")
        // No junction and no symbolic link, wherever it would lead, the
        // folder the child may write included: on a folder it has just made,
        // Windows refuses the call that sets the link.
        for name in ["s-j-outside", "s-j-readable", "s-j-runtime", "s-j-own"] {
            XCTAssertEqual(report.outcome("junction", name), "error 5", name)
            XCTAssertEqual(report.data("junction", name), "set", name)
        }
        for (operation, name) in [("junction-ex", "s-x-outside"), ("junction-ex", "s-x-own"), ("symlink-raw", "s-r-outside"), ("symlink-raw", "s-r-own")] {
            XCTAssertEqual(report.outcome(operation, name), "error 5", name)
            XCTAssertEqual(report.data(operation, name), "set", name)
        }
        for (operation, name) in [("symlink", "s-s-outside.txt"), ("symlink", "s-s-own.txt"), ("symlink-dir", "s-sd-outside"), ("symlink-dir", "s-sd-own")] {
            XCTAssertEqual(report.outcome(operation, name), "error 5", name)
        }
        // 35: the privilege to create symbolic links.
        XCTAssertFalse(report.privileges.contains(35), "\(report.privileges)")
        // A hard link is another name for a file, and leads nowhere. The
        // child can give one only to a file it may write.
        for name in ["s-h-outside.txt", "s-h-readable.txt", "s-h-runtime.exe"] {
            XCTAssertEqual(report.outcome("hardlink", name), "error 5", name)
        }
        XCTAssertEqual(report.outcome("hardlink", "s-h-own.txt"), "ok")
        // Nothing of what was refused is left.
        let left = try FileManager.default.contentsOfDirectory(atPath: writable.path).filter { $0.hasPrefix("s-") }.sorted()
        XCTAssertEqual(left, ["s-file.txt", "s-h-own.txt"])

        // The control: with the user's rights every junction and hard link
        // is made. A symbolic link is made where the account may make one
        // (the privilege, or Developer Mode), and is otherwise refused for
        // want of the privilege (1314), which is not how the sandbox refuses.
        let control = try unsandboxed(linkOperations("c-"))
        XCTAssertEqual(control.inAppContainer, false)
        for name in ["c-j-outside", "c-j-readable", "c-j-runtime", "c-j-own"] {
            XCTAssertEqual(control.outcome("junction", name), "ok", name)
        }
        for name in ["c-x-outside", "c-x-own"] {
            XCTAssertEqual(control.outcome("junction-ex", name), "ok", name)
        }
        for name in ["c-h-outside.txt", "c-h-readable.txt", "c-h-runtime.exe", "c-h-own.txt"] {
            XCTAssertEqual(control.outcome("hardlink", name), "ok", name)
        }
        for (operation, name) in [
            ("symlink-raw", "c-r-outside"), ("symlink-raw", "c-r-own"), ("symlink", "c-s-outside.txt"), ("symlink", "c-s-own.txt"),
            ("symlink-dir", "c-sd-outside"), ("symlink-dir", "c-sd-own"),
        ] {
            let outcome = control.outcome(operation, name) ?? "missing"
            XCTAssertTrue(outcome == "ok" || outcome == "error 1314", "\(operation) \(name): \(outcome)")
        }
    }

    func testAProfileThatDeniesSymbolicLinksRuns() throws {
        // LAD's rule. What it asks holds for every sandboxed child, so the
        // child of a profile that states it runs like any other.
        let (report, process) = try sandboxed(
            ["--write=\(path(writable, "ran.txt"))", "--junction=\(path(writable, "j"))|\(Probe.windows(outside))",
             "--symlink-dir=\(path(writable, "s"))|\(Probe.windows(outside))"],
            profile: profile + "\n(deny file-write-create (vnode-type SYMLINK))")
        XCTAssertTrue(report.finished, report.text)
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(report.outcome("write", "ran.txt"), "ok")
        XCTAssertEqual(report.outcome("junction", "out\\j"), "error 5")
        XCTAssertEqual(report.outcome("symlink-dir", "out\\s"), "error 5")
    }

    func testTheChildsTokenAloneMakesAJunctionOnlyToWhereTheChildMayWrite() throws {
        // Beneath the refusal a sandboxed process meets is Windows' rule for
        // a sandboxed token: a junction only to a folder the token's holder
        // may write. A thread of the test's own takes on a live child's
        // token to show it; the process is the test's, the rights the child's.
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = sandboxArguments(["--sleep=60000"])
        process.currentDirectoryURL = writable
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { process.terminate() }
        let child = try XCTUnwrap(OpenProcess(0x1000, false, DWORD(process.processIdentifier)))  // PROCESS_QUERY_LIMITED_INFORMATION
        defer { CloseHandle(child) }
        var token: HANDLE?
        XCTAssertTrue(OpenProcessToken(child, 0x0002, &token), "error \(GetLastError())")  // TOKEN_DUPLICATE
        let childToken = try XCTUnwrap(token)
        defer { CloseHandle(childToken) }
        var copy: HANDLE?
        // TOKEN_QUERY | TOKEN_IMPERSONATE.
        XCTAssertTrue(DuplicateTokenEx(childToken, 0x0008 | 0x0004, nil, SecurityImpersonation, TokenImpersonation, &copy), "error \(GetLastError())")
        let taken = try XCTUnwrap(copy)
        defer { CloseHandle(taken) }

        // Folders in the folder the child may write, each to become a junction.
        let attempts = [("t-own", writable.appendingPathComponent("tmp")), ("t-outside", outside!), ("t-readable", readable!), ("t-runtime", runtime!)]
        for (name, _) in attempts + [("t-control", outside!)] {
            try FileManager.default.createDirectory(at: writable.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        let paths = attempts.map { (path(writable, $0.0), Probe.windows($0.1)) }
        XCTAssertTrue(SetThreadToken(nil, taken), "error \(GetLastError())")
        let outcomes = paths.map { Probe.setJunction($0.0, to: $0.1) }
        XCTAssertTrue(RevertToSelf())

        XCTAssertTrue(outcomes.allSatisfy(\.opened), "\(outcomes)")
        XCTAssertEqual(outcomes.map(\.error), [0, 5, 5, 5], "its own folder, outside, a folder it may read, the runtime")
        // The control: as the test itself, outside is no obstacle.
        let control = Probe.setJunction(path(writable, "t-control"), to: Probe.windows(outside))
        XCTAssertTrue(control.opened)
        XCTAssertEqual(control.error, 0)
    }

    func testTheEnvironmentAndArgumentsReachTheSandboxedChild() throws {
        let (report, process) = try sandboxed(["one", "two words"])
        XCTAssertEqual(Array(report.arguments.dropFirst()), ["one", "two words"])
        XCTAssertEqual(report.arguments.first?.lowercased(), Probe.windows(runtime.appendingPathComponent("probe.exe")).lowercased())
        // What the app set arrives as it was set.
        XCTAssertEqual(report.environment["TMPDIR"], writable.appendingPathComponent("tmp").path)
        XCTAssertEqual(report.environment["PATH"]?.lowercased(), ProcessLaunch.systemDirectory(ProcessInfo.processInfo.environment).lowercased())
        // Windows gives a process in an AppContainer that container's folder
        // as LOCALAPPDATA, with TEMP and TMP inside it, whatever environment
        // it was created with. The AppContainer is the launch's own, and the
        // launcher has deleted that folder: the names point at nothing, and
        // the child cannot make them.
        let name = try XCTUnwrap(process.session?.containerName)
        XCTAssertNotNil(Sandbox.launchRandom(ofName: name), name)
        let container = "\\packages\\\(name.lowercased())\\ac"
        for (name, suffix) in [("LOCALAPPDATA", container), ("TEMP", container + "\\temp"), ("TMP", container + "\\temp")] {
            let value = try XCTUnwrap(report.environment[name], name)
            XCTAssertTrue(value.lowercased().hasSuffix(suffix), "\(name)=\(value)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: value), "\(value) exists")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(Sandbox.profileFolder(named: name)).path))
        // And when the launch has ended, its AppContainer is no longer registered.
        XCTAssertFalse(isRegistered(name), "\(name) outlived its launch")
        XCTAssertEqual(report.workingDirectory?.lowercased(), Probe.windows(writable).lowercased())
        XCTAssertNil(report.environment["WSU_VIRTUAL_EXECUTABLES"])
    }

    func testASandboxedChildIsNotGivenAMacPythonsSiteFolder() throws {
        // This process as one that a Mac's python3 started: the site folder
        // is in its own PYTHONPATH (Docs/process-and-sandbox.md, "A Mac's Python").
        let site = #"C:\Users\me\AppData\Local\WSU\wsu-mac-python-0123456789abcdef"#
        XCTAssertTrue(MacPython.isSiteFolderName("wsu-mac-python-0123456789abcdef") && MacPython.isSiteFolderName(MacPython.folderName))
        let name = Array("PYTHONPATH".utf16) + [0]
        let before = ProcessInfo.processInfo.environment["PYTHONPATH"]
        defer { _ = before.map { SetEnvironmentVariableW(name, Array($0.utf16) + [0]) } ?? SetEnvironmentVariableW(name, nil) }
        XCTAssertTrue(SetEnvironmentVariableW(name, Array("\(site);C:\\mine".utf16) + [0]))

        // The control: a child outside the sandbox inherits it as it is.
        XCTAssertEqual(try unsandboxed([]).environment["PYTHONPATH"], "\(site);C:\\mine")
        // A sandboxed child that inherits the environment is given the rest of it.
        let (inherited, _) = try Probe.run(URL(fileURLWithPath: "/usr/bin/sandbox-exec"), sandboxArguments([])) {
            $0.currentDirectoryURL = self.writable
        }
        XCTAssertEqual(inherited.inAppContainer, true)
        XCTAssertEqual(inherited.environment["PYTHONPATH"], "C:\\mine")
        // And so is one given an environment that names it; with nothing else in it, the variable goes.
        let (explicit, _) = try Probe.run(URL(fileURLWithPath: "/usr/bin/sandbox-exec"), sandboxArguments([])) {
            $0.currentDirectoryURL = self.writable
            $0.environment = ["PATH": "/usr/bin:/bin", "pythonpath": site + "\\"]
        }
        XCTAssertEqual(explicit.inAppContainer, true)
        XCTAssertNil(explicit.environment.first { $0.key.uppercased() == "PYTHONPATH" }, explicit.text)
    }

    // MARK: One launch and another

    /// A thread of a process, found by the process's identifier.
    private func thread(ofProcess process: DWORD) -> DWORD? {
        guard let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPTHREAD), 0), snapshot != INVALID_HANDLE_VALUE else { return nil }
        defer { CloseHandle(snapshot) }
        var entry = THREADENTRY32()
        entry.dwSize = DWORD(MemoryLayout<THREADENTRY32>.size)
        guard Thread32First(snapshot, &entry) else { return nil }
        repeat {
            if entry.th32OwnerProcessID == process { return entry.th32ThreadID }
        } while Thread32Next(snapshot, &entry)
        return nil
    }

    func testTwoLiveLaunchesOfOneAppCannotReachEachOther() throws {
        // The second launch of the app: a child that waits, with an output
        // folder of its own and a file in it.
        let other = root.appendingPathComponent("out-of-the-second")
        try FileManager.default._wsuCreateDirectory(at: other, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Data("the second's".utf8).write(to: other.appendingPathComponent("theirs.txt"))
        let second = FoundationCompat.Process()
        second.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        second.arguments = [
            "-D", "RUNTIME=\(runtime.path)", "-D", "IN=\(readable.path)", "-D", "OUT=\(other.path)", "-D", "PROBE=\(probe.path)",
            "-p", profile, probe.path, "--write=\(path(other, "made-by-the-second.txt"))", "--sleep=120000",
        ]
        second.currentDirectoryURL = other
        second.standardInput = FileHandle.nullDevice
        second.standardOutput = FileHandle.nullDevice
        second.standardError = FileHandle.nullDevice
        try second.run()
        defer {
            second.terminate()
            second.waitUntilExit()
        }
        // It is running, and can use its own folder.
        for _ in 0..<500 where !FileManager.default.fileExists(atPath: other.appendingPathComponent("made-by-the-second.txt").path) {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.appendingPathComponent("made-by-the-second.txt").path))
        XCTAssertTrue(second.isRunning)
        let process = DWORD(second.processIdentifier)
        let thread = try XCTUnwrap(self.thread(ofProcess: process), "the second launch's process has no thread to be found")
        let operations = [
            "--open-process=\(process)", "--open-thread=\(thread)", "--read=\(path(other, "theirs.txt"))",
            "--write=\(path(other, "made-by-the-first.txt"))", "--write=\(path(writable, "own.txt"))",
        ]

        // The control: with the user's rights, all of it can be done.
        let control = try unsandboxed(operations)
        for operation in ["open-process", "write-process", "open-thread", "read", "write"] {
            XCTAssertEqual(control.results.first { $0.operation == operation }?.outcome, "ok", "\(operation) without the sandbox: \(control.text)")
        }
        try FileManager.default.removeItem(at: other.appendingPathComponent("made-by-the-first.txt"))

        // The first launch, while the second lives: it can open neither the
        // second's process, for the least there is to ask or to write its
        // memory, nor a thread of it, nor a file in its output folder.
        let (report, first) = try sandboxed(operations)
        XCTAssertTrue(report.finished, report.text)
        XCTAssertTrue(second.isRunning, "the second launch ended before the first had tried")
        XCTAssertEqual(report.inAppContainer, true)
        XCTAssertEqual(report.outcome("open-process", "\(process)"), "error 5")
        XCTAssertEqual(report.outcome("write-process", "\(process)"), "error 5")
        XCTAssertEqual(report.outcome("open-thread", "\(thread)"), "error 5")
        XCTAssertEqual(report.outcome("read", "out-of-the-second\\theirs.txt"), "error 5")
        XCTAssertEqual(report.outcome("write", "out-of-the-second\\made-by-the-first.txt"), "error 5")
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.appendingPathComponent("made-by-the-first.txt").path))
        // Its own folder it can use.
        XCTAssertEqual(report.outcome("write", "out\\own.txt"), "ok")

        // They are launches of one app: both hold the app's capability,
        // which is what lets each read the runtime. Each has an AppContainer
        // and a launch capability of its own.
        let firstSession = try XCTUnwrap(first.session), secondSession = try XCTUnwrap(second.session)
        XCTAssertEqual(firstSession.shared.text, secondSession.shared.text)
        XCTAssertTrue(report.capabilities.contains(secondSession.shared.text), "\(report.capabilities)")
        XCTAssertNotEqual(firstSession.container.text, secondSession.container.text)
        XCTAssertNotEqual(firstSession.containerName, secondSession.containerName)
        XCTAssertNotEqual(firstSession.launch.text, secondSession.launch.text)
        XCTAssertFalse(report.capabilities.contains(secondSession.launch.text))
    }

    /// Everything in a Mac app's form, `/C:/...` (Docs/path-form.md), as an
    /// app whose `URL.path` is pinned writes it: the `-D` parameters, the
    /// profile's file, the command, its arguments, its environment and its
    /// working directory.
    func testPathsInAMacAppsFormReachTheSandboxAndTheChild() throws {
        func mac(_ url: URL) -> String { "/" + url.path }
        let profileFile = runtime.appendingPathComponent("script.sb")
        try profile.write(to: profileFile, atomically: true, encoding: .utf8)
        let arguments = [
            "-D", "RUNTIME=\(mac(runtime))", "-D", "IN=\(mac(readable))", "-D", "OUT=\(mac(writable))", "-D", "PROBE=\(mac(probe))",
            "-f", mac(profileFile), mac(probe),
            "--read=\(path(readable, "in.txt"))", "--write=\(path(writable, "new.txt"))", "--read=\(path(outside, "secret.txt"))",
            mac(writable.appendingPathComponent("new.txt")), "/C:",
        ]
        let (report, process) = try Probe.run(URL(fileURLWithPath: "/usr/bin/sandbox-exec"), arguments) {
            $0.currentDirectoryPath = mac(self.writable)
            $0.environment = ["PATH": "/usr/bin:/bin", "HOME": mac(self.writable), "TMPDIR": mac(self.writable.appendingPathComponent("tmp"))]
        }
        XCTAssertTrue(report.finished, report.text)
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(report.inAppContainer, true, "the child was not in an AppContainer")
        // The profile's locations, given in the Mac form, are what the sandbox allows.
        XCTAssertEqual(report.outcome("read", "in\\in.txt"), "ok")
        XCTAssertEqual(report.outcome("write", "out\\new.txt"), "ok")
        XCTAssertEqual(report.outcome("read", "outside\\secret.txt"), "error 5")
        // The child, a Windows program, got Windows paths.
        XCTAssertEqual(Array(report.arguments.suffix(2)), [writable.appendingPathComponent("new.txt").path, "C:/"])
        XCTAssertEqual(report.environment["TMPDIR"], writable.appendingPathComponent("tmp").path)
        XCTAssertEqual(report.environment["HOME"], writable.path)
        XCTAssertEqual(report.workingDirectory?.lowercased(), Probe.windows(writable).lowercased())
    }

    // MARK: A less-privileged AppContainer

    func testEntriesForAllApplicationPackagesDoNotLetTheChildIn() throws {
        // A folder of the user's that lets every packaged application do
        // anything, as the temporary folder of the machine this was written
        // on does. The profile does not name it.
        let open = root.appendingPathComponent("open-to-packages")
        try FileManager.default._wsuCreateDirectory(at: open, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let handle = try XCTUnwrap(AccessList.open(Probe.windows(open)))
        XCTAssertEqual(AccessList.edit(
            handle, removing: { _ in false }, adding: (SecurityIdentifier.allApplicationPackages, 0x001F_01FF, AccessList.subtree)), 0)
        CloseHandle(handle)
        try Data("not the worker's".utf8).write(to: open.appendingPathComponent("file.txt"))
        let temporary = Probe.windows(FileManager.default.temporaryDirectory)
        let operations = ["--read=\(path(open, "file.txt"))", "--write=\(path(open, "new.txt"))", "--list=\(Probe.windows(open))", "--list=\(temporary)"]

        let (report, _) = try sandboxed(operations)
        XCTAssertEqual(report.inAppContainer, true)
        XCTAssertEqual(report.outcome("read", "open-to-packages\\file.txt"), "error 5")
        XCTAssertEqual(report.outcome("write", "open-to-packages\\new.txt"), "error 5")
        XCTAssertEqual(report.outcome("list", "\\open-to-packages"), "error 5")
        XCTAssertEqual(report.outcome("list", temporary), "error 5", "the user's temporary folder")
        XCTAssertFalse(FileManager.default.fileExists(atPath: open.appendingPathComponent("new.txt").path))

        // The comparison: a plain AppContainer, which the launcher never
        // chooses, is let in by exactly those entries.
        Sandbox.usesPlainAppContainerForComparison = true
        defer { Sandbox.usesPlainAppContainerForComparison = false }
        let (plain, _) = try sandboxed(operations)
        XCTAssertEqual(plain.inAppContainer, true)
        XCTAssertEqual(plain.outcome("read", "open-to-packages\\file.txt"), "ok")
        XCTAssertEqual(plain.outcome("write", "open-to-packages\\new.txt"), "ok")
        XCTAssertEqual(plain.outcome("list", "\\open-to-packages"), "ok")
    }

    // MARK: Nothing persists outside the output folder

    func testNothingTheChildLeavesIsThereForTheNextLaunch() throws {
        let name = "left-\(UUID().uuidString.prefix(8)).txt"
        // The first launch's AppContainer, whose name the test must know
        // before the launch starts, to aim the child at its folders and key.
        let (random, container) = launchNumbers()
        let profile = try XCTUnwrap(Sandbox.profileFolder(named: container))
        let folders = ["%LOCALAPPDATA%", "%TEMP%", "%TMP%", Probe.windows(profile), path(profile, "AC"), path(profile, "AC\\Temp")]
        // The container's own registry key, where a profile has one, and a key of the user's.
        let keys = [
            "Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\CurrentVersion\\AppContainer\\Storage\\\(container)\\\(name)",
            "Software\\WSUProbe-\(name)",
        ]
        Sandbox.setNextLaunchRandom(random)
        let (first, firstProcess) = try sandboxed(
            folders.map { "--write=\($0)\\\(name)" } + keys.map { "--reg-write=\($0)" } + ["--write=\(path(writable, "tmp\\kept.txt"))"])
        XCTAssertEqual(firstProcess.session?.containerName, container)
        XCTAssertTrue(first.environment["LOCALAPPDATA"]?.lowercased().hasSuffix("\\packages\\\(container)\\ac") == true, first.environment["LOCALAPPDATA"] ?? "")
        // The second has an AppContainer of its own; it looks where the first
        // tried to leave things, and in its own folders.
        let (second, secondProcess) = try sandboxed(folders.map { "--read=\($0)\\\(name)" } + keys.map { "--reg-read=\($0)" })
        XCTAssertNotEqual(secondProcess.session?.containerName, container)
        XCTAssertTrue(first.finished && second.finished)
        // Neither launch's AppContainer outlived it.
        XCTAssertFalse(isRegistered(container), "the first launch's AppContainer is still registered")
        XCTAssertFalse(isRegistered(try XCTUnwrap(secondProcess.session?.containerName)), "the second launch's AppContainer is still registered")
        // The second launch finds nothing the first tried to leave.
        XCTAssertEqual(second.results.count, folders.count + keys.count)
        for result in second.results {
            XCTAssertTrue(result.outcome.hasPrefix("error"), "\(result.operation) \(result.argument) found what an earlier launch left: \(result.outcome)")
        }
        // Because the first had nowhere to leave it: no folder of its own, and no registry key.
        for result in first.results where !result.argument.lowercased().hasSuffix("tmp\\kept.txt") {
            XCTAssertTrue(result.outcome.hasPrefix("error"), "\(result.operation) \(result.argument): \(result.outcome)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: profile.path), "the launch made the AppContainer folders of its own")
        // Nor its registry storage: the launcher removed it, and the child, which
        // may read the registry, could not make it again.
        var storage: HKEY?
        XCTAssertEqual(Sandbox.registryStorageParent.withCString(encodedAs: UTF16.self) {
            RegOpenKeyExW(Sandbox.currentUserKey, $0, 0, 0x0002_0019, &storage)
        }, ERROR_SUCCESS)
        if let storage {
            XCTAssertFalse(Sandbox.registryKeyExists(in: storage, named: Sandbox.registryStorageName(named: container)), "the AppContainer's registry storage")
            RegCloseKey(storage)
        }
        for key in keys {
            var opened: HKEY?
            // HKEY_CURRENT_USER and KEY_READ, which do not import as constants.
            let currentUser = HKEY(bitPattern: UInt(bitPattern: Int(Int32(bitPattern: 0x8000_0001))))
            XCTAssertNotEqual(key.withCString(encodedAs: UTF16.self) { RegOpenKeyExW(currentUser, $0, 0, 0x0002_0019, &opened) }, ERROR_SUCCESS, key)
            if let opened { RegCloseKey(opened) }
        }
        // A worker that honours TMPDIR has its temporary folder, in the output folder.
        XCTAssertEqual(first.outcome("write", "out\\tmp\\kept.txt"), "ok")
    }

    /// The current user's security identifier, as text.
    private func currentUserText() throws -> String {
        var token: HANDLE?
        XCTAssertTrue(OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token))
        defer { CloseHandle(token) }
        var size: DWORD = 0
        GetTokenInformation(token, TokenUser, nil, 0, &size)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { buffer.deallocate() }
        XCTAssertTrue(GetTokenInformation(token, TokenUser, buffer, size, &size))
        var text: UnsafeMutablePointer<UInt16>?
        XCTAssertTrue(ConvertSidToStringSidW(buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid, &text))
        defer { LocalFree(text) }
        return String(decodingCString: try XCTUnwrap(text), as: UTF16.self)
    }

    /// A string value of a key below the current user's, or nil.
    private func registryText(_ key: String, _ name: String) -> String? {
        var buffer = [UInt16](repeating: 0, count: 256)
        var size = DWORD(buffer.count * 2)
        let status = key.withCString(encodedAs: UTF16.self) { path in
            name.withCString(encodedAs: UTF16.self) { RegGetValueW(Sandbox.currentUserKey, path, $0, 0x0000_0002, nil, &buffer, &size) }  // RRF_RT_REG_SZ
        }
        guard status == ERROR_SUCCESS else { return nil }
        return String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF16.self)
    }

    func testTheRegistryStorageIsRemovedWithoutFollowingALinkInIt() throws {
        // A key of the test's own, in the same hive as the storage, with a value.
        let targetName = "WSUTests-\(UUID().uuidString.prefix(8))"
        let target = "Software\\Classes\\" + targetName
        var made: HKEY?
        XCTAssertEqual(target.withCString(encodedAs: UTF16.self) {
            RegCreateKeyExW(Sandbox.currentUserKey, $0, 0, nil, 0, 0x0002_0006, nil, &made, nil)  // KEY_WRITE
        }, ERROR_SUCCESS)
        defer { _ = target.withCString(encodedAs: UTF16.self) { RegDeleteKeyW(Sandbox.currentUserKey, $0) } }
        let value = Array("the user's".utf16) + [0]
        XCTAssertEqual("kept".withCString(encodedAs: UTF16.self) { name in
            value.withUnsafeBytes { RegSetValueExW(made, name, 0, DWORD(REG_SZ), $0.bindMemory(to: UInt8.self).baseAddress, DWORD($0.count)) }
        }, ERROR_SUCCESS)
        RegCloseKey(made)

        // The AppContainer of a launch that is over: registered, under a
        // launch's name, with no marker held. Its storage, as Windows makes
        // it with the profile, and in it a registry link to that key, as a
        // sandboxed process might leave one.
        let name = launchNumbers().name
        _ = try Sandbox.identity(named: name)
        defer { Sandbox.removeProfile(named: name) }
        XCTAssertTrue(isRegistered(name))
        let storage = Sandbox.registryStorageParent + "\\" + Sandbox.registryStorageName(named: name)
        var storageKey: HKEY?
        XCTAssertEqual(storage.withCString(encodedAs: UTF16.self) {
            RegCreateKeyExW(Sandbox.currentUserKey, $0, 0, nil, 0, 0x0002_0006 | 0x0000_0020, nil, &storageKey, nil)  // KEY_WRITE | KEY_CREATE_LINK
        }, ERROR_SUCCESS)
        var link: HKEY?
        let created = "link".withCString(encodedAs: UTF16.self) {
            // REG_OPTION_CREATE_LINK | REG_OPTION_VOLATILE; KEY_SET_VALUE | KEY_CREATE_LINK.
            RegCreateKeyExW(storageKey, $0, 0, nil, 0x0000_0003, 0x0000_0002 | 0x0000_0020, nil, &link, nil)
        }
        RegCloseKey(storageKey)
        guard created == ERROR_SUCCESS, let link else { throw XCTSkip("this account cannot create a registry link: error \(created)") }
        let user = try currentUserText()
        let destination = Array("\\REGISTRY\\USER\\\(user)_Classes\\\(targetName)".utf16)
        let set = "SymbolicLinkValue".withCString(encodedAs: UTF16.self) { name in
            destination.withUnsafeBytes { RegSetValueExW(link, name, 0, 6, $0.bindMemory(to: UInt8.self).baseAddress, DWORD($0.count)) }  // REG_LINK, no terminating zero
        }
        RegCloseKey(link)
        guard set == ERROR_SUCCESS else { throw XCTSkip("this account cannot point a registry link: error \(set)") }
        XCTAssertEqual(registryText(storage + "\\link", "kept"), "the user's", "the link does not lead to the test's key")

        func storageExists() -> Bool {
            var parent: HKEY?
            XCTAssertEqual(Sandbox.registryStorageParent.withCString(encodedAs: UTF16.self) {
                RegOpenKeyExW(Sandbox.currentUserKey, $0, 0, 0x0002_0019, &parent)
            }, ERROR_SUCCESS)
            defer { if let parent { RegCloseKey(parent) } }
            return parent.map { Sandbox.registryKeyExists(in: $0, named: Sandbox.registryStorageName(named: name)) } ?? true
        }
        XCTAssertTrue(storageExists(), storage)

        // What the next launch, of anything, does with the AppContainer of a
        // launch that is over: it removes it, storage and registration.
        let (report, process) = try sandboxed([])
        XCTAssertTrue(report.finished)
        // The storage is gone, the link with it; the key it led to is untouched.
        XCTAssertFalse(storageExists(), storage)
        XCTAssertEqual(registryText(target, "kept"), "the user's")
        XCTAssertFalse(isRegistered(name), "the dead launch's AppContainer is still registered")
        // And the launch that removed it left no storage of its own behind.
        let own = try XCTUnwrap(process.session?.containerName)
        var parent: HKEY?
        XCTAssertEqual(Sandbox.registryStorageParent.withCString(encodedAs: UTF16.self) {
            RegOpenKeyExW(Sandbox.currentUserKey, $0, 0, 0x0002_0019, &parent)
        }, ERROR_SUCCESS)
        if let parent {
            XCTAssertFalse(Sandbox.registryKeyExists(in: parent, named: Sandbox.registryStorageName(named: own)), own)
            RegCloseKey(parent)
        }
    }

    func testANameThatIsNotOneKeyIsNeverRemoved() {
        // An empty name would be the storage of every AppContainer, and one
        // with a backslash another AppContainer's key: both are refused
        // before anything is opened.
        for name in ["", "WSU.app\\other"] {
            XCTAssertThrowsError(try Sandbox.removeRegistryStorage(named: name), "\"\(name)\"")
        }
    }

    func testTheProfilesFoldersAreRemovedWithoutFollowingALinkInThem() throws {
        // What a sandboxed process could once leave in its AppContainer's
        // folders: a junction to a folder of the user's, here one of the test's.
        let kept = root.appendingPathComponent("kept")
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: false)
        try Data("the user's".utf8).write(to: kept.appendingPathComponent("file.txt"))
        // In the folders of the AppContainer of a launch that is over:
        // registered, under a launch's name, with no marker held.
        let name = launchNumbers().name
        let profile = try XCTUnwrap(Sandbox.profileFolder(named: name))
        _ = try Sandbox.identity(named: name)
        defer { Sandbox.removeProfile(named: name) }
        try FileManager.default.createDirectory(at: profile.appendingPathComponent("AC/Temp"), withIntermediateDirectories: true)
        try Data("left".utf8).write(to: profile.appendingPathComponent("AC/Temp/left.txt"))
        try makeJunction(profile.appendingPathComponent("AC/link"), to: kept)
        XCTAssertTrue(FileManager.default.fileExists(atPath: profile.appendingPathComponent("AC/link/file.txt").path))

        // The next launch, of anything, removes that AppContainer.
        let (report, _) = try sandboxed([])
        XCTAssertTrue(report.finished)
        // The folders are gone, the junction with them; what it pointed at is untouched.
        XCTAssertFalse(Sandbox.exists(Probe.windows(profile)), "\(profile.path) is still there")
        XCTAssertEqual(try String(contentsOf: kept.appendingPathComponent("file.txt"), encoding: .utf8), "the user's")
        XCTAssertFalse(isRegistered(name), "the dead launch's AppContainer is still registered")
    }

    func testOnlyANameOfOneFolderAndOneKeyIsAnAppContainers() {
        // The folders and the storage of an AppContainer are one folder and
        // one key below those of every AppContainer. A text that would name
        // anything else there is never registered and never removed.
        for name in ["", ".", "..", "a\\b", "a/b", "WSU.app.", "WSU.app ", "..\\..\\Temp", "caf\u{E9}", String(repeating: "a", count: 65)] {
            XCTAssertFalse(Sandbox.isProfileName(name), "\"\(name)\"")
            XCTAssertNil(Sandbox.profileFolder(named: name), "\"\(name)\"")
            XCTAssertThrowsError(try Sandbox.removeProfileFolders(named: name), "\"\(name)\"")
            XCTAssertThrowsError(try Sandbox.removeRegistryStorage(named: name), "\"\(name)\"")
            XCTAssertThrowsError(try Sandbox.identity(named: name), "\"\(name)\"")
            XCTAssertFalse(Sandbox.removeProfile(named: name), "\"\(name)\"")
        }
        let name = launchNumbers().name
        XCTAssertTrue(Sandbox.isProfileName(name) && name.count <= 64, name)
        XCTAssertEqual(Sandbox.launchRandom(ofName: name).map(Sandbox.launchName), name)
        XCTAssertEqual(Sandbox.launchRandom(ofName: name.uppercased()).map(Sandbox.launchName), name, "Windows keeps the name in lower case")
        let prefix = Sandbox.launchNamePrefix
        for other in ["WSU.Tests.12345678", prefix, prefix + "1-2-3-4-5", prefix + "1-2-3-4-5-6-7", prefix + "1-2-3-4-5-123456789",
                      prefix + "1-2-3-4-5-+6", prefix + "01-2-3-4-5-6"] {
            XCTAssertNil(Sandbox.launchRandom(ofName: other), other)
        }
        XCTAssertNotNil(Sandbox.launchRandom(ofName: prefix + "1-2-3-4-5-6"))
        // While tests run, a launch's name is a test's, and a real app's is
        // not one the tests' launches would sweep away.
        XCTAssertEqual(prefix, "wsu.test.")
        XCTAssertNil(Sandbox.launchRandom(ofName: "wsu.run.1-2-3-4-5-6"))
    }

    // MARK: No network

    /// A listener of the test's own, on the loopback address and nowhere else.
    private func makeLoopbackListener() throws -> (socket: SOCKET, port: String) {
        var data = WSADATA()
        XCTAssertEqual(WSAStartup(0x0202, &data), 0)
        let listener = WinSDK.socket(WinSDK.AF_INET, WinSDK.SOCK_STREAM, WinSDK.IPPROTO_TCP.rawValue)
        XCTAssertNotEqual(listener, INVALID_SOCKET)
        var address = WinSDK.sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(WinSDK.AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        var length = Int32(MemoryLayout<WinSDK.sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) { pointer -> Bool in
                WinSDK.bind(listener, pointer, length) == 0 && WinSDK.listen(listener, 8) == 0 && WinSDK.getsockname(listener, pointer, &length) == 0
            }
        }
        guard bound else {
            closesocket(listener)
            throw ProbeMissing(description: "no listener on the loopback address: \(WSAGetLastError())")
        }
        return (listener, String(UInt16(bigEndian: address.sin_port)))
    }

    func testTheSandboxedChildHasNoNetwork() throws {
        let (listener, port) = try makeLoopbackListener()
        defer { closesocket(listener) }

        XCTAssertEqual(try unsandboxed(["--connect=\(port)"]).outcome("connect", port), "ok", "the control could not connect")
        let (report, _) = try sandboxed(["--connect=\(port)"])
        XCTAssertEqual(report.inAppContainer, true)
        let outcome = try XCTUnwrap(report.outcome("connect", port))
        XCTAssertTrue(outcome.hasPrefix("error"), "the sandboxed child connected: \(outcome)")

        // And why: its token has no network capability. It has three: the
        // one made for this launch, the app's, and registryRead.
        XCTAssertEqual(report.capabilities.count, 3, "\(report.capabilities)")
        XCTAssertTrue(report.capabilities.contains(SecurityIdentifier.registryRead.text), "\(report.capabilities)")
        XCTAssertTrue(report.capabilities.contains(try Sandbox.sharedCapability(forApp: identity).text), "\(report.capabilities)")
        XCTAssertTrue(report.capabilities.allSatisfy { $0.hasPrefix("S-1-15-3-1024-") }, "\(report.capabilities)")
    }

    func testTheAppsCapabilityIsDerivedFromItsNameAndIsTheSameAtEveryLaunch() throws {
        let capability = try Sandbox.sharedCapability(forApp: identity)
        // A capability Windows derives from a name: S-1-15-3-1024 and eight numbers.
        XCTAssertEqual(capability.authority, 15)
        XCTAssertEqual(Array(capability.subAuthorities.prefix(2)), [3, 1024])
        XCTAssertEqual(capability.subAuthorities.count, 10)
        XCTAssertEqual(Sandbox.sharedCapabilityName(forApp: identity), identity + ".read")
        // The same whenever it is asked for, and another app's is another.
        XCTAssertEqual(try Sandbox.sharedCapability(forApp: identity).text, capability.text)
        XCTAssertNotEqual(try Sandbox.sharedCapability(forApp: identity + "x").text, capability.text)
        // It is not one of the launcher's other identifiers.
        XCTAssertNotEqual(capability.text, SecurityIdentifier.registryRead.text)
        let (first, firstProcess) = try sandboxed([])
        let (second, secondProcess) = try sandboxed([])
        for (report, process) in [(first, firstProcess), (second, secondProcess)] {
            XCTAssertTrue(report.capabilities.contains(capability.text), "\(report.capabilities)")
            XCTAssertEqual(process.session?.shared.text, capability.text)
        }
        XCTAssertNotEqual(firstProcess.session?.container.text, secondProcess.session?.container.text, "each launch has an AppContainer of its own")
    }

    private typealias DeriveCapability = @convention(c) (
        UnsafePointer<UInt16>?, UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutableRawPointer?>?>?, UnsafeMutablePointer<DWORD>?,
        UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutableRawPointer?>?>?, UnsafeMutablePointer<DWORD>?
    ) -> WindowsBool

    func testTheRegistryReadCapabilityIsTheOneWindowsDerives() throws {
        let module = try XCTUnwrap("kernelbase.dll".withCString(encodedAs: UTF16.self) { LoadLibraryW($0) })
        guard let address = GetProcAddress(module, "DeriveCapabilitySidsFromName") else {
            throw XCTSkip("this Windows cannot derive a capability from its name")
        }
        let derive = unsafeBitCast(address, to: DeriveCapability.self)
        var groups: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
        var groupCount: DWORD = 0
        var identifiers: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
        var count: DWORD = 0
        XCTAssertTrue("registryRead".withCString(encodedAs: UTF16.self) { derive($0, &groups, &groupCount, &identifiers, &count) }.boolValue)
        defer {
            for index in 0..<Int(groupCount) { LocalFree(groups?[index]) }
            for index in 0..<Int(count) { LocalFree(identifiers?[index]) }
            LocalFree(groups)
            LocalFree(identifiers)
        }
        let first = try XCTUnwrap(count > 0 ? identifiers?[0] : nil)
        XCTAssertEqual(SecurityIdentifier(copying: first)?.text, SecurityIdentifier.registryRead.text)
    }

    func testAProfileThatAllowsTheNetworkGetsItsCapabilities() throws {
        let (report, _) = try sandboxed([], profile: profile + "\n(allow network-outbound)")
        XCTAssertEqual(report.inAppContainer, true)
        for capability in ["S-1-15-3-1", "S-1-15-3-2", "S-1-15-3-3"] {
            XCTAssertTrue(report.capabilities.contains(capability), "\(capability) is missing from \(report.capabilities)")
        }
    }

    // MARK: No child processes

    func testTheSandboxedChildCannotStartAProcess() throws {
        let command = "\"\(Probe.windows(runtime.appendingPathComponent("probe.exe")))\" --exit=4"
        let control = try unsandboxed(["--spawn=\(command)"])
        XCTAssertEqual(control.outcome("spawn", "--exit=4"), "ok", "the control could not start a process")
        XCTAssertEqual(control.data("spawn", "--exit=4"), "4")

        let (report, _) = try sandboxed(["--spawn=\(command)"])
        XCTAssertEqual(report.inAppContainer, true)
        let outcome = try XCTUnwrap(report.outcome("spawn", "--exit=4"))
        XCTAssertTrue(outcome.hasPrefix("error"), "the sandboxed child started a process: \(outcome)")
    }

    // MARK: The job: dies with the app, no desktop or clipboard

    func testTheChildIsInAJobThatDiesWithTheAppAndRestrictsTheInterface() throws {
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = sandboxArguments(["--sleep=60000"])
        process.currentDirectoryURL = writable
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { process.terminate() }
        let job = try XCTUnwrap(process.session?.job)

        var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
        XCTAssertTrue(QueryInformationJobObject(
            job, JobObjectExtendedLimitInformation, &limits, DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size), nil))
        XCTAssertNotEqual(limits.BasicLimitInformation.LimitFlags & 0x2000, 0, "JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE")
        XCTAssertNotEqual(limits.BasicLimitInformation.LimitFlags & 0x0008, 0, "JOB_OBJECT_LIMIT_ACTIVE_PROCESS")
        XCTAssertEqual(limits.BasicLimitInformation.ActiveProcessLimit, 1)
        var interface = JOBOBJECT_BASIC_UI_RESTRICTIONS()
        XCTAssertTrue(QueryInformationJobObject(
            job, JobObjectBasicUIRestrictions, &interface, DWORD(MemoryLayout<JOBOBJECT_BASIC_UI_RESTRICTIONS>.size), nil))
        XCTAssertEqual(interface.UIRestrictionsClass, 0xFF, "every user-interface restriction, the clipboard and the desktop among them")

        // The child itself is in that job.
        let child = try XCTUnwrap(OpenProcess(0x1000, false, DWORD(process.processIdentifier)))  // PROCESS_QUERY_LIMITED_INFORMATION
        defer { CloseHandle(child) }
        var inJob: WindowsBool = false
        XCTAssertTrue(IsProcessInJob(child, job, &inJob))
        XCTAssertTrue(inJob.boolValue)

        // Ending it ends the job.
        XCTAssertTrue(process.isRunning)
        process.terminate()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .uncaughtSignal)
        XCTAssertEqual(process.terminationStatus, 15)
    }

    // MARK: Grants

    func testGrantsOnTheOutputFolderLastOnlyAsLongAsTheLaunch() throws {
        let items = [Probe.windows(writable), path(writable, "private.txt"), path(writable, "tmp")]
        let before = items.map(Probe.accessList)
        XCTAssertFalse(before.contains(nil))

        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = sandboxArguments(["--write=\(path(writable, "made-by-the-child.txt"))", "--sleep=60000"])
        process.currentDirectoryURL = writable
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()

        // While it runs, each item names this launch's capability, and only for the launch.
        let launch = try XCTUnwrap(process.session?.launch.text)
        for item in items {
            XCTAssertTrue(Probe.accessList(item)?.contains(launch) == true, "\(item) does not name the launch while it runs")
        }
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: path(writable, "made-by-the-child.txt")) {
            Thread.sleep(forTimeInterval: 0.02)
        }
        process.terminate()
        process.waitUntilExit()

        // When it has ended, the lists are as they were.
        XCTAssertEqual(items.map(Probe.accessList), before)
        // What the child made keeps nothing of the grant either.
        let made = try XCTUnwrap(Probe.accessList(path(writable, "made-by-the-child.txt")))
        XCTAssertFalse(made.contains("S-1-15-3-"), made)
        XCTAssertFalse(made.contains("S-1-15-2-"), made)
        // The folder it could only read was granted to the app's capability,
        // for reading, and that grant stays: it is the runtime. Nothing was
        // granted to the launch's AppContainer, which has gone.
        let shared = try Sandbox.sharedCapability(forApp: identity).text
        let runtimeList = try XCTUnwrap(Probe.accessList(Probe.windows(runtime)))
        // In two entries: one for what is below, and the folder's own, which
        // is written when all below has the first and says the tree is granted.
        XCTAssertTrue(runtimeList.contains("(A;OICIIO;0x1200a9;;;\(shared))") && runtimeList.contains("(A;;0x1200a9;;;\(shared))"), runtimeList)
        let probeList = try XCTUnwrap(Probe.accessList(path(runtime, "probe.exe")))
        XCTAssertTrue(probeList.contains("(A;ID;0x1200a9;;;\(shared))"), probeList)
        XCTAssertFalse(runtimeList.contains("S-1-15-2-"), "an AppContainer is named in the runtime's list: \(runtimeList)")
        XCTAssertFalse(runtimeList.contains(launch), runtimeList)
        XCTAssertFalse(isRegistered(try XCTUnwrap(process.session?.containerName)), "the launch's AppContainer outlived it")
        // The folder it was not given names nothing of the sandbox's: no
        // AppContainer, and neither the launch's capability nor the app's.
        let outsideList = try XCTUnwrap(Probe.accessList(Probe.windows(outside)))
        for named in ["S-1-15-2-", launch, shared] { XCTAssertFalse(outsideList.contains(named), outsideList) }
    }

    func testAGrantLeftByAKilledLaunchAllowsNothingAndIsSweptByTheNext() throws {
        let before = try XCTUnwrap(Probe.accessList(Probe.windows(writable)))
        // What a launch leaves when the app is killed before it can clean
        // up: an entry for a capability made for that launch, whose marker
        // nobody holds any more.
        let dead = SecurityIdentifier(authority: 15, subAuthorities: [3, 1024, 0x5753_5553, 0x414E_4442, 1, 2, 3, 4, 5, 6])
        let handle = try XCTUnwrap(AccessList.open(Probe.windows(writable)))
        XCTAssertEqual(AccessList.edit(handle, removing: { _ in false }, adding: (dead, AccessList.modify, AccessList.subtree)), 0)
        CloseHandle(handle)
        XCTAssertTrue(Probe.accessList(Probe.windows(writable))?.contains(dead.text) == true)

        // The same entry on a folder the profile does not name, with everything in it.
        let outsideBefore = Probe.accessList(Probe.windows(outside))
        for (item, flags) in [(Probe.windows(outside), AccessList.subtree), (path(outside, "secret.txt"), UInt8(0))] {
            let handle = try XCTUnwrap(AccessList.open(item))
            XCTAssertEqual(AccessList.edit(handle, removing: { _ in false }, adding: (dead, AccessList.modify, flags)), 0)
            CloseHandle(handle)
        }

        // A later launch does not hold that capability, so the entry lets it
        // into nothing.
        let (report, _) = try sandboxed([
            "--write=\(path(writable, "new.txt"))", "--read=\(path(outside, "secret.txt"))", "--write=\(path(outside, "new.txt"))",
        ])
        XCTAssertFalse(report.capabilities.contains(dead.text))
        XCTAssertEqual(report.outcome("read", "outside\\secret.txt"), "error 5")
        XCTAssertEqual(report.outcome("write", "outside\\new.txt"), "error 5")
        // The folder the launch was given it could use, and the dead entry
        // went from it when the launch's own did.
        XCTAssertEqual(report.outcome("write", "out\\new.txt"), "ok")
        XCTAssertEqual(Probe.accessList(Probe.windows(writable)), before)

        Sandbox.removeStaleEntries(at: Probe.windows(outside))
        XCTAssertEqual(Probe.accessList(Probe.windows(outside)), outsideBefore)
    }

    func testWhenTheAppIsKilledTheChildDiesAndTheNextLaunchCleansUp() throws {
        let items = [Probe.windows(writable), path(writable, "private.txt")]
        let before = items.map(Probe.accessList)
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = sandboxArguments(["--sleep=120000"])
        process.currentDirectoryURL = writable
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let session = try XCTUnwrap(process.session)
        let launch = session.launch.text
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertTrue(process.isRunning)

        // What the system does when the app is killed: it closes the app's
        // handles, the job's among them, and runs nothing of the app's.
        let abandoned = Date()
        session.abandon()

        // The job was told to kill its processes when its last handle closes.
        process.waitUntilExit()
        XCTAssertLessThan(Date().timeIntervalSince(abandoned), 30, "the child outlived the job's last handle")

        // Nothing took the launch's entries away, and its note is there.
        for item in items {
            XCTAssertTrue(Probe.accessList(item)?.contains(launch) == true, "\(item) lost the entry though nothing ran to take it away")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: Sandbox.journalFolder.path).count, 1)
        // Nor its AppContainer, which is still registered.
        XCTAssertTrue(isRegistered(session.containerName), "\(session.containerName) went though nothing ran to remove it")

        // The app's next sandboxed launch, of anything, takes them away.
        let (report, _) = try sandboxed([])
        XCTAssertFalse(report.capabilities.contains(launch))
        XCTAssertEqual(items.map(Probe.accessList), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: Sandbox.journalFolder.path), [])
        XCTAssertFalse(isRegistered(session.containerName), "the dead launch's AppContainer is still registered")
    }

    // MARK: Without the lock on access lists

    /// A launch changes no access list without the lock every launch takes
    /// for it (`AccessList.withLock`). When the lock is not to be had, the
    /// launch starts nothing and says why.
    func testALaunchThatCannotHaveTheLockOnAccessListsStartsNothingAndSaysSo() throws {
        let items = [Probe.windows(runtime), Probe.windows(writable)]
        let before = items.map(Probe.accessList)
        let marker = path(writable, "ran.txt")
        let usual = AccessList.lockWait
        AccessList.lockWait = 500
        defer { AccessList.lockWait = usual }
        // Held by something that shows no life: a program that was stopped, say.
        let holder = try HeldAccessListLock()
        let started = Date()
        let message = refusal(sandboxArguments(["--write=\(marker)"]))
        let waited = Date().timeIntervalSince(started)
        holder.release()
        XCTAssertTrue(message.contains("no sign of life"), message)
        XCTAssertTrue(message.contains("no access control list is changed without that lock") && message.contains("Nothing was started"), message)
        XCTAssertGreaterThanOrEqual(waited, 0.45, "it did not wait for the lock")
        XCTAssertLessThan(waited, 20, "it waited far past its bound")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "something ran")
        XCTAssertEqual(items.map(Probe.accessList), before, "a list was changed without the lock")

        // And with the lock to be had again, the same launch runs.
        let (report, _) = try sandboxed(["--write=\(marker)"])
        XCTAssertEqual(report.outcome("write", "out\\ran.txt"), "ok", report.text)
    }

    /// A launch that ends while the lock is not to be had leaves its entries
    /// where they are, with its note, as a launch whose app was killed does:
    /// they name a capability no process holds any more. The next launch
    /// takes them away.
    func testALaunchThatEndsWithoutTheLockLeavesItsEntriesToTheNext() throws {
        let items = [Probe.windows(writable), path(writable, "private.txt")]
        let before = items.map(Probe.accessList)
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = sandboxArguments(["--sleep=120000"])
        process.currentDirectoryURL = writable
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let launch = try XCTUnwrap(process.session).launch.text
        XCTAssertTrue(Probe.accessList(items[0])?.contains(launch) == true)

        let usual = AccessList.lockWait
        AccessList.lockWait = 500
        defer { AccessList.lockWait = usual }
        let holder = try HeldAccessListLock()
        let ended = Date()
        process.terminate()
        process.waitUntilExit()
        let waited = Date().timeIntervalSince(ended)
        let left = items.map(Probe.accessList)
        let notes = try FileManager.default.contentsOfDirectory(atPath: Sandbox.journalFolder.path).count
        holder.release()
        XCTAssertLessThan(waited, 20, "the end of the launch waited far past its bound")
        for (item, list) in zip(items, left) {
            XCTAssertTrue(list?.contains(launch) == true, "\(item) lost the entry though the launch did not have the lock")
        }
        XCTAssertEqual(notes, 1, "the launch's note went, and nothing would find its entries")

        // The app's next sandboxed launch, of anything, takes them away.
        let (report, _) = try sandboxed([])
        XCTAssertFalse(report.capabilities.contains(launch))
        XCTAssertEqual(items.map(Probe.accessList), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: Sandbox.journalFolder.path), [])
    }

    func testTheNextLaunchTakesAwayWhatAKilledLaunchLeftAnywhere() throws {
        // A folder a killed launch had been given, which no later launch is
        // given again, with the note that launch left of it.
        let abandoned = root.appendingPathComponent("abandoned")
        try FileManager.default._wsuCreateDirectory(at: abandoned, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertTrue(FileManager.default._wsuCreateFile(
            atPath: abandoned.appendingPathComponent("private.txt").path, contents: Data(), attributes: [.posixPermissions: 0o600]))
        let items = [Probe.windows(abandoned), path(abandoned, "private.txt")]
        let before = items.map(Probe.accessList)
        let dead = SecurityIdentifier(authority: 15, subAuthorities: [3, 1024, 0x5753_5553, 0x414E_4442, 10, 11, 12, 13, 14, 15])
        for (item, flags) in zip(items, [AccessList.subtree, 0]) {
            let handle = try XCTUnwrap(AccessList.open(item))
            XCTAssertEqual(AccessList.edit(handle, removing: { _ in false }, adding: (dead, AccessList.modify, flags)), 0)
            CloseHandle(handle)
        }
        XCTAssertNotEqual(items.map(Probe.accessList), before)
        var info = WSUDarwin.stat()
        XCTAssertEqual(WSUDarwin.lstat(abandoned.path, &info), 0)
        XCTAssertNotEqual(info.st_mode & 0o777, 0o700, "the entry shows in the folder's mode, which is why it must not stay")
        let note = Sandbox.journalFolder.appendingPathComponent("a-b-c-d-e-f.txt")
        try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(Probe.windows(abandoned).utf8).write(to: note)

        _ = try sandboxed([])
        XCTAssertEqual(items.map(Probe.accessList), before)
        XCTAssertEqual(WSUDarwin.lstat(abandoned.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o700)
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path), "the note stayed")
        // And a launch that ended properly leaves no note.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: Sandbox.journalFolder.path), [])
    }

    func testANoteSendsTheSweepOnlyBelowAFolderThatCarriesADeadLaunchsEntry() throws {
        // A note that names a folder no launch was granted. Any program of
        // the user's could write one, naming any folder at all.
        let noted = root.appendingPathComponent("noted")
        try FileManager.default._wsuCreateDirectory(at: noted, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertTrue(FileManager.default._wsuCreateFile(
            atPath: noted.appendingPathComponent("below.txt").path, contents: Data(), attributes: [.posixPermissions: 0o600]))
        // To tell whether the sweep looked below it: a dead launch's entry on
        // the file, where the sweep would remove it, and none on the folder.
        let dead = SecurityIdentifier(authority: 15, subAuthorities: [3, 1024, 0x5753_5553, 0x414E_4442, 21, 22, 23, 24, 25, 26])
        func add(to item: String, _ flags: UInt8) throws {
            let handle = try XCTUnwrap(AccessList.open(item))
            XCTAssertEqual(AccessList.edit(handle, removing: { _ in false }, adding: (dead, AccessList.modify, flags)), 0)
            CloseHandle(handle)
        }
        let file = path(noted, "below.txt")
        try add(to: file, 0)
        let folderBefore = Probe.accessList(Probe.windows(noted)), fileWithEntry = try XCTUnwrap(Probe.accessList(file))
        XCTAssertTrue(fileWithEntry.contains(dead.text))
        let note = Sandbox.journalFolder.appendingPathComponent("1a-2b-3c-4d-5e-6f.txt")
        try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(Probe.windows(noted).utf8).write(to: note)

        _ = try sandboxed([])
        // The folder itself carries nothing of a dead launch's, so nothing
        // below it was opened: the file's entry is as it was. The note has gone.
        XCTAssertEqual(Probe.accessList(file), fileWithEntry)
        XCTAssertEqual(Probe.accessList(Probe.windows(noted)), folderBefore)
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path), "the note stayed")

        // With such an entry on the folder, as a launch leaves one, the sweep goes below it.
        try add(to: Probe.windows(noted), AccessList.subtree)
        try Data(Probe.windows(noted).utf8).write(to: note)
        _ = try sandboxed([])
        XCTAssertFalse(Probe.accessList(file)?.contains(dead.text) == true, "the file kept the dead launch's entry")
        XCTAssertEqual(Probe.accessList(Probe.windows(noted)), folderBefore)
    }

    // MARK: The FIFO

    func testAFIFOAmongTheArgumentsReachesTheSandboxedReader() throws {
        let fifo = writable.appendingPathComponent("start").path
        XCTAssertEqual(WSUDarwin.mkfifo(fifo, 0o600), 0)
        let written = expectation(description: "the options were written")
        DispatchQueue.global().async {
            // As LAD does: a non-blocking open, tried again until the reader is there.
            var descriptor: Int32 = -1
            for _ in 0..<1000 {
                descriptor = WSUDarwin.open(fifo, WSUDarwin.O_WRONLY | O_NONBLOCK)
                if descriptor >= 0 || WSUDarwin.errno != WSUDarwin.ENXIO { break }
                Thread.sleep(forTimeInterval: 0.01)
            }
            XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(WSUDarwin.errno)")
            let text = Array("{\"options\": 1}".utf8)
            XCTAssertEqual(WSUDarwin.write(descriptor, text, text.count), text.count)
            XCTAssertEqual(WSUDarwin.close(descriptor), 0)
            written.fulfill()
        }
        let (report, _) = try sandboxed(["--read-next", fifo])
        wait(for: [written], timeout: 30)
        XCTAssertEqual(report.inAppContainer, true)
        let read = try XCTUnwrap(report.results.first { $0.operation == "read" })
        XCTAssertTrue(read.argument.hasPrefix("\\\\.\\pipe\\"), "the FIFO's path was not replaced by its pipe: \(read.argument)")
        XCTAssertEqual(read.outcome, "ok")
        XCTAssertEqual(read.data, "{\"options\": 1}")
    }

    // MARK: Past MAX_PATH

    func testAPrivateFilePastMAXPATHInTheOutputFolderIsGrantedForTheLaunch() throws {
        // A file the app made privately, deeper in the folder the worker may
        // use than Win32 reaches by a plain path, with a list of its own that
        // inherits nothing: a mode that withholds writing from its owner keeps
        // one even in a private folder. The launch has to find it and name
        // itself there.
        var deep = writable!
        while deep.path.utf16.count < 300 { deep.appendPathComponent(String(repeating: "d", count: 40)) }
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        defer { Sandbox.removeWithoutFollowing(Probe.windows(writable.appendingPathComponent(String(repeating: "d", count: 40)))) }
        let file = Probe.windows(deep.appendingPathComponent("private.txt"))
        XCTAssertTrue(FileManager.default._wsuCreateFile(atPath: file, contents: Data("deep".utf8), attributes: [.posixPermissions: 0o400]))
        XCTAssertGreaterThan(file.utf16.count, Int(MAX_PATH))
        func allows(_ identifier: SecurityIdentifier) throws -> Bool {
            let handle = try XCTUnwrap(AccessList.open(file, write: false), "the file's list could not be read: \(GetLastError())")
            defer { CloseHandle(handle) }
            return AccessList.allows(handle, mask: AccessList.modify, toAnyOf: [identifier])
        }

        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = sandboxArguments(["--sleep=60000"])
        process.currentDirectoryURL = writable
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let launch = try XCTUnwrap(process.session?.launch)
        XCTAssertTrue(try allows(launch), "the launch is not named in the list of a private file past MAX_PATH")
        process.terminate()
        process.waitUntilExit()
        XCTAssertFalse(try allows(launch), "the launch's entry outlived it")

        // And the child reads it. The probe is handed the extended-length
        // form, which its own Win32 call needs past MAX_PATH; the sandbox is
        // what lets it in or not.
        let (report, _) = try sandboxed(["--read=\\\\?\\\(file)"])
        XCTAssertTrue(report.finished, report.text)
        XCTAssertEqual(report.outcome("read", "private.txt"), "ok", report.text)
        XCTAssertEqual(report.data("read", "private.txt"), "deep")
    }

    /// A child that is already running, as LAD's long-lived CAD worker is,
    /// reads what the app stages for it afterwards in a new private folder
    /// inside its output folder: a `0o700` folder, a `0o600` lease made by
    /// `open`, and a request written atomically by Foundation. Returns the
    /// child's report; the child waits for `go` before it reads.
    private func readsWhatIsStagedAfterLaunch(in output: URL) throws -> ProbeReport {
        let go = output.appendingPathComponent("go")
        let staged = output.appendingPathComponent("request-folder", isDirectory: true)
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = sandboxArguments(
            ["--wait-file=\(Probe.windows(go))", "--read=\(path(staged, "request.json"))", "--read=\(path(staged, "lease"))"],
            output: output)
        process.currentDirectoryURL = output
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": output.path]
        let report = Pipe()
        process.standardOutput = report
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Read the report as it comes, so that the child never waits on a full pipe.
        final class Collected: @unchecked Sendable { var data = Data() }
        let collected = Collected()
        let read = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            collected.data = report.fileHandleForReading.readDataToEndOfFile()
            read.signal()
        }
        let launch = try XCTUnwrap(process.session?.launch.text)
        XCTAssertTrue(Probe.accessList(Probe.windows(output))?.contains(launch) == true, "the output folder does not name the launch")

        try FileManager.default._wsuCreateDirectory(at: staged, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        let lease = WSUDarwin.open(path(staged, "lease"), WSUDarwin.O_RDWR | WSUDarwin.O_CREAT | WSUDarwin.O_EXCL, 0o600)
        XCTAssertGreaterThanOrEqual(lease, 0)
        XCTAssertEqual(WSUDarwin.write(lease, "lease", 5), 5)
        XCTAssertEqual(WSUDarwin.close(lease), 0)
        try Data("request".utf8).write(to: staged.appendingPathComponent("request.json"), options: .atomic)
        try Data().write(to: go)

        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { process.waitUntilExit(); finished.signal() }
        if finished.wait(timeout: .now() + 30) == .timedOut {
            process.terminate()
            process.waitUntilExit()
            XCTFail("the child did not finish: it could not see the go file")
        }
        read.wait()
        return ProbeReport(String(decoding: collected.data, as: UTF8.self))
    }

    func testWhatIsMadePrivateInTheOutputFolderAfterTheLaunchReachesTheRunningChild() throws {
        // LAD's layout: the output folder made private in a folder that is
        // not, so that it is the private folder whose list what is made in
        // it takes, the launch's entry included.
        let output = try Probe.makeFolder("SandboxOutput")
        defer { try? FileManager.default.removeItem(at: output) }
        let report = try readsWhatIsStagedAfterLaunch(in: output)
        XCTAssertTrue(report.finished, report.text)
        XCTAssertEqual(report.outcome("read", "request.json"), "ok", report.text)
        XCTAssertEqual(report.data("read", "request.json"), "request")
        XCTAssertEqual(report.outcome("read", "lease"), "ok", report.text)
    }

    func testWhatIsMadePrivateInANestedOutputFolderAfterTheLaunchReachesTheRunningChild() throws {
        // The output folder inside another private folder, as this test's
        // own is: the launch's entry is on the output folder, below the
        // folder that carries the mark.
        let report = try readsWhatIsStagedAfterLaunch(in: writable)
        XCTAssertTrue(report.finished, report.text)
        XCTAssertEqual(report.outcome("read", "request.json"), "ok", report.text)
        XCTAssertEqual(report.data("read", "request.json"), "request")
        XCTAssertEqual(report.outcome("read", "lease"), "ok", report.text)
    }

    // MARK: No weaker mode

    private func refusal(_ arguments: [String], file: StaticString = #filePath, line: UInt = #line) -> String {
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = arguments
        process.currentDirectoryURL = writable
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.terminate()
            XCTFail("the launch went ahead", file: file, line: line)
            return ""
        } catch {
            XCTAssertFalse(process.isRunning, file: file, line: line)
            return error.localizedDescription
        }
    }

    /// A launch through `sandbox-exec` with a profile that is refused: what
    /// it wrote on its standard error, having ended with the status of a
    /// `sandbox-exec` that could not apply its sandbox.
    private func unapplied(_ arguments: [String], file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = arguments
        process.currentDirectoryURL = writable
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .exit, file: file, line: line)
        XCTAssertEqual(process.terminationStatus, 71, text, file: file, line: line)
        XCTAssertTrue(text.hasSuffix("sandbox-exec: sandbox_apply: Operation not permitted\n"), text, file: file, line: line)
        return text
    }

    func testAProfileThatCannotBeHonouredStartsNothing() throws {
        let marker = path(writable, "ran.txt")
        let operations = ["--write=\(marker)"]
        var message = try unapplied(sandboxArguments(operations, profile: "(version 1)\n(allow default)"))
        XCTAssertTrue(message.contains("(allow default)"), message)
        message = try unapplied(sandboxArguments(operations, profile: profile + "\n(allow process-fork)"))
        XCTAssertTrue(message.contains("process-fork"), message)
        message = try unapplied(sandboxArguments(operations, profile: profile + "\n(allow file-read* (subpath"))
        XCTAssertTrue(message.contains("not closed"), message)
        message = refusal(["-f", path(outside, "missing.sb"), probe.path] + operations)
        XCTAssertTrue(message.contains("missing.sb") && message.contains("Nothing was started"), message)
        // A program the profile does not name.
        message = refusal(sandboxArguments(operations, command: "/usr/bin/tar"))
        XCTAssertTrue(message.contains("process-exec"), message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "something ran")
    }

    /// A refused launch whose standard error is a pipe, with a refusal
    /// longer than a pipe holds: it names what it refuses, and a profile can
    /// say much.
    private func refusedAtLength() -> (process: FoundationCompat.Process, errors: Pipe, name: String) {
        let name = String(repeating: "x", count: 300_000)
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = sandboxArguments([], profile: "(version 1)\n(deny default)\n(allow \(name))")
        process.currentDirectoryURL = writable
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        return (process, errors, name)
    }

    /// An app reads what a launch wrote once `run()` has returned, so
    /// `run()` does not wait for the refusal to be read: it is written
    /// meanwhile, and the launch ends when it has been, as a `sandbox-exec`
    /// that writes it and then ends.
    func testARefusalLongerThanAPipeHoldsIsWrittenWhileTheAppReadsIt() throws {
        let (process, errors, name) = refusedAtLength()
        // On a thread of its own: a `run()` that waited for its text to be
        // read would never return.
        let returned = DispatchSemaphore(value: 0)
        let failure = Mutex<String?>(nil)
        Thread {
            do { try process.run() } catch { failure.withLock { $0 = error.localizedDescription } }
            returned.signal()
        }.start()
        let inTime = returned.wait(timeout: .now() + 10) == .success
        XCTAssertTrue(inTime, "run() waits for somebody to read what it writes")
        if inTime {
            XCTAssertNil(failure.withLock { $0 })
            XCTAssertTrue(process.isRunning, "the launch ended before its text was read")
        }
        let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if !inTime { returned.wait() }
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .exit)
        XCTAssertEqual(process.terminationStatus, 71)
        XCTAssertTrue(text.contains(name), "\(text.count) characters were read")
        XCTAssertTrue(text.hasSuffix("sandbox-exec: sandbox_apply: Operation not permitted\n"), String(text.suffix(200)))
    }

    /// An app that ends such a launch without reading it is not kept
    /// waiting either: the launch ends as one that was told to.
    func testARefusedLaunchWhoseTextNobodyReadsCanBeEnded() throws {
        let (process, errors, name) = refusedAtLength()
        let returned = DispatchSemaphore(value: 0)
        Thread {
            _ = try? process.run()
            returned.signal()
        }.start()
        guard returned.wait(timeout: .now() + 10) == .success else {
            XCTFail("run() waits for somebody to read what it writes")
            _ = errors.fileHandleForReading.readDataToEndOfFile()
            returned.wait()
            return
        }
        process.terminate()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .uncaughtSignal)
        XCTAssertEqual(process.terminationStatus, WSUDarwin.SIGTERM)
        // What it had to say can still be read, to its end.
        let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(text.contains(name), "\(text.count) characters were read")
    }

    /// What a Mac app does to learn whether it can start a sandbox: it runs
    /// `sandbox-exec` with a profile of its own and a command that does
    /// nothing, and reads the status. A Mac's `sandbox-exec` that cannot apply
    /// its sandbox writes one line and ends with 71.
    func testARefusedProfileEndsAsASandboxExecThatCouldNotApplyIt() throws {
        let marker = path(writable, "ran.txt")
        let allowing = "(version 1)(allow default)(deny file-write*)(allow file-write* (subpath \"\(writable.path)\"))"
        func launch(_ configure: (FoundationCompat.Process) -> Void) throws -> FoundationCompat.Process {
            let process = FoundationCompat.Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            process.arguments = ["-p", allowing, probe.path, "--write=\(marker)"]
            process.currentDirectoryURL = writable
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            configure(process)
            try process.run()
            return process
        }
        let expected = "sandbox-exec: sandbox profile: (allow default) is refused; the profile must deny by default\n"
            + "sandbox-exec: sandbox_apply: Operation not permitted\n"

        // With nowhere to write, as an app that only wants the status asks.
        let ended = DispatchSemaphore(value: 0)
        let quiet = try launch {
            $0.standardError = FileHandle.nullDevice
            $0.terminationHandler = { _ in ended.signal() }
        }
        XCTAssertNotEqual(quiet.processIdentifier, 0, "a process of its own stands for sandbox-exec")
        quiet.waitUntilExit()
        XCTAssertEqual(ended.wait(timeout: .now() + 30), .success, "the termination handler ran")
        XCTAssertFalse(quiet.isRunning)
        XCTAssertEqual(quiet.terminationReason, .exit)
        XCTAssertEqual(quiet.terminationStatus, 71)

        // A pipe gets the refused rule and the line a Mac's writes, and then ends.
        let errors = Pipe()
        let piped = try launch { $0.standardError = errors }
        XCTAssertEqual(String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), expected)
        piped.waitUntilExit()
        XCTAssertEqual(piped.terminationStatus, 71)

        // A file gets it where the handle stands, after what was there.
        let log = writable.appendingPathComponent("errors.log")
        try Data("before\n".utf8).write(to: log)
        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd()
        let filed = try launch { $0.standardError = handle }
        filed.waitUntilExit()
        try handle.close()
        XCTAssertEqual(filed.terminationStatus, 71)
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "before\n" + expected)

        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "the command ran")
    }

    func testADirectoryWhoseListCannotBeChangedFailsTheLaunch() throws {
        // A folder of the test's own on which even its owner may not change
        // the list: the owner's rights are spelled out, and are read only.
        let locked = root.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false)
        let user = try XCTUnwrap(Probe.accessList(Probe.windows(root))?.range(of: #"S-1-5-21-[0-9-]+"#, options: .regularExpression))
        let userText = String(Probe.accessList(Probe.windows(root))![user])
        var descriptor: PSECURITY_DESCRIPTOR?
        let text = "D:P(A;OICI;0x1200a9;;;OW)(A;OICI;0x1200a9;;;\(userText))"
        XCTAssertTrue(text.withCString(encodedAs: UTF16.self) { ConvertStringSecurityDescriptorToSecurityDescriptorW($0, 1, &descriptor, nil) })
        defer { LocalFree(descriptor) }
        XCTAssertTrue(Probe.windows(locked).withCString(encodedAs: UTF16.self) { SetFileSecurityW($0, 0x4, descriptor) })
        let before = Probe.accessList(Probe.windows(locked))
        let outBefore = Probe.accessList(Probe.windows(writable))

        let lockedProfile = profile + "\n(allow file-write* (subpath \"\(locked.path)\"))"
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = sandboxArguments(["--write=\(path(writable, "ran.txt"))"], profile: lockedProfile)
        process.currentDirectoryURL = writable
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            throw XCTSkip("this account can change a list its owner's rights withhold, so the refusal cannot be shown")
        } catch let skip as XCTSkip {
            throw skip
        } catch {
            let message = error.localizedDescription
            XCTAssertTrue(message.contains(Probe.windows(locked)), message)
            XCTAssertTrue(message.contains("cannot be changed") && message.contains("Nothing was started"), message)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path(writable, "ran.txt")), "something ran")
        // What had been granted before the failure was taken back.
        XCTAssertEqual(Probe.accessList(Probe.windows(locked)), before)
        XCTAssertEqual(Probe.accessList(Probe.windows(writable)), outBefore)
    }

    // MARK: A virtual environment's python.exe

    /// The system's Python, if its folder is one every less-privileged
    /// AppContainer may read already, as Program Files is. A Python anywhere
    /// else would need a grant on the user's own folder, which a test may not
    /// add; the test is skipped then.
    private func systemPython() throws -> URL {
        let directories = ProcessLaunch.searchDirectories(childEnvironment: nil, parent: ProcessInfo.processInfo.environment)
            .filter { !$0.lowercased().contains("windowsapps") }
        guard let python = ProcessLaunch.search("python", in: directories, isFile: ProcessLaunch.isFile) else {
            throw XCTSkip("no Python is installed on this machine")
        }
        let base = URL(fileURLWithPath: python).deletingLastPathComponent()
        let handle = try XCTUnwrap(AccessList.open(Probe.windows(base), write: false))
        defer { CloseHandle(handle) }
        guard AccessList.allows(handle, mask: AccessList.read, toAnyOf: [SecurityIdentifier.allRestrictedApplicationPackages]) else {
            throw XCTSkip("the system's Python is in \(base.path), which only a grant on a folder of the user's would open to the sandbox")
        }
        return URL(fileURLWithPath: python)
    }

    func testAVirtualEnvironmentsPythonStartsTheRealInterpreterAsTheOneProcess() throws {
        let python = try systemPython()
        // A virtual environment of the system's Python, made without the sandbox.
        let environment = runtime.appendingPathComponent("venv")
        let made = FoundationCompat.Process()
        made.executableURL = python
        made.arguments = ["-m", "venv", "--without-pip", environment.path]
        made.standardInput = FileHandle.nullDevice
        made.standardOutput = FileHandle.nullDevice
        made.standardError = FileHandle.nullDevice
        try made.run()
        made.waitUntilExit()
        XCTAssertEqual(made.terminationStatus, 0)
        let redirector = environment.appendingPathComponent("Scripts/python")
        XCTAssertNotNil(ProcessLaunch.virtualEnvironment(ofProgram: Probe.windows(redirector) + ".exe"), "the environment's python.exe was not recognised")

        let base = python.deletingLastPathComponent()
        let script = "import json, os, sys, time; json.dump([sys.prefix, sys.base_prefix, sys.executable, os.getpid()], open(sys.argv[1], 'w')); time.sleep(120)"
        let result = writable.appendingPathComponent("prefix.json")
        let profile = """
            (version 1)
            (deny default)
            (allow file-read* (subpath (param "RUNTIME")) (subpath (param "PYTHON_BASE")) (subpath (param "OUT")))
            (allow file-write* (subpath (param "OUT")))
            (allow process-exec (literal (param "ENTRY_PYTHON")))
            """
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = [
            "-D", "RUNTIME=\(runtime.path)", "-D", "PYTHON_BASE=\(base.path)", "-D", "OUT=\(writable.path)", "-D", "ENTRY_PYTHON=\(redirector.path)",
            "-p", profile, redirector.path, "-c", script, result.path,
        ]
        // What LAD passes, forward slashes and all; the launcher must put it right.
        process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C", "HOME": writable.path, "__PYVENV_LAUNCHER__": redirector.path]
        process.currentDirectoryURL = writable
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let errors = writable.appendingPathComponent("venv-errors.log")
        XCTAssertTrue(FileManager.default.createFile(atPath: errors.path, contents: nil))
        process.standardError = try FileHandle(forWritingTo: errors)
        try process.run()
        defer { process.terminate() }
        for _ in 0..<1500 where process.isRunning && !FileManager.default.fileExists(atPath: result.path) {
            Thread.sleep(forTimeInterval: 0.02)
        }
        Thread.sleep(forTimeInterval: 0.2)
        let log = (try? String(contentsOf: errors, encoding: .utf8)) ?? ""
        let values = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: result)) as? [Any], "Python did not start: \(log)")

        // It runs as the environment's Python.
        XCTAssertEqual((values[0] as? String)?.lowercased(), Probe.windows(environment).lowercased(), "sys.prefix")
        XCTAssertEqual((values[1] as? String)?.lowercased(), Probe.windows(base).lowercased(), "sys.base_prefix")
        // The process the launcher started is the interpreter itself, and it
        // is the only process the job has ever had.
        XCTAssertEqual(values[3] as? Int, Int(process.processIdentifier))
        let job = try XCTUnwrap(process.session?.job)
        var accounting = JOBOBJECT_BASIC_ACCOUNTING_INFORMATION()
        XCTAssertTrue(QueryInformationJobObject(
            job, JobObjectBasicAccountingInformation, &accounting, DWORD(MemoryLayout<JOBOBJECT_BASIC_ACCOUNTING_INFORMATION>.size), nil))
        XCTAssertEqual(accounting.TotalProcesses, 1)
        XCTAssertEqual(accounting.ActiveProcesses, 1)
        process.terminate()
        process.waitUntilExit()
    }

    func testAVirtualEnvironmentWhoseHomeIsOutsideTheProfileFailsTheLaunch() throws {
        // Something shaped like a virtual environment, whose configuration
        // names a folder the profile does not let the child read.
        let environment = runtime.appendingPathComponent("venv")
        let original = runtime.appendingPathComponent("probe.exe")
        try FileManager.default.createDirectory(at: environment.appendingPathComponent("Scripts"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: original, to: environment.appendingPathComponent("Scripts/python.exe"))
        try FileManager.default.copyItem(at: original, to: outside.appendingPathComponent("python.exe"))
        try Data("home = \(Probe.windows(outside))\r\n".utf8).write(to: environment.appendingPathComponent("pyvenv.cfg"))
        let redirector = environment.appendingPathComponent("Scripts/python")
        let marker = path(writable, "ran.txt")

        let message = refusal([
            "-D", "RUNTIME=\(runtime.path)", "-D", "IN=\(readable.path)", "-D", "OUT=\(writable.path)", "-D", "PROBE=\(redirector.path)",
            "-p", profile, redirector.path, "--write=\(marker)",
        ])
        XCTAssertTrue(message.contains(path(outside, "python.exe")), message)
        XCTAssertTrue(message.contains("does not let the child read") && message.contains("Nothing was started"), message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "something ran")
    }

    func testAVirtualEnvironmentsHomeIsCheckedWhereItReallyIs() throws {
        // Configurations whose home reads as if it were inside the runtime,
        // which the profile lets the child read, and is not: through `..`,
        // and through a junction.
        let environment = runtime.appendingPathComponent("venv")
        let original = runtime.appendingPathComponent("probe.exe")
        try FileManager.default.createDirectory(at: environment.appendingPathComponent("Scripts"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: original, to: environment.appendingPathComponent("Scripts/python.exe"))
        try FileManager.default.copyItem(at: original, to: outside.appendingPathComponent("python.exe"))
        try makeJunction(runtime.appendingPathComponent("link"), to: outside)
        let redirector = environment.appendingPathComponent("Scripts/python")
        let marker = path(writable, "ran.txt")

        for home in [Probe.windows(runtime) + "\\..\\outside", Probe.windows(runtime) + "\\link"] {
            try Data("home = \(home)\r\n".utf8).write(to: environment.appendingPathComponent("pyvenv.cfg"))
            XCTAssertNotNil(ProcessLaunch.virtualEnvironment(ofProgram: Probe.windows(redirector) + ".exe"), home)
            let message = refusal([
                "-D", "RUNTIME=\(runtime.path)", "-D", "IN=\(readable.path)", "-D", "OUT=\(writable.path)", "-D", "PROBE=\(redirector.path)",
                "-p", profile, redirector.path, "--write=\(marker)",
            ])
            XCTAssertTrue(message.contains("does not let the child read") && message.contains("Nothing was started"), message)
            XCTAssertTrue(message.lowercased().contains(path(outside, "python.exe").lowercased()), message)
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "something ran")
        }
    }

    // MARK: The worker's shape, with the system's Python

    func testAPythonWorkerUnderLADsProfile() throws {
        let base = try systemPython().deletingLastPathComponent()
        let engine = root.appendingPathComponent("engine")
        try FileManager.default._wsuCreateDirectory(at: engine, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let worker = engine.appendingPathComponent("worker.py")
        try Data(Self.worker.utf8).write(to: worker)

        // What LAD's EngineService builds: the parameters, the environment,
        // the FIFO among the arguments, the locked lease as standard input.
        let fifo = writable.appendingPathComponent("start").path
        XCTAssertEqual(WSUDarwin.mkfifo(fifo, 0o600), 0)
        let lease = writable.appendingPathComponent("lease").path
        let descriptor = WSUDarwin.open(lease, WSUDarwin.O_RDWR | WSUDarwin.O_CREAT, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        XCTAssertEqual(WSUDarwin.flock(descriptor, LOCK_EX | LOCK_NB), 0)
        defer { XCTAssertEqual(WSUDarwin.close(descriptor), 0) }
        let errors = writable.appendingPathComponent("stderr.log")
        XCTAssertTrue(FileManager.default._wsuCreateFile(atPath: errors.path, contents: nil, attributes: [.posixPermissions: 0o600]))

        let (listener, port) = try makeLoopbackListener()
        defer { closesocket(listener) }
        let interpreter = base.appendingPathComponent("python")
        let parameters = [
            ("RUNTIME", base.path), ("PYTHON_BASE", base.path), ("WORKER", engine.path), ("OUTPUT", writable.path),
            ("PYTHON", interpreter.path), ("ENTRY_PYTHON", interpreter.path),
        ]
        let profile = root.appendingPathComponent("script.sb")
        try Data(SandboxProfileTests.workerProfile.utf8).write(to: profile)
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = parameters.flatMap { ["-D", "\($0.0)=\($0.1)"] } + ["-f", profile.path, interpreter.path, worker.path]
            + ["--await-build", fifo, "--output", writable.path, "--outside", outside.appendingPathComponent("secret.txt").path, "--port", port]
        process.environment = [
            "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8", "LC_ALL": "C", "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PYTHONUNBUFFERED": "1", "PYTHONNOUSERSITE": "1", "PYTHONDONTWRITEBYTECODE": "1",
            "TMPDIR": writable.appendingPathComponent("tmp").path, "LAD_MODEL_OUTPUT": writable.path,
        ]
        process.currentDirectoryURL = writable
        process.standardInput = FileHandle(_wsuFileDescriptor: WSUDarwin.fcntl(descriptor, F_DUPFD_CLOEXEC, 3), closeOnDealloc: true)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = try FileHandle(forWritingTo: errors)
        do {
            try process.run()
        } catch {
            // A Python whose folder the sandbox cannot read and this account
            // cannot open to it: the launch is refused, as it must be.
            throw XCTSkip("the system's Python cannot be opened to the sandbox: \(error.localizedDescription)")
        }

        var writer: Int32 = -1
        for _ in 0..<3000 where process.isRunning {
            writer = WSUDarwin.open(fifo, WSUDarwin.O_WRONLY | O_NONBLOCK)
            if writer >= 0 || WSUDarwin.errno != WSUDarwin.ENXIO { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        let log = { (try? String(contentsOf: errors, encoding: .utf8)) ?? "" }
        XCTAssertGreaterThanOrEqual(writer, 0, "the worker never opened the FIFO; its errors: \(log())")
        if writer >= 0 {
            let options = Array("{\"shape\": \"box\"}".utf8)
            XCTAssertEqual(WSUDarwin.write(writer, options, options.count), options.count)
            XCTAssertEqual(WSUDarwin.close(writer), 0)
        } else {
            process.terminate()
        }
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, log())

        let result = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: writable.appendingPathComponent("result.json"))) as? [String: Any], log())
        XCTAssertEqual((result["options"] as? [String: Any])?["shape"] as? String, "box", "the options written to the FIFO")
        XCTAssertEqual(result["temporary"] as? String, "ok", "a temporary file, which lands in the output folder")
        XCTAssertNotEqual(result["outside"] as? String, "ok", "a file outside the profile was read")
        XCTAssertNotEqual(result["home"] as? String, "ok", "the user's profile was listed")
        XCTAssertNotEqual(result["network"] as? String, "ok", "a connection was made to a listener outside the sandbox")
        XCTAssertNotEqual(result["child"] as? String, "ok", "a child process was started")
        XCTAssertNotEqual(result["engine"] as? String, "ok", "the engine folder, which is read only, was written to")
    }

    /// A worker of LAD's shape: it waits for its options on the FIFO, writes
    /// its result to the output folder, and notes what else it could do.
    private static let worker = """
        import json, os, socket, subprocess, sys, tempfile

        def attempt(action):
            try:
                action()
                return "ok"
            except BaseException as error:
                return type(error).__name__ + ": " + str(error)

        arguments = sys.argv[1:]
        start = arguments[arguments.index("--await-build") + 1]
        output = arguments[arguments.index("--output") + 1]
        outside = arguments[arguments.index("--outside") + 1]
        with open(start, "rb") as stream:
            options = json.loads(stream.read(4096))

        port = int(arguments[arguments.index("--port") + 1])

        def connect():
            socket.create_connection(("127.0.0.1", port), timeout=3).close()

        def temporary():
            with tempfile.NamedTemporaryFile(dir=None) as file:
                file.write(b"x")
                inside = os.path.normcase(os.path.abspath(output))
                assert os.path.normcase(os.path.abspath(file.name)).startswith(inside), file.name

        result = {
            "options": options,
            "temporary": attempt(temporary),
            "outside": attempt(lambda: open(outside, "rb").read()),
            "home": attempt(lambda: os.listdir(os.environ["USERPROFILE"])),
            "network": attempt(connect),
            "child": attempt(lambda: subprocess.run([sys.executable, "-c", "pass"], check=True)),
            "engine": attempt(lambda: open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "written.txt"), "w").close()),
        }
        with open(os.path.join(output, "result.json"), "w") as file:
            json.dump(result, file)
        """
}
