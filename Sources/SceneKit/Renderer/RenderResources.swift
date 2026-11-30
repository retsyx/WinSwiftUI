// What the renderer builds once and keeps, for a Metal device: the geometry's
// vertex and index buffers, the surface shader's programs and the pipelines
// made from them, depth-stencil states. Shared by every renderer of the
// device and safe to use from several threads: a render thread finds what
// `prepare` builds on another. Each entry is built once, by the first thread
// that needs it; a second thread that needs the same entry waits for it.

import ShimSupport
import WSUShaderTranslator

/// A value made once, by the first caller; later callers get it, waiting
/// while it is being made.
final class OnceValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value?

    func get(_ make: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        if let value { return value }
        let made = make()
        value = made
        return made
    }

    var existing: Value? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

// MARK: Keys

/// The attachments of a render pass, which a pipeline must match.
struct PassConfiguration: Hashable {
    var colorFormats: [MTLPixelFormat]
    var depthFormat: MTLPixelFormat
    var stencilFormat: MTLPixelFormat
    var sampleCount: Int

    init(colorFormats: [MTLPixelFormat], depthFormat: MTLPixelFormat, stencilFormat: MTLPixelFormat, sampleCount: Int) {
        self.colorFormats = colorFormats + Array(repeating: .invalid, count: max(0, 8 - colorFormats.count))
        self.depthFormat = depthFormat
        self.stencilFormat = stencilFormat
        self.sampleCount = sampleCount
    }

    init(_ pass: MTLRenderPassDescriptor) {
        var formats: [MTLPixelFormat] = []
        var samples: Int?
        for index in 0..<8 {
            let texture = pass.colorAttachments[index]?.texture
            formats.append(texture?.pixelFormat ?? .invalid)
            if samples == nil, let texture { samples = texture.sampleCount }
        }
        let depth = pass.depthAttachment?.texture
        let stencil = pass.stencilAttachment?.texture
        if samples == nil { samples = depth?.sampleCount ?? stencil?.sampleCount }
        self.init(colorFormats: formats, depthFormat: depth?.pixelFormat ?? .invalid,
                  stencilFormat: stencil?.pixelFormat ?? .invalid,
                  sampleCount: samples ?? max(1, pass.defaultRasterSampleCount))
    }

    /// The configuration `prepare` builds for when no pass has been seen,
    /// and its warm-up pass draws into.
    static let preparation = PassConfiguration(colorFormats: [.bgra8Unorm_srgb], depthFormat: .depth32Float,
                                               stencilFormat: .invalid, sampleCount: 1)
}

/// One vertex attribute of a geometry: its slot in the surface shader and
/// how it is read from its buffer.
struct VertexAttributeLayout: Hashable {
    var slot: Int
    var format: MTLVertexFormat
    var stride: Int
}

/// Everything a pipeline depends on.
struct PipelineKey: Hashable {
    var program: Int
    var attributes: [VertexAttributeLayout]
    var pass: PassConfiguration
    var blendMode: SCNBlendMode
    var writeMask: SCNColorMask.RawValue
}

// MARK: Geometry on the device

/// A geometry source's values as a vertex buffer.
final class SourceBuffer: @unchecked Sendable {
    let buffer: any MTLBuffer
    /// Where the first vector starts in `buffer`.
    let offset: Int
    let stride: Int
    let format: MTLVertexFormat

    init(buffer: any MTLBuffer, offset: Int, stride: Int, format: MTLVertexFormat) {
        self.buffer = buffer
        self.offset = offset
        self.stride = stride
        self.format = format
    }

