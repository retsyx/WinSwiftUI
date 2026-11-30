// Descriptor classes of Metal. They are plain data: a device reads them when
// it creates the object they describe.

// MARK: Textures

/// The properties of a texture to create.
open class MTLTextureDescriptor: NSObject, NSCopying {
    /// A descriptor for a two-dimensional texture. With `mipmapped`, the
    /// descriptor asks for a full chain of mipmap levels.
    open class func texture2DDescriptor(pixelFormat: MTLPixelFormat, width: Int, height: Int,
                                        mipmapped: Bool) -> MTLTextureDescriptor {
        let descriptor = MTLTextureDescriptor()
        descriptor.pixelFormat = pixelFormat
        descriptor.width = width
        descriptor.height = height
        if mipmapped { descriptor.mipmapLevelCount = fullMipmapLevelCount(max(width, height)) }
        return descriptor
    }

    /// A descriptor for a cube texture whose faces are `size` pixels square.
    open class func textureCubeDescriptor(pixelFormat: MTLPixelFormat, size: Int,
                                          mipmapped: Bool) -> MTLTextureDescriptor {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .typeCube
        descriptor.pixelFormat = pixelFormat
        descriptor.width = size
        descriptor.height = size
        if mipmapped { descriptor.mipmapLevelCount = fullMipmapLevelCount(size) }
        return descriptor
    }

    private static func fullMipmapLevelCount(_ largestSide: Int) -> Int {
        largestSide < 1 ? 1 : Int.bitWidth - largestSide.leadingZeroBitCount
    }

    open var textureType: MTLTextureType = .type2D
    open var pixelFormat: MTLPixelFormat = .rgba8Unorm
    open var width: Int = 1
    open var height: Int = 1
    open var depth: Int = 1
    open var mipmapLevelCount: Int = 1
    open var sampleCount: Int = 1
    open var arrayLength: Int = 1
    open var cpuCacheMode: MTLCPUCacheMode = .defaultCache
    /// Defaults to the value Apple documents for macOS.
    open var storageMode: MTLStorageMode = .managed
    open var hazardTrackingMode: MTLHazardTrackingMode = .default
    open var usage: MTLTextureUsage = .shaderRead
    open var allowGPUOptimizedContents: Bool = true

    /// The cache mode, storage mode and hazard tracking mode as one value.
    open var resourceOptions: MTLResourceOptions {
        get {
            MTLResourceOptions(rawValue: cpuCacheMode.rawValue | storageMode.rawValue << 4
                               | hazardTrackingMode.rawValue << 8)
        }
        set {
            cpuCacheMode = MTLCPUCacheMode(rawValue: newValue.rawValue & 0xF) ?? .defaultCache
            storageMode = MTLStorageMode(rawValue: (newValue.rawValue >> 4) & 0xF) ?? .shared
            hazardTrackingMode = MTLHazardTrackingMode(rawValue: (newValue.rawValue >> 8) & 0x3) ?? .default
        }
    }

    public override init() {
        super.init()
    }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = MTLTextureDescriptor()
        copy.textureType = textureType
        copy.pixelFormat = pixelFormat
        copy.width = width
        copy.height = height
        copy.depth = depth
        copy.mipmapLevelCount = mipmapLevelCount
        copy.sampleCount = sampleCount
        copy.arrayLength = arrayLength
        copy.cpuCacheMode = cpuCacheMode
        copy.storageMode = storageMode
        copy.hazardTrackingMode = hazardTrackingMode
        copy.usage = usage
        copy.allowGPUOptimizedContents = allowGPUOptimizedContents
        return copy
    }
}

// MARK: Render passes

/// A render target of a render pass, and what happens to its contents at the
/// start and the end of the pass.
open class MTLRenderPassAttachmentDescriptor: NSObject, NSCopying {
    open var texture: (any MTLTexture)?
    open var level: Int = 0
    open var slice: Int = 0
    open var depthPlane: Int = 0
    /// The texture that receives the resolved samples of a multisample `texture`.
    open var resolveTexture: (any MTLTexture)?
    open var resolveLevel: Int = 0
    open var resolveSlice: Int = 0
    open var resolveDepthPlane: Int = 0
    open var loadAction: MTLLoadAction = .dontCare
    open var storeAction: MTLStoreAction = .dontCare
    open var storeActionOptions: MTLStoreActionOptions = []

