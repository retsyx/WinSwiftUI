// Geometry: vertex data, the primitives that connect it, and the materials
// that colour it.

import ShimSupport

/// How the vertices of a geometry element are connected.
public enum SCNGeometryPrimitiveType: Int, Sendable {
    case triangles = 0
    case triangleStrip = 1
    case line = 2
    case point = 3
    case polygon = 4
}

/// One attribute of a geometry's vertices, such as positions or normals, and
/// where each vertex's value lies in a block of data.
open class SCNGeometrySource: NSObject {
    /// What an attribute's values mean.
    public struct Semantic: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(_ rawValue: String) { self.rawValue = rawValue }
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let vertex = Semantic("kGeometrySourceSemanticVertex")
        public static let normal = Semantic("kGeometrySourceSemanticNormal")
        public static let color = Semantic("kGeometrySourceSemanticColor")
        public static let texcoord = Semantic("kGeometrySourceSemanticTexcoord")
        public static let tangent = Semantic("kGeometrySourceSemanticTangent")
        public static let vertexCrease = Semantic("kGeometrySourceSemanticVertexCrease")
        public static let edgeCrease = Semantic("kGeometrySourceSemanticEdgeCrease")
        public static let boneWeights = Semantic("kGeometrySourceSemanticBoneWeights")
        public static let boneIndices = Semantic("kGeometrySourceSemanticBoneIndices")
    }

    open private(set) var data = Data()
    open private(set) var semantic = Semantic.vertex
    /// The number of vertices described.
    open private(set) var vectorCount: Int = 0
    /// Whether components are floating-point numbers; otherwise integers.
    open private(set) var usesFloatComponents: Bool = true
    open private(set) var componentsPerVector: Int = 0
    open private(set) var bytesPerComponent: Int = 0
    /// The offset in bytes from the start of the data to the first vector.
    open private(set) var dataOffset: Int = 0
    /// The number of bytes from one vector to the next.
    open private(set) var dataStride: Int = 0

    /// The vectors decoded for queries. Geometries that share a source (LAD's
    /// solids share one vertex source) share this too.
    let _decoded = DecodedSourceCache()

    /// The source's vertex buffer, made by the renderer on first use and
    /// shared by every geometry that has the source.
    let _renderBuffer = DeviceBufferCache<SourceBuffer>()

    public override init() {
        super.init()
    }

    /// A source over data laid out as the other arguments say.
    public convenience init(data: Data, semantic: Semantic, vectorCount: Int, usesFloatComponents floatComponents: Bool,
                            componentsPerVector: Int, bytesPerComponent: Int, dataOffset offset: Int,
                            dataStride stride: Int) {
        self.init()
        self.data = data
        self.semantic = semantic
        self.vectorCount = vectorCount
        usesFloatComponents = floatComponents
        self.componentsPerVector = componentsPerVector
        self.bytesPerComponent = bytesPerComponent
        dataOffset = offset
        dataStride = stride
    }

    /// A source of vertex positions. The vectors are stored as three Floats each.
    public convenience init(vertices: [SCNVector3]) {
        self.init(packing: vertices, semantic: .vertex)
    }

    /// A source of vertex normals. The vectors are stored as three Floats each.
    public convenience init(normals: [SCNVector3]) {
        self.init(packing: normals, semantic: .normal)
    }

    /// A source of texture coordinates. The points are stored as two Floats each.
    public convenience init(textureCoordinates: [CGPoint]) {
        var floats = [Float]()
        floats.reserveCapacity(textureCoordinates.count * 2)
        for point in textureCoordinates { floats += [Float(point.x), Float(point.y)] }
        self.init(data: floats.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .texcoord,
                  vectorCount: textureCoordinates.count, usesFloatComponents: true, componentsPerVector: 2,
                  bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0, dataStride: 2 * MemoryLayout<Float>.size)
    }

    private convenience init(packing vectors: [SCNVector3], semantic: Semantic) {
        var floats = [Float]()
        floats.reserveCapacity(vectors.count * 3)
        for vector in vectors { floats += [Float(vector.x), Float(vector.y), Float(vector.z)] }
        self.init(data: floats.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: semantic,
                  vectorCount: vectors.count, usesFloatComponents: true, componentsPerVector: 3,
                  bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0, dataStride: 3 * MemoryLayout<Float>.size)
    }
}

/// The indices that connect a geometry's vertices into primitives. Each
/// element of a geometry is drawn with its own material.
open class SCNGeometryElement: NSObject {
    /// The indices, each `bytesPerIndex` bytes.
    open private(set) var data = Data()
    open private(set) var primitiveType = SCNGeometryPrimitiveType.triangles
    open private(set) var primitiveCount: Int = 0
    open private(set) var bytesPerIndex: Int = 0

    /// The element's index buffer, made by the renderer on first use and
    /// shared by every geometry that has the element.
    let _renderBuffer = DeviceBufferCache<ElementBuffer>()

    public override init() {
        super.init()
    }

