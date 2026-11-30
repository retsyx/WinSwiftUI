// Enumerations, option sets and structures of Metal. Raw values are Apple's.

// MARK: Pixel formats

/// The layout and meaning of the data in a texture's pixels. Compressed
/// formats are not declared.
public enum MTLPixelFormat: UInt, Sendable {
    case invalid = 0

    // 8 bits per pixel.
    case a8Unorm = 1
    case r8Unorm = 10
    case r8Unorm_srgb = 11
    case r8Snorm = 12
    case r8Uint = 13
    case r8Sint = 14

    // 16 bits per pixel.
    case r16Unorm = 20
    case r16Snorm = 22
    case r16Uint = 23
    case r16Sint = 24
    case r16Float = 25
    case rg8Unorm = 30
    case rg8Unorm_srgb = 31
    case rg8Snorm = 32
    case rg8Uint = 33
    case rg8Sint = 34

    // Packed 16 bits per pixel.
    case b5g6r5Unorm = 40
    case a1bgr5Unorm = 41
    case abgr4Unorm = 42
    case bgr5A1Unorm = 43

    // 32 bits per pixel.
    case r32Uint = 53
    case r32Sint = 54
    case r32Float = 55
    case rg16Unorm = 60
    case rg16Snorm = 62
    case rg16Uint = 63
    case rg16Sint = 64
    case rg16Float = 65
    case rgba8Unorm = 70
    case rgba8Unorm_srgb = 71
    case rgba8Snorm = 72
    case rgba8Uint = 73
    case rgba8Sint = 74
    case bgra8Unorm = 80
    case bgra8Unorm_srgb = 81

    // Packed 32 bits per pixel.
    case rgb10a2Unorm = 90
    case rgb10a2Uint = 91
    case rg11b10Float = 92
    case rgb9e5Float = 93
    case bgr10a2Unorm = 94

    // 64 bits per pixel.
    case rg32Uint = 103
    case rg32Sint = 104
    case rg32Float = 105
    case rgba16Unorm = 110
    case rgba16Snorm = 112
    case rgba16Uint = 113
    case rgba16Sint = 114
    case rgba16Float = 115

    // 128 bits per pixel.
    case rgba32Uint = 123
    case rgba32Sint = 124
    case rgba32Float = 125

    // Depth and stencil.
    case depth16Unorm = 250
    case depth32Float = 252
    case stencil8 = 253
    case depth24Unorm_stencil8 = 255
    case depth32Float_stencil8 = 260
    case x32_stencil8 = 261
    case x24_stencil8 = 262
}

// MARK: Textures and resources

/// The dimension and arrangement of a texture's images.
public enum MTLTextureType: UInt, Sendable {
    case type1D = 0
    case type1DArray = 1
    case type2D = 2
    case type2DArray = 3
    case type2DMultisample = 4
    case typeCube = 5
    case typeCubeArray = 6
    case type3D = 7
    case type2DMultisampleArray = 8
    case typeTextureBuffer = 9
}

/// What a texture may be used for.
public struct MTLTextureUsage: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }

    public static let unknown: MTLTextureUsage = []
    public static let shaderRead = MTLTextureUsage(rawValue: 0x0001)
    public static let shaderWrite = MTLTextureUsage(rawValue: 0x0002)
    public static let renderTarget = MTLTextureUsage(rawValue: 0x0004)
    public static let pixelFormatView = MTLTextureUsage(rawValue: 0x0010)
}

/// Where a resource's memory lives and who may access it.
public enum MTLStorageMode: UInt, Sendable {
    /// In memory the processor and the GPU share.
    case shared = 0
    /// Two synchronised copies, one for the processor and one for the GPU.
    case managed = 1
    /// In memory only the GPU can access.
    case `private` = 2
    /// In memory that exists only during a render pass.
    case memoryless = 3
}

/// How the processor's view of a resource is cached.
public enum MTLCPUCacheMode: UInt, Sendable {
    case defaultCache = 0
    case writeCombined = 1
}

/// Whether Metal tracks the dependencies between commands that use a resource.
public enum MTLHazardTrackingMode: UInt, Sendable {
    case `default` = 0
    case untracked = 1
    case tracked = 2
}