    public override init() {
        super.init()
    }

    /// Copies the properties declared on this class into `other`.
    func copyAttachment(to other: MTLRenderPassAttachmentDescriptor) {
        other.texture = texture
        other.level = level
        other.slice = slice
        other.depthPlane = depthPlane
        other.resolveTexture = resolveTexture
        other.resolveLevel = resolveLevel
        other.resolveSlice = resolveSlice
        other.resolveDepthPlane = resolveDepthPlane
        other.loadAction = loadAction
        other.storeAction = storeAction
        other.storeActionOptions = storeActionOptions
    }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = MTLRenderPassAttachmentDescriptor()
        copyAttachment(to: copy)
        return copy
    }
}

/// A colour render target of a render pass. Its contents are kept at the end
/// of the pass unless `storeAction` says otherwise.
open class MTLRenderPassColorAttachmentDescriptor: MTLRenderPassAttachmentDescriptor {
    /// The colour the attachment is cleared to when `loadAction` is `clear`.
    /// Defaults to opaque black.
    open var clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

    public override init() {
        super.init()
        storeAction = .store
    }

    open override func copy(with zone: NSZone? = nil) -> Any {
        let copy = MTLRenderPassColorAttachmentDescriptor()
        copyAttachment(to: copy)
        copy.clearColor = clearColor
        return copy
    }
}

/// The depth render target of a render pass. It is cleared at the start of
/// the pass unless `loadAction` says otherwise.
open class MTLRenderPassDepthAttachmentDescriptor: MTLRenderPassAttachmentDescriptor {
    /// The depth the attachment is cleared to when `loadAction` is `clear`.
    open var clearDepth: Double = 1
    open var depthResolveFilter: MTLMultisampleDepthResolveFilter = .sample0

    public override init() {
        super.init()
        loadAction = .clear
    }

    open override func copy(with zone: NSZone? = nil) -> Any {
        let copy = MTLRenderPassDepthAttachmentDescriptor()
        copyAttachment(to: copy)
        copy.clearDepth = clearDepth
        copy.depthResolveFilter = depthResolveFilter
        return copy
    }
}

/// The stencil render target of a render pass. It is cleared at the start of
/// the pass unless `loadAction` says otherwise.
open class MTLRenderPassStencilAttachmentDescriptor: MTLRenderPassAttachmentDescriptor {
    /// The value the attachment is cleared to when `loadAction` is `clear`.
    open var clearStencil: UInt32 = 0
    open var stencilResolveFilter: MTLMultisampleStencilResolveFilter = .sample0

    public override init() {
        super.init()
        loadAction = .clear
    }

    open override func copy(with zone: NSZone? = nil) -> Any {
        let copy = MTLRenderPassStencilAttachmentDescriptor()
        copyAttachment(to: copy)
        copy.clearStencil = clearStencil
        copy.stencilResolveFilter = stencilResolveFilter
        return copy
    }
}

/// The colour attachments of a render pass, by index. Reading an index that
/// has not been set gives a new default descriptor.
open class MTLRenderPassColorAttachmentDescriptorArray: NSObject {
    /// The number of colour attachments a render pass can have.
    static let capacity = 8

    var storage: [Int: MTLRenderPassColorAttachmentDescriptor] = [:]

    public override init() {
        super.init()
    }

    /// The descriptor at an index. Assigning nil restores the default.
    open subscript(attachmentIndex: Int) -> MTLRenderPassColorAttachmentDescriptor! {
        get {
            precondition((0..<Self.capacity).contains(attachmentIndex), "colour attachment index out of range")
            if let existing = storage[attachmentIndex] { return existing }
            let created = MTLRenderPassColorAttachmentDescriptor()
            storage[attachmentIndex] = created
            return created
        }
        set {
            precondition((0..<Self.capacity).contains(attachmentIndex), "colour attachment index out of range")
            storage[attachmentIndex] = newValue
        }
    }
}

