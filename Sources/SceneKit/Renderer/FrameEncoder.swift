// One frame into the caller's render pass: the scene is read under
// SCNTransaction's lock, the draws are put in order, their uniforms are
// written into one buffer the renderer owns, and each draw is encoded with
// the pipeline found for it. The caller's command buffer is never committed.
//
// Order: by rendering order; within one value, opaque before transparent,
// opaque front to back and transparent back to front by the distance of the
// geometry's box centre; then the order of the tree, parent before children,
// and the elements of a geometry in order.

import ShimSupport
import WSUShaderTranslator

/// Buffers for a frame's uniforms. A buffer is in use until the command
/// buffer that reads it has completed, since the Metal shim reads it when the
/// command buffer is committed.
final class UniformBufferPool: @unchecked Sendable {
    private let lock = NSLock()
    private var free: [any MTLBuffer] = []

    func take(length: Int, device: any MTLDevice) -> any MTLBuffer {
        lock.lock()
        if let index = free.firstIndex(where: { $0.length >= length }) {
            let buffer = free.remove(at: index)
            lock.unlock()
            return buffer
        }
        lock.unlock()
        var capacity = 64 * 1024
        while capacity < length { capacity *= 2 }
        guard let buffer = device.makeBuffer(length: capacity, options: .storageModeShared) else {
            fatalError("WSUSceneKit: no uniform buffer of \(capacity) bytes")
        }
        buffer.label = "SceneKit uniforms"
        return buffer
    }

    func give(_ buffer: any MTLBuffer) {
        lock.lock()
        if free.count < 8 { free.append(buffer) }
        lock.unlock()
    }
}

/// A draw with everything it needs from the device.
struct ResolvedDraw {
    var item: FrameItem
    var record: DrawRecord
    var program: SurfaceProgram
    var attributes: [VertexAttributeLayout]
    var vertexBuffers: [(index: Int, buffer: SourceBuffer)]
    var element: ElementBuffer
    var transparent: Bool
}

enum FrameDraws {
    /// The program, vertex layout and buffers of a draw, made if they do not
    /// exist yet. Nil for a geometry without positions, which shows nothing.
    static func resolve(_ record: DrawRecord, resources: SceneRenderResources)
        -> (program: SurfaceProgram, attributes: [VertexAttributeLayout], buffers: [(index: Int, buffer: SourceBuffer)],
            element: ElementBuffer)? {
        var inputs = SurfaceInputs()
        var slots: [(slot: Int, source: SCNGeometrySource)] = []
        var texcoords: [SCNGeometrySource] = []
        for source in record.sources {
            switch source.semantic {
            case .vertex where !slots.contains { $0.slot == SurfaceShader.Slot.position }:
                slots.append((SurfaceShader.Slot.position, source))
            case .normal where !inputs.normal:
                inputs.normal = true
                slots.append((SurfaceShader.Slot.normal, source))
            case .tangent where !inputs.tangent:
                inputs.tangent = true
                slots.append((SurfaceShader.Slot.tangent, source))
            case .color where !inputs.color:
                inputs.color = true
                slots.append((SurfaceShader.Slot.color, source))
            case .texcoord where texcoords.count < SurfaceShader.maximumTexcoords:
                slots.append((SurfaceShader.Slot.texcoord + texcoords.count, source))
                texcoords.append(source)
            default:
                break
            }
        }
        guard slots.contains(where: { $0.slot == SurfaceShader.Slot.position }) else { return nil }
        inputs.texcoordCount = texcoords.count
        slots.sort { $0.slot < $1.slot }
        let key = SurfaceProgramKey(lighting: record.material.state.lighting, inputs: inputs,
                                    geometryModifiers: record.geometryModifiers, materialModifiers: record.material.modifiers)
        let program = record.memo.map { resources.program(for: key, materialName: record.material.name, memo: $0) }
            ?? resources.program(for: key, materialName: record.material.name)
        var attributes: [VertexAttributeLayout] = []
        var buffers: [(index: Int, buffer: SourceBuffer)] = []
        for (slot, source) in slots {
            let buffer = resources.vertexBuffer(for: source)
            attributes.append(VertexAttributeLayout(slot: slot, format: buffer.format, stride: buffer.stride))
            buffers.append((SurfaceShader.firstVertexBufferIndex + slot, buffer))
        }
        return (program, attributes, buffers, resources.elementBuffer(for: record.element))
    }

