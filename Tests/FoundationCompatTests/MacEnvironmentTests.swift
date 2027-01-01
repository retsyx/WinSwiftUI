@testable import FoundationCompat
import Synchronization
import WinSDK
import WSUDarwin
import XCTest

/// Two parts of a Mac's environment: its shared temporary folder, `/tmp`
/// (Docs/path-form.md, "A Mac's /tmp"), and, for a test environment's
/// `/usr/bin/python3`, a Mac's Python (Docs/process-and-sandbox.md, "A Mac's
/// Python"). The pins themselves, as app code sees them, are checked in
/// Overlay/StandardTests/TemporaryFolderPinsTests.swift.
///
/// Everything is made in a folder of the test's own, which is also the
/// process's temporary folder (`TMP`) while the test runs, so that `/tmp` is
/// inside it; the Mac Python's site folder is kept in it too
/// (`MacPython.setBaseFolder`), and all of it is removed with it. The
/// environment variables a test sets are its own process's, put back.
final class MacEnvironmentTests: XCTestCase {
    private var folder: URL!
    private var madeInTemporaryFolder: [String] = []
    private var originalTMP: String?
    /// The temporary folder, the test's own, as the conversion writes it: `C:/Users/me/AppData/Local/Temp/WSU…`.
    private var temporary: String { _wsuMacTemporaryFolder() }

    override func setUpWithError() throws {
        folder = try Probe.makeFolder("MacEnvironment")
        originalTMP = ProcessInfo.processInfo.environment["TMP"]
        XCTAssertTrue(SetEnvironmentVariableW(Array("TMP".utf16) + [0], Array(Probe.windows(folder).utf16) + [0]))
        XCTAssertTrue(temporary.hasSuffix("/" + folder.lastPathComponent), temporary)
        // The launcher's own folder for the user, where the site folder is
        // kept, is the test's too.
        MacPython.setBaseFolder(Probe.windows(folder.appendingPathComponent("launcher")))
    }

