import Foundation
import WinSDK
import XCTest
@testable import WSUSceneKit

/// The device the rendering tests draw with: the software rasterizer (WARP),
/// so that every machine gives the same answers, unless
/// `WSU_METAL_TEST_HARDWARE` is set. Chosen before anything in the process
/// makes the device, as the Metal tests do.
enum RenderTestDevice {
    static let device: any MTLDevice = {
        if ProcessInfo.processInfo.environment["WSU_METAL_TEST_HARDWARE"] == nil {
            _ = SetEnvironmentVariableW(Array("WSU_METAL_DEVICE".utf16 + [0]), Array("warp".utf16 + [0]))
        }
        guard let device = MTLCreateSystemDefaultDevice() else { fatalError("no Metal device") }
        return device
    }()

    static let queue: any MTLCommandQueue = device.makeCommandQueue()!
}

/// A target of a test frame and what it reads back as.
struct RenderTarget {
    var color: any MTLTexture
    /// The single-sample texture a multisampled `color` resolves into.
    var resolve: (any MTLTexture)?
    var depth: (any MTLTexture)?

    var readable: any MTLTexture { resolve ?? color }
    var width: Int { color.width }
    var height: Int { color.height }
}

class RenderTestCase: XCTestCase {
    var device: any MTLDevice { RenderTestDevice.device }
    var queue: any MTLCommandQueue { RenderTestDevice.queue }

    // MARK: Targets

