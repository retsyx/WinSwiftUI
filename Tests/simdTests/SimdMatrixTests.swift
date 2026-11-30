import XCTest
import WSUsimd

final class SimdMatrixTests: XCTestCase {
    private let a4 = simd_double4x4(columns: (SIMD4(2, 0, 1, 3), SIMD4(-1, 4, 2, 0),
                                              SIMD4(5, 1, -3, 2), SIMD4(0, 7, 1, 1)))
    private let a3 = simd_double3x3(columns: (SIMD3(2, 0, 1), SIMD3(-1, 4, 2), SIMD3(5, 1, -3)))
    private let a2 = simd_double2x2(columns: (SIMD2(2, 1), SIMD2(-1, 4)))

    func testInitializers() {
        XCTAssertEqual(simd_float4x4(), simd_float4x4(0))
        XCTAssertEqual(simd_float4x4(1), matrix_identity_float4x4)
        XCTAssertEqual(simd_double4x4(diagonal: SIMD4(1, 1, 1, 1)), matrix_identity_double4x4)
        XCTAssertEqual(simd_float3x3(diagonal: SIMD3(1, 2, 3)).columns.1, SIMD3(0, 2, 0))
        XCTAssertEqual(matrix_identity_double2x2.columns.1, SIMD2(0, 1))
        XCTAssertEqual(matrix_identity_float3x3[2], SIMD3(0, 0, 1))

        let columns = [SIMD4<Double>(1, 2, 3, 4), SIMD4(5, 6, 7, 8), SIMD4(9, 10, 11, 12), SIMD4(13, 14, 15, 16)]
        let byColumns = simd_double4x4(columns)
        XCTAssertEqual(byColumns.columns.2, columns[2])
        XCTAssertEqual(simd_double4x4(columns[0], columns[1], columns[2], columns[3]), byColumns)
        XCTAssertEqual(simd_matrix(columns[0], columns[1], columns[2], columns[3]), byColumns)
        XCTAssertEqual(simd_double4x4(rows: columns), byColumns.transpose)
        XCTAssertEqual(simd_matrix_from_rows(columns[0], columns[1], columns[2], columns[3]), byColumns.transpose)
        XCTAssertEqual(simd_diagonal_matrix(SIMD3<Float>(1, 2, 3)), simd_float3x3(diagonal: SIMD3(1, 2, 3)))
    }

    func testSubscripts() {
        var matrix = a4
        XCTAssertEqual(matrix[1], SIMD4(-1, 4, 2, 0))
        XCTAssertEqual(matrix[2, 3], 2)
        XCTAssertEqual(matrix[3][1], 7)
        matrix[3, 2] = 9
        XCTAssertEqual(matrix.columns.3.z, 9)
        matrix[0] = SIMD4(repeating: 1)
        XCTAssertEqual(matrix.columns.0, SIMD4(1, 1, 1, 1))
        matrix.columns.3.z = 5
        XCTAssertEqual(matrix[3, 2], 5)
        // Row-major export, as apps write it: element (row, column).
        let rows = (0..<16).map { a4[$0 % 4][$0 / 4] }
        XCTAssertEqual(Array(rows[0..<4]), [2, -1, 5, 0])
    }

    func testTranspose() {
        XCTAssertEqual(a4.transpose.columns.0, SIMD4(2, -1, 5, 0))
        XCTAssertEqual(a4.transpose.transpose, a4)
        XCTAssertEqual(simd_transpose(a3).columns.2, SIMD3(1, 2, -3))
        XCTAssertEqual(simd_transpose(a2), simd_double2x2(columns: (SIMD2(2, -1), SIMD2(1, 4))))
    }

    func testDeterminant() {
        XCTAssertEqual(a2.determinant, 9)
        XCTAssertEqual(a3.determinant, -49)
        XCTAssertEqual(simd_determinant(matrix_identity_double4x4), 1)
        XCTAssertEqual(simd_double4x4(diagonal: SIMD4(2, 3, 4, 5)).determinant, 120)
        // Expansion along the first column, using the 3×3 determinant.
        func minor(_ skipRow: Int) -> Double {
            let rows = (0..<4).filter { $0 != skipRow }
            return simd_double3x3(columns: (
                SIMD3(a4[1][rows[0]], a4[1][rows[1]], a4[1][rows[2]]),
                SIMD3(a4[2][rows[0]], a4[2][rows[1]], a4[2][rows[2]]),
                SIMD3(a4[3][rows[0]], a4[3][rows[1]], a4[3][rows[2]]))).determinant
        }
        let expected = a4[0][0] * minor(0) - a4[0][1] * minor(1) + a4[0][2] * minor(2) - a4[0][3] * minor(3)
        XCTAssertEqual(a4.determinant, expected, accuracy: 1e-9)
        XCTAssertEqual(a4.transpose.determinant, expected, accuracy: 1e-9)
    }

