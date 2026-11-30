// Render command encoders. The encoder is thin: the pass begins by setting
// and clearing its targets, every draw binds what the current pipeline's
// functions read (through their binding maps, from the encoder's argument
// tables) and the state Metal keeps on the encoder, and the pass ends by
// resolving where its store actions ask. Everything is recorded into the
// command buffer's deferred context.

import Foundation
import WSUShaderTranslator
import WinSDK
import WinSDK.DirectX.Direct3D11

final class RenderCommandEncoder: NSObject, MTLRenderCommandEncoder, @unchecked Sendable {
    private enum Stage { case vertex, pixel, geometry }

    private struct ColorTarget {
        var texture: Texture
        var level: Int
        var resolve: Texture?
        var resolveLevel: Int
    }

    private struct BufferBinding {
        var buffer: Buffer
        var offset: Int
    }

    let commandBuffer: CommandBuffer
    let owner: Direct3DDevice
    private let context: ComPtr<ID3D11DeviceContext>
    private var storedLabel: String?
    private var ended = false

    // The pass.
    private var colorTargets: [ColorTarget?] = Array(repeating: nil, count: 8)
    private var passColorFormats = [MTLPixelFormat](repeating: .invalid, count: 8)
    private var passDepthFormat = MTLPixelFormat.invalid
    private var passStencilFormat = MTLPixelFormat.invalid
    private var passSampleCount = 1
    private(set) var renderWidth = 0
    private(set) var renderHeight = 0

    // State Metal keeps on the encoder.
    private var pipeline: RenderPipelineState?
    private var validatedPipeline: ObjectIdentifier?
    private var appliedPipeline: ObjectIdentifier?
    private var rasterizer = RasterizerKey()
    private var appliedRasterizer: RasterizerKey?
    private var depthStencilState: DepthStencilState?
    private var stencilFront: UInt32 = 0
    private var stencilBack: UInt32 = 0
    private var depthStencilDirty = true
    private var blendColor: [Float] = [0, 0, 0, 0]
    private var blendDirty = true
    private var viewport = MTLViewport()
    private var viewportDirty = true
    private var scissor = MTLScissorRect()
    private var scissorDirty = true
    private var appliedTopology: D3D11_PRIMITIVE_TOPOLOGY?

    // Argument tables, by Metal index.
    private var vertexBuffers: [Int: BufferBinding] = [:]
    private var fragmentBuffers: [Int: BufferBinding] = [:]
    private var vertexTextures: [Int: Texture] = [:]
    private var fragmentTextures: [Int: Texture] = [:]
    private var vertexSamplers: [Int: SamplerState] = [:]
    private var fragmentSamplers: [Int: SamplerState] = [:]

    // What is bound on the Direct3D side, so that nothing is set twice.
    private var appliedConstants: [Stage: [Int: ObjectIdentifier]] = [:]
    private var appliedResources: [Stage: [Int: ObjectIdentifier]] = [:]
    private var appliedSamplers: [Stage: [Int: ObjectIdentifier]] = [:]
    private var appliedVertexBuffers: [Int: (ObjectIdentifier, Int, Int)] = [:]
    private var appliedIndexBuffer: (ObjectIdentifier, Int, Int)?
    private var geometryActive = false
    private var pointExtent: (viewport: [Double], buffer: Buffer)?

    init(commandBuffer: CommandBuffer, pass: MTLRenderPassDescriptor) {
        self.commandBuffer = commandBuffer
        owner = commandBuffer.owner
        context = commandBuffer.context
        super.init()
        begin(pass)
    }

    var device: any MTLDevice { owner }

    var label: String? {
        get { storedLabel }
        set { storedLabel = newValue }
    }

    // MARK: Beginning and ending the pass

