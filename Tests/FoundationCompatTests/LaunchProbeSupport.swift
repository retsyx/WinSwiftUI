@testable import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

/// What `wsu-launch-probe` reported: see Sources/wsu-launch-probe/main.c.
struct ProbeReport {
    /// The arguments as `CommandLineToArgvW` split the command line.
    var arguments: [String] = []
    /// The arguments as the C runtime split it for the probe's `wmain`.
    var runtimeArguments: [String] = []
    var environment: [String: String] = [:]
    var workingDirectory: String?
    var handles: [(type: String, path: String)] = []
    var inAppContainer: Bool?
    var capabilities: [String] = []
    /// The privileges the child's token holds, enabled or not, by number.
    var privileges: [Int] = []
    var results: [(operation: String, argument: String, outcome: String, data: String)] = []
    var standardInput: String?
    var finished = false
    var text: String

    init(_ text: String) {
        self.text = text
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            switch fields[0] {
            case "arg": arguments.append(fields.count > 2 ? fields[2] : "")
            case "crt": runtimeArguments.append(fields.count > 2 ? fields[2] : "")
            case "env":
                let entry = fields.count > 1 ? fields[1] : ""
                // Windows keeps per-drive directories in variables named "=C:".
                if let equals = entry.dropFirst().firstIndex(of: "=") {
                    environment[String(entry[..<equals])] = String(entry[entry.index(after: equals)...])
                }
            case "cwd": workingDirectory = fields.count > 1 ? fields[1] : nil
            case "handle": handles.append((fields.count > 2 ? fields[2] : "", fields.count > 3 ? fields[3] : ""))
            case "appcontainer": inAppContainer = fields.count > 1 && fields[1] == "1"
            case "capability": capabilities.append(fields.count > 1 ? fields[1] : "")
            case "privilege": if fields.count > 1, let number = Int(fields[1]) { privileges.append(number) }
            case "result":
                results.append((
                    fields.count > 1 ? fields[1] : "", fields.count > 2 ? fields[2] : "", fields.count > 3 ? fields[3] : "",
                    fields.count > 4 ? fields[4] : ""))
            case "stdin": standardInput = fields.count > 1 ? fields[1] : ""
            case "done": finished = true
            default: break
            }
        }
    }

    /// The outcome of the operation whose argument ends with `suffix`: "ok" or "error N".
    func outcome(_ operation: String, _ suffix: String) -> String? {
        results.first { $0.operation == operation && $0.argument.lowercased().hasSuffix(suffix.lowercased()) }?.outcome
    }

    func data(_ operation: String, _ suffix: String) -> String? {
        results.first { $0.operation == operation && $0.argument.lowercased().hasSuffix(suffix.lowercased()) }?.data
    }

    /// The paths of the disk files the child had open, in lower case.
    var openFiles: [String] {
        handles.filter { !$0.path.isEmpty }.map { $0.path.lowercased() }
    }
}

struct ProbeMissing: Error, CustomStringConvertible {
    var description: String
}

/// The lock a test holds while its launches' AppContainers are named
/// `wsu.test.`.
///
/// Such a test registers AppContainers of that prefix, some on purpose as a
/// dead launch's, and its launches and its tear-down remove every one of the
/// prefix whose launch is over. Two such tests at once, in two processes
/// (`swift test --parallel`, or two checkouts' runs), would remove each
/// other's and find each other's left. The lock is the machine's, as the
/// user's AppContainers are the same in every session.
struct TestLaunchNamesLock {
    struct NotTaken: Error, CustomStringConvertible {
        var description: String
    }

    private let mutex: HANDLE

    /// Takes the lock, waiting for the test that holds it.
    init() throws {
        guard let mutex = "Global\\WSUSandboxTests".withCString(encodedAs: UTF16.self, { CreateMutexW(nil, false, $0) }) else {
            throw NotTaken(description: "the sandbox tests' lock could not be made (Windows error \(GetLastError()))")
        }
        // 0x80, WAIT_ABANDONED: a test ended holding it. What it left is a
        // dead launch's, which the sweep removes.
        let waited = WaitForSingleObject(mutex, 900_000)
        guard waited == WAIT_OBJECT_0 || waited == 0x80 else {
            CloseHandle(mutex)
            throw NotTaken(description: "the sandbox tests' lock was not taken (wait result \(waited))")
        }
        self.mutex = mutex
    }

    func release() {
        ReleaseMutex(mutex)
        CloseHandle(mutex)
    }
}

/// The lock on access lists (`AccessList.withLock`), held as a program that
/// is no launch of this shim's would hold it: by its name, on a thread of the
/// test's own. It shows no sign of life, unless it is to raise the holders'
/// number now and then, as launches that take the lock in turn do.
final class HeldAccessListLock: @unchecked Sendable {
    struct NotTaken: Error {}

    private let letGo = DispatchSemaphore(value: 0)
    private let gone = DispatchSemaphore(value: 0)
    private let state = NSLock()
    private var taken = false

