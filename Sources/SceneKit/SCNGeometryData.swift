// Reading a geometry's sources and elements into plain arrays, and keeping
// what queries derive from them (bounds, the mesh hit testing reads, its
// acceleration structure) until the sources or elements change.
//
// A geometry's sources and elements cannot be changed once it is made, and a
// source's or element's data cannot either; a built-in shape replaces its
// sources and elements when its measurements change. So a derived value is
// kept together with the sources and elements it came from, and is good for
// as long as the geometry still returns the same objects.

import ShimSupport

/// Values derived from a geometry for queries. Shared by the threads that
/// query a scene; each value is computed outside the lock and stored under it,
/// so two threads may both compute one, and one result is kept.
final class GeometryQueryCache: @unchecked Sendable {
    private let lock = NSLock()
    private var bounds: (key: [SCNGeometrySource], value: (min: SIMD3<Float>, max: SIMD3<Float>)?)?
    private var sphere: (key: [SCNGeometrySource], value: (center: SIMD3<Float>, radius: Float))?
    private var mesh: (sources: [SCNGeometrySource], elements: [SCNGeometryElement], value: GeometryMesh)?
    private var shape: (key: AnyHashable, sources: [SCNGeometrySource], elements: [SCNGeometryElement])?

    private static func same<T: AnyObject>(_ a: [T], _ b: [T]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0 === $1 }
    }

    func bounds(of sources: [SCNGeometrySource],
                _ compute: () -> (min: SIMD3<Float>, max: SIMD3<Float>)?) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        if let cached = lock.withLock({ bounds }), Self.same(cached.key, sources) { return cached.value }
        let value = compute()
        lock.withLock { bounds = (sources, value) }
        return value
    }

    func sphere(of sources: [SCNGeometrySource],
                _ compute: () -> (center: SIMD3<Float>, radius: Float)) -> (center: SIMD3<Float>, radius: Float) {
        if let cached = lock.withLock({ sphere }), Self.same(cached.key, sources) { return cached.value }
        let value = compute()
        lock.withLock { sphere = (sources, value) }
        return value
    }

    func mesh(sources: [SCNGeometrySource], elements: [SCNGeometryElement]) -> GeometryMesh {
        if let cached = lock.withLock({ mesh }), Self.same(cached.sources, sources), Self.same(cached.elements, elements) {
            return cached.value
        }
        let value = GeometryMesh(sources: sources, elements: elements)
        lock.withLock { mesh = (sources, elements, value) }
        return value
    }

    /// The sources and elements a built-in shape built for its current
    /// measurements, which `key` holds.
    func shape(key: AnyHashable,
               _ build: () -> (sources: [SCNGeometrySource], elements: [SCNGeometryElement]))
        -> (sources: [SCNGeometrySource], elements: [SCNGeometryElement]) {
        if let cached = lock.withLock({ shape }), cached.key == key { return (cached.sources, cached.elements) }
        let built = build()
        lock.withLock { shape = (key, built.sources, built.elements) }
        return built
    }
}

// MARK: Reading sources and elements

/// A source's vectors decoded to Floats, by the number of components asked
/// for. A source's data cannot change, so they are decoded once.
final class DecodedSourceCache: @unchecked Sendable {
    private let lock = NSLock()
    private var floats: [Int: [Float]] = [:]

    func floats(components: Int, _ decode: () -> [Float]) -> [Float] {
        if let cached = lock.withLock({ floats[components] }) { return cached }
        let value = decode()
        lock.withLock { floats[components] = value }
        return value
    }
}

extension SCNGeometrySource {
    /// The vectors, `components` Floats each, with components the source does
    /// not have read as zero. Decoded once and shared.
    func _floats(components: Int) -> [Float] {
        _decoded.floats(components: components) { _decode(components: components) }
    }

    private func _decode(components: Int) -> [Float] {
        guard usesFloatComponents, bytesPerComponent == 4 || bytesPerComponent == 8 else {
            unimplemented("SCNGeometrySource data that is not Float or Double, for queries")
        }
        let available = min(componentsPerVector, components)
        var result = [Float](repeating: 0, count: vectorCount * components)
        let width = bytesPerComponent, offset = dataOffset, stride = dataStride
        data.withUnsafeBytes { bytes in
            result.withUnsafeMutableBufferPointer { out in
                for index in 0..<vectorCount {
                    let start = offset + index * stride
                    guard start >= 0, start + available * width <= bytes.count else { break }
                    for component in 0..<available {
                        let at = start + component * width
                        out[index * components + component] = width == 4
                            ? bytes.loadUnaligned(fromByteOffset: at, as: Float.self)
                            : Float(bytes.loadUnaligned(fromByteOffset: at, as: Double.self))
                    }
                }
            }
        }
        return result
    }
}

