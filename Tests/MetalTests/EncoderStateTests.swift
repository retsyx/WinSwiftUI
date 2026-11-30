import Foundation
import XCTest
@testable import WSUMetal

let stateShaders = """
#include <metal_stdlib>
using namespace metal;

struct ColorOut { float4 position [[position]]; float4 color; };

// Positions and colours pulled from buffers 0 and 1.
vertex ColorOut colored_vertex(const device float4 *positions [[buffer(0)]], const device float4 *colors [[buffer(1)]],
                               uint vid [[vertex_id]]) {
    ColorOut out;
    out.position = positions[vid];
    out.color = colors[vid];
    return out;
}

fragment float4 colored_fragment(ColorOut in [[stage_in]]) {
    return in.color;
}

// Vertices from a vertex buffer through the pipeline's vertex descriptor,
// moved by `offset` for each instance.
struct AttributeIn {
    float2 position [[attribute(0)]];
    float4 color [[attribute(1)]];
};

vertex ColorOut attribute_vertex(AttributeIn in [[stage_in]], uint instance [[instance_id]],
                                 constant float2 &offset [[buffer(2)]]) {
    ColorOut out;
    out.position = float4(in.position + offset * float(instance), 0.0, 1.0);
    out.color = in.color;
    return out;
}

// Points of a size from buffer 1.
struct SizedPoint { float4 position [[position]]; float size [[point_size]]; float4 color; };

vertex SizedPoint sized_point(const device float4 *positions [[buffer(0)]], constant float &size [[buffer(1)]],
                              uint vid [[vertex_id]]) {
    SizedPoint out;
    out.position = positions[vid];
    out.size = size;
    out.color = float4(1.0, 1.0, 1.0, 1.0);
    return out;
}

fragment float4 sized_fragment(SizedPoint in [[stage_in]]) {
    return in.color;
}

// Reads texel (x, y) of texture 0 at each pixel.
struct QuadOut { float4 position [[position]]; };

vertex QuadOut copy_vertex(uint vid [[vertex_id]]) {
    QuadOut out;
    float2 corner = float2(float(vid & 1u), float(vid >> 1u));
    out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

fragment float4 copy_fragment(QuadOut in [[stage_in]], texture2d<float, access::read> source [[texture(0)]]) {
    return source.read(uint2(in.position.xy));
}

// Samples texture 2 through sampler 3 at the coordinates from buffer 0.
fragment float4 sample_fragment(QuadOut in [[stage_in]], texture2d<float> source [[texture(2)]],
                                sampler filter [[sampler(3)]], constant float2 &coordinate [[buffer(0)]]) {
    return source.sample(filter, coordinate);
}
"""

/// Load and store actions, resolves, and each piece of state Metal keeps on
/// the encoder, drawn on WARP and read back.
final class EncoderStateTests: MetalTestCase {
    private lazy var flat = library(flatShaders)
    private lazy var shaders = library(stateShaders)

    /// Draws `flat_fragment` in `color` over a triangle or a quad.
    private func drawFlat(_ encoder: any MTLRenderCommandEncoder, _ positions: [SIMD4<Float>], color: SIMD4<Float>,
                          type: MTLPrimitiveType = .triangle) {
        var color = color
        encoder.setVertexBuffer(buffer(positions), offset: 0, index: 0)
        encoder.setFragmentBytes(&color, length: 16, index: 0)
        encoder.drawPrimitives(type: type, vertexStart: 0, vertexCount: positions.count)
    }

    private let fullQuad: [SIMD4<Float>] = [[-1, -1, 0, 1], [1, -1, 0, 1], [-1, 1, 0, 1], [1, 1, 0, 1]]

    /// The same quad at depth `z`.
    private func quad(depth z: Float) -> [SIMD4<Float>] { fullQuad.map { SIMD4($0.x, $0.y, z, 1) } }

    // MARK: Load and store actions