    /// Floats are drawn from the source's own bytes; doubles are converted.
    /// Other component types trap.
    static func make(_ source: SCNGeometrySource, device: any MTLDevice) -> SourceBuffer {
        let components = source.componentsPerVector
        guard (1...4).contains(components) else {
            unimplemented(case: "SCNGeometrySource with \(components) components per vector, for rendering")
        }
        let format: MTLVertexFormat = [.float, .float2, .float3, .float4][components - 1]
        guard source.usesFloatComponents, source.bytesPerComponent == 4 || source.bytesPerComponent == 8 else {
            unimplemented(case: "SCNGeometrySource with \(source.usesFloatComponents ? "" : "integer ")components of \(source.bytesPerComponent) bytes, for rendering")
        }
        if source.bytesPerComponent == 4, source.dataOffset % 4 == 0, source.dataStride % 4 == 0 {
            let stride = source.dataStride > 0 ? source.dataStride : components * 4
            let buffer = source.data.withUnsafeBytes { bytes -> (any MTLBuffer)? in
                guard let base = bytes.baseAddress, bytes.count > 0 else {
                    return device.makeBuffer(length: 16, options: .storageModePrivate)
                }
                return device.makeBuffer(bytes: base, length: bytes.count, options: .storageModePrivate)
            }
            guard let buffer else { fatalError("WSUSceneKit: no vertex buffer of \(source.data.count) bytes") }
            return SourceBuffer(buffer: buffer, offset: source.dataOffset, stride: stride, format: format)
        }
        var floats = source._floats(components: components)
        if floats.isEmpty { floats = [0, 0, 0, 0] }
        guard let buffer = floats.withUnsafeBytes({
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModePrivate)
        }) else { fatalError("WSUSceneKit: no vertex buffer of \(floats.count * 4) bytes") }
        return SourceBuffer(buffer: buffer, offset: 0, stride: components * 4, format: format)
    }
}

/// A geometry element's primitives as a draw.
final class ElementBuffer: @unchecked Sendable {
    let primitive: MTLPrimitiveType
    /// Nil for an element that uses the vertices in order.
    let indices: (any MTLBuffer)?
    let indexType: MTLIndexType
    /// Indices, or vertices without an index buffer.
    let count: Int

    init(primitive: MTLPrimitiveType, indices: (any MTLBuffer)?, indexType: MTLIndexType, count: Int) {
        self.primitive = primitive
        self.indices = indices
        self.indexType = indexType
        self.count = count
    }

    static func make(_ element: SCNGeometryElement, device: any MTLDevice) -> ElementBuffer {
        let primitive: MTLPrimitiveType
        switch element.primitiveType {
        case .triangles, .polygon: primitive = .triangle
        case .triangleStrip: primitive = .triangleStrip
        case .line: primitive = .line
        case .point: primitive = .point
        }
        func buffer<T>(_ values: [T]) -> any MTLBuffer {
            let made = values.withUnsafeBytes { bytes -> (any MTLBuffer)? in
                guard let base = bytes.baseAddress, bytes.count > 0 else {
                    return device.makeBuffer(length: 16, options: .storageModePrivate)
                }
                return device.makeBuffer(bytes: base, length: bytes.count, options: .storageModePrivate)
            }
            guard let made else { fatalError("WSUSceneKit: no index buffer of \(values.count) indices") }
            return made
        }
        if element.primitiveType == .polygon {
            // A fan from each polygon's first vertex, as hit testing cuts it.
            let sizes = element._indices(0..<element.primitiveCount)
            let total = sizes.reduce(0) { $0 + Int($1) }
            let indices = element._indices(element.primitiveCount..<element.primitiveCount + total)
            var triangles: [UInt32] = []
            var start = 0
            for size in sizes.map(Int.init) {
                defer { start += size }
                guard size >= 3, start + size <= indices.count else { continue }
                for corner in 1..<(size - 1) {
                    triangles += [indices[start], indices[start + corner], indices[start + corner + 1]]
                }
            }
            return ElementBuffer(primitive: primitive, indices: buffer(triangles), indexType: .uint32, count: triangles.count)
        }
        let count = element._indexCount
        if element.data.isEmpty {
            return ElementBuffer(primitive: primitive, indices: nil, indexType: .uint32, count: count)
        }
        let width = element.bytesPerIndex
        let available = min(count, element.data.count / max(1, width))
        switch width {
        case 2, 4:
            let made = element.data.withUnsafeBytes { bytes -> (any MTLBuffer)? in
                device.makeBuffer(bytes: bytes.baseAddress!, length: available * width, options: .storageModePrivate)
            }
            guard let made else { fatalError("WSUSceneKit: no index buffer of \(available) indices") }
            return ElementBuffer(primitive: primitive, indices: made, indexType: width == 2 ? .uint16 : .uint32, count: available)
        case 1:
            let indices = element._indices(0..<available).map { UInt16($0) }
            return ElementBuffer(primitive: primitive, indices: buffer(indices), indexType: .uint16, count: indices.count)
        default:
            let indices = element._indices(0..<available)
            return ElementBuffer(primitive: primitive, indices: buffer(indices), indexType: .uint32, count: indices.count)
        }
    }
}

