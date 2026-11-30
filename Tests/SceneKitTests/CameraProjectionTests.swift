import XCTest
@testable import WSUSceneKit

/// Cameras' projection matrices against the formulas in SCNProjection.swift,
/// with the numbers worked out by hand.
final class CameraProjectionTests: XCTestCase {
    private func clip(_ matrix: SCNMatrix4, _ point: SIMD3<Double>) -> SIMD4<Double> {
        simd_double4x4(matrix) * SIMD4(point, 1)
    }

    private func ndc(_ matrix: SCNMatrix4, _ point: SIMD3<Double>) -> SIMD3<Double> {
        let c = clip(matrix, point)
        return SIMD3(c.x, c.y, c.z) / c.w
    }

    private func assertEqual(_ a: SIMD3<Double>, _ b: SIMD3<Double>, accuracy: Double = 1e-9,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThanOrEqual(simd_distance(a, b), accuracy, "\(a) is not \(b)", file: file, line: line)
    }

    func testPerspectiveMatrixMatchesTheFormula() {
        // The default camera: 60 degrees vertically, planes at 1 and 100. A
        // viewport twice as wide as high.
        // tan(30°) = 0.5773503, so sy = 1 / tan(30°) = 1.7320508 and
        // sx = sy / 2 = 0.8660254.
        // m33 = (f + n) / (n - f) = 101 / -99 = -1.0202020,
        // m43 = 2fn / (n - f) = 200 / -99 = -2.0202020, m34 = -1, m44 = 0.
        let camera = SCNCamera()
        let m = camera.projectionTransform(withViewportSize: CGSize(width: 200, height: 100))
        XCTAssertEqual(Double(m.m11), 0.8660254, accuracy: 1e-7)
        XCTAssertEqual(Double(m.m22), 1.7320508, accuracy: 1e-7)
        XCTAssertEqual(Double(m.m33), -1.0202020, accuracy: 1e-7)
        XCTAssertEqual(Double(m.m34), -1)
        XCTAssertEqual(Double(m.m43), -2.0202020, accuracy: 1e-7)
        XCTAssertEqual(Double(m.m44), 0)
        for value in [m.m12, m.m13, m.m14, m.m21, m.m23, m.m24, m.m31, m.m32, m.m41, m.m42] {
            XCTAssertEqual(value, 0)
        }

        // On the axis at the near plane, z/w = -1; at the far plane, +1.
        assertEqual(ndc(m, SIMD3(0, 0, -1)), SIMD3(0, 0, -1))
        assertEqual(ndc(m, SIMD3(0, 0, -100)), SIMD3(0, 0, 1))
        // Ten units ahead the view reaches tan(30°)·10 = 5.7735027 up and
        // twice that, 11.5470054, to the side: the edges of clip space.
        XCTAssertEqual(ndc(m, SIMD3(0, 5.7735027, -10)).y, 1, accuracy: 1e-7)
        XCTAssertEqual(ndc(m, SIMD3(-11.5470054, 0, -10)).x, -1, accuracy: 1e-7)
        // w is the distance in front of the camera.
        XCTAssertEqual(clip(m, SIMD3(3, 4, -10)).w, 10)
        // Depth is not linear: ten units away, z/w = 101/99 - 200/990 = 0.8181818.
        XCTAssertEqual(ndc(m, SIMD3(0, 0, -10)).z, 810.0 / 990, accuracy: 1e-12)
    }

    func testHorizontalFieldOfView() {
        // 90 degrees across a viewport twice as wide as high: tan(45°) = 1, so
        // sx = 1 and sy = 2. Ten units ahead the view reaches 10 to the side
        // and 5 up.
        let camera = SCNCamera()
        camera.projectionDirection = .horizontal
        camera.fieldOfView = 90
        let m = camera.projectionTransform(withViewportSize: CGSize(width: 200, height: 100))
        XCTAssertEqual(Double(m.m11), 1, accuracy: 1e-12)
        XCTAssertEqual(Double(m.m22), 2, accuracy: 1e-12)
        XCTAssertEqual(ndc(m, SIMD3(10, 0, -10)).x, 1, accuracy: 1e-12)
        XCTAssertEqual(ndc(m, SIMD3(0, 5, -10)).y, 1, accuracy: 1e-12)
    }

    func testOrthographicMatrixMatchesTheFormulaAndLADsExpectation() {
        // Scale 5 (half the height), a 960 × 640 viewport (ratio 1.5), planes
        // at 1 and 11: m11 = 1 / (5 · 1.5) = 0.1333333, m22 = 1 / 5 = 0.2,
        // m33 = 2 / (n - f) = -0.2, m43 = (f + n) / (n - f) = -1.2, m44 = 1.
        // LAD's CameraProjectionTests asserts m22 = 1 / scale and
        // m11 = 1 / (scale · 1.5) for this viewport.
        let camera = SCNCamera()
        camera.usesOrthographicProjection = true
        camera.orthographicScale = 5
        camera.zNear = 1
        camera.zFar = 11
        let m = camera.projectionTransform(withViewportSize: CGSize(width: 960, height: 640))
        XCTAssertEqual(Double(m.m11), 1 / 7.5, accuracy: 1e-12)
        XCTAssertEqual(Double(m.m22), 0.2, accuracy: 1e-12)
        XCTAssertEqual(Double(m.m33), -0.2, accuracy: 1e-12)
        XCTAssertEqual(Double(m.m43), -1.2, accuracy: 1e-12)
        XCTAssertEqual(Double(m.m34), 0)
        XCTAssertEqual(Double(m.m44), 1)
        // The corner of the view at the near plane, and the axis at the far one.
        assertEqual(ndc(m, SIMD3(7.5, -5, -1)), SIMD3(1, -1, -1), accuracy: 1e-12)
        assertEqual(ndc(m, SIMD3(0, 0, -11)), SIMD3(0, 0, 1), accuracy: 1e-12)
        // Sideways extent does not shrink with distance.
        XCTAssertEqual(ndc(m, SIMD3(7.5, 0, -6)).x, 1, accuracy: 1e-12)

        camera.projectionDirection = .horizontal
        let across = camera.projectionTransform(withViewportSize: CGSize(width: 960, height: 640))
        // Now 5 is half the width: m11 = 0.2 and m22 = 1.5 / 5 = 0.3.
        XCTAssertEqual(Double(across.m11), 0.2, accuracy: 1e-12)
        XCTAssertEqual(Double(across.m22), 0.3, accuracy: 1e-12)
    }