/// The cache mode, storage mode and hazard tracking mode of a resource,
/// packed into one value.
public struct MTLResourceOptions: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }

    public static let cpuCacheModeWriteCombined = MTLResourceOptions(rawValue: MTLCPUCacheMode.writeCombined.rawValue)

    public static let storageModeShared = MTLResourceOptions(rawValue: MTLStorageMode.shared.rawValue << 4)
    public static let storageModeManaged = MTLResourceOptions(rawValue: MTLStorageMode.managed.rawValue << 4)
    public static let storageModePrivate = MTLResourceOptions(rawValue: MTLStorageMode.private.rawValue << 4)
    public static let storageModeMemoryless = MTLResourceOptions(rawValue: MTLStorageMode.memoryless.rawValue << 4)

    public static let hazardTrackingModeUntracked =
        MTLResourceOptions(rawValue: MTLHazardTrackingMode.untracked.rawValue << 8)
    public static let hazardTrackingModeTracked =
        MTLResourceOptions(rawValue: MTLHazardTrackingMode.tracked.rawValue << 8)
}

// MARK: Render passes

/// What happens to an attachment's contents at the start of a render pass.
public enum MTLLoadAction: UInt, Sendable {
    case dontCare = 0
    case load = 1
    case clear = 2
}

/// What happens to an attachment's contents at the end of a render pass.
public enum MTLStoreAction: UInt, Sendable {
    case dontCare = 0
    case store = 1
    case multisampleResolve = 2
    case storeAndMultisampleResolve = 3
    case unknown = 4
    case customSampleDepthStore = 5
}

/// Options that modify a store action.
public struct MTLStoreActionOptions: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }

    public static let customSamplePositions = MTLStoreActionOptions(rawValue: 1 << 0)
}

/// How a multisample depth attachment is resolved.
public enum MTLMultisampleDepthResolveFilter: UInt, Sendable {
    case sample0 = 0
    case min = 1
    case max = 2
}

/// How a multisample stencil attachment is resolved.
public enum MTLMultisampleStencilResolveFilter: UInt, Sendable {
    case sample0 = 0
    case depthResolvedSample = 1
}

/// The colour an attachment is cleared to.
public struct MTLClearColor: Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init() { red = 0; green = 0; blue = 0; alpha = 0 }

    public init(red: Double, green: Double, blue: Double, alpha: Double) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }
}

public func MTLClearColorMake(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double) -> MTLClearColor {
    MTLClearColor(red: red, green: green, blue: blue, alpha: alpha)
}

// MARK: Render pipelines

/// A source or destination factor in a blend equation.
public enum MTLBlendFactor: UInt, Sendable {
    case zero = 0
    case one = 1
    case sourceColor = 2
    case oneMinusSourceColor = 3
    case sourceAlpha = 4
    case oneMinusSourceAlpha = 5
    case destinationColor = 6
    case oneMinusDestinationColor = 7
    case destinationAlpha = 8
    case oneMinusDestinationAlpha = 9
    case sourceAlphaSaturated = 10
    case blendColor = 11
    case oneMinusBlendColor = 12
    case blendAlpha = 13
    case oneMinusBlendAlpha = 14
    case source1Color = 15
    case oneMinusSource1Color = 16
    case source1Alpha = 17
    case oneMinusSource1Alpha = 18
}

/// How the weighted source and destination are combined when blending.
public enum MTLBlendOperation: UInt, Sendable {
    case add = 0
    case subtract = 1
    case reverseSubtract = 2
    case min = 3
    case max = 4
}

/// The colour channels a render pipeline may write.
public struct MTLColorWriteMask: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }

    public static let red = MTLColorWriteMask(rawValue: 0x1 << 3)
    public static let green = MTLColorWriteMask(rawValue: 0x1 << 2)
    public static let blue = MTLColorWriteMask(rawValue: 0x1 << 1)
    public static let alpha = MTLColorWriteMask(rawValue: 0x1 << 0)
    public static let all: MTLColorWriteMask = [.red, .green, .blue, .alpha]
}

