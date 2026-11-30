import XCTest
import WSUsimd

/// Apps copy these types into GPU buffers, so their layout must be Apple's.
final class SimdLayoutTests: XCTestCase {
    func testVectorLayout() {
        XCTAssertEqual(MemoryLayout<simd_float2>.stride, 8)
        XCTAssertEqual(MemoryLayout<simd_float3>.stride, 16)
        XCTAssertEqual(MemoryLayout<simd_float4>.stride, 16)
        XCTAssertEqual(MemoryLayout<simd_double2>.stride, 16)
        XCTAssertEqual(MemoryLayout<simd_double3>.stride, 32)
        XCTAssertEqual(MemoryLayout<simd_double4>.stride, 32)
        XCTAssertEqual(MemoryLayout<simd_int4>.stride, 16)
        XCTAssertEqual(MemoryLayout<simd_float3>.alignment, 16)
    }

    func testMatrixLayout() {
        XCTAssertEqual(MemoryLayout<simd_float2x2>.stride, 16)
        XCTAssertEqual(MemoryLayout<simd_float3x3>.stride, 48)
        XCTAssertEqual(MemoryLayout<simd_float4x4>.stride, 64)
        XCTAssertEqual(MemoryLayout<simd_float4x4>.size, 64)
        XCTAssertEqual(MemoryLayout<simd_float4x4>.alignment, 16)
        XCTAssertEqual(MemoryLayout<simd_double2x2>.stride, 32)
        XCTAssertEqual(MemoryLayout<simd_double3x3>.stride, 96)
        XCTAssertEqual(MemoryLayout<simd_double4x4>.stride, 128)
    }

    func testQuaternionLayout() {
        XCTAssertEqual(MemoryLayout<simd_quatf>.stride, 16)
        XCTAssertEqual(MemoryLayout<simd_quatd>.stride, 32)
    }

    func testMatricesAreColumnMajorInMemory() {
        var matrix = simd_float4x4(columns: (SIMD4(1, 2, 3, 4), SIMD4(5, 6, 7, 8),
                                             SIMD4(9, 10, 11, 12), SIMD4(13, 14, 15, 16)))
        let floats = withUnsafeBytes(of: &matrix) { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(floats, (1...16).map(Float.init))

        var doubles = simd_double4x4(columns: (SIMD4(1, 2, 3, 4), SIMD4(5, 6, 7, 8),
                                               SIMD4(9, 10, 11, 12), SIMD4(13, 14, 15, 16)))
        let values = withUnsafeBytes(of: &doubles) { Array($0.bindMemory(to: Double.self)) }
        XCTAssertEqual(values, (1...16).map(Double.init))
    }

    func testThreeColumnMatrixPadsEachColumn() {
        var matrix = simd_float3x3(columns: (SIMD3(1, 2, 3), SIMD3(4, 5, 6), SIMD3(7, 8, 9)))
        let floats = withUnsafeBytes(of: &matrix) { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(floats.count, 12)
        XCTAssertEqual([floats[0], floats[1], floats[2]], [1, 2, 3])
        XCTAssertEqual([floats[4], floats[5], floats[6]], [4, 5, 6])
        XCTAssertEqual([floats[8], floats[9], floats[10]], [7, 8, 9])
    }

    func testAStructOfMatrixAndVectorsMatchesAShaderStruct() {
        // The shape apps use for uniform buffers: a float4x4 then float4s.
        struct Uniforms {
            var transform: simd_float4x4
            var first: SIMD4<Float>
            var second: SIMD4<Float>
        }
        XCTAssertEqual(MemoryLayout<Uniforms>.stride, 96)
        XCTAssertEqual(MemoryLayout<Uniforms>.offset(of: \.first), 64)
        XCTAssertEqual(MemoryLayout<Uniforms>.offset(of: \.second), 80)
    }

    func testTypeAliases() {
        XCTAssertTrue(vector_float3.self == SIMD3<Float>.self)
        XCTAssertTrue(simd_uint2.self == SIMD2<UInt32>.self)
        XCTAssertTrue(matrix_float4x4.self == simd_float4x4.self)
        XCTAssertTrue(float4x4.self == simd_float4x4.self)
        XCTAssertTrue(double3x3.self == simd_double3x3.self)
    }
}
