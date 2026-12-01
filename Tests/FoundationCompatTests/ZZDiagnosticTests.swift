@testable import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

// TEMPORARY: measurements for 2.5B. Not to be committed.
final class ZZDiagnosticTests: XCTestCase {
    private var root: URL!
    private var runtime: URL!
    private var writable: URL!
    private var probe: URL!
    private var identity = ""

    private let profile = """
        (version 1)
        (deny default)
        (allow file-read* (subpath (param "RUNTIME")) (subpath (param "OUT")) (subpath (param "PY")))
        (allow file-write* (subpath (param "OUT")))
        (allow process-exec (literal (param "PROBE")) (literal (param "PYTHON")))
        """

    override func setUpWithError() throws {
        let original = try Probe.location()
        identity = "WSU.Tests.\(UUID().uuidString.prefix(8))"
        Sandbox.identityName = identity
        root = try Probe.makeFolder("Diag")
        Sandbox.setJournalFolder(root.appendingPathComponent("grants"))
        runtime = root.appendingPathComponent("runtime")
        writable = root.appendingPathComponent("out")
        for folder in [runtime!, writable!] {
            try FileManager.default._wsuCreateDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try FileManager.default.copyItem(at: original, to: runtime.appendingPathComponent("probe.exe"))
        probe = runtime.appendingPathComponent("probe")
    }

    override func tearDown() {
        Sandbox.setJournalFolder(nil)
        if let root { try? FileManager.default.removeItem(at: root) }
        Sandbox.usesPlainAppContainerForComparison = false
        if !identity.isEmpty { Sandbox.removeProfile(named: identity) }
    }

    private let python = "C:\\Program Files\\Python312\\python.exe"

    private func arguments(_ command: String, _ rest: [String]) -> [String] {
        ["-D", "RUNTIME=\(runtime.path)", "-D", "OUT=\(writable.path)", "-D", "PROBE=\(probe.path)", "-D", "PY=C:/Program Files/Python312",
         "-D", "PYTHON=C:/Program Files/Python312/python.exe", "-p", profile, command] + rest
    }

    private func run(_ command: String, _ rest: [String]) throws -> (String, String, Int32, FoundationCompat.Process.TerminationReason) {
        let process = FoundationCompat.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = arguments(command, rest)
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": writable.path, "TMPDIR": writable.path, "LC_ALL": "C"]
        process.currentDirectoryURL = writable
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let out = output.fileHandleForReading.readDataToEndOfFile()
        let err = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (String(decoding: out, as: UTF8.self), String(decoding: err, as: UTF8.self), process.terminationStatus, process.terminationReason)
    }

    private func listener() throws -> (SOCKET, String) {
        var data = WSADATA()
        XCTAssertEqual(WSAStartup(0x0202, &data), 0)
        let listener = WinSDK.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP.rawValue)
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        var length = Int32(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer -> Bool in
                WinSDK.bind(listener, pointer, length) == 0 && WinSDK.listen(listener, 8) == 0 && getsockname(listener, pointer, &length) == 0
            }
        }
        return (listener, String(UInt16(bigEndian: address.sin_port)))
    }

    func testMeasure() throws {
        let (socket, port) = try listener()
        defer { closesocket(socket) }
        var lines: [String] = []
        let base = "C:\\Program Files\\Python312\\"
        let reads = [
            "--load=\(base)vcruntime140.dll", "--load=\(base)vcruntime140_1.dll", "--load=C:\\Windows\\System32\\version.dll",
            "--load=C:\\Windows\\System32\\bcrypt.dll", "--load=C:\\Windows\\System32\\ucrtbase.dll", "--load=C:\\Windows\\System32\\ws2_32.dll",
            "--load=api-ms-win-crt-runtime-l1-1-0.dll", "--load=api-ms-win-core-path-l1-1-0.dll",
            "--load=\(base)python312.dll", "--load=\(base)python3.dll", "--load=\(base)DLLs\\_socket.pyd", "--load=\(base)DLLs\\_ctypes.pyd",
            "--load=\(base)DLLs\\libffi-8.dll", "--load=\(base)DLLs\\_ssl.pyd",
            "--hklm-read=SOFTWARE\\Python\\PythonCore", "--hklm-read=SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion",
            "--hklm-read=SYSTEM\\CurrentControlSet\\Control\\Nls\\CodePage", "--hklm-read=SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Image File Execution Options",
        ]
        let registryRead = try XCTUnwrap(Self.capability("registryRead"))
        lines.append("registryRead = \(registryRead.text)")
        defer { Sandbox.temporaryMeasurementCapabilities = [] }
        let started = Date()
        let other = SecurityIdentifier(authority: 15, subAuthorities: [3, 1024, 0x5753_5553, 0x414E_4442, 7, 7, 7, 7, 7, 7])
        let configurations: [(Bool, [SecurityIdentifier], String)] = [
            (false, [], "none"), (false, [other], "a second capability of our own"), (false, [registryRead], "registryRead"),
        ]
        for (plain, extras, label) in configurations {
            let extra = !extras.isEmpty
            Sandbox.usesPlainAppContainerForComparison = plain
            Sandbox.temporaryMeasurementCapabilities = extras
            lines.append(String(format: "at %.2f s: \(label)", Date().timeIntervalSince(started)))
            let (out, _, status, reason) = try run(probe.path, ["--connect=\(port)"] + (extra || plain ? reads : []))
            let report = ProbeReport(out)
            lines.append("plain=\(plain) registryRead=\(extra) status=\(status) \(reason) appcontainer=\(String(describing: report.inAppContainer)) caps=\(report.capabilities)")
            for result in report.results { lines.append("  \(result.operation) \(result.argument) \(result.outcome)") }
            let py = try run("C:/Program Files/Python312/python.exe", ["-c", "import sys, os, socket, ssl, ctypes, json, sqlite3; print(sys.version, sys.prefix, os.getcwd(), sys.flags.utf8_mode)"])
            lines.append("  python: status=\(py.2) \(py.3) out=\(py.0) err=\(py.1.suffix(1500))")
        }
        XCTFail("MEASURE\n" + lines.joined(separator: "\n"))
    }

    func testStorageKeyWithRegistryRead() throws {
        Sandbox.temporaryMeasurementCapabilities = [try XCTUnwrap(Self.capability("registryRead"))]
        defer { Sandbox.temporaryMeasurementCapabilities = [] }
        let storage = "Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\CurrentVersion\\AppContainer\\Storage\\\(identity.lowercased())"
        let key = storage + "\\left-\(UUID().uuidString.prefix(8))"
        var lines: [String] = []
        let currentUser = HKEY(bitPattern: UInt(bitPattern: Int(Int32(bitPattern: 0x8000_0001))))
        func open(_ path: String) -> String {
            var opened: HKEY?
            let code = path.withCString(encodedAs: UTF16.self) { RegOpenKeyExW(currentUser, $0, 0, 0x0002_0019, &opened) }
            if let opened { RegCloseKey(opened) }
            return "\(code)"
        }
        let first = try run(probe.path, ["--reg-read=\(key)", "--reg-write=\(key)", "--reg-read=\(key)", "--reg-write=\(storage)\\x\\y"])
        lines.append("first: " + ProbeReport(first.0).results.map { "\($0.operation) \($0.outcome)" }.joined(separator: ", "))
        lines.append("test opens storage: \(open(storage)), key: \(open(key))")
        let second = try run(probe.path, ["--reg-read=\(key)"])
        lines.append("second: " + ProbeReport(second.0).results.map { "\($0.operation) \($0.outcome)" }.joined(separator: ", "))
        Sandbox.temporaryMeasurementCapabilities = []
        let third = try run(probe.path, ["--reg-read=\(key)", "--reg-write=\(key)2"])
        lines.append("without registryRead: " + ProbeReport(third.0).results.map { "\($0.operation) \($0.outcome)" }.joined(separator: ", "))
        XCTFail("MEASURE\n" + lines.joined(separator: "\n"))
    }

    func testLADWithRegistryRead() throws {
        let worker = try LADWorker()
        defer { worker.tearDown() }
        Sandbox.temporaryMeasurementCapabilities = [try XCTUnwrap(Self.capability("registryRead"))]
        defer { Sandbox.temporaryMeasurementCapabilities = [] }
        let (status, log, imported) = try worker.importCadQuery()
        var lines = ["import status=\(status) log=\(log.suffix(3000))"]
        if let imported {
            lines.append("volume \(imported.volume)")
            lines += imported.outside.map { "outside: \($0)" }
            lines += imported.registry.map { "registry: \($0)" }
        }
        let built = try worker.buildThroughFIFO()
        lines.append("build status=\(built.status) fifo=\(built.workerOpenedTheFIFO) result=\(String(describing: built.result))")
        lines.append("seen=\(String(describing: built.seen)) brep=\(String(describing: built.brepHeader)) processes=\(built.processesInJob)")
        lines.append("log=\(built.log.suffix(3000))")
        XCTFail("MEASURE\n" + lines.joined(separator: "\n"))
    }

    private typealias Derive = @convention(c) (
        UnsafePointer<UInt16>?, UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutableRawPointer?>?>?, UnsafeMutablePointer<DWORD>?,
        UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutableRawPointer?>?>?, UnsafeMutablePointer<DWORD>?
    ) -> WindowsBool

    static func capability(_ name: String) -> SecurityIdentifier? {
        guard let module = "kernelbase.dll".withCString(encodedAs: UTF16.self, { LoadLibraryW($0) }),
              let address = GetProcAddress(module, "DeriveCapabilitySidsFromName")
        else { return nil }
        let derive = unsafeBitCast(address, to: Derive.self)
        var groups: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
        var groupCount: DWORD = 0
        var sids: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
        var sidCount: DWORD = 0
        guard name.withCString(encodedAs: UTF16.self, { derive($0, &groups, &groupCount, &sids, &sidCount) }).boolValue,
              let sids, sidCount > 0, let first = sids[0]
        else { return nil }
        return SecurityIdentifier(copying: first)
    }
}
