// The Metal device: one Direct3D 11 device per process.

import Foundation
import ShimSupport
import WSUShaderTranslator
import WinSDK
import WinSDK.DirectX.Direct3D11
import WinSDK.DirectX._DXGI

final class Direct3DDevice: NSObject, MTLDevice, @unchecked Sendable {
    /// The process's device, made on first use; nil when no Direct3D 11
    /// device at all can be made.
    static let shared: Direct3DDevice? = {
        do {
            return try Direct3DDevice(environment: ProcessInfo.processInfo.environment)
        } catch {
            FileHandle.standardError.write(Data("WSUMetal: no Direct3D 11 device: \(error)\n".utf8))
            return nil
        }
    }()

    let d3d: ComPtr<ID3D11Device>
    let submission: SubmissionQueue
    let name: String
    let registryID: UInt64
    /// Whether this is the software rasterizer.
    let isWARP: Bool
    let hasUnifiedMemory: Bool
    let featureLevel: D3D_FEATURE_LEVEL

    var isLowPower: Bool { false }
    var isHeadless: Bool { isWARP }
    var isRemovable: Bool { false }
    /// Direct3D 11 guarantees resources of 128 MiB.
    var maxBufferLength: Int { 128 << 20 }

    private let allocated = Counter()
    var currentAllocatedSize: Int { allocated.value }
    func noteAllocation(_ bytes: Int) { allocated.add(bytes) }

    let states: StateCache
    let shaders = ShaderCache()
    let constantPool: ConstantBufferPool
    private let contextLock = NSLock()
    private var idleDeferredContexts: [ComPtr<ID3D11DeviceContext>] = []

    private init(environment: [String: String]) throws {
        let wantWARP = environment["WSU_METAL_DEVICE"]?.lowercased() == "warp"
        let levels: [D3D_FEATURE_LEVEL] = [D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0]
        func create(_ driver: D3D_DRIVER_TYPE) throws -> (ComPtr<ID3D11Device>, ComPtr<ID3D11DeviceContext>, D3D_FEATURE_LEVEL) {
            var device: UnsafeMutablePointer<ID3D11Device>?
            var context: UnsafeMutablePointer<ID3D11DeviceContext>?
            var level = D3D_FEATURE_LEVEL_11_0
            let status = levels.withUnsafeBufferPointer { levels in
                D3D11CreateDevice(nil, driver, nil, flags(D3D11_CREATE_DEVICE_BGRA_SUPPORT), levels.baseAddress,
                                  UINT(levels.count), UINT(D3D11_SDK_VERSION), &device, &level, &context)
            }
            let ownedDevice = device.map { ComPtr(owning: $0) }
            let ownedContext = context.map { ComPtr(owning: $0) }
            try check(status, "D3D11CreateDevice")
            guard let ownedDevice, let ownedContext else { throw Direct3DError(call: "D3D11CreateDevice", status: comNoObject) }
            return (ownedDevice, ownedContext, level)
        }
        var made: (ComPtr<ID3D11Device>, ComPtr<ID3D11DeviceContext>, D3D_FEATURE_LEVEL)?
        var warp = wantWARP
        if !wantWARP { made = try? create(D3D_DRIVER_TYPE_HARDWARE) }
        if made == nil {
            warp = true
            made = try create(D3D_DRIVER_TYPE_WARP)
        }
        let (device, context, level) = made!
        d3d = device
        featureLevel = level
        isWARP = warp
        submission = SubmissionQueue(context: context)

        var description = DXGI_ADAPTER_DESC()
        if let dxgi = device.query(IID_IDXGIDevice, as: IDXGIDevice.self),
           let adapter = try? comCreate("IDXGIDevice::GetAdapter", { dxgi.call.GetAdapter(dxgi.pointer, $0) }) as ComPtr<IDXGIAdapter> {
            _ = adapter.call.GetDesc(adapter.pointer, &description)
        }
        name = String(wideTuple: description.Description)
        registryID = UInt64(UInt32(bitPattern: description.AdapterLuid.HighPart)) << 32 | UInt64(description.AdapterLuid.LowPart)
        hasUnifiedMemory = warp || description.DedicatedVideoMemory == 0
        states = StateCache(device: device)
        constantPool = ConstantBufferPool(device: device)
        super.init()
    }

    override var description: String { "<WSUMetal device \(name)\(isWARP ? " (WARP)" : "")>" }

    // MARK: Deferred contexts

    /// A deferred context to record a command buffer into.
    func takeDeferredContext() -> ComPtr<ID3D11DeviceContext> {
        contextLock.lock()
        if let context = idleDeferredContexts.popLast() {
            contextLock.unlock()
            return context
        }
        contextLock.unlock()
        return comMake("ID3D11Device::CreateDeferredContext") { d3d.call.CreateDeferredContext(d3d.pointer, 0, $0) }
    }

    /// Takes back a deferred context whose command list has been finished,
    /// which leaves it in its default state.
    func returnDeferredContext(_ context: ComPtr<ID3D11DeviceContext>) {
        contextLock.lock()
        idleDeferredContexts.append(context)
        contextLock.unlock()
    }

    // MARK: Shared resources for encoders

    private let resourceLock = NSLock()
    private var drawParameterViews: [UInt32: ComPtr<ID3D11ShaderResourceView>] = [:]
    private var resolveScratches: [ScratchKey: ComPtr<ID3D11Texture2D>] = [:]

    private struct ScratchKey: Hashable {
        var format: Int32
        var width: Int
        var height: Int
    }

