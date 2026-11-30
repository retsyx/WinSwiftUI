@testable import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

/// What `wsu-launch-probe` reported: see Sources/wsu-launch-probe/main.c.
struct ProbeReport {
    var arguments: [String] = []
    var environment: [String: String] = [:]
    var workingDirectory: String?
    var handles: [(type: String, path: String)] = []
    var inAppContainer: Bool?
    var capabilities: [String] = []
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
}

private final class ProbeAnchor {}
