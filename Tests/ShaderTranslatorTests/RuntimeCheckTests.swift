import Foundation
import XCTest
@testable import WSUShaderTranslator

/// The probe shaders that the Metal shim's run-time tests draw with
/// (Tests/MetalTests) must translate and compile. Their pixels are checked
/// there, on a Direct3D 11 device, through the Metal API; the spike's C++
/// harness in Spikes/ShaderTranslator/Harness did the same before the shim
/// existed.
final class RuntimeCheckTests: XCTestCase {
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
}
