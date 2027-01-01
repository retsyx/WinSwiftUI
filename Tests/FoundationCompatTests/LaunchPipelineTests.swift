@testable import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

/// The launch pipeline, one step at a time and without starting anything
/// (but for the quoting of arguments, which a real child is asked about):
/// Docs/process-and-sandbox.md, "The launch pipeline".
final class LaunchPipelineTests: XCTestCase {
    private let system = "C:\\Windows\\System32"

    /// A resolver over files that exist only in the test.
    private func context(
        files: [String: [UInt8]], configured: [String: String] = [:], search: [String] = [], withoutExecuteBit: Set<String> = []
    ) -> ProcessLaunch.Context {
        let known = Dictionary(uniqueKeysWithValues: files.map { ($0.key.lowercased(), $0.value) })
        return ProcessLaunch.Context(
            systemDirectory: system, configured: configured, searchDirectories: search,
            isFile: { known[$0.lowercased()] != nil }, head: { known[$0.lowercased()] ?? [] },
            hasExecuteBit: { !withoutExecuteBit.contains($0) })
    }

    private let program: [UInt8] = [0x4D, 0x5A, 0x90, 0x00]
    private func script(_ firstLine: String) -> [UInt8] { Array((firstLine + "\necho hello\n").utf8) }

    private func failureCode(_ body: () throws -> Void) -> Int32? {
        do {
            try body()
            return nil
        } catch let failure as LaunchFailure {
            return failure.code
        } catch {
            return -1
        }
    }

    // MARK: Paths

    func testPOSIXDriveFormBecomesAWindowsPath() {
        XCTAssertEqual(_wsuWindowsPath("/c/Users/me/bin"), "C:/Users/me/bin")
        XCTAssertEqual(_wsuWindowsPath("/d"), "D:/")
        XCTAssertEqual(_wsuWindowsPath("/c/"), "C:/")
        // Everything else is left as it is.
        XCTAssertEqual(_wsuWindowsPath("C:/Users/me"), "C:/Users/me")
        XCTAssertEqual(_wsuWindowsPath("C:\\Users\\me"), "C:\\Users\\me")
        XCTAssertEqual(_wsuWindowsPath("/usr/bin/tar"), "/usr/bin/tar")
        XCTAssertEqual(_wsuWindowsPath("/C:/Users/me"), "C:/Users/me")
        XCTAssertEqual(_wsuWindowsPath("relative/x"), "relative/x")
        XCTAssertEqual(_wsuWindowsPath(""), "")
    }

    func testAWindowsPathInPOSIXDriveForm() {
        XCTAssertEqual(_wsuPOSIXPath("C:\\Users\\me\\bin"), "/c/Users/me/bin")
        XCTAssertEqual(_wsuPOSIXPath("C:/Users/me/"), "/c/Users/me")
        XCTAssertEqual(_wsuPOSIXPath("D:\\"), "/d")
        XCTAssertEqual(_wsuPOSIXPath("/C:/Users/me"), "/c/Users/me")
        XCTAssertEqual(_wsuWindowsPath(_wsuPOSIXPath("C:\\Program Files\\Git\\bin")), "C:/Program Files/Git/bin")
    }

    func testSearchPathIsPresentedWithColons() {
        let presented = SearchPath.posix(fromWindows: "C:\\Windows\\System32;C:\\Program Files\\Git\\cmd;relative;\"D:\\quoted dir\";")
        XCTAssertEqual(presented, "/c/Windows/System32:/c/Program Files/Git/cmd:/d/quoted dir")
        XCTAssertFalse(presented.split(separator: ":").contains { !$0.hasPrefix("/") })
    }

    func testAPathWrittenByAMacAppIsTakenApartAgain() {
        // What LAD builds: a URL's path, the PATH it was shown, and Mac directories.
        let written = "C:/Users/me/tools:/c/Windows/System32:/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin:C:/Users/me/.local/bin"
        XCTAssertEqual(
            SearchPath.entries(ofPOSIX: written),
            ["C:/Users/me/tools", "/c/Windows/System32", "/usr/bin", "/bin", "/opt/homebrew/bin", "/usr/local/bin", "C:/Users/me/.local/bin"])
        XCTAssertEqual(
            SearchPath.windowsDirectories(ofPOSIX: written, systemDirectory: system),
            ["C:\\Users\\me\\tools", "C:\\Windows\\System32", "C:\\Users\\me\\.local\\bin"])
        XCTAssertEqual(SearchPath.windowsDirectories(ofPOSIX: "/usr/bin:/bin", systemDirectory: system), [system])
        XCTAssertEqual(SearchPath.windowsDirectories(ofPOSIX: "/opt/homebrew/bin", systemDirectory: system), [])
    }

