import XCTest
@testable import WSUSceneKit

/// The built-in shapes' vertices: counts, bounds, a few vertices, outward
/// normals and consistent winding.
final class ShapeGeometryTests: XCTestCase {
    private struct Shape {
        var positions: [SIMD3<Float>]
        var normals: [SIMD3<Float>]
        var textures: [SIMD2<Float>]
        /// The triangles of each element.
        var elements: [[(Int, Int, Int)]]

        var triangleCount: Int { elements.reduce(0) { $0 + $1.count } }
    }

    /// Reads a shape's sources and elements and checks what every shape
    /// promises: three sources of one length; normals of unit length;
    /// vertices inside the bounding box; every triangle wound
    /// counter-clockwise around its vertices' normals; and, for a closed
    /// convex shape around the origin, normals and windings that face out.
    private func read(_ geometry: SCNGeometry, closed: Bool, file: StaticString = #filePath, line: UInt = #line) -> Shape {
        let sources = geometry.sources
        XCTAssertEqual(sources.map(\.semantic), [.vertex, .normal, .texcoord], file: file, line: line)
        XCTAssertEqual(Set(sources.map(\.vectorCount)).count, 1, file: file, line: line)
        func vectors3(_ source: SCNGeometrySource) -> [SIMD3<Float>] {
            let floats = source._floats(components: 3)
            return stride(from: 0, to: floats.count, by: 3).map { SIMD3(floats[$0], floats[$0 + 1], floats[$0 + 2]) }
        }
        let positions = vectors3(sources[0]), normals = vectors3(sources[1])
        let textureFloats = sources[2]._floats(components: 2)
        let textures = stride(from: 0, to: textureFloats.count, by: 2).map { SIMD2(textureFloats[$0], textureFloats[$0 + 1]) }
        let elements = geometry.elements.map { element -> [(Int, Int, Int)] in
            XCTAssertEqual(element.primitiveType, .triangles, file: file, line: line)
            let indices = element._indices(0..<element.primitiveCount * 3).map(Int.init)
            return stride(from: 0, to: indices.count, by: 3).map { (indices[$0], indices[$0 + 1], indices[$0 + 2]) }
        }
        let box = geometry.boundingBox
        let low = SIMD3<Float>(box.min) - 1e-5, high = SIMD3<Float>(box.max) + 1e-5
        for (position, normal) in zip(positions, normals) {
            XCTAssertEqual(simd_length(normal), 1, accuracy: 1e-5, file: file, line: line)
            XCTAssertTrue(all(position .>= low) && all(position .<= high), "\(position) outside the box", file: file, line: line)
            if closed { XCTAssertGreaterThan(simd_dot(normal, position), 0, "inward normal", file: file, line: line) }
        }
        var degenerate = 0
        for triangles in elements {
            for (a, b, c) in triangles {
                let pa = positions[a], pb = positions[b], pc = positions[c]
                let face = simd_cross(pb - pa, pc - pa)
                guard simd_length(face) > 1e-9 else { degenerate += 1; continue }
                XCTAssertGreaterThan(simd_dot(face, normals[a] + normals[b] + normals[c]), 0,
                                     "triangle \(a) \(b) \(c) wound against its normals", file: file, line: line)
                if closed {
                    XCTAssertGreaterThan(simd_dot(face, pa + pb + pc), 0, "triangle facing in", file: file, line: line)
                }
            }
        }
        XCTAssertEqual(degenerate, 0, "degenerate triangles", file: file, line: line)
        return Shape(positions: positions, normals: normals, textures: textures, elements: elements)
    }

    private func assertEqual(_ a: SIMD3<Float>, _ b: SIMD3<Float>, accuracy: Float = 1e-5,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThanOrEqual(simd_distance(a, b), accuracy, "\(a) is not \(b)", file: file, line: line)
    }

    func testPlane() {
        // 2 × 1 with 4 × 2 segments: 5 × 3 = 15 vertices, 4 · 2 · 2 = 16 triangles.
        let plane = SCNPlane(width: 2, height: 1)
        plane.widthSegmentCount = 4
        plane.heightSegmentCount = 2
        let shape = read(plane, closed: false)
        XCTAssertEqual(shape.positions.count, 15)
        XCTAssertEqual(shape.triangleCount, 16)
        XCTAssertEqual(shape.elements.count, 1)
        // The bottom-left corner first, with the bottom of the texture; the
        // top-right corner last, with the top right of the texture.
        assertEqual(shape.positions[0], SIMD3(-1, -0.5, 0))
        XCTAssertEqual(shape.textures[0], SIMD2(0, 1))
        assertEqual(shape.positions[14], SIMD3(1, 0.5, 0))
        XCTAssertEqual(shape.textures[14], SIMD2(1, 0))
        assertEqual(shape.positions[6], SIMD3(-0.5, 0, 0))
        XCTAssertTrue(shape.normals.allSatisfy { $0 == SIMD3(0, 0, 1) })
        // Facing +Z: every triangle counter-clockwise seen from +Z.
        for (a, b, c) in shape.elements[0] {
            XCTAssertGreaterThan(simd_cross(shape.positions[b] - shape.positions[a], shape.positions[c] - shape.positions[a]).z, 0)
        }
    }