    func testClearsEachFormat() {
        // Values that are not halfway between two 8-bit levels, which Direct3D
        // may round either way.
        let rgba = makeTexture(.rgba8Unorm, 2, 2)
        render(pass(rgba, clear: MTLClearColor(red: 1, green: 0.75, blue: 0.25, alpha: 0))) { _ in }
        XCTAssertEqual(pixels(rgba, as: UInt8.self), [UInt8](repeating: 0, count: 4).enumerated().flatMap { _ in [255, 191, 64, 0] as [UInt8] })

        let bgra = makeTexture(.bgra8Unorm, 1, 1)
        render(pass(bgra, clear: MTLClearColor(red: 1, green: 0.75, blue: 0, alpha: 1))) { _ in }
        XCTAssertEqual(pixels(bgra, as: UInt8.self), [0, 191, 255, 255], "bgra stores blue first")

        // An sRGB target stores the linear clear colour encoded: linear 0.5 is
        // sRGB 187.5, so 187 or 188 within Direct3D's tolerance.
        let srgb = makeTexture(.bgra8Unorm_srgb, 1, 1)
        render(pass(srgb, clear: MTLClearColor(red: 0.5, green: 0, blue: 1, alpha: 1))) { _ in }
        let encoded = pixels(srgb, as: UInt8.self)
        XCTAssertEqual([encoded[0], encoded[1], encoded[3]], [255, 0, 255])
        XCTAssertTrue([187, 188].contains(encoded[2]), "\(encoded)")

        let float = makeTexture(.rgba32Float, 1, 1)
        render(pass(float, clear: MTLClearColor(red: -2, green: 0.125, blue: 1e6, alpha: 3))) { _ in }
        XCTAssertEqual(pixels(float, as: Float.self), [-2, 0.125, 1e6, 3])

        let single = makeTexture(.r32Float, 2, 1)
        render(pass(single, clear: MTLClearColor(red: 0.75, green: 9, blue: 9, alpha: 9))) { _ in }
        XCTAssertEqual(pixels(single, as: Float.self, components: 1), [0.75, 0.75])
    }

