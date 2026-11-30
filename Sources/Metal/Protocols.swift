// The protocols of Metal's object model: a device and the objects it vends.
//
// Where Apple's requirement has a default argument, the protocol declares the
// full form and an extension adds the shorter one, because a protocol
// requirement cannot carry a default value.

// MARK: Device

/// A GPU: the source of every other Metal object.
public protocol MTLDevice: NSObjectProtocol, Sendable {
    var name: String { get }
    /// A value that identifies the device for as long as the process runs.
    var registryID: UInt64 { get }
    var isLowPower: Bool { get }
    var isHeadless: Bool { get }
    var isRemovable: Bool { get }
    var hasUnifiedMemory: Bool { get }
    var maxBufferLength: Int { get }
    /// The memory, in bytes, that the process has allocated through this device.
    var currentAllocatedSize: Int { get }

    func supportsTextureSampleCount(_ sampleCount: Int) -> Bool

    func makeCommandQueue() -> (any MTLCommandQueue)?
    func makeCommandQueue(maxCommandBufferCount: Int) -> (any MTLCommandQueue)?

    /// A new buffer of zeros.
    func makeBuffer(length: Int, options: MTLResourceOptions) -> (any MTLBuffer)?
    /// A new buffer holding a copy of `length` bytes at `pointer`.
    func makeBuffer(bytes pointer: UnsafeRawPointer, length: Int, options: MTLResourceOptions) -> (any MTLBuffer)?

    func makeTexture(descriptor: MTLTextureDescriptor) -> (any MTLTexture)?

    /// Compiles Metal Shading Language source into a library.
    func makeLibrary(source: String, options: MTLCompileOptions?) throws -> any MTLLibrary

    func makeRenderPipelineState(descriptor: MTLRenderPipelineDescriptor) throws -> any MTLRenderPipelineState

    func makeDepthStencilState(descriptor: MTLDepthStencilDescriptor) -> (any MTLDepthStencilState)?
    func makeSamplerState(descriptor: MTLSamplerDescriptor) -> (any MTLSamplerState)?
}

extension MTLDevice {
    public func makeBuffer(length: Int) -> (any MTLBuffer)? {
        makeBuffer(length: length, options: [])
    }

    public func makeBuffer(bytes pointer: UnsafeRawPointer, length: Int) -> (any MTLBuffer)? {
        makeBuffer(bytes: pointer, length: length, options: [])
    }
}

// MARK: Commands

/// A queue that orders command buffers for a device to execute.
public protocol MTLCommandQueue: NSObjectProtocol, Sendable {
    var label: String? { get set }
    var device: any MTLDevice { get }

    func makeCommandBuffer() -> (any MTLCommandBuffer)?
}

/// A block a command buffer calls when it is scheduled or completed.
public typealias MTLCommandBufferHandler = @Sendable (any MTLCommandBuffer) -> Void

/// A container of encoded commands that a device executes as one unit.
public protocol MTLCommandBuffer: NSObjectProtocol, Sendable {
    var device: any MTLDevice { get }
    var commandQueue: any MTLCommandQueue { get }
    var retainedReferences: Bool { get }
    var label: String? { get set }
    var status: MTLCommandBufferStatus { get }
    /// What went wrong, when `status` is `error`.
    var error: (any Error)? { get }
    /// When the GPU started and finished executing the buffer, in seconds.
    var gpuStartTime: TimeInterval { get }
    var gpuEndTime: TimeInterval { get }

    func enqueue()
    func commit()
    func addScheduledHandler(_ block: @escaping MTLCommandBufferHandler)
    func addCompletedHandler(_ block: @escaping MTLCommandBufferHandler)

    /// Presents a drawable as soon as the buffer is scheduled.
    func present(_ drawable: any MTLDrawable)
    func present(_ drawable: any MTLDrawable, atTime presentationTime: TimeInterval)

    func waitUntilScheduled()
    func waitUntilCompleted()

