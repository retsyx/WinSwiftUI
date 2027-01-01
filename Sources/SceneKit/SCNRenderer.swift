// Rendering a scene, and finding what a point or a segment hits in it.
//
// The renderer draws into render passes the caller makes, with Metal
// (Renderer/: the frame in FrameEncoder.swift, the surface shader in
// SurfaceShader.swift, what is built once in RenderResources.swift,
// `prepare` in Preparation.swift). Its geometric queries work on the CPU:
// projecting and unprojecting points, the frustum queries and hit testing
// (SCNProjection.swift, SCNHitTesting.swift).

import ShimSupport

// MARK: Hit testing

/// How many of the things a hit test finds it reports.
public enum SCNHitTestSearchMode: Int, Sendable {
    /// Only the result nearest the start of the search.
    case closest = 0
    /// Every result, nearest first.
    case all = 1
    /// The first result found, which need not be the nearest.
    case any = 2
}

/// A key of the options of a hit test.
public struct SCNHitTestOption: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Whether to stop at the first result found. The value is a Boolean.
    public static let firstFoundOnly = SCNHitTestOption("kHitTestFirstFoundOnly")
    /// Whether results are ordered nearest first. The value is a Boolean.
    public static let sortResults = SCNHitTestOption("kHitTestSortResults")
    /// Whether to search only between the camera's clipping planes. The value is a Boolean.
    public static let clipToZRange = SCNHitTestOption("kHitTestClipToZRange")
    /// Whether faces turned away from the search are ignored. The value is a Boolean.
    public static let backFaceCulling = SCNHitTestOption("kHitTestBackFaceCulling")
    /// Whether to test bounding boxes in place of geometry. The value is a Boolean.
    public static let boundingBoxOnly = SCNHitTestOption("kHitTestBoundingBoxOnly")
    /// Whether to leave out the children of the root of the search. The value is a Boolean.
    public static let ignoreChildNodes = SCNHitTestOption("kHitTestIgnoreChildNodes")
    /// The node at which the search starts. The value is an SCNNode.
    public static let rootNode = SCNHitTestOption("kHitTestRootNode")
    /// Whether hidden nodes are left out. The value is a Boolean; the default is true.
    public static let ignoreHiddenNodes = SCNHitTestOption("kHitTestSkipHiddenNode")
    /// Only nodes whose category shares a bit with this mask are searched. The value is a number.
    public static let categoryBitMask = SCNHitTestOption("kHitTestCategoryBitMask")
    /// The raw value of an SCNHitTestSearchMode. The value is a number.
    public static let searchMode = SCNHitTestOption("kHitTestSearchMode")
    /// Whether the area of area lights is ignored. The value is a Boolean.
    public static let ignoreLightArea = SCNHitTestOption("kHitTestIgnoreLightArea")
}

/// One place where a hit test met a node's geometry.
open class SCNHitTestResult: NSObject {
    /// Where a result's texture coordinates come from: the vertices of the
    /// primitive that was hit and the weight of each at the point.
    struct TextureSource {
        let mesh: GeometryMesh
        let vertices: [UInt32]
        let weights: [Double]
    }

    private let hitNode: SCNNode
    private let local: SIMD3<Float>
    private let localNormalVector: SIMD3<Float>
    private let model: simd_float4x4
    private let texture: TextureSource?

    /// A result on `node`: the indices of the geometry element and of the
    /// primitive in it, the point and the surface normal in the node's
    /// coordinates, the node's world transform at the time of the test, and
    /// what the texture coordinates are interpolated from.
    init(node: SCNNode, geometryIndex: Int, faceIndex: Int, localCoordinates: SIMD3<Float>,
         localNormal: SIMD3<Float>, modelTransform: simd_float4x4, texture: TextureSource? = nil) {
        hitNode = node
        self.geometryIndex = geometryIndex
        self.faceIndex = faceIndex
        local = localCoordinates
        localNormalVector = localNormal
        model = modelTransform
        self.texture = texture
        super.init()
    }

    /// The texture coordinates at the point, interpolated from the vertices
    /// of the primitive that was hit, in a mapping channel: the index of a
    /// texture coordinate source among the geometry's. (0, 0) when the
    /// geometry has no such channel, and for a hit on a bounding box.
    open func textureCoordinates(withMappingChannel channel: Int) -> CGPoint {
        guard let texture else { return .zero }
        var sum = SIMD2<Double>.zero
        for (vertex, weight) in zip(texture.vertices, texture.weights) {
            guard let coordinate = texture.mesh.textureCoordinate(vertex, channel: channel) else { return .zero }
            sum += weight * coordinate
        }
        return CGPoint(x: CGFloat(sum.x), y: CGFloat(sum.y))
    }

