import XCTest
import WSUSceneKit

final class SceneKitTypeTests: XCTestCase {
    func testVectorInitializersAndConversions() {
        let v = SCNVector3(1.5, -2, 3)
        XCTAssertEqual(v.x, 1.5)
        XCTAssertEqual(SCNVector3(1, 2, 3).z, 3)
        XCTAssertEqual(SCNVector3(Float(0.5), Float(1), Float(2)).x, 0.5)
        XCTAssertEqual(SCNVector3(SIMD3<Double>(4, 5, 6)).y, 5)
        XCTAssertEqual(SCNVector3(SIMD3<Float>(4, 5, 6)).z, 6)
        XCTAssertEqual(SIMD3<Double>(v), SIMD3(1.5, -2, 3))
        XCTAssertEqual(SIMD3<Float>(v), SIMD3(1.5, -2, 3))
        XCTAssertTrue(SCNVector3EqualToVector3(SCNVector3Zero, SCNVector3(0, 0, 0)))
        XCTAssertFalse(SCNVector3EqualToVector3(v, SCNVector3Zero))

        let equation = SIMD4<Float>(0, 0, 1, -2.5)
        let boxed = SCNVector4(equation.x, equation.y, equation.z, equation.w)
        XCTAssertEqual(SIMD4<Float>(boxed), equation)
        XCTAssertEqual(SIMD4<Double>(SCNVector4(SIMD4<Double>(1, 2, 3, 4))), SIMD4(1, 2, 3, 4))
        XCTAssertTrue(SCNVector4EqualToVector4(SCNVector4Zero, SCNVector4(0, 0, 0, 0)))
        // CGFloat components, as on macOS.
        XCTAssertEqual(MemoryLayout<SCNVector3>.size, 3 * MemoryLayout<CGFloat>.size)
        XCTAssertEqual(MemoryLayout<SCNMatrix4>.size, 16 * MemoryLayout<CGFloat>.size)
    }

    func testMatrixConversionsKeepTranslationInTheLastColumn() {
        let translation = SCNMatrix4MakeTranslation(1, 2, 3)
        XCTAssertEqual(translation.m41, 1)
        XCTAssertEqual(translation.m43, 3)
        let simd = simd_float4x4(translation)
        XCTAssertEqual(simd.columns.3, SIMD4(1, 2, 3, 1))
        XCTAssertEqual(simd_double4x4(translation).columns.3, SIMD4(1, 2, 3, 1))
        XCTAssertTrue(SCNMatrix4EqualToMatrix4(SCNMatrix4(simd), translation))
        XCTAssertTrue(SCNMatrix4IsIdentity(SCNMatrix4Identity))
        XCTAssertFalse(SCNMatrix4IsIdentity(translation))
        XCTAssertEqual(SCNMatrix4().m11, 0)
    }

    func testMatrixArithmetic() {
        let scale = SCNMatrix4MakeScale(2, 2, 2), move = SCNMatrix4MakeTranslation(10, 0, 0)
        // a × b applies a first.
        let scaleThenMove = simd_double4x4(SCNMatrix4Mult(scale, move)) * SIMD4(1, 1, 1, 1)
        XCTAssertEqual(scaleThenMove, SIMD4(12, 2, 2, 1))
        let moveThenScale = simd_double4x4(SCNMatrix4Mult(move, scale)) * SIMD4(1, 1, 1, 1)
        XCTAssertEqual(moveThenScale, SIMD4(22, 2, 2, 1))
        XCTAssertTrue(SCNMatrix4IsIdentity(SCNMatrix4Mult(move, SCNMatrix4Invert(move))))
        // A quarter turn about Z takes X to Y, whatever the length of the axis.
        let turned = simd_double4x4(SCNMatrix4MakeRotation(.pi / 2, 0, 0, 5)) * SIMD4(1, 0, 0, 1)
        XCTAssertEqual(turned.x, 0, accuracy: 1e-12)
        XCTAssertEqual(turned.y, 1, accuracy: 1e-12)
        XCTAssertTrue(SCNMatrix4IsIdentity(SCNMatrix4MakeRotation(1, 0, 0, 0)))
    }

