// What Metal sets on the encoder, Direct3D keeps in immutable state objects.
// They are made on demand and cached by value on the device: rasterizer,
// depth-stencil, sampler and blend states. Compiled shaders are cached by
// their HLSL, and constant buffers come from a pool.

import Foundation
import WSUShaderTranslator
import WinSDK
import WinSDK.DirectX.Direct3D11
import WinSDK.DirectX.D3DCompiler

// MARK: Keys

/// The encoder state that Direct3D keeps in a rasterizer state.
struct RasterizerKey: Hashable {
    var cullMode: MTLCullMode = .none
    var frontFacing: MTLWinding = .clockwise
    var fillMode: MTLTriangleFillMode = .fill
    var depthBias: Float = 0
    var slopeScale: Float = 0
    var clamp: Float = 0
    var depthClipMode: MTLDepthClipMode = .clip
    var multisample = false
}

/// One face's stencil test, in Direct3D's terms.
struct StencilFaceKey: Hashable {
    var compare: MTLCompareFunction = .always
    var stencilFailure: MTLStencilOperation = .keep
    var depthFailure: MTLStencilOperation = .keep
    var pass: MTLStencilOperation = .keep

    init() {}

    init(_ descriptor: MTLStencilDescriptor) {
        compare = descriptor.stencilCompareFunction
        stencilFailure = descriptor.stencilFailureOperation
        depthFailure = descriptor.depthFailureOperation
        pass = descriptor.depthStencilPassOperation
    }

    var isTrivial: Bool { compare == .always && stencilFailure == .keep && depthFailure == .keep && pass == .keep }
}

struct DepthStencilKey: Hashable {
    var depthCompare: MTLCompareFunction = .always
    var depthWrite = false
    var stencilEnabled = false
    var front = StencilFaceKey()
    var back = StencilFaceKey()
    var readMask: UInt8 = 0xFF
    var writeMask: UInt8 = 0xFF

    /// Metal's state when an encoder has none set: every fragment passes,
    /// nothing is written.
    static let metalDefault = DepthStencilKey()
}

struct SamplerKey: Hashable {
    var minFilter: MTLSamplerMinMagFilter
    var magFilter: MTLSamplerMinMagFilter
    var mipFilter: MTLSamplerMipFilter
    var maxAnisotropy: Int
    var s: MTLSamplerAddressMode
    var t: MTLSamplerAddressMode
    var r: MTLSamplerAddressMode
    var borderColor: MTLSamplerBorderColor
    var lodMinClamp: Float
    var lodMaxClamp: Float
    var compare: MTLCompareFunction

    init(_ descriptor: MTLSamplerDescriptor) {
        guard descriptor.normalizedCoordinates else {
            unimplemented(case: "MTLSamplerDescriptor.normalizedCoordinates = false on Direct3D 11")
        }
        minFilter = descriptor.minFilter
        magFilter = descriptor.magFilter
        mipFilter = descriptor.mipFilter
        maxAnisotropy = max(1, min(16, descriptor.maxAnisotropy))
        s = descriptor.sAddressMode
        t = descriptor.tAddressMode
        r = descriptor.rAddressMode
        borderColor = descriptor.borderColor
        lodMinClamp = descriptor.lodMinClamp
        lodMaxClamp = descriptor.lodMaxClamp
        compare = descriptor.compareFunction
    }
}

struct BlendAttachmentKey: Hashable {
    var enabled = false
    var sourceRGB: MTLBlendFactor = .one
    var destinationRGB: MTLBlendFactor = .zero
    var rgbOperation: MTLBlendOperation = .add
    var sourceAlpha: MTLBlendFactor = .one
    var destinationAlpha: MTLBlendFactor = .zero
    var alphaOperation: MTLBlendOperation = .add
    /// `MTLColorWriteMask.rawValue`.
    var writeMask: UInt = MTLColorWriteMask.all.rawValue

    init() {}

    init(_ descriptor: MTLRenderPipelineColorAttachmentDescriptor) {
        enabled = descriptor.isBlendingEnabled
        sourceRGB = descriptor.sourceRGBBlendFactor
        destinationRGB = descriptor.destinationRGBBlendFactor
        rgbOperation = descriptor.rgbBlendOperation
        sourceAlpha = descriptor.sourceAlphaBlendFactor
        destinationAlpha = descriptor.destinationAlphaBlendFactor
        alphaOperation = descriptor.alphaBlendOperation
        writeMask = descriptor.writeMask.rawValue
    }
}

struct BlendKey: Hashable {
    var attachments: [BlendAttachmentKey]
    var alphaToCoverage: Bool
}

// MARK: The cache

