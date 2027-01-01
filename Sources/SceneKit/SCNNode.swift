// SCNNode: an element of the scene graph.

import ShimSupport

/// A position and transform in a scene, to which a geometry, a light or a
/// camera can be attached, and which can have child nodes.
///
/// A node keeps one local transform as a matrix of Float. `position`,
/// `orientation`, `rotation`, `eulerAngles` and `scale` are views of it:
/// setting one rebuilds the matrix from translation, rotation and scale.
open class SCNNode: NSObject, NSCopying, SCNBoundingVolume, SceneObject {
    /// What renderers read of a node.
    struct Values {
        var light: SCNLight?
        var camera: SCNCamera?
        var geometry: SCNGeometry?
        var isHidden = false
        var opacity: CGFloat = 1
        var renderingOrder = 0
        var categoryBitMask = 1
        weak var rendererDelegate: (any SCNNodeRendererDelegate)?
        /// The local transform. Everything about it is derived from this.
        var matrix = matrix_identity_float4x4
        weak var parent: SCNNode?
        var childNodes: [SCNNode] = []
        /// A box set through `boundingBox`, which replaces the measured one.
        var assignedBoundingBox: (min: SCNVector3, max: SCNVector3)?
    }

    final var _state = SceneValues(Values())

    public override init() {
        super.init()
    }

    /// A node with a geometry attached.
    public convenience init(geometry: SCNGeometry?) {
        self.init()
        self.geometry = geometry
    }

    // MARK: Attachments

    open var name: String?
    open var light: SCNLight? {
        get { _state.current.light }
        set { _change { $0.light = newValue } }
    }
    open var camera: SCNCamera? {
        get { _state.current.camera }
        set { _change { $0.camera = newValue } }
    }
    open var geometry: SCNGeometry? {
        get { _state.current.geometry }
        set { _change { $0.geometry = newValue } }
    }

    // MARK: Appearance

    /// Whether the node and its descendants are left out of rendering.
    open var isHidden: Bool {
        get { _state.current.isHidden }
        set { _change { $0.isHidden = newValue } }
    }

    /// The opacity of the node, multiplied down the tree.
    open var opacity: CGFloat {
        get { _state.current.opacity }
        set { _change { $0.opacity = newValue } }
    }

    /// Where the node is drawn relative to others: lower values first.
    open var renderingOrder: Int {
        get { _state.current.renderingOrder }
        set { _change { $0.renderingOrder = newValue } }
    }

    open var castsShadow: Bool = true

    /// Bits that cameras, lights and hit tests match against their own masks.
    open var categoryBitMask: Int {
        get { _state.current.categoryBitMask }
        set { _change { $0.categoryBitMask = newValue } }
    }

    /// Whether actions and animations of the node and its descendants are paused.
    open var isPaused: Bool = false

    /// An object that draws the node in place of SceneKit. The node does not
    /// keep it alive.
    open var rendererDelegate: (any SCNNodeRendererDelegate)? {
        get { _state.current.rendererDelegate }
        set { _change { $0.rendererDelegate = newValue } }
    }

    // MARK: Local transform, simd

    /// The local transform. Everything below is derived from it.
    private var matrix: simd_float4x4 {
        get { _state.current.matrix }
        set { _change { $0.matrix = newValue } }
    }

    /// The rotation angles last assigned through `eulerAngles`, kept so that
    /// they read back as written. Cleared when the rotation changes otherwise.
    private var assignedEulerAngles: SIMD3<Float>?

    /// The axis and angle last assigned through `rotation`, kept likewise.
    private var assignedRotation: SIMD4<Float>?

    /// The transform from the node's coordinates to its parent's.
    open var simdTransform: simd_float4x4 {
        get { matrix }
        set {
            matrix = newValue
            assignedEulerAngles = nil
            assignedRotation = nil
        }
    }

    open var simdPosition: SIMD3<Float> {
        get { SIMD3(matrix.columns.3.x, matrix.columns.3.y, matrix.columns.3.z) }
        set { _change { $0.matrix.columns.3 = SIMD4(newValue, $0.matrix.columns.3.w) } }
    }

