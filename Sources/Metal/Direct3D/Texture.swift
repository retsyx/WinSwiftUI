// MTLTexture over Direct3D 11: a two-dimensional texture, multisampled or
// not. `replace` uploads at once and `getBytes` reads through a staging copy;
// both run on the submission queue, after everything committed before them,
// so both are synchronous as Metal's are.

import Foundation
import WinSDK
import WinSDK.DirectX.Direct3D11

final class Texture: NSObject, MTLTexture, @unchecked Sendable {
    let owner: Direct3DDevice
    let resource: ComPtr<ID3D11Texture2D>
    let textureType: MTLTextureType
    let pixelFormat: MTLPixelFormat
    let width: Int
    let height: Int
    let mipmapLevelCount: Int
    let sampleCount: Int
    let arrayLength: Int
    let usage: MTLTextureUsage
    let storageMode: MTLStorageMode
    let cpuCacheMode: MTLCPUCacheMode
    let hazardTrackingMode: MTLHazardTrackingMode
    let isFramebufferOnly: Bool
    let info: PixelFormatInfo
    /// The texture this one is a view of.
    private let parentTexture: Texture?
    private let accountedBytes: Int

    private let lock = NSLock()
    private var storedLabel: String?
    private var shaderView: ComPtr<ID3D11ShaderResourceView>?
    private var targetViews: [Int: ComPtr<ID3D11RenderTargetView>] = [:]
    private var depthViews: [Int: ComPtr<ID3D11DepthStencilView>] = [:]

    /// Whether the resource is someone else's, typed as they made it (a swap
    /// chain's buffer), instead of one of this module's typeless textures.
    let isWrapped: Bool

    init?(device: Direct3DDevice, descriptor: MTLTextureDescriptor, framebufferOnly: Bool = false) {
        switch descriptor.textureType {
        case .type2D, .type2DMultisample: break
        default: unimplemented(case: "MTLTextureType.\(descriptor.textureType) on Direct3D 11")
        }
        guard descriptor.width > 0, descriptor.height > 0, descriptor.arrayLength == 1, descriptor.depth == 1 else { return nil }
        let info = PixelFormatInfo.of(descriptor.pixelFormat)
        let usage = descriptor.usage
        let unknown = usage.isEmpty
        var bind: UINT = 0
        if unknown || usage.contains(.shaderRead) || usage.contains(.shaderWrite) || usage.contains(.pixelFormatView) {
            bind |= flags(D3D11_BIND_SHADER_RESOURCE)
        }
        if unknown || usage.contains(.renderTarget) {
            if info.isDepth {
                bind |= flags(D3D11_BIND_DEPTH_STENCIL)
            } else if info.renderable {
                bind |= flags(D3D11_BIND_RENDER_TARGET)
            }
        }
        var description = D3D11_TEXTURE2D_DESC()
        description.Width = UINT(descriptor.width)
        description.Height = UINT(descriptor.height)
        description.MipLevels = UINT(max(1, descriptor.mipmapLevelCount))
        description.ArraySize = 1
        description.Format = info.resource
        description.SampleDesc = DXGI_SAMPLE_DESC(Count: UINT(max(1, descriptor.sampleCount)), Quality: 0)
        description.Usage = D3D11_USAGE_DEFAULT
        description.BindFlags = bind
        let d3d = device.d3d
        guard let made = try? comCreate("ID3D11Device::CreateTexture2D", { (out: UnsafeMutablePointer<UnsafeMutablePointer<ID3D11Texture2D>?>) in
            d3d.call.CreateTexture2D(d3d.pointer, &description, nil, out)
        }) else { return nil }
        owner = device
        resource = made
        textureType = descriptor.textureType
        pixelFormat = descriptor.pixelFormat
        width = descriptor.width
        height = descriptor.height
        mipmapLevelCount = max(1, descriptor.mipmapLevelCount)
        sampleCount = max(1, descriptor.sampleCount)
        arrayLength = 1
        self.usage = usage
        storageMode = descriptor.storageMode
        cpuCacheMode = descriptor.cpuCacheMode
        hazardTrackingMode = descriptor.hazardTrackingMode
        isFramebufferOnly = framebufferOnly
        isWrapped = false
        self.info = info
        parentTexture = nil
        var bytes = 0
        for level in 0..<mipmapLevelCount {
            bytes += max(1, width >> level) * max(1, height >> level) * info.bytesPerPixel * sampleCount
        }
        accountedBytes = bytes
        device.noteAllocation(bytes)
        super.init()
    }

