import XCTest
@testable import WSUSceneKit

/// Shader modifiers on materials and on geometries, with their arguments.
///
/// Orthographic camera, half-height 1, 64 × 64 pixels: 32 pixels per unit,
/// the origin at pixel (32, 32). A quad of side 0.5 at the origin covers
/// pixels 24 to 39 each way.
final class RenderModifierTests: RenderTestCase {
    private func centre(_ renderer: SCNRenderer, x: Int = 32, y: Int = 32) -> [UInt8] {
        let target = target()
        render(renderer, into: target)
        return rgba(bytes(target.readable), x, y, width: 64)
    }

    func testAFragmentModifierWritesAColorFromAFloat4ArgumentChangedBetweenFrames() {
        let (scene, _, renderer) = scene()
        let material = constant(1, 0, 0)
        material.shaderModifiers = [.fragment: """
        #pragma arguments
        float4 tint;
        #pragma body
        _output.color = tint;
        """]
        material.setValue(NSValue(scnVector4: SCNVector4(0, 1, 0, 1)), forKey: "tint")
        add(quad(size: 0.5), material, to: scene)
        // The colour is linear; (0, 1, 0, 1) encodes to the same bytes.
        XCTAssertEqual(centre(renderer), [0, 255, 0, 255])
        material.setValue(NSValue(scnVector4: SCNVector4(0, 0, 1, 1)), forKey: "tint")
        XCTAssertEqual(centre(renderer), [0, 0, 255, 255])
        // A modifier changed on the live material takes effect on the next frame.
        material.shaderModifiers = [.fragment: "_output.color = float4(1.0, 1.0, 0.0, 1.0);"]
        XCTAssertEqual(centre(renderer), [255, 255, 0, 255])
        material.shaderModifiers = nil
        XCTAssertEqual(centre(renderer), [255, 0, 0, 255])
    }

    func testAGeometryModifierMovesVerticesOnAMaterialAndOnAGeometry() {
        let modifier = """
        #pragma arguments
        float shift;
        #pragma body
        _geometry.position.x += shift;
        """
        for onGeometry in [false, true] {
            let (scene, _, renderer) = scene()
            let geometry = quad(size: 0.5)
            let material = constant(1, 0, 0)
            let shift = NSNumber(value: 0.5)
            if onGeometry {
                geometry.shaderModifiers = [.geometry: modifier]
                geometry.setValue(shift, forKey: "shift")
            } else {
                material.shaderModifiers = [.geometry: modifier]
                material.setValue(shift, forKey: "shift")
            }
            add(geometry, material, to: scene)
            // Half a unit is 16 pixels: the quad now covers pixels 40 to 55.
            XCTAssertEqual(centre(renderer, x: 32), [0, 0, 0, 0], "on the geometry: \(onGeometry)")
            XCTAssertEqual(centre(renderer, x: 48), [255, 0, 0, 255], "on the geometry: \(onGeometry)")
        }
    }

    func testASurfaceModifierAndVaryingsFromTheGeometryToTheFragment() {
        let (scene, _, renderer) = scene()
        let geometry = quad(size: 0.5)
        geometry.shaderModifiers = [
            .geometry: """
            #pragma varyings
            float4 testTint;
            #pragma body
            out.testTint = float4(0.0, 0.0, 1.0, 1.0);
            """,
            .fragment: """
            #pragma body
            _output.color = in.testTint;
            """,
        ]
        add(geometry, constant(1, 0, 0), to: scene)
        XCTAssertEqual(centre(renderer), [0, 0, 255, 255])

        let (surfaceScene, _, surfaceRenderer) = self.scene()
        let material = constant(1, 0, 0)
        material.shaderModifiers = [.surface: "_surface.diffuse = float4(0.0, 1.0, 0.0, 1.0);"]
        add(quad(size: 0.5), material, to: surfaceScene)
        XCTAssertEqual(centre(surfaceRenderer), [0, 255, 0, 255])
    }

    func testTheSameModifierOnManyMaterialsCompilesOnce() {
        let resources = SceneRenderResources.shared(for: device)
        // A text no other test uses, so that nothing has compiled it yet.
        let unique = Int.random(in: 1..<1_000_000_000)
        let modifier = "#pragma body\nfloat testUnique = \(unique).0;\n_output.color.a = _output.color.a + testUnique * 0.0;"
        let (scene, _, renderer) = scene()
        for index in 0..<5 {
            let material = constant(1, 0, 0)
            material.shaderModifiers = [.fragment: modifier]
            add(quad(size: 0.1, x: -0.8 + 0.3 * Float(index)), material, to: scene)
        }
        let before = resources.builtCounts
        _ = centre(renderer)
        let after = resources.builtCounts
        XCTAssertEqual(after.libraries - before.libraries, 1)
        XCTAssertEqual(after.compiledPrograms - before.compiledPrograms, 1)
        // A second frame builds nothing.
        _ = centre(renderer)
        XCTAssertEqual(resources.builtCounts, after)
    }

    func testAnArgumentWithNoValueReadsAsZero() {
        let (scene, _, renderer) = scene()
        let material = constant(1, 0, 0)
        material.shaderModifiers = [.fragment: """
        #pragma arguments
        float4 unset;
        #pragma body
        _output.color = unset + float4(0.0, 0.0, 0.0, 1.0);
        """]
        add(quad(size: 0.5), material, to: scene)
        XCTAssertEqual(centre(renderer), [0, 0, 0, 255])
    }

    /// A copy of a material draws as the material does: its modifiers read
    /// the arguments' values set on the original (LAD's captures copy every
    /// material of the scene and draw the copies).
    func testACopiedMaterialDrawsWithTheArgumentsOfTheOriginal() throws {
        let (scene, _, renderer) = scene()
        let material = constant(1, 0, 0)
        material.shaderModifiers = [.fragment: """
        #pragma arguments
        float level;
        #pragma body
        _output.color = float4(0.0, level, 0.0, 1.0);
        """]
        material.setValue(NSNumber(value: 1), forKey: "level")
        let copy = try XCTUnwrap(material.copy() as? SCNMaterial)
        add(quad(size: 0.5), copy, to: scene)
        XCTAssertEqual(centre(renderer), [0, 255, 0, 255])
        // From then on the copy's values are its own.
        material.setValue(NSNumber(value: 0), forKey: "level")
        XCTAssertEqual(centre(renderer), [0, 255, 0, 255])
        copy.setValue(NSNumber(value: 0), forKey: "level")
        XCTAssertEqual(centre(renderer), [0, 0, 0, 255])
    }
}