    /// The rotation as a unit quaternion.
    open var simdOrientation: simd_quatf {
        get { Self.decompose(matrix).orientation }
        set {
            setRotation(newValue)
            assignedEulerAngles = nil
            assignedRotation = nil
        }
    }

    /// The rotation as an axis in `x`, `y`, `z` and an angle in radians in `w`.
    open var simdRotation: SIMD4<Float> {
        get {
            if let assignedRotation { return assignedRotation }
            let orientation = simdOrientation
            let sine = simd_length(orientation.imag)
            // No rotation has no axis. SceneKit reports zero then.
            guard sine > Float.ulpOfOne else { return .zero }
            return SIMD4(orientation.imag / sine, 2 * atan2(sine, orientation.real))
        }
        set {
            let axis = SIMD3(newValue.x, newValue.y, newValue.z)
            let length = simd_length(axis)
            setRotation(length > 0 ? simd_quatf(angle: newValue.w, axis: axis / length)
                                   : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1))
            assignedEulerAngles = nil
            assignedRotation = newValue
        }
    }

    /// The rotation as pitch (about X), yaw (about Y) and roll (about Z), in
    /// radians. Roll is applied first, then yaw, then pitch.
    open var simdEulerAngles: SIMD3<Float> {
        get {
            if let assignedEulerAngles { return assignedEulerAngles }
            return Self.eulerAngles(of: simd_float3x3(simdOrientation))
        }
        set {
            setRotation(Self.orientation(eulerAngles: newValue))
            assignedEulerAngles = newValue
            assignedRotation = nil
        }
    }

    open var simdScale: SIMD3<Float> {
        get { Self.decompose(matrix).scale }
        set {
            let parts = Self.decompose(matrix)
            matrix = Self.compose(position: simdPosition, orientation: parts.orientation, scale: newValue)
        }
    }

    // MARK: Local transform, SceneKit types

    open var transform: SCNMatrix4 {
        get { SCNMatrix4(simdTransform) }
        set { simdTransform = simd_float4x4(newValue) }
    }

    open var position: SCNVector3 {
        get { SCNVector3(simdPosition) }
        set { simdPosition = SIMD3<Float>(newValue) }
    }

    /// The rotation as an axis in `x`, `y`, `z` and an angle in radians in `w`.
    open var rotation: SCNVector4 {
        get { SCNVector4(simdRotation) }
        set { simdRotation = SIMD4<Float>(newValue) }
    }

    /// The rotation as a unit quaternion.
    open var orientation: SCNQuaternion {
        get { SCNVector4(simdOrientation.vector) }
        set { simdOrientation = simd_quatf(vector: SIMD4<Float>(newValue)) }
    }

    /// The rotation as pitch (about X), yaw (about Y) and roll (about Z), in
    /// radians. Roll is applied first, then yaw, then pitch.
    open var eulerAngles: SCNVector3 {
        get { SCNVector3(simdEulerAngles) }
        set { simdEulerAngles = SIMD3<Float>(newValue) }
    }

    open var scale: SCNVector3 {
        get { SCNVector3(simdScale) }
        set { simdScale = SIMD3<Float>(newValue) }
    }

    // MARK: World transform

    /// The transform from the node's coordinates to the scene's.
    open var simdWorldTransform: simd_float4x4 {
        get { parent.map { $0.simdWorldTransform * matrix } ?? matrix }
        set { simdTransform = parent.map { $0.simdWorldTransform.inverse * newValue } ?? newValue }
    }

    open var simdWorldPosition: SIMD3<Float> {
        get {
            let column = simdWorldTransform.columns.3
            return SIMD3(column.x, column.y, column.z)
        }
        set {
            guard let parent else { simdPosition = newValue; return }
            let local = parent.simdWorldTransform.inverse * SIMD4(newValue, 1)
            simdPosition = SIMD3(local.x, local.y, local.z)
        }
    }

    open var simdWorldOrientation: simd_quatf {
        get { parent.map { $0.simdWorldOrientation * simdOrientation } ?? simdOrientation }
        set { simdOrientation = parent.map { $0.simdWorldOrientation.inverse * newValue } ?? newValue }
    }

    open var worldTransform: SCNMatrix4 { SCNMatrix4(simdWorldTransform) }

    open func setWorldTransform(_ worldTransform: SCNMatrix4) {
        simdWorldTransform = simd_float4x4(worldTransform)
    }

    open var worldPosition: SCNVector3 {
        get { SCNVector3(simdWorldPosition) }
        set { simdWorldPosition = SIMD3<Float>(newValue) }
    }

    open var worldOrientation: SCNQuaternion {
        get { SCNVector4(simdWorldOrientation.vector) }
        set { simdWorldOrientation = simd_quatf(vector: SIMD4<Float>(newValue)) }
    }

    // MARK: Axes

    /// The right-hand direction in a node's own coordinates: positive X.
    open class var simdLocalRight: SIMD3<Float> { SIMD3(1, 0, 0) }

    /// The upward direction in a node's own coordinates: positive Y.
    open class var simdLocalUp: SIMD3<Float> { SIMD3(0, 1, 0) }

    /// The direction a camera or light on a node faces, in the node's own
    /// coordinates: negative Z.
    open class var simdLocalFront: SIMD3<Float> { SIMD3(0, 0, -1) }

    /// The node's right-hand direction in the scene's coordinates.
    open var simdWorldRight: SIMD3<Float> { simdWorldOrientation.act(SCNNode.simdLocalRight) }

    /// The node's upward direction in the scene's coordinates.
    open var simdWorldUp: SIMD3<Float> { simdWorldOrientation.act(SCNNode.simdLocalUp) }

    /// The direction the node faces in the scene's coordinates.
    open var simdWorldFront: SIMD3<Float> { simdWorldOrientation.act(SCNNode.simdLocalFront) }

    open class var localRight: SCNVector3 { SCNVector3(simdLocalRight) }
    open class var localUp: SCNVector3 { SCNVector3(simdLocalUp) }
    open class var localFront: SCNVector3 { SCNVector3(simdLocalFront) }
    open var worldRight: SCNVector3 { SCNVector3(simdWorldRight) }
    open var worldUp: SCNVector3 { SCNVector3(simdWorldUp) }
    open var worldFront: SCNVector3 { SCNVector3(simdWorldFront) }

    // MARK: Hierarchy

    /// The node this one is a child of.
    open var parent: SCNNode? { _state.current.parent }

    open var childNodes: [SCNNode] { _state.current.childNodes }

    /// Adds a node after the other children, taking it out of any tree it was in.
    open func addChildNode(_ child: SCNNode) {
        insert(child, at: nil)
    }

    /// Adds a node at an index among the children.
    open func insertChildNode(_ child: SCNNode, at index: Int) {
        insert(child, at: index)
    }

    /// Renderers see the child leave one parent for the other in one step.
    private func insert(_ child: SCNNode, at index: Int?) {
        SCNTransaction.lock()
        defer { SCNTransaction.unlock() }
        child.removeFromParentNode()
        child._change { $0.parent = self }
        _change { $0.childNodes.insert(child, at: index ?? $0.childNodes.count) }
    }

    open func removeFromParentNode() {
        SCNTransaction.lock()
        defer { SCNTransaction.unlock() }
        guard let parent else { return }
        parent._change { $0.childNodes.removeAll { $0 === self } }
        _change { $0.parent = nil }
    }

    /// Puts `newChild` where `oldChild` is among the children.
    open func replaceChildNode(_ oldChild: SCNNode, with newChild: SCNNode) {
        SCNTransaction.lock()
        defer { SCNTransaction.unlock() }
        guard oldChild !== newChild, oldChild.parent === self else { return }
        newChild.removeFromParentNode()
        guard let index = childNodes.firstIndex(where: { $0 === oldChild }) else { return }
        oldChild._change { $0.parent = nil }
        newChild._change { $0.parent = self }
        _change { $0.childNodes[index] = newChild }
    }

    /// The first node with a name, among the children or, with `recursively`,
    /// anywhere below this node, searching each child's subtree in turn.
    open func childNode(withName name: String, recursively: Bool) -> SCNNode? {
        for child in childNodes {
            if child.name == name { return child }
            if recursively, let found = child.childNode(withName: name, recursively: true) { return found }
        }
        return nil
    }

    /// Every node below this one for which `predicate` returns true. Setting
    /// the flag it is passed stops the search.
    open func childNodes(passingTest predicate: (SCNNode, UnsafeMutablePointer<ObjCBool>) -> Bool) -> [SCNNode] {
        var found: [SCNNode] = []
        enumerateChildNodes { node, stop in
            if predicate(node, stop) { found.append(node) }
        }
        return found
    }

    /// Calls `block` with every node below this one, each parent before its
    /// children. Setting the flag it is passed stops the walk.
    open func enumerateChildNodes(_ block: (SCNNode, UnsafeMutablePointer<ObjCBool>) -> Void) {
        var stop = ObjCBool(false)
        for child in childNodes {
            child.walk(block, &stop)
            if stop.boolValue { return }
        }
    }

    /// Calls `block` with this node and then every node below it, each parent
    /// before its children. Setting the flag it is passed stops the walk.
    open func enumerateHierarchy(_ block: (SCNNode, UnsafeMutablePointer<ObjCBool>) -> Void) {
        var stop = ObjCBool(false)
        walk(block, &stop)
    }

    private func walk(_ block: (SCNNode, UnsafeMutablePointer<ObjCBool>) -> Void, _ stop: inout ObjCBool) {
        block(self, &stop)
        if stop.boolValue { return }
        for child in childNodes {
            child.walk(block, &stop)
            if stop.boolValue { return }
        }
    }

    // MARK: Copying

    /// A copy of this node and of every node below it. The copies share the
    /// originals' geometries, lights and cameras, and belong to no parent.
    open func clone() -> Self {
        guard let copy = copy(with: nil) as? Self else {
            unimplemented("SCNNode.clone() of a subclass whose copy(with:) does not return its own type")
        }
        return copy
    }

    /// Same as `clone()`. A subclass must override this to create its own type.
    open func copy(with zone: NSZone? = nil) -> Any {
        guard type(of: self) == SCNNode.self else {
            unimplemented("SCNNode.copy(with:) of a subclass; override it to create the subclass")
        }
        let copy = SCNNode()
        copyProperties(to: copy)
        return copy
    }

    /// Copies everything `clone()` copies into a new node.
    func copyProperties(to copy: SCNNode) {
        copy.name = name
        var values = _state.current
        values.parent = nil
        values.childNodes = []
        copy._change { $0 = values }
        copy.castsShadow = castsShadow
        copy.isPaused = isPaused
        copy.assignedEulerAngles = assignedEulerAngles
        copy.assignedRotation = assignedRotation
        for child in childNodes { copy.addChildNode(child.clone()) }
    }

    // MARK: Hit testing

    /// The geometry of this node and the nodes below it that the segment
    /// between two points, in this node's coordinates, passes through. The
    /// keys of `options` are the raw values of SCNHitTestOption; `rootNode`
    /// searches below another node instead, with the segment still in this
    /// node's coordinates, and `clipToZRange` has no camera to act on. Lines
    /// and points are hit within a thousandth of the segment's length. See
    /// SCNHitTesting.swift for the rest of what Apple leaves open.
    open func hitTestWithSegment(from pointA: SCNVector3, to pointB: SCNVector3,
                                 options: [String: Any]? = nil) -> [SCNHitTestResult] {
        let parsed = HitTestOptions(options)
        SCNTransaction.lock()
        defer { SCNTransaction.unlock() }
        let world = SceneProjection.double(_shownWorldTransform)
        let a = SceneProjection.transform(world, SIMD3<Double>(pointA))
        let b = SceneProjection.transform(world, SIMD3<Double>(pointB))
        let ray = SceneRay(origin: a, direction: b - a, tMin: 0, tMax: 1,
                           toleranceBase: simd_distance(a, b) / 1000, toleranceSlope: 0)
        return SceneHitTest.results(ray: ray, root: parsed.rootNode ?? self, options: parsed)
    }

    // MARK: Presentation

    /// The node as it is being displayed, with the values that running
    /// animations and transactions give its animatable properties.
    ///
    /// Nothing is animated in this layer, so the displayed values are the
    /// node's own and the node stands for itself, also while an open
    /// transaction keeps its changes from renderers.
    open var presentation: SCNNode { self }

    // MARK: Moving and turning in place

    /// Moves the node by `translation`, measured along its own axes.
    open func simdLocalTranslate(by translation: SIMD3<Float>) {
        let scale = Self.decompose(matrix).scale
        guard simd_distance(scale, SIMD3(repeating: 1)) < 1e-6 else {
            unimplemented("SCNNode.localTranslate(by:) for a scaled node")
        }
        simdPosition += simdOrientation.act(translation)
    }

    /// Moves the node by `translation`, measured along its own axes.
    open func localTranslate(by translation: SCNVector3) {
        simdLocalTranslate(by: SIMD3<Float>(translation))
    }

    /// Turns the node so that its front, the negative Z axis, points at a
    /// position in the scene's coordinates, keeping the scene's Y axis up.
    open func simdLook(at worldTarget: SIMD3<Float>) {
        simdLook(at: worldTarget, up: SIMD3(0, 1, 0), localFront: SCNNode.simdLocalFront)
    }

    /// Turns the node so that `localFront`, a direction in its own
    /// coordinates, points at a position in the scene's coordinates, with
    /// `worldUp` as the upward direction. A target at the node's own position
    /// leaves the node as it is.
    open func simdLook(at worldTarget: SIMD3<Float>, up worldUp: SIMD3<Float>, localFront: SIMD3<Float>) {
        let toTarget = worldTarget - simdWorldPosition
        guard simd_length(toTarget) > Float.ulpOfOne, simd_length(localFront) > Float.ulpOfOne else { return }
        let forward = simd_normalize(toTarget)
        var right = simd_cross(forward, worldUp)
        if simd_length(right) <= 1e-6 {
            // Looking straight along the upward direction leaves the roll
            // open; take it from whichever axis is further from the view.
            right = simd_cross(forward, abs(forward.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 0, 1))
        }
        right = simd_normalize(right)
        let up = simd_cross(right, forward)
        // The frame whose negative Z axis is the view direction, after a turn
        // that brings `localFront` onto negative Z.
        let frame = simd_quatf(simd_float3x3(columns: (right, up, -forward)))
        let front = simd_normalize(localFront)
        let toNegativeZ = simd_dot(front, SCNNode.simdLocalFront) < -0.999_999
            ? simd_quatf(angle: .pi, axis: SIMD3(0, 1, 0))
            : simd_quatf(from: front, to: SCNNode.simdLocalFront)
        simdWorldOrientation = simd_normalize(frame * toNegativeZ)
    }

    open func look(at worldTarget: SCNVector3) {
        simdLook(at: SIMD3<Float>(worldTarget))
    }

    open func look(at worldTarget: SCNVector3, up worldUp: SCNVector3, localFront: SCNVector3) {
        simdLook(at: SIMD3<Float>(worldTarget), up: SIMD3<Float>(worldUp), localFront: SIMD3<Float>(localFront))
    }

    // MARK: Converting between nodes' coordinates

    /// The transform from this node's coordinates to `node`'s, or to the
    /// scene's when `node` is nil.
    private func transform(to node: SCNNode?) -> simd_float4x4 {
        node.map { $0.simdWorldTransform.inverse * simdWorldTransform } ?? simdWorldTransform
    }

    /// A position in this node's coordinates, in `node`'s, or in the scene's
    /// when `node` is nil.
    open func simdConvertPosition(_ position: SIMD3<Float>, to node: SCNNode?) -> SIMD3<Float> {
        let converted = transform(to: node) * SIMD4(position, 1)
        return SIMD3(converted.x, converted.y, converted.z)
    }

    /// A position in `node`'s coordinates, or in the scene's when `node` is
    /// nil, in this node's.
    open func simdConvertPosition(_ position: SIMD3<Float>, from node: SCNNode?) -> SIMD3<Float> {
        let converted = transform(to: node).inverse * SIMD4(position, 1)
        return SIMD3(converted.x, converted.y, converted.z)
    }

    /// A direction and length in this node's coordinates, in `node`'s, or in
    /// the scene's when `node` is nil.
    open func simdConvertVector(_ vector: SIMD3<Float>, to node: SCNNode?) -> SIMD3<Float> {
        let converted = transform(to: node) * SIMD4(vector, 0)
        return SIMD3(converted.x, converted.y, converted.z)
    }

    /// A direction and length in `node`'s coordinates, or in the scene's when
    /// `node` is nil, in this node's.
    open func simdConvertVector(_ vector: SIMD3<Float>, from node: SCNNode?) -> SIMD3<Float> {
        let converted = transform(to: node).inverse * SIMD4(vector, 0)
        return SIMD3(converted.x, converted.y, converted.z)
    }

    open func convertPosition(_ position: SCNVector3, to node: SCNNode?) -> SCNVector3 {
        SCNVector3(simdConvertPosition(SIMD3<Float>(position), to: node))
    }

    open func convertPosition(_ position: SCNVector3, from node: SCNNode?) -> SCNVector3 {
        SCNVector3(simdConvertPosition(SIMD3<Float>(position), from: node))
    }

    open func convertVector(_ vector: SCNVector3, to node: SCNNode?) -> SCNVector3 {
        SCNVector3(simdConvertVector(SIMD3<Float>(vector), to: node))
    }

    open func convertVector(_ vector: SCNVector3, from node: SCNNode?) -> SCNVector3 {
        SCNVector3(simdConvertVector(SIMD3<Float>(vector), from: node))
    }

    // MARK: Bounding volume

    /// The smallest box, with sides along the node's axes, that holds the
    /// node's geometry and everything below the node. Without any geometry
    /// both corners are zero. Assigning a box replaces the measured one.
    open var boundingBox: (min: SCNVector3, max: SCNVector3) {
        get {
            if let assigned = _state.current.assignedBoundingBox { return assigned }
            guard let box = _measuredBounds() else { return (SCNVector3Zero, SCNVector3Zero) }
            return (SCNVector3(box.min), SCNVector3(box.max))
        }
        set { _change { $0.assignedBoundingBox = newValue } }
    }

    /// A sphere that holds the node's geometry and everything below the node,
    /// in the node's coordinates: the geometry's sphere and each child's,
    /// moved by the child's transform (and grown by its largest scale),
    /// joined into the smallest sphere that holds them all. With an assigned
    /// bounding box, the sphere through its corners. Without any geometry,
    /// a zero sphere.
    open var boundingSphere: (center: SCNVector3, radius: Float) {
        guard let sphere = measuredSphere() else { return (SCNVector3Zero, 0) }
        return (SCNVector3(sphere.center), sphere.radius)
    }

    private func measuredSphere() -> (center: SIMD3<Float>, radius: Float)? {
        if let assigned = _state.current.assignedBoundingBox {
            let box = (min: SIMD3<Float>(assigned.min), max: SIMD3<Float>(assigned.max))
            return ((box.min + box.max) / 2, simd_distance(box.min, box.max) / 2)
        }
        var result = geometry.flatMap { $0._measuredBounds() == nil ? nil : $0._measuredSphere() }
        for child in childNodes {
            guard let sphere = child.measuredSphere() else { continue }
            let m = child.simdTransform
            let moved = m * SIMD4(sphere.center, 1)
            let scale = max(simd_length(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z)),
                            simd_length(SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z)),
                            simd_length(SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z)))
            let placed = (center: SIMD3(moved.x, moved.y, moved.z), radius: sphere.radius * scale)
            result = result.map { Self.join($0, placed) } ?? placed
        }
        return result
    }

    /// The smallest sphere that holds two spheres.
    private static func join(_ a: (center: SIMD3<Float>, radius: Float),
                             _ b: (center: SIMD3<Float>, radius: Float)) -> (center: SIMD3<Float>, radius: Float) {
        let distance = simd_distance(a.center, b.center)
        if distance + b.radius <= a.radius { return a }
        if distance + a.radius <= b.radius { return b }
        let radius = (distance + a.radius + b.radius) / 2
        let center = a.center + (b.center - a.center) * ((radius - a.radius) / distance)
        return (center, radius)
    }

    /// The node's box in its own coordinates, or nil when there is no
    /// geometry at or below the node. `asShown`, the box renderers show.
    func _measuredBounds(asShown: Bool = false) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        if let box = _state[asShown: asShown].assignedBoundingBox { return (SIMD3<Float>(box.min), SIMD3<Float>(box.max)) }
        var result = _state[asShown: asShown].geometry?._measuredBounds(asShown: asShown)
        for child in _state[asShown: asShown].childNodes {
            guard let box = child._measuredBounds(asShown: asShown) else { continue }
            let transform = child._state[asShown: asShown].matrix
            // The child's box, turned by the child's transform, no longer has
            // sides along this node's axes; take the box around its corners.
            for corner in 0..<8 {
                let point = SIMD3(corner & 1 == 0 ? box.min.x : box.max.x, corner & 2 == 0 ? box.min.y : box.max.y,
                                  corner & 4 == 0 ? box.min.z : box.max.z)
                let moved = transform * SIMD4(point, 1)
                let position = SIMD3(moved.x, moved.y, moved.z)
                result = result.map { (simd_min($0.min, position), simd_max($0.max, position)) } ?? (position, position)
            }
        }
        return result
    }

    // MARK: Transform arithmetic

    private func setRotation(_ orientation: simd_quatf) {
        matrix = Self.compose(position: simdPosition, orientation: orientation, scale: Self.decompose(matrix).scale)
    }

    /// The rotation and scale in the upper-left 3×3 part of a transform, taken
    /// to be a rotation applied after a scale along the axes.
    private static func decompose(_ matrix: simd_float4x4) -> (orientation: simd_quatf, scale: SIMD3<Float>) {
        var x = SIMD3(matrix.columns.0.x, matrix.columns.0.y, matrix.columns.0.z)
        let y = SIMD3(matrix.columns.1.x, matrix.columns.1.y, matrix.columns.1.z)
        let z = SIMD3(matrix.columns.2.x, matrix.columns.2.y, matrix.columns.2.z)
        var scale = SIMD3(simd_length(x), simd_length(y), simd_length(z))
        // A mirrored transform has no pure rotation. Put the flip on X.
        if simd_dot(simd_cross(x, y), z) < 0 {
            scale.x = -scale.x
            x = -x
        }
        guard scale.x != 0, scale.y != 0, scale.z != 0 else {
            return (simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), scale)
        }
        let rotation = simd_float3x3(columns: (x / abs(scale.x), y / scale.y, z / scale.z))
        return (simd_normalize(simd_quatf(rotation)), scale)
    }

    private static func compose(position: SIMD3<Float>, orientation: simd_quatf, scale: SIMD3<Float>) -> simd_float4x4 {
        let rotation = simd_float3x3(orientation).columns
        return simd_float4x4(columns: (SIMD4(rotation.0 * scale.x, 0), SIMD4(rotation.1 * scale.y, 0),
                                       SIMD4(rotation.2 * scale.z, 0), SIMD4(position, 1)))
    }

    /// The quaternion of a rotation by `angles.z` about Z, then `angles.y`
    /// about Y, then `angles.x` about X.
    private static func orientation(eulerAngles angles: SIMD3<Float>) -> simd_quatf {
        simd_quatf(angle: angles.x, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: angles.y, axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: angles.z, axis: SIMD3(0, 0, 1))
    }

    /// The inverse of `orientation(eulerAngles:)` for a rotation matrix, with
    /// yaw in -π/2...π/2.
    private static func eulerAngles(of rotation: simd_float3x3) -> SIMD3<Float> {
        // With R = Rx(pitch)·Ry(yaw)·Rz(roll), the element in row 0 and column
        // 2 is sin(yaw); the others used here are products with cos(yaw).
        let sineYaw = max(-1, min(1, rotation.columns.2.x))
        let yaw = asin(sineYaw)
        if abs(sineYaw) > 0.999_999 {
            // Yaw is a quarter turn: pitch and roll turn about the same axis,
            // so report the whole of it as pitch.
            return SIMD3(atan2(rotation.columns.1.z, rotation.columns.1.y), yaw, 0)
        }
        return SIMD3(atan2(-rotation.columns.2.y, rotation.columns.2.z), yaw,
                     atan2(-rotation.columns.1.x, rotation.columns.0.x))
    }
}