/// The render targets of a render pass.
open class MTLRenderPassDescriptor: NSObject, NSCopying {
    public override init() {
        super.init()
    }

    // Internal so that the device reads what was set without creating defaults.
    var colors = MTLRenderPassColorAttachmentDescriptorArray()
    var depth: MTLRenderPassDepthAttachmentDescriptor?
    var stencil: MTLRenderPassStencilAttachmentDescriptor?

    open var colorAttachments: MTLRenderPassColorAttachmentDescriptorArray { colors }

    /// The depth attachment. Assigning nil restores the default.
    open var depthAttachment: MTLRenderPassDepthAttachmentDescriptor! {
        get {
            if let depth { return depth }
            let created = MTLRenderPassDepthAttachmentDescriptor()
            depth = created
            return created
        }
        set { depth = newValue }
    }

    /// The stencil attachment. Assigning nil restores the default.
    open var stencilAttachment: MTLRenderPassStencilAttachmentDescriptor! {
        get {
            if let stencil { return stencil }
            let created = MTLRenderPassStencilAttachmentDescriptor()
            stencil = created
            return created
        }
        set { stencil = newValue }
    }

    /// The buffer that receives visibility results.
    open var visibilityResultBuffer: (any MTLBuffer)?
    open var renderTargetArrayLength: Int = 0
    /// The width in pixels to restrict rendering to, or 0 for the full width
    /// of the attachments.
    open var renderTargetWidth: Int = 0
    /// The height in pixels to restrict rendering to, or 0 for the full
    /// height of the attachments.
    open var renderTargetHeight: Int = 0
    open var defaultRasterSampleCount: Int = 0

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = MTLRenderPassDescriptor()
        for (index, attachment) in colors.storage {
            copy.colors.storage[index] = (attachment.copy() as! MTLRenderPassColorAttachmentDescriptor)
        }
        copy.depth = depth.map { $0.copy() as! MTLRenderPassDepthAttachmentDescriptor }
        copy.stencil = stencil.map { $0.copy() as! MTLRenderPassStencilAttachmentDescriptor }
        copy.visibilityResultBuffer = visibilityResultBuffer
        copy.renderTargetArrayLength = renderTargetArrayLength
        copy.renderTargetWidth = renderTargetWidth
        copy.renderTargetHeight = renderTargetHeight
        copy.defaultRasterSampleCount = defaultRasterSampleCount
        return copy
    }
}

// MARK: Render pipelines

/// A colour render target of a render pipeline, and how the pipeline blends
/// into it.
open class MTLRenderPipelineColorAttachmentDescriptor: NSObject, NSCopying {
    open var pixelFormat: MTLPixelFormat = .invalid
    open var isBlendingEnabled: Bool = false
    open var sourceRGBBlendFactor: MTLBlendFactor = .one
    open var destinationRGBBlendFactor: MTLBlendFactor = .zero
    open var rgbBlendOperation: MTLBlendOperation = .add
    open var sourceAlphaBlendFactor: MTLBlendFactor = .one
    open var destinationAlphaBlendFactor: MTLBlendFactor = .zero
    open var alphaBlendOperation: MTLBlendOperation = .add
    open var writeMask: MTLColorWriteMask = .all

    public override init() {
        super.init()
    }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = MTLRenderPipelineColorAttachmentDescriptor()
        copy.pixelFormat = pixelFormat
        copy.isBlendingEnabled = isBlendingEnabled
        copy.sourceRGBBlendFactor = sourceRGBBlendFactor
        copy.destinationRGBBlendFactor = destinationRGBBlendFactor
        copy.rgbBlendOperation = rgbBlendOperation
        copy.sourceAlphaBlendFactor = sourceAlphaBlendFactor
        copy.destinationAlphaBlendFactor = destinationAlphaBlendFactor
        copy.alphaBlendOperation = alphaBlendOperation
        copy.writeMask = writeMask
        return copy
    }
}

/// The colour attachments of a render pipeline, by index. Reading an index
/// that has not been set gives a new default descriptor.
open class MTLRenderPipelineColorAttachmentDescriptorArray: NSObject {
    var storage: [Int: MTLRenderPipelineColorAttachmentDescriptor] = [:]

    public override init() {
        super.init()
    }