    private func begin(_ pass: MTLRenderPassDescriptor) {
        var views = [UnsafeMutablePointer<ID3D11RenderTargetView>?](repeating: nil, count: 8)
        var count = 0
        var widths: [Int] = []
        var heights: [Int] = []
        var samples: Int?
        func noteSize(_ texture: Texture, level: Int, _ what: String) {
            widths.append(max(1, texture.width >> level))
            heights.append(max(1, texture.height >> level))
            if let samples {
                precondition(samples == texture.sampleCount,
                             "the render pass's attachments have different sample counts (\(what) has \(texture.sampleCount), another \(samples))")
            }
            samples = texture.sampleCount
        }

        for index in 0..<8 {
            guard let attachment = pass.colors.storage[index], let attached = attachment.texture else { continue }
            let texture = ours(attached, as: Texture.self, "The texture of colour attachment \(index)")
            commandBuffer.retain(texture)
            let view = texture.renderTargetView(level: attachment.level)
            views[index] = view.pointer
            count = index + 1
            passColorFormats[index] = texture.pixelFormat
            noteSize(texture, level: attachment.level, "colour attachment \(index)")
            var target = ColorTarget(texture: texture, level: attachment.level, resolve: nil, resolveLevel: attachment.resolveLevel)
            if attachment.storeAction == .multisampleResolve || attachment.storeAction == .storeAndMultisampleResolve {
                guard let resolve = attachment.resolveTexture else {
                    preconditionFailure("colour attachment \(index) resolves, and has no resolve texture")
                }
                let resolveTexture = ours(resolve, as: Texture.self, "The resolve texture of colour attachment \(index)")
                precondition(texture.sampleCount > 1, "colour attachment \(index) resolves, and its texture has one sample")
                precondition(resolveTexture.sampleCount == 1, "the resolve texture of colour attachment \(index) is multisampled")
                commandBuffer.retain(resolveTexture)
                target.resolve = resolveTexture
            }
            colorTargets[index] = target
            if attachment.loadAction == .clear {
                let clear = attachment.clearColor
                var color: [Float] = [Float(clear.red), Float(clear.green), Float(clear.blue), Float(clear.alpha)]
                context.call.ClearRenderTargetView(context.pointer, view.pointer, &color)
            }
        }

        let depth = pass.depth?.texture == nil ? nil : pass.depth
        let stencil = pass.stencil?.texture == nil ? nil : pass.stencil
        var depthTexture: Texture?
        var depthLevel = 0
        if let depth {
            let texture = ours(depth.texture!, as: Texture.self, "The depth attachment's texture")
            depthTexture = texture
            depthLevel = depth.level
            passDepthFormat = texture.pixelFormat
            if depth.storeAction == .multisampleResolve || depth.storeAction == .storeAndMultisampleResolve {
                unimplemented(case: "resolving a depth attachment on Direct3D 11")
            }
        }
        if let stencil {
            let texture = ours(stencil.texture!, as: Texture.self, "The stencil attachment's texture")
            if let depthTexture, depthTexture !== texture {
                unimplemented(case: "separate depth and stencil textures on Direct3D 11")
            }
            depthTexture = texture
            depthLevel = stencil.level
            passStencilFormat = texture.pixelFormat
            if stencil.storeAction == .multisampleResolve || stencil.storeAction == .storeAndMultisampleResolve {
                unimplemented(case: "resolving a stencil attachment on Direct3D 11")
            }
        }
        var depthView: ComPtr<ID3D11DepthStencilView>?
        if let depthTexture {
            commandBuffer.retain(depthTexture)
            noteSize(depthTexture, level: depthLevel, "the depth attachment")
            depthView = depthTexture.depthStencilView(level: depthLevel)
        }

        views.withUnsafeBufferPointer { pointers in
            context.call.OMSetRenderTargets(context.pointer, UINT(count), count == 0 ? nil : pointers.baseAddress, depthView?.pointer)
        }
        if let depthView {
            var clearFlags: UINT = 0
            if depth?.loadAction == .clear { clearFlags |= flags(D3D11_CLEAR_DEPTH) }
            if let stencil, stencil.loadAction == .clear, depthTexture!.info.hasStencil { clearFlags |= flags(D3D11_CLEAR_STENCIL) }
            if clearFlags != 0 {
                context.call.ClearDepthStencilView(context.pointer, depthView.pointer, clearFlags, FLOAT(depth?.clearDepth ?? 1),
                                                   UINT8(truncatingIfNeeded: stencil?.clearStencil ?? 0))
            }
        }

        passSampleCount = samples ?? max(1, pass.defaultRasterSampleCount)
        renderWidth = pass.renderTargetWidth > 0 ? pass.renderTargetWidth : (widths.min() ?? 0)
        renderHeight = pass.renderTargetHeight > 0 ? pass.renderTargetHeight : (heights.min() ?? 0)
        viewport = MTLViewport(originX: 0, originY: 0, width: Double(renderWidth), height: Double(renderHeight), znear: 0, zfar: 1)
        scissor = MTLScissorRect(x: 0, y: 0, width: renderWidth, height: renderHeight)
    }

