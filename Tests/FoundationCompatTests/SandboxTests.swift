@testable import FoundationCompat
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
        let original = try Probe.location()
        identity = "WSU.Tests.\(UUID().uuidString.prefix(8))"
        Sandbox.identityName = identity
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
        if let root { try? FileManager.default.removeItem(at: root) }
        Sandbox.usesPlainAppContainerForComparison = false
        if !identity.isEmpty { Sandbox.removeProfile(named: identity) }
    }

    private func sandboxArguments(_ operations: [String], profile: String? = nil, command: String? = nil) -> [String] {
        ["-D", "RUNTIME=\(runtime.path)", "-D", "IN=\(readable.path)", "-D", "OUT=\(writable.path)", "-D", "PROBE=\(probe.path)",
         "-p", profile ?? self.profile, command ?? probe.path] + operations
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
        let linkPath = Probe.windows(link), targetPath = Probe.windows(target)
        try FileManager.default.createDirectory(atPath: linkPath, withIntermediateDirectories: false)
        let handle = linkPath.withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw XCTSkip("could not open \(linkPath): \(GetLastError())") }
        defer { CloseHandle(handle) }
        // A mount-point reparse buffer: the tag, the length of what follows,
        // four offsets and lengths, then the target twice, each terminated.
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
        guard DeviceIoControl(handle, 0x0009_00A4, &buffer, DWORD(buffer.count), nil, 0, &returned, nil) else {  // FSCTL_SET_REPARSE_POINT
            throw XCTSkip("this volume refused a junction: error \(GetLastError())")
        }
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

    func testTheEnvironmentAndArgumentsReachTheSandboxedChild() throws {
        let (report, _) = try sandboxed(["one", "two words"])
        XCTAssertEqual(Array(report.arguments.dropFirst()), ["one", "two words"])
        XCTAssertEqual(report.arguments.first?.lowercased(), Probe.windows(runtime.appendingPathComponent("probe.exe")).lowercased())
        // What the app set arrives as it was set.
        XCTAssertEqual(report.environment["TMPDIR"], writable.appendingPathComponent("tmp").path)
        XCTAssertEqual(report.environment["PATH"]?.lowercased(), ProcessLaunch.systemDirectory(ProcessInfo.processInfo.environment).lowercased())
        // Windows gives a process in an AppContainer that container's folder
        // as LOCALAPPDATA, with TEMP and TMP inside it, whatever environment
        // it was created with. The launcher has deleted that folder: the
        // names point at nothing, and the child cannot make them.
        let container = "\\packages\\\(identity.lowercased())\\ac"
        for (name, suffix) in [("LOCALAPPDATA", container), ("TEMP", container + "\\temp"), ("TMP", container + "\\temp")] {
            let value = try XCTUnwrap(report.environment[name], name)
            XCTAssertTrue(value.lowercased().hasSuffix(suffix), "\(name)=\(value)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: value), "\(value) exists")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(Sandbox.profileFolder(named: identity)).path))
        XCTAssertEqual(report.workingDirectory?.lowercased(), Probe.windows(writable).lowercased())
        XCTAssertNil(report.environment["WSU_VIRTUAL_EXECUTABLES"])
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
        let profile = try XCTUnwrap(Sandbox.profileFolder(named: identity))
        let folders = ["%LOCALAPPDATA%", "%TEMP%", "%TMP%", Probe.windows(profile), path(profile, "AC"), path(profile, "AC\\Temp")]
        // The container's own registry key, where a profile has one, and a key of the user's.
        let keys = [
            "Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\CurrentVersion\\AppContainer\\Storage\\\(identity.lowercased())\\\(name)",
            "Software\\WSUProbe-\(name)",
        ]
        let first = try sandboxed(
            folders.map { "--write=\($0)\\\(name)" } + keys.map { "--reg-write=\($0)" } + ["--write=\(path(writable, "tmp\\kept.txt"))"]).report
        let second = try sandboxed(folders.map { "--read=\($0)\\\(name)" } + keys.map { "--reg-read=\($0)" }).report
        XCTAssertTrue(first.finished && second.finished)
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
            XCTAssertFalse(Sandbox.registryKeyExists(in: storage, named: Sandbox.registryStorageName(named: identity)), "the AppContainer's registry storage")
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

        // The storage, as Windows makes it with the profile, and in it a
        // registry link to that key, as a sandboxed process might leave one.
        _ = try Sandbox.identity(named: identity)
        let storage = Sandbox.registryStorageParent + "\\" + Sandbox.registryStorageName(named: identity)
        var storageKey: HKEY?
        XCTAssertEqual(storage.withCString(encodedAs: UTF16.self) {
            RegCreateKeyExW(Sandbox.currentUserKey, $0, 0, nil, 0, 0x0002_0006 | 0x0000_0020, nil, &storageKey, nil)  // KEY_WRITE | KEY_CREATE_LINK
        }, ERROR_SUCCESS)
        defer { try? Sandbox.removeRegistryStorage(named: identity) }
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

        // The removal every launch makes once the profile is registered. It
        // is called here directly: a launch would first register the profile
        // again, and Windows refused that, "access denied", over this storage
        // key, which the test made with a link in it; the launch then failed
        // and nothing started before the removal was reached.
        try Sandbox.removeRegistryStorage(named: identity)
        func storageExists() -> Bool {
            var parent: HKEY?
            XCTAssertEqual(Sandbox.registryStorageParent.withCString(encodedAs: UTF16.self) {
                RegOpenKeyExW(Sandbox.currentUserKey, $0, 0, 0x0002_0019, &parent)
            }, ERROR_SUCCESS)
            defer { if let parent { RegCloseKey(parent) } }
            return parent.map { Sandbox.registryKeyExists(in: $0, named: Sandbox.registryStorageName(named: identity)) } ?? true
        }
        // The storage is gone, the link with it; the key it led to is untouched.
        XCTAssertFalse(storageExists(), storage)
        XCTAssertEqual(registryText(target, "kept"), "the user's")

        // And a launch after it runs, and leaves no storage behind.
        let (report, _) = try sandboxed([])
        XCTAssertTrue(report.finished)
        XCTAssertFalse(storageExists(), storage)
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
        let profile = try XCTUnwrap(Sandbox.profileFolder(named: identity))
        _ = try Sandbox.identity(named: identity)
        try FileManager.default.createDirectory(at: profile.appendingPathComponent("AC/Temp"), withIntermediateDirectories: true)
        try Data("left".utf8).write(to: profile.appendingPathComponent("AC/Temp/left.txt"))
        try makeJunction(profile.appendingPathComponent("AC/link"), to: kept)
        XCTAssertTrue(FileManager.default.fileExists(atPath: profile.appendingPathComponent("AC/link/file.txt").path))

        let (report, _) = try sandboxed([])
        XCTAssertTrue(report.finished)
        // The folders are gone, the junction with them; what it pointed at is untouched.
        XCTAssertFalse(Sandbox.exists(Probe.windows(profile)), "\(profile.path) is still there")
        XCTAssertEqual(try String(contentsOf: kept.appendingPathComponent("file.txt"), encoding: .utf8), "the user's")
    }

    // MARK: No network

    /// A listener of the test's own, on the loopback address and nowhere else.
    private func makeLoopbackListener() throws -> (socket: SOCKET, port: String) {
        var data = WSADATA()
        XCTAssertEqual(WSAStartup(0x0202, &data), 0)
        let listener = WinSDK.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP.rawValue)
        XCTAssertNotEqual(listener, INVALID_SOCKET)
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        var length = Int32(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer -> Bool in
                WinSDK.bind(listener, pointer, length) == 0 && WinSDK.listen(listener, 8) == 0 && getsockname(listener, pointer, &length) == 0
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

        // And why: its token has no network capability. It has two: the one
        // made for this launch, and registryRead.
        XCTAssertEqual(report.capabilities.count, 2, "\(report.capabilities)")
        XCTAssertTrue(report.capabilities.contains(SecurityIdentifier.registryRead.text), "\(report.capabilities)")
        XCTAssertTrue(report.capabilities.allSatisfy { $0.hasPrefix("S-1-15-3-1024-") }, "\(report.capabilities)")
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
        // The folder it could only read was granted to the app's identity,
        // for reading, and that grant stays: it is the runtime.
        let container = try Sandbox.identity(named: identity).text
        XCTAssertTrue(Probe.accessList(Probe.windows(runtime))?.contains("(A;OICI;0x1200a9;;;\(container))") == true, Probe.accessList(Probe.windows(runtime)) ?? "")
        XCTAssertFalse(Probe.accessList(Probe.windows(outside))?.contains("S-1-15-") == true)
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

    func testAProfileThatCannotBeHonouredStartsNothing() {
        let marker = path(writable, "ran.txt")
        let operations = ["--write=\(marker)"]
        var message = refusal(sandboxArguments(operations, profile: "(version 1)\n(allow default)"))
        XCTAssertTrue(message.contains("(allow default)") && message.contains("Nothing was started"), message)
        message = refusal(sandboxArguments(operations, profile: profile + "\n(allow process-fork)"))
        XCTAssertTrue(message.contains("process-fork"), message)
        message = refusal(sandboxArguments(operations, profile: profile + "\n(allow file-read* (subpath"))
        XCTAssertTrue(message.contains("not closed"), message)
        message = refusal(["-f", path(outside, "missing.sb"), probe.path] + operations)
        XCTAssertTrue(message.contains("missing.sb"), message)
        // A program the profile does not name.
        message = refusal(sandboxArguments(operations, command: "/usr/bin/tar"))
        XCTAssertTrue(message.contains("process-exec"), message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "something ran")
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
