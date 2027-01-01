// Projection: from a camera's properties to a matrix, and from a point of
// view and a viewport to the view and projection of one frame or one query.
//
// Conventions. Apple documents the first four; the rest are choices made
// here, and the renderer, hit testing and an app's own shaders all follow
// them.
//
// 1. Coordinates are right-handed. A camera looks down the negative Z axis
//    of its node, with positive Y up and positive X to the right
//    (`SCNNode.localFront` is (0, 0, -1)). View space is the coordinate
//    space of the point-of-view node; the view transform is the inverse of
//    that node's world transform.
// 2. `fieldOfView` is the whole angle, in degrees, along
//    `projectionDirection`; `orthographicScale` is half the visible extent
//    along it. The other direction follows from the viewport's ratio of
//    width to height. LAD's tests confirm the orthographic case for a
//    vertical direction: m22 = 1 / scale and m11 = 1 / (scale × width /
//    height) (Apps/LAD/Upstream/Tests/LADTests/CameraProjectionTests.swift),
//    and its own projection code takes the vertical half-height as
//    tan(fieldOfView / 2) (Apps/LAD/Upstream/Sources/LAD/Viewport.swift,
//    `cameraBasis()`).
// 3. `projectPoint` returns z = 0 on the near clipping plane and z = 1 on the
//    far one, and `unprojectPoint` takes z the same way, whatever
//    `usesReverseZ` says.
// 4. A matrix is SceneKit's SCNMatrix4: a row vector multiplied on the left,
//    so `simd_double4x4(m)` multiplies column vectors on its right.
// 5. Choice: `SCNCamera.projectionTransform` maps view space to OpenGL's
//    clip space, -w <= z <= w, the near plane at z / w = -1 and the far plane
//    at +1, with w = -z(view) for a perspective camera and 1 for an
//    orthographic one. Apple does not document the depth range of this
//    matrix; SceneKit's camera matrices are OpenGL-style (for the default
//    camera, m33 = -(f + n) / (f - n) = -1.0202 and m43 = -2fn / (f - n) =
//    -2.0202), and an app that assigns its own matrix is assumed to use the
//    same form.
// 6. Choice: the renderer draws into Metal's clip space, 0 <= z <= w. With
//    `usesReverseZ` the near plane is at z / w = 1 and the far plane at 0.
//    `SceneProjection.clipSpaceProjection(_:usesReverseZ:)` is the one place
//    that converts a camera's matrix to it and the one place reverse depth
//    is applied. That matrix is what `scn_frame.projectionTransform` and a
//    node renderer delegate's `SCNProjectionTransform` must be.
// 7. Choice: screen coordinates (projectPoint, unprojectPoint, hitTest) are
//    points in the renderer's viewport with the origin at its bottom-left
//    corner and y upwards, as in an unflipped macOS view such as SCNView.
//    LAD's own replacement for SCNView's projectPoint keeps that origin
//    (Viewport.swift, `projectPoint(_:)`).
// 8. Choice: `automaticallyAdjustsZRange` fits the clipping planes to the
//    sphere around the world-space boxes of the nodes the camera can see
//    (not hidden, sharing a category bit with the camera, with geometry),
//    with 1% of its diameter to spare at each end; a diameter under 1% of
//    the distance (a single point) counts as that much. Fitted to the boxes'
//    own depths, the near plane of a wide flat scene seen face-on would lie
//    close before it and cut off what a shader lifts toward the eye by some
//    pixels, which an app may do by more than such a scene is deep. Around
//    the sphere there is as much room as the scene is wide, and the range
//    does not change as the camera turns about the scene. A perspective
//    camera's near plane is kept at least a hundred-thousandth of the far
//    plane's distance, and an orthographic camera's near plane at least 0:
//    a camera sees nothing behind itself. The camera's own `zNear` and
//    `zFar` are not changed.
//    The fitted range is used for rendering, projectPoint, unprojectPoint
//    and hitTest; the frustum queries use the camera's own planes, which is
//    what LAD's tests record of SceneKit ("Auto-fitted planes are internal
//    to rendering; SceneKit's separate frustum query still uses the
//    camera's explicit zNear/zFar values", CameraClippingTests.swift).