extension SCNGeometryElement {
    /// How many indices the element's primitives use, not counting the
    /// leading vertex counts of polygons.
    var _indexCount: Int {
        switch primitiveType {
        case .triangles: return primitiveCount * 3
        case .triangleStrip: return primitiveCount > 0 ? primitiveCount + 2 : 0
        case .line: return primitiveCount * 2
        case .point: return primitiveCount
        case .polygon: return _indices(0..<primitiveCount).reduce(0) { $0 + Int($1) }
        }
    }

    /// The indices at the given positions of the data. An element without
    /// data uses the vertices in order, so its index at position i is i.
    /// Positions beyond the data are left out.
    func _indices(_ positions: Range<Int>) -> [UInt32] {
        if data.isEmpty { return positions.map { UInt32(truncatingIfNeeded: $0) } }
        let width = bytesPerIndex
        guard width == 1 || width == 2 || width == 4 || width == 8 else {
            unimplemented("SCNGeometryElement with indices that are not 1, 2, 4 or 8 bytes wide")
        }
        let end = min(positions.upperBound, data.count / width)
        guard positions.lowerBound < end else { return [] }
        var result = [UInt32](repeating: 0, count: end - positions.lowerBound)
        data.withUnsafeBytes { bytes in
            result.withUnsafeMutableBufferPointer { out in
                for position in positions.lowerBound..<end {
                    let at = position * width
                    let value: UInt32
                    switch width {
                    case 1: value = UInt32(bytes.load(fromByteOffset: at, as: UInt8.self))
                    case 2: value = UInt32(bytes.loadUnaligned(fromByteOffset: at, as: UInt16.self))
                    case 4: value = bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self)
                    default: value = UInt32(clamping: bytes.loadUnaligned(fromByteOffset: at, as: UInt64.self))
                    }
                    out[position - positions.lowerBound] = value
                }
            }
        }
        return result
    }
}

// MARK: The mesh queries read

/// A geometry's vertex data and primitives as plain arrays: positions,
/// normals and texture coordinates by vertex, and every element's triangles,
/// lines and points as vertex indices.
///
/// Triangle strips are taken apart into triangles whose winding alternates
/// back, so that every triangle keeps the strip's facing. A polygon is cut
/// into a fan from its first vertex, which is right for the convex polygons
/// SceneKit describes and an approximation for others; its triangles all
/// carry the polygon's index.
final class GeometryMesh: @unchecked Sendable {
    /// x, y, z for each vertex.
    let positions: [Float]
    /// x, y, z for each vertex, from the first normal source; nil without one.
    let normals: [Float]?
    /// u, v for each vertex, one array for each texture coordinate source
    /// (mapping channel), in order.
    let textureCoordinates: [[Float]]
    let vertexCount: Int

    /// Three vertex indices for each triangle of every element.
    let triangleVertices: [UInt32]
    /// The element and the primitive of the element each triangle comes from.
    let triangleElements: [Int32]
    let triangleFaces: [Int32]

    /// The lines and points of the elements that have them.
    struct Primitives {
        let element: Int
        /// Two indices for each line, or one for each point.
        let vertices: [UInt32]
    }
    let lines: [Primitives]
    let points: [Primitives]

    /// The bounding-volume hierarchy over the triangles, built on first use.
    private let accelerationLock = NSLock()
    private var builtAcceleration: TriangleHierarchy?