    /// The node whose geometry was hit.
    open var node: SCNNode { hitNode }

    /// The index of the geometry element that was hit.
    public let geometryIndex: Int

    /// The index of the primitive that was hit in its geometry element.
    public let faceIndex: Int

    /// The point that was hit, in the node's coordinates.
    open var simdLocalCoordinates: SIMD3<Float> { local }

    /// The point that was hit, in the scene's coordinates.
    open var simdWorldCoordinates: SIMD3<Float> {
        let world = model * SIMD4(local, 1)
        return SIMD3(world.x, world.y, world.z)
    }

    /// The surface normal at the point, in the node's coordinates.
    open var simdLocalNormal: SIMD3<Float> { localNormalVector }

    /// The surface normal at the point, in the scene's coordinates.
    open var simdWorldNormal: SIMD3<Float> {
        // Normals transform by the inverse transpose of the upper 3×3 part.
        let c = model.columns
        let linear = simd_float3x3(columns: (SIMD3(c.0.x, c.0.y, c.0.z), SIMD3(c.1.x, c.1.y, c.1.z),
                                             SIMD3(c.2.x, c.2.y, c.2.z)))
        return simd_normalize(linear.inverse.transpose * localNormalVector)
    }

    /// The node's world transform when the test ran.
    open var simdModelTransform: simd_float4x4 { model }

    open var localCoordinates: SCNVector3 { SCNVector3(simdLocalCoordinates) }
    open var worldCoordinates: SCNVector3 { SCNVector3(simdWorldCoordinates) }
    open var localNormal: SCNVector3 { SCNVector3(simdLocalNormal) }
    open var worldNormal: SCNVector3 { SCNVector3(simdWorldNormal) }
    open var modelTransform: SCNMatrix4 { SCNMatrix4(model) }
}

// MARK: Node renderer delegate

/// An object that draws a node with its own Metal commands.
///
/// `renderNode(_:renderer:arguments:)` is an optional requirement in Apple's
/// protocol. Here it is an ordinary requirement with a default implementation
/// that draws nothing.
public protocol SCNNodeRendererDelegate: NSObjectProtocol {
    /// Draws the node. `arguments` holds the transforms in effect, as NSValue
    /// objects of SCNMatrix4, under the keys `SCNModelTransform`,
    /// `SCNViewTransform`, `SCNProjectionTransform` and their combinations.
    func renderNode(_ node: SCNNode, renderer: SCNRenderer, arguments: [String: Any])
}

extension SCNNodeRendererDelegate {
    public func renderNode(_ node: SCNNode, renderer: SCNRenderer, arguments: [String: Any]) {}
}

// MARK: Scene renderer

/// How many samples a renderer takes for each pixel to smooth edges.
public enum SCNAntialiasingMode: UInt, Sendable {
    case none = 0
    case multisampling2X = 1
    case multisampling4X = 2
    case multisampling8X = 3
    case multisampling16X = 4
}

/// What every object that renders a scene offers.
///
/// Where Apple's requirement has a default argument, the protocol declares
/// the full form, because a protocol requirement cannot carry a default value.
public protocol SCNSceneRenderer: NSObjectProtocol {
    /// The scene to render.
    var scene: SCNScene? { get set }

    /// The node whose camera, or light, the scene is seen from.
    var pointOfView: SCNNode? { get set }

    /// Whether a scene without lights is lit by a light at the point of view.
    var autoenablesDefaultLighting: Bool { get set }

    /// Whether depth is stored reversed, with the far plane at 0, which
    /// spreads precision more evenly over distance.
    var usesReverseZ: Bool { get set }

    /// The time, in seconds, at which the scene is shown.
    var sceneTime: TimeInterval { get set }

    /// The Metal device the renderer draws with.
    var device: (any MTLDevice)? { get }

    /// What a point of the rendered image shows, as results nearest first.
    func hitTest(_ point: CGPoint, options: [SCNHitTestOption: Any]?) -> [SCNHitTestResult]

    /// Whether any part of a node would be visible from a point of view.
    func isNode(_ node: SCNNode, insideFrustumOf pointOfView: SCNNode) -> Bool