/// A source's or element's buffer, made on first use and kept with it.
final class DeviceBufferCache<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var entry: (device: ObjectIdentifier, value: OnceValue<Value>)?

    func value(device: any MTLDevice, _ make: () -> Value) -> Value {
        let id = ObjectIdentifier(device as AnyObject)
        lock.lock()
        if entry == nil || entry!.device != id { entry = (id, OnceValue()) }
        let once = entry!.value
        lock.unlock()
        return once.get(make)
    }
}

// MARK: Programs

/// One variant of the surface shader, translated and with its functions.
final class SurfaceProgram: @unchecked Sendable {
    let id: Int
    let key: SurfaceProgramKey
    let source: SurfaceProgramSource
    let vertexFunction: any MTLFunction
    let fragmentFunction: any MTLFunction

    init(id: Int, key: SurfaceProgramKey, source: SurfaceProgramSource, vertexFunction: any MTLFunction,
         fragmentFunction: any MTLFunction) {
        self.id = id
        self.key = key
        self.source = source
        self.vertexFunction = vertexFunction
        self.fragmentFunction = fragmentFunction
    }
}

// MARK: The device's caches

final class SceneRenderResources: @unchecked Sendable {
    private static let registryLock = NSLock()
    private static var registry: [ObjectIdentifier: SceneRenderResources] = [:]

    /// The caches of a device, made on first use and kept for the process.
    static func shared(for device: any MTLDevice) -> SceneRenderResources {
        let id = ObjectIdentifier(device as AnyObject)
        registryLock.lock()
        defer { registryLock.unlock() }
        if let existing = registry[id] { return existing }
        let made = SceneRenderResources(device: device)
        registry[id] = made
        return made
    }

    let device: any MTLDevice
    private let lock = NSLock()
    private var programs: [SurfaceProgramKey: OnceValue<SurfaceProgram>] = [:]
    private var pipelines: [PipelineKey: OnceValue<any MTLRenderPipelineState>] = [:]
    private var depthStates: [Int: any MTLDepthStencilState] = [:]
    private var passes: [PassConfiguration] = []
    private var nextProgramID = 0

    /// What has been built, for tests: libraries (each a translation and,
    /// at its first pipeline, a compilation), pipelines, and vertex and
    /// index buffers.
    struct Counts: Equatable {
        var libraries = 0
        var compiledPrograms = 0
        var pipelines = 0
        var buffers = 0
    }

    private var counts = Counts()

    var builtCounts: Counts { lock.withLock { counts } }

    func count(_ change: (inout Counts) -> Void) {
        lock.withLock { change(&counts) }
    }

    private init(device: any MTLDevice) {
        self.device = device
    }

    // MARK: Geometry

    func vertexBuffer(for source: SCNGeometrySource) -> SourceBuffer {
        source._renderBuffer.value(device: device) {
            count { $0.buffers += 1 }
            return SourceBuffer.make(source, device: device)
        }
    }

    func elementBuffer(for element: SCNGeometryElement) -> ElementBuffer {
        element._renderBuffer.value(device: device) {
            count { $0.buffers += 1 }
            return ElementBuffer.make(element, device: device)
        }
    }

    // MARK: Programs and pipelines

    /// The program a material on a geometry had last, by the identity of the
    /// two. A frame finds a draw's program here without hashing the
    /// modifiers' text: comparing the key with the one stored is cheap when
    /// the strings are the same ones, as they are from frame to frame.
    private var lastPrograms: [ProgramMemoKey: (key: SurfaceProgramKey, program: SurfaceProgram)] = [:]

    struct ProgramMemoKey: Hashable {
        var material: ObjectIdentifier
        var geometry: ObjectIdentifier
    }

    /// The program for a variant, through the memo of what `memo` drew with
    /// last.
    func program(for key: SurfaceProgramKey, materialName: String?, memo: ProgramMemoKey) -> SurfaceProgram {
        if let last = lock.withLock({ lastPrograms[memo] }), last.key == key { return last.program }
        let program = program(for: key, materialName: materialName)
        lock.withLock {
            // Identities of objects that are gone stay behind; keep it bounded.
            if lastPrograms.count > 50_000 { lastPrograms.removeAll() }
            lastPrograms[memo] = (key, program)
        }
        return program
    }

