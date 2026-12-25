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

/// LAD's worker as LAD starts it since its profile keeps the lease, FIFOs and
/// the folder's mode from a program, and its worker and the app tell each
/// other where they stand through FIFOs: Docs/process-and-sandbox.md, "Kept
/// from the child" and "What the child asks for". On LAD's runtime, with
/// LAD's engine and profile, as `LADWorkerSandboxTests`; it skips as that does.
final class LADEngineSandboxTests: XCTestCase {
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

    private func status(_ url: URL) -> WSUDarwin.stat? {
        var information = WSUDarwin.stat()
        return WSUDarwin.lstat(Probe.windows(url), &information) == 0 ? information : nil
    }

    /// What must hold of a build folder once its launch is over, whatever the program did.
    private func assertTheFolderIsTheAppsAsItWas(_ build: LADWorker.BuildFolder, file: StaticString = #filePath, line: UInt = #line) throws {
        let lease = build.folder.appendingPathComponent(".lad-build-lease")
        XCTAssertEqual(try Data(contentsOf: lease), LADWorker.leaseContents, file: file, line: line)
        let information = try XCTUnwrap(status(lease), file: file, line: line)
        XCTAssertEqual(information.st_mode & S_IFMT, S_IFREG, file: file, line: line)
        XCTAssertEqual(information.st_uid, getuid(), file: file, line: line)
        XCTAssertEqual(information.st_nlink, 1, file: file, line: line)
        // What LAD asks of a folder before it removes it: its own, and private.
        let folder = try XCTUnwrap(status(build.folder), file: file, line: line)
        XCTAssertEqual(folder.st_uid, getuid(), file: file, line: line)
        XCTAssertEqual(folder.st_mode & 0o777, 0o700, String(folder.st_mode, radix: 8), file: file, line: line)
        XCTAssertEqual(Probe.accessList(Probe.windows(build.folder)), build.listAtFirst, "the folder's list is not as it was", file: file, line: line)
        let attributes = Probe.windows(build.folder).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        XCTAssertEqual(attributes & DWORD(FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_SYSTEM), 0, file: file, line: line)
        // The FIFO the worker left as it started the program is there, and a FIFO to the app.
        let marker = try XCTUnwrap(status(build.folder.appendingPathComponent(".program")), "the worker left no .program", file: file, line: line)
        XCTAssertEqual(marker.st_mode & S_IFMT, S_IFIFO, file: file, line: line)
    }

    func testAColdBuildOfTheMountingBracket() throws {
        let build = try worker.makeBuildFolder("cold")
        defer { build.close() }
        let request = build.folder.appendingPathComponent("request.json")
        try JSONSerialization.data(withJSONObject: worker.bracketRequest()).write(to: request, options: .atomic)
        // As EngineService.run starts a build that is not deferred: it writes the STEP too.
        let process = try worker.engineProcess(in: build, arguments: ["--request", request.path, "--output", build.folder.path, "--threads", "2"])
        try process.run()
        worker.wait(process, seconds: 900)
        let log = worker.log(build)
        XCTAssertEqual(process.terminationReason, .exit, log)
        XCTAssertEqual(process.terminationStatus, 0, log)
        let result = try XCTUnwrap(worker.json(build, "result.json"), log)
        XCTAssertGreaterThanOrEqual(result["solids"] as? Int ?? 0, 1, "\(result.keys.sorted())")
        // The paths it reports are the app's own, as text.
        let folderPath = "/" + Probe.windows(build.folder).replacingOccurrences(of: "\\", with: "/")
        XCTAssertEqual((result["brepPath"] as? String)?.lowercased(), (folderPath + "/model.brep").lowercased())
        XCTAssertEqual((result["stepPath"] as? String)?.lowercased(), (folderPath + "/model.step").lowercased())
        XCTAssertEqual(worker.header(build, "model.brep", 19), "DBRep_DrawableShape", log)
        XCTAssertEqual(worker.header(build, "model.step", 13), "ISO-10303-21;", log)
        try assertTheFolderIsTheAppsAsItWas(build)
        build.close()
        XCTAssertNoThrow(try FileManager.default.removeItem(at: build.folder))
    }