    /// The nodes that would be visible from a point of view.
    func nodesInsideFrustum(of pointOfView: SCNNode) -> [SCNNode]

    /// A scene point in the coordinates of the rendered image; `z` is depth.
    func projectPoint(_ point: SCNVector3) -> SCNVector3

    /// The scene point for a point of the rendered image and a depth in `z`.
    func unprojectPoint(_ point: SCNVector3) -> SCNVector3

    /// Readies a scene, a node, a geometry or a material for rendering, on
    /// the calling thread. `block`, when given, is polled and stops the work
    /// by returning true. Returns whether the work completed.
    func prepare(_ object: Any, shouldAbortBlock block: (() -> Bool)?) -> Bool

    /// Readies objects for rendering in the background, then calls the
    /// handler with whether the work completed.
    func prepare(_ objects: [Any], completionHandler: (@Sendable (Bool) -> Void)?)
}

/// A renderer that draws a scene into render passes the caller sets up.
open class SCNRenderer: NSObject, SCNSceneRenderer {
    /// The device given at creation, or the system's default device once
    /// something has asked for it.
    private var renderDevice: (any MTLDevice)?

    public override init() {
        super.init()
    }

    /// A renderer that draws with a Metal device, or with the system's
    /// default device when `device` is nil.
    public convenience init(device: (any MTLDevice)?, options: [AnyHashable: Any]? = nil) {
        self.init()
        renderDevice = device
    }

    open var scene: SCNScene?
    open var pointOfView: SCNNode?
    open var autoenablesDefaultLighting: Bool = false
    open var usesReverseZ: Bool = true
    open var sceneTime: TimeInterval = 0
    open var device: (any MTLDevice)? {
        if renderDevice == nil { renderDevice = MTLCreateSystemDefaultDevice() }
        return renderDevice
    }

    // MARK: Rendering

    /// Renders the scene at its current time into a render pass of the
    /// caller's command buffer, which the renderer does not commit.
    ///
    /// `viewport` is in pixels of the pass's attachments, with its origin at
    /// the bottom left, as the points of `projectPoint` are. The pass's load
    /// actions decide what is under the scene: the scene's background is
    /// not drawn into a pass the caller made.
    open func render(withViewport viewport: CGRect, commandBuffer: any MTLCommandBuffer,
                     passDescriptor renderPassDescriptor: MTLRenderPassDescriptor) {
        _renderFrame(viewport: viewport, commandBuffer: commandBuffer, pass: renderPassDescriptor)
    }

    /// Renders the scene as it is at `time` into a render pass. With no
    /// actions or animations, the scene at `time` is the scene as it is;
    /// `time` becomes `sceneTime`, which shader modifiers read.
    open func render(atTime time: TimeInterval, viewport: CGRect, commandBuffer: any MTLCommandBuffer,
                     passDescriptor renderPassDescriptor: MTLRenderPassDescriptor) {
        sceneTime = time
        _renderFrame(viewport: viewport, commandBuffer: commandBuffer, pass: renderPassDescriptor)
    }

    /// The uniform buffers of this renderer's frames.
    let _uniformPool = UniformBufferPool()

    private struct CurrentFrame {
        var encoder: any MTLRenderCommandEncoder
        var pass: MTLRenderPassDescriptor
        var configuration: PassConfiguration
    }

    private let frameLock = NSLock()
    private var currentFrame: CurrentFrame?

    func _beginFrame(encoder: any MTLRenderCommandEncoder, pass: MTLRenderPassDescriptor, configuration: PassConfiguration) {
        frameLock.withLock { currentFrame = CurrentFrame(encoder: encoder, pass: pass, configuration: configuration) }
    }

    func _endFrame() {
        frameLock.withLock {
            if let frame = currentFrame { lastPass = frame.pass }
            currentFrame = nil
        }
    }

    /// The encoder of the frame being rendered: set during
    /// `render(withViewport:commandBuffer:passDescriptor:)`, and so inside a
    /// node renderer delegate's call; nil otherwise.
    open var currentRenderCommandEncoder: (any MTLRenderCommandEncoder)? {
        frameLock.withLock { currentFrame?.encoder }
    }

    /// The render pass of the frame being rendered, or of the last one.
    open var currentRenderPassDescriptor: MTLRenderPassDescriptor {
        frameLock.withLock { currentFrame?.pass ?? lastPass }
    }