    func testValuesBoxVectorsAndMatrices() {
        let vector = SCNVector4(1, 2, 3, 4)
        let boxed: Any = NSValue(scnVector4: vector)
        XCTAssertTrue(SCNVector4EqualToVector4((boxed as? NSValue)!.scnVector4Value, vector))
        XCTAssertTrue(SCNVector3EqualToVector3(NSValue(scnVector3: SCNVector3(7, 8, 9)).scnVector3Value, SCNVector3(7, 8, 9)))
        let matrix = SCNMatrix4MakeTranslation(4, 5, 6)
        XCTAssertTrue(SCNMatrix4EqualToMatrix4(NSValue(scnMatrix4: matrix).scnMatrix4Value, matrix))
        // The arguments of a node renderer delegate are read like this.
        let arguments: [String: Any] = [SCNViewTransform: NSValue(scnMatrix4: matrix)]
        let view = (arguments[SCNViewTransform] as? NSValue)?.scnMatrix4Value
        XCTAssertEqual(view.map { simd_float4x4($0).columns.3 }, SIMD4(4, 5, 6, 1))
        // A value of another kind reads as zero.
        XCTAssertTrue(SCNVector4EqualToVector4(NSValue(scnVector3: SCNVector3(1, 1, 1)).scnVector4Value, SCNVector4Zero))
        XCTAssertEqual(NSValue(scnVector4: vector), NSValue(scnVector4: vector))
    }
}

final class SCNNodeTests: XCTestCase {
    private func assertEqual(_ a: SIMD3<Float>, _ b: SIMD3<Float>, accuracy: Float = 1e-5,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThanOrEqual(simd_distance(a, b), accuracy, "\(a) is not \(b)", file: file, line: line)
    }

    func testHierarchy() {
        let root = SCNNode(), a = SCNNode(), b = SCNNode(), c = SCNNode()
        root.addChildNode(a)
        root.addChildNode(b)
        a.addChildNode(c)
        XCTAssertTrue(a.parent === root)
        XCTAssertEqual(root.childNodes.count, 2)
        XCTAssertNil(root.parent)

        // Adding a node elsewhere moves it.
        b.addChildNode(c)
        XCTAssertTrue(a.childNodes.isEmpty)
        XCTAssertTrue(c.parent === b)

        c.removeFromParentNode()
        XCTAssertNil(c.parent)
        XCTAssertTrue(b.childNodes.isEmpty)

        root.insertChildNode(c, at: 0)
        XCTAssertTrue(root.childNodes[0] === c)
        let d = SCNNode()
        root.replaceChildNode(a, with: d)
        XCTAssertTrue(root.childNodes[1] === d)
        XCTAssertNil(a.parent)
        root.childNodes.forEach { $0.removeFromParentNode() }
        XCTAssertTrue(root.childNodes.isEmpty)
    }

    func testFindingAndEnumerating() {
        let root = SCNNode(), a = SCNNode(), b = SCNNode(), deep = SCNNode()
        root.name = "root"; a.name = "a"; b.name = "b"; deep.name = "deep"
        root.addChildNode(a)
        root.addChildNode(b)
        a.addChildNode(deep)
        XCTAssertTrue(root.childNode(withName: "b", recursively: false) === b)
        XCTAssertNil(root.childNode(withName: "deep", recursively: false))
        XCTAssertTrue(root.childNode(withName: "deep", recursively: true) === deep)
        XCTAssertNil(root.childNode(withName: "root", recursively: true))

        var visited: [String] = []
        root.enumerateChildNodes { node, _ in visited.append(node.name ?? "") }
        XCTAssertEqual(visited, ["a", "deep", "b"])

        visited = []
        root.enumerateHierarchy { node, stop in
            visited.append(node.name ?? "")
            if node === a { stop.pointee = true }
        }
        XCTAssertEqual(visited, ["root", "a"])

        XCTAssertEqual(root.childNodes(passingTest: { node, _ in node.name != "a" }).map(\.name), ["deep", "b"])
    }