    // MARK: Step 1, virtual executables

    func testTarStandsForTheSystemsTar() throws {
        let resolved = try ProcessLaunch.resolve("/usr/bin/tar", context: context(files: [system + "\\tar.exe": program]))
        XCTAssertEqual(resolved, ProcessLaunch.Resolution(program: system + "\\tar.exe"))
    }

    func testSandboxExecIsASwitchNotAProgram() throws {
        XCTAssertTrue(try ProcessLaunch.resolve("/usr/bin/sandbox-exec", context: context(files: [:])).isSandbox)
    }

    func testAnUnknownSystemPathIsNotThere() {
        for path in ["/bin/sh", "/usr/bin/env", "/usr/bin/unzip", "/opt/homebrew/bin/codex"] {
            XCTAssertEqual(failureCode { _ = try ProcessLaunch.resolve(path, context: context(files: [:])) }, WSUDarwin.ENOENT, path)
        }
    }

    func testConfiguredEntriesAddToTheTable() throws {
        let configured = ProcessLaunch.configuredVirtualExecutables("/bin/sh=C:\\Git\\bin\\sh.exe; /usr/bin/python3 = C:/Python/python.exe;nonsense;relative=x")
        XCTAssertEqual(configured, ["/bin/sh": "C:\\Git\\bin\\sh.exe", "/usr/bin/python3": "C:\\Python\\python.exe"])
        let files = ["C:\\Git\\bin\\sh.exe": program]
        XCTAssertEqual(
            try ProcessLaunch.resolve("/bin/sh", context: context(files: files, configured: configured)).program, "C:\\Git\\bin\\sh.exe")
        // An entry whose target is missing is as good as no entry.
        XCTAssertEqual(
            failureCode { _ = try ProcessLaunch.resolve("/usr/bin/python3", context: self.context(files: files, configured: configured)) },
            WSUDarwin.ENOENT)
        XCTAssertEqual(ProcessLaunch.configuredVirtualExecutables(nil), [:])
    }

    func testAConfiguredEntryMustBeAProgram() {
        // A batch file, which Windows would run through cmd.exe, and a
        // script: neither begins as a program does, and neither is started.
        let files = [
            "C:\\npm\\claude.cmd": Array("@echo off\r\nnode cli.js %*\r\n".utf8), "C:\\tools\\run.bat": Array("echo hello\r\n".utf8),
            "C:\\tools\\script": script("#!/bin/sh"), "C:\\Git\\bin\\sh.exe": program,
        ]
        let configured = ProcessLaunch.configuredVirtualExecutables(
            "/usr/local/bin/claude=C:\\npm\\claude.cmd;/usr/local/bin/run=C:\\tools\\run.bat;/usr/local/bin/script=C:\\tools\\script;/bin/sh=C:\\Git\\bin\\sh.exe")
        for path in ["/usr/local/bin/claude", "/usr/local/bin/run", "/usr/local/bin/script"] {
            XCTAssertEqual(
                failureCode { _ = try ProcessLaunch.resolve(path, context: self.context(files: files, configured: configured)) },
                WSUDarwin.ENOEXEC, path)
        }
        XCTAssertEqual(try ProcessLaunch.resolve("/bin/sh", context: context(files: files, configured: configured)).program, "C:\\Git\\bin\\sh.exe")
    }

