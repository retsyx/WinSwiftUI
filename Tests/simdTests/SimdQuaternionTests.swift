import XCTest
import WSUsimd

final class SimdQuaternionTests: XCTestCase {
    private func assertEqual(_ a: SIMD3<Double>, _ b: SIMD3<Double>, accuracy: Double = 1e-12,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThanOrEqual(simd_distance(a, b), accuracy, "\(a) is not \(b)", file: file, line: line)
    }

    private func assertSameRotation(_ a: simd_quatd, _ b: simd_quatd, accuracy: Double = 1e-12,
                                    file: StaticString = #filePath, line: UInt = #line) {
        // q and -q are the same rotation.
        let distance = min(simd_length(a.vector - b.vector), simd_length(a.vector + b.vector))
        XCTAssertLessThanOrEqual(distance, accuracy, "\(a) is not \(b)", file: file, line: line)
    }

    func testComponents() {
        var q = simd_quatd(ix: 1, iy: 2, iz: 3, r: 4)
        XCTAssertEqual(q.vector, SIMD4(1, 2, 3, 4))
        XCTAssertEqual(q.real, 4)
        XCTAssertEqual(q.imag, SIMD3(1, 2, 3))
        XCTAssertEqual(simd_quatd(real: 4, imag: SIMD3(1, 2, 3)), q)
        XCTAssertEqual(simd_quatd(vector: SIMD4(1, 2, 3, 4)), q)
        XCTAssertEqual(simd_quaternion(1.0, 2.0, 3.0, 4.0), q)
        q.real = 0
        q.imag = SIMD3(0, 0, 1)
        XCTAssertEqual(q.vector, SIMD4(0, 0, 1, 0))
        XCTAssertEqual(simd_quatd().vector, .zero)
        XCTAssertEqual(simd_real(q), 0)
        XCTAssertEqual(simd_imag(q), SIMD3(0, 0, 1))
    }

    func testAngleAxis() {
        let q = simd_quatd(angle: .pi / 2, axis: SIMD3(0, 0, 1))
        XCTAssertEqual(q.real, cos(.pi / 4), accuracy: 1e-15)
        XCTAssertEqual(q.imag.z, sin(.pi / 4), accuracy: 1e-15)
        XCTAssertEqual(q.angle, .pi / 2, accuracy: 1e-15)
        assertEqual(q.axis, SIMD3(0, 0, 1))
        XCTAssertEqual(q.length, 1, accuracy: 1e-15)
        XCTAssertEqual(simd_angle(q), q.angle)
        XCTAssertEqual(simd_axis(q), q.axis)
    }

    func testAct() {
        let quarterTurn = simd_quatd(angle: .pi / 2, axis: SIMD3(0, 0, 1))
        assertEqual(quarterTurn.act(SIMD3(1, 0, 0)), SIMD3(0, 1, 0))
        assertEqual(quarterTurn.act(SIMD3(0, 1, 0)), SIMD3(-1, 0, 0))
        assertEqual(simd_act(quarterTurn, SIMD3(0, 0, 5)), SIMD3(0, 0, 5))
        let about = simd_quatd(angle: 2 * .pi / 3, axis: simd_normalize(SIMD3(1, 1, 1)))
        assertEqual(about.act(SIMD3(1, 0, 0)), SIMD3(0, 1, 0))
        assertEqual(about.act(SIMD3(0, 1, 0)), SIMD3(0, 0, 1))

        let f = simd_quatf(angle: .pi, axis: SIMD3(0, 1, 0))
        XCTAssertLessThan(simd_distance(f.act(SIMD3(1, 0, 0)), SIMD3(-1, 0, 0)), 1e-6)
    }

