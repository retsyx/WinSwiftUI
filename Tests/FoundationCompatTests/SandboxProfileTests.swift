@testable import FoundationCompat
import XCTest

/// The profile reader: Docs/process-and-sandbox.md, "From a profile to a policy".
final class SandboxProfileTests: XCTestCase {
    /// The profile LAD ships as `Engine/script.sb`, as it was when these
    /// tests were written. `testTheProfileInLADsCheckout` reads the real one.
    static let workerProfile = """
        (version 1)
        (deny default)
        ; The worker reads its runtime and writes one folder.
        (allow file-read-metadata
            (path-ancestors (param "RUNTIME"))
            (path-ancestors (param "PYTHON_BASE"))
            (path-ancestors (param "WORKER"))
            (path-ancestors (param "OUTPUT"))
            (path-ancestors "/usr/lib")
            (path-ancestors "/usr/share")
            (path-ancestors "/Library/Fonts")
            (path-ancestors "/Library/Apple/System/Library"))
        (allow file-map-executable
            (subpath (param "RUNTIME"))
            (subpath (param "PYTHON_BASE"))
            (subpath "/System")
            (subpath "/usr/lib")
            (subpath "/Library/Apple/System/Library"))
        (allow file-read*
            ; dyld/libignition opens the root directory as its openat(2) base.
            (literal "/")
            (subpath (param "RUNTIME"))
            (subpath (param "PYTHON_BASE"))
            (subpath (param "WORKER"))
            (subpath (param "OUTPUT"))
            (subpath "/System")
            (subpath "/usr/lib")
            (subpath "/usr/share")
            (subpath "/Library/Fonts")
            (subpath "/Library/Apple/System/Library")
            (literal "/dev/null")
            (literal "/dev/random")
            (literal "/dev/urandom"))
        (allow file-write* (subpath (param "OUTPUT")) (literal "/dev/null"))
        ; No path in OUTPUT may lead outside it.
        (deny file-write-create (vnode-type SYMLINK))
        (allow process-exec (literal (param "PYTHON")) (literal (param "ENTRY_PYTHON")))
        (allow signal (target self))
        (allow sysctl-read)
        (allow mach-lookup
            (global-name "com.apple.system.logger")
            (global-name "com.apple.logd")
            (global-name "com.apple.FontObjectsServer"))
        """

    static let workerParameters = [
        "RUNTIME": "C:/Users/me/Library/LAD/Runtimes/1/venv", "PYTHON_BASE": "C:/Users/me/Library/LAD/Runtimes/1/python",
        "WORKER": "C:/Program Files/LAD/Engine", "OUTPUT": "C:/Users/me/AppData/Local/Temp/build-1",
        "PYTHON": "C:/Users/me/Library/LAD/Runtimes/1/python/bin/python3", "ENTRY_PYTHON": "C:/Users/me/Library/LAD/Runtimes/1/venv/bin/python",
    ]

    private func subtree(_ path: String) -> SandboxPolicy.Location { .init(path: path, coversSubtree: true) }

    private func refusal(_ profile: String, parameters: [String: String] = [:], file: StaticString = #filePath, line: UInt = #line) -> String {
        do {
            let policy = try SandboxProfile.policy(profile: profile, parameters: parameters)
            XCTFail("the profile was accepted: \(policy)", file: file, line: line)
            return ""
        } catch let error as SandboxProfileError {
            return error.message
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
            return ""
        }
    }

    func testLADsProfileGivesTheExpectedPolicy() throws {
        let policy = try SandboxProfile.policy(profile: Self.workerProfile, parameters: Self.workerParameters)
        XCTAssertEqual(policy.readable, [
            subtree("C:\\Users\\me\\Library\\LAD\\Runtimes\\1\\venv"), subtree("C:\\Users\\me\\Library\\LAD\\Runtimes\\1\\python"),
            subtree("C:\\Program Files\\LAD\\Engine"), subtree("C:\\Users\\me\\AppData\\Local\\Temp\\build-1"),
        ])
        XCTAssertEqual(policy.writable, [subtree("C:\\Users\\me\\AppData\\Local\\Temp\\build-1")])
        XCTAssertEqual(policy.executables, [
            "C:\\Users\\me\\Library\\LAD\\Runtimes\\1\\python\\bin\\python3", "C:\\Users\\me\\Library\\LAD\\Runtimes\\1\\venv\\bin\\python",
        ])
        XCTAssertFalse(policy.allowsNetwork)
        XCTAssertTrue(policy.deniesSymbolicLinks)
        // The Mac's own locations grant nothing here, and are recorded.
        XCTAssertEqual(Set(policy.dropped), [
            "/", "/System", "/usr/lib", "/usr/share", "/Library/Fonts", "/Library/Apple/System/Library", "/dev/null", "/dev/random",
            "/dev/urandom",
        ])
    }