    /// The descriptor at an index. Assigning nil restores the default.
    open subscript(attachmentIndex: Int) -> MTLRenderPipelineColorAttachmentDescriptor! {
        get {
            precondition((0..<MTLRenderPassColorAttachmentDescriptorArray.capacity).contains(attachmentIndex),
                         "colour attachment index out of range")
            if let existing = storage[attachmentIndex] { return existing }
            let created = MTLRenderPipelineColorAttachmentDescriptor()
            storage[attachmentIndex] = created
            return created
        }
        set {
            precondition((0..<MTLRenderPassColorAttachmentDescriptorArray.capacity).contains(attachmentIndex),
                         "colour attachment index out of range")
            storage[attachmentIndex] = newValue
        }
    }
}

/// The shader functions and render target formats of a render pipeline to create.
open class MTLRenderPipelineDescriptor: NSObject, NSCopying {
    public override init() {
        super.init()
    }

    private var colors = MTLRenderPipelineColorAttachmentDescriptorArray()

    open var label: String?
    open var vertexFunction: (any MTLFunction)?
    open var fragmentFunction: (any MTLFunction)?
    /// How the vertex function's `[[stage_in]]` attributes are fetched.
    open var vertexDescriptor: MTLVertexDescriptor?
    /// The number of samples in each pixel of the render targets.
    open var rasterSampleCount: Int = 1
    open var isAlphaToCoverageEnabled: Bool = false
    open var isAlphaToOneEnabled: Bool = false
    open var isRasterizationEnabled: Bool = true
    open var colorAttachments: MTLRenderPipelineColorAttachmentDescriptorArray { colors }
    open var depthAttachmentPixelFormat: MTLPixelFormat = .invalid
    open var stencilAttachmentPixelFormat: MTLPixelFormat = .invalid
    open var inputPrimitiveTopology: MTLPrimitiveTopologyClass = .unspecified

    /// Restores every property to its default.
    open func reset() {
        label = nil
        vertexFunction = nil
        fragmentFunction = nil
        vertexDescriptor = nil
        rasterSampleCount = 1
        isAlphaToCoverageEnabled = false
        isAlphaToOneEnabled = false
        isRasterizationEnabled = true
        colors = MTLRenderPipelineColorAttachmentDescriptorArray()
        depthAttachmentPixelFormat = .invalid
        stencilAttachmentPixelFormat = .invalid
        inputPrimitiveTopology = .unspecified
    }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = MTLRenderPipelineDescriptor()
        copy.label = label
        copy.vertexFunction = vertexFunction
        copy.fragmentFunction = fragmentFunction
        copy.vertexDescriptor = vertexDescriptor.map { $0.copy() as! MTLVertexDescriptor }
        copy.rasterSampleCount = rasterSampleCount
        copy.isAlphaToCoverageEnabled = isAlphaToCoverageEnabled
        copy.isAlphaToOneEnabled = isAlphaToOneEnabled
        copy.isRasterizationEnabled = isRasterizationEnabled
        for (index, attachment) in colors.storage {
            copy.colors.storage[index] = (attachment.copy() as! MTLRenderPipelineColorAttachmentDescriptor)
        }
        copy.depthAttachmentPixelFormat = depthAttachmentPixelFormat
        copy.stencilAttachmentPixelFormat = stencilAttachmentPixelFormat
        copy.inputPrimitiveTopology = inputPrimitiveTopology
        return copy
    }
}

// MARK: Vertex input

/// Where one attribute of a vertex function's `[[stage_in]]` input comes from.
open class MTLVertexAttributeDescriptor: NSObject, NSCopying {
    open var format: MTLVertexFormat = .invalid
    /// The attribute's offset in bytes from the start of its vertex's data.
    open var offset: Int = 0
    /// The index of the vertex buffer the attribute is read from.
    open var bufferIndex: Int = 0

    public override init() {
        super.init()
    }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = MTLVertexAttributeDescriptor()
        copy.format = format
        copy.offset = offset
        copy.bufferIndex = bufferIndex
        return copy
    }
}

