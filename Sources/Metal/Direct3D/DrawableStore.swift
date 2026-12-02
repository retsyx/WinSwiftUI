// The drawables behind a CAMetalLayer, made on the Metal device. While the
// layer is shown by a platform element they are the buffers of a flip-model
// swap chain made for composition (it needs no window); otherwise they are
// textures of the store's own, so that off-screen layers and tests work.
//
// The swap chain is the layer's: the element only shows it. Resizing and
// presenting run on the submission queue, which owns the immediate context.

import Foundation
import WinSDK
import WinSDK.DirectX.Direct3D11
import WinSDK.DirectX._DXGI

/// Not Apple API: the drawables of one `CAMetalLayer`. QuartzCore's layer
/// owns one and asks it for the next drawable's texture.
public final class _MTLDrawableStore: @unchecked Sendable {
    /// What the layer asks for.
    public struct Configuration: Equatable, Sendable {
        public var width: Int
        public var height: Int
        public var pixelFormat: MTLPixelFormat
        public var framebufferOnly: Bool
        /// Two or three.
        public var bufferCount: Int
        public var opaque: Bool
        /// Whether to use a swap chain, for a layer a platform element shows.
        public var swapChain: Bool
        /// Pixels per point of the window that shows the swap chain. The
        /// swap chain is scaled by its inverse, so that pixels map one to one.
        public var scale: Double

        public init(width: Int, height: Int, pixelFormat: MTLPixelFormat, framebufferOnly: Bool, bufferCount: Int,
                    opaque: Bool, swapChain: Bool, scale: Double) {
            self.width = width
            self.height = height
            self.pixelFormat = pixelFormat
            self.framebufferOnly = framebufferOnly
            self.bufferCount = bufferCount
            self.opaque = opaque
            self.swapChain = swapChain
            self.scale = scale
        }
    }

    private let device: Direct3DDevice
    private let condition = NSCondition()
    private var configuration: Configuration?
    private var chain: ComPtr<IDXGISwapChain1>?
    private var backBuffer: Texture?
    /// The size of the swap chain's buffers.
    private var chainSize = (0, 0)
    private var appliedScale: Double = 1
    private var resizePending = false
    private var textures: [Texture] = []
    private var nextTexture = 0
    private var outstanding = 0
    private var presented: Texture?
    private var presentCount = 0
    /// How many swap chains the store has made. Each new one takes the
    /// place of the one the element shows.
    private var chainGeneration = 0

    public init(device: any MTLDevice) {
        self.device = ours(device, as: Direct3DDevice.self, "The layer's device")
    }

    public var metalDevice: any MTLDevice { device }

    /// The swap chain, as an `IDXGISwapChain1 *` with no reference added,
    /// while the store has one.
    public var swapChain: UnsafeMutableRawPointer? {
        condition.lock()
        defer { condition.unlock() }
        return chain?.raw
    }

    /// The swap chain with a reference added for the caller, which gives it
    /// back with `releaseSwapChain(_:)`; nil while the store has none.
    public func retainedSwapChain() -> UnsafeMutableRawPointer? {
        condition.lock()
        defer { condition.unlock() }
        guard let chain else { return nil }
        comAddRef(chain.raw)
        return chain.raw
    }

    /// Counts the swap chains the store has made: when it changes, the store
    /// has a new swap chain, which the layer hands to its element. A resize
    /// can make one as well as `configure(_:)`.
    public var swapChainGeneration: Int {
        condition.lock()
        defer { condition.unlock() }
        return chainGeneration
    }

    /// Gives back a reference `retainedSwapChain()` added.
    public static func releaseSwapChain(_ swapChain: UnsafeMutableRawPointer) {
        comRelease(swapChain)
    }

    /// The texture presented last, and how many presentations there have
    /// been. For off-screen layers and tests.
    public var lastPresented: (texture: (any MTLTexture)?, count: Int) {
        condition.lock()
        defer { condition.unlock() }
        return (presented, presentCount)
    }