    func testTheProfileInLADsCheckout() throws {
        // The package's root is three folders above this file.
        // LAD is there once its recipe has been built in this checkout;
        // WSU_LAD_UPSTREAM names LAD's sources elsewhere.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var profile = root.appendingPathComponent("Apps/LAD/Upstream/Engine/script.sb")
        if let sources = ProcessInfo.processInfo.environment["WSU_LAD_UPSTREAM"] {
            profile = URL(fileURLWithPath: sources).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Engine/script.sb")
        }
        guard let text = try? String(contentsOf: profile, encoding: .utf8) else {
            throw XCTSkip("LAD is not checked out at \(profile.path)")
        }
        XCTAssertEqual(
            try SandboxProfile.policy(profile: text, parameters: Self.workerParameters),
            try SandboxProfile.policy(profile: Self.workerProfile, parameters: Self.workerParameters))
    }

    func testPathsInAnyFormAndLiterals() throws {
        let policy = try SandboxProfile.policy(
            profile: """
                (version 1) (deny default)
                (allow file-read* (subpath "/c/data/in/") (literal "C:\\\\data\\\\one.txt") (literal (param "FILE")))
                (allow file-read* file-write* (subpath "/C:/data/out"))
                (allow network-outbound)
                """,
            parameters: ["FILE": "D:/x/y.bin"])
        XCTAssertEqual(policy.readable, [
            subtree("C:\\data\\in"), .init(path: "C:\\data\\one.txt", coversSubtree: false), .init(path: "D:\\x\\y.bin", coversSubtree: false),
            subtree("C:\\data\\out"),
        ])
        XCTAssertEqual(policy.writable, [subtree("C:\\data\\out")])
        XCTAssertTrue(policy.allowsNetwork)
    }

    func testANetworkRuleThatAllowsOnlyPartOfTheNetworkIsRefused() throws {
        // The whole network, in any of the operation's spellings, is understood.
        for rule in ["(allow network*)", "(allow network-outbound)", "(allow network-inbound network-bind)"] {
            XCTAssertTrue(try SandboxProfile.policy(profile: "(version 1)(deny default)" + rule, parameters: [:]).allowsNetwork, rule)
        }
        XCTAssertFalse(try SandboxProfile.policy(profile: "(version 1)(deny default)", parameters: [:]).allowsNetwork)
        // A part of it is not: the loopback address alone, one host, a
        // socket's path. Here there is only the whole network to give, which
        // is more than the rule allows, and without the loopback address at
        // that; so the rule is refused, by the filter's name.
        for (rule, filter) in [
            ("(allow network-outbound (remote ip \"localhost:*\"))", "remote"),
            ("(allow network* (local ip \"*:8080\"))", "local"),
            ("(allow network-outbound (literal \"/private/var/run/mDNSResponder\"))", "literal"),
            ("(allow network-outbound (remote unix-socket (path-literal \"/private/var/run/syslog\")))", "remote"),
            ("(allow network-bind (subpath \"C:/x\"))", "subpath"),
        ] {
            let message = refusal("(version 1)(deny default)" + rule)
            XCTAssertTrue(message.contains("(\(filter) ") && message.contains("is not supported for network"), "\(rule): \(message)")
        }
    }

    func testAProfileThatAllowsByDefaultIsRefused() {
        XCTAssertTrue(refusal("(version 1)\n(allow default)").contains("(allow default)"))
        XCTAssertTrue(refusal("(version 1)\n(deny default)\n(allow default)").contains("(allow default)"))
        XCTAssertTrue(refusal("(version 1)\n(allow file-read* (subpath \"C:/x\"))").contains("(deny default) is missing"))
        XCTAssertTrue(refusal("(deny default)").contains("(version 1) is missing"))
        XCTAssertTrue(refusal("(version 2)\n(deny default)").contains("(version 2)"))
    }

    func testAnUnknownOperationIsRefusedByName() {
        XCTAssertTrue(refusal("(version 1)(deny default)(allow process-fork)").contains("process-fork"))
        XCTAssertTrue(refusal("(version 1)(deny default)(allow file-read-data (subpath \"C:/x\"))").contains("file-read-data"))
        XCTAssertTrue(refusal("(version 1)(deny default)(allow iokit-open)").contains("iokit-open"))
        XCTAssertTrue(refusal("(version 1)(deny default)(allow file-ioctl (literal \"C:/x\"))").contains("file-ioctl"))
    }

    func testAnUnknownFilterOrFormIsRefusedByName() {
        XCTAssertTrue(refusal("(version 1)(deny default)(allow file-read* (regex #\"^/private\"))").contains("regex"))
        XCTAssertTrue(refusal("(version 1)(deny default)(allow file-write* (prefix \"C:/x\"))").contains("prefix"))
        XCTAssertTrue(refusal("(version 1)(deny default)(allow process-exec (subpath \"C:/x\"))").contains("subpath"))
        XCTAssertTrue(refusal("(version 1)(deny default)(import \"system.sb\")").contains("(import ...)"))
        XCTAssertTrue(refusal("(version 1)(deny default)(define x 1)").contains("(define ...)"))
        // A rule that narrows cannot be skipped, so it cannot be accepted.
        XCTAssertTrue(refusal("(version 1)(deny default)(deny file-write* (subpath \"C:/x\"))").contains("deny file-write*"))
        // Rules that would allow everything.
        XCTAssertTrue(refusal("(version 1)(deny default)(allow file-read*)").contains("every file"))
        XCTAssertTrue(refusal("(version 1)(deny default)(allow process-exec)").contains("every program"))
    }

