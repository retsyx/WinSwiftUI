import XCTest
@testable import WSUSceneKit

/// Depth, colour masks, culling, fill mode, blending, rendering order and
/// camera categories.
///
/// The camera is orthographic with half-height 1 over 64 × 64 pixels: 32
/// pixels per unit, the origin at pixel (32, 32), y down on screen. Pixel
/// (px, py) shows world x = (px + 0.5) / 32 - 1.
///
/// Two unit quads: A at z = 0 centred on x = -0.25, B at z = 0.5 (nearer the
/// camera at z = 10) centred on x = +0.25. Pixel (32, 32) is where they
/// overlap (x = 0.016), pixel (14, 32) shows A alone (x = -0.55), pixel
/// (50, 32) B alone (x = 0.58).
final class RenderStateTests: RenderTestCase {
    private let red: [UInt8] = [255, 0, 0, 255]
    private let green: [UInt8] = [0, 255, 0, 255]
    private let clear: [UInt8] = [0, 0, 0, 0]

    private struct Pair {
        let scene: SCNScene
        let camera: SCNNode
        let renderer: SCNRenderer
        let a: SCNNode
        let b: SCNNode
        var aMaterial: SCNMaterial { a.geometry!.firstMaterial! }
        var bMaterial: SCNMaterial { b.geometry!.firstMaterial! }
    }

    private func pair() -> Pair {
        let (scene, camera, renderer) = scene(orthographicScale: 1)
        let a = add(quad(x: -0.25, z: 0), constant(1, 0, 0), to: scene)
        let b = add(quad(x: 0.25, z: 0.5), constant(0, 1, 0), to: scene)
        return Pair(scene: scene, camera: camera, renderer: renderer, a: a, b: b)
    }

    /// The pixels showing the overlap, A alone and B alone.
    private func sample(_ pair: Pair) -> (overlap: [UInt8], a: [UInt8], b: [UInt8]) {
        let target = target()
        render(pair.renderer, into: target)
        let image = bytes(target.readable)
        return (rgba(image, 32, 32, width: 64), rgba(image, 14, 32, width: 64), rgba(image, 50, 32, width: 64))
    }

    // MARK: Depth

    func testNearerQuadWinsInEitherOrderWithAndWithoutReverseDepth() {
        for reverseZ in [true, false] {
            for nearFirst in [true, false] {
                let pair = pair()
                pair.renderer.usesReverseZ = reverseZ
                pair.a.renderingOrder = nearFirst ? 1 : 0
                pair.b.renderingOrder = nearFirst ? 0 : 1
                let pixels = sample(pair)
                XCTAssertEqual(pixels.overlap, green, "reverseZ \(reverseZ), near first \(nearFirst)")
                XCTAssertEqual(pixels.a, red)
                XCTAssertEqual(pixels.b, green)
            }
        }
    }

    func testAMaterialThatDoesNotReadDepthIsDrawnOverNearerSurfaces() {
        for reverseZ in [true, false] {
            let pair = pair()
            pair.renderer.usesReverseZ = reverseZ
            pair.b.renderingOrder = 0
            pair.a.renderingOrder = 1
            pair.aMaterial.readsFromDepthBuffer = false
            XCTAssertEqual(sample(pair).overlap, red, "reverseZ \(reverseZ)")
        }
    }

    func testAMaterialThatDoesNotWriteDepthDoesNotHideWhatComesAfter() {
        for reverseZ in [true, false] {
            let pair = pair()
            pair.renderer.usesReverseZ = reverseZ
            pair.b.renderingOrder = 0
            pair.a.renderingOrder = 1
            pair.bMaterial.writesToDepthBuffer = false
            let pixels = sample(pair)
            XCTAssertEqual(pixels.overlap, red, "reverseZ \(reverseZ)")
            XCTAssertEqual(pixels.b, green)
        }
    }

    func testAnEmptyColorMaskWritesDepthAndNoColor() {
        let pair = pair()
        // B, nearer, draws first and only its depth.
        pair.b.renderingOrder = -1
        pair.bMaterial.colorBufferWriteMask = []
        let pixels = sample(pair)
        XCTAssertEqual(pixels.overlap, clear, "A is hidden by B's depth")
        XCTAssertEqual(pixels.b, clear, "B leaves the colour as it was")
        XCTAssertEqual(pixels.a, red)
    }

    // MARK: Culling and fill