    func testTextIsScannedScalarByScalar() {
        // A delimiter followed by a combining scalar is a delimiter still,
        // and a scalar that is another spelling of one is not one.
        let mark = "\u{301}"
        XCTAssertEqual(
            ProcessLaunch.configuredVirtualExecutables("/bin/a=C:\\x\\a.exe;\(mark)/bin/b=C:\\x\\b.exe;/bin/c=\(mark)C:/x/\(mark)c.exe\u{37E}d"),
            ["/bin/a": "C:\\x\\a.exe", "/bin/c": "\(mark)C:\\x\\\(mark)c.exe\u{37E}d"])
        XCTAssertEqual(ProcessLaunch.searchDirectories(childEnvironment: ["PATH": "C:\\a;\(mark)b\u{37E}c;\"C:\\d\""], parent: [:]), ["C:\\a", "\(mark)b\u{37E}c", "C:\\d"])
        XCTAssertEqual(SearchPath.entries(ofPOSIX: "/c/a:\(mark)b:/\(mark)c").map { Array($0.unicodeScalars) }, ["/c/a", "\(mark)b", "/\(mark)c"].map { Array($0.unicodeScalars) })
        XCTAssertEqual(
            SearchPath.windowsDirectories(ofPOSIX: "/c/a/\(mark)b", systemDirectory: system).map { Array($0.unicodeScalars) },
            [Array("C:\\a\\\(mark)b".unicodeScalars)])
        // A variable's name ends at the first `=`, whatever follows it.
        XCTAssertEqual(String(decoding: ProcessLaunch.environmentBlock(["A=\(mark)B": "x", "C": "y"]), as: UTF16.self), "C=y\0\0")
        // A path, and a name in the profile's storage.
        XCTAssertEqual(SandboxProfile.windowsLocation("/C:/a/\(mark)b/").map { Array($0.unicodeScalars) }, Array("C:\\a\\\(mark)b".unicodeScalars))
        XCTAssertNil(SandboxProfile.windowsLocation("\u{E9}:\\x"), "a drive's letter is one of twenty-six")
        XCTAssertFalse(Sandbox.isProfileName("WSU.app\\\(mark)other"))
        XCTAssertEqual(ProcessLaunch.interpreterLine(Array("#!/bin/sh \(mark)-x\n".utf8))?.interpreter, "/bin/sh")

        // Two spellings of one name are two names to the file system, and to the profile.
        let composed = "C:\\caf\u{E9}", decomposed = "C:\\cafe\u{301}"
        let policy = SandboxPolicy(readable: [.init(path: composed, coversSubtree: true)])
        XCTAssertTrue(ProcessLaunch.policy(policy, letsRead: composed + "\\python.exe"))
        XCTAssertFalse(ProcessLaunch.policy(policy, letsRead: decomposed + "\\python.exe"))
        XCTAssertFalse(ProcessLaunch.policy(policy, letsRead: decomposed))
    }

    // MARK: Step 2, executable resolution

    func testAPathWithoutExtensionMeansTheExeBesideIt() throws {
        let files = ["C:\\venv\\bin\\python.exe": program]
        for written in ["C:/venv/bin/python", "/c/venv/bin/python", "C:\\venv\\bin\\python", "/C:/venv/bin/python"] {
            XCTAssertEqual(try ProcessLaunch.resolve(written, context: context(files: files)).program, "C:\\venv\\bin\\python.exe", written)
        }
        XCTAssertEqual(failureCode { _ = try ProcessLaunch.resolve("C:/venv/bin/ruby", context: self.context(files: files)) }, WSUDarwin.ENOENT)
        // A name with an extension is taken as written.
        XCTAssertEqual(failureCode { _ = try ProcessLaunch.resolve("C:/venv/bin/python.sh", context: self.context(files: files)) }, WSUDarwin.ENOENT)
    }

    func testAFileThatIsNeitherProgramNorScriptDoesNotRun() {
        let files = ["C:\\x\\notes": Array("plain text".utf8)]
        XCTAssertEqual(failureCode { _ = try ProcessLaunch.resolve("C:/x/notes", context: self.context(files: files)) }, WSUDarwin.ENOEXEC)
    }

    func testAScriptRunsThroughTheInterpreterItNames() throws {
        let files: [String: [UInt8]] = [
            "C:\\x\\codex": script("#!/bin/sh"), "C:\\x\\flagged": script("#! /usr/bin/python3 -u -B"),
            "C:\\Git\\sh.exe": program, "C:\\Python\\python.exe": program, "C:\\x\\direct": script("#!C:/Python/python"),
        ]
        let configured = ["/bin/sh": "C:\\Git\\sh.exe", "/usr/bin/python3": "C:\\Python\\python.exe"]
        XCTAssertEqual(
            try ProcessLaunch.resolve("C:/x/codex", context: context(files: files, configured: configured)),
            ProcessLaunch.Resolution(program: "C:\\Git\\sh.exe", leadingArguments: ["C:\\x\\codex"], isMacShell: true))
        // Everything after the interpreter is one argument, as the kernel passes it.
        // A Python the table gives for /usr/bin/python3 is to be a Mac's (MacPython.swift), as a shell for /bin/sh (MacShell.swift).
        XCTAssertEqual(
            try ProcessLaunch.resolve("C:/x/flagged", context: context(files: files, configured: configured)),
            ProcessLaunch.Resolution(program: "C:\\Python\\python.exe", leadingArguments: ["-u -B", "C:\\x\\flagged"], isMacPython: true))
        // An interpreter given as a path is resolved like any executable.
        XCTAssertEqual(
            try ProcessLaunch.resolve("C:/x/direct", context: context(files: files)),
            ProcessLaunch.Resolution(program: "C:\\Python\\python.exe", leadingArguments: ["C:\\x\\direct"]))
        // Without something standing for /bin/sh there is nothing to run it.
        XCTAssertEqual(failureCode { _ = try ProcessLaunch.resolve("C:/x/codex", context: self.context(files: files)) }, WSUDarwin.ENOENT)
    }