    /// An element over index data. With nil data the vertices are used in order.
    public convenience init(data: Data?, primitiveType: SCNGeometryPrimitiveType, primitiveCount: Int,
                            bytesPerIndex: Int) {
        self.init()
        self.data = data ?? Data()
        self.primitiveType = primitiveType
        self.primitiveCount = primitiveCount
        self.bytesPerIndex = bytesPerIndex
    }

    /// An element over an array of indices. The number of primitives follows
    /// from the count of indices, so polygons, whose sizes vary, cannot be
    /// made this way.
    public convenience init<IndexType: FixedWidthInteger>(indices: [IndexType], primitiveType: SCNGeometryPrimitiveType) {
        let primitiveCount: Int
        switch primitiveType {
        case .triangles: primitiveCount = indices.count / 3
        case .triangleStrip: primitiveCount = max(0, indices.count - 2)
        case .line: primitiveCount = indices.count / 2
        case .point: primitiveCount = indices.count
        case .polygon: preconditionFailure("Expected constant number of indices per primitive")
        }
        self.init(data: indices.withUnsafeBufferPointer { Data(buffer: $0) }, primitiveType: primitiveType,
                  primitiveCount: primitiveCount, bytesPerIndex: MemoryLayout<IndexType>.size)
    }
}

/// A three-dimensional shape: vertex sources, the elements that connect the
/// vertices, and one material for each element.
open class SCNGeometry: NSObject, NSCopying, SCNShadable, SCNBoundingVolume, SceneObject {
    /// The sources and elements of a geometry made from them never change, so
    /// they are not among the values.
    struct Values {
        var materials: [SCNMaterial] = [SCNMaterial()]
        var shaderModifiers: [SCNShaderModifierEntryPoint: String]?
        /// What `setValue(_:forKey:)` has set, which the renderer reads for
        /// the modifiers' arguments.
        var customValues: [String: Any] = [:]
        /// A box set through `boundingBox`, which replaces the measured one.
        var assignedBoundingBox: (min: SCNVector3, max: SCNVector3)?
        /// Of a plane, a box or a sphere.
        var measurements = ShapeMeasurements()
    }

    final var _state = SceneValues(Values())

    public override init() {
        super.init()
    }

    /// A geometry made of vertex sources and the elements that connect them.
    public convenience init(sources: [SCNGeometrySource], elements: [SCNGeometryElement]?) {
        self.init()
        self.sources = sources
        self.elements = elements ?? []
    }

    open var name: String?

    // MARK: Geometry data

    open private(set) var sources: [SCNGeometrySource] = []
    open private(set) var elements: [SCNGeometryElement] = []

    /// The sources and elements with the given values. A subclass whose
    /// shape depends on them overrides this.
    func _data(_ values: Values) -> (sources: [SCNGeometrySource], elements: [SCNGeometryElement]) { (sources, elements) }

    /// The sources that carry one attribute.
    open func sources(for semantic: SCNGeometrySource.Semantic) -> [SCNGeometrySource] {
        sources.filter { $0.semantic == semantic }
    }

    open var elementCount: Int { elements.count }

    open func element(at elementIndex: Int) -> SCNGeometryElement {
        elements[elementIndex]
    }

    // MARK: Materials

    /// The materials, matched to the elements by index. A geometry with fewer
    /// materials than elements reuses them in turn. A new geometry has one
    /// default material.
    open var materials: [SCNMaterial] {
        get { _state.current.materials }
        set { _change { $0.materials = newValue } }
    }

    /// The first material, or nil when there is none. Assigning a material
    /// replaces the first one; assigning nil removes it.
    open var firstMaterial: SCNMaterial? {
        get { materials.first }
        set {
            if let newValue {
                if materials.isEmpty { materials = [newValue] } else { materials[0] = newValue }
            } else if !materials.isEmpty {
                materials.removeFirst()
            }
        }
    }

    open func insertMaterial(_ material: SCNMaterial, at index: Int) {
        materials.insert(material, at: index)
    }

    open func removeMaterial(at index: Int) {
        materials.remove(at: index)
    }

    open func replaceMaterial(at index: Int, with material: SCNMaterial) {
        materials[index] = material
    }

    /// The first material with a name.
    open func material(named name: String) -> SCNMaterial? {
        materials.first { $0.name == name }
    }

    // MARK: Shader modifiers and their arguments

    open var shaderModifiers: [SCNShaderModifierEntryPoint: String]? {
        get { _state.current.shaderModifiers }
        set { _change { $0.shaderModifiers = newValue } }
    }

    /// Sets the value of a custom shader argument, such as one a shader
    /// modifier declares. This stands in for key-value coding, which SceneKit
    /// uses for these values and which has no general form here.
    open func setValue(_ value: Any?, forKey key: String) {
        _change { $0.customValues[key] = value }
    }

    /// The value last set for a custom shader argument.
    open func value(forKey key: String) -> Any? {
        _state.current.customValues[key]
    }

    // MARK: Bounding volume