    func makeRenderCommandEncoder(descriptor renderPassDescriptor: MTLRenderPassDescriptor)
        -> (any MTLRenderCommandEncoder)?

    func pushDebugGroup(_ string: String)
    func popDebugGroup()
}

/// An object that writes commands into a command buffer.
public protocol MTLCommandEncoder: NSObjectProtocol, Sendable {
    var device: any MTLDevice { get }
    var label: String? { get set }

    /// Declares that the encoder has written all of its commands.
    func endEncoding()

    func insertDebugSignpost(_ string: String)
    func pushDebugGroup(_ string: String)
    func popDebugGroup()
}

/// An encoder of the drawing commands of one render pass.
public protocol MTLRenderCommandEncoder: MTLCommandEncoder {
    func setRenderPipelineState(_ pipelineState: any MTLRenderPipelineState)

    // Vertex function arguments.
    /// Copies `length` bytes at `bytes` into a buffer for the vertex function.
    func setVertexBytes(_ bytes: UnsafeRawPointer, length: Int, index: Int)
    func setVertexBuffer(_ buffer: (any MTLBuffer)?, offset: Int, index: Int)
    func setVertexBufferOffset(_ offset: Int, index: Int)
    func setVertexTexture(_ texture: (any MTLTexture)?, index: Int)

    // Fragment function arguments.
    /// Copies `length` bytes at `bytes` into a buffer for the fragment function.
    func setFragmentBytes(_ bytes: UnsafeRawPointer, length: Int, index: Int)
    func setFragmentBuffer(_ buffer: (any MTLBuffer)?, offset: Int, index: Int)
    func setFragmentBufferOffset(_ offset: Int, index: Int)
    func setFragmentTexture(_ texture: (any MTLTexture)?, index: Int)

    // Samplers.
    func setVertexSamplerState(_ sampler: (any MTLSamplerState)?, index: Int)
    func setFragmentSamplerState(_ sampler: (any MTLSamplerState)?, index: Int)

    // Depth and stencil.
    func setDepthStencilState(_ depthStencilState: (any MTLDepthStencilState)?)
    func setStencilReferenceValue(_ referenceValue: UInt32)
    func setStencilReferenceValues(front frontReferenceValue: UInt32, back backReferenceValue: UInt32)

    // Rasterisation state.
    func setViewport(_ viewport: MTLViewport)
    func setScissorRect(_ rect: MTLScissorRect)
    func setFrontFacing(_ frontFacingWinding: MTLWinding)
    func setCullMode(_ cullMode: MTLCullMode)
    func setDepthClipMode(_ depthClipMode: MTLDepthClipMode)
    func setDepthBias(_ depthBias: Float, slopeScale: Float, clamp: Float)
    func setTriangleFillMode(_ fillMode: MTLTriangleFillMode)
    func setBlendColor(red: Float, green: Float, blue: Float, alpha: Float)

    // Drawing.
    func drawPrimitives(type primitiveType: MTLPrimitiveType, vertexStart: Int, vertexCount: Int)
    func drawPrimitives(type primitiveType: MTLPrimitiveType, vertexStart: Int, vertexCount: Int, instanceCount: Int)
    func drawIndexedPrimitives(type primitiveType: MTLPrimitiveType, indexCount: Int, indexType: MTLIndexType,
                               indexBuffer: any MTLBuffer, indexBufferOffset: Int)
    func drawIndexedPrimitives(type primitiveType: MTLPrimitiveType, indexCount: Int, indexType: MTLIndexType,
                               indexBuffer: any MTLBuffer, indexBufferOffset: Int, instanceCount: Int)
}

// MARK: Resources

/// Memory a device allocates: a buffer or a texture.
public protocol MTLResource: NSObjectProtocol, Sendable {
    var label: String? { get set }
    var device: any MTLDevice { get }
    var cpuCacheMode: MTLCPUCacheMode { get }
    var storageMode: MTLStorageMode { get }
    var hazardTrackingMode: MTLHazardTrackingMode { get }
    var resourceOptions: MTLResourceOptions { get }
    /// The size in bytes of the memory the resource occupies.
    var allocatedSize: Int { get }
}