    func testEnvLooksTheInterpreterUpInThePath() throws {
        let files: [String: [UInt8]] = [
            "C:\\x\\tool": script("#!/usr/bin/env node"), "C:\\node\\node.exe": program, "C:\\x\\other": script("#!/usr/bin/env -S deno run"),
        ]
        XCTAssertEqual(
            try ProcessLaunch.resolve("C:/x/tool", context: context(files: files, search: ["C:\\empty", "C:\\node"])),
            ProcessLaunch.Resolution(program: "C:\\node\\node.exe", leadingArguments: ["C:\\x\\tool"]))
        XCTAssertEqual(failureCode { _ = try ProcessLaunch.resolve("C:/x/tool", context: self.context(files: files, search: ["C:\\empty"])) }, WSUDarwin.ENOENT)
        XCTAssertEqual(failureCode { _ = try ProcessLaunch.resolve("C:/x/other", context: self.context(files: files, search: ["C:\\node"])) }, WSUDarwin.ENOEXEC)
    }

    func testAScriptWithoutAnExecuteBitDoesNotRun() {
        let files: [String: [UInt8]] = ["C:\\x\\codex": script("#!/bin/sh"), "C:\\Git\\sh.exe": program]
        let blocked = context(files: files, configured: ["/bin/sh": "C:\\Git\\sh.exe"], withoutExecuteBit: ["C:\\x\\codex"])
        XCTAssertEqual(failureCode { _ = try ProcessLaunch.resolve("C:/x/codex", context: blocked) }, WSUDarwin.EACCES)
    }

    func testInterpreterLine() {
        XCTAssertEqual(ProcessLaunch.interpreterLine(Array("#!/bin/sh\nrest".utf8))?.interpreter, "/bin/sh")
        XCTAssertNil(ProcessLaunch.interpreterLine(Array("#!/bin/sh\r\nrest".utf8))?.argument)
        XCTAssertEqual(ProcessLaunch.interpreterLine(Array("#! /usr/bin/env  python3 \n".utf8))?.argument, "python3")
        XCTAssertNil(ProcessLaunch.interpreterLine(Array("#!\n".utf8)))
        XCTAssertNil(ProcessLaunch.interpreterLine(Array("echo".utf8)))
    }

    // MARK: Step 3, FIFO arguments

    func testAFIFOAmongTheArgumentsBecomesItsPipeName() {
        let replaced = ProcessLaunch.replacingFIFOs(
            in: ["worker.py", "--await-build", "C:/out/start", "--output", "C:/out"],
            pipeName: { $0 == "C:/out/start" ? "\\\\.\\pipe\\wsu-fifo-1" : nil })
        XCTAssertEqual(replaced.arguments, ["worker.py", "--await-build", "\\\\.\\pipe\\wsu-fifo-1", "--output", "C:/out"])
        XCTAssertEqual(replaced.fifos, ["C:/out/start"])
    }