/// The class of primitive a render pipeline draws.
public enum MTLPrimitiveTopologyClass: UInt, Sendable {
    case unspecified = 0
    case point = 1
    case line = 2
    case triangle = 3
}

/// The role of a shader function.
public enum MTLFunctionType: UInt, Sendable {
    case vertex = 1
    case fragment = 2
    case kernel = 3
}

/// A version of the Metal Shading Language.
public enum MTLLanguageVersion: UInt, Sendable {
    case version1_1 = 65537
    case version1_2 = 65538
    case version2_0 = 131072
    case version2_1 = 131073
    case version2_2 = 131074
    case version2_3 = 131075
    case version2_4 = 131076
    case version3_0 = 196608
    case version3_1 = 196609
}

// MARK: Drawing

/// How vertices are assembled into primitives.
public enum MTLPrimitiveType: UInt, Sendable {
    case point = 0
    case line = 1
    case lineStrip = 2
    case triangle = 3
    case triangleStrip = 4
}

/// The size of each index in an index buffer.
public enum MTLIndexType: UInt, Sendable {
    case uint16 = 0
    case uint32 = 1
}

/// Which faces of a triangle are discarded.
public enum MTLCullMode: UInt, Sendable {
    case none = 0
    case front = 1
    case back = 2
}

/// The vertex order that marks a triangle as facing the viewer.
public enum MTLWinding: UInt, Sendable {
    case clockwise = 0
    case counterClockwise = 1
}

/// Whether triangles are filled or drawn as outlines.
public enum MTLTriangleFillMode: UInt, Sendable {
    case fill = 0
    case lines = 1
}

/// What happens to fragments outside the near and far planes.
public enum MTLDepthClipMode: UInt, Sendable {
    case clip = 0
    case clamp = 1
}

/// The rectangle of the render target that clip space maps to, and its depth range.
public struct MTLViewport: Sendable {
    public var originX: Double
    public var originY: Double
    public var width: Double
    public var height: Double
    public var znear: Double
    public var zfar: Double

    public init() { originX = 0; originY = 0; width = 0; height = 0; znear = 0; zfar = 0 }

    public init(originX: Double, originY: Double, width: Double, height: Double, znear: Double, zfar: Double) {
        self.originX = originX; self.originY = originY; self.width = width; self.height = height
        self.znear = znear; self.zfar = zfar
    }
}

/// A rectangle of pixels outside which fragments are discarded.
public struct MTLScissorRect: Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init() { x = 0; y = 0; width = 0; height = 0 }

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}

// MARK: Regions

/// A position in a texture, in pixels.
public struct MTLOrigin: Sendable {
    public var x: Int
    public var y: Int
    public var z: Int

    public init() { x = 0; y = 0; z = 0 }
    public init(x: Int, y: Int, z: Int) { self.x = x; self.y = y; self.z = z }
}

/// The extent of a texture region, in pixels.
public struct MTLSize: Sendable {
    public var width: Int
    public var height: Int
    public var depth: Int

    public init() { width = 0; height = 0; depth = 0 }
    public init(width: Int, height: Int, depth: Int) { self.width = width; self.height = height; self.depth = depth }
}

/// A box of pixels in a texture.
public struct MTLRegion: Sendable {
    public var origin: MTLOrigin
    public var size: MTLSize

    public init() { origin = MTLOrigin(); size = MTLSize() }
    public init(origin: MTLOrigin, size: MTLSize) { self.origin = origin; self.size = size }
}

public func MTLOriginMake(_ x: Int, _ y: Int, _ z: Int) -> MTLOrigin { MTLOrigin(x: x, y: y, z: z) }

public func MTLSizeMake(_ width: Int, _ height: Int, _ depth: Int) -> MTLSize {
    MTLSize(width: width, height: height, depth: depth)
}

public func MTLRegionMake1D(_ x: Int, _ width: Int) -> MTLRegion {
    MTLRegion(origin: MTLOrigin(x: x, y: 0, z: 0), size: MTLSize(width: width, height: 1, depth: 1))
}