    /// Whether a draw goes with the transparent ones: a modifier's
    /// `#pragma transparent` says so, `#pragma opaque` says not, and
    /// otherwise the material's opacity or the node's does.
    static func isTransparent(_ record: DrawRecord, program: SurfaceProgram) -> Bool {
        switch program.source.transparency {
        case .transparent: return true
        case .opaque: return false
        case nil: return record.material.hasTransparentValues || record.opacity < 1
        }
    }

    /// The order the brief and SceneKit's documentation give.
    static func precedes(_ a: (item: FrameItem, transparent: Bool), _ b: (item: FrameItem, transparent: Bool)) -> Bool {
        if a.item.renderingOrder != b.item.renderingOrder { return a.item.renderingOrder < b.item.renderingOrder }
        if a.transparent != b.transparent { return !a.transparent }
        if a.item.depth != b.item.depth { return a.transparent ? a.item.depth > b.item.depth : a.item.depth < b.item.depth }
        if a.item.sequence != b.item.sequence { return a.item.sequence < b.item.sequence }
        return a.item.element < b.item.element
    }
}

/// The modifiers' arguments as the bytes of their struct.
enum ModifierArguments {
    static func write(_ layout: ShaderStructLayout, program: SurfaceProgram, record: DrawRecord, to writer: ShaderValueWriter) {
        for member in layout.members {
            let geometryFirst = program.source.argumentsFromGeometry.contains(member.name)
            let value = geometryFirst
                ? (record.geometryValues[member.name] ?? record.material.values[member.name])
                : (record.material.values[member.name] ?? record.geometryValues[member.name])
            guard let value else { continue }  // An argument with no value reads as zero, as in Metal.
            write(value, as: member.type, name: member.name, to: writer, at: member.offset)
        }
    }

    private static func components(_ value: Any, name: String) -> [Double] {
        if let number = RenderValues.number(value) { return [number] }
        if let color = RenderValues.linearColor(value) { return [Double(color.x), Double(color.y), Double(color.z), Double(color.w)] }
        switch value {
        case let value as SCNVector3: return [Double(value.x), Double(value.y), Double(value.z)]
        case let value as SCNVector4: return [Double(value.x), Double(value.y), Double(value.z), Double(value.w)]
        case let value as SCNMatrix4:
            let m = simd_double4x4(value)
            return (0..<4).flatMap { column in (0..<4).map { m[column][$0] } }
        case let value as SIMD2<Float>: return [Double(value.x), Double(value.y)]
        case let value as SIMD3<Float>: return [Double(value.x), Double(value.y), Double(value.z)]
        case let value as SIMD4<Float>: return [Double(value.x), Double(value.y), Double(value.z), Double(value.w)]
        case let value as SIMD2<Double>: return [value.x, value.y]
        case let value as SIMD3<Double>: return [value.x, value.y, value.z]
        case let value as SIMD4<Double>: return [value.x, value.y, value.z, value.w]
        case let value as simd_float4x4: return (0..<4).flatMap { column in (0..<4).map { Double(value[column][$0]) } }
        case let value as CGPoint: return [Double(value.x), Double(value.y)]
        case let value as CGSize: return [Double(value.width), Double(value.height)]
        case let value as NSValue:
            switch String(cString: value.objCType) {
            case "[3d]": return components(value.scnVector3Value, name: name)
            case "[4d]": return components(value.scnVector4Value, name: name)
            case "[16d]": return components(value.scnMatrix4Value, name: name)
            default: break
            }
        default: break
        }
        unimplemented(case: "a shader modifier argument ('\(name)') of type \(type(of: value))")
    }

