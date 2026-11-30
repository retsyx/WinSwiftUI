import Foundation
import XCTest
@testable import WSUMetal

/// Shaders that do not translate, and functions that do not link, are
/// errors thrown as Metal throws them.
final class ErrorTests: MetalTestCase {
    func testAShaderThatDoesNotTranslate() {
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        fragment float4 f() {
            return noise3(float3(0.0));
        }
        """
        XCTAssertThrowsError(try device.makeLibrary(source: source, options: nil)) { error in
            let error = error as NSError
            XCTAssertEqual(error.domain, "MTLLibraryErrorDomain")
            XCTAssertEqual(error.code, 3, "MTLLibraryError.compileFailure")
            XCTAssertTrue(error.localizedDescription.contains("program_source:4:"), error.localizedDescription)
            XCTAssertTrue(error.localizedDescription.contains("noise3"), error.localizedDescription)
        }
    }

    func testPreprocessorMacrosAreRefused() {
        let options = MTLCompileOptions()
        options.preprocessorMacros = ["SAMPLES": NSNumber(value: 4)]
        XCTAssertThrowsError(try device.makeLibrary(source: flatShaders, options: options)) { error in
            XCTAssertEqual((error as NSError).domain, "MTLLibraryErrorDomain")
        }
    }

    /// Metal matches a fragment input to a vertex output by name; a fragment
    /// input that skips a vertex output would receive its neighbour's data
    /// on Direct3D, so making the pipeline fails.
    func testFunctionsThatDoNotLink() {
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct V { float4 position [[position]]; float2 uv; float3 normal; };
        struct F { float4 position [[position]]; float3 normal; };
        vertex V v(uint id [[vertex_id]]) { V out; out.position = float4(0.0); out.uv = float2(0.0); out.normal = float3(0.0); return out; }
        fragment float4 f(F in [[stage_in]]) { return float4(in.normal, 1.0); }
        """
        let library = library(source)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "v")
        descriptor.fragmentFunction = library.makeFunction(name: "f")
        descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
        XCTAssertThrowsError(try device.makeRenderPipelineState(descriptor: descriptor)) { error in
            let error = error as NSError
            XCTAssertEqual(error.domain, "MTLLibraryErrorDomain")
            XCTAssertTrue(error.localizedDescription.contains("Link failed"), error.localizedDescription)
            XCTAssertTrue(error.localizedDescription.contains("normal"), error.localizedDescription)
        }
    }

    func testAPipelineWithoutAVertexFunctionOrDescriptor() {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
        XCTAssertThrowsError(try device.makeRenderPipelineState(descriptor: descriptor))

        let library = library(stateShaders)
        descriptor.vertexFunction = library.makeFunction(name: "attribute_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "colored_fragment")
        XCTAssertThrowsError(try device.makeRenderPipelineState(descriptor: descriptor)) { error in
            XCTAssertTrue((error as NSError).localizedDescription.contains("vertex descriptor"))
        }
        let vertexDescriptor = MTLVertexDescriptor()
        vertexDescriptor.attributes[0].format = .float2
        vertexDescriptor.layouts[0].stride = 8
        descriptor.vertexDescriptor = vertexDescriptor
        XCTAssertThrowsError(try device.makeRenderPipelineState(descriptor: descriptor)) { error in
            XCTAssertTrue((error as NSError).localizedDescription.contains("attribute 1"), (error as NSError).localizedDescription)
        }
        vertexDescriptor.attributes[1].format = .float4
        vertexDescriptor.attributes[1].bufferIndex = 1
        vertexDescriptor.layouts[1].stride = 16
        XCTAssertNoThrow(try device.makeRenderPipelineState(descriptor: descriptor))
    }
}
