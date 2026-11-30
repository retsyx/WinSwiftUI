import Foundation
import XCTest
@testable import ShaderTranslator

/// Part two of the verification: the translated shaders are compiled with
/// D3DCompile, run on a Direct3D 11 device, and their pixels compared with
/// expected values. The work is done by Harness/d3dcheck.cpp; this test
/// translates the shaders, builds the harness if needed and runs it.
/// `Harness\run.ps1` does the same from the command line.
final class RuntimeCheckTests: XCTestCase {
    private static let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let harness = package.appendingPathComponent("Harness")

    private func run(_ executable: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func write(_ library: ShaderLibrary, to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for entry in library.entryPoints {
            try entry.hlsl.write(to: directory.appendingPathComponent(entry.hlslEntryPoint + ".hlsl"), atomically: true, encoding: .utf8)
        }
    }

    func testProbeShadersCompile() throws {
        let library = try ShaderTranslator.translate(Fixtures.text("runtime/probes.metal"))
        XCTAssertEqual(library.entryPoints.map(\.name),
                       ["probe_quad", "matrix_probe", "layout_probe", "texture_probe", "plumbing_vertex", "plumbing_fragment", "position_fragment",
                        "short_fragment"])
        for entry in library.entryPoints { try FXC.assertCompiles(entry, label: "probe-" + entry.name) }
        // `const device float3 *`: 16 bytes per element, read as four components.
        let plumbing = try XCTUnwrap(library.entryPoint(named: "plumbing_vertex"))
        XCTAssertEqual(plumbing.binding(named: "positions")?.kind, .structuredBuffer(elementType: "float3", stride: 16))
        XCTAssertTrue(plumbing.hlsl.contains("StructuredBuffer<float4> mtl_buffer0 : register(t96);"))
        XCTAssertTrue(plumbing.hlsl.contains("positions[vid].xyz"))
        XCTAssertEqual(plumbing.pointSizeMember, "size")
    }

    func testTranslatedShadersProduceTheExpectedPixels() throws {
        let powershell = #"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"#
        let vswhere = #"C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe"#
        try XCTSkipUnless(FileManager.default.fileExists(atPath: powershell) && FileManager.default.fileExists(atPath: vswhere),
                          "PowerShell or Visual Studio not found; the Direct3D harness cannot be built")

        let hlsl = Self.harness.appendingPathComponent("build").appendingPathComponent("hlsl-from-tests")
        try? FileManager.default.removeItem(at: hlsl)
        try write(ShaderTranslator.translate(Fixtures.text("shaderSource.metal")), to: hlsl.appendingPathComponent("corpus"))
        try write(ShaderTranslator.translate(Fixtures.text("runtime/probes.metal")), to: hlsl.appendingPathComponent("probes"))
        let program = try SceneKitShaderHost.translate(modifiers: [
            .geometry: Fixtures.modifier("recessed-depth.geometry"), .fragment: Fixtures.modifier("translucent.fragment"),
        ])
        // The harness fills the argument buffer by these offsets.
        XCTAssertEqual(program.argumentsLayout?.members.map(\.name), ["cadDepthRecess", "cadOpacity"])
        XCTAssertEqual(program.argumentsLayout?.members.map(\.offset), [0, 4])
        try write(ShaderLibrary(entryPoints: [program.vertex, program.fragment], structLayouts: [:]), to: hlsl.appendingPathComponent("scenekit"))

        let build = try run(powershell, ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", Self.harness.appendingPathComponent("build.ps1").path])
        XCTAssertEqual(build.status, 0, "building the harness failed:\n\(build.output)")
        let executable = Self.harness.appendingPathComponent("build").appendingPathComponent("d3dcheck.exe").path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: executable), "d3dcheck.exe was not built")

        let result = try run(executable, [hlsl.path])
        print(result.output)
        XCTAssertEqual(result.status, 0, "run-time checks failed:\n\(result.output)")
        let lines = result.output.split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertFalse(lines.contains { $0.hasPrefix("FAIL") || $0.hasPrefix("FATAL") })
        // The three checks the brief asks for, and that none was silently skipped.
        XCTAssertTrue(lines.contains { $0.hasPrefix("PASS  matrix: M * v") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("PASS  placement: three points land on") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("PASS  layout: float3 b at 16") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("PASS  pass: cad_quad + cad_contour") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("PASS  scenekit: recessed-depth geometry modifier") })
        let passed = lines.filter { $0.hasPrefix("PASS") }.count
        XCTAssertEqual(passed, 48)
        XCTAssertTrue(lines.contains("\(passed) of \(passed) checks passed"), "summary line missing or inconsistent")
    }
}
