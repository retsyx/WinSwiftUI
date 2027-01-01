import XCTest
@testable import WSUSceneKit

/// How long a pick takes on a mesh of 100,000 triangles, as LAD picks on
/// mouse moves. Prints the times; fails only on something absurd.
final class PickTimingTests: XCTestCase {
    func testPickTimeOnAHundredThousandTriangles() throws {
        // A gently waved sheet of 224 × 224 cells, two triangles each:
        // 100,352 triangles over 50,625 vertices, z = 0.2·sin(x)·cos(y).
        let cells = 224
        var vertices: [SCNVector3] = []
        vertices.reserveCapacity((cells + 1) * (cells + 1))
        func height(_ x: Double, _ y: Double) -> Double { 0.2 * sin(x) * cos(y) }
        for row in 0...cells {
            for column in 0...cells {
                let x = Double(column) / 8, y = Double(row) / 8
                vertices.append(SCNVector3(x, y, height(x, y)))
            }
        }
        var indices: [Int32] = []
        indices.reserveCapacity(cells * cells * 6)
        for row in 0..<cells {
            for column in 0..<cells {
                let a = Int32(row * (cells + 1) + column), b = a + 1, c = a + Int32(cells + 1), d = c + 1
                indices += [a, b, d, a, d, c]
            }
        }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)],
                                   elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        let scene = SCNScene()
        let node = SCNNode(geometry: geometry)
        scene.rootNode.addChildNode(node)
        XCTAssertEqual(geometry.elements[0].primitiveCount, 100_352)

        var random = LinearCongruential(seed: 99)
        func pick() -> [SCNHitTestResult] {
            let x = random.next(in: 0.5...27.5), y = random.next(in: 0.5...27.5)
            return scene.rootNode.hitTestWithSegment(from: SCNVector3(x, y, 10), to: SCNVector3(x, y, -10),
                                                     options: [SCNHitTestOption.searchMode.rawValue: 0])
        }

        // The first pick reads the mesh and builds its hierarchy.
        let firstStart = Date()
        let first = pick()
        let firstPick = Date().timeIntervalSince(firstStart)
        XCTAssertEqual(first.count, 1)
        XCTAssertTrue(geometry._mesh(geometry._state.current).hasAcceleration)

        // Later picks use it.
        let count = 500
        var found = 0
        var worst: TimeInterval = 0
        let start = Date()
        for _ in 0..<count {
            let one = Date()
            let hits = pick()
            worst = max(worst, Date().timeIntervalSince(one))
            if let hit = hits.first {
                found += 1
                // The hit lies on the sheet, within the flat triangles' departure from it.
                let p = hit.simdWorldCoordinates
                XCTAssertEqual(Double(p.z), height(Double(p.x), Double(p.y)), accuracy: 2e-3)
            }
        }
        let average = Date().timeIntervalSince(start) / Double(count)
        XCTAssertEqual(found, count)

        print(String(format: "Pick timing, 100,352 triangles: first pick %.1f ms (reads the mesh and builds the hierarchy), "
                     + "then %.3f ms on average and %.3f ms at worst over %d picks", firstPick * 1000, average * 1000,
                     worst * 1000, count))
        XCTAssertLessThan(firstPick, 60, "The first pick took more than a minute")
        XCTAssertLessThan(average, 0.25, "A pick took a quarter of a second on average")
    }
}
