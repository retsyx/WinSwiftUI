// SCNBoundingVolume, and the built-in shapes that are described by a few
// measurements instead of by vertex data: SCNPlane, SCNBox and SCNSphere.
//
// A shape keeps its measurements and knows its bounding box from them. Its
// sources (positions, normals, texture coordinates) and elements are built
// from the measurements the first time they are asked for, and again only
// when a measurement has changed. Every shape winds its triangles
// counter-clockwise seen from outside, its normals point outwards, and its
// texture coordinates have (0, 0) at the top left of each face as seen from
// outside, so an image appears upright and unmirrored on it. Indices are 16
// bits wide when the vertices allow, else 32.

import ShimSupport

/// Something that occupies a measurable part of space: a node or a geometry.
public protocol SCNBoundingVolume: NSObjectProtocol {
    /// The corners of the smallest box, with sides along the axes, that holds
    /// the object. Assigning a box replaces the measured one.
    var boundingBox: (min: SCNVector3, max: SCNVector3) { get set }

    /// The centre and radius of a sphere that holds the object.
    var boundingSphere: (center: SCNVector3, radius: Float) { get }
}

/// The measurements of every built-in shape; each uses its own.
struct ShapeMeasurements {
    var width: CGFloat = 1
    var height: CGFloat = 1
    var length: CGFloat = 1
    var cornerRadius: CGFloat = 0
    var chamferRadius: CGFloat = 0
    var radius: CGFloat = 0.5
    var widthSegmentCount = 1
    var heightSegmentCount = 1
    var lengthSegmentCount = 1
    var cornerSegmentCount = 10
    var chamferSegmentCount = 5
    var segmentCount = 48
    var isGeodesic = false
}

/// A rectangle in the plane of the X and Y axes, centred on the origin and
/// facing the positive Z axis. It has one side.
open class SCNPlane: SCNGeometry {
    /// A plane of the given extent along X and Y.
    public convenience init(width: CGFloat, height: CGFloat) {
        self.init()
        self.width = width
        self.height = height
    }

    /// The extent along the X axis.
    open var width: CGFloat {
        get { _state.current.measurements.width }
        set { _change { $0.measurements.width = newValue } }
    }
    /// The extent along the Y axis.
    open var height: CGFloat {
        get { _state.current.measurements.height }
        set { _change { $0.measurements.height = newValue } }
    }
    /// The number of subdivisions along the X axis.
    open var widthSegmentCount: Int {
        get { _state.current.measurements.widthSegmentCount }
        set { _change { $0.measurements.widthSegmentCount = newValue } }
    }
    /// The number of subdivisions along the Y axis.
    open var heightSegmentCount: Int {
        get { _state.current.measurements.heightSegmentCount }
        set { _change { $0.measurements.heightSegmentCount = newValue } }
    }
    /// The radius of the rounded corners; zero for square corners.
    open var cornerRadius: CGFloat {
        get { _state.current.measurements.cornerRadius }
        set { _change { $0.measurements.cornerRadius = newValue } }
    }
    /// The number of line segments that draw each rounded corner.
    open var cornerSegmentCount: Int {
        get { _state.current.measurements.cornerSegmentCount }
        set { _change { $0.measurements.cornerSegmentCount = newValue } }
    }

    /// Positions, normals and texture coordinates, in that order.
    open override var sources: [SCNGeometrySource] { _data(_state.current).sources }

    /// One element of triangles.
    open override var elements: [SCNGeometryElement] { _data(_state.current).elements }

    private struct Measurements: Hashable {
        var width, height, cornerRadius: CGFloat
        var widthSegments, heightSegments, cornerSegments: Int
    }