    func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int, samples: Int = 1) -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = samples > 1 ? .private : .shared
        if samples > 1 {
            descriptor.textureType = .type2DMultisample
            descriptor.sampleCount = samples
        }
        return device.makeTexture(descriptor: descriptor)!
    }

    /// A colour target, with a depth target unless `depth` is false; with
    /// `samples` above 1, both multisampled and the colour resolving into a
    /// single-sample texture.
    func target(_ format: MTLPixelFormat = .bgra8Unorm_srgb, _ width: Int = 64, _ height: Int = 64, samples: Int = 1,
                depth: Bool = true) -> RenderTarget {
        RenderTarget(color: texture(format, width, height, samples: samples),
                     resolve: samples > 1 ? texture(format, width, height) : nil,
                     depth: depth ? texture(.depth32Float, width, height, samples: samples) : nil)
    }

    /// The pass a frame draws into, as LAD makes it: colour cleared and kept
    /// (or resolved), depth cleared to 0 with reverse depth and 1 without.
    func pass(_ target: RenderTarget, clear: MTLClearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0),
              reverseZ: Bool = true) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target.color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = clear
        if let resolve = target.resolve {
            pass.colorAttachments[0].resolveTexture = resolve
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass.colorAttachments[0].storeAction = .store
        }
        if let depth = target.depth {
            pass.depthAttachment.texture = depth
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.clearDepth = reverseZ ? 0 : 1
            pass.depthAttachment.storeAction = .dontCare
        }
        return pass
    }

    /// Renders one frame into a new command buffer, commits it and waits.
    func render(_ renderer: SCNRenderer, into target: RenderTarget,
                clear: MTLClearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)) {
        let commandBuffer = queue.makeCommandBuffer()!
        renderer.render(withViewport: CGRect(x: 0, y: 0, width: target.width, height: target.height),
                        commandBuffer: commandBuffer, passDescriptor: pass(target, clear: clear, reverseZ: renderer.usesReverseZ))
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        XCTAssertEqual(commandBuffer.status, .completed)
    }

    // MARK: Reading back

    /// The BGRA bytes of an 8-bit four-channel texture, rows from the top.
    func bytes(_ texture: any MTLTexture) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
        result.withUnsafeMutableBytes { raw in
            texture.getBytes(raw.baseAddress!, bytesPerRow: texture.width * 4,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        return result
    }

    /// The values of a half-float texture of `channels` channels.
    func halves(_ texture: any MTLTexture, channels: Int) -> [Float] {
        var raw = [UInt16](repeating: 0, count: texture.width * texture.height * channels)
        raw.withUnsafeMutableBytes { bytes in
            texture.getBytes(bytes.baseAddress!, bytesPerRow: texture.width * channels * 2,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        return raw.map(Self.float)
    }

    /// An IEEE half as a Float.
    static func float(_ half: UInt16) -> Float {
        let sign: Float = half & 0x8000 != 0 ? -1 : 1
        let exponent = Int((half >> 10) & 0x1F), fraction = Float(half & 0x3FF)
        if exponent == 0 { return sign * fraction / 16_777_216 }
        if exponent == 31 { return fraction == 0 ? sign * .infinity : .nan }
        return sign * (1 + fraction / 1024) * Float(pow(2.0, Double(exponent - 15)))
    }

    /// One pixel of BGRA bytes, as (r, g, b, a).
    func rgba(_ bytes: [UInt8], _ x: Int, _ y: Int, width: Int) -> [UInt8] {
        let index = (y * width + x) * 4
        return [bytes[index + 2], bytes[index + 1], bytes[index], bytes[index + 3]]
    }

    // MARK: Scenes

    /// A scene with a camera at (0, 0, distance) looking down negative z:
    /// orthographic with half-height `scale`, or perspective with a vertical
    /// field of view of `fieldOfView` degrees. The clipping planes are fixed.
    func scene(orthographicScale scale: Double? = 1, fieldOfView: CGFloat = 60, distance: Float = 10)
        -> (scene: SCNScene, camera: SCNNode, renderer: SCNRenderer) {
        let scene = SCNScene()
        let camera = SCNNode()
        camera.camera = SCNCamera()
        if let scale {
            camera.camera!.usesOrthographicProjection = true
            camera.camera!.orthographicScale = scale
        } else {
            camera.camera!.fieldOfView = fieldOfView
        }
        camera.camera!.zNear = 1
        camera.camera!.zFar = 100
        camera.simdPosition = SIMD3(0, 0, distance)
        scene.rootNode.addChildNode(camera)
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = camera
        renderer.usesReverseZ = true
        renderer.autoenablesDefaultLighting = false
        return (scene, camera, renderer)
    }

    /// A geometry of triangles over `positions`, with 16-bit indices unless
    /// `wideIndices`.
    func triangles(_ positions: [SIMD3<Float>], indices: [Int]? = nil, normals: [SIMD3<Float>]? = nil,
                   wideIndices: Bool = false, primitive: SCNGeometryPrimitiveType = .triangles) -> SCNGeometry {
        var sources = [SCNGeometrySource(vertices: positions.map { SCNVector3($0) })]
        if let normals { sources.append(SCNGeometrySource(normals: normals.map { SCNVector3($0) })) }
        let order = indices ?? Array(positions.indices)
        let element = wideIndices
            ? SCNGeometryElement(indices: order.map { UInt32($0) }, primitiveType: primitive)
            : SCNGeometryElement(indices: order.map { UInt16($0) }, primitiveType: primitive)
        return SCNGeometry(sources: sources, elements: [element])
    }

    /// A square of side `size` in the plane z = `z`, facing +z, centred at (x, y).
    func quad(size: Float = 1, x: Float = 0, y: Float = 0, z: Float = 0, wideIndices: Bool = false) -> SCNGeometry {
        let h = size / 2
        return triangles([SIMD3(x - h, y - h, z), SIMD3(x + h, y - h, z), SIMD3(x + h, y + h, z), SIMD3(x - h, y + h, z)],
                         indices: [0, 1, 2, 0, 2, 3], wideIndices: wideIndices)
    }

    /// A constant material of a colour given in sRGB.
    func constant(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, alpha: CGFloat = 1) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
        return material
    }

    @discardableResult
    func add(_ geometry: SCNGeometry, _ material: SCNMaterial, to scene: SCNScene) -> SCNNode {
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        scene.rootNode.addChildNode(node)
        return node
    }
}