/// The arithmetic of projections, free of any scene object.
enum SceneProjection {
    /// The ratio of width to height, or 1 for a size without area.
    static func aspectRatio(of size: CGSize) -> Double {
        let width = Double(size.width), height = Double(size.height)
        guard width > 0, height > 0, width.isFinite, height.isFinite else { return 1 }
        return width / height
    }

    /// A perspective projection, OpenGL depth (convention 5).
    ///
    /// With t = tan(fieldOfView / 2) and a = width / height: for a vertical
    /// direction sx = 1 / (t·a) and sy = 1 / t; for a horizontal one sx = 1 / t
    /// and sy = a / t. Then z' = ((f + n)·z + 2fn) / (n - f) and w' = -z.
    static func perspective(fieldOfView: Double, direction: SCNCameraProjectionDirection, aspectRatio: Double,
                            zNear n: Double, zFar f: Double) -> simd_double4x4 {
        let tangent = tan(fieldOfView * .pi / 360)
        let sx: Double, sy: Double
        switch direction {
        case .vertical: sx = 1 / (tangent * aspectRatio); sy = 1 / tangent
        case .horizontal: sx = 1 / tangent; sy = aspectRatio / tangent
        }
        return simd_double4x4(columns: (SIMD4(sx, 0, 0, 0), SIMD4(0, sy, 0, 0),
                                        SIMD4(0, 0, (f + n) / (n - f), -1), SIMD4(0, 0, 2 * f * n / (n - f), 0)))
    }

    /// An orthographic projection, OpenGL depth (convention 5).
    ///
    /// With s the scale and a = width / height: for a vertical direction
    /// sx = 1 / (s·a) and sy = 1 / s; for a horizontal one sx = 1 / s and
    /// sy = a / s. Then z' = (2z + f + n) / (n - f) and w' = 1.
    static func orthographic(scale: Double, direction: SCNCameraProjectionDirection, aspectRatio: Double,
                             zNear n: Double, zFar f: Double) -> simd_double4x4 {
        let sx: Double, sy: Double
        switch direction {
        case .vertical: sx = 1 / (scale * aspectRatio); sy = 1 / scale
        case .horizontal: sx = 1 / scale; sy = aspectRatio / scale
        }
        return simd_double4x4(columns: (SIMD4(sx, 0, 0, 0), SIMD4(0, sy, 0, 0),
                                        SIMD4(0, 0, 2 / (n - f), 0), SIMD4(0, 0, (f + n) / (n - f), 1)))
    }

    /// Whether a projection is a perspective one: its w row is not (0, 0, 0, 1).
    static func isPerspective(_ projection: simd_double4x4) -> Bool {
        projection.columns.3.w == 0
    }

    /// The camera's matrix converted to the clip space the renderer draws
    /// into (convention 6): depth from 0 to 1, reversed when asked. This is
    /// the only place reverse depth is applied.
    ///
    /// z_metal = (z_gl + w) / 2; reversed, z = w - z_metal = (w - z_gl) / 2.
    static func clipSpaceProjection(_ projection: simd_double4x4, usesReverseZ: Bool) -> simd_double4x4 {
        let depth = simd_double4x4(rows: [SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0),
                                          usesReverseZ ? SIMD4(0, 0, -0.5, 0.5) : SIMD4(0, 0, 0.5, 0.5),
                                          SIMD4(0, 0, 0, 1)])
        return depth * projection
    }

    static func double(_ m: simd_float4x4) -> simd_double4x4 {
        simd_double4x4(columns: (SIMD4<Double>(m.columns.0), SIMD4<Double>(m.columns.1),
                                 SIMD4<Double>(m.columns.2), SIMD4<Double>(m.columns.3)))
    }

    static func float(_ m: simd_double4x4) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1),
                                SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3)))
    }

    static func transform(_ m: simd_double4x4, _ point: SIMD3<Double>) -> SIMD3<Double> {
        let p = m * SIMD4(point, 1)
        return SIMD3(p.x, p.y, p.z)
    }

    /// The eight corners of a box.
    static func corners(_ box: (min: SIMD3<Float>, max: SIMD3<Float>)) -> [SIMD3<Double>] {
        (0..<8).map { corner in
            SIMD3(Double(corner & 1 == 0 ? box.min.x : box.max.x), Double(corner & 2 == 0 ? box.min.y : box.max.y),
                  Double(corner & 4 == 0 ? box.min.z : box.max.z))
        }
    }
}