    func endEncoding() {
        precondition(!ended, "endEncoding() twice")
        ended = true
        for target in colorTargets.compactMap({ $0 }) {
            guard let resolve = target.resolve else { continue }
            resolveColor(target, into: resolve)
        }
        // Unbind the targets and the resources, so that the next pass may
        // read what this one wrote.
        context.call.OMSetRenderTargets(context.pointer, 0, nil, nil)
        for stage in [Stage.vertex, .pixel] {
            guard let slots = appliedResources[stage], let highest = slots.keys.max() else { continue }
            let nils = [UnsafeMutablePointer<ID3D11ShaderResourceView>?](repeating: nil, count: highest + 1)
            nils.withUnsafeBufferPointer { pointers in
                if stage == .vertex {
                    context.call.VSSetShaderResources(context.pointer, 0, UINT(highest + 1), pointers.baseAddress)
                } else {
                    context.call.PSSetShaderResources(context.pointer, 0, UINT(highest + 1), pointers.baseAddress)
                }
            }
        }
        if geometryActive { context.call.GSSetShader(context.pointer, nil, nil, 0) }
        commandBuffer.activeEncoder = nil
    }

    private func resolveColor(_ target: ColorTarget, into resolve: Texture) {
        let format = target.texture.info.view
        let source = target.texture.d3dResource
        let sourceWidth = max(1, target.texture.width >> target.level), sourceHeight = max(1, target.texture.height >> target.level)
        let destinationWidth = max(1, resolve.width >> target.resolveLevel)
        let destinationHeight = max(1, resolve.height >> target.resolveLevel)
        // A swap chain's buffer is typed without sRGB, which Direct3D does
        // not resolve into in the sRGB format: it goes through the scratch too.
        if sourceWidth == destinationWidth && sourceHeight == destinationHeight && !resolve.isWrapped {
            context.call.ResolveSubresource(context.pointer, resolve.d3dResource, UINT(target.resolveLevel), source,
                                            UINT(target.level), format)
            return
        }
        // Direct3D resolves whole subresources of one size. Metal resolves
        // the render area into a texture of any size that holds it.
        let scratch = owner.resolveScratch(format: target.texture.info, width: sourceWidth, height: sourceHeight)
        let scratchResource = scratch.raw.assumingMemoryBound(to: ID3D11Resource.self)
        context.call.ResolveSubresource(context.pointer, scratchResource, 0, source, UINT(target.level), format)
        var box = D3D11_BOX(left: 0, top: 0, front: 0, right: UINT(min(renderWidth, destinationWidth, sourceWidth)),
                            bottom: UINT(min(renderHeight, destinationHeight, sourceHeight)), back: 1)
        context.call.CopySubresourceRegion(context.pointer, resolve.d3dResource, UINT(target.resolveLevel), 0, 0, 0,
                                           scratchResource, 0, &box)
    }

    // MARK: Debugging

    func insertDebugSignpost(_ string: String) { commandBuffer.annotations()?.marker(string) }
    func pushDebugGroup(_ string: String) { commandBuffer.annotations()?.begin(string) }
    func popDebugGroup() { commandBuffer.annotations()?.end() }

    // MARK: Pipeline and fixed-function state

    func setRenderPipelineState(_ pipelineState: any MTLRenderPipelineState) {
        pipeline = ours(pipelineState, as: RenderPipelineState.self, "The render pipeline state")
        commandBuffer.retain(pipeline!)
    }

    func setViewport(_ viewport: MTLViewport) {
        self.viewport = viewport
        viewportDirty = true
    }

    func setScissorRect(_ rect: MTLScissorRect) {
        scissor = rect
        scissorDirty = true
    }

    func setFrontFacing(_ frontFacingWinding: MTLWinding) { rasterizer.frontFacing = frontFacingWinding }
    func setCullMode(_ cullMode: MTLCullMode) { rasterizer.cullMode = cullMode }
    func setDepthClipMode(_ depthClipMode: MTLDepthClipMode) { rasterizer.depthClipMode = depthClipMode }
    func setTriangleFillMode(_ fillMode: MTLTriangleFillMode) { rasterizer.fillMode = fillMode }