    func testInverse() {
        XCTAssertTrue(simd_almost_equal_elements(a2 * a2.inverse, matrix_identity_double2x2, 1e-12))
        XCTAssertTrue(simd_almost_equal_elements(a3 * a3.inverse, matrix_identity_double3x3, 1e-12))
        XCTAssertTrue(simd_almost_equal_elements(a3.inverse * a3, matrix_identity_double3x3, 1e-12))
        XCTAssertTrue(simd_almost_equal_elements(a4 * a4.inverse, matrix_identity_double4x4, 1e-12))
        XCTAssertTrue(simd_almost_equal_elements(simd_inverse(a4) * a4, matrix_identity_double4x4, 1e-12))
        XCTAssertEqual(matrix_identity_double4x4.inverse, matrix_identity_double4x4)
        XCTAssertEqual(simd_double2x2(diagonal: SIMD2(2, 4)).inverse, simd_double2x2(diagonal: SIMD2(0.5, 0.25)))

        let f = simd_float4x4(columns: (SIMD4(2, 0, 1, 3), SIMD4(-1, 4, 2, 0), SIMD4(5, 1, -3, 2), SIMD4(0, 7, 1, 1)))
        XCTAssertTrue(simd_almost_equal_elements(f * f.inverse, matrix_identity_float4x4, 1e-5))

        // A rigid transform inverts to the transposed rotation and the
        // rotated, negated translation.
        let rigid = simd_double4x4(columns: (SIMD4(0, 1, 0, 0), SIMD4(-1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(3, 4, 5, 1)))
        let inverse = rigid.inverse
        XCTAssertEqual(inverse.columns.0, SIMD4(0, -1, 0, 0))
        XCTAssertEqual(inverse.columns.3, SIMD4(-4, 3, -5, 1))
        // Usable as a function value, as in `optional.map(simd_inverse)`.
        let mapped = Optional(rigid).map(simd_inverse)
        XCTAssertEqual(mapped, inverse)
    }

    func testMatrixTimesVector() {
        let translate = simd_double4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(10, 20, 30, 1)))
        XCTAssertEqual(translate * SIMD4(1, 2, 3, 1), SIMD4(11, 22, 33, 1))
        XCTAssertEqual(translate * SIMD4(1, 2, 3, 0), SIMD4(1, 2, 3, 0))
        XCTAssertEqual(a3 * SIMD3(1, 2, 3), SIMD3(15, 11, -4))
        XCTAssertEqual(a2 * SIMD2(1, 2), SIMD2(0, 9))
        XCTAssertEqual(simd_mul(a3, SIMD3(1, 0, 0)), a3.columns.0)
    }

    func testVectorTimesMatrix() {
        let v = SIMD4<Double>(1, 2, 3, 4)
        XCTAssertEqual(v * a4, a4.transpose * v)
        XCTAssertEqual(SIMD3<Double>(1, 2, 3) * a3, a3.transpose * SIMD3(1, 2, 3))
        XCTAssertEqual(simd_mul(SIMD2<Double>(1, 2), a2), a2.transpose * SIMD2(1, 2))
    }

    func testMatrixTimesMatrix() {
        XCTAssertEqual(a4 * matrix_identity_double4x4, a4)
        XCTAssertEqual(matrix_identity_double4x4 * a4, a4)
        let b = simd_double2x2(columns: (SIMD2(0, 1), SIMD2(1, 0)))
        // Multiplying on the right by a column swap swaps the columns.
        XCTAssertEqual(a2 * b, simd_double2x2(columns: (a2.columns.1, a2.columns.0)))
        // The product applies the right-hand matrix first.
        let v = SIMD4<Double>(1, -2, 3, 1)
        XCTAssertEqual((a4 * a4.transpose) * v, a4 * (a4.transpose * v))
        XCTAssertEqual(simd_mul(a3, a3), a3 * a3)
        var product = a3
        product *= a3
        XCTAssertEqual(product, a3 * a3)
    }

    func testScalarAndSums() {
        XCTAssertEqual((2 * a2).columns.1, SIMD2(-2, 8))
        XCTAssertEqual(a2 * 2, 2 * a2)
        XCTAssertEqual(a3 + a3, 2 * a3)
        XCTAssertEqual(a4 - a4, simd_double4x4())
        XCTAssertEqual(-a2, a2 * -1)
        XCTAssertEqual(simd_add(a2, a2), simd_mul(2, a2))
        XCTAssertEqual(simd_sub(a2, a2), simd_double2x2())
        XCTAssertEqual(simd_linear_combination(2, a3, -1, a3), a3)
        var sum = a4
        sum += a4
        sum -= a4
        sum *= 3
        XCTAssertEqual(sum, 3 * a4)
    }

    func testEqualityAndDescription() {
        XCTAssertTrue(simd_equal(a4, a4))
        XCTAssertNotEqual(a4, a4.transpose)
        XCTAssertFalse(simd_almost_equal_elements(a3, a3.transpose, 0.5))
        XCTAssertEqual(simd_float2x2(columns: (SIMD2(1, 2), SIMD2(3, 4))).debugDescription,
                       "simd_float2x2([[1.0, 2.0], [3.0, 4.0]])")
    }

    func testConversionBetweenPrecisions() {
        // Apps narrow a double matrix column by column.
        let narrowed = simd_float4x4(columns: (SIMD4<Float>(a4.columns.0), SIMD4<Float>(a4.columns.1),
                                               SIMD4<Float>(a4.columns.2), SIMD4<Float>(a4.columns.3)))
        XCTAssertEqual(narrowed[2, 0], 5)
        XCTAssertEqual(SIMD4<Double>(narrowed * SIMD4<Float>(1, 0, 0, 0)), a4.columns.0)
    }
}