    func testTransformReadsBackExactly() {
        let node = SCNNode()
        XCTAssertEqual(node.simdTransform, matrix_identity_float4x4)
        let matrix = simd_float4x4(columns: (SIMD4(0, 1, 0, 0), SIMD4(-1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(3, 4, 5, 1)))
        node.simdTransform = matrix
        XCTAssertEqual(node.simdTransform, matrix)
        assertEqual(node.simdPosition, SIMD3(3, 4, 5))
        assertEqual(node.simdScale, SIMD3(1, 1, 1))
        assertEqual(node.simdOrientation.act(SIMD3(1, 0, 0)), SIMD3(0, 1, 0))
        XCTAssertEqual(node.simdRotation.w, .pi / 2, accuracy: 1e-5)
        XCTAssertEqual(simd_float4x4(node.transform), matrix)
        XCTAssertEqual(node.position.y, 4)
    }

    func testComponentsComposeTheTransform() {
        let node = SCNNode()
        node.position = SCNVector3(1, 2, 3)
        node.scale = SCNVector3(2, 2, 2)
        node.rotation = SCNVector4(0, 0, 1, CGFloat.pi / 2)
        // Scale, then rotate, then translate.
        let moved = node.simdTransform * SIMD4<Float>(1, 0, 0, 1)
        assertEqual(SIMD3(moved.x, moved.y, moved.z), SIMD3(1, 4, 3))
        // Each component survives changes to the others.
        assertEqual(node.simdScale, SIMD3(2, 2, 2))
        assertEqual(node.simdPosition, SIMD3(1, 2, 3))
        XCTAssertEqual(node.rotation.w, CGFloat.pi / 2, accuracy: 1e-6)
        XCTAssertEqual(node.rotation.z, 1)
        node.simdScale = SIMD3(1, 3, 1)
        assertEqual(node.simdOrientation.act(SIMD3(1, 0, 0)), SIMD3(0, 1, 0))
        assertEqual(node.simdScale, SIMD3(1, 3, 1))
    }

    func testEulerAngles() {
        let node = SCNNode()
        node.eulerAngles = SCNVector3(-0.4, 0.35, 0)
        XCTAssertEqual(Float(node.eulerAngles.x), -0.4)
        XCTAssertEqual(Float(node.eulerAngles.y), 0.35)
        // Yaw is applied before pitch: the direction a light shines along.
        let pitch = simd_quatf(angle: -0.4, axis: SIMD3(1, 0, 0)), yaw = simd_quatf(angle: 0.35, axis: SIMD3(0, 1, 0))
        assertEqual(node.simdOrientation.act(SIMD3(0, 0, -1)), (pitch * yaw).act(SIMD3(0, 0, -1)))

        // Angles derived from a transform describe the same rotation.
        let other = SCNNode()
        other.simdTransform = node.simdTransform
        let derived = other.simdEulerAngles
        XCTAssertEqual(derived.x, -0.4, accuracy: 1e-5)
        XCTAssertEqual(derived.y, 0.35, accuracy: 1e-5)
        XCTAssertEqual(derived.z, 0, accuracy: 1e-5)

        other.simdEulerAngles = SIMD3(0.2, -0.3, 1.1)
        let again = SCNNode()
        again.simdOrientation = other.simdOrientation
        XCTAssertEqual(again.simdEulerAngles.x, 0.2, accuracy: 1e-5)
        XCTAssertEqual(again.simdEulerAngles.y, -0.3, accuracy: 1e-5)
        XCTAssertEqual(again.simdEulerAngles.z, 1.1, accuracy: 1e-5)

        // Setting the transform discards the angles that were assigned.
        node.simdTransform = matrix_identity_float4x4
        XCTAssertEqual(node.simdEulerAngles, .zero)
        XCTAssertEqual(node.simdRotation, .zero)
    }

    func testWorldTransform() {
        let parent = SCNNode(), child = SCNNode()
        parent.addChildNode(child)
        parent.simdPosition = SIMD3(10, 0, 0)
        parent.simdOrientation = simd_quatf(angle: .pi / 2, axis: SIMD3(0, 0, 1))
        child.simdPosition = SIMD3(1, 0, 0)
        assertEqual(child.simdWorldPosition, SIMD3(10, 1, 0))
        XCTAssertEqual(child.simdWorldTransform, parent.simdTransform * child.simdTransform)
        XCTAssertEqual(parent.simdWorldTransform, parent.simdTransform)
        XCTAssertEqual(Float(child.worldPosition.y), 1, accuracy: 1e-5)
        assertEqual(child.simdWorldOrientation.act(SIMD3(1, 0, 0)), SIMD3(0, 1, 0))
        assertEqual(child.simdWorldRight, SIMD3(0, 1, 0))
        assertEqual(child.simdWorldUp, SIMD3(-1, 0, 0))
        assertEqual(child.simdWorldFront, SIMD3(0, 0, -1))
        XCTAssertEqual(SCNNode.simdLocalFront, SIMD3(0, 0, -1))
        XCTAssertEqual(Float(child.worldRight.y), 1, accuracy: 1e-5)

        child.simdWorldPosition = SIMD3(10, 5, 0)
        assertEqual(child.simdPosition, SIMD3(5, 0, 0))
        child.simdWorldTransform = matrix_identity_float4x4
        assertEqual(child.simdWorldPosition, .zero)
        child.setWorldTransform(SCNMatrix4MakeTranslation(0, 0, 7))
        assertEqual(child.simdWorldPosition, SIMD3(0, 0, 7))
    }

    func testCloneCopiesTheTreeAndSharesAttachments() {
        final class Delegate: NSObject, SCNNodeRendererDelegate {}
        let delegate = Delegate()
        let root = SCNNode(), child = SCNNode(geometry: SCNGeometry())
        root.name = "root"
        root.simdPosition = SIMD3(1, 2, 3)
        root.categoryBitMask = 32
        root.renderingOrder = 7
        root.isHidden = true
        root.camera = SCNCamera()
        root.rendererDelegate = delegate
        child.name = "child"
        root.addChildNode(child)

        let copy = root.clone()
        XCTAssertFalse(copy === root)
        XCTAssertNil(copy.parent)
        XCTAssertEqual(copy.name, "root")
        XCTAssertEqual(copy.simdTransform, root.simdTransform)
        XCTAssertEqual(copy.categoryBitMask, 32)
        XCTAssertEqual(copy.renderingOrder, 7)
        XCTAssertTrue(copy.isHidden)
        XCTAssertTrue(copy.camera === root.camera)
        XCTAssertTrue(copy.rendererDelegate === delegate)
        XCTAssertEqual(copy.childNodes.count, 1)
        XCTAssertFalse(copy.childNodes[0] === child)
        XCTAssertTrue(copy.childNodes[0].geometry === child.geometry)
        XCTAssertTrue(copy.childNodes[0].parent === copy)
        XCTAssertTrue((root.copy() as? SCNNode)?.childNodes.count == 1)

        // The delegate is not kept alive by the node.
        let node = SCNNode()
        do {
            let temporary = Delegate()
            node.rendererDelegate = temporary
            XCTAssertTrue(node.rendererDelegate === temporary)
        }
        XCTAssertNil(node.rendererDelegate)
    }

    func testDefaults() {
        let node = SCNNode()
        XCTAssertEqual(node.categoryBitMask, 1)
        XCTAssertEqual(node.opacity, 1)
        XCTAssertFalse(node.isHidden)
        XCTAssertEqual(node.renderingOrder, 0)
        XCTAssertNil(node.geometry)
        XCTAssertNil(node.rendererDelegate)
        let scene = SCNScene()
        XCTAssertNil(scene.rootNode.parent)
        scene.background.contents = 0.5
        XCTAssertEqual(scene.background.contents as? Double, 0.5)
        XCTAssertEqual(scene.lightingEnvironment.intensity, 1)
    }
}

final class SCNGeometryTests: XCTestCase {
    func testSourceFromData() {
        let positions: [Float] = [0, 0, 0, 1, 0, 0, 0, 1, 0]
        let data = positions.withUnsafeBufferPointer { Data(buffer: $0) }
        let source = SCNGeometrySource(data: data, semantic: .vertex, vectorCount: 3, usesFloatComponents: true,
                                       componentsPerVector: 3, bytesPerComponent: MemoryLayout<Float>.size,
                                       dataOffset: 0, dataStride: 3 * MemoryLayout<Float>.size)
        XCTAssertEqual(source.data, data)
        XCTAssertEqual(source.semantic, .vertex)
        XCTAssertEqual(source.vectorCount, 3)
        XCTAssertTrue(source.usesFloatComponents)
        XCTAssertEqual(source.componentsPerVector, 3)
        XCTAssertEqual(source.bytesPerComponent, 4)
        XCTAssertEqual(source.dataStride, 12)
    }