    /// The program for a variant, translated on first use. A modifier that
    /// does not translate traps with the translator's message, mapped to
    /// the modifier's own lines.
    func program(for key: SurfaceProgramKey, materialName: String?) -> SurfaceProgram {
        let once: OnceValue<SurfaceProgram> = lock.withLock {
            if let existing = programs[key] { return existing }
            let made = OnceValue<SurfaceProgram>()
            programs[key] = made
            return made
        }
        return once.get {
            let what = materialName.map { "the material '\($0)'" } ?? "a material"
            let source: SurfaceProgramSource
            do {
                source = try SurfaceShader.source(for: key)
            } catch {
                fatalError("WSUSceneKit: the shader modifiers of \(what) are not valid: \(error)")
            }
            let library: any MTLLibrary
            do {
                library = try device.makeLibrary(source: source.source, options: nil)
            } catch {
                fatalError("WSUSceneKit: the shader of \(what) did not compile: \(SurfaceShader.describe(error, in: source))")
            }
            guard let vertex = library.makeFunction(name: SurfaceShader.vertexFunction),
                  let fragment = library.makeFunction(name: SurfaceShader.fragmentFunction) else {
                fatalError("WSUSceneKit: the surface shader lost an entry point")
            }
            let id: Int = lock.withLock {
                counts.libraries += 1
                nextProgramID += 1
                return nextProgramID
            }
            return SurfaceProgram(id: id, key: key, source: source, vertexFunction: vertex, fragmentFunction: fragment)
        }
    }

    /// The pipeline for a program, a vertex layout, a pass and a blend.
    /// Made on first use; the first pipeline of a program compiles its
    /// shaders, later ones reuse them.
    func pipeline(program: SurfaceProgram, attributes: [VertexAttributeLayout], pass: PassConfiguration,
                  blendMode: SCNBlendMode, writeMask: SCNColorMask) -> any MTLRenderPipelineState {
        let key = PipelineKey(program: program.id, attributes: attributes, pass: pass, blendMode: blendMode,
                              writeMask: writeMask.rawValue)
        let once: OnceValue<any MTLRenderPipelineState> = lock.withLock {
            if let existing = pipelines[key] { return existing }
            let made = OnceValue<any MTLRenderPipelineState>()
            pipelines[key] = made
            return made
        }
        return once.get {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = "SceneKit surface"
            descriptor.vertexFunction = program.vertexFunction
            descriptor.fragmentFunction = program.fragmentFunction
            let vertexDescriptor = MTLVertexDescriptor()
            for attribute in attributes {
                let index = SurfaceShader.firstVertexBufferIndex + attribute.slot
                vertexDescriptor.attributes[attribute.slot].format = attribute.format
                vertexDescriptor.attributes[attribute.slot].offset = 0
                vertexDescriptor.attributes[attribute.slot].bufferIndex = index
                vertexDescriptor.layouts[index].stride = attribute.stride
                vertexDescriptor.layouts[index].stepFunction = .perVertex
            }
            descriptor.vertexDescriptor = vertexDescriptor
            for (index, format) in pass.colorFormats.enumerated() where format != .invalid {
                let attachment = descriptor.colorAttachments[index]!
                attachment.pixelFormat = format
                // The surface shader writes the first attachment only.
                guard index == 0 else {
                    attachment.writeMask = []
                    continue
                }
                blendMode.configure(attachment)
                attachment.writeMask = MTLColorWriteMask(writeMask)
            }
            descriptor.depthAttachmentPixelFormat = pass.depthFormat
            descriptor.stencilAttachmentPixelFormat = pass.stencilFormat
            descriptor.rasterSampleCount = pass.sampleCount
            let compiled = lock.withLock { () -> Bool in
                let first = !compiledProgramIDs.contains(program.id)
                compiledProgramIDs.insert(program.id)
                counts.pipelines += 1
                if first { counts.compiledPrograms += 1 }
                return first
            }
            _ = compiled
            do {
                return try device.makeRenderPipelineState(descriptor: descriptor)
            } catch {
                fatalError("WSUSceneKit: the surface shader's pipeline failed: \(SurfaceShader.describe(error, in: program.source))")
            }
        }
    }

    private var compiledProgramIDs = Set<Int>()

