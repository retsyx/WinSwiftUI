@testable import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

/// LAD's own worker, on LAD's own CAD runtime, under LAD's own profile, as
/// LAD's `EngineService` starts it: Docs/process-and-sandbox.md, "Tests".
///
/// It needs what this package does not have: the runtime as LAD's installer
/// leaves it (work package 2.7; `Apps/LAD/Runtime/README.md`), and LAD's
/// engine. Set `WSU_LAD_RUNTIME` to the installed runtime, the folder that
/// holds `venv` and `python`, and `WSU_LAD_UPSTREAM` to LAD's checkout, whose
/// `Engine` folder is copied and never written. Without them the tests skip.
///
/// The runtime's folder is granted to the test's AppContainer for reading, as
/// LAD's would be; it should be a folder made for the test, and removed after.
final class LADWorkerSandboxTests: XCTestCase {
    private var worker: LADWorker!

    override func setUpWithError() throws {
        worker = try LADWorker()
    }

    override func tearDown() {
        worker?.tearDown()
    }

    func testImportingCadQueryUnderLADsProfile() throws {
        let (status, log, imported) = try worker.importCadQuery()
        XCTAssertEqual(status, 0, log)
        let events = try XCTUnwrap(imported, "the import wrote no report: \(log)")
        XCTAssertGreaterThan(events.volume, 5.99)
        // What it tried to open outside the locations the profile names. The
        // Windows directory is reachable to every less-privileged AppContainer.
        print("Opened outside the profile's locations while importing CadQuery:", events.outside)
        print("Registry keys opened while importing CadQuery:", events.registry)
        XCTAssertTrue(events.outsideUserFiles.isEmpty, "\(events.outsideUserFiles)")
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
        guard let runtime = environment["WSU_LAD_RUNTIME"], let upstream = environment["WSU_LAD_UPSTREAM"] else {
            throw XCTSkip("WSU_LAD_RUNTIME and WSU_LAD_UPSTREAM name LAD's installed runtime and LAD's checkout")
        }
        self.runtime = URL(fileURLWithPath: runtime)
        self.upstream = URL(fileURLWithPath: upstream)
        guard FileManager.default.fileExists(atPath: self.runtime.appendingPathComponent("venv/pyvenv.cfg").path) else {
            throw XCTSkip("\(runtime) is not a runtime LAD's installer made: it has no venv\\pyvenv.cfg")
        }
        identity = "WSU.Tests.\(UUID().uuidString.prefix(8))"
        Sandbox.identityName = identity
        root = try Probe.makeFolder("LADWorker")
        Sandbox.setJournalFolder(root.appendingPathComponent("grants"))
        // LAD's engine as the app carries it: a copy, read only to the worker.
        engine = root.appendingPathComponent("Engine")
        try FileManager.default.copyItem(at: self.upstream.appendingPathComponent("Engine"), to: engine)
    }

    func tearDown() {
        Sandbox.setJournalFolder(nil)
        try? FileManager.default.removeItem(at: root)
        Sandbox.removeProfile(named: identity)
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

    // MARK: Importing CadQuery

    struct Imported {
        var volume: Double
        /// Paths opened, listed or loaded outside the profile's locations.
        var outside: [String]
        /// Of those, the ones in the user's folders.
        var outsideUserFiles: [String]
        var registry: [String]
    }

    private static let importScript = """
        import json, os, sys
        events = []
        def hook(event, arguments):
            if event == "open" and arguments and not isinstance(arguments[0], int) and arguments[0] is not None:
                events.append(["open", os.fsdecode(arguments[0])])
            elif event in ("os.listdir", "os.scandir", "glob.glob", "os.add_dll_directory", "ctypes.dlopen") and arguments:
                events.append([event, str(arguments[0])])
            elif event.startswith("winreg.") and event in ("winreg.OpenKey", "winreg.CreateKey", "winreg.ConnectRegistry"):
                events.append([event, repr(arguments)])
        sys.addaudithook(hook)
        import cadquery, OCP, numpy
        volume = cadquery.Workplane("XY").box(1, 2, 3).val().Volume()
        with open(sys.argv[1], "w", encoding="utf-8") as stream:
            json.dump({"volume": volume, "events": events}, stream)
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
        let windows = (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows").lowercased()
        let profile = FileManager.default.homeDirectoryForCurrentUser.path.replacingOccurrences(of: "/", with: "\\").lowercased()
        var outside: [String] = []
        var registry: [String] = []
        for event in events where event.count == 2 {
            if event[0].hasPrefix("winreg.") {
                registry.append(event[1])
                continue
            }
            let path = event[1].replacingOccurrences(of: "/", with: "\\")
            let absolute = path.count > 2 && Array(path)[1] == ":"
            let lowered = path.lowercased()
            guard absolute, !inside.contains(where: { lowered == $0 || lowered.hasPrefix($0 + "\\") }) else { continue }
            if !outside.contains(event[0] + " " + path) { outside.append(event[0] + " " + path) }
            _ = windows
        }
        let userFiles = outside.filter { $0.lowercased().contains(profile) }
        return (process.terminationStatus, log, Imported(
            volume: object["volume"] as? Double ?? 0, outside: outside, outsideUserFiles: userFiles, registry: registry))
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