    func setDepthBias(_ depthBias: Float, slopeScale: Float, clamp: Float) {
        rasterizer.depthBias = depthBias
        rasterizer.slopeScale = slopeScale
        rasterizer.clamp = clamp
    }

    func setBlendColor(red: Float, green: Float, blue: Float, alpha: Float) {
        blendColor = [red, green, blue, alpha]
        blendDirty = true
    }

    func setDepthStencilState(_ depthStencilState: (any MTLDepthStencilState)?) {
        self.depthStencilState = depthStencilState.map { ours($0, as: DepthStencilState.self, "The depth-stencil state") }
        depthStencilDirty = true
    }

    func setStencilReferenceValue(_ referenceValue: UInt32) {
        setStencilReferenceValues(front: referenceValue, back: referenceValue)
    }

    func setStencilReferenceValues(front frontReferenceValue: UInt32, back backReferenceValue: UInt32) {
        stencilFront = frontReferenceValue
        stencilBack = backReferenceValue
        depthStencilDirty = true
    }

    // MARK: Arguments

    func setVertexBytes(_ bytes: UnsafeRawPointer, length: Int, index: Int) {
        vertexBuffers[index] = BufferBinding(buffer: Buffer(device: owner, copying: bytes, length: length), offset: 0)
    }

    func setVertexBuffer(_ buffer: (any MTLBuffer)?, offset: Int, index: Int) {
        vertexBuffers[index] = buffer.map { BufferBinding(buffer: ours($0, as: Buffer.self, "The vertex buffer"), offset: offset) }
    }

    func setVertexBufferOffset(_ offset: Int, index: Int) {
        guard vertexBuffers[index] != nil else { preconditionFailure("setVertexBufferOffset at index \(index), where no buffer is set") }
        vertexBuffers[index]!.offset = offset
    }

    func setVertexTexture(_ texture: (any MTLTexture)?, index: Int) {
        vertexTextures[index] = texture.map { ours($0, as: Texture.self, "The vertex texture") }
    }

    func setFragmentBytes(_ bytes: UnsafeRawPointer, length: Int, index: Int) {
        fragmentBuffers[index] = BufferBinding(buffer: Buffer(device: owner, copying: bytes, length: length), offset: 0)
    }

    func setFragmentBuffer(_ buffer: (any MTLBuffer)?, offset: Int, index: Int) {
        fragmentBuffers[index] = buffer.map { BufferBinding(buffer: ours($0, as: Buffer.self, "The fragment buffer"), offset: offset) }
    }

    func setFragmentBufferOffset(_ offset: Int, index: Int) {
        guard fragmentBuffers[index] != nil else { preconditionFailure("setFragmentBufferOffset at index \(index), where no buffer is set") }
        fragmentBuffers[index]!.offset = offset
    }

    func setFragmentTexture(_ texture: (any MTLTexture)?, index: Int) {
        fragmentTextures[index] = texture.map { ours($0, as: Texture.self, "The fragment texture") }
    }

    func setVertexSamplerState(_ sampler: (any MTLSamplerState)?, index: Int) {
        vertexSamplers[index] = sampler.map { ours($0, as: SamplerState.self, "The sampler state") }
    }

    func setFragmentSamplerState(_ sampler: (any MTLSamplerState)?, index: Int) {
        fragmentSamplers[index] = sampler.map { ours($0, as: SamplerState.self, "The sampler state") }
    }

    // MARK: Drawing

    func drawPrimitives(type primitiveType: MTLPrimitiveType, vertexStart: Int, vertexCount: Int) {
        drawPrimitives(type: primitiveType, vertexStart: vertexStart, vertexCount: vertexCount, instanceCount: 1)
    }

    func drawPrimitives(type primitiveType: MTLPrimitiveType, vertexStart: Int, vertexCount: Int, instanceCount: Int) {
        guard prepareDraw(primitiveType, vertexStart: vertexStart) else { return }
        if instanceCount == 1 {
            context.call.Draw(context.pointer, UINT(vertexCount), UINT(vertexStart))
        } else {
            context.call.DrawInstanced(context.pointer, UINT(vertexCount), UINT(instanceCount), UINT(vertexStart), 0)
        }
    }

