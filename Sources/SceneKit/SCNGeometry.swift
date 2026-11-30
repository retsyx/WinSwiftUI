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
open class SCNGeometry: NSObject, NSCopying, SCNShadable, SCNBoundingVolume {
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
    open var materials: [SCNMaterial] = [SCNMaterial()]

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

    open var shaderModifiers: [SCNShaderModifierEntryPoint: String]?

    private var customValues: [String: Any] = [:]

    /// Sets the value of a custom shader argument, such as one a shader
    /// modifier declares. This stands in for key-value coding, which SceneKit
    /// uses for these values and which has no general form here.
    open func setValue(_ value: Any?, forKey key: String) {
        customValues[key] = value
    }

    /// The value last set for a custom shader argument.
    open func value(forKey key: String) -> Any? {
        customValues[key]
    }

    // MARK: Bounding volume

    /// A box set through `boundingBox`, which replaces the measured one.
    private var assignedBoundingBox: (min: SCNVector3, max: SCNVector3)?

    /// The smallest box, with sides along the axes, that holds the geometry's
    /// vertices. Without vertices both corners are zero. Assigning a box
    /// replaces the measured one.
    open var boundingBox: (min: SCNVector3, max: SCNVector3) {
        get {
            guard let box = _measuredBounds() else { return (SCNVector3Zero, SCNVector3Zero) }
            return (SCNVector3(box.min), SCNVector3(box.max))
        }
        set { assignedBoundingBox = newValue }
    }

    /// The smallest sphere that SceneKit finds to hold the geometry's vertices.
    open var boundingSphere: (center: SCNVector3, radius: Float) { unimplemented() }

    /// The box around the geometry, or nil when it has no vertices. A node
    /// uses this to measure itself.
    func _measuredBounds() -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        if let assignedBoundingBox {
            return (SIMD3<Float>(assignedBoundingBox.min), SIMD3<Float>(assignedBoundingBox.max))
        }
        return _vertexBounds()
    }

    /// The box around the vertices. A subclass that knows its shape without
    /// building vertices overrides this.
    func _vertexBounds() -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        var result: (min: SIMD3<Float>, max: SIMD3<Float>)?
        for source in sources(for: .vertex) {
            guard source.usesFloatComponents, source.componentsPerVector >= 2,
                  source.bytesPerComponent == 4 || source.bytesPerComponent == 8 else {
                unimplemented("SCNGeometry.boundingBox for vertices that are not Float or Double")
            }
            let components = min(source.componentsPerVector, 3)
            source.data.withUnsafeBytes { bytes in
                for index in 0..<source.vectorCount {
                    let start = source.dataOffset + index * source.dataStride
                    guard start + components * source.bytesPerComponent <= bytes.count else { break }
                    var position = SIMD3<Float>()
                    for component in 0..<components {
                        let offset = start + component * source.bytesPerComponent
                        position[component] = source.bytesPerComponent == 4
                            ? bytes.loadUnaligned(fromByteOffset: offset, as: Float.self)
                            : Float(bytes.loadUnaligned(fromByteOffset: offset, as: Double.self))
                    }
                    result = result.map { (simd_min($0.min, position), simd_max($0.max, position)) } ?? (position, position)
                }
            }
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
        copy.materials = materials
        copy.shaderModifiers = shaderModifiers
        copy.assignedBoundingBox = assignedBoundingBox
    }
}