    private static func write(_ value: Any, as type: ShaderValueType, name: String, to writer: ShaderValueWriter, at offset: Int) {
        let values = components(value, name: name)
        let needed = type.rows * type.columns
        let filled: [Double] = values.count == 1 && needed > 1 && !type.isMatrix
            ? Array(repeating: values[0], count: needed)
            : values + Array(repeating: 0, count: max(0, needed - values.count))
        for column in 0..<type.columns {
            for row in 0..<type.rows {
                // A matrix argument from a 4×4 value takes its top-left part.
                let source = type.isMatrix && values.count == 16 ? filled[column * 4 + row] : filled[column * type.rows + row]
                let at = offset + column * type.columnSize + row * type.componentSize
                switch type.scalar {
                case .float: writer.float(Float(source), at: at)
                case .int: writer.int(Int32(clamping: Int(source.rounded(.towardZero))), at: at)
                case .uint: writer.uint(UInt32(clamping: Int(source.rounded(.towardZero))), at: at)
                case .bool: writer.base.storeBytes(of: UInt8(source != 0 ? 1 : 0), toByteOffset: at, as: UInt8.self)
                }
            }
        }
    }
}

// MARK: Rendering a frame

extension SCNRenderer {
    /// Draws the scene into a render pass of the caller's command buffer.
    func _renderFrame(viewport: CGRect, commandBuffer: any MTLCommandBuffer, pass passDescriptor: MTLRenderPassDescriptor) {
        _setCurrentViewport(viewport)
        guard let device = device else { fatalError("WSUSceneKit: SCNRenderer has no Metal device to render with") }
        let resources = SceneRenderResources.shared(for: device)
        let pass = PassConfiguration(passDescriptor)
        resources.notePass(pass)
        let reverseZ = usesReverseZ

        // The scene, read once.
        SCNTransaction.lock()
        let viewpoint = SceneViewpoint(pointOfView: pointOfView, scene: scene, viewport: viewport, fitsDepthToScene: true)
        let snapshot = scene.map {
            FrameSnapshot.take(scene: $0, viewpoint: viewpoint, autoenablesDefaultLighting: autoenablesDefaultLighting,
                               sceneTime: sceneTime)
        }
        SCNTransaction.unlock()

        // What each draw needs from the device, made where missing.
        var draws: [ResolvedDraw] = []
        var ordered: [(item: FrameItem, transparent: Bool, draw: Int?)] = []
        for item in snapshot?.items ?? [] {
            switch item.kind {
            case .delegate:
                ordered.append((item, false, nil))
            case .draw(let record):
                guard let resolved = FrameDraws.resolve(record, resources: resources), resolved.element.count > 0 else { continue }
                let transparent = FrameDraws.isTransparent(record, program: resolved.program)
                draws.append(ResolvedDraw(item: item, record: record, program: resolved.program, attributes: resolved.attributes,
                                          vertexBuffers: resolved.buffers, element: resolved.element, transparent: transparent))
                ordered.append((item, transparent, draws.count - 1))
            }
        }
        ordered.sort { FrameDraws.precedes(($0.item, $0.transparent), ($1.item, $1.transparent)) }

        // The frame's matrices: what the shader and the delegates are given.
        let view = viewpoint.viewTransform
        let projection = viewpoint.clipSpaceProjection(usesReverseZ: reverseZ)
        let viewProjection = projection * view

        // Uniforms: the frame's, then each draw's node, material and arguments.
        func aligned(_ size: Int) -> Int { (size + 15) / 16 * 16 }
        let frameSize = aligned(SurfaceShader.frameLayout.size)
        let nodeSize = aligned(SurfaceShader.nodeLayout.size)
        let materialSize = aligned(SurfaceShader.materialLayout.size)
        var length = frameSize
        for draw in draws { length += nodeSize + materialSize + aligned(draw.program.source.arguments?.size ?? 0) }
        let pool = _uniformPool
        let uniforms = pool.take(length: length, device: device)
        let base = uniforms.contents()
        base.initializeMemory(as: UInt8.self, repeating: 0, count: length)
        if let snapshot {
            writeFrame(ShaderValueWriter(base: base), snapshot: snapshot, viewpoint: viewpoint, projection: projection,
                       viewProjection: viewProjection)
        }

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            pool.give(uniforms)
            return
        }
        encoder.label = "SceneKit"
        commandBuffer.addCompletedHandler { _ in pool.give(uniforms) }
        let targetHeight = passDescriptor.colorAttachments[0]?.texture?.height
            ?? passDescriptor.depthAttachment?.texture?.height ?? Int(viewport.maxY)
        // The viewport's origin is at its bottom left, as projectPoint's is.
        encoder.setViewport(MTLViewport(originX: Double(viewport.minX), originY: Double(targetHeight) - Double(viewport.maxY),
                                        width: Double(viewport.width), height: Double(viewport.height), znear: 0, zfar: 1))
        encoder.setFrontFacing(.counterClockwise)