    /// Applies the layer's settings. Returns true when it made a new swap
    /// chain (or dropped one), which the layer then hands to its element.
    @discardableResult
    public func configure(_ wanted: Configuration) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        // The same settings change nothing, unless making the swap chain
        // failed the last time: then it is tried again.
        guard wanted != configuration || (wanted.swapChain && chain == nil) else { return false }
        let previous = configuration
        configuration = wanted
        let rebuild = previous == nil || previous!.swapChain != wanted.swapChain || previous!.pixelFormat != wanted.pixelFormat
            || previous!.framebufferOnly != wanted.framebufferOnly || previous!.bufferCount != wanted.bufferCount
            || previous!.opaque != wanted.opaque
        let resized = previous.map { $0.width != wanted.width || $0.height != wanted.height } ?? false
        if !wanted.swapChain {
            textures = []
            nextTexture = 0
            let hadChain = chain != nil
            if hadChain { dropSwapChain() }
            return hadChain
        }
        if rebuild || chain == nil {
            if chain != nil { dropSwapChain() }
            textures = []
            makeSwapChain(wanted)
            return true
        }
        if resized { resizePending = true }
        if wanted.scale != appliedScale { applyScale(wanted.scale) }
        return false
    }

    /// The texture of the next drawable: waits while the configured number
    /// of drawables are out, up to `timeout` seconds (forever when nil).
    /// Nil when none became free in time, or the store is not configured.
    public func acquire(timeout: Double?) -> (any MTLTexture)? {
        condition.lock()
        defer { condition.unlock() }
        guard let configuration, configuration.width > 0, configuration.height > 0 else { return nil }
        let deadline = timeout.map { Date().addingTimeInterval($0) }
        while outstanding >= max(1, configuration.bufferCount) {
            if let deadline {
                if !condition.wait(until: deadline) { return nil }
            } else {
                condition.wait()
            }
        }
        if configuration.swapChain {
            if resizePending {
                resizeSwapChain(configuration)
                // The lock was let go while resizing: look again.
                guard self.configuration == configuration else { return nil }
            }
            guard let backBuffer else { return nil }
            outstanding += 1
            return backBuffer
        }
        if textures.isEmpty {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: configuration.pixelFormat, width: configuration.width,
                                                                      height: configuration.height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            for _ in 0..<max(1, configuration.bufferCount) {
                guard let texture = Texture(device: device, descriptor: descriptor, framebufferOnly: configuration.framebufferOnly) else {
                    return nil
                }
                textures.append(texture)
            }
        }
        let texture = textures[nextTexture % textures.count]
        nextTexture += 1
        outstanding += 1
        return texture
    }

    /// Gives back a drawable's place, whether it was presented or dropped.
    public func relinquish() {
        condition.lock()
        outstanding = max(0, outstanding - 1)
        condition.broadcast()
        condition.unlock()
    }

    /// Shows `texture`: presents the swap chain, or records the texture as
    /// the one shown. Call on the device's submission queue
    /// (`_MTLEnqueueOnSubmissionQueue`), after the commands that drew it.
    public func presentOnSubmissionQueue(_ texture: any MTLTexture, syncInterval: Int) {
        precondition(device.submission.isCurrent, "presenting off the submission queue")
        condition.lock()
        let chain = (texture as AnyObject) === backBuffer ? self.chain : nil
        // A swap chain's buffer is not kept: resizing needs every reference gone.
        presented = chain == nil ? texture as? Texture : nil
        presentCount += 1
        condition.unlock()
        if let chain {
            let status = chain.call.Present(chain.pointer, UINT(max(0, min(4, syncInterval))), 0)
            if status < 0 {
                FileHandle.standardError.write(Data("WSUMetal: \(Direct3DError(call: "IDXGISwapChain1::Present", status: status))\n".utf8))
            }
        }
    }

    // MARK: The swap chain. Called with the condition locked.

    private func makeSwapChain(_ configuration: Configuration) {
        guard configuration.width > 0, configuration.height > 0 else { return }
        let format: DXGI_FORMAT
        switch configuration.pixelFormat {
        case .bgra8Unorm, .bgra8Unorm_srgb: format = DXGI_FORMAT_B8G8R8A8_UNORM
        case .rgba8Unorm, .rgba8Unorm_srgb: format = DXGI_FORMAT_R8G8B8A8_UNORM
        case .rgba16Float: format = DXGI_FORMAT_R16G16B16A16_FLOAT
        case .rgb10a2Unorm: format = DXGI_FORMAT_R10G10B10A2_UNORM
        default: unimplemented(case: "a CAMetalLayer with pixel format \(configuration.pixelFormat) on Direct3D 11")
        }
        let d3d = device.d3d
        guard let dxgi = d3d.query(IID_IDXGIDevice, as: IDXGIDevice.self),
              let adapter = try? comCreate("IDXGIDevice::GetAdapter", { (out: UnsafeMutablePointer<UnsafeMutablePointer<IDXGIAdapter>?>) in
                  dxgi.call.GetAdapter(dxgi.pointer, out)
              }) else {
            fatalError("WSUMetal: the Direct3D device has no DXGI adapter")
        }
        var factoryID = IID_IDXGIFactory2
        var factoryPointer: UnsafeMutableRawPointer?
        must(adapter.call.GetParent(adapter.pointer, &factoryID, &factoryPointer), "IDXGIAdapter::GetParent(IDXGIFactory2)")
        let factory = ComPtr(owning: factoryPointer!.assumingMemoryBound(to: IDXGIFactory2.self))
        var description = DXGI_SWAP_CHAIN_DESC1()
        description.Width = UINT(configuration.width)
        description.Height = UINT(configuration.height)
        description.Format = format
        description.Stereo = false
        description.SampleDesc = DXGI_SAMPLE_DESC(Count: 1, Quality: 0)
        description.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT | (configuration.framebufferOnly ? 0 : DXGI_USAGE_SHADER_INPUT)
        description.BufferCount = UINT(max(2, min(3, configuration.bufferCount)))
        description.Scaling = DXGI_SCALING_STRETCH
        description.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL
        description.AlphaMode = configuration.opaque ? DXGI_ALPHA_MODE_IGNORE : DXGI_ALPHA_MODE_PREMULTIPLIED
        description.Flags = 0
        let unknown = d3d.raw.assumingMemoryBound(to: IUnknown.self)
        let made: ComPtr<IDXGISwapChain1>
        do {
            made = try comCreate("IDXGIFactory2::CreateSwapChainForComposition") {
                factory.call.CreateSwapChainForComposition(factory.pointer, unknown, &description, nil, $0)
            }
        } catch {
            // The layer then has no drawable to give, as when a display sleeps.
            FileHandle.standardError.write(Data("WSUMetal: \(error)\n".utf8))
            return
        }
        chain = made
        chainGeneration += 1
        chainSize = (configuration.width, configuration.height)
        appliedScale = 1
        if configuration.scale != 1 { applyScale(configuration.scale) }
        wrapBackBuffer(configuration)
    }

    private func wrapBackBuffer(_ configuration: Configuration) {
        guard let chain else { return }
        var textureID = IID_ID3D11Texture2D
        var buffer: UnsafeMutableRawPointer?
        must(chain.call.GetBuffer(chain.pointer, 0, &textureID, &buffer), "IDXGISwapChain1::GetBuffer")
        let resource = ComPtr(owning: buffer!.assumingMemoryBound(to: ID3D11Texture2D.self))
        backBuffer = Texture(device: device, wrapping: resource, pixelFormat: configuration.pixelFormat, width: configuration.width,
                             height: configuration.height, framebufferOnly: configuration.framebufferOnly)
    }

    /// Resizes the buffers between frames, on the submission queue. Lets go
    /// of the lock while it waits for the queue, since what runs there
    /// (presenting, dropping drawables) takes it.
    ///
    /// Direct3D resizes a swap chain's buffers only when nothing holds one.
    /// Metal lets a drawable's texture outlive its frame (a renderer may keep
    /// the last pass it drew, and with it the texture it resolved into), and
    /// after `drawableSize` changes the next drawable has the new size
    /// whatever still holds an old one. So when the buffers cannot be
    /// resized, a new swap chain of the new size takes the old one's place,
    /// and the layer hands it to its element (`swapChainGeneration`). The old
    /// one lives on while anything holds its buffer.
    private func resizeSwapChain(_ configuration: Configuration) {
        guard let chain else { return }
        // The store's own reference goes first.
        backBuffer = nil
        condition.unlock()
        let resized: Bool = device.submission.sync { context in
            context.call.ClearState(context.pointer)
            context.call.Flush(context.pointer)
            let status = chain.call.ResizeBuffers(chain.pointer, 0, UINT(configuration.width), UINT(configuration.height),
                                                  DXGI_FORMAT_UNKNOWN, 0)
            return status >= 0
        }
        condition.lock()
        guard self.chain === chain else { return }
        resizePending = false
        if resized {
            chainSize = (configuration.width, configuration.height)
            wrapBackBuffer(configuration)
            return
        }
        // Released on the submission queue, after any frame that presents it.
        self.chain = nil
        device.submission.async { _ in withExtendedLifetime(chain) {} }
        makeSwapChain(configuration)
    }

    private func applyScale(_ scale: Double) {
        guard let chain, scale > 0, let chain2 = chain.query(IID_IDXGISwapChain2, as: IDXGISwapChain2.self) else { return }
        var transform = DXGI_MATRIX_3X2_F(_11: FLOAT(1 / scale), _12: 0, _21: 0, _22: FLOAT(1 / scale), _31: 0, _32: 0)
        if chain2.call.SetMatrixTransform(chain2.pointer, &transform) >= 0 { appliedScale = scale }
    }

    private func dropSwapChain() {
        let old = chain
        backBuffer = nil
        chain = nil
        resizePending = false
        // Released on the submission queue, after any frame that presents it.
        device.submission.async { _ in withExtendedLifetime(old) {} }
    }
}