// MARK: Walking the scene

extension SCNNode {
    /// The world transform renderers show. The caller holds SCNTransaction's lock.
    var _shownWorldTransform: simd_float4x4 {
        let values = _state.shown
        return values.parent.map { $0._shownWorldTransform * values.matrix } ?? values.matrix
    }

    /// As renderers show the scene, calls `visit` with this node and each
    /// node below it, parent before children, and with the transform from each to the scene's
    /// coordinates, built up the tree in the same Float arithmetic as
    /// `simdWorldTransform`. With `skippingHidden`, a hidden node and
    /// everything below it are left out. Setting `stop` ends the walk.
    func _walk(worldTransform: simd_float4x4, skippingHidden: Bool,
               _ visit: (SCNNode, simd_float4x4, inout Bool) -> Void) {
        var stop = false
        _walk(worldTransform: worldTransform, skippingHidden: skippingHidden, stop: &stop, visit)
    }

    private func _walk(worldTransform: simd_float4x4, skippingHidden: Bool, stop: inout Bool,
                       _ visit: (SCNNode, simd_float4x4, inout Bool) -> Void) {
        if skippingHidden && _state.shown.isHidden { return }
        visit(self, worldTransform, &stop)
        if stop { return }
        for child in _state.shown.childNodes {
            child._walk(worldTransform: worldTransform * child._state.shown.matrix, skippingHidden: skippingHidden,
                        stop: &stop, visit)
            if stop { return }
        }
    }
}

// MARK: A point of view fixed for one frame or one query

/// What renderers show from a point of view in a viewport: the camera, the view and
/// projection transforms, and the clipping planes in effect. Made once per
/// frame or per query, so that every point of it agrees.
///
/// For the renderer: `viewTransform` and `clipSpaceProjection(usesReverseZ:)`
/// are a frame's view and projection matrices, and `visibleNodes(in:)` walks
/// the nodes to draw.
struct SceneViewpoint {
    /// The node seen from, or nil for the default point of view: the scene's
    /// origin, looking down negative Z.
    let node: SCNNode?
    /// The settings of the node's camera, or a camera's default settings
    /// when the node has none (or there is no node).
    let camera: SCNCamera.Values
    let viewport: CGRect
    /// The point of view's world transform.
    let worldTransform: simd_double4x4
    /// From the scene's coordinates to the camera's.
    let viewTransform: simd_double4x4
    /// The clipping planes in effect: the camera's own, or fitted to the
    /// scene (convention 8). An assigned projection carries its own.
    let zNear: Double
    let zFar: Double
    /// The camera's projection for the viewport and planes, OpenGL depth.
    let projection: simd_double4x4
    let viewProjection: simd_double4x4
    let inverseViewProjection: simd_double4x4

    /// The point of view a renderer uses: the one it was given, or else the
    /// first node in the scene that carries a camera, parent before children.
    static func resolvedPointOfView(_ pointOfView: SCNNode?, scene: SCNScene?) -> SCNNode? {
        if let pointOfView { return pointOfView }
        var found: SCNNode?
        scene?.rootNode._walk(worldTransform: matrix_identity_float4x4, skippingHidden: false) { node, _, stop in
            if node._state.shown.camera != nil { found = node; stop = true }
        }
        return found
    }