    func testSourceFromVectors() {
        let source = SCNGeometrySource(vertices: [SCNVector3(1, 2, 3), SCNVector3(4, 5, 6)])
        XCTAssertEqual(source.semantic, .vertex)
        XCTAssertEqual(source.vectorCount, 2)
        XCTAssertEqual(source.data.count, source.vectorCount * source.dataStride)
        let floats = source.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(floats, [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(SCNGeometrySource(normals: [SCNVector3(0, 0, 1)]).semantic, .normal)
        let coordinates = SCNGeometrySource(textureCoordinates: [CGPoint(x: 0.5, y: 1)])
        XCTAssertEqual(coordinates.semantic, .texcoord)
        XCTAssertEqual(coordinates.componentsPerVector, 2)
    }

    func testElements() {
        let triangles = SCNGeometryElement(indices: [Int32(0), 1, 2, 2, 1, 3], primitiveType: .triangles)
        XCTAssertEqual(triangles.primitiveCount, 2)
        XCTAssertEqual(triangles.bytesPerIndex, 4)
        XCTAssertEqual(triangles.data.count, 24)
        XCTAssertEqual(triangles.primitiveType, .triangles)
        XCTAssertEqual(SCNGeometryElement(indices: [UInt16(0), 1, 2, 3], primitiveType: .line).primitiveCount, 2)
        XCTAssertEqual(SCNGeometryElement(indices: [UInt16(0), 1, 2, 3], primitiveType: .line).bytesPerIndex, 2)
        XCTAssertEqual(SCNGeometryElement(indices: [UInt8(0), 1, 2, 3], primitiveType: .triangleStrip).primitiveCount, 2)
        XCTAssertEqual(SCNGeometryElement(indices: [UInt32(0), 1, 2], primitiveType: .point).primitiveCount, 3)
        let fromData = SCNGeometryElement(data: Data(count: 12), primitiveType: .triangles, primitiveCount: 2, bytesPerIndex: 2)
        XCTAssertEqual(fromData.primitiveCount, 2)
        XCTAssertEqual(fromData.data.count, 12)
    }

    func testGeometryAndMaterials() {
        let source = SCNGeometrySource(vertices: [SCNVector3Zero])
        let element = SCNGeometryElement(indices: [Int32(0)], primitiveType: .point)
        let geometry = SCNGeometry(sources: [source], elements: [element])
        XCTAssertTrue(geometry.sources[0] === source)
        XCTAssertTrue(geometry.elements[0] === element)
        XCTAssertEqual(geometry.elementCount, 1)
        XCTAssertTrue(geometry.element(at: 0) === element)
        XCTAssertEqual(geometry.sources(for: .vertex).count, 1)
        XCTAssertTrue(geometry.sources(for: .normal).isEmpty)
        // A new geometry has one default material.
        XCTAssertEqual(geometry.materials.count, 1)
        XCTAssertNotNil(geometry.firstMaterial)

        let first = SCNMaterial(), second = SCNMaterial()
        second.name = "second"
        geometry.materials = [first, second]
        XCTAssertTrue(geometry.firstMaterial === first)
        XCTAssertTrue(geometry.material(named: "second") === second)
        geometry.firstMaterial = second
        XCTAssertTrue(geometry.materials[0] === second)
        geometry.materials = []
        XCTAssertNil(geometry.firstMaterial)
        geometry.firstMaterial = first
        XCTAssertEqual(geometry.materials.count, 1)
    }

    func testShaderArguments() {
        let geometry = SCNGeometry()
        XCTAssertNil(geometry.shaderModifiers)
        geometry.shaderModifiers = [.geometry: "a", .fragment: "b"]
        XCTAssertEqual(geometry.shaderModifiers?[.fragment], "b")
        XCTAssertNil(geometry.value(forKey: "height"))
        geometry.setValue(NSNumber(value: 2.5), forKey: "height")
        XCTAssertEqual((geometry.value(forKey: "height") as? NSNumber)?.doubleValue, 2.5)
        geometry.setValue(NSValue(scnVector4: SCNVector4(0, 0, 1, 4)), forKey: "plane")
        XCTAssertEqual((geometry.value(forKey: "plane") as? NSValue)?.scnVector4Value.w, 4)
        geometry.setValue(nil, forKey: "height")
        XCTAssertNil(geometry.value(forKey: "height"))
    }

    func testGeometryCopySharesDataAndListsTheSameMaterials() {
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: [SCNVector3Zero])],
                                   elements: [SCNGeometryElement(indices: [Int32(0)], primitiveType: .point)])
        geometry.shaderModifiers = [.geometry: "modifier"]
        geometry.setValue(NSNumber(value: 1), forKey: "argument")
        guard let copy = geometry.copy() as? SCNGeometry else { return XCTFail("copy() should give a geometry") }
        XCTAssertFalse(copy === geometry)
        XCTAssertTrue(copy.sources[0] === geometry.sources[0])
        XCTAssertTrue(copy.elements[0] === geometry.elements[0])
        XCTAssertTrue(copy.firstMaterial === geometry.firstMaterial)
        XCTAssertEqual(copy.shaderModifiers?[.geometry], "modifier")
        // The lists are separate, and shader arguments are not carried over.
        copy.materials = []
        XCTAssertEqual(geometry.materials.count, 1)
        XCTAssertNil(copy.value(forKey: "argument"))
    }
}

