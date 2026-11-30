import Foundation
import XCTest
@testable import WSUMetal

/// Buffers are processor memory read when the commands run, through
/// whatever kind of Direct3D buffer each use needs.
final class BufferTests: MetalTestCase {
    private lazy var flat = library(flatShaders)
    private lazy var shaders = library(stateShaders)

    private let fullQuad: [SIMD4<Float>] = [[-1, -1, 0, 1], [1, -1, 0, 1], [-1, 1, 0, 1], [1, 1, 0, 1]]

    /// Metal's GPU reads a buffer when the command buffer runs, so bytes
    /// written after the draw is encoded and before commit are what it sees.
    func testABufferFilledAfterEncodingAndBeforeCommitIsWhatTheDrawSees() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba8Unorm])
        let target = makeTexture(.rgba8Unorm, 2, 2)
        let color = device.makeBuffer(length: 16, options: .storageModeShared)!
        let positions = device.makeBuffer(length: 64, options: .storageModeShared)!
        let commandBuffer = queue.makeCommandBuffer()!
        let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass(target))!
        encoder.setRenderPipelineState(state)
        encoder.setVertexBuffer(positions, offset: 0, index: 0)
        encoder.setFragmentBuffer(color, offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        // Both buffers are still zeros here; filled now.
        color.contents().storeBytes(of: SIMD4<Float>(0, 1, 0, 1), as: SIMD4<Float>.self)
        fullQuad.withUnsafeBytes { positions.contents().copyMemory(from: $0.baseAddress!, byteCount: 64) }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        XCTAssertEqual(pixels(target, as: UInt8.self), [UInt8](repeating: 0, count: 4).flatMap { _ in [0, 255, 0, 255] as [UInt8] })
    }

    /// A shader's `constant T &` reads `sizeof(T)` bytes from the binding's
    /// offset; Direct3D 11.0 binds whole constant buffers.
    func testAConstantBufferBoundAtAnOffset() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba32Float])
        let target = makeTexture(.rgba32Float, 1, 1)
        var values = [Float](repeating: -1, count: 128)
        values.replaceSubrange(64..<68, with: [0.25, 0.5, 0.75, 1])
        values.replaceSubrange(100..<104, with: [4, 3, 2, 1])
        let colors = buffer(values)
        render(pass(target)) { encoder in
            encoder.setRenderPipelineState(state)
            encoder.setVertexBuffer(buffer(fullQuad), offset: 0, index: 0)
            encoder.setFragmentBuffer(colors, offset: 256, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        XCTAssertEqual(pixels(target, as: Float.self), [0.25, 0.5, 0.75, 1])
        // setFragmentBufferOffset moves the same binding.
        render(pass(target)) { encoder in
            encoder.setRenderPipelineState(state)
            encoder.setVertexBuffer(buffer(fullQuad), offset: 0, index: 0)
            encoder.setFragmentBuffer(colors, offset: 0, index: 0)
            encoder.setFragmentBufferOffset(400, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        XCTAssertEqual(pixels(target, as: Float.self), [4, 3, 2, 1])
    }

    /// One buffer, three uses: positions read through a pointer, vertex
    /// attributes through a vertex descriptor, and constants.
    func testOneBufferAsVertexDataAndAsConstants() {
        // As float4 positions: the lower-left half of the top-right quadrant.
        // Its last element, read as a colour, is (0.25, 0.5, 0.75, 1).
        let shared = buffer([SIMD4<Float>(0, 0, 0, 1), SIMD4<Float>(1, 0, 0, 1), SIMD4<Float>(0, 1, 0, 1), SIMD4<Float>(0.25, 0.5, 0.75, 1)])
        let flatState = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba32Float])
        let vertexDescriptor = MTLVertexDescriptor()
        vertexDescriptor.attributes[0].format = .float2
        vertexDescriptor.attributes[0].bufferIndex = 0
        vertexDescriptor.attributes[1].format = .float4
        vertexDescriptor.attributes[1].bufferIndex = 1
        vertexDescriptor.layouts[0].stride = 16
        vertexDescriptor.layouts[1].stride = 0
        vertexDescriptor.layouts[1].stepFunction = .constant
        let attributeState = pipeline(shaders, "attribute_vertex", "colored_fragment", formats: [.rgba32Float],
                                      vertexDescriptor: vertexDescriptor)
        let target = makeTexture(.rgba32Float, 4, 4)
        var offset = SIMD2<Float>(0, 0)
        render(pass(target)) { encoder in
            // Draw one: positions through a pointer, colour from the same buffer's last element.
            encoder.setRenderPipelineState(flatState)
            encoder.setVertexBuffer(shared, offset: 0, index: 0)
            encoder.setFragmentBuffer(shared, offset: 48, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            // Draw two: the same positions as vertex attributes, mirrored by an
            // offset per instance onto the bottom-left quadrant; the colour
            // attribute steps never and reads the last element.
            encoder.setRenderPipelineState(attributeState)
            encoder.setVertexBuffer(shared, offset: 0, index: 0)
            encoder.setVertexBuffer(shared, offset: 48, index: 1)
            offset = SIMD2(-1, -1)
            encoder.setVertexBytes(&offset, length: 8, index: 2)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3, instanceCount: 2)
        }
        let result = pixels(target, as: Float.self)
        let color: [Float] = [0.25, 0.5, 0.75, 1]
        XCTAssertEqual(pixel(result, 2, 1, width: 4), color, "top-right quadrant, from the first draw")
        XCTAssertEqual(pixel(result, 0, 3, width: 4), color, "bottom-left quadrant, from the second draw's second instance")
        XCTAssertEqual(pixel(result, 3, 0, width: 4), [0, 0, 0, 0], "outside both triangles")
    }

    /// A private buffer cannot change after it is made, so it is uploaded
    /// once however many draws read it; every use still sees its bytes.
    func testPrivateBuffersAreUploadedOnce() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba32Float])
        let target = makeTexture(.rgba32Float, 1, 1)
        let positions = buffer(fullQuad, options: .storageModePrivate)
        for round in 0..<3 {
            let commandBuffer = queue.makeCommandBuffer()!
            let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass(target))!
            encoder.setRenderPipelineState(state)
            encoder.setVertexBuffer(positions, offset: 0, index: 0)
            var color = SIMD4<Float>(Float(round), 0, 0, 1)
            encoder.setFragmentBytes(&color, length: 16, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
            // The colour's constant buffer every time, the positions the first time only.
            XCTAssertEqual((commandBuffer as! CommandBuffer).uploads.count, round == 0 ? 2 : 1)
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            XCTAssertEqual(pixels(target, as: Float.self), [Float(round), 0, 0, 1])
        }
    }

    /// `setVertexBytes` copies at once: changing the source afterwards
    /// changes nothing.
    func testSetBytesCopiesAtOnce() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba32Float])
        let target = makeTexture(.rgba32Float, 1, 1)
        var color = SIMD4<Float>(1, 2, 3, 4)
        render(pass(target)) { encoder in
            encoder.setRenderPipelineState(state)
            encoder.setVertexBuffer(buffer(fullQuad), offset: 0, index: 0)
            encoder.setFragmentBytes(&color, length: 16, index: 0)
            color = SIMD4(9, 9, 9, 9)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        XCTAssertEqual(pixels(target, as: Float.self), [1, 2, 3, 4])
    }

    /// Two draws in one command buffer that bind different offsets of one
    /// buffer each see their own constants, and a draw sees later writes to a
    /// buffer up to commit, whichever draw encoded it.
    func testConstantsPerDraw() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba32Float])
        let target = makeTexture(.rgba32Float, 2, 1)
        let colors = device.makeBuffer(length: 512, options: .storageModeShared)!
        let left: [SIMD4<Float>] = [[-1, -1, 0, 1], [0, -1, 0, 1], [-1, 1, 0, 1], [0, 1, 0, 1]]
        let right: [SIMD4<Float>] = [[0, -1, 0, 1], [1, -1, 0, 1], [0, 1, 0, 1], [1, 1, 0, 1]]
        let commandBuffer = queue.makeCommandBuffer()!
        let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass(target))!
        encoder.setRenderPipelineState(state)
        encoder.setVertexBuffer(buffer(left), offset: 0, index: 0)
        encoder.setFragmentBuffer(colors, offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.setVertexBuffer(buffer(right), offset: 0, index: 0)
        encoder.setFragmentBufferOffset(256, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        colors.contents().storeBytes(of: SIMD4<Float>(1, 0, 0, 1), as: SIMD4<Float>.self)
        colors.contents().storeBytes(of: SIMD4<Float>(0, 0, 1, 1), toByteOffset: 256, as: SIMD4<Float>.self)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        XCTAssertEqual(pixels(target, as: Float.self), [1, 0, 0, 1, 0, 0, 1, 1])
    }

    /// A render target drawn in one pass and read as a texture in the next,
    /// in one command buffer.
    func testARenderTargetSampledInALaterPass() {
        let flatState = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba8Unorm])
        let copyState = pipeline(shaders, "copy_vertex", "copy_fragment", formats: [.rgba8Unorm])
        let first = makeTexture(.rgba8Unorm, 4, 4, usage: [.renderTarget, .shaderRead], storage: .private)
        let second = makeTexture(.rgba8Unorm, 4, 4)
        let commandBuffer = queue.makeCommandBuffer()!
        var encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass(first, clear: MTLClearColor(red: 0, green: 0, blue: 1, alpha: 1)))!
        encoder.setRenderPipelineState(flatState)
        var color = SIMD4<Float>(1, 0, 0, 1)
        encoder.setVertexBuffer(buffer([SIMD4<Float>(-1, -1, 0, 1), SIMD4<Float>(0, -1, 0, 1), SIMD4<Float>(-1, 1, 0, 1),
                                        SIMD4<Float>(0, 1, 0, 1)]), offset: 0, index: 0)
        encoder.setFragmentBytes(&color, length: 16, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass(second))!
        encoder.setRenderPipelineState(copyState)
        encoder.setFragmentTexture(first, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        let result = pixels(second, as: UInt8.self)
        XCTAssertEqual(pixel(result, 0, 2, width: 4), [255, 0, 0, 255])
        XCTAssertEqual(pixel(result, 3, 2, width: 4), [0, 0, 255, 255])
    }
}
