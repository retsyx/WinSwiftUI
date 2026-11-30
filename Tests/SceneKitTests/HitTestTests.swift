import XCTest
@testable import WSUSceneKit

/// Hit tests of segments and of the renderer's rays, with the numbers worked
/// out by hand.
final class HitTestTests: XCTestCase {
    private func assertEqual(_ a: SIMD3<Float>, _ b: SIMD3<Float>, accuracy: Float = 1e-5,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThanOrEqual(simd_distance(a, b), accuracy, "\(a) is not \(b)", file: file, line: line)
    }

    private func vectors(_ points: [SIMD3<Float>]) -> [SCNVector3] { points.map { SCNVector3($0) } }

    /// A geometry of positions, optional normals and texture coordinates,
    /// and elements.
    private func geometry(_ positions: [SIMD3<Float>], normals: [SIMD3<Float>]? = nil, textures: [CGPoint]? = nil,
                          elements: [SCNGeometryElement]) -> SCNGeometry {
        var sources = [SCNGeometrySource(vertices: vectors(positions))]
        if let normals { sources.append(SCNGeometrySource(normals: vectors(normals))) }
        if let textures { sources.append(SCNGeometrySource(textureCoordinates: textures)) }
        return SCNGeometry(sources: sources, elements: elements)
    }

    private func segment(_ node: SCNNode, _ a: SIMD3<Float>, _ b: SIMD3<Float>,
                         _ options: [SCNHitTestOption: Any] = [:]) -> [SCNHitTestResult] {
        var native = [String: Any]()
        for (key, value) in options { native[key.rawValue] = value }
        return node.hitTestWithSegment(from: SCNVector3(a), to: SCNVector3(b), options: native)
    }

    // MARK: A known triangle

