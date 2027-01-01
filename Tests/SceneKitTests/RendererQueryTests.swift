import XCTest
@testable import WSUSceneKit

/// projectPoint, unprojectPoint and the frustum queries of a renderer, with
/// the numbers worked out by hand.
///
/// The camera of these tests sits at (0, 0, 10) looking down -Z with
/// Apple's defaults: 60 degrees vertically, planes at 1 and 100. The
/// viewport is 200 × 100, so the view is twice as wide as high: ten units
/// ahead it reaches tan(30°)·10 = 5.7735027 up and 11.5470054 to the side.
final class RendererQueryTests: XCTestCase {
    private func makeRenderer(viewport: CGRect = CGRect(x: 0, y: 0, width: 200, height: 100))
        -> (renderer: SCNRenderer, scene: SCNScene, camera: SCNNode) {
        let scene = SCNScene()
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.simdPosition = SIMD3(0, 0, 10)
        scene.rootNode.addChildNode(camera)
        let renderer = SCNRenderer(device: nil, options: nil)
        renderer.scene = scene
        renderer.pointOfView = camera
        renderer._setCurrentViewport(viewport)
        return (renderer, scene, camera)
    }

    private func assertEqual(_ a: SCNVector3, _ b: SIMD3<Double>, accuracy: Double = 1e-6,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThanOrEqual(simd_distance(SIMD3<Double>(a), b), accuracy, "\(SIMD3<Double>(a)) is not \(b)",
                                 file: file, line: line)
    }

    func testProjectPointLandsWhereTheFormulaSays() {
        let (renderer, _, _) = makeRenderer()
        // The origin is ten units ahead, on the axis: the middle of the
        // viewport. Its depth is (1/n - 1/d) / (1/n - 1/f) = 0.9 / 0.99 = 10/11.
        assertEqual(renderer.projectPoint(SCNVector3(0, 0, 0)), SIMD3(100, 50, 10.0 / 11))
        // The edges of the view ten units ahead: the right and top edges of
        // the viewport, whose origin is at the bottom left.
        assertEqual(renderer.projectPoint(SCNVector3(11.5470054, 0, 0)), SIMD3(200, 50, 10.0 / 11), accuracy: 1e-5)
        assertEqual(renderer.projectPoint(SCNVector3(0, 5.7735027, 0)), SIMD3(100, 100, 10.0 / 11), accuracy: 1e-5)
        assertEqual(renderer.projectPoint(SCNVector3(0, -5.7735027, 0)), SIMD3(100, 0, 10.0 / 11), accuracy: 1e-5)
        // The near and far planes are at depth 0 and 1.
        XCTAssertEqual(Double(renderer.projectPoint(SCNVector3(0, 0, 9)).z), 0, accuracy: 1e-12)
        XCTAssertEqual(Double(renderer.projectPoint(SCNVector3(0, 0, -90)).z), 1, accuracy: 1e-12)
        // reverse depth does not change it.
        renderer.usesReverseZ = !renderer.usesReverseZ
        XCTAssertEqual(Double(renderer.projectPoint(SCNVector3(0, 0, -90)).z), 1, accuracy: 1e-12)

        // A viewport away from the origin moves the result by its origin.
        renderer._setCurrentViewport(CGRect(x: 10, y: 20, width: 200, height: 100))
        assertEqual(renderer.projectPoint(SCNVector3(0, 0, 0)), SIMD3(110, 70, 10.0 / 11))
        XCTAssertEqual(renderer.currentViewport, CGRect(x: 10, y: 20, width: 200, height: 100))
    }