/// The attributes of a vertex descriptor, by attribute index. Reading an
/// index that has not been set gives a new default descriptor.
open class MTLVertexAttributeDescriptorArray: NSObject {
    /// The number of attributes a vertex function can have.
    static let capacity = 31

    var storage: [Int: MTLVertexAttributeDescriptor] = [:]

    public override init() {
        super.init()
    }

    open subscript(attributeIndex: Int) -> MTLVertexAttributeDescriptor! {
        get {
            precondition((0..<Self.capacity).contains(attributeIndex), "vertex attribute index out of range")
            if let existing = storage[attributeIndex] { return existing }
            let created = MTLVertexAttributeDescriptor()
            storage[attributeIndex] = created
            return created
        }
        set {
            precondition((0..<Self.capacity).contains(attributeIndex), "vertex attribute index out of range")
            storage[attributeIndex] = newValue
        }
    }
}

/// How the vertices of one vertex buffer are laid out and stepped through.
open class MTLVertexBufferLayoutDescriptor: NSObject, NSCopying {
    /// The distance in bytes between the data of consecutive vertices.
    open var stride: Int = 0
    open var stepFunction: MTLVertexStepFunction = .perVertex
    /// With `perInstance`, the number of instances that share one element.
    open var stepRate: Int = 1

    public override init() {
        super.init()
    }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = MTLVertexBufferLayoutDescriptor()
        copy.stride = stride
        copy.stepFunction = stepFunction
        copy.stepRate = stepRate
        return copy
    }
}

/// The layouts of a vertex descriptor, by buffer index. Reading an index that
/// has not been set gives a new default descriptor.
open class MTLVertexBufferLayoutDescriptorArray: NSObject {
    /// The number of buffer indices a function has.
    static let capacity = 31

    var storage: [Int: MTLVertexBufferLayoutDescriptor] = [:]

    public override init() {
        super.init()
    }

    open subscript(index: Int) -> MTLVertexBufferLayoutDescriptor! {
        get {
            precondition((0..<Self.capacity).contains(index), "vertex buffer layout index out of range")
            if let existing = storage[index] { return existing }
            let created = MTLVertexBufferLayoutDescriptor()
            storage[index] = created
            return created
        }
        set {
            precondition((0..<Self.capacity).contains(index), "vertex buffer layout index out of range")
            storage[index] = newValue
        }
    }
}

/// How a render pipeline fetches the attributes of its vertex function's
/// `[[stage_in]]` input from vertex buffers.
open class MTLVertexDescriptor: NSObject, NSCopying {
    private var attributeArray = MTLVertexAttributeDescriptorArray()
    private var layoutArray = MTLVertexBufferLayoutDescriptorArray()

    public override init() {
        super.init()
    }

    open var attributes: MTLVertexAttributeDescriptorArray { attributeArray }
    open var layouts: MTLVertexBufferLayoutDescriptorArray { layoutArray }

    /// Restores every attribute and layout to its default.
    open func reset() {
        attributeArray = MTLVertexAttributeDescriptorArray()
        layoutArray = MTLVertexBufferLayoutDescriptorArray()
    }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = MTLVertexDescriptor()
        for (index, attribute) in attributeArray.storage {
            copy.attributeArray.storage[index] = (attribute.copy() as! MTLVertexAttributeDescriptor)
        }
        for (index, layout) in layoutArray.storage {
            copy.layoutArray.storage[index] = (layout.copy() as! MTLVertexBufferLayoutDescriptor)
        }
        return copy
    }
}

// MARK: Depth and stencil

/// The stencil test and its effects for one face of a primitive.
open class MTLStencilDescriptor: NSObject, NSCopying {
    open var stencilCompareFunction: MTLCompareFunction = .always
    /// What happens to the stored value when the stencil test fails.
    open var stencilFailureOperation: MTLStencilOperation = .keep
    /// What happens when the stencil test passes and the depth test fails.
    open var depthFailureOperation: MTLStencilOperation = .keep
    /// What happens when both tests pass.
    open var depthStencilPassOperation: MTLStencilOperation = .keep
    open var readMask: UInt32 = 0xFFFF_FFFF
    open var writeMask: UInt32 = 0xFFFF_FFFF