    func drawIndexedPrimitives(type primitiveType: MTLPrimitiveType, indexCount: Int, indexType: MTLIndexType,
                               indexBuffer: any MTLBuffer, indexBufferOffset: Int) {
        drawIndexedPrimitives(type: primitiveType, indexCount: indexCount, indexType: indexType, indexBuffer: indexBuffer,
                              indexBufferOffset: indexBufferOffset, instanceCount: 1)
    }

    func drawIndexedPrimitives(type primitiveType: MTLPrimitiveType, indexCount: Int, indexType: MTLIndexType,
                               indexBuffer: any MTLBuffer, indexBufferOffset: Int, instanceCount: Int) {
        let indices = ours(indexBuffer, as: Buffer.self, "The index buffer")
        let size = indexType == .uint16 ? 2 : 4
        precondition(indexBufferOffset % size == 0, "index buffer offset \(indexBufferOffset) is not a multiple of the index size")
        guard prepareDraw(primitiveType, vertexStart: 0) else { return }
        let geometry = indices.geometryBuffer()
        commandBuffer.addUpload(indices.geometryUpload(indexBufferOffset..<(indexBufferOffset + indexCount * size)))
        let format = indexType == .uint16 ? DXGI_FORMAT_R16_UINT : DXGI_FORMAT_R32_UINT
        let applied = (ObjectIdentifier(geometry), indexBufferOffset, size)
        if appliedIndexBuffer == nil || appliedIndexBuffer! != applied {
            context.call.IASetIndexBuffer(context.pointer, geometry.pointer, format, UINT(indexBufferOffset))
            appliedIndexBuffer = applied
        }
        if instanceCount == 1 {
            context.call.DrawIndexed(context.pointer, UINT(indexCount), 0, 0)
        } else {
            context.call.DrawIndexedInstanced(context.pointer, UINT(indexCount), UINT(instanceCount), 0, 0, 0)
        }
    }