    func testAPreparedWorkerHandsOverItsCopiesAndTakesItsBuildThroughFIFOs() throws {
        // An input to import: a STEP file, which a build writes.
        let step = try worker.buildSTEP()

        // EngineService.prepareBuildWorker: the FIFO is open for reading and
        // writing before the worker starts, which loads the CAD runtime and
        // then reads its build from it.
        let build = try worker.makeBuildFolder("prepared")
        defer { build.close() }
        let start = build.folder.appendingPathComponent("start")
        XCTAssertEqual(WSUDarwin.mkfifo(start.path, 0o600), 0, "errno \(WSUDarwin.errno)")
        let opened = WSUDarwin.open(start.path, WSUDarwin.O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(opened, 0, "errno \(WSUDarwin.errno)")
        // The app keeps its end as a file handle, and writes through the handle's descriptor.
        let handOverFile = FileHandle(_wsuFileDescriptor: opened, closeOnDealloc: true)
        defer { try? _wsuClose(handOverFile) }
        let handOver = _wsuFileDescriptor(of: handOverFile)
        let process = try worker.engineProcess(in: build, arguments: ["--await-build", start.path, "--output", build.folder.path])
        try process.run()
        defer { process.terminate() }

        // EngineService.run, later: the input and the request are staged, the
        // FIFO for the copies is made (ValidatedInputCopies.awaitHandOver),
        // and the options are written, whether or not the worker is reading yet.
        try step.write(to: build.folder.appendingPathComponent("input-000.step"), options: .atomic)
        let request: [String: Any] = [
            "units": "mm", "script": "result = imported_assets['part']",
            "inputAssets": [["id": "part", "name": "part.step", "format": "step", "path": "input-000.step"]],
        ]
        try JSONSerialization.data(withJSONObject: request).write(to: build.folder.appendingPathComponent("request.json"), options: .atomic)
        let inputs = build.folder.appendingPathComponent("inputs")
        XCTAssertEqual(WSUDarwin.mkfifo(inputs.path, 0o600), 0, "errno \(WSUDarwin.errno)")
        let options = Array("{\"threads\": 2, \"deferStep\": true, \"verifyLater\": true}\n".utf8)
        XCTAssertEqual(WSUDarwin.write(handOver, options, options.count), options.count, "errno \(WSUDarwin.errno)")

        // ValidatedInputCopies.keep: the open fails until the worker has the FIFO open.
        var writer: Int32 = -1
        let deadline = Date().addingTimeInterval(900)
        while process.isRunning, Date() < deadline {
            writer = WSUDarwin.open(inputs.path, WSUDarwin.O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            if writer >= 0 || WSUDarwin.errno != WSUDarwin.ENXIO { break }
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTAssertGreaterThanOrEqual(writer, 0, "the worker never opened the FIFO: errno \(WSUDarwin.errno)\n\(worker.log(build))")
        XCTAssertEqual(WSUDarwin.close(writer), 0)
        // The worker has written its copy, and the program has not started:
        // it does not start while the FIFO is there.
        XCTAssertEqual(worker.header(build, "input-000.validated.brep", 19), "DBRep_DrawableShape")
        let marker = build.folder.appendingPathComponent(".program")
        XCTAssertNil(status(marker), "the program started before the copies were taken")
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertNil(status(marker), "the program started while the FIFO was there")
        XCTAssertTrue(process.isRunning)
        // The copy is taken out of the program's reach, then the FIFO removed.
        try FileManager.default.moveItem(at: build.folder.appendingPathComponent("input-000.validated.brep"), to: worker.root.appendingPathComponent("kept.brep"))
        XCTAssertEqual(WSUDarwin.unlink(inputs.path), 0, "errno \(WSUDarwin.errno)")

        worker.wait(process, seconds: 900)
        let log = worker.log(build)
        XCTAssertEqual(process.terminationReason, .exit, log)
        XCTAssertEqual(process.terminationStatus, 0, log)
        let result = try XCTUnwrap(worker.json(build, "result.json"), log)
        XCTAssertEqual(result["solids"] as? Int, 1, log)
        XCTAssertEqual(worker.header(build, "model.brep", 19), "DBRep_DrawableShape", log)
        try assertTheFolderIsTheAppsAsItWas(build)

        // A later build is staged the copy that was kept, and uses it: no FIFO, nothing to hand over.
        let again = try worker.makeBuildFolder("again")
        defer { again.close() }
        try step.write(to: again.folder.appendingPathComponent("input-000.step"), options: .atomic)
        try FileManager.default.copyItem(at: worker.root.appendingPathComponent("kept.brep"), to: again.folder.appendingPathComponent("input-000.validated.brep"))
        var staged = request
        staged["inputAssets"] = [["id": "part", "name": "part.step", "format": "step", "path": "input-000.step", "validatedBREP": "input-000.validated.brep"]]
        let secondRequest = again.folder.appendingPathComponent("request.json")
        try JSONSerialization.data(withJSONObject: staged).write(to: secondRequest, options: .atomic)
        let second = try worker.engineProcess(in: again, arguments: ["--request", secondRequest.path, "--output", again.folder.path, "--threads", "2", "--defer-step"])
        try second.run()
        worker.wait(second, seconds: 900)
        XCTAssertEqual(second.terminationStatus, 0, worker.log(again))
        XCTAssertEqual(worker.json(again, "result.json")?["solids"] as? Int, 1, worker.log(again))
        XCTAssertNil(status(again.folder.appendingPathComponent("inputs")))
    }

    func testTheNativeWorkerAnswersARequestMadeAfterItStarted() throws {
        // CADNativeServer: the worker may write its scratch root, which holds
        // its own scratch folder and the folder of every request, each with
        // its lease; requests are lines on its standard input.
        let root = try worker.makeBuildFolder("native")
        defer { root.close() }
        let scratch = try worker.makeBuildFolder("native/LAD-build-scratch")
        defer { scratch.close() }
        let process = try worker.engineProcess(in: scratch, output: root.folder, arguments: ["--serve"])
        let requests = Pipe(), replies = Pipe()
        process.standardInput = requests
        process.standardOutput = replies
        try process.run()
        defer { process.terminate() }

        // A request's folder is made while the worker runs.
        let request = try worker.makeBuildFolder("native/LAD-build-request")
        defer { request.close() }
        try JSONSerialization.data(withJSONObject: ["operation": "runtime"]).write(to: request.folder.appendingPathComponent("request.json"), options: .atomic)
        // Paths as the app writes them into JSON: a Mac app's form.
        func appForm(_ url: URL) -> String { "/" + Probe.windows(url).replacingOccurrences(of: "\\", with: "/") }
        let message: [String: Any] = [
            "id": 1, "request": appForm(request.folder.appendingPathComponent("request.json")), "output": appForm(request.folder), "threads": 1,
        ]
        try requests.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: message) + Data([0x0A]))
        // Read here; a worker that never answers is ended, which ends the read.
        let giveUp = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 900, execute: giveUp)
        var reply = Data()
        while !reply.contains(0x0A) {
            let data = replies.fileHandleForReading.availableData
            if data.isEmpty { break }
            reply.append(data)
        }
        giveUp.cancel()
        let log = worker.log(scratch)
        let answer = try XCTUnwrap(JSONSerialization.jsonObject(with: reply) as? [String: Any], log + String(decoding: reply, as: UTF8.self))
        XCTAssertEqual(answer["id"] as? Int, 1, log)
        XCTAssertEqual(answer["status"] as? String, "complete", "\(answer)\n\(log)")
        let result = try XCTUnwrap(worker.json(request, "result.json"), log)
        let runtime = try XCTUnwrap(result["runtime"] as? [String: Any], "\(result)")
        XCTAssertEqual((runtime["python"] as? String)?.hasPrefix("3."), true, "\(runtime)")
        XCTAssertNotNil(runtime["cadquery"], "\(runtime)")
        // The leases are as the app made them, the one made after the launch too.
        for build in [root, scratch, request] {
            XCTAssertEqual(try Data(contentsOf: build.folder.appendingPathComponent(".lad-build-lease")), LADWorker.leaseContents)
        }
        // The loop ends when the app closes the worker's input.
        try requests.fileHandleForWriting.close()
        worker.wait(process, seconds: 60)
        XCTAssertEqual(process.terminationReason, .exit, log)
        XCTAssertEqual(process.terminationStatus, 0, log)
    }

