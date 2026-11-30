import Foundation
import WinSDK
import XCTest
@testable import WSUMetal

/// The device the tests draw with: the software rasterizer (WARP), so that
/// every machine gives the same answers, unless `WSU_METAL_TEST_HARDWARE` is
/// set. The choice is made before anything in the process makes the device.
enum TestDevice {
    static let device: any MTLDevice = {
        if ProcessInfo.processInfo.environment["WSU_METAL_TEST_HARDWARE"] == nil {
            _ = SetEnvironmentVariableW(Array("WSU_METAL_DEVICE".utf16 + [0]), Array("warp".utf16 + [0]))
        }
        guard let device = MTLCreateSystemDefaultDevice() else { fatalError("no Metal device") }
        print("Metal tests run on \(device.name)\((device as? Direct3DDevice)?.isWARP == true ? " (WARP)" : "")")
        return device
    }()

    static let queue: any MTLCommandQueue = device.makeCommandQueue()!
}

/// The Metal sources the shader translator's tests keep: LAD's shaders and
/// the probes of the spike's run-time check.
enum Fixtures {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("ShaderTranslatorTests").appendingPathComponent("Fixtures")

    static func text(_ name: String) -> String {
        try! String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    }

    static func modifier(_ name: String) -> String { text("modifiers/" + name + ".metal") }
}

/// Helpers shared by the tests.
class MetalTestCase: XCTestCase {
    var device: any MTLDevice { TestDevice.device }
    var queue: any MTLCommandQueue { TestDevice.queue }

    func makeTexture(_ format: MTLPixelFormat, _ width: Int, _ height: Int, usage: MTLTextureUsage = [.renderTarget, .shaderRead],
                     samples: Int = 1, storage: MTLStorageMode = .shared) -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = usage
        descriptor.storageMode = storage
        if samples > 1 {
            descriptor.textureType = .type2DMultisample
            descriptor.sampleCount = samples
        }
        return device.makeTexture(descriptor: descriptor)!
    }

    func library(_ source: String) -> any MTLLibrary {
        do {
            return try device.makeLibrary(source: source, options: nil)
        } catch {
            fatalError("library did not compile: \(error)")
        }
    }

    func pipeline(_ library: any MTLLibrary, _ vertex: String, _ fragment: String?, formats: [MTLPixelFormat],
                  depth: MTLPixelFormat = .invalid, stencil: MTLPixelFormat = .invalid, samples: Int = 1,
                  vertexDescriptor: MTLVertexDescriptor? = nil,
                  configure: (MTLRenderPipelineDescriptor) -> Void = { _ in }) -> any MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: vertex)
        descriptor.fragmentFunction = fragment.flatMap { library.makeFunction(name: $0) }
        for (index, format) in formats.enumerated() { descriptor.colorAttachments[index].pixelFormat = format }
        descriptor.depthAttachmentPixelFormat = depth
        descriptor.stencilAttachmentPixelFormat = stencil
        descriptor.rasterSampleCount = samples
        descriptor.vertexDescriptor = vertexDescriptor
        configure(descriptor)
        do {
            return try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            fatalError("pipeline failed: \(error)")
        }
    }

    /// A pass over one colour target.
    func pass(_ target: any MTLTexture, load: MTLLoadAction = .clear, clear: MTLClearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0),
              store: MTLStoreAction = .store, resolve: (any MTLTexture)? = nil) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = load
        pass.colorAttachments[0].clearColor = clear
        pass.colorAttachments[0].storeAction = store
        pass.colorAttachments[0].resolveTexture = resolve
        return pass
    }

    /// Encodes one pass into a new command buffer, commits it and waits.
    @discardableResult
    func render(_ pass: MTLRenderPassDescriptor, _ body: (any MTLRenderCommandEncoder) -> Void) -> any MTLCommandBuffer {
        let commandBuffer = queue.makeCommandBuffer()!
        let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)!
        body(encoder)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        XCTAssertEqual(commandBuffer.status, .completed)
        return commandBuffer
    }

    /// Every pixel of a texture as components of `T`, `components` per pixel.
    func pixels<T>(_ texture: any MTLTexture, as type: T.Type, components: Int = 4) -> [T] {
        let bytesPerPixel = MemoryLayout<T>.stride * components
        var result = [T](unsafeUninitializedCapacity: texture.width * texture.height * components) { buffer, count in
            count = buffer.count
        }
        result.withUnsafeMutableBytes { raw in
            texture.getBytes(raw.baseAddress!, bytesPerRow: texture.width * bytesPerPixel,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        return result
    }

    /// The four components of one pixel of a float texture.
    func pixel(_ pixels: [Float], _ x: Int, _ y: Int, width: Int) -> [Float] {
        Array(pixels[(y * width + x) * 4..<(y * width + x) * 4 + 4])
    }

    func pixel(_ pixels: [UInt8], _ x: Int, _ y: Int, width: Int) -> [UInt8] {
        Array(pixels[(y * width + x) * 4..<(y * width + x) * 4 + 4])
    }

    /// Pixel coordinates of every pixel whose bytes are not all zero.
    func litPixels(_ pixels: [UInt8], width: Int) -> [[Int]] {
        var lit: [[Int]] = []
        for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index..<index + 4].contains(where: { $0 != 0 }) {
            lit.append([index / 4 % width, index / 4 / width])
        }
        return lit
    }

    /// A buffer holding `values`.
    func buffer<T>(_ values: [T], options: MTLResourceOptions = .storageModeShared) -> any MTLBuffer {
        values.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: options)! }
    }
}

/// A shader that draws flat triangles: positions pulled from buffer 0 in
/// normalized device coordinates, colour from buffer 1.
let flatShaders = """
#include <metal_stdlib>
using namespace metal;

struct FlatOut { float4 position [[position]]; };

vertex FlatOut flat_vertex(const device float4 *positions [[buffer(0)]], uint vid [[vertex_id]]) {
    FlatOut out;
    out.position = positions[vid];
    return out;
}

fragment float4 flat_fragment(FlatOut in [[stage_in]], constant float4 &color [[buffer(0)]]) {
    return color;
}

// A strip of four vertices covering the whole target.
vertex FlatOut quad_vertex(uint vid [[vertex_id]]) {
    FlatOut out;
    float2 corner = float2(float(vid & 1u), float(vid >> 1u));
    out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

// The quad at a depth from buffer 1.
vertex FlatOut quad_at_depth(uint vid [[vertex_id]], constant float &depth [[buffer(1)]]) {
    FlatOut out;
    float2 corner = float2(float(vid & 1u), float(vid >> 1u));
    out.position = float4(corner * 2.0 - 1.0, depth, 1.0);
    return out;
}
"""