public func MTLRegionMake2D(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> MTLRegion {
    MTLRegion(origin: MTLOrigin(x: x, y: y, z: 0), size: MTLSize(width: width, height: height, depth: 1))
}

public func MTLRegionMake3D(_ x: Int, _ y: Int, _ z: Int, _ width: Int, _ height: Int, _ depth: Int) -> MTLRegion {
    MTLRegion(origin: MTLOrigin(x: x, y: y, z: z), size: MTLSize(width: width, height: height, depth: depth))
}

// MARK: Depth and stencil

/// How a new value is compared with the one already stored.
public enum MTLCompareFunction: UInt, Sendable {
    case never = 0
    case less = 1
    case equal = 2
    case lessEqual = 3
    case greater = 4
    case notEqual = 5
    case greaterEqual = 6
    case always = 7
}

/// What a stencil test does to the stored stencil value.
public enum MTLStencilOperation: UInt, Sendable {
    case keep = 0
    case zero = 1
    case replace = 2
    case incrementClamp = 3
    case decrementClamp = 4
    case invert = 5
    case incrementWrap = 6
    case decrementWrap = 7
}

// MARK: Samplers

/// How a sampler filters between texels.
public enum MTLSamplerMinMagFilter: UInt, Sendable {
    case nearest = 0
    case linear = 1
}

/// How a sampler chooses between mipmap levels.
public enum MTLSamplerMipFilter: UInt, Sendable {
    case notMipmapped = 0
    case nearest = 1
    case linear = 2
}

/// What a sampler reads for coordinates outside the texture.
public enum MTLSamplerAddressMode: UInt, Sendable {
    case clampToEdge = 0
    case mirrorClampToEdge = 1
    case `repeat` = 2
    case mirrorRepeat = 3
    case clampToZero = 4
    case clampToBorderColor = 5
}

/// The colour a sampler reads outside the texture with `clampToBorderColor`.
public enum MTLSamplerBorderColor: UInt, Sendable {
    case transparentBlack = 0
    case opaqueBlack = 1
    case opaqueWhite = 2
}

// MARK: Vertex input

/// The format of one vertex attribute in a vertex buffer.
public enum MTLVertexFormat: UInt, Sendable {
    case invalid = 0
    case uchar2 = 1
    case uchar3 = 2
    case uchar4 = 3
    case char2 = 4
    case char3 = 5
    case char4 = 6
    case uchar2Normalized = 7
    case uchar3Normalized = 8
    case uchar4Normalized = 9
    case char2Normalized = 10
    case char3Normalized = 11
    case char4Normalized = 12
    case ushort2 = 13
    case ushort3 = 14
    case ushort4 = 15
    case short2 = 16
    case short3 = 17
    case short4 = 18
    case ushort2Normalized = 19
    case ushort3Normalized = 20
    case ushort4Normalized = 21
    case short2Normalized = 22
    case short3Normalized = 23
    case short4Normalized = 24
    case half2 = 25
    case half3 = 26
    case half4 = 27
    case float = 28
    case float2 = 29
    case float3 = 30
    case float4 = 31
    case int = 32
    case int2 = 33
    case int3 = 34
    case int4 = 35
    case uint = 36
    case uint2 = 37
    case uint3 = 38
    case uint4 = 39
    case int1010102Normalized = 40
    case uint1010102Normalized = 41
    case uchar4Normalized_bgra = 42
    case uchar = 45
    case char = 46
    case ucharNormalized = 47
    case charNormalized = 48
    case ushort = 49
    case short = 50
    case ushortNormalized = 51
    case shortNormalized = 52
    case half = 53
}

/// How often a vertex buffer advances to its next element.
public enum MTLVertexStepFunction: UInt, Sendable {
    case constant = 0
    case perVertex = 1
    case perInstance = 2
    case perPatch = 3
    case perPatchControlPoint = 4
}

// MARK: Command buffers

/// How far a command buffer has got.
public enum MTLCommandBufferStatus: UInt, Sendable {
    case notEnqueued = 0
    case enqueued = 1
    case committed = 2
    case scheduled = 3
    case completed = 4
    case error = 5
}