final class SCNMaterialTests: XCTestCase {
    func testDefaults() {
        let material = SCNMaterial()
        XCTAssertEqual(material.lightingModel, .blinn)
        XCTAssertEqual(material.transparency, 1)
        XCTAssertFalse(material.isDoubleSided)
        XCTAssertTrue(material.writesToDepthBuffer)
        XCTAssertTrue(material.readsFromDepthBuffer)
        XCTAssertEqual(material.colorBufferWriteMask, .all)
        XCTAssertEqual(material.blendMode, .alpha)
        XCTAssertEqual(material.fillMode, .fill)
        XCTAssertEqual(material.transparencyMode, .aOne)
        XCTAssertNil(material.shaderModifiers)
        XCTAssertEqual(material.diffuse.intensity, 1)
    }

    func testSettingsAndCopy() {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = "a colour"
        material.metalness.contents = 0.28
        material.roughness.contents = 0.42
        material.colorBufferWriteMask = []
        material.blendMode = .multiply
        material.transparencyMode = .singleLayer
        material.fillMode = .lines
        material.isDoubleSided = true
        material.writesToDepthBuffer = false
        material.shaderModifiers = [.surface: "clip"]
        material.setValue(NSNumber(value: Float(0.28)), forKey: "cadOpacity")
        XCTAssertEqual((material.value(forKey: "cadOpacity") as? NSNumber)?.floatValue, 0.28)

        var modifiers = material.shaderModifiers ?? [:]
        modifiers[.geometry] = "recess"
        modifiers.removeValue(forKey: .surface)
        material.shaderModifiers = modifiers.isEmpty ? nil : modifiers
        XCTAssertEqual(material.shaderModifiers, [.geometry: "recess"])

        guard let copy = material.copy() as? SCNMaterial else { return XCTFail("copy() should give a material") }
        XCTAssertFalse(copy === material)
        XCTAssertFalse(copy.diffuse === material.diffuse)
        XCTAssertEqual(copy.lightingModel, .physicallyBased)
        XCTAssertEqual(copy.diffuse.contents as? String, "a colour")
        XCTAssertEqual(copy.metalness.contents as? Double, 0.28)
        XCTAssertEqual(copy.colorBufferWriteMask, [])
        XCTAssertEqual(copy.blendMode, .multiply)
        XCTAssertEqual(copy.transparencyMode, .singleLayer)
        XCTAssertEqual(copy.fillMode, .lines)
        XCTAssertTrue(copy.isDoubleSided)
        XCTAssertFalse(copy.writesToDepthBuffer)
        XCTAssertEqual(copy.shaderModifiers, [.geometry: "recess"])
        // Shader arguments are carried over with the modifiers that read them.
        XCTAssertEqual((copy.value(forKey: "cadOpacity") as? NSNumber)?.floatValue, 0.28)
        // The copy is independent.
        copy.diffuse.contents = nil
        XCTAssertNotNil(material.diffuse.contents)
        copy.setValue(NSNumber(value: Float(0.5)), forKey: "cadOpacity")
        XCTAssertEqual((material.value(forKey: "cadOpacity") as? NSNumber)?.floatValue, 0.28)
    }