    /// A texture over an existing Direct3D texture, such as a swap chain's
    /// back buffer, viewed as `pixelFormat`.
    init(device: Direct3DDevice, wrapping resource: ComPtr<ID3D11Texture2D>, pixelFormat: MTLPixelFormat,
         width: Int, height: Int, framebufferOnly: Bool) {
        owner = device
        self.resource = resource
        textureType = .type2D
        self.pixelFormat = pixelFormat
        self.width = width
        self.height = height
        mipmapLevelCount = 1
        sampleCount = 1
        arrayLength = 1
        usage = framebufferOnly ? .renderTarget : [.renderTarget, .shaderRead]
        storageMode = .private
        cpuCacheMode = .defaultCache
        hazardTrackingMode = .default
        isFramebufferOnly = framebufferOnly
        isWrapped = true
        info = PixelFormatInfo.of(pixelFormat)
        parentTexture = nil
        accountedBytes = 0
        super.init()
    }

    /// A view of `parent` in another format of the same Direct3D family.
    private init(viewing parent: Texture, as pixelFormat: MTLPixelFormat, info: PixelFormatInfo) {
        owner = parent.owner
        resource = parent.resource
        textureType = parent.textureType
        self.pixelFormat = pixelFormat
        width = parent.width
        height = parent.height
        mipmapLevelCount = parent.mipmapLevelCount
        sampleCount = parent.sampleCount
        arrayLength = parent.arrayLength
        usage = parent.usage
        storageMode = parent.storageMode
        cpuCacheMode = parent.cpuCacheMode
        hazardTrackingMode = parent.hazardTrackingMode
        isFramebufferOnly = parent.isFramebufferOnly
        isWrapped = parent.isWrapped
        self.info = info
        parentTexture = parent
        accountedBytes = 0
        super.init()
    }

    deinit {
        if accountedBytes > 0 { owner.noteAllocation(-accountedBytes) }
    }

    // MARK: MTLResource

    var device: any MTLDevice { owner }

    var label: String? {
        get { lock.lock(); defer { lock.unlock() }; return storedLabel }
        set { lock.lock(); storedLabel = newValue; lock.unlock() }
    }

    var resourceOptions: MTLResourceOptions {
        MTLResourceOptions(rawValue: cpuCacheMode.rawValue | storageMode.rawValue << 4 | hazardTrackingMode.rawValue << 8)
    }

    var allocatedSize: Int { accountedBytes }

    // MARK: MTLTexture

    var depth: Int { 1 }
    var parent: (any MTLTexture)? { parentTexture }

    func makeTextureView(pixelFormat format: MTLPixelFormat) -> (any MTLTexture)? {
        let viewInfo = PixelFormatInfo.of(format)
        // Direct3D 11 views a texture in another format only when both are
        // in the typeless family the texture was made with.
        guard viewInfo.isDepth == info.isDepth, viewInfo.resource == info.resource else {
            unimplemented(case: "a view of a \(pixelFormat) texture as \(format), which Direct3D 11 cannot make")
        }
        return Texture(viewing: self, as: format, info: viewInfo)
    }

    func replace(region: MTLRegion, mipmapLevel level: Int, withBytes pixelBytes: UnsafeRawPointer, bytesPerRow: Int) {
        replace(region: region, mipmapLevel: level, slice: 0, withBytes: pixelBytes, bytesPerRow: bytesPerRow,
                bytesPerImage: bytesPerRow * region.size.height)
    }

