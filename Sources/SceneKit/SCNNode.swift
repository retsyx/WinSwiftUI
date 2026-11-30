// SCNNode: an element of the scene graph.

import ShimSupport

/// A position and transform in a scene, to which a geometry, a light or a
/// camera can be attached, and which can have child nodes.
///
/// A node keeps one local transform as a matrix of Float. `position`,
/// `orientation`, `rotation`, `eulerAngles` and `scale` are views of it:
/// setting one rebuilds the matrix from translation, rotation and scale.
open class SCNNode: NSObject, NSCopying {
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
    open var light: SCNLight?
    open var camera: SCNCamera?
    open var geometry: SCNGeometry?

    // MARK: Appearance

    /// Whether the node and its descendants are left out of rendering.
    open var isHidden: Bool = false

    /// The opacity of the node, multiplied down the tree.
    open var opacity: CGFloat = 1

    /// Where the node is drawn relative to others: lower values first.
    open var renderingOrder: Int = 0

    open var castsShadow: Bool = true

    /// Bits that cameras, lights and hit tests match against their own masks.
    open var categoryBitMask: Int = 1

    /// Whether actions and animations of the node and its descendants are paused.
    open var isPaused: Bool = false

    /// An object that draws the node in place of SceneKit. The node does not
    /// keep it alive.
    open weak var rendererDelegate: (any SCNNodeRendererDelegate)?

    // MARK: Local transform, simd

    /// The local transform. Everything below is derived from it.
    private var matrix = matrix_identity_float4x4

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
        set { matrix.columns.3 = SIMD4(newValue, matrix.columns.3.w) }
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
    open private(set) weak var parent: SCNNode?

    open private(set) var childNodes: [SCNNode] = []

    /// Adds a node after the other children, taking it out of any tree it was in.
    open func addChildNode(_ child: SCNNode) {
        child.removeFromParentNode()
        child.parent = self
        childNodes.append(child)
    }

    /// Adds a node at an index among the children.
    open func insertChildNode(_ child: SCNNode, at index: Int) {
        child.removeFromParentNode()
        child.parent = self
        childNodes.insert(child, at: index)
    }

    open func removeFromParentNode() {
        guard let parent else { return }
        parent.childNodes.removeAll { $0 === self }
        self.parent = nil
    }

    /// Puts `newChild` where `oldChild` is among the children.
    open func replaceChildNode(_ oldChild: SCNNode, with newChild: SCNNode) {
        guard oldChild !== newChild, oldChild.parent === self else { return }
        newChild.removeFromParentNode()
        guard let index = childNodes.firstIndex(where: { $0 === oldChild }) else { return }
        oldChild.parent = nil
        newChild.parent = self
        childNodes[index] = newChild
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
        copy.light = light
        copy.camera = camera
        copy.geometry = geometry
        copy.isHidden = isHidden
        copy.opacity = opacity
        copy.renderingOrder = renderingOrder
        copy.castsShadow = castsShadow
        copy.categoryBitMask = categoryBitMask
        copy.isPaused = isPaused
        copy.rendererDelegate = rendererDelegate
        copy.matrix = matrix
        copy.assignedEulerAngles = assignedEulerAngles
        copy.assignedRotation = assignedRotation
        for child in childNodes { copy.addChildNode(child.clone()) }
    }

    // MARK: Hit testing

    /// The geometry below this node that the segment between two points, in
    /// this node's coordinates, passes through. The keys of `options` are the
    /// raw values of SCNHitTestOption.
    open func hitTestWithSegment(from pointA: SCNVector3, to pointB: SCNVector3,
                                 options: [String: Any]? = nil) -> [SCNHitTestResult] {
        unimplemented()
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