    /// A unit quad at the origin, wound to face +z (towards the camera) or -z.
    private func facingQuad(towardCamera: Bool) -> (SCNRenderer, SCNMaterial) {
        let (scene, _, renderer) = scene(orthographicScale: 1)
        let h: Float = 0.5
        let positions: [SIMD3<Float>] = [SIMD3(-h, -h, 0), SIMD3(h, -h, 0), SIMD3(h, h, 0), SIMD3(-h, h, 0)]
        let geometry = triangles(positions, indices: towardCamera ? [0, 1, 2, 0, 2, 3] : [0, 2, 1, 0, 3, 2])
        let material = constant(1, 0, 0)
        add(geometry, material, to: scene)
        return (renderer, material)
    }

    private func centre(_ renderer: SCNRenderer) -> [UInt8] {
        let target = target()
        render(renderer, into: target)
        return rgba(bytes(target.readable), 40, 40, width: 64)
    }

    func testBackFacesAreCulledUnlessDoubleSided() {
        let (front, _) = facingQuad(towardCamera: true)
        XCTAssertEqual(centre(front), red)
        let (back, backMaterial) = facingQuad(towardCamera: false)
        XCTAssertEqual(centre(back), clear)
        backMaterial.isDoubleSided = true
        XCTAssertEqual(centre(back), red)
    }

    func testCullingFrontFaces() {
        let (front, frontMaterial) = facingQuad(towardCamera: true)
        frontMaterial.cullMode = .front
        XCTAssertEqual(centre(front), clear)
        let (back, backMaterial) = facingQuad(towardCamera: false)
        backMaterial.cullMode = .front
        XCTAssertEqual(centre(back), red)
    }

    func testLinesFillMode() {
        let (renderer, material) = facingQuad(towardCamera: true)
        material.fillMode = .lines
        let target = target()
        render(renderer, into: target)
        let image = bytes(target.readable)
        // (40, 40) is inside the quad, off its diagonal: x = 0.27, y = -0.27.
        XCTAssertEqual(rgba(image, 40, 40, width: 64), clear)
        // The bottom edge, y = -0.5, runs between pixel rows 47 and 48.
        let edge = [rgba(image, 40, 47, width: 64), rgba(image, 40, 48, width: 64)]
        XCTAssertTrue(edge.contains(red), "bottom edge: \(edge)")
        // The diagonal from (-0.5, -0.5) to (0.5, 0.5) passes through pixel
        // (36, 27) or a neighbour: x = 0.14, y = 0.14 lies at (36.5, 27.5).
        let diagonal = [rgba(image, 36, 27, width: 64), rgba(image, 35, 27, width: 64), rgba(image, 36, 28, width: 64),
                        rgba(image, 37, 27, width: 64), rgba(image, 36, 26, width: 64)]
        XCTAssertTrue(diagonal.contains(red), "diagonal: \(diagonal)")
    }

    // MARK: Blending

