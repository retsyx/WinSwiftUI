import XCTest
import WSUSceneKit

/// Looking at a point, moving in place, converting between nodes, bounding
/// boxes, and the built-in shapes.
final class NodeGeometryHelperTests: XCTestCase {
    private func assertEqual(_ a: SIMD3<Float>, _ b: SIMD3<Float>, accuracy: Float = 1e-5,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, "x", file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, "y", file: file, line: line)
        XCTAssertEqual(a.z, b.z, accuracy: accuracy, "z", file: file, line: line)
    }

    // MARK: look(at:)

    func testLookAtPointsTheFrontAtTheTargetAndKeepsYUp() {
        let camera = SCNNode()
        camera.position = SCNVector3(2, 2, 3)
        camera.look(at: SCNVector3(0, 0, 0))
        assertEqual(camera.simdWorldFront, simd_normalize(SIMD3<Float>(-2, -2, -3)))
        // No roll: the right-hand direction stays level.
        XCTAssertEqual(camera.simdWorldRight.y, 0, accuracy: 1e-5)
        XCTAssertGreaterThan(camera.simdWorldUp.y, 0)
        assertEqual(camera.simdPosition, SIMD3(2, 2, 3))
    }

    func testLookAtWorksInsideATransformedParentAndKeepsScale() {
        let parent = SCNNode()
        parent.simdPosition = SIMD3(5, 0, 0)
        parent.simdOrientation = simd_quatf(angle: .pi / 3, axis: simd_normalize(SIMD3<Float>(1, 1, 0)))
        let node = SCNNode()
        node.simdPosition = SIMD3(0, 1, 0)
        node.simdScale = SIMD3(2, 3, 4)
        parent.addChildNode(node)
        let target = SIMD3<Float>(-1, 4, 2)
        node.simdLook(at: target)
        assertEqual(node.simdWorldFront, simd_normalize(target - node.simdWorldPosition))
        assertEqual(node.simdScale, SIMD3(2, 3, 4), accuracy: 1e-4)
    }

    func testLookAtWithAnotherFrontAndUp() {
        let node = SCNNode()
        node.simdLook(at: SIMD3(0, 0, -10), up: SIMD3(1, 0, 0), localFront: SIMD3(1, 0, 0))
        // The node's X axis now points at the target.
        assertEqual(node.simdWorldRight, SIMD3(0, 0, -1))
    }

    func testLookStraightUpAndAtItselfStayFinite() {
        let node = SCNNode()
        node.simdLook(at: SIMD3(0, 7, 0))
        assertEqual(node.simdWorldFront, SIMD3(0, 1, 0))
        let before = node.simdTransform
        node.simdLook(at: node.simdWorldPosition)
        XCTAssertEqual(node.simdTransform, before)
    }

    // MARK: localTranslate(by:)

    func testLocalTranslateMovesAlongTheNodesOwnAxes() {
        let node = SCNNode()
        node.simdPosition = SIMD3(1, 1, 1)
        // A quarter turn about Y takes the node's X axis to the parent's -Z.
        node.simdOrientation = simd_quatf(angle: .pi / 2, axis: SIMD3(0, 1, 0))
        node.localTranslate(by: SCNVector3(3, -4, 0))
        assertEqual(node.simdPosition, SIMD3(1, -3, -2))
    }

    // MARK: Conversion

    func testConvertPositionAndVectorBetweenNodes() {
        let root = SCNNode()
        let a = SCNNode(), b = SCNNode()
        root.addChildNode(a)
        root.addChildNode(b)
        a.simdPosition = SIMD3(10, 0, 0)
        b.simdPosition = SIMD3(0, 5, 0)
        b.simdOrientation = simd_quatf(angle: .pi / 2, axis: SIMD3(0, 0, 1))

        assertEqual(a.simdConvertPosition(SIMD3(1, 2, 3), to: nil), SIMD3(11, 2, 3))
        assertEqual(a.simdConvertPosition(SIMD3(11, 2, 3), from: nil), SIMD3(1, 2, 3))
        // A vector ignores translation.
        assertEqual(a.simdConvertVector(SIMD3(1, 2, 3), to: nil), SIMD3(1, 2, 3))
        // b's X axis is the scene's Y axis.
        assertEqual(b.simdConvertVector(SIMD3(1, 0, 0), to: nil), SIMD3(0, 1, 0))
        assertEqual(b.simdConvertVector(SIMD3(0, 1, 0), from: nil), SIMD3(1, 0, 0))
        // From a to b and back.
        let inB = a.simdConvertPosition(SIMD3(0, 0, 0), to: b)
        assertEqual(inB, SIMD3(-5, -10, 0))
        assertEqual(a.simdConvertPosition(inB, from: b), SIMD3(0, 0, 0))
        let converted = a.convertPosition(SCNVector3(1, 2, 3), to: nil)
        XCTAssertEqual(converted.x, 11, accuracy: 1e-5)
    }

    func testPresentationHasTheNodesValues() {
        let node = SCNNode()
        node.simdPosition = SIMD3(1, 2, 3)
        XCTAssertEqual(node.presentation.simdWorldTransform, node.simdWorldTransform)
    }

    // MARK: Bounding boxes

    func testGeometryBoundingBoxComesFromItsVertices() {
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: [
            SCNVector3(-1, 0, 2), SCNVector3(3, -2, 0), SCNVector3(0, 5, -4),
        ])], elements: nil)
        let box = geometry.boundingBox
        assertEqual(SIMD3<Float>(box.min), SIMD3(-1, -2, -4))
        assertEqual(SIMD3<Float>(box.max), SIMD3(3, 5, 2))

        geometry.boundingBox = (SCNVector3(-9, -9, -9), SCNVector3(9, 9, 9))
        XCTAssertEqual(geometry.boundingBox.max.x, 9)
        XCTAssertEqual((geometry.copy() as? SCNGeometry)?.boundingBox.min.y, -9)
    }

    func testGeometryWithoutVerticesHasAZeroBox() {
        let box = SCNGeometry().boundingBox
        XCTAssertTrue(SCNVector3EqualToVector3(box.min, SCNVector3Zero))
        XCTAssertTrue(SCNVector3EqualToVector3(box.max, SCNVector3Zero))
        let nodeBox = SCNNode().boundingBox
        XCTAssertTrue(SCNVector3EqualToVector3(nodeBox.min, SCNVector3Zero))
    }

    func testVerticesStoredAsDoubleWithAStrideAreMeasured() {
        var values: [Double] = []
        for vertex in [SIMD3<Double>(1, 2, 3), SIMD3<Double>(-1, -2, -3)] {
            values += [99, vertex.x, vertex.y, vertex.z]   // one unrelated value before each vertex
        }
        let source = SCNGeometrySource(
            data: values.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .vertex, vectorCount: 2,
            usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 8, dataOffset: 8, dataStride: 32)
        let box = SCNGeometry(sources: [source], elements: nil).boundingBox
        assertEqual(SIMD3<Float>(box.min), SIMD3(-1, -2, -3))
        assertEqual(SIMD3<Float>(box.max), SIMD3(1, 2, 3))
    }

    func testNodeBoundingBoxCoversItsGeometryAndItsChildren() {
        let parent = SCNNode(geometry: SCNBox(width: 2, height: 2, length: 2, chamferRadius: 0))
        let child = SCNNode(geometry: SCNSphere(radius: 1))
        child.simdPosition = SIMD3(5, 0, 0)
        parent.addChildNode(child)
        // A grandchild turned a quarter of the way round Z: its box is wider
        // than its geometry's.
        let grandchild = SCNNode(geometry: SCNPlane(width: 2, height: 2))
        grandchild.simdOrientation = simd_quatf(angle: .pi / 4, axis: SIMD3(0, 0, 1))
        grandchild.simdPosition = SIMD3(0, 10, 0)
        child.addChildNode(grandchild)

        let box = parent.boundingBox
        assertEqual(SIMD3<Float>(box.min), SIMD3(-1, -1, -1), accuracy: 1e-4)
        assertEqual(SIMD3<Float>(box.max), SIMD3(5 + Float(2).squareRoot(), 10 + Float(2).squareRoot(), 1), accuracy: 1e-4)

        child.boundingBox = (SCNVector3(0, 0, 0), SCNVector3(1, 1, 1))
        assertEqual(SIMD3<Float>(parent.boundingBox.max), SIMD3(6, 1, 1), accuracy: 1e-4)
    }

    // MARK: Built-in shapes

    func testShapesKeepTheirMeasurementsAndKnowTheirBounds() {
        let plane = SCNPlane(width: 90, height: 70)
        XCTAssertEqual(plane.width, 90)
        XCTAssertEqual(plane.heightSegmentCount, 1)
        XCTAssertEqual(plane.boundingBox.min.x, -45)
        XCTAssertEqual(plane.boundingBox.max.y, 35)
        XCTAssertEqual(plane.boundingBox.max.z, 0)

        let box = SCNBox(width: 1, height: 2, length: 3, chamferRadius: 0.1)
        XCTAssertEqual(box.chamferRadius, 0.1)
        XCTAssertEqual(box.boundingBox.max.z, 1.5)
        XCTAssertEqual(box.materials.count, 1)

        let sphere = SCNSphere(radius: 0.6)
        XCTAssertEqual(sphere.segmentCount, 48)
        XCTAssertFalse(sphere.isGeodesic)
        XCTAssertEqual(sphere.boundingBox.min.y, -0.6, accuracy: 1e-6)
    }

    func testShapesCopyAsTheirOwnType() throws {
        let box = SCNBox(width: 1, height: 2, length: 3, chamferRadius: 0.25)
        box.name = "crate"
        box.widthSegmentCount = 4
        let copy = try XCTUnwrap(box.copy() as? SCNBox)
        XCTAssertFalse(copy === box)
        XCTAssertEqual(copy.length, 3)
        XCTAssertEqual(copy.chamferRadius, 0.25)
        XCTAssertEqual(copy.widthSegmentCount, 4)
        XCTAssertEqual(copy.name, "crate")
        XCTAssertNotNil(SCNPlane(width: 1, height: 1).copy() as? SCNPlane)
        XCTAssertNotNil(SCNSphere(radius: 1).copy() as? SCNSphere)
        // A node that carries a shape can be cloned.
        XCTAssertTrue(SCNNode(geometry: box).clone().geometry === box)
    }
}
