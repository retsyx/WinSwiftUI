import Foundation
import ObjCLowering

// objc-lower: writes lowered copies of a module's Swift sources.
//
//   objc-lower --output <dir> --input <dir> [--input <dir>]...
//              [--exclude <relative path or file name>]...
//              [--prelude <module>]... [--runtime <module>]
//              [--framework <Apple framework the layer has a module for>]...
//              [--copy <source dir>=<name under output>]...
//              [--xctest-entry-point <file> --module-name <test module>]
//
// Every `.swift` file under each input directory is lowered into the output
// directory at the same relative path. The originals are never written to.
// Files in the output that this run did not produce are removed, and a file
// is rewritten only when its contents change, so incremental builds stay quiet.
//
// With --xctest-entry-point the inputs are a test module: the tool lists its
// XCTest cases beside the classes that declare them, and writes the test
// product's entry point, which calls XCTMain with that list, to the given
// file. SwiftPM uses an entry point named XCTMain.swift that it finds in the
// folder above the test target's sources, in place of its own discovery.

struct Arguments {
    var output: URL?
    var inputs: [URL] = []
    var excludes: Set<String> = []
    var copies: [(source: URL, name: String)] = []
    var testEntryPoint: URL?
    var moduleName: String?
    var options = LoweringOptions()
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("objc-lower: \(message)\n".utf8))
    exit(2)
}

func parseArguments() -> Arguments {
    var result = Arguments()
    var iterator = CommandLine.arguments.dropFirst().makeIterator()
    func value(for flag: String) -> String {
        guard let next = iterator.next() else { fail("\(flag) needs a value") }
        return next
    }
    while let flag = iterator.next() {
        switch flag {
        case "--output": result.output = URL(fileURLWithPath: value(for: flag))
        case "--input": result.inputs.append(URL(fileURLWithPath: value(for: flag)))
        case "--exclude": result.excludes.insert(value(for: flag).replacingOccurrences(of: "\\", with: "/"))
        case "--prelude": result.options.preludeImports.append(value(for: flag))
        case "--runtime": result.options.runtimeModule = value(for: flag)
        case "--framework": result.options.frameworks.insert(value(for: flag))
        case "--xctest-entry-point":
            result.testEntryPoint = URL(fileURLWithPath: value(for: flag))
            result.options.listsTests = true
        case "--module-name": result.moduleName = value(for: flag)
        case "--copy":
            let pair = value(for: flag).split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2 else { fail("--copy takes <source dir>=<name under output>") }
            result.copies.append((URL(fileURLWithPath: pair[0]), pair[1]))
        default: fail("unknown argument \(flag)")
        }
    }
    if result.output == nil { fail("--output is required") }
    if result.inputs.isEmpty { fail("at least one --input is required") }
    if result.testEntryPoint != nil, result.moduleName == nil { fail("--xctest-entry-point needs --module-name") }
    return result
}

/// Paths of the `.swift` files under `root`, relative to it, with `/` separators.
func swiftFiles(under root: URL) -> [String] {
    let rootPath = root.standardizedFileURL.path
    guard let enumerator = FileManager.default.enumerator(atPath: rootPath) else {
        fail("cannot read \(rootPath)")
    }
    var result: [String] = []
    for case let entry as String in enumerator where entry.hasSuffix(".swift") {
        result.append(entry.replacingOccurrences(of: "\\", with: "/"))
    }
    return result.sorted()
}

func writeIfChanged(_ text: String, to url: URL) throws -> Bool {
    let data = Data(text.utf8)
    if let existing = try? Data(contentsOf: url), existing == data { return false }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
    return true
}

func copyDirectoryIfChanged(from source: URL, to destination: URL) throws {
    let manager = FileManager.default
    guard let enumerator = manager.enumerator(atPath: source.path) else { fail("cannot read \(source.path)") }
    for case let entry as String in enumerator {
        let from = source.appendingPathComponent(entry)
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: from.path, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
        let to = destination.appendingPathComponent(entry)
        let data = try Data(contentsOf: from)
        if let existing = try? Data(contentsOf: to), existing == data { continue }
        try manager.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: to)
    }
}

