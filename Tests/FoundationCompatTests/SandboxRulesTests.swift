@testable import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

/// The rules of a profile that narrow, with the probe as the sandboxed
/// program: Docs/process-and-sandbox.md, "From a profile to a policy" and
/// "Measured: what a child may do to what it may write".
///
/// As in `SandboxTests`, every assertion is on what the probe reports it
/// could do, and each denial has its control: the same operation with the
/// user's rights, or under a profile without the rule.
final class SandboxRulesTests: XCTestCase {
    private var root: URL!
    private var runtime: URL!
    private var writable: URL!
    private var outside: URL!
    private var probe: URL!
    private var lock: TestLaunchNamesLock?

    private let plainProfile = """
        (version 1)
        (deny default)
        (allow file-read* (subpath (param "RUNTIME")) (subpath (param "OUT")))
        (allow file-write* (subpath (param "OUT")))
        (allow process-exec (literal (param "PROBE")))
        """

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
        Sandbox.launchNamePrefix = "wsu.run."
        lock?.release()
        lock = nil
    }

    private func sandboxed(_ operations: [String], profile: String) throws -> (report: ProbeReport, process: FoundationCompat.Process) {
        let arguments = ["-D", "RUNTIME=\(runtime.path)", "-D", "OUT=\(writable.path)", "-D", "PROBE=\(probe.path)", "-p", profile, probe.path]
        return try Probe.run(URL(fileURLWithPath: "/usr/bin/sandbox-exec"), arguments + operations) {
            $0.currentDirectoryURL = self.writable
            $0.environment = ["PATH": "/usr/bin:/bin", "HOME": self.writable.path, "TMPDIR": self.writable.path]
        }
    }

    private func unsandboxed(_ operations: [String]) throws -> ProbeReport {
        try Probe.run(probe, operations) { $0.currentDirectoryURL = self.writable }.report
    }

    private func path(_ folder: URL, _ name: String) -> String { Probe.windows(folder.appendingPathComponent(name)) }

    /// A scratch measurement, while the rules are being built.
    func testMeasure() throws {
        var generator = SystemRandomNumberGenerator()
        let random = (0..<6).map { _ in UInt32.random(in: 0...UInt32.max, using: &generator) }
        Sandbox.setNextLaunchRandom(random)
        let launch = SecurityIdentifier(authority: 15, subAuthorities: _wsuLaunchCapabilityTag + random)
        let container = try XCTUnwrap(Sandbox.derivedIdentity(named: Sandbox.launchName(random)))
        let restricted = SecurityIdentifier.allRestrictedApplicationPackages

        let names = ["container.txt", "restricted.txt", "own-list.txt"]
        for name in names + ["plain.txt"] {
            try Data("0123456789".utf8).write(to: writable.appendingPathComponent(name))
        }
        for (name, identifier) in [("container.txt", container), ("restricted.txt", restricted)] {
            let handle = try XCTUnwrap(AccessList.open(path(writable, name)))
            XCTAssertEqual(AccessList.edit(handle, removing: { _ in false }, adding: nil, denying: (identifier, 0x000D_0156)), 0)
            CloseHandle(handle)
        }
        XCTAssertEqual(_wsuChangeMode(ofItemAtPath: path(writable, "own-list.txt"), to: 0o400), 0)
        XCTAssertEqual(_wsuChangeMode(ofItemAtPath: path(writable, "own-list.txt"), to: 0o600), 0)
        do {
            let handle = try XCTUnwrap(AccessList.open(path(writable, "own-list.txt")))
            XCTAssertEqual(AccessList.edit(handle, removing: { _ in false }, adding: (launch, AccessList.read, 0)), 0)
            CloseHandle(handle)
        }
        for name in names { print("LIST", name, Probe.accessList(path(writable, name)) ?? "?") }
        let out = Probe.windows(writable)
        var operations: [String] = []
        for name in names {
            operations += [
                "--read=\(path(writable, name))", "--append=\(path(writable, name))", "--truncate=\(path(writable, name))",
                "--hardlink=\(path(writable, name + ".link"))|\(path(writable, name))",
                "--attributes=\(path(writable, name))|1", "--times=\(path(writable, name))",
                "--rename=\(path(writable, name))|\(path(writable, name + ".moved"))",
                "--write=\(path(writable, name + ".new"))", "--rename=\(path(writable, name + ".new"))|\(path(writable, name))",
                "--delete=\(path(writable, name))", "--write=\(path(writable, name))",
            ]
        }
        let (report, process) = try sandboxed(operations, profile: plainProfile)
        print("SANDBOXED exit \(process.terminationStatus)")
        for result in report.results { print("  S", result.operation, result.argument.replacingOccurrences(of: out, with: "OUT"), result.outcome, result.data) }
        for name in names { print("AFTER", name, Probe.accessList(path(writable, name)) ?? "?") }
        print("AFTER OUT", Probe.accessList(out) ?? "?")
    }
}