    func testUnprojectPointIsTheInverse() {
        let (renderer, _, camera) = makeRenderer()
        // The middle of the viewport at depth 0 and 1: on the axis, at the
        // near plane (z = 10 - 1) and the far plane (z = 10 - 100).
        assertEqual(renderer.unprojectPoint(SCNVector3(100, 50, 0)), SIMD3(0, 0, 9), accuracy: 1e-9)
        assertEqual(renderer.unprojectPoint(SCNVector3(100, 50, 1)), SIMD3(0, 0, -90), accuracy: 1e-7)
        // Round trips, also from a turned camera.
        camera.simdOrientation = simd_quatf(angle: 0.4, axis: simd_normalize(SIMD3<Float>(1, 2, 0.5)))
        camera.simdPosition = SIMD3(1, -2, 12)
        for point in [SIMD3<Double>(0.3, -0.2, 0.1), SIMD3(2, 1, -5), SIMD3(-3, 4, -30)] {
            let projected = renderer.projectPoint(SCNVector3(point))
            assertEqual(renderer.unprojectPoint(projected), point, accuracy: 1e-5)
        }
        for screen in [SIMD3<Double>(10, 90, 0.25), SIMD3(150, 20, 0.9)] {
            let unprojected = renderer.unprojectPoint(SCNVector3(screen))
            assertEqual(renderer.projectPoint(unprojected), screen, accuracy: 1e-6)
        }
    }

    func testOrthographicProjectPoint() {
        let (renderer, _, camera) = makeRenderer()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 5
        // Half the height is 5 units and half the width 10, at any depth.
        // Depth is linear: (d - n) / (f - n) = 9 / 99 for d = 10.
        assertEqual(renderer.projectPoint(SCNVector3(10, -5, 0)), SIMD3(200, 0, 9.0 / 99), accuracy: 1e-9)
        assertEqual(renderer.projectPoint(SCNVector3(5, 2.5, -40)), SIMD3(150, 75, 49.0 / 99), accuracy: 1e-9)
        assertEqual(renderer.unprojectPoint(SCNVector3(150, 75, 49.0 / 99)), SIMD3(5, 2.5, -40), accuracy: 1e-9)
    }

    func testTheFirstCameraInTheSceneIsTheDefaultPointOfView() {
        let (renderer, _, _) = makeRenderer()
        let expected = renderer.projectPoint(SCNVector3(1, 2, 3))
        renderer.pointOfView = nil
        assertEqual(renderer.projectPoint(SCNVector3(1, 2, 3)), SIMD3<Double>(expected))
    }

