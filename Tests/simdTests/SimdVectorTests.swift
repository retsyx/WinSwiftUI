import XCTest
import WSUsimd

final class SimdVectorTests: XCTestCase {
    func testDotAndLength() {
        let a = SIMD3<Double>(1, 2, 3), b = SIMD3<Double>(4, -5, 6)
        XCTAssertEqual(simd_dot(a, b), 12)
        XCTAssertEqual(dot(a, b), 12)
        XCTAssertEqual(simd_length_squared(SIMD3<Float>(3, 4, 12)), 169)
        XCTAssertEqual(simd_length(SIMD3<Float>(3, 4, 12)), 13)
        XCTAssertEqual(length(SIMD2<Double>(3, 4)), 5)
        XCTAssertEqual(simd_dot(SIMD4<Double>(1, 2, 3, 4), SIMD4(5, 6, 7, 8)), 70)
        XCTAssertEqual(simd_norm_one(SIMD3<Float>(1, -2, 3)), 6)
        XCTAssertEqual(simd_norm_inf(SIMD3<Float>(1, -7, 3)), 7)
    }

    func testDistance() {
        XCTAssertEqual(simd_distance(SIMD2<Double>(1, 1), SIMD2(4, 5)), 5)
        XCTAssertEqual(simd_distance_squared(SIMD3<Float>(1, 1, 1), SIMD3(2, 3, 4)), 14)
        XCTAssertEqual(distance(SIMD3<Double>.zero, SIMD3(0, 0, 2)), 2)
    }

    func testCross() {
        let x = SIMD3<Double>(1, 0, 0), y = SIMD3<Double>(0, 1, 0), z = SIMD3<Double>(0, 0, 1)
        XCTAssertEqual(simd_cross(x, y), z)
        XCTAssertEqual(simd_cross(y, z), x)
        XCTAssertEqual(simd_cross(z, x), y)
        XCTAssertEqual(simd_cross(y, x), -z)
        XCTAssertEqual(cross(SIMD3<Float>(1, 2, 3), SIMD3(4, 5, 6)), SIMD3(-3, 6, -3))
        XCTAssertEqual(simd_cross(SIMD2<Float>(1, 2), SIMD2(3, 5)), SIMD3(0, 0, -1))
    }

    func testNormalize() {
        XCTAssertEqual(simd_normalize(SIMD3<Double>(0, 3, 4)), SIMD3(0, 0.6, 0.8))
        XCTAssertEqual(simd_length(normalize(SIMD4<Float>(1, 2, 3, 4))), 1, accuracy: 1e-6)
        XCTAssertTrue(simd_normalize(SIMD3<Double>.zero).x.isNaN)
    }

    func testMinMaxClamp() {
        let a = SIMD3<Double>(1, 5, -2), b = SIMD3<Double>(3, 4, -3)
        XCTAssertEqual(simd_min(a, b), SIMD3(1, 4, -3))
        XCTAssertEqual(simd_max(a, b), SIMD3(3, 5, -2))
        XCTAssertEqual(simd_min(SIMD2<Int32>(1, 9), SIMD2(4, 2)), SIMD2(1, 2))
        XCTAssertEqual(min(a, 2), SIMD3(1, 2, -2))
        XCTAssertEqual(max(a, 2), SIMD3(2, 5, 2))
        XCTAssertEqual(simd_clamp(a, SIMD3(repeating: 0), SIMD3(repeating: 2)), SIMD3(1, 2, 0))
        XCTAssertEqual(clamp(a, min: 0, max: 2), SIMD3(1, 2, 0))
        // The standard library's scalar functions are still the ones chosen
        // for scalars when this module is imported.
        XCTAssertEqual(min(3.0, 2.0), 2)
        XCTAssertEqual(max(3, 2), 3)
        XCTAssertEqual(abs(-2.5), 2.5)
    }

    func testElementwise() {
        XCTAssertEqual(simd_abs(SIMD3<Float>(-1, 2, -3)), SIMD3(1, 2, 3))
        XCTAssertEqual(abs(SIMD2<Int32>(-4, 4)), SIMD2(4, 4))
        XCTAssertEqual(simd_sign(SIMD4<Double>(-3, 0, 2, -0.0)), SIMD4(-1, 0, 1, 0))
        XCTAssertEqual(simd_mix(SIMD2<Double>(0, 10), SIMD2(10, 20), SIMD2(0.5, 0.25)), SIMD2(5, 12.5))
        XCTAssertEqual(mix(SIMD2<Double>(0, 10), SIMD2(10, 20), t: 0.5), SIMD2(5, 15))
        XCTAssertEqual(simd_recip(SIMD2<Double>(2, 4)), SIMD2(0.5, 0.25))
        XCTAssertEqual(simd_rsqrt(SIMD2<Double>(4, 16)), SIMD2(0.5, 0.25))
        XCTAssertEqual(simd_fract(SIMD2<Double>(1.25, -0.25)), SIMD2(0.25, 0.75))
        XCTAssertEqual(simd_step(SIMD2<Double>(1, 1), SIMD2(0.5, 1)), SIMD2(0, 1))
        XCTAssertEqual(simd_smoothstep(SIMD3<Double>(repeating: 0), SIMD3(repeating: 1), SIMD3(-1, 0.5, 2)),
                       SIMD3(0, 0.5, 1))
        XCTAssertEqual(floor(SIMD2<Double>(1.5, -1.5)), SIMD2(1, -2))
        XCTAssertEqual(ceil(SIMD2<Double>(1.5, -1.5)), SIMD2(2, -1))
        XCTAssertEqual(trunc(SIMD2<Double>(1.5, -1.5)), SIMD2(1, -1))
    }

    func testReductions() {
        XCTAssertEqual(simd_reduce_add(SIMD4<Float>(1, 2, 3, 4)), 10)
        XCTAssertEqual(simd_reduce_add(SIMD3<Int32>(1, 2, 3)), 6)
        XCTAssertEqual(simd_reduce_min(SIMD3<Double>(4, -1, 9)), -1)
        XCTAssertEqual(simd_reduce_max(SIMD3<Double>(4, -1, 9)), 9)
        XCTAssertTrue(simd_equal(SIMD2<Float>(1, 2), SIMD2(1, 2)))
        XCTAssertFalse(simd_equal(SIMD2<Float>(1, 2), SIMD2(1, 3)))
    }

    func testProjectReflectRefract() {
        XCTAssertEqual(simd_project(SIMD2<Double>(3, 4), SIMD2(2, 0)), SIMD2(3, 0))
        XCTAssertEqual(simd_reflect(SIMD2<Double>(1, -1), SIMD2(0, 1)), SIMD2(1, 1))
        XCTAssertEqual(reflect(SIMD2<Double>(1, -1), n: SIMD2(0, 1)), SIMD2(1, 1))
        // Straight through when the indices match.
        XCTAssertEqual(simd_refract(SIMD2<Double>(0, -1), SIMD2(0, 1), 1), SIMD2(0, -1))
        // Total internal reflection gives zero.
        let grazing = simd_normalize(SIMD2<Double>(1, -0.1))
        XCTAssertEqual(simd_refract(grazing, SIMD2(0, 1), 1.5), .zero)
    }
}