    func testRoundedPlane() {
        // An outline of 4 sides of one segment and 4 corners of 4 segments,
        // 20 points, fanned from the centre: 21 vertices, 20 triangles.
        let plane = SCNPlane(width: 2, height: 1)
        plane.cornerRadius = 0.25
        plane.cornerSegmentCount = 4
        let shape = read(plane, closed: false)
        XCTAssertEqual(shape.positions.count, 21)
        XCTAssertEqual(shape.triangleCount, 20)
        // Every outline point near a corner is 0.25 from that corner's centre,
        // (±0.75, ±0.25).
        for position in shape.positions.dropFirst() where abs(position.x) > 0.75 && abs(position.y) > 0.25 {
            let centre = SIMD2<Float>(position.x > 0 ? 0.75 : -0.75, position.y > 0 ? 0.25 : -0.25)
            XCTAssertEqual(simd_distance(SIMD2(position.x, position.y), centre), 0.25, accuracy: 1e-5)
        }
        XCTAssertTrue(shape.positions.contains { simd_distance($0, SIMD3(1, 0.25, 0)) < 1e-6 })
    }

    func testBox() {
        // 1 × 2 × 3 with one segment each way: six faces of 4 vertices and 2
        // triangles, each its own element.
        let box = SCNBox(width: 1, height: 2, length: 3, chamferRadius: 0)
        let shape = read(box, closed: true)
        XCTAssertEqual(shape.positions.count, 24)
        XCTAssertEqual(shape.elements.map(\.count), [2, 2, 2, 2, 2, 2])
        // Front (+Z), right (+X), back (-Z), left (-X), top (+Y), bottom (-Y).
        let outward: [SIMD3<Float>] = [SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 0, -1),
                                       SIMD3(-1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, -1, 0)]
        let half = SIMD3<Float>(0.5, 1, 1.5)
        for (element, normal) in zip(shape.elements, outward) {
            for vertex in element.flatMap({ [$0.0, $0.1, $0.2] }) {
                XCTAssertEqual(shape.normals[vertex], normal)
                XCTAssertEqual(simd_dot(shape.positions[vertex], normal), simd_dot(half, simd_abs(normal)), accuracy: 1e-6)
            }
        }
        // The front face's top-left corner seen from the front has the
        // texture's top left.
        let corner = shape.positions.indices.first {
            simd_distance(shape.positions[$0], SIMD3(-0.5, 1, 1.5)) < 1e-6 && shape.normals[$0] == SIMD3(0, 0, 1)
        }
        XCTAssertEqual(corner.map { shape.textures[$0] }, SIMD2(0, 0))
        // The right face seen from +X runs from +Z on the left to -Z on the right.
        let right = shape.elements[1].flatMap { [$0.0, $0.1, $0.2] }
        let rightTopLeft = right.first { simd_distance(shape.positions[$0], SIMD3(0.5, 1, 1.5)) < 1e-6 }
        XCTAssertEqual(rightTopLeft.map { shape.textures[$0] }, SIMD2(0, 0))
        // Each element can take its own material.
        XCTAssertEqual(box.elementCount, 6)
    }

    func testBoxSegmentCounts() {
        // Front and back: 3 × 4 vertices; right and left: 5 × 4; top and
        // bottom: 3 × 5. 94 vertices; 2 · (6 + 12 + 6 + 12 + 8 + 8) = 104 triangles.
        let box = SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0)
        box.widthSegmentCount = 2
        box.heightSegmentCount = 3
        box.lengthSegmentCount = 4
        let shape = read(box, closed: true)
        XCTAssertEqual(shape.positions.count, 94)
        XCTAssertEqual(shape.elements.map(\.count), [12, 24, 12, 24, 16, 16])
    }

    func testRoundedBox() {
        // Radius 0.1 with 5 segments to an edge: 3 on each side of every face,
        // so each face is a grid of 3 + 1 + 1 + 3 = 8 vertices square: 384
        // vertices and 6 · 7 · 7 · 2 = 588 triangles. Every vertex lies at the
        // radius from the inner box, ±0.4, along its normal.
        let box = SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0.1)
        let shape = read(box, closed: true)
        XCTAssertEqual(shape.positions.count, 384)
        XCTAssertEqual(shape.triangleCount, 588)
        for (position, normal) in zip(shape.positions, shape.normals) {
            let inner = simd_clamp(position, SIMD3(repeating: -0.4), SIMD3(repeating: 0.4))
            XCTAssertEqual(simd_distance(position, inner), 0.1, accuracy: 1e-5)
            assertEqual(normal, (position - inner) / 0.1, accuracy: 1e-4)
        }
        // The rounded corner nearest (1, 1, 1) is at the inner corner plus
        // 0.1 along the diagonal.
        let corner = SIMD3<Float>(repeating: 0.4 + 0.1 / Float(3).squareRoot())
        XCTAssertTrue(shape.positions.contains { simd_distance($0, corner) < 1e-5 })
        XCTAssertEqual(box.boundingSphere.radius, simd_length(SIMD3<Float>(repeating: 0.4)) + 0.1, accuracy: 1e-6)
    }

    func testSphere() {
        // 8 segments around and 4 from pole to pole: 9 × 5 = 45 vertices; 8
        // triangles in each polar row and 16 in each of the two between.
        let sphere = SCNSphere(radius: 2)
        sphere.segmentCount = 8
        let shape = read(sphere, closed: true)
        XCTAssertEqual(shape.positions.count, 45)
        XCTAssertEqual(shape.triangleCount, 48)
        for (position, normal) in zip(shape.positions, shape.normals) {
            XCTAssertEqual(simd_length(position), 2, accuracy: 1e-5)
            assertEqual(normal, position / 2)
        }
        // The north pole first; the front (+Z) on the equator in the middle
        // of the texture: row 2, column 4.
        assertEqual(shape.positions[0], SIMD3(0, 2, 0))
        assertEqual(shape.positions[2 * 9 + 4], SIMD3(0, 0, 2))
        XCTAssertEqual(shape.textures[2 * 9 + 4], SIMD2(0.5, 0.5))
        // A quarter further round is +X.
        assertEqual(shape.positions[2 * 9 + 6], SIMD3(2, 0, 0))

        // The default: 48 around and 24 from pole to pole.
        XCTAssertEqual(SCNSphere(radius: 1).sources[0].vectorCount, 49 * 25)
        XCTAssertEqual(sphere.boundingSphere.radius, 2)
    }

    func testGeodesicSphere() {
        // 8 segments: each of the icosahedron's 20 faces cut 2 × 2: 4
        // triangles and 6 vertices each.
        let sphere = SCNSphere(radius: 1.5)
        sphere.isGeodesic = true
        sphere.segmentCount = 8
        let shape = read(sphere, closed: true)
        XCTAssertEqual(shape.positions.count, 120)
        XCTAssertEqual(shape.triangleCount, 80)
        for position in shape.positions { XCTAssertEqual(simd_length(position), 1.5, accuracy: 1e-5) }
    }

    func testShapesRebuildWhenTheirMeasurementsChange() {
        let box = SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0)
        let first = box.sources
        XCTAssertTrue(box.sources[0] === first[0], "Built once for the same measurements.")
        box.width = 4
        XCTAssertFalse(box.sources[0] === first[0])
        let shape = read(box, closed: true)
        XCTAssertEqual(shape.positions.map(\.x).max(), 2)
        // A hit test sees the new shape.
        let node = SCNNode(geometry: box)
        let hits = node.hitTestWithSegment(from: SCNVector3(5, 0.2, 0.1), to: SCNVector3(-5, 0.2, 0.1), options: nil)
        XCTAssertEqual(Double(hits.first?.localCoordinates.x ?? 0), 2, accuracy: 1e-5)
        XCTAssertEqual(hits.first?.geometryIndex, 1, "The right face.")
    }

    func testBoundingSpheres() {
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: [
            SCNVector3(-1, 0, 0), SCNVector3(3, 0, 0), SCNVector3(1, 1, 0),
        ])], elements: nil)
        // The box is x from -1 to 3, y from 0 to 1: centre (1, 0.5, 0). The
        // farthest vertices are (−1, 0, 0) and (3, 0, 0), √(4 + 0.25) away.
        let sphere = geometry.boundingSphere
        XCTAssertEqual(SIMD3<Float>(sphere.center), SIMD3(1, 0.5, 0))
        XCTAssertEqual(sphere.radius, Float(4.25).squareRoot(), accuracy: 1e-6)
        // A node with two balls of radius 1, at x = ±3: radius 4 about the origin.
        let node = SCNNode()
        for x: Float in [-3, 3] {
            let ball = SCNNode(geometry: SCNSphere(radius: 1))
            ball.simdPosition = SIMD3(x, 0, 0)
            node.addChildNode(ball)
        }
        XCTAssertEqual(node.boundingSphere.radius, 4, accuracy: 1e-6)
        XCTAssertEqual(Double(node.boundingSphere.center.x), 0, accuracy: 1e-6)
        // A scaled child grows its sphere.
        node.childNodes[0].simdScale = SIMD3(repeating: 3)
        // Now spheres (−3, 3) and (3, 1): radius (6 + 3 + 1) / 2 = 5, centre x = -1.
        XCTAssertEqual(node.boundingSphere.radius, 5, accuracy: 1e-5)
        XCTAssertEqual(Double(node.boundingSphere.center.x), -1, accuracy: 1e-5)
        XCTAssertEqual(SCNNode().boundingSphere.radius, 0)
    }
}
