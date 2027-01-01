import XCTest
@testable import WSUSceneKit

/// What renderers see while a transaction is open: the scene as it was
/// before, and all of the changes at once when it is committed.
final class SceneTransactionRenderTests: RenderTestCase {
    private func image(_ renderer: SCNRenderer) -> [UInt8] {
        let target = target()
        render(renderer, into: target)
        return bytes(target.readable)
    }

    func testAFrameShowsWhatATransactionChangesWhenItIsCommitted() {
        let (scene, camera, renderer) = scene()
        let shape = quad(size: 0.5), node = add(shape, constant(1, 0, 0), to: scene)
        let plane = SCNPlane(width: 0.3, height: 0.3), planeNode = add(plane, constant(0, 1, 0), to: scene)
        planeNode.simdPosition = SIMD3(0.6, 0.6, 0)
        let lamp = SCNNode()
        lamp.light = SCNLight()
        lamp.light!.type = .ambient
        scene.rootNode.addChildNode(lamp)
        let lit = SCNMaterial()
        lit.lightingModel = .lambert
        lit.locksAmbientWithDiffuse = true
        add(quad(size: 0.3, x: -0.6, y: -0.6), lit, to: scene)
        let other = quad(size: 0.3, x: -0.6, y: 0.6), extra = SCNNode(geometry: quad(size: 0.2, x: 0.6, y: -0.6))

        let changes: [(String, () -> Void)] = [
            ("a node's transform", { node.simdPosition = SIMD3(0.2, 0, 0) }),
            ("a node's opacity", { node.opacity = 0.5 }),
            ("a node's material", { shape.materials = [self.constant(0, 0, 1)] }),
            ("a material's colour", { shape.firstMaterial!.diffuse.contents = NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1) }),
            ("a material's blend mode", { shape.firstMaterial!.colorBufferWriteMask = .red }),
            ("a plane's width", { plane.width = 0.1 }),
            ("a light's intensity", { lamp.light!.intensity = 300 }),
            ("a node's geometry", { node.geometry = other }),
            ("a new child", { scene.rootNode.addChildNode(extra) }),
            ("a child moved below another", { planeNode.addChildNode(extra) }),
            ("a child taken out", { extra.removeFromParentNode() }),
            ("the camera's scale", { camera.camera!.orthographicScale = 1.5 }),
            ("the camera's transform", { camera.simdPosition.x = 0.1 }),
            ("the camera's categories", { camera.camera!.categoryBitMask = 2 }),
            ("a node's category", { planeNode.categoryBitMask = 2 }),
            ("a hidden node", { planeNode.isHidden = true }),
        ]
        for (name, change) in changes {
            let before = image(renderer)
            SCNTransaction.begin()
            SCNTransaction.begin()
            change()
            XCTAssertEqual(image(renderer), before, "\(name): shown before the commit")
            SCNTransaction.commit()
            XCTAssertEqual(image(renderer), before, "\(name): shown by the commit of an inner transaction")
            SCNTransaction.commit()
            XCTAssertNotEqual(image(renderer), before, "\(name): not shown after the commit")
        }
        XCTAssertEqual(planeNode.childNodes.count, 0)
        // Outside a transaction a change takes effect at once.
        let before = image(renderer)
        planeNode.isHidden = false
        XCTAssertNotEqual(image(renderer), before)
    }

    func testTheAppReadsItsOwnChangesAtOnceAndQueriesFollowTheCommit() {
        let (scene, _, renderer) = scene()
        let node = add(quad(size: 0.5), constant(1, 0, 0), to: scene)
        _ = image(renderer)
        let centre = CGPoint(x: 32, y: 32)
        XCTAssertEqual(renderer.hitTest(centre).count, 1)
        SCNTransaction.begin()
        node.simdPosition = SIMD3(5, 0, 0)
        XCTAssertEqual(node.simdPosition.x, 5)
        XCTAssertEqual(node.worldPosition.x, 5)
        XCTAssertEqual(renderer.hitTest(centre).count, 1, "a hit test sees what a frame shows")
        XCTAssertTrue(renderer.isNode(node, insideFrustumOf: renderer.pointOfView!))
        SCNTransaction.commit()
        XCTAssertEqual(renderer.hitTest(centre).count, 0)
        XCTAssertFalse(renderer.isNode(node, insideFrustumOf: renderer.pointOfView!))
    }

    /// A transaction on a thread that draws, as one that places the camera,
    /// does not show what another thread is in the middle of changing.
    func testACommitShowsOnlyItsOwnThreadsChanges() {
        let (scene, camera, renderer) = scene()
        let node = add(quad(size: 0.5), constant(1, 0, 0), to: scene)
        let before = image(renderer)
        SCNTransaction.begin()
        node.simdPosition = SIMD3(0.5, 0, 0)
        let seen = Seen()
        let drawn = expectation(description: "drawn")
        Thread {
            SCNTransaction.begin()
            camera.simdPosition = SIMD3(0, 0, 10)
            SCNTransaction.commit()
            seen.image = self.image(renderer)
            drawn.fulfill()
        }.start()
        wait(for: [drawn], timeout: 30)
        XCTAssertEqual(seen.image, before)
        SCNTransaction.commit()
        XCTAssertNotEqual(image(renderer), before)
    }

    /// Two nodes moved together in transactions, while another thread draws
    /// with no lock of the app's: never one without the other.
    func testFramesOnAnotherThreadSeeWholeTransactions() {
        let (scene, _, renderer) = scene()
        let nodes = [-0.5, 0.5].map { x -> SCNNode in
            let node = add(quad(size: 0.25), constant(1, 1, 1), to: scene)
            node.simdPosition = SIMD3(Float(x), -0.5, 0)
            return node
        }
        let stop = ManagedAtomicFlag(), finished = expectation(description: "drawn")
        let seen = Seen()
        Thread {
            while !stop.isSet {
                let image = self.image(renderer)
                let rows = [16, 48].map { column in (0..<64).first { self.rgba(image, column, $0, width: 64)[3] != 0 } }
                if rows[0] != rows[1] { seen.torn += 1 }
                if let row = rows[0] { seen.heights.insert(row) }
            }
            finished.fulfill()
        }.start()
        let deadline = Date(timeIntervalSinceNow: 2)
        var step = 0
        while Date() < deadline {
            step += 1
            SCNTransaction.begin()
            for node in nodes {
                node.simdPosition.y = Float(step % 40) / 40 - 0.5
                Thread.sleep(forTimeInterval: 0.0005)
            }
            SCNTransaction.commit()
        }
        stop.set()
        wait(for: [finished], timeout: 30)
        XCTAssertEqual(seen.torn, 0)
        XCTAssertGreaterThan(seen.heights.count, 3, "the quads moved while frames were drawn")
    }

    /// What the drawing thread saw, read after it is done.
    private final class Seen: @unchecked Sendable {
        var image: [UInt8] = [], torn = 0, heights = Set<Int>()
    }
}