    /// A viewpoint from `pointOfView` (resolved as a renderer does) into a
    /// viewport. `fitsDepthToScene` lets `automaticallyAdjustsZRange` take
    /// effect; the frustum queries pass false.
    init(pointOfView: SCNNode?, scene: SCNScene?, viewport: CGRect, fitsDepthToScene: Bool) {
        let node = Self.resolvedPointOfView(pointOfView, scene: scene)
        self.node = node
        let camera = node?._state.shown.camera?._state.shown ?? SCNCamera.Values()
        self.camera = camera
        self.viewport = viewport
        let world = node.map { SceneProjection.double($0._shownWorldTransform) } ?? matrix_identity_double4x4
        worldTransform = world
        viewTransform = world.inverse
        var range = (near: camera.zNear, far: camera.zFar)
        if fitsDepthToScene, camera.automaticallyAdjustsZRange, camera.assignedProjection == nil, let scene,
           let fitted = Self.fittedDepthRange(scene: scene, camera: camera, viewTransform: world.inverse) {
            range = fitted
        }
        zNear = range.near
        zFar = range.far
        projection = camera.projection(aspectRatio: SceneProjection.aspectRatio(of: viewport.size),
                                       zNear: range.near, zFar: range.far)
        viewProjection = projection * viewTransform
        inverseViewProjection = viewProjection.inverse
    }

    /// The clipping planes fitted to what the camera sees (convention 8), or
    /// nil when it sees nothing in front of it.
    static func fittedDepthRange(scene: SCNScene, camera: SCNCamera.Values,
                                 viewTransform: simd_double4x4) -> (near: Double, far: Double)? {
        var low = SIMD3(repeating: Double.infinity), high = -low
        scene.rootNode._walk(worldTransform: scene.rootNode._state.shown.matrix, skippingHidden: true) { node, world, _ in
            guard node._state.shown.categoryBitMask & camera.categoryBitMask != 0,
                  let box = node._state.shown.geometry?._measuredBounds(asShown: true) else { return }
            let toWorld = SceneProjection.double(world)
            for corner in SceneProjection.corners(box) {
                let place = SceneProjection.transform(toWorld, corner)
                low = simd_min(low, place)
                high = simd_max(high, place)
            }
        }
        let distance = -SceneProjection.transform(viewTransform, (low + high) / 2).z
        guard distance.isFinite else { return nil }
        // A scene of next to no size is fitted as if it were 1% of its
        // distance across, so that the planes stay far enough apart for a
        // 32-bit depth buffer to resolve it.
        let radius = 1.02 * max(simd_length(high - low) / 2, 0.005 * max(abs(distance), 1))
        var near = distance - radius
        let far = distance + radius
        if camera.usesOrthographicProjection {
            near = max(near, 0)
            guard far > near else { return nil }
        } else {
            guard far > 0 else { return nil }
            near = max(near, far * 1e-5)
        }
        return (near, far)
    }

    var isPerspective: Bool { SceneProjection.isPerspective(projection) }

    /// The frame's projection in the clip space the renderer draws into.
    func clipSpaceProjection(usesReverseZ: Bool) -> simd_double4x4 {
        SceneProjection.clipSpaceProjection(projection, usesReverseZ: usesReverseZ)
    }

    /// The point of view's position in the scene.
    var eye: SIMD3<Double> { SIMD3(worldTransform.columns.3.x, worldTransform.columns.3.y, worldTransform.columns.3.z) }

    // MARK: Screen and scene

    /// A scene point in screen coordinates (convention 7), with z = 0 on the
    /// near plane and 1 on the far plane (convention 3).
    func project(_ point: SIMD3<Double>) -> SIMD3<Double> {
        let clip = viewProjection * SIMD4(point, 1)
        let ndc = SIMD3(clip.x, clip.y, clip.z) / clip.w
        return SIMD3(Double(viewport.minX) + (ndc.x + 1) / 2 * Double(viewport.width),
                     Double(viewport.minY) + (ndc.y + 1) / 2 * Double(viewport.height),
                     (ndc.z + 1) / 2)
    }

    /// The scene point for screen coordinates and a depth, the inverse of
    /// `project(_:)`.
    func unproject(_ point: SIMD3<Double>) -> SIMD3<Double> {
        let ndc = SIMD4(2 * (point.x - Double(viewport.minX)) / Double(viewport.width) - 1,
                        2 * (point.y - Double(viewport.minY)) / Double(viewport.height) - 1,
                        2 * point.z - 1, 1)
        let world = inverseViewProjection * ndc
        return SIMD3(world.x, world.y, world.z) / world.w
    }

