// Render pipeline states: the compiled vertex and pixel shaders, the input
// layout (from the vertex descriptor and the vertex function's `stage_in`
// attributes) and the blend state (from the colour attachments). The pair of
// functions is checked to link when the state is made; the attachments'
// formats and sample count are checked against each pass at draw time.

import Foundation
import WSUShaderTranslator
import WinSDK
import WinSDK.DirectX.Direct3D11

/// A vertex buffer the input layout reads, and how to step through it.
struct VertexBufferSlot {
    var index: Int
    var stride: Int
    var stepFunction: MTLVertexStepFunction
}

final class RenderPipelineState: NSObject, MTLRenderPipelineState, @unchecked Sendable {
    let owner: Direct3DDevice
    let label: String?
    let vertex: TranslatedEntryPoint
    let fragment: TranslatedEntryPoint?
    let vertexShader: ComPtr<ID3D11VertexShader>
    let pixelShader: ComPtr<ID3D11PixelShader>?
    let inputLayout: ComPtr<ID3D11InputLayout>?
    let vertexBuffers: [VertexBufferSlot]
    let blendState: ComPtr<ID3D11BlendState>
    /// The colour attachments' formats, by index; `invalid` where none.
    let colorFormats: [MTLPixelFormat]
    let depthFormat: MTLPixelFormat
    let stencilFormat: MTLPixelFormat
    let sampleCount: Int
    /// Constant-buffer bindings with their sizes rounded up to 16 bytes.
    let vertexBindings: [ShaderBinding]
    let fragmentBindings: [ShaderBinding]

    private let lock = NSLock()
    private var expansion: ComPtr<ID3D11GeometryShader>?