final class StateCache: @unchecked Sendable {
    private let device: ComPtr<ID3D11Device>
    private let lock = NSLock()
    private var rasterizers: [RasterizerKey: ComPtr<ID3D11RasterizerState>] = [:]
    private var depthStencils: [DepthStencilKey: ComPtr<ID3D11DepthStencilState>] = [:]
    private var samplers: [SamplerKey: ComPtr<ID3D11SamplerState>] = [:]
    private var blends: [BlendKey: ComPtr<ID3D11BlendState>] = [:]

    init(device: ComPtr<ID3D11Device>) {
        self.device = device
    }

    private func cached<Key: Hashable, Value>(_ table: ReferenceWritableKeyPath<StateCache, [Key: Value]>, _ key: Key,
                                              make: () -> Value) -> Value {
        lock.lock()
        if let existing = self[keyPath: table][key] {
            lock.unlock()
            return existing
        }
        lock.unlock()
        let made = make()
        lock.lock()
        defer { lock.unlock() }
        if let existing = self[keyPath: table][key] { return existing }
        self[keyPath: table][key] = made
        return made
    }

    func rasterizer(_ key: RasterizerKey) -> ComPtr<ID3D11RasterizerState> {
        cached(\.rasterizers, key) {
            var description = D3D11_RASTERIZER_DESC()
            description.FillMode = key.fillMode == .lines ? D3D11_FILL_WIREFRAME : D3D11_FILL_SOLID
            switch key.cullMode {
            case .none: description.CullMode = D3D11_CULL_NONE
            case .front: description.CullMode = D3D11_CULL_FRONT
            case .back: description.CullMode = D3D11_CULL_BACK
            }
            description.FrontCounterClockwise = windowsBool(key.frontFacing == .counterClockwise)
            // Direct3D's constant bias is an integer number of the smallest
            // depth steps, the unit Metal's is in.
            description.DepthBias = INT(key.depthBias.rounded())
            description.DepthBiasClamp = key.clamp
            description.SlopeScaledDepthBias = key.slopeScale
            description.DepthClipEnable = windowsBool(key.depthClipMode == .clip)
            // Metal always clips to its scissor rectangle, which defaults to
            // the whole render target.
            description.ScissorEnable = true
            description.MultisampleEnable = windowsBool(key.multisample)
            description.AntialiasedLineEnable = false
            return comMake("ID3D11Device::CreateRasterizerState") { device.call.CreateRasterizerState(device.pointer, &description, $0) }
        }
    }

    func depthStencil(_ key: DepthStencilKey) -> ComPtr<ID3D11DepthStencilState> {
        cached(\.depthStencils, key) {
            var description = D3D11_DEPTH_STENCIL_DESC()
            let depthTested = key.depthCompare != .always || key.depthWrite
            description.DepthEnable = windowsBool(depthTested)
            description.DepthWriteMask = key.depthWrite ? D3D11_DEPTH_WRITE_MASK_ALL : D3D11_DEPTH_WRITE_MASK_ZERO
            description.DepthFunc = key.depthCompare.d3d
            description.StencilEnable = windowsBool(key.stencilEnabled)
            description.StencilReadMask = key.readMask
            description.StencilWriteMask = key.writeMask
            func face(_ face: StencilFaceKey) -> D3D11_DEPTH_STENCILOP_DESC {
                D3D11_DEPTH_STENCILOP_DESC(StencilFailOp: face.stencilFailure.d3d, StencilDepthFailOp: face.depthFailure.d3d,
                                           StencilPassOp: face.pass.d3d, StencilFunc: face.compare.d3d)
            }
            description.FrontFace = face(key.front)
            description.BackFace = face(key.back)
            return comMake("ID3D11Device::CreateDepthStencilState") { device.call.CreateDepthStencilState(device.pointer, &description, $0) }
        }
    }

    func sampler(_ key: SamplerKey) -> ComPtr<ID3D11SamplerState> {
        cached(\.samplers, key) {
            var description = D3D11_SAMPLER_DESC()
            var filter: Int32 = 0
            if key.mipFilter == .linear { filter |= 0x1 }
            if key.magFilter == .linear { filter |= 0x4 }
            if key.minFilter == .linear { filter |= 0x10 }
            if key.maxAnisotropy > 1 { filter = 0x55 }
            if key.compare != .never { filter |= 0x80 }
            description.Filter = D3D11_FILTER(rawValue: filter)
            description.AddressU = key.s.d3d
            description.AddressV = key.t.d3d
            description.AddressW = key.r.d3d
            description.MipLODBias = 0
            description.MaxAnisotropy = UINT(key.maxAnisotropy)
            description.ComparisonFunc = key.compare == .never ? D3D11_COMPARISON_NEVER : key.compare.d3d
            let usesZero = [key.s, key.t, key.r].contains(.clampToZero)
            let border: (Float, Float, Float, Float)
            switch usesZero ? .transparentBlack : key.borderColor {
            case .transparentBlack: border = (0, 0, 0, 0)
            case .opaqueBlack: border = (0, 0, 0, 1)
            case .opaqueWhite: border = (1, 1, 1, 1)
            }
            description.BorderColor = border
            if key.mipFilter == .notMipmapped {
                description.MinLOD = 0
                description.MaxLOD = 0
            } else {
                description.MinLOD = key.lodMinClamp
                description.MaxLOD = key.lodMaxClamp
            }
            return comMake("ID3D11Device::CreateSamplerState") { device.call.CreateSamplerState(device.pointer, &description, $0) }
        }
    }