    func testCameraAndLight() {
        let camera = SCNCamera()
        XCTAssertEqual(camera.fieldOfView, 60)
        XCTAssertEqual(camera.zNear, 1)
        XCTAssertEqual(camera.zFar, 100)
        XCTAssertEqual(camera.categoryBitMask, -1)
        XCTAssertEqual(camera.projectionDirection, .vertical)
        camera.fieldOfView = 38
        camera.usesOrthographicProjection = true
        camera.orthographicScale = 12.5
        camera.automaticallyAdjustsZRange = true
        camera.categoryBitMask = 6
        let copiedCamera = camera.copy() as? SCNCamera
        XCTAssertEqual(copiedCamera?.fieldOfView, 38)
        XCTAssertEqual(copiedCamera?.orthographicScale, 12.5)
        XCTAssertEqual(copiedCamera?.usesOrthographicProjection, true)
        XCTAssertEqual(copiedCamera?.automaticallyAdjustsZRange, true)
        XCTAssertEqual(copiedCamera?.categoryBitMask, 6)

        let light = SCNLight()
        XCTAssertEqual(light.type, .omni)
        XCTAssertEqual(light.intensity, 1000)
        light.type = .directional
        light.intensity = 1350
        light.color = "warm"
        let copiedLight = light.copy() as? SCNLight
        XCTAssertEqual(copiedLight?.type, .directional)
        XCTAssertEqual(copiedLight?.intensity, 1350)
        XCTAssertEqual(copiedLight?.color as? String, "warm")
    }
}