    /// The depth-stencil state for a material's depth settings.
    func depthState(reads: Bool, writes: Bool, reverseZ: Bool) -> any MTLDepthStencilState {
        let key = (reads ? 1 : 0) | (writes ? 2 : 0) | (reverseZ ? 4 : 0)
        return lock.withLock {
            if let existing = depthStates[key] { return existing }
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = reads ? (reverseZ ? .greaterEqual : .lessEqual) : .always
            descriptor.isDepthWriteEnabled = writes
            guard let state = device.makeDepthStencilState(descriptor: descriptor) else {
                fatalError("WSUSceneKit: no depth-stencil state")
            }
            depthStates[key] = state
            return state
        }
    }

    // MARK: Passes seen

    /// Notes a pass configuration a frame drew into, so that `prepare`
    /// builds pipelines for it.
    func notePass(_ pass: PassConfiguration) {
        lock.withLock {
            if !passes.contains(pass) { passes.append(pass) }
        }
    }

    /// The configurations `prepare` builds pipelines for: every one a frame
    /// has drawn into, and the one of its warm-up pass.
    var preparedPasses: [PassConfiguration] {
        lock.withLock { passes.contains(.preparation) ? passes : [.preparation] + passes }
    }

    // MARK: Warm-up

    private lazy var warmUp: (queue: any MTLCommandQueue, color: any MTLTexture, depth: any MTLTexture,
                              uniforms: any MTLBuffer) = {
        guard let queue = device.makeCommandQueue() else { fatalError("WSUSceneKit: no command queue") }
        func texture(_ format: MTLPixelFormat) -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: 1, height: 1, mipmapped: false)
            descriptor.usage = .renderTarget
            descriptor.storageMode = .private
            guard let made = device.makeTexture(descriptor: descriptor) else { fatalError("WSUSceneKit: no warm-up target") }
            return made
        }
        let length = max(4096, SurfaceShader.frameLayout.size, SurfaceShader.nodeLayout.size)
        guard let uniforms = device.makeBuffer(length: length, options: .storageModeShared) else {
            fatalError("WSUSceneKit: no warm-up buffer")
        }
        return (queue, texture(PassConfiguration.preparation.colorFormats[0]),
                texture(PassConfiguration.preparation.depthFormat), uniforms)
    }()
    private let warmUpLock = NSLock()

    /// A draw `warmUp` makes: a pipeline of the preparation configuration
    /// and the buffers of one geometry element.
    struct WarmUpDraw {
        var pipeline: any MTLRenderPipelineState
        var vertexBuffers: [(index: Int, buffer: SourceBuffer)]
        var element: ElementBuffer
        var argumentsLength: Int
    }

    /// Draws nothing with each pipeline and buffer, in a pass of its own on a
    /// queue of its own, and waits: the device makes its Direct3D buffers and
    /// fills them, so that a frame finds them ready.
    func warmUp(_ draws: [WarmUpDraw]) {
        guard !draws.isEmpty else { return }
        warmUpLock.lock()
        defer { warmUpLock.unlock() }
        let resources = warmUp
        guard let commandBuffer = resources.queue.makeCommandBuffer() else { return }
        commandBuffer.label = "SceneKit prepare"
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = resources.color
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .dontCare
        pass.depthAttachment.texture = resources.depth
        pass.depthAttachment.loadAction = .dontCare
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        for index in [SurfaceShader.frameBufferIndex, SurfaceShader.nodeBufferIndex, SurfaceShader.argumentsBufferIndex,
                      SurfaceShader.materialBufferIndex] {
            encoder.setVertexBuffer(resources.uniforms, offset: 0, index: index)
            encoder.setFragmentBuffer(resources.uniforms, offset: 0, index: index)
        }
        for draw in draws {
            precondition(draw.argumentsLength <= resources.uniforms.length,
                         "WSUSceneKit: shader modifier arguments of \(draw.argumentsLength) bytes")
            encoder.setRenderPipelineState(draw.pipeline)
            for (index, source) in draw.vertexBuffers {
                encoder.setVertexBuffer(source.buffer, offset: source.offset, index: index)
            }
            if let indices = draw.element.indices {
                encoder.drawIndexedPrimitives(type: draw.element.primitive, indexCount: 0, indexType: draw.element.indexType,
                                              indexBuffer: indices, indexBufferOffset: 0)
            } else {
                encoder.drawPrimitives(type: draw.element.primitive, vertexStart: 0, vertexCount: 0)
            }
        }
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
    }
}