    private var lastPass = MTLRenderPassDescriptor()

    /// The pixel format of the first colour attachment of the frame being
    /// rendered; `invalid` outside a frame.
    open var colorPixelFormat: MTLPixelFormat {
        frameLock.withLock { currentFrame?.configuration.colorFormats[0] ?? .invalid }
    }

    /// The pixel format of the depth attachment of the frame being rendered;
    /// `invalid` outside a frame or without one.
    open var depthPixelFormat: MTLPixelFormat {
        frameLock.withLock { currentFrame?.configuration.depthFormat ?? .invalid }
    }

    /// The pixel format of the stencil attachment of the frame being
    /// rendered; `invalid` outside a frame or without one.
    open var stencilPixelFormat: MTLPixelFormat {
        frameLock.withLock { currentFrame?.configuration.stencilFormat ?? .invalid }
    }

    /// Advances actions, animations and physics to `time` without drawing.
    open func update(atTime time: TimeInterval) {
        unimplemented()
    }

    /// The time at which the scene next needs a frame, or infinity when
    /// nothing in it is changing.
    open var nextFrameTime: TimeInterval {
        unimplemented()
    }

    /// An image of the scene as it is at `time`, `size` points in extent
    /// (a renderer has no screen: a point is a pixel), over the scene's
    /// background colour, with as many samples per pixel as the mode asks
    /// and the device has. See Renderer/Snapshot.swift.
    open func snapshot(atTime time: TimeInterval, with size: CGSize,
                       antialiasingMode: SCNAntialiasingMode) -> NSImage {
        _snapshot(atTime: time, size: size, antialiasingMode: antialiasingMode)
    }

    private var snapshotQueue: (any MTLCommandQueue)?

    /// The queue snapshots are drawn on, made on first use.
    func _snapshotQueue(_ device: any MTLDevice) -> any MTLCommandQueue {
        frameLock.withLock {
            if let snapshotQueue { return snapshotQueue }
            guard let queue = device.makeCommandQueue() else { fatalError("WSUSceneKit: no command queue for a snapshot") }
            snapshotQueue = queue
            return queue
        }
    }

    // MARK: Preparing resources

    /// Builds, on the calling thread, everything a first frame showing
    /// `object` (a scene, a node and what is below it, a geometry or a
    /// material) would otherwise build: buffers, the shaders translated and
    /// compiled, pipelines. `block` is polled between objects and stops the
    /// work by returning true. Returns whether the work completed. See
    /// Renderer/Preparation.swift.
    open func prepare(_ object: Any, shouldAbortBlock block: (() -> Bool)? = nil) -> Bool {
        guard let device else { return false }
        SCNTransaction.lock()
        let items = Self._preparationItems([object])
        SCNTransaction.unlock()
        return Self._prepare(items, resources: SceneRenderResources.shared(for: device), abort: block)
    }

    /// Builds what `prepare(_:shouldAbortBlock:)` builds, for several
    /// objects, in the background, then calls the handler once, on a
    /// background thread, with whether the work completed. The objects are
    /// read before this returns.
    open func prepare(_ objects: [Any], completionHandler: (@Sendable (Bool) -> Void)? = nil) {
        guard let device else {
            DispatchQueue.global(qos: .userInitiated).async { completionHandler?(false) }
            return
        }
        SCNTransaction.lock()
        let work = PreparationWork(Self._preparationItems(objects))
        SCNTransaction.unlock()
        let resources = SceneRenderResources.shared(for: device)
        DispatchQueue.global(qos: .userInitiated).async {
            let completed = Self._prepare(work.items, resources: resources, abort: nil)
            completionHandler?(completed)
        }
    }

    /// Readies objects for rendering in the background. Returns whether the
    /// work completed.
    open func prepare(_ objects: [Any]) async -> Bool {
        await withCheckedContinuation { continuation in
            prepare(objects, completionHandler: { continuation.resume(returning: $0) })
        }
    }

    // MARK: Viewport

    private let viewportLock = NSLock()
    private var lastViewport = CGRect.zero