final class SCNTransactionTests: XCTestCase {
    func testNestingAndDefaults() {
        SCNTransaction.flush()
        XCTAssertEqual(SCNTransaction.animationDuration, 0)
        XCTAssertFalse(SCNTransaction.disableActions)
        SCNTransaction.begin()
        XCTAssertEqual(SCNTransaction.animationDuration, 0.25)
        SCNTransaction.animationDuration = 0
        SCNTransaction.disableActions = true
        SCNTransaction.begin()
        // An inner transaction sees the outer one's settings until it sets its own.
        XCTAssertTrue(SCNTransaction.disableActions)
        XCTAssertEqual(SCNTransaction.animationDuration, 0)
        SCNTransaction.animationDuration = 2
        XCTAssertEqual(SCNTransaction.animationDuration, 2)
        SCNTransaction.commit()
        XCTAssertEqual(SCNTransaction.animationDuration, 0)
        SCNTransaction.commit()
        XCTAssertFalse(SCNTransaction.disableActions)
        // An unmatched commit does nothing.
        SCNTransaction.commit()
    }

    func testCompletionBlockRunsAtCommit() {
        var completed = 0
        SCNTransaction.begin()
        SCNTransaction.completionBlock = { completed += 1 }
        XCTAssertNotNil(SCNTransaction.completionBlock)
        XCTAssertEqual(completed, 0)
        SCNTransaction.commit()
        XCTAssertEqual(completed, 1)

        // Outside begin and commit, flush commits.
        SCNTransaction.completionBlock = { completed += 10 }
        SCNTransaction.setValue("x", forKey: "custom")
        XCTAssertEqual(SCNTransaction.value(forKey: "custom") as? String, "x")
        SCNTransaction.flush()
        XCTAssertEqual(completed, 11)
        XCTAssertNil(SCNTransaction.value(forKey: "custom"))
        SCNTransaction.flush()
        XCTAssertEqual(completed, 11)
    }

    func testHitTestOptionsConvertToStringKeys() {
        var options: [SCNHitTestOption: Any] = [.categoryBitMask: 257, .ignoreHiddenNodes: false]
        options[.searchMode] = SCNHitTestSearchMode.closest.rawValue
        var native = [String: Any]()
        for (key, value) in options { native[key.rawValue] = value }
        XCTAssertEqual(native.count, 3)
        XCTAssertEqual(native[SCNHitTestOption.searchMode.rawValue] as? Int, 0)
        XCTAssertEqual(SCNHitTestSearchMode.all.rawValue, 1)
    }
}
