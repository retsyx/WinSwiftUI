import FoundationCompat
import WSUDarwin
import XCTest

/// `posix_spawn` and `waitpid`: Docs/process-and-sandbox.md, "`posix_spawn`".
final class SpawnTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = try Probe.makeFolder("Spawn")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Starts a program as C does, with `argv` and `envp`, and returns its
    /// identifier.
    private func spawn(_ path: String, _ arguments: [String], environment: [String]? = nil) throws -> pid_t {
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { WSUDarwin.strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = (environment ?? []).map { WSUDarwin.strdup($0) } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var child: pid_t = 0
        let result = environment == nil ? posix_spawn(&child, path, nil, nil, &argv, nil) : posix_spawn(&child, path, nil, nil, &argv, &envp)
        guard result == 0 else { throw POSIXError(.init(rawValue: result)!) }
        return child
    }

    private var shell: String { ProcessInfo.processInfo.environment["ComSpec"] ?? "C:/Windows/System32/cmd.exe" }

    func testAChildGetsItsArgumentsAndItsWholeEnvironmentAndIsWaitedFor() throws {
        let file = folder.appendingPathComponent("two words.txt")
        let child = try spawn(try Probe.location().path, ["anything", "--write=\(Probe.windows(file))", "--exit=7"])
        var status: Int32 = -1
        XCTAssertEqual(waitpid(child, &status, 0), child)
        XCTAssertEqual(status, 7 << 8)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(waitpid(child, &status, 0), -1, "it was waited for")
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.ECHILD)

        let asking = ["cmd", "/c", "if defined USERNAME (exit 1) else if \"%GREETING%\"==\"a=b\" (exit 5) else (exit 6)"]
        XCTAssertEqual(waitpid(try spawn(shell, asking, environment: ["GREETING=a=b"]), &status, 0) > 0 ? status : -1, 5 << 8)
        XCTAssertEqual(waitpid(try spawn(shell, asking), &status, 0) > 0 ? status : -1, 6 << 8, "nil is an empty environment")
    }

    func testAChildThatIsEndedAndOneThatStillRuns() throws {
        let probe = try Probe.location().path
        let slow = try spawn(probe, ["probe", "--sleep=60000"])
        var status: Int32 = -1
        XCTAssertEqual(waitpid(slow, &status, WNOHANG), 0)
        XCTAssertEqual(status, -1)
        let quick = try spawn(probe, ["probe", "--exit=3"])
        XCTAssertEqual(waitpid(-1, &status, 0), quick, "the one that ended")
        XCTAssertEqual(status, 3 << 8)
        XCTAssertEqual(kill(slow, SIGKILL), 0)
        XCTAssertEqual(waitpid(slow, &status, 0), slow)
        XCTAssertEqual(status, SIGKILL)
        XCTAssertEqual(waitpid(-1, nil, WNOHANG), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.ECHILD)
    }

    func testWhatCannotBeStartedOrWaitedFor() throws {
        WSUDarwin.errno = 0
        XCTAssertThrowsError(try spawn(folder.path + "/none", ["none"])) { XCTAssertEqual(($0 as? POSIXError)?.code, .ENOENT) }
        let text = folder.appendingPathComponent("text")
        try Data("no program".utf8).write(to: text)
        XCTAssertThrowsError(try spawn(text.path, ["text"])) { XCTAssertNotNil($0 as? POSIXError) }
        XCTAssertEqual(WSUDarwin.errno, 0, "the error is the result")
        XCTAssertEqual(waitpid(WSUDarwin.getpid(), nil, 0), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.ECHILD)
        XCTAssertEqual(waitpid(0, nil, 0), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.ENOTSUP)
    }
}