    /// Without rounded corners, a grid of `widthSegmentCount` by
    /// `heightSegmentCount` rectangles, each cut into two triangles. With
    /// them, a fan from the centre to an outline whose straight sides are
    /// cut into the segment counts and whose corners are arcs of
    /// `cornerSegmentCount` segments; the inside is not subdivided.
    override func _data(_ values: Values) -> (sources: [SCNGeometrySource], elements: [SCNGeometryElement]) {
        let shape = values.measurements
        let key = Measurements(width: shape.width, height: shape.height, cornerRadius: shape.cornerRadius,
                               widthSegments: max(1, shape.widthSegmentCount), heightSegments: max(1, shape.heightSegmentCount),
                               cornerSegments: max(1, shape.cornerSegmentCount))
        return _queryCache.shape(key: AnyHashable(key)) {
            var mesh = ShapeMesh()
            let w = Double(key.width), h = Double(key.height)
            let halfWidth = w / 2, halfHeight = h / 2
            func add(_ x: Double, _ y: Double) -> UInt32 {
                mesh.add(position: SIMD3(x, y, 0), normal: SIMD3(0, 0, 1),
                         texture: SIMD2(w > 0 ? (x + halfWidth) / w : 0, h > 0 ? (halfHeight - y) / h : 0))
            }
            var triangles: [UInt32] = []
            let radius = min(max(0, Double(key.cornerRadius)), halfWidth, halfHeight)
            if radius <= 0 {
                let columns = key.widthSegments, rows = key.heightSegments
                for row in 0...rows {
                    for column in 0...columns {
                        _ = add(-halfWidth + w * Double(column) / Double(columns),
                                -halfHeight + h * Double(row) / Double(rows))
                    }
                }
                triangles = ShapeMesh.grid(first: 0, columns: columns, rows: rows)
            } else {
                let centre = add(0, 0)
                var outline: [UInt32] = []
                func side(from start: SIMD2<Double>, to end: SIMD2<Double>, segments: Int) {
                    for step in 0..<segments {
                        let point = start + (end - start) * (Double(step) / Double(segments))
                        outline.append(add(point.x, point.y))
                    }
                }
                func arc(centre: SIMD2<Double>, from angle: Double) {
                    for step in 0..<key.cornerSegments {
                        let a = angle + Double.pi / 2 * Double(step) / Double(key.cornerSegments)
                        outline.append(add(centre.x + radius * cos(a), centre.y + radius * sin(a)))
                    }
                }
                let inner = SIMD2(halfWidth - radius, halfHeight - radius)
                // Counter-clockwise from the bottom left of the bottom side.
                side(from: SIMD2(-inner.x, -halfHeight), to: SIMD2(inner.x, -halfHeight), segments: key.widthSegments)
                arc(centre: SIMD2(inner.x, -inner.y), from: -Double.pi / 2)
                side(from: SIMD2(halfWidth, -inner.y), to: SIMD2(halfWidth, inner.y), segments: key.heightSegments)
                arc(centre: SIMD2(inner.x, inner.y), from: 0)
                side(from: SIMD2(inner.x, halfHeight), to: SIMD2(-inner.x, halfHeight), segments: key.widthSegments)
                arc(centre: SIMD2(-inner.x, inner.y), from: Double.pi / 2)
                side(from: SIMD2(-halfWidth, inner.y), to: SIMD2(-halfWidth, -inner.y), segments: key.heightSegments)
                arc(centre: SIMD2(-inner.x, -inner.y), from: Double.pi)
                for (index, vertex) in outline.enumerated() {
                    triangles += [centre, vertex, outline[(index + 1) % outline.count]]
                }
            }
            return mesh.geometryData(elements: [triangles])
        }
    }

    override func _vertexBounds(_ values: Values) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        let shape = values.measurements
        let half = SIMD3(Float(shape.width) / 2, Float(shape.height) / 2, 0)
        return (-half, half)
    }

    override func _vertexSphere() -> (center: SIMD3<Float>, radius: Float) {
        (.zero, simd_length(SIMD2(Float(width), Float(height))) / 2)
    }

    open override func copy(with zone: NSZone? = nil) -> Any {
        guard type(of: self) == SCNPlane.self else {
            unimplemented("SCNPlane.copy(with:) of a subclass; override it to create the subclass")
        }
        let copy = SCNPlane(width: width, height: height)
        copy.widthSegmentCount = widthSegmentCount
        copy.heightSegmentCount = heightSegmentCount
        copy.cornerRadius = cornerRadius
        copy.cornerSegmentCount = cornerSegmentCount
        _copyAttributes(to: copy)
        return copy
    }
}

/// A box centred on the origin, with faces at right angles to the axes and,
/// optionally, rounded edges and corners. Each of its six faces is an element
/// of its own, so each can take its own material.
open class SCNBox: SCNGeometry {
    /// A box of the given extent along X, Y and Z, with edges rounded to a radius.
    public convenience init(width: CGFloat, height: CGFloat, length: CGFloat, chamferRadius: CGFloat) {
        self.init()
        self.width = width
        self.height = height
        self.length = length
        self.chamferRadius = chamferRadius
    }