    func testAutomaticDepthRangeFitsTheSceneButNotTheFrustumQueries() {
        let (renderer, scene, camera) = makeRenderer()
        camera.camera?.automaticallyAdjustsZRange = true
        // A box from -1 to 1 each way, its middle at depth 10. Its corners
        // are √3 from there, and the planes that and 2% more.
        scene.rootNode.addChildNode(SCNNode(geometry: SCNBox(width: 2, height: 2, length: 2, chamferRadius: 0)))
        let viewpoint = renderer._viewpoint(of: camera, fitsDepthToScene: true)
        let n = 10 - 3.0.squareRoot() * 1.02, f = 10 + 3.0.squareRoot() * 1.02
        XCTAssertEqual(viewpoint.zNear, n, accuracy: 1e-9)
        XCTAssertEqual(viewpoint.zFar, f, accuracy: 1e-9)
        // The camera's own planes are unchanged.
        XCTAssertEqual(camera.camera?.zNear, 1)
        XCTAssertEqual(camera.camera?.zFar, 100)
        // The box's front face, at depth 9: (1/n - 1/d) / (1/n - 1/f).
        XCTAssertEqual(Double(renderer.projectPoint(SCNVector3(0, 0, 1)).z), (1 / n - 1 / 9) / (1 / n - 1 / f), accuracy: 1e-9)
        // A node fifty units away is beyond the fitted far plane, but inside
        // the camera's own, which the frustum queries use.
        let distant = SCNNode(geometry: SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0))
        distant.simdPosition = SIMD3(0, 0, -40)
        XCTAssertGreaterThan(Double(renderer.projectPoint(distant.position).z), 1)
        XCTAssertTrue(renderer.isNode(distant, insideFrustumOf: camera))
        // Something hidden, or that the camera does not see, does not count.
        let hidden = SCNNode(geometry: SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0))
        hidden.simdPosition = SIMD3(0, 0, -200)
        hidden.isHidden = true
        scene.rootNode.addChildNode(hidden)
        let unseen = SCNNode(geometry: SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0))
        unseen.simdPosition = SIMD3(0, 0, -300)
        unseen.categoryBitMask = 4
        camera.camera?.categoryBitMask = 3
        scene.rootNode.addChildNode(unseen)
        XCTAssertEqual(renderer._viewpoint(of: camera, fitsDepthToScene: true).zFar, f, accuracy: 1e-9)
        // With the planes fitted, the renderer's own frame matrix agrees.
        let frame = renderer._viewpoint(of: camera, fitsDepthToScene: true).clipSpaceProjection(usesReverseZ: true)
        let front = frame * SIMD4(0, 0, -(n), 1)
        XCTAssertEqual(front.z / front.w, 1, accuracy: 1e-12)
    }

    func testFrustumQueriesForNodesInsideOutsideAndStraddling() {
        let (renderer, scene, camera) = makeRenderer()
        func box(at position: SIMD3<Float>, name: String) -> SCNNode {
            let node = SCNNode(geometry: SCNBox(width: 2, height: 2, length: 2, chamferRadius: 0))
            node.name = name
            node.simdPosition = position
            scene.rootNode.addChildNode(node)
            return node
        }
        let inside = box(at: SIMD3(0, 0, 0), name: "inside")
        // At depth 210, beyond the far plane at 100.
        let beyond = box(at: SIMD3(0, 0, -200), name: "beyond")
        // Behind the camera.
        let behind = box(at: SIMD3(0, 0, 20), name: "behind")
        // Ten units ahead the view reaches 11.547 to the side: a box from
        // x = 11 to 13 straddles the edge, one from 19 to 21 is outside.
        let straddling = box(at: SIMD3(12, 0, 0), name: "straddling")
        let outside = box(at: SIMD3(20, 0, 0), name: "outside")
        // Straddling the near plane, at depth 1.
        let nearPlane = box(at: SIMD3(0, 0, 9), name: "near plane")
        let hidden = box(at: SIMD3(0, 1, 0), name: "hidden")
        hidden.isHidden = true
        let unseen = box(at: SIMD3(0, -1, 0), name: "unseen")
        unseen.categoryBitMask = 2
        camera.camera?.categoryBitMask = 1

        XCTAssertTrue(renderer.isNode(inside, insideFrustumOf: camera))
        XCTAssertFalse(renderer.isNode(beyond, insideFrustumOf: camera))
        XCTAssertFalse(renderer.isNode(behind, insideFrustumOf: camera))
        XCTAssertTrue(renderer.isNode(straddling, insideFrustumOf: camera))
        XCTAssertFalse(renderer.isNode(outside, insideFrustumOf: camera))
        XCTAssertTrue(renderer.isNode(nearPlane, insideFrustumOf: camera))
        // isNode is a question of geometry: hidden and unseen nodes in view count.
        XCTAssertTrue(renderer.isNode(hidden, insideFrustumOf: camera))
        XCTAssertTrue(renderer.isNode(unseen, insideFrustumOf: camera))
        // A node without geometry is nowhere; one whose child is in view is in view.
        let group = SCNNode()
        XCTAssertFalse(renderer.isNode(group, insideFrustumOf: camera))
        let child = SCNNode(geometry: SCNSphere(radius: 1))
        child.simdPosition = SIMD3(0, 0, -5)
        group.addChildNode(child)
        group.simdPosition = SIMD3(30, 0, 0)
        XCTAssertFalse(renderer.isNode(group, insideFrustumOf: camera))
        group.simdPosition = SIMD3(0, 0, 0)
        XCTAssertTrue(renderer.isNode(group, insideFrustumOf: camera))

        XCTAssertEqual(renderer.nodesInsideFrustum(of: camera).map(\.name), ["inside", "straddling", "near plane"])

        // An orthographic camera sees as far to the side at any depth: with
        // scale 5 and this viewport, 10 units, so the straddling box is out.
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 5
        XCTAssertFalse(renderer.isNode(straddling, insideFrustumOf: camera))
        straddling.simdPosition = SIMD3(10.5, 0, -50)
        XCTAssertTrue(renderer.isNode(straddling, insideFrustumOf: camera))
    }
}