    func testLoadKeepsWhatAnEarlierPassDrew() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba8Unorm])
        let target = makeTexture(.rgba8Unorm, 4, 4)
        // Pass one fills the left half red; pass two loads and fills the top half green.
        let left: [SIMD4<Float>] = [[-1, -1, 0, 1], [0, -1, 0, 1], [-1, 1, 0, 1], [0, 1, 0, 1]]
        let top: [SIMD4<Float>] = [[-1, 0, 0, 1], [1, 0, 0, 1], [-1, 1, 0, 1], [1, 1, 0, 1]]
        render(pass(target, clear: MTLClearColor(red: 0, green: 0, blue: 1, alpha: 1))) { encoder in
            encoder.setRenderPipelineState(state)
            drawFlat(encoder, left, color: [1, 0, 0, 1], type: .triangleStrip)
        }
        render(pass(target, load: .load)) { encoder in
            encoder.setRenderPipelineState(state)
            drawFlat(encoder, top, color: [0, 1, 0, 1], type: .triangleStrip)
        }
        let result = pixels(target, as: UInt8.self)
        XCTAssertEqual(pixel(result, 0, 0, width: 4), [0, 255, 0, 255])
        XCTAssertEqual(pixel(result, 3, 1, width: 4), [0, 255, 0, 255])
        XCTAssertEqual(pixel(result, 1, 3, width: 4), [255, 0, 0, 255])
        XCTAssertEqual(pixel(result, 3, 3, width: 4), [0, 0, 255, 255])
        // And a later clear replaces everything.
        render(pass(target, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0))) { _ in }
        XCTAssertTrue(pixels(target, as: UInt8.self).allSatisfy { $0 == 0 })
    }

    func testMultisampleResolve() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba8Unorm], samples: 4)
        let multisample = makeTexture(.rgba8Unorm, 8, 8, usage: .renderTarget, samples: 4, storage: .memoryless)
        let resolved = makeTexture(.rgba8Unorm, 8, 8)
        // A triangle whose long edge crosses pixels diagonally.
        render(pass(multisample, store: .multisampleResolve, resolve: resolved)) { encoder in
            encoder.setRenderPipelineState(state)
            drawFlat(encoder, [[-1, -1, 0, 1], [1, -1, 0, 1], [-1, 1, 0, 1]], color: [1, 1, 1, 1])
        }
        let all = pixels(resolved, as: UInt8.self)
        let red = stride(from: 0, to: 256, by: 4).map { all[$0] }
        XCTAssertEqual(red[7 * 8 + 0], 255, "inside")
        XCTAssertEqual(red[0 * 8 + 7], 0, "outside")
        // Edge pixels hold a fraction of four samples.
        let partial = red.filter { $0 != 0 && $0 != 255 }
        XCTAssertFalse(partial.isEmpty, "a multisample edge has partially covered pixels")
        // Half is 127.5 of 255, which Direct3D may round either way.
        XCTAssertTrue(partial.allSatisfy { [64, 127, 128, 191].contains($0) }, "fractions of four samples: \(Set(partial))")
    }

    /// LAD resolves the top-left corner of a frame-sized multisample texture
    /// into a smaller texture, restricting the pass with renderTargetWidth.
    func testResolveIntoASmallerTextureOfARestrictedPass() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba8Unorm], samples: 4)
        let multisample = makeTexture(.rgba8Unorm, 16, 16, usage: .renderTarget, samples: 4)
        let area = makeTexture(.rgba8Unorm, 6, 5)
        let pass = pass(multisample, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0), store: .multisampleResolve, resolve: area)
        pass.renderTargetWidth = 6
        pass.renderTargetHeight = 5
        render(pass) { encoder in
            encoder.setRenderPipelineState(state)
            encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: 6, height: 5, znear: 0, zfar: 1))
            drawFlat(encoder, fullQuad, color: [0, 1, 0, 1], type: .triangleStrip)
        }
        XCTAssertEqual(pixels(area, as: UInt8.self), [UInt8](repeating: 0, count: 30).flatMap { _ in [0, 255, 0, 255] as [UInt8] })
    }

    // MARK: Rasterizer state

    /// A clockwise and a counter-clockwise triangle, side by side.
    private func drawWindingPair(cull: MTLCullMode?, winding: MTLWinding?) -> (clockwise: Bool, counterClockwise: Bool) {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba8Unorm])
        let target = makeTexture(.rgba8Unorm, 8, 4)
        // Left half: clockwise as seen on screen (y up in clip space). Right half: counter-clockwise.
        let clockwise: [SIMD4<Float>] = [[-1, -1, 0, 1], [-1, 1, 0, 1], [0, -1, 0, 1]]
        let counterClockwise: [SIMD4<Float>] = [[0, -1, 0, 1], [1, -1, 0, 1], [0, 1, 0, 1]]
        render(pass(target)) { encoder in
            encoder.setRenderPipelineState(state)
            if let cull { encoder.setCullMode(cull) }
            if let winding { encoder.setFrontFacing(winding) }
            drawFlat(encoder, clockwise, color: [1, 1, 1, 1])
            drawFlat(encoder, counterClockwise, color: [1, 1, 1, 1])
        }
        let result = pixels(target, as: UInt8.self)
        return (pixel(result, 0, 3, width: 8)[0] == 255, pixel(result, 4, 3, width: 8)[0] == 255)
    }

    func testCullModeAndWinding() {
        XCTAssertTrue(drawWindingPair(cull: nil, winding: nil) == (true, true), "Metal culls nothing by default")
        XCTAssertTrue(drawWindingPair(cull: .back, winding: nil) == (true, false), "clockwise is the default front face")
        XCTAssertTrue(drawWindingPair(cull: .front, winding: nil) == (false, true))
        XCTAssertTrue(drawWindingPair(cull: .back, winding: .counterClockwise) == (false, true))
        XCTAssertTrue(drawWindingPair(cull: .none, winding: .counterClockwise) == (true, true))
    }

    func testScissorRectangle() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba8Unorm])
        let target = makeTexture(.rgba8Unorm, 8, 8)
        render(pass(target)) { encoder in
            encoder.setRenderPipelineState(state)
            encoder.setScissorRect(MTLScissorRect(x: 2, y: 1, width: 3, height: 4))
            drawFlat(encoder, fullQuad, color: [1, 1, 1, 1], type: .triangleStrip)
        }
        let lit = litPixels(pixels(target, as: UInt8.self), width: 8)
        XCTAssertEqual(Set(lit), Set((1..<5).flatMap { y in (2..<5).map { [$0, y] } }))
    }

    func testViewport() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba8Unorm])
        let target = makeTexture(.rgba8Unorm, 8, 8)
        render(pass(target)) { encoder in
            encoder.setRenderPipelineState(state)
            encoder.setViewport(MTLViewport(originX: 4, originY: 2, width: 4, height: 2, znear: 0, zfar: 1))
            drawFlat(encoder, fullQuad, color: [1, 1, 1, 1], type: .triangleStrip)
        }
        let lit = litPixels(pixels(target, as: UInt8.self), width: 8)
        XCTAssertEqual(Set(lit), Set((2..<4).flatMap { y in (4..<8).map { [$0, y] } }))
    }

    func testRenderTargetWidthRestrictsTheDefaultViewport() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba8Unorm])
        let target = makeTexture(.rgba8Unorm, 8, 8)
        let pass = pass(target)
        pass.renderTargetWidth = 2
        pass.renderTargetHeight = 3
        render(pass) { encoder in
            encoder.setRenderPipelineState(state)
            drawFlat(encoder, fullQuad, color: [1, 1, 1, 1], type: .triangleStrip)
        }
        let lit = litPixels(pixels(target, as: UInt8.self), width: 8)
        XCTAssertEqual(Set(lit), Set((0..<3).flatMap { y in (0..<2).map { [$0, y] } }))
    }

    func testTriangleFillModeLines() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba8Unorm])
        let target = makeTexture(.rgba8Unorm, 16, 16)
        render(pass(target)) { encoder in
            encoder.setRenderPipelineState(state)
            encoder.setTriangleFillMode(.lines)
            drawFlat(encoder, [[-0.9, -0.9, 0, 1], [0.9, -0.9, 0, 1], [-0.9, 0.9, 0, 1]], color: [1, 1, 1, 1])
        }
        let result = pixels(target, as: UInt8.self)
        // The outline is drawn and the inside is not.
        XCTAssertEqual(pixel(result, 4, 11, width: 16), [0, 0, 0, 0], "inside the outline")
        XCTAssertFalse(litPixels(result, width: 16).isEmpty)
    }

    // MARK: Depth and stencil

    private func depthPass(_ color: any MTLTexture, _ depth: any MTLTexture, clearDepth: Double, load: MTLLoadAction = .clear)
        -> MTLRenderPassDescriptor {
        let pass = pass(color, load: load)
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = load
        pass.depthAttachment.clearDepth = clearDepth
        pass.depthAttachment.storeAction = .store
        return pass
    }

    private func depthState(_ compare: MTLCompareFunction, write: Bool) -> any MTLDepthStencilState {
        let descriptor = MTLDepthStencilDescriptor()
        descriptor.depthCompareFunction = compare
        descriptor.isDepthWriteEnabled = write
        return device.makeDepthStencilState(descriptor: descriptor)!
    }

    /// Reverse depth: cleared to 0, nearer is greater.
    func testDepthTestAndWriteWithReverseDepth() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba8Unorm], depth: .depth32Float)
        let color = makeTexture(.rgba8Unorm, 4, 4)
        let depth = makeTexture(.depth32Float, 4, 4, usage: [.renderTarget, .shaderRead])
        let greater = depthState(.greater, write: true)
        // Near (0.6, red) first, then far (0.3, green): the far quad fails the test.
        render(depthPass(color, depth, clearDepth: 0)) { encoder in
            encoder.setRenderPipelineState(state)
            encoder.setDepthStencilState(greater)
            drawFlat(encoder, quad(depth: 0.6), color: [1, 0, 0, 1], type: .triangleStrip)
            drawFlat(encoder, quad(depth: 0.3), color: [0, 1, 0, 1], type: .triangleStrip)
        }
        XCTAssertEqual(pixel(pixels(color, as: UInt8.self), 1, 1, width: 4), [255, 0, 0, 255])
        XCTAssertEqual(pixels(depth, as: Float.self, components: 1), [Float](repeating: 0.6, count: 16))
        // Far first, then near: the near quad passes and is written.
        render(depthPass(color, depth, clearDepth: 0)) { encoder in
            encoder.setRenderPipelineState(state)
            encoder.setDepthStencilState(greater)
            drawFlat(encoder, quad(depth: 0.3), color: [0, 1, 0, 1], type: .triangleStrip)
            drawFlat(encoder, quad(depth: 0.6), color: [1, 0, 0, 1], type: .triangleStrip)
        }
        XCTAssertEqual(pixel(pixels(color, as: UInt8.self), 1, 1, width: 4), [255, 0, 0, 255])
        // Without depth writes the stored depth stays at the clear value, so a later far quad passes too.
        render(depthPass(color, depth, clearDepth: 0)) { encoder in
            encoder.setRenderPipelineState(state)
            encoder.setDepthStencilState(depthState(.greater, write: false))
            drawFlat(encoder, quad(depth: 0.6), color: [1, 0, 0, 1], type: .triangleStrip)
            drawFlat(encoder, quad(depth: 0.3), color: [0, 1, 0, 1], type: .triangleStrip)
        }
        XCTAssertEqual(pixel(pixels(color, as: UInt8.self), 1, 1, width: 4), [0, 255, 0, 255])
        XCTAssertEqual(pixels(depth, as: Float.self, components: 1), [Float](repeating: 0, count: 16))
        // With no depth-stencil state set, every fragment passes and nothing is written (Metal's default).
        render(depthPass(color, depth, clearDepth: 0.5)) { encoder in
            encoder.setRenderPipelineState(state)
            drawFlat(encoder, quad(depth: 0.9), color: [0, 0, 1, 1], type: .triangleStrip)
            drawFlat(encoder, quad(depth: 0.1), color: [1, 1, 0, 1], type: .triangleStrip)
        }
        XCTAssertEqual(pixel(pixels(color, as: UInt8.self), 1, 1, width: 4), [255, 255, 0, 255])
        XCTAssertEqual(pixels(depth, as: Float.self, components: 1), [Float](repeating: 0.5, count: 16))
    }

    func testDepthBias() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba8Unorm], depth: .depth32Float)
        let color = makeTexture(.rgba8Unorm, 4, 4)
        let depth = makeTexture(.depth32Float, 4, 4, usage: [.renderTarget, .shaderRead])
        func biased(_ bias: Float, slope: Float, clamp: Float) -> Float {
            render(depthPass(color, depth, clearDepth: 1)) { encoder in
                encoder.setRenderPipelineState(state)
                encoder.setDepthStencilState(depthState(.always, write: true))
                encoder.setDepthBias(bias, slopeScale: slope, clamp: clamp)
                drawFlat(encoder, quad(depth: 0.5), color: [1, 1, 1, 1], type: .triangleStrip)
            }
            return pixels(depth, as: Float.self, components: 1)[5]
        }
        XCTAssertEqual(biased(0, slope: 0, clamp: 0), 0.5)
        // A float depth buffer's bias unit at depth 0.5 is 2^(exponent(0.5) - 23) = 2^-24.
        XCTAssertEqual(biased(1000, slope: 0, clamp: 0), 0.5 + 1000 * powf(2, -24), accuracy: 1e-7)
        XCTAssertEqual(biased(1000, slope: 0, clamp: 1e-5), 0.5 + 1e-5, accuracy: 1e-7)
        // A flat quad has no slope, so the slope factor adds nothing.
        XCTAssertEqual(biased(0, slope: 4, clamp: 0), 0.5)
    }

    func testStencil() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba8Unorm], depth: .depth32Float_stencil8,
                             stencil: .depth32Float_stencil8)
        let color = makeTexture(.rgba8Unorm, 8, 8)
        let depthStencil = makeTexture(.depth32Float_stencil8, 8, 8, usage: .renderTarget)
        func stencil(_ compare: MTLCompareFunction, pass operation: MTLStencilOperation) -> any MTLDepthStencilState {
            let face = MTLStencilDescriptor()
            face.stencilCompareFunction = compare
            face.depthStencilPassOperation = operation
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.frontFaceStencil = face
            descriptor.backFaceStencil = face
            return device.makeDepthStencilState(descriptor: descriptor)!
        }
        let pass = pass(color)
        pass.depthAttachment.texture = depthStencil
        pass.stencilAttachment.texture = depthStencil
        pass.stencilAttachment.loadAction = .clear
        pass.stencilAttachment.clearStencil = 0
        render(pass) { encoder in
            encoder.setRenderPipelineState(state)
            // Mark the left half with 3, invisibly.
            encoder.setDepthStencilState(stencil(.always, pass: .replace))
            encoder.setStencilReferenceValue(3)
            drawFlat(encoder, [[-1, -1, 0, 1], [0, -1, 0, 1], [-1, 1, 0, 1], [0, 1, 0, 1]], color: [0, 0, 0, 0], type: .triangleStrip)
            // Draw everywhere the stencil equals 3.
            encoder.setDepthStencilState(stencil(.equal, pass: .keep))
            drawFlat(encoder, fullQuad, color: [1, 1, 1, 1], type: .triangleStrip)
        }
        let lit = litPixels(pixels(color, as: UInt8.self), width: 8)
        XCTAssertEqual(Set(lit), Set((0..<8).flatMap { y in (0..<4).map { [$0, y] } }))
    }

    // MARK: Blending

    /// Draws `source` over `destination` on one float pixel with a blend.
    private func blend(_ source: SIMD4<Float>, over destination: MTLClearColor, blendColor: SIMD4<Float>? = nil,
                       _ configure: @escaping (MTLRenderPipelineColorAttachmentDescriptor) -> Void) -> [Float] {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba32Float]) { descriptor in
            configure(descriptor.colorAttachments[0])
        }
        let target = makeTexture(.rgba32Float, 1, 1)
        render(pass(target, clear: destination)) { encoder in
            encoder.setRenderPipelineState(state)
            if let blendColor { encoder.setBlendColor(red: blendColor.x, green: blendColor.y, blue: blendColor.z, alpha: blendColor.w) }
            drawFlat(encoder, fullQuad, color: source, type: .triangleStrip)
        }
        return pixels(target, as: Float.self)
    }

    func testBlendModes() {
        let destination = MTLClearColor(red: 0.5, green: 0.25, blue: 1, alpha: 0.5)
        let source: SIMD4<Float> = [1, 0.5, 0, 0.25]
        // Off: the source replaces the destination.
        XCTAssertEqual(blend(source, over: destination) { _ in }, [1, 0.5, 0, 0.25])
        // Source over: s * a + d * (1 - a).
        XCTAssertEqual(blend(source, over: destination) { attachment in
            attachment.isBlendingEnabled = true
            attachment.sourceRGBBlendFactor = .sourceAlpha
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }, [0.625, 0.3125, 0.75, 0.625])
        // Max and min, which ignore the factors.
        XCTAssertEqual(blend(source, over: destination) { attachment in
            attachment.isBlendingEnabled = true
            attachment.rgbBlendOperation = .max
            attachment.alphaBlendOperation = .max
        }, [1, 0.5, 1, 0.5])
        XCTAssertEqual(blend(source, over: destination) { attachment in
            attachment.isBlendingEnabled = true
            attachment.rgbBlendOperation = .min
            attachment.alphaBlendOperation = .min
        }, [0.5, 0.25, 0, 0.25])
        // Subtract and reverse subtract, with factors one.
        XCTAssertEqual(blend(source, over: destination) { attachment in
            attachment.isBlendingEnabled = true
            attachment.destinationRGBBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .one
            attachment.rgbBlendOperation = .subtract
            attachment.alphaBlendOperation = .reverseSubtract
        }, [0.5, 0.25, -1, 0.25])
        // The blend colour as a factor.
        XCTAssertEqual(blend(source, over: destination, blendColor: [0.5, 0.5, 0.5, 0.5]) { attachment in
            attachment.isBlendingEnabled = true
            attachment.sourceRGBBlendFactor = .blendColor
            attachment.destinationRGBBlendFactor = .oneMinusBlendColor
            attachment.sourceAlphaBlendFactor = .blendAlpha
            attachment.destinationAlphaBlendFactor = .zero
        }, [0.75, 0.375, 0.5, 0.125])
        // Destination factors.
        XCTAssertEqual(blend(source, over: destination) { attachment in
            attachment.isBlendingEnabled = true
            attachment.sourceRGBBlendFactor = .destinationAlpha
            attachment.destinationRGBBlendFactor = .zero
            attachment.sourceAlphaBlendFactor = .destinationColor
            attachment.destinationAlphaBlendFactor = .zero
        }, [0.5, 0.25, 0, 0.125])
    }

    func testColorWriteMask() {
        let destination = MTLClearColor(red: 0.5, green: 0.25, blue: 1, alpha: 0.5)
        XCTAssertEqual(blend([1, 0.5, 0, 0.25], over: destination) { $0.writeMask = [.red, .alpha] }, [1, 0.25, 1, 0.25])
        XCTAssertEqual(blend([1, 0.5, 0, 0.25], over: destination) { $0.writeMask = [.green, .blue] }, [0.5, 0.5, 0, 0.5])
        XCTAssertEqual(blend([1, 0.5, 0, 0.25], over: destination) { $0.writeMask = [] }, [0.5, 0.25, 1, 0.5])
    }

    // MARK: Draws

    private func attributePipeline(stepRate: Int = 1, perInstanceColor: Bool = false) -> any MTLRenderPipelineState {
        let vertexDescriptor = MTLVertexDescriptor()
        vertexDescriptor.attributes[0].format = .float2
        vertexDescriptor.attributes[0].offset = 0
        vertexDescriptor.attributes[0].bufferIndex = 0
        vertexDescriptor.attributes[1].format = .uchar4Normalized
        vertexDescriptor.attributes[1].offset = perInstanceColor ? 0 : 8
        vertexDescriptor.attributes[1].bufferIndex = perInstanceColor ? 1 : 0
        vertexDescriptor.layouts[0].stride = perInstanceColor ? 8 : 12
        if perInstanceColor {
            vertexDescriptor.layouts[1].stride = 4
            vertexDescriptor.layouts[1].stepFunction = .perInstance
            vertexDescriptor.layouts[1].stepRate = stepRate
        }
        return pipeline(shaders, "attribute_vertex", "colored_fragment", formats: [.rgba8Unorm], vertexDescriptor: vertexDescriptor)
    }

    /// A unit square in the bottom-left pixel of an 8 x 8 target, as vertex
    /// data: float2 position, four bytes of colour.
    private func squareVertices(color: [UInt8]) -> [UInt8] {
        let corners: [[Float]] = [[-1, -1], [-0.75, -1], [-1, -0.75], [-0.75, -0.75]]
        return corners.flatMap { corner in corner.withUnsafeBytes { Array($0) } + color }
    }

    func testInstancedDrawsWithAVertexDescriptor() {
        let state = attributePipeline()
        let target = makeTexture(.rgba8Unorm, 8, 8)
        var offset = SIMD2<Float>(0.25, 0.5)
        render(pass(target)) { encoder in
            encoder.setRenderPipelineState(state)
            encoder.setVertexBuffer(buffer(squareVertices(color: [255, 0, 0, 255])), offset: 0, index: 0)
            encoder.setVertexBytes(&offset, length: 8, index: 2)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 3)
        }
        // Instance i lands i pixels right and 2i pixels up of the bottom-left pixel.
        let lit = litPixels(pixels(target, as: UInt8.self), width: 8)
        XCTAssertEqual(Set(lit), [[0, 7], [1, 5], [2, 3]])
    }

    func testPerInstanceAttributesAndIndexedInstancedDraws() {
        let state = attributePipeline(stepRate: 2, perInstanceColor: true)
        let target = makeTexture(.rgba8Unorm, 8, 8)
        var offset = SIMD2<Float>(0.25, 0)
        let positions: [Float] = [-1, -1, -0.75, -1, -1, -0.75, -0.75, -0.75]
        // Two instances share each colour.
        let colors: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255]
        let indices: [UInt16] = [9, 9, 0, 1, 2, 2, 1, 3]   // two unused indices before the offset
        render(pass(target)) { encoder in
            encoder.setRenderPipelineState(state)
            encoder.setVertexBuffer(buffer(positions), offset: 0, index: 0)
            encoder.setVertexBuffer(buffer(colors), offset: 0, index: 1)
            encoder.setVertexBytes(&offset, length: 8, index: 2)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: 6, indexType: .uint16, indexBuffer: buffer(indices),
                                          indexBufferOffset: 4, instanceCount: 4)
        }
        let result = pixels(target, as: UInt8.self)
        XCTAssertEqual(pixel(result, 0, 7, width: 8), [255, 0, 0, 255])
        XCTAssertEqual(pixel(result, 1, 7, width: 8), [255, 0, 0, 255])
        XCTAssertEqual(pixel(result, 2, 7, width: 8), [0, 255, 0, 255])
        XCTAssertEqual(pixel(result, 3, 7, width: 8), [0, 255, 0, 255])
        XCTAssertEqual(litPixels(result, width: 8).count, 4)
    }

    func testPointsOfAnotherSizeAreSquares() {
        let state = pipeline(shaders, "sized_point", "sized_fragment", formats: [.rgba8Unorm])
        let target = makeTexture(.rgba8Unorm, 16, 16)
        // The centre of pixel (10, 4): NDC x = 10.5 / 8 - 1, y = 1 - 4.5 / 8.
        let center = buffer([SIMD4<Float>(10.5 / 8 - 1, 1 - 4.5 / 8, 0, 1)])
        func draw(size: Float) -> [[Int]] {
            var size = size
            render(pass(target)) { encoder in
                encoder.setRenderPipelineState(state)
                encoder.setVertexBuffer(center, offset: 0, index: 0)
                encoder.setVertexBytes(&size, length: 4, index: 1)
                encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: 1)
            }
            return litPixels(pixels(target, as: UInt8.self), width: 16)
        }
        XCTAssertEqual(draw(size: 1), [[10, 4]])
        XCTAssertEqual(Set(draw(size: 5)), Set((2..<7).flatMap { y in (8..<13).map { [$0, y] } }))
        XCTAssertEqual(draw(size: 4).count, 16)
    }

    /// A 2 x 1 texture, black and white, sampled through sampler states.
    func testSamplers() {
        let state = pipeline(shaders, "copy_vertex", "sample_fragment", formats: [.rgba32Float])
        let source = makeTexture(.rgba8Unorm, 2, 1, usage: .shaderRead)
        let texels: [UInt8] = [0, 0, 0, 255, 255, 255, 255, 255]
        texels.withUnsafeBytes { source.replace(region: MTLRegionMake2D(0, 0, 2, 1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 8) }
        let target = makeTexture(.rgba32Float, 1, 1)
        func sample(at x: Float, _ configure: (MTLSamplerDescriptor) -> Void) -> Float {
            let descriptor = MTLSamplerDescriptor()
            configure(descriptor)
            let sampler = device.makeSamplerState(descriptor: descriptor)!
            var coordinate = SIMD2<Float>(x, 0.5)
            render(pass(target)) { encoder in
                encoder.setRenderPipelineState(state)
                encoder.setFragmentTexture(source, index: 2)
                encoder.setFragmentSamplerState(sampler, index: 3)
                encoder.setFragmentBytes(&coordinate, length: 8, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            return pixels(target, as: Float.self)[0]
        }
        // Halfway between the texel centres: nearest picks one, linear averages them.
        XCTAssertEqual(sample(at: 0.5) { _ in }, 1)
        XCTAssertEqual(sample(at: 0.5) { $0.minFilter = .linear; $0.magFilter = .linear }, 0.5, accuracy: 0.01)
        // Outside the texture: clamped to the edge, repeated, or the border.
        XCTAssertEqual(sample(at: 1.25) { _ in }, 1)
        XCTAssertEqual(sample(at: 1.25) { $0.sAddressMode = .repeat }, 0)
        XCTAssertEqual(sample(at: 1.25) { $0.sAddressMode = .clampToBorderColor; $0.borderColor = .opaqueBlack }, 0)
        XCTAssertEqual(sample(at: -0.25) { $0.sAddressMode = .clampToBorderColor; $0.borderColor = .opaqueWhite }, 1)
        // Equal descriptors share one Direct3D state.
        let a = device.makeSamplerState(descriptor: MTLSamplerDescriptor()) as! SamplerState
        let b = device.makeSamplerState(descriptor: MTLSamplerDescriptor()) as! SamplerState
        XCTAssertTrue(a.state === b.state)
    }

    func testLinesAndLineStrips() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba8Unorm])
        let target = makeTexture(.rgba8Unorm, 8, 8)
        // A horizontal line from the centre of pixel (1, 2) to the centre of
        // pixel (6, 2). The last pixel is left out, as lines are rasterized.
        let y: Float = 1 - 2.5 / 4
        render(pass(target)) { encoder in
            encoder.setRenderPipelineState(state)
            drawFlat(encoder, [[1.5 / 4 - 1, y, 0, 1], [6.5 / 4 - 1, y, 0, 1]], color: [1, 1, 1, 1], type: .line)
        }
        XCTAssertEqual(Set(litPixels(pixels(target, as: UInt8.self), width: 8)), Set((1..<6).map { [$0, 2] }))
    }
}