    func blend(_ key: BlendKey) -> ComPtr<ID3D11BlendState> {
        cached(\.blends, key) {
            var description = D3D11_BLEND_DESC()
            description.AlphaToCoverageEnable = windowsBool(key.alphaToCoverage)
            description.IndependentBlendEnable = true
            withUnsafeMutableBytes(of: &description.RenderTarget) { raw in
                let targets = raw.bindMemory(to: D3D11_RENDER_TARGET_BLEND_DESC.self)
                for index in 0..<targets.count {
                    let attachment = index < key.attachments.count ? key.attachments[index] : BlendAttachmentKey()
                    var target = D3D11_RENDER_TARGET_BLEND_DESC()
                    target.BlendEnable = windowsBool(attachment.enabled)
                    // Direct3D validates the factors even when blending is off.
                    target.SrcBlend = attachment.enabled ? attachment.sourceRGB.d3dColor : D3D11_BLEND_ONE
                    target.DestBlend = attachment.enabled ? attachment.destinationRGB.d3dColor : D3D11_BLEND_ZERO
                    target.BlendOp = attachment.rgbOperation.d3d
                    target.SrcBlendAlpha = attachment.enabled ? attachment.sourceAlpha.d3dAlpha : D3D11_BLEND_ONE
                    target.DestBlendAlpha = attachment.enabled ? attachment.destinationAlpha.d3dAlpha : D3D11_BLEND_ZERO
                    target.BlendOpAlpha = attachment.alphaOperation.d3d
                    target.RenderTargetWriteMask = MTLColorWriteMask(rawValue: attachment.writeMask).d3d
                    targets[index] = target
                }
            }
            return comMake("ID3D11Device::CreateBlendState") { device.call.CreateBlendState(device.pointer, &description, $0) }
        }
    }
}

// MARK: Depth-stencil and sampler state objects

final class DepthStencilState: NSObject, MTLDepthStencilState, @unchecked Sendable {
    let device: any MTLDevice
    let label: String?
    let key: DepthStencilKey
    let state: ComPtr<ID3D11DepthStencilState>

    init(device: Direct3DDevice, descriptor: MTLDepthStencilDescriptor) {
        self.device = device
        label = descriptor.label
        var key = DepthStencilKey()
        key.depthCompare = descriptor.depthCompareFunction
        key.depthWrite = descriptor.isDepthWriteEnabled
        let front = descriptor.frontFaceStencil.map(StencilFaceKey.init) ?? StencilFaceKey()
        let back = descriptor.backFaceStencil.map(StencilFaceKey.init) ?? StencilFaceKey()
        key.front = front
        key.back = back
        key.stencilEnabled = !(front.isTrivial && back.isTrivial)
        // Direct3D 11 has one pair of stencil masks for both faces.
        let masks = [descriptor.frontFaceStencil, descriptor.backFaceStencil].compactMap { $0 }
            .map { (UInt8(truncatingIfNeeded: $0.readMask), UInt8(truncatingIfNeeded: $0.writeMask)) }
        if let first = masks.first {
            if masks.contains(where: { $0 != first }) {
                unimplemented(case: "different front and back stencil masks on Direct3D 11")
            }
            key.readMask = first.0
            key.writeMask = first.1
        }
        self.key = key
        state = device.states.depthStencil(key)
        super.init()
    }
}

final class SamplerState: NSObject, MTLSamplerState, @unchecked Sendable {
    let device: any MTLDevice
    let label: String?
    let state: ComPtr<ID3D11SamplerState>

    init(device: Direct3DDevice, descriptor: MTLSamplerDescriptor) {
        self.device = device
        label = descriptor.label
        state = device.states.sampler(SamplerKey(descriptor))
        super.init()
    }
}

// MARK: Compiled shaders

/// A shader compiled from one translated entry point.
final class CompiledShader: @unchecked Sendable {
    let code: [UInt8]
    let vertex: ComPtr<ID3D11VertexShader>?
    let pixel: ComPtr<ID3D11PixelShader>?
    let geometry: ComPtr<ID3D11GeometryShader>?

    init(code: [UInt8], vertex: ComPtr<ID3D11VertexShader>? = nil, pixel: ComPtr<ID3D11PixelShader>? = nil,
         geometry: ComPtr<ID3D11GeometryShader>? = nil) {
        self.code = code
        self.vertex = vertex
        self.pixel = pixel
        self.geometry = geometry
    }
}

