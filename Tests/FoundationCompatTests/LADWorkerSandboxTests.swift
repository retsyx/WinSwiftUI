@testable import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

/// LAD's own worker, on LAD's own CAD runtime, under LAD's own profile, as
/// LAD's `EngineService` starts it: Docs/process-and-sandbox.md, "Tests".
///
/// It needs what this package does not have: the runtime as LAD's installer
/// leaves it (work package 2.7; the LAD recipe's `Runtime/README.md`), and LAD's
/// engine. Set `WSU_LAD_RUNTIME` to the installed runtime, the folder that
/// holds `venv` and `python`, and `WSU_LAD_UPSTREAM` to LAD's sources,
/// `Sources/LAD` in its checkout, as the LAD scripts and the other tests read
/// it; the checkout's `Engine` folder is copied and never written. Without
/// them the tests skip.
///
/// The runtime's folder is granted to the test's AppContainer for reading, as
/// LAD's would be; it should be a folder made for the test, and removed after.
final class LADWorkerSandboxTests: XCTestCase {
    private var worker: LADWorker!
    private var lock: TestLaunchNamesLock?

    override func setUpWithError() throws {
        worker = try LADWorker()
        lock = try TestLaunchNamesLock()
    }

    override func tearDown() {
        worker?.tearDown()
        lock?.release()
        lock = nil
    }

    func testImportingCadQueryUnderLADsProfile() throws {
        let (status, log, imported) = try worker.importCadQuery()
        XCTAssertEqual(status, 0, log)
        let events = try XCTUnwrap(imported, "the import wrote no report: \(log)")
        XCTAssertGreaterThan(events.volume, 5.99)
        // What it tried to open outside the locations the profile names. The
        // Windows directory is reachable to every less-privileged AppContainer;
        // nothing of the user's may be.
        print("Tried outside the profile's locations while importing CadQuery:", events.outside.filter { !$0.contains("\\Fonts\\") })
        print("Font files tried:", events.outside.filter { $0.contains("\\Fonts\\") }.count)
        print("Registry keys opened while importing CadQuery:", events.registry)
        print("Of the user's, readable because Windows opens them to every less-privileged AppContainer:", events.openedByWindows)
        XCTAssertTrue(events.outsideUserFiles.isEmpty, "the sandbox let it read the user's \(events.outsideUserFiles)")
    }

    func testABuildThroughTheFIFOAsLADStartsIt() throws {
        let outcome = try worker.buildThroughFIFO()
        XCTAssertTrue(outcome.workerOpenedTheFIFO, "the worker never opened the FIFO: \(outcome.log)")
        XCTAssertEqual(outcome.status, 0, outcome.log)
        let result = try XCTUnwrap(outcome.result, outcome.log)
        XCTAssertEqual(result["solids"] as? Int, 1, "\(result)")
        XCTAssertEqual(outcome.brepHeader, "DBRep_DrawableShape", outcome.log)
        let seen = try XCTUnwrap(outcome.seen, outcome.log)
        // The program ran in the environment's Python, in UTF-8 mode, and its text arrived as written.
        XCTAssertEqual((seen["prefix"] as? String)?.lowercased(), Probe.windows(worker.runtime.appendingPathComponent("venv")).lowercased())
        XCTAssertEqual(seen["utf8_mode"] as? Int, 1)
        XCTAssertEqual(seen["characters"] as? [Int], [0xD8, 0xD7])
        // One process, ever.
        XCTAssertEqual(outcome.processesInJob, 1)
    }