    func testThePropertyIsForASquareViewportAndAnAssignedMatrixWins() {
        let camera = SCNCamera()
        let square = camera.projectionTransform
        XCTAssertEqual(Double(square.m11), Double(square.m22), accuracy: 1e-12)
        XCTAssertTrue(SCNMatrix4EqualToMatrix4(square, camera.projectionTransform(withViewportSize: CGSize(width: 7, height: 7))))
        // A size without area is taken as square.
        XCTAssertTrue(SCNMatrix4EqualToMatrix4(square, camera.projectionTransform(withViewportSize: .zero)))

        var custom = SCNMatrix4Identity
        custom.m11 = 3
        custom.m43 = -0.5
        camera.projectionTransform = custom
        camera.fieldOfView = 10
        camera.usesOrthographicProjection = true
        XCTAssertTrue(SCNMatrix4EqualToMatrix4(camera.projectionTransform, custom))
        XCTAssertTrue(SCNMatrix4EqualToMatrix4(camera.projectionTransform(withViewportSize: CGSize(width: 300, height: 10)),
                                               custom))
        let copy = camera.copy() as? SCNCamera
        XCTAssertTrue(copy.map { SCNMatrix4EqualToMatrix4($0.projectionTransform, custom) } ?? false)
    }

    func testFocalLengthAndSensorHeightDefineTheFieldOfView() {
        let camera = SCNCamera()
        // Apple's defaults, which do not agree with each other.
        XCTAssertEqual(camera.fieldOfView, 60)
        XCTAssertEqual(camera.focalLength, 50)
        XCTAssertEqual(camera.sensorHeight, 24)
        // A 50 mm lens on a 24 mm sensor: 2·atan(24 / 100). atan(0.24) =
        // 0.24 - 0.24³/3 + 0.24⁵/5 - 0.24⁷/7 + ... = 0.2355450 radians,
        // 13.4957333 degrees; twice that is 26.9914666.
        camera.focalLength = 50
        XCTAssertEqual(Double(camera.fieldOfView), 26.9914666, accuracy: 1e-6)
        // 90 degrees on a 24 mm sensor needs 24 / (2·tan(45°)) = 12 mm.
        camera.fieldOfView = 90
        XCTAssertEqual(Double(camera.focalLength), 12, accuracy: 1e-9)
        // A 36 mm sensor behind the 12 mm lens: 2·atan(1.5) = 112.6198649 degrees.
        camera.sensorHeight = 36
        XCTAssertEqual(Double(camera.focalLength), 12, accuracy: 1e-9)
        XCTAssertEqual(Double(camera.fieldOfView), 112.6198649, accuracy: 1e-6)
        // The projection follows the field of view: m22 = 1 / tan(56.31°) = 1 / 1.5.
        XCTAssertEqual(Double(camera.projectionTransform.m22), 1 / 1.5, accuracy: 1e-9)
        let copy = camera.copy() as? SCNCamera
        XCTAssertEqual(copy?.focalLength, camera.focalLength)
        XCTAssertEqual(copy?.sensorHeight, 36)
        XCTAssertEqual(copy?.fieldOfView, camera.fieldOfView)
    }

    func testTheRenderersClipSpaceAndReverseDepth() {
        // Metal's depth runs from 0 at the near plane to 1 at the far one, or
        // the other way with reverse depth. x, y and w are untouched.
        let camera = SCNCamera()
        let projection = simd_double4x4(camera.projectionTransform)
        for (reversed, near, far) in [(false, 0.0, 1.0), (true, 1.0, 0.0)] {
            let metal = SceneProjection.clipSpaceProjection(projection, usesReverseZ: reversed)
            let atNear = metal * SIMD4(0, 0, -1, 1), atFar = metal * SIMD4(0, 0, -100, 1)
            XCTAssertEqual(atNear.z / atNear.w, near, accuracy: 1e-12)
            XCTAssertEqual(atFar.z / atFar.w, far, accuracy: 1e-12)
            let corner = metal * SIMD4(1, 2, -10, 1), gl = projection * SIMD4(1, 2, -10, 1)
            XCTAssertEqual(corner.x, gl.x)
            XCTAssertEqual(corner.y, gl.y)
            XCTAssertEqual(corner.w, gl.w)
        }
        // The orthographic case: 0 and 1 likewise.
        camera.usesOrthographicProjection = true
        let orthographic = SceneProjection.clipSpaceProjection(simd_double4x4(camera.projectionTransform), usesReverseZ: true)
        XCTAssertEqual((orthographic * SIMD4(0, 0, -1, 1)).z, 1, accuracy: 1e-12)
        XCTAssertEqual((orthographic * SIMD4(0, 0, -100, 1)).z, 0, accuracy: 1e-12)
    }
}
