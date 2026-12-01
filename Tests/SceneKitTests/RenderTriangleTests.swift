import XCTest
@testable import WSUSceneKit

/// A triangle with a constant material, end to end through a real pass.
///
/// The target is 64 × 64 pixels, cleared to (0, 0, 0, 0). The material's
/// colour is sRGB (0.2, 0.6, 0.8): linear in the shader, encoded again by
/// the target's sRGB format, so the bytes are 0.2 × 255 = 51, 0.6 × 255 =
/// 153 and 0.8 × 255 = 204, exactly, with alpha 255. A pixel whose centre is
/// more than 0.75 pixel inside every edge must have that colour; one whose
/// centre is more than 0.75 pixel outside an edge must be untouched.
final class RenderTriangleTests: RenderTestCase {
    private let corners: [SIMD3<Float>] = [SIMD3(-0.5, -0.5, 0), SIMD3(0.5, -0.5, 0), SIMD3(0, 0.5, 0)]

    /// Checks the pixels of a triangle whose corners land at `pixels` (x
    /// right, y down, in pixels from the top-left corner of the target).
    private func assertTriangle(_ image: [UInt8], width: Int, height: Int, pixels: [SIMD2<Double>],
                                file: StaticString = #filePath, line: UInt = #line) {
        // Signed distance from each edge, positive inside (the corners wind
        // clockwise on screen, whose y points down).
        func distances(_ p: SIMD2<Double>) -> [Double] {
            (0..<3).map { edge in
                let a = pixels[edge], b = pixels[(edge + 1) % 3]
                let along = b - a
                let normal = SIMD2(-along.y, along.x) / simd_length(along)
                return -simd_dot(p - a, normal)
            }
        }
        var inside = 0, outside = 0
        for y in 0..<height {
            for x in 0..<width {
                let d = distances(SIMD2(Double(x) + 0.5, Double(y) + 0.5))
                let pixel = rgba(image, x, y, width: width)
                if d.allSatisfy({ $0 > 0.75 }) {
                    inside += 1
                    XCTAssertEqual(pixel, [51, 153, 204, 255], "pixel (\(x), \(y)) inside", file: file, line: line)
                } else if d.contains(where: { $0 < -0.75 }) {
                    outside += 1
                    XCTAssertEqual(pixel, [0, 0, 0, 0], "pixel (\(x), \(y)) outside", file: file, line: line)
                }
            }
        }
        XCTAssertGreaterThan(inside, 100, file: file, line: line)
        XCTAssertGreaterThan(outside, 1000, file: file, line: line)
    }

    func testOrthographicTriangle() {
        let (scene, _, renderer) = scene(orthographicScale: 1)
        add(triangles(corners), constant(0.2, 0.6, 0.8), to: scene)
        let target = target()
        render(renderer, into: target)
        // Half the height is one unit: 32 pixels per unit, the origin at
        // pixel (32, 32), y down on screen.
        let pixels = corners.map { SIMD2(32 + 32 * Double($0.x), 32 - 32 * Double($0.y)) }
        assertTriangle(bytes(target.readable), width: 64, height: 64, pixels: pixels)
    }

    func testPerspectiveTriangleWithWideIndices() {
        let (scene, _, renderer) = scene(orthographicScale: nil, fieldOfView: 60, distance: 2)
        add(triangles(corners, wideIndices: true), constant(0.2, 0.6, 0.8), to: scene)
        let target = target()
        render(renderer, into: target)
        // Two units away, half the height is 2·tan(30°) = 1.1547005 units.
        let half = 2 * tan(Double.pi / 6)
        let pixels = corners.map { SIMD2(32 + 32 * Double($0.x) / half, 32 - 32 * Double($0.y) / half) }
        assertTriangle(bytes(target.readable), width: 64, height: 64, pixels: pixels)
    }

    func testNothingVisibleLeavesTheClear() {
        let (scene, camera, renderer) = scene(orthographicScale: 1)
        add(triangles(corners), constant(0.2, 0.6, 0.8), to: scene)
        // Turned away: the triangle is behind the camera.
        camera.simdOrientation = simd_quatf(angle: .pi, axis: SIMD3(0, 1, 0))
        let target = target()
        render(renderer, into: target, clear: MTLClearColor(red: 0.2, green: 0.6, blue: 0.8, alpha: 1))
        // The clear colour is linear and the target encodes it: linear 0.2
        // is sRGB 0.48452 (byte 123.55, so 124), 0.6 is 0.79776 (203.43,
        // so 203), 0.8 is 0.90633 (231.11, so 231).
        let image = bytes(target.readable)
        for y in 0..<64 {
            for x in 0..<64 { XCTAssertEqual(rgba(image, x, y, width: 64), [124, 203, 231, 255]) }
        }
    }
}