    /// A raw buffer holding a draw's first vertex, for vertex functions that
    /// read `[[vertex_id]]` (see `TranslatedEntryPoint.usesDrawParameters`).
    func drawParameters(firstVertex: UInt32) -> ComPtr<ID3D11ShaderResourceView> {
        resourceLock.lock()
        defer { resourceLock.unlock() }
        if let view = drawParameterViews[firstVertex] { return view }
        var values: [UInt32] = [firstVertex, 0, 0, 0]
        var description = D3D11_BUFFER_DESC()
        description.ByteWidth = 16
        description.Usage = D3D11_USAGE_IMMUTABLE
        description.BindFlags = flags(D3D11_BIND_SHADER_RESOURCE)
        description.MiscFlags = flags(D3D11_RESOURCE_MISC_BUFFER_ALLOW_RAW_VIEWS)
        let buffer: ComPtr<ID3D11Buffer> = values.withUnsafeMutableBytes { bytes in
            var initial = D3D11_SUBRESOURCE_DATA(pSysMem: bytes.baseAddress, SysMemPitch: 0, SysMemSlicePitch: 0)
            return comMake("ID3D11Device::CreateBuffer(draw parameters)") {
                d3d.call.CreateBuffer(d3d.pointer, &description, &initial, $0)
            }
        }
        var viewDescription = D3D11_SHADER_RESOURCE_VIEW_DESC()
        viewDescription.Format = DXGI_FORMAT_R32_TYPELESS
        viewDescription.ViewDimension = D3D11_SRV_DIMENSION_BUFFEREX
        viewDescription.BufferEx.FirstElement = 0
        viewDescription.BufferEx.NumElements = 4
        viewDescription.BufferEx.Flags = flags(D3D11_BUFFEREX_SRV_FLAG_RAW)
        let resource = buffer.raw.assumingMemoryBound(to: ID3D11Resource.self)
        let view: ComPtr<ID3D11ShaderResourceView> = comMake("ID3D11Device::CreateShaderResourceView(draw parameters)") {
            d3d.call.CreateShaderResourceView(d3d.pointer, resource, &viewDescription, $0)
        }
        drawParameterViews[firstVertex] = view
        return view
    }

    /// A single-sample texture to resolve a multisample texture into when
    /// the resolve texture has another size. Shared: within a command list
    /// each use is a resolve followed at once by a copy out.
    func resolveScratch(format: PixelFormatInfo, width: Int, height: Int) -> ComPtr<ID3D11Texture2D> {
        let key = ScratchKey(format: format.resource.rawValue, width: width, height: height)
        resourceLock.lock()
        defer { resourceLock.unlock() }
        if let texture = resolveScratches[key] { return texture }
        var description = D3D11_TEXTURE2D_DESC()
        description.Width = UINT(width)
        description.Height = UINT(height)
        description.MipLevels = 1
        description.ArraySize = 1
        description.Format = format.resource
        description.SampleDesc = DXGI_SAMPLE_DESC(Count: 1, Quality: 0)
        description.Usage = D3D11_USAGE_DEFAULT
        description.BindFlags = 0
        let texture: ComPtr<ID3D11Texture2D> = comMake("ID3D11Device::CreateTexture2D(resolve scratch)") {
            d3d.call.CreateTexture2D(d3d.pointer, &description, nil, $0)
        }
        resolveScratches[key] = texture
        return texture
    }

    // MARK: MTLDevice

    func supportsTextureSampleCount(_ sampleCount: Int) -> Bool {
        guard sampleCount > 1 else { return sampleCount == 1 }
        var levels: UINT = 0
        let status = d3d.call.CheckMultisampleQualityLevels(d3d.pointer, DXGI_FORMAT_B8G8R8A8_UNORM, UINT(sampleCount), &levels)
        return status >= 0 && levels > 0
    }

    func makeCommandQueue() -> (any MTLCommandQueue)? {
        CommandQueue(device: self, maxCommandBufferCount: 64)
    }

    func makeCommandQueue(maxCommandBufferCount: Int) -> (any MTLCommandQueue)? {
        CommandQueue(device: self, maxCommandBufferCount: maxCommandBufferCount)
    }

    func makeBuffer(length: Int, options: MTLResourceOptions) -> (any MTLBuffer)? {
        guard length >= 0, length <= maxBufferLength else { return nil }
        return Buffer(device: self, length: length, options: options, bytes: nil)
    }

    func makeBuffer(bytes pointer: UnsafeRawPointer, length: Int, options: MTLResourceOptions) -> (any MTLBuffer)? {
        guard length >= 0, length <= maxBufferLength else { return nil }
        return Buffer(device: self, length: length, options: options, bytes: pointer)
    }

    func makeTexture(descriptor: MTLTextureDescriptor) -> (any MTLTexture)? {
        Texture(device: self, descriptor: descriptor)
    }

    func makeLibrary(source: String, options: MTLCompileOptions?) throws -> any MTLLibrary {
        try Library(device: self, source: source, options: options)
    }

    func makeRenderPipelineState(descriptor: MTLRenderPipelineDescriptor) throws -> any MTLRenderPipelineState {
        try RenderPipelineState(device: self, descriptor: descriptor)
    }

    func makeDepthStencilState(descriptor: MTLDepthStencilDescriptor) -> (any MTLDepthStencilState)? {
        DepthStencilState(device: self, descriptor: descriptor)
    }

    func makeSamplerState(descriptor: MTLSamplerDescriptor) -> (any MTLSamplerState)? {
        SamplerState(device: self, descriptor: descriptor)
    }
}

/// An integer several threads add to.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func add(_ amount: Int) {
        lock.lock()
        current += amount
        lock.unlock()
    }
}

/// Extracts a value from an object that is not ours to cast, such as a
/// protocol existential handed to the encoder, or stops with a message.
func ours<T>(_ object: Any, as type: T.Type, _ what: @autoclosure () -> String) -> T {
    guard let value = object as? T else {
        fatalError("WSUMetal: \(what()) was not made by this Metal device")
    }
    return value
}