    /// The extent along the X axis.
    open var width: CGFloat {
        get { _state.current.measurements.width }
        set { _change { $0.measurements.width = newValue } }
    }
    /// The extent along the Y axis.
    open var height: CGFloat {
        get { _state.current.measurements.height }
        set { _change { $0.measurements.height = newValue } }
    }
    /// The extent along the Z axis.
    open var length: CGFloat {
        get { _state.current.measurements.length }
        set { _change { $0.measurements.length = newValue } }
    }
    /// The radius of the rounded edges and corners; zero for sharp ones.
    open var chamferRadius: CGFloat {
        get { _state.current.measurements.chamferRadius }
        set { _change { $0.measurements.chamferRadius = newValue } }
    }
    /// The number of subdivisions of each face along the X axis.
    open var widthSegmentCount: Int {
        get { _state.current.measurements.widthSegmentCount }
        set { _change { $0.measurements.widthSegmentCount = newValue } }
    }
    /// The number of subdivisions of each face along the Y axis.
    open var heightSegmentCount: Int {
        get { _state.current.measurements.heightSegmentCount }
        set { _change { $0.measurements.heightSegmentCount = newValue } }
    }
    /// The number of subdivisions of each face along the Z axis.
    open var lengthSegmentCount: Int {
        get { _state.current.measurements.lengthSegmentCount }
        set { _change { $0.measurements.lengthSegmentCount = newValue } }
    }
    /// The number of line segments that draw each rounded edge.
    open var chamferSegmentCount: Int {
        get { _state.current.measurements.chamferSegmentCount }
        set { _change { $0.measurements.chamferSegmentCount = newValue } }
    }

    /// Positions, normals and texture coordinates, in that order.
    open override var sources: [SCNGeometrySource] { _data(_state.current).sources }

    /// Six elements of triangles, one for each face, in the order of the
    /// materials SceneKit documents for a box: front (+Z), right (+X), back
    /// (-Z), left (-X), top (+Y), bottom (-Y).
    open override var elements: [SCNGeometryElement] { _data(_state.current).elements }

    private struct Measurements: Hashable {
        var width, height, length, chamferRadius: CGFloat
        var widthSegments, heightSegments, lengthSegments, chamferSegments: Int
    }