    func testTheAppCanRemoveWhateverAProgramLeft() throws {
        // What a program can leave that an ordinary removal stumbles over on
        // Windows: read-only and hidden items, a tree deeper than a path can
        // name, names Win32 cannot spell, a data stream, many names for one file.
        let script = """
            import ctypes, os
            output = os.environ["LAD_MODEL_OUTPUT"].replace("/", "\\\\")
            exact = "\\\\\\\\?\\\\" + output
            kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
            os.mkdir(exact + "\\\\locked")
            open(exact + "\\\\locked\\\\file", "w").close()
            os.chmod(exact + "\\\\locked\\\\file", 0o400)
            os.chmod(exact + "\\\\locked", 0o500)
            os.mkdir(exact + "\\\\hidden")
            kernel32.SetFileAttributesW(exact + "\\\\hidden", 2 | 4 | 1)
            deep = exact
            for level in range(40):
                deep += "\\\\" + "d" * 30
                os.mkdir(deep)
            open(deep + "\\\\leaf", "w").close()
            os.chmod(deep + "\\\\leaf", 0o400)
            for name in ("ends in a dot.", "ends in a space ", "NUL", "CON.txt", "COM1"):
                open(exact + "\\\\" + name, "w").close()
            with open(exact + "\\\\streams:kept", "w") as stream:
                stream.write("x" * 4096)
            for number in range(40):
                os.link(exact + "\\\\streams", exact + "\\\\name-" + str(number))
            result = cq.Workplane("XY").box(1, 2, 3)
            """
        let (build, process, log) = try runProgram(script, in: "leftovers")
        XCTAssertEqual(process.terminationStatus, 0, log)
        XCTAssertEqual(worker.json(build, "result.json")?["solids"] as? Int, 1, log)
        try assertTheFolderIsTheAppsAsItWas(build)
        build.close()
        XCTAssertTrue(LADWorker.remove(build.folder), "the folder could not be removed")
        XCTAssertNil(status(build.folder))
    }