    public override init() {
        super.init()
    }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = MTLStencilDescriptor()
        copy.stencilCompareFunction = stencilCompareFunction
        copy.stencilFailureOperation = stencilFailureOperation
        copy.depthFailureOperation = depthFailureOperation
        copy.depthStencilPassOperation = depthStencilPassOperation
        copy.readMask = readMask
        copy.writeMask = writeMask
        return copy
    }
}

/// The depth and stencil tests of a depth-stencil state to create.
open class MTLDepthStencilDescriptor: NSObject, NSCopying {
    /// Defaults to `always`: every fragment passes.
    open var depthCompareFunction: MTLCompareFunction = .always
    open var isDepthWriteEnabled: Bool = false
    /// The stencil test for front-facing primitives. Nil turns it off.
    open var frontFaceStencil: MTLStencilDescriptor! = MTLStencilDescriptor()
    /// The stencil test for back-facing primitives. Nil turns it off.
    open var backFaceStencil: MTLStencilDescriptor! = MTLStencilDescriptor()
    open var label: String?

    public override init() {
        super.init()
    }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = MTLDepthStencilDescriptor()
        copy.depthCompareFunction = depthCompareFunction
        copy.isDepthWriteEnabled = isDepthWriteEnabled
        copy.frontFaceStencil = frontFaceStencil.map { $0.copy() as! MTLStencilDescriptor }
        copy.backFaceStencil = backFaceStencil.map { $0.copy() as! MTLStencilDescriptor }
        copy.label = label
        return copy
    }
}

// MARK: Samplers

/// How a sampler state reads a texture.
open class MTLSamplerDescriptor: NSObject, NSCopying {
    open var minFilter: MTLSamplerMinMagFilter = .nearest
    open var magFilter: MTLSamplerMinMagFilter = .nearest
    open var mipFilter: MTLSamplerMipFilter = .notMipmapped
    open var maxAnisotropy: Int = 1
    open var sAddressMode: MTLSamplerAddressMode = .clampToEdge
    open var tAddressMode: MTLSamplerAddressMode = .clampToEdge
    open var rAddressMode: MTLSamplerAddressMode = .clampToEdge
    open var borderColor: MTLSamplerBorderColor = .transparentBlack
    /// Whether coordinates run from 0 to 1 instead of over the texels.
    open var normalizedCoordinates: Bool = true
    open var lodMinClamp: Float = 0
    open var lodMaxClamp: Float = .greatestFiniteMagnitude
    open var lodAverage: Bool = false
    /// The comparison a depth sampler makes; `never` makes an ordinary sampler.
    open var compareFunction: MTLCompareFunction = .never
    open var supportArgumentBuffers: Bool = false
    open var label: String?

    public override init() {
        super.init()
    }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = MTLSamplerDescriptor()
        copy.minFilter = minFilter
        copy.magFilter = magFilter
        copy.mipFilter = mipFilter
        copy.maxAnisotropy = maxAnisotropy
        copy.sAddressMode = sAddressMode
        copy.tAddressMode = tAddressMode
        copy.rAddressMode = rAddressMode
        copy.borderColor = borderColor
        copy.normalizedCoordinates = normalizedCoordinates
        copy.lodMinClamp = lodMinClamp
        copy.lodMaxClamp = lodMaxClamp
        copy.lodAverage = lodAverage
        copy.compareFunction = compareFunction
        copy.supportArgumentBuffers = supportArgumentBuffers
        copy.label = label
        return copy
    }
}

// MARK: Shader compilation

/// Settings for compiling shader source into a library.
open class MTLCompileOptions: NSObject, NSCopying {
    /// Names the preprocessor defines, with their values.
    open var preprocessorMacros: [String: NSObject]?
    /// Whether the compiler may trade IEEE 754 conformance for speed.
    open var fastMathEnabled: Bool = true
    open var languageVersion: MTLLanguageVersion = .version3_1

    public override init() {
        super.init()
    }

    open func copy(with zone: NSZone? = nil) -> Any {
        let copy = MTLCompileOptions()
        copy.preprocessorMacros = preprocessorMacros
        copy.fastMathEnabled = fastMathEnabled
        copy.languageVersion = languageVersion
        return copy
    }
}