    /// Each face is a grid of its two segment counts. With rounded edges,
    /// each face also carries half of each rounded edge next to it and its
    /// share of the rounded corners: the face's grid grows by
    /// ceil(chamferSegmentCount / 2) segments on every side, which bend
    /// through 45 degrees to meet the neighbouring face's. A rounded edge so
    /// has chamferSegmentCount segments, or one more when the count is odd.
    /// The radius is limited to half the smallest side.
    override func _data(_ values: Values) -> (sources: [SCNGeometrySource], elements: [SCNGeometryElement]) {
        let shape = values.measurements
        let key = Measurements(width: shape.width, height: shape.height, length: shape.length, chamferRadius: shape.chamferRadius,
                               widthSegments: max(1, shape.widthSegmentCount), heightSegments: max(1, shape.heightSegmentCount),
                               lengthSegments: max(1, shape.lengthSegmentCount), chamferSegments: max(1, shape.chamferSegmentCount))
        return _queryCache.shape(key: AnyHashable(key)) {
            let half = SIMD3(Double(key.width), Double(key.height), Double(key.length)) / 2
            let radius = min(max(0, Double(key.chamferRadius)), half.x, half.y, half.z)
            let chamferSteps = radius > 0 ? (key.chamferSegments + 1) / 2 : 0
            let x = SIMD3<Double>(1, 0, 0), y = SIMD3<Double>(0, 1, 0), z = SIMD3<Double>(0, 0, 1)
            // Each face: its outward normal, the directions to the right and
            // up as seen from outside, and its segment counts along them.
            let faces: [(normal: SIMD3<Double>, right: SIMD3<Double>, up: SIMD3<Double>, columns: Int, rows: Int)] = [
                (z, x, y, key.widthSegments, key.heightSegments),
                (x, -z, y, key.lengthSegments, key.heightSegments),
                (-z, -x, y, key.widthSegments, key.heightSegments),
                (-x, z, y, key.lengthSegments, key.heightSegments),
                (y, x, -z, key.widthSegments, key.lengthSegments),
                (-y, x, z, key.widthSegments, key.lengthSegments),
            ]
            var mesh = ShapeMesh()
            var elements: [[UInt32]] = []
            for face in faces {
                let extent = (right: simd_dot(simd_abs(face.right), half), up: simd_dot(simd_abs(face.up), half),
                              out: simd_dot(simd_abs(face.normal), half))
                // Along one direction: the inner coordinate and the tangent of
                // the angle the surface has turned through, for each vertex.
                func steps(half: Double, segments: Int) -> [(inner: Double, tangent: Double)] {
                    let inner = half - radius
                    var result: [(inner: Double, tangent: Double)] = []
                    for step in 0..<chamferSteps {
                        result.append((-inner, tan(-Double.pi / 4 * (1 - Double(step) / Double(chamferSteps)))))
                    }
                    for step in 0...segments { result.append((-inner + 2 * inner * Double(step) / Double(segments), 0)) }
                    if chamferSteps > 0 {
                        for step in 1...chamferSteps {
                            result.append((inner, tan(Double.pi / 4 * Double(step) / Double(chamferSteps))))
                        }
                    }
                    return result
                }
                let columns = steps(half: extent.right, segments: face.columns)
                let rows = steps(half: extent.up, segments: face.rows)
                let first = UInt32(mesh.vertexCount)
                for row in rows {
                    for column in columns {
                        let normal = simd_normalize(face.normal + column.tangent * face.right + row.tangent * face.up)
                        let inner = (extent.out - radius) * face.normal + column.inner * face.right + row.inner * face.up
                        let position = inner + radius * normal
                        let u = extent.right > 0 ? (simd_dot(position, face.right) + extent.right) / (2 * extent.right) : 0
                        let v = extent.up > 0 ? (extent.up - simd_dot(position, face.up)) / (2 * extent.up) : 0
                        _ = mesh.add(position: position, normal: normal, texture: SIMD2(u, v))
                    }
                }
                elements.append(ShapeMesh.grid(first: first, columns: columns.count - 1, rows: rows.count - 1))
            }
            return mesh.geometryData(elements: elements)
        }
    }

    override func _vertexBounds(_ values: Values) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        let shape = values.measurements
        let half = SIMD3(Float(shape.width) / 2, Float(shape.height) / 2, Float(shape.length) / 2)
        return (-half, half)
    }

    override func _vertexSphere() -> (center: SIMD3<Float>, radius: Float) {
        // The farthest points are on the rounded corners: the inner corner
        // and the radius beyond it.
        let half = SIMD3(Float(width), Float(height), Float(length)) / 2
        let radius = min(max(0, Float(chamferRadius)), half.x, half.y, half.z)
        return (.zero, simd_length(half - SIMD3(repeating: radius)) + radius)
    }

    open override func copy(with zone: NSZone? = nil) -> Any {
        guard type(of: self) == SCNBox.self else {
            unimplemented("SCNBox.copy(with:) of a subclass; override it to create the subclass")
        }
        let copy = SCNBox(width: width, height: height, length: length, chamferRadius: chamferRadius)
        copy.widthSegmentCount = widthSegmentCount
        copy.heightSegmentCount = heightSegmentCount
        copy.lengthSegmentCount = lengthSegmentCount
        copy.chamferSegmentCount = chamferSegmentCount
        _copyAttributes(to: copy)
        return copy
    }
}

/// A sphere centred on the origin.
open class SCNSphere: SCNGeometry {
    /// A sphere of the given radius.
    public convenience init(radius: CGFloat) {
        self.init()
        self.radius = radius
    }

    open var radius: CGFloat {
        get { _state.current.measurements.radius }
        set { _change { $0.measurements.radius = newValue } }
    }
    /// Whether the surface is built from triangles of nearly equal size
    /// instead of from lines of latitude and longitude.
    open var isGeodesic: Bool {
        get { _state.current.measurements.isGeodesic }
        set { _change { $0.measurements.isGeodesic = newValue } }
    }
    /// The number of subdivisions around the sphere and from pole to pole.
    open var segmentCount: Int {
        get { _state.current.measurements.segmentCount }
        set { _change { $0.measurements.segmentCount = newValue } }
    }

    /// Positions, normals and texture coordinates, in that order.
    open override var sources: [SCNGeometrySource] { _data(_state.current).sources }