    func testProductComposesRightToLeft() {
        let aboutZ = simd_quatd(angle: .pi / 2, axis: SIMD3(0, 0, 1))
        let aboutX = simd_quatd(angle: .pi / 2, axis: SIMD3(1, 0, 0))
        // x → (about Z) y → (about X) z
        assertEqual((aboutX * aboutZ).act(SIMD3(1, 0, 0)), SIMD3(0, 0, 1))
        assertEqual(simd_mul(aboutX, aboutZ).act(SIMD3(1, 0, 0)), aboutX.act(aboutZ.act(SIMD3(1, 0, 0))))
        // The Hamilton relations.
        let i = simd_quatd(ix: 1, iy: 0, iz: 0, r: 0), j = simd_quatd(ix: 0, iy: 1, iz: 0, r: 0)
        let k = simd_quatd(ix: 0, iy: 0, iz: 1, r: 0)
        XCTAssertEqual(i * j, k)
        XCTAssertEqual(j * i, -k)
        XCTAssertEqual(i * i, simd_quatd(ix: 0, iy: 0, iz: 0, r: -1))
    }

    func testInverseConjugateNormalize() {
        let q = simd_quatd(ix: 1, iy: -2, iz: 3, r: 4)
        XCTAssertEqual(q.conjugate.vector, SIMD4(-1, 2, -3, 4))
        XCTAssertEqual(simd_conjugate(q), q.conjugate)
        let identity = q * q.inverse
        XCTAssertEqual(identity.real, 1, accuracy: 1e-15)
        XCTAssertLessThan(simd_length(identity.imag), 1e-15)
        XCTAssertEqual(q.normalized.length, 1, accuracy: 1e-15)
        XCTAssertEqual(simd_normalize(q), q.normalized)
        XCTAssertEqual(simd_inverse(q), q.inverse)
        XCTAssertEqual(simd_length(q), 30.0.squareRoot(), accuracy: 1e-15)
        XCTAssertEqual(simd_dot(q, q), 30)
        let quotient = q / q
        XCTAssertEqual(quotient.real, 1, accuracy: 1e-15)
    }

    func testArithmetic() {
        let p = simd_quatd(ix: 1, iy: 2, iz: 3, r: 4), q = simd_quatd(ix: 4, iy: 3, iz: 2, r: 1)
        XCTAssertEqual((p + q).vector, SIMD4(repeating: 5))
        XCTAssertEqual((p - q).vector, SIMD4(-3, -1, 1, 3))
        XCTAssertEqual((2 * p).vector, SIMD4(2, 4, 6, 8))
        XCTAssertEqual((p * 2).vector, SIMD4(2, 4, 6, 8))
        XCTAssertEqual((p / 2).vector, SIMD4(0.5, 1, 1.5, 2))
        XCTAssertEqual(simd_negate(p).vector, SIMD4(-1, -2, -3, -4))
        XCTAssertEqual(simd_add(p, q), p + q)
        XCTAssertEqual(simd_sub(p, q), p - q)
    }

    func testMatrixFromQuaternion() {
        let q = simd_quatd(angle: .pi / 2, axis: SIMD3(0, 0, 1))
        let m3 = simd_double3x3(q)
        assertEqual(m3.columns.0, SIMD3(0, 1, 0))
        assertEqual(m3.columns.1, SIMD3(-1, 0, 0))
        assertEqual(m3.columns.2, SIMD3(0, 0, 1))
        let m4 = simd_double4x4(q)
        XCTAssertEqual(m4.columns.3, SIMD4(0, 0, 0, 1))
        XCTAssertEqual(m4.columns.0.w, 0)
        assertEqual(SIMD3(m4.columns.0.x, m4.columns.0.y, m4.columns.0.z), SIMD3(0, 1, 0))
        XCTAssertEqual(simd_matrix4x4(q), m4)
        XCTAssertEqual(simd_matrix3x3(q), m3)
        // The matrix and the quaternion act alike.
        let v = SIMD3<Double>(0.3, -1.2, 2.5)
        let r = simd_quatd(angle: 1.1, axis: simd_normalize(SIMD3(2, -1, 0.5)))
        assertEqual(simd_double3x3(r) * v, r.act(v))
    }

