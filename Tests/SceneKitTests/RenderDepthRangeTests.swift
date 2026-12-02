import XCTest
@testable import WSUSceneKit

/// `automaticallyAdjustsZRange` for a scene with no depth of its own: a flat
/// surface seen face-on.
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
            for lift: Float in [2e-5, 1e-4, 5e-4] {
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
        // The plane is at depth 10; the planes enclose it with room to spare
        // of a hundredth of a percent of its distance on each side.
        XCTAssertLessThanOrEqual(viewpoint.zNear, 10 - 0.9e-3)
        XCTAssertGreaterThanOrEqual(viewpoint.zFar, 10 + 0.9e-3)
        // A scene with depth of its own keeps 1% of its span to spare.
        add(quad(size: 1, z: -2), constant(1, 0, 0), to: scene)
        let deep = renderer._viewpoint(of: camera, fitsDepthToScene: true)
        XCTAssertEqual(deep.zNear, 9.98, accuracy: 1e-9)
        XCTAssertEqual(deep.zFar, 12.02, accuracy: 1e-9)
    }
}
