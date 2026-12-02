@testable import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

/// Paths in a Mac app's form, `/C:/...` (Docs/path-form.md): what the
/// standard overlay's pins forward to, and what a child process is given.
/// The pins themselves, as app code sees them, are checked in
/// Overlay/StandardTests/PathFormPinsTests.swift.
///
/// Everything here is made in the test's own folder, and the working
/// directory and environment variables it changes are its own process's,
/// put back afterwards.
final class PathFormTests: XCTestCase {
    private var folder: URL!
    /// The folder as Windows Foundation writes it, `C:/...`, and in a Mac app's form.
    private var windows: String { folder.path }
    private var mac: String { "/" + folder.path }

    override func setUpWithError() throws {
        // In the disk's spelling, so that what Windows reports back compares as text.
        folder = FileManager.default._wsuTemporaryDirectory.appendingPathComponent("WSUPathForm-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("dir/sub"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: folder.appendingPathComponent("dir/file.txt"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the test's folder could not be removed")
    }

    // MARK: The conversion, through this module

    func testWindowsPathTakesTheMacFormAndThePOSIXForm() {
        XCTAssertEqual(_wsuWindowsPath("/C:/Users/me"), "C:/Users/me")
        XCTAssertEqual(_wsuWindowsPath(#"/C:\Users\me"#), #"C:\Users\me"#)
        XCTAssertEqual(_wsuWindowsPath("/C:"), "C:/")
        XCTAssertEqual(_wsuWindowsPath("/c/Users/me"), "C:/Users/me")
        XCTAssertEqual(_wsuWindowsPath("/usr/bin/tar"), "/usr/bin/tar")
        XCTAssertTrue(_wsuIsMacDrivePath("/C:/x"))
        XCTAssertFalse(_wsuIsMacDrivePath("C:/x"))
        XCTAssertFalse(_wsuIsMacDrivePath("/c/x"))
    }

    // MARK: What the pins forward to

    func testAFileURLsPathIsInTheMacForm() {
        XCTAssertEqual(URL(fileURLWithPath: windows + "/dir/a b.txt")._wsuPath, mac + "/dir/a b.txt")
        XCTAssertEqual(URL(fileURLWithPath: mac + "/dir")._wsuPath, mac + "/dir")
        XCTAssertEqual(URL(fileURLWithPath: windows.replacingOccurrences(of: "/", with: "\\") + "\\dir")._wsuPath, mac + "/dir")
        XCTAssertEqual(URL(fileURLWithPath: #"C:\"#)._wsuPath, "/C:/")
        XCTAssertEqual(URL(fileURLWithPath: "/C:")._wsuPath, "/C:/")
        XCTAssertEqual(URL(fileURLWithPath: "//server/share/x")._wsuPath, "//server/share/x")
        XCTAssertEqual(URL(fileURLWithPath: "/usr/bin/env")._wsuPath, "/usr/bin/env")
        XCTAssertEqual(URL(string: "https://example.com/a/b")?._wsuPath, "/a/b")
        // A path relative to a base stays relative; an absolute one is in the Mac form.
        let base = URL(fileURLWithPath: windows + "/dir/", isDirectory: true)
        XCTAssertEqual(URL(fileURLWithPath: "sub", relativeTo: base)._wsuRelativePath, "sub")
        XCTAssertEqual(URL(fileURLWithPath: "sub", relativeTo: base)._wsuPath, mac + "/dir/sub")
        XCTAssertEqual(URL(fileURLWithPath: windows + "/dir")._wsuRelativePath, mac + "/dir")
        // Foundation's own `path(percentEncoded:)` gives the Mac form already, which is why it is not pinned.
        XCTAssertEqual(URL(fileURLWithPath: windows + "/dir/file.txt").path(percentEncoded: false), mac + "/dir/file.txt")
    }

    func testTheNSStringPathMembersGiveTheMacForm() {
        for given in [windows, mac, windows.replacingOccurrences(of: "/", with: "\\")] {
            XCTAssertEqual(((given + "/dir/sub/../file.txt") as NSString)._wsuStandardizingPath, mac + "/dir/file.txt", given)
            XCTAssertEqual(((given + "/dir/sub") as NSString)._wsuResolvingSymlinksInPath, mac + "/dir/sub", given)
        }
        XCTAssertEqual(("relative/x" as NSString)._wsuStandardizingPath, "relative/x")

        let home = _wsuNSHomeDirectory()
        XCTAssertEqual(("~" as NSString)._wsuExpandingTildeInPath, home)
        XCTAssertEqual(("~/Documents/a.lad" as NSString)._wsuExpandingTildeInPath, home + "/Documents/a.lad")
        XCTAssertEqual((#"~\Documents"# as NSString)._wsuExpandingTildeInPath, home + "/Documents")
        XCTAssertEqual((mac as NSString)._wsuExpandingTildeInPath, mac)
        XCTAssertEqual(("x/~" as NSString)._wsuExpandingTildeInPath, "x/~")

        // The home directory is recognised in either form, and what follows `~` has forward slashes.
        XCTAssertEqual((home as NSString).abbreviatingWithTildeInPath, "~")
        XCTAssertEqual(((home + "/Documents/a.lad") as NSString).abbreviatingWithTildeInPath, "~/Documents/a.lad")
        XCTAssertEqual(((NSHomeDirectory() + #"\Documents\a.lad"#) as NSString).abbreviatingWithTildeInPath, "~/Documents/a.lad")
        XCTAssertEqual(((home.uppercased() + "/Desktop") as NSString).abbreviatingWithTildeInPath, "~/Desktop")
        XCTAssertEqual(((home + "-other/file") as NSString).abbreviatingWithTildeInPath, home + "-other/file")
        XCTAssertEqual(("/Z:/elsewhere/file" as NSString).abbreviatingWithTildeInPath, "/Z:/elsewhere/file")
    }

    func testTheDirectoryLookupsAreInTheMacForm() {
        let temporary = _wsuNSTemporaryDirectory()
        XCTAssertTrue(temporary.hasPrefix("/") && temporary.hasSuffix("/") && !temporary.contains("\\"), temporary)
        XCTAssertEqual(temporary, FileManager.default._wsuTemporaryDirectory._wsuPath + "/")
        let home = _wsuNSHomeDirectory()
        XCTAssertTrue(home.hasPrefix("/") && !home.hasSuffix("/") && !home.contains("\\"), home)
        XCTAssertEqual(home, FileManager.default._wsuHomeDirectoryForCurrentUser._wsuPath)
        XCTAssertEqual(_wsuNSHomeDirectoryForUser(nil), home)
        let caches = _wsuNSSearchPathForDirectoriesInDomains(.cachesDirectory, .userDomainMask, true)
        XCTAssertFalse(caches.isEmpty)
        XCTAssertEqual(caches, FileManager.default._wsuURLs(for: .cachesDirectory, in: .userDomainMask).map(\._wsuPath))
    }

    func testTheWorkingDirectoryIsGivenInTheMacFormAndTakenInAny() {
        let manager = FileManager.default
        let original = manager.currentDirectoryPath
        defer { _ = manager.changeCurrentDirectoryPath(original) }
        for given in [mac + "/dir", windows + "/dir/sub/..", windows.replacingOccurrences(of: "/", with: "\\") + "\\dir"] {
            XCTAssertTrue(manager._wsuChangeCurrentDirectoryPath(given), given)
            XCTAssertEqual(manager._wsuCurrentDirectoryPath, mac + "/dir", given)
        }
    }

    func testALinksDestinationIsInTheMacForm() throws {
        let link = folder.appendingPathComponent("junction")
        try makeJunction(link, to: folder.appendingPathComponent("dir"))
        for given in [link.path, "/" + link.path] {
            XCTAssertEqual(try FileManager.default._wsuDestinationOfSymbolicLink(atPath: given), mac + "/dir", given)
        }
    }

    func testABundlesPathsAreInTheMacForm() throws {
        for given in [windows + "/dir", mac + "/dir"] {
            let bundle = try XCTUnwrap(Bundle(path: given), given)
            XCTAssertEqual(bundle._wsuBundlePath, mac + "/dir")
            XCTAssertEqual(bundle._wsuPath(forResource: "file", ofType: "txt"), mac + "/dir/file.txt")
            XCTAssertEqual(bundle._wsuPaths(forResourcesOfType: "txt", inDirectory: nil), [mac + "/dir/file.txt"])
        }
        let main = Bundle.main
        XCTAssertEqual(main._wsuBundlePath, "/" + main.bundlePath)
        XCTAssertEqual(main._wsuExecutablePath, main.executablePath.map { "/" + $0 })
        XCTAssertEqual(main._wsuResourcePath, main.resourcePath.map { "/" + $0 })
        XCTAssertEqual(main._wsuPrivateFrameworksPath, main.privateFrameworksPath.map { "/" + $0 })
    }

    func testTheProgramsOwnPathAndTheMacVariablesAreInTheMacForm() {
        let arguments = ProcessInfo.processInfo._wsuArguments
        XCTAssertEqual(arguments.first, ProcessInfo.processInfo.arguments.first.map(_wsuMacPath))
        XCTAssertTrue(arguments.first?.hasPrefix("/") == true, "\(arguments)")
        XCTAssertEqual(Array(arguments.dropFirst()), Array(ProcessInfo.processInfo.arguments.dropFirst()))

        let saved: [(String, String?)] = ["HOME", "TMPDIR"].map { (name: String) in (name, runtimeValue(of: name)) }
        defer { for (name, value) in saved { if let value { setenv(name, value, 1) } else { unsetenv(name) } } }
        setenv("HOME", windows.replacingOccurrences(of: "/", with: "\\"), 1)
        setenv("TMPDIR", mac + "/tmp", 1)
        let environment = ProcessInfo.processInfo._wsuEnvironment
        XCTAssertEqual(environment["HOME"], mac)
        XCTAssertEqual(environment["TMPDIR"], mac + "/tmp")
    }

    // MARK: The launch pipeline

    private let system = #"C:\Windows\System32"#

    func testAChildIsGivenMacFormArgumentsWithoutTheirFirstSlash() {
        XCTAssertEqual(
            ProcessLaunch.windowsArguments([
                "/C:/x/request.json", "--output", #"/C:\y"#, "/C:", "/usr/bin/x", "-D", "OUT=/C:/z", "/c/Users", "--x=/C:/y", "plain",
            ]),
            ["C:/x/request.json", "--output", #"C:\y"#, "C:/", "/usr/bin/x", "-D", "OUT=C:/z", "/c/Users", "--x=C:/y", "plain"])
    }

    func testAChildsEnvironmentValuesInTheMacFormLoseTheirFirstSlash() throws {
        let child = try XCTUnwrap(ProcessLaunch.childEnvironment(
            explicit: [
                "TMPDIR": "/C:/work/tmp", "HOME": "/C:/Users/me", "LAD_MODEL_OUTPUT": "/C:/work", "LANG": "en_US.UTF-8",
                "PATH": "/C:/Users/me/.local/bin:/c/tools:/usr/bin:/bin", "LIST": "/C:/a:/C:/b",
            ],
            parent: ["SystemRoot": #"C:\Windows"#], systemDirectory: system, sandboxed: false))
        XCTAssertEqual(child["TMPDIR"], "C:/work/tmp")
        XCTAssertEqual(child["TEMP"], #"C:\work\tmp"#)
        XCTAssertEqual(child["TMP"], #"C:\work\tmp"#)
        XCTAssertEqual(child["HOME"], "C:/Users/me")
        XCTAssertEqual(child["USERPROFILE"], #"C:\Users\me"#)
        XCTAssertEqual(child["LAD_MODEL_OUTPUT"], "C:/work")
        XCTAssertEqual(child["LANG"], "en_US.UTF-8")
        // PATH keeps its own translation; a Mac-form path joined into it is put back together.
        XCTAssertEqual(child["PATH"], #"C:\Users\me\.local\bin;C:\tools;C:\Windows\System32"#)
        // Every path embedded in a value loses its first slash: here two, after the start and after a colon.
        XCTAssertEqual(child["LIST"], "C:/a:C:/b")

        // An inherited environment that holds such a value is passed explicitly, converted.
        let inherited = try XCTUnwrap(ProcessLaunch.childEnvironment(
            explicit: nil, parent: ["A": "/C:/a", "PYTHONUTF8": "0"], systemDirectory: system, sandboxed: false))
        XCTAssertEqual(inherited, ["A": "C:/a", "PYTHONUTF8": "0"])
        XCTAssertNil(ProcessLaunch.childEnvironment(explicit: nil, parent: ["A": "C:/a", "PYTHONUTF8": "0"], systemDirectory: system, sandboxed: false))
    }

    func testAPATHJoinedFromMacFormPathsIsPutBackTogether() {
        XCTAssertEqual(
            SearchPath.entries(ofPOSIX: "/C:/Users/me/bin:/c/tools:/usr/bin:C:/x:/D:"),
            ["/C:/Users/me/bin", "/c/tools", "/usr/bin", "C:/x", "/D"])
        XCTAssertEqual(
            SearchPath.windowsDirectories(ofPOSIX: "/C:/Users/me/bin:/c:/usr/bin:/bin", systemDirectory: system),
            [#"C:\Users\me\bin"#, #"c:\usr\bin"#, system])
    }

    func testTheSandboxProfileTakesMacFormParameters() throws {
        let profile = """
            (version 1)
            (deny default)
            (allow file-read* (subpath (param "RUNTIME")) (literal (param "ONE")))
            (allow file-write* (subpath (param "OUT")))
            (allow process-exec (literal (param "PYTHON")))
            """
        let policy = try SandboxProfile.policy(profile: profile, parameters: [
            "RUNTIME": "/C:/rt/", "ONE": #"/C:\rt\one.txt"#, "OUT": "/C:/out", "PYTHON": "/C:/rt/venv/bin/python",
        ])
        XCTAssertEqual(policy.readable, [.init(path: #"C:\rt"#, coversSubtree: true), .init(path: #"C:\rt\one.txt"#, coversSubtree: false)])
        XCTAssertEqual(policy.writable, [.init(path: #"C:\out"#, coversSubtree: true)])
        XCTAssertEqual(policy.executables, [#"C:\rt\venv\bin\python"#])
        XCTAssertEqual(policy.dropped, [])
    }

    func testTheExecutableIsResolvedFromTheMacForm() throws {
        let files: [String: [UInt8]] = [#"C:\rt\venv\bin\python.exe"#: [0x4D, 0x5A]]
        let known = Dictionary(uniqueKeysWithValues: files.map { ($0.key.lowercased(), $0.value) })
        let context = ProcessLaunch.Context(
            systemDirectory: system, configured: [:], searchDirectories: [],
            isFile: { known[$0.lowercased()] != nil }, head: { known[$0.lowercased()] ?? [] }, hasExecuteBit: { _ in true })
        XCTAssertEqual(try ProcessLaunch.resolve("/C:/rt/venv/bin/python", context: context).program, #"C:\rt\venv\bin\python.exe"#)
        XCTAssertFalse(ProcessLaunch.isMacPath("/C:/rt/venv/bin/python"))
        XCTAssertTrue(ProcessLaunch.isMacPath("/usr/bin/env"))
    }

    // MARK: JSON that crosses to or from a Windows program

    func testAJSONMessagesStringsAreConvertedEachWay() throws {
        let outgoing: [String: Any] = [
            "id": 3, "method": "turn/start",
            "params": ["cwd": "/C:/ws", "sandboxPolicy": ["writableRoots": ["/C:/ws"], "networkAccess": false],
                       "input": [["type": "text", "text": "TASK WORKSPACE: /C:/ws\nsee file:///C:/x"], ["type": "localImage", "path": "/C:/ws/a.png"]],
                       "effort": NSNull()],
        ]
        let converted = try XCTUnwrap(_wsuWindowsFormStrings(in: outgoing) as? [String: Any])
        let params = try XCTUnwrap(converted["params"] as? [String: Any])
        XCTAssertEqual(params["cwd"] as? String, "C:/ws")
        XCTAssertEqual((params["sandboxPolicy"] as? [String: Any])?["writableRoots"] as? [String], ["C:/ws"])
        XCTAssertEqual((params["sandboxPolicy"] as? [String: Any])?["networkAccess"] as? Bool, false)
        let input = try XCTUnwrap(params["input"] as? [[String: Any]])
        XCTAssertEqual(input[0]["text"] as? String, "TASK WORKSPACE: C:/ws\nsee file:///C:/x")
        XCTAssertEqual(input[1]["path"] as? String, "C:/ws/a.png")
        XCTAssertTrue(params["effort"] is NSNull)
        XCTAssertEqual(converted["id"] as? Int, 3)
        // Encodes as JSON, as a pin would.
        XCTAssertNoThrow(try JSONSerialization._wsuData(withJSONObject: converted, options: [.sortedKeys]))

        let incoming = try JSONSerialization._wsuJSONObject(with: Data(#"{"method":"item/completed","params":{"item":{"type":"imageView","path":"C:\\ws\\a.png","text":"saved C:\\ws\\a.png"}}}"#.utf8))
        let item = try XCTUnwrap(((_wsuMacFormPaths(in: incoming) as? [String: Any])?["params"] as? [String: Any])?["item"] as? [String: Any])
        XCTAssertEqual(item["path"] as? String, "/C:/ws/a.png")
        XCTAssertEqual(item["text"] as? String, #"saved C:\ws\a.png"#, "text that mentions a path is kept")
        XCTAssertEqual(item["type"] as? String, "imageView")
    }

    // MARK: A real child

    func testAChildPrintsWindowsPathsForWhatItWasGivenInTheMacForm() throws {
        let probe = try Probe.location()
        let process = FoundationCompat.Process()
        process.launchPath = "/" + probe.path
        XCTAssertEqual(process.launchPath, "/" + probe.path)
        process.arguments = [mac + "/dir/file.txt", #"/C:\Windows"#, "/C:", "--output=" + mac, "/usr/bin/env", "plain"]
        process.environment = [
            "PATH": mac + "/dir:/usr/bin:/bin", "HOME": mac, "TMPDIR": mac + "/dir/sub", "LAD_MODEL_OUTPUT": mac + "/dir",
            "LANG": "en_US.UTF-8",
        ]
        process.currentDirectoryPath = mac + "/dir"
        XCTAssertEqual(process.currentDirectoryPath, mac + "/dir")
        let output = Pipe()
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let report = ProbeReport(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(report.finished, report.text)

        XCTAssertEqual(
            Array(report.arguments.dropFirst()),
            [windows + "/dir/file.txt", #"C:\Windows"#, "C:/", "--output=" + windows, "/usr/bin/env", "plain"])
        XCTAssertEqual(report.environment["HOME"], windows)
        XCTAssertEqual(report.environment["USERPROFILE"], Probe.windows(folder))
        XCTAssertEqual(report.environment["TMPDIR"], windows + "/dir/sub")
        XCTAssertEqual(report.environment["TEMP"], Probe.windows(folder) + #"\dir\sub"#)
        XCTAssertEqual(report.environment["LAD_MODEL_OUTPUT"], windows + "/dir")
        let systemDirectory = ProcessLaunch.systemDirectory(ProcessInfo.processInfo.environment)
        XCTAssertEqual(report.environment["PATH"]?.lowercased(), (Probe.windows(folder) + #"\dir;"# + systemDirectory).lowercased())
        XCTAssertEqual(report.workingDirectory?.lowercased(), (Probe.windows(folder) + #"\dir"#).lowercased())
    }

    /// Paths embedded in an argument, as LAD gives Claude Code its MCP
    /// server's configuration, and in an environment value: converted where
    /// they are, and a URL left as it is.
    func testPathsEmbeddedInArgumentsAndValuesReachTheChildConverted() throws {
        let configuration = #"{"mcpServers":{"lad":{"args":["\#(mac)/dir/agent_server.py","--workspace","\#(mac)/dir"],"command":"\#(mac)/python","type":"stdio"}}}"#
        let (report, process) = try Probe.run(try Probe.location(), [
            // The probe reports one argument per line, so the prompt has none.
            "--mcp-config", configuration, "--append-system-prompt", "TASK WORKSPACE: \(mac)/dir; RUNTIME: \(mac)/python",
            "--output=\(mac)/dir", "file://\(mac)/dir", "'\(mac)'",
        ]) {
            $0.environment = ["PATH": "/usr/bin:/bin", "LAD_JSON": #"{"cwd":"\/\#(mac.dropFirst().replacingOccurrences(of: "/", with: "\\/"))"}"#]
        }
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(Array(report.arguments.dropFirst()), [
            "--mcp-config",
            #"{"mcpServers":{"lad":{"args":["\#(windows)/dir/agent_server.py","--workspace","\#(windows)/dir"],"command":"\#(windows)/python","type":"stdio"}}}"#,
            "--append-system-prompt", "TASK WORKSPACE: \(windows)/dir; RUNTIME: \(windows)/python",
            "--output=\(windows)/dir", "file://\(mac)/dir", "'\(windows)'",
        ])
        XCTAssertEqual(report.environment["LAD_JSON"], #"{"cwd":"\#(windows.replacingOccurrences(of: "/", with: "\\/"))"}"#)
    }

    func testAnInheritedVariableInTheMacFormReachesTheChildConverted() throws {
        let name = "WSU_PATH_FORM_TEST"
        setenv(name, mac + "/dir", 1)
        defer { unsetenv(name) }
        let (report, process) = try Probe.run(try Probe.location(), [])
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(report.environment[name], windows + "/dir")
    }

    // MARK: Helpers

    /// The value in the C runtime's table, which `getenv` reads.
    private func runtimeValue(of name: String) -> String? {
        var value: UnsafeMutablePointer<CChar>?
        var length = 0
        guard _dupenv_s(&value, &length, name) == 0, let value else { return nil }
        defer { free(value) }
        return String(cString: value)
    }

    /// Makes a junction, which needs no privilege, at `link` to `target`.
    private func makeJunction(_ link: URL, to target: URL) throws {
        let linkPath = Probe.windows(link), targetPath = Probe.windows(target)
        try FileManager.default.createDirectory(atPath: linkPath, withIntermediateDirectories: false)
        let handle = linkPath.withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw XCTSkip("could not open \(linkPath): \(GetLastError())") }
        defer { CloseHandle(handle) }
        let substitute = Array((#"\??\"# + targetPath).utf16), printed = Array(targetPath.utf16)
        var names: [UInt16] = substitute + [0] + printed + [0]
        var buffer = [UInt8](repeating: 0, count: 16 + names.count * 2)
        buffer.withUnsafeMutableBytes { bytes in
            bytes.storeBytes(of: UInt32(0xA000_0003), toByteOffset: 0, as: UInt32.self)
            bytes.storeBytes(of: UInt16(8 + names.count * 2), toByteOffset: 4, as: UInt16.self)
            bytes.storeBytes(of: UInt16(0), toByteOffset: 8, as: UInt16.self)
            bytes.storeBytes(of: UInt16(substitute.count * 2), toByteOffset: 10, as: UInt16.self)
            bytes.storeBytes(of: UInt16(substitute.count * 2 + 2), toByteOffset: 12, as: UInt16.self)
            bytes.storeBytes(of: UInt16(printed.count * 2), toByteOffset: 14, as: UInt16.self)
            names.withUnsafeMutableBytes { bytes.baseAddress!.advanced(by: 16).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        }
        var returned: DWORD = 0
        guard DeviceIoControl(handle, 0x0009_00A4, &buffer, DWORD(buffer.count), nil, 0, &returned, nil) else {
            throw XCTSkip("this volume refused a junction: error \(GetLastError())")
        }
    }
}