    /// Runs a program in a cold worker and gives how it ended.
    private func runProgram(_ script: String, in name: String) throws -> (build: LADWorker.BuildFolder, process: FoundationCompat.Process, log: String) {
        let build = try worker.makeBuildFolder(name)
        let request = build.folder.appendingPathComponent("request.json")
        try JSONSerialization.data(withJSONObject: ["units": "mm", "script": script]).write(to: request, options: .atomic)
        let process = try worker.engineProcess(
            in: build, arguments: ["--request", request.path, "--output", build.folder.path, "--threads", "2", "--defer-step"])
        try process.run()
        worker.wait(process, seconds: 900)
        return (build, process, worker.log(build))
    }

    func testANativeCrashInAProgramIsItsSignalAndLeavesTheProgramsLine() throws {
        // As the CAD kernel crashes: in native code, under a call the program made.
        let script = "import faulthandler\n\ndef post():\n    faulthandler._read_null()\n\npost()\nresult = None\n"
        let (build, process, log) = try runProgram(script, in: "crash")
        defer { build.close() }
        XCTAssertEqual(process.terminationReason, .uncaughtSignal, log)
        XCTAssertEqual(process.terminationStatus, WSUDarwin.SIGSEGV, log)
        XCTAssertEqual(LADWorker.crashLine(in: log), 4, log)
        try assertTheFolderIsTheAppsAsItWas(build)
    }

    func testAnAbortInAProgramIsSIGABRT() throws {
        // A fast failure leaves a report with Windows' error reporting, as a crash leaves one on a Mac.
        guard ProcessInfo.processInfo.environment["WSU_LAD_TEST_ABORT"] == "1" else {
            throw XCTSkip("WSU_LAD_TEST_ABORT=1 runs the test that aborts a process, which leaves a report with Windows")
        }
        let (build, process, log) = try runProgram("import os\n\nos.abort()\nresult = None\n", in: "abort")
        defer { build.close() }
        XCTAssertEqual(process.terminationReason, .uncaughtSignal, log)
        XCTAssertEqual(process.terminationStatus, WSUDarwin.SIGABRT, log)
        XCTAssertEqual(LADWorker.crashLine(in: log), 3, log)
    }