    /// The ray from the camera through a screen point, as a hit test casts
    /// it. With `clipToZRange` it runs from the near plane (t = 0) to the far
    /// plane (t = 1); without, from the eye of a perspective camera, or the
    /// plane of an orthographic one, on without end. Lines and points are
    /// hit within one pixel of it: the extent of a pixel at the depth of the
    /// closest approach.
    func pickRay(through point: CGPoint, clipToZRange: Bool) -> SceneRay {
        let near = unproject(SIMD3(Double(point.x), Double(point.y), 0))
        let far = unproject(SIMD3(Double(point.x), Double(point.y), 1))
        let direction = far - near
        // Depth in front of the camera along the ray: depth(t) = d0 + t·d1.
        let d0 = -SceneProjection.transform(viewTransform, near).z
        let d1 = -(viewTransform * SIMD4(direction, 0)).z
        var tMin = 0.0, tMax = 1.0
        if !clipToZRange {
            tMax = .infinity
            tMin = d1 != 0 ? -d0 / d1 : 0
        }
        // A pixel's extent at depth d is 2d / (sy·height) for a perspective
        // camera and 2 / (sy·height) for an orthographic one, sy being m22.
        let pixel = 2 / (abs(projection.columns.1.y) * Double(viewport.height))
        let tolerance = isPerspective ? (pixel * d0, pixel * d1) : (pixel, 0)
        return SceneRay(origin: near, direction: direction, tMin: tMin, tMax: tMax,
                        toleranceBase: tolerance.0, toleranceSlope: tolerance.1)
    }

    // MARK: Frustum

    /// Whether a box, in the coordinates of a node with the given world
    /// transform, may be seen: false only when all eight corners lie beyond
    /// the same plane of the view volume. A box near a corner of the volume
    /// can pass without being seen, as `isNode(_:insideFrustumOf:)` allows.
    func mayContain(_ box: (min: SIMD3<Float>, max: SIMD3<Float>), worldTransform model: simd_double4x4) -> Bool {
        let matrix = viewProjection * model
        var outside = [true, true, true, true, true, true]
        for corner in SceneProjection.corners(box) {
            let clip = matrix * SIMD4(corner, 1)
            outside[0] = outside[0] && clip.x < -clip.w
            outside[1] = outside[1] && clip.x > clip.w
            outside[2] = outside[2] && clip.y < -clip.w
            outside[3] = outside[3] && clip.y > clip.w
            outside[4] = outside[4] && clip.z < -clip.w
            outside[5] = outside[5] && clip.z > clip.w
        }
        return !outside.contains(true)
    }

    /// The nodes the renderer draws, parent before children, with their
    /// world transforms: those that are not hidden (nor below a hidden
    /// node), that share a category bit with the camera, that have geometry,
    /// and whose geometry's box may be in view.
    func visibleNodes(in scene: SCNScene) -> [(node: SCNNode, worldTransform: simd_float4x4)] {
        var visible: [(node: SCNNode, worldTransform: simd_float4x4)] = []
        let mask = camera.categoryBitMask
        scene.rootNode._walk(worldTransform: scene.rootNode._state.shown.matrix, skippingHidden: true) { node, world, _ in
            guard node._state.shown.categoryBitMask & mask != 0, let box = node._state.shown.geometry?._measuredBounds(asShown: true),
                  mayContain(box, worldTransform: SceneProjection.double(world)) else { return }
            visible.append((node, world))
        }
        return visible
    }
}

/// A ray or a segment that a hit test casts, in the scene's coordinates: the
/// points origin + t·direction for tMin <= t <= tMax. A line or a point is hit
/// when it passes within toleranceBase + t·toleranceSlope of it.
struct SceneRay {
    var origin: SIMD3<Double>
    var direction: SIMD3<Double>
    var tMin: Double
    var tMax: Double
    var toleranceBase: Double
    var toleranceSlope: Double

    func point(at t: Double) -> SIMD3<Double> { origin + t * direction }

    func tolerance(at t: Double) -> Double { max(0, toleranceBase + t * toleranceSlope) }
}