        _beginFrame(encoder: encoder, pass: passDescriptor, configuration: pass)
        defer { _endFrame() }

        var state = EncoderState()
        func bindFrame() {
            encoder.setVertexBuffer(uniforms, offset: 0, index: SurfaceShader.frameBufferIndex)
            encoder.setFragmentBuffer(uniforms, offset: 0, index: SurfaceShader.frameBufferIndex)
        }
        bindFrame()

        var offset = frameSize
        for entry in ordered {
            switch entry.item.kind {
            case .delegate(let node, let delegate):
                let model = SceneProjection.double(entry.item.model)
                let modelView = view * model
                func value(_ matrix: simd_double4x4) -> NSValue { NSValue(scnMatrix4: SCNMatrix4(matrix)) }
                let arguments: [String: Any] = [
                    SCNModelTransform: value(model),
                    SCNViewTransform: value(view),
                    SCNProjectionTransform: value(projection),
                    SCNModelViewTransform: value(modelView),
                    SCNModelViewProjectionTransform: value(projection * modelView),
                    SCNNormalTransform: value(modelView.inverse.transpose),
                ]
                delegate.renderNode(node, renderer: self, arguments: arguments)
                // The delegate may have changed anything on the encoder.
                state = EncoderState()
                encoder.setViewport(MTLViewport(originX: Double(viewport.minX),
                                                originY: Double(targetHeight) - Double(viewport.maxY),
                                                width: Double(viewport.width), height: Double(viewport.height), znear: 0, zfar: 1))
                encoder.setFrontFacing(.counterClockwise)
                bindFrame()
            case .draw:
                let draw = draws[entry.draw!]
                let record = draw.record
                let lighting = snapshot!.lighting(categoryBitMask: record.categoryBitMask)
                // The node's uniforms.
                let nodeOffset = offset
                writeNode(ShaderValueWriter(base: base + nodeOffset), model: SceneProjection.double(entry.item.model),
                          view: view, projection: projection, bounds: record.bounds, lightMask: lighting.mask,
                          ambient: lighting.ambient)
                let materialOffset = nodeOffset + nodeSize
                record.material.write(to: ShaderValueWriter(base: base + materialOffset), opacity: record.opacity)
                let argumentsOffset = materialOffset + materialSize
                if let layout = draw.program.source.arguments {
                    ModifierArguments.write(layout, program: draw.program, record: record,
                                            to: ShaderValueWriter(base: base + argumentsOffset))
                }
                offset = argumentsOffset + aligned(draw.program.source.arguments?.size ?? 0)

                encoder.setVertexBuffer(uniforms, offset: nodeOffset, index: SurfaceShader.nodeBufferIndex)
                encoder.setFragmentBuffer(uniforms, offset: nodeOffset, index: SurfaceShader.nodeBufferIndex)
                encoder.setFragmentBuffer(uniforms, offset: materialOffset, index: SurfaceShader.materialBufferIndex)
                if draw.program.source.arguments != nil {
                    encoder.setVertexBuffer(uniforms, offset: argumentsOffset, index: SurfaceShader.argumentsBufferIndex)
                    encoder.setFragmentBuffer(uniforms, offset: argumentsOffset, index: SurfaceShader.argumentsBufferIndex)
                }
                for (index, source) in draw.vertexBuffers where state.vertexBuffers[index].map({ $0 !== source }) ?? true {
                    encoder.setVertexBuffer(source.buffer, offset: source.offset, index: index)
                    state.vertexBuffers[index] = source
                }

                let material = record.material.state
                let mask = SCNColorMask(rawValue: material.writeMask)
                // A transparent single-layer surface draws its depth first, so
                // that only its nearest layer takes colour.
                if draw.transparent && material.singleLayer {
                    encodeDraw(draw, encoder: encoder, state: &state, resources: resources, pass: pass, writeMask: [],
                               depth: resources.depthState(reads: material.readsDepth, writes: true, reverseZ: reverseZ))
                    encodeDraw(draw, encoder: encoder, state: &state, resources: resources, pass: pass, writeMask: mask,
                               depth: resources.depthState(reads: true, writes: material.writesDepth, reverseZ: reverseZ))
                } else {
                    encodeDraw(draw, encoder: encoder, state: &state, resources: resources, pass: pass, writeMask: mask,
                               depth: resources.depthState(reads: material.readsDepth, writes: material.writesDepth,
                                                           reverseZ: reverseZ))
                }
            }
        }
        encoder.endEncoding()
    }

    /// What is set on the encoder, so that nothing is set twice.
    private struct EncoderState {
        var pipeline: ObjectIdentifier?
        var depth: ObjectIdentifier?
        var cullMode: MTLCullMode?
        var fillMode: MTLTriangleFillMode?
        var vertexBuffers: [Int: SourceBuffer] = [:]
    }

    private func encodeDraw(_ draw: ResolvedDraw, encoder: any MTLRenderCommandEncoder, state: inout EncoderState,
                            resources: SceneRenderResources, pass: PassConfiguration, writeMask: SCNColorMask,
                            depth: any MTLDepthStencilState) {
        let material = draw.record.material.state
        let pipeline = resources.pipeline(program: draw.program, attributes: draw.attributes, pass: pass,
                                          blendMode: material.blendMode, writeMask: writeMask)
        if state.pipeline != ObjectIdentifier(pipeline as AnyObject) {
            encoder.setRenderPipelineState(pipeline)
            state.pipeline = ObjectIdentifier(pipeline as AnyObject)
        }
        if state.depth != ObjectIdentifier(depth as AnyObject) {
            encoder.setDepthStencilState(depth)
            state.depth = ObjectIdentifier(depth as AnyObject)
        }
        if state.cullMode != material.cullMode {
            encoder.setCullMode(material.cullMode)
            state.cullMode = material.cullMode
        }
        if state.fillMode != material.fillMode {
            encoder.setTriangleFillMode(material.fillMode)
            state.fillMode = material.fillMode
        }
        let element = draw.element
        if let indices = element.indices {
            encoder.drawIndexedPrimitives(type: element.primitive, indexCount: element.count, indexType: element.indexType,
                                          indexBuffer: indices, indexBufferOffset: 0)
        } else {
            encoder.drawPrimitives(type: element.primitive, vertexStart: 0, vertexCount: element.count)
        }
    }

    /// `scn_frame`.
    private func writeFrame(_ writer: ShaderValueWriter, snapshot: FrameSnapshot, viewpoint: SceneViewpoint,
                            projection: simd_double4x4, viewProjection: simd_double4x4) {
        let layout = SurfaceShader.frameLayout
        let view = viewpoint.viewTransform
        func matrix(_ name: String, _ value: simd_double4x4) {
            writer.float4x4(SceneProjection.float(value), at: layout.offset(of: name))
        }
        matrix("viewTransform", view)
        matrix("inverseViewTransform", viewpoint.worldTransform)
        matrix("projectionTransform", projection)
        matrix("viewProjectionTransform", viewProjection)
        var cube = viewpoint.worldTransform
        cube.columns.3 = SIMD4(0, 0, 0, 1)
        matrix("viewToCubeTransform", cube)
        matrix("lastFrameViewProjectionTransform", viewProjection)
        matrix("inverseProjectionTransform", projection.inverse)
        matrix("inverseViewProjectionTransform", viewProjection.inverse)
        matrix("inverseTransposeViewTransform", view.inverse.transpose)
        writer.float4(SIMD4(snapshot.totalAmbient, 1), at: layout.offset(of: "ambientLightingColor"))
        let size = SIMD2(Float(viewpoint.viewport.width), Float(viewpoint.viewport.height))
        writer.float2(SIMD2(size.x > 0 ? 1 / size.x : 0, size.y > 0 ? 1 / size.y : 0), at: layout.offset(of: "inverseResolution"))
        writer.float2(SIMD2(Float(viewpoint.zNear), Float(viewpoint.zFar)), at: layout.offset(of: "nearFar"))
        writer.float4(SIMD4(size.x, size.y, size.x * Float(projection.columns.0.x), size.y * Float(projection.columns.1.y)),
                      at: layout.offset(of: "viewportSize"))
        let time = Float(snapshot.sceneTime)
        writer.float(time, at: layout.offset(of: "time"))
        writer.float(sin(time), at: layout.offset(of: "sinTime"))
        writer.float(cos(time), at: layout.offset(of: "cosTime"))
        writer.float(Float.random(in: 0..<1), at: layout.offset(of: "random01"))
        writer.float(snapshot.environmentIntensity, at: layout.offset(of: "environmentIntensity"))
        let colors = layout.offset(of: "scn_lightColor"), vectors = layout.offset(of: "scn_lightVector")
        let attenuations = layout.offset(of: "scn_lightAttenuation")
        for (index, light) in snapshot.lights.enumerated() {
            writer.float4(SIMD4(light.color, 1), at: colors + 16 * index)
            writer.float4(light.vector, at: vectors + 16 * index)
            writer.float4(light.attenuation, at: attenuations + 16 * index)
        }
        writer.int(Int32(snapshot.lights.count), at: layout.offset(of: "scn_lightCount"))
        writer.float(viewpoint.isPerspective ? 1 : 0, at: layout.offset(of: "scn_isPerspective"))
    }

    /// `scn_node`.
    private func writeNode(_ writer: ShaderValueWriter, model: simd_double4x4, view: simd_double4x4, projection: simd_double4x4,
                           bounds: (min: SIMD3<Float>, max: SIMD3<Float>), lightMask: UInt32, ambient: SIMD3<Float>) {
        let layout = SurfaceShader.nodeLayout
        func matrix(_ name: String, _ value: simd_double4x4) {
            writer.float4x4(SceneProjection.float(value), at: layout.offset(of: name))
        }
        let modelView = view * model
        let modelViewProjection = projection * modelView
        matrix("modelTransform", model)
        matrix("inverseModelTransform", model.inverse)
        matrix("modelViewTransform", modelView)
        matrix("inverseModelViewTransform", modelView.inverse)
        matrix("normalTransform", modelView.inverse.transpose)
        matrix("modelViewProjectionTransform", modelViewProjection)
        matrix("inverseModelViewProjectionTransform", modelViewProjection.inverse)
        let box = layout.offset(of: "boundingBox")
        writer.float3(bounds.min, at: box)
        writer.float3(bounds.max, at: box + 16)
        var low = SIMD3<Double>(repeating: .infinity), high = SIMD3<Double>(repeating: -.infinity)
        for corner in SceneProjection.corners(bounds) {
            let world = SceneProjection.transform(model, corner)
            low = simd_min(low, world)
            high = simd_max(high, world)
        }
        let worldBox = layout.offset(of: "worldBoundingBox")
        writer.float3(SIMD3<Float>(low), at: worldBox)
        writer.float3(SIMD3<Float>(high), at: worldBox + 16)
        writer.float4(SIMD4(ambient, 1), at: layout.offset(of: "scn_ambient"))
        writer.uint(lightMask, at: layout.offset(of: "scn_lightMask"))
    }
}