    func testAProgramCannotTouchWhatTheProfileKeepsFromIt() throws {
        let script = """
            import ctypes, json, os
            from pathlib import Path
            output = os.environ["LAD_MODEL_OUTPUT"]
            lease, marker, new = (os.path.join(output, name) for name in (".lad-build-lease", ".program", "new"))
            def attempt(body):
                try:
                    body()
                    return "done"
                except OSError as error:
                    return type(error).__name__ + " " + str(error.winerror or error.errno)
                except Exception as error:
                    return type(error).__name__
            def fresh():
                open(new, "wb").close()
                return new
            def win32(call, *arguments):
                if not call(*arguments):
                    raise ctypes.WinError(ctypes.get_last_error())
            kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
            def no_list(path):
                code = ctypes.WinDLL("advapi32").SetNamedSecurityInfoW(path, 1, 4, None, None, None, None)
                if code:
                    raise ctypes.WinError(code)
            outcomes = {
                "lease read": attempt(lambda: open(lease, "rb").read()),
                "lease write": attempt(lambda: open(lease, "wb").write(b"x")),
                "lease append": attempt(lambda: open(lease, "ab").write(b"x")),
                "lease update": attempt(lambda: open(lease, "r+b").write(b"x")),
                "lease remove": attempt(lambda: os.remove(lease)),
                "lease rename": attempt(lambda: os.rename(lease, lease + ".moved")),
                "lease replace": attempt(lambda: os.replace(fresh(), lease)),
                "lease link": attempt(lambda: os.link(lease, os.path.join(output, "linked"))),
                "lease chmod": attempt(lambda: os.chmod(lease, 0o400)),
                "lease times": attempt(lambda: os.utime(lease, (0, 0))),
                "lease list": attempt(lambda: no_list(lease)),
                "folder chmod": attempt(lambda: os.chmod(output, 0o500)),
                "folder hide": attempt(lambda: win32(kernel32.SetFileAttributesW, output, 2)),
                "folder times": attempt(lambda: os.utime(output, (0, 0))),
                "folder list": attempt(lambda: no_list(output)),
                "fifo seen": Path(marker).is_fifo(),
                "fifo remove": attempt(lambda: os.remove(marker)),
                "fifo rename": attempt(lambda: os.rename(marker, marker + ".moved")),
                "fifo replace": attempt(lambda: os.replace(fresh(), marker)),
                "fifo write": attempt(lambda: open(marker, "wb").write(b"x")),
                "fifo again": attempt(lambda: os.mkfifo(marker)),
                "fifo outside": attempt(lambda: os.mkfifo(os.path.join(os.path.dirname(output), "escaped"))),
                "fifo of its own": attempt(lambda: os.mkfifo(os.path.join(output, "mine"))),
                "fifo of its own remove": attempt(lambda: os.remove(os.path.join(output, "mine"))),
                "link": attempt(lambda: os.symlink(output, os.path.join(output, "link"), target_is_directory=True)),
                "inside": attempt(lambda: (os.mkdir(os.path.join(output, "sub")), os.chmod(os.path.join(output, "sub"), 0o500))),
            }
            with open(os.path.join(output, "tamper.json"), "w") as stream:
                json.dump(outcomes, stream)
            result = cq.Workplane("XY").box(1, 2, 3)
            """
        let (build, process, log) = try runProgram(script, in: "tamper")
        defer { build.close() }
        XCTAssertEqual(process.terminationStatus, 0, log)
        let outcomes = try XCTUnwrap(worker.json(build, "tamper.json"), log)
        // It may read the lease, see the FIFO, and do as it likes with what is its own.
        XCTAssertEqual(outcomes["lease read"] as? String, "done")
        XCTAssertEqual(outcomes["fifo seen"] as? Bool, true)
        XCTAssertEqual(outcomes["inside"] as? String, "done")
        // A FIFO is made for it where it may write, and nowhere else, and is not its to take back.
        XCTAssertEqual(outcomes["fifo again"] as? String, "FileExistsError \(WSUDarwin.EEXIST)")
        XCTAssertEqual(outcomes["fifo outside"] as? String, "PermissionError \(WSUDarwin.EPERM)")
        XCTAssertEqual(outcomes["fifo of its own"] as? String, "done")
        XCTAssertFalse(FileManager.default.fileExists(atPath: worker.root.appendingPathComponent("escaped").path))
        // Everything else is refused.
        let refused = outcomes.keys.filter { !["lease read", "fifo seen", "inside", "fifo again", "fifo outside", "fifo of its own"].contains($0) }
        XCTAssertEqual(refused.count, 20)
        for name in refused.sorted() {
            let outcome = outcomes[name] as? String ?? ""
            XCTAssertTrue(outcome.hasPrefix("PermissionError") || (name == "link" && outcome.hasPrefix("OSError")), "\(name): \(outcome)")
        }
        for left in [".lad-build-lease.moved", "linked", "link", ".program.moved"] {
            XCTAssertNil(status(build.folder.appendingPathComponent(left)), left)
        }
        XCTAssertEqual(status(build.folder.appendingPathComponent("mine")).map { $0.st_mode & S_IFMT }, S_IFIFO)
        XCTAssertEqual(worker.json(build, "result.json")?["solids"] as? Int, 1, log)
        try assertTheFolderIsTheAppsAsItWas(build)
        // The folder is the app's to remove, with everything the program left
        // in it: a folder it made read-only among it, which an ordinary removal refuses.
        build.close()
        XCTAssertTrue(LADWorker.remove(build.folder))
        XCTAssertNil(status(build.folder))
    }
}