/// Untyped memory for shader arguments and vertex and index data.
public protocol MTLBuffer: MTLResource {
    var length: Int { get }

    /// The processor's view of the buffer's memory. Private buffers have none.
    func contents() -> UnsafeMutableRawPointer

    /// Tells a managed buffer that the processor changed a range of its bytes.
    func didModifyRange(_ range: Range<Int>)
}

/// Formatted image data.
public protocol MTLTexture: MTLResource {
    var textureType: MTLTextureType { get }
    var pixelFormat: MTLPixelFormat { get }
    var width: Int { get }
    var height: Int { get }
    var depth: Int { get }
    var mipmapLevelCount: Int { get }
    var sampleCount: Int { get }
    var arrayLength: Int { get }
    var usage: MTLTextureUsage { get }
    /// True for a texture that can only be a render target, such as a
    /// drawable's texture when its layer is framebuffer-only.
    var isFramebufferOnly: Bool { get }
    /// The texture this one is a view of.
    var parent: (any MTLTexture)? { get }

    /// Copies the pixels of a region of a two-dimensional texture into memory.
    func getBytes(_ pixelBytes: UnsafeMutableRawPointer, bytesPerRow: Int, from region: MTLRegion,
                  mipmapLevel level: Int)
    func getBytes(_ pixelBytes: UnsafeMutableRawPointer, bytesPerRow: Int, bytesPerImage: Int, from region: MTLRegion,
                  mipmapLevel level: Int, slice: Int)

    /// Copies pixels from memory into a region of a two-dimensional texture.
    func replace(region: MTLRegion, mipmapLevel level: Int, withBytes pixelBytes: UnsafeRawPointer, bytesPerRow: Int)
    func replace(region: MTLRegion, mipmapLevel level: Int, slice: Int, withBytes pixelBytes: UnsafeRawPointer,
                 bytesPerRow: Int, bytesPerImage: Int)

    /// A texture that reinterprets this one's pixels in another format.
    func makeTextureView(pixelFormat: MTLPixelFormat) -> (any MTLTexture)?
}

// MARK: Shaders and pipelines

/// A collection of compiled shader functions.
public protocol MTLLibrary: NSObjectProtocol, Sendable {
    var label: String? { get set }
    var device: any MTLDevice { get }
    var functionNames: [String] { get }

    func makeFunction(name functionName: String) -> (any MTLFunction)?
}

/// One compiled shader function.
public protocol MTLFunction: NSObjectProtocol, Sendable {
    var label: String? { get set }
    var device: any MTLDevice { get }
    var functionType: MTLFunctionType { get }
    var name: String { get }
}

/// A compiled render pipeline: the graphics functions and the configuration
/// a render pass draws with.
public protocol MTLRenderPipelineState: NSObjectProtocol, Sendable {
    var label: String? { get }
    var device: any MTLDevice { get }
}

/// The depth and stencil tests a render pass applies.
public protocol MTLDepthStencilState: NSObjectProtocol, Sendable {
    var label: String? { get }
    var device: any MTLDevice { get }
}

/// How a shader reads a texture through a sampler.
public protocol MTLSamplerState: NSObjectProtocol, Sendable {
    var label: String? { get }
    var device: any MTLDevice { get }
}

// MARK: Drawables

/// A block a drawable calls after it has been shown.
public typealias MTLDrawablePresentedHandler = (any MTLDrawable) -> Void

/// A displayable render target, such as the next frame of a layer.
public protocol MTLDrawable: NSObjectProtocol, Sendable {
    func present()
    func present(at presentationTime: TimeInterval)
    func present(afterMinimumDuration duration: TimeInterval)
    func addPresentedHandler(_ block: @escaping MTLDrawablePresentedHandler)

    /// When the drawable was shown, in host time seconds; 0 until then.
    var presentedTime: TimeInterval { get }
    /// A number that grows with each drawable its layer vends.
    var drawableID: Int { get }
}