/// HLSL that `D3DCompile` rejected.
struct ShaderCompileError: Error, CustomStringConvertible {
    var function: String
    var messages: String
    var description: String { "Direct3D could not compile '\(function)': \(messages)" }
}

/// Compiled shaders by their HLSL, entry point and profile.
final class ShaderCache: @unchecked Sendable {
    private struct Key: Hashable {
        var hlsl: String
        var entry: String
        var profile: String
    }

    private let lock = NSLock()
    private var compiled: [Key: CompiledShader] = [:]
    private var translated: [String: ShaderLibrary] = [:]
    /// How many times `D3DCompile` has run, for tests of the cache.
    private(set) var compileCount = 0

    /// The translation of a library's source, made once per source text.
    func translation(of source: String) throws -> ShaderLibrary {
        lock.lock()
        if let library = translated[source] {
            lock.unlock()
            return library
        }
        lock.unlock()
        let library = try ShaderTranslator.translate(source)
        lock.lock()
        translated[source] = library
        lock.unlock()
        return library
    }

    func shader(hlsl: String, entry: String, profile: String, name: String,
                device: ComPtr<ID3D11Device>) throws -> CompiledShader {
        let key = Key(hlsl: hlsl, entry: entry, profile: profile)
        lock.lock()
        if let shader = compiled[key] {
            lock.unlock()
            return shader
        }
        lock.unlock()

        var code: UnsafeMutablePointer<ID3DBlob>?
        var errors: UnsafeMutablePointer<ID3DBlob>?
        let status = hlsl.withCString { source in
            name.withCString { sourceName in
                entry.withCString { entryName in
                    profile.withCString { profileName in
                        D3DCompile(source, SIZE_T(strlen(source)), sourceName, nil, nil, entryName, profileName, 0, 0,
                                   &code, &errors)
                    }
                }
            }
        }
        let codeBlob = code.map { ComPtr(owning: $0) }
        let errorBlob = errors.map { ComPtr(owning: $0) }
        guard status >= 0, let codeBlob else {
            throw ShaderCompileError(function: name, messages: errorBlob.map(blobText) ?? "D3DCompile failed with \(status)")
        }
        let bytes = Array(blobBytes(codeBlob))
        let shader: CompiledShader = try bytes.withUnsafeBytes { raw in
            let base = raw.baseAddress
            let size = SIZE_T(raw.count)
            switch profile.prefix(2) {
            case "vs":
                return CompiledShader(code: bytes, vertex: try comCreate("CreateVertexShader(\(name))") {
                    device.call.CreateVertexShader(device.pointer, base, size, nil, $0)
                })
            case "ps":
                return CompiledShader(code: bytes, pixel: try comCreate("CreatePixelShader(\(name))") {
                    device.call.CreatePixelShader(device.pointer, base, size, nil, $0)
                })
            default:
                return CompiledShader(code: bytes, geometry: try comCreate("CreateGeometryShader(\(name))") {
                    device.call.CreateGeometryShader(device.pointer, base, size, nil, $0)
                })
            }
        }
        lock.lock()
        defer { lock.unlock() }
        compileCount += 1
        if let existing = compiled[key] { return existing }
        compiled[key] = shader
        return shader
    }
}

// MARK: Constant buffers

/// Small constant buffers, by size. A command buffer takes one for each
/// constant-buffer binding of its draws and gives them all back when it
/// completes.
final class ConstantBufferPool: @unchecked Sendable {
    private let device: ComPtr<ID3D11Device>
    private let lock = NSLock()
    private var idle: [Int: [ComPtr<ID3D11Buffer>]] = [:]

    init(device: ComPtr<ID3D11Device>) {
        self.device = device
    }

    /// A constant buffer of `size` bytes, a multiple of 16.
    func take(size: Int) -> ComPtr<ID3D11Buffer> {
        precondition(size > 0 && size % 16 == 0)
        lock.lock()
        if let buffer = idle[size]?.popLast() {
            lock.unlock()
            return buffer
        }
        lock.unlock()
        var description = D3D11_BUFFER_DESC()
        description.ByteWidth = UINT(size)
        description.Usage = D3D11_USAGE_DEFAULT
        description.BindFlags = flags(D3D11_BIND_CONSTANT_BUFFER)
        return comMake("ID3D11Device::CreateBuffer(constant, \(size) bytes)") {
            device.call.CreateBuffer(device.pointer, &description, nil, $0)
        }
    }

    func giveBack(_ buffers: [(size: Int, buffer: ComPtr<ID3D11Buffer>)]) {
        lock.lock()
        for (size, buffer) in buffers { idle[size, default: []].append(buffer) }
        lock.unlock()
    }
}