extension LADWorker {
    /// What `EngineBuildArtifacts` writes into a build folder's lease.
    static let leaseContents = Data("LAD CAD scratch directory v1\n".utf8)

    /// A build folder as `EngineBuildArtifacts.create` makes one: private,
    /// with its lease, which the app holds locked.
    final class BuildFolder {
        let folder: URL
        let listAtFirst: String?
        private var lease: Int32

        init(folder: URL, lease: Int32) {
            self.folder = folder
            self.lease = lease
            listAtFirst = Probe.accessList(Probe.windows(folder))
        }

        /// Lets go of the lease, as the app does before it removes the folder.
        func close() {
            if lease >= 0 { _ = WSUDarwin.close(lease) }
            lease = -1
        }
    }

    func makeBuildFolder(_ name: String) throws -> BuildFolder {
        let folder = try makeOutput(name)
        let lease = folder.appendingPathComponent(".lad-build-lease").path
        let descriptor = WSUDarwin.open(lease, WSUDarwin.O_RDWR | WSUDarwin.O_CREAT | WSUDarwin.O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(WSUDarwin.errno)")
        XCTAssertEqual(WSUDarwin.flock(descriptor, LOCK_SH | LOCK_NB), 0)
        let contents = Array(Self.leaseContents)
        XCTAssertEqual(WSUDarwin.write(descriptor, contents, contents.count), contents.count)
        return BuildFolder(folder: folder, lease: descriptor)
    }

    /// `EngineProcessJob`, with the guard LAD's recipe gives it: the worker
    /// under LAD's profile, its standard input a lease of its own, its
    /// standard error appended to the folder's log, ended with the app.
    func engineProcess(in build: BuildFolder, output: URL? = nil, arguments: [String]) throws -> FoundationCompat.Process {
        let folder = build.folder
        let input = WSUDarwin.open(folder.appendingPathComponent(".lad-build-lease").path, WSUDarwin.O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(input, 0, "errno \(WSUDarwin.errno)")
        XCTAssertEqual(WSUDarwin.flock(input, LOCK_SH | LOCK_NB), 0)
        let log = WSUDarwin.open(folder.appendingPathComponent("stderr.log").path, WSUDarwin.O_WRONLY | WSUDarwin.O_APPEND | WSUDarwin.O_CREAT | O_CLOEXEC, 0o644)
        XCTAssertGreaterThanOrEqual(log, 0, "errno \(WSUDarwin.errno)")
        let errors = FileHandle(_wsuFileDescriptor: log, closeOnDealloc: true)
        _ = try? errors.seekToEnd()

        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = try sandboxArguments(output: output ?? folder) + [interpreter.path, engine.appendingPathComponent("worker.py").path] + arguments
        process._wsuEndsWithApp = true
        process.environment = try workerEnvironment(folder)
        process.currentDirectoryURL = folder
        process.standardInput = FileHandle(_wsuFileDescriptor: input, closeOnDealloc: true)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        return process
    }

    func wait(_ process: FoundationCompat.Process, seconds: Double) {
        let deadline = Date().addingTimeInterval(seconds)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }

    func log(_ build: BuildFolder) -> String {
        (try? String(contentsOf: build.folder.appendingPathComponent("stderr.log"), encoding: .utf8)) ?? ""
    }

    func json(_ build: BuildFolder, _ name: String) -> [String: Any]? {
        (try? Data(contentsOf: build.folder.appendingPathComponent(name))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// The first bytes of a file the worker wrote, as text.
    func header(_ build: BuildFolder, _ name: String, _ count: Int) -> String? {
        (try? Data(contentsOf: build.folder.appendingPathComponent(name))).map { String(decoding: $0.prefix(count), as: UTF8.self) }
    }

    /// The request that builds LAD's Mounting Bracket example: its selected revision's program.
    func bracketRequest() throws -> [String: Any] {
        let design = upstream.appendingPathComponent("Examples/Mounting Bracket.lad")
        func object(_ url: URL) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any], url.path)
        }
        let revision = try XCTUnwrap(object(design.appendingPathComponent("project.json"))["selectedRevisionID"] as? String)
        let folder = design.appendingPathComponent("revisions").appendingPathComponent(revision)
        let recipeName = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: folder.path).first { $0.hasPrefix("recipe-") })
        let recipe = try object(folder.appendingPathComponent(recipeName))
        let asset = try XCTUnwrap(recipe["scriptAsset"] as? String)
        let script = try String(contentsOf: design.appendingPathComponent("assets/sha256").appendingPathComponent(String(asset.prefix(2))).appendingPathComponent(asset), encoding: .utf8)
        let units = (recipe["model"] as? [String: Any])?["units"] as? String ?? "mm"
        return ["units": units, "script": script]
    }

    /// A STEP file as a build writes one: of a box.
    func buildSTEP() throws -> Data {
        let build = try makeBuildFolder("step")
        defer { build.close() }
        let request = build.folder.appendingPathComponent("request.json")
        try JSONSerialization.data(withJSONObject: ["units": "mm", "script": "result = cq.Solid.makeBox(10, 20, 30)"]).write(to: request, options: .atomic)
        let process = try engineProcess(in: build, arguments: ["--request", request.path, "--output", build.folder.path, "--threads", "2"])
        try process.run()
        wait(process, seconds: 900)
        XCTAssertEqual(process.terminationStatus, 0, log(build))
        return try Data(contentsOf: build.folder.appendingPathComponent("model.step"))
    }

    /// `EngineBuildArtifacts.remove`: what LAD does to delete an item whatever
    /// a program that has ended did to it, with the calls LAD makes.
    static func remove(_ item: URL) -> Bool {
        if (try? FileManager.default.removeItem(at: item)) != nil { return true }
        let root = Probe.windows(item)
        /// Whether `path` itself is a folder, after unlocking it.
        func unlock(_ path: String) -> Bool {
            var info = WSUDarwin.stat()
            guard WSUDarwin.lstat(path, &info) == 0 else { return false }
            if info.st_flags != 0 { WSUDarwin.lchflags(path, 0) }
            guard info.st_mode & S_IFMT == S_IFDIR else { return false }
            WSUDarwin.fchmodat(AT_FDCWD, path, 0o700, AT_SYMLINK_NOFOLLOW)
            return true
        }
        guard unlock(root) else { return WSUDarwin.unlink(root) == 0 }
        // Every folder found is moved up to the item itself, so no path grows.
        var folders = [root]
        while let folder = folders.popLast() {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
                let path = folder + "/" + name
                if unlock(path) {
                    let moved = root + "/" + UUID().uuidString
                    if WSUDarwin.rename(path, moved) == 0 { folders.append(moved) }
                } else {
                    WSUDarwin.unlink(path)
                }
            }
            if folder != root { WSUDarwin.rmdir(folder) }
        }
        return WSUDarwin.rmdir(root) == 0
    }

    /// The line of the program at which the process crashed, as LAD reads it
    /// from the worker's standard error (`EngineFailureDiagnostic.crashSite`):
    /// in the stack of the thread that crashed, the first frame of the program.
    static func crashLine(in log: String) -> Int? {
        var stacks = log[...]
        if let start = stacks.range(of: "Fatal Python error: ", options: .backwards) { stacks = stacks[start.upperBound...] }
        guard let start = stacks.range(of: "Current thread 0x", options: .backwards) else { return nil }
        stacks = stacks[start.upperBound...]
        if let end = stacks.range(of: "\n\n") { stacks = stacks[..<end.lowerBound] }
        guard stacks.contains("(most recent call first):"), let frame = stacks.range(of: "File \"<LAD model>\", line ") else { return nil }
        return Int(stacks[frame.upperBound...].prefix { $0.isNumber })
    }
}
