import Foundation
import XCTest
@testable import WSUMetal

/// Libraries, pipelines and the first draws.
final class DrawingTests: MetalTestCase {
    func testLibraryListsItsFunctions() {
        let library = library(flatShaders)
        XCTAssertEqual(Set(library.functionNames), ["flat_vertex", "flat_fragment", "quad_vertex", "quad_at_depth"])
        XCTAssertEqual(library.makeFunction(name: "flat_vertex")?.functionType, .vertex)
        XCTAssertEqual(library.makeFunction(name: "flat_fragment")?.functionType, .fragment)
        XCTAssertEqual(library.makeFunction(name: "flat_fragment")?.name, "flat_fragment")
        XCTAssertNil(library.makeFunction(name: "missing"))
        XCTAssertTrue(library.device === device)
    }

    /// One triangle into an off-screen texture, read back.
    func testATriangleLandsOnTheExpectedPixels() {
        let library = library(flatShaders)
        let state = pipeline(library, "flat_vertex", "flat_fragment", formats: [.rgba8Unorm])
        let target = makeTexture(.rgba8Unorm, 8, 8)
        // A right triangle over the left half of the bottom-left quadrant's
        // diagonal: in pixels, x < 4, y >= 4, below the diagonal.
        let positions: [SIMD4<Float>] = [[-1, -1, 0, 1], [0, -1, 0, 1], [-1, 0, 0, 1]]
        // 0.25 is 63.75 of 255: 64 on every device. (0.5, exactly between two
        // levels, may be 127 or 128 within Direct3D's conversion tolerance.)
        var color = SIMD4<Float>(1, 0.25, 0, 1)
        render(pass(target, clear: MTLClearColor(red: 0, green: 0, blue: 1, alpha: 1))) { encoder in
            encoder.setRenderPipelineState(state)
            encoder.setVertexBuffer(buffer(positions), offset: 0, index: 0)
            encoder.setFragmentBytes(&color, length: 16, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        let result = pixels(target, as: UInt8.self)
        var drawn = 0
        for y in 0..<8 {
            for x in 0..<8 {
                // Pixel centres (x + 0.5, y + 0.5) with x + 0.5 + (7.5 - y) < 4 ... in NDC: inside when nx + ny < -1.
                let nx = (Double(x) + 0.5) / 4 - 1, ny = 1 - (Double(y) + 0.5) / 4
                let inside = nx + ny < -1 && nx > -1 && ny > -1
                let value = pixel(result, x, y, width: 8)
                if inside {
                    drawn += 1
                    XCTAssertEqual(value, [255, 64, 0, 255], "inside pixel (\(x), \(y))")
                } else {
                    XCTAssertEqual(value, [0, 0, 255, 255], "outside pixel (\(x), \(y))")
                }
            }
        }
        XCTAssertEqual(drawn, 6)
    }

    func testTheSameShadersCompileOnce() {
        let device = self.device as! Direct3DDevice
        let first = library(flatShaders)
        _ = pipeline(first, "quad_vertex", "flat_fragment", formats: [.rgba8Unorm])
        let count = device.shaders.compileCount
        // Another library from the same text, and pipelines for other formats, reuse the compiled shaders.
        let second = library(flatShaders)
        _ = pipeline(second, "quad_vertex", "flat_fragment", formats: [.bgra8Unorm])
        _ = pipeline(first, "quad_vertex", "flat_fragment", formats: [.rgba16Float])
        XCTAssertEqual(device.shaders.compileCount, count)
    }
}