    func replace(region: MTLRegion, mipmapLevel level: Int, slice: Int, withBytes pixelBytes: UnsafeRawPointer,
                 bytesPerRow: Int, bytesPerImage: Int) {
        precondition(sampleCount == 1, "replace(region:) on a multisample texture")
        guard !info.isDepth else {
            unimplemented(case: "replace(region:) on a depth texture (\(pixelFormat)) on Direct3D 11")
        }
        guard region.size.width > 0, region.size.height > 0 else { return }
        checkRegion(region, level: level)
        var box = D3D11_BOX(left: UINT(region.origin.x), top: UINT(region.origin.y), front: 0,
                            right: UINT(region.origin.x + region.size.width), bottom: UINT(region.origin.y + region.size.height),
                            back: 1)
        let subresource = UINT(level + slice * mipmapLevelCount)
        let target = resource.raw.assumingMemoryBound(to: ID3D11Resource.self)
        owner.submission.sync { context in
            context.call.UpdateSubresource(context.pointer, target, subresource, &box, pixelBytes, UINT(bytesPerRow),
                                           UINT(bytesPerImage))
        }
    }

    func getBytes(_ pixelBytes: UnsafeMutableRawPointer, bytesPerRow: Int, from region: MTLRegion, mipmapLevel level: Int) {
        getBytes(pixelBytes, bytesPerRow: bytesPerRow, bytesPerImage: bytesPerRow * region.size.height, from: region,
                 mipmapLevel: level, slice: 0)
    }

    func getBytes(_ pixelBytes: UnsafeMutableRawPointer, bytesPerRow: Int, bytesPerImage: Int, from region: MTLRegion,
                  mipmapLevel level: Int, slice: Int) {
        precondition(sampleCount == 1, "getBytes on a multisample texture")
        guard !info.hasStencil else {
            unimplemented(case: "getBytes on a depth-stencil texture (\(pixelFormat))")
        }
        guard region.size.width > 0, region.size.height > 0 else { return }
        checkRegion(region, level: level)
        let bpp = info.bytesPerPixel
        let rowBytes = region.size.width * bpp
        precondition(bytesPerRow >= rowBytes, "bytesPerRow \(bytesPerRow) is less than a row of the region, \(rowBytes)")
        let levelWidth = max(1, width >> level), levelHeight = max(1, height >> level)
        // Direct3D copies depth textures only whole.
        let whole = info.isDepth
        var description = D3D11_TEXTURE2D_DESC()
        resource.call.GetDesc(resource.pointer, &description)
        description.Width = UINT(whole ? levelWidth : region.size.width)
        description.Height = UINT(whole ? levelHeight : region.size.height)
        description.MipLevels = 1
        description.ArraySize = 1
        description.SampleDesc = DXGI_SAMPLE_DESC(Count: 1, Quality: 0)
        description.Usage = D3D11_USAGE_STAGING
        description.BindFlags = 0
        description.CPUAccessFlags = flags(D3D11_CPU_ACCESS_READ)
        description.MiscFlags = 0
        let d3d = owner.d3d
        let staging: ComPtr<ID3D11Texture2D> = comMake("ID3D11Device::CreateTexture2D(staging)") {
            d3d.call.CreateTexture2D(d3d.pointer, &description, nil, $0)
        }
        let source = resource.raw.assumingMemoryBound(to: ID3D11Resource.self)
        let destination = staging.raw.assumingMemoryBound(to: ID3D11Resource.self)
        let subresource = UINT(level + slice * mipmapLevelCount)
        owner.submission.sync { context in
            if whole {
                context.call.CopySubresourceRegion(context.pointer, destination, 0, 0, 0, 0, source, subresource, nil)
            } else {
                var box = D3D11_BOX(left: UINT(region.origin.x), top: UINT(region.origin.y), front: 0,
                                    right: UINT(region.origin.x + region.size.width),
                                    bottom: UINT(region.origin.y + region.size.height), back: 1)
                context.call.CopySubresourceRegion(context.pointer, destination, 0, 0, 0, 0, source, subresource, &box)
            }
            var mapped = D3D11_MAPPED_SUBRESOURCE()
            must(context.call.Map(context.pointer, destination, 0, D3D11_MAP_READ, 0, &mapped), "ID3D11DeviceContext::Map(staging)")
            defer { context.call.Unmap(context.pointer, destination, 0) }
            let originX = whole ? region.origin.x : 0, originY = whole ? region.origin.y : 0
            let rows = mapped.pData!
            for row in 0..<region.size.height {
                (pixelBytes + row * bytesPerRow).copyMemory(from: rows + (originY + row) * Int(mapped.RowPitch) + originX * bpp,
                                                            byteCount: rowBytes)
            }
        }
    }