    func testQuaternionFromMatrixRoundTrips() {
        // One rotation for each branch of the conversion: a small angle, and
        // half turns about each axis, where the trace is negative.
        let rotations = [
            simd_quatd(angle: 0.3, axis: simd_normalize(SIMD3(1, 2, 3))),
            simd_quatd(angle: .pi - 0.01, axis: SIMD3(1, 0, 0)),
            simd_quatd(angle: .pi - 0.01, axis: SIMD3(0, 1, 0)),
            simd_quatd(angle: .pi - 0.01, axis: SIMD3(0, 0, 1)),
            simd_quatd(angle: 2.9, axis: simd_normalize(SIMD3(-1, 0.2, 0.4))),
            simd_quatd(angle: 0, axis: SIMD3(0, 0, 1)),
        ]
        for rotation in rotations {
            assertSameRotation(simd_quatd(simd_double3x3(rotation)), rotation)
            assertSameRotation(simd_quatd(simd_double4x4(rotation)), rotation)
            assertSameRotation(simd_quaternion(simd_double4x4(rotation)), rotation)
        }
        XCTAssertEqual(simd_quatd(matrix_identity_double4x4), simd_quatd(ix: 0, iy: 0, iz: 0, r: 1))

        // The rotation error of a pose, read as apps do.
        let expected = simd_double4x4(simd_quatd(angle: 0.25, axis: SIMD3(0, 0, 1)))
        var translated = expected
        translated.columns.3 = SIMD4(1, 2, 3, 1)
        let error = simd_quatd(translated)
        XCTAssertEqual(2 * atan2(simd_length(error.imag), error.real), 0.25, accuracy: 1e-12)
    }

    func testFromTo() {
        let x = SIMD3<Double>(1, 0, 0), y = SIMD3<Double>(0, 1, 0)
        assertEqual(simd_quatd(from: x, to: y).act(x), y)
        assertSameRotation(simd_quatd(from: x, to: y), simd_quatd(angle: .pi / 2, axis: SIMD3(0, 0, 1)))
        XCTAssertEqual(simd_quatd(from: x, to: x), simd_quatd(ix: 0, iy: 0, iz: 0, r: 1))
        // More than a right angle apart.
        let far = simd_normalize(SIMD3<Double>(-1, 0.1, 0))
        assertEqual(simd_quatd(from: x, to: far).act(x), far)
        // Opposite vectors: any half turn about a perpendicular axis.
        let flip = simd_quatd(from: x, to: -x)
        assertEqual(flip.act(x), -x)
        XCTAssertEqual(flip.length, 1, accuracy: 1e-15)
        assertEqual(simd_quaternion(y, x).act(y), x)
    }

    func testSlerp() {
        let start = simd_quatd(angle: 0, axis: SIMD3(0, 0, 1))
        let end = simd_quatd(angle: .pi / 2, axis: SIMD3(0, 0, 1))
        assertSameRotation(simd_slerp(start, end, 0), start)
        assertSameRotation(simd_slerp(start, end, 1), end)
        assertSameRotation(simd_slerp(start, end, 0.5), simd_quatd(angle: .pi / 4, axis: SIMD3(0, 0, 1)))
        // The shorter arc is taken whichever sign the end has.
        assertSameRotation(simd_slerp(start, -end, 0.5), simd_quatd(angle: .pi / 4, axis: SIMD3(0, 0, 1)))
        assertSameRotation(simd_slerp_longest(start, end, 0.5), simd_quatd(angle: -3 * .pi / 4, axis: SIMD3(0, 0, 1)))
        assertSameRotation(simd_slerp(start, start, 0.3), start)
    }

    func testFloatQuaternionMatchesDouble() {
        let d = simd_quatd(angle: 0.7, axis: simd_normalize(SIMD3(1, -2, 0.5)))
        let f = simd_quatf(angle: 0.7, axis: simd_normalize(SIMD3(1, -2, 0.5)))
        XCTAssertLessThan(simd_length(SIMD4<Double>(f.vector) - d.vector), 1e-6)
        let rotated = simd_float4x4(f) * SIMD4<Float>(1, 2, 3, 1)
        let expected = d.act(SIMD3(1, 2, 3))
        XCTAssertLessThan(simd_distance(SIMD3<Double>(Double(rotated.x), Double(rotated.y), Double(rotated.z)), expected), 1e-5)
        XCTAssertLessThan(simd_length(simd_quatf(simd_float3x3(f)).vector - f.vector), 1e-6)
    }
}