    /// The worker makes private folders inside its output folder, as
    /// `tempfile.TemporaryDirectory(dir=output)` does for its STEP validation,
    /// and must be able to use them. Python (3.13 and later) makes a folder
    /// asked for with mode 0o700 private to the user, SYSTEM and
    /// administrators, with a protected list that the sandbox's own grant on
    /// the output folder does not reach. The runtime's sitecustomize makes
    /// such a folder inherit its parent's list instead, inside an AppContainer
    /// only; there the parent is the private output folder.
    func testAPrivateFolderTheWorkerMakesInItsOutputFolderIsUsableAndStaysPrivate() throws {
        let script = """
            import json, os, sys, tempfile
            output = os.environ["LAD_MODEL_OUTPUT"]
            def attempt(body):
                try:
                    body()
                    return "ok"
                except OSError as error:
                    return f"{type(error).__name__} {error.winerror or error.errno}"
            def validation():
                with tempfile.TemporaryDirectory(prefix=".step-validation-", dir=output) as folder:
                    with open(os.path.join(folder, "candidate.step"), "w") as stream:
                        stream.write("ISO-10303-21;")
            def private():
                os.mkdir(os.path.join(output, "private"), 0o700)
                with open(os.path.join(output, "private", "kept.txt"), "w") as stream:
                    stream.write("kept")
            with open(sys.argv[1], "w") as stream:
                json.dump({"temporary": attempt(validation), "private": attempt(private)}, stream)
            """
        let (status, log, report, output) = try worker.run(script, name: "private-folders")
        XCTAssertEqual(status, 0, log)
        let outcomes = try XCTUnwrap(report, log)
        XCTAssertEqual(outcomes["temporary"] as? String, "ok", "tempfile.TemporaryDirectory(dir=output) in the sandbox")
        XCTAssertEqual(outcomes["private"] as? String, "ok", "os.mkdir(..., 0o700) in the sandbox")
        // What it made is as private as the output folder: the user's alone, as a Mac's 0o700 is.
        let made = output.appendingPathComponent("private")
        var info = WSUDarwin.stat()
        XCTAssertEqual(WSUDarwin.lstat(Probe.windows(made), &info), 0)
        XCTAssertEqual(info.st_mode & 0o077, 0, "mode \(String(info.st_mode & 0o777, radix: 8))")
        XCTAssertEqual(try String(contentsOf: made.appendingPathComponent("kept.txt"), encoding: .utf8), "kept")
        let list = try XCTUnwrap(Probe.accessList(Probe.windows(made)))
        XCTAssertFalse(list.hasPrefix("D:P"), "inherits its parent's list rather than a protected one of its own: \(list)")
    }
}

/// The pieces of the two tests above, shared with measurements.
final class LADWorker {
    let runtime: URL
    let upstream: URL
    let root: URL
    let engine: URL
    let identity: String

