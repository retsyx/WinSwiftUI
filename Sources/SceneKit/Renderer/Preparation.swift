// `prepare`: everything a first frame would otherwise build, built ahead.
//
// For each geometry element and its material in the objects given: the
// element's and its sources' buffers, the surface shader's program
// (translated), and its pipelines for every pass configuration a frame of
// this device has drawn into and for the warm-up pass's (compiling the
// shaders). Then one warm-up pass draws nothing with each of them, so that
// the device makes and fills its Direct3D buffers too. A frame afterwards
// translates and compiles nothing; drawing into a pass of a configuration
// no frame had drawn into before only makes pipeline objects from shaders
// already compiled.
//
// The objects are read under SCNTransaction's lock on the calling thread,
// including hidden nodes (an app hides what it is preparing) and what a
// transaction still open has changed. The building
// is done outside the lock: on the calling thread for
// `prepare(_:shouldAbortBlock:)`, which polls the block between objects, and
// in the background for `prepare(_:completionHandler:)`, which calls its
// handler once, on that background thread.

import ShimSupport

/// One geometry element and its material, or a material alone.
struct PreparationItem {
    var sources: [SCNGeometrySource]
    var element: SCNGeometryElement?
    var material: MaterialSnapshot
    var geometryModifiers: [String: String]
    var geometryValues: [String: Any]
}

/// The items of a preparation, handed to another thread.
final class PreparationWork: @unchecked Sendable {
    let items: [PreparationItem]
    init(_ items: [PreparationItem]) { self.items = items }
}

extension SCNRenderer {
    /// What preparing `objects` builds. The caller holds SCNTransaction's lock.
    static func _preparationItems(_ objects: [Any]) -> [PreparationItem] {
        var items: [PreparationItem] = []
        var materials: [ObjectIdentifier: MaterialSnapshot] = [:]
        func snapshot(_ material: SCNMaterial) -> MaterialSnapshot {
            let id = ObjectIdentifier(material)
            if let existing = materials[id] { return existing }
            let made = MaterialSnapshot(material, asShown: false)
            materials[id] = made
            return made
        }
        func add(_ geometry: SCNGeometry) {
            let modifiers = geometry.shaderModifiers.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value) }) } ?? [:]
            let sources = geometry.sources
            let geometryMaterials = geometry.materials
            for (index, element) in geometry.elements.enumerated() {
                let material = geometryMaterials.isEmpty ? FrameSnapshot.defaultMaterial
                    : geometryMaterials[index % geometryMaterials.count]
                items.append(PreparationItem(sources: sources, element: element, material: snapshot(material),
                                             geometryModifiers: modifiers, geometryValues: geometry._state.current.customValues))
            }
        }
        func add(_ node: SCNNode) {
            node.enumerateHierarchy { node, _ in
                if node.rendererDelegate == nil, let geometry = node.geometry { add(geometry) }
            }
        }
        for object in objects {
            switch object {
            case let scene as SCNScene: add(scene.rootNode)
            case let node as SCNNode: add(node)
            case let geometry as SCNGeometry: add(geometry)
            case let material as SCNMaterial:
                items.append(PreparationItem(sources: [], element: nil, material: snapshot(material), geometryModifiers: [:],
                                             geometryValues: [:]))
            default:
                unimplemented(case: "SCNRenderer.prepare of a \(type(of: object))")
            }
        }
        return items
    }

    /// Builds what the items need. False when `abort` stopped it.
    static func _prepare(_ items: [PreparationItem], resources: SceneRenderResources, abort: (() -> Bool)?) -> Bool {
        let passes = resources.preparedPasses
        var warmUps: [SceneRenderResources.WarmUpDraw] = []
        var warmed = Set<[ObjectIdentifier]>()
        for item in items {
            if let abort, abort() { return false }
            let program: SurfaceProgram
            let attributes: [VertexAttributeLayout]
            var buffers: [(index: Int, buffer: SourceBuffer)] = []
            var element: ElementBuffer?
            if let itemElement = item.element {
                let record = DrawRecord(sources: item.sources, element: itemElement, material: item.material,
                                        geometryModifiers: item.geometryModifiers, geometryValues: item.geometryValues,
                                        opacity: 1, categoryBitMask: -1, bounds: (.zero, .zero))
                guard let resolved = FrameDraws.resolve(record, resources: resources) else { continue }
                program = resolved.program
                attributes = resolved.attributes
                buffers = resolved.buffers
                element = resolved.element
            } else {
                // A material on its own: for a geometry of positions and normals.
                let key = SurfaceProgramKey(lighting: item.material.state.lighting, inputs: SurfaceInputs(normal: true),
                                            geometryModifiers: [:], materialModifiers: item.material.modifiers)
                program = resources.program(for: key, materialName: item.material.name)
                attributes = [VertexAttributeLayout(slot: SurfaceShader.Slot.position, format: .float3, stride: 12),
                              VertexAttributeLayout(slot: SurfaceShader.Slot.normal, format: .float3, stride: 12)]
            }
            let state = item.material.state
            var masks = [SCNColorMask(rawValue: state.writeMask)]
            if state.singleLayer { masks.append([]) }
            for pass in passes {
                for mask in masks {
                    let pipeline = resources.pipeline(program: program, attributes: attributes, pass: pass,
                                                      blendMode: state.blendMode, writeMask: mask)
                    if pass == .preparation, mask.rawValue == state.writeMask, let element, let itemElement = item.element,
                       warmed.insert([ObjectIdentifier(itemElement)] + item.sources.map(ObjectIdentifier.init)).inserted {
                        warmUps.append(.init(pipeline: pipeline, vertexBuffers: buffers, element: element,
                                             argumentsLength: program.source.arguments?.size ?? 0))
                    }
                }
            }
            _ = resources.depthState(reads: state.readsDepth, writes: state.writesDepth, reverseZ: true)
            _ = resources.depthState(reads: state.readsDepth, writes: state.writesDepth, reverseZ: false)
        }
        if let abort, abort() { return false }
        resources.warmUp(warmUps)
        return true
    }
}
