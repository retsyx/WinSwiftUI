import XCTest
@testable import WSUSceneKit

/// The calls a node renderer delegate gets, in the order they come.
final class DelegateLog {
    var calls: [(name: String, arguments: [String: Any], encoder: Bool, format: MTLPixelFormat)] = []
}

final class RecordingDelegate: NSObject, SCNNodeRendererDelegate {
    let name: String
    let log: DelegateLog

    init(_ name: String, log: DelegateLog) {
        self.name = name
        self.log = log
    }

    func renderNode(_ node: SCNNode, renderer: SCNRenderer, arguments: [String: Any]) {
        log.calls.append((name, arguments, renderer.currentRenderCommandEncoder != nil, renderer.colorPixelFormat))
    }
}

/// `SCNNodeRendererDelegate`: called in place of drawing, in the order, with
/// the frame's own matrices.
final class RenderDelegateTests: RenderTestCase {
    private func matrix(_ arguments: [String: Any], _ key: String, file: StaticString = #filePath,
                        line: UInt = #line) -> simd_double4x4 {
        guard let value = arguments[key] as? NSValue else {
            XCTFail("no \(key)", file: file, line: line)
            return matrix_identity_double4x4
        }
        return simd_double4x4(value.scnMatrix4Value)
    }

    func testADelegateNodeWithoutGeometryIsCalledOncePerRenderInOrder() {
        let (scene, _, renderer) = scene()
        let log = DelegateLog()
        let late = RecordingDelegate("late", log: log), early = RecordingDelegate("early", log: log)
        let lateNode = SCNNode(), earlyNode = SCNNode()
        lateNode.renderingOrder = 5
        lateNode.rendererDelegate = late
        earlyNode.renderingOrder = -5
        earlyNode.rendererDelegate = early
        scene.rootNode.addChildNode(lateNode)
        add(quad(size: 0.5), constant(1, 0, 0), to: scene)
        scene.rootNode.addChildNode(earlyNode)
        let target = target()
        render(renderer, into: target)
        render(renderer, into: target)
        XCTAssertEqual(log.calls.map(\.name), ["early", "late", "early", "late"])
        XCTAssertTrue(log.calls.allSatisfy(\.encoder), "the encoder is set inside the call")
        XCTAssertTrue(log.calls.allSatisfy { $0.format == .bgra8Unorm_srgb })
        XCTAssertNil(renderer.currentRenderCommandEncoder, "and not outside a frame")
        // The geometry still draws, and a geometry node with a delegate does not.
        XCTAssertEqual(rgba(bytes(target.readable), 32, 32, width: 64), [255, 0, 0, 255])
        let delegated = add(quad(size: 0.5, x: 0.6), constant(0, 1, 0), to: scene)
        let replacement = RecordingDelegate("replacement", log: log)
        delegated.rendererDelegate = replacement
        render(renderer, into: target)
        XCTAssertEqual(rgba(bytes(target.readable), 51, 32, width: 64), [0, 0, 0, 0])
        XCTAssertEqual(log.calls.map(\.name).suffix(3), ["early", "replacement", "late"])
        // A hidden delegate node, or one the camera's category leaves out, is not called.
        earlyNode.isHidden = true
        lateNode.categoryBitMask = 0
        log.calls.removeAll()
        render(renderer, into: target)
        XCTAssertEqual(log.calls.map(\.name), ["replacement"])
    }

    func testTheMatricesAreTheFrameViewpointsAndAProjectedPointLandsOnItsPixel() {
        let (scene, camera, renderer) = scene(orthographicScale: nil, fieldOfView: 50, distance: 3.5)
        camera.simdPosition = SIMD3(1.2, 0.8, 3.5)
        camera.simdLook(at: SIMD3(0, 0, 0))
        camera.camera!.automaticallyAdjustsZRange = true
        // A small box at P; its centre is where the delegate's matrices put P.
        let point = SIMD3<Float>(0.3, -0.2, 0.1)
        let box = SCNBox(width: 0.4, height: 0.4, length: 0.4, chamferRadius: 0)
        let boxNode = add(box, constant(1, 0, 0), to: scene)
        boxNode.simdPosition = point
        let log = DelegateLog()
        let probe = RecordingDelegate("probe", log: log)
        let probeNode = SCNNode()
        probeNode.simdPosition = SIMD3(0.2, 0.1, 0)
        probeNode.simdOrientation = simd_quatf(angle: 0.3, axis: SIMD3(0, 0, 1))
        probeNode.rendererDelegate = probe
        probeNode.renderingOrder = 1_000_000
        scene.rootNode.addChildNode(probeNode)
        let width = 64, height = 48
        let target = target(.bgra8Unorm_srgb, width, height)
        render(renderer, into: target)
        XCTAssertEqual(log.calls.count, 1)
        guard let arguments = log.calls.first?.arguments else { return }

        // Exactly the frame's matrices, from the same point of view.
        let viewpoint = SceneViewpoint(pointOfView: camera, scene: scene, viewport: CGRect(x: 0, y: 0, width: width, height: height),
                                       fitsDepthToScene: true)
        let view = matrix(arguments, SCNViewTransform), projection = matrix(arguments, SCNProjectionTransform)
        let model = matrix(arguments, SCNModelTransform)
        XCTAssertEqual(view, viewpoint.viewTransform)
        XCTAssertEqual(projection, viewpoint.clipSpaceProjection(usesReverseZ: true))
        XCTAssertEqual(model, SceneProjection.double(probeNode.simdWorldTransform))
        XCTAssertEqual(matrix(arguments, SCNModelViewTransform), view * model)
        XCTAssertEqual(matrix(arguments, SCNModelViewProjectionTransform), projection * (view * model))
        XCTAssertEqual(matrix(arguments, SCNNormalTransform), (view * model).inverse.transpose)
        // Metal's clip space: depth from 1 at the near plane to 0 at the far.
        let near = projection * SIMD4(0, 0, -viewpoint.zNear, 1), far = projection * SIMD4(0, 0, -viewpoint.zFar, 1)
        XCTAssertEqual(near.z / near.w, 1, accuracy: 1e-12)
        XCTAssertEqual(far.z / far.w, 0, accuracy: 1e-12)

        // P through projection Ã— view lands where the renderer drew the box.
        let clip = projection * view * SIMD4(SIMD3<Double>(point), 1)
        let expected = SIMD2((clip.x / clip.w + 1) / 2 * Double(width), (1 - clip.y / clip.w) / 2 * Double(height))
        let image = bytes(target.readable)
        var sum = SIMD2<Double>.zero, count = 0.0
        for y in 0..<height {
            for x in 0..<width where rgba(image, x, y, width: width)[3] != 0 {
                sum += SIMD2(Double(x) + 0.5, Double(y) + 0.5)
                count += 1
            }
        }
        XCTAssertGreaterThan(count, 4)
        let centroid = sum / max(count, 1)
        XCTAssertLessThan(simd_distance(centroid, expected), 0.5, "drawn around \(centroid), projected to \(expected)")
        XCTAssertEqual(rgba(image, Int(expected.x), Int(expected.y), width: width), [255, 0, 0, 255])
    }
}