    private func checkRegion(_ region: MTLRegion, level: Int) {
        precondition(level >= 0 && level < mipmapLevelCount, "mipmap level \(level) of a texture with \(mipmapLevelCount)")
        let levelWidth = max(1, width >> level), levelHeight = max(1, height >> level)
        precondition(region.origin.x >= 0 && region.origin.y >= 0 && region.origin.x + region.size.width <= levelWidth
                     && region.origin.y + region.size.height <= levelHeight && region.origin.z == 0 && region.size.depth <= 1,
                     "region \(region) is outside the \(levelWidth)x\(levelHeight) texture")
    }

    // MARK: Views

    /// The view a shader reads the texture through.
    func shaderResourceView() -> ComPtr<ID3D11ShaderResourceView> {
        lock.lock()
        defer { lock.unlock() }
        if let shaderView { return shaderView }
        var description = D3D11_SHADER_RESOURCE_VIEW_DESC()
        description.Format = info.view
        if sampleCount > 1 {
            description.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2DMS
        } else {
            description.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D
            description.Texture2D.MostDetailedMip = 0
            description.Texture2D.MipLevels = UINT(mipmapLevelCount)
        }
        let d3d = owner.d3d
        let target = resource.raw.assumingMemoryBound(to: ID3D11Resource.self)
        let view: ComPtr<ID3D11ShaderResourceView> = comMake("ID3D11Device::CreateShaderResourceView(\(pixelFormat))") {
            d3d.call.CreateShaderResourceView(d3d.pointer, target, &description, $0)
        }
        shaderView = view
        return view
    }

    /// The view that renders into mipmap level `level`.
    func renderTargetView(level: Int) -> ComPtr<ID3D11RenderTargetView> {
        precondition(!info.isDepth, "a \(pixelFormat) texture as a colour attachment")
        lock.lock()
        defer { lock.unlock() }
        if let view = targetViews[level] { return view }
        var description = D3D11_RENDER_TARGET_VIEW_DESC()
        description.Format = info.view
        if sampleCount > 1 {
            description.ViewDimension = D3D11_RTV_DIMENSION_TEXTURE2DMS
        } else {
            description.ViewDimension = D3D11_RTV_DIMENSION_TEXTURE2D
            description.Texture2D.MipSlice = UINT(level)
        }
        let d3d = owner.d3d
        let target = resource.raw.assumingMemoryBound(to: ID3D11Resource.self)
        let view: ComPtr<ID3D11RenderTargetView> = comMake("ID3D11Device::CreateRenderTargetView(\(pixelFormat))") {
            d3d.call.CreateRenderTargetView(d3d.pointer, target, &description, $0)
        }
        targetViews[level] = view
        return view
    }

    /// The view that renders depth and stencil into mipmap level `level`.
    func depthStencilView(level: Int) -> ComPtr<ID3D11DepthStencilView> {
        guard let format = info.depthStencilView else {
            fatalError("WSUMetal: a \(pixelFormat) texture as a depth or stencil attachment")
        }
        lock.lock()
        defer { lock.unlock() }
        if let view = depthViews[level] { return view }
        var description = D3D11_DEPTH_STENCIL_VIEW_DESC()
        description.Format = format
        if sampleCount > 1 {
            description.ViewDimension = D3D11_DSV_DIMENSION_TEXTURE2DMS
        } else {
            description.ViewDimension = D3D11_DSV_DIMENSION_TEXTURE2D
            description.Texture2D.MipSlice = UINT(level)
        }
        let d3d = owner.d3d
        let target = resource.raw.assumingMemoryBound(to: ID3D11Resource.self)
        let view: ComPtr<ID3D11DepthStencilView> = comMake("ID3D11Device::CreateDepthStencilView(\(pixelFormat))") {
            d3d.call.CreateDepthStencilView(d3d.pointer, target, &description, $0)
        }
        depthViews[level] = view
        return view
    }

    /// The Direct3D subresource index of a mipmap level.
    func subresource(level: Int) -> UINT { UINT(level) }

    var d3dResource: UnsafeMutablePointer<ID3D11Resource> { resource.raw.assumingMemoryBound(to: ID3D11Resource.self) }
}