    init(device: Direct3DDevice, descriptor: MTLRenderPipelineDescriptor) throws {
        owner = device
        label = descriptor.label
        guard let vertexFunction = descriptor.vertexFunction else {
            throw compileError("program_source: error: a render pipeline needs a vertex function")
        }
        let vertex = ours(vertexFunction, as: Function.self, "The vertex function")
        guard vertex.entry.stage == .vertex else {
            throw compileError("program_source: error: '\(vertex.name)' is not a vertex function")
        }
        let fragment = descriptor.fragmentFunction.map { ours($0, as: Function.self, "The fragment function") }
        if let fragment {
            guard fragment.entry.stage == .fragment else {
                throw compileError("program_source: error: '\(fragment.name)' is not a fragment function")
            }
            let problems = ShaderTranslator.linkErrors(vertex: vertex.entry, fragment: fragment.entry)
            if !problems.isEmpty {
                throw compileError("Link failed: " + problems.joined(separator: "; "))
            }
        }
        guard descriptor.isRasterizationEnabled else {
            unimplemented(case: "MTLRenderPipelineDescriptor.isRasterizationEnabled = false on Direct3D 11")
        }
        self.vertex = vertex.entry
        self.fragment = fragment?.entry
        let vertexCode = try vertex.compiled()
        vertexShader = vertexCode.vertex!
        pixelShader = try fragment?.compiled().pixel

        // The input layout, when the vertex function takes [[stage_in]] attributes.
        let attributes = vertex.entry.inputs.compactMap { input -> (slot: Int, field: StageField)? in
            guard input.semantic.hasPrefix("ATTRIBUTE"), let slot = Int(input.semantic.dropFirst("ATTRIBUTE".count)) else {
                return nil
            }
            return (slot, input)
        }
        if attributes.isEmpty {
            inputLayout = nil
            vertexBuffers = []
        } else {
            guard let vertexDescriptor = descriptor.vertexDescriptor else {
                throw compileError("program_source: error: '\(vertex.name)' takes [[stage_in]] attributes, and the pipeline has no vertex descriptor")
            }
            var elements: [D3D11_INPUT_ELEMENT_DESC] = []
            var used: [Int: VertexBufferSlot] = [:]
            for (slot, field) in attributes {
                let attribute: MTLVertexAttributeDescriptor = vertexDescriptor.attributes[slot]
                guard attribute.format != .invalid else {
                    throw compileError("program_source: error: attribute \(slot) ('\(field.name)') of '\(vertex.name)' has no format in the vertex descriptor")
                }
                let layout: MTLVertexBufferLayoutDescriptor = vertexDescriptor.layouts[attribute.bufferIndex]
                guard layout.stepFunction != .perPatch, layout.stepFunction != .perPatchControlPoint else {
                    unimplemented(case: "MTLVertexStepFunction.\(layout.stepFunction) on Direct3D 11")
                }
                var element = D3D11_INPUT_ELEMENT_DESC()
                element.SemanticIndex = UINT(slot)
                element.Format = attribute.format.dxgi
                element.InputSlot = UINT(attribute.bufferIndex)
                element.AlignedByteOffset = UINT(attribute.offset)
                element.InputSlotClass = layout.stepFunction == .perInstance ? D3D11_INPUT_PER_INSTANCE_DATA : D3D11_INPUT_PER_VERTEX_DATA
                element.InstanceDataStepRate = layout.stepFunction == .perInstance ? UINT(max(1, layout.stepRate)) : 0
                elements.append(element)
                used[attribute.bufferIndex] = VertexBufferSlot(index: attribute.bufferIndex,
                                                               stride: layout.stepFunction == .constant ? 0 : layout.stride,
                                                               stepFunction: layout.stepFunction)
            }
            vertexBuffers = used.values.sorted { $0.index < $1.index }
            let d3d = device.d3d
            inputLayout = try "ATTRIBUTE".withCString { semantic in
                for index in elements.indices { elements[index].SemanticName = semantic }
                return try vertexCode.code.withUnsafeBytes { code in
                    try comCreate("ID3D11Device::CreateInputLayout(\(vertex.name))") {
                        d3d.call.CreateInputLayout(d3d.pointer, elements, UINT(elements.count), code.baseAddress,
                                                   SIZE_T(code.count), $0)
                    }
                }
            }
        }

        var formats: [MTLPixelFormat] = []
        var blends: [BlendAttachmentKey] = []
        for index in 0..<8 {
            let attachment = descriptor.colorAttachments.storage[index]
            formats.append(attachment?.pixelFormat ?? .invalid)
            blends.append(attachment.map(BlendAttachmentKey.init) ?? BlendAttachmentKey())
        }
        colorFormats = formats
        blendState = device.states.blend(BlendKey(attachments: blends, alphaToCoverage: descriptor.isAlphaToCoverageEnabled))
        guard !descriptor.isAlphaToOneEnabled else {
            unimplemented(case: "MTLRenderPipelineDescriptor.isAlphaToOneEnabled on Direct3D 11")
        }
        depthFormat = descriptor.depthAttachmentPixelFormat
        stencilFormat = descriptor.stencilAttachmentPixelFormat
        sampleCount = max(1, descriptor.rasterSampleCount)
        vertexBindings = vertex.entry.bindings
        fragmentBindings = fragment?.entry.bindings ?? []
        super.init()
    }

    var device: any MTLDevice { owner }

    /// The geometry shader that expands points, for point draws of a vertex
    /// function that writes `[[point_size]]`. Compiled on first use.
    func pointExpansion() -> ComPtr<ID3D11GeometryShader>? {
        guard let source = vertex.pointExpansion else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let expansion { return expansion }
        do {
            let shader = try owner.shaders.shader(hlsl: source, entry: ShaderTranslator.pointExpansionEntryPoint,
                                                  profile: "gs_5_0", name: vertex.name + " point expansion", device: owner.d3d)
            expansion = shader.geometry
            return shader.geometry
        } catch {
            fatalError("WSUMetal: the point expansion of '\(vertex.name)' did not compile: \(error)")
        }
    }
}