    /// The viewport of the last frame: the rectangle given to
    /// `render(withViewport:commandBuffer:passDescriptor:)` or
    /// `render(atTime:viewport:commandBuffer:passDescriptor:)`, or the bounds
    /// of the image `snapshot(atTime:with:antialiasingMode:)` made. Zero
    /// before the first frame.
    ///
    /// A renderer has no view, so this is where projectPoint, unprojectPoint,
    /// hitTest and the frustum queries take the size of the image from, as
    /// SceneKit's renderer does. Before the first frame the viewport has no
    /// area: points project onto its origin, unprojected points are not
    /// finite, hit tests find nothing, and the frustum queries take the view
    /// to be square.
    open var currentViewport: CGRect { viewportLock.withLock { lastViewport } }

    /// Records the viewport of a frame. Rendering and snapshots call this
    /// before they draw.
    func _setCurrentViewport(_ viewport: CGRect) {
        viewportLock.withLock { lastViewport = viewport }
    }

    // MARK: Queries
    //
    // The queries read the scene under SCNTransaction's lock, the one a render
    // thread holds while it reads the scene, and change nothing in it. They see
    // what a frame would show: not yet what an open transaction has changed.

    /// The point of view as it is now, in the current viewport.
    func _viewpoint(of pointOfView: SCNNode?, fitsDepthToScene: Bool) -> SceneViewpoint {
        SceneViewpoint(pointOfView: pointOfView, scene: scene, viewport: currentViewport,
                       fitsDepthToScene: fitsDepthToScene)
    }

    /// What the point of the image shows, from the point of view through the
    /// current viewport (see `currentViewport`). `point` is in the viewport's
    /// coordinates, origin at the bottom left. The options are SceneKit's; see
    /// SCNHitTesting.swift for what Apple leaves open.
    open func hitTest(_ point: CGPoint, options: [SCNHitTestOption: Any]? = nil) -> [SCNHitTestResult] {
        var native: [String: Any] = [:]
        for (key, value) in options ?? [:] { native[key.rawValue] = value }
        let parsed = HitTestOptions(native)
        SCNTransaction.lock()
        defer { SCNTransaction.unlock() }
        guard let root = parsed.rootNode ?? scene?.rootNode else { return [] }
        let ray = _viewpoint(of: pointOfView, fitsDepthToScene: true).pickRay(through: point,
                                                                             clipToZRange: parsed.clipToZRange)
        return SceneHitTest.results(ray: ray, root: root, options: parsed)
    }

    /// Whether the box around the node and everything below it is at least
    /// partly inside the view volume of `pointOfView`'s camera, between its
    /// own `zNear` and `zFar`, with the current viewport's proportions. A
    /// node with no geometry at or below it is not inside. Hidden nodes and
    /// categories are not considered: this is a question of geometry only.
    open func isNode(_ node: SCNNode, insideFrustumOf pointOfView: SCNNode) -> Bool {
        SCNTransaction.lock()
        defer { SCNTransaction.unlock() }
        guard let box = node._measuredBounds(asShown: true) else { return false }
        return _viewpoint(of: pointOfView, fitsDepthToScene: false)
            .mayContain(box, worldTransform: SceneProjection.double(node._shownWorldTransform))
    }

    /// The nodes of the scene that `pointOfView`'s camera would draw, parent
    /// before children: those with geometry that is at least partly inside
    /// its view volume (between its own `zNear` and `zFar`), that share a
    /// category bit with the camera, and that are not hidden or below a
    /// hidden node.
    open func nodesInsideFrustum(of pointOfView: SCNNode) -> [SCNNode] {
        SCNTransaction.lock()
        defer { SCNTransaction.unlock() }
        guard let scene else { return [] }
        return _viewpoint(of: pointOfView, fitsDepthToScene: false).visibleNodes(in: scene).map(\.node)
    }

    /// A scene point in the current viewport's coordinates, origin at the
    /// bottom left, with z = 0 on the near clipping plane and 1 on the far one.
    open func projectPoint(_ point: SCNVector3) -> SCNVector3 {
        SCNTransaction.lock()
        defer { SCNTransaction.unlock() }
        return SCNVector3(_viewpoint(of: pointOfView, fitsDepthToScene: true).project(SIMD3<Double>(point)))
    }

    /// The scene point for a point of the current viewport and a depth in
    /// `z`, the inverse of `projectPoint(_:)`.
    open func unprojectPoint(_ point: SCNVector3) -> SCNVector3 {
        SCNTransaction.lock()
        defer { SCNTransaction.unlock() }
        return SCNVector3(_viewpoint(of: pointOfView, fitsDepthToScene: true).unproject(SIMD3<Double>(point)))
    }
}