    /// The colour of the centre pixel of a half-float target cleared to the
    /// linear background (0.25, 0.5, 0.75, 1), with one unit quad drawn.
    private func blend(_ configure: (SCNMaterial) -> Void) -> [Float] {
        let (scene, _, renderer) = scene(orthographicScale: 1)
        let material = constant(1, 0, 0)
        configure(material)
        add(quad(), material, to: scene)
        let target = target(.rgba16Float)
        render(renderer, into: target, clear: MTLClearColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1))
        let values = halves(target.readable, channels: 4)
        let index = (32 * 64 + 32) * 4
        return Array(values[index..<index + 4])
    }

    func testAlphaBlendIsSourceOverWithPremultipliedColor() {
        // (1, 0, 0) at opacity 0.5 is (0.5, 0, 0, 0.5) premultiplied; over the
        // background: 0.5 + 0.25 × 0.5, 0.5 × 0.5, 0.75 × 0.5, 0.5 + 1 × 0.5.
        XCTAssertEqual(blend { $0.transparency = 0.5 }, [0.625, 0.25, 0.375, 1])
        // The same through the diffuse colour's alpha.
        XCTAssertEqual(blend { $0.diffuse.contents = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 0.5) }, [0.625, 0.25, 0.375, 1])
    }

    func testAddBlendAddsThePremultipliedColor() {
        // (1, 0, 0, 1) + (0.25, 0.5, 0.75, 1).
        XCTAssertEqual(blend { $0.blendMode = .add }, [1.25, 0.5, 0.75, 2])
        // At opacity 0.5: (0.5, 0, 0, 0.5) + the background.
        XCTAssertEqual(blend { $0.blendMode = .add; $0.transparency = 0.5 }, [0.75, 0.5, 0.75, 1.5])
    }

    func testMultiplyBlendMultipliesWhatIsDrawn() {
        // A number is a linear grey: (0.5, 0.5, 0.5, 1) × (0.25, 0.5, 0.75, 1).
        XCTAssertEqual(blend { $0.blendMode = .multiply; $0.diffuse.contents = NSNumber(value: 0.5) }, [0.125, 0.25, 0.375, 1])
    }

    func testSingleLayerTransparencyShowsOnlyTheNearestLayer() {
        // One geometry of two unit quads at the origin, the far one (z = 0)
        // first in the element and the near one (z = 0.5) second; red at
        // opacity 0.5, (0.5, 0, 0, 0.5) premultiplied, over (0, 0, 1, 1).
        // aOne: the far layer, then the near one over it:
        //   (0.5, 0, 0.5, 1), then (0.5 + 0.25, 0, 0.25, 0.5 + 0.5).
        // singleLayer: depth first, then colour where the nearest layer is:
        //   (0.5, 0, 0.5, 1).
        for (mode, expected) in [(SCNTransparencyMode.aOne, [Float(0.75), 0, 0.25, 1]),
                                 (.singleLayer, [Float(0.5), 0, 0.5, 1])] {
            let (scene, _, renderer) = scene(orthographicScale: 1)
            let h: Float = 0.5
            var positions: [SIMD3<Float>] = []
            for z: Float in [0, 0.5] { positions += [SIMD3(-h, -h, z), SIMD3(h, -h, z), SIMD3(h, h, z), SIMD3(-h, h, z)] }
            let geometry = triangles(positions, indices: [0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7])
            let material = constant(1, 0, 0)
            material.transparency = 0.5
            material.transparencyMode = mode
            add(geometry, material, to: scene)
            let target = target(.rgba16Float)
            render(renderer, into: target, clear: MTLClearColor(red: 0, green: 0, blue: 1, alpha: 1))
            let values = halves(target.readable, channels: 4)
            let index = (32 * 64 + 32) * 4
            XCTAssertEqual(Array(values[index..<index + 4]), expected, "\(mode)")
        }
    }

    // MARK: Order and categories

    func testRenderingOrderDecidesBetweenEqualDepths() {
        for redLast in [true, false] {
            let (scene, _, renderer) = scene(orthographicScale: 1)
            let a = add(quad(x: -0.25), constant(1, 0, 0), to: scene)
            let b = add(quad(x: 0.25), constant(0, 1, 0), to: scene)
            a.renderingOrder = redLast ? 1_000_000 : -5
            b.renderingOrder = 0
            let target = target()
            render(renderer, into: target)
            XCTAssertEqual(rgba(bytes(target.readable), 32, 32, width: 64), redLast ? red : green)
        }
    }

    func testOpaqueBeforeTransparentAndTransparentBackToFront() {
        // Within one rendering order: the opaque far quad A after the
        // transparent near quad B in the tree; B must still blend over A.
        let (scene, _, renderer) = scene(orthographicScale: 1)
        let near = constant(0, 1, 0)
        near.transparency = 0.5
        add(quad(x: 0.25, z: 0.5), near, to: scene)
        add(quad(x: -0.25, z: 0), constant(1, 0, 0), to: scene)
        let target = target(.rgba16Float)
        render(renderer, into: target)
        let values = halves(target.readable, channels: 4)
        let index = (32 * 64 + 32) * 4
        // (0, 0.5, 0, 0.5) over (1, 0, 0, 1): (0.5, 0.5, 0, 1).
        XCTAssertEqual(Array(values[index..<index + 4]), [0.5, 0.5, 0, 1])
    }

    func testTheCameraDrawsOnlyNodesSharingACategory() {
        let pair = pair()
        pair.camera.camera!.categoryBitMask = 2
        pair.a.categoryBitMask = 1
        pair.b.categoryBitMask = 2 | 4
        let pixels = sample(pair)
        XCTAssertEqual(pixels.a, clear)
        XCTAssertEqual(pixels.overlap, green)
        XCTAssertEqual(pixels.b, green)
        // A pass camera that is a child of the design camera, with a mask of its own.
        let child = SCNNode()
        child.camera = SCNCamera()
        child.camera!.usesOrthographicProjection = true
        child.camera!.zNear = 1
        child.camera!.zFar = 100
        child.camera!.categoryBitMask = 1
        pair.camera.addChildNode(child)
        pair.renderer.pointOfView = child
        let fromChild = sample(pair)
        XCTAssertEqual(fromChild.a, red)
        XCTAssertEqual(fromChild.b, clear)
    }

    func testHiddenNodesAndTheirChildrenAreNotDrawn() {
        let pair = pair()
        let child = add(quad(x: 0.25, z: 0.5), constant(0, 0, 1), to: pair.scene)
        child.removeFromParentNode()
        pair.b.addChildNode(child)
        pair.b.isHidden = true
        let pixels = sample(pair)
        XCTAssertEqual(pixels.b, clear)
        XCTAssertEqual(pixels.overlap, red)
    }
}
