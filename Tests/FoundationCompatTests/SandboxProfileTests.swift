@testable import FoundationCompat
import XCTest

/// The profile reader: Docs/process-and-sandbox.md, "From a profile to a policy".
final class SandboxProfileTests: XCTestCase {
    /// The profile LAD ships as `Engine/script.sb`, as it was when these
    /// tests were written. `testTheProfileInLADsCheckout` reads the real one.
    static let workerProfile = #"""
        (version 1)
        (deny default)
        ; The worker reads its runtime and writes one folder.
        (define system-files
            (require-any
                (require-all (subpath "/System") (require-not (subpath "/System/Volumes")))
                (subpath "/System/Volumes/Preboot/Cryptexes/OS")))
        (allow file-read-metadata
            (path-ancestors (param "RUNTIME"))
            (path-ancestors (param "PYTHON_BASE"))
            (path-ancestors (param "WORKER"))
            (path-ancestors (param "OUTPUT"))
            (path-ancestors "/System/Volumes/Preboot/Cryptexes/OS")
            (path-ancestors "/usr/lib")
            (path-ancestors "/usr/share")
            (path-ancestors "/Library/Fonts")
            (path-ancestors "/Library/Apple/System/Library"))
        (allow file-map-executable
            (subpath (param "RUNTIME"))
            (subpath (param "PYTHON_BASE"))
            system-files
            (subpath "/usr/lib")
            (subpath "/Library/Apple/System/Library"))
        (allow file-read*
            ; dyld/libignition opens the root directory as its openat(2) base.
            (literal "/")
            (subpath (param "RUNTIME"))
            (subpath (param "PYTHON_BASE"))
            (subpath (param "WORKER"))
            (subpath (param "OUTPUT"))
            system-files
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
        (deny file-clone)
        (deny file-write-unlink (vnode-type FIFO))
        (deny system-fcntl (fcntl-command F_PREALLOCATE))
        (deny file-write* (regex #"/\.lad-build-lease$"))
        (deny file-write-mode (literal (param "OUTPUT")))
        (deny file-write-acl)
        (allow process-exec (literal (param "PYTHON")) (literal (param "ENTRY_PYTHON")))
        (allow signal (target self))
        (deny syscall-unix (syscall-number 217 427))
        (deny process-info*)
        (allow process-info* (target self))
        (allow sysctl-read)
        (deny sysctl-read (sysctl-name-prefix "kern.proc"))
        (allow mach-lookup
            (global-name "com.apple.system.logger")
            (global-name "com.apple.logd")
            (global-name "com.apple.FontObjectsServer"))
        """#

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
        // What it keeps from the child where the child may write.
        XCTAssertEqual(policy.unwritableNames, [".lad-build-lease"])
        XCTAssertEqual(policy.fixedModes, ["C:\\Users\\me\\AppData\\Local\\Temp\\build-1"])
        XCTAssertTrue(policy.deniesRemovingFIFOs)
        // What Windows refuses every sandboxed child, or has not.
        XCTAssertTrue(policy.deniesAccessLists)
        XCTAssertTrue(policy.deniesCloning)
        XCTAssertTrue(policy.deniesPreallocation)
        XCTAssertEqual(policy.deniedSystemCalls, [217, 427])
        XCTAssertTrue(policy.deniesProcessInformation)
        XCTAssertEqual(policy.deniedSystemValues, ["kern.proc"])
        // The Mac's own locations grant nothing here, and are recorded: of
        // the system's files with a part left out, the whole.
        XCTAssertEqual(Set(policy.dropped), [
            "/", "/System", "/System/Volumes/Preboot/Cryptexes/OS", "/usr/lib", "/usr/share", "/Library/Fonts",
            "/Library/Apple/System/Library", "/dev/null", "/dev/random", "/dev/urandom",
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
        XCTAssertTrue(refusal("(version 1)(deny default)(define x 1)").contains("(define x ...)"))
        XCTAssertTrue(refusal("(version 1)(deny default)(define (f x) (subpath x))").contains("(define ...) names a filter"))
        // A rule that narrows cannot be skipped, so it cannot be accepted.
        XCTAssertTrue(refusal("(version 1)(deny default)(deny file-write* (subpath \"C:/x\"))").contains("deny file-write*"))
        // Rules that would allow everything.
        XCTAssertTrue(refusal("(version 1)(deny default)(allow file-read*)").contains("every file"))
        XCTAssertTrue(refusal("(version 1)(deny default)(allow process-exec)").contains("every program"))
    }

    func testTheDenialOfSymbolicLinksIsUnderstoodInItsExactForm() throws {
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
            XCTAssertTrue(message.contains(other) && message.contains("the deny rules understood are (deny default) and those of"), "\(other): \(message)")
        }
    }

    func testEachRuleThatNarrowsIsUnderstoodInItsExactFormAndNoOther() throws {
        let start = "(version 1)(deny default)"
        func policy(_ rule: String, _ parameters: [String: String] = [:]) throws -> SandboxPolicy {
            try SandboxProfile.policy(profile: start + rule, parameters: parameters)
        }
        let none = try policy("")
        XCTAssertEqual(none, SandboxPolicy())

        XCTAssertTrue(try policy("(deny file-write-unlink (vnode-type FIFO))").deniesRemovingFIFOs)
        XCTAssertTrue(try policy("(deny file-clone)").deniesCloning)
        XCTAssertTrue(try policy("(deny system-fcntl (fcntl-command F_PREALLOCATE))").deniesPreallocation)
        XCTAssertTrue(try policy("(deny file-write-acl)").deniesAccessLists)
        XCTAssertTrue(try policy("(deny process-info*)").deniesProcessInformation)
        XCTAssertEqual(try policy("(deny syscall-unix (syscall-number 427))").deniedSystemCalls, [427])
        XCTAssertEqual(try policy("(deny syscall-unix (syscall-number 217 427))(deny syscall-unix (syscall-number 217))").deniedSystemCalls, [217, 427])
        XCTAssertEqual(try policy("(deny sysctl-read (sysctl-name-prefix \"kern.proc\"))").deniedSystemValues, ["kern.proc"])
        // Each is the one thing it says: none sets another.
        var onlyFIFOs = SandboxPolicy()
        onlyFIFOs.deniesRemovingFIFOs = true
        XCTAssertEqual(try policy("(deny file-write-unlink (vnode-type FIFO))"), onlyFIFOs)

        // Near them is nothing that is understood.
        for other in [
            "(deny file-write-unlink)", "(deny file-write-unlink (vnode-type SYMLINK))", "(deny file-write-unlink (vnode-type FIFO) (subpath \"C:/x\"))",
            "(deny file-write-unlink (vnode-type FIFO SOCKET))", "(deny file-clone (subpath \"C:/x\"))", "(deny file-clone file-link)",
            "(deny system-fcntl)", "(deny system-fcntl (fcntl-command F_GETPATH))", "(deny system-fcntl (fcntl-command F_PREALLOCATE F_GETPATH))",
            "(deny file-write-acl (subpath \"C:/x\"))", "(deny file-write-acl file-write-flags)", "(deny file-write-flags)", "(deny file-write-xattr)",
            "(deny process-info* (target others))", "(deny process-info-pidinfo)", "(deny process-fork)", "(deny process-exec)",
            "(deny syscall-unix)", "(deny syscall-unix (syscall-number))", "(deny syscall-unix (syscall-number 5))",
            "(deny syscall-unix (syscall-number 427 5))", "(deny syscall-unix (syscall-number SYS_fsgetpath))", "(deny syscall-mach)",
            "(deny sysctl-read)", "(deny sysctl-read (sysctl-name-prefix \"kern.\"))", "(deny sysctl-read (sysctl-name \"kern.proc\"))",
            "(deny sysctl-read (sysctl-name-prefix \"hw\"))", "(deny sysctl-write)", "(deny mach-lookup)", "(deny signal)",
            "(deny file-read* (subpath \"C:/x\"))", "(deny file-write-data (subpath \"C:/x\"))",
        ] {
            let message = refusal(start + other)
            XCTAssertTrue(message.contains("is not supported"), "\(other): \(message)")
            XCTAssertTrue(message.contains(other.dropLast()) || message.contains("the system call"), "\(other): \(message)")
        }
        XCTAssertTrue(refusal(start + "(deny syscall-unix (syscall-number 427 5))").contains("the system call 5 is not one known to be refused here"))
        // An allow of what one process may learn of another grants nothing here.
        XCTAssertEqual(try policy("(allow process-info* (target self))"), none)
        XCTAssertEqual(try policy("(allow process-info*)"), none)
    }

    func testAFileNameIsKeptFromWritingByARegularExpressionOfOneForm() throws {
        func names(_ pattern: String) throws -> [String] {
            try SandboxProfile.policy(profile: "(version 1)(deny default)(deny file-write* (regex #\"\(pattern)\"))", parameters: [:]).unwritableNames
        }
        XCTAssertEqual(try names(#"/\.lad-build-lease$"#), [".lad-build-lease"])
        XCTAssertEqual(try names("/lease$"), ["lease"])
        XCTAssertEqual(try names(#"/a\+b\(1\)\$\\x$"#), [#"a+b(1)$\x"#])
        XCTAssertEqual(
            try SandboxProfile.policy(
                profile: #"(version 1)(deny default)(deny file-write* (regex #"/one$"))(deny file-write* (regex #"/two$"))(deny file-write* (regex #"/one$"))"#,
                parameters: [:]).unwritableNames, ["one", "two"])
        XCTAssertEqual(SandboxProfile.fileName(matchedBy: #"/\.lad-build-lease$"#), ".lad-build-lease")
        // Any other expression could match more, or less, than one name.
        for pattern in [
            "/.lad-build-lease$", #"\.lad-build-lease$"#, #"/\.lad-build-lease"#, #"^/\.lad-build-lease$"#, #"/\.lad-build-lease$$"#,
            "/lease.*$", "/[a-z]+$", "/(a|b)$", "/a?$", #"/\d+$"#, #"/\w$"#, #"/dir/\.lease$"#, #"/dir\/lease$"#, "/$", #"/\.$"#, #"/\.\.$"#, "",
            "lease", "/a{2}$", "/a^$",
        ] {
            XCTAssertNil(SandboxProfile.fileName(matchedBy: pattern), pattern)
            let message = refusal("(version 1)(deny default)(deny file-write* (regex #\"\(pattern)\"))")
            XCTAssertTrue(message.contains("is not supported"), "\(pattern): \(message)")
        }
        // The expression's own form: a string is not one, and nothing else comes with it.
        for other in [
            #"(deny file-write* (regex "/lease$"))"#, #"(deny file-write* (regex #"/lease$") (subpath "C:/x"))"#,
            #"(deny file-write* (regex #"/lease$" #"/other$"))"#, #"(deny file-read* (regex #"/lease$"))"#,
            #"(deny file-write* file-read* (regex #"/lease$"))"#, #"(deny file-write-data (regex #"/lease$"))"#,
        ] {
            XCTAssertTrue(refusal("(version 1)(deny default)" + other).contains("is not supported"), other)
        }
        // A quote the expression escapes does not end it; one that is not closed is refused.
        XCTAssertTrue(refusal(#"(version 1)(deny default)(deny file-write* (regex #"/lease$))"#).contains("a regular expression is not closed"))
    }

    func testAPlacesModeIsFixedByItsLiteral() throws {
        let start = "(version 1)(deny default)"
        XCTAssertEqual(
            try SandboxProfile.policy(
                profile: start + "(allow file-write* (subpath (param \"OUT\")))(deny file-write-mode (literal (param \"OUT\")) (literal \"/tmp\"))",
                parameters: ["OUT": "/C:/out/"]).fixedModes, ["C:\\out"])
        // A Mac's location has no mode to keep here.
        XCTAssertEqual(try SandboxProfile.policy(profile: start + "(deny file-write-mode (literal \"/private/var\"))", parameters: [:]).dropped, ["/private/var"])
        // A place the child cannot write at all needs nothing.
        XCTAssertEqual(try SandboxProfile.policy(profile: start + "(deny file-write-mode (literal \"C:/elsewhere\"))", parameters: [:]).fixedModes, ["C:\\elsewhere"])
        // One inside a folder it may write has no grant of its own to withhold from.
        let inside = refusal(start + "(allow file-write* (subpath \"C:/out\"))(deny file-write-mode (literal \"C:/OUT/inner\"))")
        XCTAssertTrue(inside.contains("is not itself a place the profile names for writing"), inside)
        for other in [
            "(deny file-write-mode)", "(deny file-write-mode (subpath \"C:/out\"))", "(deny file-write-mode (literal \"C:/out\") (subpath \"C:/x\"))",
            "(deny file-write-mode (regex #\"/x$\"))", "(deny file-write-mode file-write-flags (literal \"C:/out\"))",
        ] {
            XCTAssertTrue(refusal(start + other).contains("is not supported"), other)
        }
        XCTAssertTrue(refusal(start + "(deny file-write-mode (literal (param \"MISSING\")))").contains("MISSING"))
    }

    func testADefinedFilterAndTheFiltersThatCombineOthers() throws {
        let start = "(version 1)(deny default)"
        func policy(_ rules: String) throws -> SandboxPolicy { try SandboxProfile.policy(profile: start + rules, parameters: ["IN": "C:/in"]) }
        // A name stands for its filter wherever a filter may stand, the first place included.
        let named = try policy("(define inputs (require-any (subpath (param \"IN\")) (literal \"C:/one.txt\")))(allow file-read* inputs (subpath \"C:/more\"))")
        XCTAssertEqual(named.readable, [subtree("C:\\in"), .init(path: "C:\\one.txt", coversSubtree: false), subtree("C:\\more")])
        XCTAssertEqual(try policy("(allow file-read* (require-any (subpath \"C:/a\") (require-any (subpath \"C:/b\"))))").readable, [subtree("C:\\a"), subtree("C:\\b")])
        // A Mac location with a part left out is a Mac location: nothing here.
        let system = try policy("(allow file-read* (require-all (subpath \"/System\") (require-not (subpath \"/System/Volumes\"))))")
        XCTAssertEqual(system.readable, [])
        XCTAssertEqual(system.dropped, ["/System"])
        // The part of a Mac location that a place here shares is nothing.
        XCTAssertEqual(try policy("(allow file-read* (require-all (subpath \"/System\") (subpath \"C:/in\")))").readable, [])
        // One place alone is that place.
        XCTAssertEqual(try policy("(allow file-read* (require-all (subpath \"C:/in\")))").readable, [subtree("C:\\in")])

        // A place on this machine with a part left out cannot be granted as it stands.
        for (rules, said) in [
            ("(allow file-read* (require-all (subpath \"C:/in\") (require-not (subpath \"C:/in/secret\"))))", "with part of it left out"),
            ("(allow file-write* (require-all (subpath \"C:/a\") (subpath \"C:/a/b\")))", "the part two places share"),
            ("(allow file-read* (require-not (subpath \"C:/in\")))", "outside (require-all ...)"),
            ("(allow file-read* (require-all (require-not (subpath \"C:/in\"))))", "names no place"),
            ("(allow file-read* (require-any))", "names no filter"),
            ("(allow file-read* (require-all (subpath \"/System\") (require-not (subpath \"/System\") (subpath \"/x\"))))", "is not (require-not FILTER)"),
            ("(allow file-read* (require-all (subpath \"/System\") (require-not (regex #\"x\"))))", "regex"),
            ("(allow file-read* (subpath \"C:/in\") undefined)", "undefined is not a filter understood"),
            ("(define inputs (regex #\"^/x\"))", "regex"),
            ("(define inputs (subpath (param \"MISSING\")))", "MISSING"),
            ("(define inputs)", "(define ...) names a filter"),
            ("(define \"inputs\" (subpath \"C:/in\"))", "(define ...) names a filter"),
            // A name is a filter once defined, not an operation: the rule then names none.
            ("(define file-read* (subpath \"C:/in\"))(allow file-read* (subpath \"C:/in\"))", "names no operation"),
            // The programs that may start are named one by one.
            ("(define programs (literal \"C:/py/python\"))(allow process-exec programs)", "programs is not a filter understood for process-exec"),
        ] {
            let message = refusal(start + rules, parameters: ["IN": "C:/in"])
            XCTAssertTrue(message.contains(said), "\(rules): \(message)")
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
