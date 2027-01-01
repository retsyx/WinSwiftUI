import XCTest
@testable import WSUSceneKit

/// `automaticallyAdjustsZRange`, above all for a scene with no depth of its
/// own: a flat surface seen face-on.
///
/// The camera is at z = 10 looking down negative z, 64 × 64 pixels. A red
/// square of side 1 lies in the plane z = 0 and a smaller green one in the
/// same plane is drawn after it, its vertices moved toward the camera by a
/// geometry modifier by `lift`, as an app draws outlines just in front of
/// the faces they lie on (LAD's edges move by 2e-6 of their distance).
final class RenderDepthRangeTests: RenderTestCase {
    private func centre(orthographic: Bool, lift: Float) -> [UInt8] {
        let (scene, camera, renderer) = scene(orthographicScale: orthographic ? 1 : nil, fieldOfView: 30)
        camera.camera!.automaticallyAdjustsZRange = true
        add(quad(size: 1), constant(1, 0, 0), to: scene)
        let outline = constant(0, 1, 0)
        outline.shaderModifiers = [.geometry: """
        #pragma arguments
        float lift;
        #pragma body
        _geometry.position.z += lift;
        """]
        outline.setValue(NSNumber(value: lift), forKey: "lift")
        add(quad(size: 0.5), outline, to: scene).renderingOrder = 1
        let target = target()
        render(renderer, into: target)
        return rgba(bytes(target.readable), 32, 32, width: 64)
    }

    func testSomethingDrawnJustInFrontOfAFlatSceneIsNeitherClippedNorHidden() {
        for orthographic in [true, false] {
            for lift: Float in [2e-5, 1e-4, 5e-4, 0.6] {
                XCTAssertEqual(centre(orthographic: orthographic, lift: lift), [0, 255, 0, 255],
                               "orthographic \(orthographic), \(lift) in front of the plane")
            }
        }
    }

    func testTheFittedPlanesOfAFlatSceneLeaveRoomInDepth() {
        let (scene, camera, renderer) = scene(orthographicScale: 1)
        camera.camera!.automaticallyAdjustsZRange = true
        add(quad(size: 1), constant(1, 0, 0), to: scene)
        let viewpoint = renderer._viewpoint(of: camera, fitsDepthToScene: true)
        // The plane is at depth 10; before and behind it there is as much
        // room as from its middle to its corners, and 2% more.
        let corner = 0.5.squareRoot() * 1.02
        XCTAssertEqual(viewpoint.zNear, 10 - corner, accuracy: 1e-9)
        XCTAssertEqual(viewpoint.zFar, 10 + corner, accuracy: 1e-9)
        // The planes of a scene with depth of its own: the middle is at depth
        // 11, and the corners are as far from it as half of (1, 1, 2) is long.
        add(quad(size: 1, z: -2), constant(1, 0, 0), to: scene)
        for turn in [Float(0), 0.7, 1.5] {
            // Turned about the middle, the camera keeps its planes.
            camera.simdOrientation = simd_quatf(angle: turn, axis: SIMD3(0, 1, 0))
            camera.simdPosition = SIMD3(0, 0, -1) + camera.simdOrientation.act(SIMD3(0, 0, 11))
            let deep = renderer._viewpoint(of: camera, fitsDepthToScene: true)
            XCTAssertEqual(deep.zNear, 11 - 1.5.squareRoot() * 1.02, accuracy: 1e-5)
            XCTAssertEqual(deep.zFar, 11 + 1.5.squareRoot() * 1.02, accuracy: 1e-5)
        }
    }
}