    /// The smallest box, with sides along the axes, that holds the geometry's
    /// vertices. Without vertices both corners are zero. Assigning a box
    /// replaces the measured one.
    open var boundingBox: (min: SCNVector3, max: SCNVector3) {
        get {
            guard let box = _measuredBounds() else { return (SCNVector3Zero, SCNVector3Zero) }
            return (SCNVector3(box.min), SCNVector3(box.max))
        }
        set { _change { $0.assignedBoundingBox = newValue } }
    }

    /// A sphere that holds the geometry's vertices: centred on the middle of
    /// the bounding box, with the radius that reaches the farthest vertex.
    /// That is not always the smallest such sphere, which Apple does not
    /// promise either. With an assigned bounding box, the sphere through the
    /// box's corners. Without vertices, a zero sphere.
    open var boundingSphere: (center: SCNVector3, radius: Float) {
        let sphere = _measuredSphere()
        return (SCNVector3(sphere.center), sphere.radius)
    }

    /// Values derived from the sources and elements for queries.
    let _queryCache = GeometryQueryCache()

    /// The box around the geometry, or nil when it has no vertices. A node
    /// uses this to measure itself. `asShown`, the box renderers show.
    func _measuredBounds(asShown: Bool = false) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        if let box = _state[asShown: asShown].assignedBoundingBox { return (SIMD3<Float>(box.min), SIMD3<Float>(box.max)) }
        return _vertexBounds(_state[asShown: asShown])
    }

    /// The sphere `boundingSphere` reports.
    func _measuredSphere() -> (center: SIMD3<Float>, radius: Float) {
        if let assigned = _state.current.assignedBoundingBox {
            let box = (min: SIMD3<Float>(assigned.min), max: SIMD3<Float>(assigned.max))
            return ((box.min + box.max) / 2, simd_distance(box.min, box.max) / 2)
        }
        return _vertexSphere()
    }

    /// The sphere around the vertices. A subclass that knows its shape
    /// overrides this.
    func _vertexSphere() -> (center: SIMD3<Float>, radius: Float) {
        let vertexSources = sources(for: .vertex)
        return _queryCache.sphere(of: vertexSources) {
            guard let box = _vertexBounds(_state.current) else { return (.zero, 0) }
            let center = (box.min + box.max) / 2
            var radius: Float = 0
            for source in vertexSources {
                let floats = source._floats(components: 3)
                var index = 0
                while index + 2 < floats.count {
                    let dx = floats[index] - center.x, dy = floats[index + 1] - center.y, dz = floats[index + 2] - center.z
                    radius = max(radius, (dx * dx + dy * dy + dz * dz).squareRoot())
                    index += 3
                }
            }
            return (center, radius)
        }
    }

    /// The box around the vertices, measured once for each set of vertex
    /// sources. A subclass that knows its shape without building vertices
    /// overrides this.
    func _vertexBounds(_ values: Values) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        let vertexSources = sources(for: .vertex)
        return _queryCache.bounds(of: vertexSources) { Self._bounds(of: vertexSources) }
    }

    private static func _bounds(of vertexSources: [SCNGeometrySource]) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        var result: (min: SIMD3<Float>, max: SIMD3<Float>)?
        for source in vertexSources {
            guard source.usesFloatComponents, source.componentsPerVector >= 2,
                  source.bytesPerComponent == 4 || source.bytesPerComponent == 8 else {
                unimplemented("SCNGeometry.boundingBox for vertices that are not Float or Double")
            }
            // Scalar arithmetic: this runs over every vertex of a large mesh.
            let floats = source._floats(components: 3)
            guard floats.count >= 3 else { continue }
            var low = (floats[0], floats[1], floats[2]), high = low
            var index = 3
            while index + 2 < floats.count {
                let x = floats[index], y = floats[index + 1], z = floats[index + 2]
                low = (min(low.0, x), min(low.1, y), min(low.2, z))
                high = (max(high.0, x), max(high.1, y), max(high.2, z))
                index += 3
            }
            let box = (min: SIMD3(low.0, low.1, low.2), max: SIMD3(high.0, high.1, high.2))
            result = result.map { (simd_min($0.min, box.min), simd_max($0.max, box.max)) } ?? box
        }
        return result
    }

    // MARK: Copying

    /// A geometry that shares this one's sources and elements and has its own
    /// list of the same materials. Values set with `setValue(_:forKey:)` are
    /// not carried over. A subclass must override this to create its own type.
    open func copy(with zone: NSZone? = nil) -> Any {
        guard type(of: self) == SCNGeometry.self else {
            unimplemented("SCNGeometry.copy(with:) of a subclass; override it to create the subclass")
        }
        let copy = SCNGeometry(sources: sources, elements: elements)
        _copyAttributes(to: copy)
        return copy
    }

    /// Copies what every geometry carries besides its shape.
    func _copyAttributes(to copy: SCNGeometry) {
        copy.name = name
        let values = _state.current
        copy._change {
            $0.materials = values.materials
            $0.shaderModifiers = values.shaderModifiers
            $0.assignedBoundingBox = values.assignedBoundingBox
        }
    }
}