    init(sources: [SCNGeometrySource], elements: [SCNGeometryElement]) {
        let vertexSource = sources.first { $0.semantic == .vertex }
        positions = vertexSource?._floats(components: 3) ?? []
        vertexCount = positions.count / 3
        normals = sources.first { $0.semantic == .normal }?._floats(components: 3)
        textureCoordinates = sources.filter { $0.semantic == .texcoord }.map { $0._floats(components: 2) }

        var triangles: [UInt32] = [], triangleElements: [Int32] = [], triangleFaces: [Int32] = []
        var lines: [Primitives] = [], points: [Primitives] = []
        let count = UInt32(clamping: vertexCount)
        for (elementIndex, element) in elements.enumerated() {
            switch element.primitiveType {
            case .triangles:
                let indices = element._indices(0..<element.primitiveCount * 3)
                triangles.reserveCapacity(triangles.count + indices.count)
                var face = 0
                while face * 3 + 2 < indices.count {
                    let a = indices[face * 3], b = indices[face * 3 + 1], c = indices[face * 3 + 2]
                    if a < count, b < count, c < count {
                        triangles += [a, b, c]
                        triangleElements.append(Int32(elementIndex))
                        triangleFaces.append(Int32(face))
                    }
                    face += 1
                }
            case .triangleStrip:
                let indices = element._indices(0..<element._indexCount)
                var face = 0
                while face + 2 < indices.count {
                    let even = face % 2 == 0
                    let a = indices[even ? face : face + 1], b = indices[even ? face + 1 : face], c = indices[face + 2]
                    if a < count, b < count, c < count, a != b, b != c, a != c {
                        triangles += [a, b, c]
                        triangleElements.append(Int32(elementIndex))
                        triangleFaces.append(Int32(face))
                    }
                    face += 1
                }
            case .polygon:
                let sizes = element._indices(0..<element.primitiveCount)
                let total = sizes.reduce(0) { $0 + Int($1) }
                let indices = element._indices(element.primitiveCount..<element.primitiveCount + total)
                var start = 0
                for (polygon, size) in sizes.enumerated() {
                    let size = Int(size)
                    defer { start += size }
                    guard size >= 3, start + size <= indices.count else { continue }
                    for corner in 1..<(size - 1) {
                        let a = indices[start], b = indices[start + corner], c = indices[start + corner + 1]
                        guard a < count, b < count, c < count else { continue }
                        triangles += [a, b, c]
                        triangleElements.append(Int32(elementIndex))
                        triangleFaces.append(Int32(polygon))
                    }
                }
            case .line:
                let indices = element._indices(0..<element.primitiveCount * 2)
                lines.append(Primitives(element: elementIndex, vertices: indices))
            case .point:
                let indices = element._indices(0..<element.primitiveCount)
                points.append(Primitives(element: elementIndex, vertices: indices))
            }
        }
        triangleVertices = triangles
        self.triangleElements = triangleElements
        self.triangleFaces = triangleFaces
        self.lines = lines
        self.points = points
    }

    var triangleCount: Int { triangleFaces.count }

    func position(_ index: UInt32) -> SIMD3<Double> {
        let i = Int(index) * 3
        return SIMD3(Double(positions[i]), Double(positions[i + 1]), Double(positions[i + 2]))
    }

    func normal(_ index: UInt32) -> SIMD3<Double>? {
        guard let normals, Int(index) * 3 + 2 < normals.count else { return nil }
        let i = Int(index) * 3
        return SIMD3(Double(normals[i]), Double(normals[i + 1]), Double(normals[i + 2]))
    }

    /// The texture coordinates of a vertex in a mapping channel, or nil when
    /// the channel does not exist.
    func textureCoordinate(_ index: UInt32, channel: Int) -> SIMD2<Double>? {
        guard textureCoordinates.indices.contains(channel) else { return nil }
        let coordinates = textureCoordinates[channel], i = Int(index) * 2
        guard i + 1 < coordinates.count else { return nil }
        return SIMD2(Double(coordinates[i]), Double(coordinates[i + 1]))
    }

    /// The hierarchy over the triangles, built the first time it is asked for.
    var acceleration: TriangleHierarchy {
        if let built = accelerationLock.withLock({ builtAcceleration }) { return built }
        let hierarchy = TriangleHierarchy(mesh: self)
        accelerationLock.withLock { if builtAcceleration == nil { builtAcceleration = hierarchy } }
        return accelerationLock.withLock { builtAcceleration! }
    }

    /// Whether the hierarchy has been built.
    var hasAcceleration: Bool { accelerationLock.withLock { builtAcceleration != nil } }
}

// MARK: SCNGeometry's access to its cache

extension SCNGeometry {
    /// The mesh of the geometry's sources and elements with the given values.
    func _mesh(_ values: Values) -> GeometryMesh {
        let data = _data(values)
        return _queryCache.mesh(sources: data.sources, elements: data.elements)
    }
}
