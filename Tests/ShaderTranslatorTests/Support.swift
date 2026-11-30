import Foundation
import XCTest
@testable import WSUShaderTranslator

/// The Metal text copied out of LAD's Swift sources. See Fixtures/README.md.
enum Fixtures {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    static func text(_ name: String) throws -> String {
        try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    }

    static func modifier(_ name: String) throws -> String {
        try text("modifiers/" + name + ".metal")
    }
}

/// Runs the Direct3D shader compiler, the judge of every translation.
enum FXC {
    static let path = #"C:\Program Files (x86)\Windows Kits\10\bin\10.0.26100.0\x64\fxc.exe"#

    static var isAvailable: Bool { FileManager.default.fileExists(atPath: path) }

    /// Translated shaders are kept here for inspection after a test run.
    static let outputDirectory: URL = {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory = package.appendingPathComponent(".build").appendingPathComponent("translated")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    struct Result {
        var exitCode: Int32
        var output: String

        var warnings: [String] { output.split(whereSeparator: \.isNewline).map(String.init).filter { $0.contains("warning X") } }
        var errors: [String] { output.split(whereSeparator: \.isNewline).map(String.init).filter { $0.contains("error X") } }
    }

    static func compile(hlsl: String, entryPoint: String, profile: String, label: String) throws -> Result {
        let source = outputDirectory.appendingPathComponent(label + ".hlsl")
        let object = outputDirectory.appendingPathComponent(label + ".cso")
        try hlsl.write(to: source, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["/nologo", "/T", profile, "/E", entryPoint, "/Fo", object.path, source.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(exitCode: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    /// The one warning that is expected: X3556, "integer divides may be much
    /// slower, try using uints". Metal source that divides signed integers
    /// (LAD's stroke modifier does, `cadSide / 2`) must divide signed integers
    /// in HLSL too. It is advice about speed, not a sign of a lost type.
    static let expectedWarnings = ["X3556"]

    /// Fails the test unless `fxc` accepts the shader with no errors and no
    /// warnings other than `expectedWarnings`. Any other warning (implicit
    /// truncation above all) means the translator lost track of a type.
    @discardableResult
    static func assertCompiles(_ entry: TranslatedEntryPoint, label: String, file: StaticString = #filePath,
                               line: UInt = #line) throws -> Result {
        try XCTSkipUnless(isAvailable, "fxc.exe not found at \(path)")
        let result = try compile(hlsl: entry.hlsl, entryPoint: entry.hlslEntryPoint, profile: entry.profile, label: label)
        XCTAssertEqual(result.exitCode, 0, "fxc rejected \(label):\n\(result.output)", file: file, line: line)
        let unexpected = result.warnings.filter { warning in !expectedWarnings.contains { warning.contains("warning \($0)") } }
        XCTAssertEqual(unexpected, [], "fxc warned about \(label)", file: file, line: line)
        return result
    }
}

/// Translates a source expected to be rejected and returns the error.
func translationError(_ source: String, file: StaticString = #filePath, line: UInt = #line) -> TranslationError? {
    do {
        _ = try ShaderTranslator.translate(source)
        XCTFail("expected a translation error", file: file, line: line)
        return nil
    } catch let error as TranslationError {
        return error
    } catch {
        XCTFail("unexpected error \(error)", file: file, line: line)
        return nil
    }
}