    init() throws {
        let environment = ProcessInfo.processInfo.environment
        guard Sandbox.isAvailable else { throw XCTSkip("this Windows has no AppContainers") }
        guard let runtime = environment["WSU_LAD_RUNTIME"], let sources = environment["WSU_LAD_UPSTREAM"] else {
            throw XCTSkip("WSU_LAD_RUNTIME and WSU_LAD_UPSTREAM name LAD's installed runtime and LAD's Sources/LAD")
        }
        self.runtime = URL(fileURLWithPath: runtime)
        // The checkout is two folders above its Sources/LAD.
        self.upstream = URL(fileURLWithPath: sources).deletingLastPathComponent().deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: upstream.appendingPathComponent("Engine/worker.py").path) else {
            throw NSError(domain: "LADWorkerSandboxTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "WSU_LAD_UPSTREAM is \(sources), which is not LAD's Sources/LAD: there is no Engine/worker.py two folders above it",
            ])
        }
        guard FileManager.default.fileExists(atPath: self.runtime.appendingPathComponent("venv/pyvenv.cfg").path) else {
            throw XCTSkip("\(runtime) is not a runtime LAD's installer made: it has no venv\\pyvenv.cfg")
        }
        // One name at every run: what a launch may read is granted to a
        // capability derived from it, and that grant stays on the runtime,
        // which is not the test's. A new name at every run would add an
        // entry to the runtime's list at every run.
        identity = "WSU.Tests.LADWorker"
        Sandbox.identityName = identity
        // The launches' AppContainers are tests' own by their name.
        Sandbox.launchNamePrefix = "wsu.test."
        root = try Probe.makeFolder("LADWorker")
        Sandbox.setJournalFolder(root.appendingPathComponent("grants"))
        // LAD's engine as the app carries it: a copy, read only to the worker.
        engine = root.appendingPathComponent("Engine")
        try FileManager.default.copyItem(at: self.upstream.appendingPathComponent("Engine"), to: engine)
    }

    func tearDown() {
        Sandbox.setJournalFolder(nil)
        try? FileManager.default.removeItem(at: root)
        // Each launch removed its own AppContainer; one that could not is removed here.
        Sandbox.sweepAbandonedIdentities()
        Sandbox.launchNamePrefix = "wsu.run."
    }

    /// `EngineService.workerLaunch` and `workerJob`, for a sandboxed launch.
    private var interpreter: URL { runtime.appendingPathComponent("venv/bin/python") }

    private func sandboxArguments(output: URL) throws -> [String] {
        // PYTHON_BASE: the parent of the `home` in pyvenv.cfg, as LAD works it out.
        let configuration = try String(contentsOf: runtime.appendingPathComponent("venv/pyvenv.cfg"), encoding: .utf8)
        let home = try XCTUnwrap(configuration.components(separatedBy: .newlines).first { $0.hasPrefix("home = ") })
        let base = URL(fileURLWithPath: String(home.dropFirst(7))).deletingLastPathComponent()
        let parameters = [
            ("RUNTIME", runtime.appendingPathComponent("venv").path), ("PYTHON_BASE", base.path), ("WORKER", engine.path),
            ("OUTPUT", output.path), ("PYTHON", interpreter.path), ("ENTRY_PYTHON", interpreter.path),
        ]
        return parameters.flatMap { ["-D", "\($0.0)=\($0.1)"] } + ["-f", engine.appendingPathComponent("script.sb").path]
    }

    /// `EngineService.workerEnvironment`.
    private func workerEnvironment(_ folder: URL) throws -> [String: String] {
        let temporary = folder.appendingPathComponent("tmp")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        return [
            "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8", "LC_ALL": "C",
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PYTHONUNBUFFERED": "1", "PYTHONNOUSERSITE": "1", "PYTHONDONTWRITEBYTECODE": "1",
            "MPLCONFIGDIR": folder.appendingPathComponent(".matplotlib").path,
            "XDG_CACHE_HOME": folder.appendingPathComponent(".cache").path,
            "TMPDIR": temporary.path, "LAD_MODEL_OUTPUT": folder.path,
        ]
    }

    /// A build folder as `EngineBuildArtifacts.create` makes one: private to the user.
    private func makeOutput(_ name: String) throws -> URL {
        let folder = root.appendingPathComponent(name)
        try FileManager.default._wsuCreateDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return folder
    }

    private func waitForExit(_ process: FoundationCompat.Process, seconds: Double) {
        let deadline = Date().addingTimeInterval(seconds)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }

    // MARK: Any program

    /// Runs a program in LAD's runtime under LAD's profile, with LAD's
    /// worker environment and a private output folder, and gives back the
    /// JSON it wrote to the path it is given as its argument, and the folder.
    func run(_ script: String, name: String) throws -> (status: Int32, log: String, report: [String: Any]?, output: URL) {
        let output = try makeOutput(name)
        let report = output.appendingPathComponent("report.json")
        let errors = output.appendingPathComponent("stderr.log")
        XCTAssertTrue(FileManager.default._wsuCreateFile(atPath: errors.path, contents: nil, attributes: [.posixPermissions: 0o600]))
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = try sandboxArguments(output: output) + [interpreter.path, "-c", script, report.path]
        process.environment = try workerEnvironment(output)
        process.currentDirectoryURL = output
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = try FileHandle(forWritingTo: errors)
        try process.run()
        waitForExit(process, seconds: 120)
        let log = (try? String(contentsOf: errors, encoding: .utf8)) ?? ""
        let object = (try? Data(contentsOf: report)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return (process.terminationStatus, log, object, output)
    }

    // MARK: Importing CadQuery

    struct Imported {
        var volume: Double
        /// Paths opened, listed or loaded outside the profile's locations,
        /// each with whether the sandbox let it be read.
        var outside: [String]
        /// Of those, the ones in the user's folders that it could read.
        var outsideUserFiles: [String]
        /// The ones in the user's folders that it could read because Windows
        /// lets every less-privileged AppContainer read them.
        var openedByWindows: [String]
        var registry: [String]
    }

    private static let importScript = """
        import json, os, sys
        events = []
        recording = True
        def hook(event, arguments):
            if not recording:
                return
            if event == "open" and arguments and not isinstance(arguments[0], int) and arguments[0] is not None:
                events.append(["open", os.fsdecode(arguments[0])])
            elif event in ("os.listdir", "os.scandir", "glob.glob", "os.add_dll_directory", "ctypes.dlopen") and arguments:
                events.append([event, str(arguments[0])])
            elif event.startswith("winreg.") and event in ("winreg.OpenKey", "winreg.CreateKey", "winreg.ConnectRegistry"):
                events.append([event, repr(arguments)])
        sys.addaudithook(hook)
        import cadquery, OCP, numpy
        volume = cadquery.Workplane("XY").box(1, 2, 3).val().Volume()
        recording = False
        # The hook sees an attempt before Windows decides on it. Each file or
        # folder is tried again here, to learn whether the sandbox let it be read.
        outcomes = {}
        for kind, path in events:
            if kind not in ("open", "os.listdir", "os.scandir") or (kind, path) in outcomes:
                continue
            try:
                if kind == "open":
                    open(path, "rb").close()
                else:
                    os.listdir(path)
                outcomes[(kind, path)] = "ok"
            except OSError as error:
                outcomes[(kind, path)] = type(error).__name__
        with open(sys.argv[1], "w", encoding="utf-8") as stream:
            json.dump({"volume": volume, "events": [[kind, path, outcomes.get((kind, path), "")] for kind, path in events]}, stream)
        """

    func importCadQuery() throws -> (status: Int32, log: String, imported: Imported?) {
        let output = try makeOutput("import")
        let report = output.appendingPathComponent("import.json")
        let errors = output.appendingPathComponent("stderr.log")
        XCTAssertTrue(FileManager.default._wsuCreateFile(atPath: errors.path, contents: nil, attributes: [.posixPermissions: 0o600]))
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = try sandboxArguments(output: output) + [interpreter.path, "-c", Self.importScript, report.path]
        process.environment = try workerEnvironment(output)
        process.currentDirectoryURL = output
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = try FileHandle(forWritingTo: errors)
        try process.run()
        waitForExit(process, seconds: 600)
        let log = (try? String(contentsOf: errors, encoding: .utf8)) ?? ""
        guard let data = try? Data(contentsOf: report),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = object["events"] as? [[String]]
        else { return (process.terminationStatus, log, nil) }

        let inside = [runtime.path, engine.path, output.path].map { Probe.windows(URL(fileURLWithPath: $0)).lowercased() }
        let profile = FileManager.default.homeDirectoryForCurrentUser.path.replacingOccurrences(of: "/", with: "\\").lowercased()
        var outside: [String] = []
        var userFiles: [String] = []
        var windowsOpens: [String] = []
        var registry: [String] = []
        for event in events where event.count == 3 {
            if event[0].hasPrefix("winreg.") {
                registry.append(event[1])
                continue
            }
            let path = event[1].replacingOccurrences(of: "/", with: "\\")
            let absolute = path.count > 2 && Array(path)[1] == ":"
            let lowered = path.lowercased()
            guard absolute, !inside.contains(where: { lowered == $0 || lowered.hasPrefix($0 + "\\") }) else { continue }
            // What was tried, and what came of trying it again: "ok", or the error.
            let entry = "\(event[0]) \(path): \(event[2].isEmpty ? "not tried again" : event[2])"
            guard !outside.contains(entry) else { continue }
            outside.append(entry)
            // A file or folder of the user's that the sandbox let it read,
            // other than what Windows itself opens to every less-privileged
            // AppContainer (the user's own fonts folder, for one).
            guard lowered.hasPrefix(profile + "\\"), event[2] == "ok" || event[2].isEmpty else { continue }
            let openedByWindows = AccessList.open(path, write: false).map { handle -> Bool in
                defer { CloseHandle(handle) }
                return AccessList.allows(handle, mask: AccessList.read, toAnyOf: [SecurityIdentifier.allRestrictedApplicationPackages])
            } ?? false
            if openedByWindows { windowsOpens.append(entry) } else { userFiles.append(entry) }
        }
        return (process.terminationStatus, log, Imported(
            volume: object["volume"] as? Double ?? 0, outside: outside, outsideUserFiles: userFiles, openedByWindows: windowsOpens,
            registry: registry))
    }

    // MARK: A build through the FIFO

    struct Built {
        var status: Int32
        var log: String
        var workerOpenedTheFIFO: Bool
        var result: [String: Any]?
        var seen: [String: Any]?
        var brepHeader: String?
        var processesInJob: Int
    }

    /// An agent-written program, as LAD stages one. It also reports what it
    /// sees of the process it runs in.
    private static let program = """
        import json, os, sys, resource
        with open(os.path.join(os.environ["LAD_MODEL_OUTPUT"], "seen.json"), "w") as stream:
            json.dump({"executable": sys.executable, "prefix": sys.prefix, "base_prefix": sys.base_prefix,
                       "utf8_mode": sys.flags.utf8_mode, "fsize": resource.getrlimit(resource.RLIMIT_FSIZE),
                       "characters": [ord(character) for character in "\u{D8}\u{D7}"]}, stream)
        plate = cq.Workplane("XY").box(80, 50, 6).edges("|Z").fillet(4)
        result = plate.faces(">Z").workplane().rarray(60, 30, 2, 2).hole(6.5)
        """

    func buildThroughFIFO() throws -> Built {
        let output = try makeOutput("build")
        // EngineService.prepareBuildWorker: the FIFO, the lease as standard input, the error log.
        let fifo = output.appendingPathComponent("start").path
        XCTAssertEqual(WSUDarwin.mkfifo(fifo, 0o600), 0)
        let lease = output.appendingPathComponent(".lease").path
        let descriptor = WSUDarwin.open(lease, WSUDarwin.O_RDWR | WSUDarwin.O_CREAT, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        XCTAssertEqual(WSUDarwin.flock(descriptor, LOCK_EX | LOCK_NB), 0)
        defer { _ = WSUDarwin.close(descriptor) }
        let errors = output.appendingPathComponent("stderr.log")
        XCTAssertTrue(FileManager.default._wsuCreateFile(atPath: errors.path, contents: nil, attributes: [.posixPermissions: 0o600]))

        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = try sandboxArguments(output: output)
            + [interpreter.path, engine.appendingPathComponent("worker.py").path, "--await-build", fifo, "--output", output.path]
        process.environment = try workerEnvironment(output)
        process.currentDirectoryURL = output
        process.standardInput = FileHandle(_wsuFileDescriptor: WSUDarwin.fcntl(descriptor, F_DUPFD_CLOEXEC, 3), closeOnDealloc: true)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = try FileHandle(forWritingTo: errors)
        try process.run()
        defer { process.terminate() }

        // EngineService.run: the request is staged in the folder, then the options go to the FIFO.
        let request: [String: Any] = [
            "title": "Plate, 80 \u{D7} 50 mm", "summary": "A filleted plate with four \u{D8}6.5 holes.", "units": "mm", "script": Self.program,
        ]
        try JSONSerialization.data(withJSONObject: request).write(to: output.appendingPathComponent("request.json"))
        var writer: Int32 = -1
        let deadline = Date().addingTimeInterval(600)
        while process.isRunning, Date() < deadline {
            writer = WSUDarwin.open(fifo, WSUDarwin.O_WRONLY | O_NONBLOCK)
            if writer >= 0 || WSUDarwin.errno != WSUDarwin.ENXIO { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        var processes = 0
        if writer >= 0 {
            let options = Array("{\"threads\": 2, \"deferStep\": true, \"verifyLater\": true}".utf8)
            XCTAssertEqual(WSUDarwin.write(writer, options, options.count), options.count)
            XCTAssertEqual(WSUDarwin.close(writer), 0)
            if let job = process.session?.job {
                var accounting = JOBOBJECT_BASIC_ACCOUNTING_INFORMATION()
                if QueryInformationJobObject(
                    job, JobObjectBasicAccountingInformation, &accounting, DWORD(MemoryLayout<JOBOBJECT_BASIC_ACCOUNTING_INFORMATION>.size), nil) {
                    processes = Int(accounting.TotalProcesses)
                }
            }
            waitForExit(process, seconds: 600)
        } else {
            process.terminate()
            process.waitUntilExit()
        }
        let log = (try? String(contentsOf: errors, encoding: .utf8)) ?? ""
        func json(_ name: String) -> [String: Any]? {
            (try? Data(contentsOf: output.appendingPathComponent(name))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        let brep = (try? Data(contentsOf: output.appendingPathComponent("model.brep"))).map { String(decoding: $0.prefix(19), as: UTF8.self) }
        return Built(
            status: process.terminationStatus, log: log, workerOpenedTheFIFO: writer >= 0, result: json("result.json"), seen: json("seen.json"),
            brepHeader: brep, processesInJob: processes)
    }
}
