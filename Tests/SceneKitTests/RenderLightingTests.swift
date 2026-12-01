import XCTest
@testable import WSUSceneKit

/// Lights and lighting models. A unit sphere at the origin, seen by an
/// orthographic camera of half-height 1.25 on 64 × 64 pixels of half floats:
/// 25.6 pixels per unit. Values are linear.
final class RenderLightingTests: RenderTestCase {
    private func sphereScene(_ configure: (SCNMaterial) -> Void) -> (SCNScene, SCNRenderer) {
        let (scene, _, renderer) = scene(orthographicScale: 1.25)
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = NSNumber(value: 1)
        material.metalness.contents = 0.0
        material.roughness.contents = 0.5
        configure(material)
        add(SCNSphere(radius: 1), material, to: scene)
        return (scene, renderer)
    }

    @discardableResult
    private func light(_ type: SCNLight.LightType, intensity: CGFloat = 1000, color: Any = NSColor.white,
                       in scene: SCNScene, configure: (SCNNode) -> Void = { _ in }) -> SCNNode {
        let node = SCNNode()
        node.light = SCNLight()
        node.light!.type = type
        node.light!.intensity = intensity
        node.light!.color = color
        configure(node)
        scene.rootNode.addChildNode(node)
        return node
    }

    /// The red channel of every pixel, rows from the top.
    private func image(_ renderer: SCNRenderer) -> [[Float]] {
        let target = target(.rgba16Float)
        render(renderer, into: target)
        let values = halves(target.readable, channels: 4)
        return (0..<64).map { y in (0..<64).map { x in values[(y * 64 + x) * 4] } }
    }

    func testAPhysicallyBasedSphereUnderOneDirectionalLight() {
        let (scene, renderer) = sphereScene { _ in }
        // The light shines along -x: from the right. Its node's -z axis,
        // turned a quarter about y, is -x.
        light(.directional, in: scene) { $0.simdOrientation = simd_quatf(angle: .pi / 2, axis: SIMD3(0, 1, 0)) }
        let pixels = image(renderer)
        // Pixel 32 + 25.6x shows x: x = 0.6 is pixel 47, x = -0.6 pixel 16.
        let lit = pixels[32][47], dark = pixels[32][16]
        XCTAssertGreaterThan(lit, 0.3, "facing the light")
        XCTAssertEqual(dark, 0, "facing away, with no other light")
        // Brighter towards the light along the middle row, from the dark side
        // to x = 0.65 (pixel 48). Beyond it the specular highlight, which
        // peaks where N is halfway between the light and the eye (x = 0.71),
        // fades about as fast as the diffuse term grows.
        for x in 20..<48 { XCTAssertGreaterThanOrEqual(pixels[32][x + 1] + 1e-3, pixels[32][x], "pixel \(x)") }
        // Symmetric about the light's axis, the x axis: row 31 - k mirrors
        // row 32 + k. Within 24 pixels of the centre, clear of the outline.
        for k in 0..<32 {
            for x in 0..<64 where pow(Double(x) - 31.5, 2) + pow(Double(k) + 0.5, 2) < 24 * 24 {
                XCTAssertEqual(pixels[31 - k][x], pixels[32 + k][x], accuracy: 0.02, "rows \(31 - k) and \(32 + k), column \(x)")
            }
        }
        // Within bounds. Where the normal faces the light head on, the
        // reflectance is (1 - F) for diffuse plus π·D·G·F/(4·N·L·N·V)·N·L for
        // specular: below 1.2 for a white surface at roughness 0.5.
        let brightest = pixels.flatMap { $0 }.max()!
        XCTAssertGreaterThan(brightest, 0.5)
        XCTAssertLessThan(brightest, 1.2)
    }