    /// One element of triangles.
    open override var elements: [SCNGeometryElement] { _data(_state.current).elements }

    private struct Measurements: Hashable {
        var radius: CGFloat
        var geodesic: Bool
        var segments: Int
    }

    /// Not geodesic: `segmentCount` segments around the Y axis and half as
    /// many (rounded up) from pole to pole, so that the cells at the equator
    /// are square; the poles are fans. Texture coordinates run with u from
    /// the back (-Z) round through +X, the front (+Z) at u = 0.5, and v from
    /// 0 at the north pole (+Y) to 1 at the south pole.
    ///
    /// Geodesic: an icosahedron whose faces are each cut into n × n
    /// triangles, n = max(1, segmentCount / 4) (12 by default), pushed out to
    /// the sphere. Texture coordinates are mapped the same way; a face that
    /// crosses the seam at the back has u continued past 1 so that it does
    /// not smear the whole texture across itself.
    ///
    /// How SceneKit turns `segmentCount` into rows and columns is not
    /// documented; these are choices.
    override func _data(_ values: Values) -> (sources: [SCNGeometrySource], elements: [SCNGeometryElement]) {
        let shape = values.measurements
        let key = Measurements(radius: shape.radius, geodesic: shape.isGeodesic, segments: max(3, shape.segmentCount))
        return _queryCache.shape(key: AnyHashable(key)) {
            let r = Double(key.radius)
            var mesh = ShapeMesh()
            var triangles: [UInt32] = []
            func texture(_ direction: SIMD3<Double>) -> SIMD2<Double> {
                SIMD2(atan2(direction.x, direction.z) / (2 * .pi) + 0.5, acos(max(-1, min(1, direction.y))) / .pi)
            }
            if !key.geodesic {
                let columns = key.segments, rows = max(2, (key.segments + 1) / 2)
                for row in 0...rows {
                    let theta = Double.pi * Double(row) / Double(rows)
                    for column in 0...columns {
                        let phi = 2 * Double.pi * Double(column) / Double(columns) - Double.pi
                        let direction = SIMD3(sin(theta) * sin(phi), cos(theta), sin(theta) * cos(phi))
                        _ = mesh.add(position: r * direction, normal: direction,
                                     texture: SIMD2(Double(column) / Double(columns), Double(row) / Double(rows)))
                    }
                }
                func vertex(_ row: Int, _ column: Int) -> UInt32 { UInt32(row * (columns + 1) + column) }
                for row in 0..<rows {
                    for column in 0..<columns {
                        let topLeft = vertex(row, column), topRight = vertex(row, column + 1)
                        let bottomLeft = vertex(row + 1, column), bottomRight = vertex(row + 1, column + 1)
                        // The top row's upper corners are both the north pole,
                        // the bottom row's lower ones the south pole.
                        if row < rows - 1 { triangles += [topLeft, bottomLeft, bottomRight] }
                        if row > 0 { triangles += [topLeft, bottomRight, topRight] }
                    }
                }
            } else {
                let t = (1 + 5.0.squareRoot()) / 2
                let corners: [SIMD3<Double>] = [
                    SIMD3(-1, t, 0), SIMD3(1, t, 0), SIMD3(-1, -t, 0), SIMD3(1, -t, 0),
                    SIMD3(0, -1, t), SIMD3(0, 1, t), SIMD3(0, -1, -t), SIMD3(0, 1, -t),
                    SIMD3(t, 0, -1), SIMD3(t, 0, 1), SIMD3(-t, 0, -1), SIMD3(-t, 0, 1),
                ]
                let faces: [(Int, Int, Int)] = [
                    (0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11),
                    (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
                    (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9),
                    (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1),
                ]
                let n = max(1, key.segments / 4)
                for face in faces {
                    let a = corners[face.0], b = corners[face.1], c = corners[face.2]
                    var directions: [SIMD3<Double>] = []
                    for i in 0...n {
                        for j in 0...(n - i) {
                            directions.append(simd_normalize(a + (b - a) * (Double(i) / Double(n))
                                                             + (c - a) * (Double(j) / Double(n))))
                        }
                    }
                    var textures = directions.map(texture)
                    if let low = textures.map(\.x).min(), let high = textures.map(\.x).max(), high - low > 0.5 {
                        for index in textures.indices where textures[index].x < 0.5 { textures[index].x += 1 }
                    }
                    let first = UInt32(mesh.vertexCount)
                    for (direction, coordinates) in zip(directions, textures) {
                        _ = mesh.add(position: r * direction, normal: direction, texture: coordinates)
                    }
                    // The index of the point i steps towards b and j towards c.
                    func vertex(_ i: Int, _ j: Int) -> UInt32 {
                        first + UInt32(i * (n + 1) - i * (i - 1) / 2 + j)
                    }
                    for i in 0..<n {
                        for j in 0..<(n - i) {
                            triangles += [vertex(i, j), vertex(i + 1, j), vertex(i, j + 1)]
                            if i + j < n - 1 { triangles += [vertex(i + 1, j), vertex(i + 1, j + 1), vertex(i, j + 1)] }
                        }
                    }
                }
            }
            return mesh.geometryData(elements: [triangles])
        }
    }

    override func _vertexBounds(_ values: Values) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        let shape = values.measurements
        let half = SIMD3<Float>(repeating: Float(shape.radius))
        return (-half, half)
    }