    /// Applies everything a draw needs. False when the draw has nothing to
    /// draw into.
    private func prepareDraw(_ primitive: MTLPrimitiveType, vertexStart: Int) -> Bool {
        precondition(!ended, "a draw after endEncoding()")
        guard let pipeline else { preconditionFailure("a draw with no render pipeline state set") }
        validate(pipeline)
        let pipelineID = ObjectIdentifier(pipeline)
        if appliedPipeline != pipelineID {
            context.call.VSSetShader(context.pointer, pipeline.vertexShader.pointer, nil, 0)
            context.call.PSSetShader(context.pointer, pipeline.pixelShader?.pointer, nil, 0)
            context.call.IASetInputLayout(context.pointer, pipeline.inputLayout?.pointer)
            appliedPipeline = pipelineID
            blendDirty = true
        }

        // Points of a function that writes [[point_size]] become squares.
        let expansion = primitive == .point ? pipeline.pointExpansion() : nil
        if let expansion {
            context.call.GSSetShader(context.pointer, expansion.pointer, nil, 0)
            geometryActive = true
            let extent = [viewport.width, viewport.height]
            if pointExtent?.viewport != extent {
                var values: [Float] = [Float(2 / viewport.width), Float(2 / abs(viewport.height)), 0, 0]
                pointExtent = (extent, Buffer(device: owner, copying: &values, length: 16))
            }
            setConstantBuffer(.geometry, 0, commandBuffer.constantBuffer(for: pointExtent!.buffer, offset: 0, size: 16))
        } else if geometryActive {
            context.call.GSSetShader(context.pointer, nil, nil, 0)
            geometryActive = false
        }

        var key = rasterizer
        key.multisample = passSampleCount > 1
        // Metal culls only triangles; the squares points become are never culled.
        if primitive != .triangle && primitive != .triangleStrip { key.cullMode = .none }
        if appliedRasterizer != key {
            context.call.RSSetState(context.pointer, owner.states.rasterizer(key).pointer)
            appliedRasterizer = key
        }
        if depthStencilDirty {
            guard stencilFront == stencilBack else {
                unimplemented(case: "different front and back stencil reference values on Direct3D 11")
            }
            let state = depthStencilState?.state ?? owner.states.depthStencil(.metalDefault)
            context.call.OMSetDepthStencilState(context.pointer, state.pointer, UINT(stencilFront & 0xFF))
            depthStencilDirty = false
        }
        if blendDirty {
            context.call.OMSetBlendState(context.pointer, pipeline.blendState.pointer, blendColor, 0xFFFF_FFFF)
            blendDirty = false
        }
        if viewportDirty {
            var d3dViewport = D3D11_VIEWPORT(TopLeftX: FLOAT(viewport.originX), TopLeftY: FLOAT(viewport.originY),
                                             Width: FLOAT(viewport.width), Height: FLOAT(viewport.height),
                                             MinDepth: FLOAT(viewport.znear), MaxDepth: FLOAT(viewport.zfar))
            context.call.RSSetViewports(context.pointer, 1, &d3dViewport)
            viewportDirty = false
        }
        if scissorDirty {
            let left = min(max(0, scissor.x), renderWidth), top = min(max(0, scissor.y), renderHeight)
            var rect = RECT(left: LONG(left), top: LONG(top), right: LONG(min(renderWidth, max(left, scissor.x + scissor.width))),
                            bottom: LONG(min(renderHeight, max(top, scissor.y + scissor.height))))
            context.call.RSSetScissorRects(context.pointer, 1, &rect)
            scissorDirty = false
        }
        let topology = primitive.d3d
        if appliedTopology != topology {
            context.call.IASetPrimitiveTopology(context.pointer, topology)
            appliedTopology = topology
        }

        bind(pipeline.vertexBindings, stage: .vertex, buffers: vertexBuffers, textures: vertexTextures, samplers: vertexSamplers,
             function: pipeline.vertex.name)
        if let fragment = pipeline.fragment {
            bind(pipeline.fragmentBindings, stage: .pixel, buffers: fragmentBuffers, textures: fragmentTextures,
                 samplers: fragmentSamplers, function: fragment.name)
        }

        for slot in pipeline.vertexBuffers {
            guard let binding = vertexBuffers[slot.index] else {
                preconditionFailure("vertex function '\(pipeline.vertex.name)' reads vertex buffer \(slot.index), and none is set")
            }
            let geometry = binding.buffer.geometryBuffer()
            commandBuffer.addUpload(binding.buffer.geometryUpload(binding.offset..<binding.buffer.length))
            let applied = (ObjectIdentifier(geometry), binding.offset, slot.stride)
            if let current = appliedVertexBuffers[slot.index], current == applied { continue }
            var pointer: UnsafeMutablePointer<ID3D11Buffer>? = geometry.pointer
            var stride = UINT(slot.stride), offset = UINT(binding.offset)
            context.call.IASetVertexBuffers(context.pointer, UINT(slot.index), 1, &pointer, &stride, &offset)
            appliedVertexBuffers[slot.index] = applied
        }

        if pipeline.vertex.usesDrawParameters {
            let register = ShaderTranslator.drawParametersRegister
            setResource(.vertex, register, vertexStart == 0 ? nil : owner.drawParameters(firstVertex: UInt32(vertexStart)))
        }
        return renderWidth > 0 && renderHeight > 0
    }

    /// Traps, as Metal's validation does, when the pipeline was made for
    /// other attachments than the pass has.
    private func validate(_ pipeline: RenderPipelineState) {
        let id = ObjectIdentifier(pipeline)
        guard validatedPipeline != id else { return }
        let name = pipeline.label.map { "render pipeline '\($0)'" } ?? "the render pipeline"
        precondition(pipeline.sampleCount == passSampleCount,
                     "\(name) has rasterSampleCount \(pipeline.sampleCount) and the render pass's attachments have \(passSampleCount)")
        for index in 0..<8 where pipeline.colorFormats[index] != passColorFormats[index] {
            preconditionFailure("\(name): colour attachment \(index) has pixel format \(pipeline.colorFormats[index]) and the render pass's texture \(passColorFormats[index])")
        }
        precondition(pipeline.depthFormat == passDepthFormat,
                     "\(name): depth pixel format \(pipeline.depthFormat), and the render pass's depth texture is \(passDepthFormat)")
        precondition(pipeline.stencilFormat == passStencilFormat,
                     "\(name): stencil pixel format \(pipeline.stencilFormat), and the render pass's stencil texture is \(passStencilFormat)")
        validatedPipeline = id
    }

