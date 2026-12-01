import XCTest
@testable import WSUSceneKit

/// Passes as LAD makes them: four samples resolving into a single-sample
/// texture, in each of the formats LAD draws into, and several renders into
/// one command buffer before it is committed.
final class RenderPassTests: RenderTestCase {
    /// A constant material of linear grey 0.25: a number is taken as linear.
    private func grey() -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = NSNumber(value: 0.25)
        return material
    }

    /// A triangle with slanted edges, so that edge pixels are partly covered.
    private func slanted() -> SCNGeometry {
        triangles([SIMD3(-0.7, -0.6, 0), SIMD3(0.65, -0.45, 0), SIMD3(0.05, 0.7, 0)])
    }

    func testMultisampledPassesResolveIntoEachFormat() {
        for (format, channels) in [(MTLPixelFormat.bgra8Unorm_srgb, 4), (.rgba16Float, 4), (.r16Float, 1)] {
            let (scene, _, renderer) = scene()
            add(slanted(), grey(), to: scene)
            let target = target(format, samples: 4)
            render(renderer, into: target)
            // Linear 0.25 is 0.25 in a float target and sRGB 0.53710 (byte
            // 136.96, so 137) in the 8-bit one.
            var covered = 0, partial = 0
            if format == .bgra8Unorm_srgb {
                let image = bytes(target.readable)
                XCTAssertEqual(rgba(image, 32, 32, width: 64), [137, 137, 137, 255])
                for index in stride(from: 0, to: image.count, by: 4) {
                    if image[index + 3] == 255 { covered += 1 } else if image[index + 3] > 0 { partial += 1 }
                }
            } else {
                let values = halves(target.readable, channels: channels)
                let centre = (32 * 64 + 32) * channels
                XCTAssertEqual(values[centre], 0.25, "\(format)")
                for index in stride(from: 0, to: values.count, by: channels) {
                    if values[index] == 0.25 { covered += 1 } else if values[index] > 0 { partial += 1 }
                }
            }
            // A single sample would give each pixel all or nothing.
            XCTAssertGreaterThan(covered, 500, "\(format)")
            XCTAssertGreaterThan(partial, 20, "\(format): edge pixels partly covered")
        }
    }

    func testFourRendersFromFourPointsOfViewIntoOneCommandBuffer() {
        let (scene, camera, renderer) = scene()
        add(quad(size: 0.25), constant(1, 0, 0), to: scene)
        // Pass cameras, children of the design camera, each moved along x.
        let offsets: [Float] = [-0.5, -0.25, 0, 0.25]
        let cameras = offsets.map { offset -> SCNNode in
            let node = SCNNode()
            node.camera = SCNCamera()
            node.camera!.usesOrthographicProjection = true
            node.camera!.zNear = 1
            node.camera!.zFar = 100
            node.simdPosition = SIMD3(offset, 0, 0)
            camera.addChildNode(node)
            return node
        }
        // One multisampled depth texture for every pass, as LAD has.
        let depth = texture(.depth32Float, 64, 64, samples: 4)
        let targets = offsets.map { _ in RenderTarget(color: texture(.bgra8Unorm_srgb, 64, 64, samples: 4),
                                                       resolve: texture(.bgra8Unorm_srgb, 64, 64), depth: depth) }
        let commandBuffer = queue.makeCommandBuffer()!
        for (node, target) in zip(cameras, targets) {
            renderer.pointOfView = node
            renderer.render(withViewport: CGRect(x: 0, y: 0, width: 64, height: 64), commandBuffer: commandBuffer,
                            passDescriptor: pass(target))
        }
        XCTAssertEqual(commandBuffer.status, .notEnqueued, "the renderer does not commit")
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        XCTAssertEqual(commandBuffer.status, .completed)
        for (offset, target) in zip(offsets, targets) {
            // A camera moved right by d sees the quad 32·d pixels to the left.
            let centre = Int(32 - 32 * offset)
            let image = bytes(target.readable)
            XCTAssertEqual(rgba(image, centre, 32, width: 64), [255, 0, 0, 255], "camera at \(offset)")
            XCTAssertEqual(rgba(image, centre + 8, 32, width: 64), [0, 0, 0, 0], "camera at \(offset)")
            XCTAssertEqual(rgba(image, centre - 9, 32, width: 64), [0, 0, 0, 0], "camera at \(offset)")
        }
    }

    func testASnapshotDrawsOverTheScenesBackground() {
        let (scene, _, renderer) = scene()
        // sRGB (0.2, 0.6, 0.8) round-trips to bytes 51, 153 and 204.
        scene.background.contents = NSColor(srgbRed: 0.2, green: 0.6, blue: 0.8, alpha: 1)
        add(quad(size: 0.5), constant(1, 0, 0), to: scene)
        let image = renderer.snapshot(atTime: 3, with: CGSize(width: 64, height: 48), antialiasingMode: .multisampling4X)
        XCTAssertEqual(image.size, NSSize(width: 64, height: 48))
        XCTAssertEqual(renderer.sceneTime, 3)
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let data = cgImage.dataProvider?.data.map({ Data(referencing: $0) }) else {
            return XCTFail("no pixels")
        }
        XCTAssertEqual(cgImage.width, 64)
        XCTAssertEqual(cgImage.height, 48)
        func pixel(_ x: Int, _ y: Int) -> [UInt8] { Array(data[(y * 64 + x) * 4..<(y * 64 + x) * 4 + 4]) }
        // RGBA, premultiplied, rows from the top: the quad's middle, then the background.
        XCTAssertEqual(pixel(32, 24), [255, 0, 0, 255])
        XCTAssertEqual(pixel(2, 2), [51, 153, 204, 255])
    }

    func testAPassWithoutDepthAndAViewportAwayFromTheOrigin() {
        let (scene, _, renderer) = scene()
        add(quad(size: 0.5), constant(1, 0, 0), to: scene)
        let target = target(depth: false)
        // The viewport is the top-right quarter of the target: origin at the
        // bottom left, as projectPoint's coordinates are.
        let commandBuffer = queue.makeCommandBuffer()!
        renderer.render(withViewport: CGRect(x: 32, y: 32, width: 32, height: 32), commandBuffer: commandBuffer,
                        passDescriptor: pass(target))
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        let image = bytes(target.readable)
        // The quad's centre is the viewport's centre: pixel (48, 16) from the top left.
        XCTAssertEqual(rgba(image, 48, 16, width: 64), [255, 0, 0, 255])
        XCTAssertEqual(rgba(image, 16, 48, width: 64), [0, 0, 0, 0])
        XCTAssertEqual(renderer.currentViewport, CGRect(x: 32, y: 32, width: 32, height: 32))
        // projectPoint answers for the frame: the origin is the viewport's centre.
        let projected = renderer.projectPoint(SCNVector3(0, 0, 0))
        XCTAssertEqual(Double(projected.x), 48, accuracy: 1e-9)
        XCTAssertEqual(Double(projected.y), 48, accuracy: 1e-9)
    }
}