    /// Returns once the lock is held. `beat` is how often the number is
    /// raised, in seconds; nil for never.
    init(beat: TimeInterval? = nil) throws {
        let holding = DispatchSemaphore(value: 0)
        Thread { [self] in
            // Made as a launch makes it, if this is the first to: the
            // list a mutex is made with is the one it keeps.
            let mutex = UserNamed.withSecurity { security in
                AccessList.lockName.withCString(encodedAs: UTF16.self) { CreateMutexW(security, false, $0) }
            }
            let waited = mutex.map { WaitForSingleObject($0, 60_000) }
            let has = waited == 0 || waited == 0x80
            state.lock()
            taken = has
            state.unlock()
            holding.signal()
            if has {
                if let beat {
                    while letGo.wait(timeout: .now() + beat) == .timedOut { AccessList.raiseBeat() }
                } else {
                    letGo.wait()
                }
                ReleaseMutex(mutex)
            }
            if let mutex { CloseHandle(mutex) }
            gone.signal()
        }.start()
        holding.wait()
        state.lock()
        let has = taken
        state.unlock()
        guard has else {
            gone.wait()
            throw NotTaken()
        }
    }

    /// Lets the lock go. Once.
    func release() {
        letGo.signal()
        gone.wait()
    }
}

enum Probe {
    /// Where the build put `wsu-launch-probe.exe`: beside the tests.
    static func location() throws -> URL {
        var folders: [URL] = []
        let bundle = Bundle(for: ProbeAnchor.self).bundleURL
        folders += [bundle, bundle.deletingLastPathComponent()]
        if let executable = Bundle.main.executableURL { folders.append(executable.deletingLastPathComponent()) }
        if let first = CommandLine.arguments.first { folders.append(URL(fileURLWithPath: first).deletingLastPathComponent()) }
        for folder in folders {
            let candidate = folder.appendingPathComponent("wsu-launch-probe.exe")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        throw ProbeMissing(description: "wsu-launch-probe.exe was not found beside the tests (looked in \(folders.map(\.path))). Build it with `swift build --product wsu-launch-probe`.")
    }

    /// Runs a process whose standard output is the probe's report, and waits for it.
    static func run(
        _ executable: URL, _ arguments: [String], configure: (FoundationCompat.Process) throws -> Void = { _ in }
    ) throws -> (report: ProbeReport, process: FoundationCompat.Process) {
        let process = FoundationCompat.Process()
        process.executableURL = executable
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try configure(process)
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (ProbeReport(String(decoding: data, as: UTF8.self)), process)
    }

    /// A folder of the test's own in the temporary directory, private to
    /// the user whatever the temporary directory itself lets in.
    static func makeFolder(_ label: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSU\(label)-\(UUID().uuidString.prefix(8))")
        try FileManager.default._wsuCreateDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return folder
    }

    static func windows(_ url: URL) -> String {
        url.path.replacingOccurrences(of: "/", with: "\\")
    }

    /// Makes a junction, which needs no privilege, at `link` to `target`.
    static func makeJunction(_ link: URL, to target: URL) throws {
        let linkPath = windows(link), targetPath = windows(target)
        try FileManager.default.createDirectory(atPath: linkPath, withIntermediateDirectories: false)
        let made = setJunction(linkPath, to: targetPath)
        guard made.opened else { throw XCTSkip("could not open \(linkPath): \(made.error)") }
        guard made.error == 0 else { throw XCTSkip("this volume refused a junction: error \(made.error)") }
    }

    /// Turns an empty folder into a junction to `target`, with nothing but
    /// the two calls to Windows: whether the folder could be opened, and
    /// Windows' error, 0 for a junction made.
    static func setJunction(_ linkPath: String, to targetPath: String) -> (opened: Bool, error: DWORD) {
        let handle = linkPath.withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return (false, GetLastError()) }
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
        let made = DeviceIoControl(handle, 0x0009_00A4, &buffer, DWORD(buffer.count), nil, 0, &returned, nil)  // FSCTL_SET_REPARSE_POINT
        return (true, made ? 0 : GetLastError())
    }

    /// The access control list of an item, as text, with its protection.
    static func accessList(_ path: String) -> String? {
        var descriptor: PSECURITY_DESCRIPTOR?
        let status = path.withCString(encodedAs: UTF16.self) {
            GetNamedSecurityInfoW($0, SE_FILE_OBJECT, 0x4, nil, nil, nil, nil, &descriptor)
        }
        guard status == DWORD(ERROR_SUCCESS), let descriptor else { return nil }
        defer { LocalFree(descriptor) }
        var text: UnsafeMutablePointer<UInt16>?
        guard ConvertSecurityDescriptorToStringSecurityDescriptorW(descriptor, 1, 0x4, &text, nil), let text else { return nil }
        defer { LocalFree(text) }
        return String(decodingCString: text, as: UTF16.self)
    }

    /// Who the list of a mutex or an event lets in, and for what: one line
    /// for each entry, "allow <rights, in hexadecimal> <identifier>". Nil if
    /// the list cannot be read.
    static func kernelObjectList(_ handle: HANDLE) -> [String]? {
        AccessList.read(handle, type: SE_KERNEL_OBJECT) { entries, _ in
            guard let entries else { return ["no list"] }
            return entries.map { entry in
                let who = entry.identifier.flatMap { SecurityIdentifier(copying: $0)?.text } ?? "?"
                return "\(entry.isAllow ? "allow" : "other") \(String(entry.mask, radix: 16)) \(who)"
            }
        }
    }
}

private final class ProbeAnchor {}
