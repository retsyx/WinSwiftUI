// A frame's view of the scene: everything the renderer draws, taken in one
// pass over the scene while SCNTransaction's lock is held, so that the frame
// shows the scene as it was at one moment and the encoding that follows does
// not read the scene again. Everything is read as shown (SceneState.swift):
// what a transaction still open has changed is not in the frame.
//
// The nodes drawn are those `SceneViewpoint.visibleNodes(in:)` returns (not
// hidden, sharing a category bit with the camera, with geometry whose box
// may be in view), gathered in the same walk, plus the nodes that have a
// renderer delegate, which have no bounds to cull. A node with a delegate is
// not drawn by SceneKit; its delegate is called in its place.

import ShimSupport
import WSUShaderTranslator

/// A light of the frame, other than an ambient one, in view space.
struct FrameLight {
    /// Colour × intensity / 1000, linear.
    var color: SIMD3<Float>
    /// Directional: the direction toward the light, w = 0. Omni: the
    /// light's position, w = 1.
    var vector: SIMD4<Float>
    /// x start, y end, z falloff exponent, w 1 when the light fades.
    var attenuation: SIMD4<Float>
    var categoryBitMask: Int
}

/// An ambient light of the frame.
struct FrameAmbientLight {
    var color: SIMD3<Float>
    var categoryBitMask: Int
}

/// One geometry element of one node, as the frame draws it.
struct DrawRecord {
    var sources: [SCNGeometrySource]
    var element: SCNGeometryElement
    var material: MaterialSnapshot
    var geometryModifiers: [String: String]
    var geometryValues: [String: Any]
    /// The node's opacity, multiplied down the tree.
    var opacity: Float
    var categoryBitMask: Int
    /// The geometry's box in its own coordinates.
    var bounds: (min: SIMD3<Float>, max: SIMD3<Float>)
    /// The material and the geometry, by identity, for finding the program
    /// they had last.
    var memo: SceneRenderResources.ProgramMemoKey?
}

/// Something the frame draws, in the place the ordering gives it.
struct FrameItem {
    enum Kind {
        case draw(DrawRecord)
        case delegate(SCNNode, any SCNNodeRendererDelegate)
    }

    var kind: Kind
    /// The node's world transform, built down the tree in Float as
    /// `simdWorldTransform` is.
    var model: simd_float4x4
    var renderingOrder: Int
    /// The node's place in the tree, parent before children.
    var sequence: Int
    /// The element's index in its geometry.
    var element: Int
    /// Distance in front of the camera, for ordering.
    var depth: Double
}

struct FrameSnapshot {
    var viewpoint: SceneViewpoint
    var lights: [FrameLight]
    var ambientLights: [FrameAmbientLight]
    var items: [FrameItem]
    var sceneTime: Double
    var environmentIntensity: Float