    /// The triangle A(0,0,0), B(1,0,0), C(0,1,0), wound counter-clockwise
    /// seen from +Z, with normals +Z and texture coordinates (0,0), (1,0),
    /// (0,1). It is the second triangle of the second element; the others
    /// lie far away. Its node is scaled by 2, turned a quarter about +Y
    /// (which takes +Z to +X and +X to -Z) and moved to (5, 0, 0): in the
    /// scene the triangle is A(5,0,0), B(5,0,-2), C(5,2,0), facing +X.
    private func triangleScene() -> (root: SCNNode, node: SCNNode) {
        let positions: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0),
                                         SIMD3(10, 10, 0), SIMD3(11, 10, 0), SIMD3(10, 11, 0)]
        let shape = geometry(positions, normals: Array(repeating: SIMD3(0, 0, 1), count: 6),
                             textures: [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1),
                                        .zero, .zero, .zero],
                             elements: [SCNGeometryElement(indices: [UInt16(3), 4, 5], primitiveType: .triangles),
                                        SCNGeometryElement(indices: [Int32(3), 4, 5, 0, 1, 2], primitiveType: .triangles)])
        let root = SCNNode()
        let node = SCNNode(geometry: shape)
        node.simdScale = SIMD3(repeating: 2)
        node.simdOrientation = simd_quatf(angle: .pi / 2, axis: SIMD3(0, 1, 0))
        node.simdPosition = SIMD3(5, 0, 0)
        root.addChildNode(node)
        return (root, node)
    }

    func testASegmentThroughAKnownTriangleUnderScaleAndRotation() throws {
        let (root, node) = triangleScene()
        // From (10, 0.5, -0.5) to (0, 0.5, -0.5): the plane x = 5 halfway.
        // Back in the node's coordinates: undo the move, (0, 0.5, -0.5); undo
        // the turn, which took (x, y, z) to (z, y, -x): (0.5, 0.5, 0); undo the
        // scale: (0.25, 0.25, 0). The weights of A, B, C there are 0.5, 0.25,
        // 0.25, so the texture coordinates are (0.25, 0.25).
        let hits = segment(root, SIMD3(10, 0.5, -0.5), SIMD3(0, 0.5, -0.5))
        XCTAssertEqual(hits.count, 1)
        let hit = try XCTUnwrap(hits.first)
        XCTAssertTrue(hit.node === node)
        XCTAssertEqual(hit.geometryIndex, 1)
        XCTAssertEqual(hit.faceIndex, 1)
        assertEqual(hit.simdLocalCoordinates, SIMD3(0.25, 0.25, 0))
        assertEqual(hit.simdWorldCoordinates, SIMD3(5, 0.5, -0.5))
        assertEqual(hit.simdLocalNormal, SIMD3(0, 0, 1))
        assertEqual(hit.simdWorldNormal, SIMD3(1, 0, 0))
        let texture = hit.textureCoordinates(withMappingChannel: 0)
        XCTAssertEqual(Double(texture.x), 0.25, accuracy: 1e-6)
        XCTAssertEqual(Double(texture.y), 0.25, accuracy: 1e-6)
        XCTAssertEqual(hit.textureCoordinates(withMappingChannel: 1), .zero)
        XCTAssertEqual(hit.simdModelTransform, node.simdWorldTransform)
        XCTAssertEqual(Double(hit.worldCoordinates.x), 5, accuracy: 1e-5)

        // The same segment in the node's own coordinates.
        let local = segment(node, SIMD3(0.25, 0.25, 5), SIMD3(0.25, 0.25, -5))
        XCTAssertEqual(local.count, 1)
        assertEqual(local[0].simdLocalCoordinates, SIMD3(0.25, 0.25, 0))
        // Just outside the triangle: u + v = 1.1.
        XCTAssertTrue(segment(node, SIMD3(0.6, 0.5, 5), SIMD3(0.6, 0.5, -5)).isEmpty)
    }

    func testBackFaceCullingFollowsTheOptionAndTheMaterial() {
        let (root, node) = triangleScene()
        let forward = (SIMD3<Float>(10, 0.5, -0.5), SIMD3<Float>(0, 0.5, -0.5))
        let backward = (forward.1, forward.0)
        // From behind the triangle is culled unless culling is off.
        XCTAssertTrue(segment(root, backward.0, backward.1).isEmpty)
        let fromBehind = segment(root, backward.0, backward.1, [.backFaceCulling: false])
        XCTAssertEqual(fromBehind.count, 1)
        assertEqual(fromBehind.first?.simdWorldCoordinates ?? .zero, SIMD3(5, 0.5, -0.5))
        // The normal is the surface's, not turned towards the segment.
        assertEqual(fromBehind.first?.simdWorldNormal ?? .zero, SIMD3(1, 0, 0))
        // A double-sided material is hit from both sides.
        let material = SCNMaterial()
        material.isDoubleSided = true
        node.geometry?.materials = [material]
        XCTAssertEqual(segment(root, backward.0, backward.1).count, 1)
        // A material that culls front faces is hit only from behind.
        material.isDoubleSided = false
        material.cullMode = .front
        XCTAssertEqual(segment(root, backward.0, backward.1).count, 1)
        XCTAssertTrue(segment(root, forward.0, forward.1).isEmpty)
        // A mirrored node shows its other side.
        material.cullMode = .back
        node.simdScale = SIMD3(-2, 2, 2)
        // Mirrored in x, the triangle is A(5,0,0), B(5,0,2), C(5,2,0) and now
        // winds counter-clockwise seen from -X.
        XCTAssertTrue(segment(root, SIMD3(10, 0.5, 0.5), SIMD3(0, 0.5, 0.5)).isEmpty)
        XCTAssertEqual(segment(root, SIMD3(0, 0.5, 0.5), SIMD3(10, 0.5, 0.5)).count, 1)
    }

    func testCategoryMaskAndHiddenNodes() {
        let (root, node) = triangleScene()
        let a = SIMD3<Float>(10, 0.5, -0.5), b = SIMD3<Float>(0, 0.5, -0.5)
        node.categoryBitMask = 2
        XCTAssertTrue(segment(root, a, b, [.categoryBitMask: 1]).isEmpty)
        XCTAssertEqual(segment(root, a, b, [.categoryBitMask: 6]).count, 1)
        XCTAssertEqual(segment(root, a, b, [.categoryBitMask: NSNumber(value: 2)]).count, 1)
        XCTAssertEqual(segment(root, a, b).count, 1, "All categories by default.")

        node.isHidden = true
        XCTAssertTrue(segment(root, a, b).isEmpty, "Hidden nodes are left out by default.")
        XCTAssertEqual(segment(root, a, b, [.ignoreHiddenNodes: false]).count, 1)
        node.isHidden = false
        // A node below a hidden node is hidden too, even when the search
        // starts at it.
        let group = SCNNode()
        root.addChildNode(group)
        group.addChildNode(node)
        group.isHidden = true
        XCTAssertTrue(segment(root, a, b).isEmpty)
        let local = node.simdConvertPosition(a, from: nil), localEnd = node.simdConvertPosition(b, from: nil)
        XCTAssertTrue(segment(node, local, localEnd).isEmpty)
        XCTAssertEqual(segment(node, local, localEnd, [.ignoreHiddenNodes: false]).count, 1)
    }

    // MARK: Several results

    /// Two 4 × 4 planes turned to face +X, at x = 3 (first in the tree) and
    /// x = 5. A segment from (10, 0.7, 0.3) to (0, 0.7, 0.3) meets x = 5 at
    /// t = 0.5 and x = 3 at t = 0.7. In each plane's coordinates the point is
    /// (-0.3, 0.7, 0): above the diagonal from the bottom left to the top
    /// right corner, so in the plane's second triangle, with texture
    /// coordinates ((x + 2) / 4, (2 - y) / 4) = (0.425, 0.325).
    private func twoPlanes() -> (root: SCNNode, far: SCNNode, near: SCNNode) {
        let root = SCNNode()
        func plane(at x: Float) -> SCNNode {
            let node = SCNNode(geometry: SCNPlane(width: 4, height: 4))
            node.simdOrientation = simd_quatf(angle: .pi / 2, axis: SIMD3(0, 1, 0))
            node.simdPosition = SIMD3(x, 0, 0)
            root.addChildNode(node)
            return node
        }
        let far = plane(at: 3)
        let near = plane(at: 5)
        return (root, far, near)
    }

    func testNearestFirstAndTheSearchModes() throws {
        let (root, far, near) = twoPlanes()
        let a = SIMD3<Float>(10, 0.7, 0.3), b = SIMD3<Float>(0, 0.7, 0.3)

        let closest = segment(root, a, b)
        XCTAssertEqual(closest.count, 1)
        XCTAssertTrue(closest.first?.node === near)
        let hit = try XCTUnwrap(closest.first)
        XCTAssertEqual(hit.faceIndex, 1)
        assertEqual(hit.simdLocalCoordinates, SIMD3(-0.3, 0.7, 0))
        XCTAssertEqual(Double(hit.textureCoordinates(withMappingChannel: 0).x), 0.425, accuracy: 1e-6)
        XCTAssertEqual(Double(hit.textureCoordinates(withMappingChannel: 0).y), 0.325, accuracy: 1e-6)

        let all = segment(root, a, b, [.searchMode: SCNHitTestSearchMode.all.rawValue])
        XCTAssertEqual(all.map(\.node), [near, far])
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(Double(all.first?.worldCoordinates.x ?? 0), 5, accuracy: 1e-5)
        XCTAssertEqual(Double(all.last?.worldCoordinates.x ?? 0), 3, accuracy: 1e-5)

        // The first found, which is the first in the tree, not the nearest.
        XCTAssertEqual(segment(root, a, b, [.searchMode: SCNHitTestSearchMode.any.rawValue]).map(\.node), [far])
        XCTAssertEqual(segment(root, a, b, [.firstFoundOnly: true]).map(\.node), [far])
        // The deprecated keys win over searchMode.
        XCTAssertEqual(segment(root, a, b, [.sortResults: false]).map(\.node), [far, near])
        XCTAssertEqual(segment(root, a, b, [.sortResults: true, .searchMode: SCNHitTestSearchMode.closest.rawValue])
            .map(\.node), [near, far])

        // A segment that stops short of both planes, and one that stops
        // between them.
        XCTAssertTrue(segment(root, a, SIMD3(6, 0.7, 0.3), [.searchMode: 1]).isEmpty)
        XCTAssertEqual(segment(root, a, SIMD3(4, 0.7, 0.3), [.searchMode: 1]).map(\.node), [near])

        // The root option and leaving out children.
        XCTAssertEqual(segment(root, a, b, [.rootNode: far, .searchMode: 1]).map(\.node), [far])
        // A ball below the far plane: in the plane's coordinates the segment
        // meets the ball's front and then the plane, off its diagonal.
        far.addChildNode(SCNNode(geometry: SCNSphere(radius: 0.5)))
        XCTAssertEqual(segment(far, SIMD3(0.1, -0.2, 3), SIMD3(0.1, -0.2, -3), [.searchMode: 1]).count, 2)
        XCTAssertEqual(segment(far, SIMD3(0.1, -0.2, 3), SIMD3(0.1, -0.2, -3), [.searchMode: 1, .ignoreChildNodes: true])
            .map(\.node), [far])
    }

    func testBoundingBoxOnly() throws {
        let root = SCNNode()
        let ball = SCNNode(geometry: SCNSphere(radius: 1))
        root.addChildNode(ball)
        // The box is ±1: from x = 5 to -5 the segment enters it at x = 1,
        // t = 0.4, through the face facing +X.
        let box = try XCTUnwrap(segment(root, SIMD3(5, 0.2, 0), SIMD3(-5, 0.2, 0), [.boundingBoxOnly: true]).first)
        assertEqual(box.simdLocalCoordinates, SIMD3(1, 0.2, 0))
        assertEqual(box.simdLocalNormal, SIMD3(1, 0, 0))
        XCTAssertEqual(box.faceIndex, 0)
        XCTAssertEqual(box.textureCoordinates(withMappingChannel: 0), .zero)
        // Starting inside, it reports where the segment leaves.
        let leaving = try XCTUnwrap(segment(root, SIMD3(0, 0.2, 0), SIMD3(5, 0.2, 0), [.boundingBoxOnly: true]).first)
        assertEqual(leaving.simdLocalCoordinates, SIMD3(1, 0.2, 0))
        // The sphere itself is met a little inside its box, at x a little
        // under sqrt(1 - 0.04) = 0.9798, because it is made of flat faces.
        let surface = try XCTUnwrap(segment(root, SIMD3(5, 0.2, 0), SIMD3(-5, 0.2, 0)).first)
        XCTAssertLessThan(surface.simdLocalCoordinates.x, 0.98)
        XCTAssertGreaterThan(surface.simdLocalCoordinates.x, 0.96)
        XCTAssertGreaterThan(surface.simdLocalNormal.x, 0.95)
    }

    // MARK: Primitives other than triangles

    func testStripsAndPolygons() throws {
        // A unit square in the plane z = 0 as a strip 0, 1, 2, 3: triangles
        // (0, 1, 2) and, its winding turned back, (2, 1, 3). Both face +Z.
        let square: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(1, 1, 0)]
        let strip = SCNNode(geometry: geometry(square, elements: [
            SCNGeometryElement(indices: [UInt8(0), 1, 2, 3], primitiveType: .triangleStrip)]))
        XCTAssertEqual(segment(strip, SIMD3(0.2, 0.2, 1), SIMD3(0.2, 0.2, -1)).first?.faceIndex, 0)
        XCTAssertEqual(segment(strip, SIMD3(0.8, 0.8, 1), SIMD3(0.8, 0.8, -1)).first?.faceIndex, 1)
        XCTAssertTrue(segment(strip, SIMD3(0.8, 0.8, -1), SIMD3(0.8, 0.8, 1)).isEmpty)

        // Two polygons: the square as a quad, 0, 1, 3, 2, and a triangle
        // moved two units along x. The data starts with the vertex counts.
        let points = square + [SIMD3(2, 0, 0), SIMD3(3, 0, 0), SIMD3(2, 1, 0)]
        let indices: [UInt16] = [4, 3, 0, 1, 3, 2, 4, 5, 6]
        let polygons = SCNNode(geometry: geometry(points, elements: [
            SCNGeometryElement(data: indices.withUnsafeBufferPointer { Data(buffer: $0) }, primitiveType: .polygon,
                               primitiveCount: 2, bytesPerIndex: 2)]))
        XCTAssertEqual(segment(polygons, SIMD3(0.8, 0.8, 1), SIMD3(0.8, 0.8, -1)).first?.faceIndex, 0)
        XCTAssertEqual(segment(polygons, SIMD3(0.2, 0.2, 1), SIMD3(0.2, 0.2, -1)).first?.faceIndex, 0)
        XCTAssertEqual(segment(polygons, SIMD3(2.2, 0.2, 1), SIMD3(2.2, 0.2, -1)).first?.faceIndex, 1)
    }

    func testLinesAndPointsWithinTheTolerance() throws {
        // A line from (0, 0, 0) to (0, 2, 0). A segment two units long is
        // allowed a thousandth of that, 0.002: passing 0.001 away hits, 0.003
        // away misses.
        let line = SCNNode(geometry: geometry([SIMD3(0, 0, 0), SIMD3(0, 2, 0)],
                                              textures: [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0)],
                                              elements: [SCNGeometryElement(indices: [Int16(0), 1], primitiveType: .line)]))
        let hit = try XCTUnwrap(segment(line, SIMD3(1, 1.5, 0.001), SIMD3(-1, 1.5, 0.001)).first)
        // The nearest point of the line, three quarters along it.
        assertEqual(hit.simdLocalCoordinates, SIMD3(0, 1.5, 0))
        XCTAssertEqual(hit.faceIndex, 0)
        XCTAssertEqual(Double(hit.textureCoordinates(withMappingChannel: 0).x), 0.75, accuracy: 1e-6)
        // The normal points from the line towards the segment, square to the line.
        assertEqual(hit.simdLocalNormal, SIMD3(0, 0, 1))
        XCTAssertTrue(segment(line, SIMD3(1, 1.5, 0.003), SIMD3(-1, 1.5, 0.003)).isEmpty)
        // Beyond the end of the line.
        XCTAssertTrue(segment(line, SIMD3(1, 2.01, 0), SIMD3(-1, 2.01, 0)).isEmpty)

        // Points at (0, 0, 0) and (3, 0, 0): a segment two units long passing
        // 0.0005 from the second.
        let points = SCNNode(geometry: geometry([SIMD3(0, 0, 0), SIMD3(3, 0, 0)], elements: [
            SCNGeometryElement(indices: [UInt32(0), 1], primitiveType: .point)]))
        let point = try XCTUnwrap(segment(points, SIMD3(3, 1, 0), SIMD3(3, -1, 0.001)).first)
        XCTAssertEqual(point.faceIndex, 1)
        assertEqual(point.simdLocalCoordinates, SIMD3(3, 0, 0))
        assertEqual(point.simdLocalNormal, SIMD3(0, 1, 0), accuracy: 1e-3)
        XCTAssertTrue(segment(points, SIMD3(3, 1, 0.004), SIMD3(3, -1, 0.004)).isEmpty)
    }

    // MARK: The renderer's rays

    /// A camera at (0, 0, 10) looking down -Z, 60 degrees vertically, planes
    /// at 1 and 100, in a 200 × 100 viewport: ten units ahead a point is
    /// tan(30°)·10 = 5.7735 units up at the top edge, and a pixel is
    /// 2·10 / (1.7320508·100) = 0.11547 units across.
    private func rendererScene() -> (renderer: SCNRenderer, scene: SCNScene) {
        let scene = SCNScene()
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.simdPosition = SIMD3(0, 0, 10)
        scene.rootNode.addChildNode(camera)
        let renderer = SCNRenderer(device: nil, options: nil)
        renderer.scene = scene
        renderer.pointOfView = camera
        renderer._setCurrentViewport(CGRect(x: 0, y: 0, width: 200, height: 100))
        return (renderer, scene)
    }

    func testTheRenderersHitTestCastsARayThroughThePixel() throws {
        let (renderer, scene) = rendererScene()
        let plane = SCNNode(geometry: SCNPlane(width: 2, height: 2))
        scene.rootNode.addChildNode(plane)
        // The point (104, 52) is 0.04 of the half-width right of the middle
        // and 0.04 of the half-height up: x = 0.04·10 / 0.8660254 = 0.46188,
        // y = 0.04·10 / 1.7320508 = 0.23094, on the plane at z = 0. Below the
        // diagonal, so the first triangle; texture coordinates
        // ((x + 1) / 2, (1 - y) / 2) = (0.73094, 0.38453).
        let hit = try XCTUnwrap(renderer.hitTest(CGPoint(x: 104, y: 52), options: nil).first)
        XCTAssertTrue(hit.node === plane)
        XCTAssertEqual(hit.faceIndex, 0)
        assertEqual(hit.simdWorldCoordinates, SIMD3(0.46188, 0.23094, 0), accuracy: 1e-4)
        let texture = hit.textureCoordinates(withMappingChannel: 0)
        XCTAssertEqual(Double(texture.x), 0.73094, accuracy: 1e-4)
        XCTAssertEqual(Double(texture.y), 0.38453, accuracy: 1e-4)
        // projectPoint takes the hit back to the pixel.
        let back = renderer.projectPoint(hit.worldCoordinates)
        XCTAssertEqual(Double(back.x), 104, accuracy: 1e-3)
        XCTAssertEqual(Double(back.y), 52, accuracy: 1e-3)
        // The plane's right edge, x = 1, is at 100 + 0.8660254·100 / 10 = 108.66.
        XCTAssertFalse(renderer.hitTest(CGPoint(x: 108.4, y: 50), options: nil).isEmpty)
        XCTAssertTrue(renderer.hitTest(CGPoint(x: 108.9, y: 50), options: nil).isEmpty)

        // A plane beyond the far plane, at depth 105, is found only without
        // clipping to the depth range. Its middle, 30 units up, is at
        // y = 50 + 30·1.7320508 / 105 · 50 = 74.744.
        let distant = SCNNode(geometry: SCNPlane(width: 10, height: 10))
        distant.simdPosition = SIMD3(0, 30, -95)
        scene.rootNode.addChildNode(distant)
        let point = CGPoint(x: 100, y: 74.744)
        XCTAssertTrue(renderer.hitTest(point, options: nil).isEmpty)
        let unclipped = renderer.hitTest(point, options: [.clipToZRange: false])
        XCTAssertTrue(unclipped.first?.node === distant)
        XCTAssertEqual(unclipped.first?.simdWorldCoordinates.y ?? 0, 30, accuracy: 1e-3)
    }

    func testTheRenderersRayHitsLinesWithinAPixel() {
        let (renderer, scene) = rendererScene()
        let line = SCNNode(geometry: geometry([SIMD3(0, -1, 0), SIMD3(0, 1, 0)], elements: [
            SCNGeometryElement(indices: [UInt16(0), 1], primitiveType: .line)]))
        scene.rootNode.addChildNode(line)
        // Half a pixel to the side of the line hits; two pixels do not.
        XCTAssertEqual(renderer.hitTest(CGPoint(x: 100.5, y: 50), options: nil).count, 1)
        XCTAssertEqual(renderer.hitTest(CGPoint(x: 99.2, y: 50), options: nil).count, 1)
        XCTAssertTrue(renderer.hitTest(CGPoint(x: 102, y: 50), options: nil).isEmpty)
    }

    // MARK: Against brute force

    func testTheHierarchyFindsWhatBruteForceFinds() {
        // Two thousand random triangles; fifty random segments. Every hit, in
        // both directions, against a direct test of every triangle.
        var random = LinearCongruential(seed: 12345)
        func value(_ range: ClosedRange<Float>) -> Float { random.next(in: range) }
        var positions: [SIMD3<Float>] = []
        for _ in 0..<2000 {
            let centre = SIMD3(value(-10...10), value(-10...10), value(-10...10))
            for _ in 0..<3 { positions.append(centre + SIMD3(value(-1...1), value(-1...1), value(-1...1))) }
        }
        let node = SCNNode(geometry: geometry(positions, elements: [
            SCNGeometryElement(indices: Array(0..<UInt32(positions.count)), primitiveType: .triangles)]))
        for _ in 0..<50 {
            let a = SIMD3(value(-12...12), value(-12...12), 15), b = SIMD3(value(-12...12), value(-12...12), -15)
            var expected: [(t: Float, face: Int)] = []
            for face in 0..<2000 {
                if let t = Self.intersect(a, b - a, positions[face * 3], positions[face * 3 + 1], positions[face * 3 + 2]) {
                    expected.append((t, face))
                }
            }
            expected.sort { $0.t < $1.t }
            let all = segment(node, a, b, [.searchMode: 1, .backFaceCulling: false])
            XCTAssertEqual(all.map(\.faceIndex), expected.map(\.face))
            let closest = segment(node, a, b, [.backFaceCulling: false])
            XCTAssertEqual(closest.first?.faceIndex, expected.first?.face)
        }
    }

    /// Möller and Trumbore's test, for comparison: the parameter in [0, 1].
    private static func intersect(_ origin: SIMD3<Float>, _ direction: SIMD3<Float>,
                                  _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> Float? {
        let o = SIMD3<Double>(origin), d = SIMD3<Double>(direction)
        let pa = SIMD3<Double>(a), e1 = SIMD3<Double>(b) - pa, e2 = SIMD3<Double>(c) - pa
        let p = simd_cross(d, e2), determinant = simd_dot(e1, p)
        guard determinant != 0 else { return nil }
        let s = o - pa, u = simd_dot(s, p) / determinant
        guard u >= 0, u <= 1 else { return nil }
        let q = simd_cross(s, e1), v = simd_dot(d, q) / determinant
        guard v >= 0, u + v <= 1 else { return nil }
        let t = simd_dot(e2, q) / determinant
        return t >= 0 && t <= 1 ? Float(t) : nil
    }
}

/// A small, repeatable random number generator.
struct LinearCongruential {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next(in range: ClosedRange<Float>) -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let unit = Float(state >> 40) / Float(1 << 24)
        return range.lowerBound + (range.upperBound - range.lowerBound) * unit
    }
}