/// The path, relative to the output directory, of the lowered copy of a
/// source: `Views/Sidebar.swift` becomes `Views/Sidebar.lowered.swift`.
func loweredName(for relativePath: String) -> String {
    let suffix = ".swift"
    guard relativePath.hasSuffix(suffix) else { return relativePath }
    return String(relativePath.dropLast(suffix.count)) + ".lowered" + suffix
}

let arguments = parseArguments()
let output = arguments.output!.standardizedFileURL

var inputs: [SourceInput] = []
var seen: [String: URL] = [:]
for root in arguments.inputs {
    for relative in swiftFiles(under: root) {
        let fileName = relative.split(separator: "/").last.map(String.init) ?? relative
        if arguments.excludes.contains(relative) || arguments.excludes.contains(fileName) { continue }
        if let other = seen[relative] {
            fail("\(relative) exists under both \(other.path) and \(root.path)")
        }
        seen[relative] = root
        let url = root.standardizedFileURL.appendingPathComponent(relative)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { fail("cannot read \(url.path)") }
        inputs.append(SourceInput(relativePath: relative,
                                  displayPath: url.path.replacingOccurrences(of: "\\", with: "/"),
                                  text: text))
    }
}

let lowered = lowerModule(inputs, options: arguments.options)
for diagnostic in lowered.diagnostics {
    FileHandle.standardError.write(Data("\(diagnostic)\n".utf8))
}
if !lowered.diagnostics.isEmpty {
    FileHandle.standardError.write(Data("objc-lower: \(lowered.diagnostics.count) construct(s) could not be lowered\n".utf8))
    exit(1)
}

do {
    var produced: Set<String> = [LoweredModule.bootstrapFileName]
    var written = 0
    for source in lowered.sources {
        // A lowered file is named differently from its original. Its
        // `#sourceLocation` gives the original's path, and the compiler
        // warns, once per file in every compile job, when two paths in a
        // module have the same `#fileID`, which is the module and the file's
        // base name.
        let name = loweredName(for: source.relativePath)
        produced.insert(name)
        if try writeIfChanged(source.text, to: output.appendingPathComponent(name)) { written += 1 }
    }
    if try writeIfChanged(lowered.bootstrapSource, to: output.appendingPathComponent(LoweredModule.bootstrapFileName)) {
        written += 1
    }
    if let registry = lowered.testRegistrySource, let entryPoint = arguments.testEntryPoint, let module = arguments.moduleName {
        produced.insert(LoweredModule.testRegistryFileName)
        if try writeIfChanged(registry, to: output.appendingPathComponent(LoweredModule.testRegistryFileName)) { written += 1 }
        _ = try writeIfChanged(LoweredModule.testEntryPointSource(module: module), to: entryPoint.standardizedFileURL)
    }
    // Remove lowered files whose originals are gone.
    if FileManager.default.fileExists(atPath: output.path) {
        for stale in swiftFiles(under: output) where !produced.contains(stale) {
            try FileManager.default.removeItem(at: output.appendingPathComponent(stale))
        }
    }
    for copy in arguments.copies {
        try copyDirectoryIfChanged(from: copy.source.standardizedFileURL, to: output.appendingPathComponent(copy.name))
    }
    let registering = lowered.sources.filter { $0.registrationFunction != nil }.count
    print("objc-lower: \(lowered.sources.count) files, \(registering) with Objective-C members, \(written) written to \(output.path)")
    if arguments.options.listsTests {
        print("objc-lower: \(lowered.testCount) tests in \(lowered.testCaseCount) test cases listed for XCTest")
    }
} catch {
    fail("\(error)")
}