    /// Reads the scene. The caller holds SCNTransaction's lock.
    static func take(scene: SCNScene, viewpoint: SceneViewpoint, autoenablesDefaultLighting: Bool,
                     sceneTime: Double) -> FrameSnapshot {
        let environment = scene.lightingEnvironment._state.shown
        if environment.contents != nil {
            unimplemented(case: "SCNScene.lightingEnvironment with contents, for rendering (image-based lighting)")
        }
        if viewpoint.camera.wantsHDR {
            unimplemented(case: "SCNCamera.wantsHDR, for rendering (tone mapping)")
        }
        var lights: [FrameLight] = []
        var ambientLights: [FrameAmbientLight] = []
        var items: [FrameItem] = []
        var materials: [ObjectIdentifier: MaterialSnapshot] = [:]
        var sequence = 0
        let mask = viewpoint.camera.categoryBitMask
        let view = viewpoint.viewTransform
        var lightNodeCount = 0

        func depth(of point: SIMD3<Double>, model: simd_double4x4) -> Double {
            -(view * model * SIMD4(point, 1)).z
        }

        func visit(_ node: SCNNode, _ values: SCNNode.Values, world: simd_float4x4, opacity: Float) {
            if values.isHidden { return }
            let order = sequence
            sequence += 1
            let model = SceneProjection.double(world)
            if let light = values.light {
                lightNodeCount += 1
                take(light._state.shown, world: model, view: view, lights: &lights, ambientLights: &ambientLights)
            }
            if values.categoryBitMask & mask != 0 {
                if let delegate = values.rendererDelegate {
                    items.append(FrameItem(kind: .delegate(node, delegate), model: world, renderingOrder: values.renderingOrder,
                                           sequence: order, element: 0, depth: depth(of: .zero, model: model)))
                } else if let geometry = values.geometry, let box = geometry._measuredBounds(asShown: true),
                          viewpoint.mayContain(box, worldTransform: model) {
                    let shape = geometry._state.shown
                    let (sources, elements) = geometry._data(shape)
                    let geometryModifiers = shape.shaderModifiers.map {
                        Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value) })
                    } ?? [:]
                    let geometryValues = shape.customValues
                    let centre = SIMD3<Double>((box.min + box.max) / 2)
                    let distance = depth(of: centre, model: model)
                    let geometryMaterials = shape.materials
                    for (index, element) in elements.enumerated() {
                        let material = geometryMaterials.isEmpty ? FrameSnapshot.defaultMaterial
                            : geometryMaterials[index % geometryMaterials.count]
                        let id = ObjectIdentifier(material)
                        let snapshot = materials[id] ?? MaterialSnapshot(material, asShown: true)
                        materials[id] = snapshot
                        let record = DrawRecord(sources: sources, element: element, material: snapshot,
                                                geometryModifiers: geometryModifiers, geometryValues: geometryValues,
                                                opacity: opacity, categoryBitMask: values.categoryBitMask, bounds: box,
                                                memo: .init(material: id, geometry: ObjectIdentifier(geometry)))
                        items.append(FrameItem(kind: .draw(record), model: world, renderingOrder: values.renderingOrder,
                                               sequence: order, element: index, depth: distance))
                    }
                }
            }
            for child in values.childNodes {
                let shown = child._state.shown
                visit(child, shown, world: world * shown.matrix, opacity: opacity * Float(shown.opacity))
            }
        }
        let root = scene.rootNode
        let shown = root._state.shown
        visit(root, shown, world: shown.matrix, opacity: Float(shown.opacity))

        if autoenablesDefaultLighting && lightNodeCount == 0 {
            // SceneKit's default light: white, from the point of view.
            lights.append(FrameLight(color: SIMD3(1, 1, 1), vector: SIMD4(0, 0, 1, 0), attenuation: .zero, categoryBitMask: -1))
        }
        return FrameSnapshot(viewpoint: viewpoint, lights: lights, ambientLights: ambientLights, items: items,
                             sceneTime: sceneTime, environmentIntensity: Float(environment.intensity))
    }

    /// What a geometry with no materials is drawn with.
    static let defaultMaterial = SCNMaterial()

    private static func take(_ light: SCNLight.Values, world: simd_double4x4, view: simd_double4x4,
                             lights: inout [FrameLight], ambientLights: inout [FrameAmbientLight]) {
        guard let rgba = RenderValues.linearColor(light.color) else {
            unimplemented(case: "SCNLight.color of type \(type(of: light.color)), for rendering")
        }
        if light.temperature != 6500 {
            unimplemented(case: "SCNLight.temperature other than 6500, for rendering")
        }
        if light.castsShadow {
            unimplemented(case: "SCNLight.castsShadow, for rendering (shadows)")
        }
        let scale = Float(light.intensity / 1000)
        let color = SIMD3(rgba.x, rgba.y, rgba.z) * scale
        switch light.type {
        case .ambient:
            ambientLights.append(FrameAmbientLight(color: color, categoryBitMask: light.categoryBitMask))
        case .directional:
            // A directional light shines along its node's negative Z axis.
            let toLight = view * world * SIMD4<Double>(0, 0, 1, 0)
            let direction = simd_normalize(SIMD3(toLight.x, toLight.y, toLight.z))
            lights.append(FrameLight(color: color, vector: SIMD4(SIMD3<Float>(direction), 0), attenuation: .zero,
                                     categoryBitMask: light.categoryBitMask))
        case .omni:
            let position = view * world * SIMD4<Double>(0, 0, 0, 1)
            let fades = light.attenuationEndDistance > 0
            lights.append(FrameLight(color: color, vector: SIMD4(Float(position.x), Float(position.y), Float(position.z), 1),
                                     attenuation: SIMD4(Float(light.attenuationStartDistance), Float(light.attenuationEndDistance),
                                                        Float(light.attenuationFalloffExponent), fades ? 1 : 0),
                                     categoryBitMask: light.categoryBitMask))
        default:
            unimplemented(case: "SCNLight.LightType.\(light.type.rawValue), for rendering")
        }
        if lights.count > SurfaceShader.maximumLights {
            unimplemented(case: "more than \(SurfaceShader.maximumLights) directional and omni lights in one frame")
        }
    }

    /// The lights that reach a node, as the surface shader's mask, and the
    /// ambient light that reaches it.
    func lighting(categoryBitMask: Int) -> (mask: UInt32, ambient: SIMD3<Float>) {
        var mask: UInt32 = 0
        for (index, light) in lights.enumerated() where light.categoryBitMask & categoryBitMask != 0 {
            mask |= 1 << UInt32(index)
        }
        var ambient = SIMD3<Float>.zero
        for light in ambientLights where light.categoryBitMask & categoryBitMask != 0 { ambient += light.color }
        return (mask, ambient)
    }

    /// Every ambient light together, for `scn_frame.ambientLightingColor`.
    var totalAmbient: SIMD3<Float> { ambientLights.reduce(.zero) { $0 + $1.color } }
}