    /// Binds what one stage's function reads, through its binding map.
    private func bind(_ bindings: [ShaderBinding], stage: Stage, buffers: [Int: BufferBinding], textures: [Int: Texture],
                      samplers: [Int: SamplerState], function: String) {
        for binding in bindings {
            switch binding.kind {
            case .constantBuffer(let layout):
                guard let source = buffers[binding.metalIndex] else {
                    preconditionFailure("'\(function)' reads buffer(\(binding.metalIndex)) '\(binding.name)', and none is set")
                }
                setConstantBuffer(stage, binding.slot,
                                  commandBuffer.constantBuffer(for: source.buffer, offset: source.offset, size: layout.size))
            case .structuredBuffer(_, let stride):
                guard let source = buffers[binding.metalIndex] else {
                    preconditionFailure("'\(function)' reads buffer(\(binding.metalIndex)) '\(binding.name)', and none is set")
                }
                let (view, upload) = source.buffer.structuredView(stride: stride, offset: source.offset)
                commandBuffer.addUpload(upload)
                setResource(stage, binding.slot, view)
            case .texture2D:
                guard let texture = textures[binding.metalIndex] else {
                    preconditionFailure("'\(function)' reads texture(\(binding.metalIndex)) '\(binding.name)', and none is set")
                }
                commandBuffer.retain(texture)
                setResource(stage, binding.slot, texture.shaderResourceView())
            case .sampler:
                guard let sampler = samplers[binding.metalIndex] else {
                    preconditionFailure("'\(function)' reads sampler(\(binding.metalIndex)) '\(binding.name)', and none is set")
                }
                setSampler(stage, binding.slot, sampler.state)
            }
        }
    }

    private func setConstantBuffer(_ stage: Stage, _ slot: Int, _ buffer: ComPtr<ID3D11Buffer>) {
        let id = ObjectIdentifier(buffer)
        guard appliedConstants[stage]?[slot] != id else { return }
        appliedConstants[stage, default: [:]][slot] = id
        var pointer: UnsafeMutablePointer<ID3D11Buffer>? = buffer.pointer
        switch stage {
        case .vertex: context.call.VSSetConstantBuffers(context.pointer, UINT(slot), 1, &pointer)
        case .pixel: context.call.PSSetConstantBuffers(context.pointer, UINT(slot), 1, &pointer)
        case .geometry: context.call.GSSetConstantBuffers(context.pointer, UINT(slot), 1, &pointer)
        }
    }

    private func setResource(_ stage: Stage, _ slot: Int, _ view: ComPtr<ID3D11ShaderResourceView>?) {
        let id = view.map(ObjectIdentifier.init)
        let current: ObjectIdentifier? = appliedResources[stage]?[slot] ?? nil
        guard current != id else { return }
        if let id {
            appliedResources[stage, default: [:]][slot] = id
        } else {
            appliedResources[stage]?[slot] = nil
        }
        var pointer: UnsafeMutablePointer<ID3D11ShaderResourceView>? = view?.pointer
        switch stage {
        case .vertex: context.call.VSSetShaderResources(context.pointer, UINT(slot), 1, &pointer)
        case .pixel: context.call.PSSetShaderResources(context.pointer, UINT(slot), 1, &pointer)
        case .geometry: context.call.GSSetShaderResources(context.pointer, UINT(slot), 1, &pointer)
        }
    }

    private func setSampler(_ stage: Stage, _ slot: Int, _ sampler: ComPtr<ID3D11SamplerState>) {
        let id = ObjectIdentifier(sampler)
        guard appliedSamplers[stage]?[slot] != id else { return }
        appliedSamplers[stage, default: [:]][slot] = id
        var pointer: UnsafeMutablePointer<ID3D11SamplerState>? = sampler.pointer
        switch stage {
        case .vertex: context.call.VSSetSamplers(context.pointer, UINT(slot), 1, &pointer)
        case .pixel: context.call.PSSetSamplers(context.pointer, UINT(slot), 1, &pointer)
        case .geometry: context.call.GSSetSamplers(context.pointer, UINT(slot), 1, &pointer)
        }
    }
}