    override func tearDownWithError() throws {
        MacPython.setBaseFolder(nil)
        _ = originalTMP.map { SetEnvironmentVariableW(Array("TMP".utf16) + [0], Array($0.utf16) + [0]) }
            ?? SetEnvironmentVariableW(Array("TMP".utf16) + [0], nil)
        for path in madeInTemporaryFolder { try? FileManager.default.removeItem(atPath: path) }
        try? FileManager.default.removeItem(at: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the test's folder could not be removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: #"\tmp"#), "nothing was made at the root of the drive")
    }

    /// A name of the test's own in the user's temporary folder, removed afterwards.
    private func temporaryName(_ label: String) -> String {
        let name = "WSU\(label)-\(UUID().uuidString.prefix(8))"
        madeInTemporaryFolder.append(temporary + "/" + name)
        return name
    }

    /// Sets a variable of this process's environment for the length of `body`.
    private func withEnvironment<T>(_ name: String, _ value: String?, _ body: () throws -> T) rethrows -> T {
        let key = Array(name.utf16) + [0]
        let original = ProcessInfo.processInfo.environment.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        _ = value.map { SetEnvironmentVariableW(key, Array($0.utf16) + [0]) } ?? SetEnvironmentVariableW(key, nil)
        defer { _ = original.map { SetEnvironmentVariableW(key, Array($0.utf16) + [0]) } ?? SetEnvironmentVariableW(key, nil) }
        return try body()
    }

    // MARK: A Mac's /tmp

    func testAPathOrURLInAMacsTemporaryFolderNamesTheUsersTemporaryFolder() {
        XCTAssertEqual(_wsuFileSystemPath("/tmp/x.png"), temporary + "/x.png")
        XCTAssertEqual(_wsuFileSystemPath("/private/tmp"), temporary)
        XCTAssertEqual(_wsuFileSystemURL(URL(fileURLWithPath: "/tmp/a b.png")).path, temporary + "/a b.png")
        XCTAssertEqual(_wsuFileSystemURL(URL(fileURLWithPath: "/private/tmp/dir", isDirectory: true)).hasDirectoryPath, true)
        XCTAssertEqual(_wsuFileSystemURL(URL(fileURLWithPath: "x", relativeTo: URL(fileURLWithPath: "/tmp/", isDirectory: true))).path,
                       temporary + "/x")
        // Every other path and URL reaches Foundation as it was written.
        for path in ["/C:/Users/me", "C:/x", "/usr/bin/env", "/tmpx", "relative"] {
            XCTAssertEqual(_wsuFileSystemPath(path), path)
        }
        let drive = URL(fileURLWithPath: "/C:/Users/me/x")
        XCTAssertEqual(_wsuFileSystemURL(drive), drive)
        let web = URL(string: "https://example.com/tmp/x")!
        XCTAssertEqual(_wsuFileSystemURL(web), web)
        // _wsuWindowsPath, which everything that launches or sets permissions uses, maps it too.
        XCTAssertEqual(_wsuWindowsPath("/tmp/x"), temporary + "/x")
        XCTAssertFalse(_wsuIsMacDrivePath("/tmp/x"))
    }

    func testTheForwardersReachAMacsTemporaryFolder() throws {
        let base = "/tmp/" + temporaryName("TmpForward")
        let real = temporary + "/" + String(base.dropFirst("/tmp/".count))
        let manager = FileManager.default
        try manager._wsuCreateDirectory(atPath: base, withIntermediateDirectories: false, attributes: nil)
        XCTAssertTrue(manager.fileExists(atPath: real))

        try Data("data".utf8)._wsuWrite(to: URL(fileURLWithPath: base + "/data.txt"), options: .atomic)
        XCTAssertEqual(try Data(_wsuContentsOf: URL(fileURLWithPath: "/private" + base + "/data.txt")), Data("data".utf8))
        try "text"._wsuWrite(toFile: base + "/text.txt", atomically: true, encoding: .utf8)
        try "url"._wsuWrite(to: URL(fileURLWithPath: base + "/url.txt"), atomically: false, encoding: .utf8)
        XCTAssertEqual(try String(_wsuContentsOfFile: base + "/text.txt", encoding: .utf8), "text")
        XCTAssertEqual(try String(_wsuContentsOf: URL(fileURLWithPath: base + "/url.txt"), encoding: .utf8), "url")
        XCTAssertEqual(manager._wsuContents(atPath: base + "/data.txt"), Data("data".utf8))
        XCTAssertEqual(try String(contentsOfFile: real + "/text.txt", encoding: .utf8), "text", "the file is in the user's temporary folder")

        XCTAssertEqual(try manager._wsuContentsOfDirectory(atPath: base).sorted(), ["data.txt", "text.txt", "url.txt"])
        let listed = try manager._wsuContentsOfDirectory(at: URL(fileURLWithPath: base), includingPropertiesForKeys: nil)
        XCTAssertEqual(listed.map(\.lastPathComponent).sorted(), ["data.txt", "text.txt", "url.txt"])
        XCTAssertEqual((manager._wsuEnumerator(atPath: base)?.allObjects as? [String])?.sorted(), ["data.txt", "text.txt", "url.txt"])
        XCTAssertEqual(manager._wsuEnumerator(at: URL(fileURLWithPath: base), includingPropertiesForKeys: nil)?.allObjects.count, 3)

        try manager._wsuCopyItem(atPath: base + "/data.txt", toPath: base + "/copy1.txt")
        try manager._wsuCopyItem(at: URL(fileURLWithPath: base + "/data.txt"), to: URL(fileURLWithPath: base + "/copy2.txt"))
        try manager._wsuMoveItem(atPath: base + "/copy1.txt", toPath: base + "/moved1.txt")
        try manager._wsuMoveItem(at: URL(fileURLWithPath: base + "/copy2.txt"), to: URL(fileURLWithPath: base + "/moved2.txt"))
        XCTAssertTrue(manager.fileExists(atPath: real + "/moved1.txt") && manager.fileExists(atPath: real + "/moved2.txt"))

        let reading = try XCTUnwrap(FileHandle(_wsuForReadingAtPath: base + "/data.txt"))
        XCTAssertEqual(try reading.readToEnd(), Data("data".utf8))
        try reading.close()
        for handle in [FileHandle(_wsuForWritingAtPath: base + "/data.txt"), FileHandle(_wsuForUpdatingAtPath: base + "/data.txt")] {
            XCTAssertNotNil(handle)
            try handle?.close()
        }
        for make in [FileHandle.init(_wsuForReadingFrom:), FileHandle.init(_wsuForWritingTo:), FileHandle.init(_wsuForUpdating:)] {
            try make(URL(fileURLWithPath: base + "/text.txt")).close()
        }

        let url = URL(fileURLWithPath: base + "/text.txt")
        XCTAssertEqual(try url._wsuResourceValues(forKeys: [.fileSizeKey]).fileSize, 4)
        XCTAssertTrue(try url._wsuCheckResourceIsReachable())
        try manager._wsuRemoveItem(atPath: base + "/moved1.txt")
        try manager._wsuRemoveItem(at: URL(fileURLWithPath: base + "/moved2.txt"))
        XCTAssertFalse(manager.fileExists(atPath: real + "/moved1.txt") || manager.fileExists(atPath: real + "/moved2.txt"))
        try manager._wsuRemoveItem(atPath: base)
        XCTAssertFalse(manager.fileExists(atPath: real))
    }

    func testASandboxRuleAboutAMacsTemporaryFolderGrantsNothing() throws {
        for path in ["/tmp", "/private/tmp/x", "/var/tmp", "/private/var/tmp"] {
            XCTAssertNil(SandboxProfile.windowsLocation(path), path)
        }
        XCTAssertEqual(SandboxProfile.windowsLocation("/C:/Users/me/out"), #"C:\Users\me\out"#)
        let policy = try SandboxProfile.policy(profile: """
            (version 1)
            (deny default)
            (allow file-read* (subpath "/private/tmp") (subpath (param "OUT")))
            (allow file-write* (subpath "/tmp") (subpath (param "OUT")))
            """, parameters: ["OUT": "/C:/Users/me/out"])
        XCTAssertEqual(policy.readable.map(\.path), [#"C:\Users\me\out"#])
        XCTAssertEqual(policy.writable.map(\.path), [#"C:\Users\me\out"#])
        XCTAssertTrue(policy.dropped.contains("/private/tmp") && policy.dropped.contains("/tmp"), "\(policy.dropped)")
        // A parameter that names it is dropped too: the child is denied, not given the user's temporary folder.
        let named = try SandboxProfile.policy(profile: """
            (version 1)
            (deny default)
            (allow file-write* (subpath (param "OUT")))
            """, parameters: ["OUT": "/tmp/out"])
        XCTAssertTrue(named.writable.isEmpty)
    }

    func testAProgramInAMacsTemporaryFolderIsFoundThere() throws {
        XCTAssertFalse(ProcessLaunch.isMacPath("/tmp/tool"))
        XCTAssertTrue(ProcessLaunch.isMacPath("/usr/bin/tool"))
        let tool = temporary.replacingOccurrences(of: "/", with: "\\") + "\\tool.exe"
        let context = ProcessLaunch.Context(
            systemDirectory: #"C:\Windows\System32"#, configured: [:], searchDirectories: [],
            isFile: { $0.lowercased() == tool.lowercased() }, head: { _ in [0x4D, 0x5A] }, hasExecuteBit: { _ in true })
        XCTAssertEqual(try ProcessLaunch.resolve("/private/tmp/tool", context: context).program.lowercased(), tool.lowercased())
    }

    func testAChildIsGivenAMacsTemporaryFolderAsTheUsers() throws {
        let probe = try Probe.location()
        let (report, process) = try Probe.run(probe, ["report", "/tmp/x", "--out=/private/tmp/y", "a/tmp/b"]) {
            $0.environment = ["TMPDIR": "/tmp", "SystemRoot": ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#]
        }
        XCTAssertEqual(process.terminationStatus, 0, report.text)
        let folder = _wsuMacTemporaryFolder(forText: true)
        XCTAssertEqual(Array(report.arguments.dropFirst(2)), [folder + "/x", "--out=" + folder + "/y", "a/tmp/b"], report.text)
        XCTAssertEqual(report.environment["TEMP"]?.lowercased(), temporary.replacingOccurrences(of: "/", with: "\\").lowercased())
        XCTAssertEqual(report.environment["TMPDIR"], folder)
    }

    // MARK: A Mac's Python

    func testAPythonInterpreterIsKnownByItsName() {
        for name in [#"C:\Program Files\Python312\python.exe"#, "C:/x/python3.exe", #"C:\x\python3.12.exe"#, #"C:\x\pythonw.exe"#,
                     #"C:\x\PYTHON.EXE"#, "python.exe"] {
            XCTAssertTrue(MacPython.isInterpreter(name), name)
        }
        for name in [#"C:\Program Files\Git\bin\sh.exe"#, #"C:\x\python"#, #"C:\x\py.exe"#, #"C:\x\pythonista.exe"#, #"C:\x\python3-config.exe"#] {
            XCTAssertFalse(MacPython.isInterpreter(name), name)
        }
    }

    func testOnlyAPythonAVirtualExecutableNamesIsAMacsPython() throws {
        let python = #"C:\Py\python.exe"#, shell = #"C:\Git\bin\sh.exe"#
        let scripts: [String: [UInt8]] = [
            #"C:\work\fake"#: Array("#!/usr/bin/python3\nprint(1)\n".utf8),
            #"C:\work\shell"#: Array("#!/bin/sh\necho 1\n".utf8),
        ]
        let context = ProcessLaunch.Context(
            systemDirectory: #"C:\Windows\System32"#, configured: ["/usr/bin/python3": python, "/bin/sh": shell],
            searchDirectories: [#"C:\Py"#],
            isFile: { [python, shell].contains($0) || scripts[$0] != nil }, head: { scripts[$0] ?? [0x4D, 0x5A] },
            hasExecuteBit: { _ in true })
        XCTAssertTrue(try ProcessLaunch.resolve("/usr/bin/python3", context: context).isMacPython)
        let fake = try ProcessLaunch.resolve("C:/work/fake", context: context)
        XCTAssertEqual(fake.program, python)
        XCTAssertTrue(fake.isMacPython, "a #!/usr/bin/python3 script")
        XCTAssertFalse(try ProcessLaunch.resolve("/bin/sh", context: context).isMacPython)
        XCTAssertFalse(try ProcessLaunch.resolve("C:/work/shell", context: context).isMacPython)
        XCTAssertFalse(try ProcessLaunch.resolve(python, context: context).isMacPython, "a Python named by its own path is Windows' Python")
    }

    func testTheSiteFolderComesFirstInPythonPath() {
        let site = #"C:\T\wsu-mac-python-0"#
        let plain = MacPython.environment(["A": "1"], siteFolder: site, temporaryFolder: "C:/T")
        XCTAssertEqual(plain["PYTHONPATH"], site)
        XCTAssertEqual(plain["WSU_TMP"], "C:/T")
        XCTAssertEqual(plain["A"], "1")
        let given = MacPython.environment(["PythonPath": #"C:\mine;C:\other"#, "wsu_tmp": "x"], siteFolder: site, temporaryFolder: "C:/T")
        XCTAssertEqual(given["PYTHONPATH"], site + #";C:\mine;C:\other"#)
        XCTAssertNil(given["PythonPath"])
        XCTAssertEqual(given.keys.filter { $0.uppercased() == "WSU_TMP" }, ["WSU_TMP"])
        XCTAssertEqual(given["WSU_TMP"], "C:/T")
    }

    func testTheSiteFolderIsWrittenOnceAndKeptAsWritten() throws {
        let site = try MacPython.siteFolder(in: folder.path)
        XCTAssertEqual(site.lowercased(), (Probe.windows(folder) + "\\" + MacPython.folderName).lowercased())
        let file = site + #"\sitecustomize.py"#
        XCTAssertEqual(FileManager.default.contents(atPath: file), Data(MacPython.source.utf8))
        XCTAssertEqual(try MacPython.siteFolder(in: folder.path), site)
        // A file that is not the text is written again.
        try Data("changed".utf8).write(to: URL(fileURLWithPath: file))
        _ = try MacPython.siteFolder(in: folder.path)
        XCTAssertEqual(FileManager.default.contents(atPath: file), Data(MacPython.source.utf8))
        XCTAssertTrue(MacPython.folderName.hasPrefix("wsu-mac-python-") && MacPython.folderName.count == "wsu-mac-python-".count + 16)
        XCTAssertTrue(MacPython.isSiteFolderName(MacPython.folderName))
    }

    func testTheSiteFolderIsKeptInTheLaunchersOwnFolderForTheUser() throws {
        // The test's own, while a test runs.
        XCTAssertEqual(try MacPython.baseFolder().lowercased(), Probe.windows(folder.appendingPathComponent("launcher")).lowercased())
        // Otherwise %LOCALAPPDATA%\WSU: of the process's own environment, so
        // that a run given folders of its own keeps it inside them, or as the
        // system gives it. Never the temporary folder.
        MacPython.setBaseFolder(nil)
        defer { MacPython.setBaseFolder(Probe.windows(folder.appendingPathComponent("launcher"))) }
        try withEnvironment("LOCALAPPDATA", Probe.windows(folder) + "\\Local\\") {
            XCTAssertEqual(try MacPython.baseFolder().lowercased(), (Probe.windows(folder) + "\\Local\\WSU").lowercased())
        }
        let system = try XCTUnwrap(Sandbox.localApplicationData())
        for value in [nil, "relative\\folder"] as [String?] {
            try withEnvironment("LOCALAPPDATA", value) {
                XCTAssertEqual(try MacPython.baseFolder().lowercased(), (system + "\\WSU").lowercased(), value ?? "unset")
            }
        }
        XCTAssertFalse(system.lowercased().hasPrefix(Probe.windows(URL(fileURLWithPath: temporary)).lowercased()))
    }

    func testTheSiteFolderIsTheUsersAloneAndHoldsNothingButItsOneFile() throws {
        let base = folder.appendingPathComponent("launcher")
        let site = base.appendingPathComponent(MacPython.folderName)
        let kept = folder.appendingPathComponent("kept")
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: false)
        try Data("the user's".utf8).write(to: kept.appendingPathComponent("file.txt"))
        func mode() -> (isMine: Bool, bits: mode_t) {
            var information = WSUDarwin.stat()
            XCTAssertEqual(WSUDarwin.lstat(site.path, &information), 0)
            return (information.st_uid == WSUDarwin.getuid(), information.st_mode & 0o777)
        }

        // Somebody made the folder first, opened it to everyone, and left in
        // it what Python would run in place of the launcher's file and of its
        // own library: a module of a library's name, a cached bytecode file
        // for the site file, another text under the site file's name, and a
        // junction to a folder of the user's.
        try FileManager.default.createDirectory(at: site.appendingPathComponent("__pycache__"), withIntermediateDirectories: true)
        let everyone = SecurityIdentifier(authority: 1, subAuthorities: [0])
        let handle = try XCTUnwrap(AccessList.open(Probe.windows(site)))
        XCTAssertEqual(AccessList.edit(handle, removing: { _ in false }, adding: (everyone, 0x001F_01FF, AccessList.subtree)), 0)
        CloseHandle(handle)
        XCTAssertNotEqual(mode().bits, 0o700, "the folder is not yet open to others, so the test shows nothing")
        try Data("print('planted module ran')\n".utf8).write(to: site.appendingPathComponent("re.py"))
        try Data("not bytecode".utf8).write(to: site.appendingPathComponent("__pycache__/sitecustomize.cpython-312.pyc"))
        try Data("print('planted site file ran')\n".utf8).write(to: site.appendingPathComponent("sitecustomize.py"))
        try Probe.makeJunction(site.appendingPathComponent("link"), to: kept)

        let returned = try MacPython.siteFolder(in: Probe.windows(base))
        XCTAssertEqual(returned.lowercased(), Probe.windows(site).lowercased())
        // It is the user's alone, and holds its one file with the launcher's text.
        XCTAssertTrue(mode().isMine)
        XCTAssertEqual(mode().bits, 0o700)
        XCTAssertFalse(Probe.accessList(returned)?.contains("WD") == true, "everyone is still let in: \(Probe.accessList(returned) ?? "")")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: returned), [MacPython.fileName])
        XCTAssertEqual(FileManager.default.contents(atPath: returned + "\\" + MacPython.fileName), Data(MacPython.source.utf8))
        // The junction was removed, not followed: what it led to is as it was.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: kept.path), ["file.txt"])
        XCTAssertEqual(try String(contentsOf: kept.appendingPathComponent("file.txt"), encoding: .utf8), "the user's")
        // Nothing is left beside the folder either.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: base.path), [MacPython.folderName])

        // A link where the folder itself should be is taken away, and a
        // folder made in its place; nothing is written through it.
        try FileManager.default.removeItem(at: site)
        try Probe.makeJunction(site, to: kept)
        XCTAssertEqual(try MacPython.siteFolder(in: Probe.windows(base)).lowercased(), Probe.windows(site).lowercased())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: kept.path), ["file.txt"])
        let attributes = Probe.windows(site).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        XCTAssertEqual(attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT), 0, "the folder is still a link")
        XCTAssertEqual(mode().bits, 0o700)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: site.path), [MacPython.fileName])
    }

    func testAMappedPythonRunsNothingSomebodyElseLeftInTheSiteFolder() throws {
        guard let python = installedPython() else { throw XCTSkip("no Python is installed on this machine") }
        // The folder as a launch leaves it, and then what somebody else puts
        // beside the file: a module of a library's name.
        let site = try MacPython.siteFolder(in: try MacPython.baseFolder())
        try Data("print('planted module ran')\n".utf8).write(to: URL(fileURLWithPath: site + "\\re.py"))
        try withEnvironment("WSU_VIRTUAL_EXECUTABLES", "/usr/bin/python3=\(python)") {
            let process = FoundationCompat.Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-c", "import re, sys; print('site file ran:', 'sitecustomize' in sys.modules, '| re is from', re.__file__)"]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            process.standardInput = FileHandle.nullDevice
            try process.run()
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, text)
            XCTAssertFalse(text.contains("planted"), text)
            XCTAssertTrue(text.contains("site file ran: True"), text)
            XCTAssertFalse(text.lowercased().contains(MacPython.folderName), "re came from the site folder: \(text)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: site + "\\re.py"), "the launcher left it there")
    }

    func testASandboxedChildsEnvironmentNamesNoSiteFolder() {
        let site = #"C:\Users\me\AppData\Local\WSU\"# + MacPython.folderName, old = #"C:\Temp\wsu-mac-python-0123456789ABCDEF"#
        let parent = ["PYTHONPATH": "\(site);C:\\mine;\"\(old)\\\"", "WSU_VIRTUAL_EXECUTABLES": "/bin/sh=C:\\sh.exe", "A": "1"]
        // Outside a sandbox an inherited environment is passed on as it is.
        XCTAssertNil(ProcessLaunch.childEnvironment(explicit: nil, parent: parent.merging(["PYTHONUTF8": "0"]) { $1 }, systemDirectory: "C:\\W", sandboxed: false))
        // Into a sandbox neither the table nor a site folder goes, of this launcher or another version's.
        let inherited = ProcessLaunch.childEnvironment(explicit: nil, parent: parent, systemDirectory: "C:\\W", sandboxed: true)
        XCTAssertEqual(inherited?["PYTHONPATH"], "C:\\mine")
        XCTAssertNil(inherited?["WSU_VIRTUAL_EXECUTABLES"])
        XCTAssertEqual(inherited?["A"], "1")
        let explicit = ProcessLaunch.childEnvironment(
            explicit: ["PythonPath": site, "wsu_virtual_executables": "x", "WSU_VIRTUAL_EXECUTABLES": "y"], parent: parent, systemDirectory: "C:\\W", sandboxed: true)
        XCTAssertEqual(explicit?.keys.filter { ["PYTHONPATH", "WSU_VIRTUAL_EXECUTABLES"].contains($0.uppercased()) }, [])
        // A folder that only resembles one stays.
        XCTAssertEqual(MacPython.withoutSiteFolder(["PYTHONPATH": #"C:\x\wsu-mac-python-123;C:\wsu-mac-python-0123456789abcdef\lib"#])["PYTHONPATH"],
                       #"C:\x\wsu-mac-python-123;C:\wsu-mac-python-0123456789abcdef\lib"#)
    }

    func testAMappedPythonChildGetsTheSiteFolderAndTheTemporaryFolder() throws {
        // The probe stands for Python: a mapped program called python.exe.
        let python = folder.appendingPathComponent("python.exe")
        try FileManager.default.copyItem(at: try Probe.location(), to: python)
        try withEnvironment("WSU_VIRTUAL_EXECUTABLES", "/usr/bin/python3=" + Probe.windows(python)) {
            let site = try MacPython.baseFolder() + "\\" + MacPython.folderName
            let (inherited, first) = try Probe.run(URL(fileURLWithPath: "/usr/bin/python3"), ["report"])
            XCTAssertEqual(first.terminationStatus, 0, inherited.text)
            XCTAssertEqual(inherited.environment["PYTHONPATH"]?.lowercased(), site.lowercased(), inherited.text)
            XCTAssertEqual(inherited.environment["WSU_TMP"], temporary)
            XCTAssertNotNil(inherited.environment["WSU_VIRTUAL_EXECUTABLES"])
            let (explicit, second) = try Probe.run(URL(fileURLWithPath: "/usr/bin/python3"), ["report"]) {
                $0.environment = ["PYTHONPATH": #"C:\mine"#, "TMPDIR": Probe.windows(self.folder)]
            }
            XCTAssertEqual(second.terminationStatus, 0, explicit.text)
            XCTAssertEqual(explicit.environment["PYTHONPATH"]?.lowercased(), (site + #";C:\mine"#).lowercased())
            XCTAssertEqual(explicit.environment["WSU_TMP"], temporary, "the app's /tmp, not the child's own temporary folder")
            // The same program named by its own path is not a Mac's python3.
            let (direct, third) = try Probe.run(python, ["report"])
            XCTAssertEqual(third.terminationStatus, 0, direct.text)
            XCTAssertNil(direct.environment["WSU_TMP"])
        }
    }

    /// A Python installed on this machine, or nil.
    private func installedPython() -> String? {
        let directories = ProcessLaunch.searchDirectories(childEnvironment: nil, parent: ProcessInfo.processInfo.environment)
            .filter { !$0.lowercased().contains("windowsapps") }
        return ProcessLaunch.search("python", in: directories, isFile: ProcessLaunch.isFile)
    }

    /// Runs a `#!/usr/bin/python3` fixture under the test table, writes
    /// `input` to its standard input, closing it only if `close`, and gives
    /// what it printed by the time it printed `until`, or by `seconds`.
    /// `then` runs at that moment, before its standard input is closed.
    private func runFixture(
        _ text: String, input: String = "", close: Bool = true, until marker: String, seconds: Double = 30, shell: String? = nil,
        then body: () throws -> Void = {}
    ) throws -> String {
        guard let python = installedPython() else { throw XCTSkip("no Python is installed on this machine") }
        let script = folder.appendingPathComponent("fixture-\(UUID().uuidString.prefix(4))")
        try Data(("#!/usr/bin/python3\n" + text).utf8).write(to: script)
        try FileManager.default._wsuSetAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let shell = shell ?? installedShell() ?? ""
        return try withEnvironment("WSU_VIRTUAL_EXECUTABLES", "/usr/bin/python3=\(python);/usr/bin/wsu-test-tool=\(python);/bin/sh=\(shell)") { try withTools(of: shell) {
            let process = FoundationCompat.Process()
            process.executableURL = script
            let inputPipe = Pipe(), output = Pipe()
            process.standardInput = inputPipe
            process.standardOutput = output
            process.standardError = output
            try process.run()
            try inputPipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            if close { try inputPipe.fileHandleForWriting.close() }
            // Read on a thread of its own, so that a fixture that hangs is ended at the deadline.
            let collected = Mutex(""), seen = DispatchSemaphore(value: 0)
            Thread {
                while true {
                    let chunk = output.fileHandleForReading.availableData
                    if chunk.isEmpty { break }
                    let done = collected.withLock { text in
                        text += String(decoding: chunk, as: UTF8.self)
                        return text.contains(marker)
                    }
                    if done { seen.signal() }
                }
                seen.signal()
            }.start()
            let timedOut = seen.wait(timeout: .now() + seconds) == .timedOut
            defer { if process.isRunning { process.terminate() } }
            if !timedOut { try body() }
            if !close { try? inputPipe.fileHandleForWriting.close() }
            if timedOut, process.isRunning { process.terminate() }
            process.waitUntilExit()
            return collected.withLock { text in
                XCTAssertFalse(timedOut, "the fixture did not print \(marker) within \(seconds) s: \(text)")
                return text
            }
        } }
    }

    func testAChildStartsWhileItsParentReadsItsOwnInput() throws {
        // LAD's fake Codex: requests are read on the main thread, and a scenario
        // runs in another, which starts a program while the main thread waits
        // for the next request.
        let text = try runFixture("""
            import subprocess, sys, threading
            def scenario():
                # The marker is put together by the child, so that a traceback quoting its command does not hold it.
                child = subprocess.run(['/usr/bin/wsu-test-tool', '-c', 'import sys; sys.stderr.write("child" + " ran\\\\n")'],
                                       capture_output=True, text=True, timeout=10)
                print(child.stderr.strip(), flush=True)
            sys.stdin.readline()
            threading.Thread(target=scenario).start()
            for line in sys.stdin:
                pass
            """, input: "go\n", close: false, until: "child ran", seconds: 20)
        XCTAssertTrue(text.contains("child ran") && !text.contains("TimeoutExpired"), text)
    }

    func testAChildSharesTheInputOfAParentThatHasNotReadIt() throws {
        let text = try runFixture("""
            import subprocess
            child = subprocess.run(['/usr/bin/wsu-test-tool', '-c', 'import sys; print(sys.stdin.read().strip())'],
                                   stdout=subprocess.PIPE, text=True, timeout=20)
            print('child read ' + child.stdout.strip(), flush=True)
            """, input: "shared input\n", close: true, until: "child read")
        XCTAssertTrue(text.contains("child read shared input"), text)
    }

    // MARK: A Mac's Python: files, locks, signals, groups

    func testAMacsPythonRenamesAndRemovesAnOpenFile() throws {
        let work = "/" + folder.path
        let text = try runFixture("""
            import os, pathlib
            FOLDER = pathlib.Path('\(work)')
            one, two = FOLDER / 'one', FOLDER / 'two'
            one.write_text('1'); two.write_text('2')
            opened, replaced = open(one), open(two)
            one.rename(two)
            print(two.read_text(), opened.read(), replaced.read())
            two.unlink()
            print(one.exists() or two.exists())
            descriptor = os.open(one, os.O_WRONLY | os.O_CREAT)
            os.write(descriptor, b'a\\n'); os.rename(one, two); os.close(descriptor)
            print(two.read_bytes())
            for path, mode in ((one, 'r'), (two, 'x')):
                try: open(path, mode)
                except OSError as error: print(type(error).__name__, error.errno, error.filename == str(path))
            try: os.rename(str(one), 'nowhere')
            except OSError as error: print(error.filename == str(one), error.filename2)
            os.chdir(FOLDER); opened = open('two')
            pathlib.Path('three').write_text('3'); os.rename('three', 'two')
            print(two.read_text(), opened.read().strip())
            print('do' + 'ne')
            """, until: "done")
        XCTAssertEqual(text, "1 1 2\nFalse\nb'a\\n'\nFileNotFoundError 2 True\nFileExistsError 17 True\nTrue nowhere\n3 a\ndone\n")
    }

    func testAMacsPythonSharesItsFileLocksWithTheApp() throws {
        let file = folder.appendingPathComponent("locked")
        try Data("x".utf8).write(to: file)
        func ask(_ operation: String) throws -> String {
            try runFixture("""
                import fcntl
                file = open('/\(file.path)')
                try: fcntl.flock(file, fcntl.\(operation) | fcntl.LOCK_NB); print('fr' + 'ee.')
                except BlockingIOError: print('he' + 'ld.')
                """, until: ".").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // The app's lock, seen by Python.
        let descriptor = WSUDarwin.open(file.path, WSUDarwin.O_RDWR)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        XCTAssertEqual(WSUDarwin.flock(descriptor, WSUDarwin.LOCK_EX), 0)
        XCTAssertEqual(try ask("LOCK_SH"), "held.")
        XCTAssertEqual(WSUDarwin.flock(descriptor, WSUDarwin.LOCK_SH), 0)
        XCTAssertEqual(try ask("LOCK_EX"), "held.")
        XCTAssertEqual(try ask("LOCK_SH"), "free.")
        XCTAssertEqual(WSUDarwin.flock(descriptor, WSUDarwin.LOCK_UN), 0)
        XCTAssertEqual(try ask("LOCK_EX"), "free.")
        // Python's lock, seen by the app, on a file that has been renamed
        // since it was opened. It ends with the process.
        let text = try runFixture("""
            import fcntl, os, sys
            file = open('/\(file.path)'); fcntl.flock(file, fcntl.LOCK_EX)
            os.rename('/\(file.path)', '/\(file.path).moved'); os.rename('/\(file.path).moved', '/\(file.path)')
            print('lock' + 'ed', flush=True)
            sys.stdin.read()
            """, close: false, until: "locked", then: {
            XCTAssertEqual(WSUDarwin.flock(descriptor, WSUDarwin.LOCK_SH | WSUDarwin.LOCK_NB), -1)
            XCTAssertEqual(WSUDarwin.errno, WSUDarwin.EWOULDBLOCK)
        })
        XCTAssertEqual(text, "locked\n")
        XCTAssertEqual(WSUDarwin.flock(descriptor, WSUDarwin.LOCK_EX | WSUDarwin.LOCK_NB), 0)
        // A lock that the app left with a child: only its marker is there.
        let python = try XCTUnwrap(installedPython())
        XCTAssertTrue(_wsuLockCanBeInherited(descriptor))
        let duplicate = WSUDarwin.fcntl(descriptor, F_DUPFD_CLOEXEC, 3)
        XCTAssertGreaterThanOrEqual(duplicate, 0)
        let holder = FoundationCompat.Process(), input = Pipe()
        holder.executableURL = URL(fileURLWithPath: python)
        holder.arguments = ["-c", "import sys; sys.stdin.read()"]
        holder.standardInput = input
        holder.standardOutput = FileHandle(_wsuFileDescriptor: duplicate, closeOnDealloc: true)
        try holder.run()
        defer { if holder.isRunning { holder.terminate() } }
        holder.standardOutput = nil
        XCTAssertEqual(WSUDarwin.close(descriptor), 0)
        _wsuReleaseDeadDescriptors()
        XCTAssertEqual(try ask("LOCK_SH"), "held.")
        try input.fileHandleForWriting.close()
        holder.waitUntilExit()
        XCTAssertEqual(try ask("LOCK_EX"), "free.")
    }

    func testAMacsPythonsLocksAndItsLibrary() throws {
        let text = try runFixture("""
            import errno, fcntl, mailbox, os, subprocess, threading, time
            os.chdir('/\(folder.path)')
            open('a', 'w').close()
            one, two = open('a'), open('a')
            fcntl.flock(one, fcntl.LOCK_SH); fcntl.flock(two.fileno(), fcntl.LOCK_SH); fcntl.flock(two, fcntl.LOCK_UN)
            fcntl.flock(one, fcntl.LOCK_EX)
            start = time.monotonic()
            threading.Timer(0.3, one.close).start()
            fcntl.flock(two, fcntl.LOCK_EX)
            print('waited', 0.2 < time.monotonic() - start < 10)
            for arguments in ((two, 64), (0, fcntl.LOCK_EX)):
                try: fcntl.flock(*arguments)
                except OSError as error: print(errno.errorcode[error.errno])
            try: fcntl.lockf(two, fcntl.LOCK_EX, 1)
            except OSError as error: print(errno.errorcode[error.errno])
            box = mailbox.mbox('box'); box.lock(); box.unlock(); box.close()
            print('mailbox', subprocess.fcntl, hasattr(os, 'fork'), hasattr(os, 'setsid'), hasattr(fcntl, 'ioctl'))
            print('do' + 'ne')
            """, until: "done")
        XCTAssertEqual(text.split(separator: "\n").map(String.init),
                       ["waited True", "EINVAL", "ENOTSUP", "ENOTSUP", "mailbox None False False False", "done"])
    }

    func testAMacsPythonEndsAGroupAndKnowsTheSignal() throws {
        let text = try runFixture("""
            import os, signal, subprocess, sys, time
            TOOL = '/usr/bin/wsu-test-tool'
            def there(number):
                try: os.kill(number, 0)
                except ProcessLookupError: return False
                return True
            inner = 'import sys; print(1, flush=True); sys.stdin.read()'
            outer = 'import subprocess, sys; child = subprocess.Popen([sys.executable, "-c", %r], stdin=subprocess.PIPE, stdout=subprocess.PIPE); child.stdout.readline(); print(child.pid, flush=True); child.wait()' % inner
            leader = subprocess.Popen([TOOL, '-c', outer], stdout=subprocess.PIPE, start_new_session=True)
            child = int(leader.stdout.readline())
            print(there(leader.pid), there(child), os.getpgid(child) == leader.pid)
            member = subprocess.Popen([TOOL, '-c', inner], stdin=subprocess.PIPE, process_group=leader.pid)
            alone = subprocess.Popen([TOOL, '-c', inner], stdin=subprocess.PIPE)
            os.killpg(leader.pid, 0)
            os.killpg(leader.pid, signal.SIGKILL)
            print(leader.wait(20), member.wait(20), leader.stdout.read(), there(leader.pid), end=' ')
            # Nobody here can wait for the leader's child, which ends a moment after the call.
            until = time.monotonic() + 20
            while there(child) and time.monotonic() < until: time.sleep(0.02)
            print(there(child))
            try: os.killpg(leader.pid, signal.SIGKILL)
            except ProcessLookupError: print('no such group')
            try: os.getpgid(alone.pid)
            except OSError as error: print('unknown')
            print(alone.poll()); alone.terminate(); print(alone.wait(20), signal.Signals(9).name, signal.SIGKILL == 9)
            try: os.kill(os.getpid(), 17)
            except OSError as error: print(error.errno)
            signal.signal(signal.SIGTERM, lambda number, frame: print('handled', number))
            os.kill(os.getpid(), signal.SIGTERM)
            print('do' + 'ne')
            """, until: "done")
        XCTAssertEqual(text.split(separator: "\n").map(String.init),
                       ["True True True", "-9 -9 b'' False False", "no such group", "unknown", "None", "-15 SIGKILL True", "22", "handled 15", "done"])
        // And the app knows by what signal a Mac's Python ended itself.
        guard let python = installedPython() else { return }
        try withEnvironment("WSU_VIRTUAL_EXECUTABLES", "/usr/bin/python3=\(python)") {
            let process = FoundationCompat.Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-c", "import os, signal; os.kill(os.getpid(), signal.SIGKILL)"]
            process.standardInput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationReason, .uncaughtSignal)
            XCTAssertEqual(process.terminationStatus, 9)
        }
    }

    // MARK: A Mac's shell

    /// Git's shell, `usr\bin\sh.exe`, if Git is installed on this machine;
    /// or the program that stands before it, `bin\sh.exe`, which starts it
    /// with its tools on its `PATH` and waits.
    private func installedShell(wrapped: Bool = false) -> String? {
        let directories = ProcessLaunch.searchDirectories(childEnvironment: nil, parent: ProcessInfo.processInfo.environment)
        guard let git = ProcessLaunch.search("git", in: directories, isFile: ProcessLaunch.isFile) else { return nil }
        let parts = git.components(separatedBy: "\\")
        return (1..<parts.count).reversed().lazy.map { (parts[..<$0] + (wrapped ? [] : ["usr"]) + ["bin", "sh.exe"]).joined(separator: "\\") }
            .first(where: ProcessLaunch.isFile)
    }

    /// Runs `body` with `/bin/sh` mapped to `shell`, whose tools are found
    /// last on `PATH`, as in a run of an app's tests (Scripts/run-app-tests.ps1).
    private func withShell<T>(_ shell: String, _ body: () throws -> T) rethrows -> T {
        try withEnvironment("WSU_VIRTUAL_EXECUTABLES", "/bin/sh=\(shell)") {
            try withTools(of: shell, body)
        }
    }

    private func withTools<T>(of shell: String, _ body: () throws -> T) rethrows -> T {
        let path = ProcessInfo.processInfo.environment.first { $0.key.caseInsensitiveCompare("PATH") == .orderedSame }?.value ?? ""
        return try withEnvironment("PATH", path + ";" + shell.components(separatedBy: "\\").dropLast().joined(separator: "\\"), body)
    }

    /// Before a test's shell sends any signal: it ends here if its `kill` is
    /// the shell's own, which would reach whatever process has the number.
    private let guarded = #"case $(type kill) in "kill is a function"*) ;; *) echo NO FUNCTION; exit 9;; esac"# + "\n"

    func testAShellAVirtualExecutableNamesGetsTheKill() throws {
        XCTAssertTrue(MacShell.isShell(#"C:\Git\bin\SH.exe"#) && MacShell.isShell("C:/Git/usr/bin/bash.exe"))
        XCTAssertFalse(MacShell.isShell(#"C:\x\dash.exe"#) || MacShell.isShell(#"C:\sh.exe\python.exe"#))
        XCTAssertEqual(MacShell.environment(["A": "1", "BASH_FUNC_KILL%%": "x"]), ["A": "1", "BASH_FUNC_kill%%": MacShell.kill])
        // The probe stands for the shell.
        let shell = folder.appendingPathComponent("sh.exe")
        try FileManager.default.copyItem(at: try Probe.location(), to: shell)
        try withEnvironment("WSU_VIRTUAL_EXECUTABLES", "/bin/sh=" + Probe.windows(shell)) {
            let (mapped, first) = try Probe.run(URL(fileURLWithPath: "/bin/sh"), ["report"]) { $0.environment = ["A": "1"] }
            XCTAssertEqual(first.terminationStatus, 0, mapped.text)
            XCTAssertTrue(mapped.environment.keys.contains(MacShell.variable), mapped.text)
            let (direct, second) = try Probe.run(shell, ["report"])
            XCTAssertEqual(second.terminationStatus, 0, direct.text)
            XCTAssertFalse(direct.environment.keys.contains(MacShell.variable), direct.text)
        }
    }

    func testTheMappedShellsKillReachesOnlyItsOwnProcesses() throws {
        guard let shell = installedShell() else { throw XCTSkip("Git's sh is not installed on this machine") }
        try checkTheKill(of: shell)
    }

    func testTheKillOfAShellBehindAnotherProgramReachesOnlyItsOwnProcesses() throws {
        guard let shell = installedShell(wrapped: true) else { throw XCTSkip("Git's sh is not installed on this machine") }
        try checkTheKill(of: shell)
    }

    private func checkTheKill(of shell: String) throws {
        try withShell(shell) {
            func start(_ script: String, _ arguments: [String] = []) throws -> (process: FoundationCompat.Process, input: Pipe, output: Pipe) {
                let process = FoundationCompat.Process(), input = Pipe(), output = Pipe()
                process.executableURL = URL(fileURLWithPath: "/bin/sh")
                process.arguments = ["-c", guarded + script, "test"] + arguments
                process.standardInput = input
                process.standardOutput = output
                process.standardError = output
                try process.run()
                return (process, input, output)
            }
            func run(_ script: String, _ arguments: [String] = []) throws -> String {
                let (process, input, output) = try start(script, arguments)
                try input.fileHandleForWriting.close()
                let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                return text
            }
            // A shell of this test's that is not in the other's process tree.
            let other = try start(#"echo $$; read -r _; echo ended by itself"#)
            defer { if other.process.isRunning { other.process.terminate() } }
            let number = String(decoding: other.output.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            XCTAssertNotNil(Int(number), number)
            XCTAssertEqual(
                try run(#"kill -KILL -- "-$1" || echo 1; kill -9 "$1" || echo 2; kill -s TERM "$1" || echo 3; set -euf; kill "$1" || echo 4"#, [number]),
                "test: kill: (-\(number)) - No such process\n1\n" + (2...4).map { "test: kill: (\(number)) - No such process\n\($0)\n" }.joined())
            XCTAssertTrue(other.process.isRunning)
            try other.input.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
            XCTAssertEqual(String(decoding: other.output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "ended by itself\n")
            other.process.waitUntilExit()
            // Its own: itself, its child, and a child whose parent has gone.
            // A signal to a child that is still being started is lost, the
            // shell's own `kill`'s too (measured), so each gets a second.
            XCTAssertEqual(try run("""
                kill -0 $$ && echo self
                sleep 20 & sleep 1; kill $!; wait $! 2>/dev/null; echo $?
                orphan=$(sleep 20 >/dev/null 2>&1 & echo $!); sleep 1; kill -KILL "$orphan" && echo orphan
                sleep 1; kill -0 "$orphan" 2>/dev/null || echo gone
                trap 'echo caught; exit' TERM; kill -s TERM $$; echo not reached
                """), "self\n143\norphan\ngone\ncaught\n")
        }
    }

    func testAMacsPythonEndsAWrappedShellAndGivesItTheKill() throws {
        guard let shell = installedShell(wrapped: true) else { throw XCTSkip("Git's sh is not installed on this machine") }
        let text = try runFixture(#"""
            import os, subprocess, time
            for environment in (None, dict(os.environ)):
                print(subprocess.run(['/bin/sh', '-c', 'type kill | head -n 1'], env=environment, capture_output=True, text=True).stdout.strip())
            # The shell goes on for five seconds by itself.
            shell = subprocess.Popen(['/bin/sh', '-c', 'echo up; for n in 1 2 3 4 5; do read -t 1 -r _; done; echo went on'],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
            shell.stdout.readline(); shell.kill()
            print(shell.wait(), repr(shell.stdout.read()))
            print('do' + 'ne')
            """#, until: "done", shell: shell)
        XCTAssertEqual(text, "kill is a function\nkill is a function\n-9 ''\ndone\n")
    }

    func testTheMappedShellReadsTheAppsPathsInAScript() throws {
        let text = "cat '/C:/Users/me/x' http://h/C:/y\n"
        func given(_ arguments: [String], _ contents: String? = text) -> [String] {
            MacShell.arguments(arguments) { $0.hasSuffix("script") ? contents : nil }
        }
        XCTAssertEqual(given(["C:/a/script", "-x", "b"]), ["-c", MacShell.script, "C:/a/script", "-x", "b"])
        XCTAssertEqual(given(["-eu", "+f", "script"]), ["-eu", "+f", "-c", MacShell.script, "script"])
        XCTAssertEqual(given([#"C:\a\script"#, #"C:\b"#], "exit\n"), ["C:/a/script", #"C:\b"#])
        for arguments in [["-c", "script"], ["-o", "pipefail", "script"], ["-s", "script"], ["--", "script"], ["-", "script"], ["other"], ["-e"], []] {
            XCTAssertEqual(given(arguments), arguments)
        }
        XCTAssertEqual(given(["script"], "cat 'C:/x' http://h/C:/y a/C:/x\n"), ["script"], "nothing in it to change")

        guard let shell = installedShell() else { throw XCTSkip("Git's sh is not installed on this machine") }
        let macFolder = "/" + folder.path
        XCTAssertTrue(_wsuIsMacDrivePath(macFolder))
        let script = folder.appendingPathComponent("scenario.sh")
        // As an app writes one: a path in quotes, in JSON with its slashes escaped, and in a word that is no path.
        try Data("""
            #!/bin/sh
            n=$(cat '\(macFolder)/calls' 2>/dev/null || echo 0); echo $((n+1)) > '\(macFolder)/calls'
            echo "$n $#:$1 ${0##*/}"
            cat <<'EOF'
            {"path":"\(macFolder.replacingOccurrences(of: "/", with: #"\/"#))","url":"http://h/C:/x \\1"}
            EOF
            exit 3
            a syntax ( error that is never read

            """.utf8).write(to: script)
        try FileManager.default._wsuSetAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        func expected(_ count: Int) -> String {
            "\(count) 2:one two scenario.sh\n" + #"{"path":""# + folder.path.replacingOccurrences(of: "/", with: #"\/"#) + #"","url":"http://h/C:/x \1"}"# + "\n"
        }
        try withShell(shell) {
            for (count, name) in ["/bin/sh", script.path, "/bin/sh in its folder"].enumerated() {
                let process = FoundationCompat.Process(), output = Pipe()
                process.executableURL = URL(fileURLWithPath: count == 1 ? script.path : "/bin/sh")
                process.arguments = [[macFolder + "/scenario.sh"], [], ["scenario.sh"]][count] + ["one two", "b"]
                if count == 2 { process.currentDirectoryURL = folder }
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = output
                process.standardError = output
                try process.run()
                let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                XCTAssertEqual(text, expected(count), name)
                XCTAssertEqual(process.terminationStatus, 3, name)
            }
        }
        // And one that a Mac's Python starts, which gives it a path in its environment too.
        let started = try runFixture(#"""
            import os, pathlib, subprocess
            script = pathlib.Path('\#(macFolder)/scenario.sh')
            print(subprocess.run(['/bin/sh', str(script), 'one two', 'b'], capture_output=True, text=True).stdout, end='')
            print(subprocess.run(['/bin/sh', script, 'one two', 'b'], capture_output=True, text=True).stdout, end='')
            test = subprocess.run(['/bin/sh', '-c', 'test -f "$script" && echo found'], env=dict(os.environ, script=str(script)),
                                  capture_output=True, text=True)
            print(test.stdout, end='')
            print('do' + 'ne')
            """#, until: "done")
        XCTAssertEqual(started, expected(3) + expected(4) + "found\ndone\n")
    }

    /// A script with such a path in it runs as one without it does.
    func testAScriptReadForTheShellRunsAsAPlainFileDoes() throws {
        guard let shell = installedShell() else { throw XCTSkip("Git's sh is not installed on this machine") }
        let scripts = [
            """
            #!/bin/sh
            : 'PATH'
            echo "$0 $# $LINENO"
            wsu-no-such-command
            set -e
            trap 'echo ended $?' EXIT
            inner() { echo "inner $LINENO"; }
            inner

            false
            echo not reached

            """,
            "#!/bin/sh\n: 'PATH'\nset -eu\necho \"$unset\"\necho not reached\n",
            "#!/bin/sh\n: 'PATH'\nexec sh -c 'echo \"$0\"; exit 4' replaced\necho not reached\n",
        ]
        try withShell(shell) {
            for script in scripts {
                let results = try ["C:/x", "/C:/x"].map { path in
                    try Data(script.replacingOccurrences(of: "PATH", with: path).utf8).write(to: folder.appendingPathComponent("script"))
                    let process = FoundationCompat.Process(), output = Pipe()
                    process.executableURL = URL(fileURLWithPath: "/bin/sh")
                    process.arguments = ["script", "one", "two"]
                    process.currentDirectoryURL = folder
                    process.standardInput = FileHandle.nullDevice
                    process.standardOutput = output
                    process.standardError = output
                    try process.run()
                    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    process.waitUntilExit()
                    return "\(text)exit \(process.terminationStatus)"
                }
                XCTAssertFalse(results[0].contains("not reached") || results[0].hasSuffix("exit 0"), results[0])
                XCTAssertEqual(results[1], results[0])
            }
        }
    }

    func testAMacsPythonWritesItsPathsAsTheAppDoes() throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: false)
        try Data("N = 3\n".utf8).write(to: folder.appendingPathComponent("sub/wsu_helper.py"))
        let text = try runFixture(#"""
            import os, pathlib, runpy, sys
            FOLDER = '/\#(folder.path)'
            os.chdir(FOLDER)
            root = pathlib.Path.cwd()
            def check(name, *values):
                print(name, *(value if value is not True else 'yes' for value in values))
            check('folder', os.getcwd() == FOLDER, str(root) == FOLDER, f'{root}' == FOLDER, root == pathlib.Path(os.fspath(root)))
            helper = root / 'sub' / 'wsu_helper.py'
            check('path', str(helper) == FOLDER + '/sub/wsu_helper.py', helper.as_posix() == str(helper), helper.as_uri() == 'file://' + str(helper),
                  os.fspath(helper)[1:3] == ':\\', pathlib.Path(str(helper)) == helper, helper.match('sub/*.py'), helper.resolve() == helper)
            check('relative', str(helper.relative_to(root)), str(pathlib.PurePath('a', 'b')))
            check('found', [str(path.relative_to(root)) for path in (root / 'sub').rglob('*.py')])
            check('os.path', os.path.join(FOLDER, 'sub', 'x'.upper()) == FOLDER + '/sub/X', os.path.normpath(FOLDER + '/a/../b') == FOLDER + '/b',
                  os.path.abspath('q') == FOLDER + '/q', os.path.abspath(FOLDER + '/./q') == FOLDER + '/q', os.path.realpath('sub') == FOLDER + '/sub',
                  os.path.relpath(FOLDER + '/sub/x', FOLDER), os.path.relpath('sub/x', 'sub'), os.path.commonpath([FOLDER + '/a', FOLDER + '/b']) == FOLDER)
            # A path in Windows' form is answered in Windows' form.
            check('windows', os.path.join('C:\\a', 'b'), os.path.abspath('C:\\a\\..\\b'), os.path.relpath('C:\\a\\b', 'C:\\a'))
            sys.path.insert(0, str(helper.parent))
            import wsu_helper
            check('import', wsu_helper.N, runpy.run_path(str(helper))['N'])
            print('do' + 'ne')
            """#, until: "done")
        XCTAssertEqual(text, """
            folder yes yes yes yes
            path yes yes yes yes yes yes yes
            relative sub/wsu_helper.py a/b
            found ['sub/wsu_helper.py']
            os.path yes yes yes yes yes sub/x x yes
            windows C:\\a\\b C:\\b b
            import 3 3
            done

            """)
    }

    func testAMappedPythonIsAMacsPython() throws {
        guard let python = installedPython() else { throw XCTSkip("no Python is installed on this machine") }
        // A folder of the fixture's own, so that what it lists is its own.
        let work = folder.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        let macFolder = "/" + work.path
        let tmpName = temporaryName("MacPython")
        // A user's own sitecustomize, which must still run after the shim's.
        let userSite = folder.appendingPathComponent("user-site")
        try FileManager.default.createDirectory(at: userSite, withIntermediateDirectories: false)
        try Data("open(r'\(Probe.windows(work))\\user-site.txt', 'w').write('ran\\n')\n".utf8)
            .write(to: userSite.appendingPathComponent("sitecustomize.py"))
        // A fixture as LAD's are: a #!/usr/bin/python3 script with Mac paths in its own text.
        let script = work.appendingPathComponent("fixture")
        try Data("""
            #!/usr/bin/python3
            import json, os, pathlib, subprocess, sys
            FOLDER = '\(macFolder)'
            with open(FOLDER + '/text.txt', 'w') as f: f.write('a\\nb\\n')
            pathlib.Path(FOLDER + '/path.txt').write_text('c\\n')
            with open('/tmp/\(tmpName)', 'w') as f: f.write('tmp\\n')
            with open(FOLDER + '/text.txt') as f: back = f.read()
            print(json.dumps({'absolute': pathlib.Path(FOLDER).is_absolute(), 'exists': os.path.exists(FOLDER + '/path.txt'),
                              'listed': sorted(os.listdir(FOLDER)), 'stat': os.stat('/private/tmp/\(tmpName)').st_size,
                              'read': back, 'separator': os.sep}))
            child = subprocess.run(['/usr/bin/wsu-test-tool', '-c', 'import sys; print("|".join(sys.argv[1:]))',
                                    '\(macFolder)/x', '--out=/tmp/z', 'a/tmp/b'], capture_output=True, text=True)
            print(child.stdout.strip())
            sys.stderr.write('err\\n')
            """.utf8).write(to: script)
        try FileManager.default._wsuSetAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let table = "/usr/bin/python3=\(python);/usr/bin/wsu-test-tool=\(python)"
        try withEnvironment("WSU_VIRTUAL_EXECUTABLES", table) {
            let process = FoundationCompat.Process()
            process.executableURL = script
            var environment = ProcessInfo.processInfo.environment
            environment["PYTHONPATH"] = Probe.windows(userSite)
            process.environment = environment
            let output = Pipe(), errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            process.standardInput = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let errorData = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self), errorText = String(decoding: errorData, as: UTF8.self)
            XCTAssertEqual(process.terminationStatus, 0, text + errorText)
            XCTAssertFalse(data.contains(0x0D), "standard output writes \\n: \(text.debugDescription)")
            XCTAssertEqual(errorText, "err\n")
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            XCTAssertEqual(lines.count, 3, text)
            let report = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any], text)
            XCTAssertEqual(report["absolute"] as? Bool, true)
            XCTAssertEqual(report["exists"] as? Bool, true)
            XCTAssertEqual(report["listed"] as? [String], ["fixture", "path.txt", "text.txt", "user-site.txt"])
            XCTAssertEqual(report["stat"] as? Int, 4)
            XCTAssertEqual(report["read"] as? String, "a\nb\n")
            XCTAssertEqual(report["separator"] as? String, "\\", "nothing else changes: os.sep is Windows'")
            let tmpFolder = _wsuMacTemporaryFolder(forText: true)
            XCTAssertEqual(lines.count > 1 ? lines[1] : "", "\(work.path)/x|--out=\(tmpFolder)/z|a/tmp/b",
                           "a mapped program, given Windows' form")
            XCTAssertEqual(FileManager.default.contents(atPath: work.path + "/text.txt"), Data("a\nb\n".utf8))
            XCTAssertEqual(FileManager.default.contents(atPath: work.path + "/path.txt"), Data("c\n".utf8))
            XCTAssertEqual(FileManager.default.contents(atPath: temporary + "/" + tmpName), Data("tmp\n".utf8))
            XCTAssertEqual(FileManager.default.contents(atPath: work.path + "/user-site.txt"), Data("ran\n".utf8),
                           "the user's own sitecustomize ran")
        }
    }
}