    override func _vertexSphere() -> (center: SIMD3<Float>, radius: Float) {
        (.zero, Float(radius))
    }

    open override func copy(with zone: NSZone? = nil) -> Any {
        guard type(of: self) == SCNSphere.self else {
            unimplemented("SCNSphere.copy(with:) of a subclass; override it to create the subclass")
        }
        let copy = SCNSphere(radius: radius)
        copy.isGeodesic = isGeodesic
        copy.segmentCount = segmentCount
        _copyAttributes(to: copy)
        return copy
    }
}

// MARK: Building a shape's data

/// The vertices of a shape as it is built, and the sources and elements made
/// from them.
struct ShapeMesh {
    private var positions: [Float] = []
    private var normals: [Float] = []
    private var textures: [Float] = []

    var vertexCount: Int { positions.count / 3 }

    /// Adds a vertex and returns its index.
    mutating func add(position: SIMD3<Double>, normal: SIMD3<Double>, texture: SIMD2<Double>) -> UInt32 {
        positions += [Float(position.x), Float(position.y), Float(position.z)]
        normals += [Float(normal.x), Float(normal.y), Float(normal.z)]
        textures += [Float(texture.x), Float(texture.y)]
        return UInt32(vertexCount - 1)
    }

    /// The triangles of a grid of `columns` × `rows` cells whose vertices
    /// start at `first`, row by row, each row `columns + 1` vertices from
    /// left to right, rows from bottom to top: two counter-clockwise
    /// triangles for each cell.
    static func grid(first: UInt32, columns: Int, rows: Int) -> [UInt32] {
        var triangles: [UInt32] = []
        triangles.reserveCapacity(columns * rows * 6)
        let width = UInt32(columns + 1)
        for row in 0..<UInt32(rows) {
            for column in 0..<UInt32(columns) {
                let bottomLeft = first + row * width + column, bottomRight = bottomLeft + 1
                let topLeft = bottomLeft + width, topRight = topLeft + 1
                triangles += [bottomLeft, bottomRight, topRight, bottomLeft, topRight, topLeft]
            }
        }
        return triangles
    }

    /// A position, a normal and a texture coordinate source, each packed
    /// Floats, and an element of triangles for each list of indices.
    func geometryData(elements: [[UInt32]]) -> (sources: [SCNGeometrySource], elements: [SCNGeometryElement]) {
        let count = vertexCount
        func source(_ values: [Float], _ semantic: SCNGeometrySource.Semantic, components: Int) -> SCNGeometrySource {
            SCNGeometrySource(data: values.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: semantic,
                              vectorCount: count, usesFloatComponents: true, componentsPerVector: components,
                              bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0,
                              dataStride: components * MemoryLayout<Float>.size)
        }
        let sources = [source(positions, .vertex, components: 3), source(normals, .normal, components: 3),
                       source(textures, .texcoord, components: 2)]
        let built = elements.map { indices -> SCNGeometryElement in
            count <= Int(UInt16.max) + 1
                ? SCNGeometryElement(indices: indices.map { UInt16(truncatingIfNeeded: $0) }, primitiveType: .triangles)
                : SCNGeometryElement(indices: indices, primitiveType: .triangles)
        }
        return (sources, built)
    }
}