    func testAmbientLightLightsEverySideAlike() {
        let (scene, renderer) = sphereScene { _ in }
        light(.ambient, intensity: 500, in: scene)
        let pixels = image(renderer)
        // 0.5 × (diffuse 1 × (1 - metalness 0) + F0 0.04) = 0.52, everywhere.
        for (x, y) in [(32, 32), (16, 32), (47, 32), (32, 16), (25, 40)] {
            XCTAssertEqual(pixels[y][x], 0.52, accuracy: 0.002, "pixel (\(x), \(y))")
        }
        XCTAssertEqual(pixels[2][2], 0, "outside the sphere")
    }

    func testAMetalSphereIsDarkerInDiffuseAndAColoredLightTintsIt() {
        let (scene, renderer) = sphereScene { $0.metalness.contents = 1.0 }
        light(.directional, color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), in: scene)
        let target = target(.rgba16Float)
        render(renderer, into: target)
        let values = halves(target.readable, channels: 4)
        let centre = (32 * 64 + 32) * 4
        // The light shines down -z, straight at the camera's side of the
        // sphere: a red light gives red only.
        XCTAssertGreaterThan(values[centre], 0.1)
        XCTAssertEqual(values[centre + 1], 0)
        XCTAssertEqual(values[centre + 2], 0)
    }

    func testAnOmniLightFadesWithDistance() {
        let (scene, renderer) = sphereScene { _ in }
        light(.omni, in: scene) {
            $0.simdPosition = SIMD3(0, 0, 3)
            $0.light!.attenuationStartDistance = 1
            $0.light!.attenuationEndDistance = 2.5
            $0.light!.attenuationFalloffExponent = 1
        }
        let pixels = image(renderer)
        // The sphere's nearest point (0, 0, 1) is 2 from the light: linear
        // falloff (2.5 - 2) / (2.5 - 1) = 1/3. Points further out are dimmer,
        // and those at 2.5 or more get nothing.
        XCTAssertGreaterThan(pixels[32][32], 0.2)
        XCTAssertLessThan(pixels[32][32], 0.45)
        XCTAssertLessThan(pixels[32][50], pixels[32][32])
        XCTAssertEqual(pixels[32][57], 0, "x = 0.98: about 3.1 from the light")
    }

    func testALightReachesOnlyNodesSharingItsCategory() {
        let (scene, renderer) = sphereScene { _ in }
        let ambient = light(.ambient, intensity: 500, in: scene)
        ambient.light!.categoryBitMask = 2
        XCTAssertEqual(image(renderer)[32][32], 0, "the sphere's category is 1")
        ambient.light!.categoryBitMask = 3
        XCTAssertEqual(image(renderer)[32][32], 0.52, accuracy: 0.002)
    }

    func testConstantIgnoresLightsAndTheClassicModelsLightDiffuse() {
        for model in [SCNMaterial.LightingModel.constant, .lambert, .blinn, .phong] {
            let (scene, renderer) = sphereScene {
                $0.lightingModel = model
                $0.diffuse.contents = NSNumber(value: 0.5)
            }
            light(.directional, in: scene)
            let pixels = image(renderer)
            // Pixel 54 shows x = 0.88, where N·L = z = 0.48.
            switch model {
            case .constant:
                XCTAssertEqual(pixels[32][32], 0.5)
                XCTAssertEqual(pixels[32][54], 0.5)
            default:
                // Facing the light head on: 0.5 × N·L = 0.5; towards the rim, less.
                XCTAssertEqual(pixels[32][32], 0.5, accuracy: 0.01, "\(model.rawValue)")
                XCTAssertEqual(pixels[32][54], 0.24, accuracy: 0.02, "\(model.rawValue)")
            }
        }
    }

    func testDefaultLightingLightsAScenewithoutLights() {
        let (scene, renderer) = sphereScene { $0.lightingModel = .lambert }
        XCTAssertEqual(image(renderer)[32][32], 0, "no lights, no light")
        renderer.autoenablesDefaultLighting = true
        XCTAssertEqual(image(renderer)[32][32], 1, accuracy: 0.01, "a light from the point of view")
        light(.ambient, intensity: 100, in: scene)
        XCTAssertEqual(image(renderer)[32][32], 0.1, accuracy: 0.01, "only when the scene has no lights")
    }
}