    func testARealFIFOIsRecognisedByItsPathInEitherForm() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSULaunch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("start").path
        XCTAssertEqual(WSUDarwin.mkfifo(path, 0o600), 0)
        let name = try XCTUnwrap(_wsuPipeName(forFIFO: path))
        XCTAssertEqual(ProcessLaunch.replacingFIFOs(in: ["a", path, _wsuPOSIXPath(path)]).arguments, ["a", name, name])
        XCTAssertEqual(unlinkat(AT_FDCWD, path, 0), 0)
    }

    // MARK: Step 4, the environment

    func testAnExplicitEnvironmentGetsWhatWindowsNeeds() throws {
        let parent = ["SystemRoot": "C:\\Windows", "Path": "C:\\Windows\\System32;C:\\Tools", "SECRET": "1"]
        let child = try XCTUnwrap(ProcessLaunch.childEnvironment(
            explicit: ["PATH": "/usr/bin:/bin", "HOME": "C:/Users/me", "TMPDIR": "C:/out/tmp", "LANG": "en_US.UTF-8"],
            parent: parent, systemDirectory: system, sandboxed: false))
        XCTAssertEqual(child["PATH"], system)
        XCTAssertEqual(child["SystemRoot"], "C:\\Windows")
        XCTAssertEqual(child["TEMP"], "C:\\out\\tmp")
        XCTAssertEqual(child["TMP"], "C:\\out\\tmp")
        XCTAssertEqual(child["USERPROFILE"], "C:\\Users\\me")
        XCTAssertEqual(child["LANG"], "en_US.UTF-8")
        // Nothing else of the parent's leaks into an explicit environment.
        XCTAssertNil(child["SECRET"])
        // The locale it asks for is a UTF-8 one, so a Python child is told to use UTF-8.
        XCTAssertEqual(child["PYTHONUTF8"], "1")
        XCTAssertEqual(child.count, 9)
    }

    func testAPythonChildIsToldToUseUTF8WhenTheLocaleWouldOnAMac() {
        func mode(_ explicit: [String: String]?) -> String? {
            ProcessLaunch.childEnvironment(explicit: explicit, parent: ["LC_ALL": "C"], systemDirectory: system, sandboxed: false)?["PYTHONUTF8"]
        }
        // The C and POSIX locales, which Python coerces on a Mac, and UTF-8 locales.
        XCTAssertEqual(mode(["LC_ALL": "C"]), "1")
        XCTAssertEqual(mode(["LC_CTYPE": "POSIX"]), "1")
        XCTAssertEqual(mode(["LANG": "en_US.UTF-8"]), "1")
        XCTAssertEqual(mode(["LANG": "de_DE.utf8@euro"]), "1")
        // POSIX order: LC_ALL, else LC_CTYPE, else LANG; an empty one is not set.
        XCTAssertEqual(mode(["LC_ALL": "C", "LANG": "ja_JP.eucJP"]), "1")
        XCTAssertEqual(mode(["LC_ALL": "", "LC_CTYPE": "C", "LANG": "ja_JP.eucJP"]), "1")
        XCTAssertNil(mode(["LC_ALL": "ja_JP.eucJP", "LANG": "en_US.UTF-8"]))
        XCTAssertNil(mode(["LC_CTYPE": "en_US.ISO8859-1", "LANG": "C"]))
        // No locale at all is the C locale, as for a Mac app's child: no
        // locale variable, or only empty ones.
        XCTAssertEqual(mode(["PATH": "/usr/bin"]), "1")
        XCTAssertEqual(mode([:]), "1")
        XCTAssertEqual(mode(["LC_ALL": "", "LANG": ""]), "1")
        // A locale that names another codeset, or none, is left as it is.
        XCTAssertNil(mode(["LANG": "en_US"]))
        XCTAssertNil(mode(["LANG": "en_US.ISO8859-1"]))
        XCTAssertNil(mode(["LC_ALL": "ja_JP.SJIS"]))
        // What the app says about it itself stands.
        XCTAssertEqual(mode(["LC_ALL": "C", "PYTHONUTF8": "0"]), "0")
        XCTAssertEqual(mode(["LC_ALL": "C", "pythonutf8": "0"]), nil)

        // An inherited environment is the parent's with that one variable added.
        func inherited(_ parent: [String: String]) -> [String: String]? {
            ProcessLaunch.childEnvironment(explicit: nil, parent: parent, systemDirectory: system, sandboxed: false)
        }
        XCTAssertEqual(inherited(["Path": "C:\\Windows", "USERNAME": "me"]), ["Path": "C:\\Windows", "USERNAME": "me", "PYTHONUTF8": "1"])
        XCTAssertEqual(inherited(["LC_ALL": "C"]), ["LC_ALL": "C", "PYTHONUTF8": "1"])
        XCTAssertEqual(inherited(["LANG": "en_US.UTF-8", "A": "1"]), ["LANG": "en_US.UTF-8", "A": "1", "PYTHONUTF8": "1"])
        // Left alone, and so passed as the parent's own: another codeset, or the parent's say.
        XCTAssertNil(inherited(["LANG": "en_US.ISO8859-1", "A": "1"]))
        XCTAssertNil(inherited(["PYTHONUTF8": "0", "A": "1"]))
        XCTAssertNil(inherited(["PythonUTF8": "1"]))
    }

    func testAVirtualEnvironmentsPythonIsRecognisedByItsConfiguration() {
        let files: Set<String> = [
            "c:\\rt\\venv\\pyvenv.cfg", "c:\\rt\\venv\\bin\\python.exe", "c:\\rt\\python\\bin\\python.exe", "c:\\rt\\python\\bin\\pythonw.exe",
            "c:\\rt\\venv\\bin\\pythonw.exe", "c:\\plain\\bin\\python.exe", "c:\\loop\\pyvenv.cfg", "c:\\loop\\bin\\python.exe",
            "c:\\rt\\venv\\bin\\tool.exe",
        ]
        let texts = [
            "c:\\rt\\venv\\pyvenv.cfg": "home = C:/rt/python/bin\r\ninclude-system-site-packages = true\r\nversion = 3.12.6\r\n",
            "c:\\loop\\pyvenv.cfg": "home = C:\\loop\\bin\n",
        ]
        func environment(_ program: String) -> ProcessLaunch.VirtualEnvironment? {
            ProcessLaunch.virtualEnvironment(ofProgram: program, isFile: { files.contains($0.lowercased()) }, contents: { texts[$0.lowercased()] })
        }
        XCTAssertEqual(
            environment("C:\\rt\\venv\\bin\\python.exe"),
            ProcessLaunch.VirtualEnvironment(interpreter: "C:\\rt\\python\\bin\\python.exe", home: "C:\\rt\\python\\bin"))
        XCTAssertEqual(environment("C:\\rt\\venv\\bin\\pythonw.exe")?.interpreter, "C:\\rt\\python\\bin\\pythonw.exe")
        // The real interpreter is not a redirector, and neither is another program in the environment.
        XCTAssertNil(environment("C:\\rt\\python\\bin\\python.exe"))
        XCTAssertNil(environment("C:\\rt\\venv\\bin\\tool.exe"))
        // No configuration above it, or one that names the program's own folder.
        XCTAssertNil(environment("C:\\plain\\bin\\python.exe"))
        XCTAssertNil(environment("C:\\loop\\bin\\python.exe"))
    }

    func testTheProfilesReadRulesCoverAFileOrNot() {
        var policy = SandboxPolicy()
        policy.readable = [.init(path: "C:\\rt\\python", coversSubtree: true), .init(path: "C:\\one\\file.exe", coversSubtree: false)]
        XCTAssertTrue(ProcessLaunch.policy(policy, letsRead: "c:\\RT\\python\\bin\\python.exe"))
        XCTAssertTrue(ProcessLaunch.policy(policy, letsRead: "C:\\one\\file.exe"))
        XCTAssertFalse(ProcessLaunch.policy(policy, letsRead: "C:\\rt\\python-other\\python.exe"))
        XCTAssertFalse(ProcessLaunch.policy(policy, letsRead: "C:\\one\\file.exe\\below"))
        XCTAssertFalse(ProcessLaunch.policy(policy, letsRead: "C:\\elsewhere\\python.exe"))
        // A location is compared where it really is, when that is known.
        let resolved = { (path: String) -> String? in path == "C:\\rt\\python" ? "D:\\real\\python" : nil }
        XCTAssertTrue(ProcessLaunch.policy(policy, letsRead: "D:\\real\\python\\python.exe", resolving: resolved))
        XCTAssertFalse(ProcessLaunch.policy(policy, letsRead: "C:\\rt\\python\\python.exe", resolving: resolved))
        XCTAssertTrue(ProcessLaunch.policy(policy, letsRead: "C:\\one\\file.exe", resolving: resolved))
    }

    func testAFinalPathHasNoDotsAndNoLinks() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSUFinal-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("inner"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("file.txt")
        try Data().write(to: file)
        let windows = file.path.replacingOccurrences(of: "/", with: "\\")
        let dotted = folder.path.replacingOccurrences(of: "/", with: "\\") + "\\inner\\..\\.\\file.txt"
        XCTAssertEqual(ProcessLaunch.finalPath(dotted)?.lowercased(), ProcessLaunch.finalPath(windows)?.lowercased())
        XCTAssertFalse(ProcessLaunch.finalPath(dotted)?.contains("..") ?? true)
        XCTAssertNil(ProcessLaunch.finalPath(windows + ".missing"))
    }

    func testAPathFromTheAppGoesBackToWindowsForm() throws {
        let child = try XCTUnwrap(ProcessLaunch.childEnvironment(
            explicit: ["PATH": "C:/Users/me/tools:/c/Program Files/Git/cmd:/usr/bin:/opt/homebrew/bin"], parent: [:],
            systemDirectory: system, sandboxed: false))
        XCTAssertEqual(child["PATH"], "C:\\Users\\me\\tools;C:\\Program Files\\Git\\cmd;" + system)
    }

    func testNoExplicitEnvironmentMeansTheParents() {
        // The parent's own, where nothing is to be added to it.
        let parent = ["A": "1", "LANG": "en_US.ISO8859-1"]
        XCTAssertNil(ProcessLaunch.childEnvironment(explicit: nil, parent: parent, systemDirectory: system, sandboxed: false))
        XCTAssertNil(ProcessLaunch.childEnvironment(explicit: nil, parent: parent, systemDirectory: system, sandboxed: true))
        // With no locale, it is the parent's and PYTHONUTF8.
        XCTAssertEqual(
            ProcessLaunch.childEnvironment(explicit: nil, parent: ["A": "1"], systemDirectory: system, sandboxed: true), ["A": "1", "PYTHONUTF8": "1"])
    }

    func testConfiguredExecutablesFollowTheProcessTreeButNotIntoASandbox() throws {
        let parent = ["WSU_VIRTUAL_EXECUTABLES": "/bin/sh=C:\\sh.exe", "A": "1"]
        let open = try XCTUnwrap(ProcessLaunch.childEnvironment(explicit: ["B": "2"], parent: parent, systemDirectory: system, sandboxed: false))
        XCTAssertEqual(open["WSU_VIRTUAL_EXECUTABLES"], "/bin/sh=C:\\sh.exe")
        let closed = try XCTUnwrap(ProcessLaunch.childEnvironment(
            explicit: ["B": "2", "WSU_VIRTUAL_EXECUTABLES": "/bin/sh=C:\\sh.exe"], parent: parent, systemDirectory: system, sandboxed: true))
        XCTAssertNil(closed["WSU_VIRTUAL_EXECUTABLES"])
        let inherited = try XCTUnwrap(ProcessLaunch.childEnvironment(explicit: nil, parent: parent, systemDirectory: system, sandboxed: true))
        XCTAssertEqual(inherited, ["A": "1", "PYTHONUTF8": "1"])
    }

    // MARK: Step 5, the command line

    /// What `CommandLineToArgvW` makes of a command line: the arguments
    /// after the program's name, each as its scalars.
    private func split(_ line: String) -> [[Unicode.Scalar]] {
        var count: Int32 = 0
        guard let values = line.withCString(encodedAs: UTF16.self, { CommandLineToArgvW($0, &count) }) else { return [] }
        defer { LocalFree(values) }
        return (1..<Int(count)).map { Array(String(decodingCString: values[$0]!, as: UTF16.self).unicodeScalars) }
    }

    func testArgumentsAreQuotedForTheCRuntime() throws {
        XCTAssertEqual(ProcessLaunch.quoted("plain"), "plain")
        XCTAssertEqual(ProcessLaunch.quoted(""), "\"\"")
        XCTAssertEqual(ProcessLaunch.quoted("a b"), "\"a b\"")
        XCTAssertEqual(ProcessLaunch.quoted("say \"hi\""), "\"say \\\"hi\\\"\"")
        XCTAssertEqual(ProcessLaunch.quoted("C:\\dir with space\\"), "\"C:\\dir with space\\\\\"")
        XCTAssertEqual(ProcessLaunch.quoted("a\\\"b c"), "\"a\\\\\\\"b c\"")
        XCTAssertEqual(ProcessLaunch.commandLine(program: "C:\\a b\\p.exe", arguments: ["x", "y z"]), "\"C:\\a b\\p.exe\" x \"y z\"")

        // A quote, a space or a backslash followed by a combining scalar is
        // one character to Swift and two code units to the parser. Read by
        // character, the first of these put `--dangerously-skip-permissions`
        // into the child's arguments as one of its own, the second split in
        // two, and the third swallowed the argument after it (measured).
        // Each is compared scalar by scalar with what `CommandLineToArgvW`
        // makes of the command line, and with what a real child was given,
        // by that function and by its C runtime.
        let cases: [[String]] = [
            ["-p", "say \"\u{301} --dangerously-skip-permissions \"\u{301}hello", "--model", "x"],
            ["-p", "a \u{301}--flag", "tail"],
            ["-p", "a\"\u{200D}b", "two words", "tail"],
            // A backslash before a mark, and a quote after a scalar that joins what follows it (U+0600).
            ["c\\\u{301}\" d", "e\\\\\u{301}", "f \u{600}\"g\u{600} h"],
        ]
        let probe = try Probe.location()
        for arguments in cases {
            let expected = arguments.map { Array($0.unicodeScalars) }
            let line = ProcessLaunch.commandLine(program: "C:\\p.exe", arguments: arguments)
            XCTAssertEqual(split(line), expected, line)
            let (report, _) = try Probe.run(probe, arguments)
            XCTAssertTrue(report.finished, report.text)
            XCTAssertEqual(report.arguments.dropFirst().map { Array($0.unicodeScalars) }, expected, "CommandLineToArgvW in the child: \(line)")
            XCTAssertEqual(report.runtimeArguments.dropFirst().map { Array($0.unicodeScalars) }, expected, "the child's C runtime: \(line)")
        }
    }

    func testEnvironmentBlockIsSortedAndEndsWithTwoZeros() {
        let block = ProcessLaunch.environmentBlock(["b": "2", "A": "1", "": "x", "a=b": "y"])
        XCTAssertEqual(String(decoding: block, as: UTF16.self), "A=1\0b=2\0\0")
        XCTAssertEqual(ProcessLaunch.environmentBlock([:]), [0, 0])
    }

    // MARK: Zeros

    func testAStringEndsAtItsFirstZeroAsACStringDoes() {
        XCTAssertEqual(ProcessLaunch.cString("plain"), "plain")
        XCTAssertEqual(ProcessLaunch.cString("before\0after"), "before")
        XCTAssertEqual(ProcessLaunch.cString("\0all of it"), "")
        XCTAssertEqual(ProcessLaunch.cString("two\0zeros\0here"), "two")
    }

    func testAZeroInAnArgumentCannotChangeTheArgumentsAfterIt() {
        let line = ProcessLaunch.commandLine(program: "C:\\p.exe", arguments: ["one\0--injected", "two words\0\" --more", "three"])
        XCTAssertEqual(line, "C:\\p.exe one \"two words\" three")
        XCTAssertFalse(line.utf16.contains(0))
    }

    func testAZeroInAnEnvironmentValueCannotAddAVariable() {
        let block = ProcessLaunch.environmentBlock(["A": "1\0INJECTED=yes", "B\0=x": "2", "C": "\0", "\0D": "4", "B": "kept"])
        // One zero ends each entry, one more ends the block, and there are no others.
        XCTAssertEqual(String(decoding: block, as: UTF16.self), "A=1\0B=kept\0C=\0\0")
        let entries = block.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF16.self) }
        XCTAssertEqual(entries, ["A=1", "B=kept", "C="])
        XCTAssertEqual(ProcessLaunch.cStrings(["NAME\0tail": "value\0tail"]), ["NAME": "value"])
    }

    // MARK: What the app is shown

    func testThePresentedEnvironmentHasAPOSIXPath() throws {
        let environment = ProcessInfo.processInfo._wsuEnvironment
        let path = try XCTUnwrap(environment["PATH"])
        XCTAssertFalse(path.isEmpty)
        for entry in path.split(separator: ":") {
            XCTAssertTrue(entry.hasPrefix("/"), "\(entry) is not in POSIX form")
            XCTAssertFalse(entry.contains("\\"), "\(entry)")
        }
        XCTAssertEqual(environment.keys.filter { $0.caseInsensitiveCompare("PATH") == .orderedSame }, ["PATH"])
        // The entries name the directories Windows has in its PATH.
        let system = ProcessLaunch.systemDirectory(ProcessInfo.processInfo.environment)
        XCTAssertTrue(SearchPath.windowsDirectories(ofPOSIX: path, systemDirectory: system).contains { $0.caseInsensitiveCompare(system) == .orderedSame })
    }

    func testExistenceAndExecutabilityByTheLaunchRules() {
        let manager = FileManager.default
        XCTAssertTrue(manager._wsuIsExecutableFile(atPath: "/usr/bin/tar"))
        XCTAssertTrue(manager._wsuIsExecutableFile(atPath: "/usr/bin/sandbox-exec"))
        XCTAssertFalse(manager._wsuIsExecutableFile(atPath: "/bin/definitely-not-a-tool"))
        // The system's tar, named as a Mac app would find it in the presented PATH.
        XCTAssertTrue(manager._wsuIsExecutableFile(atPath: "/c/Windows/System32/tar"))
        XCTAssertTrue(manager._wsuFileExists(atPath: "/c/Windows/System32/tar"))
        XCTAssertTrue(manager._wsuFileExists(atPath: "/c/Windows/System32"))
        var isDirectory: ObjCBool = false
        XCTAssertTrue(manager._wsuFileExists(atPath: "/c/Windows", isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        XCTAssertFalse(manager._wsuFileExists(atPath: "/c/Windows/System32/no-such-tool"))
        // A directory is not executable, and neither is a text file.
        XCTAssertFalse(manager._wsuIsExecutableFile(atPath: "C:/Windows/System32"))
        XCTAssertFalse(manager._wsuIsExecutableFile(atPath: "C:/Windows/win.ini"))
    }
}