    func testTheDenialOfSymbolicLinksIsTheOneNarrowingRuleUnderstood() throws {
        let start = "(version 1)(deny default)", rule = "(deny file-write-create (vnode-type SYMLINK))"
        XCTAssertTrue(try SandboxProfile.policy(profile: start + rule, parameters: [:]).deniesSymbolicLinks)
        XCTAssertTrue(try SandboxProfile.policy(profile: start + "( deny  file-write-create\n ; none\n (vnode-type SYMLINK) )", parameters: [:]).deniesSymbolicLinks)
        XCTAssertFalse(try SandboxProfile.policy(profile: start, parameters: [:]).deniesSymbolicLinks)
        // It does not stand in for (deny default).
        XCTAssertTrue(refusal("(version 1)" + rule).contains("(deny default) is missing"))
        // Anything else that narrows is refused by its own words: another
        // kind of file, another operation, more operations or filters.
        for other in [
            "(deny file-write-create)", "(deny file-write-create (vnode-type DIRECTORY))", "(deny file-write-create (vnode-type symlink))",
            "(deny file-write-create (vnode-type SYMLINK REGULAR-FILE))", "(deny file-write-create (vnode-type SYMLINK) (subpath \"C:/x\"))",
            "(deny file-write* (vnode-type SYMLINK))", "(deny file-write-create file-write-unlink (vnode-type SYMLINK))",
            "(deny file-read-metadata)", "(deny network*)",
        ] {
            let message = refusal(start + other)
            XCTAssertTrue(message.contains(other) && message.contains("the deny rules understood are (deny default) and \(rule)"), "\(other): \(message)")
        }
    }

    func testAMalformedProfileIsRefusedWithWhatIsWrong() {
        XCTAssertTrue(refusal("(version 1)(deny default)(allow file-read* (subpath \"C:/x\")").contains("not closed"))
        XCTAssertTrue(refusal("(version 1)(deny default))").contains("closes nothing"))
        XCTAssertTrue(refusal("(version 1)(deny default)(allow file-read* (subpath \"C:/x))").contains("string is not closed"))
        XCTAssertTrue(refusal("(version 1)(deny default) stray").contains("stray"))
        XCTAssertTrue(refusal("(version 1)(deny default)(allow)").contains("names no operation"))
        XCTAssertTrue(refusal("(version 1)(deny default)(allow file-read* (subpath))").contains("(subpath)"))
        XCTAssertTrue(refusal("(version 1)(deny default)(allow file-read* (subpath (param \"MISSING\")))").contains("MISSING"))
        XCTAssertTrue(refusal("(version 1)(deny default)(allow file-read* (subpath relative))").contains("relative"))
    }

    func testTheSandboxExecCommandLine() throws {
        let invocation = try SandboxProfile.invocation(
            arguments: ["-D", "A=1", "-D", "B=x=y", "-f", "C:/p/script.sb", "C:/py/python", "worker.py", "-D", "kept"],
            readFile: { XCTAssertEqual($0, "C:/p/script.sb"); return "(version 1)" })
        XCTAssertEqual(invocation, SandboxProfile.Invocation(
            profile: "(version 1)", parameters: ["A": "1", "B": "x=y"], command: "C:/py/python", arguments: ["worker.py", "-D", "kept"]))
        XCTAssertEqual(try SandboxProfile.invocation(arguments: ["-p", "(deny default)", "tool"], readFile: { _ in "" }).profile, "(deny default)")

        func refusal(_ arguments: [String]) -> String {
            do {
                _ = try SandboxProfile.invocation(arguments: arguments, readFile: { _ in throw CocoaError(.fileNoSuchFile) })
                return ""
            } catch {
                return "\(error)"
            }
        }
        XCTAssertTrue(refusal(["tool"]).contains("no profile"))
        XCTAssertTrue(refusal(["-p", "(version 1)"]).contains("no command"))
        XCTAssertTrue(refusal(["-n", "no-network", "tool"]).contains("named profiles"))
        XCTAssertTrue(refusal(["-x", "tool"]).contains("-x"))
        XCTAssertTrue(refusal(["-D", "novalue", "-p", "x", "tool"]).contains("KEY=VALUE"))
        XCTAssertTrue(refusal(["-f", "C:/missing.sb", "tool"]).contains("C:/missing.sb"))
        XCTAssertTrue(refusal(["-f"]).contains("no value"))
    }
}
